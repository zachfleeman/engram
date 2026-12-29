import Foundation

/// A pure, undo-friendly text edit operation in UTF-16 `NSRange` coordinates.
public struct TextEdit: Sendable, Equatable {
    public var replaceRange: NSRange
    public var replacement: String
    public var newSelection: NSRange

    public init(replaceRange: NSRange, replacement: String, newSelection: NSRange) {
        self.replaceRange = replaceRange
        self.replacement = replacement
        self.newSelection = newSelection
    }

    public func applying(to text: String) -> (text: String, selection: NSRange) {
        let ns = text as NSString
        let updated = ns.replacingCharacters(in: replaceRange, with: replacement)
        return (updated, newSelection)
    }
}

public enum InlineFormat: Sendable, Equatable {
    case bold
    case italic
    case underline
    case strikethrough
    case inlineCode
    case highlight(HighlightColor)

    public var openDelimiter: String {
        switch self {
        case .bold: "**"
        case .italic: "*"
        case .underline: "~"
        case .strikethrough: "~~"
        case .inlineCode: "`"
        case .highlight(.yellow): "=="
        case let .highlight(color): "=={\(color.rawValue)}"
        }
    }

    public var closeDelimiter: String {
        switch self {
        case .bold: "**"
        case .italic: "*"
        case .underline: "~"
        case .strikethrough: "~~"
        case .inlineCode: "`"
        case .highlight: "=="
        }
    }
}

public enum BlockFormat: Sendable, Equatable {
    case heading(Int) // 0 removes heading, 1...6 sets heading level
    case bulletList
    case orderedList
    case todoList
    case blockquote
    case callout(CalloutKind)
}

public enum TextOperations {
    /// Smart Enter: continues bullet, numbered, task, and blockquote lines;
    /// pressing Enter on an empty list/quote item exits the list cleanly.
    public static func handleReturn(in text: String, selection: NSRange) -> TextEdit? {
        guard selection.length == 0 else { return nil }
        let ns = text as NSString
        let lineRange = ns.lineRange(for: NSRange(location: selection.location, length: 0))
        let line = ns.substring(with: lineRange)
        let strippedNewline = line.hasSuffix("\n") ? String(line.dropLast()) : line
        let lineContentEnd = lineRange.location + (strippedNewline as NSString).length

        // Extract leading indentation
        let indent = String(strippedNewline.prefix { $0 == " " || $0 == "\t" })
        let rest = String(strippedNewline.dropFirst(indent.count))

        // Task list item
        for bullet in ["- ", "* ", "+ "] {
            for box in ["[ ] ", "[x] ", "[X] "] {
                let prefix = bullet + box
                if rest.hasPrefix(prefix) {
                    let itemBody = String(rest.dropFirst(prefix.count))
                    if itemBody.trimmingCharacters(in: .whitespaces).isEmpty {
                        // Empty task item -> clear prefix and exit list
                        let replace = NSRange(location: lineRange.location, length: lineContentEnd - lineRange.location)
                        return TextEdit(replaceRange: replace, replacement: "", newSelection: NSRange(location: lineRange.location, length: 0))
                    }
                    let insert = "\n\(indent)\(bullet)[ ] "
                    let caret = selection.location + (insert as NSString).length
                    return TextEdit(replaceRange: selection, replacement: insert, newSelection: NSRange(location: caret, length: 0))
                }
            }
        }

        // Unordered bullet
        for bullet in ["- ", "* ", "+ "] {
            if rest.hasPrefix(bullet) {
                let itemBody = String(rest.dropFirst(bullet.count))
                if itemBody.trimmingCharacters(in: .whitespaces).isEmpty {
                    let replace = NSRange(location: lineRange.location, length: lineContentEnd - lineRange.location)
                    return TextEdit(replaceRange: replace, replacement: "", newSelection: NSRange(location: lineRange.location, length: 0))
                }
                let insert = "\n\(indent)\(bullet)"
                let caret = selection.location + (insert as NSString).length
                return TextEdit(replaceRange: selection, replacement: insert, newSelection: NSRange(location: caret, length: 0))
            }
        }

        // Ordered list (e.g. "1. " or "2) ")
        if let match = parseOrderedPrefix(rest) {
            let itemBody = String(rest.dropFirst(match.prefixLength))
            if itemBody.trimmingCharacters(in: .whitespaces).isEmpty {
                let replace = NSRange(location: lineRange.location, length: lineContentEnd - lineRange.location)
                return TextEdit(replaceRange: replace, replacement: "", newSelection: NSRange(location: lineRange.location, length: 0))
            }
            let nextPrefix = "\(match.number + 1)\(match.delimiter) "
            let insert = "\n\(indent)\(nextPrefix)"
            let caret = selection.location + (insert as NSString).length
            return TextEdit(replaceRange: selection, replacement: insert, newSelection: NSRange(location: caret, length: 0))
        }

        // Blockquote (> )
        if rest.hasPrefix(">") {
            let quotePrefix = rest.hasPrefix("> ") ? "> " : ">"
            let itemBody = String(rest.dropFirst(quotePrefix.count))
            if itemBody.trimmingCharacters(in: .whitespaces).isEmpty {
                let replace = NSRange(location: lineRange.location, length: lineContentEnd - lineRange.location)
                return TextEdit(replaceRange: replace, replacement: "", newSelection: NSRange(location: lineRange.location, length: 0))
            }
            let insert = "\n\(indent)> "
            let caret = selection.location + (insert as NSString).length
            return TextEdit(replaceRange: selection, replacement: insert, newSelection: NSRange(location: caret, length: 0))
        }

        return nil
    }

