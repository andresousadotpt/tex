import AppKit
import XCTest
import Carbon.HIToolbox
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

    /// Defaults match Rex 1.0.1's keymap where tex has the same command.
    func testRexDefaults() {
        let s = ShortcutStore.shared
        let up = KeyCombo.fn(NSUpArrowFunctionKey), left = KeyCombo.fn(NSLeftArrowFunctionKey)
        let expect: [String: KeyCombo] = [
            "find": KeyCombo("f", .command), "find-next": KeyCombo("g", .command),
            "find-previous": KeyCombo("g", [.command, .shift]), "find-all": KeyCombo("f", [.command, .shift]),
            "command-palette": KeyCombo("p", [.command, .shift]), "switch-session": KeyCombo("k", .command),
            "toggle-sidebar": KeyCombo("/", .command), "split-auto": KeyCombo("\r", .command),
            "split-up": KeyCombo(up, [.command, .shift]), "focus-left": KeyCombo(left, [.command, .option]),
            "previous-prompt": KeyCombo(up, .command), "next-session": KeyCombo("]", [.command, .shift]),
            "tab-1": KeyCombo("1", .command), "tab-9": KeyCombo("9", .command),
            "next-pane-all": KeyCombo("\t", .control), "previous-pane-all": KeyCombo("\t", [.control, .shift]),
            "reopen-closed": KeyCombo("t", [.command, .shift]), "float-pane": KeyCombo("\r", [.command, .option]),
            "minimize-floating": KeyCombo("m", [.command, .option]),
            "minimize-all-floating": KeyCombo("\r", [.command, .option, .shift]),
            "move-left": KeyCombo(left, [.command, .option, .shift]), "split-right-alt": KeyCombo(KeyCombo.fn(NSRightArrowFunctionKey), [.command, .shift]),
            "go-to-pane": KeyCombo("p", .command), "copy-mode": KeyCombo("c", [.command, .shift]),
            "quick-look": KeyCombo("y", .command), "insert-path": KeyCombo("i", [.command, .control]),
            "navigate-back": KeyCombo("[", [.command, .option]), "navigate-forward": KeyCombo("]", [.command, .option]),
            "activity-sidebar": KeyCombo(".", .command), "sidebar-filter": KeyCombo("f", [.command, .option]),
            "refresh-sessions": KeyCombo("r", .command), "close-session": KeyCombo("w", [.command, .option]),
            "toggle-unread": KeyCombo("u", [.command, .option]), "diagnostics": KeyCombo(",", [.command, .shift]),
            "check-updates": KeyCombo("u", [.command, .shift]),
            "detach-window": KeyCombo("w", [.command, .shift]), "zoom-pane": KeyCombo("\r", [.command, .shift]),
        ]
        for (id, c) in expect { XCTAssertEqual(s.action(id)?.defaultCombo, c, id) }
    }

    func testTabShortcutsGoThroughTheMonitor() throws {
        let tab = UInt16(kVK_Tab)
        func ev(_ m: NSEvent.ModifierFlags, _ chars: String) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: m, timestamp: 0, windowNumber: 0,
                                           context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                           isARepeat: false, keyCode: tab))
        }
        let s = ShortcutStore.shared
        XCTAssertEqual(s.monitoredAction(for: try ev(.control, "\t")), #selector(MainWindowController.nextPaneAnySession(_:)))
        XCTAssertEqual(s.monitoredAction(for: try ev([.control, .shift], "\u{19}")), #selector(MainWindowController.previousPaneAnySession(_:)))
        XCTAssertNil(s.monitoredAction(for: try ev([], "\t")), "plain Tab goes to the shell")
    }

    /// Every action with a selector appears in the main menu, so its key works and shows.
    func testEveryCommandIsReachableFromAMenuItem() {
        let s = ShortcutStore.shared
        for a in s.actions where a.group != .textEditing {
            let item = s.menuItem(a.id)
            XCTAssertEqual(item.action, a.selector, a.id)
            XCTAssertEqual(item.identifier?.rawValue, a.id)
            if let c = s.combo(a.id) { XCTAssertEqual(item.keyEquivalent, c.key, a.id) }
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

    /// The layout lookup maps ← to 0x1C and Home to 0x01; arrow combos must still resolve.
    func testArrowEventsResolveToFunctionKeys() throws {
        func ev(_ code: UInt16, _ fn: Int, _ m: NSEvent.ModifierFlags) throws -> NSEvent {
            let c = KeyCombo.fn(fn)
            return try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: m.union([.function, .numericPad]),
                                                  timestamp: 0, windowNumber: 0, context: nil, characters: c,
                                                  charactersIgnoringModifiers: c, isARepeat: false, keyCode: code))
        }
        let s = ShortcutStore.shared
        XCTAssertEqual(KeyCombo(event: try ev(123, NSLeftArrowFunctionKey, .command)), KeyCombo(KeyCombo.fn(NSLeftArrowFunctionKey), .command))
        XCTAssertEqual(KeyCombo(event: try ev(115, NSHomeFunctionKey, [])), KeyCombo(KeyCombo.fn(NSHomeFunctionKey), []))
        guard ShortcutStore.textEditingEnabled, !s.isCustomized("line-start"), !s.isCustomized("line-end") else { return }
        XCTAssertEqual(s.terminalText(for: try ev(123, NSLeftArrowFunctionKey, .command)), "\u{01}")
        XCTAssertEqual(s.terminalText(for: try ev(124, NSRightArrowFunctionKey, .command)), "\u{05}")
        XCTAssertEqual(s.terminalText(for: try ev(123, NSLeftArrowFunctionKey, .option)), "\u{1b}b")
    }
}
