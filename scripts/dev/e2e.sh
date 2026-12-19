#!/usr/bin/env bash
# End-to-end check: starts a throwaway tex daemon, creates a session, checks that
# the pane runs and exits, kills the session, and stops the daemon.
#
#   make e2e                    # uses build/tex (build it first: make daemon)
#   TEX_BIN=/path/to/tex scripts/dev/e2e.sh
#
# Isolation: TEX_SOCKET, TEX_LOG and HOME all point into a fresh temp dir, so the
# user's real daemon, socket and log are never touched. Needs Unix-socket bind,
# so in a sandboxed agent shell run it unsandboxed.
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
bin="${TEX_BIN:-$repo/build/tex}"
if [[ ! -x "$bin" ]]; then
  echo "e2e: no tex binary at $bin. Run 'make daemon' first (or set TEX_BIN)." >&2
  exit 2
fi
bin="$(cd "$(dirname "$bin")" && pwd)/$(basename "$bin")"

# The real default socket, resolved before HOME is replaced.
real_socket="$HOME/Library/Application Support/tex/tex.sock"

t="$(mktemp -d "${TMPDIR:-/tmp}/tex-e2e.XXXXXX")"
t="$(cd "$t" && pwd -P)"
export TEX_SOCKET="$t/s"
export TEX_LOG="$t/texd.log"
export HOME="$t/home"
export TEX_BIN="$bin"
export TEX_SKIP_LOGIN_ENV=1   # don't capture the user's login-shell environment
mkdir -p "$HOME"

# Guard: never run against the real socket (macOS sun_path is 104 bytes, keep it short).
if [[ "$TEX_SOCKET" == "$real_socket" || "$TEX_SOCKET" == *"/Library/Application Support/tex/"* ]]; then
  echo "e2e: refusing to use the real tex socket ($TEX_SOCKET)" >&2
  rm -rf "$t"
  exit 1
fi
if (( ${#TEX_SOCKET} > 100 )); then
  echo "e2e: socket path too long for macOS (${#TEX_SOCKET} bytes): $TEX_SOCKET" >&2
  rm -rf "$t"
  exit 1
fi

daemon_pid=""
cleanup() {
  local rc=$?
  "$bin" daemon stop >/dev/null 2>&1 || true
  if [[ -n "$daemon_pid" ]] && kill -0 "$daemon_pid" 2>/dev/null; then
    sleep 1
    kill "$daemon_pid" 2>/dev/null || true   # only the PID this script started
  fi
  if (( rc != 0 )) && [[ -f "$TEX_LOG" ]]; then
    echo "--- texd.log (last 20 lines) ---" >&2
    tail -n 20 "$TEX_LOG" >&2 || true
  fi
  rm -rf "$t"
  exit "$rc"
}
trap cleanup EXIT INT TERM

fail() { echo "e2e: FAIL: $*" >&2; exit 1; }
step() { echo "e2e: $*"; }

step "starting daemon on $TEX_SOCKET"
"$bin" daemon

status="$("$bin" daemon status)" || fail "daemon status after start"
daemon_pid="$(awk '$1 == "pid:" {print $2}' <<<"$status")"
[[ -n "$daemon_pid" ]] || fail "no pid in 'tex daemon status': $status"
grep -q "socket:.*$TEX_SOCKET" <<<"$status" || fail "daemon reports another socket: $status"
step "daemon running, pid $daemon_pid"

step "creating session e2e"
"$bin" new -d -s e2e -c "$t" -- /bin/sh -c 'sleep 1; exit 7' >/dev/null \
  || fail "tex new"
grep -q '^e2e[[:space:]]' <<<"$("$bin" ls)" || fail "session e2e not listed"

step "waiting for the pane to exit"
for _ in $(seq 1 50); do
  if grep -q 'exited(7)' <<<"$("$bin" ls -p)"; then break; fi
  sleep 0.1
done
grep -q 'exited(7)' <<<"$("$bin" ls -p)" || fail "pane did not report exited(7): $("$bin" ls -p)"

step "killing session e2e"
"$bin" kill e2e >/dev/null || fail "tex kill e2e"
if grep -q '^e2e[[:space:]]' <<<"$("$bin" ls)"; then fail "session e2e still listed"; fi

step "stopping daemon"
"$bin" daemon stop >/dev/null || fail "tex daemon stop"
if "$bin" daemon status >/dev/null 2>&1; then fail "daemon still running after stop"; fi
for _ in $(seq 1 50); do kill -0 "$daemon_pid" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$daemon_pid" 2>/dev/null; then fail "daemon pid $daemon_pid still alive"; fi
if [[ -e "$real_socket" ]]; then step "note: real socket exists (untouched)"; fi

echo "e2e OK"
