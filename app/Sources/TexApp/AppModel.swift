import AppKit
import Observation

enum ConnState: Equatable {
    case connecting      // first attempt (may be spawning the daemon)
    case connected
    case reconnecting    // lost the daemon, retrying
}

/// Anything that displays a pane's screen.
protocol ScreenConsumer: AnyObject {
    var attachSize: (cols: Int, rows: Int) { get }
    func screenUpdated(dirty: IndexSet?)
}

/// Single source of truth: the daemon connection, the session list and per-pane screens.
@Observable
final class AppModel {
    static let shared = AppModel()

    static let sessionsChanged = Notification.Name("TexSessionsChanged")
    static let connectionChanged = Notification.Name("TexConnectionChanged")
    static let statusChanged = Notification.Name("TexStatusChanged")

    var state: ConnState = .connecting
    var sessions: [Session] = []
    var status: DaemonStatus?
    var hello: HelloOK?
    /// True once the first session list arrived on any connection.
    var loaded = false
    var lastError: String?
    /// The daemon isn't running and there's no binary to start it with.
    var daemonMissing = false
    /// The user stopped texd from the app; don't respawn it until they ask.
    var userStopped = false
    /// Bell counts the user has already seen (focused the pane), so the pill shows only new bells.
    var seenBells: [String: Int] = [:]
    /// Refreshed every few seconds so relative times in the UI tick.
    var now = Date()
    /// When each pane last left the screen. Output before then (plus a grace period) was seen,
    /// or was the redraw a program does when the pane is shown and resized, so it isn't activity.
    var leftScreen: [String: Date] = [:]
    @ObservationIgnored private var onScreen: Set<String> = []

    @ObservationIgnored private var conn: FrameConnection?
    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private var pending: [Int: (Envelope, Data) -> Void] = [:]
    @ObservationIgnored private(set) var buffers: [String: TerminalBuffer] = [:]
    @ObservationIgnored private var styleCache: [Int: ResolvedStyle] = [:]
    @ObservationIgnored private var consumers: [String: [WeakConsumer]] = [:]
    @ObservationIgnored private var attachedOnConn: Set<String> = []
    @ObservationIgnored private var lastSize: [String: (Int, Int)] = [:]
    @ObservationIgnored private var connecting = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let decoder = JSONDecoder()

    private struct WeakConsumer { weak var c: ScreenConsumer? }

    // MARK: connection lifecycle

    func start() {
        connect()
        NotificationCenter.default.addObserver(forName: Appearance.changed, object: nil, queue: .main) { [weak self] _ in
            if self?.state == .connected { self?.sendTheme() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.now = Date()
            if self.state == .connected { self.request(Req.status()) { [weak self] env, data in
                self?.handleStatus(env, data) } }
        }
    }

    private func connect() {
        guard !connecting else { return }
        connecting = true
        let path = texSocketPath()
        let maySpawn = !userStopped
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var fd: Int32 = -1
            var err: String?
            var missing = false
            do { fd = try unixConnect(path) } catch { err = error.localizedDescription }
            if fd < 0 && maySpawn {
                switch DaemonLauncher.spawn() {
                case .started:
                    // Poll every 50 ms for up to 5 s.
                    for _ in 0..<100 {
                        if let f = try? unixConnect(path) { fd = f; break }
                        usleep(50_000)
                    }
                    if fd < 0 { err = "Started texd, but it never accepted connections on \(path)." }
                case .refused(let why):
                    missing = true
                    err = "Can’t start texd: \(why). Set $TEX_BIN or install Tex.app with Contents/Helpers/tex."
                case .exhausted:
                    missing = true
                    err = "texd isn’t running and Tex already tried to start it. Check the texd log, then relaunch Tex."
                case .notNow:
                    break
                case .failed(let why):
                    err = "Can’t start texd: \(why)"
                }
            }
            let finalFD = fd, finalErr = err, finalMissing = missing
            DispatchQueue.main.async {
                guard let self else { if finalFD >= 0 { close(finalFD) }; return }
                self.connecting = false
                if finalFD >= 0 {
                    self.daemonMissing = false
                    self.userStopped = false
                    self.didConnect(fd: finalFD)
                } else {
                    if finalMissing { self.daemonMissing = true }
                    if let finalErr { self.lastError = finalErr }
                    // Only plain connect() polling repeats; spawning is capped by SpawnBudget.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.connect() }
                }
            }
        }
    }

