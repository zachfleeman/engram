import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Security)
import Security
#endif

public enum EngineEvent: Sendable, Equatable {
    case notesChanged(Set<String>)
    case tagsChanged
    case noteDeleted(String)
}

/// Serialized write actor owning the single read-write SQLite connection.
/// Every mutation runs inside a synchronous `inTransaction` closure so Swift actor reentrancy
/// can never interleave two SQLite transactions.
public actor DatabaseWriter {
    private let conn: SQLiteConnection
    private let parser = MarkdownParser()
    private let origin: String

    public init(databasePath: String, origin: String = "app", runMigrations: Bool = true) throws {
        self.origin = origin
        self.conn = try SQLiteConnection(path: databasePath, readOnly: false)
        if runMigrations {
            try DatabaseMigrations.migrate(conn)
        }
    }

    // MARK: - Note CRUD

    public func createNote(
        id: String = UUID().uuidString.lowercased(),
        body: String = "",
        initialTag: String? = nil,
        pinned: Bool = false,
        nowMs: Int64 = Note.nowMs()
    ) throws -> Note {
        var finalBody = body
        if let tag = initialTag?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), !tag.isEmpty {
            let tagMarkup = tag.contains(" ") ? "#\(tag)#" : "#\(tag)"
            if finalBody.isEmpty {
                finalBody = "\n\n\(tagMarkup)"
            } else if !finalBody.localizedCaseInsensitiveContains(tagMarkup) {
                finalBody += "\n\n\(tagMarkup)"
            }
        }

        let parsed = parser.parse(finalBody)
        let fieldVersions = encodeFieldVersions([
            "body": 1, "pinned": 1, "archived": 1, "trashed": 1, "read_only": 1, "locked": 1
        ])

        try conn.inTransaction(immediate: true) {
            try conn.run(
                """
                INSERT INTO notes (
                    id, title, body, snippet, created_at, modified_at,
                    pinned, archived, trashed, deleted, read_only, locked,
                    word_count, char_count, paragraph_count,
                    has_code, has_wikilinks, image_count, file_count,
                    todo_open, todo_done, revision, indexed_revision, field_versions
                ) VALUES (?, ?, ?, ?, ?, ?, ?, 0, 0, 0, 0, 0, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 1, ?);
                """,
                bindings: [
                    .text(id), .text(parsed.title), .text(finalBody), .text(parsed.snippet),
                    .int(nowMs), .int(nowMs),
                    .bool(pinned),
                    .int(parsed.wordCount), .int(parsed.charCount), .int(parsed.paragraphCount),
                    .bool(parsed.hasCode), .bool(parsed.hasWikilinks),
                    .int(parsed.imageCount), .int(parsed.fileCount),
                    .int(parsed.todoOpen), .int(parsed.todoDone),
                    .text(fieldVersions)
                ]
            )
            let pk = conn.lastInsertRowID()

            try conn.run(
                "INSERT INTO notes_fts(rowid, title, body) VALUES (?, ?, ?);",
                bindings: [.int(pk), .text(parsed.title), .text(finalBody)]
            )

            if pinned {
                try conn.run("INSERT OR IGNORE INTO note_pins(note_id, scope) VALUES (?, '');", bindings: [.text(id)])
            }
            try syncDerivedRelations(noteID: id, parsed: parsed, nowMs: nowMs)
            try recordChange(entity: "note", entityID: id, nowMs: nowMs)
        }

        return Note(
            id: id,
            title: parsed.title,
            body: finalBody,
            snippet: parsed.snippet,
            createdAt: nowMs,
            modifiedAt: nowMs,
            pinned: pinned,
            wordCount: parsed.wordCount,
            charCount: parsed.charCount,
            paragraphCount: parsed.paragraphCount,
            hasCode: parsed.hasCode,
            hasWikilinks: parsed.hasWikilinks,
            imageCount: parsed.imageCount,
            fileCount: parsed.fileCount,
            todoOpen: parsed.todoOpen,
            todoDone: parsed.todoDone,
            tags: parsed.tags
        )
    }

    /// Updates a note's body with optional monotonic `expectedRevision` guard so stale debounced writes are dropped.
    /// Returns `(updatedNote, previousTitle)` or `nil` if dropped due to stale revision.
    @discardableResult
    public func updateNoteBody(
        id: String,
        body: String,
        clientRevision: Int64? = nil,
        nowMs: Int64 = Note.nowMs()
    ) throws -> (note: Note, previousTitle: String)? {
        let parsed = parser.parse(body)
        var result: (Note, String)?

        try conn.inTransaction(immediate: true) {
            guard let existing = try fetchInternalRow(id: id) else {
                throw EngramError.noteNotFound(id)
            }
            if existing.locked {
                throw EngramError.noteLocked(id)
            }
            if existing.readOnly {
                throw EngramError.noteReadOnly(id)
            }
            if let rev = clientRevision, rev < existing.revision {
                // Stale async save — drop cleanly
                return
            }

            let nextRevision = max(existing.revision + 1, (clientRevision ?? existing.revision) + 1)
            var fv = decodeFieldVersions(existing.fieldVersionsJSON)
            fv["body"] = (fv["body"] ?? 0) + 1

            // Automatic local revision snapshot when previous body differs and last snapshot is > 3 minutes old
            let prevHash = BlobStore.sha256Hex(Data(existing.body.utf8))
            let newHash = BlobStore.sha256Hex(Data(body.utf8))
            if !existing.body.isEmpty && prevHash != newHash {
                let lastRev: (createdAt: Int64, contentHash: String)? = try conn.queryOne(
                    "SELECT created_at, content_hash FROM note_revisions WHERE note_id = ? ORDER BY created_at DESC, rowid DESC LIMIT 1;",
                    bindings: [.text(id)],
                    map: { ($0.int64(0), $0.string(1)) }
                )
                let threeMinutesMs: Int64 = 180_000
                let shouldSnapshot: Bool
                if let lastRev {
                    shouldSnapshot = (nowMs - lastRev.createdAt) > threeMinutesMs && lastRev.contentHash != prevHash
                } else {
                    shouldSnapshot = true
                }
                if shouldSnapshot {
                    try insertRevisionSnapshotInTx(
                        noteID: id,
                        title: existing.title,
                        body: existing.body,
                        cipher: nil,
                        keyID: nil,
                        locked: false,
                        contentHash: prevHash,
                        nowMs: nowMs
                    )
                }
            }

            // External-content FTS5: delete exact old values BEFORE overwriting row (only if currently indexed!)
            if !existing.deleted && !existing.locked && existing.indexedRevision > 0 {
                try conn.run(
                    "INSERT INTO notes_fts(notes_fts, rowid, title, body) VALUES('delete', ?, ?, ?);",
                    bindings: [.int(existing.pk), .text(existing.title), .text(existing.body)]
                )
            }

            try conn.run(
                """
                UPDATE notes SET
                    title = ?, body = ?, snippet = ?, modified_at = ?,
                    word_count = ?, char_count = ?, paragraph_count = ?,
                    has_code = ?, has_wikilinks = ?, image_count = ?, file_count = ?,
                    todo_open = ?, todo_done = ?,
                    revision = ?, indexed_revision = ?, field_versions = ?
                WHERE id = ?;
                """,
                bindings: [
                    .text(parsed.title), .text(body), .text(parsed.snippet), .int(nowMs),
                    .int(parsed.wordCount), .int(parsed.charCount), .int(parsed.paragraphCount),
                    .bool(parsed.hasCode), .bool(parsed.hasWikilinks),
                    .int(parsed.imageCount), .int(parsed.fileCount),
                    .int(parsed.todoOpen), .int(parsed.todoDone),
                    .int(nextRevision), .int(nextRevision), .text(encodeFieldVersions(fv)),
                    .text(id)
                ]
            )

            if !existing.deleted {
                try conn.run(
                    "INSERT INTO notes_fts(rowid, title, body) VALUES (?, ?, ?);",
                    bindings: [.int(existing.pk), .text(parsed.title), .text(body)]
                )
            }

            try syncDerivedRelations(noteID: id, parsed: parsed, nowMs: nowMs)
            try recordChange(entity: "note", entityID: id, nowMs: nowMs)

            let pinnedInTags = try fetchPinnedScopes(noteID: id)
            let updatedNote = Note(
                id: id,
                title: parsed.title,
                body: body,
                snippet: parsed.snippet,
                createdAt: existing.createdAt,
                modifiedAt: nowMs,
                pinned: existing.pinned,
                pinnedInTags: pinnedInTags,
                archived: existing.archived,
                trashed: existing.trashed,
                deleted: existing.deleted,
                readOnly: existing.readOnly,
                locked: existing.locked,
                conflictOf: existing.conflictOf,
                wordCount: parsed.wordCount,
                charCount: parsed.charCount,
                paragraphCount: parsed.paragraphCount,
                hasCode: parsed.hasCode,
                hasWikilinks: parsed.hasWikilinks,
                imageCount: parsed.imageCount,
                fileCount: parsed.fileCount,
                todoOpen: parsed.todoOpen,
                todoDone: parsed.todoDone,
                tags: parsed.tags
            )
            result = (updatedNote, existing.title)
        }

        return result
    }

    // MARK: - Note State Flags

    public func setPinned(id: String, pinned: Bool, tagScope: String? = nil, nowMs: Int64 = Note.nowMs()) throws {
        try conn.inTransaction(immediate: true) {
            guard let existing = try fetchInternalRow(id: id) else { throw EngramError.noteNotFound(id) }
            var fv = decodeFieldVersions(existing.fieldVersionsJSON)
            fv["pinned"] = (fv["pinned"] ?? 0) + 1
            let scope = tagScope?.trimmingCharacters(in: CharacterSet(charactersIn: "# /")) ?? ""
            if scope.isEmpty {
                try conn.run(
                    "UPDATE notes SET pinned = ?, modified_at = ?, field_versions = ? WHERE id = ?;",
                    bindings: [.bool(pinned), .int(nowMs), .text(encodeFieldVersions(fv)), .text(id)]
                )
            } else {
                try conn.run(
                    "UPDATE notes SET modified_at = ?, field_versions = ? WHERE id = ?;",
                    bindings: [.int(nowMs), .text(encodeFieldVersions(fv)), .text(id)]
                )
            }
            if pinned {
                try conn.run("INSERT OR IGNORE INTO note_pins(note_id, scope) VALUES (?, ?);", bindings: [.text(id), .text(scope)])
            } else {
                try conn.run("DELETE FROM note_pins WHERE note_id = ? AND scope = ? COLLATE NOCASE;", bindings: [.text(id), .text(scope)])
            }
            try recordChange(entity: "note", entityID: id, nowMs: nowMs)
        }
    }

    public func setArchived(id: String, archived: Bool, nowMs: Int64 = Note.nowMs()) throws {
        try conn.inTransaction(immediate: true) {
            guard let existing = try fetchInternalRow(id: id) else { throw EngramError.noteNotFound(id) }
            var fv = decodeFieldVersions(existing.fieldVersionsJSON)
            fv["archived"] = (fv["archived"] ?? 0) + 1
            try conn.run(
                "UPDATE notes SET archived = ?, trashed = 0, modified_at = ?, field_versions = ? WHERE id = ?;",
                bindings: [.bool(archived), .int(nowMs), .text(encodeFieldVersions(fv)), .text(id)]
            )
            try recordChange(entity: "note", entityID: id, nowMs: nowMs)
        }
    }

    public func setTrashed(id: String, trashed: Bool, nowMs: Int64 = Note.nowMs()) throws {
        try conn.inTransaction(immediate: true) {
            guard let existing = try fetchInternalRow(id: id) else { throw EngramError.noteNotFound(id) }
            var fv = decodeFieldVersions(existing.fieldVersionsJSON)
            fv["trashed"] = (fv["trashed"] ?? 0) + 1
            try conn.run(
                "UPDATE notes SET trashed = ?, archived = CASE WHEN ? = 1 THEN 0 ELSE archived END, modified_at = ?, field_versions = ? WHERE id = ?;",
                bindings: [.bool(trashed), .bool(trashed), .int(nowMs), .text(encodeFieldVersions(fv)), .text(id)]
            )
            try recordChange(entity: "note", entityID: id, nowMs: nowMs)
        }
    }

    public func setReadOnly(id: String, readOnly: Bool, nowMs: Int64 = Note.nowMs()) throws {
        try conn.inTransaction(immediate: true) {
            guard let existing = try fetchInternalRow(id: id) else { throw EngramError.noteNotFound(id) }
            var fv = decodeFieldVersions(existing.fieldVersionsJSON)
            fv["read_only"] = (fv["read_only"] ?? 0) + 1
            try conn.run(
                "UPDATE notes SET read_only = ?, modified_at = ?, field_versions = ? WHERE id = ?;",
                bindings: [.bool(readOnly), .int(nowMs), .text(encodeFieldVersions(fv)), .text(id)]
            )
            try recordChange(entity: "note", entityID: id, nowMs: nowMs)
        }
    }

    /// Marks a note as permanently deleted (tombstone for sync) and removes its content from FTS5 & derived tables.
    public func permanentlyDeleteNote(id: String, nowMs: Int64 = Note.nowMs()) throws {
        try conn.inTransaction(immediate: true) {
            guard let existing = try fetchInternalRow(id: id) else { return }
            if !existing.deleted && !existing.locked && existing.indexedRevision > 0 {
                try conn.run(
                    "INSERT INTO notes_fts(notes_fts, rowid, title, body) VALUES('delete', ?, ?, ?);",
                    bindings: [.int(existing.pk), .text(existing.title), .text(existing.body)]
                )
            }
            try conn.run(
                """
                UPDATE notes SET
                    title = '', body = '', snippet = '', cipher = NULL, key_id = NULL,
                    pinned = 0, archived = 0, trashed = 0, deleted = 1, locked = 0,
                    modified_at = ?, revision = revision + 1, indexed_revision = 0
                WHERE id = ?;
                """,
                bindings: [.int(nowMs), .text(id)]
            )
            try conn.run("DELETE FROM note_tags WHERE note_id = ?;", bindings: [.text(id)])
            try conn.run("DELETE FROM note_pins WHERE note_id = ?;", bindings: [.text(id)])
            try conn.run("DELETE FROM note_links WHERE source_id = ?;", bindings: [.text(id)])
            try conn.run("DELETE FROM note_aliases WHERE note_id = ?;", bindings: [.text(id)])
            try conn.run("DELETE FROM note_properties WHERE note_id = ?;", bindings: [.text(id)])
            try conn.run("DELETE FROM note_revisions WHERE note_id = ?;", bindings: [.text(id)])
            try conn.run("DELETE FROM vault_files WHERE note_id = ?;", bindings: [.text(id)])
            try conn.run("DELETE FROM attachments WHERE note_id = ?;", bindings: [.text(id)])
            try conn.run("DELETE FROM note_folds WHERE note_id = ?;", bindings: [.text(id)])
            try conn.run("DELETE FROM sync_base WHERE entity_kind = 'note' AND entity_id = ?;", bindings: [.text(id)])
            try recordChange(entity: "note", entityID: id, nowMs: nowMs)
        }
    }

    public func emptyTrash(nowMs: Int64 = Note.nowMs()) throws -> [String] {
        let trashedIDs = try conn.query("SELECT id FROM notes WHERE trashed = 1 AND deleted = 0;") { $0.string(0) }
        for id in trashedIDs {
            try permanentlyDeleteNote(id: id, nowMs: nowMs)
        }
        return trashedIDs
    }

    public func duplicateNote(id: String, nowMs: Int64 = Note.nowMs()) throws -> Note {
        guard let existing = try fetchInternalRow(id: id) else { throw EngramError.noteNotFound(id) }
        if existing.locked { throw EngramError.noteLocked(id) }
        return try createNote(body: existing.body, pinned: false, nowMs: nowMs)
    }

    /// Merges multiple notes in order into a single new note (keeping originals or trashing them if requested).
    public func mergeNotes(ids: [String], trashOriginals: Bool = false, nowMs: Int64 = Note.nowMs()) throws -> Note {
        var bodies: [String] = []
        for id in ids {
            guard let row = try fetchInternalRow(id: id) else { continue }
            if row.locked { throw EngramError.noteLocked(id) }
            bodies.append(row.body)
        }
        let merged = try createNote(body: bodies.joined(separator: "\n\n---\n\n"), nowMs: nowMs)
        if trashOriginals {
            for id in ids {
                try setTrashed(id: id, trashed: true, nowMs: nowMs)
            }
        }
        return merged
    }

    // MARK: - Tag Operations

    public func addTag(_ rawTag: String, toNote id: String, nowMs: Int64 = Note.nowMs()) throws {
        let clean = rawTag.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        guard !clean.isEmpty else { return }
        guard let existing = try fetchInternalRow(id: id) else { throw EngramError.noteNotFound(id) }
        if existing.locked { throw EngramError.noteLocked(id) }
        if existing.readOnly { throw EngramError.noteReadOnly(id) }

        let parsed = parser.parse(existing.body)
        if parsed.tags.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            return
        }
        let formatted = clean.contains(" ") ? "#\(clean)#" : "#\(clean)"
        let newBody = existing.body.isEmpty ? formatted : existing.body + "\n\n\(formatted)"
        _ = try updateNoteBody(id: id, body: newBody, nowMs: nowMs)
    }

    public func removeTag(_ rawTag: String, fromNote id: String, nowMs: Int64 = Note.nowMs()) throws {
        let clean = rawTag.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        guard !clean.isEmpty else { return }
        guard let existing = try fetchInternalRow(id: id) else { throw EngramError.noteNotFound(id) }
        if existing.locked { throw EngramError.noteLocked(id) }
        if existing.readOnly { throw EngramError.noteReadOnly(id) }

        let updated = rewriteTagInText(existing.body, oldTag: clean, newTag: nil, includeChildren: false)
        if updated != existing.body {
            _ = try updateNoteBody(id: id, body: updated, nowMs: nowMs)
        }
    }

    /// Renames or reparents a tag (and all nested child tags) across every unlocked note.
    public func renameTag(from oldRaw: String, to newRaw: String, nowMs: Int64 = Note.nowMs()) throws -> [String] {
        let oldTag = oldRaw.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        let newTag = newRaw.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        guard !oldTag.isEmpty && !newTag.isEmpty else { return [] }

        let affectedIDs = try conn.query(
            """
            SELECT DISTINCT n.id FROM notes n
            JOIN note_tags nt ON nt.note_id = n.id
            WHERE n.deleted = 0 AND n.locked = 0 AND (nt.tag_path = ? COLLATE NOCASE OR nt.tag_path LIKE ? COLLATE NOCASE);
            """,
            bindings: [.text(oldTag), .text(oldTag + "/%")]
        ) { $0.string(0) }

        for noteID in affectedIDs {
            guard let row = try fetchInternalRow(id: noteID) else { continue }
            if row.readOnly { continue }
            let rewritten = rewriteTagInText(row.body, oldTag: oldTag, newTag: newTag, includeChildren: true)
            if rewritten != row.body {
                _ = try updateNoteBody(id: noteID, body: rewritten, nowMs: nowMs)
            }
        }

        // Preserve tag metadata (icon, pinned) on renamed path
        try conn.inTransaction(immediate: true) {
            let meta: (String?, Bool)? = try conn.queryOne(
                "SELECT icon, pinned FROM tags WHERE path = ? COLLATE NOCASE;",
                bindings: [.text(oldTag)],
                map: { ($0.optionalString(0), $0.bool(1)) }
            )
            if let meta {
                try conn.run(
                    """
                    INSERT INTO tags(path, display_path, icon, pinned, modified_at) VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(path) DO UPDATE SET display_path = excluded.display_path, icon = COALESCE(tags.icon, excluded.icon), pinned = MAX(tags.pinned, excluded.pinned), modified_at = excluded.modified_at;
                    """,
                    bindings: [.text(newTag), .text(newTag), .optionalText(meta.0), .bool(meta.1), .int(nowMs)]
                )
                try conn.run("DELETE FROM tags WHERE path = ? COLLATE NOCASE;", bindings: [.text(oldTag)])
            }
            // Update per-tag pins
            try conn.run(
                "UPDATE OR IGNORE note_pins SET scope = ? WHERE scope = ? COLLATE NOCASE;",
                bindings: [.text(newTag), .text(oldTag)]
            )
            try recordChange(entity: "tag", entityID: newTag, nowMs: nowMs)
        }
        return affectedIDs
    }

    /// Removes a tag (and optionally its subtags) from all notes without deleting the notes themselves.
    public func deleteTag(_ rawTag: String, nowMs: Int64 = Note.nowMs()) throws -> [String] {
        let oldTag = rawTag.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        guard !oldTag.isEmpty else { return [] }

        let affectedIDs = try conn.query(
            """
            SELECT DISTINCT n.id FROM notes n
            JOIN note_tags nt ON nt.note_id = n.id
            WHERE n.deleted = 0 AND n.locked = 0 AND (nt.tag_path = ? COLLATE NOCASE OR nt.tag_path LIKE ? COLLATE NOCASE);
            """,
            bindings: [.text(oldTag), .text(oldTag + "/%")]
        ) { $0.string(0) }

        for noteID in affectedIDs {
            guard let row = try fetchInternalRow(id: noteID) else { continue }
            if row.readOnly { continue }
            let rewritten = rewriteTagInText(row.body, oldTag: oldTag, newTag: nil, includeChildren: true)
            if rewritten != row.body {
                _ = try updateNoteBody(id: noteID, body: rewritten, nowMs: nowMs)
            }
        }

        try conn.inTransaction(immediate: true) {
            try conn.run(
                "DELETE FROM tags WHERE path = ? COLLATE NOCASE OR path LIKE ? COLLATE NOCASE;",
                bindings: [.text(oldTag), .text(oldTag + "/%")]
            )
            try conn.run(
                "DELETE FROM note_pins WHERE scope = ? COLLATE NOCASE OR scope LIKE ? COLLATE NOCASE;",
                bindings: [.text(oldTag), .text(oldTag + "/%")]
            )
            try recordChange(entity: "tag", entityID: oldTag, nowMs: nowMs)
        }
        return affectedIDs
    }

    public func setTagIcon(path: String, icon: String?, nowMs: Int64 = Note.nowMs()) throws {
        let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        try conn.inTransaction(immediate: true) {
            try conn.run(
                """
                INSERT INTO tags(path, display_path, icon, pinned, modified_at) VALUES (?, ?, ?, 0, ?)
                ON CONFLICT(path) DO UPDATE SET icon = excluded.icon, modified_at = excluded.modified_at;
                """,
                bindings: [.text(clean), .text(clean), .optionalText(icon), .int(nowMs)]
            )
            try recordChange(entity: "tag", entityID: clean, nowMs: nowMs)
        }
    }

    public func setTagPinned(path: String, pinned: Bool, nowMs: Int64 = Note.nowMs()) throws {
        let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        try conn.inTransaction(immediate: true) {
            try conn.run(
                """
                INSERT INTO tags(path, display_path, icon, pinned, modified_at) VALUES (?, ?, NULL, ?, ?)
                ON CONFLICT(path) DO UPDATE SET pinned = excluded.pinned, modified_at = excluded.modified_at;
                """,
                bindings: [.text(clean), .text(clean), .bool(pinned), .int(nowMs)]
            )
            try recordChange(entity: "tag", entityID: clean, nowMs: nowMs)
        }
    }

    // MARK: - Wiki-link Rewrite on Note Title Change

    public func rewriteWikiLinks(fromOldTitle oldTitle: String, toNewTitle newTitle: String, nowMs: Int64 = Note.nowMs()) throws -> [String] {
        guard !oldTitle.isEmpty && !newTitle.isEmpty && oldTitle != newTitle else { return [] }
        let linkingIDs = try conn.query(
            """
            SELECT DISTINCT nl.source_id FROM note_links nl
            JOIN notes n ON n.id = nl.source_id
            WHERE nl.target_title = ? COLLATE NOCASE AND n.deleted = 0 AND n.locked = 0 AND n.read_only = 0;
            """,
            bindings: [.text(oldTitle)]
        ) { $0.string(0) }

        var updatedIDs: [String] = []
        for sourceID in linkingIDs {
            guard let row = try fetchInternalRow(id: sourceID) else { continue }
            let doc = parser.parse(row.body)
            let matching = doc.wikiLinks.filter {
                $0.targetNote?.caseInsensitiveCompare(oldTitle) == .orderedSame
            }
            if matching.isEmpty { continue }

            // Rewrite in reverse range order so earlier UTF-16 ranges stay valid
            var ns = row.body as NSString
            for link in matching.reversed() {
                var rebuilt = "[[\(newTitle)"
                if let heading = link.targetHeading {
                    rebuilt += "/\(heading)"
                }
                if let alias = link.alias {
                    rebuilt += "|\(alias)"
                }
                rebuilt += "]]"
                ns = ns.replacingCharacters(in: link.range, with: rebuilt) as NSString
            }
            let newBody = ns as String
            if newBody != row.body {
                _ = try updateNoteBody(id: sourceID, body: newBody, nowMs: nowMs)
                updatedIDs.append(sourceID)
            }
        }
        return updatedIDs
    }

    // MARK: - Fold Persistence & Maintenance

    public func setFolded(noteID: String, foldKey: String, folded: Bool) throws {
        try conn.inTransaction(immediate: true) {
            if folded {
                try conn.run(
                    "INSERT OR IGNORE INTO note_folds(note_id, fold_key) VALUES (?, ?);",
                    bindings: [.text(noteID), .text(foldKey)]
                )
            } else {
                try conn.run(
                    "DELETE FROM note_folds WHERE note_id = ? AND fold_key = ?;",
                    bindings: [.text(noteID), .text(foldKey)]
                )
            }
        }
    }

    public func vacuum() throws {
        try conn.execute("VACUUM;")
    }

    /// Atomically applies a full merged remote note snapshot (body, locked cipher/keyID, all metadata flags,
    /// field_versions, conflict_of, FTS5, tags, and links) in ONE SQLite transaction.
    public func applyRemoteNoteState(
        id: String,
        title: String,
        body: String,
        createdAt: Int64,
        modifiedAt: Int64,
        pinned: Bool,
        pinnedInTags: [String],
        archived: Bool,
        trashed: Bool,
        deleted: Bool,
        readOnly: Bool,
        locked: Bool,
        cipher: Data?,
        keyID: String?,
        conflictOf: String?,
        fieldVersions: [String: Int64],
        tags: [String]? = nil
    ) throws {
        if deleted {
            try permanentlyDeleteNote(id: id, nowMs: modifiedAt)
            return
        }
        let parsed = locked ? ParsedDocument(title: title) : parser.parse(body)
        let effectiveTitle = locked ? title : parsed.title
        let effectiveBody = locked ? "" : body
        let effectiveSnippet = locked ? "" : parsed.snippet
        let fvJSON = encodeFieldVersions(fieldVersions)

        try conn.inTransaction(immediate: true) {
            if let existing = try fetchInternalRow(id: id) {
                if !existing.deleted && !existing.locked && existing.indexedRevision > 0 {
                    try conn.run(
                        "INSERT INTO notes_fts(notes_fts, rowid, title, body) VALUES('delete', ?, ?, ?);",
                        bindings: [.int(existing.pk), .text(existing.title), .text(existing.body)]
                    )
                }
                let nextRev = existing.revision + 1
                let indexedRev: Int64 = locked ? 0 : nextRev
                try conn.run(
                    """
                    UPDATE notes SET
                        title = ?, body = ?, snippet = ?, modified_at = ?,
                        pinned = ?, archived = ?, trashed = ?, deleted = 0, read_only = ?,
                        locked = ?, cipher = ?, key_id = ?, conflict_of = ?,
                        word_count = ?, char_count = ?, paragraph_count = ?,
                        has_code = ?, has_wikilinks = ?, todo_open = ?, todo_done = ?,
                        revision = ?, indexed_revision = ?, field_versions = ?
                    WHERE id = ?;
                    """,
                    bindings: [
                        .text(effectiveTitle), .text(effectiveBody), .text(effectiveSnippet), .int(modifiedAt),
                        .bool(pinned), .bool(archived), .bool(trashed), .bool(readOnly),
                        .bool(locked), .optionalBlob(cipher), .optionalText(keyID), .optionalText(conflictOf),
                        .int(parsed.wordCount), .int(parsed.charCount), .int(parsed.paragraphCount),
                        .bool(parsed.hasCode), .bool(parsed.hasWikilinks), .int(parsed.todoOpen), .int(parsed.todoDone),
                        .int(nextRev), .int(indexedRev), .text(fvJSON), .text(id)
                    ]
                )
                if !locked {
                    try conn.run(
                        "INSERT INTO notes_fts(rowid, title, body) VALUES (?, ?, ?);",
                        bindings: [.int(existing.pk), .text(effectiveTitle), .text(effectiveBody)]
                    )
                    try syncDerivedRelations(noteID: id, parsed: parsed, nowMs: modifiedAt)
                } else {
                    try conn.execute("PRAGMA secure_delete = ON;")
                    try conn.run("DELETE FROM note_links WHERE source_id = ?;", bindings: [.text(id)])
                    try conn.run("DELETE FROM note_aliases WHERE note_id = ?;", bindings: [.text(id)])
                    try conn.run("DELETE FROM note_properties WHERE note_id = ?;", bindings: [.text(id)])
                    // Scrub any pre-lock plaintext revisions, attachments, OCR/transcripts, sync_base, and vault_files
                    try conn.run("DELETE FROM note_revisions WHERE note_id = ? AND locked = 0;", bindings: [.text(id)])
                    let oldHashes = try conn.query(
                        "SELECT blob_hash FROM attachments WHERE note_id = ?;",
                        bindings: [.text(id)]
                    ) { $0.string(0) }
                    try conn.run("DELETE FROM attachments WHERE note_id = ?;", bindings: [.text(id)])
                    for oldHash in oldHashes {
                        let refs: Int = try conn.queryOne(
                            "SELECT COUNT(*) FROM attachments WHERE blob_hash = ?;",
                            bindings: [.text(oldHash)],
                            map: { $0.int(0) }
                        ) ?? 0
                        if refs == 0 {
                            if let bt: (Int64, String) = try conn.queryOne(
                                "SELECT pk, extracted_text FROM blob_text WHERE blob_hash = ?;",
                                bindings: [.text(oldHash)],
                                map: { ($0.int64(0), $0.string(1)) }
                            ) {
                                try conn.run("INSERT INTO blob_fts(blob_fts, rowid, extracted_text) VALUES('delete', ?, ?);", bindings: [.int(bt.0), .text(bt.1)])
                                try conn.run("DELETE FROM blob_text WHERE pk = ?;", bindings: [.int(bt.0)])
                            }
                            if let tr: (Int64, String) = try conn.queryOne(
                                "SELECT pk, transcript_text FROM blob_transcripts WHERE blob_hash = ?;",
                                bindings: [.text(oldHash)],
                                map: { ($0.int64(0), $0.string(1)) }
                            ) {
                                try conn.run("INSERT INTO transcript_fts(transcript_fts, rowid, transcript_text) VALUES('delete', ?, ?);", bindings: [.int(tr.0), .text(tr.1)])
                                try conn.run("DELETE FROM blob_transcripts WHERE pk = ?;", bindings: [.int(tr.0)])
                            }
                        }
                    }
                    try conn.run("UPDATE sync_base SET base_body = NULL, base_meta = NULL WHERE entity_kind = 'note' AND entity_id = ?;", bindings: [.text(id)])
                    try conn.run("UPDATE vault_files SET base_body = NULL WHERE note_id = ?;", bindings: [.text(id)])
                    try conn.run("INSERT INTO notes_fts(notes_fts) VALUES('optimize');")
                    if let explicitTags = tags {
                        try conn.run("DELETE FROM note_tags WHERE note_id = ?;", bindings: [.text(id)])
                        for tag in explicitTags {
                            try conn.run(
                                "INSERT OR IGNORE INTO note_tags(note_id, tag_path, display_path) VALUES (?, ?, ?);",
                                bindings: [.text(id), .text(tag), .text(tag)]
                            )
                            try conn.run(
                                "INSERT OR IGNORE INTO tags(path, display_path, icon, pinned, modified_at) VALUES (?, ?, NULL, 0, ?);",
                                bindings: [.text(tag), .text(tag), .int(modifiedAt)]
                            )
                        }
                    }
                }
            } else {
                let indexedRev: Int64 = locked ? 0 : 1
                try conn.run(
                    """
                    INSERT INTO notes (
                        id, title, body, snippet, created_at, modified_at,
                        pinned, archived, trashed, deleted, read_only,
                        locked, cipher, key_id, conflict_of,
                        word_count, char_count, paragraph_count,
                        has_code, has_wikilinks, image_count, file_count,
                        todo_open, todo_done, revision, indexed_revision, field_versions
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?);
                    """,
                    bindings: [
                        .text(id), .text(effectiveTitle), .text(effectiveBody), .text(effectiveSnippet),
                        .int(createdAt), .int(modifiedAt),
                        .bool(pinned), .bool(archived), .bool(trashed), .bool(readOnly),
                        .bool(locked), .optionalBlob(cipher), .optionalText(keyID), .optionalText(conflictOf),
                        .int(parsed.wordCount), .int(parsed.charCount), .int(parsed.paragraphCount),
                        .bool(parsed.hasCode), .bool(parsed.hasWikilinks),
                        .int(parsed.imageCount), .int(parsed.fileCount),
                        .int(parsed.todoOpen), .int(parsed.todoDone),
                        .int(indexedRev), .text(fvJSON)
                    ]
                )
                let pk = conn.lastInsertRowID()
                if !locked {
                    try conn.run(
                        "INSERT INTO notes_fts(rowid, title, body) VALUES (?, ?, ?);",
                        bindings: [.int(pk), .text(effectiveTitle), .text(effectiveBody)]
                    )
                    try syncDerivedRelations(noteID: id, parsed: parsed, nowMs: modifiedAt)
                } else if let explicitTags = tags {
                    for tag in explicitTags {
                        try conn.run(
                            "INSERT OR IGNORE INTO note_tags(note_id, tag_path, display_path) VALUES (?, ?, ?);",
                            bindings: [.text(id), .text(tag), .text(tag)]
                        )
                        try conn.run(
                            "INSERT OR IGNORE INTO tags(path, display_path, icon, pinned, modified_at) VALUES (?, ?, NULL, 0, ?);",
                            bindings: [.text(tag), .text(tag), .int(modifiedAt)]
                        )
                    }
                }
            }
            // Sync pins
            try conn.run("DELETE FROM note_pins WHERE note_id = ?;", bindings: [.text(id)])
            if pinned {
                try conn.run("INSERT OR IGNORE INTO note_pins(note_id, scope) VALUES (?, '');", bindings: [.text(id)])
            }
            for scope in pinnedInTags where !scope.isEmpty {
                try conn.run("INSERT OR IGNORE INTO note_pins(note_id, scope) VALUES (?, ?);", bindings: [.text(id), .text(scope)])
            }
            try recordChange(entity: "note", entityID: id, nowMs: modifiedAt)
        }
        if locked {
            try? conn.checkpointTruncate()
        }
    }

    public func saveSyncBaseMetadata(remote: String, entityKind: String, entityID: String, baseMeta: String, nowMs: Int64 = Note.nowMs()) throws {
        try conn.inTransaction(immediate: true) {
            try conn.run(
                """
                INSERT INTO sync_base(remote, entity_kind, entity_id, base_hash, base_meta, updated_at)
                VALUES (?, ?, ?, '', ?, ?)
                ON CONFLICT(remote, entity_kind, entity_id) DO UPDATE SET
                    base_meta = excluded.base_meta,
                    updated_at = excluded.updated_at;
                """,
                bindings: [.text(remote), .text(entityKind), .text(entityID), .text(baseMeta), .int(nowMs)]
            )
        }
    }

    public func saveSyncSystemFields(remote: String, entityKind: String, entityID: String, systemFields: Data?, baseBody: String?, nowMs: Int64 = Note.nowMs()) throws {
        try conn.inTransaction(immediate: true) {
            try conn.run(
                """
                INSERT INTO sync_base(remote, entity_kind, entity_id, base_hash, base_body, system_fields, updated_at)
                VALUES (?, ?, ?, '', ?, ?, ?)
                ON CONFLICT(remote, entity_kind, entity_id) DO UPDATE SET
                    base_body = excluded.base_body,
                    system_fields = excluded.system_fields,
                    updated_at = excluded.updated_at;
                """,
                bindings: [.text(remote), .text(entityKind), .text(entityID), .optionalText(baseBody), .optionalBlob(systemFields), .int(nowMs)]
            )
        }
    }

    public func checkpointTruncate() throws {
        try conn.checkpointTruncate()
    }

    // MARK: - Revisions, Saved Searches & Vault Files

    /// Explicitly creates a revision snapshot of the note's current state, pruning beyond 50 snapshots.
    @discardableResult
    public func createRevisionSnapshot(noteID: String, nowMs: Int64 = Note.nowMs()) throws -> NoteRevision {
        var created: NoteRevision?
        try conn.inTransaction(immediate: true) {
            guard let row: (title: String, body: String, locked: Bool, cipher: Data?, keyID: String?) = try conn.queryOne(
                "SELECT title, body, locked, cipher, key_id FROM notes WHERE id = ? AND deleted = 0;",
                bindings: [.text(noteID)],
                map: { ($0.string(0), $0.string(1), $0.bool(2), $0.data(3), $0.optionalString(4)) }
            ) else {
                throw EngramError.noteNotFound(noteID)
            }
            let contentHash: String
            let storedBody: String
            let storedCipher: Data?
            let storedKeyID: String?
            if row.locked {
                storedBody = ""
                storedCipher = row.cipher
                storedKeyID = row.keyID
                contentHash = BlobStore.sha256Hex(row.cipher ?? Data())
            } else {
                storedBody = row.body
                storedCipher = nil
                storedKeyID = nil
                contentHash = BlobStore.sha256Hex(Data(row.body.utf8))
            }
            created = try insertRevisionSnapshotInTx(
                noteID: noteID,
                title: row.title,
                body: storedBody,
                cipher: storedCipher,
                keyID: storedKeyID,
                locked: row.locked,
                contentHash: contentHash,
                nowMs: nowMs
            )
        }
        guard let created else { throw EngramError.noteNotFound(noteID) }
        return created
    }

    /// Restores a note's body from a saved revision snapshot (decrypting locked revisions via `keyring`).
    @discardableResult
    public func restoreRevision(
        id: String,
        keyring: [String: SymmetricKey] = [:],
        nowMs: Int64 = Note.nowMs()
    ) throws -> Note {
        guard let rev: (noteID: String, body: String, cipher: Data?, keyID: String?, locked: Bool) = try conn.queryOne(
            "SELECT note_id, body, cipher, key_id, locked FROM note_revisions WHERE id = ?;",
            bindings: [.text(id)],
            map: { ($0.string(0), $0.string(1), $0.data(2), $0.optionalString(3), $0.bool(4)) }
        ) else {
            throw EngramError.noteNotFound(id)
        }

        let restoredBody: String
        if rev.locked {
            guard let cipher = rev.cipher else {
                throw EngramError.vaultLocked
            }
            restoredBody = try Self.decryptRevisionBytes(cipher: cipher, keyID: rev.keyID, keyring: keyring)
        } else {
            restoredBody = rev.body
        }

        guard let existing = try fetchInternalRow(id: rev.noteID), !existing.deleted else {
            throw EngramError.noteNotFound(rev.noteID)
        }
        if existing.locked {
            return try updateLockedNoteBody(id: rev.noteID, newBody: restoredBody, keyring: keyring, nowMs: nowMs)
        }
        guard let res = try updateNoteBody(id: rev.noteID, body: restoredBody, nowMs: nowMs) else {
            throw EngramError.noteNotFound(rev.noteID)
        }
        return res.note
    }

    @discardableResult
    public func saveSavedSearch(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        query: String,
        sortOrder: Int? = nil,
        nowMs: Int64 = Note.nowMs()
    ) throws -> SavedSearch {
        var result: SavedSearch?
        try conn.inTransaction(immediate: true) {
            let existingMeta: (sortOrder: Int, createdAt: Int64)? = try conn.queryOne(
                "SELECT sort_order, created_at FROM saved_searches WHERE id = ?;",
                bindings: [.text(id)],
                map: { ($0.int(0), $0.int64(1)) }
            )
            let resolvedOrder: Int
            if let explicit = sortOrder {
                resolvedOrder = explicit
            } else if let existingMeta {
                resolvedOrder = existingMeta.sortOrder
            } else {
                let maxOrder: Int = try conn.queryOne(
                    "SELECT COALESCE(MAX(sort_order), -1) FROM saved_searches;",
                    map: { $0.int(0) }
                ) ?? -1
                resolvedOrder = maxOrder + 1
            }
            let createdAt = existingMeta?.createdAt ?? nowMs
            try conn.run(
                """
                INSERT INTO saved_searches(id, name, query, sort_order, created_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    query = excluded.query,
                    sort_order = excluded.sort_order;
                """,
                bindings: [.text(id), .text(name), .text(query), .int(resolvedOrder), .int(createdAt)]
            )
            result = SavedSearch(id: id, name: name, query: query, sortOrder: resolvedOrder, createdAt: createdAt)
        }
        return result ?? SavedSearch(id: id, name: name, query: query, sortOrder: sortOrder ?? 0, createdAt: nowMs)
    }

    public func deleteSavedSearch(id: String) throws {
        try conn.inTransaction(immediate: true) {
            try conn.run("DELETE FROM saved_searches WHERE id = ?;", bindings: [.text(id)])
        }
    }

    public func upsertVaultFile(_ record: VaultFileRecord) throws {
        try conn.inTransaction(immediate: true) {
            try conn.run(
                """
                INSERT INTO vault_files(note_id, rel_path, mtime_ns, size, content_sha256, base_body, base_hash)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(note_id) DO UPDATE SET
                    rel_path = excluded.rel_path,
                    mtime_ns = excluded.mtime_ns,
                    size = excluded.size,
                    content_sha256 = excluded.content_sha256,
                    base_body = excluded.base_body,
                    base_hash = excluded.base_hash;
                """,
                bindings: [
                    .text(record.noteID),
                    .text(record.relPath),
                    .int(record.mtimeNs),
                    .int(record.size),
                    .text(record.contentSHA256),
                    .optionalText(record.baseBody),
                    .text(record.baseHash)
                ]
            )
        }
    }

    public func deleteVaultFile(noteID: String) throws {
        try conn.inTransaction(immediate: true) {
            try conn.run("DELETE FROM vault_files WHERE note_id = ?;", bindings: [.text(noteID)])
        }
    }

    internal static func decryptRevisionBytes(cipher: Data, keyID: String?, keyring: [String: SymmetricKey]) throws -> String {
        if let kid = keyID, let key = keyring[kid] {
            if let plain = try? VaultCrypto.openBytes(cipher, using: key) {
                return String(decoding: plain, as: UTF8.self)
            }
            // Fallback in case the cipher stores a full SealedNotePayload (e.g., force-snapshot of an already locked note)
            if let payload = try? VaultCrypto.openNotePayload(cipher, using: key) {
                return payload.body
            }
        }
        for key in keyring.values {
            if let plain = try? VaultCrypto.openBytes(cipher, using: key) {
                return String(decoding: plain, as: UTF8.self)
            }
            if let payload = try? VaultCrypto.openNotePayload(cipher, using: key) {
                return payload.body
            }
        }
        throw EngramError.vaultLocked
    }

    @discardableResult
    private func insertRevisionSnapshotInTx(
        noteID: String,
        title: String,
        body: String,
        cipher: Data?,
        keyID: String?,
        locked: Bool,
        contentHash: String,
        nowMs: Int64
    ) throws -> NoteRevision {
        let revID = UUID().uuidString.lowercased()
        try conn.run(
            """
            INSERT INTO note_revisions(id, note_id, created_at, title, body, cipher, key_id, locked, content_hash)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(revID), .text(noteID), .int(nowMs), .text(title), .text(body),
                .optionalBlob(cipher), .optionalText(keyID), .bool(locked), .text(contentHash)
            ]
        )
        // Prune snapshots beyond 50 per note
        try conn.run(
            """
            DELETE FROM note_revisions
            WHERE note_id = ? AND id NOT IN (
                SELECT id FROM note_revisions
                WHERE note_id = ?
                ORDER BY created_at DESC, rowid DESC
                LIMIT 50
            );
            """,
            bindings: [.text(noteID), .text(noteID)]
        )
        return NoteRevision(
            id: revID,
            noteID: noteID,
            createdAt: nowMs,
            title: title,
            body: locked ? "" : body,
            locked: locked,
            contentHash: contentHash
        )
    }

    @discardableResult
    internal func executeAttachmentTransaction<T>(_ body: (SQLiteConnection) throws -> T) throws -> T {
        try conn.inTransaction(immediate: true) {
            try body(conn)
        }
    }

    // MARK: - Private Helpers

    private struct InternalNoteRow {
        let pk: Int64
        let id: String
        let title: String
        let body: String
        let createdAt: Int64
        let modifiedAt: Int64
        let pinned: Bool
        let archived: Bool
        let trashed: Bool
        let deleted: Bool
        let readOnly: Bool
        let locked: Bool
        let conflictOf: String?
        let revision: Int64
        let indexedRevision: Int64
        let fieldVersionsJSON: String
    }

    private func fetchInternalRow(id: String) throws -> InternalNoteRow? {
        try conn.queryOne(
            """
            SELECT pk, id, title, body, created_at, modified_at,
                   pinned, archived, trashed, deleted, read_only, locked,
                   conflict_of, revision, indexed_revision, field_versions
            FROM notes WHERE id = ?;
            """,
            bindings: [.text(id)]
        ) { row in
            InternalNoteRow(
                pk: row.int64(0),
                id: row.string(1),
                title: row.string(2),
                body: row.string(3),
                createdAt: row.int64(4),
                modifiedAt: row.int64(5),
                pinned: row.bool(6),
                archived: row.bool(7),
                trashed: row.bool(8),
                deleted: row.bool(9),
                readOnly: row.bool(10),
                locked: row.bool(11),
                conflictOf: row.optionalString(12),
                revision: row.int64(13),
                indexedRevision: row.int64(14),
                fieldVersionsJSON: row.string(15)
            )
        }
    }

    private func fetchPinnedScopes(noteID: String) throws -> [String] {
        try conn.query(
            "SELECT scope FROM note_pins WHERE note_id = ? AND scope != '' ORDER BY scope COLLATE NOCASE;",
            bindings: [.text(noteID)]
        ) { $0.string(0) }
    }

    private func syncDerivedRelations(noteID: String, parsed: ParsedDocument, nowMs: Int64) throws {
        try conn.run("DELETE FROM note_tags WHERE note_id = ?;", bindings: [.text(noteID)])
        for tag in parsed.tags {
            try conn.run(
                "INSERT OR IGNORE INTO note_tags(note_id, tag_path, display_path) VALUES (?, ?, ?);",
                bindings: [.text(noteID), .text(tag), .text(tag)]
            )
            try conn.run(
                "INSERT OR IGNORE INTO tags(path, display_path, icon, pinned, modified_at) VALUES (?, ?, NULL, 0, ?);",
                bindings: [.text(tag), .text(tag), .int(nowMs)]
            )
        }

        try conn.run("DELETE FROM note_links WHERE source_id = ?;", bindings: [.text(noteID)])
        for link in parsed.wikiLinks {
            if let target = link.targetNote, !target.isEmpty {
                try conn.run(
                    "INSERT INTO note_links(source_id, target_title, target_heading, alias) VALUES (?, ?, ?, ?);",
                    bindings: [.text(noteID), .text(target), .optionalText(link.targetHeading), .optionalText(link.alias)]
                )
            }
        }
        for embed in parsed.embeds {
            if let target = embed.targetNote, !target.isEmpty {
                try conn.run(
                    "INSERT INTO note_links(source_id, target_title, target_heading, alias) VALUES (?, ?, ?, ?);",
                    bindings: [.text(noteID), .text(target), .optionalText(embed.targetHeading), .optionalText(embed.alias)]
                )
            }
        }

        try conn.run("DELETE FROM note_aliases WHERE note_id = ?;", bindings: [.text(noteID)])
        for alias in parsed.aliases where !alias.isEmpty {
            try conn.run(
                "INSERT OR IGNORE INTO note_aliases(note_id, alias) VALUES (?, ?);",
                bindings: [.text(noteID), .text(alias)]
            )
        }

        try conn.run("DELETE FROM note_properties WHERE note_id = ?;", bindings: [.text(noteID)])
        for prop in parsed.properties where !prop.key.isEmpty {
            try conn.run(
                "INSERT OR REPLACE INTO note_properties(note_id, key, value_type, value_text) VALUES (?, ?, ?, ?);",
                bindings: [.text(noteID), .text(prop.key), .text(prop.valueType.rawValue), .text(prop.valueText)]
            )
        }
    }

    private func recordChange(entity: String, entityID: String, nowMs: Int64) throws {
        try conn.run(
            "INSERT INTO change_log(entity, entity_id, origin, created_at) VALUES (?, ?, ?, ?);",
            bindings: [.text(entity), .text(entityID), .text(origin), .int(nowMs)]
        )
    }

    private func rewriteTagInText(_ text: String, oldTag: String, newTag: String?, includeChildren: Bool) -> String {
        let doc = parser.parse(text)
        let matches = doc.spans.compactMap { span -> (NSRange, String)? in
            guard case let .tag(path) = span.kind else { return nil }
            let lowerPath = path.lowercased()
            let lowerOld = oldTag.lowercased()
            if lowerPath == lowerOld {
                return (span.range, "")
            }
            if includeChildren && lowerPath.hasPrefix(lowerOld + "/") {
                let suffix = String(path.dropFirst(oldTag.count))
                return (span.range, suffix)
            }
            return nil
        }
        guard !matches.isEmpty else { return text }

        var ns = text as NSString
        for (range, suffix) in matches.reversed() {
            if let newTag {
                let fullNew = newTag + suffix
                let replacement = fullNew.contains(" ") ? "#\(fullNew)#" : "#\(fullNew)"
                ns = ns.replacingCharacters(in: range, with: replacement) as NSString
            } else {
                // Remove tag and tidy one adjacent space if present
                var removeRange = range
                if NSMaxRange(removeRange) < ns.length && ns.substring(with: NSRange(location: NSMaxRange(removeRange), length: 1)) == " " {
                    removeRange.length += 1
                } else if removeRange.location > 0 && ns.substring(with: NSRange(location: removeRange.location - 1, length: 1)) == " " {
                    removeRange.location -= 1
                    removeRange.length += 1
                }
                ns = ns.replacingCharacters(in: removeRange, with: "") as NSString
            }
        }
        return ns as String
    }

    private func decodeFieldVersions(_ json: String) -> [String: Int64] {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONDecoder().decode([String: Int64].self, from: data) else {
            return [:]
        }
        // Clamp remote fieldVersions so a malicious Int64.max value can never overflow on `+ 1`.
        let maxSafe: Int64 = Int64.max - 1_000_000
        return dict.mapValues { max(0, min($0, maxSafe)) }
    }

    private func encodeFieldVersions(_ dict: [String: Int64]) -> String {
        guard let data = try? JSONEncoder().encode(dict),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}

/// Dedicated read-only WAL connection with `interrupt()` support so live search queries
/// can execute off the main thread and supersede stale in-flight queries cleanly.
public final class DatabaseReader: @unchecked Sendable {
    private let conn: SQLiteConnection
    private let queue = DispatchQueue(label: "com.zfleeman.engram.db.reader", qos: .userInitiated)

    public init(databasePath: String) throws {
        self.conn = try SQLiteConnection(path: databasePath, readOnly: true)
    }

    public func interruptCurrentRead() {
        conn.interrupt()
    }

    public func fetchNote(id: String) async throws -> Note? {
        try await runRead { conn in
            try conn.queryOne(
                """
                SELECT id, title, body, snippet, created_at, modified_at,
                       pinned, archived, trashed, deleted, read_only, locked,
                       cipher, conflict_of, word_count, char_count, paragraph_count,
                       has_code, has_wikilinks, image_count, file_count, todo_open, todo_done
                FROM notes WHERE id = ? AND deleted = 0;
                """,
                bindings: [.text(id)]
            ) { row in
                Note(
                    id: row.string(0),
                    title: row.string(1),
                    body: row.string(2),
                    snippet: row.string(3),
                    createdAt: row.int64(4),
                    modifiedAt: row.int64(5),
                    pinned: row.bool(6),
                    archived: row.bool(7),
                    trashed: row.bool(8),
                    deleted: row.bool(9),
                    readOnly: row.bool(10),
                    locked: row.bool(11),
                    cipher: row.data(12),
                    conflictOf: row.optionalString(13),
                    wordCount: row.int(14),
                    charCount: row.int(15),
                    paragraphCount: row.int(16),
                    hasCode: row.bool(17),
                    hasWikilinks: row.bool(18),
                    imageCount: row.int(19),
                    fileCount: row.int(20),
                    todoOpen: row.int(21),
                    todoDone: row.int(22)
                )
            }
            .map { note in
                var hydrated = note
                hydrated.tags = (try? conn.query(
                    "SELECT display_path FROM note_tags WHERE note_id = ? ORDER BY display_path COLLATE NOCASE;",
                    bindings: [.text(note.id)]
                ) { $0.string(0) }) ?? []
                hydrated.pinnedInTags = (try? conn.query(
                    "SELECT scope FROM note_pins WHERE note_id = ? AND scope != '' ORDER BY scope COLLATE NOCASE;",
                    bindings: [.text(note.id)]
                ) { $0.string(0) }) ?? []
                return hydrated
            }
        }
    }

    public func fetchNoteByTitle(_ title: String) async throws -> Note? {
        let matchedID: String? = try await runRead { conn in
            try conn.queryOne(
                "SELECT id FROM notes WHERE title = ? COLLATE NOCASE AND deleted = 0 AND trashed = 0 ORDER BY modified_at DESC LIMIT 1;",
                bindings: [.text(title)]
            ) { $0.string(0) }
        }
        guard let id = matchedID else { return nil }
        return try await fetchNote(id: id)
    }

    public func fetchNoteByTitleOrAlias(_ name: String) async throws -> Note? {
        if let direct = try await fetchNoteByTitle(name) {
            return direct
        }
        let matchedID: String? = try await runRead { conn in
            try conn.queryOne(
                """
                SELECT n.id FROM note_aliases na
                JOIN notes n ON n.id = na.note_id
                WHERE na.alias = ? COLLATE NOCASE AND n.deleted = 0 AND n.trashed = 0
                ORDER BY n.modified_at DESC LIMIT 1;
                """,
                bindings: [.text(name)]
            ) { $0.string(0) }
        }
        guard let id = matchedID else { return nil }
        return try await fetchNote(id: id)
    }

    public func listAllNoteTitlesAndAliases() async throws -> [(id: String, title: String, aliases: [String], modifiedAt: Int64)] {
        try await runRead { conn in
            let notes = try conn.query(
                "SELECT id, title, modified_at FROM notes WHERE deleted = 0 AND trashed = 0 ORDER BY modified_at DESC;"
            ) { ($0.string(0), $0.string(1), $0.int64(2)) }
            let aliasRows = try conn.query(
                "SELECT note_id, alias FROM note_aliases ORDER BY alias COLLATE NOCASE;"
            ) { ($0.string(0), $0.string(1)) }
            var aliasMap: [String: [String]] = [:]
            for (nid, alias) in aliasRows {
                aliasMap[nid, default: []].append(alias)
            }
            return notes.map { (id: $0.0, title: $0.1, aliases: aliasMap[$0.0] ?? [], modifiedAt: $0.2) }
        }
    }

    public func listNotes(
        section: LibrarySection = .notes,
        searchQuery: SearchQuery? = nil,
        workspaceTag: String? = nil,
        sortOrder: NoteSortOrder = .modifiedDescending,
        now: Date = Date()
    ) async throws -> [NoteSummary] {
        try await runRead { conn in
            var clauses: [String] = ["n.deleted = 0"]
            var bindings: [SQLiteValue] = []

            let currentTagScope: String?
            switch section {
            case .archive:
                clauses.append("n.archived = 1 AND n.trashed = 0")
                currentTagScope = nil
            case .trash:
                clauses.append("n.trashed = 1")
                currentTagScope = nil
            case .notes:
                clauses.append("n.archived = 0 AND n.trashed = 0")
                currentTagScope = nil
            case .untagged:
                clauses.append("n.archived = 0 AND n.trashed = 0 AND NOT EXISTS (SELECT 1 FROM note_tags nt WHERE nt.note_id = n.id)")
                currentTagScope = nil
            case .todo:
                clauses.append("n.archived = 0 AND n.trashed = 0 AND n.todo_open > 0")
                currentTagScope = nil
            case .today:
                let startOfDay = Int64(Calendar.current.startOfDay(for: now).timeIntervalSince1970 * 1000)
                clauses.append("n.archived = 0 AND n.trashed = 0 AND n.modified_at >= ?")
                bindings.append(.int(startOfDay))
                currentTagScope = nil
            case .pinned:
                clauses.append("n.archived = 0 AND n.trashed = 0 AND (n.pinned = 1 OR EXISTS (SELECT 1 FROM note_pins np WHERE np.note_id = n.id))")
                currentTagScope = nil
            case .locked:
                clauses.append("n.archived = 0 AND n.trashed = 0 AND n.locked = 1")
                currentTagScope = nil
            case let .tag(path):
                clauses.append("n.archived = 0 AND n.trashed = 0")
                clauses.append("EXISTS (SELECT 1 FROM note_tags nt WHERE nt.note_id = n.id AND (nt.tag_path = ? COLLATE NOCASE OR nt.tag_path LIKE ? COLLATE NOCASE))")
                bindings.append(.text(path))
                bindings.append(.text(path + "/%"))
                currentTagScope = path
            case let .savedSearch(_, _, savedQueryStr):
                clauses.append("n.archived = 0 AND n.trashed = 0")
                let parsedSaved = SearchQuery.parse(savedQueryStr, now: now)
                if let compiledSaved = parsedSaved.compileSQL() {
                    clauses.append("(\(compiledSaved.whereClause))")
                    bindings.append(contentsOf: compiledSaved.bindings)
                }
                currentTagScope = nil
            }

            // Optional Tag-as-Workspace scoping (applies across notes, search, Archive, Trash)
            if let ws = workspaceTag?.trimmingCharacters(in: CharacterSet(charactersIn: "# /")), !ws.isEmpty {
                clauses.append("EXISTS (SELECT 1 FROM note_tags ws_nt WHERE ws_nt.note_id = n.id AND (ws_nt.tag_path = ? COLLATE NOCASE OR ws_nt.tag_path LIKE ? COLLATE NOCASE))")
                bindings.append(.text(ws))
                bindings.append(.text(ws + "/%"))
            }

            if let query = searchQuery, let compiled = query.compileSQL() {
                clauses.append("(\(compiled.whereClause))")
                bindings.append(contentsOf: compiled.bindings)
            }

            let orderExpr: String
            switch sortOrder {
            case .modifiedDescending: orderExpr = "n.modified_at DESC"
            case .modifiedAscending: orderExpr = "n.modified_at ASC"
            case .createdDescending: orderExpr = "n.created_at DESC"
            case .createdAscending: orderExpr = "n.created_at ASC"
            case .titleAscending: orderExpr = "n.title COLLATE NOCASE ASC"
            case .titleDescending: orderExpr = "n.title COLLATE NOCASE DESC"
            }

            let pinScopeExpr: String
            if let scope = currentTagScope {
                pinScopeExpr = "CASE WHEN n.pinned = 1 OR EXISTS (SELECT 1 FROM note_pins np WHERE np.note_id = n.id AND np.scope = ? COLLATE NOCASE) THEN 1 ELSE 0 END"
                bindings.insert(.text(scope), at: 0)
            } else {
                pinScopeExpr = "n.pinned"
            }

            let sql = """
                SELECT n.id, n.title, n.snippet, n.created_at, n.modified_at,
                       n.pinned, \(pinScopeExpr) AS pinned_in_scope,
                       n.archived, n.trashed, n.read_only, n.locked, n.conflict_of,
                       n.todo_open, n.todo_done, n.image_count, n.file_count,
                       (SELECT a.blob_hash FROM attachments a WHERE a.note_id = n.id AND a.kind IN ('image', 'gif') ORDER BY a.created_at ASC LIMIT 1) AS thumb_hash
                FROM notes n
                WHERE \(clauses.joined(separator: " AND "))
                ORDER BY
                    (CASE WHEN n.conflict_of IS NOT NULL THEN 0 ELSE 1 END) ASC,
                    pinned_in_scope DESC,
                    \(orderExpr);
                """

            var summaries = try conn.query(sql, bindings: bindings) { row in
                NoteSummary(
                    id: row.string(0),
                    title: row.string(1),
                    snippet: row.bool(10) ? "" : row.string(2),
                    createdAt: row.int64(3),
                    modifiedAt: row.int64(4),
                    pinned: row.bool(5),
                    pinnedInScope: row.bool(6),
                    archived: row.bool(7),
                    trashed: row.bool(8),
                    readOnly: row.bool(9),
                    locked: row.bool(10),
                    conflictOf: row.optionalString(11),
                    todoOpen: row.int(12),
                    todoDone: row.int(13),
                    imageCount: row.int(14),
                    fileCount: row.int(15),
                    firstImageBlobHash: row.bool(10) ? nil : row.optionalString(16)
                )
            }

            // Batch-attach tags for displayed rows
            if !summaries.isEmpty {
                let placeholders = Array(repeating: "?", count: summaries.count).joined(separator: ",")
                let idBindings = summaries.map { SQLiteValue.text($0.id) }
                let pairs = try conn.query(
                    "SELECT note_id, display_path FROM note_tags WHERE note_id IN (\(placeholders)) ORDER BY display_path COLLATE NOCASE;",
                    bindings: idBindings
                ) { ($0.string(0), $0.string(1)) }
                var map: [String: [String]] = [:]
                for (nid, tag) in pairs {
                    map[nid, default: []].append(tag)
                }
                for idx in summaries.indices {
                    summaries[idx].tags = map[summaries[idx].id] ?? []
                }
            }

            return summaries
        }
    }

    public func sectionCounts(workspaceTag: String? = nil, now: Date = Date()) async throws -> SectionCounts {
        try await runRead { conn in
            let startOfDay = Int64(Calendar.current.startOfDay(for: now).timeIntervalSince1970 * 1000)
            let wsFilter: String
            var bindings: [SQLiteValue] = [.int(startOfDay)]
            if let ws = workspaceTag?.trimmingCharacters(in: CharacterSet(charactersIn: "# /")), !ws.isEmpty {
                wsFilter = " AND EXISTS (SELECT 1 FROM note_tags ws_nt WHERE ws_nt.note_id = n.id AND (ws_nt.tag_path = ? COLLATE NOCASE OR ws_nt.tag_path LIKE ? COLLATE NOCASE))"
                bindings.append(.text(ws))
                bindings.append(.text(ws + "/%"))
            } else {
                wsFilter = ""
            }

            let sql = """
                SELECT
                    SUM(CASE WHEN n.archived = 0 AND n.trashed = 0 THEN 1 ELSE 0 END) AS notes_count,
                    SUM(CASE WHEN n.archived = 0 AND n.trashed = 0 AND NOT EXISTS (SELECT 1 FROM note_tags nt WHERE nt.note_id = n.id) THEN 1 ELSE 0 END) AS untagged_count,
                    SUM(CASE WHEN n.archived = 0 AND n.trashed = 0 AND n.todo_open > 0 THEN 1 ELSE 0 END) AS todo_count,
                    SUM(CASE WHEN n.archived = 0 AND n.trashed = 0 AND n.modified_at >= ? THEN 1 ELSE 0 END) AS today_count,
                    SUM(CASE WHEN n.archived = 0 AND n.trashed = 0 AND (n.pinned = 1 OR EXISTS (SELECT 1 FROM note_pins np WHERE np.note_id = n.id)) THEN 1 ELSE 0 END) AS pinned_count,
                    SUM(CASE WHEN n.archived = 0 AND n.trashed = 0 AND n.locked = 1 THEN 1 ELSE 0 END) AS locked_count,
                    SUM(CASE WHEN n.archived = 1 AND n.trashed = 0 THEN 1 ELSE 0 END) AS archive_count,
                    SUM(CASE WHEN n.trashed = 1 THEN 1 ELSE 0 END) AS trash_count
                FROM notes n
                WHERE n.deleted = 0\(wsFilter);
                """

            return try conn.queryOne(sql, bindings: bindings) { row in
                SectionCounts(
                    notes: row.int(0),
                    untagged: row.int(1),
                    todo: row.int(2),
                    today: row.int(3),
                    pinned: row.int(4),
                    locked: row.int(5),
                    archive: row.int(6),
                    trash: row.int(7)
                )
            } ?? SectionCounts()
        }
    }

    public func listTags(workspaceTag: String? = nil) async throws -> [TagInfo] {
        try await runRead { conn in
            let sql = """
                SELECT nt.display_path, COUNT(DISTINCT nt.note_id) AS cnt,
                       t.icon, COALESCE(t.pinned, 0), COALESCE(t.modified_at, 0)
                FROM note_tags nt
                JOIN notes n ON n.id = nt.note_id
                LEFT JOIN tags t ON t.path = nt.tag_path COLLATE NOCASE
                WHERE n.deleted = 0 AND n.trashed = 0 AND n.archived = 0
                GROUP BY LOWER(nt.tag_path)
                ORDER BY COALESCE(t.pinned, 0) DESC, nt.display_path COLLATE NOCASE ASC;
                """
            let all = try conn.query(sql) { row in
                TagInfo(
                    path: row.string(0),
                    icon: row.optionalString(2),
                    pinned: row.bool(3),
                    noteCount: row.int(1),
                    modifiedAt: row.int64(4)
                )
            }
            guard let ws = workspaceTag?.trimmingCharacters(in: CharacterSet(charactersIn: "# /")), !ws.isEmpty else {
                return all
            }
            let lowerWS = ws.lowercased()
            return all.filter {
                let p = $0.path.lowercased()
                return p == lowerWS || p.hasPrefix(lowerWS + "/")
            }
        }
    }

    public func fetchTagTree(workspaceTag: String? = nil) async throws -> [TagTreeNode] {
        let tags = try await listTags(workspaceTag: workspaceTag)
        return TagTreeNode.buildTree(from: tags, workspacePrefix: workspaceTag)
    }

    /// Finds explicit `[[Title]]` / `[[Alias]]` backlinks and plain-text unlinked mentions for the Info Panel.
    public func backlinksAndMentions(forNoteID noteID: String, title: String) async throws -> (linked: [BacklinkMatch], unlinked: [BacklinkMatch]) {
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty else {
            return ([], [])
        }
        return try await runRead { conn in
            let aliases = try conn.query(
                "SELECT alias FROM note_aliases WHERE note_id = ?;",
                bindings: [.text(noteID)]
            ) { $0.string(0) }
            let targetNames = [title] + aliases.filter { !$0.isEmpty }
            let placeholders = Array(repeating: "? COLLATE NOCASE", count: targetNames.count).joined(separator: ", ")
            var linkBindings = targetNames.map { SQLiteValue.text($0) }
            linkBindings.append(.text(noteID))

            let linkedRows = try conn.query(
                """
                SELECT DISTINCT n.id, n.title, n.body
                FROM note_links nl
                JOIN notes n ON n.id = nl.source_id
                WHERE nl.target_title IN (\(placeholders))
                  AND n.id != ? AND n.deleted = 0 AND n.trashed = 0 AND n.locked = 0
                ORDER BY n.modified_at DESC;
                """,
                bindings: linkBindings
            ) { ($0.string(0), $0.string(1), $0.string(2)) }

            var linked: [BacklinkMatch] = []
            var linkedNoteIDs = Set<String>()
            for (nid, ntitle, body) in linkedRows {
                linkedNoteIDs.insert(nid)
                let lines = body.components(separatedBy: "\n")
                for (idx, line) in lines.enumerated() {
                    if targetNames.contains(where: { line.localizedCaseInsensitiveContains("[[\($0)") }) {
                        linked.append(BacklinkMatch(
                            noteID: nid,
                            noteTitle: ntitle.isEmpty ? "Untitled" : ntitle,
                            contextLine: line.trimmingCharacters(in: .whitespaces),
                            lineNumber: idx + 1,
                            isExplicitLink: true
                        ))
                        break
                    }
                }
            }

            // Unlinked mentions (exact title in plain text, excluding already-linked notes)
            var unlinked: [BacklinkMatch] = []
            if title.count >= 3 {
                let likePattern = "%" + title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
                let candidates = try conn.query(
                    """
                    SELECT n.id, n.title, n.body FROM notes n
                    WHERE n.id != ? AND n.deleted = 0 AND n.trashed = 0 AND n.archived = 0 AND n.locked = 0
                      AND n.body LIKE ? ESCAPE '\\' COLLATE NOCASE
                    ORDER BY n.modified_at DESC LIMIT 50;
                    """,
                    bindings: [.text(noteID), .text(likePattern)]
                ) { ($0.string(0), $0.string(1), $0.string(2)) }

                for (nid, ntitle, body) in candidates where !linkedNoteIDs.contains(nid) {
                    let lines = body.components(separatedBy: "\n")
                    for (idx, line) in lines.enumerated() {
                        if line.localizedCaseInsensitiveContains(title) && !line.localizedCaseInsensitiveContains("[[\(title)") {
                            unlinked.append(BacklinkMatch(
                                noteID: nid,
                                noteTitle: ntitle.isEmpty ? "Untitled" : ntitle,
                                contextLine: line.trimmingCharacters(in: .whitespaces),
                                lineNumber: idx + 1,
                                isExplicitLink: false
                            ))
                            break
                        }
                    }
                }
            }

            return (linked, unlinked)
        }
    }

    public func fetchSyncMetadata(noteID: String) async throws -> (keyID: String?, fieldVersions: [String: Int64])? {
        try await runRead { conn in
            try conn.queryOne(
                "SELECT key_id, field_versions FROM notes WHERE id = ?;",
                bindings: [.text(noteID)]
            ) { row in
                let fv: [String: Int64] = {
                    guard let d = row.string(1).data(using: .utf8),
                          let decoded = try? JSONDecoder().decode([String: Int64].self, from: d) else { return [:] }
                    return decoded
                }()
                return (row.optionalString(0), fv)
            }
        }
    }

    public func fetchAllSyncBaseMetadata(remote: String, entityKind: String) async throws -> [String: String] {
        try await runRead { conn in
            let rows = try conn.query(
                "SELECT entity_id, base_meta FROM sync_base WHERE remote = ? AND entity_kind = ? AND base_meta IS NOT NULL;",
                bindings: [.text(remote), .text(entityKind)]
            ) { ($0.string(0), $0.string(1)) }
            return Dictionary(uniqueKeysWithValues: rows)
        }
    }

    public func hasOtherNote(withTitle title: String, excludingID noteID: String) async throws -> Bool {
        try await runRead { conn in
            let count: Int = try conn.queryOne(
                "SELECT COUNT(*) FROM notes WHERE id != ? AND title = ? COLLATE NOCASE AND deleted = 0 AND trashed = 0;",
                bindings: [.text(noteID), .text(title)],
                map: { $0.int(0) }
            ) ?? 0
            return count > 0
        }
    }

    public func lockedNoteCount(withTag tagPath: String) async throws -> Int {
        try await runRead { conn in
            try conn.queryOne(
                """
                SELECT COUNT(DISTINCT n.id) FROM notes n
                JOIN note_tags nt ON nt.note_id = n.id
                WHERE n.deleted = 0 AND n.locked = 1
                  AND (nt.tag_path = ? COLLATE NOCASE OR nt.tag_path LIKE ? COLLATE NOCASE);
                """,
                bindings: [.text(tagPath), .text(tagPath + "/%")],
                map: { $0.int(0) }
            ) ?? 0
        }
    }

    public func fetchHeadings(forNoteTitle title: String) async throws -> [ParsedHeading] {
        guard let note = try await fetchNoteByTitle(title), !note.locked else { return [] }
        return MarkdownParser().parse(note.body).headings
    }

    public func fetchSyncSystemFields(remote: String, entityKind: String, entityID: String) async throws -> Data? {
        try await runRead { conn in
            try conn.queryOne(
                "SELECT system_fields FROM sync_base WHERE remote = ? AND entity_kind = ? AND entity_id = ?;",
                bindings: [.text(remote), .text(entityKind), .text(entityID)]
            ) { $0.data(0) } ?? nil
        }
    }

    public func fetchFoldKeys(noteID: String) async throws -> Set<String> {
        try await runRead { conn in
            let keys = try conn.query(
                "SELECT fold_key FROM note_folds WHERE note_id = ?;",
                bindings: [.text(noteID)]
            ) { $0.string(0) }
            return Set(keys)
        }
    }

    public func listAllNoteTitles() async throws -> [(id: String, title: String)] {
        try await runRead { conn in
            try conn.query(
                "SELECT id, title FROM notes WHERE deleted = 0 AND trashed = 0 AND title != '' ORDER BY modified_at DESC;"
            ) { ($0.string(0), $0.string(1)) }
        }
    }

    // MARK: - Revisions, Saved Searches, Vault Files, Table View & Knowledge Graph

    public func listRevisions(noteID: String) async throws -> [NoteRevision] {
        try await runRead { conn in
            try conn.query(
                """
                SELECT id, note_id, created_at, title, body, locked, content_hash
                FROM note_revisions
                WHERE note_id = ?
                ORDER BY created_at DESC, rowid DESC;
                """,
                bindings: [.text(noteID)]
            ) { row in
                let isLocked = row.bool(5)
                return NoteRevision(
                    id: row.string(0),
                    noteID: row.string(1),
                    createdAt: row.int64(2),
                    title: row.string(3),
                    body: isLocked ? "" : row.string(4),
                    locked: isLocked,
                    contentHash: row.string(6)
                )
            }
        }
    }

    public func fetchRevisionBody(id: String, keyring: [String: SymmetricKey] = [:]) async throws -> String {
        let rev: (body: String, cipher: Data?, keyID: String?, locked: Bool)? = try await runRead { conn in
            try conn.queryOne(
                "SELECT body, cipher, key_id, locked FROM note_revisions WHERE id = ?;",
                bindings: [.text(id)],
                map: { ($0.string(0), $0.data(1), $0.optionalString(2), $0.bool(3)) }
            )
        }
        guard let rev else { throw EngramError.noteNotFound(id) }
        if !rev.locked {
            return rev.body
        }
        guard let cipher = rev.cipher else { throw EngramError.vaultLocked }
        return try DatabaseWriter.decryptRevisionBytes(cipher: cipher, keyID: rev.keyID, keyring: keyring)
    }

    public func listSavedSearches() async throws -> [SavedSearch] {
        try await runRead { conn in
            try conn.query(
                "SELECT id, name, query, sort_order, created_at FROM saved_searches ORDER BY sort_order ASC, created_at ASC;"
            ) { row in
                SavedSearch(
                    id: row.string(0),
                    name: row.string(1),
                    query: row.string(2),
                    sortOrder: row.int(3),
                    createdAt: row.int64(4)
                )
            }
        }
    }

    public func listVaultFiles() async throws -> [VaultFileRecord] {
        try await runRead { conn in
            try conn.query(
                "SELECT note_id, rel_path, mtime_ns, size, content_sha256, base_body, base_hash FROM vault_files ORDER BY rel_path COLLATE NOCASE ASC;"
            ) { row in
                VaultFileRecord(
                    noteID: row.string(0),
                    relPath: row.string(1),
                    mtimeNs: row.int64(2),
                    size: row.int64(3),
                    contentSHA256: row.string(4),
                    baseBody: row.optionalString(5),
                    baseHash: row.string(6)
                )
            }
        }
    }

    public func fetchVaultFile(relPath: String) async throws -> VaultFileRecord? {
        try await runRead { conn in
            try conn.queryOne(
                "SELECT note_id, rel_path, mtime_ns, size, content_sha256, base_body, base_hash FROM vault_files WHERE rel_path = ? COLLATE NOCASE;",
                bindings: [.text(relPath)]
            ) { row in
                VaultFileRecord(
                    noteID: row.string(0),
                    relPath: row.string(1),
                    mtimeNs: row.int64(2),
                    size: row.int64(3),
                    contentSHA256: row.string(4),
                    baseBody: row.optionalString(5),
                    baseHash: row.string(6)
                )
            }
        }
    }

    public func fetchVaultFile(noteID: String) async throws -> VaultFileRecord? {
        try await runRead { conn in
            try conn.queryOne(
                "SELECT note_id, rel_path, mtime_ns, size, content_sha256, base_body, base_hash FROM vault_files WHERE note_id = ?;",
                bindings: [.text(noteID)]
            ) { row in
                VaultFileRecord(
                    noteID: row.string(0),
                    relPath: row.string(1),
                    mtimeNs: row.int64(2),
                    size: row.int64(3),
                    contentSHA256: row.string(4),
                    baseBody: row.optionalString(5),
                    baseHash: row.string(6)
                )
            }
        }
    }

    public func listPropertyRows(
        section: LibrarySection = .notes,
        searchQuery: SearchQuery? = nil,
        workspaceTag: String? = nil,
        sortOrder: NoteSortOrder = .modifiedDescending,
        now: Date = Date()
    ) async throws -> [PropertyRowSummary] {
        let summaries = try await listNotes(
            section: section,
            searchQuery: searchQuery,
            workspaceTag: workspaceTag,
            sortOrder: sortOrder,
            now: now
        )
        guard !summaries.isEmpty else { return [] }

        let unlockedIDs = summaries.filter { !$0.locked }.map(\.id)
        let propMap: [String: [String: String]] = try await runRead { conn in
            guard !unlockedIDs.isEmpty else { return [:] }
            let placeholders = Array(repeating: "?", count: unlockedIDs.count).joined(separator: ",")
            let rows = try conn.query(
                "SELECT note_id, key, value_text FROM note_properties WHERE note_id IN (\(placeholders));",
                bindings: unlockedIDs.map { SQLiteValue.text($0) }
            ) { ($0.string(0), $0.string(1), $0.string(2)) }
            var map: [String: [String: String]] = [:]
            for (nid, key, val) in rows {
                map[nid, default: [:]][key] = val
            }
            return map
        }

        return summaries.map { summary in
            PropertyRowSummary(
                id: summary.id,
                title: summary.title,
                modifiedAt: summary.modifiedAt,
                tags: summary.tags,
                properties: summary.locked ? [:] : (propMap[summary.id] ?? [:]),
                pinned: summary.pinned || summary.pinnedInScope,
                locked: summary.locked
            )
        }
    }

    public func listAllLinksForGraph(workspaceTag: String? = nil) async throws -> (
        nodes: [(id: String, title: String, tags: [String], modifiedAt: Int64)],
        edges: [(sourceID: String, targetID: String)]
    ) {
        try await runRead { conn in
            var clauses = ["n.deleted = 0", "n.trashed = 0", "n.archived = 0"]
            var bindings: [SQLiteValue] = []
            if let ws = workspaceTag?.trimmingCharacters(in: CharacterSet(charactersIn: "# /")), !ws.isEmpty {
                clauses.append("EXISTS (SELECT 1 FROM note_tags ws_nt WHERE ws_nt.note_id = n.id AND (ws_nt.tag_path = ? COLLATE NOCASE OR ws_nt.tag_path LIKE ? COLLATE NOCASE))")
                bindings.append(.text(ws))
                bindings.append(.text(ws + "/%"))
            }

            let rawNodes = try conn.query(
                "SELECT n.id, n.title, n.modified_at FROM notes n WHERE \(clauses.joined(separator: " AND ")) ORDER BY n.modified_at DESC;",
                bindings: bindings
            ) { ($0.string(0), $0.string(1), $0.int64(2)) }
            guard !rawNodes.isEmpty else { return ([], []) }

            let nodeIDs = rawNodes.map(\.0)
            let nodeIDSet = Set(nodeIDs)
            let placeholders = Array(repeating: "?", count: nodeIDs.count).joined(separator: ",")
            let idBindings = nodeIDs.map { SQLiteValue.text($0) }

            let tagRows = try conn.query(
                "SELECT note_id, display_path FROM note_tags WHERE note_id IN (\(placeholders)) ORDER BY display_path COLLATE NOCASE;",
                bindings: idBindings
            ) { ($0.string(0), $0.string(1)) }
            var tagMap: [String: [String]] = [:]
            for (nid, tag) in tagRows {
                tagMap[nid, default: []].append(tag)
            }

            // Build title & alias lookup (most recently modified wins if duplicate titles)
            var nameToID: [String: String] = [:]
            for (nid, title, _) in rawNodes where !title.isEmpty {
                let lower = title.lowercased()
                if nameToID[lower] == nil {
                    nameToID[lower] = nid
                }
            }
            let aliasRows = try conn.query(
                "SELECT note_id, alias FROM note_aliases WHERE note_id IN (\(placeholders));",
                bindings: idBindings
            ) { ($0.string(0), $0.string(1)) }
            for (nid, alias) in aliasRows where !alias.isEmpty {
                let lower = alias.lowercased()
                if nameToID[lower] == nil {
                    nameToID[lower] = nid
                }
            }

            let linkRows = try conn.query(
                "SELECT source_id, target_title FROM note_links WHERE source_id IN (\(placeholders));",
                bindings: idBindings
            ) { ($0.string(0), $0.string(1)) }

            var seenEdges = Set<String>()
            var edges: [(sourceID: String, targetID: String)] = []
            for (src, targetTitle) in linkRows {
                guard let dst = nameToID[targetTitle.lowercased()],
                      nodeIDSet.contains(dst),
                      src != dst else { continue }
                let key = "\(src)\u{0}\(dst)"
                if seenEdges.insert(key).inserted {
                    edges.append((sourceID: src, targetID: dst))
                }
            }

            let nodes = rawNodes.map { (id: $0.0, title: $0.1, tags: tagMap[$0.0] ?? [], modifiedAt: $0.2) }
            return (nodes: nodes, edges: edges)
        }
    }

    internal func executeRead<T: Sendable>(_ work: @escaping @Sendable (SQLiteConnection) throws -> T) async throws -> T {
        try await runRead(work)
    }

    private func runRead<T: Sendable>(_ work: @escaping @Sendable (SQLiteConnection) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [conn] in
                do {
                    continuation.resume(returning: try work(conn))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
    /// Returns the current monotonic `notes.revision` for optimistic concurrency guards.
    public func fetchNoteRevision(id: String) async throws -> Int64? {
        try await executeRead { conn in
            try conn.queryOne(
                "SELECT revision FROM notes WHERE id = ? AND deleted = 0;",
                bindings: [.text(id)]
            ) { $0.int64(0) }
        }
    }

    /// Returns the highest monotonic `change_log.seq` currently persisted in SQLite.
    public func latestChangeSeq() async throws -> Int64 {
        try await executeRead { conn in
            try conn.queryOne("SELECT COALESCE(MAX(seq), 0) FROM change_log;") { $0.int64(0) } ?? 0
        }
    }

    /// Reads cross-process mutations (e.g., from `origin = "mcp"` or `"cli"`) newer than `afterSeq`.
    public func fetchExternalChanges(
        afterSeq: Int64,
        excludingOrigin: String,
        limit: Int = 200
    ) async throws -> [ExternalChangeRecord] {
        try await executeRead { conn in
            try conn.query(
                """
                SELECT seq, entity, entity_id, origin, created_at
                FROM change_log
                WHERE seq > ? AND origin != ?
                ORDER BY seq ASC
                LIMIT ?;
                """,
                bindings: [.int(afterSeq), .text(excludingOrigin), .int(limit)]
            ) { row in
                ExternalChangeRecord(
                    seq: row.int64(0),
                    entity: row.string(1),
                    entityID: row.string(2),
                    origin: row.string(3),
                    createdAt: row.int64(4)
                )
            }
        }
    }
}

/// Top-level facade combining `DatabaseWriter` (serialized writes), `DatabaseReader` (concurrent WAL reads),
/// and event streaming for UI & extensions.
public final class EngramEngine: Sendable {
    public let dataDirectory: URL
    public let databasePath: String
    public let blobStore: BlobStore
    public let writer: DatabaseWriter
    public let reader: DatabaseReader

    private let eventLock = NSLock()
    private nonisolated(unsafe) var continuations: [UUID: AsyncStream<EngineEvent>.Continuation] = [:]

    public init(dataDirectory: URL, origin: String = "app", runMigrations: Bool = true) throws {
        self.dataDirectory = dataDirectory
        let fm = FileManager.default
        try fm.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        #if os(iOS)
        try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: dataDirectory.path)
        #else
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dataDirectory.path)
        #endif
        self.blobStore = try BlobStore(dataDirectory: dataDirectory)
        let dbURL = dataDirectory.appendingPathComponent("engram.db")
        self.databasePath = dbURL.path
        self.writer = try DatabaseWriter(databasePath: dbURL.path, origin: origin, runMigrations: runMigrations)
        #if !os(iOS)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dbURL.path)
        #endif
        self.reader = try DatabaseReader(databasePath: dbURL.path)
    }

    /// Checks whether the current process actually holds the given App Group entitlement.
    /// On macOS, `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)` can return a non-nil
    /// `~/Library/Group Containers/<id>` URL even when unentitled, which macOS 15+ then rejects with EPERM.
    public static func hasAppGroupEntitlement(for groupID: String) -> Bool {
        #if os(macOS) && canImport(Security)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        guard let groups = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.security.application-groups" as CFString,
            nil
        ) as? [String] else {
            return false
        }
        return groups.contains(groupID)
        #elseif os(iOS)
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) != nil
        #else
        return false
        #endif
    }

    /// Standard non-group Application Support / XDG data directory.
    public static func applicationSupportDataDirectory() -> URL {
        #if os(Linux)
        if let xdg = ProcessInfo.processInfo.environment["XDG_DATA_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("engram", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/engram", isDirectory: true)
        #else
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return appSupport.appendingPathComponent("Engram", isDirectory: true)
        #endif
    }

    /// Default App Group / Application Support data directory.
    /// Preserves an existing `Application Support/Engram/engram.db` when upgrading from a non-App-Group
    /// local build so existing notes are never orphaned.
    public static func defaultDataDirectory() -> URL {
        if let envDir = ProcessInfo.processInfo.environment["ENGRAM_DATA_DIR"], !envDir.isEmpty {
            return URL(fileURLWithPath: envDir, isDirectory: true)
        }
        let appSupportDir = applicationSupportDataDirectory()
        #if os(macOS) || os(iOS)
        if hasAppGroupEntitlement(for: EngramCoreVersion.appGroupIdentifier),
           let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: EngramCoreVersion.appGroupIdentifier) {
            let groupDir = groupURL.appendingPathComponent("Library", isDirectory: true)
            let fm = FileManager.default
            let groupDBExists = fm.fileExists(atPath: groupDir.appendingPathComponent("engram.db").path)
            let appSupportDBExists = fm.fileExists(atPath: appSupportDir.appendingPathComponent("engram.db").path)
            if !groupDBExists && appSupportDBExists {
                return appSupportDir
            }
            return groupDir
        }
        #endif
        return appSupportDir
    }

    public func events() -> AsyncStream<EngineEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            eventLock.lock()
            continuations[id] = continuation
            eventLock.unlock()

            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.eventLock.lock()
                self.continuations.removeValue(forKey: id)
                self.eventLock.unlock()
            }
        }
    }

    public func emit(_ event: EngineEvent) {
        eventLock.lock()
        let active = Array(continuations.values)
        eventLock.unlock()
        for c in active {
            c.yield(event)
        }
    }

    // Convenience emitting mutators

    public func createNote(body: String = "", initialTag: String? = nil, pinned: Bool = false) async throws -> Note {
        let note = try await writer.createNote(body: body, initialTag: initialTag, pinned: pinned)
        emit(.notesChanged([note.id]))
        if !note.tags.isEmpty { emit(.tagsChanged) }
        return note
    }

    public func updateNoteBody(id: String, body: String, clientRevision: Int64? = nil) async throws -> (note: Note, previousTitle: String)? {
        let res = try await writer.updateNoteBody(id: id, body: body, clientRevision: clientRevision)
        if res != nil {
            emit(.notesChanged([id]))
            emit(.tagsChanged)
        }
        return res
    }
}
