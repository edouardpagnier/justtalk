#!/bin/zsh
# Télécharge whisper.cpp (framework macOS officiel, version épinglée) dans macos/vendor/.
set -euo pipefail
cd "$(dirname "$0")/.."

TAG=b5907
SHA256=2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c
URL="https://github.com/ggml-org/whisper.cpp/releases/download/$TAG/whisper-$TAG-xcframework.zip"

[[ -d vendor/whisper.framework ]] && { echo "whisper.framework déjà présent"; exit 0; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
echo "Téléchargement de whisper.cpp $TAG…"
curl -fL --progress-bar -o "$TMP/whisper.zip" "$URL"
echo "$SHA256  $TMP/whisper.zip" | shasum -a 256 -c -
unzip -q "$TMP/whisper.zip" -d "$TMP/x"
mkdir -p vendor
ditto "$TMP/x/build-apple/whisper.xcframework/macos-arm64_x86_64/whisper.framework" vendor/whisper.framework
echo "OK : vendor/whisper.framework"
