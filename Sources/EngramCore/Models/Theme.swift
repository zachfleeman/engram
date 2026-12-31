import Foundation

public enum MarkupDisplayMode: String, Codable, Sendable, CaseIterable {
    case hide
    case dim
    case show

    public var label: String {
        switch self {
        case .hide: "Hide Markdown"
        case .dim: "Dim Markdown"
        case .show: "Show Markdown"
        }
    }
}

public enum NoteListDensity: String, Codable, Sendable, CaseIterable {
    case compact
    case comfortable
    case expanded

    public var label: String {
        switch self {
        case .compact: "Compact"
        case .comfortable: "Comfortable"
        case .expanded: "Expanded"
        }
    }
}

public enum EditorLayoutMode: Int, Codable, Sendable, CaseIterable {
    case editorOnly = 1
    case listAndEditor = 2
    case allPanes = 3

    public var label: String {
        switch self {
        case .editorOnly: "Editor Only"
        case .listAndEditor: "Note List & Editor"
        case .allPanes: "All Panes"
        }
    }
}

public struct TypographySettings: Codable, Sendable, Equatable {
    public var bodyFontName: String
    public var headingFontName: String
    public var codeFontName: String
    public var fontSize: Double
    public var lineHeightMultiple: Double
    public var maxLineWidth: Double
    public var paragraphSpacing: Double
    public var firstLineHeadIndent: Double
    public var markupMode: MarkupDisplayMode
    public var typewriterMode: Bool
    public var autoSortCompletedTodos: Bool
    public var spellCheckEnabled: Bool
    public var grammarCheckEnabled: Bool
    public var linkPreviewsEnabled: Bool

    public init(
        bodyFontName: String = "Inter",
        headingFontName: String = "Inter",
        codeFontName: String = "JetBrains Mono",
        fontSize: Double = 16,
        lineHeightMultiple: Double = 1.55,
        maxLineWidth: Double = 720,
        paragraphSpacing: Double = 9,
        firstLineHeadIndent: Double = 0,
        markupMode: MarkupDisplayMode = .hide,
        typewriterMode: Bool = false,
        autoSortCompletedTodos: Bool = false,
        spellCheckEnabled: Bool = true,
        grammarCheckEnabled: Bool = false,
        linkPreviewsEnabled: Bool = false
    ) {
        self.bodyFontName = bodyFontName
        self.headingFontName = headingFontName
        self.codeFontName = codeFontName
        self.fontSize = fontSize
        self.lineHeightMultiple = lineHeightMultiple
        self.maxLineWidth = maxLineWidth
        self.paragraphSpacing = paragraphSpacing
        self.firstLineHeadIndent = firstLineHeadIndent
        self.markupMode = markupMode
        self.typewriterMode = typewriterMode
        self.autoSortCompletedTodos = autoSortCompletedTodos
        self.spellCheckEnabled = spellCheckEnabled
        self.grammarCheckEnabled = grammarCheckEnabled
        self.linkPreviewsEnabled = linkPreviewsEnabled
    }
}

/// Platform-neutral palette definition shared by AppKit/TextKit 2, SwiftUI, and HTML/PDF exporters.
public struct EngramTheme: Identifiable, Codable, Sendable, Equatable, Hashable {
    public struct Palette: Codable, Sendable, Equatable, Hashable {
        public var sidebarBg: String
        public var sidebarText: String
        public var sidebarDim: String
        public var sidebarSelection: String
        public var sidebarAccent: String

        public var listBg: String
        public var editorBg: String
        public var text: String
        public var dimText: String
        public var syntaxMarker: String
        public var heading: String
        public var accent: String
        public var link: String
        public var codeBg: String
        public var codeFg: String
        public var tagBg: String
        public var tagFg: String
        public var quoteBar: String
        public var quoteText: String
        public var selectionBg: String
        public var textSelectionBg: String
        public var hairline: String

        // Syntax highlighting semantic tokens
        public var synKeyword: String
        public var synString: String
        public var synNumber: String
        public var synComment: String
        public var synType: String
        public var synFunction: String

        // 5-color highlighter tints (RRGGBBAA)
        public var hlYellow: String
        public var hlGreen: String
        public var hlBlue: String
        public var hlPink: String
        public var hlViolet: String

        // Semantic status colors
        public var danger: String
        public var warning: String
        public var success: String

