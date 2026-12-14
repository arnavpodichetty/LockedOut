#!/bin/bash
# Builds build/LockedOut.app: a proper bundle with Info.plist, icon, the root daemon and its
# launchd plist and Sparkle.framework. Signed with the "LockedOut Self-Signed" certificate if
# it's in the keychain (so macOS keeps permissions across updates), else ad hoc.
# Usage: scripts/build.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")/.."

# XCTest and the macOS SDK ship with Xcode; prefer it over the Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

CONFIG="${1:-release}"
echo "› Building ($CONFIG)…"
swift build -c "$CONFIG" --product LockedOut
swift build -c "$CONFIG" --product lockedoutd
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

APP="build/LockedOut.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchDaemons" "$APP/Contents/Frameworks"
cp "$BIN/LockedOut" "$APP/Contents/MacOS/LockedOut"
cp "$BIN/lockedoutd" "$APP/Contents/MacOS/lockedoutd"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/com.lockedout.daemon.plist "$APP/Contents/Library/LaunchDaemons/"
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
[[ -d Resources/Web ]] && cp -R Resources/Web "$APP/Contents/Resources/"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# SwiftPM records the deployment target as the SDK version, which makes macOS draw the app in
# its older style. Record the real SDK so it gets the current design (Liquid Glass on macOS 26+).
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
MIN_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Resources/Info.plist)"
vtool -set-build-version macos "$MIN_VERSION" "$SDK_VERSION" -replace \
    -output "$APP/Contents/MacOS/LockedOut" "$APP/Contents/MacOS/LockedOut"

# Every release must be signed with the same certificate: macOS ties Full Disk Access and the
# background service's approval to it. Ad hoc means a new identity (and new permissions) per build.
IDENTITY="${LOCKEDOUT_SIGN_IDENTITY:-LockedOut Self-Signed}"
if security find-identity -p codesigning | grep -qF "\"$IDENTITY\""; then
    echo "› Signing with “${IDENTITY}”…"
    SIGN=(--sign "$IDENTITY" --timestamp=none)
else
    echo "› Signing (ad hoc; “${IDENTITY}” isn't in the keychain)…"
    SIGN=(--sign -)
fi

# Sparkle's helpers first, inside out (see Sparkle's "Code Signing" docs for non-sandboxed apps).
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
codesign --force "${SIGN[@]}" --options runtime "$SPARKLE/XPCServices/Installer.xpc"
codesign --force "${SIGN[@]}" --options runtime --preserve-metadata=entitlements "$SPARKLE/XPCServices/Downloader.xpc"
codesign --force "${SIGN[@]}" --options runtime "$SPARKLE/Autoupdate"
codesign --force "${SIGN[@]}" --options runtime "$SPARKLE/Updater.app"
codesign --force "${SIGN[@]}" --options runtime "$APP/Contents/Frameworks/Sparkle.framework"

codesign --force "${SIGN[@]}" --options runtime --identifier com.lockedout.daemon "$APP/Contents/MacOS/lockedoutd"
codesign --force "${SIGN[@]}" --options runtime --entitlements Resources/LockedOut.entitlements "$APP"
codesign --verify --strict --verbose=1 "$APP"
plutil -lint "$APP/Contents/Info.plist" "$APP/Contents/Library/LaunchDaemons/com.lockedout.daemon.plist" >/dev/null

echo "✓ Built $APP"
echo "  Install: drag it to /Applications (or: ditto \"$APP\" /Applications/LockedOut.app), then open it."
