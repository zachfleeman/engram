import Foundation
import EngramCore

/// Pluggable Linux desktop theme detector supporting dynamic color engines
/// (Omarchy, Pywal, Base16/Tinted-Theming) with automatic fallback to freedesktop dark/light appearance.
enum SystemThemeProvider {
    struct Snapshot: Equatable {
        let engineName: String
        let themeName: String
        let theme: EngramTheme
        let fingerprint: String

        var subtitleDescription: String {
            if themeName.isEmpty || themeName.caseInsensitiveCompare(engineName) == .orderedSame {
                return "Using \(engineName)"
            }
            return "Using \(engineName) (\(themeName))"
        }
    }

    /// Loads the active external desktop theme engine palette if one is present on this system.
    static func loadActive() -> Snapshot? {
        if let omarchy = loadOmarchy() { return omarchy }
        if let pywal = loadPywal() { return pywal }
        if let base16 = loadBase16() { return base16 }
        return nil
    }

    /// Cheap fingerprint check used to detect live theme switches without reparsing unnecessarily.
    static func currentFingerprint() -> String? {
        if let fp = omarchyFingerprint() { return "omarchy:\(fp)" }
        if let fp = fileMtimeToken(pywalColorsURL()) { return "pywal:\(fp)" }
        if let fp = fileMtimeToken(base16SchemeURL()) { return "base16:\(fp)" }
        return nil
    }

    // MARK: - Provider 1: Omarchy

