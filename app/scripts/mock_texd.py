#!/usr/bin/env python3
"""Tiny fake texd for developing Tex.app without the real daemon.

Speaks PROTOCOL.md framing (4-byte BE length + JSON) on $TEX_SOCKET (or --socket),
answers hello/list/status/subscribe/new_session/new_pane/attach/detach/resize/
key/input/paste/scroll/kill_pane/kill_session/rename_session/shutdown, and streams
fake `screen` events. Each pane is a toy line editor: type, press Enter, get a prompt.

  python3 app/scripts/mock_texd.py --socket $TMPDIR/t.sock [--empty]
"""
import argparse, asyncio, base64, datetime as dt, json, os, random, string, struct

FG, BG, CURSOR = "#C9CCD4", "#0D0E11", "#FF7A1F"
STYLES = {
    0: {},
    1: {"fg": "#6FCF97"},            # green path
    2: {"fg": "#F2C14A"},            # branch (yellow)
    3: {"fg": "#FF9A4A"},            # time (orange)
    4: {"fg": "#6B7080"},            # muted
    5: {"fg": "#E5534B", "b": True},  # error
    6: {"fg": "#F2F3F6", "b": True},  # bold bright
    7: {"fg": "#79C0FF", "u": 1},    # link
    8: {"fg": "#0D0E11", "bg": "#FF7A1F"},
}

def now():
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

def ago(sec):
    return (dt.datetime.now(dt.timezone.utc) - dt.timedelta(seconds=sec)).strftime("%Y-%m-%dT%H:%M:%SZ")

def rid(prefix):
    return prefix + "".join(random.choice("0123456789abcdef") for _ in range(4))

HOME = os.path.expanduser("~")

def tilde(p):
    return "~" + p[len(HOME):] if p.startswith(HOME) else p


class Pane:
    def __init__(self, sid, cwd, title=None, command=None, status="running", exit_code=None,
                 bells=0, created=0, activity=0, ports=None, demo=None):
        self.id = rid("p_")
        self.sid = sid
        self.cwd = cwd
        self.command = command or ["/bin/zsh", "-l"]
        self.title = title or f"zsh {tilde(cwd)}"
        self.status, self.exit_code, self.bells = status, exit_code, bells
        self.created, self.activity = ago(created), ago(activity)
        self.ports = ports
        self.cols, self.rows = 80, 24
        self.lines = []  # list of list[(text, style)]
        self.input = ""
        self.offset = 0
        if demo:
            demo(self)
        self.prompt()

    def prompt(self):
        t = dt.datetime.now().strftime("%H:%M:%S")
        if self.lines:
            self.lines.append([])
        self.lines.append([(tilde(self.cwd), 1), ("  ", 0), ("main", 2), ("  ", 0), (t, 3)])
        self.lines.append([("$ ", 0)])
        self.input = ""

    def to_json(self):
        d = {"id": self.id, "session_id": self.sid, "title": self.title, "cwd": self.cwd,
             "command": self.command, "pid": 40000 + random.randint(0, 9999), "status": self.status,
             "exit_code": self.exit_code, "bell_count": self.bells, "cols": self.cols, "rows": self.rows,
             "created_at": self.created, "last_activity": self.activity}
        if self.ports:
            d["ports"] = self.ports
        return d

    def run(self, cmd):
        out = []
        c = cmd.strip()
        if c == "":
            pass
        elif c == "ls":
            out = [[("README.md  PROTOCOL.md  ", 0), ("app", 7), ("  ", 0), ("daemon", 7), ("  design", 0)]]
        elif c == "colors":
            for i in range(1, 9):
                out.append([(f"style {i} ", i), ("wide: 日本語 ✓ 🙂", i)])
        elif c == "seq":
            out = [[(f"line {i}", 0)] for i in range(1, 101)]
        elif c == "clear":
            self.lines = []
            return
        elif c == "bell":
            self.bells += 1
            return "bell"
        else:
            out = [[(f"zsh: command not found: {c.split()[0]}", 5)]]
        self.lines.extend(out)

    def screen(self, full=True, only_last=False):
        visible = self.rows
        total = len(self.lines)
        end = max(0, total - self.offset)
        start = max(0, end - visible)
        view = self.lines[start:end]
        lines = []
        rng = range(len(view)) if not only_last else [len(view) - 1]
        for y in rng:
            if y < 0:
                continue
            runs = []
            row = view[y]
            for text, s in row:
                runs.extend(split_width(text, s))
            if y == len(view) - 1 and self.offset == 0:
                runs.append({"t": self.input, "s": 0, "w": 1})
            lines.append({"y": y, "runs": [r for r in runs if r["t"]]})
        if full:
            for y in range(len(view), visible):
                lines.append({"y": y, "runs": []})
        cy = len(view) - 1
        cx = sum(len(t) * (1) for t, _ in view[-1]) + len(self.input) if view else 0
        used = sorted({r["s"] for l in lines for r in l["runs"]})
        return {"type": "screen", "pane_id": self.id, "full": full, "cols": self.cols, "rows": self.rows,
                "colors": {"fg": FG, "bg": BG, "cursor": CURSOR},
                "cursor": {"x": cx, "y": max(0, cy), "visible": True, "style": "bar", "blink": True},
                "scrollback": {"offset": self.offset, "total": max(0, total - visible)},
                "styles": {str(k): STYLES.get(k, {}) for k in used},
                "lines": lines}


