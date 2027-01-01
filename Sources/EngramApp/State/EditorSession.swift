#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import CryptoKit
import EngramCore
import EngramEditor

/// Per-editor-pane reactive editing session shared by the primary editor, split pane,
/// and detached note windows. Owns debounced autosave, lazy daily-note promotion,
/// inline attachment & embed resolution, and temporary decrypted previews for locked notes.
@MainActor
@Observable
public final class EditorSession: Identifiable {
    public let id: UUID
    public weak var store: LibraryStore?

    // Per-pane document state
    public var note: Note? = nil {
        didSet {
            guard !isMutatingNoteLocally else { return }
            if let note, !isLazyDraft, pendingEditsByNoteID[note.id] == nil {
                loadedServerBodyByNoteID[note.id] = note.locked ? nil : note.body
                loadedServerModifiedAtByNoteID[note.id] = note.modifiedAt
                loadedServerRevisionByNoteID.removeValue(forKey: note.id)
                loadedNoteRevision = 0
            }
        }
    }
    public var externalRevision: Int = 0
    public var parsedDoc: ParsedDocument = ParsedDocument()
    public var foldKeys: Set<String> = []
    public var activeHeadingID: String? = nil
    public var backlinks: [BacklinkMatch] = []
    public var unlinkedMentions: [BacklinkMatch] = []
    public var attachments: [AttachmentRecord] = []
    public var ocrBoxesByHash: [String: [OCRWordBox]] = [:]
    public var transcriptsByHash: [String: String] = [:]
    public let editorController: EngramEditorController = EngramEditorController()
    public var autocompleteTrigger: AutocompleteTrigger? = nil
    public var autocompleteTargetHeadings: [ParsedHeading] = []
    public var isLazyDraft: Bool = false
    public var lazyDraftInitialTag: String? = nil

    // Session-scoped temporary directory for decrypted locked-note attachment previews (wiped on lock/deinit/close)
    @ObservationIgnored private let tempPreviewDir: URL
    @ObservationIgnored private var decryptedAttachmentsByFilename: [String: (url: URL, record: AttachmentRecord)] = [:]

    // Embed transclusion cache (`normalizedTitle#normalizedHeading` -> resolved preview)
    @ObservationIgnored private var embedCache: [String: (title: String, previewMarkdown: String)] = [:]
    @ObservationIgnored private var embedTask: Task<Void, Never>?

    // Debounced Save Session State (source of truth while typing)
    private struct PendingEdit: Sendable {
        var body: String
        var isLocked: Bool
        var revision: Int64
        var loadedServerRevision: Int64
        var needsCreation: Bool
        var creationTag: String? = nil
        var displayTitle: String? = nil
    }

    private enum EditorSaveError: Error {
        case staleRevisionConflict
    }

    private static let maxSaveRetryAttempts: Int = 3
    private static var didInstallTerminateObserver: Bool = false

    @ObservationIgnored private var loadGeneration: Int = 0
    @ObservationIgnored private var loadedNoteRevision: Int64 = 0
    @ObservationIgnored private var loadedServerRevisionByNoteID: [String: Int64] = [:]
    @ObservationIgnored private var loadedServerBodyByNoteID: [String: String] = [:]
    @ObservationIgnored private var loadedServerModifiedAtByNoteID: [String: Int64] = [:]
    @ObservationIgnored private var isMutatingNoteLocally: Bool = false

    @ObservationIgnored private var pendingEditsByNoteID: [String: PendingEdit] = [:]
    @ObservationIgnored private var isSaveInFlight: Bool = false
    @ObservationIgnored private var initialTitleByNoteID: [String: String] = [:]
    @ObservationIgnored private var editRevision: Int64 = 0
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var maxDelayTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var retryAttemptCount: Int = 0
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var isDirty = false

