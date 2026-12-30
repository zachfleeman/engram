import SwiftUI
import AppKit
import CloudKit
import EngramCore
import EngramSync
import EngramEditor

@MainActor
final class EngramMacPushBridge {
    static let shared = EngramMacPushBridge()
    var onCloudKitPush: (() async -> Void)?
}

final class EngramMacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if CloudKitSyncAdapter.hasCloudKitEntitlement(for: EngramCoreVersion.cloudKitContainerIdentifier) {
            NSApplication.shared.registerForRemoteNotifications()
        }
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        if CKNotification(fromRemoteNotificationDictionary: userInfo) != nil {
            Task { @MainActor in
                await EngramMacPushBridge.shared.onCloudKitPush?()
            }
        }
    }
}

@main
struct EngramApp: App {
    @NSApplicationDelegateAdaptor(EngramMacAppDelegate.self) private var appDelegate
    @State private var preferences: AppPreferences
    @State private var store: LibraryStore
    @State private var attachmentIndexer: AttachmentIndexer
    @State private var cloudKitAdapter: CloudKitSyncAdapter
    @State private var servicesProvider: EngramServicesProvider

    @State private var searchFocusToken: Int = 0
    @State private var keepKeyWindowOnTop: Bool = false
    @State private var showVersionHistory: Bool = false
    @State private var historyRevisions: [NoteRevision] = []
    @State private var showSaveSearchSheet: Bool = false
    @State private var showSketchMenuSheet: Bool = false
    @State private var showAudioMenuSheet: Bool = false
    @State private var isAddingProperty: Bool = false

    @Environment(\.openWindow) private var openWindow

    init() {
        NSWindow.allowsAutomaticWindowTabbing = true
        EditorSession.purgeAllStaleTempPreviewDirs()

        let primaryDir = EngramEngine.defaultDataDirectory()
        let fallbackDir = EngramEngine.applicationSupportDataDirectory()

        var resolvedDir = primaryDir
        let engine: EngramEngine
        do {
            engine = try EngramEngine(dataDirectory: primaryDir, origin: "app")
        } catch let primaryError {
            if fallbackDir != primaryDir,
               let fallbackEngine = try? EngramEngine(dataDirectory: fallbackDir, origin: "app") {
                resolvedDir = fallbackDir
                engine = fallbackEngine
            } else {
                fputs("Engram: failed to open library at \(primaryDir.path): \(primaryError)\n", stderr)
                let alert = NSAlert()
                alert.alertStyle = .critical
                alert.messageText = "Engram couldn't open your library."
                alert.informativeText = primaryDir.path
                alert.addButton(withTitle: "Quit")
                alert.addButton(withTitle: "Show in Finder")
                let response = alert.runModal()
                if response == .alertSecondButtonReturn {
                    let parent = primaryDir.deletingLastPathComponent()
                    NSWorkspace.shared.activateFileViewerSelecting([FileManager.default.fileExists(atPath: primaryDir.path) ? primaryDir : parent])
                }
                exit(1)
            }
        }

        let customThemesDir = resolvedDir.appendingPathComponent("Themes", isDirectory: true)
        EngramFonts.registerBundledFonts()
        let prefs = AppPreferences(customThemesDirectory: customThemesDir)
        EngramBlockAttachment.registerViewProvider()
        let libraryStore = LibraryStore(engine: engine, preferences: prefs)
        let indexer = AttachmentIndexer(engine: engine, blobStore: engine.blobStore)
        let ck = CloudKitSyncAdapter(engine: engine)
        let provider = EngramServicesProvider(store: libraryStore)
        NSApp?.servicesProvider = provider

        _preferences = State(initialValue: prefs)
        _store = State(initialValue: libraryStore)
        _attachmentIndexer = State(initialValue: indexer)
        _cloudKitAdapter = State(initialValue: ck)
        _servicesProvider = State(initialValue: provider)
    }

    var body: some Scene {
        WindowGroup("Engram") {
            MainWindowRoot(
                store: store,
                preferences: preferences,
                searchFocusToken: searchFocusToken,
                showVersionHistory: $showVersionHistory,
                historyRevisions: $historyRevisions,
                showSaveSearchSheet: $showSaveSearchSheet,
                showSketchMenuSheet: $showSketchMenuSheet,
                showAudioMenuSheet: $showAudioMenuSheet,
                isAddingProperty: $isAddingProperty
            )
            .frame(minWidth: 780, minHeight: 520)
            .task {
                NSApp.servicesProvider = servicesProvider
                wireSyncCallbacks()
                await store.bootstrap()
                await attachmentIndexer.startBackgroundIndexing()
                if preferences.syncMode == .icloud {
                    await cloudKitAdapter.startIfEntitled()
                } else {
                    await store.configureSyncTransport(mode: preferences.syncMode)
                }
            }
            .task(id: preferences.syncMode) {
                guard preferences.syncMode == .icloud else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    guard !Task.isCancelled else { break }
                    let hasVisibleWindow = NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized }
                    if NSApp.isActive || hasVisibleWindow {
                        await cloudKitAdapter.fetchChangesIfStarted(userInitiated: false)
                    }
                }
            }
            .onOpenURL { url in
                Task { await handleIncomingURL(url) }
            }
            .onContinueUserActivity(EngramHandoff.viewNoteActivityType) { activity in
                Task { await EngramHandoff.handleUserActivity(activity, store: store) }
            }
            .onContinueUserActivity(EngramHandoff.viewTagActivityType) { activity in
                Task { await EngramHandoff.handleUserActivity(activity, store: store) }
            }
            .onContinueUserActivity(EngramHandoff.newNoteActivityType) { activity in
                Task { await EngramHandoff.handleUserActivity(activity, store: store) }
            }
            .onContinueUserActivity(EngramHandoff.searchActivityType) { activity in
                Task { await EngramHandoff.handleUserActivity(activity, store: store) }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            engramMenuCommands
        }