def split_width(text, s):
    """Split into runs of equal cell width (East Asian wide / emoji = 2)."""
    runs, cur, curw = [], "", None
    for ch in text:
        w = 2 if (ord(ch) >= 0x1100 and (0x2E80 <= ord(ch) <= 0xA4CF or 0xAC00 <= ord(ch) <= 0xD7A3
                                         or 0xF900 <= ord(ch) <= 0xFAFF or 0xFF00 <= ord(ch) <= 0xFF60
                                         or 0x1F300 <= ord(ch) <= 0x1FAFF)) else 1
        if curw is not None and w != curw:
            runs.append({"t": cur, "s": s, "w": curw}); cur = ""
        cur += ch; curw = w
    if cur:
        runs.append({"t": cur, "s": s, "w": curw})
    return runs


def demo_tex(p):
    p.lines = [
        [(tilde(p.cwd), 1), ("  ", 0), ("main", 2), ("  ", 0), ("12:41:07", 3)],
        [("$ tex ls", 0)],
        [("SESSION      PANES  CLIENTS  CREATED", 4)],
        [("tex          4      1        2d ago", 0)],
        [("webapp       3      0        6h ago", 0)],
        [("dotfiles     1      0        13m ago", 0)],
        [],
        [(tilde(p.cwd), 1), ("  ", 0), ("main", 2), ("  ", 0), ("12:41:22", 3)],
        [("$ tex daemon status", 0)],
        [("texd     0.1.0  pid 5945  up 2d 4h", 0)],
        [("socket   ~/Library/Application Support/tex/tex.sock", 0)],
        [("engine   libghostty-vt 1.0.0", 0)],
        [("panes    8 running · 1 exited · survives app quit", 0)],
    ]


def demo_claude(p):
    p.lines = [
        [("● ", 3), ("Searching Mobbin for terminal references…", 3)],
        [("  ⎿  10 screens · Devin, Vapi, Railway, Modal", 4)],
        [],
        [("● ", 4), ("Building 02 — Split panes", 0)],
        [("  ⎿  focused pane keeps an orange hairline,", 4)],
        [("     unfocused panes dim to 50%", 4)],
    ]


