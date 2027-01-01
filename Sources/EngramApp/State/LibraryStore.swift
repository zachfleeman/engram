#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import CoreGraphics
import CryptoKit
import ImageIO
import LocalAuthentication
import EngramCore
import EngramEditor
import EngramSync

public struct ToastNotice: Identifiable {
    public let id = UUID()
    public var message: String
    public var undoLabel: String?
    public var onUndo: (() -> Void)?
}

public enum VaultUnlockResult: Sendable, Equatable {
    case unlocked
    case cancelled
    case failed
}

private final class WeakEditorSessionBox {
    weak var value: EditorSession?
    init(_ value: EditorSession) { self.value = value }
}

/// Main-actor reactive store managing library state, multi-pane editor sessions,
/// search interruption, history navigation, workspaces, auto-lock, sync transports,
/// daily notes, templates, saved searches, version history, graph, table, and canvas.
@MainActor
@Observable
public final class LibraryStore {
    public let engine: EngramEngine
    public let preferences: AppPreferences

    // Multi-pane Editor Sessions
    public let primarySession: EditorSession
    public var splitSession: EditorSession? = nil
    @ObservationIgnored private var detachedSessionBoxes: [WeakEditorSessionBox] = []

    // Backwards-compatible forwarding properties to `primarySession`
    public var editorController: EngramEditorController { primarySession.editorController }

    public var activeNote: Note? {
        get { primarySession.note }
        set { primarySession.note = newValue }
    }
    public var activeExternalRevision: Int {
        get { primarySession.externalRevision }
        set { primarySession.externalRevision = newValue }
    }
    public var activeParsedDoc: ParsedDocument {
        get { primarySession.parsedDoc }
        set { primarySession.parsedDoc = newValue }
    }
    public var activeFoldKeys: Set<String> {
        get { primarySession.foldKeys }
        set { primarySession.foldKeys = newValue }
    }
    public var activeHeadingID: String? {
        get { primarySession.activeHeadingID }
        set { primarySession.activeHeadingID = newValue }
    }
    public var activeBacklinks: [BacklinkMatch] {
        get { primarySession.backlinks }
        set { primarySession.backlinks = newValue }
    }
    public var activeUnlinkedMentions: [BacklinkMatch] {
        get { primarySession.unlinkedMentions }
        set { primarySession.unlinkedMentions = newValue }
    }
    public var activeAttachments: [AttachmentRecord] {
        get { primarySession.attachments }
        set { primarySession.attachments = newValue }
    }
    public var activeOCRBoxesByHash: [String: [OCRWordBox]] {
        get { primarySession.ocrBoxesByHash }
        set { primarySession.ocrBoxesByHash = newValue }
    }
    public var autocompleteTrigger: AutocompleteTrigger? {
        get { primarySession.autocompleteTrigger }
        set { primarySession.autocompleteTrigger = newValue }
    }
    public var autocompleteTargetHeadings: [ParsedHeading] {
        get { primarySession.autocompleteTargetHeadings }
        set { primarySession.autocompleteTargetHeadings = newValue }
    }

    // Navigation & Filtering
    public var activeSection: LibrarySection = .notes
    public var activeWorkspace: String? = nil
    public var searchText: String = ""
    public var parsedSearchQuery: SearchQuery = SearchQuery.parse("")

    // Lightweight sidebar & list models (never hold full note bodies in list rows)
    public var counts: SectionCounts = SectionCounts()
    public var tagTree: [TagTreeNode] = []
    public var allTags: [TagInfo] = []
    public var noteSummaries: [NoteSummary] = []
    public var savedSearches: [SavedSearch] = []
    public var templateNotes: [NoteSummary] = []
    public var propertyRows: [PropertyRowSummary] = []
    public var allNoteTitles: [(id: String, title: String)] = []
    public var allNoteTitlesAndAliases: [(id: String, title: String, aliases: [String], modifiedAt: Int64)] = []

    // Selection
    public var selectedNoteIDs: Set<String> = []
    /// Notes recently created or edited by an external MCP agent (cleared once opened).
    public var agentModifiedNoteIDs: Set<String> = []

    // Encryption Session (in-memory only while unlocked!)
    public var unlockedKeyring: [String: SymmetricKey] = [:]
    public var unlockedNoteBodies: [String: String] = [:]
    public var vaultHint: String? = nil
    public var hasConfiguredVault: Bool = false

    // Sync Transport & Callbacks (strict mutual exclusion via `preferences.syncMode`)
    public var linkedVaultAdapter: VaultMirrorAdapter? = nil
    public var cloudKitStatus: CloudKitSyncStatus = .idle
    public var onNoteSavedForSync: ((String) -> Void)?
    public var onNoteDeletedForSync: ((String) -> Void)?
    public var onTagChangedForSync: ((String) -> Void)?
    public var onVaultKeyChangedForSync: ((String) -> Void)?
    public var onBlobSavedForSync: ((String) -> Void)?
    public var onSyncTransportChanged: ((SyncTransportMode) -> Void)?
    public var onSyncCloudKitNow: (() async -> Void)?

    // UI Panels & Overlays
    public var showInfoPanel: Bool = false
    public var infoPanelTab: Int = 0 // 0 = Info, 1 = TOC, 2 = Backlinks
    public var infoPanelScrollToken: Int = 0
    public var showQuickOpen: Bool = false
    public var pendingLockNoteID: String? = nil
    public var showSetPasswordForLock: Bool = false
    public var showUnlockForLock: Bool = false
    public var presentEditorRequestID: Int = 0
    public var dismissEditorRequestID: Int = 0
    public var suppressAutoBiometricNoteID: String? = nil
    public var toast: ToastNotice? = nil
    public var errorMessage: String? = nil

    public func requestPresentEditor() {
        presentEditorRequestID &+= 1
    }

    public func requestDismissEditor() {
        dismissEditorRequestID &+= 1
    }

    // History
    public var backHistory: [String] = []
    public var forwardHistory: [String] = []
    private var isNavigatingHistory = false

    // Background Tasks & System Observers
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var linkedVaultDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var webDAVDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var isWebDAVSyncing = false
    @ObservationIgnored private nonisolated(unsafe) var autoLockTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var externalChangePollTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var externalChangeObserver: NSObjectProtocol?
    @ObservationIgnored private var lastObservedChangeSeq: Int64 = 0
    @ObservationIgnored private nonisolated(unsafe) var terminateObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private nonisolated(unsafe) var appObservers: [NSObjectProtocol] = []

    // Downsampled list thumbnail cache keyed by blobHash
    @ObservationIgnored private let thumbnailCache = NSCache<NSString, PlatformImage>()
    public var loadedThumbnails: [String: PlatformImage] = [:]
    @ObservationIgnored private var inFlightThumbnails: Set<String> = []
    @ObservationIgnored private var failedThumbnailHashes: Set<String> = []
    #if os(iOS)
    @ObservationIgnored private var backgroundedAt: Date? = nil
    #endif

