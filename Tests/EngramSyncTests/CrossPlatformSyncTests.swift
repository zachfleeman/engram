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
}
