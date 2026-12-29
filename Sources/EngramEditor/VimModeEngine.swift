import Foundation
import EngramCore

/// Active editing mode for the Vim modal state machine.
public enum VimMode: Sendable, Equatable {
    case normal
    case insert
    case visual
}

/// Visual cursor representation for Vim mode (communicated exclusively via cursor shape, no status bar).
public enum VimCursorStyle: Sendable, Equatable {
    case block
    case bar
}

/// Action emitted by `VimModeEngine` in response to a keystroke.
public enum VimAction: Sendable, Equatable {
    case moveCursor(NSRange)
    case setSelection(NSRange)
    case edit(TextEdit)
    case enterMode(VimMode)
    case yank(String)
    case undo
    case openSearch
    case none
    case passThrough
}

/// Pure-Swift modal Vim state machine for `EngramTextView`.
/// Supports Normal, Insert, and Visual modes, numeric count prefixes, motions,
/// line/character operators, and an internal yank/delete register.
public final class VimModeEngine: @unchecked Sendable {
    private let lock = NSLock()

    private var _mode: VimMode
    private var _register: String = ""
    private var _registerIsLinewise: Bool = false

    private var countBuffer: String = ""
    private var pendingOperator: Character? = nil
    private var pendingCount: Int? = nil
    private var visualAnchor: Int? = nil
    private var visualHead: Int? = nil
    private var lastVisualRange: NSRange? = nil
    private var preferredColumn: Int? = nil

    public init(initialMode: VimMode = .normal) {
        self._mode = initialMode
    }

    public var mode: VimMode {
        lock.withLock { _mode }
    }

    public var register: String {
        lock.withLock { _register }
    }

    public var registerIsLinewise: Bool {
        lock.withLock { _registerIsLinewise }
    }

    /// Block cursor in Normal and Visual modes, thin bar in Insert mode.
    public var cursorStyle: VimCursorStyle {
        lock.withLock { _mode == .insert ? .bar : .block }
    }

    public func reset(to mode: VimMode = .normal) {
        lock.withLock {
            _mode = mode
            clearPendingUnlocked()
            clearVisualStateUnlocked()
            preferredColumn = nil
        }
    }

    public func setRegister(_ content: String, linewise: Bool = false) {
        lock.withLock {
            _register = content
            _registerIsLinewise = linewise
        }
    }

    /// Processes a single key event against `text` and UTF-16 `selection`, returning the resulting `VimAction`.
    public func handleKey(
        _ key: String,
        isEscape: Bool = false,
        hasCommandOrControl: Bool = false,
        in text: String,
        selection: NSRange
    ) -> VimAction {
        lock.withLock {
            let escapePressed = isEscape || key == "\u{1B}" || key == "Escape"

            if hasCommandOrControl && !escapePressed {
                return .passThrough
            }

            switch _mode {
            case .insert:
                if escapePressed {
                    _mode = .normal
                    clearPendingUnlocked()
                    clearVisualStateUnlocked()
                    preferredColumn = nil
                    return .enterMode(.normal)
                }
                return .passThrough

            case .normal:
                if escapePressed {
                    clearPendingUnlocked()
                    preferredColumn = nil
                    return .none
                }
                return handleNormalKeyUnlocked(key, in: text, selection: selection)

            case .visual:
                if escapePressed {
                    _mode = .normal
                    clearPendingUnlocked()
                    clearVisualStateUnlocked()
                    preferredColumn = nil
                    return .enterMode(.normal)
                }
                return handleVisualKeyUnlocked(key, in: text, selection: selection)
            }
        }
    }

    // MARK: - Normal Mode

