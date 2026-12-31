import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public struct ImportOptions: Sendable {
    public var keepOriginalDates: Bool
    public var titleFromFilename: Bool
    public var foldersAsTags: Bool

    public init(keepOriginalDates: Bool = true, titleFromFilename: Bool = false, foldersAsTags: Bool = true) {
        self.keepOriginalDates = keepOriginalDates
        self.titleFromFilename = titleFromFilename
        self.foldersAsTags = foldersAsTags
    }
}

public struct ImportReport: Sendable, Equatable {
    public var notesImported: Int = 0
    public var attachmentsImported: Int = 0
    public var skippedFiles: Int = 0
}

public struct BackupManifest: Codable, Sendable {
    public var formatVersion: Int
    public var createdAt: Int64
    public var noteCount: Int
    public var lockedNoteCount: Int
    public var appVersion: String
}

/// Complete Import & Backup/Restore engine supporting Markdown/TXT folders (Obsidian, Apple Notes, UpNote),
/// TextBundle/TextPack, HTML, Evernote `.enex`, Day One JSON, Drafts `.draftsExport`, and `.engrambk` backups.
public enum ImportAndBackupEngine {
    // MARK: - Folder / Obsidian / UpNote / Apple Notes Import

    public static func importFolder(
        at rootURL: URL,
        into engine: EngramEngine,
        options: ImportOptions = ImportOptions()
    ) async throws -> ImportReport {
        var report = ImportReport()
        let fm = FileManager.default
        let resolvedRoot = rootURL.resolvingSymlinksInPath()
        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"

        guard let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return report
        }

