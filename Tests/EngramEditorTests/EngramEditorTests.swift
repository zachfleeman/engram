import AppKit
import Testing
@testable import EngramEditor
@testable import EngramCore

@Suite("EngramTextView & TextKit 2 Engine")
@MainActor
struct EngramEditorTests {
    @Test func formattingCopyAndFoldingPreserveCanonicalMarkdown() {
        let (_, textView) = EngramTextView.makeScrollableEditor()
        let sample = """
        # Top Heading
        Body paragraph with **bold** text.
        - [ ] First task
        - [ ] Second task
        ## Second Section
        Details inside section two.
        """

        textView.loadDocument(text: sample, resetUndo: true)
        #expect(textView.string == sample)
        #expect(textView.textLayoutManager != nil)

        // Toggle bold on "Body"
        let bodyRange = (sample as NSString).range(of: "Body")
        textView.setSelectedRange(bodyRange)
        textView.toggleInlineFormat(.bold)
        #expect(textView.string.contains("**Body**"))

        // Raw Markdown clipboard helper preserves exact canonical Markdown
        let boldLineRange = (textView.string as NSString).range(of: "**Body**")
        textView.setSelectedRange(boldLineRange)
        #expect(textView.selectedRawMarkdown() == "**Body**")

        // Fold all headings, verify fewer fragments, then scrollToRange inside folded section auto-unfolds!
        textView.toggleAllHeadingFolds(fold: true)
        #expect(!textView.contentDelegate.foldedKeys.isEmpty)

        let detailsRange = (textView.string as NSString).range(of: "Details")
        textView.scrollToRange(detailsRange)
        // Scrolling into section two must auto-unfold its heading
        #expect(textView.contentDelegate.foldKeysContaining(location: detailsRange.location).isEmpty)
    }

    @Test func syntaxHighlighterTokenizesSwiftAndPython() {
        let highlighter = SyntaxHighlighter()
        let swiftTokens = highlighter.highlight(code: "struct Note { let count = 42 // hi\n let s = \"ok\" }", language: "swift")
        #expect(swiftTokens.contains { $0.kind == .keyword })
        #expect(swiftTokens.contains { $0.kind == .type })
        #expect(swiftTokens.contains { $0.kind == .number })
        #expect(swiftTokens.contains { $0.kind == .comment })
        #expect(swiftTokens.contains { $0.kind == .string })

        let pyTokens = highlighter.highlight(code: "def greet(name):\n    # hello\n    return 'hi'", language: "python")
        #expect(pyTokens.contains { $0.kind == .keyword })
        #expect(pyTokens.contains { $0.kind == .function })
        #expect(pyTokens.contains { $0.kind == .comment })
        #expect(pyTokens.contains { $0.kind == .string })
    }

