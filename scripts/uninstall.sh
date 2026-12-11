#!/bin/bash
# Removes LockedOut and restores everything it changed:
#   /etc/hosts section, login item, background service,
#   /Library/Application Support/LockedOut, and the app. Your blocklists and usage history
#   in ~/Library/Application Support/LockedOut are kept unless you pass --delete-data.
# Refuses while an enforced block is active.
set -uo pipefail
LABEL="com.lockedout.daemon"
APP="/Applications/LockedOut.app"
SYSDIR="/Library/Application Support/LockedOut"
DELETE_DATA=0; KEEP_APP=0
for a in "$@"; do
    case "$a" in
        --delete-data) DELETE_DATA=1 ;;
        --keep-app) KEEP_APP=1 ;;
        *) echo "Usage: sudo $0 [--delete-data] [--keep-app]"; exit 1 ;;
    esac
done
[[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo $0 $*"; exit 1; }

DAEMON="$APP/Contents/MacOS/lockedoutd"
CONSOLE_USER="$(stat -f %Su /dev/console)"
CONSOLE_UID="$(id -u "$CONSOLE_USER" 2>/dev/null || echo 0)"
as_user() { [[ "$CONSOLE_USER" != "root" && "$CONSOLE_UID" != 0 ]] && launchctl asuser "$CONSOLE_UID" sudo -u "$CONSOLE_USER" "$@"; }

# 1. Refuse during an enforced block.
if [[ -x "$DAEMON" ]]; then
    if ! msg="$("$DAEMON" --check)"; then
        echo "LockedOut is in an enforced block ($msg). Uninstall is refused until it ends."
        exit 2
    fi
fi


echo "› Quitting LockedOut…"
pkill -x LockedOut 2>/dev/null || true

echo "› Removing the login item and background service…"
[[ -x "$APP/Contents/MacOS/LockedOut" ]] && as_user "$APP/Contents/MacOS/LockedOut" --unregister-services >/dev/null 2>&1
launchctl bootout "system/$LABEL" 2>/dev/null || true
rm -f "/Library/LaunchDaemons/$LABEL.plist"

echo "› Restoring /etc/hosts…"
if [[ -x "$DAEMON" ]]; then
    "$DAEMON" --cleanup --force
elif grep -q '^# LockedOut BEGIN' /etc/hosts; then
    cp /etc/hosts "/private/tmp/hosts.before-lockedout-uninstall"
    /usr/bin/perl -0pi -e 's/\n*# LockedOut BEGIN\n.*?# LockedOut END\n?/\n/s' /etc/hosts
    dscacheutil -flushcache; killall -HUP mDNSResponder
fi
rm -rf "$SYSDIR"
chflags nouchg "$APP" 2>/dev/null || true   # the "keep out of the Trash" protection

if [[ $KEEP_APP -eq 0 && -d "$APP" ]]; then
    echo "› Removing $APP…"
    rm -rf "$APP"
fi
if [[ $DELETE_DATA -eq 1 && "$CONSOLE_USER" != "root" ]]; then
    HOME_DIR="$(dscl . -read "/Users/$CONSOLE_USER" NFSHomeDirectory | awk '{print $2}')"
    rm -rf "$HOME_DIR/Library/Application Support/LockedOut"
    echo "› Deleted your LockedOut blocklists and history."
fi

grep -q 'LockedOut' /etc/hosts && echo "⚠︎ /etc/hosts still mentions LockedOut; please check it." || echo "✓ /etc/hosts is clean."
echo "✓ LockedOut is uninstalled."
