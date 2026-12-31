import Foundation
import Testing
#if canImport(CryptoKit)
import CryptoKit
#endif
@testable import EngramCore

@Suite("Phase 1-6 Core Foundations")
struct Phase1To6CoreTests {
    private func makeTempDir(_ prefix: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("engram-\(prefix)-\(UUID().uuidString)")
    }

    // MARK: - 1. FrontMatterParser Zero-Loss Parsing & Surgical Edits

    @Test func frontMatterParsesAllTypesAndPreservesUntouchedYAMLByteIdentically() {
        let original = """
        ---
        # Top comment to preserve verbatim

        title: "Quoted: Value"
        status: draft
        priority: 42
        score: -3.5
        due: 2026-08-15
        published: true
        aliases: [Alpha, "Beta, Two"]
        tags:
          - #work/swift
          - design
        nested:
          child_key: keep_me
          indent:   extra spaces
        multiline: |
          line one
          line two
        ---

        # Heading Body
        Content here.
        """

        let parsed = FrontMatterParser.parse(original)
        #expect(parsed != nil)
        guard let fm = parsed else { return }

        #expect(fm.aliases == ["Alpha", "Beta, Two"])
        #expect(fm.tags == ["work/swift", "design"])
        #expect(FrontMatterParser.hasTagsKey(in: original) == true)

        func prop(_ key: String) -> NoteProperty? {
            fm.properties.first { $0.key == key }
        }
        #expect(prop("title")?.valueType == .text)
        #expect(prop("title")?.valueText == "Quoted: Value")
        #expect(prop("status")?.valueType == .text)
        #expect(prop("status")?.valueText == "draft")
        #expect(prop("priority")?.valueType == .number)
        #expect(prop("priority")?.valueText == "42")
        #expect(prop("score")?.valueType == .number)
        #expect(prop("score")?.valueText == "-3.5")
        #expect(prop("due")?.valueType == .date)
        #expect(prop("due")?.valueText == "2026-08-15")
        #expect(prop("published")?.valueType == .checkbox)
        #expect(prop("published")?.valueText == "true")
        #expect(prop("aliases")?.valueType == .list)
        #expect(prop("aliases")?.listValues == ["Alpha", "Beta, Two"])
        #expect(prop("tags")?.valueType == .tags)
        #expect(prop("tags")?.listValues == ["work/swift", "design"])
        #expect(prop("nested")?.valueType == .raw)
        #expect(prop("multiline")?.valueType == .raw)

        // Surgical update of `status` must leave EVERY other line 100% byte-identical
        let updated = FrontMatterParser.setProperty(key: "status", value: "done", in: original)
        let expectedAfterSet = original.replacingOccurrences(of: "status: draft", with: "status: done")
        #expect(updated == expectedAfterSet)

        // Surgical add inserts right before closing `---` without touching earlier lines
        let withAuthor = FrontMatterParser.addProperty(key: "author", value: "Ada", in: updated)
        #expect(withAuthor.contains("# Top comment to preserve verbatim\n\ntitle: \"Quoted: Value\""))
        #expect(withAuthor.contains("  indent:   extra spaces"))
        #expect(withAuthor.contains("  line two\nauthor: Ada\n---"))

        // Surgical remove deletes ONLY that key's lines (including multiline YAML list)
        let withoutTags = FrontMatterParser.removeProperty(key: "tags", in: withAuthor)
        #expect(!FrontMatterParser.hasTagsKey(in: withoutTags))
        #expect(withoutTags.contains("aliases: [Alpha, \"Beta, Two\"]\nnested:\n  child_key: keep_me"))
        #expect(withoutTags.contains("# Top comment to preserve verbatim"))
    }

    @Test func frontMatterAddCreatesMinimalBlockAndRemoveDropsEmptyFence() {
        let plain = "# Hello World\nBody text."
        #expect(FrontMatterParser.parse(plain) == nil)
        #expect(FrontMatterParser.hasTagsKey(in: plain) == false)

        let added = FrontMatterParser.addProperty(key: "status", value: "open", in: plain)
        #expect(added == "---\nstatus: open\n---\n\n# Hello World\nBody text.")

        let removed = FrontMatterParser.removeProperty(key: "status", in: added)
        #expect(removed == plain)
    }

    @Test func frontMatterParsesYAMLListAliasesAndInlineTags() {
        let text = """
        ---
        aliases:
          - Engram Spec
          - Core Design
        tags: [#Swift, #macOS/App]
        ---
        # Architecture
        """
        let fm = FrontMatterParser.parse(text)
        #expect(fm?.aliases == ["Engram Spec", "Core Design"])
        #expect(fm?.tags == ["Swift", "macOS/App"])
        #expect(FrontMatterParser.hasTagsKey(in: text) == true)
    }

