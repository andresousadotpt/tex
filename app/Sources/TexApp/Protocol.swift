import Foundation

// Codable models for PROTOCOL.md v1. Decoding is lenient: unknown fields are ignored and
// missing optional fields fall back to sensible defaults.

let protocolVersion = 1

private extension KeyedDecodingContainer {
    func flexBool(_ key: Key) -> Bool {
        if let b = try? decodeIfPresent(Bool.self, forKey: key) { return b }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return i != 0 }
        return false
    }
}

struct Envelope: Decodable {
    var type: String
    var re: Int?
    var message: String?
}

struct Pane: Decodable, Identifiable, Equatable {
    var id: String
    var sessionID: String
    var title: String
    /// User-given name (`rename_pane`); shown instead of `title` when set.
    var name: String?
    var cwd: String
    var command: [String]
    var pid: Int?
    var status: String
    var exitCode: Int?
    var bellCount: Int
    var cols: Int?
    var rows: Int?
    var createdAt: String?
    var lastActivity: String?
    /// Not in PROTOCOL v1 (proposed): listening TCP ports of the pane's process tree.
    var ports: [Int]?
    /// The agent ("claude") that a daemon restart starts again in this pane, if any.
    var resumeAgent: String?

    enum CodingKeys: String, CodingKey {
        case id, title, name, cwd, command, pid, status, cols, rows, ports, resume
        case sessionID = "session_id", exitCode = "exit_code", bellCount = "bell_count"
        case createdAt = "created_at", lastActivity = "last_activity"
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        sessionID = (try? c.decodeIfPresent(String.self, forKey: .sessionID)) ?? ""
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        name = (try? c.decodeIfPresent(String.self, forKey: .name)).flatMap { $0.isEmpty ? nil : $0 }
        cwd = (try? c.decodeIfPresent(String.self, forKey: .cwd)) ?? ""
        command = (try? c.decodeIfPresent([String].self, forKey: .command)) ?? []
        pid = try? c.decodeIfPresent(Int.self, forKey: .pid)
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "running"
        exitCode = try? c.decodeIfPresent(Int.self, forKey: .exitCode)
        bellCount = (try? c.decodeIfPresent(Int.self, forKey: .bellCount)) ?? 0
        cols = try? c.decodeIfPresent(Int.self, forKey: .cols)
        rows = try? c.decodeIfPresent(Int.self, forKey: .rows)
        createdAt = try? c.decodeIfPresent(String.self, forKey: .createdAt)
        lastActivity = try? c.decodeIfPresent(String.self, forKey: .lastActivity)
        ports = try? c.decodeIfPresent([Int].self, forKey: .ports)
        resumeAgent = (try? c.decodeIfPresent(PaneResume.self, forKey: .resume))?.agent
    }

    private struct PaneResume: Decodable { var agent: String }

    var isRunning: Bool { status == "running" }

    /// What lists show for the pane: the user's name, else the program's title.
    var label: String { name ?? (title.isEmpty ? titleParts.name : title) }

    /// "zsh ~/repos/x" → ("zsh", "~/repos/x"); "claude · design" → ("claude", "design").
    var titleParts: (name: String, detail: String) {
        let t = title.isEmpty ? (command.first.map { ($0 as NSString).lastPathComponent } ?? "shell") : title
        guard let sp = t.firstIndex(of: " ") else { return (t, "") }
        let name = String(t[..<sp])
        let rest = t[sp...].trimmingCharacters(in: CharacterSet(charactersIn: " ·—-"))
        return (name, rest)
    }

    var shellName: String { command.first.map { ($0 as NSString).lastPathComponent } ?? "" }

    /// Heuristic for "a process other than the shell is running" (no foreground-process field in v1).
    var runsNonShell: Bool {
        guard isRunning else { return false }
        let name = titleParts.name.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let shell = shellName.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        // Shells commonly title themselves "user@host:dir"; that's still the shell.
        if name.contains("@") || name.hasPrefix("~") || name.hasPrefix("/") { return false }
        return !name.isEmpty && !shell.isEmpty && name != shell
    }
}

struct Session: Decodable, Identifiable, Equatable {
    var id: String
    var name: String
    var createdAt: String?
    var clients: Int
    var panes: [Pane]

    enum CodingKeys: String, CodingKey { case id, name, clients, panes, createdAt = "created_at" }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? id
        createdAt = try? c.decodeIfPresent(String.self, forKey: .createdAt)
        clients = (try? c.decodeIfPresent(Int.self, forKey: .clients)) ?? 0
        panes = (try? c.decodeIfPresent([Pane].self, forKey: .panes)) ?? []
    }
}

