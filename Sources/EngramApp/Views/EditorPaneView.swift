import SwiftUI
import AppKit
import EngramCore
import EngramEditor

struct EditorPaneView: View {
    @Bindable var store: LibraryStore
    @Bindable var session: EditorSession
    let theme: EngramTheme
    let hasLeadingTrafficLights: Bool
    var isSplitPane: Bool = false
    var isDetachedWindow: Bool = false
    var isAddingProperty: Binding<Bool>? = nil
    let onOpenInNewWindow: (String) -> Void
    var onCloseSplit: (() -> Void)? = nil

    private struct LoadedCanvasState {
        let noteID: String
        var document: CanvasDocument
    }

    @State private var showFormatPopover = false
    @State private var showSketchSheet = false
    @State private var showAudioSheet = false
    @State private var showConflictSheet = false
    @State private var showVersionHistorySheet = false
    @State private var versionHistoryRevisions: [NoteRevision] = []
    @State private var conflictOriginalNote: Note? = nil
    @State private var localAddingProperty = false
    @State private var loadedCanvas: LoadedCanvasState? = nil
    @State private var autocompleteIndex = 0
    @State private var unlockPassword = ""
    @State private var failedUnlockCount = 0
    @State private var shakeOffset: CGFloat = 0
    @State private var isMoreMenuHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var addingPropertyBinding: Binding<Bool> {
        isAddingProperty ?? $localAddingProperty
    }

