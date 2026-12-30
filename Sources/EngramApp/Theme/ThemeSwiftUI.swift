import SwiftUI
import EngramCore

public extension Color {
    init(hex: String) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        switch cleaned.count {
        case 6:
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
        case 8:
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
        default:
            self.init(.sRGB, red: 0.5, green: 0.5, blue: 0.5, opacity: 1.0)
        }
    }
}

public extension EngramTheme {
    /// True when the theme's sidebar surface itself is dark (true even for light themes like Graphite).
    var sidebarIsDark: Bool {
        Self.hexIsDark(palette.sidebarBg)
    }

    private static func hexIsDark(_ hex: String) -> Bool {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        var value: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&value), cleaned.count >= 6 else { return true }
        let shift = cleaned.count == 8 ? 8 : 0
        let r = Double((value >> (16 + shift)) & 0xFF) / 255.0
        let g = Double((value >> (8 + shift)) & 0xFF) / 255.0
        let b = Double((value >> shift) & 0xFF) / 255.0
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return luminance < 0.5
    }

    var sidebarBgColor: Color { Color(hex: palette.sidebarBg) }
    var sidebarTextColor: Color { Color(hex: palette.sidebarText) }
    var sidebarDimColor: Color { Color(hex: palette.sidebarDim) }
    var sidebarSelectionColor: Color { Color(hex: palette.sidebarSelection) }
    var sidebarAccentColor: Color { Color(hex: palette.sidebarAccent) }

    var listBgColor: Color { Color(hex: palette.listBg) }
    var editorBgColor: Color { Color(hex: palette.editorBg) }
    var textColor: Color { Color(hex: palette.text) }
    var dimTextColor: Color { Color(hex: palette.dimText) }
    var headingColor: Color { Color(hex: palette.heading) }
    var accentColor: Color { Color(hex: palette.accent) }
    /// High-contrast foreground color (`#1A1A1A` or `#FFFFFF`) for glyphs/text placed over `accentColor`.
    var onAccentColor: Color { Color(hex: Self.contrastingInkHex(forBackgroundHex: palette.accent)) }
    var linkColor: Color { Color(hex: palette.link) }

    /// Returns `"#1A1A1A"` for light/pale hex backgrounds (perceptual luminance > 0.62) and `"#FFFFFF"` otherwise.
    static func contrastingInkHex(forBackgroundHex hex: String) -> String {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        var value: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&value), cleaned.count == 6 || cleaned.count == 8 else {
            return "#FFFFFF"
        }
        let shift = cleaned.count == 8 ? 8 : 0
        let r = Double((value >> (16 + shift)) & 0xFF) / 255.0
        let g = Double((value >> (8 + shift)) & 0xFF) / 255.0
        let b = Double((value >> shift) & 0xFF) / 255.0
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        return luminance > 0.62 ? "#1A1A1A" : "#FFFFFF"
    }
    var codeBgColor: Color { Color(hex: palette.codeBg) }
    var tagBgColor: Color { Color(hex: palette.tagBg) }
    var tagFgColor: Color { Color(hex: palette.tagFg) }
    var selectionBgColor: Color { Color(hex: palette.selectionBg) }
    var hairlineColor: Color { Color(hex: palette.hairline) }
    var dangerColor: Color { Color(hex: palette.danger) }
    var warningColor: Color { Color(hex: palette.warning) }
    var successColor: Color { Color(hex: palette.success) }
}

// MARK: - Shared macOS Tactile Toolbar Button & Motion Helpers

enum EngramMotion {
    static func pane(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.1) : .spring(response: 0.30, dampingFraction: 0.90)
    }

    static func disclosure(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.08) : .easeOut(duration: 0.20)
    }

    static func hover(entering: Bool, reduceMotion: Bool) -> Animation {
        reduceMotion ? .linear(duration: 0.01) : .easeOut(duration: entering ? 0.08 : 0.18)
    }
}

/// Shared tactile macOS icon button style: 28×28 hit target, 6.5pt continuous corners,
/// subtle 7% primary hover fill and 12% press feedback.
struct EngramToolbarButtonStyle: ButtonStyle {
    var isActive: Bool = false
    var accentColor: Color = .accentColor
    var size: CGFloat = 28

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let fillOpacity: Double = {
            guard isEnabled else { return 0 }
            if configuration.isPressed { return 0.12 }
            if isActive { return 0.10 }
            if isHovering { return 0.07 }
            return 0
        }()

        configuration.label
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(isActive ? accentColor.opacity(fillOpacity) : Color.primary.opacity(fillOpacity))
            )
            .opacity(isEnabled ? 1.0 : 0.35)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
            .onHover { inside in
                withAnimation(EngramMotion.hover(entering: inside, reduceMotion: reduceMotion)) {
                    isHovering = inside
                }
            }
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}
