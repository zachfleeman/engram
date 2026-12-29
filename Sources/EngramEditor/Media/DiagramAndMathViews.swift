import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import EngramCore

/// Pure-Swift, zero-network LaTeX Math & Mermaid Diagram parser + crisp Retina vector renderers
/// adapting automatically to the active `EngramTheme`.
public enum MathPrettyFormatter {
    private static let symbols: [(String, String)] = [
        ("\\mathbb{R}", "ℝ"), ("\\mathbb{N}", "ℕ"), ("\\mathbb{Z}", "ℤ"), ("\\mathbb{Q}", "ℚ"), ("\\mathbb{C}", "ℂ"),
        ("\\rightarrow", "→"), ("\\leftarrow", "←"), ("\\Rightarrow", "⇒"), ("\\Leftarrow", "⇐"), ("\\subseteq", "⊆"),
        ("\\epsilon", "ε"), ("\\partial", "∂"), ("\\approx", "≈"), ("\\propto", "∝"), ("\\subset", "⊂"),
        ("\\emptyset", "∅"), ("\\forall", "∀"), ("\\exists", "∃"), ("\\lambda", "λ"),
        ("\\infty", "∞"), ("\\alpha", "α"), ("\\gamma", "γ"), ("\\delta", "δ"), ("\\theta", "θ"),
        ("\\sigma", "σ"), ("\\omega", "ω"), ("\\Delta", "Δ"), ("\\Sigma", "Σ"), ("\\Omega", "Ω"),
        ("\\Gamma", "Γ"), ("\\nabla", "∇"), ("\\times", "×"), ("\\equiv", "≡"), ("\\notin", "∉"),
        ("\\ldots", "…"), ("\\cdots", "⋯"), ("\\beta", "β"), ("\\cdot", "·"), ("\\prod", "∏"),
        ("\\quad", "  "), ("\\sqrt", "√"), ("\\leq", "≤"), ("\\geq", "≥"), ("\\neq", "≠"),
        ("\\sim", "∼"), ("\\iff", "⇔"), ("\\cup", "∪"), ("\\cap", "∩"), ("\\int", "∫"),
        ("\\sum", "∑"), ("\\div", "÷"), ("\\tau", "τ"), ("\\phi", "φ"), ("\\lim", "lim"),
        ("\\mu", "μ"), ("\\pi", "π"), ("\\Pi", "Π"), ("\\pm", "±"), ("\\mp", "∓"),
        ("\\le", "≤"), ("\\ge", "≥"), ("\\ne", "≠"), ("\\to", "→"), ("\\in", "∈"),
        ("\\,", " "), ("\\;", " "), ("\\!", "")
    ].sorted { $0.0.count > $1.0.count }

