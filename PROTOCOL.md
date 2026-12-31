# tex wire protocol (v1)

This file is the contract between `texd` (Go daemon, `daemon/`) and every client:
the `tex` CLI (same Go binary) and `Tex.app` (Swift, `app/`). Change it only on purpose,
and update both sides together.

## Transport

- Unix domain socket, stream.
- Path: `$TEX_SOCKET` if set, else `~/Library/Application Support/tex/tex.sock`.
  Directory mode `0700`, socket mode `0600`. The daemon refuses peers whose uid differs
  from its own (`getpeereid`). It refuses to start if the socket directory is a symlink
  or is owned by another user, and tightens a looser directory mode to `0700`. It
  replaces a stale socket left by a dead daemon, but never a file that isn't a socket.
- The daemon log (`$TEX_LOG`, default `~/Library/Logs/tex/texd.log`) is mode `0600` in a
  `0700` directory when the daemon creates them; an existing log is tightened to `0600`.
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
- `name` (optional): a name the user gave the pane with `rename_pane`. Absent when
  unset. Clients show it instead of `title`; `title` keeps tracking the program.
- `cwd`: from OSC 7 if reported, else the process's cwd (`proc_pidinfo`).
- `resume` (optional): `{"agent":"claude","reported_at":"…"}` when a restart of the daemon
  would start that agent again in this pane (see "Saving and restoring"). Absent otherwise.
  It never carries the command, which can hold secrets.
- Ids are short random strings with a `s_` / `p_` prefix. Sessions are ordered by
  `created_at`. Panes are in the order the user gave them inside each session (see
  `move_panes`); a new pane goes at the end.

## Requests (client → daemon)