struct HelloOK: Decodable {
    var version: Int?
    var pid: Int?
    var startedAt: String?
    var engine: String?
    var daemonVersion: String?
    enum CodingKeys: String, CodingKey {
        case version, pid, engine, startedAt = "started_at", daemonVersion = "daemon_version"
    }
}

struct DaemonStatus: Decodable {
    var pid: Int?
    var version: String?
    var startedAt: String?
    var socket: String?
    var engine: String?
    var panesRunning: Int?
    var panesExited: Int?
    var sessions: Int?
    enum CodingKeys: String, CodingKey {
        case pid, version, socket, engine, sessions
        case startedAt = "started_at", panesRunning = "panes_running", panesExited = "panes_exited"
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        pid = try? c.decodeIfPresent(Int.self, forKey: .pid)
        version = try? c.decodeIfPresent(String.self, forKey: .version)
        startedAt = try? c.decodeIfPresent(String.self, forKey: .startedAt)
        socket = try? c.decodeIfPresent(String.self, forKey: .socket)
        engine = try? c.decodeIfPresent(String.self, forKey: .engine)
        panesRunning = try? c.decodeIfPresent(Int.self, forKey: .panesRunning)
        panesExited = try? c.decodeIfPresent(Int.self, forKey: .panesExited)
        // `sessions` is a count here; tolerate an array too.
        if let n = try? c.decodeIfPresent(Int.self, forKey: .sessions) { sessions = n } else { sessions = nil }
    }
}

struct SessionsMsg: Decodable { var sessions: [Session] }
struct SessionCreated: Decodable { var session: Session }
struct PaneCreated: Decodable { var pane: Pane }

struct PaneTitleMsg: Decodable { var paneID: String; var title: String
    enum CodingKeys: String, CodingKey { case title, paneID = "pane_id" } }
struct PaneBellMsg: Decodable { var paneID: String; var bellCount: Int?
    enum CodingKeys: String, CodingKey { case paneID = "pane_id", bellCount = "bell_count" } }
struct PaneExitedMsg: Decodable { var paneID: String; var exitCode: Int?
    enum CodingKeys: String, CodingKey { case paneID = "pane_id", exitCode = "exit_code" } }
struct PaneCwdMsg: Decodable { var paneID: String; var cwd: String
    enum CodingKeys: String, CodingKey { case cwd, paneID = "pane_id" } }

// MARK: screen

struct ScreenColors: Decodable { var fg: String?; var bg: String?; var cursor: String? }

struct CursorInfo: Decodable {
    var x: Int = 0
    var y: Int = 0
    var visible: Bool = true
    var style: String = "block"
    var blink: Bool = false
    init() {}
    enum CodingKeys: String, CodingKey { case x, y, visible, style, blink }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        x = (try? c.decodeIfPresent(Int.self, forKey: .x)) ?? 0
        y = (try? c.decodeIfPresent(Int.self, forKey: .y)) ?? 0
        visible = (try? c.decodeIfPresent(Bool.self, forKey: .visible)) ?? true
        style = (try? c.decodeIfPresent(String.self, forKey: .style)) ?? "block"
        blink = (try? c.decodeIfPresent(Bool.self, forKey: .blink)) ?? false
    }
}

struct ScrollbackInfo: Decodable { var offset: Int?; var total: Int? }

struct CellStyle: Decodable {
    var fg: String?
    var bg: String?
    var bold = false
    var dim = false
    var italic = false
    var underline = 0
    var strike = false
    enum CodingKeys: String, CodingKey { case fg, bg, b, d, i, u, x }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        fg = try? c.decodeIfPresent(String.self, forKey: .fg)
        bg = try? c.decodeIfPresent(String.self, forKey: .bg)
        bold = c.flexBool(.b)
        dim = c.flexBool(.d)
        italic = c.flexBool(.i)
        if let u = try? c.decodeIfPresent(Int.self, forKey: .u) { underline = u }
        else if c.flexBool(.u) { underline = 1 }
        strike = c.flexBool(.x)
    }
}

struct ScreenRun: Decodable {
    var t: String
    var s: Int
    var w: Int
    /// OSC 8 hyperlink target of every cell in the run.
    var l: String?
    enum CodingKeys: String, CodingKey { case t, s, w, l }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        t = (try? c.decodeIfPresent(String.self, forKey: .t)) ?? ""
        s = (try? c.decodeIfPresent(Int.self, forKey: .s)) ?? 0
        w = max(1, (try? c.decodeIfPresent(Int.self, forKey: .w)) ?? 1)
        l = (try? c.decodeIfPresent(String.self, forKey: .l)).flatMap { $0?.isEmpty == false ? $0 : nil }
    }
}

