import AppKit
import XCTest
import Carbon.HIToolbox
@testable import TexApp

/// A fixed grid for copy-mode tests. nil rows are "never seen".
private struct Grid: CopyTextSource {
    var rows: [[String]?]
    var cols: Int
    var pageRows: Int
    var rowCount: Int { rows.count }
    init(_ lines: [String?], cols: Int = 20, page: Int = 4) {
        rows = lines.map { $0.map { $0.map(String.init) } }
        self.cols = cols
        pageRows = page
    }
    func rowCells(_ row: Int) -> [String]? { rows.indices.contains(row) ? rows[row] : nil }
}

private func keys(_ s: String) -> [CopyKey] { s.map { CopyKey.char($0) } }

/// Feeds keys and returns the last effect.
@discardableResult
private func press(_ st: inout CopyModeState, _ ks: [CopyKey], _ src: CopyTextSource) -> CopyEffect {
    var last = CopyEffect.none
    for k in ks { last = st.handle(k, in: src) }
    return last
}

@discardableResult
private func press(_ st: inout CopyModeState, _ s: String, _ src: CopyTextSource) -> CopyEffect {
    press(&st, keys(s), src)
}

final class CopyModeMotionTests: XCTestCase {
    fileprivate let text = Grid([
        "hello world foo",
        "  indented line",
        "",
        "a.b(c) d_e  ",
        "last",
    ])