class Daemon:
    def __init__(self, path, empty):
        self.path = path
        self.started = ago(2 * 86400 + 4 * 3600)
        self.sessions = []  # list of dict(id,name,created,panes:list[Pane])
        self.clients = set()
        self.attached = {}  # writer -> set(pane ids)
        self.subs = set()
        if not empty:
            self.seed()

    def seed(self):
        repo = os.path.join(HOME, "repos/personal/tex")
        s = self.add_session("tex", repo, created=2 * 86400, first=False)
        s["panes"] += [
            Pane(s["id"], repo, "claude · design mockups", ["/bin/zsh", "-l"], created=3600, activity=2, demo=demo_claude),
            Pane(s["id"], repo + "/daemon", "nvim internal/pty.go", created=7200, activity=600),
            Pane(s["id"], repo, None, created=86400, activity=30, demo=demo_tex),
            Pane(s["id"], repo + "/daemon", "go test ./...", status="exited", exit_code=0, created=64, activity=60),
        ]
        ob = os.path.join(HOME, "repos/webapp")
        s = self.add_session("webapp", ob, created=6 * 3600, first=False)
        s["panes"] += [
            Pane(s["id"], ob, "pnpm dev", created=6 * 3600, activity=1, ports=[5173]),
            Pane(s["id"], ob, None, created=5 * 3600, activity=900),
            Pane(s["id"], ob, "psql webapp", status="exited", exit_code=1, created=4 * 3600, activity=3600),
        ]
        df = os.path.join(HOME, "dotfiles")
        s = self.add_session("dotfiles", df, created=13 * 60, first=False)
        s["panes"].append(Pane(s["id"], df, None, bells=1, created=13 * 60, activity=200))

    def add_session(self, name, cwd, created=0, first=True):
        names = {x["name"] for x in self.sessions}
        base, n = name, 2
        while name in names:
            name = f"{base}-{n}"; n += 1
        s = {"id": rid("s_"), "name": name, "created": ago(created), "panes": []}
        if first:
            s["panes"].append(Pane(s["id"], cwd, created=0))
        self.sessions.append(s)
        return s

    def sess_json(self, s):
        clients = sum(1 for w, ps in self.attached.items() if any(p.id in ps for p in s["panes"]))
        return {"id": s["id"], "name": s["name"], "created_at": s["created"], "clients": clients,
                "panes": [p.to_json() for p in s["panes"]]}

    def all_panes(self):
        return {p.id: p for s in self.sessions for p in s["panes"]}

    async def send(self, w, obj):
        data = json.dumps(obj).encode()
        try:
            w.write(struct.pack(">I", len(data)) + data)
            await w.drain()
        except Exception:
            pass

    async def broadcast_sessions(self):
        msg = {"type": "sessions", "sessions": [self.sess_json(s) for s in self.sessions]}
        for w in list(self.subs):
            await self.send(w, msg)

    async def push_screen(self, pane, full=True, only_last=False):
        msg = pane.screen(full=full, only_last=only_last)
        for w, ps in list(self.attached.items()):
            if pane.id in ps:
                await self.send(w, msg)

    async def handle(self, r, w):
        self.attached[w] = set()
        try:
            while True:
                hdr = await r.readexactly(4)
                (n,) = struct.unpack(">I", hdr)
                msg = json.loads(await r.readexactly(n))
                await self.dispatch(w, msg)
        except (asyncio.IncompleteReadError, ConnectionResetError):
            pass
        finally:
            self.attached.pop(w, None)
            self.subs.discard(w)
            await self.broadcast_sessions()

    async def dispatch(self, w, m):
        t, mid = m.get("type"), m.get("id")
        reply = lambda o: self.send(w, {**o, "re": mid}) if mid is not None else asyncio.sleep(0)
        panes = self.all_panes()
        p = panes.get(m.get("pane_id"))
        if t == "hello":
            await reply({"type": "hello_ok", "version": 1, "pid": os.getpid(), "started_at": self.started,
                         "engine": "mock", "daemon_version": "0.0.0-mock"})
        elif t == "list":
            await reply({"type": "sessions", "sessions": [self.sess_json(s) for s in self.sessions]})
        elif t == "status":
            ps = list(panes.values())
            await reply({"type": "status", "pid": os.getpid(), "version": "0.0.0-mock", "started_at": self.started,
                         "socket": self.path, "engine": "mock",
                         "panes_running": sum(1 for x in ps if x.status == "running"),
                         "panes_exited": sum(1 for x in ps if x.status != "running"),
                         "sessions": len(self.sessions)})
        elif t == "subscribe":
            self.subs.add(w); await reply({"type": "ok"})
        elif t == "new_session":
            cwd = m.get("cwd") or HOME
            s = self.add_session(m.get("name") or os.path.basename(cwd.rstrip("/")) or "home", cwd)
            p0 = s["panes"][0]
            p0.cols, p0.rows = m.get("cols", 80), m.get("rows", 24)
            await reply({"type": "session_created", "session": self.sess_json(s)})
            await self.broadcast_sessions()
        elif t == "new_pane":
            s = next((x for x in self.sessions if x["id"] == m.get("session_id")), None)
            if not s:
                return await reply({"type": "error", "message": "no such session"})
            np = Pane(s["id"], m.get("cwd") or HOME)
            np.cols, np.rows = m.get("cols", 80), m.get("rows", 24)
            s["panes"].append(np)
            await reply({"type": "pane_created", "pane": np.to_json()})
            await self.broadcast_sessions()
        elif t == "rename_session":
            for s in self.sessions:
                if s["id"] == m.get("session_id"):
                    s["name"] = m.get("name", s["name"])
            await reply({"type": "ok"}); await self.broadcast_sessions()
        elif t in ("kill_pane", "kill_session"):
            for s in self.sessions:
                s["panes"] = [x for x in s["panes"] if x.id != m.get("pane_id")]
            if t == "kill_session":
                self.sessions = [s for s in self.sessions if s["id"] != m.get("session_id")]
            await reply({"type": "ok"}); await self.broadcast_sessions()
        elif t == "attach":
            if not p:
                return await reply({"type": "error", "message": "no such pane"})
            p.cols, p.rows = m.get("cols", p.cols), m.get("rows", p.rows)
            self.attached[w].add(p.id)
            await reply({"type": "ok"})
            await self.send(w, p.screen(full=True))
            await self.broadcast_sessions()
        elif t == "detach":
            self.attached[w].discard(m.get("pane_id"))
            await reply({"type": "ok"}); await self.broadcast_sessions()
        elif t == "resize":
            if p:
                p.cols, p.rows = m.get("cols", p.cols), m.get("rows", p.rows)
                await reply({"type": "ok"}); await self.push_screen(p)
        elif t in ("key", "input", "paste"):
            if not p or p.status != "running":
                return
            if t == "key":
                if m.get("action") == "release":
                    return
                k, text, mods = m.get("key"), m.get("text") or "", m.get("mods") or []
                if k == "Enter":
                    p.lines[-1].append((p.input, 0))
                    res = p.run(p.input)
                    p.prompt()
                    p.activity = now()
                    if res == "bell":
                        for w2 in list(self.attached):
                            await self.send(w2, {"type": "bell", "pane_id": p.id, "bell_count": p.bells})
                    await self.push_screen(p)
                    await self.broadcast_sessions()
                    return
                if k == "Backspace":
                    p.input = p.input[:-1]
                elif "ctrl" in mods and k == "KeyC":
                    p.lines[-1].append((p.input + "^C", 0)); p.prompt(); await self.push_screen(p); return
                elif "ctrl" in mods and k == "KeyL":
                    p.lines = []; p.prompt(); await self.push_screen(p); return
                else:
                    p.input += text
            elif t == "input":
                p.input += base64.b64decode(m.get("data", "")).decode("utf-8", "replace").replace("\r", "")
            else:
                p.input += m.get("text", "").replace("\n", " ")
            p.offset = 0
            await self.push_screen(p, full=False, only_last=True)
        elif t == "scroll":
            if p:
                n = m.get("lines", 0)
                maxoff = max(0, len(p.lines) - p.rows)
                p.offset = 0 if n == 0 else max(0, min(maxoff, p.offset - n))
                await self.push_screen(p)
        elif t == "shutdown":
            await reply({"type": "ok"})
            asyncio.get_running_loop().call_later(0.1, lambda: os._exit(0))
        else:
            await reply({"type": "error", "message": f"unknown type {t}"})


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--socket", default=os.environ.get("TEX_SOCKET"))
    ap.add_argument("--empty", action="store_true", help="start with no sessions (first-run UI)")
    a = ap.parse_args()
    if not a.socket:
        raise SystemExit("set --socket or $TEX_SOCKET (don't clobber the real daemon's socket)")
    if os.path.exists(a.socket):
        os.unlink(a.socket)
    d = Daemon(a.socket, a.empty)
    srv = await asyncio.start_unix_server(d.handle, path=a.socket)
    os.chmod(a.socket, 0o600)
    print(f"mock texd listening on {a.socket}", flush=True)
    async with srv:
        await srv.serve_forever()

if __name__ == "__main__":
    asyncio.run(main())