        public init(
            sidebarBg: String,
            sidebarText: String,
            sidebarDim: String,
            sidebarSelection: String,
            sidebarAccent: String,
            listBg: String,
            editorBg: String,
            text: String,
            dimText: String,
            syntaxMarker: String,
            heading: String,
            accent: String,
            link: String,
            codeBg: String,
            codeFg: String,
            tagBg: String,
            tagFg: String,
            quoteBar: String,
            quoteText: String,
            selectionBg: String,
            textSelectionBg: String,
            hairline: String,
            synKeyword: String,
            synString: String,
            synNumber: String,
            synComment: String,
            synType: String,
            synFunction: String,
            hlYellow: String,
            hlGreen: String,
            hlBlue: String,
            hlPink: String,
            hlViolet: String,
            danger: String,
            warning: String,
            success: String
        ) {
            self.sidebarBg = sidebarBg
            self.sidebarText = sidebarText
            self.sidebarDim = sidebarDim
            self.sidebarSelection = sidebarSelection
            self.sidebarAccent = sidebarAccent
            self.listBg = listBg
            self.editorBg = editorBg
            self.text = text
            self.dimText = dimText
            self.syntaxMarker = syntaxMarker
            self.heading = heading
            self.accent = accent
            self.link = link
            self.codeBg = codeBg
            self.codeFg = codeFg
            self.tagBg = tagBg
            self.tagFg = tagFg
            self.quoteBar = quoteBar
            self.quoteText = quoteText
            self.selectionBg = selectionBg
            self.textSelectionBg = textSelectionBg
            self.hairline = hairline
            self.synKeyword = synKeyword
            self.synString = synString
            self.synNumber = synNumber
            self.synComment = synComment
            self.synType = synType
            self.synFunction = synFunction
            self.hlYellow = hlYellow
            self.hlGreen = hlGreen
            self.hlBlue = hlBlue
            self.hlPink = hlPink
            self.hlViolet = hlViolet
            self.danger = danger
            self.warning = warning
            self.success = success
        }

        public func highlightHex(for color: HighlightColor) -> String {
            switch color {
            case .yellow: hlYellow
            case .green: hlGreen
            case .blue: hlBlue
            case .pink: hlPink
            case .violet: hlViolet
            }
        }
    }

    public var id: String
    public var name: String
    public var isDark: Bool
    public var palette: Palette

    public init(id: String, name: String, isDark: Bool, palette: Palette) {
        self.id = id
        self.name = name
        self.isDark = isDark
        self.palette = palette
    }

    public static func theme(id: String) -> EngramTheme {
        builtIn.first { $0.id == id } ?? graphite
    }

    // MARK: - 20+ Clean-Room Built-In Themes

    public static let graphite = EngramTheme(
        id: "graphite",
        name: "Graphite",
        isDark: false,
        palette: Palette(
            sidebarBg: "#282726", sidebarText: "#ECEAE7", sidebarDim: "#9E9A94",
            sidebarSelection: "#3A3836", sidebarAccent: "#E05252",
            listBg: "#F9F8F6", editorBg: "#FEFDFB",
            text: "#2A2826", dimText: "#726D67", syntaxMarker: "#B5B0A8",
            heading: "#181715", accent: "#D94343", link: "#D94343",
            codeBg: "#F3F1ED", codeFg: "#2E323B", tagBg: "#ECEAE5", tagFg: "#58534D",
            quoteBar: "#D94343", quoteText: "#5B5752",
            selectionBg: "#EFECE7", textSelectionBg: "#D943432E", hairline: "#E7E4DE",
            synKeyword: "#C6384B", synString: "#2C7A4B", synNumber: "#B85D00",
            synComment: "#8D8880", synType: "#2B6CB0", synFunction: "#6B46C1",
            hlYellow: "#FFF09A", hlGreen: "#C8F3CE", hlBlue: "#C7E4FF",
            hlPink: "#FFD0E0", hlViolet: "#E3D2FF",
            danger: "#D93838", warning: "#D97706", success: "#1E8E5A"
        )
    )

    public static let darkGraphite = EngramTheme(
        id: "dark-graphite",
        name: "Dark Graphite",
        isDark: true,
        palette: Palette(
            sidebarBg: "#1D1C1B", sidebarText: "#E6E2DC", sidebarDim: "#8F8A83",
            sidebarSelection: "#2D2B29", sidebarAccent: "#EB5E5E",
            listBg: "#22211F", editorBg: "#252422",
            text: "#E6E2DC", dimText: "#9B958D", syntaxMarker: "#635E58",
            heading: "#F7F4F0", accent: "#EB5E5E", link: "#F07070",
            codeBg: "#1C1B19", codeFg: "#DDD8D0", tagBg: "#312F2C", tagFg: "#C0B9B0",
            quoteBar: "#EB5E5E", quoteText: "#ADA79E",
            selectionBg: "#32302D", textSelectionBg: "#EB5E5E42", hairline: "#33312E",
            synKeyword: "#F27983", synString: "#87D37C", synNumber: "#F0A45D",
            synComment: "#736E68", synType: "#73B8F8", synFunction: "#C49BFF",
            hlYellow: "#856E1878", hlGreen: "#1F6F3D78", hlBlue: "#1E5B9A78",
            hlPink: "#8E285478", hlViolet: "#5A329278",
            danger: "#F26363", warning: "#F0A45D", success: "#62C987"
        )
    )

