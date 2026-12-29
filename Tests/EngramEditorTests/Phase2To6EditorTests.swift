import Foundation
import AppKit
import ImageIO
import Testing
@testable import EngramEditor
@testable import EngramCore

@Suite("Phase 2–6 Editor & Media Engines")
struct Phase2To6EditorTests {

    // MARK: - 1. VimModeEngine

    @Test func vimMotionsAndCountPrefixes() {
        let engine = VimModeEngine()
        #expect(engine.mode == .normal)
        #expect(engine.cursorStyle == .block)

        let text = "alpha beta gamma\nhi\nline three here\nline four\nline five"
        var sel = NSRange(location: 0, length: 0)

        // w / e / b word motions
        if case let .moveCursor(r) = engine.handleKey("w", in: text, selection: sel) {
            sel = r
            #expect(sel.location == 6) // 'b' in beta
        } else { Issue.record("Expected moveCursor for w") }

        if case let .moveCursor(r) = engine.handleKey("e", in: text, selection: sel) {
            sel = r
            #expect(sel.location == 9) // 'a' in beta
        } else { Issue.record("Expected moveCursor for e") }

        if case let .moveCursor(r) = engine.handleKey("b", in: text, selection: sel) {
            sel = r
            #expect(sel.location == 6) // back to 'b' in beta
        } else { Issue.record("Expected moveCursor for b") }

        // $ and 0 line boundaries
        if case let .moveCursor(r) = engine.handleKey("$", in: text, selection: sel) {
            sel = r
            #expect(sel.location == 15) // 'a' at end of "alpha beta gamma"
        } else { Issue.record("Expected moveCursor for $") }

        if case let .moveCursor(r) = engine.handleKey("0", in: text, selection: sel) {
            sel = r
            #expect(sel.location == 0)
        } else { Issue.record("Expected moveCursor for 0") }

        // h and l with count prefix
        #expect(engine.handleKey("3", in: text, selection: sel) == .none)
        if case let .moveCursor(r) = engine.handleKey("l", in: text, selection: sel) {
            sel = r
            #expect(sel.location == 3)
        } else { Issue.record("Expected moveCursor for 3l") }

        if case let .moveCursor(r) = engine.handleKey("h", in: text, selection: sel) {
            sel = r
            #expect(sel.location == 2)
        } else { Issue.record("Expected moveCursor for h") }

        // 3j count prefix jumps 3 lines down from line 0 (col 2) to line 3 ("line four", col 2)
        #expect(engine.handleKey("3", in: text, selection: sel) == .none)
        if case let .moveCursor(r) = engine.handleKey("j", in: text, selection: sel) {
            sel = r
            let lineFourStart = (text as NSString).range(of: "line four").location
            #expect(sel.location == lineFourStart + 2)
        } else { Issue.record("Expected moveCursor for 3j") }

        // k moves up 1 line
        if case let .moveCursor(r) = engine.handleKey("k", in: text, selection: sel) {
            sel = r
            let lineThreeStart = (text as NSString).range(of: "line three").location
            #expect(sel.location == lineThreeStart + 2)
        } else { Issue.record("Expected moveCursor for k") }

        // G jumps to last line, gg jumps to first line
        if case let .moveCursor(r) = engine.handleKey("G", in: text, selection: sel) {
            sel = r
            let lineFiveStart = (text as NSString).range(of: "line five").location
            #expect(sel.location == lineFiveStart)
        } else { Issue.record("Expected moveCursor for G") }

        #expect(engine.handleKey("g", in: text, selection: sel) == .none)
        if case let .moveCursor(r) = engine.handleKey("g", in: text, selection: sel) {
            sel = r
            #expect(sel.location == 0)
        } else { Issue.record("Expected moveCursor for gg") }
    }

