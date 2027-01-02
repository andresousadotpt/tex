#!/usr/bin/env bash
# Developer ID sign, notarize and staple the release artifacts.
#
#   scripts/ci/macos-sign-notarize.sh <version> <in-dir> <out-dir>
#
# <in-dir> holds the ad-hoc signed outputs of package.sh. <out-dir> receives
# the same file names, signed + notarized (app stapled).
#
# Environment:
#   SIGNING_WORKDIR, TEX_KEYCHAIN, TEX_SIGNING_IDENTITY  (from keychain setup)
#   NOTARY_KEY_P8     App Store Connect API key: the .p8 text, or its base64
#   NOTARY_KEY_ID     key id
#   NOTARY_ISSUER_ID  issuer id (UUID)
set -euo pipefail
umask 077

repo="$(cd "$(dirname "$0")/../.." && pwd)"

SIGNING_WORKDIR="${SIGNING_WORKDIR:-${RUNNER_TEMP:?}/tex-signing}"

version="${1:?usage: macos-sign-notarize.sh <version> <in-dir> <out-dir>}"
in_dir="${2:?}"
out_dir="${3:?}"

: "${SIGNING_WORKDIR:?}" "${TEX_KEYCHAIN:?}" "${TEX_SIGNING_IDENTITY:?}"
: "${NOTARY_KEY_P8:?}" "${NOTARY_KEY_ID:?}" "${NOTARY_ISSUER_ID:?}"

app_zip="Tex-${version}-macos-arm64.zip"
cli_tgz="tex-${version}-macos-arm64.tar.gz"

work="$SIGNING_WORKDIR/sign"
rm -rf "$work"
mkdir -p "$work/app" "$work/cli" "$out_dir"

p8="$SIGNING_WORKDIR/notary-key.p8"
if [[ "$NOTARY_KEY_P8" == *"BEGIN PRIVATE KEY"* ]]; then
  printf '%s\n' "$NOTARY_KEY_P8" > "$p8"
else
  printf '%s' "$NOTARY_KEY_P8" | base64 --decode > "$p8"
fi
notary_auth=(--key "$p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")

notarize() {
  local file="$1" result status id
  result="$work/notary-$(basename "$file").plist"
  xcrun notarytool submit "$file" "${notary_auth[@]}" \
    --wait --timeout 1h --output-format plist > "$result"
  status="$(plutil -extract status raw -o - "$result")"
  id="$(plutil -extract id raw -o - "$result")"
  echo "notarytool: $(basename "$file") -> $status (submission $id)"
  if [[ "$status" != "Accepted" ]]; then
    xcrun notarytool log "$id" "${notary_auth[@]}" || true
    return 1
  fi
}

# --- App bundle -------------------------------------------------------------
ditto -x -k "$in_dir/$app_zip" "$work/app"
app="$work/app/Tex.app"
[[ -d "$app" ]] || { echo "sign: Tex.app not found in $app_zip" >&2; exit 1; }

# Inside-out (Sparkle.framework pieces, Helpers/tex, then the bundle), no --deep,
# hardened runtime + timestamp; codesign.sh also verifies the result.
CODESIGN_KEYCHAIN="$TEX_KEYCHAIN" "$repo/app/scripts/codesign.sh" "$app" "$TEX_SIGNING_IDENTITY" --runtime

ditto -c -k --sequesterRsrc --keepParent "$app" "$work/notarize-app.zip"
notarize "$work/notarize-app.zip"
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"

ditto -c -k --sequesterRsrc --keepParent "$app" "$out_dir/$app_zip"

# --- Standalone CLI ---------------------------------------------------------
# Bare Mach-O files can't hold a stapled ticket; Gatekeeper looks the ticket
# up online. Notarizing still matters for quarantined downloads.
tar -xzf "$in_dir/$cli_tgz" -C "$work/cli"
codesign --force --timestamp --options runtime -i pt.andresousa.tex.cli \
  --entitlements "$repo/packaging/tex.entitlements" \
  --keychain "$TEX_KEYCHAIN" --sign "$TEX_SIGNING_IDENTITY" "$work/cli/tex"
codesign --verify --strict --verbose=2 "$work/cli/tex"
ditto -c -k "$work/cli/tex" "$work/notarize-cli.zip"
notarize "$work/notarize-cli.zip"

COPYFILE_DISABLE=1 tar -C "$work/cli" --uid 0 --gid 0 --uname root --gname wheel \
  -czf "$out_dir/$cli_tgz" tex

rm -f "$p8"
ls -l "$out_dir"