    public static let paper = EngramTheme(
        id: "paper",
        name: "Paper",
        isDark: false,
        palette: Palette(
            sidebarBg: "#F4F3F0", sidebarText: "#2A2927", sidebarDim: "#78756E",
            sidebarSelection: "#E7E5DF", sidebarAccent: "#C84B31",
            listBg: "#FAF9F6", editorBg: "#FDFCFA",
            text: "#252422", dimText: "#726F68", syntaxMarker: "#B5B1A8",
            heading: "#161514", accent: "#C84B31", link: "#B8432B",
            codeBg: "#F2F0EB", codeFg: "#35332F", tagBg: "#EBE8E0", tagFg: "#5A5750",
            quoteBar: "#C84B31", quoteText: "#5B5852",
            selectionBg: "#ECEAE3", textSelectionBg: "#C84B312B", hairline: "#E5E2DA",
            synKeyword: "#B83B2A", synString: "#2D754A", synNumber: "#B05B00",
            synComment: "#8E8A82", synType: "#2A6496", synFunction: "#6A42A8",
            hlYellow: "#FCEB97", hlGreen: "#C8EFCB", hlBlue: "#C7E2FA",
            hlPink: "#FACCD9", hlViolet: "#E2D0FA",
            danger: "#C83737", warning: "#C67108", success: "#238050"
        )
    )

    public static let ink = EngramTheme(
        id: "ink",
        name: "Ink",
        isDark: true,
        palette: Palette(
            sidebarBg: "#15171C", sidebarText: "#DDE1EB", sidebarDim: "#7E8596",
            sidebarSelection: "#232732", sidebarAccent: "#6E9EF8",
            listBg: "#191B22", editorBg: "#1C1F26",
            text: "#E0E4EE", dimText: "#8C93A6", syntaxMarker: "#545B6E",
            heading: "#F2F5FC", accent: "#6E9EF8", link: "#7FB0FF",
            codeBg: "#14171D", codeFg: "#CFD7EA", tagBg: "#262B38", tagFg: "#B2BCD4",
            quoteBar: "#6E9EF8", quoteText: "#9FA8BD",
            selectionBg: "#252A36", textSelectionBg: "#6E9EF840", hairline: "#282D3A",
            synKeyword: "#D38BF8", synString: "#89CF82", synNumber: "#EDAA68",
            synComment: "#666F85", synType: "#75B8FF", synFunction: "#7BD8E8",
            hlYellow: "#856E1878", hlGreen: "#1F6F3D78", hlBlue: "#1E5B9A78",
            hlPink: "#8E285478", hlViolet: "#5A329278",
            danger: "#F06B74", warning: "#EDAA68", success: "#72CC88"
        )
    )

    public static let dieci = EngramTheme(
        id: "dieci",
        name: "Dieci (True Black)",
        isDark: true,
        palette: Palette(
            sidebarBg: "#000000", sidebarText: "#EBEBEB", sidebarDim: "#7A7A7A",
            sidebarSelection: "#1C1C1E", sidebarAccent: "#FF453A",
            listBg: "#000000", editorBg: "#000000",
            text: "#EDEDED", dimText: "#8E8E93", syntaxMarker: "#525257",
            heading: "#FFFFFF", accent: "#FF453A", link: "#FF6961",
            codeBg: "#141416", codeFg: "#DCDCE0", tagBg: "#1C1C1E", tagFg: "#B8B8BE",
            quoteBar: "#FF453A", quoteText: "#A1A1A6",
            selectionBg: "#1C1C1E", textSelectionBg: "#FF453A44", hairline: "#242426",
            synKeyword: "#FF6482", synString: "#66D48A", synNumber: "#FFB340",
            synComment: "#636366", synType: "#64D2FF", synFunction: "#BF5AF2",
            hlYellow: "#8A710078", hlGreen: "#1E703878", hlBlue: "#0A5A9C78",
            hlPink: "#9A225678", hlViolet: "#642E9C78",
            danger: "#FF453A", warning: "#FF9F0A", success: "#30D158"
        )
    )

    public static let nord = EngramTheme(
        id: "nord",
        name: "Nord",
        isDark: true,
        palette: Palette(
            sidebarBg: "#242933", sidebarText: "#ECEFF4", sidebarDim: "#81A1C1",
            sidebarSelection: "#3B4252", sidebarAccent: "#88C0D0",
            listBg: "#2A303C", editorBg: "#2E3440",
            text: "#ECEFF4", dimText: "#9AA5B8", syntaxMarker: "#616E88",
            heading: "#F4F7FB", accent: "#88C0D0", link: "#81A1C1",
            codeBg: "#242933", codeFg: "#D8DEE9", tagBg: "#3B4252", tagFg: "#D8DEE9",
            quoteBar: "#88C0D0", quoteText: "#BAC3D4",
            selectionBg: "#3B4252", textSelectionBg: "#88C0D040", hairline: "#3B4252",
            synKeyword: "#81A1C1", synString: "#A3BE8C", synNumber: "#B48EAD",
            synComment: "#616E88", synType: "#8FBCBB", synFunction: "#88C0D0",
            hlYellow: "#EBCB8B45", hlGreen: "#A3BE8C45", hlBlue: "#88C0D045",
            hlPink: "#BF616A45", hlViolet: "#B48EAD45",
            danger: "#BF616A", warning: "#EBCB8B", success: "#A3BE8C"
        )
    )

