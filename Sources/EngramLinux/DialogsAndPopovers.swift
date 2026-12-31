import Foundation
import CAdwaita
import EngramCore

/// Native Libadwaita Preferences Dialog, Quick Open Palette, Note Info Popover, and Action Dialogs.
enum EngramDialogs {

    // MARK: - Preferences Dialog (AdwPreferencesDialog)

    static func presentPreferences(
        parent: UnsafeMutablePointer<GtkWidget>,
        window: UnsafeMutablePointer<GtkWindow>,
        preferences: LinuxPreferences,
        omarchyThemeName: String?,
        hasVault: Bool,
        vaultHint: String?,
        lastSyncSummary: String,
        onUpdatePreferences: @escaping (LinuxPreferences) -> Void,
        onSyncNow: @escaping () -> Void,
        onSetupVaultPassword: @escaping (String, String?) -> Void,
        onLockAllNotes: @escaping () -> Void,
        onCreateBackup: @escaping (String) -> Void,
        onRestoreBackup: @escaping (String) -> Void,
        onImportFolder: @escaping (String) -> Void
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
        adw_preferences_page_set_title(engram_as_adw_preferences_page(appearancePage), "Appearance")
        adw_preferences_page_set_icon_name(engram_as_adw_preferences_page(appearancePage), "applications-graphics-symbolic")

        let themeGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(themeGroup), "Theme")

