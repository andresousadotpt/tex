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
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/TexApp" "$APP/Contents/MacOS/Tex"
# Sparkle (SwiftPM binary target) is copied next to the product; ditto keeps its symlinks.
[[ -d "$BIN_DIR/Sparkle.framework" ]] || { echo "bundle: Sparkle.framework not found in $BIN_DIR" >&2; exit 1; }
ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
# Package.swift adds this rpath; keep the bundle loadable even if that ever changes.
if [[ "$(otool -l "$APP/Contents/MacOS/Tex")" != *"path @executable_path/../Frameworks "* ]]; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/Tex"
fi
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
  <key>CFBundleIdentifier</key><string>pt.andresousa.tex</string>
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
  <key>NSDocumentsFolderUsageDescription</key><string>A command running in one of your Tex shells wants to use your Documents folder.</string>
  <key>NSDesktopFolderUsageDescription</key><string>A command running in one of your Tex shells wants to use your Desktop folder.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>A command running in one of your Tex shells wants to use your Downloads folder.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>A command running in one of your Tex shells wants to use a removable volume.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>A command running in one of your Tex shells wants to use a network volume.</string>
  <key>NSAppleEventsUsageDescription</key><string>A command running in one of your Tex shells wants to control another app.</string>
  <key>SUFeedURL</key><string>https://github.com/andresousadotpt/tex/releases/latest/download/appcast.xml</string>
  <key>SUPublicEDKey</key><string>q7yFtV9GCkkOjz/deQOxANkWNO8M1QhzGzIuQubDsmA=</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUScheduledCheckInterval</key><integer>86400</integer>
</dict>
</plist>
PLIST

# Inside-out signing (Sparkle, Helpers/tex, app). Ad-hoc by default; release CI sets
# CODESIGN_IDENTITY (self-signed "Tex Release Signing"). No hardened runtime here; the
# Developer ID path (scripts/ci/macos-sign-notarize.sh) re-signs with --runtime.
"$ROOT/app/scripts/codesign.sh" "$APP" "${CODESIGN_IDENTITY:--}"

# Launch safety: the app must find every @rpath framework it links (dyld aborts otherwise).
if [[ "$(otool -L "$APP/Contents/MacOS/Tex")" == *"@rpath/Sparkle.framework"* ]] &&
   [[ ! -f "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle" ]]; then
  echo "bundle: Tex links Sparkle.framework but it is missing from Contents/Frameworks" >&2
  exit 1
fi
codesign --verify --strict --deep "$APP"
echo "built $APP"
