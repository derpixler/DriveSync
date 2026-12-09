#!/bin/bash
# Builds DriveSync.app into ./build. Pass --install to copy it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP=build/DriveSync.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/DriveSync "$APP/Contents/MacOS/DriveSync"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Gebaut: $APP"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  pkill -x DriveSync || true
  rm -rf ~/Applications/DriveSync.app
  cp -R "$APP" ~/Applications/
  echo "Installiert: ~/Applications/DriveSync.app"
fi