    private static func omarchyCurrentDirectory() -> URL? {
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
            if fm.fileExists(atPath: dir.appendingPathComponent("theme/colors.toml").path) {
                return dir
            }
        }
        return nil
    }

    private static func omarchyFingerprint() -> String? {
        guard let dir = omarchyCurrentDirectory() else { return nil }
        let genURL = dir.appendingPathComponent("theme.generation")
        if let raw = try? String(contentsOf: genURL, encoding: .utf8) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return fileMtimeToken(dir.appendingPathComponent("theme/colors.toml"))
    }

    private static func loadOmarchy() -> Snapshot? {
        guard let dir = omarchyCurrentDirectory() else { return nil }
        let colorsURL = dir.appendingPathComponent("theme/colors.toml")
        guard let content = try? String(contentsOf: colorsURL, encoding: .utf8) else { return nil }

        let tokens = parseTOMLFlat(content)
        guard let bg = hexOrNil(tokens["background"]),
              let fg = hexOrNil(tokens["foreground"]) else {
            return nil
        }

        let rawName = (try? String(contentsOf: dir.appendingPathComponent("theme.name"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let displayName = prettifyName(rawName)

        let modeHint: Bool? = {
            switch tokens["mode"]?.lowercased() {
            case "dark": return true
            case "light": return false
            default: return nil
            }
        }()

        let theme = buildEngramTheme(
            id: "system-omarchy-\(rawName.lowercased())",
            name: displayName.isEmpty ? "Omarchy" : "Omarchy (\(displayName))",
            background: bg,
            darkBackground: hexOrNil(tokens["dark_background"]),
            darkerBackground: hexOrNil(tokens["darker_background"]),
            lighterBackground: hexOrNil(tokens["lighter_background"]),
            foreground: fg,
            brightForeground: hexOrNil(tokens["bright_foreground"]),
            accent: hexOrNil(tokens["accent"]) ?? hexOrNil(tokens["active_tab_background"]) ?? hexOrNil(tokens["blue"]),
            selection: hexOrNil(tokens["selection"]),
            muted: hexOrNil(tokens["muted"]),
            red: hexOrNil(tokens["bright_red"]) ?? hexOrNil(tokens["red"]),
            green: hexOrNil(tokens["green"]) ?? hexOrNil(tokens["bright_green"]),
            yellow: hexOrNil(tokens["yellow"]) ?? hexOrNil(tokens["bright_yellow"]),
            orange: hexOrNil(tokens["orange"]),
            blue: hexOrNil(tokens["blue"]) ?? hexOrNil(tokens["bright_blue"]),
            cyan: hexOrNil(tokens["cyan"]) ?? hexOrNil(tokens["bright_cyan"]),
            magenta: hexOrNil(tokens["magenta"]) ?? hexOrNil(tokens["bright_magenta"]),
            isDarkHint: modeHint
        )

        let fp = omarchyFingerprint() ?? rawName
        return Snapshot(engineName: "Omarchy", themeName: displayName, theme: theme, fingerprint: "omarchy:\(fp)")
    }

    // MARK: - Provider 2: Pywal / Wallust (~/.cache/wal/colors.json)

    private static func pywalColorsURL() -> URL {
        if let xdgCache = ProcessInfo.processInfo.environment["XDG_CACHE_HOME"], !xdgCache.isEmpty {
            return URL(fileURLWithPath: xdgCache, isDirectory: true).appendingPathComponent("wal/colors.json")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/wal/colors.json")
    }

    private static func loadPywal() -> Snapshot? {
        let url = pywalColorsURL()
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let special = json["special"] as? [String: String],
              let colors = json["colors"] as? [String: String],
              let bg = hexOrNil(special["background"]),
              let fg = hexOrNil(special["foreground"]) else {
            return nil
        }

        let theme = buildEngramTheme(
            id: "system-pywal",
            name: "Pywal",
            background: bg,
            darkBackground: nil,
            darkerBackground: nil,
            lighterBackground: nil,
            foreground: fg,
            brightForeground: hexOrNil(colors["color15"]),
            accent: hexOrNil(colors["color4"]) ?? hexOrNil(colors["color1"]),
            selection: hexOrNil(colors["color8"]),
            muted: hexOrNil(colors["color8"]),
            red: hexOrNil(colors["color1"]) ?? hexOrNil(colors["color9"]),
            green: hexOrNil(colors["color2"]) ?? hexOrNil(colors["color10"]),
            yellow: hexOrNil(colors["color3"]) ?? hexOrNil(colors["color11"]),
            orange: nil,
            blue: hexOrNil(colors["color4"]) ?? hexOrNil(colors["color12"]),
            cyan: hexOrNil(colors["color6"]) ?? hexOrNil(colors["color14"]),
            magenta: hexOrNil(colors["color5"]) ?? hexOrNil(colors["color13"]),
            isDarkHint: nil
        )

        let fp = fileMtimeToken(url) ?? "pywal"
        return Snapshot(engineName: "Pywal", themeName: "", theme: theme, fingerprint: "pywal:\(fp)")
    }

    // MARK: - Provider 3: Base16 / Tinted-Theming / Stylix

    private static func base16SchemeURL() -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let xdgData = ProcessInfo.processInfo.environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".local/share", isDirectory: true)
        let candidates = [
            xdgData.appendingPathComponent("tinted-theming/tinty/current_scheme.yaml"),
            home.appendingPathComponent(".config/tinted-theming/current_scheme.yaml"),
            home.appendingPathComponent(".config/stylix/palette.json"),
        ]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return candidates[0]
    }

    private static func loadBase16() -> Snapshot? {
        let url = base16SchemeURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }

        var map: [String: String] = [:]
        var schemeName = ""
        if url.pathExtension.lowercased() == "json",
           let data = try? Data(contentsOf: url),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (k, v) in obj {
                if let s = v as? String { map[k.lowercased()] = s }
            }
            schemeName = (obj["scheme"] as? String) ?? (obj["name"] as? String) ?? ""
        } else if let text = try? String(contentsOf: url, encoding: .utf8) {
            for rawLine in text.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#"), let colon = line.firstIndex(of: ":") else { continue }
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                map[k] = v
            }
            schemeName = map["scheme"] ?? map["name"] ?? ""
        }

        guard let b00 = hexOrNil(map["base00"]),
              let b05 = hexOrNil(map["base05"]) else {
            return nil
        }

        let displayName = prettifyName(schemeName)
        let theme = buildEngramTheme(
            id: "system-base16",
            name: displayName.isEmpty ? "Base16" : displayName,
            background: b00,
            darkBackground: hexOrNil(map["base01"]),
            darkerBackground: b00,
            lighterBackground: hexOrNil(map["base02"]),
            foreground: b05,
            brightForeground: hexOrNil(map["base06"]) ?? hexOrNil(map["base07"]),
            accent: hexOrNil(map["base0d"]) ?? hexOrNil(map["base0e"]),
            selection: hexOrNil(map["base02"]),
            muted: hexOrNil(map["base03"]),
            red: hexOrNil(map["base08"]),
            green: hexOrNil(map["base0b"]),
            yellow: hexOrNil(map["base0a"]),
            orange: hexOrNil(map["base09"]),
            blue: hexOrNil(map["base0d"]),
            cyan: hexOrNil(map["base0c"]),
            magenta: hexOrNil(map["base0e"]),
            isDarkHint: nil
        )

        let fp = fileMtimeToken(url) ?? "base16"
        return Snapshot(engineName: "Base16", themeName: displayName, theme: theme, fingerprint: "base16:\(fp)")
    }

    // MARK: - Shared Perceptual Palette Builder

    private static func buildEngramTheme(
        id: String,
        name: String,
        background bgRaw: String,
        darkBackground: String?,
        darkerBackground: String?,
        lighterBackground: String?,
        foreground fgRaw: String,
        brightForeground: String?,
        accent accentOpt: String?,
        selection selectionOpt: String?,
        muted mutedOpt: String?,
        red redOpt: String?,
        green greenOpt: String?,
        yellow yellowOpt: String?,
        orange orangeOpt: String?,
        blue blueOpt: String?,
        cyan cyanOpt: String?,
        magenta magentaOpt: String?,
        isDarkHint: Bool?
    ) -> EngramTheme {
        let isDark = isDarkHint ?? (relativeLuminance(bgRaw) < 0.45)

        let darkBg = darkBackground ?? (isDark ? mix(bgRaw, "#000000", 0.22) : mix(bgRaw, "#000000", 0.05))
        let darkerBg = darkerBackground ?? (isDark ? mix(darkBg, "#000000", 0.24) : mix(darkBg, "#000000", 0.05))
        let lighterBg = lighterBackground ?? (isDark ? mix(bgRaw, "#FFFFFF", 0.06) : mix(bgRaw, "#000000", 0.04))

        let accentRaw = accentOpt ?? blueOpt ?? (isDark ? "#7AA2F7" : "#268BD2")
        let accent = ensureContrast(accentRaw, against: bgRaw, isDark: isDark, minDelta: 0.14)
        let selectionRaw = selectionOpt ?? (isDark ? mix(bgRaw, fgRaw, 0.15) : mix(bgRaw, fgRaw, 0.10))
        let mutedRaw = mutedOpt ?? mix(fgRaw, bgRaw, 0.45)

        let editorBg = bgRaw
        let sidebarBg = darkerBg
        let listBg = (darkBg.lowercased() == editorBg.lowercased()) ? mix(editorBg, darkerBg, 0.48) : darkBg

        let heading: String = {
            if let bright = brightForeground,
               abs(relativeLuminance(bright) - relativeLuminance(bgRaw)) >= abs(relativeLuminance(fgRaw) - relativeLuminance(bgRaw)) {
                return isDark ? mix(bright, "#FFFFFF", 0.18) : mix(bright, "#000000", 0.15)
            }
            return isDark ? mix(fgRaw, "#FFFFFF", 0.22) : mix(fgRaw, "#000000", 0.18)
        }()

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

        let red = redOpt ?? (isDark ? "#F26363" : "#D93838")
        let green = greenOpt ?? (isDark ? "#62C987" : "#2C7A4B")
        let yellow = yellowOpt ?? (isDark ? "#F0A45D" : "#D97706")
        let blue = blueOpt ?? accent
        let cyan = cyanOpt ?? blue
        let magenta = magentaOpt ?? accent
        let orange = orangeOpt ?? yellow

        let synKeyword = ensureContrast(magentaOpt ?? red, against: codeBg, isDark: isDark, minDelta: 0.16)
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
        let hlYellow = isDark ? "#\(stripHash(yellow))\(hlAlpha)" : mix(yellow, "#FFFFFF", 0.52)
        let hlGreen = isDark ? "#\(stripHash(green))\(hlAlpha)" : mix(green, "#FFFFFF", 0.58)
        let hlBlue = isDark ? "#\(stripHash(blue))\(hlAlpha)" : mix(blue, "#FFFFFF", 0.60)
        let hlPink = isDark ? "#\(stripHash(red))\(hlAlpha)" : mix(red, "#FFFFFF", 0.62)
        let hlViolet = isDark ? "#\(stripHash(magenta))\(hlAlpha)" : mix(magenta, "#FFFFFF", 0.60)

        let textSelectionBg = "#\(stripHash(accent))\(isDark ? "44" : "2E")"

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
            textSelectionBg: textSelectionBg,
            hairline: hairline,
            synKeyword: synKeyword,
            synString: synString,
            synNumber: synNumber,
            synComment: synComment,
            synType: synType,
            synFunction: synFunction,
            hlYellow: hlYellow,
            hlGreen: hlGreen,
            hlBlue: hlBlue,
            hlPink: hlPink,
            hlViolet: hlViolet,
            danger: danger,
            warning: warning,
            success: success
        )

        return EngramTheme(id: id, name: name, isDark: isDark, palette: palette)
    }

    // MARK: - Utilities

    private static func fileMtimeToken(_ url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mod = attrs[.modificationDate] as? Date else { return nil }
        return String(Int64(mod.timeIntervalSince1970 * 1000))
    }

    private static func prettifyName(_ raw: String) -> String {
        raw.replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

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
                if let close = val.firstIndex(of: "\"") { val = String(val[..<close]) }
            } else if val.hasPrefix("'") {
                val.removeFirst()
                if let close = val.firstIndex(of: "'") { val = String(val[..<close]) }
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
            if abs(lumFg - lumBg) >= minDelta { return cur }
            cur = isDark ? mix(cur, "#FFFFFF", 0.22) : mix(cur, "#000000", 0.22)
        }
        return cur
    }
}