    private func handleNormalKeyUnlocked(_ key: String, in text: String, selection: NSRange) -> VimAction {
        guard key.count == 1, let ch = key.first else {
            clearPendingUnlocked()
            return .none
        }

        // Numeric count prefix accumulation (`1`..`9`, or `0` when a count is already in progress)
        if ch.isASCII && ch.isNumber {
            if ch != "0" || !countBuffer.isEmpty {
                if countBuffer.count < 5 {
                    countBuffer.append(ch)
                }
                return .none
            }
        }

        let ns = text as NSString
        let lines = parseLines(ns: ns)
        let pos = clampNormalPosition(selection.location, ns: ns, lines: lines)

        // Pending two-key sequences (`gg`, `dd`, `yy`, or operator+motion)
        if let pending = pendingOperator {
            let opCount = pendingCount ?? 1
            let motionCount = parseCountBuffer(defaultValue: 1)
            let hasExplicit = pendingCount != nil || !countBuffer.isEmpty
            let totalCount = min(10_000, opCount * motionCount)
            clearPendingUnlocked()

            switch pending {
            case "g":
                if ch == "g" {
                    preferredColumn = nil
                    guard !lines.isEmpty else { return .moveCursor(NSRange(location: 0, length: 0)) }
                    let targetIdx = hasExplicit ? min(lines.count - 1, max(0, totalCount - 1)) : 0
                    return .moveCursor(NSRange(location: lines[targetIdx].start, length: 0))
                }
                return .none

            case "d":
                if ch == "d" {
                    preferredColumn = nil
                    return deleteLinesUnlocked(count: totalCount, fromPos: pos, ns: ns, lines: lines)
                }
                if let range = operatorMotionRange(ch, count: totalCount, pos: pos, ns: ns, lines: lines) {
                    preferredColumn = nil
                    let deleted = ns.substring(with: range)
                    _register = deleted
                    _registerIsLinewise = false
                    let newLoc = min(range.location, max(0, ns.length - range.length))
                    return .edit(TextEdit(
                        replaceRange: range,
                        replacement: "",
                        newSelection: NSRange(location: newLoc, length: 0)
                    ))
                }
                return .none

            case "y":
                if ch == "y" {
                    return yankLinesUnlocked(count: totalCount, fromPos: pos, ns: ns, lines: lines)
                }
                if let range = operatorMotionRange(ch, count: totalCount, pos: pos, ns: ns, lines: lines) {
                    let yanked = ns.substring(with: range)
                    _register = yanked
                    _registerIsLinewise = false
                    return .yank(yanked)
                }
                return .none

            default:
                return .none
            }
        }

        // Start of multi-key sequence
        if ch == "g" || ch == "d" || ch == "y" {
            pendingOperator = ch
            pendingCount = countBuffer.isEmpty ? nil : parseCountBuffer(defaultValue: 1)
            countBuffer = ""
            return .none
        }

        let hasExplicitCount = !countBuffer.isEmpty
        let count = parseCountBuffer(defaultValue: 1)
        countBuffer = ""

        // Motions
        if let nextPos = applyMotionUnlocked(ch, count: count, hasExplicitCount: hasExplicitCount, pos: pos, ns: ns, lines: lines) {
            return .moveCursor(NSRange(location: nextPos, length: 0))
        }

        guard !lines.isEmpty else { return .none }
        let lineIdx = lineIndex(for: pos, in: lines)
        let line = lines[lineIdx]

        // Mode entries & edits
        switch ch {
        case "i":
            preferredColumn = nil
            _mode = .insert
            return .enterMode(.insert)

        case "a":
            preferredColumn = nil
            _mode = .insert
            guard line.contentLength > 0, pos < line.contentEnd, pos < ns.length else {
                return .moveCursor(NSRange(location: line.start, length: 0))
            }
            let seq = ns.rangeOfComposedCharacterSequence(at: pos)
            let target = min(line.contentEnd, NSMaxRange(seq))
            return .moveCursor(NSRange(location: target, length: 0))

        case "I":
            preferredColumn = nil
            _mode = .insert
            let target = firstNonWhitespace(on: line, ns: ns)
            return .moveCursor(NSRange(location: target, length: 0))

        case "A":
            preferredColumn = nil
            _mode = .insert
            return .moveCursor(NSRange(location: line.contentEnd, length: 0))

        case "o":
            preferredColumn = nil
            _mode = .insert
            let insertAt = line.contentEnd
            return .edit(TextEdit(
                replaceRange: NSRange(location: insertAt, length: 0),
                replacement: "\n",
                newSelection: NSRange(location: insertAt + 1, length: 0)
            ))

        case "O":
            preferredColumn = nil
            _mode = .insert
            let insertAt = line.start
            return .edit(TextEdit(
                replaceRange: NSRange(location: insertAt, length: 0),
                replacement: "\n",
                newSelection: NSRange(location: insertAt, length: 0)
            ))

        case "v":
            preferredColumn = nil
            _mode = .visual
            visualAnchor = pos
            visualHead = pos
            lastVisualRange = selection
            return .enterMode(.visual)

        case "x":
            preferredColumn = nil
            guard line.contentLength > 0, pos < line.contentEnd, pos < ns.length else { return .none }
            var delEnd = pos
            for _ in 0..<max(1, count) {
                guard delEnd < line.contentEnd, delEnd < ns.length else { break }
                let seq = ns.rangeOfComposedCharacterSequence(at: delEnd)
                let next = min(line.contentEnd, NSMaxRange(seq))
                if next <= delEnd { break }
                delEnd = next
            }
            let delLen = delEnd - pos
            guard delLen > 0 else { return .none }
            let range = NSRange(location: pos, length: delLen)
            _register = ns.substring(with: range)
            _registerIsLinewise = false
            let newLoc: Int
            if delEnd < line.contentEnd {
                newLoc = pos
            } else if pos > line.start {
                let prevSeq = ns.rangeOfComposedCharacterSequence(at: pos - 1)
                newLoc = max(line.start, prevSeq.location)
            } else {
                newLoc = line.start
            }
            return .edit(TextEdit(
                replaceRange: range,
                replacement: "",
                newSelection: NSRange(location: newLoc, length: 0)
            ))

        case "p":
            preferredColumn = nil
            return pasteRegisterUnlocked(count: count, pos: pos, ns: ns, line: line)

        case "u":
            preferredColumn = nil
            return .undo

        case "/":
            preferredColumn = nil
            return .openSearch

        default:
            return .none
        }
    }

