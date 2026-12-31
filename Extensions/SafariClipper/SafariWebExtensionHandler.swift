import Foundation
import AppKit
import SafariServices
import os.log

/// Native Safari Web Extension messaging handler routing clipped pages from Safari
/// into Engram via the `engram://create?title=...&text=...&tags=...` URL scheme.
public final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    private static let logger = Logger(subsystem: "com.zfleeman.engram.safari-clipper", category: "clipper")
    private static let maxURLTextCharacters = 28_000

    public func beginRequest(with context: NSExtensionContext) {
        let request = context.inputItems.first as? NSExtensionItem
        let message = request?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:]
        let action = (message["action"] as? String ?? "clip").lowercased()

        switch action {
        case "ping":
            complete(context: context, payload: [
                "ok": true,
                "app": "Engram",
                "scheme": "engram",
            ])

        case "clip":
            handleClip(message: message, context: context)

        default:
            complete(context: context, payload: [
                "ok": false,
                "error": "Unsupported action: \(action)",
            ])
        }
    }

    private func handleClip(message: [String: Any], context: NSExtensionContext) {
        let title = (message["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceURL = (message["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var body = (message["text"] as? String ?? message["markdown"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if !sourceURL.isEmpty && !body.contains(sourceURL) {
            let sourceLine = "Source: \(sourceURL)"
            body = body.isEmpty ? sourceLine : "\(sourceLine)\n\n\(body)"
        }

        if body.count > Self.maxURLTextCharacters {
            body = String(body.prefix(Self.maxURLTextCharacters)) + "\n\n…"
        }

        let rawTags: [String]
        if let arr = message["tags"] as? [String] {
            rawTags = arr
        } else if let csv = message["tags"] as? String {
            rawTags = csv.split(separator: ",").map(String.init)
        } else {
            rawTags = []
        }
        let cleanedTags = rawTags
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n")) }
            .filter { !$0.isEmpty }

        guard let targetURL = Self.buildCreateURL(title: title, text: body, tags: cleanedTags) else {
            Self.logger.error("Failed to build engram://create URL for clipped page.")
            complete(context: context, payload: [
                "ok": false,
                "error": "Could not construct Engram URL.",
            ])
            return
        }

        DispatchQueue.main.async {
            let opened = NSWorkspace.shared.open(targetURL)
            if !opened {
                Self.logger.error("NSWorkspace failed to open clipped note URL (host=\(targetURL.host ?? "", privacy: .public), length=\(targetURL.absoluteString.count, privacy: .public))")
            }
            self.complete(context: context, payload: [
                "ok": opened,
                "url": targetURL.absoluteString,
                "error": opened ? NSNull() : "Could not launch Engram.",
            ])
        }
    }

    internal static func buildCreateURL(title: String, text: String, tags: [String]) -> URL? {
        var components = URLComponents()
        components.scheme = "engram"
        components.host = "create"

        var items: [URLQueryItem] = []
        if !title.isEmpty {
            items.append(URLQueryItem(name: "title", value: title))
        }
        if !text.isEmpty {
            items.append(URLQueryItem(name: "text", value: text))
        }
        if !tags.isEmpty {
            items.append(URLQueryItem(name: "tags", value: tags.joined(separator: ",")))
        }
        components.queryItems = items
        return components.url
    }

    private func complete(context: NSExtensionContext, payload: [String: Any]) {
        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: payload]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }
}
