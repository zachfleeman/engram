import SwiftUI
import EngramCore

struct IOSSidebarView: View {
    @Bindable var store: LibraryStore
    let theme: EngramTheme
    let isCompactDrawer: Bool
    let onSelectSection: () -> Void
    let onOpenSettings: () -> Void
    let onOpenGraph: () -> Void

    @State private var expandedTags: Set<String> = []
    @State private var isNotesExpanded: Bool = true
    @State private var showEmptyTrashConfirmation: Bool = false
    @State private var renamingTagPath: String? = nil
    @State private var renameDraft: String = ""
    @State private var iconPickerTagPath: String? = nil
    @State private var iconSearchText: String = ""

    var body: some View {
        let explicitColorScheme: ColorScheme? = store.preferences.followSystemAppearance ? nil : (theme.isDark ? .dark : .light)

        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    if let workspace = store.activeWorkspace {
                        Button {
                            Task { await store.exitWorkspace() }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(theme.sidebarDimColor)
                                Text(workspace)
                                    .font(.system(size: 15.5, weight: .semibold))
                                    .foregroundStyle(theme.sidebarTextColor)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    notesGroup

                    if !store.savedSearches.isEmpty {
                        Spacer().frame(height: 14)
                        ForEach(store.savedSearches) { saved in
                            savedSearchRow(saved)
                        }
                    }

                    if !store.tagTree.isEmpty {
                        Spacer().frame(height: 14)
                        ForEach(store.tagTree) { node in
                            tagTreeBranch(node: node, depth: 0)
                        }
                    }

                    Spacer().frame(height: 14)

                    sectionRow(.archive, icon: "archivebox", count: store.counts.archive)
                    sectionRow(.trash, icon: "trash", count: store.counts.trash)
                }
                .padding(.top, isCompactDrawer ? 16 : 8)
                .padding(.bottom, 20)
            }

            // Quiet bottom sidebar footer (explicitly styled for dark sidebar contrast)
            VStack(spacing: 0) {
                Rectangle()
                    .fill(theme.sidebarDimColor.opacity(0.18))
                    .frame(height: 0.5)
                HStack(spacing: 20) {
                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 18, weight: .regular))
                            .foregroundStyle(theme.sidebarDimColor)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Settings")

                    Spacer()

                    Button(action: onOpenGraph) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(theme.sidebarDimColor)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Knowledge Graph")

                    Button {
                        store.showQuickOpen = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(theme.sidebarDimColor)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Quick Open")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
        }
        .background(theme.sidebarBgColor.ignoresSafeArea())
        .toolbar(isCompactDrawer ? .hidden : .automatic, for: .navigationBar)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(theme.sidebarIsDark ? .dark : .light, for: .navigationBar)
        .toolbarBackground(theme.sidebarBgColor, for: .navigationBar)
        .confirmationDialog("Empty Trash?", isPresented: $showEmptyTrashConfirmation, titleVisibility: .visible) {
            Button("Empty Trash", role: .destructive) {
                Task { await store.emptyTrash() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This action cannot be undone.")
        }
        .alert("Rename Tag", isPresented: Binding(
            get: { renamingTagPath != nil },
            set: { if !$0 { renamingTagPath = nil } }
        )) {
            TextField("Tag name", text: $renameDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Rename") {
                if let old = renamingTagPath {
                    let clean = renameDraft.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
                    renamingTagPath = nil
                    if !clean.isEmpty && clean != old {
                        Task { await store.renameTag(from: old, to: clean) }
                    }
                }
            }
            Button("Cancel", role: .cancel) { renamingTagPath = nil }
        }
        .sheet(isPresented: Binding(
            get: { iconPickerTagPath != nil },
            set: { if !$0 { iconPickerTagPath = nil } }
        )) {
            if let path = iconPickerTagPath {
                tagIconPickerSheet(for: path)
                    .preferredColorScheme(explicitColorScheme)
                    .tint(theme.accentColor)
            }
        }
    }

    @ViewBuilder
    private var notesGroup: some View {
        let hasSubsections = store.counts.untagged > 0
            || store.counts.todo > 0
            || store.counts.today > 0
            || store.counts.locked > 0
        let selected = store.activeSection == .notes

        HStack(spacing: 0) {
            if hasSubsections {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        isNotesExpanded.toggle()
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(theme.sidebarDimColor.opacity(0.75))
                        .rotationEffect(.degrees(isNotesExpanded ? 90 : 0))
                        .frame(width: 26, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Button {
                Task {
                    await store.selectSection(.notes)
                    onSelectSection()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "note.text")
                        .font(.system(size: 16))
                        .foregroundStyle(selected ? theme.sidebarAccentColor : theme.sidebarDimColor)
                        .frame(width: 22)
                    Text("Notes")
                        .font(.system(size: 15.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(theme.sidebarTextColor)
                    Spacer()
                    if store.counts.notes > 0 {
                        Text("\(store.counts.notes)")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.sidebarDimColor.opacity(0.8))
                            .monospacedDigit()
                    }
                }
                .padding(.leading, hasSubsections ? 2 : 28)
                .padding(.trailing, 14)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 4)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? theme.sidebarSelectionColor : Color.clear)
        )
        .padding(.horizontal, 10)

        if isNotesExpanded {
            sectionRow(.untagged, icon: "tray", count: store.counts.untagged, hideIfZero: true, indent: 22)
            sectionRow(.todo, icon: "checkmark.circle", count: store.counts.todo, hideIfZero: true, indent: 22)
            sectionRow(.today, icon: "sun.max", count: store.counts.today, hideIfZero: true, indent: 22)
            sectionRow(.locked, icon: "lock", count: store.counts.locked, hideIfZero: true, indent: 22)
        }
    }

    private func savedSearchRow(_ saved: SavedSearch) -> some View {
        let section = LibrarySection.savedSearch(id: saved.id, name: saved.name, query: saved.query)
        let selected = store.activeSection == section
        return Button {
            Task {
                await store.selectSection(section)
                onSelectSection()
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15))
                    .foregroundStyle(selected ? theme.sidebarAccentColor : theme.sidebarDimColor)
                    .frame(width: 22)
                Text(saved.name)
                    .font(.system(size: 15))
                    .foregroundStyle(theme.sidebarTextColor)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? theme.sidebarSelectionColor : Color.clear)
            )
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Delete", role: .destructive) {
                Task { await store.deleteSavedSearch(id: saved.id) }
            }
        }
    }

    @ViewBuilder
    private func sectionRow(_ section: LibrarySection, icon: String, count: Int, hideIfZero: Bool = false, indent: CGFloat = 0) -> some View {
        if !hideIfZero || count > 0 || store.activeSection == section {
            let selected = store.activeSection == section
            Button {
                Task {
                    await store.selectSection(section)
                    onSelectSection()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.system(size: indent > 0 ? 14.5 : 16))
                        .foregroundStyle(selected ? theme.sidebarAccentColor : theme.sidebarDimColor)
                        .frame(width: 22)
                    Text(section.title)
                        .font(.system(size: indent > 0 ? 14.5 : 15.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(theme.sidebarTextColor.opacity(selected ? 1 : 0.9))
                        .lineLimit(1)
                    Spacer()
                    if count > 0 {
                        Text("\(count)")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.sidebarDimColor.opacity(0.75))
                            .monospacedDigit()
                    }
                }
                .padding(.leading, 14 + indent)
                .padding(.trailing, 14)
                .frame(maxWidth: .infinity, minHeight: indent > 0 ? 38 : 40, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(selected ? theme.sidebarSelectionColor : Color.clear)
                )
                .padding(.horizontal, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                if section == .trash && store.counts.trash > 0 {
                    Button("Empty Trash…", role: .destructive) {
                        showEmptyTrashConfirmation = true
                    }
                }
            }
        }
    }

    private func tagTreeBranch(node: TagTreeNode, depth: Int) -> AnyView {
        let isSelected = store.activeSection == .tag(node.path)
        let isExpanded = expandedTags.contains(node.path)
        let hasChildren = !node.children.isEmpty
        let symbol = TagIconResolver.symbol(forTagPath: node.path, customIcon: node.icon)

        return AnyView(
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 0) {
                    if hasChildren {
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) {
                                if isExpanded { expandedTags.remove(node.path) }
                                else { expandedTags.insert(node.path) }
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(theme.sidebarDimColor.opacity(0.75))
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                                .frame(width: 24, height: 38)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, CGFloat(depth) * 16 + 6)
                    }

                    Button {
                        Task {
                            await store.selectSection(.tag(node.path))
                            onSelectSection()
                        }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: symbol)
                                .font(.system(size: 15))
                                .foregroundStyle(isSelected ? theme.sidebarAccentColor : theme.sidebarDimColor)
                                .frame(width: 20)
                            Text(node.name)
                                .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(theme.sidebarTextColor.opacity(isSelected ? 1 : 0.9))
                                .lineLimit(1)
                            Spacer()
                            if node.totalCount > 0 {
                                Text("\(node.totalCount)")
                                    .font(.system(size: 13))
                                    .foregroundStyle(theme.sidebarDimColor.opacity(0.75))
                                    .monospacedDigit()
                            }
                        }
                        .padding(.leading, hasChildren ? 2 : CGFloat(depth) * 16 + 32)
                        .padding(.trailing, 14)
                        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isSelected ? theme.sidebarSelectionColor : Color.clear)
                )
                .padding(.horizontal, 10)
                .contextMenu {
                    Button("Open as Workspace") {
                        Task {
                            await store.enterWorkspace(node.path)
                            onSelectSection()
                        }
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
                    Button("Rename…") {
                        renameDraft = node.path
                        renamingTagPath = node.path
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

    private func tagIconPickerSheet(for path: String) -> some View {
        let results = TagIconResolver.searchCatalog(iconSearchText)
        return NavigationStack {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 12) {
                    ForEach(results) { choice in
                        Button {
                            iconPickerTagPath = nil
                            Task { await store.setTagIcon(path: path, symbol: choice.symbol) }
                        } label: {
                            Image(systemName: choice.symbol)
                                .font(.system(size: 20))
                                .foregroundStyle(theme.textColor)
                                .frame(width: 48, height: 48)
                                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(choice.label)
                    }
                }
                .padding(16)
            }
            .searchable(text: $iconSearchText, prompt: "Search icons")
            .navigationTitle("#\(path)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Default") {
                        iconPickerTagPath = nil
                        Task { await store.setTagIcon(path: path, symbol: nil) }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { iconPickerTagPath = nil }
                }
            }
        }
    }
}