struct ScreenLine: Decodable { var y: Int; var runs: [ScreenRun] }

/// One row segment of a find match: `w` cells from column `x` of viewport row `y`.
struct FindSegment: Decodable, Equatable {
    var y: Int
    var x: Int
    var w: Int
    var sel: Bool
    enum CodingKeys: String, CodingKey { case y, x, w, sel }
    init(y: Int, x: Int, w: Int, sel: Bool) { self.y = y; self.x = x; self.w = w; self.sel = sel }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        y = try c.decode(Int.self, forKey: .y)
        x = try c.decode(Int.self, forKey: .x)
        w = try c.decode(Int.self, forKey: .w)
        sel = (try? c.decodeIfPresent(Bool.self, forKey: .sel)) ?? false
    }
}

/// A pane's find state (`screen.find`), present while find is active on it.
struct FindInfo: Decodable, Equatable {
    var query: String
    var total: Int
    /// 1-based; 0 = no match selected.
    var selected: Int
    var matches: [FindSegment]
    enum CodingKeys: String, CodingKey { case query, total, selected, matches }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        query = (try? c.decodeIfPresent(String.self, forKey: .query)) ?? ""
        total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? 0
        selected = (try? c.decodeIfPresent(Int.self, forKey: .selected)) ?? 0
        matches = (try? c.decodeIfPresent([FindSegment].self, forKey: .matches)) ?? []
    }
}

/// Reply to `find_all`.
struct FindResults: Decodable {
    struct Line: Decodable, Hashable { var index: Int; var text: String; var x: Int; var w: Int }
    struct PaneMatch: Decodable {
        var paneID: String
        var sessionID: String
        var total: Int
        var lines: [Line]
        enum CodingKeys: String, CodingKey { case total, lines, paneID = "pane_id", sessionID = "session_id" }
    }
    var query: String
    var results: [PaneMatch]
}

struct ScreenEvent: Decodable {
    var paneID: String
    var full: Bool
    var cols: Int
    var rows: Int
    var colors: ScreenColors?
    var cursor: CursorInfo?
    var scrollback: ScrollbackInfo?
    var styles: [String: CellStyle]?
    var lines: [ScreenLine]
    var find: FindInfo?
    enum CodingKeys: String, CodingKey {
        case full, cols, rows, colors, cursor, scrollback, styles, lines, find, paneID = "pane_id"
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        paneID = try c.decode(String.self, forKey: .paneID)
        full = (try? c.decodeIfPresent(Bool.self, forKey: .full)) ?? false
        cols = (try? c.decodeIfPresent(Int.self, forKey: .cols)) ?? 0
        rows = (try? c.decodeIfPresent(Int.self, forKey: .rows)) ?? 0
        colors = try? c.decodeIfPresent(ScreenColors.self, forKey: .colors)
        cursor = try? c.decodeIfPresent(CursorInfo.self, forKey: .cursor)
        scrollback = try? c.decodeIfPresent(ScrollbackInfo.self, forKey: .scrollback)
        styles = try? c.decodeIfPresent([String: CellStyle].self, forKey: .styles)
        lines = (try? c.decodeIfPresent([ScreenLine].self, forKey: .lines)) ?? []
        find = try? c.decodeIfPresent(FindInfo.self, forKey: .find)
    }
}

// MARK: requests

