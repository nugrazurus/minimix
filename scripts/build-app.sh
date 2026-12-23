#!/bin/zsh
# Builds MiniMix.app without full Xcode: SwiftPM build + manual bundle + ad-hoc codesign.
# Optional env:
#   VERSION       stamps CFBundleShortVersionString on the built bundle (template unchanged)
#   BUILD_NUMBER  stamps CFBundleVersion on the built bundle (template unchanged)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-debug}"
APP="$ROOT/build/MiniMix.app"

cd "$ROOT"
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/MiniMix"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MiniMix"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

PLIST="$APP/Contents/Info.plist"
if [[ -n "${VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$PLIST"
fi
if [[ -n "${BUILD_NUMBER:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER}" "$PLIST"
fi

codesign --force --sign - --timestamp=none "$APP"
echo "Built $APP ($CONFIG, version $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST") build $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST"))"
