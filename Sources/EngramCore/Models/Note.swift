import Foundation

public enum EngramError: Error, LocalizedError, Sendable, Equatable {
    case database(code: Int32, message: String)
    case migrationFailed(String)
    case noteNotFound(String)
    case noteLocked(String)
    case noteReadOnly(String)
    case invalidPassword
    case vaultNotConfigured
    case vaultLocked
    case cannotResetVaultWithLockedNotes(Int)
    case attachmentNotFound(String)
    case invalidQuery(String)
    case syncError(String)
    case ioError(String)
    case unsupportedFormat(String)

    public var errorDescription: String? {
        switch self {
        case let .database(code, message):
            return "Database error (\(code)): \(message)"
        case let .migrationFailed(msg):
            return "Database migration failed: \(msg)"
        case let .noteNotFound(id):
            return "Note not found: \(id)"
        case let .noteLocked(id):
            return "Note is locked: \(id)"
        case let .noteReadOnly(id):
            return "Note is read-only: \(id)"
        case .invalidPassword:
            return "Incorrect Note Password."
        case .vaultNotConfigured:
            return "No Note Password has been set up yet."
        case .vaultLocked:
            return "Unlock with your Note Password first."
        case let .cannotResetVaultWithLockedNotes(count):
            return "Delete all \(count) locked note(s) and empty Trash before resetting the Note Password."
        case let .attachmentNotFound(id):
            return "Attachment not found: \(id)"
        case let .invalidQuery(msg):
            return "Invalid search query: \(msg)"
        case let .syncError(msg):
            return "Sync error: \(msg)"
        case let .ioError(msg):
            return "File error: \(msg)"
        case let .unsupportedFormat(msg):
            return "Unsupported format: \(msg)"
        }
    }
}

public enum HighlightColor: String, Codable, Sendable, CaseIterable, Hashable {
    case yellow
    case green
    case blue
    case pink
    case violet
}

public enum CalloutKind: String, Codable, Sendable, CaseIterable, Hashable {
    case note = "NOTE"
    case tip = "TIP"
    case important = "IMPORTANT"
    case warning = "WARNING"
    case caution = "CAUTION"

    public var displayTitle: String {
        switch self {
        case .note: "Note"
        case .tip: "Tip"
        case .important: "Important"
        case .warning: "Warning"
        case .caution: "Caution"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .note: "info.circle.fill"
        case .tip: "lightbulb.fill"
        case .important: "exclamationmark.bubble.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .caution: "flame.fill"
        }
    }
}

public enum AttachmentKind: String, Codable, Sendable, Hashable {
    case image
    case gif
    case pdf
    case video
    case audio
    case sketch
    case file

    public static func from(filename: String, mimeType: String? = nil) -> AttachmentKind {
        let ext = (filename as NSString).pathExtension.lowercased()
        if ext == "engramsketch" || mimeType == "application/vnd.engram.sketch" { return .sketch }
        if ext == "gif" || mimeType == "image/gif" { return .gif }
        if ["png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "bmp", "svg", "avif"].contains(ext)
            || (mimeType?.hasPrefix("image/") == true) {
            return .image
        }
        if ext == "pdf" || mimeType == "application/pdf" { return .pdf }
        if ["m4a", "mp3", "wav", "aac", "ogg", "flac", "caf"].contains(ext)
            || (mimeType?.hasPrefix("audio/") == true) {
            return .audio
        }
        if ["mp4", "mov", "m4v", "webm", "mkv", "avi"].contains(ext)
            || (mimeType?.hasPrefix("video/") == true) {
            return .video
        }
        return .file
    }
}

public struct NoteFileRef: Codable, Sendable, Equatable, Hashable {
    public var filename: String
    public var blobHash: String
    public var mimeType: String
    public var size: Int64
    public var width: Int?
    public var height: Int?

    public init(
        filename: String,
        blobHash: String,
        mimeType: String = "application/octet-stream",
        size: Int64 = 0,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.filename = filename
        self.blobHash = blobHash
        self.mimeType = mimeType
        self.size = size
        self.width = width
        self.height = height
    }
}

public struct Note: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: String
    public var title: String
    public var body: String
    public var snippet: String
    public var createdAt: Int64
    public var modifiedAt: Int64
    public var pinned: Bool
    public var pinnedInTags: [String]
    public var archived: Bool
    public var trashed: Bool
    public var deleted: Bool
    public var readOnly: Bool
    public var locked: Bool
    public var cipher: Data?
    public var conflictOf: String?
    public var wordCount: Int
    public var charCount: Int
    public var paragraphCount: Int
    public var hasCode: Bool
    public var hasWikilinks: Bool
    public var imageCount: Int
    public var fileCount: Int
    public var todoOpen: Int
    public var todoDone: Int
    public var tags: [String]
    public var files: [NoteFileRef]

