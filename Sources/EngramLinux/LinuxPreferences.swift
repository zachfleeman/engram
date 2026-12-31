import Foundation
import EngramCore

struct LinuxPreferences: Codable, Equatable {
    var followOmarchyTheme: Bool = OmarchyTheme.isAvailable
    var followSystemAppearance: Bool = true
    var lightThemeID: String = EngramTheme.graphite.id
    var darkThemeID: String = EngramTheme.darkGraphite.id
    var typography: TypographySettings = TypographySettings(
        bodyFontName: "Adwaita Sans",
        headingFontName: "Adwaita Sans",
        codeFontName: "JetBrainsMono Nerd Font",
        fontSize: 15.5,
        lineHeightMultiple: 1.6,
        maxLineWidth: 740,
        paragraphSpacing: 9,
        firstLineHeadIndent: 0,
        markupMode: .hide,
        typewriterMode: false,
        autoSortCompletedTodos: false,
        spellCheckEnabled: true,
        grammarCheckEnabled: false,
        linkPreviewsEnabled: false
    )
    var sortOrder: NoteSortOrder = .modifiedDescending
    var listDensity: NoteListDensity = .comfortable
    var showTagsInList: Bool = true
    var layoutMode: EditorLayoutMode = .allPanes
    var linkedVaultPath: String? = nil
    var folderSyncPath: String? = nil
    var lastNoteID: String? = nil
    var windowWidth: Int32 = 1280
    var windowHeight: Int32 = 820
    var sidebarWidth: Int32 = 220
    var noteListWidth: Int32 = 290

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = LinuxPreferences()
        followOmarchyTheme = (try? c.decodeIfPresent(Bool.self, forKey: .followOmarchyTheme)) ?? def.followOmarchyTheme
        followSystemAppearance = (try? c.decodeIfPresent(Bool.self, forKey: .followSystemAppearance)) ?? def.followSystemAppearance
        lightThemeID = (try? c.decodeIfPresent(String.self, forKey: .lightThemeID)) ?? def.lightThemeID
        darkThemeID = (try? c.decodeIfPresent(String.self, forKey: .darkThemeID)) ?? def.darkThemeID
        typography = (try? c.decodeIfPresent(TypographySettings.self, forKey: .typography)) ?? def.typography
        sortOrder = (try? c.decodeIfPresent(NoteSortOrder.self, forKey: .sortOrder)) ?? def.sortOrder
        listDensity = (try? c.decodeIfPresent(NoteListDensity.self, forKey: .listDensity)) ?? def.listDensity
        showTagsInList = (try? c.decodeIfPresent(Bool.self, forKey: .showTagsInList)) ?? def.showTagsInList
        layoutMode = (try? c.decodeIfPresent(EditorLayoutMode.self, forKey: .layoutMode)) ?? def.layoutMode
        linkedVaultPath = try? c.decodeIfPresent(String.self, forKey: .linkedVaultPath)
        folderSyncPath = try? c.decodeIfPresent(String.self, forKey: .folderSyncPath)
        lastNoteID = try? c.decodeIfPresent(String.self, forKey: .lastNoteID)
        windowWidth = (try? c.decodeIfPresent(Int32.self, forKey: .windowWidth)) ?? def.windowWidth
        windowHeight = (try? c.decodeIfPresent(Int32.self, forKey: .windowHeight)) ?? def.windowHeight
        sidebarWidth = (try? c.decodeIfPresent(Int32.self, forKey: .sidebarWidth)) ?? def.sidebarWidth
        noteListWidth = (try? c.decodeIfPresent(Int32.self, forKey: .noteListWidth)) ?? def.noteListWidth
    }

    func resolvedTheme(systemIsDark: Bool, omarchyTheme: EngramTheme? = nil) -> EngramTheme {
        if followOmarchyTheme, let omarchyTheme {
            return omarchyTheme
        }
        if followSystemAppearance {
            return EngramTheme.theme(id: systemIsDark ? darkThemeID : lightThemeID)
        }
        return EngramTheme.theme(id: lightThemeID)
    }

    static func configFileURL() -> URL {
        if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true)
                .appendingPathComponent("engram/preferences.json")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/engram/preferences.json")
    }

    static func load() -> LinuxPreferences {
        let url = configFileURL()
        guard let data = try? Data(contentsOf: url),
              let prefs = try? JSONDecoder().decode(LinuxPreferences.self, from: data) else {
            return LinuxPreferences()
        }
        return prefs
    }

    func save() {
        let url = Self.configFileURL()
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
