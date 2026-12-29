import Foundation
import Testing
@testable import EngramCore

@Suite("Export, Import & Backup/Restore")
struct TransferTests {
    @Test func exportsAllFormatsAndTagHierarchy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("engram-exp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let engine = try EngramEngine(dataDirectory: root.appendingPathComponent("db"))
        let note = try await engine.createNote(body: "# Architecture Notes\n**Bold** and ==highlighted== with [[Spec|the spec]].\n#work/swift")

        let html = ExportEngine.toHTML(note: note, options: ExportOptions(keepTags: false, convertWikiLinksToHTML: true, style: .manuscript))
        #expect(html.contains("<h1>Architecture Notes</h1>"))
        #expect(html.contains("<strong>Bold</strong>"))
        #expect(html.contains("<mark>highlighted</mark>"))
        #expect(html.contains("<a href=\"Spec.html\">the spec</a>"))
        #expect(!html.contains("#work/swift"))

        let rtf = ExportEngine.toRTF(note: note)
        #expect(String(decoding: rtf, as: UTF8.self).hasPrefix("{\\rtf1"))

        let docx = ExportEngine.toDOCX(note: note)
        let docxEntries = try ZipArchive.read(data: docx)
        #expect(docxEntries.contains { $0.path == "word/document.xml" })

        let epub = ExportEngine.toEPub(notes: [note], title: "Engram Book")
        let epubEntries = try ZipArchive.read(data: epub)
        #expect(epubEntries.contains { $0.path == "mimetype" })
        #expect(epubEntries.contains { $0.path == "OEBPS/content.opf" })

        // Export tag hierarchy as nested folders
        let outDir = root.appendingPathComponent("exported-tags")
        let count = try await ExportEngine.exportTagHierarchy(engine: engine, tagPrefix: "work", to: outDir, format: .markdown)
        #expect(count == 1)
        let expectedPath = outDir.appendingPathComponent("work/swift/Architecture Notes.md")
        #expect(FileManager.default.fileExists(atPath: expectedPath.path))
    }

    @Test func importsObsidianENEXDayOneDraftsAndBackupRoundTrips() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("engram-imp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let importDir = root.appendingPathComponent("sources")
        let obsidianSub = importDir.appendingPathComponent("Projects/MacApp", isDirectory: true)
        try FileManager.default.createDirectory(at: obsidianSub, withIntermediateDirectories: true)
        try Data("# Vault Note\nEmbed: ![[pic.png]]".utf8).write(to: obsidianSub.appendingPathComponent("vault.md"))
        try Data("fake-png-bytes".utf8).write(to: obsidianSub.appendingPathComponent("pic.png"))

        // Evernote ENEX fixture
        let enex = """
        <?xml version="1.0" encoding="UTF-8"?>
        <en-export>
          <note>
            <title>Clipped Article</title>
            <content><![CDATA[<p>Hello <b>Evernote</b></p>]]></content>
            <created>20260501T120000Z</created>
            <tag>reading</tag>
          </note>
        </en-export>
        """
        try Data(enex.utf8).write(to: importDir.appendingPathComponent("sample.enex"))

        // Day One JSON fixture
        let dayOne = #"{"entries":[{"text":"Morning walk by the lake.","tags":["journal"],"creationDate":"2026-06-01T08:00:00Z"}]}"#
        try Data(dayOne.utf8).write(to: importDir.appendingPathComponent("dayone.json"))

        // Drafts fixture
        let drafts = #"[{"content":"Quick capture idea","tags":["inbox"],"created_at":"2026-06-02T09:00:00Z"}]"#
        try Data(drafts.utf8).write(to: importDir.appendingPathComponent("export.draftsExport"))

        let engine1 = try EngramEngine(dataDirectory: root.appendingPathComponent("lib1"))
        let report = try await ImportAndBackupEngine.importFolder(at: importDir, into: engine1)
        #expect(report.notesImported == 4)
        #expect(report.attachmentsImported == 1)

        // Full backup & restore into fresh library
        let backupURL = root.appendingPathComponent("library.engrambk")
        let manifest = try await ImportAndBackupEngine.createBackup(engine: engine1, to: backupURL)
        #expect(manifest.noteCount == 4)

        let engine2 = try EngramEngine(dataDirectory: root.appendingPathComponent("lib2"))
        let (restoredCount, safetyURL) = try await ImportAndBackupEngine.restoreBackup(from: backupURL, into: engine2)
        #expect(restoredCount == 4)
        #expect(FileManager.default.fileExists(atPath: safetyURL.path))
        let counts2 = try await engine2.reader.sectionCounts()
        #expect(counts2.notes == 4)
    }
}
