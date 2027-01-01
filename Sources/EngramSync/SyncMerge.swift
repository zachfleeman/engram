import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
import EngramCore

/// Stable, unique per-installation device identifier persisted in `<dataDirectory>/sync_device_id.txt`.
/// Gives every Mac, iPhone, iPad, and Linux installation its own identity for deterministic conflict
/// resolution and same-device echo suppression.
public enum SyncDeviceIdentity {
    private static let filename = "sync_device_id.txt"

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: String] = [:]

        func get(_ key: String) -> String? {
            lock.withLock { map[key] }
        }

        func set(_ value: String, for key: String) {
            lock.withLock { map[key] = value }
        }
    }

    private static let cache = Cache()

    public static let genericDeviceIDs: Set<String> = [
        "", "local", "icloud", "linux-engram", "linux-engram-cli", "engram-webdav"
    ]

    public static func isUniqueDeviceID(_ id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !genericDeviceIDs.contains(trimmed)
    }

    public static func deviceID(in dataDirectory: URL) -> String {
        let key = dataDirectory.standardizedFileURL.path
        if let cached = cache.get(key) {
            return cached
        }
        let fileURL = dataDirectory.appendingPathComponent(filename)
        if let raw = try? String(contentsOf: fileURL, encoding: .utf8) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if isUniqueDeviceID(trimmed) {
                cache.set(trimmed, for: key)
                return trimmed
            }
        }
        #if os(macOS)
        let prefix = "macos"
        #elseif os(iOS)
        let prefix = "ios"
        #elseif os(Linux)
        let prefix = "linux"
        #else
        let prefix = "engram"
        #endif
        let fresh = "\(prefix)-\(UUID().uuidString.lowercased())"
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try? Data("\(fresh)\n".utf8).write(to: fileURL, options: [.atomic])
        cache.set(fresh, for: key)
        return fresh
    }
}

/// Canonical, transport-independent note snapshot used by the pure 3-way merge engine,
/// Native CloudKit (`CKSyncEngine`), and iCloud Drive / Local Folder sync.
public struct SyncNoteSnapshot: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var body: String
    public var createdAt: Int64
    public var modifiedAt: Int64
    public var pinned: Bool
    public var pinnedInTags: [String]
    public var archived: Bool
    public var trashed: Bool
    public var deleted: Bool
    public var readOnly: Bool
    public var locked: Bool
    public var cipher: Data?
    public var keyID: String?
    public var conflictOf: String?
    public var files: [NoteFileRef]
    public var fieldVersions: [String: Int64]
    public var lastEditorDeviceID: String

    public init(
        id: String,
        title: String = "",
        body: String = "",
        createdAt: Int64 = Note.nowMs(),
        modifiedAt: Int64 = Note.nowMs(),
        pinned: Bool = false,
        pinnedInTags: [String] = [],
        archived: Bool = false,
        trashed: Bool = false,
        deleted: Bool = false,
        readOnly: Bool = false,
        locked: Bool = false,
        cipher: Data? = nil,
        keyID: String? = nil,
        conflictOf: String? = nil,
        files: [NoteFileRef] = [],
        fieldVersions: [String: Int64] = [:],
        lastEditorDeviceID: String = "local"
    ) {
        self.id = id
        self.title = title
        self.body = SyncDocumentCodec.canonicalizeLineEndings(body)
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.pinned = pinned
        self.pinnedInTags = pinnedInTags
        self.archived = archived
        self.trashed = trashed
        self.deleted = deleted
        self.readOnly = readOnly
        self.locked = locked
        self.cipher = cipher
        self.keyID = keyID
        self.conflictOf = conflictOf
        self.files = files
        self.fieldVersions = fieldVersions
        self.lastEditorDeviceID = lastEditorDeviceID
    }

    public func contentHash() -> String {
        var data = Data()
        if locked, let cipher {
            data.append(Data("L:".utf8))
            data.append(cipher)
            data.append(Data((keyID ?? "").utf8))
        } else {
            data.append(Data("P:".utf8))
            data.append(Data(SyncDocumentCodec.canonicalizeLineEndings(body).utf8))
        }
        for f in files.sorted(by: { $0.filename < $1.filename }) {
            data.append(Data("|\(f.filename):\(f.blobHash)".utf8))
        }
        return BlobStore.sha256Hex(data)
    }
}

