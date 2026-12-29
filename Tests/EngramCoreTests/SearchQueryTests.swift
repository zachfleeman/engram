import Foundation
import Testing
@testable import EngramCore

@Suite("SearchQuery AST & SQL Compiler")
struct SearchQueryTests {
    @Test func parsesComplexOperatorsAndHighlights() {
        let q = SearchQuery.parse(#""swift concurrency" OR #work/ios !#exact -#draft @todo -@readonly @date(>2026-01-01)"#)
        #expect(!q.isEmpty)
        #expect(q.highlightTerms == ["swift concurrency"])
        let compiled = q.compileSQL()
        #expect(compiled != nil)
        #expect(compiled!.whereClause.contains("OR"))
        #expect(compiled!.whereClause.contains("n.todo_open > 0"))
        #expect(compiled!.whereClause.contains("NOT (n.read_only = 1)"))
    }

    @Test func parsesAllTagWildcardsAndMultiWordTags() {
        let q1 = SearchQuery.parse("#*/urgent")
        #expect(q1.root == .tag(path: "urgent", mode: .anyDepthLeaf))

        let q2 = SearchQuery.parse("#work/*")
        #expect(q2.root == .tag(path: "work", mode: .childrenOnly))

        let q3 = SearchQuery.parse("!#work")
        #expect(q3.root == .tag(path: "work", mode: .exact))

        let q4 = SearchQuery.parse("#my project/v2#")
        #expect(q4.root == .tag(path: "my project/v2", mode: .withChildren))
    }

    @Test func parsesDateOperatorsAndUnknownAtAsText() {
        let q1 = SearchQuery.parse("@today @yesterday @last7days @ctoday @created30days")
        #expect(q1.compileSQL() != nil)

        let q2 = SearchQuery.parse("@date(2026) @date(2026-12) @date(12/15/2026) @cdate(<2025-06-01)")
        #expect(q2.compileSQL() != nil)

        let q3 = SearchQuery.parse("@unknownhandle")
        #expect(q3.root == .word("@unknownhandle"))
        #expect(q3.highlightTerms == ["@unknownhandle"])
    }

    @Test func hostileQueriesNeverThrowSQLiteErrors() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("engram-hostile-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let engine = try EngramEngine(dataDirectory: tmp)
        _ = try await engine.createNote(body: "# Sample\nHello world #work")

        let hostileInputs = [
            "", "   ", "\"", "\"\"\"", "OR OR OR", "---", "'; DROP TABLE notes; --",
            "NEAR/3 foo*", "title:^(*)", "@date()", "@date(invalid)", "@date(99999999)",
            "#", "!#", "-#", "###", "((()))", "***", "%_\\", "日本語検索", "a:b:c"
        ]
        for input in hostileInputs {
            let query = SearchQuery.parse(input)
            let results = try await engine.reader.listNotes(section: .notes, searchQuery: query)
            #expect(results.count >= 0)
        }
    }
}
