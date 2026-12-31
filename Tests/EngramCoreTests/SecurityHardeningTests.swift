import Foundation
import Testing
@testable import EngramCore

@Suite("Security Hardening Regression Tests")
struct SecurityHardeningTests {
    private func makeTempDir(_ label: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-sec-\(label)-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: - H3: Plaintext scrubbing across sync_base, vault_files, revisions & remote lock

    @Test func lockNoteAndRemoteLockScrubSyncBaseVaultFilesAndRevisions() async throws {
        let dir = makeTempDir("h3-scrub")
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = try EngramEngine(dataDirectory: dir)
        let secret = "ULTRA_SECRET_SCRUB_SENTINEL_8831"
        let note = try await engine.createNote(body: "# Classified\n\n\(secret)\n\n#ops")

        // Populate revision history, sync_base (base_body + base_meta), and vault_files (base_body)
        _ = try await engine.writer.createRevisionSnapshot(noteID: note.id, nowMs: Note.nowMs())
        try await engine.writer.saveSyncBaseMetadata(
            remote: "folder",
            entityKind: "note",
            entityID: note.id,
            baseMeta: "{\"body\":\"\(secret)\"}"
        )
        try await engine.writer.saveSyncSystemFields(
            remote: "cloudkit",
            entityKind: "note",
            entityID: note.id,
            systemFields: Data("sys".utf8),
            baseBody: note.body
        )
        try await engine.writer.upsertVaultFile(VaultFileRecord(
            noteID: note.id,
            relPath: "Classified.md",
            mtimeNs: Note.nowMs(),
            size: Int64(note.body.utf8.count),
            contentSHA256: "abc",
            baseBody: note.body,
            baseHash: "abc"
        ))

        // Lock locally -> must scrub sync_base, vault_files, and plaintext revisions + WAL
        let (keyRec, dataKey) = try VaultCrypto.createVaultKey(password: "pw-h3-test", iterations: VaultCrypto.fastTestIterations)
        try await engine.writer.saveVaultKey(keyRec)
        try await engine.writer.lockNote(id: note.id, keyID: keyRec.keyID, dataKey: dataKey, blobStore: engine.blobStore)

        let metaAfterLock = try await engine.reader.fetchAllSyncBaseMetadata(remote: "folder", entityKind: "note")
        #expect(metaAfterLock[note.id] == nil)
        let vfAfterLock = try await engine.reader.fetchVaultFile(noteID: note.id)
        #expect(vfAfterLock?.baseBody == nil)

        // Verify raw SQLite DB and WAL contain zero occurrences of pre-lock plaintext
        let dbBytes = try Data(contentsOf: dir.appendingPathComponent("engram.db"))
        #expect(dbBytes.range(of: Data(secret.utf8)) == nil)
        if let walBytes = try? Data(contentsOf: dir.appendingPathComponent("engram.db-wal")) {
            #expect(walBytes.range(of: Data(secret.utf8)) == nil)
        }

        // Also verify remote lock via applyRemoteNoteState scrubs existing local plaintext revisions & sync_base
        let remoteSecret = "REMOTE_LOCK_PLAINTEXT_SENTINEL_4492"
        let note2 = try await engine.createNote(body: "# Remote Lock Test\n\n\(remoteSecret)")
        _ = try await engine.writer.createRevisionSnapshot(noteID: note2.id, nowMs: Note.nowMs())
        try await engine.writer.saveSyncBaseMetadata(
            remote: "folder",
            entityKind: "note",
            entityID: note2.id,
            baseMeta: "{\"body\":\"\(remoteSecret)\"}"
        )
        try await engine.writer.saveSyncSystemFields(
            remote: "cloudkit",
            entityKind: "note",
            entityID: note2.id,
            systemFields: Data("sys2".utf8),
            baseBody: note2.body
        )
        let sealed = try VaultCrypto.sealNotePayload(SealedNotePayload(body: note2.body), using: dataKey)
        try await engine.writer.applyRemoteNoteState(
            id: note2.id,
            title: note2.title,
            body: "",
            createdAt: note2.createdAt,
            modifiedAt: Note.nowMs() + 1000,
            pinned: false,
            pinnedInTags: [],
            archived: false,
            trashed: false,
            deleted: false,
            readOnly: false,
            locked: true,
            cipher: sealed,
            keyID: keyRec.keyID,
            conflictOf: nil,
            fieldVersions: ["body": 2]
        )
        let revsAfterRemoteLock = try await engine.reader.listRevisions(noteID: note2.id)
        #expect(revsAfterRemoteLock.isEmpty)
        let metaAfterRemoteLock = try await engine.reader.fetchAllSyncBaseMetadata(remote: "folder", entityKind: "note")
        #expect(metaAfterRemoteLock[note2.id] == nil)
        let dbBytes2 = try Data(contentsOf: dir.appendingPathComponent("engram.db"))
        #expect(dbBytes2.range(of: Data(remoteSecret.utf8)) == nil)

        // Verify saveSyncSystemFields clears base_body when nil is passed (no COALESCE retention)
        let clearSentinel = "OLD_SYNC_BASE_BODY_SENTINEL_5512"
        let note3 = try await engine.createNote(body: "# Clear Test\n\nTemp body")
        try await engine.writer.saveSyncSystemFields(remote: "cloudkit", entityKind: "note", entityID: note3.id, systemFields: Data(), baseBody: clearSentinel)
        try await engine.writer.saveSyncSystemFields(remote: "cloudkit", entityKind: "note", entityID: note3.id, systemFields: Data(), baseBody: nil)
        let sysFields = try await engine.reader.fetchSyncSystemFields(remote: "cloudkit", entityKind: "note", entityID: note3.id)
        #expect(sysFields != nil)
        try await engine.writer.permanentlyDeleteNote(id: note3.id)
        let sysAfterDelete = try await engine.reader.fetchSyncSystemFields(remote: "cloudkit", entityKind: "note", entityID: note3.id)
        #expect(sysAfterDelete == nil)
    }

    // MARK: - H5: VaultKeyRecord overwrite protection

    @Test func saveRemoteVaultKeyRefusesToOverwriteExistingLocalKey() async throws {
        let dir = makeTempDir("h5-vaultkey")
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = try EngramEngine(dataDirectory: dir)
        let (legit, _) = try VaultCrypto.createVaultKey(password: "good-password", iterations: VaultCrypto.fastTestIterations)
        try await engine.writer.saveVaultKey(legit)

        // Attacker injects a malicious VaultKeyRecord colliding on the exact same keyID
        var forged = legit
        forged.wrappedKey = Data(repeating: 0xAA, count: 64)
        forged.salt = Data(repeating: 0xBB, count: 32)
        forged.modifiedAt = legit.modifiedAt + 60_000

        try await engine.writer.saveRemoteVaultKey(forged)

        let keys = try await engine.reader.listVaultKeys()
        #expect(keys.count == 1)
        #expect(keys[0].wrappedKey == legit.wrappedKey)
        #expect(keys[0].salt == legit.salt)
        _ = try VaultCrypto.unwrapDataKey(record: keys[0], password: "good-password")
    }

    // MARK: - H6: ExportEngine XSS/breakout, CSP, MIME validation & Theme hex validation

    @Test func exportEngineBlocksAttributeBreakoutMaliciousMimeAndAddsCSP() throws {
        let dir = makeTempDir("h6-export")
        defer { try? FileManager.default.removeItem(at: dir) }
        let blobStore = try BlobStore(dataDirectory: dir)
        let (hash, size) = try blobStore.store(Data([0x89, 0x50, 0x4E, 0x47]))

        let hostileAtt = AttachmentRecord(
            noteID: "n1",
            blobHash: hash,
            filename: "pic.png",
            mimeType: "image/png\" onload=\"alert(1)",
            kind: .image,
            size: size
        )
        let note = Note(
            id: "n1",
            title: "XSS Test",
            body: """
            # XSS Test

            ![x]([[a onerror=alert(1)]])
            [evil](javascript:alert(1))
            ![img](pic.png)
            """
        )

        let html = ExportEngine.toHTML(
            note: note,
            attachments: [hostileAtt],
            blobStore: blobStore,
            options: ExportOptions(convertWikiLinksToHTML: true, embedImagesBase64: true)
        )

        #expect(html.contains("Content-Security-Policy"))
        #expect(!html.contains("javascript:alert"))
        #expect(!html.contains("onload=\"alert(1)\""))
        // Wiki-link inside image src must NOT break out into an <a href> tag inside <img src="...">
        #expect(!html.contains("<img src=\"<a href="))
        // Safe fallback MIME (image/png from filename) was used instead of injected MIME string
        #expect(html.contains("data:image/png;base64,"))
    }

    @Test func customThemesRejectNonHexCSSInjectionPayloads() throws {
        let dir = makeTempDir("h6-theme")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var badTheme = EngramTheme.graphite
        badTheme.id = "evil-css-theme"
        badTheme.name = "Evil"
        badTheme.palette.editorBg = "#FFFFFF; }</style><script>alert(1)</script>"

        let badData = try JSONEncoder().encode(badTheme)
        try badData.write(to: dir.appendingPathComponent("evil.json"))

        let loaded = EngramTheme.loadAll(customThemesDirectory: dir)
        #expect(!loaded.contains(where: { $0.id == "evil-css-theme" }))
    }

    // MARK: - H7: Filename traversal, tag hierarchy containment & symlink escape guard

    @Test func sanitizeFilenameAndImportSymlinkGuardsPreventTraversal() async throws {
        #expect(ExportEngine.sanitizeFilename("..") == "Untitled")
        #expect(ExportEngine.sanitizeFilename(".") == "Untitled")
        #expect(ExportEngine.sanitizeFilename(".../...") == "Untitled")
        #expect(BlobStore.sanitizeFilename("..") == "attachment.bin")
        #expect(BlobStore.sanitizeFilename(".") == "attachment.bin")
        #expect(BlobStore.sanitizeFilename("../../.ssh/id_ed25519") == "id_ed25519")

        // Create import_root, sibling import_root_secret, and an escaping symlink
        let base = makeTempDir("h7-symlink")
        defer { try? FileManager.default.removeItem(at: base) }
        let importRoot = base.appendingPathComponent("vault", isDirectory: true)
        let siblingDir = base.appendingPathComponent("vault_secret", isDirectory: true)
        let dbDir = base.appendingPathComponent("db", isDirectory: true)
        try FileManager.default.createDirectory(at: importRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingDir, withIntermediateDirectories: true)

        let secretFile = siblingDir.appendingPathComponent("key.txt")
        try Data("PRIVATE_KEY_DATA_999".utf8).write(to: secretFile)

        // Symlink inside importRoot pointing to secretFile outside importRoot
        let symlinkAsset = importRoot.appendingPathComponent("stolen.png")
        try FileManager.default.createSymbolicLink(at: symlinkAsset, withDestinationURL: secretFile)

        // Markdown note trying to reference both the symlink and a sibling-directory relative path
        let md = """
        # Import Trap
        ![](stolen.png)
        ![](../vault_secret/key.txt)
        """
        try Data(md.utf8).write(to: importRoot.appendingPathComponent("trap.md"))

        let engine = try EngramEngine(dataDirectory: dbDir)
        let report = try await ImportAndBackupEngine.importFolder(at: importRoot, into: engine)
        #expect(report.notesImported == 1)
        #expect(report.attachmentsImported == 0)

        // Export tag hierarchy with dot-dot tag segment must never escape destinationDir
        _ = try await engine.createNote(body: "# Traverse\n\nBody\n\n#work/../../outside#")
        let exportDir = base.appendingPathComponent("exported", isDirectory: true)
        _ = try await ExportEngine.exportTagHierarchy(engine: engine, tagPrefix: nil, to: exportDir)
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("outside").path))
    }

    // MARK: - H8: URL scheme callbacks, Markdown links & SSRF protection

    @Test func urlSchemeAndExternalFetchGuardsBlockDangerousTargets() {
        // Callback denylist drops file:// and smb:// while preserving safe custom app schemes
        let badReq = EngramURLAction.parseRequest(
            URL(string: "engram://create?title=Hi&x-error=file:///System/Applications/Calculator.app&x-success=smb://evil/share")!
        )
        #expect(badReq?.xError == nil)
        #expect(badReq?.xSuccess == nil)

        let goodReq = EngramURLAction.parseRequest(
            URL(string: "engram://create?title=Hi&x-success=shortcuts://run-shortcut")!
        )
        #expect(goodReq?.xSuccess?.scheme == "shortcuts")

        // Markdown link allowlist
        #expect(EngramURLAction.isSafeMarkdownLinkURL(URL(string: "https://example.com")!))
        #expect(EngramURLAction.isSafeMarkdownLinkURL(URL(string: "mailto:test@example.com")!))
        #expect(!EngramURLAction.isSafeMarkdownLinkURL(URL(string: "file:///etc/passwd")!))
        #expect(!EngramURLAction.isSafeMarkdownLinkURL(URL(string: "smb://10.0.0.1/share")!))
        #expect(!EngramURLAction.isSafeMarkdownLinkURL(URL(string: "javascript:alert(1)")!))

        // SSRF guard for grab-url
        #expect(EngramURLAction.isSafeExternalFetchURL(URL(string: "https://example.com/post")!))
        #expect(!EngramURLAction.isSafeExternalFetchURL(URL(string: "http://127.0.0.1:8080/admin")!))
        #expect(!EngramURLAction.isSafeExternalFetchURL(URL(string: "http://localhost:3000")!))
        #expect(!EngramURLAction.isSafeExternalFetchURL(URL(string: "http://169.254.169.254/latest/meta-data/")!))
        #expect(!EngramURLAction.isSafeExternalFetchURL(URL(string: "http://10.0.0.1/")!))
        #expect(!EngramURLAction.isSafeExternalFetchURL(URL(string: "http://192.168.1.5/")!))
        #expect(!EngramURLAction.isSafeExternalFetchURL(URL(string: "http://[::1]/")!))
        #expect(!EngramURLAction.isSafeExternalFetchURL(URL(string: "https://printer.local/")!))
    }

    // MARK: - M1 & M7: KDF iteration caps, sync identifier validation & ZIP decompression limits

    @Test func kdfIterationBoundsSyncIDsAndZipDecompressionLimits() throws {
        let salt = VaultCrypto.randomBytes(32)
        #expect(throws: EngramError.invalidPassword) {
            _ = try VaultCrypto.deriveKEK(password: "pw", salt: salt, iterations: 100)
        }
        #expect(throws: EngramError.invalidPassword) {
            _ = try VaultCrypto.deriveKEK(password: "pw", salt: salt, iterations: 50_000_000)
        }

        #expect(VaultCrypto.isValidSyncIdentifier("00000000-0000-4000-8000-000000000001"))
        #expect(!VaultCrypto.isValidSyncIdentifier(".."))
        #expect(!VaultCrypto.isValidSyncIdentifier("../evil"))
        #expect(!VaultCrypto.isValidSyncIdentifier("a/b"))
        #expect(!VaultCrypto.isValidSyncIdentifier("a\\b"))
        #expect(!VaultCrypto.isValidSyncIdentifier(""))

        // Highly compressible 512 KB zero payload must be rejected when maxEntryBytes is 64 KB
        let bombPayload = Data(repeating: 0, count: 512 * 1024)
        let zipData = ZipArchive.create(entries: [ZipArchive.Entry(path: "bomb.txt", data: bombPayload)])
        #expect(zipData.count < 8_192)
        #expect(throws: Error.self) {
            _ = try ZipArchive.read(data: zipData, maxEntryBytes: 64 * 1024, maxTotalBytes: 64 * 1024)
        }
        // Central directory listing still works safely without inflating the payload
        let paths = try ZipArchive.listEntryPaths(data: zipData)
        #expect(paths == ["bomb.txt"])
    }
}
