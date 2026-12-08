#!/bin/zsh
# Compile JustTalk et assemble build/JustTalk.app
set -euo pipefail
cd "$(dirname "$0")"

# whisper.cpp (framework officiel, téléchargé une seule fois dans vendor/).
./scripts/fetch-whisper.sh

APP=build/JustTalk.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"

# Binaire universel : Apple Silicon (arm64) + Intel (x86_64).
OBJ=build/obj
mkdir -p "$OBJ"
for ARCH in arm64 x86_64; do
  swiftc -O -swift-version 5 \
    -target "$ARCH-apple-macos14.0" \
    -F vendor -framework whisper \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    -framework AppKit -framework AVFoundation -framework Speech -framework Carbon \
    Sources/main.swift -o "$OBJ/JustTalk-$ARCH"
done
lipo -create "$OBJ/JustTalk-arm64" "$OBJ/JustTalk-x86_64" -output "$APP/Contents/MacOS/JustTalk"

cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
ditto vendor/whisper.framework "$APP/Contents/Frameworks/whisper.framework"

codesign --force --sign - "$APP/Contents/Frameworks/whisper.framework"
codesign --force --sign - "$APP"

echo "OK : $APP"
echo "Lancer :  open $APP"
