import Foundation
import CAdwaita
import EngramCore

/// Apple-matched note list pane:
/// Section Title dropdown (Sort + Density + Show Tags), subtle monochrome New Note button,
/// sleek search bar with live `@` operator chips, and refined note cards with accent bar & inset hairlines.
final class NoteListView {
    let root: UnsafeMutablePointer<GtkWidget>
    let sectionMenuButton: UnsafeMutablePointer<GtkWidget>
    let sectionTitleLabel: UnsafeMutablePointer<GtkWidget>
    let searchEntry: UnsafeMutablePointer<GtkWidget>
    let operatorBar: UnsafeMutablePointer<GtkWidget>
    let newNoteButton: UnsafeMutablePointer<GtkWidget>
    let emptyTrashButton: UnsafeMutablePointer<GtkWidget>
    let listBox: UnsafeMutablePointer<GtkWidget>

    private var summaries: [NoteSummary] = []
    private var selectedNoteID: String? = nil
    private var density: NoteListDensity = .comfortable
    private var sortOrder: NoteSortOrder = .modifiedDescending
    private var showTags: Bool = true
    private var isReloading = false
    private var searchTimerID: guint = 0

    private static let searchOperators = [
        "@todo", "@done", "@untagged", "@pinned", "@locked", "@today", "@code", "@wikilinks"
    ]

    var onSelectNote: ((String) -> Void)?
    var onNewNote: (() -> Void)?
    var onSearchChanged: ((String) -> Void)?
    var onSortOrderChanged: ((NoteSortOrder) -> Void)?
    var onDensityChanged: ((NoteListDensity) -> Void)?
    var onToggleShowTags: ((Bool) -> Void)?
    var onEmptyTrash: (() -> Void)?
    var onNoteContextAction: ((String, String) -> Void)?

    init() {
        root = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
        gtk_widget_add_css_class(root, "engram-notelist")
        gtk_widget_set_size_request(root, 240, -1)

        // Header bar: Section Title Dropdown (left) + quiet monochrome Compose icon (right)
        let header = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4)!
        gtk_widget_add_css_class(header, "engram-notelist-header")

        sectionMenuButton = gtk_menu_button_new()
        gtk_widget_add_css_class(sectionMenuButton, "engram-section-menu")
        gtk_widget_set_valign(sectionMenuButton, GTK_ALIGN_CENTER)

