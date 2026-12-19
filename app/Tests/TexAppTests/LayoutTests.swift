import AppKit
import XCTest
@testable import TexApp

/// Pure layout logic: split frames, neighbours, swapping/moving panes, and the floating
/// pane model (frames, minimize/restore, persistence). No views, no GUI.
final class LayoutTests: XCTestCase {
    private let area = NSRect(x: 8, y: 8, width: 1000, height: 600)

    /// a | (b / c): a on the left, b above c on the right.
    private func threePanes() -> LayoutNode {
        let root = LayoutNode(pane: "a")
        root.split("a", with: "b", vertical: false)
        root.split("b", with: "c", vertical: true)
        return root
    }

    // MARK: LayoutNode geometry

    func testFramesMatchSplitRects() {
        let f = threePanes().frames(in: area, gutter: 8)
        XCTAssertEqual(Set(f.keys), ["a", "b", "c"])
        XCTAssertEqual(f["a"], NSRect(x: 8, y: 8, width: 496, height: 600))
        XCTAssertEqual(f["b"]!.minX, 512)
        XCTAssertEqual(f["b"]!.maxY + 8, f["c"]!.minY)
        XCTAssertEqual(f["c"]!.maxY, area.maxY)
    }

    func testSplitRectsClampRatio() {
        let (a, b) = PaneGeometry.splitRects(NSRect(x: 0, y: 0, width: 108, height: 50), vertical: false, ratio: 0.0, gutter: 8)
        XCTAssertEqual(a.width, 10)
        XCTAssertEqual(b.minX, 18)
        XCTAssertEqual(b.width, 90)
    }

    func testNeighbours() {
        let root = threePanes()
        XCTAssertEqual(root.neighbor(of: "a", .right, in: area), "b") // b and c tie on distance; id breaks it
        XCTAssertNil(root.neighbor(of: "a", .left, in: area))
        XCTAssertNil(root.neighbor(of: "a", .up, in: area))
        XCTAssertEqual(root.neighbor(of: "b", .down, in: area), "c")
        XCTAssertEqual(root.neighbor(of: "c", .up, in: area), "b")
        XCTAssertEqual(root.neighbor(of: "c", .left, in: area), "a")
        XCTAssertNil(root.neighbor(of: "c", .right, in: area))
        XCTAssertNil(root.neighbor(of: "missing", .right, in: area))
    }

    func testNeighbourPrefersOverlap() {
        let frames: [String: NSRect] = [
            "cur": NSRect(x: 0, y: 0, width: 100, height: 100),
            "near-no-overlap": NSRect(x: 110, y: 120, width: 50, height: 50),
            "far-overlap": NSRect(x: 400, y: 50, width: 50, height: 50),
        ]
        XCTAssertEqual(PaneGeometry.neighbor(of: frames["cur"]!, among: frames, excluding: "cur", .right), "far-overlap")
    }

    func testSwap() {
        let root = threePanes()
        XCTAssertTrue(root.swap("a", "c"))
        XCTAssertEqual(root.leaves, ["c", "b", "a"])
        XCTAssertFalse(root.swap("a", "a"))
        XCTAssertFalse(root.swap("a", "zz"))
        XCTAssertEqual(root.leaves, ["c", "b", "a"])
    }

    func testMoveSwapsWithNeighbourAndKeepsShape() {
        let root = threePanes()
        XCTAssertTrue(root.move("c", .up, in: area))
        XCTAssertEqual(root.leaves, ["a", "c", "b"])
        XCTAssertTrue(root.move("c", .left, in: area))
        XCTAssertEqual(root.leaves, ["c", "a", "b"])
        XCTAssertFalse(root.move("c", .left, in: area))
        XCTAssertEqual(root.leaves, ["c", "a", "b"])
        // The tree shape (and so every frame position) is unchanged; only panes moved.
        XCTAssertFalse(root.isLeaf)
        XCTAssertFalse(root.vertical)
        XCTAssertTrue(root.children[1].vertical)
    }

    func testMoveOnSinglePaneIsNoop() {
        let root = LayoutNode(pane: "a")
        for d in PaneDirection.allCases { XCTAssertFalse(root.move("a", d, in: area)) }
    }

