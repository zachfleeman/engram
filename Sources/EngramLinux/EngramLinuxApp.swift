import Foundation
import CAdwaita
import EngramCore
import EngramSync

@main
enum EngramLinuxMain {
    static func main() {
        let app = EngramLinuxApplication()
        app.run()
    }
}

/// Top-level native GTK4 / Libadwaita Linux application coordinating EngramEngine,
/// live Markdown editing, 22 themes, Linked Folder / Folder Sync, and Note Encryption.
final class EngramLinuxApplication: @unchecked Sendable {
    private var gtkApp: UnsafeMutablePointer<AdwApplication>!
    private var window: UnsafeMutablePointer<GtkWidget>!
    private var toastOverlay: UnsafeMutablePointer<GtkWidget>!
    private var outerPaned: UnsafeMutablePointer<GtkWidget>!
    private var innerPaned: UnsafeMutablePointer<GtkWidget>!
    private var cssProvider: UnsafeMutablePointer<GtkCssProvider>!

    private var sidebar: SidebarView!
    private var noteList: NoteListView!
    private var editor: MarkdownEditorView!

    private var engine: EngramEngine!
    private var preferences: LinuxPreferences = LinuxPreferences.load()

    // App State
    private var activeSection: LibrarySection = .notes
    private var searchText: String = ""
    private var summaries: [NoteSummary] = []
    private var activeNote: Note? = nil
    private var unlockedKeyring: [String: SymmetricKey] = [:]
    private var unlockedBodies: [String: String] = [:]
    private var hasConfiguredVault: Bool = false
    private var vaultHint: String? = nil
    private var lastSyncSummary: String = ""
    private var isSyncRunning: Bool = false
    private var lastSyncDate: Date = .distantPast
    private var consecutiveSyncErrors: Int = 0
    private var rateLimitUntil: Date = .distantPast
    private var cachedCloudKitAdapter: CloudKitWebSyncAdapter? = nil
    private var cachedCloudKitConfig: CloudKitWebConfig? = nil
    private let syncPollPolicy = AdaptiveSyncPollPolicy()
    private var lastSyncActivityDate: Date = Date()
    private var pendingSyncAfterCurrent: Bool = false
    private var syncPollTimerID: guint = 0
    private var debouncedSyncTimerID: guint = 0
    private var lastInteractionDate: Date = Date()
    private var autoLockTimerID: guint = 0
    private var navHistory: [String] = []
    private var navIndex: Int = -1
    private var isNavigatingHistory = false
    private var systemThemeSnapshot: SystemThemeProvider.Snapshot? = SystemThemeProvider.loadActive()
    private var desktopInterfaceSettings: UnsafeMutablePointer<GSettings>? = nil
    private var appliedTextScale: Double = 1.0
    private var systemThemePollTimerID: guint = 0
    private var lastObservedChangeSeq: Int64 = 0
    private var isExternalChangePollInFlight: Bool = false

    func run() {
        gtkApp = adw_application_new("com.zfleeman.engram", GApplicationFlags(rawValue: 0))

        connectVoid(gtkApp, signal: "activate") { [weak self] in
            self?.onActivate()
        }

        let argc = CommandLine.argc
        let argv = CommandLine.unsafeArgv
        let status = g_application_run(engram_as_g_application(gtkApp), argc, argv)
        g_object_unref(gtkApp)
        exit(status)
    }

    // MARK: - Window Construction

    private func onActivate() {
        if let existing = window {
            gtk_window_present(engram_as_window(existing))
            return
        }

        do {
            let dataDir = EngramEngine.defaultDataDirectory()
            engine = try EngramEngine(dataDirectory: dataDir, origin: "linux-app")
        } catch {
            FileHandle.standardError.write(Data("Failed to open Engram database: \(error.localizedDescription)\n".utf8))
            exit(1)
        }

        window = adw_application_window_new(engram_as_gtk_application(gtkApp))
        gtk_window_set_title(engram_as_window(window), "Engram")
        gtk_window_set_default_size(engram_as_window(window), preferences.windowWidth, preferences.windowHeight)
        gtk_widget_add_css_class(window, "engram-window")

        // Register custom SF-Symbol-inspired monochrome symbolic SVG icons
        EngramIcons.register()

        // App icon lookup if installed in hicolor
        gtk_window_set_icon_name(engram_as_window(window), "engram")

        cssProvider = gtk_css_provider_new()
        if let display = gdk_display_get_default() {
            gtk_style_context_add_provider_for_display(
                display,
                engram_as_style_provider(cssProvider),
                UInt32(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION)
            )
        }

        // Build 3 panes
        sidebar = SidebarView()
        noteList = NoteListView()
        editor = MarkdownEditorView()

        // Nested GtkPaned: [ Sidebar | [ NoteList | Editor ] ]
        innerPaned = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL)
        gtk_paned_set_start_child(engram_as_paned(innerPaned), noteList.root)
        gtk_paned_set_end_child(engram_as_paned(innerPaned), editor.root)
        gtk_paned_set_resize_start_child(engram_as_paned(innerPaned), 0)
        gtk_paned_set_shrink_start_child(engram_as_paned(innerPaned), 0)
        gtk_paned_set_resize_end_child(engram_as_paned(innerPaned), 1)
        gtk_paned_set_shrink_end_child(engram_as_paned(innerPaned), 0)
        gtk_paned_set_position(engram_as_paned(innerPaned), preferences.noteListWidth)

