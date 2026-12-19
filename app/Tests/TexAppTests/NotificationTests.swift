import XCTest
@testable import TexApp

final class NotificationTests: XCTestCase {
    // MARK: fixtures (synthetic data only)

    private func pane(_ id: String, title: String = "zsh ~/x", status: String = "running",
                      exit: Int? = nil, bells: Int = 0) -> [String: Any] {
        var p: [String: Any] = ["id": id, "session_id": "s1", "title": title, "cwd": "/tmp/x",
                                "command": ["/bin/zsh"], "status": status, "bell_count": bells]
        if let exit { p["exit_code"] = exit }
        return p
    }

    private func snap(_ panes: [[String: Any]]) throws -> [Session] {
        let raw: [String: Any] = ["type": "sessions", "sessions": [["id": "s1", "name": "work", "clients": 1, "panes": panes]]]
        let data = try JSONSerialization.data(withJSONObject: raw)
        return try JSONDecoder().decode(SessionsMsg.self, from: data).sessions
    }

    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    // MARK: policy

    func testOnlyInBackgroundAndEnabledEvents() {
        var prefs = NotificationPrefs()
        prefs.systemNotifications = true
        XCTAssertEqual(ActivityPolicy.decide(.done, prefs: prefs, appActive: true, canPost: true), .none)
        XCTAssertEqual(ActivityPolicy.decide(.done, prefs: prefs, appActive: false, canPost: true),
                       ActivityDelivery(post: true, sound: false, badge: true))
        prefs.events.remove(.bell)
        XCTAssertEqual(ActivityPolicy.decide(.bell, prefs: prefs, appActive: false, canPost: true), .none)
    }

    func testNoPostWithoutBundleOrToggle() {
        var prefs = NotificationPrefs()
        prefs.systemNotifications = true
        prefs.playSound = true
        XCTAssertEqual(ActivityPolicy.decide(.error, prefs: prefs, appActive: false, canPost: false),
                       ActivityDelivery(post: false, sound: true, badge: true))
        prefs.systemNotifications = false
        prefs.badgeDock = false
        XCTAssertEqual(ActivityPolicy.decide(.error, prefs: prefs, appActive: false, canPost: true),
                       ActivityDelivery(post: false, sound: true, badge: false))
    }

    func testDefaults() {
        let p = NotificationPrefs()
        XCTAssertFalse(p.systemNotifications)
        XCTAssertFalse(p.playSound)
        XCTAssertTrue(p.badgeDock)
        XCTAssertEqual(p.events, Set(ActivityEvent.allCases))
    }