    private func didConnect(fd: Int32) {
        let c = FrameConnection(fd: fd)
        conn = c
        pending.removeAll()
        styleCache.removeAll()
        attachedOnConn.removeAll()
        c.onFrame = { [weak self] data in self?.handleFrame(data) }
        c.onClose = { [weak self, weak c] in
            guard let self, let c, self.conn === c else { return }
            self.conn = nil
            // The next daemon may be a different build; don't keep showing this one's version.
            self.hello = nil
            self.status = nil
            NotificationCenter.default.post(name: AppModel.statusChanged, object: nil)
            self.setState(.reconnecting)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.connect() }
        }
        c.start()
        request(Req.hello()) { [weak self] env, data in
            guard let self else { return }
            if env.type == "error" {
                self.lastError = env.message
                return
            }
            self.hello = try? self.decoder.decode(HelloOK.self, from: data)
            self.setState(.connected)
            self.sendTheme()
            self.request(Req.subscribe())
            self.request(Req.list()) { [weak self] env, data in
                self?.handleSessions(env, data)
                self?.reattachAll()
            }
            self.request(Req.status()) { [weak self] env, data in self?.handleStatus(env, data) }
        }
    }

    /// Gives the daemon the chosen theme's terminal colours. A daemon older than
    /// `set_theme` answers with an error, which is ignored (it keeps its default theme).
    func sendTheme() {
        request(Req.setTheme(Appearance.shared.active.protocolColors)) { _, _ in }
    }

    private func setState(_ s: ConnState) {
        guard state != s else { return }
        state = s
        NotificationCenter.default.post(name: AppModel.connectionChanged, object: nil)
    }

    // MARK: requests

    @discardableResult
    func request(_ obj: [String: Any], reply: ((Envelope, Data) -> Void)? = nil) -> Int {
        let id = nextID
        nextID += 1
        var o = obj
        o["id"] = id
        if let reply { pending[id] = reply }
        conn?.send(o)
        return id
    }

    /// Fire-and-forget messages (input, key, paste, scroll) carry no id.
    func send(_ obj: [String: Any]) { conn?.send(obj) }

    var isConnected: Bool { state == .connected && conn != nil }

    // MARK: inbound

    private func handleFrame(_ data: Data) {
        guard let env = try? decoder.decode(Envelope.self, from: data) else { return }
        if let re = env.re, let cb = pending.removeValue(forKey: re) {
            cb(env, data)
            // `list` replies are also full session snapshots handled in the callback.
            return
        }
        if env.type == "error" { NSLog("texd error: \(env.message ?? "?")"); return }
        switch env.type {
        case "screen":
            if let ev = try? decoder.decode(ScreenEvent.self, from: data) { applyScreen(ev) }
        case "sessions":
            handleSessions(env, data)
        case "title":
            if let m = try? decoder.decode(PaneTitleMsg.self, from: data) { mutatePane(m.paneID) { $0.title = m.title } }
        case "cwd":
            if let m = try? decoder.decode(PaneCwdMsg.self, from: data) { mutatePane(m.paneID) { $0.cwd = m.cwd } }
        case "bell":
            if let m = try? decoder.decode(PaneBellMsg.self, from: data) {
                mutatePane(m.paneID) { $0.bellCount = m.bellCount ?? ($0.bellCount + 1) }
                NotificationCenter.default.post(name: AppModel.bellRang, object: m.paneID)
            }
        case "pane_exited":
            if let m = try? decoder.decode(PaneExitedMsg.self, from: data) {
                mutatePane(m.paneID) { $0.status = "exited"; $0.exitCode = m.exitCode }
            }
        default:
            break
        }
    }

    static let bellRang = Notification.Name("TexBellRang")

    private func handleSessions(_ env: Envelope, _ data: Data) {
        guard let m = try? decoder.decode(SessionsMsg.self, from: data) else { return }
        sessions = m.sessions
        loaded = true
        let live = Set(m.sessions.flatMap { $0.panes.map(\.id) })
        buffers = buffers.filter { live.contains($0.key) }
        NotificationCenter.default.post(name: AppModel.sessionsChanged, object: nil)
    }

    private func handleStatus(_ env: Envelope, _ data: Data) {
        if env.type == "status" {
            status = try? decoder.decode(DaemonStatus.self, from: data)
            NotificationCenter.default.post(name: AppModel.statusChanged, object: nil)
        }
    }

    private func mutatePane(_ id: String, _ f: (inout Pane) -> Void) {
        for si in sessions.indices {
            if let pi = sessions[si].panes.firstIndex(where: { $0.id == id }) {
                f(&sessions[si].panes[pi])
                NotificationCenter.default.post(name: AppModel.sessionsChanged, object: nil)
                return
            }
        }
    }

    private func applyScreen(_ ev: ScreenEvent) {
        if let st = ev.styles {
            for (k, v) in st {
                guard let id = Int(k) else { continue }
                styleCache[id] = ResolvedStyle(fg: ColorCache.cg(v.fg), bg: ColorCache.cg(v.bg), bold: v.bold,
                                               dim: v.dim, italic: v.italic, underline: v.underline, strike: v.strike)
            }
        }
        let buf = buffer(for: ev.paneID)
        let dirty = buf.apply(ev, styles: styleCache)
        for w in consumers[ev.paneID] ?? [] { w.c?.screenUpdated(dirty: dirty) }
    }

    func style(_ id: Int) -> ResolvedStyle { styleCache[id] ?? .plain }

    func buffer(for pane: String) -> TerminalBuffer {
        if let b = buffers[pane] { return b }
        let b = TerminalBuffer()
        buffers[pane] = b
        return b
    }

    // MARK: attach bookkeeping

    /// A view starts showing `pane`. Sends `attach` the first time, `resize` afterwards.
    func register(_ c: ScreenConsumer, pane: String) {
        var list = (consumers[pane] ?? []).filter { $0.c != nil }
        if !list.contains(where: { $0.c === c }) { list.append(WeakConsumer(c: c)) }
        consumers[pane] = list
        sizeChanged(c, pane: pane)
    }

    func unregister(_ c: ScreenConsumer, pane: String) {
        let list = (consumers[pane] ?? []).filter { $0.c != nil && $0.c !== c }
        consumers[pane] = list
        if list.isEmpty {
            consumers[pane] = nil
            lastSize[pane] = nil
            if attachedOnConn.remove(pane) != nil { request(Req.detach(pane)) }
        }
    }

    func sizeChanged(_ c: ScreenConsumer, pane: String) {
        let s = c.attachSize
        guard s.cols > 0, s.rows > 0, isConnected else { lastSize[pane] = (s.cols, s.rows); return }
        if !attachedOnConn.contains(pane) {
            attachedOnConn.insert(pane)
            lastSize[pane] = (s.cols, s.rows)
            request(Req.attach(pane, cols: s.cols, rows: s.rows))
        } else if lastSize[pane].map({ $0 != (s.cols, s.rows) }) ?? true {
            lastSize[pane] = (s.cols, s.rows)
            request(Req.resize(pane, cols: s.cols, rows: s.rows))
        }
    }

    private func reattachAll() {
        let live = Set(allPanes.map(\.id))
        for (pane, list) in consumers where live.contains(pane) {
            guard let c = list.compactMap(\.c).first else { continue }
            sizeChanged(c, pane: pane)
        }
    }

    // MARK: lookups

    var allPanes: [Pane] { sessions.flatMap(\.panes) }
    func pane(_ id: String?) -> Pane? { guard let id else { return nil }; return allPanes.first { $0.id == id } }
    func session(_ id: String?) -> Session? { guard let id else { return nil }; return sessions.first { $0.id == id } }

    /// Records which panes are on screen now; panes that just left get a `leftScreen` time.
    func setOnScreen(_ ids: Set<String>) {
        guard ids != onScreen else { return }
        let at = Date()
        for id in onScreen.subtracting(ids) { leftScreen[id] = at }
        onScreen = ids
    }

    /// Output in the last 10 s from a pane that isn't on screen, ignoring output from while it
    /// was on screen and the second after it left (redraws after attach/resize land late).
    func recentlyActive(_ p: Pane) -> Bool {
        guard !onScreen.contains(p.id), let t = Fmt.date(p.lastActivity) else { return false }
        if let left = leftScreen[p.id], t < left.addingTimeInterval(1) { return false }
        return now.timeIntervalSince(t) < 10
    }

    func unseenBells(_ p: Pane) -> Int { max(0, p.bellCount - (seenBells[p.id] ?? 0)) }
    func markSeen(_ paneID: String) {
        guard let p = pane(paneID), seenBells[paneID] != p.bellCount else { return }
        seenBells[paneID] = p.bellCount
    }

    var totalPanes: Int {
        if let s = status, let r = s.panesRunning { return r + (s.panesExited ?? 0) }
        return allPanes.count
    }
    /// Header status for the menu bar extra and sidebar footer.
    enum DaemonHealth { case running, notRunning, reconnecting }
    var health: DaemonHealth {
        if state == .connected { return .running }
        if daemonMissing || userStopped { return .notRunning }
        return .reconnecting
    }

    var runningPanes: Int { status?.panesRunning ?? allPanes.filter(\.isRunning).count }

    // MARK: actions

    func newSession(name: String? = nil, cwd: String? = nil, cols: Int = 80, rows: Int = 24,
                    done: ((Session) -> Void)? = nil) {
        // Settings › Terminal › New sessions: default folder and shell (nil = daemon defaults).
        request(Req.newSession(name: name, cwd: cwd ?? TerminalPrefs.sessionDirectory(),
                               command: TerminalPrefs.shellCommand(), cols: cols, rows: rows)) { [weak self] env, data in
            guard let self else { return }
            if env.type == "error" { self.showError(env.message); return }
            if let m = try? self.decoder.decode(SessionCreated.self, from: data) {
                if !self.sessions.contains(where: { $0.id == m.session.id }) { self.sessions.append(m.session) }
                NotificationCenter.default.post(name: AppModel.sessionsChanged, object: nil)
                done?(m.session)
            }
        }
    }

    func newPane(session: String, cwd: String?, cols: Int = 80, rows: Int = 24, done: ((Pane) -> Void)? = nil) {
        request(Req.newPane(session: session, cwd: cwd, command: TerminalPrefs.shellCommand(), cols: cols, rows: rows)) { [weak self] env, data in
            guard let self else { return }
            if env.type == "error" { self.showError(env.message); return }
            if var m = try? self.decoder.decode(PaneCreated.self, from: data) {
                if m.pane.sessionID.isEmpty { m.pane.sessionID = session }
                if let si = self.sessions.firstIndex(where: { $0.id == session }),
                   !self.sessions[si].panes.contains(where: { $0.id == m.pane.id }) {
                    self.sessions[si].panes.append(m.pane)
                }
                NotificationCenter.default.post(name: AppModel.sessionsChanged, object: nil)
                done?(m.pane)
            }
        }
    }

    /// Searches every pane's screen and scrollback (`find_all`).
    func findAll(_ query: String, done: @escaping (FindResults?) -> Void) {
        guard isConnected, !query.isEmpty else { done(nil); return }
        request(Req.findAll(query)) { [weak self] env, data in
            guard let self else { return }
            done(env.type == "find_results" ? try? self.decoder.decode(FindResults.self, from: data) : nil)
        }
    }

    func killPane(_ id: String) {
        request(Req.killPane(id)) { [weak self] env, _ in
            if env.type == "error" { self?.showError(env.message) }
        }
    }

    func killSession(_ id: String) {
        request(Req.killSession(id)) { [weak self] env, _ in
            if env.type == "error" { self?.showError(env.message) }
        }
    }

    /// Soft close: the daemon hides the pane and keeps it reopenable for a while.
    func closePane(_ id: String) {
        // The daemon hides it at once (PROTOCOL.md "Closing and reopening"); drop it here too
        // so it doesn't show as a pane of its own until the next `sessions` event.
        if let i = sessions.firstIndex(where: { $0.panes.contains { $0.id == id } }) {
            sessions[i].panes.removeAll { $0.id == id }
            // Closing a session's last pane hides the session too.
            if sessions[i].panes.isEmpty { sessions.remove(at: i) }
        }
        request(Req.closePane(id)) { [weak self] env, _ in
            guard env.type == "error" else { return }
            // A texd older than the app doesn't know close_pane: stop the pane instead,
            // or it would stay listed and come back as a pane of its own.
            if Self.isUnknownType(env.message) { self?.killPane(id) } else { self?.showError(env.message) }
        }
    }

    /// The daemon's reply to a request type it doesn't know (an older texd).
    static func isUnknownType(_ message: String?) -> Bool { message?.hasPrefix("unknown type") ?? false }

    /// Soft close of a whole session (reopenable with `undoClose`).
    func closeSession(_ id: String) {
        request(Req.closeSession(id)) { [weak self] env, _ in
            guard env.type == "error" else { return }
            if Self.isUnknownType(env.message) { self?.killSession(id) } else { self?.showError(env.message) }
        }
    }

    enum Reopened { case pane(Pane), session(Session) }

    /// Reopens the most recently closed pane or session. `done` runs after the session
    /// list has been refreshed, with nil when there was nothing to reopen.
    func undoClose(done: @escaping (Reopened?) -> Void) {
        guard isConnected else { done(nil); return }
        request(Req.undoClose()) { [weak self] env, data in
            guard let self else { return }
            let result: Reopened?
            switch env.type {
            case "pane_created": result = (try? self.decoder.decode(PaneCreated.self, from: data)).map { .pane($0.pane) }
            case "session_created": result = (try? self.decoder.decode(SessionCreated.self, from: data)).map { .session($0.session) }
            default: result = nil
            }
            guard let result else { done(nil); return }
            // Refresh now rather than waiting for the debounced push, so the pane's
            // session is known when the caller switches to it.
            self.request(Req.list()) { env, data in
                if env.type == "sessions" { self.handleSessions(env, data) }
                done(result)
            }
        }
    }

    func renameSession(_ id: String, to name: String) {
        request(Req.renameSession(id, name: name))
    }

    /// `""` clears the name, so the pane shows its program's title again.
    func renamePane(_ id: String, to name: String) {
        request(Req.renamePane(id, name: name))
    }

    /// Moves a tab (`ids`: its panes) just before pane `before` (nil = the end) of session
    /// `to` (nil = its own session). The list changes at once, so the sidebar doesn't jump
    /// back while the daemon's `sessions` event is on its way.
    func movePanes(_ ids: [String], to: String? = nil, before: String?) {
        guard isConnected, let first = ids.first,
              let si = sessions.firstIndex(where: { $0.panes.contains { $0.id == first } }) else { return }
        let moving = Set(ids)
        if let to, to != sessions[si].id, let di = sessions.firstIndex(where: { $0.id == to }) {
            var panes = sessions[si].panes.filter { moving.contains($0.id) }
            for i in panes.indices { panes[i].sessionID = to }
            sessions[si].panes.removeAll { moving.contains($0.id) }
            sessions[di].panes = PaneGroups.reordered(sessions[di].panes + panes, id: \.id, moving: ids, before: before)
            if sessions[si].panes.isEmpty { sessions.remove(at: si) }
        } else {
            sessions[si].panes = PaneGroups.reordered(sessions[si].panes, id: \.id, moving: ids, before: before)
        }
        request(Req.movePanes(ids, to: to, before: before))
        NotificationCenter.default.post(name: AppModel.sessionsChanged, object: nil)
    }

    func startDaemon() {
        userStopped = false
        if !isConnected { connect() }
    }

    func shutdownDaemon(done: @escaping () -> Void) {
        userStopped = true
        guard isConnected else { done(); return }
        var finished = false
        let finish = { if !finished { finished = true; done() } }
        request(Req.shutdown()) { _, _ in finish() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { finish() }
    }

    /// Restarts texd in place from the tex binary bundled with this app (an update's new
    /// daemon); every pane keeps running (PROTOCOL.md "Restarting texd"). `done(nil)` once
    /// texd accepted; `done(reason)` if it can't restart in place (an older texd, or a
    /// binary that fails its check), in which case nothing changed.
    func restartDaemon(done: @escaping (String?) -> Void) {
        guard isConnected else { done("texd isn’t running."); return }
        let cand = SpawnGuard.candidatePath(env: ProcessInfo.processInfo.environment, bundleURL: Bundle.main.bundleURL)
        guard case .ok(let path) = SpawnGuard.validate(candidate: cand, selfExecutable: Bundle.main.executableURL?.path) else {
            done("This copy of Tex has no tex binary to restart texd with.")
            return
        }
        var finished = false
        request(Req.restart(binary: path)) { env, _ in
            guard !finished else { return }
            finished = true
            if env.type == "error" {
                let msg = env.message ?? ""
                done(msg.hasPrefix("unknown type") ? "This texd is too old to restart in place." : msg)
            } else {
                done(nil)
            }
        }
        // The binary check runs before texd answers and takes up to 5 s.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            guard !finished else { return }
            finished = true
            done(nil) // the connection closed mid-restart; reconnecting shows the outcome
        }
    }

    func showError(_ msg: String?) {
        NSLog("texd error: \(msg ?? "unknown")")
        lastError = msg
    }
}
