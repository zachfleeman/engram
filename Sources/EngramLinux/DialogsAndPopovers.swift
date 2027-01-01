import Foundation
import CAdwaita
import CWebKit
import EngramCore
import EngramSync

/// Native Libadwaita Preferences Dialog, Quick Open Palette, Note Info Popover, and Action Dialogs.
enum EngramDialogs {
    private final class ICloudAuthRowState: @unchecked Sendable {
        var dialogAlive: Bool = true
        var isSignedIn: Bool
        let accountRow: UnsafeMutablePointer<GtkWidget>
        let authButton: UnsafeMutablePointer<GtkWidget>
        var onStatusUpdated: ((Bool) -> Void)?

        init(
            isSignedIn: Bool,
            accountRow: UnsafeMutablePointer<GtkWidget>,
            authButton: UnsafeMutablePointer<GtkWidget>
        ) {
            self.isSignedIn = isSignedIn
            self.accountRow = accountRow
            self.authButton = authButton
        }

        func apply(signedIn: Bool, statusMessage: String) {
            guard dialogAlive else { return }
            isSignedIn = signedIn
            adw_action_row_set_subtitle(engram_as_adw_action_row(accountRow), statusMessage)
            if signedIn {
                gtk_button_set_label(engram_as_button(authButton), "Sign Out")
                gtk_widget_remove_css_class(authButton, "suggested-action")
            } else {
                gtk_button_set_label(engram_as_button(authButton), "Sign in with Apple ID")
                gtk_widget_add_css_class(authButton, "suggested-action")
            }
            onStatusUpdated?(signedIn)
        }
    }

    // MARK: - Preferences Dialog (AdwPreferencesDialog)

    static func presentPreferences(
        parent: UnsafeMutablePointer<GtkWidget>,
        window: UnsafeMutablePointer<GtkWindow>,
        preferences: LinuxPreferences,
        systemThemeDescription: String?,
        hasVault: Bool,
        vaultHint: String?,
        lastSyncSummary: String,
        dataDirectory: URL,
        initialPage: String? = nil,
        onUpdatePreferences: @escaping (LinuxPreferences) -> Void,
        onSignInICloud: @escaping (LinuxPreferences, @escaping @Sendable (Bool, String) -> Void) -> Void,
        onSignOutICloud: @escaping () -> Void,
        onSyncNow: @escaping () -> Void,
        onSetupVaultPassword: @escaping (String, String?) -> Void,
        onChangeVaultPassword: @escaping (String, String, String?) -> Void,
        onLockAllNotes: @escaping () -> Void,
        onCreateBackup: @escaping (String) -> Void,
        onRestoreBackup: @escaping (String) -> Void,
        onImportFolder: @escaping (String) -> Void,
        onShowToast: @escaping (String) -> Void = { _ in }
    ) {
        var prefs = preferences
        let dialog = adw_preferences_dialog_new()!
        adw_dialog_set_title(dialog, "Preferences")
        adw_dialog_set_content_width(dialog, 720)
        adw_dialog_set_content_height(dialog, 600)

        let allThemes = EngramTheme.builtIn
        let lightThemes = allThemes
        let darkThemes = allThemes

        // ===== PAGE 1: APPEARANCE =====
        let appearancePage = adw_preferences_page_new()!
        adw_preferences_page_set_name(engram_as_adw_preferences_page(appearancePage), "appearance")
        adw_preferences_page_set_title(engram_as_adw_preferences_page(appearancePage), "Appearance")
        adw_preferences_page_set_icon_name(engram_as_adw_preferences_page(appearancePage), "engram-appearance-symbolic")

        let themeGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(themeGroup), "Theme")