        let urls = enumerator.allObjects.compactMap { $0 as? URL }
        for fileURL in urls {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey])
            // Security guard: skip symlinks and any path resolving outside rootURL
            if values?.isSymbolicLink == true { continue }
            let resolvedFile = fileURL.resolvingSymlinksInPath()
            guard resolvedFile.path.hasPrefix(rootPrefix) else { continue }

            // Handle TextBundle directory as a single unit
            if fileURL.pathExtension.lowercased() == "textbundle" {
                let sub = try await importTextBundle(at: fileURL, into: engine, options: options)
                report.notesImported += sub.notesImported
                report.attachmentsImported += sub.attachmentsImported
                continue
            }

            guard values?.isRegularFile == true else { continue }
            if fileURL.path.contains(".textbundle/") { continue }

            let ext = fileURL.pathExtension.lowercased()
            let relPath = fileURL.path.replacingOccurrences(of: resolvedRoot.path + "/", with: "")
            let folderTag = deriveFolderTag(relativePath: relPath)

            switch ext {
            case "md", "markdown", "txt":
                guard let raw = try? String(contentsOf: fileURL, encoding: .utf8) else {
                    report.skippedFiles += 1
                    continue
                }
                var body = raw
                if options.titleFromFilename {
                    let stem = fileURL.deletingPathExtension().lastPathComponent
                    if !body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("# ") {
                        body = "# \(stem)\n\n" + body
                    }
                }
                // Convert Obsidian ![[file.png]] embeds to standard Markdown image references
                body = convertObsidianEmbeds(body)
                if options.foldersAsTags, let tag = folderTag {
                    let tagMarkup = tag.contains(" ") ? "#\(tag)#" : "#\(tag)"
                    if !body.localizedCaseInsensitiveContains(tagMarkup) {
                        body += "\n\n\(tagMarkup)"
                    }
                }
                let mtimeMs = options.keepOriginalDates
                    ? Int64((values?.contentModificationDate ?? Date()).timeIntervalSince1970 * 1000)
                    : Note.nowMs()
                let note = try await engine.writer.createNote(body: body, nowMs: mtimeMs)
                report.notesImported += 1

                // Import local referenced attachments relative to the Markdown file (strict symlink & root containment guard)
                let parsed = MarkdownParser().parse(body)
                let parentDir = resolvedFile.deletingLastPathComponent()
                for ref in parsed.attachments {
                    let candidate = parentDir.appendingPathComponent(ref.filename)
                    let candValues = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard candValues?.isSymbolicLink != true, candValues?.isRegularFile == true else { continue }
                    let resolvedCandidate = candidate.resolvingSymlinksInPath()
                    guard resolvedCandidate.path.hasPrefix(rootPrefix),
                          let data = try? Data(contentsOf: resolvedCandidate) else { continue }
                    let (hash, size) = try engine.blobStore.store(data)
                    let safeName = BlobStore.sanitizeFilename(ref.filename)
                    _ = try await engine.writer.registerAttachment(
                        noteID: note.id, blobHash: hash, filename: safeName,
                        mimeType: BlobStore.mimeType(forFilename: safeName), size: size
                    )
                    report.attachmentsImported += 1
                }

            case "html", "htm":
                guard let html = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
                let md = htmlToMarkdown(html, fallbackTitle: fileURL.deletingPathExtension().lastPathComponent)
                _ = try await engine.writer.createNote(body: md)
                report.notesImported += 1

            case "enex":
                let sub = try await importEvernoteENEX(at: fileURL, into: engine)
                report.notesImported += sub.notesImported
                report.attachmentsImported += sub.attachmentsImported

            case "draftsexport":
                let sub = try await importDraftsJSON(at: fileURL, into: engine)
                report.notesImported += sub.notesImported

            case "textpack":
                let sub = try await importTextBundleArchive(at: fileURL, into: engine)
                report.notesImported += sub.notesImported
                report.attachmentsImported += sub.attachmentsImported

            case "json":
                if let sub = try? await importDayOneJSON(at: fileURL, into: engine), sub.notesImported > 0 {
                    report.notesImported += sub.notesImported
                }

            default:
                break
            }
        }
        return report
    }

    // MARK: - TextBundle & TextPack Import

    public static func importTextBundle(
        at bundleURL: URL,
        into engine: EngramEngine,
        options: ImportOptions = ImportOptions()
    ) async throws -> ImportReport {
        var report = ImportReport()
        let fm = FileManager.default
        let resolvedBundle = bundleURL.resolvingSymlinksInPath()
        let bundlePrefix = resolvedBundle.path.hasSuffix("/") ? resolvedBundle.path : resolvedBundle.path + "/"
        let textCandidates = ["text.markdown", "text.md", "text.txt"]
        var body = ""
        for name in textCandidates {
            let p = resolvedBundle.appendingPathComponent(name)
            let pVals = try? p.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard pVals?.isSymbolicLink != true, pVals?.isRegularFile == true,
                  p.resolvingSymlinksInPath().path.hasPrefix(bundlePrefix) else { continue }
            if let s = try? String(contentsOf: p, encoding: .utf8) {
                body = s
                break
            }
        }
        body = body.replacingOccurrences(of: "(assets/", with: "(")
        let note = try await engine.writer.createNote(body: body)
        report.notesImported = 1

        let assetsDir = resolvedBundle.appendingPathComponent("assets", isDirectory: true)
        if let files = try? fm.contentsOfDirectory(at: assetsDir, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey]) {
            for f in files {
                let fVals = try? f.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
                guard fVals?.isSymbolicLink != true, fVals?.isRegularFile == true else { continue }
                let resolvedAsset = f.resolvingSymlinksInPath()
                guard resolvedAsset.path.hasPrefix(bundlePrefix),
                      let data = try? Data(contentsOf: resolvedAsset) else { continue }
                let (hash, size) = try engine.blobStore.store(data)
                let name = BlobStore.sanitizeFilename(f.lastPathComponent)
                _ = try await engine.writer.registerAttachment(
                    noteID: note.id, blobHash: hash, filename: name,
                    mimeType: BlobStore.mimeType(forFilename: name), size: size
                )
                report.attachmentsImported += 1
            }
        }
        return report
    }

    public static func importTextPack(at zipURL: URL, into engine: EngramEngine) async throws -> ImportReport {
        let data = try Data(contentsOf: zipURL)
        let entries = try ZipArchive.read(data: data)
        var body = ""
        var assetEntries: [(String, Data)] = []

        for e in entries {
            let lower = e.path.lowercased()
            if lower.hasSuffix("text.markdown") || lower.hasSuffix("text.md") || lower.hasSuffix("text.txt") {
                body = String(decoding: e.data, as: UTF8.self).replacingOccurrences(of: "(assets/", with: "(")
            } else if lower.contains("assets/") {
                let name = (e.path as NSString).lastPathComponent
                assetEntries.append((name, e.data))
            }
        }
        let note = try await engine.writer.createNote(body: body)
        var report = ImportReport(notesImported: 1, attachmentsImported: 0)
        for (name, bytes) in assetEntries {
            let (hash, size) = try engine.blobStore.store(bytes)
            let safe = BlobStore.sanitizeFilename(name)
            _ = try await engine.writer.registerAttachment(
                noteID: note.id, blobHash: hash, filename: safe,
                mimeType: BlobStore.mimeType(forFilename: safe), size: size
            )
            report.attachmentsImported += 1
        }
        return report
    }

    // MARK: - Multi-Note TextBundle Archive Import (.textpack / .zip)

    /// Imports single- or multi-note TextBundle v2 ZIP archives.
    /// Extracts `text.txt`/`text.markdown` + `assets/` entries and preserves dates, tags, flags, and attachments.
    public static func importTextBundleArchive(at url: URL, into engine: EngramEngine) async throws -> ImportReport {
        let data = try Data(contentsOf: url)
        let entries = try ZipArchive.read(data: data)
        var report = ImportReport()

        // Group entries by `.textbundle/` directory prefix; flat archives fall into `""`
        var bundles: [String: [ZipArchive.Entry]] = [:]
        var bundleOrder: [String] = []

        for entry in entries {
            let prefix: String
            if let range = entry.path.range(of: ".textbundle/", options: [.caseInsensitive]) {
                prefix = String(entry.path[..<range.upperBound])
            } else {
                prefix = ""
            }
            if bundles[prefix] == nil {
                bundleOrder.append(prefix)
            }
            bundles[prefix, default: []].append(entry)
        }

        let isoWithFrac = ISO8601DateFormatter()
        isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoStandard = ISO8601DateFormatter()
        isoStandard.formatOptions = [.withInternetDateTime]

        func parseArchiveTimestamp(_ raw: Any?) -> Int64? {
            if let num = raw as? Double {
                // Handle standard Unix seconds or milliseconds cleanly
                let sec = num > 10_000_000_000 ? num / 1000.0 : num
                return Int64(sec * 1000)
            }
            if let num = raw as? Int64 {
                return num > 10_000_000_000 ? num : num * 1000
            }
            if let str = raw as? String {
                if let d = isoWithFrac.date(from: str) ?? isoStandard.date(from: str) {
                    return Int64(d.timeIntervalSince1970 * 1000)
                }
            }
            return nil
        }

        for prefix in bundleOrder {
            guard let bundleEntries = bundles[prefix] else { continue }
            var body: String?
            var infoData: Data?
            var assetEntries: [(filename: String, data: Data)] = []

            for e in bundleEntries {
                let rel = String(e.path.dropFirst(prefix.count))
                let lowerRel = rel.lowercased()
                if lowerRel == "text.markdown" || lowerRel == "text.md" || lowerRel == "text.txt" {
                    body = String(decoding: e.data, as: UTF8.self)
                } else if lowerRel == "info.json" {
                    infoData = e.data
                } else if lowerRel.hasPrefix("assets/") {
                    let filename = (rel as NSString).lastPathComponent
                    if !filename.isEmpty {
                        assetEntries.append((filename, e.data))
                    }
                }
            }

            guard var finalBody = body else { continue }
            // Normalize TextBundle asset paths
            finalBody = finalBody.replacingOccurrences(of: "(assets/", with: "(")
            finalBody = replaceCI(finalBody, #"\[image:(?:assets/)?([^\]]+)\]"#, "![]($1)")
            finalBody = replaceCI(finalBody, #"\[file:(?:assets/)?([^\]]+)\]"#, "[$1]($1)")

            var createdMs: Int64?
            var modifiedMs: Int64?
            var pinned = false
            var archived = false
            var trashed = false
            var extraTags: [String] = []

            if let infoData,
               let json = try? JSONSerialization.jsonObject(with: infoData) as? [String: Any] {
                // Support both top-level metadata and nested application extension dicts inside TextBundle `info.json`
                let nestedMeta = json.values.compactMap { $0 as? [String: Any] }
                    .first { $0["creationDate"] != nil || $0["modificationDate"] != nil || $0["pinned"] != nil || $0["archived"] != nil || $0["tags"] != nil }
                let meta = nestedMeta ?? json
                createdMs = parseArchiveTimestamp(meta["creationDate"] ?? json["creationDate"])
                modifiedMs = parseArchiveTimestamp(meta["modificationDate"] ?? json["modificationDate"])
                if let p = meta["pinned"] as? Bool { pinned = p }
                else if let p = meta["pinned"] as? Int { pinned = p != 0 }
                if let a = meta["archived"] as? Bool { archived = a }
                else if let a = meta["archived"] as? Int { archived = a != 0 }
                if let t = meta["trashed"] as? Bool { trashed = t }
                else if let t = meta["trashed"] as? Int { trashed = t != 0 }
                if let tags = (meta["tags"] as? [String]) ?? (json["tags"] as? [String]) {
                    extraTags = tags
                }
            }

            // Append metadata tags not already parsed from note body
            if !extraTags.isEmpty {
                let existingLower = Set(MarkdownParser().parse(finalBody).tags.map { $0.lowercased() })
                let missing = extraTags
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# /")) }
                    .filter { !$0.isEmpty && !existingLower.contains($0.lowercased()) }
                if !missing.isEmpty {
                    let line = missing.map { $0.contains(" ") ? "#\($0)#" : "#\($0)" }.joined(separator: " ")
                    finalBody += "\n\n\(line)"
                }
            }

            let timestampMs = modifiedMs ?? createdMs ?? Note.nowMs()
            let note = try await engine.writer.createNote(body: finalBody, pinned: pinned, nowMs: createdMs ?? timestampMs)
            if let mod = modifiedMs, let crt = createdMs, mod != crt {
                try await engine.writer.applyRemoteNoteState(
                    id: note.id,
                    title: note.title,
                    body: finalBody,
                    createdAt: crt,
                    modifiedAt: mod,
                    pinned: pinned,
                    pinnedInTags: [],
                    archived: archived,
                    trashed: trashed,
                    deleted: false,
                    readOnly: false,
                    locked: false,
                    cipher: nil,
                    keyID: nil,
                    conflictOf: nil,
                    fieldVersions: ["body": 1]
                )
            } else {
                if archived { try await engine.writer.setArchived(id: note.id, archived: true, nowMs: timestampMs) }
                if trashed { try await engine.writer.setTrashed(id: note.id, trashed: true, nowMs: timestampMs) }
            }

            report.notesImported += 1
            for (filename, bytes) in assetEntries {
                let (hash, size) = try engine.blobStore.store(bytes)
                let safe = BlobStore.sanitizeFilename(filename)
                _ = try await engine.writer.registerAttachment(
                    noteID: note.id,
                    blobHash: hash,
                    filename: safe,
                    mimeType: BlobStore.mimeType(forFilename: safe),
                    size: size
                )
                report.attachmentsImported += 1
            }
        }

        return report
    }

    // MARK: - Evernote (.enex), Day One JSON, Drafts (.draftsExport)

    public static func importEvernoteENEX(at url: URL, into engine: EngramEngine) async throws -> ImportReport {
        let data = try Data(contentsOf: url)
        let parser = ENEXStreamParser()
        let parsedNotes = parser.parse(data: data)
        var report = ImportReport()

        for item in parsedNotes {
            var md = "# \(item.title)\n\n" + htmlToMarkdown(item.contentHTML, fallbackTitle: nil)
            if !item.tags.isEmpty {
                let tagLine = item.tags.map { $0.contains(" ") ? "#\($0)#" : "#\($0)" }.joined(separator: " ")
                md += "\n\n\(tagLine)"
            }
            let note = try await engine.writer.createNote(body: md, nowMs: item.createdMs ?? Note.nowMs())
            report.notesImported += 1
            for res in item.resources {
                let (hash, size) = try engine.blobStore.store(res.data)
                let safe = BlobStore.sanitizeFilename(res.filename)
                _ = try await engine.writer.registerAttachment(
                    noteID: note.id, blobHash: hash, filename: safe, mimeType: res.mimeType, size: size
                )
                report.attachmentsImported += 1
            }
        }
        return report
    }

    public static func importDayOneJSON(at url: URL, into engine: EngramEngine) async throws -> ImportReport {
        struct DayOneRoot: Decodable {
            struct Entry: Decodable {
                var text: String?
                var tags: [String]?
                var creationDate: String?
            }
            var entries: [Entry]?
        }
        let data = try Data(contentsOf: url)
        let root = try JSONDecoder().decode(DayOneRoot.self, from: data)
        guard let entries = root.entries else { return ImportReport() }
        var report = ImportReport()
        let iso = ISO8601DateFormatter()

        for entry in entries {
            var body = entry.text ?? ""
            if let tags = entry.tags, !tags.isEmpty {
                let line = tags.map { $0.contains(" ") ? "#\($0)#" : "#\($0)" }.joined(separator: " ")
                body += "\n\n\(line)"
            }
            let ts = entry.creationDate.flatMap { iso.date(from: $0) }.map { Int64($0.timeIntervalSince1970 * 1000) } ?? Note.nowMs()
            _ = try await engine.writer.createNote(body: body, nowMs: ts)
            report.notesImported += 1
        }
        return report
    }

    public static func importDraftsJSON(at url: URL, into engine: EngramEngine) async throws -> ImportReport {
        struct DraftItem: Decodable {
            var content: String?
            var tags: [String]?
            var created_at: String?
        }
        let data = try Data(contentsOf: url)
        let items = try JSONDecoder().decode([DraftItem].self, from: data)
        var report = ImportReport()
        let iso = ISO8601DateFormatter()

        for item in items {
            var body = item.content ?? ""
            if let tags = item.tags, !tags.isEmpty {
                let line = tags.map { $0.contains(" ") ? "#\($0)#" : "#\($0)" }.joined(separator: " ")
                body += "\n\n\(line)"
            }
            let ts = item.created_at.flatMap { iso.date(from: $0) }.map { Int64($0.timeIntervalSince1970 * 1000) } ?? Note.nowMs()
            _ = try await engine.writer.createNote(body: body, nowMs: ts)
            report.notesImported += 1
        }
        return report
    }

    // MARK: - Full Backup (.engrambk ZIP) & Non-Destructive Restore

    private struct BackupNoteVaultMeta: Codable {
        var keyID: String?
        var fieldVersions: [String: Int64]
    }

    public static func createBackup(engine: EngramEngine, to destinationURL: URL) async throws -> BackupManifest {
        var entries: [ZipArchive.Entry] = []
        var totalNotes = 0
        var lockedCount = 0

        for section in [LibrarySection.notes, .archive, .trash] {
            let summaries = try await engine.reader.listNotes(section: section)
            for summary in summaries {
                guard let note = try await engine.reader.fetchNote(id: summary.id) else { continue }
                totalNotes += 1
                if note.locked { lockedCount += 1 }
                let atts = try await engine.reader.listAttachments(noteID: note.id)
                let bundlePrefix = "notes/\(note.id).textbundle/"

                let metaData = try JSONEncoder().encode(note)
                entries.append(ZipArchive.Entry(path: "\(bundlePrefix)engram_meta.json", data: metaData))

                if let syncMeta = try await engine.reader.fetchSyncMetadata(noteID: note.id) {
                    let lockMeta = BackupNoteVaultMeta(keyID: syncMeta.keyID, fieldVersions: syncMeta.fieldVersions)
                    entries.append(ZipArchive.Entry(path: "\(bundlePrefix)engram_lock.json", data: try JSONEncoder().encode(lockMeta)))
                }

                if !note.locked {
                    entries.append(ZipArchive.Entry(path: "\(bundlePrefix)text.markdown", data: Data(note.body.utf8)))
                }
                for att in atts {
                    if let blobData = try? engine.blobStore.read(hash: att.blobHash) {
                        entries.append(ZipArchive.Entry(path: "\(bundlePrefix)assets/\(att.filename)", data: blobData))
                    }
                }
            }
        }

        // Preserve all encrypted blobs (sealed attachments of locked notes) without decrypting
        let encryptedHashes = try await engine.reader.listEncryptedBlobHashes()
        for hash in encryptedHashes {
            if let sealedData = try? engine.blobStore.read(hash: hash) {
                entries.append(ZipArchive.Entry(path: "sealed_blobs/\(hash)", data: sealedData))
            }
        }

        let vaultKeys = try await engine.reader.listVaultKeys()
        if !vaultKeys.isEmpty {
            entries.append(ZipArchive.Entry(path: "vault_keys.json", data: try JSONEncoder().encode(vaultKeys)))
        }

        let manifest = BackupManifest(
            formatVersion: 1,
            createdAt: Note.nowMs(),
            noteCount: totalNotes,
            lockedNoteCount: lockedCount,
            appVersion: EngramCoreVersion.current
        )
        entries.insert(ZipArchive.Entry(path: "manifest.json", data: try JSONEncoder().encode(manifest)), at: 0)

        let archiveData = ZipArchive.create(entries: entries)
        try archiveData.write(to: destinationURL, options: [.atomic])
        return manifest
    }

    /// Restores a `.engrambk` backup into `engine`, creating an automatic safety backup first.
    /// Preserves `vault_keys`, locked notes (`locked`, `cipher`, `key_id`, tags), and sealed attachments intact.
    public static func restoreBackup(from backupURL: URL, into engine: EngramEngine) async throws -> (restored: Int, safetyBackupURL: URL) {
        let data = try Data(contentsOf: backupURL)
        let entries = try ZipArchive.read(data: data)

        guard let manifestEntry = entries.first(where: { $0.path == "manifest.json" }),
              let manifest = try? JSONDecoder().decode(BackupManifest.self, from: manifestEntry.data) else {
            throw EngramError.unsupportedFormat("Not a valid Engram backup archive.")
        }
        guard manifest.formatVersion <= 1 else {
            throw EngramError.unsupportedFormat("Backup format version \(manifest.formatVersion) is newer than this version of Engram.")
        }

        // 1. Always write a safety backup before touching the current library (0700 dir, 0600 file, retain last 3)
        let fm = FileManager.default
        let safetyDir = engine.dataDirectory.appendingPathComponent("SafetyBackups", isDirectory: true)
        try fm.createDirectory(at: safetyDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: safetyDir.path)
        let safetyURL = safetyDir.appendingPathComponent("pre-restore-\(Note.nowMs()).engrambk")
        _ = try await createBackup(engine: engine, to: safetyURL)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: safetyURL.path)
        if let existingBackups = try? fm.contentsOfDirectory(at: safetyDir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let sorted = existingBackups
                .filter { $0.pathExtension.lowercased() == "engrambk" }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
            if sorted.count > 3 {
                for stale in sorted.dropFirst(3) {
                    try? fm.removeItem(at: stale)
                }
            }
        }

        // 2. Restore vault keys (never blindly overwriting existing local keys for a known keyID)
        if let vaultEntry = entries.first(where: { $0.path == "vault_keys.json" }),
           let keys = try? JSONDecoder().decode([VaultKeyRecord].self, from: vaultEntry.data) {
            for k in keys where VaultCrypto.isValidSyncIdentifier(k.keyID) {
                try await engine.writer.saveRemoteVaultKey(k)
            }
        }

        // 3. Restore encrypted sealed blobs for locked note attachments
        for entry in entries where entry.path.hasPrefix("sealed_blobs/") {
            let (storedHash, storedSize) = try engine.blobStore.store(entry.data)
            try await engine.writer.registerEncryptedBlob(hash: storedHash, size: storedSize)
        }

        // 4. Restore notes & attachments (both unlocked and locked)
        var restored = 0
        for entry in entries where entry.path.hasSuffix("engram_meta.json") {
            guard let note = try? JSONDecoder().decode(Note.self, from: entry.data),
                  VaultCrypto.isValidSyncIdentifier(note.id) else { continue }
            let bundleDir = String(entry.path.dropLast("engram_meta.json".count))
            let lockMeta: BackupNoteVaultMeta? = entries
                .first { $0.path == "\(bundleDir)engram_lock.json" }
                .flatMap { try? JSONDecoder().decode(BackupNoteVaultMeta.self, from: $0.data) }

            if note.locked {
                try await engine.writer.applyRemoteNoteState(
                    id: note.id,
                    title: note.title,
                    body: "",
                    createdAt: note.createdAt,
                    modifiedAt: note.modifiedAt,
                    pinned: note.pinned,
                    pinnedInTags: note.pinnedInTags,
                    archived: note.archived,
                    trashed: note.trashed,
                    deleted: false,
                    readOnly: note.readOnly,
                    locked: true,
                    cipher: note.cipher,
                    keyID: lockMeta?.keyID,
                    conflictOf: note.conflictOf,
                    fieldVersions: lockMeta?.fieldVersions ?? [:],
                    tags: note.tags
                )
            } else {
                let bodyEntry = entries.first { $0.path == "\(bundleDir)text.markdown" }
                let body = bodyEntry.map { String(decoding: $0.data, as: UTF8.self) } ?? note.body

                try await engine.writer.applyRemoteNoteState(
                    id: note.id,
                    title: note.title,
                    body: body,
                    createdAt: note.createdAt,
                    modifiedAt: note.modifiedAt,
                    pinned: note.pinned,
                    pinnedInTags: note.pinnedInTags,
                    archived: note.archived,
                    trashed: note.trashed,
                    deleted: false,
                    readOnly: note.readOnly,
                    locked: false,
                    cipher: nil,
                    keyID: nil,
                    conflictOf: note.conflictOf,
                    fieldVersions: lockMeta?.fieldVersions ?? [:]
                )

                for asset in entries where asset.path.hasPrefix("\(bundleDir)assets/") {
                    let filename = BlobStore.sanitizeFilename((asset.path as NSString).lastPathComponent)
                    let (hash, size) = try engine.blobStore.store(asset.data)
                    _ = try await engine.writer.registerAttachment(
                        noteID: note.id, blobHash: hash, filename: filename,
                        mimeType: BlobStore.mimeType(forFilename: filename), size: size
                    )
                }
            }
            restored += 1
        }
        return (restored, safetyURL)
    }

    // MARK: - Helpers

    public static func htmlToMarkdown(_ html: String, fallbackTitle: String?) -> String {
        var s = html
        // Remove <script> and <style> blocks
        s = replaceCI(s, #"<(script|style)[^>]*>[\s\S]*?</\1>"#, "")
        s = replaceCI(s, #"<h1[^>]*>([\s\S]*?)</h1>"#, "\n# $1\n")
        s = replaceCI(s, #"<h2[^>]*>([\s\S]*?)</h2>"#, "\n## $1\n")
        s = replaceCI(s, #"<h3[^>]*>([\s\S]*?)</h3>"#, "\n### $1\n")
        s = replaceCI(s, #"<(strong|b)[^>]*>([\s\S]*?)</\1>"#, "**$2**")
        s = replaceCI(s, #"<(em|i)[^>]*>([\s\S]*?)</\1>"#, "*$2*")
        s = replaceCI(s, #"<code[^>]*>([\s\S]*?)</code>"#, "`$1`")
        s = replaceCI(s, #"<a[^>]*href="([^"]+)"[^>]*>([\s\S]*?)</a>"#, "[$2]($1)")
        s = replaceCI(s, #"<li[^>]*>([\s\S]*?)</li>"#, "\n- $1")
        s = replaceCI(s, #"<br\s*/?>"#, "\n")
        s = replaceCI(s, #"</(p|div|tr)>"#, "\n\n")
        // Strip remaining HTML tags
        s = replaceCI(s, #"<[^>]+>"#, "")
        s = s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        s = replaceCI(s, #"\n{3,}"#, "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if let fallbackTitle, !fallbackTitle.isEmpty, !s.hasPrefix("# ") {
            return "# \(fallbackTitle)\n\n" + s
        }
        return s
    }

    private static func convertObsidianEmbeds(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"!\[\[([^\]]+)\]\]"#) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "![]($1)")
    }

    private static func deriveFolderTag(relativePath: String) -> String? {
        let dir = (relativePath as NSString).deletingLastPathComponent
        guard !dir.isEmpty && dir != "." else { return nil }
        return dir
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix(".") }
            .joined(separator: "/")
    }

    private static func replaceCI(_ s: String, _ pattern: String, _ template: String) -> String {
        guard let r = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return s }
        return r.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }
}

// MARK: - Streaming Evernote ENEX Parser

private final class ENEXStreamParser: NSObject, XMLParserDelegate {
    struct ParsedENEXNote {
        var title: String = "Untitled"
        var contentHTML: String = ""
        var tags: [String] = []
        var createdMs: Int64?
        var resources: [(filename: String, mimeType: String, data: Data)] = []
    }

    private var notes: [ParsedENEXNote] = []
    private var currentNote: ParsedENEXNote?
    private var currentElement = ""
    private var buffer = ""
    private var inResource = false
    private var resDataB64 = ""
    private var resMime = "application/octet-stream"
    private var resFilename = "attachment.bin"

    func parse(data: Data) -> [ParsedENEXNote] {
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        _ = parser.parse()
        return notes
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName
        buffer = ""
        if elementName == "note" {
            currentNote = ParsedENEXNote()
        } else if elementName == "resource" {
            inResource = true
            resDataB64 = ""
            resMime = "application/octet-stream"
            resFilename = "attachment.bin"
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        buffer += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if inResource {
            switch elementName {
            case "data": resDataB64 = text
            case "mime": resMime = ExportEngine.isSafeMimeType(text) ? text : "application/octet-stream"
            case "file-name": if !text.isEmpty { resFilename = text }
            case "resource":
                if let decoded = Data(base64Encoded: resDataB64, options: .ignoreUnknownCharacters) {
                    currentNote?.resources.append((resFilename, resMime, decoded))
                }
                inResource = false
            default: break
            }
        } else {
            switch elementName {
            case "title": if !text.isEmpty { currentNote?.title = text }
            case "content": currentNote?.contentHTML = text
            case "tag": if !text.isEmpty { currentNote?.tags.append(text) }
            case "created":
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.timeZone = TimeZone(secondsFromGMT: 0)
                df.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
                if let d = df.date(from: text) {
                    currentNote?.createdMs = Int64(d.timeIntervalSince1970 * 1000)
                }
            case "note":
                if let n = currentNote { notes.append(n) }
                currentNote = nil
            default: break
            }
        }
    }
}
