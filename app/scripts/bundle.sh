#!/bin/bash
# Builds Tex.app into build/Tex.app (called by `make app` after the daemon is built to build/tex).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="$ROOT/build/Tex.app"
cd "$ROOT/app"

SWIFT_FLAGS=(-c release)
# SwiftPM's manifest sandbox can't nest inside another sandbox (e.g. CI / agent shells).
[[ "${TEX_SWIFTPM_NO_SANDBOX:-}" == 1 ]] && SWIFT_FLAGS+=(--disable-sandbox)
swift build "${SWIFT_FLAGS[@]}"
BIN_DIR="$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN_DIR/TexApp" "$APP/Contents/MacOS/Tex"
cp "$ROOT/app/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
if [[ -x "$ROOT/build/tex" ]]; then
  cp "$ROOT/build/tex" "$APP/Contents/Helpers/tex"
else
  echo "note: build/tex not found; Tex.app will need \$TEX_BIN set" >&2
fi

VERSION="${VERSION:-0.1.0-dev}"
# Apple requires purely numeric bundle versions (e.g. 1.2.3); keep the full string separately.
VERSION_NUMERIC="${VERSION%%[-+]*}"
VERSION_NUMERIC="${VERSION_NUMERIC#v}"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>pt.tex.app</string>
  <key>CFBundleName</key><string>Tex</string>
  <key>CFBundleDisplayName</key><string>Tex</string>
  <key>CFBundleExecutable</key><string>Tex</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION_NUMERIC}</string>
  <key>CFBundleVersion</key><string>${VERSION_NUMERIC}</string>
  <key>TexVersion</key><string>${VERSION}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# Hardened runtime, no entitlements: the app needs none (it only spawns Helpers/tex).
codesign --force -s - --deep --options runtime "$APP"
echo "built $APP"
