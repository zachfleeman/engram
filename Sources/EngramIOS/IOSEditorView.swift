import SwiftUI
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
    @State private var unlockPassword = ""
    @State private var failedUnlockCount = 0

    var body: some View {
        Group {
            if let note = session.note {
                let isUnlocked = !note.locked || session.isUnlockedLockedNote
                if note.locked && !isUnlocked {
                    lockedScreen(for: note)
                } else if session.hasCanvasAttachment, let canvasDoc = canvasDocument {
                    SpatialCanvasView(
                        document: canvasDoc,
                        availableNotes: store.allNoteTitles.map { CanvasNoteItem(id: $0.id, title: $0.title, filePath: "\($0.title).md") },
                        theme: theme,
                        onOpenNote: { id in Task { await store.selectNote(id: id) } },
                        onSave: { updated in
                            canvasDocument = updated
                            Task { await store.saveCanvasDocument(updated, for: note.id) }
                        }
                    )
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

                        if let trigger = session.autocompleteTrigger {
                            autocompleteBar(for: trigger)
                        }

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
        .toolbarBackground(theme.editorBgColor, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar { editorToolbar }
        .overlay(alignment: .trailing) {
            if let note = session.note, !note.locked || session.isUnlockedLockedNote {
                Color.clear
                    .frame(width: 24)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 24)
                            .onEnded { value in
                                if value.translation.width < -40,
                                   abs(value.translation.width) > abs(value.translation.height) * 1.4 {
                                    showInfoSheet = true
                                }
                            }
                    )
            }
        }
        .task(id: session.note?.id) {
            if let note = session.note, session.hasCanvasAttachment {
                canvasDocument = await store.loadCanvasDocument(for: note.id)
            } else {
                canvasDocument = nil
            }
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
                    .preferredColorScheme(theme.isDark ? .dark : .light)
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
            .preferredColorScheme(theme.isDark ? .dark : .light)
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
            .preferredColorScheme(theme.isDark ? .dark : .light)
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
                .preferredColorScheme(theme.isDark ? .dark : .light)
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
                .preferredColorScheme(theme.isDark ? .dark : .light)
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

            Button("Unlock") { attemptUnlock() }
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
            .overlay(alignment: .bottom) {
                Rectangle().fill(theme.hairlineColor).frame(height: 0.5)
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