| type | fields | reply |
|---|---|---|
| `list` | – | `{"type":"sessions","sessions":[Session…]}` |
| `status` | – | `{"type":"status","pid","version","started_at","socket","engine","panes_running","panes_exited","sessions"}` |
| `new_session` | `name?`, `cwd?`, `command?` (argv) , `cols?`, `rows?` | `{"type":"session_created","session":Session}` (contains its first pane) |
| `new_pane` | `session_id`, `cwd?`, `command?`, `cols?`, `rows?` | `{"type":"pane_created","pane":Pane}` |
| `rename_session` | `session_id`, `name` | `{"type":"ok"}` |
| `rename_pane` | `pane_id`, `name?` (`""` or absent clears it) | `{"type":"ok"}` |
| `move_panes` | `pane_ids` (one or more, all in one session, in their new order), `session_id?` (the session they go to; absent = the one they are in), `before_pane_id?` (a pane of that session, not in `pane_ids`; absent = the end) | `{"type":"ok"}`; a `sessions` event follows if anything changed. See "Tab order" |
| `kill_pane` | `pane_id` | `{"type":"ok"}` (SIGHUP to the process group, then removes the pane) |
| `kill_session` | `session_id` | `{"type":"ok"}` |
| `close_pane` | `pane_id` | `{"type":"ok"}` (hides the pane; it can be reopened with `undo_close`, see "Closing and reopening") |
| `close_session` | `session_id` | `{"type":"ok"}` (hides the session and its panes, as `close_pane`) |
| `undo_close` | – | `{"type":"pane_created","pane":Pane}` or `{"type":"session_created","session":Session}`; an error if nothing can be reopened |
| `attach` | `pane_id`, `cols`, `rows` | `{"type":"ok"}` then a full `screen` event, then live updates |
| `detach` | `pane_id` | `{"type":"ok"}` |
| `resize` | `pane_id`, `cols`, `rows` | `{"type":"ok"}` (last writer wins in v1) |
| `input` | `pane_id`, `data` (base64 bytes, written to the pty as-is) | none |
| `key` | `pane_id`, `key`, `mods`, `text?`, `action` | none |
| `paste` | `pane_id`, `text` | none (bracketed paste applied if the program enabled it) |
| `scroll` | `pane_id`, `lines` (negative = up into scrollback, `0` = jump to bottom), `to?` (`"top"` / `"bottom"`), `prompts?` (move by shell prompts, negative = earlier), `wheel?` (the lines come from a mouse wheel or trackpad), `x?`, `y?` (with `wheel`: the cell under the pointer, 0-based), `mods?` (with `wheel`: as for `key`) | none, a `screen` event follows when the viewport moves |
| `find` | `pane_id`, `query` (`""` or absent ends find), `step?` (`"next"` = older, `"previous"` = newer), `index?` (select match *n*, 1-based, newest first) | none, a full `screen` event with `find` follows |
| `find_all` | `query` | `{"type":"find_results","query","results":[FindPaneMatch…]}` |
| `set_theme` | `theme`: `{"fg","bg","cursor","palette":[16 × "#RRGGBB"]}` | `{"type":"ok"}`; every pane (and every pane created later) uses these terminal colours, and attached clients get a full `screen` event |
| `subscribe` | – | `{"type":"ok"}`; afterwards the client receives `sessions` events on any change |
| `agent_report` | `pane_id`, `agent` (`"claude"`, `"codex"`, `"opencode"`), `agent_session_id`, `cwd` (absolute) | `{"type":"ok"}`; sent by an agent's hook, see "Saving and restoring" |
| `shutdown` | `discard?` | `{"type":"ok"}`, then the daemon saves its sessions (or, with `discard: true`, deletes the saved ones), SIGHUPs every pane and exits |
| `restart` | `binary?` (absolute path of the tex binary to run; default: the daemon's own executable) | `{"type":"ok"}` once `binary` passed its check, then the daemon replaces its program in place and every pane keeps running; an error (and no change) if it can't. See "Restarting texd" |

`new_session` defaults: `name` = a random `adjective-noun` pair such as `polished-savanna` (dedupe with `-2`, `-3`…),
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
  Shift and option count as used up by typing `text`, so nvim gets ⇧; as `:` and not as "shift + ;".
- `action`: `"press"` | `"repeat"` | `"release"`.

If the daemon cannot encode a key it falls back to writing `text` as UTF-8.

Unless the program has turned on xterm modifyOtherKeys (state 2) or the kitty keyboard
protocol, the daemon never sends `CSI 27 ; mods ; code ~`. It sends the key's legacy bytes
instead, with an ESC prefix when alt is held: ⇧↵ and ⌃↵ send `\r`, ⇧⎋ sends ESC. Shells
that never asked for those sequences would otherwise print their tail (`;2;13~`).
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
- `l` (optional) on a run is the OSC 8 hyperlink target (URI, as the program wrote it) of
  every cell in the run. Runs split where the target changes. URIs longer than 2048 bytes
  are left out. Clients decide whether and how to open them; the daemon never does.
- `styles` holds only the ids used in this message; ids are stable for a connection, so
  clients can cache them. Style fields (all optional): `fg`, `bg` (`"#RRGGBB"`, palette
  already resolved by the daemon), `b` bold, `d` dim, `i` italic, `u` underline
  (`1` single, `2` double, `3` curly), `x` strikethrough, `inv` inverse (already applied to
  fg/bg by the daemon; informational), `blink`.
- `scrollback.offset` > 0 means the viewport is scrolled up that many lines.
- `find` (optional) is present in every `screen` event for a pane while find is active
  on it, and absent otherwise: `{"query","total","selected","matches":[{"y","x","w","sel"?}]}`.
  `selected` is 1-based (`0` = none). `matches` are the visible matches as row
  segments (`w` cells from column `x` of viewport row `y`); `sel: true` marks the
  selected match.

### Other events
| type | fields | meaning |
|---|---|---|
| `title` | `pane_id`, `title` | title changed |
| `bell` | `pane_id`, `bell_count` | BEL received |
| `pane_exited` | `pane_id`, `exit_code` | process ended; the pane stays listed |
| `sessions` | `sessions` | pushed to subscribers whenever sessions/panes change (debounced 100 ms) |
| `cwd` | `pane_id`, `cwd` | OSC 7 cwd changed |

### Find

```json
FindPaneMatch = {"pane_id":"p_91c2","session_id":"s_7f3a","total":3,
                 "lines":[{"index":1,"text":"~/repos/personal/tex","x":17,"w":3}]}
```
- Matching is byte-for-byte except that ASCII letters ignore case. It covers the
  screen and the scrollback.
- `find` state belongs to the pane, so every client attached to it sees the same
  query and selection (last writer wins, as with `resize`). A new query selects the
  newest match; selecting a match scrolls the viewport to it only if it is off screen.
  The daemon keeps the count and highlights up to date as output arrives.
- `find_all` searches every pane once and doesn't change any pane's find state.
  `results` lists only panes with matches, in session and pane order. `lines` holds
  the lines of the pane's newest 5 matches: `index` is the match number to pass to
  `find`, and the match covers `w` cells from column `x` of `text` (soft-wrapped lines
  are joined; `text` is cut at 240 characters).
- `scroll` with `prompts` needs the shell to mark prompts with OSC 133 (shell
  integration). Without the marks the viewport doesn't move.
- `scroll` with `wheel` goes where a terminal sends the wheel, as Ghostty does:
  1. The program turned on mouse tracking (DECSET 9/1000/1002/1003): it gets one
     wheel-button press per line (button 4 up, 5 down) at `x`,`y`, in the format it
     asked for (SGR, UTF-8, URxvt, X10).
  2. Otherwise, on the alternate screen with alternate scroll mode (DECSET 1007, on by
     default): it gets one ↑ or ↓ key per line (`ESC O A`/`B` in cursor keys mode,
     `ESC [ A`/`B` otherwise). This is how `less`, `man` and pagers scroll.
  3. Otherwise the viewport scrolls, as without `wheel`.
  In cases 1 and 2 the viewport doesn't move and no `screen` event follows the request
  itself. Clients send plain `scroll` (no `wheel`) to always move the viewport.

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
- Not in v1: mouse input other than the wheel (`scroll` with `wheel`), Kitty graphics, OSC 52 clipboard. The pixel size
  reported to programs is fixed at 8×16 per cell (proposal: optional `cell_w`/`cell_h` on
  `attach`/`resize`).

### Closing and reopening

- `close_pane` / `close_session` don't stop anything at once. The pane (or the session with
  all its panes) disappears from `list` and `sessions` events, attached clients are
  detached, and requests naming it fail with "no pane" / "no session", but the process
  keeps running and its output keeps being processed.
