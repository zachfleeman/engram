import Foundation

public struct EmojiEntry: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { shortcode }
    public var emoji: String
    public var shortcode: String
    public var keywords: [String]
}

public enum EmojiCatalog {
    public static func search(_ query: String, limit: Int = 12) -> [EmojiEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return Array(all.prefix(limit)) }
        let scored = all.compactMap { entry -> (Int, EmojiEntry)? in
            if entry.shortcode == q { return (0, entry) }
            if entry.shortcode.hasPrefix(q) { return (1, entry) }
            if entry.shortcode.contains(q) { return (2, entry) }
            if entry.keywords.contains(where: { $0.hasPrefix(q) }) { return (3, entry) }
            if entry.keywords.contains(where: { $0.contains(q) }) { return (4, entry) }
            return nil
        }
        return scored.sorted { $0.0 < $1.0 }.prefix(limit).map(\.1)
    }

    public static let all: [EmojiEntry] = [
        EmojiEntry(emoji: "✅", shortcode: "check", keywords: ["done", "yes", "todo", "complete"]),
        EmojiEntry(emoji: "🚀", shortcode: "rocket", keywords: ["launch", "ship", "fast", "space"]),
        EmojiEntry(emoji: "🔥", shortcode: "fire", keywords: ["hot", "urgent", "lit", "flame"]),
        EmojiEntry(emoji: "✨", shortcode: "sparkles", keywords: ["magic", "new", "clean", "shine"]),
        EmojiEntry(emoji: "💡", shortcode: "bulb", keywords: ["idea", "tip", "light", "think"]),
        EmojiEntry(emoji: "📌", shortcode: "pushpin", keywords: ["pin", "important", "note"]),
        EmojiEntry(emoji: "📝", shortcode: "memo", keywords: ["note", "write", "draft"]),
        EmojiEntry(emoji: "⚠️", shortcode: "warning", keywords: ["caution", "alert", "danger"]),
        EmojiEntry(emoji: "❌", shortcode: "x", keywords: ["no", "cancel", "error", "wrong"]),
        EmojiEntry(emoji: "❤️", shortcode: "heart", keywords: ["love", "like", "favorite"]),
        EmojiEntry(emoji: "⭐", shortcode: "star", keywords: ["favorite", "rating", "top"]),
        EmojiEntry(emoji: "🎯", shortcode: "dart", keywords: ["target", "goal", "focus"]),
        EmojiEntry(emoji: "🎉", shortcode: "tada", keywords: ["party", "celebrate", "congrats"]),
        EmojiEntry(emoji: "👍", shortcode: "thumbsup", keywords: ["ok", "approve", "good", "+1"]),
        EmojiEntry(emoji: "👎", shortcode: "thumbsdown", keywords: ["bad", "reject", "-1"]),
        EmojiEntry(emoji: "🤔", shortcode: "thinking", keywords: ["hmm", "question", "wonder"]),
        EmojiEntry(emoji: "😊", shortcode: "blush", keywords: ["smile", "happy", "warm"]),
        EmojiEntry(emoji: "😄", shortcode: "smile", keywords: ["happy", "joy", "grin"]),
        EmojiEntry(emoji: "😅", shortcode: "sweat_smile", keywords: ["phew", "relief"]),
        EmojiEntry(emoji: "🙌", shortcode: "raised_hands", keywords: ["hooray", "yay", "praise"]),
        EmojiEntry(emoji: "👏", shortcode: "clap", keywords: ["applause", "bravo"]),
        EmojiEntry(emoji: "🧠", shortcode: "brain", keywords: ["smart", "mind", "ai", "engram"]),
        EmojiEntry(emoji: "📚", shortcode: "books", keywords: ["reading", "study", "library"]),
        EmojiEntry(emoji: "💻", shortcode: "laptop", keywords: ["mac", "code", "computer", "work"]),
        EmojiEntry(emoji: "📱", shortcode: "iphone", keywords: ["phone", "mobile", "ios"]),
        EmojiEntry(emoji: "🐛", shortcode: "bug", keywords: ["issue", "debug", "fix"]),
        EmojiEntry(emoji: "🔧", shortcode: "wrench", keywords: ["tool", "config", "fix"]),
        EmojiEntry(emoji: "🔒", shortcode: "lock", keywords: ["private", "secure", "encrypt"]),
        EmojiEntry(emoji: "🔑", shortcode: "key", keywords: ["password", "secret", "access"]),
        EmojiEntry(emoji: "☁️", shortcode: "cloud", keywords: ["icloud", "sync", "weather"]),
        EmojiEntry(emoji: "📅", shortcode: "calendar", keywords: ["date", "schedule", "today"]),
        EmojiEntry(emoji: "⏰", shortcode: "alarm", keywords: ["time", "clock", "reminder"]),
        EmojiEntry(emoji: "☕", shortcode: "coffee", keywords: ["cafe", "morning", "drink"]),
        EmojiEntry(emoji: "🍕", shortcode: "pizza", keywords: ["food", "dinner"]),
        EmojiEntry(emoji: "✈️", shortcode: "airplane", keywords: ["travel", "flight", "trip"]),
        EmojiEntry(emoji: "🏠", shortcode: "house", keywords: ["home", "family"]),
        EmojiEntry(emoji: "💼", shortcode: "briefcase", keywords: ["work", "job", "office"]),
        EmojiEntry(emoji: "💰", shortcode: "moneybag", keywords: ["finance", "budget", "cash"]),
        EmojiEntry(emoji: "🎨", shortcode: "art", keywords: ["design", "palette", "paint"]),
        EmojiEntry(emoji: "🎵", shortcode: "musical_note", keywords: ["music", "song", "audio"]),
        EmojiEntry(emoji: "📷", shortcode: "camera", keywords: ["photo", "image", "picture"]),
        EmojiEntry(emoji: "🔗", shortcode: "link", keywords: ["url", "reference", "chain"]),
        EmojiEntry(emoji: "⚡", shortcode: "zap", keywords: ["fast", "lightning", "power"]),
        EmojiEntry(emoji: "🌱", shortcode: "seedling", keywords: ["grow", "plant", "start"]),
        EmojiEntry(emoji: "🏆", shortcode: "trophy", keywords: ["win", "award", "best"]),
        EmojiEntry(emoji: "👀", shortcode: "eyes", keywords: ["look", "review", "watch"]),
        EmojiEntry(emoji: "🙏", shortcode: "pray", keywords: ["thanks", "please", "grateful"]),
        EmojiEntry(emoji: "💯", shortcode: "100", keywords: ["perfect", "score", "full"])
    ]
}
