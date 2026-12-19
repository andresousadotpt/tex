#!/bin/bash
# The ONLY supported way to launch the app during development/testing.
#
#   app/scripts/safe-run.sh [-t seconds] [-a app-binary] [-m] [-s "sec:name[,sec:name…]"]
#
#   -t  run time before everything is torn down (default 20, max 60)
#   -a  app binary (default: build/Tex.app/Contents/MacOS/Tex, else app/.build/debug/TexApp)
#   -m  use app/scripts/mock_texd.py instead of the real daemon (build/tex); with
#       TEX_MOCK_EMPTY=1 the mock starts with no sessions (first-run screen)
#   -s  window screenshots: at <sec> seconds save build/screens/<name>.png
#   -g  guard check: launch with TEX_SPAWNED_BY set and expect the app to exit 64 at once
#   env TEX_UI_DEMO is passed through (see main.swift runDemo). Its `snapshot:<name>` step makes
#   the app draw its own window to build/screens/<name>.png: no Screen Recording permission
#   or prompt, unlike -s (screencapture), which is still needed for menus.
#
# Guarantees: refuses to start if an app instance is already running; leaves processes that
# were already running (e.g. the owner's own texd on the real socket) alone and excludes them
# from every count; isolates TEX_SOCKET/TEX_LOG in a temp dir; runs the app in its own process
# group; kills the group if more than 3 of *its* processes ever exist; always stops its daemon
# and verifies that nothing it started is left running.
set -uo pipefail

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
PATTERN="^($REPO/app/.build/|$REPO/build/)"
TIMEOUT=20
APP_BIN=""
MOCK=0
SNAPS=""
GUARD=0

while getopts "t:a:ms:g" opt; do
  case $opt in
    t) TIMEOUT=$OPTARG ;;
    a) APP_BIN=$OPTARG ;;
    m) MOCK=1 ;;
    s) SNAPS=$OPTARG ;;
    g) GUARD=1 ;;
    *) exit 2 ;;
  esac
done
(( TIMEOUT > 60 )) && TIMEOUT=60
(( TIMEOUT < 1 )) && TIMEOUT=1

# Processes from this repo that were already running before we started (e.g. the owner's
# own texd on the real socket). They are left alone and excluded from every count below.
# A running GUI instance is never allowed: only one app may run at a time.
BASELINE=" $(pgrep -f "$PATTERN" | tr '\n' ' ')"
ours() { pgrep -f "$PATTERN" | while read -r p; do [[ "$BASELINE" == *" $p "* ]] || echo "$p"; done; }
count() { ours | wc -l | tr -d ' '; }
list_ours() { local p; for p in $(ours); do ps -o pid=,command= -p "$p"; done; }

if pgrep -f "^($REPO/app/\.build/.*/TexApp|$REPO/build/Tex\.app/Contents/MacOS/Tex)( |$)" >/dev/null; then
  echo "safe-run: refusing to start, an app instance is already running:" >&2
  pgrep -lf "^($REPO/app/\.build/.*/TexApp|$REPO/build/Tex\.app/Contents/MacOS/Tex)( |$)" >&2
  exit 1
fi
if [[ "$BASELINE" != " " ]]; then
  echo "safe-run: leaving pre-existing processes alone:$BASELINE"
fi

if [[ -z "$APP_BIN" ]]; then
  if [[ -x "$REPO/build/Tex.app/Contents/MacOS/Tex" ]]; then APP_BIN="$REPO/build/Tex.app/Contents/MacOS/Tex"
  else APP_BIN="$REPO/app/.build/debug/TexApp"; fi
fi
[[ -x "$APP_BIN" ]] || { echo "safe-run: no app binary at $APP_BIN" >&2; exit 1; }
# Absolute path, so the app shows up in the pgrep pattern used for the process cap.
APP_BIN="$(cd "$(dirname "$APP_BIN")" && pwd -P)/$(basename "$APP_BIN")"
[[ "$APP_BIN" == "$REPO/"* ]] || { echo "safe-run: app must live inside $REPO" >&2; exit 1; }
case "$(basename "$APP_BIN")" in
  tex) echo "safe-run: refusing to run a binary named 'tex' as the app" >&2; exit 1 ;;
esac

