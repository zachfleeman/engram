import Foundation

/// Fast, theme-aware pure-Swift syntax highlighter for fenced code blocks.
public struct SyntaxHighlighter: Sendable {
    public enum TokenKind: Sendable, Equatable {
        case keyword
        case type
        case string
        case number
        case comment
        case function
    }

    public struct Token: Sendable, Equatable {
        public var range: NSRange
        public var kind: TokenKind
    }

    public init() {}

    public func highlight(code: String, language: String?) -> [Token] {
        let lang = (language ?? "").lowercased()
        let units = Array(code.utf16)
        let n = units.count
        guard n > 0 else { return [] }

        let keywords = keywordSet(for: lang)
        let lineComment = lineCommentPrefix(for: lang)
        var tokens: [Token] = []
        var i = 0

        while i < n {
            let u = units[i]

            // Single-line comment
            if let lc = lineComment, matches(units, at: i, ascii: lc) {
                let start = i
                while i < n && units[i] != 0x0A { i += 1 }
                tokens.append(Token(range: NSRange(location: start, length: i - start), kind: .comment))
                continue
            }

            // C-style block comment /* ... */
            if u == 0x2F && i + 1 < n && units[i + 1] == 0x2A {
                let start = i
                i += 2
                while i + 1 < n && !(units[i] == 0x2A && units[i + 1] == 0x2F) { i += 1 }
                i = min(n, i + 2)
                tokens.append(Token(range: NSRange(location: start, length: i - start), kind: .comment))
                continue
            }

            // Strings ("..." or '...' or `...` for JS/TS/Go)
            if u == 0x22 || u == 0x27 || (u == 0x60 && ["js", "javascript", "ts", "typescript", "go"].contains(lang)) {
                let quote = u
                let start = i
                i += 1
                while i < n {
                    if units[i] == 0x5C && i + 1 < n { i += 2; continue }
                    if units[i] == quote { i += 1; break }
                    if units[i] == 0x0A && quote != 0x60 { break }
                    i += 1
                }
                tokens.append(Token(range: NSRange(location: start, length: i - start), kind: .string))
                continue
            }

            // Numbers
            if isDigit(u) && (i == 0 || !isIdentChar(units[i - 1])) {
                let start = i
                i += 1
                while i < n && (isDigit(units[i]) || units[i] == 0x2E || units[i] == 0x5F || units[i] == 0x78 || units[i] == 0x58 || (units[i] >= 0x61 && units[i] <= 0x66) || (units[i] >= 0x41 && units[i] <= 0x46)) {
                    i += 1
                }
                tokens.append(Token(range: NSRange(location: start, length: i - start), kind: .number))
                continue
            }

            // Identifiers, Keywords, Types, Function calls
            if isIdentStart(u) || (u == 0x40 && (lang == "swift" || lang == "python" || lang == "java" || lang == "kotlin" || lang == "ts" || lang == "typescript")) {
                let start = i
                i += 1
                while i < n && isIdentChar(units[i]) { i += 1 }
                let word = String(decoding: units[start..<i], as: UTF16.self)
                let range = NSRange(location: start, length: i - start)
                if word.hasPrefix("@") || keywords.contains(word) || (lang == "sql" && keywords.contains(word.uppercased())) {
                    tokens.append(Token(range: range, kind: .keyword))
                } else if let first = word.first, first.isUppercase && word.count > 1 && word.contains(where: { $0.isLowercase }) {
                    tokens.append(Token(range: range, kind: .type))
                } else {
                    // Check if followed by '(' -> function call/declaration
                    var peek = i
                    while peek < n && units[peek] == 0x20 { peek += 1 }
                    if peek < n && units[peek] == 0x28 {
                        tokens.append(Token(range: range, kind: .function))
                    }
                }
                continue
            }

            i += 1
        }

        return tokens
    }