- Closed items go on one daemon-wide stack (not per connection, so it survives an app
  restart). It holds at most 20 items; pushing a 21st kills the oldest. Each item is
  killed (SIGHUP, exactly as `kill_pane`) 10 minutes after it was closed, unless it was
  reopened first.
- `undo_close` reopens the newest item on the stack. A pane goes back into its session at
  its old index in the session's order; if its session is gone, the
  session is recreated with its old id, name and `created_at`. A session comes back with
  its old id and panes. Ids never change. A reopened name that is taken meanwhile is
  deduped like `new_session` names. The reply is `pane_created` or `session_created`.
- A closed pane whose process exits is still reopened (status `exited`). Its
  `pane_exited` event goes to nobody, since no client is attached and it isn't listed.
- Closing the last pane of a session hides the session too; reopening the pane brings it back.
- `status` counts listed panes and sessions only, not closed ones.
- `shutdown` kills closed items too. `kill_pane` / `kill_session` still kill at once and
  don't touch the stack.

### Tab order

- A session's panes are listed in one order, which the daemon owns so that every client
  shows the same order. Clients show each pane (or each split group of panes) as a tab in
  that order.
- `move_panes` takes `pane_ids` out of the order and puts them back together, in the
  order given, just before `before_pane_id`, or at the end. A client moves a split tab by
  passing all its panes.
- With a `session_id` other than their own, the panes move to that session. They keep
  their ids, programs, screens and scrollback, attached clients stay attached, and
  `session_id` in their `Pane` objects changes. A session whose last panes moved away is
  removed, as when its last pane is killed. A program that is already running keeps the
  `TEX_SESSION` it started with. Split layouts are the clients' own: a client moving a
  split tab carries its layout over itself.
- The order is saved with the sessions and survives a restart of texd (both a restore
  from `state.json` and an in-place restart).

### Saving and restoring

- The daemon saves every listed session and pane to `state.json` next to the socket
  (mode `0600`, in the `0700` socket directory) within about 0.5 s of any change: ids,
  names, `created_at`, each pane's `cwd`, `command`, size, and its resume record. Closed
  (hidden) items are not saved.
- The last save before the daemon stops (`shutdown`, SIGTERM) or restarts also holds each
  pane's screen and scrollback as text with colours and styles (`screen`, VT sequences,
  base64; no modes or cursor). A restored pane shows it above the output of its new
  process, which starts on a fresh line below. The saves while running leave it out,
  so a daemon that crashes or is killed (SIGKILL) restores panes without their text.
