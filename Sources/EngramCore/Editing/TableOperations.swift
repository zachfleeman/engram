import Foundation

/// Pure-Swift GFM table editing & serialization operations.
public enum TableOperations {
    public struct TableModel: Sendable, Equatable {
        public var alignments: [TableColumnAlignment]
        public var rows: [[String]] // row 0 is header

        public init(alignments: [TableColumnAlignment], rows: [[String]]) {
            self.alignments = alignments
            self.rows = rows
        }

        public init(from parsed: ParsedTable) {
            self.alignments = parsed.alignments
            self.rows = parsed.rows.map { $0.map(\.text) }
        }

        public var columnCount: Int { alignments.count }
        public var rowCount: Int { rows.count }

        public mutating func addRow(at index: Int) {
            let clamped = min(max(1, index), rows.count)
            rows.insert(Array(repeating: "", count: columnCount), at: clamped)
        }

        public mutating func deleteRow(at index: Int) {
            guard rows.count > 2, index >= 1, index < rows.count else { return }
            rows.remove(at: index)
        }

        public mutating func addColumn(at index: Int, header: String = "Column") {
            let clamped = min(max(0, index), columnCount)
            alignments.insert(.none, at: clamped)
            for r in 0..<rows.count {
                rows[r].insert(r == 0 ? header : "", at: clamped)
            }
        }

        public mutating func deleteColumn(at index: Int) {
            guard columnCount > 1, index >= 0, index < columnCount else { return }
            alignments.remove(at: index)
            for r in 0..<rows.count {
                if index < rows[r].count {
                    rows[r].remove(at: index)
                }
            }
        }

        public mutating func setAlignment(_ alignment: TableColumnAlignment, forColumn col: Int) {
            guard col >= 0 && col < alignments.count else { return }
            alignments[col] = alignment
        }

        public mutating func setCell(row: Int, column: Int, value: String) {
            guard row >= 0 && row < rows.count && column >= 0 && column < rows[row].count else { return }
            let sanitized = value
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            rows[row][column] = sanitized
        }

        /// Formats a cleanly aligned GFM Markdown table.
        public func toMarkdown() -> String {
            guard columnCount > 0 && !rows.isEmpty else { return "" }
            let escapedRows = rows.map { row in
                row.map { $0.replacingOccurrences(of: "|", with: "\\|") }
            }
            var widths = Array(repeating: 3, count: columnCount)
            for row in escapedRows {
                for c in 0..<min(row.count, columnCount) {
                    widths[c] = max(widths[c], row[c].count)
                }
            }

            func formatRow(_ cells: [String]) -> String {
                let padded = (0..<columnCount).map { c -> String in
                    let text = c < cells.count ? cells[c] : ""
                    let pad = max(0, widths[c] - text.count)
                    return " " + text + String(repeating: " ", count: pad) + " "
                }
                return "|" + padded.joined(separator: "|") + "|"
            }

            let sepCells = (0..<columnCount).map { c -> String in
                let w = max(3, widths[c])
                switch alignments[c] {
                case .left:   return " :" + String(repeating: "-", count: w - 1) + " "
                case .right:  return " " + String(repeating: "-", count: w - 1) + ": "
                case .center: return " :" + String(repeating: "-", count: max(1, w - 2)) + ": "
                case .none:   return " " + String(repeating: "-", count: w) + " "
                }
            }
            let sepLine = "|" + sepCells.joined(separator: "|") + "|"

            var out = [formatRow(escapedRows[0]), sepLine]
            for r in 1..<escapedRows.count {
                out.append(formatRow(escapedRows[r]))
            }
            return out.joined(separator: "\n")
        }

        public func toCSV() -> String {
            rows.map { row in
                row.map { cell in
                    if cell.contains(",") || cell.contains("\"") || cell.contains("\n") {
                        return "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                    }
                    return cell
                }.joined(separator: ",")
            }.joined(separator: "\n")
        }

        public func toHTML() -> String {
            guard !rows.isEmpty else { return "" }
            func escape(_ s: String) -> String {
                s.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
            }
            func alignAttr(_ col: Int) -> String {
                switch alignments[col] {
                case .left: return " style=\"text-align:left\""
                case .center: return " style=\"text-align:center\""
                case .right: return " style=\"text-align:right\""
                case .none: return ""
                }
            }
            var html = "<table>\n<thead>\n<tr>"
            for (c, cell) in rows[0].enumerated() {
                html += "<th\(alignAttr(c))>\(escape(cell))</th>"
            }
            html += "</tr>\n</thead>\n<tbody>\n"
            for r in 1..<rows.count {
                html += "<tr>"
                for (c, cell) in rows[r].enumerated() {
                    html += "<td\(alignAttr(c))>\(escape(cell))</td>"
                }
                html += "</tr>\n"
            }
            html += "</tbody>\n</table>"
            return html
        }
    }

