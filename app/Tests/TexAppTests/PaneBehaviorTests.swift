import XCTest
@testable import TexApp

/// Settings › Appearance › Active pane / Splits & Focus: persistence, highlight and autobalance.
final class PaneBehaviorTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "PaneBehaviorTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: settings

    func testDefaultsKeepCurrentBehaviour() {
        let s = PaneBehaviorSettings(defaults: defaults)
        XCTAssertEqual(s, PaneBehaviorSettings())
        XCTAssertFalse(s.focusFollowsMouse)
        XCTAssertFalse(s.autobalanceSplits)
        XCTAssertTrue(s.highlightActivePane)
        XCTAssertEqual(s.highlightOpacity, 0.35)
    }

    func testPersistsUnderRexKeys() {
        let store = PaneBehavior(defaults: defaults)
        store.update {
            $0.focusFollowsMouse = true
            $0.autobalanceSplits = true
            $0.highlightActivePane = false
            $0.highlightOpacity = 0.8
        }
        XCTAssertEqual(defaults.object(forKey: "focusFollowsMouse") as? Bool, true)
        XCTAssertEqual(defaults.object(forKey: "autobalanceSplits") as? Bool, true)
        XCTAssertEqual(defaults.object(forKey: "highlightActivePane") as? Bool, false)
        XCTAssertEqual(PaneBehavior(defaults: defaults).settings, store.settings)
    }

    func testOpacityIsClamped() {
        defaults.set(5.0, forKey: PaneBehaviorSettings.Key.highlightOpacity)
        XCTAssertEqual(PaneBehaviorSettings(defaults: defaults).highlightOpacity, 1)
        defaults.set(-1.0, forKey: PaneBehaviorSettings.Key.highlightOpacity)
        XCTAssertEqual(PaneBehaviorSettings(defaults: defaults).highlightOpacity, 0.1)
    }

    func testFocusBorderAlpha() {
        var s = PaneBehaviorSettings()
        XCTAssertEqual(s.focusBorderAlpha(focused: true), 0.35)
        XCTAssertNil(s.focusBorderAlpha(focused: false))
        s.highlightOpacity = 0.6
        XCTAssertEqual(s.focusBorderAlpha(focused: true), 0.6)
        s.highlightActivePane = false
        XCTAssertNil(s.focusBorderAlpha(focused: true))
    }

    // MARK: autobalance

    func testBalanceEvensAChainOfColumns() {
        // a | (b | c): three equal columns.
        let root = LayoutNode(pane: "a")
        root.split("a", with: "b", vertical: false)
        root.split("b", with: "c", vertical: false)
        root.balance()
        XCTAssertEqual(root.ratio, 1.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(root.children[1].ratio, 0.5, accuracy: 1e-9)
        let w = root.frames(in: NSRect(x: 0, y: 0, width: 302, height: 100), gutter: 1)
        XCTAssertEqual(w["a"]!.width, 100)
        XCTAssertEqual(w["b"]!.width, 100)
        XCTAssertEqual(w["c"]!.width, 100)
    }

    func testBalanceCountsColumnsAcrossRows() {
        // a | (b over (c | d)): the right side spans two columns.
        let root = LayoutNode(pane: "a")
        root.split("a", with: "b", vertical: false)
        root.split("b", with: "c", vertical: true)
        root.split("c", with: "d", vertical: false)
        XCTAssertEqual(root.children[1].span(vertical: false), 2)
        XCTAssertEqual(root.children[1].span(vertical: true), 2)
        root.balance()
        XCTAssertEqual(root.ratio, 1.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(root.children[1].ratio, 0.5, accuracy: 1e-9)
    }

    func testDraggedDividerStaysPutButInnerSplitsBalance() {
        let root = LayoutNode(pane: "a")
        root.split("a", with: "b", vertical: false)
        root.split("b", with: "c", vertical: false)
        root.ratio = 0.7
        root.dragged = true
        root.children[1].ratio = 0.2
        root.balance()
        XCTAssertEqual(root.ratio, 0.7)
        XCTAssertEqual(root.children[1].ratio, 0.5, accuracy: 1e-9)
    }

    func testDraggedSurvivesRemoveAndPersistence() throws {
        let root = LayoutNode(pane: "a")
        root.split("a", with: "b", vertical: false)
        root.split("b", with: "c", vertical: true)
        root.children[1].dragged = true
        root.children[1].ratio = 0.8
        XCTAssertTrue(root.remove("a"))     // the inner split becomes the root
        XCTAssertEqual(root.dragged, true)
        XCTAssertEqual(root.ratio, 0.8)
        let back = try JSONDecoder().decode(LayoutNode.self, from: JSONEncoder().encode(root))
        XCTAssertEqual(back.dragged, true)
        // A fresh split is not pinned.
        root.split("b", with: "d", vertical: false)
        XCTAssertNil(root.children[0].dragged)
    }

    func testOldLayoutsWithoutDraggedStillDecode() throws {
        let json = #"{"vertical":false,"ratio":0.5,"children":[{"pane":"a","vertical":false,"ratio":0.5,"children":[]},{"pane":"b","vertical":false,"ratio":0.5,"children":[]}]}"#
        let n = try JSONDecoder().decode(LayoutNode.self, from: Data(json.utf8))
        XCTAssertEqual(n.leaves, ["a", "b"])
        XCTAssertNil(n.dragged)
    }

    func testPaneChangeVersusLayoutSwitch() {
        XCTAssertTrue(LayoutNode.isPaneChange(from: ["a"], to: ["a", "b"]))
        XCTAssertTrue(LayoutNode.isPaneChange(from: ["a", "b", "c"], to: ["a", "c"]))
        XCTAssertFalse(LayoutNode.isPaneChange(from: ["a", "b"], to: ["b", "a"]))
        XCTAssertFalse(LayoutNode.isPaneChange(from: ["a", "b"], to: ["x", "y"]))  // other session
        XCTAssertFalse(LayoutNode.isPaneChange(from: [], to: ["a", "b"]))          // first load
    }
}