    public init(
        id: String = UUID().uuidString.lowercased(),
        title: String = "",
        body: String = "",
        snippet: String = "",
        createdAt: Int64 = Note.nowMs(),
        modifiedAt: Int64 = Note.nowMs(),
        pinned: Bool = false,
        pinnedInTags: [String] = [],
        archived: Bool = false,
        trashed: Bool = false,
        deleted: Bool = false,
        readOnly: Bool = false,
        locked: Bool = false,
        cipher: Data? = nil,
        conflictOf: String? = nil,
        wordCount: Int = 0,
        charCount: Int = 0,
        paragraphCount: Int = 0,
        hasCode: Bool = false,
        hasWikilinks: Bool = false,
        imageCount: Int = 0,
        fileCount: Int = 0,
        todoOpen: Int = 0,
        todoDone: Int = 0,
        tags: [String] = [],
        files: [NoteFileRef] = []
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.snippet = snippet
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.pinned = pinned
        self.pinnedInTags = pinnedInTags
        self.archived = archived
        self.trashed = trashed
        self.deleted = deleted
        self.readOnly = readOnly
        self.locked = locked
        self.cipher = cipher
        self.conflictOf = conflictOf
        self.wordCount = wordCount
        self.charCount = charCount
        self.paragraphCount = paragraphCount
        self.hasCode = hasCode
        self.hasWikilinks = hasWikilinks
        self.imageCount = imageCount
        self.fileCount = fileCount
        self.todoOpen = todoOpen
        self.todoDone = todoDone
        self.tags = tags
        self.files = files
    }

    public static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    public var isConflict: Bool { conflictOf != nil }
    public var displayTitle: String { title.isEmpty ? "Untitled" : title }
    public var totalTodos: Int { todoOpen + todoDone }
    public var readingTimeMinutes: Int { max(1, Int(ceil(Double(wordCount) / 220.0))) }
}

public struct NoteSummary: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: String
    public var title: String
    public var snippet: String
    public var createdAt: Int64
    public var modifiedAt: Int64
    public var pinned: Bool
    public var pinnedInScope: Bool
    public var archived: Bool
    public var trashed: Bool
    public var readOnly: Bool
    public var locked: Bool
    public var conflictOf: String?
    public var todoOpen: Int
    public var todoDone: Int
    public var imageCount: Int
    public var fileCount: Int
    public var firstImageBlobHash: String?
    public var tags: [String]

    public init(
        id: String,
        title: String,
        snippet: String,
        createdAt: Int64,
        modifiedAt: Int64,
        pinned: Bool,
        pinnedInScope: Bool = false,
        archived: Bool,
        trashed: Bool,
        readOnly: Bool,
        locked: Bool,
        conflictOf: String?,
        todoOpen: Int,
        todoDone: Int,
        imageCount: Int,
        fileCount: Int,
        firstImageBlobHash: String? = nil,
        tags: [String] = []
    ) {
        self.id = id
        self.title = title
        self.snippet = snippet
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.pinned = pinned
        self.pinnedInScope = pinnedInScope
        self.archived = archived
        self.trashed = trashed
        self.readOnly = readOnly
        self.locked = locked
        self.conflictOf = conflictOf
        self.todoOpen = todoOpen
        self.todoDone = todoDone
        self.imageCount = imageCount
        self.fileCount = fileCount
        self.firstImageBlobHash = firstImageBlobHash
        self.tags = tags
    }

    public var displayTitle: String { title.isEmpty ? "Untitled" : title }
    public var isConflict: Bool { conflictOf != nil }
    public var totalTodos: Int { todoOpen + todoDone }
    public var todoProgress: Double {
        guard totalTodos > 0 else { return 0 }
        return Double(todoDone) / Double(totalTodos)
    }
}

public struct TagInfo: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: String { path }
    public var path: String
    public var icon: String?
    public var pinned: Bool
    public var noteCount: Int
    public var modifiedAt: Int64

    public init(
        path: String,
        icon: String? = nil,
        pinned: Bool = false,
        noteCount: Int = 0,
        modifiedAt: Int64 = Note.nowMs()
    ) {
        self.path = path
        self.icon = icon
        self.pinned = pinned
        self.noteCount = noteCount
        self.modifiedAt = modifiedAt
    }

    public var leafName: String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    public var isRoot: Bool {
        !path.contains("/")
    }
}

