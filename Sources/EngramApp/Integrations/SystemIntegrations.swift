#if os(macOS)
import AppKit
#else
import UIKit
#endif
import WebKit
import PDFKit
import CoreSpotlight
import UniformTypeIdentifiers
import AppIntents
import EngramCore

// MARK: - CoreSpotlight Indexer

/// CoreSpotlight integration indexing unlocked notes for macOS Spotlight search.
/// Locked, trashed, or deleted notes are strictly de-indexed immediately.
public enum SpotlightIndexer {
    private static let domainIdentifier = "com.zfleeman.engram.notes"

    public static func index(note: Note) {
        if note.locked || note.trashed || note.deleted {
            remove(noteID: note.id)
            return
        }
        let attrs = CSSearchableItemAttributeSet(contentType: .text)
        attrs.title = note.displayTitle
        attrs.contentDescription = note.snippet
        attrs.keywords = note.tags
        attrs.contentModificationDate = Date(timeIntervalSince1970: Double(note.modifiedAt) / 1000.0)
        attrs.contentCreationDate = Date(timeIntervalSince1970: Double(note.createdAt) / 1000.0)

        let item = CSSearchableItem(
            uniqueIdentifier: note.id,
            domainIdentifier: domainIdentifier,
            attributeSet: attrs
        )
        CSSearchableIndex.default().indexSearchableItems([item])
    }

    public static func remove(noteID: String) {
        CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: [noteID])
    }
}

// MARK: - Zero-Network WebKit PDF Exporter

/// Zero-network WebKit HTML -> PDF exporter for styled PDF documents & Print.
@MainActor
public final class WebKitPDFExporter: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Data, Error>?

    public func renderPDF(html: String) async throws -> Data {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 612, height: 792), configuration: config)
        wv.navigationDelegate = self
        self.webView = wv

        let cspTag = #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline';">"#
        let hardenedHTML: String
        if html.contains("Content-Security-Policy") {
            hardenedHTML = html
        } else if let headRange = html.range(of: "<head>", options: [.caseInsensitive]) {
            var copy = html
            copy.insert(contentsOf: "\n\(cspTag)\n", at: headRange.upperBound)
            hardenedHTML = copy
        } else {
            hardenedHTML = "\(cspTag)\n\(html)"
        }

        return try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            wv.loadHTMLString(hardenedHTML, baseURL: nil)
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let pdfConfig = WKPDFConfiguration()
        webView.createPDF(configuration: pdfConfig) { [weak self] result in
            Task { @MainActor in
                guard let self, let cont = self.continuation else { return }
                self.continuation = nil
                self.webView = nil
                cont.resume(with: result)
            }
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        guard let cont = continuation else { return }
        continuation = nil
        self.webView = nil
        cont.resume(throwing: error)
    }

    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Strictly zero-network during PDF export
        if navigationAction.request.url?.scheme == "about" || navigationAction.request.url == nil {
            return .allow
        }
        return .cancel
    }
}

// MARK: - Copy As Clipboard Exporter

public enum CopyAsFormat: String, Codable, Sendable, CaseIterable {
    case markdown
    case html
    case rtf
    case plainText

    public var label: String {
        switch self {
        case .markdown: "Markdown"
        case .html: "HTML"
        case .rtf: "Rich Text"
        case .plainText: "Plain Text"
        }
    }
}

