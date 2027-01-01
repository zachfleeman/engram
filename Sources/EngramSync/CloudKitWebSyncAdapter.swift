import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import EngramCore

public enum CloudKitWebEnvironment: String, Codable, Sendable, CaseIterable {
    case production
    case development

    public var label: String {
        switch self {
        case .production: "Production"
        case .development: "Development"
        }
    }
}

public struct CloudKitWebConfig: Codable, Sendable, Equatable {
    public var containerIdentifier: String
    public var apiToken: String
    public var webAuthToken: String?
    public var environment: CloudKitWebEnvironment

    public init(
        containerIdentifier: String = EngramCoreVersion.cloudKitContainerIdentifier,
        apiToken: String,
        webAuthToken: String? = nil,
        environment: CloudKitWebEnvironment = .production
    ) {
        self.containerIdentifier = containerIdentifier
        self.apiToken = apiToken
        self.webAuthToken = webAuthToken
        self.environment = environment
    }
}

public struct CloudKitWebSyncReport: Sendable, Equatable {
    public var pulled: Int = 0
    public var pushed: Int = 0
    public var conflictsCreated: Int = 0
    public var tagsSynced: Int = 0
    public var blobsSynced: Int = 0
    public var vaultKeysSynced: Int = 0
    public var pulledNoteIDs: Set<String> = []

    public init(
        pulled: Int = 0,
        pushed: Int = 0,
        conflictsCreated: Int = 0,
        tagsSynced: Int = 0,
        blobsSynced: Int = 0,
        vaultKeysSynced: Int = 0,
        pulledNoteIDs: Set<String> = []
    ) {
        self.pulled = pulled
        self.pushed = pushed
        self.conflictsCreated = conflictsCreated
        self.tagsSynced = tagsSynced
        self.blobsSynced = blobsSynced
        self.vaultKeysSynced = vaultKeysSynced
        self.pulledNoteIDs = pulledNoteIDs
    }

    public var hasChanges: Bool {
        pulled > 0 || pushed > 0 || conflictsCreated > 0 || tagsSynced > 0 || blobsSynced > 0 || vaultKeysSynced > 0
    }
}

public enum CloudKitWebAuthStatus: Sendable, Equatable {
    case signedIn(userRecordName: String)
    case signInRequired(redirectURL: URL)
}

public enum CloudKitWebError: Error, LocalizedError, Sendable, Equatable {
    case missingAPIToken
    case signInRequired(redirectURL: URL)
    case rateLimited(retryAfterSeconds: Int)
    case httpError(statusCode: Int, message: String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIToken:
            return "CloudKit Web API Token is required. Create one in Apple CloudKit Console under API Tokens."
        case .signInRequired:
            return "Sign in with your Apple ID to connect iCloud sync."
        case let .rateLimited(seconds):
            return "iCloud rate limited — retrying in \(seconds)s."
        case let .httpError(code, msg):
            return "iCloud Web Services error (\(code)): \(msg)"
        case let .invalidResponse(msg):
            return "Invalid iCloud response: \(msg)"
        }
    }
}

/// Injectable HTTP transport so CloudKitWebSyncAdapter works identically on Linux, macOS, iOS, and Android
/// and can be thoroughly unit-tested offline.
public protocol CloudKitWebHTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public final class URLSessionCloudKitHTTPClient: CloudKitWebHTTPClient, @unchecked Sendable {
    private let session: URLSession

    public init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 45
        cfg.httpMaximumConnectionsPerHost = 2
        self.session = URLSession(configuration: cfg)
    }

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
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

