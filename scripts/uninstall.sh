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
as_user() { [[ "$CONSOLE_USER" != "root" && "$CONSOLE_UID" != 0 ]] && launchctl asuser "$CONSOLE_UID" sudo -H -u "$CONSOLE_USER" "$@"; }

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
if [[ -x "$APP/Contents/MacOS/LockedOut" && "$CONSOLE_UID" != 0 ]]; then
    as_user "$APP/Contents/MacOS/LockedOut" --unregister-services || {
        echo "Could not complete user cleanup. Kept the app and recovery data. Please retry." >&2
        exit 1
    }
fi
launchctl bootout "system/$LABEL" 2>/dev/null || true
rm -f "/Library/LaunchDaemons/$LABEL.plist"

echo "› Restoring /etc/hosts…"
if [[ -x "$DAEMON" ]]; then
    "$DAEMON" --cleanup || exit 1
elif grep -q '^# LockedOut BEGIN' /etc/hosts; then
    backup="$(mktemp /private/tmp/hosts.before-lockedout-uninstall.XXXXXX)" || exit 1
    cp /etc/hosts "$backup" || exit 1
    echo "› Saved a copy of /etc/hosts at $backup"
    /usr/bin/perl -0pi -e 's/\n*# LockedOut BEGIN\n.*?# LockedOut END\n?/\n/s' /etc/hosts || exit 1
    if grep -q '^# LockedOut BEGIN' /etc/hosts; then
        echo "Could not clean /etc/hosts. Kept the backup and app data." >&2
        exit 1
    fi
    dscacheutil -flushcache; killall -HUP mDNSResponder
fi
rm -rf "$SYSDIR"
chflags nouchg "$APP" 2>/dev/null || true   # the "keep out of the Trash" protection

if [[ $KEEP_APP -eq 0 && -d "$APP" ]]; then
    echo "› Removing $APP…"
    rm -rf "$APP"
fi
if [[ $DELETE_DATA -eq 1 && "$CONSOLE_USER" != "root" ]]; then
    as_user /bin/bash -c '[[ "$HOME" == /* && "$HOME" != / ]] && rm -rf "$HOME/Library/Application Support/LockedOut"' || exit 1
    as_user /usr/bin/defaults delete com.lockedout.LockedOut dailyLimitUsage 2>/dev/null || true
    echo "› Deleted your LockedOut blocklists and history."
fi

grep -q 'LockedOut' /etc/hosts && echo "⚠︎ /etc/hosts still mentions LockedOut; please check it." || echo "✓ /etc/hosts is clean."
echo "✓ LockedOut is uninstalled."
