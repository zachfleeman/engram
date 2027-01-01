import SwiftUI
import AppKit
import EngramCore
import EngramEditor
import EngramSync

struct SettingsView: View {
    @Bindable var preferences: AppPreferences
    @Bindable var store: LibraryStore
    @Environment(\.colorScheme) private var systemColorScheme

    @State private var selectedTab: SettingsTab = .general
    @State private var draftTypography: TypographySettings
    @State private var previewController = EngramEditorController()

    @State private var syncStatusText: String = ""
    @State private var lastSyncedDate: Date? = nil
    @State private var isSyncing = false

    @State private var showPasswordSheet = false
    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var passwordHint = ""
    @State private var passwordSheetError = ""

    @State private var isCustomDateFormat = false

    // Agents & MCP Setup Builder State
    @State private var mcpClient: MCPClientKind = .claudeCode
    @State private var mcpAllowWrites = false
    @State private var mcpOnlyTagsText = ""
    @State private var mcpExcludeTagsText = ""
    @State private var mcpCopiedFeedback = false
    @State private var mcpActivity: [MCPActivityEntry] = []

    enum SettingsTab: Hashable {
        case general, editor, themes, sync, agents, security
    }

    private static let datePresets: [String] = [
        "yyyy-MM-dd",
        "EEEE, MMMM d, yyyy",
        "d MMMM yyyy",
        "MMM d, yyyy"
    ]

    init(preferences: AppPreferences, store: LibraryStore) {
        self.preferences = preferences
        self.store = store
        _draftTypography = State(initialValue: preferences.typography)
        _isCustomDateFormat = State(initialValue: !Self.datePresets.contains(preferences.dailyNoteDateFormat))
    }

    private var installedFontFamilies: [String] {
        let bundled = ["Inter", "Source Serif 4", "JetBrains Mono", "System"]
        let system = NSFontManager.shared.availableFontFamilies.sorted()
        return bundled + system.filter { !bundled.contains($0) }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)

            editorTab
                .tabItem { Label("Editor", systemImage: "textformat") }
                .tag(SettingsTab.editor)

            themesTab
                .tabItem { Label("Themes", systemImage: "paintpalette") }
                .tag(SettingsTab.themes)

            syncTab
                .tabItem { Label("Sync", systemImage: "icloud") }
                .tag(SettingsTab.sync)

            agentsTab
                .tabItem { Label("Agents", systemImage: "sparkles") }
                .tag(SettingsTab.agents)

