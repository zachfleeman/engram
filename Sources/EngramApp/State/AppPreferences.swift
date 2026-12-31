import SwiftUI
import EngramCore
import EngramSync

/// Mutually exclusive sync transport per library (CloudKit, WebDAV, or a folder).
public enum SyncTransportMode: String, Codable, Sendable, CaseIterable {
    case none
    case icloud
    case webdav
    case linkedFolder
    case folderSync

    public var label: String {
        switch self {
        case .none: "Off"
        case .icloud: "iCloud"
        case .webdav: "WebDAV"
        case .linkedFolder: "Linked Folder"
        case .folderSync: "Folder Sync"
        }
    }
}

@MainActor
@Observable
public final class AppPreferences {
    private static let defaultsKey = "com.zfleeman.engram.preferences.v1"

    public static let autoLockOptions: [Int] = [0, 1, 5, 15, 30, 60]

    nonisolated private static func defaultSyncMode() -> SyncTransportMode {
        CloudKitSyncAdapter.hasCloudKitEntitlement(for: EngramCoreVersion.cloudKitContainerIdentifier)
            ? .icloud
            : .none
    }

    private struct Stored: Codable {
        #if os(iOS)
        static let defaultFollowSystem = true
        #else
        static let defaultFollowSystem = false
        #endif

        var followSystemAppearance: Bool = Stored.defaultFollowSystem
        var themeID: String = EngramTheme.graphite.id
        var lightThemeID: String = EngramTheme.graphite.id
        var darkThemeID: String = EngramTheme.darkGraphite.id
        var typography: TypographySettings = TypographySettings()
        var listDensity: NoteListDensity = .comfortable
        var hideAttachmentsInList: Bool = false
        var showTagsInList: Bool = false
        var touchIDEnabled: Bool = false
        var sortOrder: NoteSortOrder = .modifiedDescending
        var layoutMode: EditorLayoutMode = .allPanes
        var recentWorkspaces: [String] = []

        var syncMode: SyncTransportMode = .none
        var webDAVServerURL: String = ""
        var webDAVUsername: String = ""
        var webDAVPassword: String = ""
        var webDAVPassphrase: String = ""
        var linkedVaultPath: String = ""
        var folderSyncPath: String = FolderSyncAdapter.defaultICloudDriveURL().path
        var autoLockMinutes: Int = 15
        var vimModeEnabled: Bool = false
        var dailyNoteTag: String = "daily"
        var dailyNoteDateFormat: String = "yyyy-MM-dd"
        var showAsTable: Bool = false

        init(
            followSystemAppearance: Bool = Stored.defaultFollowSystem,
            themeID: String = EngramTheme.graphite.id,
            lightThemeID: String = EngramTheme.graphite.id,
            darkThemeID: String = EngramTheme.darkGraphite.id,
            typography: TypographySettings = TypographySettings(),
            listDensity: NoteListDensity = .comfortable,
            hideAttachmentsInList: Bool = false,
            showTagsInList: Bool = false,
            touchIDEnabled: Bool = false,
            sortOrder: NoteSortOrder = .modifiedDescending,
            layoutMode: EditorLayoutMode = .allPanes,
            recentWorkspaces: [String] = [],
            syncMode: SyncTransportMode = AppPreferences.defaultSyncMode(),
            webDAVServerURL: String = "",
            webDAVUsername: String = "",
            webDAVPassword: String = "",
            webDAVPassphrase: String = "",
            linkedVaultPath: String = "",
            folderSyncPath: String = FolderSyncAdapter.defaultICloudDriveURL().path,
            autoLockMinutes: Int = 15,
            vimModeEnabled: Bool = false,
            dailyNoteTag: String = "daily",
            dailyNoteDateFormat: String = "yyyy-MM-dd",
            showAsTable: Bool = false
        ) {
            self.followSystemAppearance = followSystemAppearance
            self.themeID = themeID
            self.lightThemeID = lightThemeID
            self.darkThemeID = darkThemeID
            self.typography = typography
            self.listDensity = listDensity
            self.hideAttachmentsInList = hideAttachmentsInList
            self.showTagsInList = showTagsInList
            self.touchIDEnabled = touchIDEnabled
            self.sortOrder = sortOrder
            self.layoutMode = layoutMode
            self.recentWorkspaces = recentWorkspaces
            self.syncMode = syncMode
            self.webDAVServerURL = webDAVServerURL
            self.webDAVUsername = webDAVUsername
            self.webDAVPassword = webDAVPassword
            self.webDAVPassphrase = webDAVPassphrase
            self.linkedVaultPath = linkedVaultPath
            self.folderSyncPath = folderSyncPath
            self.autoLockMinutes = autoLockMinutes
            self.vimModeEnabled = vimModeEnabled
            self.dailyNoteTag = dailyNoteTag
            self.dailyNoteDateFormat = dailyNoteDateFormat
            self.showAsTable = showAsTable
        }

