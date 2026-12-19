import XCTest
@testable import TexApp

final class PaneGroupsTests: XCTestCase {
    private func pane(_ id: String) -> Pane {
        let json = #"{"id":"\#(id)","session_id":"s","title":"","cwd":"~","command":[],"status":"running","bell_count":0}"#
        return try! JSONDecoder().decode(Pane.self, from: Data(json.utf8))
    }

    private func ids(_ rows: [PaneGroups.Row]) -> [[String]] { rows.map { $0.panes.map(\.id) } }

    func testLonePanesAreOneRowEach() {
        let ps = ["a", "b", "c"].map(pane)
        XCTAssertEqual(ids(PaneGroups.rows(ps, groups: [])), [["a"], ["b"], ["c"]])
    }

    func testSplitGroupIsOneRowAtItsFirstPane() {
        let ps = ["a", "b", "c", "d", "e"].map(pane)
        // Layout order, not session order, inside the row.
        let rows = PaneGroups.rows(ps, groups: [["d", "b"], ["c"]])
        XCTAssertEqual(ids(rows), [["a"], ["d", "b"], ["c"], ["e"]])
    }

    func testFilteredPanesLeaveTheGroup() {
        let ps = ["b", "c"].map(pane)
        XCTAssertEqual(ids(PaneGroups.rows(ps, groups: [["a", "b"], ["x", "y"]])), [["b"], ["c"]])
    }

    func testRepresentativePrefersFocused() {
        let row = PaneGroups.Row(panes: ["a", "b"].map(pane))
        XCTAssertEqual(PaneGroups.representative(row, focused: "b")?.id, "b")
        XCTAssertEqual(PaneGroups.representative(row, focused: "z")?.id, "a")
    }

    func testParkedLayoutsRoundTrip() {
        let sid = "test-parked-\(UUID().uuidString)"
        let l = LayoutNode(pane: "a")
        l.split("a", with: "b", vertical: false)
        LayoutNode.saveParked([l], session: sid)
        XCTAssertEqual(LayoutNode.loadParked(session: sid).map(\.leaves), [["a", "b"]])
        LayoutNode.saveParked([], session: sid)
        XCTAssertTrue(LayoutNode.loadParked(session: sid).isEmpty)
    }

