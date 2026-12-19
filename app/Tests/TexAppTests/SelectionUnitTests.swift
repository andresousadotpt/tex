import XCTest
@testable import TexApp

final class SelectionUnitTests: XCTestCase {
    private func row(_ s: String) -> [String] { s.map { String($0) } }

    func testWordSpan() {
        let r = row("foo bar  baz")
        let s = SelectionUnit.word.span(at: 5, y: 2, row: r)
        XCTAssertEqual([s.start.x, s.start.y, s.end.x, s.end.y], [4, 2, 7, 2])
        let blank = SelectionUnit.word.span(at: 7, y: 0, row: r)
        XCTAssertEqual([blank.start.x, blank.end.x], [7, 8])
        let past = SelectionUnit.word.span(at: 12, y: 0, row: r)
        XCTAssertEqual([past.start.x, past.end.x], [12, 12])
    }

    func testLineSpan() {
        let s = SelectionUnit.line.span(at: 3, y: 1, row: row("abcdef"))
        XCTAssertEqual([s.start.x, s.start.y, s.end.x, s.end.y], [0, 1, 6, 1])
    }

    func testExtendForwardAndBackwardByWord() {
        let r = row("foo bar baz")
        let origin = SelectionUnit.word.span(at: 5, y: 0, row: r) // "bar"
        // Drag right into "baz": whole of bar..baz.
        var (a, h) = SelectionUnit.extend(origin, to: SelectionUnit.word.span(at: 9, y: 0, row: r))
        XCTAssertEqual([a.x, h.x], [4, 11])
        // Drag left into "foo": anchor flips to the end of "bar".
        (a, h) = SelectionUnit.extend(origin, to: SelectionUnit.word.span(at: 1, y: 0, row: r))
        XCTAssertEqual([a.x, h.x], [7, 0])
        // Drag inside the word itself: stays the word.
        (a, h) = SelectionUnit.extend(origin, to: SelectionUnit.word.span(at: 4, y: 0, row: r))
        XCTAssertEqual([a.x, h.x], [4, 7])
    }

    func testExtendAcrossLines() {
        let origin = SelectionUnit.line.span(at: 0, y: 3, row: row("abc"))
        let (a, h) = SelectionUnit.extend(origin, to: SelectionUnit.line.span(at: 0, y: 1, row: row("xyz")))
        XCTAssertEqual([a.x, a.y, h.x, h.y], [3, 3, 0, 1])
    }
}
