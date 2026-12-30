import SwiftUI
import EngramCore

struct ConflictCompareSheet: View {
    let originalTitle: String
    let originalBody: String
    let copyTitle: String
    let copyBody: String
    let theme: EngramTheme
    let onKeepOriginal: () -> Void
    let onKeepCopy: () -> Void
    let onKeepBoth: () -> Void
    let onDismiss: () -> Void

    @State private var alignedRows: [AlignedRow]
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedPane: ConflictPane = .original

    private enum ConflictPane: String, CaseIterable {
        case original = "Original"
        case copy = "Conflict Copy"
    }
    #endif

    private enum CellKind: Equatable {
        case unchanged
        case removed
        case added
        case changed
        case empty
    }

    private struct AlignedRow: Identifiable, Equatable {
        let id: Int
        let leftLineNumber: Int?
        let leftText: String?
        let leftKind: CellKind
        let rightLineNumber: Int?
        let rightText: String?
        let rightKind: CellKind
    }

    init(
        originalTitle: String,
        originalBody: String,
        copyTitle: String,
        copyBody: String,
        theme: EngramTheme,
        onKeepOriginal: @escaping () -> Void,
        onKeepCopy: @escaping () -> Void,
        onKeepBoth: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.originalTitle = originalTitle
        self.originalBody = originalBody
        self.copyTitle = copyTitle
        self.copyBody = copyBody
        self.theme = theme
        self.onKeepOriginal = onKeepOriginal
        self.onKeepCopy = onKeepCopy
        self.onKeepBoth = onKeepBoth
        self.onDismiss = onDismiss
        self._alignedRows = State(
            initialValue: Self.buildAlignedRows(original: originalBody, copy: copyBody)
        )
    }

    var body: some View {
        #if os(macOS)
        macOSBody
            .onChange(of: originalBody) { _, updated in
                alignedRows = Self.buildAlignedRows(original: updated, copy: copyBody)
            }
            .onChange(of: copyBody) { _, updated in
                alignedRows = Self.buildAlignedRows(original: originalBody, copy: updated)
            }
        #else
        iosBody
            .onChange(of: originalBody) { _, updated in
                alignedRows = Self.buildAlignedRows(original: updated, copy: copyBody)
            }
            .onChange(of: copyBody) { _, updated in
                alignedRows = Self.buildAlignedRows(original: originalBody, copy: updated)
            }
        #endif
    }

    #if os(macOS)
    private var macOSBody: some View {
        VStack(spacing: 0) {
            paneHeaders

            Rectangle()
                .fill(theme.hairlineColor)
                .frame(height: 0.5)

            sideBySideScrollView

            Rectangle()
                .fill(theme.hairlineColor)
                .frame(height: 0.5)

            footerBar
        }
        .frame(width: 800, height: 500)
        .background(theme.editorBgColor)
    }
    #endif