        let hasExternalEngine = (systemThemeDescription != nil)
        let followRow = adw_switch_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(followRow), "Follow System Theme")
        adw_action_row_set_subtitle(
            engram_as_adw_action_row(followRow),
            systemThemeDescription ?? "Automatically switch between Light and Dark palettes"
        )
        adw_switch_row_set_active(engram_as_adw_switch_row(followRow), prefs.followSystemTheme ? 1 : 0)

        let lightList = engram_string_list_new_empty()!
        for t in lightThemes { gtk_string_list_append(lightList, t.name) }
        let lightRow = adw_combo_row_new()!
        adw_combo_row_set_model(engram_as_adw_combo_row(lightRow), engram_as_list_model(rawPtr(lightList)))
        if let idx = lightThemes.firstIndex(where: { $0.id == prefs.lightThemeID }) {
            adw_combo_row_set_selected(engram_as_adw_combo_row(lightRow), guint(idx))
        }

        let darkList = engram_string_list_new_empty()!
        for t in darkThemes { gtk_string_list_append(darkList, t.name) }
        let darkRow = adw_combo_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(darkRow), "Dark Theme")
        adw_combo_row_set_model(engram_as_adw_combo_row(darkRow), engram_as_list_model(rawPtr(darkList)))
        if let idx = darkThemes.firstIndex(where: { $0.id == prefs.darkThemeID }) {
            adw_combo_row_set_selected(engram_as_adw_combo_row(darkRow), guint(idx))
        }

        func updateThemeRowVisibility() {
            if prefs.followSystemTheme && hasExternalEngine {
                gtk_widget_set_visible(lightRow, 0)
                gtk_widget_set_visible(darkRow, 0)
            } else if prefs.followSystemTheme {
                adw_preferences_row_set_title(engram_as_adw_preferences_row(lightRow), "Light Theme")
                gtk_widget_set_visible(lightRow, 1)
                gtk_widget_set_visible(darkRow, 1)
            } else {
                adw_preferences_row_set_title(engram_as_adw_preferences_row(lightRow), "Theme")
                gtk_widget_set_visible(lightRow, 1)
                gtk_widget_set_visible(darkRow, 0)
            }
        }
        updateThemeRowVisibility()

        connectNotify(followRow, property: "active") {
            prefs.followSystemTheme = adw_switch_row_get_active(engram_as_adw_switch_row(followRow)) != 0
            updateThemeRowVisibility()
            onUpdatePreferences(prefs)
        }
        connectNotify(lightRow, property: "selected") {
            let idx = Int(adw_combo_row_get_selected(engram_as_adw_combo_row(lightRow)))
            if idx >= 0, idx < lightThemes.count {
                prefs.lightThemeID = lightThemes[idx].id
                onUpdatePreferences(prefs)
            }
        }
        connectNotify(darkRow, property: "selected") {
            let idx = Int(adw_combo_row_get_selected(engram_as_adw_combo_row(darkRow)))
            if idx >= 0, idx < darkThemes.count {
                prefs.darkThemeID = darkThemes[idx].id
                onUpdatePreferences(prefs)
            }
        }

        adw_preferences_group_add(engram_as_adw_preferences_group(themeGroup), followRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(themeGroup), lightRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(themeGroup), darkRow)
        adw_preferences_page_add(engram_as_adw_preferences_page(appearancePage), engram_as_adw_preferences_group(themeGroup))

        let listGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(listGroup), "Note List")

        let densityList = engram_string_list_new_empty()!
        let densities = NoteListDensity.allCases
        for d in densities { gtk_string_list_append(densityList, d.label) }
        let densityRow = adw_combo_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(densityRow), "List Density")
        adw_combo_row_set_model(engram_as_adw_combo_row(densityRow), engram_as_list_model(rawPtr(densityList)))
        if let idx = densities.firstIndex(of: prefs.listDensity) {
            adw_combo_row_set_selected(engram_as_adw_combo_row(densityRow), guint(idx))
        }
        connectNotify(densityRow, property: "selected") {
            let idx = Int(adw_combo_row_get_selected(engram_as_adw_combo_row(densityRow)))
            if idx >= 0, idx < densities.count {
                prefs.listDensity = densities[idx]
                onUpdatePreferences(prefs)
            }
        }
        adw_preferences_group_add(engram_as_adw_preferences_group(listGroup), densityRow)
        adw_preferences_page_add(engram_as_adw_preferences_page(appearancePage), engram_as_adw_preferences_group(listGroup))

        adw_preferences_dialog_add(engram_as_adw_preferences_dialog(dialog), engram_as_adw_preferences_page(appearancePage))

        // ===== PAGE 2: EDITOR =====
        let editorPage = adw_preferences_page_new()!
        adw_preferences_page_set_name(engram_as_adw_preferences_page(editorPage), "editor")
        adw_preferences_page_set_title(engram_as_adw_preferences_page(editorPage), "Editor")
        adw_preferences_page_set_icon_name(engram_as_adw_preferences_page(editorPage), "engram-notes-symbolic")

        let typoGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(typoGroup), "Typography &amp; Markdown")

        let markupList = engram_string_list_new_empty()!
        let markupModes = MarkupDisplayMode.allCases
        for m in markupModes { gtk_string_list_append(markupList, m.label) }
        let markupRow = adw_combo_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(markupRow), "Markdown Syntax")
        adw_action_row_set_subtitle(engram_as_adw_action_row(markupRow), "Hide mode reveals syntax only on the active line")
        adw_combo_row_set_model(engram_as_adw_combo_row(markupRow), engram_as_list_model(rawPtr(markupList)))
        if let idx = markupModes.firstIndex(of: prefs.typography.markupMode) {
            adw_combo_row_set_selected(engram_as_adw_combo_row(markupRow), guint(idx))
        }
        connectNotify(markupRow, property: "selected") {
            let idx = Int(adw_combo_row_get_selected(engram_as_adw_combo_row(markupRow)))
            if idx >= 0, idx < markupModes.count {
                prefs.typography.markupMode = markupModes[idx]
                onUpdatePreferences(prefs)
            }
        }

        let fonts = ["Adwaita Sans", "Inter", "Noto Sans", "Liberation Sans", "Liberation Serif", "JetBrainsMono Nerd Font", "Adwaita Mono"]
        let fontList = engram_string_list_new_empty()!
        for f in fonts { gtk_string_list_append(fontList, f) }
        let fontRow = adw_combo_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(fontRow), "Body Font")
        adw_combo_row_set_model(engram_as_adw_combo_row(fontRow), engram_as_list_model(rawPtr(fontList)))
        if let idx = fonts.firstIndex(of: prefs.typography.bodyFontName) {
            adw_combo_row_set_selected(engram_as_adw_combo_row(fontRow), guint(idx))
        }
        connectNotify(fontRow, property: "selected") {
            let idx = Int(adw_combo_row_get_selected(engram_as_adw_combo_row(fontRow)))
            if idx >= 0, idx < fonts.count {
                prefs.typography.bodyFontName = fonts[idx]
                prefs.typography.headingFontName = fonts[idx]
                onUpdatePreferences(prefs)
            }
        }

        let sizeRow = adw_spin_row_new_with_range(12, 28, 1)!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(sizeRow), "Font Size")
        adw_spin_row_set_value(engram_as_adw_spin_row(sizeRow), prefs.typography.fontSize)
        connectNotify(sizeRow, property: "value") {
            prefs.typography.fontSize = adw_spin_row_get_value(engram_as_adw_spin_row(sizeRow))
            onUpdatePreferences(prefs)
        }

        let lineHeightRow = adw_spin_row_new_with_range(1.2, 2.2, 0.05)!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(lineHeightRow), "Line Spacing")
        adw_spin_row_set_digits(engram_as_adw_spin_row(lineHeightRow), 2)
        adw_spin_row_set_value(engram_as_adw_spin_row(lineHeightRow), prefs.typography.lineHeightMultiple)
        connectNotify(lineHeightRow, property: "value") {
            prefs.typography.lineHeightMultiple = adw_spin_row_get_value(engram_as_adw_spin_row(lineHeightRow))
            onUpdatePreferences(prefs)
        }

        let sortTodosRow = adw_switch_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(sortTodosRow), "Move Completed Tasks to Bottom")
        adw_switch_row_set_active(engram_as_adw_switch_row(sortTodosRow), prefs.typography.autoSortCompletedTodos ? 1 : 0)
        connectNotify(sortTodosRow, property: "active") {
            prefs.typography.autoSortCompletedTodos = adw_switch_row_get_active(engram_as_adw_switch_row(sortTodosRow)) != 0
            onUpdatePreferences(prefs)
        }

        adw_preferences_group_add(engram_as_adw_preferences_group(typoGroup), markupRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(typoGroup), fontRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(typoGroup), sizeRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(typoGroup), lineHeightRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(typoGroup), sortTodosRow)
        adw_preferences_page_add(engram_as_adw_preferences_page(editorPage), engram_as_adw_preferences_group(typoGroup))
        adw_preferences_dialog_add(engram_as_adw_preferences_dialog(dialog), engram_as_adw_preferences_page(editorPage))

        // ===== PAGE 3: SYNC =====
        let syncPage = adw_preferences_page_new()!
        adw_preferences_page_set_name(engram_as_adw_preferences_page(syncPage), "sync")
        adw_preferences_page_set_title(engram_as_adw_preferences_page(syncPage), "Sync")
        adw_preferences_page_set_icon_name(engram_as_adw_preferences_page(syncPage), "engram-sync-symbolic")

        // --- Status Header Group (matches Apple SettingsView) ---
        let statusGroup = adw_preferences_group_new()!
        let syncStatusRow = adw_action_row_new()!
        let syncNowBtn = gtk_button_new_with_label("Sync Now")!
        gtk_widget_set_valign(syncNowBtn, GTK_ALIGN_CENTER)
        gtk_widget_add_css_class(syncNowBtn, "suggested-action")
        connectVoid(syncNowBtn, signal: "clicked") {
            onUpdatePreferences(prefs)
            onSyncNow()
        }
        adw_action_row_add_suffix(engram_as_adw_action_row(syncStatusRow), syncNowBtn)
        adw_preferences_group_add(engram_as_adw_preferences_group(statusGroup), syncStatusRow)
        adw_preferences_page_add(engram_as_adw_preferences_page(syncPage), engram_as_adw_preferences_group(statusGroup))

        // --- Single Mutually-Exclusive Transport Picker ---
        let modeGroup = adw_preferences_group_new()!
        let syncModes = LinuxSyncMode.allCases
        let modeList = engram_string_list_new_empty()!
        for m in syncModes { gtk_string_list_append(modeList, m.label) }
        let modeRow = adw_combo_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(modeRow), "Sync with")
        adw_combo_row_set_model(engram_as_adw_combo_row(modeRow), engram_as_list_model(rawPtr(modeList)))
        if let idx = syncModes.firstIndex(of: prefs.syncMode) {
            adw_combo_row_set_selected(engram_as_adw_combo_row(modeRow), guint(idx))
        }
        adw_preferences_group_add(engram_as_adw_preferences_group(modeGroup), modeRow)

        let bgSyncRow = adw_switch_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(bgSyncRow), "Background Sync")
        adw_action_row_set_subtitle(engram_as_adw_action_row(bgSyncRow), "Keep notes synced even when Engram is closed")
        let hasSystemdTimer = LinuxSecretStore.isSystemdUserAvailable()
        if hasSystemdTimer {
            adw_switch_row_set_active(engram_as_adw_switch_row(bgSyncRow), LinuxSecretStore.isBackgroundSyncTimerEnabled() ? 1 : 0)
            connectNotify(bgSyncRow, property: "active") {
                let enabled = adw_switch_row_get_active(engram_as_adw_switch_row(bgSyncRow)) != 0
                _ = LinuxSecretStore.setBackgroundSyncTimer(enabled: enabled)
            }
            adw_preferences_group_add(engram_as_adw_preferences_group(modeGroup), bgSyncRow)
        }
        adw_preferences_page_add(engram_as_adw_preferences_page(syncPage), engram_as_adw_preferences_group(modeGroup))

        // --- Backend 1: Direct iCloud (CloudKit Web Services) ---
        let icloudGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(icloudGroup), "iCloud")
        adw_preferences_group_set_description(
            engram_as_adw_preferences_group(icloudGroup),
            "Notes, tags, locked notes, and attachments sync privately through your Apple iCloud account."
        )

        let icloudAccountRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(icloudAccountRow), "Apple Account")

        let icloudSignedInInitial = !(prefs.cloudKitWebAuthToken ?? "").isEmpty
        adw_action_row_set_subtitle(
            engram_as_adw_action_row(icloudAccountRow),
            icloudSignedInInitial ? "Signed in to iCloud" : "Not signed in"
        )

        let icloudAuthBtn = gtk_button_new_with_label(icloudSignedInInitial ? "Sign Out" : "Sign in with Apple ID")!
        gtk_widget_set_valign(icloudAuthBtn, GTK_ALIGN_CENTER)
        if !icloudSignedInInitial {
            gtk_widget_add_css_class(icloudAuthBtn, "suggested-action")
        }
        adw_action_row_add_suffix(engram_as_adw_action_row(icloudAccountRow), icloudAuthBtn)

        let hasBuiltInToken = !EngramCoreVersion.defaultCloudKitWebAPIToken.isEmpty
        let apiTokenRow = adw_password_entry_row_new()!
        adw_preferences_row_set_title(
            engram_as_adw_preferences_row(apiTokenRow),
            hasBuiltInToken ? "Custom CloudKit API Token (optional)" : "CloudKit Web API Token"
        )
        if !prefs.cloudKitAPIToken.isEmpty {
            gtk_editable_set_text(engram_as_editable(apiTokenRow), prefs.cloudKitAPIToken)
        }

        let envList = engram_string_list_new_empty()!
        let envs = CloudKitWebEnvironment.allCases
        for env in envs { gtk_string_list_append(envList, env.label) }
        let envRow = adw_combo_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(envRow), "Environment")
        adw_combo_row_set_model(engram_as_adw_combo_row(envRow), engram_as_list_model(rawPtr(envList)))
        if let idx = envs.firstIndex(of: prefs.cloudKitEnvironment) {
            adw_combo_row_set_selected(engram_as_adw_combo_row(envRow), guint(idx))
        }

        let advancedRow = adw_expander_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(advancedRow), "Advanced")
        adw_expander_row_set_subtitle(
            engram_as_adw_expander_row(advancedRow),
            hasBuiltInToken ? "Custom CloudKit container token &amp; environment" : "CloudKit environment"
        )

        adw_preferences_group_add(engram_as_adw_preferences_group(icloudGroup), icloudAccountRow)
        if hasBuiltInToken {
            adw_expander_row_add_row(engram_as_adw_expander_row(advancedRow), apiTokenRow)
        } else {
            adw_preferences_group_add(engram_as_adw_preferences_group(icloudGroup), apiTokenRow)
        }
        adw_expander_row_add_row(engram_as_adw_expander_row(advancedRow), envRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(icloudGroup), advancedRow)
        adw_preferences_page_add(engram_as_adw_preferences_page(syncPage), engram_as_adw_preferences_group(icloudGroup))

        // --- Backend 2: WebDAV (Nextcloud / Self-Hosted + optional E2EE) ---
        let webdavGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(webdavGroup), "WebDAV")
        adw_preferences_group_set_description(
            engram_as_adw_preferences_group(webdavGroup),
            "Syncs with Nextcloud, OwnCloud, Synology, Fastmail, or any WebDAV server. Add a passphrase for end-to-end encryption."
        )

        let davURLRow = adw_entry_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(davURLRow), "Server URL")
        if !prefs.webDAVServerURL.isEmpty {
            gtk_editable_set_text(engram_as_editable(davURLRow), prefs.webDAVServerURL)
        }

        let davUserRow = adw_entry_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(davUserRow), "Username")
        if !prefs.webDAVUsername.isEmpty {
            gtk_editable_set_text(engram_as_editable(davUserRow), prefs.webDAVUsername)
        }

        let davPassRow = adw_password_entry_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(davPassRow), "Password")
        if !prefs.webDAVPassword.isEmpty {
            gtk_editable_set_text(engram_as_editable(davPassRow), prefs.webDAVPassword)
        }

        let davE2EERow = adw_password_entry_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(davE2EERow), "Encryption Passphrase (optional)")
        if !prefs.webDAVEncryptionPassphrase.isEmpty {
            gtk_editable_set_text(engram_as_editable(davE2EERow), prefs.webDAVEncryptionPassphrase)
        }

        let davConnectRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(davConnectRow), "Connection")
        adw_action_row_set_subtitle(
            engram_as_adw_action_row(davConnectRow),
            "Requires HTTPS (except localhost). Set passphrase before connecting to enable E2EE."
        )
        let davConnectBtn = gtk_button_new_with_label(prefs.webDAVConnected ? "Save & Sync" : "Connect & Sync")!
        gtk_widget_set_valign(davConnectBtn, GTK_ALIGN_CENTER)
        gtk_widget_add_css_class(davConnectBtn, "suggested-action")
        adw_action_row_add_suffix(engram_as_adw_action_row(davConnectRow), davConnectBtn)

        adw_preferences_group_add(engram_as_adw_preferences_group(webdavGroup), davURLRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(webdavGroup), davUserRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(webdavGroup), davPassRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(webdavGroup), davE2EERow)
        adw_preferences_group_add(engram_as_adw_preferences_group(webdavGroup), davConnectRow)
        adw_preferences_page_add(engram_as_adw_preferences_page(syncPage), engram_as_adw_preferences_group(webdavGroup))

        // --- Backend 3: Linked Folder (Obsidian / Syncthing / Git) ---
        let linkedFolderGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(linkedFolderGroup), "Linked Folder")
        adw_preferences_group_set_description(
            engram_as_adw_preferences_group(linkedFolderGroup),
            "Mirrors plain Markdown files two-way with a folder on disk (Obsidian, Syncthing, or Git)."
        )

        let vaultRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(vaultRow), "Folder")
        adw_action_row_set_subtitle(engram_as_adw_action_row(vaultRow), prefs.linkedVaultPath ?? "Not selected")

        let vaultBtnBox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_widget_set_valign(vaultBtnBox, GTK_ALIGN_CENTER)
        let chooseVaultBtn = gtk_button_new_with_label("Choose…")!
        let clearVaultBtn = gtk_button_new_from_icon_name("edit-clear-symbolic")!
        gtk_widget_add_css_class(clearVaultBtn, "flat")
        gtk_widget_set_visible(clearVaultBtn, prefs.linkedVaultPath != nil ? 1 : 0)
        gtk_box_append(engram_as_box(vaultBtnBox), chooseVaultBtn)
        gtk_box_append(engram_as_box(vaultBtnBox), clearVaultBtn)
        adw_action_row_add_suffix(engram_as_adw_action_row(vaultRow), vaultBtnBox)
        adw_preferences_group_add(engram_as_adw_preferences_group(linkedFolderGroup), vaultRow)
        adw_preferences_page_add(engram_as_adw_preferences_page(syncPage), engram_as_adw_preferences_group(linkedFolderGroup))

        // --- Backend 4: Folder Sync ---
        let folderSyncGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(folderSyncGroup), "Folder Sync")
        adw_preferences_group_set_description(
            engram_as_adw_preferences_group(folderSyncGroup),
            "Exchanges encrypted-safe snapshots through a shared directory such as Syncthing or Dropbox."
        )

        let folderSyncRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(folderSyncRow), "Folder")
        adw_action_row_set_subtitle(engram_as_adw_action_row(folderSyncRow), prefs.folderSyncPath ?? "Not selected")

        let syncBtnBox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_widget_set_valign(syncBtnBox, GTK_ALIGN_CENTER)
        let chooseSyncBtn = gtk_button_new_with_label("Choose…")!
        let clearSyncBtn = gtk_button_new_from_icon_name("edit-clear-symbolic")!
        gtk_widget_add_css_class(clearSyncBtn, "flat")
        gtk_widget_set_visible(clearSyncBtn, prefs.folderSyncPath != nil ? 1 : 0)
        gtk_box_append(engram_as_box(syncBtnBox), chooseSyncBtn)
        gtk_box_append(engram_as_box(syncBtnBox), clearSyncBtn)
        adw_action_row_add_suffix(engram_as_adw_action_row(folderSyncRow), syncBtnBox)
        adw_preferences_group_add(engram_as_adw_preferences_group(folderSyncGroup), folderSyncRow)
        adw_preferences_page_add(engram_as_adw_preferences_page(syncPage), engram_as_adw_preferences_group(folderSyncGroup))

        func refreshSyncSectionUI() {
            gtk_widget_set_visible(icloudGroup, prefs.syncMode == .icloud ? 1 : 0)
            gtk_widget_set_visible(webdavGroup, prefs.syncMode == .webdav ? 1 : 0)
            gtk_widget_set_visible(linkedFolderGroup, prefs.syncMode == .linkedFolder ? 1 : 0)
            gtk_widget_set_visible(folderSyncGroup, prefs.syncMode == .folderSync ? 1 : 0)
            if hasSystemdTimer {
                gtk_widget_set_visible(bgSyncRow, prefs.syncMode != .none ? 1 : 0)
            }

            let headline: String
            let subtitle: String
            switch prefs.syncMode {
            case .none:
                headline = "Sync is off"
                subtitle = "Notes stay stored locally on this device."
            case .icloud:
                if prefs.hasICloudCredentials {
                    headline = "iCloud Sync is active"
                    subtitle = lastSyncSummary.isEmpty ? "Changes sync automatically with iCloud." : lastSyncSummary
                } else {
                    headline = "iCloud not connected"
                    subtitle = "Sign in with your Apple ID below to start syncing."
                }
            case .webdav:
                if prefs.hasWebDAVURL && prefs.webDAVConnected {
                    headline = "WebDAV Sync is active"
                    let e2ee = !prefs.webDAVEncryptionPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    subtitle = lastSyncSummary.isEmpty
                        ? (e2ee ? "End-to-end encrypted · \(prefs.webDAVServerURL)" : prefs.webDAVServerURL)
                        : lastSyncSummary
                } else if prefs.hasWebDAVURL {
                    headline = "WebDAV ready to connect"
                    subtitle = "Finish entering credentials and optional E2EE passphrase, then click Connect & Sync."
                } else {
                    headline = "Enter a WebDAV server URL"
                    subtitle = "Configure Nextcloud, OwnCloud, Synology, or any HTTPS WebDAV endpoint below."
                }
            case .linkedFolder:
                if let path = prefs.linkedVaultPath, !path.isEmpty {
                    headline = "Linked Folder is active"
                    subtitle = lastSyncSummary.isEmpty ? path : lastSyncSummary
                } else {
                    headline = "Choose a folder to start syncing"
                    subtitle = "Select a plain Markdown folder below."
                }
            case .folderSync:
                if let path = prefs.folderSyncPath, !path.isEmpty {
                    headline = "Folder Sync is active"
                    subtitle = lastSyncSummary.isEmpty ? path : lastSyncSummary
                } else {
                    headline = "Choose a folder to start syncing"
                    subtitle = "Select a shared folder below."
                }
            }

            adw_preferences_row_set_title(engram_as_adw_preferences_row(syncStatusRow), headline)
            adw_action_row_set_subtitle(engram_as_adw_action_row(syncStatusRow), subtitle)
            gtk_widget_set_visible(syncNowBtn, prefs.syncMode != .none ? 1 : 0)
            gtk_widget_set_sensitive(syncNowBtn, prefs.isActiveSyncConfigured ? 1 : 0)
        }
        refreshSyncSectionUI()

        connectNotify(modeRow, property: "selected") {
            let idx = Int(adw_combo_row_get_selected(engram_as_adw_combo_row(modeRow)))
            if idx >= 0, idx < syncModes.count {
                prefs.syncMode = syncModes[idx]
                refreshSyncSectionUI()
                onUpdatePreferences(prefs)
            }
        }

        connectVoid(apiTokenRow, signal: "changed") {
            prefs.cloudKitAPIToken = gtk_editable_get_text(engram_as_editable(apiTokenRow)).map { String(cString: $0) } ?? ""
            refreshSyncSectionUI()
            onUpdatePreferences(prefs)
        }
        connectNotify(envRow, property: "selected") {
            let idx = Int(adw_combo_row_get_selected(engram_as_adw_combo_row(envRow)))
            if idx >= 0, idx < envs.count {
                prefs.cloudKitEnvironment = envs[idx]
                onUpdatePreferences(prefs)
            }
        }

        let authState = ICloudAuthRowState(
            isSignedIn: icloudSignedInInitial,
            accountRow: icloudAccountRow,
            authButton: icloudAuthBtn
        )
        authState.onStatusUpdated = { signedIn in
            if signedIn {
                prefs.cloudKitWebAuthToken = LinuxPreferences.load().cloudKitWebAuthToken
            } else {
                prefs.cloudKitWebAuthToken = nil
            }
            refreshSyncSectionUI()
        }
        connectVoid(dialog, signal: "closed") {
            authState.dialogAlive = false
        }
        connectVoid(icloudAuthBtn, signal: "clicked") {
            if authState.isSignedIn {
                prefs.cloudKitWebAuthToken = nil
                authState.apply(signedIn: false, statusMessage: "Not signed in")
                onSignOutICloud()
            } else {
                prefs.cloudKitAPIToken = gtk_editable_get_text(engram_as_editable(apiTokenRow)).map { String(cString: $0) } ?? ""
                onUpdatePreferences(prefs)
                adw_action_row_set_subtitle(engram_as_adw_action_row(icloudAccountRow), "Connecting…")
                onSignInICloud(prefs) { signedIn, statusMsg in
                    onGTKMain {
                        authState.apply(signedIn: signedIn, statusMessage: statusMsg)
                    }
                }
            }
        }

        connectVoid(davURLRow, signal: "changed") {
            prefs.webDAVServerURL = gtk_editable_get_text(engram_as_editable(davURLRow)).map { String(cString: $0) } ?? ""
            // Pause live sync while editing WebDAV server URL so plaintext cannot upload before passphrase is set
            prefs.webDAVConnected = false
            gtk_button_set_label(engram_as_button(davConnectBtn), "Connect & Sync")
            refreshSyncSectionUI()
        }
        connectVoid(davUserRow, signal: "changed") {
            prefs.webDAVUsername = gtk_editable_get_text(engram_as_editable(davUserRow)).map { String(cString: $0) } ?? ""
        }
        connectVoid(davPassRow, signal: "changed") {
            prefs.webDAVPassword = gtk_editable_get_text(engram_as_editable(davPassRow)).map { String(cString: $0) } ?? ""
        }
        connectVoid(davE2EERow, signal: "changed") {
            prefs.webDAVEncryptionPassphrase = gtk_editable_get_text(engram_as_editable(davE2EERow)).map { String(cString: $0) } ?? ""
            refreshSyncSectionUI()
        }
        connectVoid(davConnectBtn, signal: "clicked") {
            prefs.webDAVServerURL = (gtk_editable_get_text(engram_as_editable(davURLRow)).map { String(cString: $0) } ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            prefs.webDAVUsername = gtk_editable_get_text(engram_as_editable(davUserRow)).map { String(cString: $0) } ?? ""
            prefs.webDAVPassword = gtk_editable_get_text(engram_as_editable(davPassRow)).map { String(cString: $0) } ?? ""
            prefs.webDAVEncryptionPassphrase = gtk_editable_get_text(engram_as_editable(davE2EERow)).map { String(cString: $0) } ?? ""
            guard !prefs.webDAVServerURL.isEmpty else { return }
            prefs.webDAVConnected = true
            gtk_button_set_label(engram_as_button(davConnectBtn), "Save & Sync")
            refreshSyncSectionUI()
            onUpdatePreferences(prefs)
            onSyncNow()
        }

        connectVoid(chooseVaultBtn, signal: "clicked") {
            selectFolderDialog(parent: window, title: "Select Linked Markdown Folder") { path in
                guard let path else { return }
                prefs.linkedVaultPath = path
                adw_action_row_set_subtitle(engram_as_adw_action_row(vaultRow), path)
                gtk_widget_set_visible(clearVaultBtn, 1)
                refreshSyncSectionUI()
                onUpdatePreferences(prefs)
                onSyncNow()
            }
        }
        connectVoid(clearVaultBtn, signal: "clicked") {
            prefs.linkedVaultPath = nil
            adw_action_row_set_subtitle(engram_as_adw_action_row(vaultRow), "Not selected")
            gtk_widget_set_visible(clearVaultBtn, 0)
            refreshSyncSectionUI()
            onUpdatePreferences(prefs)
        }

        connectVoid(chooseSyncBtn, signal: "clicked") {
            selectFolderDialog(parent: window, title: "Select Folder Sync Directory") { path in
                guard let path else { return }
                prefs.folderSyncPath = path
                adw_action_row_set_subtitle(engram_as_adw_action_row(folderSyncRow), path)
                gtk_widget_set_visible(clearSyncBtn, 1)
                refreshSyncSectionUI()
                onUpdatePreferences(prefs)
                onSyncNow()
            }
        }
        connectVoid(clearSyncBtn, signal: "clicked") {
            prefs.folderSyncPath = nil
            adw_action_row_set_subtitle(engram_as_adw_action_row(folderSyncRow), "Not selected")
            gtk_widget_set_visible(clearSyncBtn, 0)
            refreshSyncSectionUI()
            onUpdatePreferences(prefs)
        }

        adw_preferences_dialog_add(engram_as_adw_preferences_dialog(dialog), engram_as_adw_preferences_page(syncPage))

        // ===== PAGE 4: AGENTS & MCP =====
        let agentsPage = adw_preferences_page_new()!
        adw_preferences_page_set_name(engram_as_adw_preferences_page(agentsPage), "agents")
        adw_preferences_page_set_title(engram_as_adw_preferences_page(agentsPage), "Agents")
        adw_preferences_page_set_icon_name(engram_as_adw_preferences_page(agentsPage), "engram-agents-symbolic")

        let mcpGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(mcpGroup), "Model Context Protocol (MCP)")
        adw_preferences_group_set_description(
            engram_as_adw_preferences_group(mcpGroup),
            "Read-only by default. Locked notes are strictly excluded, agent writes automatically save a version-history snapshot, and changes sync while Engram is running."
        )

        let cliPath = MCPClientConfigGenerator.defaultCLIPath()
        let binaryRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(binaryRow), "Server Binary")
        adw_action_row_set_subtitle(engram_as_adw_action_row(binaryRow), escapePango(cliPath))

        let allowWritesRow = adw_switch_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(allowWritesRow), "Allow agents to create &amp; edit notes")
        adw_action_row_set_subtitle(engram_as_adw_action_row(allowWritesRow), "Adds --allow-writes to generated setup snippets")
        adw_switch_row_set_active(engram_as_adw_switch_row(allowWritesRow), 0)

        let onlyTagsRow = adw_entry_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(onlyTagsRow), "Only allow tags (comma-separated, optional)")

        let excludeTagsRow = adw_entry_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(excludeTagsRow), "Exclude tags (comma-separated, optional)")

        let clients = MCPClientKind.allCases
        let clientList = engram_string_list_new_empty()!
        for c in clients { gtk_string_list_append(clientList, c.displayName) }
        let clientRow = adw_combo_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(clientRow), "Agent Client")
        adw_combo_row_set_model(engram_as_adw_combo_row(clientRow), engram_as_list_model(rawPtr(clientList)))
        adw_combo_row_set_selected(engram_as_adw_combo_row(clientRow), 0)

        let copyRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(copyRow), "Setup Configuration")
        let copyBtn = gtk_button_new_with_label("Copy")!
        gtk_widget_set_valign(copyBtn, GTK_ALIGN_CENTER)
        gtk_widget_add_css_class(copyBtn, "suggested-action")
        adw_action_row_add_suffix(engram_as_adw_action_row(copyRow), copyBtn)

        func currentMCPSnippet() -> (MCPClientKind, String) {
            let idx = Int(adw_combo_row_get_selected(engram_as_adw_combo_row(clientRow)))
            let kind = (idx >= 0 && idx < clients.count) ? clients[idx] : .claudeCode
            let allowW = adw_switch_row_get_active(engram_as_adw_switch_row(allowWritesRow)) != 0
            let onlyRaw = gtk_editable_get_text(engram_as_editable(onlyTagsRow)).map { String(cString: $0) } ?? ""
            let exclRaw = gtk_editable_get_text(engram_as_editable(excludeTagsRow)).map { String(cString: $0) } ?? ""
            let opts = MCPClientConfigGenerator.Options(
                cliPath: cliPath,
                allowWrites: allowW,
                onlyTags: onlyRaw.split(separator: ",").map(String.init),
                excludeTags: exclRaw.split(separator: ",").map(String.init)
            )
            return (kind, MCPClientConfigGenerator.snippet(for: kind, options: opts))
        }

        func refreshMCPPreview() {
            let (kind, snippet) = currentMCPSnippet()
            let oneLine = snippet.replacingOccurrences(of: "\n", with: " ")
            let clipped = oneLine.count > 120 ? String(oneLine.prefix(117)) + "…" : oneLine
            adw_action_row_set_subtitle(engram_as_adw_action_row(copyRow), escapePango(clipped))
            let isCmd = (kind == .claudeCode || kind == .codex)
            gtk_button_set_label(engram_as_button(copyBtn), isCmd ? "Copy Command" : "Copy JSON")
        }

        refreshMCPPreview()
        connectNotify(clientRow, property: "selected") { refreshMCPPreview() }
        connectNotify(allowWritesRow, property: "active") { refreshMCPPreview() }
        connectNotify(onlyTagsRow, property: "text") { refreshMCPPreview() }
        connectNotify(excludeTagsRow, property: "text") { refreshMCPPreview() }
        connectVoid(copyBtn, signal: "clicked") {
            let (kind, snippet) = currentMCPSnippet()
            engram_clipboard_set_text(parent, snippet)
            onShowToast("Copied \(kind.displayName) MCP config")
        }

        adw_preferences_group_add(engram_as_adw_preferences_group(mcpGroup), binaryRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(mcpGroup), allowWritesRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(mcpGroup), onlyTagsRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(mcpGroup), excludeTagsRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(mcpGroup), clientRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(mcpGroup), copyRow)
        adw_preferences_page_add(engram_as_adw_preferences_page(agentsPage), engram_as_adw_preferences_group(mcpGroup))

        let activityGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(activityGroup), "Recent Agent Activity")
        let recentEntries = MCPActivityLog.readRecent(in: dataDirectory, limit: 10)
        if recentEntries.isEmpty {
            let emptyRow = adw_action_row_new()!
            adw_preferences_row_set_title(engram_as_adw_preferences_row(emptyRow), "No agent activity recorded yet")
            adw_action_row_set_subtitle(engram_as_adw_action_row(emptyRow), "Connect Claude Code, Codex, Cursor, or Antigravity using the configuration above")
            adw_preferences_group_add(engram_as_adw_preferences_group(activityGroup), emptyRow)
        } else {
            for entry in recentEntries {
                let row = adw_action_row_new()!
                let kindLabel = entry.isWrite ? "Write" : "Read"
                adw_preferences_row_set_title(
                    engram_as_adw_preferences_row(row),
                    escapePango("\(entry.tool) · \(entry.clientName) (\(kindLabel))")
                )
                let subParts = [entry.noteTitle, RelativeDateFormatter.shortRelative(entry.timestampMs)]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                adw_action_row_set_subtitle(engram_as_adw_action_row(row), escapePango(subParts.joined(separator: " · ")))
                adw_preferences_group_add(engram_as_adw_preferences_group(activityGroup), row)
            }
            let clearRow = adw_action_row_new()!
            adw_preferences_row_set_title(engram_as_adw_preferences_row(clearRow), "Clear Activity Log")
            let clearBtn = gtk_button_new_with_label("Clear")!
            gtk_widget_set_valign(clearBtn, GTK_ALIGN_CENTER)
            connectVoid(clearBtn, signal: "clicked") {
                MCPActivityLog.clear(in: dataDirectory)
                onShowToast("Cleared agent activity log")
            }
            adw_action_row_add_suffix(engram_as_adw_action_row(clearRow), clearBtn)
            adw_preferences_group_add(engram_as_adw_preferences_group(activityGroup), clearRow)
        }
        adw_preferences_page_add(engram_as_adw_preferences_page(agentsPage), engram_as_adw_preferences_group(activityGroup))
        adw_preferences_dialog_add(engram_as_adw_preferences_dialog(dialog), engram_as_adw_preferences_page(agentsPage))

        // ===== PAGE 5: SECURITY =====
        let securityPage = adw_preferences_page_new()!
        adw_preferences_page_set_name(engram_as_adw_preferences_page(securityPage), "security")
        adw_preferences_page_set_title(engram_as_adw_preferences_page(securityPage), "Security")
        adw_preferences_page_set_icon_name(engram_as_adw_preferences_page(securityPage), "engram-locked-symbolic")

        let pwGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(pwGroup), "Note Password")
        adw_preferences_group_set_description(
            engram_as_adw_preferences_group(pwGroup),
            hasVault
                ? "Note titles (first line) and #tags stay visible in note lists. If you forget this password, locked notes can't be recovered."
                : "Set a Note Password to encrypt individual notes. Note titles (first line) and #tags remain visible in note lists."
        )

        let currentPwEntry = adw_password_entry_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(currentPwEntry), "Current Note Password")

        let pwEntry = adw_password_entry_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(pwEntry), hasVault ? "New Note Password" : "Note Password")

        let hintEntry = adw_entry_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(hintEntry), "Password Hint (optional)")
        if let vaultHint, !vaultHint.isEmpty {
            gtk_editable_set_text(engram_as_editable(hintEntry), vaultHint)
        }

        let pwActionRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(pwActionRow), hasVault ? "Change Password" : "Enable Note Locking")
        let pwBtnBox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_widget_set_valign(pwBtnBox, GTK_ALIGN_CENTER)
        let savePwBtn = gtk_button_new_with_label(hasVault ? "Update Password" : "Set Password")!
        gtk_widget_add_css_class(savePwBtn, "suggested-action")
        connectVoid(savePwBtn, signal: "clicked") {
            let pw = gtk_editable_get_text(engram_as_editable(pwEntry)).map { String(cString: $0) } ?? ""
            let hint = gtk_editable_get_text(engram_as_editable(hintEntry)).map { String(cString: $0) } ?? ""
            guard !pw.isEmpty else { return }
            if hasVault {
                let currentPw = gtk_editable_get_text(engram_as_editable(currentPwEntry)).map { String(cString: $0) } ?? ""
                guard !currentPw.isEmpty else { return }
                gtk_editable_set_text(engram_as_editable(currentPwEntry), "")
                gtk_editable_set_text(engram_as_editable(pwEntry), "")
                onChangeVaultPassword(currentPw, pw, hint.isEmpty ? nil : hint)
            } else {
                gtk_editable_set_text(engram_as_editable(pwEntry), "")
                onSetupVaultPassword(pw, hint.isEmpty ? nil : hint)
            }
        }
        gtk_box_append(engram_as_box(pwBtnBox), savePwBtn)
        if hasVault {
            let lockAllBtn = gtk_button_new_with_label("Lock Now")!
            connectVoid(lockAllBtn, signal: "clicked") {
                onLockAllNotes()
            }
            gtk_box_append(engram_as_box(pwBtnBox), lockAllBtn)
        }
        adw_action_row_add_suffix(engram_as_adw_action_row(pwActionRow), pwBtnBox)

        let autoLockOptions: [(Int, String)] = [
            (0, "Never"),
            (1, "1 minute"),
            (5, "5 minutes"),
            (15, "15 minutes"),
            (30, "30 minutes"),
            (60, "1 hour"),
        ]
        let autoLockList = engram_string_list_new_empty()!
        for (_, lbl) in autoLockOptions { gtk_string_list_append(autoLockList, lbl) }
        let autoLockRow = adw_combo_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(autoLockRow), "Lock after")
        adw_combo_row_set_model(engram_as_adw_combo_row(autoLockRow), engram_as_list_model(rawPtr(autoLockList)))
        if let idx = autoLockOptions.firstIndex(where: { $0.0 == prefs.autoLockMinutes }) {
            adw_combo_row_set_selected(engram_as_adw_combo_row(autoLockRow), guint(idx))
        }
        gtk_widget_set_sensitive(autoLockRow, hasVault ? 1 : 0)
        connectNotify(autoLockRow, property: "selected") {
            let idx = Int(adw_combo_row_get_selected(engram_as_adw_combo_row(autoLockRow)))
            if idx >= 0, idx < autoLockOptions.count {
                prefs.autoLockMinutes = autoLockOptions[idx].0
                onUpdatePreferences(prefs)
            }
        }

        if hasVault {
            adw_preferences_group_add(engram_as_adw_preferences_group(pwGroup), currentPwEntry)
        }
        adw_preferences_group_add(engram_as_adw_preferences_group(pwGroup), pwEntry)
        adw_preferences_group_add(engram_as_adw_preferences_group(pwGroup), hintEntry)
        adw_preferences_group_add(engram_as_adw_preferences_group(pwGroup), pwActionRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(pwGroup), autoLockRow)
        adw_preferences_page_add(engram_as_adw_preferences_page(securityPage), engram_as_adw_preferences_group(pwGroup))

        let backupGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(backupGroup), "Import &amp; Backup")

        let importRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(importRow), "Import Markdown Folder")
        adw_action_row_set_subtitle(engram_as_adw_action_row(importRow), "Imports .md files and preserves nested folders as tags")
        let importBtn = gtk_button_new_with_label("Import…")!
        gtk_widget_set_valign(importBtn, GTK_ALIGN_CENTER)
        connectVoid(importBtn, signal: "clicked") {
            selectFolderDialog(parent: window, title: "Select Folder to Import") { path in
                if let path { onImportFolder(path) }
            }
        }
        adw_action_row_add_suffix(engram_as_adw_action_row(importRow), importBtn)

        let backupRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(backupRow), "Create Backup Archive")
        adw_action_row_set_subtitle(engram_as_adw_action_row(backupRow), "Saves all notes, attachments, and locked notes to .engrambk")
        let backupBtn = gtk_button_new_with_label("Backup…")!
        gtk_widget_set_valign(backupBtn, GTK_ALIGN_CENTER)
        connectVoid(backupBtn, signal: "clicked") {
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd"
            let name = "Engram-Backup-\(df.string(from: Date())).engrambk"
            saveFileDialog(parent: window, title: "Save Engram Backup", initialName: name) { path in
                if let path { onCreateBackup(path) }
            }
        }
        adw_action_row_add_suffix(engram_as_adw_action_row(backupRow), backupBtn)

        let restoreRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(restoreRow), "Restore Backup")
        adw_action_row_set_subtitle(engram_as_adw_action_row(restoreRow), "Restores from an .engrambk file (saves a safety backup first)")
        let restoreBtn = gtk_button_new_with_label("Restore…")!
        gtk_widget_set_valign(restoreBtn, GTK_ALIGN_CENTER)
        connectVoid(restoreBtn, signal: "clicked") {
            openFileDialog(parent: window, title: "Select .engrambk Backup") { path in
                if let path { onRestoreBackup(path) }
            }
        }
        adw_action_row_add_suffix(engram_as_adw_action_row(restoreRow), restoreBtn)

        adw_preferences_group_add(engram_as_adw_preferences_group(backupGroup), importRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(backupGroup), backupRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(backupGroup), restoreRow)
        adw_preferences_page_add(engram_as_adw_preferences_page(securityPage), engram_as_adw_preferences_group(backupGroup))
        adw_preferences_dialog_add(engram_as_adw_preferences_dialog(dialog), engram_as_adw_preferences_page(securityPage))

        if let initialPage {
            adw_preferences_dialog_set_visible_page_name(engram_as_adw_preferences_dialog(dialog), initialPage)
        }
        adw_dialog_present(dialog, parent)
    }

    private static func escapePango(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: - Apple ID Web Auth Sheet (Direct CloudKit Web Services)

    private final class AuthURICaptureBox {
        var didCapture = false
        let onURL: (String) -> Void
        init(_ onURL: @escaping (String) -> Void) { self.onURL = onURL }
    }

    static func presentAppleIDSignIn(
        parent: UnsafeMutablePointer<GtkWidget>,
        redirectURL: URL,
        onTokenCaptured: @escaping (String) -> Void,
        onCancelled: @escaping () -> Void = {}
    ) {
        guard CloudKitWebSyncAdapter.isTrustedAppleAuthURL(redirectURL) else {
            onCancelled()
            return
        }
        let dialog = adw_dialog_new()!
        adw_dialog_set_title(dialog, "Sign in with Apple ID")
        adw_dialog_set_content_width(dialog, 500)
        adw_dialog_set_content_height(dialog, 640)

        let toolbarView = adw_toolbar_view_new()!
        let headerBar = adw_header_bar_new()!
        adw_toolbar_view_add_top_bar(engram_as_adw_toolbar_view(toolbarView), headerBar)

        let webView = engram_webkit_auth_view_new()!
        gtk_widget_set_hexpand(webView, 1)
        gtk_widget_set_vexpand(webView, 1)
        adw_toolbar_view_set_content(engram_as_adw_toolbar_view(toolbarView), webView)

        let box = AuthURICaptureBox { uriStr in
            guard let url = URL(string: uriStr),
                  let token = CloudKitWebSyncAdapter.extractWebAuthToken(from: url) else {
                return
            }
            _ = adw_dialog_close(dialog)
            onTokenCaptured(token)
        }
        let rawBox = Unmanaged.passRetained(box as AnyObject).toOpaque()
        engram_webkit_connect_auth_callback(
            webView,
            { cUri, ctx in
                guard let cUri, let ctx else { return }
                let b = Unmanaged<AnyObject>.fromOpaque(ctx).takeUnretainedValue() as! AuthURICaptureBox
                guard !b.didCapture else { return }
                let uri = String(cString: cUri)
                if let url = URL(string: uri),
                   CloudKitWebSyncAdapter.extractWebAuthToken(from: url) != nil {
                    b.didCapture = true
                    b.onURL(uri)
                }
            },
            rawBox,
            { ctx in
                guard let ctx else { return }
                Unmanaged<AnyObject>.fromOpaque(ctx).release()
            }
        )

        connectVoid(dialog, signal: "closed") {
            if !box.didCapture {
                onCancelled()
            }
        }

        engram_webkit_load_uri(webView, redirectURL.absoluteString)
        adw_dialog_set_child(dialog, toolbarView)
        adw_dialog_present(dialog, parent)
    }

    // MARK: - Quick Open Modal (Ctrl+O)

    static func presentQuickOpen(
        parent: UnsafeMutablePointer<GtkWidget>,
        notes: [NoteSummary],
        onSelectNote: @escaping (String) -> Void,
        onCreateNoteWithTitle: @escaping (String) -> Void
    ) {
        let dialog = adw_dialog_new()!
        adw_dialog_set_title(dialog, "Quick Open")
        adw_dialog_set_content_width(dialog, 520)
        adw_dialog_set_content_height(dialog, 420)

        let rootBox = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8)!
        engram_widget_set_margins(rootBox, 14, 14, 14, 14)

        let search = gtk_search_entry_new()!
        gtk_search_entry_set_placeholder_text(engram_as_search_entry(search), "Jump to note or type a new title…")
        gtk_box_append(engram_as_box(rootBox), search)

        let scroll = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(engram_as_scrolled_window(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_widget_set_vexpand(scroll, 1)

        let list = gtk_list_box_new()!
        gtk_widget_add_css_class(list, "engram-quickopen-list")
        gtk_list_box_set_selection_mode(engram_as_list_box(list), GTK_SELECTION_SINGLE)
        gtk_scrolled_window_set_child(engram_as_scrolled_window(scroll), list)
        gtk_box_append(engram_as_box(rootBox), scroll)

        var filtered: [NoteSummary] = Array(notes.prefix(30))

        func populate(_ query: String) {
            _ = engram_list_box_remove_all(engram_as_list_box(list))
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty {
                filtered = Array(notes.prefix(30))
            } else {
                filtered = notes.filter { item in
                    item.displayTitle.lowercased().contains(q)
                        || item.tags.contains(where: { $0.lowercased().contains(q) })
                        || item.snippet.lowercased().contains(q)
                }.prefix(30).map { $0 }
            }
            for item in filtered {
                let row = gtk_list_box_row_new()!
                let vbox = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)!
                let t = gtk_label_new(item.displayTitle)!
                gtk_label_set_xalign(engram_as_label(t), 0)
                gtk_label_set_ellipsize(engram_as_label(t), PANGO_ELLIPSIZE_END)
                gtk_widget_add_css_class(t, "engram-card-title")
                gtk_box_append(engram_as_box(vbox), t)

                if !item.tags.isEmpty {
                    let sub = gtk_label_new(item.tags.map { "#\($0)" }.joined(separator: " "))!
                    gtk_label_set_xalign(engram_as_label(sub), 0)
                    gtk_widget_add_css_class(sub, "dim-label")
                    gtk_box_append(engram_as_box(vbox), sub)
                }
                gtk_list_box_row_set_child(engram_as_list_box_row(row), vbox)
                gtk_list_box_append(engram_as_list_box(list), row)
            }
            if let first = gtk_list_box_get_row_at_index(engram_as_list_box(list), 0) {
                gtk_list_box_select_row(engram_as_list_box(list), first)
            }
        }

        populate("")

        connectVoid(search, signal: "search-changed") {
            let q = gtk_editable_get_text(engram_as_editable(search)).map { String(cString: $0) } ?? ""
            populate(q)
        }

        connectVoid(search, signal: "activate") {
            let q = gtk_editable_get_text(engram_as_editable(search)).map { String(cString: $0) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let sel = gtk_list_box_get_selected_row(engram_as_list_box(list)) {
                let idx = Int(gtk_list_box_row_get_index(sel))
                if idx >= 0, idx < filtered.count {
                    let id = filtered[idx].id
                    _ = adw_dialog_close(dialog)
                    onSelectNote(id)
                    return
                }
            }
            if !q.isEmpty {
                _ = adw_dialog_close(dialog)
                onCreateNoteWithTitle(q)
            }
        }

        connectPtr(list, signal: "row-activated") { rowPtr in
            guard let rowPtr else { return }
            let idx = Int(gtk_list_box_row_get_index(engram_as_list_box_row(rowPtr)))
            guard idx >= 0, idx < filtered.count else { return }
            let id = filtered[idx].id
            _ = adw_dialog_close(dialog)
            onSelectNote(id)
        }

        adw_dialog_set_child(dialog, rootBox)
        adw_dialog_present(dialog, parent)
        _ = gtk_widget_grab_focus(search)
    }

    // MARK: - Note Info, Outline & Backlinks Popover

    static func showInfoPopover(
        relativeTo button: UnsafeMutablePointer<GtkWidget>,
        note: Note,
        parsed: ParsedDocument,
        linkedBacklinks: [BacklinkMatch],
        unlinkedMentions: [BacklinkMatch],
        onJumpToHeading: @escaping (Int) -> Void,
        onOpenNote: @escaping (String) -> Void
    ) {
        let pop = gtk_popover_new()!
        gtk_widget_set_parent(pop, button)

        let scroll = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(engram_as_scrolled_window(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_propagate_natural_height(engram_as_scrolled_window(scroll), 1)
        gtk_scrolled_window_set_max_content_height(engram_as_scrolled_window(scroll), 460)
        gtk_widget_set_size_request(scroll, 300, -1)

        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 10)!
        gtk_widget_add_css_class(box, "engram-info-popover")

        // Stats row
        let statsGrid = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 16)!
        gtk_box_set_homogeneous(engram_as_box(statsGrid), 1)
        let stats: [(String, String)] = [
            ("\(parsed.wordCount)", "Words"),
            ("\(parsed.charCount)", "Chars"),
            ("\(max(1, Int(ceil(Double(parsed.wordCount) / 220.0))))m", "Read"),
        ]
        for (val, lbl) in stats {
            let col = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)!
            let v = gtk_label_new(val)!
            gtk_widget_add_css_class(v, "engram-info-stat-val")
            let l = gtk_label_new(lbl)!
            gtk_widget_add_css_class(l, "engram-info-stat-lbl")
            gtk_box_append(engram_as_box(col), v)
            gtk_box_append(engram_as_box(col), l)
            gtk_box_append(engram_as_box(statsGrid), col)
        }
        gtk_box_append(engram_as_box(box), statsGrid)

        let datesLbl = gtk_label_new("Modified \(RelativeDateFormatter.fullDate(note.modifiedAt))\nCreated \(RelativeDateFormatter.fullDate(note.createdAt))")!
        gtk_widget_add_css_class(datesLbl, "dim-label")
        gtk_label_set_xalign(engram_as_label(datesLbl), 0)
        gtk_box_append(engram_as_box(box), datesLbl)

        // Table of Contents
        if !parsed.headings.isEmpty {
            gtk_box_append(engram_as_box(box), gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)!)
            let hdr = gtk_label_new("Table of Contents")!
            gtk_widget_add_css_class(hdr, "heading")
            gtk_label_set_xalign(engram_as_label(hdr), 0)
            gtk_box_append(engram_as_box(box), hdr)

            for h in parsed.headings {
                let btn = gtk_button_new_with_label(h.text)!
                gtk_widget_add_css_class(btn, "flat")
                gtk_widget_set_margin_start(btn, Int32(max(0, (h.level - 1) * 12)))
                if let ch = gtk_button_get_child(engram_as_button(btn)) {
                    gtk_widget_set_halign(ch, GTK_ALIGN_START)
                }
                let lineIdx = h.lineIndex
                connectVoid(btn, signal: "clicked") {
                    gtk_popover_popdown(engram_as_popover(pop))
                    onJumpToHeading(lineIdx)
                }
                gtk_box_append(engram_as_box(box), btn)
            }
        }

        // Backlinks
        if !linkedBacklinks.isEmpty || !unlinkedMentions.isEmpty {
            gtk_box_append(engram_as_box(box), gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)!)
            let hdr = gtk_label_new("Backlinks (\(linkedBacklinks.count))")!
            gtk_widget_add_css_class(hdr, "heading")
            gtk_label_set_xalign(engram_as_label(hdr), 0)
            gtk_box_append(engram_as_box(box), hdr)

            for match in linkedBacklinks + unlinkedMentions.prefix(5) {
                let prefix = match.isExplicitLink ? "↗ " : "○ "
                let btn = gtk_button_new_with_label("\(prefix)\(match.noteTitle)")!
                gtk_widget_add_css_class(btn, "flat")
                if let ch = gtk_button_get_child(engram_as_button(btn)) {
                    gtk_widget_set_halign(ch, GTK_ALIGN_START)
                }
                let targetID = match.noteID
                connectVoid(btn, signal: "clicked") {
                    gtk_popover_popdown(engram_as_popover(pop))
                    onOpenNote(targetID)
                }
                gtk_box_append(engram_as_box(box), btn)
            }
        }

        gtk_scrolled_window_set_child(engram_as_scrolled_window(scroll), box)
        gtk_popover_set_child(engram_as_popover(pop), scroll)
        connectVoid(pop, signal: "closed") {
            gtk_widget_unparent(pop)
        }
        gtk_popover_popup(engram_as_popover(pop))
    }

    // MARK: - Export Format Picker Dialog

    static func presentExportFormatPicker(
        parent: UnsafeMutablePointer<GtkWidget>,
        window: UnsafeMutablePointer<GtkWindow>,
        noteTitle: String,
        onExport: @escaping (ExportFormat, String) -> Void
    ) {
        let dialog = adw_dialog_new()!
        adw_dialog_set_title(dialog, "Export Note")
        adw_dialog_set_content_width(dialog, 360)

        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 6)!
        engram_widget_set_margins(box, 16, 16, 16, 16)

        let hdr = gtk_label_new("Choose Export Format")!
        gtk_widget_add_css_class(hdr, "title-4")
        gtk_label_set_xalign(engram_as_label(hdr), 0)
        gtk_box_append(engram_as_box(box), hdr)

        let formats: [ExportFormat] = [.markdown, .html, .plainText, .rtf, .docx, .epub, .textBundle]
        let safeBase = ExportEngine.sanitizeFilename(noteTitle.isEmpty ? "Untitled" : noteTitle)

        for fmt in formats {
            let btn = gtk_button_new_with_label(fmt.label)!
            gtk_widget_add_css_class(btn, "flat")
            if let ch = gtk_button_get_child(engram_as_button(btn)) {
                gtk_widget_set_halign(ch, GTK_ALIGN_START)
            }
            connectVoid(btn, signal: "clicked") {
                _ = adw_dialog_close(dialog)
                let initial = "\(safeBase).\(fmt.rawValue)"
                saveFileDialog(parent: window, title: "Export as \(fmt.label)", initialName: initial) { path in
                    if let path { onExport(fmt, path) }
                }
            }
            gtk_box_append(engram_as_box(box), btn)
        }

        adw_dialog_set_child(dialog, box)
        adw_dialog_present(dialog, parent)
    }

    // MARK: - Text Prompt & Confirmation Alert Dialogs

    static func presentTextPrompt(
        parent: UnsafeMutablePointer<GtkWidget>,
        title: String,
        body: String,
        initialValue: String,
        confirmLabel: String,
        isPassword: Bool = false,
        onConfirm: @escaping (String) -> Void
    ) {
        let dialog = adw_alert_dialog_new(title, body)!
        let entry: UnsafeMutablePointer<GtkWidget> = isPassword ? gtk_password_entry_new()! : gtk_entry_new()!
        if !initialValue.isEmpty {
            gtk_editable_set_text(engram_as_editable(entry), initialValue)
        }
        adw_alert_dialog_set_extra_child(engram_as_adw_alert_dialog(dialog), entry)
        engram_alert_add_2(engram_as_adw_alert_dialog(dialog), "cancel", "Cancel", "ok", confirmLabel)
        adw_alert_dialog_set_default_response(engram_as_adw_alert_dialog(dialog), "ok")
        adw_alert_dialog_set_response_appearance(engram_as_adw_alert_dialog(dialog), "ok", ADW_RESPONSE_SUGGESTED)

        connectAlertResponse(engram_as_adw_alert_dialog(dialog)) { response in
            guard response == "ok" else { return }
            let text = gtk_editable_get_text(engram_as_editable(entry)).map { String(cString: $0) } ?? ""
            onConfirm(text)
        }
        adw_dialog_present(dialog, parent)
        _ = gtk_widget_grab_focus(entry)
    }

    static func presentConfirm(
        parent: UnsafeMutablePointer<GtkWidget>,
        title: String,
        body: String,
        confirmLabel: String,
        destructive: Bool = true,
        onConfirm: @escaping () -> Void
    ) {
        let dialog = adw_alert_dialog_new(title, body)!
        engram_alert_add_2(engram_as_adw_alert_dialog(dialog), "cancel", "Cancel", "confirm", confirmLabel)
        adw_alert_dialog_set_default_response(engram_as_adw_alert_dialog(dialog), "cancel")
        if destructive {
            adw_alert_dialog_set_response_appearance(engram_as_adw_alert_dialog(dialog), "confirm", ADW_RESPONSE_DESTRUCTIVE)
        }
        connectAlertResponse(engram_as_adw_alert_dialog(dialog)) { response in
            if response == "confirm" {
                onConfirm()
            }
        }
        adw_dialog_present(dialog, parent)
    }
}