public struct TagTreeNode: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { path }
    public var name: String
    public var path: String
    public var icon: String?
    public var pinned: Bool
    public var directCount: Int
    public var totalCount: Int
    public var children: [TagTreeNode]

    public init(
        name: String,
        path: String,
        icon: String? = nil,
        pinned: Bool = false,
        directCount: Int = 0,
        totalCount: Int = 0,
        children: [TagTreeNode] = []
    ) {
        self.name = name
        self.path = path
        self.icon = icon
        self.pinned = pinned
        self.directCount = directCount
        self.totalCount = totalCount
        self.children = children
    }

    public static func buildTree(from tags: [TagInfo], workspacePrefix: String? = nil) -> [TagTreeNode] {
        var metaByPath: [String: TagInfo] = [:]
        for tag in tags {
            metaByPath[tag.path] = tag
        }

        // Collect all ancestor paths as well
        var allPaths = Set<String>()
        for tag in tags {
            if let ws = workspacePrefix, !ws.isEmpty {
                guard tag.path == ws || tag.path.hasPrefix(ws + "/") else { continue }
            }
            let parts = tag.path.split(separator: "/").map(String.init)
            var accum = ""
            for (idx, part) in parts.enumerated() {
                accum = idx == 0 ? part : "\(accum)/\(part)"
                if let ws = workspacePrefix, !ws.isEmpty {
                    if accum == ws || accum.hasPrefix(ws + "/") {
                        allPaths.insert(accum)
                    }
                } else {
                    allPaths.insert(accum)
                }
            }
        }

        var childrenByParent: [String: [String]] = [:]
        var roots: [String] = []
        let wsRoot = workspacePrefix?.isEmpty == false ? workspacePrefix : nil

        for path in allPaths {
            if let wsRoot {
                if path == wsRoot {
                    roots.append(path)
                    continue
                }
                if let slash = path.lastIndex(of: "/") {
                    let parent = String(path[..<slash])
                    childrenByParent[parent, default: []].append(path)
                }
            } else if let slash = path.lastIndex(of: "/") {
                let parent = String(path[..<slash])
                childrenByParent[parent, default: []].append(path)
            } else {
                roots.append(path)
            }
        }

        func makeNode(_ path: String) -> TagTreeNode {
            let info = metaByPath[path]
            let childPaths = childrenByParent[path] ?? []
            var childNodes = childPaths.map(makeNode)
            childNodes.sort { lhs, rhs in
                lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            let direct = info?.noteCount ?? 0
            let total = max(direct, childNodes.reduce(direct) { $0 + $1.totalCount })
            let name = path.split(separator: "/").last.map(String.init) ?? path
            return TagTreeNode(
                name: name,
                path: path,
                icon: info?.icon,
                pinned: info?.pinned ?? false,
                directCount: direct,
                totalCount: total,
                children: childNodes
            )
        }

        var rootNodes = roots.map(makeNode)
        rootNodes.sort { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        return rootNodes
    }
}

public enum LibrarySection: Hashable, Codable, Sendable {
    case notes
    case untagged
    case todo
    case today
    case pinned
    case locked
    case archive
    case trash
    case tag(String)
    case savedSearch(id: String, name: String, query: String)

    public var title: String {
        switch self {
        case .notes: "Notes"
        case .untagged: "Untagged"
        case .todo: "Todo"
        case .today: "Today"
        case .pinned: "Pinned"
        case .locked: "Locked"
        case .archive: "Archive"
        case .trash: "Trash"
        case let .tag(path): "#\(path)"
        case let .savedSearch(_, name, _): name
        }
    }
}

public enum NoteSortOrder: String, Codable, Sendable, CaseIterable {
    case modifiedDescending
    case modifiedAscending
    case createdDescending
    case createdAscending
    case titleAscending
    case titleDescending

    public var label: String {
        switch self {
        case .modifiedDescending: "Modification Date (Newest)"
        case .modifiedAscending: "Modification Date (Oldest)"
        case .createdDescending: "Creation Date (Newest)"
        case .createdAscending: "Creation Date (Oldest)"
        case .titleAscending: "Title (A–Z)"
        case .titleDescending: "Title (Z–A)"
        }
    }
}

public struct SectionCounts: Sendable, Equatable {
    public var notes: Int = 0
    public var untagged: Int = 0
    public var todo: Int = 0
    public var today: Int = 0
    public var pinned: Int = 0
    public var locked: Int = 0
    public var archive: Int = 0
    public var trash: Int = 0

    public init(
        notes: Int = 0,
        untagged: Int = 0,
        todo: Int = 0,
        today: Int = 0,
        pinned: Int = 0,
        locked: Int = 0,
        archive: Int = 0,
        trash: Int = 0
    ) {
        self.notes = notes
        self.untagged = untagged
        self.todo = todo
        self.today = today
        self.pinned = pinned
        self.locked = locked
        self.archive = archive
        self.trash = trash
    }
}

public struct AttachmentRecord: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: String
    public var noteID: String
    public var blobHash: String
    public var filename: String
    public var mimeType: String
    public var kind: AttachmentKind
    public var size: Int64
    public var width: Int?
    public var height: Int?
    public var createdAt: Int64

    public init(
        id: String = UUID().uuidString.lowercased(),
        noteID: String,
        blobHash: String,
        filename: String,
        mimeType: String = "application/octet-stream",
        kind: AttachmentKind? = nil,
        size: Int64 = 0,
        width: Int? = nil,
        height: Int? = nil,
        createdAt: Int64 = Note.nowMs()
    ) {
        self.id = id
        self.noteID = noteID
        self.blobHash = blobHash
        self.filename = filename
        self.mimeType = mimeType
        self.kind = kind ?? AttachmentKind.from(filename: filename, mimeType: mimeType)
        self.size = size
        self.width = width
        self.height = height
        self.createdAt = createdAt
    }
}

