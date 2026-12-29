import SwiftUI
import UniformTypeIdentifiers
import EngramCore

struct SidebarView: View {
    @Bindable var store: LibraryStore
    let theme: EngramTheme

    @State private var expandedTags: Set<String> = []
    @State private var isNotesExpanded: Bool = true
    @State private var hoveredRowID: String? = nil
    @State private var renamingTagPath: String? = nil
    @State private var renameDraft: String = ""
    @State private var renameLockedCount: Int = 0
    @State private var iconPickerTagPath: String? = nil
    @State private var iconSearchText: String = ""
    @State private var hoveredIconSymbol: String? = nil
    @State private var dropTargetedTag: String? = nil
    @State private var showEmptyTrashConfirmation: Bool = false

    @FocusState private var inlineRenameFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            // Only show workspace exit row while inside a workspace; invisible at rest
            if let workspace = store.activeWorkspace {
                Button {
                    Task { await store.exitWorkspace() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.sidebarDimColor)
                        Text(workspace)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(theme.sidebarTextColor)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 30)
                .padding(.bottom, 4)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    notesSectionWithSubsections

                    if !store.savedSearches.isEmpty {
                        Spacer().frame(height: 12)
                        ForEach(store.savedSearches) { saved in
                            savedSearchRow(saved)
                        }
                    }

                    if !store.tagTree.isEmpty {
                        Spacer().frame(height: 12)
                        ForEach(store.tagTree) { node in
                            tagTreeBranch(node: node, depth: 0)
                        }
                    }

                    Spacer().frame(height: 12)

                    sectionRow(.archive, icon: "archivebox", count: store.counts.archive)
                    sectionRow(.trash, icon: "trash", count: store.counts.trash)
                }
                .padding(.top, store.activeWorkspace == nil ? 34 : 4)
                .padding(.bottom, 10)
            }
            .scrollIndicators(.hidden)
        }
        .background(theme.sidebarBgColor)
        .confirmationDialog("Empty Trash?", isPresented: $showEmptyTrashConfirmation, titleVisibility: .visible) {
            Button("Empty Trash", role: .destructive) {
                Task { await store.emptyTrash() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This action cannot be undone.")
        }
    }

    // MARK: - Collapsible Notes Section

    @ViewBuilder
    private var notesSectionWithSubsections: some View {
        let hasSubsections = store.counts.untagged > 0
            || store.counts.todo > 0
            || store.counts.today > 0
            || store.counts.locked > 0
        let selected = store.activeSection == .notes
        let rowID = "section:notes"
        let showCount = (selected || hoveredRowID == rowID) && store.counts.notes > 0

        HStack(spacing: 2) {
            if hasSubsections {
                Button {
                    withAnimation(EngramMotion.disclosure(reduceMotion: reduceMotion)) {
                        isNotesExpanded.toggle()
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(theme.sidebarDimColor.opacity(0.65))
                        .rotationEffect(.degrees(isNotesExpanded ? 90 : 0))
                        .frame(width: 14, height: 18)
                }
                .buttonStyle(.plain)
            } else {
                Spacer().frame(width: 14)
            }

            Button {
                Task { await store.selectSection(.notes) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "note.text")
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(selected ? theme.sidebarAccentColor : theme.sidebarDimColor)
                        .frame(width: 18)
                    Text("Notes")
                        .font(.system(size: 13))
                        .foregroundStyle(selected ? theme.sidebarTextColor : theme.sidebarTextColor.opacity(0.9))
                        .lineLimit(1)
                    Spacer()
                    if showCount {
                        Text("\(store.counts.notes)")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.sidebarDimColor.opacity(0.75))
                            .monospacedDigit()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 4)
        .padding(.trailing, 10)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .fill(
                    selected
                        ? theme.sidebarSelectionColor
                        : (hoveredRowID == rowID ? theme.sidebarTextColor.opacity(0.05) : Color.clear)
                )
        )
        .padding(.horizontal, 8)
        .onHover { inside in
            withAnimation(EngramMotion.hover(entering: inside, reduceMotion: reduceMotion)) {
                hoveredRowID = inside ? rowID : (hoveredRowID == rowID ? nil : hoveredRowID)
            }
        }

        if isNotesExpanded {
            sectionRow(.untagged, icon: "tray", count: store.counts.untagged, hideIfZero: true, indent: 18)
            sectionRow(.todo, icon: "checkmark.circle", count: store.counts.todo, hideIfZero: true, indent: 18)
            sectionRow(.today, icon: "sun.max", count: store.counts.today, hideIfZero: true, indent: 18)
            sectionRow(.locked, icon: "lock", count: store.counts.locked, hideIfZero: true, indent: 18)
        }
    }

    // MARK: - Saved Search Row

    private func savedSearchRow(_ saved: SavedSearch) -> some View {
        let section = LibrarySection.savedSearch(id: saved.id, name: saved.name, query: saved.query)
        let selected = store.activeSection == section
        return Button {
            Task { await store.selectSection(section) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5))
                    .foregroundStyle(selected ? theme.sidebarAccentColor : theme.sidebarDimColor)
                    .frame(width: 18)
                Text(saved.name)
                    .font(.system(size: 13))
                    .foregroundStyle(selected ? theme.sidebarTextColor : theme.sidebarTextColor.opacity(0.88))
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(selected ? theme.sidebarSelectionColor : Color.clear)
            )
            .padding(.horizontal, 6)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Delete", role: .destructive) {
                Task { await store.deleteSavedSearch(id: saved.id) }
            }
        }
    }

    // MARK: - Section Row

    @ViewBuilder
    private func sectionRow(_ section: LibrarySection, icon: String, count: Int, hideIfZero: Bool = false, indent: CGFloat = 0) -> some View {
        if !hideIfZero || count > 0 || store.activeSection == section {
            let selected = store.activeSection == section
            let rowID = "section:\(section.title)"
            let showCount = (selected || hoveredRowID == rowID) && count > 0

            Button {
                Task { await store.selectSection(section) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: indent > 0 ? 12.5 : 13.5, weight: .regular))
                        .foregroundStyle(selected ? theme.sidebarAccentColor : theme.sidebarDimColor)
                        .frame(width: 18)
                    Text(section.title)
                        .font(.system(size: indent > 0 ? 12.5 : 13))
                        .foregroundStyle(selected ? theme.sidebarTextColor : theme.sidebarTextColor.opacity(0.88))
                        .lineLimit(1)
                    Spacer()
                    if showCount {
                        Text("\(count)")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.sidebarDimColor.opacity(0.75))
                            .monospacedDigit()
                    }
                }
                .padding(.leading, 10 + indent)
                .padding(.trailing, 10)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(
                            selected
                                ? theme.sidebarSelectionColor
                                : (hoveredRowID == rowID ? theme.sidebarTextColor.opacity(0.05) : Color.clear)
                        )
                )
                .padding(.horizontal, 8)
            }
            .buttonStyle(.plain)
            .onHover { inside in
                withAnimation(EngramMotion.hover(entering: inside, reduceMotion: reduceMotion)) {
                    hoveredRowID = inside ? rowID : (hoveredRowID == rowID ? nil : hoveredRowID)
                }
            }
            .contextMenu {
                if section == .trash && store.counts.trash > 0 {
                    Button("Empty Trash…", role: .destructive) {
                        showEmptyTrashConfirmation = true
                    }
                }
            }
        }
    }

    // MARK: - Recursive Tag Tree Row

    private func tagTreeBranch(node: TagTreeNode, depth: Int) -> AnyView {
        let isSelected = store.activeSection == .tag(node.path)
        let isExpanded = expandedTags.contains(node.path)
        let hasChildren = !node.children.isEmpty
        let isDropTarget = dropTargetedTag == node.path
        let isRenaming = renamingTagPath == node.path
        let symbol = TagIconResolver.symbol(forTagPath: node.path, customIcon: node.icon)
        let rowID = "tag:\(node.path)"
        let showCount = (isSelected || hoveredRowID == rowID) && node.totalCount > 0

        return AnyView(
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if hasChildren {
                        Button {
                            withAnimation(EngramMotion.disclosure(reduceMotion: reduceMotion)) {
                                if isExpanded { expandedTags.remove(node.path) }
                                else { expandedTags.insert(node.path) }
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(theme.sidebarDimColor.opacity(0.65))
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                                .frame(width: 14, height: 18)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Spacer().frame(width: 14)
                    }

                    if isRenaming {
                        VStack(alignment: .leading, spacing: 3) {
                            TextField("", text: $renameDraft)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13))
                                .foregroundStyle(theme.sidebarTextColor)
                                .focused($inlineRenameFocused)
                                .onSubmit { commitRename() }
                                .onExitCommand { renamingTagPath = nil }
                            if renameLockedCount > 0 {
                                Text("Locked notes won't change.")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(theme.sidebarDimColor)
                            }
                        }
                        .onAppear { inlineRenameFocused = true }
                    } else {
                        Button {
                            Task { await store.selectSection(.tag(node.path)) }
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: symbol)
                                    .font(.system(size: 12.5, weight: .regular))
                                    .foregroundStyle(isSelected ? theme.sidebarAccentColor : theme.sidebarDimColor)
                                    .frame(width: 16)
                                Text(node.name)
                                    .font(.system(size: 13))
                                    .foregroundStyle(isSelected ? theme.sidebarTextColor : theme.sidebarTextColor.opacity(0.88))
                                    .lineLimit(1)
                                Spacer()
                                if showCount {
                                    Text("\(node.totalCount)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(theme.sidebarDimColor.opacity(0.7))
                                        .monospacedDigit()
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, CGFloat(depth) * 14 + 4)
                .padding(.trailing, 10)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(
                            isDropTarget ? theme.sidebarAccentColor.opacity(0.24)
                            : (isSelected ? theme.sidebarSelectionColor
                               : (hoveredRowID == rowID ? theme.sidebarTextColor.opacity(0.05) : Color.clear))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .stroke(isDropTarget ? theme.sidebarAccentColor : Color.clear, lineWidth: 1.5)
                        )
                )
                .padding(.horizontal, 8)
                .onHover { inside in
                    withAnimation(EngramMotion.hover(entering: inside, reduceMotion: reduceMotion)) {
                        hoveredRowID = inside ? rowID : (hoveredRowID == rowID ? nil : hoveredRowID)
                    }
                }
                .popover(
                    isPresented: Binding(
                        get: { iconPickerTagPath == node.path },
                        set: { if !$0 { iconPickerTagPath = nil } }
                    ),
                    arrowEdge: .trailing
                ) {
                    tagIconPickerPopover(for: node.path)
                }
                .dropDestination(for: String.self) { items, _ in
                    guard !items.isEmpty else { return false }
                    Task { await store.addTag(node.path, toNoteIDs: Set(items)) }
                    return true
                } isTargeted: { targeted in
                    dropTargetedTag = targeted ? node.path : (dropTargetedTag == node.path ? nil : dropTargetedTag)
                }
                .contextMenu {
                    Button("Open as Workspace") {
                        Task { await store.enterWorkspace(node.path) }
                    }
                    if depth == 0 {
                        Button(node.pinned ? "Unpin" : "Pin") {
                            Task { await store.toggleTagPinned(path: node.path, currentlyPinned: node.pinned) }
                        }
                    }
                    Button("Change Icon…") {
                        iconSearchText = ""
                        iconPickerTagPath = node.path
                    }
                    Divider()
                    Button("Rename") {
                        renameDraft = node.path
                        renamingTagPath = node.path
                        renameLockedCount = 0
                        Task {
                            renameLockedCount = (try? await store.engine.reader.lockedNoteCount(withTag: node.path)) ?? 0
                        }
                    }
                    Button("Delete Tag", role: .destructive) {
                        Task { await store.deleteTag(node.path) }
                    }
                }

                if hasChildren && isExpanded {
                    ForEach(node.children) { child in
                        tagTreeBranch(node: child, depth: depth + 1)
                    }
                }
            }
        )
    }

    private func commitRename() {
        guard let old = renamingTagPath else { return }
        let newPath = renameDraft.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        renamingTagPath = nil
        renameLockedCount = 0
        guard !newPath.isEmpty && newPath != old else { return }
        Task { await store.renameTag(from: old, to: newPath) }
    }

    private func tagIconPickerPopover(for path: String) -> some View {
        let results = TagIconResolver.searchCatalog(iconSearchText)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Search", text: $iconSearchText)
                    .textFieldStyle(.roundedBorder)
                Button("Default") {
                    iconPickerTagPath = nil
                    Task { await store.setTagIcon(path: path, symbol: nil) }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }

            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 6), spacing: 4) {
                    ForEach(results) { choice in
                        Button {
                            iconPickerTagPath = nil
                            Task { await store.setTagIcon(path: path, symbol: choice.symbol) }
                        } label: {
                            Image(systemName: choice.symbol)
                                .font(.system(size: 16))
                                .frame(width: 34, height: 34)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(hoveredIconSymbol == choice.symbol ? Color.primary.opacity(0.1) : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(choice.label)
                        .onHover { inside in
                            hoveredIconSymbol = inside ? choice.symbol : (hoveredIconSymbol == choice.symbol ? nil : hoveredIconSymbol)
                        }
                    }
                }
            }
            .frame(height: 200)
        }
        .padding(12)
        .frame(width: 264)
    }
}