/// Copies a note to `NSPasteboard.general` in Markdown, HTML, Rich Text, or Plain Text
/// using standard macOS UTIs (`.string`, `.html`, `.rtf`).
@MainActor
public enum EngramClipboardExporter {
    public static func copyAs(
        format: CopyAsFormat,
        note: Note,
        attachments: [AttachmentRecord] = [],
        blobStore: BlobStore? = nil,
        theme: EngramTheme = .graphite
    ) {
        if note.locked && note.body.isEmpty { return }
        let opts = ExportOptions(theme: theme)
        #if os(macOS)
        let pb = NSPasteboard.general
        pb.clearContents()
        let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

        switch format {
        case .markdown:
            let types: [NSPasteboard.PasteboardType] = note.locked ? [.string, concealedType, transientType] : [.string]
            pb.declareTypes(types, owner: nil)
            pb.setString(ExportEngine.prepareBody(note.body, options: opts), forType: .string)

        case .plainText:
            let types: [NSPasteboard.PasteboardType] = note.locked ? [.string, concealedType, transientType] : [.string]
            pb.declareTypes(types, owner: nil)
            pb.setString(ExportEngine.toPlainText(note: note, options: opts), forType: .string)

        case .html:
            let html = ExportEngine.toHTML(note: note, attachments: attachments, blobStore: blobStore, options: opts)
            let plain = ExportEngine.toPlainText(note: note, options: opts)
            let types: [NSPasteboard.PasteboardType] = note.locked ? [.html, .string, concealedType, transientType] : [.html, .string]
            pb.declareTypes(types, owner: nil)
            pb.setString(html, forType: .html)
            pb.setString(plain, forType: .string)

        case .rtf:
            let rtfData = ExportEngine.toRTF(note: note, options: opts)
            let plain = ExportEngine.toPlainText(note: note, options: opts)
            let types: [NSPasteboard.PasteboardType] = note.locked ? [.rtf, .string, concealedType, transientType] : [.rtf, .string]
            pb.declareTypes(types, owner: nil)
            pb.setData(rtfData, forType: .rtf)
            pb.setString(plain, forType: .string)
        }
        if note.locked {
            pb.setData(Data(), forType: concealedType)
            pb.setData(Data(), forType: transientType)
        }
        #else
        let pb = UIPasteboard.general
        let items: [[String: Any]]
        switch format {
        case .markdown:
            items = [[UTType.plainText.identifier: ExportEngine.prepareBody(note.body, options: opts)]]
        case .plainText:
            items = [[UTType.plainText.identifier: ExportEngine.toPlainText(note: note, options: opts)]]
        case .html:
            let html = ExportEngine.toHTML(note: note, attachments: attachments, blobStore: blobStore, options: opts)
            let plain = ExportEngine.toPlainText(note: note, options: opts)
            items = [[UTType.html.identifier: Data(html.utf8), UTType.plainText.identifier: plain]]
        case .rtf:
            let rtfData = ExportEngine.toRTF(note: note, options: opts)
            let plain = ExportEngine.toPlainText(note: note, options: opts)
            items = [[UTType.rtf.identifier: rtfData, UTType.plainText.identifier: plain]]
        }
        if note.locked {
            pb.setItems(items, options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(120)
            ])
        } else {
            pb.items = items
        }
        #endif
    }
}

// MARK: - Native macOS Print Controller

/// Renders a note via `WebKitPDFExporter` -> `PDFDocument` -> `PDFView.print(with:autoRotate:)`
/// so `⌘P` presents the native macOS Print sheet cleanly.
@MainActor
public enum EngramPrintController {
    public static func printNote(
        _ note: Note,
        bodyOverride: String? = nil,
        attachments: [AttachmentRecord] = [],
        blobStore: BlobStore? = nil,
        theme: EngramTheme = .graphite
    ) async throws {
        var effectiveNote = note
        if let bodyOverride {
            effectiveNote.body = bodyOverride
            effectiveNote.locked = false
        }
        guard !effectiveNote.locked else {
            throw EngramError.noteLocked(note.id)
        }

        let opts = ExportOptions(style: .plain, theme: theme)
        let html = ExportEngine.toHTML(
            note: effectiveNote,
            attachments: attachments,
            blobStore: blobStore,
            options: opts
        )
        let exporter = WebKitPDFExporter()
        let pdfData = try await exporter.renderPDF(html: html)
        #if os(macOS)
        guard let pdfDoc = PDFDocument(data: pdfData) else {
            throw EngramError.ioError("Couldn't prepare document for printing.")
        }

        let pdfView = PDFView(frame: NSRect(x: 0, y: 0, width: 612, height: 792))
        pdfView.document = pdfDoc

        let printInfo = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo.shared
        printInfo.isHorizontallyCentered = true
        printInfo.isVerticallyCentered = true
        pdfView.print(with: printInfo, autoRotate: true)
        #else
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = effectiveNote.displayTitle
        info.outputType = .general
        controller.printInfo = info
        controller.printingItem = pdfData
        controller.present(animated: true)
        #endif
    }
}

// MARK: - macOS Handoff Activities

/// Creates and handles `NSUserActivity` instances for Apple Handoff.
public enum EngramHandoff {
    public static let viewNoteActivityType = "com.zfleeman.engram.view-note"
    public static let viewTagActivityType = "com.zfleeman.engram.view-tag"
    public static let newNoteActivityType = "com.zfleeman.engram.new-note"
    public static let searchActivityType = "com.zfleeman.engram.search"

    public static func viewNoteActivity(noteID: String, title: String) -> NSUserActivity {
        let activity = NSUserActivity(activityType: viewNoteActivityType)
        activity.title = title.isEmpty ? "Untitled" : title
        activity.userInfo = ["noteID": noteID, "title": title]
        activity.requiredUserInfoKeys = ["noteID"]
        activity.isEligibleForHandoff = true
        return activity
    }

    public static func viewTagActivity(tagPath: String) -> NSUserActivity {
        let activity = NSUserActivity(activityType: viewTagActivityType)
        activity.title = "#\(tagPath)"
        activity.userInfo = ["tag": tagPath]
        activity.requiredUserInfoKeys = ["tag"]
        activity.isEligibleForHandoff = true
        return activity
    }

    public static func newNoteActivity() -> NSUserActivity {
        let activity = NSUserActivity(activityType: newNoteActivityType)
        activity.title = "New Note"
        activity.isEligibleForHandoff = true
        return activity
    }