    @Test func frontMatterSplitsScalarTagsAndPreservesCommentsInsideYAMLLists() {
        // Bug #7: comma- and whitespace-separated scalar tags (with optional leading #)
        let commaTags = """
        ---
        tags: swift, macos
        ---
        # Note
        """
        let fmComma = FrontMatterParser.parse(commaTags)
        #expect(fmComma?.tags == ["swift", "macos"])
        #expect(fmComma?.properties.first(where: { $0.key == "tags" })?.listValues == ["swift", "macos"])

        let hashAndSpaceTags = """
        ---
        tags: #alpha #beta,   #gamma/sub
        ---
        # Note
        """
        let fmSpace = FrontMatterParser.parse(hashAndSpaceTags)
        #expect(fmSpace?.tags == ["alpha", "beta", "gamma/sub"])
        #expect(fmSpace?.properties.first(where: { $0.key == "tags" })?.listValues == ["alpha", "beta", "gamma/sub"])

        // Bug #8: column-0 # comments inside a YAML list keep subsequent items attached
        let listWithComments = """
        ---
        title: Spec
        tags:
          - a
        # comment inside list
          - b
        # trailing comment before next key
        status: active
        ---
        Body text.
        """
        let fmList = FrontMatterParser.parse(listWithComments)
        #expect(fmList?.tags == ["a", "b"])
        #expect(fmList?.properties.first(where: { $0.key == "tags" })?.listValues == ["a", "b"])
        #expect(fmList?.properties.contains(where: { $0.valueType == .raw }) == false)

        // Updating tags replaces the full block including `  - b` without leaving orphans,
        // while preserving the trailing comment before `status: active`
        let updated = FrontMatterParser.setProperty(key: "tags", value: "[c, d]", in: listWithComments)
        #expect(updated == """
        ---
        title: Spec
        tags: [c, d]
        # trailing comment before next key
        status: active
        ---
        Body text.
        """)

        // Removing tags deletes the full block including `  - b` without leaving orphans
        let removed = FrontMatterParser.removeProperty(key: "tags", in: listWithComments)
        #expect(removed == """
        ---
        title: Spec
        # trailing comment before next key
        status: active
        ---
        Body text.
        """)
    }

    // MARK: - 2. MarkdownParser: Embeds, # Headings in WikiLinks, FrontMatter Integration & AttachmentKind

    @Test func markdownParserHandlesObsidianEmbedsHashWikiLinksAndFrontMatterMerge() {
        let md = """
        ---
        aliases: [Spec, Design Doc]
        tags: [#work/swift, Project]
        status: active
        ---
        # Main Note
        Links: [[Other Note#Timeline]], [[#Local Heading]], [[Other Note#Timeline|jump]], [[Project Note/Section]].
        Embeds: ![[Referenced Note]], ![[Referenced Note#Summary]], ![[Referenced Note/Intro]].
        Media: ![[chart.png|420]] ![[deck.pdf]] ![[memo.m4a]] ![[demo.mp4]]
        Body tag: #WORK/SWIFT #extra
        """
        let parser = MarkdownParser()
        let doc = parser.parse(md)
        let ns = md as NSString

        // Frontmatter merged cleanly (case-insensitive tag dedup!)
        #expect(doc.aliases == ["Spec", "Design Doc"])
        #expect(doc.properties.contains { $0.key == "status" && $0.valueText == "active" })
        #expect(doc.tags == ["work/swift", "Project", "extra"])

        // WikiLinks with both # and /
        #expect(doc.wikiLinks.count == 4)
        #expect(doc.wikiLinks[0].targetNote == "Other Note")
        #expect(doc.wikiLinks[0].targetHeading == "Timeline")
        #expect(doc.wikiLinks[1].targetNote == nil)
        #expect(doc.wikiLinks[1].targetHeading == "Local Heading")
        #expect(doc.wikiLinks[2].targetNote == "Other Note")
        #expect(doc.wikiLinks[2].targetHeading == "Timeline")
        #expect(doc.wikiLinks[2].alias == "jump")
        #expect(doc.wikiLinks[3].targetNote == "Project Note")
        #expect(doc.wikiLinks[3].targetHeading == "Section")

        // Note embeds (![[...]])
        #expect(doc.embeds.count == 3)
        #expect(doc.embeds[0].targetNote == "Referenced Note")
        #expect(doc.embeds[0].targetHeading == nil)
        #expect(doc.embeds[1].targetNote == "Referenced Note")
        #expect(doc.embeds[1].targetHeading == "Summary")
        #expect(doc.embeds[2].targetNote == "Referenced Note")
        #expect(doc.embeds[2].targetHeading == "Intro")

        let embedSpans = doc.spans.filter {
            if case .embed = $0.kind { return true }
            return false
        }
        #expect(embedSpans.count == 3)
        #expect(ns.substring(with: embedSpans[1].range) == "![[Referenced Note#Summary]]")

        // Media embeds emitted as .image / .fileAttachment (NOT .embed)
        #expect(doc.imageCount == 1)
        #expect(doc.fileCount == 3)
        #expect(doc.attachments.map(\.filename) == ["chart.png", "deck.pdf", "memo.m4a", "demo.mp4"])
        #expect(doc.attachments[0].width == 420)
        #expect(doc.spans.contains {
            if case .image(_, "chart.png", 420) = $0.kind { return true }
            return false
        })
        #expect(doc.spans.contains {
            if case .fileAttachment(_, "memo.m4a") = $0.kind { return true }
            return false
        })

        // AttachmentKind audio & sketch detection
        for ext in ["m4a", "mp3", "wav", "aac", "ogg", "flac", "caf"] {
            #expect(AttachmentKind.from(filename: "clip.\(ext)") == .audio)
        }
        #expect(AttachmentKind.from(filename: "drawing.engramsketch") == .sketch)
        #expect(AttachmentKind.from(filename: "blob.bin", mimeType: "application/vnd.engram.sketch") == .sketch)
    }

    // MARK: - 3. Schema v1 -> v2 Migration

    @Test func migratesSchemaV1DatabaseToV2AndBackfillsFrontMatter() async throws {
        let dir = makeTempDir("mig-v1-v2")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbPath = dir.appendingPathComponent("engram.db").path

        // Build a genuine v1 database manually
        do {
            let conn = try SQLiteConnection(path: dbPath, readOnly: false)
            try conn.execute("""
                CREATE TABLE notes (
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
                CREATE VIRTUAL TABLE notes_fts USING fts5(title, body, content='notes', content_rowid='pk', tokenize='unicode61 remove_diacritics 2');
                CREATE TABLE tags (path TEXT PRIMARY KEY COLLATE NOCASE, display_path TEXT NOT NULL, icon TEXT, pinned INTEGER NOT NULL DEFAULT 0, modified_at INTEGER NOT NULL DEFAULT 0);
                CREATE TABLE note_tags (note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE, tag_path TEXT NOT NULL COLLATE NOCASE, display_path TEXT NOT NULL, PRIMARY KEY (note_id, tag_path));
                CREATE TABLE note_pins (note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE, scope TEXT NOT NULL COLLATE NOCASE, PRIMARY KEY (note_id, scope));
                CREATE TABLE note_links (source_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE, target_title TEXT NOT NULL COLLATE NOCASE, target_heading TEXT, alias TEXT);
                CREATE TABLE blobs (hash TEXT PRIMARY KEY, size INTEGER NOT NULL, mime_type TEXT NOT NULL DEFAULT 'application/octet-stream', encrypted INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL);
                CREATE TABLE attachments (id TEXT PRIMARY KEY, note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE, blob_hash TEXT NOT NULL, filename TEXT NOT NULL, mime_type TEXT NOT NULL DEFAULT 'application/octet-stream', kind TEXT NOT NULL DEFAULT 'file', size INTEGER NOT NULL DEFAULT 0, width INTEGER, height INTEGER, created_at INTEGER NOT NULL);
                CREATE TABLE blob_text (pk INTEGER PRIMARY KEY AUTOINCREMENT, blob_hash TEXT NOT NULL UNIQUE, engine_version TEXT NOT NULL, extracted_text TEXT NOT NULL DEFAULT '', boxes_json TEXT, indexed_at INTEGER NOT NULL);
                CREATE VIRTUAL TABLE blob_fts USING fts5(extracted_text, content='blob_text', content_rowid='pk', tokenize='unicode61 remove_diacritics 2');
                CREATE TABLE index_jobs (blob_hash TEXT PRIMARY KEY, kind TEXT NOT NULL, attempts INTEGER NOT NULL DEFAULT 0, last_error TEXT, not_before INTEGER NOT NULL DEFAULT 0);
                CREATE TABLE vault_keys (key_id TEXT PRIMARY KEY, is_active INTEGER NOT NULL DEFAULT 0, salt BLOB NOT NULL, kdf_params TEXT NOT NULL, wrapped_key BLOB NOT NULL, verifier BLOB NOT NULL, hint TEXT, created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL);
                CREATE TABLE sync_base (remote TEXT NOT NULL, entity_kind TEXT NOT NULL DEFAULT 'note', entity_id TEXT NOT NULL, base_hash TEXT NOT NULL DEFAULT '', base_body TEXT, base_meta TEXT, system_fields BLOB, server_change_tag TEXT, updated_at INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (remote, entity_kind, entity_id));
                CREATE TABLE sync_cursors (remote TEXT NOT NULL, zone TEXT NOT NULL, token BLOB, last_synced_at INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (remote, zone));
                CREATE TABLE note_folds (note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE, fold_key TEXT NOT NULL, PRIMARY KEY (note_id, fold_key));
                CREATE TABLE local_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE change_log (seq INTEGER PRIMARY KEY AUTOINCREMENT, entity TEXT NOT NULL, entity_id TEXT NOT NULL, origin TEXT NOT NULL DEFAULT 'app', created_at INTEGER NOT NULL);
            """)
            let v1Body = "---\naliases: [Legacy Alias]\nstatus: shipped\n---\n# Legacy Note\nMigrated cleanly."
            try conn.run(
                "INSERT INTO notes(id, title, body, snippet, created_at, modified_at, indexed_revision) VALUES ('legacy-1', 'Legacy Note', ?, 'Migrated cleanly.', 1000, 1000, 1);",
                bindings: [.text(v1Body)]
            )
            try conn.run("INSERT INTO notes_fts(rowid, title, body) VALUES (1, 'Legacy Note', ?);", bindings: [.text(v1Body)])
            try conn.setUserVersion(1)
            conn.close()
        }

        // Open with EngramEngine -> triggers v1 -> v2 migration
        let engine = try EngramEngine(dataDirectory: dir)
        let verifyConn = try SQLiteConnection(path: dbPath, readOnly: true)
        #expect(try verifyConn.userVersion == 2)
        let tables = try verifyConn.query("SELECT name FROM sqlite_master WHERE type='table';") { $0.string(0) }
        for expected in ["note_aliases", "note_properties", "note_revisions", "saved_searches", "vault_files", "blob_transcripts", "transcript_fts"] {
            #expect(tables.contains(expected))
        }
        verifyConn.close()

        // Backfilled alias & property queries work immediately
        let byAlias = try await engine.reader.fetchNoteByTitleOrAlias("Legacy Alias")
        #expect(byAlias?.id == "legacy-1")
        let byProp = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("status:shipped"))
        #expect(byProp.map(\.id) == ["legacy-1"])
    }

    // MARK: - 4. Aliases, Property Search, Audio Transcript FTS, Saved Searches, Vault Files, Table & Graph

    @Test func aliasesPropertiesTranscriptsSavedSearchesVaultFilesTableAndGraph() async throws {
        let dir = makeTempDir("v2-queries")
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = try EngramEngine(dataDirectory: dir)

        let n1 = try await engine.createNote(body: """
        ---
        aliases: [Arch, Core Spec]
        status: done
        priority: 1
        reviewers: [alice, bob]
        ---
        # Architecture Overview
        Links to [[Roadmap#Q3]] and embeds ![[Glossary]].
        #eng/core
        """)
        let n2 = try await engine.createNote(body: """
        ---
        status: draft
        ---
        # Roadmap
        See [[Arch]] for system details.
        #eng/plan
        """)
        let n3 = try await engine.createNote(body: """
        # Glossary
        Terminology reference.
        #personal
        """)

        // Alias resolution
        #expect(try await engine.reader.fetchNoteByTitleOrAlias("Core Spec")?.id == n1.id)
        #expect(try await engine.reader.fetchNoteByTitleOrAlias("arch")?.id == n1.id)
        #expect(try await engine.reader.fetchNoteByTitleOrAlias("Roadmap")?.id == n2.id)
        let allTitles = try await engine.reader.listAllNoteTitlesAndAliases()
        #expect(allTitles.first(where: { $0.id == n1.id })?.aliases == ["Arch", "Core Spec"])

        // Property search tokens: prop:key=val, key:val, @prop(key), negation, list element match
        #expect(try await engine.reader.listNotes(searchQuery: SearchQuery.parse("prop:status=done")).map(\.id) == [n1.id])
        #expect(try await engine.reader.listNotes(searchQuery: SearchQuery.parse("status:done")).map(\.id) == [n1.id])
        #expect(try await engine.reader.listNotes(searchQuery: SearchQuery.parse("@prop(priority)")).map(\.id) == [n1.id])
        #expect(try await engine.reader.listNotes(searchQuery: SearchQuery.parse("reviewers:bob")).map(\.id) == [n1.id])
        #expect(try await engine.reader.listNotes(searchQuery: SearchQuery.parse("status:not-done")).isEmpty)
        let hasStatusNotDraft = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("@prop(status) -status:draft"))
        #expect(hasStatusNotDraft.map(\.id) == [n1.id])

        // URLs and times must NOT parse as .property
        #expect(SearchQuery.parse("https://example.com").root == .word("https://example.com"))
        #expect(SearchQuery.parse("10:30").root == .word("10:30"))

        // Audio transcript FTS vs @ocr scoping
        let (audioHash, audioSize) = try engine.blobStore.store(Data("fake-m4a-audio".utf8))
        _ = try await engine.writer.registerAttachment(
            noteID: n3.id, blobHash: audioHash, filename: "standup.m4a", mimeType: "audio/mp4", size: audioSize
        )
        try await engine.writer.upsertBlobTranscript(blobHash: audioHash, text: "Discussed quantum flux capacitor timeline")
        #expect(try await engine.reader.fetchBlobTranscript(blobHash: audioHash) == "Discussed quantum flux capacitor timeline")

        // Standard full-text query matches audio transcript
        let transcriptHits = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("capacitor"))
        #expect(transcriptHits.map(\.id) == [n3.id])
        // @ocr MUST remain strictly scoped to blob_fts (must NOT match transcript_fts!)
        let ocrHits = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("@ocr capacitor"))
        #expect(ocrHits.isEmpty)

        // Updating transcript replaces old FTS entry cleanly
        try await engine.writer.upsertBlobTranscript(blobHash: audioHash, text: "Discussed nebula propulsion system")
        #expect(try await engine.reader.listNotes(searchQuery: SearchQuery.parse("capacitor")).isEmpty)
        #expect(try await engine.reader.listNotes(searchQuery: SearchQuery.parse("nebula")).map(\.id) == [n3.id])

        // Saved searches CRUD + .savedSearch LibrarySection
        let saved = try await engine.writer.saveSavedSearch(id: "ss-1", name: "Done Work", query: "status:done #eng")
        #expect(saved.name == "Done Work")
        let savedList = try await engine.reader.listSavedSearches()
        #expect(savedList.count == 1)
        let savedSection = LibrarySection.savedSearch(id: saved.id, name: saved.name, query: saved.query)
        #expect(savedSection.title == "Done Work")
        let savedNotes = try await engine.reader.listNotes(section: savedSection)
        #expect(savedNotes.map(\.id) == [n1.id])
        try await engine.writer.deleteSavedSearch(id: "ss-1")
        #expect(try await engine.reader.listSavedSearches().isEmpty)

        // VaultFileRecord CRUD
        let vf = VaultFileRecord(
            noteID: n1.id, relPath: "Engineering/Architecture.md",
            mtimeNs: 123_456_789, size: 512, contentSHA256: "abc123", baseBody: n1.body, baseHash: "abc123"
        )
        try await engine.writer.upsertVaultFile(vf)
        #expect(try await engine.reader.listVaultFiles() == [vf])
        #expect(try await engine.reader.fetchVaultFile(relPath: "engineering/architecture.md") == vf)
        try await engine.writer.deleteVaultFile(noteID: n1.id)
        #expect(try await engine.reader.listVaultFiles().isEmpty)

        // Table View: listPropertyRows
        let propRows = try await engine.reader.listPropertyRows(section: .notes)
        let row1 = propRows.first { $0.id == n1.id }
        #expect(row1?.properties["status"] == "done")
        #expect(row1?.properties["priority"] == "1")
        #expect(row1?.tags == ["eng/core"])

        // Knowledge Graph: resolves both direct title links, embeds, and alias links + workspace scoping
        let fullGraph = try await engine.reader.listAllLinksForGraph()
        #expect(fullGraph.nodes.count == 3)
        #expect(fullGraph.edges.contains { $0.sourceID == n1.id && $0.targetID == n2.id })
        #expect(fullGraph.edges.contains { $0.sourceID == n1.id && $0.targetID == n3.id }) // via ![[Glossary]]
        #expect(fullGraph.edges.contains { $0.sourceID == n2.id && $0.targetID == n1.id }) // via [[Arch]] alias!

        let engGraph = try await engine.reader.listAllLinksForGraph(workspaceTag: "eng")
        #expect(engGraph.nodes.count == 2)
        #expect(!engGraph.edges.contains { $0.targetID == n3.id })
    }

    // MARK: - 5. Revisions Snapshots, Pruning, Lock Encryption & Transcript Scrubbing

    @Test func revisionSnapshotsThrottlePruneRestoreAndEncryptOnLock() async throws {
        let dir = makeTempDir("revisions-lock")
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = try EngramEngine(dataDirectory: dir)

        let secretRevMarker = "SUPER_SECRET_HISTORY_TOKEN_44821"
        let secretAudioMarker = "CONFIDENTIAL_VOICEMAIL_TRANSCRIPT_66109"

        let t0: Int64 = 1_000_000
        let note = try await engine.writer.createNote(body: "# Vaulted History\n\(secretRevMarker)\n#private", nowMs: t0)

        // Edit 1 (no prior snapshot -> captures v0)
        _ = try await engine.writer.updateNoteBody(id: note.id, body: "# Vaulted History\nVersion 2", nowMs: t0 + 5_000)
        // Edit 2 (within 3 minutes -> throttled)
        _ = try await engine.writer.updateNoteBody(id: note.id, body: "# Vaulted History\nVersion 3", nowMs: t0 + 60_000)
        #expect(try await engine.reader.listRevisions(noteID: note.id).count == 1)

        // Edit 3 (> 3 minutes later -> captures Version 3)
        _ = try await engine.writer.updateNoteBody(id: note.id, body: "# Vaulted History\nVersion 4", nowMs: t0 + 250_000)
        let revs = try await engine.reader.listRevisions(noteID: note.id)
        #expect(revs.count == 2)
        #expect(try await engine.reader.fetchRevisionBody(id: revs[1].id).contains(secretRevMarker))

        // Attach audio + transcript to this note before locking
        let (audioHash, audioSize) = try engine.blobStore.store(Data("SECRET_AUDIO_PCM".utf8))
        _ = try await engine.writer.registerAttachment(
            noteID: note.id, blobHash: audioHash, filename: "memo.m4a", mimeType: "audio/mp4", size: audioSize
        )
        try await engine.writer.upsertBlobTranscript(blobHash: audioHash, text: secretAudioMarker)

        // Lock note -> must encrypt revisions AND scrub transcript_fts & blob_transcripts!
        let (keyRec, dataKey) = try VaultCrypto.createVaultKey(
            password: "revision-lock-passphrase",
            iterations: VaultCrypto.fastTestIterations
        )
        try await engine.writer.saveVaultKey(keyRec)
        try await engine.writer.lockNote(id: note.id, keyID: keyRec.keyID, dataKey: dataKey, blobStore: engine.blobStore)

        let lockedRevs = try await engine.reader.listRevisions(noteID: note.id)
        #expect(lockedRevs.count == 2)
        #expect(lockedRevs.allSatisfy { $0.locked && $0.body.isEmpty })

        // Reading locked revision without key fails; with key decrypts cleanly
        await #expect(throws: EngramError.vaultLocked) {
            _ = try await engine.reader.fetchRevisionBody(id: lockedRevs[1].id, keyring: [:])
        }
        let keyring = [keyRec.keyID: dataKey]
        let decryptedRevBody = try await engine.reader.fetchRevisionBody(id: lockedRevs[1].id, keyring: keyring)
        #expect(decryptedRevBody.contains(secretRevMarker))

        // Transcript search MUST return empty and raw SQLite DB bytes MUST contain ZERO plaintext markers!
        #expect(try await engine.reader.listNotes(searchQuery: SearchQuery.parse("VOICEMAIL")).isEmpty)
        #expect(try await engine.reader.fetchBlobTranscript(blobHash: audioHash) == nil)
        let dbBytes = try Data(contentsOf: URL(fileURLWithPath: engine.databasePath))
        #expect(dbBytes.range(of: Data(secretRevMarker.utf8)) == nil)
        #expect(dbBytes.range(of: Data(secretAudioMarker.utf8)) == nil)

        // Unlock note -> revisions are decrypted back to plaintext and restoreRevision works!
        _ = try await engine.writer.removeLockFromNote(id: note.id, keyring: keyring, blobStore: engine.blobStore)
        let unlockedRevs = try await engine.reader.listRevisions(noteID: note.id)
        #expect(unlockedRevs.allSatisfy { !$0.locked && !$0.body.isEmpty })

        let restoredNote = try await engine.writer.restoreRevision(id: unlockedRevs[1].id)
        #expect(restoredNote.body.contains(secretRevMarker))

        // Force-snapshot pruning beyond 50 snapshots
        for idx in 0..<55 {
            _ = try await engine.writer.createRevisionSnapshot(noteID: note.id, nowMs: t0 + 500_000 + Int64(idx * 1000))
        }
        let pruned = try await engine.reader.listRevisions(noteID: note.id)
        #expect(pruned.count == 50)
    }

    // MARK: - 6. Locked Note Sealed Attachments (Zero Plaintext On Disk)

    @Test func attachAndOpenSealedFilesOnLockedNoteWithoutPlaintextOnDisk() async throws {
        let dir = makeTempDir("locked-att")
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = try EngramEngine(dataDirectory: dir)

        let (keyRec, dataKey) = try VaultCrypto.createVaultKey(
            password: "sealed-attachment-pass",
            iterations: VaultCrypto.fastTestIterations
        )
        try await engine.writer.saveVaultKey(keyRec)
        let keyring = [keyRec.keyID: dataKey]

        let note = try await engine.createNote(body: "# Encrypted Folder\nTop secret body #vault")
        try await engine.writer.lockNote(id: note.id, keyID: keyRec.keyID, dataKey: dataKey, blobStore: engine.blobStore)

        let secretAttachmentPayload = Data("RAW_PLAINTEXT_TAX_RETURN_PDF_BYTES_991827".utf8)
        let sealedMeta = try await engine.writer.attachSealedFileToLockedNote(
            noteID: note.id,
            data: secretAttachmentPayload,
            filename: "taxes.pdf",
            mimeType: "application/pdf",
            keyring: keyring,
            blobStore: engine.blobStore
        )

        // Plaintext bytes MUST NOT appear in the stored blob file on disk or in `attachments` table!
        let onDiskBytes = try engine.blobStore.read(hash: sealedMeta.sealedBlobHash)
        #expect(onDiskBytes != secretAttachmentPayload)
        #expect(onDiskBytes.range(of: secretAttachmentPayload) == nil)
        #expect(try await engine.reader.listAttachments(noteID: note.id).isEmpty)

        // Decrypt in memory via both reader & writer APIs
        let openedReader = try await engine.reader.openLockedNoteAttachments(noteID: note.id, keyring: keyring, blobStore: engine.blobStore)
        #expect(openedReader.count == 1)
        #expect(openedReader[0].filename == "taxes.pdf")
        #expect(openedReader[0].mimeType == "application/pdf")
        #expect(openedReader[0].data == secretAttachmentPayload)

        let openedWriter = try await engine.writer.openLockedNoteAttachments(noteID: note.id, keyring: keyring, blobStore: engine.blobStore)
        #expect(openedWriter.count == 1)
        #expect(openedWriter[0].data == secretAttachmentPayload)
    }

    // MARK: - 7. Multi-Note TextBundle Archive Import & Locked-Note .engrambk Backup Roundtrip

    @Test func importsTextBundleArchiveAndRoundTripsLockedNotesInEngramBackup() async throws {
        let root = makeTempDir("archive-and-backup")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // Build clean-room multi-note TextBundle archive with two notes + assets + extension metadata
        let info1 = """
        {
          "version": 2,
          "type": "net.daringfireball.markdown",
          "com.zfleeman.engram": {
            "creationDate": "2026-03-10T10:00:00Z",
            "modificationDate": "2026-03-12T15:30:00Z",
            "pinned": true,
            "archived": false,
            "trashed": false,
            "tags": ["journal/travel"]
          }
        }
        """
        let info2 = """
        {
          "version": 2,
          "com.zfleeman.engram": {
            "creationDate": "2026-04-01T08:00:00Z",
            "archived": true
          }
        }
        """
        let archiveZipData = ZipArchive.create(entries: [
            ZipArchive.Entry(path: "NoteOne.textbundle/text.txt", data: Data("# Kyoto Trip\nPhoto: ![](assets/shrine.png)\n#japan".utf8)),
            ZipArchive.Entry(path: "NoteOne.textbundle/info.json", data: Data(info1.utf8)),
            ZipArchive.Entry(path: "NoteOne.textbundle/assets/shrine.png", data: Data("PNG_SHRINE_BYTES".utf8)),
            ZipArchive.Entry(path: "NoteTwo.textbundle/text.markdown", data: Data("# Old Archive\nArchived content.".utf8)),
            ZipArchive.Entry(path: "NoteTwo.textbundle/info.json", data: Data(info2.utf8)),
        ])
        let archiveURL = root.appendingPathComponent("export.textpack")
        try archiveZipData.write(to: archiveURL)

        let engine1 = try EngramEngine(dataDirectory: root.appendingPathComponent("lib1"))
        let importReport = try await ImportAndBackupEngine.importTextBundleArchive(at: archiveURL, into: engine1)
        #expect(importReport.notesImported == 2)
        #expect(importReport.attachmentsImported == 1)

        let activeNotes = try await engine1.reader.listNotes(section: .notes)
        #expect(activeNotes.count == 1)
        #expect(activeNotes[0].title == "Kyoto Trip")
        #expect(activeNotes[0].pinned == true)
        #expect(Set(activeNotes[0].tags) == Set(["japan", "journal/travel"]))
        let importedAtts = try await engine1.reader.listAttachments(noteID: activeNotes[0].id)
        #expect(importedAtts.count == 1)
        #expect(importedAtts[0].filename == "shrine.png")

        let archivedNotes = try await engine1.reader.listNotes(section: .archive)
        #expect(archivedNotes.count == 1)
        #expect(archivedNotes[0].title == "Old Archive")

        // Now add a locked note with a sealed attachment, backup to .engrambk, and restore into fresh library
        let (keyRec, dataKey) = try VaultCrypto.createVaultKey(
            password: "backup-vault-passphrase",
            hint: "backup test",
            iterations: VaultCrypto.fastTestIterations
        )
        try await engine1.writer.saveVaultKey(keyRec)
        let secretNote = try await engine1.createNote(body: "# Secret Blueprint\nLAUNCH_VECTOR_ALPHA\n#classified")
        try await engine1.writer.lockNote(id: secretNote.id, keyID: keyRec.keyID, dataKey: dataKey, blobStore: engine1.blobStore)
        let sealedBytes = Data("SEALED_SCHEMATIC_BIN".utf8)
        _ = try await engine1.writer.attachSealedFileToLockedNote(
            noteID: secretNote.id,
            data: sealedBytes,
            filename: "schematic.bin",
            mimeType: "application/octet-stream",
            keyring: [keyRec.keyID: dataKey],
            blobStore: engine1.blobStore
        )

        let backupURL = root.appendingPathComponent("full.engrambk")
        let manifest = try await ImportAndBackupEngine.createBackup(engine: engine1, to: backupURL)
        #expect(manifest.noteCount == 3)
        #expect(manifest.lockedNoteCount == 1)

        // Restore into brand-new library
        let engine2 = try EngramEngine(dataDirectory: root.appendingPathComponent("lib2"))
        let (restoredCount, _) = try await ImportAndBackupEngine.restoreBackup(from: backupURL, into: engine2)
        #expect(restoredCount == 3)

        // Vault key & locked note preserved intact!
        let restoredKeys = try await engine2.reader.listVaultKeys()
        #expect(restoredKeys.count == 1)
        let unwrappedKey = try VaultCrypto.unwrapDataKey(record: restoredKeys[0], password: "backup-vault-passphrase")
        let restoredKeyring = [restoredKeys[0].keyID: unwrappedKey]

        let restoredLocked = try await engine2.reader.fetchNote(id: secretNote.id)
        #expect(restoredLocked?.locked == true)
        #expect(restoredLocked?.title == "Secret Blueprint")
        #expect(restoredLocked?.tags == ["classified"])

        let restoredSealedAtts = try await engine2.reader.openLockedNoteAttachments(
            noteID: secretNote.id,
            keyring: restoredKeyring,
            blobStore: engine2.blobStore
        )
        #expect(restoredSealedAtts.count == 1)
        #expect(restoredSealedAtts[0].filename == "schematic.bin")
        #expect(restoredSealedAtts[0].data == sealedBytes)

        let unlockedAfterRestore = try await engine2.writer.removeLockFromNote(
            id: secretNote.id,
            keyring: restoredKeyring,
            blobStore: engine2.blobStore
        )
        #expect(unlockedAfterRestore.body.contains("LAUNCH_VECTOR_ALPHA"))
    }

    // MARK: - 8. TextOperations: Paste URL Onto Selection & Rich Text HTML -> Markdown

    @Test func pasteURLOntoSelectionAndRichTextToMarkdown() {
        let text = "Read the documentation carefully."
        let range = (text as NSString).range(of: "documentation")

        let edit = TextOperations.pasteURLOntoSelection(urlString: "https://swift.org/docs", in: text, selection: range)
        #expect(edit != nil)
        let (updated, _) = edit!.applying(to: text)
        #expect(updated == "Read the [documentation](https://swift.org/docs) carefully.")

        // Empty selection or non-http URLs must return nil
        #expect(TextOperations.pasteURLOntoSelection(urlString: "https://swift.org", in: text, selection: NSRange(location: 0, length: 0)) == nil)
        #expect(TextOperations.pasteURLOntoSelection(urlString: "not a url", in: text, selection: range) == nil)
        #expect(TextOperations.pasteURLOntoSelection(urlString: "javascript:alert(1)", in: text, selection: range) == nil)

        // Rich HTML -> Markdown conversion
        let html = """
        <html>
        <head><title>Ignored</title><style>body { color: red; }</style></head>
        <body>
          <h1>Release Notes</h1>
          <p>Check <strong>bold</strong>, <em>italic</em>, <del>old</del>, and <code>swift test</code> with <a href="https://apple.com">Apple</a>.</p>
          <ul><li>First item</li><li>Second item</li></ul>
          <ol><li>Step one</li><li>Step two</li></ol>
          <blockquote><p>Wise quote here.</p></blockquote>
          <pre><code class="language-swift">let x = 1 &lt; 2</code></pre>
        </body>
        </html>
        """
        let md = TextOperations.richTextToMarkdown(html: html)
        #expect(!md.contains("Ignored"))
        #expect(!md.contains("color: red"))
        #expect(md.contains("# Release Notes"))
        #expect(md.contains("**bold**"))
        #expect(md.contains("*italic*"))
        #expect(md.contains("~~old~~"))
        #expect(md.contains("`swift test`"))
        #expect(md.contains("[Apple](https://apple.com)"))
        #expect(md.contains("- First item"))
        #expect(md.contains("- Second item"))
        #expect(md.contains("1. Step one"))
        #expect(md.contains("2. Step two"))
        #expect(md.contains("> Wise quote here."))
        #expect(md.contains("```swift\nlet x = 1 < 2\n```"))
    }

    // MARK: - 9. URLSchemeRouter x-callback-url x-success & x-error Parsing

    @Test func urlSchemeRouterParsesXSuccessAndXErrorPreservingLegacyParse() {
        let url = URL(string: "engram://create?title=Hello&text=World&tags=work,ios&x-success=shortcuts://callback?ok=1&x-error=shortcuts://error")!

        // Legacy parse(_:) remains unchanged
        let legacy = EngramURLAction.parse(url)
        #expect(legacy == .create(title: "Hello", text: "World", tags: ["work", "ios"], pin: false))

        // New parseRequest(_:) returns wrapped EngramURLRequest with callbacks
        let req = EngramURLAction.parseRequest(url)
        #expect(req != nil)
        #expect(req?.action == legacy)
        #expect(req?.xSuccess == URL(string: "shortcuts://callback?ok=1"))
        #expect(req?.xError == URL(string: "shortcuts://error"))

        // Without callbacks -> nil xSuccess / xError
        let simpleURL = URL(string: "engram://search?term=swift")!
        let simpleReq = EngramURLAction.parseRequest(simpleURL)
        #expect(simpleReq == EngramURLRequest(action: .search(term: "swift", tag: nil), xSuccess: nil, xError: nil))
    }
}
