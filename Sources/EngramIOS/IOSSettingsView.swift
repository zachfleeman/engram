import SwiftUI
import UniformTypeIdentifiers
import EngramCore
import EngramEditor
import EngramSync

struct IOSSettingsView: View {
    @Bindable var preferences: AppPreferences
    @Bindable var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemColorScheme

    @State private var previewController = EngramEditorController()
    @State private var isCustomDateFormat = false
    @State private var showFolderPicker = false
    @State private var isSyncing = false
    @State private var lastSyncedDate: Date? = nil
    @State private var showPasswordSheet = false
    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var passwordHint = ""
    @State private var passwordError = ""

    private static let datePresets = [
        "yyyy-MM-dd",
        "EEEE, MMMM d, yyyy",
        "d MMMM yyyy",
        "MMM d, yyyy"
    ]

    init(preferences: AppPreferences, store: LibraryStore) {
        self.preferences = preferences
        self.store = store
        _isCustomDateFormat = State(initialValue: !Self.datePresets.contains(preferences.dailyNoteDateFormat))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        generalSettings
                    } label: {
                        Label("General", systemImage: "gearshape")
                    }
                    NavigationLink {
                        editorSettings
                    } label: {
                        Label("Editor", systemImage: "textformat")
                    }
                    NavigationLink {
                        themesSettings
                    } label: {
                        Label("Themes", systemImage: "paintpalette")
                    }
                    NavigationLink {
                        syncSettings
                    } label: {
                        Label("Sync", systemImage: "icloud")
                    }
                    NavigationLink {
                        securitySettings
                    } label: {
                        Label("Security", systemImage: "lock")
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: - General

    private var generalSettings: some View {
        let normalizedTag = preferences.dailyNoteTag
            .trimmingCharacters(in: CharacterSet(charactersIn: "# "))
            .isEmpty ? "daily" : preferences.dailyNoteTag.trimmingCharacters(in: CharacterSet(charactersIn: "# "))

        return Form {
            Section {
                Toggle("Move completed todos to bottom", isOn: $preferences.typography.autoSortCompletedTodos)
            }

            Section {
                Picker("Date format", selection: Binding(
                    get: { isCustomDateFormat ? "__custom__" : preferences.dailyNoteDateFormat },
                    set: { val in
                        if val == "__custom__" {
                            isCustomDateFormat = true
                        } else {
                            isCustomDateFormat = false
                            preferences.dailyNoteDateFormat = val
                        }
                    }
                )) {
                    ForEach(Self.datePresets, id: \.self) { fmt in
                        Text(Self.formatToday(using: fmt)).tag(fmt)
                    }
                    Text("Custom…").tag("__custom__")
                }

                if isCustomDateFormat {
                    TextField("Pattern (e.g. yyyy-MM-dd)", text: $preferences.dailyNoteDateFormat)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    LabeledContent("Preview", value: Self.formatToday(using: preferences.dailyNoteDateFormat))
                }

                HStack {
                    Text("Tag")
                    Spacer()
                    Text("#").foregroundStyle(.secondary)
                    TextField("daily", text: $preferences.dailyNoteTag)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 160)
                }
            } header: {
                Text("Daily Notes")
            } footer: {
                Text("Daily notes are titled with the date and tagged #\(normalizedTag).")
            }
        }
        .navigationTitle("General")
    }

    private static func formatToday(using pattern: String) -> String {
        let df = DateFormatter()
        let cleaned = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        df.dateFormat = cleaned.isEmpty ? "yyyy-MM-dd" : cleaned
        return df.string(from: Date())
    }

    // MARK: - Editor

    private static let previewSample = """
    ## Morning Notes
    Write with **bold**, ==highlights==, and `inline code` #writing
    - [x] Draft opening section
    - [ ] Review typography
    """