    @Test func vimOperatorsLineDeleteYankPasteAndUndoSearch() {
        let engine = VimModeEngine()
        var text = "one\ntwo\nthree\nfour"
        var sel = NSRange(location: 4, length: 0) // on "two"

        // 2dd deletes "two" and "three"
        #expect(engine.handleKey("2", in: text, selection: sel) == .none)
        #expect(engine.handleKey("d", in: text, selection: sel) == .none)
        if case let .edit(edit) = engine.handleKey("d", in: text, selection: sel) {
            let applied = edit.applying(to: text)
            text = applied.text
            sel = applied.selection
            #expect(text == "one\nfour")
            #expect(engine.register == "two\nthree\n")
            #expect(engine.registerIsLinewise == true)
        } else {
            Issue.record("Expected edit action for 2dd")
        }

        // p pastes the yanked lines below current line ("four")
        if case let .edit(edit) = engine.handleKey("p", in: text, selection: sel) {
            let applied = edit.applying(to: text)
            text = applied.text
            sel = applied.selection
            #expect(text == "one\nfour\ntwo\nthree")
        } else {
            Issue.record("Expected edit action for p")
        }

        // yy yanks current line ("two")
        #expect(engine.handleKey("y", in: text, selection: sel) == .none)
        if case let .yank(yanked) = engine.handleKey("y", in: text, selection: sel) {
            #expect(yanked == "two\n")
            #expect(engine.register == "two\n")
        } else {
            Issue.record("Expected yank action for yy")
        }

        // x deletes char under cursor and stores in register characterwise, p pastes it back after cursor
        sel = NSRange(location: 0, length: 0)
        if case let .edit(edit) = engine.handleKey("x", in: text, selection: sel) {
            let applied = edit.applying(to: text)
            text = applied.text
            sel = applied.selection
            #expect(text.hasPrefix("ne\n"))
            #expect(engine.register == "o")
            #expect(engine.registerIsLinewise == false)
        } else {
            Issue.record("Expected edit action for x")
        }

        if case let .edit(edit) = engine.handleKey("p", in: text, selection: sel) {
            let applied = edit.applying(to: text)
            #expect(applied.text.hasPrefix("noe\n"))
        } else {
            Issue.record("Expected edit action for characterwise p")
        }

        // dd on final line removes preceding newline cleanly (no dangling blank line)
        let tailText = "first\nlast"
        let lastLoc = (tailText as NSString).range(of: "last").location
        _ = engine.handleKey("d", in: tailText, selection: NSRange(location: lastLoc, length: 0))
        if case let .edit(edit) = engine.handleKey("d", in: tailText, selection: NSRange(location: lastLoc, length: 0)) {
            let applied = edit.applying(to: tailText)
            #expect(applied.text == "first")
        } else {
            Issue.record("Expected edit action for dd on last line")
        }

        // u -> .undo, / -> .openSearch
        #expect(engine.handleKey("u", in: text, selection: sel) == .undo)
        #expect(engine.handleKey("/", in: text, selection: sel) == .openSearch)
    }