    @Test func offlineMathAndMermaidParsersHandleFormulasAndDiagrams() {
        let formatted = MathPrettyFormatter.format(#"\int_0^1 \frac{x^2}{2} dx = \frac{1}{6}"#)
        #expect(formatted.contains("∫"))
        #expect(formatted.contains("²"))

        let flow = MermaidDiagram.parse("graph LR\n  A[Start] --> B(Finish)")
        if case let .flowchart(horizontal, nodes, edges) = flow {
            #expect(horizontal == true)
            #expect(nodes.count == 2)
            #expect(edges.count == 1)
        } else {
            Issue.record("Expected flowchart")
        }

        let pie = MermaidDiagram.parse("pie\n  title Tasks\n  \"Done\" : 75\n  \"Open\" : 25")
        if case let .pie(title, slices) = pie {
            #expect(title == "Tasks")
            #expect(slices.count == 2)
        } else {
            Issue.record("Expected pie chart")
        }
    }

    @Test @MainActor func indexedSpanLookupMatchesLinearScanAcrossLongDocument() {
        var sections: [String] = []
        for idx in 1...120 {
            sections.append("""
            ## Section \(idx)
            Paragraph with **bold \(idx)**, *italic*, `code_\(idx)`, ==highlight==, and [[Note \(idx)]] #tag\(idx % 5).

            > [!TIP] Callout \(idx)
            > Helpful note inside block \(idx).

            ```swift
            let value\(idx) = \(idx) * 2
            ```
            """)
        }
        let docText = sections.joined(separator: "\n\n")
        let delegate = EngramTextContentStorageDelegate()
        delegate.rebuildDocumentIndex(from: docText)

        let ns = docText as NSString
        var loc = 0
        var checkedParagraphs = 0
        while loc < ns.length {
            let paraRange = ns.lineRange(for: NSRange(location: loc, length: 0))
            let indexed = delegate.intersectingSpans(for: paraRange)
            let linear = delegate.parsedDocument.spans.filter { NSIntersectionRange($0.range, paraRange).length > 0 }
            #expect(indexed.map(\.range) == linear.map(\.range))
            #expect(indexed.map(\.kind) == linear.map(\.kind))
            loc = NSMaxRange(paraRange)
            checkedParagraphs += 1
        }
        #expect(checkedParagraphs > 400)
        #expect(delegate.parsedDocument.spans.count > 1000)
    }

    @Test func embedAudioSketchCaptionFrontmatterAndVimPreserveCanonicalMarkdown() throws {
        EngramBlockAttachment.registerViewProvider()
        let (_, textView) = EngramTextView.makeScrollableEditor()

        // Create temporary media files (sketch JSON, audio placeholder, tiny PNG)
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-editor-int-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sketchDoc = SketchDocument(
            version: 1,
            canvasWidth: 400,
            canvasHeight: 240,
            strokes: [
                SketchStroke(
                    points: [CGPoint(x: 10, y: 10), CGPoint(x: 120, y: 90)],
                    colorHex: "#232529",
                    width: 4.0
                )
            ]
        )
        let sketchURL = tmpDir.appendingPathComponent("diagram.engramsketch")
        try sketchDoc.encodedJSON().write(to: sketchURL)

        let audioURL = tmpDir.appendingPathComponent("memo.m4a")
        try Data("placeholder-audio".utf8).write(to: audioURL)

        let imageURL = tmpDir.appendingPathComponent("photo.png")
        let pngData = try #require(sketchDoc.renderPNG(scale: 1.0))
        try pngData.write(to: imageURL)

        let markdown = """
        ---
        status: draft
        ---
        # Workspace Integration
        See [[Architecture#Storage]] for context.
        ![[Architecture#Storage]]
        ![[memo.m4a]]
        ![[diagram.engramsketch]]
        ![Mountain Sunrise](photo.png){width=320}
        Final paragraph line.
        """

        var openedNavEvents: [EditorNavigationEvent] = []
        var committedSketches: [(String, SketchDocument)] = []

        textView.onNavigate = { event in
            openedNavEvents.append(event)
        }
        textView.onCommitSketchUpdate = { filename, updated in
            committedSketches.append((filename, updated))
        }
        textView.embedResolver = { noteTitle, heading in
            if noteTitle == "Architecture" {
                return (
                    title: "Architecture",
                    previewMarkdown: "## \(heading ?? "Overview")\nPure **TextKit 2** storage keeps canonical Markdown."
                )
            }
            return nil
        }
        textView.attachmentResolver = { source in
            switch source {
            case "memo.m4a":
                return ResolvedInlineAttachment(
                    url: audioURL,
                    record: AttachmentRecord(noteID: "n1", blobHash: "h-audio", filename: "memo.m4a", mimeType: "audio/mp4", kind: .audio, size: 17),
                    ocrBoxes: [],
                    transcript: "Spoken summary of the design."
                )
            case "diagram.engramsketch":
                return ResolvedInlineAttachment(
                    url: sketchURL,
                    record: AttachmentRecord(noteID: "n1", blobHash: "h-sketch", filename: "diagram.engramsketch", mimeType: "application/vnd.engram.sketch", kind: .sketch, size: 200),
                    ocrBoxes: [],
                    transcript: nil
                )
            case "photo.png":
                return ResolvedInlineAttachment(
                    url: imageURL,
                    record: AttachmentRecord(noteID: "n1", blobHash: "h-img", filename: "photo.png", mimeType: "image/png", kind: .image, size: Int64(pngData.count)),
                    ocrBoxes: [],
                    transcript: nil
                )
            default:
                return nil
            }
        }

        textView.loadDocument(text: markdown, resetUndo: true)

        // Move caret to final paragraph so frontmatter is hidden and embed/audio/sketch/image become hosted attachments
        let finalRange = (markdown as NSString).range(of: "Final paragraph")
        textView.setSelectedRange(NSRange(location: finalRange.location, length: 0))

        let tlm = try #require(textView.textLayoutManager)
        let tcs = try #require(textView.textContentStorage)
        tlm.ensureLayout(for: tlm.documentRange)

        // 1. Verify backing NSTextStorage remains 100% canonical Markdown with zero U+FFFC
        #expect(textView.string == markdown)
        #expect(!textView.string.contains("\u{FFFC}"))

        // 2. Count visible fragments with frontmatter hidden (3 YAML lines hidden -> 7 visible body lines)
        func visibleFragmentCount() -> Int {
            var count = 0
            tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { _ in
                count += 1
                return true
            }
            return count
        }
        let hiddenFMCount = visibleFragmentCount()
        #expect(hiddenFMCount == 7)

        // Moving caret to line 0 reveals the 3 YAML frontmatter lines cleanly
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        tlm.ensureLayout(for: tlm.documentRange)
        let revealedFMCount = visibleFragmentCount()
        #expect(revealedFMCount == 10)

        // Switching markupMode away from .hide also reveals YAML frontmatter even when caret is on final line
        textView.setSelectedRange(NSRange(location: finalRange.location, length: 0))
        tlm.ensureLayout(for: tlm.documentRange)
        #expect(visibleFragmentCount() == 7)
        textView.typography.markupMode = .show
        tlm.ensureLayout(for: tlm.documentRange)
        #expect(visibleFragmentCount() == 10)
        textView.typography.markupMode = .hide
        tlm.ensureLayout(for: tlm.documentRange)
        #expect(visibleFragmentCount() == 7)

        // Move caret back to final paragraph to inspect hosted block attachments on display paragraphs
        textView.setSelectedRange(NSRange(location: finalRange.location, length: 0))
        let ns = markdown as NSString

        func hostedAttachment(containing needle: String) -> EngramBlockAttachment? {
            let r = ns.range(of: needle)
            let lineRange = ns.lineRange(for: r)
            let para = textView.contentDelegate.textContentStorage(tcs, textParagraphWith: lineRange)
            return para?.attributedString.attribute(.attachment, at: 0, effectiveRange: nil) as? EngramBlockAttachment
        }

        // Embed transclusion card
        let embedAtt = try #require(hostedAttachment(containing: "![[Architecture#Storage]]"))
        if case let .embed(title, heading, preview) = embedAtt.payload {
            #expect(title == "Architecture")
            #expect(heading == "Storage")
            #expect(preview.contains("TextKit 2"))
        } else {
            Issue.record("Expected .embed attachment payload")
        }
        embedAtt.onOpenEmbed?("Architecture", "Storage")
        #expect(openedNavEvents.count == 1)
        if case let .openWikiLink(noteTitle, heading) = openedNavEvents[0] {
            #expect(noteTitle == "Architecture")
            #expect(heading == "Storage")
        } else {
            Issue.record("Expected .openWikiLink from embed click")
        }

        // Audio card with transcript
        let audioAtt = try #require(hostedAttachment(containing: "![[memo.m4a]]"))
        if case let .audio(url, filename, transcript) = audioAtt.payload {
            #expect(url == audioURL)
            #expect(filename == "memo.m4a")
            #expect(transcript == "Spoken summary of the design.")
        } else {
            Issue.record("Expected .audio attachment payload")
        }

        // Sketch card with decoded SketchDocument & update callback
        let sketchAtt = try #require(hostedAttachment(containing: "![[diagram.engramsketch]]"))
        if case let .sketch(url, filename, doc) = sketchAtt.payload {
            #expect(url == sketchURL)
            #expect(filename == "diagram.engramsketch")
            #expect(doc == sketchDoc)
        } else {
            Issue.record("Expected .sketch attachment payload")
        }
        sketchAtt.onCommitSketchUpdate?("diagram.engramsketch", sketchDoc)
        #expect(committedSketches.count == 1)
        #expect(committedSketches[0].0 == "diagram.engramsketch")

        // Image with alt-text caption
        let imgAtt = try #require(hostedAttachment(containing: "![Mountain Sunrise](photo.png)"))
        if case let .image(url, filename, caption, width, _) = imgAtt.payload {
            #expect(url == imageURL)
            #expect(filename == "photo.png")
            #expect(caption == "Mountain Sunrise")
            #expect(width == 320)
        } else {
            Issue.record("Expected .image attachment payload with caption")
        }

        // Verify EngramAttachmentViewProvider builds views & bounds cleanly for all new payloads
        let docLoc = tcs.documentRange.location
        for att in [embedAtt, audioAtt, sketchAtt, imgAtt] {
            let provider = EngramAttachmentViewProvider(
                textAttachment: att,
                parentView: textView,
                textLayoutManager: tlm,
                location: docLoc
            )
            let bounds = provider.attachmentBounds(
                for: [:],
                location: docLoc,
                textContainer: textView.textContainer,
                proposedLineFragment: CGRect(x: 0, y: 0, width: 640, height: 20),
                position: .zero
            )
            #expect(bounds.width > 0 && bounds.height > 0)
            provider.loadView()
            #expect(provider.view != nil)
        }

        // 3. Option-click vs Cmd-click on WikiLink
        let wikiLoc = ns.range(of: "Architecture#Storage").location
        #expect(textView.handleSpanClick(at: wikiLoc, openWikiInSplit: true) == true)
        if case let .openWikiLinkInSplit(noteTitle, heading) = openedNavEvents.last {
            #expect(noteTitle == "Architecture")
            #expect(heading == "Storage")
        } else {
            Issue.record("Expected .openWikiLinkInSplit for Option-click")
        }

        // 4. Smart URL paste onto selection, Rich HTML -> Markdown, RTF -> Markdown, and non-structural fallback
        let finalWordRange = (textView.string as NSString).range(of: "Final")
        textView.setSelectedRange(finalWordRange)
        #expect(textView.handleCustomPaste(plainString: "https://engram.app/docs") == true)
        #expect(textView.string.contains("[Final](https://engram.app/docs)"))

        let endLoc = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: endLoc, length: 0))
        #expect(textView.handleCustomPaste(
            plainString: "Hello bold world",
            htmlString: "<p>Hello <strong>bold</strong> <em>world</em></p>"
        ) == true)
        #expect(textView.string.contains("Hello **bold** *world*"))

        // RTF with bold + italic -> clean Markdown
        let rtfAttr = NSMutableAttributedString(string: "Rich ")
        rtfAttr.append(NSAttributedString(string: "Note", attributes: [.font: NSFont.boldSystemFont(ofSize: 14)]))
        let rtfData = try rtfAttr.data(
            from: NSRange(location: 0, length: rtfAttr.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )
        let rtfLoc = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: rtfLoc, length: 0))
        #expect(textView.handleCustomPaste(plainString: "Rich Note", rtfData: rtfData) == true)
        #expect(textView.string.contains("Rich **Note**"))

        // Plain code-editor HTML without structural tags falls back to standard plain text paste
        #expect(textView.handleCustomPaste(
            plainString: "let x = 1",
            htmlString: "<div style=\"font-family: Menlo\"><span>let x = 1</span></div>"
        ) == false)

        // 5. VimModeEngine integration inside EngramTextView preserves canonical Markdown
        let vimDoc = "# Heading\nalpha beta\ngamma delta"
        textView.loadDocument(text: vimDoc, resetUndo: true)
        textView.vimModeEnabled = true
        #expect(textView.vimEngine.mode == .normal)
        #expect(textView.vimEngine.cursorStyle == .block)

        // Move down to "alpha beta", advance a word, delete line with dd, paste below with p
        #expect(textView.handleVimKey("j") == true)
        #expect(textView.handleVimKey("w") == true)
        let betaLoc = (vimDoc as NSString).range(of: "beta").location
        #expect(textView.selectedRange().location == betaLoc)

        #expect(textView.handleVimKey("d") == true)
        #expect(textView.handleVimKey("d") == true)
        #expect(textView.string == "# Heading\ngamma delta")

        #expect(textView.handleVimKey("p") == true)
        #expect(textView.string == "# Heading\ngamma delta\nalpha beta")

        // Enter Insert mode -> thin bar cursor; key passes through; Escape -> Normal block cursor
        #expect(textView.handleVimKey("i") == true)
        #expect(textView.vimEngine.mode == .insert)
        #expect(textView.vimEngine.cursorStyle == .bar)
        #expect(textView.handleVimKey("z") == false)
        #expect(textView.handleVimKey("", isEscape: true) == true)
        #expect(textView.vimEngine.mode == .normal)
        #expect(textView.vimEngine.cursorStyle == .block)
        #expect(!textView.string.contains("\u{FFFC}"))
    }

    @Test func bundledFontsBlockAttachmentsAndGutterGeometryRenderCorrectly() {
        // 1. All bundled font families resolve cleanly when registered from Resources/Fonts
        let fontsDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/Fonts", isDirectory: true)
        EngramFonts.registerBundledFonts(from: fontsDir)
        let inter = EngramFonts.font(named: "Inter", size: 16)
        let interBold = EngramFonts.applyingTraits(to: inter, bold: true, italic: false)
        let interItalic = EngramFonts.applyingTraits(to: inter, bold: false, italic: true)
        let serif = EngramFonts.font(named: "Source Serif 4", size: 16)
        let mono = EngramFonts.monoFont(named: "JetBrains Mono", size: 14)
        #expect(inter.fontName == "Inter-Regular")
        #expect(interBold.fontName == "Inter-Bold")
        #expect(interItalic.fontName == "Inter-Italic")
        #expect(serif.fontName == "SourceSerif4-Regular")
        #expect(mono.fontName == "JetBrainsMono-Regular")

        // 2. Inline block attachments (tables, math, mermaid, images) provide a live viewProvider with tracked bounds
        EngramBlockAttachment.registerViewProvider()
        let (_, textView) = EngramTextView.makeScrollableEditor()
        let md = """
        # Title

        - [ ] First task
        - Bullet item

        | Col A | Col B |
        | --- | --- |
        | One | Two |

        End line
        """
        textView.loadDocument(text: md, resetUndo: true)
        textView.setSelectedRange(NSRange(location: (md as NSString).length, length: 0))

        guard let tlm = textView.textLayoutManager, let tcs = textView.textContentStorage else {
            Issue.record("Missing TextKit 2 stack")
            return
        }
        tlm.ensureLayout(for: tcs.documentRange)

        var sawTableBlock = false
        var sawTaskFragment = false
        tlm.enumerateTextLayoutFragments(from: tcs.documentRange.location, options: [.ensuresLayout]) { frag in
            if let ef = frag as? EngramLayoutFragment {
                if ef.decoration.taskState != nil {
                    sawTaskFragment = true
                    let origin = ef.layoutFragmentFrame.origin
                    if let boxRect = ef.checkboxRect(inFragmentOrigin: origin) {
                        // Checkbox must sit cleanly to the LEFT of the indented text origin (never on top of text!)
                        #expect(boxRect.midX < origin.x)
                    } else {
                        Issue.record("Expected checkboxRect on task fragment")
                    }
                }
                if let p = frag.textElement as? NSTextParagraph,
                   p.attributedString.string.hasPrefix("\u{FFFC}"),
                   let att = p.attributedString.attribute(.attachment, at: 0, effectiveRange: nil) as? EngramBlockAttachment {
                    sawTableBlock = true
                    #expect(att.allowsTextAttachmentView == true)
                    #expect(ef.layoutFragmentFrame.width > 200)
                    #expect(ef.layoutFragmentFrame.height > 80)
                }
            }
            return true
        }
        #expect(sawTableBlock)
        #expect(sawTaskFragment)
    }
}