    private static let superMap: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾",
        "a": "ᵃ", "b": "ᵇ", "c": "ᶜ", "d": "ᵈ", "e": "ᵉ", "f": "ᶠ", "g": "ᵍ", "h": "ʰ",
        "i": "ⁱ", "j": "ʲ", "k": "ᵏ", "l": "ˡ", "m": "ᵐ", "n": "ⁿ", "o": "ᵒ", "p": "ᵖ",
        "r": "ʳ", "s": "ˢ", "t": "ᵗ", "u": "ᵘ", "v": "ᵛ", "w": "ʷ", "x": "ˣ", "y": "ʸ", "z": "ᶻ"
    ]

    private static let subMap: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎",
        "a": "ₐ", "e": "ₑ", "h": "ₕ", "i": "ᵢ", "j": "ⱼ", "k": "ₖ", "l": "ₗ", "m": "ₘ",
        "n": "ₙ", "o": "ₒ", "p": "ₚ", "r": "ᵣ", "s": "ₛ", "t": "ₜ", "u": "ᵤ", "v": "ᵥ", "x": "ₓ"
    ]

    public static func format(_ latex: String) -> String {
        var s = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }

        // 1. \begin{aligned}...\end{aligned} (also align / align*)
        if let aligned = extractEnvironment(s, names: ["aligned", "align", "align*"]) {
            let rows = aligned
                .components(separatedBy: "\\\\")
                .map { row -> String in
                    let cleaned = row
                        .replacingOccurrences(of: "&=", with: " = ")
                        .replacingOccurrences(of: "& =", with: " = ")
                        .replacingOccurrences(of: "&", with: " ")
                    return formatInline(cleaned)
                }
                .filter { !$0.isEmpty }
            return rows.joined(separator: "\n")
        }

        // 2. Replace matrix environments (\begin{pmatrix}, \begin{bmatrix}) inline or standalone
        s = replaceMatrices(in: s)

        // If matrices produced multiline text, format any surrounding pieces while preserving newlines
        if s.contains("\n") {
            return s
                .components(separatedBy: "\n")
                .map { line in
                    if line.contains("⎛") || line.contains("⎜") || line.contains("⎝")
                        || line.contains("⎡") || line.contains("⎢") || line.contains("⎣") {
                        return line
                    }
                    return formatInline(line)
                }
                .joined(separator: "\n")
        }

        return formatInline(s)
    }

    private static func formatInline(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)

        // Protect \text{...} / \mathrm{...} spans so their content stays readable
        var protectedTexts: [String] = []
        s = replaceCommandWithOneArg(in: s, command: "\\text") { inner in
            let token = "\u{E000}\(protectedTexts.count)\u{E001}"
            protectedTexts.append(inner)
            return token
        }
        s = replaceCommandWithOneArg(in: s, command: "\\mathrm") { inner in
            let token = "\u{E000}\(protectedTexts.count)\u{E001}"
            protectedTexts.append(inner)
            return token
        }

        // Combining accents: \vec, \hat, \bar (braced or single-character unbraced)
        s = replaceAccent(in: s, command: "\\vec", combining: "\u{20D7}")
        s = replaceAccent(in: s, command: "\\hat", combining: "\u{0302}")
        s = replaceAccent(in: s, command: "\\bar", combining: "\u{0304}")

        // \frac{num}{den} with balanced braces
        s = replaceFractions(in: s)

        // \sqrt[n]{body} and \sqrt{body} with balanced braces
        s = replaceSquareRoots(in: s)

        // \lim_{...}
        s = replaceLimits(in: s)

        // \sum_{a}^{b} and \int_{a}^{b} (both _{}^{} and ^{}_{} orders)
        s = replaceBoundedOperator(in: s, command: "\\sum", symbol: "∑")
        s = replaceBoundedOperator(in: s, command: "\\int", symbol: "∫")

        // Standard LaTeX symbol commands
        for (cmd, sym) in symbols {
            s = s.replacingOccurrences(of: cmd, with: sym)
        }

        // Superscripts ^{...} or ^x and Subscripts _{...} or _x
        s = replaceScript(s, marker: "^", map: superMap)
        s = replaceScript(s, marker: "_", map: subMap)

        // Remove residual braces
        s = s.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")

        // Restore protected \text{...} segments verbatim
        for (idx, text) in protectedTexts.enumerated() {
            s = s.replacingOccurrences(of: "\u{E000}\(idx)\u{E001}", with: text)
        }

        return s.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Structured LaTeX Helpers

    private static func extractEnvironment(_ input: String, names: [String]) -> String? {
        for name in names {
            let beginTag = "\\begin{\(name)}"
            let endTag = "\\end{\(name)}"
            if let start = input.range(of: beginTag),
               let end = input.range(of: endTag),
               start.upperBound <= end.lowerBound {
                return String(input[start.upperBound..<end.lowerBound])
            }
        }
        return nil
    }

    private static func replaceMatrices(in input: String) -> String {
        var s = input
        let configs: [(env: String, openSingle: String, closeSingle: String, topL: String, midL: String, botL: String, topR: String, midR: String, botR: String)] = [
            ("pmatrix", "(", ")", "⎛", "⎜", "⎝", "⎞", "⎟", "⎠"),
            ("bmatrix", "[", "]", "⎡", "⎢", "⎣", "⎤", "⎥", "⎦")
        ]

        for cfg in configs {
            let beginTag = "\\begin{\(cfg.env)}"
            let endTag = "\\end{\(cfg.env)}"
            while let start = s.range(of: beginTag),
                  let end = s.range(of: endTag),
                  start.upperBound <= end.lowerBound {
                let body = String(s[start.upperBound..<end.lowerBound])
                let rows = body
                    .components(separatedBy: "\\\\")
                    .map { row in
                        row.components(separatedBy: "&").map { formatInline($0) }
                    }
                    .filter { !($0.count == 1 && $0[0].isEmpty) }

                let colCount = rows.map(\.count).max() ?? 0
                var colWidths = Array(repeating: 0, count: colCount)
                for row in rows {
                    for (c, cell) in row.enumerated() {
                        colWidths[c] = max(colWidths[c], cell.count)
                    }
                }

                let renderedRows: [String] = rows.enumerated().map { rIdx, row in
                    let paddedCells = (0..<colCount).map { c -> String in
                        let val = c < row.count ? row[c] : ""
                        let pad = max(0, colWidths[c] - val.count)
                        return String(repeating: " ", count: pad) + val
                    }
                    let joined = paddedCells.joined(separator: "  ")
                    if rows.count == 1 {
                        return "\(cfg.openSingle) \(joined) \(cfg.closeSingle)"
                    } else if rIdx == 0 {
                        return "\(cfg.topL) \(joined) \(cfg.topR)"
                    } else if rIdx == rows.count - 1 {
                        return "\(cfg.botL) \(joined) \(cfg.botR)"
                    } else {
                        return "\(cfg.midL) \(joined) \(cfg.midR)"
                    }
                }

                s.replaceSubrange(start.lowerBound..<end.upperBound, with: renderedRows.joined(separator: "\n"))
            }
        }
        return s
    }

    private static func replaceFractions(in input: String) -> String {
        var s = input
        while let cmdRange = s.range(of: "\\frac") {
            let afterCmd = skipSpaces(in: s, from: cmdRange.upperBound)
            guard let (num, afterNum) = extractBracedGroup(in: s, at: afterCmd) else { break }
            let afterSpace = skipSpaces(in: s, from: afterNum)
            guard let (den, afterDen) = extractBracedGroup(in: s, at: afterSpace) else { break }
            let formattedNum = formatInline(num)
            let formattedDen = formatInline(den)
            s.replaceSubrange(cmdRange.lowerBound..<afterDen, with: "(\(formattedNum) / \(formattedDen))")
        }
        return s
    }

    private static func replaceSquareRoots(in input: String) -> String {
        var s = input
        var searchStart = s.startIndex
        while let cmdRange = s.range(of: "\\sqrt", range: searchStart..<s.endIndex) {
            var cursor = skipSpaces(in: s, from: cmdRange.upperBound)
            var rootPrefix = "√"
            if cursor < s.endIndex, s[cursor] == "[",
               let closeBracket = s[cursor...].firstIndex(of: "]") {
                let degree = String(s[s.index(after: cursor)..<closeBracket]).trimmingCharacters(in: .whitespaces)
                if degree == "3" {
                    rootPrefix = "∛"
                } else if degree == "4" {
                    rootPrefix = "∜"
                } else {
                    rootPrefix = mapScriptChars(degree, map: superMap) + "√"
                }
                cursor = skipSpaces(in: s, from: s.index(after: closeBracket))
            }

            if let (body, afterBody) = extractBracedGroup(in: s, at: cursor) {
                let formatted = formatInline(body)
                let wrapped = formatted.count <= 1 ? "\(rootPrefix)\(formatted)" : "\(rootPrefix)(\(formatted))"
                s.replaceSubrange(cmdRange.lowerBound..<afterBody, with: wrapped)
                searchStart = s.index(cmdRange.lowerBound, offsetBy: wrapped.count, limitedBy: s.endIndex) ?? s.endIndex
            } else {
                searchStart = cmdRange.upperBound
            }
        }
        return s
    }

    private static func replaceLimits(in input: String) -> String {
        var s = input
        var searchStart = s.startIndex
        while let cmdRange = s.range(of: "\\lim", range: searchStart..<s.endIndex) {
            let afterCmd = skipSpaces(in: s, from: cmdRange.upperBound)
            if afterCmd < s.endIndex, s[afterCmd] == "_" {
                let subStart = s.index(after: afterCmd)
                if let (group, afterGroup) = extractBracedGroup(in: s, at: subStart) {
                    let formattedBody = formatInline(group)
                    let subText = mapScriptChars(formattedBody, map: subMap)
                    let replacement = "lim(\(subText))"
                    s.replaceSubrange(cmdRange.lowerBound..<afterGroup, with: replacement)
                    searchStart = s.index(cmdRange.lowerBound, offsetBy: replacement.count, limitedBy: s.endIndex) ?? s.endIndex
                    continue
                }
            }
            searchStart = cmdRange.upperBound
        }
        return s
    }

    private static func replaceBoundedOperator(in input: String, command: String, symbol: String) -> String {
        var s = input
        var searchStart = s.startIndex
        while let cmdRange = s.range(of: command, range: searchStart..<s.endIndex) {
            var cursor = skipSpaces(in: s, from: cmdRange.upperBound)
            var lower: String? = nil
            var upper: String? = nil

            for _ in 0..<2 {
                if cursor < s.endIndex, s[cursor] == "_" {
                    let next = s.index(after: cursor)
                    if let (grp, after) = extractBracedGroup(in: s, at: next) {
                        lower = formatInline(grp)
                        cursor = skipSpaces(in: s, from: after)
                    } else if next < s.endIndex {
                        lower = String(s[next])
                        cursor = skipSpaces(in: s, from: s.index(after: next))
                    }
                } else if cursor < s.endIndex, s[cursor] == "^" {
                    let next = s.index(after: cursor)
                    if let (grp, after) = extractBracedGroup(in: s, at: next) {
                        upper = formatInline(grp)
                        cursor = skipSpaces(in: s, from: after)
                    } else if next < s.endIndex {
                        upper = String(s[next])
                        cursor = skipSpaces(in: s, from: s.index(after: next))
                    }
                }
            }

            if lower != nil || upper != nil {
                var rendered = symbol
                if let lower {
                    rendered += mapScriptChars(lower, map: subMap)
                }
                if let upper {
                    rendered += mapScriptChars(upper, map: superMap)
                }
                s.replaceSubrange(cmdRange.lowerBound..<cursor, with: rendered)
                searchStart = s.index(cmdRange.lowerBound, offsetBy: rendered.count, limitedBy: s.endIndex) ?? s.endIndex
            } else {
                searchStart = cmdRange.upperBound
            }
        }
        return s
    }

    private static func replaceAccent(in input: String, command: String, combining: String) -> String {
        var s = input
        var searchStart = s.startIndex
        while let cmdRange = s.range(of: command, range: searchStart..<s.endIndex) {
            let afterCmd = skipSpaces(in: s, from: cmdRange.upperBound)
            if let (inner, afterGroup) = extractBracedGroup(in: s, at: afterCmd) {
                let target = formatInline(inner).trimmingCharacters(in: .whitespaces)
                let accented = target.isEmpty ? "" : "\(target)\(combining)"
                s.replaceSubrange(cmdRange.lowerBound..<afterGroup, with: accented)
                searchStart = s.index(cmdRange.lowerBound, offsetBy: accented.count, limitedBy: s.endIndex) ?? s.endIndex
            } else if afterCmd < s.endIndex, s[afterCmd].isLetter || s[afterCmd].isNumber {
                let accented = "\(s[afterCmd])\(combining)"
                s.replaceSubrange(cmdRange.lowerBound..<s.index(after: afterCmd), with: accented)
                searchStart = s.index(cmdRange.lowerBound, offsetBy: accented.count, limitedBy: s.endIndex) ?? s.endIndex
            } else {
                searchStart = cmdRange.upperBound
            }
        }
        return s
    }

    private static func replaceCommandWithOneArg(
        in input: String,
        command: String,
        transform: (String) -> String
    ) -> String {
        var s = input
        var searchStart = s.startIndex
        while let cmdRange = s.range(of: command, range: searchStart..<s.endIndex) {
            let afterCmd = skipSpaces(in: s, from: cmdRange.upperBound)
            if let (inner, afterGroup) = extractBracedGroup(in: s, at: afterCmd) {
                let replacement = transform(inner)
                s.replaceSubrange(cmdRange.lowerBound..<afterGroup, with: replacement)
                searchStart = s.index(cmdRange.lowerBound, offsetBy: replacement.count, limitedBy: s.endIndex) ?? s.endIndex
            } else {
                searchStart = cmdRange.upperBound
            }
        }
        return s
    }

    private static func extractBracedGroup(in s: String, at index: String.Index) -> (content: String, nextIndex: String.Index)? {
        guard index < s.endIndex, s[index] == "{" else { return nil }
        var depth = 0
        var i = index
        let contentStart = s.index(after: index)
        while i < s.endIndex {
            if s[i] == "{" {
                depth += 1
            } else if s[i] == "}" {
                depth -= 1
                if depth == 0 {
                    return (String(s[contentStart..<i]), s.index(after: i))
                }
            }
            i = s.index(after: i)
        }
        return nil
    }

    private static func skipSpaces(in s: String, from index: String.Index) -> String.Index {
        var i = index
        while i < s.endIndex && (s[i] == " " || s[i] == "\t") {
            i = s.index(after: i)
        }
        return i
    }

    private static func mapScriptChars(_ text: String, map: [Character: Character]) -> String {
        String(text.map { map[$0] ?? $0 })
    }

    private static func replaceScript(_ input: String, marker: Character, map: [Character: Character]) -> String {
        var out = ""
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            if chars[i] == marker && i + 1 < chars.count {
                if chars[i + 1] == "{" {
                    var j = i + 2
                    var depth = 1
                    var group = ""
                    while j < chars.count && depth > 0 {
                        if chars[j] == "{" {
                            depth += 1
                            group.append(chars[j])
                        } else if chars[j] == "}" {
                            depth -= 1
                            if depth > 0 { group.append(chars[j]) }
                        } else {
                            group.append(chars[j])
                        }
                        j += 1
                    }
                    let mapped = group.map { map[$0] ?? $0 }
                    out.append(contentsOf: mapped)
                    i = min(chars.count, j)
                    continue
                } else if let mapped = map[chars[i + 1]] {
                    out.append(mapped)
                    i += 2
                    continue
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }
}

@MainActor
public struct InlineMathCardView: View {
    public let source: String
    public let theme: EngramTheme

    public init(source: String, theme: EngramTheme = .graphite) {
        self.source = source
        self.theme = theme
    }

    public var body: some View {
        let formatted = MathPrettyFormatter.format(source)
        let isMatrix = formatted.contains("⎛") || formatted.contains("⎡")
        VStack(spacing: 4) {
            Text(formatted)
                .font(isMatrix ? .system(size: 16, design: .monospaced) : .custom("SourceSerif4-It", size: 20))
                .foregroundStyle(Color(engramHex: theme.palette.heading))
                .multilineTextAlignment(isMatrix ? .leading : .center)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(engramHex: theme.palette.codeBg)))
    }
}

