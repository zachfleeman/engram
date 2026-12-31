import Foundation
import EngramCore
import EngramSync

/// Mutually exclusive sync transport per library (matching Apple `SyncTransportMode`).
enum LinuxSyncMode: String, Codable, CaseIterable, Equatable {
    case none
    case icloud
    case webdav
    case linkedFolder
    case folderSync

    var label: String {
        switch self {
        case .none: "Off"
        case .icloud: "iCloud"
        case .webdav: "WebDAV"
        case .linkedFolder: "Linked Folder"
        case .folderSync: "Folder Sync"
        }
    }
}

struct LinuxPreferences: Codable, Equatable {
    var followSystemTheme: Bool = true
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
    var syncMode: LinuxSyncMode = .none
    var cloudKitAPIToken: String = ""
    var cloudKitWebAuthToken: String? = nil
    var cloudKitEnvironment: CloudKitWebEnvironment = .production
    var webDAVServerURL: String = ""
    var webDAVUsername: String = ""
    var webDAVPassword: String = ""
    var webDAVEncryptionPassphrase: String = ""
    var webDAVConnected: Bool = false
    var linkedVaultPath: String? = nil
    var folderSyncPath: String? = nil
    var autoLockMinutes: Int = 15
    var lastNoteID: String? = nil
    var windowWidth: Int32 = 1280
    var windowHeight: Int32 = 820
    var sidebarWidth: Int32 = 220
    var noteListWidth: Int32 = 290

    var effectiveCloudKitAPIToken: String {
        let custom = cloudKitAPIToken.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? EngramCoreVersion.defaultCloudKitWebAPIToken : custom
    }

    var hasICloudCredentials: Bool {
        !effectiveCloudKitAPIToken.isEmpty && !(cloudKitWebAuthToken ?? "").isEmpty
    }