    public static func searchActivity(query: String) -> NSUserActivity {
        let activity = NSUserActivity(activityType: searchActivityType)
        activity.title = query.isEmpty ? "Search" : "Search: \(query)"
        activity.userInfo = ["query": query]
        activity.requiredUserInfoKeys = ["query"]
        activity.isEligibleForHandoff = true
        return activity
    }

    @MainActor
    @discardableResult
    public static func handleUserActivity(_ activity: NSUserActivity, store: LibraryStore) async -> Bool {
        switch activity.activityType {
        case viewNoteActivityType:
            if let noteID = activity.userInfo?["noteID"] as? String {
                await store.selectNote(id: noteID)
                return true
            }
            return false

        case viewTagActivityType:
            if let tag = activity.userInfo?["tag"] as? String, !tag.isEmpty {
                await store.selectSection(.tag(tag))
                return true
            }
            return false

        case newNoteActivityType:
            await store.createNewNote(focusEditor: true)
            return true

        case searchActivityType:
            if let query = activity.userInfo?["query"] as? String {
                store.updateSearch(query)
                return true
            }
            return false

        default:
            return false
        }
    }
}

// MARK: - macOS Services Menu Provider

#if os(macOS)
/// macOS Services Menu receiver ("New Engram Note from Selection") supporting
/// RTFD, RTF, HTML, URLs, File Contents, and Plain Text pasteboards.
@MainActor
public final class EngramServicesProvider: NSObject {
    public weak var store: LibraryStore?

    public init(store: LibraryStore) {
        self.store = store
    }

    @objc public func newNoteFromService(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        var extractedBody: String?
        var embeddedFiles: [(filename: String, data: Data)] = []
        var fileURLsToAttach: [URL] = []

        // 1. RTFD (NSRTFDPboardType) — preserves formatting + embedded attachments
        if let rtfdData = pboard.data(forType: .rtfd),
           let attr = NSAttributedString(rtfd: rtfdData, documentAttributes: nil) {
            extractedBody = Self.attributedStringToMarkdown(attr)
            embeddedFiles = Self.extractAttachments(from: attr)
        }
        // 2. RTF (NSRTFPboardType)
        else if let rtfData = pboard.data(forType: .rtf),
                let attr = NSAttributedString(rtf: rtfData, documentAttributes: nil) {
            extractedBody = Self.attributedStringToMarkdown(attr)
        }
        // 3. HTML
        else if let html = pboard.string(forType: .html) ?? pboard.data(forType: .html).flatMap({ String(data: $0, encoding: .utf8) }),
                !html.isEmpty {
            let md = TextOperations.richTextToMarkdown(html: html)
            if !md.isEmpty { extractedBody = md }
        }
        // 4. File URLs (NSURLPboardType / .fileURL)
        else if let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
                !urls.isEmpty {
            if urls.count == 1,
               ["md", "markdown", "txt"].contains(urls[0].pathExtension.lowercased()),
               let text = try? String(contentsOf: urls[0], encoding: .utf8), !text.isEmpty {
                extractedBody = text
            } else {
                let title = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "Imported Files"
                extractedBody = "# \(title)\n\n"
                fileURLsToAttach = urls
            }
        }
        // 5. File Contents (NSFileContentsPboardType)
        else if let wrapper = pboard.readFileWrapper() {
            if let data = wrapper.regularFileContents {
                let name = wrapper.preferredFilename ?? wrapper.filename ?? "attachment.bin"
                let ext = (name as NSString).pathExtension.lowercased()
                if ["md", "markdown", "txt"].contains(ext),
                   let str = String(data: data, encoding: .utf8), !str.isEmpty {
                    extractedBody = str
                } else {
                    extractedBody = "# \((name as NSString).deletingPathExtension)\n\n"
                    embeddedFiles.append((name, data))
                }
            }
        } else if let rawFileData = pboard.data(forType: .fileContents), !rawFileData.isEmpty {
            if let str = String(data: rawFileData, encoding: .utf8), !str.isEmpty {
                extractedBody = str
            } else {
                extractedBody = ""
                embeddedFiles.append(("attachment.bin", rawFileData))
            }
        }
        // 6. Web URL (NSURLPboardType)
        else if let urlString = pboard.string(forType: .URL), !urlString.isEmpty {
            let title = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let title, !title.isEmpty, title != urlString {
                extractedBody = "[\(title)](\(urlString))"
            } else {
                extractedBody = urlString
            }
        }
        // 7. Plain String (NSStringPboardType)
        else if let text = pboard.string(forType: .string), !text.isEmpty {
            extractedBody = text
        }

        guard let finalBody = extractedBody,
              (!finalBody.isEmpty || !embeddedFiles.isEmpty || !fileURLsToAttach.isEmpty) else {
            return
        }

        let filesCopy = embeddedFiles
        let urlsCopy = fileURLsToAttach
        Task { @MainActor [weak store] in
            guard let store else { return }
            await store.createNewNote(body: finalBody, focusEditor: true)
            if !urlsCopy.isEmpty {
                await store.attachFiles(urlsCopy)
            }
            for (filename, data) in filesCopy {
                await store.attachImageData(data, suggestedFilename: filename)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private static func attributedStringToMarkdown(_ attr: NSAttributedString) -> String {
        let range = NSRange(location: 0, length: attr.length)
        if let htmlData = try? attr.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.html]),
           let html = String(data: htmlData, encoding: .utf8) {
            let md = TextOperations.richTextToMarkdown(html: html)
            if !md.isEmpty { return md }
        }
        return attr.string
    }

    private static func extractAttachments(from attr: NSAttributedString) -> [(filename: String, data: Data)] {
        var result: [(String, Data)] = []
        let fullRange = NSRange(location: 0, length: attr.length)
        attr.enumerateAttribute(.attachment, in: fullRange) { value, _, _ in
            guard let attachment = value as? NSTextAttachment,
                  let wrapper = attachment.fileWrapper,
                  let data = wrapper.regularFileContents else { return }
            let name = wrapper.preferredFilename ?? wrapper.filename ?? "attachment.bin"
            result.append((name, data))
        }
        return result
    }
}
#endif

// MARK: - Live Store Bridge for AppIntents

/// Connects in-process AppIntents to the running `LibraryStore` when Engram is open,
/// while letting headless intents open `EngramEngine` directly.
@MainActor
public final class EngramIntentBridge {
    public static let shared = EngramIntentBridge()
    public weak var store: LibraryStore?
    private init() {}
}

private enum EngramIntentHelper {
    static func openEngine() async throws -> (engine: EngramEngine, liveStore: LibraryStore?) {
        if let live = await MainActor.run(body: { EngramIntentBridge.shared.store }) {
            return (live.engine, live)
        }
        let engine = try EngramEngine(dataDirectory: EngramEngine.defaultDataDirectory(), origin: "intent")
        return (engine, nil)
    }

