import Foundation
import Testing
@testable import EngramCore

@Suite("VaultCrypto & Note Locking Security")
struct VaultCryptoTests {
    @Test func lockNoteSealsBodyAndAttachmentsScrubsPlaintextAndRewrapsPassword() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("engram-vault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = try EngramEngine(dataDirectory: dir)
        let secretBodyMarker = "SUPER_SECRET_PROJECT_PHOENIX_LAUNCH_CODE_99481"
        let secretOCRMarker = "CONFIDENTIAL_PASSPORT_OCR_77219"

        let note = try await engine.createNote(body: "# Private Vault\n\(secretBodyMarker)\n#secret")
        let (blobHash, blobSize) = try engine.blobStore.store(Data("SENSITIVE_ATTACHMENT_BYTES_88312".utf8))
        _ = try await engine.writer.registerAttachment(
            noteID: note.id, blobHash: blobHash, filename: "id.png", mimeType: "image/png", size: blobSize
        )
        try await engine.writer.upsertBlobOCRText(
            blobHash: blobHash, engineVersion: "test-v1", extractedText: secretOCRMarker, boxes: []
        )

        // Create vault key & verify wrong password fails cleanly
        let (keyRec, dataKey) = try VaultCrypto.createVaultKey(
            password: "correct-horse-battery-staple",
            hint: "xkcd classic",
            iterations: VaultCrypto.fastTestIterations
        )
        try await engine.writer.saveVaultKey(keyRec)

        #expect(throws: EngramError.invalidPassword) {
            _ = try VaultCrypto.unwrapDataKey(record: keyRec, password: "wrong-password")
        }

        // Lock note (seals body + attachment, scrubs FTS, OCR, WAL)
        try await engine.writer.lockNote(id: note.id, keyID: keyRec.keyID, dataKey: dataKey, blobStore: engine.blobStore)

        // Title and tags stay readable; body and snippet cleared; @locked matches; plain/OCR search do NOT match!
        let lockedNote = try await engine.reader.fetchNote(id: note.id)!
        #expect(lockedNote.locked == true)
        #expect(lockedNote.title == "Private Vault")
        #expect(lockedNote.tags == ["secret"])
        #expect(lockedNote.body.isEmpty)
        #expect(lockedNote.snippet.isEmpty)
        #expect(lockedNote.cipher != nil)

