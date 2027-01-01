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
    /// Must be explicitly `true` to allow non-TLS `http://` for non-loopback hosts.
    public var allowInsecureHTTP: Bool

    public init(
        serverURL: String,
        username: String = "",
        password: String = "",
        encryptionPassphrase: String? = nil,
        allowInsecureHTTP: Bool = false
    ) {
        self.serverURL = serverURL
        self.username = username
        self.password = password
        self.encryptionPassphrase = encryptionPassphrase
        self.allowInsecureHTTP = allowInsecureHTTP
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
/// with anti-downgrade E2EE v2 (PBKDF2-HMAC-SHA512 + HKDF domain-separated subkeys + ChaCha20-Poly1305 AAD
/// + HMAC-obfuscated blob names) and deterministic 3-way merge.
public actor WebDAVSyncAdapter {
    public static let remoteName = "webdav"

    private struct RemoteManifest: Codable {
        var version: Int = 2
        var encrypted: Bool
        var saltBase64: String?
        var iterations: UInt32?
        var verifierBase64: String?
    }

    private struct LocalPin: Codable {
        var version: Int
        var encrypted: Bool
        var saltBase64: String?
        var iterations: UInt32?
    }

    private struct E2EEContext {
        let version: Int
        let masterKey: SymmetricKey
        let notesKey: SymmetricKey
        let blobsKey: SymmetricKey
        let vaultKeysKey: SymmetricKey
        let blobNameKey: SymmetricKey

        init(version: Int, masterKey: SymmetricKey) {
            self.version = version
            self.masterKey = masterKey
            if version >= 2 {
                self.notesKey = VaultCrypto.deriveSubkey(from: masterKey, info: "webdav-v2-notes")
                self.blobsKey = VaultCrypto.deriveSubkey(from: masterKey, info: "webdav-v2-blobs")
                self.vaultKeysKey = VaultCrypto.deriveSubkey(from: masterKey, info: "webdav-v2-vaultkeys")
                self.blobNameKey = VaultCrypto.deriveSubkey(from: masterKey, info: "webdav-v2-blobnames")
            } else {
                self.notesKey = masterKey
                self.blobsKey = masterKey
                self.vaultKeysKey = masterKey
                self.blobNameKey = masterKey
            }
        }
    }

    public var config: WebDAVSyncConfig
    private let http: WebDAVHTTPClient
    private let explicitDeviceID: String?
    private let kdfIterations: UInt32

    public init(
        config: WebDAVSyncConfig,
        http: WebDAVHTTPClient = URLSessionWebDAVHTTPClient(),
        deviceID: String? = nil,
        kdfIterations: UInt32 = VaultCrypto.defaultIterations
    ) {
        self.config = config
        self.http = http
        self.explicitDeviceID = deviceID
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

        // Resolve and enforce pinned E2EE context via remote manifest (`engram-manifest.json`)
        let e2ee = try await resolveOrCreateE2EEContext(baseURL: baseURL, engine: engine)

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
        let expectedExt = e2ee != nil ? ".enc" : ".json"
        var remoteSnapshots: [String: SyncNoteSnapshot] = [:]
        for filename in remoteNoteFilenames where filename.hasSuffix(expectedExt) {
            let expectedID = String(filename.dropLast(expectedExt.count))
            guard VaultCrypto.isValidSyncIdentifier(expectedID) else { continue }
            let fileURL = notesDir.appendingPathComponent(filename)
            guard let raw = try await getBytes(fileURL) else { continue }
            let plain = try unsealNote(raw, noteID: expectedID, ctx: e2ee)
            let snap = try JSONDecoder().decode(SyncNoteSnapshot.self, from: plain)
            // Enforce strict filename <-> note ID binding to prevent ciphertext swapping / replay
            guard snap.id == expectedID, VaultCrypto.isValidSyncIdentifier(snap.id) else {
                throw EngramError.syncError("WebDAV integrity check failed: note ID mismatch for \(filename).")
            }
            remoteSnapshots[snap.id] = snap
        }

        let effectiveDeviceID: String = {
            if let explicitDeviceID, !explicitDeviceID.isEmpty { return explicitDeviceID }
            return SyncDeviceIdentity.deviceID(in: engine.dataDirectory)
        }()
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
                    lastEditorDeviceID: effectiveDeviceID
                )
            }
        }

        let allIDs = Set(localSnapshots.keys).union(remoteSnapshots.keys)
        var changedIDs = Set<String>()

        for id in allIDs where VaultCrypto.isValidSyncIdentifier(id) {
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
                try await uploadNote(result.winner, to: notesDir, ctx: e2ee)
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
                try await uploadNote(conflict, to: notesDir, ctx: e2ee)
                changedIDs.insert(conflict.id)
                report.conflictsCreated += 1
                report.pushed += 1
            }

            // Never store plaintext body in sync_base for locked notes
            var baseToSave = result.winner
            if baseToSave.locked { baseToSave.body = "" }
            if let baseData = try? JSONEncoder().encode(baseToSave),
               let baseJSON = String(data: baseData, encoding: .utf8) {
                try? await engine.writer.saveSyncBaseMetadata(
                    remote: Self.remoteName, entityKind: "note", entityID: id, baseMeta: baseJSON
                )
            }
        }

        // Sync vault keys (`vault_keys.json` / `.enc`)
        try await syncVaultKeys(engine: engine, baseURL: baseURL, ctx: e2ee)

        // Sync attachments / blobs bidirectionally
        let remoteBlobs = Set(try await listCollectionFiles(blobsDir))
        let localHashes = (try? await engine.reader.allReferencedBlobHashes()) ?? []
        let encryptedHashes = Set((try? await engine.reader.listEncryptedBlobHashes()) ?? [])
        let allLocalHashes = localHashes.union(encryptedHashes)

        for hash in allLocalHashes where hash.count == 64 {
            let remoteName = remoteBlobFilename(forHash: hash, ctx: e2ee)
            if !remoteBlobs.contains(remoteName), let raw = try? engine.blobStore.read(hash: hash) {
                let payload = try sealBlob(raw, hash: hash, ctx: e2ee)
                try await putBytes(payload, to: blobsDir.appendingPathComponent(remoteName))
                report.blobsSynced += 1
            }
        }

        // Pull missing referenced blobs (and legacy unhashed filenames)
        let neededHashes = Set(
            localSnapshots.values.flatMap { $0.files.map { $0.blobHash.lowercased() } }
                + remoteSnapshots.values.flatMap { $0.files.map { $0.blobHash.lowercased() } }
        )
        for hash in neededHashes where hash.count == 64 && !engine.blobStore.exists(hash: hash) {
            let preferredName = remoteBlobFilename(forHash: hash, ctx: e2ee)
            let legacyName = e2ee != nil ? "\(hash).enc" : hash
            let candidate = remoteBlobs.contains(preferredName) ? preferredName : (remoteBlobs.contains(legacyName) ? legacyName : nil)
            guard let file = candidate, let raw = try await getBytes(blobsDir.appendingPathComponent(file)) else { continue }
            let plain = try unsealBlob(raw, hash: hash, ctx: e2ee)
            guard BlobStore.sha256Hex(plain).lowercased() == hash else {
                throw EngramError.syncError("WebDAV blob integrity check failed for \(hash).")
            }
            _ = try? engine.blobStore.store(plain)
            report.blobsSynced += 1
        }
        // Also pull any unreferenced plaintext/v1 blobs by hash filename for backwards compatibility
        if e2ee == nil || e2ee?.version == 1 {
            for file in remoteBlobs {
                let cleanHash = file.hasSuffix(".enc") ? String(file.dropLast(4)) : file
                guard cleanHash.count == 64,
                      VaultCrypto.isValidSyncIdentifier(cleanHash),
                      !engine.blobStore.exists(hash: cleanHash) else { continue }
                if let raw = try await getBytes(blobsDir.appendingPathComponent(file)) {
                    let plain = try unsealBlob(raw, hash: cleanHash, ctx: e2ee)
                    if BlobStore.sha256Hex(plain).lowercased() == cleanHash.lowercased() {
                        _ = try? engine.blobStore.store(plain)
                        report.blobsSynced += 1
                    }
                }
            }
        }

        if !changedIDs.isEmpty {
            engine.emit(.notesChanged(changedIDs))
            engine.emit(.tagsChanged)
        }

        return report
    }

    // MARK: - Anti-Downgrade E2EE Key Verification & Pinning

    private func pinRemoteKey(for baseURL: URL) -> String {
        "webdav-pin:\(baseURL.absoluteString.lowercased())"
    }

    private func loadLocalPin(engine: EngramEngine, baseURL: URL) async -> LocalPin? {
        let map = (try? await engine.reader.fetchAllSyncBaseMetadata(remote: pinRemoteKey(for: baseURL), entityKind: "manifest")) ?? [:]
        guard let json = map["pin"], let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(LocalPin.self, from: data)
    }

    private func saveLocalPin(_ pin: LocalPin, engine: EngramEngine, baseURL: URL) async {
        if let data = try? JSONEncoder().encode(pin), let json = String(data: data, encoding: .utf8) {
            try? await engine.writer.saveSyncBaseMetadata(
                remote: pinRemoteKey(for: baseURL), entityKind: "manifest", entityID: "pin", baseMeta: json
            )
        }
    }

    private func resolveOrCreateE2EEContext(baseURL: URL, engine: EngramEngine) async throws -> E2EEContext? {
        let passphrase = config.encryptionPassphrase?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let manifestURL = baseURL.appendingPathComponent("engram-manifest.json")
        let localPin = await loadLocalPin(engine: engine, baseURL: baseURL)

        if let existingData = try await getBytes(manifestURL) {
            // Never fall through to overwrite a corrupted or malformed manifest!
            guard let manifest = try? JSONDecoder().decode(RemoteManifest.self, from: existingData) else {
                throw EngramError.syncError("Corrupt WebDAV sync manifest. Refusing to overwrite remote configuration.")
            }

            // Anti-downgrade enforcement: NEVER downgrade to plaintext if user set a passphrase OR local pin requires E2EE
            if !manifest.encrypted {
                if !passphrase.isEmpty {
                    throw EngramError.syncError("Encryption mismatch: remote WebDAV folder is unencrypted, but an E2EE passphrase is configured. Refusing to upload plaintext.")
                }
                if localPin?.encrypted == true {
                    throw EngramError.syncError("WebDAV encryption downgrade detected! Remote manifest switched from encrypted to plaintext. Sync aborted.")
                }
                if localPin == nil {
                    await saveLocalPin(LocalPin(version: manifest.version, encrypted: false), engine: engine, baseURL: baseURL)
                }
                return nil
            }

            guard !passphrase.isEmpty else {
                throw EngramError.syncError("This WebDAV sync folder is end-to-end encrypted. Enter your Sync Encryption Passphrase.")
            }
            guard let saltB64 = manifest.saltBase64, let salt = Data(base64Encoded: saltB64), salt.count >= 16,
                  let verB64 = manifest.verifierBase64, let verifier = Data(base64Encoded: verB64) else {
                throw EngramError.syncError("Corrupt WebDAV encryption manifest.")
            }
            let iters = manifest.iterations ?? VaultCrypto.defaultIterations
            guard iters >= VaultCrypto.minAllowedIterations, iters <= VaultCrypto.maxAllowedIterations else {
                throw EngramError.syncError("Unsupported WebDAV KDF iteration count (\(iters)).")
            }
            // Enforce pinned salt/iterations if already initialized locally
            if let pin = localPin, pin.encrypted {
                if let pinnedSalt = pin.saltBase64, pinnedSalt != saltB64 {
                    throw EngramError.syncError("WebDAV encryption salt changed unexpectedly. Sync aborted to protect against tampering.")
                }
                if let pinnedIters = pin.iterations, pinnedIters != iters {
                    throw EngramError.syncError("WebDAV KDF parameters changed unexpectedly. Sync aborted.")
                }
            }

            let masterKey = try VaultCrypto.deriveKEK(password: passphrase, salt: salt, iterations: iters)
            if manifest.version >= 2 {
                let manifestKey = VaultCrypto.deriveSubkey(from: masterKey, info: "webdav-v2-manifest")
                let aad = Data("engram-webdav-e2ee-v2|\(saltB64)|\(iters)".utf8)
                guard let opened = try? VaultCrypto.openBytes(verifier, using: manifestKey, authenticating: aad),
                      opened == Data("engram-webdav-e2ee-v2".utf8) else {
                    throw EngramError.invalidPassword
                }
            } else {
                guard let opened = try? VaultCrypto.openBytes(verifier, using: masterKey),
                      opened == Data("engram-webdav-e2ee-v1".utf8) else {
                    throw EngramError.invalidPassword
                }
            }

            let ctx = E2EEContext(version: manifest.version, masterKey: masterKey)
            if localPin == nil {
                await saveLocalPin(LocalPin(version: manifest.version, encrypted: true, saltBase64: saltB64, iterations: iters), engine: engine, baseURL: baseURL)
            }
            return ctx
        }

        // Manifest genuinely returned HTTP 404: refuse re-init if a local encrypted pin already exists!
        if localPin?.encrypted == true {
            throw EngramError.syncError("WebDAV encryption manifest is missing from a previously encrypted remote. Sync aborted to prevent downgrade.")
        }

        // First-time initialization of remote manifest (v2 with domain-separated subkeys & AAD)
        if !passphrase.isEmpty {
            let clampedIters = max(VaultCrypto.minAllowedIterations, min(kdfIterations, VaultCrypto.maxAllowedIterations))
            let salt = VaultCrypto.randomBytes(32)
            let saltB64 = salt.base64EncodedString()
            let masterKey = try VaultCrypto.deriveKEK(password: passphrase, salt: salt, iterations: clampedIters)
            let manifestKey = VaultCrypto.deriveSubkey(from: masterKey, info: "webdav-v2-manifest")
            let aad = Data("engram-webdav-e2ee-v2|\(saltB64)|\(clampedIters)".utf8)
            let verifier = try VaultCrypto.sealBytes(Data("engram-webdav-e2ee-v2".utf8), using: manifestKey, authenticating: aad)
            let manifest = RemoteManifest(
                version: 2,
                encrypted: true,
                saltBase64: saltB64,
                iterations: clampedIters,
                verifierBase64: verifier.base64EncodedString()
            )
            let data = try JSONEncoder().encode(manifest)
            try await putBytes(data, to: manifestURL)
            await saveLocalPin(LocalPin(version: 2, encrypted: true, saltBase64: saltB64, iterations: clampedIters), engine: engine, baseURL: baseURL)
            return E2EEContext(version: 2, masterKey: masterKey)
        } else {
            let manifest = RemoteManifest(version: 2, encrypted: false)
            let data = try JSONEncoder().encode(manifest)
            try await putBytes(data, to: manifestURL)
            await saveLocalPin(LocalPin(version: 2, encrypted: false), engine: engine, baseURL: baseURL)
            return nil
        }
    }

    private func syncVaultKeys(engine: EngramEngine, baseURL: URL, ctx: E2EEContext?) async throws {
        let name = ctx != nil ? "vault_keys.enc" : "vault_keys.json"
        let url = baseURL.appendingPathComponent(name)
        var merged: [String: VaultKeyRecord] = [:]

        if let raw = try await getBytes(url) {
            let plain: Data
            if let ctx {
                let aad = ctx.version >= 2 ? Data("vault_keys".utf8) : Data()
                plain = try VaultCrypto.openBytes(raw, using: ctx.vaultKeysKey, authenticating: aad)
            } else {
                plain = raw
            }
            let remoteKeys = try JSONDecoder().decode([VaultKeyRecord].self, from: plain)
            for rk in remoteKeys where VaultCrypto.isValidSyncIdentifier(rk.keyID) {
                merged[rk.keyID] = rk
            }
        }
        let localKeys = (try? await engine.reader.listVaultKeys()) ?? []
        let localByID = Dictionary(uniqueKeysWithValues: localKeys.map { ($0.keyID, $0) })
        // Local vault keys are authoritative for existing keyIDs (prevents untrusted overwrite)
        for lk in localKeys {
            merged[lk.keyID] = lk
        }

        for rec in merged.values where localByID[rec.keyID] == nil {
            try? await engine.writer.saveRemoteVaultKey(rec)
        }
        if !merged.isEmpty {
            let encoded = try JSONEncoder().encode(Array(merged.values))
            let payload: Data
            if let ctx {
                let aad = ctx.version >= 2 ? Data("vault_keys".utf8) : Data()
                payload = try VaultCrypto.sealBytes(encoded, using: ctx.vaultKeysKey, authenticating: aad)
            } else {
                payload = encoded
            }
            try await putBytes(payload, to: url)
        }
    }

    private func uploadNote(_ snap: SyncNoteSnapshot, to notesDir: URL, ctx: E2EEContext?) async throws {
        guard VaultCrypto.isValidSyncIdentifier(snap.id) else {
            throw EngramError.syncError("Refusing to upload note with invalid identifier.")
        }
        let ext = ctx != nil ? "enc" : "json"
        let data = try JSONEncoder().encode(snap)
        let payload: Data
        if let ctx {
            let aad = ctx.version >= 2 ? Data("note:\(snap.id)".utf8) : Data()
            payload = try VaultCrypto.sealBytes(data, using: ctx.notesKey, authenticating: aad)
        } else {
            payload = data
        }
        try await putBytes(payload, to: notesDir.appendingPathComponent("\(snap.id).\(ext)"))
    }

    private func unsealNote(_ raw: Data, noteID: String, ctx: E2EEContext?) throws -> Data {
        guard let ctx else { return raw }
        let aad = ctx.version >= 2 ? Data("note:\(noteID)".utf8) : Data()
        do {
            return try VaultCrypto.openBytes(raw, using: ctx.notesKey, authenticating: aad)
        } catch {
            throw EngramError.syncError("WebDAV decryption failed for note \(noteID) — ciphertext tampered or mismatched.")
        }
    }

    private func remoteBlobFilename(forHash hash: String, ctx: E2EEContext?) -> String {
        let lower = hash.lowercased()
        guard let ctx else { return lower }
        if ctx.version >= 2 {
            return VaultCrypto.hmacSHA256Hex(key: ctx.blobNameKey, data: Data(lower.utf8)) + ".enc"
        }
        return "\(lower).enc"
    }

    private func sealBlob(_ data: Data, hash: String, ctx: E2EEContext?) throws -> Data {
        guard let ctx else { return data }
        let aad = ctx.version >= 2 ? Data("blob:\(hash.lowercased())".utf8) : Data()
        return try VaultCrypto.sealBytes(data, using: ctx.blobsKey, authenticating: aad)
    }

    private func unsealBlob(_ raw: Data, hash: String, ctx: E2EEContext?) throws -> Data {
        guard let ctx else { return raw }
        let aad = ctx.version >= 2 ? Data("blob:\(hash.lowercased())".utf8) : Data()
        do {
            return try VaultCrypto.openBytes(raw, using: ctx.blobsKey, authenticating: aad)
        } catch {
            throw EngramError.syncError("WebDAV blob decryption failed for \(hash).")
        }
    }

    // MARK: - WebDAV HTTP Primitives

    private func normalizedBaseURL() throws -> URL {
        var trimmed = config.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw EngramError.syncError("WebDAV Server URL is required.")
        }
        if !trimmed.hasSuffix("/") { trimmed += "/" }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else {
            throw EngramError.syncError("Invalid WebDAV Server URL: \(trimmed)")
        }
        let isLoopback = (host == "localhost" || host == "127.0.0.1" || host == "::1")
        if scheme == "http" {
            guard isLoopback || config.allowInsecureHTTP else {
                throw EngramError.syncError("WebDAV requires HTTPS to protect credentials and notes in transit.")
            }
        } else if scheme != "https" {
            throw EngramError.syncError("Unsupported WebDAV URL scheme: \(scheme)")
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
