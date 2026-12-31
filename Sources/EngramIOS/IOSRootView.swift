import SwiftUI
import EngramCore
import EngramEditor

struct IOSRootView: View {
    @Bindable var store: LibraryStore
    @Bindable var preferences: AppPreferences
    let systemColorScheme: ColorScheme
    @Binding var showSettings: Bool
    @Binding var showGraph: Bool

    @Environment(\.horizontalSizeClass) private var sizeClass

    // iPad 3-column state
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    // iPhone fluid drawer + push stack state
    private enum DrawerDragPhase: Equatable {
        case undecided
        case dragging
        case ignored
    }

    private struct DrawerGestureState: Equatable {
        var isActive: Bool = false
        var phase: DrawerDragPhase = .undecided
        var translation: CGFloat = 0
    }

    @State private var isSidebarOpen: Bool = false
    @State private var isDraggingDrawer: Bool = false
    @State private var drawerDragIgnored: Bool = false
    @GestureState(resetTransaction: Transaction(animation: IOSRootView.drawerSpring))
    private var drawerGesture = DrawerGestureState()
    @State private var isEditorPresented: Bool = false
    @State private var deckWidth: CGFloat = 393

    @State private var graphNodes: [GraphNode] = []
    @State private var graphEdges: [GraphEdge] = []