// MARK: - Pure-Swift Offline Mermaid Parser & Vector Renderer

public enum MermaidDiagram: Sendable, Equatable {
    public struct FlowNode: Sendable, Equatable, Hashable {
        public enum Shape: Sendable, Equatable, Hashable { case rect, rounded, diamond, circle }
        public var id: String
        public var label: String
        public var shape: Shape

        public init(id: String, label: String, shape: Shape) {
            self.id = id
            self.label = label
            self.shape = shape
        }
    }

    public struct FlowEdge: Sendable, Equatable {
        public var from: String
        public var to: String
        public var label: String?

        public init(from: String, to: String, label: String? = nil) {
            self.from = from
            self.to = to
            self.label = label
        }
    }

    public struct SequenceMessage: Sendable, Equatable {
        public var from: String
        public var to: String
        public var text: String
        public var dashed: Bool

        public init(from: String, to: String, text: String, dashed: Bool) {
            self.from = from
            self.to = to
            self.text = text
            self.dashed = dashed
        }
    }

    public struct PieSlice: Sendable, Equatable {
        public var label: String
        public var value: Double

        public init(label: String, value: Double) {
            self.label = label
            self.value = value
        }
    }

    public struct StateTransition: Sendable, Equatable {
        public var from: String
        public var to: String
        public var label: String?