        private enum CodingKeys: String, CodingKey {
            case followSystemAppearance
            case themeID
            case lightThemeID
            case darkThemeID
            case typography
            case listDensity
            case hideAttachmentsInList
            case showTagsInList
            case touchIDEnabled
            case sortOrder
            case layoutMode
            case recentWorkspaces
            case syncMode
            case webDAVServerURL
            case webDAVUsername
            case webDAVPassword
            case webDAVPassphrase
            case linkedVaultPath
            case folderSyncPath
            case autoLockMinutes
            case vimModeEnabled
            case dailyNoteTag
            case dailyNoteDateFormat
            case showAsTable
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.followSystemAppearance = try c.decodeIfPresent(Bool.self, forKey: .followSystemAppearance) ?? false
            self.themeID = try c.decodeIfPresent(String.self, forKey: .themeID) ?? EngramTheme.graphite.id
            self.lightThemeID = try c.decodeIfPresent(String.self, forKey: .lightThemeID) ?? EngramTheme.graphite.id
            self.darkThemeID = try c.decodeIfPresent(String.self, forKey: .darkThemeID) ?? EngramTheme.darkGraphite.id
            self.typography = try c.decodeIfPresent(TypographySettings.self, forKey: .typography) ?? TypographySettings()
            self.listDensity = try c.decodeIfPresent(NoteListDensity.self, forKey: .listDensity) ?? .comfortable
            self.hideAttachmentsInList = try c.decodeIfPresent(Bool.self, forKey: .hideAttachmentsInList) ?? false
            self.showTagsInList = try c.decodeIfPresent(Bool.self, forKey: .showTagsInList) ?? false
            self.touchIDEnabled = try c.decodeIfPresent(Bool.self, forKey: .touchIDEnabled) ?? false
            self.sortOrder = try c.decodeIfPresent(NoteSortOrder.self, forKey: .sortOrder) ?? .modifiedDescending
            self.layoutMode = try c.decodeIfPresent(EditorLayoutMode.self, forKey: .layoutMode) ?? .allPanes
            self.recentWorkspaces = try c.decodeIfPresent([String].self, forKey: .recentWorkspaces) ?? []

