#!/bin/bash
# Packages OYK as a disk image (build/OYK-<version>.dmg) to share or attach to a GitHub release.
# Opening it shows OYK.app next to an Applications shortcut: drag one onto the other.
# Usage (in Terminal, from this folder):  bash make-dmg.sh
set -euo pipefail
cd "$(dirname "$0")"

bash make-app.sh --no-install

VERSION=$(grep '^VERSION=' make-app.sh | cut -d'"' -f2)
DMG="build/OYK-${VERSION}.dmg"
STAGE="build/dmg"

echo "Making disk image…"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R build/OYK.app "$STAGE/OYK.app"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/Read me first.txt" <<TXT
OYK — Organise Your Kollection ${VERSION}

1. Drag OYK onto the Applications folder.
2. OYK needs ffmpeg (and optionally chromaprint, for comparing songs by sound).
   Install them once with Homebrew (https://brew.sh), in Terminal:
       brew install ffmpeg chromaprint
3. The first time, right-click OYK in Applications and choose Open, then Open again.
   (OYK isn't signed with an Apple developer ID, so macOS asks once.)
   If macOS still blocks it: System Settings › Privacy & Security › Open Anyway.

OYK never changes or deletes your original music files.
Source code and help: https://github.com/KyoSch/Organise-Your-Kollection
TXT

hdiutil create -volname "OYK ${VERSION}" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
echo "Done: $DMG ($(du -h "$DMG" | cut -f1))"
open -R "$DMG"
