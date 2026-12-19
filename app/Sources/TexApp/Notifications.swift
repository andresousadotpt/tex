import AppKit
import Observation
import UserNotifications

// Settings › Notifications ("Program Activity", after Rex): system notifications, Dock badge
// and sound for what happens in panes while Tex is in the background.
//
// Every signal comes from the `sessions` snapshots the daemon pushes to subscribers (bell
// count, status/exit code, title), so all panes are covered, not just the attached ones.
// Notifications carry only the pane's label and the session name, never pane contents.

/// The kinds of pane activity Tex can tell apart.
enum ActivityEvent: String, CaseIterable, Identifiable {
    /// A command or coding agent finished (title went back to the shell, an agent went idle,
    /// or the pane's process exited with 0).
    case done
    /// A coding agent asks for input (an agent's title shows its "needs you" state).
    case attention
    /// The pane's process exited with a non-zero code.
    case error
    /// The program rang the bell (BEL).
    case bell

    var id: String { rawValue }

    var title: String {
        switch self {
        case .done: return "Done"
        case .attention: return "Needs attention"
        case .error: return "Error"
        case .bell: return "Bell"
        }
    }

    var detail: String {
        switch self {
        case .done: return "A command or agent finishes."
        case .attention: return "An agent is waiting for your input."
        case .error: return "A pane's program exits with an error."
        case .bell: return "A program rings the terminal bell."
        }
    }
}

// MARK: - preferences

struct NotificationPrefs: Equatable {
    var showActivityInSidebar = true
    var systemNotifications = false
    var badgeDock = true
    var playSound = false
    var events: Set<ActivityEvent> = Set(ActivityEvent.allCases)

    enum Key {
        static let showActivity = "notifications.showActivityInSidebar"
        static let system = "notifications.system"
        static let badge = "notifications.badgeDock"
        static let sound = "notifications.playSound"
        static let off = "notifications.disabledEvents"
    }

    init() {}

    init(defaults d: UserDefaults) {
        showActivityInSidebar = d.object(forKey: Key.showActivity) as? Bool ?? true
        systemNotifications = d.object(forKey: Key.system) as? Bool ?? false
        badgeDock = d.object(forKey: Key.badge) as? Bool ?? true
        playSound = d.object(forKey: Key.sound) as? Bool ?? false
        let off = Set((d.stringArray(forKey: Key.off) ?? []).compactMap(ActivityEvent.init(rawValue:)))
        events = Set(ActivityEvent.allCases).subtracting(off)
    }

    func save(to d: UserDefaults) {
        d.set(showActivityInSidebar, forKey: Key.showActivity)
        d.set(systemNotifications, forKey: Key.system)
        d.set(badgeDock, forKey: Key.badge)
        d.set(playSound, forKey: Key.sound)
        d.set(ActivityEvent.allCases.filter { !events.contains($0) }.map(\.rawValue), forKey: Key.off)
    }
}

@Observable
final class NotificationSettings {
    static let shared = NotificationSettings(defaults: .standard)
    static let changed = Notification.Name("TexNotificationSettingsChanged")

    var prefs: NotificationPrefs {
        didSet {
            guard prefs != oldValue else { return }
            prefs.save(to: defaults)
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        prefs = NotificationPrefs(defaults: defaults)
    }
}

// MARK: - decision (pure)

struct ActivityDelivery: Equatable {
    var post = false
    var sound = false
    var badge = false
    static let none = ActivityDelivery()
}

enum ActivityPolicy {
    /// What to do with `event`. Only while Tex is in the background, and only for enabled
    /// events. `canPost`: running from Tex.app, authorized, not a test/demo run.
    static func decide(_ event: ActivityEvent, prefs: NotificationPrefs, appActive: Bool, canPost: Bool) -> ActivityDelivery {
        guard !appActive, prefs.events.contains(event) else { return .none }
        return ActivityDelivery(post: prefs.systemNotifications && canPost,
                                sound: prefs.playSound,
                                badge: prefs.badgeDock)
    }

    /// The Dock badge: panes waiting for the user, or nil for no badge.
    static func badgeLabel(count: Int, prefs: NotificationPrefs) -> String? {
        guard prefs.badgeDock, count > 0 else { return nil }
        return count > 99 ? "99+" : "\(count)"
    }

    /// Body text of a notification. No pane contents.
    static func body(_ event: ActivityEvent, exitCode: Int?) -> String {
        switch event {
        case .done: return "Finished"
        case .attention: return "Needs your attention"
        case .error: return "Exited with code \(exitCode ?? 1)"
        case .bell: return "Bell"
        }
    }

    /// Notifications only work from a real Tex.app bundle; UNUserNotificationCenter
    /// crashes in a bare executable or a test bundle. Never in `TEX_UI_DEMO` runs.
    static func notificationsAvailable(bundleURL: URL = Bundle.main.bundleURL,
                                       bundleID: String? = Bundle.main.bundleIdentifier,
                                       env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        bundleURL.pathExtension == "app" && bundleID != nil
            && env["TEX_UI_DEMO"] == nil && env["XCTestConfigurationFilePath"] == nil
    }
}

// MARK: - agent state from the title (heuristic)

enum AgentActivity: Equatable {
    case working, idle, needsInput

