#!/bin/bash
# Signs Tex.app inside-out (no --deep), as Sparkle's docs require for an embedded
# Sparkle.framework, then verifies the result.
#
#   app/scripts/codesign.sh <app> <identity> [--runtime]
#
#   <identity>  "-" for ad-hoc (local/dev builds), or a keychain identity such as
#               "Tex Release Signing" (self-signed release) or a Developer ID.
#   --runtime   hardened runtime + secure timestamp (Developer ID / notarization path),
#               with packaging/tex.entitlements on the app and Helpers/tex: hardened
#               runtime otherwise stops commands in Tex's shells from controlling other
#               apps (osascript), without even asking.
#               Without it: no hardened runtime, no timestamp (ad-hoc and self-signed).
#
# Environment:
#   CODESIGN_KEYCHAIN  optional keychain to look the identity up in (passed as --keychain).
set -euo pipefail

app="${1:?usage: codesign.sh <app> <identity> [--runtime]}"
identity="${2:?usage: codesign.sh <app> <identity> [--runtime]}"
runtime=0
case "${3:-}" in
  "") ;;
  --runtime) runtime=1 ;;
  *) echo "codesign.sh: unknown option: $3" >&2; exit 2 ;;
esac
[[ -d "$app/Contents" ]] || { echo "codesign.sh: not an app bundle: $app" >&2; exit 1; }

opts=(--force --sign "$identity")
if (( runtime )); then
  [[ "$identity" != "-" ]] || { echo "codesign.sh: --runtime needs a real identity" >&2; exit 1; }
  opts+=(--options runtime --timestamp)
fi
[[ -n "${CODESIGN_KEYCHAIN:-}" ]] && opts+=(--keychain "$CODESIGN_KEYCHAIN")

sign() { codesign "${opts[@]}" "$@"; }

# Our own binaries only, never Sparkle's.
own=()
(( runtime )) && own+=(--entitlements "$(cd "$(dirname "$0")/../.." && pwd)/packaging/tex.entitlements")
sign_own() { sign ${own[@]+"${own[@]}"} "$@"; }

# Sparkle.framework: XPC services, Autoupdate, Updater.app, then the framework itself.
# Downloader.xpc keeps its entitlements (network client); nothing else needs any.
fw="$app/Contents/Frameworks/Sparkle.framework"
if [[ -d "$fw" ]]; then
  sv="$fw/Versions/B"
  [[ -d "$sv/XPCServices/Installer.xpc" ]] && sign "$sv/XPCServices/Installer.xpc"
  [[ -d "$sv/XPCServices/Downloader.xpc" ]] && sign --preserve-metadata=entitlements "$sv/XPCServices/Downloader.xpc"
  sign "$sv/Autoupdate"
  sign "$sv/Updater.app"
  sign "$fw"
fi

# The bundled CLI/daemon, then the app.
[[ -f "$app/Contents/Helpers/tex" ]] && sign_own "$app/Contents/Helpers/tex"
sign_own "$app"

codesign --verify --strict --deep --verbose=2 "$app"