    var body: some View {
        let theme = preferences.activeTheme(for: systemColorScheme)
        let explicitColorScheme: ColorScheme? = preferences.followSystemAppearance ? nil : (theme.isDark ? .dark : .light)

        ZStack {
            if sizeClass == .compact {
                iPhoneFluidDeck(theme: theme)
            } else {
                iPadThreeColumnSplit(theme: theme)
            }

            if let toast = store.toast {
                VStack {
                    Spacer()
                    HStack(spacing: 12) {
                        Text(toast.message)
                            .font(.system(size: 13.5))
                        if let label = toast.undoLabel, let undo = toast.onUndo {
                            Button(label) {
                                store.toast = nil
                                undo()
                            }
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(theme.sidebarAccentColor)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(
                        Capsule()
                            .fill(theme.sidebarBgColor)
                            .shadow(color: .black.opacity(0.24), radius: 12, y: 4)
                    )
                    .foregroundStyle(theme.sidebarTextColor)
                    .padding(.bottom, 24)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .tint(theme.accentColor)
        .preferredColorScheme(explicitColorScheme)
        .animation(.easeOut(duration: 0.18), value: store.toast?.id)
        .sheet(isPresented: $showSettings) {
            IOSSettingsView(preferences: preferences, store: store)
                .preferredColorScheme(explicitColorScheme)
                .tint(theme.accentColor)
        }
        .sheet(isPresented: $store.showQuickOpen) {
            IOSQuickOpenSheet(
                store: store,
                theme: theme,
                onSelected: {
                    withAnimation(Self.drawerSpring) {
                        isSidebarOpen = false
                    }
                    if sizeClass == .compact {
                        isEditorPresented = true
                    }
                },
                onSelectedTag: {
                    withAnimation(Self.drawerSpring) {
                        isSidebarOpen = false
                    }
                    if sizeClass == .compact {
                        isEditorPresented = false
                    }
                }
            )
            .preferredColorScheme(explicitColorScheme)
            .tint(theme.accentColor)
        }
        .sheet(isPresented: $showGraph) {
            NavigationStack {
                KnowledgeGraphView(
                    nodes: graphNodes,
                    edges: graphEdges,
                    activeNodeID: store.activeNote?.id,
                    theme: theme,
                    onSelectNode: { id in
                        showGraph = false
                        Task {
                            await store.selectNote(id: id)
                            if sizeClass == .compact {
                                isSidebarOpen = false
                                isEditorPresented = true
                            }
                        }
                    }
                )
                .navigationTitle("Graph")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showGraph = false }
                    }
                }
            }
            .preferredColorScheme(explicitColorScheme)
            .tint(theme.accentColor)
            .task {
                let data = await store.loadGraphData()
                graphNodes = data.nodes
                graphEdges = data.edges
            }
        }
        .sheet(isPresented: $store.showSetPasswordForLock) {
            IOSLockPasswordSetupSheet(store: store)
                .preferredColorScheme(explicitColorScheme)
                .tint(theme.accentColor)
        }
        .sheet(isPresented: $store.showUnlockForLock) {
            IOSLockUnlockSheet(store: store)
                .preferredColorScheme(explicitColorScheme)
                .tint(theme.accentColor)
        }
        .alert(
            "Error",
            isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                store.errorMessage = nil
            }
        } message: {
            if let message = store.errorMessage {
                Text(message)
            }
        }
        .onChange(of: store.presentEditorRequestID) { _, _ in
            if sizeClass == .compact {
                withAnimation(Self.drawerSpring) {
                    isSidebarOpen = false
                }
                isEditorPresented = true
            }
        }
        .onChange(of: store.dismissEditorRequestID) { _, _ in
            if sizeClass == .compact {
                withAnimation(Self.drawerSpring) {
                    isSidebarOpen = false
                }
                isEditorPresented = false
            }
        }
        .onChange(of: sizeClass) { _, newSizeClass in
            if newSizeClass == .compact && store.activeNote != nil {
                isEditorPresented = true
            }
        }
        .userActivity(EngramHandoff.viewNoteActivityType, isActive: store.activeNote != nil) { activity in
            if let note = store.activeNote {
                activity.title = note.displayTitle
                activity.userInfo = ["noteID": note.id]
                activity.isEligibleForHandoff = true
            }
        }
    }

    // MARK: - iPhone Fluid Slide-Deck + Push Stack

    private nonisolated static let drawerSpring = Animation.spring(response: 0.28, dampingFraction: 1.0)

    private func iPhoneFluidDeck(theme: EngramTheme) -> some View {
        let drawerWidth = min(292, max(240, deckWidth * 0.78))
        let baseOffset = isSidebarOpen ? drawerWidth : 0
        let currentOffset = min(drawerWidth, max(0, baseOffset + drawerGesture.translation))
        let openProgress = drawerWidth > 0 ? currentOffset / drawerWidth : 0
        let drawerNeedsDarkStatusBar = !theme.isDark && theme.sidebarIsDark && openProgress > 0.35

        let drawerDragGesture = DragGesture(minimumDistance: 20, coordinateSpace: .local)
            .updating($drawerGesture) { value, state, _ in
                guard !isEditorPresented else { return }
                state.isActive = true
                let dx = value.translation.width
                let dy = value.translation.height
                switch state.phase {
                case .undecided:
                    let isHorizontal = abs(dx) > abs(dy) * 1.4
                    let validOpen = !isSidebarOpen && value.startLocation.x < 44 && dx > 0 && isHorizontal
                    let validClose = isSidebarOpen && dx < 0 && isHorizontal
                    if validOpen || validClose {
                        state.phase = .dragging
                        state.translation = dx
                    } else {
                        state.phase = .ignored
                        state.translation = 0
                    }
                case .dragging:
                    state.translation = dx
                case .ignored:
                    state.translation = 0
                }
            }
            .onChanged { value in
                guard !isEditorPresented else { return }
                guard !isDraggingDrawer && !drawerDragIgnored else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                let isHorizontal = abs(dx) > abs(dy) * 1.4
                let validOpen = !isSidebarOpen && value.startLocation.x < 44 && dx > 0 && isHorizontal
                let validClose = isSidebarOpen && dx < 0 && isHorizontal
                if validOpen || validClose {
                    isDraggingDrawer = true
                } else {
                    drawerDragIgnored = true
                }
            }
            .onEnded { value in
                let wasDragging = isDraggingDrawer
                isDraggingDrawer = false
                drawerDragIgnored = false
                guard wasDragging, !isEditorPresented else { return }
                let projected = baseOffset + value.predictedEndTranslation.width
                withAnimation(Self.drawerSpring) {
                    isSidebarOpen = projected > drawerWidth * 0.45
                }
            }

        return ZStack(alignment: .leading) {
            // Layer 1: Dark Sidebar behind the Notes List (full-height, inherits native safe areas)
            IOSSidebarView(
                store: store,
                theme: theme,
                isCompactDrawer: true,
                onSelectSection: {
                    withAnimation(Self.drawerSpring) {
                        isSidebarOpen = false
                    }
                },
                onOpenSettings: {
                    withAnimation(Self.drawerSpring) {
                        isSidebarOpen = false
                    }
                    showSettings = true
                },
                onOpenGraph: {
                    withAnimation(Self.drawerSpring) {
                        isSidebarOpen = false
                    }
                    showGraph = true
                }
            )
            .frame(width: drawerWidth)
            .frame(maxHeight: .infinity)
            .offset(x: -drawerWidth * 0.18 * (1 - openProgress))

            // Soft left-edge-only elevation shadow along the seam between Sidebar & Notes List
            LinearGradient(
                colors: [.clear, Color.black.opacity(0.22)],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 14)
            .ignoresSafeArea()
            .opacity(openProgress)
            .offset(x: currentOffset - 14)
            .allowsHitTesting(false)

            // Layer 2: Full-bleed Notes List + Editor NavigationStack sliding cleanly over the Sidebar
            NavigationStack {
                IOSNoteListView(
                    store: store,
                    preferences: preferences,
                    theme: theme,
                    showSidebarButton: true,
                    toolbarColorSchemeOverride: drawerNeedsDarkStatusBar ? .dark : nil,
                    onToggleSidebar: {
                        withAnimation(Self.drawerSpring) {
                            isSidebarOpen.toggle()
                        }
                    },
                    onSelectNote: {
                        isEditorPresented = true
                    },
                    onOpenSettings: { showSettings = true }
                )
                .navigationDestination(isPresented: $isEditorPresented) {
                    IOSEditorView(
                        store: store,
                        session: store.primarySession,
                        theme: theme
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.listBgColor.ignoresSafeArea())
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(theme.hairlineColor.opacity(0.6))
                    .frame(width: 0.5)
                    .ignoresSafeArea()
                    .opacity(openProgress)
                    .allowsHitTesting(false)
            }
            .overlay {
                Color.clear
                    .contentShape(Rectangle())
                    .allowsHitTesting(isSidebarOpen)
                    .onTapGesture {
                        withAnimation(Self.drawerSpring) {
                            isSidebarOpen = false
                        }
                    }
            }
            .offset(x: currentOffset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(theme.sidebarBgColor.ignoresSafeArea())
        .simultaneousGesture(drawerDragGesture, isEnabled: !isEditorPresented)
        .onChange(of: drawerGesture.isActive) { _, active in
            if !active {
                isDraggingDrawer = false
                drawerDragIgnored = false
            }
        }
        .onChange(of: isEditorPresented) { _, presented in
            if presented {
                isDraggingDrawer = false
                drawerDragIgnored = false
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if newWidth > 0 {
                deckWidth = newWidth
            }
        }
    }

    // MARK: - iPad 3-Column Adaptive Layout

    private func iPadThreeColumnSplit(theme: EngramTheme) -> some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            IOSSidebarView(
                store: store,
                theme: theme,
                isCompactDrawer: false,
                onSelectSection: {},
                onOpenSettings: { showSettings = true },
                onOpenGraph: { showGraph = true }
            )
        } content: {
            IOSNoteListView(
                store: store,
                preferences: preferences,
                theme: theme,
                showSidebarButton: false,
                onToggleSidebar: nil,
                onSelectNote: {},
                onOpenSettings: { showSettings = true }
            )
        } detail: {
            IOSEditorView(
                store: store,
                session: store.primarySession,
                theme: theme
            )
        }
        .navigationSplitViewStyle(.balanced)
    }
}

// MARK: - iOS Quick Open Sheet

private struct IOSQuickOpenSheet: View {
    @Bindable var store: LibraryStore
    let theme: EngramTheme
    let onSelected: () -> Void
    let onSelectedTag: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""

    private var matchingNotes: [(id: String, title: String, aliases: [String], modifiedAt: Int64)] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = store.allNoteTitlesAndAliases
        if q.isEmpty { return Array(base.prefix(25)) }
        return base.filter { item in
            item.title.lowercased().contains(q)
                || item.aliases.contains { $0.lowercased().contains(q) }
        }
        .prefix(25)
        .map { $0 }
    }

    private var matchingTags: [TagInfo] {
        let q = query.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased()
        guard !q.isEmpty else { return [] }
        return Array(store.allTags.filter { $0.path.lowercased().contains(q) }.prefix(8))
    }

    var body: some View {
        NavigationStack {
            List {
                if !matchingNotes.isEmpty {
                    Section("Notes") {
                        ForEach(matchingNotes, id: \.id) { item in
                            Button {
                                dismiss()
                                Task {
                                    await store.selectNote(id: item.id)
                                    onSelected()
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title.isEmpty ? "Untitled" : item.title)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(.primary)
                                    if !item.aliases.isEmpty {
                                        Text(item.aliases.joined(separator: ", "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                if !matchingTags.isEmpty {
                    Section("Tags") {
                        ForEach(matchingTags, id: \.path) { tag in
                            Button {
                                dismiss()
                                Task {
                                    await store.selectSection(.tag(tag.path))
                                    onSelectedTag()
                                }
                            } label: {
                                Label("#\(tag.path)", systemImage: TagIconResolver.symbol(forTagPath: tag.path, customIcon: tag.icon))
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search notes, aliases, or #tags")
            .navigationTitle("Quick Open")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

// MARK: - iOS Vault Password Setup & Unlock Sheets

private struct IOSLockPasswordSetupSheet: View {
    @Bindable var store: LibraryStore
    @State private var password = ""
    @State private var confirm = ""
    @State private var hint = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Password", text: $password)
                    SecureField("Confirm Password", text: $confirm)
                    TextField("Hint (optional)", text: $hint)
                } footer: {
                    Text("Note titles (first line) and #tags remain visible in note lists. If you forget this password, locked notes can't be recovered.")
                }
            }
            .navigationTitle("Set Note Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        store.pendingLockNoteID = nil
                        store.showSetPasswordForLock = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Set") {
                        Task {
                            if let (rec, key) = try? VaultCrypto.createVaultKey(password: password, hint: hint.isEmpty ? nil : hint) {
                                try? await store.engine.writer.saveVaultKey(rec)
                                store.unlockedKeyring[rec.keyID] = key
                                store.notifyVaultKeyChanged(keyID: rec.keyID)
                                if store.preferences.touchIDEnabled {
                                    try? BiometricVaultCache.storeCachedKey(key, keyID: rec.keyID)
                                }
                                let targetID = store.pendingLockNoteID
                                store.pendingLockNoteID = nil
                                store.showSetPasswordForLock = false
                                if let targetID {
                                    await store.lockNote(id: targetID)
                                }
                            }
                        }
                    }
                    .disabled(password.isEmpty || password != confirm)
                }
            }
        }
    }
}

private struct IOSLockUnlockSheet: View {
    @Bindable var store: LibraryStore
    @State private var password = ""
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Password", text: $password)
                } footer: {
                    if failed {
                        Text("Incorrect password")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Unlock")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        store.pendingLockNoteID = nil
                        store.showUnlockForLock = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Unlock") {
                        let pwd = password
                        password = ""
                        Task {
                            if await store.unlockVault(password: pwd) {
                                let targetID = store.pendingLockNoteID
                                store.pendingLockNoteID = nil
                                store.showUnlockForLock = false
                                if let targetID {
                                    await store.lockNote(id: targetID)
                                }
                            } else {
                                failed = true
                            }
                        }
                    }
                    .disabled(password.isEmpty)
                }
            }
        }
    }
}
