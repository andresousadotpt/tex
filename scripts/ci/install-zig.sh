#!/usr/bin/env bash
# Install a pinned, checksum-verified Zig toolchain.
#
#   scripts/ci/install-zig.sh <install-dir>
#
# The version and SHA-256 sums below are the single source of truth for CI and
# releases. They come from https://ziglang.org/download/index.json and were
# cross-checked against a direct download. To bump Zig, update all three values
# from that index and check them against the .minisig signatures.
#
# Zig asks automated clients to prefer community mirrors over ziglang.org, so
# the script tries mirrors first (in random order) and ziglang.org last. The
# pinned SHA-256 makes the download source irrelevant to integrity.
#
# On GitHub Actions the bin dir is appended to $GITHUB_PATH.
set -euo pipefail

ZIG_VERSION="0.17.1"
SHA256_AARCH64_MACOS="75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d"
SHA256_X86_64_MACOS="9af07b20319fbd0c92ee46ad23e81d6a782b1aaea2cfb8dcbff35f1d2c7ddbb7"

install_dir="${1:?usage: install-zig.sh <install-dir>}"

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64)  target="aarch64-macos"; want="$SHA256_AARCH64_MACOS" ;;
  Darwin-x86_64) target="x86_64-macos";  want="$SHA256_X86_64_MACOS" ;;
  *) echo "install-zig: unsupported host $(uname -s)-$(uname -m)" >&2; exit 1 ;;
esac

name="zig-${target}-${ZIG_VERSION}"
file="${name}.tar.xz"

mirrors=(
  "https://pkg.hexops.org/zig"
  "https://zigmirror.hryx.net/zig"
  "https://zig.linus.dev/zig"
  "https://ziglang.freetls.fastly.net"
)
# Shuffle the mirrors, then fall back to the origin.
# (macOS ships bash 3.2: no mapfile.)
urls=()
while IFS= read -r m; do
  urls+=("${m}/${file}?source=tex-ci")
done < <(printf '%s\n' "${mirrors[@]}" | awk 'BEGIN{srand()} {print rand() "\t" $0}' | sort -k1,1 | cut -f2-)
urls+=("https://ziglang.org/download/${ZIG_VERSION}/${file}")

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

ok=""
for url in "${urls[@]}"; do
  echo "install-zig: trying ${url%%\?*}"
  if curl --proto '=https' --tlsv1.2 -fsSL --retry 2 --connect-timeout 15 --max-time 300 \
       -o "$work/$file" "$url"; then
    got="$(shasum -a 256 "$work/$file" | awk '{print $1}')"
    if [[ "$got" == "$want" ]]; then
      ok=1
      break
    fi
    echo "install-zig: checksum mismatch from ${url%%\?*} (got $got), trying next" >&2
  fi
  rm -f "$work/$file"
done

if [[ -z "$ok" ]]; then
  echo "install-zig: no source served a tarball matching the pinned SHA-256" >&2
  exit 1
fi

mkdir -p "$install_dir"
tar -xJf "$work/$file" -C "$install_dir"
bin_dir="$(cd "$install_dir/$name" && pwd)"

actual="$("$bin_dir/zig" version)"
if [[ "$actual" != "$ZIG_VERSION" ]]; then
  echo "install-zig: expected zig $ZIG_VERSION, got $actual" >&2
  exit 1
fi
echo "install-zig: zig $actual verified (sha256 $want)"

if [[ -n "${GITHUB_PATH:-}" ]]; then
  echo "$bin_dir" >> "$GITHUB_PATH"
else
  echo "add to PATH: $bin_dir"
fi
