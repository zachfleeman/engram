import Foundation

/// Ordered schema migrations guarded by `PRAGMA user_version`.
/// Incorporates explicit `INTEGER PRIMARY KEY` (`pk`) for VACUUM-safe external-content FTS5,
/// per-field sync versions, keyring `key_id` for offline vault safety, `sync_base` with full base body
/// and CloudKit system fields, and multi-process `change_log`.
public enum DatabaseMigrations {
    public static let latestVersion: Int32 = 2

    public static func migrate(_ conn: SQLiteConnection) throws {
        let current = try conn.userVersion
        if current > latestVersion {
            throw EngramError.migrationFailed(
                "Library schema version \(current) is newer than this version of Engram (supports up to \(latestVersion))."
            )
        }
        if current == latestVersion {
            return
        }

        if current < 1 {
            try migrateToV1(conn)
        }
        if current < 2 {
            try migrateToV2(conn)
        }
    }

    private static func migrateToV1(_ conn: SQLiteConnection) throws {
        try conn.inTransaction(immediate: true) {
            try conn.execute("""
                CREATE TABLE IF NOT EXISTS notes (
                    pk INTEGER PRIMARY KEY AUTOINCREMENT,
                    id TEXT NOT NULL UNIQUE,
                    title TEXT NOT NULL DEFAULT '',
                    body TEXT NOT NULL DEFAULT '',
                    snippet TEXT NOT NULL DEFAULT '',
                    created_at INTEGER NOT NULL,
                    modified_at INTEGER NOT NULL,
                    pinned INTEGER NOT NULL DEFAULT 0,
                    archived INTEGER NOT NULL DEFAULT 0,
                    trashed INTEGER NOT NULL DEFAULT 0,
                    deleted INTEGER NOT NULL DEFAULT 0,
                    read_only INTEGER NOT NULL DEFAULT 0,
                    locked INTEGER NOT NULL DEFAULT 0,
                    cipher BLOB,
                    key_id TEXT,
                    conflict_of TEXT,
                    word_count INTEGER NOT NULL DEFAULT 0,
                    char_count INTEGER NOT NULL DEFAULT 0,
                    paragraph_count INTEGER NOT NULL DEFAULT 0,
                    has_code INTEGER NOT NULL DEFAULT 0,
                    has_wikilinks INTEGER NOT NULL DEFAULT 0,
                    image_count INTEGER NOT NULL DEFAULT 0,
                    file_count INTEGER NOT NULL DEFAULT 0,
                    todo_open INTEGER NOT NULL DEFAULT 0,
                    todo_done INTEGER NOT NULL DEFAULT 0,
                    revision INTEGER NOT NULL DEFAULT 1,
                    indexed_revision INTEGER NOT NULL DEFAULT 0,
                    field_versions TEXT NOT NULL DEFAULT '{}'
                );

                CREATE INDEX IF NOT EXISTS idx_notes_modified ON notes(modified_at DESC);
                CREATE INDEX IF NOT EXISTS idx_notes_created ON notes(created_at DESC);
                CREATE INDEX IF NOT EXISTS idx_notes_state ON notes(deleted, trashed, archived, locked);
                CREATE INDEX IF NOT EXISTS idx_notes_title_nocase ON notes(title COLLATE NOCASE);

                -- External-content FTS5 backed by explicit INTEGER PRIMARY KEY `notes.pk`
                CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(
                    title,
                    body,
                    content='notes',
                    content_rowid='pk',
                    tokenize='unicode61 remove_diacritics 2'
                );

                -- Tags & per-tag metadata
                CREATE TABLE IF NOT EXISTS tags (
                    path TEXT PRIMARY KEY COLLATE NOCASE,
                    display_path TEXT NOT NULL,
                    icon TEXT,
                    pinned INTEGER NOT NULL DEFAULT 0,
                    modified_at INTEGER NOT NULL DEFAULT 0
                );

                CREATE TABLE IF NOT EXISTS note_tags (
                    note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
                    tag_path TEXT NOT NULL COLLATE NOCASE,
                    display_path TEXT NOT NULL,
                    PRIMARY KEY (note_id, tag_path)
                );
                CREATE INDEX IF NOT EXISTS idx_note_tags_tag ON note_tags(tag_path COLLATE NOCASE);

                -- Per-tag and global note pinning (scope='' is global, scope='<tag>' is pin-within-tag)
                CREATE TABLE IF NOT EXISTS note_pins (
                    note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
                    scope TEXT NOT NULL COLLATE NOCASE,
                    PRIMARY KEY (note_id, scope)
                );
                CREATE INDEX IF NOT EXISTS idx_note_pins_scope ON note_pins(scope COLLATE NOCASE);

                -- Wiki links & heading links
                CREATE TABLE IF NOT EXISTS note_links (
                    source_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
                    target_title TEXT NOT NULL COLLATE NOCASE,
                    target_heading TEXT,
                    alias TEXT
                );
                CREATE INDEX IF NOT EXISTS idx_note_links_source ON note_links(source_id);
                CREATE INDEX IF NOT EXISTS idx_note_links_target ON note_links(target_title COLLATE NOCASE);

                -- Content-addressed blobs & per-note attachments
                CREATE TABLE IF NOT EXISTS blobs (
                    hash TEXT PRIMARY KEY,
                    size INTEGER NOT NULL,
                    mime_type TEXT NOT NULL DEFAULT 'application/octet-stream',
                    encrypted INTEGER NOT NULL DEFAULT 0,
                    created_at INTEGER NOT NULL
                );

                CREATE TABLE IF NOT EXISTS attachments (
                    id TEXT PRIMARY KEY,
                    note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
                    blob_hash TEXT NOT NULL,
                    filename TEXT NOT NULL,
                    mime_type TEXT NOT NULL DEFAULT 'application/octet-stream',
                    kind TEXT NOT NULL DEFAULT 'file',
                    size INTEGER NOT NULL DEFAULT 0,
                    width INTEGER,
                    height INTEGER,
                    created_at INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_attachments_note ON attachments(note_id);
                CREATE INDEX IF NOT EXISTS idx_attachments_hash ON attachments(blob_hash);

                -- OCR & PDF text indexing keyed by blob hash + engine version
                CREATE TABLE IF NOT EXISTS blob_text (
                    pk INTEGER PRIMARY KEY AUTOINCREMENT,
                    blob_hash TEXT NOT NULL UNIQUE,
                    engine_version TEXT NOT NULL,
                    extracted_text TEXT NOT NULL DEFAULT '',
                    boxes_json TEXT,
                    indexed_at INTEGER NOT NULL
                );

                CREATE VIRTUAL TABLE IF NOT EXISTS blob_fts USING fts5(
                    extracted_text,
                    content='blob_text',
                    content_rowid='pk',
                    tokenize='unicode61 remove_diacritics 2'
                );

                CREATE TABLE IF NOT EXISTS index_jobs (
                    blob_hash TEXT PRIMARY KEY,
                    kind TEXT NOT NULL,
                    attempts INTEGER NOT NULL DEFAULT 0,
                    last_error TEXT,
                    not_before INTEGER NOT NULL DEFAULT 0
                );

                -- Encryption vault keyring (supports multiple keys so offline resets never strand notes)
                CREATE TABLE IF NOT EXISTS vault_keys (
                    key_id TEXT PRIMARY KEY,
                    is_active INTEGER NOT NULL DEFAULT 0,
                    salt BLOB NOT NULL,
                    kdf_params TEXT NOT NULL,
                    wrapped_key BLOB NOT NULL,
                    verifier BLOB NOT NULL,
                    hint TEXT,
                    created_at INTEGER NOT NULL,
                    modified_at INTEGER NOT NULL
                );

                -- Sync base state & CloudKit system fields
                CREATE TABLE IF NOT EXISTS sync_base (
                    remote TEXT NOT NULL,
                    entity_kind TEXT NOT NULL DEFAULT 'note',
                    entity_id TEXT NOT NULL,
                    base_hash TEXT NOT NULL DEFAULT '',
                    base_body TEXT,
                    base_meta TEXT,
                    system_fields BLOB,
                    server_change_tag TEXT,
                    updated_at INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (remote, entity_kind, entity_id)
                );

                CREATE TABLE IF NOT EXISTS sync_cursors (
                    remote TEXT NOT NULL,
                    zone TEXT NOT NULL,
                    token BLOB,
                    last_synced_at INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (remote, zone)
                );

                -- Local UI state (persisted folds by heading path + level + occurrence)
                CREATE TABLE IF NOT EXISTS note_folds (
                    note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
                    fold_key TEXT NOT NULL,
                    PRIMARY KEY (note_id, fold_key)
                );

                CREATE TABLE IF NOT EXISTS local_settings (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );

                -- Multi-process change log (App, CLI, Share Extension, Widgets)
                CREATE TABLE IF NOT EXISTS change_log (
                    seq INTEGER PRIMARY KEY AUTOINCREMENT,
                    entity TEXT NOT NULL,
                    entity_id TEXT NOT NULL,
                    origin TEXT NOT NULL DEFAULT 'app',
                    created_at INTEGER NOT NULL
                );
            """)

            // Enable FTS5 secure-delete if supported by the runtime SQLite (>= 3.42.0)
            if SQLiteConnection.sqliteVersionNumber >= 3_042_000 {
                try? conn.execute("INSERT INTO notes_fts(notes_fts, rank) VALUES('secure-delete', 1);")
                try? conn.execute("INSERT INTO blob_fts(blob_fts, rank) VALUES('secure-delete', 1);")
            }

            try conn.setUserVersion(1)
        }
    }

