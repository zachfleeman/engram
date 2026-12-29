import Foundation
import Testing
@testable import EngramCore

@Suite("Text & Table Operations")
struct TextOperationsTests {
    @Test func smartReturnContinuesAndExitsLists() {
        // Bullet continuation
        let t1 = "- First item"
        let e1 = TextOperations.handleReturn(in: t1, selection: NSRange(location: t1.utf16.count, length: 0))
        #expect(e1 != nil)
        #expect(e1!.applying(to: t1).text == "- First item\n- ")

        // Empty bullet exits list
        let t2 = "- First\n- "
        let e2 = TextOperations.handleReturn(in: t2, selection: NSRange(location: t2.utf16.count, length: 0))
        #expect(e2 != nil)
        #expect(e2!.applying(to: t2).text == "- First\n")

        // Ordered list auto-increments
        let t3 = "  3. Step three"
        let e3 = TextOperations.handleReturn(in: t3, selection: NSRange(location: t3.utf16.count, length: 0))
        #expect(e3 != nil)
        #expect(e3!.applying(to: t3).text == "  3. Step three\n  4. ")

        // Checked task continues as unchecked task
        let t4 = "- [x] Done task"
        let e4 = TextOperations.handleReturn(in: t4, selection: NSRange(location: t4.utf16.count, length: 0))
        #expect(e4 != nil)
        #expect(e4!.applying(to: t4).text == "- [x] Done task\n- [ ] ")
    }

    @Test func indentOutdentAndMoveLines() {
        let text = "Line A\nLine B\nLine C"
        let indented = TextOperations.indentLines(in: text, selection: NSRange(location: 7, length: 6), outdent: false)
        #expect(indented.applying(to: text).text == "Line A\n  Line B\nLine C")

        let outdented = TextOperations.indentLines(in: indented.applying(to: text).text, selection: NSRange(location: 9, length: 6), outdent: true)
        #expect(outdented.applying(to: indented.applying(to: text).text).text == text)

        let movedUp = TextOperations.moveLines(in: text, selection: NSRange(location: 7, length: 0), up: true)
        #expect(movedUp?.applying(to: text).text == "Line B\nLine A\nLine C")

        let movedDown = TextOperations.moveLines(in: text, selection: NSRange(location: 0, length: 0), up: false)
        #expect(movedDown?.applying(to: text).text == "Line B\nLine A\nLine C")
    }

    @Test func toggleTaskAndAutoSortCompletedTodos() {
        let text = """
        - [ ] Alpha
        - [ ] Beta
        - [ ] Gamma
        """
        let edit = TextOperations.toggleTask(in: text, at: 2, autoSortCompleted: true)
        let result = edit.applying(to: text).text
        #expect(result == """
        - [ ] Beta
        - [ ] Gamma
        - [x] Alpha
        """)
    }

    @Test func toggleInlineFormatsWrapAndUnwrap() {
        let text = "Hello world"
        let sel = NSRange(location: 6, length: 5)
        let bolded = TextOperations.toggleInlineFormat(.bold, in: text, selection: sel)
        let (t1, s1) = bolded.applying(to: text)
        #expect(t1 == "Hello **world**")
        #expect(s1 == NSRange(location: 8, length: 5))

        // Unwrap when selection is inside markers
        let unbolded = TextOperations.toggleInlineFormat(.bold, in: t1, selection: s1)
        #expect(unbolded.applying(to: t1).text == "Hello world")

        // Multi-color highlight
        let hl = TextOperations.toggleInlineFormat(.highlight(.blue), in: text, selection: sel)
        #expect(hl.applying(to: text).text == "Hello =={blue}world==")
    }

    @Test func tableNavigationAddsRowAndExportsCSVHTML() {
        let md = """
        | A | B |
        | --- | --- |
        | 1 | 2 |
        """
        let parser = MarkdownParser()
        let doc = parser.parse(md)
        // Put caret inside cell "2" (last cell) and press Tab
        let lastCellLoc = doc.tables[0].rows[1][1].innerRange.location
        let edit = TableOperations.navigateCell(in: md, doc: doc, at: lastCellLoc, backwards: false)
        #expect(edit != nil)
        let updated = edit!.applying(to: md).text
        let reparsed = parser.parse(updated)
        #expect(reparsed.tables.count == 1)
        #expect(reparsed.tables[0].rows.count == 3) // Header + 2 body rows

        let model = TableOperations.TableModel(from: doc.tables[0])
        #expect(model.toCSV() == "A,B\n1,2")
        #expect(model.toHTML().contains("<th>A</th>"))
        #expect(model.toHTML().contains("<td>2</td>"))

        // Bear keyboard table mutations: addRowBelow, addColumnAfter, deleteRow, deleteColumn
        let addedCol = TableOperations.mutateTable(doc: doc, at: lastCellLoc, mutation: .addColumnAfter)!
        let colDoc = parser.parse(addedCol.applying(to: md).text)
        #expect(colDoc.tables[0].columnCount == 3)
    }

    @Test func bearLinkWikiFootnoteAndCalloutSwitchOperations() {
        // Link wrap
        let linkEdit = TextOperations.insertMarkdownLink(in: "Visit Bear today", selection: NSRange(location: 6, length: 4))
        #expect(linkEdit.applying(to: "Visit Bear today").text == "Visit [Bear](https://) today")

        // Wiki link wrap
        let wikiEdit = TextOperations.insertWikiLink(in: "See Roadmap", selection: NSRange(location: 4, length: 7))
        #expect(wikiEdit.applying(to: "See Roadmap").text == "See [[Roadmap]]")

        // Footnote auto-numbering
        let fnText = "Claim[^1]\n\n[^1]: First"
        let fnDoc = MarkdownParser().parse(fnText)
        let fnEdit = TextOperations.insertFootnote(in: fnText, selection: NSRange(location: 9, length: 0), doc: fnDoc)
        let fnOut = fnEdit.applying(to: fnText).text
        #expect(fnOut.contains("Claim[^1][^2]"))
        #expect(fnOut.contains("[^2]: "))

        // Callout switcher preserves custom title
        let coText = "> [!NOTE] Keep Title\n> Body"
        let coEdit = TextOperations.replaceCalloutKind(in: coText, headerLineRange: NSRange(location: 0, length: 20), newKind: .warning)!
        #expect(coEdit.applying(to: coText).text == "> [!WARNING] Keep Title\n> Body")
    }
}
