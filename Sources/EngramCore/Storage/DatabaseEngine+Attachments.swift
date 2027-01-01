import Foundation

// MARK: - Attachment & OCR Database Extensions

public extension DatabaseWriter {
    func registerAttachment(
        noteID: String,
        blobHash: String,
        filename: String,
        mimeType: String,
        size: Int64,
        width: Int? = nil,
        height: Int? = nil,
        encrypted: Bool = false,
        nowMs: Int64 = Note.nowMs()
    ) throws -> AttachmentRecord {
        let kind = AttachmentKind.from(filename: filename, mimeType: mimeType)
        let record = AttachmentRecord(
            noteID: noteID,
            blobHash: blobHash,
            filename: filename,
            mimeType: mimeType,
            kind: kind,
            size: size,
            width: width,
            height: height,
            createdAt: nowMs
        )
        try executeAttachmentTransaction { conn in
            try conn.run(
                """
                INSERT OR IGNORE INTO blobs(hash, size, mime_type, encrypted, created_at)
                VALUES (?, ?, ?, ?, ?);
                """,
                bindings: [.text(blobHash), .int(size), .text(mimeType), .bool(encrypted), .int(nowMs)]
            )
            try conn.run(
                """
                INSERT INTO attachments(id, note_id, blob_hash, filename, mime_type, kind, size, width, height, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(record.id), .text(noteID), .text(blobHash), .text(filename),
                    .text(mimeType), .text(kind.rawValue), .int(size),
                    .optionalInt(width), .optionalInt(height), .int(nowMs)
                ]
            )
            try conn.run(
                """
                UPDATE notes SET
                    image_count = (SELECT COUNT(*) FROM attachments WHERE note_id = ? AND kind IN ('image', 'gif')),
                    file_count = (SELECT COUNT(*) FROM attachments WHERE note_id = ? AND kind NOT IN ('image', 'gif'))
                WHERE id = ?;
                """,
                bindings: [.text(noteID), .text(noteID), .text(noteID)]
            )
        }
        return record
    }

    func removeAttachment(id: String, noteID: String) throws {
        try executeAttachmentTransaction { conn in
            try conn.run("DELETE FROM attachments WHERE id = ? AND note_id = ?;", bindings: [.text(id), .text(noteID)])
            try conn.run(
                """
                UPDATE notes SET
                    image_count = (SELECT COUNT(*) FROM attachments WHERE note_id = ? AND kind IN ('image', 'gif')),
                    file_count = (SELECT COUNT(*) FROM attachments WHERE note_id = ? AND kind NOT IN ('image', 'gif'))
                WHERE id = ?;
                """,
                bindings: [.text(noteID), .text(noteID), .text(noteID)]
            )
        }
    }

    func renameAttachment(id: String, newFilename: String) throws {
        let safe = BlobStore.sanitizeFilename(newFilename)
        try executeAttachmentTransaction { conn in
            try conn.run(
                "UPDATE attachments SET filename = ? WHERE id = ?;",
                bindings: [.text(safe), .text(id)]
            )
        }
    }

    /// Saves Vision/PDFKit OCR extracted text + word bounding boxes into `blob_text` & `blob_fts`.
    func upsertBlobOCRText(
        blobHash: String,
        engineVersion: String,
        extractedText: String,
        boxes: [OCRWordBox],
        nowMs: Int64 = Note.nowMs()
    ) throws {
        let boxesJSON: String?
        if let data = try? JSONEncoder().encode(boxes) {
            boxesJSON = String(data: data, encoding: .utf8)
        } else {
            boxesJSON = nil
        }

        try executeAttachmentTransaction { conn in
            // Delete prior FTS entry if updating existing row
            if let old: (Int64, String) = try conn.queryOne(
                "SELECT pk, extracted_text FROM blob_text WHERE blob_hash = ?;",
                bindings: [.text(blobHash)],
                map: { ($0.int64(0), $0.string(1)) }
            ) {
                try conn.run(
                    "INSERT INTO blob_fts(blob_fts, rowid, extracted_text) VALUES('delete', ?, ?);",
                    bindings: [.int(old.0), .text(old.1)]
                )
                try conn.run(
                    "UPDATE blob_text SET engine_version = ?, extracted_text = ?, boxes_json = ?, indexed_at = ? WHERE pk = ?;",
                    bindings: [.text(engineVersion), .text(extractedText), .optionalText(boxesJSON), .int(nowMs), .int(old.0)]
                )
                try conn.run(
                    "INSERT INTO blob_fts(rowid, extracted_text) VALUES (?, ?);",
                    bindings: [.int(old.0), .text(extractedText)]
                )
            } else {
                try conn.run(
                    "INSERT INTO blob_text(blob_hash, engine_version, extracted_text, boxes_json, indexed_at) VALUES (?, ?, ?, ?, ?);",
                    bindings: [.text(blobHash), .text(engineVersion), .text(extractedText), .optionalText(boxesJSON), .int(nowMs)]
                )
                let pk = conn.lastInsertRowID()
                try conn.run(
                    "INSERT INTO blob_fts(rowid, extracted_text) VALUES (?, ?);",
                    bindings: [.int(pk), .text(extractedText)]
                )
            }
            try conn.run("DELETE FROM index_jobs WHERE blob_hash = ?;", bindings: [.text(blobHash)])
        }
    }

    func recordIndexFailure(blobHash: String, kind: String, error: String, nowMs: Int64 = Note.nowMs()) throws {
        try executeAttachmentTransaction { conn in
            let prevAttempts: Int = try conn.queryOne(
                "SELECT attempts FROM index_jobs WHERE blob_hash = ?;",
                bindings: [.text(blobHash)],
                map: { $0.int(0) }
            ) ?? 0
            let nextAttempts = prevAttempts + 1
            let backoffMs: Int64 = Int64(pow(4.0, Double(min(nextAttempts, 3)))) * 60_000
            try conn.run(
                """
                INSERT INTO index_jobs(blob_hash, kind, attempts, last_error, not_before) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(blob_hash) DO UPDATE SET attempts = excluded.attempts, last_error = excluded.last_error, not_before = excluded.not_before;
                """,
                bindings: [.text(blobHash), .text(kind), .int(nextAttempts), .text(error), .int(nowMs + backoffMs)]
            )
        }
    }

    func deleteBlobOCRText(blobHash: String) throws {
        try executeAttachmentTransaction { conn in
            if let old: (Int64, String) = try conn.queryOne(
                "SELECT pk, extracted_text FROM blob_text WHERE blob_hash = ?;",
                bindings: [.text(blobHash)],
                map: { ($0.int64(0), $0.string(1)) }
            ) {
                try conn.run(
                    "INSERT INTO blob_fts(blob_fts, rowid, extracted_text) VALUES('delete', ?, ?);",
                    bindings: [.int(old.0), .text(old.1)]
                )
                try conn.run("DELETE FROM blob_text WHERE pk = ?;", bindings: [.int(old.0)])
            }
        }
    }

    /// Saves or updates an audio attachment's speech transcript into `blob_transcripts` & `transcript_fts`.
    func upsertBlobTranscript(
        blobHash: String,
        text: String,
        nowMs: Int64 = Note.nowMs()
    ) throws {
        try executeAttachmentTransaction { conn in
            if let old: (Int64, String) = try conn.queryOne(
                "SELECT pk, transcript_text FROM blob_transcripts WHERE blob_hash = ?;",
                bindings: [.text(blobHash)],
                map: { ($0.int64(0), $0.string(1)) }
            ) {
                try conn.run(
                    "INSERT INTO transcript_fts(transcript_fts, rowid, transcript_text) VALUES('delete', ?, ?);",
                    bindings: [.int(old.0), .text(old.1)]
                )
                try conn.run(
                    "UPDATE blob_transcripts SET transcript_text = ?, indexed_at = ? WHERE pk = ?;",
                    bindings: [.text(text), .int(nowMs), .int(old.0)]
                )
                try conn.run(
                    "INSERT INTO transcript_fts(rowid, transcript_text) VALUES (?, ?);",
                    bindings: [.int(old.0), .text(text)]
                )
            } else {
                try conn.run(
                    "INSERT INTO blob_transcripts(blob_hash, transcript_text, indexed_at) VALUES (?, ?, ?);",
                    bindings: [.text(blobHash), .text(text), .int(nowMs)]
                )
                let pk = conn.lastInsertRowID()
                try conn.run(
                    "INSERT INTO transcript_fts(rowid, transcript_text) VALUES (?, ?);",
                    bindings: [.int(pk), .text(text)]
                )
            }
        }
    }

    func deleteBlobTranscript(blobHash: String) throws {
        try executeAttachmentTransaction { conn in
            if let old: (Int64, String) = try conn.queryOne(
                "SELECT pk, transcript_text FROM blob_transcripts WHERE blob_hash = ?;",
                bindings: [.text(blobHash)],
                map: { ($0.int64(0), $0.string(1)) }
            ) {
                try conn.run(
                    "INSERT INTO transcript_fts(transcript_fts, rowid, transcript_text) VALUES('delete', ?, ?);",
                    bindings: [.int(old.0), .text(old.1)]
                )
                try conn.run("DELETE FROM blob_transcripts WHERE pk = ?;", bindings: [.int(old.0)])
            }
        }
    }

    func registerEncryptedBlob(hash: String, size: Int64, nowMs: Int64 = Note.nowMs()) throws {
        try executeAttachmentTransaction { conn in
            try conn.run(
                """
                INSERT OR IGNORE INTO blobs(hash, size, mime_type, encrypted, created_at)
                VALUES (?, ?, 'application/octet-stream', 1, ?);
                """,
                bindings: [.text(hash), .int(size), .int(nowMs)]
            )
        }
    }
}

public extension DatabaseReader {
    func listAttachments(noteID: String) async throws -> [AttachmentRecord] {
        try await executeRead { conn in
            try conn.query(
                """
                SELECT id, note_id, blob_hash, filename, mime_type, kind, size, width, height, created_at
                FROM attachments WHERE note_id = ? ORDER BY created_at ASC;
                """,
                bindings: [.text(noteID)]
            ) { row in
                AttachmentRecord(
                    id: row.string(0),
                    noteID: row.string(1),
                    blobHash: row.string(2),
                    filename: row.string(3),
                    mimeType: row.string(4),
                    kind: AttachmentKind(rawValue: row.string(5)) ?? .file,
                    size: row.int64(6),
                    width: row.optionalInt(7),
                    height: row.optionalInt(8),
                    createdAt: row.int64(9)
                )
            }
        }
    }

    /// Returns indexable image/PDF blobs on unlocked notes that haven't been indexed by `engineVersion` yet.
    func pendingIndexableBlobs(engineVersion: String, nowMs: Int64 = Note.nowMs(), limit: Int = 20) async throws -> [(blobHash: String, kind: AttachmentKind)] {
        try await executeRead { conn in
            try conn.query(
                """
                SELECT DISTINCT a.blob_hash, a.kind
                FROM attachments a
                JOIN notes n ON n.id = a.note_id
                LEFT JOIN blob_text bt ON bt.blob_hash = a.blob_hash AND bt.engine_version = ?
                LEFT JOIN index_jobs j ON j.blob_hash = a.blob_hash
                WHERE n.deleted = 0 AND n.locked = 0
                  AND a.kind IN ('image', 'gif', 'pdf')
                  AND bt.blob_hash IS NULL
                  AND (j.blob_hash IS NULL OR (j.attempts < 3 AND j.not_before <= ?))
                LIMIT ?;
                """,
                bindings: [.text(engineVersion), .int(nowMs), .int(limit)]
            ) { ($0.string(0), AttachmentKind(rawValue: $0.string(1)) ?? .file) }
        }
    }

    func ocrWordBoxes(forBlobHash hash: String) async throws -> [OCRWordBox] {
        try await executeRead { conn in
            guard let json: String = try conn.queryOne(
                "SELECT boxes_json FROM blob_text WHERE blob_hash = ?;",
                bindings: [.text(hash)],
                map: { $0.optionalString(0) }
            ) ?? nil,
            let data = json.data(using: .utf8),
            let boxes = try? JSONDecoder().decode([OCRWordBox].self, from: data) else {
                return []
            }
            return boxes
        }
    }

    func allReferencedBlobHashes() async throws -> Set<String> {
        try await executeRead { conn in
            let hashes = try conn.query("SELECT DISTINCT blob_hash FROM attachments;") { $0.string(0).lowercased() }
            return Set(hashes)
        }
    }

    func listEncryptedBlobHashes() async throws -> [String] {
        try await executeRead { conn in
            try conn.query("SELECT hash FROM blobs WHERE encrypted = 1;") { $0.string(0) }
        }
    }

    func fetchBlobTranscript(blobHash: String) async throws -> String? {
        try await executeRead { conn in
            try conn.queryOne(
                "SELECT transcript_text FROM blob_transcripts WHERE blob_hash = ?;",
                bindings: [.text(blobHash)]
            ) { $0.string(0) }
        }
    }

    func fetchBlobOCRText(blobHash: String) async throws -> String? {
        try await executeRead { conn in
            try conn.queryOne(
                "SELECT extracted_text FROM blob_text WHERE blob_hash = ?;",
                bindings: [.text(blobHash)]
            ) { $0.string(0) }
        }
    }
}
