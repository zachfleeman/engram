import Foundation
import EngramCore

/// Summary of actions taken during a `VaultMirrorAdapter.sync(engine:)` pass.
public struct VaultMirrorReport: Sendable, Equatable {
    public var imported: Int
    public var exported: Int
    public var updatedFromDisk: Int
    public var updatedToDisk: Int
    public var deletedLocally: Int
    public var conflictsCreated: Int
    public var lockedMirrored: Int

    public init(
        imported: Int = 0,
        exported: Int = 0,
        updatedFromDisk: Int = 0,
        updatedToDisk: Int = 0,
        deletedLocally: Int = 0,
        conflictsCreated: Int = 0,
        lockedMirrored: Int = 0
    ) {
        self.imported = imported
        self.exported = exported
        self.updatedFromDisk = updatedFromDisk
        self.updatedToDisk = updatedToDisk
        self.deletedLocally = deletedLocally
        self.conflictsCreated = conflictsCreated
        self.lockedMirrored = lockedMirrored
    }

    internal mutating func merge(_ other: VaultMirrorReport) {
        imported += other.imported
        exported += other.exported
        updatedFromDisk += other.updatedFromDisk
        updatedToDisk += other.updatedToDisk
        deletedLocally += other.deletedLocally
        conflictsCreated += other.conflictsCreated
        lockedMirrored += other.lockedMirrored
    }
}

/// Encrypted sidecar metadata persisted under `<vaultRoot>/.engram/locked/<noteID>.json`
/// so locked notes NEVER emit plaintext `.md` files in a Linked Folder.
public struct MirroredLockedNote: Codable, Sendable, Equatable {
    public var version: Int
    public var id: String
    public var title: String
    public var createdAt: Int64
    public var modifiedAt: Int64
    public var pinned: Bool
    public var pinnedInTags: [String]
    public var archived: Bool
    public var trashed: Bool
    public var readOnly: Bool
    public var cipherBase64: String
    public var keyID: String?
    public var conflictOf: String?
    public var tags: [String]
    public var fieldVersions: [String: Int64]
    public var originalRelPath: String?

    public init(
        version: Int = 1,
        id: String,
        title: String,
        createdAt: Int64,
        modifiedAt: Int64,
        pinned: Bool = false,
        pinnedInTags: [String] = [],
        archived: Bool = false,
        trashed: Bool = false,
        readOnly: Bool = false,
        cipherBase64: String,
        keyID: String? = nil,
        conflictOf: String? = nil,
        tags: [String] = [],
        fieldVersions: [String: Int64] = [:],
        originalRelPath: String? = nil
    ) {
        self.version = version
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.pinned = pinned
        self.pinnedInTags = pinnedInTags
        self.archived = archived
        self.trashed = trashed
        self.readOnly = readOnly
        self.cipherBase64 = cipherBase64
        self.keyID = keyID
        self.conflictOf = conflictOf
        self.tags = tags
        self.fieldVersions = fieldVersions
        self.originalRelPath = originalRelPath
    }
}