/// Direct cross-platform Apple CloudKit Web Services REST API v1 sync adapter.
/// Syncs `ENNote` (`bodyAsset`/`cipherAsset`), `ENTag`, `ENAttachment`, and cross-platform `VaultKeyRecord`
/// records directly against `iCloud.com.zfleeman.engram` (`EngramZone`) from Linux, Android, or any Swift host.
public actor CloudKitWebSyncAdapter {
    public static let zoneName = "EngramZone"
    public static let remoteName = "cloudkit-web"
    public static let vaultKeyAttachmentMimeType = "application/vnd.engram.vaultkey+json"
    private static let baseHost = "https://api.apple-cloudkit.com"

    public var config: CloudKitWebConfig
    private let http: CloudKitWebHTTPClient
    private let explicitDeviceID: String?
    private var zoneEnsured = false
    /// Tracks which optional content fields (`bodyAsset`, `cipher`, `cipherAsset`, `keyID`) were seen
    /// on each server record so locking or shrinking a note explicitly sends `null` for obsolete fields
    /// without ever sending undefined fields to Production CloudKit.
    private var knownServerFields: [String: Set<String>] = [:]
    /// Bounded history of content hashes pushed by this adapter so echoes of our own recent pushes
    /// arriving during polling never spawn spurious conflict copies.
    private var recentSentContentHashes: [String: [String]] = [:]

    public init(
        config: CloudKitWebConfig,
        http: CloudKitWebHTTPClient = URLSessionCloudKitHTTPClient(),
        deviceID: String? = nil
    ) {
        self.config = config
        self.http = http
        self.explicitDeviceID = deviceID
    }

    private func resolvedDeviceID(for engine: EngramEngine) -> String {
        if let explicitDeviceID, !explicitDeviceID.isEmpty {
            return explicitDeviceID
        }
        return SyncDeviceIdentity.deviceID(in: engine.dataDirectory)
    }

    private func recordSentContentHash(_ hash: String, for noteID: String) {
        var list = recentSentContentHashes[noteID] ?? []
        if list.last != hash {
            list.append(hash)
            if list.count > 64 {
                list.removeFirst(list.count - 64)
            }
            recentSentContentHashes[noteID] = list
        }
    }

    public func updateConfig(_ newConfig: CloudKitWebConfig) {
        self.config = newConfig
    }

    // MARK: - Apple ID Web Auth

    /// Checks whether the current `ckWebAuthToken` is valid, or returns Apple's `redirectURL`
    /// to present in an embedded WebView / browser for Apple ID sign-in.
    public func checkAuthentication() async throws -> CloudKitWebAuthStatus {
        guard !config.apiToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloudKitWebError.missingAPIToken
        }
        let url = try endpointURL("users/caller", database: "public")
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        let (data, status) = try await http.send(req)

        if status == 421 {
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let redir = obj["redirectURL"] as? String,
               let redirURL = URL(string: redir),
               Self.isTrustedAppleAuthURL(redirURL) {
                return .signInRequired(redirectURL: redirURL)
            }
            throw CloudKitWebError.httpError(statusCode: 421, message: "Apple ID sign-in required.")
        }

        if status == 429 || status == 503 {
            let retryAfter: Int = {
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let secs = obj["retryAfter"] as? Int, secs > 0 {
                    return secs
                }
                return 30
            }()
            throw CloudKitWebError.rateLimited(retryAfterSeconds: retryAfter)
        }
        guard (200..<300).contains(status) else {
            throw CloudKitWebError.httpError(statusCode: status, message: extractServerError(data))
        }

        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let name = obj["userRecordName"] as? String {
            return .signedIn(userRecordName: name)
        }
        return .signedIn(userRecordName: "_default")
    }

    /// Verifies that an auth redirect URL genuinely points to Apple's HTTPS authentication hosts.
    public static func isTrustedAppleAuthURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        return host == "apple.com" || host.hasSuffix(".apple.com")
            || host == "icloud.com" || host.hasSuffix(".icloud.com")
    }

    /// Extracts `ckWebAuthToken` strictly from Engram's configured redirect callback URL.
    public static func extractWebAuthToken(from callbackURL: URL) -> String? {
        guard let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        guard comps.scheme?.lowercased() == "https",
              let host = comps.host?.lowercased(),
              host == "engram.local" || host.hasSuffix(".engram.local"),
              comps.path == "/cloudkit-auth" || comps.path == "/auth" else {
            return nil
        }
        if let token = comps.queryItems?.first(where: { $0.name == "ckWebAuthToken" })?.value,
           !token.isEmpty {
            return token
        }
        if let frag = comps.fragment {
            let fragComps = URLComponents(string: "https://engram.local/?\(frag)")
            if let token = fragComps?.queryItems?.first(where: { $0.name == "ckWebAuthToken" })?.value,
               !token.isEmpty {
                return token
            }
        }
        return nil
    }

    // MARK: - Full Bidirectional Sync

    public func sync(engine: EngramEngine) async throws -> CloudKitWebSyncReport {
        guard !config.apiToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloudKitWebError.missingAPIToken
        }

        // Ensure zone exists once per container/data directory (avoids an extra round-trip on every poll)
        let zoneFlagURL = engine.dataDirectory.appendingPathComponent("cloudkit_web_zone_ready.flag")
        if !zoneEnsured && !FileManager.default.fileExists(atPath: zoneFlagURL.path) {
            try await ensureZoneExists()
            zoneEnsured = true
            try? Data("1".utf8).write(to: zoneFlagURL, options: [.atomic])
        } else {
            zoneEnsured = true
        }

        var report = CloudKitWebSyncReport()
        let syncTokenURL = engine.dataDirectory.appendingPathComponent("cloudkit_web_sync_token.txt")
        let changeTagsURL = engine.dataDirectory.appendingPathComponent("cloudkit_web_changetags.json")
        var changeTags = loadChangeTags(from: changeTagsURL)
        let initialChangeTags = changeTags

        // 1. Pull incremental changes from EngramZone
        let currentSyncToken = (try? String(contentsOf: syncTokenURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isInitialPull = (currentSyncToken == nil || currentSyncToken!.isEmpty)
        let pullResult = try await pullZoneChanges(
            engine: engine,
            initialSyncToken: isInitialPull ? nil : currentSyncToken,
            changeTags: &changeTags
        )
        report.pulled = pullResult.pulled
        report.pulledNoteIDs = pullResult.pulledNoteIDs
        report.conflictsCreated = pullResult.conflictsCreated
        report.tagsSynced = pullResult.tagsSynced
        report.blobsSynced = pullResult.blobsSynced
        report.vaultKeysSynced = pullResult.vaultKeysSynced

        if let nextToken = pullResult.nextSyncToken, !nextToken.isEmpty, nextToken != currentSyncToken {
            try? Data(nextToken.utf8).write(to: syncTokenURL, options: [.atomic])
        }

        // On first sync with a non-empty iCloud library, prune untouched locally seeded starter notes
        // so fresh installs don't create duplicate Welcome / Shortcuts notes locally or in iCloud.
        if isInitialPull && !pullResult.remoteNoteIDs.isEmpty {
            let localExisting = try await loadAllLocalNotes(engine: engine)
            for note in localExisting where !pullResult.remoteNoteIDs.contains(note.id) && Self.isUntouchedStarterNote(note) {
                try? await engine.writer.permanentlyDeleteNote(id: note.id)
                engine.emit(.noteDeleted(note.id))
            }
        }

        // 2. Push local modified notes (diffed against sync_base)
        let baseMetaMap = (try? await engine.reader.fetchAllSyncBaseMetadata(remote: Self.remoteName, entityKind: "note")) ?? [:]
        var baseSnapshots: [String: SyncNoteSnapshot] = [:]
        for (nid, json) in baseMetaMap {
            if let d = json.data(using: .utf8),
               let snap = try? JSONDecoder().decode(SyncNoteSnapshot.self, from: d) {
                baseSnapshots[nid] = snap
            }
        }

        let effectiveDeviceID = resolvedDeviceID(for: engine)
        let localNotes = try await loadAllLocalNotes(engine: engine)
        for note in localNotes {
            let meta = try? await engine.reader.fetchSyncMetadata(noteID: note.id)
            let snap = SyncNoteSnapshot(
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
                keyID: meta?.keyID,
                conflictOf: note.conflictOf,
                fieldVersions: meta?.fieldVersions ?? [:],
                lastEditorDeviceID: effectiveDeviceID
            )

            if let base = baseSnapshots[note.id], snapshotsEqual(base, snap) {
                continue
            }

            // Record content hash before uploading so any concurrent/delayed poll echo is recognized.
            recordSentContentHash(snap.contentHash(), for: snap.id)

            // Upload note asset + modify ENNote record
            if let savedTag = try await pushNote(snap, changeTag: changeTags[note.id]) {
                changeTags[note.id] = savedTag
                report.pushed += 1
                var baseToSave = snap
                if baseToSave.locked { baseToSave.body = "" }
                if let snapData = try? JSONEncoder().encode(baseToSave),
                   let snapJSON = String(data: snapData, encoding: .utf8) {
                    try? await engine.writer.saveSyncBaseMetadata(
                        remote: Self.remoteName, entityKind: "note", entityID: note.id, baseMeta: snapJSON
                    )
                }
            }
        }

        // 3. Push local vault keys directly as ENVaultKey records (matching Apple CloudKitSyncAdapter)
        let localKeys = (try? await engine.reader.listVaultKeys()) ?? []
        for key in localKeys {
            let recName = "vk:\(key.keyID)"
            if changeTags[recName] == nil {
                if let tag = try await pushVaultKey(key, changeTag: changeTags[recName]) {
                    changeTags[recName] = tag
                    report.vaultKeysSynced += 1
                }
            }
        }

        // 4. Push local tags with custom icon or pinned status (diffed against sync_base so idle polls do zero work)
        let tagBaseMap = (try? await engine.reader.fetchAllSyncBaseMetadata(remote: Self.remoteName, entityKind: "tag")) ?? [:]
        let localTags = (try? await engine.reader.listTags()) ?? []
        for tagInfo in localTags where tagInfo.pinned || (tagInfo.icon != nil && !tagInfo.icon!.isEmpty) {
            let lower = tagInfo.path.lowercased()
            let recName = "tag:\(lower)"
            let sig = "\(tagInfo.path)|\(tagInfo.pinned ? 1 : 0)|\(tagInfo.icon ?? "")"
            if tagBaseMap[lower] == sig {
                continue
            }
            if let savedTag = try await pushTag(tagInfo, changeTag: changeTags[recName]) {
                changeTags[recName] = savedTag
                report.tagsSynced += 1
                try? await engine.writer.saveSyncBaseMetadata(
                    remote: Self.remoteName, entityKind: "tag", entityID: lower, baseMeta: sig
                )
            }
        }

        if changeTags != initialChangeTags {
            saveChangeTags(changeTags, to: changeTagsURL)
        }
        return report
    }

    // MARK: - CloudKit REST Operations

    private func ensureZoneExists() async throws {
        let body: [String: Any] = [
            "operations": [[
                "operationType": "create",
                "zone": [
                    "zoneID": ["zoneName": Self.zoneName]
                ]
            ]]
        ]
        _ = try await postJSON("zones/modify", body: body)
    }

    private func pullZoneChanges(
        engine: EngramEngine,
        initialSyncToken: String?,
        changeTags: inout [String: String]
    ) async throws -> (pulled: Int, conflictsCreated: Int, tagsSynced: Int, blobsSynced: Int, vaultKeysSynced: Int, remoteNoteIDs: Set<String>, pulledNoteIDs: Set<String>, nextSyncToken: String?) {
        var pulled = 0
        var conflicts = 0
        var tagsSynced = 0
        var blobsSynced = 0
        var vaultKeysSynced = 0
        var remoteNoteIDs = Set<String>()
        var pulledNoteIDs = Set<String>()
        var syncToken = initialSyncToken
        var moreComing = true
        var safetyPages = 0

        let baseMetaMap = (try? await engine.reader.fetchAllSyncBaseMetadata(remote: Self.remoteName, entityKind: "note")) ?? [:]
        var baseSnapshots: [String: SyncNoteSnapshot] = [:]
        for (nid, json) in baseMetaMap {
            if let d = json.data(using: .utf8),
               let snap = try? JSONDecoder().decode(SyncNoteSnapshot.self, from: d) {
                baseSnapshots[nid] = snap
            }
        }

        while moreComing && safetyPages < 40 {
            safetyPages += 1
            var zoneReq: [String: Any] = [
                "zoneID": ["zoneName": Self.zoneName],
                "resultsLimit": 100
            ]
            if let syncToken { zoneReq["syncToken"] = syncToken }

            let resp = try await postJSON("changes/zone", body: ["zones": [zoneReq]])
            guard let zones = resp["zones"] as? [[String: Any]], let z = zones.first else {
                break
            }

            if let newToken = z["syncToken"] as? String {
                syncToken = newToken
            }
            moreComing = (z["moreComing"] as? Bool) ?? false

            let records = (z["records"] as? [[String: Any]]) ?? []
            for rec in records {
                guard let recordName = rec["recordName"] as? String else { continue }
                let recordType = (rec["recordType"] as? String) ?? ""
                let isDeleted = (rec["deleted"] as? Bool) ?? false
                if let tag = rec["recordChangeTag"] as? String {
                    changeTags[recordName] = tag
                }

                if isDeleted {
                    if recordType == "ENNote" || (!recordName.hasPrefix("tag:") && !recordName.hasPrefix("vk:") && !recordName.hasPrefix("blob:")) {
                        if VaultCrypto.isValidSyncIdentifier(recordName) {
                            // Snapshot before remote delete so accidental deletions are recoverable in revision history
                            _ = try? await engine.writer.createRevisionSnapshot(noteID: recordName)
                            try? await engine.writer.permanentlyDeleteNote(id: recordName)
                            engine.emit(.noteDeleted(recordName))
                        }
                    }
                    continue
                }

                let fields = (rec["fields"] as? [String: [String: Any]]) ?? [:]
                knownServerFields[recordName] = Set(fields.keys)

                switch recordType {
                case "ENNote":
                    guard VaultCrypto.isValidSyncIdentifier(recordName) else { continue }
                    remoteNoteIDs.insert(recordName)
                    if let remoteSnap = try await decodeWebNote(recordName: recordName, fields: fields) {
                        let base = baseSnapshots[remoteSnap.id]
                        let effectiveDeviceID = resolvedDeviceID(for: engine)
                        let localNote = try? await engine.reader.fetchNote(id: remoteSnap.id)
                        let localMeta = try? await engine.reader.fetchSyncMetadata(noteID: remoteSnap.id)
                        let localSnap: SyncNoteSnapshot? = localNote.map { n in
                            var snap = SyncNoteSnapshot(
                                id: n.id, title: n.title, body: n.body,
                                createdAt: n.createdAt, modifiedAt: n.modifiedAt,
                                pinned: n.pinned, pinnedInTags: n.pinnedInTags,
                                archived: n.archived, trashed: n.trashed,
                                deleted: n.deleted, readOnly: n.readOnly,
                                locked: n.locked, cipher: n.cipher, keyID: localMeta?.keyID,
                                conflictOf: n.conflictOf, fieldVersions: localMeta?.fieldVersions ?? [:],
                                lastEditorDeviceID: effectiveDeviceID
                            )
                            if let base, base.contentHash() == snap.contentHash() {
                                snap.lastEditorDeviceID = base.lastEditorDeviceID
                            }
                            return snap
                        }

                        let effectiveBase: SyncNoteSnapshot?
                        if recentSentContentHashes[remoteSnap.id]?.contains(remoteSnap.contentHash()) == true {
                            effectiveBase = remoteSnap
                        } else {
                            effectiveBase = base
                        }

                        if let result = SyncMerge.merge(base: effectiveBase, local: localSnap, remote: remoteSnap) {
                            if result.changedLocally {
                                let w = result.winner
                                try? await engine.writer.applyRemoteNoteState(
                                    id: w.id, title: w.title, body: w.body,
                                    createdAt: w.createdAt, modifiedAt: w.modifiedAt,
                                    pinned: w.pinned, pinnedInTags: w.pinnedInTags,
                                    archived: w.archived, trashed: w.trashed,
                                    deleted: w.deleted, readOnly: w.readOnly,
                                    locked: w.locked, cipher: w.cipher, keyID: w.keyID,
                                    conflictOf: w.conflictOf, fieldVersions: w.fieldVersions
                                )
                                engine.emit(.notesChanged([w.id]))
                                pulled += 1
                                pulledNoteIDs.insert(w.id)
                            }
                            if let conflict = result.conflictCopy {
                                try? await engine.writer.applyRemoteNoteState(
                                    id: conflict.id, title: conflict.title, body: conflict.body,
                                    createdAt: conflict.createdAt, modifiedAt: conflict.modifiedAt,
                                    pinned: conflict.pinned, pinnedInTags: conflict.pinnedInTags,
                                    archived: conflict.archived, trashed: conflict.trashed,
                                    deleted: conflict.deleted, readOnly: conflict.readOnly,
                                    locked: conflict.locked, cipher: conflict.cipher, keyID: conflict.keyID,
                                    conflictOf: conflict.conflictOf, fieldVersions: conflict.fieldVersions
                                )
                                engine.emit(.notesChanged([conflict.id]))
                                pulledNoteIDs.insert(conflict.id)
                                conflicts += 1
                            }
                        }

                        var remoteBase = remoteSnap
                        if remoteBase.locked { remoteBase.body = "" }
                        baseSnapshots[remoteSnap.id] = remoteBase
                        if let remoteData = try? JSONEncoder().encode(remoteBase),
                           let remoteJSON = String(data: remoteData, encoding: .utf8) {
                            try? await engine.writer.saveSyncBaseMetadata(
                                remote: Self.remoteName, entityKind: "note", entityID: remoteSnap.id, baseMeta: remoteJSON
                            )
                        }
                    }

                case "ENVaultKey":
                    let fallbackID = recordName.hasPrefix("vk:") ? String(recordName.dropFirst(3)) : recordName
                    let keyID = stringField("keyID", in: fields) ?? fallbackID
                    if !keyID.isEmpty,
                       let saltB64 = stringField("salt", in: fields), let salt = Data(base64Encoded: saltB64), !salt.isEmpty,
                       let kdfParams = stringField("kdfParams", in: fields), !kdfParams.isEmpty,
                       let wrappedB64 = stringField("wrappedKey", in: fields), let wrappedKey = Data(base64Encoded: wrappedB64), !wrappedKey.isEmpty,
                       let verifierB64 = stringField("verifier", in: fields), let verifier = Data(base64Encoded: verifierB64), !verifier.isEmpty {
                        let keyRec = VaultKeyRecord(
                            keyID: keyID,
                            isActive: (intField("isActive", in: fields) ?? 1) != 0,
                            salt: salt,
                            kdfParams: kdfParams,
                            wrappedKey: wrappedKey,
                            verifier: verifier,
                            hint: stringField("hint", in: fields),
                            createdAt: intField("createdAt", in: fields) ?? Note.nowMs(),
                            modifiedAt: intField("modifiedAt", in: fields) ?? Note.nowMs()
                        )
                        try? await engine.writer.saveRemoteVaultKey(keyRec)
                        vaultKeysSynced += 1
                    }

                case "ENTag":
                    if let path = stringField("path", in: fields), !path.isEmpty {
                        let displayPath = stringField("displayPath", in: fields) ?? path
                        let icon = stringField("icon", in: fields)
                        let pinned = intField("pinned", in: fields) != 0
                        let modAt = intField("modifiedAt", in: fields) ?? Note.nowMs()
                        try? await engine.writer.setTagIcon(path: displayPath, icon: icon, nowMs: modAt)
                        try? await engine.writer.setTagPinned(path: displayPath, pinned: pinned, nowMs: modAt)
                        engine.emit(.tagsChanged)
                        tagsSynced += 1
                    }

                case "ENAttachment":
                    let blobHash = (stringField("blobHash", in: fields) ?? String(recordName.dropFirst(recordName.hasPrefix("blob:") ? 5 : 0))).lowercased()
                    let mimeType = stringField("mimeType", in: fields) ?? "application/octet-stream"
                    let encrypted = intField("encrypted", in: fields) != 0
                    if let downloadURL = assetDownloadURL("asset", in: fields),
                       let rawData = try? await downloadBytes(from: downloadURL) {
                        if mimeType == Self.vaultKeyAttachmentMimeType {
                            if let keyRec = try? JSONDecoder().decode(VaultKeyRecord.self, from: rawData) {
                                try? await engine.writer.saveRemoteVaultKey(keyRec)
                                vaultKeysSynced += 1
                            }
                        } else if !blobHash.isEmpty && !engine.blobStore.exists(hash: blobHash) {
                            let actual = BlobStore.sha256Hex(rawData)
                            if actual.lowercased() == blobHash,
                               let (storedHash, storedSize) = try? engine.blobStore.store(rawData) {
                                if encrypted {
                                    try? await engine.writer.registerEncryptedBlob(hash: storedHash, size: storedSize)
                                }
                                blobsSynced += 1
                            }
                        }
                    }

                default:
                    break
                }
            }
        }

        return (pulled, conflicts, tagsSynced, blobsSynced, vaultKeysSynced, remoteNoteIDs, pulledNoteIDs, syncToken)
    }

    private static let starterNoteIDs: Set<String> = [
        "00000000-0000-4000-8000-000000000001",
        "00000000-0000-4000-8000-000000000002",
    ]

    private static func isUntouchedStarterNote(_ note: Note) -> Bool {
        // Never prune a note that has been edited by the user!
        guard !note.locked, note.modifiedAt == note.createdAt else { return false }
        if starterNoteIDs.contains(note.id) {
            return true
        }
        if note.body.contains("#getting-started #guides/welcome")
            && note.body.contains("Install Engram on Linux") {
            return true
        }
        if note.body.contains("#getting-started #guides/shortcuts")
            && note.body.contains("Back to [[Welcome to Engram]].") {
            return true
        }
        if note.title == "Welcome"
            && note.body.contains("Notes are Markdown. The syntax hides until your cursor is on it:") {
            return true
        }
        return false
    }

    private func decodeWebNote(recordName: String, fields: [String: [String: Any]]) async throws -> SyncNoteSnapshot? {
        let locked = (intField("locked", in: fields) ?? 0) != 0
        var body = ""
        var cipher: Data? = nil

        if locked {
            if let url = assetDownloadURL("cipherAsset", in: fields) {
                let data = try await downloadBytes(from: url)
                guard !data.isEmpty else { return nil }
                cipher = data
            } else if let b64 = stringField("cipher", in: fields), let data = Data(base64Encoded: b64), !data.isEmpty {
                cipher = data
            } else {
                // Locked note only has Apple encryptedValues["cipher"] (not yet rewritten with cipherAsset)
                return nil
            }
        } else {
            if let url = assetDownloadURL("bodyAsset", in: fields) {
                let data = try await downloadBytes(from: url)
                guard let decoded = String(validating: data, as: UTF8.self) else { return nil }
                body = decoded
            } else if let plainBody = stringField("body", in: fields) {
                body = plainBody
            } else {
                // Unlocked note only has Apple encryptedValues["body"] (awaiting macOS/iOS asset sync)
                return nil
            }
        }

        let fv: [String: Int64] = {
            guard let s = stringField("fieldVersions", in: fields),
                  let d = s.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([String: Int64].self, from: d) else {
                return [:]
            }
            return decoded
        }()

        let title = locked ? (stringField("title", in: fields) ?? "") : MarkdownParser().parse(body).title

        return SyncNoteSnapshot(
            id: recordName,
            title: title,
            body: body,
            createdAt: intField("createdAt", in: fields) ?? Note.nowMs(),
            modifiedAt: intField("modifiedAt", in: fields) ?? Note.nowMs(),
            pinned: (intField("pinned", in: fields) ?? 0) != 0,
            archived: (intField("archived", in: fields) ?? 0) != 0,
            trashed: (intField("trashed", in: fields) ?? 0) != 0,
            deleted: (intField("deleted", in: fields) ?? 0) != 0,
            readOnly: (intField("readOnly", in: fields) ?? 0) != 0,
            locked: locked,
            cipher: cipher,
            keyID: stringField("keyID", in: fields),
            conflictOf: stringField("conflictOf", in: fields),
            fieldVersions: fv,
            lastEditorDeviceID: stringField("deviceID", in: fields) ?? "icloud"
        )
    }

    private func pushNote(_ snap: SyncNoteSnapshot, changeTag: String?) async throws -> String? {
        var fields: [String: Any] = [
            "title": ["value": snap.title],
            "locked": ["value": snap.locked ? 1 : 0],
            "createdAt": ["value": snap.createdAt],
            "modifiedAt": ["value": snap.modifiedAt],
            "pinned": ["value": snap.pinned ? 1 : 0],
            "archived": ["value": snap.archived ? 1 : 0],
            "trashed": ["value": snap.trashed ? 1 : 0],
            "deleted": ["value": snap.deleted ? 1 : 0],
            "readOnly": ["value": snap.readOnly ? 1 : 0],
            "deviceID": ["value": snap.lastEditorDeviceID],
        ]

        let seenFields = knownServerFields[snap.id] ?? []

        if snap.locked {
            guard let cipher = snap.cipher else { return nil }
            // CRITICAL (H2): Explicitly clear plaintext `body` (and any previously attached `bodyAsset`)
            // so locking a note on Linux never leaves pre-lock plaintext on Apple's servers!
            fields["body"] = ["value": NSNull()]
            if seenFields.contains("bodyAsset") {
                fields["bodyAsset"] = ["value": NSNull()]
            }
            if let keyID = snap.keyID {
                fields["keyID"] = ["value": keyID]
            }
            if cipher.count > 450_000 {
                let assetReceipt = try await uploadAsset(recordType: "ENNote", fieldName: "cipherAsset", data: cipher)
                fields["cipherAsset"] = ["value": assetReceipt]
                if seenFields.contains("cipher") {
                    fields["cipher"] = ["value": NSNull()]
                }
            } else {
                fields["cipher"] = ["value": cipher.base64EncodedString()]
                if seenFields.contains("cipherAsset") {
                    fields["cipherAsset"] = ["value": NSNull()]
                }
            }
        } else {
            let bodyData = Data(snap.body.utf8)
            if seenFields.contains("cipher") { fields["cipher"] = ["value": NSNull()] }
            if seenFields.contains("cipherAsset") { fields["cipherAsset"] = ["value": NSNull()] }
            if seenFields.contains("keyID") { fields["keyID"] = ["value": NSNull()] }
            if bodyData.count > 450_000 {
                let assetReceipt = try await uploadAsset(recordType: "ENNote", fieldName: "bodyAsset", data: bodyData)
                fields["bodyAsset"] = ["value": assetReceipt]
                fields["body"] = ["value": NSNull()]
            } else {
                fields["body"] = ["value": snap.body]
                if seenFields.contains("bodyAsset") {
                    fields["bodyAsset"] = ["value": NSNull()]
                }
            }
        }

        if let conflictOf = snap.conflictOf {
            fields["conflictOf"] = ["value": conflictOf]
        }
        if let fvData = try? JSONEncoder().encode(snap.fieldVersions),
           let fvStr = String(data: fvData, encoding: .utf8) {
            fields["fieldVersions"] = ["value": fvStr]
        }

        var recordObj: [String: Any] = [
            "recordType": "ENNote",
            "recordName": snap.id,
            "fields": fields,
        ]
        if let changeTag {
            recordObj["recordChangeTag"] = changeTag
        }

        return try await upsertRecord(recordObj, hasChangeTag: changeTag != nil)
    }

    private func pushVaultKey(_ key: VaultKeyRecord, changeTag: String?) async throws -> String? {
        var fields: [String: Any] = [
            "keyID": ["value": key.keyID],
            "isActive": ["value": key.isActive ? 1 : 0],
            "salt": ["value": key.salt.base64EncodedString()],
            "kdfParams": ["value": key.kdfParams],
            "wrappedKey": ["value": key.wrappedKey.base64EncodedString()],
            "verifier": ["value": key.verifier.base64EncodedString()],
            "createdAt": ["value": key.createdAt],
            "modifiedAt": ["value": key.modifiedAt],
        ]
        if let hint = key.hint, !hint.isEmpty {
            fields["hint"] = ["value": hint]
        }
        var recordObj: [String: Any] = [
            "recordType": "ENVaultKey",
            "recordName": "vk:\(key.keyID)",
            "fields": fields,
        ]
        if let changeTag { recordObj["recordChangeTag"] = changeTag }
        return try await upsertRecord(recordObj, hasChangeTag: changeTag != nil)
    }

    private func pushTag(_ tag: TagInfo, changeTag: String?) async throws -> String? {
        let lower = tag.path.trimmingCharacters(in: CharacterSet(charactersIn: "# /")).lowercased()
        var fields: [String: Any] = [
            "path": ["value": lower],
            "displayPath": ["value": tag.path],
            "pinned": ["value": tag.pinned ? 1 : 0],
            "modifiedAt": ["value": tag.modifiedAt],
        ]
        if let icon = tag.icon, !icon.isEmpty {
            fields["icon"] = ["value": icon]
        }
        var recordObj: [String: Any] = [
            "recordType": "ENTag",
            "recordName": "tag:\(lower)",
            "fields": fields,
        ]
        if let changeTag { recordObj["recordChangeTag"] = changeTag }
        return try await upsertRecord(recordObj, hasChangeTag: changeTag != nil)
    }

    private func pushAttachmentBlob(blobHash: String, data: Data, mimeType: String, encrypted: Bool) async throws -> String? {
        let receipt = try await uploadAsset(recordType: "ENAttachment", fieldName: "asset", data: data)
        let recordObj: [String: Any] = [
            "recordType": "ENAttachment",
            "recordName": "blob:\(blobHash.lowercased())",
            "fields": [
                "blobHash": ["value": blobHash.lowercased()],
                "mimeType": ["value": mimeType],
                "size": ["value": Int64(data.count)],
                "encrypted": ["value": encrypted ? 1 : 0],
                "asset": ["value": receipt],
            ]
        ]
        return try await upsertRecord(recordObj, hasChangeTag: false)
    }

    private func upsertRecord(_ record: [String: Any], hasChangeTag: Bool) async throws -> String? {
        var mutableRecord = record
        let initialOp = hasChangeTag ? "update" : "create"
        let body: [String: Any] = [
            "zoneID": ["zoneName": Self.zoneName],
            "operations": [["operationType": initialOp, "record": mutableRecord]]
        ]
        let resp = try await postJSON("records/modify", body: body)
        guard let first = (resp["records"] as? [[String: Any]])?.first else { return nil }
        if let serverErr = first["serverErrorCode"] as? String {
            if serverErr == "CONFLICT" || serverErr == "RECORD_EXISTS" {
                mutableRecord.removeValue(forKey: "recordChangeTag")
                let retryResp = try await postJSON("records/modify", body: [
                    "zoneID": ["zoneName": Self.zoneName],
                    "operations": [["operationType": "forceUpdate", "record": mutableRecord]]
                ])
                if let rFirst = (retryResp["records"] as? [[String: Any]])?.first {
                    if let rErr = rFirst["serverErrorCode"] as? String {
                        let rReason = (rFirst["reason"] as? String).map { "\(rErr): \($0)" } ?? rErr
                        throw CloudKitWebError.httpError(statusCode: 400, message: rReason)
                    }
                    return rFirst["recordChangeTag"] as? String
                }
                return nil
            } else if serverErr == "NOT_FOUND" {
                mutableRecord.removeValue(forKey: "recordChangeTag")
                let retryResp = try await postJSON("records/modify", body: [
                    "zoneID": ["zoneName": Self.zoneName],
                    "operations": [["operationType": "create", "record": mutableRecord]]
                ])
                if let rFirst = (retryResp["records"] as? [[String: Any]])?.first {
                    if let rErr = rFirst["serverErrorCode"] as? String {
                        let rReason = (rFirst["reason"] as? String).map { "\(rErr): \($0)" } ?? rErr
                        throw CloudKitWebError.httpError(statusCode: 400, message: rReason)
                    }
                    return rFirst["recordChangeTag"] as? String
                }
                return nil
            }
            let reason = (first["reason"] as? String).map { "\(serverErr): \($0)" } ?? serverErr
            throw CloudKitWebError.httpError(statusCode: 400, message: reason)
        }
        return first["recordChangeTag"] as? String
    }

    private func uploadAsset(recordType: String, fieldName: String, data: Data) async throws -> [String: Any] {
        let tokenResp = try await postJSON("assets/upload", body: [
            "zoneID": ["zoneName": Self.zoneName],
            "tokens": [[
                "recordType": recordType,
                "fieldName": fieldName
            ]]
        ])
        guard let tokens = tokenResp["tokens"] as? [[String: Any]],
              let first = tokens.first,
              let urlStr = first["url"] as? String,
              let uploadURL = URL(string: urlStr) else {
            throw CloudKitWebError.invalidResponse("Missing asset upload URL from CloudKit.")
        }

        var req = URLRequest(url: uploadURL)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        let (respData, status) = try await http.send(req)
        guard (200..<300).contains(status),
              let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
              let singleFile = obj["singleFile"] as? [String: Any] else {
            throw CloudKitWebError.httpError(statusCode: status, message: "Asset binary upload failed.")
        }
        return singleFile
    }

    // MARK: - HTTP & Parsing Helpers

    private static let strictQueryAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    private func endpointURL(_ path: String, database: String = "private") throws -> URL {
        let base = "\(Self.baseHost)/database/1/\(config.containerIdentifier)/\(config.environment.rawValue)/\(database)/\(path)"
        guard var comps = URLComponents(string: base) else {
            throw CloudKitWebError.invalidResponse("Malformed CloudKit endpoint URL.")
        }
        // Apple CloudKit Web Services requires `+`, `/`, and `=` in `ckWebAuthToken` to be percent-encoded
        // (Foundation's default `URLQueryItem` leaves `+` unencoded, which CloudKit decodes as space -> 421).
        let encAPI = config.apiToken.addingPercentEncoding(withAllowedCharacters: Self.strictQueryAllowed) ?? config.apiToken
        var queryParts = ["ckAPIToken=\(encAPI)"]
        if let webToken = config.webAuthToken, !webToken.isEmpty {
            let encWeb = webToken.addingPercentEncoding(withAllowedCharacters: Self.strictQueryAllowed) ?? webToken
            queryParts.append("ckWebAuthToken=\(encWeb)")
        }
        comps.percentEncodedQuery = queryParts.joined(separator: "&")
        guard let url = comps.url else {
            throw CloudKitWebError.invalidResponse("Could not encode CloudKit URL.")
        }
        return url
    }

    private func postJSON(_ path: String, body: [String: Any]) async throws -> [String: Any] {
        let url = try endpointURL(path)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, status) = try await http.send(req)

        if status == 421 {
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let redir = obj["redirectURL"] as? String,
               let redirURL = URL(string: redir),
               Self.isTrustedAppleAuthURL(redirURL) {
                throw CloudKitWebError.signInRequired(redirectURL: redirURL)
            }
            throw CloudKitWebError.httpError(statusCode: 421, message: "Apple ID sign-in expired. Please sign in again.")
        }
        if status == 429 || status == 503 {
            let retryAfter: Int = {
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let secs = obj["retryAfter"] as? Int, secs > 0 {
                    return secs
                }
                return 30
            }()
            throw CloudKitWebError.rateLimited(retryAfterSeconds: retryAfter)
        }
        guard (200..<300).contains(status) else {
            throw CloudKitWebError.httpError(statusCode: status, message: extractServerError(data))
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudKitWebError.invalidResponse("Expected JSON object from \(path).")
        }
        return json
    }

    private func downloadBytes(from url: URL) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        let (data, status) = try await http.send(req)
        guard (200..<300).contains(status) else {
            throw CloudKitWebError.httpError(statusCode: status, message: "Failed to download CloudKit asset.")
        }
        return data
    }

    private func extractServerError(_ data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let reason = obj["reason"] as? String { return reason }
            if let code = obj["serverErrorCode"] as? String { return code }
        }
        return String(data: data.prefix(200), encoding: .utf8) ?? "Unknown error"
    }

    private func stringField(_ name: String, in fields: [String: [String: Any]]) -> String? {
        fields[name]?["value"] as? String
    }

    private func intField(_ name: String, in fields: [String: [String: Any]]) -> Int64? {
        if let n = fields[name]?["value"] as? Int64 { return n }
        if let n = fields[name]?["value"] as? Int { return Int64(n) }
        if let n = fields[name]?["value"] as? NSNumber { return n.int64Value }
        return nil
    }

    private func assetDownloadURL(_ name: String, in fields: [String: [String: Any]]) -> URL? {
        guard let val = fields[name]?["value"] as? [String: Any],
              let urlStr = val["downloadURL"] as? String else { return nil }
        return URL(string: urlStr)
    }

    private func snapshotsEqual(_ a: SyncNoteSnapshot, _ b: SyncNoteSnapshot) -> Bool {
        a.body == b.body && a.title == b.title && a.pinned == b.pinned
            && a.archived == b.archived && a.trashed == b.trashed
            && a.deleted == b.deleted && a.readOnly == b.readOnly
            && a.locked == b.locked && a.cipher == b.cipher
            && a.conflictOf == b.conflictOf
    }

    private func loadAllLocalNotes(engine: EngramEngine) async throws -> [Note] {
        var seen = Set<String>()
        var notes: [Note] = []
        for section in [LibrarySection.notes, .archive, .trash] {
            let summaries = try await engine.reader.listNotes(section: section)
            for s in summaries where seen.insert(s.id).inserted {
                if let n = try await engine.reader.fetchNote(id: s.id) {
                    notes.append(n)
                }
            }
        }
        return notes
    }

    private func loadChangeTags(from url: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return map
    }

    private func saveChangeTags(_ tags: [String: String], to url: URL) {
        if let data = try? JSONEncoder().encode(tags) {
            try? data.write(to: url, options: [.atomic])
        }
    }
}