    /// Shift+Enter: inserts a continuation line aligned under the current list item without adding a bullet.
    public static func handleShiftReturn(in text: String, selection: NSRange) -> TextEdit {
        let ns = text as NSString
        let lineRange = ns.lineRange(for: NSRange(location: selection.location, length: 0))
        let line = ns.substring(with: lineRange)
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        let rest = String(line.dropFirst(indent.count))
        let extra = (rest.hasPrefix("- [") || rest.hasPrefix("* [") || rest.hasPrefix("+ [") || rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ")) ? "  " : ""
        let insert = "\n\(indent)\(extra)"
        let caret = selection.location + (insert as NSString).length
        return TextEdit(replaceRange: selection, replacement: insert, newSelection: NSRange(location: caret, length: 0))
    }

    /// Tab / Shift+Tab: indents or outdents every line touched by `selection`.
    public static func indentLines(in text: String, selection: NSRange, outdent: Bool) -> TextEdit {
        let ns = text as NSString
        let blockRange = expandedLineBlockRange(ns: ns, selection: selection)
        let block = ns.substring(with: blockRange)
        let hasTrailingNewline = block.hasSuffix("\n")
        let rawLines = (hasTrailingNewline ? String(block.dropLast()) : block).components(separatedBy: "\n")

        var deltaFirst = 0
        var totalDelta = 0
        var transformed: [String] = []
        transformed.reserveCapacity(rawLines.count)

        for (idx, line) in rawLines.enumerated() {
            if outdent {
                if line.hasPrefix("\t") {
                    transformed.append(String(line.dropFirst(1)))
                    if idx == 0 { deltaFirst = -1 }
                    totalDelta -= 1
                } else if line.hasPrefix("  ") {
                    transformed.append(String(line.dropFirst(2)))
                    if idx == 0 { deltaFirst = -2 }
                    totalDelta -= 2
                } else if line.hasPrefix(" ") {
                    transformed.append(String(line.dropFirst(1)))
                    if idx == 0 { deltaFirst = -1 }
                    totalDelta -= 1
                } else {
                    transformed.append(line)
                }
            } else {
                transformed.append("  " + line)
                if idx == 0 { deltaFirst = 2 }
                totalDelta += 2
            }
        }

        let replacement = transformed.joined(separator: "\n") + (hasTrailingNewline ? "\n" : "")
        let newLoc = max(blockRange.location, selection.location + deltaFirst)
        let newLen = max(0, selection.length + (totalDelta - deltaFirst))
        return TextEdit(replaceRange: blockRange, replacement: replacement, newSelection: NSRange(location: newLoc, length: newLen))
    }

    /// Move selected line(s) up or down by one line (`⌥⌘↑` / `⌥⌘↓`).
    public static func moveLines(in text: String, selection: NSRange, up: Bool) -> TextEdit? {
        let ns = text as NSString
        let totalLen = ns.length
        let lines = lineRanges(ns: ns)
        guard lines.count > 1 else { return nil }

        let selRange = expandedLineBlockRange(ns: ns, selection: selection)
        guard let firstIdx = lines.firstIndex(where: { $0.location == selRange.location }),
              let lastIdx = lines.lastIndex(where: { NSMaxRange($0) == NSMaxRange(selRange) }) else {
            return nil
        }

        var contents = lines.map { lineTextWithoutNewline(ns: ns, range: $0) }
        if up {
            guard firstIdx > 0 else { return nil }
            let moved = contents[firstIdx...lastIdx]
            let prev = contents[firstIdx - 1]
            let prevLen = (prev as NSString).length + 1
            contents.replaceSubrange((firstIdx - 1)...lastIdx, with: Array(moved) + [prev])
            let rebuilt = contents.joined(separator: "\n") + (text.hasSuffix("\n") ? "\n" : "")
            let newSel = NSRange(location: max(0, selection.location - prevLen), length: selection.length)
            return TextEdit(replaceRange: NSRange(location: 0, length: totalLen), replacement: rebuilt, newSelection: newSel)
        } else {
            guard lastIdx + 1 < contents.count else { return nil }
            let moved = contents[firstIdx...lastIdx]
            let next = contents[lastIdx + 1]
            let nextLen = (next as NSString).length + 1
            contents.replaceSubrange(firstIdx...(lastIdx + 1), with: [next] + Array(moved))
            let rebuilt = contents.joined(separator: "\n") + (text.hasSuffix("\n") ? "\n" : "")
            let newSel = NSRange(location: min((rebuilt as NSString).length, selection.location + nextLen), length: selection.length)
            return TextEdit(replaceRange: NSRange(location: 0, length: totalLen), replacement: rebuilt, newSelection: newSel)
        }
    }

    /// Toggles a task checkbox on the line containing `location`, or converts a plain/bullet line into `- [ ] `.
    /// When `autoSortCompleted` is enabled, moves checked tasks to the bottom of the contiguous task list at the same indent level.
    public static func toggleTask(in text: String, at location: Int, autoSortCompleted: Bool = false) -> TextEdit {
        let ns = text as NSString
        let safeLoc = min(max(0, location), ns.length)
        let lineRange = ns.lineRange(for: NSRange(location: safeLoc, length: 0))
        let rawLine = ns.substring(with: lineRange)
        let hasNewline = rawLine.hasSuffix("\n")
        let line = hasNewline ? String(rawLine.dropLast()) : rawLine
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        let rest = String(line.dropFirst(indent.count))

        var updatedLine: String
        var toggledToChecked = false

        if rest.hasPrefix("- [ ] ") || rest.hasPrefix("* [ ] ") || rest.hasPrefix("+ [ ] ") {
            let bullet = rest.prefix(2)
            updatedLine = indent + bullet + "[x] " + rest.dropFirst(6)
            toggledToChecked = true
        } else if rest.hasPrefix("- [x] ") || rest.hasPrefix("- [X] ") || rest.hasPrefix("* [x] ") || rest.hasPrefix("* [X] ") || rest.hasPrefix("+ [x] ") || rest.hasPrefix("+ [X] ") {
            let bullet = rest.prefix(2)
            updatedLine = indent + bullet + "[ ] " + rest.dropFirst(6)
        } else if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") {
            updatedLine = indent + "- [ ] " + rest.dropFirst(2)
        } else {
            updatedLine = indent + "- [ ] " + rest
        }

        let firstEdit = TextEdit(
            replaceRange: lineRange,
            replacement: updatedLine + (hasNewline ? "\n" : ""),
            newSelection: NSRange(location: min(lineRange.location + (updatedLine as NSString).length, max(lineRange.location, safeLoc)), length: 0)
        )

        guard autoSortCompleted && toggledToChecked else {
            return firstEdit
        }

        // Apply toggle and sort contiguous task group at same indent level
        let (toggledText, _) = firstEdit.applying(to: text)
        return sortCompletedTodosAround(in: toggledText, location: lineRange.location) ?? firstEdit
    }