    private var canvasLoadKey: String {
        "\(session.note?.id ?? "")|\(session.hasCanvasAttachment)"
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if !isDetachedWindow {
                    editorTopBar
                }

                if !isSplitPane && !isDetachedWindow && store.selectedNoteIDs.count > 1 {
                    VStack {
                        Spacer()
                        Text("\(store.selectedNoteIDs.count) notes")
                            .font(.system(size: 14))
                            .foregroundStyle(theme.dimTextColor)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let note = session.note {
                    let isUnlockedLockedNote = session.isUnlockedLockedNote
                    if note.locked && !isUnlockedLockedNote {
                        lockedNoteScreen(for: note)
                    } else if session.hasCanvasAttachment {
                        if let loaded = loadedCanvas, loaded.noteID == note.id {
                            let availableNotes = store.allNoteTitles.map {
                                CanvasNoteItem(id: $0.id, title: $0.title, filePath: "\($0.title).md")
                            }
                            SpatialCanvasView(
                                document: loaded.document,
                                availableNotes: availableNotes,
                                theme: theme,
                                onOpenNote: { reference in
                                    openCanvasNoteReference(reference, availableNotes: availableNotes)
                                },
                                onSave: { updated in
                                    guard session.note?.id == note.id else { return }
                                    loadedCanvas = LoadedCanvasState(noteID: note.id, document: updated)
                                    Task { await store.saveCanvasDocument(updated, for: note.id) }
                                }
                            )
                            .id(note.id)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        if note.isConflict {
                            conflictBanner(for: note)
                        }

                        // Quiet YAML frontmatter Properties bar (invisible until frontmatter exists or user adds one)
                        PropertiesBarView(
                            properties: session.parsedDoc.properties,
                            isReadOnly: !session.isEditable,
                            isAddingProperty: addingPropertyBinding,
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

                        ZStack(alignment: .topLeading) {
                            let initialText = session.currentBody
                            EngramMarkdownEditor(
                                noteID: note.id + (isUnlockedLockedNote ? "-unlocked" : ""),
                                externalRevision: session.externalRevision,
                                initialText: initialText,
                                initialFoldedKeys: session.foldKeys,
                                theme: theme,
                                typography: store.preferences.typography,
                                isReadOnly: !session.isEditable,
                                vimModeEnabled: store.preferences.vimModeEnabled,
                                isAutocompleteOpen: session.autocompleteTrigger != nil,
                                searchHighlightTerms: store.parsedSearchQuery.highlightTerms,
                                editorController: session.editorController,
                                attachmentResolver: { filename in
                                    session.resolveInlineAttachment(filename)
                                },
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
                                    autocompleteIndex = 0
                                    if case let .wikiHeading(noteTitle) = trigger?.kind {
                                        session.loadAutocompleteHeadings(forNoteTitle: noteTitle)
                                    }
                                },
                                onAutocompleteKeyCommand: { cmd in
                                    handleAutocompleteKey(cmd)
                                },
                                onActiveHeadingChanged: { headingID in
                                    session.activeHeadingID = headingID
                                },
                                onCopyHeadingLink: { headingText in
                                    let pb = NSPasteboard.general
                                    pb.clearContents()
                                    pb.setString(Self.headingURLString(title: note.title, heading: headingText), forType: .string)
                                },
                                onCodeBlockCopied: nil,
                                onAttachFiles: { urls in
                                    Task { await session.attachFiles(urls) }
                                },
                                onAttachImageData: { data, name in
                                    Task { await session.attachImageData(data, suggestedFilename: name) }
                                }
                            )

                            if let trigger = session.autocompleteTrigger {
                                autocompleteOverlay(for: trigger)
                            }
                        }
                    }
                } else {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(theme.editorBgColor)
        }
        .focusedValue(\.activeEditorSession, session)
        .task(id: canvasLoadKey) {
            if let note = session.note, session.hasCanvasAttachment {
                let targetID = note.id
                if loadedCanvas?.noteID != targetID {
                    loadedCanvas = nil
                }
                let doc = await store.loadCanvasDocument(for: targetID)
                guard !Task.isCancelled, session.note?.id == targetID else { return }
                loadedCanvas = doc.map { LoadedCanvasState(noteID: targetID, document: $0) }
            } else {
                loadedCanvas = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: EditorPaneCommand.triggerAddProperty)) { note in
            guard (note.object as? UUID) == session.id, session.isEditable else { return }
            addingPropertyBinding.wrappedValue = true
        }
        .onReceive(NotificationCenter.default.publisher(for: EditorPaneCommand.triggerSketch)) { note in
            guard (note.object as? UUID) == session.id, session.isEditable else { return }
            showSketchSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: EditorPaneCommand.triggerAudio)) { note in
            guard (note.object as? UUID) == session.id, session.isEditable else { return }
            showAudioSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: EditorPaneCommand.triggerVersionHistory)) { note in
            guard (note.object as? UUID) == session.id,
                  let noteID = session.note?.id,
                  !session.isLazyDraft else { return }
            Task {
                versionHistoryRevisions = await store.fetchRevisions(forNoteID: noteID)
                showVersionHistorySheet = true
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
        }
        .sheet(isPresented: $showVersionHistorySheet) {
            if let note = session.note {
                VersionHistorySheet(
                    noteTitle: note.displayTitle,
                    currentBody: session.currentBody,
                    revisions: versionHistoryRevisions,
                    theme: theme,
                    loadRevisionBody: { revID in
                        await store.fetchRevisionBody(id: revID)
                    },
                    onRestore: { revID in
                        showVersionHistorySheet = false
                        Task { await store.restoreRevision(id: revID) }
                    },
                    onDismiss: { showVersionHistorySheet = false }
                )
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
                        Task {
                            await store.resolveConflict(conflictNoteID: note.id, originalNoteID: note.conflictOf, keepCopy: false, keepBoth: false)
                        }
                    },
                    onKeepCopy: {
                        showConflictSheet = false
                        Task {
                            await store.resolveConflict(conflictNoteID: note.id, originalNoteID: note.conflictOf, keepCopy: true, keepBoth: false)
                        }
                    },
                    onKeepBoth: {
                        showConflictSheet = false
                        Task {
                            await store.resolveConflict(conflictNoteID: note.id, originalNoteID: note.conflictOf, keepCopy: false, keepBoth: true)
                        }
                    },
                    onDismiss: { showConflictSheet = false }
                )
            }
        }
    }

