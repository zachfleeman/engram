import Foundation

public enum PropertyValueType: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case text
    case number
    case date
    case checkbox
    case list
    case tags
    case raw
}

public struct NoteProperty: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: String
    public var key: String
    public var valueType: PropertyValueType
    public var valueText: String
    public var listValues: [String]
    public var rawLineRange: NSRange

    public init(
        id: String? = nil,
        key: String,
        valueType: PropertyValueType,
        valueText: String,
        listValues: [String] = [],
        rawLineRange: NSRange
    ) {
        self.id = id ?? key.lowercased()
        self.key = key
        self.valueType = valueType
        self.valueText = valueText
        self.listValues = listValues
        self.rawLineRange = rawLineRange
    }
}

public struct ParsedFrontMatter: Sendable, Equatable {
    public var blockRange: NSRange
    public var properties: [NoteProperty]
    public var aliases: [String]
    public var tags: [String]

    public init(
        blockRange: NSRange,
        properties: [NoteProperty],
        aliases: [String],
        tags: [String]
    ) {
        self.blockRange = blockRange
        self.properties = properties
        self.aliases = aliases
        self.tags = tags
    }
}

/// Zero-loss YAML frontmatter line parser and surgical in-place line editor.
/// Never re-serializes untouched YAML blocks, preserving comments, blank lines, quotes, and formatting byte-for-byte.
public enum FrontMatterParser {
    private struct LineInfo {
        let start: Int        // UTF-16 offset of line start
        let contentEnd: Int   // UTF-16 offset excluding \r and \n
        let end: Int          // UTF-16 offset including line ending
        let text: String      // Line content without \r / \n
        let lineEnding: String
    }

    private struct InternalParsed {
        let parsed: ParsedFrontMatter
        let openLine: LineInfo
        let closeLine: LineInfo
        let lines: [LineInfo]
        let closeLineIndex: Int
        let defaultLineEnding: String
    }

    // MARK: - Public API

    public static func parse(_ text: String) -> ParsedFrontMatter? {
        parseInternal(text)?.parsed
    }

    public static func hasTagsKey(in text: String) -> Bool {
        guard let fm = parse(text) else { return false }
        return fm.properties.contains {
            let k = $0.key.lowercased()
            return k == "tags" || k == "tag"
        }
    }

    /// Updates only the matching key's line/block in place, or inserts right before the closing `---`.
    /// Creates a minimal frontmatter block if none exists. Never re-serializes untouched YAML lines.
    public static func setProperty(key: String, value: String, in text: String) -> String {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return text }

        guard let internalFM = parseInternal(text) else {
            return prependNewFrontMatter(key: trimmedKey, value: value, to: text)
        }

        let ns = text as NSString
        if let existing = internalFM.parsed.properties.first(where: {
            $0.key.caseInsensitiveCompare(trimmedKey) == .orderedSame
        }) {
            let replacement = formatKeyLine(key: existing.key, value: value)
            return ns.replacingCharacters(in: existing.rawLineRange, with: replacement)
        }