    /// Moves checked task items to the bottom of the contiguous task list surrounding `location`.
    public static func sortCompletedTodosAround(in text: String, location: Int) -> TextEdit? {
        let ns = text as NSString
        let ranges = lineRanges(ns: ns)
        guard let targetIdx = ranges.firstIndex(where: { location >= $0.location && location <= NSMaxRange($0) }) else {
            return nil
        }

        func taskState(_ line: String) -> (indent: String, checked: Bool)? {
            let indent = String(line.prefix { $0 == " " || $0 == "\t" })
            let rest = String(line.dropFirst(indent.count))
            if rest.hasPrefix("- [ ] ") || rest.hasPrefix("* [ ] ") || rest.hasPrefix("+ [ ] ") {
                return (indent, false)
            }
            if rest.hasPrefix("- [x] ") || rest.hasPrefix("- [X] ") || rest.hasPrefix("* [x] ") || rest.hasPrefix("* [X] ") || rest.hasPrefix("+ [x] ") || rest.hasPrefix("+ [X] ") {
                return (indent, true)
            }
            return nil
        }

        let lines = ranges.map { lineTextWithoutNewline(ns: ns, range: $0) }
        guard let base = taskState(lines[targetIdx]) else { return nil }

        // Expand contiguous block of tasks at the same indent
        var startIdx = targetIdx
        while startIdx > 0, let st = taskState(lines[startIdx - 1]), st.indent == base.indent {
            startIdx -= 1
        }
        var endIdx = targetIdx
        while endIdx + 1 < lines.count, let st = taskState(lines[endIdx + 1]), st.indent == base.indent {
            endIdx += 1
        }
        guard endIdx > startIdx else { return nil }

        let slice = Array(lines[startIdx...endIdx])
        let unchecked = slice.filter { taskState($0)?.checked == false }
        let checked = slice.filter { taskState($0)?.checked == true }
        let sorted = unchecked + checked
        if sorted == slice { return nil }

        let blockStart = ranges[startIdx].location
        let blockEnd = NSMaxRange(ranges[endIdx])
        let blockHasTrailingNL = ns.substring(with: ranges[endIdx]).hasSuffix("\n")
        let replacement = sorted.joined(separator: "\n") + (blockHasTrailingNL ? "\n" : "")
        return TextEdit(
            replaceRange: NSRange(location: blockStart, length: blockEnd - blockStart),
            replacement: replacement,
            newSelection: NSRange(location: blockStart, length: 0)
        )
    }

