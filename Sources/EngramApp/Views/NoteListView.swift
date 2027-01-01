import SwiftUI
import EngramCore

struct NoteListView: View {
    @Bindable var store: LibraryStore
    let theme: EngramTheme
    let hasLeadingTrafficLights: Bool
    let onOpenInNewWindow: (String) -> Void
    var searchFieldFocused: FocusState<Bool>.Binding

    @State private var pendingPermanentDeleteIDs: Set<String>? = nil
    @State private var hoveredNoteID: String? = nil
    @State private var isHeaderHovering: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let searchOperators: [String] = [
        "@todo", "@done", "@task", "@untagged", "@pinned", "@locked",
        "@today", "@yesterday", "@last7days", "@images", "@attachments",
        "@code", "@wikilinks", "@backlinks", "@readonly", "@title", "@ocr"
    ]

    private var activeOperatorSuggestions: [String] {
        guard let lastToken = store.searchText.split(separator: " ", omittingEmptySubsequences: false).last,
              lastToken.hasPrefix("@") else {
            return []
        }
        let q = String(lastToken).lowercased()
        return Self.searchOperators.filter { $0.hasPrefix(q) && $0 != q }
    }

    private func isRowSelected(_ summary: NoteSummary) -> Bool {
        store.selectedNoteIDs.contains(summary.id)
            || (store.selectedNoteIDs.isEmpty && store.activeNote?.id == summary.id)
    }