    public static let dracula = EngramTheme(
        id: "dracula",
        name: "Dracula",
        isDark: true,
        palette: Palette(
            sidebarBg: "#21222C", sidebarText: "#F8F8F2", sidebarDim: "#8C95B8",
            sidebarSelection: "#343746", sidebarAccent: "#BD93F9",
            listBg: "#252734", editorBg: "#282A36",
            text: "#F8F8F2", dimText: "#9CA3C4", syntaxMarker: "#6272A4",
            heading: "#FFFFFF", accent: "#BD93F9", link: "#8BE9FD",
            codeBg: "#1E1F29", codeFg: "#F8F8F2", tagBg: "#383B4E", tagFg: "#FF79C6",
            quoteBar: "#BD93F9", quoteText: "#BDC3DF",
            selectionBg: "#44475A", textSelectionBg: "#BD93F945", hairline: "#3B3E52",
            synKeyword: "#FF79C6", synString: "#F1FA8C", synNumber: "#BD93F9",
            synComment: "#6272A4", synType: "#8BE9FD", synFunction: "#50FA7B",
            hlYellow: "#F1FA8C40", hlGreen: "#50FA7B40", hlBlue: "#8BE9FD40",
            hlPink: "#FF79C640", hlViolet: "#BD93F945",
            danger: "#FF5555", warning: "#FFB86C", success: "#50FA7B"
        )
    )

    public static let solarizedLight = EngramTheme(
        id: "solarized-light",
        name: "Solarized Light",
        isDark: false,
        palette: Palette(
            sidebarBg: "#EEE8D5", sidebarText: "#586E75", sidebarDim: "#93A1A1",
            sidebarSelection: "#E2DBC5", sidebarAccent: "#268BD2",
            listBg: "#F7F1DF", editorBg: "#FDF6E3",
            text: "#586E75", dimText: "#839496", syntaxMarker: "#93A1A1",
            heading: "#073642", accent: "#268BD2", link: "#268BD2",
            codeBg: "#EEE8D5", codeFg: "#586E75", tagBg: "#E6DFCB", tagFg: "#657B83",
            quoteBar: "#2AA198", quoteText: "#657B83",
            selectionBg: "#EEE8D5", textSelectionBg: "#268BD230", hairline: "#E4DEC9",
            synKeyword: "#859900", synString: "#2AA198", synNumber: "#D33682",
            synComment: "#93A1A1", synType: "#B58900", synFunction: "#268BD2",
            hlYellow: "#EEE098", hlGreen: "#CBE8B6", hlBlue: "#C4E2F2",
            hlPink: "#F5C6D6", hlViolet: "#D9CEF5",
            danger: "#DC322F", warning: "#CB4B16", success: "#859900"
        )
    )

    public static let solarizedDark = EngramTheme(
        id: "solarized-dark",
        name: "Solarized Dark",
        isDark: true,
        palette: Palette(
            sidebarBg: "#00212B", sidebarText: "#93A1A1", sidebarDim: "#657B83",
            sidebarSelection: "#073642", sidebarAccent: "#2AA198",
            listBg: "#002630", editorBg: "#002B36",
            text: "#93A1A1", dimText: "#657B83", syntaxMarker: "#586E75",
            heading: "#EEE8D5", accent: "#2AA198", link: "#268BD2",
            codeBg: "#073642", codeFg: "#93A1A1", tagBg: "#073642", tagFg: "#839496",
            quoteBar: "#2AA198", quoteText: "#839496",
            selectionBg: "#073642", textSelectionBg: "#2AA19840", hairline: "#0A3F4D",
            synKeyword: "#859900", synString: "#2AA198", synNumber: "#D33682",
            synComment: "#586E75", synType: "#B58900", synFunction: "#268BD2",
            hlYellow: "#B5890055", hlGreen: "#85990055", hlBlue: "#268BD255",
            hlPink: "#D3368255", hlViolet: "#6C71C455",
            danger: "#DC322F", warning: "#CB4B16", success: "#859900"
        )
    )