        // Insert right before closing `---`
        let eol = internalFM.defaultLineEnding
        let insertLoc = internalFM.closeLine.start
        let insertion = formatKeyLine(key: trimmedKey, value: value) + eol
        return ns.replacingCharacters(in: NSRange(location: insertLoc, length: 0), with: insertion)
    }

    /// Creates a minimal `---\nkey: value\n---\n\n` block if no frontmatter exists,
    /// or inserts right before the closing `---` (updating in place if key already exists).
    public static func addProperty(key: String, value: String, in text: String) -> String {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return text }

        guard let internalFM = parseInternal(text) else {
            return prependNewFrontMatter(key: trimmedKey, value: value, to: text)
        }

        if let existing = internalFM.parsed.properties.first(where: {
            $0.key.caseInsensitiveCompare(trimmedKey) == .orderedSame
        }) {
            let ns = text as NSString
            let replacement = formatKeyLine(key: existing.key, value: value)
            return ns.replacingCharacters(in: existing.rawLineRange, with: replacement)
        }

        let ns = text as NSString
        let eol = internalFM.defaultLineEnding
        let insertLoc = internalFM.closeLine.start
        let insertion = formatKeyLine(key: trimmedKey, value: value) + eol
        return ns.replacingCharacters(in: NSRange(location: insertLoc, length: 0), with: insertion)
    }

    /// Removes only the matching key's line(s). Removes the empty frontmatter fence if no keys/content remain.
    public static func removeProperty(key: String, in text: String) -> String {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty,
              let internalFM = parseInternal(text),
              let existing = internalFM.parsed.properties.first(where: {
                  $0.key.caseInsensitiveCompare(trimmedKey) == .orderedSame
              }) else {
            return text
        }

        let ns = text as NSString
        var deleteRange = existing.rawLineRange
        // Extend deletion to consume the trailing line ending (\r\n or \n)
        let afterEnd = NSMaxRange(deleteRange)
        if afterEnd < ns.length {
            let ch = ns.character(at: afterEnd)
            if ch == 0x0D { // \r
                deleteRange.length += 1
                if afterEnd + 1 < ns.length && ns.character(at: afterEnd + 1) == 0x0A {
                    deleteRange.length += 1
                }
            } else if ch == 0x0A { // \n
                deleteRange.length += 1
            }
        }

        let updated = ns.replacingCharacters(in: deleteRange, with: "")

        // If no keys remain and interior between fences is empty/whitespace, remove the empty fence cleanly
        if let afterFM = parseInternal(updated), afterFM.parsed.properties.isEmpty {
            let interiorHasContent = (1..<afterFM.closeLineIndex).contains { idx in
                !afterFM.lines[idx].text.trimmingCharacters(in: .whitespaces).isEmpty
            }
            if !interiorHasContent {
                let updatedNS = updated as NSString
                var fenceEnd = afterFM.closeLine.end
                // Consume one blank separator line after the closing fence if present
                if afterFM.closeLineIndex + 1 < afterFM.lines.count {
                    let nextLine = afterFM.lines[afterFM.closeLineIndex + 1]
                    if nextLine.text.trimmingCharacters(in: .whitespaces).isEmpty {
                        fenceEnd = nextLine.end
                    }
                }
                return updatedNS.replacingCharacters(in: NSRange(location: 0, length: fenceEnd), with: "")
            }
        }

        return updated
    }

    // MARK: - Internal Parser

    private static func prependNewFrontMatter(key: String, value: String, to text: String) -> String {
        let line = formatKeyLine(key: key, value: value)
        return "---\n\(line)\n---\n\n" + text
    }

    private static func formatKeyLine(key: String, value: String) -> String {
        if value.isEmpty {
            return "\(key):"
        }
        return "\(key): \(value)"
    }

    private static func parseInternal(_ text: String) -> InternalParsed? {
        let lines = splitLines(text)
        guard lines.count >= 2, isFenceLine(lines[0].text) else { return nil }

        var closeIdx: Int?
        for idx in 1..<lines.count {
            if isFenceLine(lines[idx].text) {
                closeIdx = idx
                break
            }
        }
        guard let closeLineIndex = closeIdx else { return nil }

        let openLine = lines[0]
        let closeLine = lines[closeLineIndex]
        let blockRange = NSRange(location: openLine.start, length: closeLine.contentEnd - openLine.start)
        let defaultEOL = openLine.lineEnding.isEmpty ? "\n" : openLine.lineEnding

        var properties: [NoteProperty] = []
        var aliases: [String] = []
        var seenAliasesLower = Set<String>()
        var tags: [String] = []
        var seenTagsLower = Set<String>()

        func appendTag(_ raw: String) {
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            guard !cleaned.isEmpty else { return }
            if seenTagsLower.insert(cleaned.lowercased()).inserted {
                tags.append(cleaned)
            }
        }

        func appendAlias(_ raw: String) {
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return }
            if seenAliasesLower.insert(cleaned.lowercased()).inserted {
                aliases.append(cleaned)
            }
        }

        var i = 1
        while i < closeLineIndex {
            let line = lines[i]
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)

            // Skip blank lines and comment lines (kept untouched in source text)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                i += 1
                continue
            }

            // Must be top-level key: value (not indented)
            let isIndented = line.text.hasPrefix(" ") || line.text.hasPrefix("\t")
            guard !isIndented, let (key, rawValueAfterColon) = splitTopLevelKeyValue(line.text) else {
                // Unsupported top-level YAML line — preserve as .raw
                let rawRange = NSRange(location: line.start, length: line.contentEnd - line.start)
                properties.append(NoteProperty(
                    id: "raw:\(i)",
                    key: "",
                    valueType: .raw,
                    valueText: line.text,
                    listValues: [],
                    rawLineRange: rawRange
                ))
                i += 1
                continue
            }

            let keyLower = key.lowercased()
            let trimmedVal = rawValueAfterColon.trimmingCharacters(in: .whitespaces)

            // Check for multiline scalar markers (|, |-, |+, >, >-, >+), anchors, or nested blocks
            if trimmedVal.isEmpty {
                // Scan following lines that belong to this key (indented lines or `- item` list items)
                var endLineIdx = i
                var subLines: [LineInfo] = []
                var j = i + 1
                while j < closeLineIndex {
                    let cand = lines[j]
                    let candTrimmed = cand.text.trimmingCharacters(in: .whitespaces)
                    if candTrimmed.isEmpty || candTrimmed.hasPrefix("#") {
                        // Look ahead past blank and comment lines: include inside block only if followed by continuation
                        var peek = j + 1
                        while peek < closeLineIndex {
                            let peekTrimmed = lines[peek].text.trimmingCharacters(in: .whitespaces)
                            if peekTrimmed.isEmpty || peekTrimmed.hasPrefix("#") {
                                peek += 1
                            } else {
                                break
                            }
                        }
                        if peek < closeLineIndex && isContinuationLine(lines[peek].text) {
                            j = peek
                            continue
                        }
                        break
                    }
                    if isContinuationLine(cand.text) {
                        subLines.append(cand)
                        endLineIdx = j
                        j += 1
                    } else {
                        break
                    }
                }

                let rawRange = NSRange(location: line.start, length: lines[endLineIdx].contentEnd - line.start)

                if subLines.isEmpty {
                    let vt: PropertyValueType = (keyLower == "tags" || keyLower == "tag") ? .tags : .text
                    properties.append(NoteProperty(
                        key: key,
                        valueType: vt,
                        valueText: "",
                        listValues: [],
                        rawLineRange: rawRange
                    ))
                } else if let listItems = parseYAMLBlockList(subLines) {
                    if keyLower == "tags" || keyLower == "tag" {
                        let cleaned = listItems.map(stripLeadingHash).filter { !$0.isEmpty }
                        cleaned.forEach(appendTag)
                        properties.append(NoteProperty(
                            key: key,
                            valueType: .tags,
                            valueText: cleaned.joined(separator: ", "),
                            listValues: cleaned,
                            rawLineRange: rawRange
                        ))
                    } else {
                        if keyLower == "aliases" || keyLower == "alias" {
                            listItems.forEach(appendAlias)
                        }
                        properties.append(NoteProperty(
                            key: key,
                            valueType: .list,
                            valueText: listItems.joined(separator: ", "),
                            listValues: listItems,
                            rawLineRange: rawRange
                        ))
                    }
                } else {
                    // Nested map or unsupported YAML structure -> preserve as .raw
                    let bodyText = subLines.map(\.text).joined(separator: "\n")
                    properties.append(NoteProperty(
                        key: key,
                        valueType: .raw,
                        valueText: bodyText,
                        listValues: [],
                        rawLineRange: rawRange
                    ))
                }

                i = endLineIdx + 1
                continue
            }

            // Multiline block scalars (|, >) or inline maps ({...}) or anchors/aliases (&, *)
            if isBlockScalarHeader(trimmedVal) {
                var endLineIdx = i
                var subTexts: [String] = [trimmedVal]
                var j = i + 1
                while j < closeLineIndex {
                    let cand = lines[j]
                    if cand.text.hasPrefix(" ") || cand.text.hasPrefix("\t") {
                        subTexts.append(cand.text)
                        endLineIdx = j
                        j += 1
                    } else if cand.text.trimmingCharacters(in: .whitespaces).isEmpty {
                        var peek = j + 1
                        while peek < closeLineIndex && lines[peek].text.trimmingCharacters(in: .whitespaces).isEmpty {
                            peek += 1
                        }
                        if peek < closeLineIndex && (lines[peek].text.hasPrefix(" ") || lines[peek].text.hasPrefix("\t")) {
                            subTexts.append(cand.text)
                            j += 1
                            continue
                        }
                        break
                    } else {
                        break
                    }
                }
                let rawRange = NSRange(location: line.start, length: lines[endLineIdx].contentEnd - line.start)
                properties.append(NoteProperty(
                    key: key,
                    valueType: .raw,
                    valueText: subTexts.joined(separator: "\n"),
                    listValues: [],
                    rawLineRange: rawRange
                ))
                i = endLineIdx + 1
                continue
            }

            let rawRange = NSRange(location: line.start, length: line.contentEnd - line.start)

            if trimmedVal.hasPrefix("{") || trimmedVal.hasPrefix("&") || trimmedVal.hasPrefix("*") {
                properties.append(NoteProperty(
                    key: key,
                    valueType: .raw,
                    valueText: trimmedVal,
                    listValues: [],
                    rawLineRange: rawRange
                ))
                i += 1
                continue
            }

            // Inline YAML array: [a, b, "c"]
            if trimmedVal.hasPrefix("[") {
                if let items = parseInlineArray(trimmedVal) {
                    if keyLower == "tags" || keyLower == "tag" {
                        let cleaned = items.map(stripLeadingHash).filter { !$0.isEmpty }
                        cleaned.forEach(appendTag)
                        properties.append(NoteProperty(
                            key: key,
                            valueType: .tags,
                            valueText: cleaned.joined(separator: ", "),
                            listValues: cleaned,
                            rawLineRange: rawRange
                        ))
                    } else {
                        if keyLower == "aliases" || keyLower == "alias" {
                            items.forEach(appendAlias)
                        }
                        properties.append(NoteProperty(
                            key: key,
                            valueType: .list,
                            valueText: items.joined(separator: ", "),
                            listValues: items,
                            rawLineRange: rawRange
                        ))
                    }
                } else {
                    properties.append(NoteProperty(
                        key: key,
                        valueType: .raw,
                        valueText: trimmedVal,
                        listValues: [],
                        rawLineRange: rawRange
                    ))
                }
                i += 1
                continue
            }

            // Single-line scalar value
            let isQuoted = isQuotedScalar(trimmedVal)
            let unquoted = unquoteScalar(trimmedVal)

            if keyLower == "tags" || keyLower == "tag" {
                let items = unquoted
                    .components(separatedBy: CharacterSet(charactersIn: ", \t"))
                    .map(stripLeadingHash)
                    .filter { !$0.isEmpty }
                items.forEach(appendTag)
                properties.append(NoteProperty(
                    key: key,
                    valueType: .tags,
                    valueText: items.joined(separator: ", "),
                    listValues: items,
                    rawLineRange: rawRange
                ))
            } else if keyLower == "aliases" || keyLower == "alias" {
                let items = unquoted.isEmpty ? [] : [unquoted]
                items.forEach(appendAlias)
                properties.append(NoteProperty(
                    key: key,
                    valueType: .list,
                    valueText: unquoted,
                    listValues: items,
                    rawLineRange: rawRange
                ))
            } else if !isQuoted && isBooleanScalar(trimmedVal) {
                properties.append(NoteProperty(
                    key: key,
                    valueType: .checkbox,
                    valueText: trimmedVal.lowercased(),
                    listValues: [],
                    rawLineRange: rawRange
                ))
            } else if isISODateScalar(unquoted) {
                properties.append(NoteProperty(
                    key: key,
                    valueType: .date,
                    valueText: unquoted,
                    listValues: [],
                    rawLineRange: rawRange
                ))
            } else if !isQuoted && isNumberScalar(trimmedVal) {
                properties.append(NoteProperty(
                    key: key,
                    valueType: .number,
                    valueText: trimmedVal,
                    listValues: [],
                    rawLineRange: rawRange
                ))
            } else {
                properties.append(NoteProperty(
                    key: key,
                    valueType: .text,
                    valueText: unquoted,
                    listValues: [],
                    rawLineRange: rawRange
                ))
            }

            i += 1
        }

        let parsed = ParsedFrontMatter(
            blockRange: blockRange,
            properties: properties,
            aliases: aliases,
            tags: tags
        )
        return InternalParsed(
            parsed: parsed,
            openLine: openLine,
            closeLine: closeLine,
            lines: lines,
            closeLineIndex: closeLineIndex,
            defaultLineEnding: defaultEOL
        )
    }

    // MARK: - Helpers

    private static func splitLines(_ text: String) -> [LineInfo] {
        let units = Array(text.utf16)
        let n = units.count
        if n == 0 { return [] }

        var result: [LineInfo] = []
        var lineStart = 0
        var i = 0
        while i < n {
            if units[i] == 0x0A { // \n
                let hasCR = (i > lineStart && units[i - 1] == 0x0D)
                let contentEnd = hasCR ? i - 1 : i
                let lineText = String(decoding: units[lineStart..<contentEnd], as: UTF16.self)
                let eol = hasCR ? "\r\n" : "\n"
                result.append(LineInfo(start: lineStart, contentEnd: contentEnd, end: i + 1, text: lineText, lineEnding: eol))
                lineStart = i + 1
            }
            i += 1
        }
        if lineStart < n {
            let hasCR = (units[n - 1] == 0x0D)
            let contentEnd = hasCR ? n - 1 : n
            let lineText = String(decoding: units[lineStart..<contentEnd], as: UTF16.self)
            result.append(LineInfo(start: lineStart, contentEnd: contentEnd, end: n, text: lineText, lineEnding: ""))
        }
        return result
    }

    private static func isFenceLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        return trimmed == "---"
    }

    private static func isContinuationLine(_ line: String) -> Bool {
        if line.hasPrefix(" ") || line.hasPrefix("\t") { return true }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed == "-" || trimmed.hasPrefix("- ") || trimmed.hasPrefix("-\t") {
            return true
        }
        return false
    }

    private static func splitTopLevelKeyValue(_ line: String) -> (String, String)? {
        guard let colonIdx = line.firstIndex(of: ":") else { return nil }
        let key = String(line[..<colonIdx]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        // Key cannot start with YAML indicator chars
        if key.hasPrefix("-") || key.hasPrefix("[") || key.hasPrefix("{") || key.hasPrefix("#") {
            return nil
        }
        let afterColon = line.index(after: colonIdx)
        if afterColon == line.endIndex {
            return (key, "")
        }
        let nextChar = line[afterColon]
        guard nextChar == " " || nextChar == "\t" else { return nil }
        return (key, String(line[afterColon...]))
    }

    private static func parseYAMLBlockList(_ subLines: [LineInfo]) -> [String]? {
        var items: [String] = []
        for sl in subLines {
            let trimmed = sl.text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("-\t") || trimmed == "-" else {
                return nil
            }
            let itemRaw = trimmed == "-" ? "" : String(trimmed.dropFirst(1)).trimmingCharacters(in: .whitespaces)
            // If list item looks like a nested object (`- key: value`), treat whole property as .raw
            if !isQuotedScalar(itemRaw), let colon = itemRaw.firstIndex(of: ":") {
                let after = itemRaw.index(after: colon)
                if after == itemRaw.endIndex || itemRaw[after] == " " {
                    return nil
                }
            }
            let val = unquoteScalar(itemRaw)
            if !val.isEmpty {
                items.append(val)
            }
        }
        return items
    }

    private static func parseInlineArray(_ raw: String) -> [String]? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[") && trimmed.hasSuffix("]") else { return nil }
        let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        if inner.isEmpty { return [] }

        var items: [String] = []
        var buf = ""
        var quote: Character? = nil
        var escaped = false

        for ch in inner {
            if escaped {
                buf.append(ch)
                escaped = false
                continue
            }
            if let q = quote {
                if ch == "\\" && q == "\"" {
                    escaped = true
                    buf.append(ch)
                } else if ch == q {
                    quote = nil
                    buf.append(ch)
                } else {
                    buf.append(ch)
                }
            } else {
                if ch == "\"" || ch == "'" {
                    quote = ch
                    buf.append(ch)
                } else if ch == "[" || ch == "{" || ch == "]" || ch == "}" {
                    // Nested collections -> preserve as .raw
                    return nil
                } else if ch == "," {
                    let item = unquoteScalar(buf.trimmingCharacters(in: .whitespaces))
                    if !item.isEmpty { items.append(item) }
                    buf = ""
                } else {
                    buf.append(ch)
                }
            }
        }
        if quote != nil { return nil }
        let last = unquoteScalar(buf.trimmingCharacters(in: .whitespaces))
        if !last.isEmpty { items.append(last) }
        return items
    }

    private static func isBlockScalarHeader(_ val: String) -> Bool {
        let valid: Set<String> = ["|", "|-", "|+", ">", ">-", ">+"]
        return valid.contains(val)
    }

    private static func isQuotedScalar(_ val: String) -> Bool {
        guard val.count >= 2 else { return false }
        return (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'"))
    }

    private static func unquoteScalar(_ val: String) -> String {
        let trimmed = val.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2 else { return trimmed }
        if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") {
            let inner = String(trimmed.dropFirst().dropLast())
            return inner
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        if trimmed.hasPrefix("'") && trimmed.hasSuffix("'") {
            let inner = String(trimmed.dropFirst().dropLast())
            return inner.replacingOccurrences(of: "''", with: "'")
        }
        return trimmed
    }

    private static func stripLeadingHash(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isBooleanScalar(_ val: String) -> Bool {
        let lower = val.lowercased()
        return lower == "true" || lower == "false"
    }

    private static func isISODateScalar(_ val: String) -> Bool {
        guard val.count == 10 else { return false }
        let parts = val.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1000...9999).contains(y), (1...12).contains(m), (1...31).contains(d) else {
            return false
        }
        return true
    }

    private static func isNumberScalar(_ val: String) -> Bool {
        guard !val.isEmpty else { return false }
        var s = val
        if s.hasPrefix("-") || s.hasPrefix("+") {
            s = String(s.dropFirst())
        }
        guard !s.isEmpty else { return false }
        var sawDot = false
        var sawDigit = false
        for ch in s {
            if ch.isASCII && ch.isNumber {
                sawDigit = true
            } else if ch == "." && !sawDot {
                sawDot = true
            } else {
                return false
            }
        }
        return sawDigit && Double(val) != nil
    }
}
