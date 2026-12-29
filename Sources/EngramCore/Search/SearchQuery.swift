import Foundation

/// Complete Bear-compatible Search Query AST & SQLite/FTS5 Compiler.
public struct SearchQuery: Sendable, Equatable {
    public indirect enum Expr: Sendable, Equatable {
        case and([Expr])
        case or([Expr])
        case not(Expr)
        case word(String)
        case phrase(String)
        case tag(path: String, mode: TagMatchMode)
        case special(SpecialFilter)
        case date(field: DateField, op: DateOp, range: DateRangeMs)
        case property(key: String, value: String?)
        case titleOnly(Expr)
        case ocrOnly(Expr)
    }

    public enum TagMatchMode: Sendable, Equatable {
        case withChildren   // #tag
        case exact          // !#tag
        case childrenOnly   // #tag/*
        case anyDepthLeaf   // #*/name
    }

    public enum DateField: Sendable, Equatable {
        case modified // @date, @today, @yesterday, @lastXdays
        case created  // @cdate, @ctoday, @cyesterday, @createdXdays
    }

    public enum DateOp: Sendable, Equatable {
        case within
        case before
        case after
        case onOrBefore
        case onOrAfter
    }

    public struct DateRangeMs: Sendable, Equatable {
        public var startMs: Int64
        public var endMs: Int64 // exclusive
        public init(startMs: Int64, endMs: Int64) {
            self.startMs = startMs
            self.endMs = endMs
        }
    }

    public enum SpecialFilter: Sendable, Equatable {
        case todo
        case done
        case task
        case pinned
        case tagged
        case untagged
        case readOnly
        case locked
        case code
        case wikilinks
        case backlinks
        case untitled
        case empty
        case images
        case files
        case attachments
    }

    public var raw: String
    public var root: Expr?
    /// Plain positive text terms / phrases for highlighting in the active note editor.
    public var highlightTerms: [String]

    public init(raw: String, root: Expr?, highlightTerms: [String]) {
        self.raw = raw
        self.root = root
        self.highlightTerms = highlightTerms
    }

    public var isEmpty: Bool { root == nil }

    // MARK: - Parser

    public static func parse(_ input: String, now: Date = Date(), calendar: Calendar = .current) -> SearchQuery {
        let tokens = tokenize(input)
        if tokens.isEmpty {
            return SearchQuery(raw: input, root: nil, highlightTerms: [])
        }

        // Split on top-level `OR` (case-insensitive)
        var orBranches: [[Token]] = [[]]
        for tok in tokens {
            if case let .raw(word) = tok, word.lowercased() == "or", !orBranches[orBranches.count - 1].isEmpty {
                orBranches.append([])
            } else {
                orBranches[orBranches.count - 1].append(tok)
            }
        }
        orBranches = orBranches.filter { !$0.isEmpty }

        var highlights: [String] = []
        var compiledBranches: [Expr] = []

        for branch in orBranches {
            var andItems: [Expr] = []
            var titleMode = false
            var ocrMode = false

            for tok in branch {
                switch tok {
                case let .phrase(p, negated):
                    if p.isEmpty { continue }
                    let base: Expr = .phrase(p)
                    let wrapped = wrapScope(base, titleMode: titleMode, ocrMode: ocrMode)
                    if negated {
                        andItems.append(.not(wrapped))
                    } else {
                        highlights.append(p)
                        andItems.append(wrapped)
                    }
                case let .multiTag(path, negated, exact):
                    let expr = parseTagExpr(raw: path, exact: exact)
                    andItems.append(negated ? .not(expr) : expr)
                case let .raw(word):
                    var negated = false
                    var w = word
                    if w.hasPrefix("-") && w.count > 1 {
                        negated = true
                        w = String(w.dropFirst())
                    }

                    // Special modifiers @title / @ocr switch text search mode
                    let lower = w.lowercased()
                    if !negated && lower == "@title" {
                        titleMode = true
                        continue
                    }
                    if !negated && lower == "@ocr" {
                        ocrMode = true
                        continue
                    }

                    if w.hasPrefix("!#") && w.count > 2 {
                        let expr = parseTagExpr(raw: String(w.dropFirst(2)), exact: true)
                        andItems.append(negated ? .not(expr) : expr)
                        continue
                    }

                    if w.hasPrefix("#") && w.count > 1 {
                        let expr = parseTagExpr(raw: String(w.dropFirst(1)), exact: false)
                        andItems.append(negated ? .not(expr) : expr)
                        continue
                    }

                    if w.hasPrefix("@") {
                        if let specialExpr = parseAtOperator(w, now: now, calendar: calendar) {
                            andItems.append(negated ? .not(specialExpr) : specialExpr)
                            continue
                        }
                        // Unknown @word is searched as plain text
                    }

                    if let propExpr = parsePropertyToken(w) {
                        andItems.append(negated ? .not(propExpr) : propExpr)
                        continue
                    }

                    let base: Expr = .word(w)
                    let wrapped = wrapScope(base, titleMode: titleMode, ocrMode: ocrMode)
                    if negated {
                        andItems.append(.not(wrapped))
                    } else {
                        highlights.append(w)
                        andItems.append(wrapped)
                    }
                }
            }

            if andItems.count == 1 {
                compiledBranches.append(andItems[0])
            } else if andItems.count > 1 {
                compiledBranches.append(.and(andItems))
            }
        }

        let root: Expr?
        if compiledBranches.isEmpty {
            root = nil
        } else if compiledBranches.count == 1 {
            root = compiledBranches[0]
        } else {
            root = .or(compiledBranches)
        }

        return SearchQuery(raw: input, root: root, highlightTerms: highlights)
    }