    public static let everforestLight = EngramTheme(
        id: "everforest-light",
        name: "Everforest Light",
        isDark: false,
        palette: Palette(
            sidebarBg: "#EFEBD4", sidebarText: "#5C6A72", sidebarDim: "#829181",
            sidebarSelection: "#E5DFC5", sidebarAccent: "#8DA101",
            listBg: "#F7F3DF", editorBg: "#FDF6E3",
            text: "#5C6A72", dimText: "#829181", syntaxMarker: "#A6B0A0",
            heading: "#3D474D", accent: "#8DA101", link: "#3A94C5",
            codeBg: "#EFEBD4", codeFg: "#4C585E", tagBg: "#E6E2CC", tagFg: "#5C6A72",
            quoteBar: "#8DA101", quoteText: "#708089",
            selectionBg: "#EAE4CC", textSelectionBg: "#8DA10130", hairline: "#E1DBC3",
            synKeyword: "#F85552", synString: "#8DA101", synNumber: "#DF69BA",
            synComment: "#939F91", synType: "#DFA000", synFunction: "#35A77C",
            hlYellow: "#F4E59A", hlGreen: "#D4E8B8", hlBlue: "#C6E2EE",
            hlPink: "#F5CCD6", hlViolet: "#E2D0F0",
            danger: "#F85552", warning: "#DFA000", success: "#8DA101"
        )
    )

    public static let everforestDark = EngramTheme(
        id: "everforest-dark",
        name: "Everforest Dark",
        isDark: true,
        palette: Palette(
            sidebarBg: "#232A2E", sidebarText: "#D3C6AA", sidebarDim: "#859289",
            sidebarSelection: "#343F44", sidebarAccent: "#A7C080",
            listBg: "#293136", editorBg: "#2D353B",
            text: "#D3C6AA", dimText: "#859289", syntaxMarker: "#5C6A72",
            heading: "#E8DFC8", accent: "#A7C080", link: "#7FBBB3",
            codeBg: "#232A2E", codeFg: "#D3C6AA", tagBg: "#374145", tagFg: "#A7C080",
            quoteBar: "#A7C080", quoteText: "#9DA9A0",
            selectionBg: "#3D484D", textSelectionBg: "#A7C08040", hairline: "#3B454B",
            synKeyword: "#E67E80", synString: "#A7C080", synNumber: "#D699B6",
            synComment: "#7A8478", synType: "#DBBC7F", synFunction: "#83C092",
            hlYellow: "#DBBC7F45", hlGreen: "#A7C08045", hlBlue: "#7FBBB345",
            hlPink: "#E67E8045", hlViolet: "#D699B645",
            danger: "#E67E80", warning: "#DBBC7F", success: "#A7C080"
        )
    )

    public static let catppuccinLatte = EngramTheme(
        id: "catppuccin-latte",
        name: "Catppuccin Latte",
        isDark: false,
        palette: Palette(
            sidebarBg: "#E6E9EF", sidebarText: "#4C4F69", sidebarDim: "#7C7F93",
            sidebarSelection: "#DCE0E8", sidebarAccent: "#8839EF",
            listBg: "#EFF1F5", editorBg: "#F7F8FB",
            text: "#4C4F69", dimText: "#6C6F85", syntaxMarker: "#9CA0B0",
            heading: "#2C2E3F", accent: "#8839EF", link: "#1E66F5",
            codeBg: "#E6E9EF", codeFg: "#4C4F69", tagBg: "#DCE0E8", tagFg: "#5C5F77",
            quoteBar: "#8839EF", quoteText: "#6C6F85",
            selectionBg: "#DCE0E8", textSelectionBg: "#8839EF2B", hairline: "#D8DCE6",
            synKeyword: "#8839EF", synString: "#40A02B", synNumber: "#FE640B",
            synComment: "#9CA0B0", synType: "#DF8E1D", synFunction: "#1E66F5",
            hlYellow: "#F9E2AF", hlGreen: "#CCEED0", hlBlue: "#C6DCFF",
            hlPink: "#F8CEE0", hlViolet: "#E2CEFF",
            danger: "#D20F39", warning: "#DF8E1D", success: "#40A02B"
        )
    )

    public static let catppuccinMocha = EngramTheme(
        id: "catppuccin-mocha",
        name: "Catppuccin Mocha",
        isDark: true,
        palette: Palette(
            sidebarBg: "#181825", sidebarText: "#CDD6F4", sidebarDim: "#9399B2",
            sidebarSelection: "#313244", sidebarAccent: "#CBA6F7",
            listBg: "#1B1B29", editorBg: "#1E1E2E",
            text: "#CDD6F4", dimText: "#A6ADC8", syntaxMarker: "#6C7086",
            heading: "#ECEFFD", accent: "#CBA6F7", link: "#89B4FA",
            codeBg: "#181825", codeFg: "#CDD6F4", tagBg: "#313244", tagFg: "#BAC2DE",
            quoteBar: "#CBA6F7", quoteText: "#BAC2DE",
            selectionBg: "#313244", textSelectionBg: "#CBA6F740", hairline: "#313244",
            synKeyword: "#CBA6F7", synString: "#A6E3A1", synNumber: "#FAB387",
            synComment: "#6C7086", synType: "#F9E2AF", synFunction: "#89B4FA",
            hlYellow: "#F9E2AF42", hlGreen: "#A6E3A142", hlBlue: "#89B4FA42",
            hlPink: "#F5C2E742", hlViolet: "#CBA6F745",
            danger: "#F38BA8", warning: "#FAB387", success: "#A6E3A1"
        )
    )