    public static func emptyTableMarkdown(columns: Int = 2, bodyRows: Int = 2) -> String {
        let cols = max(1, columns)
        let alignments = Array(repeating: TableColumnAlignment.none, count: cols)
        let header = (1...cols).map { "Header \($0)" }
        let body = (0..<max(1, bodyRows)).map { _ in Array(repeating: "", count: cols) }
        return TableModel(alignments: alignments, rows: [header] + body).toMarkdown()
    }

    /// Finds the table and `(row, column)` containing `location`.
    public static func cellLocation(in doc: ParsedDocument, at utf16Location: Int) -> (table: ParsedTable, row: Int, column: Int)? {
        for table in doc.tables {
            guard utf16Location >= table.range.location && utf16Location <= NSMaxRange(table.range) else { continue }
            for (r, row) in table.rows.enumerated() {
                for (c, cell) in row.enumerated() {
                    if utf16Location >= cell.range.location && utf16Location <= NSMaxRange(cell.range) {
                        return (table, r, c)
                    }
                }
            }
        }
        return nil
    }

    /// Tab / Shift+Tab inside a table: tidies column alignment and advances to next/previous cell,
    /// appending a new body row when pressing Tab in the final cell.
    public static func navigateCell(in text: String, doc: ParsedDocument, at location: Int, backwards: Bool) -> TextEdit? {
        guard let hit = cellLocation(in: doc, at: location) else { return nil }
        var model = TableModel(from: hit.table)
        var targetRow = hit.row
        var targetCol = hit.column

        if backwards {
            if targetCol > 0 {
                targetCol -= 1
            } else if targetRow > 0 {
                targetRow -= 1
                targetCol = model.columnCount - 1
            } else {
                return nil
            }
        } else {
            if targetCol + 1 < model.columnCount {
                targetCol += 1
            } else if targetRow + 1 < model.rowCount {
                targetRow += 1
                targetCol = 0
            } else {
                model.addRow(at: model.rowCount)
                targetRow = model.rowCount - 1
                targetCol = 0
            }
        }

        let formatted = model.toMarkdown()
        // Re-parse formatted table to compute exact inner range of target cell
        let reparsed = MarkdownParser().parse(formatted)
        guard let newTable = reparsed.tables.first,
              targetRow < newTable.rows.count,
              targetCol < newTable.rows[targetRow].count else {
            return TextEdit(replaceRange: hit.table.range, replacement: formatted, newSelection: NSRange(location: hit.table.range.location, length: 0))
        }
        let cellRange = newTable.rows[targetRow][targetCol].innerRange
        let adjusted = NSRange(location: hit.table.range.location + cellRange.location, length: cellRange.length)
        return TextEdit(replaceRange: hit.table.range, replacement: formatted, newSelection: adjusted)
    }

    public enum RowColumnMutation: Sendable {
        case addRowBelow
        case addColumnAfter
        case deleteRow
        case deleteColumn
    }

    /// Applies Bear's keyboard table mutations (`⌃⌘↓`, `⌃⌘→`, `⌃⌘⌫`, `⌃⇧⌘⌫`) when the caret sits inside a Markdown table.
    public static func mutateTable(doc: ParsedDocument, at location: Int, mutation: RowColumnMutation) -> TextEdit? {
        guard let hit = cellLocation(in: doc, at: location) else { return nil }
        var model = TableModel(from: hit.table)
        var targetRow = hit.row
        var targetCol = hit.column

        switch mutation {
        case .addRowBelow:
            let insertAt = max(1, hit.row + 1)
            model.addRow(at: insertAt)
            targetRow = insertAt
        case .addColumnAfter:
            let insertAt = hit.column + 1
            model.addColumn(at: insertAt)
            targetCol = insertAt
        case .deleteRow:
            guard model.rowCount > 2, hit.row >= 1 else { return nil }
            model.deleteRow(at: hit.row)
            targetRow = min(hit.row, model.rowCount - 1)
        case .deleteColumn:
            guard model.columnCount > 1 else { return nil }
            model.deleteColumn(at: hit.column)
            targetCol = min(hit.column, model.columnCount - 1)
        }

        let formatted = model.toMarkdown()
        let reparsed = MarkdownParser().parse(formatted)
        if let newTable = reparsed.tables.first,
           targetRow < newTable.rows.count,
           targetCol < newTable.rows[targetRow].count {
            let cellRange = newTable.rows[targetRow][targetCol].innerRange
            let adjusted = NSRange(location: hit.table.range.location + cellRange.location, length: cellRange.length)
            return TextEdit(replaceRange: hit.table.range, replacement: formatted, newSelection: adjusted)
        }
        return TextEdit(replaceRange: hit.table.range, replacement: formatted, newSelection: NSRange(location: hit.table.range.location, length: 0))
    }
}
