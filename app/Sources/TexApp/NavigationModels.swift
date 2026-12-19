import AppKit
import Observation

// Pure, testable state for the navigation features (Navigation.swift wires them to the window).

/// ⌘ held alone for a moment shows the ⌘1…⌘9 badges. Timers live outside: `modifiersChanged`
/// hands back a token to fire `timerFired` with after `delay`; stale tokens are ignored.
struct CommandHoldTracker {
    enum Phase: Equatable {
        case idle
        case pending(Int)  // ⌘ is down, waiting for the delay
        case showing
        case suppressed    // ⌘ was combined with something; wait until all modifiers are up
    }

    static let delay: TimeInterval = 0.4
    private(set) var phase: Phase = .idle
    private var token = 0

    var isShowing: Bool { phase == .showing }

    /// `commandOnly`: ⌘ is the only modifier down. `anyModifier`: some modifier is down.
    /// Returns a timer token when a hold starts.
    mutating func modifiersChanged(commandOnly: Bool, anyModifier: Bool) -> Int? {
        if commandOnly {
            guard phase == .idle else { return nil }
            token += 1
            phase = .pending(token)
            return token
        }
        phase = anyModifier ? .suppressed : .idle
        return nil
    }

    /// Any key (⌘1, Esc, …) or a click ends the hold until ⌘ is released.
    mutating func interrupted() {
        if phase != .idle { phase = .suppressed }
    }

    /// The window lost key: we won't see ⌘ go up, so start over.
    mutating func reset() { phase = .idle }

    /// Returns true if the badges should appear now.
    mutating func timerFired(_ t: Int) -> Bool {
        guard phase == .pending(t) else { return false }
        phase = .showing
        return true
    }

    /// ⌘1…⌘8 pick the current session's tabs by sidebar position, ⌘9 the last one
    /// (`selectTabSlot`). The slot shown for the tab at `index` of `count`, or nil.
    static func slot(index: Int, count: Int) -> Int? {
        guard index >= 0, index < count else { return nil }
        if index < 8 { return index + 1 }
        return index == count - 1 ? 9 : nil
    }

    /// The tab index that slot `n` (1…9) selects among `count` tabs, or nil.
    static func index(slot n: Int, count: Int) -> Int? {
        guard count > 0, (1...9).contains(n) else { return nil }
        if n == 9 { return count - 1 }
        return n <= count ? n - 1 : nil
    }

    /// The current binding for the tab at `index` ("⌘1"), honouring user rebinding.
    static func badge(index: Int, count: Int) -> String? {
        guard let n = slot(index: index, count: count),
              let d = ShortcutStore.shared.combo("tab-\(n)")?.display, !d.isEmpty else { return nil }
        return d
    }
}

/// Browser-like Back/Forward over focused panes.
struct FocusHistory {
    static let cap = 100
    private(set) var back: [String] = []
    private(set) var forward: [String] = []
    private(set) var current: String?

    /// A pane got focus by any means other than Back/Forward.
    mutating func visit(_ id: String) {
        guard id != current else { return }
        if let c = current {
            back.append(c)
            if back.count > Self.cap { back.removeFirst(back.count - Self.cap) }
        }
        current = id
        forward.removeAll()
    }

    func canGoBack(isLive: (String) -> Bool) -> Bool { back.contains { $0 != current && isLive($0) } }
    func canGoForward(isLive: (String) -> Bool) -> Bool { forward.contains { $0 != current && isLive($0) } }

    /// Moves back to the newest live entry, dropping dead ones. Returns the pane to show.
    mutating func goBack(isLive: (String) -> Bool) -> String? {
        while let p = back.popLast() {
            guard p != current, isLive(p) else { continue }
            if let c = current { forward.append(c) }
            current = p
            return p
        }
        return nil
    }

    mutating func goForward(isLive: (String) -> Bool) -> String? {
        while let p = forward.popLast() {
            guard p != current, isLive(p) else { continue }
            if let c = current { back.append(c) }
            current = p
            return p
        }
        return nil
    }
}

/// Sessions the user marked unread (⌥⌘U). Persisted; showing the session clears the mark.
@Observable
final class UnreadStore {
    static let shared = UnreadStore(defaults: .standard)

