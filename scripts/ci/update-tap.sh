#!/usr/bin/env bash
# Write Casks/tex.rb in the Homebrew tap for a release and push it.
#
#   HOMEBREW_TAP_DEPLOY_KEY=… [NOTARIZED=true] scripts/ci/update-tap.sh <version> <zip>
#
# Environment:
#   HOMEBREW_TAP_DEPLOY_KEY  private half of a deploy key with write access on the tap
#   NOTARIZED                "true" drops the cask's "not notarized" caveat
#   HOMEBREW_TAP             owner/repo (default andresousadotpt/homebrew-tap)
#
# Pushes over SSH. The key lives in a private temp dir for the length of the script.
set -euo pipefail
umask 077

version="${1:?usage: update-tap.sh <version> <zip>}"
zip="${2:?usage: update-tap.sh <version> <zip>}"
: "${HOMEBREW_TAP_DEPLOY_KEY:?set HOMEBREW_TAP_DEPLOY_KEY}"
tap="${HOMEBREW_TAP:-andresousadotpt/homebrew-tap}"
root="$(cd "$(dirname "$0")/../.." && pwd)"

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "update-tap.sh: bad version '$version'" >&2; exit 1; }
sha="$(shasum -a 256 "$zip" | awk '{print $1}')"

work="$(mktemp -d "${TMPDIR:-/tmp}/tap.XXXXXX")"; trap 'rm -rf "$work"' EXIT
printf '%s\n' "$HOMEBREW_TAP_DEPLOY_KEY" > "$work/key"
unset HOMEBREW_TAP_DEPLOY_KEY
# GitHub's published host key (https://api.github.com/meta, ssh_keys), so the runner
# never trusts whatever answers first.
echo "github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl" > "$work/known_hosts"
export GIT_SSH_COMMAND="ssh -F /dev/null -i '$work/key' -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile='$work/known_hosts'"

git clone -q --depth 1 "git@github.com:${tap}.git" "$work/tap"

# {{#UNNOTARIZED}} … {{/UNNOTARIZED}}: notarized builds drop the block, others only the markers.
if [[ "${NOTARIZED:-}" == "true" ]]; then
  filter='/{{#UNNOTARIZED}}/,/{{\/UNNOTARIZED}}/d'
else
  filter='/{{[#/]UNNOTARIZED}}/d'
fi
mkdir -p "$work/tap/Casks"
sed -e "$filter" -e "s/{{VERSION}}/${version}/g" -e "s/{{SHA256}}/${sha}/g" \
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