        public init(from: String, to: String, label: String? = nil) {
            self.from = from
            self.to = to
            self.label = label
        }
    }

    public struct ERRelation: Sendable, Equatable {
        public var from: String
        public var to: String
        public var label: String
        public var cardinality: String?

        public init(from: String, to: String, label: String, cardinality: String? = nil) {
            self.from = from
            self.to = to
            self.label = label
            self.cardinality = cardinality
        }
    }

    public struct GanttTask: Sendable, Equatable {
        public var name: String
        public var start: Double
        public var duration: Double

        public init(name: String, start: Double, duration: Double) {
            self.name = name
            self.start = start
            self.duration = duration
        }
    }

    case flowchart(horizontal: Bool, nodes: [FlowNode], edges: [FlowEdge])
    case sequence(participants: [String], messages: [SequenceMessage])
    case pie(title: String?, slices: [PieSlice])
    case state(states: [String], transitions: [StateTransition])
    case er(entities: [String], relations: [ERRelation])
    case gantt(title: String?, tasks: [GanttTask])
    case raw(String)

    public static func parse(_ source: String) -> MermaidDiagram {
        let lines = source
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") }
        guard let header = lines.first?.lowercased() else { return .raw(source) }

        if header.hasPrefix("graph") || header.hasPrefix("flowchart") {
            let horizontal = header.contains("lr") || header.contains("rl")
            var nodeOrder: [String] = []
            var nodeMap: [String: FlowNode] = [:]
            var edges: [FlowEdge] = []

            func ensureNode(_ raw: String) -> String {
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                if let lb = trimmed.firstIndex(of: "["), let rb = trimmed.lastIndex(of: "]"), lb < rb {
                    let id = String(trimmed[..<lb]).trimmingCharacters(in: .whitespaces)
                    let label = String(trimmed[trimmed.index(after: lb)..<rb])
                    if nodeMap[id] == nil { nodeOrder.append(id) }
                    nodeMap[id] = FlowNode(id: id, label: label, shape: .rect)
                    return id
                }
                if let lp = trimmed.firstIndex(of: "("), let rp = trimmed.lastIndex(of: ")"), lp < rp {
                    let id = String(trimmed[..<lp]).trimmingCharacters(in: .whitespaces)
                    let inner = String(trimmed[trimmed.index(after: lp)..<rp])
                    let isCircle = inner.hasPrefix("(") && inner.hasSuffix(")")
                    let label = isCircle ? String(inner.dropFirst().dropLast()) : inner
                    if nodeMap[id] == nil { nodeOrder.append(id) }
                    nodeMap[id] = FlowNode(id: id, label: label, shape: isCircle ? .circle : .rounded)
                    return id
                }
                if let lc = trimmed.firstIndex(of: "{"), let rc = trimmed.lastIndex(of: "}"), lc < rc {
                    let id = String(trimmed[..<lc]).trimmingCharacters(in: .whitespaces)
                    let label = String(trimmed[trimmed.index(after: lc)..<rc])
                    if nodeMap[id] == nil { nodeOrder.append(id) }
                    nodeMap[id] = FlowNode(id: id, label: label, shape: .diamond)
                    return id
                }
                let id = trimmed
                if nodeMap[id] == nil {
                    nodeOrder.append(id)
                    nodeMap[id] = FlowNode(id: id, label: id, shape: .rounded)
                }
                return id
            }

            for line in lines.dropFirst() {
                for arrow in ["-->", "---", "-.->", "==>"] {
                    if let range = line.range(of: arrow) {
                        let left = String(line[..<range.lowerBound])
                        var right = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                        var label: String? = nil
                        if right.hasPrefix("|"), let secondPipe = right.dropFirst().firstIndex(of: "|") {
                            label = String(right[right.index(after: right.startIndex)..<secondPipe])
                            right = String(right[right.index(after: secondPipe)...]).trimmingCharacters(in: .whitespaces)
                        }
                        let fromID = ensureNode(left)
                        let toID = ensureNode(right)
                        edges.append(FlowEdge(from: fromID, to: toID, label: label))
                        break
                    }
                }
            }
            let orderedNodes = nodeOrder.compactMap { nodeMap[$0] }
            if !orderedNodes.isEmpty {
                return .flowchart(horizontal: horizontal, nodes: orderedNodes, edges: edges)
            }
        }

        if header.hasPrefix("sequencediagram") {
            var participants: [String] = []
            var messages: [SequenceMessage] = []
            func addP(_ name: String) {
                if !participants.contains(name) { participants.append(name) }
            }
            for line in lines.dropFirst() {
                if line.lowercased().hasPrefix("participant ") {
                    addP(String(line.dropFirst(12)).trimmingCharacters(in: .whitespaces))
                    continue
                }
                for (arrow, dashed) in [("-->>", true), ("->>", false), ("-->", true), ("->", false)] {
                    if let r = line.range(of: arrow) {
                        let from = String(line[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                        let rhs = String(line[r.upperBound...])
                        let parts = rhs.split(separator: ":", maxSplits: 1)
                        let to = String(parts[0]).trimmingCharacters(in: .whitespaces)
                        let msg = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
                        addP(from)
                        addP(to)
                        messages.append(SequenceMessage(from: from, to: to, text: msg, dashed: dashed))
                        break
                    }
                }
            }
            if !participants.isEmpty {
                return .sequence(participants: participants, messages: messages)
            }
        }

        if header.hasPrefix("pie") {
            var title: String? = nil
            var slices: [PieSlice] = []
            for line in lines.dropFirst() {
                if line.lowercased().hasPrefix("title ") {
                    title = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                } else if let colon = line.lastIndex(of: ":") {
                    let lbl = String(line[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                    let valStr = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if let val = Double(valStr), val > 0 {
                        slices.append(PieSlice(label: lbl, value: val))
                    }
                }
            }
            if !slices.isEmpty {
                return .pie(title: title, slices: slices)
            }
        }

        if header.hasPrefix("statediagram") {
            return parseStateDiagram(lines: Array(lines.dropFirst()), raw: source)
        }

        if header.hasPrefix("erdiagram") {
            return parseERDiagram(lines: Array(lines.dropFirst()), raw: source)
        }

        if header.hasPrefix("gantt") {
            return parseGantt(lines: Array(lines.dropFirst()), raw: source)
        }

        return .raw(source)
    }

    // MARK: - State, ER & Gantt Parsers

    private static func parseStateDiagram(lines: [String], raw: String) -> MermaidDiagram {
        var states: [String] = []
        var transitions: [StateTransition] = []

        func addState(_ name: String) {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed != "[*]" else { return }
            if !states.contains(trimmed) {
                states.append(trimmed)
            }
        }

        for line in lines {
            if line.hasPrefix("direction ") || line.hasPrefix("note ") || line == "{" || line == "}" {
                continue
            }
            if let arrowRange = line.range(of: "-->") ?? line.range(of: "->") {
                let from = String(line[..<arrowRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let rhs = String(line[arrowRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                let to: String
                let label: String?
                if let colon = rhs.firstIndex(of: ":") {
                    to = String(rhs[..<colon]).trimmingCharacters(in: .whitespaces)
                    let lbl = String(rhs[rhs.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    label = lbl.isEmpty ? nil : lbl
                } else {
                    to = rhs
                    label = nil
                }
                addState(from)
                addState(to)
                transitions.append(StateTransition(from: from, to: to, label: label))
            } else if line.lowercased().hasPrefix("state ") {
                let rest = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                if let asRange = rest.range(of: " as ", options: .caseInsensitive) {
                    addState(String(rest[asRange.upperBound...]))
                } else {
                    addState(rest.trimmingCharacters(in: CharacterSet(charactersIn: "\" {")))
                }
            } else if let colon = line.firstIndex(of: ":") {
                addState(String(line[..<colon]))
            }
        }

        if states.isEmpty && transitions.isEmpty {
            return .raw(raw)
        }
        return .state(states: states, transitions: transitions)
    }

    private static func parseERDiagram(lines: [String], raw: String) -> MermaidDiagram {
        var entities: [String] = []
        var relations: [ERRelation] = []
        var insideAttributeBlock = false

        func addEntity(_ name: String) {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            if !entities.contains(trimmed) {
                entities.append(trimmed)
            }
        }

        let relationRegex = try? NSRegularExpression(
            pattern: #"^([A-Za-z0-9_-]+)\s+([|o\}\{]+(?:--|\.\.)[|o\}\{]+)\s+([A-Za-z0-9_-]+)\s*(?::\s*(.+))?$"#
        )

        for line in lines {
            if insideAttributeBlock {
                if line.contains("}") { insideAttributeBlock = false }
                continue
            }
            if line.hasSuffix("{") {
                let entityName = String(line.dropLast()).trimmingCharacters(in: .whitespaces)
                addEntity(entityName)
                insideAttributeBlock = true
                continue
            }
            if let regex = relationRegex {
                let ns = line as NSString
                if let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                    let from = ns.substring(with: match.range(at: 1))
                    let card = ns.substring(with: match.range(at: 2))
                    let to = ns.substring(with: match.range(at: 3))
                    let rawLabel = match.range(at: 4).location != NSNotFound
                        ? ns.substring(with: match.range(at: 4))
                        : ""
                    let label = rawLabel.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                    addEntity(from)
                    addEntity(to)
                    relations.append(ERRelation(from: from, to: to, label: label, cardinality: card))
                }
            }
        }

        if entities.isEmpty && relations.isEmpty {
            return .raw(raw)
        }
        return .er(entities: entities, relations: relations)
    }

    private static func parseGantt(lines: [String], raw: String) -> MermaidDiagram {
        var title: String? = nil
        var rawTasks: [(id: String?, name: String, startSpec: String?, durationSpec: String?)] = []

        for line in lines {
            let lower = line.lowercased()
            if lower.hasPrefix("title ") {
                title = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                continue
            }
            if lower.hasPrefix("dateformat") || lower.hasPrefix("axisformat")
                || lower.hasPrefix("excludes") || lower.hasPrefix("section ")
                || lower.hasPrefix("todaymarker") || lower.hasPrefix("tickinterval") {
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            let meta = String(line[line.index(after: colon)...])
                .components(separatedBy: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            let statusTokens: Set<String> = ["done", "active", "crit", "milestone"]
            let filtered = meta.filter { !statusTokens.contains($0.lowercased()) }

            var taskID: String? = nil
            var startSpec: String? = nil
            var durationSpec: String? = nil

            switch filtered.count {
            case 0:
                break
            case 1:
                durationSpec = filtered[0]
            case 2:
                if isStartToken(filtered[0]) {
                    startSpec = filtered[0]
                    durationSpec = filtered[1]
                } else {
                    taskID = filtered[0]
                    durationSpec = filtered[1]
                }
            default:
                taskID = filtered[0]
                startSpec = filtered[1]
                durationSpec = filtered[2]
            }

            rawTasks.append((id: taskID, name: name, startSpec: startSpec, durationSpec: durationSpec))
        }

        guard !rawTasks.isEmpty else { return .raw(raw) }

        // Determine earliest ISO date if date-based tasks are present
        let isoDates = rawTasks.compactMap { $0.startSpec.flatMap(parseISODateDays) }
        let baseDay = isoDates.min() ?? 0.0

        var tasks: [GanttTask] = []
        var endByID: [String: Double] = [:]
        var cursor: Double = 0.0

        for entry in rawTasks {
            let start: Double
            if let spec = entry.startSpec {
                if spec.lowercased().hasPrefix("after ") {
                    let ref = String(spec.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                    start = endByID[ref] ?? cursor
                } else if let dayVal = parseISODateDays(spec) {
                    start = dayVal - baseDay
                } else if let num = Double(spec) {
                    start = num
                } else {
                    start = cursor
                }
            } else {
                start = cursor
            }

            let duration: Double
            if let durSpec = entry.durationSpec {
                if let endDay = parseISODateDays(durSpec) {
                    duration = max(0.5, (endDay - baseDay) - start)
                } else {
                    duration = parseGanttDuration(durSpec)
                }
            } else {
                duration = 1.0
            }

            let task = GanttTask(name: entry.name, start: start, duration: duration)
            tasks.append(task)
            let endPos = start + duration
            cursor = endPos
            if let id = entry.id {
                endByID[id] = endPos
            }
        }

        return .gantt(title: title, tasks: tasks)
    }

    private static func isStartToken(_ token: String) -> Bool {
        if token.lowercased().hasPrefix("after ") { return true }
        if parseISODateDays(token) != nil { return true }
        if Double(token) != nil { return true }
        return false
    }

    private static func parseISODateDays(_ str: String) -> Double? {
        let parts = str.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = comps.date else { return nil }
        return date.timeIntervalSince1970 / 86_400.0
    }

    private static func parseGanttDuration(_ str: String) -> Double {
        let lower = str.lowercased().trimmingCharacters(in: .whitespaces)
        if lower.hasSuffix("d"), let v = Double(lower.dropLast()) { return max(0.25, v) }
        if lower.hasSuffix("w"), let v = Double(lower.dropLast()) { return max(0.25, v * 7.0) }
        if lower.hasSuffix("h"), let v = Double(lower.dropLast()) { return max(0.1, v / 24.0) }
        if let v = Double(lower) { return max(0.25, v) }
        return 1.0
    }
}

@MainActor
public struct InlineMermaidCardView: View {
    public let source: String
    public let theme: EngramTheme

    public init(source: String, theme: EngramTheme = .graphite) {
        self.source = source
        self.theme = theme
    }

    public var body: some View {
        let diagram = MermaidDiagram.parse(source)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Mermaid", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(engramHex: theme.palette.dimText))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            switch diagram {
            case let .flowchart(horizontal, nodes, edges):
                flowchartCanvas(horizontal: horizontal, nodes: nodes, edges: edges)
                    .frame(height: horizontal ? 150 : CGFloat(max(120, nodes.count * 56)))

            case let .sequence(participants, messages):
                sequenceCanvas(participants: participants, messages: messages)
                    .frame(height: CGFloat(max(130, 64 + messages.count * 36)))

            case let .pie(title, slices):
                pieView(title: title, slices: slices)
                    .frame(height: 170)

            case let .state(states, transitions):
                stateCanvas(states: states, transitions: transitions)
                    .frame(height: CGFloat(max(150, 96 + (states.count > 3 ? 64 : 24))))

            case let .er(entities, relations):
                erCanvas(entities: entities, relations: relations)
                    .frame(height: CGFloat(max(150, ((entities.count + 1) / 2) * 86 + 32)))

            case let .gantt(title, tasks):
                ganttCanvas(title: title, tasks: tasks)
                    .frame(height: CGFloat(max(120, 48 + tasks.count * 30)))

            case let .raw(code):
                Text(code)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color(engramHex: theme.palette.codeFg))
                    .padding(12)
            }
        }
        .padding(.bottom, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(engramHex: theme.palette.codeBg)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(engramHex: theme.palette.hairline), lineWidth: 1))
    }

    private func flowchartCanvas(horizontal: Bool, nodes: [MermaidDiagram.FlowNode], edges: [MermaidDiagram.FlowEdge]) -> some View {
        let accent = Color(engramHex: theme.palette.accent)
        let textCol = Color(engramHex: theme.palette.text)
        let fillCol = Color(engramHex: theme.palette.editorBg)

        return Canvas { ctx, size in
            guard !nodes.isEmpty else { return }
            var centers: [String: CGPoint] = [:]
            let count = nodes.count
            for (idx, node) in nodes.enumerated() {
                let frac = (CGFloat(idx) + 0.5) / CGFloat(count)
                let pt = horizontal
                    ? CGPoint(x: size.width * frac, y: size.height * 0.5)
                    : CGPoint(x: size.width * 0.5, y: size.height * frac)
                centers[node.id] = pt
            }

            // Draw edges with arrowheads
            for edge in edges {
                guard let a = centers[edge.from], let b = centers[edge.to] else { continue }
                var path = Path()
                path.move(to: a)
                path.addLine(to: b)
                ctx.stroke(path, with: .color(accent.opacity(0.75)), lineWidth: 1.6)
                if let lbl = edge.label, !lbl.isEmpty {
                    let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 - 10)
                    ctx.draw(Text(lbl).font(.system(size: 10)).foregroundStyle(textCol), at: mid)
                }
            }

            // Draw nodes
            let boxW: CGFloat = min(118, max(72, (size.width / CGFloat(max(1, count))) - 24))
            let boxH: CGFloat = 34
            for node in nodes {
                guard let c = centers[node.id] else { continue }
                let rect = CGRect(x: c.x - boxW / 2, y: c.y - boxH / 2, width: boxW, height: boxH)
                let shapePath = Path(roundedRect: rect, cornerRadius: node.shape == .rect ? 3 : 10)
                ctx.fill(shapePath, with: .color(fillCol))
                ctx.stroke(shapePath, with: .color(accent), lineWidth: 1.5)
                ctx.draw(Text(node.label).font(.system(size: 11.5, weight: .medium)).foregroundStyle(textCol), at: c)
            }
        }
        .padding(.horizontal, 12)
    }

    private func sequenceCanvas(participants: [String], messages: [MermaidDiagram.SequenceMessage]) -> some View {
        let accent = Color(engramHex: theme.palette.accent)
        let textCol = Color(engramHex: theme.palette.text)
        let dimCol = Color(engramHex: theme.palette.dimText)

        return Canvas { ctx, size in
            guard !participants.isEmpty else { return }
            var xPos: [String: CGFloat] = [:]
            for (i, p) in participants.enumerated() {
                let x = size.width * (CGFloat(i) + 0.5) / CGFloat(participants.count)
                xPos[p] = x
                let box = CGRect(x: x - 44, y: 8, width: 88, height: 24)
                let path = Path(roundedRect: box, cornerRadius: 5)
                ctx.stroke(path, with: .color(accent), lineWidth: 1.2)
                ctx.draw(Text(p).font(.system(size: 11, weight: .semibold)).foregroundStyle(textCol), at: CGPoint(x: x, y: 20))
                var lifeline = Path()
                lifeline.move(to: CGPoint(x: x, y: 34))
                lifeline.addLine(to: CGPoint(x: x, y: size.height - 8))
                ctx.stroke(lifeline, with: .color(dimCol.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }

            for (idx, msg) in messages.enumerated() {
                guard let x1 = xPos[msg.from], let x2 = xPos[msg.to] else { continue }
                let y = CGFloat(54 + idx * 34)
                var line = Path()
                line.move(to: CGPoint(x: x1, y: y))
                line.addLine(to: CGPoint(x: x2, y: y))
                ctx.stroke(line, with: .color(accent), style: StrokeStyle(lineWidth: 1.4, dash: msg.dashed ? [5, 3] : []))
                ctx.draw(Text(msg.text).font(.system(size: 10.5)).foregroundStyle(textCol), at: CGPoint(x: (x1 + x2) / 2, y: y - 10))
            }
        }
        .padding(.horizontal, 12)
    }

    private func pieView(title: String?, slices: [MermaidDiagram.PieSlice]) -> some View {
        let paletteColors: [Color] = [
            Color(engramHex: theme.palette.accent),
            Color(engramHex: theme.palette.synType),
            Color(engramHex: theme.palette.success),
            Color(engramHex: theme.palette.warning),
            Color(engramHex: theme.palette.synFunction)
        ]
        let total = slices.reduce(0) { $0 + $1.value }

        return HStack(spacing: 20) {
            Canvas { ctx, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let r = min(size.width, size.height) * 0.44
                var startAngle = -Double.pi / 2
                for (i, s) in slices.enumerated() {
                    let sweep = (s.value / max(0.001, total)) * 2 * Double.pi
                    var p = Path()
                    p.move(to: center)
                    p.addArc(center: center, radius: r, startAngle: .radians(startAngle), endAngle: .radians(startAngle + sweep), clockwise: false)
                    p.closeSubpath()
                    ctx.fill(p, with: .color(paletteColors[i % paletteColors.count]))
                    startAngle += sweep
                }
            }
            .frame(width: 140, height: 140)

            VStack(alignment: .leading, spacing: 6) {
                if let title, !title.isEmpty {
                    Text(title).font(.system(size: 12.5, weight: .semibold))
                }
                ForEach(Array(slices.enumerated()), id: \.offset) { i, s in
                    HStack(spacing: 6) {
                        Circle().fill(paletteColors[i % paletteColors.count]).frame(width: 8, height: 8)
                        Text("\(s.label) (\(Int(round((s.value / max(0.001, total)) * 100)))%)")
                            .font(.system(size: 11.5))
                    }
                }
            }
            Spacer()
        }
        .padding(.horizontal, 16)
    }

    private func stateCanvas(states: [String], transitions: [MermaidDiagram.StateTransition]) -> some View {
        let accent = Color(engramHex: theme.palette.accent)
        let textCol = Color(engramHex: theme.palette.text)
        let fillCol = Color(engramHex: theme.palette.editorBg)

        return Canvas { ctx, size in
            let hasStart = transitions.contains { $0.from == "[*]" }
            let hasEnd = transitions.contains { $0.to == "[*]" }

            var orderedKeys: [String] = []
            if hasStart { orderedKeys.append("__start__") }
            orderedKeys.append(contentsOf: states)
            if hasEnd { orderedKeys.append("__end__") }
            guard !orderedKeys.isEmpty else { return }

            var centers: [String: CGPoint] = [:]
            let total = orderedKeys.count
            for (idx, key) in orderedKeys.enumerated() {
                let frac = (CGFloat(idx) + 0.5) / CGFloat(total)
                let yOffset: CGFloat = total > 4 && idx % 2 == 1 ? size.height * 0.65 : size.height * 0.44
                centers[key] = CGPoint(x: size.width * frac, y: yOffset)
            }

            let boxW: CGFloat = min(104, max(62, (size.width / CGFloat(max(1, total))) - 20))
            let boxH: CGFloat = 32

            // Draw transitions
            for (idx, t) in transitions.enumerated() {
                let fromKey = t.from == "[*]" ? "__start__" : t.from
                let toKey = t.to == "[*]" ? "__end__" : t.to
                guard let a = centers[fromKey], let b = centers[toKey] else { continue }

                var path = Path()
                let isReverse = b.x < a.x
                let ctrlY = isReverse ? max(a.y, b.y) + 34 : (a.y + b.y) * 0.5 - (idx % 2 == 0 ? 12 : -12)
                let ctrl = CGPoint(x: (a.x + b.x) * 0.5, y: ctrlY)
                path.move(to: a)
                path.addQuadCurve(to: b, control: ctrl)
                ctx.stroke(path, with: .color(accent.opacity(0.75)), lineWidth: 1.5)

                // Arrowhead near target edge
                let targetInset: CGFloat = (toKey == "__end__") ? 12 : (boxW * 0.5)
                let angle = atan2(b.y - ctrl.y, b.x - ctrl.x)
                let tip = CGPoint(x: b.x - cos(angle) * min(targetInset, hypot(b.x - a.x, b.y - a.y) * 0.4),
                                  y: b.y - sin(angle) * min(16, hypot(b.x - a.x, b.y - a.y) * 0.4))
                drawCanvasArrow(in: &ctx, tip: tip, angle: angle, color: accent)

                if let lbl = t.label, !lbl.isEmpty {
                    let mid = CGPoint(
                        x: 0.25 * a.x + 0.5 * ctrl.x + 0.25 * b.x,
                        y: 0.25 * a.y + 0.5 * ctrl.y + 0.25 * b.y - 8
                    )
                    ctx.draw(Text(lbl).font(.system(size: 10)).foregroundStyle(textCol), at: mid)
                }
            }

            // Draw state nodes and start/end pseudostates
            for key in orderedKeys {
                guard let c = centers[key] else { continue }
                if key == "__start__" {
                    let r: CGFloat = 7
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(accent))
                } else if key == "__end__" {
                    let outer: CGFloat = 9
                    let inner: CGFloat = 5
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - outer, y: c.y - outer, width: outer * 2, height: outer * 2)), with: .color(accent), lineWidth: 1.6)
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - inner, y: c.y - inner, width: inner * 2, height: inner * 2)), with: .color(accent))
                } else {
                    let rect = CGRect(x: c.x - boxW * 0.5, y: c.y - boxH * 0.5, width: boxW, height: boxH)
                    let shape = Path(roundedRect: rect, cornerRadius: 12)
                    ctx.fill(shape, with: .color(fillCol))
                    ctx.stroke(shape, with: .color(accent), lineWidth: 1.4)
                    ctx.draw(Text(key).font(.system(size: 11, weight: .medium)).foregroundStyle(textCol), at: c)
                }
            }
        }
        .padding(.horizontal, 12)
    }

    private func erCanvas(entities: [String], relations: [MermaidDiagram.ERRelation]) -> some View {
        let accent = Color(engramHex: theme.palette.accent)
        let textCol = Color(engramHex: theme.palette.text)
        let dimCol = Color(engramHex: theme.palette.dimText)
        let fillCol = Color(engramHex: theme.palette.editorBg)
        let hairline = Color(engramHex: theme.palette.hairline)

        return Canvas { ctx, size in
            guard !entities.isEmpty else { return }
            let cols = entities.count <= 3 ? entities.count : 2
            let rows = max(1, (entities.count + cols - 1) / cols)
            var centers: [String: CGPoint] = [:]

            for (idx, entity) in entities.enumerated() {
                let col = idx % cols
                let row = idx / cols
                let x = size.width * (CGFloat(col) + 0.5) / CGFloat(cols)
                let y = size.height * (CGFloat(row) + 0.5) / CGFloat(rows)
                centers[entity] = CGPoint(x: x, y: y)
            }

            // Draw relations
            for rel in relations {
                guard let a = centers[rel.from], let b = centers[rel.to] else { continue }
                var line = Path()
                line.move(to: a)
                line.addLine(to: b)
                ctx.stroke(line, with: .color(accent.opacity(0.75)), lineWidth: 1.4)

                let mid = CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
                let caption = [rel.label, rel.cardinality].compactMap { $0 }.filter { !$0.isEmpty }.first ?? ""
                if !caption.isEmpty {
                    let pill = CGRect(x: mid.x - 42, y: mid.y - 9, width: 84, height: 18)
                    ctx.fill(Path(roundedRect: pill, cornerRadius: 4), with: .color(fillCol.opacity(0.95)))
                    ctx.draw(Text(caption).font(.system(size: 10)).foregroundStyle(dimCol), at: mid)
                }
            }

            // Draw entity boxes
            let boxW: CGFloat = min(132, max(84, (size.width / CGFloat(cols)) - 32))
            let boxH: CGFloat = 38
            for entity in entities {
                guard let c = centers[entity] else { continue }
                let rect = CGRect(x: c.x - boxW * 0.5, y: c.y - boxH * 0.5, width: boxW, height: boxH)
                let boxPath = Path(roundedRect: rect, cornerRadius: 5)
                ctx.fill(boxPath, with: .color(fillCol))
                ctx.stroke(boxPath, with: .color(accent), lineWidth: 1.3)

                let headerLineY = rect.minY + 12
                var divider = Path()
                divider.move(to: CGPoint(x: rect.minX, y: headerLineY))
                divider.addLine(to: CGPoint(x: rect.maxX, y: headerLineY))
                ctx.stroke(divider, with: .color(hairline), lineWidth: 0.8)

                ctx.draw(
                    Text(entity).font(.system(size: 11, weight: .semibold)).foregroundStyle(textCol),
                    at: CGPoint(x: c.x, y: c.y + 4)
                )
            }
        }
        .padding(.horizontal, 12)
    }

    private func ganttCanvas(title: String?, tasks: [MermaidDiagram.GanttTask]) -> some View {
        let accent = Color(engramHex: theme.palette.accent)
        let synType = Color(engramHex: theme.palette.synType)
        let success = Color(engramHex: theme.palette.success)
        let textCol = Color(engramHex: theme.palette.text)
        let dimCol = Color(engramHex: theme.palette.dimText)
        let hairline = Color(engramHex: theme.palette.hairline)
        let barColors = [accent, synType, success]

        return Canvas { ctx, size in
            guard !tasks.isEmpty else { return }
            let topOffset: CGFloat = (title != nil && !(title?.isEmpty ?? true)) ? 26 : 10
            if let title, !title.isEmpty {
                ctx.draw(
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(textCol),
                    at: CGPoint(x: 12, y: 12),
                    anchor: .leading
                )
            }

            let labelColWidth: CGFloat = min(130, size.width * 0.30)
            let trackLeft = labelColWidth + 12
            let trackWidth = max(60, size.width - trackLeft - 14)

            let minStart = tasks.map(\.start).min() ?? 0
            let maxEnd = tasks.map { $0.start + $0.duration }.max() ?? 1
            let span = max(0.01, maxEnd - minStart)

            // Subtle vertical timeline guides
            let ticks = 4
            for t in 0...ticks {
                let x = trackLeft + trackWidth * (CGFloat(t) / CGFloat(ticks))
                var guide = Path()
                guide.move(to: CGPoint(x: x, y: topOffset))
                guide.addLine(to: CGPoint(x: x, y: size.height - 8))
                ctx.stroke(guide, with: .color(hairline), lineWidth: 0.8)
            }

            let rowH: CGFloat = 26
            for (idx, task) in tasks.enumerated() {
                let y = topOffset + CGFloat(idx) * rowH + rowH * 0.5
                ctx.draw(
                    Text(task.name).font(.system(size: 11)).foregroundStyle(dimCol),
                    at: CGPoint(x: labelColWidth, y: y),
                    anchor: .trailing
                )

                let startFrac = CGFloat((task.start - minStart) / span)
                let durFrac = CGFloat(task.duration / span)
                let barX = trackLeft + trackWidth * startFrac
                let barW = max(10, trackWidth * durFrac)
                let barRect = CGRect(x: barX, y: y - 7, width: barW, height: 14)
                let barColor = barColors[idx % barColors.count].opacity(0.85)
                ctx.fill(Path(roundedRect: barRect, cornerRadius: 4), with: .color(barColor))
            }
        }
        .padding(.horizontal, 12)
    }

    private func drawCanvasArrow(in ctx: inout GraphicsContext, tip: CGPoint, angle: CGFloat, color: Color) {
        let len: CGFloat = 7
        let spread: CGFloat = 0.45
        let p1 = CGPoint(x: tip.x - len * cos(angle - spread), y: tip.y - len * sin(angle - spread))
        let p2 = CGPoint(x: tip.x - len * cos(angle + spread), y: tip.y - len * sin(angle + spread))
        var p = Path()
        p.move(to: tip)
        p.addLine(to: p1)
        p.addLine(to: p2)
        p.closeSubpath()
        ctx.fill(p, with: .color(color))
    }
}