- At start, before it accepts connections, the daemon restores that file: every session
  and pane comes back with its old ids, names and order, as a new process running the
  pane's `command` in its last `cwd` (or `$HOME` if that is gone). Clients keyed by id,
  such as the app's split layouts, find their panes again. A pane that can't start is
  skipped. A file the daemon can't read is renamed `state.json.unreadable`, and the
  daemon starts empty. A file another user could have written or read (not a regular
  file, a symlink, owned by another uid, or any group/other mode bit) is never restored,
  because it holds commands the daemon runs: it is renamed `state.json.insecure`, and
  the daemon starts empty.
- Pane commands and resume records are saved as they are, so a secret passed on a
  command line ends up in `state.json` (mode `0600`). Don't pass secrets that way.
- `shutdown` saves one last time and then stops saving, so panes dying during shutdown
  don't change what is restored. SIGTERM (as at logout) does the same. `shutdown` with
  `discard: true` (`tex daemon stop --discard`) deletes the file instead. `kill_pane` and
  `kill_session` remove panes from the next save.

**Agent resume.** A coding agent's hook tells the daemon which conversation runs in a
pane, so a restart starts the agent again in the same conversation.
- `tex integrations install <agent>` adds a `SessionStart` hook for the agent: Claude Code's
  `settings.json` (`$CLAUDE_CONFIG_DIR` or `~/.claude`), or Codex's `hooks.json` (`$CODEX_HOME`
  or `~/.codex`). Both use the same format. For opencode 2 it writes a TUI plugin,
  `plugins/tex/tui.ts` in its config dir (`$OPENCODE_CONFIG_DIR`, else
  `$XDG_CONFIG_HOME/opencode` or `~/.config/opencode`). The plugin runs inside the `opencode`
  process in the pane and reports the session the TUI shows whenever it changes (a session
  exists once it has had a prompt). In a tex pane the hook runs
  `$TEX_CLI __internal agent-report <agent>`, which reads the hook's JSON (`session_id`,
  `cwd`) and sends `agent_report`. Outside tex it does nothing. It never prints, because
  agents show a SessionStart hook's output to the model. Codex runs a new hook only after
  the user trusts it once (`/hooks` in Codex). A Codex TUI attached to Codex's shared
  background server may run hooks outside the pane; such a report fails the ancestry check
  below and is dropped (`codex --no-daemon` avoids that).