/// Lossless two-way Obsidian Linked Folder mirror backed by SQLite's `vault_files` table.
///
/// Guarantees:
/// - **Byte-identical preservation**: linking an existing Obsidian vault and syncing without
///   local edits NEVER modifies any existing file by a single byte and NEVER injects Engram IDs
///   into YAML frontmatter.
/// - **Subfolder preservation**: nested relative paths are tracked in `vault_files.rel_path`
///   without flattening.
/// - **Dialect translation (only on writes edited in Engram)**: translates `[[Note/Heading]]`
///   -> `[[Note#Heading]]` and `~underline~` -> `<u>underline</u>` outside code blocks,
///   inline code, and YAML frontmatter.
/// - **Zero plaintext leakage for locked notes**: removes plaintext `.md` on lock and stores
///   only authenticated ciphertext under `<vaultRoot>/.engram/locked/<noteID>.json` and sealed
///   blobs under `<vaultRoot>/.engram/blobs/`.
public actor VaultMirrorAdapter {
    public let vaultURL: URL

    private let watcher: VaultDirectoryWatcher
    private var isSyncing = false
    private var needsResync = false
    private var pendingResyncEngine: EngramEngine?
    private var syncWaiters: [CheckedContinuation<VaultMirrorReport, Error>] = []
    private var lastRelPathByNoteID: [String: String] = [:]

    public init(vaultURL: URL) {
        self.vaultURL = vaultURL.standardizedFileURL
        self.watcher = VaultDirectoryWatcher(rootURL: vaultURL.standardizedFileURL)
    }

    // MARK: - Live File Watching

    /// Starts watching `vaultURL` (including nested subfolders) for external changes using
    /// `DispatchSource.makeFileSystemObjectSource` with a lightweight metadata polling fallback.
    public func startWatching(onExternalChange: @escaping @Sendable () -> Void) {
        watcher.start(onExternalChange: onExternalChange)
    }

    /// Stops all directory file-system sources and polling timers cleanly.
    public func stopWatching() {
        watcher.stop()
    }

    // MARK: - Bidirectional Sync

    public func sync(engine: EngramEngine) async throws -> VaultMirrorReport {
        if isSyncing {
            needsResync = true
            pendingResyncEngine = engine
            return try await withCheckedThrowingContinuation { continuation in
                syncWaiters.append(continuation)
            }
        }

        isSyncing = true
        watcher.setSuppressed(true)

        var combinedReport = VaultMirrorReport()
        do {
            repeat {
                needsResync = false
                let targetEngine = pendingResyncEngine ?? engine
                pendingResyncEngine = nil
                let passReport = try await performSyncPass(engine: targetEngine)
                combinedReport.merge(passReport)
            } while needsResync

            // Refresh watcher snapshot from disk AFTER all writes across all coalesced passes complete
            watcher.refreshSnapshot()
            watcher.setSuppressed(false)
            isSyncing = false

            let waiters = syncWaiters
            syncWaiters.removeAll()
            for waiter in waiters {
                waiter.resume(returning: combinedReport)
            }
            return combinedReport
        } catch {
            needsResync = false
            pendingResyncEngine = nil
            watcher.refreshSnapshot()
            watcher.setSuppressed(false)
            isSyncing = false

            let waiters = syncWaiters
            syncWaiters.removeAll()
            for waiter in waiters {
                waiter.resume(throwing: error)
            }
            throw error
        }
    }

    private func performSyncPass(engine: EngramEngine) async throws -> VaultMirrorReport {
        let fm = FileManager.default
        let existingVaultFiles = try await engine.reader.listVaultFiles()

        var isDir: ObjCBool = false
        let rootExists = fm.fileExists(atPath: vaultURL.path, isDirectory: &isDir)
        if !rootExists {
            if !existingVaultFiles.isEmpty {
                throw EngramError.syncError("Linked vault folder missing at \(vaultURL.path). Aborting sync to protect local notes.")
            }
            try fm.createDirectory(at: vaultURL, withIntermediateDirectories: true)
        } else if !isDir.boolValue {
            throw EngramError.syncError("Linked vault path is not a directory: \(vaultURL.path)")
        }

        let resolvedRoot = vaultURL.standardizedFileURL.resolvingSymlinksInPath()
        let trashMetaRemoteKey = "vault:\(resolvedRoot.path)"
        if let storedTrashedPaths = try? await engine.reader.fetchAllSyncBaseMetadata(
            remote: trashMetaRemoteKey,
            entityKind: "trashed_rel_path"
        ) {
            for (noteID, relPath) in storedTrashedPaths where !relPath.isEmpty {
                if lastRelPathByNoteID[noteID] == nil {
                    lastRelPathByNoteID[noteID] = relPath
                }
            }
        }

        var report = VaultMirrorReport()

        // 1. Scan non-hidden markdown files and non-markdown assets on disk (strictly read-only)
        let scan = try scanVaultDirectory(resolvedRoot: resolvedRoot)
        var diskFilesByLowerPath = scan.markdownByLowerPath
        var claimedLowerPaths = Set(diskFilesByLowerPath.keys).union(scan.unreadablePaths)
        var assetIndex = scan.assetIndex

        // 2. Load active notes & locked notes from Engram
        let activeSummaries = try await engine.reader.listNotes(section: .notes)
        let archivedSummaries = try await engine.reader.listNotes(section: .archive)
        let trashedSummaries = try await engine.reader.listNotes(section: .trash)

        var activeNotesByID: [String: Note] = [:]
        for summary in activeSummaries {
            if let note = try await engine.reader.fetchNote(id: summary.id) {
                activeNotesByID[note.id] = note
            }
        }
        var allKnownNotesByID = activeNotesByID
        for summary in archivedSummaries + trashedSummaries {
            if allKnownNotesByID[summary.id] == nil,
               let note = try await engine.reader.fetchNote(id: summary.id) {
                allKnownNotesByID[note.id] = note
            }
        }

        // 3. Reconcile locked notes first (guarantees plaintext .md is removed on lock before any plaintext pass)
        let vaultFilesByNoteID = Dictionary(uniqueKeysWithValues: existingVaultFiles.map { ($0.noteID, $0) })
        var unlockedOriginalPaths: [String: String] = [:]
        try await syncLockedNotes(
            engine: engine,
            resolvedRoot: resolvedRoot,
            allKnownNotesByID: &allKnownNotesByID,
            activeNotesByID: &activeNotesByID,
            vaultFilesByNoteID: vaultFilesByNoteID,
            diskFilesByLowerPath: &diskFilesByLowerPath,
            claimedLowerPaths: &claimedLowerPaths,
            unlockedOriginalPaths: &unlockedOriginalPaths,
            report: &report
        )

        // Reload vault_files after locked-note cleanup so we have an exact view of remaining tracked files
        let trackedFiles = try await engine.reader.listVaultFiles()
        var handledDiskLowerPaths = Set<String>()
        var handledNoteIDs = Set<String>()

        // Build known note titles & known vault paths for safe Obsidian dialect translation (Bug #5)
        var knownNoteTitles = Set<String>()
        if let titlesAndAliases = try? await engine.reader.listAllNoteTitlesAndAliases() {
            for item in titlesAndAliases {
                if !item.title.isEmpty { knownNoteTitles.insert(item.title) }
                for alias in item.aliases where !alias.isEmpty {
                    knownNoteTitles.insert(alias)
                }
            }
        }
        for note in allKnownNotesByID.values where !note.deleted && !note.trashed {
            if !note.title.isEmpty { knownNoteTitles.insert(note.title) }
        }
        for diskFile in diskFilesByLowerPath.values {
            let stem = ((diskFile.relPath as NSString).lastPathComponent as NSString).deletingPathExtension
            if !stem.isEmpty { knownNoteTitles.insert(stem) }
            let effTitle = Self.effectiveTitle(forBody: diskFile.utf8Body, fallbackFilenameStem: stem)
            if !effTitle.isEmpty { knownNoteTitles.insert(effTitle) }
        }
        var knownVaultPaths = Set<String>(diskFilesByLowerPath.values.map(\.relPath))
        knownVaultPaths.formUnion(assetIndex.byLowerRelPath.keys)
        knownVaultPaths.formUnion(trackedFiles.map(\.relPath))
        knownVaultPaths.formUnion(scan.unreadablePaths)

        // Pre-detect external renames/moves on disk: a missing tracked relPath whose SHA-256 matches
        // an untracked new disk file gets re-bound in place rather than deleted + re-imported.
        let trackedLowerPaths = Set(trackedFiles.map { $0.relPath.lowercased() })
        var untrackedDiskBySHA: [String: [DiskMarkdownFile]] = [:]
        for (lowerPath, diskFile) in diskFilesByLowerPath where !trackedLowerPaths.contains(lowerPath) {
            untrackedDiskBySHA[diskFile.sha256, default: []].append(diskFile)
        }
        var externalRenameMap: [String: DiskMarkdownFile] = [:] // noteID -> new DiskMarkdownFile
        for vf in trackedFiles {
            let lowerRel = vf.relPath.lowercased()
            guard diskFilesByLowerPath[lowerRel] == nil else { continue }
            if Self.isPathUnreadable(vf.relPath, unreadablePaths: scan.unreadablePaths) { continue }
            if var candidates = untrackedDiskBySHA[vf.contentSHA256], !candidates.isEmpty {
                let matched = candidates.removeFirst()
                untrackedDiskBySHA[vf.contentSHA256] = candidates
                externalRenameMap[vf.noteID] = matched
            }
        }

        // 4. Process every tracked vault_files record
        for vf in trackedFiles {
            handledNoteIDs.insert(vf.noteID)
            let lowerRel = vf.relPath.lowercased()
            let note = try await engine.reader.fetchNote(id: vf.noteID)

            // Handle external disk rename detected above
            if let movedDisk = externalRenameMap[vf.noteID], let note, !note.deleted, !note.trashed, !note.locked {
                handledDiskLowerPaths.insert(movedDisk.relPath.lowercased())
                let updatedVF = VaultFileRecord(
                    noteID: vf.noteID,
                    relPath: movedDisk.relPath,
                    mtimeNs: movedDisk.mtimeNs,
                    size: movedDisk.size,
                    contentSHA256: movedDisk.sha256,
                    baseBody: vf.baseBody,
                    baseHash: vf.baseHash
                )
                try await engine.writer.upsertVaultFile(updatedVF)
                // If local body also changed while moved on disk, push local edits to the new path
                let localHash = BlobStore.sha256Hex(Data(note.body.utf8))
                if localHash != vf.baseHash {
                    if try await writeEditedNoteToDisk(
                        note: note,
                        existingVF: updatedVF,
                        resolvedRoot: resolvedRoot,
                        claimedLowerPaths: &claimedLowerPaths,
                        assetIndex: &assetIndex,
                        knownNoteTitles: knownNoteTitles,
                        knownVaultPaths: knownVaultPaths,
                        engine: engine
                    ) {
                        report.updatedToDisk += 1
                    }
                }
                continue
            }

            // Locked notes were already handled in Step 3
            if let note, note.locked {
                continue
            }

            // Case: Note deleted or trashed in Engram
            if note == nil || note?.deleted == true || note?.trashed == true {
                let isSoftTrashed = (note?.trashed == true && note?.deleted != true)
                if let diskFile = diskFilesByLowerPath[lowerRel] {
                    handledDiskLowerPaths.insert(lowerRel)
                    // Bug #9: Re-read & SHA-256 hash file right before deleting to detect mid-sync external edits
                    guard let liveData = try? Data(contentsOf: diskFile.url) else {
                        if !fm.fileExists(atPath: diskFile.url.path) {
                            claimedLowerPaths.remove(lowerRel)
                            if isSoftTrashed {
                                try await rememberTrashedRelPath(vf.relPath, forNoteID: vf.noteID, remoteKey: trashMetaRemoteKey, engine: engine)
                            } else {
                                try await clearRememberedRelPath(forNoteID: vf.noteID, remoteKey: trashMetaRemoteKey, engine: engine)
                            }
                            try await engine.writer.deleteVaultFile(noteID: vf.noteID)
                        }
                        continue
                    }

                    let liveSHA = BlobStore.sha256Hex(liveData)
                    let diskChanged = (liveSHA != vf.contentSHA256)
                    if diskChanged {
                        // Edit beats delete: validate strict UTF-8 and resurrect the externally edited file into Engram
                        guard let liveBody = String(validating: liveData, as: UTF8.self) else {
                            continue
                        }
                        let liveMtime = (try? diskFile.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                        let liveDiskFile = DiskMarkdownFile(
                            url: diskFile.url,
                            relPath: diskFile.relPath,
                            rawData: liveData,
                            utf8Body: liveBody,
                            sha256: liveSHA,
                            size: Int64(liveData.count),
                            mtimeNs: Int64((liveMtime.timeIntervalSince1970 * 1_000_000_000.0).rounded()),
                            mtimeMs: Int64((liveMtime.timeIntervalSince1970 * 1000.0).rounded())
                        )

                        let existingID: String? = isSoftTrashed ? note?.id : nil
                        if existingID == nil {
                            // Depends #1: Explicitly clear the old deleted note's vault_files row BEFORE creating/upserting the resurrected note
                            try await engine.writer.deleteVaultFile(noteID: vf.noteID)
                        }
                        try await clearRememberedRelPath(forNoteID: vf.noteID, remoteKey: trashMetaRemoteKey, engine: engine)

                        let resurrected = try await importDiskFile(
                            liveDiskFile,
                            resolvedRoot: resolvedRoot,
                            assetIndex: assetIndex,
                            engine: engine,
                            existingNoteID: existingID
                        )
                        try await engine.writer.upsertVaultFile(resurrected.vaultFile)
                        handledNoteIDs.insert(resurrected.note.id)
                        if !resurrected.note.title.isEmpty {
                            knownNoteTitles.insert(resurrected.note.title)
                        }
                        report.updatedFromDisk += 1
                    } else {
                        // Unmodified on disk -> move to Trash safely; drop/update mapping ONLY if trashing succeeded
                        if safeTrashOrRemoveItem(at: diskFile.url) {
                            claimedLowerPaths.remove(lowerRel)
                            if isSoftTrashed {
                                try await rememberTrashedRelPath(vf.relPath, forNoteID: vf.noteID, remoteKey: trashMetaRemoteKey, engine: engine)
                            } else {
                                try await clearRememberedRelPath(forNoteID: vf.noteID, remoteKey: trashMetaRemoteKey, engine: engine)
                            }
                            try await engine.writer.deleteVaultFile(noteID: vf.noteID)
                        }
                    }
                } else {
                    if Self.isPathUnreadable(vf.relPath, unreadablePaths: scan.unreadablePaths) {
                        continue
                    }
                    if isSoftTrashed {
                        try await rememberTrashedRelPath(vf.relPath, forNoteID: vf.noteID, remoteKey: trashMetaRemoteKey, engine: engine)
                    } else {
                        try await clearRememberedRelPath(forNoteID: vf.noteID, remoteKey: trashMetaRemoteKey, engine: engine)
                    }
                    try await engine.writer.deleteVaultFile(noteID: vf.noteID)
                }
                continue
            }

            guard let activeNote = note else { continue }

            // Case: File removed from disk externally
            guard let diskFile = diskFilesByLowerPath[lowerRel] else {
                // Bug #1 & #6: NEVER trash/delete a note if its file or parent directory was unreadable or invalid UTF-8
                if Self.isPathUnreadable(vf.relPath, unreadablePaths: scan.unreadablePaths) {
                    continue
                }
                let localBodyHash = BlobStore.sha256Hex(Data(activeNote.body.utf8))
                let localChanged = (localBodyHash != vf.baseHash)
                if localChanged {
                    // Edit beats delete: re-write edited note back to disk
                    if try await writeEditedNoteToDisk(
                        note: activeNote,
                        existingVF: vf,
                        resolvedRoot: resolvedRoot,
                        claimedLowerPaths: &claimedLowerPaths,
                        assetIndex: &assetIndex,
                        knownNoteTitles: knownNoteTitles,
                        knownVaultPaths: knownVaultPaths,
                        engine: engine
                    ) {
                        report.updatedToDisk += 1
                    }
                } else {
                    // External deletion -> move note to Engram Trash (recoverable), remember subfolder, & drop mapping
                    try await engine.writer.setTrashed(id: activeNote.id, trashed: true)
                    try await rememberTrashedRelPath(vf.relPath, forNoteID: activeNote.id, remoteKey: trashMetaRemoteKey, engine: engine)
                    try await engine.writer.deleteVaultFile(noteID: vf.noteID)
                    engine.emit(.notesChanged([activeNote.id]))
                    report.deletedLocally += 1
                }
                continue
            }

            handledDiskLowerPaths.insert(lowerRel)

            // Both disk file and active Engram note exist -> 3-way check
            let diskChanged = (diskFile.sha256 != vf.contentSHA256)
            let localBodyHash = BlobStore.sha256Hex(Data(activeNote.body.utf8))
            let localChanged = (localBodyHash != vf.baseHash)

            if !diskChanged && !localChanged {
                // ZERO-BYTE SHIP GATE: completely untouched -> do NOTHING!
                continue
            }

            if diskChanged && !localChanged {
                // External edit on disk -> pull verbatim into Engram (no disk writes!)
                let rawBody = diskFile.utf8Body
                try await applyDiskBodyToLocalNote(note: activeNote, rawBody: rawBody, mtimeMs: diskFile.mtimeMs, engine: engine)
                try await importReferencedAttachments(
                    body: rawBody,
                    noteID: activeNote.id,
                    markdownURL: diskFile.url,
                    resolvedRoot: resolvedRoot,
                    assetIndex: assetIndex,
                    engine: engine
                )
                let newVF = VaultFileRecord(
                    noteID: activeNote.id,
                    relPath: diskFile.relPath,
                    mtimeNs: diskFile.mtimeNs,
                    size: diskFile.size,
                    contentSHA256: diskFile.sha256,
                    baseBody: rawBody,
                    baseHash: BlobStore.sha256Hex(Data(rawBody.utf8))
                )
                try await engine.writer.upsertVaultFile(newVF)
                engine.emit(.notesChanged([activeNote.id]))
                engine.emit(.tagsChanged)
                report.updatedFromDisk += 1
                continue
            }

            if !diskChanged && localChanged {
                // Edited in Engram -> translate dialect, preserve YAML/subfolder, rename only if title changed
                if try await writeEditedNoteToDisk(
                    note: activeNote,
                    existingVF: vf,
                    resolvedRoot: resolvedRoot,
                    claimedLowerPaths: &claimedLowerPaths,
                    assetIndex: &assetIndex,
                    knownNoteTitles: knownNoteTitles,
                    knownVaultPaths: knownVaultPaths,
                    engine: engine
                ) {
                    report.updatedToDisk += 1
                }
                continue
            }

            // Both disk and Engram edited simultaneously -> resolve without losing any edits
            let diskRawBody = diskFile.utf8Body
            let localTranslated = Self.prepareBodyForObsidianDisk(
                activeNote.body,
                noteTags: activeNote.tags,
                knownNoteTitles: knownNoteTitles,
                knownVaultPaths: knownVaultPaths
            )
            if diskRawBody == activeNote.body || diskRawBody == localTranslated {
                // Converged to identical content -> update tracking record without creating conflict
                let syncedVF = VaultFileRecord(
                    noteID: activeNote.id,
                    relPath: diskFile.relPath,
                    mtimeNs: diskFile.mtimeNs,
                    size: diskFile.size,
                    contentSHA256: diskFile.sha256,
                    baseBody: activeNote.body,
                    baseHash: localBodyHash
                )
                try await engine.writer.upsertVaultFile(syncedVF)
                continue
            }

            if try await resolveSimultaneousConflict(
                activeNote: activeNote,
                diskFile: diskFile,
                existingVF: vf,
                resolvedRoot: resolvedRoot,
                claimedLowerPaths: &claimedLowerPaths,
                assetIndex: &assetIndex,
                knownNoteTitles: knownNoteTitles,
                knownVaultPaths: knownVaultPaths,
                engine: engine
            ) {
                report.conflictsCreated += 1
            }
        }

        // 5. Import brand-new untracked `.md` files from disk (ZERO disk mutations!)
        let sortedNewDiskFiles = diskFilesByLowerPath
            .filter { !handledDiskLowerPaths.contains($0.key) }
            .values
            .sorted { $0.relPath.localizedCaseInsensitiveCompare($1.relPath) == .orderedAscending }

        for diskFile in sortedNewDiskFiles {
            let imported = try await importDiskFile(
                diskFile,
                resolvedRoot: resolvedRoot,
                assetIndex: assetIndex,
                engine: engine,
                existingNoteID: nil
            )
            try await engine.writer.upsertVaultFile(imported.vaultFile)
            handledNoteIDs.insert(imported.note.id)
            if !imported.note.title.isEmpty {
                knownNoteTitles.insert(imported.note.title)
            }
            knownVaultPaths.insert(diskFile.relPath)
            report.imported += 1
        }

        // 6. Export brand-new untracked active unlocked notes from Engram to the vault
        let sortedNewNotes = activeNotesByID.values
            .filter { !$0.locked && !$0.deleted && !$0.trashed && !$0.archived && !handledNoteIDs.contains($0.id) }
            .sorted { $0.createdAt < $1.createdAt }

        for note in sortedNewNotes {
            let preferredRelPath = unlockedOriginalPaths[note.id] ?? lastRelPathByNoteID[note.id]
            if let exportedRelPath = try await exportNewNoteToDisk(
                note: note,
                preferredRelPath: preferredRelPath,
                resolvedRoot: resolvedRoot,
                claimedLowerPaths: &claimedLowerPaths,
                assetIndex: &assetIndex,
                knownNoteTitles: knownNoteTitles,
                knownVaultPaths: knownVaultPaths,
                engine: engine
            ) {
                knownVaultPaths.insert(exportedRelPath)
                if lastRelPathByNoteID[note.id] != nil {
                    try await clearRememberedRelPath(forNoteID: note.id, remoteKey: trashMetaRemoteKey, engine: engine)
                }
                report.exported += 1
            }
        }

        return report
    }

    // MARK: - Obsidian Dialect Translation (Pure, Only Used on Engram -> Disk Writes)

    private static let nonHeadingFileExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "svg", "bmp", "tif", "tiff", "ico", "avif",
        "pdf", "mp3", "m4a", "wav", "aac", "ogg", "flac", "caf",
        "mp4", "mov", "webm", "mkv", "avi",
        "md", "markdown", "txt", "csv", "json", "xml", "yaml", "yml", "html", "htm",
        "zip", "tar", "gz", "doc", "docx", "xls", "xlsx", "ppt", "pptx",
        "canvas", "excalidraw", "engramsketch"
    ]

    /// Translates Engram Markdown conventions to Obsidian-compatible Markdown strictly outside
    /// YAML frontmatter, fenced code blocks, inline code spans, and backslash escapes:
    /// - `[[Note/Heading]]` -> `[[Note#Heading]]` (including aliases & `![[Note/Heading]]` embeds)
    ///   ONLY when `knownNoteTitles` contains `Note` (case-insensitively) AND the full `Note/Heading`
    ///   does NOT match a known vault path or media/file filename.
    /// - `~underline~` -> `<u>underline</u>` (preserving `~~strikethrough~~`)
    public static func translateToObsidianDialect(
        _ text: String,
        knownNoteTitles: Set<String> = [],
        knownVaultPaths: Set<String> = []
    ) -> String {
        guard !text.isEmpty else { return text }

        let parsed = MarkdownParser().parse(text)
        let ns = text as NSString
        let length = ns.length

        let knownTitlesLower = Set(
            knownNoteTitles
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        var normalizedVaultPaths = Set<String>()
        for rawPath in knownVaultPaths {
            var p = rawPath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while p.hasPrefix("./") { p.removeFirst(2) }
            while p.hasPrefix("/") { p.removeFirst() }
            while p.hasSuffix("/") { p.removeLast() }
            guard !p.isEmpty else { continue }
            normalizedVaultPaths.insert(p)
            if p.hasSuffix(".md") {
                normalizedVaultPaths.insert(String(p.dropLast(3)))
            }
        }

        func matchesKnownVaultPath(_ candidate: String) -> Bool {
            guard !normalizedVaultPaths.isEmpty else { return false }
            if normalizedVaultPaths.contains(candidate) || normalizedVaultPaths.contains("\(candidate).md") {
                return true
            }
            let suffix = "/\(candidate)"
            let suffixMD = "/\(candidate).md"
            return normalizedVaultPaths.contains { $0.hasSuffix(suffix) || $0.hasSuffix(suffixMD) }
        }

        // Collect strictly disjoint UTF-16 edits
        struct CharEdit {
            let range: NSRange
            let replacement: String
        }
        var edits: [CharEdit] = []
        var usedLocations = Set<Int>()

        for span in parsed.spans {
            switch span.kind {
            case .underline:
                // Single-tilde underline `~...~` always has exactly 2 single-character syntax ranges
                guard span.syntaxRanges.count == 2 else { continue }
                let openRange = span.syntaxRanges[0]
                let closeRange = span.syntaxRanges[1]
                guard openRange.length == 1,
                      closeRange.length == 1,
                      NSMaxRange(openRange) <= length,
                      NSMaxRange(closeRange) <= length,
                      ns.character(at: openRange.location) == 0x7E, // '~'
                      ns.character(at: closeRange.location) == 0x7E else {
                    continue
                }
                // Extra guard: never touch double-tilde `~~`
                if openRange.location + 1 < length && ns.character(at: openRange.location + 1) == 0x7E { continue }
                if openRange.location > 0 && ns.character(at: openRange.location - 1) == 0x7E { continue }
                if closeRange.location + 1 < length && ns.character(at: closeRange.location + 1) == 0x7E { continue }
                if closeRange.location > 0 && ns.character(at: closeRange.location - 1) == 0x7E { continue }

                if usedLocations.insert(openRange.location).inserted && usedLocations.insert(closeRange.location).inserted {
                    edits.append(CharEdit(range: openRange, replacement: "<u>"))
                    edits.append(CharEdit(range: closeRange, replacement: "</u>"))
                }

            case .wikiLink, .embed:
                // Inspect target portion between `[[` (or `![[`) and `|` (or `]]`)
                let prefixLen = (span.range.location < length && ns.character(at: span.range.location) == 0x21) ? 3 : 2 // '!'
                let innerStart = span.range.location + prefixLen
                let innerEnd = NSMaxRange(span.range) - 2
                guard innerStart < innerEnd, innerEnd <= length else { continue }

                var targetEnd = innerEnd
                for idx in innerStart..<innerEnd {
                    if ns.character(at: idx) == 0x7C { // '|'
                        targetEnd = idx
                        break
                    }
                }
                // Only translate `/` -> `#` when no `#` heading separator is already present
                var hasHash = false
                var slashLocation: Int? = nil
                for idx in innerStart..<targetEnd {
                    let ch = ns.character(at: idx)
                    if ch == 0x23 { // '#'
                        hasHash = true
                        break
                    }
                    if ch == 0x2F && slashLocation == nil { // '/'
                        slashLocation = idx
                    }
                }
                guard !hasHash, let slashLoc = slashLocation else { continue }

                let rawTarget = ns.substring(with: NSRange(location: innerStart, length: targetEnd - innerStart))
                var normalizedTarget = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                while normalizedTarget.hasPrefix("./") { normalizedTarget.removeFirst(2) }
                while normalizedTarget.hasPrefix("/") { normalizedTarget.removeFirst() }
                guard !normalizedTarget.isEmpty else { continue }

                // Never touch media/document filenames (e.g. `![[assets/img.png]]`, `[[docs/spec.pdf]]`)
                let ext = (normalizedTarget as NSString).pathExtension.lowercased()
                if !ext.isEmpty && nonHeadingFileExtensions.contains(ext) {
                    continue
                }

                // Never touch known vault folder/file paths (e.g. `[[Projects/Alpha]]`)
                if matchesKnownVaultPath(normalizedTarget) {
                    continue
                }

                // Only translate when Prefix is a known note title (case-insensitively)
                let rawPrefix = ns.substring(with: NSRange(location: innerStart, length: slashLoc - innerStart))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let rawSuffix = ns.substring(with: NSRange(location: slashLoc + 1, length: targetEnd - (slashLoc + 1)))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawPrefix.isEmpty,
                      !rawSuffix.isEmpty,
                      rawPrefix != ".",
                      rawPrefix != "..",
                      knownTitlesLower.contains(rawPrefix.lowercased()) else {
                    continue
                }

                if usedLocations.insert(slashLoc).inserted {
                    edits.append(CharEdit(range: NSRange(location: slashLoc, length: 1), replacement: "#"))
                }

            default:
                break
            }
        }

        guard !edits.isEmpty else { return text }

        edits.sort { $0.range.location > $1.range.location }
        let mutable = NSMutableString(string: text)
        for edit in edits {
            mutable.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        return mutable as String
    }

    /// Prepares an edited Engram note body for writing to an Obsidian Linked Folder:
    /// 1. Translates Engram dialect constructs to Obsidian syntax outside code/YAML.
    /// 2. Updates frontmatter `tags` ONLY when a non-`.raw` `tags` key already exists
    ///    and new tags exist that are not yet in the frontmatter tags list (leaving all other YAML
    ///    lines, comments, ordering, and quoting byte-identical).
    public static func prepareBodyForObsidianDisk(
        _ body: String,
        noteTags: [String] = [],
        knownNoteTitles: Set<String> = [],
        knownVaultPaths: Set<String> = []
    ) -> String {
        var output = translateToObsidianDialect(
            body,
            knownNoteTitles: knownNoteTitles,
            knownVaultPaths: knownVaultPaths
        )

        if let fm = FrontMatterParser.parse(output),
           let tagsProp = fm.properties.first(where: {
               let k = $0.key.lowercased()
               return k == "tags" || k == "tag"
           }),
           tagsProp.valueType != .raw {
            let parsed = MarkdownParser().parse(output)
            var mergedTags: [String] = []
            var seenLower = Set<String>()
            for tag in fm.tags + parsed.tags + noteTags {
                let clean = tag.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
                guard !clean.isEmpty else { continue }
                if seenLower.insert(clean.lowercased()).inserted {
                    mergedTags.append(clean)
                }
            }
            let existingLower = Set(fm.tags.map { $0.lowercased() })
            if seenLower != existingLower {
                let formattedList = "[" + mergedTags.map(formatYAMLTagScalar).joined(separator: ", ") + "]"
                output = FrontMatterParser.setProperty(key: tagsProp.key, value: formattedList, in: output)
            }
        }

        return output
    }

    /// Derives the Obsidian title for a note: first H1 heading if present, else the filename stem.
    public static func effectiveTitle(forBody body: String, fallbackFilenameStem: String) -> String {
        let parsed = MarkdownParser().parse(body)
        if let h1 = parsed.headings.first(where: { $0.level == 1 }) {
            let trimmed = h1.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return fallbackFilenameStem
    }

    /// Sanitizes a note title into a safe single filename stem (no slashes, colons, or control chars).
    public static func sanitizeFilenameStem(_ raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        while s.contains("  ") {
            s = s.replacingOccurrences(of: "  ", with: " ")
        }
        return s.isEmpty ? "Untitled" : s
    }

    private static func formatYAMLTagScalar(_ tag: String) -> String {
        if tag.contains(" ") || tag.contains(":") || tag.contains(",") || tag.contains("[") || tag.contains("]") || tag.contains("#") {
            let escaped = tag.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        return tag
    }

    // MARK: - Disk Scanning

    private struct DiskMarkdownFile {
        let url: URL
        let relPath: String
        let rawData: Data
        let utf8Body: String
        let sha256: String
        let size: Int64
        let mtimeNs: Int64
        let mtimeMs: Int64
    }

    private struct VaultAssetIndex {
        var byLowerRelPath: [String: URL] = [:]
        var byLowerFilename: [String: [URL]] = [:]
    }

    private struct VaultScanResult {
        var markdownByLowerPath: [String: DiskMarkdownFile] = [:]
        var assetIndex = VaultAssetIndex()
        var unreadablePaths: Set<String> = []
    }

    private func scanVaultDirectory(resolvedRoot: URL) throws -> VaultScanResult {
        var result = VaultScanResult()
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .contentModificationDateKey]
        var unreadableFromEnumerator = Set<String>()
        var rootUnreadable = false

        guard let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles],
            errorHandler: { url, _ in
                let resolvedURL = url.standardizedFileURL.resolvingSymlinksInPath()
                if resolvedURL.path == resolvedRoot.path {
                    rootUnreadable = true
                    unreadableFromEnumerator.insert("")
                } else if let rel = Self.relativePath(of: url, under: resolvedRoot) {
                    unreadableFromEnumerator.insert(rel.lowercased())
                }
                return true
            }
        ) else {
            throw EngramError.syncError("Unable to enumerate linked vault folder at \(resolvedRoot.path). Aborting sync to protect local notes.")
        }

        while let obj = enumerator.nextObject() {
            guard let rawURL = obj as? URL else { continue }
            guard let relPath = Self.relativePath(of: rawURL, under: resolvedRoot) else { continue }
            // Skip any file nested inside a hidden directory just in case
            if relPath.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }

            guard let values = try? rawURL.resourceValues(forKeys: Set(keys)) else {
                result.unreadablePaths.insert(relPath.lowercased())
                continue
            }
            if values.isSymbolicLink == true { continue }
            guard values.isRegularFile == true else { continue }

            let ext = rawURL.pathExtension.lowercased()
            if ext == "md" {
                guard let data = try? Data(contentsOf: rawURL),
                      let utf8Body = String(validating: data, as: UTF8.self) else {
                    // Bug #1 & #6: Record unreadable or invalid-UTF-8 `.md` files so they never trash notes or corrupt with U+FFFD
                    result.unreadablePaths.insert(relPath.lowercased())
                    continue
                }
                let mtime = values.contentModificationDate ?? Date()
                let mtimeNs = Int64((mtime.timeIntervalSince1970 * 1_000_000_000.0).rounded())
                let mtimeMs = Int64((mtime.timeIntervalSince1970 * 1000.0).rounded())
                let entry = DiskMarkdownFile(
                    url: rawURL,
                    relPath: relPath,
                    rawData: data,
                    utf8Body: utf8Body,
                    sha256: BlobStore.sha256Hex(data),
                    size: Int64(data.count),
                    mtimeNs: mtimeNs,
                    mtimeMs: mtimeMs
                )
                result.markdownByLowerPath[relPath.lowercased()] = entry
            } else {
                result.assetIndex.byLowerRelPath[relPath.lowercased()] = rawURL
                let nameLower = rawURL.lastPathComponent.lowercased()
                result.assetIndex.byLowerFilename[nameLower, default: []].append(rawURL)
            }
        }

        result.unreadablePaths.formUnion(unreadableFromEnumerator)
        if rootUnreadable {
            throw EngramError.syncError("Linked vault folder at \(resolvedRoot.path) is unreadable. Aborting sync to protect local notes.")
        }
        return result
    }

    private static func isPathUnreadable(_ relPath: String, unreadablePaths: Set<String>) -> Bool {
        guard !unreadablePaths.isEmpty else { return false }
        let lower = relPath.lowercased()
        if unreadablePaths.contains("") || unreadablePaths.contains(lower) {
            return true
        }
        var current = (lower as NSString).deletingLastPathComponent
        while !current.isEmpty && current != "." && current != "/" {
            if unreadablePaths.contains(current) {
                return true
            }
            let next = (current as NSString).deletingLastPathComponent
            if next == current { break }
            current = next
        }
        return false
    }

    private static func relativePath(of url: URL, under resolvedRoot: URL) -> String? {
        let resolvedFile = url.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
        guard resolvedFile.path.hasPrefix(rootPath) else { return nil }
        var rel = String(resolvedFile.path.dropFirst(rootPath.count))
        while rel.hasSuffix("/") {
            rel.removeLast()
        }
        return rel.isEmpty ? nil : rel
    }

    private func rememberTrashedRelPath(
        _ relPath: String,
        forNoteID noteID: String,
        remoteKey: String,
        engine: EngramEngine
    ) async throws {
        lastRelPathByNoteID[noteID] = relPath
        try? await engine.writer.saveSyncBaseMetadata(
            remote: remoteKey,
            entityKind: "trashed_rel_path",
            entityID: noteID,
            baseMeta: relPath
        )
    }

    private func clearRememberedRelPath(
        forNoteID noteID: String,
        remoteKey: String,
        engine: EngramEngine
    ) async throws {
        lastRelPathByNoteID.removeValue(forKey: noteID)
        try? await engine.writer.saveSyncBaseMetadata(
            remote: remoteKey,
            entityKind: "trashed_rel_path",
            entityID: noteID,
            baseMeta: ""
        )
    }

    private func safeTrashOrRemoveItem(at url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return true }
        #if os(macOS) || os(iOS)
        do {
            try fm.trashItem(at: url, resultingItemURL: nil)
            return true
        } catch {
            if !fm.fileExists(atPath: url.path) {
                return true
            }
            guard Self.shouldFallbackFromTrashError(error, for: url) else {
                return false
            }
            do {
                try fm.removeItem(at: url)
                return true
            } catch {
                return !fm.fileExists(atPath: url.path)
            }
        }
        #else
        do {
            try fm.removeItem(at: url)
            return true
        } catch {
            return !fm.fileExists(atPath: url.path)
        }
        #endif
    }

    private static func shouldFallbackFromTrashError(_ error: Error, for url: URL) -> Bool {
        let nsErr = error as NSError
        if isTrashUnsupportedError(nsErr) {
            return true
        }
        if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? NSError,
           isTrashUnsupportedError(underlying) {
            return true
        }
        // In unit tests / sandboxes under /tmp or temporaryDirectory, ~/.Trash may not be writable
        let resolvedPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        let tempPath = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        if resolvedPath.hasPrefix("/tmp/") || resolvedPath.hasPrefix("/private/tmp/") || resolvedPath.hasPrefix(tempPath) {
            return true
        }
        return false
    }

    private static func isTrashUnsupportedError(_ err: NSError) -> Bool {
        if err.domain == NSCocoaErrorDomain && err.code == NSFeatureUnsupportedError {
            return true
        }
        if err.domain == NSPOSIXErrorDomain && (err.code == Int(ENOTSUP) || err.code == Int(EXDEV)) {
            return true
        }
        return false
    }

    // MARK: - Import / Update / Export Helpers

    private func importDiskFile(
        _ diskFile: DiskMarkdownFile,
        resolvedRoot: URL,
        assetIndex: VaultAssetIndex,
        engine: EngramEngine,
        existingNoteID: String?
    ) async throws -> (note: Note, vaultFile: VaultFileRecord) {
        let rawBody = diskFile.utf8Body
        let note: Note
        if let existingID = existingNoteID {
            try await engine.writer.setTrashed(id: existingID, trashed: false, nowMs: diskFile.mtimeMs)
            try await applyDiskBodyToLocalNote(
                note: Note(id: existingID, body: ""),
                rawBody: rawBody,
                mtimeMs: diskFile.mtimeMs,
                engine: engine
            )
            note = (try await engine.reader.fetchNote(id: existingID)) ?? Note(id: existingID, body: rawBody)
        } else {
            // Store rawBody VERBATIM: NEVER inject an `# Title` heading or Engram ID!
            note = try await engine.writer.createNote(body: rawBody, nowMs: diskFile.mtimeMs)
        }

        try await importReferencedAttachments(
            body: rawBody,
            noteID: note.id,
            markdownURL: diskFile.url,
            resolvedRoot: resolvedRoot,
            assetIndex: assetIndex,
            engine: engine
        )

        engine.emit(.notesChanged([note.id]))
        if !note.tags.isEmpty {
            engine.emit(.tagsChanged)
        }

        let vf = VaultFileRecord(
            noteID: note.id,
            relPath: diskFile.relPath,
            mtimeNs: diskFile.mtimeNs,
            size: diskFile.size,
            contentSHA256: diskFile.sha256,
            baseBody: rawBody,
            baseHash: BlobStore.sha256Hex(Data(rawBody.utf8))
        )
        return (note, vf)
    }

    private func applyDiskBodyToLocalNote(
        note: Note,
        rawBody: String,
        mtimeMs: Int64,
        engine: EngramEngine
    ) async throws {
        if note.readOnly {
            let meta = try await engine.reader.fetchSyncMetadata(noteID: note.id)
            try await engine.writer.applyRemoteNoteState(
                id: note.id,
                title: MarkdownParser().parse(rawBody).title,
                body: rawBody,
                createdAt: note.createdAt,
                modifiedAt: max(note.modifiedAt, mtimeMs),
                pinned: note.pinned,
                pinnedInTags: note.pinnedInTags,
                archived: note.archived,
                trashed: note.trashed,
                deleted: false,
                readOnly: note.readOnly,
                locked: false,
                cipher: nil,
                keyID: nil,
                conflictOf: note.conflictOf,
                fieldVersions: meta?.fieldVersions ?? [:]
            )
        } else {
            _ = try await engine.writer.updateNoteBody(id: note.id, body: rawBody, nowMs: max(note.modifiedAt, mtimeMs))
        }
    }

    @discardableResult
    private func writeEditedNoteToDisk(
        note: Note,
        existingVF: VaultFileRecord,
        resolvedRoot: URL,
        claimedLowerPaths: inout Set<String>,
        assetIndex: inout VaultAssetIndex,
        knownNoteTitles: Set<String>,
        knownVaultPaths: Set<String>,
        engine: EngramEngine
    ) async throws -> Bool {
        // Bug #4: Refetch right before preparing plaintext export and abort if locked/trashed/deleted
        guard let currentNote = try await engine.reader.fetchNote(id: note.id) else {
            return false
        }
        if currentNote.locked {
            needsResync = true
            return false
        }
        guard !currentNote.trashed, !currentNote.deleted else {
            return false
        }

        let diskBody = Self.prepareBodyForObsidianDisk(
            currentNote.body,
            noteTags: currentNote.tags,
            knownNoteTitles: knownNoteTitles,
            knownVaultPaths: knownVaultPaths
        )
        let oldStem = ((existingVF.relPath as NSString).lastPathComponent as NSString).deletingPathExtension
        let oldSubdir = (existingVF.relPath as NSString).deletingLastPathComponent

        let oldTitle = Self.effectiveTitle(forBody: existingVF.baseBody ?? "", fallbackFilenameStem: oldStem)
        let newTitle = Self.effectiveTitle(forBody: currentNote.body, fallbackFilenameStem: oldStem)

        var targetRelPath = existingVF.relPath
        let titleActuallyChanged = (newTitle != oldTitle) && !newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if titleActuallyChanged {
            let sanitizedStem = Self.sanitizeFilenameStem(newTitle)
            let candidateRel = oldSubdir.isEmpty ? "\(sanitizedStem).md" : "\(oldSubdir)/\(sanitizedStem).md"
            if candidateRel.lowercased() == existingVF.relPath.lowercased() {
                targetRelPath = candidateRel
            } else {
                targetRelPath = uniqueRelPath(
                    desiredRelPath: candidateRel,
                    excludingLowerPath: existingVF.relPath.lowercased(),
                    claimedLowerPaths: claimedLowerPaths,
                    resolvedRoot: resolvedRoot
                )
            }
        }

        let targetURL = resolvedRoot.appendingPathComponent(targetRelPath)
        let oldURL = resolvedRoot.appendingPathComponent(existingVF.relPath)
        let fm = FileManager.default

        try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Export any new Engram attachments to `<vaultRoot>/assets/`
        try await exportNewAttachments(
            forNoteID: currentNote.id,
            noteDirectory: targetURL.deletingLastPathComponent(),
            resolvedRoot: resolvedRoot,
            assetIndex: &assetIndex,
            engine: engine
        )

        // Bug #4: Refetch immediately before disk write after async attachment export
        guard let preWriteNote = try await engine.reader.fetchNote(id: currentNote.id) else {
            return false
        }
        if preWriteNote.locked {
            needsResync = true
            return false
        }
        guard !preWriteNote.trashed, !preWriteNote.deleted else {
            return false
        }

        let outData = Data(diskBody.utf8)
        let isCaseOnlyRename = targetRelPath != existingVF.relPath && targetRelPath.lowercased() == existingVF.relPath.lowercased()
        if isCaseOnlyRename && fm.fileExists(atPath: oldURL.path) {
            try fm.moveItem(at: oldURL, to: targetURL)
        }
        try outData.write(to: targetURL, options: [.atomic])

        // Bug #4: Immediately refetch AFTER writing; if note became locked mid-write, scrub plaintext immediately!
        let postWriteNote = try await engine.reader.fetchNote(id: currentNote.id)
        if postWriteNote?.locked == true {
            try? fm.removeItem(at: targetURL)
            if fm.fileExists(atPath: oldURL.path) {
                try? fm.removeItem(at: oldURL)
            }
            claimedLowerPaths.remove(targetRelPath.lowercased())
            claimedLowerPaths.remove(existingVF.relPath.lowercased())
            try? await engine.writer.deleteVaultFile(noteID: currentNote.id)
            needsResync = true
            return false
        }

        if targetRelPath.lowercased() != existingVF.relPath.lowercased() {
            if fm.fileExists(atPath: oldURL.path) {
                try? fm.removeItem(at: oldURL)
            }
            claimedLowerPaths.remove(existingVF.relPath.lowercased())
            claimedLowerPaths.insert(targetRelPath.lowercased())
        }

        let mtime = (try? targetURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        let mtimeNs = Int64((mtime.timeIntervalSince1970 * 1_000_000_000.0).rounded())

        let updatedVF = VaultFileRecord(
            noteID: currentNote.id,
            relPath: targetRelPath,
            mtimeNs: mtimeNs,
            size: Int64(outData.count),
            contentSHA256: BlobStore.sha256Hex(outData),
            baseBody: currentNote.body,
            baseHash: BlobStore.sha256Hex(Data(currentNote.body.utf8))
        )
        try await engine.writer.upsertVaultFile(updatedVF)
        return true
    }

    private func exportNewNoteToDisk(
        note: Note,
        preferredRelPath: String? = nil,
        resolvedRoot: URL,
        claimedLowerPaths: inout Set<String>,
        assetIndex: inout VaultAssetIndex,
        knownNoteTitles: Set<String>,
        knownVaultPaths: Set<String>,
        engine: EngramEngine
    ) async throws -> String? {
        // Bug #4: Refetch before preparing plaintext export and abort if locked/trashed/deleted
        guard let currentNote = try await engine.reader.fetchNote(id: note.id) else {
            return nil
        }
        if currentNote.locked {
            needsResync = true
            return nil
        }
        guard !currentNote.trashed, !currentNote.deleted else {
            return nil
        }

        let diskBody = Self.prepareBodyForObsidianDisk(
            currentNote.body,
            noteTags: currentNote.tags,
            knownNoteTitles: knownNoteTitles,
            knownVaultPaths: knownVaultPaths
        )
        let desiredRel: String
        if let preferred = preferredRelPath, !preferred.isEmpty {
            desiredRel = preferred
        } else {
            let h1OrTitle = Self.effectiveTitle(
                forBody: currentNote.body,
                fallbackFilenameStem: currentNote.title.isEmpty ? "Untitled" : currentNote.title
            )
            let stem = Self.sanitizeFilenameStem(h1OrTitle)
            desiredRel = "\(stem).md"
        }
        let targetRelPath = uniqueRelPath(
            desiredRelPath: desiredRel,
            excludingLowerPath: nil,
            claimedLowerPaths: claimedLowerPaths,
            resolvedRoot: resolvedRoot
        )

        let targetURL = resolvedRoot.appendingPathComponent(targetRelPath)
        try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        try await exportNewAttachments(
            forNoteID: currentNote.id,
            noteDirectory: targetURL.deletingLastPathComponent(),
            resolvedRoot: resolvedRoot,
            assetIndex: &assetIndex,
            engine: engine
        )

        // Bug #4: Refetch immediately before disk write
        guard let preWriteNote = try await engine.reader.fetchNote(id: currentNote.id) else {
            return nil
        }
        if preWriteNote.locked {
            needsResync = true
            return nil
        }
        guard !preWriteNote.trashed, !preWriteNote.deleted else {
            return nil
        }

        let outData = Data(diskBody.utf8)
        try outData.write(to: targetURL, options: [.atomic])

        // Bug #4: Immediately refetch AFTER writing; if note became locked mid-write, scrub plaintext immediately!
        let postWriteNote = try await engine.reader.fetchNote(id: currentNote.id)
        if postWriteNote?.locked == true {
            try? FileManager.default.removeItem(at: targetURL)
            needsResync = true
            return nil
        }

        claimedLowerPaths.insert(targetRelPath.lowercased())

        let mtime = (try? targetURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        let mtimeNs = Int64((mtime.timeIntervalSince1970 * 1_000_000_000.0).rounded())

        let vf = VaultFileRecord(
            noteID: currentNote.id,
            relPath: targetRelPath,
            mtimeNs: mtimeNs,
            size: Int64(outData.count),
            contentSHA256: BlobStore.sha256Hex(outData),
            baseBody: currentNote.body,
            baseHash: BlobStore.sha256Hex(Data(currentNote.body.utf8))
        )
        try await engine.writer.upsertVaultFile(vf)
        return targetRelPath
    }

    @discardableResult
    private func resolveSimultaneousConflict(
        activeNote: Note,
        diskFile: DiskMarkdownFile,
        existingVF: VaultFileRecord,
        resolvedRoot: URL,
        claimedLowerPaths: inout Set<String>,
        assetIndex: inout VaultAssetIndex,
        knownNoteTitles: Set<String>,
        knownVaultPaths: Set<String>,
        engine: EngramEngine
    ) async throws -> Bool {
        // Bug #4: Refetch before writing plaintext conflict copy
        guard let currentNote = try await engine.reader.fetchNote(id: activeNote.id),
              !currentNote.locked, !currentNote.trashed, !currentNote.deleted else {
            return false
        }

        let diskRawBody = diskFile.utf8Body
        let nowMs = Note.nowMs()
        let localWins = currentNote.modifiedAt >= diskFile.mtimeMs

        let losingBody = localWins ? diskRawBody : currentNote.body
        let losingHash = BlobStore.sha256Hex(Data(losingBody.utf8))
        let conflictID = SyncMerge.deterministicConflictID(originalID: currentNote.id, losingContentHash: losingHash)
        let baseTitle = currentNote.displayTitle
        let conflictTitle = "\(baseTitle) (conflict copy)"

        // Write conflict copy file alongside the original in the same subfolder
        let subdir = (existingVF.relPath as NSString).deletingLastPathComponent
        let stem = ((existingVF.relPath as NSString).lastPathComponent as NSString).deletingPathExtension
        let conflictCandidate = subdir.isEmpty ? "\(stem) (conflict copy).md" : "\(subdir)/\(stem) (conflict copy).md"
        let conflictRelPath = uniqueRelPath(
            desiredRelPath: conflictCandidate,
            excludingLowerPath: nil,
            claimedLowerPaths: claimedLowerPaths,
            resolvedRoot: resolvedRoot
        )
        let conflictDiskBody = localWins ? diskRawBody : Self.prepareBodyForObsidianDisk(
            losingBody,
            noteTags: currentNote.tags,
            knownNoteTitles: knownNoteTitles,
            knownVaultPaths: knownVaultPaths
        )
        let conflictData = Data(conflictDiskBody.utf8)
        let conflictURL = resolvedRoot.appendingPathComponent(conflictRelPath)
        try FileManager.default.createDirectory(at: conflictURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try conflictData.write(to: conflictURL, options: [.atomic])

        // Bug #4: Immediately refetch after writing conflict copy; if primary note became locked, scrub plaintext immediately!
        let postConflictWrite = try await engine.reader.fetchNote(id: currentNote.id)
        if postConflictWrite?.locked == true {
            try? FileManager.default.removeItem(at: conflictURL)
            needsResync = true
            return false
        }

        // Persist conflict copy note in Engram
        try await engine.writer.applyRemoteNoteState(
            id: conflictID,
            title: conflictTitle,
            body: losingBody,
            createdAt: min(currentNote.createdAt, diskFile.mtimeMs),
            modifiedAt: nowMs,
            pinned: false,
            pinnedInTags: [],
            archived: false,
            trashed: false,
            deleted: false,
            readOnly: false,
            locked: false,
            cipher: nil,
            keyID: nil,
            conflictOf: currentNote.id,
            fieldVersions: ["body": 1]
        )

        claimedLowerPaths.insert(conflictRelPath.lowercased())

        let conflictMtime = (try? conflictURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        let conflictVF = VaultFileRecord(
            noteID: conflictID,
            relPath: conflictRelPath,
            mtimeNs: Int64((conflictMtime.timeIntervalSince1970 * 1_000_000_000.0).rounded()),
            size: Int64(conflictData.count),
            contentSHA256: BlobStore.sha256Hex(conflictData),
            baseBody: losingBody,
            baseHash: losingHash
        )
        try await engine.writer.upsertVaultFile(conflictVF)

        // Apply winning version to the primary note & file
        if localWins {
            _ = try await writeEditedNoteToDisk(
                note: currentNote,
                existingVF: existingVF,
                resolvedRoot: resolvedRoot,
                claimedLowerPaths: &claimedLowerPaths,
                assetIndex: &assetIndex,
                knownNoteTitles: knownNoteTitles,
                knownVaultPaths: knownVaultPaths,
                engine: engine
            )
        } else {
            try await applyDiskBodyToLocalNote(note: currentNote, rawBody: diskRawBody, mtimeMs: diskFile.mtimeMs, engine: engine)
            try await importReferencedAttachments(
                body: diskRawBody,
                noteID: currentNote.id,
                markdownURL: diskFile.url,
                resolvedRoot: resolvedRoot,
                assetIndex: assetIndex,
                engine: engine
            )
            let updatedVF = VaultFileRecord(
                noteID: currentNote.id,
                relPath: diskFile.relPath,
                mtimeNs: diskFile.mtimeNs,
                size: diskFile.size,
                contentSHA256: diskFile.sha256,
                baseBody: diskRawBody,
                baseHash: BlobStore.sha256Hex(Data(diskRawBody.utf8))
            )
            try await engine.writer.upsertVaultFile(updatedVF)
        }

        engine.emit(.notesChanged([currentNote.id, conflictID]))
        engine.emit(.tagsChanged)
        return true
    }

    // MARK: - Attachment Sync

    private func importReferencedAttachments(
        body: String,
        noteID: String,
        markdownURL: URL,
        resolvedRoot: URL,
        assetIndex: VaultAssetIndex,
        engine: EngramEngine
    ) async throws {
        let parsed = MarkdownParser().parse(body)
        guard !parsed.attachments.isEmpty else { return }

        let existing = try await engine.reader.listAttachments(noteID: noteID)
        var existingPairs = Set(existing.map { "\($0.blobHash.lowercased())|\($0.filename.lowercased())" })
        let parentDir = markdownURL.deletingLastPathComponent()

        for ref in parsed.attachments {
            guard let assetURL = resolveVaultAsset(
                reference: ref.filename,
                relativeTo: parentDir,
                resolvedRoot: resolvedRoot,
                assetIndex: assetIndex
            ) else {
                continue
            }
            guard let data = try? Data(contentsOf: assetURL) else { continue }
            let (hash, size) = try engine.blobStore.store(data)
            let safeName = BlobStore.sanitizeFilename(assetURL.lastPathComponent)
            let key = "\(hash.lowercased())|\(safeName.lowercased())"
            guard !existingPairs.contains(key) else { continue }
            existingPairs.insert(key)

            _ = try await engine.writer.registerAttachment(
                noteID: noteID,
                blobHash: hash,
                filename: safeName,
                mimeType: BlobStore.mimeType(forFilename: safeName),
                size: size,
                width: ref.width
            )
        }
    }

    private func resolveVaultAsset(
        reference: String,
        relativeTo parentDir: URL,
        resolvedRoot: URL,
        assetIndex: VaultAssetIndex
    ) -> URL? {
        let fm = FileManager.default
        let decoded = reference.removingPercentEncoding ?? reference
        let candidatesRaw = decoded == reference ? [reference] : [reference, decoded]
        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"

        func validateInsideVault(_ url: URL) -> URL? {
            guard fm.fileExists(atPath: url.path) else { return nil }
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard vals?.isSymbolicLink != true, vals?.isRegularFile == true else { return nil }
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(rootPrefix) else { return nil }
            return resolved
        }

        for ref in candidatesRaw {
            // 1. Relative to the markdown file's parent directory (e.g. `../assets/photo.png` or `img.png`)
            if let valid = validateInsideVault(parentDir.appendingPathComponent(ref)) {
                return valid
            }
            // 2. Relative to vault root (e.g. `assets/photo.png`)
            if let valid = validateInsideVault(resolvedRoot.appendingPathComponent(ref)) {
                return valid
            }
            // 3. Under `<vaultRoot>/assets/<basename>`
            let basename = (ref as NSString).lastPathComponent
            if !basename.isEmpty,
               let valid = validateInsideVault(resolvedRoot.appendingPathComponent("assets").appendingPathComponent(basename)) {
                return valid
            }
            // 4. Vault-wide shortest-path lookup (Obsidian `![[photo.png]]` convention)
            if let indexed = assetIndex.byLowerRelPath[ref.lowercased()], let valid = validateInsideVault(indexed) {
                return valid
            }
            if !basename.isEmpty,
               let matches = assetIndex.byLowerFilename[basename.lowercased()],
               let first = matches.first,
               let valid = validateInsideVault(first) {
                return valid
            }
        }
        return nil
    }

    private func exportNewAttachments(
        forNoteID noteID: String,
        noteDirectory: URL,
        resolvedRoot: URL,
        assetIndex: inout VaultAssetIndex,
        engine: EngramEngine
    ) async throws {
        let attachments = try await engine.reader.listAttachments(noteID: noteID)
        guard !attachments.isEmpty else { return }

        let fm = FileManager.default
        let assetsDir = resolvedRoot.appendingPathComponent("assets", isDirectory: true)

        for att in attachments {
            guard engine.blobStore.exists(hash: att.blobHash) else { continue }

            // Check if this exact asset already exists anywhere in the vault
            if let existingURL = resolveVaultAsset(
                reference: att.filename,
                relativeTo: noteDirectory,
                resolvedRoot: resolvedRoot,
                assetIndex: assetIndex
            ), let existingData = try? Data(contentsOf: existingURL),
               BlobStore.sha256Hex(existingData).lowercased() == att.blobHash.lowercased() {
                continue
            }

            let blobBytes = try engine.blobStore.read(hash: att.blobHash)
            try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)

            let safeBase = BlobStore.sanitizeFilename(att.filename)
            var destURL = assetsDir.appendingPathComponent(safeBase)
            if fm.fileExists(atPath: destURL.path) {
                if let existingData = try? Data(contentsOf: destURL),
                   BlobStore.sha256Hex(existingData).lowercased() == att.blobHash.lowercased() {
                    continue
                }
                let existingNames = Set(((try? fm.contentsOfDirectory(atPath: assetsDir.path)) ?? []))
                let uniqueName = BlobStore.sanitizeFilename(safeBase, existingNames: existingNames)
                destURL = assetsDir.appendingPathComponent(uniqueName)
            }

            try blobBytes.write(to: destURL, options: [.atomic])
            if let rel = Self.relativePath(of: destURL, under: resolvedRoot) {
                assetIndex.byLowerRelPath[rel.lowercased()] = destURL
                assetIndex.byLowerFilename[destURL.lastPathComponent.lowercased(), default: []].append(destURL)
            }
        }
    }

    // MARK: - Locked Notes & Sealed Blobs Mirroring

    private func syncLockedNotes(
        engine: EngramEngine,
        resolvedRoot: URL,
        allKnownNotesByID: inout [String: Note],
        activeNotesByID: inout [String: Note],
        vaultFilesByNoteID: [String: VaultFileRecord],
        diskFilesByLowerPath: inout [String: DiskMarkdownFile],
        claimedLowerPaths: inout Set<String>,
        unlockedOriginalPaths: inout [String: String],
        report: inout VaultMirrorReport
    ) async throws {
        let fm = FileManager.default
        let engramDir = resolvedRoot.appendingPathComponent(".engram", isDirectory: true)
        let lockedDir = engramDir.appendingPathComponent("locked", isDirectory: true)
        let sealedBlobsDir = engramDir.appendingPathComponent("blobs", isDirectory: true)
        let vaultKeysDir = engramDir.appendingPathComponent("vault", isDirectory: true)

        // Read any existing remote locked note sidecars (ONLY if `.engram/locked` already exists!)
        var diskLockedByID: [String: (url: URL, record: MirroredLockedNote)] = [:]
        if fm.fileExists(atPath: lockedDir.path),
           let files = try? fm.contentsOfDirectory(at: lockedDir, includingPropertiesForKeys: nil) {
            let decoder = JSONDecoder()
            for file in files where file.pathExtension.lowercased() == "json" {
                if let data = try? Data(contentsOf: file),
                   let decoded = try? decoder.decode(MirroredLockedNote.self, from: data),
                   VaultCrypto.isValidSyncIdentifier(decoded.id) {
                    diskLockedByID[decoded.id] = (file, decoded)
                }
            }
        }

        let localLockedNotes = allKnownNotesByID.values.filter { $0.locked && !$0.deleted }
        let hasAnyLockedWork = !localLockedNotes.isEmpty || !diskLockedByID.isEmpty
        guard hasAnyLockedWork else {
            // Keep untouched Obsidian vaults 100% clean — do NOT create `.engram/` unless needed!
            return
        }

        // 1. Sync vault keys under `.engram/vault/` so locked notes remain unlockable across synced devices
        try await syncVaultKeysSidecar(engine: engine, vaultKeysDir: vaultKeysDir)

        // 2. Sync encrypted blobs bidirectionally with `<vaultRoot>/.engram/blobs/`
        try await syncSealedBlobs(engine: engine, sealedBlobsDir: sealedBlobsDir)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        // 3. Mirror every local locked note to `.engram/locked/<noteID>.json` and scrub any plaintext `.md`
        for note in localLockedNotes {
            var rememberedRelPath: String? = diskLockedByID[note.id]?.record.originalRelPath

            // CRITICAL SECURITY INVARIANT: remove any plaintext `.md` file and unreferenced plaintext assets!
            if let vf = vaultFilesByNoteID[note.id] {
                rememberedRelPath = vf.relPath
                let plainURL = resolvedRoot.appendingPathComponent(vf.relPath)
                if fm.fileExists(atPath: plainURL.path) {
                    // Scrub any plaintext asset files referenced only by this locked note before removing `.md`
                    if let oldMD = try? String(contentsOf: plainURL, encoding: .utf8) {
                        let oldParsed = MarkdownParser().parse(oldMD)
                        let otherUnlockedBodies = activeNotesByID.values
                            .filter { $0.id != note.id && !$0.locked }
                            .map(\.body)
                        let assetsRoot = resolvedRoot.appendingPathComponent("assets", isDirectory: true)
                        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
                        for ref in oldParsed.attachments {
                            let safeName = BlobStore.sanitizeFilename(ref.filename)
                            let assetCandidate = assetsRoot.appendingPathComponent(safeName)
                            let aVals = try? assetCandidate.resourceValues(forKeys: [.isSymbolicLinkKey])
                            let resolvedAsset = assetCandidate.standardizedFileURL.resolvingSymlinksInPath()
                            guard aVals?.isSymbolicLink != true,
                                  resolvedAsset.path.hasPrefix(rootPrefix),
                                  fm.fileExists(atPath: resolvedAsset.path) else { continue }
                            let stillReferenced = otherUnlockedBodies.contains { $0.localizedCaseInsensitiveContains(safeName) }
                            if !stillReferenced {
                                try? fm.removeItem(at: resolvedAsset)
                            }
                        }
                    }
                    // Fail loudly if plaintext `.md` cannot be deleted (never silently drop tracking!)
                    try fm.removeItem(at: plainURL)
                }
                diskFilesByLowerPath.removeValue(forKey: vf.relPath.lowercased())
                claimedLowerPaths.remove(vf.relPath.lowercased())
                try await engine.writer.deleteVaultFile(noteID: note.id)
            }

            guard let cipher = note.cipher else { continue }
            let syncMeta = try await engine.reader.fetchSyncMetadata(noteID: note.id)

            // If remote sidecar exists and is strictly newer with a different cipher, pull remote instead
            if let remoteEntry = diskLockedByID[note.id],
               remoteEntry.record.modifiedAt > note.modifiedAt,
               let remoteCipher = Data(base64Encoded: remoteEntry.record.cipherBase64),
               remoteCipher != cipher {
                try await engine.writer.applyRemoteNoteState(
                    id: remoteEntry.record.id,
                    title: remoteEntry.record.title,
                    body: "",
                    createdAt: remoteEntry.record.createdAt,
                    modifiedAt: remoteEntry.record.modifiedAt,
                    pinned: remoteEntry.record.pinned,
                    pinnedInTags: remoteEntry.record.pinnedInTags,
                    archived: remoteEntry.record.archived,
                    trashed: remoteEntry.record.trashed,
                    deleted: false,
                    readOnly: remoteEntry.record.readOnly,
                    locked: true,
                    cipher: remoteCipher,
                    keyID: remoteEntry.record.keyID,
                    conflictOf: remoteEntry.record.conflictOf,
                    fieldVersions: remoteEntry.record.fieldVersions,
                    tags: remoteEntry.record.tags
                )
                engine.emit(.notesChanged([remoteEntry.record.id]))
                report.lockedMirrored += 1
                continue
            }

            let record = MirroredLockedNote(
                id: note.id,
                title: note.title,
                createdAt: note.createdAt,
                modifiedAt: note.modifiedAt,
                pinned: note.pinned,
                pinnedInTags: note.pinnedInTags,
                archived: note.archived,
                trashed: note.trashed,
                readOnly: note.readOnly,
                cipherBase64: cipher.base64EncodedString(),
                keyID: syncMeta?.keyID,
                conflictOf: note.conflictOf,
                tags: note.tags,
                fieldVersions: syncMeta?.fieldVersions ?? [:],
                originalRelPath: rememberedRelPath
            )

            // Only write if missing or changed
            if diskLockedByID[note.id]?.record != record {
                try fm.createDirectory(at: lockedDir, withIntermediateDirectories: true)
                let destURL = lockedDir.appendingPathComponent("\(note.id).json")
                let data = try encoder.encode(record)
                try data.write(to: destURL, options: [.atomic])
                report.lockedMirrored += 1
            }
        }

        // 4. Import remote locked notes from `.engram/locked/` that aren't locked locally yet
        for (noteID, remoteEntry) in diskLockedByID {
            let remote = remoteEntry.record
            guard let remoteCipher = Data(base64Encoded: remote.cipherBase64), !remoteCipher.isEmpty else {
                continue
            }
            if let existing = allKnownNotesByID[noteID] {
                if existing.locked {
                    continue // Already reconciled above
                }
                // If note was unlocked locally AFTER remote sidecar's timestamp, remove stale sidecar
                if existing.modifiedAt > remote.modifiedAt {
                    if let origPath = remote.originalRelPath, !origPath.isEmpty,
                       !origPath.hasPrefix("/"),
                       !origPath.split(separator: "/").contains(".."),
                       !origPath.contains("\\") {
                        let candidateURL = resolvedRoot.appendingPathComponent(origPath).standardizedFileURL
                        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
                        if candidateURL.path.hasPrefix(rootPrefix) {
                            unlockedOriginalPaths[noteID] = origPath
                        }
                    }
                    try? fm.removeItem(at: remoteEntry.url)
                    continue
                }
                // Otherwise lock beats stale unlocked note: apply locked state & scrub plaintext `.md`
                if let vf = vaultFilesByNoteID[noteID] {
                    let plainURL = resolvedRoot.appendingPathComponent(vf.relPath)
                    if fm.fileExists(atPath: plainURL.path) {
                        try fm.removeItem(at: plainURL)
                    }
                    diskFilesByLowerPath.removeValue(forKey: vf.relPath.lowercased())
                    claimedLowerPaths.remove(vf.relPath.lowercased())
                    try await engine.writer.deleteVaultFile(noteID: noteID)
                }
            }

            try await engine.writer.applyRemoteNoteState(
                id: remote.id,
                title: remote.title,
                body: "",
                createdAt: remote.createdAt,
                modifiedAt: remote.modifiedAt,
                pinned: remote.pinned,
                pinnedInTags: remote.pinnedInTags,
                archived: remote.archived,
                trashed: remote.trashed,
                deleted: false,
                readOnly: remote.readOnly,
                locked: true,
                cipher: remoteCipher,
                keyID: remote.keyID,
                conflictOf: remote.conflictOf,
                fieldVersions: remote.fieldVersions,
                tags: remote.tags
            )
            if let hydrated = try await engine.reader.fetchNote(id: remote.id) {
                allKnownNotesByID[remote.id] = hydrated
                if !hydrated.archived && !hydrated.trashed {
                    activeNotesByID[remote.id] = hydrated
                }
            }
            engine.emit(.notesChanged([remote.id]))
            report.lockedMirrored += 1
        }
    }

    private func syncSealedBlobs(engine: EngramEngine, sealedBlobsDir: URL) async throws {
        let fm = FileManager.default
        let localEncryptedHashes = try await engine.reader.listEncryptedBlobHashes()

        // Push local sealed blobs to `<vaultRoot>/.engram/blobs/<2hex>/<hash>`
        for hash in localEncryptedHashes {
            let clean = hash.lowercased()
            guard clean.count >= 2, engine.blobStore.exists(hash: clean) else { continue }
            let prefixDir = sealedBlobsDir.appendingPathComponent(String(clean.prefix(2)), isDirectory: true)
            let remoteURL = prefixDir.appendingPathComponent(clean)
            if !fm.fileExists(atPath: remoteURL.path) {
                try fm.createDirectory(at: prefixDir, withIntermediateDirectories: true)
                let bytes = try engine.blobStore.read(hash: clean)
                try bytes.write(to: remoteURL, options: [.atomic])
            }
        }

        // Pull remote sealed blobs from `<vaultRoot>/.engram/blobs/` into `BlobStore`
        if fm.fileExists(atPath: sealedBlobsDir.path),
           let prefixes = try? fm.contentsOfDirectory(at: sealedBlobsDir, includingPropertiesForKeys: nil) {
            for prefixDir in prefixes {
                guard let files = try? fm.contentsOfDirectory(at: prefixDir, includingPropertiesForKeys: nil) else {
                    continue
                }
                for file in files {
                    let hash = file.lastPathComponent.lowercased()
                    guard !hash.isEmpty else { continue }
                    if !engine.blobStore.exists(hash: hash) {
                        guard let bytes = try? Data(contentsOf: file) else { continue }
                        let (storedHash, storedSize) = try engine.blobStore.store(bytes)
                        try await engine.writer.registerEncryptedBlob(hash: storedHash, size: storedSize)
                    } else if let attrs = try? fm.attributesOfItem(atPath: file.path),
                              let size = attrs[.size] as? Int64 {
                        try await engine.writer.registerEncryptedBlob(hash: hash, size: size)
                    }
                }
            }
        }
    }

    private func syncVaultKeysSidecar(engine: EngramEngine, vaultKeysDir: URL) async throws {
        let fm = FileManager.default
        let localKeys = try await engine.reader.listVaultKeys()
        var byID = Dictionary(uniqueKeysWithValues: localKeys.map { ($0.keyID, $0) })

        if fm.fileExists(atPath: vaultKeysDir.path),
           let files = try? fm.contentsOfDirectory(at: vaultKeysDir, includingPropertiesForKeys: nil) {
            let decoder = JSONDecoder()
            for file in files where file.pathExtension.lowercased() == "json" {
                guard let data = try? Data(contentsOf: file),
                      let remoteKey = try? decoder.decode(VaultKeyRecord.self, from: data),
                      VaultCrypto.isValidSyncIdentifier(remoteKey.keyID) else {
                    continue
                }
                if byID[remoteKey.keyID] == nil {
                    try await engine.writer.saveRemoteVaultKey(remoteKey)
                    byID[remoteKey.keyID] = remoteKey
                }
            }
        }

        if !byID.isEmpty {
            try fm.createDirectory(at: vaultKeysDir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            for (_, key) in byID {
                let dest = vaultKeysDir.appendingPathComponent("\(key.keyID).json")
                let data = try encoder.encode(key)
                if let existingData = try? Data(contentsOf: dest), existingData == data {
                    continue
                }
                try data.write(to: dest, options: [.atomic])
            }
        }
    }

    // MARK: - Path Uniqueness

    private func uniqueRelPath(
        desiredRelPath: String,
        excludingLowerPath: String?,
        claimedLowerPaths: Set<String>,
        resolvedRoot: URL
    ) -> String {
        let fm = FileManager.default
        func isAvailable(_ candidate: String) -> Bool {
            let lower = candidate.lowercased()
            if lower == excludingLowerPath { return true }
            if claimedLowerPaths.contains(lower) { return false }
            let url = resolvedRoot.appendingPathComponent(candidate)
            return !fm.fileExists(atPath: url.path)
        }

        if isAvailable(desiredRelPath) {
            return desiredRelPath
        }

        let dir = (desiredRelPath as NSString).deletingLastPathComponent
        let last = (desiredRelPath as NSString).lastPathComponent
        let ext = (last as NSString).pathExtension
        let stem = (last as NSString).deletingPathExtension

        var suffix = 2
        while true {
            let filename = ext.isEmpty ? "\(stem) \(suffix)" : "\(stem) \(suffix).\(ext)"
            let candidate = dir.isEmpty ? filename : "\(dir)/\(filename)"
            if isAvailable(candidate) {
                return candidate
            }
            suffix += 1
        }
    }
}

// MARK: - Thread-Safe Recursive Directory Watcher

/// Watches a vault directory tree using `DispatchSource.makeFileSystemObjectSource` on each
/// non-hidden directory combined with a lightweight metadata snapshot timer fallback so both
/// root-level changes and nested in-place edits trigger `onExternalChange`.
private final class VaultDirectoryWatcher: @unchecked Sendable {
    private struct FileStamp: Equatable, Sendable {
        let mtimeNs: Int64
        let size: Int64
    }

    private let rootURL: URL
    private let queue = DispatchQueue(label: "com.zfleeman.engram.vault.watcher", qos: .utility)
    private let lock = NSLock()

    #if canImport(Darwin)
    private var dirSources: [DispatchSourceFileSystemObject] = []
    #endif
    private var pollTimer: DispatchSourceTimer?
    private var debounceWorkItem: DispatchWorkItem?
    private var callback: (@Sendable () -> Void)?
    private var lastSnapshot: [String: FileStamp] = [:]
    private var suppressed = false
    private var isRunning = false

    init(rootURL: URL) {
        self.rootURL = rootURL
    }

    deinit {
        stop()
    }

    func start(onExternalChange: @escaping @Sendable () -> Void) {
        stop()
        let initialSnapshot = captureSnapshot()
        lock.withLock {
            self.callback = onExternalChange
            self.lastSnapshot = initialSnapshot
            self.isRunning = true
        }
        installDirectorySources()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1.5, repeating: 1.5, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            self?.checkForChanges(reinstallSourcesIfNeeded: true)
        }
        lock.withLock {
            self.pollTimer = timer
        }
        timer.resume()
    }

    func stop() {
        #if canImport(Darwin)
        let (sources, timer, workItem) = lock.withLock { () -> ([DispatchSourceFileSystemObject], DispatchSourceTimer?, DispatchWorkItem?) in
            let s = self.dirSources
            let t = self.pollTimer
            let w = self.debounceWorkItem
            self.dirSources.removeAll()
            self.pollTimer = nil
            self.debounceWorkItem = nil
            self.callback = nil
            self.isRunning = false
            return (s, t, w)
        }
        workItem?.cancel()
        timer?.cancel()
        for src in sources {
            src.cancel()
        }
        #else
        let (timer, workItem) = lock.withLock { () -> (DispatchSourceTimer?, DispatchWorkItem?) in
            let t = self.pollTimer
            let w = self.debounceWorkItem
            self.pollTimer = nil
            self.debounceWorkItem = nil
            self.callback = nil
            self.isRunning = false
            return (t, w)
        }
        workItem?.cancel()
        timer?.cancel()
        #endif
    }

    func setSuppressed(_ flag: Bool) {
        lock.withLock { suppressed = flag }
    }

    func refreshSnapshot() {
        let snap = captureSnapshot()
        let running = lock.withLock { () -> Bool in
            lastSnapshot = snap
            return isRunning
        }
        if running {
            installDirectorySources()
        }
    }

    private func installDirectorySources() {
        #if canImport(Darwin)
        let dirs = collectNonHiddenDirectories()
        var newSources: [DispatchSourceFileSystemObject] = []

        for dir in dirs {
            let fd = open(dir.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .extend, .attrib],
                queue: queue
            )
            source.setEventHandler { [weak self] in
                self?.scheduleDebouncedCheck()
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            newSources.append(source)
        }

        let oldSources = lock.withLock { () -> [DispatchSourceFileSystemObject] in
            let old = self.dirSources
            self.dirSources = self.isRunning ? newSources : []
            return old
        }
        for old in oldSources {
            old.cancel()
        }
        if !lock.withLock({ isRunning }) {
            for s in newSources { s.cancel() }
        }
        #endif
    }

    private func scheduleDebouncedCheck() {
        let item = DispatchWorkItem { [weak self] in
            self?.checkForChanges(reinstallSourcesIfNeeded: true)
        }
        lock.withLock {
            debounceWorkItem?.cancel()
            debounceWorkItem = item
        }
        queue.asyncAfter(deadline: .now() + .milliseconds(150), execute: item)
    }

    private func checkForChanges(reinstallSourcesIfNeeded: Bool) {
        let state = lock.withLock { (running: isRunning, suppressed: suppressed, prev: lastSnapshot, cb: callback) }
        guard state.running, !state.suppressed, let cb = state.cb else { return }

        let current = captureSnapshot()
        if current != state.prev {
            lock.withLock {
                self.lastSnapshot = current
            }
            if reinstallSourcesIfNeeded {
                installDirectorySources()
            }
            cb()
        }
    }

    private func collectNonHiddenDirectories() -> [URL] {
        let fm = FileManager.default
        let resolvedRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        var dirs: [URL] = []
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolvedRoot.path, isDirectory: &isDir), isDir.boolValue else {
            return dirs
        }
        dirs.append(resolvedRoot)

        if let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator {
                let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if vals?.isSymbolicLink == true { continue }
                if vals?.isDirectory == true {
                    dirs.append(url)
                }
            }
        }
        return dirs
    }

    private func captureSnapshot() -> [String: FileStamp] {
        let fm = FileManager.default
        let resolvedRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
        var snapshot: [String: FileStamp] = [:]

        guard let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return snapshot
        }

        for case let url as URL in enumerator {
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]) else {
                continue
            }
            if vals.isSymbolicLink == true || vals.isRegularFile != true { continue }
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(rootPrefix) else { continue }
            let rel = String(resolved.path.dropFirst(rootPrefix.count))
            if rel.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            let mtimeNs = Int64(((vals.contentModificationDate ?? .distantPast).timeIntervalSince1970 * 1_000_000_000.0).rounded())
            let size = Int64(vals.fileSize ?? 0)
            snapshot[rel.lowercased()] = FileStamp(mtimeNs: mtimeNs, size: size)
        }
        return snapshot
    }
}
