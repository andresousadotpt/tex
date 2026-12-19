#!/usr/bin/env bash
# Write Casks/tex.rb in the Homebrew tap for a release and push it.
#
#   HOMEBREW_TAP_TOKEN=… scripts/ci/update-tap.sh <version> <zip>
#
# Pushes over HTTPS with a fine-grained token (Contents: read and write on the tap only).
# The token goes in an Authorization header via GIT_CONFIG_* env vars, so it never lands
# in the clone's .git/config, the remote URL or the process arguments.
set -euo pipefail

version="${1:?usage: update-tap.sh <version> <zip>}"
zip="${2:?}"
token="${HOMEBREW_TAP_TOKEN:?set HOMEBREW_TAP_TOKEN}"
tap="${HOMEBREW_TAP:-andresousadotpt/homebrew-tap}"
root="$(cd "$(dirname "$0")/../.." && pwd)"

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "update-tap.sh: bad version '$version'" >&2; exit 1; }
sha="$(shasum -a 256 "$zip" | awk '{print $1}')"

work="$(mktemp -d "${TMPDIR:-/tmp}/tap.XXXXXX")"; trap 'rm -rf "$work"' EXIT
auth="$(printf 'x-access-token:%s' "$token" | base64 | tr -d '\n')"
echo "::add-mask::${auth}"
export GIT_CONFIG_COUNT=1
export GIT_CONFIG_KEY_0="http.https://github.com/.extraheader"
export GIT_CONFIG_VALUE_0="AUTHORIZATION: basic ${auth}"

git clone -q --depth 1 "https://github.com/${tap}.git" "$work/tap"
mkdir -p "$work/tap/Casks"
sed -e "s/{{VERSION}}/${version}/g" -e "s/{{SHA256}}/${sha}/g" \
  "$root/packaging/tex.rb.template" > "$work/tap/Casks/tex.rb"

cd "$work/tap"
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git add Casks/tex.rb
if git diff --cached --quiet; then
  echo "update-tap.sh: Casks/tex.rb already at ${version}"
  exit 0
fi
git commit -q -m "tex ${version}"
git push -q origin HEAD
echo "update-tap.sh: pushed tex ${version} (sha256 ${sha})"