    public static let tokyoNight = EngramTheme(
        id: "tokyo-night",
        name: "Tokyo Night",
        isDark: true,
        palette: Palette(
            sidebarBg: "#16161E", sidebarText: "#C0CAF5", sidebarDim: "#787C99",
            sidebarSelection: "#282E44", sidebarAccent: "#7AA2F7",
            listBg: "#1A1B26", editorBg: "#1F2335",
            text: "#C0CAF5", dimText: "#8994BC", syntaxMarker: "#565F89",
            heading: "#E0E7FF", accent: "#7AA2F7", link: "#7DCFFF",
            codeBg: "#16161E", codeFg: "#C0CAF5", tagBg: "#292E42", tagFg: "#A9B1D6",
            quoteBar: "#7AA2F7", quoteText: "#A9B1D6",
            selectionBg: "#292E42", textSelectionBg: "#7AA2F742", hairline: "#292E42",
            synKeyword: "#BB9AF7", synString: "#9ECE6A", synNumber: "#FF9E64",
            synComment: "#565F89", synType: "#2AC3DE", synFunction: "#7AA2F7",
            hlYellow: "#E0AF6844", hlGreen: "#9ECE6A44", hlBlue: "#7AA2F744",
            hlPink: "#F7768E44", hlViolet: "#BB9AF744",
            danger: "#F7768E", warning: "#E0AF68", success: "#9ECE6A"
        )
    )

    public static let rosePine = EngramTheme(
        id: "rose-pine",
        name: "Rosé Pine",
        isDark: true,
        palette: Palette(
            sidebarBg: "#191724", sidebarText: "#E0DEF4", sidebarDim: "#908CAA",
            sidebarSelection: "#26233A", sidebarAccent: "#EBBCBA",
            listBg: "#1C1A29", editorBg: "#1F1D2E",
            text: "#E0DEF4", dimText: "#908CAA", syntaxMarker: "#6E6A86",
            heading: "#F4F2FF", accent: "#EBBCBA", link: "#9CCFD8",
            codeBg: "#191724", codeFg: "#E0DEF4", tagBg: "#26233A", tagFg: "#C4A7E7",
            quoteBar: "#EBBCBA", quoteText: "#B7B3CE",
            selectionBg: "#26233A", textSelectionBg: "#EBBCBA40", hairline: "#2A273F",
            synKeyword: "#31748F", synString: "#F6C177", synNumber: "#EBBCBA",
            synComment: "#6E6A86", synType: "#9CCFD8", synFunction: "#C4A7E7",
            hlYellow: "#F6C17744", hlGreen: "#9CCFD844", hlBlue: "#31748F55",
            hlPink: "#EB6F9244", hlViolet: "#C4A7E744",
            danger: "#EB6F92", warning: "#F6C177", success: "#9CCFD8"
        )
    )

    public static let rosePineDawn = EngramTheme(
        id: "rose-pine-dawn",
        name: "Rosé Pine Dawn",
        isDark: false,
        palette: Palette(
            sidebarBg: "#F2E9E1", sidebarText: "#575279", sidebarDim: "#9893A5",
            sidebarSelection: "#E7DDD5", sidebarAccent: "#D7827E",
            listBg: "#FAF4ED", editorBg: "#FFFBF5",
            text: "#575279", dimText: "#797593", syntaxMarker: "#9893A5",
            heading: "#383452", accent: "#D7827E", link: "#286983",
            codeBg: "#F2E9E1", codeFg: "#575279", tagBg: "#EBE1D8", tagFg: "#797593",
            quoteBar: "#D7827E", quoteText: "#797593",
            selectionBg: "#EFE6DE", textSelectionBg: "#D7827E35", hairline: "#E7DDD5",
            synKeyword: "#286983", synString: "#EA9D34", synNumber: "#B4637A",
            synComment: "#9893A5", synType: "#56949F", synFunction: "#907AA9",
            hlYellow: "#FAE2AE", hlGreen: "#CDE8E0", hlBlue: "#C6DFE8",
            hlPink: "#F5CCD8", hlViolet: "#E1D4F0",
            danger: "#B4637A", warning: "#EA9D34", success: "#56949F"
        )
    )

    public static let gruvboxLight = EngramTheme(
        id: "gruvbox-light",
        name: "Gruvbox Light",
        isDark: false,
        palette: Palette(
            sidebarBg: "#EBDBB2", sidebarText: "#3C3836", sidebarDim: "#7C6F64",
            sidebarSelection: "#DFCE9F", sidebarAccent: "#D65D0E",
            listBg: "#F4E9C9", editorBg: "#FBF1C7",
            text: "#3C3836", dimText: "#665C54", syntaxMarker: "#928374",
            heading: "#282828", accent: "#D65D0E", link: "#076678",
            codeBg: "#EBDBB2", codeFg: "#3C3836", tagBg: "#E5D5A8", tagFg: "#504945",
            quoteBar: "#D65D0E", quoteText: "#665C54",
            selectionBg: "#EBDBB2", textSelectionBg: "#D65D0E30", hairline: "#DFCE9F",
            synKeyword: "#9D0006", synString: "#79740E", synNumber: "#8F3F71",
            synComment: "#928374", synType: "#B57614", synFunction: "#076678",
            hlYellow: "#F5DC87", hlGreen: "#D1E2A3", hlBlue: "#BADCE0",
            hlPink: "#F0BDB8", hlViolet: "#DFC4DC",
            danger: "#CC241D", warning: "#D79921", success: "#79740E"
        )
    )