            self.syncMode = try c.decodeIfPresent(SyncTransportMode.self, forKey: .syncMode) ?? AppPreferences.defaultSyncMode()
            self.webDAVServerURL = try c.decodeIfPresent(String.self, forKey: .webDAVServerURL) ?? ""
            self.webDAVUsername = try c.decodeIfPresent(String.self, forKey: .webDAVUsername) ?? ""
            self.webDAVPassword = try c.decodeIfPresent(String.self, forKey: .webDAVPassword) ?? ""
            self.webDAVPassphrase = try c.decodeIfPresent(String.self, forKey: .webDAVPassphrase) ?? ""
            self.linkedVaultPath = try c.decodeIfPresent(String.self, forKey: .linkedVaultPath) ?? ""
            self.folderSyncPath = try c.decodeIfPresent(String.self, forKey: .folderSyncPath) ?? FolderSyncAdapter.defaultICloudDriveURL().path
            self.autoLockMinutes = try c.decodeIfPresent(Int.self, forKey: .autoLockMinutes) ?? 15
            self.vimModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .vimModeEnabled) ?? false
            self.dailyNoteTag = try c.decodeIfPresent(String.self, forKey: .dailyNoteTag) ?? "daily"
            self.dailyNoteDateFormat = try c.decodeIfPresent(String.self, forKey: .dailyNoteDateFormat) ?? "yyyy-MM-dd"
            self.showAsTable = try c.decodeIfPresent(Bool.self, forKey: .showAsTable) ?? false
        }
    }

    public var followSystemAppearance: Bool { didSet { save() } }
    public var themeID: String { didSet { save() } }
    public var lightThemeID: String { didSet { save() } }
    public var darkThemeID: String { didSet { save() } }
    public var typography: TypographySettings { didSet { save() } }
    public var listDensity: NoteListDensity { didSet { save() } }
    public var hideAttachmentsInList: Bool { didSet { save() } }
    public var showTagsInList: Bool { didSet { save() } }
    public var touchIDEnabled: Bool { didSet { save() } }
    public var sortOrder: NoteSortOrder { didSet { save() } }
    public var layoutMode: EditorLayoutMode { didSet { save() } }
    public var recentWorkspaces: [String] { didSet { save() } }

    public var syncMode: SyncTransportMode { didSet { save() } }
    public var webDAVServerURL: String { didSet { save() } }
    public var webDAVUsername: String { didSet { save() } }
    public var webDAVPassword: String { didSet { save() } }
    public var webDAVPassphrase: String { didSet { save() } }
    public var linkedVaultPath: String { didSet { save() } }
    public var folderSyncPath: String { didSet { save() } }
    public var autoLockMinutes: Int { didSet { save() } }
    public var vimModeEnabled: Bool { didSet { save() } }
    public var dailyNoteTag: String { didSet { save() } }
    public var dailyNoteDateFormat: String { didSet { save() } }
    public var showAsTable: Bool { didSet { save() } }

    public var availableThemes: [EngramTheme]
    public let customThemesDirectory: URL?

    public init(customThemesDirectory: URL? = nil) {
        self.customThemesDirectory = customThemesDirectory
        let loaded: Stored
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(Stored.self, from: data) {
            loaded = decoded
        } else {
            loaded = Stored()
        }
        self.followSystemAppearance = loaded.followSystemAppearance
        self.themeID = loaded.themeID
        self.lightThemeID = loaded.lightThemeID
        self.darkThemeID = loaded.darkThemeID
        self.typography = loaded.typography
        self.listDensity = loaded.listDensity
        self.hideAttachmentsInList = loaded.hideAttachmentsInList
        self.showTagsInList = loaded.showTagsInList
        self.touchIDEnabled = loaded.touchIDEnabled
        self.sortOrder = loaded.sortOrder
        self.layoutMode = loaded.layoutMode
        self.recentWorkspaces = loaded.recentWorkspaces

        self.syncMode = loaded.syncMode
        self.webDAVServerURL = loaded.webDAVServerURL
        self.webDAVUsername = loaded.webDAVUsername
        self.webDAVPassword = loaded.webDAVPassword
        self.webDAVPassphrase = loaded.webDAVPassphrase
        self.linkedVaultPath = loaded.linkedVaultPath
        self.folderSyncPath = loaded.folderSyncPath
        self.autoLockMinutes = loaded.autoLockMinutes
        self.vimModeEnabled = loaded.vimModeEnabled
        self.dailyNoteTag = loaded.dailyNoteTag
        self.dailyNoteDateFormat = loaded.dailyNoteDateFormat
        self.showAsTable = loaded.showAsTable

        self.availableThemes = EngramTheme.loadAll(customThemesDirectory: customThemesDirectory)
    }

    public func activeTheme(for systemColorScheme: ColorScheme) -> EngramTheme {
        let id: String
        if followSystemAppearance {
            id = (systemColorScheme == .dark) ? darkThemeID : lightThemeID
        } else {
            id = themeID
        }
        return availableThemes.first { $0.id == id } ?? .graphite
    }

    public func setFollowSystemAppearance(_ enabled: Bool, currentColorScheme: ColorScheme) {
        if !enabled && followSystemAppearance {
            themeID = activeTheme(for: currentColorScheme).id
        }
        followSystemAppearance = enabled
    }

    public func zoomIn() {
        typography.fontSize = min(32, typography.fontSize + 1)
    }

    public func zoomOut() {
        typography.fontSize = max(11, typography.fontSize - 1)
    }

    public func zoomReset() {
        typography.fontSize = 16
    }

    public var isDefaultEditorSettings: Bool {
        typography == TypographySettings() && vimModeEnabled == false
    }

    public func resetEditorDefaults() {
        typography = TypographySettings()
        vimModeEnabled = false
    }

    public func recordRecentWorkspace(_ tag: String) {
        recentWorkspaces.removeAll { $0.caseInsensitiveCompare(tag) == .orderedSame }
        recentWorkspaces.insert(tag, at: 0)
        if recentWorkspaces.count > 8 {
            recentWorkspaces = Array(recentWorkspaces.prefix(8))
        }
    }

    private func save() {
        let stored = Stored(
            followSystemAppearance: followSystemAppearance,
            themeID: themeID,
            lightThemeID: lightThemeID,
            darkThemeID: darkThemeID,
            typography: typography,
            listDensity: listDensity,
            hideAttachmentsInList: hideAttachmentsInList,
            showTagsInList: showTagsInList,
            touchIDEnabled: touchIDEnabled,
            sortOrder: sortOrder,
            layoutMode: layoutMode,
            recentWorkspaces: recentWorkspaces,
            syncMode: syncMode,
            webDAVServerURL: webDAVServerURL,
            webDAVUsername: webDAVUsername,
            webDAVPassword: webDAVPassword,
            webDAVPassphrase: webDAVPassphrase,
            linkedVaultPath: linkedVaultPath,
            folderSyncPath: folderSyncPath,
            autoLockMinutes: autoLockMinutes,
            vimModeEnabled: vimModeEnabled,
            dailyNoteTag: dailyNoteTag,
            dailyNoteDateFormat: dailyNoteDateFormat,
            showAsTable: showAsTable
        )
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
