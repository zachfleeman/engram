import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import EngramCore
import EngramEditor

struct IOSEditorView: View {
    @Bindable var store: LibraryStore
    @Bindable var session: EditorSession
    let theme: EngramTheme

    @State private var showInfoSheet = false
    @State private var showSketchSheet = false
    @State private var showAudioSheet = false
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var showAttachChooser = false
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var showVersionHistory = false
    @State private var historyRevisions: [NoteRevision] = []
    @State private var showConflictSheet = false
    @State private var conflictOriginalNote: Note? = nil
    @State private var isAddingProperty = false
    @State private var canvasDocument: CanvasDocument? = nil
    @State private var canvasNoteID: String? = nil
    @State private var unlockPassword = ""
    @State private var failedUnlockCount = 0

    var body: some View {
        let explicitScheme: ColorScheme? = store.preferences.followSystemAppearance ? nil : (theme.isDark ? .dark : .light)
        let canSwipeForInfo: Bool = {
            guard let note = session.note, !showInfoSheet else { return false }
            return !note.locked || session.isUnlockedLockedNote
        }()

        Group {
            if let note = session.note {
                let isUnlocked = !note.locked || session.isUnlockedLockedNote
                if note.locked && !isUnlocked {
                    lockedScreen(for: note)
                } else if session.hasCanvasAttachment {
                    if canvasNoteID == note.id, let canvasDoc = canvasDocument {
                        let canvasNotes = store.allNoteTitles.map {
                            CanvasNoteItem(id: $0.id, title: $0.title, filePath: "\($0.title).md")
                        }
                        SpatialCanvasView(
                            document: canvasDoc,
                            availableNotes: canvasNotes,
                            theme: theme,
                            onOpenNote: { target in
                                openCanvasNoteTarget(target, availableNotes: canvasNotes)
                            },
                            onSave: { updated in
                                guard canvasNoteID == note.id else { return }
                                canvasDocument = updated
                                Task { await store.saveCanvasDocument(updated, for: note.id) }
                            }
                        )
                        .id(note.id)
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(theme.editorBgColor.ignoresSafeArea())
                    }
                } else {
                    VStack(spacing: 0) {
                        if note.isConflict {
                            conflictBanner(for: note)
                        }

                        PropertiesBarView(
                            properties: session.parsedDoc.properties,
                            isReadOnly: !session.isEditable,
                            isAddingProperty: $isAddingProperty,
                            theme: theme,
                            onSetProperty: { key, value in
                                session.applyPropertyMutation { FrontMatterParser.setProperty(key: key, value: value, in: $0) }
                            },
                            onAddProperty: { key, value in
                                session.applyPropertyMutation { FrontMatterParser.addProperty(key: key, value: value, in: $0) }
                            },
                            onRemoveProperty: { key in
                                session.applyPropertyMutation { FrontMatterParser.removeProperty(key: key, in: $0) }
                            }
                        )

                        EngramMarkdownEditor(
                            noteID: note.id + (session.isUnlockedLockedNote ? "-unlocked" : ""),
                            externalRevision: session.externalRevision,
                            initialText: session.currentBody,
                            initialFoldedKeys: session.foldKeys,
                            theme: theme,
                            typography: store.preferences.typography,
                            isReadOnly: !session.isEditable,
                            vimModeEnabled: false,
                            isAutocompleteOpen: session.autocompleteTrigger != nil,
                            searchHighlightTerms: store.parsedSearchQuery.highlightTerms,
                            editorController: session.editorController,
                            attachmentResolver: { filename in session.resolveInlineAttachment(filename) },
                            embedResolver: { targetNote, targetHeading in
                                session.resolveEmbed(targetNote: targetNote, targetHeading: targetHeading)
                            },
                            onCommitSketchUpdate: { filename, updatedSketch in
                                Task { await session.updateSketch(filename: filename, document: updatedSketch) }
                            },
                            onTextChanged: { text, doc in
                                session.handleTextChanged(noteID: note.id, newBody: text, parsed: doc)
                            },
                            onNavigate: { event in
                                Task { await store.handleEditorNavigation(event, in: session) }
                            },
                            onToggleFold: { key, folded in
                                session.handleToggleFold(foldKey: key, folded: folded)
                            },
                            onAutocompleteChanged: { trigger in
                                session.autocompleteTrigger = trigger
                                if case let .wikiHeading(noteTitle) = trigger?.kind {
                                    session.loadAutocompleteHeadings(forNoteTitle: noteTitle)
                                }
                            },
                            onActiveHeadingChanged: { headingID in
                                session.activeHeadingID = headingID
                            },
                            onCodeBlockCopied: {
                                store.showToast("Copied code")
                            },
                            onAttachFiles: { urls in
                                Task { await session.attachFiles(urls) }
                            },
                            onAttachImageData: { data, name in
                                Task { await session.attachImageData(data, suggestedFilename: name) }
                            },
                            onRequestSketch: { showSketchSheet = true },
                            onRequestAudio: { showAudioSheet = true },
                            onRequestAttachMedia: { showAttachChooser = true }
                        )
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            if let trigger = session.autocompleteTrigger {
                                autocompleteBar(for: trigger)
                            }
                        }
                    }
                    .background(theme.editorBgColor.ignoresSafeArea())
                }
            } else {
                ContentUnavailableView("Select a Note", systemImage: "note.text")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.editorBgColor.ignoresSafeArea())
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(theme.isDark ? .dark : .light, for: .navigationBar)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .toolbar { editorToolbar }
        .background {
            RightEdgePanInstaller(isEnabled: canSwipeForInfo) {
                showInfoSheet = true
            }
            .allowsHitTesting(false)
        }
        .task(id: "\(session.note?.id ?? "")-\(session.hasCanvasAttachment)-\(session.isUnlockedLockedNote)") {
            canvasDocument = nil
            canvasNoteID = nil
            guard let note = session.note, session.hasCanvasAttachment else { return }
            let targetID = note.id
            let loaded = await store.loadCanvasDocument(for: targetID)
            guard !Task.isCancelled, session.note?.id == targetID else { return }
            canvasDocument = loaded
            canvasNoteID = loaded != nil ? targetID : nil
        }
        .confirmationDialog("Attach", isPresented: $showAttachChooser) {
            Button("Photo Library") { showPhotoPicker = true }
            Button("Files") { showFileImporter = true }
            Button("Cancel", role: .cancel) {}
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            selectedPhotoItem = nil
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    await session.attachImageData(data, suggestedFilename: "photo.jpg")
                }
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result {
                Task {
                    var copied: [URL] = []
                    for url in urls {
                        let started = url.startAccessingSecurityScopedResource()
                        defer { if started { url.stopAccessingSecurityScopedResource() } }
                        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
                        try? FileManager.default.removeItem(at: tmp)
                        if (try? FileManager.default.copyItem(at: url, to: tmp)) != nil {
                            copied.append(tmp)
                        }
                    }
                    if !copied.isEmpty {
                        await session.attachFiles(copied)
                    }
                }
            }
        }
        .sheet(isPresented: $showInfoSheet) {
            if let note = session.note {
                IOSNoteInfoSheet(store: store, session: session, note: note, theme: theme)
                    .preferredColorScheme(explicitScheme)
                    .tint(theme.accentColor)
            }
        }
        .sheet(isPresented: $showSketchSheet) {
            SketchCanvasSheet(
                initialDocument: SketchDocument(),
                theme: theme,
                onSave: { doc, _ in
                    showSketchSheet = false
                    Task { await session.attachSketch(doc) }
                },
                onCancel: { showSketchSheet = false }
            )
            .preferredColorScheme(explicitScheme)
            .tint(theme.accentColor)
        }
        .sheet(isPresented: $showAudioSheet) {
            AudioRecorderSheet(
                theme: theme,
                onComplete: { data, transcript in
                    showAudioSheet = false
                    Task { await session.attachAudioData(data, transcript: transcript) }
                },
                onCancel: { showAudioSheet = false }
            )
            .preferredColorScheme(explicitScheme)
            .tint(theme.accentColor)
        }
        .sheet(isPresented: $showVersionHistory) {
            if let note = session.note {
                VersionHistorySheet(
                    noteTitle: note.displayTitle,
                    currentBody: session.currentBody,
                    revisions: historyRevisions,
                    theme: theme,
                    loadRevisionBody: { revID in await store.fetchRevisionBody(id: revID) },
                    onRestore: { revID in
                        showVersionHistory = false
                        Task { await store.restoreRevision(id: revID) }
                    },
                    onDismiss: { showVersionHistory = false }
                )
                .preferredColorScheme(explicitScheme)
                .tint(theme.accentColor)
            }
        }
        .sheet(isPresented: $showConflictSheet) {
            if let note = session.note {
                ConflictCompareSheet(
                    originalTitle: conflictOriginalNote?.displayTitle ?? "Original",
                    originalBody: conflictOriginalNote?.body ?? "",
                    copyTitle: note.displayTitle,
                    copyBody: session.currentBody,
                    theme: theme,
                    onKeepOriginal: {
                        showConflictSheet = false
                        Task { await store.resolveConflict(conflictNoteID: note.id, originalNoteID: note.conflictOf, keepCopy: false, keepBoth: false) }
                    },
                    onKeepCopy: {
                        showConflictSheet = false
                        Task { await store.resolveConflict(conflictNoteID: note.id, originalNoteID: note.conflictOf, keepCopy: true, keepBoth: false) }
                    },
                    onKeepBoth: {
                        showConflictSheet = false
                        Task { await store.resolveConflict(conflictNoteID: note.id, originalNoteID: note.conflictOf, keepCopy: false, keepBoth: true) }
                    },
                    onDismiss: { showConflictSheet = false }
                )
                .preferredColorScheme(explicitScheme)
                .tint(theme.accentColor)
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        if let note = session.note {
            let isUnlocked = !note.locked || session.isUnlockedLockedNote
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !store.backHistory.isEmpty {
                    Button {
                        Task { await store.goBack() }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 15.5, weight: .medium))
                            .foregroundStyle(theme.dimTextColor)
                    }
                    .accessibilityLabel("Previous Note")
                }

                if isUnlocked {
                    Button {
                        showInfoSheet = true
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(theme.dimTextColor)
                    }
                    .accessibilityLabel("Note Info")
                }

                Menu {
                    noteActionsMenuContent(for: note, isUnlocked: isUnlocked)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(theme.dimTextColor)
                }
            }
        }
    }

    @ViewBuilder
    private func noteActionsMenuContent(for note: Note, isUnlocked: Bool) -> some View {
        Button(note.pinned ? "Unpin" : "Pin") {
            Task { await store.togglePin(noteIDs: [note.id]) }
        }
        Toggle("Read-Only", isOn: Binding(
            get: { note.readOnly },
            set: { next in Task { await store.setReadOnly(noteIDs: [note.id], readOnly: next) } }
        ))
        if isUnlocked && session.isEditable {
            Divider()
            Button("Attach Photo…") { showPhotoPicker = true }
            Button("Attach File…") { showFileImporter = true }
            Button("New Sketch") { showSketchSheet = true }
            Button("Record Audio") { showAudioSheet = true }
            Button("Add Property") { isAddingProperty = true }
        }
        Divider()
        if note.locked {
            if session.isUnlockedLockedNote {
                Button("Lock All") { Task { await store.lockSessionNow() } }
                Button("Remove Lock") { Task { await store.permanentlyRemoveLock(noteID: note.id) } }
            }
        } else {
            Button("Lock") { Task { await store.lockNote(id: note.id) } }
        }
        if isUnlocked {
            ShareLink(item: session.currentBody, subject: Text(note.displayTitle)) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
            Button("Version History…") {
                Task {
                    historyRevisions = await store.fetchRevisions(forNoteID: note.id)
                    showVersionHistory = true
                }
            }
            Button("Print…") {
                Task {
                    try? await EngramPrintController.printNote(
                        note,
                        bodyOverride: note.locked ? session.currentBody : nil,
                        attachments: session.attachments,
                        blobStore: store.engine.blobStore,
                        theme: theme
                    )
                }
            }
            Menu("Copy As") {
                ForEach(CopyAsFormat.allCases, id: \.self) { fmt in
                    Button(fmt.label) {
                        var effective = note
                        if note.locked { effective.body = session.currentBody }
                        EngramClipboardExporter.copyAs(
                            format: fmt,
                            note: effective,
                            attachments: session.attachments,
                            blobStore: store.engine.blobStore,
                            theme: theme
                        )
                        store.showToast("Copied as \(fmt.label)")
                    }
                }
            }
        }
        Divider()
        Button("Duplicate") { Task { await store.duplicateNote(id: note.id) } }
        Button("Copy Link") {
            UIPasteboard.general.string = "engram://open-note?id=\(note.id)"
            store.showToast("Copied link")
        }
        Divider()
        Button(note.archived ? "Unarchive" : "Archive") {
            Task { await store.setArchived(noteIDs: [note.id], archived: !note.archived) }
        }
        Button("Move to Trash", role: .destructive) {
            Task { await store.setTrashed(noteIDs: [note.id], trashed: true) }
        }
    }

    // MARK: - Locked Screen (Face ID / Touch ID + Password)

    private func lockedScreen(for note: Note) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "lock")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(theme.dimTextColor)
            Text(note.displayTitle)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(theme.headingColor)

            HStack(spacing: 10) {
                SecureField("Password", text: $unlockPassword)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                    .onSubmit { attemptUnlock() }

                if store.preferences.touchIDEnabled && BiometricVaultCache.canUseTouchID() {
                    Button {
                        Task { await attemptBiometricUnlock() }
                    } label: {
                        Image(systemName: BiometricVaultCache.biometrySystemImage())
                            .font(.system(size: 22))
                    }
                    .tint(theme.accentColor)
                }
            }

            Button {
                attemptUnlock()
            } label: {
                Text("Unlock")
                    .foregroundStyle(theme.onAccentColor)
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accentColor)
            .disabled(unlockPassword.isEmpty)

            if failedUnlockCount > 0 {
                if let hint = store.vaultHint, !hint.isEmpty {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(theme.dimTextColor)
                } else {
                    Text("Incorrect password")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.editorBgColor.ignoresSafeArea())
        .task(id: note.id) {
            failedUnlockCount = 0
            guard store.suppressAutoBiometricNoteID != note.id else { return }
            if store.preferences.touchIDEnabled && BiometricVaultCache.canUseTouchID() {
                await attemptBiometricUnlock()
            }
        }
    }

    private func attemptUnlock() {
        let pwd = unlockPassword
        unlockPassword = ""
        guard !pwd.isEmpty else { return }
        Task {
            let ok = await store.unlockVault(password: pwd)
            if ok { failedUnlockCount = 0 } else { failedUnlockCount += 1 }
        }
    }

    private func attemptBiometricUnlock() async {
        let result = await store.unlockVaultWithTouchID()
        if result == .unlocked { failedUnlockCount = 0 }
        else if result == .failed { failedUnlockCount += 1 }
    }

    // MARK: - Conflict Banner & Autocomplete Bar

    private func conflictBanner(for note: Note) -> some View {
        HStack(spacing: 10) {
            Text("Conflicted copy")
                .font(.system(size: 13, weight: .medium))
            Spacer()
            if let orig = note.conflictOf {
                Button("Compare") {
                    Task {
                        conflictOriginalNote = try? await store.engine.reader.fetchNote(id: orig)
                        showConflictSheet = true
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(theme.warningColor.opacity(0.14))
    }

    @ViewBuilder
    private func autocompleteBar(for trigger: AutocompleteTrigger) -> some View {
        let items = autocompleteSuggestions(for: trigger)
        if !items.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(items, id: \.id) { item in
                        Button {
                            session.editorController.applyCompletion(replaceRange: trigger.replaceRange, insertion: item.insertion)
                            session.autocompleteTrigger = nil
                        } label: {
                            Text(item.label)
                                .font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(theme.selectionBgColor))
                                .foregroundStyle(theme.textColor)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
            .background(theme.listBgColor)
            .overlay(alignment: .top) {
                Rectangle().fill(theme.hairlineColor).frame(height: 0.5)
            }
        }
    }

    private func openCanvasNoteTarget(_ target: String, availableNotes: [CanvasNoteItem]) {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let strippedName: String = {
            let lastComponent = (trimmed as NSString).lastPathComponent
            if lastComponent.lowercased().hasSuffix(".md") {
                return String(lastComponent.dropLast(3))
            }
            return lastComponent
        }()

        if let matched = availableNotes.first(where: {
            $0.id == trimmed
                || $0.filePath == trimmed
                || $0.filePath.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.title == trimmed
                || $0.title.caseInsensitiveCompare(strippedName) == .orderedSame
        }) {
            Task { await store.selectNote(id: matched.id) }
            return
        }

        Task {
            if let byID = try? await store.engine.reader.fetchNote(id: trimmed) {
                await store.selectNote(id: byID.id)
            } else if let byTitle = try? await store.engine.reader.fetchNoteByTitleOrAlias(strippedName) {
                await store.selectNote(id: byTitle.id)
            }
        }
    }

    private func autocompleteSuggestions(for trigger: AutocompleteTrigger) -> [(id: String, label: String, insertion: String)] {
        let q = trigger.query.lowercased()
        switch trigger.kind {
        case .tag:
            return store.allTags
                .filter { q.isEmpty || $0.path.lowercased().contains(q) }
                .prefix(8)
                .map { t in
                    let ins = t.path.contains(" ") ? "#\(t.path)# " : "#\(t.path) "
                    return ("tag:\(t.path)", "#\(t.path)", ins)
                }
        case .wikiNote:
            return store.allNoteTitlesAndAliases
                .filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.aliases.contains { $0.lowercased().contains(q) } }
                .prefix(8)
                .map { ("note:\($0.id)", $0.title, "[[\($0.title)]]") }
        case let .wikiHeading(noteTitle):
            let headings = noteTitle.isEmpty ? session.parsedDoc.headings : session.autocompleteTargetHeadings
            return headings
                .filter { q.isEmpty || $0.text.lowercased().contains(q) }
                .prefix(8)
                .map { h in
                    let ins = noteTitle.isEmpty ? "[[/\(h.text)]]" : "[[\(noteTitle)/\(h.text)]]"
                    return ("h:\(h.id)", h.text, ins)
                }
        case .emoji:
            return EmojiCatalog.search(q, limit: 8).map { ("em:\($0.shortcode)", "\($0.emoji) \($0.shortcode)", $0.emoji) }
        }
    }
}

// MARK: - iOS Note Info / TOC / Backlinks Sheet

private struct IOSNoteInfoSheet: View {
    @Bindable var store: LibraryStore
    @Bindable var session: EditorSession
    let note: Note
    let theme: EngramTheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 0) {
                        statTile("\(note.wordCount)", label: note.wordCount == 1 ? "Word" : "Words")
                        statTile("\(note.charCount)", label: "Characters")
                        statTile("\(max(1, note.readingTimeMinutes)) min", label: "Read Time")
                    }
                    .padding(.vertical, 6)

                    if note.totalTodos > 0 {
                        LabeledContent("Tasks", value: "\(note.todoDone) of \(note.totalTodos)")
                    }
                    LabeledContent("Modified", value: Date(timeIntervalSince1970: Double(note.modifiedAt) / 1000).formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Created", value: Date(timeIntervalSince1970: Double(note.createdAt) / 1000).formatted(date: .abbreviated, time: .shortened))
                }

                if !session.parsedDoc.headings.isEmpty {
                    Section("Table of Contents") {
                        ForEach(session.parsedDoc.headings) { h in
                            Button {
                                dismiss()
                                session.activeHeadingID = h.id
                                session.editorController.scrollToRange(h.range)
                            } label: {
                                Text(h.text)
                                    .font(.system(size: h.level == 1 ? 15.5 : 14.5, weight: session.activeHeadingID == h.id ? .semibold : .regular))
                                    .foregroundStyle(session.activeHeadingID == h.id ? theme.accentColor : .primary)
                                    .padding(.leading, CGFloat(max(0, h.level - 1)) * 12)
                            }
                        }
                    }
                }

                if !session.backlinks.isEmpty {
                    Section("Backlinks") {
                        ForEach(session.backlinks) { match in
                            Button {
                                dismiss()
                                Task { await store.selectNote(id: match.noteID) }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(match.noteTitle).font(.system(size: 15, weight: .medium)).foregroundStyle(.primary)
                                    Text(match.contextLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                        }
                    }
                }

                if !session.unlinkedMentions.isEmpty {
                    Section("Mentions") {
                        ForEach(session.unlinkedMentions) { match in
                            HStack {
                                Button {
                                    dismiss()
                                    Task { await store.selectNote(id: match.noteID) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(match.noteTitle).font(.system(size: 15, weight: .medium)).foregroundStyle(.primary)
                                        Text(match.contextLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                                Spacer()
                                Button("Link") {
                                    Task { await store.convertUnlinkedMention(match) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func statTile(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 20, weight: .semibold))
                .monospacedDigit()
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Non-Blocking Right-Edge Screen Pan Recognizer

private struct RightEdgePanInstaller: UIViewRepresentable {
    var isEnabled: Bool
    var onSwipeInward: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onSwipeInward: onSwipeInward)
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onWindowChange = { [weak coordinator = context.coordinator] anchor in
            coordinator?.attachIfNeeded(from: anchor)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onSwipeInward = onSwipeInward
        context.coordinator.attachIfNeeded(from: uiView)
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        uiView.onWindowChange = nil
        coordinator.detach()
    }

    final class AnchorView: UIView {
        var onWindowChange: ((AnchorView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool {
            didSet { recognizer?.isEnabled = isEnabled }
        }
        var onSwipeInward: () -> Void
        private weak var attachedView: UIView?
        private var recognizer: UIScreenEdgePanGestureRecognizer?
        private var didTrigger = false

        init(isEnabled: Bool, onSwipeInward: @escaping () -> Void) {
            self.isEnabled = isEnabled
            self.onSwipeInward = onSwipeInward
        }

        func attachIfNeeded(from anchor: UIView) {
            guard anchor.window != nil else {
                detach()
                return
            }
            let target = Self.findHostView(for: anchor)
            guard target !== attachedView else {
                recognizer?.isEnabled = isEnabled
                return
            }
            detach()
            guard let target else { return }

            let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
            pan.edges = .right
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            pan.isEnabled = isEnabled
            pan.delegate = self
            target.addGestureRecognizer(pan)
            attachedView = target
            recognizer = pan
        }

        func detach() {
            if let recognizer, let attachedView {
                attachedView.removeGestureRecognizer(recognizer)
            }
            recognizer = nil
            attachedView = nil
            didTrigger = false
        }

        private static func findHostView(for view: UIView) -> UIView? {
            var responder: UIResponder? = view.next
            while let current = responder {
                if let vc = current as? UIViewController {
                    return vc.view
                }
                responder = current.next
            }
            return view.window
        }

        @objc private func handleEdgePan(_ pan: UIScreenEdgePanGestureRecognizer) {
            guard isEnabled else { return }
            let translation = pan.translation(in: pan.view)
            let velocity = pan.velocity(in: pan.view)
            switch pan.state {
            case .began:
                didTrigger = false
            case .changed:
                if !didTrigger,
                   translation.x < -44,
                   abs(translation.x) > abs(translation.y) * 1.4 {
                    didTrigger = true
                    onSwipeInward()
                }
            case .ended:
                if !didTrigger,
                   (translation.x < -36 || velocity.x < -300),
                   abs(translation.x) > abs(translation.y) * 1.4 {
                    didTrigger = true
                    onSwipeInward()
                }
                didTrigger = false
            case .cancelled, .failed:
                didTrigger = false
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let pan = gestureRecognizer as? UIScreenEdgePanGestureRecognizer else {
                return false
            }
            let velocity = pan.velocity(in: pan.view)
            let translation = pan.translation(in: pan.view)
            if abs(translation.x) > 1 || abs(translation.y) > 1 {
                return translation.x < 0 && abs(translation.x) > abs(translation.y) * 1.2
            }
            return velocity.x < 0 && abs(velocity.x) > abs(velocity.y) * 1.2
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