    func testHJKLAndArrows() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "l", text); XCTAssertEqual(s.cursor, CopyPos(0, 1))
        press(&s, "j", text); XCTAssertEqual(s.cursor, CopyPos(1, 1))
        press(&s, "h", text); XCTAssertEqual(s.cursor, CopyPos(1, 0))
        press(&s, "k", text); XCTAssertEqual(s.cursor, CopyPos(0, 0))
        press(&s, [.right, .down, .left, .up], text); XCTAssertEqual(s.cursor, CopyPos(0, 0))
    }

    func testMotionsClampAtEdges() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "hk", text); XCTAssertEqual(s.cursor, CopyPos(0, 0))
        press(&s, "50l", text); XCTAssertEqual(s.cursor.col, 19)
        press(&s, "99j", text); XCTAssertEqual(s.cursor.row, 4)
    }

    func testCountPrefix() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "3l", text); XCTAssertEqual(s.cursor, CopyPos(0, 3))
        press(&s, "2j", text); XCTAssertEqual(s.cursor, CopyPos(2, 3))
        press(&s, "10l", text); XCTAssertEqual(s.cursor, CopyPos(2, 13))
        XCTAssertNil(s.count)
    }

    func testVerticalMotionKeepsColumn() {
        // Wide characters make j/k land on the continuation cell; the column it wanted is kept.
        var src = Grid(["abcde", "x", "12345"])
        src.rows[1] = ["中", "", "x"]
        var s = CopyModeState(cursor: CopyPos(0, 1))
        press(&s, "j", src); XCTAssertEqual(s.cursor, CopyPos(1, 0), "moves off the wide cell's second half")
        press(&s, "j", src); XCTAssertEqual(s.cursor, CopyPos(2, 1), "wanted column restored")
    }

    func testLineStartFirstNonBlankEnd() {
        var s = CopyModeState(cursor: CopyPos(1, 8))
        press(&s, "0", text); XCTAssertEqual(s.cursor.col, 0)
        press(&s, "^", text); XCTAssertEqual(s.cursor.col, 2)
        press(&s, "$", text); XCTAssertEqual(s.cursor.col, 14)
        s.cursor = CopyPos(3, 0)
        press(&s, "$", text); XCTAssertEqual(s.cursor.col, 9, "trailing blanks skipped")
        s.cursor = CopyPos(2, 5)
        press(&s, "$", text); XCTAssertEqual(s.cursor.col, 0, "empty row")
        press(&s, [.end], text); XCTAssertEqual(s.cursor.col, 0)
    }

    func testWordForward() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "w", text); XCTAssertEqual(s.cursor, CopyPos(0, 6))
        press(&s, "w", text); XCTAssertEqual(s.cursor, CopyPos(0, 12))
        press(&s, "w", text); XCTAssertEqual(s.cursor, CopyPos(1, 2), "crosses rows, skips indentation")
        s.cursor = CopyPos(3, 0)
        press(&s, "w", text); XCTAssertEqual(s.cursor, CopyPos(3, 1), "punctuation is its own word")
        press(&s, "w", text); XCTAssertEqual(s.cursor, CopyPos(3, 2))
        press(&s, "2w", text); XCTAssertEqual(s.cursor, CopyPos(3, 4))
    }

    func testWordEndAndBackward() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "e", text); XCTAssertEqual(s.cursor, CopyPos(0, 4))
        press(&s, "e", text); XCTAssertEqual(s.cursor, CopyPos(0, 10))
        press(&s, "b", text); XCTAssertEqual(s.cursor, CopyPos(0, 6))
        press(&s, "b", text); XCTAssertEqual(s.cursor, CopyPos(0, 0))
        press(&s, "b", text); XCTAssertEqual(s.cursor, CopyPos(0, 0), "start of buffer")
        s.cursor = CopyPos(1, 2)
        press(&s, "b", text); XCTAssertEqual(s.cursor, CopyPos(0, 12), "back across rows")
        s.cursor = CopyPos(3, 7)
        press(&s, "b", text); XCTAssertEqual(s.cursor, CopyPos(3, 5), "back over the blank to the ) punctuation word")
    }

    func testTopBottom() {
        var s = CopyModeState(cursor: CopyPos(2, 3))
        press(&s, "G", text); XCTAssertEqual(s.cursor, CopyPos(4, 0))
        press(&s, "g", text); XCTAssertEqual(s.cursor, CopyPos(0, 0))
    }

    func testHalfAndFullPage() {
        let g = Grid((0..<30).map { "row \($0)" }, page: 10)
        var s = CopyModeState(cursor: CopyPos(15, 0))
        press(&s, [.ctrl("d")], g); XCTAssertEqual(s.cursor.row, 20)
        press(&s, [.ctrl("u"), .ctrl("u")], g); XCTAssertEqual(s.cursor.row, 10)
        press(&s, [.ctrl("f")], g); XCTAssertEqual(s.cursor.row, 19)
        press(&s, [.ctrl("b")], g); XCTAssertEqual(s.cursor.row, 10)
        press(&s, keys("2") + [.ctrl("d")], g); XCTAssertEqual(s.cursor.row, 20)
        press(&s, [.pageDown, .pageDown], g); XCTAssertEqual(s.cursor.row, 29, "clamped")
    }

    func testCharFind() {
        let g = Grid(["a-b-c-d x"])
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "f-", g); XCTAssertEqual(s.cursor.col, 1)
        press(&s, "2f-", g); XCTAssertEqual(s.cursor.col, 5)
        press(&s, "F-", g); XCTAssertEqual(s.cursor.col, 3)
        press(&s, "tx", g); XCTAssertEqual(s.cursor.col, 7)
        press(&s, "Ta", g); XCTAssertEqual(s.cursor.col, 1)
        XCTAssertEqual(press(&s, "fz", g), .beep, "no match")
        XCTAssertEqual(s.cursor.col, 1, "cursor stays")
        XCTAssertNil(s.pendingFind)
    }

    func testCharFindRepeat() {
        let g = Grid(["a-b-c-d"])
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "f-;", g); XCTAssertEqual(s.cursor.col, 3)
        press(&s, ";", g); XCTAssertEqual(s.cursor.col, 5)
        press(&s, ",", g); XCTAssertEqual(s.cursor.col, 3)
        s.cursor.col = 0
        press(&s, "t-", g); XCTAssertEqual(s.cursor.col, 0, "t stops before the - at 1")
        press(&s, ";", g); XCTAssertEqual(s.cursor.col, 2, "repeated t moves past the adjacent match")
        var fresh = CopyModeState(cursor: CopyPos(0, 0))
        XCTAssertEqual(press(&fresh, ";", g), .beep)
    }

    func testEscapeCancelsPendingCharFind() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "f", text)
        XCTAssertEqual(s.pendingFind, .f)
        XCTAssertEqual(press(&s, [.escape], text), .none, "Esc only cancels the f")
        XCTAssertNil(s.pendingFind)
    }

    func testViewportTop() {
        XCTAssertNil(CopyModeState.viewportTop(forCursorRow: 12, top: 10, rows: 5, maxTop: 100))
        XCTAssertEqual(CopyModeState.viewportTop(forCursorRow: 9, top: 10, rows: 5, maxTop: 100), 9)
        XCTAssertEqual(CopyModeState.viewportTop(forCursorRow: 15, top: 10, rows: 5, maxTop: 100), 11)
        XCTAssertEqual(CopyModeState.viewportTop(forCursorRow: 0, top: 10, rows: 5, maxTop: 100), 0)
        XCTAssertEqual(CopyModeState.viewportTop(forCursorRow: 200, top: 10, rows: 5, maxTop: 100), 100)
        XCTAssertNil(CopyModeState.viewportTop(forCursorRow: 104, top: 100, rows: 5, maxTop: 100))
    }
}