    private(set) var ids: Set<String>
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    init(defaults: UserDefaults, key: String = "unreadSessions") {
        self.defaults = defaults
        self.key = key
        ids = Set(defaults.stringArray(forKey: key) ?? [])
    }

    func isUnread(_ session: String) -> Bool { ids.contains(session) }

    func toggle(_ session: String) {
        if ids.contains(session) { ids.remove(session) } else { ids.insert(session) }
        save()
    }

    func markRead(_ session: String) {
        guard ids.contains(session) else { return }
        ids.remove(session)
        save()
    }

    /// Drops marks for sessions that no longer exist.
    func prune(live: Set<String>) {
        let kept = ids.intersection(live)
        guard kept != ids else { return }
        ids = kept
        save()
    }

    private func save() { defaults.set(ids.sorted(), forKey: key) }
}

/// Rows of the activity sidebar: every pane, most recently active first.
enum ActivityOrder {
    struct Entry: Identifiable {
        var pane: Pane
        var session: Session
        var last: Date?
        var id: String { pane.id }
    }

    static func entries(_ sessions: [Session]) -> [Entry] {
        sessions.flatMap { s in
            s.panes.map { Entry(pane: $0, session: s, last: Fmt.date($0.lastActivity) ?? Fmt.date($0.createdAt)) }
        }
        .sorted { a, b in
            let x = a.last ?? .distantPast, y = b.last ?? .distantPast
            return x != y ? x > y : a.pane.id < b.pane.id
        }
    }

    /// "now", "42s", "2m", "3h", "1d".
    static func relative(_ d: Date?, now: Date) -> String {
        guard let d else { return "" }
        let t = now.timeIntervalSince(d)
        return t < 5 ? "now" : Fmt.coarse(t)
    }
}

/// The sidebar filter (⌥⌘F): every whitespace-separated token must appear, case- and
/// accent-insensitively, in the session name plus the pane's title, cwd and command.
enum SidebarFilter {
    static func matches(_ query: String, _ text: String) -> Bool {
        let tokens = query.split(whereSeparator: \.isWhitespace)
        return tokens.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    static func text(_ p: Pane, in s: Session) -> String {
        [s.name, p.name ?? "", p.title, p.titleParts.name, Fmt.tildePath(p.cwd), p.command.joined(separator: " ")]
            .joined(separator: " ")
    }

    /// Sessions with the panes to show. An empty query keeps everything.
    static func apply(_ query: String, to sessions: [Session]) -> [(session: Session, panes: [Pane])] {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return sessions.map { ($0, $0.panes) } }
        return sessions.compactMap { s in
            let panes = s.panes.filter { matches(q, text($0, in: s)) }
            return panes.isEmpty && !matches(q, s.name) ? nil : (s, panes)
        }
    }
}

enum PaletteMode { case all, panes }

/// Per-window navigation state, looked up by the window's `WindowState` (extensions of
/// MainWindowController can't add stored properties). Removed when the window closes.
@Observable
final class NavState {
    var paletteMode: PaletteMode = .all
    @ObservationIgnored var paletteModeRequested = false
    var filterText = ""
    var filterVisible = false
    var filterFocusToken = 0

    @ObservationIgnored var hold = CommandHoldTracker()
    @ObservationIgnored var history = FocusHistory()
    @ObservationIgnored var navigating = false
    @ObservationIgnored var lastSessionID: String?
    @ObservationIgnored var monitors: [Any] = []
    @ObservationIgnored var observers: [NSObjectProtocol] = []
    @ObservationIgnored var activityHost: NSView?
    @ObservationIgnored var holdOverlay: NSView?
    /// Ends filtering: clears the field and gives focus back to the terminal.
    @ObservationIgnored var endFilter: () -> Void = {}

    private static var table: [ObjectIdentifier: NavState] = [:]

    static func of(_ ui: WindowState) -> NavState {
        if let n = table[ObjectIdentifier(ui)] { return n }
        let n = NavState()
        table[ObjectIdentifier(ui)] = n
        return n
    }

    static func remove(_ ui: WindowState) { table[ObjectIdentifier(ui)] = nil }
}