/// Builders for every message the app sends (ids are added by AppModel.request).
/// Tested against protocol/fixtures/requests.
enum Req {
    typealias Msg = [String: Any]
    static func hello() -> Msg { ["type": "hello", "version": protocolVersion, "client": "app"] }
    static func list() -> Msg { ["type": "list"] }
    static func status() -> Msg { ["type": "status"] }
    static func subscribe() -> Msg { ["type": "subscribe"] }
    static func shutdown(discard: Bool = false) -> Msg {
        discard ? ["type": "shutdown", "discard": true] : ["type": "shutdown"]
    }
    /// Swaps texd's program for `binary` (nil = its own) without ending any pane
    /// (PROTOCOL.md "Restarting texd").
    static func restart(binary: String?) -> Msg {
        var m: Msg = ["type": "restart"]
        if let binary { m["binary"] = binary }
        return m
    }
    /// Sent by an agent's hook (`tex __internal agent-report`), never by the app.
    static func agentReport(_ pane: String, agent: String, sessionID: String, cwd: String) -> Msg {
        ["type": "agent_report", "pane_id": pane, "agent": agent, "agent_session_id": sessionID, "cwd": cwd]
    }
    static func attach(_ pane: String, cols: Int, rows: Int) -> Msg { ["type": "attach", "pane_id": pane, "cols": cols, "rows": rows] }
    static func resize(_ pane: String, cols: Int, rows: Int) -> Msg { ["type": "resize", "pane_id": pane, "cols": cols, "rows": rows] }
    static func detach(_ pane: String) -> Msg { ["type": "detach", "pane_id": pane] }
    static func killPane(_ pane: String) -> Msg { ["type": "kill_pane", "pane_id": pane] }
    static func killSession(_ s: String) -> Msg { ["type": "kill_session", "session_id": s] }
    /// Hides a pane but keeps it reopenable with `undo_close` (see "Closing and reopening").
    static func closePane(_ pane: String) -> Msg { ["type": "close_pane", "pane_id": pane] }
    static func closeSession(_ s: String) -> Msg { ["type": "close_session", "session_id": s] }
    static func undoClose() -> Msg { ["type": "undo_close"] }
    static func renameSession(_ s: String, name: String) -> Msg { ["type": "rename_session", "session_id": s, "name": name] }
    static func renamePane(_ p: String, name: String) -> Msg { ["type": "rename_pane", "pane_id": p, "name": name] }
    /// Moves a tab's panes: `ids` go, in that order, just before `before` (nil = the end) of
    /// session `to` (nil = the session they are in).
    static func movePanes(_ ids: [String], to session: String? = nil, before: String?) -> Msg {
        var o: Msg = ["type": "move_panes", "pane_ids": ids]
        if let session { o["session_id"] = session }
        if let before { o["before_pane_id"] = before }
        return o
    }
    static func newSession(name: String?, cwd: String?, command: [String]? = nil, cols: Int, rows: Int) -> Msg {
        var o: Msg = ["type": "new_session", "cols": cols, "rows": rows]
        if let name, !name.isEmpty { o["name"] = name }
        if let cwd, !cwd.isEmpty { o["cwd"] = cwd }
        if let command, !command.isEmpty { o["command"] = command }
        return o
    }
    static func newPane(session: String, cwd: String?, command: [String]? = nil, cols: Int, rows: Int) -> Msg {
        var o: Msg = ["type": "new_pane", "session_id": session, "cols": cols, "rows": rows]
        if let cwd, !cwd.isEmpty { o["cwd"] = cwd }
        if let command, !command.isEmpty { o["command"] = command }
        return o
    }
    static func key(_ pane: String, key: String, mods: [String], text: String?, action: String) -> Msg {
        var o: Msg = ["type": "key", "pane_id": pane, "key": key, "mods": mods, "action": action]
        if let text, !text.isEmpty { o["text"] = text }
        return o
    }
    static func input(_ pane: String, _ text: String) -> Msg {
        ["type": "input", "pane_id": pane, "data": Data(text.utf8).base64EncodedString()]
    }
    static func paste(_ pane: String, _ text: String) -> Msg { ["type": "paste", "pane_id": pane, "text": text] }
    static func scroll(_ pane: String, lines: Int) -> Msg { ["type": "scroll", "pane_id": pane, "lines": lines] }
    /// `to`: "top" / "bottom".
    static func scroll(_ pane: String, to: String) -> Msg { ["type": "scroll", "pane_id": pane, "to": to] }
    /// Mouse wheel over cell `x`,`y`: the daemon gives it to a program that tracks the mouse
    /// or is on the alternate screen, else scrolls the viewport.
    static func wheel(_ pane: String, lines: Int, x: Int, y: Int, mods: [String]) -> Msg {
        var o: Msg = ["type": "scroll", "pane_id": pane, "lines": lines, "wheel": true, "x": x, "y": y]
        if !mods.isEmpty { o["mods"] = mods }
        return o
    }
    /// Moves by shell prompts (OSC 133); negative = earlier.
    static func scroll(_ pane: String, prompts: Int) -> Msg { ["type": "scroll", "pane_id": pane, "prompts": prompts] }
    /// Sets the pane's find query ("" ends find). `step`: "next" (older) / "previous" (newer);
    /// `index` selects match n (1-based, newest first).
    static func find(_ pane: String, query: String, step: String? = nil, index: Int? = nil) -> Msg {
        var o: Msg = ["type": "find", "pane_id": pane]
        if !query.isEmpty { o["query"] = query }
        if let step { o["step"] = step }
        if let index, index > 0 { o["index"] = index }
        return o
    }
    static func findAll(_ query: String) -> Msg { ["type": "find_all", "query": query] }
    /// Terminal colours for every pane (`{"fg","bg","cursor","palette":[16]}`), daemon-wide.
    static func setTheme(_ colors: [String: Any]) -> Msg { ["type": "set_theme", "theme": colors] }
}