/// Pure, deterministic, I/O-free 3-way merge engine shared by CloudKit and Folder sync.
public enum SyncMerge {
    public struct MergeResult: Sendable, Equatable {
        public var winner: SyncNoteSnapshot
        public var conflictCopy: SyncNoteSnapshot?
        public var changedLocally: Bool
        public var needsUpload: Bool
    }

    /// Deterministically merges `base`, `local`, and `remote` without I/O, wall clocks, or random UUIDs.
    public static func merge(
        base: SyncNoteSnapshot?,
        local: SyncNoteSnapshot?,
        remote: SyncNoteSnapshot?,
        nowMs: Int64 = Note.nowMs()
    ) -> MergeResult? {
        switch (local, remote) {
        case (nil, nil):
            return nil

        case let (l?, nil):
            // Exists only locally -> upload (unless already deleted)
            return MergeResult(winner: l, conflictCopy: nil, changedLocally: false, needsUpload: !l.deleted)

        case let (nil, r?):
            // Exists only remotely -> pull locally
            return MergeResult(winner: r, conflictCopy: nil, changedLocally: true, needsUpload: false)

        case let (l?, r?):
            return mergeBoth(base: base, local: l, remote: r, nowMs: nowMs)
        }
    }

    private static func mergeBoth(
        base: SyncNoteSnapshot?,
        local: SyncNoteSnapshot,
        remote: SyncNoteSnapshot,
        nowMs: Int64
    ) -> MergeResult {
        let baseHash = base?.contentHash()
        let localHash = local.contentHash()
        let remoteHash = remote.contentHash()

        let localBodyChanged = (baseHash == nil) || (localHash != baseHash)
        let remoteBodyChanged = (baseHash == nil) || (remoteHash != baseHash)

        // 1. Delete vs Edit rule: Edit always beats Delete!
        if local.deleted && !remote.deleted {
            if remoteBodyChanged {
                // Remote edited after base -> resurrect remote
                return MergeResult(winner: remote, conflictCopy: nil, changedLocally: true, needsUpload: false)
            }
            return MergeResult(winner: local, conflictCopy: nil, changedLocally: false, needsUpload: true)
        }
        if remote.deleted && !local.deleted {
            if localBodyChanged {
                // Local edited after base -> resurrect local
                return MergeResult(winner: local, conflictCopy: nil, changedLocally: false, needsUpload: true)
            }
            return MergeResult(winner: remote, conflictCopy: nil, changedLocally: true, needsUpload: false)
        }
        if local.deleted && remote.deleted {
            return MergeResult(winner: local, conflictCopy: nil, changedLocally: false, needsUpload: false)
        }

        // 2. Security rule: Locking beats a stale plaintext edit!
        if local.locked && !remote.locked && !remoteBodyChanged {
            return MergeResult(winner: mergeFlags(winner: local, other: remote), conflictCopy: nil, changedLocally: false, needsUpload: true)
        }
        if remote.locked && !local.locked && !localBodyChanged {
            return MergeResult(winner: mergeFlags(winner: remote, other: local), conflictCopy: nil, changedLocally: true, needsUpload: false)
        }

        // 3. Same content hash -> merge metadata flags conflict-free!
        if localHash == remoteHash {
            let merged = mergeFlags(winner: local, other: remote)
            let localChanged = merged != local
            let needsUp = merged != remote
            return MergeResult(winner: merged, conflictCopy: nil, changedLocally: localChanged, needsUpload: needsUp)
        }

        // 4. Only one side changed content -> take that side cleanly and merge metadata flags!
        if localBodyChanged && !remoteBodyChanged {
            let merged = mergeFlags(winner: local, other: remote)
            return MergeResult(winner: merged, conflictCopy: nil, changedLocally: merged != local, needsUpload: true)
        }
        if remoteBodyChanged && !localBodyChanged {
            let merged = mergeFlags(winner: remote, other: local)
            return MergeResult(winner: merged, conflictCopy: nil, changedLocally: true, needsUpload: merged != remote)
        }

        // 4b. Same-device causality guard: a single unique installation cannot simultaneously
        // conflict with itself. If both snapshots carry the exact same unique deviceID (for example,
        // a delayed CloudKit self-echo, out-of-order `.serverRecordChanged`, or stale retry after
        // an app restart), advance cleanly to the newer revision without spawning a conflict copy.
        if local.lastEditorDeviceID == remote.lastEditorDeviceID,
           SyncDeviceIdentity.isUniqueDeviceID(local.lastEditorDeviceID) {
            let localWins = isLocalWinner(local: local, remote: remote)
            let rawWinner = localWins ? local : remote
            let loser = localWins ? remote : local
            let merged = mergeFlags(winner: rawWinner, other: loser)
            return MergeResult(
                winner: merged,
                conflictCopy: nil,
                changedLocally: merged != local,
                needsUpload: merged != remote
            )
        }

        // 5. True simultaneous content conflict -> deterministic winner + deterministic Conflict Copy ID!
        let localWins = isLocalWinner(local: local, remote: remote)
        let rawWinner = localWins ? local : remote
        let loser = localWins ? remote : local

        let mergedWinner = mergeFlags(winner: rawWinner, other: loser)
        let conflictID = deterministicConflictID(originalID: local.id, losingContentHash: loser.contentHash())
        let conflictBody: String
        if loser.locked {
            conflictBody = ""
        } else {
            conflictBody = loser.body
        }
        let conflictCopy = SyncNoteSnapshot(
            id: conflictID,
            title: loser.title.isEmpty ? "Conflict Copy" : "\(loser.title) (conflict copy)",
            body: conflictBody,
            createdAt: loser.createdAt,
            modifiedAt: max(loser.modifiedAt, nowMs),
            pinned: false,
            pinnedInTags: [],
            archived: false,
            trashed: false,
            deleted: false,
            readOnly: loser.readOnly,
            locked: loser.locked,
            cipher: loser.cipher,
            keyID: loser.keyID,
            conflictOf: local.id,
            files: loser.files,
            fieldVersions: ["body": 1],
            lastEditorDeviceID: loser.lastEditorDeviceID
        )

        return MergeResult(
            winner: mergedWinner,
            conflictCopy: conflictCopy,
            changedLocally: true,
            needsUpload: true
        )
    }