    static func resolveNote(identifier: String, engine: EngramEngine) async throws -> Note {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw EngramError.noteNotFound(identifier) }
        if let byID = try await engine.reader.fetchNote(id: trimmed) {
            return byID
        }
        if let byTitleOrAlias = try await engine.reader.fetchNoteByTitleOrAlias(trimmed) {
            return byTitleOrAlias
        }
        throw EngramError.noteNotFound(trimmed)
    }

    static func syncLiveStore(_ store: LibraryStore?, savedNoteID: String? = nil, tagsChanged: Bool = false) async {
        guard let store else { return }
        if let savedNoteID {
            store.engine.emit(.notesChanged([savedNoteID]))
        }
        if tagsChanged {
            store.engine.emit(.tagsChanged)
        }
        await MainActor.run {
            if let savedNoteID {
                store.notifyNoteSaved(savedNoteID)
            }
        }
        await store.refreshAll()
    }
}

// MARK: - AppIntents Enumerations

public enum EngramLocationOption: String, AppEnum {
    case notes
    case untagged
    case todo
    case today
    case pinned
    case locked
    case archive
    case trash

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Library Section")

    public static let caseDisplayRepresentations: [EngramLocationOption: DisplayRepresentation] = [
        .notes: "Notes",
        .untagged: "Untagged",
        .todo: "Todo",
        .today: "Today",
        .pinned: "Pinned",
        .locked: "Locked",
        .archive: "Archive",
        .trash: "Trash"
    ]

    public var librarySection: LibrarySection {
        switch self {
        case .notes: .notes
        case .untagged: .untagged
        case .todo: .todo
        case .today: .today
        case .pinned: .pinned
        case .locked: .locked
        case .archive: .archive
        case .trash: .trash
        }
    }
}

public enum EngramAddModeOption: String, AppEnum {
    case append
    case prepend
    case replace

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Insert Mode")

    public static let caseDisplayRepresentations: [EngramAddModeOption: DisplayRepresentation] = [
        .append: "Append",
        .prepend: "Prepend",
        .replace: "Replace"
    ]
}

public enum EngramExportFormatOption: String, AppEnum {
    case markdown
    case plainText
    case html
    case rtf
    case docx
    case epub
    case pdf

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Export Format")

    public static let caseDisplayRepresentations: [EngramExportFormatOption: DisplayRepresentation] = [
        .markdown: "Markdown",
        .plainText: "Plain Text",
        .html: "HTML",
        .rtf: "Rich Text",
        .docx: "Word Document",
        .epub: "ePub",
        .pdf: "PDF"
    ]

    public var fileExtension: String {
        switch self {
        case .markdown: "md"
        case .plainText: "txt"
        case .html: "html"
        case .rtf: "rtf"
        case .docx: "docx"
        case .epub: "epub"
        case .pdf: "pdf"
        }
    }

