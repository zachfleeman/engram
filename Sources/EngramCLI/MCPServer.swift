import Foundation
import EngramCore

/// Native JSON-RPC 2.0 Model Context Protocol (MCP) server over stdio.
///
/// Security model:
/// - Read-only by default (`--allow-writes` explicitly required for any mutation).
/// - Locked notes (and their tags, backlinks, attachments, revisions, properties) are strictly invisible.
/// - `--only-tags` and `--exclude-tags` scoping is enforced across all tools, resources, and writes.
/// - Every mutating edit takes an automatic revision snapshot first, supports `expected_revision`
///   optimistic concurrency checks, respects `readOnly` notes, logs to local `mcp_activity.jsonl`,
///   and wakes the running Engram app for instant UI refresh and iCloud/sync push.
public struct MCPServer: Sendable {
    public struct Options: Sendable {
        public var allowWrites: Bool
        public var onlyTags: [String]
        public var excludeTags: [String]
        public var dailyNoteDateFormat: String
        public var dailyNoteTag: String
        public var recordActivity: Bool

        public init(
            allowWrites: Bool = false,
            onlyTags: [String] = [],
            excludeTags: [String] = [],
            dailyNoteDateFormat: String = "yyyy-MM-dd",
            dailyNoteTag: String = "daily",
            recordActivity: Bool = true
        ) {
            self.allowWrites = allowWrites
            self.onlyTags = onlyTags
                .map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "# /")) }
                .filter { !$0.isEmpty }
            self.excludeTags = excludeTags
                .map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "# /")) }
                .filter { !$0.isEmpty }
            self.dailyNoteDateFormat = dailyNoteDateFormat
            self.dailyNoteTag = dailyNoteTag.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
            self.recordActivity = recordActivity
        }
    }

    private final class SessionState: @unchecked Sendable {
        private let lock = NSLock()
        private var _clientName: String = "mcp-client"

        var clientName: String {
            get { lock.withLock { _clientName } }
            set { lock.withLock { _clientName = newValue } }
        }
    }

    private static let supportedProtocols: Set<String> = ["2025-03-26", "2024-11-05"]
    private static let defaultProtocolVersion = "2025-03-26"

    private let engine: EngramEngine
    private let options: Options
    private let session = SessionState()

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
            if let clientInfo = params["clientInfo"] as? [String: Any],
               let name = clientInfo["name"] as? String,
               !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                session.clientName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let requestedVersion = params["protocolVersion"] as? String
            let negotiatedVersion = (requestedVersion.flatMap { Self.supportedProtocols.contains($0) ? $0 : nil })
                ?? Self.defaultProtocolVersion

            let modeNote = options.allowWrites
                ? "Write access is ENABLED. Every note edit creates an automatic version-history snapshot. Prefer `patch_note` over full `update_note` rewrites and pass `expected_revision` to avoid overwriting user edits."
                : "Running in READ-ONLY mode. Start with `--allow-writes` to permit note creation and edits."
            let instructions = """
            Engram is a local-first Markdown knowledge base using #nested/tags, [[wiki-links]], YAML frontmatter properties, and Markdown tasks (- [ ] / - [x]).
            - \(modeNote)
            - Locked notes are strictly excluded and never accessible.
            - Use `read_note` with line ranges (`start_line`/`end_line` or `engram://note/<id>#L1-L50`) for long notes.
            - Read `skill://engram/SKILL.md` for full workflow conventions, search operators, and template usage.
            """

            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": [
                    "protocolVersion": negotiatedVersion,
                    "serverInfo": ["name": "engram", "version": EngramCoreVersion.current],
                    "capabilities": [
                        "tools": ["listChanged": false],
                        "resources": ["subscribe": false, "listChanged": false],
                        "prompts": ["listChanged": false]
                    ],
                    "instructions": instructions
                ]
            ])

        case "ping":
            return encodeJSON(["jsonrpc": "2.0", "id": id!, "result": [:]])

        case "tools/list":
            return encodeJSON(["jsonrpc": "2.0", "id": id!, "result": ["tools": buildToolDefinitions()]])

        case "tools/call":
            let toolName = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let outcome = await executeTool(name: toolName, args: args)
            if options.recordActivity {
                MCPActivityLog.append(
                    MCPActivityEntry(
                        clientName: session.clientName,
                        tool: toolName,
                        noteID: outcome.noteID,
                        noteTitle: outcome.noteTitle,
                        isWrite: outcome.isWrite,
                        isError: outcome.isError
                    ),
                    in: engine.dataDirectory
                )
            }
            if outcome.isWrite && !outcome.isError {
                MCPCrossProcessSignal.notifyDatabaseChanged()
            }
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": [
                    "content": [["type": "text", "text": outcome.text]],
                    "isError": outcome.isError
                ]
            ])

        case "resources/list":
            return encodeJSON(["jsonrpc": "2.0", "id": id!, "result": ["resources": buildStaticResources()]])

        case "resources/templates/list":
            return encodeJSON(["jsonrpc": "2.0", "id": id!, "result": ["resourceTemplates": buildResourceTemplates()]])

        case "resources/read":
            let uri = params["uri"] as? String ?? ""
            let (contents, errorMessage) = await readResource(uri: uri)
            if let errorMessage {
                return encodeJSON([
                    "jsonrpc": "2.0",
                    "id": id!,
                    "error": ["code": -32002, "message": errorMessage]
                ])
            }
            return encodeJSON(["jsonrpc": "2.0", "id": id!, "result": ["contents": contents]])

        case "prompts/list":
            return encodeJSON(["jsonrpc": "2.0", "id": id!, "result": ["prompts": buildPromptDefinitions()]])

        case "prompts/get":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: String] ?? [:]
            if let promptResult = buildPromptMessages(name: name, args: args) {
                return encodeJSON(["jsonrpc": "2.0", "id": id!, "result": promptResult])
            }
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "error": ["code": -32602, "message": "Unknown prompt: \(name)"]
            ])

        default:
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "error": ["code": -32601, "message": "Method not found: \(method)"]
            ])
        }
    }

    // MARK: - Tool Definitions

    private func buildToolDefinitions() -> [[String: Any]] {
        let roAnnotations: [String: Any] = ["readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false]
        let writeAnnotations: [String: Any] = ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false]
        let destructiveAnnotations: [String: Any] = ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false, "openWorldHint": false]

        var tools: [[String: Any]] = [
            [
                "name": "search_notes",
                "description": "Search unlocked Engram notes using full Engram search syntax (#tags, @todo, @done, @untagged, @pinned, @today, @last7days, @code, @wikilinks, @ocr, phrases, OR, -exclude).",
                "annotations": roAnnotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Search query (empty string returns recent notes)."],
                        "section": ["type": "string", "enum": ["notes", "archive"], "description": "Section to search (default: notes)."],
                        "sort": ["type": "string", "enum": ["modified_desc", "created_desc", "title_asc"], "description": "Sort order (default: modified_desc)."],
                        "limit": ["type": "integer", "description": "Max results to return (default: 30, max: 100)."]
                    ],
                    "required": ["query"]
                ]
            ],
            [
                "name": "list_notes",
                "description": "List unlocked notes filtered by section (notes, archive, pinned, todos, untagged, today) or tag, with pagination and sorting.",
                "annotations": roAnnotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "section": ["type": "string", "enum": ["notes", "archive", "pinned", "todos", "untagged", "today"], "description": "Section filter (default: notes)."],
                        "tag": ["type": "string", "description": "Optional tag prefix filter (e.g. work/specs)."],
                        "sort": ["type": "string", "enum": ["modified_desc", "created_desc", "title_asc"]],
                        "limit": ["type": "integer", "description": "Max notes to return (default: 30, max: 100)."],
                        "offset": ["type": "integer", "description": "Pagination offset (default: 0)."]
                    ]
                ]
            ],
            [
                "name": "read_note",
                "description": "Read an unlocked note by UUID, exact title, alias, or engram://note/<id>#Lstart-Lend URI. Supports surgical line-range extraction and optional line numbers.",
                "annotations": roAnnotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id_or_title": ["type": "string", "description": "Note UUID, exact title, alias, or engram://note/<id>#L5-L40 anchor."],
                        "start_line": ["type": "integer", "description": "Optional 1-indexed first line to return."],
                        "end_line": ["type": "integer", "description": "Optional 1-indexed last line to return."],
                        "with_line_numbers": ["type": "boolean", "description": "Prefix lines with 1-indexed line numbers (useful before calling patch_note)."],
                        "include_metadata": ["type": "boolean", "description": "Return JSON with revision, tags, properties, headings, and content (default: false returns clean Markdown)."]
                    ],
                    "required": ["id_or_title"]
                ]
            ],
            [
                "name": "list_tags",
                "description": "List available tags and note counts across accessible unlocked notes.",
                "annotations": roAnnotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "prefix": ["type": "string", "description": "Optional tag prefix filter."]
                    ]
                ]
            ],
            [
                "name": "get_note_outline",
                "description": "Return the heading outline (level, text, 1-indexed line number) of an unlocked note.",
                "annotations": roAnnotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id_or_title": ["type": "string", "description": "Note UUID, exact title, alias, or engram://note/<id> URI."]
                    ],
                    "required": ["id_or_title"]
                ]
            ],
            [
                "name": "get_backlinks",
                "description": "Fetch incoming wiki-link backlinks, unlinked mentions, and outgoing wiki-links for an accessible note.",
                "annotations": roAnnotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id_or_title": ["type": "string", "description": "Note UUID, exact title, alias, or engram://note/<id> URI."]
                    ],
                    "required": ["id_or_title"]
                ]
            ],
            [
                "name": "get_graph",
                "description": "Return the knowledge graph (nodes and wiki-link edges) across accessible unlocked notes, optionally scoped by tag.",
                "annotations": roAnnotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "tag": ["type": "string", "description": "Optional tag workspace scope."]
                    ]
                ]
            ],
            [
                "name": "list_todos",
                "description": "List Markdown task items (- [ ] / - [x]) with exact line numbers across accessible notes or within a specific note/tag.",
                "annotations": roAnnotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id_or_title": ["type": "string", "description": "Optional single note to inspect."],
                        "tag": ["type": "string", "description": "Optional tag filter."],
                        "status": ["type": "string", "enum": ["open", "done", "all"], "description": "Filter by task completion (default: open)."],
                        "limit": ["type": "integer", "description": "Max tasks to return (default: 100)."]
                    ]
                ]
            ],
            [
                "name": "list_properties",
                "description": "Query YAML frontmatter properties across accessible notes (optionally filtered by key or tag).",
                "annotations": roAnnotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "key": ["type": "string", "description": "Optional frontmatter property key filter (case-insensitive)."],
                        "tag": ["type": "string", "description": "Optional tag scope filter."],
                        "limit": ["type": "integer", "description": "Max rows to return (default: 100)."]
                    ]
                ]
            ],
            [
                "name": "list_templates",
                "description": "List accessible note templates (#template tag) with their titles, IDs, and fill-out structure.",
                "annotations": roAnnotations,
                "inputSchema": ["type": "object", "properties": [:]]
            ],
            [
                "name": "get_daily_note",
                "description": "Read today's daily note (or a specific date formatted as yyyy-MM-dd) without creating one.",
                "annotations": roAnnotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "date": ["type": "string", "description": "Optional date string (default: today using yyyy-MM-dd)."]
                    ]
                ]
            ],
            [
                "name": "list_attachments",
                "description": "List attachment metadata (filename, kind, mimeType, size, OCR/transcript availability) on an accessible note.",
                "annotations": roAnnotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id_or_title": ["type": "string", "description": "Note UUID, exact title, or alias."]
                    ],
                    "required": ["id_or_title"]
                ]
            ],
            [
                "name": "read_attachment_text",
                "description": "Read indexed OCR text, audio transcript, or UTF-8 text content from an attachment on an accessible note.",
                "annotations": roAnnotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id_or_title": ["type": "string", "description": "Note UUID, exact title, or alias."],
                        "filename": ["type": "string", "description": "Attachment filename."]
                    ],
                    "required": ["id_or_title", "filename"]
                ]
            ],
            [
                "name": "list_revisions",
                "description": "List version-history snapshots for an accessible note.",
                "annotations": roAnnotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id_or_title": ["type": "string", "description": "Note UUID, exact title, or alias."],
                        "limit": ["type": "integer", "description": "Max snapshots to return (default: 20)."]
                    ],
                    "required": ["id_or_title"]
                ]
            ]
        ]

        if options.allowWrites {
            tools.append(contentsOf: [
                [
                    "name": "create_note",
                    "description": "Create a new Markdown note, optionally instantiated from an accessible #template note.",
                    "annotations": writeAnnotations,
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "title": ["type": "string", "description": "Optional H1 title (prepended if body doesn't already start with # )."],
                            "body": ["type": "string", "description": "Markdown body content."],
                            "tags": ["type": "array", "items": ["type": "string"], "description": "Optional tags to attach."],
                            "pin": ["type": "boolean", "description": "Pin the newly created note."],
                            "template": ["type": "string", "description": "Optional ID or title of a #template note to seed content from."]
                        ],
                        "required": ["body"]
                    ]
                ],
                [
                    "name": "update_note",
                    "description": "Replace the full body of an accessible unlocked note (automatically snapshots a revision first; pass expected_revision to prevent clobbering concurrent edits).",
                    "annotations": writeAnnotations,
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "id_or_title": ["type": "string"],
                            "body": ["type": "string", "description": "Complete new Markdown body."],
                            "expected_revision": ["type": "integer", "description": "Optional revision from read_note(include_metadata: true) for optimistic concurrency."]
                        ],
                        "required": ["id_or_title", "body"]
                    ]
                ],
                [
                    "name": "patch_note",
                    "description": "Surgically edit part of an accessible unlocked note using either exact old_text -> new_text replacement OR 1-indexed start_line..end_line replacement. Automatically creates a revision snapshot first.",
                    "annotations": writeAnnotations,
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "id_or_title": ["type": "string"],
                            "old_text": ["type": "string", "description": "Exact existing substring to replace (must be unique unless replace_all is true)."],
                            "new_text": ["type": "string", "description": "Replacement Markdown text."],
                            "replace_all": ["type": "boolean", "description": "Replace all occurrences of old_text (default: false)."],
                            "start_line": ["type": "integer", "description": "1-indexed inclusive start line to replace (alternative to old_text)."],
                            "end_line": ["type": "integer", "description": "1-indexed inclusive end line to replace (defaults to start_line)."],
                            "expected_revision": ["type": "integer", "description": "Optional optimistic concurrency revision check."]
                        ],
                        "required": ["id_or_title", "new_text"]
                    ]
                ],
                [
                    "name": "append_to_note",
                    "description": "Append or prepend Markdown text to an existing unlocked note (optionally under a specific heading section). Automatically snapshots a revision first.",
                    "annotations": writeAnnotations,
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "id_or_title": ["type": "string"],
                            "text": ["type": "string"],
                            "position": ["type": "string", "enum": ["append", "prepend"], "description": "Where to insert text (default: append)."],
                            "heading": ["type": "string", "description": "Optional heading title to insert under."]
                        ],
                        "required": ["id_or_title", "text"]
                    ]
                ],
                [
                    "name": "open_or_create_daily_note",
                    "description": "Fetch today's (or specified date's) daily note, creating it if missing, and optionally append text.",
                    "annotations": writeAnnotations,
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "date": ["type": "string", "description": "Optional date title (default: today yyyy-MM-dd)."],
                            "append_text": ["type": "string", "description": "Optional Markdown chunk to append to the daily note."]
                        ]
                    ]
                ],
                [
                    "name": "toggle_todo",
                    "description": "Toggle or set a Markdown task checkbox (- [ ] / - [x]) in an accessible note by 1-indexed line_number or matching task_text. Snapshots a revision first.",
                    "annotations": writeAnnotations,
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "id_or_title": ["type": "string"],
                            "line_number": ["type": "integer", "description": "1-indexed line number of the task item."],
                            "task_text": ["type": "string", "description": "Case-insensitive substring matching the task text (used when line_number is omitted)."],
                            "completed": ["type": "boolean", "description": "Explicit target state (omit to toggle)."]
                        ],
                        "required": ["id_or_title"]
                    ]
                ],
                [
                    "name": "set_property",
                    "description": "Surgically set or add a YAML frontmatter property on an accessible note without re-serializing untouched YAML comments or formatting.",
                    "annotations": writeAnnotations,
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "id_or_title": ["type": "string"],
                            "key": ["type": "string"],
                            "value": ["type": "string"]
                        ],
                        "required": ["id_or_title", "key", "value"]
                    ]
                ],
                [
                    "name": "remove_property",
                    "description": "Remove a YAML frontmatter property key from an accessible note cleanly.",
                    "annotations": writeAnnotations,
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "id_or_title": ["type": "string"],
                            "key": ["type": "string"]
                        ],
                        "required": ["id_or_title", "key"]
                    ]
                ],
                [
                    "name": "add_tag",
                    "description": "Add a tag to an accessible unlocked note.",
                    "annotations": writeAnnotations,
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "id_or_title": ["type": "string"],
                            "tag": ["type": "string"]
                        ],
                        "required": ["id_or_title", "tag"]
                    ]
                ],
                [
                    "name": "remove_tag",
                    "description": "Remove a tag from an accessible unlocked note (respecting --only-tags scoping).",
                    "annotations": writeAnnotations,
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "id_or_title": ["type": "string"],
                            "tag": ["type": "string"]
                        ],
                        "required": ["id_or_title", "tag"]
                    ]
                ],
                [
                    "name": "set_note_state",
                    "description": "Pin/unpin, archive/unarchive, or move an accessible note to Trash (never permanently deletes).",
                    "annotations": destructiveAnnotations,
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "id_or_title": ["type": "string"],
                            "pinned": ["type": "boolean"],
                            "archived": ["type": "boolean"],
                            "trashed": ["type": "boolean"]
                        ],
                        "required": ["id_or_title"]
                    ]
                ]
            ])
        }

        return tools
    }

    // MARK: - Resources & Prompts

    private func buildStaticResources() -> [[String: Any]] {
        [
            [
                "uri": "engram://library/summary",
                "name": "Library Summary",
                "description": "Accessible note counts, top tags, and recent note titles.",
                "mimeType": "application/json"
            ],
            [
                "uri": "engram://tags",
                "name": "Tags",
                "description": "All accessible tags with note counts.",
                "mimeType": "application/json"
            ],
            [
                "uri": "engram://daily/today",
                "name": "Today's Daily Note",
                "description": "Markdown content of today's daily note if present.",
                "mimeType": "text/markdown"
            ],
            [
                "uri": "engram://templates",
                "name": "Note Templates",
                "description": "Accessible #template notes available for structured drafting.",
                "mimeType": "application/json"
            ],
            [
                "uri": "engram://todos/open",
                "name": "Open Todos",
                "description": "All open Markdown checkboxes across accessible notes.",
                "mimeType": "application/json"
            ],
            [
                "uri": "skill://engram/SKILL.md",
                "name": "Engram Agent Skill Guide",
                "description": "Best practices for searching, reading line anchors, patching safely, using templates, and navigating wiki-links in Engram.",
                "mimeType": "text/markdown"
            ]
        ]
    }

    private func buildResourceTemplates() -> [[String: Any]] {
        [
            [
                "uriTemplate": "engram://note/{id}",
                "name": "Engram Note",
                "description": "Read an unlocked note by UUID (supports optional #Lstart-Lend line anchors).",
                "mimeType": "text/markdown"
            ],
            [
                "uriTemplate": "engram://tag/{path}",
                "name": "Notes by Tag",
                "description": "List accessible notes under a tag prefix.",
                "mimeType": "application/json"
            ]
        ]
    }

    private func readResource(uri: String) async -> ([[String: Any]], String?) {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed == "skill://engram/SKILL.md" {
                return ([[
                    "uri": trimmed,
                    "mimeType": "text/markdown",
                    "text": Self.agentSkillMarkdown
                ]], nil)
            }

            if trimmed == "engram://library/summary" {
                let notes = try await accessibleSummaries(section: .notes)
                let archived = try await accessibleSummaries(section: .archive)
                let tags = computeVisibleTags(from: notes)
                let recent = notes.prefix(15).map {
                    ["id": $0.id, "title": $0.displayTitle, "tags": $0.tags, "uri": "engram://note/\($0.id)"] as [String: Any]
                }
                let payload: [String: Any] = [
                    "activeNotes": notes.count,
                    "archivedNotes": archived.count,
                    "tagCount": tags.count,
                    "writesEnabled": options.allowWrites,
                    "topTags": Array(tags.prefix(20)),
                    "recentNotes": recent
                ]
                return ([["uri": trimmed, "mimeType": "application/json", "text": encodeJSON(payload)]], nil)
            }

            if trimmed == "engram://tags" {
                let notes = try await accessibleSummaries(section: .notes)
                let payload = computeVisibleTags(from: notes)
                return ([["uri": trimmed, "mimeType": "application/json", "text": encodeJSON(payload)]], nil)
            }

            if trimmed == "engram://templates" {
                let templates = try await accessibleSummaries(section: .tag("template"))
                let payload = templates.map {
                    ["id": $0.id, "title": $0.displayTitle, "snippet": $0.snippet, "uri": "engram://note/\($0.id)"] as [String: Any]
                }
                return ([["uri": trimmed, "mimeType": "application/json", "text": encodeJSON(payload)]], nil)
            }

            if trimmed == "engram://todos/open" {
                let tasks = try await collectTodos(noteKey: nil, tagFilter: nil, status: "open", limit: 100)
                return ([["uri": trimmed, "mimeType": "application/json", "text": encodeJSON(tasks)]], nil)
            }

            if trimmed == "engram://daily/today" {
                let title = formattedDailyTitle(for: nil)
                guard let note = try await resolveNote(title, allowArchived: false), isNoteAccessible(note) else {
                    return ([["uri": trimmed, "mimeType": "text/markdown", "text": "No daily note exists yet for \(title)."]], nil)
                }
                return ([["uri": "engram://note/\(note.id)", "mimeType": "text/markdown", "text": note.body]], nil)
            }

            if trimmed.lowercased().hasPrefix("engram://note/") || trimmed.lowercased().hasPrefix("engram://notes/") {
                let ref = MCPNoteReference.parse(trimmed)
                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ([], "Note not found or not accessible.")
                }
                let content = sliceLines(of: note.body, startLine: ref.startLine, endLine: ref.endLine, withLineNumbers: false)
                return ([["uri": trimmed, "mimeType": "text/markdown", "text": content]], nil)
            }

            if trimmed.lowercased().hasPrefix("engram://tag/") {
                let rawTag = String(trimmed.dropFirst("engram://tag/".count))
                let decodedTag = (rawTag.removingPercentEncoding ?? rawTag)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
                guard !decodedTag.isEmpty, isTagAllowed(decodedTag) else {
                    return ([], "Tag not accessible.")
                }
                let notes = try await accessibleSummaries(section: .tag(decodedTag))
                let payload = notes.map { summaryPayload($0) }
                return ([["uri": trimmed, "mimeType": "application/json", "text": encodeJSON(payload)]], nil)
            }

            return ([], "Unknown resource URI: \(trimmed)")
        } catch {
            return ([], error.localizedDescription)
        }
    }

    private func buildPromptDefinitions() -> [[String: Any]] {
        [
            [
                "name": "summarize_tag",
                "description": "Synthesize key points, decisions, and open todos across all notes under a tag.",
                "arguments": [
                    ["name": "tag", "description": "Tag name (without #)", "required": true]
                ]
            ],
            [
                "name": "daily_briefing",
                "description": "Review today's daily note and open todos to create a focused action plan.",
                "arguments": []
            ],
            [
                "name": "draft_from_template",
                "description": "Draft a new note matching the structure of an existing #template note.",
                "arguments": [
                    ["name": "template", "description": "Template title or ID", "required": true],
                    ["name": "topic", "description": "Topic or title for the new note", "required": true]
                ]
            ],
            [
                "name": "find_connections",
                "description": "Inspect backlinks, unlinked mentions, and related notes for a given note.",
                "arguments": [
                    ["name": "note", "description": "Note ID or title", "required": true]
                ]
            ]
        ]
    }

    private func buildPromptMessages(name: String, args: [String: String]) -> [String: Any]? {
        switch name {
        case "summarize_tag":
            let tag = args["tag"] ?? ""
            return [
                "description": "Summarize notes under #\(tag)",
                "messages": [[
                    "role": "user",
                    "content": [
                        "type": "text",
                        "text": "Use `list_notes` with tag \"\(tag)\" and `read_note` to review all relevant notes under #\(tag). Produce a concise executive summary grouped by theme, highlighting key decisions, open questions, and unresolved `- [ ]` tasks with note links (`[[Title]]`)."
                    ]
                ]]
            ]
        case "daily_briefing":
            return [
                "description": "Daily briefing from today's note and open todos",
                "messages": [[
                    "role": "user",
                    "content": [
                        "type": "text",
                        "text": "Call `get_daily_note` and `list_todos` (status: \"open\"). Summarize what is already captured for today and propose a prioritized top-5 checklist for the day."
                    ]
                ]]
            ]
        case "draft_from_template":
            let template = args["template"] ?? ""
            let topic = args["topic"] ?? ""
            return [
                "description": "Draft a note from template \(template)",
                "messages": [[
                    "role": "user",
                    "content": [
                        "type": "text",
                        "text": "First call `read_note` on template \"\(template)\" to study its headings, properties, and tone. Then draft a structured note for \"\(topic)\" matching that template (and create it via `create_note` with `template` if writes are enabled)."
                    ]
                ]]
            ]
        case "find_connections":
            let note = args["note"] ?? ""
            return [
                "description": "Analyze knowledge graph connections for \(note)",
                "messages": [[
                    "role": "user",
                    "content": [
                        "type": "text",
                        "text": "Call `read_note` and `get_backlinks` on \"\(note)\", then search related keywords with `search_notes`. Report existing backlinks, unlinked mentions that could become `[[wiki-links]]`, and conceptually related notes."
                    ]
                ]]
            ]
        default:
            return nil
        }
    }

    // MARK: - Tool Execution

    private struct ToolOutcome {
        var text: String
        var isError: Bool
        var isWrite: Bool = false
        var noteID: String? = nil
        var noteTitle: String? = nil
    }

    private func executeTool(name: String, args: [String: Any]) async -> ToolOutcome {
        do {
            switch name {
            case "search_notes":
                let qStr = args["query"] as? String ?? ""
                let sectionStr = (args["section"] as? String ?? "notes").lowercased()
                let section: LibrarySection = (sectionStr == "archive") ? .archive : .notes
                let sort = parseSortOrder(args["sort"] as? String)
                let limit = max(1, min(intArg("limit", in: args) ?? 30, 100))
                let query = qStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : SearchQuery.parse(qStr)
                let summaries = try await engine.reader.listNotes(section: section, searchQuery: query, sortOrder: sort)
                let allowed = summaries.filter { !$0.locked && isTagSetAllowed($0.tags) }
                let payload = allowed.prefix(limit).map { summaryPayload($0) }
                return ToolOutcome(text: encodeJSON(payload), isError: false)

            case "list_notes":
                let sectionStr = (args["section"] as? String ?? "notes").lowercased()
                let tagArg = (args["tag"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
                let sort = parseSortOrder(args["sort"] as? String)
                let limit = max(1, min(intArg("limit", in: args) ?? 30, 100))
                let offset = max(0, intArg("offset", in: args) ?? 0)

                let section: LibrarySection
                if let tagArg, !tagArg.isEmpty {
                    guard isTagAllowed(tagArg) else {
                        return ToolOutcome(text: "Tag #\(tagArg) is outside allowed scope.", isError: true)
                    }
                    section = .tag(tagArg)
                } else {
                    switch sectionStr {
                    case "archive": section = .archive
                    case "pinned": section = .notes
                    case "todos": section = .todo
                    case "untagged": section = .untagged
                    case "today": section = .today
                    default: section = .notes
                    }
                }

                var summaries = try await engine.reader.listNotes(section: section, sortOrder: sort)
                if sectionStr == "pinned" {
                    summaries = summaries.filter { $0.pinned || $0.pinnedInScope }
                }
                let allowed = summaries.filter { !$0.locked && isTagSetAllowed($0.tags) }
                let slice = allowed.dropFirst(offset).prefix(limit)
                let payload: [String: Any] = [
                    "total": allowed.count,
                    "offset": offset,
                    "notes": slice.map { summaryPayload($0) }
                ]
                return ToolOutcome(text: encodeJSON(payload), isError: false)

            case "read_note":
                let rawKey = args["id_or_title"] as? String ?? ""
                let ref = MCPNoteReference.parse(rawKey)
                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true)
                }
                let startLine = intArg("start_line", in: args) ?? ref.startLine
                let endLine = intArg("end_line", in: args) ?? ref.endLine
                let withLineNumbers = (args["with_line_numbers"] as? Bool) ?? false
                let includeMetadata = (args["include_metadata"] as? Bool) ?? false

                let content = sliceLines(of: note.body, startLine: startLine, endLine: endLine, withLineNumbers: withLineNumbers)
                if includeMetadata {
                    let rev = (try? await engine.reader.fetchNoteRevision(id: note.id)) ?? 1
                    let parsed = MarkdownParser().parse(note.body)
                    let atts = (try? await engine.reader.listAttachments(noteID: note.id)) ?? []
                    let totalLines = note.body.components(separatedBy: "\n").count
                    let meta: [String: Any] = [
                        "id": note.id,
                        "uri": "engram://note/\(note.id)",
                        "title": note.displayTitle,
                        "revision": rev,
                        "createdAt": note.createdAt,
                        "modifiedAt": note.modifiedAt,
                        "pinned": note.pinned,
                        "archived": note.archived,
                        "readOnly": note.readOnly,
                        "tags": note.tags,
                        "aliases": parsed.aliases,
                        "properties": parsed.properties.map { ["key": $0.key, "type": $0.valueType.rawValue, "value": $0.valueText] as [String: Any] },
                        "headings": outlineEntries(for: note.body),
                        "attachments": atts.map { ["filename": $0.filename, "kind": $0.kind.rawValue, "mimeType": $0.mimeType, "size": $0.size] as [String: Any] },
                        "totalLines": totalLines,
                        "startLine": startLine ?? 1,
                        "endLine": endLine ?? totalLines,
                        "content": content
                    ]
                    return ToolOutcome(text: encodeJSON(meta), isError: false, noteID: note.id, noteTitle: note.displayTitle)
                }

                // Avoid duplicating `# Title` when the note body already begins with an H1 or frontmatter
                let output: String
                if withLineNumbers || startLine != nil || endLine != nil || note.body.hasPrefix("# ") || note.body.hasPrefix("---\n") || note.body.hasPrefix("---\r\n") {
                    output = content
                } else {
                    output = "# \(note.displayTitle)\n\n\(content)"
                }
                return ToolOutcome(text: output, isError: false, noteID: note.id, noteTitle: note.displayTitle)

            case "list_tags":
                let prefix = (args["prefix"] as? String)?
                    .lowercased()
                    .trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
                let summaries = try await accessibleSummaries(section: .notes)
                var tags = computeVisibleTags(from: summaries)
                if let prefix, !prefix.isEmpty {
                    tags = tags.filter {
                        guard let p = ($0["path"] as? String)?.lowercased() else { return false }
                        return p == prefix || p.hasPrefix(prefix + "/")
                    }
                }
                return ToolOutcome(text: encodeJSON(tags), isError: false)

            case "get_note_outline":
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true)
                }
                let payload: [String: Any] = [
                    "id": note.id,
                    "title": note.displayTitle,
                    "headings": outlineEntries(for: note.body)
                ]
                return ToolOutcome(text: encodeJSON(payload), isError: false, noteID: note.id, noteTitle: note.displayTitle)

            case "get_backlinks":
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true)
                }
                let (linked, unlinked) = try await engine.reader.backlinksAndMentions(forNoteID: note.id, title: note.title)
                let visibleIDs = Set((try await accessibleSummaries(section: .notes)).map(\.id))
                    .union(Set((try await accessibleSummaries(section: .archive)).map(\.id)))

                let filteredLinked = linked.filter { visibleIDs.contains($0.noteID) }.map {
                    ["noteId": $0.noteID, "title": $0.noteTitle, "line": $0.lineNumber, "excerpt": $0.contextLine, "uri": "engram://note/\($0.noteID)#L\($0.lineNumber)"] as [String: Any]
                }
                let filteredUnlinked = unlinked.filter { visibleIDs.contains($0.noteID) }.map {
                    ["noteId": $0.noteID, "title": $0.noteTitle, "line": $0.lineNumber, "excerpt": $0.contextLine, "uri": "engram://note/\($0.noteID)#L\($0.lineNumber)"] as [String: Any]
                }

                // Also resolve outgoing wiki-links from this note
                let parsed = MarkdownParser().parse(note.body)
                var outgoing: [[String: Any]] = []
                var seenOut = Set<String>()
                for span in parsed.spans {
                    if case let .wikiLink(target, heading, alias) = span.kind,
                       let target, !target.isEmpty,
                       seenOut.insert("\(target.lowercased())#\(heading?.lowercased() ?? "")").inserted {
                        var item: [String: Any] = ["target": target]
                        if let heading { item["heading"] = heading }
                        if let alias { item["alias"] = alias }
                        if let resolved = try? await engine.reader.fetchNoteByTitleOrAlias(target),
                           isNoteAccessible(resolved) {
                            item["noteId"] = resolved.id
                            item["uri"] = "engram://note/\(resolved.id)"
                        }
                        outgoing.append(item)
                    }
                }

                let payload: [String: Any] = [
                    "id": note.id,
                    "title": note.displayTitle,
                    "backlinks": filteredLinked,
                    "unlinkedMentions": filteredUnlinked,
                    "outgoingLinks": outgoing
                ]
                return ToolOutcome(text: encodeJSON(payload), isError: false, noteID: note.id, noteTitle: note.displayTitle)

            case "get_graph":
                let tagArg = (args["tag"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
                if let tagArg, !tagArg.isEmpty, !isTagAllowed(tagArg) {
                    return ToolOutcome(text: "Tag #\(tagArg) is outside allowed scope.", isError: true)
                }
                let rawGraph = try await engine.reader.listAllLinksForGraph(workspaceTag: tagArg?.isEmpty == true ? nil : tagArg)
                let allowedNodes = rawGraph.nodes.filter { isTagSetAllowed($0.tags) }
                let allowedIDs = Set(allowedNodes.map(\.id))
                let allowedEdges = rawGraph.edges.filter { allowedIDs.contains($0.sourceID) && allowedIDs.contains($0.targetID) }
                let payload: [String: Any] = [
                    "nodes": allowedNodes.map { ["id": $0.id, "title": $0.title, "tags": $0.tags] as [String: Any] },
                    "edges": allowedEdges.map { ["source": $0.sourceID, "target": $0.targetID] as [String: Any] }
                ]
                return ToolOutcome(text: encodeJSON(payload), isError: false)

            case "list_todos":
                let noteKey = args["id_or_title"] as? String
                let tagFilter = (args["tag"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
                if let tagFilter, !tagFilter.isEmpty, !isTagAllowed(tagFilter) {
                    return ToolOutcome(text: "Tag #\(tagFilter) is outside allowed scope.", isError: true)
                }
                let status = (args["status"] as? String ?? "open").lowercased()
                let limit = max(1, min(intArg("limit", in: args) ?? 100, 500))
                let tasks = try await collectTodos(noteKey: noteKey, tagFilter: tagFilter, status: status, limit: limit)
                return ToolOutcome(text: encodeJSON(tasks), isError: false)

            case "list_properties":
                let keyFilter = (args["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let tagFilter = (args["tag"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
                if let tagFilter, !tagFilter.isEmpty, !isTagAllowed(tagFilter) {
                    return ToolOutcome(text: "Tag #\(tagFilter) is outside allowed scope.", isError: true)
                }
                let limit = max(1, min(intArg("limit", in: args) ?? 100, 300))
                let section: LibrarySection = (tagFilter?.isEmpty == false) ? .tag(tagFilter!) : .notes
                let rows = try await engine.reader.listPropertyRows(section: section)
                var out: [[String: Any]] = []
                for row in rows {
                    guard !row.locked, isTagSetAllowed(row.tags) else { continue }
                    let matchingProps: [String: String]
                    if let keyFilter, !keyFilter.isEmpty {
                        matchingProps = row.properties.filter { $0.key.lowercased() == keyFilter }
                        if matchingProps.isEmpty { continue }
                    } else {
                        matchingProps = row.properties
                        if matchingProps.isEmpty { continue }
                    }
                    out.append([
                        "id": row.id,
                        "title": row.title.isEmpty ? "Untitled" : row.title,
                        "tags": row.tags,
                        "properties": matchingProps,
                        "uri": "engram://note/\(row.id)"
                    ])
                    if out.count >= limit { break }
                }
                return ToolOutcome(text: encodeJSON(out), isError: false)

            case "list_templates":
                let templates = try await accessibleSummaries(section: .tag("template"))
                var payload: [[String: Any]] = []
                for summary in templates {
                    let body = (try? await engine.reader.fetchNote(id: summary.id))?.body ?? ""
                    payload.append([
                        "id": summary.id,
                        "title": summary.displayTitle,
                        "uri": "engram://note/\(summary.id)",
                        "headings": outlineEntries(for: body),
                        "snippet": summary.snippet
                    ])
                }
                return ToolOutcome(text: encodeJSON(payload), isError: false)

            case "get_daily_note":
                let title = formattedDailyTitle(for: args["date"] as? String)
                guard let note = try await resolveNote(title, allowArchived: false), isNoteAccessible(note) else {
                    return ToolOutcome(text: encodeJSON(["exists": false, "title": title]), isError: false)
                }
                let rev = (try? await engine.reader.fetchNoteRevision(id: note.id)) ?? 1
                let payload: [String: Any] = [
                    "exists": true,
                    "id": note.id,
                    "uri": "engram://note/\(note.id)",
                    "title": note.displayTitle,
                    "revision": rev,
                    "tags": note.tags,
                    "content": note.body
                ]
                return ToolOutcome(text: encodeJSON(payload), isError: false, noteID: note.id, noteTitle: note.displayTitle)

            case "list_attachments":
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true)
                }
                let atts = try await engine.reader.listAttachments(noteID: note.id)
                var out: [[String: Any]] = []
                for att in atts {
                    let hasOCR = ((try? await engine.reader.fetchBlobOCRText(blobHash: att.blobHash))?.isEmpty == false)
                    let hasTranscript = ((try? await engine.reader.fetchBlobTranscript(blobHash: att.blobHash))?.isEmpty == false)
                    out.append([
                        "id": att.id,
                        "filename": att.filename,
                        "kind": att.kind.rawValue,
                        "mimeType": att.mimeType,
                        "size": att.size,
                        "hasOCRText": hasOCR,
                        "hasTranscript": hasTranscript
                    ])
                }
                return ToolOutcome(text: encodeJSON(out), isError: false, noteID: note.id, noteTitle: note.displayTitle)

            case "read_attachment_text":
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                let filename = (args["filename"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true)
                }
                let atts = try await engine.reader.listAttachments(noteID: note.id)
                guard let att = atts.first(where: { $0.filename.caseInsensitiveCompare(filename) == .orderedSame }) else {
                    return ToolOutcome(text: "Attachment not found: \(filename)", isError: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                if let ocr = try await engine.reader.fetchBlobOCRText(blobHash: att.blobHash), !ocr.isEmpty {
                    return ToolOutcome(text: ocr, isError: false, noteID: note.id, noteTitle: note.displayTitle)
                }
                if let transcript = try await engine.reader.fetchBlobTranscript(blobHash: att.blobHash), !transcript.isEmpty {
                    return ToolOutcome(text: transcript, isError: false, noteID: note.id, noteTitle: note.displayTitle)
                }
                let textMimes = ["text/", "application/json", "application/xml", "application/yaml"]
                if textMimes.contains(where: { att.mimeType.lowercased().hasPrefix($0) }),
                   att.size <= 512_000,
                   let data = try? engine.blobStore.read(hash: att.blobHash),
                   let utf8 = String(validating: data, as: UTF8.self) {
                    return ToolOutcome(text: utf8, isError: false, noteID: note.id, noteTitle: note.displayTitle)
                }
                return ToolOutcome(text: "No extracted text, transcript, or UTF-8 text available for \(att.filename).", isError: true, noteID: note.id, noteTitle: note.displayTitle)

            case "list_revisions":
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                let limit = max(1, min(intArg("limit", in: args) ?? 20, 50))
                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true)
                }
                let revisions = try await engine.reader.listRevisions(noteID: note.id)
                let payload = revisions.prefix(limit).filter { !$0.locked }.map {
                    ["id": $0.id, "title": $0.title, "createdAt": $0.createdAt] as [String: Any]
                }
                return ToolOutcome(text: encodeJSON(payload), isError: false, noteID: note.id, noteTitle: note.displayTitle)

            // MARK: Write Tools (Require --allow-writes)

            case "create_note":
                guard options.allowWrites else {
                    return ToolOutcome(text: "Writes are disabled. Start MCP server with --allow-writes.", isError: true, isWrite: true)
                }
                let title = args["title"] as? String
                var body = args["body"] as? String ?? ""
                let tags = (args["tags"] as? [String]) ?? []
                let pin = (args["pin"] as? Bool) ?? false
                let templateKey = (args["template"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

                if let templateKey, !templateKey.isEmpty {
                    guard let tpl = try await resolveNote(templateKey, allowArchived: false), isNoteAccessible(tpl) else {
                        return ToolOutcome(text: "Template not found or not accessible: \(templateKey)", isError: true, isWrite: true)
                    }
                    let expanded = expandTemplate(tpl.body, title: title, dateString: formattedDailyTitle(for: nil))
                    let cleanedTemplate = stripTemplateTag(from: expanded)
                    if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        body = cleanedTemplate
                    } else {
                        body = cleanedTemplate.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + body
                    }
                    body = FrontMatterParser.setProperty(key: "template", value: tpl.displayTitle, in: body)
                } else if let title, !title.isEmpty, !body.hasPrefix("# "), !body.hasPrefix("---\n") {
                    body = "# \(title)\n\n" + body
                }

                for tag in tags {
                    guard isTagAllowed(tag) else {
                        return ToolOutcome(text: "Tag #\(tag) is outside allowed scope.", isError: true, isWrite: true)
                    }
                    let markup = tag.contains(" ") ? "#\(tag)#" : "#\(tag)"
                    if !body.localizedCaseInsensitiveContains(markup) {
                        body += "\n\n\(markup)"
                    }
                }
                let parsed = MarkdownParser().parse(body)
                guard isTagSetAllowed(parsed.tags) else {
                    return ToolOutcome(text: "Created note tags do not satisfy --only-tags / --exclude-tags policy.", isError: true, isWrite: true)
                }
                let created = try await engine.writer.createNote(body: body, pinned: pin)
                let rev = (try? await engine.reader.fetchNoteRevision(id: created.id)) ?? 1
                return ToolOutcome(
                    text: encodeJSON(["id": created.id, "uri": "engram://note/\(created.id)", "title": created.displayTitle, "revision": rev]),
                    isError: false,
                    isWrite: true,
                    noteID: created.id,
                    noteTitle: created.displayTitle
                )

            case "update_note":
                guard options.allowWrites else {
                    return ToolOutcome(text: "Writes are disabled. Start MCP server with --allow-writes.", isError: true, isWrite: true)
                }
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                let newBody = args["body"] as? String ?? ""
                let expectedRev = int64Arg("expected_revision", in: args)
                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true, isWrite: true)
                }
                if note.readOnly {
                    return ToolOutcome(text: "Note is marked read-only.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                if let err = try await checkRevision(noteID: note.id, expected: expectedRev) {
                    return ToolOutcome(text: err, isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                let parsed = MarkdownParser().parse(newBody)
                guard isTagSetAllowed(parsed.tags) else {
                    return ToolOutcome(text: "Updated note tags do not satisfy --only-tags / --exclude-tags policy.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                _ = try? await engine.writer.createRevisionSnapshot(noteID: note.id)
                guard let updated = try await engine.writer.updateNoteBody(id: note.id, body: newBody) else {
                    return ToolOutcome(text: "Update rejected due to concurrent modification.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                let nextRev = (try? await engine.reader.fetchNoteRevision(id: note.id)) ?? 1
                return ToolOutcome(
                    text: encodeJSON(["id": updated.note.id, "title": updated.note.displayTitle, "revision": nextRev]),
                    isError: false,
                    isWrite: true,
                    noteID: updated.note.id,
                    noteTitle: updated.note.displayTitle
                )

            case "patch_note":
                guard options.allowWrites else {
                    return ToolOutcome(text: "Writes are disabled. Start MCP server with --allow-writes.", isError: true, isWrite: true)
                }
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                let newText = args["new_text"] as? String ?? ""
                let oldText = args["old_text"] as? String
                let replaceAll = (args["replace_all"] as? Bool) ?? false
                let startLine = intArg("start_line", in: args) ?? ref.startLine
                let endLine = intArg("end_line", in: args) ?? ref.endLine ?? startLine
                let expectedRev = int64Arg("expected_revision", in: args)

                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true, isWrite: true)
                }
                if note.readOnly {
                    return ToolOutcome(text: "Note is marked read-only.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                if let err = try await checkRevision(noteID: note.id, expected: expectedRev) {
                    return ToolOutcome(text: err, isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }

                let patchedBody: String
                if let oldText, !oldText.isEmpty {
                    let occurrences = countOccurrences(of: oldText, in: note.body)
                    if occurrences == 0 {
                        return ToolOutcome(text: "old_text not found in note \"\(note.displayTitle)\".", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                    }
                    if occurrences > 1 && !replaceAll {
                        return ToolOutcome(text: "old_text matched \(occurrences) times in \"\(note.displayTitle)\". Provide more surrounding context or set replace_all: true.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                    }
                    patchedBody = note.body.replacingOccurrences(of: oldText, with: newText)
                } else if let s = startLine, let e = endLine {
                    var lines = note.body.components(separatedBy: "\n")
                    guard s >= 1, e >= s, s <= lines.count else {
                        return ToolOutcome(text: "Line range L\(s)-L\(e) out of bounds (note has \(lines.count) lines).", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                    }
                    let clampedEnd = min(e, lines.count)
                    let replacementLines = newText.isEmpty ? [] : newText.components(separatedBy: "\n")
                    lines.replaceSubrange((s - 1)..<clampedEnd, with: replacementLines)
                    patchedBody = lines.joined(separator: "\n")
                } else {
                    return ToolOutcome(text: "Provide either old_text or start_line/end_line for patch_note.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }

                let parsed = MarkdownParser().parse(patchedBody)
                guard isTagSetAllowed(parsed.tags) else {
                    return ToolOutcome(text: "Patched note tags do not satisfy --only-tags / --exclude-tags policy.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                _ = try? await engine.writer.createRevisionSnapshot(noteID: note.id)
                _ = try await engine.writer.updateNoteBody(id: note.id, body: patchedBody)
                let nextRev = (try? await engine.reader.fetchNoteRevision(id: note.id)) ?? 1
                return ToolOutcome(
                    text: encodeJSON(["id": note.id, "title": parsed.title.isEmpty ? "Untitled" : parsed.title, "revision": nextRev]),
                    isError: false,
                    isWrite: true,
                    noteID: note.id,
                    noteTitle: parsed.title.isEmpty ? note.displayTitle : parsed.title
                )

            case "append_to_note":
                guard options.allowWrites else {
                    return ToolOutcome(text: "Writes are disabled.", isError: true, isWrite: true)
                }
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                let text = args["text"] as? String ?? ""
                let position = (args["position"] as? String ?? "append").lowercased()
                let heading = (args["heading"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true, isWrite: true)
                }
                if note.readOnly {
                    return ToolOutcome(text: "Note is marked read-only.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }

                let newBody: String
                if let heading, !heading.isEmpty {
                    guard let inserted = insertUnderHeading(text, heading: heading, in: note.body, prepend: position == "prepend") else {
                        return ToolOutcome(text: "Heading not found: \(heading)", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                    }
                    newBody = inserted
                } else if position == "prepend" {
                    newBody = text + "\n" + note.body
                } else {
                    newBody = note.body + "\n" + text
                }

                let parsed = MarkdownParser().parse(newBody)
                guard isTagSetAllowed(parsed.tags) else {
                    return ToolOutcome(text: "Appended text introduces tags outside --only-tags / --exclude-tags policy.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                _ = try? await engine.writer.createRevisionSnapshot(noteID: note.id)
                _ = try await engine.writer.updateNoteBody(id: note.id, body: newBody)
                return ToolOutcome(
                    text: "Appended to \(note.displayTitle)",
                    isError: false,
                    isWrite: true,
                    noteID: note.id,
                    noteTitle: note.displayTitle
                )

            case "open_or_create_daily_note":
                guard options.allowWrites else {
                    return ToolOutcome(text: "Writes are disabled. Start MCP server with --allow-writes.", isError: true, isWrite: true)
                }
                let title = formattedDailyTitle(for: args["date"] as? String)
                let appendText = (args["append_text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let dailyTag = options.dailyNoteTag.isEmpty ? "daily" : options.dailyNoteTag
                guard isTagAllowed(dailyTag) else {
                    return ToolOutcome(text: "Daily note tag #\(dailyTag) is outside allowed scope.", isError: true, isWrite: true)
                }

                var note: Note
                var created = false
                if let existing = try await resolveNote(title, allowArchived: false) {
                    guard isNoteAccessible(existing), !existing.readOnly else {
                        return ToolOutcome(text: "Daily note is locked, read-only, or outside allowed tag scope.", isError: true, isWrite: true)
                    }
                    note = existing
                } else {
                    let initialBody = "# \(title)\n\n#\(dailyTag)\n"
                    let parsed = MarkdownParser().parse(initialBody)
                    guard isTagSetAllowed(parsed.tags) else {
                        return ToolOutcome(text: "Daily note tags do not satisfy --only-tags / --exclude-tags policy.", isError: true, isWrite: true)
                    }
                    note = try await engine.writer.createNote(body: initialBody)
                    created = true
                }

                if let appendText, !appendText.isEmpty {
                    let updatedBody = note.body.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + appendText + "\n"
                    let parsed = MarkdownParser().parse(updatedBody)
                    guard isTagSetAllowed(parsed.tags) else {
                        return ToolOutcome(text: "Appended text introduces tags outside allowed scope.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                    }
                    if !created {
                        _ = try? await engine.writer.createRevisionSnapshot(noteID: note.id)
                    }
                    if let res = try await engine.writer.updateNoteBody(id: note.id, body: updatedBody) {
                        note = res.note
                    }
                }
                let rev = (try? await engine.reader.fetchNoteRevision(id: note.id)) ?? 1
                return ToolOutcome(
                    text: encodeJSON(["id": note.id, "uri": "engram://note/\(note.id)", "title": note.displayTitle, "created": created, "revision": rev]),
                    isError: false,
                    isWrite: true,
                    noteID: note.id,
                    noteTitle: note.displayTitle
                )

            case "toggle_todo":
                guard options.allowWrites else {
                    return ToolOutcome(text: "Writes are disabled. Start MCP server with --allow-writes.", isError: true, isWrite: true)
                }
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                let lineNum = intArg("line_number", in: args) ?? ref.startLine
                let taskText = (args["task_text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let explicitCompleted = args["completed"] as? Bool

                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true, isWrite: true)
                }
                if note.readOnly {
                    return ToolOutcome(text: "Note is marked read-only.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }

                var lines = note.body.components(separatedBy: "\n")
                var targetIdx: Int? = nil
                if let lineNum {
                    let idx = lineNum - 1
                    guard idx >= 0 && idx < lines.count, parseTaskLine(lines[idx]) != nil else {
                        return ToolOutcome(text: "Line \(lineNum) is not a Markdown task item.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                    }
                    targetIdx = idx
                } else if let taskText, !taskText.isEmpty {
                    targetIdx = lines.indices.first { idx in
                        guard let parsed = parseTaskLine(lines[idx]) else { return false }
                        return parsed.text.localizedCaseInsensitiveContains(taskText)
                    }
                }
                guard let idx = targetIdx, let parsedTask = parseTaskLine(lines[idx]) else {
                    return ToolOutcome(text: "No matching task item found in \"\(note.displayTitle)\".", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }

                let nextDone = explicitCompleted ?? !parsedTask.done
                lines[idx] = parsedTask.prefix + (nextDone ? "[x] " : "[ ] ") + parsedTask.text
                let updatedBody = lines.joined(separator: "\n")
                _ = try? await engine.writer.createRevisionSnapshot(noteID: note.id)
                _ = try await engine.writer.updateNoteBody(id: note.id, body: updatedBody)
                return ToolOutcome(
                    text: encodeJSON(["id": note.id, "line": idx + 1, "completed": nextDone, "text": parsedTask.text]),
                    isError: false,
                    isWrite: true,
                    noteID: note.id,
                    noteTitle: note.displayTitle
                )

            case "set_property":
                guard options.allowWrites else {
                    return ToolOutcome(text: "Writes are disabled. Start MCP server with --allow-writes.", isError: true, isWrite: true)
                }
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                let key = (args["key"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let value = args["value"] as? String ?? ""
                guard !key.isEmpty else {
                    return ToolOutcome(text: "Property key cannot be empty.", isError: true, isWrite: true)
                }
                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true, isWrite: true)
                }
                if note.readOnly {
                    return ToolOutcome(text: "Note is marked read-only.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                let newBody = FrontMatterParser.setProperty(key: key, value: value, in: note.body)
                let parsed = MarkdownParser().parse(newBody)
                guard isTagSetAllowed(parsed.tags) else {
                    return ToolOutcome(text: "Property change violates --only-tags / --exclude-tags policy.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                _ = try? await engine.writer.createRevisionSnapshot(noteID: note.id)
                _ = try await engine.writer.updateNoteBody(id: note.id, body: newBody)
                return ToolOutcome(
                    text: encodeJSON(["id": note.id, "key": key, "value": value]),
                    isError: false,
                    isWrite: true,
                    noteID: note.id,
                    noteTitle: note.displayTitle
                )

            case "remove_property":
                guard options.allowWrites else {
                    return ToolOutcome(text: "Writes are disabled. Start MCP server with --allow-writes.", isError: true, isWrite: true)
                }
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                let key = (args["key"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else {
                    return ToolOutcome(text: "Property key cannot be empty.", isError: true, isWrite: true)
                }
                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true, isWrite: true)
                }
                if note.readOnly {
                    return ToolOutcome(text: "Note is marked read-only.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                let newBody = FrontMatterParser.removeProperty(key: key, in: note.body)
                let parsed = MarkdownParser().parse(newBody)
                guard isTagSetAllowed(parsed.tags) else {
                    return ToolOutcome(text: "Removing property violates --only-tags / --exclude-tags policy.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                _ = try? await engine.writer.createRevisionSnapshot(noteID: note.id)
                _ = try await engine.writer.updateNoteBody(id: note.id, body: newBody)
                return ToolOutcome(
                    text: encodeJSON(["id": note.id, "removedKey": key]),
                    isError: false,
                    isWrite: true,
                    noteID: note.id,
                    noteTitle: note.displayTitle
                )

            case "add_tag":
                guard options.allowWrites else {
                    return ToolOutcome(text: "Writes are disabled.", isError: true, isWrite: true)
                }
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                let tag = (args["tag"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
                guard !tag.isEmpty, isTagAllowed(tag) else {
                    return ToolOutcome(text: "Tag #\(tag) is excluded or invalid.", isError: true, isWrite: true)
                }
                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true, isWrite: true)
                }
                if note.readOnly {
                    return ToolOutcome(text: "Note is marked read-only.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                _ = try? await engine.writer.createRevisionSnapshot(noteID: note.id)
                try await engine.writer.addTag(tag, toNote: note.id)
                return ToolOutcome(text: "Added #\(tag) to \(note.displayTitle)", isError: false, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)

            case "remove_tag":
                guard options.allowWrites else {
                    return ToolOutcome(text: "Writes are disabled.", isError: true, isWrite: true)
                }
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                let tag = (args["tag"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
                guard !tag.isEmpty else {
                    return ToolOutcome(text: "Tag cannot be empty.", isError: true, isWrite: true)
                }
                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true, isWrite: true)
                }
                if note.readOnly {
                    return ToolOutcome(text: "Note is marked read-only.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                let remaining = note.tags.filter { $0.caseInsensitiveCompare(tag) != .orderedSame }
                guard isTagSetAllowed(remaining) else {
                    return ToolOutcome(text: "Removing #\(tag) would place note outside --only-tags scope.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                _ = try? await engine.writer.createRevisionSnapshot(noteID: note.id)
                try await engine.writer.removeTag(tag, fromNote: note.id)
                return ToolOutcome(text: "Removed #\(tag) from \(note.displayTitle)", isError: false, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)

            case "set_note_state":
                guard options.allowWrites else {
                    return ToolOutcome(text: "Writes are disabled.", isError: true, isWrite: true)
                }
                let ref = MCPNoteReference.parse(args["id_or_title"] as? String ?? "")
                guard let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) else {
                    return ToolOutcome(text: "Note not found or not accessible.", isError: true, isWrite: true)
                }
                if note.readOnly {
                    return ToolOutcome(text: "Note is marked read-only.", isError: true, isWrite: true, noteID: note.id, noteTitle: note.displayTitle)
                }
                if let pinned = args["pinned"] as? Bool {
                    try await engine.writer.setPinned(id: note.id, pinned: pinned)
                }
                if let archived = args["archived"] as? Bool {
                    try await engine.writer.setArchived(id: note.id, archived: archived)
                }
                if let trashed = args["trashed"] as? Bool {
                    if trashed {
                        _ = try? await engine.writer.createRevisionSnapshot(noteID: note.id)
                    }
                    try await engine.writer.setTrashed(id: note.id, trashed: trashed)
                }
                return ToolOutcome(
                    text: encodeJSON(["id": note.id, "title": note.displayTitle, "updated": true]),
                    isError: false,
                    isWrite: true,
                    noteID: note.id,
                    noteTitle: note.displayTitle
                )

            default:
                return ToolOutcome(text: "Unknown tool: \(name)", isError: true)
            }
        } catch {
            return ToolOutcome(text: error.localizedDescription, isError: true)
        }
    }

    // MARK: - Helpers

    private func accessibleSummaries(section: LibrarySection) async throws -> [NoteSummary] {
        let summaries = try await engine.reader.listNotes(section: section)
        return summaries.filter { !$0.locked && isTagSetAllowed($0.tags) }
    }

    private func computeVisibleTags(from summaries: [NoteSummary]) -> [[String: Any]] {
        var tagCounts: [String: Int] = [:]
        for summary in summaries {
            for tag in summary.tags where isTagAllowed(tag) {
                tagCounts[tag, default: 0] += 1
            }
        }
        return tagCounts.keys.sorted().map { path in
            ["path": path, "count": tagCounts[path] ?? 0] as [String: Any]
        }
    }

    private func summaryPayload(_ s: NoteSummary) -> [String: Any] {
        [
            "id": s.id,
            "uri": "engram://note/\(s.id)",
            "title": s.displayTitle,
            "snippet": s.snippet,
            "tags": s.tags,
            "pinned": s.pinned || s.pinnedInScope,
            "archived": s.archived,
            "todoOpen": s.todoOpen,
            "todoDone": s.todoDone,
            "modifiedAt": s.modifiedAt
        ]
    }

    private func resolveNote(_ idOrTitle: String, allowArchived: Bool) async throws -> Note? {
        let key = idOrTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        let note: Note?
        if let byID = try await engine.reader.fetchNote(id: key) {
            note = byID
        } else if let byTitle = try await engine.reader.fetchNoteByTitle(key) {
            note = byTitle
        } else {
            note = try await engine.reader.fetchNoteByTitleOrAlias(key)
        }
        guard let note, !note.deleted, !note.trashed else { return nil }
        if !allowArchived && note.archived { return nil }
        return note
    }

    private func isNoteAccessible(_ note: Note) -> Bool {
        !note.deleted && !note.trashed && !note.locked && isTagSetAllowed(note.tags)
    }

    private func isTagAllowed(_ path: String) -> Bool {
        let lower = path.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        guard !lower.isEmpty else { return false }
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

    private func checkRevision(noteID: String, expected: Int64?) async throws -> String? {
        guard let expected else { return nil }
        let current = (try await engine.reader.fetchNoteRevision(id: noteID)) ?? 0
        if current != expected {
            return "Revision conflict: expected revision \(expected), but current revision is \(current). Re-read the note before editing."
        }
        return nil
    }

    private func sliceLines(of body: String, startLine: Int?, endLine: Int?, withLineNumbers: Bool) -> String {
        let allLines = body.components(separatedBy: "\n")
        let s = max(1, startLine ?? 1)
        let e = min(allLines.count, endLine ?? allLines.count)
        guard s <= e, !allLines.isEmpty else { return "" }
        let slice = allLines[(s - 1)..<e]
        if withLineNumbers {
            return slice.enumerated().map { idx, line in "\(s + idx): \(line)" }.joined(separator: "\n")
        }
        return slice.joined(separator: "\n")
    }

    private func frontMatterEndLineIndex(in lines: [String]) -> Int {
        guard lines.count >= 2, lines[0].trimmingCharacters(in: .whitespaces) == "---" else { return 0 }
        for idx in 1..<lines.count {
            let t = lines[idx].trimmingCharacters(in: .whitespaces)
            if t == "---" || t == "..." {
                return idx + 1
            }
        }
        return 0
    }

    private func outlineEntries(for body: String) -> [[String: Any]] {
        let lines = body.components(separatedBy: "\n")
        let startIdx = frontMatterEndLineIndex(in: lines)
        var inFence = false
        var out: [[String: Any]] = []
        for idx in startIdx..<lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if inFence { continue }
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix { $0 == "#" }
                let level = hashes.count
                guard level >= 1 && level <= 6 else { continue }
                let after = trimmed.dropFirst(level)
                guard after.first == " " || after.first == "\t" else { continue }
                let text = after.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    out.append(["level": level, "text": text, "line": idx + 1])
                }
            }
        }
        return out
    }

    private func parseTaskLine(_ line: String) -> (prefix: String, done: Bool, text: String)? {
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        let rest = String(line.dropFirst(indent.count))
        for bullet in ["- ", "* ", "+ "] {
            if rest.hasPrefix(bullet + "[ ] ") {
                let txt = String(rest.dropFirst(bullet.count + 4))
                return (indent + bullet, false, txt)
            }
            if rest.hasPrefix(bullet + "[x] ") || rest.hasPrefix(bullet + "[X] ") {
                let txt = String(rest.dropFirst(bullet.count + 4))
                return (indent + bullet, true, txt)
            }
        }
        return nil
    }

    private func collectTodos(noteKey: String?, tagFilter: String?, status: String, limit: Int) async throws -> [[String: Any]] {
        var targetNotes: [Note] = []
        if let noteKey, !noteKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let ref = MCPNoteReference.parse(noteKey)
            if let note = try await resolveNote(ref.key, allowArchived: true), isNoteAccessible(note) {
                targetNotes = [note]
            }
        } else {
            let section: LibrarySection = (tagFilter?.isEmpty == false) ? .tag(tagFilter!) : .notes
            let summaries = try await accessibleSummaries(section: section)
            for s in summaries where s.totalTodos > 0 {
                if let n = try await engine.reader.fetchNote(id: s.id), isNoteAccessible(n) {
                    targetNotes.append(n)
                }
            }
        }

        var results: [[String: Any]] = []
        for note in targetNotes {
            let lines = note.body.components(separatedBy: "\n")
            var inFence = false
            for (idx, line) in lines.enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                    inFence.toggle()
                    continue
                }
                if inFence { continue }
                guard let parsed = parseTaskLine(line) else { continue }
                if status == "open" && parsed.done { continue }
                if status == "done" && !parsed.done { continue }
                results.append([
                    "noteId": note.id,
                    "noteTitle": note.displayTitle,
                    "uri": "engram://note/\(note.id)#L\(idx + 1)",
                    "line": idx + 1,
                    "completed": parsed.done,
                    "text": parsed.text
                ])
                if results.count >= limit { return results }
            }
        }
        return results
    }

    private func insertUnderHeading(_ chunk: String, heading: String, in body: String, prepend: Bool) -> String? {
        var lines = body.components(separatedBy: "\n")
        let startIdx = frontMatterEndLineIndex(in: lines)
        var inFence = false
        var headingIdx: Int? = nil
        var headingLevel = 0

        for idx in startIdx..<lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if inFence { continue }
            if trimmed.hasPrefix("#") {
                let level = trimmed.prefix { $0 == "#" }.count
                guard level >= 1 && level <= 6 else { continue }
                let after = trimmed.dropFirst(level)
                guard after.first == " " || after.first == "\t" else { continue }
                let text = after.trimmingCharacters(in: .whitespaces)
                if headingIdx == nil {
                    if text.caseInsensitiveCompare(heading) == .orderedSame {
                        headingIdx = idx
                        headingLevel = level
                    }
                } else if level <= headingLevel {
                    let insertAt = prepend ? (headingIdx! + 1) : idx
                    lines.insert(chunk, at: insertAt)
                    return lines.joined(separator: "\n")
                }
            }
        }

        if let hIdx = headingIdx {
            let insertAt = prepend ? (hIdx + 1) : lines.count
            lines.insert(chunk, at: insertAt)
            return lines.joined(separator: "\n")
        }
        return nil
    }

    private func formattedDailyTitle(for explicitDate: String?) -> String {
        if let explicitDate, !explicitDate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return explicitDate.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = options.dailyNoteDateFormat
        return df.string(from: Date())
    }

    private func expandTemplate(_ body: String, title: String?, dateString: String) -> String {
        var out = body.replacingOccurrences(of: "{{date}}", with: dateString)
        if let title, !title.isEmpty {
            let hadPlaceholder = out.contains("{{title}}")
            out = out.replacingOccurrences(of: "{{title}}", with: title)
            // Replace the template's own H1 header with the new note's title so instances aren't all named after the template.
            var lines = out.components(separatedBy: "\n")
            let startIdx = frontMatterEndLineIndex(in: lines)
            if let firstH1 = (startIdx..<lines.count).first(where: { lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix("# ") }) {
                if !hadPlaceholder || !lines[firstH1].contains(title) {
                    lines[firstH1] = "# \(title)"
                    out = lines.joined(separator: "\n")
                }
            }
        }
        return out
    }

    private func stripTemplateTag(from body: String) -> String {
        body.replacingOccurrences(of: "#template", with: "", options: [.caseInsensitive])
            .replacingOccurrences(of: "  ", with: " ")
    }

    private func countOccurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchStart = haystack.startIndex
        while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }

    private func parseSortOrder(_ raw: String?) -> NoteSortOrder {
        switch raw?.lowercased() {
        case "created_desc": return .createdDescending
        case "title_asc": return .titleAscending
        default: return .modifiedDescending
        }
    }

    private func intArg(_ key: String, in args: [String: Any]) -> Int? {
        if let v = args[key] as? Int { return v }
        if let v = args[key] as? NSNumber { return v.intValue }
        return nil
    }

    private func int64Arg(_ key: String, in args: [String: Any]) -> Int64? {
        if let v = args[key] as? Int64 { return v }
        if let v = args[key] as? Int { return Int64(v) }
        if let v = args[key] as? NSNumber { return v.int64Value }
        return nil
    }

    private func encodeJSON(_ obj: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return s
    }

    private static let agentSkillMarkdown = """
    # Engram Agent Skill

    Engram is a local-first Markdown notes library with nested `#tags`, `[[wiki-links]]`, YAML frontmatter properties, version history, and encrypted locked notes.

    ## Recommended Workflow
    1. **Discover before reading**: Use `search_notes`, `list_notes`, `list_tags`, or `list_templates` to find relevant note IDs.
    2. **Read surgically**: Call `read_note` with `include_metadata: true` to inspect `revision`, `headings`, `properties`, and `totalLines`. For long notes, pass `start_line` / `end_line` or `engram://note/<id>#L1-L60` with `with_line_numbers: true`.
    3. **Edit safely (when `--allow-writes` is enabled)**:
       - Prefer `patch_note` (`old_text` → `new_text` or `start_line`..`end_line`) over full `update_note` rewrites.
       - Always pass `expected_revision` from `read_note` so you never overwrite concurrent user typing.
       - Use `set_property` / `remove_property` for YAML frontmatter so comments and formatting stay byte-identical.
       - Use `toggle_todo` for task checkboxes and `open_or_create_daily_note` for daily journal entries.
       - Every mutating edit automatically saves a version-history snapshot in Engram before writing.
    4. **Respect boundaries**: Locked notes are strictly private and invisible. Tag policies (`--only-tags`, `--exclude-tags`) apply to both reads and writes.
    5. **Templates & Links**: Check `list_templates` before creating structured notes, and preserve/connect related notes using `[[Note Title]]` wiki-links (`get_backlinks`, `get_graph`).
    """
}