    /// Toggles inline formatting (bold, italic, underline, strikethrough, inline code, multi-color highlight).
    public static func toggleInlineFormat(_ format: InlineFormat, in text: String, selection: NSRange) -> TextEdit {
        let ns = text as NSString
        let open = format.openDelimiter
        let close = format.closeDelimiter
        let openLen = (open as NSString).length
        let closeLen = (close as NSString).length

        // Check if selection itself is wrapped by delimiters inside or immediately outside
        let selected = ns.substring(with: selection)
        if selected.hasPrefix(open) && selected.hasSuffix(close) && selection.length >= openLen + closeLen {
            let innerRange = NSRange(location: openLen, length: selection.length - openLen - closeLen)
            let inner = (selected as NSString).substring(with: innerRange)
            return TextEdit(
                replaceRange: selection,
                replacement: inner,
                newSelection: NSRange(location: selection.location, length: (inner as NSString).length)
            )
        }

        if selection.location >= openLen && NSMaxRange(selection) + closeLen <= ns.length {
            let before = ns.substring(with: NSRange(location: selection.location - openLen, length: openLen))
            let after = ns.substring(with: NSRange(location: NSMaxRange(selection), length: closeLen))
            if before == open && after == close {
                let outer = NSRange(location: selection.location - openLen, length: selection.length + openLen + closeLen)
                return TextEdit(
                    replaceRange: outer,
                    replacement: selected,
                    newSelection: NSRange(location: outer.location, length: selection.length)
                )
            }
        }

        let wrapped = open + selected + close
        if selection.length == 0 {
            return TextEdit(
                replaceRange: selection,
                replacement: wrapped,
                newSelection: NSRange(location: selection.location + openLen, length: 0)
            )
        }
        return TextEdit(
            replaceRange: selection,
            replacement: wrapped,
            newSelection: NSRange(location: selection.location + openLen, length: selection.length)
        )
    }

