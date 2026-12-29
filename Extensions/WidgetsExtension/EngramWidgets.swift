import WidgetKit
import SwiftUI
import AppIntents
import EngramCore

// MARK: - Shared Widget Data Access & Deep Links

private enum EngramWidgetBrand {
    static let accent = Color(red: 0.784, green: 0.294, blue: 0.192) // #C84B31
    static let secondaryAccent = Color(red: 0.878, green: 0.384, blue: 0.290) // #E0624A
}

private enum EngramWidgetLinks {
    static func openNote(id: String) -> URL {
        var comps = URLComponents()
        comps.scheme = "engram"
        comps.host = "open-note"
        comps.queryItems = [URLQueryItem(name: "id", value: id)]
        return comps.url ?? URL(string: "engram://open-note")!
    }

    static let createNote = URL(string: "engram://create")!
    static let openToday = URL(string: "engram://today")!
    static let openTodo = URL(string: "engram://todo")!
}

struct WidgetNoteItem: Identifiable, Sendable, Hashable {
    let id: String
    let title: String
    let snippet: String
    let modifiedDate: Date
    let pinned: Bool
    let locked: Bool
    let tags: [String]
    let todoOpen: Int
    let todoDone: Int

    init(from summary: NoteSummary) {
        self.id = summary.id
        self.title = summary.displayTitle
        self.snippet = summary.locked ? "" : summary.snippet
        self.modifiedDate = Date(timeIntervalSince1970: Double(summary.modifiedAt) / 1000.0)
        self.pinned = summary.pinned || summary.pinnedInScope
        self.locked = summary.locked
        self.tags = summary.tags
        self.todoOpen = summary.todoOpen
        self.todoDone = summary.todoDone
    }

    init(
        id: String,
        title: String,
        snippet: String,
        modifiedDate: Date,
        pinned: Bool = false,
        locked: Bool = false,
        tags: [String] = [],
        todoOpen: Int = 0,
        todoDone: Int = 0
    ) {
        self.id = id
        self.title = title
        self.snippet = snippet
        self.modifiedDate = modifiedDate
        self.pinned = pinned
        self.locked = locked
        self.tags = tags
        self.todoOpen = todoOpen
        self.todoDone = todoDone
    }
}

private enum EngramWidgetDataLoader {
    private static func openReader() -> DatabaseReader? {
        let dataDir = EngramEngine.defaultDataDirectory()
        let dbURL = dataDir.appendingPathComponent("engram.db")
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            return nil
        }
        return try? DatabaseReader(databasePath: dbURL.path)
    }

    static func fetchSingleNote(matchingTitle titleQuery: String?, preferPinned: Bool) async -> WidgetNoteItem? {
        guard let reader = openReader() else { return nil }

        if let query = titleQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            if let exact = try? await reader.fetchNoteByTitle(query) {
                return WidgetNoteItem(
                    id: exact.id,
                    title: exact.displayTitle,
                    snippet: exact.locked ? "" : exact.snippet,
                    modifiedDate: Date(timeIntervalSince1970: Double(exact.modifiedAt) / 1000.0),
                    pinned: exact.pinned,
                    locked: exact.locked,
                    tags: exact.tags,
                    todoOpen: exact.todoOpen,
                    todoDone: exact.todoDone
                )
            }
        }

        if preferPinned,
           let pinnedNotes = try? await reader.listNotes(section: .pinned, sortOrder: .modifiedDescending),
           let first = pinnedNotes.first(where: { !$0.locked }) ?? pinnedNotes.first {
            return WidgetNoteItem(from: first)
        }

        if let notes = try? await reader.listNotes(section: .notes, sortOrder: .modifiedDescending),
           let first = notes.first(where: { !$0.locked }) ?? notes.first {
            return WidgetNoteItem(from: first)
        }

        return nil
    }

    static func fetchNoteList(tag: String?, limit: Int) async -> [WidgetNoteItem] {
        guard let reader = openReader() else { return [] }
        let cleanedTag = tag?.trimmingCharacters(in: CharacterSet(charactersIn: "# /")) ?? ""
        let section: LibrarySection = cleanedTag.isEmpty ? .notes : .tag(cleanedTag)
        guard let notes = try? await reader.listNotes(section: section, sortOrder: .modifiedDescending) else {
            return []
        }
        return notes.prefix(limit).map(WidgetNoteItem.init(from:))
    }

    static let sampleNote = WidgetNoteItem(
        id: "sample-note",
        title: "Design Principles",
        snippet: "Keep writing calm, local-first, and fast. Notes belong to you in plain Markdown.",
        modifiedDate: Date(),
        pinned: true,
        tags: ["writing", "craft"]
    )

    static let sampleList: [WidgetNoteItem] = [
        sampleNote,
        WidgetNoteItem(
            id: "sample-2",
            title: "Weekly Plan",
            snippet: "Finish macOS extensions, review typography polish, and cut release build.",
            modifiedDate: Date().addingTimeInterval(-3600),
            tags: ["work"],
            todoOpen: 2,
            todoDone: 3
        ),
        WidgetNoteItem(
            id: "sample-3",
            title: "Reading Notes",
            snippet: "Key passages on typography, paper craft, and software longevity.",
            modifiedDate: Date().addingTimeInterval(-86400),
            tags: ["reading"]
        ),
    ]
}

