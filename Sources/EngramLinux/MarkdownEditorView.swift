import Foundation
import CAdwaita
import CWebKit
import EngramCore

/// Hardware-accelerated interactive live-Markdown editor hosted in WebKitGTK 6.0,
/// wrapped in an Apple-matched borderless GTK4 header with Format Popover, Info Popover, and More Menu.
final class MarkdownEditorView {
    let root: UnsafeMutablePointer<GtkWidget>
    let headerBar: UnsafeMutablePointer<GtkWidget>
    let layoutButton: UnsafeMutablePointer<GtkWidget>
    let backButton: UnsafeMutablePointer<GtkWidget>
    let forwardButton: UnsafeMutablePointer<GtkWidget>
    let formatMenuButton: UnsafeMutablePointer<GtkWidget>
    let infoButton: UnsafeMutablePointer<GtkWidget>
    let moreMenuButton: UnsafeMutablePointer<GtkWidget>
    let contentStack: UnsafeMutablePointer<GtkWidget>
    let webView: UnsafeMutablePointer<GtkWidget>
    let lockPasswordEntry: UnsafeMutablePointer<GtkWidget>
    let lockHintLabel: UnsafeMutablePointer<GtkWidget>
    let lockErrorLabel: UnsafeMutablePointer<GtkWidget>

    private var theme: EngramTheme = .darkGraphite
    private var typography: TypographySettings = TypographySettings()
    private var activeNoteID: String? = nil
    private var activeNotePinned: Bool = false
    private var activeNoteReadOnly: Bool = false
    private var isLockedView: Bool = false
    private var currentText: String = ""
    private var parsedDoc: ParsedDocument = ParsedDocument()
    private var webReady = false
    private var pendingLoadPayload: (id: String, body: String, readOnly: Bool, images: [String: String], focus: Bool)? = nil
    private var pendingCompletions: (titles: [String], tags: [String])? = nil

    // Callbacks
    var onBodyChanged: ((String, String) -> Void)?
    var onWikiLinkActivated: ((String, String?) -> Void)?
    var onTagClicked: ((String) -> Void)?
    var onNewNoteRequested: (() -> Void)?
    var onUnlockNoteRequested: ((String, String) -> Void)?
    var onCycleLayoutRequested: (() -> Void)?
    var onNavigateHistory: ((Int) -> Void)? // -1 back, +1 forward
    var onShowInfoRequested: ((UnsafeMutablePointer<GtkWidget>) -> Void)?
    var onMoreAction: ((String) -> Void)?

    init() {
        root = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
        gtk_widget_add_css_class(root, "engram-editor-pane")
        gtk_widget_set_hexpand(root, 1)
        gtk_widget_set_vexpand(root, 1)

        // Seamless borderless editor top bar (matching Apple EditorPaneView)
        headerBar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4)
        gtk_widget_add_css_class(headerBar, "engram-editor-header")

        layoutButton = gtk_button_new_from_icon_name("engram-sidebar-symbolic")
        gtk_widget_add_css_class(layoutButton, "engram-toolbar-icon")
        gtk_widget_set_valign(layoutButton, GTK_ALIGN_CENTER)
        gtk_widget_set_tooltip_text(layoutButton, "Cycle Layout (Ctrl+1/2/3)")
        gtk_box_append(engram_as_box(headerBar), layoutButton)

        backButton = gtk_button_new_from_icon_name("engram-back-symbolic")
        gtk_widget_add_css_class(backButton, "engram-toolbar-icon")
        gtk_widget_set_valign(backButton, GTK_ALIGN_CENTER)
        gtk_widget_set_sensitive(backButton, 0)
        gtk_widget_set_tooltip_text(backButton, "Back")
        gtk_box_append(engram_as_box(headerBar), backButton)

        forwardButton = gtk_button_new_from_icon_name("engram-forward-symbolic")
        gtk_widget_add_css_class(forwardButton, "engram-toolbar-icon")
        gtk_widget_set_valign(forwardButton, GTK_ALIGN_CENTER)
        gtk_widget_set_sensitive(forwardButton, 0)
        gtk_widget_set_tooltip_text(forwardButton, "Forward")
        gtk_box_append(engram_as_box(headerBar), forwardButton)

        let spacer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_widget_set_hexpand(spacer, 1)
        gtk_box_append(engram_as_box(headerBar), spacer)

