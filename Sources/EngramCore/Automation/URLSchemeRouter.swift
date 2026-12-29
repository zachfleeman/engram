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

/// Clean-room `engram://` x-callback-url parser covering all Bear-compatible automation actions.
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

    /// Parses an `engram://` URL along with optional `x-success` and `x-error` x-callback-url parameters.
    public static func parseRequest(_ url: URL) -> EngramURLRequest? {
        guard let action = parse(url) else { return nil }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var xSuccess: URL?
        var xError: URL?
        for item in comps?.queryItems ?? [] {
            let name = item.name.lowercased()
            guard let raw = nonEmpty(item.value), let parsed = URL(string: raw), let scheme = parsed.scheme, !scheme.isEmpty else {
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
