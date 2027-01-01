import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import EngramCore
@testable import EngramSync

// MARK: - In-Memory Mock CloudKit Web Services Server

private final class MockCloudKitWebServer: CloudKitWebHTTPClient, @unchecked Sendable {
    struct StoredRecord {
        var recordType: String
        var recordName: String
        var changeTag: String
        var fields: [String: Any]
        var deleted: Bool
    }

    private let lock = NSLock()
    var requireSignIn = false
    var records: [String: StoredRecord] = [:]
    var uploadedAssets: [String: Data] = [:]
    var nextAssetID = 1
    var nextChangeCounter = 1
    var zoneCreated = false

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        guard let url = request.url else { return (Data(), 400) }
        let path = url.path

        if requireSignIn && !(url.query?.contains("ckWebAuthToken=valid%2Bsession%2Fabc%3D%3D") ?? false) {
            let payload: [String: Any] = [
                "serverErrorCode": "AUTHENTICATION_REQUIRED",
                "redirectURL": "https://idmsa.apple.com/IDMSWebAuth/signin?appIdKey=test"
            ]
            return (try JSONSerialization.data(withJSONObject: payload), 421)
        }

        // Asset download
        if request.httpMethod == "GET" && path.hasPrefix("/asset-download/") {
            let id = String(path.dropFirst("/asset-download/".count))
            let data = lock.withLock { uploadedAssets[id] }
            if let data { return (data, 200) }
            return (Data(), 404)
        }

        // Asset binary upload
        if request.httpMethod == "POST" && path.hasPrefix("/asset-upload/") {
            let id = String(path.dropFirst("/asset-upload/".count))
            let body = request.httpBody ?? Data()
            lock.withLock { uploadedAssets[id] = body }
            let receipt: [String: Any] = [
                "singleFile": [
                    "fileChecksum": "chk-\(id)",
                    "downloadURL": "https://mock.icloud.local/asset-download/\(id)",
                    "size": body.count
                ]
            ]
            return (try JSONSerialization.data(withJSONObject: receipt), 200)
        }

        if path.hasSuffix("/users/caller") {
            guard path.contains("/public/users/caller") else {
                return (Data("{\"serverErrorCode\":\"BAD_REQUEST\"}".utf8), 400)
            }
            let payload: [String: Any] = ["userRecordName": "_user123"]
            return (try JSONSerialization.data(withJSONObject: payload), 200)
        }

        if path.hasSuffix("/zones/modify") {
            lock.withLock { zoneCreated = true }
            let payload: [String: Any] = ["zones": [["zoneID": ["zoneName": "EngramZone"]]]]
            return (try JSONSerialization.data(withJSONObject: payload), 200)
        }

        if path.hasSuffix("/assets/upload") {
            let aid = lock.withLock { () -> String in
                let cur = nextAssetID
                nextAssetID += 1
                return "asset-\(cur)"
            }
            let payload: [String: Any] = [
                "tokens": [["url": "https://mock.icloud.local/asset-upload/\(aid)"]]
            ]
            return (try JSONSerialization.data(withJSONObject: payload), 200)
        }

        if path.hasSuffix("/records/modify") {
            guard let body = request.httpBody,
                  let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let ops = obj["operations"] as? [[String: Any]] else {
                return (Data(), 400)
            }
            var saved: [[String: Any]] = []
            lock.withLock {
                for op in ops {
                    guard let rec = op["record"] as? [String: Any],
                          let rName = rec["recordName"] as? String,
                          let rType = rec["recordType"] as? String else { continue }
                    let fields = (rec["fields"] as? [String: Any]) ?? [:]
                    let tag = "tag-\(nextChangeCounter)"
                    nextChangeCounter += 1
                    records[rName] = StoredRecord(
                        recordType: rType,
                        recordName: rName,
                        changeTag: tag,
                        fields: fields,
                        deleted: false
                    )
                    saved.append([
                        "recordName": rName,
                        "recordType": rType,
                        "recordChangeTag": tag
                    ])
                }
            }
            return (try JSONSerialization.data(withJSONObject: ["records": saved]), 200)
        }