    private static func isLocalWinner(local: SyncNoteSnapshot, remote: SyncNoteSnapshot) -> Bool {
        let lv = local.fieldVersions["body"] ?? 0
        let rv = remote.fieldVersions["body"] ?? 0
        if lv != rv { return lv > rv }
        if local.modifiedAt != remote.modifiedAt { return local.modifiedAt > remote.modifiedAt }
        return local.lastEditorDeviceID >= remote.lastEditorDeviceID
    }

    private static func mergeFlags(winner: SyncNoteSnapshot, other: SyncNoteSnapshot) -> SyncNoteSnapshot {
        var out = winner
        func pickBool(_ key: String, _ a: Bool, _ b: Bool) -> (Bool, Int64) {
            let va = winner.fieldVersions[key] ?? 0
            let vb = other.fieldVersions[key] ?? 0
            if vb > va { return (b, vb) }
            if va > vb { return (a, va) }
            return (other.modifiedAt > winner.modifiedAt ? b : a, max(va, vb))
        }

        let (p, pv) = pickBool("pinned", winner.pinned, other.pinned)
        let (a, av) = pickBool("archived", winner.archived, other.archived)
        let (t, tv) = pickBool("trashed", winner.trashed, other.trashed)
        let (r, rv) = pickBool("read_only", winner.readOnly, other.readOnly)

        out.pinned = p
        out.archived = a
        out.trashed = t
        out.readOnly = r
        out.pinnedInTags = Array(Set(winner.pinnedInTags).union(other.pinnedInTags)).sorted()
        out.modifiedAt = max(winner.modifiedAt, other.modifiedAt)
        if pv > 0 || winner.fieldVersions["pinned"] != nil { out.fieldVersions["pinned"] = pv }
        if av > 0 || winner.fieldVersions["archived"] != nil { out.fieldVersions["archived"] = av }
        if tv > 0 || winner.fieldVersions["trashed"] != nil { out.fieldVersions["trashed"] = tv }
        if rv > 0 || winner.fieldVersions["read_only"] != nil { out.fieldVersions["read_only"] = rv }
        return out
    }