        // Quiet monochrome "Aa" Format Popover button
        formatMenuButton = gtk_menu_button_new()
        gtk_widget_add_css_class(formatMenuButton, "engram-toolbar-menu")
        gtk_widget_set_valign(formatMenuButton, GTK_ALIGN_CENTER)
        let aaLbl = gtk_label_new("Aa")!
        gtk_widget_add_css_class(aaLbl, "engram-format-aa")
        gtk_menu_button_set_child(engram_as_menu_button(formatMenuButton), aaLbl)
        gtk_widget_set_tooltip_text(formatMenuButton, "Format")
        gtk_box_append(engram_as_box(headerBar), formatMenuButton)

        infoButton = gtk_button_new_from_icon_name("engram-info-symbolic")
        gtk_widget_add_css_class(infoButton, "engram-toolbar-icon")
        gtk_widget_set_valign(infoButton, GTK_ALIGN_CENTER)
        gtk_widget_set_tooltip_text(infoButton, "Info, Outline & Backlinks (Ctrl+Shift+I)")
        gtk_box_append(engram_as_box(headerBar), infoButton)

        moreMenuButton = gtk_menu_button_new()
        gtk_widget_add_css_class(moreMenuButton, "engram-toolbar-menu")
        gtk_menu_button_set_icon_name(engram_as_menu_button(moreMenuButton), "engram-more-symbolic")
        gtk_widget_set_valign(moreMenuButton, GTK_ALIGN_CENTER)
        gtk_widget_set_tooltip_text(moreMenuButton, "More")
        gtk_box_append(engram_as_box(headerBar), moreMenuButton)

        let winControls = gtk_window_controls_new(GTK_PACK_END)!
        gtk_box_append(engram_as_box(headerBar), winControls)

        gtk_box_append(engram_as_box(root), headerBar)

        // Content Stack ("editor", "locked", "empty")
        contentStack = gtk_stack_new()
        gtk_stack_set_transition_type(engram_as_stack(contentStack), GTK_STACK_TRANSITION_TYPE_CROSSFADE)
        gtk_stack_set_transition_duration(engram_as_stack(contentStack), 110)
        gtk_widget_set_hexpand(contentStack, 1)
        gtk_widget_set_vexpand(contentStack, 1)
        gtk_box_append(engram_as_box(root), contentStack)

        // WebKitGTK 6.0 Interactive Markdown Surface
        webView = engram_webkit_view_new()!
        gtk_widget_set_hexpand(webView, 1)
        gtk_widget_set_vexpand(webView, 1)
        let bg = ThemeCSS.rgbaComponents(theme.palette.editorBg)
        engram_webkit_set_bg_rgba(webView, bg.r, bg.g, bg.b, bg.a)
        _ = gtk_stack_add_named(engram_as_stack(contentStack), webView, "editor")

        // Locked Note Overlay
        let lockBox = gtk_box_new(GTK_ORIENTATION_VERTICAL, 14)!
        gtk_widget_set_halign(lockBox, GTK_ALIGN_CENTER)
        gtk_widget_set_valign(lockBox, GTK_ALIGN_CENTER)
        gtk_widget_set_size_request(lockBox, 300, -1)

        let lockIcon = gtk_image_new_from_icon_name("engram-locked-symbolic")!
        gtk_image_set_pixel_size(engram_as_image(lockIcon), 40)
        gtk_box_append(engram_as_box(lockBox), lockIcon)

        let lockTitle = gtk_label_new("Locked Note")!
        gtk_widget_add_css_class(lockTitle, "engram-empty-title")
        gtk_box_append(engram_as_box(lockBox), lockTitle)

        lockHintLabel = gtk_label_new("")
        gtk_widget_add_css_class(lockHintLabel, "dim-label")
        gtk_widget_set_visible(lockHintLabel, 0)
        gtk_box_append(engram_as_box(lockBox), lockHintLabel)

        lockPasswordEntry = gtk_password_entry_new()
        gtk_password_entry_set_show_peek_icon(engram_as_password_entry(lockPasswordEntry), 1)
        gtk_box_append(engram_as_box(lockBox), lockPasswordEntry)

