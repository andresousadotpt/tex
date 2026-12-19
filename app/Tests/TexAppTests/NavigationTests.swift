import XCTest
@testable import TexApp

final class NavigationTests: XCTestCase {
    // MARK: fixtures (synthetic data only)

    private func pane(_ id: String, session: String, title: String = "zsh", cwd: String = "/tmp/x",
                      status: String = "running", exit: Int? = nil, last: String? = nil) -> [String: Any] {
        var p: [String: Any] = ["id": id, "session_id": session, "title": title, "cwd": cwd,
                                "command": ["/bin/zsh"], "status": status, "bell_count": 0,
                                "created_at": "2026-01-01T00:00:00Z"]
        if let exit { p["exit_code"] = exit }
        if let last { p["last_activity"] = last }
        return p
    }

    private func sessions(_ raw: [[String: Any]]) throws -> [Session] {
        let data = try JSONSerialization.data(withJSONObject: ["type": "sessions", "sessions": raw])
        return try JSONDecoder().decode(SessionsMsg.self, from: data).sessions
    }

    private func sample() throws -> [Session] {
        try sessions([
            ["id": "s1", "name": "tex", "clients": 1, "panes": [
                pane("p1", session: "s1", title: "zsh ~/repos/tex", last: "2026-01-01T00:05:00Z"),
                pane("p2", session: "s1", title: "go test ./...", status: "exited", exit: 0, last: "2026-01-01T00:09:00Z"),
            ]],
            ["id": "s2", "name": "webapp", "clients": 0, "panes": [
                pane("p3", session: "s2", title: "pnpm dev", last: "2026-01-01T00:07:00Z"),
                pane("p4", session: "s2", title: "psql webapp", status: "exited", exit: 1),
            ]],
            ["id": "s3", "name": "Café", "clients": 0, "panes": []],
        ])
    }

    // MARK: ⌘-hold

    func testCommandHoldShowsAfterTimer() {
        var h = CommandHoldTracker()
        let t = h.modifiersChanged(commandOnly: true, anyModifier: true)
        XCTAssertNotNil(t)
        XCTAssertFalse(h.isShowing)
        XCTAssertTrue(h.timerFired(t!))
        XCTAssertTrue(h.isShowing)
        // Holding longer doesn't restart.
        XCTAssertNil(h.modifiersChanged(commandOnly: true, anyModifier: true))
        // Release hides.
        XCTAssertNil(h.modifiersChanged(commandOnly: false, anyModifier: false))
        XCTAssertFalse(h.isShowing)
        XCTAssertEqual(h.phase, .idle)
    }

    func testCommandHoldReleasedEarlyIgnoresStaleTimer() {
        var h = CommandHoldTracker()
        let t1 = h.modifiersChanged(commandOnly: true, anyModifier: true)!
        _ = h.modifiersChanged(commandOnly: false, anyModifier: false)
        let t2 = h.modifiersChanged(commandOnly: true, anyModifier: true)!
        XCTAssertFalse(h.timerFired(t1), "a timer from an earlier press must not show badges")
        XCTAssertTrue(h.timerFired(t2))
    }

    func testCommandHoldKeyOrOtherModifierSuppressesUntilRelease() {
        var h = CommandHoldTracker()
        let t = h.modifiersChanged(commandOnly: true, anyModifier: true)!
        h.interrupted() // ⌘1
        XCTAssertFalse(h.timerFired(t))
        XCTAssertEqual(h.phase, .suppressed)
        // Still holding ⌘: no new hold.
        XCTAssertNil(h.modifiersChanged(commandOnly: true, anyModifier: true))
        _ = h.modifiersChanged(commandOnly: false, anyModifier: false)
        XCTAssertEqual(h.phase, .idle)

        // ⌘ then ⇧ while showing hides; dropping ⇧ (⌘ still down) doesn't bring it back.
        let t3 = h.modifiersChanged(commandOnly: true, anyModifier: true)!
        XCTAssertTrue(h.timerFired(t3))
        _ = h.modifiersChanged(commandOnly: false, anyModifier: true)
        XCTAssertFalse(h.isShowing)
        XCTAssertNil(h.modifiersChanged(commandOnly: true, anyModifier: true))
        XCTAssertFalse(h.isShowing)
    }

    func testCommandHoldResetOnResignKey() {
        var h = CommandHoldTracker()
        let t = h.modifiersChanged(commandOnly: true, anyModifier: true)!
        XCTAssertTrue(h.timerFired(t))
        h.reset()
        XCTAssertFalse(h.isShowing)
        XCTAssertNotNil(h.modifiersChanged(commandOnly: true, anyModifier: true))
    }

    func testPlainKeysDoNotSuppressFutureHolds() {
        var h = CommandHoldTracker()
        h.interrupted()
        XCTAssertEqual(h.phase, .idle)
        XCTAssertNotNil(h.modifiersChanged(commandOnly: true, anyModifier: true))
    }