    /// Claude Code: "✳ …" idle, the other spinner glyphs (and "◐◓◑◒") while working ("✳" is also a
    /// spinner frame, so idle only counts once it holds for `ActivityDetector.settle`).
    /// Gemini CLI: "◇ Ready", "✦ Working…", "✋ Action required".
    static func of(title: String, agent: Agent?) -> AgentActivity? {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard let agent, let first = t.first, t.dropFirst().first == " " else { return nil }
        switch agent {
        case .claude:
            if first == "✳" { return .idle }
            return "✢✶✻✽·*◐◓◑◒".contains(first) ? .working : nil
        case .gemini:
            switch first {
            case "◇": return .idle
            case "✦": return .working
            case "✋": return .needsInput
            default: return nil
            }
        default:
            return nil
        }
    }
}

// MARK: - detection (pure)

/// Turns successive session snapshots into activity events.
struct ActivityDetector {
    struct Detected: Equatable {
        var paneID: String
        var event: ActivityEvent
        var label: String
        var session: String
        var exitCode: Int?
    }

    /// How long an agent must stay idle before it counts as done.
    static let settle: TimeInterval = 2
    /// A foreground command shorter than this doesn't count as "done".
    static let minBusy: TimeInterval = 3

    private struct Snap {
        var running: Bool
        var bells: Int
        var busy: Bool
        var agent: AgentActivity?
    }

    private var snaps: [String: Snap] = [:]
    private var busySince: [String: Date] = [:]
    private var workingSince: [String: Date] = [:]
    /// Agent panes that went idle; done once idle holds until the deadline.
    private(set) var pendingIdle: [String: Date] = [:]
    private var info: [String: (label: String, session: String)] = [:]
    private var primed = false

    var nextDeadline: Date? { pendingIdle.values.min() }

    /// Feeds a new snapshot. The first one only records state (no events at launch).
    mutating func update(_ sessions: [Session], now: Date) -> [Detected] {
        var out: [Detected] = []
        var seen = Set<String>()
        for s in sessions {
            for p in s.panes {
                seen.insert(p.id)
                let label = p.agentLabel
                info[p.id] = (label, s.name)
                let agent = p.agent
                let cur = Snap(running: p.isRunning, bells: p.bellCount, busy: p.runsNonShell,
                               agent: AgentActivity.of(title: p.title, agent: agent))
                defer { snaps[p.id] = cur }
                func emit(_ e: ActivityEvent) {
                    out.append(Detected(paneID: p.id, event: e, label: label, session: s.name, exitCode: p.exitCode))
                }
                guard primed, let prev = snaps[p.id] else {
                    if cur.busy { busySince[p.id] = now }
                    if cur.agent == .working { workingSince[p.id] = now }
                    continue
                }
                if cur.bells > prev.bells { emit(.bell) }
                if prev.running && !cur.running {
                    pendingIdle[p.id] = nil
                    emit((p.exitCode ?? 0) != 0 ? .error : .done)
                    continue
                }
                guard cur.running else { continue }
                // Foreground command → back to the shell.
                if cur.busy && !prev.busy { busySince[p.id] = now }
                if prev.busy && !cur.busy {
                    let start = busySince.removeValue(forKey: p.id)
                    let wasWaiting = pendingIdle.removeValue(forKey: p.id) != nil || prev.agent == .idle
                    // An agent that already reported done/idle and is then quit isn't news.
                    if !wasWaiting, let start, now.timeIntervalSince(start) >= Self.minBusy { emit(.done) }
                    workingSince[p.id] = nil
                    continue
                }
                // Agent state from its title.
                switch cur.agent {
                case .working:
                    pendingIdle[p.id] = nil
                    if prev.agent != .working { workingSince[p.id] = workingSince[p.id] ?? now }
                case .needsInput:
                    pendingIdle[p.id] = nil
                    if prev.agent != .needsInput { emit(.attention) }
                case .idle:
                    if prev.agent == .working || (prev.agent == .idle && pendingIdle[p.id] != nil) {
                        if pendingIdle[p.id] == nil { pendingIdle[p.id] = now.addingTimeInterval(Self.settle) }
                    }
                case nil:
                    pendingIdle[p.id] = nil
                }
            }
        }
        for id in snaps.keys where !seen.contains(id) { forget(id) }
        primed = true
        return out
    }

    /// Agents whose idle state held until now are done.
    mutating func tick(now: Date) -> [Detected] {
        var out: [Detected] = []
        for (id, deadline) in pendingIdle where deadline <= now {
            pendingIdle[id] = nil
            let start = workingSince.removeValue(forKey: id)
            guard snaps[id]?.agent == .idle, let i = info[id] else { continue }
            if let start, deadline.addingTimeInterval(-Self.settle).timeIntervalSince(start) < Self.minBusy { continue }
            out.append(Detected(paneID: id, event: .done, label: i.label, session: i.session, exitCode: nil))
        }
        return out.sorted { $0.paneID < $1.paneID }
    }