        WindowGroup(id: "detached-note", for: String.self) { $noteID in
            if let noteID {
                DetachedNoteWindowView(noteID: noteID, store: store, preferences: preferences)
                    .frame(minWidth: 480, minHeight: 420)
            }
        }
        .windowStyle(.titleBar)

        WindowGroup("Graph", id: "knowledge-graph") {
            GraphWindowHostView(store: store, preferences: preferences)
                .frame(minWidth: 560, minHeight: 420)
        }
        .windowStyle(.titleBar)

        WindowGroup("Quick Capture", id: "quick-capture") {
            QuickCaptureWindowHostView(store: store, preferences: preferences)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)

        Settings {
            SettingsView(preferences: preferences, store: store)
        }
        .windowResizability(.contentSize)
    }

    @MainActor
    private func wireSyncCallbacks() {
        store.onNoteSavedForSync = { [cloudKitAdapter, preferences] noteID in
            guard preferences.syncMode == .icloud else { return }
            cloudKitAdapter.enqueueNoteSave(noteID: noteID)
        }
        store.onNoteDeletedForSync = { [cloudKitAdapter, preferences] noteID in
            guard preferences.syncMode == .icloud else { return }
            cloudKitAdapter.enqueueNoteDelete(noteID: noteID)
        }
        store.onTagChangedForSync = { [cloudKitAdapter, preferences] path in
            guard preferences.syncMode == .icloud else { return }
            cloudKitAdapter.enqueueTagSave(path: path)
        }
        store.onVaultKeyChangedForSync = { [cloudKitAdapter, preferences] keyID in
            guard preferences.syncMode == .icloud else { return }
            cloudKitAdapter.enqueueVaultKeySave(keyID: keyID)
        }
        store.onBlobSavedForSync = { [cloudKitAdapter, preferences] hash in
            guard preferences.syncMode == .icloud else { return }
            cloudKitAdapter.enqueueBlobSave(blobHash: hash)
        }
        cloudKitAdapter.onStatusChange = { [store] status in
            Task { @MainActor in
                store.cloudKitStatus = status
            }
        }
        store.onSyncCloudKitNow = { [cloudKitAdapter] in
            await cloudKitAdapter.syncNow()
        }
        EngramMacPushBridge.shared.onCloudKitPush = { [cloudKitAdapter] in
            await cloudKitAdapter.fetchChangesIfStarted(userInitiated: true)
        }
        store.onSyncTransportChanged = { [cloudKitAdapter] mode in
            if mode == .icloud {
                Task { await cloudKitAdapter.startIfEntitled() }
            }
        }
    }

    // MARK: - URL Handling (x-callback-url + write confirmation)

    @MainActor
    private func handleIncomingURL(_ url: URL) async {
        guard let request = EngramURLAction.parseRequest(url) else { return }
        let action = request.action

        if action.isMutating {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Allow external link to modify your notes?"
            alert.informativeText = url.absoluteString
            alert.addButton(withTitle: "Allow")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else {
                invokeCallback(request.xError, params: ["errorMessage": "Cancelled"])
                return
            }
        }

        do {
            var successParams: [String: String] = [:]
            switch action {
            case let .openNote(id, title, heading):
                if let id {
                    await store.selectNote(id: id)
                } else if let title, let found = try await store.engine.reader.fetchNoteByTitleOrAlias(title) {
                    await store.selectNote(id: found.id)
                }
                if let heading { store.jumpToHeading(named: heading) }
            case let .openTag(name):
                await store.selectSection(.tag(name))
            case let .showSection(sec):
                await store.selectSection(sec)
            case let .search(term, tag):
                let q = [tag.map { "#\($0)" }, term].compactMap { $0 }.joined(separator: " ")
                store.updateSearch(q)
            case let .openWorkspace(name):
                await store.enterWorkspace(name)
            case .closeWorkspace:
                await store.exitWorkspace()
            case let .create(title, text, tags, pin):
                var body = text ?? ""
                if let title, !title.isEmpty, !body.hasPrefix("# ") { body = "# \(title)\n\n" + body }
                if !tags.isEmpty {
                    body += "\n\n" + tags.map { $0.contains(" ") ? "#\($0)#" : "#\($0)" }.joined(separator: " ")
                }
                let created = try await store.engine.createNote(body: body, pinned: pin)
                await store.refreshAll()
                await store.selectNote(id: created.id)
                successParams["identifier"] = created.id
                successParams["title"] = created.displayTitle
            case let .addText(id, title, text, prepend):
                let target: Note?
                if let id {
                    target = try await store.engine.reader.fetchNote(id: id)
                } else if let title {
                    target = try await store.engine.reader.fetchNoteByTitleOrAlias(title)
                } else {
                    target = nil
                }
                guard let target, !target.locked, !target.readOnly else {
                    throw EngramError.noteNotFound(id ?? title ?? "")
                }
                let updatedBody = prepend ? (text + "\n" + target.body) : (target.body + "\n" + text)
                _ = try await store.engine.updateNoteBody(id: target.id, body: updatedBody)
                await store.refreshAll()
                successParams["identifier"] = target.id
            case let .addTag(id, title, name):
                if let noteID = await resolveURLNoteID(id: id, title: title) {
                    await store.addTag(name, toNoteIDs: [noteID])
                    successParams["identifier"] = noteID
                }
            case let .removeTag(id, title, name):
                if let noteID = await resolveURLNoteID(id: id, title: title) {
                    await store.removeTag(name, fromNoteID: noteID)
                    successParams["identifier"] = noteID
                }
            case let .renameTag(name, newName):
                await store.renameTag(from: name, to: newName)
            case let .deleteTag(name):
                await store.deleteTag(name)
            case let .trash(id, title):
                if let noteID = await resolveURLNoteID(id: id, title: title) {
                    await store.setTrashed(noteIDs: [noteID], trashed: true)
                    successParams["identifier"] = noteID
                }
            case let .archive(id, title):
                if let noteID = await resolveURLNoteID(id: id, title: title) {
                    await store.setArchived(noteIDs: [noteID], archived: true)
                    successParams["identifier"] = noteID
                }
            case let .grabURL(urlStr, tags):
                guard let remoteURL = URL(string: urlStr),
                      let scheme = remoteURL.scheme?.lowercased(),
                      scheme == "http" || scheme == "https" else {
                    throw EngramError.invalidQuery("Invalid URL")
                }
                let (data, _) = try await URLSession.shared.data(from: remoteURL)
                let html = String(decoding: data, as: UTF8.self)
                var md = TextOperations.richTextToMarkdown(html: html)
                if md.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    md = "[\(remoteURL.host ?? urlStr)](\(urlStr))"
                } else {
                    md = "\(md)\n\n[\(remoteURL.host ?? urlStr)](\(urlStr))"
                }
                if !tags.isEmpty {
                    md += "\n\n" + tags.map { $0.contains(" ") ? "#\($0)#" : "#\($0)" }.joined(separator: " ")
                }
                let created = try await store.engine.createNote(body: md)
                await store.refreshAll()
                await store.selectNote(id: created.id)
                successParams["identifier"] = created.id
            }
            invokeCallback(request.xSuccess, params: successParams)
        } catch {
            invokeCallback(request.xError, params: ["errorMessage": error.localizedDescription])
        }
    }

    @MainActor
    private func invokeCallback(_ baseURL: URL?, params: [String: String]) {
        guard let baseURL else { return }
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return }
        var items = comps.queryItems ?? []
        for (k, v) in params {
            items.append(URLQueryItem(name: k, value: v))
        }
        comps.queryItems = items.isEmpty ? nil : items
        if let finalURL = comps.url {
            NSWorkspace.shared.open(finalURL)
        }
    }

    @MainActor
    private func resolveURLNoteID(id: String?, title: String?) async -> String? {
        if let id { return id }
        if let title, let found = try? await store.engine.reader.fetchNoteByTitleOrAlias(title) { return found.id }
        return nil
    }

    // MARK: - Menu Commands

    @CommandsBuilder
    private var engramMenuCommands: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Note") {
                Task { await store.createNewNote() }
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("Daily Note") {
                Task { await store.openDailyNote() }
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])

            if !store.templateNotes.isEmpty {
                Menu("New from Template") {
                    ForEach(store.templateNotes) { tpl in
                        Button(tpl.displayTitle) {
                            Task { await store.createFromTemplate(noteID: tpl.id) }
                        }
                    }
                }
            }

            Button("New Canvas") {
                Task { _ = await store.createCanvasNote() }
            }

            Button("Quick Capture") {
                openWindow(id: "quick-capture")
            }

            Divider()

            Button("Open Quickly…") {
                store.showQuickOpen.toggle()
            }
            .keyboardShortcut("o", modifiers: .command)

            Button("Save Search…") {
                showSaveSearchSheet = true
            }
            .disabled(store.searchText.trimmingCharacters(in: .whitespaces).isEmpty)

            Divider()

            Button("Import…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = true
                if panel.runModal() == .OK, let url = panel.url {
                    Task {
                        do {
                            let ext = url.pathExtension.lowercased()
                            let report: ImportReport
                            if ext == "textpack" || ext == "zip" {
                                report = try await ImportAndBackupEngine.importTextBundleArchive(at: url, into: store.engine)
                            } else {
                                report = try await ImportAndBackupEngine.importFolder(at: url, into: store.engine)
                            }
                            await store.refreshAll()
                            let n = report.notesImported
                            store.showToast(n == 1 ? "Imported 1 note" : "Imported \(n) notes")
                        } catch {
                            presentFailureAlert(title: "Couldn't import files.", detail: error.localizedDescription)
                        }
                    }
                }
            }

            Menu("Export As") {
                ForEach(ExportFormat.allCases, id: \.self) { fmt in
                    Button(fmt.label) {
                        exportActiveNote(as: fmt)
                    }
                }
            }
            .disabled(store.activeNote == nil || store.activeNote?.locked == true)

            Button("Export All…") {
                exportAllNotesAsFolders()
            }

            Divider()

            Button("Revert To…") {
                Task {
                    historyRevisions = await store.fetchRevisionsForActiveNote()
                    showVersionHistory = true
                }
            }
            .disabled(store.activeNote == nil)

            Button("Print…") {
                printActiveNote()
            }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(store.activeNote == nil || (store.activeNote?.locked == true && !store.primarySession.isUnlockedLockedNote))

            Divider()

            Button("Back Up Library…") {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "Engram.engrambk"
                if panel.runModal() == .OK, let dest = panel.url {
                    Task {
                        do {
                            _ = try await ImportAndBackupEngine.createBackup(engine: store.engine, to: dest)
                        } catch {
                            presentFailureAlert(title: "Couldn't back up library.", detail: error.localizedDescription)
                        }
                    }
                }
            }

            Button("Restore Backup…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                if panel.runModal() == .OK, let src = panel.url {
                    Task {
                        do {
                            let (count, _) = try await ImportAndBackupEngine.restoreBackup(from: src, into: store.engine)
                            await store.refreshAll()
                            store.showToast(count == 1 ? "Restored 1 note" : "Restored \(count) notes")
                        } catch {
                            presentFailureAlert(title: "Couldn't restore backup.", detail: error.localizedDescription)
                        }
                    }
                }
            }

            if preferences.syncMode == .icloud && CloudKitSyncAdapter.hasCloudKitEntitlement(for: EngramCoreVersion.cloudKitContainerIdentifier) {
                Divider()
                Button("Sync") {
                    Task { await cloudKitAdapter.syncNow() }
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            } else if preferences.syncMode == .linkedFolder && !preferences.linkedVaultPath.isEmpty {
                Divider()
                Button("Sync") {
                    Task { _ = await store.syncLinkedVaultNow() }
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            }
        }

        CommandGroup(after: .pasteboard) {
            Menu("Copy As") {
                ForEach(CopyAsFormat.allCases, id: \.self) { fmt in
                    Button(fmt.label) {
                        copyActiveNote(as: fmt)
                    }
                }
            }
            .disabled(store.activeNote == nil || (store.activeNote?.locked == true && !store.primarySession.isUnlockedLockedNote))
        }

        CommandGroup(after: .textEditing) {
            Menu("Find") {
                Button("Find…") {
                    store.editorController.openFindBar(replace: false)
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("Find and Replace…") {
                    store.editorController.openFindBar(replace: true)
                }
                .keyboardShortcut("f", modifiers: [.command, .option])

                Button("Search Notes") {
                    if preferences.layoutMode == .editorOnly {
                        preferences.layoutMode = .listAndEditor
                    }
                    searchFocusToken += 1
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            }
        }

        CommandMenu("Format") {
            Button("Bold") { store.editorController.toggleInline(.bold) }
                .keyboardShortcut("b", modifiers: .command)
            Button("Italic") { store.editorController.toggleInline(.italic) }
                .keyboardShortcut("i", modifiers: .command)
            Button("Underline") { store.editorController.toggleInline(.underline) }
                .keyboardShortcut("u", modifiers: .command)
            Button("Strikethrough") { store.editorController.toggleInline(.strikethrough) }
                .keyboardShortcut("u", modifiers: [.command, .shift])
            Button("Highlight") { store.editorController.toggleInline(.highlight(.yellow)) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Inline Code") { store.editorController.toggleInline(.inlineCode) }
                .keyboardShortcut("c", modifiers: [.command, .option])
            Button("Code Block") {
                store.editorController.insertSnippet("```\n\n```", caretOffsetFromEnd: 4)
            }
            .keyboardShortcut("c", modifiers: [.command, .control])

            Divider()

            Button("Link") { store.editorController.insertLink() }
                .keyboardShortcut("k", modifiers: .command)
            Button("Link to Note") { store.editorController.insertWikiLink() }
                .keyboardShortcut("d", modifiers: .command)
            Button("Footnote") { store.editorController.insertFootnote() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Horizontal Line") { store.editorController.insertSnippet("\n---\n") }
                .keyboardShortcut("s", modifiers: [.command, .option])
            Button("Add Property") {
                isAddingProperty = true
            }
            .disabled(!store.primarySession.isEditable)

            Divider()

            Button("Sketch") { showSketchMenuSheet = true }
                .disabled(!store.primarySession.isEditable)
            Button("Record Audio") { showAudioMenuSheet = true }
                .disabled(!store.primarySession.isEditable)

            Divider()

            ForEach(1...6, id: \.self) { level in
                Button("Heading \(level)") {
                    store.editorController.applyBlock(.heading(level))
                }
                .keyboardShortcut(KeyEquivalent(Character("\(level)")), modifiers: .command)
            }

            Divider()

            Button("Todo") { store.editorController.applyBlock(.todoList) }
                .keyboardShortcut("t", modifiers: .command)
            Button("Mark as Done") { store.editorController.toggleTask() }
                .keyboardShortcut(".", modifiers: .command)
            Button("Bullet List") { store.editorController.applyBlock(.bulletList) }
                .keyboardShortcut("l", modifiers: .command)
            Button("Numbered List") { store.editorController.applyBlock(.orderedList) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Blockquote") { store.editorController.applyBlock(.blockquote) }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Button("Fold") { store.editorController.toggleFoldAtSelection() }
                .keyboardShortcut("'", modifiers: .command)
            Button("Fold All") { store.editorController.foldAllHeadings(true) }
            Button("Unfold All") { store.editorController.foldAllHeadings(false) }

            Divider()

            Menu("Table") {
                Button("New Table") {
                    store.editorController.insertSnippet("\n" + TableOperations.emptyTableMarkdown() + "\n")
                }
                .keyboardShortcut("t", modifiers: [.command, .option])
                Button("Add Row") { store.editorController.mutateTable(.addRowBelow) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .control])
                Button("Add Column") { store.editorController.mutateTable(.addColumnAfter) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .control])
                Button("Delete Row") { store.editorController.mutateTable(.deleteRow) }
                    .keyboardShortcut(.delete, modifiers: [.command, .control])
                Button("Delete Column") { store.editorController.mutateTable(.deleteColumn) }
                    .keyboardShortcut(.delete, modifiers: [.command, .control, .shift])
            }

            Menu("Insert Date") {
                let now = Date()
                Button(now.formatted(date: .long, time: .shortened)) {
                    store.editorController.insertSnippet(Date().formatted(date: .long, time: .shortened))
                }
                .keyboardShortcut("7", modifiers: [.command, .shift])
                Button(now.formatted(date: .long, time: .omitted)) {
                    store.editorController.insertSnippet(Date().formatted(date: .long, time: .omitted))
                }
                .keyboardShortcut("8", modifiers: [.command, .shift])
                Button(now.formatted(date: .numeric, time: .omitted)) {
                    store.editorController.insertSnippet(Date().formatted(date: .numeric, time: .omitted))
                }
                .keyboardShortcut("9", modifiers: [.command, .shift])
                Button(now.formatted(date: .omitted, time: .shortened)) {
                    store.editorController.insertSnippet(Date().formatted(date: .omitted, time: .shortened))
                }
                .keyboardShortcut("0", modifiers: [.command, .shift])
            }
        }

        CommandGroup(after: .sidebar) {
            Picker("Layout", selection: Binding(
                get: { preferences.layoutMode },
                set: { mode in withAnimation(.spring(response: 0.30, dampingFraction: 0.90)) { preferences.layoutMode = mode } }
            )) {
                Text("Editor Only").tag(EditorLayoutMode.editorOnly)
                    .keyboardShortcut("1", modifiers: .control)
                Text("Note List & Editor").tag(EditorLayoutMode.listAndEditor)
                    .keyboardShortcut("2", modifiers: .control)
                Text("All Panes").tag(EditorLayoutMode.allPanes)
                    .keyboardShortcut("3", modifiers: .control)
            }

            Toggle("as Table", isOn: Binding(
                get: { preferences.showAsTable },
                set: { val in
                    preferences.showAsTable = val
                    if val {
                        Task { await store.refreshPropertyRows() }
                    }
                }
            ))

            Menu("Markdown") {
                Picker("Markdown", selection: $preferences.typography.markupMode) {
                    Text("Hide").tag(MarkupDisplayMode.hide)
                    Text("Dim").tag(MarkupDisplayMode.dim)
                    Text("Show").tag(MarkupDisplayMode.show)
                }
            }

            Menu("Sort By") {
                Picker("Sort By", selection: Binding(
                    get: { preferences.sortOrder },
                    set: { order in
                        preferences.sortOrder = order
                        Task { await store.refreshNotesListOnly() }
                    }
                )) {
                    ForEach(NoteSortOrder.allCases, id: \.self) { order in
                        Text(order.label).tag(order)
                    }
                }
            }

            Menu("Preview") {
                Picker("Preview", selection: $preferences.listDensity) {
                    ForEach(NoteListDensity.allCases, id: \.self) { density in
                        Text(density.label).tag(density)
                    }
                }
                Divider()
                Toggle("Show Thumbnails", isOn: Binding(
                    get: { !preferences.hideAttachmentsInList },
                    set: { preferences.hideAttachmentsInList = !$0 }
                ))
                Toggle("Show Tags", isOn: $preferences.showTagsInList)
            }

            Divider()

            Button("Info") {
                withAnimation(.easeOut(duration: 0.16)) { store.toggleInfoPanel(tab: 0) }
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Table of Contents") {
                withAnimation(.easeOut(duration: 0.16)) { store.toggleInfoPanel(tab: 1) }
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Backlinks") {
                withAnimation(.easeOut(duration: 0.16)) { store.toggleInfoPanel(tab: 2) }
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])

            Toggle("Typewriter Mode", isOn: $preferences.typography.typewriterMode)
                .keyboardShortcut("t", modifiers: [.command, .control])

            Divider()

            Menu("Go To") {
                Button("Notes") { Task { await store.selectSection(.notes) } }
                    .keyboardShortcut("1", modifiers: [.command, .option])
                Button("Untagged") { Task { await store.selectSection(.untagged) } }
                    .keyboardShortcut("2", modifiers: [.command, .option])
                Button("Todo") { Task { await store.selectSection(.todo) } }
                    .keyboardShortcut("3", modifiers: [.command, .option])
                Button("Today") { Task { await store.selectSection(.today) } }
                    .keyboardShortcut("4", modifiers: [.command, .option])
                Button("Locked") { Task { await store.selectSection(.locked) } }
                    .keyboardShortcut("5", modifiers: [.command, .option])
                Button("Archive") { Task { await store.selectSection(.archive) } }
                    .keyboardShortcut("9", modifiers: [.command, .option])
                Button("Trash") { Task { await store.selectSection(.trash) } }
                    .keyboardShortcut("0", modifiers: [.command, .option])
            }

            Button("Back") { Task { await store.goBack() } }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(store.backHistory.isEmpty)
            Button("Forward") { Task { await store.goForward() } }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(store.forwardHistory.isEmpty)

            Divider()

            Button("Zoom In") { preferences.zoomIn() }
                .keyboardShortcut("=", modifiers: .command)
            Button("Zoom Out") { preferences.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
            Button("Actual Size") { preferences.zoomReset() }
                .keyboardShortcut("0", modifiers: .command)

            if store.activeWorkspace != nil {
                Divider()
                Button("Exit Workspace") { Task { await store.exitWorkspace() } }
                    .keyboardShortcut("0", modifiers: [.control, .shift])
            }
        }

        CommandMenu("Note") {
            let isPinned = store.activeNote?.pinned == true
            Button(isPinned ? "Unpin" : "Pin") {
                if let id = store.activeNote?.id {
                    Task { await store.togglePin(noteIDs: [id]) }
                }
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(store.activeNote == nil)

            Button("Move to Trash") {
                if let id = store.activeNote?.id {
                    Task { await store.setTrashed(noteIDs: [id], trashed: true) }
                }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(store.activeNote == nil)
        }

        CommandGroup(after: .windowArrangement) {
            Button("Graph") {
                openWindow(id: "knowledge-graph")
            }
            .keyboardShortcut("g", modifiers: [.command, .shift])

            Toggle("Keep on Top", isOn: Binding(
                get: { NSApp.keyWindow?.level == .floating },
                set: { onTop in
                    NSApp.keyWindow?.level = onTop ? .floating : .normal
                    keepKeyWindowOnTop = onTop
                }
            ))
        }

        CommandGroup(after: .help) {
            Button("Copy MCP Server Configuration") {
                let cliPath = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/engram-cli").path
                let mcpConfig = """
                {
                  "mcpServers": {
                    "engram": {
                      "command": "\(cliPath)",
                      "args": ["mcp-server"]
                    }
                  }
                }
                """
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(mcpConfig, forType: .string)
                store.showToast("Copied MCP configuration")
            }
        }
    }

    // MARK: - Export, Copy As & Print Helpers

    @MainActor
    private func copyActiveNote(as fmt: CopyAsFormat) {
        guard let note = store.activeNote else { return }
        var effective = note
        if note.locked {
            guard store.primarySession.isUnlockedLockedNote else { return }
            effective.body = store.primarySession.currentBody
        }
        let atts = store.primarySession.attachments
        let theme = preferences.activeTheme(for: .light)
        EngramClipboardExporter.copyAs(format: fmt, note: effective, attachments: atts, blobStore: store.engine.blobStore, theme: theme)
    }

    @MainActor
    private func printActiveNote() {
        guard let note = store.activeNote else { return }
        let bodyOverride = note.locked ? store.primarySession.currentBody : nil
        let atts = store.primarySession.attachments
        let theme = preferences.activeTheme(for: .light)
        Task {
            do {
                try await EngramPrintController.printNote(note, bodyOverride: bodyOverride, attachments: atts, blobStore: store.engine.blobStore, theme: theme)
            } catch {
                presentFailureAlert(title: "Couldn't print note.", detail: error.localizedDescription)
            }
        }
    }

    @MainActor
    private func exportAllNotesAsFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let tagPrefix: String? = {
            if case let .tag(path) = store.activeSection { return path }
            return store.activeWorkspace
        }()
        Task {
            do {
                let opts = ExportOptions(theme: preferences.activeTheme(for: .light))
                _ = try await ExportEngine.exportTagHierarchy(
                    engine: store.engine,
                    tagPrefix: tagPrefix,
                    to: dest,
                    format: .markdown,
                    options: opts
                )
            } catch {
                presentFailureAlert(title: "Couldn't export notes.", detail: error.localizedDescription)
            }
        }
    }

    @MainActor
    private func exportActiveNote(as fmt: ExportFormat) {
        guard let note = store.activeNote, !note.locked else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(ExportEngine.sanitizeFilename(note.displayTitle)).\(fmt.rawValue)"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        Task {
            do {
                let atts = try await store.engine.reader.listAttachments(noteID: note.id)
                let opts = ExportOptions(theme: preferences.activeTheme(for: .light))
                switch fmt {
                case .markdown:
                    try Data(ExportEngine.prepareBody(note.body, options: opts).utf8).write(to: dest)
                case .plainText:
                    try Data(ExportEngine.toPlainText(note: note, options: opts).utf8).write(to: dest)
                case .html:
                    try Data(ExportEngine.toHTML(note: note, attachments: atts, blobStore: store.engine.blobStore, options: opts).utf8).write(to: dest)
                case .rtf:
                    try ExportEngine.toRTF(note: note, options: opts).write(to: dest)
                case .docx:
                    try ExportEngine.toDOCX(note: note, options: opts).write(to: dest)
                case .epub:
                    try ExportEngine.toEPub(notes: [note], title: note.displayTitle, options: opts).write(to: dest)
                case .textBundle:
                    try ExportEngine.writeTextBundle(note: note, attachments: atts, blobStore: store.engine.blobStore, to: dest, options: opts)
                case .pdf:
                    let html = ExportEngine.toHTML(note: note, attachments: atts, blobStore: store.engine.blobStore, options: opts)
                    let exporter = WebKitPDFExporter()
                    let pdf = try await exporter.renderPDF(html: html)
                    try pdf.write(to: dest)
                }
            } catch {
                presentFailureAlert(title: "Couldn't export note.", detail: error.localizedDescription)
            }
        }
    }

    @MainActor
    private func presentFailureAlert(title: String, detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

// MARK: - Main 3-Pane Window

struct MainWindowRoot: View {
    @Bindable var store: LibraryStore
    @Bindable var preferences: AppPreferences
    let searchFocusToken: Int
    @Binding var showVersionHistory: Bool
    @Binding var historyRevisions: [NoteRevision]
    @Binding var showSaveSearchSheet: Bool
    @Binding var showSketchMenuSheet: Bool
    @Binding var showAudioMenuSheet: Bool
    @Binding var isAddingProperty: Bool

    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.openWindow) private var openWindow

    @FocusState private var searchFocused: Bool
    @State private var sidebarWidth: CGFloat = 215
    @State private var listWidth: CGFloat = 275
    @State private var splitWidth: CGFloat = 420
    @State private var saveSearchName: String = ""

    var body: some View {
        let theme = preferences.activeTheme(for: systemColorScheme)

        ZStack {
            HStack(spacing: 0) {
                if preferences.layoutMode == .allPanes {
                    SidebarView(store: store, theme: theme)
                        .frame(width: sidebarWidth)
                        .transition(.move(edge: .leading))

                    PaneDragDivider(width: $sidebarWidth, minWidth: 165, maxWidth: 340, color: theme.hairlineColor)
                }

                if preferences.showAsTable {
                    PropertyTableView(
                        rows: store.propertyRows,
                        selectedNoteID: store.activeNote?.id,
                        theme: theme,
                        onSelectNote: { id in
                            preferences.showAsTable = false
                            Task { await store.selectNote(id: id) }
                        },
                        onUpdateProperty: { noteID, key, newValue in
                            Task {
                                if let note = try? await store.engine.reader.fetchNote(id: noteID), !note.locked, !note.readOnly {
                                    let updated = FrontMatterParser.setProperty(key: key, value: newValue, in: note.body)
                                    _ = try? await store.engine.updateNoteBody(id: noteID, body: updated)
                                    await store.refreshPropertyRows()
                                    await store.refreshAll()
                                }
                            }
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: store.activeSection) {
                        await store.refreshPropertyRows()
                    }
                } else {
                    if preferences.layoutMode != .editorOnly {
                        NoteListView(
                            store: store,
                            theme: theme,
                            hasLeadingTrafficLights: preferences.layoutMode == .listAndEditor,
                            onOpenInNewWindow: { noteID in
                                openWindow(id: "detached-note", value: noteID)
                            },
                            searchFieldFocused: $searchFocused
                        )
                        .frame(width: listWidth)
                        .transition(.move(edge: .leading))

                        PaneDragDivider(width: $listWidth, minWidth: 210, maxWidth: 460, color: theme.hairlineColor)
                    }

                    EditorPaneView(
                        store: store,
                        session: store.primarySession,
                        theme: theme,
                        hasLeadingTrafficLights: preferences.layoutMode == .editorOnly,
                        isAddingProperty: $isAddingProperty,
                        onOpenInNewWindow: { noteID in
                            openWindow(id: "detached-note", value: noteID)
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if let splitSession = store.splitSession {
                        PaneDragDivider(width: $splitWidth, minWidth: 300, maxWidth: 720, color: theme.hairlineColor, invertDrag: true)

                        EditorPaneView(
                            store: store,
                            session: splitSession,
                            theme: theme,
                            hasLeadingTrafficLights: false,
                            isSplitPane: true,
                            onOpenInNewWindow: { noteID in
                                openWindow(id: "detached-note", value: noteID)
                            },
                            onCloseSplit: {
                                Task { await store.closeSplit() }
                            }
                        )
                        .frame(width: splitWidth)
                    }
                }
            }
            .preferredColorScheme(theme.isDark ? .dark : .light)

            if store.showQuickOpen {
                QuickOpenView(store: store, theme: theme)
                    .transition(.opacity)
            }

            if let errorMessage = store.errorMessage {
                VStack {
                    HStack(spacing: 10) {
                        Text(errorMessage)
                            .font(.system(size: 12))
                            .lineLimit(2)
                        Spacer()
                        Button {
                            store.errorMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(theme.sidebarBgColor)
                            .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
                    )
                    .foregroundStyle(theme.sidebarTextColor)
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    Spacer()
                }
            }

            if let toast = store.toast {
                VStack {
                    Spacer()
                    HStack(spacing: 12) {
                        Text(toast.message)
                            .font(.system(size: 12.5))
                        if let label = toast.undoLabel, let undo = toast.onUndo {
                            Button(label) {
                                store.toast = nil
                                undo()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(theme.sidebarAccentColor)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        Capsule()
                            .fill(theme.sidebarBgColor)
                            .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
                    )
                    .foregroundStyle(theme.sidebarTextColor)
                    .padding(.bottom, 18)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .userActivity(EngramHandoff.viewNoteActivityType, isActive: store.activeNote != nil) { activity in
            if let note = store.activeNote {
                activity.title = note.displayTitle
                activity.userInfo = ["noteID": note.id]
                activity.isEligibleForHandoff = true
            }
        }
        .onChange(of: searchFocusToken) { _, _ in
            searchFocused = true
        }
        .sheet(isPresented: $store.showSetPasswordForLock) {
            LockPasswordSetupSheet(store: store)
        }
        .sheet(isPresented: $store.showUnlockForLock) {
            LockUnlockSheet(store: store)
        }
        .sheet(isPresented: $showVersionHistory) {
            if let note = store.activeNote {
                VersionHistorySheet(
                    noteTitle: note.displayTitle,
                    currentBody: store.primarySession.currentBody,
                    revisions: historyRevisions,
                    theme: theme,
                    loadRevisionBody: { revID in
                        await store.fetchRevisionBody(id: revID)
                    },
                    onRestore: { revID in
                        showVersionHistory = false
                        Task { await store.restoreRevision(id: revID) }
                    },
                    onDismiss: { showVersionHistory = false }
                )
            }
        }
        .sheet(isPresented: $showSaveSearchSheet) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Save Search")
                    .font(.headline)
                TextField("Name", text: $saveSearchName)
                    .onSubmit { commitSaveSearch() }
                HStack {
                    Spacer()
                    Button("Cancel") {
                        saveSearchName = ""
                        showSaveSearchSheet = false
                    }
                    .keyboardShortcut(.cancelAction)
                    Button("Save") { commitSaveSearch() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(saveSearchName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 300)
        }
        .sheet(isPresented: $showSketchMenuSheet) {
            SketchCanvasSheet(
                initialDocument: SketchDocument(),
                theme: theme,
                onSave: { doc, _ in
                    showSketchMenuSheet = false
                    Task { await store.primarySession.attachSketch(doc) }
                },
                onCancel: { showSketchMenuSheet = false }
            )
        }
        .sheet(isPresented: $showAudioMenuSheet) {
            AudioRecorderSheet(
                theme: theme,
                onComplete: { data, transcript in
                    showAudioMenuSheet = false
                    Task { await store.primarySession.attachAudioData(data, transcript: transcript) }
                },
                onCancel: { showAudioMenuSheet = false }
            )
        }
        .animation(.easeOut(duration: 0.14), value: store.showQuickOpen)
        .animation(.easeOut(duration: 0.16), value: store.toast?.id)
    }

    private func commitSaveSearch() {
        let name = saveSearchName.trimmingCharacters(in: .whitespaces)
        saveSearchName = ""
        showSaveSearchSheet = false
        guard !name.isEmpty else { return }
        Task { await store.saveCurrentSearch(name: name) }
    }
}

// MARK: - Auxiliary Windows (Graph, Quick Capture, Detached Note)

struct GraphWindowHostView: View {
    @Bindable var store: LibraryStore
    @Bindable var preferences: AppPreferences
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var nodes: [GraphNode] = []
    @State private var edges: [GraphEdge] = []

    var body: some View {
        let theme = preferences.activeTheme(for: systemColorScheme)
        KnowledgeGraphView(
            nodes: nodes,
            edges: edges,
            activeNodeID: store.activeNote?.id,
            theme: theme,
            onSelectNode: { id in
                Task { await store.selectNote(id: id) }
            }
        )
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .task(id: store.noteSummaries.count) {
            let data = await store.loadGraphData()
            nodes = data.nodes
            edges = data.edges
        }
    }
}

struct QuickCaptureWindowHostView: View {
    @Bindable var store: LibraryStore
    @Bindable var preferences: AppPreferences
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = preferences.activeTheme(for: systemColorScheme)
        QuickCaptureWindowView(
            theme: theme,
            onSave: { body in
                dismiss()
                Task {
                    await store.createNewNote(body: body, focusEditor: false)
                }
            },
            onCancel: { dismiss() }
        )
        .preferredColorScheme(theme.isDark ? .dark : .light)
    }
}

struct DetachedNoteWindowView: View {
    let noteID: String
    @Bindable var store: LibraryStore
    @Bindable var preferences: AppPreferences
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.openWindow) private var openWindow
    @State private var session: EditorSession? = nil

    var body: some View {
        let theme = preferences.activeTheme(for: systemColorScheme)
        Group {
            if let session {
                EditorPaneView(
                    store: store,
                    session: session,
                    theme: theme,
                    hasLeadingTrafficLights: false,
                    isDetachedWindow: true,
                    onOpenInNewWindow: { id in
                        openWindow(id: "detached-note", value: id)
                    }
                )
            } else {
                Color.clear
            }
        }
        .background(theme.editorBgColor)
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .navigationTitle(session?.note?.displayTitle ?? "")
        .task {
            let s = store.makeDetachedSession(noteID: noteID)
            session = s
            await s.loadNote(id: noteID)
        }
        .onDisappear {
            if let session {
                Task { await store.releaseDetachedSession(session) }
            }
        }
    }
}

// MARK: - Password Sheets & Pane Divider

private struct LockPasswordSetupSheet: View {
    @Bindable var store: LibraryStore
    @State private var password = ""
    @State private var confirm = ""
    @State private var hint = ""

    var body: some View {
        let strength = VaultCrypto.estimateStrength(password)
        VStack(alignment: .leading, spacing: 12) {
            Text("Set Note Password")
                .font(.headline)
            SecureField("Password", text: $password)
            SecureField("Confirm Password", text: $confirm)
            TextField("Hint", text: $hint)
            if !password.isEmpty && strength.score <= 1 {
                Text("Easy to guess")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") {
                    store.pendingLockNoteID = nil
                    store.showSetPasswordForLock = false
                }
                .keyboardShortcut(.cancelAction)
                Button("Set Password") {
                    Task {
                        if let (rec, key) = try? VaultCrypto.createVaultKey(password: password, hint: hint.isEmpty ? nil : hint) {
                            try? await store.engine.writer.saveVaultKey(rec)
                            store.unlockedKeyring[rec.keyID] = key
                            store.notifyVaultKeyChanged(keyID: rec.keyID)
                            if store.preferences.touchIDEnabled {
                                try? BiometricVaultCache.storeCachedKey(key, keyID: rec.keyID)
                            }
                            let targetID = store.pendingLockNoteID
                            store.pendingLockNoteID = nil
                            store.showSetPasswordForLock = false
                            if let targetID {
                                await store.lockNote(id: targetID)
                            }
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty || password != confirm)
            }
        }
        .padding(20)
        .frame(width: 320)
    }
}

private struct LockUnlockSheet: View {
    @Bindable var store: LibraryStore
    @State private var password = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Unlock")
                .font(.headline)
            SecureField("Password", text: $password)
                .onSubmit { submit() }
            if failed {
                Text("Incorrect password")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") {
                    store.pendingLockNoteID = nil
                    store.showUnlockForLock = false
                }
                .keyboardShortcut(.cancelAction)
                Button("Unlock") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 300)
    }

    private func submit() {
        let pwd = password
        password = ""
        Task {
            if await store.unlockVault(password: pwd) {
                let targetID = store.pendingLockNoteID
                store.pendingLockNoteID = nil
                store.showUnlockForLock = false
                if let targetID {
                    await store.lockNote(id: targetID)
                }
            } else {
                failed = true
            }
        }
    }
}

/// Whisper-quiet 0.5pt pane splitter with 7pt drag hit target and subtle hover accent.
private struct PaneDragDivider: View {
    @Binding var width: CGFloat
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let color: Color
    var invertDrag: Bool = false

    @State private var startWidth: CGFloat? = nil
    @State private var isHovering: Bool = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(isHovering || startWidth != nil ? color : color.opacity(0.65))
                .frame(width: isHovering || startWidth != nil ? 1.0 : 0.5)
            Color.clear.frame(width: 7)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            isHovering = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(coordinateSpace: .global)
                .onChanged { value in
                    if startWidth == nil { startWidth = width }
                    let delta = invertDrag ? -value.translation.width : value.translation.width
                    let proposed = (startWidth ?? width) + delta
                    width = min(max(proposed, minWidth), maxWidth)
                }
                .onEnded { _ in
                    startWidth = nil
                }
        )
    }
}
