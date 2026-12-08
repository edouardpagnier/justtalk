#!/bin/zsh
# Compile JustTalk et assemble build/JustTalk.app
set -euo pipefail
cd "$(dirname "$0")"

APP=build/JustTalk.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

swiftc -O -swift-version 5 \
  -target "$(uname -m)-apple-macos14.0" \
  -framework AppKit -framework AVFoundation -framework Speech -framework Carbon \
  Sources/main.swift -o "$APP/Contents/MacOS/JustTalk"

cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"

echo "OK : $APP"
echo "Lancer :  open $APP"