    func testRemoveAfterFloatingLeavesSibling() {
        let root = threePanes()
        XCTAssertTrue(root.remove("b"))
        XCTAssertEqual(root.leaves, ["a", "c"])
        XCTAssertEqual(root.pruned(keeping: ["a", "c"])?.leaves, ["a", "c"])
    }

    // MARK: FloatingLayout frames

    func testClamp() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 500)
        XCTAssertEqual(FloatingLayout.clamp(CGRect(x: 700, y: 450, width: 300, height: 200), to: a),
                       CGRect(x: 500, y: 300, width: 300, height: 200))
        XCTAssertEqual(FloatingLayout.clamp(CGRect(x: -50, y: -10, width: 10, height: 10), to: a),
                       CGRect(x: 0, y: 0, width: 240, height: 140))
        XCTAssertEqual(FloatingLayout.clamp(CGRect(x: 10, y: 10, width: 2000, height: 2000), to: a), a)
        let tiny = CGRect(x: 0, y: 0, width: 100, height: 80)
        XCTAssertEqual(FloatingLayout.clamp(CGRect(x: 5, y: 5, width: 300, height: 300), to: tiny), tiny)
    }

    func testDefaultFrameIsCentredAndCascades() {
        let a = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let f0 = FloatingLayout.defaultFrame(in: a, index: 0)
        XCTAssertEqual(f0, CGRect(x: 200, y: 120, width: 600, height: 360))
        let f1 = FloatingLayout.defaultFrame(in: a, index: 1)
        XCTAssertEqual(f1.origin, CGPoint(x: 226, y: 146))
        XCTAssertTrue(a.contains(FloatingLayout.defaultFrame(in: a, index: 5)))
    }

    func testDragMoveIsClamped() {
        let a = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let s = CGRect(x: 100, y: 100, width: 300, height: 200)
        XCTAssertEqual(FloatingLayout.dragged(s, edges: [], by: CGSize(width: 50, height: -20), in: a),
                       CGRect(x: 150, y: 80, width: 300, height: 200))
        XCTAssertEqual(FloatingLayout.dragged(s, edges: [], by: CGSize(width: 5000, height: 5000), in: a),
                       CGRect(x: 700, y: 400, width: 300, height: 200))
    }

    func testDragResizeEdges() {
        let a = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let s = CGRect(x: 100, y: 100, width: 300, height: 200)
        // Bottom-right grows.
        XCTAssertEqual(FloatingLayout.dragged(s, edges: [.right, .bottom], by: CGSize(width: 40, height: 30), in: a),
                       CGRect(x: 100, y: 100, width: 340, height: 230))
        // Left edge keeps the right edge fixed and stops at the minimum width.
        XCTAssertEqual(FloatingLayout.dragged(s, edges: [.left], by: CGSize(width: 200, height: 0), in: a),
                       CGRect(x: 160, y: 100, width: 240, height: 200))
        // Top edge stops at the area.
        XCTAssertEqual(FloatingLayout.dragged(s, edges: [.top], by: CGSize(width: 0, height: -500), in: a),
                       CGRect(x: 100, y: 0, width: 300, height: 300))
        // Right edge stops at the area.
        XCTAssertEqual(FloatingLayout.dragged(s, edges: [.right], by: CGSize(width: 5000, height: 0), in: a).maxX, 1000)
    }

    // MARK: FloatingLayout state

    func testAddRaiseRemove() {
        var l = FloatingLayout()
        l.add("a", in: area)
        l.add("b", in: area)
        XCTAssertEqual(l.visible, ["a", "b"])
        XCTAssertEqual(l.top, "b")
        l.raise("a")
        XCTAssertEqual(l.top, "a")
        XCTAssertNotEqual(l.pane("a")!.frame, l.pane("b")!.frame, "cascaded")
        l.add("a", frame: CGRect(x: 20, y: 20, width: 300, height: 200), in: area) // re-adding replaces
        XCTAssertEqual(l.panes.map(\.id), ["b", "a"])
        XCTAssertTrue(l.remove("a"))
        XCTAssertFalse(l.remove("a"))
        XCTAssertEqual(l.ids, ["b"])
    }

    func testSetFrameClamps() {
        var l = FloatingLayout()
        l.add("a", in: area)
        l.setFrame("a", CGRect(x: -100, y: 0, width: 50, height: 50), in: area)
        XCTAssertEqual(l.pane("a")!.frame, CGRect(x: 8, y: 8, width: 240, height: 140))
    }

    func testToggleMinimize() {
        var l = FloatingLayout()
        l.add("a", in: area)
        l.add("b", in: area)
        XCTAssertEqual(l.toggleMinimize(focused: "b"), .minimized("b"))
        XCTAssertEqual(l.visible, ["a"])
        XCTAssertEqual(l.toggleMinimize(focused: "a"), .minimized("a"))
        XCTAssertEqual(l.minimized, ["b", "a"])
        // Focus is elsewhere: restore the last minimized pane first.
        XCTAssertEqual(l.toggleMinimize(focused: "docked"), .restored("a"))
        XCTAssertEqual(l.toggleMinimize(focused: nil), .restored("b"))
        XCTAssertEqual(l.toggleMinimize(focused: "docked"), .none)
        XCTAssertEqual(l.top, "b")
    }

    func testToggleMinimizeAll() {
        var l = FloatingLayout()
        l.add("a", in: area)
        l.add("b", in: area)
        l.setMinimized("a", true)
        XCTAssertTrue(l.toggleMinimizeAll(), "some shown → minimize all")
        XCTAssertEqual(l.visible, [])
        XCTAssertFalse(l.toggleMinimizeAll(), "all minimized → restore all")
        XCTAssertEqual(Set(l.visible), ["a", "b"])
    }

    func testZoomClearsWhenPaneGoesAway() {
        var l = FloatingLayout()
        l.add("a", in: area)
        l.zoomed = "a"
        l.setMinimized("a", true)
        XCTAssertNil(l.zoomed)
        l.setMinimized("a", false)
        l.zoomed = "a"
        l.prune(keeping: [])
        XCTAssertNil(l.zoomed)
        XCTAssertTrue(l.isEmpty)
    }

    func testPrune() {
        var l = FloatingLayout()
        l.add("a", in: area)
        l.add("b", in: area)
        l.prune(keeping: ["b", "z"])
        XCTAssertEqual(l.ids, ["b"])
    }

    // MARK: persistence

    func testEncodeDecodeRoundTrip() throws {
        var l = FloatingLayout()
        l.add("a", frame: CGRect(x: 10, y: 20, width: 300, height: 200), in: area)
        l.add("b", in: area)
        l.setMinimized("a", true)
        l.zoomed = "b"
        let d = try XCTUnwrap(l.encoded())
        let back = try XCTUnwrap(FloatingLayout.decode(d))
        XCTAssertEqual(back.panes, l.panes)
        XCTAssertNil(back.zoomed, "zoom is not persisted")
        let json = try XCTUnwrap(String(data: d, encoding: .utf8))
        XCTAssertTrue(json.contains("\"pane\":\"a\""))
        XCTAssertTrue(json.contains("\"min\":true"))
    }

    func testDecodeToleratesMissingMinimized() throws {
        let d = Data(#"{"panes":[{"pane":"p1","x":1,"y":2,"w":300,"h":200}]}"#.utf8)
        let l = try XCTUnwrap(FloatingLayout.decode(d))
        XCTAssertEqual(l.panes, [FloatingPane(id: "p1", frame: CGRect(x: 1, y: 2, width: 300, height: 200))])
        XCTAssertNil(FloatingLayout.decode(Data("nope".utf8)))
    }

    func testSaveLoadPerSession() throws {
        let suite = "tex.layouttests.\(UUID().uuidString)"
        let ud = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { ud.removePersistentDomain(forName: suite) }
        var l = FloatingLayout()
        l.add("a", in: area)
        l.save(session: "s1", defaults: ud)
        XCTAssertEqual(FloatingLayout.load(session: "s1", defaults: ud).ids, ["a"])
        XCTAssertTrue(FloatingLayout.load(session: "s2", defaults: ud).isEmpty)
        FloatingLayout().save(session: "s1", defaults: ud)
        XCTAssertNil(ud.data(forKey: "floating.s1"), "an empty layout removes the key")
    }

    func testLayoutNodeRoundTripAfterMove() throws {
        let root = threePanes()
        root.move("a", .right, in: area)
        let d = try JSONEncoder().encode(root)
        let back = try JSONDecoder().decode(LayoutNode.self, from: d)
        XCTAssertEqual(back.leaves, root.leaves)
    }
}
