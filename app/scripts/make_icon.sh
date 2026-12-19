#!/bin/bash
# Regenerates app/Resources/AppIcon.icns from assets/logo/tex-icon.svg (only needed when the logo changes).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swiftc -O -framework AppKit "$ROOT/app/scripts/make_icon.swift" -o "$TMP/make_icon"
"$TMP/make_icon" "$ROOT/assets/logo/tex-icon.svg" "$ROOT/app/Resources/AppIcon.icns"
echo "wrote app/Resources/AppIcon.icns"