// MARK: - 1. Single Note Widget

struct SingleNoteConfigurationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Single Note"
    static let description = IntentDescription("Display a pinned or specific note from Engram.")

    @Parameter(title: "Note Title")
    var noteTitle: String?

    @Parameter(title: "Prefer Pinned Note", default: true)
    var preferPinned: Bool
}

struct SingleNoteEntry: TimelineEntry, Sendable {
    let date: Date
    let note: WidgetNoteItem?
}

struct SingleNoteTimelineProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> SingleNoteEntry {
        SingleNoteEntry(date: Date(), note: EngramWidgetDataLoader.sampleNote)
    }

    func snapshot(for configuration: SingleNoteConfigurationIntent, in context: Context) async -> SingleNoteEntry {
        if context.isPreview {
            return SingleNoteEntry(date: Date(), note: EngramWidgetDataLoader.sampleNote)
        }
        let note = await EngramWidgetDataLoader.fetchSingleNote(
            matchingTitle: configuration.noteTitle,
            preferPinned: configuration.preferPinned
        )
        return SingleNoteEntry(date: Date(), note: note)
    }

    func timeline(for configuration: SingleNoteConfigurationIntent, in context: Context) async -> Timeline<SingleNoteEntry> {
        let now = Date()
        let note = await EngramWidgetDataLoader.fetchSingleNote(
            matchingTitle: configuration.noteTitle,
            preferPinned: configuration.preferPinned
        )
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
        return Timeline(entries: [SingleNoteEntry(date: now, note: note)], policy: .after(nextRefresh))
    }
}