    // MARK: - Visual Mode

    private func handleVisualKeyUnlocked(_ key: String, in text: String, selection: NSRange) -> VimAction {
        guard key.count == 1, let ch = key.first else {
            clearPendingUnlocked()
            return .none
        }

        if ch.isASCII && ch.isNumber {
            if ch != "0" || !countBuffer.isEmpty {
                if countBuffer.count < 5 {
                    countBuffer.append(ch)
                }
                return .none
            }
        }

        let ns = text as NSString
        let lines = parseLines(ns: ns)

        // If external selection diverged from our last emitted visual range (e.g. mouse click/drag or note reload),
        // re-sync visualAnchor and visualHead from the incoming selection before applying motions/operators.
        let needsSync: Bool
        if let last = lastVisualRange {
            needsSync = !NSEqualRanges(selection, last)
        } else {
            needsSync = (visualAnchor == nil || visualHead == nil)
        }

        let anchor: Int
        let currentHead: Int
        if needsSync {
            preferredColumn = nil
            let syncedAnchor = clampNormalPosition(selection.location, ns: ns, lines: lines)
            let syncedHead: Int
            if selection.length > 0 && ns.length > 0 {
                let clampedEnd = min(ns.length, NSMaxRange(selection))
                if clampedEnd > syncedAnchor {
                    syncedHead = clampNormalPosition(clampedEnd - 1, ns: ns, lines: lines)
                } else {
                    syncedHead = syncedAnchor
                }
            } else {
                syncedHead = syncedAnchor
            }
            anchor = syncedAnchor
            currentHead = syncedHead
            visualAnchor = anchor
            visualHead = currentHead
            lastVisualRange = selection
        } else {
            anchor = clampNormalPosition(visualAnchor ?? selection.location, ns: ns, lines: lines)
            currentHead = clampNormalPosition(visualHead ?? anchor, ns: ns, lines: lines)
            visualAnchor = anchor
            visualHead = currentHead
        }

        if pendingOperator == "g" {
            let hasExplicit = pendingCount != nil || !countBuffer.isEmpty
            let totalCount = min(10_000, (pendingCount ?? 1) * parseCountBuffer(defaultValue: 1))
            clearPendingUnlocked()
            if ch == "g" {
                preferredColumn = nil
                guard !lines.isEmpty else { return .none }
                let targetIdx = hasExplicit ? min(lines.count - 1, max(0, totalCount - 1)) : 0
                let nextHead = lines[targetIdx].start
                visualHead = nextHead
                let range = visualRange(anchor: anchor, head: nextHead, ns: ns)
                lastVisualRange = range
                return .setSelection(range)
            }
            return .none
        }

        if ch == "g" {
            pendingOperator = "g"
            pendingCount = countBuffer.isEmpty ? nil : parseCountBuffer(defaultValue: 1)
            countBuffer = ""
            return .none
        }

        let hasExplicitCount = !countBuffer.isEmpty
        let count = parseCountBuffer(defaultValue: 1)
        countBuffer = ""

        if let nextHead = applyMotionUnlocked(ch, count: count, hasExplicitCount: hasExplicitCount, pos: currentHead, ns: ns, lines: lines) {
            visualHead = nextHead
            let range = visualRange(anchor: anchor, head: nextHead, ns: ns)
            lastVisualRange = range
            return .setSelection(range)
        }

        switch ch {
        case "v":
            _mode = .normal
            clearPendingUnlocked()
            clearVisualStateUnlocked()
            preferredColumn = nil
            return .enterMode(.normal)

        case "y":
            let range = visualRange(anchor: anchor, head: currentHead, ns: ns)
            let yanked = ns.substring(with: range)
            _register = yanked
            _registerIsLinewise = false
            _mode = .normal
            clearPendingUnlocked()
            clearVisualStateUnlocked()
            preferredColumn = nil
            return .yank(yanked)

        case "d", "x":
            let range = visualRange(anchor: anchor, head: currentHead, ns: ns)
            let deleted = ns.substring(with: range)
            _register = deleted
            _registerIsLinewise = false
            _mode = .normal
            clearPendingUnlocked()
            clearVisualStateUnlocked()
            preferredColumn = nil
            let newLoc = min(range.location, max(0, ns.length - range.length))
            return .edit(TextEdit(
                replaceRange: range,
                replacement: "",
                newSelection: NSRange(location: newLoc, length: 0)
            ))

        default:
            return .none
        }
    }

