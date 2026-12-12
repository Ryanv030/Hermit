#!/bin/bash
# Package the exact app that passed the release checks.
set -euo pipefail
cd "$(dirname "$0")/.."
app=dist/Hermit.app
codesign --verify --deep --strict "$app"
lipo "$app/Contents/MacOS/Hermit" -verify_arch arm64
if LC_ALL=C grep -aFq "$HOME/" "$app/Contents/MacOS/Hermit"; then
  echo "The executable includes private build paths." >&2
  exit 1
fi
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/image"
ditto "$app" "$scratch/image/Hermit.app"
ln -s /Applications "$scratch/image/Applications"
hdiutil create -quiet -ov -format UDZO -volname Hermit -fs HFS+ \
  -srcfolder "$scratch/image" dist/Hermit.dmg
hdiutil verify -quiet dist/Hermit.dmg
(cd dist && shasum -a 256 Hermit.dmg > SHA256SUMS)
