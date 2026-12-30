#if os(macOS)
import AppKit
#else
import UIKit
#endif
import EngramCore

/// Visual decoration metadata attached to a single TextKit 2 paragraph fragment.
public struct ParagraphDecoration: Sendable, Equatable {
    public enum BlockPosition: Sendable, Equatable {
        case single
        case first
        case middle
        case last
    }

    public var isHorizontalRule: Bool = false
    public var blockquoteDepth: Int = 0
    public var calloutKind: CalloutKind?
    public var calloutPosition: BlockPosition?
    public var calloutTitle: String?
    public var calloutHeaderRange: NSRange?
    public var codeBlockPosition: BlockPosition?
    public var codeBlockLanguage: String?
    public var codeBlockContentRange: NSRange?
    public var isMathBlock: Bool = false
    public var bulletDepth: Int?
    public var taskState: (depth: Int, checked: Bool, lineStartUTF16: Int)?
    public var headingBadge: (level: Int, title: String, lineStartUTF16: Int)?
    public var foldControl: (key: String, isFolded: Bool)?
    public var tagPillLocalRanges: [NSRange] = []
    public var inlineCodeLocalRanges: [NSRange] = []
    public var highlightLocalRanges: [(NSRange, HighlightColor)] = []
    public var searchMatchLocalRanges: [NSRange] = []
    public var fragmentIndent: CGFloat = 0
    public var containerLeftInset: CGFloat = 44
    public var isRevealed: Bool = false
    public var hideMarkup: Bool = true

    public static func == (lhs: ParagraphDecoration, rhs: ParagraphDecoration) -> Bool {
        lhs.isHorizontalRule == rhs.isHorizontalRule
            && lhs.blockquoteDepth == rhs.blockquoteDepth
            && lhs.calloutKind == rhs.calloutKind
            && lhs.calloutPosition == rhs.calloutPosition
            && lhs.codeBlockPosition == rhs.codeBlockPosition
            && lhs.codeBlockLanguage == rhs.codeBlockLanguage
            && lhs.bulletDepth == rhs.bulletDepth
            && lhs.taskState?.checked == rhs.taskState?.checked
            && lhs.taskState?.depth == rhs.taskState?.depth
            && lhs.headingBadge?.level == rhs.headingBadge?.level
            && lhs.headingBadge?.title == rhs.headingBadge?.title
            && lhs.foldControl?.key == rhs.foldControl?.key
            && lhs.foldControl?.isFolded == rhs.foldControl?.isFolded
            && lhs.fragmentIndent == rhs.fragmentIndent
            && lhs.containerLeftInset == rhs.containerLeftInset
            && lhs.isRevealed == rhs.isRevealed
            && lhs.hideMarkup == rhs.hideMarkup
    }
}

/// Cross-platform TextKit 2 `NSTextLayoutFragment` drawing native vector ornaments
/// identically on macOS, iPadOS, and iOS without polluting `NSTextStorage`.
public final class EngramLayoutFragment: NSTextLayoutFragment {
    public var decoration: ParagraphDecoration
    public var theme: EngramTheme

    public init(textElement: NSTextElement, range: NSTextRange?, decoration: ParagraphDecoration, theme: EngramTheme) {
        self.decoration = decoration
        self.theme = theme
        super.init(textElement: textElement, range: range)
    }

    required init?(coder: NSCoder) {
        self.decoration = ParagraphDecoration()
        self.theme = .graphite
        super.init(coder: coder)
    }

    public override var renderingSurfaceBounds: CGRect {
        let containerWidth = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
        let leftSlack = decoration.fragmentIndent + 48
        let fullCardRect = CGRect(
            x: -leftSlack,
            y: -4,
            width: max(layoutFragmentFrame.width, containerWidth) + leftSlack + 24,
            height: layoutFragmentFrame.height + 8
        )
        return super.renderingSurfaceBounds.insetBy(dx: -leftSlack, dy: -6).union(fullCardRect)
    }