    // MARK: - Operators & Helpers

    private func deleteLinesUnlocked(count: Int, fromPos pos: Int, ns: NSString, lines: [LineInfo]) -> VimAction {
        guard !lines.isEmpty else { return .none }
        let startIdx = lineIndex(for: pos, in: lines)
        let endIdx = min(lines.count - 1, startIdx + max(1, count) - 1)

        let yankedLines = (startIdx...endIdx).map { idx -> String in
            let l = lines[idx]
            return ns.substring(with: NSRange(location: l.start, length: l.contentLength))
        }
        _register = yankedLines.joined(separator: "\n") + "\n"
        _registerIsLinewise = true

        if startIdx == 0 && endIdx == lines.count - 1 {
            return .edit(TextEdit(
                replaceRange: NSRange(location: 0, length: ns.length),
                replacement: "",
                newSelection: NSRange(location: 0, length: 0)
            ))
        }

        if endIdx < lines.count - 1 {
            let startLoc = lines[startIdx].start
            let endLoc = lines[endIdx].fullEnd
            return .edit(TextEdit(
                replaceRange: NSRange(location: startLoc, length: endLoc - startLoc),
                replacement: "",
                newSelection: NSRange(location: startLoc, length: 0)
            ))
        }

        // Deleting through the final line (with preceding line(s) remaining)
        if !lines[endIdx].hasNewline && startIdx > 0 {
            let prev = lines[startIdx - 1]
            let delStart = prev.contentEnd
            let delEnd = lines[endIdx].fullEnd
            return .edit(TextEdit(
                replaceRange: NSRange(location: delStart, length: delEnd - delStart),
                replacement: "",
                newSelection: NSRange(location: prev.start, length: 0)
            ))
        }

        let startLoc = lines[startIdx].start
        let endLoc = lines[endIdx].fullEnd
        let fallbackLoc = startIdx > 0 ? lines[startIdx - 1].start : 0
        return .edit(TextEdit(
            replaceRange: NSRange(location: startLoc, length: endLoc - startLoc),
            replacement: "",
            newSelection: NSRange(location: fallbackLoc, length: 0)
        ))
    }