    func testTabSlots() {
        XCTAssertEqual(CommandHoldTracker.slot(index: 0, count: 3), 1)
        XCTAssertEqual(CommandHoldTracker.slot(index: 2, count: 3), 3, "the last of few keeps its ⌘n")
        XCTAssertEqual(CommandHoldTracker.slot(index: 7, count: 12), 8)
        XCTAssertNil(CommandHoldTracker.slot(index: 8, count: 12))
        XCTAssertEqual(CommandHoldTracker.slot(index: 11, count: 12), 9)
        XCTAssertEqual(CommandHoldTracker.slot(index: 8, count: 9), 9)
        XCTAssertNil(CommandHoldTracker.slot(index: 3, count: 3))
        XCTAssertEqual(CommandHoldTracker.badge(index: 0, count: 2),
                       ShortcutStore.shared.combo("tab-1")?.display)
        // ⌘n selects the tab its badge is on.
        XCTAssertEqual(CommandHoldTracker.index(slot: 1, count: 3), 0)
        XCTAssertEqual(CommandHoldTracker.index(slot: 3, count: 3), 2)
        XCTAssertNil(CommandHoldTracker.index(slot: 4, count: 3))
        XCTAssertEqual(CommandHoldTracker.index(slot: 9, count: 3), 2, "⌘9 is the last tab")
        XCTAssertEqual(CommandHoldTracker.index(slot: 9, count: 12), 11)
        XCTAssertNil(CommandHoldTracker.index(slot: 1, count: 0))
        for count in 1...12 {
            for i in 0..<count {
                if let n = CommandHoldTracker.slot(index: i, count: count) {
                    XCTAssertEqual(CommandHoldTracker.index(slot: n, count: count), i)
                }
            }
        }
    }

    // MARK: focus history

    func testFocusHistoryBackForward() {
        var h = FocusHistory()
        let live: (String) -> Bool = { _ in true }
        ["a", "b", "b", "c"].forEach { h.visit($0) }
        XCTAssertEqual(h.back, ["a", "b"], "consecutive duplicates collapse")
        XCTAssertEqual(h.goBack(isLive: live), "b")
        XCTAssertEqual(h.goBack(isLive: live), "a")
        XCTAssertNil(h.goBack(isLive: live))
        XCTAssertEqual(h.current, "a")
        XCTAssertEqual(h.goForward(isLive: live), "b")
        XCTAssertTrue(h.canGoForward(isLive: live))
        h.visit("d")
        XCTAssertFalse(h.canGoForward(isLive: live), "a new visit clears forward")
        XCTAssertEqual(h.goBack(isLive: live), "b")
    }

    func testFocusHistorySkipsDeadPanes() {
        var h = FocusHistory()
        ["a", "b", "c", "d"].forEach { h.visit($0) }
        let live: (String) -> Bool = { $0 != "c" && $0 != "b" }
        XCTAssertTrue(h.canGoBack(isLive: live))
        XCTAssertEqual(h.goBack(isLive: live), "a")
        XCTAssertFalse(h.canGoBack(isLive: live))
        XCTAssertEqual(h.goForward(isLive: live), "d")
    }

    func testFocusHistoryCap() {
        var h = FocusHistory()
        (0..<250).forEach { h.visit("p\($0)") }
        XCTAssertEqual(h.back.count, FocusHistory.cap)
        XCTAssertEqual(h.back.first, "p149")
    }

    // MARK: unread

    func testUnreadStorePersists() {
        let suite = "tex.nav.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let u = UnreadStore(defaults: d)
        XCTAssertFalse(u.isUnread("s1"))
        u.toggle("s1"); u.toggle("s2")
        XCTAssertTrue(u.isUnread("s1"))
        XCTAssertTrue(UnreadStore(defaults: d).isUnread("s2"), "marks survive a relaunch")
        u.toggle("s1")
        XCTAssertFalse(u.isUnread("s1"))
        u.markRead("s2")
        XCTAssertFalse(u.isUnread("s2"))
        u.toggle("s3"); u.toggle("gone")
        u.prune(live: ["s3"])
        XCTAssertEqual(UnreadStore(defaults: d).ids, ["s3"])
    }

    // MARK: activity

    func testActivityOrdering() throws {
        let e = ActivityOrder.entries(try sample())
        XCTAssertEqual(e.map(\.pane.id), ["p2", "p3", "p1", "p4"], "newest activity first; created_at as fallback")
        XCTAssertEqual(e.first?.session.name, "tex")
        let now = Fmt.date("2026-01-01T00:11:00Z")!
        XCTAssertEqual(ActivityOrder.relative(e[0].last, now: now), "2m")
        XCTAssertEqual(ActivityOrder.relative(now, now: now), "now")
        XCTAssertEqual(ActivityOrder.relative(nil, now: now), "")
    }