    var hasWebDAVURL: Bool {
        !webDAVServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// True only when the single selected `syncMode` has the settings required to run.
    var isActiveSyncConfigured: Bool {
        switch syncMode {
        case .none: return false
        case .icloud: return hasICloudCredentials
        case .webdav: return hasWebDAVURL && webDAVConnected
        case .linkedFolder: return !(linkedVaultPath ?? "").isEmpty
        case .folderSync: return !(folderSyncPath ?? "").isEmpty
        }
    }

    enum CodingKeys: String, CodingKey {
        case followSystemTheme
        case followSystemAppearance // legacy migration key
        case lightThemeID, darkThemeID, typography, sortOrder, listDensity, showTagsInList
        case layoutMode, syncMode
        case cloudKitAPIToken, cloudKitWebAuthToken, cloudKitEnvironment
        case webDAVServerURL, webDAVUsername, webDAVPassword, webDAVEncryptionPassphrase, webDAVConnected
        case linkedVaultPath, folderSyncPath, autoLockMinutes, lastNoteID
        case windowWidth, windowHeight, sidebarWidth, noteListWidth
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = LinuxPreferences()
        followSystemTheme = (try? c.decodeIfPresent(Bool.self, forKey: .followSystemTheme))
            ?? (try? c.decodeIfPresent(Bool.self, forKey: .followSystemAppearance))
            ?? def.followSystemTheme
        lightThemeID = (try? c.decodeIfPresent(String.self, forKey: .lightThemeID)) ?? def.lightThemeID
        darkThemeID = (try? c.decodeIfPresent(String.self, forKey: .darkThemeID)) ?? def.darkThemeID
        typography = (try? c.decodeIfPresent(TypographySettings.self, forKey: .typography)) ?? def.typography
        sortOrder = (try? c.decodeIfPresent(NoteSortOrder.self, forKey: .sortOrder)) ?? def.sortOrder
        listDensity = (try? c.decodeIfPresent(NoteListDensity.self, forKey: .listDensity)) ?? def.listDensity
        showTagsInList = (try? c.decodeIfPresent(Bool.self, forKey: .showTagsInList)) ?? def.showTagsInList
        layoutMode = (try? c.decodeIfPresent(EditorLayoutMode.self, forKey: .layoutMode)) ?? def.layoutMode
        cloudKitAPIToken = (try? c.decodeIfPresent(String.self, forKey: .cloudKitAPIToken)) ?? ""
        cloudKitWebAuthToken = try? c.decodeIfPresent(String.self, forKey: .cloudKitWebAuthToken)
        cloudKitEnvironment = (try? c.decodeIfPresent(CloudKitWebEnvironment.self, forKey: .cloudKitEnvironment)) ?? .production
        webDAVServerURL = (try? c.decodeIfPresent(String.self, forKey: .webDAVServerURL)) ?? ""
        webDAVUsername = (try? c.decodeIfPresent(String.self, forKey: .webDAVUsername)) ?? ""
        webDAVPassword = (try? c.decodeIfPresent(String.self, forKey: .webDAVPassword)) ?? ""
        webDAVEncryptionPassphrase = (try? c.decodeIfPresent(String.self, forKey: .webDAVEncryptionPassphrase)) ?? ""
        webDAVConnected = (try? c.decodeIfPresent(Bool.self, forKey: .webDAVConnected)) ?? !webDAVServerURL.isEmpty
        linkedVaultPath = try? c.decodeIfPresent(String.self, forKey: .linkedVaultPath)
        folderSyncPath = try? c.decodeIfPresent(String.self, forKey: .folderSyncPath)
        autoLockMinutes = (try? c.decodeIfPresent(Int.self, forKey: .autoLockMinutes)) ?? def.autoLockMinutes
        lastNoteID = try? c.decodeIfPresent(String.self, forKey: .lastNoteID)
        windowWidth = (try? c.decodeIfPresent(Int32.self, forKey: .windowWidth)) ?? def.windowWidth
        windowHeight = (try? c.decodeIfPresent(Int32.self, forKey: .windowHeight)) ?? def.windowHeight
        sidebarWidth = (try? c.decodeIfPresent(Int32.self, forKey: .sidebarWidth)) ?? def.sidebarWidth
        noteListWidth = (try? c.decodeIfPresent(Int32.self, forKey: .noteListWidth)) ?? def.noteListWidth

        if let explicitMode = try? c.decodeIfPresent(LinuxSyncMode.self, forKey: .syncMode) {
            syncMode = explicitMode
        } else if !cloudKitAPIToken.isEmpty && !(cloudKitWebAuthToken ?? "").isEmpty {
            syncMode = .icloud
        } else if !webDAVServerURL.isEmpty {
            syncMode = .webdav
        } else if linkedVaultPath != nil {
            syncMode = .linkedFolder
        } else if folderSyncPath != nil {
            syncMode = .folderSync
        } else {
            syncMode = .none
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(followSystemTheme, forKey: .followSystemTheme)
        try c.encode(lightThemeID, forKey: .lightThemeID)
        try c.encode(darkThemeID, forKey: .darkThemeID)
        try c.encode(typography, forKey: .typography)
        try c.encode(sortOrder, forKey: .sortOrder)
        try c.encode(listDensity, forKey: .listDensity)
        try c.encode(showTagsInList, forKey: .showTagsInList)
        try c.encode(layoutMode, forKey: .layoutMode)
        try c.encode(syncMode, forKey: .syncMode)
        try c.encode(cloudKitAPIToken, forKey: .cloudKitAPIToken)
        try c.encodeIfPresent(cloudKitWebAuthToken, forKey: .cloudKitWebAuthToken)
        try c.encode(cloudKitEnvironment, forKey: .cloudKitEnvironment)
        try c.encode(webDAVServerURL, forKey: .webDAVServerURL)
        try c.encode(webDAVUsername, forKey: .webDAVUsername)
        try c.encode(webDAVPassword, forKey: .webDAVPassword)
        try c.encode(webDAVEncryptionPassphrase, forKey: .webDAVEncryptionPassphrase)
        try c.encode(webDAVConnected, forKey: .webDAVConnected)
        try c.encodeIfPresent(linkedVaultPath, forKey: .linkedVaultPath)
        try c.encodeIfPresent(folderSyncPath, forKey: .folderSyncPath)
        try c.encode(autoLockMinutes, forKey: .autoLockMinutes)
        try c.encodeIfPresent(lastNoteID, forKey: .lastNoteID)
        try c.encode(windowWidth, forKey: .windowWidth)
        try c.encode(windowHeight, forKey: .windowHeight)
        try c.encode(sidebarWidth, forKey: .sidebarWidth)
        try c.encode(noteListWidth, forKey: .noteListWidth)
    }

    func resolvedTheme(systemIsDark: Bool, externalSystemTheme: EngramTheme? = nil) -> EngramTheme {
        if followSystemTheme {
            if let externalSystemTheme {
                return externalSystemTheme
            }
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
        var prefs: LinuxPreferences
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(LinuxPreferences.self, from: data) {
            prefs = decoded
        } else {
            prefs = LinuxPreferences()
        }

        // Hydrate credentials from the Linux Secret Service (GNOME Keyring / KWallet) when present,
        // and auto-migrate any legacy plaintext tokens out of preferences.json into the keyring.
        var migrated = false
        if let kToken = LinuxSecretStore.lookup(account: LinuxSecretStore.cloudKitWebAuthAccount) {
            prefs.cloudKitWebAuthToken = kToken
        } else if let plainToken = prefs.cloudKitWebAuthToken, !plainToken.isEmpty {
            if LinuxSecretStore.store(account: LinuxSecretStore.cloudKitWebAuthAccount, label: "Engram iCloud Session", secret: plainToken) {
                migrated = true
            }
        }

        if let kPass = LinuxSecretStore.lookup(account: LinuxSecretStore.webDAVPasswordAccount) {
            prefs.webDAVPassword = kPass
        } else if !prefs.webDAVPassword.isEmpty {
            if LinuxSecretStore.store(account: LinuxSecretStore.webDAVPasswordAccount, label: "Engram WebDAV Password", secret: prefs.webDAVPassword) {
                migrated = true
            }
        }

        if let kPhrase = LinuxSecretStore.lookup(account: LinuxSecretStore.webDAVPassphraseAccount) {
            prefs.webDAVEncryptionPassphrase = kPhrase
        } else if !prefs.webDAVEncryptionPassphrase.isEmpty {
            if LinuxSecretStore.store(account: LinuxSecretStore.webDAVPassphraseAccount, label: "Engram WebDAV Encryption Passphrase", secret: prefs.webDAVEncryptionPassphrase) {
                migrated = true
            }
        }

        if migrated {
            prefs.save()
        }
        return prefs
    }

    func save(clearEmptySecrets: Bool = false) {
        let url = Self.configFileURL()
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        // Persist sensitive tokens/passwords in the Linux system keyring whenever available,
        // avoiding plaintext secrets on disk in preferences.json.
        // Only clear keyring entries on explicit user action (Sign Out / Save & Connect),
        // never as a side-effect of routine UI preference saves when the keyring may be locked.
        var diskCopy = self
        if let token = cloudKitWebAuthToken, !token.isEmpty {
            if LinuxSecretStore.store(account: LinuxSecretStore.cloudKitWebAuthAccount, label: "Engram iCloud Session", secret: token) {
                diskCopy.cloudKitWebAuthToken = nil
            }
        } else if clearEmptySecrets {
            LinuxSecretStore.clear(account: LinuxSecretStore.cloudKitWebAuthAccount)
        }

        if !webDAVPassword.isEmpty {
            if LinuxSecretStore.store(account: LinuxSecretStore.webDAVPasswordAccount, label: "Engram WebDAV Password", secret: webDAVPassword) {
                diskCopy.webDAVPassword = ""
            }
        } else if clearEmptySecrets {
            LinuxSecretStore.clear(account: LinuxSecretStore.webDAVPasswordAccount)
        }

        if !webDAVEncryptionPassphrase.isEmpty {
            if LinuxSecretStore.store(account: LinuxSecretStore.webDAVPassphraseAccount, label: "Engram WebDAV Encryption Passphrase", secret: webDAVEncryptionPassphrase) {
                diskCopy.webDAVEncryptionPassphrase = ""
            }
        } else if clearEmptySecrets {
            LinuxSecretStore.clear(account: LinuxSecretStore.webDAVPassphraseAccount)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(diskCopy) {
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}