        lockErrorLabel = gtk_label_new("")
        gtk_widget_add_css_class(lockErrorLabel, "error")
        gtk_widget_set_visible(lockErrorLabel, 0)
        gtk_box_append(engram_as_box(lockBox), lockErrorLabel)

        let unlockBtn = gtk_button_new_with_label("Unlock")!
        gtk_widget_add_css_class(unlockBtn, "engram-accent-btn")
        gtk_box_append(engram_as_box(lockBox), unlockBtn)

        let lockWrap = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_widget_add_css_class(lockWrap, "engram-empty-state")
        gtk_widget_set_vexpand(lockWrap, 1)
        gtk_widget_set_hexpand(lockWrap, 1)
        gtk_widget_set_vexpand(lockBox, 1)
        gtk_box_append(engram_as_box(lockWrap), lockBox)
        _ = gtk_stack_add_named(engram_as_stack(contentStack), lockWrap, "locked")

        // Empty State
        let emptyWrap = gtk_box_new(GTK_ORIENTATION_VERTICAL, 14)!
        gtk_widget_add_css_class(emptyWrap, "engram-empty-state")
        gtk_widget_set_halign(emptyWrap, GTK_ALIGN_CENTER)
        gtk_widget_set_valign(emptyWrap, GTK_ALIGN_CENTER)
        gtk_widget_set_vexpand(emptyWrap, 1)
        gtk_widget_set_hexpand(emptyWrap, 1)

        let emptyLabel = gtk_label_new("No Note Selected")!
        gtk_widget_add_css_class(emptyLabel, "engram-empty-title")
        gtk_box_append(engram_as_box(emptyWrap), emptyLabel)

        let newNoteBtn = gtk_button_new_with_label("New Note")!
        gtk_widget_add_css_class(newNoteBtn, "engram-accent-btn")
        gtk_box_append(engram_as_box(emptyWrap), newNoteBtn)
        _ = gtk_stack_add_named(engram_as_stack(contentStack), emptyWrap, "empty")