            securityTab
                .tabItem { Label("Security", systemImage: "lock") }
                .tag(SettingsTab.security)
        }
        .frame(width: 600)
        .onChange(of: preferences.typography) { _, next in
            if draftTypography != next {
                draftTypography = next
            }
        }
        .sheet(isPresented: $showPasswordSheet) {
            passwordChangeSheet
        }
    }

    // MARK: - General

    private var generalTab: some View {
        let normalizedTag = preferences.dailyNoteTag
            .trimmingCharacters(in: CharacterSet(charactersIn: "# "))
            .isEmpty ? "daily" : preferences.dailyNoteTag.trimmingCharacters(in: CharacterSet(charactersIn: "# "))

        return Form {
            Section {
                Toggle("Move completed todos to bottom", isOn: $preferences.typography.autoSortCompletedTodos)
            }

            Section {
                Picker("Date format", selection: Binding(
                    get: {
                        isCustomDateFormat ? "__custom__" : preferences.dailyNoteDateFormat
                    },
                    set: { value in
                        if value == "__custom__" {
                            isCustomDateFormat = true
                        } else {
                            isCustomDateFormat = false
                            preferences.dailyNoteDateFormat = value
                        }
                    }
                )) {
                    ForEach(Self.datePresets, id: \.self) { fmt in
                        Text(Self.formatToday(using: fmt)).tag(fmt)
                    }
                    Divider()
                    Text("Custom…").tag("__custom__")
                }

                if isCustomDateFormat {
                    LabeledContent("Custom pattern") {
                        VStack(alignment: .trailing, spacing: 4) {
                            TextField("yyyy-MM-dd", text: $preferences.dailyNoteDateFormat)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 210)
                            Text(Self.formatToday(using: preferences.dailyNoteDateFormat))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                LabeledContent("Tag") {
                    HStack(spacing: 4) {
                        Text("#")
                            .foregroundStyle(.secondary)
                        TextField("daily", text: $preferences.dailyNoteTag)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 156)
                        if !store.allTags.isEmpty {
                            Menu {
                                ForEach(store.allTags.prefix(12), id: \.path) { tag in
                                    Button("#\(tag.path)") {
                                        preferences.dailyNoteTag = tag.path
                                    }
                                }
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                    }
                }
            } header: {
                Text("Daily Notes")
            } footer: {
                Text("Daily notes are titled with the date and tagged #\(normalizedTag).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func formatToday(using pattern: String) -> String {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let df = DateFormatter()
        df.dateFormat = trimmed.isEmpty ? "yyyy-MM-dd" : trimmed
        return df.string(from: Date())
    }

    // MARK: - Editor

    private static let editorPreviewSample = """
    ## Morning Notes
    Write with **bold**, ==highlights==, and `inline code` #writing
    - [x] Draft opening section
    - [ ] Review typography
    """

    private var editorTab: some View {
        let activeTheme = preferences.activeTheme(for: systemColorScheme)

        return VStack(spacing: 0) {
            // Live themed preview rendered with the real TextKit 2 editor engine
            EngramMarkdownEditor(
                noteID: "settings-live-preview",
                externalRevision: 0,
                initialText: Self.editorPreviewSample,
                theme: activeTheme,
                typography: previewTypography,
                isReadOnly: true,
                editorController: previewController,
                onTextChanged: { _, _ in },
                onNavigate: { _ in },
                onToggleFold: { _, _ in },
                onAutocompleteChanged: { _ in }
            )
            .frame(height: 228)
            .scrollDisabled(true)
            .allowsHitTesting(false)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
            )
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 6)
            .onAppear {
                configurePreviewScrollView()
            }
            .onChange(of: draftTypography) { _, _ in
                configurePreviewScrollView()
            }

            Form {
                Section("Typeface") {
                    Picker("Text", selection: $preferences.typography.bodyFontName) {
                        ForEach(installedFontFamilies, id: \.self) { f in Text(f).tag(f) }
                    }
                    Picker("Headings", selection: $preferences.typography.headingFontName) {
                        ForEach(installedFontFamilies, id: \.self) { f in Text(f).tag(f) }
                    }
                    Picker("Code", selection: $preferences.typography.codeFontName) {
                        ForEach(installedFontFamilies, id: \.self) { f in Text(f).tag(f) }
                    }
                }

                Section("Size & Spacing") {
                    LabeledContent("Font Size") {
                        HStack(spacing: 8) {
                            Text("A")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Slider(
                                value: roundedBinding(
                                    get: { draftTypography.fontSize },
                                    set: { draftTypography.fontSize = $0 },
                                    step: 1
                                ),
                                in: 11...28,
                                onEditingChanged: { editing in
                                    if !editing { preferences.typography.fontSize = draftTypography.fontSize }
                                }
                            )
                            Text("A")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text("\(Int(draftTypography.fontSize)) pt")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 50, alignment: .trailing)
                        }
                    }

                    LabeledContent("Line Height") {
                        HStack(spacing: 10) {
                            Slider(
                                value: roundedBinding(
                                    get: { draftTypography.lineHeightMultiple },
                                    set: { draftTypography.lineHeightMultiple = $0 },
                                    step: 0.05
                                ),
                                in: 1.2...2.0,
                                onEditingChanged: { editing in
                                    if !editing { preferences.typography.lineHeightMultiple = draftTypography.lineHeightMultiple }
                                }
                            )
                            Text(String(format: "%.2f", draftTypography.lineHeightMultiple))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 50, alignment: .trailing)
                        }
                    }

                    LabeledContent("Line Width") {
                        HStack(spacing: 10) {
                            Slider(
                                value: roundedBinding(
                                    get: { draftTypography.maxLineWidth },
                                    set: { draftTypography.maxLineWidth = $0 },
                                    step: 20
                                ),
                                in: 480...1100,
                                onEditingChanged: { editing in
                                    if !editing { preferences.typography.maxLineWidth = draftTypography.maxLineWidth }
                                }
                            )
                            Text("\(Int(draftTypography.maxLineWidth)) pt")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 50, alignment: .trailing)
                        }
                    }

                    LabeledContent("Paragraph Spacing") {
                        HStack(spacing: 10) {
                            Slider(
                                value: roundedBinding(
                                    get: { draftTypography.paragraphSpacing },
                                    set: { draftTypography.paragraphSpacing = $0 },
                                    step: 1
                                ),
                                in: 0...24,
                                onEditingChanged: { editing in
                                    if !editing { preferences.typography.paragraphSpacing = draftTypography.paragraphSpacing }
                                }
                            )
                            Text("\(Int(draftTypography.paragraphSpacing)) pt")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 50, alignment: .trailing)
                        }
                    }

                    LabeledContent("Paragraph Indent") {
                        HStack(spacing: 10) {
                            Slider(
                                value: roundedBinding(
                                    get: { draftTypography.firstLineHeadIndent },
                                    set: { draftTypography.firstLineHeadIndent = $0 },
                                    step: 2
                                ),
                                in: 0...36,
                                onEditingChanged: { editing in
                                    if !editing { preferences.typography.firstLineHeadIndent = draftTypography.firstLineHeadIndent }
                                }
                            )
                            Text("\(Int(draftTypography.firstLineHeadIndent)) pt")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 50, alignment: .trailing)
                        }
                    }
                }

                Section("Writing") {
                    Picker("Markdown", selection: $preferences.typography.markupMode) {
                        Text("Hide").tag(MarkupDisplayMode.hide)
                        Text("Dim").tag(MarkupDisplayMode.dim)
                        Text("Show").tag(MarkupDisplayMode.show)
                    }
                    .pickerStyle(.segmented)

                    Toggle("Typewriter scrolling", isOn: $preferences.typography.typewriterMode)
                    Toggle("Check spelling while typing", isOn: $preferences.typography.spellCheckEnabled)
                    Toggle("Show link previews", isOn: $preferences.typography.linkPreviewsEnabled)
                    Toggle("Vim keybindings", isOn: $preferences.vimModeEnabled)
                }
            }
            .formStyle(.grouped)
            .scrollIndicators(.hidden)
            .frame(height: 368)

            Divider()

            HStack {
                Spacer()
                Button("Reset to Defaults") {
                    preferences.resetEditorDefaults()
                    draftTypography = preferences.typography
                }
                .disabled(preferences.isDefaultEditorSettings)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
    }

    /// Preview uses live `draftTypography` (smooth during drags) with compact preview line width
    /// so the miniature card fills cleanly without excess horizontal margins.
    private var previewTypography: TypographySettings {
        var t = draftTypography
        t.maxLineWidth = 520
        t.typewriterMode = false
        return t
    }

    private func configurePreviewScrollView() {
        guard let tv = previewController.textView else { return }
        tv.isSelectable = false
        if let sv = tv.enclosingScrollView {
            sv.hasVerticalScroller = false
            sv.hasHorizontalScroller = false
            sv.verticalScrollElasticity = .none
            sv.contentView.scroll(to: .zero)
            sv.reflectScrolledClipView(sv.contentView)
        }
    }

    private func roundedBinding(
        get: @escaping () -> Double,
        set: @escaping (Double) -> Void,
        step: Double
    ) -> Binding<Double> {
        Binding(
            get: get,
            set: { raw in
                let snapped = (raw / step).rounded() * step
                set(snapped)
            }
        )
    }

    // MARK: - Themes

    private var themesTab: some View {
        let lightThemes = preferences.availableThemes.filter { !$0.isDark }
        let darkThemes = preferences.availableThemes.filter { $0.isDark }

        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Toggle("Match system appearance", isOn: Binding(
                    get: { preferences.followSystemAppearance },
                    set: { newValue in
                        preferences.setFollowSystemAppearance(newValue, currentColorScheme: systemColorScheme)
                    }
                ))
                Spacer()
                if preferences.customThemesDirectory != nil {
                    Button("Themes Folder…") {
                        openCustomThemesFolder()
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    themeGroup(
                        title: "Light",
                        inUseCaption: preferences.followSystemAppearance && systemColorScheme == .light,
                        themes: lightThemes
                    )

                    themeGroup(
                        title: "Dark",
                        inUseCaption: preferences.followSystemAppearance && systemColorScheme == .dark,
                        themes: darkThemes
                    )
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .frame(height: 440)
        }
    }

    private func themeGroup(title: String, inUseCaption: Bool, themes: [EngramTheme]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                if inUseCaption {
                    Text("In use now")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
                Spacer()
            }

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3),
                spacing: 16
            ) {
                ForEach(themes) { theme in
                    ThemeMiniCard(
                        theme: theme,
                        isSelected: isThemeSelected(theme),
                        onSelect: { selectTheme(theme) }
                    )
                }
            }
        }
    }

    private func isThemeSelected(_ theme: EngramTheme) -> Bool {
        if preferences.followSystemAppearance {
            return theme.isDark ? (preferences.darkThemeID == theme.id) : (preferences.lightThemeID == theme.id)
        }
        return preferences.themeID == theme.id
    }

    private func selectTheme(_ theme: EngramTheme) {
        if preferences.followSystemAppearance {
            if theme.isDark {
                preferences.darkThemeID = theme.id
            } else {
                preferences.lightThemeID = theme.id
            }
        } else {
            preferences.themeID = theme.id
        }
    }

    private func openCustomThemesFolder() {
        guard let dir = preferences.customThemesDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    // MARK: - Sync

    private var syncTab: some View {
        let iCloudEntitled = CloudKitSyncAdapter.hasCloudKitEntitlement(for: EngramCoreVersion.cloudKitContainerIdentifier)
        let dbPath = store.engine.databasePath
        let displayDBPath = (dbPath as NSString).abbreviatingWithTildeInPath

        return Form {
            // Status row first
            Section {
                HStack(spacing: 12) {
                    syncStatusIcon(iCloudEntitled: iCloudEntitled)
                        .font(.system(size: 20))
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(syncHeadline(iCloudEntitled: iCloudEntitled))
                            .font(.system(size: 13, weight: .medium))
                        Text(syncSubtitle(iCloudEntitled: iCloudEntitled))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if (preferences.syncMode == .icloud && iCloudEntitled)
                        || preferences.syncMode == .webdav
                        || preferences.syncMode == .linkedFolder
                        || preferences.syncMode == .folderSync {
                        if isSyncing || (preferences.syncMode == .icloud && store.cloudKitStatus == .syncing) {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Button("Sync Now") {
                                runManualSync()
                            }
                            .disabled(syncNowDisabled)
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            Section {
                Picker("Sync with", selection: Binding(
                    get: { preferences.syncMode },
                    set: { mode in
                        syncStatusText = ""
                        Task { await store.configureSyncTransport(mode: mode) }
                    }
                )) {
                    ForEach(SyncTransportMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                if preferences.syncMode == .webdav {
                    LabeledContent("Server URL") {
                        TextField("https://cloud.example.com/dav/Engram", text: $preferences.webDAVServerURL)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 280)
                    }
                    LabeledContent("Username") {
                        TextField("Optional", text: $preferences.webDAVUsername)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 280)
                    }
                    LabeledContent("Password") {
                        SecureField("Optional", text: $preferences.webDAVPassword)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 280)
                    }
                    LabeledContent("Passphrase") {
                        SecureField("Optional E2EE passphrase", text: $preferences.webDAVPassphrase)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 280)
                    }
                } else if preferences.syncMode == .linkedFolder {
                    folderPickerRow(path: $preferences.linkedVaultPath) {
                        Task { await store.configureSyncTransport(mode: .linkedFolder) }
                    }
                } else if preferences.syncMode == .folderSync {
                    folderPickerRow(path: $preferences.folderSyncPath, onPicked: nil)
                }
            } footer: {
                Text(syncFooterDescription)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Library") {
                LabeledContent("Location") {
                    HStack(spacing: 8) {
                        Text(displayDBPath)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dbPath)])
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var activeSyncFolderPath: String {
        switch preferences.syncMode {
        case .linkedFolder: preferences.linkedVaultPath
        case .folderSync: preferences.folderSyncPath
        default: ""
        }
    }

    private var syncNowDisabled: Bool {
        switch preferences.syncMode {
        case .icloud: false
        case .webdav: preferences.webDAVServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .linkedFolder, .folderSync: activeSyncFolderPath.isEmpty
        case .none: true
        }
    }

    @ViewBuilder
    private func syncStatusIcon(iCloudEntitled: Bool) -> some View {
        switch preferences.syncMode {
        case .none:
            Image(systemName: "icloud.slash")
                .foregroundStyle(.secondary)
        case .icloud:
            Image(systemName: iCloudEntitled ? "checkmark.icloud.fill" : "exclamationmark.icloud")
                .foregroundStyle(iCloudEntitled ? Color.accentColor : Color.orange)
        case .webdav:
            if !syncStatusText.isEmpty && syncStatusText.hasPrefix("Couldn't") {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else if preferences.webDAVServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Image(systemName: "externaldrive.badge.icloud")
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        case .linkedFolder, .folderSync:
            if !syncStatusText.isEmpty && syncStatusText.hasPrefix("Couldn't") {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else if activeSyncFolderPath.isEmpty {
                Image(systemName: "folder.badge.questionmark")
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        }
    }

    private func syncHeadline(iCloudEntitled: Bool) -> String {
        switch preferences.syncMode {
        case .none:
            return "Sync is off"
        case .icloud:
            guard iCloudEntitled else { return "iCloud unavailable" }
            switch store.cloudKitStatus {
            case .syncing: return "Syncing with iCloud…"
            case .synced: return "iCloud Sync is active"
            case .idle: return "iCloud Sync is active"
            case .entitlementNotProvisioned: return "iCloud unavailable"
            case .accountUnavailable: return "iCloud account unavailable"
            case .error: return "iCloud sync error"
            }
        case .webdav:
            if isSyncing { return "Syncing with WebDAV…" }
            if !syncStatusText.isEmpty && syncStatusText.hasPrefix("Couldn't") { return syncStatusText }
            if preferences.webDAVServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Enter a WebDAV server URL"
            }
            return "WebDAV Sync is active"
        case .linkedFolder, .folderSync:
            if isSyncing { return "Syncing…" }
            if !syncStatusText.isEmpty && syncStatusText.hasPrefix("Couldn't") { return syncStatusText }
            if activeSyncFolderPath.isEmpty { return "Choose a folder to start syncing" }
            return "Up to date"
        }
    }

    private func syncSubtitle(iCloudEntitled: Bool) -> String {
        switch preferences.syncMode {
        case .none:
            return "Notes are stored locally on this Mac."
        case .icloud:
            guard iCloudEntitled else {
                return "Sign the app with an iCloud capability to enable CloudKit sync."
            }
            switch store.cloudKitStatus {
            case .syncing:
                return "Uploading and fetching changes…"
            case let .synced(date):
                return "Last synced \(date.formatted(.relative(presentation: .named)))"
            case .idle:
                return "Changes sync automatically with iCloud."
            case .entitlementNotProvisioned:
                return "Sign the app with an iCloud capability to enable CloudKit sync."
            case let .accountUnavailable(msg):
                return msg
            case let .error(msg):
                return msg
            }
        case .webdav:
            if let lastSyncedDate {
                return "Last synced \(lastSyncedDate.formatted(.relative(presentation: .named)))"
            }
            let url = preferences.webDAVServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if url.isEmpty {
                return "Configure Nextcloud, OwnCloud, Synology, or any WebDAV endpoint below."
            }
            let e2ee = !preferences.webDAVPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return e2ee ? "End-to-end encrypted · \(url)" : url
        case .linkedFolder, .folderSync:
            if let lastSyncedDate {
                return "Last synced \(lastSyncedDate.formatted(.relative(presentation: .named)))"
            }
            if activeSyncFolderPath.isEmpty {
                return "Select a folder below."
            }
            return (activeSyncFolderPath as NSString).abbreviatingWithTildeInPath
        }
    }

    private var syncFooterDescription: String {
        switch preferences.syncMode {
        case .none:
            return "Notes stay in your local Engram library."
        case .icloud:
            return "Notes, tags, and attachments sync privately through your iCloud account."
        case .webdav:
            return "Syncs with Nextcloud, OwnCloud, Synology, Fastmail, or any WebDAV server. Add a passphrase for client-side end-to-end encryption."
        case .linkedFolder:
            return "Mirrors plain Markdown files two-way with a folder on disk, compatible with Obsidian vaults."
        case .folderSync:
            return "Exchanges snapshots through a shared folder such as iCloud Drive or Dropbox."
        }
    }

    private func folderPickerRow(path: Binding<String>, onPicked: (() -> Void)?) -> some View {
        let displayPath = path.wrappedValue.isEmpty
            ? "Not selected"
            : (path.wrappedValue as NSString).abbreviatingWithTildeInPath
        return LabeledContent("Folder") {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Text(displayPath)
                        .font(.system(size: 12))
                        .foregroundStyle(path.wrappedValue.isEmpty ? .tertiary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: 210, alignment: .trailing)

                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = true
                    if panel.runModal() == .OK, let url = panel.url {
                        path.wrappedValue = url.path
                        onPicked?()
                    }
                }
                if !path.wrappedValue.isEmpty {
                    Button {
                        NSWorkspace.shared.open(URL(fileURLWithPath: path.wrappedValue))
                    } label: {
                        Image(systemName: "arrow.up.forward.square")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderless)
                    .help("Show in Finder")
                }
            }
        }
    }

    private func runManualSync() {
        isSyncing = true
        store.errorMessage = nil
        syncStatusText = ""
        Task {
            if preferences.syncMode == .icloud {
                await store.onSyncCloudKitNow?()
            } else if preferences.syncMode == .webdav {
                await store.syncWebDAVNow()
            } else if preferences.syncMode == .linkedFolder {
                await store.syncLinkedVaultNow()
            } else if preferences.syncMode == .folderSync {
                await store.syncFolderNow()
            }
            if let err = store.errorMessage, !err.isEmpty {
                syncStatusText = "Couldn't sync: \(err)"
            } else {
                lastSyncedDate = Date()
                syncStatusText = ""
            }
            isSyncing = false
        }
    }

    // MARK: - Security

    private var securityTab: some View {
        let hasVault = store.hasConfiguredVault
        let isUnlocked = !store.unlockedKeyring.isEmpty

        return Form {
            Section {
                LabeledContent("Password") {
                    HStack(spacing: 8) {
                        if hasVault && isUnlocked {
                            Button("Lock Now") {
                                Task { await store.lockSessionNow() }
                            }
                        }
                        Button(hasVault ? "Change Password…" : "Set Password…") {
                            currentPassword = ""
                            newPassword = ""
                            confirmPassword = ""
                            passwordHint = store.vaultHint ?? ""
                            passwordSheetError = ""
                            showPasswordSheet = true
                        }
                    }
                }

                if BiometricVaultCache.canUseTouchID() {
                    Toggle("Unlock with Touch ID", isOn: Binding(
                        get: { preferences.touchIDEnabled },
                        set: { enabled in
                            preferences.touchIDEnabled = enabled
                            Task {
                                let keys = (try? await store.engine.reader.listVaultKeys()) ?? []
                                if enabled {
                                    for rec in keys {
                                        if let key = store.unlockedKeyring[rec.keyID] {
                                            try? BiometricVaultCache.storeCachedKey(key, keyID: rec.keyID)
                                        }
                                    }
                                } else {
                                    for rec in keys {
                                        BiometricVaultCache.clearCachedKey(keyID: rec.keyID)
                                    }
                                }
                            }
                        }
                    ))
                    .disabled(!hasVault)
                }

                Picker("Lock after", selection: $preferences.autoLockMinutes) {
                    Text("Never").tag(0)
                    Text("1 minute").tag(1)
                    Text("5 minutes").tag(5)
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                }
                .disabled(!hasVault)
            } footer: {
                Text("Note titles (first line) and #tags remain visible in note lists. If you forget this password, locked notes can't be recovered.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Agents & MCP

    private var mcpConfigOptions: MCPClientConfigGenerator.Options {
        let only = mcpOnlyTagsText.split(separator: ",").map(String.init)
        let exclude = mcpExcludeTagsText.split(separator: ",").map(String.init)
        return MCPClientConfigGenerator.Options(
            cliPath: MCPClientConfigGenerator.defaultCLIPath(),
            allowWrites: mcpAllowWrites,
            onlyTags: only,
            excludeTags: exclude
        )
    }

    private var agentsTab: some View {
        let snippet = MCPClientConfigGenerator.snippet(for: mcpClient, options: mcpConfigOptions)
        let isCommand = (mcpClient == .claudeCode || mcpClient == .codex)

        return Form {
            Section {
                LabeledContent("Server Binary") {
                    Text((mcpConfigOptions.cliPath as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }

                Toggle("Allow agents to create and edit notes", isOn: $mcpAllowWrites)

                TextField("Only allow tags", text: $mcpOnlyTagsText, prompt: Text("e.g. work, projects (optional)"))
                TextField("Exclude tags", text: $mcpExcludeTagsText, prompt: Text("e.g. personal, journal (optional)"))
            } header: {
                Text("Model Context Protocol (MCP)")
            } footer: {
                Text("Read-only by default. Locked notes are strictly excluded, every agent edit saves a version-history snapshot first, and changes sync immediately while Engram is running.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Agent Client", selection: $mcpClient) {
                    ForEach(MCPClientKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }

                ScrollView(.horizontal, showsIndicators: true) {
                    Text(snippet)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )

                HStack {
                    Button {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(snippet, forType: .string)
                        mcpCopiedFeedback = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.8))
                            mcpCopiedFeedback = false
                        }
                    } label: {
                        Label(
                            mcpCopiedFeedback ? "Copied" : (isCommand ? "Copy Setup Command" : "Copy JSON Config"),
                            systemImage: mcpCopiedFeedback ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .controlSize(.small)

                    Spacer()

                    Text(mcpAllowWrites ? "Read + Write (--allow-writes)" : "Read-Only")
                        .font(.caption)
                        .foregroundStyle(mcpAllowWrites ? .orange : .secondary)
                }
            } header: {
                Text("Connect Your Agent")
            }

            Section {
                if mcpActivity.isEmpty {
                    Text("No recent agent activity recorded yet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(mcpActivity.prefix(12)) { entry in
                        HStack(spacing: 8) {
                            Image(systemName: entry.isWrite ? "pencil.circle.fill" : "eye.circle")
                                .foregroundStyle(entry.isError ? .red : (entry.isWrite ? Color.accentColor : .secondary))
                                .font(.system(size: 13))

                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(entry.tool)
                                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    Text("· \(entry.clientName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if let title = entry.noteTitle, !title.isEmpty {
                                    Text(title)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }

                            Spacer()

                            Text(Self.relativeTimestamp(ms: entry.timestampMs))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                HStack {
                    Button("Refresh") {
                        mcpActivity = MCPActivityLog.readRecent(in: store.engine.dataDirectory, limit: 25)
                    }
                    .controlSize(.small)

                    if !mcpActivity.isEmpty {
                        Button("Clear Activity", role: .destructive) {
                            MCPActivityLog.clear(in: store.engine.dataDirectory)
                            mcpActivity = []
                        }
                        .controlSize(.small)
                    }
                    Spacer()
                }
            } header: {
                Text("Recent Agent Activity")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            mcpActivity = MCPActivityLog.readRecent(in: store.engine.dataDirectory, limit: 25)
        }
        .onChange(of: store.agentModifiedNoteIDs) { _, _ in
            mcpActivity = MCPActivityLog.readRecent(in: store.engine.dataDirectory, limit: 25)
        }
    }

    private static func relativeTimestamp(ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private var passwordChangeSheet: some View {
        let strength = VaultCrypto.estimateStrength(newPassword)
        let isChanging = store.hasConfiguredVault
        return VStack(alignment: .leading, spacing: 14) {
            Text(isChanging ? "Change Password" : "Set Note Password")
                .font(.headline)

            VStack(spacing: 8) {
                if isChanging {
                    SecureField("Current Password", text: $currentPassword)
                        .textFieldStyle(.roundedBorder)
                }
                SecureField("New Password", text: $newPassword)
                    .textFieldStyle(.roundedBorder)
                SecureField("Confirm Password", text: $confirmPassword)
                    .textFieldStyle(.roundedBorder)
                TextField("Hint (optional)", text: $passwordHint)
                    .textFieldStyle(.roundedBorder)
            }

            if !newPassword.isEmpty && strength.score <= 1 {
                Text("Easy to guess")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if !passwordSheetError.isEmpty {
                Text(passwordSheetError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { showPasswordSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button(isChanging ? "Change Password" : "Set Password") {
                    commitPasswordChange(isChanging: isChanging)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(newPassword.isEmpty || newPassword != confirmPassword || (isChanging && currentPassword.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func commitPasswordChange(isChanging: Bool) {
        let oldPwd = currentPassword
        let nextPwd = newPassword
        let nextHint = passwordHint.isEmpty ? nil : passwordHint
        Task {
            do {
                if isChanging {
                    let keys = try await store.engine.reader.listVaultKeys()
                    guard !keys.isEmpty else {
                        showPasswordSheet = false
                        return
                    }
                    var rewrappedAny = false
                    for rec in keys {
                        if let (updated, dataKey) = try? VaultCrypto.rewrapVaultKey(
                            existingRecord: rec,
                            oldPassword: oldPwd,
                            newPassword: nextPwd,
                            newHint: nextHint
                        ) {
                            try await store.engine.writer.saveVaultKey(updated)
                            store.unlockedKeyring[updated.keyID] = dataKey
                            store.notifyVaultKeyChanged(keyID: updated.keyID)
                            if preferences.touchIDEnabled {
                                try? BiometricVaultCache.storeCachedKey(dataKey, keyID: updated.keyID)
                            }
                            rewrappedAny = true
                        }
                    }
                    guard rewrappedAny else {
                        passwordSheetError = "Incorrect current password."
                        return
                    }
                } else {
                    let (rec, key) = try VaultCrypto.createVaultKey(password: nextPwd, hint: nextHint)
                    try await store.engine.writer.saveVaultKey(rec)
                    store.unlockedKeyring[rec.keyID] = key
                    store.notifyVaultKeyChanged(keyID: rec.keyID)
                    if preferences.touchIDEnabled {
                        try? BiometricVaultCache.storeCachedKey(key, keyID: rec.keyID)
                    }
                }
                await store.refreshAll()
                showPasswordSheet = false
            } catch {
                passwordSheetError = "Couldn't update password."
            }
        }
    }
}

// MARK: - Miniature Theme Card

private struct ThemeMiniCard: View {
    let theme: EngramTheme
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 7) {
                HStack(spacing: 0) {
                    // Miniature Sidebar Strip
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 2.5) {
                            Circle().fill(theme.sidebarDimColor.opacity(0.45)).frame(width: 3.5, height: 3.5)
                            Circle().fill(theme.sidebarDimColor.opacity(0.45)).frame(width: 3.5, height: 3.5)
                            Circle().fill(theme.sidebarDimColor.opacity(0.45)).frame(width: 3.5, height: 3.5)
                        }
                        .padding(.bottom, 2)

                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(theme.sidebarAccentColor)
                            .frame(width: 15, height: 3)
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(theme.sidebarDimColor.opacity(0.55))
                            .frame(width: 18, height: 2.5)
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(theme.sidebarDimColor.opacity(0.4))
                            .frame(width: 13, height: 2.5)
                        Spacer()
                    }
                    .padding(.top, 7)
                    .padding(.horizontal, 6)
                    .frame(width: 30)
                    .background(theme.sidebarBgColor)

                    Rectangle()
                        .fill(theme.hairlineColor.opacity(0.6))
                        .frame(width: 0.5)

                    // Miniature Note Surface
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Notes")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(theme.headingColor)

                        HStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(theme.textColor.opacity(0.55))
                                .frame(width: 38, height: 3)
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(Color(hex: theme.palette.hlYellow))
                                .frame(width: 24, height: 5)
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(theme.textColor.opacity(0.4))
                                .frame(width: 18, height: 3)
                        }

                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(theme.dimTextColor.opacity(0.45))
                            .frame(width: 72, height: 3)

                        HStack(spacing: 5) {
                            // Tiny checked todo dot + line
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(theme.accentColor)
                                .frame(width: 6, height: 6)
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(theme.dimTextColor.opacity(0.4))
                                .frame(width: 34, height: 2.5)
                        }
                        .padding(.top, 1)

                        Spacer()

                        // Tiny #tag pill
                        Text("#notes")
                            .font(.system(size: 7.5, weight: .medium))
                            .foregroundStyle(theme.tagFgColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(theme.tagBgColor))
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(theme.editorBgColor)
                }
                .frame(height: 100)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.primary.opacity(isHovering ? 0.22 : 0.12), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(isHovering ? 0.10 : 0.04), radius: isHovering ? 6 : 2, y: isHovering ? 2 : 1)
                .padding(3)
                .overlay(
                    RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                        .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 2.5)
                )

                Text(theme.name)
                    .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: hovering ? 0.08 : 0.18)) {
                isHovering = hovering
            }
        }
    }
}
