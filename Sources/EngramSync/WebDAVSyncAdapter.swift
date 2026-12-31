import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import EngramCore

public struct WebDAVSyncConfig: Codable, Sendable, Equatable {
    public var serverURL: String
    public var username: String
    public var password: String
    /// Optional client-side end-to-end encryption passphrase (PBKDF2-HMAC-SHA512 + ChaCha20-Poly1305).
    /// When non-empty, all uploaded notes, tags, and blobs are sealed before leaving the device.
    public var encryptionPassphrase: String?

    public init(
        serverURL: String,
        username: String = "",
        password: String = "",
        encryptionPassphrase: String? = nil
    ) {
        self.serverURL = serverURL
        self.username = username
        self.password = password
        self.encryptionPassphrase = encryptionPassphrase
    }
}

public struct WebDAVSyncReport: Sendable, Equatable {
    public var pulled: Int = 0
    public var pushed: Int = 0
    public var conflictsCreated: Int = 0
    public var blobsSynced: Int = 0

    public init(pulled: Int = 0, pushed: Int = 0, conflictsCreated: Int = 0, blobsSynced: Int = 0) {
        self.pulled = pulled
        self.pushed = pushed
        self.conflictsCreated = conflictsCreated
        self.blobsSynced = blobsSynced
    }
}

public protocol WebDAVHTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public struct URLSessionWebDAVHTTPClient: WebDAVHTTPClient {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                continuation.resume(returning: (data ?? Data(), status))
            }
            task.resume()
        }
    }
}

