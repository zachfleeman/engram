import Foundation

/// A single styled or structural construct parsed from Markdown with UTF-16 NSRange coordinates
/// for direct zero-conversion use in TextKit 2 (`NSTextStorage` / `NSTextLayoutManager`).
public struct MarkdownSpan: Sendable, Equatable, Hashable {
    public enum Kind: Sendable, Equatable, Hashable {
        // Block-level constructs
        case frontMatter
        case heading(level: Int)
        case codeBlock(language: String?)
        case mermaidBlock
        case mathBlock
        case blockquote(depth: Int)
        case callout(kind: CalloutKind, title: String?)
        case bulletItem(depth: Int)
        case orderedItem(depth: Int, number: Int)
        case taskItem(depth: Int, checked: Bool)
        case horizontalRule
        case table
        case footnoteDefinition(id: String)

        // Inline constructs
        case bold
        case italic
        case boldItalic
        case underline
        case strikethrough
        case highlight(color: HighlightColor)
        case inlineCode
        case inlineMath
        case link(label: String, url: String, isPreview: Bool)
        case bareURL(url: String, isPreview: Bool)
        case wikiLink(targetNote: String?, targetHeading: String?, alias: String?)
        case embed(targetNote: String, targetHeading: String?)
        case tag(path: String)
        case image(alt: String, source: String, width: Int?)
        case fileAttachment(label: String, source: String)
        case footnoteReference(id: String)
        case escape
    }

    /// Full UTF-16 range including syntax delimiters.
    public var range: NSRange
    /// Inner content UTF-16 range (excluding delimiters).
    public var contentRange: NSRange
    /// Explicit delimiter UTF-16 ranges that Hide Markdown collapses when caret is outside `range`.
    public var syntaxRanges: [NSRange]
    public var kind: Kind

    public init(
        kind: Kind,
        range: NSRange,
        contentRange: NSRange,
        syntaxRanges: [NSRange]
    ) {
        self.kind = kind
        self.range = range
        self.contentRange = contentRange
        self.syntaxRanges = syntaxRanges
    }
}

public struct ParsedHeading: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { "\(level):\(range.location):\(text)" }
    public var level: Int
    public var text: String
    public var range: NSRange
    public var lineIndex: Int

    public init(level: Int, text: String, range: NSRange, lineIndex: Int) {
        self.level = level
        self.text = text
        self.range = range
        self.lineIndex = lineIndex
    }
}

public struct ParsedWikiLink: Sendable, Equatable, Hashable {
    public var targetNote: String?
    public var targetHeading: String?
    public var alias: String?
    public var range: NSRange

    public init(targetNote: String?, targetHeading: String?, alias: String?, range: NSRange) {
        self.targetNote = targetNote
        self.targetHeading = targetHeading
        self.alias = alias
        self.range = range
    }
}

public struct ParsedAttachmentRef: Sendable, Equatable, Hashable {
    public var filename: String
    public var altText: String
    public var isImageSyntax: Bool
    public var width: Int?
    public var range: NSRange

    public init(
        filename: String,
        altText: String,
        isImageSyntax: Bool,
        width: Int?,
        range: NSRange
    ) {
        self.filename = filename
        self.altText = altText
        self.isImageSyntax = isImageSyntax
        self.width = width
        self.range = range
    }
}

public struct ParsedFootnote: Sendable, Equatable, Hashable {
    public var id: String
    public var number: Int
    public var referenceRanges: [NSRange]
    public var definitionRange: NSRange?

    public init(id: String, number: Int, referenceRanges: [NSRange], definitionRange: NSRange?) {
        self.id = id
        self.number = number
        self.referenceRanges = referenceRanges
        self.definitionRange = definitionRange
    }
}

public struct FoldableSection: Identifiable, Sendable, Equatable, Hashable {
    public enum Kind: Sendable, Equatable, Hashable {
        case heading(level: Int)
        case listItem(depth: Int)
    }