    @Test func vimInsertAndVisualModes() {
        let engine = VimModeEngine()
        var text = "  hello world"
        var sel = NSRange(location: 2, length: 0) // 'h'

        // i -> Insert mode, keys pass through, Escape -> Normal mode
        #expect(engine.handleKey("i", in: text, selection: sel) == .enterMode(.insert))
        #expect(engine.mode == .insert)
        #expect(engine.cursorStyle == .bar)
        #expect(engine.handleKey("z", in: text, selection: sel) == .passThrough)
        #expect(engine.handleKey("", isEscape: true, in: text, selection: sel) == .enterMode(.normal))
        #expect(engine.mode == .normal)
        #expect(engine.cursorStyle == .block)

        // I moves to first non-whitespace & enters Insert; A moves to line end & enters Insert
        if case let .moveCursor(r) = engine.handleKey("I", in: text, selection: NSRange(location: 8, length: 0)) {
            #expect(r.location == 2)
            #expect(engine.mode == .insert)
        } else { Issue.record("Expected moveCursor for I") }
        _ = engine.handleKey("\u{1B}", in: text, selection: sel)

        if case let .moveCursor(r) = engine.handleKey("A", in: text, selection: NSRange(location: 2, length: 0)) {
            #expect(r.location == (text as NSString).length)
            #expect(engine.mode == .insert)
        } else { Issue.record("Expected moveCursor for A") }
        _ = engine.handleKey("\u{1B}", in: text, selection: sel)

        // o opens a line below and enters Insert mode
        if case let .edit(edit) = engine.handleKey("o", in: text, selection: NSRange(location: 2, length: 0)) {
            let applied = edit.applying(to: text)
            #expect(applied.text == "  hello world\n")
            #expect(applied.selection.location == 14)
            #expect(engine.mode == .insert)
        } else { Issue.record("Expected edit for o") }
        _ = engine.handleKey("\u{1B}", in: text, selection: sel)

        // a enters Insert after current char; O opens a line above and enters Insert
        if case let .moveCursor(r) = engine.handleKey("a", in: text, selection: NSRange(location: 2, length: 0)) {
            #expect(r.location == 3)
            #expect(engine.mode == .insert)
        } else { Issue.record("Expected moveCursor for a") }
        _ = engine.handleKey("\u{1B}", in: text, selection: sel)

        if case let .edit(edit) = engine.handleKey("O", in: text, selection: NSRange(location: 4, length: 0)) {
            let applied = edit.applying(to: text)
            #expect(applied.text == "\n  hello world")
            #expect(applied.selection.location == 0)
            #expect(engine.mode == .insert)
        } else { Issue.record("Expected edit for O") }
        _ = engine.handleKey("\u{1B}", in: text, selection: sel)

        // Visual mode: v, w, b, l, h, j, k, d, y, Esc
        sel = NSRange(location: 2, length: 0)
        #expect(engine.handleKey("v", in: text, selection: sel) == .enterMode(.visual))
        #expect(engine.mode == .visual)
        #expect(engine.cursorStyle == .block)

        if case let .setSelection(visSel) = engine.handleKey("w", in: text, selection: sel) {
            sel = visSel
            #expect((text as NSString).substring(with: sel) == "hello w")
        } else { Issue.record("Expected setSelection for visual w") }

        // b contracts selection back to 'h', then w expands again
        if case let .setSelection(backSel) = engine.handleKey("b", in: text, selection: sel) {
            sel = backSel
            #expect((text as NSString).substring(with: backSel) == "h")
        } else { Issue.record("Expected setSelection for visual b") }

        if case let .setSelection(fwdSel) = engine.handleKey("w", in: text, selection: sel) {
            sel = fwdSel
            #expect((text as NSString).substring(with: sel) == "hello w")
        } else { Issue.record("Expected setSelection for visual w after b") }

        if case let .edit(edit) = engine.handleKey("d", in: text, selection: sel) {
            let applied = edit.applying(to: text)
            text = applied.text
            #expect(text == "  orld")
            #expect(engine.register == "hello w")
            #expect(engine.mode == .normal)
        } else { Issue.record("Expected edit for visual d") }

        // Visual j / k across multiline text and h contraction
        let multi = "abc\ndef\nghi"
        #expect(engine.handleKey("v", in: multi, selection: NSRange(location: 1, length: 0)) == .enterMode(.visual))
        if case let .setSelection(downSel) = engine.handleKey("j", in: multi, selection: NSRange(location: 1, length: 0)) {
            #expect((multi as NSString).substring(with: downSel) == "bc\nde")
            if case let .setSelection(leftSel) = engine.handleKey("h", in: multi, selection: downSel) {
                #expect((multi as NSString).substring(with: leftSel) == "bc\nd")
                if case let .setSelection(upSel) = engine.handleKey("k", in: multi, selection: leftSel) {
                    #expect((multi as NSString).substring(with: upSel) == "ab")
                } else { Issue.record("Expected setSelection for visual k") }
            } else { Issue.record("Expected setSelection for visual h") }
        } else { Issue.record("Expected setSelection for visual j") }
        _ = engine.handleKey("", isEscape: true, in: multi, selection: NSRange(location: 0, length: 0))

        // Visual yank + Escape
        #expect(engine.handleKey("v", in: text, selection: NSRange(location: 2, length: 0)) == .enterMode(.visual))
        if case let .setSelection(visSel) = engine.handleKey("l", in: text, selection: NSRange(location: 2, length: 0)) {
            if case let .yank(yanked) = engine.handleKey("y", in: text, selection: visSel) {
                #expect(yanked == "or")
                #expect(engine.mode == .normal)
            } else { Issue.record("Expected yank for visual y") }
        } else { Issue.record("Expected setSelection for visual l") }

        #expect(engine.handleKey("v", in: text, selection: NSRange(location: 2, length: 0)) == .enterMode(.visual))
        #expect(engine.handleKey("", isEscape: true, in: text, selection: NSRange(location: 2, length: 0)) == .enterMode(.normal))
        #expect(engine.mode == .normal)
    }