    private static func migrateToV2(_ conn: SQLiteConnection) throws {
        try conn.inTransaction(immediate: true) {
            try conn.execute("""
                -- Note aliases parsed from YAML frontmatter (`aliases:`)
                CREATE TABLE IF NOT EXISTS note_aliases (
                    note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
                    alias TEXT NOT NULL COLLATE NOCASE,
                    PRIMARY KEY (note_id, alias)
                );
                CREATE INDEX IF NOT EXISTS idx_note_aliases_alias ON note_aliases(alias COLLATE NOCASE);

                -- Note properties parsed from YAML frontmatter
                CREATE TABLE IF NOT EXISTS note_properties (
                    note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
                    key TEXT NOT NULL COLLATE NOCASE,
                    value_type TEXT NOT NULL,
                    value_text TEXT NOT NULL,
                    PRIMARY KEY (note_id, key)
                );
                CREATE INDEX IF NOT EXISTS idx_note_properties_key_value ON note_properties(key COLLATE NOCASE, value_text COLLATE NOCASE);

                -- Local note revision history snapshots (supports encrypted snapshots for locked notes)
                CREATE TABLE IF NOT EXISTS note_revisions (
                    id TEXT PRIMARY KEY,
                    note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
                    created_at INTEGER NOT NULL,
                    title TEXT NOT NULL DEFAULT '',
                    body TEXT NOT NULL DEFAULT '',
                    cipher BLOB,
                    key_id TEXT,
                    locked INTEGER NOT NULL DEFAULT 0,
                    content_hash TEXT NOT NULL DEFAULT ''
                );
                CREATE INDEX IF NOT EXISTS idx_note_revisions_note_created ON note_revisions(note_id, created_at DESC);

                -- Saved searches for sidebar smart collections
                CREATE TABLE IF NOT EXISTS saved_searches (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    query TEXT NOT NULL,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    created_at INTEGER NOT NULL
                );

                -- Folder-mirroring / Obsidian vault sync state
                CREATE TABLE IF NOT EXISTS vault_files (
                    note_id TEXT PRIMARY KEY REFERENCES notes(id) ON DELETE CASCADE,
                    rel_path TEXT NOT NULL UNIQUE COLLATE NOCASE,
                    mtime_ns INTEGER NOT NULL DEFAULT 0,
                    size INTEGER NOT NULL DEFAULT 0,
                    content_sha256 TEXT NOT NULL DEFAULT '',
                    base_body TEXT,
                    base_hash TEXT NOT NULL DEFAULT ''
                );

                -- Audio attachment transcripts + VACUUM-safe external-content FTS5
                CREATE TABLE IF NOT EXISTS blob_transcripts (
                    pk INTEGER PRIMARY KEY AUTOINCREMENT,
                    blob_hash TEXT NOT NULL UNIQUE,
                    transcript_text TEXT NOT NULL DEFAULT '',
                    indexed_at INTEGER NOT NULL
                );

                CREATE VIRTUAL TABLE IF NOT EXISTS transcript_fts USING fts5(
                    transcript_text,
                    content='blob_transcripts',
                    content_rowid='pk',
                    tokenize='unicode61 remove_diacritics 2'
                );
            """)

            if SQLiteConnection.sqliteVersionNumber >= 3_042_000 {
                try? conn.execute("INSERT INTO transcript_fts(transcript_fts, rank) VALUES('secure-delete', 1);")
            }

            // Backfill aliases & properties for existing unlocked notes upgraded from v1
            let existingNotes = try conn.query(
                "SELECT id, body FROM notes WHERE deleted = 0 AND locked = 0 AND body LIKE '---%';"
            ) { ($0.string(0), $0.string(1)) }

            for (noteID, body) in existingNotes {
                guard let fm = FrontMatterParser.parse(body) else { continue }
                for alias in fm.aliases where !alias.isEmpty {
                    try conn.run(
                        "INSERT OR IGNORE INTO note_aliases(note_id, alias) VALUES (?, ?);",
                        bindings: [.text(noteID), .text(alias)]
                    )
                }
                for prop in fm.properties where !prop.key.isEmpty {
                    try conn.run(
                        "INSERT OR REPLACE INTO note_properties(note_id, key, value_type, value_text) VALUES (?, ?, ?, ?);",
                        bindings: [.text(noteID), .text(prop.key), .text(prop.valueType.rawValue), .text(prop.valueText)]
                    )
                }
            }

            try conn.setUserVersion(2)
        }
    }
}