    public nonisolated static var tempPreviewsRootDir: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-locked-previews", isDirectory: true)
    }

    public nonisolated static func purgeAllStaleTempPreviewDirs() {
        let fm = FileManager.default
        let root = tempPreviewsRootDir
        if fm.fileExists(atPath: root.path) {
            try? fm.removeItem(at: root)
        }
    }

    public init(id: UUID = UUID(), store: LibraryStore?) {
        self.id = id
        self.store = store
        self.tempPreviewDir = Self.tempPreviewsRootDir
            .appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)

        if !Self.didInstallTerminateObserver {
            Self.didInstallTerminateObserver = true
            #if os(macOS)
            let terminateNote = NSApplication.willTerminateNotification
            #else
            let terminateNote = UIApplication.willTerminateNotification
            #endif
            NotificationCenter.default.addObserver(
                forName: terminateNote,
                object: nil,
                queue: .main
            ) { _ in
                EditorSession.purgeAllStaleTempPreviewDirs()
            }
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: tempPreviewDir)
    }

    // MARK: - Computed Helpers

    public var isUnlockedLockedNote: Bool {
        guard let note, note.locked else { return false }
        return store?.unlockedNoteBodies[note.id] != nil
    }

    public var currentBody: String {
        guard let note else { return "" }
        return note.locked ? (store?.unlockedNoteBodies[note.id] ?? "") : note.body
    }

    public var isEditable: Bool {
        guard let note else { return false }
        return !note.readOnly && !note.trashed && (!note.locked || isUnlockedLockedNote)
    }

    public var hasCanvasAttachment: Bool {
        attachments.contains { $0.filename.lowercased().hasSuffix(".canvas") }
    }

    // MARK: - Loading & Lifecycle

    private func setNoteLocally(_ updated: Note?) {
        isMutatingNoteLocally = true
        note = updated
        isMutatingNoteLocally = false
    }

    public func loadNote(id: String) async {
        loadGeneration += 1
        let gen = loadGeneration
        await flushPendingSave()
        guard gen == loadGeneration else { return }
        cleanupTempAttachments()
        embedTask?.cancel()
        embedCache.removeAll()

        guard let store else { return }

        do {
            guard let fetched = try await store.engine.reader.fetchNote(id: id) else { return }
            guard gen == loadGeneration else { return }
            let folds = try await store.engine.reader.fetchFoldKeys(noteID: id)
            guard gen == loadGeneration else { return }
            let syncMeta = try? await store.engine.reader.fetchSyncMetadata(noteID: id)
            guard gen == loadGeneration else { return }

            var resolvedAttachments: [AttachmentRecord] = []
            var ocrMap: [String: [OCRWordBox]] = [:]
            var transcriptMap: [String: String] = [:]

            if fetched.locked {
                if !store.unlockedKeyring.isEmpty {
                    resolvedAttachments = decryptLockedNoteIntoSession(fetched, store: store)
                }
            } else {
                let atts = (try? await store.engine.reader.listAttachments(noteID: id)) ?? []
                guard gen == loadGeneration else { return }
                resolvedAttachments = atts
                for att in atts {
                    let boxes = try? await store.engine.reader.ocrWordBoxes(forBlobHash: att.blobHash)
                    guard gen == loadGeneration else { return }
                    if let boxes, !boxes.isEmpty {
                        ocrMap[att.blobHash] = boxes
                    }
                    let transcript = try? await store.engine.reader.fetchBlobTranscript(blobHash: att.blobHash)
                    guard gen == loadGeneration else { return }
                    if let transcript, !transcript.isEmpty {
                        transcriptMap[att.blobHash] = transcript
                    }
                }
            }

            let serverBodyVersion = syncMeta?.fieldVersions["body"] ?? 0
            loadedServerRevisionByNoteID[fetched.id] = serverBodyVersion
            loadedServerBodyByNoteID[fetched.id] = fetched.locked ? nil : fetched.body
            loadedServerModifiedAtByNoteID[fetched.id] = fetched.modifiedAt
            loadedNoteRevision = serverBodyVersion

            var effectiveNote = fetched
            if let pending = pendingEditsByNoteID[fetched.id] {
                if fetched.locked {
                    if !store.unlockedKeyring.isEmpty && store.unlockedNoteBodies[fetched.id] != nil {
                        store.unlockedNoteBodies[fetched.id] = pending.body
                    }
                } else {
                    effectiveNote.body = pending.body
                }
            }

            let displayBody = effectiveNote.locked ? (store.unlockedNoteBodies[effectiveNote.id] ?? "") : effectiveNote.body
            let parsed = MarkdownParser().parse(displayBody)

            isLazyDraft = false
            lazyDraftInitialTag = nil
            setNoteLocally(effectiveNote)
            foldKeys = folds
            attachments = resolvedAttachments
            ocrBoxesByHash = ocrMap
            transcriptsByHash = transcriptMap
            parsedDoc = parsed
            activeHeadingID = parsed.headings.first?.id
            initialTitleByNoteID[fetched.id] = fetched.title
            autocompleteTrigger = nil

            if !fetched.locked {
                await refreshBacklinks()
                guard gen == loadGeneration else { return }
            } else {
                backlinks = []
                unlinkedMentions = []
            }

            if !parsed.embeds.isEmpty {
                scheduleEmbedRefresh()
            }
        } catch {
            guard gen == loadGeneration else { return }
            store.errorMessage = "Couldn't open note."
        }
    }

    /// Displays an unsaved Daily Note in the editor without writing a SQLite row until the user types.
    public func loadLazyDailyNote(title: String, body: String, tag: String?) async {
        loadGeneration += 1
        let gen = loadGeneration
        await flushPendingSave()
        guard gen == loadGeneration else { return }
        cleanupTempAttachments()
        embedTask?.cancel()
        embedCache.removeAll()

        let cleanTag = tag?.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        let normalizedTag = (cleanTag?.isEmpty == false) ? cleanTag : nil

        var draftBody = body
        if let normalizedTag {
            let tagMarkup = normalizedTag.contains(" ") ? "#\(normalizedTag)#" : "#\(normalizedTag)"
            if !draftBody.localizedCaseInsensitiveContains(tagMarkup) {
                if draftBody.isEmpty {
                    draftBody = "\n\n\(tagMarkup)"
                } else if draftBody.hasSuffix("\n\n") {
                    draftBody += tagMarkup
                } else if draftBody.hasSuffix("\n") {
                    draftBody += "\n\(tagMarkup)"
                } else {
                    draftBody += "\n\n\(tagMarkup)"
                }
            }
        }

        let parsed = MarkdownParser().parse(draftBody)
        let now = Note.nowMs()
        let draftID = UUID().uuidString.lowercased()
        let draftNote = Note(
            id: draftID,
            title: parsed.title.isEmpty ? title : parsed.title,
            body: draftBody,
            snippet: parsed.snippet,
            createdAt: now,
            modifiedAt: now,
            wordCount: parsed.wordCount,
            charCount: parsed.charCount,
            paragraphCount: parsed.paragraphCount,
            hasCode: parsed.hasCode,
            hasWikilinks: parsed.hasWikilinks,
            imageCount: parsed.imageCount,
            fileCount: parsed.fileCount,
            todoOpen: parsed.todoOpen,
            todoDone: parsed.todoDone,
            tags: parsed.tags
        )

        isLazyDraft = true
        lazyDraftInitialTag = normalizedTag
        loadedNoteRevision = 0
        setNoteLocally(draftNote)
        parsedDoc = parsed
        foldKeys = []
        backlinks = []
        unlinkedMentions = []
        attachments = []
        ocrBoxesByHash = [:]
        transcriptsByHash = [:]
        activeHeadingID = parsed.headings.first?.id
        autocompleteTrigger = nil
    }

    public func clear() async {
        loadGeneration += 1
        let gen = loadGeneration
        await flushPendingSave()
        guard gen == loadGeneration else { return }
        cleanupTempAttachments()
        embedTask?.cancel()
        embedCache.removeAll()
        setNoteLocally(nil)
        loadedNoteRevision = 0
        parsedDoc = ParsedDocument()
        foldKeys = []
        activeHeadingID = nil
        backlinks = []
        unlinkedMentions = []
        attachments = []
        ocrBoxesByHash = [:]
        transcriptsByHash = [:]
        autocompleteTrigger = nil
        autocompleteTargetHeadings = []
        isLazyDraft = false
        lazyDraftInitialTag = nil
    }

    public func cleanupTempAttachments() {
        decryptedAttachmentsByFilename.removeAll()
        try? FileManager.default.removeItem(at: tempPreviewDir)
    }

    public func reloadAfterVaultUnlock() async {
        guard let store, let current = note, current.locked, !store.unlockedKeyring.isEmpty else { return }
        loadGeneration += 1
        let gen = loadGeneration
        let refreshed = (try? await store.engine.reader.fetchNote(id: current.id)) ?? current
        guard gen == loadGeneration else { return }
        guard !store.unlockedKeyring.isEmpty, note?.id == current.id, refreshed.locked else { return }
        let syncMeta = try? await store.engine.reader.fetchSyncMetadata(noteID: refreshed.id)
        guard gen == loadGeneration else { return }
        guard !store.unlockedKeyring.isEmpty, note?.id == current.id, refreshed.locked else { return }

        cleanupTempAttachments()
        let decryptedAtts = decryptLockedNoteIntoSession(refreshed, store: store)
        let body = store.unlockedNoteBodies[refreshed.id] ?? ""
        let parsed = MarkdownParser().parse(body)
        let serverBodyVersion = syncMeta?.fieldVersions["body"] ?? 0
        loadedServerRevisionByNoteID[refreshed.id] = serverBodyVersion
        loadedServerBodyByNoteID[refreshed.id] = nil
        loadedServerModifiedAtByNoteID[refreshed.id] = refreshed.modifiedAt
        loadedNoteRevision = serverBodyVersion

        setNoteLocally(refreshed)
        attachments = decryptedAtts
        parsedDoc = parsed
        activeHeadingID = parsed.headings.first?.id
        externalRevision += 1
        if !parsed.embeds.isEmpty {
            scheduleEmbedRefresh()
        }
    }

    public func clearDecryptedStateOnLock() {
        debounceTask?.cancel()
        maxDelayTask?.cancel()
        debounceTask = nil
        maxDelayTask = nil

        // Remove all locked pending edits so plaintext can never be persisted or restored after vault seals
        pendingEditsByNoteID = pendingEditsByNoteID.filter { !$0.value.isLocked }
        if pendingEditsByNoteID.isEmpty {
            retryTask?.cancel()
            retryTask = nil
            retryAttemptCount = 0
            if isDirty && !isSaveInFlight {
                isDirty = false
                allowSuddenTermination()
            }
        } else {
            // Keep saving any remaining unlocked plaintext edits
            debounceTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self else { return }
                await self.enqueueSave()
            }
        }

        cleanupTempAttachments()
        embedTask?.cancel()
        embedCache.removeAll()
        if note?.locked == true {
            parsedDoc = ParsedDocument()
            attachments = []
            ocrBoxesByHash = [:]
            transcriptsByHash = [:]
            activeHeadingID = nil
            backlinks = []
            unlinkedMentions = []
            autocompleteTrigger = nil
        }
    }

    public func refreshBacklinks() async {
        guard let store, let current = note, !current.locked, !isLazyDraft else {
            backlinks = []
            unlinkedMentions = []
            return
        }
        let gen = loadGeneration
        do {
            let (linked, unlinked) = try await store.engine.reader.backlinksAndMentions(forNoteID: current.id, title: current.title)
            if gen == loadGeneration && note?.id == current.id {
                backlinks = linked
                unlinkedMentions = unlinked
            }
        } catch {
            // non-fatal
        }
    }

    public func applyExternalReloadIfNeeded(changedIDs: Set<String>) async {
        guard let store, let curID = note?.id else { return }
        let expectedID = curID
        let expectedRev = editRevision
        let expectedGen = loadGeneration

        if !isLazyDraft && changedIDs.contains(expectedID) && !isSaveInFlight && pendingEditsByNoteID[expectedID] == nil {
            guard let reloaded = try? await store.engine.reader.fetchNote(id: expectedID) else { return }
            guard loadGeneration == expectedGen,
                  note?.id == expectedID,
                  editRevision == expectedRev,
                  !isSaveInFlight,
                  pendingEditsByNoteID[expectedID] == nil else { return }

            if reloaded.locked {
                if reloaded.cipher != note?.cipher || note?.locked == false {
                    let syncMeta = try? await store.engine.reader.fetchSyncMetadata(noteID: expectedID)
                    guard loadGeneration == expectedGen,
                          note?.id == expectedID,
                          editRevision == expectedRev,
                          !isSaveInFlight,
                          pendingEditsByNoteID[expectedID] == nil else { return }
                    let serverBodyVersion = syncMeta?.fieldVersions["body"] ?? 0
                    loadedServerRevisionByNoteID[expectedID] = serverBodyVersion
                    loadedServerBodyByNoteID[expectedID] = nil
                    loadedServerModifiedAtByNoteID[expectedID] = reloaded.modifiedAt
                    loadedNoteRevision = serverBodyVersion
                    setNoteLocally(reloaded)
                    if !store.unlockedKeyring.isEmpty {
                        await reloadAfterVaultUnlock()
                    } else {
                        clearDecryptedStateOnLock()
                    }
                }
            } else if reloaded.body != note?.body || note?.locked == true {
                let syncMeta = try? await store.engine.reader.fetchSyncMetadata(noteID: expectedID)
                let atts = (try? await store.engine.reader.listAttachments(noteID: expectedID)) ?? attachments
                var ocrMap: [String: [OCRWordBox]] = [:]
                var transcriptMap: [String: String] = [:]
                for att in atts {
                    guard loadGeneration == expectedGen,
                          note?.id == expectedID,
                          editRevision == expectedRev,
                          !isSaveInFlight,
                          pendingEditsByNoteID[expectedID] == nil else { return }
                    if let boxes = try? await store.engine.reader.ocrWordBoxes(forBlobHash: att.blobHash), !boxes.isEmpty {
                        ocrMap[att.blobHash] = boxes
                    }
                    if let t = try? await store.engine.reader.fetchBlobTranscript(blobHash: att.blobHash), !t.isEmpty {
                        transcriptMap[att.blobHash] = t
                    }
                }

                // Re-verify session state AFTER the final await so a concurrent edit, save, or note switch is never clobbered
                guard loadGeneration == expectedGen,
                      note?.id == expectedID,
                      editRevision == expectedRev,
                      !isSaveInFlight,
                      pendingEditsByNoteID[expectedID] == nil else { return }

                let serverBodyVersion = syncMeta?.fieldVersions["body"] ?? 0
                loadedServerRevisionByNoteID[expectedID] = serverBodyVersion
                loadedServerBodyByNoteID[expectedID] = reloaded.body
                loadedServerModifiedAtByNoteID[expectedID] = reloaded.modifiedAt
                loadedNoteRevision = serverBodyVersion
                setNoteLocally(reloaded)
                attachments = atts
                ocrBoxesByHash = ocrMap
                transcriptsByHash = transcriptMap
                parsedDoc = MarkdownParser().parse(reloaded.body)
                externalRevision += 1
                await refreshBacklinks()
                guard loadGeneration == expectedGen, note?.id == expectedID else { return }
                if !parsedDoc.embeds.isEmpty {
                    scheduleEmbedRefresh()
                }
            }
        } else if !parsedDoc.embeds.isEmpty {
            // An embedded target note may have been modified
            scheduleEmbedRefresh()
        }
    }

    // MARK: - Live Editing & Serialized Autosave

    public func handleTextChanged(noteID: String, newBody: String, parsed: ParsedDocument) {
        guard let store, var current = note, current.id == noteID else { return }
        let isLockedNote = current.locked
        let previousEmbeds = parsedDoc.embeds

        if isLockedNote {
            // Prevent a late IME/teardown callback from re-populating plaintext after locking
            guard store.unlockedNoteBodies[noteID] != nil else { return }
        }

        let wasLazyDraft = isLazyDraft
        let initialTag: String?
        if isLazyDraft {
            isLazyDraft = false
            initialTag = lazyDraftInitialTag
            lazyDraftInitialTag = nil
        } else {
            initialTag = nil
        }

        if isLockedNote {
            store.unlockedNoteBodies[noteID] = newBody
            current.title = parsed.title
            current.tags = parsed.tags
            current.modifiedAt = Note.nowMs()
        } else {
            current.body = newBody
            current.title = parsed.title
            current.snippet = parsed.snippet
            current.wordCount = parsed.wordCount
            current.charCount = parsed.charCount
            current.paragraphCount = parsed.paragraphCount
            current.todoOpen = parsed.todoOpen
            current.todoDone = parsed.todoDone
            current.tags = parsed.tags
            current.modifiedAt = Note.nowMs()
        }
        setNoteLocally(current)
        parsedDoc = parsed

        // Live-update active row in Note List without waiting for SQLite roundtrip
        if let idx = store.noteSummaries.firstIndex(where: { $0.id == noteID }) {
            store.noteSummaries[idx].title = parsed.title
            if !isLockedNote {
                store.noteSummaries[idx].snippet = parsed.snippet
                store.noteSummaries[idx].todoOpen = parsed.todoOpen
                store.noteSummaries[idx].todoDone = parsed.todoDone
            }
            store.noteSummaries[idx].tags = parsed.tags
            store.noteSummaries[idx].modifiedAt = current.modifiedAt
        }

        if parsed.embeds != previousEmbeds {
            scheduleEmbedRefresh()
        }

        if !isDirty {
            isDirty = true
            preventSuddenTermination()
        }

        retryTask?.cancel()
        retryTask = nil
        retryAttemptCount = 0

        editRevision += 1
        let existingPending = pendingEditsByNoteID[noteID]
        let needsCreation = wasLazyDraft || (existingPending?.needsCreation ?? false)
        let creationTag = wasLazyDraft ? initialTag : existingPending?.creationTag
        let serverRev = existingPending?.loadedServerRevision ?? loadedServerRevisionByNoteID[noteID] ?? loadedNoteRevision
        pendingEditsByNoteID[noteID] = PendingEdit(
            body: newBody,
            isLocked: isLockedNote,
            revision: editRevision,
            loadedServerRevision: serverRev,
            needsCreation: needsCreation,
            creationTag: creationTag,
            displayTitle: current.displayTitle
        )

        if needsCreation {
            debounceTask?.cancel()
            maxDelayTask?.cancel()
            debounceTask = nil
            maxDelayTask = nil
            Task { @MainActor [weak self] in
                await self?.enqueueSave()
            }
            return
        }

        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            await self.enqueueSave()
        }

        if maxDelayTask == nil {
            maxDelayTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, let self else { return }
                await self.enqueueSave()
            }
        }
    }

    /// Cancels pending debounce timers, awaits completion of all queued & in-flight writes,
    /// and commits any finalized title rename so wiki-links are never hijacked mid-typing.
    public func flushPendingSave(commitTitle: Bool = true) async {
        debounceTask?.cancel()
        maxDelayTask?.cancel()
        retryTask?.cancel()
        debounceTask = nil
        maxDelayTask = nil
        retryTask = nil
        let targetNoteIDs = Array(pendingEditsByNoteID.keys)
        let currentNoteID = isLazyDraft ? nil : note?.id
        await enqueueSave()
        if commitTitle {
            var committed: Set<String> = []
            for id in targetNoteIDs {
                if committed.insert(id).inserted {
                    await commitTitleRenameIfNeeded(forNoteID: id)
                }
            }
            if let currentNoteID, committed.insert(currentNoteID).inserted {
                await commitTitleRenameIfNeeded(forNoteID: currentNoteID)
            }
        }
    }

    /// Rewrites `[[oldTitle]]` links only when the title edit is committed (note switch / close)
    /// and no other active note shares `oldTitle`.
    public func commitTitleRenameIfNeeded(forNoteID noteID: String) async {
        guard let store else { return }
        guard let oldTitle = initialTitleByNoteID[noteID], !oldTitle.isEmpty else { return }
        guard let currentNote = try? await store.engine.reader.fetchNote(id: noteID), !currentNote.locked else { return }
        let newTitle = currentNote.title
        guard !newTitle.isEmpty, oldTitle != newTitle else { return }
        let sharedWithOther = (try? await store.engine.reader.hasOtherNote(withTitle: oldTitle, excludingID: noteID)) ?? true
        if !sharedWithOther {
            _ = try? await store.engine.writer.rewriteWikiLinks(fromOldTitle: oldTitle, toNewTitle: newTitle)
        }
        initialTitleByNoteID[noteID] = newTitle
    }

    private func enqueueSave() async {
        let previous = saveTask
        let task = Task { @MainActor [weak self] in
            await previous?.value
            await self?.performPendingSave()
        }
        saveTask = task
        await task.value
    }

    private func performPendingSave() async {
        debounceTask?.cancel()
        maxDelayTask?.cancel()
        retryTask?.cancel()
        debounceTask = nil
        maxDelayTask = nil
        retryTask = nil

        guard let store else { return }
        guard !pendingEditsByNoteID.isEmpty else {
            if isDirty {
                isDirty = false
                allowSuddenTermination()
            }
            return
        }

        isSaveInFlight = true
        defer { isSaveInFlight = false }

        // Snapshot & drain all queued edits cleanly before awaiting persistence
        let snapshot = pendingEditsByNoteID
        pendingEditsByNoteID.removeAll()

        let orderedEntries = snapshot.sorted { $0.value.revision < $1.value.revision }
        var savedAny = false
        var shouldScheduleRetry = false
        var lastFailedNoteName: String?

        for (noteID, entry) in orderedEntries {
            do {
                if entry.needsCreation {
                    let created = try await store.engine.writer.createNote(
                        id: noteID,
                        body: entry.body,
                        initialTag: entry.creationTag
                    )
                    savedAny = true
                    let createdBodyVersion = (try? await store.engine.reader.fetchSyncMetadata(noteID: noteID))?.fieldVersions["body"] ?? 1
                    loadedServerRevisionByNoteID[noteID] = createdBodyVersion
                    loadedServerBodyByNoteID[noteID] = created.body
                    loadedServerModifiedAtByNoteID[noteID] = created.modifiedAt
                    if note?.id == noteID {
                        loadedNoteRevision = createdBodyVersion
                    }
                    if var newer = pendingEditsByNoteID[noteID] {
                        newer.needsCreation = false
                        newer.creationTag = nil
                        newer.loadedServerRevision = createdBodyVersion
                        pendingEditsByNoteID[noteID] = newer
                    }
                    store.engine.emit(.notesChanged([created.id]))
                    if !created.tags.isEmpty {
                        store.engine.emit(.tagsChanged)
                    }
                    SpotlightIndexer.index(note: created)
                    store.notifyNoteSaved(created.id)
                    if initialTitleByNoteID[noteID]?.isEmpty ?? true, !created.title.isEmpty {
                        initialTitleByNoteID[noteID] = created.title
                    }
                    if note?.id == noteID && editRevision == entry.revision {
                        setNoteLocally(created)
                    }
                    if store.primarySession === self {
                        store.selectedNoteIDs = [created.id]
                    }
                } else if entry.isLocked {
                    guard !store.unlockedKeyring.isEmpty, store.unlockedNoteBodies[noteID] != nil else {
                        // Vault already sealed; drop locked plaintext without erroring or restoring
                        continue
                    }
                    let sealed = try await store.engine.writer.updateLockedNoteBody(
                        id: noteID,
                        newBody: entry.body,
                        keyring: store.unlockedKeyring
                    )
                    savedAny = true
                    loadedServerModifiedAtByNoteID[noteID] = sealed.modifiedAt
                    if note?.id == noteID && editRevision == entry.revision {
                        setNoteLocally(sealed)
                    }
                    store.notifyNoteSaved(noteID)
                } else {
                    guard let dbNote = try await store.engine.reader.fetchNote(id: noteID) else {
                        throw EngramError.noteNotFound(noteID)
                    }
                    if dbNote.locked {
                        throw EngramError.noteLocked(noteID)
                    }
                    if dbNote.readOnly {
                        throw EngramError.noteReadOnly(noteID)
                    }
                    let dbSyncMeta = try? await store.engine.reader.fetchSyncMetadata(noteID: noteID)
                    let dbBodyVersion = dbSyncMeta?.fieldVersions["body"] ?? 0

                    let expectedBody = loadedServerBodyByNoteID[noteID]
                    let expectedModifiedAt = loadedServerModifiedAtByNoteID[noteID]
                    let hasExternalDivergence: Bool = {
                        if let expectedBody, dbNote.body != expectedBody {
                            return true
                        }
                        if expectedBody == nil {
                            if entry.loadedServerRevision > 0 && dbBodyVersion > entry.loadedServerRevision {
                                return true
                            }
                            if let expectedModifiedAt, dbNote.modifiedAt != expectedModifiedAt {
                                return true
                            }
                        }
                        return false
                    }()

                    // Pass nil ONLY when no external divergence exists; otherwise trigger stale-revision guard
                    let clientRevision: Int64? = hasExternalDivergence ? 0 : nil
                    guard let updated = try await store.engine.updateNoteBody(
                        id: noteID,
                        body: entry.body,
                        clientRevision: clientRevision
                    ) else {
                        throw EditorSaveError.staleRevisionConflict
                    }

                    savedAny = true
                    let newBodyVersion = (try? await store.engine.reader.fetchSyncMetadata(noteID: noteID))?.fieldVersions["body"]
                        ?? max(dbBodyVersion + 1, entry.loadedServerRevision + 1)
                    loadedServerRevisionByNoteID[noteID] = newBodyVersion
                    loadedServerBodyByNoteID[noteID] = updated.note.body
                    loadedServerModifiedAtByNoteID[noteID] = updated.note.modifiedAt
                    if note?.id == noteID {
                        loadedNoteRevision = newBodyVersion
                    }
                    if var newer = pendingEditsByNoteID[noteID] {
                        newer.loadedServerRevision = newBodyVersion
                        pendingEditsByNoteID[noteID] = newer
                    }
                    if !updated.note.locked {
                        SpotlightIndexer.index(note: updated.note)
                    }
                    store.notifyNoteSaved(noteID)
                    if initialTitleByNoteID[noteID]?.isEmpty ?? true, !updated.note.title.isEmpty {
                        initialTitleByNoteID[noteID] = updated.note.title
                    }
                }
            } catch {
                // Restore unsaved edit so a transient failure never silently drops user typing,
                // while NEVER restoring locked plaintext once the vault has sealed.
                if entry.isLocked {
                    if !store.unlockedKeyring.isEmpty && store.unlockedNoteBodies[noteID] != nil {
                        if var newer = pendingEditsByNoteID[noteID] {
                            if entry.needsCreation {
                                newer.needsCreation = true
                                if newer.creationTag == nil {
                                    newer.creationTag = entry.creationTag
                                }
                                pendingEditsByNoteID[noteID] = newer
                            }
                        } else {
                            pendingEditsByNoteID[noteID] = entry
                        }
                    }
                } else {
                    if var newer = pendingEditsByNoteID[noteID] {
                        if entry.needsCreation {
                            newer.needsCreation = true
                            if newer.creationTag == nil {
                                newer.creationTag = entry.creationTag
                            }
                            pendingEditsByNoteID[noteID] = newer
                        }
                    } else {
                        pendingEditsByNoteID[noteID] = entry
                    }
                }

                let isNonRetryable: Bool = {
                    if let engramError = error as? EngramError {
                        switch engramError {
                        case .vaultLocked, .noteReadOnly, .noteLocked:
                            return true
                        default:
                            return false
                        }
                    }
                    return false
                }()
                if !isNonRetryable && pendingEditsByNoteID[noteID] != nil {
                    shouldScheduleRetry = true
                }

                let name = entry.displayTitle ?? (note?.id == noteID ? note?.displayTitle : nil) ?? "Untitled"
                lastFailedNoteName = name
            }
        }

        if let failedName = lastFailedNoteName {
            store.errorMessage = "Couldn't save “\(failedName)”."
        }

        if pendingEditsByNoteID.isEmpty {
            retryAttemptCount = 0
            if isDirty {
                isDirty = false
                allowSuddenTermination()
            }
        } else if shouldScheduleRetry {
            if retryAttemptCount < Self.maxSaveRetryAttempts {
                retryAttemptCount += 1
                retryTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, let self, !self.pendingEditsByNoteID.isEmpty else { return }
                    await self.enqueueSave()
                }
            }
        } else if savedAny {
            retryAttemptCount = 0
        }

        if savedAny {
            await store.refreshAll()
        }
    }

    public func flushPendingSaveSyncOnExit() {
        defer {
            cleanupTempAttachments()
            Self.purgeAllStaleTempPreviewDirs()
        }
        debounceTask?.cancel()
        maxDelayTask?.cancel()
        retryTask?.cancel()
        debounceTask = nil
        maxDelayTask = nil
        retryTask = nil
        guard let store, !pendingEditsByNoteID.isEmpty else { return }
        let orderedEntries = pendingEditsByNoteID.sorted { $0.value.revision < $1.value.revision }
        pendingEditsByNoteID.removeAll()
        let keyring = store.unlockedKeyring
        let unlockedNoteIDs = Set(store.unlockedNoteBodies.keys)
        let writer = store.engine.writer
        let sem = DispatchSemaphore(value: 0)
        final class FlushedIDBox: @unchecked Sendable {
            private let lock = NSLock()
            private var ids: [String] = []
            func set(_ newIDs: [String]) { lock.withLock { ids = newIDs } }
            func get() -> [String] { lock.withLock { ids } }
        }
        let flushedBox = FlushedIDBox()
        Task.detached {
            var written: [String] = []
            for (noteID, entry) in orderedEntries {
                if entry.needsCreation {
                    if (try? await writer.createNote(id: noteID, body: entry.body, initialTag: entry.creationTag)) != nil {
                        written.append(noteID)
                    }
                } else if entry.isLocked {
                    if !keyring.isEmpty && unlockedNoteIDs.contains(noteID) {
                        if (try? await writer.updateLockedNoteBody(id: noteID, newBody: entry.body, keyring: keyring)) != nil {
                            written.append(noteID)
                        }
                    }
                } else {
                    if (try? await writer.updateNoteBody(id: noteID, body: entry.body)) != nil {
                        written.append(noteID)
                    }
                }
            }
            flushedBox.set(written)
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 1.5)
        for id in flushedBox.get() {
            store.notifyNoteSaved(id)
        }
    }

    private func preventSuddenTermination() {
        #if os(macOS)
        ProcessInfo.processInfo.disableSuddenTermination()
        #endif
    }

    private func allowSuddenTermination() {
        #if os(macOS)
        ProcessInfo.processInfo.enableSuddenTermination()
        #endif
    }

    private func promoteLazyDraftIfNeeded() async {
        guard isLazyDraft, let current = note else { return }
        isLazyDraft = false
        let initialTag = lazyDraftInitialTag
        lazyDraftInitialTag = nil
        if !isDirty {
            isDirty = true
            preventSuddenTermination()
        }
        editRevision += 1
        pendingEditsByNoteID[current.id] = PendingEdit(
            body: current.body,
            isLocked: false,
            revision: editRevision,
            loadedServerRevision: 0,
            needsCreation: true,
            creationTag: initialTag,
            displayTitle: current.displayTitle
        )
        await flushPendingSave(commitTitle: false)
    }

    // MARK: - Inline Attachment & Embed Resolution

    public func resolveInlineAttachment(_ filename: String) -> ResolvedInlineAttachment? {
        guard let store, let currentNote = note else { return nil }
        let decodedFilename = filename.removingPercentEncoding ?? filename

        if currentNote.locked {
            guard store.unlockedNoteBodies[currentNote.id] != nil else { return nil }
            guard let entry = decryptedAttachmentsByFilename[filename] ?? decryptedAttachmentsByFilename[decodedFilename],
                  FileManager.default.fileExists(atPath: entry.url.path) else {
                return nil
            }
            return ResolvedInlineAttachment(
                url: entry.url,
                record: entry.record,
                ocrBoxes: [],
                transcript: transcriptsByHash[entry.record.blobHash]
            )
        }

        guard let att = attachments.first(where: { $0.filename == filename || $0.filename == decodedFilename }) else {
            return nil
        }
        guard store.engine.blobStore.exists(hash: att.blobHash) else { return nil }
        let url = store.engine.blobStore.url(forHash: att.blobHash)
        let terms = store.parsedSearchQuery.highlightTerms
        let allBoxes = ocrBoxesByHash[att.blobHash] ?? []
        let matchingBoxes = terms.isEmpty ? [] : allBoxes.filter { box in
            terms.contains { box.text.localizedCaseInsensitiveContains($0) }
        }
        let transcript = transcriptsByHash[att.blobHash]
        return ResolvedInlineAttachment(url: url, record: att, ocrBoxes: matchingBoxes, transcript: transcript)
    }

    public func resolveEmbed(targetNote: String, targetHeading: String?) -> (title: String, previewMarkdown: String)? {
        let cleanTarget = targetNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTarget.isEmpty else { return nil }

        // Prevent self-embeds against current title or aliases
        if let curTitle = note?.title, !curTitle.isEmpty,
           curTitle.caseInsensitiveCompare(cleanTarget) == .orderedSame {
            return nil
        }
        if parsedDoc.aliases.contains(where: { $0.caseInsensitiveCompare(cleanTarget) == .orderedSame }) {
            return nil
        }

        let key = embedCacheKey(targetNote: cleanTarget, targetHeading: targetHeading)
        return embedCache[key]
    }

    private func embedCacheKey(targetNote: String, targetHeading: String?) -> String {
        let n = targetNote.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let h = (targetHeading ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(n)#\(h)"
    }

    private func scheduleEmbedRefresh() {
        embedTask?.cancel()
        let embeds = parsedDoc.embeds
        let currentNoteID = note?.id
        guard !embeds.isEmpty, let store else {
            if !embedCache.isEmpty {
                embedCache.removeAll()
            }
            return
        }

        embedTask = Task { @MainActor [weak self, weak store] in
            guard let self, let store else { return }
            var updatedCache: [String: (title: String, previewMarkdown: String)] = [:]

            for embed in embeds {
                if Task.isCancelled { return }
                let targetName = (embed.targetNote ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let targetHeading = embed.targetHeading?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !targetName.isEmpty else { continue }

                guard let target = try? await store.engine.reader.fetchNoteByTitleOrAlias(targetName) else {
                    continue
                }
                // Cycle guard: never embed self
                if target.id == currentNoteID { continue }

                let key = self.embedCacheKey(targetNote: targetName, targetHeading: targetHeading)
                if target.locked {
                    updatedCache[key] = (title: target.displayTitle, previewMarkdown: "Locked note")
                } else {
                    let excerpt: String
                    if let heading = targetHeading, !heading.isEmpty {
                        excerpt = Self.extractHeadingSection(from: target.body, heading: heading)
                    } else {
                        excerpt = Self.stripFirstH1(from: target.body)
                    }
                    let sanitized = Self.stripNestedEmbeds(from: excerpt)
                    updatedCache[key] = (title: target.displayTitle, previewMarkdown: String(sanitized.prefix(1500)))
                }
            }

            guard !Task.isCancelled, self.note?.id == currentNoteID else { return }
            let changed = updatedCache.count != self.embedCache.count || updatedCache.contains { key, val in
                guard let prev = self.embedCache[key] else { return true }
                return prev.title != val.title || prev.previewMarkdown != val.previewMarkdown
            }
            self.embedCache = updatedCache
            if changed {
                self.editorController.textView?.contentDelegate.clearAttachmentCache()
                self.editorController.textView?.refreshDisplayAttributes()
            }
        }
    }

    private static func extractHeadingSection(from body: String, heading: String) -> String {
        let doc = MarkdownParser().parse(body)
        guard let idx = doc.headings.firstIndex(where: { $0.text.caseInsensitiveCompare(heading) == .orderedSame }) else {
            return stripFirstH1(from: body)
        }
        let target = doc.headings[idx]
        let ns = body as NSString
        guard NSMaxRange(target.range) <= ns.length else { return "" }
        let headerLine = ns.lineRange(for: target.range)
        let startLoc = NSMaxRange(headerLine)
        var endLoc = ns.length
        for next in doc.headings.dropFirst(idx + 1) {
            if next.level <= target.level {
                endLoc = next.range.location
                break
            }
        }
        guard endLoc > startLoc else { return "" }
        return ns.substring(with: NSRange(location: startLoc, length: endLoc - startLoc))
    }

    private static func stripFirstH1(from body: String) -> String {
        let lines = body.components(separatedBy: "\n")
        if let firstIdx = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           lines[firstIdx].trimmingCharacters(in: .whitespaces).hasPrefix("# ") {
            var remaining = lines
            remaining.remove(at: firstIdx)
            return remaining.joined(separator: "\n")
        }
        return body
    }

    private static func stripNestedEmbeds(from text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"!\[\[[^\]]+\]\]"#) else { return text }
        return regex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: ""
        )
    }

    // MARK: - Attachments (Files, Images, Audio Memos, Sketches)

    public func attachFiles(_ urls: [URL]) async {
        guard isEditable else { return }
        await promoteLazyDraftIfNeeded()
        for url in urls {
            guard let data = try? Data(contentsOf: url) else { continue }
            await attachBlobData(data, suggestedFilename: url.lastPathComponent, transcript: nil)
        }
    }

    public func attachImageData(_ data: Data, suggestedFilename: String) async {
        guard isEditable else { return }
        await promoteLazyDraftIfNeeded()
        await attachBlobData(data, suggestedFilename: suggestedFilename, transcript: nil)
    }

    public func attachAudioData(_ data: Data, transcript: String?) async {
        guard isEditable else { return }
        await promoteLazyDraftIfNeeded()
        let stamp = Self.attachmentTimestamp()
        await attachBlobData(data, suggestedFilename: "voice-memo-\(stamp).m4a", transcript: transcript)
    }

    public func attachSketch(_ doc: SketchDocument) async {
        guard isEditable else { return }
        await promoteLazyDraftIfNeeded()
        do {
            let data = try doc.encodedJSON()
            let stamp = Self.attachmentTimestamp()
            await attachBlobData(data, suggestedFilename: "sketch-\(stamp).engramsketch", transcript: nil)
        } catch {
            store?.errorMessage = "Couldn't save sketch."
        }
    }

    public func updateSketch(filename: String, document: SketchDocument) async {
        guard let store, let currentNote = note, isEditable else { return }
        do {
            let data = try document.encodedJSON()

            if currentNote.locked {
                await flushPendingSave(commitTitle: false)
                let sealedFile = try await store.engine.writer.attachSealedFileToLockedNote(
                    noteID: currentNote.id,
                    data: data,
                    filename: filename,
                    mimeType: "application/vnd.engram.sketch",
                    keyring: store.unlockedKeyring,
                    blobStore: store.engine.blobStore
                )
                store.notifyBlobSaved(sealedFile.sealedBlobHash)
                store.notifyNoteSaved(currentNote.id)

                if let refreshed = try? await store.engine.reader.fetchNote(id: currentNote.id) {
                    note = refreshed
                }

                let tempURL = try writeTempPreviewFile(data: data, filename: sealedFile.filename)
                let virtualRec = AttachmentRecord(
                    noteID: currentNote.id,
                    blobHash: sealedFile.sealedBlobHash,
                    filename: sealedFile.filename,
                    mimeType: sealedFile.mimeType,
                    kind: .sketch,
                    size: sealedFile.size
                )
                decryptedAttachmentsByFilename[sealedFile.filename] = (tempURL, virtualRec)
                attachments.append(virtualRec)

                // Point existing Markdown link to the updated sealed sketch filename
                if sealedFile.filename != filename {
                    let oldRef = filename.contains(" ") ? "<\(filename)>" : filename
                    let newRef = sealedFile.filename.contains(" ") ? "<\(sealedFile.filename)>" : sealedFile.filename
                    applyBodyReplacement(from: "(\(oldRef))", to: "(\(newRef))")
                }
            } else {
                let (newHash, newSize) = try store.engine.blobStore.store(data)
                if let existingIdx = attachments.firstIndex(where: { $0.filename == filename }) {
                    let oldRecord = attachments[existingIdx]
                    try await store.engine.writer.removeAttachment(id: oldRecord.id, noteID: currentNote.id)
                    let updated = try await store.engine.writer.registerAttachment(
                        noteID: currentNote.id,
                        blobHash: newHash,
                        filename: filename,
                        mimeType: "application/vnd.engram.sketch",
                        size: newSize
                    )
                    attachments[existingIdx] = updated
                } else {
                    let created = try await store.engine.writer.registerAttachment(
                        noteID: currentNote.id,
                        blobHash: newHash,
                        filename: filename,
                        mimeType: "application/vnd.engram.sketch",
                        size: newSize
                    )
                    attachments.append(created)
                }
                store.notifyBlobSaved(newHash)
                store.notifyNoteSaved(currentNote.id)
            }

            editorController.textView?.contentDelegate.clearAttachmentCache()
            editorController.textView?.refreshDisplayAttributes()
        } catch {
            store.errorMessage = "Couldn't update sketch."
        }
    }

    private func attachBlobData(_ data: Data, suggestedFilename: String, transcript: String?) async {
        guard let store, let currentNote = note else { return }
        let cleanTranscript = transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyTranscript = (cleanTranscript?.isEmpty == false) ? cleanTranscript : nil

        do {
            if currentNote.locked {
                guard store.unlockedNoteBodies[currentNote.id] != nil, !store.unlockedKeyring.isEmpty else { return }
                await flushPendingSave(commitTitle: false)
                let mime = BlobStore.mimeType(forFilename: suggestedFilename)
                let sealedFile = try await store.engine.writer.attachSealedFileToLockedNote(
                    noteID: currentNote.id,
                    data: data,
                    filename: suggestedFilename,
                    mimeType: mime,
                    keyring: store.unlockedKeyring,
                    blobStore: store.engine.blobStore
                )
                store.notifyBlobSaved(sealedFile.sealedBlobHash)
                store.notifyNoteSaved(currentNote.id)

                if let refreshed = try? await store.engine.reader.fetchNote(id: currentNote.id) {
                    note = refreshed
                }

                let tempURL = try writeTempPreviewFile(data: data, filename: sealedFile.filename)
                let kind = AttachmentKind.from(filename: sealedFile.filename, mimeType: sealedFile.mimeType)
                let virtualRec = AttachmentRecord(
                    noteID: currentNote.id,
                    blobHash: sealedFile.sealedBlobHash,
                    filename: sealedFile.filename,
                    mimeType: sealedFile.mimeType,
                    kind: kind,
                    size: sealedFile.size
                )
                decryptedAttachmentsByFilename[sealedFile.filename] = (tempURL, virtualRec)
                if let nonEmptyTranscript {
                    // Keep locked audio transcript strictly in memory (never written to plaintext SQLite)
                    transcriptsByHash[sealedFile.sealedBlobHash] = nonEmptyTranscript
                }
                attachments.append(virtualRec)

                let ref = sealedFile.filename.contains(" ") ? "<\(sealedFile.filename)>" : sealedFile.filename
                let markdown = (kind == .image || kind == .gif || kind == .sketch)
                    ? "\n![](\(ref))\n"
                    : "\n[\(sealedFile.filename)](\(ref))\n"
                editorController.insertSnippet(markdown)
            } else {
                let (hash, size) = try store.engine.blobStore.store(data)
                let existingNames = Set(attachments.map(\.filename))
                let safeName = BlobStore.sanitizeFilename(suggestedFilename, existingNames: existingNames)
                let mime = BlobStore.mimeType(forFilename: safeName)
                let record = try await store.engine.writer.registerAttachment(
                    noteID: currentNote.id,
                    blobHash: hash,
                    filename: safeName,
                    mimeType: mime,
                    size: size
                )
                if let nonEmptyTranscript {
                    try await store.engine.writer.upsertBlobTranscript(blobHash: hash, text: nonEmptyTranscript)
                    transcriptsByHash[hash] = nonEmptyTranscript
                }
                attachments.append(record)
                store.notifyBlobSaved(hash)

                let ref = safeName.contains(" ") ? "<\(safeName)>" : safeName
                let markdown = (record.kind == .image || record.kind == .gif || record.kind == .sketch)
                    ? "\n![](\(ref))\n"
                    : "\n[\(safeName)](\(ref))\n"
                editorController.insertSnippet(markdown)
            }
        } catch {
            store.errorMessage = "Couldn't attach file."
        }
    }

    // MARK: - Surgical YAML Frontmatter Property Mutation

    /// Surgically updates YAML frontmatter via `FrontMatterParser` through `editorController`
    /// so Undo, cursor position, and debounced autosave work seamlessly.
    public func applyPropertyMutation(_ transform: (String) -> String) {
        guard let currentNote = note, isEditable else { return }
        #if os(macOS)
        let currentText = editorController.textView?.string ?? currentBody
        #else
        let currentText = editorController.textView?.text ?? currentBody
        #endif
        let updatedText = transform(currentText)
        guard updatedText != currentText else { return }

        if let tv = editorController.textView {
            let oldNS = currentText as NSString
            let newNS = updatedText as NSString
            let oldLen = oldNS.length
            let newLen = newNS.length

            var prefix = 0
            let minLen = min(oldLen, newLen)
            while prefix < minLen && oldNS.character(at: prefix) == newNS.character(at: prefix) {
                prefix += 1
            }

            var suffix = 0
            let maxSuffix = minLen - prefix
            while suffix < maxSuffix {
                let oldChar = oldNS.character(at: oldLen - 1 - suffix)
                let newChar = newNS.character(at: newLen - 1 - suffix)
                guard oldChar == newChar else { break }
                suffix += 1
            }

            let replaceRange = NSRange(location: prefix, length: oldLen - prefix - suffix)
            let replacement = newNS.substring(with: NSRange(location: prefix, length: newLen - prefix - suffix))
            let delta = (replacement as NSString).length - replaceRange.length

            #if os(macOS)
            let sel = tv.selectedRange()
            #else
            let sel = tv.selectedRange
            #endif
            let newSelection: NSRange
            if sel.location >= NSMaxRange(replaceRange) {
                newSelection = NSRange(location: max(0, sel.location + delta), length: sel.length)
            } else if sel.location <= replaceRange.location {
                newSelection = sel
            } else {
                let clampedLoc = min(replaceRange.location + (replacement as NSString).length, newLen)
                newSelection = NSRange(location: clampedLoc, length: 0)
            }

            tv.applyTextEdit(TextEdit(replaceRange: replaceRange, replacement: replacement, newSelection: newSelection))
        } else {
            let parsed = MarkdownParser().parse(updatedText)
            handleTextChanged(noteID: currentNote.id, newBody: updatedText, parsed: parsed)
            externalRevision += 1
        }
    }

    private func applyBodyReplacement(from needle: String, to replacement: String) {
        applyPropertyMutation { text in
            guard let range = text.range(of: needle) else { return text }
            var copy = text
            copy.replaceSubrange(range, with: replacement)
            return copy
        }
    }

    // MARK: - Folds, Headings & Autocomplete

    public func handleToggleFold(foldKey: String, folded: Bool) {
        guard let store, let noteID = note?.id else { return }
        if folded {
            foldKeys.insert(foldKey)
        } else {
            foldKeys.remove(foldKey)
        }
        guard !isLazyDraft else { return }
        Task {
            try? await store.engine.writer.setFolded(noteID: noteID, foldKey: foldKey, folded: folded)
        }
    }

    public func loadAutocompleteHeadings(forNoteTitle title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            autocompleteTargetHeadings = parsedDoc.headings
            return
        }
        guard let store else { return }
        Task { @MainActor [weak self, weak store] in
            guard let self, let store else { return }
            let fetched: [ParsedHeading]
            if let target = try? await store.engine.reader.fetchNoteByTitleOrAlias(clean), !target.locked {
                fetched = MarkdownParser().parse(target.body).headings
            } else {
                fetched = []
            }
            if case let .wikiHeading(currentTitle) = self.autocompleteTrigger?.kind,
               currentTitle.caseInsensitiveCompare(clean) == .orderedSame {
                self.autocompleteTargetHeadings = fetched
            }
        }
    }

    public func jumpToHeading(named headingText: String) {
        if let hit = parsedDoc.headings.first(where: { $0.text.caseInsensitiveCompare(headingText) == .orderedSame }) {
            editorController.scrollToRange(hit.range)
        }
    }

    // MARK: - Locked Note Decryption Helpers

    private func decryptLockedNoteIntoSession(_ note: Note, store: LibraryStore) -> [AttachmentRecord] {
        guard note.locked, let cipher = note.cipher else { return [] }
        var matchedKey: SymmetricKey?
        var decodedPayload: SealedNotePayload?

        for key in store.unlockedKeyring.values {
            if let payload = try? VaultCrypto.openNotePayload(cipher, using: key) {
                matchedKey = key
                decodedPayload = payload
                break
            }
        }
        guard let key = matchedKey, let payload = decodedPayload else { return [] }
        store.unlockedNoteBodies[note.id] = payload.body

        var virtualRecords: [AttachmentRecord] = []
        for sf in payload.files {
            guard let sealedBytes = try? store.engine.blobStore.read(hash: sf.sealedBlobHash),
                  let plainBytes = try? VaultCrypto.openBytes(sealedBytes, using: key),
                  let tempURL = try? writeTempPreviewFile(data: plainBytes, filename: sf.filename) else {
                continue
            }
            let kind = AttachmentKind.from(filename: sf.filename, mimeType: sf.mimeType)
            let record = AttachmentRecord(
                noteID: note.id,
                blobHash: sf.sealedBlobHash,
                filename: sf.filename,
                mimeType: sf.mimeType,
                kind: kind,
                size: sf.size,
                width: sf.width,
                height: sf.height
            )
            decryptedAttachmentsByFilename[sf.filename] = (tempURL, record)
            virtualRecords.append(record)
        }
        return virtualRecords
    }

    private func writeTempPreviewFile(data: Data, filename: String) throws -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: Self.tempPreviewsRootDir.path) {
            try fm.createDirectory(
                at: Self.tempPreviewsRootDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        if !fm.fileExists(atPath: tempPreviewDir.path) {
            try fm.createDirectory(
                at: tempPreviewDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let ext = (filename as NSString).pathExtension
        let safeTempName = ext.isEmpty
            ? UUID().uuidString.lowercased()
            : "\(UUID().uuidString.lowercased()).\(ext)"
        let url = tempPreviewDir.appendingPathComponent(safeTempName)
        try data.write(to: url, options: [.atomic])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    private static func attachmentTimestamp() -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss"
        return df.string(from: Date())
    }
}
