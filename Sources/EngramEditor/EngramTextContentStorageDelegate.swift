#if os(macOS)
import AppKit
#else
import UIKit
#endif
import EngramCore

/// Resolved attachment metadata passed into the TextKit 2 editor for inline attachment hosting
/// (images, GIFs, PDFs, videos, audio memos with optional transcript, freehand sketches, and files).
public struct ResolvedInlineAttachment: Sendable {
    public var url: URL
    public var record: AttachmentRecord
    public var ocrBoxes: [OCRWordBox]
    public var transcript: String?

    public init(
        url: URL,
        record: AttachmentRecord,
        ocrBoxes: [OCRWordBox] = [],
        transcript: String? = nil
    ) {
        self.url = url
        self.record = record
        self.ocrBoxes = ocrBoxes
        self.transcript = transcript
    }
}

/// TextKit 2 delegate overlaying live Markdown styling, Hide/Dim/Show syntax collapsing,
/// section/list folding, and custom `EngramLayoutFragment` decoration on display copies
/// while keeping backing `NSTextStorage` 100% pure canonical Markdown.
@MainActor
public final class EngramTextContentStorageDelegate: NSObject, @preconcurrency NSTextContentStorageDelegate, @preconcurrency NSTextLayoutManagerDelegate {
    public var parsedDocument: ParsedDocument = ParsedDocument()
    public var theme: EngramTheme = .graphite
    public var typography: TypographySettings = TypographySettings()
    public var activeSelection: NSRange = NSRange(location: 0, length: 0)
    public var isEditorFocused: Bool = false
    #if os(iOS)
    public var containerLeftInset: CGFloat = 34
    #else
    public var containerLeftInset: CGFloat = 44
    #endif
    public var isMouseDragging: Bool = false
    public var isMarkedTextActive: Bool = false
    public var foldedKeys: Set<String> = []
    public var searchHighlightRanges: [NSRange] = []
    public var attachmentResolver: ((String) -> ResolvedInlineAttachment?)?
    public var embedResolver: ((String, String?) -> (title: String, previewMarkdown: String)?)?
    public var onCommitAttachmentWidth: (@MainActor @Sendable (NSRange, Int) -> Void)?
    public var onCommitTableMarkdown: (@MainActor @Sendable (String, NSRange) -> Void)?
    public var onRemoveAttachmentRange: (@MainActor @Sendable (NSRange) -> Void)?
    public var onOpenEmbed: (@MainActor @Sendable (String, String?) -> Void)?
    public var onCommitSketchUpdate: (@MainActor @Sendable (String, SketchDocument) -> Void)?

    private struct IndexedSpan {
        let originalIndex: Int
        let span: MarkdownSpan
    }

    private let syntaxHighlighter = SyntaxHighlighter()
    private var indexedSpans: [IndexedSpan] = []
    private var prefixMaxEnd: [Int] = []
    public private(set) var indexedUTF16Length: Int = 0
    public private(set) var multilineBlockSpans: [MarkdownSpan] = []
    private var headingByLocation: [Int: ParsedHeading] = [:]
    private var foldedBodyRanges: [NSRange] = []
    private var hiddenTableFollowerRanges: [NSRange] = []
    private var foldKeyByHeaderLocation: [Int: String] = [:]
    private var codeBlockLinesBySpan: [(range: NSRange, contentRange: NSRange, language: String?)] = []
    private var calloutSpans: [(range: NSRange, kind: CalloutKind, title: String?)] = []
    private var attachmentCache: [String: EngramBlockAttachment] = [:]

    public func clearAttachmentCache() {
        attachmentCache.removeAll()
    }