    private func yankLinesUnlocked(count: Int, fromPos pos: Int, ns: NSString, lines: [LineInfo]) -> VimAction {
        guard !lines.isEmpty else { return .none }
        let startIdx = lineIndex(for: pos, in: lines)
        let endIdx = min(lines.count - 1, startIdx + max(1, count) - 1)
        let yankedLines = (startIdx...endIdx).map { idx -> String in
            let l = lines[idx]
            return ns.substring(with: NSRange(location: l.start, length: l.contentLength))
        }
        let text = yankedLines.joined(separator: "\n") + "\n"
        _register = text
        _registerIsLinewise = true
        return .yank(text)
    }

    private func pasteRegisterUnlocked(count: Int, pos: Int, ns: NSString, line: LineInfo) -> VimAction {
        guard !_register.isEmpty else { return .none }
        let repeatCount = max(1, count)

        if _registerIsLinewise {
            let trimmed = _register.hasSuffix("\n") ? String(_register.dropLast()) : _register
            let repeated = Array(repeating: trimmed, count: repeatCount).joined(separator: "\n")
            if ns.length == 0 {
                return .edit(TextEdit(
                    replaceRange: NSRange(location: 0, length: 0),
                    replacement: repeated,
                    newSelection: NSRange(location: 0, length: 0)
                ))
            }
            let insertAt = line.contentEnd
            let replacement = "\n" + repeated
            return .edit(TextEdit(
                replaceRange: NSRange(location: insertAt, length: 0),
                replacement: replacement,
                newSelection: NSRange(location: insertAt + 1, length: 0)
            ))
        } else {
            let payload = String(repeating: _register, count: repeatCount)
            let insertAt: Int
            if line.contentLength > 0, pos < line.contentEnd, pos < ns.length {
                insertAt = min(line.contentEnd, NSMaxRange(ns.rangeOfComposedCharacterSequence(at: pos)))
            } else {
                insertAt = line.start
            }
            let payloadNS = payload as NSString
            let payloadLen = payloadNS.length
            let lastCharOffset = payloadLen > 0 ? payloadNS.rangeOfComposedCharacterSequence(at: payloadLen - 1).location : 0
            let newLoc = insertAt + lastCharOffset
            return .edit(TextEdit(
                replaceRange: NSRange(location: insertAt, length: 0),
                replacement: payload,
                newSelection: NSRange(location: newLoc, length: 0)
            ))
        }
    }

