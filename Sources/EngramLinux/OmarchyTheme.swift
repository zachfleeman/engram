import Foundation
import EngramCore

/// Reads Omarchy's live system theme (`~/.local/state/omarchy/current/theme/colors.toml`
/// or legacy `~/.config/omarchy/current/theme/colors.toml`) and builds a balanced `EngramTheme`.
enum OmarchyTheme {
    struct Snapshot: Equatable {
        let theme: EngramTheme
        let displayName: String
        let generation: String
    }

    static func currentDirectory() -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        var candidates: [URL] = []
        if let xdgState = ProcessInfo.processInfo.environment["XDG_STATE_HOME"], !xdgState.isEmpty {
            candidates.append(URL(fileURLWithPath: xdgState, isDirectory: true).appendingPathComponent("omarchy/current", isDirectory: true))
        }
        candidates.append(home.appendingPathComponent(".local/state/omarchy/current", isDirectory: true))

        if let xdgConfig = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdgConfig.isEmpty {
            candidates.append(URL(fileURLWithPath: xdgConfig, isDirectory: true).appendingPathComponent("omarchy/current", isDirectory: true))
        }
        candidates.append(home.appendingPathComponent(".config/omarchy/current", isDirectory: true))

        for dir in candidates {
            let colorsURL = dir.appendingPathComponent("theme/colors.toml")
            if fm.fileExists(atPath: colorsURL.path) {
                return dir
            }
        }
        return nil
    }

    static var isAvailable: Bool {
        currentDirectory() != nil
    }

    static func currentGenerationToken() -> String? {
        guard let dir = currentDirectory() else { return nil }
        let genURL = dir.appendingPathComponent("theme.generation")
        if let raw = try? String(contentsOf: genURL, encoding: .utf8) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        let colorsURL = dir.appendingPathComponent("theme/colors.toml")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: colorsURL.path),
           let mod = attrs[.modificationDate] as? Date {
            return String(Int64(mod.timeIntervalSince1970 * 1000))
        }
        return nil
    }

    static func loadCurrent() -> Snapshot? {
        guard let dir = currentDirectory() else { return nil }
        let colorsURL = dir.appendingPathComponent("theme/colors.toml")
        guard let content = try? String(contentsOf: colorsURL, encoding: .utf8) else { return nil }

        let tokens = parseTOMLFlat(content)
        guard let bgRaw = hexOrNil(tokens["background"]),
              let fgRaw = hexOrNil(tokens["foreground"]) else {
            return nil
        }

        let nameURL = dir.appendingPathComponent("theme.name")
        let rawName = (try? String(contentsOf: nameURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Omarchy"
        let displayName = rawName
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")

        let isDark: Bool = {
            if let m = tokens["mode"]?.lowercased() {
                if m == "light" { return false }
                if m == "dark" { return true }
            }
            return relativeLuminance(bgRaw) < 0.45
        }()

        let darkBg = hexOrNil(tokens["dark_background"]) ?? (isDark ? mix(bgRaw, "#000000", 0.22) : mix(bgRaw, "#000000", 0.05))
        let darkerBg = hexOrNil(tokens["darker_background"]) ?? (isDark ? mix(darkBg, "#000000", 0.24) : mix(darkBg, "#000000", 0.05))
        let lighterBg = hexOrNil(tokens["lighter_background"]) ?? (isDark ? mix(bgRaw, "#FFFFFF", 0.06) : mix(bgRaw, "#000000", 0.04))

        let accentRaw = hexOrNil(tokens["accent"])
            ?? hexOrNil(tokens["active_tab_background"])
            ?? hexOrNil(tokens["blue"])
            ?? (isDark ? "#7AA2F7" : "#268BD2")

        // Ensure accent remains visibly crisp against editorBg
        let accent = ensureContrast(accentRaw, against: bgRaw, isDark: isDark, minDelta: 0.14)
        let selectionRaw = hexOrNil(tokens["selection"]) ?? (isDark ? mix(bgRaw, fgRaw, 0.15) : mix(bgRaw, fgRaw, 0.10))
        let mutedRaw = hexOrNil(tokens["muted"]) ?? mix(fgRaw, bgRaw, 0.45)

        // Distinct 3-pane tonal hierarchy matching Engram's depth
        let editorBg = bgRaw
        let listBg: String
        let sidebarBg: String
        if isDark {
            sidebarBg = darkerBg
            listBg = (darkBg.lowercased() == editorBg.lowercased()) ? mix(editorBg, darkerBg, 0.5) : darkBg
        } else {
            sidebarBg = darkerBg
            listBg = (darkBg.lowercased() == editorBg.lowercased()) ? mix(editorBg, darkerBg, 0.45) : darkBg
        }

        let heading: String = {
            if let bright = hexOrNil(tokens["bright_foreground"]),
               abs(relativeLuminance(bright) - relativeLuminance(bgRaw)) >= abs(relativeLuminance(fgRaw) - relativeLuminance(bgRaw)) {
                return isDark ? mix(bright, "#FFFFFF", 0.18) : mix(bright, "#000000", 0.15)
            }
            return isDark ? mix(fgRaw, "#FFFFFF", 0.22) : mix(fgRaw, "#000000", 0.18)
        }()

        // Guaranteed readable muted text & syntax delimiters across dark, light, and monochrome themes
        let dimText = isDark ? mix(fgRaw, bgRaw, 0.36) : mix(fgRaw, bgRaw, 0.34)
        let syntaxMarker = isDark ? mix(fgRaw, bgRaw, 0.56) : mix(fgRaw, bgRaw, 0.52)
        let sidebarText = fgRaw
        let sidebarDim = isDark ? mix(fgRaw, sidebarBg, 0.38) : mix(fgRaw, sidebarBg, 0.36)
        let sidebarSelection = isDark ? mix(selectionRaw, sidebarBg, 0.15) : selectionRaw

        let codeBg = isDark ? mix(darkerBg, bgRaw, 0.25) : darkBg
        let codeFg = fgRaw
        let tagBg = isDark ? mix(selectionRaw, bgRaw, 0.32) : lighterBg
        let tagFg = isDark ? mix(fgRaw, "#FFFFFF", 0.08) : fgRaw
        let quoteText = isDark ? mix(fgRaw, bgRaw, 0.24) : mix(fgRaw, bgRaw, 0.22)
        let hairline = isDark ? mix(mutedRaw, bgRaw, 0.52) : mix(mutedRaw, bgRaw, 0.45)

        let red = hexOrNil(tokens["bright_red"]) ?? hexOrNil(tokens["red"]) ?? (isDark ? "#F26363" : "#D93838")
        let green = hexOrNil(tokens["green"]) ?? hexOrNil(tokens["bright_green"]) ?? (isDark ? "#62C987" : "#2C7A4B")
        let yellow = hexOrNil(tokens["yellow"]) ?? hexOrNil(tokens["bright_yellow"]) ?? (isDark ? "#F0A45D" : "#D97706")
        let blue = hexOrNil(tokens["blue"]) ?? hexOrNil(tokens["bright_blue"]) ?? accent
        let cyan = hexOrNil(tokens["cyan"]) ?? hexOrNil(tokens["bright_cyan"]) ?? blue
        let magenta = hexOrNil(tokens["magenta"]) ?? hexOrNil(tokens["bright_magenta"]) ?? accent
        let orange = hexOrNil(tokens["orange"]) ?? yellow

        let synKeyword = ensureContrast(hexOrNil(tokens["magenta"]) ?? red, against: codeBg, isDark: isDark, minDelta: 0.16)
        let synString = ensureContrast(green, against: codeBg, isDark: isDark, minDelta: 0.16)
        let synNumber = ensureContrast(orange, against: codeBg, isDark: isDark, minDelta: 0.16)
        let synComment = isDark ? mix(fgRaw, codeBg, 0.50) : mix(fgRaw, codeBg, 0.48)
        let synType = ensureContrast(cyan, against: codeBg, isDark: isDark, minDelta: 0.16)
        let synFunction = ensureContrast(blue, against: codeBg, isDark: isDark, minDelta: 0.16)

        let link = ensureContrast(blue, against: editorBg, isDark: isDark, minDelta: 0.16)
        let danger = ensureContrast(red, against: editorBg, isDark: isDark, minDelta: 0.16)
        let warning = ensureContrast(yellow, against: editorBg, isDark: isDark, minDelta: 0.16)
        let success = ensureContrast(green, against: editorBg, isDark: isDark, minDelta: 0.16)

        let hlAlpha = isDark ? "5A" : "88"
        let hlYellow = isDark ? (stripHash(yellow) + hlAlpha) : mix(yellow, "#FFFFFF", 0.52)
        let hlGreen = isDark ? (stripHash(green) + hlAlpha) : mix(green, "#FFFFFF", 0.58)
        let hlBlue = isDark ? (stripHash(blue) + hlAlpha) : mix(blue, "#FFFFFF", 0.60)
        let hlPink = isDark ? (stripHash(red) + hlAlpha) : mix(red, "#FFFFFF", 0.62)
        let hlViolet = isDark ? (stripHash(magenta) + hlAlpha) : mix(magenta, "#FFFFFF", 0.60)

        let textSelectionBg = stripHash(accent) + (isDark ? "44" : "2E")

        let palette = EngramTheme.Palette(
            sidebarBg: sidebarBg,
            sidebarText: sidebarText,
            sidebarDim: sidebarDim,
            sidebarSelection: sidebarSelection,
            sidebarAccent: accent,
            listBg: listBg,
            editorBg: editorBg,
            text: fgRaw,
            dimText: dimText,
            syntaxMarker: syntaxMarker,
            heading: heading,
            accent: accent,
            link: link,
            codeBg: codeBg,
            codeFg: codeFg,
            tagBg: tagBg,
            tagFg: tagFg,
            quoteBar: accent,
            quoteText: quoteText,
            selectionBg: selectionRaw,
            textSelectionBg: "#\(textSelectionBg)",
            hairline: hairline,
            synKeyword: synKeyword,
            synString: synString,
            synNumber: synNumber,
            synComment: synComment,
            synType: synType,
            synFunction: synFunction,
            hlYellow: isDark ? "#\(hlYellow)" : hlYellow,
            hlGreen: isDark ? "#\(hlGreen)" : hlGreen,
            hlBlue: isDark ? "#\(hlBlue)" : hlBlue,
            hlPink: isDark ? "#\(hlPink)" : hlPink,
            hlViolet: isDark ? "#\(hlViolet)" : hlViolet,
            danger: danger,
            warning: warning,
            success: success
        )

        let theme = EngramTheme(
            id: "omarchy-\(rawName.lowercased())",
            name: "Omarchy (\(displayName))",
            isDark: isDark,
            palette: palette
        )
        let gen = currentGenerationToken() ?? rawName
        return Snapshot(theme: theme, displayName: displayName, generation: gen)
    }

    // MARK: - Minimal TOML & Color Helpers

    private static func parseTOMLFlat(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("[") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if val.hasPrefix("\"") {
                val.removeFirst()
                if let close = val.firstIndex(of: "\"") {
                    val = String(val[..<close])
                }
            } else if val.hasPrefix("'") {
                val.removeFirst()
                if let close = val.firstIndex(of: "'") {
                    val = String(val[..<close])
                }
            } else if let hash = val.firstIndex(of: "#") {
                val = val[..<hash].trimmingCharacters(in: .whitespaces)
            }
            if !key.isEmpty && !val.isEmpty {
                result[key] = val
            }
        }
        return result
    }

    private static func hexOrNil(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# \"'"))
        guard cleaned.count == 6, UInt32(cleaned, radix: 16) != nil else { return nil }
        return "#\(cleaned.lowercased())"
    }

    private static func stripHash(_ hex: String) -> String {
        String(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")).prefix(6))
    }

    private static func rgb(_ hex: String) -> (Double, Double, Double) {
        let s = stripHash(hex)
        guard let val = UInt32(s, radix: 16) else { return (0.5, 0.5, 0.5) }
        return (
            Double((val >> 16) & 0xFF) / 255.0,
            Double((val >> 8) & 0xFF) / 255.0,
            Double(val & 0xFF) / 255.0
        )
    }

    private static func formatHex(_ r: Double, _ g: Double, _ b: Double) -> String {
        let ri = UInt32(max(0, min(255, (r * 255.0).rounded())))
        let gi = UInt32(max(0, min(255, (g * 255.0).rounded())))
        let bi = UInt32(max(0, min(255, (b * 255.0).rounded())))
        return String(format: "#%02x%02x%02x", ri, gi, bi)
    }

    private static func mix(_ hexA: String, _ hexB: String, _ t: Double) -> String {
        let (r1, g1, b1) = rgb(hexA)
        let (r2, g2, b2) = rgb(hexB)
        let k = max(0.0, min(1.0, t))
        return formatHex(r1 + (r2 - r1) * k, g1 + (g2 - g1) * k, b1 + (b2 - b1) * k)
    }

    private static func relativeLuminance(_ hex: String) -> Double {
        func linear(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let (r, g, b) = rgb(hex)
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    private static func ensureContrast(_ fg: String, against bg: String, isDark: Bool, minDelta: Double) -> String {
        let lumBg = relativeLuminance(bg)
        var cur = fg
        for _ in 0..<4 {
            let lumFg = relativeLuminance(cur)
            if abs(lumFg - lumBg) >= minDelta {
                return cur
            }
            cur = isDark ? mix(cur, "#FFFFFF", 0.22) : mix(cur, "#000000", 0.22)
        }
        return cur
    }
}
