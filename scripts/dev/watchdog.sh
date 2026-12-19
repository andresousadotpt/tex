#!/usr/bin/env bash
# Safety net while agents build and run the app. It watches for processes
# started from this repo's build outputs, and if more than MAX are alive at once
# (a spawn loop), it stops all of them and exits non-zero.
# Only matches binaries inside this repo, never anything else on the machine.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PATTERN="^${ROOT}/(app/\.build|build)/"
MAX="${MAX:-6}"
while true; do
  pids=$(ps -axo pid=,command= | awk -v re="$PATTERN" '{pid=$1; $1=""; sub(/^ /,""); if ($0 ~ re) print pid}')
  n=$(printf '%s\n' "$pids" | grep -c . || true)
  if [ "$n" -gt "$MAX" ]; then
    echo "$(date '+%T') watchdog: $n repo processes alive (max $MAX), stopping all of them"
    # Freeze first so nothing spawns more while we kill.
    printf '%s\n' "$pids" | xargs kill -STOP 2>/dev/null
    printf '%s\n' "$pids" | xargs kill -KILL 2>/dev/null
    ps -axo pid=,command= | awk -v re="$PATTERN" '{pid=$1; $1=""; sub(/^ /,""); if ($0 ~ re) print pid}' | xargs kill -KILL 2>/dev/null
    exit 1
  fi
  sleep 0.5
done