    func testCycleOrderWalksEverySessionInSidebarOrder() {
        func session(_ id: String, _ panes: [String]) -> Session {
            var s = try! JSONDecoder().decode(Session.self, from: Data(#"{"id":"\#(id)","name":"\#(id)","clients":0}"#.utf8))
            s.panes = panes.map(pane)
            return s
        }
        let ss = [session("s1", ["a", "b", "c"]), session("s2", ["d"]), session("s3", [])]
        let order = PaneGroups.cycleOrder(ss, groups: ["s1": [["c", "a"]]])
        XCTAssertEqual(order, [["c", "a"], ["b"], ["d"]])
        // ⌃⇥ steps by tab: from either pane of the split it goes to the next row.
        XCTAssertEqual(PaneGroups.step(order, from: "c", by: 1), "b")
        XCTAssertEqual(PaneGroups.step(order, from: "a", by: 1), "b")
        XCTAssertEqual(PaneGroups.step(order, from: "b", by: -1), "c")
        XCTAssertEqual(PaneGroups.step(order, from: "d", by: 1), "c")
        XCTAssertEqual(PaneGroups.step(order, from: "c", by: -1), "d")
        XCTAssertNil(PaneGroups.step([["c", "a"]], from: "c", by: 1))
    }

    func testImagePasteSendsControlV() {
        XCTAssertEqual(PasteContent.imagePasteKey, "\u{16}")
        let pb = NSPasteboard(name: NSPasteboard.Name("tex.test.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setData(Data([0x89, 0x50, 0x4e, 0x47]), forType: .png)
        XCTAssertEqual(PasteContent.of(pb), .image)
        pb.clearContents()
        pb.setString("hi", forType: .string)
        XCTAssertEqual(PasteContent.of(pb), .text("hi"))
        pb.clearContents()
        XCTAssertEqual(PasteContent.of(pb), .none)
    }

    // MARK: tab order (move_panes)

    func testReorderedMatchesTheDaemon() {
        let ids = ["a", "b", "c", "d"]
        XCTAssertEqual(PaneGroups.reordered(ids, id: { $0 }, moving: ["d"], before: "a"), ["d", "a", "b", "c"])
        XCTAssertEqual(PaneGroups.reordered(ids, id: { $0 }, moving: ["a"], before: nil), ["b", "c", "d", "a"])
        XCTAssertEqual(PaneGroups.reordered(ids, id: { $0 }, moving: ["c", "b"], before: "a"), ["c", "b", "a", "d"])
        XCTAssertEqual(PaneGroups.reordered(ids, id: { $0 }, moving: ["a"], before: "zz"), ["b", "c", "d", "a"])
    }

    func testMoveRequestForLoneTabs() {
        let order = ["a", "b", "c"]
        XCTAssertEqual(PaneGroups.moveRequest(tab: ["c"], before: ["a"], sessionOrder: order)?.before, "a")
        let end = PaneGroups.moveRequest(tab: ["a"], before: nil, sessionOrder: order)
        XCTAssertEqual(end?.ids, ["a"])
        XCTAssertNil(end?.before)
        // Dropping a tab onto itself or just after itself changes nothing.
        XCTAssertNil(PaneGroups.moveRequest(tab: ["b"], before: ["b"], sessionOrder: order))
        XCTAssertNil(PaneGroups.moveRequest(tab: ["b"], before: ["c"], sessionOrder: order))
        XCTAssertNil(PaneGroups.moveRequest(tab: ["c"], before: nil, sessionOrder: order))
    }

    func testMoveRequestForSplitTabs() {
        // Session order a b c d; split tab {c, a} (layout order c, a) sits at a's place.
        let order = ["a", "b", "c", "d"]
        let rows = PaneGroups.rows(order.map(pane), groups: [["c", "a"]]).map { $0.panes.map(\.id) }
        XCTAssertEqual(rows, [["c", "a"], ["b"], ["d"]])
        // Moving the split to the end moves both panes, in layout order.
        let r = PaneGroups.moveRequest(tab: ["c", "a"], before: nil, sessionOrder: order)
        XCTAssertEqual(r?.ids, ["c", "a"])
        XCTAssertNil(r?.before)
        // A tab dropped in front of the split goes before its first pane in session order.
        XCTAssertEqual(PaneGroups.moveRequest(tab: ["d"], before: ["c", "a"], sessionOrder: order)?.before, "a")
        let after = PaneGroups.reordered(order, id: { $0 }, moving: ["d"], before: "a")
        XCTAssertEqual(PaneGroups.rows(after.map(pane), groups: [["c", "a"]]).map { $0.panes.map(\.id) },
                       [["d"], ["c", "a"], ["b"]])
    }

    func testMoveRequestToAnotherSession() {
        // Into session x y: the target's first pane, or the end; never a no-op.
        XCTAssertEqual(PaneGroups.moveRequest(tab: ["a"], before: ["x"], sessionOrder: ["x", "y"], sameSession: false)?.before, "x")
        let end = PaneGroups.moveRequest(tab: ["b", "a"], before: nil, sessionOrder: ["x", "y"], sameSession: false)
        XCTAssertEqual(end?.ids, ["b", "a"])
        XCTAssertNil(end?.before)
    }

    func testLayoutCopyIsIndependent() {
        let root = LayoutNode(pane: "a")
        root.split("a", with: "b", vertical: true)
        let c = root.copy()
        _ = root.pruned(keeping: ["a"])
        XCTAssertEqual(c.leaves, ["a", "b"])
    }

    func testNeighbourTarget() {
        let tabs = [["a"], ["b"], ["c"]]
        XCTAssertNil(PaneGroups.neighbourTarget(tabs, index: 0, by: -1))
        XCTAssertEqual(PaneGroups.neighbourTarget(tabs, index: 1, by: -1), .some(["a"]))
        XCTAssertEqual(PaneGroups.neighbourTarget(tabs, index: 0, by: 1), .some(["c"]))
        XCTAssertEqual(PaneGroups.neighbourTarget(tabs, index: 1, by: 1), .some(nil))
        XCTAssertNil(PaneGroups.neighbourTarget(tabs, index: 2, by: 1))
    }

    func testMovePanesRequestShape() {
        XCTAssertEqual(NSDictionary(dictionary: Req.movePanes(["p_1", "p_2"], before: "p_3")),
                       ["type": "move_panes", "pane_ids": ["p_1", "p_2"], "before_pane_id": "p_3"])
        XCTAssertEqual(NSDictionary(dictionary: Req.movePanes(["p_1"], before: nil)),
                       ["type": "move_panes", "pane_ids": ["p_1"]])
        XCTAssertEqual(NSDictionary(dictionary: Req.movePanes(["p_1"], to: "s_2", before: nil)),
                       ["type": "move_panes", "pane_ids": ["p_1"], "session_id": "s_2"])
    }
}