    /// Sets or toggles block-level formatting on the line(s) covered by `selection`.
    public static func applyBlockFormat(_ format: BlockFormat, in text: String, selection: NSRange) -> TextEdit {
        let ns = text as NSString
        let blockRange = expandedLineBlockRange(ns: ns, selection: selection)
        let raw = ns.substring(with: blockRange)
        let hasNL = raw.hasSuffix("\n")
        let lines = (hasNL ? String(raw.dropLast()) : raw).components(separatedBy: "\n")

        var out: [String] = []
        for (idx, line) in lines.enumerated() {
            switch format {
            case let .heading(level):
                let stripped = stripHeadingPrefix(line)
                if level == 0 {
                    out.append(stripped)
                } else {
                    let hashes = String(repeating: "#", count: min(max(level, 1), 6)) + " "
                    if line.hasPrefix(hashes) {
                        out.append(stripped)
                    } else {
                        out.append(hashes + stripped)
                    }
                }
            case .bulletList:
                let indent = String(line.prefix { $0 == " " || $0 == "\t" })
                let rest = String(line.dropFirst(indent.count))
                if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") {
                    out.append(indent + String(rest.dropFirst(2)))
                } else {
                    out.append(indent + "- " + rest)
                }
            case .orderedList:
                let indent = String(line.prefix { $0 == " " || $0 == "\t" })
                let rest = String(line.dropFirst(indent.count))
                if let m = parseOrderedPrefix(rest) {
                    out.append(indent + String(rest.dropFirst(m.prefixLength)))
                } else {
                    out.append(indent + "\(idx + 1). " + rest)
                }
            case .todoList:
                let indent = String(line.prefix { $0 == " " || $0 == "\t" })
                let rest = String(line.dropFirst(indent.count))
                if rest.hasPrefix("- [ ] ") || rest.hasPrefix("- [x] ") || rest.hasPrefix("- [X] ") {
                    out.append(indent + String(rest.dropFirst(6)))
                } else if rest.hasPrefix("- ") {
                    out.append(indent + "- [ ] " + String(rest.dropFirst(2)))
                } else {
                    out.append(indent + "- [ ] " + rest)
                }
            case .blockquote:
                if line.hasPrefix("> ") {
                    out.append(String(line.dropFirst(2)))
                } else if line.hasPrefix(">") {
                    out.append(String(line.dropFirst(1)))
                } else {
                    out.append("> " + line)
                }
            case let .callout(kind):
                if idx == 0 {
                    out.append("> [!\(kind.rawValue)]")
                }
                out.append("> " + line)
            }
        }