- The daemon doesn't take the report's word for the command. It takes the reporting
  process from the socket (`LOCAL_PEERPID`), walks up to the agent's process (`claude`,
  or a script named `claude` run by node/bun/deno), checks that the pane's process is
  one of its ancestors, and reads the agent's real argv and environment
  (`kern.procargs2`). It builds the resume command from a fixed rule per agent and adds back
  only the flags on the rule's list, plus one environment variable:
  - claude: `claude --resume <id> [flags]`; flags such as `--model`, `--permission-mode`,
    `--dangerously-skip-permissions`, `--add-dir`, `--settings`, `--mcp-config`;
    `CLAUDE_CONFIG_DIR`. `-p`/`--print` runs are one-shot.
  - codex: `codex resume [flags] <id>`; flags such as `-m`, `-p`/`--profile`, `-s`, `-a`,
    `-c`, `--yolo`, `--dangerously-bypass-approvals-and-sandbox`, `--add-dir`, `--no-daemon`;
    `CODEX_HOME`. Subcommands other than the TUI (`exec`, `review`, …) are one-shot.
  - opencode: `opencode -s <id> [flags]`; flags `--auto`, `--standalone`, `--server`, `--yolo`,
    `--dangerously-skip-permissions` (and opencode 1's `-m`, `--agent`); `OPENCODE_CONFIG_DIR`.
    Every subcommand (`run`, `serve`, …) is one-shot. The id must look like `ses_…`.

  A prompt, subcommands and any other flags are dropped. Claude and Codex session ids
  must be UUIDs. A bare program name
  is replaced by its absolute path only if the agent's own `PATH` (absolute entries)
  finds the running executable first. A one-shot run is accepted and ignored.
- One record per pane: a newer report replaces it, except one from an agent started by
  the recorded agent (a nested run). A record is dropped 3 s after its agent's process
  exits, so quitting the agent stops it from coming back, while an agent killed at logout
  a moment before the daemon is still saved.
- A restored pane whose `command` is zsh, bash or fish and that has a record starts
  `<shell> -l -i -c '"$@"; exec "$0" -l' <shell> [/usr/bin/env VAR=…] <command…>` (fish:
  the same with fish quoting) in the record's `cwd`. The interactive shell sets up `PATH`
  from the user's rc files, runs the agent, and becomes the normal login shell when the
  agent exits. The pane still lists its original `command`. The restored record shows in
  `resume` until the agent reports again; if it never does, it is dropped after 2 min.
- The daemon never logs commands or environments from records.

### Restarting texd

`restart` (`tex daemon restart`, the app's "Restart texd…") swaps the daemon's program,
for example for the one an app update installed, without ending any pane.
- Before it answers, the daemon resolves `binary` (symlinks followed), requires a regular
  executable file, and runs `<binary> __internal handoff-version` (5 s limit,
  `TEX_SPAWNED_BY=texd` set, so the app refuses to start if the path names it). The output
  must be the handoff format this daemon writes (`1`). Otherwise the reply is an error and
  nothing changes. A client that gets an error (or `unknown type restart` from an older
  daemon) can fall back to `shutdown` and a new start, which ends the panes' processes.
- Then the daemon stops accepting connections (the socket stays bound, so new
  connections wait in its backlog), parks each pane's pty reader between two reads,
  writes what is queued for each pty, and records each pane: its pty descriptor, pid,
  status, names, title, cwd, size, and its screens as VT sequences that rebuild them
  (scrollback, styles, modes, cursor; the alternate screen too while a full-screen
  program shows it). It saves `state.json` with screens, closes every client connection,
  and calls `execve` on `binary` with `daemon --foreground`, keeping open only the socket,
  the lock file (so the `flock` stays held) and an unlinked `0600` handoff file in the
  socket directory, whose descriptor it passes in `TEX_HANDOFF_FD`. While it does this,
  requests are answered with the error "texd is restarting".
- The pid doesn't change, so every pane process stays the daemon's child and its pty
  stays open. The program's output during the swap waits in the pty, so none is lost.
  The new program reads the handoff file, takes the socket and lock, rebuilds each pane
  from its record, and starts accepting. Sessions, panes, ids, names, the closed stack
  (with each item's remaining time), agent resume records and the theme carry over. The
  new program keeps the login environment the old one captured.
- Clients see their connection close and reconnect as after any disconnect; `hello`
  reports the same `pid`, a new `started_at` and the new `daemon_version`.
- If the exec fails, the daemon puts everything back and keeps running. If the new
  program can't read the handoff, it exits, the panes' processes end, and the next start
  restores `state.json` (with screens).
- The socket directory, socket and lock keep their modes and owner, the peer uid check is
  unchanged, and no other listener is opened. The handoff file holds pane contents and
  the login environment; it is unlinked before the exec and never logged.

## Contract tests

`protocol/fixtures/{requests,replies,events}/*.json` holds one canonical message per type,
generated by the daemon's real encoder from a real libghostty terminal and checked
byte-for-byte by `make test`. Regenerate with
`go test ./internal/screen -run TestProtocolFixtures -update` (in `daemon/`). The app's
tests decode every fixture. Any protocol change updates this file, the fixtures, and both
sides in the same change.

## Environment given to each pane

`TERM=xterm-256color`, `COLORTERM=truecolor`, `TERM_PROGRAM=tex`,
`TEX_SOCKET=<socket path>`, `TEX_PANE=<pane id>`, `TEX_SESSION=<session id>` (the session it started in; `move_panes` doesn't change it),
`TEX_CLI=<absolute path of the daemon's own tex binary>` (for agent hooks; never look `tex`
up on `PATH`, which can be TeX), plus the
daemon's own environment (which it captured from the login shell at startup with
`$SHELL -l -c env`, so PATH matches what the user has in Terminal).

## Theme (v1, owned by the daemon)

The daemon resolves colours, so the theme lives there. It starts with the default below;
a client can replace it with `set_theme` (the app sends its chosen theme after every
`hello`). The theme is daemon-wide and is not saved across daemon restarts.

Default fg `#C9CCD4`, bg `#0D0E11`, cursor `#FF7A1F`, 16-colour palette:
`#1C1E24 #E5534B #6FCF97 #F2C14A #79C0FF #D2A8FF #56D4DD #C9CCD4`
`#4B5060 #FF7B72 #7EE787 #FFD580 #A5D6FF #E2C5FF #8AE9F0 #F2F3F6`.
