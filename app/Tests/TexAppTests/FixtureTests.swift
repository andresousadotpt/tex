import XCTest
@testable import TexApp

/// Decodes every golden fixture in protocol/fixtures (owned by the daemon side) with the
/// app's Codable models, and checks the requests the app builds use the same fields.
final class FixtureTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("protocol/fixtures")

    func fixtures(_ sub: String) throws -> [(String, Data)] {
        let dir = Self.root.appendingPathComponent(sub)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }.sorted()
        return try names.map { ($0, try Data(contentsOf: dir.appendingPathComponent($0))) }
    }

    func testFixturesExist() throws {
        XCTAssertFalse(try fixtures("events").isEmpty)
        XCTAssertFalse(try fixtures("replies").isEmpty)
        XCTAssertFalse(try fixtures("requests").isEmpty)
    }

    func testEveryEventAndReplyDecodes() throws {
        let d = JSONDecoder()
        for (name, data) in try fixtures("events") + fixtures("replies") {
            let env = try d.decode(Envelope.self, from: data)
            switch env.type {
            case "screen":
                let s = try d.decode(ScreenEvent.self, from: data)
                XCTAssertGreaterThan(s.cols, 0, name)
                XCTAssertFalse(s.lines.isEmpty, name)
            case "sessions":
                let m = try d.decode(SessionsMsg.self, from: data)
                XCTAssertFalse(m.sessions.isEmpty, name)
                XCTAssertFalse(m.sessions[0].panes.isEmpty, name)
                XCTAssertEqual(m.sessions[0].panes.first?.resumeAgent, "claude", name)
                XCTAssertNil(m.sessions[0].panes.last?.resumeAgent, name)
            case "session_created": _ = try d.decode(SessionCreated.self, from: data)
            case "pane_created": _ = try d.decode(PaneCreated.self, from: data)
            case "hello_ok":
                let h = try d.decode(HelloOK.self, from: data)
                XCTAssertNotNil(h.daemonVersion, name)
            case "status":
                let s = try d.decode(DaemonStatus.self, from: data)
                XCTAssertNotNil(s.panesRunning, name)
            case "title": _ = try d.decode(PaneTitleMsg.self, from: data)
            case "bell": _ = try d.decode(PaneBellMsg.self, from: data)
            case "pane_exited": _ = try d.decode(PaneExitedMsg.self, from: data)
            case "cwd": _ = try d.decode(PaneCwdMsg.self, from: data)
            case "find_results":
                let r = try d.decode(FindResults.self, from: data)
                XCTAssertFalse(r.results.isEmpty, name)
                XCTAssertFalse(r.results[0].lines.isEmpty, name)
            case "ok", "error": XCTAssertNotNil(env.re, name)
            default: XCTFail("unhandled fixture type \(env.type) in \(name)")
            }
        }
    }

    func testScreenFixtureAppliesToBuffer() throws {
        let d = JSONDecoder()
        let full = try d.decode(ScreenEvent.self, from: Data(contentsOf: Self.root.appendingPathComponent("events/screen_full.json")))
        let buf = TerminalBuffer()
        XCTAssertNil(buf.apply(full, styles: [:]))
        XCTAssertEqual(buf.cols, full.cols)
        XCTAssertTrue(buf.rowText(0).hasPrefix("~/tex $ ls"))
        // Wide graphemes occupy two cells: "世界" then " inv".
        XCTAssertEqual(buf.cell(2, 1)?.0, "界")
        XCTAssertEqual(buf.cell(4, 1)?.0, " ")
        XCTAssertEqual(buf.cell(5, 1)?.0, "i")
        let partial = try d.decode(ScreenEvent.self, from: Data(contentsOf: Self.root.appendingPathComponent("events/screen_partial.json")))
        let dirty = buf.apply(partial, styles: [:])
        XCTAssertNotNil(dirty)
        XCTAssertTrue(dirty!.contains(3))
        XCTAssertTrue(buf.rowText(0).hasPrefix("~/tex"), "untouched rows survive a partial update")
        // The OSC 8 hyperlink on "docs" (`l` on its run) lands on its four cells.
        XCTAssertEqual(buf.rowText(3), "$ make 🙂 docs")
        XCTAssertEqual(buf.cellLinks(3).compactMap { $0 }, Array(repeating: "https://example.com/a", count: 4))
        XCTAssertNil(buf.cellLinks(3)[0])
    }

    func testFindStateAppliesToBuffer() throws {
        let d = JSONDecoder()
        let ev = try d.decode(ScreenEvent.self, from: Data(contentsOf: Self.root.appendingPathComponent("events/screen_find.json")))
        let f = try XCTUnwrap(ev.find)
        XCTAssertEqual(f.query, "tex")
        XCTAssertEqual(f.selected, 1)
        XCTAssertEqual(f.matches.filter(\.sel).count, 1)
        let buf = TerminalBuffer()
        let full = try d.decode(ScreenEvent.self, from: Data(contentsOf: Self.root.appendingPathComponent("events/screen_full.json")))
        _ = buf.apply(full, styles: [:])
        XCTAssertNil(buf.find)
        let dirty = try XCTUnwrap(buf.apply(ev, styles: [:]))
        XCTAssertEqual(buf.find, f)
        XCTAssertTrue(dirty.contains(0) && dirty.contains(2), "rows with highlights redraw")
        _ = buf.apply(full, styles: [:])
        XCTAssertNil(buf.find, "a screen event without find ends it")
    }

    func testStyleFlagsDecode() throws {
        let full = try JSONDecoder().decode(ScreenEvent.self, from: Data(contentsOf: Self.root.appendingPathComponent("events/screen_full.json")))
        let st = full.styles ?? [:]
        XCTAssertEqual(st["1"]?.bold, true)
        XCTAssertEqual(st["3"]?.underline, 3)
        XCTAssertEqual(st["6"]?.dim, true)
        XCTAssertEqual(st["6"]?.italic, true)
        XCTAssertEqual(st["6"]?.strike, true)
    }

    /// The request objects the app sends carry the same keys as the golden requests.
    func testRequestShapesMatch() throws {
        // The fixture values are fed back through the app's builders; `id` is added by AppModel.request.
        func build(_ f: [String: Any]) -> [String: Any]? {
            let pane = f["pane_id"] as? String ?? "", sid = f["session_id"] as? String ?? ""
            let cols = f["cols"] as? Int ?? 0, rows = f["rows"] as? Int ?? 0
            switch f["type"] as? String {
            case "hello": return Req.hello()
            case "list": return Req.list()
            case "status": return Req.status()
            case "subscribe": return Req.subscribe()
            case "shutdown": return Req.shutdown(discard: f["discard"] as? Bool ?? false)
            case "restart": return Req.restart(binary: f["binary"] as? String)
            case "agent_report": return Req.agentReport(pane, agent: f["agent"] as? String ?? "",
                                                        sessionID: f["agent_session_id"] as? String ?? "",
                                                        cwd: f["cwd"] as? String ?? "")
            case "attach": return Req.attach(pane, cols: cols, rows: rows)
            case "resize": return Req.resize(pane, cols: cols, rows: rows)
            case "detach": return Req.detach(pane)
            case "kill_pane": return Req.killPane(pane)
            case "kill_session": return Req.killSession(sid)
            case "close_pane": return Req.closePane(pane)
            case "close_session": return Req.closeSession(sid)
            case "undo_close": return Req.undoClose()
            case "rename_session": return Req.renameSession(sid, name: f["name"] as? String ?? "")
            case "rename_pane": return Req.renamePane(pane, name: f["name"] as? String ?? "")
            case "move_panes": return Req.movePanes(f["pane_ids"] as? [String] ?? [], to: f["session_id"] as? String,
                                                    before: f["before_pane_id"] as? String)
            case "new_session": return Req.newSession(name: f["name"] as? String, cwd: f["cwd"] as? String,
                                                      command: f["command"] as? [String], cols: cols, rows: rows)
            case "new_pane": return Req.newPane(session: sid, cwd: f["cwd"] as? String, cols: cols, rows: rows)
            case "key": return Req.key(pane, key: f["key"] as? String ?? "", mods: f["mods"] as? [String] ?? [],
                                       text: f["text"] as? String, action: f["action"] as? String ?? "")
            case "input":
                let bytes = Data(base64Encoded: f["data"] as? String ?? "") ?? Data()
                return Req.input(pane, String(decoding: bytes, as: UTF8.self))
            case "paste": return Req.paste(pane, f["text"] as? String ?? "")
            case "scroll":
                if let to = f["to"] as? String { return Req.scroll(pane, to: to) }
                if let n = f["prompts"] as? Int { return Req.scroll(pane, prompts: n) }
                if f["wheel"] as? Bool == true {
                    return Req.wheel(pane, lines: f["lines"] as? Int ?? 0, x: f["x"] as? Int ?? 0,
                                     y: f["y"] as? Int ?? 0, mods: f["mods"] as? [String] ?? [])
                }
                return Req.scroll(pane, lines: f["lines"] as? Int ?? 0)
            case "find": return Req.find(pane, query: f["query"] as? String ?? "", step: f["step"] as? String,
                                         index: f["index"] as? Int)
            case "find_all": return Req.findAll(f["query"] as? String ?? "")
            case "set_theme": return Req.setTheme(f["theme"] as? [String: Any] ?? [:])
            default: return nil
            }
        }
        for (name, data) in try fixtures("requests") {
            var fx = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            fx["id"] = nil
            let ours = try XCTUnwrap(build(fx), "no builder for \(name)")
            XCTAssertEqual(NSDictionary(dictionary: ours), NSDictionary(dictionary: fx), name)
        }
    }
}
