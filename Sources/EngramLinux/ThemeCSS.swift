import Foundation
import EngramCore

enum ThemeCSS {
    static func cssColor(_ hex: String) -> String {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if cleaned.count == 8, let val = UInt32(cleaned, radix: 16) {
            let r = (val >> 24) & 0xFF
            let g = (val >> 16) & 0xFF
            let b = (val >> 8) & 0xFF
            let a = Double(val & 0xFF) / 255.0
            return String(format: "rgba(%u, %u, %u, %.3f)", r, g, b, a)
        }
        return "#\(cleaned)"
    }

    static func cssAlpha(_ hex: String, alpha: Double) -> String {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count >= 6, let val = UInt32(String(cleaned.prefix(6)), radix: 16) else {
            return hex
        }
        let r = (val >> 16) & 0xFF
        let g = (val >> 8) & 0xFF
        let b = val & 0xFF
        return String(format: "rgba(%u, %u, %u, %.3f)", r, g, b, alpha)
    }

    static func rgbaComponents(_ hex: String) -> (r: Float, g: Float, b: Float, a: Float) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count >= 6, let val = UInt32(String(cleaned.prefix(6)), radix: 16) else {
            return (0.145, 0.141, 0.133, 1.0)
        }
        let r = Float((val >> 16) & 0xFF) / 255.0
        let g = Float((val >> 8) & 0xFF) / 255.0
        let b = Float(val & 0xFF) / 255.0
        return (r, g, b, 1.0)
    }

    static func generate(theme: EngramTheme, typography: TypographySettings, textScale: Double = 1.0) -> String {
        let p = theme.palette
        let bodyFont = typography.bodyFontName.replacingOccurrences(of: "\"", with: "")
        let scale = min(max(textScale, 0.65), 2.5)

        func fs(_ basePx: Double) -> String {
            String(format: "%.2fpx", basePx * scale)
        }
        func sz(_ basePx: Double) -> String {
            "\(Int((basePx * scale).rounded()))px"
        }

        let sidebarHover = cssAlpha(p.sidebarText, alpha: 0.055)
        let cardSelectedBg = cssAlpha(p.accent, alpha: theme.isDark ? 0.16 : 0.10)
        let cardHoverBg = cssAlpha(p.text, alpha: theme.isDark ? 0.05 : 0.035)
        let searchBg = cssAlpha(p.text, alpha: theme.isDark ? 0.07 : 0.045)
        let searchBorder = cssAlpha(p.text, alpha: 0.07)
        let searchFocusBorder = cssAlpha(p.accent, alpha: 0.55)
        let sidebarBorder = theme.isDark ? cssAlpha("#000000", alpha: 0.35) : cssAlpha("#000000", alpha: 0.14)
        let toolbarHover = cssAlpha(p.text, alpha: theme.isDark ? 0.075 : 0.055)
        let accentSoft = cssAlpha(p.accent, alpha: theme.isDark ? 0.20 : 0.13)

        return """
        /* Root Window */
        window.engram-window {
            background-color: \(cssColor(p.editorBg));
            color: \(cssColor(p.text));
            font-family: "\(bodyFont)", "Adwaita Sans", "Inter", "Noto Sans", sans-serif;
        }

        /* Crisp 1px Pane Hairlines */
        paned > separator {
            min-width: 1px;
            min-height: 1px;
            background-color: \(cssColor(p.hairline));
        }
        paned.engram-outer-paned > separator {
            background-color: \(sidebarBorder);
        }

        /* ===== LEFT SIDEBAR (Apple-matched quiet hierarchy) ===== */
        .engram-sidebar {
            background-color: \(cssColor(p.sidebarBg));
            color: \(cssColor(p.sidebarText));
        }
        .engram-sidebar list {
            background-color: transparent;
            padding: 14px 8px 8px 8px;
        }
        .engram-sidebar list row {
            border-radius: 7px;
            padding: 4px 10px;
            margin: 1px 0;
            min-height: \(sz(28));
            color: \(cssColor(p.sidebarText));
            background-color: transparent;
            transition: background-color 110ms ease;
        }
        .engram-sidebar list row:hover {
            background-color: \(sidebarHover);
        }
        .engram-sidebar list row:selected {
            background-color: \(cssColor(p.sidebarSelection));
            color: \(cssColor(p.sidebarText));
        }
        .engram-sidebar list row.engram-spacer-row,
        .engram-sidebar list row.engram-spacer-row:hover {
            background-color: transparent;
            min-height: 10px;
            padding: 0;
            margin: 0;
        }
        .engram-sidebar-icon {
            color: \(cssColor(p.sidebarDim));
            opacity: 0.88;
        }
        .engram-sidebar list row:selected .engram-sidebar-icon {
            color: \(cssColor(p.sidebarAccent));
            opacity: 1.0;
        }
        .engram-sidebar-label {
            color: \(cssAlpha(p.sidebarText, alpha: 0.90));
            font-size: \(fs(13));
            font-weight: 450;
        }
        .engram-sidebar-sublabel {
            color: \(cssAlpha(p.sidebarText, alpha: 0.86));
            font-size: \(fs(12.5));
            font-weight: 450;
        }
        .engram-sidebar list row:selected .engram-sidebar-label,
        .engram-sidebar list row:selected .engram-sidebar-sublabel {
            color: \(cssColor(p.sidebarText));
            font-weight: 550;
        }
        /* Hover-only / Selected-only counts matching Apple Engram */
        .engram-sidebar-count {
            color: \(cssColor(p.sidebarDim));
            font-size: \(fs(11));
            font-weight: 500;
            opacity: 0;
            transition: opacity 120ms ease;
        }
        .engram-sidebar list row:hover .engram-sidebar-count,
        .engram-sidebar list row:selected .engram-sidebar-count {
            opacity: 0.78;
        }
        .engram-sidebar-tag-hash {
            color: \(cssColor(p.sidebarDim));
            font-weight: 600;
            font-size: \(fs(12.5));
        }
        .engram-sidebar list row:selected .engram-sidebar-tag-hash {
            color: \(cssColor(p.sidebarAccent));
        }
        button.engram-chevron-btn {
            padding: 0;
            margin: 0;
            min-width: 14px;
            min-height: 14px;
            color: \(cssAlpha(p.sidebarDim, alpha: 0.70));
            border-radius: 4px;
        }
        button.engram-chevron-btn:hover {
            color: \(cssColor(p.sidebarText));
            background-color: \(sidebarHover);
        }
        .engram-sidebar-footer {
            background-color: \(cssColor(p.sidebarBg));
            padding: 6px 10px 8px 10px;
        }
        .engram-sidebar button.flat {
            color: \(cssAlpha(p.sidebarDim, alpha: 0.85));
            border-radius: 6px;
            min-height: 26px;
            min-width: 26px;
            padding: 3px 6px;
        }
        .engram-sidebar button.flat:hover {
            background-color: \(sidebarHover);
            color: \(cssColor(p.sidebarText));
        }
        .engram-sidebar-sync-lbl {
            color: \(cssAlpha(p.sidebarDim, alpha: 0.72));
            font-size: \(fs(11));
        }

        /* ===== MIDDLE NOTE LIST (Apple-matched) ===== */
        .engram-notelist {
            background-color: \(cssColor(p.listBg));
            color: \(cssColor(p.text));
        }
        .engram-notelist-header {
            background-color: \(cssColor(p.listBg));
            color: \(cssColor(p.heading));
            min-height: \(sz(42));
            padding: 6px 10px 4px 10px;
        }
        menubutton.engram-section-menu > button {
            background-color: transparent;
            border: none;
            box-shadow: none;
            border-radius: 6px;
            padding: 4px 7px;
            min-height: \(sz(28));
        }
        menubutton.engram-section-menu > button:hover {
            background-color: \(toolbarHover);
        }
        .engram-section-title {
            color: \(cssColor(p.heading));
            font-weight: 650;
            font-size: \(fs(14));
        }
        .engram-section-chevron {
            color: \(cssAlpha(p.dimText, alpha: 0.75));
        }
        button.engram-toolbar-icon {
            background-color: transparent;
            border: none;
            box-shadow: none;
            color: \(cssColor(p.dimText));
            border-radius: 6.5px;
            min-height: 28px;
            min-width: 28px;
            padding: 4px 6px;
        }
        button.engram-toolbar-icon:hover {
            background-color: \(toolbarHover);
            color: \(cssColor(p.heading));
        }
        menubutton.engram-toolbar-menu > button {
            background-color: transparent;
            border: none;
            box-shadow: none;
            color: \(cssColor(p.dimText));
            border-radius: 6.5px;
            min-height: 28px;
            min-width: 28px;
            padding: 4px 6px;
        }
        menubutton.engram-toolbar-menu > button:hover {
            background-color: \(toolbarHover);
            color: \(cssColor(p.heading));
        }
        .engram-search-wrap {
            padding: 0 10px 8px 10px;
            background-color: \(cssColor(p.listBg));
        }
        .engram-search-entry {
            background-color: \(searchBg);
            color: \(cssColor(p.text));
            border: 1px solid \(searchBorder);
            border-radius: 8px;
            min-height: \(sz(30));
            padding: 0 8px;
            font-size: \(fs(12.5));
            box-shadow: none;
        }
        .engram-search-entry:focus-within {
            border-color: \(searchFocusBorder);
            background-color: \(cssColor(p.editorBg));
        }
        .engram-op-bar {
            padding: 0 10px 6px 10px;
            background-color: \(cssColor(p.listBg));
        }
        button.engram-op-chip {
            background-color: \(cssColor(p.selectionBg));
            color: \(cssColor(p.text));
            border: none;
            border-radius: 6px;
            padding: 2px 8px;
            min-height: \(sz(22));
            font-size: \(fs(11));
            font-weight: 550;
        }
        button.engram-op-chip:hover {
            background-color: \(accentSoft);
            color: \(cssColor(p.accent));
        }

        /* Note Row Cards */
        .engram-notelist list {
            background-color: transparent;
            padding: 2px 8px 10px 8px;
        }
        .engram-notelist list row {
            border-radius: 8px;
            padding: 0;
            margin: 1px 0;
            background-color: transparent;
            transition: background-color 110ms ease;
        }
        .engram-notelist list row:hover {
            background-color: \(cardHoverBg);
        }
        .engram-notelist list row:selected {
            background-color: \(cardSelectedBg);
        }
        .engram-card-inner {
            padding: 9px 11px 9px 10px;
        }
        .engram-card-bar {
            min-width: 3px;
            border-radius: 999px;
            background-color: transparent;
            margin: 6px 0 6px 3px;
        }
        .engram-notelist list row:selected .engram-card-bar {
            background-color: \(cssColor(p.accent));
        }
        .engram-card-divider {
            min-height: 1px;
            background-color: \(cssAlpha(p.hairline, alpha: 0.65));
            margin: 0 12px;
        }
        .engram-notelist list row:selected .engram-card-divider,
        .engram-notelist list row:hover .engram-card-divider {
            background-color: transparent;
        }
        .engram-card-title {
            color: \(cssColor(p.heading));
            font-weight: 600;
            font-size: \(fs(13.5));
        }
        .engram-card-snippet {
            color: \(cssColor(p.dimText));
            font-size: \(fs(12.5));
        }
        .engram-card-date {
            color: \(cssAlpha(p.dimText, alpha: 0.78));
            font-size: \(fs(11));
        }
        .engram-card-pin {
            color: \(cssColor(p.accent));
        }
        .engram-card-lock {
            color: \(cssColor(p.dimText));
        }
        .engram-card-todo {
            color: \(cssColor(p.accent));
            font-size: \(fs(11));
            font-weight: 600;
        }
        .engram-card-tag {
            color: \(cssAlpha(p.dimText, alpha: 0.80));
            font-size: \(fs(10.5));
        }

        /* ===== RIGHT EDITOR PANE (Seamless, Borderless, Distraction-Free) ===== */
        .engram-editor-pane {
            background-color: \(cssColor(p.editorBg));
            color: \(cssColor(p.text));
        }
        .engram-editor-header {
            background-color: \(cssColor(p.editorBg));
            color: \(cssColor(p.dimText));
            min-height: \(sz(42));
            padding: 6px 12px 2px 12px;
        }
        .engram-format-aa {
            font-weight: 600;
            font-size: \(fs(13.5));
            color: \(cssColor(p.dimText));
        }
        .engram-fmt-grid-btn {
            border-radius: 6px;
            min-height: \(sz(28));
            min-width: \(sz(34));
            padding: 3px 8px;
            font-weight: 600;
            font-size: \(fs(12.5));
        }
        .engram-hl-dot {
            min-width: 22px;
            min-height: 22px;
            border-radius: 999px;
            padding: 0;
            border: 1px solid \(cssAlpha(p.text, alpha: 0.16));
        }
        .engram-hl-dot-yellow { background-color: #F5D95E; }
        .engram-hl-dot-green { background-color: #7ED98E; }
        .engram-hl-dot-blue { background-color: #78B9F7; }
        .engram-hl-dot-pink { background-color: #F79AC0; }
        .engram-hl-dot-violet { background-color: #C2A0F9; }

        .engram-empty-state {
            background-color: \(cssColor(p.editorBg));
            color: \(cssColor(p.dimText));
        }
        .engram-empty-title {
            color: \(cssColor(p.heading));
            font-size: \(fs(17));
            font-weight: 600;
        }
        .engram-accent-btn {
            background-color: \(cssColor(p.accent));
            color: #FFFFFF;
            border-radius: 8px;
            padding: 7px 16px;
            font-weight: 600;
        }
        .engram-info-popover {
            padding: 12px;
        }
        .engram-info-stat-val {
            font-size: \(fs(16));
            font-weight: 700;
            color: \(cssColor(p.heading));
        }
        .engram-info-stat-lbl {
            font-size: \(fs(11));
            color: \(cssColor(p.dimText));
        }
        .engram-quickopen-list row {
            border-radius: 8px;
            padding: 8px 12px;
            margin: 2px 0;
        }
        """
    }
}
