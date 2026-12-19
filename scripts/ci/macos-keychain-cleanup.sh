#!/usr/bin/env bash
# Remove the signing keychain and every temp file. Safe to run when setup
# failed half-way or never ran. Always exits 0.
#
#   SIGNING_WORKDIR  same dir as macos-keychain-setup.sh
set -uo pipefail

workdir="${SIGNING_WORKDIR:-${RUNNER_TEMP:+$RUNNER_TEMP/tex-signing}}"
keychain="${TEX_KEYCHAIN:-}"
if [[ -z "$keychain" && -n "$workdir" ]]; then
  keychain="$workdir/tex-signing.keychain-db"
fi

if [[ -n "$keychain" && -e "$keychain" ]]; then
  security delete-keychain "$keychain" 2>/dev/null || true
fi
# Restore the default search list.
security list-keychains -d user -s "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null || true

if [[ -n "$workdir" && -d "$workdir" ]]; then
  # rm -P overwrites before unlinking (best effort on APFS).
  find "$workdir" -type f -exec rm -P {} + 2>/dev/null || true
  rm -rf "$workdir"
fi

echo "keychain-cleanup: done"
exit 0
