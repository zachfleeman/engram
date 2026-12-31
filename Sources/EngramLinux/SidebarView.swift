import Foundation
import CAdwaita
import EngramCore

/// Apple-matched quiet dark/themed navigation sidebar:
/// collapsible `Notes` row with nested smart subsections, hover-only counts, nested `#tag` tree, Archive & Trash.
final class SidebarView {
    let root: UnsafeMutablePointer<GtkWidget>
    let listBox: UnsafeMutablePointer<GtkWidget>
    let syncButton: UnsafeMutablePointer<GtkWidget>
    let settingsButton: UnsafeMutablePointer<GtkWidget>
    let syncStatusLabel: UnsafeMutablePointer<GtkWidget>

    private enum RowItem: Equatable {
        case spacer
        case section(LibrarySection)
        case tag(String)
    }

    private var rows: [RowItem] = []
    private var expandedTags: Set<String> = []
    private var isNotesExpanded: Bool = true
    private var activeSection: LibrarySection = .notes
    private var lastCounts: SectionCounts = SectionCounts()
    private var lastTagTree: [TagTreeNode] = []
    private var isReloading = false

    var onSelectSection: ((LibrarySection) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onSyncNow: (() -> Void)?
    var onTagAction: ((String, String) -> Void)?

    init() {
        root = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
        gtk_widget_add_css_class(root, "engram-sidebar")
        gtk_widget_set_size_request(root, 195, -1)

        // Scrollable navigation list (no redundant brand header or uppercase divider labels)
        let scroll = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(engram_as_scrolled_window(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_widget_set_vexpand(scroll, 1)

        listBox = gtk_list_box_new()
        gtk_list_box_set_selection_mode(engram_as_list_box(listBox), GTK_SELECTION_SINGLE)
        gtk_list_box_set_activate_on_single_click(engram_as_list_box(listBox), 1)
        gtk_scrolled_window_set_child(engram_as_scrolled_window(scroll), listBox)
        gtk_box_append(engram_as_box(root), scroll)

        // Subtle monochrome footer bar (Sync + Preferences)
        let footer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4)!
        gtk_widget_add_css_class(footer, "engram-sidebar-footer")

        syncButton = gtk_button_new_from_icon_name("engram-sync-symbolic")
        gtk_widget_add_css_class(syncButton, "flat")
        gtk_widget_set_valign(syncButton, GTK_ALIGN_CENTER)
        gtk_widget_set_tooltip_text(syncButton, "Sync Now (Ctrl+Shift+R)")
        gtk_box_append(engram_as_box(footer), syncButton)

        syncStatusLabel = gtk_label_new("")
        gtk_widget_add_css_class(syncStatusLabel, "engram-sidebar-sync-lbl")
        gtk_label_set_xalign(engram_as_label(syncStatusLabel), 0)
        gtk_label_set_ellipsize(engram_as_label(syncStatusLabel), PANGO_ELLIPSIZE_END)
        gtk_widget_set_hexpand(syncStatusLabel, 1)
        gtk_box_append(engram_as_box(footer), syncStatusLabel)

        settingsButton = gtk_button_new_from_icon_name("engram-settings-symbolic")
        gtk_widget_add_css_class(settingsButton, "flat")
        gtk_widget_set_valign(settingsButton, GTK_ALIGN_CENTER)
        gtk_widget_set_tooltip_text(settingsButton, "Preferences (Ctrl+,)")
        gtk_box_append(engram_as_box(footer), settingsButton)

        gtk_box_append(engram_as_box(root), footer)

        // Only fire selection when user explicitly activates/selects a valid row (never on focus-in bounce!)
        connectPtr(listBox, signal: "row-activated") { [weak self] rowPtr in
            guard let self, !self.isReloading, let rowPtr else { return }
            let idx = Int(gtk_list_box_row_get_index(engram_as_list_box_row(rowPtr)))
            guard idx >= 0, idx < self.rows.count else { return }
            switch self.rows[idx] {
            case .spacer:
                return
            case let .section(sec):
                guard sec != self.activeSection else { return }
                self.activeSection = sec
                self.onSelectSection?(sec)
            case let .tag(path):
                let next: LibrarySection = .tag(path)
                guard next != self.activeSection else { return }
                self.activeSection = next
                self.onSelectSection?(next)
            }
        }

        connectVoid(settingsButton, signal: "clicked") { [weak self] in
            self?.onOpenSettings?()
        }
        connectVoid(syncButton, signal: "clicked") { [weak self] in
            self?.onSyncNow?()
        }
    }

    func setSyncStatus(_ text: String) {
        gtk_label_set_text(engram_as_label(syncStatusLabel), text)
    }

    func reload(counts: SectionCounts, tagTree: [TagTreeNode], selected: LibrarySection) {
        isReloading = true
        defer { isReloading = false }

        lastCounts = counts
        lastTagTree = tagTree
        activeSection = selected
        rows.removeAll()
        _ = engram_list_box_remove_all(engram_as_list_box(listBox))

        var selectedIndex: Int32 = -1

        func appendSpacer() {
            let row = gtk_list_box_row_new()!
            gtk_widget_add_css_class(row, "engram-spacer-row")
            gtk_list_box_row_set_selectable(engram_as_list_box_row(row), 0)
            gtk_list_box_row_set_activatable(engram_as_list_box_row(row), 0)
            let box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
            gtk_widget_set_size_request(box, -1, 10)
            gtk_list_box_row_set_child(engram_as_list_box_row(row), box)
            gtk_list_box_append(engram_as_list_box(listBox), row)
            rows.append(.spacer)
        }

        func appendSectionRow(
            _ section: LibrarySection,
            title: String,
            iconName: String,
            count: Int,
            indent: Int32 = 0,
            withDisclosure: Bool = false,
            isExpanded: Bool = false,
            onToggleDisclosure: (() -> Void)? = nil
        ) {
            let row = gtk_list_box_row_new()!
            let hbox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 7)!
            if indent > 0 {
                gtk_widget_set_margin_start(hbox, indent)
            }

            if withDisclosure {
                let chev = gtk_button_new_from_icon_name(isExpanded ? "engram-chevron-down-symbolic" : "engram-chevron-right-symbolic")!
                gtk_widget_add_css_class(chev, "flat")
                gtk_widget_add_css_class(chev, "engram-chevron-btn")
                gtk_widget_set_valign(chev, GTK_ALIGN_CENTER)
                connectVoid(chev, signal: "clicked") { onToggleDisclosure?() }
                gtk_box_append(engram_as_box(hbox), chev)
            } else if indent == 0 {
                let pad = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
                gtk_widget_set_size_request(pad, 16, 1)
                gtk_box_append(engram_as_box(hbox), pad)
            }

            let icon = gtk_image_new_from_icon_name(iconName)!
            gtk_image_set_pixel_size(engram_as_image(icon), indent > 0 ? 13 : 14)
            gtk_widget_add_css_class(icon, "engram-sidebar-icon")
            gtk_box_append(engram_as_box(hbox), icon)

            let lbl = gtk_label_new(title)!
            gtk_widget_add_css_class(lbl, indent > 0 ? "engram-sidebar-sublabel" : "engram-sidebar-label")
            gtk_label_set_xalign(engram_as_label(lbl), 0)
            gtk_widget_set_hexpand(lbl, 1)
            gtk_box_append(engram_as_box(hbox), lbl)

            if count > 0 {
                let cnt = gtk_label_new("\(count)")!
                gtk_widget_add_css_class(cnt, "engram-sidebar-count")
                gtk_box_append(engram_as_box(hbox), cnt)
            }

            gtk_list_box_row_set_child(engram_as_list_box_row(row), hbox)
            gtk_list_box_append(engram_as_list_box(listBox), row)

            let idx = Int32(rows.count)
            rows.append(.section(section))
            if section == selected {
                selectedIndex = idx
            }
        }

        // Collapsible Notes + Smart Subsections (matching Apple SidebarView)
        let hasSubsections = counts.untagged > 0 || counts.todo > 0 || counts.today > 0 || counts.locked > 0
        appendSectionRow(
            .notes,
            title: "Notes",
            iconName: "engram-notes-symbolic",
            count: counts.notes,
            indent: 0,
            withDisclosure: hasSubsections,
            isExpanded: isNotesExpanded,
            onToggleDisclosure: { [weak self] in
                guard let self else { return }
                self.isNotesExpanded.toggle()
                self.reload(counts: self.lastCounts, tagTree: self.lastTagTree, selected: self.activeSection)
            }
        )

        if isNotesExpanded {
            if counts.untagged > 0 || selected == .untagged {
                appendSectionRow(.untagged, title: "Untagged", iconName: "engram-untagged-symbolic", count: counts.untagged, indent: 26)
            }
            if counts.todo > 0 || selected == .todo {
                appendSectionRow(.todo, title: "Todo", iconName: "engram-todo-symbolic", count: counts.todo, indent: 26)
            }
            if counts.today > 0 || selected == .today {
                appendSectionRow(.today, title: "Today", iconName: "engram-today-symbolic", count: counts.today, indent: 26)
            }
            if counts.locked > 0 || selected == .locked {
                appendSectionRow(.locked, title: "Locked", iconName: "engram-locked-symbolic", count: counts.locked, indent: 26)
            }
        }

        // Nested Tags (no loud uppercase header, just clean spacing like Apple)
        if !tagTree.isEmpty {
            appendSpacer()

            if case let .tag(selPath) = selected {
                let parts = selPath.split(separator: "/").map(String.init)
                var accum = ""
                for (i, part) in parts.enumerated() where i < parts.count - 1 {
                    accum = i == 0 ? part : "\(accum)/\(part)"
                    expandedTags.insert(accum)
                }
            }

            func appendTagNode(_ node: TagTreeNode, depth: Int) {
                let row = gtk_list_box_row_new()!
                let hbox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4)!
                gtk_widget_set_margin_start(hbox, Int32(depth * 14))

                if !node.children.isEmpty {
                    let isExpanded = expandedTags.contains(node.path)
                    let chevron = gtk_button_new_from_icon_name(isExpanded ? "engram-chevron-down-symbolic" : "engram-chevron-right-symbolic")!
                    gtk_widget_add_css_class(chevron, "flat")
                    gtk_widget_add_css_class(chevron, "engram-chevron-btn")
                    gtk_widget_set_valign(chevron, GTK_ALIGN_CENTER)
                    let pathCopy = node.path
                    connectVoid(chevron, signal: "clicked") { [weak self] in
                        guard let self else { return }
                        if self.expandedTags.contains(pathCopy) {
                            self.expandedTags.remove(pathCopy)
                        } else {
                            self.expandedTags.insert(pathCopy)
                        }
                        self.reload(counts: self.lastCounts, tagTree: self.lastTagTree, selected: self.activeSection)
                    }
                    gtk_box_append(engram_as_box(hbox), chevron)
                } else {
                    let pad = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
                    gtk_widget_set_size_request(pad, 14, 1)
                    gtk_box_append(engram_as_box(hbox), pad)
                }

                let hash = gtk_label_new("#")!
                gtk_widget_add_css_class(hash, "engram-sidebar-tag-hash")
                gtk_box_append(engram_as_box(hbox), hash)

                let lbl = gtk_label_new(node.name)!
                gtk_widget_add_css_class(lbl, "engram-sidebar-label")
                gtk_label_set_xalign(engram_as_label(lbl), 0)
                gtk_label_set_ellipsize(engram_as_label(lbl), PANGO_ELLIPSIZE_END)
                gtk_widget_set_hexpand(lbl, 1)
                gtk_box_append(engram_as_box(hbox), lbl)

                if node.pinned {
                    let pin = gtk_image_new_from_icon_name("engram-pin-symbolic")!
                    gtk_image_set_pixel_size(engram_as_image(pin), 11)
                    gtk_widget_add_css_class(pin, "engram-sidebar-icon")
                    gtk_box_append(engram_as_box(hbox), pin)
                }

                if node.totalCount > 0 {
                    let cnt = gtk_label_new("\(node.totalCount)")!
                    gtk_widget_add_css_class(cnt, "engram-sidebar-count")
                    gtk_box_append(engram_as_box(hbox), cnt)
                }

                let rightClick = gtk_gesture_click_new()!
                gtk_gesture_single_set_button(engram_as_gesture_single(rawPtr(rightClick)), 3)
                let pathCopy = node.path
                let isPinned = node.pinned
                connectClickPressed(rightClick) { [weak self] _, x, y in
                    self?.showTagContextMenu(on: row, x: Int32(x), y: Int32(y), tagPath: pathCopy, pinned: isPinned)
                }
                gtk_widget_add_controller(row, engram_as_event_controller(rawPtr(rightClick)))

                gtk_list_box_row_set_child(engram_as_list_box_row(row), hbox)
                gtk_list_box_append(engram_as_list_box(listBox), row)

                let idx = Int32(rows.count)
                rows.append(.tag(node.path))
                if case let .tag(selPath) = selected, selPath.lowercased() == node.path.lowercased() {
                    selectedIndex = idx
                }

                if expandedTags.contains(node.path) {
                    for child in node.children {
                        appendTagNode(child, depth: depth + 1)
                    }
                }
            }

            for rootNode in tagTree {
                appendTagNode(rootNode, depth: 0)
            }
        }

        // Archive & Trash cleanly separated at bottom (matching Apple SidebarView)
        appendSpacer()
        appendSectionRow(.archive, title: "Archive", iconName: "engram-archive-symbolic", count: counts.archive)
        appendSectionRow(.trash, title: "Trash", iconName: "engram-trash-symbolic", count: counts.trash)

        if selectedIndex >= 0, let row = gtk_list_box_get_row_at_index(engram_as_list_box(listBox), selectedIndex) {
            gtk_list_box_select_row(engram_as_list_box(listBox), row)
        }
    }

    private func showTagContextMenu(on widget: UnsafeMutablePointer<GtkWidget>, x: Int32, y: Int32, tagPath: String, pinned: Bool) {
        let pop = gtk_popover_new()!
        gtk_widget_set_parent(pop, widget)
        gtk_popover_set_has_arrow(engram_as_popover(pop), 0)
        engram_popover_set_pointing_xy(engram_as_popover(pop), x, y)

        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)!
        engram_widget_set_margins(box, 4, 4, 4, 4)

        let items: [(String, String, Bool)] = [
            (pinned ? "Unpin Tag" : "Pin Tag", "pin", false),
            ("Rename Tag…", "rename", false),
            ("Delete Tag…", "delete", true),
        ]
        for (title, action, destructive) in items {
            let btn = gtk_button_new_with_label(title)!
            gtk_widget_add_css_class(btn, "flat")
            if destructive { gtk_widget_add_css_class(btn, "destructive-action") }
            if let ch = gtk_button_get_child(engram_as_button(btn)) {
                gtk_widget_set_halign(ch, GTK_ALIGN_START)
            }
            connectVoid(btn, signal: "clicked") { [weak self] in
                gtk_popover_popdown(engram_as_popover(pop))
                self?.onTagAction?(action, tagPath)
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
