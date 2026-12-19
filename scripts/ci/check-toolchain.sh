#!/usr/bin/env bash
# Fail fast if the selected Xcode / Swift is not the one CI expects.
#
#   DEVELOPER_DIR=/Applications/Xcode_26.6.app/Contents/Developer \
#     scripts/ci/check-toolchain.sh 6.3
set -euo pipefail

want_swift="${1:?usage: check-toolchain.sh <swift-major.minor>}"

if [[ -n "${DEVELOPER_DIR:-}" && ! -d "$DEVELOPER_DIR" ]]; then
  echo "check-toolchain: DEVELOPER_DIR=$DEVELOPER_DIR does not exist on this runner" >&2
  ls -d /Applications/Xcode*.app >&2 || true
  exit 1
fi

xcodebuild -version
swift_line="$(xcrun swift --version 2>&1 | head -n1)"
echo "$swift_line"

if [[ "$swift_line" != *"Swift version ${want_swift}"* ]]; then
  echo "check-toolchain: expected Swift ${want_swift}.x" >&2
  exit 1
fi
go version
