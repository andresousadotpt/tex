import AppKit
import XCTest
@testable import TexApp

/// Settings › Terminal behaviour: option key (migration, left/right Alt), copy on selection,
/// default folder and shell for new sessions.
final class TerminalPrefsTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "TerminalPrefsTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: option key

    func testOptionKeyDefaultsToComposing() {
        XCTAssertEqual(TerminalPrefs.optionKey(in: defaults), .composesText)
        XCTAssertFalse(defaults.bool(forKey: TerminalPrefs.Key.copyOnSelection))
        XCTAssertNil(TerminalPrefs.sessionDirectory(in: defaults))
        XCTAssertNil(TerminalPrefs.shellCommand(in: defaults))
    }

    func testOptionKeyMigratesLegacyValues() {
        for (old, new) in [("characters", TerminalPrefs.OptionKey.composesText), ("meta", .actsAsAlt),
                           ("leftMeta", .leftActsAsAlt), ("bogus", .composesText)] {
            defaults.removeObject(forKey: TerminalPrefs.Key.optionKey)
            defaults.set(old, forKey: TerminalPrefs.Key.legacyOptionKey)
            XCTAssertEqual(TerminalPrefs.optionKey(in: defaults), new, old)
        }
    }

    func testOptionKeyNewValueWinsAndClearsLegacy() {
        defaults.set("meta", forKey: TerminalPrefs.Key.legacyOptionKey)
        TerminalPrefs.setOptionKey(.rightActsAsAlt, in: defaults)
        XCTAssertEqual(defaults.string(forKey: "terminalOptionKeyBehavior"), "rightActsAsAlt")
        XCTAssertNil(defaults.object(forKey: TerminalPrefs.Key.legacyOptionKey))
        XCTAssertEqual(TerminalPrefs.optionKey(in: defaults), .rightActsAsAlt)
    }

    func testRawValuesMatchRex() {
        XCTAssertEqual(TerminalPrefs.OptionKey.allCases.map(\.rawValue),
                       ["composesText", "actsAsAlt", "leftActsAsAlt", "rightActsAsAlt"])
    }

    func testLeftRightAlt() {
        let left = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x20)
        let right = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x40)
        let both = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x60)
        let plain = NSEvent.ModifierFlags.option
        let noOption = NSEvent.ModifierFlags(rawValue: 0x20)
        func alt(_ b: TerminalPrefs.OptionKey, _ f: NSEvent.ModifierFlags) -> Bool {
            TerminalPrefs.optionActsAsAlt(b, flags: f)
        }
        for f in [left, right, both, plain] { XCTAssertFalse(alt(.composesText, f)) }
        for f in [left, right, both, plain] { XCTAssertTrue(alt(.actsAsAlt, f)) }
        XCTAssertTrue(alt(.leftActsAsAlt, left))
        XCTAssertFalse(alt(.leftActsAsAlt, right))
        XCTAssertTrue(alt(.leftActsAsAlt, both))
        XCTAssertTrue(alt(.rightActsAsAlt, right))
        XCTAssertFalse(alt(.rightActsAsAlt, left))
        XCTAssertTrue(alt(.rightActsAsAlt, both))
        // No side bits (synthetic event): either side setting applies.
        XCTAssertTrue(alt(.leftActsAsAlt, plain))
        XCTAssertTrue(alt(.rightActsAsAlt, plain))
        // A stale side bit without the ⌥ flag never counts.
        XCTAssertFalse(alt(.actsAsAlt, noOption))
        XCTAssertFalse(alt(.leftActsAsAlt, noOption))
    }

    // MARK: new sessions

    func testSessionDirectory() {
        defaults.set("~/work", forKey: TerminalPrefs.Key.defaultDirectory)
        let home = NSHomeDirectory()
        XCTAssertEqual(TerminalPrefs.sessionDirectory(in: defaults, isDirectory: { _ in true }), home + "/work")
        XCTAssertNil(TerminalPrefs.sessionDirectory(in: defaults, isDirectory: { _ in false }))
        defaults.set("  ", forKey: TerminalPrefs.Key.defaultDirectory)
        XCTAssertNil(TerminalPrefs.sessionDirectory(in: defaults, isDirectory: { _ in true }))
    }

    func testShellCommand() {
        defaults.set("/opt/homebrew/bin/fish -l", forKey: TerminalPrefs.Key.shell)
        XCTAssertEqual(TerminalPrefs.shellCommand(in: defaults), ["/opt/homebrew/bin/fish", "-l"])
        defaults.set("~/bin/my-shell", forKey: TerminalPrefs.Key.shell)
        XCTAssertEqual(TerminalPrefs.shellCommand(in: defaults), [NSHomeDirectory() + "/bin/my-shell"])
        defaults.set("   ", forKey: TerminalPrefs.Key.shell)
        XCTAssertNil(TerminalPrefs.shellCommand(in: defaults))
        defaults.set("zsh -c 'unterminated", forKey: TerminalPrefs.Key.shell)
        XCTAssertNil(TerminalPrefs.shellCommand(in: defaults))
    }

    func testSplitCommand() {
        XCTAssertEqual(TerminalPrefs.splitCommand("a  b\tc"), ["a", "b", "c"])
        XCTAssertEqual(TerminalPrefs.splitCommand("sh -c 'echo hi there'"), ["sh", "-c", "echo hi there"])
        XCTAssertEqual(TerminalPrefs.splitCommand(#"x "a \"q\" b" c\ d"#), ["x", #"a "q" b"#, "c d"])
        XCTAssertEqual(TerminalPrefs.splitCommand(#"x '' y"#), ["x", "", "y"])
        XCTAssertEqual(TerminalPrefs.splitCommand(""), [])
        XCTAssertNil(TerminalPrefs.splitCommand("a 'b"))
        XCTAssertNil(TerminalPrefs.splitCommand("a \\"))
    }

    func testRequestsCarryCommand() {
        let s = Req.newSession(name: nil, cwd: "/tmp", command: ["/bin/sh"], cols: 80, rows: 24)
        XCTAssertEqual(s["command"] as? [String], ["/bin/sh"])
        let p = Req.newPane(session: "s_1", cwd: nil, command: ["/bin/sh", "-l"], cols: 80, rows: 24)
        XCTAssertEqual(p["command"] as? [String], ["/bin/sh", "-l"])
        XCTAssertNil(Req.newPane(session: "s_1", cwd: nil, cols: 80, rows: 24)["command"])
    }
}
