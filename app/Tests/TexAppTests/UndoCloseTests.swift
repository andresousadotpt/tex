import XCTest
@testable import TexApp

/// Layout record/restore for Reopen Closed Pane (⇧⌘T).
final class UndoCloseTests: XCTestCase {
    /// "a | (b / c)" with a 0.3 ratio on the outer split.
    func makeLayout() -> LayoutNode {
        let root = LayoutNode(vertical: false, a: LayoutNode(pane: "a"),
                              b: LayoutNode(vertical: true, a: LayoutNode(pane: "b"), b: LayoutNode(pane: "c")))
        root.ratio = 0.3
        return root
    }

    func shape(_ n: LayoutNode) -> String {
        if let p = n.paneID { return p }
        return "(" + n.children.map(shape).joined(separator: n.vertical ? "/" : "|") + ")"
    }

    func testCaptureRecordsSplitAndSibling() {
        let root = makeLayout()
        let a = ClosedPaneRecord.capture("a", session: "s", in: root)
        XCTAssertEqual(a, ClosedPaneRecord(paneID: "a", sessionID: "s", siblingLeaves: ["b", "c"],
                                           vertical: false, before: true, ratio: 0.3))
        let c = ClosedPaneRecord.capture("c", session: "s", in: root)
        XCTAssertEqual(c.siblingLeaves, ["b"])
        XCTAssertTrue(c.vertical)
        XCTAssertFalse(c.before)
        let alone = ClosedPaneRecord.capture("x", session: "s", in: LayoutNode(pane: "x"))
        XCTAssertEqual(alone.siblingLeaves, [])
        XCTAssertEqual(ClosedPaneRecord.capture("x", session: "s", in: nil).siblingLeaves, [])
    }

    func testRestorePutsPaneBackExactly() {
        for id in ["a", "b", "c"] {
            let root = makeLayout()
            let before = shape(root)
            let rec = ClosedPaneRecord.capture(id, session: "s", in: root)
            XCTAssertTrue(root.remove(id))
            let restored = rec.restore(into: root, focused: nil)
            XCTAssertEqual(shape(restored), before, id)
            XCTAssertEqual(restored.ratio, 0.3, accuracy: 0.0001, id)
        }
    }

    func testRestoreInReverseCloseOrder() {
        let root = makeLayout()
        let before = shape(root)
        let rb = ClosedPaneRecord.capture("b", session: "s", in: root)
        XCTAssertTrue(root.remove("b"))
        let ra = ClosedPaneRecord.capture("a", session: "s", in: root)
        XCTAssertTrue(root.remove("a"))
        XCTAssertEqual(shape(root), "c")
        let r1 = ra.restore(into: root, focused: "c")
        let r2 = rb.restore(into: r1, focused: "c")
        XCTAssertEqual(shape(r2), before)
    }

    func testRestoreFallsBackToNeighbourThenFocused() {
        // The sibling subtree changed (c went away): split the remaining neighbour.
        let root = makeLayout()
        let ra = ClosedPaneRecord.capture("a", session: "s", in: root)
        XCTAssertTrue(root.remove("a"))
        XCTAssertTrue(root.remove("c"))
        XCTAssertTrue(root.remove("b") == false)  // root was the leaf b
        let other = LayoutNode(vertical: true, a: LayoutNode(pane: "b"), b: LayoutNode(pane: "d"))
        XCTAssertEqual(shape(ra.restore(into: other, focused: "d")), "((a|b)/d)")

        // No neighbour left: split the focused pane.
        let lone = LayoutNode(vertical: false, a: LayoutNode(pane: "x"), b: LayoutNode(pane: "y"))
        XCTAssertEqual(shape(ra.restore(into: lone, focused: "y")), "(x|(y|a))")

        // Nothing at all: the pane alone.
        XCTAssertEqual(shape(ra.restore(into: nil, focused: nil)), "a")
    }

    func testRestoreIsANoOpWhenPaneIsShown() {
        let root = makeLayout()
        let rec = ClosedPaneRecord.capture("b", session: "s", in: root)
        XCTAssertEqual(shape(rec.restore(into: root, focused: nil)), "(a|(b/c))")
    }

    func testStoreIsBoundedAndTakesByID() {
        let store = ClosedLayouts()
        for i in 0..<25 { store.record(ClosedPaneRecord(paneID: "p\(i)", sessionID: "s")) }
        XCTAssertEqual(store.panes.count, store.limit)
        XCTAssertNil(store.take("p0"))
        XCTAssertEqual(store.take("p24")?.paneID, "p24")
        XCTAssertNil(store.take("p24"))
    }

    func testRequestBuilders() {
        XCTAssertEqual(NSDictionary(dictionary: Req.closePane("p_1")), ["type": "close_pane", "pane_id": "p_1"])
        XCTAssertEqual(NSDictionary(dictionary: Req.closeSession("s_1")), ["type": "close_session", "session_id": "s_1"])
        XCTAssertEqual(NSDictionary(dictionary: Req.undoClose()), ["type": "undo_close"])
    }

    /// An older texd answers close_pane with "unknown type"; the app then stops the pane.
    func testUnknownTypeFallback() {
        XCTAssertTrue(AppModel.isUnknownType("unknown type close_pane"))
        XCTAssertFalse(AppModel.isUnknownType("no pane p_1"))
        XCTAssertFalse(AppModel.isUnknownType(nil))
    }
}