        outerPaned = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL)
        gtk_widget_add_css_class(outerPaned, "engram-outer-paned")
        gtk_paned_set_start_child(engram_as_paned(outerPaned), sidebar.root)
        gtk_paned_set_end_child(engram_as_paned(outerPaned), innerPaned)
        gtk_paned_set_resize_start_child(engram_as_paned(outerPaned), 0)
        gtk_paned_set_shrink_start_child(engram_as_paned(outerPaned), 0)
        gtk_paned_set_resize_end_child(engram_as_paned(outerPaned), 1)
        gtk_paned_set_shrink_end_child(engram_as_paned(outerPaned), 0)
        gtk_paned_set_position(engram_as_paned(outerPaned), preferences.sidebarWidth)

        toastOverlay = adw_toast_overlay_new()
        adw_toast_overlay_set_child(engram_as_adw_toast_overlay(toastOverlay), outerPaned)
        adw_application_window_set_content(engram_as_adw_application_window(window), toastOverlay)

        // Follow system dark/light and Omarchy/GNOME desktop text scaling live
        let styleMgr = adw_style_manager_get_default()!
        connectNotify(styleMgr, property: "dark") { [weak self] in
            self?.applyThemeAndAppearance()
        }
        desktopInterfaceSettings = engram_desktop_interface_settings_new()
        if let gSettings = desktopInterfaceSettings {
            connectSettingsChanged(gSettings, key: "text-scaling-factor") { [weak self] in
                self?.applyThemeAndAppearance()
            }
        }
        if let gtkSettings = gtk_settings_get_default() {
            connectNotify(gtkSettings, property: "gtk-xft-dpi") { [weak self] in
                self?.applyThemeAndAppearance()
            }
        }

        // Persist window/pane geometry on close; MUST return FALSE so GTK4/Wayland/Hyprland closes the window
        connectBool(window, signal: "close-request") { [weak self] in
            self?.editor.flushPendingSave()
            self?.persistGeometry()
            self?.cancelTimers()
            return false
        }

        // Pull latest changes immediately when returning focus to the window (matching macOS/iOS)
        connectNotify(window, property: "is-active") { [weak self] in
            guard let self else { return }
            if gtk_window_is_active(engram_as_window(self.window)) != 0 {
                // Enforce auto-lock BEFORE updating lastInteractionDate so waking from sleep/idle seals notes immediately
                self.enforceAutoLockIfExpired()
                let now = Date()
                self.lastInteractionDate = now
                self.lastSyncActivityDate = now
                if self.preferences.isActiveSyncConfigured,
                   !self.isSyncRunning,
                   now >= self.rateLimitUntil,
                   now.timeIntervalSince(self.lastSyncDate) >= 2 {
                    self.runSyncNow(showToast: false)
                }
            }
            self.rescheduleBackgroundSync()
        }

        wireCallbacks()
        registerActionsAndShortcuts()
        applyThemeAndAppearance()
        startSystemThemeWatcher()
        scheduleNextBackgroundSync()
        scheduleNextAutoLockCheck()
        applyLayoutMode(preferences.layoutMode)
        noteList.configure(
            density: preferences.listDensity,
            sortOrder: preferences.sortOrder,
            showTags: preferences.showTagsInList
        )

        gtk_window_present(engram_as_window(window))
        bootstrapData()
    }

    // MARK: - Appearance & Layout

    private func systemIsDark() -> Bool {
        let styleMgr = adw_style_manager_get_default()!
        return adw_style_manager_get_dark(styleMgr) != 0
    }

    private func activeTheme() -> EngramTheme {
        preferences.resolvedTheme(systemIsDark: systemIsDark(), externalSystemTheme: systemThemeSnapshot?.theme)
    }

    private func startSystemThemeWatcher() {
        scheduleNextSystemThemeCheck()
    }

    private func scheduleNextSystemThemeCheck() {
        systemThemePollTimerID = scheduleGTKTimeout(ms: 1500) { [weak self] in
            guard let self else { return }
            self.systemThemePollTimerID = 0
            let fp = SystemThemeProvider.currentFingerprint()
            let scale = self.currentDesktopTextScale()
            let themeChanged = fp != self.systemThemeSnapshot?.fingerprint
            let scaleChanged = abs(scale - self.appliedTextScale) > 0.005
            if themeChanged {
                self.systemThemeSnapshot = SystemThemeProvider.loadActive()
            }
            if (themeChanged && self.preferences.followSystemTheme) || scaleChanged {
                self.applyThemeAndAppearance()
            }
            self.pollExternalChangesIfNeeded()
            self.scheduleNextSystemThemeCheck()
        }
    }

    private func pollExternalChangesIfNeeded() {
        guard !isExternalChangePollInFlight, let eng = engine else { return }
        let sinceSeq = lastObservedChangeSeq
        isExternalChangePollInFlight = true
        Task {
            do {
                if sinceSeq == 0 {
                    let latest = try await eng.reader.latestChangeSeq()
                    onGTKMain { [weak self = self] in
                        self?.lastObservedChangeSeq = latest
                        self?.isExternalChangePollInFlight = false
                    }
                    return
                }
                let changes = try await eng.reader.fetchExternalChanges(
                    afterSeq: sinceSeq,
                    excludingOrigin: "linux-app"
                )
                let nextSeq = changes.map(\.seq).max() ?? sinceSeq
                let changedNoteIDs = Set(changes.filter { $0.entity == "note" }.map(\.entityID))
                let hadChanges = !changes.isEmpty
                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    self.lastObservedChangeSeq = nextSeq
                    self.isExternalChangePollInFlight = false
                    guard hadChanges else { return }
                    let activeID = self.activeNote?.id
                    self.refreshLibrary(selectNoteID: activeID)
                    if let activeID, changedNoteIDs.contains(activeID) {
                        self.openNote(id: activeID, focusEditor: false)
                    }
                    if self.preferences.isActiveSyncConfigured {
                        self.scheduleDebouncedSync()
                    }
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.isExternalChangePollInFlight = false
                }
            }
        }
    }

    private func currentDesktopTextScale() -> Double {
        let raw = engram_desktop_text_scale_factor(desktopInterfaceSettings)
        return min(max(raw, 0.65), 2.5)
    }

    private func syncTransportKind(for mode: LinuxSyncMode) -> AdaptiveSyncTransportKind {
        switch mode {
        case .icloud: return .icloud
        case .webdav: return .webdav
        case .linkedFolder: return .linkedFolder
        case .folderSync: return .folderSync
        case .none: return .none
        }
    }

    private func nextSyncPollIntervalMs() -> UInt32 {
        let isFocused = (window != nil) && (gtk_window_is_active(engram_as_window(window)) != 0)
        let secondsSinceActivity = Date().timeIntervalSince(lastSyncActivityDate)
        return syncPollPolicy.nextIntervalMs(
            mode: syncTransportKind(for: preferences.syncMode),
            isFocused: isFocused,
            secondsSinceActivity: secondsSinceActivity,
            consecutiveErrors: consecutiveSyncErrors
        )
    }

    private func rescheduleBackgroundSync() {
        if syncPollTimerID != 0 {
            g_source_remove(syncPollTimerID)
            syncPollTimerID = 0
        }
        scheduleNextBackgroundSync()
    }

    private func scheduleNextBackgroundSync() {
        let interval = nextSyncPollIntervalMs()
        syncPollTimerID = scheduleGTKTimeout(ms: interval) { [weak self] in
            guard let self else { return }
            self.syncPollTimerID = 0
            if self.preferences.isActiveSyncConfigured && !self.isSyncRunning && Date() >= self.rateLimitUntil {
                self.runSyncNow(showToast: false)
            }
            self.scheduleNextBackgroundSync()
        }
    }

    private func enforceAutoLockIfExpired() {
        let mins = preferences.autoLockMinutes
        if mins > 0 && !unlockedKeyring.isEmpty && Date().timeIntervalSince(lastInteractionDate) >= Double(mins * 60) {
            unlockedKeyring.removeAll()
            unlockedBodies.removeAll()
            if let cur = activeNote, cur.locked {
                editor.showLockedState(noteID: cur.id, hint: vaultHint)
            }
        }
    }

    private func scheduleNextAutoLockCheck() {
        autoLockTimerID = scheduleGTKTimeout(ms: 30_000) { [weak self] in
            guard let self else { return }
            self.autoLockTimerID = 0
            self.enforceAutoLockIfExpired()
            self.scheduleNextAutoLockCheck()
        }
    }

    private func scheduleDebouncedSync() {
        let now = Date()
        lastInteractionDate = now
        lastSyncActivityDate = now
        guard preferences.isActiveSyncConfigured else { return }
        if debouncedSyncTimerID != 0 {
            g_source_remove(debouncedSyncTimerID)
            debouncedSyncTimerID = 0
        }
        // Push edits quickly (~0.5s) so Apple immediately fires native APNs pushes to iPhone/Mac
        let delayMs: UInt32 = (preferences.syncMode == .icloud) ? 500 : 1_500
        debouncedSyncTimerID = scheduleGTKTimeout(ms: delayMs) { [weak self] in
            guard let self else { return }
            self.debouncedSyncTimerID = 0
            guard self.preferences.isActiveSyncConfigured && Date() >= self.rateLimitUntil else { return }
            if self.isSyncRunning {
                self.pendingSyncAfterCurrent = true
            } else {
                self.runSyncNow(showToast: false)
            }
        }
    }

    private func applyThemeAndAppearance() {
        let styleMgr = adw_style_manager_get_default()!
        let theme = activeTheme()
        let textScale = currentDesktopTextScale()
        appliedTextScale = textScale
        if preferences.followSystemTheme && systemThemeSnapshot == nil {
            adw_style_manager_set_color_scheme(styleMgr, ADW_COLOR_SCHEME_DEFAULT)
        } else {
            adw_style_manager_set_color_scheme(styleMgr, theme.isDark ? ADW_COLOR_SCHEME_FORCE_DARK : ADW_COLOR_SCHEME_FORCE_LIGHT)
        }

        let css = ThemeCSS.generate(theme: theme, typography: preferences.typography, textScale: textScale)
        engram_css_load_string(cssProvider, css)
        editor.applyTheme(theme, typography: preferences.typography, textScale: textScale)
    }

    private func applyLayoutMode(_ mode: EditorLayoutMode) {
        preferences.layoutMode = mode
        switch mode {
        case .allPanes:
            gtk_widget_set_visible(sidebar.root, 1)
            gtk_widget_set_visible(noteList.root, 1)
        case .listAndEditor:
            gtk_widget_set_visible(sidebar.root, 0)
            gtk_widget_set_visible(noteList.root, 1)
        case .editorOnly:
            gtk_widget_set_visible(sidebar.root, 0)
            gtk_widget_set_visible(noteList.root, 0)
        }
        preferences.save()
    }

    private func cycleLayoutMode() {
        let next: EditorLayoutMode
        switch preferences.layoutMode {
        case .allPanes: next = .listAndEditor
        case .listAndEditor: next = .editorOnly
        case .editorOnly: next = .allPanes
        }
        applyLayoutMode(next)
    }

    private func cancelTimers() {
        if syncPollTimerID != 0 { g_source_remove(syncPollTimerID); syncPollTimerID = 0 }
        if debouncedSyncTimerID != 0 { g_source_remove(debouncedSyncTimerID); debouncedSyncTimerID = 0 }
        if autoLockTimerID != 0 { g_source_remove(autoLockTimerID); autoLockTimerID = 0 }
        if systemThemePollTimerID != 0 { g_source_remove(systemThemePollTimerID); systemThemePollTimerID = 0 }
        if let gSettings = desktopInterfaceSettings {
            g_object_unref(gSettings)
            desktopInterfaceSettings = nil
        }
    }

    private func persistGeometry() {
        var w: Int32 = 0
        var h: Int32 = 0
        gtk_window_get_default_size(engram_as_window(window), &w, &h)
        if w > 400 && h > 300 {
            preferences.windowWidth = w
            preferences.windowHeight = h
        }
        let sPos = gtk_paned_get_position(engram_as_paned(outerPaned))
        let lPos = gtk_paned_get_position(engram_as_paned(innerPaned))
        if sPos >= 160 { preferences.sidebarWidth = sPos }
        if lPos >= 200 { preferences.noteListWidth = lPos }
        preferences.lastNoteID = activeNote?.id
        preferences.save()
    }

    // MARK: - Keyboard Accelerators

    private func registerActionsAndShortcuts() {
        func addAction(_ name: String, accel1: String, accel2: String? = nil, _ handler: @escaping () -> Void) {
            let act = g_simple_action_new(name, nil)!
            connectAction(act, handler)
            g_action_map_add_action(engram_as_action_map(gtkApp), engram_as_action(rawPtr(act)))
            if let accel2 {
                engram_set_app_accels_2(engram_as_gtk_application(gtkApp), "app.\(name)", accel1, accel2)
            } else {
                engram_set_app_accels_1(engram_as_gtk_application(gtkApp), "app.\(name)", accel1)
            }
            g_object_unref(rawPtr(act))
        }

        addAction("new-note", accel1: "<Ctrl>n") { [weak self] in self?.createNewNote() }
        addAction("quick-open", accel1: "<Ctrl>o", accel2: "<Ctrl>p") { [weak self] in self?.openQuickOpen() }
        addAction("focus-search", accel1: "<Ctrl>f") { [weak self] in
            if self?.preferences.layoutMode == .editorOnly {
                self?.applyLayoutMode(.listAndEditor)
            }
            self?.noteList.focusSearch()
        }
        addAction("preferences", accel1: "<Ctrl>comma") { [weak self] in self?.openPreferences() }
        addAction("preferences-sync", accel1: "<Ctrl><Shift>comma") { [weak self] in self?.openPreferences(initialPage: "sync") }
        addAction("layout-1", accel1: "<Ctrl>1") { [weak self] in self?.applyLayoutMode(.editorOnly) }
        addAction("layout-2", accel1: "<Ctrl>2") { [weak self] in self?.applyLayoutMode(.listAndEditor) }
        addAction("layout-3", accel1: "<Ctrl>3") { [weak self] in self?.applyLayoutMode(.allPanes) }
        addAction("note-info", accel1: "<Ctrl><Shift>i") { [weak self] in
            guard let self else { return }
            self.showNoteInfo(anchor: self.editor.infoButton)
        }
        addAction("sync-now", accel1: "<Ctrl><Shift>r") { [weak self] in self?.runSyncNow(showToast: true) }
        addAction("quit", accel1: "<Ctrl>q") { [weak self] in
            self?.editor.flushPendingSave()
            self?.persistGeometry()
            g_application_quit(engram_as_g_application(self?.gtkApp))
        }
    }

    // MARK: - Component Callbacks

    private func wireCallbacks() {
        sidebar.onSelectSection = { [weak self] section in
            guard let self else { return }
            self.editor.flushPendingSave()
            self.activeSection = section
            self.refreshLibrary(selectNoteID: nil)
        }
        sidebar.onOpenSettings = { [weak self] in self?.openPreferences() }
        sidebar.onSyncNow = { [weak self] in self?.runSyncNow(showToast: true) }
        sidebar.onTagAction = { [weak self] action, tagPath in
            self?.handleTagAction(action, tagPath: tagPath)
        }

        noteList.onSelectNote = { [weak self] noteID in
            guard let self else { return }
            self.editor.flushPendingSave()
            self.openNote(id: noteID, focusEditor: false)
        }
        noteList.onNewNote = { [weak self] in self?.createNewNote() }
        noteList.onSearchChanged = { [weak self] text in
            guard let self else { return }
            self.searchText = text
            self.refreshLibrary(selectNoteID: self.activeNote?.id)
        }
        noteList.onSortOrderChanged = { [weak self] order in
            guard let self else { return }
            self.preferences.sortOrder = order
            self.preferences.save()
            self.refreshLibrary(selectNoteID: self.activeNote?.id)
        }
        noteList.onDensityChanged = { [weak self] density in
            guard let self else { return }
            self.preferences.listDensity = density
            self.preferences.save()
            self.refreshSidebarAndListKeepingEditor()
        }
        noteList.onToggleShowTags = { [weak self] show in
            guard let self else { return }
            self.preferences.showTagsInList = show
            self.preferences.save()
            self.refreshSidebarAndListKeepingEditor()
        }
        noteList.onEmptyTrash = { [weak self] in self?.confirmEmptyTrash() }
        noteList.onNoteContextAction = { [weak self] action, noteID in
            self?.handleNoteAction(action, noteID: noteID)
        }

        editor.onBodyChanged = { [weak self] noteID, newBody in
            self?.saveNoteBody(id: noteID, body: newBody)
        }
        editor.onWikiLinkActivated = { [weak self] targetTitle, _ in
            self?.openOrCreateWikiLink(title: targetTitle)
        }
        editor.onTagClicked = { [weak self] tagPath in
            guard let self else { return }
            self.editor.flushPendingSave()
            self.activeSection = .tag(tagPath)
            self.refreshLibrary(selectNoteID: nil)
        }
        editor.onNewNoteRequested = { [weak self] in self?.createNewNote() }
        editor.onUnlockNoteRequested = { [weak self] noteID, password in
            self?.unlockVaultAndOpen(noteID: noteID, password: password)
        }
        editor.onCycleLayoutRequested = { [weak self] in self?.cycleLayoutMode() }
        editor.onNavigateHistory = { [weak self] delta in
            self?.navigateHistory(delta: delta)
        }
        editor.onShowInfoRequested = { [weak self] anchor in
            self?.showNoteInfo(anchor: anchor)
        }
        editor.onMoreAction = { [weak self] action in
            if let id = self?.activeNote?.id {
                self?.handleNoteAction(action, noteID: id)
            }
        }
    }

    // MARK: - Data Bootstrap & Refresh

    private func bootstrapData() {
        let eng = engine!
        let savedLastID = preferences.lastNoteID
        Task {
            do {
                let keys = try await eng.reader.listVaultKeys()
                let counts = try await eng.reader.sectionCounts()
                var initialNoteID = savedLastID

                if counts.notes == 0 && counts.archive == 0 && counts.trash == 0 {
                    let seed = try await self.seedWelcomeNotes(engine: eng)
                    initialNoteID = seed.id
                }
                let finalInitialNoteID = initialNoteID

                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    self.hasConfiguredVault = !keys.isEmpty
                    self.vaultHint = keys.first(where: { $0.isActive })?.hint ?? keys.first?.hint
                    self.refreshLibrary(selectNoteID: finalInitialNoteID)
                    if self.preferences.isActiveSyncConfigured {
                        self.runSyncNow(showToast: false)
                    }
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.showToast("Database error: \(error.localizedDescription)")
                }
            }
        }
    }

    private func seedWelcomeNotes(engine: EngramEngine) async throws -> Note {
        let welcomeBody = """
        # Welcome to Engram

        A quiet, local-first Markdown notebook with live interactive formatting, nested tags, encrypted notes, and plain-text folder sync.

        ## Highlights

        - **Hide Markdown** keeps notes clean and reveals syntax only on the line you're editing.
        - **Interactive tasks**: click any circle below or press `Ctrl+T`.
        - **Wiki-links**: click [[Keyboard Shortcuts]] to jump between notes, or type `[[` to autocomplete.
        - **Nested tags**: click #getting-started or #guides/welcome to filter your library.

        ## Tasks

        - [x] Install Engram on Linux
        - [ ] Click a checkbox or hover any heading to fold a section
        - [ ] Press `Ctrl+O` to jump between notes with Quick Open
        - [ ] Link a Syncthing, Git, or Obsidian folder in Preferences (`Ctrl+,`)

        > [!TIP] Interactive Formatting
        > Try ==yellow highlights==, =={blue}blue notes==, =={green}green accents==, *italics*, **bold**, ~underline~, and `inline code`.

        | Shortcut | Action |
        | --- | --- |
        | `Ctrl+N` | New Note |
        | `Ctrl+O` | Quick Open |
        | `Ctrl+Shift+I` | Outline & Backlinks |

        ```swift
        struct Engram {
            let localFirst = true
            let themes = 22
        }
        ```

        #getting-started #guides/welcome
        """

        let shortcutsBody = """
        # Keyboard Shortcuts

        ## Navigation
        - `Ctrl+N` — New note
        - `Ctrl+O` or `Ctrl+P` — Quick Open
        - `Ctrl+F` — Search notes (`@todo`, `@untagged`, `#tag`, `-exclude`)
        - `Ctrl+1` / `Ctrl+2` / `Ctrl+3` — Switch pane layout
        - `Ctrl+Shift+I` — Note info, outline & backlinks
        - `Ctrl+Shift+R` — Sync linked folder now
        - `Ctrl+,` — Preferences

        ## Editor
        - `Ctrl+B` — **Bold**
        - `Ctrl+I` — *Italic*
        - `Ctrl+U` — ~Underline~
        - `Ctrl+Shift+M` — ==Highlight==
        - `Ctrl+Shift+L` — ~~Strikethrough~~
        - `Ctrl+E` — `Inline code`
        - `Ctrl+T` — Toggle task checkbox
        - `Ctrl+K` — Insert Markdown link
        - `Alt+Up` / `Alt+Down` — Move line up or down

        Back to [[Welcome to Engram]].

        #getting-started #guides/shortcuts
        """

        _ = try await engine.writer.createNote(id: "00000000-0000-4000-8000-000000000002", body: shortcutsBody)
        return try await engine.writer.createNote(id: "00000000-0000-4000-8000-000000000001", body: welcomeBody, pinned: true)
    }

    private func refreshLibrary(selectNoteID preferredID: String?, focusEditor: Bool = false) {
        let eng = engine!
        let section = activeSection
        let queryText = searchText
        let sortOrder = preferences.sortOrder
        let currentActiveID = activeNote?.id

        Task {
            do {
                let parsedQuery = queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? nil
                    : SearchQuery.parse(queryText)
                let counts = try await eng.reader.sectionCounts()
                let tagTree = try await eng.reader.fetchTagTree()
                let allTitles = (try? await eng.reader.listAllNoteTitles().map(\.title)) ?? []
                let allTags = (try? await eng.reader.listTags().map(\.path)) ?? []
                let list = try await eng.reader.listNotes(
                    section: section,
                    searchQuery: parsedQuery,
                    workspaceTag: nil,
                    sortOrder: sortOrder
                )

                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    self.summaries = list
                    self.editor.updateCompletions(titles: allTitles, tags: allTags)
                    self.sidebar.reload(counts: counts, tagTree: tagTree, selected: section)
                    self.noteList.setHeader(section: section, count: list.count)

                    let targetID: String?
                    if let pref = preferredID, list.contains(where: { $0.id == pref }) {
                        targetID = pref
                    } else if let cur = currentActiveID, list.contains(where: { $0.id == cur }) {
                        targetID = cur
                    } else {
                        targetID = list.first?.id
                    }

                    self.noteList.reload(summaries: list, selectedID: targetID, inTrash: section == .trash)

                    if let targetID {
                        if targetID != self.activeNote?.id || focusEditor {
                            self.openNote(id: targetID, focusEditor: focusEditor)
                        }
                    } else {
                        self.activeNote = nil
                        self.editor.showEmptyState()
                    }
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.showToast("Load error: \(error.localizedDescription)")
                }
            }
        }
    }

    private func navigateHistory(delta: Int) {
        let nextIdx = navIndex + delta
        guard nextIdx >= 0, nextIdx < navHistory.count else { return }
        navIndex = nextIdx
        isNavigatingHistory = true
        let targetID = navHistory[nextIdx]
        editor.setHistoryAvailability(canGoBack: navIndex > 0, canGoForward: navIndex + 1 < navHistory.count)
        openNote(id: targetID, focusEditor: false)
        isNavigatingHistory = false
    }

    private func recordHistory(_ noteID: String) {
        guard !isNavigatingHistory else { return }
        if navIndex >= 0 && navIndex < navHistory.count && navHistory[navIndex] == noteID {
            return
        }
        if navIndex + 1 < navHistory.count {
            navHistory.removeSubrange((navIndex + 1)..<navHistory.count)
        }
        navHistory.append(noteID)
        if navHistory.count > 50 { navHistory.removeFirst() }
        navIndex = navHistory.count - 1
        editor.setHistoryAvailability(canGoBack: navIndex > 0, canGoForward: navIndex + 1 < navHistory.count)
    }

    private func openNote(id: String, focusEditor: Bool) {
        let eng = engine!
        Task {
            do {
                guard let note = try await eng.reader.fetchNote(id: id) else { return }
                // Resolve inline image attachments as data URIs for live editor rendering
                var imageMap: [String: String] = [:]
                if !note.locked {
                    let attachments = (try? await eng.reader.listAttachments(noteID: note.id)) ?? []
                    for att in attachments where att.kind == .image || att.kind == .gif {
                        if let raw = try? eng.blobStore.read(hash: att.blobHash), raw.count <= 8_000_000 {
                            let mime = att.mimeType.isEmpty ? "image/png" : att.mimeType
                            imageMap[att.filename] = "data:\(mime);base64,\(raw.base64EncodedString())"
                        }
                    }
                }
                let frozenImages = imageMap
                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    self.activeNote = note
                    self.recordHistory(note.id)
                    if note.locked {
                        if let cached = self.unlockedBodies[note.id] {
                            self.editor.loadNote(id: note.id, body: cached, pinned: note.pinned, readOnly: note.readOnly, images: frozenImages, focusEditor: focusEditor)
                        } else if !self.unlockedKeyring.isEmpty, let cipher = note.cipher {
                            if let plain = self.decryptNoteBody(cipher: cipher) {
                                self.unlockedBodies[note.id] = plain
                                self.editor.loadNote(id: note.id, body: plain, pinned: note.pinned, readOnly: note.readOnly, images: frozenImages, focusEditor: focusEditor)
                            } else {
                                self.editor.showLockedState(noteID: note.id, hint: self.vaultHint)
                            }
                        } else {
                            self.editor.showLockedState(noteID: note.id, hint: self.vaultHint)
                        }
                    } else {
                        self.editor.loadNote(id: note.id, body: note.body, pinned: note.pinned, readOnly: note.readOnly, images: frozenImages, focusEditor: focusEditor)
                    }
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.showToast("Could not open note: \(error.localizedDescription)")
                }
            }
        }
    }

    private func createNewNote(initialTitle: String? = nil) {
        editor.flushPendingSave()
        let eng = engine!
        let tagToApply: String?
        if case let .tag(path) = activeSection {
            tagToApply = path
        } else {
            tagToApply = nil
        }
        let body = initialTitle.map { "# \($0)\n\n" } ?? "# "

        Task {
            do {
                let note = try await eng.createNote(body: body, initialTag: tagToApply)
                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    if self.activeSection == .archive || self.activeSection == .trash {
                        self.activeSection = .notes
                    }
                    self.refreshLibrary(selectNoteID: note.id, focusEditor: true)
                    self.scheduleDebouncedSync()
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.showToast("Could not create note: \(error.localizedDescription)")
                }
            }
        }
    }

    private func saveNoteBody(id: String, body: String) {
        let eng = engine!
        let isLocked = activeNote?.id == id && (activeNote?.locked ?? false)
        let keyring = unlockedKeyring

        // Never cache plaintext into unlockedBodies or attempt writes when locked without an active key
        if isLocked && keyring.isEmpty {
            return
        }

        Task {
            do {
                if isLocked {
                    let updated = try await eng.writer.updateLockedNoteBody(id: id, newBody: body, keyring: keyring)
                    onGTKMain { [weak self = self] in
                        guard let self else { return }
                        if !self.unlockedKeyring.isEmpty {
                            self.unlockedBodies[id] = body
                        }
                        if self.activeNote?.id == id { self.activeNote = updated }
                        self.refreshSidebarAndListKeepingEditor()
                        self.scheduleDebouncedSync()
                    }
                } else {
                    if let res = try await eng.updateNoteBody(id: id, body: body) {
                        onGTKMain { [weak self = self] in
                            guard let self else { return }
                            if self.activeNote?.id == id { self.activeNote = res.note }
                            self.refreshSidebarAndListKeepingEditor()
                            self.scheduleDebouncedSync()
                        }
                    }
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.showToast("Save failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func refreshSidebarAndListKeepingEditor() {
        let eng = engine!
        let section = activeSection
        let queryText = searchText
        let sortOrder = preferences.sortOrder
        let currentID = activeNote?.id

        Task {
            do {
                let parsedQuery = queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? nil
                    : SearchQuery.parse(queryText)
                let counts = try await eng.reader.sectionCounts()
                let tagTree = try await eng.reader.fetchTagTree()
                let list = try await eng.reader.listNotes(section: section, searchQuery: parsedQuery, sortOrder: sortOrder)
                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    self.summaries = list
                    self.sidebar.reload(counts: counts, tagTree: tagTree, selected: section)
                    self.noteList.setHeader(section: section, count: list.count)
                    self.noteList.reload(summaries: list, selectedID: currentID, inTrash: section == .trash)
                }
            } catch {}
        }
    }

    // MARK: - Note & Tag Actions

    private func handleNoteAction(_ action: String, noteID: String) {
        let eng = engine!
        switch action {
        case "copy-md":
            if let note = activeNote, note.id == noteID {
                if note.locked && unlockedBodies[noteID] == nil {
                    showToast("Unlock the note first")
                    return
                }
                let body = editor.currentBody()
                engram_clipboard_set_text(window, body)
                showToast("Copied Markdown")
            }

        case "copy-html":
            if let note = activeNote, note.id == noteID {
                if note.locked && unlockedBodies[noteID] == nil {
                    showToast("Unlock the note first")
                    return
                }
                var copy = note
                copy.body = editor.currentBody()
                let html = ExportEngine.toHTML(note: copy, options: ExportOptions(theme: activeTheme()))
                engram_clipboard_set_text(window, html)
                showToast("Copied HTML")
            }

        case "export":
            Task {
                guard let note = try? await eng.reader.fetchNote(id: noteID) else { return }
                let resolvedBody: String
                if note.locked {
                    guard let unlocked = self.unlockedBodies[noteID] else {
                        onGTKMain { [weak self = self] in self?.showToast("Unlock the note first") }
                        return
                    }
                    resolvedBody = unlocked
                } else {
                    resolvedBody = (self.activeNote?.id == noteID) ? self.editor.currentBody() : note.body
                }
                var exportNote = note
                exportNote.body = resolvedBody
                let frozenNote = exportNote
                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    EngramDialogs.presentExportFormatPicker(
                        parent: self.window,
                        window: engram_as_window(self.window),
                        noteTitle: frozenNote.displayTitle
                    ) { format, destPath in
                        self.performExport(note: frozenNote, format: format, destinationPath: destPath)
                    }
                }
            }

        case "toggle-pin":
            Task {
                guard let note = try? await eng.reader.fetchNote(id: noteID) else { return }
                try? await eng.writer.setPinned(id: noteID, pinned: !note.pinned)
                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    if self.activeNote?.id == noteID {
                        self.activeNote?.pinned = !note.pinned
                        self.editor.updatePinned(!note.pinned)
                    }
                    self.refreshSidebarAndListKeepingEditor()
                    self.scheduleDebouncedSync()
                }
            }

        case "toggle-readonly":
            Task {
                guard let note = try? await eng.reader.fetchNote(id: noteID) else { return }
                let next = !note.readOnly
                try? await eng.writer.setReadOnly(id: noteID, readOnly: next)
                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    if self.activeNote?.id == noteID {
                        self.activeNote?.readOnly = next
                        self.openNote(id: noteID, focusEditor: false)
                    }
                    self.showToast(next ? "Note set to Read-Only" : "Note is now Editable")
                    self.scheduleDebouncedSync()
                }
            }

        case "duplicate":
            Task {
                guard let note = try? await eng.reader.fetchNote(id: noteID), !note.locked else { return }
                if let dup = try? await eng.createNote(body: note.body) {
                    onGTKMain { [weak self = self] in
                        self?.refreshLibrary(selectNoteID: dup.id, focusEditor: true)
                        self?.showToast("Duplicated note")
                        self?.scheduleDebouncedSync()
                    }
                }
            }

        case "toggle-archive":
            Task {
                guard let note = try? await eng.reader.fetchNote(id: noteID) else { return }
                try? await eng.writer.setArchived(id: noteID, archived: !note.archived)
                onGTKMain { [weak self = self] in
                    self?.refreshLibrary(selectNoteID: nil)
                    self?.showToast(note.archived ? "Unarchived note" : "Archived note")
                    self?.scheduleDebouncedSync()
                }
            }

        case "trash":
            Task {
                try? await eng.writer.setTrashed(id: noteID, trashed: true)
                onGTKMain { [weak self = self] in
                    self?.refreshLibrary(selectNoteID: nil)
                    self?.showToast("Moved to Trash")
                    self?.scheduleDebouncedSync()
                }
            }

        case "restore":
            Task {
                try? await eng.writer.setTrashed(id: noteID, trashed: false)
                onGTKMain { [weak self = self] in
                    self?.refreshLibrary(selectNoteID: nil)
                    self?.showToast("Restored note")
                    self?.scheduleDebouncedSync()
                }
            }

        case "delete-permanently":
            EngramDialogs.presentConfirm(
                parent: window,
                title: "Delete Note Permanently?",
                body: "This action cannot be undone.",
                confirmLabel: "Delete"
            ) { [weak self] in
                guard let app = self else { return }
                Task {
                    try? await eng.writer.permanentlyDeleteNote(id: noteID)
                    onGTKMain { [weak app = app] in
                        app?.refreshLibrary(selectNoteID: nil)
                        app?.showToast("Deleted permanently")
                        app?.scheduleDebouncedSync()
                    }
                }
            }

        case "toggle-lock":
            toggleLock(noteID: noteID)

        default:
            break
        }
    }

    private func handleTagAction(_ action: String, tagPath: String) {
        let eng = engine!
        switch action {
        case "pin":
            Task {
                let tags = (try? await eng.reader.listTags()) ?? []
                let currentlyPinned = tags.first(where: { $0.path.lowercased() == tagPath.lowercased() })?.pinned ?? false
                try? await eng.writer.setTagPinned(path: tagPath, pinned: !currentlyPinned)
                onGTKMain { [weak self = self] in
                    self?.refreshSidebarAndListKeepingEditor()
                    self?.scheduleDebouncedSync()
                }
            }

        case "rename":
            EngramDialogs.presentTextPrompt(
                parent: window,
                title: "Rename Tag",
                body: "Rename #\(tagPath) across all notes:",
                initialValue: tagPath,
                confirmLabel: "Rename"
            ) { [weak self] newName in
                guard let app = self else { return }
                let trimmed = newName.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
                guard !trimmed.isEmpty, trimmed != tagPath else { return }
                Task {
                    _ = try? await eng.writer.renameTag(from: tagPath, to: trimmed)
                    onGTKMain { [weak app = app] in
                        if case let .tag(cur) = app?.activeSection, cur.lowercased() == tagPath.lowercased() {
                            app?.activeSection = .tag(trimmed)
                        }
                        app?.refreshLibrary(selectNoteID: app?.activeNote?.id)
                        app?.showToast("Renamed #\(tagPath) to #\(trimmed)")
                    }
                }
            }

        case "delete":
            EngramDialogs.presentConfirm(
                parent: window,
                title: "Delete Tag #\(tagPath)?",
                body: "Removes #\(tagPath) from all notes. Notes themselves are kept.",
                confirmLabel: "Delete Tag"
            ) { [weak self] in
                guard let app = self else { return }
                Task {
                    _ = try? await eng.writer.deleteTag(tagPath)
                    onGTKMain { [weak app = app] in
                        if case let .tag(cur) = app?.activeSection, cur.lowercased() == tagPath.lowercased() {
                            app?.activeSection = .notes
                        }
                        app?.refreshLibrary(selectNoteID: app?.activeNote?.id)
                        app?.showToast("Deleted #\(tagPath)")
                    }
                }
            }

        default:
            break
        }
    }

    private func confirmEmptyTrash() {
        let eng = engine!
        EngramDialogs.presentConfirm(
            parent: window,
            title: "Empty Trash?",
            body: "All notes in Trash will be permanently deleted.",
            confirmLabel: "Empty Trash"
        ) { [weak self] in
            guard let app = self else { return }
            Task {
                _ = try? await eng.writer.emptyTrash()
                onGTKMain { [weak app = app] in
                    app?.refreshLibrary(selectNoteID: nil)
                    app?.showToast("Trash emptied")
                }
            }
        }
    }

    // MARK: - Wiki-Links, Quick Open & Note Info

    private func openOrCreateWikiLink(title: String) {
        let eng = engine!
        Task {
            if let existing = try? await eng.reader.fetchNoteByTitle(title) {
                onGTKMain { [weak self = self] in
                    self?.activeSection = .notes
                    self?.refreshLibrary(selectNoteID: existing.id, focusEditor: true)
                }
            } else {
                onGTKMain { [weak self = self] in
                    self?.createNewNote(initialTitle: title)
                }
            }
        }
    }

    private func openQuickOpen() {
        let eng = engine!
        Task {
            let all = (try? await eng.reader.listNotes(section: .notes, sortOrder: .modifiedDescending)) ?? []
            onGTKMain { [weak self = self] in
                guard let self else { return }
                EngramDialogs.presentQuickOpen(
                    parent: self.window,
                    notes: all,
                    onSelectNote: { [weak self] id in
                        self?.activeSection = .notes
                        self?.refreshLibrary(selectNoteID: id, focusEditor: true)
                    },
                    onCreateNoteWithTitle: { [weak self] title in
                        self?.createNewNote(initialTitle: title)
                    }
                )
            }
        }
    }

    private func showNoteInfo(anchor _: UnsafeMutablePointer<GtkWidget>) {
        guard let note = activeNote, !note.locked else { return }
        let eng = engine!
        let parsed = editor.currentParsedDocument()
        Task {
            let (linked, unlinked) = (try? await eng.reader.backlinksAndMentions(forNoteID: note.id, title: note.title)) ?? ([], [])
            onGTKMain { [weak self = self] in
                guard let self else { return }
                EngramDialogs.showInfoPopover(
                    relativeTo: self.editor.infoButton,
                    note: note,
                    parsed: parsed,
                    linkedBacklinks: linked,
                    unlinkedMentions: unlinked,
                    onJumpToHeading: { [weak self] lineIndex in
                        self?.editor.scrollToLine(lineIndex)
                    },
                    onOpenNote: { [weak self] targetID in
                        self?.activeSection = .notes
                        self?.refreshLibrary(selectNoteID: targetID, focusEditor: false)
                    }
                )
            }
        }
    }

    // MARK: - Vault Encryption (OpenSSL PBKDF2-HMAC-SHA512 + ChaCha20-Poly1305)

    private func decryptNoteBody(cipher: Data) -> String? {
        for key in unlockedKeyring.values {
            if let payload = try? VaultCrypto.openNotePayload(cipher, using: key) {
                return payload.body
            }
        }
        return nil
    }

    private func setupVaultPassword(_ password: String, hint: String?) {
        let eng = engine!
        Task {
            do {
                let existing = try await eng.reader.listVaultKeys()
                guard existing.isEmpty else {
                    onGTKMain { [weak self = self] in
                        self?.showToast("Note Password already exists — use Update Password with your current password")
                    }
                    return
                }
                let (record, dataKey) = try VaultCrypto.createVaultKey(password: password, hint: hint)
                try await eng.writer.saveVaultKey(record)
                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    self.hasConfiguredVault = true
                    self.vaultHint = hint
                    self.unlockedKeyring[record.keyID] = dataKey
                    self.showToast("Note Password configured")
                    self.scheduleDebouncedSync()
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.showToast("Vault setup failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func changeVaultPassword(currentPassword: String, newPassword: String, hint: String?) {
        let eng = engine!
        Task {
            do {
                let keys = try await eng.reader.listVaultKeys()
                guard !keys.isEmpty else {
                    onGTKMain { [weak self = self] in
                        self?.setupVaultPassword(newPassword, hint: hint)
                    }
                    return
                }
                var rewrappedCount = 0
                var updatedKeys: [(VaultKeyRecord, SymmetricKey)] = []
                for keyRec in keys {
                    if let pair = try? VaultCrypto.rewrapVaultKey(
                        existingRecord: keyRec,
                        oldPassword: currentPassword,
                        newPassword: newPassword,
                        newHint: hint
                    ) {
                        updatedKeys.append(pair)
                        rewrappedCount += 1
                    }
                }
                guard rewrappedCount > 0 else {
                    onGTKMain { [weak self = self] in
                        self?.showToast("Current Note Password is incorrect")
                    }
                    return
                }
                for (record, _) in updatedKeys {
                    try await eng.writer.saveVaultKey(record)
                }
                let frozenUpdated = updatedKeys
                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    self.hasConfiguredVault = true
                    self.vaultHint = hint
                    for (record, dk) in frozenUpdated {
                        self.unlockedKeyring[record.keyID] = dk
                    }
                    self.showToast("Note Password updated")
                    self.scheduleDebouncedSync()
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.showToast("Password update failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func unlockVaultAndOpen(noteID: String, password: String) {
        let eng = engine!
        Task {
            do {
                let keys = try await eng.reader.listVaultKeys()
                var unlocked: [String: SymmetricKey] = [:]
                for keyRec in keys {
                    if let dk = try? VaultCrypto.unwrapDataKey(record: keyRec, password: password) {
                        unlocked[keyRec.keyID] = dk
                    }
                }
                guard !unlocked.isEmpty else {
                    onGTKMain { [weak self = self] in
                        self?.editor.showLockedState(noteID: noteID, hint: self?.vaultHint, error: "Incorrect Note Password")
                    }
                    return
                }
                let frozenUnlocked = unlocked
                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    for (k, v) in frozenUnlocked { self.unlockedKeyring[k] = v }
                    self.openNote(id: noteID, focusEditor: true)
                    self.showToast("Vault unlocked")
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.editor.showLockedState(noteID: noteID, hint: self?.vaultHint, error: error.localizedDescription)
                }
            }
        }
    }

    private func toggleLock(noteID: String) {
        let eng = engine!
        Task {
            guard let note = try? await eng.reader.fetchNote(id: noteID) else { return }
            let keys = (try? await eng.reader.listVaultKeys()) ?? []
            onGTKMain { [weak self = self] in
                guard let self else { return }
                if !note.locked {
                    if keys.isEmpty {
                        EngramDialogs.presentTextPrompt(
                            parent: self.window,
                            title: "Set Note Password",
                            body: "Create a Note Password to encrypt locked notes:",
                            initialValue: "",
                            confirmLabel: "Set & Lock",
                            isPassword: true
                        ) { [weak self] pw in
                            guard !pw.isEmpty else { return }
                            self?.setupAndLockNote(noteID: noteID, password: pw)
                        }
                        return
                    }
                    guard let activeKeyRec = keys.first(where: { $0.isActive }) ?? keys.first else { return }
                    if let dk = self.unlockedKeyring[activeKeyRec.keyID] {
                        self.performLockNote(noteID: noteID, keyID: activeKeyRec.keyID, dataKey: dk)
                    } else {
                        EngramDialogs.presentTextPrompt(
                            parent: self.window,
                            title: "Enter Note Password",
                            body: "Enter your Note Password to lock this note:",
                            initialValue: "",
                            confirmLabel: "Lock Note",
                            isPassword: true
                        ) { [weak self] pw in
                            guard let app = self else { return }
                            Task {
                                if let dk = try? VaultCrypto.unwrapDataKey(record: activeKeyRec, password: pw) {
                                    onGTKMain { [weak app = app] in
                                        app?.unlockedKeyring[activeKeyRec.keyID] = dk
                                        app?.performLockNote(noteID: noteID, keyID: activeKeyRec.keyID, dataKey: dk)
                                    }
                                } else {
                                    onGTKMain { [weak app = app] in app?.showToast("Incorrect Note Password") }
                                }
                            }
                        }
                    }
                } else {
                    if !self.unlockedKeyring.isEmpty {
                        let kr = self.unlockedKeyring
                        Task {
                            do {
                                _ = try await eng.writer.removeLockFromNote(id: noteID, keyring: kr, blobStore: eng.blobStore)
                                onGTKMain {
                                    self.unlockedBodies.removeValue(forKey: noteID)
                                    if self.activeNote?.id == noteID {
                                        self.openNote(id: noteID, focusEditor: false)
                                    }
                                    self.refreshSidebarAndListKeepingEditor()
                                    self.showToast("Removed lock from note")
                                    self.scheduleDebouncedSync()
                                }
                            } catch {
                                onGTKMain { self.showToast("Could not remove lock: \(error.localizedDescription)") }
                            }
                        }
                    } else {
                        self.showToast("Unlock the note first to remove its lock")
                    }
                }
            }
        }
    }

    private func setupAndLockNote(noteID: String, password: String) {
        let eng = engine!
        editor.flushPendingSave()
        Task {
            do {
                let (record, dk) = try VaultCrypto.createVaultKey(password: password)
                try await eng.writer.saveVaultKey(record)
                try await eng.writer.lockNote(id: noteID, keyID: record.keyID, dataKey: dk, blobStore: eng.blobStore)
                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    self.hasConfiguredVault = true
                    self.unlockedKeyring[record.keyID] = dk
                    self.unlockedBodies.removeValue(forKey: noteID)
                    if self.activeNote?.id == noteID {
                        self.activeNote?.locked = true
                        self.activeNote?.body = ""
                        self.editor.showLockedState(noteID: noteID, hint: self.vaultHint)
                    }
                    self.refreshSidebarAndListKeepingEditor()
                    self.showToast("Note locked & encrypted")
                    self.scheduleDebouncedSync()
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.showToast("Lock failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func performLockNote(noteID: String, keyID: String, dataKey: SymmetricKey) {
        let eng = engine!
        editor.flushPendingSave()
        Task {
            do {
                try await eng.writer.lockNote(id: noteID, keyID: keyID, dataKey: dataKey, blobStore: eng.blobStore)
                onGTKMain { [weak self = self] in
                    guard let self else { return }
                    self.unlockedBodies.removeValue(forKey: noteID)
                    if self.activeNote?.id == noteID {
                        self.activeNote?.locked = true
                        self.activeNote?.body = ""
                        self.editor.showLockedState(noteID: noteID, hint: self.vaultHint)
                    }
                    self.refreshSidebarAndListKeepingEditor()
                    self.showToast("Note locked & encrypted")
                    self.scheduleDebouncedSync()
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.showToast("Lock failed: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Preferences, Sync, Export & Backup

    private func openPreferences(initialPage: String? = nil) {
        systemThemeSnapshot = SystemThemeProvider.loadActive()
        EngramDialogs.presentPreferences(
            parent: window,
            window: engram_as_window(window),
            preferences: preferences,
            systemThemeDescription: systemThemeSnapshot?.subtitleDescription,
            hasVault: hasConfiguredVault,
            vaultHint: vaultHint,
            lastSyncSummary: lastSyncSummary,
            dataDirectory: engine.dataDirectory,
            initialPage: initialPage,
            onUpdatePreferences: { [weak self] updated in
                guard let self else { return }
                let densityChanged = updated.listDensity != self.preferences.listDensity
                let appearanceChanged = updated.followSystemTheme != self.preferences.followSystemTheme
                    || updated.lightThemeID != self.preferences.lightThemeID
                    || updated.darkThemeID != self.preferences.darkThemeID
                    || updated.typography != self.preferences.typography
                self.preferences = updated
                self.preferences.save(clearEmptySecrets: updated.syncMode == .webdav && updated.webDAVConnected)
                if appearanceChanged {
                    self.applyThemeAndAppearance()
                }
                if densityChanged {
                    self.noteList.configure(
                        density: updated.listDensity,
                        sortOrder: updated.sortOrder,
                        showTags: updated.showTagsInList
                    )
                    self.refreshSidebarAndListKeepingEditor()
                }
            },
            onSignInICloud: { [weak self] updatedPrefs, completion in
                self?.signInToICloud(updatedPrefs, completion: completion)
            },
            onSignOutICloud: { [weak self] in
                self?.signOutOfICloud()
            },
            onSyncNow: { [weak self] in self?.runSyncNow(showToast: true) },
            onSetupVaultPassword: { [weak self] pw, hint in self?.setupVaultPassword(pw, hint: hint) },
            onChangeVaultPassword: { [weak self] cur, next, hint in
                self?.changeVaultPassword(currentPassword: cur, newPassword: next, hint: hint)
            },
            onLockAllNotes: { [weak self] in
                guard let self else { return }
                self.unlockedKeyring.removeAll()
                self.unlockedBodies.removeAll()
                if let cur = self.activeNote, cur.locked {
                    self.editor.showLockedState(noteID: cur.id, hint: self.vaultHint)
                }
                self.showToast("All locked notes sealed")
            },
            onCreateBackup: { [weak self] path in self?.performBackup(path: path) },
            onRestoreBackup: { [weak self] path in self?.performRestore(path: path) },
            onImportFolder: { [weak self] path in self?.performImportFolder(path: path) },
            onShowToast: { [weak self] msg in self?.showToast(msg) }
        )
    }

    private func signInToICloud(
        _ updatedPrefs: LinuxPreferences,
        completion: @escaping @Sendable (Bool, String) -> Void
    ) {
        preferences = updatedPrefs
        preferences.save()

        let apiToken = updatedPrefs.effectiveCloudKitAPIToken
        guard !apiToken.isEmpty else {
            showToast("Enter your CloudKit Web API Token first")
            completion(false, "API token required")
            return
        }

        let config = CloudKitWebConfig(
            apiToken: apiToken,
            webAuthToken: updatedPrefs.cloudKitWebAuthToken,
            environment: updatedPrefs.cloudKitEnvironment
        )
        let adapter = CloudKitWebSyncAdapter(config: config)

        Task {
            do {
                let status = try await adapter.checkAuthentication()
                switch status {
                case .signedIn:
                    onGTKMain { [weak self = self] in
                        completion(true, "Signed in to iCloud")
                        self?.showToast("Connected to iCloud")
                        self?.runSyncNow(showToast: true)
                    }
                case let .signInRequired(redirectURL):
                    onGTKMain { [weak self = self] in
                        guard let self else { return }
                        EngramDialogs.presentAppleIDSignIn(
                            parent: self.window,
                            redirectURL: redirectURL,
                            onTokenCaptured: { [weak self] token in
                                guard let self else { return }
                                self.preferences.cloudKitWebAuthToken = token
                                self.preferences.save()
                                completion(true, "Signed in to iCloud")
                                self.showToast("Signed in to iCloud")
                                self.runSyncNow(showToast: true)
                            },
                            onCancelled: {
                                completion(false, "Not signed in")
                            }
                        )
                    }
                }
            } catch {
                let msg = error.localizedDescription
                onGTKMain { [weak self = self] in
                    completion(false, "Connection failed")
                    self?.showToast("iCloud error: \(msg)")
                }
            }
        }
    }

    private func signOutOfICloud() {
        preferences.cloudKitWebAuthToken = nil
        LinuxSecretStore.clear(account: LinuxSecretStore.cloudKitWebAuthAccount)
        preferences.save(clearEmptySecrets: false)
        cachedCloudKitAdapter = nil
        cachedCloudKitConfig = nil
        let fm = FileManager.default
        for name in ["cloudkit_web_sync_token.txt", "cloudkit_web_changetags.json", "cloudkit_web_zone_ready.flag"] {
            try? fm.removeItem(at: engine.dataDirectory.appendingPathComponent(name))
        }
        showToast("Signed out of iCloud")
    }

    private func cloudKitAdapter(for cfg: CloudKitWebConfig) -> CloudKitWebSyncAdapter {
        if let existing = cachedCloudKitAdapter, cachedCloudKitConfig == cfg {
            return existing
        }
        let fresh = CloudKitWebSyncAdapter(config: cfg)
        cachedCloudKitAdapter = fresh
        cachedCloudKitConfig = cfg
        return fresh
    }

    private func runSyncNow(showToast shouldToast: Bool) {
        guard preferences.isActiveSyncConfigured else {
            if shouldToast {
                self.openPreferences(initialPage: "sync")
            }
            return
        }
        guard !isSyncRunning else { return }
        isSyncRunning = true

        if shouldToast {
            editor.flushPendingSave()
            sidebar.setSyncStatus("Syncing…")
        }
        let eng = engine!
        let snapshotPrefs = preferences
        let reusedCKAdapter: CloudKitWebSyncAdapter? = (snapshotPrefs.syncMode == .icloud)
            ? cloudKitAdapter(for: CloudKitWebConfig(
                apiToken: snapshotPrefs.effectiveCloudKitAPIToken,
                webAuthToken: snapshotPrefs.cloudKitWebAuthToken,
                environment: snapshotPrefs.cloudKitEnvironment
            ))
            : nil

        Task {
            var summary = ""
            var hadChanges = false
            var pulledNoteIDs: Set<String> = []
            var errorText: String? = nil
            var expiredICloudSession = false
            var retryAfterSec: Int? = nil

            // Strictly one mutually-exclusive sync transport per library
            switch snapshotPrefs.syncMode {
            case .none:
                break

            case .icloud:
                if let adapter = reusedCKAdapter {
                    do {
                        let report = try await adapter.sync(engine: eng)
                        hadChanges = report.hasChanges
                        pulledNoteIDs = report.pulledNoteIDs
                        summary = "iCloud ↓\(report.pulled) ↑\(report.pushed)"
                    } catch CloudKitWebError.signInRequired {
                        expiredICloudSession = true
                        errorText = "iCloud session expired — sign in again in Preferences"
                    } catch let CloudKitWebError.rateLimited(secs) {
                        retryAfterSec = secs
                        errorText = "iCloud rate limited — backing off \(secs)s"
                    } catch {
                        errorText = "iCloud: \(error.localizedDescription)"
                    }
                }

            case .webdav:
                do {
                    let pass = snapshotPrefs.webDAVEncryptionPassphrase.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cfg = WebDAVSyncConfig(
                        serverURL: snapshotPrefs.webDAVServerURL.trimmingCharacters(in: .whitespacesAndNewlines),
                        username: snapshotPrefs.webDAVUsername,
                        password: snapshotPrefs.webDAVPassword,
                        encryptionPassphrase: pass.isEmpty ? nil : pass
                    )
                    let adapter = WebDAVSyncAdapter(config: cfg, deviceID: "linux-engram")
                    let report = try await adapter.sync(engine: eng)
                    hadChanges = (report.pulled > 0 || report.pushed > 0 || report.conflictsCreated > 0 || report.blobsSynced > 0)
                    summary = "WebDAV ↓\(report.pulled) ↑\(report.pushed)"
                } catch {
                    errorText = "WebDAV: \(error.localizedDescription)"
                }

            case .linkedFolder:
                if let vaultPath = snapshotPrefs.linkedVaultPath, !vaultPath.isEmpty {
                    do {
                        let mirror = VaultMirrorAdapter(vaultURL: URL(fileURLWithPath: vaultPath, isDirectory: true))
                        let report = try await mirror.sync(engine: eng)
                        let pulled = report.imported + report.updatedFromDisk
                        let pushed = report.exported + report.updatedToDisk
                        hadChanges = (pulled > 0 || pushed > 0)
                        summary = "Linked Folder ↓\(pulled) ↑\(pushed)"
                    } catch {
                        errorText = "Linked Folder: \(error.localizedDescription)"
                    }
                }

            case .folderSync:
                if let syncPath = snapshotPrefs.folderSyncPath, !syncPath.isEmpty {
                    do {
                        let adapter = try FolderSyncAdapter(rootURL: URL(fileURLWithPath: syncPath, isDirectory: true))
                        let report = try await adapter.syncPersisted(engine: eng)
                        hadChanges = (report.pulled > 0 || report.pushed > 0 || report.conflictsCreated > 0 || report.blobsSynced > 0)
                        summary = "Folder Sync ↓\(report.pulled) ↑\(report.pushed)"
                    } catch {
                        errorText = "Folder Sync: \(error.localizedDescription)"
                    }
                }
            }

            let finalSummary = summary
            let finalHadChanges = hadChanges
            let finalPulledIDs = pulledNoteIDs
            let finalError = errorText
            let clearToken = expiredICloudSession
            let finalRetryAfter = retryAfterSec

            onGTKMain { [weak self = self] in
                guard let self else { return }
                self.isSyncRunning = false
                self.lastSyncDate = Date()
                if clearToken {
                    self.preferences.cloudKitWebAuthToken = nil
                    LinuxSecretStore.clear(account: LinuxSecretStore.cloudKitWebAuthAccount)
                    self.preferences.save()
                    self.cachedCloudKitAdapter = nil
                }
                if let secs = finalRetryAfter {
                    self.rateLimitUntil = Date().addingTimeInterval(Double(secs))
                }
                if let finalError, !finalError.isEmpty {
                    self.consecutiveSyncErrors += 1
                    self.sidebar.setSyncStatus("Sync error")
                    if shouldToast || clearToken {
                        self.showToast("Sync issue: \(finalError)")
                    }
                } else {
                    self.consecutiveSyncErrors = 0
                    self.sidebar.setSyncStatus("Synced")
                    if !finalSummary.isEmpty {
                        self.lastSyncSummary = finalSummary
                    }
                    if finalHadChanges {
                        // Remote edits arrived: keep polling snappy while cross-device activity is ongoing
                        self.lastSyncActivityDate = Date()
                        self.rescheduleBackgroundSync()
                        let activeID = self.activeNote?.id
                        self.refreshLibrary(selectNoteID: activeID)
                        // Reload the currently open note immediately if a remote edit updated it
                        if let activeID, finalPulledIDs.contains(activeID) {
                            self.openNote(id: activeID, focusEditor: false)
                        }
                    }
                    if shouldToast && !finalSummary.isEmpty {
                        self.showToast("Sync complete: \(finalSummary)")
                    }
                }
                if self.pendingSyncAfterCurrent {
                    self.pendingSyncAfterCurrent = false
                    if !clearToken && self.preferences.isActiveSyncConfigured && Date() >= self.rateLimitUntil {
                        self.runSyncNow(showToast: false)
                    }
                }
            }
        }
    }

    private func performExport(note: Note, format: ExportFormat, destinationPath: String) {
        let destURL = URL(fileURLWithPath: destinationPath)
        let options = ExportOptions(theme: activeTheme())
        let eng = engine!

        Task {
            do {
                switch format {
                case .markdown:
                    let text = ExportEngine.prepareBody(note.body, options: options)
                    try text.write(to: destURL, atomically: true, encoding: .utf8)
                case .plainText:
                    let text = ExportEngine.toPlainText(note: note, options: options)
                    try text.write(to: destURL, atomically: true, encoding: .utf8)
                case .html:
                    let html = ExportEngine.toHTML(note: note, blobStore: eng.blobStore, options: options)
                    try html.write(to: destURL, atomically: true, encoding: .utf8)
                case .rtf:
                    let data = ExportEngine.toRTF(note: note, options: options)
                    try data.write(to: destURL, options: .atomic)
                case .docx:
                    let data = ExportEngine.toDOCX(note: note, options: options)
                    try data.write(to: destURL, options: .atomic)
                case .epub:
                    let data = ExportEngine.toEPub(notes: [note], title: note.displayTitle, options: options)
                    try data.write(to: destURL, options: .atomic)
                case .textBundle:
                    let attachments = try await eng.reader.listAttachments(noteID: note.id)
                    try ExportEngine.writeTextBundle(note: note, attachments: attachments, blobStore: eng.blobStore, to: destURL, options: options)
                case .pdf:
                    let html = ExportEngine.toHTML(note: note, blobStore: eng.blobStore, options: options)
                    try html.write(to: destURL, atomically: true, encoding: .utf8)
                }
                onGTKMain { [weak self = self] in
                    self?.showToast("Exported \(destURL.lastPathComponent)")
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.showToast("Export failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func performBackup(path: String) {
        let eng = engine!
        Task {
            do {
                let manifest = try await ImportAndBackupEngine.createBackup(engine: eng, to: URL(fileURLWithPath: path))
                onGTKMain { [weak self = self] in
                    self?.showToast("Backed up \(manifest.noteCount) notes")
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.showToast("Backup failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func performRestore(path: String) {
        let eng = engine!
        Task {
            do {
                let (count, _) = try await ImportAndBackupEngine.restoreBackup(from: URL(fileURLWithPath: path), into: eng)
                onGTKMain { [weak self = self] in
                    self?.refreshLibrary(selectNoteID: nil)
                    self?.showToast("Restored \(count) notes")
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.showToast("Restore failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func performImportFolder(path: String) {
        let eng = engine!
        Task {
            do {
                let report = try await ImportAndBackupEngine.importFolder(at: URL(fileURLWithPath: path, isDirectory: true), into: eng)
                onGTKMain { [weak self = self] in
                    self?.refreshLibrary(selectNoteID: nil)
                    self?.showToast("Imported \(report.notesImported) note(s)")
                }
            } catch {
                onGTKMain { [weak self = self] in
                    self?.showToast("Import failed: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Toasts

    private func showToast(_ message: String) {
        let toast = adw_toast_new(message)!
        adw_toast_set_timeout(toast, 3)
        adw_toast_overlay_add_toast(engram_as_adw_toast_overlay(toastOverlay), toast)
    }
}
