import SwiftUI
import EngramCore

struct PropertyTableView: View {
    let rows: [PropertyRowSummary]
    let selectedNoteID: String?
    let theme: EngramTheme
    let onSelectNote: (String) -> Void
    let onUpdateProperty: (String, String, String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sortColumn: SortColumn = .modified
    @State private var sortAscending: Bool = false

    private enum SortColumn: Equatable, Hashable {
        case title
        case modified
        case tags
        case property(String)
    }

    private let modifiedColumnWidth: CGFloat = 112
    private let tagsColumnWidth: CGFloat = 152
    private let propertyColumnWidth: CGFloat = 138
    private let minTitleColumnWidth: CGFloat = 200

    init(
        rows: [PropertyRowSummary],
        selectedNoteID: String?,
        theme: EngramTheme,
        onSelectNote: @escaping (String) -> Void,
        onUpdateProperty: @escaping (String, String, String) -> Void
    ) {
        self.rows = rows
        self.selectedNoteID = selectedNoteID
        self.theme = theme
        self.onSelectNote = onSelectNote
        self.onUpdateProperty = onUpdateProperty
    }

    private var propertyColumns: [String] {
        var countsByLower: [String: Int] = [:]
        var casingCounts: [String: [String: Int]] = [:]

        for row in rows where !row.locked {
            for rawKey in row.properties.keys {
                let lower = rawKey.lowercased()
                if lower == "tags" || lower == "tag" { continue }
                countsByLower[lower, default: 0] += 1
                casingCounts[lower, default: [:]][rawKey, default: 0] += 1
            }
        }

        let canonicalKeys: [(key: String, count: Int)] = countsByLower.compactMap { lower, total in
            guard let variants = casingCounts[lower] else { return nil }
            let preferred = variants.sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }.first?.key ?? lower
            return (preferred, total)
        }

        return canonicalKeys
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.key.localizedCaseInsensitiveCompare(rhs.key) == .orderedAscending
            }
            .prefix(6)
            .map(\.key)
    }

    private var sortedRows: [PropertyRowSummary] {
        rows.sorted { lhs, rhs in
            let order: ComparisonResult
            switch sortColumn {
            case .title:
                let lt = lhs.title.isEmpty ? "Untitled" : lhs.title
                let rt = rhs.title.isEmpty ? "Untitled" : rhs.title
                order = lt.localizedStandardCompare(rt)
            case .modified:
                if lhs.modifiedAt == rhs.modifiedAt {
                    order = .orderedSame
                } else {
                    order = lhs.modifiedAt < rhs.modifiedAt ? .orderedAscending : .orderedDescending
                }
            case .tags:
                let lt = lhs.tags.joined(separator: ", ")
                let rt = rhs.tags.joined(separator: ", ")
                if lt.isEmpty != rt.isEmpty {
                    return !lt.isEmpty
                }
                order = lt.localizedStandardCompare(rt)
            case let .property(key):
                let lv = Self.propertyValue(in: lhs, forKey: key)
                let rv = Self.propertyValue(in: rhs, forKey: key)
                if lv.isEmpty != rv.isEmpty {
                    return !lv.isEmpty
                }
                if let ln = Double(lv), let rn = Double(rv), ln != rn {
                    order = ln < rn ? .orderedAscending : .orderedDescending
                } else {
                    order = lv.localizedStandardCompare(rv)
                }
            }

            if order == .orderedSame {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return sortAscending ? (order == .orderedAscending) : (order == .orderedDescending)
        }
    }

    var body: some View {
        if rows.isEmpty {
            Text("No Notes")
                .font(.system(size: 13.5))
                .foregroundStyle(theme.dimTextColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.editorBgColor)
        } else {
            let propKeys = propertyColumns
            let sorted = sortedRows
            let fixedColumnsWidth = modifiedColumnWidth
                + tagsColumnWidth
                + CGFloat(propKeys.count) * propertyColumnWidth
                + 24

            GeometryReader { geo in
                let titleWidth = max(minTitleColumnWidth, geo.size.width - fixedColumnsWidth)
                let totalWidth = titleWidth + fixedColumnsWidth

                ScrollView(.horizontal, showsIndicators: true) {
                    VStack(spacing: 0) {
                        headerRow(titleWidth: titleWidth, propertyKeys: propKeys)
                            .frame(width: totalWidth, alignment: .leading)

                        Rectangle()
                            .fill(theme.hairlineColor)
                            .frame(width: totalWidth, height: 0.5)

                        ScrollView(.vertical, showsIndicators: true) {
                            LazyVStack(spacing: 0) {
                                ForEach(sorted) { row in
                                    PropertyTableRow(
                                        row: row,
                                        isSelected: row.id == selectedNoteID,
                                        titleWidth: titleWidth,
                                        modifiedWidth: modifiedColumnWidth,
                                        tagsWidth: tagsColumnWidth,
                                        propertyKeys: propKeys,
                                        propertyWidth: propertyColumnWidth,
                                        theme: theme,
                                        onSelectNote: onSelectNote,
                                        onUpdateProperty: onUpdateProperty
                                    )
                                }
                            }
                            .frame(width: totalWidth, alignment: .leading)
                        }
                    }
                    .frame(width: totalWidth, alignment: .leading)
                }
            }
            .background(theme.editorBgColor)
        }
    }

    private func headerRow(titleWidth: CGFloat, propertyKeys: [String]) -> some View {
        HStack(spacing: 0) {
            sortHeaderButton(title: "Title", column: .title, width: titleWidth)
            sortHeaderButton(title: "Modified", column: .modified, width: modifiedColumnWidth)
            sortHeaderButton(title: "Tags", column: .tags, width: tagsColumnWidth)
            ForEach(propertyKeys, id: \.self) { key in
                sortHeaderButton(title: key, column: .property(key), width: propertyColumnWidth)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(theme.listBgColor)
    }

    private func sortHeaderButton(title: String, column: SortColumn, width: CGFloat) -> some View {
        let isActive = sortColumn == column

        return Button {
            toggleSort(for: column)
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isActive ? theme.textColor : theme.dimTextColor)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if isActive {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(theme.dimTextColor)
                }

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 6)
            .frame(width: width, height: 30, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isActive ? (sortAscending ? "Sorted ascending" : "Sorted descending") : "")
    }

    private func toggleSort(for column: SortColumn) {
        let update = {
            if sortColumn == column {
                sortAscending.toggle()
            } else {
                sortColumn = column
                sortAscending = (column != .modified)
            }
        }
        if reduceMotion {
            update()
        } else {
            withAnimation(.easeOut(duration: 0.12)) {
                update()
            }
        }
    }

    fileprivate static func propertyValue(in row: PropertyRowSummary, forKey key: String) -> String {
        if let exact = row.properties[key] {
            return exact
        }
        let lower = key.lowercased()
        for (k, v) in row.properties where k.lowercased() == lower {
            return v
        }
        return ""
    }
}

private struct PropertyTableRow: View {
    let row: PropertyRowSummary
    let isSelected: Bool
    let titleWidth: CGFloat
    let modifiedWidth: CGFloat
    let tagsWidth: CGFloat
    let propertyKeys: [String]
    let propertyWidth: CGFloat
    let theme: EngramTheme
    let onSelectNote: (String) -> Void
    let onUpdateProperty: (String, String, String) -> Void

    @State private var isHovered: Bool = false

    private var displayTitle: String {
        row.title.isEmpty ? "Untitled" : row.title
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                onSelectNote(row.id)
            } label: {
                HStack(spacing: 5) {
                    if row.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(theme.dimTextColor.opacity(0.75))
                    }
                    if row.locked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(theme.dimTextColor.opacity(0.75))
                    }
                    Text(displayTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.headingColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 6)
                .frame(width: titleWidth, height: 32, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(displayTitle)

            Text(Self.formatModifiedDate(ms: row.modifiedAt))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(theme.dimTextColor)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(width: modifiedWidth, height: 32, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { onSelectNote(row.id) }

            Text(row.locked ? "" : row.tags.map { "#\($0)" }.joined(separator: " "))
                .font(.system(size: 11.5))
                .foregroundStyle(theme.dimTextColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 6)
                .frame(width: tagsWidth, height: 32, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { onSelectNote(row.id) }

            ForEach(propertyKeys, id: \.self) { key in
                if row.locked {
                    Color.clear
                        .frame(width: propertyWidth, height: 32)
                } else {
                    EditablePropertyCell(
                        noteID: row.id,
                        key: key,
                        value: PropertyTableView.propertyValue(in: row, forKey: key),
                        theme: theme,
                        onCommit: { newValue in
                            onUpdateProperty(row.id, key, newValue)
                        }
                    )
                    .id("\(row.id):\(key)")
                    .frame(width: propertyWidth, height: 32, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 12)
        .background(rowBackground)
        .overlay(alignment: .bottom) {
            if !isSelected {
                Rectangle()
                    .fill(theme.hairlineColor.opacity(0.6))
                    .frame(height: 0.5)
            }
        }
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var rowBackground: Color {
        if isSelected {
            return theme.selectionBgColor
        }
        if isHovered {
            return theme.selectionBgColor.opacity(0.38)
        }
        return Color.clear
    }

    private static func formatModifiedDate(ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if cal.isDateInYesterday(date) {
            return "Yesterday"
        }
        if cal.component(.year, from: date) == cal.component(.year, from: Date()) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

private struct EditablePropertyCell: View {
    let noteID: String
    let key: String
    let value: String
    let theme: EngramTheme
    let onCommit: (String) -> Void

    @State private var draft: String
    @State private var lastCommittedValue: String
    @State private var isHovered: Bool = false
    @FocusState private var isFocused: Bool

    init(
        noteID: String,
        key: String,
        value: String,
        theme: EngramTheme,
        onCommit: @escaping (String) -> Void
    ) {
        self.noteID = noteID
        self.key = key
        self.value = value
        self.theme = theme
        self.onCommit = onCommit
        self._draft = State(initialValue: value)
        self._lastCommittedValue = State(initialValue: value)
    }

    var body: some View {
        TextField("", text: $draft)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(theme.textColor)
            .focused($isFocused)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(cellBackground)
            )
            .onHover { isHovered = $0 }
            .onSubmit { commitIfChanged() }
            .onChange(of: isFocused) { _, focused in
                if !focused { commitIfChanged() }
            }
            .onChange(of: value) { _, updated in
                lastCommittedValue = updated
                if !isFocused && draft != updated {
                    draft = updated
                }
            }
            .onChange(of: noteID) { _, _ in
                draft = value
                lastCommittedValue = value
            }
            .accessibilityLabel(key)
    }

    private var cellBackground: Color {
        if isFocused {
            return theme.codeBgColor.opacity(0.85)
        }
        if isHovered {
            return theme.codeBgColor.opacity(0.45)
        }
        return Color.clear
    }

    private func commitIfChanged() {
        let cleaned = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned != value && cleaned != lastCommittedValue else { return }
        lastCommittedValue = cleaned
        onCommit(cleaned)
    }
}