    public var contentType: UTType {
        switch self {
        case .markdown: .plainText
        case .plainText: .plainText
        case .html: .html
        case .rtf: .rtf
        case .docx: UTType(filenameExtension: "docx") ?? .data
        case .epub: UTType(filenameExtension: "epub") ?? .data
        case .pdf: .pdf
        }
    }
}

// MARK: - Complete 21-Intent macOS Shortcuts Suite

/// 1. Create Engram Note
public struct CreateEngramNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Create Engram Note"
    public static let description = IntentDescription("Creates a new Markdown note in Engram.")

    @Parameter(title: "Title")
    public var title: String?

    @Parameter(title: "Body")
    public var body: String

    @Parameter(title: "Tag")
    public var tag: String?

    @Parameter(title: "Pin Note", default: false)
    public var pin: Bool

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let (engine, liveStore) = try await EngramIntentHelper.openEngine()
        let fullBody: String
        if let title, !title.isEmpty, !body.hasPrefix("# ") {
            fullBody = "# \(title)\n\n\(body)"
        } else {
            fullBody = body
        }
        let created = try await engine.createNote(body: fullBody, initialTag: tag, pinned: pin)
        SpotlightIndexer.index(note: created)
        await EngramIntentHelper.syncLiveStore(liveStore, savedNoteID: created.id)
        return .result(value: created.id)
    }
}

/// 2. Create Note from URL
public struct CreateNoteFromURLIntent: AppIntent {
    public static let title: LocalizedStringResource = "Create Note from URL"
    public static let description = IntentDescription("Fetches a web page and saves it as a Markdown note in Engram.")

    @Parameter(title: "URL")
    public var url: URL

    @Parameter(title: "Tag")
    public var tag: String?

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard EngramURLAction.isSafeExternalFetchURL(url) else {
            throw EngramError.unsupportedFormat("Only public http and https URLs are supported.")
        }
        let (data, _) = try await URLSession.shared.data(from: url)
        let html = String(decoding: data, as: UTF8.self)
        let pageTitle = Self.extractHTMLTitle(from: html) ?? url.host ?? url.absoluteString
        let markdownBody = TextOperations.richTextToMarkdown(html: html)
        var full = "# \(pageTitle)\n\n\(url.absoluteString)\n\n\(markdownBody)"
        if full.count > 250_000 {
            full = String(full.prefix(250_000))
        }

        let (engine, liveStore) = try await EngramIntentHelper.openEngine()
        let created = try await engine.createNote(body: full, initialTag: tag)
        SpotlightIndexer.index(note: created)
        await EngramIntentHelper.syncLiveStore(liveStore, savedNoteID: created.id)
        return .result(value: created.id)
    }

    private static func extractHTMLTitle(from html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"<title[^>]*>([\s\S]*?)</title>"#, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)) else {
            return nil
        }
        let raw = (html as NSString).substring(with: match.range(at: 1))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }
}

/// 3. Add Text to Note
public struct AddToNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Add to Engram Note"
    public static let description = IntentDescription("Appends, prepends, or replaces text in an unlocked Engram note.")

    @Parameter(title: "Note Title or ID")
    public var identifier: String

    @Parameter(title: "Text")
    public var text: String

    @Parameter(title: "Mode", default: .append)
    public var mode: EngramAddModeOption

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let (engine, liveStore) = try await EngramIntentHelper.openEngine()
        let target = try await EngramIntentHelper.resolveNote(identifier: identifier, engine: engine)
        if target.locked { throw EngramError.noteLocked(target.id) }
        if target.readOnly { throw EngramError.noteReadOnly(target.id) }

        let nextBody: String
        switch mode {
        case .append:
            nextBody = target.body.isEmpty ? text : target.body + "\n" + text
        case .prepend:
            nextBody = target.body.isEmpty ? text : text + "\n" + target.body
        case .replace:
            nextBody = text
        }
        _ = try await engine.updateNoteBody(id: target.id, body: nextBody)
        await EngramIntentHelper.syncLiveStore(liveStore, savedNoteID: target.id)
        return .result(value: target.id)
    }
}

/// 4. Get Note
public struct GetNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Get Engram Note"
    public static let description = IntentDescription("Returns the Markdown contents of an unlocked Engram note.")

    @Parameter(title: "Note Title or ID")
    public var identifier: String

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let (engine, _) = try await EngramIntentHelper.openEngine()
        let note = try await EngramIntentHelper.resolveNote(identifier: identifier, engine: engine)
        if note.locked { throw EngramError.noteLocked(note.id) }
        return .result(value: note.body)
    }
}