    public static let gruvboxDark = EngramTheme(
        id: "gruvbox-dark",
        name: "Gruvbox Dark",
        isDark: true,
        palette: Palette(
            sidebarBg: "#1D2021", sidebarText: "#EBDBB2", sidebarDim: "#A89984",
            sidebarSelection: "#32302F", sidebarAccent: "#FE8019",
            listBg: "#242424", editorBg: "#282828",
            text: "#EBDBB2", dimText: "#A89984", syntaxMarker: "#7C6F64",
            heading: "#FBF1C7", accent: "#FE8019", link: "#83A598",
            codeBg: "#1D2021", codeFg: "#EBDBB2", tagBg: "#3C3836", tagFg: "#D5C4A1",
            quoteBar: "#FE8019", quoteText: "#BDAE93",
            selectionBg: "#3C3836", textSelectionBg: "#FE801944", hairline: "#3C3836",
            synKeyword: "#FB4934", synString: "#B8BB26", synNumber: "#D3869B",
            synComment: "#928374", synType: "#FABD2F", synFunction: "#8EC07C",
            hlYellow: "#FABD2F44", hlGreen: "#B8BB2644", hlBlue: "#83A59844",
            hlPink: "#FB493444", hlViolet: "#D3869B44",
            danger: "#FB4934", warning: "#FABD2F", success: "#B8BB26"
        )
    )

    public static let ayuMirage = EngramTheme(
        id: "ayu-mirage",
        name: "Ayu Mirage",
        isDark: true,
        palette: Palette(
            sidebarBg: "#1A1F29", sidebarText: "#CCCAC2", sidebarDim: "#707A8C",
            sidebarSelection: "#283040", sidebarAccent: "#FFCC66",
            listBg: "#1E2430", editorBg: "#212733",
            text: "#CCCAC2", dimText: "#8A94A6", syntaxMarker: "#5C6773",
            heading: "#F0EEE6", accent: "#FFCC66", link: "#73D0FF",
            codeBg: "#191E2A", codeFg: "#CCCAC2", tagBg: "#2B3242", tagFg: "#FFD580",
            quoteBar: "#FFCC66", quoteText: "#9AA5B8",
            selectionBg: "#2C3446", textSelectionBg: "#FFCC663E", hairline: "#2D3545",
            synKeyword: "#FFA759", synString: "#BAE67E", synNumber: "#DFBFFF",
            synComment: "#5C6773", synType: "#73D0FF", synFunction: "#FFD580",
            hlYellow: "#FFCC6640", hlGreen: "#BAE67E40", hlBlue: "#73D0FF40",
            hlPink: "#F2877940", hlViolet: "#DFBFFF40",
            danger: "#F28779", warning: "#FFCC66", success: "#BAE67E"
        )
    )

    public static let sepia = EngramTheme(
        id: "sepia",
        name: "Sepia",
        isDark: false,
        palette: Palette(
            sidebarBg: "#EFE6D5", sidebarText: "#4A3F32", sidebarDim: "#8A7B67",
            sidebarSelection: "#E4D7C0", sidebarAccent: "#B35C2E",
            listBg: "#F6EFE1", editorBg: "#FAF4E8",
            text: "#43382C", dimText: "#7D6E5C", syntaxMarker: "#B2A28E",
            heading: "#2B2219", accent: "#B35C2E", link: "#9C4A22",
            codeBg: "#EFE6D5", codeFg: "#43382C", tagBg: "#E8DCC7", tagFg: "#665746",
            quoteBar: "#B35C2E", quoteText: "#6E5E4D",
            selectionBg: "#ECE1CD", textSelectionBg: "#B35C2E2E", hairline: "#E3D6BF",
            synKeyword: "#A63D2B", synString: "#3B7042", synNumber: "#A85D15",
            synComment: "#968775", synType: "#336285", synFunction: "#704894",
            hlYellow: "#F7E294", hlGreen: "#CBE5B6", hlBlue: "#C4DCEB",
            hlPink: "#F2C6CE", hlViolet: "#DECBE8",
            danger: "#B83B2E", warning: "#C2751B", success: "#3B7D48"
        )
    )

