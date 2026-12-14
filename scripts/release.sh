#!/bin/bash
# Prepares a release: builds build/LockedOut-<version>.dmg, signs it for Sparkle and adds it to
# appcast.xml, which installed copies of LockedOut check once a day.
#
#   1. Bump CFBundleShortVersionString and CFBundleVersion in Resources/Info.plist
#      (CFBundleVersion must go up every release: Sparkle compares it).
#   2. scripts/release.sh [notes.md]      (notes: optional "- " bullet lines shown in the update prompt)
#   3. On GitHub, create release <version> (tag without a "v", e.g. 1.2) and attach build/LockedOut-<version>.dmg.
#   4. Then commit and push appcast.xml. Push it last: it points at the DMG, which must exist first.
#
# Needs the "LockedOut Self-Signed" certificate and Sparkle's private key (made with
# `generate_keys --account LockedOut`) in this Mac's keychain.
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="arnavpodichetty/LockedOut"
APPCAST="appcast.xml"
NOTES="${1:-}"
SPARKLE_BIN=".build/artifacts/sparkle/Sparkle/bin"
PLIST=Resources/Info.plist

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")"

if [[ -n "$NOTES" && ! -f "$NOTES" ]]; then echo "No such notes file: $NOTES" >&2; exit 1; fi
if [[ -f "$APPCAST" ]]; then
    LAST="$(grep -o '<sparkle:version>[0-9]*</sparkle:version>' "$APPCAST" | grep -o '[0-9]\+' | sort -n | tail -1 || true)"
    if [[ -n "$LAST" && "$BUILD" -le "$LAST" ]]; then
        echo "CFBundleVersion is $BUILD but appcast.xml already has build $LAST. Bump it in $PLIST first." >&2
        exit 1
    fi
fi
if ! security find-identity -p codesigning | grep -qF '"LockedOut Self-Signed"'; then
    echo "The \"LockedOut Self-Signed\" certificate isn't in the keychain. Releases must use it," >&2
    echo "or every update resets users' permissions. Import your .p12 backup first." >&2
    exit 1
fi

./scripts/make-dmg.sh
DMG="build/LockedOut-$VERSION.dmg"
[[ -f "$DMG" ]] || { echo "Expected $DMG" >&2; exit 1; }

echo "› Signing the update…"
# Prints: sparkle:edSignature="…" length="…"
SIG_ATTRS="$("$SPARKLE_BIN/sign_update" --account LockedOut "$DMG")"
[[ "$SIG_ATTRS" == *edSignature* ]] || { echo "sign_update failed: $SIG_ATTRS" >&2; exit 1; }

URL="https://github.com/$REPO/releases/download/$VERSION/LockedOut-$VERSION.dmg"

python3 -I - "$APPCAST" "$VERSION" "$BUILD" "$MIN_OS" "$URL" "$SIG_ATTRS" "$NOTES" <<'PY'
import sys, html, os
from email.utils import formatdate
path, version, build, min_os, url, sig, notes = sys.argv[1:8]

desc = ""
if notes:
    items, paras = [], []
    for line in open(notes, encoding="utf-8").read().splitlines():
        line = line.strip()
        if line.startswith(("- ", "* ")):
            items.append(f"<li>{html.escape(line[2:])}</li>")
        elif line:
            paras.append(f"<p>{html.escape(line)}</p>")
    body = "".join(paras) + (f"<ul>{''.join(items)}</ul>" if items else "")
    desc = f"\n            <description><![CDATA[{body}]]></description>"

item = f"""        <item>
            <title>Version {version}</title>
            <pubDate>{formatdate(localtime=True)}</pubDate>
            <sparkle:version>{build}</sparkle:version>
            <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>{min_os}</sparkle:minimumSystemVersion>{desc}
            <enclosure url="{url}" {sig} type="application/octet-stream"/>
        </item>
"""

if os.path.exists(path):
    doc = open(path, encoding="utf-8").read()
else:
    doc = """<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>LockedOut</title>
        <language>en</language>
    </channel>
</rss>
"""
marker = "        <language>en</language>\n"
assert marker in doc, "appcast.xml: couldn't find where to add the new item"
doc = doc.replace(marker, marker + item, 1)
open(path, "w", encoding="utf-8").write(doc)
PY

echo "✓ LockedOut $VERSION (build $BUILD) is ready."
echo "  1. Create GitHub release $VERSION (tag without a 'v') and attach $DMG"
echo "  2. Then commit and push $APPCAST (installed copies will offer the update within a day)."
