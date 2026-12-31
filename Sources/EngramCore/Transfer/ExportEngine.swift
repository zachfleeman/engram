import Foundation

public enum ExportFormat: String, Codable, Sendable, CaseIterable {
    case markdown = "md"
    case plainText = "txt"
    case textBundle = "textbundle"
    case html = "html"
    case rtf = "rtf"
    case docx = "docx"
    case epub = "epub"
    case pdf = "pdf"

    public var label: String {
        switch self {
        case .markdown: "Markdown (.md)"
        case .plainText: "Plain Text (.txt)"
        case .textBundle: "TextBundle v2 (.textbundle)"
        case .html: "HTML (.html)"
        case .rtf: "Rich Text (.rtf)"
        case .docx: "Word Document (.docx)"
        case .epub: "ePub Book (.epub)"
        case .pdf: "PDF (.pdf)"
        }
    }
}

public enum ExportStyle: String, Codable, Sendable, CaseIterable {
    case plain
    case manuscript
    case modern
    case compact
    case appTheme

    public var label: String {
        switch self {
        case .plain: "Plain"
        case .manuscript: "Manuscript"
        case .modern: "Modern"
        case .compact: "Compact"
        case .appTheme: "Match App Theme"
        }
    }
}

public struct ExportOptions: Sendable {
    public var keepTags: Bool
    public var convertWikiLinksToHTML: Bool
    public var embedImagesBase64: Bool
    public var style: ExportStyle
    public var theme: EngramTheme

    public init(
        keepTags: Bool = true,
        convertWikiLinksToHTML: Bool = true,
        embedImagesBase64: Bool = true,
        style: ExportStyle = .modern,
        theme: EngramTheme = .graphite
    ) {
        self.keepTags = keepTags
        self.convertWikiLinksToHTML = convertWikiLinksToHTML
        self.embedImagesBase64 = embedImagesBase64
        self.style = style
        self.theme = theme
    }
}

/// Pure-Swift export engine supporting Markdown, TXT, TextBundle v2, HTML, RTF, DOCX, and ePub 3
/// (with WebKit PDF/JPG print integration layered in the macOS app shell).
public enum ExportEngine {
    public static func prepareBody(_ body: String, options: ExportOptions) -> String {
        var text = body
        if !options.keepTags {
            let parsed = MarkdownParser().parse(text)
            let tagRanges = parsed.spans.compactMap { span -> NSRange? in
                if case .tag = span.kind { return span.range }
                return nil
            }
            var ns = text as NSString
            for r in tagRanges.reversed() {
                ns = ns.replacingCharacters(in: r, with: "") as NSString
            }
            text = ns as String
        }
        return text
    }

    public static func toPlainText(note: Note, options: ExportOptions = ExportOptions()) -> String {
        let body = prepareBody(note.body, options: options)
        return body
            .components(separatedBy: "\n")
            .map { line -> String in
                var s = line
                while s.hasPrefix("#") { s.removeFirst() }
                if s.hasPrefix(" ") && line.hasPrefix("#") { s.removeFirst() }
                s = s.replacingOccurrences(of: "***", with: "")
                s = s.replacingOccurrences(of: "**", with: "")
                s = s.replacingOccurrences(of: "~~", with: "")
                s = s.replacingOccurrences(of: "==", with: "")
                s = s.replacingOccurrences(of: "`", with: "")
                return s
            }
            .joined(separator: "\n")
    }