/// Universal cross-platform WebDAV sync adapter (Nextcloud, OwnCloud, Synology, Fastmail, Caddy, rclone)
/// with optional client-side E2EE (PBKDF2-HMAC-SHA512 + ChaCha20-Poly1305) and deterministic 3-way merge.
public actor WebDAVSyncAdapter {
    public static let remoteName = "webdav"

    private struct RemoteManifest: Codable {
        var version: Int = 1
        var encrypted: Bool
        var saltBase64: String?
        var iterations: UInt32?
        var verifierBase64: String?
    }

    public var config: WebDAVSyncConfig
    private let http: WebDAVHTTPClient
    private let deviceID: String
    private let kdfIterations: UInt32

    public init(
        config: WebDAVSyncConfig,
        http: WebDAVHTTPClient = URLSessionWebDAVHTTPClient(),
        deviceID: String = "engram-webdav",
        kdfIterations: UInt32 = VaultCrypto.defaultIterations
    ) {
        self.config = config
        self.http = http
        self.deviceID = deviceID
        self.kdfIterations = kdfIterations
    }

    public func sync(engine: EngramEngine) async throws -> WebDAVSyncReport {
        let baseURL = try normalizedBaseURL()
        var report = WebDAVSyncReport()

        // Ensure remote directories exist (`MKCOL` returns 201 or 405 if already exists)
        try await ensureCollection(baseURL)
        let notesDir = baseURL.appendingPathComponent("notes", isDirectory: true)
        let blobsDir = baseURL.appendingPathComponent("blobs", isDirectory: true)
        try await ensureCollection(notesDir)
        try await ensureCollection(blobsDir)

        // Resolve optional E2EE key via remote manifest (`engram-manifest.json`)
        let e2eeKey = try await resolveOrCreateE2EEKey(baseURL: baseURL)

        // Load persisted base snapshots from SQLite `sync_base`
        let baseMetaMap = (try? await engine.reader.fetchAllSyncBaseMetadata(remote: Self.remoteName, entityKind: "note")) ?? [:]
        var baseSnapshots: [String: SyncNoteSnapshot] = [:]
        for (nid, json) in baseMetaMap {
            if let d = json.data(using: .utf8),
               let snap = try? JSONDecoder().decode(SyncNoteSnapshot.self, from: d) {
                baseSnapshots[nid] = snap
            }
        }

        // List remote note files via PROPFIND Depth: 1
        let remoteNoteFilenames = try await listCollectionFiles(notesDir)
        var remoteSnapshots: [String: SyncNoteSnapshot] = [:]
        for filename in remoteNoteFilenames where filename.hasSuffix(".json") || filename.hasSuffix(".enc") {
            let fileURL = notesDir.appendingPathComponent(filename)
            if let raw = try await getBytes(fileURL),
               let plain = try unsealIfNeeded(raw, key: e2eeKey),
               let snap = try? JSONDecoder().decode(SyncNoteSnapshot.self, from: plain) {
                remoteSnapshots[snap.id] = snap
            }
        }

        // Gather local notes
        var localSnapshots: [String: SyncNoteSnapshot] = [:]
        for section in [LibrarySection.notes, .archive, .trash] {
            let summaries = try await engine.reader.listNotes(section: section)
            for s in summaries where localSnapshots[s.id] == nil {
                guard let n = try await engine.reader.fetchNote(id: s.id) else { continue }
                let meta = try? await engine.reader.fetchSyncMetadata(noteID: n.id)
                localSnapshots[n.id] = SyncNoteSnapshot(
                    id: n.id, title: n.title, body: n.body,
                    createdAt: n.createdAt, modifiedAt: n.modifiedAt,
                    pinned: n.pinned, pinnedInTags: n.pinnedInTags,
                    archived: n.archived, trashed: n.trashed,
                    deleted: n.deleted, readOnly: n.readOnly,
                    locked: n.locked, cipher: n.cipher, keyID: meta?.keyID,
                    conflictOf: n.conflictOf, fieldVersions: meta?.fieldVersions ?? [:],
                    lastEditorDeviceID: deviceID
                )
            }
        }

        let allIDs = Set(localSnapshots.keys).union(remoteSnapshots.keys)
        var changedIDs = Set<String>()

        for id in allIDs {
            let local = localSnapshots[id]
            let remote = remoteSnapshots[id]
            let base = baseSnapshots[id]

            guard let result = SyncMerge.merge(base: base, local: local, remote: remote) else { continue }

            if result.changedLocally {
                let w = result.winner
                try await engine.writer.applyRemoteNoteState(
                    id: w.id, title: w.title, body: w.body,
                    createdAt: w.createdAt, modifiedAt: w.modifiedAt,
                    pinned: w.pinned, pinnedInTags: w.pinnedInTags,
                    archived: w.archived, trashed: w.trashed,
                    deleted: w.deleted, readOnly: w.readOnly,
                    locked: w.locked, cipher: w.cipher, keyID: w.keyID,
                    conflictOf: w.conflictOf, fieldVersions: w.fieldVersions
                )
                changedIDs.insert(w.id)
                report.pulled += 1
            }

            if result.needsUpload {
                try await uploadNote(result.winner, to: notesDir, key: e2eeKey)
                report.pushed += 1
            }

            if let conflict = result.conflictCopy {
                try await engine.writer.applyRemoteNoteState(
                    id: conflict.id, title: conflict.title, body: conflict.body,
                    createdAt: conflict.createdAt, modifiedAt: conflict.modifiedAt,
                    pinned: conflict.pinned, pinnedInTags: conflict.pinnedInTags,
                    archived: conflict.archived, trashed: conflict.trashed,
                    deleted: conflict.deleted, readOnly: conflict.readOnly,
                    locked: conflict.locked, cipher: conflict.cipher, keyID: conflict.keyID,
                    conflictOf: conflict.conflictOf, fieldVersions: conflict.fieldVersions
                )
                try await uploadNote(conflict, to: notesDir, key: e2eeKey)
                changedIDs.insert(conflict.id)
                report.conflictsCreated += 1
                report.pushed += 1
            }

            if let baseData = try? JSONEncoder().encode(result.winner),
               let baseJSON = String(data: baseData, encoding: .utf8) {
                try? await engine.writer.saveSyncBaseMetadata(
                    remote: Self.remoteName, entityKind: "note", entityID: id, baseMeta: baseJSON
                )
            }
        }

        // Sync vault keys (`vault_keys.json` / `.enc`)
        try await syncVaultKeys(engine: engine, baseURL: baseURL, key: e2eeKey)

        // Sync attachments / blobs bidirectionally
        let remoteBlobs = Set(try await listCollectionFiles(blobsDir))
        let localHashes = (try? await engine.reader.allReferencedBlobHashes()) ?? []
        let encryptedHashes = Set((try? await engine.reader.listEncryptedBlobHashes()) ?? [])
        for hash in localHashes.union(encryptedHashes) {
            let name = e2eeKey != nil ? "\(hash).enc" : hash
            if !remoteBlobs.contains(name), let raw = try? engine.blobStore.read(hash: hash) {
                let payload = try sealIfNeeded(raw, key: e2eeKey)
                try await putBytes(payload, to: blobsDir.appendingPathComponent(name))
                report.blobsSynced += 1
            }
        }
        for file in remoteBlobs {
            let cleanHash = file.hasSuffix(".enc") ? String(file.dropLast(4)) : file
            guard cleanHash.count == 64, !engine.blobStore.exists(hash: cleanHash) else { continue }
            if let raw = try await getBytes(blobsDir.appendingPathComponent(file)),
               let plain = try unsealIfNeeded(raw, key: e2eeKey),
               BlobStore.sha256Hex(plain).lowercased() == cleanHash.lowercased() {
                _ = try? engine.blobStore.store(plain)
                report.blobsSynced += 1
            }
        }

        if !changedIDs.isEmpty {
            engine.emit(.notesChanged(changedIDs))
            engine.emit(.tagsChanged)
        }

        return report
    }

    // MARK: - E2EE Key Verification

    private func resolveOrCreateE2EEKey(baseURL: URL) async throws -> SymmetricKey? {
        let passphrase = config.encryptionPassphrase?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let manifestURL = baseURL.appendingPathComponent("engram-manifest.json")

        if let existingData = try await getBytes(manifestURL),
           let manifest = try? JSONDecoder().decode(RemoteManifest.self, from: existingData) {
            if manifest.encrypted {
                guard !passphrase.isEmpty else {
                    throw EngramError.syncError("This WebDAV sync folder is end-to-end encrypted. Enter your Sync Encryption Passphrase.")
                }
                guard let saltB64 = manifest.saltBase64, let salt = Data(base64Encoded: saltB64),
                      let verB64 = manifest.verifierBase64, let verifier = Data(base64Encoded: verB64) else {
                    throw EngramError.syncError("Corrupt WebDAV encryption manifest.")
                }
                let key = try VaultCrypto.deriveKEK(
                    password: passphrase,
                    salt: salt,
                    iterations: manifest.iterations ?? VaultCrypto.defaultIterations
                )
                guard let opened = try? VaultCrypto.openBytes(verifier, using: key),
                      opened == Data("engram-webdav-e2ee-v1".utf8) else {
                    throw EngramError.invalidPassword
                }
                return key
            } else {
                return nil
            }
        }

        // First-time initialization of remote manifest
        if !passphrase.isEmpty {
            let salt = VaultCrypto.randomBytes(32)
            let key = try VaultCrypto.deriveKEK(password: passphrase, salt: salt, iterations: kdfIterations)
            let verifier = try VaultCrypto.sealBytes(Data("engram-webdav-e2ee-v1".utf8), using: key)
            let manifest = RemoteManifest(
                version: 1,
                encrypted: true,
                saltBase64: salt.base64EncodedString(),
                iterations: kdfIterations,
                verifierBase64: verifier.base64EncodedString()
            )
            let data = try JSONEncoder().encode(manifest)
            try await putBytes(data, to: manifestURL)
            return key
        } else {
            let manifest = RemoteManifest(version: 1, encrypted: false)
            let data = try JSONEncoder().encode(manifest)
            try await putBytes(data, to: manifestURL)
            return nil
        }
    }

    private func syncVaultKeys(engine: EngramEngine, baseURL: URL, key: SymmetricKey?) async throws {
        let name = key != nil ? "vault_keys.enc" : "vault_keys.json"
        let url = baseURL.appendingPathComponent(name)
        var merged: [String: VaultKeyRecord] = [:]

        if let raw = try await getBytes(url),
           let plain = try unsealIfNeeded(raw, key: key),
           let remoteKeys = try? JSONDecoder().decode([VaultKeyRecord].self, from: plain) {
            for rk in remoteKeys { merged[rk.keyID] = rk }
        }
        let localKeys = (try? await engine.reader.listVaultKeys()) ?? []
        for lk in localKeys {
            if let existing = merged[lk.keyID] {
                if lk.modifiedAt >= existing.modifiedAt { merged[lk.keyID] = lk }
            } else {
                merged[lk.keyID] = lk
            }
        }

        for rec in merged.values {
            try? await engine.writer.saveVaultKey(rec)
        }
        if !merged.isEmpty {
            let encoded = try JSONEncoder().encode(Array(merged.values))
            try await putBytes(try sealIfNeeded(encoded, key: key), to: url)
        }
    }

    private func uploadNote(_ snap: SyncNoteSnapshot, to notesDir: URL, key: SymmetricKey?) async throws {
        let ext = key != nil ? "enc" : "json"
        let data = try JSONEncoder().encode(snap)
        let payload = try sealIfNeeded(data, key: key)
        try await putBytes(payload, to: notesDir.appendingPathComponent("\(snap.id).\(ext)"))
    }

    private func sealIfNeeded(_ data: Data, key: SymmetricKey?) throws -> Data {
        guard let key else { return data }
        return try VaultCrypto.sealBytes(data, using: key)
    }

    private func unsealIfNeeded(_ data: Data, key: SymmetricKey?) throws -> Data? {
        guard let key else { return data }
        return try? VaultCrypto.openBytes(data, using: key)
    }

    // MARK: - WebDAV HTTP Primitives

    private func normalizedBaseURL() throws -> URL {
        var trimmed = config.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw EngramError.syncError("WebDAV Server URL is required.")
        }
        if !trimmed.hasSuffix("/") { trimmed += "/" }
        guard let url = URL(string: trimmed) else {
            throw EngramError.syncError("Invalid WebDAV Server URL: \(trimmed)")
        }
        return url
    }

    private func makeRequest(_ url: URL, method: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        if !config.username.isEmpty || !config.password.isEmpty {
            let creds = "\(config.username):\(config.password)"
            let b64 = Data(creds.utf8).base64EncodedString()
            req.setValue("Basic \(b64)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private func ensureCollection(_ url: URL) async throws {
        let req = makeRequest(url, method: "MKCOL")
        let (_, status) = try await http.send(req)
        // 201 Created, 405 Method Not Allowed / 301 / 200 already exists
        if status == 401 || status == 403 {
            throw EngramError.syncError("WebDAV authentication failed (HTTP \(status)).")
        }
        if status >= 500 || status == 0 {
            throw EngramError.syncError("WebDAV server unreachable (HTTP \(status)).")
        }
    }

    private func getBytes(_ url: URL) async throws -> Data? {
        let req = makeRequest(url, method: "GET")
        let (data, status) = try await http.send(req)
        if status == 404 { return nil }
        guard (200..<300).contains(status) else {
            throw EngramError.syncError("WebDAV GET failed (HTTP \(status)) for \(url.lastPathComponent)")
        }
        return data
    }

    private func putBytes(_ data: Data, to url: URL) async throws {
        var req = makeRequest(url, method: "PUT")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        let (_, status) = try await http.send(req)
        guard (200..<300).contains(status) else {
            throw EngramError.syncError("WebDAV PUT failed (HTTP \(status)) for \(url.lastPathComponent)")
        }
    }

    private func listCollectionFiles(_ dirURL: URL) async throws -> [String] {
        var req = makeRequest(dirURL, method: "PROPFIND")
        req.setValue("1", forHTTPHeaderField: "Depth")
        req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>
        """.utf8)
        let (data, status) = try await http.send(req)
        if status == 404 { return [] }
        guard (200..<300).contains(status) else {
            throw EngramError.syncError("WebDAV PROPFIND failed (HTTP \(status)).")
        }
        guard let xml = String(data: data, encoding: .utf8) else { return [] }
        return Self.parseWebDAVHrefs(xml: xml, collectionPath: dirURL.path)
    }

    /// Parses `<href>` / `<d:href>` / `<D:href>` entries from a WebDAV `PROPFIND` XML multistatus response.
    public static func parseWebDAVHrefs(xml: String, collectionPath: String) -> [String] {
        let pattern = "<(?:[A-Za-z0-9_\\-]+:)?href[^>]*>([^<]+)</(?:[A-Za-z0-9_\\-]+:)?href>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let ns = xml as NSString
        let normCol = collectionPath.hasSuffix("/") ? collectionPath : collectionPath + "/"
        var names: [String] = []
        var seen = Set<String>()

        for match in regex.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
            let rawHref = ns.substring(with: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let decoded = rawHref.removingPercentEncoding ?? rawHref
            let pathOnly = URL(string: decoded)?.path ?? decoded
            if pathOnly.hasSuffix("/") || pathOnly == collectionPath || pathOnly == normCol {
                continue
            }
            let fileName = (pathOnly as NSString).lastPathComponent
            if !fileName.isEmpty && seen.insert(fileName).inserted {
                names.append(fileName)
            }
        }
        return names
    }
}
