# tex wire protocol (v1)

This file is the contract between `texd` (Go daemon, `daemon/`) and every client:
the `tex` CLI (same Go binary) and `Tex.app` (Swift, `app/`). Change it only on purpose,
and update both sides together.

## Transport

- Unix domain socket, stream.
- Path: `$TEX_SOCKET` if set, else `~/Library/Application Support/tex/tex.sock`.
  Directory mode `0700`, socket mode `0600`. The daemon refuses peers whose uid differs
  from its own (`getpeereid`).
- Framing: every message is a **4-byte big-endian unsigned length** followed by that many
  bytes of **UTF-8 JSON** (one object). Max frame 16 MiB.
- Every object has a `"type"` string. Requests may carry `"id"` (integer, chosen by the
  client). Replies to a request carry `"re": <id>`. Events pushed by the daemon have no `re`.
- Unknown `type` → `{"type":"error","re":id,"message":"..."}`. Unknown fields are ignored
  (both directions), so either side can add optional fields without breaking the other.

## Starting the daemon

- A client first tries to connect. If that fails (no file / ECONNREFUSED) it runs
  `tex daemon` and waits (poll connect every 50 ms, up to 5 s).
- `tex daemon` re-execs itself as `tex daemon --foreground` with `Setsid: true`, stdin from
  `/dev/null`, stdout/stderr appended to the log file, waits until the socket accepts,
  then exits 0. The detached child is reparented to launchd, so quitting the app or
  closing the terminal that started it never stops it.
- Log file: `$TEX_LOG` if set, else `~/Library/Logs/tex/texd.log`. Tests and throwaway
  daemons must set both `TEX_SOCKET` and `TEX_LOG` so they never touch the real ones.
- Locating the binary (app): `$TEX_BIN`, else `Tex.app/Contents/Helpers/tex`. There is
  **no** bare `tex`-on-`PATH` fallback: on many Macs `tex` is TeX. The CLI starts the
  daemon by re-executing itself (`os.Executable()`).
- **Never** look for the CLI next to the app executable: macOS filesystems are
  case-insensitive, so `MacOS/tex` *is* `MacOS/Tex` (the app itself). This caused a
  fork bomb once. Before spawning, the app must check that the resolved binary is not its
  own executable (compare `realpath` and inode), and refuse otherwise.
- Spawn guard: the app spawns the daemon **at most once per launch** (plus one retry
  after a crash, at least 5 s later), runs it with `TEX_SPAWNED_BY=app` in the
  environment, and exits immediately with an error if it is itself started with
  `TEX_SPAWNED_BY` set. A failed spawn shows an error state; it never loops.
- A single-instance lock (`flock` on `tex.lock` next to the socket) stops two daemons.

## Handshake

First message on every connection, client → daemon:

```json
{"type":"hello","id":1,"version":1,"client":"app"}
```
`client` is `"app"` or `"cli"`. Reply:
```json
{"type":"hello_ok","re":1,"version":1,"pid":5945,"started_at":"2026-12-19T00:41:07Z",
 "engine":"libghostty-vt 1.0.0","daemon_version":"0.1.0"}
```

## Data model

```json
Session = {"id":"s_7f3a","name":"tex","created_at":"…","clients":1,"panes":[Pane…]}
Pane    = {"id":"p_91c2","session_id":"s_7f3a","title":"zsh ~/repos/personal/tex",
           "cwd":"/Users/…/tex","command":["/bin/zsh","-l"],"pid":48211,
           "status":"running","exit_code":null,"bell_count":0,
           "cols":120,"rows":40,"created_at":"…","last_activity":"…"}
```
- `status`: `"running"` | `"exited"`. Exited panes stay listed (showing `exit_code`)
  until killed.
- `title`: OSC 0/2 title if the program set one, else `"<process> <cwd with ~>"`.
- `cwd`: from OSC 7 if reported, else the process's cwd (`proc_pidinfo`).
- Ids are short random strings with a `s_` / `p_` prefix. Sessions are ordered by
  `created_at`, panes by `created_at` inside each session.