public struct BacklinkMatch: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { "\(noteID):\(lineNumber)" }
    public var noteID: String
    public var noteTitle: String
    public var contextLine: String
    public var lineNumber: Int
    public var isExplicitLink: Bool

    public init(
        noteID: String,
        noteTitle: String,
        contextLine: String,
        lineNumber: Int,
        isExplicitLink: Bool
    ) {
        self.noteID = noteID
        self.noteTitle = noteTitle
        self.contextLine = contextLine
        self.lineNumber = lineNumber
        self.isExplicitLink = isExplicitLink
    }
}

public struct NoteRevision: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var noteID: String
    public var createdAt: Int64
    public var title: String
    public var body: String
    public var locked: Bool
    public var contentHash: String

    public init(
        id: String = UUID().uuidString.lowercased(),
        noteID: String,
        createdAt: Int64 = Note.nowMs(),
        title: String = "",
        body: String = "",
        locked: Bool = false,
        contentHash: String = ""
    ) {
        self.id = id
        self.noteID = noteID
        self.createdAt = createdAt
        self.title = title
        self.body = body
        self.locked = locked
        self.contentHash = contentHash
    }
}

public struct SavedSearch: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var query: String
    public var sortOrder: Int
    public var createdAt: Int64

    public init(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        query: String,
        sortOrder: Int = 0,
        createdAt: Int64 = Note.nowMs()
    ) {
        self.id = id
        self.name = name
        self.query = query
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

public struct VaultFileRecord: Codable, Sendable, Equatable {
    public var noteID: String
    public var relPath: String
    public var mtimeNs: Int64
    public var size: Int64
    public var contentSHA256: String
    public var baseBody: String?
    public var baseHash: String

    public init(
        noteID: String,
        relPath: String,
        mtimeNs: Int64 = 0,
        size: Int64 = 0,
        contentSHA256: String = "",
        baseBody: String? = nil,
        baseHash: String = ""
    ) {
        self.noteID = noteID
        self.relPath = relPath
        self.mtimeNs = mtimeNs
        self.size = size
        self.contentSHA256 = contentSHA256
        self.baseBody = baseBody
        self.baseHash = baseHash
    }
}

public struct PropertyRowSummary: Identifiable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var modifiedAt: Int64
    public var tags: [String]
    public var properties: [String: String]
    public var pinned: Bool
    public var locked: Bool

    public init(
        id: String,
        title: String,
        modifiedAt: Int64,
        tags: [String] = [],
        properties: [String: String] = [:],
        pinned: Bool = false,
        locked: Bool = false
    ) {
        self.id = id
        self.title = title
        self.modifiedAt = modifiedAt
        self.tags = tags
        self.properties = properties
        self.pinned = pinned
        self.locked = locked
    }
}
