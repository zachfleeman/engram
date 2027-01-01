import Foundation
import Testing
@testable import EngramCLI
@testable import EngramCore

@Suite("MCP Server & URL Scheme")
struct EngramCLITests {
    @Test func mcpServerRespectsLockedNotesTagScopingAndReadOnlyDefault() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("engram-mcp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = try EngramEngine(dataDirectory: dir)
        let workNote = try await engine.createNote(body: "# Work Spec\nShip Swift macOS app.\n#work/engram")
        let personalNote = try await engine.createNote(body: "# Diary\nPrivate thoughts.\n#personal")

        // Lock a work note too -> MCP must NEVER read it out
        let lockedNote = try await engine.createNote(body: "# Secret Keys\nTOP_SECRET_MCP_991\n#work/engram")
        let (keyRec, dataKey) = try VaultCrypto.createVaultKey(password: "pass1234", iterations: VaultCrypto.fastTestIterations)
        try await engine.writer.saveVaultKey(keyRec)
        try await engine.writer.lockNote(id: lockedNote.id, keyID: keyRec.keyID, dataKey: dataKey, blobStore: engine.blobStore)

        let server = MCPServer(engine: engine, options: .init(allowWrites: false, onlyTags: ["work"], excludeTags: ["personal"]))

        // Initialize handshake
        let initResp = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#)
        #expect(initResp?.contains("engram") == true)

        // Search only returns unlocked #work notes (excludes #personal and locked note)
        let searchResp = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search_notes","arguments":{"query":""}}}"#)
        #expect(searchResp?.contains(workNote.id) == true)
        #expect(searchResp?.contains(personalNote.id) == false)
        #expect(searchResp?.contains(lockedNote.id) == false)

        // Reading locked note or excluded #personal note is refused
        let readLocked = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"read_note","arguments":{"id_or_title":"Secret Keys"}}}"#)
        #expect(readLocked?.contains("TOP_SECRET_MCP_991") == false)
        #expect(readLocked?.contains("\"isError\":true") == true)

        let readPersonal = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"read_note","arguments":{"id_or_title":"Diary"}}}"#)
        #expect(readPersonal?.contains("Private thoughts") == false)

        // Writes refused when allowWrites == false
        let writeResp = await server.handleRequestJSON(##"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"create_note","arguments":{"body":"# New #work"}}}"##)
        #expect(writeResp?.contains("\"isError\":true") == true)
    }

    @Test func mcpListTagsHidesLockedAndExcludedTagsAndAppendEnforcesPolicy() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("engram-mcp-sec-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = try EngramEngine(dataDirectory: dir)
        let allowedNote = try await engine.createNote(body: "# Public Work\nSafe content.\n#work/public")
        _ = try await engine.createNote(body: "# Private Diary\nHidden.\n#personal/journal")
        let trashedNote = try await engine.createNote(body: "# Old Work\nTrashed secret.\n#work/old")
        try await engine.writer.setTrashed(id: trashedNote.id, trashed: true)

        let lockedOnly = try await engine.createNote(body: "# Vaulted\nSecret.\n#work/topsecret")
        let (keyRec, dataKey) = try VaultCrypto.createVaultKey(password: "mcp-pw", iterations: VaultCrypto.fastTestIterations)
        try await engine.writer.saveVaultKey(keyRec)
        try await engine.writer.lockNote(id: lockedOnly.id, keyID: keyRec.keyID, dataKey: dataKey, blobStore: engine.blobStore)

        let server = MCPServer(engine: engine, options: .init(allowWrites: true, onlyTags: ["work"], excludeTags: ["personal"]))

        // list_tags must NOT expose tags from locked notes, trashed notes, or excluded notes
        let listTagsResp = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"list_tags","arguments":{}}}"#) ?? ""
        #expect(listTagsResp.contains("work") && listTagsResp.contains("public"))
        #expect(!listTagsResp.contains("topsecret"))
        #expect(!listTagsResp.contains("personal"))
        #expect(!listTagsResp.contains("old"))

        // Trashed note cannot be read by ID
        let readTrashed = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"read_note","arguments":{"id_or_title":"\#(trashedNote.id)"}}}"#) ?? ""
        #expect(readTrashed.contains("\"isError\":true"))

        // append_to_note must reject introducing an excluded tag
        let badAppend = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"append_to_note","arguments":{"id_or_title":"\#(allowedNote.id)","text":"Leaked tag #personal"}}}"#) ?? ""
        #expect(badAppend.contains("\"isError\":true"))
        let unchanged = try await engine.reader.fetchNote(id: allowedNote.id)
        #expect(unchanged?.body.contains("#personal") == false)
    }

    @Test func urlSchemeParsesEngramActionsAndFlagsMutations() {
        let open = EngramURLAction.parse(URL(string: "engram://open-note?title=Spec&header=Intro")!)
        #expect(open == .openNote(id: nil, title: "Spec", heading: "Intro"))
        #expect(open?.isMutating == false)

        let create = EngramURLAction.parse(URL(string: "engram://create?title=Ideas&text=Hello&tags=work,ideas&pin=yes")!)
        #expect(create == .create(title: "Ideas", text: "Hello", tags: ["work", "ideas"], pin: true))
        #expect(create?.isMutating == true)

        let ws = EngramURLAction.parse(URL(string: "engram://open-workspace?name=work")!)
        #expect(ws == .openWorkspace(name: "work"))
        #expect(ws?.isMutating == false)
    }

    @Test func mcpV2ToolsLineAnchorsPatchingRevisionsTemplatesResourcesPromptsAndActivityLog() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("engram-mcp-v2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = try EngramEngine(dataDirectory: dir, origin: "mcp")
        let initialSeq = try await engine.reader.latestChangeSeq()

        // Seed structured notes, a template, a backlink, a read-only note, and a locked note
        let specBody = """
        ---
        # Keep this YAML comment intact
        status: draft
        ---
        # Architecture Spec

        ## Overview
        Line one of overview.
        See [[Design Doc]] for details.

        ## Tasks
        - [ ] Implement MCP resources
        - [x] Ship sync fix

        #work/spec
        """
        let spec = try await engine.createNote(body: specBody)
        let design = try await engine.createNote(body: "# Design Doc\nReferences [[Architecture Spec]] and mentions Architecture Spec.\n#work/spec")
        _ = try await engine.createNote(body: "# Meeting Template\n\n## {{title}} ({{date}})\n- Agenda\n- Decisions\n\n#template #work")
        let readOnlyNote = try await engine.createNote(body: "# Immutable Policy\nDo not touch.\n#work")
        try await engine.writer.setReadOnly(id: readOnlyNote.id, readOnly: true)

        // Attach a UTF-8 text file and OCR text to spec
        let attBytes = Data("Attachment plain notes content".utf8)
        let (attHash, attSize) = try engine.blobStore.store(attBytes)
        _ = try await engine.writer.registerAttachment(
            noteID: spec.id,
            blobHash: attHash,
            filename: "notes.txt",
            mimeType: "text/plain",
            size: attSize
        )

        let server = MCPServer(engine: engine, options: .init(allowWrites: true, onlyTags: ["work"], excludeTags: ["personal"]))

        // 1. Handshake negotiates protocol + records clientInfo, ping succeeds
        let initResp = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","clientInfo":{"name":"claude-code","version":"1.0"}}}"#) ?? ""
        #expect(initResp.contains("2025-03-26"))
        #expect(initResp.contains("\"resources\""))
        #expect(initResp.contains("\"prompts\""))

        let pingResp = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#) ?? ""
        #expect(pingResp.contains("\"result\":{}"))

        // 2. Line-anchor parsing & read_note with engram:// URI + line numbers + metadata
        let parsedRef = MCPNoteReference.parse("engram://note/\(spec.id)#L5-L8")
        #expect(parsedRef.key == spec.id)
        #expect(parsedRef.startLine == 5)
        #expect(parsedRef.endLine == 8)

        let readSlice = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"read_note","arguments":{"id_or_title":"engram://note/\#(spec.id)#L5-L8","with_line_numbers":true}}}"#) ?? ""
        #expect(readSlice.contains("5: # Architecture Spec"))
        #expect(readSlice.contains("7: ## Overview"))
        #expect(!readSlice.contains("## Tasks"))

        let readMetaRaw = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"read_note","arguments":{"id_or_title":"\#(spec.id)","include_metadata":true}}}"#) ?? ""
        let readMetaText = extractMCPText(from: readMetaRaw) ?? ""
        #expect(readMetaText.contains("\"revision\""))
        #expect(readMetaText.contains("\"headings\""))
        #expect(!readMetaText.contains("Keep this YAML comment intact\",")) // YAML comment must NOT appear as an outline heading!
        #expect(readMetaText.contains("notes.txt"))

        // 3. Outline, backlinks, graph, todos, properties, templates, attachments
        let outline = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"get_note_outline","arguments":{"id_or_title":"\#(spec.id)"}}}"#) ?? ""
        #expect(outline.contains("Overview") && outline.contains("Tasks"))

        let backlinks = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"get_backlinks","arguments":{"id_or_title":"\#(spec.id)"}}}"#) ?? ""
        #expect(backlinks.contains(design.id))
        #expect(backlinks.contains("Design Doc"))

        let graph = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"get_graph","arguments":{}}}"#) ?? ""
        #expect(graph.contains(spec.id) && graph.contains(design.id))

        let todos = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"list_todos","arguments":{"status":"open"}}}"#) ?? ""
        #expect(todos.contains("Implement MCP resources"))
        #expect(!todos.contains("Ship sync fix"))

        let props = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"list_properties","arguments":{"key":"status"}}}"#) ?? ""
        #expect(props.contains("draft"))

        let templates = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"list_templates","arguments":{}}}"#) ?? ""
        #expect(templates.contains("Meeting Template"))

        let attText = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"read_attachment_text","arguments":{"id_or_title":"\#(spec.id)","filename":"notes.txt"}}}"#) ?? ""
        #expect(attText.contains("Attachment plain notes content"))

        // 4. Resources & Prompts
        let resList = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":12,"method":"resources/list"}"#) ?? ""
        #expect(resList.contains("skill://engram/SKILL.md"))
        #expect(resList.contains("engram://library/summary"))

        let skillRead = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":13,"method":"resources/read","params":{"uri":"skill://engram/SKILL.md"}}"#) ?? ""
        #expect(skillRead.contains("Engram Agent Skill"))

        let noteRes = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":14,"method":"resources/read","params":{"uri":"engram://note/\#(spec.id)#L5-L5"}}"#) ?? ""
        #expect(noteRes.contains("# Architecture Spec"))

        let promptGet = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":15,"method":"prompts/get","params":{"name":"summarize_tag","arguments":{"tag":"work"}}}"#) ?? ""
        #expect(promptGet.contains("#work"))

        // 5. Surgical patch_note + revision conflict guard + automatic revision snapshot
        let currentRev = try #require(try await engine.reader.fetchNoteRevision(id: spec.id))
        let stalePatch = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":16,"method":"tools/call","params":{"name":"patch_note","arguments":{"id_or_title":"\#(spec.id)","old_text":"Line one of overview.","new_text":"Updated overview.","expected_revision":999}}}"#) ?? ""
        #expect(stalePatch.contains("\"isError\":true"))

        let goodPatch = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":17,"method":"tools/call","params":{"name":"patch_note","arguments":{"id_or_title":"\#(spec.id)","old_text":"Line one of overview.","new_text":"Updated overview.","expected_revision":\#(currentRev)}}}"#) ?? ""
        #expect(goodPatch.contains("\"isError\":false"))
        let patchedSpec = try #require(try await engine.reader.fetchNote(id: spec.id))
        #expect(patchedSpec.body.contains("Updated overview."))
        let revisions = try await engine.reader.listRevisions(noteID: spec.id)
        #expect(!revisions.isEmpty)

        // Read-only note refuses edits
        let roEdit = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":18,"method":"tools/call","params":{"name":"patch_note","arguments":{"id_or_title":"\#(readOnlyNote.id)","old_text":"Do not touch.","new_text":"Touched"}}}"#) ?? ""
        #expect(roEdit.contains("\"isError\":true"))

        // 6. toggle_todo, set_property (preserves YAML comment!), append under heading, create from template
        let toggleRaw = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":19,"method":"tools/call","params":{"name":"toggle_todo","arguments":{"id_or_title":"\#(spec.id)","task_text":"Implement MCP resources"}}}"#) ?? ""
        let toggleText = extractMCPText(from: toggleRaw) ?? ""
        #expect(toggleText.contains("\"completed\":true"))

        let setPropResp = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":20,"method":"tools/call","params":{"name":"set_property","arguments":{"id_or_title":"\#(spec.id)","key":"status","value":"approved"}}}"#) ?? ""
        #expect(setPropResp.contains("\"isError\":false"))
        let afterProp = try #require(try await engine.reader.fetchNote(id: spec.id))
        #expect(afterProp.body.contains("# Keep this YAML comment intact"))
        #expect(afterProp.body.contains("status: approved"))
        #expect(afterProp.body.contains("- [x] Implement MCP resources"))

        let appendHeading = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":21,"method":"tools/call","params":{"name":"append_to_note","arguments":{"id_or_title":"\#(spec.id)","heading":"Overview","text":"Appended inside overview."}}}"#) ?? ""
        #expect(appendHeading.contains("\"isError\":false"))
        let afterAppend = try #require(try await engine.reader.fetchNote(id: spec.id))
        #expect(afterAppend.body.contains("Appended inside overview."))

        let fromTemplate = await server.handleRequestJSON(#"{"jsonrpc":"2.0","id":22,"method":"tools/call","params":{"name":"create_note","arguments":{"title":"Q1 Review","body":"Notes here.","template":"Meeting Template"}}}"#) ?? ""
        #expect(fromTemplate.contains("\"isError\":false"))
        #expect(fromTemplate.contains("Q1 Review"))

        // 7. Activity log recorded client name & tools, and external change_log reports origin="mcp"
        let recent = MCPActivityLog.readRecent(in: dir, limit: 30)
        #expect(!recent.isEmpty)
        #expect(recent.allSatisfy { $0.clientName == "claude-code" })
        #expect(recent.contains(where: { $0.tool == "patch_note" && $0.isWrite && !$0.isError }))

        let extChanges = try await engine.reader.fetchExternalChanges(afterSeq: initialSeq, excludingOrigin: "app")
        #expect(extChanges.contains(where: { $0.entityID == spec.id && $0.origin == "mcp" }))

        // 8. Client config snippet generator covers CLI & JSON clients cleanly
        let opts = MCPClientConfigGenerator.Options(
            cliPath: "/Applications/Engram.app/Contents/MacOS/engram-cli",
            allowWrites: true,
            onlyTags: ["work"],
            excludeTags: ["personal"]
        )
        let ccCmd = MCPClientConfigGenerator.snippet(for: .claudeCode, options: opts)
        #expect(ccCmd.contains("claude mcp add engram"))
        #expect(ccCmd.contains("--allow-writes"))
        #expect(ccCmd.contains("--only-tags work"))
        let codexCmd = MCPClientConfigGenerator.snippet(for: .codex, options: opts)
        #expect(codexCmd.contains("codex mcp add engram"))
        let desktopJSON = MCPClientConfigGenerator.snippet(for: .claudeDesktop, options: opts)
        #expect(desktopJSON.contains("\"mcpServers\""))
        let vscodeJSON = MCPClientConfigGenerator.snippet(for: .vscode, options: opts)
        #expect(vscodeJSON.contains("\"servers\""))
    }

    private func extractMCPText(from rawJSONRPC: String) -> String? {
        guard let data = rawJSONRPC.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = obj["result"] as? [String: Any],
              let content = result["content"] as? [[String: Any]],
              let first = content.first else {
            return nil
        }
        return first["text"] as? String
    }
}