    private func openCanvasNoteReference(_ reference: String, availableNotes: [CanvasNoteItem]) {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let lastComponent = (trimmed as NSString).lastPathComponent
        let stem = lastComponent.lowercased().hasSuffix(".md")
            ? String(lastComponent.dropLast(3))
            : lastComponent

        let resolvedID: String? = {
            if let direct = availableNotes.first(where: { $0.id == trimmed }) {
                return direct.id
            }
            if let byPath = availableNotes.first(where: { $0.filePath.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                return byPath.id
            }
            if let byTitle = availableNotes.first(where: {
                $0.title.caseInsensitiveCompare(trimmed) == .orderedSame
                    || $0.title.caseInsensitiveCompare(stem) == .orderedSame
            }) {
                return byTitle.id
            }
            return nil
        }()

        Task {
            if let resolvedID {
                if isSplitPane || isDetachedWindow {
                    await session.loadNote(id: resolvedID)
                } else {
                    await store.selectNote(id: resolvedID)
                }
                return
            }
            if let found = try? await store.engine.reader.fetchNoteByTitleOrAlias(stem) {
                if isSplitPane || isDetachedWindow {
                    await session.loadNote(id: found.id)
                } else {
                    await store.selectNote(id: found.id)
                }
            } else if (try? await store.engine.reader.fetchNote(id: trimmed)) != nil {
                if isSplitPane || isDetachedWindow {
                    await session.loadNote(id: trimmed)
                } else {
                    await store.selectNote(id: trimmed)
                }
            }
        }
    }

    static func headingURLString(title: String, heading: String) -> String {
        var comps = URLComponents()
        comps.scheme = "engram"
        comps.host = "open-note"
        comps.queryItems = [
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "header", value: heading)
        ]
        if let encoded = comps.percentEncodedQuery {
            comps.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        return comps.string ?? "engram://open-note"
    }

    // MARK: - Top Bar

    private var editorTopBar: some View {
        let sidebarVisible = store.preferences.layoutMode == .allPanes
        let hasHistory = !isSplitPane && (!store.backHistory.isEmpty || !store.forwardHistory.isEmpty)

        return HStack(spacing: 4) {
            if !isSplitPane {
                Button {
                    withAnimation(EngramMotion.pane(reduceMotion: reduceMotion)) {
                        store.preferences.layoutMode = sidebarVisible ? .listAndEditor : .allPanes
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(theme.dimTextColor)
                }
                .buttonStyle(EngramToolbarButtonStyle())
                .help(sidebarVisible ? "Hide Sidebar" : "Show Sidebar")
            } else if let note = session.note {
                Text(note.displayTitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.dimTextColor)
                    .lineLimit(1)
                    .padding(.leading, 4)
            }

            if hasHistory {
                HStack(spacing: 2) {
                    Button {
                        Task { await store.goBack() }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(theme.dimTextColor)
                    }
                    .buttonStyle(EngramToolbarButtonStyle(size: 26))
                    .disabled(store.backHistory.isEmpty)
                    .help("Back")

                    Button {
                        Task { await store.goForward() }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(theme.dimTextColor)
                    }
                    .buttonStyle(EngramToolbarButtonStyle(size: 26))
                    .disabled(store.forwardHistory.isEmpty)
                    .help("Forward")
                }
            }

            if let note = session.note, (isSplitPane || store.selectedNoteIDs.count <= 1) {
                if note.readOnly {
                    Button {
                        Task { await store.toggleReadOnly(noteID: note.id) }
                    } label: {
                        Image(systemName: "pencil.slash")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.dimTextColor)
                    }
                    .buttonStyle(EngramToolbarButtonStyle())
                    .help("Read-Only")
                }

                if note.locked && session.isUnlockedLockedNote {
                    Button {
                        Task { await store.lockSessionNow() }
                    } label: {
                        Image(systemName: "lock.open")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.dimTextColor)
                    }
                    .buttonStyle(EngramToolbarButtonStyle())
                    .help("Lock")
                }
            }

            Spacer()

            if let note = session.note, (isSplitPane || store.selectedNoteIDs.count <= 1) {
                let isUnlocked = !note.locked || session.isUnlockedLockedNote
                if isUnlocked && session.isEditable && !session.hasCanvasAttachment {
                    Button {
                        showFormatPopover.toggle()
                    } label: {
                        Image(systemName: "textformat")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(showFormatPopover ? theme.accentColor : theme.dimTextColor)
                    }
                    .buttonStyle(EngramToolbarButtonStyle(isActive: showFormatPopover, accentColor: theme.accentColor))
                    .help("Format")
                    .popover(isPresented: $showFormatPopover, arrowEdge: .bottom) {
                        FormatPopoverView(
                            controller: session.editorController,
                            theme: theme,
                            onSketch: {
                                showFormatPopover = false
                                showSketchSheet = true
                            },
                            onRecordAudio: {
                                showFormatPopover = false
                                showAudioSheet = true
                            },
                            dismiss: { showFormatPopover = false }
                        )
                    }
                }

                if !isSplitPane && isUnlocked {
                    Button {
                        store.showInfoPanel.toggle()
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(store.showInfoPanel ? theme.accentColor : theme.dimTextColor)
                    }
                    .buttonStyle(EngramToolbarButtonStyle(isActive: store.showInfoPanel, accentColor: theme.accentColor))
                    .help("Info")
                    .popover(isPresented: $store.showInfoPanel, arrowEdge: .bottom) {
                        InfoPanelView(store: store, session: session, note: note, theme: theme)
                    }
                }

                Menu {
                    Button(note.pinned ? "Unpin" : "Pin") {
                        Task { await store.togglePin(noteIDs: [note.id]) }
                    }
                    Toggle("Read-Only", isOn: Binding(
                        get: { note.readOnly },
                        set: { next in Task { await store.setReadOnly(noteIDs: [note.id], readOnly: next) } }
                    ))
                    if isUnlocked && session.isEditable {
                        Button("Attach File…") {
                            let panel = NSOpenPanel()
                            panel.allowsMultipleSelection = true
                            panel.canChooseDirectories = false
                            if panel.runModal() == .OK {
                                Task { await session.attachFiles(panel.urls) }
                            }
                        }
                        Button("Add Property") {
                            addingPropertyBinding.wrappedValue = true
                        }
                    }
                    Divider()
                    if note.locked {
                        if session.isUnlockedLockedNote {
                            Button("Lock All") {
                                Task { await store.lockSessionNow() }
                            }
                            Button("Remove Lock") {
                                Task { await store.permanentlyRemoveLock(noteID: note.id) }
                            }
                        }
                    } else {
                        Button("Lock") {
                            Task { await store.lockNote(id: note.id) }
                        }
                    }
                    Divider()
                    if !isSplitPane {
                        Button("Open in Split") {
                            Task { await store.openInSplit(noteID: note.id) }
                        }
                    }
                    Button("Open in New Window") {
                        onOpenInNewWindow(note.id)
                    }
                    Button("Duplicate") {
                        Task { await store.duplicateNote(id: note.id) }
                    }
                    Button("Copy Link") {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString("engram://open-note?id=\(note.id)", forType: .string)
                    }
                    Divider()
                    Button(note.archived ? "Unarchive" : "Archive") {
                        Task { await store.setArchived(noteIDs: [note.id], archived: !note.archived) }
                    }
                    Button("Move to Trash", role: .destructive) {
                        Task { await store.setTrashed(noteIDs: [note.id], trashed: true) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(theme.dimTextColor)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .fill(Color.primary.opacity(isMoreMenuHovering ? 0.07 : 0))
                        )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .onHover { inside in
                    withAnimation(EngramMotion.hover(entering: inside, reduceMotion: reduceMotion)) {
                        isMoreMenuHovering = inside
                    }
                }
                .help("More")
            }

            if isSplitPane, let onCloseSplit {
                Button(action: onCloseSplit) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.dimTextColor)
                }
                .buttonStyle(EngramToolbarButtonStyle(size: 26))
                .help("Close Split")
            }
        }
        .padding(.leading, hasLeadingTrafficLights ? 76 : 10)
        .padding(.trailing, 10)
        .frame(height: 40)
        .background(theme.editorBgColor)
    }

