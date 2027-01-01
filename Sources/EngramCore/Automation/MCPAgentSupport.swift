import Foundation

/// A single cross-process mutation entry read from SQLite `change_log`.
public struct ExternalChangeRecord: Sendable, Equatable {
    public var seq: Int64
    public var entity: String
    public var entityID: String
    public var origin: String
    public var createdAt: Int64

    public init(seq: Int64, entity: String, entityID: String, origin: String, createdAt: Int64) {
        self.seq = seq
        self.entity = entity
        self.entityID = entityID
        self.origin = origin
        self.createdAt = createdAt
    }
}

/// Local-only audit entry recorded when an external MCP agent reads or mutates Engram notes.
/// Stored exclusively inside `<dataDirectory>/mcp_activity.jsonl` (0600) and never synced.
public struct MCPActivityEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var timestampMs: Int64
    public var clientName: String
    public var tool: String
    public var noteID: String?
    public var noteTitle: String?
    public var isWrite: Bool
    public var isError: Bool

    public init(
        id: String = UUID().uuidString.lowercased(),
        timestampMs: Int64 = Note.nowMs(),
        clientName: String,
        tool: String,
        noteID: String? = nil,
        noteTitle: String? = nil,
        isWrite: Bool,
        isError: Bool = false
    ) {
        self.id = id
        self.timestampMs = timestampMs
        self.clientName = clientName
        self.tool = tool
        self.noteID = noteID
        self.noteTitle = noteTitle
        self.isWrite = isWrite
        self.isError = isError
    }
}

/// Bounded local JSONL store for recent MCP agent activity (for the Settings → Agents & MCP view).
public enum MCPActivityLog {
    public static let filename = "mcp_activity.jsonl"
    public static let maxEntries = 200

    public static func fileURL(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(filename)
    }

    public static func append(_ entry: MCPActivityEntry, in dataDirectory: URL) {
        let url = fileURL(in: dataDirectory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let encoded = try? encoder.encode(entry),
              let line = String(data: encoded, encoding: .utf8) else { return }

        var lines: [String] = []
        if let existing = try? String(contentsOf: url, encoding: .utf8) {
            lines = existing.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        }
        lines.append(line)
        if lines.count > maxEntries {
            lines.removeFirst(lines.count - maxEntries)
        }
        let payload = lines.joined(separator: "\n") + "\n"
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try? Data(payload.utf8).write(to: url, options: [.atomic])
        #if !os(iOS)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #endif
    }

    public static func readRecent(in dataDirectory: URL, limit: Int = 50) -> [MCPActivityEntry] {
        let url = fileURL(in: dataDirectory)
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: true)
        var entries: [MCPActivityEntry] = []
        entries.reserveCapacity(min(lines.count, limit))
        for line in lines.reversed() {
            if let data = String(line).data(using: .utf8),
               let entry = try? decoder.decode(MCPActivityEntry.self, from: data) {
                entries.append(entry)
                if entries.count >= limit { break }
            }
        }
        return entries
    }

    public static func clear(in dataDirectory: URL) {
        try? FileManager.default.removeItem(at: fileURL(in: dataDirectory))
    }
}

/// Cross-process wake signal posted after CLI/MCP writes so running Engram windows refresh
/// and push changes to CloudKit / WebDAV / Linked Folder immediately.
public enum MCPCrossProcessSignal {
    public static let notificationName = "com.zfleeman.engram.externalDatabaseChange"

    public static func notifyDatabaseChanged() {
        #if os(macOS)
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(notificationName),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        #endif
    }
}

/// Parses note identifiers, exact titles, `engram://note/<id>` URIs, and optional `#Lstart-Lend`
/// line-level anchors so agents can jump directly to specific ranges inside long notes.
public struct MCPNoteReference: Sendable, Equatable {
    public var key: String
    public var startLine: Int?
    public var endLine: Int?

    public init(key: String, startLine: Int? = nil, endLine: Int? = nil) {
        self.key = key
        self.startLine = startLine
        self.endLine = endLine
    }

    public static func parse(_ raw: String) -> MCPNoteReference {
        var working = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var startLine: Int? = nil
        var endLine: Int? = nil

        // Parse optional `#L5` or `#L5-L20` / `#L5-20` suffix
        if let hashIdx = working.lastIndex(of: "#") {
            let frag = String(working[working.index(after: hashIdx)...])
            if let parsedRange = parseLineFragment(frag) {
                startLine = parsedRange.start
                endLine = parsedRange.end
                working = String(working[..<hashIdx])
            }
        }

        // Unwrap `engram://note/<id>` or `engram://notes/<id>` URIs
        let lower = working.lowercased()
        if lower.hasPrefix("engram://note/") {
            working = String(working.dropFirst("engram://note/".count))
        } else if lower.hasPrefix("engram://notes/") {
            working = String(working.dropFirst("engram://notes/".count))
        }
        if let decoded = working.removingPercentEncoding {
            working = decoded
        }

        return MCPNoteReference(
            key: working.trimmingCharacters(in: CharacterSet(charactersIn: "/ \t\n\r")),
            startLine: startLine,
            endLine: endLine
        )
    }

