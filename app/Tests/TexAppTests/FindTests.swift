import AppKit
import XCTest
@testable import TexApp

/// ⌘F find pill and ⇧⌘F Find in All Sessions: the parts that don't need a window.
final class FindTests: XCTestCase {
    private func bar() -> (FindBar, NSTextView) {
        let b = FindBar(frame: NSRect(origin: .zero, size: FindBar.size))
        return (b, NSTextView())
    }

    func testEscClosesAndReturnSteps() {
        let (b, tv) = bar()
        var closed = 0, steps: [String] = []
        b.onClose = { closed += 1 }
        b.onStep = { steps.append($0) }
        XCTAssertTrue(b.control(b.field, textView: tv, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(closed, 1, "Esc closes the find bar")
        XCTAssertTrue(b.control(b.field, textView: tv, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(steps, ["next"], "↵ goes to the next (older) match")
        XCTAssertFalse(b.control(b.field, textView: tv, doCommandBy: #selector(NSResponder.moveLeft(_:))),
                       "other editing commands stay with the field")
    }

    func testTypingSendsTheQuery() {
        let (b, _) = bar()
        var queries: [String] = []
        b.onQuery = { queries.append($0) }
        b.field.stringValue = "needle"
        b.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: b.field))
        XCTAssertEqual(queries, ["needle"])
    }

    func testRequestBuilders() {
        XCTAssertEqual(Req.find("p", query: "").count, 2, "an empty query ends find and sends no query field")
        XCTAssertEqual(Req.find("p", query: "x", step: "previous")["step"] as? String, "previous")
        XCTAssertNil(Req.find("p", query: "x", index: 0)["index"], "index 0 means none")
        XCTAssertEqual(Req.findAll("x")["type"] as? String, "find_all")
        XCTAssertEqual(Req.scroll("p", to: "top")["to"] as? String, "top")
        XCTAssertEqual(Req.scroll("p", prompts: -1)["prompts"] as? Int, -1)
    }

    func testFindAllHitsFlattenInOrder() throws {
        let json = """
        {"type":"find_results","query":"x","results":[
          {"pane_id":"p1","session_id":"s1","total":3,"lines":[{"index":1,"text":"x a","x":0,"w":1},{"index":2,"text":"b x","x":2,"w":1}]},
          {"pane_id":"p2","session_id":"s2","total":1,"lines":[{"index":1,"text":"x","x":0,"w":1}]}]}
        """
        let r = try JSONDecoder().decode(FindResults.self, from: Data(json.utf8))
        let m = FindAllModel()
        m.results = r.results
        XCTAssertEqual(m.hits.map(\.id), ["p1#1", "p1#2", "p2#1"])
    }

    func testSegmentsDefaultUnselected() throws {
        let f = try JSONDecoder().decode(FindInfo.self, from: Data(#"{"query":"q","total":2,"selected":0,"matches":[{"y":1,"x":2,"w":3}]}"#.utf8))
        XCTAssertEqual(f.matches, [FindSegment(y: 1, x: 2, w: 3, sel: false)])
    }
}