    private func alignedColumnRect(at point: CGPoint) -> CGRect {
        let frame = layoutFragmentFrame
        let containerLeft = point.x - decoration.fragmentIndent
        let containerWidth = textLayoutManager?.textContainer?.size.width ?? (frame.width + decoration.fragmentIndent + 10)
        let columnWidth = max(frame.width + decoration.fragmentIndent, containerWidth - 10)
        return CGRect(x: containerLeft, y: point.y, width: columnWidth, height: frame.height)
    }

    private func firstLineGlyphCenterY(at point: CGPoint) -> CGFloat {
        guard let line = textLineFragments.first else {
            return point.y + layoutFragmentFrame.height * 0.5
        }
        let bounds = line.typographicBounds
        let baselineY = point.y + bounds.minY + line.glyphOrigin.y
        if line.characterRange.length > 0,
           let font = visibleFont(in: line, fallbackRange: line.characterRange) {
            return baselineY - font.capHeight * 0.5
        }
        return point.y + bounds.midY
    }

    private func visibleFont(in line: NSTextLineFragment, fallbackRange: NSRange) -> PlatformFont? {
        let attr = line.attributedString
        let limit = min(attr.length, NSMaxRange(fallbackRange))
        guard fallbackRange.location < limit else { return nil }
        var found: PlatformFont?
        attr.enumerateAttribute(.font, in: NSRange(location: fallbackRange.location, length: limit - fallbackRange.location)) { val, _, stop in
            if let f = val as? PlatformFont, f.pointSize > 1.0 {
                found = f
                stop.pointee = true
            }
        }
        return found
    }

    public override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()

        let frame = layoutFragmentFrame
        let columnRect = alignedColumnRect(at: point)

        // 1. Seamless Background Cards: Code Blocks & Callouts
        if let pos = decoration.codeBlockPosition {
            drawFramedBlock(
                in: context,
                rect: columnRect,
                position: pos,
                fill: PlatformColor.fromHex(theme.palette.codeBg),
                stroke: nil,
                accentLeftStripe: nil
            )
            if pos == .first || pos == .single {
                drawCodeHeaderControls(language: decoration.codeBlockLanguage, in: context, blockRect: columnRect)
            }
        } else if let kind = decoration.calloutKind, let pos = decoration.calloutPosition {
            let accent = calloutAccentColor(kind)
            drawFramedBlock(
                in: context,
                rect: columnRect,
                position: pos,
                fill: accent.withAlphaComponent(theme.isDark ? 0.14 : 0.08),
                stroke: nil,
                accentLeftStripe: accent
            )
            if pos == .first || pos == .single {
                drawCalloutHeaderBadge(kind: kind, accent: accent, in: context, rect: columnRect)
            }
        }

        // 2. Blockquote vertical accent bars (drawn cleanly in the left margin before text)
        if decoration.blockquoteDepth > 0 && decoration.calloutKind == nil {
            let barColor = PlatformColor.fromHex(theme.palette.quoteBar).withAlphaComponent(0.75)
            context.setFillColor(barColor.cgColor)
            let baseX = columnRect.minX
            let contentH = textLineFragments.last.map { $0.typographicBounds.maxY } ?? frame.height
            let barTop = point.y + 2
            let barH = max(6, min(frame.height - 2, contentH))
            for d in 0..<min(decoration.blockquoteDepth, 4) {
                let x = baseX + CGFloat(d) * 14 + 2
                let bar = CGRect(x: x, y: barTop, width: 2.5, height: barH)
                let path = CGPath(roundedRect: bar, cornerWidth: 1.25, cornerHeight: 1.25, transform: nil)
                context.addPath(path)
                context.fillPath()
            }
        }

        // 3. Inline rounded capsules hugging glyph bounds
        drawInlineHighlights(at: point, in: context)

        // 4. Horizontal Rule
        if decoration.isHorizontalRule && decoration.hideMarkup && !decoration.isRevealed {
            let ruleColor = PlatformColor.fromHex(theme.palette.hairline)
            context.setStrokeColor(ruleColor.cgColor)
            context.setLineWidth(1.0)
            let midY = point.y + frame.height * 0.5
            context.move(to: CGPoint(x: columnRect.minX, y: midY))
            context.addLine(to: CGPoint(x: columnRect.maxX, y: midY))
            context.strokePath()
            context.restoreGState()
            return
        }

