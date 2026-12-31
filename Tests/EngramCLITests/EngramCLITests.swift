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
}
