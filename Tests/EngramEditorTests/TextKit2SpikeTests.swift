import AppKit
import Testing
@testable import EngramEditor
@testable import EngramCore

/// Verifies Claude Opus's TextKit 2 `[spike]` questions directly against macOS 27.3 AppKit:
/// 1. `NSTextContentStorageDelegate.textContentStorage(_:textParagraphWith:)` overlays Hide Markdown
///    display attributes without mutating backing `NSTextStorage` or triggering TextKit 1 fallback.
/// 2. `textContentManager(_:shouldEnumerate:options:)` hides folded follower paragraphs cleanly.
/// 3. Swapping character 0 to U+FFFC + `NSTextAttachment` in the display paragraph works without
///    mutating raw Markdown in `NSTextStorage`.
@Suite("TextKit 2 Spike Verification")
@MainActor
struct TextKit2SpikeTests {

    private final class SpikeDelegate: NSObject, NSTextContentStorageDelegate {
        var hiddenLineIndices: Set<Int> = []
        var hideSyntaxRanges: [NSRange] = []
        var attachParagraphRange: NSRange?
        var cachedAttachment: NSTextAttachment?

        func textContentStorage(_ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
            guard let storage = textContentStorage.textStorage else { return nil }
            let sub = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
            let len = sub.length

            // Test inline marker hiding via 0.01pt transparent font on display copy ONLY
            for syn in hideSyntaxRanges {
                let inter = NSIntersectionRange(syn, range)
                if inter.length > 0 {
                    let local = NSRange(location: inter.location - range.location, length: inter.length)
                    sub.addAttributes([
                        .font: NSFont.systemFont(ofSize: 0.01),
                        .foregroundColor: NSColor.clear
                    ], range: local)
                }
            }

            // Test U+FFFC attachment substitution on display copy ONLY (keeping same UTF-16 length!)
            if let attachRange = attachParagraphRange,
               attachRange.location == range.location,
               len > 0 {
                let att = cachedAttachment ?? NSTextAttachment()
                att.bounds = CGRect(x: 0, y: 0, width: 200, height: 80)
                cachedAttachment = att
                let rep = NSMutableAttributedString(string: "\u{FFFC}", attributes: [.attachment: att])
                sub.replaceCharacters(in: NSRange(location: 0, length: 1), with: rep)
                if len > 1 {
                    sub.addAttributes([
                        .font: NSFont.systemFont(ofSize: 0.01),
                        .foregroundColor: NSColor.clear
                    ], range: NSRange(location: 1, length: len - 1))
                }
            }

            return NSTextParagraph(attributedString: sub)
        }

        func textContentManager(
            _ textContentManager: NSTextContentManager,
            shouldEnumerate textElement: NSTextElement,
            options: NSTextContentManager.EnumerationOptions = []
        ) -> Bool {
            guard let storage = textContentManager as? NSTextContentStorage,
                  let elemRange = textElement.elementRange,
                  let nsRange = storage.nsRange(for: elemRange),
                  let text = storage.textStorage?.string else {
                return true
            }
            // Compute 0-based line index of paragraph
            let prefix = (text as NSString).substring(to: min(nsRange.location, (text as NSString).length))
            let lineIdx = prefix.filter { $0 == "\n" }.count
            return !hiddenLineIndices.contains(lineIdx)
        }
    }

    @Test func textKit2DisplayOverlayFoldingAndAttachmentPreserveCanonicalStorage() {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        guard let tlm = textView.textLayoutManager,
              let tcs = textView.textContentStorage,
              let storage = tcs.textStorage else {
            Issue.record("Expected TextKit 2 stack on macOS 15+")
            return
        }

        final class FallbackFlag: @unchecked Sendable { var value = false }
        let fellBack = FallbackFlag()
        let token = NotificationCenter.default.addObserver(
            forName: NSTextView.willSwitchToNSLayoutManagerNotification,
            object: textView,
            queue: nil
        ) { _ in
            fellBack.value = true
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let markdown = """
        # Section One
        Hello **bold** world
        Folded line inside section
        ![photo](sample.png){width=200}
        """

        let delegate = SpikeDelegate()
        let parsed = MarkdownParser().parse(markdown)
        delegate.hideSyntaxRanges = parsed.spans.flatMap(\.syntaxRanges)
        delegate.hiddenLineIndices = [2] // Fold "Folded line inside section"
        let imgLineRange = (markdown as NSString).range(of: "![photo](sample.png){width=200}")
        delegate.attachParagraphRange = imgLineRange
        tcs.delegate = delegate

        storage.setAttributedString(NSAttributedString(string: markdown, attributes: [
            .font: NSFont.systemFont(ofSize: 16),
            .foregroundColor: NSColor.labelColor
        ]))

        // Force full TextKit 2 layout
        tlm.ensureLayout(for: tlm.documentRange)

        // 1. Must remain pure TextKit 2
        #expect(fellBack.value == false)

        // 2. Backing storage must remain 100% canonical Markdown with zero U+FFFC or 0.01pt fonts
        #expect(storage.string == markdown)
        #expect(!storage.string.contains("\u{FFFC}"))
        let storageFont = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(storageFont?.pointSize == 16)

        // 3. Layout fragments: line 2 is folded out, so only 3 visible fragments (lines 0, 1, 3)
        var fragments: [NSTextLayoutFragment] = []
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { frag in
            fragments.append(frag)
            return true
        }
        #expect(fragments.count == 3)

        // 4. Unfold line 2 & trigger refresh via performEditingTransaction -> all 4 fragments appear
        delegate.hiddenLineIndices = []
        tcs.performEditingTransaction {
            storage.edited(.editedAttributes, range: NSRange(location: 0, length: storage.length), changeInLength: 0)
        }
        tlm.ensureLayout(for: tlm.documentRange)

        var unfoldedFragments: [NSTextLayoutFragment] = []
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { frag in
            unfoldedFragments.append(frag)
            return true
        }
        #expect(unfoldedFragments.count == 4)
        #expect(fellBack.value == false)
    }
}

private extension NSTextContentStorage {
    func nsRange(for textRange: NSTextRange) -> NSRange? {
        let loc = offset(from: documentRange.location, to: textRange.location)
        let len = offset(from: textRange.location, to: textRange.endLocation)
        guard loc != NSNotFound, len != NSNotFound, loc >= 0, len >= 0 else { return nil }
        return NSRange(location: loc, length: len)
    }
}