    /// Deterministic conflict ID derived from `(originalID, losingContentHash)` so two devices
    /// resolving the same divergence never spawn duplicate conflict copies.
    public static func deterministicConflictID(originalID: String, losingContentHash: String) -> String {
        let digest = BlobStore.sha256Hex(Data("conflict:\(originalID):\(losingContentHash)".utf8))
        let h = Array(digest)
        let p1 = String(h[0..<8])
        let p2 = String(h[8..<12])
        let p3 = "5" + String(h[13..<16])
        let p4 = "a" + String(h[17..<20])
        let p5 = String(h[20..<32])
        return "\(p1)-\(p2)-\(p3)-\(p4)-\(p5)"
    }
}

/// Human-readable Markdown + JSON-front-matter codec for Folder / iCloud Drive sync files.
public enum SyncDocumentCodec {
    private struct Header: Codable {
        var engram: Int = 3
        var id: String
        var title: String
        var createdAt: Int64
        var modifiedAt: Int64
        var pinned: Bool
        var pinnedInTags: [String]
        var archived: Bool
        var trashed: Bool
        var deleted: Bool
        var readOnly: Bool
        var locked: Bool
        var cipherBase64: String?
        var keyID: String?
        var conflictOf: String?
        var files: [NoteFileRef]
        var fieldVersions: [String: Int64]
        var deviceID: String
    }

    public static func canonicalizeLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    public static func encode(_ snapshot: SyncNoteSnapshot) throws -> Data {
        let header = Header(
            id: snapshot.id,
            title: snapshot.title,
            createdAt: snapshot.createdAt,
            modifiedAt: snapshot.modifiedAt,
            pinned: snapshot.pinned,
            pinnedInTags: snapshot.pinnedInTags,
            archived: snapshot.archived,
            trashed: snapshot.trashed,
            deleted: snapshot.deleted,
            readOnly: snapshot.readOnly,
            locked: snapshot.locked,
            cipherBase64: snapshot.cipher?.base64EncodedString(),
            keyID: snapshot.keyID,
            conflictOf: snapshot.conflictOf,
            files: snapshot.files,
            fieldVersions: snapshot.fieldVersions,
            deviceID: snapshot.lastEditorDeviceID
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let headerJSON = String(decoding: try encoder.encode(header), as: UTF8.self)
        let body = snapshot.locked ? "" : canonicalizeLineEndings(snapshot.body)
        let full = "---\n\(headerJSON)\n---\n\(body)"
        return Data(full.utf8)
    }

    public static func decode(_ data: Data) throws -> SyncNoteSnapshot {
        let text = canonicalizeLineEndings(String(decoding: data, as: UTF8.self))
        guard text.hasPrefix("---\n") else {
            throw EngramError.syncError("Missing Engram sync front matter")
        }
        let afterOpen = text.index(text.startIndex, offsetBy: 4)
        guard let closeRange = text.range(of: "\n---\n", range: afterOpen..<text.endIndex) else {
            throw EngramError.syncError("Unterminated Engram sync front matter")
        }
        let jsonStr = String(text[afterOpen..<closeRange.lowerBound])
        let body = String(text[closeRange.upperBound...])
        let header = try JSONDecoder().decode(Header.self, from: Data(jsonStr.utf8))
        return SyncNoteSnapshot(
            id: header.id,
            title: header.title,
            body: body,
            createdAt: header.createdAt,
            modifiedAt: header.modifiedAt,
            pinned: header.pinned,
            pinnedInTags: header.pinnedInTags,
            archived: header.archived,
            trashed: header.trashed,
            deleted: header.deleted,
            readOnly: header.readOnly,
            locked: header.locked,
            cipher: header.cipherBase64.flatMap { Data(base64Encoded: $0) },
            keyID: header.keyID,
            conflictOf: header.conflictOf,
            files: header.files,
            fieldVersions: header.fieldVersions,
            lastEditorDeviceID: header.deviceID
        )
    }
}
