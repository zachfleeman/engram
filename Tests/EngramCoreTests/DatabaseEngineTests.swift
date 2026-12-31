import Foundation
import Testing
@testable import EngramCore

@Suite("DatabaseEngine & SQLite FTS5")
struct DatabaseEngineTests {
    private func makeTempEngine() throws -> (EngramEngine, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("engram-db-\(UUID().uuidString)")
        let engine = try EngramEngine(dataDirectory: dir)
        return (engine, dir)
    }

    @Test func crudFTSSearchAndVacuumSurvival() async throws {
        let (engine, dir) = try makeTempEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let n1 = try await engine.createNote(body: "# Launch Plan\nBuild native Swift editor.\n- [ ] Write TextKit 2 spike\n#work/engram")
        let n2 = try await engine.createNote(body: "# Grocery List\nMilk and sourdough bread\n- [x] Eggs\n#personal")

        #expect(n1.title == "Launch Plan")
        #expect(n1.todoOpen == 1)
        #expect(n2.todoDone == 1)

        // Update body & verify old FTS entry was cleanly replaced
        _ = try await engine.updateNoteBody(id: n1.id, body: "# Launch Plan\nBuild blazing fast Cocoa editor.\n- [ ] Write TextKit 2 spike\n#work/engram")

        let oldHits = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("Swift"))
        #expect(oldHits.isEmpty)

        let newHits = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("blazing"))
        #expect(newHits.map(\.id) == [n1.id])

        // VACUUM must NOT break external-content FTS5 rowids thanks to explicit `pk INTEGER PRIMARY KEY`
        try await engine.writer.vacuum()
        let afterVacuum = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("sourdough"))
        #expect(afterVacuum.map(\.id) == [n2.id])

        // Special search operators
        let todos = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("@todo"))
        #expect(todos.map(\.id) == [n1.id])
        let done = try await engine.reader.listNotes(searchQuery: SearchQuery.parse("@done"))
        #expect(done.map(\.id) == [n2.id])
        let counts = try await engine.reader.sectionCounts()
        #expect(counts.notes == 2)
        #expect(counts.todo == 1)
    }

    @Test func staleRevisionGuardDropsOutOfOrderSaves() async throws {
        let (engine, dir) = try makeTempEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let note = try await engine.createNote(body: "# Rev Test\nv1")
        let r1 = try await engine.updateNoteBody(id: note.id, body: "# Rev Test\nv2", clientRevision: 5)
        #expect(r1 != nil)

        // Stale client revision (2 < current revision 6) must be dropped
        let stale = try await engine.updateNoteBody(id: note.id, body: "# Rev Test\nSTALE", clientRevision: 2)
        #expect(stale == nil)

        let fetched = try await engine.reader.fetchNote(id: note.id)
        #expect(fetched?.body == "# Rev Test\nv2")
    }

    @Test func tagTreeRenameDeleteWorkspaceAndPerTagPinning() async throws {
        let (engine, dir) = try makeTempEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let a = try await engine.createNote(body: "# Alpha\nBody A #work/swift")
        let b = try await engine.createNote(body: "# Beta\nBody B #work/design")
        let c = try await engine.createNote(body: "# Gamma\nBody C #personal")

        // Pin Alpha ONLY inside #work/swift
        try await engine.writer.setPinned(id: a.id, pinned: true, tagScope: "work/swift")
        let inTag = try await engine.reader.listNotes(section: .tag("work/swift"))
        #expect(inTag.first?.id == a.id)
        #expect(inTag.first?.pinnedInScope == true)

        // Workspace scoped to "work" excludes #personal
        let wsNotes = try await engine.reader.listNotes(section: .notes, workspaceTag: "work")
        #expect(Set(wsNotes.map(\.id)) == Set([a.id, b.id]))
        let wsTree = try await engine.reader.fetchTagTree(workspaceTag: "work")
        #expect(wsTree.count == 1)
        #expect(wsTree[0].path == "work")
        #expect(wsTree[0].children.count == 2)

        // Rename tag #work -> #eng across nested children
        let affected = try await engine.writer.renameTag(from: "work", to: "eng")
        #expect(Set(affected) == Set([a.id, b.id]))
        let aReloaded = try await engine.reader.fetchNote(id: a.id)
        #expect(aReloaded?.tags == ["eng/swift"])

        // Delete tag #personal keeps note Gamma as untagged
        _ = try await engine.writer.deleteTag("personal")
        let cReloaded = try await engine.reader.fetchNote(id: c.id)
        #expect(cReloaded?.tags.isEmpty == true)
        let untagged = try await engine.reader.listNotes(section: .untagged)
        #expect(untagged.map(\.id) == [c.id])
    }

    @Test func wikiLinkBacklinksUnlinkedMentionsAndTitleRenameRewrite() async throws {
        let (engine, dir) = try makeTempEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let target = try await engine.createNote(body: "# Design System\nTokens and typography.")
        let linker = try await engine.createNote(body: "# Overview\nSee [[Design System/Colors|palette]] for colors.")
        let mentioner = try await engine.createNote(body: "# Meeting Notes\nWe discussed the Design System today.")

        let (linked, unlinked) = try await engine.reader.backlinksAndMentions(forNoteID: target.id, title: "Design System")
        #expect(linked.map(\.noteID) == [linker.id])
        #expect(unlinked.map(\.noteID) == [mentioner.id])

        // Rewrite links when target note is renamed
        let rewritten = try await engine.writer.rewriteWikiLinks(fromOldTitle: "Design System", toNewTitle: "Engram Tokens")
        #expect(rewritten == [linker.id])
        let updatedLinker = try await engine.reader.fetchNote(id: linker.id)
        #expect(updatedLinker?.body.contains("[[Engram Tokens/Colors|palette]]") == true)
    }

    @Test func defaultDataDirectoryAvoidsUnentitledGroupContainer() {
        #expect(!EngramEngine.hasAppGroupEntitlement(for: EngramCoreVersion.appGroupIdentifier))
        let dir = EngramEngine.defaultDataDirectory()
        #expect(!dir.path.contains("/Group Containers/"))
        #if os(Linux)
        #expect(dir.lastPathComponent == "engram")
        #else
        #expect(dir.lastPathComponent == "Engram")
        #endif
    }

    @Test func duplicateTitleCheckAndCrossNoteHeadingLookup() async throws {
        let (engine, dir) = try makeTempEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let planA = try await engine.createNote(body: "# Plan\n## Milestones\n### Q1")
        let planB = try await engine.createNote(body: "# Plan\nDuplicate draft")

        #expect(try await engine.reader.hasOtherNote(withTitle: "Plan", excludingID: planB.id) == true)
        try await engine.writer.permanentlyDeleteNote(id: planB.id)
        #expect(try await engine.reader.hasOtherNote(withTitle: "Plan", excludingID: planA.id) == false)

        let headings = try await engine.reader.fetchHeadings(forNoteTitle: "Plan")
        #expect(headings.map(\.text) == ["Plan", "Milestones", "Q1"])
    }
}