    func testPrefsRoundTrip() throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "tex.notif.tests.\(UUID().uuidString)"))
        var p = NotificationPrefs(defaults: d)
        XCTAssertEqual(p, NotificationPrefs())
        p.systemNotifications = true
        p.showActivityInSidebar = false
        p.events.remove(.attention)
        p.save(to: d)
        XCTAssertEqual(NotificationPrefs(defaults: d), p)
    }

    func testBadgeLabel() {
        var p = NotificationPrefs()
        XCTAssertNil(ActivityPolicy.badgeLabel(count: 0, prefs: p))
        XCTAssertEqual(ActivityPolicy.badgeLabel(count: 3, prefs: p), "3")
        XCTAssertEqual(ActivityPolicy.badgeLabel(count: 120, prefs: p), "99+")
        p.badgeDock = false
        XCTAssertNil(ActivityPolicy.badgeLabel(count: 3, prefs: p))
    }

    func testAvailabilityNeedsAppBundle() {
        let app = URL(fileURLWithPath: "/Applications/Tex.app")
        XCTAssertTrue(ActivityPolicy.notificationsAvailable(bundleURL: app, bundleID: "x", env: [:]))
        XCTAssertFalse(ActivityPolicy.notificationsAvailable(bundleURL: URL(fileURLWithPath: "/tmp/debug"), bundleID: "x", env: [:]))
        XCTAssertFalse(ActivityPolicy.notificationsAvailable(bundleURL: app, bundleID: nil, env: [:]))
        XCTAssertFalse(ActivityPolicy.notificationsAvailable(bundleURL: app, bundleID: "x", env: ["TEX_UI_DEMO": "split"]))
        // The test runner itself never qualifies.
        XCTAssertFalse(ActivityPolicy.notificationsAvailable())
    }

    func testBodyHasNoContents() {
        XCTAssertEqual(ActivityPolicy.body(.error, exitCode: 2), "Exited with code 2")
        XCTAssertEqual(ActivityPolicy.body(.done, exitCode: nil), "Finished")
    }

    // MARK: agent states

    func testAgentStates() {
        XCTAssertEqual(AgentActivity.of(title: "✳ Claude Code", agent: .claude), .idle)
        XCTAssertEqual(AgentActivity.of(title: "✶ Fix the sidebar", agent: .claude), .working)
        XCTAssertEqual(AgentActivity.of(title: "◑ Fix the sidebar", agent: .claude), .working)
        XCTAssertEqual(AgentActivity.of(title: "◇  Ready (repo)", agent: .gemini), .idle)
        XCTAssertEqual(AgentActivity.of(title: "✦  Working… (repo)", agent: .gemini), .working)
        XCTAssertEqual(AgentActivity.of(title: "✋  Action required (repo)", agent: .gemini), .needsInput)
        XCTAssertNil(AgentActivity.of(title: "codex ~/x", agent: .codex))
        XCTAssertNil(AgentActivity.of(title: "✳ Claude Code", agent: nil))
    }

    // MARK: detector

    func testFirstSnapshotIsSilent() throws {
        var d = ActivityDetector()
        XCTAssertEqual(d.update(try snap([pane("p1", status: "exited", exit: 1, bells: 4)]), now: t0), [])
    }

    func testBellAndExit() throws {
        var d = ActivityDetector()
        _ = d.update(try snap([pane("p1"), pane("p2"), pane("p3")]), now: t0)
        let out = d.update(try snap([pane("p1", bells: 1),
                                     pane("p2", status: "exited", exit: 0),
                                     pane("p3", status: "exited", exit: 127)]), now: t0 + 1)
        XCTAssertEqual(out.map(\.event), [.bell, .done, .error])
        XCTAssertEqual(out[2].exitCode, 127)
        XCTAssertEqual(out[0].session, "work")
    }

    func testCommandBackToShell() throws {
        var d = ActivityDetector()
        _ = d.update(try snap([pane("p1")]), now: t0)
        XCTAssertEqual(d.update(try snap([pane("p1", title: "make build")]), now: t0 + 1), [])
        // Short commands don't count.
        XCTAssertEqual(d.update(try snap([pane("p1")]), now: t0 + 2), [])
        _ = d.update(try snap([pane("p1", title: "make build")]), now: t0 + 10)
        let out = d.update(try snap([pane("p1")]), now: t0 + 20)
        XCTAssertEqual(out.map(\.event), [.done])
        XCTAssertEqual(out.first?.label, "zsh ~/x")
    }

    func testAgentGoesIdleAfterSettling() throws {
        var d = ActivityDetector()
        _ = d.update(try snap([pane("p1", title: "✳ Claude Code")]), now: t0)
        _ = d.update(try snap([pane("p1", title: "✶ Fix it")]), now: t0 + 1)
        // ✳ is also a spinner frame: a flicker back to working cancels it.
        XCTAssertEqual(d.update(try snap([pane("p1", title: "✳ Fix it")]), now: t0 + 2), [])
        _ = d.update(try snap([pane("p1", title: "✻ Fix it")]), now: t0 + 2.2)
        XCTAssertNil(d.nextDeadline)
        XCTAssertEqual(d.update(try snap([pane("p1", title: "✳ Fix it")]), now: t0 + 10), [])
        XCTAssertEqual(d.tick(now: t0 + 11), [])
        let out = d.tick(now: t0 + 10 + ActivityDetector.settle)
        XCTAssertEqual(out.map(\.event), [.done])
        XCTAssertEqual(out.first?.label, "Fix it")
        XCTAssertNil(d.nextDeadline)
    }

    func testAgentShortWorkIsQuiet() throws {
        var d = ActivityDetector()
        _ = d.update(try snap([pane("p1", title: "✳ Claude Code")]), now: t0)
        _ = d.update(try snap([pane("p1", title: "✶ Hi")]), now: t0 + 1)
        _ = d.update(try snap([pane("p1", title: "✳ Hi")]), now: t0 + 2)
        XCTAssertEqual(d.tick(now: t0 + 5), [])
    }

    func testAgentNeedsInput() throws {
        var d = ActivityDetector()
        _ = d.update(try snap([pane("p1", title: "✦  Working… (repo)")]), now: t0)
        let out = d.update(try snap([pane("p1", title: "✋  Action required (repo)")]), now: t0 + 1)
        XCTAssertEqual(out.map(\.event), [.attention])
        XCTAssertEqual(d.update(try snap([pane("p1", title: "✋  Action required (repo)", bells: 0)]), now: t0 + 2), [])
    }

    func testRemovedPanesAreForgotten() throws {
        var d = ActivityDetector()
        _ = d.update(try snap([pane("p1", title: "✳ Claude Code")]), now: t0)
        _ = d.update(try snap([pane("p1", title: "✶ Work")]), now: t0 + 1)
        _ = d.update(try snap([pane("p1", title: "✳ Work")]), now: t0 + 10)
        _ = d.update(try snap([]), now: t0 + 10.5)
        XCTAssertNil(d.nextDeadline)
        XCTAssertEqual(d.tick(now: t0 + 30), [])
    }
}
