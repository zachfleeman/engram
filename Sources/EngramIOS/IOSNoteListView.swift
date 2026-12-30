import SwiftUI
import EngramCore
import EngramEditor

struct IOSNoteListView: View {
    @Bindable var store: LibraryStore
    @Bindable var preferences: AppPreferences
    let theme: EngramTheme
    let showSidebarButton: Bool
    var toolbarColorSchemeOverride: ColorScheme? = nil
    let onToggleSidebar: (() -> Void)?
    let onSelectNote: () -> Void
    let onOpenSettings: () -> Void

    @State private var pendingDeleteID: String? = nil
    @State private var isSearchOpen: Bool = false
    @FocusState private var searchFieldFocused: Bool

    private static let quickOperators = ["@todo", "@untagged", "@images", "@code", "@today", "@locked"]

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            VStack(spacing: 0) {
                if isSearchOpen || !store.searchText.isEmpty {
                    inlineSearchBar
                }
                contentBody
            }
            .background(theme.listBgColor.ignoresSafeArea())

            if store.activeSection != .trash {
                floatingComposeButton
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(toolbarColorSchemeOverride ?? (theme.isDark ? .dark : .light), for: .navigationBar)
        .toolbarBackground(theme.listBgColor, for: .navigationBar)
        .toolbarBackgroundVisibility(toolbarColorSchemeOverride != nil ? .visible : .hidden, for: .navigationBar)
        .toolbar { listToolbar }
        .alert(
            "Delete Note Permanently?",
            isPresented: Binding(
                get: { pendingDeleteID != nil },
                set: { if !$0 { pendingDeleteID = nil } }
            )
        ) {
            Button("Delete Permanently", role: .destructive) {
                if let id = pendingDeleteID {
                    pendingDeleteID = nil
                    Task { await store.permanentlyDelete(noteIDs: [id]) }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteID = nil
            }
        } message: {
            Text("This cannot be undone.")
        }
    }

    // MARK: - On-Demand Search Bar

    private var inlineSearchBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundStyle(theme.dimTextColor)

                TextField(
                    "",
                    text: Binding(
                        get: { store.searchText },
                        set: { store.updateSearch($0) }
                    ),
                    prompt: Text("Search notes or @todo…").foregroundStyle(theme.dimTextColor.opacity(0.7))
                )
                .font(.system(size: 15))
                .foregroundStyle(theme.textColor)
                .tint(theme.accentColor)
                .focused($searchFieldFocused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)

                if !store.searchText.isEmpty {
                    Button {
                        store.updateSearch("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(theme.dimTextColor.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }

                Button("Cancel") {
                    store.updateSearch("")
                    searchFieldFocused = false
                    withAnimation(.easeOut(duration: 0.18)) {
                        isSearchOpen = false
                    }
                }
                .font(.system(size: 14.5))
                .foregroundStyle(theme.accentColor)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(theme.codeBgColor)
            )
            .padding(.horizontal, 14)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Self.quickOperators, id: \.self) { op in
                        Button(op) {
                            let trimmed = store.searchText.trimmingCharacters(in: .whitespaces)
                            store.updateSearch(trimmed.isEmpty ? "\(op) " : "\(trimmed) \(op) ")
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(theme.codeBgColor))
                        .foregroundStyle(theme.textColor)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
            }

            Rectangle()
                .fill(theme.hairlineColor.opacity(0.7))
                .frame(height: 0.5)
        }
        .padding(.top, 6)
        .background(theme.listBgColor)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: - Floating Compose Button

    private var floatingComposeButton: some View {
        Button {
            Task {
                await store.createNewNote()
                onSelectNote()
            }
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(theme.onAccentColor)
                .frame(width: 56, height: 56)
                .background(
                    Circle()
                        .fill(theme.accentColor)
                        .shadow(color: Color.black.opacity(theme.isDark ? 0.45 : 0.22), radius: 10, x: 0, y: 5)
                )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                Task {
                    await store.createNewNote()
                    onSelectNote()
                }
            } label: {
                Label("New Note", systemImage: "square.and.pencil")
            }
            Button {
                Task {
                    await store.openDailyNote()
                    onSelectNote()
                }
            } label: {
                Label("Daily Note", systemImage: "calendar")
            }
            Button {
                Task {
                    _ = await store.createCanvasNote()
                    onSelectNote()
                }
            } label: {
                Label("New Canvas", systemImage: "rectangle.3.group")
            }
        }
        .padding(.trailing, 20)
        .padding(.bottom, 22)
        .accessibilityLabel("New Note")
    }

    // MARK: - Content