    private static func wrapScope(_ expr: Expr, titleMode: Bool, ocrMode: Bool) -> Expr {
        if ocrMode { return .ocrOnly(expr) }
        if titleMode { return .titleOnly(expr) }
        return expr
    }

    // MARK: - Tokenizer

    private enum Token {
        case raw(String)
        case phrase(String, negated: Bool)
        case multiTag(String, negated: Bool, exact: Bool)
    }

    private static func tokenize(_ input: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(input)
        let n = chars.count
        var i = 0

        while i < n {
            while i < n && chars[i].isWhitespace { i += 1 }
            if i >= n { break }

            // Check optional leading '-' or '!'
            let negated = (chars[i] == "-" && i + 1 < n && !chars[i + 1].isWhitespace)
            let checkIdx = negated ? i + 1 : i

            // Quoted phrase: "..." or -"..."
            if checkIdx < n && chars[checkIdx] == "\"" {
                var j = checkIdx + 1
                var buf = ""
                while j < n && chars[j] != "\"" {
                    buf.append(chars[j])
                    j += 1
                }
                if j < n { j += 1 }
                tokens.append(.phrase(buf, negated: negated))
                i = j
                continue
            }

            // Multi-word tag: #multi word# or !#multi word# or -#multi word#
            let isExactMulti = (checkIdx + 1 < n && chars[checkIdx] == "!" && chars[checkIdx + 1] == "#")
            let hashIdx = isExactMulti ? checkIdx + 1 : checkIdx
            if hashIdx < n && chars[hashIdx] == "#" {
                // Scan forward for a closing '#' containing a space, ending at whitespace or end-of-input
                var j = hashIdx + 1
                var sawSpace = false
                var foundClose = -1
                while j < n {
                    if chars[j] == "#" {
                        let followedByBoundary = (j + 1 >= n || chars[j + 1].isWhitespace)
                        if sawSpace && followedByBoundary && j > hashIdx + 1 && !chars[j - 1].isWhitespace && chars[j - 1] != "!" && chars[j - 1] != "-" {
                            foundClose = j
                        }
                        break
                    }
                    if chars[j] == "!" || chars[j] == "\"" {
                        break
                    }
                    if chars[j] == " " { sawSpace = true }
                    j += 1
                }
                if foundClose > hashIdx + 1 {
                    let path = String(chars[(hashIdx + 1)..<foundClose]).trimmingCharacters(in: .whitespaces)
                    tokens.append(.multiTag(path, negated: negated, exact: isExactMulti))
                    i = foundClose + 1
                    continue
                }
            }

            // @date(...) / @cdate(...) may contain spaces inside parens
            var j = i
            var parenDepth = 0
            while j < n {
                if chars[j] == "(" { parenDepth += 1 }
                else if chars[j] == ")" && parenDepth > 0 { parenDepth -= 1 }
                else if chars[j].isWhitespace && parenDepth == 0 { break }
                j += 1
            }
            let word = String(chars[i..<j])
            if !word.isEmpty {
                tokens.append(.raw(word))
            }
            i = j
        }
        return tokens
    }

