#!/bin/bash
# FALLBACK ONLY. LockedOut normally registers its background service from the app with
# SMAppService (System Settings › General › Login Items). Use this only if that fails on
# your Mac. It installs a classic launchd plist that runs the daemon from /Applications.
set -euo pipefail
LABEL="com.lockedout.daemon"
APP="/Applications/LockedOut.app"
PLIST="/Library/LaunchDaemons/$LABEL.plist"

[[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo $0"; exit 1; }
[[ -x "$APP/Contents/MacOS/lockedoutd" ]] || { echo "Copy LockedOut.app to /Applications first."; exit 1; }

cat > "$PLIST.tmp" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$LABEL</string>
	<key>Program</key><string>$APP/Contents/MacOS/lockedoutd</string>
	<key>AssociatedBundleIdentifiers</key><array><string>com.lockedout.LockedOut</string></array>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><true/>
	<key>ThrottleInterval</key><integer>5</integer>
</dict>
</plist>
PL
chown root:wheel "$PLIST.tmp"
chmod 644 "$PLIST.tmp"
mv "$PLIST.tmp" "$PLIST"
launchctl bootout "system/$LABEL" 2>/dev/null || true
launchctl bootstrap system "$PLIST"
echo "✓ Installed and started $LABEL. Undo with: sudo $(dirname "$0")/uninstall.sh"
