import Foundation

/// Clean-room TagCon engine mapping tag names automatically to crisp macOS SF Symbols
/// and providing a searchable icon catalog for manual customization.
public enum TagIconResolver {
    public struct IconChoice: Identifiable, Sendable, Hashable {
        public var id: String { symbol }
        public var symbol: String
        public var label: String
        public var keywords: [String]
    }

    public static func symbol(forTagPath path: String, customIcon: String?) -> String {
        if let customIcon, !customIcon.isEmpty {
            return customIcon
        }
        let leaf = (path.split(separator: "/").last.map(String.init) ?? path).lowercased()
        let full = path.lowercased()

        if let exact = keywordMap[leaf] {
            return exact
        }
        for (keyword, symbol) in keywordMap {
            if leaf.contains(keyword) || full.hasPrefix(keyword + "/") {
                return symbol
            }
        }
        return "number"
    }

    public static func searchCatalog(_ query: String) -> [IconChoice] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return catalog }
        return catalog.filter { choice in
            choice.label.lowercased().contains(q)
                || choice.symbol.lowercased().contains(q)
                || choice.keywords.contains { $0.contains(q) }
        }
    }

    private static let keywordMap: [String: String] = [
        "work": "briefcase", "job": "briefcase", "office": "building.2", "career": "briefcase",
        "project": "folder", "projects": "folder", "sprint": "flag.checkered", "roadmap": "map",
        "code": "chevron.left.forwardslash.chevron.right", "dev": "terminal", "engineering": "wrench.and.screwdriver",
        "swift": "swift", "rust": "gearshape.2", "python": "chevron.left.forwardslash.chevron.right",
        "mac": "laptopcomputer", "macos": "laptopcomputer", "ios": "iphone", "apple": "apple.logo",
        "design": "paintbrush", "ui": "macwindow", "ux": "macwindow", "art": "paintpalette",
        "journal": "book.closed", "diary": "book.closed", "daily": "sun.max", "today": "calendar",
        "weekly": "calendar.badge.clock", "monthly": "calendar", "log": "list.bullet.rectangle",
        "idea": "lightbulb", "ideas": "lightbulb", "brainstorm": "lightbulb", "inbox": "tray",
        "todo": "checkmark.circle", "todos": "checkmark.circle", "task": "checklist", "tasks": "checklist",
        "book": "book", "books": "books.vertical", "reading": "book", "article": "doc.richtext",
        "notes": "note.text", "writing": "pencil.and.outline", "blog": "text.bubble", "draft": "doc.text",
        "meeting": "person.2", "meetings": "person.2", "people": "person.3", "team": "person.3",
        "contact": "person.crop.circle", "family": "house", "home": "house", "personal": "person",
        "finance": "dollarsign.circle", "money": "banknote", "budget": "chart.pie", "tax": "doc.plaintext",
        "health": "heart", "fitness": "figure.run", "workout": "dumbbell", "meditation": "leaf",
        "food": "fork.knife", "recipe": "fork.knife", "recipes": "fork.knife", "cooking": "flame",
        "coffee": "cup.and.saucer", "shopping": "cart", "groceries": "basket", "wishlist": "gift",
        "travel": "airplane", "trip": "suitcase", "vacation": "beach.umbrella", "places": "mappin.and.ellipse",
        "music": "music.note", "podcast": "mic", "movie": "film", "movies": "film", "tv": "tv",
        "game": "gamecontroller", "games": "gamecontroller", "photo": "camera", "video": "video",
        "study": "graduationcap", "school": "graduationcap", "learn": "brain.head.profile",
        "research": "magnifyingglass", "science": "atom", "math": "function", "physics": "atom",
        "bug": "ladybug", "bugs": "ladybug", "issue": "exclamationmark.triangle", "urgent": "flame",
        "important": "star", "favorite": "star", "favorites": "star", "bookmark": "bookmark",
        "bookmarks": "bookmark", "link": "link", "links": "link", "web": "globe",
        "security": "lock.shield", "password": "key", "crypto": "lock", "private": "lock",
        "archive": "archivebox", "reference": "books.vertical", "template": "doc.on.doc",
        "templates": "doc.on.doc", "snippet": "curlybraces", "snippets": "curlybraces",
        "goal": "target", "goals": "target", "habit": "repeat", "habits": "repeat",
        "quote": "quote.opening", "quotes": "quote.opening", "review": "checkmark.seal",
        "ai": "cpu", "llm": "cpu", "mcp": "network"
    ]

    public static let catalog: [IconChoice] = [
        IconChoice(symbol: "number", label: "Hashtag (Default)", keywords: ["tag", "default", "hash"]),
        IconChoice(symbol: "briefcase", label: "Briefcase", keywords: ["work", "job", "business"]),
        IconChoice(symbol: "folder", label: "Folder", keywords: ["project", "files", "directory"]),
        IconChoice(symbol: "terminal", label: "Terminal", keywords: ["code", "cli", "dev", "shell"]),
        IconChoice(symbol: "chevron.left.forwardslash.chevron.right", label: "Code", keywords: ["programming", "dev", "swift"]),
        IconChoice(symbol: "swift", label: "Swift", keywords: ["apple", "macos", "code"]),
        IconChoice(symbol: "paintbrush", label: "Design", keywords: ["art", "ui", "creative"]),
        IconChoice(symbol: "lightbulb", label: "Idea", keywords: ["brainstorm", "thought", "tip"]),
        IconChoice(symbol: "checkmark.circle", label: "Tasks", keywords: ["todo", "checklist", "done"]),
        IconChoice(symbol: "book.closed", label: "Journal", keywords: ["diary", "notebook", "log"]),
        IconChoice(symbol: "books.vertical", label: "Library", keywords: ["books", "reading", "reference"]),
        IconChoice(symbol: "calendar", label: "Calendar", keywords: ["date", "daily", "schedule"]),
        IconChoice(symbol: "person.2", label: "Meetings", keywords: ["people", "team", "notes"]),
        IconChoice(symbol: "house", label: "Home", keywords: ["personal", "family", "life"]),
        IconChoice(symbol: "dollarsign.circle", label: "Finance", keywords: ["money", "budget", "tax"]),
        IconChoice(symbol: "heart", label: "Health", keywords: ["wellness", "fitness", "life"]),
        IconChoice(symbol: "fork.knife", label: "Recipes", keywords: ["food", "cooking", "dining"]),
        IconChoice(symbol: "airplane", label: "Travel", keywords: ["trip", "flight", "vacation"]),
        IconChoice(symbol: "cart", label: "Shopping", keywords: ["groceries", "buy", "list"]),
        IconChoice(symbol: "star", label: "Starred", keywords: ["favorite", "important", "top"]),
        IconChoice(symbol: "bookmark", label: "Bookmark", keywords: ["saved", "reading", "links"]),
        IconChoice(symbol: "flame", label: "Urgent", keywords: ["hot", "priority", "fire"]),
        IconChoice(symbol: "ladybug", label: "Bugs", keywords: ["issue", "debug", "fix"]),
        IconChoice(symbol: "graduationcap", label: "Study", keywords: ["school", "learn", "course"]),
        IconChoice(symbol: "atom", label: "Science", keywords: ["research", "physics", "lab"]),
        IconChoice(symbol: "function", label: "Math", keywords: ["formula", "latex", "calc"]),
        IconChoice(symbol: "music.note", label: "Music", keywords: ["audio", "songs", "playlist"]),
        IconChoice(symbol: "film", label: "Movies", keywords: ["video", "cinema", "watch"]),
        IconChoice(symbol: "gamecontroller", label: "Games", keywords: ["gaming", "play"]),
        IconChoice(symbol: "camera", label: "Photos", keywords: ["images", "gallery"]),
        IconChoice(symbol: "globe", label: "Web", keywords: ["internet", "links", "clip"]),
        IconChoice(symbol: "lock.shield", label: "Security", keywords: ["private", "vault", "key"]),
        IconChoice(symbol: "cpu", label: "AI / Tech", keywords: ["llm", "compute", "mcp"]),
        IconChoice(symbol: "target", label: "Goals", keywords: ["okr", "focus", "plan"]),
        IconChoice(symbol: "leaf", label: "Nature", keywords: ["calm", "garden", "mindful"]),
        IconChoice(symbol: "archivebox", label: "Archive", keywords: ["storage", "old", "box"]),
        IconChoice(symbol: "tray", label: "Inbox", keywords: ["capture", "triage", "unsorted"]),
        IconChoice(symbol: "pencil.and.outline", label: "Writing", keywords: ["blog", "draft", "essay"]),
        IconChoice(symbol: "quote.opening", label: "Quotes", keywords: ["citations", "highlights"])
    ]
}