    public init(engine: EngramEngine, preferences: AppPreferences) {
        self.engine = engine
        self.preferences = preferences
        self.primarySession = EditorSession(store: nil)
        self.primarySession.store = self

        EngramIntentBridge.shared.store = self

        #if os(macOS)
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushAllSessionsSyncOnExit()
            }
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        let sleepObs = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.lockSessionNow()
            }
        }
        let screenObs = wsCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.lockSessionNow()
            }
        }
        let wakeObs = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.preferences.syncMode == .icloud {
                    await self.onSyncCloudKitNow?()
                } else if self.preferences.syncMode == .webdav {
                    await self.syncWebDAVNow()
                }
            }
        }
        let activeObs = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.preferences.syncMode == .icloud {
                    await self.onSyncCloudKitNow?()
                } else if self.preferences.syncMode == .webdav {
                    await self.syncWebDAVNow()
                }
            }
        }
        workspaceObservers = [sleepObs, screenObs, wakeObs]
        appObservers = [activeObs]
        startAutoLockMonitor()
        #else
        terminateObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushAllSessionsSyncOnExit()
            }
        }
        let bgObs = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushAllSessionsSyncOnExit()
                self?.backgroundedAt = Date()
            }
        }
        let fgObs = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let since = self.backgroundedAt {
                    self.backgroundedAt = nil
                    let mins = self.preferences.autoLockMinutes
                    if mins > 0 && !self.unlockedKeyring.isEmpty && Date().timeIntervalSince(since) >= Double(mins * 60) {
                        await self.lockSessionNow()
                    }
                }
                if self.preferences.syncMode == .icloud {
                    await self.onSyncCloudKitNow?()
                } else if self.preferences.syncMode == .webdav {
                    await self.syncWebDAVNow()
                }
            }
        }
        workspaceObservers = [bgObs, fgObs]
        #endif
    }

    deinit {
        autoLockTask?.cancel()
        externalChangePollTask?.cancel()
        #if os(macOS)
        if let externalChangeObserver {
            DistributedNotificationCenter.default().removeObserver(externalChangeObserver)
        }
        #endif
        if let terminateObserver {
            NotificationCenter.default.removeObserver(terminateObserver)
        }
        #if os(macOS)
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            wsCenter.removeObserver(obs)
        }
        for obs in appObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        #else
        for obs in workspaceObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        #endif
    }

    #if os(macOS)
    private func startAutoLockMonitor() {
        autoLockTask?.cancel()
        autoLockTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { break }
                let minutes = self.preferences.autoLockMinutes
                guard minutes > 0, !self.unlockedKeyring.isEmpty else { continue }
                if let anyInput = CGEventType(rawValue: ~0) {
                    let idleSeconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
                    if idleSeconds >= Double(minutes * 60) {
                        await self.lockSessionNow()
                    }
                }
            }
        }
    }
    #endif

    private var allActiveSessions: [EditorSession] {
        detachedSessionBoxes.removeAll { $0.value == nil }
        var sessions: [EditorSession] = [primarySession]
        if let splitSession {
            sessions.append(splitSession)
        }
        for box in detachedSessionBoxes {
            if let s = box.value {
                sessions.append(s)
            }
        }
        return sessions
    }

    private func flushAllSessionsSyncOnExit() {
        for session in allActiveSessions {
            session.flushPendingSaveSyncOnExit()
        }
    }

    public func bootstrap() async {
        do {
            let initialCounts = try await engine.reader.sectionCounts()
            if initialCounts.notes == 0 && initialCounts.archive == 0 && initialCounts.trash == 0 {
                try await seedWelcomeNotes()
            }
            await refreshAll()
            if activeNote == nil, let first = noteSummaries.first {
                await selectNote(id: first.id, recordHistory: false)
            }
            if preferences.syncMode == .linkedFolder && !preferences.linkedVaultPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await configureSyncTransport(mode: .linkedFolder)
            }

            // Observe external sync/CLI updates and refresh open sessions via `externalRevision`
            Task { @MainActor [weak self] in
                guard let self else { return }
                for await event in self.engine.events() {
                    switch event {
                    case let .notesChanged(ids):
                        for nid in ids {
                            if let n = try? await self.engine.reader.fetchNote(id: nid), n.locked || n.trashed || n.deleted {
                                SpotlightIndexer.remove(noteID: nid)
                            }
                        }
                        await self.refreshAll()
                        for session in self.allActiveSessions {
                            await session.applyExternalReloadIfNeeded(changedIDs: ids)
                        }
                    case let .noteDeleted(id):
                        SpotlightIndexer.remove(noteID: id)
                        await self.refreshAll()
                    case .tagsChanged:
                        await self.refreshAll()
                    }
                }
            }

            // Observe cross-process CLI / MCP SQLite writes for instant live refresh & iCloud/sync push
            await startExternalChangeMonitoring()
        } catch {
            errorMessage = "Couldn't load library."
        }
    }

    private func startExternalChangeMonitoring() async {
        lastObservedChangeSeq = (try? await engine.reader.latestChangeSeq()) ?? 0

        #if os(macOS)
        if externalChangeObserver == nil {
            externalChangeObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(MCPCrossProcessSignal.notificationName),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.pollExternalChanges()
                }
            }
        }
        externalChangePollTask?.cancel()
        externalChangePollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self else { break }
                await self.pollExternalChanges()
            }
        }
        #endif
    }

    /// Reads cross-process SQLite `change_log` entries written by `engram-cli` / MCP agents,
    /// refreshes open editors & note lists, marks agent-modified badges, and triggers immediate sync.
    public func pollExternalChanges() async {
        do {
            let changes = try await engine.reader.fetchExternalChanges(
                afterSeq: lastObservedChangeSeq,
                excludingOrigin: "app"
            )
            guard !changes.isEmpty else { return }
            if let maxSeq = changes.map(\.seq).max() {
                lastObservedChangeSeq = maxSeq
            }

            var changedNoteIDs = Set<String>()
            var deletedNoteIDs = Set<String>()
            var mcpNoteIDs = Set<String>()
            var tagsChanged = false

            for change in changes {
                switch change.entity {
                case "note":
                    if let note = try? await engine.reader.fetchNote(id: change.entityID), !note.deleted {
                        changedNoteIDs.insert(change.entityID)
                        if change.origin == "mcp" {
                            mcpNoteIDs.insert(change.entityID)
                        }
                    } else {
                        deletedNoteIDs.insert(change.entityID)
                    }
                case "tag":
                    tagsChanged = true
                default:
                    break
                }
            }

            if !mcpNoteIDs.isEmpty {
                for id in mcpNoteIDs where activeNote?.id != id {
                    agentModifiedNoteIDs.insert(id)
                }
            }

            if !changedNoteIDs.isEmpty {
                engine.emit(.notesChanged(changedNoteIDs))
                for id in changedNoteIDs {
                    notifyNoteSaved(id)
                }
            }
            for id in deletedNoteIDs {
                agentModifiedNoteIDs.remove(id)
                engine.emit(.noteDeleted(id))
                notifyNoteDeleted(id)
            }
            if tagsChanged {
                engine.emit(.tagsChanged)
            }
        } catch {
            // Transient SQLite busy during external write; next poll catches up cleanly.
        }
    }

    // MARK: - Refresh & Search

    public func refreshAll() async {
        do {
            async let c = engine.reader.sectionCounts(workspaceTag: activeWorkspace)
            async let tags = engine.reader.listTags(workspaceTag: activeWorkspace)
            async let tree = engine.reader.fetchTagTree(workspaceTag: activeWorkspace)
            async let notes = engine.reader.listNotes(
                section: activeSection,
                searchQuery: parsedSearchQuery.isEmpty ? nil : parsedSearchQuery,
                workspaceTag: activeWorkspace,
                sortOrder: preferences.sortOrder
            )
            async let titlesAndAliases = engine.reader.listAllNoteTitlesAndAliases()
            async let searches = engine.reader.listSavedSearches()
            async let templates = engine.reader.listNotes(
                section: .tag("template"),
                workspaceTag: activeWorkspace,
                sortOrder: .titleAscending
            )

            self.counts = try await c
            self.allTags = try await tags
            self.tagTree = try await tree
            self.noteSummaries = try await notes
            let loadedTitlesAndAliases = try await titlesAndAliases
            self.allNoteTitlesAndAliases = loadedTitlesAndAliases
            self.allNoteTitles = loadedTitlesAndAliases
                .filter { !$0.title.isEmpty }
                .map { (id: $0.id, title: $0.title) }
            self.savedSearches = (try? await searches) ?? []
            self.templateNotes = (try? await templates) ?? []

            if preferences.showAsTable {
                await refreshPropertyRows()
            }

            let vaultKeys = (try? await engine.reader.listVaultKeys()) ?? []
            self.hasConfiguredVault = !vaultKeys.isEmpty
            self.vaultHint = vaultKeys.first?.hint
        } catch {
            errorMessage = "Couldn't refresh library."
        }
    }

    public func updateSearch(_ text: String) {
        searchText = text
        parsedSearchQuery = SearchQuery.parse(text)
        searchTask?.cancel()
        engine.reader.interruptCurrentRead()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled else { return }
            await refreshNotesListOnly()
        }
    }

    public func refreshNotesListOnly() async {
        do {
            self.noteSummaries = try await engine.reader.listNotes(
                section: activeSection,
                searchQuery: parsedSearchQuery.isEmpty ? nil : parsedSearchQuery,
                workspaceTag: activeWorkspace,
                sortOrder: preferences.sortOrder
            )
            if preferences.showAsTable {
                await refreshPropertyRows()
            }
        } catch {
            // Cancelled or interrupted search is expected during rapid typing
        }
    }

    public func selectSection(_ section: LibrarySection) async {
        await flushPendingSave()
        activeSection = section
        selectedNoteIDs.removeAll()
        await refreshNotesListOnly()
        if let first = noteSummaries.first {
            await selectNote(id: first.id, recordHistory: false)
        } else {
            await primarySession.clear()
        }
    }

    // MARK: - Saved Searches

    public func saveCurrentSearch(name: String) async {
        await saveSearch(name: name, query: searchText)
    }

    public func saveSearch(name: String, query: String) async {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanQuery.isEmpty else { return }
        do {
            _ = try await engine.writer.saveSavedSearch(name: cleanName, query: cleanQuery)
            await refreshAll()
        } catch {
            errorMessage = "Couldn't save search."
        }
    }

    public func deleteSavedSearch(id: String) async {
        do {
            try await engine.writer.deleteSavedSearch(id: id)
            if case let .savedSearch(activeID, _, _) = activeSection, activeID == id {
                activeSection = .notes
            }
            await refreshAll()
        } catch {
            errorMessage = "Couldn't delete saved search."
        }
    }

    // MARK: - Note Selection, Split Pane & Detached Windows

    public func selectNote(id: String, recordHistory: Bool = true, extendSelection: Bool = false) async {
        agentModifiedNoteIDs.remove(id)
        if extendSelection {
            if selectedNoteIDs.contains(id) {
                selectedNoteIDs.remove(id)
            } else {
                selectedNoteIDs.insert(id)
            }
            return
        }

        if primarySession.note?.id == id && !primarySession.isLazyDraft && selectedNoteIDs.count <= 1 {
            return
        }

        if primarySession.note?.id != id {
            suppressAutoBiometricNoteID = nil
        }

        await primarySession.flushPendingSave()

        if recordHistory && !isNavigatingHistory,
           let prevID = primarySession.note?.id,
           !primarySession.isLazyDraft,
           prevID != id {
            backHistory.append(prevID)
            if backHistory.count > 50 { backHistory.removeFirst() }
            forwardHistory.removeAll()
        }

        await primarySession.loadNote(id: id)
        if primarySession.note?.id == id {
            selectedNoteIDs = [id]
        }
    }

    public func openInSplit(noteID: String) async {
        if let existing = splitSession {
            await existing.loadNote(id: noteID)
        } else {
            let session = EditorSession(store: self)
            splitSession = session
            await session.loadNote(id: noteID)
        }
    }

    public func openInSplit(title: String, heading: String?) async {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }
        do {
            let targetID: String
            if let existing = try await engine.reader.fetchNoteByTitleOrAlias(cleanTitle) {
                targetID = existing.id
            } else {
                let created = try await engine.createNote(body: "# \(cleanTitle)\n\n")
                notifyNoteSaved(created.id)
                await refreshAll()
                targetID = created.id
            }
            await openInSplit(noteID: targetID)
            if let heading, !heading.isEmpty {
                let split = splitSession
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(30))
                    split?.jumpToHeading(named: heading)
                }
            }
        } catch {
            errorMessage = "Couldn't open note."
        }
    }

    public func closeSplit() async {
        guard let split = splitSession else { return }
        await split.flushPendingSave()
        split.cleanupTempAttachments()
        splitSession = nil
    }

    public func makeDetachedSession(noteID: String) -> EditorSession {
        detachedSessionBoxes.removeAll { $0.value == nil }
        let session = EditorSession(store: self)
        detachedSessionBoxes.append(WeakEditorSessionBox(session))
        Task { @MainActor in
            await session.loadNote(id: noteID)
        }
        return session
    }

    public func releaseDetachedSession(_ session: EditorSession) async {
        await session.flushPendingSave()
        session.cleanupTempAttachments()
        detachedSessionBoxes.removeAll { $0.value == nil || $0.value === session }
    }

    /// Toggles the Info drawer or scrolls it directly to Info (0), TOC (1), or Backlinks (2).
    public func toggleInfoPanel(tab: Int) {
        if showInfoPanel && infoPanelTab == tab {
            showInfoPanel = false
        } else {
            infoPanelTab = tab
            infoPanelScrollToken += 1
            showInfoPanel = true
        }
    }

    public func loadAutocompleteHeadings(forNoteTitle title: String) {
        primarySession.loadAutocompleteHeadings(forNoteTitle: title)
    }

    /// Moves note-list selection up or down by `delta` (`↑` / `↓` keyboard navigation).
    public func moveNoteSelection(delta: Int) async {
        guard !noteSummaries.isEmpty else { return }
        let currentIdx = activeNote.flatMap { cur in noteSummaries.firstIndex(where: { $0.id == cur.id }) }
        let nextIdx: Int
        if let currentIdx {
            nextIdx = min(max(0, currentIdx + delta), noteSummaries.count - 1)
        } else {
            nextIdx = delta >= 0 ? 0 : noteSummaries.count - 1
        }
        await selectNote(id: noteSummaries[nextIdx].id)
    }

    /// Returns a cached downsampled 104×104px (@2x 52pt) thumbnail or starts an off-main-thread decode.
    public func thumbnailImage(forBlobHash hash: String) -> PlatformImage? {
        if let cached = loadedThumbnails[hash] ?? thumbnailCache.object(forKey: hash as NSString) {
            return cached
        }
        guard !inFlightThumbnails.contains(hash), !failedThumbnailHashes.contains(hash) else { return nil }
        let blobURL = engine.blobStore.url(forHash: hash)
        guard FileManager.default.fileExists(atPath: blobURL.path) else {
            failedThumbnailHashes.insert(hash)
            return nil
        }
        inFlightThumbnails.insert(hash)

        Task.detached(priority: .utility) {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 120
            ]
            var decoded: PlatformImage?
            if let src = CGImageSourceCreateWithURL(blobURL as CFURL, nil),
               let cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                #if os(macOS)
                decoded = NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
                #else
                decoded = UIImage(cgImage: cgImg)
                #endif
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.inFlightThumbnails.remove(hash)
                if let decoded {
                    self.thumbnailCache.setObject(decoded, forKey: hash as NSString)
                    self.loadedThumbnails[hash] = decoded
                } else {
                    self.failedThumbnailHashes.insert(hash)
                }
            }
        }
        return nil
    }

    public func goBack() async {
        guard let prevID = backHistory.popLast() else { return }
        if let cur = activeNote?.id, !primarySession.isLazyDraft { forwardHistory.append(cur) }
        isNavigatingHistory = true
        await selectNote(id: prevID, recordHistory: false)
        isNavigatingHistory = false
    }

    public func goForward() async {
        guard let nextID = forwardHistory.popLast() else { return }
        if let cur = activeNote?.id, !primarySession.isLazyDraft { backHistory.append(cur) }
        isNavigatingHistory = true
        await selectNote(id: nextID, recordHistory: false)
        isNavigatingHistory = false
    }

    public func refreshBacklinks(for note: Note) async {
        if primarySession.note?.id == note.id {
            await primarySession.refreshBacklinks()
        }
        if splitSession?.note?.id == note.id {
            await splitSession?.refreshBacklinks()
        }
    }

    // MARK: - Live Editing & Flush Forwarding

    public func handleEditorTextChanged(noteID: String, newBody: String, parsed: ParsedDocument) {
        primarySession.handleTextChanged(noteID: noteID, newBody: newBody, parsed: parsed)
    }

    public func flushPendingSave(commitTitle: Bool = true) async {
        for session in allActiveSessions {
            await session.flushPendingSave(commitTitle: commitTitle)
        }
    }

    public func commitTitleRenameIfNeeded(forNoteID noteID: String) async {
        await primarySession.commitTitleRenameIfNeeded(forNoteID: noteID)
    }

    // MARK: - Daily Notes & Templates

    public func openDailyNote(for date: Date = Date()) async {
        let format = preferences.dailyNoteDateFormat.trimmingCharacters(in: .whitespacesAndNewlines)
        let df = DateFormatter()
        df.dateFormat = format.isEmpty ? "yyyy-MM-dd" : format
        let title = df.string(from: date)

        do {
            if let existing = try await engine.reader.fetchNoteByTitle(title) {
                if activeSection == .archive || activeSection == .trash || activeSection == .locked {
                    activeSection = .notes
                    await refreshNotesListOnly()
                }
                await selectNote(id: existing.id, recordHistory: true)
            } else {
                let cleanTag = preferences.dailyNoteTag.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
                selectedNoteIDs.removeAll()
                await primarySession.loadLazyDailyNote(
                    title: title,
                    body: "# \(title)\n\n",
                    tag: cleanTag.isEmpty ? nil : cleanTag
                )
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(40))
                primarySession.editorController.focusEditor()
            }
        } catch {
            errorMessage = "Couldn't open daily note."
        }
    }

    public func createFromTemplate(noteID: String, title: String? = nil) async {
        await flushPendingSave()
        do {
            guard let template = try await engine.reader.fetchNote(id: noteID) else { return }
            guard !template.locked else {
                errorMessage = "Unlock template before using it."
                return
            }

            let now = Date()
            let dateFmt = preferences.dailyNoteDateFormat.trimmingCharacters(in: .whitespacesAndNewlines)
            let df = DateFormatter()
            df.dateFormat = dateFmt.isEmpty ? "yyyy-MM-dd" : dateFmt
            let dateStr = df.string(from: now)
            let timeStr = now.formatted(date: .omitted, time: .shortened)
            let resolvedTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? title!
                : template.displayTitle

            var rendered = template.body
                .replacingOccurrences(of: "{{date}}", with: dateStr)
                .replacingOccurrences(of: "{{time}}", with: timeStr)
                .replacingOccurrences(of: "{{title}}", with: resolvedTitle)

            // Strip `#template` inline tag safely using the Markdown parser (ignores code blocks)
            let parsed = MarkdownParser().parse(rendered)
            let templateTagRanges = parsed.spans.compactMap { span -> NSRange? in
                guard case let .tag(path) = span.kind,
                      path.caseInsensitiveCompare("template") == .orderedSame else { return nil }
                return span.range
            }
            if !templateTagRanges.isEmpty {
                var ns = rendered as NSString
                for range in templateTagRanges.reversed() {
                    var removeRange = range
                    if NSMaxRange(removeRange) < ns.length && ns.substring(with: NSRange(location: NSMaxRange(removeRange), length: 1)) == " " {
                        removeRange.length += 1
                    } else if removeRange.location > 0 && ns.substring(with: NSRange(location: removeRange.location - 1, length: 1)) == " " {
                        removeRange.location -= 1
                        removeRange.length += 1
                    }
                    ns = ns.replacingCharacters(in: removeRange, with: "") as NSString
                }
                rendered = (ns as String).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            let inheritTag: String?
            if case let .tag(path) = activeSection, path.caseInsensitiveCompare("template") != .orderedSame {
                inheritTag = path
            } else {
                inheritTag = activeWorkspace
            }

            let created = try await engine.createNote(body: rendered, initialTag: inheritTag)
            notifyNoteSaved(created.id)
            if activeSection == .archive || activeSection == .trash || activeSection == .locked {
                activeSection = .notes
            }
            await refreshAll()
            await selectNote(id: created.id, recordHistory: true)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(40))
                primarySession.editorController.focusEditor()
            }
        } catch {
            errorMessage = "Couldn't create note from template."
        }
    }

    // MARK: - Version History & Conflict Resolution

    public func fetchRevisionsForActiveNote() async -> [NoteRevision] {
        guard let noteID = activeNote?.id, !primarySession.isLazyDraft else { return [] }
        return await fetchRevisions(forNoteID: noteID)
    }

    public func fetchRevisions(forNoteID noteID: String) async -> [NoteRevision] {
        (try? await engine.reader.listRevisions(noteID: noteID)) ?? []
    }

    public func fetchRevisionBody(id: String) async -> String? {
        try? await engine.reader.fetchRevisionBody(id: id, keyring: unlockedKeyring)
    }

    public func restoreRevision(id: String) async {
        await flushPendingSave(commitTitle: false)
        do {
            let previewBody = try? await engine.reader.fetchRevisionBody(id: id, keyring: unlockedKeyring)
            let restored = try await engine.writer.restoreRevision(id: id, keyring: unlockedKeyring)
            if restored.locked {
                if let previewBody {
                    unlockedNoteBodies[restored.id] = previewBody
                }
            } else {
                SpotlightIndexer.index(note: restored)
            }
            notifyNoteSaved(restored.id)
            engine.emit(.notesChanged([restored.id]))
            await refreshAll()

            for session in allActiveSessions where session.note?.id == restored.id {
                if restored.locked {
                    await session.reloadAfterVaultUnlock()
                } else {
                    session.note = restored
                    session.parsedDoc = MarkdownParser().parse(restored.body)
                    session.externalRevision += 1
                    await session.refreshBacklinks()
                }
            }
        } catch {
            errorMessage = "Couldn't restore version."
        }
    }

    public func resolveConflict(conflictNoteID: String, originalNoteID: String?, keepCopy: Bool, keepBoth: Bool) async {
        await flushPendingSave()
        do {
            guard let conflict = try await engine.reader.fetchNote(id: conflictNoteID) else { return }

            if keepBoth {
                let syncMeta = try await engine.reader.fetchSyncMetadata(noteID: conflictNoteID)
                try await engine.writer.applyRemoteNoteState(
                    id: conflict.id,
                    title: conflict.title,
                    body: conflict.body,
                    createdAt: conflict.createdAt,
                    modifiedAt: Note.nowMs(),
                    pinned: conflict.pinned,
                    pinnedInTags: conflict.pinnedInTags,
                    archived: conflict.archived,
                    trashed: conflict.trashed,
                    deleted: false,
                    readOnly: conflict.readOnly,
                    locked: conflict.locked,
                    cipher: conflict.cipher,
                    keyID: syncMeta?.keyID,
                    conflictOf: nil,
                    fieldVersions: syncMeta?.fieldVersions ?? [:],
                    tags: conflict.locked ? conflict.tags : nil
                )
                notifyNoteSaved(conflict.id)
                await refreshAll()
                if activeNote?.id == conflict.id {
                    await primarySession.loadNote(id: conflict.id)
                }
                return
            }

            if keepCopy {
                if let origID = originalNoteID,
                   let original = try await engine.reader.fetchNote(id: origID) {
                    _ = try? await engine.writer.createRevisionSnapshot(noteID: origID)
                    if original.locked && conflict.locked {
                        guard let conflictCipher = conflict.cipher else {
                            errorMessage = "Couldn't resolve conflict."
                            return
                        }
                        var plainBody: String?
                        for key in unlockedKeyring.values {
                            if let payload = try? VaultCrypto.openNotePayload(conflictCipher, using: key) {
                                plainBody = payload.body
                                break
                            }
                        }
                        guard let plainBody else {
                            errorMessage = "Unlock with your password first."
                            return
                        }
                        _ = try await engine.writer.updateLockedNoteBody(id: origID, newBody: plainBody, keyring: unlockedKeyring)
                        unlockedNoteBodies[origID] = plainBody
                    } else if !original.locked && !conflict.locked {
                        _ = try await engine.updateNoteBody(id: origID, body: conflict.body)
                    } else {
                        errorMessage = "Couldn't merge locked and unlocked notes."
                        return
                    }
                    try await engine.writer.setTrashed(id: conflictNoteID, trashed: true)
                    SpotlightIndexer.remove(noteID: conflictNoteID)
                    notifyNoteSaved(origID)
                    notifyNoteSaved(conflictNoteID)
                    await refreshAll()
                    await selectNote(id: origID, recordHistory: false)
                } else {
                    // Original no longer exists -> promote conflict copy to standalone note
                    await resolveConflict(conflictNoteID: conflictNoteID, originalNoteID: nil, keepCopy: false, keepBoth: true)
                }
            } else {
                // Keep original, move conflict copy to Trash
                try await engine.writer.setTrashed(id: conflictNoteID, trashed: true)
                SpotlightIndexer.remove(noteID: conflictNoteID)
                notifyNoteSaved(conflictNoteID)
                await refreshAll()
                if let origID = originalNoteID, (try? await engine.reader.fetchNote(id: origID)) != nil {
                    await selectNote(id: origID, recordHistory: false)
                } else if let first = noteSummaries.first {
                    await selectNote(id: first.id, recordHistory: false)
                } else {
                    await primarySession.clear()
                }
            }
        } catch {
            errorMessage = "Couldn't resolve conflict."
        }
    }

    // MARK: - Graph, Property Table & Spatial Canvas

    public func loadGraphData() async -> (nodes: [GraphNode], edges: [GraphEdge]) {
        do {
            let raw = try await engine.reader.listAllLinksForGraph(workspaceTag: activeWorkspace)
            var degrees: [String: Int] = [:]
            for edge in raw.edges {
                degrees[edge.sourceID, default: 0] += 1
                degrees[edge.targetID, default: 0] += 1
            }
            let nodes = raw.nodes.map { item in
                GraphNode(
                    id: item.id,
                    title: item.title.isEmpty ? "Untitled" : item.title,
                    tags: item.tags,
                    degree: degrees[item.id] ?? 0
                )
            }
            let edges = raw.edges.map { GraphEdge(sourceID: $0.sourceID, targetID: $0.targetID) }
            return (nodes, edges)
        } catch {
            return ([], [])
        }
    }

    public func refreshPropertyRows() async {
        do {
            propertyRows = try await engine.reader.listPropertyRows(
                section: activeSection,
                searchQuery: parsedSearchQuery.isEmpty ? nil : parsedSearchQuery,
                workspaceTag: activeWorkspace,
                sortOrder: preferences.sortOrder
            )
        } catch {
            // Cancelled or interrupted read
        }
    }

    @discardableResult
    public func createCanvasNote() async -> Note? {
        await flushPendingSave()
        let inheritTag: String?
        if case let .tag(path) = activeSection {
            inheritTag = path
        } else {
            inheritTag = activeWorkspace
        }
        do {
            let initialDoc = CanvasDocument()
            let jsonData = try initialDoc.encodedJSON(prettyPrinted: true)
            let (hash, size) = try engine.blobStore.store(jsonData)

            let body = "# Untitled Canvas\n\n[board.canvas](board.canvas)\n\n#canvas"
            let created = try await engine.createNote(body: body, initialTag: inheritTag)
            _ = try await engine.writer.registerAttachment(
                noteID: created.id,
                blobHash: hash,
                filename: "board.canvas",
                mimeType: "application/json",
                size: size
            )
            notifyBlobSaved(hash)
            notifyNoteSaved(created.id)

            if activeSection == .archive || activeSection == .trash || activeSection == .locked {
                activeSection = .notes
            }
            await refreshAll()
            await selectNote(id: created.id, recordHistory: true)
            return created
        } catch {
            errorMessage = "Couldn't create canvas."
            return nil
        }
    }

    public func loadCanvasDocument(for noteID: String) async -> CanvasDocument? {
        // Check regular attachments first
        if let atts = try? await engine.reader.listAttachments(noteID: noteID),
           let canvasAtt = atts.first(where: { $0.filename.lowercased().hasSuffix(".canvas") }),
           let data = try? engine.blobStore.read(hash: canvasAtt.blobHash),
           let doc = try? CanvasDocument.decodedJSON(data) {
            return doc
        }
        // Fallback for unlocked locked note with decrypted preview
        for session in allActiveSessions where session.note?.id == noteID {
            if let canvasAtt = session.attachments.first(where: { $0.filename.lowercased().hasSuffix(".canvas") }),
               let resolved = session.resolveInlineAttachment(canvasAtt.filename),
               let data = try? Data(contentsOf: resolved.url),
               let doc = try? CanvasDocument.decodedJSON(data) {
                return doc
            }
        }
        return nil
    }

    public func saveCanvasDocument(_ doc: CanvasDocument, for noteID: String) async {
        do {
            if let existingNote = try? await engine.reader.fetchNote(id: noteID), existingNote.locked {
                errorMessage = "Remove lock to edit canvas."
                return
            }
            let data = try doc.encodedJSON(prettyPrinted: true)
            let (newHash, newSize) = try engine.blobStore.store(data)
            let existingAtts = (try? await engine.reader.listAttachments(noteID: noteID)) ?? []
            let filename: String
            if let old = existingAtts.first(where: { $0.filename.lowercased().hasSuffix(".canvas") }) {
                filename = old.filename
                try await engine.writer.removeAttachment(id: old.id, noteID: noteID)
            } else {
                filename = "board.canvas"
            }
            let updatedRec = try await engine.writer.registerAttachment(
                noteID: noteID,
                blobHash: newHash,
                filename: filename,
                mimeType: "application/json",
                size: newSize
            )
            notifyBlobSaved(newHash)
            notifyNoteSaved(noteID)

            for session in allActiveSessions where session.note?.id == noteID {
                if let idx = session.attachments.firstIndex(where: { $0.filename == filename }) {
                    session.attachments[idx] = updatedRec
                } else {
                    session.attachments.append(updatedRec)
                }
            }
        } catch {
            errorMessage = "Couldn't save canvas."
        }
    }

    // MARK: - Sync Transport Mutual Exclusion & Linked Folder Lifecycle

    public func configureSyncTransport(mode: SyncTransportMode) async {
        if preferences.syncMode != mode {
            preferences.syncMode = mode
        }

        // Stop any active Linked Folder / WebDAV debounce tasks before changing transport
        linkedVaultDebounceTask?.cancel()
        linkedVaultDebounceTask = nil
        webDAVDebounceTask?.cancel()
        webDAVDebounceTask = nil
        if let existing = linkedVaultAdapter {
            await existing.stopWatching()
            linkedVaultAdapter = nil
        }

        onSyncTransportChanged?(mode)

        if mode == .webdav {
            if !preferences.webDAVServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await syncWebDAVNow()
            }
            return
        }

        guard mode == .linkedFolder else { return }

        let path = preferences.linkedVaultPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }

        let adapter = VaultMirrorAdapter(vaultURL: URL(fileURLWithPath: path))
        linkedVaultAdapter = adapter

        do {
            _ = try await adapter.sync(engine: engine)
            await refreshAll()
        } catch {
            errorMessage = "Couldn't sync linked folder."
        }

        await adapter.startWatching { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleLinkedVaultSync()
            }
        }
    }

    public func syncLinkedVaultNow() async {
        guard preferences.syncMode == .linkedFolder else { return }
        if linkedVaultAdapter == nil {
            let path = preferences.linkedVaultPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return }
            linkedVaultAdapter = VaultMirrorAdapter(vaultURL: URL(fileURLWithPath: path))
        }
        guard let adapter = linkedVaultAdapter else { return }
        await flushPendingSave(commitTitle: false)
        do {
            _ = try await adapter.sync(engine: engine)
            await refreshAll()
        } catch {
            errorMessage = "Couldn't sync linked folder."
        }
    }

    public func syncFolderNow() async {
        guard preferences.syncMode == .folderSync else { return }
        let path = preferences.folderSyncPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        await flushPendingSave(commitTitle: false)
        do {
            let adapter = try FolderSyncAdapter(rootURL: URL(fileURLWithPath: path))
            _ = try await adapter.syncPersisted(engine: engine)
            await refreshAll()
        } catch {
            errorMessage = "Couldn't sync folder."
        }
    }

    public func syncWebDAVNow() async {
        guard preferences.syncMode == .webdav else { return }
        let rawURL = preferences.webDAVServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawURL.isEmpty, !isWebDAVSyncing else { return }
        isWebDAVSyncing = true
        defer { isWebDAVSyncing = false }
        await flushPendingSave(commitTitle: false)
        do {
            let pass = preferences.webDAVPassphrase.trimmingCharacters(in: .whitespacesAndNewlines)
            let config = WebDAVSyncConfig(
                serverURL: rawURL,
                username: preferences.webDAVUsername,
                password: preferences.webDAVPassword,
                encryptionPassphrase: pass.isEmpty ? nil : pass
            )
            #if os(macOS)
            let deviceTag = "mac-engram"
            #else
            let deviceTag = "ios-engram"
            #endif
            let adapter = WebDAVSyncAdapter(config: config, deviceID: deviceTag)
            _ = try await adapter.sync(engine: engine)
            await refreshAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func scheduleWebDAVSync() {
        guard preferences.syncMode == .webdav else { return }
        webDAVDebounceTask?.cancel()
        webDAVDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            await self.syncWebDAVNow()
        }
    }

    private func scheduleLinkedVaultSync() {
        guard preferences.syncMode == .linkedFolder else { return }
        linkedVaultDebounceTask?.cancel()
        linkedVaultDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            await self.syncLinkedVaultNow()
        }
    }

    internal func notifyNoteSaved(_ noteID: String) {
        switch preferences.syncMode {
        case .icloud:
            onNoteSavedForSync?(noteID)
        case .webdav:
            scheduleWebDAVSync()
        case .linkedFolder:
            scheduleLinkedVaultSync()
        case .none, .folderSync:
            break
        }
    }

    internal func notifyNoteDeleted(_ noteID: String) {
        switch preferences.syncMode {
        case .icloud:
            onNoteDeletedForSync?(noteID)
        case .webdav:
            scheduleWebDAVSync()
        case .linkedFolder:
            scheduleLinkedVaultSync()
        case .none, .folderSync:
            break
        }
    }

    internal func notifyTagChanged(_ path: String) {
        if preferences.syncMode == .icloud {
            onTagChangedForSync?(path)
        }
    }

    public func notifyVaultKeyChanged(keyID: String) {
        if preferences.syncMode == .icloud {
            onVaultKeyChangedForSync?(keyID)
        }
    }

    internal func notifyBlobSaved(_ blobHash: String) {
        if preferences.syncMode == .icloud {
            onBlobSavedForSync?(blobHash)
        }
    }

    // MARK: - Note Actions

    public func createNewNote(body: String = "", focusEditor: Bool = true) async {
        await flushPendingSave()
        let inheritTag: String?
        if case let .tag(path) = activeSection {
            inheritTag = path
        } else {
            inheritTag = activeWorkspace
        }
        do {
            let note = try await engine.createNote(body: body, initialTag: inheritTag)
            notifyNoteSaved(note.id)
            if activeSection == .archive || activeSection == .trash || activeSection == .locked {
                activeSection = .notes
            }
            await refreshAll()
            await selectNote(id: note.id, recordHistory: true)
            if focusEditor {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(40))
                    primarySession.editorController.focusEditor()
                }
            }
        } catch {
            errorMessage = "Couldn't create note."
        }
    }

    public func togglePin(noteIDs: Set<String>, inTagScope: String? = nil) async {
        do {
            let scope = inTagScope
            for id in noteIDs {
                if let summary = noteSummaries.first(where: { $0.id == id }) {
                    let current = (scope != nil) ? summary.pinnedInScope : summary.pinned
                    try await engine.writer.setPinned(id: id, pinned: !current, tagScope: scope)
                } else if let active = activeNote, active.id == id {
                    try await engine.writer.setPinned(id: id, pinned: !active.pinned, tagScope: scope)
                }
                notifyNoteSaved(id)
            }
            for session in allActiveSessions {
                if let cur = session.note, noteIDs.contains(cur.id),
                   let reloaded = try await engine.reader.fetchNote(id: cur.id) {
                    session.note = reloaded
                }
            }
            await refreshAll()
        } catch {
            errorMessage = "Couldn't update pin."
        }
    }

    private func neighborNoteIDAfterRemoving(_ removedIDs: Set<String>, activeID: String?) -> String? {
        guard let activeID,
              let idx = noteSummaries.firstIndex(where: { $0.id == activeID }) else {
            return nil
        }
        if idx + 1 < noteSummaries.count {
            for candidate in noteSummaries[(idx + 1)...] where !removedIDs.contains(candidate.id) {
                return candidate.id
            }
        }
        if idx > 0 {
            for candidate in noteSummaries[..<idx].reversed() where !removedIDs.contains(candidate.id) {
                return candidate.id
            }
        }
        return nil
    }

    public func setArchived(noteIDs: Set<String>, archived: Bool) async {
        await flushPendingSave()
        let activeID = activeNote?.id
        let preferredNextID = activeID.map { noteIDs.contains($0) ? neighborNoteIDAfterRemoving(noteIDs, activeID: $0) : nil } ?? nil
        do {
            for id in noteIDs {
                try await engine.writer.setArchived(id: id, archived: archived)
                notifyNoteSaved(id)
            }
            await refreshAll()
            if let cur = activeNote, noteIDs.contains(cur.id),
               !noteSummaries.contains(where: { $0.id == cur.id }) {
                requestDismissEditor()
                if let preferredNextID, noteSummaries.contains(where: { $0.id == preferredNextID }) {
                    await selectNote(id: preferredNextID, recordHistory: false)
                } else if let next = noteSummaries.first {
                    await selectNote(id: next.id, recordHistory: false)
                } else {
                    await primarySession.clear()
                }
            }
            showToast(
                archived ? "Archived \(noteIDs.count == 1 ? "note" : "\(noteIDs.count) notes")" : "Unarchived",
                undoLabel: "Undo"
            ) { [weak self] in
                Task { @MainActor in
                    await self?.setArchived(noteIDs: noteIDs, archived: !archived)
                }
            }
        } catch {
            errorMessage = "Couldn't update archive state."
        }
    }

    public func setTrashed(noteIDs: Set<String>, trashed: Bool) async {
        await flushPendingSave()
        let activeID = activeNote?.id
        let preferredNextID = activeID.map { noteIDs.contains($0) ? neighborNoteIDAfterRemoving(noteIDs, activeID: $0) : nil } ?? nil
        do {
            for id in noteIDs {
                try await engine.writer.setTrashed(id: id, trashed: trashed)
                if trashed { SpotlightIndexer.remove(noteID: id) }
                notifyNoteSaved(id)
            }
            await refreshAll()
            if let cur = activeNote, noteIDs.contains(cur.id),
               !noteSummaries.contains(where: { $0.id == cur.id }) {
                requestDismissEditor()
                if let preferredNextID, noteSummaries.contains(where: { $0.id == preferredNextID }) {
                    await selectNote(id: preferredNextID, recordHistory: false)
                } else if let next = noteSummaries.first {
                    await selectNote(id: next.id, recordHistory: false)
                } else {
                    await primarySession.clear()
                }
            }
            if trashed {
                showToast(
                    "Moved \(noteIDs.count == 1 ? "note" : "\(noteIDs.count) notes") to Trash",
                    undoLabel: "Undo"
                ) { [weak self] in
                    Task { @MainActor in
                        await self?.setTrashed(noteIDs: noteIDs, trashed: false)
                    }
                }
            }
        } catch {
            errorMessage = "Couldn't move note to Trash."
        }
    }

    public func permanentlyDelete(noteIDs: Set<String>) async {
        await flushPendingSave()
        let activeID = activeNote?.id
        let preferredNextID = activeID.map { noteIDs.contains($0) ? neighborNoteIDAfterRemoving(noteIDs, activeID: $0) : nil } ?? nil
        do {
            for id in noteIDs {
                try await engine.writer.permanentlyDeleteNote(id: id)
                SpotlightIndexer.remove(noteID: id)
                notifyNoteDeleted(id)
            }
            await refreshAll()
            if let cur = activeNote, noteIDs.contains(cur.id) {
                requestDismissEditor()
                await primarySession.clear()
                if let preferredNextID, noteSummaries.contains(where: { $0.id == preferredNextID }) {
                    await selectNote(id: preferredNextID, recordHistory: false)
                } else if let next = noteSummaries.first {
                    await selectNote(id: next.id, recordHistory: false)
                }
            }
            if let splitID = splitSession?.note?.id, noteIDs.contains(splitID) {
                await closeSplit()
            }
        } catch {
            errorMessage = "Couldn't delete note."
        }
    }

    public func emptyTrash() async {
        do {
            let deletedIDs = try await engine.writer.emptyTrash()
            for id in deletedIDs {
                SpotlightIndexer.remove(noteID: id)
                notifyNoteDeleted(id)
            }
            await refreshAll()
            if activeSection == .trash {
                await primarySession.clear()
            }
        } catch {
            errorMessage = "Couldn't empty Trash."
        }
    }

    public func toggleReadOnly(noteID: String) async {
        await setReadOnly(noteIDs: [noteID])
    }

    public func setReadOnly(noteIDs: Set<String>, readOnly explicitState: Bool? = nil) async {
        do {
            let targetState: Bool
            if let explicitState {
                targetState = explicitState
            } else if let firstID = noteIDs.first, let first = try await engine.reader.fetchNote(id: firstID) {
                targetState = !first.readOnly
            } else {
                return
            }
            for id in noteIDs {
                try await engine.writer.setReadOnly(id: id, readOnly: targetState)
                notifyNoteSaved(id)
                for session in allActiveSessions where session.note?.id == id {
                    session.note?.readOnly = targetState
                }
            }
            await refreshAll()
        } catch {
            errorMessage = "Couldn't update read-only state."
        }
    }

    public func duplicateNote(id: String) async {
        await duplicateNotes(ids: [id])
    }

    public func duplicateNotes(ids: Set<String>) async {
        await flushPendingSave()
        do {
            var lastCopy: Note?
            for id in ids {
                let copy = try await engine.writer.duplicateNote(id: id)
                notifyNoteSaved(copy.id)
                lastCopy = copy
            }
            await refreshAll()
            if ids.count == 1, let copy = lastCopy {
                await selectNote(id: copy.id)
            }
        } catch {
            errorMessage = "Couldn't duplicate note."
        }
    }

    public func mergeSelectedNotes() async {
        guard selectedNoteIDs.count >= 2 else { return }
        await flushPendingSave()
        let orderedIDs = noteSummaries.map(\.id).filter { selectedNoteIDs.contains($0) }
        do {
            let merged = try await engine.writer.mergeNotes(ids: orderedIDs)
            notifyNoteSaved(merged.id)
            await refreshAll()
            await selectNote(id: merged.id)
            showToast("Merged \(orderedIDs.count) notes", undoLabel: "Undo") { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    try? await self.engine.writer.permanentlyDeleteNote(id: merged.id)
                    self.notifyNoteDeleted(merged.id)
                    await self.refreshAll()
                    if let first = orderedIDs.first {
                        await self.selectNote(id: first, recordHistory: false)
                    }
                }
            }
        } catch {
            errorMessage = "Couldn't merge notes."
        }
    }

    // MARK: - Tag & Workspace Actions

    public func addTag(_ tag: String, toNoteIDs ids: Set<String>) async {
        await flushPendingSave()
        do {
            for id in ids {
                try await engine.writer.addTag(tag, toNote: id)
                notifyNoteSaved(id)
            }
            for session in allActiveSessions {
                if session.note?.locked == true { continue }
                if let cur = session.note, ids.contains(cur.id),
                   let reloaded = try await engine.reader.fetchNote(id: cur.id),
                   !reloaded.locked {
                    session.note = reloaded
                    session.parsedDoc = MarkdownParser().parse(reloaded.body)
                    session.editorController.textView?.loadDocument(text: reloaded.body, foldedKeys: session.foldKeys, resetUndo: false)
                }
            }
            await refreshAll()
        } catch {
            errorMessage = "Couldn't add tag."
        }
    }

    public func removeTag(_ tag: String, fromNoteID id: String) async {
        await flushPendingSave()
        do {
            try await engine.writer.removeTag(tag, fromNote: id)
            notifyNoteSaved(id)
            for session in allActiveSessions where session.note?.id == id {
                if session.note?.locked == true { continue }
                if let reloaded = try await engine.reader.fetchNote(id: id), !reloaded.locked {
                    session.note = reloaded
                    session.parsedDoc = MarkdownParser().parse(reloaded.body)
                    session.editorController.textView?.loadDocument(text: reloaded.body, foldedKeys: session.foldKeys, resetUndo: false)
                }
            }
            await refreshAll()
        } catch {
            errorMessage = "Couldn't remove tag."
        }
    }

    public func renameTag(from oldPath: String, to newPath: String) async {
        await flushPendingSave()
        do {
            let affectedIDs = try await engine.writer.renameTag(from: oldPath, to: newPath)
            for id in affectedIDs { notifyNoteSaved(id) }
            notifyTagChanged(newPath)
            if case let .tag(current) = activeSection, current.caseInsensitiveCompare(oldPath) == .orderedSame {
                activeSection = .tag(newPath)
            }
            for session in allActiveSessions {
                if session.note?.locked == true { continue }
                if let cur = session.note,
                   let reloaded = try await engine.reader.fetchNote(id: cur.id),
                   !reloaded.locked {
                    session.note = reloaded
                    session.parsedDoc = MarkdownParser().parse(reloaded.body)
                    session.editorController.textView?.loadDocument(text: reloaded.body, foldedKeys: session.foldKeys, resetUndo: false)
                }
            }
            await refreshAll()
        } catch {
            errorMessage = "Couldn't rename tag."
        }
    }

    public func deleteTag(_ path: String) async {
        await flushPendingSave()
        do {
            let taggedSummaries = (try? await engine.reader.listNotes(section: .tag(path))) ?? []
            var undoSnapshots: [(id: String, body: String)] = []
            for s in taggedSummaries where !s.locked {
                if let n = try? await engine.reader.fetchNote(id: s.id) {
                    undoSnapshots.append((n.id, n.body))
                }
            }

            let affectedIDs = try await engine.writer.deleteTag(path)
            for id in affectedIDs { notifyNoteSaved(id) }
            notifyTagChanged(path)
            if case let .tag(current) = activeSection, current.caseInsensitiveCompare(path) == .orderedSame {
                activeSection = .notes
            }
            for session in allActiveSessions {
                if session.note?.locked == true { continue }
                if let cur = session.note,
                   let reloaded = try await engine.reader.fetchNote(id: cur.id),
                   !reloaded.locked {
                    session.note = reloaded
                    session.parsedDoc = MarkdownParser().parse(reloaded.body)
                    session.editorController.textView?.loadDocument(text: reloaded.body, foldedKeys: session.foldKeys, resetUndo: false)
                }
            }
            await refreshAll()
            showToast("Deleted #\(path)", undoLabel: "Undo") { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for snap in undoSnapshots {
                        _ = try? await self.engine.updateNoteBody(id: snap.id, body: snap.body)
                        self.notifyNoteSaved(snap.id)
                    }
                    await self.refreshAll()
                    for session in self.allActiveSessions {
                        if session.note?.locked == true { continue }
                        if let cur = session.note,
                           let reloaded = try? await self.engine.reader.fetchNote(id: cur.id),
                           !reloaded.locked {
                            session.note = reloaded
                            session.parsedDoc = MarkdownParser().parse(reloaded.body)
                            session.externalRevision += 1
                        }
                    }
                }
            }
        } catch {
            errorMessage = "Couldn't delete tag."
        }
    }

    public func setTagIcon(path: String, symbol: String?) async {
        do {
            try await engine.writer.setTagIcon(path: path, icon: symbol)
            notifyTagChanged(path)
            await refreshAll()
        } catch {
            errorMessage = "Couldn't update tag icon."
        }
    }

    public func toggleTagPinned(path: String, currentlyPinned: Bool) async {
        do {
            try await engine.writer.setTagPinned(path: path, pinned: !currentlyPinned)
            notifyTagChanged(path)
            await refreshAll()
        } catch {
            errorMessage = "Couldn't update tag."
        }
    }

    public func enterWorkspace(_ tagPath: String) async {
        await flushPendingSave()
        activeWorkspace = tagPath
        preferences.recordRecentWorkspace(tagPath)
        activeSection = .notes
        await refreshAll()
        if let first = noteSummaries.first {
            await selectNote(id: first.id, recordHistory: false)
        }
    }

    public func exitWorkspace() async {
        guard activeWorkspace != nil else { return }
        await flushPendingSave()
        activeWorkspace = nil
        activeSection = .notes
        await refreshAll()
    }

    // MARK: - Navigation Events (Wiki Links, Split Links, Tags, URLs, Footnotes, Folds)

    public func handleEditorNavigation(_ event: EditorNavigationEvent) async {
        await handleEditorNavigation(event, in: primarySession)
    }

    public func handleEditorNavigation(_ event: EditorNavigationEvent, in session: EditorSession) async {
        switch event {
        case let .openURL(url):
            PlatformURLOpener.openExternalLink(url)

        case let .openTag(path):
            await selectSection(.tag(path))
            requestDismissEditor()

        case let .jumpToFootnote(id):
            if let fn = session.parsedDoc.footnotes.first(where: { $0.id == id }),
               let defRange = fn.definitionRange {
                session.editorController.scrollToRange(defRange)
            }

        case let .openWikiLink(noteTitle, heading):
            if let noteTitle, !noteTitle.isEmpty {
                do {
                    let targetID: String
                    if let existing = try await engine.reader.fetchNoteByTitleOrAlias(noteTitle) {
                        targetID = existing.id
                    } else {
                        let created = try await engine.createNote(body: "# \(noteTitle)\n\n")
                        notifyNoteSaved(created.id)
                        await refreshAll()
                        targetID = created.id
                    }
                    if session === primarySession {
                        await selectNote(id: targetID)
                    } else {
                        await session.loadNote(id: targetID)
                    }
                    if let heading, !heading.isEmpty {
                        session.jumpToHeading(named: heading)
                    }
                } catch {
                    errorMessage = "Couldn't open linked note."
                }
            } else if let heading, !heading.isEmpty {
                session.jumpToHeading(named: heading)
            }

        case let .openWikiLinkInSplit(noteTitle, heading):
            if let noteTitle, !noteTitle.isEmpty {
                await openInSplit(title: noteTitle, heading: heading)
            } else if let heading, !heading.isEmpty, let curID = session.note?.id, !session.isLazyDraft {
                await openInSplit(noteID: curID)
                let split = splitSession
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(30))
                    split?.jumpToHeading(named: heading)
                }
            }
        }
    }

    public func jumpToHeading(named headingText: String) {
        primarySession.jumpToHeading(named: headingText)
    }

    public func handleToggleFold(foldKey: String, folded: Bool) {
        primarySession.handleToggleFold(foldKey: foldKey, folded: folded)
    }

    public func convertUnlinkedMention(_ match: BacklinkMatch) async {
        guard let targetTitle = activeNote?.title, !targetTitle.isEmpty else { return }
        do {
            guard let sourceNote = try await engine.reader.fetchNote(id: match.noteID) else { return }
            if let range = sourceNote.body.range(of: targetTitle, options: .caseInsensitive) {
                var body = sourceNote.body
                body.replaceSubrange(range, with: "[[\(targetTitle)]]")
                _ = try await engine.updateNoteBody(id: sourceNote.id, body: body)
                notifyNoteSaved(sourceNote.id)
                if let cur = activeNote {
                    await refreshBacklinks(for: cur)
                }
            }
        } catch {
            errorMessage = "Couldn't link mention."
        }
    }

    // MARK: - Attachments & Encryption Session

    public func resolveInlineAttachment(_ filename: String) -> ResolvedInlineAttachment? {
        primarySession.resolveInlineAttachment(filename)
    }

    public func resolveEmbed(targetNote: String, targetHeading: String?) -> (title: String, previewMarkdown: String)? {
        primarySession.resolveEmbed(targetNote: targetNote, targetHeading: targetHeading)
    }

    public func attachFiles(_ urls: [URL]) async {
        await primarySession.attachFiles(urls)
    }

    public func attachImageData(_ data: Data, suggestedFilename: String) async {
        await primarySession.attachImageData(data, suggestedFilename: suggestedFilename)
    }

    public func attachAudioData(_ data: Data, transcript: String?) async {
        await primarySession.attachAudioData(data, transcript: transcript)
    }

    public func attachSketch(_ doc: SketchDocument) async {
        await primarySession.attachSketch(doc)
    }

    public func updateSketch(filename: String, document: SketchDocument) async {
        await primarySession.updateSketch(filename: filename, document: document)
    }

    public func applyPropertyMutation(_ transform: (String) -> String) {
        primarySession.applyPropertyMutation(transform)
    }

    public func lockNote(id: String) async {
        await flushPendingSave()
        do {
            let keys = try await engine.reader.listVaultKeys()
            guard let activeKeyRec = keys.first(where: \.isActive) ?? keys.first else {
                pendingLockNoteID = id
                showSetPasswordForLock = true
                return
            }
            let dataKey: SymmetricKey
            if let cached = unlockedKeyring[activeKeyRec.keyID] {
                dataKey = cached
            } else if preferences.touchIDEnabled, let cached = BiometricVaultCache.loadCachedKey(keyID: activeKeyRec.keyID) {
                dataKey = cached
            } else {
                pendingLockNoteID = id
                showUnlockForLock = true
                return
            }
            try await engine.writer.lockNote(id: id, keyID: activeKeyRec.keyID, dataKey: dataKey, blobStore: engine.blobStore)
            SpotlightIndexer.remove(noteID: id)
            if allActiveSessions.contains(where: { $0.note?.id == id }) {
                suppressAutoBiometricNoteID = id
            }
            unlockedNoteBodies.removeValue(forKey: id)
            notifyNoteSaved(id)
            await refreshAll()

            let lockedNote = try await engine.reader.fetchNote(id: id)
            for session in allActiveSessions where session.note?.id == id {
                session.note = lockedNote
                session.clearDecryptedStateOnLock()
            }
        } catch {
            errorMessage = "Couldn't lock note."
        }
    }

    public func unlockVault(password: String) async -> Bool {
        do {
            let keys = try await engine.reader.listVaultKeys()
            var unwrappedAny = false
            for rec in keys {
                if let k = try? VaultCrypto.unwrapDataKey(record: rec, password: password) {
                    unlockedKeyring[rec.keyID] = k
                    unwrappedAny = true
                }
            }
            guard unwrappedAny else { return false }
            suppressAutoBiometricNoteID = nil
            for session in allActiveSessions {
                await session.reloadAfterVaultUnlock()
            }
            return true
        } catch {
            return false
        }
    }

    public func unlockVaultWithTouchID() async -> VaultUnlockResult {
        guard preferences.touchIDEnabled, BiometricVaultCache.canUseTouchID() else { return .failed }
        let ctx = LAContext()
        do {
            let ok = try await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "unlock your notes")
            guard ok else { return .failed }
        } catch let err as LAError {
            switch err.code {
            case .userCancel, .systemCancel, .appCancel, .userFallback:
                return .cancelled
            default:
                return .failed
            }
        } catch {
            return .failed
        }
        let keys = (try? await engine.reader.listVaultKeys()) ?? []
        var loaded = false
        for rec in keys {
            if let k = BiometricVaultCache.loadCachedKey(keyID: rec.keyID, context: ctx) {
                unlockedKeyring[rec.keyID] = k
                loaded = true
            }
        }
        guard loaded else { return .failed }
        suppressAutoBiometricNoteID = nil
        for session in allActiveSessions {
            await session.reloadAfterVaultUnlock()
        }
        return .unlocked
    }

    public func lockSessionNow() async {
        await flushPendingSave()
        if let cur = activeNote, cur.locked {
            suppressAutoBiometricNoteID = cur.id
        } else if let otherLockedID = allActiveSessions.first(where: { $0.note?.locked == true })?.note?.id {
            suppressAutoBiometricNoteID = otherLockedID
        }
        unlockedKeyring.removeAll()
        unlockedNoteBodies.removeAll()
        for session in allActiveSessions {
            session.clearDecryptedStateOnLock()
        }
    }

    public func permanentlyRemoveLock(noteID: String) async {
        await flushPendingSave()
        do {
            let restored = try await engine.writer.removeLockFromNote(id: noteID, keyring: unlockedKeyring, blobStore: engine.blobStore)
            unlockedNoteBodies.removeValue(forKey: noteID)
            SpotlightIndexer.index(note: restored)
            notifyNoteSaved(noteID)
            await refreshAll()
            for session in allActiveSessions where session.note?.id == noteID {
                await session.loadNote(id: noteID)
            }
        } catch {
            errorMessage = "Couldn't remove lock."
        }
    }

    // MARK: - Toasts & Welcome Seed

    public func showToast(_ message: String, undoLabel: String? = nil, onUndo: (() -> Void)? = nil) {
        toastTask?.cancel()
        toast = ToastNotice(message: message, undoLabel: undoLabel, onUndo: onUndo)
        toastTask = Task {
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }

    private func seedWelcomeNotes() async throws {
        _ = try await engine.writer.createNote(
            id: "00000000-0000-4000-8000-000000000001",
            body: """
            # Welcome

            Notes are Markdown. The syntax hides until your cursor is on it: **bold**, *italic*, ==highlight==.

            - [ ] Type `#` to tag a note
            - [ ] Type `[[` to link to another note
            - [ ] Press `⌘O` to open any note

            #welcome
            """
        )
    }
}