        registerWebBridge()
        engram_webkit_load_html(webView, WebEditorHTML.document)
        buildFormatPopover()
        rebuildMoreMenuPopover()
        wireSignals(unlockBtn: unlockBtn, newNoteBtn: newNoteBtn)
    }

    // MARK: - Apple-Style Format Popover

    private func buildFormatPopover() {
        let pop = gtk_popover_new()!
        let vbox = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8)!
        engram_widget_set_margins(vbox, 10, 10, 10, 10)

        // Row 1: Headings H1-H4 + Body
        let hRow = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4)!
        for (lbl, cmd) in [("H1", "h1"), ("H2", "h2"), ("H3", "h3"), ("H4", "h4"), ("Body", "h0")] {
            let btn = gtk_button_new_with_label(lbl)!
            gtk_widget_add_css_class(btn, "flat")
            gtk_widget_add_css_class(btn, "engram-fmt-grid-btn")
            connectVoid(btn, signal: "clicked") { [weak self] in
                gtk_popover_popdown(engram_as_popover(pop))
                self?.sendFormatCommand(cmd)
            }
            gtk_box_append(engram_as_box(hRow), btn)
        }
        gtk_box_append(engram_as_box(vbox), hRow)

        // Row 2: Inline B / I / U / S / Code
        let inRow = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4)!
        for (lbl, tip, cmd) in [
            ("B", "Bold (Ctrl+B)", "bold"),
            ("I", "Italic (Ctrl+I)", "italic"),
            ("U", "Underline (Ctrl+U)", "underline"),
            ("S", "Strikethrough (Ctrl+Shift+L)", "strike"),
            ("</>", "Inline Code (Ctrl+E)", "code")
        ] {
            let btn = gtk_button_new_with_label(lbl)!
            gtk_widget_add_css_class(btn, "flat")
            gtk_widget_add_css_class(btn, "engram-fmt-grid-btn")
            gtk_widget_set_tooltip_text(btn, tip)
            connectVoid(btn, signal: "clicked") { [weak self] in
                gtk_popover_popdown(engram_as_popover(pop))
                self?.sendFormatCommand(cmd)
            }
            gtk_box_append(engram_as_box(inRow), btn)
        }
        gtk_box_append(engram_as_box(vbox), inRow)

        // Row 3: 5-Color Highlighter Dots
        let hlRow = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
        let hlLbl = gtk_label_new("Highlight")!
        gtk_widget_add_css_class(hlLbl, "dim-label")
        gtk_widget_set_hexpand(hlLbl, 1)
        gtk_label_set_xalign(engram_as_label(hlLbl), 0)
        gtk_box_append(engram_as_box(hlRow), hlLbl)
        for color in ["yellow", "green", "blue", "pink", "violet"] {
            let dot = gtk_button_new()!
            gtk_widget_add_css_class(dot, "engram-hl-dot")
            gtk_widget_add_css_class(dot, "engram-hl-dot-\(color)")
            gtk_widget_set_tooltip_text(dot, "Highlight (\(color.capitalized))")
            connectVoid(dot, signal: "clicked") { [weak self] in
                gtk_popover_popdown(engram_as_popover(pop))
                self?.sendFormatCommand("hl-\(color)")
            }
            gtk_box_append(engram_as_box(hlRow), dot)
        }
        gtk_box_append(engram_as_box(vbox), hlRow)

        gtk_box_append(engram_as_box(vbox), gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)!)

        // Block & Insert Actions
        let blocks: [(String, String)] = [
            ("Task Checklist", "task"),
            ("Bullet List", "bullet"),
            ("Numbered List", "ordered"),
            ("Blockquote", "quote"),
            ("Callout Card", "callout"),
            ("Code Block", "codeblock"),
            ("Table", "table"),
            ("Wiki-Link [[…]]", "wiki"),
            ("Link", "link"),
            ("Horizontal Rule", "hr"),
        ]
        for (title, cmd) in blocks {
            let btn = gtk_button_new_with_label(title)!
            gtk_widget_add_css_class(btn, "flat")
            if let ch = gtk_button_get_child(engram_as_button(btn)) {
                gtk_widget_set_halign(ch, GTK_ALIGN_START)
            }
            connectVoid(btn, signal: "clicked") { [weak self] in
                gtk_popover_popdown(engram_as_popover(pop))
                self?.sendFormatCommand(cmd)
            }
            gtk_box_append(engram_as_box(vbox), btn)
        }

        gtk_popover_set_child(engram_as_popover(pop), vbox)
        gtk_menu_button_set_popover(engram_as_menu_button(formatMenuButton), pop)
    }

    private func rebuildMoreMenuPopover() {
        let pop = gtk_popover_new()!
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)!
        engram_widget_set_margins(box, 6, 6, 6, 6)

        let entries: [(String, String, Bool)]
        if isLockedView {
            entries = [
                (activeNotePinned ? "Unpin" : "Pin", "toggle-pin", false),
                ("Archive / Unarchive", "toggle-archive", false),
                ("Move to Trash", "trash", true),
            ]
        } else {
            entries = [
                (activeNotePinned ? "Unpin" : "Pin", "toggle-pin", false),
                (activeNoteReadOnly ? "✓ Read-Only" : "Read-Only", "toggle-readonly", false),
                ("Add Property…", "add-property", false),
                ("Lock / Remove Lock", "toggle-lock", false),
                ("Duplicate", "duplicate", false),
                ("Copy Markdown", "copy-md", false),
                ("Copy HTML", "copy-html", false),
                ("Export…", "export", false),
                ("Archive / Unarchive", "toggle-archive", false),
                ("Move to Trash", "trash", true),
            ]
        }
        for (title, id, destructive) in entries {
            let btn = gtk_button_new_with_label(title)!
            gtk_widget_add_css_class(btn, "flat")
            if destructive { gtk_widget_add_css_class(btn, "destructive-action") }
            if let child = gtk_button_get_child(engram_as_button(btn)) {
                gtk_widget_set_halign(child, GTK_ALIGN_START)
            }
            connectVoid(btn, signal: "clicked") { [weak self] in
                gtk_popover_popdown(engram_as_popover(pop))
                if id == "add-property" {
                    self?.sendFormatCommand("add-property")
                } else {
                    self?.onMoreAction?(id)
                }
            }
            gtk_box_append(engram_as_box(box), btn)
        }

        gtk_popover_set_child(engram_as_popover(pop), box)
        gtk_menu_button_set_popover(engram_as_menu_button(moreMenuButton), pop)
    }

    // MARK: - WebKit Bridge

    private func registerWebBridge() {
        let box = StringBox { [weak self] jsonStr in
            self?.handleWebMessage(jsonStr)
        }
        let ptr = Unmanaged.passRetained(box as AnyObject).toOpaque()
        engram_webkit_register_bridge(webView, "engram", { cstr, raw in
            guard let cstr, let raw else { return }
            let b = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as! StringBox
            b.handler(String(cString: cstr))
        }, ptr, { raw in
            guard let raw else { return }
            Unmanaged<AnyObject>.fromOpaque(raw).release()
        })
    }

    private func handleWebMessage(_ jsonStr: String) {
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }

        switch type {
        case "ready":
            webReady = true
            pushThemeAndSettingsToWeb()
            if let comp = pendingCompletions {
                pendingCompletions = nil
                pushCompletionsToWeb(titles: comp.titles, tags: comp.tags)
            }
            if let pending = pendingLoadPayload {
                pendingLoadPayload = nil
                pushLoadNoteToWeb(id: pending.id, body: pending.body, readOnly: pending.readOnly, images: pending.images, focus: pending.focus)
            }

        case "bodyChanged":
            guard !isLockedView,
                  let noteId = obj["noteId"] as? String,
                  let body = obj["body"] as? String,
                  noteId == activeNoteID else { return }
            currentText = body
            parsedDoc = MarkdownParser().parse(body)
            onBodyChanged?(noteId, body)

        case "wikiClick":
            if let target = obj["target"] as? String, !target.isEmpty {
                let heading = (obj["heading"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                onWikiLinkActivated?(target, heading)
            }

        case "tagClick":
            if let tag = obj["tag"] as? String, !tag.isEmpty {
                onTagClicked?(tag)
            }

        case "linkClick":
            if let url = obj["url"] as? String,
               url.hasPrefix("http://") || url.hasPrefix("https://") || url.hasPrefix("mailto:") {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/xdg-open")
                proc.arguments = [url]
                try? proc.run()
            }

        case "copyText":
            if let text = obj["text"] as? String {
                engram_clipboard_set_text(root, text)
            }

        default:
            break
        }
    }

    private func wireSignals(unlockBtn: UnsafeMutablePointer<GtkWidget>, newNoteBtn: UnsafeMutablePointer<GtkWidget>) {
        connectVoid(layoutButton, signal: "clicked") { [weak self] in
            self?.onCycleLayoutRequested?()
        }
        connectVoid(backButton, signal: "clicked") { [weak self] in
            self?.onNavigateHistory?(-1)
        }
        connectVoid(forwardButton, signal: "clicked") { [weak self] in
            self?.onNavigateHistory?(1)
        }
        connectVoid(infoButton, signal: "clicked") { [weak self] in
            guard let self else { return }
            self.onShowInfoRequested?(self.infoButton)
        }
        connectVoid(newNoteBtn, signal: "clicked") { [weak self] in
            self?.onNewNoteRequested?()
        }
        let triggerUnlock = { [weak self] in
            guard let self, let noteID = self.activeNoteID else { return }
            let pw = gtk_editable_get_text(engram_as_editable(self.lockPasswordEntry)).map { String(cString: $0) } ?? ""
            self.onUnlockNoteRequested?(noteID, pw)
        }
        connectVoid(unlockBtn, signal: "clicked", triggerUnlock)
        connectVoid(lockPasswordEntry, signal: "activate", triggerUnlock)
    }

    // MARK: - Public API

    func setHistoryAvailability(canGoBack: Bool, canGoForward: Bool) {
        gtk_widget_set_sensitive(backButton, canGoBack ? 1 : 0)
        gtk_widget_set_sensitive(forwardButton, canGoForward ? 1 : 0)
    }

    private var textScale: Double = 1.0

    func applyTheme(_ newTheme: EngramTheme, typography newTypo: TypographySettings, textScale newTextScale: Double = 1.0) {
        theme = newTheme
        typography = newTypo
        textScale = min(max(newTextScale, 0.65), 2.5)
        engram_webkit_set_zoom_level(webView, textScale)
        let bg = ThemeCSS.rgbaComponents(newTheme.palette.editorBg)
        engram_webkit_set_bg_rgba(webView, bg.r, bg.g, bg.b, bg.a)
        if webReady {
            pushThemeAndSettingsToWeb()
        }
    }

    func updateCompletions(titles: [String], tags: [String]) {
        if webReady {
            pushCompletionsToWeb(titles: titles, tags: tags)
        } else {
            pendingCompletions = (titles, tags)
        }
    }

    func showEmptyState() {
        activeNoteID = nil
        isLockedView = false
        pendingLoadPayload = nil
        currentText = ""
        parsedDoc = ParsedDocument()
        if webReady {
            engram_webkit_eval_js(webView, "window.engram && window.engram.clearDocument();")
        }
        gtk_stack_set_visible_child_name(engram_as_stack(contentStack), "empty")
        gtk_widget_set_sensitive(formatMenuButton, 0)
        gtk_widget_set_sensitive(infoButton, 0)
        gtk_widget_set_sensitive(moreMenuButton, 0)
    }

    func showLockedState(noteID: String, hint: String?, error: String? = nil) {
        activeNoteID = noteID
        isLockedView = true
        pendingLoadPayload = nil
        currentText = ""
        parsedDoc = ParsedDocument()
        if webReady {
            engram_webkit_eval_js(webView, "window.engram && window.engram.clearDocument();")
        }
        rebuildMoreMenuPopover()
        gtk_editable_set_text(engram_as_editable(lockPasswordEntry), "")
        if let hint, !hint.isEmpty {
            gtk_label_set_text(engram_as_label(lockHintLabel), "Hint: \(hint)")
            gtk_widget_set_visible(lockHintLabel, 1)
        } else {
            gtk_widget_set_visible(lockHintLabel, 0)
        }
        if let error, !error.isEmpty {
            gtk_label_set_text(engram_as_label(lockErrorLabel), error)
            gtk_widget_set_visible(lockErrorLabel, 1)
        } else {
            gtk_widget_set_visible(lockErrorLabel, 0)
        }
        gtk_stack_set_visible_child_name(engram_as_stack(contentStack), "locked")
        gtk_widget_set_sensitive(formatMenuButton, 0)
        gtk_widget_set_sensitive(infoButton, 0)
        gtk_widget_set_sensitive(moreMenuButton, 1)
        _ = gtk_widget_grab_focus(lockPasswordEntry)
    }

    func loadNote(id: String, body: String, pinned: Bool, readOnly: Bool, images: [String: String] = [:], focusEditor: Bool = false) {
        activeNoteID = id
        activeNotePinned = pinned
        activeNoteReadOnly = readOnly
        isLockedView = false
        currentText = body
        parsedDoc = MarkdownParser().parse(body)
        rebuildMoreMenuPopover()

        gtk_stack_set_visible_child_name(engram_as_stack(contentStack), "editor")
        gtk_widget_set_sensitive(formatMenuButton, readOnly ? 0 : 1)
        gtk_widget_set_sensitive(infoButton, 1)
        gtk_widget_set_sensitive(moreMenuButton, 1)

        if webReady {
            pushLoadNoteToWeb(id: id, body: body, readOnly: readOnly, images: images, focus: focusEditor)
        } else {
            pendingLoadPayload = (id, body, readOnly, images, focusEditor)
        }
        if focusEditor {
            _ = gtk_widget_grab_focus(webView)
        }
    }

    func updatePinned(_ pinned: Bool) {
        activeNotePinned = pinned
        rebuildMoreMenuPopover()
    }

    func currentBody() -> String { currentText }
    func currentParsedDocument() -> ParsedDocument { parsedDoc }

    func scrollToLine(_ lineIndex: Int) {
        guard webReady else { return }
        engram_webkit_eval_js(webView, "window.engram && window.engram.scrollToLine(\(lineIndex));")
    }

    func sendFormatCommand(_ cmd: String) {
        guard webReady, !isLockedView, let jsArg = jsonLiteral(cmd) else { return }
        engram_webkit_eval_js(webView, "window.engram && window.engram.applyFormat(\(jsArg));")
    }

    func flushPendingSave() {
        guard webReady, !isLockedView else { return }
        engram_webkit_eval_js(webView, "window.engram && window.engram.flushNow();")
    }

    // MARK: - JS Dispatch Helpers

    private func pushThemeAndSettingsToWeb() {
        engram_webkit_set_zoom_level(webView, textScale)
        let p = theme.palette
        let bodyFont = "\"\(typography.bodyFontName)\", \"Adwaita Sans\", \"Inter\", \"Noto Sans\", system-ui, sans-serif"
        let headingFont = "\"\(typography.headingFontName)\", \"Adwaita Sans\", \"Inter\", \"Noto Sans\", system-ui, sans-serif"
        let monoFont = "\"\(typography.codeFontName)\", \"JetBrainsMono Nerd Font\", \"Adwaita Mono\", monospace"

        let vars: [String: String] = [
            "--bg": ThemeCSS.cssColor(p.editorBg),
            "--list-bg": ThemeCSS.cssColor(p.listBg),
            "--text": ThemeCSS.cssColor(p.text),
            "--dim": ThemeCSS.cssColor(p.dimText),
            "--syn": ThemeCSS.cssColor(p.syntaxMarker),
            "--heading": ThemeCSS.cssColor(p.heading),
            "--accent": ThemeCSS.cssColor(p.accent),
            "--link": ThemeCSS.cssColor(p.link),
            "--code-bg": ThemeCSS.cssColor(p.codeBg),
            "--code-fg": ThemeCSS.cssColor(p.codeFg),
            "--tag-bg": ThemeCSS.cssColor(p.tagBg),
            "--tag-fg": ThemeCSS.cssColor(p.tagFg),
            "--quote-bar": ThemeCSS.cssColor(p.quoteBar),
            "--quote-text": ThemeCSS.cssColor(p.quoteText),
            "--selection": ThemeCSS.cssColor(p.textSelectionBg),
            "--hairline": ThemeCSS.cssColor(p.hairline),
            "--syn-kw": ThemeCSS.cssColor(p.synKeyword),
            "--syn-str": ThemeCSS.cssColor(p.synString),
            "--syn-num": ThemeCSS.cssColor(p.synNumber),
            "--syn-cmt": ThemeCSS.cssColor(p.synComment),
            "--syn-type": ThemeCSS.cssColor(p.synType),
            "--syn-fn": ThemeCSS.cssColor(p.synFunction),
            "--hl-yellow": ThemeCSS.cssColor(p.hlYellow),
            "--hl-green": ThemeCSS.cssColor(p.hlGreen),
            "--hl-blue": ThemeCSS.cssColor(p.hlBlue),
            "--hl-pink": ThemeCSS.cssColor(p.hlPink),
            "--hl-violet": ThemeCSS.cssColor(p.hlViolet),
            "--danger": ThemeCSS.cssColor(p.danger),
            "--warning": ThemeCSS.cssColor(p.warning),
            "--success": ThemeCSS.cssColor(p.success),
            "--font-body": bodyFont,
            "--font-heading": headingFont,
            "--font-mono": monoFont,
            "--font-size": "\(typography.fontSize)px",
            "--line-height": "\(typography.lineHeightMultiple)",
            "--max-width": "\(Int(typography.maxLineWidth))px",
        ]

        let opts: [String: Any] = [
            "markupMode": typography.markupMode.rawValue,
            "autoSortTodos": typography.autoSortCompletedTodos,
        ]

        if let varsJS = jsonLiteral(vars), let optsJS = jsonLiteral(opts) {
            engram_webkit_eval_js(webView, "window.engram && (window.engram.setTheme(\(varsJS)), window.engram.setSettings(\(optsJS)));")
        }
    }

    private func pushCompletionsToWeb(titles: [String], tags: [String]) {
        if let tJS = jsonLiteral(titles), let gJS = jsonLiteral(tags) {
            engram_webkit_eval_js(webView, "window.engram && window.engram.setCompletions(\(tJS), \(gJS));")
        }
    }

    private func pushLoadNoteToWeb(id: String, body: String, readOnly: Bool, images: [String: String], focus: Bool) {
        let payload: [String: Any] = [
            "id": id,
            "body": body,
            "readOnly": readOnly,
            "images": images,
            "focusEditor": focus,
        ]
        if let js = jsonLiteral(payload) {
            engram_webkit_eval_js(webView, "window.engram && window.engram.loadNote(\(js));")
        }
    }

    private func jsonLiteral(_ value: Any) -> String? {
        if let str = value as? String {
            guard let data = try? JSONEncoder().encode(str) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: []),
              let str = String(data: data, encoding: .utf8) else { return nil }
        return str
    }
}
