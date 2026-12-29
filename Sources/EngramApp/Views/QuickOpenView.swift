import SwiftUI
import AppKit
import EngramCore

struct QuickOpenView: View {
    @Bindable var store: LibraryStore
    let theme: EngramTheme

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @FocusState private var fieldFocused: Bool

    private struct PaletteItem: Identifiable {
        let id: String
        let title: String
        let shortcut: String?
        let icon: String?
        let indent: CGFloat
        let action: @MainActor () async -> Void
    }

    var body: some View {
        let results = buildResults()

        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { store.showQuickOpen = false }

            VStack(spacing: 0) {
                TextField("Open", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .foregroundStyle(theme.textColor)
                    .focused($fieldFocused)
                    .onSubmit {
                        executeSelected(results)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)

                if !results.isEmpty {
                    Divider().overlay(theme.hairlineColor)

                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { idx, item in
                                Button {
                                    store.showQuickOpen = false
                                    Task { await item.action() }
                                } label: {
                                    HStack(spacing: 10) {
                                        if let icon = item.icon {
                                            Image(systemName: icon)
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(theme.dimTextColor)
                                                .frame(width: 18)
                                        }
                                        Text(item.title)
                                            .font(.system(size: 13.5))
                                            .foregroundStyle(theme.textColor)
                                            .lineLimit(1)
                                            .padding(.leading, item.indent)
                                        Spacer()
                                        if let shortcut = item.shortcut, !shortcut.isEmpty {
                                            Text(shortcut)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(theme.dimTextColor)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(idx == selectedIndex ? theme.selectionBgColor : Color.clear)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 320)
                }
            }
            .frame(width: 480)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(theme.listBgColor)
                    .shadow(color: .black.opacity(0.24), radius: 24, y: 10)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.hairlineColor, lineWidth: 1))
            )
            .padding(.top, 70)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            selectedIndex = 0
            fieldFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            if selectedIndex > 0 { selectedIndex -= 1 }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if selectedIndex + 1 < results.count { selectedIndex += 1 }
            return .handled
        }
        .onKeyPress(.escape) {
            store.showQuickOpen = false
            return .handled
        }
    }

    private func executeSelected(_ results: [PaletteItem]) {
        guard !results.isEmpty else { return }
        let idx = min(max(0, selectedIndex), results.count - 1)
        let item = results[idx]
        store.showQuickOpen = false
        Task { await item.action() }
    }