    // MARK: palette pane mode

    func testPalettePaneModeOnlyPanes() throws {
        let ss = try sample()
        let all = PalettePaneIDs(PaletteModel.paneItems(ss, query: ""))
        XCTAssertEqual(all, ["p1", "p2", "p3", "p4"], "tree order without a query")
        let web = PalettePaneIDs(PaletteModel.paneItems(ss, query: "psql"))
        XCTAssertEqual(web, ["p4"])
        let bySession = PalettePaneIDs(PaletteModel.paneItems(ss, query: "webapp"))
        XCTAssertEqual(Set(bySession), ["p3", "p4"], "the session name matches too")
        XCTAssertTrue(PaletteModel.paneItems(ss, query: "zzzz").isEmpty)

        let pm = PaletteModel()
        let model = AppModel()
        model.sessions = ss
        let ui = WindowState()
        defer { NavState.remove(ui) }
        let full = pm.items(model: model, ui: ui)
        XCTAssertTrue(full.contains { if case .session = $0 { return true }; return false })
        NavState.of(ui).paletteMode = .panes
        let panes = pm.items(model: model, ui: ui)
        XCTAssertEqual(panes.count, 4)
        XCTAssertTrue(panes.allSatisfy { if case .pane = $0 { return true }; return false })
    }

    func testPalettePaneModeGroupsBySession() throws {
        // "e" matches everything; results must stay grouped by session so sections are contiguous.
        let items = PaletteModel.paneItems(try sample(), query: "e")
        var seen: [String] = []
        for case .pane(_, let s) in items where seen.last != s.id {
            XCTAssertFalse(seen.contains(s.id), "session \(s.id) split into two groups")
            seen.append(s.id)
        }
    }

    private func PalettePaneIDs(_ items: [PaletteItem]) -> [String] {
        items.compactMap { if case .pane(let p, _) = $0 { return p.id } else { return nil } }
    }

    // MARK: sidebar filter

    func testFilterMatching() throws {
        XCTAssertTrue(SidebarFilter.matches("", "anything"))
        XCTAssertTrue(SidebarFilter.matches("WEB psql", "webapp psql webapp"))
        XCTAssertFalse(SidebarFilter.matches("web redis", "webapp psql"))
        XCTAssertTrue(SidebarFilter.matches("cafe", "Café"))

        let ss = try sample()
        XCTAssertEqual(SidebarFilter.apply("", to: ss).count, 3)
        let r = SidebarFilter.apply("psql", to: ss)
        XCTAssertEqual(r.map(\.session.id), ["s2"])
        XCTAssertEqual(r.first?.panes.map(\.id), ["p4"])
        let bySession = SidebarFilter.apply("tex", to: ss)
        XCTAssertEqual(bySession.first?.panes.count, 2, "a session-name match keeps all its panes")
        let empty = SidebarFilter.apply("café", to: ss)
        XCTAssertEqual(empty.map(\.session.id), ["s3"], "a matching session without panes still shows")
        XCTAssertTrue(SidebarFilter.apply("nomatch", to: ss).isEmpty)
        XCTAssertEqual(SidebarFilter.apply("x go", to: ss).first?.panes.map(\.id), ["p2"], "cwd and title both count")
    }

    // MARK: sidebar activity dot

    func testActivityDotIgnoresOutputFromWhilePaneWasOnScreen() throws {
        let model = AppModel()
        model.sessions = try sessions([["id": "s1", "name": "x", "clients": 1, "panes": [
            pane("p1", session: "s1", last: "2026-01-01T00:00:05Z"),
        ]]])
        let p = try XCTUnwrap(model.pane("p1"))
        model.now = try XCTUnwrap(Fmt.date("2026-01-01T00:00:08Z"))
        XCTAssertTrue(model.recentlyActive(p), "output 3 s ago from a pane never shown")

        model.setOnScreen(["p1"])
        XCTAssertFalse(model.recentlyActive(p), "on screen: no dot")
        model.setOnScreen([])
        XCTAssertNotNil(model.leftScreen["p1"])

        // Redraw on switching: output just before or right after the pane left the screen.
        model.leftScreen["p1"] = try XCTUnwrap(Fmt.date("2026-01-01T00:00:04.5Z"))
        XCTAssertFalse(model.recentlyActive(p), "redraw within the grace period")
        // Real output well after the pane left.
        model.leftScreen["p1"] = try XCTUnwrap(Fmt.date("2026-01-01T00:00:02Z"))
        XCTAssertTrue(model.recentlyActive(p))
        model.now = try XCTUnwrap(Fmt.date("2026-01-01T00:00:20Z"))
        XCTAssertFalse(model.recentlyActive(p), "older than 10 s")
    }
}