## Requests (client → daemon)

| type | fields | reply |
|---|---|---|
| `list` | – | `{"type":"sessions","sessions":[Session…]}` |
| `status` | – | `{"type":"status","pid","version","started_at","socket","engine","panes_running","panes_exited","sessions"}` |
| `new_session` | `name?`, `cwd?`, `command?` (argv) , `cols?`, `rows?` | `{"type":"session_created","session":Session}` (contains its first pane) |
| `new_pane` | `session_id`, `cwd?`, `command?`, `cols?`, `rows?` | `{"type":"pane_created","pane":Pane}` |
| `rename_session` | `session_id`, `name` | `{"type":"ok"}` |
| `kill_pane` | `pane_id` | `{"type":"ok"}` (SIGHUP to the process group, then removes the pane) |
| `kill_session` | `session_id` | `{"type":"ok"}` |
| `attach` | `pane_id`, `cols`, `rows` | `{"type":"ok"}` then a full `screen` event, then live updates |
| `detach` | `pane_id` | `{"type":"ok"}` |
| `resize` | `pane_id`, `cols`, `rows` | `{"type":"ok"}` (last writer wins in v1) |
| `input` | `pane_id`, `data` (base64 bytes, written to the pty as-is) | none |
| `key` | `pane_id`, `key`, `mods`, `text?`, `action` | none |
| `paste` | `pane_id`, `text` | none (bracketed paste applied if the program enabled it) |
| `scroll` | `pane_id`, `lines` (negative = up into scrollback, `0` = jump to bottom) | none, a `screen` event follows |
| `subscribe` | – | `{"type":"ok"}`; afterwards the client receives `sessions` events on any change |
| `shutdown` | – | `{"type":"ok"}`, then SIGHUP to every pane and the daemon exits |

`new_session` defaults: `name` = basename of `cwd` (dedupe with `-2`, `-3`…),
`cwd` = `$HOME`, `command` = `[$SHELL, "-l"]`, size 80×24.

### Keys

`key` lets the daemon encode keys with libghostty's key encoder, so the result follows
the program's current modes (application cursor keys, kitty keyboard protocol, etc.).
- `key`: W3C `KeyboardEvent.code`-style names: `"KeyA"`…`"KeyZ"`, `"Digit0"`…,
  `"Enter"`, `"Tab"`, `"Backspace"`, `"Escape"`, `"Space"`, `"ArrowUp"`/`Down`/`Left`/`Right`,
  `"Home"`, `"End"`, `"PageUp"`, `"PageDown"`, `"Delete"`, `"Insert"`, `"F1"`…`"F12"`,
  punctuation (`"Minus"`, `"Equal"`, `"BracketLeft"`, `"BracketRight"`, `"Backslash"`,
  `"Semicolon"`, `"Quote"`, `"Backquote"`, `"Comma"`, `"Period"`, `"Slash"`).
- `mods`: array of `"shift"`, `"ctrl"`, `"alt"`, `"super"`.
- `text`: the characters the key produced with the current keyboard layout (may be empty).
- `action`: `"press"` | `"repeat"` | `"release"`.

If the daemon cannot encode a key it falls back to writing `text` as UTF-8.
Clients may always use `input` for raw bytes instead (the CLI `attach` does, since it
already receives encoded bytes from the outer terminal).

## Events (daemon → client)

### `screen`
Sent for each attached pane: a full snapshot right after `attach`, `resize` and
`scroll`, and dirty-row updates after output (coalesced, at most every 16 ms per pane).

```json
{"type":"screen","pane_id":"p_91c2","full":true,"cols":120,"rows":40,
 "colors":{"fg":"#C9CCD4","bg":"#0D0E11","cursor":"#FF7A1F"},
 "cursor":{"x":2,"y":17,"visible":true,"style":"bar","blink":true},
 "scrollback":{"offset":0,"total":1532},
 "styles":{"0":{},"3":{"fg":"#6FCF97","b":true}},
 "lines":[{"y":0,"runs":[{"t":"~/repos/personal/tex","s":3,"w":1},{"t":"  ","s":0,"w":1}]}]}
```
- `full: true` → client clears the grid and applies every row in `lines`.
  `full: false` → only the listed rows changed; others keep their content.