struct SingleNoteWidgetView: View {
    let entry: SingleNoteEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if let note = entry.note {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        if note.pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(EngramWidgetBrand.accent)
                        }
                        Text(note.title)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(family == .systemSmall ? 2 : 1)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }

                    if note.locked {
                        HStack(spacing: 5) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 11))
                            Text("Locked Note")
                                .font(.system(size: 12))
                        }
                        .foregroundStyle(.secondary)
                    } else if !note.snippet.isEmpty {
                        Text(note.snippet)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(family == .systemSmall ? 4 : 5)
                            .multilineTextAlignment(.leading)
                    }

                    Spacer(minLength: 0)

                    HStack(spacing: 6) {
                        if let firstTag = note.tags.first {
                            Text("#\(firstTag)")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(EngramWidgetBrand.accent)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Text(note.modifiedDate, style: .relative)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .widgetURL(EngramWidgetLinks.openNote(id: note.id))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(EngramWidgetBrand.accent)
                    Text("No Notes Yet")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Create a note in Engram to pin it here.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .widgetURL(EngramWidgetLinks.createNote)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct SingleNoteWidget: Widget {
    let kind: String = "com.zfleeman.engram.widget.single-note"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: SingleNoteConfigurationIntent.self,
            provider: SingleNoteTimelineProvider()
        ) { entry in
            SingleNoteWidgetView(entry: entry)
        }
        .configurationDisplayName("Single Note")
        .description("Keep a pinned or selected Engram note close at hand.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - 2. Note List Widget

struct NoteListConfigurationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Note List"
    static let description = IntentDescription("Show recent Engram notes or notes from a specific tag.")

    @Parameter(title: "Tag")
    var tag: String?
}

struct NoteListEntry: TimelineEntry, Sendable {
    let date: Date
    let tagLabel: String?
    let notes: [WidgetNoteItem]
}

struct NoteListTimelineProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> NoteListEntry {
        NoteListEntry(date: Date(), tagLabel: nil, notes: EngramWidgetDataLoader.sampleList)
    }

    func snapshot(for configuration: NoteListConfigurationIntent, in context: Context) async -> NoteListEntry {
        if context.isPreview {
            return NoteListEntry(date: Date(), tagLabel: normalizedTag(configuration.tag), notes: EngramWidgetDataLoader.sampleList)
        }
        let tag = normalizedTag(configuration.tag)
        let notes = await EngramWidgetDataLoader.fetchNoteList(tag: tag, limit: 8)
        return NoteListEntry(date: Date(), tagLabel: tag, notes: notes)
    }

    func timeline(for configuration: NoteListConfigurationIntent, in context: Context) async -> Timeline<NoteListEntry> {
        let now = Date()
        let tag = normalizedTag(configuration.tag)
        let notes = await EngramWidgetDataLoader.fetchNoteList(tag: tag, limit: 8)
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
        return Timeline(entries: [NoteListEntry(date: now, tagLabel: tag, notes: notes)], policy: .after(nextRefresh))
    }

    private func normalizedTag(_ raw: String?) -> String? {
        let clean = raw?.trimmingCharacters(in: CharacterSet(charactersIn: "# /")) ?? ""
        return clean.isEmpty ? nil : clean
    }
}

struct NoteListWidgetView: View {
    let entry: NoteListEntry
    @Environment(\.widgetFamily) private var family

    private var maxVisibleRows: Int {
        switch family {
        case .systemSmall: return 3
        case .systemMedium: return 4
        case .systemLarge: return 7
        default: return 4
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(EngramWidgetBrand.accent)
                    .frame(width: 4, height: 12)
                Text(entry.tagLabel.map { "#\($0)" } ?? "Recent Notes")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Link(destination: EngramWidgetLinks.createNote) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(EngramWidgetBrand.accent)
                }
            }

            if entry.notes.isEmpty {
                Spacer(minLength: 0)
                Text(entry.tagLabel == nil ? "No notes yet." : "No notes tagged #\(entry.tagLabel!).")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 7) {
                    ForEach(entry.notes.prefix(maxVisibleRows)) { note in
                        Link(destination: EngramWidgetLinks.openNote(id: note.id)) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if note.pinned {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 8.5))
                                        .foregroundStyle(EngramWidgetBrand.accent)
                                } else if note.locked {
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                }

                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(note.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if family != .systemSmall && !note.locked && !note.snippet.isEmpty {
                                        Text(note.snippet)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }

                                Spacer(minLength: 0)

                                if family != .systemSmall && note.todoOpen > 0 {
                                    Text("\(note.todoOpen)")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(EngramWidgetBrand.accent)
                                }
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct NoteListWidget: Widget {
    let kind: String = "com.zfleeman.engram.widget.note-list"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: NoteListConfigurationIntent.self,
            provider: NoteListTimelineProvider()
        ) { entry in
            NoteListWidgetView(entry: entry)
        }
        .configurationDisplayName("Note List")
        .description("Browse recent notes or notes from a tag and jump straight into any note.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - 3. Quick Capture Widget

struct QuickCaptureEntry: TimelineEntry, Sendable {
    let date: Date
}

struct QuickCaptureTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickCaptureEntry {
        QuickCaptureEntry(date: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (QuickCaptureEntry) -> Void) {
        completion(QuickCaptureEntry(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickCaptureEntry>) -> Void) {
        let entry = QuickCaptureEntry(date: Date())
        completion(Timeline(entries: [entry], policy: .never))
    }
}

struct QuickCaptureWidgetView: View {
    let entry: QuickCaptureEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if family == .systemSmall {
                VStack(alignment: .leading, spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(EngramWidgetBrand.accent)
                            .frame(width: 38, height: 38)
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                    }

                    Spacer(minLength: 0)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("New Note")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("Capture in Engram")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .widgetURL(EngramWidgetLinks.createNote)
            } else {
                HStack(spacing: 12) {
                    Link(destination: EngramWidgetLinks.createNote) {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(systemName: "square.and.pencil")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.white)
                            Spacer(minLength: 0)
                            Text("New Note")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(EngramWidgetBrand.accent)
                        )
                    }

                    VStack(spacing: 8) {
                        Link(destination: EngramWidgetLinks.openToday) {
                            Label("Today", systemImage: "calendar")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(.quaternary)
                                )
                        }

                        Link(destination: EngramWidgetLinks.openTodo) {
                            Label("Todos", systemImage: "checkmark.circle")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(.quaternary)
                                )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct QuickCaptureWidget: Widget {
    let kind: String = "com.zfleeman.engram.widget.quick-capture"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: QuickCaptureTimelineProvider()) { entry in
            QuickCaptureWidgetView(entry: entry)
        }
        .configurationDisplayName("Quick Capture")
        .description("Start a new Engram note with a single click.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - Widget Bundle

@main
struct EngramWidgetsBundle: WidgetBundle {
    var body: some Widget {
        SingleNoteWidget()
        NoteListWidget()
        QuickCaptureWidget()
    }
}
