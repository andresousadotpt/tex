import AppKit
import ServiceManagement
import XCTest
@testable import TexApp

final class GeneralPrefsTests: XCTestCase {
    private var suite: String!
    private var d: UserDefaults!

    override func setUp() {
        suite = "tex.tests.general.\(UUID().uuidString)"
        d = UserDefaults(suiteName: suite)
    }

    override func tearDown() { d.removePersistentDomain(forName: suite) }

    func testDefaults() {
        XCTAssertEqual(GeneralPrefs.appIcon(d), .dockAndMenuBar)
        XCTAssertTrue(GeneralPrefs.showWindowAtLaunch(d))
        d.set(false, forKey: GeneralPrefs.showWindowAtLaunchKey)
        XCTAssertFalse(GeneralPrefs.showWindowAtLaunch(d))
        d.set("bogus", forKey: GeneralPrefs.appIconKey)
        XCTAssertEqual(GeneralPrefs.appIcon(d), .dockAndMenuBar)
    }

    func testMigratesHiddenMenuBarToDockOnly() {
        d.set(false, forKey: GeneralPrefs.legacyShowMenuBarKey)
        GeneralPrefs.migrate(d)
        XCTAssertEqual(GeneralPrefs.appIcon(d), .dockOnly)
        XCTAssertNil(d.object(forKey: GeneralPrefs.legacyShowMenuBarKey))
    }

    func testMigratesShownMenuBarToDefault() {
        d.set(true, forKey: GeneralPrefs.legacyShowMenuBarKey)
        GeneralPrefs.migrate(d)
        XCTAssertEqual(GeneralPrefs.appIcon(d), .dockAndMenuBar)
        XCTAssertNil(d.object(forKey: GeneralPrefs.legacyShowMenuBarKey))
    }

    func testMigrationKeepsExistingChoice() {
        d.set(AppIconVisibility.menuBarOnly.rawValue, forKey: GeneralPrefs.appIconKey)
        d.set(false, forKey: GeneralPrefs.legacyShowMenuBarKey)
        GeneralPrefs.migrate(d)
        XCTAssertEqual(GeneralPrefs.appIcon(d), .menuBarOnly)
        GeneralPrefs.migrate(d) // idempotent with nothing to migrate
        XCTAssertEqual(GeneralPrefs.appIcon(d), .menuBarOnly)
    }

    /// Every option keeps a Dock icon or a menu bar item; Menu bar only hides the Dock icon
    /// only while no window is open.
    func testNeverNeitherDockNorMenuBar() {
        for v in AppIconVisibility.allCases {
            for hasWindows in [true, false] {
                let dock = v.activationPolicy(hasWindows: hasWindows) == .regular
                XCTAssertTrue(dock || v.showsStatusItem, "\(v) hasWindows=\(hasWindows)")
            }
        }
        XCTAssertEqual(AppIconVisibility.menuBarOnly.activationPolicy(hasWindows: false), .accessory)
        XCTAssertEqual(AppIconVisibility.menuBarOnly.activationPolicy(hasWindows: true), .regular)
        XCTAssertEqual(AppIconVisibility.dockAndMenuBar.activationPolicy(hasWindows: false), .regular)
        XCTAssertFalse(AppIconVisibility.dockOnly.showsStatusItem)
    }

    /// The test runner isn't a Tex.app bundle, so login items are never touched here.
    func testLoginItemUnavailableOutsideAppBundle() {
        XCTAssertFalse(LoginItem.isSupported(bundle: .main))
        XCTAssertEqual(LoginItem.state, .unavailable)
    }

    func testLoginItemStatusMapping() {
        XCTAssertEqual(LoginItem.state(for: .enabled), .enabled)
        XCTAssertEqual(LoginItem.state(for: .requiresApproval), .requiresApproval)
        XCTAssertEqual(LoginItem.state(for: .notRegistered), .disabled)
        XCTAssertEqual(LoginItem.state(for: .notFound), .disabled)
    }
}