        let ftsHits = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("PHOENIX"))
        #expect(ftsHits.isEmpty)
        let ocrHits = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("@ocr CONFIDENTIAL"))
        #expect(ocrHits.isEmpty)
        let lockedHits = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("@locked"))
        #expect(lockedHits.map(\.id) == [note.id])

        // Grep raw SQLite DB file & WAL bytes to confirm scrubbed plaintext markers do NOT appear!
        let dbBytes = try Data(contentsOf: URL(fileURLWithPath: engine.databasePath))
        #expect(dbBytes.range(of: Data(secretBodyMarker.utf8)) == nil)
        #expect(dbBytes.range(of: Data(secretOCRMarker.utf8)) == nil)
        #expect(!engine.blobStore.exists(hash: blobHash))

        // Reset vault MUST refuse while locked notes exist
        await #expect(throws: EngramError.cannotResetVaultWithLockedNotes(1)) {
            try await engine.writer.resetVault()
        }

        // Change Note Password re-wraps key only; decrypted note body & attachment still open cleanly!
        let (rewrapped, sameKey) = try VaultCrypto.rewrapVaultKey(
            existingRecord: keyRec,
            oldPassword: "correct-horse-battery-staple",
            newPassword: "new-stronger-passphrase-2026!",
            iterations: VaultCrypto.fastTestIterations
        )
        try await engine.writer.saveVaultKey(rewrapped)
        let unwrappedNew = try VaultCrypto.unwrapDataKey(record: rewrapped, password: "new-stronger-passphrase-2026!")
        #expect(unwrappedNew == sameKey)

        // Permanently unlock note & verify body + attachment restored
        let restored = try await engine.writer.removeLockFromNote(
            id: note.id,
            keyring: [rewrapped.keyID: unwrappedNew],
            blobStore: engine.blobStore
        )
        #expect(restored.locked == false)
        #expect(restored.body.contains(secretBodyMarker))
        let restoredAtts = try await engine.reader.listAttachments(noteID: note.id)
        #expect(restoredAtts.count == 1)
        let restoredBlob = try engine.blobStore.read(hash: restoredAtts[0].blobHash)
        #expect(String(decoding: restoredBlob, as: UTF8.self) == "SENSITIVE_ATTACHMENT_BYTES_88312")

        // Regression #1: calling removeLockFromNote on an unlocked note must throw & NEVER blank the note!
        do {
            _ = try await engine.writer.removeLockFromNote(id: note.id, keyring: [rewrapped.keyID: unwrappedNew], blobStore: engine.blobStore)
            Issue.record("Expected error when unlocking an already-unlocked note")
        } catch {
            let stillIntact = try await engine.reader.fetchNote(id: note.id)
            #expect(stillIntact?.body.contains(secretBodyMarker) == true)
        }

        // Regression #2: locking note A must NOT delete a shared blob referenced by unlocked note B!
        let noteB = try await engine.createNote(body: "# Shared Blob Holder\n![](shared.png)")
        let (sharedHash, sharedSize) = try engine.blobStore.store(Data("SHARED_IMAGE_BYTES".utf8))
        _ = try await engine.writer.registerAttachment(noteID: note.id, blobHash: sharedHash, filename: "shared.png", mimeType: "image/png", size: sharedSize)
        _ = try await engine.writer.registerAttachment(noteID: noteB.id, blobHash: sharedHash, filename: "shared.png", mimeType: "image/png", size: sharedSize)
        try await engine.writer.lockNote(id: note.id, keyID: rewrapped.keyID, dataKey: unwrappedNew, blobStore: engine.blobStore)
        #expect(engine.blobStore.exists(hash: sharedHash))
    }

    @Test func editUnlockedLockedNoteReSealsAtomicallyWithoutPlaintextLeak() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("engram-vault-edit-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = try EngramEngine(dataDirectory: dir)

        let (keyRec, dataKey) = try VaultCrypto.createVaultKey(password: "strong-edit-passphrase", hint: "edit")
        try await engine.writer.saveVaultKey(keyRec)

        let note = try await engine.createNote(body: "# Vault Draft\nInitial secret body #private")
        let (blobHash, blobSize) = try engine.blobStore.store(Data("ATTACHMENT_SECRET".utf8))
        _ = try await engine.writer.registerAttachment(noteID: note.id, blobHash: blobHash, filename: "key.txt", mimeType: "text/plain", size: blobSize)

        try await engine.writer.lockNote(id: note.id, keyID: keyRec.keyID, dataKey: dataKey, blobStore: engine.blobStore)

        // Edit unlocked locked note -> must update title/tags/cipher without writing plaintext to body/FTS5
        let keyring = [keyRec.keyID: dataKey]
        let editedBody = "# Vault Final\nUpdated top-secret token OMEGA_999 #private/edited"
        let updated = try await engine.writer.updateLockedNoteBody(id: note.id, newBody: editedBody, keyring: keyring)
        #expect(updated.locked == true)
        #expect(updated.title == "Vault Final")
        #expect(updated.body.isEmpty)
        #expect(updated.snippet.isEmpty)
        #expect(updated.tags == ["private/edited"])

        // FTS5 MUST NOT return the edited secret token!
        let ftsHits = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("OMEGA_999"))
        #expect(ftsHits.isEmpty)

        // Removing lock restores the edited body AND the preserved sealed attachment!
        let restored = try await engine.writer.removeLockFromNote(id: note.id, keyring: keyring, blobStore: engine.blobStore)
        #expect(restored.body == editedBody)
        let atts = try await engine.reader.listAttachments(noteID: note.id)
        #expect(atts.count == 1)
        #expect(atts[0].filename == "key.txt")
        #expect(try engine.blobStore.read(hash: atts[0].blobHash) == Data("ATTACHMENT_SECRET".utf8))
    }
}