    public func rebuildDocumentIndex(from text: String) {
        self.indexedUTF16Length = (text as NSString).length
        let doc = MarkdownParser().parse(text)
        self.parsedDocument = doc

        // Build O(log S + k) interval lookup index sorted by range.location (preserving parser order for ties)
        let enumerated = doc.spans.enumerated().map { IndexedSpan(originalIndex: $0.offset, span: $0.element) }
        let sorted = enumerated.sorted { a, b in
            if a.span.range.location != b.span.range.location {
                return a.span.range.location < b.span.range.location
            }
            return a.originalIndex < b.originalIndex
        }
        var maxEnds = [Int]()
        maxEnds.reserveCapacity(sorted.count)
        var runningMax = 0
        for item in sorted {
            let end = NSMaxRange(item.span.range)
            if end > runningMax { runningMax = end }
            maxEnds.append(runningMax)
        }
        self.indexedSpans = sorted
        self.prefixMaxEnd = maxEnds

        self.headingByLocation = Dictionary(
            doc.headings.map { ($0.range.location, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        self.multilineBlockSpans = doc.spans.filter { span in
            switch span.kind {
            case .frontMatter, .table, .mathBlock, .mermaidBlock, .codeBlock, .callout:
                return true
            default:
                return false
            }
        }

        recomputeFoldIndex(text: text, doc: doc)
        codeBlockLinesBySpan = doc.spans.compactMap { span in
            switch span.kind {
            case let .codeBlock(lang): return (span.range, span.contentRange, lang)
            case .mermaidBlock: return (span.range, span.contentRange, "mermaid")
            default: return nil
            }
        }
        calloutSpans = doc.spans.compactMap { span in
            if case let .callout(kind, title) = span.kind {
                return (span.range, kind, title)
            }
            return nil
        }
        recomputeHiddenTableFollowers(text: text, doc: doc)
    }

    /// Returns every `MarkdownSpan` whose range intersects `range`, in original parser order, in O(log S + k) time.
    public func intersectingSpans(for range: NSRange) -> [MarkdownSpan] {
        guard !indexedSpans.isEmpty, range.length > 0 else { return [] }
        let qStart = range.location
        let qEnd = NSMaxRange(range)

        // Binary search for first span with location >= qEnd
        var lo = 0
        var hi = indexedSpans.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if indexedSpans[mid].span.range.location < qEnd {
                lo = mid + 1
            } else {
                hi = mid
            }
        }

        // Walk backward while prefixMaxEnd[idx] > qStart
        var hits: [IndexedSpan] = []
        var idx = lo - 1
        while idx >= 0 && prefixMaxEnd[idx] > qStart {
            let entry = indexedSpans[idx]
            if NSMaxRange(entry.span.range) > qStart {
                hits.append(entry)
            }
            idx -= 1
        }
        if hits.count > 1 {
            hits.sort { $0.originalIndex < $1.originalIndex }
        }
        return hits.map(\.span)
    }

    @discardableResult
    public func recomputeHiddenTableFollowers(text: String, doc: ParsedDocument) -> Bool {
        let previous = hiddenTableFollowerRanges
        guard typography.markupMode == .hide else {
            hiddenTableFollowerRanges = []
            return hiddenTableFollowerRanges != previous
        }
        let ns = text as NSString
        var hidden: [NSRange] = []

        // Hide YAML frontmatter lines in .hide mode when caret is outside the frontMatter span
        // (Phase 4 renders quiet Properties rows above the editor; entering line 0 reveals raw YAML).
        if let fmSpan = doc.spans.first(where: { $0.kind == .frontMatter }) {
            let fmEnd = NSMaxRange(fmSpan.range)
            if fmEnd > 0 && fmEnd <= ns.length && !isMouseDragging && !selectionTouches(fmSpan.range) {
                let closingLine = ns.lineRange(for: NSRange(location: fmEnd - 1, length: 0))
                let fullFMEnd = NSMaxRange(closingLine)
                // Only collapse frontmatter when at least one paragraph follows it
                if fullFMEnd < ns.length {
                    hidden.append(NSRange(location: 0, length: fullFMEnd))
                }
            }
        }

        for table in doc.tables {
            // If caret is outside the table, collapse follower rows so the leader paragraph hosts InlineGridTableView
            if !isMouseDragging && selectionTouches(table.range) {
                continue
            }
            guard table.range.location < ns.length else { continue }
            let leaderLine = ns.lineRange(for: NSRange(location: table.range.location, length: 0))
            let followerStart = NSMaxRange(leaderLine)
            let tableEnd = NSMaxRange(table.range)
            if tableEnd > followerStart {
                hidden.append(NSRange(location: followerStart, length: tableEnd - followerStart))
            }
        }
        // Collapse multi-line $$math$$ and ```mermaid blocks into leader hosted view when caret is outside
        for span in doc.spans where span.kind == .mathBlock || span.kind == .mermaidBlock {
            if !isMouseDragging && selectionTouches(span.range) { continue }
            guard span.range.location < ns.length else { continue }
            let leaderLine = ns.lineRange(for: NSRange(location: span.range.location, length: 0))
            let followerStart = NSMaxRange(leaderLine)
            let blockEnd = NSMaxRange(span.range)
            if blockEnd > followerStart {
                hidden.append(NSRange(location: followerStart, length: blockEnd - followerStart))
            }
        }
        hiddenTableFollowerRanges = hidden
        return hiddenTableFollowerRanges != previous
    }

    public func updateFoldedKeys(_ keys: Set<String>, text: String) {
        self.foldedKeys = keys
        recomputeFoldIndex(text: text, doc: parsedDocument)
    }

    /// Computes stable fold keys (`h:level:title:occurrence` or `l:prefix:occurrence`) so persisted folds survive edits.
    private func recomputeFoldIndex(text: String, doc: ParsedDocument) {
        let ns = text as NSString
        var keyMap: [Int: String] = [:]
        var seenCounts: [String: Int] = [:]
        var hiddenBodies: [NSRange] = []

        for section in doc.foldableSections {
            guard NSMaxRange(section.headerLineRange) <= ns.length else { continue }
            let headerRaw = ns.substring(with: section.headerLineRange).trimmingCharacters(in: .whitespacesAndNewlines)
            let baseKey: String
            switch section.kind {
            case let .heading(level):
                baseKey = "h:\(level):\(headerRaw)"
            case let .listItem(depth):
                baseKey = "l:\(depth):\(String(headerRaw.prefix(48)))"
            }
            let occ = seenCounts[baseKey, default: 0]
            seenCounts[baseKey] = occ + 1
            let fullKey = "\(baseKey)#\(occ)"
            keyMap[section.headerLineRange.location] = fullKey
            if foldedKeys.contains(fullKey) {
                hiddenBodies.append(section.bodyRange)
            }
        }

        self.foldKeyByHeaderLocation = keyMap
        self.foldedBodyRanges = hiddenBodies
    }

    public func foldKey(forHeaderLocation loc: Int) -> String? {
        foldKeyByHeaderLocation[loc]
    }

    /// Returns any fold keys whose hidden body contains `utf16Location` (so editing/find/navigation auto-unfolds).
    public func foldKeysContaining(location utf16Location: Int) -> [String] {
        var result: [String] = []
        for section in parsedDocument.foldableSections {
            if utf16Location >= section.bodyRange.location && utf16Location < NSMaxRange(section.bodyRange),
               let key = foldKeyByHeaderLocation[section.headerLineRange.location],
               foldedKeys.contains(key) {
                result.append(key)
            }
        }
        return result
    }

    public func allHeadingFoldKeys() -> [String] {
        parsedDocument.foldableSections.compactMap { section in
            guard case .heading = section.kind else { return nil }
            return foldKeyByHeaderLocation[section.headerLineRange.location]
        }
    }

    // MARK: - NSTextContentStorageDelegate

    public func textContentManager(
        _ textContentManager: NSTextContentManager,
        shouldEnumerate textElement: NSTextElement,
        options: NSTextContentManager.EnumerationOptions = []
    ) -> Bool {
        guard (!foldedBodyRanges.isEmpty || !hiddenTableFollowerRanges.isEmpty),
              let tcs = textContentManager as? NSTextContentStorage,
              let elemRange = textElement.elementRange,
              let nsRange = tcs.engramNSRange(for: elemRange) else {
            return true
        }
        for hidden in foldedBodyRanges {
            if nsRange.location >= hidden.location && nsRange.location < NSMaxRange(hidden) {
                return false
            }
        }
        for hidden in hiddenTableFollowerRanges {
            if nsRange.location >= hidden.location && nsRange.location < NSMaxRange(hidden) {
                return false
            }
        }
        return true
    }

    public func textContentStorage(_ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        guard let storage = textContentStorage.textStorage else { return nil }
        guard range.location >= 0 && NSMaxRange(range) <= storage.length else { return nil }

        let sub = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        let baseFontSize = CGFloat(typography.fontSize)
        let baseFont = EngramFonts.font(named: typography.bodyFontName, size: baseFontSize)
        let textColor = PlatformColor.fromHex(theme.palette.text)
        let markerColor = PlatformColor.fromHex(theme.palette.syntaxMarker)
        let hideMode = typography.markupMode == .hide

        let isEmptyParagraph = sub.length == 0 || (sub.length == 1 && (sub.string as NSString).character(at: 0) == 0x0A)
        let spansInPara = intersectingSpans(for: range)

        // Check whether selection touches this paragraph (excluding trailing newline so caret on line N+1 never reveals line N!)
        let contentTouchRange = contentRangeExcludingTrailingNewline(range, in: storage.string)
        let paraTouched = !isMouseDragging && selectionTouches(contentTouchRange)

        // Paragraph style pinning minimum line height so marker-only lines never collapse vertically,
        // while keeping untouched standalone blank lines compact so Markdown paragraphs don't leave giant chasms.
        // Skip the compact height cap when the focused caret sits on this empty line so the caret renders
        // at full body height and typing the first character never causes a vertical jump.
        let paraStyle = NSMutableParagraphStyle()
        if isEmptyParagraph && spansInPara.isEmpty && !(isEditorFocused && paraTouched) {
            paraStyle.lineHeightMultiple = 1.0
            paraStyle.minimumLineHeight = max(10, baseFontSize * 0.72)
            paraStyle.maximumLineHeight = max(12, baseFontSize * 0.85)
            paraStyle.paragraphSpacing = 0
            paraStyle.firstLineHeadIndent = 0
        } else {
            paraStyle.lineHeightMultiple = CGFloat(typography.lineHeightMultiple)
            paraStyle.minimumLineHeight = baseFontSize * CGFloat(typography.lineHeightMultiple)
            paraStyle.paragraphSpacing = CGFloat(typography.paragraphSpacing)
            paraStyle.firstLineHeadIndent = CGFloat(typography.firstLineHeadIndent)
        }

        let fullLocal = NSRange(location: 0, length: sub.length)
        // Preserve IME marked text attributes if active in this paragraph
        if !isMarkedTextActive {
            sub.addAttributes([
                .font: baseFont,
                .foregroundColor: textColor,
                .paragraphStyle: paraStyle
            ], range: fullLocal)
        }

        // Hosted Inline Block Views (Images, GIFs, PDFs, Videos, Files, Link Previews, Interactive Grid Tables)
        // Rendered via same-length display-copy U+FFFC substitution when Hide Markdown is active and caret is outside!
        if hideMode && !paraTouched && sub.length > 0 {
            if let hosted = makeHostedBlockAttachment(forParagraphRange: range, fullText: storage.string) {
                let attachPara = NSMutableParagraphStyle()
                attachPara.lineHeightMultiple = 1.0
                attachPara.minimumLineHeight = 0
                attachPara.paragraphSpacingBefore = 6
                attachPara.paragraphSpacing = 6
                attachPara.firstLineHeadIndent = 0

                let rep = NSMutableAttributedString(string: "\u{FFFC}", attributes: [
                    .attachment: hosted,
                    .paragraphStyle: attachPara
                ])
                sub.replaceCharacters(in: NSRange(location: 0, length: 1), with: rep)
                if sub.length > 1 {
                    sub.addAttributes([
                        .font: PlatformFont.systemFont(ofSize: 0.01),
                        .foregroundColor: PlatformColor.clear,
                        .paragraphStyle: attachPara
                    ], range: NSRange(location: 1, length: sub.length - 1))
                }
                return NSTextParagraph(attributedString: sub)
            }
        }

        // Overlay matching spans intersecting this paragraph in O(log S + k)
        for span in spansInPara {
            let inter = NSIntersectionRange(span.range, range)
            guard inter.length > 0 else { continue }
            let localRange = NSRange(location: inter.location - range.location, length: inter.length)
            let spanTouched = !isMouseDragging && selectionTouches(span.range)
            let collapseMarkers = hideMode && !spanTouched

            switch span.kind {
            case .frontMatter:
                let mono = EngramFonts.monoFont(named: typography.codeFontName, size: max(12, baseFontSize - 2))
                sub.addAttributes([
                    .font: mono,
                    .foregroundColor: PlatformColor.fromHex(theme.palette.dimText)
                ], range: localRange)

            case let .heading(level):
                let scale: CGFloat
                let tracking: CGFloat
                let spaceBefore: CGFloat
                let spaceAfter: CGFloat
                switch level {
                case 1:
                    scale = 1.75; tracking = -0.4; spaceBefore = 24; spaceAfter = 8
                case 2:
                    scale = 1.375; tracking = -0.2; spaceBefore = 20; spaceAfter = 6
                case 3:
                    scale = 1.15; tracking = -0.1; spaceBefore = 16; spaceAfter = 4
                case 4:
                    scale = 1.02; tracking = 0; spaceBefore = 12; spaceAfter = 3
                case 5:
                    scale = 0.96; tracking = 0; spaceBefore = 10; spaceAfter = 2
                default:
                    scale = 0.92; tracking = 0; spaceBefore = 10; spaceAfter = 2
                }
                let hSize = round(baseFontSize * scale)
                let hLineHeight = round(hSize * 1.24)
                let hWeight: PlatformFont.Weight = level == 1 ? .bold : (level <= 4 ? .semibold : .medium)
                let hFont = EngramFonts.font(named: typography.headingFontName, size: hSize, weight: hWeight)
                let hColor = level <= 4 ? PlatformColor.fromHex(theme.palette.heading) : PlatformColor.fromHex(theme.palette.dimText)
                let hPara = paraStyle.mutableCopy() as! NSMutableParagraphStyle
                hPara.lineHeightMultiple = 1.0
                hPara.minimumLineHeight = hLineHeight
                hPara.paragraphSpacingBefore = range.location == 0 ? 0 : spaceBefore
                hPara.paragraphSpacing = spaceAfter
                hPara.firstLineHeadIndent = 0
                sub.addAttributes([
                    .font: hFont,
                    .foregroundColor: hColor,
                    .paragraphStyle: hPara,
                    .kern: tracking
                ], range: localRange)
                // Keep `# ` out of text flow in Hide mode unless caret specifically enters the `#` marker range,
                // so clicking into a heading title never shifts the heading sideways!
                let markerTouched = isEditorFocused && !isMouseDragging && span.syntaxRanges.contains { syn in
                    activeSelection.location >= syn.location && activeSelection.location < NSMaxRange(syn)
                }
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: hideMode && !markerTouched, markerColor: markerColor)

            case .codeBlock, .mermaidBlock:
                let lang: String?
                switch span.kind {
                case let .codeBlock(l): lang = l
                case .mermaidBlock: lang = "mermaid"
                default: lang = nil
                }
                let codeFont = EngramFonts.monoFont(named: typography.codeFontName, size: max(12, baseFontSize - 1.5))
                let isFirstFence = range.location <= span.range.location
                let isLastFence = NSMaxRange(range) >= NSMaxRange(span.range) && range.location > span.range.location
                let collapseFence = hideMode && !paraTouched

                let codePara = NSMutableParagraphStyle()
                codePara.headIndent = 14
                codePara.firstLineHeadIndent = 14
                if isFirstFence && collapseFence {
                    codePara.lineHeightMultiple = 1.0
                    codePara.minimumLineHeight = 24
                    codePara.maximumLineHeight = 24
                    codePara.paragraphSpacingBefore = 0
                    codePara.paragraphSpacing = 0
                } else if isLastFence && collapseFence {
                    codePara.lineHeightMultiple = 1.0
                    codePara.minimumLineHeight = 10
                    codePara.maximumLineHeight = 10
                    codePara.paragraphSpacingBefore = 0
                    codePara.paragraphSpacing = 0
                } else {
                    codePara.lineHeightMultiple = 1.0
                    codePara.minimumLineHeight = round(codeFont.pointSize * 1.48)
                    codePara.maximumLineHeight = round(codeFont.pointSize * 1.48)
                    codePara.paragraphSpacing = 0
                }
                sub.addAttributes([
                    .font: codeFont,
                    .foregroundColor: PlatformColor.fromHex(theme.palette.codeFg),
                    .paragraphStyle: codePara
                ], range: fullLocal)

                // Apply syntax coloring inside body lines
                let bodyInter = NSIntersectionRange(span.contentRange, range)
                if bodyInter.length > 0 {
                    let bodyLocal = NSRange(location: bodyInter.location - range.location, length: bodyInter.length)
                    let lineStr = (sub.string as NSString).substring(with: bodyLocal)
                    let tokens = syntaxHighlighter.highlight(code: lineStr, language: lang)
                    for tok in tokens {
                        let tokRange = NSRange(location: bodyLocal.location + tok.range.location, length: tok.range.length)
                        guard NSMaxRange(tokRange) <= sub.length else { continue }
                        sub.addAttribute(.foregroundColor, value: color(for: tok.kind), range: tokRange)
                    }
                }
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseFence, markerColor: markerColor)

            case .mathBlock:
                let mathFont = EngramFonts.monoFont(named: typography.codeFontName, size: max(13, baseFontSize - 1))
                sub.addAttributes([
                    .font: mathFont,
                    .foregroundColor: PlatformColor.fromHex(theme.palette.synFunction)
                ], range: localRange)
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: hideMode && !paraTouched, markerColor: markerColor)

            case let .blockquote(depth):
                let qPara = paraStyle.mutableCopy() as! NSMutableParagraphStyle
                let indent = CGFloat(min(depth, 4)) * 14 + 12
                qPara.headIndent = indent
                qPara.firstLineHeadIndent = indent
                qPara.paragraphSpacing = 4
                sub.addAttributes([
                    .foregroundColor: PlatformColor.fromHex(theme.palette.quoteText),
                    .paragraphStyle: qPara
                ], range: localRange)
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: hideMode && !paraTouched, markerColor: markerColor)

            case .callout:
                let isHeaderLine = range.location == span.range.location
                let isLastLine = NSMaxRange(range) >= NSMaxRange(span.range)
                let cPara = paraStyle.mutableCopy() as! NSMutableParagraphStyle
                cPara.headIndent = 14
                cPara.firstLineHeadIndent = 14
                if isHeaderLine && hideMode && !paraTouched {
                    cPara.lineHeightMultiple = 1.0
                    cPara.minimumLineHeight = 28
                    cPara.maximumLineHeight = 28
                    cPara.paragraphSpacingBefore = 0
                    cPara.paragraphSpacing = 0
                } else {
                    cPara.paragraphSpacing = isLastLine ? 8 : 3
                }
                sub.addAttributes([
                    .paragraphStyle: cPara
                ], range: fullLocal)
                // On the callout header line in Hide mode, hide raw `> [!KIND] Title` since fragment draws badge + title
                if isHeaderLine && hideMode && !paraTouched {
                    sub.addAttributes([
                        .font: PlatformFont.systemFont(ofSize: 0.01),
                        .foregroundColor: PlatformColor.clear
                    ], range: fullLocal)
                } else {
                    applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: hideMode && !paraTouched, markerColor: markerColor)
                }