        // 5. Left-gutter Heading Mark or Fold Chevron
        let centerY = firstLineGlyphCenterY(at: point)
        if let heading = decoration.headingBadge {
            drawHeadingBadge(
                level: heading.level,
                isFolded: decoration.foldControl?.isFolded ?? false,
                columnLeft: columnRect.minX,
                centerY: centerY,
                in: context
            )
        } else if let fold = decoration.foldControl {
            let chevronOffset: CGFloat = (decoration.taskState != nil) ? 34 : ((decoration.bulletDepth != nil) ? 26 : 16)
            drawFoldChevron(
                isFolded: fold.isFolded,
                cx: point.x - chevronOffset,
                cy: centerY,
                in: context
            )
        }

        // 6. Task Checkbox or Multi-level Bullet Glyph
        if decoration.hideMarkup && !decoration.isRevealed {
            if let task = decoration.taskState {
                drawTaskCheckbox(checked: task.checked, textStartX: point.x, centerY: centerY, in: context)
            } else if let depth = decoration.bulletDepth {
                drawBulletGlyph(depth: depth, textStartX: point.x, centerY: centerY, in: context)
            }
        }

        context.restoreGState()

        // 7. Standard TextKit 2 text drawing
        super.draw(at: point, in: context)
    }

    // MARK: - Hit-Testing Helpers

    public func checkboxRect(inFragmentOrigin origin: CGPoint) -> CGRect? {
        guard decoration.taskState != nil, decoration.hideMarkup && !decoration.isRevealed else { return nil }
        let cy = firstLineGlyphCenterY(at: origin)
        let size: CGFloat = 15.5
        let x = origin.x - 21.5
        let y = cy - size * 0.5
        #if os(iOS)
        return CGRect(x: x - 10, y: y - 10, width: size + 20, height: size + 20)
        #else
        return CGRect(x: x - 4, y: y - 4, width: size + 8, height: size + 8)
        #endif
    }

    private func headingBadgeOriginX(columnLeft: CGFloat) -> CGFloat {
        // Keep the badge at least 4pt inside the left edge of the text view's viewport so H1/H2/H3
        // badges are never clipped on narrow iPhone screens while remaining left of the text column.
        let minBadgeX = columnLeft - max(0, decoration.containerLeftInset - 4)
        return max(minBadgeX, columnLeft - 30)
    }

    public func headingBadgeRect(inFragmentOrigin origin: CGPoint) -> CGRect? {
        guard decoration.headingBadge != nil else { return nil }
        let columnLeft = origin.x - decoration.fragmentIndent
        let cy = firstLineGlyphCenterY(at: origin)
        let badgeX = headingBadgeOriginX(columnLeft: columnLeft)
        #if os(iOS)
        return CGRect(x: badgeX - 6, y: cy - 16, width: 34, height: 32)
        #else
        return CGRect(x: badgeX - 4, y: cy - 10, width: 30, height: 20)
        #endif
    }

    public func foldChevronRect(inFragmentOrigin origin: CGPoint) -> CGRect? {
        guard decoration.foldControl != nil && decoration.headingBadge == nil else { return nil }
        let chevronOffset: CGFloat = (decoration.taskState != nil) ? 34 : ((decoration.bulletDepth != nil) ? 26 : 16)
        let cy = firstLineGlyphCenterY(at: origin)
        #if os(iOS)
        return CGRect(x: origin.x - chevronOffset - 14, y: cy - 14, width: 28, height: 28)
        #else
        return CGRect(x: origin.x - chevronOffset - 10, y: cy - 10, width: 20, height: 20)
        #endif
    }

    public func codeCopyButtonRect(inFragmentOrigin origin: CGPoint) -> CGRect? {
        guard let pos = decoration.codeBlockPosition, (pos == .first || pos == .single),
              decoration.codeBlockContentRange != nil else { return nil }
        let col = alignedColumnRect(at: origin)
        return CGRect(x: col.maxX - 32, y: col.minY, width: 34, height: 28)
    }

    public func calloutHeaderRect(inFragmentOrigin origin: CGPoint) -> CGRect? {
        guard decoration.calloutKind != nil,
              let pos = decoration.calloutPosition, (pos == .first || pos == .single),
              decoration.hideMarkup && !decoration.isRevealed,
              decoration.calloutHeaderRange != nil else { return nil }
        let col = alignedColumnRect(at: origin)
        return CGRect(x: col.minX, y: col.minY, width: 160, height: 28)
    }

    // MARK: - Platform Drawing Bridge

    private func withFlippedGraphicsContext(_ context: CGContext, body: () -> Void) {
        #if os(macOS)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
        #else
        UIGraphicsPushContext(context)
        body()
        UIGraphicsPopContext()
        #endif
    }

    private func drawSymbol(
        named name: String,
        pointSize: CGFloat,
        weight: PlatformFont.Weight,
        tint: PlatformColor,
        in rect: CGRect
    ) {
        #if os(macOS)
        if let sym = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight)) {
            let tinted = NSImage(size: sym.size, flipped: false) { r in
                sym.draw(in: r)
                tint.setFill()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: rect)
        }
        #else
        let uiWeight: UIImage.SymbolWeight = {
            switch weight {
            case .bold, .heavy: return .bold
            case .semibold: return .semibold
            case .medium: return .medium
            default: return .regular
            }
        }()
        let cfg = UIImage.SymbolConfiguration(pointSize: pointSize, weight: uiWeight)
        if let sym = UIImage(systemName: name, withConfiguration: cfg)?.withTintColor(tint, renderingMode: .alwaysOriginal) {
            sym.draw(in: rect)
        }
        #endif
    }

    // MARK: - Vector Drawing Helpers

    private func drawFramedBlock(
        in context: CGContext,
        rect: CGRect,
        position: ParagraphDecoration.BlockPosition,
        fill: PlatformColor,
        stroke: PlatformColor?,
        accentLeftStripe: PlatformColor?
    ) {
        let topRound = (position == .single || position == .first)
        let botRound = (position == .single || position == .last)

        let snappedMinY = floor(rect.minY)
        let snappedMaxY = floor(rect.maxY)
        let padded = CGRect(
            x: floor(rect.minX),
            y: snappedMinY,
            width: ceil(rect.width),
            height: max(1, snappedMaxY - snappedMinY)
        )
        let r: CGFloat = 8

        let minX = padded.minX, maxX = padded.maxX
        let minY = padded.minY, maxY = padded.maxY

        let fillPath = CGMutablePath()
        fillPath.move(to: CGPoint(x: minX + (topRound ? r : 0), y: minY))
        fillPath.addLine(to: CGPoint(x: maxX - (topRound ? r : 0), y: minY))
        if topRound {
            fillPath.addArc(tangent1End: CGPoint(x: maxX, y: minY), tangent2End: CGPoint(x: maxX, y: minY + r), radius: r)
        }
        fillPath.addLine(to: CGPoint(x: maxX, y: maxY - (botRound ? r : 0)))
        if botRound {
            fillPath.addArc(tangent1End: CGPoint(x: maxX, y: maxY), tangent2End: CGPoint(x: maxX - r, y: maxY), radius: r)
        }
        fillPath.addLine(to: CGPoint(x: minX + (botRound ? r : 0), y: maxY))
        if botRound {
            fillPath.addArc(tangent1End: CGPoint(x: minX, y: maxY), tangent2End: CGPoint(x: minX, y: maxY - r), radius: r)
        }
        fillPath.addLine(to: CGPoint(x: minX, y: minY + (topRound ? r : 0)))
        if topRound {
            fillPath.addArc(tangent1End: CGPoint(x: minX, y: minY), tangent2End: CGPoint(x: minX + r, y: minY), radius: r)
        }
        fillPath.closeSubpath()

        context.setFillColor(fill.cgColor)
        context.addPath(fillPath)
        context.fillPath()

        if let stripe = accentLeftStripe {
            context.saveGState()
            context.addPath(fillPath)
            context.clip()
            context.setFillColor(stripe.cgColor)
            context.fill(CGRect(x: minX, y: minY, width: 3.0, height: padded.height))
            context.restoreGState()
        }

        if let stroke {
            context.setStrokeColor(stroke.cgColor)
            context.setLineWidth(0.5)
            switch position {
            case .single:
                context.addPath(fillPath)
                context.strokePath()
            case .first:
                let border = CGMutablePath()
                border.move(to: CGPoint(x: minX, y: maxY))
                border.addLine(to: CGPoint(x: minX, y: minY + r))
                border.addArc(tangent1End: CGPoint(x: minX, y: minY), tangent2End: CGPoint(x: minX + r, y: minY), radius: r)
                border.addLine(to: CGPoint(x: maxX - r, y: minY))
                border.addArc(tangent1End: CGPoint(x: maxX, y: minY), tangent2End: CGPoint(x: maxX, y: minY + r), radius: r)
                border.addLine(to: CGPoint(x: maxX, y: maxY))
                context.addPath(border)
                context.strokePath()
            case .middle:
                let border = CGMutablePath()
                border.move(to: CGPoint(x: minX, y: minY))
                border.addLine(to: CGPoint(x: minX, y: maxY))
                border.move(to: CGPoint(x: maxX, y: minY))
                border.addLine(to: CGPoint(x: maxX, y: maxY))
                context.addPath(border)
                context.strokePath()
            case .last:
                let border = CGMutablePath()
                border.move(to: CGPoint(x: minX, y: minY))
                border.addLine(to: CGPoint(x: minX, y: maxY - r))
                border.addArc(tangent1End: CGPoint(x: minX, y: maxY), tangent2End: CGPoint(x: minX + r, y: maxY), radius: r)
                border.addLine(to: CGPoint(x: maxX - r, y: maxY))
                border.addArc(tangent1End: CGPoint(x: maxX, y: maxY), tangent2End: CGPoint(x: maxX, y: maxY - r), radius: r)
                border.addLine(to: CGPoint(x: maxX, y: minY))
                context.addPath(border)
                context.strokePath()
            }
        }
    }

    private func drawCodeHeaderControls(language: String?, in context: CGContext, blockRect: CGRect) {
        let dimColor = PlatformColor.fromHex(theme.palette.dimText)
        let copyX = blockRect.maxX - 24
        let copyY = blockRect.minY + 6

        withFlippedGraphicsContext(context) {
            drawSymbol(
                named: "doc.on.doc",
                pointSize: 10.5,
                weight: .regular,
                tint: dimColor.withAlphaComponent(0.6),
                in: CGRect(x: copyX, y: copyY, width: 13, height: 13)
            )

            if let lang = language, !lang.isEmpty {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: PlatformFont.monospacedSystemFont(ofSize: 10.5, weight: .medium),
                    .foregroundColor: dimColor.withAlphaComponent(0.75)
                ]
                let str = NSAttributedString(string: lang, attributes: attrs)
                let size = str.size()
                str.draw(at: CGPoint(x: copyX - size.width - 8, y: copyY - 1))
            }
        }
    }

    private func drawHeadingBadge(level: Int, isFolded: Bool, columnLeft: CGFloat, centerY: CGFloat, in context: CGContext) {
        let accent = PlatformColor.fromHex(theme.palette.accent)
        let dim = PlatformColor.fromHex(theme.palette.dimText)
        let badgeW: CGFloat = 22
        let badgeH: CGFloat = 15
        let badgeX = headingBadgeOriginX(columnLeft: columnLeft)
        let badgeY = centerY - badgeH * 0.5
        let badgeRect = CGRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)

        context.saveGState()
        if isFolded {
            let pill = CGPath(roundedRect: badgeRect, cornerWidth: 4.5, cornerHeight: 4.5, transform: nil)
            context.setFillColor(accent.withAlphaComponent(0.15).cgColor)
            context.addPath(pill)
            context.fillPath()
            context.setStrokeColor(accent.withAlphaComponent(0.45).cgColor)
            context.setLineWidth(0.75)
            context.addPath(pill)
            context.strokePath()
        }

        let label = "H\(level)"
        let fg = isFolded ? accent : dim.withAlphaComponent(0.42)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: PlatformFont.systemFont(ofSize: 9.5, weight: isFolded ? .semibold : .medium),
            .foregroundColor: fg
        ]
        let str = NSAttributedString(string: label, attributes: attrs)
        let sz = str.size()
        withFlippedGraphicsContext(context) {
            str.draw(at: CGPoint(x: badgeRect.midX - sz.width * 0.5, y: badgeRect.midY - sz.height * 0.5))
        }
        context.restoreGState()
    }

    private func drawCalloutHeaderBadge(kind: CalloutKind, accent: PlatformColor, in context: CGContext, rect: CGRect) {
        guard decoration.hideMarkup && !decoration.isRevealed else { return }
        let title = (decoration.calloutTitle?.isEmpty == false) ? decoration.calloutTitle! : kind.displayTitle
        let attrs: [NSAttributedString.Key: Any] = [
            .font: PlatformFont.systemFont(ofSize: 13.5, weight: .semibold),
            .foregroundColor: accent
        ]
        let textX = rect.minX + 14
        let topY = rect.minY + 6
        withFlippedGraphicsContext(context) {
            drawSymbol(
                named: kind.sfSymbol,
                pointSize: 13,
                weight: .semibold,
                tint: accent,
                in: CGRect(x: textX, y: topY + 1, width: 15, height: 15)
            )
            NSAttributedString(string: title, attributes: attrs).draw(at: CGPoint(x: textX + 21, y: topY))
        }
    }

    private func drawTaskCheckbox(checked: Bool, textStartX: CGFloat, centerY: CGFloat, in context: CGContext) {
        let size: CGFloat = 15.5
        let x = textStartX - 21.5
        let y = centerY - size * 0.5
        let box = CGRect(x: x, y: y, width: size, height: size)
        let path = CGPath(roundedRect: box, cornerWidth: 4.5, cornerHeight: 4.5, transform: nil)
        let accent = PlatformColor.fromHex(theme.palette.accent)

        if checked {
            context.setFillColor(accent.cgColor)
            context.addPath(path)
            context.fillPath()

            let checkmarkColor = PlatformColor.contrastingInk(forBackgroundHex: theme.palette.accent)
            context.setStrokeColor(checkmarkColor.cgColor)
            context.setLineWidth(1.75)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.move(to: CGPoint(x: x + 3.8, y: y + 8.0))
            context.addLine(to: CGPoint(x: x + 6.6, y: y + 10.9))
            context.addLine(to: CGPoint(x: x + 11.8, y: y + 4.8))
            context.strokePath()
        } else {
            context.setStrokeColor(PlatformColor.fromHex(theme.palette.dimText).withAlphaComponent(0.6).cgColor)
            context.setLineWidth(1.35)
            context.addPath(path)
            context.strokePath()
        }
    }

    private func drawBulletGlyph(depth: Int, textStartX: CGFloat, centerY: CGFloat, in context: CGContext) {
        let accent = PlatformColor.fromHex(theme.palette.accent)
        let cx = textStartX - 12
        let cy = centerY + 0.5

        switch depth % 3 {
        case 0:
            context.setFillColor(accent.cgColor)
            context.fillEllipse(in: CGRect(x: cx - 2.5, y: cy - 2.5, width: 5.0, height: 5.0))
        case 1:
            context.setStrokeColor(accent.cgColor)
            context.setLineWidth(1.25)
            context.strokeEllipse(in: CGRect(x: cx - 2.5, y: cy - 2.5, width: 5.0, height: 5.0))
        default:
            let sq = CGRect(x: cx - 2.1, y: cy - 2.1, width: 4.2, height: 4.2)
            let p = CGPath(roundedRect: sq, cornerWidth: 1.0, cornerHeight: 1.0, transform: nil)
            context.setFillColor(accent.withAlphaComponent(0.75).cgColor)
            context.addPath(p)
            context.fillPath()
        }
    }

    private func drawFoldChevron(isFolded: Bool, cx: CGFloat, cy: CGFloat, in context: CGContext) {
        let color = isFolded
            ? PlatformColor.fromHex(theme.palette.accent)
            : PlatformColor.fromHex(theme.palette.dimText).withAlphaComponent(0.4)

        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(1.35)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if isFolded {
            context.move(to: CGPoint(x: cx - 2.2, y: cy - 3.6))
            context.addLine(to: CGPoint(x: cx + 2.2, y: cy))
            context.addLine(to: CGPoint(x: cx - 2.2, y: cy + 3.6))
        } else {
            context.move(to: CGPoint(x: cx - 3.6, y: cy - 1.8))
            context.addLine(to: CGPoint(x: cx, y: cy + 2.2))
            context.addLine(to: CGPoint(x: cx + 3.6, y: cy - 1.8))
        }
        context.strokePath()
        context.restoreGState()
    }

    private func drawInlineHighlights(at point: CGPoint, in context: CGContext) {
        guard !decoration.tagPillLocalRanges.isEmpty
                || !decoration.inlineCodeLocalRanges.isEmpty
                || !decoration.highlightLocalRanges.isEmpty
                || !decoration.searchMatchLocalRanges.isEmpty else {
            return
        }

        func fillRanges(
            _ ranges: [NSRange],
            color: PlatformColor,
            stroke: PlatformColor? = nil,
            radius: CGFloat?,
            padX: CGFloat = 2,
            padY: CGFloat = 1.5
        ) {
            for localRange in ranges {
                for line in textLineFragments {
                    let inter = NSIntersectionRange(localRange, line.characterRange)
                    guard inter.length > 0 else { continue }
                    let startX = line.locationForCharacter(at: inter.location).x
                    let endX = line.locationForCharacter(at: NSMaxRange(inter)).x
                    let bounds = line.typographicBounds

                    let topY: CGFloat
                    let boxH: CGFloat
                    if let font = visibleFont(in: line, fallbackRange: inter) {
                        let baselineY = point.y + bounds.minY + line.glyphOrigin.y
                        topY = baselineY - font.ascender - padY
                        boxH = (font.ascender + abs(font.descender)) + padY * 2
                    } else {
                        topY = point.y + bounds.minY + padY
                        boxH = max(4, bounds.height - padY * 2)
                    }

                    let rect = CGRect(
                        x: point.x + min(startX, endX) - padX,
                        y: topY,
                        width: abs(endX - startX) + padX * 2,
                        height: boxH
                    )
                    let corner = radius ?? (boxH * 0.5)
                    let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
                    context.setFillColor(color.cgColor)
                    context.addPath(path)
                    context.fillPath()
                    if let stroke {
                        context.setStrokeColor(stroke.cgColor)
                        context.setLineWidth(0.5)
                        context.addPath(path)
                        context.strokePath()
                    }
                }
            }
        }

        for (r, hlColor) in decoration.highlightLocalRanges {
            fillRanges([r], color: PlatformColor.fromHex(theme.palette.highlightHex(for: hlColor)), radius: 3, padX: 2, padY: 1)
        }
        fillRanges(
            decoration.inlineCodeLocalRanges,
            color: PlatformColor.fromHex(theme.palette.codeBg),
            stroke: PlatformColor.fromHex(theme.palette.hairline),
            radius: 4.5,
            padX: 4,
            padY: 1.5
        )
        fillRanges(
            decoration.tagPillLocalRanges,
            color: PlatformColor.fromHex(theme.palette.tagBg),
            radius: nil,
            padX: 6.5,
            padY: 1.5
        )
        fillRanges(
            decoration.searchMatchLocalRanges,
            color: PlatformColor.fromHex(theme.palette.warning).withAlphaComponent(0.38),
            radius: 3,
            padX: 1.5,
            padY: 1
        )
    }

    private func calloutAccentColor(_ kind: CalloutKind) -> PlatformColor {
        switch kind {
        case .note: return PlatformColor.fromHex(theme.palette.synType)
        case .tip: return PlatformColor.fromHex(theme.palette.success)
        case .important: return PlatformColor.fromHex(theme.palette.synFunction)
        case .warning: return PlatformColor.fromHex(theme.palette.warning)
        case .caution: return PlatformColor.fromHex(theme.palette.danger)
        }
    }
}