    @Test func vimComposedEmojiSafetyEmptyNoteAndExternalVisualSync() {
        let engine = VimModeEngine()

        // 1. Emoji & ZWJ composed character sequence safety (Bug #16)
        let emojiText = "Hi 🚀 ok" // UTF-16: H(0) i(1) ' '(2) 🚀(3..4) ' '(5) o(6) k(7)
        let emojiPos = NSRange(location: 3, length: 0)

        // `a` on 🚀 lands cleanly at UTF-16 index 5 (after 🚀), never index 4
        if case let .moveCursor(r) = engine.handleKey("a", in: emojiText, selection: emojiPos) {
            #expect(r.location == 5)
            #expect(engine.mode == .insert)
        } else { Issue.record("Expected moveCursor for a on emoji") }
        engine.reset(to: .normal)

        // `x` on 🚀 deletes the entire surrogate pair cleanly
        if case let .edit(edit) = engine.handleKey("x", in: emojiText, selection: emojiPos) {
            let applied = edit.applying(to: emojiText)
            #expect(applied.text == "Hi  ok")
            #expect(applied.selection.location == 3)
            #expect(engine.register == "🚀")
        } else { Issue.record("Expected edit for x on emoji") }

        // `l` and `h` step cleanly over 🚀 as a single character
        if case let .moveCursor(r) = engine.handleKey("l", in: emojiText, selection: emojiPos) {
            #expect(r.location == 5)
            if case let .moveCursor(back) = engine.handleKey("h", in: emojiText, selection: r) {
                #expect(back.location == 3)
            } else { Issue.record("Expected moveCursor for h across emoji") }
        } else { Issue.record("Expected moveCursor for l across emoji") }

        // ZWJ family emoji ("👨‍👩‍👧" is 8 UTF-16 code units)
        let zwjText = "A 👨‍👩‍👧 B" // A(0) ' '(1) 👨‍👩‍👧(2..9) ' '(10) B(11)
        let zwjPos = NSRange(location: 2, length: 0)
        if case let .moveCursor(r) = engine.handleKey("a", in: zwjText, selection: zwjPos) {
            #expect(r.location == 10)
        } else { Issue.record("Expected moveCursor for a on ZWJ emoji") }
        engine.reset(to: .normal)

        if case let .edit(edit) = engine.handleKey("x", in: zwjText, selection: zwjPos) {
            let applied = edit.applying(to: zwjText)
            #expect(applied.text == "A  B")
            #expect(engine.register == "👨‍👩‍👧")
        } else { Issue.record("Expected edit for x on ZWJ emoji") }

        // Deleting last ASCII char after an emoji aligns new cursor to the start of the emoji (never low surrogate)
        let trailingEmoji = "Hi 🚀k"
        if case let .edit(edit) = engine.handleKey("x", in: trailingEmoji, selection: NSRange(location: 5, length: 0)) {
            let applied = edit.applying(to: trailingEmoji)
            #expect(applied.text == "Hi 🚀")
            #expect(applied.selection.location == 3)
        } else { Issue.record("Expected edit for x after emoji") }

        // 2. Empty note "" motions & operators never crash (Depends #7)
        engine.reset(to: .normal)
        let empty = ""
        let zeroSel = NSRange(location: 0, length: 0)
        for key in ["h", "j", "k", "l", "0", "$", "w", "b", "e", "G", "x", "p"] {
            _ = engine.handleKey(key, in: empty, selection: zeroSel)
        }
        _ = engine.handleKey("g", in: empty, selection: zeroSel)
        #expect(engine.handleKey("g", in: empty, selection: zeroSel) == .moveCursor(zeroSel))
        _ = engine.handleKey("d", in: empty, selection: zeroSel)
        _ = engine.handleKey("d", in: empty, selection: zeroSel)
        #expect(engine.handleKey("v", in: empty, selection: zeroSel) == .enterMode(.visual))
        _ = engine.handleKey("l", in: empty, selection: zeroSel)
        _ = engine.handleKey("d", in: empty, selection: zeroSel)
        #expect(engine.mode == .normal)

        // 3. External visual selection sync (Depends #8)
        let doc = "alpha beta gamma"
        #expect(engine.handleKey("v", in: doc, selection: NSRange(location: 0, length: 0)) == .enterMode(.visual))
        if case let .setSelection(visSel) = engine.handleKey("w", in: doc, selection: NSRange(location: 0, length: 0)) {
            #expect((doc as NSString).substring(with: visSel) == "alpha b")
        } else { Issue.record("Expected setSelection for initial visual w") }

        // User drags mouse to select "gamma" (range 11..<16) while still in .visual mode, then presses `d`
        let mouseDragged = (doc as NSString).range(of: "gamma")
        if case let .edit(edit) = engine.handleKey("d", in: doc, selection: mouseDragged) {
            let applied = edit.applying(to: doc)
            #expect(applied.text == "alpha beta ")
            #expect(engine.register == "gamma")
            #expect(engine.mode == .normal)
        } else { Issue.record("Expected edit for visual d after mouse drag") }

        // User enters visual mode at 0, moves with `w`, drags mouse over "beta", and presses `y`
        #expect(engine.handleKey("v", in: doc, selection: NSRange(location: 0, length: 0)) == .enterMode(.visual))
        _ = engine.handleKey("w", in: doc, selection: NSRange(location: 0, length: 0))
        let draggedBeta = (doc as NSString).range(of: "beta")
        if case let .yank(yanked) = engine.handleKey("y", in: doc, selection: draggedBeta) {
            #expect(yanked == "beta")
            #expect(engine.mode == .normal)
        } else { Issue.record("Expected yank for visual y after mouse drag") }

        // User enters visual mode at 0, moves with `w`, then clicks mouse at "beta" (6, 0) and presses `l`
        #expect(engine.handleKey("v", in: doc, selection: NSRange(location: 0, length: 0)) == .enterMode(.visual))
        _ = engine.handleKey("w", in: doc, selection: NSRange(location: 0, length: 0))
        if case let .setSelection(resynced) = engine.handleKey("l", in: doc, selection: NSRange(location: 6, length: 0)) {
            #expect((doc as NSString).substring(with: resynced) == "be")
        } else { Issue.record("Expected setSelection after external click resync") }

        // reset(to:) clears visual anchor and lastVisualRange cleanly
        engine.reset(to: .visual)
        if case let .setSelection(freshSel) = engine.handleKey("l", in: doc, selection: NSRange(location: 11, length: 0)) {
            #expect((doc as NSString).substring(with: freshSel) == "ga")
        } else { Issue.record("Expected setSelection from new anchor after reset(to: .visual)") }
        engine.reset(to: .normal)
        #expect(engine.mode == .normal)
    }

