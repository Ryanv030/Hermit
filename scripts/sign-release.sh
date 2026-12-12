#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SPARKLE_BIN:?Set SPARKLE_BIN to the bin directory in Sparkle 2.10.1}"
key="${SPARKLE_PRIVATE_KEY:-}"
unset SPARKLE_PRIVATE_KEY
sign() {
  if [[ -n "$key" ]]; then
    printf '%s\n' "$key" | "$SPARKLE_BIN/sign_update" --ed-key-file - "$@"
  elif [[ -z "${CI:-}" ]]; then
    "$SPARKLE_BIN/sign_update" --account hermit.ryanv030.stable "$@"
  else
    echo "Missing the release environment signing key" >&2
    exit 1
  fi
}

version="$(plutil -extract CFBundleShortVersionString raw dist/Hermit.app/Contents/Info.plist)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ "$(plutil -extract CFBundleVersion raw dist/Hermit.app/Contents/Info.plist)" == "$version" ]]
[[ "$(plutil -extract SUPublicEDKey raw dist/Hermit.app/Contents/Info.plist)" == "$(cat scripts/sparkle-public-key.txt)" ]]
(cd dist && shasum -a 256 -c SHA256SUMS)
signature="$(sign -p dist/Hermit.dmg)"
sign --verify dist/Hermit.dmg "$signature"
swift scripts/verify-signature.swift dist/Hermit.dmg "$signature" scripts/sparkle-public-key.txt
cat > dist/appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Hermit stable releases</title>
    <item>
      <title>Hermit $version</title>
      <link>https://github.com/Ryanv030/Hermit/releases/tag/v$version</link>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$version</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/Ryanv030/Hermit/releases/download/v$version/Hermit.dmg"
        length="$(stat -f '%z' dist/Hermit.dmg)" type="application/octet-stream" sparkle:edSignature="$signature"/>
    </item>
  </channel>
</rss>
XML
sign dist/appcast.xml
sign --verify dist/appcast.xml
xmllint --noout dist/appcast.xml