final class CopyModeSelectionTests: XCTestCase {
    fileprivate let text = Grid([
        "hello world foo",
        "  indented line",
        "",
        "a.b(c) d_e  ",
        "last",
    ])

    func testCharSelectionYank() {
        var s = CopyModeState(cursor: CopyPos(0, 6))
        press(&s, "v", text)
        XCTAssertTrue(s.hasSelection)
        press(&s, "j", text)
        XCTAssertEqual(press(&s, "y", text), .yank("world foo\n  inden"), "end column is inclusive")
    }

    func testSelectionBackwardsAndSwap() {
        var s = CopyModeState(cursor: CopyPos(1, 5))
        press(&s, "vk", text)
        XCTAssertEqual(s.selectedText(in: text), " world foo\n  inde")
        press(&s, "o", text)
        XCTAssertEqual(s.cursor, CopyPos(1, 5))
        XCTAssertEqual(s.anchor, CopyPos(0, 5))
        XCTAssertEqual(s.selectedText(in: text), " world foo\n  inde", "o keeps the same range")
    }

    func testLineSelection() {
        var s = CopyModeState(cursor: CopyPos(0, 6))
        press(&s, "Vjj", text)
        XCTAssertEqual(s.kind, .line)
        XCTAssertEqual(s.selectedText(in: text), "hello world foo\n  indented line\n")
        XCTAssertEqual(s.selectionColumns(row: 1, cols: 20), 0..<20)
        XCTAssertNil(s.selectionColumns(row: 3, cols: 20))
    }

    func testBlockSelection() {
        var s = CopyModeState(cursor: CopyPos(0, 2))
        press(&s, [.ctrl("v")], text)
        press(&s, "jj4l", text)
        XCTAssertEqual(s.kind, .block)
        XCTAssertEqual(s.selectedText(in: text), "llo w\ninden\n")
        XCTAssertEqual(s.selectionColumns(row: 2, cols: 20), 2..<7)
    }

    func testToggleAndSwitchKinds() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "v", text); XCTAssertTrue(s.hasSelection)
        press(&s, "v", text); XCTAssertFalse(s.hasSelection, "v again clears")
        press(&s, "vlV", text)
        XCTAssertEqual(s.kind, .line)
        XCTAssertEqual(s.anchor, CopyPos(0, 0), "switching kind keeps the anchor")
        press(&s, [.ctrl("v")], text); XCTAssertEqual(s.kind, .block)
        press(&s, [.ctrl("v")], text); XCTAssertFalse(s.hasSelection)
    }

    func testYankWithoutSelectionBeeps() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        XCTAssertEqual(press(&s, "y", text), .beep)
        XCTAssertEqual(press(&s, "o", text), .beep)
        XCTAssertEqual(press(&s, [.enter], text), .none)
    }

    func testEnterYanksSelection() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "ve", text)
        XCTAssertEqual(press(&s, [.enter], text), .yank("hello"))
    }

    func testYankToLineEnd() {
        var s = CopyModeState(cursor: CopyPos(3, 7))
        XCTAssertEqual(press(&s, "Y", text), .yank("d_e"))
        s.cursor = CopyPos(2, 0)
        XCTAssertEqual(press(&s, "Y", text), .beep, "nothing to yank")
    }

    func testEscapeClearsSelectionThenExits() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "vl", text)
        XCTAssertEqual(press(&s, [.escape], text), .none)
        XCTAssertFalse(s.hasSelection)
        press(&s, "5", text)
        XCTAssertEqual(press(&s, [.escape], text), .none, "Esc drops a pending count first")
        XCTAssertNil(s.count)
        XCTAssertEqual(press(&s, [.escape], text), .exit)
    }

    func testQuitAndCtrlC() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "v", text)
        XCTAssertEqual(press(&s, "q", text), .exit, "q exits even with a selection")
        XCTAssertEqual(press(&s, [.ctrl("c")], text), .exit)
    }

    func testOtherKeysAreSwallowed() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        XCTAssertEqual(press(&s, "zZx!", text), .none)
        XCTAssertEqual(s.cursor, CopyPos(0, 0))
    }

    func testSelectionOverUnseenRows() {
        let g = Grid(["top line", nil, nil, "bottom"])
        var s = CopyModeState(cursor: CopyPos(0, 4))
        press(&s, "vG$", g)
        XCTAssertEqual(s.selectedText(in: g), "line\n\n\nbottom")
    }

    func testWideCharactersYankWhole() {
        var g = Grid(["x"])
        g.rows[0] = ["a", "中", "", "b"]
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "l", g); XCTAssertEqual(s.cursor.col, 1)
        press(&s, "l", g); XCTAssertEqual(s.cursor.col, 3, "skips the continuation cell")
        s.cursor.col = 0
        press(&s, "vl", g)
        XCTAssertEqual(s.selectedText(in: g), "a中")
    }

    func testStatus() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        XCTAssertEqual(s.status, "COPY")
        press(&s, "v", text); XCTAssertEqual(s.status, "COPY · VISUAL")
        press(&s, "V", text); XCTAssertEqual(s.status, "COPY · LINE")
        press(&s, [.ctrl("v")], text); XCTAssertEqual(s.status, "COPY · BLOCK")
        press(&s, "12", text); XCTAssertEqual(s.status, "COPY · BLOCK 12")
        press(&s, [.escape, .escape], text)
        press(&s, "/ab", text); XCTAssertEqual(s.status, "/ab▏")
    }
}