    // MARK: - Locked Note Screen

    private func lockedNoteScreen(for note: Note) -> some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "lock")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(theme.dimTextColor)
            Text(note.displayTitle)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.headingColor)

            HStack(spacing: 6) {
                SecureField("Password", text: $unlockPassword)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .offset(x: shakeOffset)
                    .onSubmit { attemptUnlock() }

                if store.preferences.touchIDEnabled && BiometricVaultCache.canUseTouchID() {
                    Button {
                        Task { await attemptTouchID() }
                    } label: {
                        Image(systemName: "touchid")
                            .font(.system(size: 16))
                            .foregroundStyle(theme.dimTextColor)
                    }
                    .buttonStyle(.plain)
                    .help("Unlock with Touch ID")
                }
            }

            if failedUnlockCount > 0, let hint = store.vaultHint, !hint.isEmpty {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(theme.dimTextColor)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: note.id) {
            failedUnlockCount = 0
            if store.preferences.touchIDEnabled
                && BiometricVaultCache.canUseTouchID()
                && store.suppressAutoBiometricNoteID != note.id {
                await attemptTouchID()
            }
        }
    }

    private func attemptUnlock() {
        let pwd = unlockPassword
        unlockPassword = ""
        guard !pwd.isEmpty else { return }
        Task {
            let ok = await store.unlockVault(password: pwd)
            if ok {
                failedUnlockCount = 0
            } else {
                failedUnlockCount += 1
                triggerPasswordShake()
            }
        }
    }

    private func attemptTouchID() async {
        let result = await store.unlockVaultWithTouchID()
        switch result {
        case .unlocked:
            failedUnlockCount = 0
        case .cancelled:
            break
        case .failed:
            failedUnlockCount += 1
            triggerPasswordShake()
        }
    }

    private func triggerPasswordShake() {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [.announcement: "Incorrect password", .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
        withAnimation(.easeInOut(duration: 0.06)) { shakeOffset = -8 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            withAnimation(.easeInOut(duration: 0.06)) { shakeOffset = 8 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.easeInOut(duration: 0.06)) { shakeOffset = -4 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            withAnimation(.easeInOut(duration: 0.06)) { shakeOffset = 0 }
        }
    }

    // MARK: - Conflict Banner

    private func conflictBanner(for note: Note) -> some View {
        HStack(spacing: 10) {
            Text("Conflicted copy")
                .font(.system(size: 12))
                .foregroundStyle(theme.textColor)
            Spacer()
            if let orig = note.conflictOf {
                Button("Compare") {
                    Task {
                        conflictOriginalNote = try? await store.engine.reader.fetchNote(id: orig)
                        showConflictSheet = true
                    }
                }
                .controlSize(.small)
                Button("Show Original") {
                    Task { await store.selectNote(id: orig) }
                }
                .controlSize(.small)
            }
            Button("Move to Trash") {
                Task { await store.setTrashed(noteIDs: [note.id], trashed: true) }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(theme.warningColor.opacity(0.12))
    }

    // MARK: - Caret-Anchored Autocomplete Overlay

    private func handleAutocompleteKey(_ command: AutocompleteKeyCommand) -> Bool {
        guard let trigger = session.autocompleteTrigger else { return false }
        let items = Array(autocompleteItems(for: trigger).prefix(7))
        switch command {
        case .dismiss:
            session.autocompleteTrigger = nil
            autocompleteIndex = 0
            return true
        case .moveUp:
            guard !items.isEmpty else { return false }
            autocompleteIndex = autocompleteIndex > 0 ? autocompleteIndex - 1 : items.count - 1
            return true
        case .moveDown:
            guard !items.isEmpty else { return false }
            autocompleteIndex = (autocompleteIndex + 1) % items.count
            return true
        case .accept:
            guard !items.isEmpty else { return false }
            let idx = min(max(0, autocompleteIndex), items.count - 1)
            session.editorController.applyCompletion(replaceRange: trigger.replaceRange, insertion: items[idx].insertion)
            session.autocompleteTrigger = nil
            autocompleteIndex = 0
            return true
        }
    }

    @ViewBuilder
    private func autocompleteOverlay(for trigger: AutocompleteTrigger) -> some View {
        let items = Array(autocompleteItems(for: trigger).prefix(7))
        let safeSelected = items.isEmpty ? 0 : min(max(0, autocompleteIndex), items.count - 1)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                    let isActive = (idx == safeSelected)
                    Button {
                        session.editorController.applyCompletion(replaceRange: trigger.replaceRange, insertion: item.insertion)
                        session.autocompleteTrigger = nil
                        autocompleteIndex = 0
                    } label: {
                        HStack(spacing: 8) {
                            if let sym = item.symbol {
                                Image(systemName: sym)
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.dimTextColor)
                                    .frame(width: 16)
                            } else if let emoji = item.emoji {
                                Text(emoji).font(.system(size: 14))
                            }
                            Text(item.title)
                                .font(.system(size: 12.5))
                                .foregroundStyle(theme.textColor)
                                .lineLimit(1)
                                .padding(.leading, item.indent)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isActive ? theme.selectionBgColor : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
            .frame(width: 248)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(theme.listBgColor)
                    .shadow(color: .black.opacity(0.2), radius: 14, y: 5)
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(theme.hairlineColor, lineWidth: 1))
            )
            .offset(x: trigger.anchorPoint.x, y: trigger.anchorPoint.y)
        }
    }

    private struct AutoItem: Identifiable {
        let id: String
        let title: String
        let symbol: String?
        let emoji: String?
        let indent: CGFloat
        let insertion: String
    }

    private func autocompleteItems(for trigger: AutocompleteTrigger) -> [AutoItem] {
        let q = trigger.query.lowercased()
        switch trigger.kind {
        case .tag:
            return store.allTags
                .filter { q.isEmpty || $0.path.lowercased().contains(q) }
                .prefix(8)
                .map { tag in
                    let ins = tag.path.contains(" ") ? "#\(tag.path)# " : "#\(tag.path) "
                    return AutoItem(
                        id: "tag:\(tag.path)",
                        title: "#\(tag.path)",
                        symbol: TagIconResolver.symbol(forTagPath: tag.path, customIcon: tag.icon),
                        emoji: nil,
                        indent: 0,
                        insertion: ins
                    )
                }

        case .wikiNote:
            return store.allNoteTitlesAndAliases
                .filter { entry in
                    q.isEmpty
                        || entry.title.lowercased().contains(q)
                        || entry.aliases.contains { $0.lowercased().contains(q) }
                }
                .prefix(8)
                .map { item in
                    AutoItem(
                        id: "note:\(item.id)",
                        title: item.title,
                        symbol: nil,
                        emoji: nil,
                        indent: 0,
                        insertion: "[[\(item.title)]]"
                    )
                }

        case let .wikiHeading(noteTitle):
            let headings = noteTitle.isEmpty ? session.parsedDoc.headings : session.autocompleteTargetHeadings
            return headings
                .filter { q.isEmpty || $0.text.lowercased().contains(q) }
                .prefix(8)
                .map { h in
                    let target = noteTitle.isEmpty ? "[[/\(h.text)]]" : "[[\(noteTitle)/\(h.text)]]"
                    return AutoItem(
                        id: "h:\(h.id)",
                        title: h.text,
                        symbol: nil,
                        emoji: nil,
                        indent: CGFloat(max(0, h.level - 1)) * 10,
                        insertion: target
                    )
                }

        case .emoji:
            return EmojiCatalog.search(q, limit: 8).map { entry in
                AutoItem(
                    id: "em:\(entry.shortcode)",
                    title: entry.shortcode,
                    symbol: nil,
                    emoji: entry.emoji,
                    indent: 0,
                    insertion: entry.emoji
                )
            }
        }
    }
}

// MARK: - Format Popover

private struct FormatPopoverView: View {
    let controller: EngramEditorController
    let theme: EngramTheme
    let onSketch: () -> Void
    let onRecordAudio: () -> Void
    let dismiss: () -> Void

    @State private var hoveredID: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                ForEach(1...3, id: \.self) { level in
                    let id = "h\(level)"
                    Button("H\(level)") {
                        controller.applyBlock(.heading(level))
                        dismiss()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 26)
                    .background(RoundedRectangle(cornerRadius: 5).fill(hoveredID == id ? theme.selectionBgColor : Color.clear))
                    .onHover { inside in hoveredID = inside ? id : (hoveredID == id ? nil : hoveredID) }
                }
            }

            Divider()

            HStack(spacing: 4) {
                formatBtn("bold", tip: "Bold") { controller.toggleInline(.bold) }
                formatBtn("italic", tip: "Italic") { controller.toggleInline(.italic) }
                formatBtn("underline", tip: "Underline") { controller.toggleInline(.underline) }
                formatBtn("strikethrough", tip: "Strikethrough") { controller.toggleInline(.strikethrough) }
                formatBtn("chevron.left.forwardslash.chevron.right", tip: "Inline Code") { controller.toggleInline(.inlineCode) }
            }

            HStack(spacing: 10) {
                ForEach(HighlightColor.allCases, id: \.self) { color in
                    Button {
                        controller.toggleInline(.highlight(color))
                        dismiss()
                    } label: {
                        Circle()
                            .fill(Color(hex: theme.palette.highlightHex(for: color)))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().stroke(Color.primary.opacity(0.18), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .help(color.rawValue.capitalized)
                }
                Spacer()
            }
            .padding(.horizontal, 4)

            Divider()

            HStack(spacing: 4) {
                formatBtn("list.bullet", tip: "Bullet List") { controller.applyBlock(.bulletList) }
                formatBtn("list.number", tip: "Numbered List") { controller.applyBlock(.orderedList) }
                formatBtn("checklist", tip: "Todo") { controller.applyBlock(.todoList) }
                formatBtn("text.quote", tip: "Blockquote") { controller.applyBlock(.blockquote) }
                formatBtn("minus", tip: "Horizontal Line") { controller.insertSnippet("\n---\n") }
            }

            Divider()

            VStack(alignment: .leading, spacing: 2) {
                insertRow("Code Block") {
                    controller.insertSnippet("```\n\n```", caretOffsetFromEnd: 4)
                }
                insertRow("Table") {
                    controller.insertSnippet("\n" + TableOperations.emptyTableMarkdown() + "\n")
                }
                insertRow("Callout") {
                    controller.applyBlock(.callout(.tip))
                }
                insertRow("Formula") {
                    controller.insertSnippet("$$\n\n$$", caretOffsetFromEnd: 3)
                }
                insertRow("Diagram") {
                    controller.insertSnippet("```mermaid\ngraph LR\n  A --> B\n```")
                }
                insertRow("Sketch") { onSketch() }
                insertRow("Audio") { onRecordAudio() }
                insertRow("Date") {
                    controller.insertSnippet(Date().formatted(date: .long, time: .shortened))
                }
            }
        }
        .padding(12)
        .frame(width: 224)
    }

    private func formatBtn(_ symbol: String, tip: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            dismiss()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(RoundedRectangle(cornerRadius: 5).fill(hoveredID == symbol ? theme.selectionBgColor : Color.clear))
        }
        .buttonStyle(.plain)
        .help(tip)
        .onHover { inside in hoveredID = inside ? symbol : (hoveredID == symbol ? nil : hoveredID) }
    }

    private func insertRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            dismiss()
        } label: {
            HStack {
                Text(title)
                    .font(.system(size: 12.5))
                Spacer()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(hoveredID == title ? theme.selectionBgColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in hoveredID = inside ? title : (hoveredID == title ? nil : hoveredID) }
    }
}