    public static let highContrastLight = EngramTheme(
        id: "high-contrast-light",
        name: "High Contrast Light",
        isDark: false,
        palette: Palette(
            sidebarBg: "#F2F2F2", sidebarText: "#000000", sidebarDim: "#404040",
            sidebarSelection: "#D9D9D9", sidebarAccent: "#B80000",
            listBg: "#FFFFFF", editorBg: "#FFFFFF",
            text: "#000000", dimText: "#333333", syntaxMarker: "#666666",
            heading: "#000000", accent: "#B80000", link: "#0040C1",
            codeBg: "#EDEDED", codeFg: "#000000", tagBg: "#E0E0E0", tagFg: "#000000",
            quoteBar: "#000000", quoteText: "#222222",
            selectionBg: "#D8E4FF", textSelectionBg: "#0055FF40", hairline: "#B3B3B3",
            synKeyword: "#A60000", synString: "#006622", synNumber: "#8C4600",
            synComment: "#595959", synType: "#0040C1", synFunction: "#5B00B8",
            hlYellow: "#FFEE55", hlGreen: "#99EEAA", hlBlue: "#99CCFF",
            hlPink: "#FFAACC", hlViolet: "#CCAAFF",
            danger: "#B80000", warning: "#995500", success: "#006622"
        )
    )

    public static let highContrastDark = EngramTheme(
        id: "high-contrast-dark",
        name: "High Contrast Dark",
        isDark: true,
        palette: Palette(
            sidebarBg: "#0A0A0A", sidebarText: "#FFFFFF", sidebarDim: "#CCCCCC",
            sidebarSelection: "#292929", sidebarAccent: "#FF6B6B",
            listBg: "#0E0E0E", editorBg: "#000000",
            text: "#FFFFFF", dimText: "#D4D4D4", syntaxMarker: "#999999",
            heading: "#FFFFFF", accent: "#FF6B6B", link: "#70B8FF",
            codeBg: "#1A1A1A", codeFg: "#FFFFFF", tagBg: "#242424", tagFg: "#FFFFFF",
            quoteBar: "#FFFFFF", quoteText: "#E0E0E0",
            selectionBg: "#2E3A59", textSelectionBg: "#70B8FF60", hairline: "#4D4D4D",
            synKeyword: "#FF7B72", synString: "#7EE787", synNumber: "#FFA657",
            synComment: "#A8A8A8", synType: "#79C0FF", synFunction: "#D2A8FF",
            hlYellow: "#B89B0088", hlGreen: "#1F8A4488", hlBlue: "#1E6EC888",
            hlPink: "#C8326E88", hlViolet: "#8844C888",
            danger: "#FF6B6B", warning: "#FFB84D", success: "#5CE68A"
        )
    )

    public static let builtIn: [EngramTheme] = [
        graphite, darkGraphite, paper, ink, dieci,
        nord, dracula, solarizedLight, solarizedDark,
        everforestLight, everforestDark, catppuccinLatte, catppuccinMocha,
        tokyoNight, rosePine, rosePineDawn, gruvboxLight, gruvboxDark,
        ayuMirage, sepia, highContrastLight, highContrastDark
    ]

    /// Validates that a theme color string is strictly `#RRGGBB` or `#RRGGBBAA` hex (blocking CSS/HTML injection).
    public static func isValidHexColor(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 7 || bytes.count == 9, bytes[0] == 0x23 else { return false } // '#'
        for b in bytes.dropFirst() {
            let isHex = (b >= 0x30 && b <= 0x39)
                || (b >= 0x41 && b <= 0x46)
                || (b >= 0x61 && b <= 0x66)
            if !isHex { return false }
        }
        return true
    }

    public var hasValidHexPalette: Bool {
        let values: [String] = [
            palette.sidebarBg, palette.sidebarText, palette.sidebarDim,
            palette.sidebarSelection, palette.sidebarAccent,
            palette.listBg, palette.editorBg, palette.text, palette.dimText,
            palette.syntaxMarker, palette.heading, palette.accent, palette.link,
            palette.codeBg, palette.codeFg, palette.tagBg, palette.tagFg,
            palette.quoteBar, palette.quoteText, palette.selectionBg,
            palette.textSelectionBg, palette.hairline,
            palette.synKeyword, palette.synString, palette.synNumber,
            palette.synComment, palette.synType, palette.synFunction,
            palette.hlYellow, palette.hlGreen, palette.hlBlue,
            palette.hlPink, palette.hlViolet,
            palette.danger, palette.warning, palette.success
        ]
        return values.allSatisfy(Self.isValidHexColor)
    }

    /// Loads custom JSON themes from a user themes directory alongside built-in palettes.
    /// Rejects any custom theme containing non-hex palette strings to prevent CSS/HTML injection.
    public static func loadAll(customThemesDirectory: URL?) -> [EngramTheme] {
        var all = builtIn
        guard let dir = customThemesDirectory,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return all
        }
        let decoder = JSONDecoder()
        for url in files where url.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: url),
               let theme = try? decoder.decode(EngramTheme.self, from: data),
               theme.hasValidHexPalette {
                all.removeAll { $0.id == theme.id }
                all.append(theme)
            }
        }
        return all
    }
}
