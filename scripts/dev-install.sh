#!/bin/bash
# Rebuilds LockedOut and replaces /Applications/LockedOut.app. Builds signed with the
# "LockedOut Self-Signed" certificate are swapped in place so the Login Items approval is kept;
# ad-hoc builds re-register the background service (unregister → wait → copy → register).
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
wait_daemon() { for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x lockedoutd >/dev/null && return 0; sleep 1; done; return 1; }

if codesign -dr - build/LockedOut.app 2>&1 | grep -q "certificate leaf"; then
  # Signed with the stable certificate: replace the app in place, like a Sparkle update.
  # Unregistering would make macOS forget the Login Items approval and ask for it again.
  # The running daemon notices its binary changed, exits, and launchd starts the new one.
  old_pid=$(pgrep -x lockedoutd || true)
  osascript -e 'quit app "LockedOut"' >/dev/null 2>&1 || true
  pkill -x LockedOut 2>/dev/null || true
  rm -rf "$APP"
  ditto build/LockedOut.app "$APP"
  status=$("$BIN" --service-status)
  echo "$status"
  case "$status" in
    *notRegistered*) "$BIN" --register-services; wait_daemon || true ;;
    *requiresApproval*)
      echo "Approve LockedOut once in System Settings › General › Login Items; later installs keep it." >&2 ;;
    *)  # wait for the old daemon to exit and the new one to start
        for _ in $(seq 1 15); do
          pid=$(pgrep -x lockedoutd || true)
          [[ -n "$pid" && "$pid" != "$old_pid" ]] && break
          sleep 1
        done ;;
  esac
else
  # Ad hoc: each build is a new identity, so the service has to be registered again
  # (unregister → wait → copy → register).
  osascript -e 'quit app "LockedOut"' >/dev/null 2>&1 || true
  pkill -x LockedOut 2>/dev/null || true
  [[ -x "$BIN" ]] && "$BIN" --unregister-services >/dev/null 2>&1 || true
  sleep 3
  rm -rf "$APP"
  ditto build/LockedOut.app "$APP"
  "$BIN" --register-services
  if ! wait_daemon; then
    # macOS sometimes keeps the old build's signature for the first registration; a second cycle fixes it.
    "$BIN" --unregister-services >/dev/null 2>&1 || true
    sleep 3
    "$BIN" --register-services
    wait_daemon || true
  fi
fi
if pgrep -x lockedoutd >/dev/null; then echo "✓ daemon running (pid $(pgrep -x lockedoutd))"; else echo "✗ daemon not running; open LockedOut › Settings to check" >&2; fi
open "$APP"