// MARK: - Info Popover

private struct InfoPanelView: View {
    @Bindable var store: LibraryStore
    @Bindable var session: EditorSession
    let note: Note
    let theme: EngramTheme

    @State private var hoveredRowID: String? = nil

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    statsHeader
                        .id("info")

                    Divider()

                    datesSection

                    if !session.parsedDoc.headings.isEmpty {
                        Divider()
                        tocSection
                            .id("toc")
                    }

                    if !session.backlinks.isEmpty || !session.unlinkedMentions.isEmpty {
                        Divider()
                        linksSection
                            .id("links")
                    }
                }
                .padding(16)
            }
            .frame(width: 296)
            .frame(maxHeight: 440)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: store.infoPanelScrollToken) { _, _ in
                let target = store.infoPanelTab == 1 ? "toc" : (store.infoPanelTab == 2 ? "links" : "info")
                withAnimation(.easeOut(duration: 0.16)) {
                    proxy.scrollTo(target, anchor: .top)
                }
            }
        }
    }

    private var statsHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                statTile("\(note.wordCount)", label: note.wordCount == 1 ? "Word" : "Words")
                statTile("\(note.charCount)", label: "Characters")
                statTile("\(max(1, note.readingTimeMinutes)) min", label: "Read Time")
            }

            if note.paragraphCount > 0 || note.totalTodos > 0 {
                HStack(spacing: 14) {
                    if note.paragraphCount > 0 {
                        Text("\(note.paragraphCount) \(note.paragraphCount == 1 ? "paragraph" : "paragraphs")")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    if note.totalTodos > 0 {
                        Text("\(note.todoDone) of \(note.totalTodos) tasks done")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
        }
    }

    private func statTile(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 19, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var datesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            infoRow("Modified", Date(timeIntervalSince1970: Double(note.modifiedAt) / 1000).formatted(date: .abbreviated, time: .shortened))
            infoRow("Created", Date(timeIntervalSince1970: Double(note.createdAt) / 1000).formatted(date: .abbreviated, time: .shortened))
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .monospacedDigit()
        }
    }

    private var tocSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Table of Contents")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 2)

            ForEach(session.parsedDoc.headings) { h in
                let isCurrent = (session.activeHeadingID == h.id)
                let rowID = "toc:\(h.id)"
                Button {
                    session.activeHeadingID = h.id
                    session.editorController.scrollToRange(h.range)
                } label: {
                    HStack(spacing: 6) {
                        Text(h.text)
                            .font(.system(size: h.level == 1 ? 13 : 12, weight: isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? theme.accentColor : Color.primary)
                            .lineLimit(2)
                        Spacer()
                    }
                    .padding(.leading, CGFloat(max(0, h.level - 1)) * 10 + 6)
                    .padding(.trailing, 6)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(hoveredRowID == rowID ? Color.primary.opacity(0.06) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in hoveredRowID = inside ? rowID : (hoveredRowID == rowID ? nil : hoveredRowID) }
                .contextMenu {
                    Button("Copy Link") {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(EditorPaneView.headingURLString(title: note.title, heading: h.text), forType: .string)
                    }
                }
            }
        }
    }

    private var linksSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !session.backlinks.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Backlinks")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 2)

                    ForEach(session.backlinks) { match in
                        let rowID = "bl:\(match.id)"
                        Button {
                            store.showInfoPanel = false
                            Task { await store.selectNote(id: match.noteID) }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(match.noteTitle)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(match.contextLine)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(hoveredRowID == rowID ? Color.primary.opacity(0.06) : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in hoveredRowID = inside ? rowID : (hoveredRowID == rowID ? nil : hoveredRowID) }
                    }
                }
            }

            if !session.unlinkedMentions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Mentions")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 2)

                    ForEach(session.unlinkedMentions) { match in
                        let rowID = "um:\(match.id)"
                        HStack(alignment: .top, spacing: 6) {
                            Button {
                                store.showInfoPanel = false
                                Task { await store.selectNote(id: match.noteID) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(match.noteTitle)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(match.contextLine)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)

                            if hoveredRowID == rowID {
                                Button("Link") {
                                    Task { await store.convertUnlinkedMention(match) }
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(theme.accentColor)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(hoveredRowID == rowID ? Color.primary.opacity(0.06) : Color.clear)
                        )
                        .onHover { inside in hoveredRowID = inside ? rowID : (hoveredRowID == rowID ? nil : hoveredRowID) }
                    }
                }
            }
        }
    }
}
