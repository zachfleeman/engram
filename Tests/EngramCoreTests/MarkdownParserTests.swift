import Foundation
import Testing
@testable import EngramCore

@Suite("MarkdownParser")
struct MarkdownParserTests {
    let parser = MarkdownParser()

    @Test func parsesHeadingsInlineFormattingAndNestedStyles() {
        let md = """
        # Hello **World** #welcome
        ## Sub _italic_ and ***both***
        Paragraph with ~underline~, ~~strike~~, `code **not bold**`, ==yellow== and =={green}emerald==.
        """
        let doc = parser.parse(md)
        #expect(doc.title == "Hello World #welcome")
        #expect(doc.headings.count == 2)
        #expect(doc.headings[0].level == 1)
        #expect(doc.headings[1].level == 2)
        #expect(doc.tags == ["welcome"])
        #expect(doc.hasCode == true)

        let kinds = doc.spans.map(\.kind)
        #expect(kinds.contains(.bold))
        #expect(kinds.contains(.italic))
        #expect(kinds.contains(.boldItalic))
        #expect(kinds.contains(.underline))
        #expect(kinds.contains(.strikethrough))
        #expect(kinds.contains(.inlineCode))
        #expect(kinds.contains(.highlight(color: .yellow)))
        #expect(kinds.contains(.highlight(color: .green)))

        // Inline code suppresses inner **not bold**
        let boldCount = doc.spans.filter { $0.kind == .bold }.count
        #expect(boldCount == 1)
    }

    @Test func parsesNestedTagsAndIgnoresCodeNumbersAndEscapes() {
        let md = """
        # Note Title
        Valid: #work #work/projects/engram #multi word tag# #design/ui_ux
        Ignored: #123 #2026 \\#escaped `#in_code` https://example.com/#anchor
        ```swift
        // #not_a_tag
        ```
        """
        let doc = parser.parse(md)
        #expect(doc.tags == ["work", "work/projects/engram", "multi word tag", "design/ui_ux"])
    }

    @Test func parsesWikiLinksHeadingLinksAndFootnotes() {
        let md = """
        See [[Project Plan]], [[Project Plan|the plan]], [[Project Plan/Timeline]], [[/Local Section|jump]].
        Fact here[^1] and again[^1].

        [^1]: Footnote body text.
        """
        let doc = parser.parse(md)
        #expect(doc.hasWikilinks == true)
        #expect(doc.wikiLinks.count == 4)
        #expect(doc.wikiLinks[0].targetNote == "Project Plan")
        #expect(doc.wikiLinks[0].alias == nil)
        #expect(doc.wikiLinks[1].alias == "the plan")
        #expect(doc.wikiLinks[2].targetNote == "Project Plan")
        #expect(doc.wikiLinks[2].targetHeading == "Timeline")
        #expect(doc.wikiLinks[3].targetNote == nil)
        #expect(doc.wikiLinks[3].targetHeading == "Local Section")
        #expect(doc.wikiLinks[3].alias == "jump")

        #expect(doc.footnotes.count == 1)
        #expect(doc.footnotes[0].id == "1")
        #expect(doc.footnotes[0].number == 1)
        #expect(doc.footnotes[0].referenceRanges.count == 2)
        #expect(doc.footnotes[0].definitionRange != nil)
    }

    @Test func parsesCalloutsCodeMermaidMathAndAttachments() {
        let md = """
        ---
        engram: 2
        ---
        # Architecture
        > [!TIP] Pro Tip
        > Use **TextKit 2** cleanly.

        ```mermaid
        graph LR
          A --> B
        ```

        Inline $E = mc^2$ and block:
        $$
        \\int_0^1 x^2 dx = \\frac{1}{3}
        $$

        ![diagram](photo.png){width=420}
        [spec.pdf](spec.pdf)
        https://apple.com {preview}
        """
        let doc = parser.parse(md)
        #expect(doc.title == "Architecture")
        #expect(doc.imageCount == 1)
        #expect(doc.fileCount == 1)
        #expect(doc.attachments.count == 2)
        #expect(doc.attachments[0].filename == "photo.png")
        #expect(doc.attachments[0].width == 420)
        #expect(doc.attachments[1].filename == "spec.pdf")

        #expect(doc.spans.contains { if case .callout(.tip, "Pro Tip") = $0.kind { return true }; return false })
        #expect(doc.spans.contains { $0.kind == .mermaidBlock })
        #expect(doc.spans.contains { $0.kind == .inlineMath })
        #expect(doc.spans.contains { $0.kind == .mathBlock })
        #expect(doc.spans.contains { if case .bareURL("https://apple.com", true) = $0.kind { return true }; return false })
    }

