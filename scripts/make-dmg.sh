#!/bin/bash
# Builds a release LockedOut.app and packs it into build/LockedOut-<version>.dmg,
# with an Applications shortcut to drag it onto. Usage: scripts/make-dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build.sh release

APP="build/LockedOut.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || echo 1.0)"
DMG="build/LockedOut-$VERSION.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

echo "› Packing ${DMG}…"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "LockedOut" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
echo "✓ $DMG ($(du -h "$DMG" | cut -f1 | xargs))"