    private func operatorMotionRange(_ ch: Character, count: Int, pos: Int, ns: NSString, lines: [LineInfo]) -> NSRange? {
        guard ns.length > 0, !lines.isEmpty else { return nil }
        let lineIdx = lineIndex(for: pos, in: lines)
        let line = lines[lineIdx]
        switch ch {
        case "w":
            let end = moveWordForward(from: pos, count: count, ns: ns, stopAtEnd: true)
            return end > pos ? NSRange(location: pos, length: end - pos) : nil
        case "e":
            let endPos = moveWordEnd(from: pos, count: count, ns: ns)
            let end = endPos < ns.length
                ? min(ns.length, NSMaxRange(ns.rangeOfComposedCharacterSequence(at: endPos)))
                : ns.length
            return end > pos ? NSRange(location: pos, length: end - pos) : nil
        case "b":
            let start = moveWordBackward(from: pos, count: count, ns: ns)
            return pos > start ? NSRange(location: start, length: pos - start) : nil
        case "$":
            let end = line.contentEnd
            return end > pos ? NSRange(location: pos, length: end - pos) : nil
        case "0":
            let start = line.start
            return pos > start ? NSRange(location: start, length: pos - start) : nil
        default:
            return nil
        }
    }

    private func applyMotionUnlocked(
        _ ch: Character,
        count: Int,
        hasExplicitCount: Bool,
        pos: Int,
        ns: NSString,
        lines: [LineInfo]
    ) -> Int? {
        guard !lines.isEmpty else { return nil }
        let lineIdx = lineIndex(for: pos, in: lines)
        let line = lines[lineIdx]

        switch ch {
        case "h":
            preferredColumn = nil
            return stepLeft(from: pos, count: count, on: line, ns: ns)

        case "l":
            preferredColumn = nil
            return stepRight(from: pos, count: count, on: line, ns: ns)

        case "j":
            let col = preferredColumn ?? max(0, pos - line.start)
            preferredColumn = col
            let targetIdx = min(lines.count - 1, lineIdx + count)
            let target = lines[targetIdx]
            return positionAtColumn(col, on: target, ns: ns)

        case "k":
            let col = preferredColumn ?? max(0, pos - line.start)
            preferredColumn = col
            let targetIdx = max(0, lineIdx - count)
            let target = lines[targetIdx]
            return positionAtColumn(col, on: target, ns: ns)

        case "0":
            preferredColumn = nil
            return line.start

        case "$":
            preferredColumn = nil
            return lastCharStart(on: line, ns: ns)

        case "w":
            preferredColumn = nil
            return moveWordForward(from: pos, count: count, ns: ns, stopAtEnd: false)

        case "b":
            preferredColumn = nil
            return moveWordBackward(from: pos, count: count, ns: ns)

        case "e":
            preferredColumn = nil
            return moveWordEnd(from: pos, count: count, ns: ns)

        case "G":
            preferredColumn = nil
            let targetIdx = hasExplicitCount
                ? min(lines.count - 1, max(0, count - 1))
                : max(0, lines.count - 1)
            return lines[targetIdx].start

        default:
            return nil
        }
    }

    // MARK: - Word & Line Geometry

    private struct LineInfo {
        let start: Int
        let contentEnd: Int
        let fullEnd: Int
        let hasNewline: Bool

        var contentLength: Int { contentEnd - start }
    }

    private enum CharClass {
        case word
        case whitespace
        case punctuation
    }

    private func parseLines(ns: NSString) -> [LineInfo] {
        var result: [LineInfo] = []
        var loc = 0
        while loc < ns.length {
            let r = ns.lineRange(for: NSRange(location: loc, length: 0))
            let fullEnd = NSMaxRange(r)
            guard fullEnd > loc else { break }
            let hasNL = fullEnd > r.location && ns.character(at: fullEnd - 1) == 0x0A
            let contentEnd = hasNL ? fullEnd - 1 : fullEnd
            result.append(LineInfo(start: r.location, contentEnd: contentEnd, fullEnd: fullEnd, hasNewline: hasNL))
            loc = fullEnd
        }
        if result.isEmpty {
            result.append(LineInfo(start: 0, contentEnd: 0, fullEnd: 0, hasNewline: false))
        }
        return result
    }

