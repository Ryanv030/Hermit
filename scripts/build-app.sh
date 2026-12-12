#!/bin/sh
# Builds Hermit.app in ./dist. Pass --install to move it to ~/Applications (no second copy is left behind).
set -eu
cd "$(dirname "$0")/.."

case "${1:-}" in
  --install|"") ;;
  *) echo "Usage: $0 [--install]" >&2; exit 2 ;;
esac

version="${HERMIT_VERSION:-0.1.0}"
if ! printf '%s' "$version" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'; then
  echo "Expected a stable version such as 0.1.0" >&2
  exit 1
fi

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
BIN="$BIN_DIR/Hermit"

APP=dist/Hermit.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
# Drop Swift debug map entries that include absolute paths on the build Mac.
strip -S -o "$APP/Contents/MacOS/Hermit" "$BIN"

framework="$BIN_DIR/Sparkle.framework"
if [ ! -d "$framework" ]; then
  framework="$(find .build/artifacts -name Sparkle.framework -type d -print -quit)"
fi
ditto "$framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp LICENSE Sparkle-LICENSE.txt "$APP/Contents/Resources/"

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
ICONSET="$scratch/Hermit.iconset"
swift scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Hermit.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Hermit</string>
  <key>CFBundleDisplayName</key><string>Hermit</string>
  <key>CFBundleIdentifier</key><string>local.hermit.chat</string>
  <key>CFBundleExecutable</key><string>Hermit</string>
  <key>CFBundleIconFile</key><string>Hermit</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>SUEnableAutomaticChecks</key><false/>
  <key>SUAllowsAutomaticUpdates</key><false/>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
  <key>SURequireSignedFeed</key><true/>
  <key>SUSignedFeedFailureExpirationInterval</key><integer>0</integer>
  <key>SUScheduledCheckInterval</key><integer>86400</integer>
  <key>SUFeedURL</key><string>https://github.com/Ryanv030/Hermit/releases/latest/download/appcast.xml</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

plist="$APP/Contents/Info.plist"
plutil -insert CFBundleShortVersionString -string "$version" "$plist"
plutil -insert CFBundleVersion -string "$version" "$plist"
plutil -insert SUPublicEDKey -string "$(cat scripts/sparkle-public-key.txt)" "$plist"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
  mkdir -p "$HOME/Applications"
  destination="$HOME/Applications/Hermit.app"
  if [ -e "$destination" ] || [ -L "$destination" ]; then
    id="$(plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist")"
    if [ "$id" != local.hermit.chat ] || [ -L "$destination" ]; then
      echo "Another app occupies $destination. Leaving it in place." >&2
      exit 1
    fi
    # Keep the previous bundle if interrupted between the two moves.
    trap - EXIT
    mv "$destination" "$scratch/previous.app"
  fi
  if ! mv "$APP" "$destination"; then
    if [ -d "$scratch/previous.app" ]; then
      echo "Restoring the previous app from $scratch/previous.app" >&2
      mv "$scratch/previous.app" "$destination"
    fi
    exit 1
  fi
  trap 'rm -rf "$scratch"' EXIT
  echo "Installed to ~/Applications/Hermit.app"
fi