    public var id: Int { headerLineRange.location }
    public var kind: Kind
    /// UTF-16 range of the header / parent item line (stays visible when folded).
    public var headerLineRange: NSRange
    /// UTF-16 range of the collapsible body (hidden when folded).
    public var bodyRange: NSRange

    public init(kind: Kind, headerLineRange: NSRange, bodyRange: NSRange) {
        self.kind = kind
        self.headerLineRange = headerLineRange
        self.bodyRange = bodyRange
    }
}

public enum TableColumnAlignment: String, Codable, Sendable, Equatable, Hashable {
    case left
    case center
    case right
    case none
}

public struct ParsedTable: Sendable, Equatable, Hashable {
    public struct Cell: Sendable, Equatable, Hashable {
        public var text: String
        public var range: NSRange
        public var innerRange: NSRange

        public init(text: String, range: NSRange, innerRange: NSRange) {
            self.text = text
            self.range = range
            self.innerRange = innerRange
        }
    }

    public var range: NSRange
    public var alignments: [TableColumnAlignment]
    /// Row 0 is the header row; rows 1... are body rows.
    public var rows: [[Cell]]

    public init(range: NSRange, alignments: [TableColumnAlignment], rows: [[Cell]]) {
        self.range = range
        self.alignments = alignments
        self.rows = rows
    }

    public var columnCount: Int {
        alignments.count
    }
}

public struct ParsedDocument: Sendable, Equatable {
    public var textLengthUTF16: Int
    public var spans: [MarkdownSpan]
    public var title: String
    public var snippet: String
    public var tags: [String]
    public var headings: [ParsedHeading]
    public var wikiLinks: [ParsedWikiLink]
    public var embeds: [ParsedWikiLink]
    public var aliases: [String]
    public var properties: [NoteProperty]
    public var attachments: [ParsedAttachmentRef]
    public var footnotes: [ParsedFootnote]
    public var tables: [ParsedTable]
    public var foldableSections: [FoldableSection]
    public var wordCount: Int
    public var charCount: Int
    public var paragraphCount: Int
    public var hasCode: Bool
    public var hasWikilinks: Bool
    public var imageCount: Int
    public var fileCount: Int
    public var todoOpen: Int
    public var todoDone: Int

    public init(
        textLengthUTF16: Int = 0,
        spans: [MarkdownSpan] = [],
        title: String = "",
        snippet: String = "",
        tags: [String] = [],
        headings: [ParsedHeading] = [],
        wikiLinks: [ParsedWikiLink] = [],
        embeds: [ParsedWikiLink] = [],
        aliases: [String] = [],
        properties: [NoteProperty] = [],
        attachments: [ParsedAttachmentRef] = [],
        footnotes: [ParsedFootnote] = [],
        tables: [ParsedTable] = [],
        foldableSections: [FoldableSection] = [],
        wordCount: Int = 0,
        charCount: Int = 0,
        paragraphCount: Int = 0,
        hasCode: Bool = false,
        hasWikilinks: Bool = false,
        imageCount: Int = 0,
        fileCount: Int = 0,
        todoOpen: Int = 0,
        todoDone: Int = 0
    ) {
        self.textLengthUTF16 = textLengthUTF16
        self.spans = spans
        self.title = title
        self.snippet = snippet
        self.tags = tags
        self.headings = headings
        self.wikiLinks = wikiLinks
        self.embeds = embeds
        self.aliases = aliases
        self.properties = properties
        self.attachments = attachments
        self.footnotes = footnotes
        self.tables = tables
        self.foldableSections = foldableSections
        self.wordCount = wordCount
        self.charCount = charCount
        self.paragraphCount = paragraphCount
        self.hasCode = hasCode
        self.hasWikilinks = hasWikilinks
        self.imageCount = imageCount
        self.fileCount = fileCount
        self.todoOpen = todoOpen
        self.todoDone = todoDone
    }
}
