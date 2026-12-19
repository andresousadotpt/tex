import XCTest
@testable import TexApp

final class UpdaterTests: XCTestCase {
    private let key = Updater.automaticChecksKey
    private var saved: Any?

    override func setUp() { saved = UserDefaults.standard.object(forKey: key) }

    override func tearDown() {
        if let saved { UserDefaults.standard.set(saved, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
    }

    func testDisabledOutsideReleaseBundle() {
        XCTAssertFalse(Updater.isEnabled(env: [:], bundle: .main))
        XCTAssertFalse(Updater.shared.isAvailable)
    }

    /// Without a running Sparkle updater the toggle reads and writes Sparkle's own key.
    func testAutomaticChecksFallsBackToSparkleDefault() {
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertTrue(Updater.shared.automaticallyChecks, "defaults to on, like Info.plist")
        Updater.shared.automaticallyChecks = false
        XCTAssertEqual(UserDefaults.standard.object(forKey: key) as? Bool, false)
        XCTAssertFalse(Updater.shared.automaticallyChecks)
        Updater.shared.automaticallyChecks = true
        XCTAssertTrue(Updater.shared.automaticallyChecks)
    }
}