        let omarchyAvailable = (omarchyThemeName != nil)
        let omarchyRow = adw_switch_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(omarchyRow), "Follow Omarchy Theme")
        adw_action_row_set_subtitle(
            engram_as_adw_action_row(omarchyRow),
            omarchyThemeName.map { "Live sync with Omarchy (\($0))" } ?? "Not detected"
        )
        adw_switch_row_set_active(engram_as_adw_switch_row(omarchyRow), (omarchyAvailable && prefs.followOmarchyTheme) ? 1 : 0)
        gtk_widget_set_visible(omarchyRow, omarchyAvailable ? 1 : 0)

        let followRow = adw_switch_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(followRow), "Follow System Appearance")
        adw_action_row_set_subtitle(engram_as_adw_action_row(followRow), "Automatically switch between Light and Dark palettes")
        adw_switch_row_set_active(engram_as_adw_switch_row(followRow), prefs.followSystemAppearance ? 1 : 0)

        let lightList = engram_string_list_new_empty()!
        for t in lightThemes { gtk_string_list_append(lightList, t.name) }
        let lightRow = adw_combo_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(lightRow), prefs.followSystemAppearance ? "Light Theme" : "Theme")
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
            let usingOmarchy = omarchyAvailable && prefs.followOmarchyTheme
            gtk_widget_set_visible(followRow, usingOmarchy ? 0 : 1)
            gtk_widget_set_visible(lightRow, usingOmarchy ? 0 : 1)
            gtk_widget_set_visible(darkRow, (!usingOmarchy && prefs.followSystemAppearance) ? 1 : 0)
            adw_preferences_row_set_title(engram_as_adw_preferences_row(lightRow), prefs.followSystemAppearance ? "Light Theme" : "Theme")
        }
        updateThemeRowVisibility()

        connectNotify(omarchyRow, property: "active") {
            prefs.followOmarchyTheme = adw_switch_row_get_active(engram_as_adw_switch_row(omarchyRow)) != 0
            updateThemeRowVisibility()
            onUpdatePreferences(prefs)
        }
        connectNotify(followRow, property: "active") {
            prefs.followSystemAppearance = adw_switch_row_get_active(engram_as_adw_switch_row(followRow)) != 0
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

        adw_preferences_group_add(engram_as_adw_preferences_group(themeGroup), omarchyRow)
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
        adw_preferences_page_set_title(engram_as_adw_preferences_page(editorPage), "Editor")
        adw_preferences_page_set_icon_name(engram_as_adw_preferences_page(editorPage), "document-edit-symbolic")

        let typoGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(typoGroup), "Typography & Markdown")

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

        // ===== PAGE 3: SYNC & FOLDERS =====
        let syncPage = adw_preferences_page_new()!
        adw_preferences_page_set_title(engram_as_adw_preferences_page(syncPage), "Sync")
        adw_preferences_page_set_icon_name(engram_as_adw_preferences_page(syncPage), "emblem-synchronizing-symbolic")

        let syncGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(syncGroup), "Folders & Cross-Device Sync")
        adw_preferences_group_set_description(
            engram_as_adw_preferences_group(syncGroup),
            "Link a plain Markdown vault (Syncthing, Git, or Obsidian) or a Folder Sync directory."
        )

        let vaultRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(vaultRow), "Linked Markdown Folder")
        adw_action_row_set_subtitle(engram_as_adw_action_row(vaultRow), prefs.linkedVaultPath ?? "Not linked")

        let vaultBtnBox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_widget_set_valign(vaultBtnBox, GTK_ALIGN_CENTER)
        let chooseVaultBtn = gtk_button_new_with_label("Choose…")!
        let clearVaultBtn = gtk_button_new_from_icon_name("edit-clear-symbolic")!
        gtk_widget_add_css_class(clearVaultBtn, "flat")
        gtk_widget_set_visible(clearVaultBtn, prefs.linkedVaultPath != nil ? 1 : 0)
        gtk_box_append(engram_as_box(vaultBtnBox), chooseVaultBtn)
        gtk_box_append(engram_as_box(vaultBtnBox), clearVaultBtn)
        adw_action_row_add_suffix(engram_as_adw_action_row(vaultRow), vaultBtnBox)

        connectVoid(chooseVaultBtn, signal: "clicked") {
            selectFolderDialog(parent: window, title: "Select Linked Markdown Folder") { path in
                guard let path else { return }
                prefs.linkedVaultPath = path
                adw_action_row_set_subtitle(engram_as_adw_action_row(vaultRow), path)
                gtk_widget_set_visible(clearVaultBtn, 1)
                onUpdatePreferences(prefs)
                onSyncNow()
            }
        }
        connectVoid(clearVaultBtn, signal: "clicked") {
            prefs.linkedVaultPath = nil
            adw_action_row_set_subtitle(engram_as_adw_action_row(vaultRow), "Not linked")
            gtk_widget_set_visible(clearVaultBtn, 0)
            onUpdatePreferences(prefs)
        }

        let folderSyncRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(folderSyncRow), "Folder Sync Directory")
        adw_action_row_set_subtitle(engram_as_adw_action_row(folderSyncRow), prefs.folderSyncPath ?? "Not configured")

        let syncBtnBox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_widget_set_valign(syncBtnBox, GTK_ALIGN_CENTER)
        let chooseSyncBtn = gtk_button_new_with_label("Choose…")!
        let clearSyncBtn = gtk_button_new_from_icon_name("edit-clear-symbolic")!
        gtk_widget_add_css_class(clearSyncBtn, "flat")
        gtk_widget_set_visible(clearSyncBtn, prefs.folderSyncPath != nil ? 1 : 0)
        gtk_box_append(engram_as_box(syncBtnBox), chooseSyncBtn)
        gtk_box_append(engram_as_box(syncBtnBox), clearSyncBtn)
        adw_action_row_add_suffix(engram_as_adw_action_row(folderSyncRow), syncBtnBox)

        connectVoid(chooseSyncBtn, signal: "clicked") {
            selectFolderDialog(parent: window, title: "Select Folder Sync Directory") { path in
                guard let path else { return }
                prefs.folderSyncPath = path
                adw_action_row_set_subtitle(engram_as_adw_action_row(folderSyncRow), path)
                gtk_widget_set_visible(clearSyncBtn, 1)
                onUpdatePreferences(prefs)
                onSyncNow()
            }
        }
        connectVoid(clearSyncBtn, signal: "clicked") {
            prefs.folderSyncPath = nil
            adw_action_row_set_subtitle(engram_as_adw_action_row(folderSyncRow), "Not configured")
            gtk_widget_set_visible(clearSyncBtn, 0)
            onUpdatePreferences(prefs)
        }

        let syncNowRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(syncNowRow), "Sync Status")
        adw_action_row_set_subtitle(engram_as_adw_action_row(syncNowRow), lastSyncSummary.isEmpty ? "Ready" : lastSyncSummary)
        let syncNowBtn = gtk_button_new_with_label("Sync Now")!
        gtk_widget_set_valign(syncNowBtn, GTK_ALIGN_CENTER)
        gtk_widget_add_css_class(syncNowBtn, "suggested-action")
        connectVoid(syncNowBtn, signal: "clicked") {
            onSyncNow()
        }
        adw_action_row_add_suffix(engram_as_adw_action_row(syncNowRow), syncNowBtn)

        adw_preferences_group_add(engram_as_adw_preferences_group(syncGroup), vaultRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(syncGroup), folderSyncRow)
        adw_preferences_group_add(engram_as_adw_preferences_group(syncGroup), syncNowRow)
        adw_preferences_page_add(engram_as_adw_preferences_page(syncPage), engram_as_adw_preferences_group(syncGroup))
        adw_preferences_dialog_add(engram_as_adw_preferences_dialog(dialog), engram_as_adw_preferences_page(syncPage))

        // ===== PAGE 4: VAULT & BACKUP =====
        let vaultPage = adw_preferences_page_new()!
        adw_preferences_page_set_title(engram_as_adw_preferences_page(vaultPage), "Vault")
        adw_preferences_page_set_icon_name(engram_as_adw_preferences_page(vaultPage), "changes-prevent-symbolic")

        let pwGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(pwGroup), "Note Password")
        adw_preferences_group_set_description(
            engram_as_adw_preferences_group(pwGroup),
            hasVault ? "Locked notes are encrypted with PBKDF2-HMAC-SHA512 + ChaCha20-Poly1305." : "Set a Note Password to encrypt individual notes."
        )

        let pwEntry = adw_password_entry_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(pwEntry), hasVault ? "New Note Password" : "Note Password")

        let hintEntry = adw_entry_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(hintEntry), "Password Hint (optional)")
        if let vaultHint, !vaultHint.isEmpty {
            gtk_editable_set_text(engram_as_editable(hintEntry), vaultHint)
        }

        let pwActionRow = adw_action_row_new()!
        adw_preferences_row_set_title(engram_as_adw_preferences_row(pwActionRow), hasVault ? "Update Password" : "Enable Note Locking")
        let pwBtnBox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_widget_set_valign(pwBtnBox, GTK_ALIGN_CENTER)
        let savePwBtn = gtk_button_new_with_label(hasVault ? "Save Password" : "Set Password")!
        gtk_widget_add_css_class(savePwBtn, "suggested-action")
        connectVoid(savePwBtn, signal: "clicked") {
            let pw = gtk_editable_get_text(engram_as_editable(pwEntry)).map { String(cString: $0) } ?? ""
            let hint = gtk_editable_get_text(engram_as_editable(hintEntry)).map { String(cString: $0) } ?? ""
            guard !pw.isEmpty else { return }
            gtk_editable_set_text(engram_as_editable(pwEntry), "")
            onSetupVaultPassword(pw, hint.isEmpty ? nil : hint)
        }
        gtk_box_append(engram_as_box(pwBtnBox), savePwBtn)
        if hasVault {
            let lockAllBtn = gtk_button_new_with_label("Lock All Now")!
            connectVoid(lockAllBtn, signal: "clicked") {
                onLockAllNotes()
            }
            gtk_box_append(engram_as_box(pwBtnBox), lockAllBtn)
        }
        adw_action_row_add_suffix(engram_as_adw_action_row(pwActionRow), pwBtnBox)

        adw_preferences_group_add(engram_as_adw_preferences_group(pwGroup), pwEntry)
        adw_preferences_group_add(engram_as_adw_preferences_group(pwGroup), hintEntry)
        adw_preferences_group_add(engram_as_adw_preferences_group(pwGroup), pwActionRow)
        adw_preferences_page_add(engram_as_adw_preferences_page(vaultPage), engram_as_adw_preferences_group(pwGroup))

        let backupGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(engram_as_adw_preferences_group(backupGroup), "Import & Backup")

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
        adw_preferences_page_add(engram_as_adw_preferences_page(vaultPage), engram_as_adw_preferences_group(backupGroup))
        adw_preferences_dialog_add(engram_as_adw_preferences_dialog(dialog), engram_as_adw_preferences_page(vaultPage))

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