/// 5. Get Current Note
public struct GetCurrentNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Get Current Engram Note"
    public static let description = IntentDescription("Returns the Markdown contents of the currently open unlocked note.")

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let active: Note? = await MainActor.run { EngramIntentBridge.shared.store?.activeNote }
        guard let active else {
            throw EngramError.noteNotFound("current")
        }
        if active.locked {
            throw EngramError.noteLocked(active.id)
        }
        return .result(value: active.body)
    }
}

/// 6. Search Engram Notes
public struct SearchEngramNotesIntent: AppIntent {
    public static let title: LocalizedStringResource = "Search Engram Notes"
    public static let description = IntentDescription("Searches unlocked Engram notes using Engram search syntax.")

    @Parameter(title: "Query")
    public var query: String

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let (engine, _) = try await EngramIntentHelper.openEngine()
        let hits = try await engine.reader.listNotes(section: .notes, searchQuery: SearchQuery.parse(query))
        return .result(value: hits.filter { !$0.locked }.map(\.displayTitle))
    }
}

/// 7. Search Tags
public struct SearchTagsIntent: AppIntent {
    public static let title: LocalizedStringResource = "Search Engram Tags"
    public static let description = IntentDescription("Lists tags in Engram matching an optional filter.")

    @Parameter(title: "Query")
    public var query: String?

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let (engine, _) = try await EngramIntentHelper.openEngine()
        let tags = try await engine.reader.listTags()
        let needle = query?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased() ?? ""
        let matched = tags.filter { needle.isEmpty || $0.path.lowercased().contains(needle) }
        return .result(value: matched.map(\.path))
    }
}

/// 8. Get Tag
public struct GetTagIntent: AppIntent {
    public static let title: LocalizedStringResource = "Get Notes for Tag"
    public static let description = IntentDescription("Returns unlocked note titles tagged with the specified tag.")

    @Parameter(title: "Tag")
    public var tag: String

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let clean = tag.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        let (engine, _) = try await EngramIntentHelper.openEngine()
        let hits = try await engine.reader.listNotes(section: .tag(clean))
        return .result(value: hits.filter { !$0.locked }.map(\.displayTitle))
    }
}

/// 9. Open Note
public struct OpenNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Open Engram Note"
    public static let description = IntentDescription("Opens a note in Engram by ID, title, or alias.")
    public static let openAppWhenRun: Bool = true

    @Parameter(title: "Note Title or ID")
    public var identifier: String

    @Parameter(title: "Heading")
    public var heading: String?

    public init() {}

    public func perform() async throws -> some IntentResult {
        let (engine, liveStore) = try await EngramIntentHelper.openEngine()
        let note = try await EngramIntentHelper.resolveNote(identifier: identifier, engine: engine)
        if let liveStore {
            await liveStore.selectNote(id: note.id)
            if let heading, !heading.isEmpty {
                await MainActor.run { liveStore.jumpToHeading(named: heading) }
            }
            #if os(macOS)
            await MainActor.run { NSApp.activate(ignoringOtherApps: true) }
            #endif
        }
        return .result()
    }
}

/// 10. Open Tag
public struct OpenTagIntent: AppIntent {
    public static let title: LocalizedStringResource = "Open Engram Tag"
    public static let description = IntentDescription("Opens a tag in the Engram sidebar.")
    public static let openAppWhenRun: Bool = true

    @Parameter(title: "Tag")
    public var tag: String

    public init() {}

    public func perform() async throws -> some IntentResult {
        let clean = tag.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        if let liveStore = await MainActor.run(body: { EngramIntentBridge.shared.store }) {
            await liveStore.selectSection(.tag(clean))
            #if os(macOS)
            await MainActor.run { NSApp.activate(ignoringOtherApps: true) }
            #endif
        }
        return .result()
    }
}

/// 11. Open Location
public struct OpenLocationIntent: AppIntent {
    public static let title: LocalizedStringResource = "Open Engram Section"
    public static let description = IntentDescription("Opens a sidebar section in Engram.")
    public static let openAppWhenRun: Bool = true

    @Parameter(title: "Section")
    public var location: EngramLocationOption

    public init() {}

    public func perform() async throws -> some IntentResult {
        if let liveStore = await MainActor.run(body: { EngramIntentBridge.shared.store }) {
            await liveStore.selectSection(location.librarySection)
            #if os(macOS)
            await MainActor.run { NSApp.activate(ignoringOtherApps: true) }
            #endif
        }
        return .result()
    }
}

/// 12. Open Workspace
public struct OpenWorkspaceIntent: AppIntent {
    public static let title: LocalizedStringResource = "Open Engram Workspace"
    public static let description = IntentDescription("Focuses Engram on a tag workspace.")
    public static let openAppWhenRun: Bool = true

    @Parameter(title: "Tag")
    public var tag: String

    public init() {}

    public func perform() async throws -> some IntentResult {
        let clean = tag.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        if let liveStore = await MainActor.run(body: { EngramIntentBridge.shared.store }) {
            await liveStore.enterWorkspace(clean)
            #if os(macOS)
            await MainActor.run { NSApp.activate(ignoringOtherApps: true) }
            #endif
        }
        return .result()
    }
}

