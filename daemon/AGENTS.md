# daemon/AGENTS.md

Go module `tex`: one binary, `tex`. It is both the daemon (`tex daemon`) and the CLI. This
file adds to the root `AGENTS.md` and doesn't repeat it.

## Layout
| Path | What |
|---|---|
| `cmd/tex` | `main`: calls `internal/cli`. |
| `internal/proto` | Go side of `PROTOCOL.md`: framing, message types, `SocketPath`, `LogPath`. |
| `internal/screen` | libghostty screen → `screen` events (runs, styles). Generates `protocol/fixtures/`. |
| `internal/pane` | pty + process per pane, keys, cwd via `proc_pidinfo` (cgo). `handoff.go`: freezing a pane for a restart, adopting it after, and saved screens. |
| `internal/server` | Socket listener (`listen.go`), peer check, request handling, login-env capture (`env.go`), saving/restoring sessions and agent resume records (`state.go`), restarting in place (`handoff.go`). |
| `internal/resume` | Builds an agent's resume command from its real process (ancestry, `kern.procargs2`) and the shell argv that runs it on restore. |
| `internal/agenthook` | Adds/removes tex's SessionStart hook in an agent's hook file (Claude Code `settings.json`, Codex `hooks.json`, an opencode TUI plugin file), keeping key order and following symlinks. |
| `internal/client` | Client used by the CLI (dial, call, attach). |
| `internal/cli` | Cobra commands: `ls`, `new`, `attach`, `kill`, `daemon [status|stop [--discard]|restart]`, `integrations [status|install|uninstall] <claude|codex|opencode>`, `version`, and the hidden `__internal agent-report` (run by hooks) and `__internal handoff-version` (run by a restarting daemon). |

## Commands (run from the repo root)
| Task | Command |
|---|---|
| Build `../build/tex` | `make -C daemon build` (`OUT=path`, `VERSION=x` optional) |
| Tests, as CI runs them | `GOFLAGS=-race make -C daemon test` |
| Vet | `make -C daemon vet` |
| Vulnerabilities | `make -C daemon vulncheck` (needs `govulncheck` installed; CI uses `scripts/ci/govulncheck.sh`) |
| Go with cgo by hand | `cd daemon && PKG_CONFIG_PATH=$(make -s print-pkg-config-path) CGO_ENABLED=1 go test ./internal/screen -run TestName` |
| Regenerate fixtures | `cd daemon && PKG_CONFIG_PATH=$(make -s print-pkg-config-path) go test ./internal/screen -run TestProtocolFixtures -update` |

`make test` checks `protocol/fixtures/` byte-for-byte, so after a protocol change it fails
until you regenerate them and review the diff.

## libghostty (cgo + Zig)
- The `go.mitchellh.com/libghostty` version pinned in `go.mod` decides the C library build.
  It is built with CMake + Zig 0.17.1 into `daemon/.build/libghostty-<version>/`, and the Zig
  caches live in `daemon/.build/` too (never `$HOME`). Bumping the module triggers a rebuild.
- The first build does a CMake git clone and a Zig fetch (network), about 1 min.
  `make -C daemon clean` deletes everything in `.build/`.
- If the build dir moves or is renamed, run `go clean -cache`. Cached cgo link flags
  still point at the old path and give "no such file … libghostty-vt.a".

## Sandbox
These need the sandbox disabled: the CMake git clone, `go get`/module downloads (TLS), and
the socket tests in `internal/cli` and `internal/server`, which bind Unix sockets. If only
the Go cache is blocked, `GOCACHE=$TMPDIR/tex-gocache` is enough.

## Rules for this module
- **Security-critical:**
  - `internal/server/listen.go`: dir `0700`, `flock` on `tex.lock`, socket `0600`.
  - `internal/server/secure.go`: the socket dir must be ours and not a symlink, only a
    stale socket is ever replaced, and `state.json` is restored only if it is a private
    regular file (`CheckPrivateFile`, called from `cli/daemon.go`). The log is `0600`.
  - `server.go` `peerAllowed`: the uid check.
  - Don't weaken them. Don't add a TCP listener. Mention any change to them in your summary.
- Restarting in place (`server/handoff.go`, PROTOCOL.md "Restarting texd") execs a new
  program with the same pid. Only the socket, the lock and the unlinked handoff file may
  stay open across exec: every other descriptor keeps `FD_CLOEXEC`, and a failed exec
  puts it back. The handoff file and saved screens hold pane contents and the login
  environment: never log them. The exec can't run inside `go test`; `make e2e` covers it.
- `state.json` (saved sessions) and resume records hold commands that can contain secrets.
  Never log them. Tests never touch the real `~/.claude`, `~/.codex` or `~/.config/opencode`; they pass temp paths.
- `internal/server/env.go` captures the user's login environment. Never log it or put
  it in test output. Tests set `TEX_SKIP_LOGIN_ENV=1`.
- Tests that start a daemon use a temp dir (`os.MkdirTemp`/`t.TempDir()`) for `TEX_SOCKET`
  and `TEX_LOG`, set `TEX_SKIP_LOGIN_ENV=1`, and stop it in cleanup. Keep socket paths short
  (104-byte limit), which is why tests use short `MkdirTemp` prefixes.
- The daemon detaches (`Setsid`) and outlives its parent. Kill panes by process group with
  SIGHUP, as `pane.Kill` does. Never signal processes you didn't start.
- The binary locates itself with `os.Executable()`. Never look up `tex` on `PATH`,
  because that can be TeX.
- Changing anything in `internal/proto` means following "Changing the protocol" in the root
  `AGENTS.md`.