    private static func parseLineFragment(_ fragment: String) -> (start: Int, end: Int)? {
        let upper = fragment.uppercased()
        guard upper.hasPrefix("L") else { return nil }
        let rest = String(upper.dropFirst())
        if let dash = rest.firstIndex(of: "-") {
            let lhs = String(rest[..<dash])
            var rhs = String(rest[rest.index(after: dash)...])
            if rhs.hasPrefix("L") { rhs = String(rhs.dropFirst()) }
            guard let s = Int(lhs), let e = Int(rhs), s >= 1, e >= s else { return nil }
            return (s, e)
        }
        guard let single = Int(rest), single >= 1 else { return nil }
        return (single, single)
    }
}

/// Supported external agent clients for one-click MCP setup commands and JSON snippets.
public enum MCPClientKind: String, CaseIterable, Sendable, Identifiable {
    case claudeCode = "claude-code"
    case codex = "codex"
    case claudeDesktop = "claude-desktop"
    case cursor = "cursor"
    case antigravity = "antigravity"
    case vscode = "vscode"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex CLI"
        case .claudeDesktop: "Claude Desktop"
        case .cursor: "Cursor"
        case .antigravity: "Antigravity"
        case .vscode: "VS Code"
        }
    }
}

/// Shared configuration snippet & CLI command generator for macOS Settings, Linux Preferences, and `engram-cli`.
public enum MCPClientConfigGenerator {
    public struct Options: Sendable, Equatable {
        public var cliPath: String
        public var allowWrites: Bool
        public var onlyTags: [String]
        public var excludeTags: [String]

        public init(
            cliPath: String,
            allowWrites: Bool = false,
            onlyTags: [String] = [],
            excludeTags: [String] = []
        ) {
            self.cliPath = cliPath
            self.allowWrites = allowWrites
            self.onlyTags = onlyTags
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# / \t\n")) }
                .filter { !$0.isEmpty }
            self.excludeTags = excludeTags
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# / \t\n")) }
                .filter { !$0.isEmpty }
        }

        public var serverArguments: [String] {
            var args = ["mcp-server"]
            if allowWrites {
                args.append("--allow-writes")
            }
            if !onlyTags.isEmpty {
                args.append("--only-tags")
                args.append(onlyTags.joined(separator: ","))
            }
            if !excludeTags.isEmpty {
                args.append("--exclude-tags")
                args.append(excludeTags.joined(separator: ","))
            }
            return args
        }
    }

    public static func defaultCLIPath() -> String {
        #if os(macOS)
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/engram-cli").path
        if FileManager.default.isExecutableFile(atPath: bundled) {
            return bundled
        }
        if FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/engram-cli") {
            return "/opt/homebrew/bin/engram-cli"
        }
        if FileManager.default.isExecutableFile(atPath: "/usr/local/bin/engram-cli") {
            return "/usr/local/bin/engram-cli"
        }
        return "engram-cli"
        #elseif os(Linux)
        for candidate in ["/usr/bin/engram-cli", "/usr/local/bin/engram-cli"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        let localBin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/engram-cli").path
        if FileManager.default.isExecutableFile(atPath: localBin) {
            return localBin
        }
        return "engram-cli"
        #else
        return "engram-cli"
        #endif
    }

    public static func snippet(for client: MCPClientKind, options: Options) -> String {
        let args = options.serverArguments
        switch client {
        case .claudeCode:
            let quotedParts = ([options.cliPath] + args).map(shellQuote).joined(separator: " ")
            return "claude mcp add engram --scope user -- \(quotedParts)"

        case .codex:
            let quotedParts = ([options.cliPath] + args).map(shellQuote).joined(separator: " ")
            return "codex mcp add engram -- \(quotedParts)"

        case .claudeDesktop, .cursor, .antigravity:
            let obj: [String: Any] = [
                "mcpServers": [
                    "engram": [
                        "command": options.cliPath,
                        "args": args
                    ]
                ]
            ]
            return prettyJSON(obj)

        case .vscode:
            let obj: [String: Any] = [
                "servers": [
                    "engram": [
                        "type": "stdio",
                        "command": options.cliPath,
                        "args": args
                    ]
                ]
            ]
            return prettyJSON(obj)
        }
    }

    public static func shellQuote(_ value: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-:,"))
        if !value.isEmpty && value.unicodeScalars.allSatisfy({ safe.contains($0) }) {
            return value
        }
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    private static func prettyJSON(_ obj: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}