/// 13. Dismiss Workspace
public struct DismissWorkspaceIntent: AppIntent {
    public static let title: LocalizedStringResource = "Exit Engram Workspace"
    public static let description = IntentDescription("Exits the active tag workspace in Engram.")
    public static let openAppWhenRun: Bool = true

    public init() {}

    public func perform() async throws -> some IntentResult {
        if let liveStore = await MainActor.run(body: { EngramIntentBridge.shared.store }) {
            await liveStore.exitWorkspace()
            #if os(macOS)
            await MainActor.run { NSApp.activate(ignoringOtherApps: true) }
            #endif
        }
        return .result()
    }
}

/// 14. Pin Note
public struct PinNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Pin Engram Note"
    public static let description = IntentDescription("Pins or unpins a note in Engram.")

    @Parameter(title: "Note Title or ID")
    public var identifier: String

    @Parameter(title: "Pinned", default: true)
    public var pinned: Bool

    public init() {}

    public func perform() async throws -> some IntentResult {
        let (engine, liveStore) = try await EngramIntentHelper.openEngine()
        let note = try await EngramIntentHelper.resolveNote(identifier: identifier, engine: engine)
        try await engine.writer.setPinned(id: note.id, pinned: pinned)
        await EngramIntentHelper.syncLiveStore(liveStore, savedNoteID: note.id)
        return .result()
    }
}

/// 15. Archive Note
public struct ArchiveNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Archive Engram Note"
    public static let description = IntentDescription("Archives or unarchives a note in Engram.")

    @Parameter(title: "Note Title or ID")
    public var identifier: String

    @Parameter(title: "Archived", default: true)
    public var archived: Bool

    public init() {}

    public func perform() async throws -> some IntentResult {
        let (engine, liveStore) = try await EngramIntentHelper.openEngine()
        let note = try await EngramIntentHelper.resolveNote(identifier: identifier, engine: engine)
        try await engine.writer.setArchived(id: note.id, archived: archived)
        await EngramIntentHelper.syncLiveStore(liveStore, savedNoteID: note.id)
        return .result()
    }
}

/// 16. Trash Note
public struct TrashNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Trash Engram Note"
    public static let description = IntentDescription("Moves a note to or restores it from Trash in Engram.")

    @Parameter(title: "Note Title or ID")
    public var identifier: String

    @Parameter(title: "Trashed", default: true)
    public var trashed: Bool

    public init() {}

    public func perform() async throws -> some IntentResult {
        let (engine, liveStore) = try await EngramIntentHelper.openEngine()
        let note = try await EngramIntentHelper.resolveNote(identifier: identifier, engine: engine)
        try await engine.writer.setTrashed(id: note.id, trashed: trashed)
        if trashed {
            SpotlightIndexer.remove(noteID: note.id)
        }
        await EngramIntentHelper.syncLiveStore(liveStore, savedNoteID: note.id)
        return .result()
    }
}

/// 17. Read-Only Note
public struct ReadOnlyNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Set Engram Note Read-Only"
    public static let description = IntentDescription("Toggles read-only protection on an Engram note.")

    @Parameter(title: "Note Title or ID")
    public var identifier: String

    @Parameter(title: "Read-Only", default: true)
    public var readOnly: Bool

    public init() {}

    public func perform() async throws -> some IntentResult {
        let (engine, liveStore) = try await EngramIntentHelper.openEngine()
        let note = try await EngramIntentHelper.resolveNote(identifier: identifier, engine: engine)
        try await engine.writer.setReadOnly(id: note.id, readOnly: readOnly)
        await EngramIntentHelper.syncLiveStore(liveStore, savedNoteID: note.id)
        return .result()
    }
}

/// 18. Add Tags to Note
public struct AddTagsToNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Add Tags to Engram Note"
    public static let description = IntentDescription("Adds one or more tags to an unlocked Engram note.")

    @Parameter(title: "Note Title or ID")
    public var identifier: String

    @Parameter(title: "Tags")
    public var tags: [String]

    public init() {}

    public func perform() async throws -> some IntentResult {
        let (engine, liveStore) = try await EngramIntentHelper.openEngine()
        let note = try await EngramIntentHelper.resolveNote(identifier: identifier, engine: engine)
        if note.locked { throw EngramError.noteLocked(note.id) }
        if note.readOnly { throw EngramError.noteReadOnly(note.id) }
        for tag in tags {
            try await engine.writer.addTag(tag, toNote: note.id)
        }
        await EngramIntentHelper.syncLiveStore(liveStore, savedNoteID: note.id, tagsChanged: true)
        return .result()
    }
}