    public static func toHTML(
        note: Note,
        attachments: [AttachmentRecord] = [],
        blobStore: BlobStore? = nil,
        options: ExportOptions = ExportOptions()
    ) -> String {
        let body = prepareBody(note.body, options: options)
        let css = stylesheet(for: options)
        let htmlBody = renderMarkdownToHTMLBody(body, attachments: attachments, blobStore: blobStore, options: options)
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline';">
        <title>\(escapeHTML(note.displayTitle))</title>
        <style>
        \(css)
        </style>
        </head>
        <body>
        <article class="engram-doc">
        \(htmlBody)
        </article>
        </body>
        </html>
        """
    }

    public static func toRTF(note: Note, options: ExportOptions = ExportOptions()) -> Data {
        let body = prepareBody(note.body, options: options)
        var rtf = "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica Neue;}{\\f1 Menlo;}}\n\\f0\\fs28\n"
        for rawLine in body.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") {
                rtf += "{\\b\\fs44 \(escapeRTF(String(trimmed.dropFirst(2))))}\\par\\par\n"
            } else if trimmed.hasPrefix("## ") {
                rtf += "{\\b\\fs36 \(escapeRTF(String(trimmed.dropFirst(3))))}\\par\\par\n"
            } else if trimmed.hasPrefix("### ") {
                rtf += "{\\b\\fs30 \(escapeRTF(String(trimmed.dropFirst(4))))}\\par\n"
            } else if trimmed.isEmpty {
                rtf += "\\par\n"
            } else {
                rtf += "\(escapeRTF(rawLine))\\par\n"
            }
        }
        rtf += "}"
        return Data(rtf.utf8)
    }

    /// Generates a valid OOXML `.docx` Word document in pure Swift.
    public static func toDOCX(note: Note, options: ExportOptions = ExportOptions()) -> Data {
        let body = prepareBody(note.body, options: options)
        var paragraphsXML = ""
        for rawLine in body.components(separatedBy: "\n") {
            var styleAttr = ""
            var text = rawLine
            if rawLine.hasPrefix("# ") {
                styleAttr = "<w:pPr><w:pStyle w:val=\"Heading1\"/></w:pPr>"
                text = String(rawLine.dropFirst(2))
            } else if rawLine.hasPrefix("## ") {
                styleAttr = "<w:pPr><w:pStyle w:val=\"Heading2\"/></w:pPr>"
                text = String(rawLine.dropFirst(3))
            } else if rawLine.hasPrefix("### ") {
                styleAttr = "<w:pPr><w:pStyle w:val=\"Heading3\"/></w:pPr>"
                text = String(rawLine.dropFirst(4))
            }
            paragraphsXML += "<w:p>\(styleAttr)<w:r><w:t xml:space=\"preserve\">\(escapeXML(text))</w:t></w:r></w:p>\n"
        }

        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
          <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
        </Types>
        """
        let rels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """
        let docRels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
        """
        let styles = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:rPr><w:b/><w:sz w:val="40"/></w:rPr></w:style>
          <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:rPr><w:b/><w:sz w:val="32"/></w:rPr></w:style>
          <w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/><w:rPr><w:b/><w:sz w:val="26"/></w:rPr></w:style>
        </w:styles>
        """
        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            \(paragraphsXML)
          </w:body>
        </w:document>
        """

        return ZipArchive.create(entries: [
            ZipArchive.Entry(path: "[Content_Types].xml", data: Data(contentTypes.utf8)),
            ZipArchive.Entry(path: "_rels/.rels", data: Data(rels.utf8)),
            ZipArchive.Entry(path: "word/_rels/document.xml.rels", data: Data(docRels.utf8)),
            ZipArchive.Entry(path: "word/styles.xml", data: Data(styles.utf8)),
            ZipArchive.Entry(path: "word/document.xml", data: Data(documentXML.utf8))
        ])
    }