    private func lineIndex(for location: Int, in lines: [LineInfo]) -> Int {
        guard !lines.isEmpty else { return 0 }
        for (idx, line) in lines.enumerated() {
            if location < line.fullEnd || (location == line.start && line.fullEnd == line.start) {
                return idx
            }
        }
        return lines.count - 1
    }

    private func clampNormalPosition(_ location: Int, ns: NSString, lines: [LineInfo]) -> Int {
        guard ns.length > 0, !lines.isEmpty else { return 0 }
        let clamped = min(max(0, location), ns.length)
        let idx = lineIndex(for: clamped, in: lines)
        let line = lines[idx]
        if line.contentLength == 0 {
            return line.start
        }
        let raw = min(max(line.start, clamped), line.contentEnd - 1)
        let seq = ns.rangeOfComposedCharacterSequence(at: raw)
        return max(line.start, seq.location)
    }

    private func lastCharStart(on line: LineInfo, ns: NSString) -> Int {
        guard line.contentLength > 0, line.contentEnd > line.start, line.contentEnd - 1 < ns.length else {
            return line.start
        }
        let seq = ns.rangeOfComposedCharacterSequence(at: line.contentEnd - 1)
        return max(line.start, seq.location)
    }

    private func positionAtColumn(_ col: Int, on line: LineInfo, ns: NSString) -> Int {
        guard line.contentLength > 0, ns.length > 0 else { return line.start }
        let raw = min(line.start + max(0, col), line.contentEnd - 1)
        let seq = ns.rangeOfComposedCharacterSequence(at: raw)
        return max(line.start, seq.location)
    }

    private func stepLeft(from pos: Int, count: Int, on line: LineInfo, ns: NSString) -> Int {
        guard line.contentLength > 0, ns.length > 0 else { return line.start }
        var cur = max(line.start, min(pos, lastCharStart(on: line, ns: ns)))
        for _ in 0..<max(1, count) {
            guard cur > line.start else { break }
            let prevIdx = cur - 1
            guard prevIdx >= 0, prevIdx < ns.length else { break }
            let seq = ns.rangeOfComposedCharacterSequence(at: prevIdx)
            cur = max(line.start, seq.location)
        }
        return cur
    }

    private func stepRight(from pos: Int, count: Int, on line: LineInfo, ns: NSString) -> Int {
        guard line.contentLength > 0, ns.length > 0 else { return line.start }
        let maxPos = lastCharStart(on: line, ns: ns)
        var cur = max(line.start, min(pos, maxPos))
        for _ in 0..<max(1, count) {
            guard cur < maxPos, cur < ns.length else { break }
            let seq = ns.rangeOfComposedCharacterSequence(at: cur)
            let next = NSMaxRange(seq)
            if next <= cur || next > maxPos {
                cur = maxPos
                break
            }
            cur = next
        }
        return cur
    }

    private func firstNonWhitespace(on line: LineInfo, ns: NSString) -> Int {
        var i = line.start
        while i < line.contentEnd {
            let u = ns.character(at: i)
            if u != 0x20 && u != 0x09 {
                return i
            }
            i += 1
        }
        return line.start
    }

    private func visualRange(anchor: Int, head: Int, ns: NSString) -> NSRange {
        guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
        let lowRaw = min(max(0, min(anchor, head)), ns.length - 1)
        let highRaw = min(max(0, max(anchor, head)), ns.length - 1)
        let low = ns.rangeOfComposedCharacterSequence(at: lowRaw).location
        let high = min(ns.length, NSMaxRange(ns.rangeOfComposedCharacterSequence(at: highRaw)))
        return NSRange(location: low, length: max(0, high - low))
    }

    private func nextComposedIndex(after index: Int, ns: NSString) -> Int {
        guard index >= 0, index < ns.length else { return ns.length }
        let seq = ns.rangeOfComposedCharacterSequence(at: index)
        return min(ns.length, max(index + 1, NSMaxRange(seq)))
    }

