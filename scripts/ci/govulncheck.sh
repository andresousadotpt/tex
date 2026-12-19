#!/usr/bin/env bash
# Run govulncheck over the daemon module.
#
# The daemon uses cgo with libghostty, so type-checking needs the pkg-config
# files that `make daemon` produces. Run this after `make daemon`. The path
# comes from daemon/Makefile (`print-pkg-config-path`), so the two never drift.
set -euo pipefail

GOVULNCHECK_VERSION="v1.11.0"

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$repo_root/daemon"

export CGO_ENABLED=1
PKG_CONFIG_PATH="$(make -s print-pkg-config-path)"
export PKG_CONFIG_PATH

if [[ ! -d "$PKG_CONFIG_PATH" ]]; then
  echo "govulncheck.sh: $PKG_CONFIG_PATH missing; run 'make daemon' first" >&2
  exit 1
fi

go run "golang.org/x/vuln/cmd/govulncheck@${GOVULNCHECK_VERSION}" ./...
