#!/bin/bash
# Builds "Source Control.app" (Apple Silicon, release) into ./build. Pass --install to copy it to /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64

APP="build/Source Control.app"
rm -rf "$APP" build/GitDeck.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --arch arm64 --show-bin-path)/GitDeck" "$APP/Contents/MacOS/SourceControl"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Regenerate the icon whenever its script changes.
if [ ! -f build/AppIcon.icns ] || [ scripts/make_icon.swift -nt build/AppIcon.icns ]; then
  rm -rf build/AppIcon.iconset
  swift scripts/make_icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
  LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  osascript -e 'tell application id "local.sourcecontrol" to quit' >/dev/null 2>&1 || true
  # Remove the build installed under the app's earlier name.
  if [ -d /Applications/GitDeck.app ]; then
    osascript -e 'tell application id "local.gitdeck" to quit' >/dev/null 2>&1 || true
    "$LSREGISTER" -u /Applications/GitDeck.app >/dev/null 2>&1 || true
    rm -rf /Applications/GitDeck.app
  fi
  rm -rf "/Applications/Source Control.app"
  cp -R "$APP" "/Applications/Source Control.app"
  "$LSREGISTER" -u "$PWD/$APP" >/dev/null 2>&1 || true
  "$LSREGISTER" -f "/Applications/Source Control.app"
  touch "/Applications/Source Control.app"   # refresh the Dock/Finder icon cache
  echo "Installed /Applications/Source Control.app"
fi