final class CopyModeSearchTests: XCTestCase {
    fileprivate let text = Grid([
        "alpha beta",
        "gamma BETA delta",
        "nothing",
        "beta again",
    ])

    func testForwardSearchAndRepeat() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        XCTAssertEqual(press(&s, "/beta", text), .none)
        XCTAssertEqual(s.prompt?.text, "beta")
        XCTAssertEqual(press(&s, [.enter], text), .none)
        XCTAssertNil(s.prompt)
        XCTAssertEqual(s.cursor, CopyPos(0, 6))
        press(&s, "n", text); XCTAssertEqual(s.cursor, CopyPos(1, 6), "case-insensitive")
        press(&s, "n", text); XCTAssertEqual(s.cursor, CopyPos(3, 0))
        XCTAssertEqual(press(&s, "n", text), .search("beta", forward: true), "no more cached matches: ask the daemon")
        press(&s, "N", text); XCTAssertEqual(s.cursor, CopyPos(1, 6))
    }

    func testBackwardSearch() {
        var s = CopyModeState(cursor: CopyPos(3, 5))
        press(&s, "?beta", text); press(&s, [.enter], text)
        XCTAssertEqual(s.cursor, CopyPos(3, 0))
        press(&s, "n", text); XCTAssertEqual(s.cursor, CopyPos(1, 6))
        press(&s, "N", text); XCTAssertEqual(s.cursor, CopyPos(3, 0))
    }

    func testPromptEditing() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "/gx", text)
        press(&s, [.backspace], text)
        XCTAssertEqual(s.prompt?.text, "g")
        press(&s, "amma", text)
        press(&s, [.enter], text)
        XCTAssertEqual(s.cursor, CopyPos(1, 0))
        press(&s, "/zz", text)
        XCTAssertEqual(press(&s, [.escape], text), .none, "Esc closes the prompt, not copy mode")
        XCTAssertNil(s.prompt)
        XCTAssertEqual(s.lastSearch?.query, "gamma", "cancelled search isn't remembered")
        press(&s, "/", text); press(&s, [.backspace], text)
        XCTAssertNil(s.prompt, "backspace on an empty prompt closes it")
        press(&s, "/", text); press(&s, [.enter], text)
        XCTAssertNil(s.prompt)
        XCTAssertEqual(s.cursor, CopyPos(1, 0), "empty query does nothing")
    }

    func testPromptTakesMotionKeysAsText() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        press(&s, "/jq", text)
        XCTAssertEqual(s.prompt?.text, "jq")
        XCTAssertEqual(s.cursor, CopyPos(0, 0))
    }

    func testNWithoutSearchBeeps() {
        var s = CopyModeState(cursor: CopyPos(0, 0))
        XCTAssertEqual(press(&s, "n", text), .beep)
    }

    func testFindSkipsUnseenRows() {
        let g = Grid(["x", nil, "find me"])
        XCTAssertEqual(CopyModeState.find("me", forward: true, from: CopyPos(0, 0), in: g), CopyPos(2, 5))
        XCTAssertNil(CopyModeState.find("me", forward: false, from: CopyPos(2, 0), in: g))
        XCTAssertNil(CopyModeState.find("", forward: true, from: CopyPos(0, 0), in: g))
    }
}

