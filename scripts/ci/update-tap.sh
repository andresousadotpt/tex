#!/usr/bin/env bash
# Write Casks/tex.rb in the Homebrew tap for a release and push it.
#
#   TAP_DEPLOY_KEY_FILE=key scripts/ci/update-tap.sh <version> <zip>
#
# Pushes over SSH with a deploy key that has write access to the tap only. GitHub's
# host keys come from the authenticated https://api.github.com/meta, not ssh-keyscan.
set -euo pipefail

version="${1:?usage: update-tap.sh <version> <zip>}"
zip="${2:?}"
key="${TAP_DEPLOY_KEY_FILE:?set TAP_DEPLOY_KEY_FILE}"
tap="${HOMEBREW_TAP:-andresousadotpt/homebrew-tap}"
root="$(cd "$(dirname "$0")/../.." && pwd)"

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "update-tap.sh: bad version '$version'" >&2; exit 1; }
sha="$(shasum -a 256 "$zip" | awk '{print $1}')"

work="$(mktemp -d "${TMPDIR:-/tmp}/tap.XXXXXX")"; trap 'rm -rf "$work"' EXIT
curl -fsSL https://api.github.com/meta | python3 -c '
import json, sys
for k in json.load(sys.stdin)["ssh_keys"]:
    print("github.com", k)' > "$work/known_hosts"
export GIT_SSH_COMMAND="ssh -i $key -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$work/known_hosts"

git clone --depth 1 "git@github.com:${tap}.git" "$work/tap"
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
