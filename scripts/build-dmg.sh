#!/bin/zsh
# Packages build/MiniMix.app into a compressed drag-to-Applications DMG.
# Usage: ./scripts/build-dmg.sh [version]   (defaults to VERSION or the Info.plist version)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/MiniMix.app"
PLIST="$ROOT/Resources/Info.plist"

VERSION="${1:-${VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")}}"

if [[ ! -d "$APP" ]]; then
  echo "error: $APP not found; run ./scripts/build-app.sh release first" >&2
  exit 1
fi

STAGING="$ROOT/build/dmg-staging"
DMG="$ROOT/build/MiniMix-${VERSION}.dmg"

rm -rf "$STAGING" "$DMG"
mkdir -p "$STAGING"
# ditto preserves symlinks, permissions, extended attributes and the code signature.
ditto "$APP" "$STAGING/MiniMix.app"
ln -s /Applications "$STAGING/Applications"

hdiutil create \
  -volname "MiniMix" \
  -srcfolder "$STAGING" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG"

hdiutil verify "$DMG"
rm -rf "$STAGING"
echo "Built $DMG"