            case let .bulletItem(depth):
                let lPara = paraStyle.mutableCopy() as! NSMutableParagraphStyle
                let collapse = hideMode && !paraTouched
                let indent = CGFloat(depth) * 24 + 22
                lPara.headIndent = indent
                lPara.firstLineHeadIndent = collapse ? indent : 0
                lPara.paragraphSpacing = 4
                sub.addAttribute(.paragraphStyle, value: lPara, range: fullLocal)
                if collapse {
                    // Collapse leading whitespace + bullet marker so `firstLineHeadIndent` controls exact nesting
                    var collapseRanges = span.syntaxRanges
                    if let firstSyn = span.syntaxRanges.first, firstSyn.location > range.location {
                        collapseRanges.insert(NSRange(location: range.location, length: firstSyn.location - range.location), at: 0)
                    }
                    applyMarkerStyle(collapseRanges, in: range, to: sub, collapse: true, markerColor: markerColor)
                } else {
                    applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: false, markerColor: markerColor)
                }

            case let .orderedItem(depth, _):
                let lPara = paraStyle.mutableCopy() as! NSMutableParagraphStyle
                let collapse = hideMode && !paraTouched
                let indent = CGFloat(depth) * 24
                lPara.headIndent = indent + 24
                lPara.firstLineHeadIndent = collapse ? indent : 0
                lPara.paragraphSpacing = 4
                sub.addAttribute(.paragraphStyle, value: lPara, range: fullLocal)
                if collapse, let firstSyn = span.syntaxRanges.first, firstSyn.location > range.location {
                    let leadIndent = NSRange(location: range.location, length: firstSyn.location - range.location)
                    applyMarkerStyle([leadIndent], in: range, to: sub, collapse: true, markerColor: markerColor)
                }
                // Style ordered number in accent color
                for syn in span.syntaxRanges {
                    let sInter = NSIntersectionRange(syn, range)
                    if sInter.length > 0 {
                        let sLocal = NSRange(location: sInter.location - range.location, length: sInter.length)
                        sub.addAttribute(.foregroundColor, value: PlatformColor.fromHex(theme.palette.accent), range: sLocal)
                    }
                }

            case let .taskItem(depth, checked):
                let tPara = paraStyle.mutableCopy() as! NSMutableParagraphStyle
                let collapse = hideMode && !paraTouched
                let indent = CGFloat(depth) * 24 + 24
                tPara.headIndent = indent
                tPara.firstLineHeadIndent = collapse ? indent : 0
                tPara.paragraphSpacing = 4
                sub.addAttribute(.paragraphStyle, value: tPara, range: fullLocal)
                if checked {
                    let cInter = NSIntersectionRange(span.contentRange, range)
                    if cInter.length > 0 {
                        let cLocal = NSRange(location: cInter.location - range.location, length: cInter.length)
                        sub.addAttributes([
                            .foregroundColor: PlatformColor.fromHex(theme.palette.dimText),
                            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                            .strikethroughColor: PlatformColor.fromHex(theme.palette.dimText)
                        ], range: cLocal)
                    }
                }
                if collapse {
                    var collapseRanges = span.syntaxRanges
                    if let firstSyn = span.syntaxRanges.first, firstSyn.location > range.location {
                        collapseRanges.insert(NSRange(location: range.location, length: firstSyn.location - range.location), at: 0)
                    }
                    applyMarkerStyle(collapseRanges, in: range, to: sub, collapse: true, markerColor: markerColor)
                } else {
                    applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: false, markerColor: markerColor)
                }

            case .horizontalRule:
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: hideMode && !paraTouched, markerColor: markerColor)

            case .table:
                let tFont = EngramFonts.monoFont(named: typography.codeFontName, size: max(12.5, baseFontSize - 1.5))
                sub.addAttribute(.font, value: tFont, range: localRange)

            case .footnoteDefinition:
                sub.addAttributes([
                    .font: EngramFonts.font(named: typography.bodyFontName, size: max(12.5, baseFontSize - 2)),
                    .foregroundColor: PlatformColor.fromHex(theme.palette.dimText)
                ], range: localRange)

            case .bold:
                applyFontTrait(weight: .bold, italic: false, to: sub, range: localRange)
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseMarkers, markerColor: markerColor)

            case .italic:
                applyFontTrait(weight: nil, italic: true, to: sub, range: localRange)
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseMarkers, markerColor: markerColor)

            case .boldItalic:
                applyFontTrait(weight: .bold, italic: true, to: sub, range: localRange)
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseMarkers, markerColor: markerColor)

            case .underline:
                sub.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: localRange)
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseMarkers, markerColor: markerColor)

            case .strikethrough:
                sub.addAttributes([
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .foregroundColor: PlatformColor.fromHex(theme.palette.dimText)
                ], range: localRange)
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseMarkers, markerColor: markerColor)

            case .highlight:
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseMarkers, markerColor: markerColor)

            case .inlineCode:
                let cFont = EngramFonts.monoFont(named: typography.codeFontName, size: max(12, baseFontSize - 1.5))
                sub.addAttributes([
                    .font: cFont,
                    .foregroundColor: PlatformColor.fromHex(theme.palette.codeFg)
                ], range: localRange)
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseMarkers, markerColor: markerColor)

            case .inlineMath:
                let mFont = EngramFonts.monoFont(named: typography.codeFontName, size: max(12.5, baseFontSize - 1))
                sub.addAttributes([
                    .font: mFont,
                    .foregroundColor: PlatformColor.fromHex(theme.palette.synFunction)
                ], range: localRange)
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseMarkers, markerColor: markerColor)

            case .link, .bareURL, .fileAttachment:
                sub.addAttributes([
                    .foregroundColor: PlatformColor.fromHex(theme.palette.link),
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: PlatformColor.fromHex(theme.palette.link).withAlphaComponent(0.45)
                ], range: localRange)
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseMarkers, markerColor: markerColor)

            case .wikiLink:
                sub.addAttributes([
                    .foregroundColor: PlatformColor.fromHex(theme.palette.accent),
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: PlatformColor.fromHex(theme.palette.accent).withAlphaComponent(0.45)
                ], range: localRange)
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseMarkers, markerColor: markerColor)

            case .embed:
                sub.addAttributes([
                    .foregroundColor: PlatformColor.fromHex(theme.palette.accent),
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: PlatformColor.fromHex(theme.palette.accent).withAlphaComponent(0.45)
                ], range: localRange)
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseMarkers, markerColor: markerColor)

            case .tag:
                let tagFont = EngramFonts.font(named: typography.bodyFontName, size: max(12.5, baseFontSize - 1.5), weight: .medium)
                sub.addAttributes([
                    .font: tagFont,
                    .foregroundColor: PlatformColor.fromHex(theme.palette.tagFg)
                ], range: localRange)
                // Dim '#' inside tag pill while keeping the prefix visible
                for syn in span.syntaxRanges {
                    let sInter = NSIntersectionRange(syn, range)
                    if sInter.length > 0 {
                        let sLocal = NSRange(location: sInter.location - range.location, length: sInter.length)
                        sub.addAttribute(.foregroundColor, value: PlatformColor.fromHex(theme.palette.tagFg).withAlphaComponent(0.55), range: sLocal)
                    }
                }

            case .image:
                sub.addAttributes([
                    .foregroundColor: PlatformColor.fromHex(theme.palette.link)
                ], range: localRange)

            case .footnoteReference:
                let fnFont = EngramFonts.font(named: typography.bodyFontName, size: max(10, baseFontSize - 4), weight: .semibold)
                sub.addAttributes([
                    .font: fnFont,
                    .foregroundColor: PlatformColor.fromHex(theme.palette.accent),
                    .baselineOffset: 4
                ], range: localRange)
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseMarkers, markerColor: markerColor)

            case .escape:
                applyMarkerStyle(span.syntaxRanges, in: range, to: sub, collapse: collapseMarkers, markerColor: markerColor)
            }
        }

        return NSTextParagraph(attributedString: sub)
    }

    // MARK: - NSTextLayoutManagerDelegate

    public func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        var deco = ParagraphDecoration()
        deco.hideMarkup = (typography.markupMode == .hide)
        deco.containerLeftInset = containerLeftInset

        if let tcs = textLayoutManager.textContentManager as? NSTextContentStorage,
           let elemRange = textElement.elementRange,
           let range = tcs.engramNSRange(for: elemRange) {
            let touchRange = tcs.textStorage.map { contentRangeExcludingTrailingNewline(range, in: $0.string) } ?? range
            deco.isRevealed = !isMouseDragging && selectionTouches(touchRange)

            // Check heading badge & fold control on this line
            if let heading = headingByLocation[range.location] {
                deco.headingBadge = (heading.level, heading.text, range.location)
            }
            if let key = foldKeyByHeaderLocation[range.location] {
                deco.foldControl = (key, foldedKeys.contains(key))
            }

            // Code block first/middle/last
            for cb in codeBlockLinesBySpan {
                if NSIntersectionRange(cb.range, range).length > 0 {
                    deco.codeBlockLanguage = cb.language
                    deco.codeBlockContentRange = cb.contentRange
                    deco.fragmentIndent = 14
                    let isFirst = range.location <= cb.range.location
                    let isLast = NSMaxRange(range) >= NSMaxRange(cb.range)
                    if isFirst && isLast { deco.codeBlockPosition = .single }
                    else if isFirst { deco.codeBlockPosition = .first }
                    else if isLast { deco.codeBlockPosition = .last }
                    else { deco.codeBlockPosition = .middle }
                    break
                }
            }

            // Callout first/middle/last
            for co in calloutSpans {
                if NSIntersectionRange(co.range, range).length > 0 {
                    deco.calloutKind = co.kind
                    deco.calloutTitle = co.title
                    deco.calloutHeaderRange = range
                    deco.fragmentIndent = 14
                    let isFirst = range.location <= co.range.location
                    let isLast = NSMaxRange(range) >= NSMaxRange(co.range)
                    if isFirst && isLast { deco.calloutPosition = .single }
                    else if isFirst { deco.calloutPosition = .first }
                    else if isLast { deco.calloutPosition = .last }
                    else { deco.calloutPosition = .middle }
                    break
                }
            }

            // Span-level ornaments intersecting this paragraph in O(log S + k)
            for span in intersectingSpans(for: range) {
                let inter = NSIntersectionRange(span.range, range)
                guard inter.length > 0 else { continue }
                switch span.kind {
                case .horizontalRule:
                    deco.isHorizontalRule = true
                case let .blockquote(depth):
                    deco.blockquoteDepth = max(deco.blockquoteDepth, depth)
                    deco.fragmentIndent = CGFloat(min(deco.blockquoteDepth, 4)) * 14 + 12
                case let .bulletItem(depth):
                    deco.bulletDepth = depth
                    if deco.hideMarkup && !deco.isRevealed {
                        deco.fragmentIndent = CGFloat(depth) * 24 + 22
                    }
                case let .taskItem(depth, checked):
                    deco.taskState = (depth, checked, range.location)
                    if deco.hideMarkup && !deco.isRevealed {
                        deco.fragmentIndent = CGFloat(depth) * 24 + 24
                    }
                case .tag:
                    let local = NSRange(location: inter.location - range.location, length: inter.length)
                    deco.tagPillLocalRanges.append(local)
                case .inlineCode:
                    let cInter = NSIntersectionRange(span.contentRange, range)
                    if cInter.length > 0 {
                        deco.inlineCodeLocalRanges.append(NSRange(location: cInter.location - range.location, length: cInter.length))
                    }
                case let .highlight(hlColor):
                    let cInter = NSIntersectionRange(span.contentRange, range)
                    if cInter.length > 0 {
                        deco.highlightLocalRanges.append((NSRange(location: cInter.location - range.location, length: cInter.length), hlColor))
                    }
                default:
                    break
                }
            }

            // Search highlight matches
            for m in searchHighlightRanges {
                let inter = NSIntersectionRange(m, range)
                if inter.length > 0 {
                    deco.searchMatchLocalRanges.append(NSRange(location: inter.location - range.location, length: inter.length))
                }
            }
        }

        return EngramLayoutFragment(textElement: textElement, range: textElement.elementRange, decoration: deco, theme: theme)
    }

    // MARK: - Hosted Block Attachment Builder

    private func makeHostedBlockAttachment(forParagraphRange range: NSRange, fullText: String) -> EngramBlockAttachment? {
        // 1. Interactive Grid Table leader paragraph
        for (idx, table) in parsedDocument.tables.enumerated() {
            if table.range.location == range.location && !selectionTouches(table.range) {
                let blockID = "table:\(idx):\(table.rows.count)x\(table.columnCount)"
                let model = TableOperations.TableModel(from: table)
                let att = cachedAttachment(id: blockID, payload: .table(model: model, sourceRange: table.range))
                att.onCommitTableMarkdown = onCommitTableMarkdown
                return att
            }
        }

        // 1b. Rendered LaTeX Math Block & Mermaid Diagram leader paragraphs
        let fullNS = fullText as NSString
        for span in multilineBlockSpans where span.kind == .mathBlock || span.kind == .mermaidBlock {
            if span.range.location == range.location && !selectionTouches(span.range) && NSMaxRange(span.contentRange) <= fullNS.length {
                let body = fullNS.substring(with: span.contentRange)
                if span.kind == .mathBlock {
                    return cachedAttachment(id: "math:\(body.hashValue)", payload: .mathBlock(source: body))
                } else {
                    return cachedAttachment(id: "mermaid:\(body.hashValue)", payload: .mermaidBlock(source: body))
                }
            }
        }

        // 2. Standalone attachment (image, GIF, PDF, video, file) or {preview} link on this paragraph
        for span in intersectingSpans(for: range) {
            guard span.range.location >= range.location && NSMaxRange(span.range) <= NSMaxRange(range) else { continue }
            // Guard: only replace paragraph with a hosted attachment view if nothing except whitespace sits beside it!
            let rest = NSMutableString(string: fullNS.substring(with: range))
            let relLoc = span.range.location - range.location
            if relLoc >= 0 && relLoc + span.range.length <= rest.length {
                rest.deleteCharacters(in: NSRange(location: relLoc, length: span.range.length))
            }
            guard (rest as String).allSatisfy(\.isWhitespace) else { continue }

            switch span.kind {
            case let .embed(targetNote, targetHeading):
                guard (!targetNote.isEmpty || targetHeading != nil),
                      let resolved = embedResolver?(targetNote, targetHeading) else {
                    continue
                }
                let blockID = "embed:\(span.range.location):\(resolved.title):\(targetHeading ?? ""):\(resolved.previewMarkdown.hashValue)"
                let att = cachedAttachment(
                    id: blockID,
                    payload: .embed(
                        title: resolved.title,
                        targetHeading: targetHeading,
                        previewMarkdown: resolved.previewMarkdown
                    )
                )
                att.onOpenEmbed = onOpenEmbed
                return att

            case let .image(alt, source, width):
                guard let resolved = attachmentResolver?(source) else { continue }
                let trimmedAlt = alt.trimmingCharacters(in: .whitespacesAndNewlines)
                let caption: String? = trimmedAlt.isEmpty ? nil : trimmedAlt
                let payload = makeAttachmentPayload(
                    for: resolved,
                    caption: caption,
                    preferredWidth: width.map { CGFloat($0) }
                )
                let blockID = "att:\(span.range.location):\(resolved.record.blobHash):\(width ?? 0):\(caption ?? "")"
                let spanRange = span.range
                let att = cachedAttachment(id: blockID, payload: payload)
                att.onCommitWidth = { [weak self] newWidth in
                    self?.onCommitAttachmentWidth?(spanRange, newWidth)
                }
                #if os(macOS)
                att.onQuickLook = { url in EngramQuickLookCoordinator.shared.preview(url: url) }
                #else
                att.onQuickLook = { url in PlatformURLOpener.open(url) }
                #endif
                att.onRemoveAttachment = { [weak self] in
                    self?.onRemoveAttachmentRange?(spanRange)
                }
                att.onCommitSketchUpdate = onCommitSketchUpdate
                return att

            case let .fileAttachment(_, source):
                guard let resolved = attachmentResolver?(source) else { continue }
                let payload = makeAttachmentPayload(
                    for: resolved,
                    caption: nil,
                    preferredWidth: nil
                )
                let blockID = "file:\(span.range.location):\(resolved.record.blobHash)"
                let spanRange = span.range
                let att = cachedAttachment(id: blockID, payload: payload)
                #if os(macOS)
                att.onQuickLook = { url in EngramQuickLookCoordinator.shared.preview(url: url) }
                #else
                att.onQuickLook = { url in PlatformURLOpener.open(url) }
                #endif
                att.onRemoveAttachment = { [weak self] in
                    self?.onRemoveAttachmentRange?(spanRange)
                }
                att.onCommitSketchUpdate = onCommitSketchUpdate
                return att

            case let .bareURL(urlStr, isPreview) where isPreview && typography.linkPreviewsEnabled,
                 let .link(_, urlStr, isPreview) where isPreview && typography.linkPreviewsEnabled:
                guard let url = URL(string: urlStr) else { continue }
                return cachedAttachment(id: "preview:\(span.range.location):\(urlStr)", payload: .linkPreview(url: url))

            default:
                continue
            }
        }
        return nil
    }

    private func makeAttachmentPayload(
        for resolved: ResolvedInlineAttachment,
        caption: String?,
        preferredWidth: CGFloat?
    ) -> InlineAttachmentPayload {
        switch resolved.record.kind {
        case .image, .gif:
            return .image(
                url: resolved.url,
                filename: resolved.record.filename,
                caption: caption,
                preferredWidth: preferredWidth,
                ocrHighlightBoxes: resolved.ocrBoxes
            )
        case .pdf:
            return .pdf(url: resolved.url, filename: resolved.record.filename)
        case .video:
            return .video(url: resolved.url, filename: resolved.record.filename)
        case .audio:
            return .audio(
                url: resolved.url,
                filename: resolved.record.filename,
                transcript: resolved.transcript
            )
        case .sketch:
            let doc: SketchDocument
            if let data = try? Data(contentsOf: resolved.url),
               let decoded = try? SketchDocument.decodedJSON(data) {
                doc = decoded
            } else {
                doc = SketchDocument()
            }
            return .sketch(
                url: resolved.url,
                filename: resolved.record.filename,
                document: doc
            )
        case .file:
            return .file(
                url: resolved.url,
                filename: resolved.record.filename,
                size: resolved.record.size
            )
        }
    }

    private func contentRangeExcludingTrailingNewline(_ range: NSRange, in text: String) -> NSRange {
        guard range.length > 0 else { return range }
        let ns = text as NSString
        guard NSMaxRange(range) <= ns.length else { return range }
        let lastChar = ns.character(at: NSMaxRange(range) - 1)
        if lastChar == 0x0A { // '\n'
            return NSRange(location: range.location, length: range.length - 1)
        }
        return range
    }

    private func cachedAttachment(id: String, payload: InlineAttachmentPayload) -> EngramBlockAttachment {
        if let existing = attachmentCache[id] {
            existing.payload = payload
            existing.theme = theme
            return existing
        }
        let fresh = EngramBlockAttachment(blockID: id, payload: payload, theme: theme)
        attachmentCache[id] = fresh
        return fresh
    }

    // MARK: - Helpers

    /// Boundary-inclusive check: touching either edge of a construct reveals its syntax cleanly.
    private func selectionTouches(_ target: NSRange) -> Bool {
        guard isEditorFocused else { return false }
        let selStart = activeSelection.location
        let selEnd = NSMaxRange(activeSelection)
        let tStart = target.location
        let tEnd = NSMaxRange(target)
        return selStart <= tEnd && selEnd >= tStart
    }

    private func applyMarkerStyle(
        _ syntaxRanges: [NSRange],
        in paragraphRange: NSRange,
        to sub: NSMutableAttributedString,
        collapse: Bool,
        markerColor: PlatformColor
    ) {
        for syn in syntaxRanges {
            let inter = NSIntersectionRange(syn, paragraphRange)
            guard inter.length > 0 else { continue }
            let local = NSRange(location: inter.location - paragraphRange.location, length: inter.length)
            if collapse {
                sub.addAttributes([
                    .font: PlatformFont.systemFont(ofSize: 0.01),
                    .foregroundColor: PlatformColor.clear
                ], range: local)
            } else if typography.markupMode != .show {
                sub.addAttribute(.foregroundColor, value: markerColor, range: local)
            }
        }
    }

    private func applyFontTrait(weight: PlatformFont.Weight?, italic: Bool, to sub: NSMutableAttributedString, range: NSRange) {
        sub.enumerateAttribute(.font, in: range) { value, subRange, _ in
            guard let font = value as? PlatformFont else { return }
            let resolved = EngramFonts.applyingTraits(to: font, bold: weight == .bold, italic: italic)
            sub.addAttribute(.font, value: resolved, range: subRange)
        }
    }

    private func color(for kind: SyntaxHighlighter.TokenKind) -> PlatformColor {
        switch kind {
        case .keyword: return PlatformColor.fromHex(theme.palette.synKeyword)
        case .string: return PlatformColor.fromHex(theme.palette.synString)
        case .number: return PlatformColor.fromHex(theme.palette.synNumber)
        case .comment: return PlatformColor.fromHex(theme.palette.synComment)
        case .type: return PlatformColor.fromHex(theme.palette.synType)
        case .function: return PlatformColor.fromHex(theme.palette.synFunction)
        }
    }
}

public extension NSTextContentStorage {
    func engramNSRange(for textRange: NSTextRange) -> NSRange? {
        let loc = offset(from: documentRange.location, to: textRange.location)
        let len = offset(from: textRange.location, to: textRange.endLocation)
        guard loc != NSNotFound, len != NSNotFound, loc >= 0, len >= 0 else { return nil }
        return NSRange(location: loc, length: len)
    }
}
