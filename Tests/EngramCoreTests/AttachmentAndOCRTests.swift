import Foundation
import Testing
@testable import EngramCore

@Suite("Attachments & OCR Search")
struct AttachmentAndOCRTests {
    @Test func blobStoreDeduplicatesCollectsOrphansAndIndexesOCR() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("engram-att-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = try EngramEngine(dataDirectory: dir)
        let note = try await engine.createNote(body: "# Receipt\n![receipt](receipt.png){width=320}")

        let rawData = Data("synthetic-image-payload".utf8)
        let (hash, size) = try engine.blobStore.store(rawData)
        #expect(engine.blobStore.exists(hash: hash))

        _ = try await engine.writer.registerAttachment(
            noteID: note.id,
            blobHash: hash,
            filename: "receipt.png",
            mimeType: "image/png",
            size: size
        )

        // Store OCR extracted text + bounding box
        try await engine.writer.upsertBlobOCRText(
            blobHash: hash,
            engineVersion: "test-ocr-v1",
            extractedText: "Coffee Roasters Total $14.50",
            boxes: [OCRWordBox(text: "Roasters", x: 0.1, y: 0.2, width: 0.3, height: 0.08)]
        )

        // Plain search & @ocr search both find the note by OCR text!
        let plainHits = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("Roasters"))
        #expect(plainHits.map(\.id) == [note.id])

        let ocrHits = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("@ocr Roasters"))
        #expect(ocrHits.map(\.id) == [note.id])

        let imgHits = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("@images"))
        #expect(imgHits.map(\.id) == [note.id])

        let boxes = try await engine.reader.ocrWordBoxes(forBlobHash: hash)
        #expect(boxes.count == 1)
        #expect(boxes[0].text == "Roasters")

        // Orphan GC keeps referenced blob and deletes unreferenced blob
        let (orphanHash, _) = try engine.blobStore.store(Data("orphan-bytes".utf8))
        let referenced = try await engine.reader.allReferencedBlobHashes()
        let removed = try engine.blobStore.collectOrphans(keeping: referenced)
        #expect(removed == 1)
        #expect(engine.blobStore.exists(hash: hash))
        #expect(!engine.blobStore.exists(hash: orphanHash))
    }
}
