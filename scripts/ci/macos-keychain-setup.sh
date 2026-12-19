#!/usr/bin/env bash
# Import the Developer ID Application certificate into a throwaway keychain.
#
# Inputs (environment, never arguments, so they don't show in `ps`):
#   SIGNING_WORKDIR          private temp dir (default $RUNNER_TEMP/tex-signing)
#   DEVELOPER_ID_P12_BASE64  base64 of the .p12 (certificate + private key)
#   DEVELOPER_ID_P12_PASSWORD
#   APPLE_TEAM_ID            10-char team id, used to pick the right identity
#
# Outputs (to $GITHUB_ENV): TEX_KEYCHAIN, TEX_SIGNING_IDENTITY (SHA-1, masked).
# Pair with macos-keychain-cleanup.sh in an always() step.
set -euo pipefail
umask 077

SIGNING_WORKDIR="${SIGNING_WORKDIR:-${RUNNER_TEMP:?}/tex-signing}"

: "${SIGNING_WORKDIR:?}" "${DEVELOPER_ID_P12_BASE64:?}" "${DEVELOPER_ID_P12_PASSWORD:?}" "${APPLE_TEAM_ID:?}"
: "${GITHUB_ENV:?must run on GitHub Actions}"

if [[ ! "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "keychain-setup: APPLE_TEAM_ID is not a 10-character team id" >&2
  exit 1
fi

mkdir -p "$SIGNING_WORKDIR"
chmod 700 "$SIGNING_WORKDIR"

keychain="$SIGNING_WORKDIR/tex-signing.keychain-db"
p12="$SIGNING_WORKDIR/developer-id.p12"

kc_pass="$(openssl rand -base64 48 | tr -d '\n')"
echo "::add-mask::$kc_pass"

printf '%s' "$DEVELOPER_ID_P12_BASE64" | base64 --decode > "$p12"

security create-keychain -p "$kc_pass" "$keychain"
# Lock after 1 h of inactivity and on sleep; the job is far shorter.
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$kc_pass" "$keychain"

security import "$p12" -k "$keychain" -f pkcs12 -P "$DEVELOPER_ID_P12_PASSWORD" \
  -T /usr/bin/codesign -T /usr/bin/security >/dev/null
rm -f "$p12"

# Let codesign use the key without a UI prompt.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$kc_pass" "$keychain" >/dev/null

# Search our keychain first, keep the existing ones after it.
existing="$(security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"$//')"
# shellcheck disable=SC2086 # word-splitting the existing list is intended
security list-keychains -d user -s "$keychain" $existing

identity="$(security find-identity -v -p codesigning "$keychain" \
  | awk -v team="($APPLE_TEAM_ID)" '/Developer ID Application/ && index($0, team) {print $2; exit}')"
if [[ -z "$identity" ]]; then
  echo "keychain-setup: no valid 'Developer ID Application' identity for the team in the .p12" >&2
  exit 1
fi
echo "::add-mask::$identity"

{
  echo "TEX_KEYCHAIN=$keychain"
  echo "TEX_SIGNING_IDENTITY=$identity"
} >> "$GITHUB_ENV"

echo "keychain-setup: identity imported"
