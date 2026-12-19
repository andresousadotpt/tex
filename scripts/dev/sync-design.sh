#!/usr/bin/env bash
# Copy the FigCraft design source and its v2 exports into design/.
# FigCraft can only read/write its own folder, so edit there, then run this.
#
#   FIGCRAFT_DIR=/path/to/FigCraft scripts/dev/sync-design.sh
set -euo pipefail

: "${FIGCRAFT_DIR:?set FIGCRAFT_DIR to the folder FigCraft saves tex-mockups.figcraft in}"
repo="$(cd "$(dirname "$0")/../.." && pwd)"
src="$FIGCRAFT_DIR/tex-mockups.figcraft"
[[ -f "$src" ]] || { echo "sync-design: $src not found" >&2; exit 1; }

cp "$src" "$repo/design/tex-mockups.figcraft"
shopt -s nullglob
for png in "$FIGCRAFT_DIR"/tex-v2-*.png; do
  cp "$png" "$repo/design/"
done
echo "sync-design: updated design/ from $FIGCRAFT_DIR"