    private func lineCommentPrefix(for lang: String) -> [UInt16]? {
        switch lang {
        case "python", "py", "ruby", "rb", "sh", "bash", "zsh", "shell", "yaml", "yml", "toml", "r", "perl", "elixir", "dockerfile", "makefile", "nix":
            return [0x23] // #
        case "sql", "lua", "haskell", "hs":
            return [0x2D, 0x2D] // --
        case "json":
            return nil
        default:
            return [0x2F, 0x2F] // //
        }
    }

    private func keywordSet(for lang: String) -> Set<String> {
        switch lang {
        case "swift":
            return ["actor", "as", "async", "await", "break", "case", "catch", "class", "continue", "default", "defer", "do", "else", "enum", "extension", "fallthrough", "false", "fileprivate", "for", "func", "guard", "if", "import", "in", "init", "inout", "internal", "is", "isolated", "let", "mutating", "nil", "nonisolated", "open", "override", "private", "protocol", "public", "repeat", "rethrows", "return", "self", "Self", "some", "any", "static", "struct", "subscript", "super", "switch", "throw", "throws", "true", "try", "typealias", "var", "where", "while"]
        case "rust", "rs":
            return ["as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum", "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut", "pub", "ref", "return", "self", "Self", "static", "struct", "super", "trait", "true", "type", "unsafe", "use", "where", "while"]
        case "python", "py":
            return ["and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del", "elif", "else", "except", "False", "finally", "for", "from", "global", "if", "import", "in", "is", "lambda", "None", "nonlocal", "not", "or", "pass", "raise", "return", "True", "try", "while", "with", "yield", "match", "case"]
        case "js", "javascript", "ts", "typescript", "jsx", "tsx":
            return ["async", "await", "break", "case", "catch", "class", "const", "continue", "debugger", "default", "delete", "do", "else", "enum", "export", "extends", "false", "finally", "for", "from", "function", "if", "implements", "import", "in", "instanceof", "interface", "let", "new", "null", "of", "package", "private", "protected", "public", "readonly", "return", "static", "super", "switch", "this", "throw", "true", "try", "type", "typeof", "undefined", "var", "void", "while", "yield"]
        case "go", "golang":
            return ["break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough", "for", "func", "go", "goto", "if", "import", "interface", "map", "package", "range", "return", "select", "struct", "switch", "type", "var", "true", "false", "nil"]
        case "sql":
            return ["SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE", "CREATE", "TABLE", "INDEX", "VIRTUAL", "USING", "DROP", "ALTER", "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "ON", "AS", "AND", "OR", "NOT", "IN", "EXISTS", "ORDER", "BY", "GROUP", "HAVING", "LIMIT", "OFFSET", "ASC", "DESC", "PRIMARY", "KEY", "UNIQUE", "NULL", "DEFAULT", "CASE", "WHEN", "THEN", "ELSE", "END", "BEGIN", "COMMIT", "ROLLBACK", "PRAGMA", "COLLATE", "NOCASE", "DISTINCT", "UNION", "ALL", "COUNT", "SUM"]
        case "sh", "bash", "zsh", "shell":
            return ["if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "until", "case", "esac", "function", "return", "local", "export", "set", "unset", "readonly", "echo", "exit", "true", "false"]
        default:
            return ["if", "else", "for", "while", "return", "func", "function", "def", "class", "struct", "enum", "let", "var", "const", "import", "export", "from", "switch", "case", "break", "continue", "try", "catch", "throw", "true", "false", "null", "nil", "public", "private", "static", "async", "await", "new", "this", "self"]
        }
    }

    private func matches(_ units: [UInt16], at index: Int, ascii: [UInt16]) -> Bool {
        guard index + ascii.count <= units.count else { return false }
        for k in 0..<ascii.count where units[index + k] != ascii[k] { return false }
        return true
    }

    private func isDigit(_ u: UInt16) -> Bool { u >= 0x30 && u <= 0x39 }
    private func isIdentStart(_ u: UInt16) -> Bool {
        (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x5F
    }
    private func isIdentChar(_ u: UInt16) -> Bool { isIdentStart(u) || isDigit(u) }
}