    @Test func parsesTablesTasksAndFoldableSections() {
        let md = """
        # Sprint
        - [ ] Open item
          - [x] Nested done item
        - [x] Top done item

        ## Metrics
        | Name | Value |
        | :--- | ---: |
        | Speed | **120Hz** |
        | Bugs | 0 |
        """
        let doc = parser.parse(md)
        #expect(doc.todoOpen == 1)
        #expect(doc.todoDone == 2)
        #expect(doc.tables.count == 1)
        #expect(doc.tables[0].alignments == [.left, .right])
        #expect(doc.tables[0].rows.count == 3)
        #expect(doc.tables[0].rows[1][0].text == "Speed")
        #expect(doc.tables[0].rows[1][1].text == "**120Hz**")
        // Bold inside table cell is parsed
        #expect(doc.spans.contains { $0.kind == .bold })
        // Foldable sections: # Sprint, - [ ] Open item, ## Metrics
        #expect(doc.foldableSections.count == 3)
    }

    @Test func exactUTF16OffsetsWithEmojiAndCJK() {
        let md = "🚀 **日本語** and 👨‍👩‍👧‍👦 =={pink}glow== #タグ/開発"
        let doc = parser.parse(md)
        let ns = md as NSString

        let boldSpan = doc.spans.first { $0.kind == .bold }
        #expect(boldSpan != nil)
        #expect(ns.substring(with: boldSpan!.range) == "**日本語**")
        #expect(ns.substring(with: boldSpan!.contentRange) == "日本語")

        let hlSpan = doc.spans.first { $0.kind == .highlight(color: .pink) }
        #expect(hlSpan != nil)
        #expect(ns.substring(with: hlSpan!.range) == "=={pink}glow==")
        #expect(ns.substring(with: hlSpan!.contentRange) == "glow")

        let tagSpan = doc.spans.first { if case .tag = $0.kind { return true }; return false }
        #expect(tagSpan != nil)
        #expect(ns.substring(with: tagSpan!.range) == "#タグ/開発")
    }

    @Test func fuzzTestAllRangesStayWithinUTF16Bounds() {
        let tokens = [
            "# ", "## ", "**", "*", "_", "~~", "~", "==", "=={blue}", "`", "```swift\n", "```\n",
            "$$", "$x$", "[[Note|Alias]]", "[[/Head]]", "[^1]", "[^1]: def", "> [!NOTE]\n> ",
            "- [ ] ", "- [x] ", "| a | b |\n|---|---|\n| 1 | 2 |\n", "![a](b.png){width=100}",
            "#tag/sub", "#multi word#", "\\#", "🚀", "日本語", "\n", " ", "---\n"
        ]
        var state: UInt64 = 0xDEADBEEF_CAFEBABE
        func nextRand(_ upper: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(upper))
        }

        for _ in 0..<300 {
            var s = ""
            let len = 5 + nextRand(40)
            for _ in 0..<len {
                s += tokens[nextRand(tokens.count)]
            }
            let doc = parser.parse(s)
            let maxLen = (s as NSString).length
            #expect(doc.textLengthUTF16 == maxLen)
            for span in doc.spans {
                #expect(span.range.location >= 0)
                #expect(NSMaxRange(span.range) <= maxLen)
                #expect(span.contentRange.location >= 0)
                #expect(NSMaxRange(span.contentRange) <= maxLen)
                for syn in span.syntaxRanges {
                    #expect(syn.location >= 0)
                    #expect(NSMaxRange(syn) <= maxLen)
                }
            }
        }
    }
}
