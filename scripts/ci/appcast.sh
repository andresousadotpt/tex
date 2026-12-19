#!/usr/bin/env bash
# Write a Sparkle appcast for one release, signed with the EdDSA update key.
#
#   SPARKLE_ED_KEY_FILE=key.pem scripts/ci/appcast.sh <version> <zip> <out.xml>
#
# The key is the PEM form of the Ed25519 key whose public half is SUPublicEDKey in
# Tex.app's Info.plist. Sparkle verifies `sparkle:edSignature` over the zip's bytes.
# The appcast is uploaded as a release asset, so the app's feed URL is
# https://github.com/<repo>/releases/latest/download/appcast.xml.
set -euo pipefail

version="${1:?usage: appcast.sh <version> <zip> <out.xml>}"
zip="${2:?}"
out="${3:?}"
key="${SPARKLE_ED_KEY_FILE:?set SPARKLE_ED_KEY_FILE}"
repo="${GITHUB_REPOSITORY:-andresousadotpt/tex}"
min_macos="15.0"

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "appcast.sh: bad version '$version'" >&2; exit 1; }
[[ -f "$zip" ]] || { echo "appcast.sh: $zip missing" >&2; exit 1; }

sig="$(openssl pkeyutl -sign -rawin -inkey "$key" -in "$zip" | base64 | tr -d '\n')"
# Check the signature against the key's own public half before publishing.
pub="$(mktemp "${TMPDIR:-/tmp}/appcast.XXXXXX")"; trap 'rm -f "$pub" "$pub.sig"' EXIT
openssl pkey -in "$key" -pubout -out "$pub"
printf '%s' "$sig" | base64 -d > "$pub.sig"
openssl pkeyutl -verify -pubin -inkey "$pub" -rawin -in "$zip" -sigfile "$pub.sig" >/dev/null
pubkey_b64="$(openssl pkey -in "$key" -pubout -outform DER | tail -c 32 | base64)"

length="$(wc -c < "$zip" | tr -d ' ')"
name="$(basename "$zip")"
date="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"

cat > "$out" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Tex</title>
    <link>https://github.com/${repo}</link>
    <item>
      <title>Tex ${version}</title>
      <pubDate>${date}</pubDate>
      <sparkle:version>${version}</sparkle:version>
      <sparkle:shortVersionString>${version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>${min_macos}</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>https://github.com/${repo}/releases/tag/v${version}</sparkle:fullReleaseNotesLink>
      <enclosure url="https://github.com/${repo}/releases/download/v${version}/${name}"
                 length="${length}" type="application/octet-stream"
                 sparkle:edSignature="${sig}"/>
    </item>
  </channel>
</rss>
XML
echo "appcast.sh: wrote $out (public key ${pubkey_b64})"
