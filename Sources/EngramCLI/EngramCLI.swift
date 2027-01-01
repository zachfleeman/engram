import Foundation
import EngramCore
import EngramSync

@main
struct EngramCLIMain {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            printUsage()
            return
        }

        if command == "--version" || command == "-v" {
            print("engram-cli \(EngramCoreVersion.current)")
            return
        }
        if command == "--help" || command == "-h" || command == "help" {
            printUsage()
            return
        }

        if command == "mcp-config" {
            let rest = Array(args.dropFirst())
            let allowWrites = rest.contains("--allow-writes")
            let onlyTags = optionValue("--only-tags", in: rest)?.split(separator: ",").map(String.init) ?? []
            let excludeTags = optionValue("--exclude-tags", in: rest)?.split(separator: ",").map(String.init) ?? []
            let clientRaw = optionValue("--client", in: rest)?.lowercased() ?? "claude-desktop"
            let client = MCPClientKind(rawValue: clientRaw) ?? .claudeDesktop
            let cliPath = optionValue("--cli-path", in: rest) ?? MCPClientConfigGenerator.defaultCLIPath()
            let opts = MCPClientConfigGenerator.Options(
                cliPath: cliPath,
                allowWrites: allowWrites,
                onlyTags: onlyTags,
                excludeTags: excludeTags
            )
            print(MCPClientConfigGenerator.snippet(for: client, options: opts))
            return
        }

        do {
            let origin = (command == "mcp" || command == "mcp-server") ? "mcp" : "cli"
            let engine = try EngramEngine(dataDirectory: EngramEngine.defaultDataDirectory(), origin: origin, runMigrations: true)
            let rest = Array(args.dropFirst())

            switch command {
            case "mcp", "mcp-server":
                let allowWrites = rest.contains("--allow-writes")
                let onlyTags = optionValue("--only-tags", in: rest)?.split(separator: ",").map(String.init) ?? []
                let excludeTags = optionValue("--exclude-tags", in: rest)?.split(separator: ",").map(String.init) ?? []
                let dailyFmt = optionValue("--daily-format", in: rest) ?? "yyyy-MM-dd"
                let dailyTag = optionValue("--daily-tag", in: rest) ?? "daily"
                let server = MCPServer(
                    engine: engine,
                    options: .init(
                        allowWrites: allowWrites,
                        onlyTags: onlyTags,
                        excludeTags: excludeTags,
                        dailyNoteDateFormat: dailyFmt,
                        dailyNoteTag: dailyTag
                    )
                )
                await server.runStdioLoop()

            case "search":
                let asJSON = rest.contains("--json")
                let queryStr = rest.filter { $0 != "--json" }.joined(separator: " ")
                let results = try await engine.reader.listNotes(section: .notes, searchQuery: SearchQuery.parse(queryStr))
                if asJSON {
                    let data = try JSONEncoder().encode(results)
                    print(String(decoding: data, as: UTF8.self))
                } else {
                    for r in results {
                        print("\(r.id)\t\(r.displayTitle)")
                    }
                }

            case "read":
                guard let key = rest.first else { throw EngramError.invalidQuery("Usage: engram-cli read <id-or-title>") }
                guard let note = try await resolveNote(key, engine: engine) else { throw EngramError.noteNotFound(key) }
                guard !note.locked else { throw EngramError.noteLocked(note.id) }
                print(note.body)

            case "create":
                let title = optionValue("--title", in: rest)
                let tag = optionValue("--tag", in: rest)
                let bodyParts = stripOptions(rest, valueFlags: ["--title", "--tag"])
                var body = bodyParts.joined(separator: " ")
                if body == "-" {
                    body = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                }
                if let title, !title.isEmpty, !body.hasPrefix("# ") {
                    body = "# \(title)\n\n" + body
                }
                let created = try await engine.writer.createNote(body: body, initialTag: tag)
                MCPCrossProcessSignal.notifyDatabaseChanged()
                print(created.id)

            case "append", "prepend":
                guard rest.count >= 2 else { throw EngramError.invalidQuery("Usage: engram-cli \(command) <id-or-title> <text|->") }
                guard let note = try await resolveNote(rest[0], engine: engine) else { throw EngramError.noteNotFound(rest[0]) }
                guard !note.locked else { throw EngramError.noteLocked(note.id) }
                var chunk = rest.dropFirst().joined(separator: " ")
                if chunk == "-" {
                    chunk = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                }
                let updated = (command == "prepend") ? (chunk + "\n" + note.body) : (note.body + "\n" + chunk)
                _ = try await engine.writer.updateNoteBody(id: note.id, body: updated)
                MCPCrossProcessSignal.notifyDatabaseChanged()
                print("Updated \(note.id)")

            case "tags":
                let tags = try await engine.reader.listTags()
                if rest.contains("--json") {
                    let data = try JSONEncoder().encode(tags)
                    print(String(decoding: data, as: UTF8.self))
                } else {
                    for t in tags { print("#\(t.path)\t(\(t.noteCount))") }
                }

            case "pin", "unpin", "archive", "unarchive", "trash", "restore":
                guard let key = rest.first, let note = try await resolveNote(key, engine: engine) else {
                    throw EngramError.noteNotFound(rest.first ?? "")
                }
                switch command {
                case "pin": try await engine.writer.setPinned(id: note.id, pinned: true)
                case "unpin": try await engine.writer.setPinned(id: note.id, pinned: false)
                case "archive": try await engine.writer.setArchived(id: note.id, archived: true)
                case "unarchive": try await engine.writer.setArchived(id: note.id, archived: false)
                case "trash": try await engine.writer.setTrashed(id: note.id, trashed: true)
                case "restore": try await engine.writer.setTrashed(id: note.id, trashed: false)
                default: break
                }
                MCPCrossProcessSignal.notifyDatabaseChanged()
                print("OK \(note.id)")

            case "rename-tag":
                guard rest.count >= 2 else { throw EngramError.invalidQuery("Usage: engram-cli rename-tag <old> <new>") }
                let updated = try await engine.writer.renameTag(from: rest[0], to: rest[1])
                MCPCrossProcessSignal.notifyDatabaseChanged()
                print("Updated \(updated.count) note(s)")

            case "delete-tag":
                guard let tag = rest.first else { throw EngramError.invalidQuery("Usage: engram-cli delete-tag <tag>") }
                let updated = try await engine.writer.deleteTag(tag)
                MCPCrossProcessSignal.notifyDatabaseChanged()
                print("Removed #\(tag) from \(updated.count) note(s)")

            case "import":
                guard let path = rest.first else { throw EngramError.invalidQuery("Usage: engram-cli import <folder>") }
                let report = try await ImportAndBackupEngine.importFolder(at: URL(fileURLWithPath: path), into: engine)
                print("Imported \(report.notesImported) notes, \(report.attachmentsImported) attachments.")

            case "export":
                guard let path = rest.first else { throw EngramError.invalidQuery("Usage: engram-cli export <dir> [--format md|txt|html|rtf|docx|epub|textbundle] [--tag name]") }
                let formatStr = optionValue("--format", in: rest) ?? "md"
                let format = ExportFormat(rawValue: formatStr) ?? .markdown
                let tag = optionValue("--tag", in: rest)
                let count = try await ExportEngine.exportTagHierarchy(engine: engine, tagPrefix: tag, to: URL(fileURLWithPath: path), format: format)
                print("Exported \(count) note(s) to \(path)")

            case "backup":
                guard let path = rest.first else { throw EngramError.invalidQuery("Usage: engram-cli backup <dest.engrambk>") }
                let manifest = try await ImportAndBackupEngine.createBackup(engine: engine, to: URL(fileURLWithPath: path))
                print("Backed up \(manifest.noteCount) notes (\(manifest.lockedNoteCount) locked) to \(path)")

            case "restore-backup":
                guard let path = rest.first else { throw EngramError.invalidQuery("Usage: engram-cli restore-backup <file.engrambk>") }
                let (count, safety) = try await ImportAndBackupEngine.restoreBackup(from: URL(fileURLWithPath: path), into: engine)
                print("Restored \(count) notes (safety backup saved at \(safety.path))")

            case "sync":
                if let explicitFolder = rest.first {
                    let adapter = try FolderSyncAdapter(rootURL: URL(fileURLWithPath: explicitFolder))
                    let report = try await adapter.syncPersisted(engine: engine)
                    print("Sync complete: pulled=\(report.pulled) pushed=\(report.pushed) conflicts=\(report.conflictsCreated) blobs=\(report.blobsSynced)")
                } else {
                    try await runConfiguredSync(engine: engine)
                }

            default:
                FileHandle.standardError.write(Data("Unknown command: \(command)\n".utf8))
                printUsage()
                exit(1)
            }
        } catch {
            FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private struct CLILinuxSyncConfig: Decodable {
        var syncMode: String?
        var cloudKitAPIToken: String?
        var cloudKitWebAuthToken: String?
        var cloudKitEnvironment: CloudKitWebEnvironment?
        var webDAVServerURL: String?
        var webDAVUsername: String?
        var webDAVPassword: String?
        var webDAVEncryptionPassphrase: String?
        var webDAVConnected: Bool?
        var linkedVaultPath: String?
        var folderSyncPath: String?
    }

    private static func runConfiguredSync(engine: EngramEngine) async throws {
        #if os(Linux)
        let configURL: URL
        if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            configURL = URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("engram/preferences.json")
        } else {
            configURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/engram/preferences.json")
        }

        guard let data = try? Data(contentsOf: configURL),
              let cfg = try? JSONDecoder().decode(CLILinuxSyncConfig.self, from: data),
              let mode = cfg.syncMode, mode != "none" else {
            print("Sync is off.")
            return
        }

        switch mode {
        case "icloud":
            let customToken = (cfg.cloudKitAPIToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let apiToken = customToken.isEmpty ? EngramCoreVersion.defaultCloudKitWebAPIToken : customToken
            let webAuthToken = LinuxSecretStore.lookup(account: LinuxSecretStore.cloudKitWebAuthAccount)
                ?? cfg.cloudKitWebAuthToken
            guard !apiToken.isEmpty, let webAuthToken, !webAuthToken.isEmpty else {
                print("iCloud sync not signed in.")
                return
            }
            let adapter = CloudKitWebSyncAdapter(
                config: CloudKitWebConfig(
                    apiToken: apiToken,
                    webAuthToken: webAuthToken,
                    environment: cfg.cloudKitEnvironment ?? .production
                )
            )
            let report = try await adapter.sync(engine: engine)
            print("iCloud sync complete: pulled=\(report.pulled) pushed=\(report.pushed) conflicts=\(report.conflictsCreated) blobs=\(report.blobsSynced)")

        case "webdav":
            let url = (cfg.webDAVServerURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty, cfg.webDAVConnected != false else {
                print("WebDAV sync not connected.")
                return
            }
            let password = LinuxSecretStore.lookup(account: LinuxSecretStore.webDAVPasswordAccount)
                ?? (cfg.webDAVPassword ?? "")
            let rawPass = LinuxSecretStore.lookup(account: LinuxSecretStore.webDAVPassphraseAccount)
                ?? (cfg.webDAVEncryptionPassphrase ?? "")
            let pass = rawPass.trimmingCharacters(in: .whitespacesAndNewlines)
            let adapter = WebDAVSyncAdapter(
                config: WebDAVSyncConfig(
                    serverURL: url,
                    username: cfg.webDAVUsername ?? "",
                    password: password,
                    encryptionPassphrase: pass.isEmpty ? nil : pass
                ),
                deviceID: "linux-engram-cli"
            )
            let report = try await adapter.sync(engine: engine)
            print("WebDAV sync complete: pulled=\(report.pulled) pushed=\(report.pushed) conflicts=\(report.conflictsCreated) blobs=\(report.blobsSynced)")

        case "linkedFolder":
            guard let path = cfg.linkedVaultPath, !path.isEmpty else {
                print("Linked folder not configured.")
                return
            }
            let mirror = VaultMirrorAdapter(vaultURL: URL(fileURLWithPath: path, isDirectory: true))
            let report = try await mirror.sync(engine: engine)
            print("Linked folder sync complete: pulled=\(report.imported + report.updatedFromDisk) pushed=\(report.exported + report.updatedToDisk)")

        case "folderSync":
            guard let path = cfg.folderSyncPath, !path.isEmpty else {
                print("Folder sync directory not configured.")
                return
            }
            let adapter = try FolderSyncAdapter(rootURL: URL(fileURLWithPath: path, isDirectory: true))
            let report = try await adapter.syncPersisted(engine: engine)
            print("Folder sync complete: pulled=\(report.pulled) pushed=\(report.pushed) conflicts=\(report.conflictsCreated) blobs=\(report.blobsSynced)")

        default:
            print("Sync is off.")
        }
        #else
        struct CLIApplePrefs: Decodable {
            var syncMode: String?
            var linkedVaultPath: String?
            var folderSyncPath: String?
        }
        let defaultsKey = "com.zfleeman.engram.preferences.v1"
        let rawData = UserDefaults(suiteName: EngramCoreVersion.bundleIdentifier)?.data(forKey: defaultsKey)
            ?? UserDefaults.standard.data(forKey: defaultsKey)
        let applePrefs = rawData.flatMap { try? JSONDecoder().decode(CLIApplePrefs.self, from: $0) }
        let mode = applePrefs?.syncMode ?? "none"
        switch mode {
        case "linkedFolder":
            let path = applePrefs?.linkedVaultPath ?? ""
            guard !path.isEmpty else {
                print("Linked folder not configured.")
                return
            }
            let mirror = VaultMirrorAdapter(vaultURL: URL(fileURLWithPath: path, isDirectory: true))
            let report = try await mirror.sync(engine: engine)
            print("Linked folder sync complete: pulled=\(report.imported + report.updatedFromDisk) pushed=\(report.exported + report.updatedToDisk)")
        case "folderSync":
            let path = (applePrefs?.folderSyncPath).flatMap { $0.isEmpty ? nil : $0 } ?? FolderSyncAdapter.defaultICloudDriveURL().path
            let adapter = try FolderSyncAdapter(rootURL: URL(fileURLWithPath: path))
            let report = try await adapter.syncPersisted(engine: engine)
            print("Folder sync complete: pulled=\(report.pulled) pushed=\(report.pushed) conflicts=\(report.conflictsCreated) blobs=\(report.blobsSynced)")
        case "icloud":
            print("iCloud sync runs automatically inside the Engram app via native CloudKit. Pass an explicit folder path to run Folder Sync.")
        case "webdav":
            print("WebDAV sync runs inside the Engram app using Keychain-protected credentials.")
        default:
            print("Sync is off. Configure sync in Engram Settings or pass an explicit folder: engram-cli sync <folder>")
        }
        #endif
    }

    private static func resolveNote(_ key: String, engine: EngramEngine) async throws -> Note? {
        if let byID = try await engine.reader.fetchNote(id: key) { return byID }
        return try await engine.reader.fetchNoteByTitle(key)
    }

    private static func optionValue(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func stripOptions(_ args: [String], valueFlags: Set<String>) -> [String] {
        var out: [String] = []
        var i = 0
        while i < args.count {
            if valueFlags.contains(args[i]) {
                i += 2
            } else {
                out.append(args[i])
                i += 1
            }
        }
        return out
    }

    private static func printUsage() {
        print("""
        engram-cli \(EngramCoreVersion.current) — Native Engram CLI & MCP Server

        Commands:
          search <query> [--json]
          read <id-or-title>
          create [--title T] [--tag TAG] [body|-]
          append|prepend <id-or-title> <text|->
          tags [--json]
          pin|unpin|archive|unarchive|trash|restore <id-or-title>
          rename-tag <old> <new> | delete-tag <tag>
          import <folder>
          export <dir> [--format md|txt|html|rtf|docx|epub|textbundle] [--tag TAG]
          backup <file.engrambk> | restore <file.engrambk>
          sync [folder]
          mcp-server [--allow-writes] [--only-tags a,b] [--exclude-tags c,d]
          mcp-config [--client claude-code|codex|claude-desktop|cursor|antigravity|vscode] [--allow-writes] [--only-tags a,b] [--exclude-tags c,d]
        """)
    }
}
