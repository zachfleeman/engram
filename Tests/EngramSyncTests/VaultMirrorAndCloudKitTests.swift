import Foundation
#if canImport(CloudKit)
import CloudKit
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
import Testing
@testable import EngramSync
@testable import EngramCore

@Suite("VaultMirrorAdapter & CloudKit Multi-Record Sync")
struct VaultMirrorAndCloudKitTests {

    // MARK: - Helpers

    private func hashAllFiles(under root: URL) throws -> [String: (sha256: String, data: Data)] {
        let fm = FileManager.default
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
        guard let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else {
            return [:]
        }
        var map: [String: (String, Data)] = [:]
        for case let url as URL in enumerator {
            let vals = try url.resourceValues(forKeys: [.isRegularFileKey])
            guard vals.isRegularFile == true else { continue }
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            let rel = String(resolved.path.dropFirst(rootPrefix.count))
            let data = try Data(contentsOf: resolved)
            map[rel] = (BlobStore.sha256Hex(data), data)
        }
        return map
    }

    // MARK: - 1. ABSOLUTE SHIP GATE: Byte-Identical Preservation on Unmodified Obsidian Vault

    @Test func shipGateByteIdenticalObsidianVaultSyncTwice() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-shipgate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let vaultURL = tempRoot.appendingPathComponent("ObsidianVault", isDirectory: true)
        let dbDir = tempRoot.appendingPathComponent("EngramData", isDirectory: true)
        let fm = FileManager.default

        try fm.createDirectory(at: vaultURL.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        try fm.createDirectory(at: vaultURL.appendingPathComponent("Daily"), withIntermediateDirectories: true)
        try fm.createDirectory(at: vaultURL.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try fm.createDirectory(at: vaultURL.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)

        // Realistic Obsidian files with YAML comments, unusual key order, custom quoting,
        // [[Note#Heading]], <u>underline</u>, ![[embed]], and local assets (no trailing newline on one, CRLF on another)
        let alphaContent = """
        ---
        # Custom schema comment - must stay byte-identical
        zebra_order: 'single-quoted-value'
        status: "in-progress"
        # Inline list with mixed quotes
        aliases: ['Project Alpha', "Alpha Core"]
        priority: 1
        tags:
          - work/projects
          - roadmap
        ---
        # Alpha

        ## Roadmap
        See [[Alpha#Roadmap]] and <u>important</u> milestones.
        Embedded preview: ![[Alpha]]
        Attachment: ![[photo.png]]
        """

        // Deliberately NO `# H1` heading and CRLF line endings to verify zero heading injection & zero EOL rewriting
        let dailyContent =
            "---\r\n" +
            "# Daily frontmatter comment\r\n" +
            "mood: \"focused\"\r\n" +
            "reviewed: false\r\n" +
            "---\r\n" +
            "Reviewed [[Alpha#Roadmap]] today.\r\n" +
            "Highlight: <u>ship gate must not mutate bytes</u>.\r\n" +
            "![Photo](../assets/photo.png)\r\n" +
            "#daily/log"

        let photoBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03, 0x04])
        let obsidianConfig = Data("{\"alwaysUpdateLinks\":true,\"attachmentFolderPath\":\"assets\"}\n".utf8)

        try Data(alphaContent.utf8).write(to: vaultURL.appendingPathComponent("Projects/Alpha.md"))
        try Data(dailyContent.utf8).write(to: vaultURL.appendingPathComponent("Daily/2026-12-28.md"))
        try photoBytes.write(to: vaultURL.appendingPathComponent("assets/photo.png"))
        try obsidianConfig.write(to: vaultURL.appendingPathComponent(".obsidian/app.json"))

        // Snapshot exact bytes & SHA-256 of EVERY file BEFORE sync
        let beforeHashes = try hashAllFiles(under: vaultURL)
        #expect(beforeHashes.count == 4)

        let engine = try EngramEngine(dataDirectory: dbDir)
        let adapter = VaultMirrorAdapter(vaultURL: vaultURL)

        // Pass 1: initial link & import
        let pass1 = try await adapter.sync(engine: engine)
        #expect(pass1.imported == 2)
        #expect(pass1.exported == 0)
        #expect(pass1.updatedFromDisk == 0)
        #expect(pass1.updatedToDisk == 0)
        #expect(pass1.deletedLocally == 0)
        #expect(pass1.conflictsCreated == 0)
        #expect(pass1.lockedMirrored == 0)

        let afterPass1 = try hashAllFiles(under: vaultURL)
        #expect(Set(afterPass1.keys) == Set(beforeHashes.keys))
        for (relPath, expected) in beforeHashes {
            #expect(afterPass1[relPath]?.sha256 == expected.sha256, "Pass 1 mutated \(relPath)")
            #expect(afterPass1[relPath]?.data == expected.data, "Pass 1 byte diff in \(relPath)")
        }

        // Verify assets/photo.png was imported into BlobStore and vault_files maps nested paths cleanly
        let photoHash = BlobStore.sha256Hex(photoBytes)
        #expect(engine.blobStore.exists(hash: photoHash))
        let vaultFiles = try await engine.reader.listVaultFiles()
        #expect(vaultFiles.count == 2)
        #expect(Set(vaultFiles.map(\.relPath)) == Set(["Projects/Alpha.md", "Daily/2026-12-28.md"]))

        // Verify Daily note did NOT get an injected `# 2026-12-28` heading or injected Engram ID
        let dailyVF = try await engine.reader.fetchVaultFile(relPath: "Daily/2026-12-28.md")
        #expect(dailyVF != nil)
        let dailyNote = try await engine.reader.fetchNote(id: dailyVF!.noteID)
        #expect(dailyNote?.body == dailyContent)
        #expect(dailyNote?.body.contains("engram") == false)

        // Pass 2: second sync with ZERO local edits
        let pass2 = try await adapter.sync(engine: engine)
        #expect(pass2 == VaultMirrorReport())