final class TerminalBufferHistoryTests: XCTestCase {
    private func event(_ rows: [String], total: Int, offset: Int, cols: Int = 10, full: Bool = true) -> ScreenEvent {
        let lines = rows.enumerated().map { ["y": $0.offset, "runs": [["t": $0.element, "s": 0, "w": 1]]] as [String: Any] }
        let o: [String: Any] = ["type": "screen", "pane_id": "p", "full": full, "cols": cols, "rows": rows.count,
                                "scrollback": ["offset": offset, "total": total], "lines": lines]
        let data = try! JSONSerialization.data(withJSONObject: o)
        return try! JSONDecoder().decode(ScreenEvent.self, from: data)
    }

    func testAbsoluteRows() {
        let b = TerminalBuffer()
        _ = b.apply(event(["a", "b", "c"], total: 100, offset: 0), styles: [:])
        XCTAssertEqual(b.topRow, 100)
        XCTAssertEqual(b.rowCount, 103)
        _ = b.apply(event(["a", "b", "c"], total: 100, offset: 40), styles: [:])
        XCTAssertEqual(b.topRow, 60)
    }

    func testHistoryOnlyWhileRecording() {
        let b = TerminalBuffer()
        _ = b.apply(event(["one", "two"], total: 10, offset: 0), styles: [:])
        XCTAssertTrue(b.history.isEmpty)
        b.recordsHistory = true
        XCTAssertEqual(b.history[10], ["o", "n", "e"])
        XCTAssertEqual(b.history[11], ["t", "w", "o"])
        _ = b.apply(event(["eight", "nine"], total: 10, offset: 2), styles: [:])
        XCTAssertEqual(b.history[8]?.joined(), "eight")
        XCTAssertEqual(b.history[10]?.joined(), "one", "rows scrolled away stay cached")
        XCTAssertEqual(b.rowCells(10)?.joined(), "one")
        XCTAssertEqual(b.rowCells(9)?.joined(), "nine", "visible rows come from the screen")
        XCTAssertNil(b.rowCells(3))
        b.recordsHistory = false
        XCTAssertTrue(b.history.isEmpty)
    }

    func testResizeDropsHistory() {
        let b = TerminalBuffer()
        _ = b.apply(event(["one", "two"], total: 10, offset: 0), styles: [:])
        b.recordsHistory = true
        _ = b.apply(event(["x", "y"], total: 10, offset: 5), styles: [:])
        XCTAssertNotNil(b.history[11])
        _ = b.apply(event(["x", "y"], total: 10, offset: 5, cols: 12), styles: [:])
        XCTAssertNil(b.history[11])
        XCTAssertEqual(b.history[5]?.joined(), "x")
    }

    func testWideCells() {
        let b = TerminalBuffer()
        let data = #"{"type":"screen","pane_id":"p","full":true,"cols":6,"rows":1,"lines":[{"y":0,"runs":[{"t":"a","s":0,"w":1},{"t":"中文","s":0,"w":2}]}]}"#
        _ = b.apply(try! JSONDecoder().decode(ScreenEvent.self, from: Data(data.utf8)), styles: [:])
        XCTAssertEqual(b.cells(0), ["a", "中", "", "文", ""])
    }

    func testYankAcrossScrolledContent() {
        // Enter copy mode at the bottom, scroll up, select from there back down.
        let b = TerminalBuffer()
        _ = b.apply(event(["l20", "l21", "l22"], total: 20, offset: 0), styles: [:])
        b.recordsHistory = true
        _ = b.apply(event(["l17", "l18", "l19"], total: 20, offset: 3), styles: [:])
        var s = CopyModeState(cursor: CopyPos(18, 0))
        press(&s, "vjjjj$", b)
        XCTAssertEqual(s.cursor, CopyPos(22, 2))
        XCTAssertEqual(s.selectedText(in: b), "l18\nl19\nl20\nl21\nl22")
    }
}

