#!/bin/bash
# Builds OYK as a normal Mac app and puts it in /Applications.
# Usage (in Terminal, from this folder):  ./make-app.sh
#        ./make-app.sh --no-install   (only builds build/OYK.app, e.g. for make-dmg.sh)
set -euo pipefail
cd "$(dirname "$0")"

VERSION="0.1.0"
APP="build/OYK.app"

echo "Building OYK (release)…"
swift build -c release --product OYK

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/OYK" "$APP/Contents/MacOS/OYK"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>OYK</string>
  <key>CFBundleDisplayName</key><string>OYK</string>
  <key>CFBundleIdentifier</key><string>com.oyk.app</string>
  <key>CFBundleExecutable</key><string>OYK</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDesktopFolderUsageDescription</key><string>OYK reads your music folders.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>OYK reads your music folders.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>OYK reads your music folders.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>OYK reads and writes your music drive.</string>
</dict>
</plist>
PLIST

# App icon: Resources/AppIcon.png (1024 px, rendered from AppIcon.svg) → AppIcon.icns.
# After editing the SVG, re-export the PNG at 1024×1024 (e.g. from Figma).
if [ -f Resources/AppIcon.png ]; then
  echo "Making app icon…"
  TMP="build/icon"; rm -rf "$TMP"; mkdir -p "$TMP/AppIcon.iconset"
  SRC="Resources/AppIcon.png"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$SRC" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    d=$((s*2)); sips -z $d $d "$SRC" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
fi

# Ad-hoc signature so macOS will open it on this Mac.
codesign --force --deep --sign - "$APP"

if [ "${1:-}" = "--no-install" ]; then
  echo "Built $APP"
  exit 0
fi

rm -rf /Applications/OYK.app
cp -R "$APP" /Applications/OYK.app
echo "Done. OYK is in your Applications folder."
