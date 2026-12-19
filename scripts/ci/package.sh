#!/usr/bin/env bash
# Package build outputs for a release.
#
#   scripts/ci/package.sh <version> <out-dir>
#
# Reads build/Tex.app and build/tex. Writes:
#   <out-dir>/Tex-<version>-macos-arm64.zip       (ditto, keeps the bundle intact)
#   <out-dir>/tex-<version>-macos-arm64.tar.gz    (standalone CLI)
set -euo pipefail

version="${1:?usage: package.sh <version> <out-dir>}"
out="${2:?usage: package.sh <version> <out-dir>}"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "package.sh: invalid version '$version'" >&2
  exit 1
fi

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
app="$repo_root/build/Tex.app"
cli="$repo_root/build/tex"

[[ -d "$app" ]] || { echo "package.sh: $app missing" >&2; exit 1; }
[[ -x "$cli" ]] || { echo "package.sh: $cli missing" >&2; exit 1; }

mkdir -p "$out"
ditto -c -k --sequesterRsrc --keepParent "$app" "$out/Tex-${version}-macos-arm64.zip"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
cp "$cli" "$stage/tex"
# Deterministic-ish tarball: fixed owner, no macOS metadata.
COPYFILE_DISABLE=1 tar -C "$stage" --uid 0 --gid 0 --uname root --gname wheel \
  -czf "$out/tex-${version}-macos-arm64.tar.gz" tex

ls -l "$out"