final class LinkDetectorTests: XCTestCase {
    func testURLs() {
        let l = LinkDetector.links(in: ["see https://example.com/a?b=1, and (http://x.org/p_(q)) or file:///tmp/f.txt."])
        XCTAssertEqual(l.filter { $0.kind == .url }.map(\.text),
                       ["https://example.com/a?b=1", "http://x.org/p_(q)", "file:///tmp/f.txt"])
        XCTAssertFalse(l.contains { $0.kind == .path && $0.text.contains("example.com") }, "URL paths aren't file paths")
    }

    func testTrimURL() {
        XCTAssertEqual(LinkDetector.trimURL("https://a.b/c)."), "https://a.b/c")
        XCTAssertEqual(LinkDetector.trimURL("https://a.b/(c)"), "https://a.b/(c)")
        XCTAssertEqual(LinkDetector.trimURL("https://a.b/c!?\""), "https://a.b/c")
    }

    func testPathTokens() {
        XCTAssertEqual(LinkDetector.pathToken("/usr/bin/env"), "/usr/bin/env")
        XCTAssertEqual(LinkDetector.pathToken("~/notes.md"), "~/notes.md")
        XCTAssertEqual(LinkDetector.pathToken("./run.sh"), "./run.sh")
        XCTAssertEqual(LinkDetector.pathToken("../x"), "../x")
        XCTAssertEqual(LinkDetector.pathToken("src/main.go:12:3:"), "src/main.go")
        XCTAssertEqual(LinkDetector.pathToken("README.md."), "README.md")
        XCTAssertEqual(LinkDetector.pathToken("Makefile"), "Makefile")
        XCTAssertEqual(LinkDetector.pathToken("--file=/tmp/x"), "/tmp/x")
        XCTAssertNil(LinkDetector.pathToken("--verbose"))
        XCTAssertNil(LinkDetector.pathToken("/"))
        XCTAssertNil(LinkDetector.pathToken("~"))
        XCTAssertNil(LinkDetector.pathToken(".."))
        XCTAssertNil(LinkDetector.pathToken("//host/share"))
        XCTAssertNil(LinkDetector.pathToken("..."))
        XCTAssertNil(LinkDetector.pathToken("$HOME"))
        XCTAssertNil(LinkDetector.pathToken(""))
    }

    func testLinksSplitOnQuotesAndDedupe() {
        let l = LinkDetector.links(in: ["open \"/tmp/a b\" '/tmp/c' (/tmp/d) /tmp/c"])
        XCTAssertEqual(l.map(\.text), ["open", "/tmp/a", "b", "/tmp/c", "/tmp/d"])
    }

    func testResolve() {
        XCTAssertEqual(LinkDetector.resolve("~/x", cwd: nil, home: "/h"), "/h/x")
        XCTAssertEqual(LinkDetector.resolve("/a/../b", cwd: nil, home: "/h"), "/b")
        XCTAssertEqual(LinkDetector.resolve("x/y", cwd: "/w", home: "/h"), "/w/x/y")
        XCTAssertEqual(LinkDetector.resolve("../y", cwd: "/w/v", home: "/h"), "/w/y")
        XCTAssertEqual(LinkDetector.resolve("y", cwd: "~/p", home: "/h"), "/h/p/y")
        XCTAssertNil(LinkDetector.resolve("y", cwd: nil, home: "/h"))
        XCTAssertNil(LinkDetector.resolve("y", cwd: "", home: "/h"))
    }

    func testPreviewURLsOnDisk() throws {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tex-ql-\(UUID().uuidString)")
        try fm.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try "x".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("sub/b.md"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8)
        let d = dir.path
        let lines = [
            "a.txt sub missing.txt https://example.com/a.txt",
            "\(d)/sub/b.md:3 sub/ ./a.txt file://\(d)/Makefile Makefile",
        ]
        let urls = LinkDetector.previewURLs(lines: lines, cwd: d, home: "/nonexistent", exists: LinkDetector.fileExists)
        XCTAssertEqual(urls.map { $0.standardizedFileURL.path }, [
            "\(d)/a.txt", "\(d)/sub/b.md", "\(d)/sub", "\(d)/Makefile", // screen order
        ].map { URL(fileURLWithPath: $0).standardizedFileURL.path })
    }

