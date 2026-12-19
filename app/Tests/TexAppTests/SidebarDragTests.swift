import XCTest
@testable import TexApp

final class SidebarDragTests: XCTestCase {
    typealias L = SidebarDragLayout

    // Session a: header (0–20), tabs a1 (20–50), a2 (50–80). Session b: header (80–110), tab b1 (110–140).
    // Without a2, header b moves up to 50–80 and b1 to 80–110.
    let items: [L.Item] = [
        .init(session: "a", tab: nil, minY: 0, height: 20),
        .init(session: "a", tab: ["a1"], minY: 20, height: 30),
        .init(session: "a", tab: ["a2", "a3"], minY: 50, height: 30),
        .init(session: "b", tab: nil, minY: 80, height: 30),
        .init(session: "b", tab: ["b1"], minY: 110, height: 30),
    ]

    func testSlotsLeaveOutTheDraggedTab() {
        XCTAssertEqual(L.slots(items, dragged: ["a1"]), [
            .init(session: "a", before: ["a2", "a3"], y: 20),
            .init(session: "a", before: nil, y: 50),
            .init(session: "b", before: ["b1"], y: 80),
            .init(session: "b", before: nil, y: 110),
        ])
    }

    func testNearestSlotStartsWhereTheTabWas() {
        let slots = L.slots(items, dragged: ["a2", "a3"])
        XCTAssertEqual(L.nearest(slots, top: 50), .init(session: "a", before: nil, y: 50))
        XCTAssertEqual(L.nearest(slots, top: 22), .init(session: "a", before: ["a1"], y: 20))
        XCTAssertEqual(L.nearest(slots, top: 85), .init(session: "b", before: ["b1"], y: 80))
        XCTAssertEqual(L.nearest(slots, top: 130), .init(session: "b", before: nil, y: 110))
    }

    func testEmptySessionStillTakesATab() {
        let only: [L.Item] = [
            .init(session: "a", tab: nil, minY: 0, height: 20),
            .init(session: "a", tab: ["a1"], minY: 20, height: 30),
            .init(session: "b", tab: nil, minY: 50, height: 30),
        ]
        XCTAssertEqual(L.slots(only, dragged: ["a1"]), [
            .init(session: "a", before: nil, y: 20),
            .init(session: "b", before: nil, y: 50),
        ])
    }
}