    // MARK: - 2. SketchDocument JSON & Retina PNG + Audio Safety

    @Test func sketchDocumentJSONAndRetinaPNGRoundtrip() throws {
        let doc = SketchDocument(
            version: 1,
            canvasWidth: 320,
            canvasHeight: 200,
            strokes: [
                SketchStroke(
                    points: [CGPoint(x: 20, y: 30), CGPoint(x: 120, y: 80), CGPoint(x: 260, y: 50)],
                    colorHex: "#232529",
                    width: 4.0,
                    isHighlighter: false
                ),
                SketchStroke(
                    points: [CGPoint(x: 40, y: 120), CGPoint(x: 240, y: 120)],
                    colorHex: "#C67108",
                    width: 6.0,
                    isHighlighter: true
                ),
                SketchStroke(
                    points: [CGPoint(x: 160, y: 160)],
                    colorHex: "#2B6CB0",
                    width: 5.0,
                    isHighlighter: false
                )
            ]
        )

        let jsonData = try doc.encodedJSON()
        let decoded = try SketchDocument.decodedJSON(jsonData)
        #expect(decoded == doc)

        let pngData = try #require(doc.renderPNG(scale: 2.0, backgroundColorHex: "#FFFFFF"))
        // Verify PNG magic signature
        let headerBytes = Array(pngData.prefix(8))
        #expect(headerBytes == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        // Verify exact Retina @2x pixel dimensions (640 x 400)
        let source = try #require(CGImageSourceCreateWithData(pngData as CFData, nil))
        let cgImage = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(cgImage.width == 640)
        #expect(cgImage.height == 400)
    }

