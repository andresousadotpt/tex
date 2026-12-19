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
}