    private static func parseTagExpr(raw: String, exact: Bool) -> Expr {
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if exact {
            return .tag(path: cleaned, mode: .exact)
        }
        if raw.hasPrefix("*/") {
            let leaf = String(raw.dropFirst(2)).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            return .tag(path: leaf, mode: .anyDepthLeaf)
        }
        if raw.hasSuffix("/*") {
            let parent = String(raw.dropLast(2)).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            return .tag(path: parent, mode: .childrenOnly)
        }
        return .tag(path: cleaned, mode: .withChildren)
    }

    private static func parseAtOperator(_ token: String, now: Date, calendar: Calendar) -> Expr? {
        let lower = token.lowercased()
        switch lower {
        case "@todo": return .special(.todo)
        case "@done": return .special(.done)
        case "@task": return .special(.task)
        case "@pinned": return .special(.pinned)
        case "@tagged": return .special(.tagged)
        case "@untagged": return .special(.untagged)
        case "@readonly": return .special(.readOnly)
        case "@locked": return .special(.locked)
        case "@code": return .special(.code)
        case "@wikilinks": return .special(.wikilinks)
        case "@backlinks": return .special(.backlinks)
        case "@untitled": return .special(.untitled)
        case "@empty": return .special(.empty)
        case "@images": return .special(.images)
        case "@files": return .special(.files)
        case "@attachments": return .special(.attachments)
        case "@today":
            return .date(field: .modified, op: .within, range: dayRange(offsetDays: 0, now: now, calendar: calendar))
        case "@yesterday":
            return .date(field: .modified, op: .within, range: dayRange(offsetDays: -1, now: now, calendar: calendar))
        case "@ctoday":
            return .date(field: .created, op: .within, range: dayRange(offsetDays: 0, now: now, calendar: calendar))
        case "@cyesterday":
            return .date(field: .created, op: .within, range: dayRange(offsetDays: -1, now: now, calendar: calendar))
        default:
            break
        }

        // @lastXdays / @createdXdays
        if lower.hasPrefix("@last") && lower.hasSuffix("days") {
            let mid = String(lower.dropFirst(5).dropLast(4))
            if let days = Int(mid), days > 0 {
                return .date(field: .modified, op: .within, range: rollingDaysRange(days: days, now: now, calendar: calendar))
            }
        }
        if lower.hasPrefix("@created") && lower.hasSuffix("days") {
            let mid = String(lower.dropFirst(8).dropLast(4))
            if let days = Int(mid), days > 0 {
                return .date(field: .created, op: .within, range: rollingDaysRange(days: days, now: now, calendar: calendar))
            }
        }

        // @date(...) / @cdate(...)
        if (lower.hasPrefix("@date(") || lower.hasPrefix("@cdate(")) && lower.hasSuffix(")") {
            let isCreated = lower.hasPrefix("@cdate(")
            let prefixLen = isCreated ? 7 : 6
            var arg = String(token.dropFirst(prefixLen).dropLast(1)).trimmingCharacters(in: .whitespaces)
            var op: DateOp = .within
            if arg.hasPrefix("<=") { op = .onOrBefore; arg = String(arg.dropFirst(2)) }
            else if arg.hasPrefix(">=") { op = .onOrAfter; arg = String(arg.dropFirst(2)) }
            else if arg.hasPrefix("<") { op = .before; arg = String(arg.dropFirst(1)) }
            else if arg.hasPrefix(">") { op = .after; arg = String(arg.dropFirst(1)) }
            arg = arg.trimmingCharacters(in: .whitespaces)
            if let range = parseDateSpec(arg, calendar: calendar) {
                return .date(field: isCreated ? .created : .modified, op: op, range: range)
            }
        }

        // @prop(key) or @prop(key=value) or @prop(key:value)
        if lower.hasPrefix("@prop(") && lower.hasSuffix(")") {
            let arg = String(token.dropFirst(6).dropLast(1)).trimmingCharacters(in: .whitespaces)
            if !arg.isEmpty {
                if let eq = arg.firstIndex(of: "=") {
                    let key = String(arg[..<eq]).trimmingCharacters(in: .whitespaces)
                    let val = String(arg[arg.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                    if !key.isEmpty {
                        return .property(key: key, value: val.isEmpty ? nil : val)
                    }
                } else if let colon = arg.firstIndex(of: ":") {
                    let key = String(arg[..<colon]).trimmingCharacters(in: .whitespaces)
                    let val = String(arg[arg.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if !key.isEmpty {
                        return .property(key: key, value: val.isEmpty ? nil : val)
                    }
                } else {
                    return .property(key: arg, value: nil)
                }
            }
        }

        return nil
    }

    private static func parsePropertyToken(_ token: String) -> Expr? {
        let lower = token.lowercased()
        // Explicit `prop:key=value` or `prop:key`
        if lower.hasPrefix("prop:") && token.count > 5 {
            let rest = String(token.dropFirst(5))
            if let eq = rest.firstIndex(of: "=") {
                let key = String(rest[..<eq]).trimmingCharacters(in: .whitespaces)
                let val = String(rest[rest.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty {
                    return .property(key: key, value: val.isEmpty ? nil : val)
                }
            } else {
                let key = rest.trimmingCharacters(in: .whitespaces)
                if !key.isEmpty {
                    return .property(key: key, value: nil)
                }
            }
            return nil
        }

        // Shorthand `key:value` for non-URL, non-time lowercase alphanumeric property keys
        guard let colon = token.firstIndex(of: ":") else { return nil }
        let key = String(token[..<colon])
        let val = String(token[token.index(after: colon)...])
        guard !key.isEmpty, !val.isEmpty else { return nil }
        if val.hasPrefix("//") { return nil }

        let reservedSchemes: Set<String> = [
            "http", "https", "mailto", "ftp", "file", "engram", "bear", "obsidian", "tel", "sms", "data", "about"
        ]
        if reservedSchemes.contains(key) { return nil }

        // Key must start with a lowercase ASCII letter and contain only lowercase ASCII alphanumerics, '_', or '-'
        guard let first = key.unicodeScalars.first,
              first.value >= 0x61 && first.value <= 0x7A else {
            return nil
        }
        for scalar in key.unicodeScalars {
            let v = scalar.value
            let isValid = (v >= 0x61 && v <= 0x7A) || (v >= 0x30 && v <= 0x39) || v == 0x5F || v == 0x2D
            if !isValid { return nil }
        }

        return .property(key: key, value: val)
    }

    private static func dayRange(offsetDays: Int, now: Date, calendar: Calendar) -> DateRangeMs {
        let startOfToday = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: offsetDays, to: startOfToday) ?? startOfToday
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return DateRangeMs(startMs: Int64(start.timeIntervalSince1970 * 1000), endMs: Int64(end.timeIntervalSince1970 * 1000))
    }

    private static func rollingDaysRange(days: Int, now: Date, calendar: Calendar) -> DateRangeMs {
        let startOfToday = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(days - 1), to: startOfToday) ?? startOfToday
        let end = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday.addingTimeInterval(86_400)
        return DateRangeMs(startMs: Int64(start.timeIntervalSince1970 * 1000), endMs: Int64(end.timeIntervalSince1970 * 1000))
    }

    private static func parseDateSpec(_ spec: String, calendar: Calendar) -> DateRangeMs? {
        // Year only: YYYY
        if spec.count == 4, let year = Int(spec), year >= 1970 && year <= 9999 {
            return rangeFor(year: year, month: nil, day: nil, calendar: calendar)
        }
        // ISO YYYY-MM or YYYY-MM-DD
        let dashParts = spec.split(separator: "-").map(String.init)
        if dashParts.count == 2 {
            if dashParts[0].count == 4, let y = Int(dashParts[0]), let m = Int(dashParts[1]), (1...12).contains(m) {
                return rangeFor(year: y, month: m, day: nil, calendar: calendar)
            }
            if dashParts[1].count == 4, let m = Int(dashParts[0]), let y = Int(dashParts[1]), (1...12).contains(m) {
                return rangeFor(year: y, month: m, day: nil, calendar: calendar)
            }
        }
        if dashParts.count == 3, dashParts[0].count == 4,
           let y = Int(dashParts[0]), let m = Int(dashParts[1]), let d = Int(dashParts[2]),
           (1...12).contains(m), (1...31).contains(d) {
            return rangeFor(year: y, month: m, day: d, calendar: calendar)
        }
        // Slash or dot local formats: MM/DD/YYYY, DD/MM/YYYY, DD.MM.YYYY
        let sep: Character? = spec.contains("/") ? "/" : (spec.contains(".") ? "." : nil)
        if let sep {
            let parts = spec.split(separator: sep).map(String.init)
            if parts.count == 3, let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2]) {
                if parts[0].count == 4 {
                    return rangeFor(year: a, month: b, day: c, calendar: calendar)
                }
                if parts[2].count == 4 {
                    if sep == "." || a > 12 {
                        return rangeFor(year: c, month: b, day: a, calendar: calendar)
                    } else if b > 12 {
                        return rangeFor(year: c, month: a, day: b, calendar: calendar)
                    } else {
                        // Default to US MM/DD/YYYY for slash when ambiguous
                        return rangeFor(year: c, month: a, day: b, calendar: calendar)
                    }
                }
            }
        }
        return nil
    }

    private static func rangeFor(year: Int, month: Int?, day: Int?, calendar: Calendar) -> DateRangeMs? {
        var comps = DateComponents()
        comps.year = year
        comps.month = month ?? 1
        comps.day = day ?? 1
        guard let start = calendar.date(from: comps) else { return nil }
        let unit: Calendar.Component = day != nil ? .day : (month != nil ? .month : .year)
        guard let end = calendar.date(byAdding: unit, value: 1, to: start) else { return nil }
        return DateRangeMs(
            startMs: Int64(start.timeIntervalSince1970 * 1000),
            endMs: Int64(end.timeIntervalSince1970 * 1000)
        )
    }

    // MARK: - SQL + FTS5 Compiler

    public struct CompiledSQL: Sendable {
        public var whereClause: String
        public var bindings: [SQLiteValue]
    }

    public func compileSQL() -> CompiledSQL? {
        guard let root else { return nil }
        var bindings: [SQLiteValue] = []
        let clause = compile(root, bindings: &bindings)
        return CompiledSQL(whereClause: clause, bindings: bindings)
    }

    private func compile(_ expr: Expr, bindings: inout [SQLiteValue]) -> String {
        switch expr {
        case let .and(items):
            let parts = items.map { "(\(compile($0, bindings: &bindings)))" }
            return parts.isEmpty ? "1=1" : parts.joined(separator: " AND ")

        case let .or(items):
            let parts = items.map { "(\(compile($0, bindings: &bindings)))" }
            return parts.isEmpty ? "1=1" : parts.joined(separator: " OR ")

        case let .not(inner):
            return "NOT (\(compile(inner, bindings: &bindings)))"

        case let .word(w):
            return compileTextMatch(w, isPhrase: false, titleOnly: false, ocrOnly: false, bindings: &bindings)

        case let .phrase(p):
            return compileTextMatch(p, isPhrase: true, titleOnly: false, ocrOnly: false, bindings: &bindings)

        case let .titleOnly(inner):
            switch inner {
            case let .word(w):
                return compileTextMatch(w, isPhrase: false, titleOnly: true, ocrOnly: false, bindings: &bindings)
            case let .phrase(p):
                return compileTextMatch(p, isPhrase: true, titleOnly: true, ocrOnly: false, bindings: &bindings)
            default:
                return compile(inner, bindings: &bindings)
            }

        case let .ocrOnly(inner):
            switch inner {
            case let .word(w):
                return compileTextMatch(w, isPhrase: false, titleOnly: false, ocrOnly: true, bindings: &bindings)
            case let .phrase(p):
                return compileTextMatch(p, isPhrase: true, titleOnly: false, ocrOnly: true, bindings: &bindings)
            default:
                return compile(inner, bindings: &bindings)
            }

        case let .tag(path, mode):
            switch mode {
            case .withChildren:
                bindings.append(.text(path))
                bindings.append(.text(escapeLike(path) + "/%"))
                return "EXISTS (SELECT 1 FROM note_tags nt WHERE nt.note_id = n.id AND (nt.tag_path = ? COLLATE NOCASE OR nt.tag_path LIKE ? ESCAPE '\\' COLLATE NOCASE))"
            case .exact:
                bindings.append(.text(path))
                return "EXISTS (SELECT 1 FROM note_tags nt WHERE nt.note_id = n.id AND nt.tag_path = ? COLLATE NOCASE)"
            case .childrenOnly:
                bindings.append(.text(escapeLike(path) + "/%"))
                return "EXISTS (SELECT 1 FROM note_tags nt WHERE nt.note_id = n.id AND nt.tag_path LIKE ? ESCAPE '\\' COLLATE NOCASE)"
            case .anyDepthLeaf:
                bindings.append(.text("%/" + escapeLike(path)))
                bindings.append(.text("%/" + escapeLike(path) + "/%"))
                return "EXISTS (SELECT 1 FROM note_tags nt WHERE nt.note_id = n.id AND (nt.tag_path LIKE ? ESCAPE '\\' COLLATE NOCASE OR nt.tag_path LIKE ? ESCAPE '\\' COLLATE NOCASE))"
            }

        case let .special(kind):
            switch kind {
            case .todo: return "n.todo_open > 0"
            case .done: return "n.todo_open = 0 AND n.todo_done > 0"
            case .task: return "(n.todo_open + n.todo_done) > 0"
            case .pinned: return "(n.pinned = 1 OR EXISTS (SELECT 1 FROM note_pins np WHERE np.note_id = n.id))"
            case .tagged: return "EXISTS (SELECT 1 FROM note_tags nt WHERE nt.note_id = n.id)"
            case .untagged: return "NOT EXISTS (SELECT 1 FROM note_tags nt WHERE nt.note_id = n.id)"
            case .readOnly: return "n.read_only = 1"
            case .locked: return "n.locked = 1"
            case .code: return "n.has_code = 1"
            case .wikilinks: return "n.has_wikilinks = 1"
            case .backlinks:
                return "EXISTS (SELECT 1 FROM note_links nl WHERE nl.source_id != n.id AND ((n.title != '' AND nl.target_title = n.title COLLATE NOCASE) OR EXISTS (SELECT 1 FROM note_aliases na WHERE na.note_id = n.id AND nl.target_title = na.alias COLLATE NOCASE)))"
            case .untitled: return "n.title = ''"
            case .empty: return "n.title = '' AND TRIM(n.body) = '' AND n.locked = 0"
            case .images: return "n.image_count > 0"
            case .files: return "n.file_count > 0"
            case .attachments: return "(n.image_count + n.file_count) > 0"
            }

        case let .date(field, op, range):
            let col = (field == .created) ? "n.created_at" : "n.modified_at"
            switch op {
            case .within:
                bindings.append(.int(range.startMs))
                bindings.append(.int(range.endMs))
                return "(\(col) >= ? AND \(col) < ?)"
            case .before:
                bindings.append(.int(range.startMs))
                return "\(col) < ?"
            case .after:
                bindings.append(.int(range.endMs))
                return "\(col) >= ?"
            case .onOrBefore:
                bindings.append(.int(range.endMs))
                return "\(col) < ?"
            case .onOrAfter:
                bindings.append(.int(range.startMs))
                return "\(col) >= ?"
            }

        case let .property(key, value):
            if let val = value, !val.isEmpty {
                bindings.append(.text(key))
                bindings.append(.text(val))
                bindings.append(.text("%, " + escapeLike(val) + ", %"))
                return "EXISTS (SELECT 1 FROM note_properties np WHERE np.note_id = n.id AND n.locked = 0 AND np.key = ? COLLATE NOCASE AND (np.value_text = ? COLLATE NOCASE OR (', ' || np.value_text || ', ') LIKE ? ESCAPE '\\' COLLATE NOCASE))"
            } else {
                bindings.append(.text(key))
                return "EXISTS (SELECT 1 FROM note_properties np WHERE np.note_id = n.id AND n.locked = 0 AND np.key = ? COLLATE NOCASE)"
            }
        }
    }

    private func compileTextMatch(
        _ rawTerm: String,
        isPhrase: Bool,
        titleOnly: Bool,
        ocrOnly: Bool,
        bindings: inout [SQLiteValue]
    ) -> String {
        let ftsToken = makeFTSToken(rawTerm, isPhrase: isPhrase)
        let likePattern = "%" + escapeLike(rawTerm) + "%"

        // If the term contains CJK or has no FTS5-indexable tokens (e.g. punctuation-only), fall back safely to LIKE
        let useLikeFallback = ftsToken == nil || containsCJK(rawTerm)

        if ocrOnly {
            if useLikeFallback {
                bindings.append(.text(likePattern))
                return "EXISTS (SELECT 1 FROM attachments a JOIN blob_text bt ON bt.blob_hash = a.blob_hash WHERE a.note_id = n.id AND n.locked = 0 AND bt.extracted_text LIKE ? ESCAPE '\\' COLLATE NOCASE)"
            }
            bindings.append(.text(ftsToken!))
            return "EXISTS (SELECT 1 FROM attachments a JOIN blob_text bt ON bt.blob_hash = a.blob_hash WHERE a.note_id = n.id AND n.locked = 0 AND bt.pk IN (SELECT rowid FROM blob_fts WHERE blob_fts MATCH ?))"
        }

        if titleOnly {
            if useLikeFallback {
                bindings.append(.text(likePattern))
                return "n.title LIKE ? ESCAPE '\\' COLLATE NOCASE"
            }
            bindings.append(.text("title : " + ftsToken!))
            return "n.pk IN (SELECT rowid FROM notes_fts WHERE notes_fts MATCH ?)"
        }

        // Standard text search: matches note title/body, attachment OCR text, OR audio transcripts (never locked bodies)
        if useLikeFallback {
            bindings.append(.text(likePattern))
            bindings.append(.text(likePattern))
            bindings.append(.text(likePattern))
            bindings.append(.text(likePattern))
            return "(n.title LIKE ? ESCAPE '\\' COLLATE NOCASE OR (n.locked = 0 AND n.body LIKE ? ESCAPE '\\' COLLATE NOCASE) OR EXISTS (SELECT 1 FROM attachments a JOIN blob_text bt ON bt.blob_hash = a.blob_hash WHERE a.note_id = n.id AND n.locked = 0 AND bt.extracted_text LIKE ? ESCAPE '\\' COLLATE NOCASE) OR EXISTS (SELECT 1 FROM attachments a JOIN blob_transcripts bt ON bt.blob_hash = a.blob_hash WHERE a.note_id = n.id AND n.locked = 0 AND bt.transcript_text LIKE ? ESCAPE '\\' COLLATE NOCASE))"
        }

        bindings.append(.text(ftsToken!))
        bindings.append(.text(ftsToken!))
        bindings.append(.text(ftsToken!))
        return "(n.pk IN (SELECT rowid FROM notes_fts WHERE notes_fts MATCH ?) OR EXISTS (SELECT 1 FROM attachments a JOIN blob_text bt ON bt.blob_hash = a.blob_hash WHERE a.note_id = n.id AND n.locked = 0 AND bt.pk IN (SELECT rowid FROM blob_fts WHERE blob_fts MATCH ?)) OR EXISTS (SELECT 1 FROM attachments a JOIN blob_transcripts bt ON bt.blob_hash = a.blob_hash JOIN transcript_fts tf ON tf.rowid = bt.pk WHERE a.note_id = n.id AND n.locked = 0 AND tf.transcript_text MATCH ?))"
    }

    private func makeFTSToken(_ raw: String, isPhrase: Bool) -> String? {
        let escaped = raw.replacingOccurrences(of: "\"", with: "\"\"").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !escaped.isEmpty else { return nil }
        // Must contain at least one alphanumeric scalar for FTS5 unicode61
        let hasAlnum = escaped.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
        guard hasAlnum else { return nil }
        if isPhrase {
            return "\"\(escaped)\""
        }
        return "\"\(escaped)\"*"
    }

    private func escapeLike(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private func containsCJK(_ s: String) -> Bool {
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x3040...0x30FF).contains(v)
                || (0xAC00...0xD7AF).contains(v) {
                return true
            }
        }
        return false
    }
}