        let afterPass2 = try hashAllFiles(under: vaultURL)
        #expect(Set(afterPass2.keys) == Set(beforeHashes.keys))
        for (relPath, expected) in beforeHashes {
            #expect(afterPass2[relPath]?.sha256 == expected.sha256, "Pass 2 mutated \(relPath)")
            #expect(afterPass2[relPath]?.data == expected.data, "Pass 2 byte diff in \(relPath)")
        }
    }

    // MARK: - 2. Two-Way Edit, Dialect Translation, Subfolder Rename, External Edit, Locked Notes & Watcher

    @Test func twoWayDialectTranslationSubfolderPreservationExternalEditAndLocking() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-mirror-2way-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let vaultURL = tempRoot.appendingPathComponent("Vault", isDirectory: true)
        let dbDirA = tempRoot.appendingPathComponent("EngineA", isDirectory: true)
        let dbDirB = tempRoot.appendingPathComponent("EngineB", isDirectory: true)
        let fm = FileManager.default

        try fm.createDirectory(at: vaultURL.appendingPathComponent("Projects/Nested"), withIntermediateDirectories: true)

        let yamlHeader = """
        ---
        # Keep this YAML comment intact!
        owner: "Zack"
        order_first: 'preserved-quotes'
        tags:
          - engineering
        ---
        """
        let initialNoteText = """
        \(yamlHeader)
        # Alpha

        Original body paragraph.
        """
        let alphaURL = vaultURL.appendingPathComponent("Projects/Nested/Alpha.md")
        let specURL = vaultURL.appendingPathComponent("Spec.md")
        try Data(initialNoteText.utf8).write(to: alphaURL)
        try Data("# Spec\n\n## Design\nCore design notes.\n".utf8).write(to: specURL)

        let engine = try EngramEngine(dataDirectory: dbDirA)
        let adapter = VaultMirrorAdapter(vaultURL: vaultURL)

        let initialReport = try await adapter.sync(engine: engine)
        #expect(initialReport.imported == 2)

        guard let vf = try await engine.reader.fetchVaultFile(relPath: "Projects/Nested/Alpha.md") else {
            Issue.record("Missing vault_files mapping for Projects/Nested/Alpha.md")
            return
        }

        // A. Edit note in Engram with slash-heading & underline syntax (`[[Note/Heading]]`, `~under~`, `~~strike~~`, code blocks)
        let editedInEngram = """
        \(yamlHeader)
        # Alpha

        Jump to [[Alpha/Roadmap]] and [[Spec/Design|Design Doc]] and ![[Alpha/Summary]].
        This is ~underlined~ and ~~struck~~.
        Inline code stays raw: `~notUnder~ [[Code/Heading]]`

        ```markdown
        ~fenced~ and [[Fenced/Heading]]
        ```
        """
        _ = try await engine.updateNoteBody(id: vf.noteID, body: editedInEngram)

        let pushReport = try await adapter.sync(engine: engine)
        #expect(pushReport.updatedToDisk == 1)
        #expect(pushReport.conflictsCreated == 0)

        // Subfolder preserved & dialect translated cleanly
        #expect(fm.fileExists(atPath: alphaURL.path))
        let writtenText = try String(contentsOf: alphaURL, encoding: .utf8)
        #expect(writtenText.hasPrefix(yamlHeader + "\n")) // Untouched YAML lines byte-identical!
        #expect(writtenText.contains("[[Alpha#Roadmap]]"))
        #expect(writtenText.contains("[[Spec#Design|Design Doc]]"))
        #expect(writtenText.contains("![[Alpha#Summary]]"))
        #expect(writtenText.contains("<u>underlined</u>"))
        #expect(writtenText.contains("~~struck~~"))
        #expect(writtenText.contains("`~notUnder~ [[Code/Heading]]`"))
        #expect(writtenText.contains("~fenced~ and [[Fenced/Heading]]"))

        // Follow-up sync with no edits is a pure no-op (no ping-pong loop!)
        let steadyReport = try await adapter.sync(engine: engine)
        #expect(steadyReport == VaultMirrorReport())

        // B. Rename title (H1 change) in Engram -> file renames inside SAME nested subfolder!
        let renamedBody = editedInEngram.replacingOccurrences(of: "# Alpha", with: "# Alpha Renamed")
        _ = try await engine.updateNoteBody(id: vf.noteID, body: renamedBody)
        let renameReport = try await adapter.sync(engine: engine)
        #expect(renameReport.updatedToDisk == 1)

        let renamedURL = vaultURL.appendingPathComponent("Projects/Nested/Alpha Renamed.md")
        #expect(!fm.fileExists(atPath: alphaURL.path))
        #expect(fm.fileExists(atPath: renamedURL.path))
        let updatedVF = try await engine.reader.fetchVaultFile(noteID: vf.noteID)
        #expect(updatedVF?.relPath == "Projects/Nested/Alpha Renamed.md")

        // C. External edit on disk -> Engram pulls update cleanly
        let externalText = try String(contentsOf: renamedURL, encoding: .utf8) + "\n\nExternal edit from Obsidian."
        try Data(externalText.utf8).write(to: renamedURL)
        let pullReport = try await adapter.sync(engine: engine)
        #expect(pullReport.updatedFromDisk == 1)
        let pulledNote = try await engine.reader.fetchNote(id: vf.noteID)
        #expect(pulledNote?.body.contains("External edit from Obsidian.") == true)

        // D. New Engram note with attachment -> exported to vault + assets/
        let freshNote = try await engine.createNote(body: "# Field Notes\nCheck ~important~ diagram ![diagram](diagram.png)\n#field")
        let diagramBytes = Data("fake-png-diagram-bytes".utf8)
        let (diagramHash, diagramSize) = try engine.blobStore.store(diagramBytes)
        _ = try await engine.writer.registerAttachment(
            noteID: freshNote.id,
            blobHash: diagramHash,
            filename: "diagram.png",
            mimeType: "image/png",
            size: diagramSize
        )
        let exportReport = try await adapter.sync(engine: engine)
        #expect(exportReport.exported == 1)
        let exportedMD = try String(contentsOf: vaultURL.appendingPathComponent("Field Notes.md"), encoding: .utf8)
        #expect(exportedMD.contains("<u>important</u>"))
        #expect(exportedMD.contains("#field")) // Inline tag preserved untouched when no frontmatter tags key!
        #expect(!FrontMatterParser.hasTagsKey(in: exportedMD))
        let exportedAsset = try Data(contentsOf: vaultURL.appendingPathComponent("assets/diagram.png"))
        #expect(exportedAsset == diagramBytes)

        // E. Lock the note -> plaintext `.md` MUST be removed, encrypted JSON under `.engram/locked/` & sealed blobs under `.engram/blobs/`!
        let password = "correct-horse-battery-staple"
        let (keyRecord, dataKey) = try VaultCrypto.createVaultKey(
            password: password,
            hint: "four words",
            iterations: VaultCrypto.fastTestIterations
        )
        try await engine.writer.saveVaultKey(keyRecord)
        try await engine.writer.lockNote(
            id: freshNote.id,
            keyID: keyRecord.keyID,
            dataKey: dataKey,
            blobStore: engine.blobStore
        )

        let lockReport = try await adapter.sync(engine: engine)
        #expect(lockReport.lockedMirrored >= 1)

        // Plaintext .md MUST be gone!
        #expect(!fm.fileExists(atPath: vaultURL.appendingPathComponent("Field Notes.md").path))
        // Encrypted sidecar JSON MUST exist and contain ZERO plaintext secret!
        let lockedJSONURL = vaultURL.appendingPathComponent(".engram/locked/\(freshNote.id).json")
        #expect(fm.fileExists(atPath: lockedJSONURL.path))
        let lockedJSONBytes = try Data(contentsOf: lockedJSONURL)
        let lockedJSONText = String(decoding: lockedJSONBytes, as: UTF8.self)
        #expect(!lockedJSONText.contains("Check ~important~ diagram"))
        let mirroredLocked = try JSONDecoder().decode(MirroredLockedNote.self, from: lockedJSONBytes)
        #expect(mirroredLocked.id == freshNote.id)
        #expect(mirroredLocked.keyID == keyRecord.keyID)
        #expect(mirroredLocked.originalRelPath == "Field Notes.md")

        // Verify sealed attachment blob exists under `.engram/blobs/`
        let sealedBlobsRoot = vaultURL.appendingPathComponent(".engram/blobs")
        let encryptedHashes = try await engine.reader.listEncryptedBlobHashes()
        #expect(!encryptedHashes.isEmpty)
        for encHash in encryptedHashes {
            let blobPath = sealedBlobsRoot
                .appendingPathComponent(String(encHash.prefix(2)))
                .appendingPathComponent(encHash)
            #expect(fm.fileExists(atPath: blobPath.path))
        }

        // Verify a second Engram engine linking the same vault pulls the locked note + vault key + sealed blobs
        let engineB = try EngramEngine(dataDirectory: dbDirB)
        let adapterB = VaultMirrorAdapter(vaultURL: vaultURL)
        let reportB = try await adapterB.sync(engine: engineB)
        #expect(reportB.lockedMirrored >= 1)
        #expect(!fm.fileExists(atPath: vaultURL.appendingPathComponent("Field Notes.md").path))

        let syncedLockedOnB = try await engineB.reader.fetchNote(id: freshNote.id)
        #expect(syncedLockedOnB?.locked == true)
        let keysOnB = try await engineB.reader.listVaultKeys()
        #expect(keysOnB.contains(where: { $0.keyID == keyRecord.keyID }))
        let unwrappedKeyB = try VaultCrypto.unwrapDataKey(record: keysOnB.first!, password: password)
        let openedPayload = try VaultCrypto.openNotePayload(syncedLockedOnB!.cipher!, using: unwrappedKeyB)
        #expect(openedPayload.body.contains("Check ~important~ diagram"))
        let openedAttachments = try await engineB.reader.openLockedNoteAttachments(
            noteID: freshNote.id,
            keyring: [keyRecord.keyID: unwrappedKeyB],
            blobStore: engineB.blobStore
        )
        #expect(openedAttachments.first?.data == diagramBytes)
    }

    @Test func frontmatterTagsOnlyUpdatedWhenTagsKeyAlreadyExists() {
        let withTagsKey = """
        ---
        # Keep comment
        author: "Ada"
        tags: [alpha, beta]
        ---
        Body with #gamma and ~under~
        """
        let outWithTags = VaultMirrorAdapter.prepareBodyForObsidianDisk(withTagsKey, noteTags: ["alpha", "beta", "gamma"])
        #expect(outWithTags.contains("# Keep comment"))
        #expect(outWithTags.contains("author: \"Ada\""))
        #expect(outWithTags.contains("tags: [alpha, beta, gamma]"))
        #expect(outWithTags.contains("<u>under</u>"))

        let withoutTagsKey = """
        ---
        # Keep comment
        author: "Ada"
        ---
        Body with #gamma and ~under~
        """
        let outWithoutTags = VaultMirrorAdapter.prepareBodyForObsidianDisk(withoutTagsKey, noteTags: ["gamma"])
        #expect(!FrontMatterParser.hasTagsKey(in: outWithoutTags))
        #expect(outWithoutTags.contains("#gamma"))
        #expect(outWithoutTags.contains("<u>under</u>"))
    }

    @Test func liveFileWatcherDetectsExternalChangesAndStopsCleanly() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-watcher-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let subDir = tempRoot.appendingPathComponent("Subfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        let adapter = VaultMirrorAdapter(vaultURL: tempRoot)
        let box = WatcherFlagBox()

        await adapter.startWatching {
            box.markChanged()
        }

        // Trigger external file creation inside nested subfolder
        try await Task.sleep(nanoseconds: 100_000_000)
        try Data("# External\nHello".utf8).write(to: subDir.appendingPathComponent("NewNote.md"))

        // Wait up to 2.5 seconds for DispatchSource or polling fallback to fire
        var detected = false
        for _ in 0..<25 {
            if box.didChange() {
                detected = true
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        await adapter.stopWatching()
        #expect(detected == true)
    }

    #if canImport(CloudKit)
    // MARK: - 3. CloudKit Multi-Record Roundtrip Tests (ENVaultKey, ENTag, ENAttachment, ENNote)

    @Test func cloudKitVaultKeyEncodeDecodeRoundtrip() throws {
        let password = "my-strong-vault-passphrase"
        let (originalKey, originalDataKey) = try VaultCrypto.createVaultKey(
            password: password,
            hint: "passphrase hint",
            iterations: VaultCrypto.fastTestIterations
        )

        let recordID = CloudKitSyncAdapter.vaultKeyRecordID(keyID: originalKey.keyID)
        #expect(recordID.recordName == "vk:\(originalKey.keyID)")
        #expect(recordID.zoneID == CloudKitSyncAdapter.zoneID)

        let record = CKRecord(recordType: CloudKitSyncAdapter.RecordType.vaultKey, recordID: recordID)
        CloudKitSyncAdapter.encodeVaultKey(originalKey, into: record)

        // Sensitive vault key fields must be stored in `encryptedValues`, not unencrypted fields
        #expect(record["wrappedKey"] == nil)
        #expect(record["salt"] == nil)
        #expect(record["verifier"] == nil)

        let decoded = CloudKitSyncAdapter.decodeVaultKey(from: record)
        #expect(decoded == originalKey)

        // Verify the decoded key still unwraps the exact same SymmetricKey!
        let unwrapped = try VaultCrypto.unwrapDataKey(record: decoded!, password: password)
        let originalBytes = originalDataKey.withUnsafeBytes { Data($0) }
        let unwrappedBytes = unwrapped.withUnsafeBytes { Data($0) }
        #expect(unwrappedBytes == originalBytes)

        // Incomplete record returns nil safely
        let emptyRecord = CKRecord(recordType: CloudKitSyncAdapter.RecordType.vaultKey, recordID: recordID)
        #expect(CloudKitSyncAdapter.decodeVaultKey(from: emptyRecord) == nil)
    }

    @Test func cloudKitTagEncodeDecodeRoundtrip() {
        let originalTag = SyncTagRecord(
            path: "Work/Projects",
            displayPath: "Work/Projects",
            icon: "folder.fill",
            pinned: true,
            modifiedAt: 1_735_400_000_000
        )

        let recordID = CloudKitSyncAdapter.tagRecordID(path: originalTag.displayPath)
        #expect(recordID.recordName == "tag:work/projects")

        let record = CKRecord(recordType: CloudKitSyncAdapter.RecordType.tag, recordID: recordID)
        CloudKitSyncAdapter.encodeTag(originalTag, into: record)

        let decoded = CloudKitSyncAdapter.decodeTag(from: record)
        #expect(decoded == originalTag)

        // Test TagInfo convenience overload with nil icon & pinned == false
        let tagInfo = TagInfo(path: "Personal/Journal", icon: nil, pinned: false, noteCount: 5, modifiedAt: 1_735_500_000_000)
        let infoRecord = CKRecord(
            recordType: CloudKitSyncAdapter.RecordType.tag,
            recordID: CloudKitSyncAdapter.tagRecordID(path: tagInfo.path)
        )
        CloudKitSyncAdapter.encodeTag(tagInfo, into: infoRecord)
        let decodedFromInfo = CloudKitSyncAdapter.decodeTag(from: infoRecord)
        #expect(decodedFromInfo?.path == "personal/journal")
        #expect(decodedFromInfo?.displayPath == "Personal/Journal")
        #expect(decodedFromInfo?.icon == nil)
        #expect(decodedFromInfo?.pinned == false)
        #expect(decodedFromInfo?.modifiedAt == 1_735_500_000_000)
    }

    @Test func cloudKitAttachmentEncodeDecodeRoundtripPlainAndEncrypted() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-ck-att-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let blobStore = try BlobStore(dataDirectory: tempRoot)

        // 1. Plaintext PNG attachment
        let plainBytes = Data("binary-image-payload-12345".utf8)
        let (plainHash, plainSize) = try blobStore.store(plainBytes)
        let plainID = CloudKitSyncAdapter.attachmentRecordID(blobHash: plainHash)
        #expect(plainID.recordName == "blob:\(plainHash)")

        let plainRecord = CKRecord(recordType: CloudKitSyncAdapter.RecordType.attachment, recordID: plainID)
        CloudKitSyncAdapter.encodeAttachmentRecord(
            blobHash: plainHash,
            fileURL: blobStore.url(forHash: plainHash),
            mimeType: "image/png",
            size: plainSize,
            encrypted: false,
            into: plainRecord
        )

        let decodedPlain = CloudKitSyncAdapter.decodeAttachmentRecord(from: plainRecord)
        #expect(decodedPlain != nil)
        #expect(decodedPlain?.blobHash == plainHash)
        #expect(decodedPlain?.mimeType == "image/png")
        #expect(decodedPlain?.size == plainSize)
        #expect(decodedPlain?.encrypted == false)
        #expect((try Data(contentsOf: decodedPlain!.assetURL)) == plainBytes)

        // 2. Sealed encrypted attachment blob
        let key = SymmetricKey(size: .bits256)
        let sealedBytes = try VaultCrypto.sealBytes(Data("secret-pdf-bytes".utf8), using: key)
        let (sealedHash, sealedSize) = try blobStore.store(sealedBytes)
        let sealedID = CloudKitSyncAdapter.attachmentRecordID(blobHash: sealedHash)
        let sealedRecord = CKRecord(recordType: CloudKitSyncAdapter.RecordType.attachment, recordID: sealedID)
        CloudKitSyncAdapter.encodeAttachmentRecord(
            blobHash: sealedHash,
            fileURL: blobStore.url(forHash: sealedHash),
            mimeType: "application/octet-stream",
            size: sealedSize,
            encrypted: true,
            into: sealedRecord
        )

        let decodedSealed = CloudKitSyncAdapter.decodeAttachmentRecord(from: sealedRecord)
        #expect(decodedSealed != nil)
        #expect(decodedSealed?.blobHash == sealedHash)
        #expect(decodedSealed?.encrypted == true)
        #expect(decodedSealed?.size == sealedSize)
        let roundtrippedCipher = try Data(contentsOf: decodedSealed!.assetURL)
        #expect(roundtrippedCipher == sealedBytes)
        #expect((try VaultCrypto.openBytes(roundtrippedCipher, using: key)) == Data("secret-pdf-bytes".utf8))

        // Corrupt attachment record missing CKAsset returns nil
        let missingAsset = CKRecord(recordType: CloudKitSyncAdapter.RecordType.attachment, recordID: plainID)
        missingAsset["blobHash"] = plainHash as NSString
        #expect(CloudKitSyncAdapter.decodeAttachmentRecord(from: missingAsset) == nil)
    }

    @Test func cloudKitNoteAndSystemFieldsRoundtripIntact() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-ck-note-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let engine = try EngramEngine(dataDirectory: tempRoot)
        let adapter = CloudKitSyncAdapter(engine: engine)

        let snap = SyncNoteSnapshot(
            id: "note-ck-1",
            title: "Architecture",
            body: "# Architecture\nMulti-record sync test #sync",
            createdAt: 1000,
            modifiedAt: 2000,
            pinned: true,
            archived: false,
            trashed: false,
            deleted: false,
            readOnly: false,
            locked: false,
            fieldVersions: ["body": 3, "pinned": 2],
            lastEditorDeviceID: "mac-studio"
        )
        let recordID = CloudKitSyncAdapter.noteRecordID(noteID: snap.id)
        let record = CKRecord(recordType: CloudKitSyncAdapter.RecordType.note, recordID: recordID)
        try adapter.encodeNote(snap, into: record)

        let decoded = CloudKitSyncAdapter.decodeNote(from: record)
        #expect(decoded?.id == snap.id)
        #expect(decoded?.title == snap.title)
        #expect(decoded?.body == snap.body)
        #expect(decoded?.pinned == true)
        #expect(decoded?.fieldVersions == ["body": 3, "pinned": 2])

        // Archived system fields roundtrip
        let archived = CloudKitSyncAdapter.archiveSystemFields(of: record)
        let restored = CloudKitSyncAdapter.unarchiveRecord(
            from: archived,
            fallbackType: CloudKitSyncAdapter.RecordType.note,
            recordID: recordID
        )
        #expect(restored.recordID == recordID)
        #expect(restored.recordType == CloudKitSyncAdapter.RecordType.note)
    }

    @Test func vaultMirrorHandlesExternalRenameDeletionAndSimultaneousConflict() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-mirror-edges-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let vaultURL = tempRoot.appendingPathComponent("Vault", isDirectory: true)
        let dbDir = tempRoot.appendingPathComponent("EngramDB", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: vaultURL.appendingPathComponent("Inbox"), withIntermediateDirectories: true)
        try fm.createDirectory(at: vaultURL.appendingPathComponent("Archive"), withIntermediateDirectories: true)

        let moveSrc = vaultURL.appendingPathComponent("Inbox/MoveMe.md")
        let deleteSrc = vaultURL.appendingPathComponent("Inbox/DeleteMe.md")
        let conflictSrc = vaultURL.appendingPathComponent("Inbox/Conflict.md")
        try Data("# MoveMe\nBody to move".utf8).write(to: moveSrc)
        try Data("# DeleteMe\nBody to delete".utf8).write(to: deleteSrc)
        try Data("# Conflict\nBase content".utf8).write(to: conflictSrc)

        let engine = try EngramEngine(dataDirectory: dbDir)
        let adapter = VaultMirrorAdapter(vaultURL: vaultURL)
        let r1 = try await adapter.sync(engine: engine)
        #expect(r1.imported == 3)

        let moveVF = try await engine.reader.fetchVaultFile(relPath: "Inbox/MoveMe.md")!
        let deleteVF = try await engine.reader.fetchVaultFile(relPath: "Inbox/DeleteMe.md")!
        let conflictVF = try await engine.reader.fetchVaultFile(relPath: "Inbox/Conflict.md")!

        // 1. External move on disk -> keeps same noteID
        let moveDst = vaultURL.appendingPathComponent("Archive/MoveMe.md")
        try fm.moveItem(at: moveSrc, to: moveDst)

        // 2. External delete on disk -> trashes local note & increments deletedLocally
        try fm.removeItem(at: deleteSrc)

        // 3. Simultaneous edit in Engram AND on disk -> creates conflict copy without losing edits
        _ = try await engine.updateNoteBody(id: conflictVF.noteID, body: "# Conflict\nEdited in Engram")
        try Data("# Conflict\nEdited in Obsidian".utf8).write(to: conflictSrc)

        let r2 = try await adapter.sync(engine: engine)
        #expect(r2.deletedLocally == 1)
        #expect(r2.conflictsCreated == 1)

        // Verify move preserved exact noteID
        let movedVF = try await engine.reader.fetchVaultFile(noteID: moveVF.noteID)
        #expect(movedVF?.relPath == "Archive/MoveMe.md")

        // Verify external deletion moved note to Trash & dropped vault_files mapping
        let deletedNote = try await engine.reader.fetchNote(id: deleteVF.noteID)
        #expect(deletedNote?.trashed == true)
        #expect((try await engine.reader.fetchVaultFile(noteID: deleteVF.noteID)) == nil)

        // Verify conflict copy exists both in Engram and on disk, and next sync is completely quiet
        let conflictCopyURL = vaultURL.appendingPathComponent("Inbox/Conflict (conflict copy).md")
        #expect(fm.fileExists(atPath: conflictCopyURL.path))
        let r3 = try await adapter.sync(engine: engine)
        #expect(r3 == VaultMirrorReport())
    }

    @Test func cloudKitIncomingMergesAndRedundantBlobUploadAvoidance() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-ck-merge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let engineA = try EngramEngine(dataDirectory: tempRoot.appendingPathComponent("A"))
        let engineB = try EngramEngine(dataDirectory: tempRoot.appendingPathComponent("B"))
        let adapterA = CloudKitSyncAdapter(engine: engineA)
        let adapterB = CloudKitSyncAdapter(engine: engineB)

        // 1. Incoming ENVaultKey merges into engineB's vault_keys table
        let (vk, dataKey) = try VaultCrypto.createVaultKey(
            password: "sync-password-123",
            hint: "sync hint",
            iterations: VaultCrypto.fastTestIterations
        )
        let vkRecord = CKRecord(
            recordType: CloudKitSyncAdapter.RecordType.vaultKey,
            recordID: CloudKitSyncAdapter.vaultKeyRecordID(keyID: vk.keyID)
        )
        CloudKitSyncAdapter.encodeVaultKey(vk, into: vkRecord)
        let decodedVK = CloudKitSyncAdapter.decodeVaultKey(from: vkRecord)!
        await adapterB.mergeIncomingVaultKey(decodedVK)
        let savedKeysB = try await engineB.reader.listVaultKeys()
        #expect(savedKeysB.contains(vk))

        // 2. Incoming ENTag merges icon & pinned state into engineB
        _ = try await engineB.createNote(body: "# Tagged\n#work/sync")
        let tagRecord = CKRecord(
            recordType: CloudKitSyncAdapter.RecordType.tag,
            recordID: CloudKitSyncAdapter.tagRecordID(path: "work/sync")
        )
        let syncTag = SyncTagRecord(path: "work/sync", displayPath: "work/sync", icon: "bolt.fill", pinned: true, modifiedAt: Note.nowMs() + 1000)
        CloudKitSyncAdapter.encodeTag(syncTag, into: tagRecord)
        await adapterB.mergeIncomingTag(CloudKitSyncAdapter.decodeTag(from: tagRecord)!)
        let tagsB = try await engineB.reader.listTags()
        let mergedTag = tagsB.first(where: { $0.path.lowercased() == "work/sync" })
        #expect(mergedTag?.icon == "bolt.fill")
        #expect(mergedTag?.pinned == true)

        // 3. Incoming encrypted ENAttachment stores blob into BlobStore & registers encrypted blob in DB
        let sealedBytes = try VaultCrypto.sealBytes(Data("classified-attachment".utf8), using: dataKey)
        let (sealedHash, sealedSize) = try engineA.blobStore.store(sealedBytes)
        try await engineA.writer.registerEncryptedBlob(hash: sealedHash, size: sealedSize)

        let builtRecord = await adapterA.buildAttachmentRecordForTesting(blobHash: sealedHash)
        #expect(builtRecord != nil)
        let decodedAtt = CloudKitSyncAdapter.decodeAttachmentRecord(from: builtRecord!)!
        #expect(decodedAtt.encrypted == true)

        await adapterB.mergeIncomingAttachment(decodedAtt)
        #expect(engineB.blobStore.exists(hash: sealedHash))
        let encryptedOnB = try await engineB.reader.listEncryptedBlobHashes()
        #expect(encryptedOnB.contains(sealedHash))

        // 4. Redundant upload avoidance: once system fields are persisted for a blob, buildAttachmentRecord returns nil!
        let sysFields = CloudKitSyncAdapter.archiveSystemFields(of: builtRecord!)
        try await engineA.writer.saveSyncSystemFields(
            remote: "cloudkit", entityKind: "blob", entityID: sealedHash,
            systemFields: sysFields, baseBody: nil
        )
        let skipped = await adapterA.buildAttachmentRecordForTesting(blobHash: sealedHash)
        #expect(skipped == nil)
    }
    #endif

    // MARK: - 4. Security & Bug Audit Regression Tests

    @Test func dialectTranslationPreservesFolderAndAssetLinks() async throws {
        // Direct unit tests on translateToObsidianDialect
        let sample = """
        Keep [[folder/subnote]] and [[Projects/Alpha]] and ![[assets/img.png]] intact.
        Also keep [[assets/photo.JPG|My Photo]] intact even if a note named assets exists.
        Translate [[Alpha/Roadmap]], [[Alpha/Summary|Exec Summary]], and ![[Alpha/Highlights]].
        """
        let translated = VaultMirrorAdapter.translateToObsidianDialect(
            sample,
            knownNoteTitles: ["Alpha", "Projects", "assets"],
            knownVaultPaths: ["Projects/Alpha.md", "assets/img.png"]
        )
        #expect(translated.contains("[[folder/subnote]]"))
        #expect(translated.contains("[[Projects/Alpha]]"))
        #expect(translated.contains("![[assets/img.png]]"))
        #expect(translated.contains("[[assets/photo.JPG|My Photo]]"))
        #expect(translated.contains("[[Alpha#Roadmap]]"))
        #expect(translated.contains("[[Alpha#Summary|Exec Summary]]"))
        #expect(translated.contains("![[Alpha#Highlights]]"))

        // Default overload with no known titles leaves folder/asset links untouched
        let defaultOut = VaultMirrorAdapter.translateToObsidianDialect("See [[folder/subnote]] and ![[assets/img.png]] and ~u~")
        #expect(defaultOut == "See [[folder/subnote]] and ![[assets/img.png]] and <u>u</u>")

        // End-to-end VaultMirrorAdapter.sync test
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-dialect-links-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let vaultURL = tempRoot.appendingPathComponent("Vault", isDirectory: true)
        let dbDir = tempRoot.appendingPathComponent("DB", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: vaultURL.appendingPathComponent("folder"), withIntermediateDirectories: true)
        try fm.createDirectory(at: vaultURL.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        try fm.createDirectory(at: vaultURL.appendingPathComponent("assets"), withIntermediateDirectories: true)

        try Data("# Alpha\n## Roadmap\nDetails".utf8).write(to: vaultURL.appendingPathComponent("Projects/Alpha.md"))
        try Data("# Subnote\nHello".utf8).write(to: vaultURL.appendingPathComponent("folder/subnote.md"))
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: vaultURL.appendingPathComponent("assets/img.png"))

        let engine = try EngramEngine(dataDirectory: dbDir)
        let adapter = VaultMirrorAdapter(vaultURL: vaultURL)
        _ = try await adapter.sync(engine: engine)

        let note = try await engine.createNote(body: """
        # Hub
        Folder link: [[folder/subnote]]
        Path link: [[Projects/Alpha]]
        Asset embed: ![[assets/img.png]]
        Heading link: [[Alpha/Roadmap]]
        """)
        _ = try await adapter.sync(engine: engine)

        let hubVF = try await engine.reader.fetchVaultFile(noteID: note.id)!
        let hubText = try String(contentsOf: vaultURL.appendingPathComponent(hubVF.relPath), encoding: .utf8)
        #expect(hubText.contains("[[folder/subnote]]"))
        #expect(hubText.contains("[[Projects/Alpha]]"))
        #expect(hubText.contains("![[assets/img.png]]"))
        #expect(hubText.contains("[[Alpha#Roadmap]]"))
    }

    @Test func rawYAMLTagsAreNeverOverwrittenOnDiskExport() {
        let withAnchorTags = """
        ---
        title: "Custom"
        tags: *shared_tags
        ---
        Body with #inline and ~under~
        """
        let outAnchor = VaultMirrorAdapter.prepareBodyForObsidianDisk(withAnchorTags, noteTags: ["inline", "extra"])
        #expect(outAnchor.contains("tags: *shared_tags"))
        #expect(outAnchor.contains("<u>under</u>"))

        let withNestedMapTags = """
        ---
        tags:
          primary: work
          secondary: ops
        ---
        Body with #newtag
        """
        let outNested = VaultMirrorAdapter.prepareBodyForObsidianDisk(withNestedMapTags, noteTags: ["newtag"])
        #expect(outNested.contains("primary: work"))
        #expect(outNested.contains("secondary: ops"))
    }

    @Test func nonUTF8AndUnreadableFilesSkippedCleanlyWithoutTrashingNotes() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-utf8-unreadable-\(UUID().uuidString)", isDirectory: true)
        let restrictedDir = tempRoot.appendingPathComponent("Vault/Restricted", isDirectory: true)
        let unreadableFile = tempRoot.appendingPathComponent("Vault/LockedPerm.md")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: restrictedDir.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadableFile.path)
            try? FileManager.default.removeItem(at: tempRoot)
        }

        let vaultURL = tempRoot.appendingPathComponent("Vault", isDirectory: true)
        let dbDir = tempRoot.appendingPathComponent("DB", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: restrictedDir, withIntermediateDirectories: true)

        let goodURL = vaultURL.appendingPathComponent("Good.md")
        let restrictedNoteURL = restrictedDir.appendingPathComponent("Inside.md")
        let badNewURL = vaultURL.appendingPathComponent("InvalidNew.md")
        let invalidUTF8Bytes = Data([0xFF, 0xFE, 0x80, 0x81, 0xC3, 0x28, 0x41, 0x42])

        try Data("# Good\nValid UTF-8 content".utf8).write(to: goodURL)
        try Data("# Inside\nProtected inside folder".utf8).write(to: restrictedNoteURL)
        try Data("# LockedPerm\nWill lose read bit".utf8).write(to: unreadableFile)
        try invalidUTF8Bytes.write(to: badNewURL)

        let engine = try EngramEngine(dataDirectory: dbDir)
        let adapter = VaultMirrorAdapter(vaultURL: vaultURL)

        // Initial sync: imports the 3 valid UTF-8 files and skips InvalidNew.md without U+FFFD corruption
        let r1 = try await adapter.sync(engine: engine)
        #expect(r1.imported == 3)
        #expect((try await engine.reader.fetchVaultFile(relPath: "InvalidNew.md")) == nil)
        #expect((try Data(contentsOf: badNewURL)) == invalidUTF8Bytes)
        let allNotesAfterR1 = try await engine.reader.listNotes(section: .notes)
        #expect(allNotesAfterR1.count == 3)
        for summary in allNotesAfterR1 {
            let n = try await engine.reader.fetchNote(id: summary.id)!
            #expect(!n.body.contains("\u{FFFD}"))
        }

        let goodVF = try await engine.reader.fetchVaultFile(relPath: "Good.md")!
        let insideVF = try await engine.reader.fetchVaultFile(relPath: "Restricted/Inside.md")!
        let permVF = try await engine.reader.fetchVaultFile(relPath: "LockedPerm.md")!

        // Corrupt tracked Good.md externally with invalid UTF-8 bytes AND chmod 000 on Restricted/ and LockedPerm.md
        try invalidUTF8Bytes.write(to: goodURL)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableFile.path)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: restrictedDir.path)

        let r2 = try await adapter.sync(engine: engine)
        #expect(r2.deletedLocally == 0)

        // Restore permissions immediately for assertions
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: restrictedDir.path)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadableFile.path)

        // NONE of the 3 notes may be trashed or corrupted with U+FFFD!
        let goodAfter = try await engine.reader.fetchNote(id: goodVF.noteID)!
        #expect(goodAfter.trashed == false)
        #expect(goodAfter.body == "# Good\nValid UTF-8 content")
        #expect(!goodAfter.body.contains("\u{FFFD}"))

        let insideAfter = try await engine.reader.fetchNote(id: insideVF.noteID)!
        #expect(insideAfter.trashed == false)

        let permAfter = try await engine.reader.fetchNote(id: permVF.noteID)!
        #expect(permAfter.trashed == false)
    }

    @Test func trashRestorePreservesSubfolderAndResurrectionAndOverlappingSyncsAreSafe() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-trash-resurrect-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let vaultURL = tempRoot.appendingPathComponent("Vault", isDirectory: true)
        let dbDir = tempRoot.appendingPathComponent("DB", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: vaultURL.appendingPathComponent("Projects/Deep"), withIntermediateDirectories: true)

        let reportURL = vaultURL.appendingPathComponent("Projects/Deep/Report.md")
        let resurrectURL = vaultURL.appendingPathComponent("Projects/Deep/Resurrect.md")
        try Data("# Report\nQuarterly metrics".utf8).write(to: reportURL)
        try Data("# Resurrect\nOriginal text".utf8).write(to: resurrectURL)

        let engine = try EngramEngine(dataDirectory: dbDir)
        let adapter = VaultMirrorAdapter(vaultURL: vaultURL)

        // Overlapping concurrent sync calls serialize cleanly without duplicating notes
        async let sync1 = adapter.sync(engine: engine)
        async let sync2 = adapter.sync(engine: engine)
        _ = try await (sync1, sync2)
        let activeAfterInit = try await engine.reader.listNotes(section: .notes)
        #expect(activeAfterInit.count == 2)

        let reportVF = try await engine.reader.fetchVaultFile(relPath: "Projects/Deep/Report.md")!
        let resurrectVF = try await engine.reader.fetchVaultFile(relPath: "Projects/Deep/Resurrect.md")!

        // 1. Soft-trash Report in Engram -> disk file removed -> restore from Trash -> re-exports into Projects/Deep/!
        try await engine.writer.setTrashed(id: reportVF.noteID, trashed: true)
        _ = try await adapter.sync(engine: engine)
        #expect(!fm.fileExists(atPath: reportURL.path))

        try await engine.writer.setTrashed(id: reportVF.noteID, trashed: false)
        let restoreReport = try await adapter.sync(engine: engine)
        #expect(restoreReport.exported == 1)
        #expect(fm.fileExists(atPath: reportURL.path))
        let restoredVF = try await engine.reader.fetchVaultFile(noteID: reportVF.noteID)
        #expect(restoredVF?.relPath == "Projects/Deep/Report.md")

        // 2. Deleted note with lingering vault_files row edited externally -> cleanly deletes old vault_files row & resurrects without UNIQUE error
        try await engine.writer.permanentlyDeleteNote(id: resurrectVF.noteID)
        try await engine.writer.upsertVaultFile(resurrectVF)
        try Data("# Resurrect\nEdited externally after permanent delete".utf8).write(to: resurrectURL)
        let resurrectReport = try await adapter.sync(engine: engine)
        #expect(resurrectReport.updatedFromDisk == 1)

        let newResurrectVF = try await engine.reader.fetchVaultFile(relPath: "Projects/Deep/Resurrect.md")
        #expect(newResurrectVF != nil)
        #expect(newResurrectVF?.noteID != resurrectVF.noteID)
        let resurrectedNote = try await engine.reader.fetchNote(id: newResurrectVF!.noteID)
        #expect(resurrectedNote?.body.contains("Edited externally after permanent delete") == true)
    }

    #if canImport(CloudKit)
    @Test func cloudKitLargeLockedNoteRoundtripsViaCipherAssetAndInitCleansLeftoversAndAccountSwitch() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-ck-large-locked-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let engine = try EngramEngine(dataDirectory: tempRoot)
        let adapter = CloudKitSyncAdapter(engine: engine)

        // Create a real vault key and seal a > 450 KB locked note payload
        let password = "large-locked-note-passphrase"
        let (keyRecord, dataKey) = try VaultCrypto.createVaultKey(
            password: password,
            hint: "large test",
            iterations: VaultCrypto.fastTestIterations
        )
        let largeBody = "# Large Secret\n" + String(repeating: "Confidential encrypted paragraph line 0123456789.\n", count: 11_000)
        #expect(largeBody.utf8.count > 450_000)

        let largePayload = SealedNotePayload(body: largeBody)
        let largeCipher = try VaultCrypto.sealNotePayload(largePayload, using: dataKey)
        #expect(largeCipher.count > 450_000)

        let largeSnap = SyncNoteSnapshot(
            id: "note-locked-large",
            title: "Large Secret",
            body: "",
            createdAt: 1000,
            modifiedAt: 2000,
            locked: true,
            cipher: largeCipher,
            keyID: keyRecord.keyID,
            fieldVersions: ["body": 5],
            lastEditorDeviceID: "mac-pro"
        )
        let largeRecordID = CloudKitSyncAdapter.noteRecordID(noteID: largeSnap.id)
        let largeRecord = CKRecord(recordType: CloudKitSyncAdapter.RecordType.note, recordID: largeRecordID)
        try adapter.encodeNote(largeSnap, into: largeRecord)

        // Must overflow into `cipherAsset` CKAsset and clear inline `cipher`
        #expect(largeRecord["cipherAsset"] as? CKAsset != nil)
        #expect(largeRecord.encryptedValues["cipher"] == nil)
        #expect(largeRecord["cipher"] == nil)

        let decodedLarge = CloudKitSyncAdapter.decodeNote(from: largeRecord)
        #expect(decodedLarge != nil)
        #expect(decodedLarge?.locked == true)
        #expect(decodedLarge?.keyID == keyRecord.keyID)
        #expect(decodedLarge?.cipher == largeCipher)
        let reopened = try VaultCrypto.openNotePayload(decodedLarge!.cipher!, using: dataKey)
        #expect(reopened.body == largeBody)

        // Small locked note (<= 450 KB) stays inline in encryptedValues["cipher"] without overflowing to cipherAsset
        let smallCipher = try VaultCrypto.sealNotePayload(SealedNotePayload(body: "# Tiny Secret"), using: dataKey)
        #expect(smallCipher.count <= 450_000)
        let smallSnap = SyncNoteSnapshot(
            id: "note-locked-small",
            title: "Tiny Secret",
            body: "",
            locked: true,
            cipher: smallCipher,
            keyID: keyRecord.keyID
        )
        let smallRecord = CKRecord(
            recordType: CloudKitSyncAdapter.RecordType.note,
            recordID: CloudKitSyncAdapter.noteRecordID(noteID: smallSnap.id)
        )
        try adapter.encodeNote(smallSnap, into: smallRecord)
        #expect(smallRecord["cipherAsset"] == nil)
        #expect(smallRecord.encryptedValues["cipher"] as? Data == smallCipher)
        let decodedSmall = CloudKitSyncAdapter.decodeNote(from: smallRecord)
        #expect(decodedSmall?.cipher == smallCipher)

        // Bug #14: Simulating crash leftover file inside tempAssetsDir -> fresh init cleans it up!
        let leftoverFile = adapter.tempAssetsDir.appendingPathComponent("crashed-leftover.cipher.bin")
        try FileManager.default.createDirectory(at: adapter.tempAssetsDir, withIntermediateDirectories: true)
        try Data("stale-temp-bytes".utf8).write(to: leftoverFile)
        #expect(FileManager.default.fileExists(atPath: leftoverFile.path))

        let restartedAdapter = CloudKitSyncAdapter(engine: engine)
        #expect(!FileManager.default.fileExists(atPath: leftoverFile.path))

        // Depends #6: Account switch removes cloudkit_state.bin and clears stale sync_base system fields
        let note = try await engine.createNote(body: "# Local Note\nAccount switch check")
        let stateFile = tempRoot.appendingPathComponent("cloudkit_state.bin")
        try Data("stale-state".utf8).write(to: stateFile)
        let dummyRec = CKRecord(
            recordType: CloudKitSyncAdapter.RecordType.note,
            recordID: CloudKitSyncAdapter.noteRecordID(noteID: note.id)
        )
        try await engine.writer.saveSyncSystemFields(
            remote: "cloudkit", entityKind: "note", entityID: note.id,
            systemFields: CloudKitSyncAdapter.archiveSystemFields(of: dummyRec),
            baseBody: note.body
        )
        #expect((try await engine.reader.fetchSyncSystemFields(remote: "cloudkit", entityKind: "note", entityID: note.id)) != nil)

        await restartedAdapter.resetForAccountSwitch()
        #expect(!FileManager.default.fileExists(atPath: stateFile.path))
        #expect((try await engine.reader.fetchSyncSystemFields(remote: "cloudkit", entityKind: "note", entityID: note.id)) == nil)

        // Depends #2: Merge reads previous base before updating base metadata -> clean merge with ZERO conflict copy!
        let baseSnap = SyncNoteSnapshot(
            id: note.id,
            title: note.title,
            body: note.body,
            createdAt: note.createdAt,
            modifiedAt: note.modifiedAt,
            fieldVersions: ["body": 1]
        )
        await restartedAdapter.mergeIncomingRemoteNote(baseSnap)
        let freshAfterRestart = CloudKitSyncAdapter(engine: engine)
        var remoteUpdate = baseSnap
        remoteUpdate.body = "# Local Note\nUpdated remotely without local conflict"
        remoteUpdate.modifiedAt = note.modifiedAt + 5_000
        remoteUpdate.fieldVersions["body"] = 2
        await freshAfterRestart.mergeIncomingRemoteNote(remoteUpdate)
        let mergedLocal = try await engine.reader.fetchNote(id: note.id)
        #expect(mergedLocal?.body == "# Local Note\nUpdated remotely without local conflict")
        let allNotes = try await engine.reader.listNotes(section: .notes)
        #expect(allNotes.count == 1)
    }

    @Test func cloudKitRapidTypingSelfEchoAndServerRecordChangedProduceZeroConflictCopies() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-ck-selfecho-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dirA = tempRoot.appendingPathComponent("DeviceA", isDirectory: true)
        let dirB = tempRoot.appendingPathComponent("DeviceB", isDirectory: true)
        let engineA = try EngramEngine(dataDirectory: dirA)
        let engineB = try EngramEngine(dataDirectory: dirB)

        let adapterA = CloudKitSyncAdapter(engine: engineA)
        let adapterA2 = CloudKitSyncAdapter(engine: engineA)
        let adapterB = CloudKitSyncAdapter(engine: engineB)

        #expect(SyncDeviceIdentity.isUniqueDeviceID(adapterA.deviceID))
        #expect(adapterA.deviceID == adapterA2.deviceID)
        #expect(adapterA.deviceID != adapterB.deviceID)

        // Simulate rapid typing on a brand-new note:
        // 1. Keystroke #1 creates "Si" and encodes record #1 for upload
        let note = try await engineA.createNote(body: "Si")
        let record1 = try #require(await adapterA.buildNoteRecordForTesting(noteID: note.id))
        let echo1 = try #require(CloudKitSyncAdapter.decodeNote(from: record1))
        #expect(echo1.lastEditorDeviceID == adapterA.deviceID)

        // 2. User keeps typing "#Sophia's Birthday" and encodes record #2
        _ = try await engineA.updateNoteBody(id: note.id, body: "#Sophia's Birthday")
        let record2 = try #require(await adapterA.buildNoteRecordForTesting(noteID: note.id))
        let echo2 = try #require(CloudKitSyncAdapter.decodeNote(from: record2))

        // 3. User finishes typing "# Sophia's Birthday List" locally before earlier sends resolve
        _ = try await engineA.updateNoteBody(id: note.id, body: "# Sophia's Birthday List\n- Cake\n- Balloons")

        // 4. Delayed self-echo / `.serverRecordChanged` delivers record #1 ("Si") while sync_base is nil
        let needsUp1 = await adapterA.mergeIncomingRemoteNote(echo1)
        #expect(needsUp1 == true)
        var allNotesA = try await engineA.reader.listNotes(section: .notes)
        #expect(allNotesA.count == 1)
        #expect((try await engineA.reader.fetchNote(id: note.id))?.body == "# Sophia's Birthday List\n- Cake\n- Balloons")

        // 5. Delayed self-echo delivers record #2 ("#Sophia's Birthday") while sync_base is stale ("Si")
        let needsUp2 = await adapterA.mergeIncomingRemoteNote(echo2)
        #expect(needsUp2 == true)
        allNotesA = try await engineA.reader.listNotes(section: .notes)
        #expect(allNotesA.count == 1)
        #expect((try await engineA.reader.fetchNote(id: note.id))?.body == "# Sophia's Birthday List\n- Cake\n- Balloons")

        // 6. Simulate app restart (empty in-memory hash cache) and replay echo #1 again:
        // persisted unique deviceID must STILL suppress spurious conflict copies!
        let restartedA = CloudKitSyncAdapter(engine: engineA)
        let needsUpAfterRestart = await restartedA.mergeIncomingRemoteNote(echo1)
        #expect(needsUpAfterRestart == true)
        allNotesA = try await engineA.reader.listNotes(section: .notes)
        #expect(allNotesA.count == 1)
        #expect((try await engineA.reader.fetchNote(id: note.id))?.body == "# Sophia's Birthday List\n- Cake\n- Balloons")

        // 7. Genuine concurrent edit from a DIFFERENT device (adapterB) MUST still create a conflict copy!
        let remoteFromB = SyncNoteSnapshot(
            id: note.id,
            title: "Sophia's Birthday List",
            body: "# Sophia's Birthday List\n- Different item from iPhone",
            createdAt: note.createdAt,
            modifiedAt: Note.nowMs() + 5_000,
            fieldVersions: ["body": 3],
            lastEditorDeviceID: adapterB.deviceID
        )
        let needsUpConflict = await restartedA.mergeIncomingRemoteNote(remoteFromB)
        #expect(needsUpConflict == true)
        allNotesA = try await engineA.reader.listNotes(section: .notes)
        #expect(allNotesA.count == 2)
        #expect(allNotesA.contains(where: { $0.conflictOf == note.id }))
    }
    #endif
}

private final class WatcherFlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false

    func markChanged() {
        lock.withLock { changed = true }
    }

    func didChange() -> Bool {
        lock.withLock { changed }
    }
}