- A row in `lines` replaces that whole row. Missing cells at the end are blank with style 0.
- `runs` are left-to-right; a run is text in one style where every grapheme has the same
  cell width `w` (1 or 2). Draw grapheme *i* of a run at column `x0 + i*w`, where `x0` is
  the column where the run starts (sum of the previous runs' `graphemeCount*w`).
- `styles` holds only the ids used in this message; ids are stable for a connection, so
  clients can cache them. Style fields (all optional): `fg`, `bg` (`"#RRGGBB"`, palette
  already resolved by the daemon), `b` bold, `d` dim, `i` italic, `u` underline
  (`1` single, `2` double, `3` curly), `x` strikethrough, `inv` inverse (already applied to
  fg/bg by the daemon; informational), `blink`.
- `scrollback.offset` > 0 means the viewport is scrolled up that many lines.

### Other events
| type | fields | meaning |
|---|---|---|
| `title` | `pane_id`, `title` | title changed |
| `bell` | `pane_id`, `bell_count` | BEL received |
| `pane_exited` | `pane_id`, `exit_code` | process ended; the pane stays listed |
| `sessions` | `sessions` | pushed to subscribers whenever sessions/panes change (debounced 100 ms) |
| `cwd` | `pane_id`, `cwd` | OSC 7 cwd changed |

## Behaviour details (v1, as implemented)

- `new_session.name` is deduped (`demo` → `demo-2`) whether it was given or defaulted.
- Killing the last pane of a session removes the session.
- `subscribe` replies `ok` and then immediately sends one `sessions` event.
- `pane_exited` goes to clients attached to that pane **and** to subscribers.
- `title` is also sent when the default title changes (foreground process or cwd,
  polled every second). `cwd` is sent only for OSC 7.
- `scrollback.total` = lines above the viewport; `offset` = lines scrolled up from the
  bottom (0 = live).
- `input`, `key` and `paste` snap the viewport back to the bottom.
- Errors for requests that have no reply (`input`, `key`, `paste`, `scroll` on an unknown
  pane) arrive as `{"type":"error","message":…}` without `re`.
- Not in v1: mouse input, Kitty graphics, OSC 52 clipboard, hyperlinks. The pixel size
  reported to programs is fixed at 8×16 per cell (proposal: optional `cell_w`/`cell_h` on
  `attach`/`resize`).

## Contract tests

`protocol/fixtures/{requests,replies,events}/*.json` holds one canonical message per type,
generated by the daemon's real encoder from a real libghostty terminal and checked
byte-for-byte by `make test`. Regenerate with
`go test ./internal/screen -run TestProtocolFixtures -update` (in `daemon/`). The app's
tests decode every fixture. Any protocol change updates this file, the fixtures, and both
sides in the same change.

## Environment given to each pane

`TERM=xterm-256color`, `COLORTERM=truecolor`, `TERM_PROGRAM=tex`,
`TEX_SOCKET=<socket path>`, `TEX_PANE=<pane id>`, `TEX_SESSION=<session id>`, plus the
daemon's own environment (which it captured from the login shell at startup with
`$SHELL -l -c env`, so PATH matches what the user has in Terminal).

## Theme (v1, owned by the daemon)

Default fg `#C9CCD4`, bg `#0D0E11`, cursor `#FF7A1F`, 16-colour palette:
`#1C1E24 #E5534B #6FCF97 #F2C14A #79C0FF #D2A8FF #56D4DD #C9CCD4`
`#4B5060 #FF7B72 #7EE787 #FFD580 #A5D6FF #E2C5FF #8AE9F0 #F2F3F6`.
