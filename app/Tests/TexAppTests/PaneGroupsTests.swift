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
}