    /// Generates a valid ePub 3 archive containing one or more notes as styled XHTML chapters.
    public static func toEPub(notes: [Note], title: String, options: ExportOptions = ExportOptions()) -> Data {
        let bookID = UUID().uuidString.lowercased()
        let css = stylesheet(for: options)
        var entries: [ZipArchive.Entry] = [
            // ePub spec requires uncompressed `mimetype` as the very first ZIP entry
            ZipArchive.Entry(path: "mimetype", data: Data("application/epub+zip".utf8), storeUncompressed: true),
            ZipArchive.Entry(path: "META-INF/container.xml", data: Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """.utf8)),
            ZipArchive.Entry(path: "OEBPS/style.css", data: Data(css.utf8))
        ]

        var manifestItems = "<item id=\"css\" href=\"style.css\" media-type=\"text/css\"/>\n<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>\n"
        var spineItems = ""
        var navLinks = ""

        for (idx, note) in notes.enumerated() where !note.locked {
            let chapFile = "chapter_\(idx + 1).xhtml"
            let chapID = "chap\(idx + 1)"
            let bodyHTML = renderMarkdownToHTMLBody(prepareBody(note.body, options: options), attachments: [], blobStore: nil, options: options)
            let xhtml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml">
            <head><title>\(escapeXML(note.displayTitle))</title><link rel="stylesheet" href="style.css"/></head>
            <body><article class="engram-doc">\(bodyHTML)</article></body>
            </html>
            """
            entries.append(ZipArchive.Entry(path: "OEBPS/\(chapFile)", data: Data(xhtml.utf8)))
            manifestItems += "<item id=\"\(chapID)\" href=\"\(chapFile)\" media-type=\"application/xhtml+xml\"/>\n"
            spineItems += "<itemref idref=\"\(chapID)\"/>\n"
            navLinks += "<li><a href=\"\(chapFile)\">\(escapeXML(note.displayTitle))</a></li>\n"
        }

        let navXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head><title>Table of Contents</title></head>
        <body><nav epub:type="toc"><h1>Contents</h1><ol>\(navLinks)</ol></nav></body>
        </html>
        """
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="uid">urn:uuid:\(bookID)</dc:identifier>
            <dc:title>\(escapeXML(title))</dc:title>
            <dc:language>en</dc:language>
            <meta property="dcterms:modified">\(ISO8601DateFormatter().string(from: Date()))</meta>
          </metadata>
          <manifest>\(manifestItems)</manifest>
          <spine>\(spineItems)</spine>
        </package>
        """
        entries.append(ZipArchive.Entry(path: "OEBPS/nav.xhtml", data: Data(navXHTML.utf8)))
        entries.append(ZipArchive.Entry(path: "OEBPS/content.opf", data: Data(opf.utf8)))
        return ZipArchive.create(entries: entries)
    }

    /// Writes a standard TextBundle v2 directory (`info.json` + `text.markdown` + `assets/`).
    public static func writeTextBundle(
        note: Note,
        attachments: [AttachmentRecord],
        blobStore: BlobStore,
        to bundleURL: URL,
        options: ExportOptions = ExportOptions()
    ) throws {
        guard !note.locked else { throw EngramError.noteLocked(note.id) }
        let fm = FileManager.default
        try fm.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "version": 2,
            "type": "net.daringfireball.markdown",
            "creatorIdentifier": EngramCoreVersion.bundleIdentifier,
            "transient": false
        ]
        let infoData = try JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys])
        try infoData.write(to: bundleURL.appendingPathComponent("info.json"), options: [.atomic])

        var md = prepareBody(note.body, options: options)
        if !attachments.isEmpty {
            let assetsDir = bundleURL.appendingPathComponent("assets", isDirectory: true)
            try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
            let resolvedAssets = assetsDir.resolvingSymlinksInPath().path
            let assetsPrefix = resolvedAssets.hasSuffix("/") ? resolvedAssets : resolvedAssets + "/"
            for att in attachments {
                let safeName = BlobStore.sanitizeFilename(att.filename)
                let dest = assetsDir.appendingPathComponent(safeName).standardizedFileURL
                guard dest.path.hasPrefix(assetsPrefix) else { continue }
                if let data = try? blobStore.read(hash: att.blobHash) {
                    try data.write(to: dest, options: [.atomic])
                    md = md.replacingOccurrences(of: "(\(att.filename))", with: "(assets/\(safeName))")
                }
            }
        }
        try Data(md.utf8).write(to: bundleURL.appendingPathComponent("text.markdown"), options: [.atomic])
    }

    /// Exports a tag hierarchy as nested folders.
    public static func exportTagHierarchy(
        engine: EngramEngine,
        tagPrefix: String?,
        to destinationDir: URL,
        format: ExportFormat = .markdown,
        options: ExportOptions = ExportOptions()
    ) async throws -> Int {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        let resolvedDest = destinationDir.resolvingSymlinksInPath().path
        let destPrefix = resolvedDest.hasSuffix("/") ? resolvedDest : resolvedDest + "/"

        let section: LibrarySection = tagPrefix.map { .tag($0) } ?? .notes
        let summaries = try await engine.reader.listNotes(section: section)
        var exported = 0

        for summary in summaries where !summary.locked {
            guard let note = try await engine.reader.fetchNote(id: summary.id) else { continue }
            let atts = try await engine.reader.listAttachments(noteID: note.id)

            // Determine subfolder from first matching tag path
            var targetFolder = destinationDir
            if let firstTag = note.tags.first(where: { tag in
                guard let prefix = tagPrefix else { return true }
                return tag.caseInsensitiveCompare(prefix) == .orderedSame || tag.lowercased().hasPrefix(prefix.lowercased() + "/")
            }) {
                for comp in firstTag.split(separator: "/") {
                    targetFolder = targetFolder.appendingPathComponent(sanitizeFilename(String(comp)), isDirectory: true)
                }
            }
            let standardizedTarget = targetFolder.standardizedFileURL.path
            guard standardizedTarget == resolvedDest || standardizedTarget.hasPrefix(destPrefix) else {
                throw EngramError.ioError("Refused export destination outside target directory.")
            }
            try fm.createDirectory(at: targetFolder, withIntermediateDirectories: true)
            let stem = sanitizeFilename(note.displayTitle)

            switch format {
            case .markdown:
                let url = targetFolder.appendingPathComponent("\(stem).md")
                try Data(prepareBody(note.body, options: options).utf8).write(to: url, options: [.atomic])
            case .plainText:
                let url = targetFolder.appendingPathComponent("\(stem).txt")
                try Data(toPlainText(note: note, options: options).utf8).write(to: url, options: [.atomic])
            case .textBundle:
                let url = targetFolder.appendingPathComponent("\(stem).textbundle")
                try writeTextBundle(note: note, attachments: atts, blobStore: engine.blobStore, to: url, options: options)
            case .html, .pdf:
                let url = targetFolder.appendingPathComponent("\(stem).html")
                try Data(toHTML(note: note, attachments: atts, blobStore: engine.blobStore, options: options).utf8).write(to: url, options: [.atomic])
            case .rtf:
                let url = targetFolder.appendingPathComponent("\(stem).rtf")
                try toRTF(note: note, options: options).write(to: url, options: [.atomic])
            case .docx:
                let url = targetFolder.appendingPathComponent("\(stem).docx")
                try toDOCX(note: note, options: options).write(to: url, options: [.atomic])
            case .epub:
                let url = targetFolder.appendingPathComponent("\(stem).epub")
                try toEPub(notes: [note], title: note.displayTitle, options: options).write(to: url, options: [.atomic])
            }
            exported += 1
        }
        return exported
    }

    // MARK: - Markdown -> Safe HTML Renderer

    private static func renderMarkdownToHTMLBody(
        _ markdown: String,
        attachments: [AttachmentRecord],
        blobStore: BlobStore?,
        options: ExportOptions
    ) -> String {
        let lines = markdown.components(separatedBy: "\n")
        var out: [String] = []
        var i = 0
        var inUL = false

        func closeLists() {
            if inUL { out.append("</ul>"); inUL = false }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code block / Mermaid
            if trimmed.hasPrefix("```") {
                closeLists()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                i += 1
                let code = escapeHTML(codeLines.joined(separator: "\n"))
                if lang.lowercased() == "mermaid" {
                    out.append("<div class=\"mermaid\">\(code)</div>")
                } else {
                    out.append("<pre><code class=\"language-\(escapeHTML(lang))\">\(code)</code></pre>")
                }
                continue
            }

            // Callout block
            if trimmed.hasPrefix("> [!"), let endB = trimmed.firstIndex(of: "]") {
                closeLists()
                let kindStr = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 4)..<endB]).uppercased()
                let title = String(trimmed[trimmed.index(after: endB)...]).trimmingCharacters(in: .whitespaces)
                var bodyLines: [String] = []
                i += 1
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    let stripped = lines[i].trimmingCharacters(in: .whitespaces).dropFirst().trimmingCharacters(in: .whitespaces)
                    bodyLines.append(renderInlineHTML(stripped, attachments: attachments, blobStore: blobStore, options: options))
                    i += 1
                }
                let heading = title.isEmpty ? kindStr.capitalized : title
                out.append("<div class=\"callout callout-\(kindStr.lowercased())\"><strong>\(escapeHTML(heading))</strong><p>\(bodyLines.joined(separator: "<br/>"))</p></div>")
                continue
            }

            // Horizontal rule
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                closeLists()
                out.append("<hr/>")
                i += 1
                continue
            }

            // Headings
            if let hLevel = headingLevel(trimmed) {
                closeLists()
                let content = String(trimmed.dropFirst(hLevel)).trimmingCharacters(in: .whitespaces)
                out.append("<h\(hLevel)>\(renderInlineHTML(content, attachments: attachments, blobStore: blobStore, options: options))</h\(hLevel)>")
                i += 1
                continue
            }

            // Task / bullet list
            if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
                if !inUL { out.append("<ul class=\"tasks\">"); inUL = true }
                let checked = !trimmed.hasPrefix("- [ ] ")
                let text = String(trimmed.dropFirst(6))
                out.append("<li><input type=\"checkbox\" disabled\(checked ? " checked" : "")/> \(renderInlineHTML(text, attachments: attachments, blobStore: blobStore, options: options))</li>")
                i += 1
                continue
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                if !inUL { out.append("<ul>"); inUL = true }
                let text = String(trimmed.dropFirst(2))
                out.append("<li>\(renderInlineHTML(text, attachments: attachments, blobStore: blobStore, options: options))</li>")
                i += 1
                continue
            }

            if trimmed.hasPrefix("> ") {
                closeLists()
                out.append("<blockquote>\(renderInlineHTML(String(trimmed.dropFirst(2)), attachments: attachments, blobStore: blobStore, options: options))</blockquote>")
                i += 1
                continue
            }

            if trimmed.isEmpty {
                closeLists()
                i += 1
                continue
            }

            closeLists()
            out.append("<p>\(renderInlineHTML(line, attachments: attachments, blobStore: blobStore, options: options))</p>")
            i += 1
        }
        closeLists()
        return out.joined(separator: "\n")
    }

    /// Validates an RFC 6838 MIME type (`type/subtype` with safe token characters only).
    public static func isSafeMimeType(_ mime: String) -> Bool {
        let trimmed = mime.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128 else { return false }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        func isValidToken(_ s: Substring) -> Bool {
            for scalar in s.unicodeScalars {
                let v = scalar.value
                let ok = (v >= 0x30 && v <= 0x39)
                    || (v >= 0x41 && v <= 0x5A)
                    || (v >= 0x61 && v <= 0x7A)
                    || v == 0x2D || v == 0x2E || v == 0x2B || v == 0x5F
                if !ok { return false }
            }
            return true
        }
        return isValidToken(parts[0]) && isValidToken(parts[1])
    }

    /// Strictly allows non-scripting raster image MIME types for inline `data:` URIs.
    public static func isSafeInlineImageMimeType(_ mime: String) -> Bool {
        let lower = mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isSafeMimeType(lower) else { return false }
        switch lower {
        case "image/png", "image/jpeg", "image/jpg", "image/gif", "image/webp", "image/heic", "image/avif", "image/bmp", "image/tiff":
            return true
        default:
            return false
        }
    }

    private static func isSafeHTMLHref(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("mailto:") || lower.hasPrefix("#") {
            return true
        }
        // Reject any other explicit scheme (javascript:, data:, vbscript:, file:, etc.)
        if let colon = lower.firstIndex(of: ":") {
            let beforeColon = lower[..<colon]
            if !beforeColon.contains("/") {
                return false
            }
        }
        return true
    }

    /// Single-pass recursive-descent inline Markdown -> HTML renderer.
    /// Prevents stacked-regex attribute breakouts such as `![x]([[a onerror=...]])`.
    private static func renderInlineHTML(
        _ line: String,
        attachments: [AttachmentRecord],
        blobStore: BlobStore?,
        options: ExportOptions
    ) -> String {
        var out = ""
        var i = line.startIndex
        let end = line.endIndex

        func startsWith(_ token: String, at idx: String.Index) -> Bool {
            line[idx...].hasPrefix(token)
        }

        while i < end {
            let ch = line[i]

            // 1. Inline code `...`
            if ch == "`" {
                let after = line.index(after: i)
                if let close = line[after...].firstIndex(of: "`"), close > after {
                    out += "<code>\(escapeHTML(String(line[after..<close])))</code>"
                    i = line.index(after: close)
                    continue
                }
            }

            // 2. Images ![alt](src){width=N}
            if ch == "!", startsWith("![", at: i) {
                let altStart = line.index(i, offsetBy: 2)
                if let altEnd = line[altStart...].firstIndex(of: "]"),
                   line.index(after: altEnd) < end,
                   line[line.index(after: altEnd)] == "(" {
                    let srcStart = line.index(altEnd, offsetBy: 2)
                    if let srcEnd = line[srcStart...].firstIndex(of: ")") {
                        let alt = String(line[altStart..<altEnd])
                        let src = String(line[srcStart..<srcEnd]).trimmingCharacters(in: .whitespaces)
                        var nextIdx = line.index(after: srcEnd)
                        var widthAttr = ""
                        if nextIdx < end, line[nextIdx...].hasPrefix("{width=") {
                            let wStart = line.index(nextIdx, offsetBy: 7)
                            if let wEnd = line[wStart...].firstIndex(of: "}") {
                                let wDigits = String(line[wStart..<wEnd])
                                if !wDigits.isEmpty, wDigits.allSatisfy(\.isNumber) {
                                    widthAttr = " width=\"\(wDigits)\""
                                    nextIdx = line.index(after: wEnd)
                                }
                            }
                        }

                        var finalSrc: String? = nil
                        if options.embedImagesBase64,
                           let att = attachments.first(where: { $0.filename == src }),
                           let data = try? blobStore?.read(hash: att.blobHash) {
                            let mime = isSafeInlineImageMimeType(att.mimeType)
                                ? att.mimeType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                                : (isSafeInlineImageMimeType(BlobStore.mimeType(forFilename: att.filename))
                                    ? BlobStore.mimeType(forFilename: att.filename)
                                    : nil)
                            if let mime {
                                finalSrc = "data:\(mime);base64,\(data.base64EncodedString())"
                            }
                        } else if isSafeHTMLHref(src) {
                            finalSrc = src
                        }

                        if let finalSrc {
                            out += "<img src=\"\(escapeHTML(finalSrc))\" alt=\"\(escapeHTML(alt))\"\(widthAttr)/>"
                        } else {
                            out += escapeHTML(String(line[i..<nextIdx]))
                        }
                        i = nextIdx
                        continue
                    }
                }
            }

            // 3. Wiki links [[Target|Alias]]
            if options.convertWikiLinksToHTML, ch == "[", startsWith("[[", at: i) {
                let innerStart = line.index(i, offsetBy: 2)
                if let closeRange = line.range(of: "]]", range: innerStart..<end), closeRange.lowerBound > innerStart {
                    let inner = String(line[innerStart..<closeRange.lowerBound])
                    let parts = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                    let target = String(parts[0])
                    let label = parts.count > 1 ? String(parts[1]) : target
                    let href = "\(sanitizeFilename(target)).html"
                    out += "<a href=\"\(escapeHTML(href))\">\(escapeHTML(label))</a>"
                    i = closeRange.upperBound
                    continue
                }
            }

            // 4. Markdown links [label](url)
            if ch == "[" {
                let labelStart = line.index(after: i)
                if let labelEnd = line[labelStart...].firstIndex(of: "]"),
                   line.index(after: labelEnd) < end,
                   line[line.index(after: labelEnd)] == "(" {
                    let urlStart = line.index(labelEnd, offsetBy: 2)
                    if let urlEnd = line[urlStart...].firstIndex(of: ")") {
                        let label = String(line[labelStart..<labelEnd])
                        let url = String(line[urlStart..<urlEnd]).trimmingCharacters(in: .whitespaces)
                        if isSafeHTMLHref(url) {
                            out += "<a href=\"\(escapeHTML(url))\">\(escapeHTML(label))</a>"
                        } else {
                            out += escapeHTML(label)
                        }
                        i = line.index(after: urlEnd)
                        continue
                    }
                }
            }

            // 5. Bold **...**
            if ch == "*", startsWith("**", at: i) {
                let innerStart = line.index(i, offsetBy: 2)
                if let closeRange = line.range(of: "**", range: innerStart..<end), closeRange.lowerBound > innerStart {
                    let inner = String(line[innerStart..<closeRange.lowerBound])
                    out += "<strong>\(renderInlineHTML(inner, attachments: attachments, blobStore: blobStore, options: options))</strong>"
                    i = closeRange.upperBound
                    continue
                }
            }

            // 6. Italic *...*
            if ch == "*" {
                let innerStart = line.index(after: i)
                if innerStart < end, line[innerStart] != "*",
                   let close = line[innerStart...].firstIndex(of: "*"), close > innerStart {
                    let inner = String(line[innerStart..<close])
                    out += "<em>\(renderInlineHTML(inner, attachments: attachments, blobStore: blobStore, options: options))</em>"
                    i = line.index(after: close)
                    continue
                }
            }

            // 7. Strikethrough ~~...~~
            if ch == "~", startsWith("~~", at: i) {
                let innerStart = line.index(i, offsetBy: 2)
                if let closeRange = line.range(of: "~~", range: innerStart..<end), closeRange.lowerBound > innerStart {
                    let inner = String(line[innerStart..<closeRange.lowerBound])
                    out += "<del>\(renderInlineHTML(inner, attachments: attachments, blobStore: blobStore, options: options))</del>"
                    i = closeRange.upperBound
                    continue
                }
            }

            // 8. Highlight =={color}text== or ==text==
            if ch == "=", startsWith("==", at: i) {
                let innerStart = line.index(i, offsetBy: 2)
                if let closeRange = line.range(of: "==", range: innerStart..<end), closeRange.lowerBound > innerStart {
                    var inner = String(line[innerStart..<closeRange.lowerBound])
                    if inner.hasPrefix("{"), let braceEnd = inner.firstIndex(of: "}") {
                        let colorName = inner[inner.index(after: inner.startIndex)..<braceEnd]
                        if ["yellow", "green", "blue", "pink", "violet"].contains(String(colorName)) {
                            inner = String(inner[inner.index(after: braceEnd)...])
                        }
                    }
                    out += "<mark>\(renderInlineHTML(inner, attachments: attachments, blobStore: blobStore, options: options))</mark>"
                    i = closeRange.upperBound
                    continue
                }
            }

            out += escapeHTML(String(ch))
            i = line.index(after: i)
        }
        return out
    }

    private static func safeCSSColor(_ value: String, fallback: String) -> String {
        EngramTheme.isValidHexColor(value) ? value : fallback
    }

    private static func stylesheet(for options: ExportOptions) -> String {
        switch options.style {
        case .manuscript:
            return """
            body { background: #FAF7F0; color: #2B2620; font-family: "Source Serif 4", Georgia, serif; font-size: 17px; line-height: 1.7; max-width: 700px; margin: 48px auto; padding: 0 24px; }
            h1, h2, h3 { font-weight: 700; color: #1A1612; }
            code, pre { font-family: "JetBrains Mono", Menlo, monospace; background: #EFEAE0; border-radius: 4px; }
            pre { padding: 14px; overflow-x: auto; } code { padding: 2px 5px; }
            blockquote { border-left: 3px solid #B35C2E; padding-left: 14px; color: #63584B; margin-left: 0; }
            .callout { padding: 12px 16px; border-radius: 6px; background: #F0EAE0; border-left: 4px solid #B35C2E; margin: 14px 0; }
            mark { background: #F7E294; padding: 1px 3px; border-radius: 3px; }
            """
        case .compact:
            return """
            body { background: #FFFFFF; color: #222; font-family: "Inter", -apple-system, sans-serif; font-size: 13.5px; line-height: 1.45; max-width: 760px; margin: 28px auto; padding: 0 20px; }
            pre { background: #F4F5F7; padding: 10px; border-radius: 5px; } code { font-family: "JetBrains Mono", monospace; }
            """
        case .appTheme:
            let p = options.theme.palette
            let bg = safeCSSColor(p.editorBg, fallback: "#FFFFFF")
            let fg = safeCSSColor(p.text, fallback: "#232529")
            let hd = safeCSSColor(p.heading, fallback: "#1A1A1A")
            let lnk = safeCSSColor(p.link, fallback: "#D94343")
            let cBg = safeCSSColor(p.codeBg, fallback: "#F4F5F7")
            let cFg = safeCSSColor(p.codeFg, fallback: "#232529")
            let qBar = safeCSSColor(p.quoteBar, fallback: "#D94343")
            let qTxt = safeCSSColor(p.quoteText, fallback: "#555B66")
            let hlY = safeCSSColor(p.hlYellow, fallback: "#FFF09A")
            return """
            body { background: \(bg); color: \(fg); font-family: "Inter", -apple-system, sans-serif; font-size: 16px; line-height: 1.6; max-width: 720px; margin: 44px auto; padding: 0 24px; }
            h1, h2, h3 { color: \(hd); } a { color: \(lnk); }
            code, pre { font-family: "JetBrains Mono", monospace; background: \(cBg); color: \(cFg); border-radius: 5px; }
            pre { padding: 14px; } code { padding: 2px 5px; }
            blockquote { border-left: 3px solid \(qBar); color: \(qTxt); padding-left: 14px; margin-left: 0; }
            mark { background: \(hlY); padding: 1px 3px; border-radius: 3px; }
            """
        case .plain, .modern:
            let accent = options.style == .modern ? "#D94343" : "#333333"
            return """
            body { background: #FFFFFF; color: #232529; font-family: "Inter", -apple-system, sans-serif; font-size: 16px; line-height: 1.6; max-width: 720px; margin: 44px auto; padding: 0 24px; }
            h1, h2 { color: \(accent); } a { color: \(accent); }
            code, pre { font-family: "JetBrains Mono", Menlo, monospace; background: #F4F5F7; border-radius: 5px; }
            pre { padding: 14px; overflow-x: auto; } code { padding: 2px 5px; }
            blockquote { border-left: 3px solid \(accent); padding-left: 14px; color: #555B66; margin-left: 0; }
            .callout { padding: 12px 16px; border-radius: 8px; background: #F5F7FA; border-left: 4px solid \(accent); margin: 14px 0; }
            mark { background: #FFF09A; padding: 1px 3px; border-radius: 3px; }
            ul.tasks { list-style: none; padding-left: 4px; }
            """
        }
    }

    private static func headingLevel(_ line: String) -> Int? {
        var c = 0
        for ch in line {
            if ch == "#" { c += 1 } else { break }
        }
        guard (1...6).contains(c), line.count > c, line[line.index(line.startIndex, offsetBy: c)] == " " else {
            return nil
        }
        return c
    }

    private static func replaceRegex(_ s: String, _ pattern: String, _ template: String) -> String {
        guard let r = try? NSRegularExpression(pattern: pattern) else { return s }
        return r.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }

    private static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func escapeXML(_ s: String) -> String {
        escapeHTML(s).replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func escapeRTF(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "{", with: "\\{")
            .replacingOccurrences(of: "}", with: "\\}")
    }

    public static func sanitizeFilename(_ name: String) -> String {
        var cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        while cleaned.hasSuffix(".") { cleaned.removeLast() }
        cleaned = cleaned.replacingOccurrences(of: "..", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned.allSatisfy({ $0 == "-" || $0 == "." || $0.isWhitespace }) {
            return "Untitled"
        }
        return String(cleaned.prefix(120))
    }
}