/// 19. Remove Tag
public struct RemoveTagIntent: AppIntent {
    public static let title: LocalizedStringResource = "Remove Tag from Engram Note"
    public static let description = IntentDescription("Removes a tag from an unlocked Engram note.")

    @Parameter(title: "Note Title or ID")
    public var identifier: String

    @Parameter(title: "Tag")
    public var tag: String

    public init() {}

    public func perform() async throws -> some IntentResult {
        let (engine, liveStore) = try await EngramIntentHelper.openEngine()
        let note = try await EngramIntentHelper.resolveNote(identifier: identifier, engine: engine)
        if note.locked { throw EngramError.noteLocked(note.id) }
        if note.readOnly { throw EngramError.noteReadOnly(note.id) }
        try await engine.writer.removeTag(tag, fromNote: note.id)
        await EngramIntentHelper.syncLiveStore(liveStore, savedNoteID: note.id, tagsChanged: true)
        return .result()
    }
}

/// 20. Export Note
public struct ExportNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Export Engram Note"
    public static let description = IntentDescription("Exports an unlocked Engram note to Markdown, HTML, RTF, DOCX, ePub, Plain Text, or PDF.")

    @Parameter(title: "Note Title or ID")
    public var identifier: String

    @Parameter(title: "Format", default: .markdown)
    public var format: EngramExportFormatOption

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let (engine, _) = try await EngramIntentHelper.openEngine()
        let note = try await EngramIntentHelper.resolveNote(identifier: identifier, engine: engine)
        if note.locked { throw EngramError.noteLocked(note.id) }

        let atts = (try? await engine.reader.listAttachments(noteID: note.id)) ?? []
        let opts = ExportOptions()
        let stem = ExportEngine.sanitizeFilename(note.displayTitle)
        let filename = "\(stem).\(format.fileExtension)"

        let data: Data
        switch format {
        case .markdown:
            data = Data(ExportEngine.prepareBody(note.body, options: opts).utf8)
        case .plainText:
            data = Data(ExportEngine.toPlainText(note: note, options: opts).utf8)
        case .html:
            data = Data(ExportEngine.toHTML(note: note, attachments: atts, blobStore: engine.blobStore, options: opts).utf8)
        case .rtf:
            data = ExportEngine.toRTF(note: note, options: opts)
        case .docx:
            data = ExportEngine.toDOCX(note: note, options: opts)
        case .epub:
            data = ExportEngine.toEPub(notes: [note], title: note.displayTitle, options: opts)
        case .pdf:
            let html = ExportEngine.toHTML(note: note, attachments: atts, blobStore: engine.blobStore, options: opts)
            let exporter = await MainActor.run { WebKitPDFExporter() }
            data = try await exporter.renderPDF(html: html)
        }

        let file = IntentFile(data: data, filename: filename, type: format.contentType)
        return .result(value: file)
    }
}

/// 21. Backup Library
public struct BackupLibraryIntent: AppIntent {
    public static let title: LocalizedStringResource = "Back Up Engram Library"
    public static let description = IntentDescription("Creates a full .engrambk archive of your Engram library.")

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let (engine, _) = try await EngramIntentHelper.openEngine()
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd-HHmmss"
        let filename = "Engram-\(df.string(from: Date())).engrambk"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        _ = try await ImportAndBackupEngine.createBackup(engine: engine, to: tempURL)
        let archiveData = try Data(contentsOf: tempURL)
        let file = IntentFile(data: archiveData, filename: filename, type: .zip)
        return .result(value: file)
    }
}

// MARK: - Siri & Shortcuts AppShortcutsProvider

public struct EngramAppShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CreateEngramNoteIntent(),
            phrases: [
                "Create a note in \(.applicationName)",
                "New \(.applicationName) note"
            ],
            shortTitle: "Create Note",
            systemImageName: "square.and.pencil"
        )
        AppShortcut(
            intent: SearchEngramNotesIntent(),
            phrases: [
                "Search \(.applicationName) notes",
                "Find notes in \(.applicationName)"
            ],
            shortTitle: "Search Notes",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: GetCurrentNoteIntent(),
            phrases: [
                "Get current note in \(.applicationName)"
            ],
            shortTitle: "Get Current Note",
            systemImageName: "doc.text"
        )
        AppShortcut(
            intent: OpenNoteIntent(),
            phrases: [
                "Open a note in \(.applicationName)"
            ],
            shortTitle: "Open Note",
            systemImageName: "arrow.up.forward.square"
        )
        AppShortcut(
            intent: OpenTagIntent(),
            phrases: [
                "Open a tag in \(.applicationName)"
            ],
            shortTitle: "Open Tag",
            systemImageName: "number"
        )
        AppShortcut(
            intent: BackupLibraryIntent(),
            phrases: [
                "Back up \(.applicationName)",
                "Back up my \(.applicationName) library"
            ],
            shortTitle: "Back Up Library",
            systemImageName: "externaldrive.badge.timemachine"
        )
    }
}