    private var editorSettings: some View {
        let theme = preferences.activeTheme(for: systemColorScheme)
        let fonts = EngramFonts.availableFontFamilies
        let lineHeight = preferences.typography.fontSize * preferences.typography.lineHeightMultiple
        let previewHeight = CGFloat(min(320.0, max(200.0, ceil(5.5 * lineHeight + 3.0 * preferences.typography.paragraphSpacing + 38.0))))
        return Form {
            Section {
                EngramMarkdownEditor(
                    noteID: "ios-settings-preview",
                    externalRevision: 0,
                    initialText: Self.previewSample,
                    theme: theme,
                    typography: preferences.typography,
                    isReadOnly: true,
                    editorController: previewController,
                    onTextChanged: { _, _ in },
                    onNavigate: { _ in },
                    onToggleFold: { _, _ in },
                    onAutocompleteChanged: { _ in }
                )
                .frame(height: previewHeight)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .scrollDisabled(true)
                .allowsHitTesting(false)
                .onAppear {
                    previewController.textView?.isScrollEnabled = false
                    previewController.textView?.isUserInteractionEnabled = false
                    previewController.textView?.contentOffset = .zero
                }
                .onChange(of: preferences.typography) { _, _ in
                    previewController.textView?.isScrollEnabled = false
                    previewController.textView?.contentOffset = .zero
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            }

            Section("Typeface") {
                Picker("Text", selection: $preferences.typography.bodyFontName) {
                    ForEach(fonts, id: \.self) { f in Text(f).tag(f) }
                }
                Picker("Headings", selection: $preferences.typography.headingFontName) {
                    ForEach(fonts, id: \.self) { f in Text(f).tag(f) }
                }
                Picker("Code", selection: $preferences.typography.codeFontName) {
                    ForEach(fonts, id: \.self) { f in Text(f).tag(f) }
                }
            }

            Section("Size & Spacing") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Font Size")
                        Spacer()
                        Text("\(Int(preferences.typography.fontSize)) pt").foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: $preferences.typography.fontSize, in: 12...26, step: 1)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Line Height")
                        Spacer()
                        Text(String(format: "%.2f", preferences.typography.lineHeightMultiple)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: $preferences.typography.lineHeightMultiple, in: 1.2...2.0, step: 0.05)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Paragraph Spacing")
                        Spacer()
                        Text("\(Int(preferences.typography.paragraphSpacing)) pt").foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: $preferences.typography.paragraphSpacing, in: 0...24, step: 1)
                }
            }

            Section("Writing") {
                Picker("Markdown", selection: $preferences.typography.markupMode) {
                    Text("Hide").tag(MarkupDisplayMode.hide)
                    Text("Dim").tag(MarkupDisplayMode.dim)
                    Text("Show").tag(MarkupDisplayMode.show)
                }
                .pickerStyle(.segmented)

                Toggle("Check spelling while typing", isOn: $preferences.typography.spellCheckEnabled)
                Toggle("Show link previews", isOn: $preferences.typography.linkPreviewsEnabled)
            }

            Section {
                Button("Reset to Defaults") {
                    preferences.resetEditorDefaults()
                }
                .disabled(preferences.isDefaultEditorSettings)
            }
        }
        .navigationTitle("Editor")
    }

    // MARK: - Themes

    private var themesSettings: some View {
        let lightThemes = preferences.availableThemes.filter { !$0.isDark }
        let darkThemes = preferences.availableThemes.filter { $0.isDark }

        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Toggle(
                    "Match system appearance",
                    isOn: Binding(
                        get: { preferences.followSystemAppearance },
                        set: { preferences.setFollowSystemAppearance($0, currentColorScheme: systemColorScheme) }
                    )
                )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(uiColor: .secondarySystemGroupedBackground)))

                themeSection("Light", inUse: preferences.followSystemAppearance && systemColorScheme == .light, themes: lightThemes)
                themeSection("Dark", inUse: preferences.followSystemAppearance && systemColorScheme == .dark, themes: darkThemes)
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Themes")
    }

    private func themeSection(_ title: String, inUse: Bool, themes: [EngramTheme]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title).font(.headline)
                if inUse {
                    Text("In use now")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 12)], spacing: 14) {
                ForEach(themes) { theme in
                    let selected = isThemeSelected(theme)
                    Button {
                        selectTheme(theme)
                    } label: {
                        VStack(spacing: 6) {
                            HStack(spacing: 0) {
                                Rectangle().fill(theme.sidebarBgColor).frame(width: 24)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("Notes")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(theme.headingColor)
                                    HStack(spacing: 3) {
                                        RoundedRectangle(cornerRadius: 1.5).fill(theme.textColor.opacity(0.55)).frame(width: 38, height: 3)
                                        RoundedRectangle(cornerRadius: 1.5).fill(Color(hex: theme.palette.hlYellow)).frame(width: 22, height: 5)
                                    }
                                    RoundedRectangle(cornerRadius: 1.5).fill(theme.dimTextColor.opacity(0.45)).frame(width: 68, height: 3)
                                    Spacer()
                                    Text("#notes")
                                        .font(.system(size: 8, weight: .medium))
                                        .foregroundStyle(theme.tagFgColor)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(Capsule().fill(theme.tagBgColor))
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .background(theme.editorBgColor)
                            }
                            .frame(height: 92)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
                            )
                            .padding(3)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                                    .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 2.5)
                            )

                            Text(theme.name)
                                .font(.caption.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? .primary : .secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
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
            if theme.isDark { preferences.darkThemeID = theme.id }
            else { preferences.lightThemeID = theme.id }
        } else {
            preferences.themeID = theme.id
        }
    }

    // MARK: - Sync

    private var syncSettings: some View {
        let iCloudOK = CloudKitSyncAdapter.hasCloudKitEntitlement(for: EngramCoreVersion.cloudKitContainerIdentifier)
        let webDAVHasURL = !preferences.webDAVServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let headline: String = {
            switch preferences.syncMode {
            case .none: return "Sync is off"
            case .icloud:
                guard iCloudOK else { return "iCloud unavailable" }
                switch store.cloudKitStatus {
                case .syncing: return "Syncing with iCloud…"
                case .synced, .idle: return "iCloud Sync is active"
                case .entitlementNotProvisioned: return "iCloud unavailable"
                case .accountUnavailable: return "iCloud account unavailable"
                case .error: return "iCloud sync error"
                }
            case .webdav:
                if isSyncing { return "Syncing with WebDAV…" }
                return webDAVHasURL ? "WebDAV Sync is active" : "Enter a WebDAV server URL"
            case .linkedFolder, .folderSync:
                return "Up to date"
            }
        }()
        let subtitle: String? = {
            if preferences.syncMode == .icloud, iCloudOK {
                switch store.cloudKitStatus {
                case .syncing: return "Uploading and fetching changes…"
                case let .synced(date): return "Last synced \(date.formatted(.relative(presentation: .named)))"
                case .idle: return "Changes sync automatically with iCloud."
                case .entitlementNotProvisioned: return nil
                case let .accountUnavailable(msg): return msg
                case let .error(msg): return msg
                }
            }
            if let lastSyncedDate {
                return "Last synced \(lastSyncedDate.formatted(.relative(presentation: .named)))"
            }
            if preferences.syncMode == .webdav && webDAVHasURL {
                let e2ee = !preferences.webDAVPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                return e2ee ? "End-to-end encrypted" : preferences.webDAVServerURL
            }
            return nil
        }()

        let statusSymbol: String = {
            switch preferences.syncMode {
            case .none: return "icloud.slash"
            case .icloud: return iCloudOK ? "checkmark.icloud.fill" : "exclamationmark.icloud"
            case .webdav: return webDAVHasURL ? "checkmark.circle.fill" : "externaldrive.badge.icloud"
            case .linkedFolder, .folderSync: return "folder"
            }
        }()

        let statusTint: Color = {
            switch preferences.syncMode {
            case .none: return .secondary
            case .icloud: return iCloudOK ? .accentColor : .orange
            case .webdav: return webDAVHasURL ? .green : .secondary
            case .linkedFolder, .folderSync: return .accentColor
            }
        }()

        return Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: statusSymbol)
                        .font(.system(size: 20))
                        .foregroundStyle(statusTint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(headline)
                            .font(.subheadline.weight(.medium))
                        if let subtitle {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if (preferences.syncMode == .icloud && iCloudOK)
                        || (preferences.syncMode == .webdav && webDAVHasURL)
                        || preferences.syncMode == .linkedFolder
                        || preferences.syncMode == .folderSync {
                        if isSyncing || (preferences.syncMode == .icloud && store.cloudKitStatus == .syncing) {
                            ProgressView()
                        } else {
                            Button("Sync Now") {
                                isSyncing = true
                                Task {
                                    if preferences.syncMode == .icloud {
                                        await store.onSyncCloudKitNow?()
                                    } else if preferences.syncMode == .webdav {
                                        await store.syncWebDAVNow()
                                    } else if preferences.syncMode == .linkedFolder {
                                        await store.syncLinkedVaultNow()
                                    } else {
                                        await store.syncFolderNow()
                                    }
                                    lastSyncedDate = Date()
                                    isSyncing = false
                                }
                            }
                        }
                    }
                }
            }

            Section {
                Picker("Sync with", selection: Binding(
                    get: { preferences.syncMode },
                    set: { mode in Task { await store.configureSyncTransport(mode: mode) } }
                )) {
                    ForEach(SyncTransportMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                if preferences.syncMode == .webdav {
                    TextField("Server URL", text: $preferences.webDAVServerURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Username (optional)", text: $preferences.webDAVUsername)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password (optional)", text: $preferences.webDAVPassword)
                    SecureField("Encryption Passphrase (optional)", text: $preferences.webDAVPassphrase)
                } else if preferences.syncMode == .linkedFolder || preferences.syncMode == .folderSync {
                    Button("Choose Folder…") {
                        showFolderPicker = true
                    }
                }
            } footer: {
                switch preferences.syncMode {
                case .icloud:
                    Text("Notes, tags, and attachments sync privately through your iCloud account.")
                case .webdav:
                    Text("Syncs with Nextcloud, OwnCloud, Synology, Fastmail, or any WebDAV server. Add a passphrase for end-to-end encryption.")
                case .linkedFolder:
                    Text("Mirrors plain Markdown files two-way with a folder in Files, compatible with Obsidian.")
                case .folderSync:
                    Text("Exchanges snapshots through a shared folder.")
                case .none:
                    Text("Notes stay on this device until sync is enabled.")
                }
            }
        }
        .navigationTitle("Sync")
        .fileImporter(isPresented: $showFolderPicker, allowedContentTypes: [.folder]) { result in
            if case let .success(url) = result {
                _ = url.startAccessingSecurityScopedResource()
                if preferences.syncMode == .linkedFolder {
                    preferences.linkedVaultPath = url.path
                    Task { await store.configureSyncTransport(mode: .linkedFolder) }
                } else {
                    preferences.folderSyncPath = url.path
                }
            }
        }
    }

    // MARK: - Security

    private var securitySettings: some View {
        let hasVault = store.hasConfiguredVault
        let isUnlocked = !store.unlockedKeyring.isEmpty

        return Form {
            Section {
                Button(hasVault ? "Change Password…" : "Set Password…") {
                    currentPassword = ""
                    newPassword = ""
                    confirmPassword = ""
                    passwordHint = store.vaultHint ?? ""
                    passwordError = ""
                    showPasswordSheet = true
                }

                if hasVault && isUnlocked {
                    Button("Lock Now") {
                        Task { await store.lockSessionNow() }
                    }
                }

                if BiometricVaultCache.canUseTouchID() {
                    Toggle("Unlock with \(BiometricVaultCache.biometryDisplayName())", isOn: $preferences.touchIDEnabled)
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
            }
        }
        .navigationTitle("Security")
        .sheet(isPresented: $showPasswordSheet) {
            NavigationStack {
                Form {
                    Section {
                        if hasVault {
                            SecureField("Current Password", text: $currentPassword)
                        }
                        SecureField("New Password", text: $newPassword)
                        SecureField("Confirm Password", text: $confirmPassword)
                        TextField("Hint (optional)", text: $passwordHint)
                    } footer: {
                        if !passwordError.isEmpty {
                            Text(passwordError).foregroundStyle(.red)
                        }
                    }
                }
                .navigationTitle(hasVault ? "Change Password" : "Set Password")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showPasswordSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            commitPassword(isChanging: hasVault)
                        }
                        .disabled(newPassword.isEmpty || newPassword != confirmPassword || (hasVault && currentPassword.isEmpty))
                    }
                }
            }
        }
    }

    private func commitPassword(isChanging: Bool) {
        let oldPwd = currentPassword
        let nextPwd = newPassword
        let nextHint = passwordHint.isEmpty ? nil : passwordHint
        Task {
            do {
                if isChanging {
                    let keys = try await store.engine.reader.listVaultKeys()
                    var ok = false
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
                            ok = true
                        }
                    }
                    guard ok else {
                        passwordError = "Incorrect current password."
                        return
                    }
                } else {
                    let (rec, key) = try VaultCrypto.createVaultKey(password: nextPwd, hint: nextHint)
                    try await store.engine.writer.saveVaultKey(rec)
                    store.unlockedKeyring[rec.keyID] = key
                    store.notifyVaultKeyChanged(keyID: rec.keyID)
                }
                await store.refreshAll()
                showPasswordSheet = false
            } catch {
                passwordError = "Couldn't update password."
            }
        }
    }
}
