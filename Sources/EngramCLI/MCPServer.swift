import Foundation
import EngramCore

/// Native JSON-RPC 2.0 Model Context Protocol (MCP) server over stdio.
/// Strictly excludes locked notes, defaults to read-only, and supports `--allow-writes`,
/// `--only-tags`, and `--exclude-tags` access scoping.
public struct MCPServer: Sendable {
    public struct Options: Sendable {
        public var allowWrites: Bool
        public var onlyTags: [String]
        public var excludeTags: [String]

        public init(allowWrites: Bool = false, onlyTags: [String] = [], excludeTags: [String] = []) {
            self.allowWrites = allowWrites
            self.onlyTags = onlyTags.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "# /")) }.filter { !$0.isEmpty }
            self.excludeTags = excludeTags.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "# /")) }.filter { !$0.isEmpty }
        }
    }

    private let engine: EngramEngine
    private let options: Options

    public init(engine: EngramEngine, options: Options = Options()) {
        self.engine = engine
        self.options = options
    }

    public func runStdioLoop() async {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let response = await handleRequestJSON(trimmed) {
                print(response)
                fflush(nil)
            }
        }
    }

    /// Processes a single JSON-RPC 2.0 request string and returns the JSON response string (or `nil` for notifications).
    public func handleRequestJSON(_ rawJSON: String) async -> String? {
        guard let data = rawJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = obj["method"] as? String else {
            return encodeJSON(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }

        let id = obj["id"]
        let params = obj["params"] as? [String: Any] ?? [:]

        // Notifications have no id
        if id == nil {
            return nil
        }

        switch method {
        case "initialize":
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": [
                    "protocolVersion": "2024-11-05",
                    "serverInfo": ["name": "engram", "version": EngramCoreVersion.current],
                    "capabilities": ["tools": [:]]
                ]
            ])

        case "tools/list":
            var tools: [[String: Any]] = [
                [
                    "name": "search_notes",
                    "description": "Search unlocked Engram notes using full Engram search syntax (#tags, @todo, @date, phrases, OR, -exclude).",
                    "inputSchema": [
                        "type": "object",
                        "properties": ["query": ["type": "string", "description": "Search query"]],
                        "required": ["query"]
                    ]
                ],
                [
                    "name": "read_note",
                    "description": "Read the full Markdown content of an unlocked note by ID or exact title.",
                    "inputSchema": [
                        "type": "object",
                        "properties": ["id_or_title": ["type": "string", "description": "Note UUID or exact title"]],
                        "required": ["id_or_title"]
                    ]
                ],
                [
                    "name": "list_tags",
                    "description": "List available tags and note counts.",
                    "inputSchema": ["type": "object", "properties": [:]]
                ]
            ]
            if options.allowWrites {
                tools.append(contentsOf: [
                    [
                        "name": "create_note",
                        "description": "Create a new Markdown note.",
                        "inputSchema": [
                            "type": "object",
                            "properties": [
                                "title": ["type": "string"],
                                "body": ["type": "string"],
                                "tags": ["type": "array", "items": ["type": "string"]]
                            ],
                            "required": ["body"]
                        ]
                    ],
                    [
                        "name": "append_to_note",
                        "description": "Append Markdown text to an existing unlocked note.",
                        "inputSchema": [
                            "type": "object",
                            "properties": [
                                "id_or_title": ["type": "string"],
                                "text": ["type": "string"]
                            ],
                            "required": ["id_or_title", "text"]
                        ]
                    ],
                    [
                        "name": "add_tag",
                        "description": "Add a tag to an unlocked note.",
                        "inputSchema": [
                            "type": "object",
                            "properties": [
                                "id_or_title": ["type": "string"],
                                "tag": ["type": "string"]
                            ],
                            "required": ["id_or_title", "tag"]
                        ]
                    ]
                ])
            }
            return encodeJSON(["jsonrpc": "2.0", "id": id!, "result": ["tools": tools]])

        case "tools/call":
            let toolName = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let (text, isError) = await executeTool(name: toolName, args: args)
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": [
                    "content": [["type": "text", "text": text]],
                    "isError": isError
                ]
            ])

        default:
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "error": ["code": -32601, "message": "Method not found: \(method)"]
            ])
        }
    }

    private func executeTool(name: String, args: [String: Any]) async -> (String, Bool) {
        do {
            switch name {
            case "search_notes":
                let qStr = args["query"] as? String ?? ""
                let summaries = try await engine.reader.listNotes(section: .notes, searchQuery: SearchQuery.parse(qStr))
                let allowed = summaries.filter { !$0.locked && isTagSetAllowed($0.tags) }
                let payload = allowed.map { ["id": $0.id, "title": $0.displayTitle, "snippet": $0.snippet, "tags": $0.tags] as [String: Any] }
                return (encodeJSON(payload), false)

            case "read_note":
                let key = args["id_or_title"] as? String ?? ""
                guard let note = try await resolveNote(key), !note.locked, isTagSetAllowed(note.tags) else {
                    return ("Note not found or not accessible.", true)
                }
                return ("# \(note.displayTitle)\n\n\(note.body)", false)

            case "list_tags":
                // Compute visible tags strictly from unlocked active notes that satisfy --only-tags / --exclude-tags
                let summaries = try await engine.reader.listNotes(section: .notes)
                let allowedNotes = summaries.filter { !$0.locked && isTagSetAllowed($0.tags) }
                var tagCounts: [String: Int] = [:]
                for summary in allowedNotes {
                    for tag in summary.tags where isTagAllowed(tag) {
                        tagCounts[tag, default: 0] += 1
                    }
                }
                let payload = tagCounts.keys.sorted().map { path in
                    ["path": path, "count": tagCounts[path] ?? 0] as [String: Any]
                }
                return (encodeJSON(payload), false)

            case "create_note":
                guard options.allowWrites else { return ("Writes are disabled. Start MCP server with --allow-writes.", true) }
                let title = args["title"] as? String
                var body = args["body"] as? String ?? ""
                let tags = (args["tags"] as? [String]) ?? []
                if let title, !title.isEmpty, !body.hasPrefix("# ") {
                    body = "# \(title)\n\n" + body
                }
                for tag in tags {
                    guard isTagAllowed(tag) else { return ("Tag #\(tag) is outside allowed scope.", true) }
                    let markup = tag.contains(" ") ? "#\(tag)#" : "#\(tag)"
                    if !body.localizedCaseInsensitiveContains(markup) { body += "\n\n\(markup)" }
                }
                let parsed = MarkdownParser().parse(body)
                guard isTagSetAllowed(parsed.tags) else {
                    return ("Created note tags do not satisfy --only-tags / --exclude-tags policy.", true)
                }
                let created = try await engine.writer.createNote(body: body)
                return (encodeJSON(["id": created.id, "title": created.displayTitle]), false)

            case "append_to_note":
                guard options.allowWrites else { return ("Writes are disabled.", true) }
                let key = args["id_or_title"] as? String ?? ""
                let text = args["text"] as? String ?? ""
                guard let note = try await resolveNote(key), !note.locked, isTagSetAllowed(note.tags) else {
                    return ("Note not found or not accessible.", true)
                }
                let newBody = note.body + "\n" + text
                let parsed = MarkdownParser().parse(newBody)
                guard isTagSetAllowed(parsed.tags) else {
                    return ("Appended text introduces tags outside --only-tags / --exclude-tags policy.", true)
                }
                _ = try await engine.writer.updateNoteBody(id: note.id, body: newBody)
                return ("Appended to \(note.displayTitle)", false)

            case "add_tag":
                guard options.allowWrites else { return ("Writes are disabled.", true) }
                let key = args["id_or_title"] as? String ?? ""
                let tag = args["tag"] as? String ?? ""
                guard isTagAllowed(tag) else { return ("Tag #\(tag) is excluded.", true) }
                guard let note = try await resolveNote(key), !note.locked, isTagSetAllowed(note.tags) else {
                    return ("Note not found or not accessible.", true)
                }
                try await engine.writer.addTag(tag, toNote: note.id)
                return ("Added #\(tag) to \(note.displayTitle)", false)

            default:
                return ("Unknown tool: \(name)", true)
            }
        } catch {
            return (error.localizedDescription, true)
        }
    }

    private func resolveNote(_ idOrTitle: String) async throws -> Note? {
        let note: Note?
        if let byID = try await engine.reader.fetchNote(id: idOrTitle) {
            note = byID
        } else {
            note = try await engine.reader.fetchNoteByTitle(idOrTitle)
        }
        guard let note, !note.deleted, !note.trashed else { return nil }
        return note
    }

    private func isTagAllowed(_ path: String) -> Bool {
        let lower = path.lowercased()
        for ex in options.excludeTags {
            if lower == ex || lower.hasPrefix(ex + "/") { return false }
        }
        if !options.onlyTags.isEmpty {
            return options.onlyTags.contains { only in lower == only || lower.hasPrefix(only + "/") }
        }
        return true
    }

    private func isTagSetAllowed(_ noteTags: [String]) -> Bool {
        for t in noteTags {
            let lower = t.lowercased()
            for ex in options.excludeTags where lower == ex || lower.hasPrefix(ex + "/") {
                return false
            }
        }
        if !options.onlyTags.isEmpty {
            return noteTags.contains { t in
                let lower = t.lowercased()
                return options.onlyTags.contains { only in lower == only || lower.hasPrefix(only + "/") }
            }
        }
        return true
    }

    private func encodeJSON(_ obj: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return s
    }
}
