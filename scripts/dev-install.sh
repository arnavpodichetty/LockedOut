#!/bin/bash
# Rebuilds LockedOut and replaces /Applications/LockedOut.app, re-registering the background
# service in the order macOS needs for ad-hoc–signed builds (unregister → wait → copy → register).
# No sudo needed. Refuses while an enforced lock is active (unregistering would pause it).
set -euo pipefail
cd "$(dirname "$0")/.."
APP=/Applications/LockedOut.app
BIN="$APP/Contents/MacOS/LockedOut"

if [[ -x "$APP/Contents/MacOS/lockedoutd" ]]; then
  rc=0; "$APP/Contents/MacOS/lockedoutd" --check >/dev/null 2>&1 || rc=$?
  if [[ $rc -eq 2 ]]; then echo "An enforced block is active; not reinstalling." >&2; exit 1; fi
fi

./scripts/build.sh "${1:-release}" >/dev/null
osascript -e 'quit app "LockedOut"' >/dev/null 2>&1 || true
pkill -x LockedOut 2>/dev/null || true
[[ -x "$BIN" ]] && "$BIN" --unregister-services >/dev/null 2>&1 || true
sleep 3
rm -rf "$APP"
ditto build/LockedOut.app "$APP"
"$BIN" --register-services
wait_daemon() { for _ in 1 2 3 4 5 6 7 8; do pgrep -x lockedoutd >/dev/null && return 0; sleep 1; done; return 1; }
if ! wait_daemon; then
  # macOS sometimes keeps the old build's signature for the first registration; a second cycle fixes it.
  "$BIN" --unregister-services >/dev/null 2>&1 || true
  sleep 3
  "$BIN" --register-services
  wait_daemon || true
fi
if pgrep -x lockedoutd >/dev/null; then echo "✓ daemon running (pid $(pgrep -x lockedoutd))"; else echo "✗ daemon not running; open LockedOut › Settings to check" >&2; fi
open "$APP"
