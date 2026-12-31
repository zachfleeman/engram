import Foundation
import EngramCore

public struct SyncPassReport: Sendable, Equatable {
    public var pulled: Int = 0
    public var pushed: Int = 0
    public var conflictsCreated: Int = 0
    public var blobsSynced: Int = 0
    public var errors: [String] = []

    public init(pulled: Int = 0, pushed: Int = 0, conflictsCreated: Int = 0, blobsSynced: Int = 0, errors: [String] = []) {
        self.pulled = pulled
        self.pushed = pushed
        self.conflictsCreated = conflictsCreated
        self.blobsSynced = blobsSynced
        self.errors = errors
    }
}

/// iCloud Drive & Local Folder sync adapter using `NSFileCoordinator`, root-marker safety guard
/// (prevents unmounted/evicted folders from wiping notes), per-tag metadata files, and full 3-way merge.
public actor FolderSyncAdapter {
    private static let rootMarkerName = ".engram-sync-root"

    public let rootURL: URL
    public let deviceID: String
    private let notesDir: URL
    private let blobsDir: URL
    private let tagsDir: URL
    private let vaultDir: URL

    public init(rootURL: URL, deviceID: String = FolderSyncAdapter.defaultDeviceName()) throws {
        self.rootURL = rootURL
        self.deviceID = deviceID
        self.notesDir = rootURL.appendingPathComponent("notes", isDirectory: true)
        self.blobsDir = rootURL.appendingPathComponent("blobs", isDirectory: true)
        self.tagsDir = rootURL.appendingPathComponent("tags", isDirectory: true)
        self.vaultDir = rootURL.appendingPathComponent("vault", isDirectory: true)

        let fm = FileManager.default
        try fm.createDirectory(at: notesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: blobsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tagsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let marker = rootURL.appendingPathComponent(Self.rootMarkerName)
        if !fm.fileExists(atPath: marker.path) {
            try Data("engram-folder-sync-v1\n".utf8).write(to: marker, options: [.atomic])
        }
    }

    public static func defaultDeviceName() -> String {
        #if os(macOS)
        return Host.current().localizedName ?? "mac"
        #else
        return ProcessInfo.processInfo.hostName
        #endif
    }

    public static func defaultICloudDriveURL() -> URL {
        #if os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Engram", isDirectory: true)
        #else
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("Sync", isDirectory: true)
        #endif
    }

    /// Performs a coordinated bidirectional sync pass while loading and persisting 3-way merge
    /// base snapshots in the library's `sync_base` table.
    public func syncPersisted(engine: EngramEngine) async throws -> SyncPassReport {
        let remoteKey = "folder:\(rootURL.standardizedFileURL.path)"
        let storedMeta = try await engine.reader.fetchAllSyncBaseMetadata(remote: remoteKey, entityKind: "note")
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        var bases: [String: SyncNoteSnapshot] = [:]
        for (id, json) in storedMeta {
            if let data = json.data(using: .utf8),
               let snap = try? decoder.decode(SyncNoteSnapshot.self, from: data) {
                bases[id] = snap
            }
        }
        let report = try await sync(engine: engine, baseSnapshots: &bases)
        for (id, snap) in bases {
            if let data = try? encoder.encode(snap),
               let json = String(data: data, encoding: .utf8) {
                try? await engine.writer.saveSyncBaseMetadata(
                    remote: remoteKey, entityKind: "note", entityID: id, baseMeta: json
                )
            }
        }
        return report
    }

    /// Performs a coordinated bidirectional sync pass between `engine` and `rootURL`.
    public func sync(engine: EngramEngine, baseSnapshots: inout [String: SyncNoteSnapshot]) async throws -> SyncPassReport {
        // Safety guard: halt if the sync root marker is missing (e.g. unmounted volume or evicted container)
        let marker = rootURL.appendingPathComponent(Self.rootMarkerName)
        guard FileManager.default.fileExists(atPath: marker.path) else {
            throw EngramError.syncError("Sync folder root marker missing at \(rootURL.path). Aborting sync to protect local notes.")
        }

        var report = SyncPassReport()

        // 1. Sync Vault keyring first so locked notes on any device can be unlocked
        try await syncVaultKeys(engine: engine)

        // 2. Load all local notes & remote note files
        let localNotes = try await loadAllLocalSnapshots(engine: engine)
        let remoteNotes = try readAllRemoteSnapshots()

        let allIDs = Set(localNotes.keys).union(remoteNotes.keys)

        for id in allIDs {
            let base = baseSnapshots[id]
            let local = localNotes[id]
            let remote = remoteNotes[id]

            guard let merged = SyncMerge.merge(base: base, local: local, remote: remote) else { continue }

            // Sync referenced blobs before writing note
            for file in merged.winner.files {
                if try syncBlob(hash: file.blobHash, blobStore: engine.blobStore) {
                    report.blobsSynced += 1
                }
            }

            if merged.changedLocally {
                try await applySnapshotLocally(merged.winner, engine: engine)
                report.pulled += 1
            }
            if merged.needsUpload {
                try writeRemoteSnapshot(merged.winner)
                report.pushed += 1
            }
            if let conflict = merged.conflictCopy {
                try await applySnapshotLocally(conflict, engine: engine)
                try writeRemoteSnapshot(conflict)
                baseSnapshots[conflict.id] = conflict
                report.conflictsCreated += 1
            }

            baseSnapshots[id] = merged.winner
        }

        // 3. Sync Tag metadata (one file per tag to avoid monolithic merge conflicts)
        try await syncTagMetadata(engine: engine)

        return report
    }

    // MARK: - Remote File I/O (NSFileCoordinator-safe)

    private func readAllRemoteSnapshots() throws -> [String: SyncNoteSnapshot] {
        var result: [String: SyncNoteSnapshot] = [:]
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: notesDir, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "md" {
            if let data = try? coordinatedRead(url: url),
               let snap = try? SyncDocumentCodec.decode(data) {
                result[snap.id] = snap
            }
        }
        return result
    }

    private func writeRemoteSnapshot(_ snapshot: SyncNoteSnapshot) throws {
        let data = try SyncDocumentCodec.encode(snapshot)
        let url = notesDir.appendingPathComponent("\(snapshot.id).md")
        try coordinatedWrite(data: data, to: url)
    }

    private func syncBlob(hash: String, blobStore: BlobStore) throws -> Bool {
        let prefix = String(hash.prefix(2))
        let remoteSub = blobsDir.appendingPathComponent(prefix, isDirectory: true)
        let remoteURL = remoteSub.appendingPathComponent(hash)
        let fm = FileManager.default

        let hasLocal = blobStore.exists(hash: hash)
        let hasRemote = fm.fileExists(atPath: remoteURL.path)

        if hasLocal && !hasRemote {
            try fm.createDirectory(at: remoteSub, withIntermediateDirectories: true)
            let bytes = try blobStore.read(hash: hash)
            try coordinatedWrite(data: bytes, to: remoteURL)
            return true
        }
        if !hasLocal && hasRemote {
            let bytes = try coordinatedRead(url: remoteURL)
            _ = try blobStore.store(bytes)
            return true
        }
        return false
    }

    private func syncVaultKeys(engine: EngramEngine) async throws {
        let localKeys = try await engine.reader.listVaultKeys()
        let fm = FileManager.default
        var localByID = Dictionary(uniqueKeysWithValues: localKeys.map { ($0.keyID, $0) })

        let remoteFiles = (try? fm.contentsOfDirectory(at: vaultDir, includingPropertiesForKeys: nil)) ?? []
        for url in remoteFiles where url.pathExtension == "json" {
            guard let data = try? coordinatedRead(url: url),
                  let remoteKey = try? JSONDecoder().decode(VaultKeyRecord.self, from: data) else { continue }
            if let existing = localByID[remoteKey.keyID] {
                if remoteKey.modifiedAt > existing.modifiedAt {
                    try await engine.writer.saveVaultKey(remoteKey)
                    localByID[remoteKey.keyID] = remoteKey
                }
            } else {
                try await engine.writer.saveVaultKey(remoteKey)
                localByID[remoteKey.keyID] = remoteKey
            }
        }

        for (_, key) in localByID {
            let url = vaultDir.appendingPathComponent("\(key.keyID).json")
            if let data = try? JSONEncoder().encode(key) {
                try? coordinatedWrite(data: data, to: url)
            }
        }
    }

    private func syncTagMetadata(engine: EngramEngine) async throws {
        let localTags = try await engine.reader.listTags()
        for tag in localTags where tag.icon != nil || tag.pinned {
            let hash = BlobStore.sha256Hex(Data(tag.path.lowercased().utf8))
            let url = tagsDir.appendingPathComponent("\(hash).json")
            if let data = try? JSONEncoder().encode(tag) {
                try? coordinatedWrite(data: data, to: url)
            }
        }
        let remoteFiles = (try? FileManager.default.contentsOfDirectory(at: tagsDir, includingPropertiesForKeys: nil)) ?? []
        for url in remoteFiles where url.pathExtension == "json" {
            if let data = try? coordinatedRead(url: url),
               let remoteTag = try? JSONDecoder().decode(TagInfo.self, from: data) {
                if let icon = remoteTag.icon {
                    try? await engine.writer.setTagIcon(path: remoteTag.path, icon: icon)
                }
                if remoteTag.pinned {
                    try? await engine.writer.setTagPinned(path: remoteTag.path, pinned: true)
                }
            }
        }
    }

    private func loadAllLocalSnapshots(engine: EngramEngine) async throws -> [String: SyncNoteSnapshot] {
        var result: [String: SyncNoteSnapshot] = [:]
        for section in [LibrarySection.notes, .archive, .trash] {
            let list = try await engine.reader.listNotes(section: section)
            for summary in list {
                if let note = try await engine.reader.fetchNote(id: summary.id) {
                    let atts = try await engine.reader.listAttachments(noteID: note.id)
                    let refs = atts.map {
                        NoteFileRef(filename: $0.filename, blobHash: $0.blobHash, mimeType: $0.mimeType, size: $0.size, width: $0.width, height: $0.height)
                    }
                    result[note.id] = SyncNoteSnapshot(
                        id: note.id,
                        title: note.title,
                        body: note.body,
                        createdAt: note.createdAt,
                        modifiedAt: note.modifiedAt,
                        pinned: note.pinned,
                        pinnedInTags: note.pinnedInTags,
                        archived: note.archived,
                        trashed: note.trashed,
                        deleted: note.deleted,
                        readOnly: note.readOnly,
                        locked: note.locked,
                        cipher: note.cipher,
                        conflictOf: note.conflictOf,
                        files: refs,
                        lastEditorDeviceID: deviceID
                    )
                }
            }
        }
        return result
    }

    private func applySnapshotLocally(_ snap: SyncNoteSnapshot, engine: EngramEngine) async throws {
        if snap.deleted {
            try await engine.writer.permanentlyDeleteNote(id: snap.id, nowMs: snap.modifiedAt)
            return
        }
        if let _ = try await engine.reader.fetchNote(id: snap.id) {
            if !snap.locked {
                _ = try await engine.writer.updateNoteBody(id: snap.id, body: snap.body, nowMs: snap.modifiedAt)
            }
            try await engine.writer.setPinned(id: snap.id, pinned: snap.pinned, nowMs: snap.modifiedAt)
            try await engine.writer.setArchived(id: snap.id, archived: snap.archived, nowMs: snap.modifiedAt)
            try await engine.writer.setTrashed(id: snap.id, trashed: snap.trashed, nowMs: snap.modifiedAt)
            try await engine.writer.setReadOnly(id: snap.id, readOnly: snap.readOnly, nowMs: snap.modifiedAt)
        } else {
            _ = try await engine.writer.createNote(id: snap.id, body: snap.body, pinned: snap.pinned, nowMs: snap.createdAt)
            if snap.archived { try await engine.writer.setArchived(id: snap.id, archived: true, nowMs: snap.modifiedAt) }
            if snap.trashed { try await engine.writer.setTrashed(id: snap.id, trashed: true, nowMs: snap.modifiedAt) }
            if snap.readOnly { try await engine.writer.setReadOnly(id: snap.id, readOnly: true, nowMs: snap.modifiedAt) }
        }
    }

    private func coordinatedRead(url: URL) throws -> Data {
        #if os(macOS) || os(iOS)
        var coordinatorError: NSError?
        var readResult: Result<Data, Error>?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { targetURL in
            readResult = Result { try Data(contentsOf: targetURL) }
        }
        if let readResult {
            return try readResult.get()
        }
        #endif
        return try Data(contentsOf: url)
    }

    private func coordinatedWrite(data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(macOS) || os(iOS)
        var coordinatorError: NSError?
        var writeResult: Result<Void, Error>?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinatorError) { targetURL in
            writeResult = Result { try data.write(to: targetURL, options: [.atomic]) }
        }
        if let writeResult, case .success = writeResult {
            return
        }
        #endif
        try data.write(to: url, options: [.atomic])
    }
}
