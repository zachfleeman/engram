import Foundation

/// Parsed `engram://` x-callback-url request pairing the resolved action with optional callback URLs.
public struct EngramURLRequest: Sendable, Equatable {
    public var action: EngramURLAction
    public var xSuccess: URL?
    public var xError: URL?

    public init(action: EngramURLAction, xSuccess: URL? = nil, xError: URL? = nil) {
        self.action = action
        self.xSuccess = xSuccess
        self.xError = xError
    }
}

/// Clean-room `engram://` x-callback-url parser covering all Engram automation actions.
public enum EngramURLAction: Sendable, Equatable {
    case openNote(id: String?, title: String?, heading: String?)
    case create(title: String?, text: String?, tags: [String], pin: Bool)
    case addText(id: String?, title: String?, text: String, prepend: Bool)
    case addTag(id: String?, title: String?, name: String)
    case removeTag(id: String?, title: String?, name: String)
    case renameTag(name: String, newName: String)
    case deleteTag(name: String)
    case openTag(name: String)
    case trash(id: String?, title: String?)
    case archive(id: String?, title: String?)
    case showSection(LibrarySection)
    case search(term: String?, tag: String?)
    case openWorkspace(name: String)
    case closeWorkspace
    case grabURL(url: String, tags: [String])

    /// Write actions require explicit user confirmation when invoked from an external clicked URL.
    public var isMutating: Bool {
        switch self {
        case .openNote, .openTag, .showSection, .search, .openWorkspace, .closeWorkspace:
            return false
        case .create, .addText, .addTag, .removeTag, .renameTag, .deleteTag, .trash, .archive, .grabURL:
            return true
        }
    }

    public static func parse(_ url: URL) -> EngramURLAction? {
        guard url.scheme?.lowercased() == "engram" else { return nil }
        let host = (url.host ?? "").lowercased()
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var params: [String: String] = [:]
        for item in comps?.queryItems ?? [] {
            params[item.name.lowercased()] = item.value ?? ""
        }

        func boolParam(_ key: String) -> Bool {
            let v = (params[key] ?? "").lowercased()
            return v == "yes" || v == "true" || v == "1"
        }

        func tagsParam() -> [String] {
            (params["tags"] ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) }
                .filter { !$0.isEmpty }
        }

        switch host {
        case "open", "open-note":
            return .openNote(id: nonEmpty(params["id"]), title: nonEmpty(params["title"]), heading: nonEmpty(params["header"] ?? params["heading"]))
        case "create":
            return .create(title: nonEmpty(params["title"]), text: nonEmpty(params["text"]), tags: tagsParam(), pin: boolParam("pin"))
        case "add-text":
            let mode = (params["mode"] ?? "append").lowercased()
            return .addText(id: nonEmpty(params["id"]), title: nonEmpty(params["title"]), text: params["text"] ?? "", prepend: mode == "prepend")
        case "add-tag":
            guard let name = nonEmpty(params["name"]) else { return nil }
            return .addTag(id: nonEmpty(params["id"]), title: nonEmpty(params["title"]), name: name)
        case "remove-tag":
            guard let name = nonEmpty(params["name"]) else { return nil }
            return .removeTag(id: nonEmpty(params["id"]), title: nonEmpty(params["title"]), name: name)
        case "rename-tag":
            guard let name = nonEmpty(params["name"]), let newName = nonEmpty(params["new_name"]) else { return nil }
            return .renameTag(name: name, newName: newName)
        case "delete-tag":
            guard let name = nonEmpty(params["name"]) else { return nil }
            return .deleteTag(name: name)
        case "open-tag":
            guard let name = nonEmpty(params["name"]) else { return nil }
            return .openTag(name: name)
        case "trash":
            return .trash(id: nonEmpty(params["id"]), title: nonEmpty(params["title"]))
        case "archive":
            return .archive(id: nonEmpty(params["id"]), title: nonEmpty(params["title"]))
        case "untagged": return .showSection(.untagged)
        case "todo": return .showSection(.todo)
        case "today": return .showSection(.today)
        case "pinned": return .showSection(.pinned)
        case "locked": return .showSection(.locked)
        case "search":
            return .search(term: nonEmpty(params["term"]), tag: nonEmpty(params["tag"]))
        case "open-workspace":
            guard let name = nonEmpty(params["name"]) else { return nil }
            return .openWorkspace(name: name)
        case "close-workspace":
            return .closeWorkspace
        case "grab-url":
            guard let target = nonEmpty(params["url"]) else { return nil }
            return .grabURL(url: target, tags: tagsParam())
        default:
            return nil
        }
    }

    /// Validates whether an x-callback-url (`x-success` / `x-error`) uses a safe non-privileged scheme.
    public static func isAllowedCallbackURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        let blockedSchemes: Set<String> = [
            "file", "smb", "afp", "ssh", "sftp", "vnc", "telnet", "ftp", "ftps",
            "javascript", "data", "blob", "about", "applescript", "shell", "terminal",
            "x-apple.systempreferences", "x-man-page", "disk", "nfs"
        ]
        if blockedSchemes.contains(scheme) { return false }
        return scheme.unicodeScalars.allSatisfy { sc in
            let v = sc.value
            return (v >= 0x61 && v <= 0x7A) || (v >= 0x30 && v <= 0x39) || v == 0x2B || v == 0x2D || v == 0x2E
        }
    }

    /// Strict allowlist for clickable Markdown links inside note content (`https`, `http`, `mailto` only).
    public static func isSafeMarkdownLinkURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "https" || scheme == "http" || scheme == "mailto"
    }

    /// Blocks SSRF targets (loopback, link-local, RFC 1918 private, and `.local` hosts) for `grab-url` fetches.
    public static func isSafeExternalFetchURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
              let rawHost = url.host?.lowercased(), !rawHost.isEmpty else {
            return false
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host == "0.0.0.0" {
            return false
        }
        // IPv6 loopback / link-local / ULA / IPv4-mapped
        if host == "::1" || host == "::" || host.hasPrefix("fe80:") || host.hasPrefix("fe9") || host.hasPrefix("fea") || host.hasPrefix("feb") || host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("::ffff:") {
            return false
        }
        // IPv4 literal checks (127.0.0.0/8, 10.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, 0.0.0.0/8)
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        if octets.count == 4 {
            let (a, b) = (octets[0], octets[1])
            if a == 0 || a == 10 || a == 127 { return false }
            if a == 169 && b == 254 { return false }
            if a == 172 && (16...31).contains(b) { return false }
            if a == 192 && b == 168 { return false }
            if a == 100 && (64...127).contains(b) { return false }
        }
        return true
    }

    /// Parses an `engram://` URL along with optional `x-success` and `x-error` x-callback-url parameters.
    public static func parseRequest(_ url: URL) -> EngramURLRequest? {
        guard let action = parse(url) else { return nil }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var xSuccess: URL?
        var xError: URL?
        for item in comps?.queryItems ?? [] {
            let name = item.name.lowercased()
            guard let raw = nonEmpty(item.value),
                  let parsed = URL(string: raw),
                  isAllowedCallbackURL(parsed) else {
                continue
            }
            if name == "x-success" {
                xSuccess = parsed
            } else if name == "x-error" {
                xError = parsed
            }
        }
        return EngramURLRequest(action: action, xSuccess: xSuccess, xError: xError)
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }
}