        if path.hasSuffix("/changes/zone") {
            let (recs, tok) = lock.withLock { () -> ([[String: Any]], String) in
                let arr: [[String: Any]] = records.values.map { r in
                    [
                        "recordName": r.recordName,
                        "recordType": r.recordType,
                        "recordChangeTag": r.changeTag,
                        "deleted": r.deleted,
                        "fields": r.fields
                    ]
                }
                return (arr, "sync-token-\(nextChangeCounter)")
            }
            let payload: [String: Any] = [
                "zones": [[
                    "zoneID": ["zoneName": "EngramZone"],
                    "syncToken": tok,
                    "moreComing": false,
                    "records": recs
                ]]
            ]
            return (try JSONSerialization.data(withJSONObject: payload), 200)
        }

        return (Data(), 404)
    }
}

// MARK: - In-Memory Mock WebDAV Server

private final class MockWebDAVServer: WebDAVHTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    var files: [String: Data] = [:]
    var collections: Set<String> = ["/"]

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        guard let url = request.url else { return (Data(), 400) }
        let path = url.path
        let method = request.httpMethod ?? "GET"

        switch method {
        case "MKCOL":
            let norm = path.hasSuffix("/") ? path : path + "/"
            let already = lock.withLock { () -> Bool in
                let exists = collections.contains(norm)
                collections.insert(norm)
                return exists
            }
            return (Data(), already ? 405 : 201)

        case "PUT":
            let body = request.httpBody ?? Data()
            lock.withLock { files[path] = body }
            return (Data(), 201)

        case "GET":
            let found = lock.withLock { files[path] }
            if let found { return (found, 200) }
            return (Data(), 404)

        case "PROPFIND":
            let prefix = path.hasSuffix("/") ? path : path + "/"
            let matching = lock.withLock {
                files.keys.filter { key in
                    key.hasPrefix(prefix) && !key.dropFirst(prefix.count).contains("/")
                }.sorted()
            }
            var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><d:multistatus xmlns:d=\"DAV:\">"
            xml += "<d:response><d:href>\(prefix)</d:href></d:response>"
            for item in matching {
                xml += "<d:response><d:href>\(item)</d:href></d:response>"
            }
            xml += "</d:multistatus>"
            return (Data(xml.utf8), 207)

        default:
            return (Data(), 405)
        }
    }
}

// MARK: - Cross-Platform Sync Tests

@Suite("Cross-Platform Sync (CloudKit Web & E2EE WebDAV)")
struct CrossPlatformSyncTests {
    private func makeTempEngine(_ label: String) throws -> (EngramEngine, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-xplat-\(label)-\(UUID().uuidString)", isDirectory: true)
        let engine = try EngramEngine(dataDirectory: dir)
        return (engine, dir)
    }

    @Test func cloudKitWebAuthChallengeAndTokenExtraction() async throws {
        let server = MockCloudKitWebServer()
        server.requireSignIn = true
        let adapter = CloudKitWebSyncAdapter(
            config: CloudKitWebConfig(apiToken: "test-api-token", webAuthToken: nil),
            http: server
        )

        let status = try await adapter.checkAuthentication()
        if case let .signInRequired(redir) = status {
            #expect(redir.host == "idmsa.apple.com")
        } else {
            Issue.record("Expected signInRequired when unauthenticated")
        }

        let callback = URL(string: "https://engram.local/cloudkit-auth?ckWebAuthToken=valid%2Bsession%2Fabc%3D%3D&foo=bar")!
        let extracted = CloudKitWebSyncAdapter.extractWebAuthToken(from: callback)
        #expect(extracted == "valid+session/abc==")

        await adapter.updateConfig(CloudKitWebConfig(apiToken: "test-api-token", webAuthToken: extracted))
        let authed = try await adapter.checkAuthentication()
        #expect(authed == .signedIn(userRecordName: "_user123"))
    }