        let titleRow = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 5)!
        sectionTitleLabel = gtk_label_new("Notes")
        gtk_widget_add_css_class(sectionTitleLabel, "engram-section-title")
        gtk_label_set_xalign(engram_as_label(sectionTitleLabel), 0)
        gtk_label_set_ellipsize(engram_as_label(sectionTitleLabel), PANGO_ELLIPSIZE_END)
        gtk_box_append(engram_as_box(titleRow), sectionTitleLabel)

        let chev = gtk_image_new_from_icon_name("engram-chevron-down-symbolic")!
        gtk_image_set_pixel_size(engram_as_image(chev), 12)
        gtk_widget_add_css_class(chev, "engram-section-chevron")
        gtk_box_append(engram_as_box(titleRow), chev)
        gtk_menu_button_set_child(engram_as_menu_button(sectionMenuButton), titleRow)
        gtk_box_append(engram_as_box(header), sectionMenuButton)

        let spacer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_widget_set_hexpand(spacer, 1)
        gtk_box_append(engram_as_box(header), spacer)

        emptyTrashButton = gtk_button_new_with_label("Empty")
        gtk_widget_add_css_class(emptyTrashButton, "flat")
        gtk_widget_add_css_class(emptyTrashButton, "destructive-action")
        gtk_widget_set_valign(emptyTrashButton, GTK_ALIGN_CENTER)
        gtk_widget_set_visible(emptyTrashButton, 0)
        gtk_box_append(engram_as_box(header), emptyTrashButton)

        newNoteButton = gtk_button_new_from_icon_name("engram-compose-symbolic")
        gtk_widget_add_css_class(newNoteButton, "engram-toolbar-icon")
        gtk_widget_set_valign(newNoteButton, GTK_ALIGN_CENTER)
        gtk_widget_set_tooltip_text(newNoteButton, "New Note (Ctrl+N)")
        gtk_box_append(engram_as_box(header), newNoteButton)

        gtk_box_append(engram_as_box(root), header)

        // Sleek Search field
        let searchWrap = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_widget_add_css_class(searchWrap, "engram-search-wrap")

        searchEntry = gtk_search_entry_new()
        gtk_widget_add_css_class(searchEntry, "engram-search-entry")
        gtk_widget_set_hexpand(searchEntry, 1)
        gtk_search_entry_set_placeholder_text(engram_as_search_entry(searchEntry), "Search")
        gtk_box_append(engram_as_box(searchWrap), searchEntry)
        gtk_box_append(engram_as_box(root), searchWrap)

        // Live `@` search operator suggestions (hidden unless typing `@`)
        operatorBar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4)
        gtk_widget_add_css_class(operatorBar, "engram-op-bar")
        gtk_widget_set_visible(operatorBar, 0)
        gtk_box_append(engram_as_box(root), operatorBar)

        // Scrollable note cards
        let scroll = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(engram_as_scrolled_window(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_widget_set_vexpand(scroll, 1)

        listBox = gtk_list_box_new()
        gtk_list_box_set_selection_mode(engram_as_list_box(listBox), GTK_SELECTION_SINGLE)
        gtk_list_box_set_activate_on_single_click(engram_as_list_box(listBox), 1)
        gtk_scrolled_window_set_child(engram_as_scrolled_window(scroll), listBox)
        gtk_box_append(engram_as_box(root), scroll)

        rebuildSectionMenuPopover()
        wireSignals()
    }

    private func rebuildSectionMenuPopover() {
        let pop = gtk_popover_new()!
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)!
        engram_widget_set_margins(box, 8, 8, 8, 8)

        let sortHdr = gtk_label_new("Sort By")!
        gtk_widget_add_css_class(sortHdr, "dim-label")
        gtk_label_set_xalign(engram_as_label(sortHdr), 0)
        engram_widget_set_margins(sortHdr, 2, 4, 8, 8)
        gtk_box_append(engram_as_box(box), sortHdr)

        for order in NoteSortOrder.allCases {
            let prefix = (order == sortOrder) ? "✓ " : "    "
            let btn = gtk_button_new_with_label("\(prefix)\(order.label)")!
            gtk_widget_add_css_class(btn, "flat")
            if let ch = gtk_button_get_child(engram_as_button(btn)) {
                gtk_widget_set_halign(ch, GTK_ALIGN_START)
            }
            connectVoid(btn, signal: "clicked") { [weak self] in
                gtk_popover_popdown(engram_as_popover(pop))
                self?.sortOrder = order
                self?.rebuildSectionMenuPopover()
                self?.onSortOrderChanged?(order)
            }
            gtk_box_append(engram_as_box(box), btn)
        }

        gtk_box_append(engram_as_box(box), gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)!)

        let prevHdr = gtk_label_new("Preview")!
        gtk_widget_add_css_class(prevHdr, "dim-label")
        gtk_label_set_xalign(engram_as_label(prevHdr), 0)
        engram_widget_set_margins(prevHdr, 6, 4, 8, 8)
        gtk_box_append(engram_as_box(box), prevHdr)

        for d in NoteListDensity.allCases {
            let prefix = (d == density) ? "✓ " : "    "
            let btn = gtk_button_new_with_label("\(prefix)\(d.label)")!
            gtk_widget_add_css_class(btn, "flat")
            if let ch = gtk_button_get_child(engram_as_button(btn)) {
                gtk_widget_set_halign(ch, GTK_ALIGN_START)
            }
            connectVoid(btn, signal: "clicked") { [weak self] in
                gtk_popover_popdown(engram_as_popover(pop))
                self?.density = d
                self?.rebuildSectionMenuPopover()
                self?.onDensityChanged?(d)
            }
            gtk_box_append(engram_as_box(box), btn)
        }

        gtk_box_append(engram_as_box(box), gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)!)

        let tagPrefix = showTags ? "✓ " : "    "
        let tagsBtn = gtk_button_new_with_label("\(tagPrefix)Show Tags")!
        gtk_widget_add_css_class(tagsBtn, "flat")
        if let ch = gtk_button_get_child(engram_as_button(tagsBtn)) {
            gtk_widget_set_halign(ch, GTK_ALIGN_START)
        }
        connectVoid(tagsBtn, signal: "clicked") { [weak self] in
            guard let self else { return }
            gtk_popover_popdown(engram_as_popover(pop))
            self.showTags.toggle()
            self.rebuildSectionMenuPopover()
            self.onToggleShowTags?(self.showTags)
        }
        gtk_box_append(engram_as_box(box), tagsBtn)

        gtk_popover_set_child(engram_as_popover(pop), box)
        gtk_menu_button_set_popover(engram_as_menu_button(sectionMenuButton), pop)
    }

    private func wireSignals() {
        connectVoid(newNoteButton, signal: "clicked") { [weak self] in
            self?.onNewNote?()
        }
        connectVoid(emptyTrashButton, signal: "clicked") { [weak self] in
            self?.onEmptyTrash?()
        }
        connectVoid(searchEntry, signal: "search-changed") { [weak self] in
            guard let self else { return }
            let text = gtk_editable_get_text(engram_as_editable(self.searchEntry)).map { String(cString: $0) } ?? ""
            self.updateOperatorSuggestions(for: text)

            if self.searchTimerID != 0 {
                g_source_remove(self.searchTimerID)
                self.searchTimerID = 0
            }
            self.searchTimerID = scheduleGTKTimeout(ms: 100) { [weak self] in
                guard let self else { return }
                self.searchTimerID = 0
                let cur = gtk_editable_get_text(engram_as_editable(self.searchEntry)).map { String(cString: $0) } ?? ""
                self.onSearchChanged?(cur)
            }
        }
        connectPtr(listBox, signal: "row-activated") { [weak self] rowPtr in
            guard let self, !self.isReloading, let rowPtr else { return }
            let idx = Int(gtk_list_box_row_get_index(engram_as_list_box_row(rowPtr)))
            guard idx >= 0, idx < self.summaries.count else { return }
            let id = self.summaries[idx].id
            self.selectedNoteID = id
            self.onSelectNote?(id)
        }
    }

    private func updateOperatorSuggestions(for text: String) {
        engram_box_remove_all(engram_as_box(operatorBar))
        guard let lastTok = text.split(separator: " ", omittingEmptySubsequences: false).last,
              lastTok.hasPrefix("@") else {
            gtk_widget_set_visible(operatorBar, 0)
            return
        }
        let q = String(lastTok).lowercased()
        let matches = Self.searchOperators.filter { $0.hasPrefix(q) && $0 != q }.prefix(4)
        guard !matches.isEmpty else {
            gtk_widget_set_visible(operatorBar, 0)
            return
        }
        for op in matches {
            let btn = gtk_button_new_with_label(op)!
            gtk_widget_add_css_class(btn, "engram-op-chip")
            connectVoid(btn, signal: "clicked") { [weak self] in
                guard let self else { return }
                var parts = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
                if !parts.isEmpty { parts[parts.count - 1] = op }
                else { parts = [op] }
                let next = parts.joined(separator: " ") + " "
                gtk_editable_set_text(engram_as_editable(self.searchEntry), next)
                gtk_editable_set_position(engram_as_editable(self.searchEntry), -1)
            }
            gtk_box_append(engram_as_box(operatorBar), btn)
        }
        gtk_widget_set_visible(operatorBar, 1)
    }

    func focusSearch() {
        _ = gtk_widget_grab_focus(searchEntry)
    }

    func setHeader(section: LibrarySection, count: Int) {
        gtk_label_set_text(engram_as_label(sectionTitleLabel), section.title)
        gtk_widget_set_visible(emptyTrashButton, (section == .trash && count > 0) ? 1 : 0)
    }

    func configure(density: NoteListDensity, sortOrder: NoteSortOrder, showTags: Bool) {
        self.density = density
        self.sortOrder = sortOrder
        self.showTags = showTags
        rebuildSectionMenuPopover()
    }

    func reload(summaries newSummaries: [NoteSummary], selectedID: String?, inTrash: Bool) {
        isReloading = true
        defer { isReloading = false }

        summaries = newSummaries
        selectedNoteID = selectedID
        _ = engram_list_box_remove_all(engram_as_list_box(listBox))

        var selIndex: Int32 = -1

        for (index, item) in newSummaries.enumerated() {
            let row = gtk_list_box_row_new()!
            let outerVBox = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!

            let hwrap = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!

            // Crisp 3px left accent capsule (visible on selected card via CSS)
            let bar = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
            gtk_widget_add_css_class(bar, "engram-card-bar")
            gtk_box_append(engram_as_box(hwrap), bar)

            let card = gtk_box_new(GTK_ORIENTATION_VERTICAL, density == .compact ? 3 : 4)!
            gtk_widget_add_css_class(card, "engram-card-inner")
            gtk_widget_set_hexpand(card, 1)

            // Title row
            let top = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
            let titleLbl = gtk_label_new(item.displayTitle)!
            gtk_widget_add_css_class(titleLbl, "engram-card-title")
            gtk_label_set_xalign(engram_as_label(titleLbl), 0)
            gtk_label_set_ellipsize(engram_as_label(titleLbl), PANGO_ELLIPSIZE_END)
            gtk_widget_set_hexpand(titleLbl, 1)
            gtk_box_append(engram_as_box(top), titleLbl)

            if item.pinned || item.pinnedInScope {
                let pinIcon = gtk_image_new_from_icon_name("engram-pin-symbolic")!
                gtk_image_set_pixel_size(engram_as_image(pinIcon), 12)
                gtk_widget_add_css_class(pinIcon, "engram-card-pin")
                gtk_box_append(engram_as_box(top), pinIcon)
            }
            if item.locked {
                let lockIcon = gtk_image_new_from_icon_name("engram-locked-symbolic")!
                gtk_image_set_pixel_size(engram_as_image(lockIcon), 11)
                gtk_widget_add_css_class(lockIcon, "engram-card-lock")
                gtk_box_append(engram_as_box(top), lockIcon)
            }
            gtk_box_append(engram_as_box(card), top)

            // Snippet
            if density != .compact {
                let snippetText = item.locked ? "Encrypted note" : item.snippet
                if !snippetText.isEmpty {
                    let snip = gtk_label_new(snippetText)!
                    gtk_widget_add_css_class(snip, "engram-card-snippet")
                    gtk_label_set_xalign(engram_as_label(snip), 0)
                    gtk_label_set_wrap(engram_as_label(snip), 1)
                    gtk_label_set_lines(engram_as_label(snip), density == .expanded ? 3 : 2)
                    gtk_label_set_ellipsize(engram_as_label(snip), PANGO_ELLIPSIZE_END)
                    gtk_box_append(engram_as_box(card), snip)
                }
            }

            // Quiet metadata footer (matching Apple NoteRowCard)
            let meta = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 7)!
            let dateLbl = gtk_label_new(RelativeDateFormatter.shortRelative(item.modifiedAt))!
            gtk_widget_add_css_class(dateLbl, "engram-card-date")
            gtk_box_append(engram_as_box(meta), dateLbl)

            if !item.locked && item.totalTodos > 0 {
                let glyph = todoRingGlyph(done: item.todoDone, total: item.totalTodos)
                let todoLbl = gtk_label_new("\(glyph) \(item.todoDone)/\(item.totalTodos)")!
                gtk_widget_add_css_class(todoLbl, "engram-card-todo")
                gtk_box_append(engram_as_box(meta), todoLbl)
            }

            if showTags && density != .compact && !item.locked {
                for tag in item.tags.prefix(2) {
                    let tagLbl = gtk_label_new("#\(tag)")!
                    gtk_widget_add_css_class(tagLbl, "engram-card-tag")
                    gtk_label_set_ellipsize(engram_as_label(tagLbl), PANGO_ELLIPSIZE_END)
                    gtk_box_append(engram_as_box(meta), tagLbl)
                }
            }
            gtk_box_append(engram_as_box(card), meta)

            gtk_box_append(engram_as_box(hwrap), card)
            gtk_box_append(engram_as_box(outerVBox), hwrap)

            // Subtle inset divider between unselected notes
            if index + 1 < newSummaries.count {
                let div = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
                gtk_widget_add_css_class(div, "engram-card-divider")
                gtk_box_append(engram_as_box(outerVBox), div)
            }

            let rclick = gtk_gesture_click_new()!
            gtk_gesture_single_set_button(engram_as_gesture_single(rawPtr(rclick)), 3)
            let noteSummary = item
            connectClickPressed(rclick) { [weak self] _, x, y in
                self?.showCardContextMenu(on: row, x: Int32(x), y: Int32(y), note: noteSummary, inTrash: inTrash)
            }
            gtk_widget_add_controller(row, engram_as_event_controller(rawPtr(rclick)))

            gtk_list_box_row_set_child(engram_as_list_box_row(row), outerVBox)
            gtk_list_box_append(engram_as_list_box(listBox), row)

            if item.id == selectedID {
                selIndex = Int32(index)
            }
        }

        if selIndex >= 0, let row = gtk_list_box_get_row_at_index(engram_as_list_box(listBox), selIndex) {
            gtk_list_box_select_row(engram_as_list_box(listBox), row)
        }
    }

    private func todoRingGlyph(done: Int, total: Int) -> String {
        guard total > 0 else { return "○" }
        let ratio = Double(done) / Double(total)
        if ratio <= 0 { return "○" }
        if ratio < 0.35 { return "◔" }
        if ratio < 0.65 { return "◑" }
        if ratio < 1.0 { return "◕" }
        return "●"
    }

    private func showCardContextMenu(on widget: UnsafeMutablePointer<GtkWidget>, x: Int32, y: Int32, note: NoteSummary, inTrash: Bool) {
        let pop = gtk_popover_new()!
        gtk_widget_set_parent(pop, widget)
        gtk_popover_set_has_arrow(engram_as_popover(pop), 0)
        engram_popover_set_pointing_xy(engram_as_popover(pop), x, y)

        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)!
        engram_widget_set_margins(box, 4, 4, 4, 4)

        let items: [(String, String, Bool)]
        if inTrash {
            items = [
                ("Restore Note", "restore", false),
                ("Delete Permanently", "delete-permanently", true),
            ]
        } else {
            items = [
                (note.pinned ? "Unpin" : "Pin", "toggle-pin", false),
                ("Duplicate", "duplicate", false),
                (note.locked ? "Remove Lock" : "Lock", "toggle-lock", false),
                (note.archived ? "Unarchive" : "Archive", "toggle-archive", false),
                ("Export…", "export", false),
                ("Move to Trash", "trash", true),
            ]
        }

        for (title, action, destructive) in items {
            let btn = gtk_button_new_with_label(title)!
            gtk_widget_add_css_class(btn, "flat")
            if destructive { gtk_widget_add_css_class(btn, "destructive-action") }
            if let ch = gtk_button_get_child(engram_as_button(btn)) {
                gtk_widget_set_halign(ch, GTK_ALIGN_START)
            }
            let nid = note.id
            connectVoid(btn, signal: "clicked") { [weak self] in
                gtk_popover_popdown(engram_as_popover(pop))
                self?.onNoteContextAction?(action, nid)
            }
            gtk_box_append(engram_as_box(box), btn)
        }

        gtk_popover_set_child(engram_as_popover(pop), box)
        connectVoid(pop, signal: "closed") {
            gtk_widget_unparent(pop)
        }
        gtk_popover_popup(engram_as_popover(pop))
    }
}