        let replacement = out.joined(separator: "\n") + (hasNL ? "\n" : "")
        let endLoc = blockRange.location + (out.joined(separator: "\n") as NSString).length
        return TextEdit(replaceRange: blockRange, replacement: replacement, newSelection: NSRange(location: endLoc, length: 0))
    }

    // MARK: - Helpers

    private static func stripHeadingPrefix(_ line: String) -> String {
        var idx = line.startIndex
        var count = 0
        while idx < line.endIndex && line[idx] == "#" && count < 6 {
            idx = line.index(after: idx)
            count += 1
        }
        if count > 0 && idx < line.endIndex && line[idx] == " " {
            idx = line.index(after: idx)
            return String(line[idx...])
        }
        return line
    }

    private static func parseOrderedPrefix(_ rest: String) -> (number: Int, delimiter: Character, prefixLength: Int)? {
        var digits = ""
        var idx = rest.startIndex
        while idx < rest.endIndex && rest[idx].isNumber && digits.count < 9 {
            digits.append(rest[idx])
            idx = rest.index(after: idx)
        }
        guard !digits.isEmpty, let num = Int(digits), idx < rest.endIndex else { return nil }
        let delim = rest[idx]
        guard delim == "." || delim == ")" else { return nil }
        let afterDelim = rest.index(after: idx)
        guard afterDelim < rest.endIndex && rest[afterDelim] == " " else { return nil }
        return (num, delim, digits.count + 2)
    }

    private static func expandedLineBlockRange(ns: NSString, selection: NSRange) -> NSRange {
        let startLine = ns.lineRange(for: NSRange(location: min(selection.location, ns.length), length: 0))
        if selection.length == 0 {
            return startLine
        }
        let endPoint = max(selection.location, NSMaxRange(selection) - 1)
        let endLine = ns.lineRange(for: NSRange(location: min(endPoint, ns.length), length: 0))
        return NSRange(location: startLine.location, length: NSMaxRange(endLine) - startLine.location)
    }

    private static func lineRanges(ns: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        var loc = 0
        while loc < ns.length {
            let r = ns.lineRange(for: NSRange(location: loc, length: 0))
            ranges.append(r)
            loc = NSMaxRange(r)
        }
        if ranges.isEmpty {
            ranges.append(NSRange(location: 0, length: 0))
        }
        return ranges
    }

    /// Inserts or wraps selection in a Markdown link `[label](url)` (`⌘K`).
    public static func insertMarkdownLink(in text: String, selection: NSRange, defaultURL: String = "https://") -> TextEdit {
        let ns = text as NSString
        let safeLoc = min(max(0, selection.location), ns.length)
        let safeLen = min(max(0, selection.length), ns.length - safeLoc)
        let safeRange = NSRange(location: safeLoc, length: safeLen)
        let selected = ns.substring(with: safeRange)

        if selected.hasPrefix("http://") || selected.hasPrefix("https://") {
            let replacement = "[Link](\(selected))"
            return TextEdit(
                replaceRange: safeRange,
                replacement: replacement,
                newSelection: NSRange(location: safeLoc + 1, length: 4)
            )
        } else if !selected.isEmpty {
            let replacement = "[\(selected)](\(defaultURL))"
            let urlStart = safeLoc + (selected as NSString).length + 3
            return TextEdit(
                replaceRange: safeRange,
                replacement: replacement,
                newSelection: NSRange(location: urlStart, length: (defaultURL as NSString).length)
            )
        } else {
            let replacement = "[](https://)"
            return TextEdit(
                replaceRange: safeRange,
                replacement: replacement,
                newSelection: NSRange(location: safeLoc + 1, length: 0)
            )
        }
    }

    /// Inserts or wraps selection in a WikiLink `[[...]]` (`⌘D`).
    public static func insertWikiLink(in text: String, selection: NSRange) -> TextEdit {
        let ns = text as NSString
        let safeLoc = min(max(0, selection.location), ns.length)
        let safeLen = min(max(0, selection.length), ns.length - safeLoc)
        let safeRange = NSRange(location: safeLoc, length: safeLen)
        let selected = ns.substring(with: safeRange)
        let replacement = "[[\(selected)]]"
        let caret = selected.isEmpty ? safeLoc + 2 : safeLoc + (replacement as NSString).length
        return TextEdit(replaceRange: safeRange, replacement: replacement, newSelection: NSRange(location: caret, length: 0))
    }

    /// Inserts the next sequential footnote reference `[^N]` at the caret and appends `[^N]: ` at document bottom (`⇧⌘E`).
    public static func insertFootnote(in text: String, selection: NSRange, doc: ParsedDocument) -> TextEdit {
        let ns = text as NSString
        let safeLoc = min(max(0, selection.location), ns.length)
        let existingNums = doc.footnotes.compactMap { Int($0.id) }
        let nextNum = (existingNums.max() ?? 0) + 1
        let ref = "[^\(nextNum)]"
        let prefix = ns.substring(to: safeLoc)
        let suffix = ns.substring(from: safeLoc)
        let sep = text.hasSuffix("\n\n") ? "" : (text.hasSuffix("\n") ? "\n" : "\n\n")
        let rebuilt = prefix + ref + suffix + "\(sep)[^\(nextNum)]: "
        let newLoc = (rebuilt as NSString).length
        return TextEdit(
            replaceRange: NSRange(location: 0, length: ns.length),
            replacement: rebuilt,
            newSelection: NSRange(location: newLoc, length: 0)
        )
    }

    /// Rewrites a callout's `[!KIND]` tag on `headerLineRange` while preserving its custom title.
    public static func replaceCalloutKind(in text: String, headerLineRange: NSRange, newKind: CalloutKind) -> TextEdit? {
        let ns = text as NSString
        guard headerLineRange.location >= 0 && NSMaxRange(headerLineRange) <= ns.length else { return nil }
        let line = ns.substring(with: headerLineRange)
        guard let regex = try? NSRegularExpression(pattern: #"\[![A-Za-z]+\]"#),
              let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else {
            return nil
        }
        let targetRange = NSRange(location: headerLineRange.location + match.range.location, length: match.range.length)
        let replacement = "[!\(newKind.rawValue)]"
        return TextEdit(
            replaceRange: targetRange,
            replacement: replacement,
            newSelection: NSRange(location: targetRange.location + (replacement as NSString).length, length: 0)
        )
    }

    /// When `selection` is non-empty and `urlString` is a valid `http://` or `https://` URL,
    /// replaces the selection with `[selected](url)`. Returns `nil` otherwise.
    public static func pasteURLOntoSelection(urlString: String, in text: String, selection: NSRange) -> TextEdit? {
        guard selection.length > 0 else { return nil }
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace }),
              let parsed = URL(string: trimmed),
              let scheme = parsed.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = parsed.host,
              !host.isEmpty else {
            return nil
        }

        let ns = text as NSString
        let safeLoc = min(max(0, selection.location), ns.length)
        let safeLen = min(selection.length, ns.length - safeLoc)
        guard safeLen > 0 else { return nil }
        let safeRange = NSRange(location: safeLoc, length: safeLen)
        let selected = ns.substring(with: safeRange)
        let replacement = "[\(selected)](\(trimmed))"
        let newCaret = safeLoc + (replacement as NSString).length
        return TextEdit(
            replaceRange: safeRange,
            replacement: replacement,
            newSelection: NSRange(location: newCaret, length: 0)
        )
    }

    /// Clean HTML/RTF-derived HTML to Markdown converter preserving headings, bold, italic,
    /// strikethrough, inline/fenced code, links, ordered & unordered lists, and blockquotes.
    public static func richTextToMarkdown(html: String) -> String {
        var s = html
        // Remove <head>, <script>, <style> blocks completely (macOS RTF-to-HTML emits a full <head><style>...)
        s = replaceRegexCI(s, #"<(head|script|style)[^>]*>[\s\S]*?</\1>"#, "")
        s = replaceRegexCI(s, #"<!--[\s\S]*?-->"#, "")

        // Extract <pre><code>...</code></pre> or <pre>...</pre> into fenced code placeholders so inner whitespace is preserved
        var codePlaceholders: [(token: String, markdown: String)] = []
        if let preRegex = try? NSRegularExpression(pattern: #"<pre[^>]*>(?:\s*<code(?:\s+[^>]*class=["'][^"']*language-([A-Za-z0-9_+-]+)[^"']*["'])?[^>]*>)?([\s\S]*?)(?:</code>\s*)?</pre>"#, options: [.caseInsensitive]) {
            let matches = preRegex.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length))
            var ns = s as NSString
            for (idx, m) in matches.enumerated().reversed() {
                let lang = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : ""
                var codeBody = ns.substring(with: m.range(at: 2))
                codeBody = replaceRegexCI(codeBody, #"<br\s*/?>"#, "\n")
                codeBody = replaceRegexCI(codeBody, #"<[^>]+>"#, "")
                codeBody = decodeHTMLEntities(codeBody)
                if codeBody.hasPrefix("\n") { codeBody.removeFirst() }
                if codeBody.hasSuffix("\n") { codeBody.removeLast() }
                let token = "@@ENGRAM_CODE_BLOCK_\(idx)@@"
                let md = "\n\n```\(lang)\n\(codeBody)\n```\n\n"
                codePlaceholders.append((token, md))
                ns = ns.replacingCharacters(in: m.range, with: token) as NSString
            }
            s = ns as String
        }

        // Convert blockquotes (handle nested inner paragraphs/breaks by prefixing each line with `> `)
        if let bqRegex = try? NSRegularExpression(pattern: #"<blockquote[^>]*>([\s\S]*?)</blockquote>"#, options: [.caseInsensitive]) {
            for _ in 0..<4 {
                let matches = bqRegex.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length))
                if matches.isEmpty { break }
                var ns = s as NSString
                for m in matches.reversed() {
                    let innerHTML = ns.substring(with: m.range(at: 1))
                    let innerMD = convertHTMLFragmentToMarkdown(innerHTML)
                    let quoted = innerMD
                        .components(separatedBy: "\n")
                        .map { line in line.isEmpty ? ">" : "> \(line)" }
                        .joined(separator: "\n")
                    ns = ns.replacingCharacters(in: m.range, with: "\n\n\(quoted)\n\n") as NSString
                }
                s = ns as String
            }
        }

        s = convertHTMLFragmentToMarkdown(s)

        for (token, md) in codePlaceholders {
            s = s.replacingOccurrences(of: token, with: md)
        }

        // Collapse excessive blank lines and trim
        s = replaceRegexCI(s, #"[ \t]+\n"#, "\n")
        s = replaceRegexCI(s, #"\n{3,}"#, "\n\n")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func convertHTMLFragmentToMarkdown(_ input: String) -> String {
        var s = input
        // Normalize newlines inside HTML source to spaces except around block tags
        s = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")

        // Ordered and unordered lists (innermost first to preserve numbering & indentation)
        s = convertHTMLLists(s)

        // Headings h1...h6
        for level in 1...6 {
            let hashes = String(repeating: "#", count: level)
            s = replaceRegexCI(s, #"<h\#(level)[^>]*>([\s\S]*?)</h\#(level)>"#, "\n\n\(hashes) $1\n\n")
        }

        // Horizontal rules
        s = replaceRegexCI(s, #"<hr\s*/?>"#, "\n\n---\n\n")

        // Links (double or single quoted href)
        s = replaceRegexCI(s, #"<a[^>]*href="([^"]+)"[^>]*>([\s\S]*?)</a>"#, "[$2]($1)")
        s = replaceRegexCI(s, #"<a[^>]*href='([^']+)'[^>]*>([\s\S]*?)</a>"#, "[$2]($1)")

        // Inline styles from RTF/Cocoa HTML spans (`font-weight: bold` / `font-style: italic`)
        s = replaceRegexCI(s, #"<span[^>]*style="[^"]*font-weight\s*:\s*(?:bold|[6-9]00)[^"]*"[^>]*>([\s\S]*?)</span>"#, "**$1**")
        s = replaceRegexCI(s, #"<span[^>]*style="[^"]*font-style\s*:\s*italic[^"]*"[^>]*>([\s\S]*?)</span>"#, "*$1*")

        // Inline semantic tags
        s = replaceRegexCI(s, #"<code[^>]*>([\s\S]*?)</code>"#, "`$1`")
        s = replaceRegexCI(s, #"<(strong|b)(?:\s[^>]*)?>([\s\S]*?)</\1>"#, "**$2**")
        s = replaceRegexCI(s, #"<(em|i)(?:\s[^>]*)?>([\s\S]*?)</\1>"#, "*$2*")
        s = replaceRegexCI(s, #"<(del|s|strike)(?:\s[^>]*)?>([\s\S]*?)</\1>"#, "~~$2~~")

        // Line breaks & paragraph/div boundaries
        s = replaceRegexCI(s, #"<br\s*/?>"#, "\n")
        s = replaceRegexCI(s, #"</(p|div|tr)>"#, "\n\n")
        s = replaceRegexCI(s, #"<(p|div)(?:\s[^>]*)?>"#, "")

        // Strip all remaining tags
        s = replaceRegexCI(s, #"<[^>]+>"#, "")
        s = decodeHTMLEntities(s)
        // Clean lines with accidental leading spaces before markdown syntax
        let cleanedLines = s.components(separatedBy: "\n").map { line -> String in
            let t = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("#") || t.hasPrefix(">") {
                // Keep list indentation for nested lists
                if line.hasPrefix("  ") && (t.hasPrefix("- ") || t.first?.isNumber == true) {
                    return line
                }
                return t
            }
            return line
        }
        return cleanedLines.joined(separator: "\n")
    }

    private static func convertHTMLLists(_ input: String) -> String {
        var s = input
        // Repeatedly transform innermost <ul>...</ul> and <ol>...</ol> blocks (no nested <ul/<ol inside)
        let pattern = #"<(ul|ol)[^>]*>((?:(?!</?(?:ul|ol)\b)[\s\S])*?)</\1>"#
        guard let listRegex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let liRegex = try? NSRegularExpression(pattern: #"<li[^>]*>([\s\S]*?)</li>"#, options: [.caseInsensitive]) else {
            return s
        }

        for _ in 0..<8 {
            let matches = listRegex.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length))
            if matches.isEmpty { break }
            var ns = s as NSString
            for m in matches.reversed() {
                let tag = ns.substring(with: m.range(at: 1)).lowercased()
                let body = ns.substring(with: m.range(at: 2))
                let isOrdered = (tag == "ol")
                let liMatches = liRegex.matches(in: body, range: NSRange(location: 0, length: (body as NSString).length))
                var lines: [String] = []
                for (idx, lm) in liMatches.enumerated() {
                    let rawItem = (body as NSString).substring(with: lm.range(at: 1))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let itemLines = rawItem.components(separatedBy: "\n")
                    let prefix = isOrdered ? "\(idx + 1). " : "- "
                    if let first = itemLines.first {
                        lines.append(prefix + first.trimmingCharacters(in: .whitespaces))
                        for cont in itemLines.dropFirst() {
                            if !cont.trimmingCharacters(in: .whitespaces).isEmpty {
                                lines.append("  " + cont)
                            }
                        }
                    }
                }
                let rendered = "\n" + lines.joined(separator: "\n") + "\n"
                ns = ns.replacingCharacters(in: m.range, with: rendered) as NSString
            }
            s = ns as String
        }
        return s
    }

    private static func decodeHTMLEntities(_ input: String) -> String {
        var s = input
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")

        if let numRegex = try? NSRegularExpression(pattern: #"&#(x?[0-9A-Fa-f]+);"#) {
            let matches = numRegex.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length))
            var ns = s as NSString
            for m in matches.reversed() {
                let code = ns.substring(with: m.range(at: 1))
                let value: UInt32?
                if code.lowercased().hasPrefix("x") {
                    value = UInt32(code.dropFirst(), radix: 16)
                } else {
                    value = UInt32(code, radix: 10)
                }
                if let v = value, let scalar = UnicodeScalar(v) {
                    ns = ns.replacingCharacters(in: m.range, with: String(scalar)) as NSString
                }
            }
            s = ns as String
        }
        return s
    }

    private static func replaceRegexCI(_ s: String, _ pattern: String, _ template: String) -> String {
        guard let r = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return s }
        return r.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }

    private static func lineTextWithoutNewline(ns: NSString, range: NSRange) -> String {
        let s = ns.substring(with: range)
        return s.hasSuffix("\n") ? String(s.dropLast()) : s
    }
}