RUN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/texrun.XXXXXX")"
export TEX_SOCKET="$RUN_DIR/s.sock"
export TEX_LOG="$RUN_DIR/texd.log"
export TEX_BIN="$REPO/build/tex"
# Dev runs never check for or install updates (Updater.swift).
export TEX_NO_UPDATES=1
export TEX_SNAPSHOT_DIR="$REPO/build/screens"
mkdir -p "$TEX_SNAPSHOT_DIR"
unset TEX_SPAWNED_BY
(( GUARD )) && export TEX_SPAWNED_BY=safe-run-guard-check
(( ${#TEX_SOCKET} < 100 )) || { echo "safe-run: socket path too long: $TEX_SOCKET" >&2; exit 1; }
echo "safe-run: app=$APP_BIN socket=$TEX_SOCKET timeout=${TIMEOUT}s"

MOCK_PID=""
if (( MOCK )); then
  python3 "$REPO/app/scripts/mock_texd.py" --socket "$TEX_SOCKET" ${TEX_MOCK_EMPTY:+--empty} > "$RUN_DIR/mock.log" 2>&1 &
  MOCK_PID=$!
  for _ in $(seq 1 50); do [[ -S "$TEX_SOCKET" ]] && break; sleep 0.1; done
fi

# Window-id helper for screenshots.
WINID=""
if [[ -n "$SNAPS" ]]; then
  WINID="$RUN_DIR/winid"
  cat > "$RUN_DIR/winid.swift" <<'EOF'
import CoreGraphics
import Foundation
// winid <pid> [menu]: normal windows (layer 0), or with "menu" the popup-menu windows.
let pid = Int32(CommandLine.arguments[1])!
let menus = CommandLine.arguments.count > 2
let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in l where (w["kCGWindowOwnerPID"] as? Int32) == pid {
    let layer = w["kCGWindowLayer"] as? Int ?? 0
    let b = w["kCGWindowBounds"] as? [String: Double] ?? [:]
    if menus ? (layer > 0 && (b["Height"] ?? 0) > 40) : layer == 0 { print(w["kCGWindowNumber"]!) }
}
EOF
  swiftc -O "$RUN_DIR/winid.swift" -o "$WINID" 2>/dev/null || WINID=""
  mkdir -p "$REPO/build/screens"
fi

# Own process group (job control gives the background job pgid == pid).
set -m
"$APP_BIN" > "$RUN_DIR/app.log" 2>&1 &
APP_PID=$!
set +m
echo "safe-run: app pid/pgid $APP_PID"

STATUS=0
cleanup() {
  kill -TERM -- "-$APP_PID" 2>/dev/null
  sleep 0.5
  kill -KILL -- "-$APP_PID" 2>/dev/null
  # Always stop whatever daemon answers on the temp socket (real or mock), then the mock.
  env -u TEX_SPAWNED_BY "$TEX_BIN" daemon stop >/dev/null 2>&1 || true
  [[ -n "$MOCK_PID" ]] && kill "$MOCK_PID" 2>/dev/null
  for _ in $(seq 1 30); do [[ "$(count)" == 0 ]] && break; sleep 0.2; done
  local left; left="$(count)"
  if [[ "$left" != 0 ]]; then
    echo "safe-run: ERROR, $left processes still running:" >&2
    list_ours >&2
    STATUS=1
  fi
  echo "safe-run: leftover process count = $left"
  echo "safe-run: logs in $RUN_DIR"
}
trap 'cleanup; exit 130' INT TERM

for (( t = 1; t <= TIMEOUT; t++ )); do
  sleep 1
  n="$(count)"
  if (( n > 3 )); then
    echo "safe-run: ABORT, $n processes from app/.build or build (limit 3)" >&2
    list_ours >&2
    STATUS=1
    break
  fi
  if ! kill -0 "$APP_PID" 2>/dev/null; then
    wait "$APP_PID"; code=$?
    echo "safe-run: app exited early with status $code: $(head -c 300 "$RUN_DIR/app.log")"
    if (( GUARD )); then
      if (( code == 64 )); then
        echo "safe-run: guard check PASSED"
      else
        echo "safe-run: guard check FAILED"; STATUS=1
      fi
    fi
    break
  fi
  if [[ -n "$SNAPS" && -n "$WINID" ]]; then
    IFS=',' read -ra specs <<< "$SNAPS"
    for spec in "${specs[@]}"; do
      if [[ "${spec%%:*}" == "$t" ]]; then
        name="${spec#*:}"
        mode=""; [[ "$name" == *menu* ]] && mode=menu
        i=0
        for w in $("$WINID" "$APP_PID" $mode); do
          out="$REPO/build/screens/$name.png"; (( i > 0 )) && out="$REPO/build/screens/$name-$i.png"
          screencapture -o -x -l "$w" "$out" && echo "safe-run: saved ${out#"$REPO"/} (window $w)"
          i=$((i + 1))
          [[ -z "$mode" ]] && break
        done
      fi
    done
  fi
done

if (( GUARD )) && kill -0 "$APP_PID" 2>/dev/null; then
  echo "safe-run: guard check FAILED (app kept running with TEX_SPAWNED_BY set)" >&2
  STATUS=1
fi
cleanup
trap - INT TERM
exit $STATUS
