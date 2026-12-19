import AppKit
import XCTest
@testable import TexApp

final class ShortcutTests: XCTestCase {
    func testDefaultsHaveNoDuplicateCombos() {
        var seen: [KeyCombo: String] = [:]
        for a in ShortcutStore.shared.actions {
            guard let c = a.defaultCombo else { continue }
            XCTAssertNil(seen[c], "\(a.id) and \(seen[c] ?? "") share \(c.display)")
            seen[c] = a.id
        }
    }

    func testActionsHaveOneTarget() {
        for a in ShortcutStore.shared.actions {
            if a.group == .textEditing {
                XCTAssertNotNil(a.text, a.id); XCTAssertNil(a.selector, a.id)
            } else {
                XCTAssertNotNil(a.selector, a.id); XCTAssertNil(a.text, a.id)
            }
        }
    }

    func testDisplay() {
        XCTAssertEqual(KeyCombo("d", [.command, .shift]).display, "⇧⌘D")
        XCTAssertEqual(KeyCombo(KeyCombo.fn(NSLeftArrowFunctionKey), .option).display, "⌥←")
        XCTAssertEqual(KeyCombo("\u{8}", .command).display, "⌘⌫")
        XCTAssertEqual(KeyCombo("\r", [.command, .shift]).display, "⇧⌘↵")
        XCTAssertEqual(KeyCombo(KeyCombo.fn(NSF5FunctionKey), []).display, "F5")
    }

    func testAcceptable() {
        XCTAssertTrue(KeyCombo("k", .command).isAcceptable)
        XCTAssertTrue(KeyCombo(KeyCombo.fn(NSLeftArrowFunctionKey), .option).isAcceptable)
        XCTAssertTrue(KeyCombo(KeyCombo.fn(NSF5FunctionKey), []).isAcceptable)
        XCTAssertFalse(KeyCombo("k", []).isAcceptable)
        XCTAssertFalse(KeyCombo("k", .shift).isAcceptable)
    }

    func testModsIgnoreDeviceBits() {
        let raw = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x20)
        XCTAssertEqual(KeyCombo("b", raw), KeyCombo("b", .option))
    }

    func testTextEditingBytes() {
        let s = ShortcutStore.shared
        XCTAssertEqual(s.action("word-left")?.text, "\u{1b}b")
        XCTAssertEqual(s.action("word-right")?.text, "\u{1b}f")
        XCTAssertEqual(s.action("line-start")?.text, "\u{01}")
        XCTAssertEqual(s.action("line-end")?.text, "\u{05}")
    }
}