    private func prevComposedIndex(before index: Int, ns: NSString) -> Int {
        guard index > 0, ns.length > 0 else { return 0 }
        let probe = min(index - 1, ns.length - 1)
        let seq = ns.rangeOfComposedCharacterSequence(at: probe)
        return max(0, min(index - 1, seq.location))
    }

    private func charClass(at index: Int, ns: NSString) -> CharClass {
        let u = ns.character(at: index)
        if u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D {
            return .whitespace
        }
        if u == 0x5F { // '_'
            return .word
        }
        if let scalar = UnicodeScalar(u), CharacterSet.alphanumerics.contains(scalar) {
            return .word
        }
        return .punctuation
    }

    private func moveWordForward(from pos: Int, count: Int, ns: NSString, stopAtEnd: Bool) -> Int {
        guard ns.length > 0 else { return 0 }
        var idx = ns.rangeOfComposedCharacterSequence(at: min(max(0, pos), ns.length - 1)).location
        for _ in 0..<max(1, count) {
            let cls = charClass(at: idx, ns: ns)
            if cls != .whitespace {
                while idx < ns.length && charClass(at: idx, ns: ns) == cls {
                    idx = nextComposedIndex(after: idx, ns: ns)
                }
            }
            while idx < ns.length && charClass(at: idx, ns: ns) == .whitespace {
                idx = nextComposedIndex(after: idx, ns: ns)
            }
            if idx >= ns.length {
                return stopAtEnd ? ns.length : ns.rangeOfComposedCharacterSequence(at: ns.length - 1).location
            }
        }
        return idx
    }

    private func moveWordBackward(from pos: Int, count: Int, ns: NSString) -> Int {
        guard ns.length > 0 else { return 0 }
        var idx = ns.rangeOfComposedCharacterSequence(at: min(max(0, pos), ns.length - 1)).location
        for _ in 0..<max(1, count) {
            if idx <= 0 { return 0 }
            idx = prevComposedIndex(before: idx, ns: ns)
            while idx > 0 && charClass(at: idx, ns: ns) == .whitespace {
                idx = prevComposedIndex(before: idx, ns: ns)
            }
            let cls = charClass(at: idx, ns: ns)
            while idx > 0 {
                let prev = prevComposedIndex(before: idx, ns: ns)
                if charClass(at: prev, ns: ns) == cls {
                    idx = prev
                } else {
                    break
                }
            }
        }
        return idx
    }

    private func moveWordEnd(from pos: Int, count: Int, ns: NSString) -> Int {
        guard ns.length > 0 else { return 0 }
        let lastStart = ns.rangeOfComposedCharacterSequence(at: ns.length - 1).location
        var idx = ns.rangeOfComposedCharacterSequence(at: min(max(0, pos), ns.length - 1)).location
        for _ in 0..<max(1, count) {
            if idx >= lastStart { return lastStart }
            idx = nextComposedIndex(after: idx, ns: ns)
            if idx >= ns.length { return lastStart }
            while idx < lastStart && charClass(at: idx, ns: ns) == .whitespace {
                idx = nextComposedIndex(after: idx, ns: ns)
            }
            let cls = charClass(at: idx, ns: ns)
            while idx < lastStart {
                let next = nextComposedIndex(after: idx, ns: ns)
                if next < ns.length && charClass(at: next, ns: ns) == cls {
                    idx = next
                } else {
                    break
                }
            }
        }
        return idx
    }

    private func parseCountBuffer(defaultValue: Int) -> Int {
        guard !countBuffer.isEmpty, let value = Int(countBuffer), value > 0 else {
            return defaultValue
        }
        return min(10_000, value)
    }

    private func clearPendingUnlocked() {
        countBuffer = ""
        pendingOperator = nil
        pendingCount = nil
    }

    private func clearVisualStateUnlocked() {
        visualAnchor = nil
        visualHead = nil
        lastVisualRange = nil
    }
}
