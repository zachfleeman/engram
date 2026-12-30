import SwiftUI
import EngramCore

struct VersionHistorySheet: View {
    let noteTitle: String
    let currentBody: String
    let revisions: [NoteRevision]
    let theme: EngramTheme
    let loadRevisionBody: @MainActor (String) async -> String?
    let onRestore: (String) -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var selectedRevisionID: String?
    @State private var displayMode: DisplayMode = .diff
    @State private var loadedBodies: [String: String] = [:]
    @State private var isLoadingBody: Bool = false
    @State private var diffLines: [LineDiffEntry] = []
    #if os(macOS)
    @FocusState private var isListFocused: Bool
    #endif

    private enum DisplayMode: String, CaseIterable {
        case diff = "Diff"
        case full = "Full"
    }

    private enum DiffKind: Equatable {
        case unchanged
        case added
        case removed
    }

    private struct LineDiffEntry: Identifiable, Equatable {
        let id: Int
        let kind: DiffKind
        let text: String
    }

    init(
        noteTitle: String,
        currentBody: String,
        revisions: [NoteRevision],
        theme: EngramTheme,
        loadRevisionBody: @escaping @MainActor (String) async -> String?,
        onRestore: @escaping (String) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.noteTitle = noteTitle
        self.currentBody = currentBody
        self.revisions = revisions
        self.theme = theme
        self.loadRevisionBody = loadRevisionBody
        self.onRestore = onRestore
        self.onDismiss = onDismiss
    }

    private var selectedRevision: NoteRevision? {
        guard let selectedRevisionID else { return nil }
        return revisions.first { $0.id == selectedRevisionID }
    }

    private var selectedBody: String {
        guard let id = selectedRevisionID else { return "" }
        if let cached = loadedBodies[id] {
            return cached
        }
        return selectedRevision?.body ?? ""
    }

    var body: some View {
        #if os(macOS)
        macOSBody
            .onAppear {
                if selectedRevisionID == nil {
                    selectedRevisionID = revisions.first?.id
                }
                if !revisions.isEmpty {
                    isListFocused = true
                }
            }
            .onChange(of: revisions) { _, updated in
                if let currentID = selectedRevisionID, !updated.contains(where: { $0.id == currentID }) {
                    selectedRevisionID = updated.first?.id
                } else if selectedRevisionID == nil {
                    selectedRevisionID = updated.first?.id
                }
            }
            .onChange(of: currentBody) { _, _ in
                if let id = selectedRevisionID, let body = loadedBodies[id] {
                    diffLines = Self.computeLineDiff(from: currentBody, to: body)
                }
            }
            .task(id: selectedRevisionID) {
                await loadSelectedRevision()
            }
            .onKeyPress(.upArrow) {
                moveSelection(delta: -1)
                return .handled
            }
            .onKeyPress(.downArrow) {
                moveSelection(delta: 1)
                return .handled
            }
        #else
        iosBody
            .onAppear {
                if selectedRevisionID == nil {
                    selectedRevisionID = revisions.first?.id
                }
            }
            .onChange(of: revisions) { _, updated in
                if let currentID = selectedRevisionID, !updated.contains(where: { $0.id == currentID }) {
                    selectedRevisionID = updated.first?.id
                } else if selectedRevisionID == nil {
                    selectedRevisionID = updated.first?.id
                }
            }
            .onChange(of: currentBody) { _, _ in
                if let id = selectedRevisionID, let body = loadedBodies[id] {
                    diffLines = Self.computeLineDiff(from: currentBody, to: body)
                }
            }
            .task(id: selectedRevisionID) {
                await loadSelectedRevision()
            }
        #endif
    }