    @Test func audioRecorderAndSpeechTranscriberHandleUnavailableGracefully() async {
        let recorder = EngramAudioRecorder()
        #expect(recorder.isRecording == false)
        #expect(recorder.stopRecording() == nil)

        let missingURL = FileManager.default.temporaryDirectory.appendingPathComponent("nonexistent-engram-audio.m4a")
        let transcript = await SpeechTranscriber.transcribe(audioURL: missingURL)
        #expect(transcript == nil)
    }

    // MARK: - 3. GraphSimulation Convergence & Local Subgraph

    @Test func graphSimulationIsDeterministicConvergesAndFiltersLocalSubgraph() {
        let nodes = [
            GraphNode(id: "a", title: "Alpha", tags: ["core"]),
            GraphNode(id: "b", title: "Beta", tags: ["core"]),
            GraphNode(id: "c", title: "Gamma"),
            GraphNode(id: "d", title: "Delta"),
            GraphNode(id: "e", title: "Epsilon")
        ]
        let edges = [
            GraphEdge(sourceID: "a", targetID: "b"),
            GraphEdge(sourceID: "b", targetID: "c"),
            GraphEdge(sourceID: "c", targetID: "d")
            // "e" is disconnected
        ]

        let size = CGSize(width: 600, height: 480)
        let run1 = GraphSimulation.layout(nodes: nodes, edges: edges, iterations: 120, size: size)
        let run2 = GraphSimulation.layout(nodes: nodes, edges: edges, iterations: 120, size: size)

        #expect(run1 == run2)
        #expect(run1.count == 5)
        for node in run1 {
            #expect(node.position.x.isFinite && node.position.y.isFinite)
            #expect(node.position.x >= 0 && node.position.x <= size.width)
            #expect(node.position.y >= 0 && node.position.y <= size.height)
        }

        // Degrees accurately computed
        let byID = Dictionary(uniqueKeysWithValues: run1.map { ($0.id, $0) })
        #expect(byID["a"]?.degree == 1)
        #expect(byID["b"]?.degree == 2)
        #expect(byID["e"]?.degree == 0)

        // Distinct non-overlapping positions
        let posA = byID["a"]!.position
        let posB = byID["b"]!.position
        #expect(hypot(posA.x - posB.x, posA.y - posB.y) > 10)

        // 1-hop local subgraph around "b" contains {a, b, c} and 2 edges
        let hop1 = GraphSimulation.localSubgraph(around: "b", depth: 1, nodes: nodes, edges: edges)
        #expect(Set(hop1.nodes.map(\.id)) == Set(["a", "b", "c"]))
        #expect(hop1.edges.count == 2)

        // 2-hop local subgraph around "a" contains {a, b, c} (reaches c in 2 hops, excludes d & e)
        let hop2 = GraphSimulation.localSubgraph(around: "a", depth: 2, nodes: nodes, edges: edges)
        #expect(Set(hop2.nodes.map(\.id)) == Set(["a", "b", "c"]))
        #expect(hop2.edges.count == 2)

        // Unknown node yields empty subgraph
        let unknown = GraphSimulation.localSubgraph(around: "missing", depth: 1, nodes: nodes, edges: edges)
        #expect(unknown.nodes.isEmpty && unknown.edges.isEmpty)

        // Empty and single-node edge cases
        #expect(GraphSimulation.layout(nodes: [], edges: [], iterations: 10, size: size).isEmpty)
        let single = GraphSimulation.layout(
            nodes: [GraphNode(id: "solo", title: "Solo")],
            edges: [],
            iterations: 10,
            size: size
        )
        #expect(single.count == 1)
        #expect(single[0].position == CGPoint(x: size.width * 0.5, y: size.height * 0.5))
    }

    // MARK: - 4. CanvasDocument (JSON Canvas Spec v1.0)