    @ViewBuilder
    private var contentBody: some View {
        if preferences.showAsTable {
            propertyTableBody
        } else if store.noteSummaries.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: store.searchText.isEmpty ? "note.text" : "magnifyingglass")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(theme.dimTextColor.opacity(0.6))
                Text(store.searchText.isEmpty ? "No Notes" : "No Results")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(theme.dimTextColor)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.listBgColor)
        } else {
            notesListBody
        }
    }

    private var propertyTableBody: some View {
        PropertyTableView(
            rows: store.propertyRows,
            selectedNoteID: store.activeNote?.id,
            theme: theme,
            onSelectNote: { id in
                Task {
                    await store.selectNote(id: id)
                    onSelectNote()
                }
            },
            onUpdateProperty: { noteID, key, newValue in
                Task {
                    if let note = try? await store.engine.reader.fetchNote(id: noteID), !note.locked, !note.readOnly {
                        let updated = FrontMatterParser.setProperty(key: key, value: newValue, in: note.body)
                        _ = try? await store.engine.updateNoteBody(id: noteID, body: updated)
                        await store.refreshPropertyRows()
                        await store.refreshAll()
                    }
                }
            }
        )
        .task(id: store.activeSection) {
            await store.refreshPropertyRows()
        }
    }

    private var notesListBody: some View {
        List {
            ForEach(store.noteSummaries) { summary in
                noteRow(for: summary)
            }
            Color.clear
                .frame(height: 84)
                .listRowBackground(theme.listBgColor)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(theme.listBgColor)
        .refreshable {
            if preferences.syncMode == .icloud {
                await store.onSyncCloudKitNow?()
            }
        }
    }

    @ViewBuilder
    private func noteRow(for summary: NoteSummary) -> some View {
        let isSelected = (!showSidebarButton && store.activeNote?.id == summary.id)
        let thumb: UIImage? = {
            guard !preferences.hideAttachmentsInList,
                  let hash = summary.firstImageBlobHash else { return nil }
            return store.thumbnailImage(forBlobHash: hash)
        }()

        Button {
            Task {
                await store.selectNote(id: summary.id)
                onSelectNote()
            }
        } label: {
            IOSNoteRowCard(
                summary: summary,
                thumbnail: thumb,
                showTags: preferences.showTagsInList,
                isSelected: isSelected,
                density: preferences.listDensity,
                theme: theme
            )
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .listRowBackground(theme.listBgColor)
        .listRowSeparatorTint(theme.hairlineColor.opacity(0.65))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Task { await store.togglePin(noteIDs: [summary.id]) }
            } label: {
                Label(summary.pinned ? "Unpin" : "Pin", systemImage: summary.pinned ? "pin.slash" : "pin")
            }
            .tint(theme.accentColor)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            trailingSwipeButtons(for: summary)
        }
        .contextMenu {
            rowContextMenu(for: summary)
        }
    }

    @ViewBuilder
    private func trailingSwipeButtons(for summary: NoteSummary) -> some View {
        if summary.trashed {
            Button(role: .destructive) {
                pendingDeleteID = summary.id
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                Task { await store.setTrashed(noteIDs: [summary.id], trashed: false) }
            } label: {
                Label("Put Back", systemImage: "arrow.uturn.backward")
            }
            .tint(.green)
        } else {
            Button(role: .destructive) {
                Task { await store.setTrashed(noteIDs: [summary.id], trashed: true) }
            } label: {
                Label("Trash", systemImage: "trash")
            }
            Button {
                Task { await store.setArchived(noteIDs: [summary.id], archived: !summary.archived) }
            } label: {
                Label(summary.archived ? "Unarchive" : "Archive", systemImage: "archivebox")
            }
            .tint(.orange)
        }
    }

    @ViewBuilder
    private func rowContextMenu(for summary: NoteSummary) -> some View {
        Button(summary.pinned ? "Unpin" : "Pin") {
            Task { await store.togglePin(noteIDs: [summary.id]) }
        }
        Button("Duplicate") {
            Task { await store.duplicateNotes(ids: [summary.id]) }
        }
        Button("Copy Link") {
            UIPasteboard.general.string = "engram://open-note?id=\(summary.id)"
        }
        Divider()
        if summary.trashed {
            Button("Put Back") {
                Task { await store.setTrashed(noteIDs: [summary.id], trashed: false) }
            }
            Button("Delete Immediately…", role: .destructive) {
                pendingDeleteID = summary.id
            }
        } else {
            Button(summary.archived ? "Unarchive" : "Archive") {
                Task { await store.setArchived(noteIDs: [summary.id], archived: !summary.archived) }
            }
            Button("Move to Trash", role: .destructive) {
                Task { await store.setTrashed(noteIDs: [summary.id], trashed: true) }
            }
        }
    }

    // MARK: - Clean Top Bar

    @ToolbarContentBuilder
    private var listToolbar: some ToolbarContent {
        if showSidebarButton, let onToggleSidebar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: onToggleSidebar) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(theme.dimTextColor)
                }
                .accessibilityLabel("Sidebar")
            }
        }

        ToolbarItem(placement: .principal) {
            Text(store.activeSection.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(theme.headingColor)
                .lineLimit(1)
        }

        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) {
                    isSearchOpen.toggle()
                }
                if isSearchOpen {
                    searchFieldFocused = true
                } else {
                    store.updateSearch("")
                    searchFieldFocused = false
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(isSearchOpen ? theme.accentColor : theme.dimTextColor)
            }
            .accessibilityLabel("Search")

            Menu {
                Section("Sort By") {
                    ForEach(NoteSortOrder.allCases, id: \.self) { order in
                        Button {
                            preferences.sortOrder = order
                            Task { await store.refreshNotesListOnly() }
                        } label: {
                            HStack {
                                Text(order.label)
                                if preferences.sortOrder == order {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Section("Preview") {
                    ForEach(NoteListDensity.allCases, id: \.self) { density in
                        Button {
                            preferences.listDensity = density
                        } label: {
                            HStack {
                                Text(density.label)
                                if preferences.listDensity == density {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Toggle("Show Thumbnails", isOn: Binding(
                    get: { !preferences.hideAttachmentsInList },
                    set: { preferences.hideAttachmentsInList = !$0 }
                ))
                Toggle("Show Tags", isOn: $preferences.showTagsInList)
                Toggle("View as Table", isOn: $preferences.showAsTable)
                Divider()
                Button("Daily Note") {
                    Task {
                        await store.openDailyNote()
                        onSelectNote()
                    }
                }
                Button("New Canvas") {
                    Task {
                        _ = await store.createCanvasNote()
                        onSelectNote()
                    }
                }
                Divider()
                Button("Settings") { onOpenSettings() }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.dimTextColor)
            }
        }
    }
}

private struct IOSNoteRowCard: View {
    let summary: NoteSummary
    let thumbnail: UIImage?
    let showTags: Bool
    let isSelected: Bool
    let density: NoteListDensity
    let theme: EngramTheme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: density == .compact ? 4 : 5) {
                HStack(spacing: 5) {
                    if summary.isConflict {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.warningColor)
                    }
                    if summary.pinned || summary.pinnedInScope {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.accentColor.opacity(0.9))
                    }
                    if summary.locked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.dimTextColor.opacity(0.75))
                    }
                    Text(summary.displayTitle)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.headingColor)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                if density != .compact && !summary.locked && !summary.snippet.isEmpty {
                    Text(summary.snippet)
                        .font(.system(size: 14))
                        .foregroundStyle(theme.dimTextColor)
                        .lineSpacing(2)
                        .lineLimit(density == .expanded ? 3 : 2)
                }

                HStack(spacing: 8) {
                    Text(Self.formatRelativeDate(ms: summary.modifiedAt))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.dimTextColor.opacity(0.7))

                    if summary.totalTodos > 0 {
                        HStack(spacing: 4) {
                            ZStack {
                                Circle().stroke(theme.dimTextColor.opacity(0.28), lineWidth: 1.8)
                                Circle()
                                    .trim(from: 0, to: CGFloat(summary.todoDone) / CGFloat(max(1, summary.totalTodos)))
                                    .stroke(theme.accentColor, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                            }
                            .frame(width: 12, height: 12)
                            Text("\(summary.todoDone)/\(summary.totalTodos)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.dimTextColor.opacity(0.75))
                                .monospacedDigit()
                        }
                    }

                    if showTags && density != .compact && !summary.tags.isEmpty {
                        ForEach(summary.tags.prefix(thumbnail != nil ? 1 : 2), id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.tagFgColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(theme.tagBgColor))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(.top, 1)
            }

            if density != .compact, let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 60, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(theme.hairlineColor.opacity(0.7), lineWidth: 0.5)
                    )
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, density == .compact ? 11 : 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isSelected ? theme.accentColor.opacity(theme.isDark ? 0.16 : 0.10) : Color.clear)
        .overlay(alignment: .leading) {
            if isSelected {
                Rectangle()
                    .fill(theme.accentColor)
                    .frame(width: 3)
            }
        }
        .contentShape(Rectangle())
    }

    private static func formatRelativeDate(ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let now = Date()
        let diff = now.timeIntervalSince(date)
        if diff >= 0 && diff < 60 { return "Just now" }
        if diff >= 60 && diff < 3600 { return "\(Int(diff / 60)) min ago" }
        let cal = Calendar.current
        if cal.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        if cal.component(.year, from: date) == cal.component(.year, from: now) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}