    private func buildResults() -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)

        if trimmed.hasPrefix("#") {
            let sub = String(trimmed.dropFirst()).lowercased()
            return store.allTags
                .filter { sub.isEmpty || fuzzyMatches(sub, in: $0.path.lowercased()) }
                .prefix(15)
                .map { tag in
                    PaletteItem(
                        id: "tag:\(tag.path)",
                        title: "#\(tag.path)",
                        shortcut: nil,
                        icon: TagIconResolver.symbol(forTagPath: tag.path, customIcon: tag.icon),
                        indent: 0
                    ) {
                        await store.selectSection(.tag(tag.path))
                    }
                }
        }

        if trimmed.hasPrefix("@") {
            let sub = String(trimmed.dropFirst()).lowercased()
            var items: [PaletteItem] = []
            let sections: [(LibrarySection, String)] = [
                (.notes, "note.text"), (.untagged, "tray"), (.todo, "checkmark.circle"),
                (.today, "sun.max"), (.locked, "lock"), (.archive, "archivebox"), (.trash, "trash")
            ]
            for (sec, icon) in sections where sub.isEmpty || fuzzyMatches(sub, in: sec.title.lowercased()) {
                items.append(PaletteItem(id: "sec:\(sec.title)", title: sec.title, shortcut: nil, icon: icon, indent: 0) {
                    await store.selectSection(sec)
                })
            }
            for h in store.activeParsedDoc.headings where sub.isEmpty || fuzzyMatches(sub, in: h.text.lowercased()) {
                items.append(PaletteItem(
                    id: "h:\(h.id)",
                    title: h.text,
                    shortcut: nil,
                    icon: nil,
                    indent: CGFloat(max(0, h.level - 1)) * 10
                ) {
                    store.editorController.scrollToRange(h.range)
                })
            }
            return items
        }

        if trimmed.hasPrefix(">") {
            let sub = String(trimmed.dropFirst()).lowercased()
            return menuCommands().filter { sub.isEmpty || fuzzyMatches(sub, in: $0.title.lowercased()) }
        }

        let lower = trimmed.lowercased()
        let nowMs = Double(Note.nowMs())
        let rankedNotes: [(score: Double, item: PaletteItem)] = store.allNoteTitlesAndAliases.compactMap { entry in
            let titleScore = matchScore(needle: lower, candidate: entry.title.lowercased())
            let aliasScore = entry.aliases.map { matchScore(needle: lower, candidate: $0.lowercased()) * 0.92 }.max() ?? 0
            let bestText = lower.isEmpty ? 1.0 : max(titleScore, aliasScore)
            guard bestText > 0 else { return nil }
            let ageDays = max(0, (nowMs - Double(entry.modifiedAt)) / 86_400_000.0)
            let recencyBoost = 1.0 / (1.0 + ageDays / 14.0)
            let total = bestText * 10.0 + recencyBoost
            let item = PaletteItem(id: "note:\(entry.id)", title: entry.title, shortcut: nil, icon: nil, indent: 0) {
                await store.selectNote(id: entry.id)
            }
            return (total, item)
        }
        var items: [PaletteItem] = rankedNotes
            .sorted { $0.score > $1.score }
            .prefix(14)
            .map(\.item)

        if !lower.isEmpty {
            let matchingTags = store.allTags
                .filter { fuzzyMatches(lower, in: $0.path.lowercased()) }
                .prefix(4)
                .map { tag in
                    PaletteItem(
                        id: "tag:\(tag.path)",
                        title: "#\(tag.path)",
                        shortcut: nil,
                        icon: TagIconResolver.symbol(forTagPath: tag.path, customIcon: tag.icon),
                        indent: 0
                    ) {
                        await store.selectSection(.tag(tag.path))
                    }
                }
            items.append(contentsOf: matchingTags)
        }
        return items
    }

    private func matchScore(needle: String, candidate: String) -> Double {
        if needle.isEmpty { return 1.0 }
        if candidate == needle { return 10.0 }
        if candidate.hasPrefix(needle) { return 8.0 }
        if candidate.contains(" \(needle)") || candidate.contains("/\(needle)") || candidate.contains("-\(needle)") { return 6.0 }
        if candidate.contains(needle) { return 4.0 }
        return fuzzyMatches(needle, in: candidate) ? 2.0 : 0.0
    }

    // Build `>` command list directly from `NSApp.mainMenu` so names and shortcuts always match
    private func menuCommands() -> [PaletteItem] {
        guard let mainMenu = NSApp?.mainMenu else { return [] }
        var collected: [PaletteItem] = []

        func walk(_ menu: NSMenu, prefix: String) {
            for item in menu.items {
                if item.isSeparatorItem || item.isHidden || item.title.isEmpty { continue }
                if let sub = item.submenu {
                    let nextPrefix = prefix.isEmpty ? item.title : "\(prefix) ▸ \(item.title)"
                    if item.title != "Apple" && item.title != "Services" && item.title != "Help" {
                        walk(sub, prefix: nextPrefix)
                    }
                } else if item.isEnabled, let action = item.action {
                    let shortcut = formattedShortcut(for: item)
                    let target = item.target
                    let id = "menu:\(prefix):\(item.title):\(collected.count)"
                    collected.append(PaletteItem(
                        id: id,
                        title: item.title,
                        shortcut: shortcut,
                        icon: nil,
                        indent: 0
                    ) {
                        NSApp.sendAction(action, to: target, from: item)
                    })
                }
            }
        }

        for top in mainMenu.items.dropFirst() {
            if let sub = top.submenu {
                walk(sub, prefix: top.title)
            }
        }
        return collected
    }

    private func formattedShortcut(for item: NSMenuItem) -> String? {
        let key = item.keyEquivalent
        guard !key.isEmpty else { return nil }
        let mods = item.keyEquivalentModifierMask
        var out = ""
        if mods.contains(.control) { out += "⌃" }
        if mods.contains(.option) { out += "⌥" }
        if mods.contains(.shift) { out += "⇧" }
        if mods.contains(.command) { out += "⌘" }
        switch key {
        case "\u{8}", "\u{7f}": out += "⌫"
        case "\r": out += "↩"
        case String(UnicodeScalar(NSUpArrowFunctionKey)!): out += "↑"
        case String(UnicodeScalar(NSDownArrowFunctionKey)!): out += "↓"
        case String(UnicodeScalar(NSLeftArrowFunctionKey)!): out += "←"
        case String(UnicodeScalar(NSRightArrowFunctionKey)!): out += "→"
        default: out += key.uppercased()
        }
        return out
    }

    private func fuzzyMatches(_ needle: String, in haystack: String) -> Bool {
        if haystack.contains(needle) { return true }
        var idx = haystack.startIndex
        for ch in needle {
            guard let found = haystack[idx...].firstIndex(of: ch) else { return false }
            idx = haystack.index(after: found)
        }
        return true
    }
}
