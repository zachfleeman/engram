import Foundation
import CAdwaita

/// Custom minimal pure-fill symbolic SVG icons matching Apple SF Symbols.
/// Uses strictly filled `<path fill="#2e3436" fill-rule="evenodd">` geometry (no SVG strokes)
/// so GTK4's symbolic icon renderer tints every icon cleanly to live theme/hover/accent CSS colors.
enum EngramIcons {
    private static let iconVersion = "v2"

    static func register() {
        let fm = FileManager.default
        let cacheRoot: URL = {
            if let xdg = ProcessInfo.processInfo.environment["XDG_CACHE_HOME"], !xdg.isEmpty {
                return URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("engram/icons", isDirectory: true)
            }
            return fm.homeDirectoryForCurrentUser.appendingPathComponent(".cache/engram/icons", isDirectory: true)
        }()

        let themeRoot = cacheRoot.appendingPathComponent("hicolor", isDirectory: true)
        let actionsDir = themeRoot.appendingPathComponent("scalable/actions", isDirectory: true)
        let versionFile = cacheRoot.appendingPathComponent(".icons-version")

        let currentVer = try? String(contentsOf: versionFile, encoding: .utf8)
        if currentVer != iconVersion || !fm.fileExists(atPath: actionsDir.path) {
            try? fm.createDirectory(at: actionsDir, withIntermediateDirectories: true)

            let indexTheme = """
            [Icon Theme]
            Name=Hicolor
            Comment=Engram Symbolic Icons
            Directories=scalable/actions

            [scalable/actions]
            Size=16
            MinSize=8
            MaxSize=512
            Type=Scalable
            Context=Actions
            """
            try? indexTheme.write(to: themeRoot.appendingPathComponent("index.theme"), atomically: true, encoding: .utf8)

            for (name, pathData) in paths {
                let svg = """
                <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16"><path fill="#2e3436" fill-rule="evenodd" d="\(pathData)"/></svg>
                """
                let fileURL = actionsDir.appendingPathComponent("\(name).svg")
                try? svg.write(to: fileURL, atomically: true, encoding: .utf8)
            }
            try? iconVersion.write(to: versionFile, atomically: true, encoding: .utf8)
        }

        engram_icon_theme_add_search_path(cacheRoot.path)
    }

