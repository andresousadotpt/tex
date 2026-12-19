<p align="center">
  <img src="assets/logo/tex-icon.svg" width="128" height="128" alt="tex logo">
</p>

<h1 align="center">tex</h1>

<p align="center">A terminal multiplexer for macOS, built on libghostty.</p>

Quit the app and your shells keep running. `texd`, a small daemon, owns every pty and
holds each pane's screen in libghostty-vt. The app and the CLI are clients that attach
over a Unix socket.

<p align="center">
  <img src="docs/screenshots/split.png" width="880" alt="tex with two split panes and the session sidebar">
</p>

## Screenshots

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/main.png" alt="Main window: panes grouped by session, live status, texd footer"><br><sub><b>Sessions sidebar.</b> Panes grouped by session, with live status: running, exit code, bell, port.</sub></td>
    <td width="50%"><img src="docs/screenshots/palette.png" alt="Command palette searching sessions, panes and actions"><br><sub><b>⌘K palette.</b> Jump to any session or pane, or run an action.</sub></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/first-run.png" alt="First run screen with the tex icon"><br><sub><b>First run.</b> Start a session, or create one from any terminal with <code>tex new</code>.</sub></td>
    <td><img src="docs/screenshots/menu-bar.png" width="300" alt="Menu bar menu with texd status, versions and sessions"><br><sub><b>Menu bar.</b> texd status, socket, versions and sessions. tex can live here with no Dock icon.</sub></td>
  </tr>
</table>

<sub>Screenshots show the real app rendering demo session data.</sub>

## How it works

```
launchd
 └─ texd (tex daemon --foreground)      ← owns ptys + libghostty terminals
     ├─ zsh -l
     └─ pnpm dev
Tex.app  ──┐
tex attach ┴── ~/Library/Application Support/tex/tex.sock  (PROTOCOL.md)
```

| Path | What |
|---|---|
| `PROTOCOL.md` | Wire protocol shared by every component. Read this first. |
| `daemon/` | Go module: the `tex` binary (`tex daemon`, `tex ls`, `tex attach`, …). |
| `app/` | Swift package: `Tex.app` (AppKit), plus `scripts/bundle.sh` to build the `.app`. |
| `assets/logo/` | App icon and marks. |
| `design/` | Mockups the app follows: `tex-mockups.figcraft` (FigCraft source) + PNG exports. Update with `scripts/dev/sync-design.sh`. |
| `protocol/fixtures/` | Golden protocol messages that both the daemon and the app test against. |

## Install

```sh
brew install --cask andresousadotpt/tap/tex
```

Tex is not notarized, so macOS blocks its first launch. Open System Settings → Privacy &
Security and click **Open Anyway** once. After that, Tex updates itself: menu bar → **Check
for Updates…** (it also checks daily). An update replaces the app only; your running shells
keep going in the old `texd` until you restart it from the menu bar.

The cask also links the `tex` CLI into `/opt/homebrew/bin`. If you use MacTeX, that `tex`
may shadow TeX's `tex` command, depending on the order of your `PATH`.

### Full Disk Access (optional)

macOS asks on behalf of Tex whenever a command in one of your shells touches a protected
folder (Documents, Desktop, Downloads, iCloud Drive, external or network volumes), and some
places (Mail, other apps' data) just fail with "Operation not permitted". Giving Tex Full
Disk Access stops both. Tex offers this once at first launch, and you can do it any time
from Settings → General → **Full Disk Access**, which opens the right System Settings list
and shows a Tex icon you can drag into it. Tex never reads your files itself. If you start
`texd` from another terminal instead (`tex daemon`), that terminal's access applies.

## Build

```sh
make daemon     # → build/tex           (needs Go 1.26, Zig 0.17.1, CMake)
make app        # → build/Tex.app (CLI at Contents/Helpers/tex), then stops texd so a relaunch picks up the new one
make test       # daemon tests (+ swift test --package-path app)
make e2e        # throwaway daemon on a temp socket: new / ls / status / stop
make run        # build both and open the app
```

## CLI

```sh
tex new -s work            # create a session (and attach when run in a terminal)
tex ls                     # list sessions
tex attach work            # attach this terminal; detach with Ctrl-b d
tex kill work              # kill a session or a pane
tex daemon status | stop   # inspect or stop texd
```