    private var sideBySideScrollView: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(alignedRows) { row in
                    HStack(alignment: .top, spacing: 0) {
                        paneCell(
                            lineNumber: row.leftLineNumber,
                            text: row.leftText,
                            kind: row.leftKind,
                            isRightSide: false
                        )

                        Rectangle()
                            .fill(theme.hairlineColor)
                            .frame(width: 0.5)

                        paneCell(
                            lineNumber: row.rightLineNumber,
                            text: row.rightText,
                            kind: row.rightKind,
                            isRightSide: true
                        )
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 8)
        }
        .background(theme.editorBgColor)
    }

    #if os(iOS)
    private var iosBody: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if horizontalSizeClass == .compact {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Version", selection: $selectedPane) {
                            ForEach(ConflictPane.allCases, id: \.self) { pane in
                                Text(pane.rawValue).tag(pane)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .accessibilityLabel("Conflict version")

                        let title = selectedPane == .original ? originalTitle : copyTitle
                        Text(title.isEmpty ? "Untitled" : title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(theme.headingColor)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.listBgColor)

                    Rectangle()
                        .fill(theme.hairlineColor)
                        .frame(height: 0.5)

                    compactSinglePaneScrollView
                } else {
                    paneHeaders

                    Rectangle()
                        .fill(theme.hairlineColor)
                        .frame(height: 0.5)

                    sideBySideScrollView
                }

                Rectangle()
                    .fill(theme.hairlineColor)
                    .frame(height: 0.5)

                iosFooterBar
            }
            .background(theme.editorBgColor)
            .navigationTitle("Compare Conflict")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.listBgColor, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(theme.isDark ? .dark : .light, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        onDismiss()
                    }
                }
            }
        }
    }

    private var compactSinglePaneScrollView: some View {
        let isCopy = (selectedPane == .copy)
        let visibleRows = alignedRows.filter { isCopy ? ($0.rightText != nil) : ($0.leftText != nil) }

        return ScrollView {
            if visibleRows.isEmpty {
                Text("Empty note")
                    .font(.system(size: 13.5))
                    .foregroundStyle(theme.dimTextColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(visibleRows) { row in
                        paneCell(
                            lineNumber: isCopy ? row.rightLineNumber : row.leftLineNumber,
                            text: isCopy ? row.rightText : row.leftText,
                            kind: isCopy ? row.rightKind : row.leftKind,
                            isRightSide: isCopy
                        )
                    }
                }
                .padding(.vertical, 8)
            }
        }
        .background(theme.editorBgColor)
    }

    @ViewBuilder
    private var iosFooterBar: some View {
        if horizontalSizeClass == .compact {
            VStack(spacing: 8) {
                Button {
                    onKeepOriginal()
                } label: {
                    Text("Keep Original")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                HStack(spacing: 8) {
                    Button {
                        onKeepCopy()
                    } label: {
                        Text("Keep Copy")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        onKeepBoth()
                    } label: {
                        Text("Keep Both")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(theme.listBgColor)
        } else {
            HStack(spacing: 10) {
                Spacer()
                Button("Keep Both") { onKeepBoth() }
                    .buttonStyle(.bordered)
                Button("Keep Copy") { onKeepCopy() }
                    .buttonStyle(.bordered)
                Button("Keep Original") { onKeepOriginal() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(theme.listBgColor)
        }
    }
    #endif

    private var paneHeaders: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Original")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.dimTextColor)
                Text(originalTitle.isEmpty ? "Untitled" : originalTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.headingColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle()
                .fill(theme.hairlineColor)
                .frame(width: 0.5)

            VStack(alignment: .leading, spacing: 2) {
                Text("Conflicted Copy")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.dimTextColor)
                Text(copyTitle.isEmpty ? "Untitled" : copyTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.headingColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(theme.listBgColor)
    }

    private func paneCell(
        lineNumber: Int?,
        text: String?,
        kind: CellKind,
        isRightSide: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(lineNumber.map(String.init) ?? "")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(theme.dimTextColor.opacity(0.5))
                .frame(width: 30, alignment: .trailing)

            Text(displayText(text))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(theme.textColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(cellBackground(for: kind, isRightSide: isRightSide))
        .accessibilityLabel(cellAccessibilityLabel(text: text, kind: kind, isRightSide: isRightSide))
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Button("Cancel") {
                onDismiss()
            }
            .keyboardShortcut(.cancelAction)

            Spacer()

            Button("Keep Both") {
                onKeepBoth()
            }

            Button("Keep Copy") {
                onKeepCopy()
            }

            Button("Keep Original") {
                onKeepOriginal()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(theme.listBgColor)
    }

    private func displayText(_ text: String?) -> String {
        guard let text else { return " " }
        return text.isEmpty ? " " : text
    }

    private func cellBackground(for kind: CellKind, isRightSide: Bool) -> Color {
        switch kind {
        case .unchanged:
            return Color.clear
        case .removed:
            return theme.dangerColor.opacity(0.13)
        case .added:
            return theme.successColor.opacity(0.13)
        case .changed:
            return isRightSide
                ? theme.successColor.opacity(0.13)
                : theme.dangerColor.opacity(0.13)
        case .empty:
            return theme.codeBgColor.opacity(0.45)
        }
    }

    private func cellAccessibilityLabel(text: String?, kind: CellKind, isRightSide: Bool) -> String {
        let paneName = isRightSide ? "Conflicted Copy" : "Original"
        guard let text else { return "\(paneName): empty" }
        switch kind {
        case .unchanged:
            return "\(paneName): \(text)"
        case .removed, .added, .changed:
            return "\(paneName) differs: \(text)"
        case .empty:
            return "\(paneName): empty"
        }
    }

    private enum RawDiffOp {
        case unchanged(String)
        case removed(String)
        case added(String)
    }

    private static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private static func buildAlignedRows(original: String, copy: String) -> [AlignedRow] {
        let ops = diffLines(from: splitLines(original), to: splitLines(copy))

        var rows: [AlignedRow] = []
        rows.reserveCapacity(ops.count)

        var leftLine = 1
        var rightLine = 1
        var pendingRemoved: [String] = []
        var pendingAdded: [String] = []

        func flushPending() {
            guard !pendingRemoved.isEmpty || !pendingAdded.isEmpty else { return }
            let count = max(pendingRemoved.count, pendingAdded.count)
            for idx in 0..<count {
                let hasLeft = idx < pendingRemoved.count
                let hasRight = idx < pendingAdded.count

                let leftNum: Int? = hasLeft ? leftLine : nil
                let rightNum: Int? = hasRight ? rightLine : nil
                if hasLeft { leftLine += 1 }
                if hasRight { rightLine += 1 }

                let leftKind: CellKind = hasLeft ? (hasRight ? .changed : .removed) : .empty
                let rightKind: CellKind = hasRight ? (hasLeft ? .changed : .added) : .empty

                rows.append(
                    AlignedRow(
                        id: rows.count,
                        leftLineNumber: leftNum,
                        leftText: hasLeft ? pendingRemoved[idx] : nil,
                        leftKind: leftKind,
                        rightLineNumber: rightNum,
                        rightText: hasRight ? pendingAdded[idx] : nil,
                        rightKind: rightKind
                    )
                )
            }
            pendingRemoved.removeAll(keepingCapacity: true)
            pendingAdded.removeAll(keepingCapacity: true)
        }

        for op in ops {
            switch op {
            case let .unchanged(line):
                flushPending()
                rows.append(
                    AlignedRow(
                        id: rows.count,
                        leftLineNumber: leftLine,
                        leftText: line,
                        leftKind: .unchanged,
                        rightLineNumber: rightLine,
                        rightText: line,
                        rightKind: .unchanged
                    )
                )
                leftLine += 1
                rightLine += 1
            case let .removed(line):
                pendingRemoved.append(line)
            case let .added(line):
                pendingAdded.append(line)
            }
        }
        flushPending()
        return rows
    }

    private static func diffLines(from oldLines: [String], to newLines: [String]) -> [RawDiffOp] {
        var prefixCount = 0
        let minCount = min(oldLines.count, newLines.count)
        while prefixCount < minCount && oldLines[prefixCount] == newLines[prefixCount] {
            prefixCount += 1
        }

        var suffixCount = 0
        let remainingOld = oldLines.count - prefixCount
        let remainingNew = newLines.count - prefixCount
        let maxSuffix = min(remainingOld, remainingNew)
        while suffixCount < maxSuffix
            && oldLines[oldLines.count - 1 - suffixCount] == newLines[newLines.count - 1 - suffixCount] {
            suffixCount += 1
        }

        let midOld = Array(oldLines[prefixCount..<(oldLines.count - suffixCount)])
        let midNew = Array(newLines[prefixCount..<(newLines.count - suffixCount)])

        var result: [RawDiffOp] = []
        result.reserveCapacity(oldLines.count + newLines.count)

        for i in 0..<prefixCount {
            result.append(.unchanged(oldLines[i]))
        }

        let m = midOld.count
        let n = midNew.count

        if m == 0 {
            for line in midNew { result.append(.added(line)) }
        } else if n == 0 {
            for line in midOld { result.append(.removed(line)) }
        } else if m * n <= 2_000_000 {
            let cols = n + 1
            var dp = Array(repeating: Int32(0), count: (m + 1) * cols)
            for i in stride(from: m - 1, through: 0, by: -1) {
                let rowOffset = i * cols
                let nextRowOffset = (i + 1) * cols
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if midOld[i] == midNew[j] {
                        dp[rowOffset + j] = dp[nextRowOffset + j + 1] + 1
                    } else {
                        dp[rowOffset + j] = max(dp[nextRowOffset + j], dp[rowOffset + j + 1])
                    }
                }
            }

            var i = 0
            var j = 0
            while i < m && j < n {
                if midOld[i] == midNew[j] {
                    result.append(.unchanged(midOld[i]))
                    i += 1
                    j += 1
                } else if dp[(i + 1) * cols + j] >= dp[i * cols + j + 1] {
                    result.append(.removed(midOld[i]))
                    i += 1
                } else {
                    result.append(.added(midNew[j]))
                    j += 1
                }
            }
            while i < m {
                result.append(.removed(midOld[i]))
                i += 1
            }
            while j < n {
                result.append(.added(midNew[j]))
                j += 1
            }
        } else {
            let diff = midNew.difference(from: midOld)
            var removedOffsets = Set<Int>()
            var insertedOffsets: [Int: String] = [:]
            for change in diff {
                switch change {
                case let .remove(offset, _, _):
                    removedOffsets.insert(offset)
                case let .insert(offset, element, _):
                    insertedOffsets[offset] = element
                }
            }

            var oldIdx = 0
            var newIdx = 0
            while oldIdx < m || newIdx < n {
                if oldIdx < m && removedOffsets.contains(oldIdx) {
                    result.append(.removed(midOld[oldIdx]))
                    oldIdx += 1
                } else if newIdx < n, let inserted = insertedOffsets[newIdx] {
                    result.append(.added(inserted))
                    newIdx += 1
                } else if oldIdx < m && newIdx < n {
                    result.append(.unchanged(midOld[oldIdx]))
                    oldIdx += 1
                    newIdx += 1
                } else if oldIdx < m {
                    result.append(.removed(midOld[oldIdx]))
                    oldIdx += 1
                } else {
                    result.append(.added(midNew[newIdx]))
                    newIdx += 1
                }
            }
        }

        let suffixStart = oldLines.count - suffixCount
        for i in suffixStart..<oldLines.count {
            result.append(.unchanged(oldLines[i]))
        }

        return result
    }
}