    func testPreviewURLsWithInjectedFilesystem() {
        let fs: [String: Bool] = ["/w/app": true, "/w/x.go": false, "/h/n.txt": false]
        let urls = LinkDetector.previewURLs(lines: ["app x.go ~/n.txt ./app http://a/b"], cwd: "/w", home: "/h") {
            fs[$0].map { (true, $0) } ?? (false, false)
        }
        XCTAssertEqual(urls.map(\.path), ["/w/x.go", "/h/n.txt", "/w/app"],
                       "bare folder name skipped, ./app kept, web URL skipped")
    }

    func testJoinWrapped() {
        let rows: [[String]] = [
            "/very/long/pa".map(String.init),
            "th.txt done".map(String.init),
            "next".map(String.init),
            "full-width-x".map(String.init) + [" "],
            "separate".map(String.init),
        ]
        XCTAssertEqual(LinkDetector.joinWrapped(rows, cols: 13),
                       ["/very/long/path.txt done", "next", "full-width-x", "separate"])
        XCTAssertEqual(LinkDetector.joinWrapped(["abc".map(String.init)], cols: 3), ["abc"])
    }
}

final class ShellQuoteTests: XCTestCase {
    func testQuote() {
        XCTAssertEqual(ShellQuote.quote("/usr/local/bin"), "/usr/local/bin")
        XCTAssertEqual(ShellQuote.quote("a-b_c.d,e:f@g%h+i=j"), "a-b_c.d,e:f@g%h+i=j")
        XCTAssertEqual(ShellQuote.quote("/tmp/My File"), "'/tmp/My File'")
        XCTAssertEqual(ShellQuote.quote("it's"), #"'it'\''s'"#)
        XCTAssertEqual(ShellQuote.quote(""), "''")
        XCTAssertEqual(ShellQuote.quote("~/x"), "'~/x'", "no tilde expansion")
        XCTAssertEqual(ShellQuote.quote("$(rm -rf)"), "'$(rm -rf)'")
        XCTAssertEqual(ShellQuote.quote("a*b?[c]"), "'a*b?[c]'")
        XCTAssertEqual(ShellQuote.quote("café"), "'café'")
        XCTAssertEqual(ShellQuote.quote("a\nb"), "'a\nb'")
    }

    func testInsertionText() {
        XCTAssertEqual(ShellQuote.insertionText([]), "")
        XCTAssertEqual(ShellQuote.insertionText(["/a"]), "/a ")
        XCTAssertEqual(ShellQuote.insertionText(["/a b", "/c"]), "'/a b' /c ")
    }
}

final class CopyKeyEventTests: XCTestCase {
    private func ev(_ code: Int, _ chars: String, _ ign: String? = nil, _ mods: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0,
                         context: nil, characters: chars, charactersIgnoringModifiers: ign ?? chars,
                         isARepeat: false, keyCode: UInt16(code))!
    }

    func testMapping() {
        XCTAssertEqual(CopyKey(event: ev(kVK_Escape, "\u{1b}")), .escape)
        XCTAssertEqual(CopyKey(event: ev(kVK_Return, "\r")), .enter)
        XCTAssertEqual(CopyKey(event: ev(kVK_Delete, "\u{7f}")), .backspace)
        XCTAssertEqual(CopyKey(event: ev(kVK_UpArrow, "\u{F700}")), .up)
        XCTAssertEqual(CopyKey(event: ev(kVK_ANSI_J, "j")), .char("j"))
        XCTAssertEqual(CopyKey(event: ev(kVK_ANSI_G, "G", "g", .shift)), .char("G"))
        XCTAssertEqual(CopyKey(event: ev(kVK_ANSI_4, "$", "4", .shift)), .char("$"))
        XCTAssertEqual(CopyKey(event: ev(kVK_ANSI_U, "\u{15}", "u", .control)), .ctrl("u"))
        XCTAssertEqual(CopyKey(event: ev(kVK_ANSI_V, "\u{16}", "V", [.control, .shift])), .ctrl("v"))
        XCTAssertNil(CopyKey(event: ev(kVK_ANSI_C, "c", "c", .command)))
        XCTAssertNil(CopyKey(event: ev(kVK_F5, "\u{F708}")))
    }
}