    #if os(macOS)
    private var macOSBody: some View {
        VStack(spacing: 0) {
            headerBar

            Rectangle()
                .fill(theme.hairlineColor)
                .frame(height: 0.5)

            if revisions.isEmpty {
                Text("No History")
                    .font(.system(size: 13.5))
                    .foregroundStyle(theme.dimTextColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.editorBgColor)
            } else {
                HStack(spacing: 0) {
                    revisionListPane
                        .frame(width: 190)

                    Rectangle()
                        .fill(theme.hairlineColor)
                        .frame(width: 0.5)

                    contentPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            Rectangle()
                .fill(theme.hairlineColor)
                .frame(height: 0.5)

            footerBar
        }
        .frame(width: 720, height: 480)
        .background(theme.editorBgColor)
    }
    #endif

    #if os(iOS)
    private var iosBody: some View {
        NavigationStack {
            Group {
                if revisions.isEmpty {
                    ContentUnavailableView("No History", systemImage: "clock.arrow.circlepath")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(theme.editorBgColor)
                } else if horizontalSizeClass == .regular {
                    HStack(spacing: 0) {
                        revisionListPane
                            .frame(width: 210)

                        Rectangle()
                            .fill(theme.hairlineColor)
                            .frame(width: 0.5)

                        VStack(spacing: 0) {
                            HStack {
                                if let rev = selectedRevision {
                                    Text(Self.formattedTimestamp(for: rev.createdAt))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(theme.dimTextColor)
                                        .lineLimit(1)
                                }
                                Spacer()
                                viewModePicker
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(theme.listBgColor)

                            Rectangle()
                                .fill(theme.hairlineColor)
                                .frame(height: 0.5)

                            contentPane
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                } else {
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            Menu {
                                ForEach(revisions) { rev in
                                    Button {
                                        selectedRevisionID = rev.id
                                    } label: {
                                        if rev.id == selectedRevisionID {
                                            Label(Self.formattedTimestamp(for: rev.createdAt), systemImage: "checkmark")
                                        } else {
                                            Text(Self.formattedTimestamp(for: rev.createdAt))
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "clock")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(theme.dimTextColor)
                                    Text(selectedRevision.map { Self.formattedTimestamp(for: $0.createdAt) } ?? "Select Version")
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundStyle(theme.textColor)
                                        .lineLimit(1)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(theme.dimTextColor)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(theme.editorBgColor)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(theme.hairlineColor, lineWidth: 0.5)
                                )
                            }
                            .accessibilityLabel("Select revision")

                            Spacer(minLength: 6)

                            viewModePicker
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(theme.listBgColor)

                        Rectangle()
                            .fill(theme.hairlineColor)
                            .frame(height: 0.5)

                        contentPane
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .background(theme.editorBgColor)
            .navigationTitle(noteTitle.isEmpty ? "Version History" : noteTitle)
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("Restore") {
                        if let id = selectedRevisionID {
                            onRestore(id)
                        }
                    }
                    .disabled(selectedRevisionID == nil)
                }
            }
        }
    }

    private var viewModePicker: some View {
        Picker("View Mode", selection: $displayMode) {
            ForEach(DisplayMode.allCases, id: \.self) { mode in
                Text(mode.rawValue).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 112)
        .accessibilityLabel("Revision view mode")
    }

    private static func formattedTimestamp(for createdAtMs: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(createdAtMs) / 1000.0)
        let cal = Calendar.current
        let day: String
        if cal.isDateInToday(date) {
            day = "Today"
        } else if cal.isDateInYesterday(date) {
            day = "Yesterday"
        } else if cal.component(.year, from: date) == cal.component(.year, from: Date()) {
            day = date.formatted(.dateTime.month(.abbreviated).day())
        } else {
            day = date.formatted(.dateTime.month(.abbreviated).day().year())
        }
        let time = date.formatted(date: .omitted, time: .shortened)
        return "\(day), \(time)"
    }
    #endif

    private var headerBar: some View {
        HStack(spacing: 12) {
            Text(noteTitle.isEmpty ? "Untitled" : noteTitle)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(theme.headingColor)
                .lineLimit(1)

            Spacer()

            if !revisions.isEmpty {
                Picker("View Mode", selection: $displayMode) {
                    ForEach(DisplayMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 112)
                .accessibilityLabel("Revision view mode")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 42)
        .background(theme.listBgColor)
    }

    private var revisionListPane: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(revisions) { revision in
                    let isSelected = revision.id == selectedRevisionID
                    RevisionTimestampRow(
                        createdAtMs: revision.createdAt,
                        isSelected: isSelected,
                        theme: theme,
                        onSelect: {
                            if reduceMotion {
                                selectedRevisionID = revision.id
                            } else {
                                withAnimation(.easeOut(duration: 0.12)) {
                                    selectedRevisionID = revision.id
                                }
                            }
                        }
                    )
                }
            }
            .padding(.vertical, 4)
        }
        .background(theme.listBgColor)
        #if os(macOS)
        .focusable()
        .focused($isListFocused)
        .focusEffectDisabled()
        #endif
    }

    @ViewBuilder
    private var contentPane: some View {
        if isLoadingBody {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.editorBgColor)
        } else if displayMode == .diff {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(diffLines) { entry in
                        HStack(alignment: .top, spacing: 0) {
                            Text(marker(for: entry.kind))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(markerColor(for: entry.kind))
                                .frame(width: 22, alignment: .center)

                            Text(entry.text.isEmpty ? " " : entry.text)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(theme.textColor)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 2)
                        .background(lineBackground(for: entry.kind))
                        .accessibilityLabel(accessibilityDescription(for: entry))
                    }
                }
                .padding(.vertical, 10)
            }
            .background(theme.editorBgColor)
        } else {
            ScrollView {
                Text(selectedBody)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(theme.textColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(16)
            }
            .background(theme.editorBgColor)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Spacer()

            Button("Cancel") {
                onDismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button("Restore") {
                if let id = selectedRevisionID {
                    onRestore(id)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedRevisionID == nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(theme.listBgColor)
    }

    private func loadSelectedRevision() async {
        guard let id = selectedRevisionID,
              let revision = revisions.first(where: { $0.id == id }) else {
            diffLines = []
            isLoadingBody = false
            return
        }

        if let cached = loadedBodies[id] {
            isLoadingBody = false
            diffLines = Self.computeLineDiff(from: currentBody, to: cached)
            return
        }

        isLoadingBody = true
        let loaded = await loadRevisionBody(id)
        guard !Task.isCancelled else { return }

        let resolvedBody = loaded ?? revision.body
        loadedBodies[id] = resolvedBody
        isLoadingBody = false
        diffLines = Self.computeLineDiff(from: currentBody, to: resolvedBody)
    }

    private func moveSelection(delta: Int) {
        guard !revisions.isEmpty else { return }
        if let currentID = selectedRevisionID,
           let idx = revisions.firstIndex(where: { $0.id == currentID }) {
            let nextIdx = min(max(0, idx + delta), revisions.count - 1)
            selectedRevisionID = revisions[nextIdx].id
        } else {
            selectedRevisionID = revisions.first?.id
        }
    }

    private func marker(for kind: DiffKind) -> String {
        switch kind {
        case .added: "+"
        case .removed: "−"
        case .unchanged: " "
        }
    }

    private func markerColor(for kind: DiffKind) -> Color {
        switch kind {
        case .added: theme.successColor
        case .removed: theme.dangerColor
        case .unchanged: theme.dimTextColor.opacity(0.45)
        }
    }

    private func lineBackground(for kind: DiffKind) -> Color {
        switch kind {
        case .added: theme.successColor.opacity(0.14)
        case .removed: theme.dangerColor.opacity(0.14)
        case .unchanged: Color.clear
        }
    }

    private func accessibilityDescription(for entry: LineDiffEntry) -> String {
        switch entry.kind {
        case .added: "Added: \(entry.text)"
        case .removed: "Removed: \(entry.text)"
        case .unchanged: entry.text
        }
    }

    private static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private static func computeLineDiff(from baseline: String, to target: String) -> [LineDiffEntry] {
        let oldLines = splitLines(baseline)
        let newLines = splitLines(target)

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

        var rawResult: [(DiffKind, String)] = []
        rawResult.reserveCapacity(oldLines.count + newLines.count)

        for i in 0..<prefixCount {
            rawResult.append((.unchanged, oldLines[i]))
        }

        let m = midOld.count
        let n = midNew.count

        if m == 0 {
            for line in midNew {
                rawResult.append((.added, line))
            }
        } else if n == 0 {
            for line in midOld {
                rawResult.append((.removed, line))
            }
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
                    rawResult.append((.unchanged, midOld[i]))
                    i += 1
                    j += 1
                } else if dp[(i + 1) * cols + j] >= dp[i * cols + j + 1] {
                    rawResult.append((.removed, midOld[i]))
                    i += 1
                } else {
                    rawResult.append((.added, midNew[j]))
                    j += 1
                }
            }
            while i < m {
                rawResult.append((.removed, midOld[i]))
                i += 1
            }
            while j < n {
                rawResult.append((.added, midNew[j]))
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
                    rawResult.append((.removed, midOld[oldIdx]))
                    oldIdx += 1
                } else if newIdx < n, let inserted = insertedOffsets[newIdx] {
                    rawResult.append((.added, inserted))
                    newIdx += 1
                } else if oldIdx < m && newIdx < n {
                    rawResult.append((.unchanged, midOld[oldIdx]))
                    oldIdx += 1
                    newIdx += 1
                } else if oldIdx < m {
                    rawResult.append((.removed, midOld[oldIdx]))
                    oldIdx += 1
                } else {
                    rawResult.append((.added, midNew[newIdx]))
                    newIdx += 1
                }
            }
        }

        let suffixStart = oldLines.count - suffixCount
        for i in suffixStart..<oldLines.count {
            rawResult.append((.unchanged, oldLines[i]))
        }

        return rawResult.enumerated().map { idx, pair in
            LineDiffEntry(id: idx, kind: pair.0, text: pair.1)
        }
    }
}

private struct RevisionTimestampRow: View {
    let createdAtMs: Int64
    let isSelected: Bool
    let theme: EngramTheme
    let onSelect: () -> Void

    @State private var isHovered: Bool = false

    private var date: Date {
        Date(timeIntervalSince1970: Double(createdAtMs) / 1000.0)
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 2) {
                Text(formattedDay)
                    .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(theme.textColor)
                    .lineLimit(1)

                Text(formattedTime)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(theme.dimTextColor)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(rowBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(date.formatted(date: .abbreviated, time: .shortened))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var rowBackground: Color {
        if isSelected {
            return theme.selectionBgColor
        }
        if isHovered {
            return theme.selectionBgColor.opacity(0.4)
        }
        return Color.clear
    }

    private var formattedDay: String {
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return "Today"
        }
        if cal.isDateInYesterday(date) {
            return "Yesterday"
        }
        if cal.component(.year, from: date) == cal.component(.year, from: Date()) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    private var formattedTime: String {
        date.formatted(date: .omitted, time: .shortened)
    }
}