    @Test func canvasDocumentJSONCanvasV1Roundtrip() throws {
        let doc = CanvasDocument(
            nodes: [
                .textNode(id: "n1", x: -120, y: 40, width: 260, height: 140, text: "# Idea\nDraft notes", color: "1"),
                .fileNode(id: "n2", x: 240, y: 40, width: 240, height: 120, file: "notes/architecture.md", subpath: "#Overview", color: "#2B6CB0"),
                .linkNode(id: "n3", x: 60, y: 260, width: 220, height: 90, url: "https://jsoncanvas.org/spec/1.0/")
            ],
            edges: [
                CanvasEdge(
                    id: "e1",
                    fromNode: "n1",
                    fromSide: .right,
                    toNode: "n2",
                    toSide: .left,
                    toEnd: .arrow,
                    color: "4",
                    label: "references"
                ),
                CanvasEdge(
                    id: "e2",
                    fromNode: "n2",
                    fromSide: .bottom,
                    toNode: "n3",
                    toSide: .top,
                    label: "spec"
                )
            ]
        )

        let data = try doc.encodedJSON(prettyPrinted: true)
        let decoded = try CanvasDocument.decodedJSON(data)
        #expect(decoded == doc)

        // Verify JSON Canvas v1.0 schema keys
        let rawObj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rawNodes = try #require(rawObj["nodes"] as? [[String: Any]])
        let rawEdges = try #require(rawObj["edges"] as? [[String: Any]])
        #expect(rawNodes.count == 3)
        #expect(rawNodes[0]["type"] as? String == "text")
        #expect(rawNodes[1]["file"] as? String == "notes/architecture.md")
        #expect(rawNodes[2]["url"] as? String == "https://jsoncanvas.org/spec/1.0/")
        #expect(rawEdges[0]["fromNode"] as? String == "n1")
        #expect(rawEdges[0]["toNode"] as? String == "n2")
        #expect(rawEdges[0]["fromSide"] as? String == "right")
        #expect(rawEdges[0]["toSide"] as? String == "left")
        #expect(rawEdges[0]["label"] as? String == "references")

        // Empty JSON Canvas `{}` is valid per spec v1.0
        let empty = try CanvasDocument.decodedJSON(Data("{}".utf8))
        #expect(empty.nodes.isEmpty && empty.edges.isEmpty)
    }

    // MARK: - 5. Expanded LaTeX Math & Mermaid Parsers