    var body: some View {
        let isSearchFocused = searchFieldFocused.wrappedValue

        VStack(spacing: 0) {
            // Header: Section Title (as Sort/Preview Menu) + Tactile New Note Button
            HStack(spacing: 6) {
                Menu {
                    Section("Sort By") {
                        ForEach(NoteSortOrder.allCases, id: \.self) { order in
                            Button {
                                store.preferences.sortOrder = order
                                Task { await store.refreshNotesListOnly() }
                            } label: {
                                HStack {
                                    Text(order.label)
                                    if store.preferences.sortOrder == order {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                    Section("Preview") {
                        ForEach(NoteListDensity.allCases, id: \.self) { density in
                            Button {
                                store.preferences.listDensity = density
                            } label: {
                                HStack {
                                    Text(density.label)
                                    if store.preferences.listDensity == density {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                    Toggle("Show Thumbnails", isOn: Binding(
                        get: { !store.preferences.hideAttachmentsInList },
                        set: { store.preferences.hideAttachmentsInList = !$0 }
                    ))
                    Toggle("Show Tags", isOn: Binding(
                        get: { store.preferences.showTagsInList },
                        set: { store.preferences.showTagsInList = $0 }
                    ))
                } label: {
                    HStack(spacing: 5) {
                        Text(store.activeSection.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(theme.headingColor)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(theme.dimTextColor.opacity(0.65))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(isHeaderHovering ? 0.06 : 0))
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .onHover { inside in
                    withAnimation(EngramMotion.hover(entering: inside, reduceMotion: reduceMotion)) {
                        isHeaderHovering = inside
                    }
                }

                Spacer()

                Button {
                    Task { await store.createNewNote() }
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 14.5, weight: .regular))
                        .foregroundStyle(theme.dimTextColor)
                }
                .buttonStyle(EngramToolbarButtonStyle())
                .help("New Note")
            }
            .padding(.leading, hasLeadingTrafficLights ? 76 : 9)
            .padding(.trailing, 8)
            .frame(height: 40)

            // Search Field with crisp macOS focus ring + `@` operator suggestions
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isSearchFocused ? theme.accentColor : theme.dimTextColor.opacity(0.8))
                    TextField("Search", text: Binding(
                        get: { store.searchText },
                        set: { store.updateSearch($0) }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.textColor)
                    .focused(searchFieldFocused)
                    .onExitCommand {
                        if !store.searchText.isEmpty {
                            store.updateSearch("")
                        } else {
                            searchFieldFocused.wrappedValue = false
                        }
                    }

                    if !store.searchText.isEmpty {
                        Button {
                            store.updateSearch("")
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(theme.dimTextColor.opacity(0.75))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSearchFocused ? theme.editorBgColor : Color.primary.opacity(theme.isDark ? 0.07 : 0.045))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(
                            isSearchFocused ? theme.accentColor.opacity(0.45) : Color.primary.opacity(0.06),
                            lineWidth: isSearchFocused ? 1 : 0.5
                        )
                )
                .shadow(
                    color: isSearchFocused ? theme.accentColor.opacity(0.18) : .clear,
                    radius: isSearchFocused ? 3 : 0
                )
                .animation(.easeOut(duration: 0.12), value: isSearchFocused)

                let suggestions = activeOperatorSuggestions
                if !suggestions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(suggestions.prefix(6), id: \.self) { op in
                                Button(op) {
                                    applySearchOperator(op)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(theme.textColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                        .fill(theme.selectionBgColor)
                                )
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            // Note List
            if store.noteSummaries.isEmpty {
                emptyListState
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(store.noteSummaries.enumerated()), id: \.element.id) { idx, summary in
                            let selected = isRowSelected(summary)
                            let hovered = (hoveredNoteID == summary.id)
                            let nextSelectedOrHovered: Bool = {
                                guard idx + 1 < store.noteSummaries.count else { return true }
                                let next = store.noteSummaries[idx + 1]
                                return isRowSelected(next) || hoveredNoteID == next.id
                            }()
                            let thumb: NSImage? = {
                                guard !store.preferences.hideAttachmentsInList,
                                      let hash = summary.firstImageBlobHash else { return nil }
                                return store.thumbnailImage(forBlobHash: hash)
                            }()

                            NoteRowCard(
                                summary: summary,
                                thumbnail: thumb,
                                showTags: store.preferences.showTagsInList,
                                isSelected: selected,
                                isHovered: hovered && !selected,
                                isAgentModified: store.agentModifiedNoteIDs.contains(summary.id),
                                showSeparator: !selected && !hovered && !nextSelectedOrHovered,
                                density: store.preferences.listDensity,
                                theme: theme
                            )
                            .onHover { inside in
                                withAnimation(EngramMotion.hover(entering: inside, reduceMotion: reduceMotion)) {
                                    hoveredNoteID = inside ? summary.id : (hoveredNoteID == summary.id ? nil : hoveredNoteID)
                                }
                            }
                            .onTapGesture {
                                let cmdDown = NSEvent.modifierFlags.contains(.command)
                                Task { await store.selectNote(id: summary.id, extendSelection: cmdDown) }
                            }
                            .draggable(summary.id)
                            .contextMenu {
                                noteContextMenu(for: summary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                .focusable(false)
            }
        }
        .background(theme.listBgColor)
        .onKeyPress(.upArrow) {
            Task { await store.moveNoteSelection(delta: -1) }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if searchFieldFocused.wrappedValue {
                searchFieldFocused.wrappedValue = false
            }
            Task { await store.moveNoteSelection(delta: 1) }
            return .handled
        }
        .onKeyPress(.return) {
            store.editorController.focusEditor()
            return .handled
        }
        .confirmationDialog(
            "Delete Immediately?",
            isPresented: Binding(
                get: { pendingPermanentDeleteIDs != nil },
                set: { if !$0 { pendingPermanentDeleteIDs = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let ids = pendingPermanentDeleteIDs {
                    pendingPermanentDeleteIDs = nil
                    Task { await store.permanentlyDelete(noteIDs: ids) }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingPermanentDeleteIDs = nil
            }
        } message: {
            Text("This action cannot be undone.")
        }
    }

    private func applySearchOperator(_ op: String) {
        var parts = store.searchText.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        if !parts.isEmpty {
            parts[parts.count - 1] = op
            store.updateSearch(parts.joined(separator: " ") + " ")
        } else {
            store.updateSearch(op + " ")
        }
    }

    // MARK: - Empty State

    private var emptyListState: some View {
        VStack {
            Spacer()
            Text(store.searchText.isEmpty ? "No Notes" : "No Results")
                .font(.system(size: 13))
                .foregroundStyle(theme.dimTextColor)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Context Menu

    @ViewBuilder
    private func noteContextMenu(for summary: NoteSummary) -> some View {
        let targets: Set<String> = store.selectedNoteIDs.contains(summary.id) ? store.selectedNoteIDs : [summary.id]
        let tagScope: String? = {
            if case let .tag(path) = store.activeSection { return path }
            return nil
        }()

        Button(summary.pinned ? "Unpin" : "Pin") {
            Task { await store.togglePin(noteIDs: targets) }
        }

        if let tagScope {
            Button(summary.pinnedInScope ? "Unpin in #\(tagScope)" : "Pin in #\(tagScope)") {
                Task { await store.togglePin(noteIDs: targets, inTagScope: tagScope) }
            }
        }

        if targets.count >= 2 {
            Button("Merge") {
                store.selectedNoteIDs = targets
                Task { await store.mergeSelectedNotes() }
            }
        }

        if targets.count == 1 {
            Button("Open in New Window") {
                onOpenInNewWindow(summary.id)
            }
        }

        Button("Duplicate") {
            Task { await store.duplicateNotes(ids: targets) }
        }

        Toggle("Read-Only", isOn: Binding(
            get: { summary.readOnly },
            set: { next in Task { await store.setReadOnly(noteIDs: targets, readOnly: next) } }
        ))

        if targets.count == 1 {
            Divider()
            Button("Copy Link") {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString("engram://open-note?id=\(summary.id)", forType: .string)
            }
        }

        if let tagScope, targets.count == 1 {
            Button("Remove #\(tagScope)") {
                Task { await store.removeTag(tagScope, fromNoteID: summary.id) }
            }
        }

        Divider()

        if summary.trashed {
            Button("Put Back") {
                Task { await store.setTrashed(noteIDs: targets, trashed: false) }
            }
            Button("Delete Immediately…", role: .destructive) {
                pendingPermanentDeleteIDs = targets
            }
        } else {
            Button(summary.archived ? "Unarchive" : "Archive") {
                Task { await store.setArchived(noteIDs: targets, archived: !summary.archived) }
            }
            Button("Move to Trash", role: .destructive) {
                Task { await store.setTrashed(noteIDs: targets, trashed: true) }
            }
        }
    }
}

private struct NoteRowCard: View {
    let summary: NoteSummary
    let thumbnail: NSImage?
    let showTags: Bool
    let isSelected: Bool
    let isHovered: Bool
    let isAgentModified: Bool
    let showSeparator: Bool
    let density: NoteListDensity
    let theme: EngramTheme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: density == .compact ? 3 : 4) {
                // Top Line: Title alone with quiet status glyphs (never crowded by date)
                HStack(alignment: .center, spacing: 5) {
                    if summary.isConflict {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 10))
                            .foregroundStyle(theme.warningColor)
                    }
                    if summary.pinned || summary.pinnedInScope {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(isSelected ? theme.accentColor : theme.dimTextColor.opacity(0.7))
                    }
                    if summary.locked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(theme.dimTextColor.opacity(0.7))
                    }
                    if isAgentModified {
                        Image(systemName: "sparkles")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(theme.accentColor)
                            .help("Updated by an external MCP agent")
                    }

                    Text(summary.displayTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.headingColor)
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }

                // Snippet Line(s)
                if density != .compact && !summary.locked && !summary.snippet.isEmpty {
                    Text(summary.snippet)
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.dimTextColor)
                        .lineSpacing(1.5)
                        .lineLimit(density == .expanded ? 3 : 2)
                }

                // Quiet Bottom Metadata Line: Relative Date + Todo Progress Ring + optional tags
                HStack(alignment: .center, spacing: 6) {
                    Text(Self.formatRelativeDate(ms: summary.modifiedAt))
                        .font(.system(size: 11))
                        .foregroundStyle(theme.dimTextColor.opacity(0.75))

                    if summary.totalTodos > 0 {
                        TodoProgressRing(
                            done: summary.todoDone,
                            total: summary.totalTodos,
                            accent: theme.accentColor,
                            dim: theme.dimTextColor
                        )
                    }

                    if showTags && density != .compact && !summary.tags.isEmpty {
                        ForEach(summary.tags.prefix(thumbnail != nil ? 1 : 2), id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(theme.dimTextColor.opacity(0.8))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(.top, density == .compact ? 0 : 1)
            }

            // Right-aligned image thumbnail preview
            if density != .compact, let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(theme.hairlineColor.opacity(0.8), lineWidth: 0.5)
                    )
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, 11)
        .padding(.vertical, density == .compact ? 8 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isSelected
                        ? theme.accentColor.opacity(theme.isDark ? 0.16 : 0.10)
                        : (isHovered ? Color.primary.opacity(theme.isDark ? 0.05 : 0.035) : Color.clear)
                )
        )
        .overlay(alignment: .leading) {
            if isSelected {
                Capsule()
                    .fill(theme.accentColor)
                    .frame(width: 3)
                    .padding(.vertical, 8)
                    .padding(.leading, 3)
            }
        }
        .padding(.horizontal, 8)
        .overlay(alignment: .bottom) {
            if showSeparator {
                Rectangle()
                    .fill(theme.hairlineColor.opacity(0.65))
                    .frame(height: 0.5)
                    .padding(.horizontal, 18)
            }
        }
        .contentShape(Rectangle())
    }

    private static func formatRelativeDate(ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let now = Date()
        let diff = now.timeIntervalSince(date)
        if diff >= 0 && diff < 60 {
            return "Just now"
        }
        if diff >= 60 && diff < 3600 {
            let mins = Int(diff / 60)
            return "\(mins) min ago"
        }
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if cal.isDateInYesterday(date) {
            return "Yesterday"
        }
        if cal.component(.year, from: date) == cal.component(.year, from: now) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

private struct TodoProgressRing: View {
    let done: Int
    let total: Int
    let accent: Color
    let dim: Color

    var body: some View {
        ZStack {
            Circle()
                .stroke(dim.opacity(0.28), lineWidth: 1.8)
            Circle()
                .trim(from: 0, to: total > 0 ? CGFloat(done) / CGFloat(total) : 0)
                .stroke(accent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 11, height: 11)
        .accessibilityLabel("\(done) of \(total) completed")
    }
}