    private mutating func forget(_ id: String) {
        snaps[id] = nil; busySince[id] = nil; workingSince[id] = nil; pendingIdle[id] = nil; info[id] = nil
    }
}

// MARK: - runtime

/// Watches the model and delivers notifications, sound and the Dock badge.
final class ActivityNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ActivityNotifier()

    /// Shows a pane (set by the app delegate): activates Tex and focuses it.
    var reveal: ((String) -> Void)?

    private let model = AppModel.shared
    private var detector = ActivityDetector()
    /// Panes with an event since Tex was last active.
    private var attention = Set<String>()
    private var timer: Timer?
    private var started = false

    var available: Bool { ActivityPolicy.notificationsAvailable() }
    private var settings: NotificationPrefs { NotificationSettings.shared.prefs }

    func start() {
        guard !started else { return }
        started = true
        if available {
            UNUserNotificationCenter.current().delegate = self
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: AppModel.sessionsChanged, object: nil, queue: .main) { [weak self] _ in self?.sessionsChanged() }
        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.attention.removeAll()
            self?.updateBadge()
        }
        nc.addObserver(forName: NotificationSettings.changed, object: nil, queue: .main) { [weak self] _ in self?.updateBadge() }
        observeSeenBells()
        sessionsChanged()
    }

    // MARK: authorization

    enum Authorization { case unavailable, notDetermined, denied, allowed }

    func authorization(_ done: @escaping (Authorization) -> Void) {
        guard available else { done(.unavailable); return }
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let a: Authorization
            switch s.authorizationStatus {
            case .notDetermined: a = .notDetermined
            case .denied: a = .denied
            default: a = .allowed
            }
            DispatchQueue.main.async { done(a) }
        }
    }

    /// Asked only when the user turns notifications on, never at launch.
    func requestAuthorization(_ done: @escaping (Bool) -> Void) {
        guard available else { done(false); return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            DispatchQueue.main.async { done(ok) }
        }
    }

    // MARK: events

    private func sessionsChanged() {
        let found = detector.update(model.sessions, now: Date())
        attention.formIntersection(Set(model.allPanes.map(\.id)))
        deliver(found)
        scheduleTick()
        updateBadge()
    }

    private func scheduleTick() {
        timer?.invalidate()
        guard let d = detector.nextDeadline else { timer = nil; return }
        timer = Timer.scheduledTimer(withTimeInterval: max(0.05, d.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            guard let self else { return }
            self.deliver(self.detector.tick(now: Date()))
            self.scheduleTick()
            self.updateBadge()
        }
    }

    private func deliver(_ found: [ActivityDetector.Detected]) {
        guard !found.isEmpty else { return }
        let prefs = settings
        let active = NSApp.isActive
        var sound = false
        for d in found {
            let r = ActivityPolicy.decide(d.event, prefs: prefs, appActive: active, canPost: available)
            if r.badge { attention.insert(d.paneID) }
            if r.post { post(d, sound: r.sound) } else if r.sound { sound = true }
        }
        if sound { if let s = NSSound(named: "Glass") { s.play() } else { NSSound.beep() } }
    }

    private func post(_ d: ActivityDetector.Detected, sound: Bool) {
        guard available else { return }
        let c = UNMutableNotificationContent()
        c.title = d.label
        c.subtitle = d.session
        c.body = ActivityPolicy.body(d.event, exitCode: d.exitCode)
        c.userInfo = ["pane_id": d.paneID]
        c.threadIdentifier = d.paneID
        if sound { c.sound = .default }
        // One notification per pane: a newer event replaces the older one.
        let req = UNNotificationRequest(identifier: "pane-\(d.paneID)", content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: Dock badge

    /// Unseen bells change when a pane is focused; re-arm observation each time.
    private func observeSeenBells() {
        withObservationTracking { _ = model.seenBells } onChange: {
            DispatchQueue.main.async { ActivityNotifier.shared.seenBellsChanged() }
        }
    }

    private func seenBellsChanged() {
        updateBadge()
        observeSeenBells()
    }

    private func updateBadge() {
        let prefs = settings
        var waiting = attention
        if prefs.events.contains(.bell) {
            for p in model.allPanes where model.unseenBells(p) > 0 { waiting.insert(p.id) }
        }
        let label = ActivityPolicy.badgeLabel(count: waiting.count, prefs: prefs)
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }

    // MARK: UNUserNotificationCenterDelegate

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["pane_id"] as? String
        DispatchQueue.main.async { [weak self] in
            if let id { self?.reveal?(id) }
            done()
        }
    }

    /// Tex is active: the sidebar already shows it, so no banner.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([])
    }
}