    @Test func expandedMathFormatterSupportsMatricesLimitsAlignedAndAccents() {
        let aligned = MathPrettyFormatter.format(#"""
        \begin{aligned}
        f(x) &= x^2 + 1 \\
        f'(x) &= 2x
        \end{aligned}
        """#)
        #expect(aligned.contains("\n"))
        #expect(aligned.contains("x²"))
        #expect(aligned.contains("f'(x)"))

        let pmatrix = MathPrettyFormatter.format(#"\begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}"#)
        #expect(pmatrix.contains("⎛"))
        #expect(pmatrix.contains("⎝"))
        #expect(pmatrix.contains("1"))
        #expect(pmatrix.contains("4"))

        let bmatrix = MathPrettyFormatter.format(#"\begin{bmatrix} a & b \\ c & d \end{bmatrix}"#)
        #expect(bmatrix.contains("⎡"))
        #expect(bmatrix.contains("⎣"))

        let limit = MathPrettyFormatter.format(#"\lim_{x \to \infty} \frac{1}{x} = 0"#)
        #expect(limit.contains("lim("))
        #expect(limit.contains("→"))
        #expect(limit.contains("∞"))

        let sumAndInt = MathPrettyFormatter.format(#"\sum_{i=1}^{n} i = \int_{0}^{n} x dx"#)
        #expect(sumAndInt.contains("∑"))
        #expect(sumAndInt.contains("ᵢ₌₁ⁿ"))
        #expect(sumAndInt.contains("∫₀ⁿ"))

        let rootAndText = MathPrettyFormatter.format(#"\sqrt{x^2 + 1} \text{ for all } \vec{v}, \hat{u}, \bar{x}"#)
        #expect(rootAndText.contains("√(x² + 1)"))
        #expect(rootAndText.contains(" for all "))
        #expect(rootAndText.contains("v\u{20D7}"))
        #expect(rootAndText.contains("u\u{0302}"))
        #expect(rootAndText.contains("x\u{0304}"))
    }

    @Test func expandedMermaidParsersSupportStateERAndGantt() {
        let stateSrc = """
        stateDiagram-v2
          [*] --> Idle
          Idle --> Editing : type
          Editing --> Saved : save
          Saved --> [*]
        """
        if case let .state(states, transitions) = MermaidDiagram.parse(stateSrc) {
            #expect(states == ["Idle", "Editing", "Saved"])
            #expect(transitions.count == 4)
            #expect(transitions[0] == MermaidDiagram.StateTransition(from: "[*]", to: "Idle", label: nil))
            #expect(transitions[1] == MermaidDiagram.StateTransition(from: "Idle", to: "Editing", label: "type"))
        } else {
            Issue.record("Expected .state diagram")
        }

        let erSrc = """
        erDiagram
          NOTE ||--o{ ATTACHMENT : embeds
          NOTE }|--|{ TAG : "tagged with"
        """
        if case let .er(entities, relations) = MermaidDiagram.parse(erSrc) {
            #expect(entities == ["NOTE", "ATTACHMENT", "TAG"])
            #expect(relations.count == 2)
            #expect(relations[0].from == "NOTE")
            #expect(relations[0].to == "ATTACHMENT")
            #expect(relations[0].label == "embeds")
            #expect(relations[1].label == "tagged with")
        } else {
            Issue.record("Expected .er diagram")
        }

        let ganttSrc = """
        gantt
          title Engram Roadmap
          dateFormat YYYY-MM-DD
          section Core
          Parser :p1, 2026-01-01, 5d
          Editor :after p1, 10d
          Polish :2026-01-16, 4d
        """
        if case let .gantt(title, tasks) = MermaidDiagram.parse(ganttSrc) {
            #expect(title == "Engram Roadmap")
            #expect(tasks.count == 3)
            #expect(tasks[0] == MermaidDiagram.GanttTask(name: "Parser", start: 0, duration: 5))
            #expect(tasks[1] == MermaidDiagram.GanttTask(name: "Editor", start: 5, duration: 10))
            #expect(tasks[2] == MermaidDiagram.GanttTask(name: "Polish", start: 15, duration: 4))
        } else {
            Issue.record("Expected .gantt diagram")
        }

        // Numeric gantt syntax
        let numericGantt = """
        gantt
          Design :0, 3
          Build :3, 5
        """
        if case let .gantt(title, tasks) = MermaidDiagram.parse(numericGantt) {
            #expect(title == nil)
            #expect(tasks.count == 2)
            #expect(tasks[0] == MermaidDiagram.GanttTask(name: "Design", start: 0, duration: 3))
            #expect(tasks[1] == MermaidDiagram.GanttTask(name: "Build", start: 3, duration: 5))
        } else {
            Issue.record("Expected numeric .gantt diagram")
        }
    }

    @Test @MainActor func swiftUIMediaAndGraphViewsInstantiateCleanly() {
        let theme = EngramTheme.graphite
        let tmpAudio = FileManager.default.temporaryDirectory.appendingPathComponent("test.m4a")
        _ = InlineAudioCardView(url: tmpAudio, filename: "Voice Memo.m4a", transcript: "Hello", theme: theme)
        _ = AudioRecorderSheet(theme: theme, onComplete: { _, _ in }, onCancel: {})

        let sketch = SketchDocument(strokes: [SketchStroke(points: [CGPoint(x: 10, y: 10)], colorHex: "#232529", width: 3)])
        _ = SketchCanvasSheet(initialDocument: sketch, theme: theme, onSave: { _, _ in }, onCancel: {})
        _ = InlineSketchCardView(document: sketch, theme: theme)

        _ = KnowledgeGraphView(
            nodes: [GraphNode(id: "1", title: "Root")],
            edges: [],
            activeNodeID: "1",
            theme: theme,
            onSelectNode: { _ in }
        )
        _ = SpatialCanvasView(
            document: CanvasDocument(nodes: [.textNode(x: 0, y: 0, text: "Card")]),
            availableNotes: [CanvasNoteItem(id: "1", title: "Note", filePath: "note.md")],
            theme: theme,
            onSave: { _ in }
        )
        _ = InlineMathCardView(source: #"\begin{pmatrix} 1 & 0 \\ 0 & 1 \end{pmatrix}"#, theme: theme)
        _ = InlineMermaidCardView(source: "stateDiagram-v2\n  [*] --> Ready", theme: theme)
    }
}
