import Foundation
import QuickLookUI
import UniformTypeIdentifiers
import EngramCore

/// Quick Look Preview Extension rendering clean, adaptive HTML previews in Finder
/// for `.engrambk` Engram Backup Archives and `.textbundle` packages.
public final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    public func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let fileURL = request.fileURL
        let ext = fileURL.pathExtension.lowercased()

        let html: String
        let title: String
        switch ext {
        case "engrambk":
            (title, html) = try Self.renderBackupArchiveHTML(at: fileURL)
        case "textbundle":
            (title, html) = try Self.renderTextBundleHTML(at: fileURL)
        default:
            (title, html) = (fileURL.lastPathComponent, Self.renderFallbackHTML(for: fileURL))
        }

        let htmlData = Data(html.utf8)
        let reply = QLPreviewReply(
            dataOfContentType: .html,
            contentSize: CGSize(width: 780, height: 640)
        ) { replyToUpdate in
            replyToUpdate.title = title
            replyToUpdate.stringEncoding = .utf8
            return htmlData
        }
        return reply
    }

    // MARK: - .engrambk Backup Archive Preview

    private static let cspMeta = #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline';">"#

    private static func renderBackupArchiveHTML(at fileURL: URL) throws -> (title: String, html: String) {
        let archiveData = try Data(contentsOf: fileURL)
        // Inspect paths via central directory without decompressing binary assets, and tightly cap metadata reads
        let allPaths = try ZipArchive.listEntryPaths(data: archiveData, maxEntries: 10_000)
        let entries = try ZipArchive.read(
            data: archiveData,
            maxEntries: 10_000,
            maxEntryBytes: 8 * 1024 * 1024,
            maxTotalBytes: 32 * 1024 * 1024,
            pathFilter: { $0 == "manifest.json" || $0.hasSuffix("engram_meta.json") }
        )

        let manifest: BackupManifest? = entries
            .first(where: { $0.path == "manifest.json" })
            .flatMap { try? JSONDecoder().decode(BackupManifest.self, from: $0.data) }

        let noteMetaEntries = entries.filter { $0.path.hasSuffix("engram_meta.json") }
        let assetCount = allPaths.filter { $0.contains("/assets/") }.count
        let decodedNotes: [Note] = noteMetaEntries
            .compactMap { try? JSONDecoder().decode(Note.self, from: $0.data) }
            .sorted { $0.modifiedAt > $1.modifiedAt }

        let totalNotes = manifest?.noteCount ?? decodedNotes.count
        let lockedNotes = manifest?.lockedNoteCount ?? decodedNotes.filter(\.locked).count
        let createdDate = manifest.map { Date(timeIntervalSince1970: Double($0.createdAt) / 1000.0) }
            ?? ((try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date())
        let formattedDate = createdDate.formatted(date: .abbreviated, time: .shortened)
        let archiveSize = ByteCountFormatter.string(fromByteCount: Int64(archiveData.count), countStyle: .file)
        let appVersion = manifest?.appVersion ?? "Unknown"
        let formatVersion = manifest?.formatVersion ?? 1

        var rowsHTML = ""
        let maxPreviewRows = 30
        for note in decodedNotes.prefix(maxPreviewRows) {
            let safeTitle = escapeHTML(note.displayTitle)
            let modDate = Date(timeIntervalSince1970: Double(note.modifiedAt) / 1000.0)
                .formatted(date: .abbreviated, time: .omitted)
            let statusBadges: String = {
                var badges: [String] = []
                if note.locked { badges.append("<span class=\"badge lock\">Locked</span>") }
                if note.pinned { badges.append("<span class=\"badge pin\">Pinned</span>") }
                if note.archived { badges.append("<span class=\"badge muted\">Archived</span>") }
                if note.trashed { badges.append("<span class=\"badge muted\">Trash</span>") }
                return badges.joined(separator: " ")
            }()

            let tagsHTML = note.tags.prefix(3)
                .map { "<span class=\"tag\">#\(escapeHTML($0))</span>" }
                .joined(separator: " ")

            // Never expose ciphertext or snippet for locked notes
            let snippetHTML = note.locked || note.snippet.isEmpty
                ? ""
                : "<div class=\"snippet\">\(escapeHTML(note.snippet))</div>"

            rowsHTML += """
            <li class="note-row">
              <div class="note-head">
                <span class="note-title">\(safeTitle)</span>
                <span class="note-meta">\(statusBadges) <span class="date">\(escapeHTML(modDate))</span></span>
              </div>
              \(snippetHTML)
              \(tagsHTML.isEmpty ? "" : "<div class=\"tags\">\(tagsHTML)</div>")
            </li>
            """
        }

        if decodedNotes.count > maxPreviewRows {
            let remaining = decodedNotes.count - maxPreviewRows
            rowsHTML += "<li class=\"more-row\">+ \(remaining) more note\(remaining == 1 ? "" : "s") in archive</li>"
        }

        let filename = escapeHTML(fileURL.lastPathComponent)
        let html = """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="UTF-8">
        \(cspMeta)
        <title>\(filename)</title>
        <style>
        \(sharedStylesheet)
        .stats { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 10px; margin: 18px 0 22px; }
        .stat { background: var(--card-bg); border: 1px solid var(--border); border-radius: 10px; padding: 12px 14px; }
        .stat-value { font-size: 20px; font-weight: 700; color: var(--fg); letter-spacing: -0.02em; }
        .stat-label { font-size: 11px; color: var(--muted); text-transform: uppercase; letter-spacing: 0.04em; margin-top: 2px; }
        .note-list { list-style: none; padding: 0; margin: 0; border: 1px solid var(--border); border-radius: 10px; overflow: hidden; background: var(--card-bg); }
        .note-row { padding: 11px 14px; border-bottom: 1px solid var(--border); }
        .note-row:last-child { border-bottom: none; }
        .note-head { display: flex; align-items: baseline; justify-content: space-between; gap: 12px; }
        .note-title { font-weight: 600; font-size: 13.5px; color: var(--fg); }
        .note-meta { font-size: 11.5px; color: var(--muted); white-space: nowrap; }
        .snippet { font-size: 12px; color: var(--muted); margin-top: 3px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        .tags { margin-top: 5px; display: flex; flex-wrap: wrap; gap: 6px; }
        .tag { font-size: 11px; color: var(--accent); background: var(--accent-soft); padding: 1px 7px; border-radius: 999px; }
        .badge { font-size: 10.5px; padding: 1px 6px; border-radius: 4px; font-weight: 500; }
        .badge.lock { background: var(--accent-soft); color: var(--accent); }
        .badge.pin { background: rgba(128,128,128,0.14); color: var(--fg); }
        .badge.muted { background: rgba(128,128,128,0.12); color: var(--muted); }
        .more-row { padding: 10px 14px; font-size: 12px; color: var(--muted); text-align: center; }
        </style>
        </head>
        <body>
          <header class="doc-header">
            <div class="eyebrow">Engram Backup Archive · Format v\(formatVersion)</div>
            <h1>\(filename)</h1>
            <p class="subtitle">Created \(escapeHTML(formattedDate)) · Engram \(escapeHTML(appVersion)) · \(escapeHTML(archiveSize))</p>
          </header>

          <section class="stats">
            <div class="stat"><div class="stat-value">\(totalNotes)</div><div class="stat-label">Notes</div></div>
            <div class="stat"><div class="stat-value">\(lockedNotes)</div><div class="stat-label">Locked</div></div>
            <div class="stat"><div class="stat-value">\(assetCount)</div><div class="stat-label">Assets</div></div>
            <div class="stat"><div class="stat-value">\(escapeHTML(archiveSize))</div><div class="stat-label">Archive Size</div></div>
          </section>

          <section>
            <h2 class="section-heading">Contents</h2>
            <ul class="note-list">
              \(rowsHTML.isEmpty ? "<li class=\"more-row\">No notes found in this archive.</li>" : rowsHTML)
            </ul>
          </section>
        </body>
        </html>
        """
        return (fileURL.lastPathComponent, html)
    }

    // MARK: - .textbundle Package Preview

    private static func renderTextBundleHTML(at bundleURL: URL) throws -> (title: String, html: String) {
        let fm = FileManager.default
        let resolvedBundle = bundleURL.resolvingSymlinksInPath()
        let bundlePrefix = resolvedBundle.path.hasSuffix("/") ? resolvedBundle.path : resolvedBundle.path + "/"

        struct TextBundleInfo: Decodable {
            var version: Int?
            var type: String?
            var creatorIdentifier: String?
        }

        let infoURL = resolvedBundle.appendingPathComponent("info.json")
        let infoVals = try? infoURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        let bundleInfo: TextBundleInfo? = (infoVals?.isSymbolicLink != true && infoURL.resolvingSymlinksInPath().path.hasPrefix(bundlePrefix))
            ? (try? Data(contentsOf: infoURL)).flatMap { try? JSONDecoder().decode(TextBundleInfo.self, from: $0) }
            : nil

        var rawBody = ""
        for candidate in ["text.markdown", "text.md", "text.txt"] {
            let textURL = resolvedBundle.appendingPathComponent(candidate)
            let vals = try? textURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard vals?.isSymbolicLink != true, vals?.isRegularFile == true,
                  textURL.resolvingSymlinksInPath().path.hasPrefix(bundlePrefix) else { continue }
            if let text = try? String(contentsOf: textURL, encoding: .utf8) {
                rawBody = text
                break
            }
        }

        let parsed = MarkdownParser().parse(rawBody)
        let displayTitle = parsed.title.isEmpty
            ? bundleURL.deletingPathExtension().lastPathComponent
            : parsed.title

        let assetsDir = resolvedBundle.appendingPathComponent("assets", isDirectory: true)
        let resolvedAssetsDir = assetsDir.resolvingSymlinksInPath()
        let assetsPrefix = resolvedAssetsDir.path.hasSuffix("/") ? resolvedAssetsDir.path : resolvedAssetsDir.path + "/"
        let assetURLs = (try? fm.contentsOfDirectory(
            at: resolvedAssetsDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        // Build inline base64 map for modest local image assets inside the bundle (strict symlink & path guard)
        var inlineAssetDataURIs: [String: String] = [:]
        let maxInlineBytes = 4 * 1024 * 1024
        for assetURL in assetURLs {
            let vals = try? assetURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard vals?.isSymbolicLink != true, vals?.isRegularFile == true else { continue }
            let resolvedAsset = assetURL.resolvingSymlinksInPath()
            guard resolvedAsset.path.hasPrefix(assetsPrefix),
                  resolvedAsset.path.hasPrefix(bundlePrefix) else { continue }
            let name = resolvedAsset.lastPathComponent
            let kind = AttachmentKind.from(filename: name)
            let mime = BlobStore.mimeType(forFilename: name)
            guard (kind == .image || kind == .gif),
                  ExportEngine.isSafeInlineImageMimeType(mime),
                  let data = try? Data(contentsOf: resolvedAsset),
                  data.count <= maxInlineBytes else {
                continue
            }
            let dataURI = "data:\(mime);base64,\(data.base64EncodedString())"
            inlineAssetDataURIs[name] = dataURI
            inlineAssetDataURIs["assets/\(name)"] = dataURI
        }

        let note = Note(title: displayTitle, body: rawBody)
        var bodyHTML = ExportEngine.toHTML(
            note: note,
            options: ExportOptions(keepTags: true, convertWikiLinksToHTML: false, embedImagesBase64: false, style: .plain)
        )

        // Extract inner <article class="engram-doc">...</article> cleanly and substitute embedded asset images
        if let start = bodyHTML.range(of: "<article class=\"engram-doc\">"),
           let end = bodyHTML.range(of: "</article>", range: start.upperBound..<bodyHTML.endIndex) {
            bodyHTML = String(bodyHTML[start.upperBound..<end.lowerBound])
        }
        for (ref, dataURI) in inlineAssetDataURIs {
            let escapedRef = escapeHTML(ref)
            bodyHTML = bodyHTML.replacingOccurrences(of: "src=\"\(escapedRef)\"", with: "src=\"\(dataURI)\"")
        }

        let versionStr = bundleInfo?.version.map { "v\($0)" } ?? "v2"
        let assetSummary = assetURLs.isEmpty
            ? "No assets"
            : "\(assetURLs.count) asset\(assetURLs.count == 1 ? "" : "s")"
        let creatorSummary = bundleInfo?.creatorIdentifier.map { " · \($0)" } ?? ""

        let html = """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="UTF-8">
        \(cspMeta)
        <title>\(escapeHTML(displayTitle))</title>
        <style>
        \(sharedStylesheet)
        .bundle-content { margin-top: 18px; font-size: 15px; line-height: 1.65; }
        .bundle-content h1 { font-size: 24px; margin: 0 0 12px; letter-spacing: -0.02em; }
        .bundle-content h2 { font-size: 19px; margin: 22px 0 8px; }
        .bundle-content h3 { font-size: 16px; margin: 18px 0 6px; }
        .bundle-content p { margin: 0 0 12px; }
        .bundle-content img { max-width: 100%; height: auto; border-radius: 8px; margin: 10px 0; }
        .bundle-content pre { background: var(--code-bg); padding: 12px 14px; border-radius: 8px; overflow-x: auto; font-family: ui-monospace, Menlo, monospace; font-size: 12.5px; }
        .bundle-content code { background: var(--code-bg); padding: 2px 5px; border-radius: 4px; font-family: ui-monospace, Menlo, monospace; font-size: 13px; }
        .bundle-content pre code { background: transparent; padding: 0; }
        .bundle-content blockquote { border-left: 3px solid var(--accent); margin: 12px 0; padding: 2px 0 2px 14px; color: var(--muted); }
        .bundle-content .callout { background: var(--card-bg); border: 1px solid var(--border); border-left: 3px solid var(--accent); border-radius: 8px; padding: 10px 14px; margin: 12px 0; }
        .bundle-content mark { background: rgba(240, 200, 75, 0.35); color: inherit; padding: 1px 3px; border-radius: 3px; }
        .bundle-content hr { border: none; border-top: 1px solid var(--border); margin: 18px 0; }
        .bundle-content ul.tasks { list-style: none; padding-left: 4px; }
        </style>
        </head>
        <body>
          <header class="doc-header">
            <div class="eyebrow">TextBundle \(escapeHTML(versionStr)) · \(escapeHTML(assetSummary))\(escapeHTML(creatorSummary))</div>
          </header>
          <article class="bundle-content">
            \(bodyHTML)
          </article>
        </body>
        </html>
        """
        return (displayTitle, html)
    }

    private static func renderFallbackHTML(for fileURL: URL) -> String {
        let name = escapeHTML(fileURL.lastPathComponent)
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head><meta charset="UTF-8">\(cspMeta)<title>\(name)</title><style>\(sharedStylesheet)</style></head>
        <body>
          <header class="doc-header">
            <div class="eyebrow">Engram Preview</div>
            <h1>\(name)</h1>
            <p class="subtitle">Unsupported preview format.</p>
          </header>
        </body>
        </html>
        """
    }

    // MARK: - Shared Styling & Escaping

    private static let sharedStylesheet = """
    :root {
      --bg: #F8F6F1;
      --card-bg: #FFFFFF;
      --fg: #1F2126;
      --muted: #656A75;
      --border: rgba(27, 28, 32, 0.10);
      --code-bg: rgba(27, 28, 32, 0.06);
      --accent: #C84B31;
      --accent-soft: rgba(200, 75, 49, 0.12);
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --bg: #1B1C20;
        --card-bg: #24262B;
        --fg: #F2F0EB;
        --muted: #A1A6B2;
        --border: rgba(255, 255, 255, 0.10);
        --code-bg: rgba(255, 255, 255, 0.07);
        --accent: #E0624A;
        --accent-soft: rgba(224, 98, 74, 0.18);
      }
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      padding: 28px 34px 40px;
      background: var(--bg);
      color: var(--fg);
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
      -webkit-font-smoothing: antialiased;
    }
    .doc-header { border-bottom: 1px solid var(--border); padding-bottom: 14px; }
    .eyebrow {
      font-size: 11px;
      font-weight: 600;
      text-transform: uppercase;
      letter-spacing: 0.06em;
      color: var(--accent);
      margin-bottom: 6px;
    }
    .doc-header h1 { margin: 0; font-size: 21px; font-weight: 700; letter-spacing: -0.02em; }
    .subtitle { margin: 5px 0 0; font-size: 12.5px; color: var(--muted); }
    .section-heading { font-size: 12px; font-weight: 600; text-transform: uppercase; letter-spacing: 0.05em; color: var(--muted); margin: 0 0 10px; }
    """

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