    private static let paths: [String: String] = [
        // note.text — rounded sheet outline + 3 hairline text bars
        "engram-notes-symbolic":
            "M4.2 1.5h7.6A2.2 2.2 0 0 1 14 3.7v8.6a2.2 2.2 0 0 1-2.2 2.2H4.2A2.2 2.2 0 0 1 2 12.3V3.7A2.2 2.2 0 0 1 4.2 1.5Zm0 1.3a.9.9 0 0 0-.9.9v8.6a.9.9 0 0 0 .9.9h7.6a.9.9 0 0 0 .9-.9V3.7a.9.9 0 0 0-.9-.9H4.2ZM5.4 5h5.2a.62.62 0 1 1 0 1.24H5.4A.62.62 0 1 1 5.4 5Zm0 2.5h5.2a.62.62 0 1 1 0 1.24H5.4a.62.62 0 1 1 0-1.24Zm0 2.5h3.4a.62.62 0 1 1 0 1.24H5.4a.62.62 0 1 1 0-1.24Z",

        // tray — crisp open inbox tray
        "engram-untagged-symbolic":
            "M4.3 2.2h7.4a1.6 1.6 0 0 1 1.54 1.18l1.23 4.65c.02.09.03.18.03.27v3.6a1.9 1.9 0 0 1-1.9 1.9H3.4a1.9 1.9 0 0 1-1.9-1.9V8.3c0-.09.01-.18.03-.27l1.23-4.65A1.6 1.6 0 0 1 4.3 2.2Zm0 1.3a.3.3 0 0 0-.29.22L2.88 8h2.66c.24 0 .46.13.57.34l.56 1.06h2.66l.56-1.06a.64.64 0 0 1 .57-.34h2.66l-1.13-4.28a.3.3 0 0 0-.29-.22H4.3ZM2.8 9.3v2.6a.6.6 0 0 0 .6.6h9.2a.6.6 0 0 0 .6-.6V9.3h-2.34l-.56 1.06a.65.65 0 0 1-.57.34H6.27a.65.65 0 0 1-.57-.34L5.14 9.3H2.8Z",

        // checkmark.circle — crisp hollow circle + check
        "engram-todo-symbolic":
            "M8 1.5a6.5 6.5 0 1 1 0 13 6.5 6.5 0 0 1 0-13Zm0 1.3a5.2 5.2 0 1 0 0 10.4A5.2 5.2 0 0 0 8 2.8Zm3.14 3.1a.65.65 0 0 1 .02.92l-3.6 3.7a.65.65 0 0 1-.93 0L4.84 8.75a.65.65 0 1 1 .92-.92l1.33 1.32 3.13-3.23a.65.65 0 0 1 .92-.02Z",

        // sun.max — crisp hollow sun circle + 8 minimal rays
        "engram-today-symbolic":
            "M8 4.8a3.2 3.2 0 1 1 0 6.4 3.2 3.2 0 0 1 0-6.4Zm0 1.3a1.9 1.9 0 1 0 0 3.8 1.9 1.9 0 0 0 0-3.8ZM8 1.2a.65.65 0 0 1 .65.65v1.2a.65.65 0 1 1-1.3 0v-1.2A.65.65 0 0 1 8 1.2Zm0 11.1a.65.65 0 0 1 .65.65v1.2a.65.65 0 1 1-1.3 0v-1.2a.65.65 0 0 1 .65-.65ZM1.2 8a.65.65 0 0 1 .65-.65h1.2a.65.65 0 1 1 0 1.3h-1.2A.65.65 0 0 1 1.2 8Zm11.1 0a.65.65 0 0 1 .65-.65h1.2a.65.65 0 1 1 0 1.3h-1.2a.65.65 0 0 1-.65-.65ZM3.19 3.19a.65.65 0 0 1 .92 0l.85.85a.65.65 0 1 1-.92.92l-.85-.85a.65.65 0 0 1 0-.92Zm7.85 7.85a.65.65 0 0 1 .92 0l.85.85a.65.65 0 1 1-.92.92l-.85-.85a.65.65 0 0 1 0-.92Zm1.77-7.85a.65.65 0 0 1 0 .92l-.85.85a.65.65 0 1 1-.92-.92l.85-.85a.65.65 0 0 1 .92 0Zm-7.85 7.85a.65.65 0 0 1 0 .92l-.85.85a.65.65 0 1 1-.92-.92l.85-.85a.65.65 0 0 1 .92 0Z",

        // lock — sleek hollow padlock + shackle
        "engram-locked-symbolic":
            "M8 1.6a3.3 3.3 0 0 1 3.3 3.3V6.8h.3a1.9 1.9 0 0 1 1.9 1.9v3.9a1.9 1.9 0 0 1-1.9 1.9H4.4a1.9 1.9 0 0 1-1.9-1.9V8.7a1.9 1.9 0 0 1 1.9-1.9h.3V4.9A3.3 3.3 0 0 1 8 1.6Zm0 1.3a2 2 0 0 0-2 2V6.8h4V4.9a2 2 0 0 0-2-2ZM4.4 8.1a.6.6 0 0 0-.6.6v3.9a.6.6 0 0 0 .6.6h7.2a.6.6 0 0 0 .6-.6V8.7a.6.6 0 0 0-.6-.6H4.4Z",

        // archivebox — crisp lid + hollow lower box + handle bar
        "engram-archive-symbolic":
            "M2.6 2h10.8a1.1 1.1 0 0 1 1.1 1.1v1.8a1.1 1.1 0 0 1-1.1 1.1h-.2v6.3a1.7 1.7 0 0 1-1.7 1.7h-7a1.7 1.7 0 0 1-1.7-1.7V6h-.2a1.1 1.1 0 0 1-1.1-1.1V3.1A1.1 1.1 0 0 1 2.6 2Zm.2 1.3v1.4h10.4V3.3H2.8ZM4.1 6v6.3a.4.4 0 0 0 .4.4h7a.4.4 0 0 0 .4-.4V6H4.1Zm2.3 2.1h3.2a.62.62 0 1 1 0 1.24H6.4a.62.62 0 1 1 0-1.24Z",

        // trash — minimal hollow bin + handle + 2 inner flutes
        "engram-trash-symbolic":
            "M6.4 1.6h3.2a1.2 1.2 0 0 1 1.2 1.2v.8h2.6a.65.65 0 1 1 0 1.3h-.72l-.62 7.9A1.8 1.8 0 0 1 10.27 14.5H5.73a1.8 1.8 0 0 1-1.79-1.7L3.32 4.9H2.6a.65.65 0 1 1 0-1.3h2.6v-.8a1.2 1.2 0 0 1 1.2-1.2Zm.1 2h3v-.7h-3v.7ZM4.63 4.9l.6 7.8a.5.5 0 0 0 .5.5h4.54a.5.5 0 0 0 .5-.5l.6-7.8H4.63Zm2.07 1.9a.6.6 0 0 1 .6.6v3.7a.6.6 0 1 1-1.2 0V7.4a.6.6 0 0 1 .6-.6Zm2.6 0a.6.6 0 0 1 .6.6v3.7a.6.6 0 1 1-1.2 0V7.4a.6.6 0 0 1 .6-.6Z",

        // arrow.triangle.2.circlepath — clean Apple dual-arc circular refresh arrows
        "engram-sync-symbolic":
            "M8 1.8c2.4 0 4.48 1.36 5.51 3.36V3.55a.65.65 0 1 1 1.3 0v3.3a.65.65 0 0 1-.65.65h-3.3a.65.65 0 1 1 0-1.3h1.6A4.9 4.9 0 0 0 3.7 5.65a.65.65 0 1 1-1.13-.65A6.2 6.2 0 0 1 8 1.8Zm5.43 8.55a.65.65 0 0 1 .24.89A6.2 6.2 0 0 1 2.49 10.84v1.61a.65.65 0 1 1-1.3 0v-3.3a.65.65 0 0 1 .65-.65h3.3a.65.65 0 1 1 0 1.3H3.54a4.9 4.9 0 0 0 8.76.55.65.65 0 0 1 1.13 0Z",

        // gearshape — clean minimalist Apple-style outline gear
        "engram-settings-symbolic":
            "M6.7 1.6h2.6l.35 1.6a5.1 5.1 0 0 1 1.28.74l1.55-.52 1.3 2.25-1.2 1.1c.07.4.11.81.11 1.23 0 .42-.04.83-.11 1.23l1.2 1.1-1.3 2.25-1.55-.52c-.39.3-.82.55-1.28.74l-.35 1.6H6.7l-.35-1.6a5.1 5.1 0 0 1-1.28-.74l-1.55.52-1.3-2.25 1.2-1.1A5.4 5.4 0 0 1 3.31 8c0-.42.04-.83.11-1.23l-1.2-1.1 1.3-2.25 1.55.52c.39-.3.82-.55 1.28-.74L6.7 1.6Zm1.02 1.3-.3 1.36-.34.12c-.52.18-1 .46-1.42.82l-.27.24-1.32-.44-.48.83 1.02.93-.08.35a4.1 4.1 0 0 0 0 1.78l.08.35-1.02.93.48.83 1.32-.44.27.24c.42.36.9.64 1.42.82l.34.12.3 1.36h.56l.3-1.36.34-.12c.52-.18 1-.46 1.42-.82l.27-.24 1.32.44.48-.83-1.02-.93.08-.35a4.1 4.1 0 0 0 0-1.78l-.08-.35 1.02-.93-.48-.83-1.32.44-.27-.24a4 4 0 0 0-1.42-.82l-.34-.12-.3-1.36h-.56ZM8 5.6a2.4 2.4 0 1 1 0 4.8 2.4 2.4 0 0 1 0-4.8Zm0 1.3a1.1 1.1 0 1 0 0 2.2 1.1 1.1 0 0 0 0-2.2Z",

        // square.and.pencil — iconic Apple compose icon
        "engram-compose-symbolic":
            "M4 2.2h4.7a.65.65 0 1 1 0 1.3H4a.7.7 0 0 0-.7.7v7.8a.7.7 0 0 0 .7.7h7.8a.7.7 0 0 0 .7-.7V7.3a.65.65 0 1 1 1.3 0V12a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V4.2a2 2 0 0 1 2-2Zm8.15-.12a1.45 1.45 0 0 1 2.05 2.05l-5.7 5.7a.65.65 0 0 1-.29.17l-2.3.62a.65.65 0 0 1-.8-.8l.62-2.3a.65.65 0 0 1 .17-.29l5.7-5.7.55.55Zm.92.92a.15.15 0 0 0-.21 0l-5.4 5.4-.33 1.24 1.24-.33 5.4-5.4a.15.15 0 0 0 0-.21l-.7-.7Z",

        // sidebar.left — Apple hollow window with sidebar divider & 3 tiny lines
        "engram-sidebar-symbolic":
            "M3.4 2.2h9.2A2.1 2.1 0 0 1 14.7 4.3v7.4a2.1 2.1 0 0 1-2.1 2.1H3.4a2.1 2.1 0 0 1-2.1-2.1V4.3a2.1 2.1 0 0 1 2.1-2.1Zm0 1.3a.8.8 0 0 0-.8.8v7.4a.8.8 0 0 0 .8.8h2.2V3.5H3.4Zm3.5 0v9h5.7a.8.8 0 0 0 .8-.8V4.3a.8.8 0 0 0-.8-.8H6.9ZM3.4 5.2h1.3a.5.5 0 1 1 0 1H3.4a.5.5 0 1 1 0-1Zm0 2.3h1.3a.5.5 0 1 1 0 1H3.4a.5.5 0 1 1 0-1Zm0 2.3h1.3a.5.5 0 1 1 0 1H3.4a.5.5 0 1 1 0-1Z",

        // chevron.left
        "engram-back-symbolic":
            "M10.46 3.14a.65.65 0 0 1 0 .92L6.52 8l3.94 3.94a.65.65 0 1 1-.92.92l-4.4-4.4a.65.65 0 0 1 0-.92l4.4-4.4a.65.65 0 0 1 .92 0Z",

        // chevron.right
        "engram-forward-symbolic":
            "M5.54 3.14a.65.65 0 0 1 .92 0l4.4 4.4a.65.65 0 0 1 0 .92l-4.4 4.4a.65.65 0 1 1-.92-.92L9.48 8 5.54 4.06a.65.65 0 0 1 0-.92Z",

        // small disclosure chevrons
        "engram-chevron-right-symbolic":
            "M6.14 4.34a.65.65 0 0 1 .92 0l3.2 3.2a.65.65 0 0 1 0 .92l-3.2 3.2a.65.65 0 1 1-.92-.92L8.88 8 6.14 5.26a.65.65 0 0 1 0-.92Z",
        "engram-chevron-down-symbolic":
            "M4.34 6.14a.65.65 0 0 1 .92 0L8 8.88l2.74-2.74a.65.65 0 1 1 .92.92l-3.2 3.2a.65.65 0 0 1-.92 0l-3.2-3.2a.65.65 0 0 1 0-.92Z",

        // info.circle — crisp Apple hollow circle with 'i'
        "engram-info-symbolic":
            "M8 1.5a6.5 6.5 0 1 1 0 13 6.5 6.5 0 0 1 0-13Zm0 1.3a5.2 5.2 0 1 0 0 10.4A5.2 5.2 0 0 0 8 2.8Zm0 1.75a.82.82 0 1 1 0 1.64.82.82 0 0 1 0-1.64Zm0 2.55a.65.65 0 0 1 .65.65v3.3a.65.65 0 1 1-1.3 0v-3.3A.65.65 0 0 1 8 7.1Z",

        // ellipsis.circle — crisp Apple hollow circle with 3 balanced dots
        "engram-more-symbolic":
            "M8 1.5a6.5 6.5 0 1 1 0 13 6.5 6.5 0 0 1 0-13Zm0 1.3a5.2 5.2 0 1 0 0 10.4A5.2 5.2 0 0 0 8 2.8ZM5.1 7.15a.85.85 0 1 1 0 1.7.85.85 0 0 1 0-1.7Zm2.9 0a.85.85 0 1 1 0 1.7.85.85 0 0 1 0-1.7Zm2.9 0a.85.85 0 1 1 0 1.7.85.85 0 0 1 0-1.7Z",

        // pin — delicate Apple diagonal pushpin
        "engram-pin-symbolic":
            "M9.7 2.1a.65.65 0 0 1 .92 0l3.28 3.28a.65.65 0 0 1-.46 1.11h-.64l-2.1 2.1.3 1.48a.65.65 0 0 1-.18.59l-.84.84a.65.65 0 0 1-.92 0L6.68 9.12l-3.1 3.1a.65.65 0 1 1-.92-.92l3.1-3.1-2.38-2.38a.65.65 0 0 1 0-.92l.84-.84a.65.65 0 0 1 .59-.18l1.48.3 2.1-2.1v-.64c0-.17.07-.34.19-.46l1.12.12Zm.46 1.38-2.46 2.46a.65.65 0 0 1-.59.18l-1.5-.3-.18.18 4.45 4.45.18-.18-.3-1.5a.65.65 0 0 1 .18-.59l2.46-2.46-2.24-2.24Z",

        // circle.lefthalf.filled — crisp Apple Appearance icon
        "engram-appearance-symbolic":
            "M8 1.5a6.5 6.5 0 1 1 0 13 6.5 6.5 0 0 1 0-13Zm0 1.3a5.2 5.2 0 1 0 0 10.4A5.2 5.2 0 0 0 8 2.8Zm0 .7a4.5 4.5 0 0 0 0 9V3.5Z",

        // sparkles — crisp monochrome four-point star matching Apple SF Symbols
        "engram-agents-symbolic":
            "M6.5 1.5c.3 2.5 1.5 3.7 4 4-2.5.3-3.7 1.5-4 4-.3-2.5-1.5-3.7-4-4 2.5-.3 3.7-1.5 4-4Zm5.5 7.5c.2 1.3.9 2 2.2 2.2-1.3.2-2 .9-2.2 2.2-.2-1.3-.9-2-2.2-2.2 1.3-.2 2-.9 2.2-2.2Z",
    ]
}