    @Test func cloudKitWebTwoDevicesSyncUnlockedLockedNotesVaultKeysAndTags() async throws {
        let (engineA, dirA) = try makeTempEngine("ckweb-a")
        let (engineB, dirB) = try makeTempEngine("ckweb-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let server = MockCloudKitWebServer()
        let config = CloudKitWebConfig(apiToken: "tok", webAuthToken: "valid-session")
        let adapterA = CloudKitWebSyncAdapter(config: config, http: server, deviceID: "linux-a")
        let adapterB = CloudKitWebSyncAdapter(config: config, http: server, deviceID: "linux-b")

        // Device A creates an unlocked note, a pinned tag, and an encrypted locked note
        let plain = try await engineA.createNote(body: "# Hello CloudKit\n\nSynced from Linux.\n\n#sync/test", pinned: true)
        try await engineA.writer.setTagPinned(path: "sync/test", pinned: true)

        let (keyRec, dataKey) = try VaultCrypto.createVaultKey(password: "correct horse", iterations: VaultCrypto.fastTestIterations)
        try await engineA.writer.saveVaultKey(keyRec)
        let secret = try await engineA.createNote(body: "# Top Secret\n\nZero knowledge payload.")
        try await engineA.writer.lockNote(id: secret.id, keyID: keyRec.keyID, dataKey: dataKey, blobStore: engineA.blobStore)

        let repA = try await adapterA.sync(engine: engineA)
        #expect(repA.pushed == 2)
        #expect(repA.vaultKeysSynced == 1)

        // Device B pulls everything directly from CloudKit Web Services
        let repB = try await adapterB.sync(engine: engineB)
        #expect(repB.pulled == 2)
        #expect(repB.vaultKeysSynced == 1)

        let pulledPlain = try await engineB.reader.fetchNote(id: plain.id)
        #expect(pulledPlain?.title == "Hello CloudKit")
        #expect(pulledPlain?.body.contains("Synced from Linux.") == true)
        #expect(pulledPlain?.pinned == true)

        let pulledSecret = try await engineB.reader.fetchNote(id: secret.id)
        #expect(pulledSecret?.locked == true)
        let pulledKeys = try await engineB.reader.listVaultKeys()
        #expect(pulledKeys.count == 1)
        let unwrappedKey = try VaultCrypto.unwrapDataKey(record: pulledKeys[0], password: "correct horse")
        let opened = try VaultCrypto.openNotePayload(pulledSecret!.cipher!, using: unwrappedKey)
        #expect(opened.body.contains("Zero knowledge payload."))
    }

    @Test func cloudKitWebInitialSyncPrunesUntouchedStarterNotesWithoutDuplicating() async throws {
        let (engineA, dirA) = try makeTempEngine("ckweb-dedup-a")
        let (engineB, dirB) = try makeTempEngine("ckweb-dedup-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let server = MockCloudKitWebServer()
        let config = CloudKitWebConfig(apiToken: "tok", webAuthToken: "valid+session/abc==")
        let adapterA = CloudKitWebSyncAdapter(config: config, http: server, deviceID: "mac")
        let adapterB = CloudKitWebSyncAdapter(config: config, http: server, deviceID: "linux")

        // Device A already has a note in iCloud
        let remoteWelcome = try await engineA.createNote(body: "# Welcome to Engram\n\nExisting cloud note.")
        _ = try await adapterA.sync(engine: engineA)

        // Device B seeded fresh local starter notes before user signed into iCloud
        _ = try await engineB.writer.createNote(
            id: "00000000-0000-4000-8000-000000000001",
            body: "# Welcome to Engram\n\nInstall Engram on Linux\n\n#getting-started #guides/welcome"
        )
        _ = try await engineB.writer.createNote(
            id: "00000000-0000-4000-8000-000000000002",
            body: "# Keyboard Shortcuts\n\nBack to [[Welcome to Engram]].\n\n#getting-started #guides/shortcuts"
        )

        let repB = try await adapterB.sync(engine: engineB)
        #expect(repB.pulled == 1)
        #expect(repB.pushed == 0)

        let notesOnB = try await engineB.reader.listNotes(section: .notes)
        #expect(notesOnB.count == 1)
        #expect(notesOnB.first?.id == remoteWelcome.id)
    }

    @Test func webDAVEndToEndEncryptedTwoDeviceSyncAndWrongPassphraseRejection() async throws {
        let (engineA, dirA) = try makeTempEngine("dav-a")
        let (engineB, dirB) = try makeTempEngine("dav-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let server = MockWebDAVServer()
        let configA = WebDAVSyncConfig(
            serverURL: "https://dav.example.com/engram",
            username: "zach",
            password: "secret",
            encryptionPassphrase: "ultra-secret-sync-passphrase"
        )
        let adapterA = WebDAVSyncAdapter(config: configA, http: server, deviceID: "mac", kdfIterations: VaultCrypto.fastTestIterations)

        let note = try await engineA.createNote(body: "# Private Journal\n\nNever readable by the WebDAV host.")
        let repA = try await adapterA.sync(engine: engineA)
        #expect(repA.pushed == 1)

        // Confirm zero plaintext leaked onto the mock WebDAV server
        for (path, data) in server.files where path.contains("/notes/") {
            let asText = String(data: data, encoding: .utf8) ?? ""
            #expect(!asText.contains("Private Journal"))
            #expect(!asText.contains("Never readable"))
        }

        // Wrong passphrase must be rejected cleanly
        let wrongConfig = WebDAVSyncConfig(
            serverURL: "https://dav.example.com/engram",
            username: "zach",
            password: "secret",
            encryptionPassphrase: "wrong-passphrase"
        )
        let wrongAdapter = WebDAVSyncAdapter(config: wrongConfig, http: server, deviceID: "linux", kdfIterations: VaultCrypto.fastTestIterations)
        await #expect(throws: EngramError.invalidPassword) {
            _ = try await wrongAdapter.sync(engine: engineB)
        }

        // Correct passphrase decrypts and converges on Device B
        let adapterB = WebDAVSyncAdapter(config: configA, http: server, deviceID: "linux", kdfIterations: VaultCrypto.fastTestIterations)
        let repB = try await adapterB.sync(engine: engineB)
        #expect(repB.pulled == 1)

        let pulled = try await engineB.reader.fetchNote(id: note.id)
        #expect(pulled?.title == "Private Journal")
        #expect(pulled?.body.contains("Never readable by the WebDAV host.") == true)
    }

    @Test func webDAVXMLHrefParserHandlesNamespacesAndSubpaths() {
        let xml = """
        <D:multistatus xmlns:D="DAV:">
          <D:response><D:href>/remote.php/dav/files/zach/engram/notes/</D:href></D:response>
          <D:response><D:href>/remote.php/dav/files/zach/engram/notes/abc-123.enc</D:href></D:response>
          <d:response><d:href>/remote.php/dav/files/zach/engram/notes/def-456.json</d:href></d:response>
        </D:multistatus>
        """
        let files = WebDAVSyncAdapter.parseWebDAVHrefs(xml: xml, collectionPath: "/remote.php/dav/files/zach/engram/notes")
        #expect(files == ["abc-123.enc", "def-456.json"])
    }

    // MARK: - Security Hardening Regression Tests (C1, C2, H2, H9, M2, M3)

    @Test func webDAVBlocksPlaintextDowngradePinTamperingCorruptManifestSwapAndCleartextHTTP() async throws {
        let (engineA, dirA) = try makeTempEngine("dav-sec-a")
        let (engineB, dirB) = try makeTempEngine("dav-sec-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        // M3: cleartext http:// non-loopback rejected by default
        let server = MockWebDAVServer()
        let insecureAdapter = WebDAVSyncAdapter(
            config: WebDAVSyncConfig(serverURL: "http://dav.example.com/engram", encryptionPassphrase: "pw"),
            http: server,
            kdfIterations: VaultCrypto.fastTestIterations
        )
        await #expect(throws: Error.self) {
            _ = try await insecureAdapter.sync(engine: engineA)
        }

        // Establish v2 E2EE sync & pin on Device A
        let cfg = WebDAVSyncConfig(
            serverURL: "https://dav.example.com/engram",
            username: "zach",
            password: "secret",
            encryptionPassphrase: "strong-sync-passphrase"
        )
        let adapterA = WebDAVSyncAdapter(config: cfg, http: server, deviceID: "mac", kdfIterations: VaultCrypto.fastTestIterations)
        let n1 = try await engineA.createNote(body: "# Alpha\n\nSecret note alpha.")
        let n2 = try await engineA.createNote(body: "# Beta\n\nSecret note beta.")
        _ = try await adapterA.sync(engine: engineA)

        // Verify manifest is v2 encrypted
        let manifestPath = "/engram/engram-manifest.json"
        let origManifestData = try #require(server.files[manifestPath])
        let manifestJSON = try JSONSerialization.jsonObject(with: origManifestData) as? [String: Any]
        #expect(manifestJSON?["version"] as? Int == 2)
        #expect(manifestJSON?["encrypted"] as? Bool == true)

        // C1 Attack 1: malicious server downgrades manifest to encrypted: false
        server.files[manifestPath] = Data(#"{"version":1,"encrypted":false}"#.utf8)
        await #expect(throws: Error.self) {
            _ = try await adapterA.sync(engine: engineA)
        }

        // C1 Attack 2: corrupt manifest JSON must fail hard and NOT be overwritten
        let corrupt = Data("{not-valid-json".utf8)
        server.files[manifestPath] = corrupt
        await #expect(throws: Error.self) {
            _ = try await adapterA.sync(engine: engineA)
        }
        #expect(server.files[manifestPath] == corrupt)

        // C1 Attack 3: tampered saltBase64 breaks local pin on Device A
        var tamperedObj = manifestJSON ?? [:]
        tamperedObj["saltBase64"] = VaultCrypto.randomBytes(32).base64EncodedString()
        server.files[manifestPath] = try JSONSerialization.data(withJSONObject: tamperedObj)
        await #expect(throws: Error.self) {
            _ = try await adapterA.sync(engine: engineA)
        }

        // Restore valid manifest, then test M2 ciphertext swap attack (copy n1.enc over n2.enc)
        server.files[manifestPath] = origManifestData
        let n1Cipher = try #require(server.files["/engram/notes/\(n1.id).enc"])
        server.files["/engram/notes/\(n2.id).enc"] = n1Cipher

        let adapterB = WebDAVSyncAdapter(config: cfg, http: server, deviceID: "linux", kdfIterations: VaultCrypto.fastTestIterations)
        await #expect(throws: Error.self) {
            _ = try await adapterB.sync(engine: engineB)
        }
    }

    @Test func folderSyncPreservesLockedNotesCiphertextAndSealedBlobsAcrossDevices() async throws {
        let (engineA, dirA) = try makeTempEngine("fs-lock-a")
        let (engineB, dirB) = try makeTempEngine("fs-lock-b")
        let syncRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-fs-lock-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
            try? FileManager.default.removeItem(at: syncRoot)
        }

        let adapterA = try FolderSyncAdapter(rootURL: syncRoot, deviceID: "dev-a")
        let adapterB = try FolderSyncAdapter(rootURL: syncRoot, deviceID: "dev-b")

        let (keyRec, dataKey) = try VaultCrypto.createVaultKey(password: "folder-lock-pw", iterations: VaultCrypto.fastTestIterations)
        try await engineA.writer.saveVaultKey(keyRec)

        let note = try await engineA.createNote(body: "# Locked Folder Note\n\nSecret body + image ![](pic.png)")
        let (blobHash, blobSize) = try engineA.blobStore.store(Data("FAKE_PNG_BYTES".utf8))
        _ = try await engineA.writer.registerAttachment(
            noteID: note.id, blobHash: blobHash, filename: "pic.png", mimeType: "image/png", size: blobSize
        )
        try await engineA.writer.lockNote(id: note.id, keyID: keyRec.keyID, dataKey: dataKey, blobStore: engineA.blobStore)

        // Device A pushes locked note + vault key + sealed blob
        let repA = try await adapterA.syncPersisted(engine: engineA)
        #expect(repA.pushed == 1)
        #expect(repA.blobsSynced >= 1)

        // Device B pulls -> MUST receive locked=true, intact cipher, keyID, and decryptable sealed attachment!
        let repB = try await adapterB.syncPersisted(engine: engineB)
        #expect(repB.pulled == 1)

        let pulledNote = try #require(try await engineB.reader.fetchNote(id: note.id))
        #expect(pulledNote.locked == true)
        #expect(pulledNote.body.isEmpty)
        let pulledCipher = try #require(pulledNote.cipher)

        let pulledKeys = try await engineB.reader.listVaultKeys()
        #expect(pulledKeys.count == 1)
        let unwrappedKey = try VaultCrypto.unwrapDataKey(record: pulledKeys[0], password: "folder-lock-pw")
        let payload = try VaultCrypto.openNotePayload(pulledCipher, using: unwrappedKey)
        #expect(payload.body.contains("Secret body + image"))
        #expect(payload.files.count == 1)

        let sealedBlobBytes = try engineB.blobStore.read(hash: payload.files[0].sealedBlobHash)
        let openedAttachment = try VaultCrypto.openBytes(sealedBlobBytes, using: unwrappedKey)
        #expect(openedAttachment == Data("FAKE_PNG_BYTES".utf8))

        // Second sync on Device B must NOT overwrite Device A's ciphertext with plaintext
        let repB2 = try await adapterB.syncPersisted(engine: engineB)
        #expect(repB2.conflictsCreated == 0)
    }

    @Test func cloudKitWebClearsServerBodyOnLockAndValidatesAuthURLs() async throws {
        let (engineA, dirA) = try makeTempEngine("ckweb-lock-clear")
        defer { try? FileManager.default.removeItem(at: dirA) }

        let server = MockCloudKitWebServer()
        let config = CloudKitWebConfig(apiToken: "tok", webAuthToken: "valid-session")
        let adapter = CloudKitWebSyncAdapter(config: config, http: server, deviceID: "linux-sec")

        // Step 1: Push unlocked note -> server holds plaintext body
        let note = try await engineA.createNote(body: "# Soon Locked\n\nPlaintext on iCloud initially.")
        _ = try await adapter.sync(engine: engineA)
        let initialFields = try #require(server.records[note.id]?.fields)
        let initialBodyVal = (initialFields["body"] as? [String: Any])?["value"] as? String
        #expect(initialBodyVal?.contains("Plaintext on iCloud") == true)

        // Step 2: Lock note and sync again -> adapter MUST explicitly send NSNull() for "body"
        let (keyRec, dataKey) = try VaultCrypto.createVaultKey(password: "ck-lock-pw", iterations: VaultCrypto.fastTestIterations)
        try await engineA.writer.saveVaultKey(keyRec)
        try await engineA.writer.lockNote(id: note.id, keyID: keyRec.keyID, dataKey: dataKey, blobStore: engineA.blobStore)

        _ = try await adapter.sync(engine: engineA)
        let lockedFields = try #require(server.records[note.id]?.fields)
        let bodyField = lockedFields["body"] as? [String: Any]
        #expect(bodyField?["value"] is NSNull)
        #expect((lockedFields["locked"] as? [String: Any])?["value"] as? Int == 1)

        // H9: Auth redirect & callback domain validation
        #expect(CloudKitWebSyncAdapter.isTrustedAppleAuthURL(URL(string: "https://idmsa.apple.com/IDMSWebAuth/signin")!))
        #expect(!CloudKitWebSyncAdapter.isTrustedAppleAuthURL(URL(string: "http://idmsa.apple.com/IDMSWebAuth/signin")!))
        #expect(!CloudKitWebSyncAdapter.isTrustedAppleAuthURL(URL(string: "https://evil.example/idmsa.apple.com")!))
        #expect(CloudKitWebSyncAdapter.extractWebAuthToken(from: URL(string: "https://evil.example/?ckWebAuthToken=stolen")!) == nil)
        #expect(CloudKitWebSyncAdapter.extractWebAuthToken(from: URL(string: "https://engram.local/cloudkit-auth?ckWebAuthToken=ok123")!) == "ok123")
    }

    @Test func adaptiveSyncPollPolicyScalesCadenceByFocusIdleAndErrors() {
        let policy = AdaptiveSyncPollPolicy()

        // iCloud focused: 5s active -> 15s warm idle -> 45s deep idle
        #expect(policy.nextIntervalMs(mode: .icloud, isFocused: true, secondsSinceActivity: 0, consecutiveErrors: 0) == 5_000)
        #expect(policy.nextIntervalMs(mode: .icloud, isFocused: true, secondsSinceActivity: 59, consecutiveErrors: 0) == 5_000)
        #expect(policy.nextIntervalMs(mode: .icloud, isFocused: true, secondsSinceActivity: 60, consecutiveErrors: 0) == 15_000)
        #expect(policy.nextIntervalMs(mode: .icloud, isFocused: true, secondsSinceActivity: 299, consecutiveErrors: 0) == 15_000)
        #expect(policy.nextIntervalMs(mode: .icloud, isFocused: true, secondsSinceActivity: 300, consecutiveErrors: 0) == 45_000)

        // iCloud unfocused: 15s recently unfocused -> 45s background warm -> 120s deep background
        #expect(policy.nextIntervalMs(mode: .icloud, isFocused: false, secondsSinceActivity: 30, consecutiveErrors: 0) == 15_000)
        #expect(policy.nextIntervalMs(mode: .icloud, isFocused: false, secondsSinceActivity: 120, consecutiveErrors: 0) == 45_000)
        #expect(policy.nextIntervalMs(mode: .icloud, isFocused: false, secondsSinceActivity: 600, consecutiveErrors: 0) == 120_000)

        // Error exponential backoff caps at 120s
        #expect(policy.nextIntervalMs(mode: .icloud, isFocused: true, secondsSinceActivity: 0, consecutiveErrors: 1) == 15_000)
        #expect(policy.nextIntervalMs(mode: .icloud, isFocused: true, secondsSinceActivity: 0, consecutiveErrors: 2) == 30_000)
        #expect(policy.nextIntervalMs(mode: .icloud, isFocused: true, secondsSinceActivity: 0, consecutiveErrors: 3) == 60_000)
        #expect(policy.nextIntervalMs(mode: .icloud, isFocused: true, secondsSinceActivity: 0, consecutiveErrors: 4) == 120_000)
        #expect(policy.nextIntervalMs(mode: .icloud, isFocused: true, secondsSinceActivity: 0, consecutiveErrors: 9) == 120_000)

        // Non-iCloud modes relax gracefully when idle/backgrounded
        #expect(policy.nextIntervalMs(mode: .webdav, isFocused: true, secondsSinceActivity: 10, consecutiveErrors: 0) == 15_000)
        #expect(policy.nextIntervalMs(mode: .webdav, isFocused: true, secondsSinceActivity: 400, consecutiveErrors: 0) == 45_000)
        #expect(policy.nextIntervalMs(mode: .folderSync, isFocused: false, secondsSinceActivity: 60, consecutiveErrors: 0) == 60_000)
        #expect(policy.nextIntervalMs(mode: .folderSync, isFocused: false, secondsSinceActivity: 700, consecutiveErrors: 0) == 120_000)
        #expect(policy.nextIntervalMs(mode: .none, isFocused: true, secondsSinceActivity: 0, consecutiveErrors: 0) == 60_000)
    }

    @Test func cloudKitWebSelfEchoDuringPollingNeverCreatesConflictCopy() async throws {
        let (engineA, dirA) = try makeTempEngine("ckweb-selfecho")
        defer { try? FileManager.default.removeItem(at: dirA) }

        let server = MockCloudKitWebServer()
        let config = CloudKitWebConfig(apiToken: "tok", webAuthToken: "valid-session")
        // Default nil deviceID resolves a stable unique per-directory device ID
        let adapter1 = CloudKitWebSyncAdapter(config: config, http: server)

        // 1. Push initial draft to iCloud
        let note = try await engineA.createNote(body: "Si")
        let rep1 = try await adapter1.sync(engine: engineA)
        #expect(rep1.pushed == 1)
        #expect(rep1.conflictsCreated == 0)

        // Verify persisted unique deviceID was written onto the record
        let pushedDeviceID = ((server.records[note.id]?.fields["deviceID"] as? [String: Any])?["value"] as? String) ?? ""
        #expect(SyncDeviceIdentity.isUniqueDeviceID(pushedDeviceID))

        // 2. Edit locally, then clear local sync token + base so the next sync pulls back our own
        // earlier "Si" record from the server (simulating an out-of-order poll echo across restart!)
        _ = try await engineA.updateNoteBody(id: note.id, body: "# Sophia's Birthday List")
        try? FileManager.default.removeItem(at: dirA.appendingPathComponent("cloudkit_web_sync_token.txt"))
        try await engineA.writer.saveSyncBaseMetadata(
            remote: CloudKitWebSyncAdapter.remoteName, entityKind: "note", entityID: note.id, baseMeta: ""
        )

        let adapter2 = CloudKitWebSyncAdapter(config: config, http: server)
        let rep2 = try await adapter2.sync(engine: engineA)
        #expect(rep2.conflictsCreated == 0)
        #expect(rep2.pushed == 1)

        let notes = try await engineA.reader.listNotes(section: .notes)
        #expect(notes.count == 1)
        #expect((try await engineA.reader.fetchNote(id: note.id))?.body == "# Sophia's Birthday List")
    }
}
