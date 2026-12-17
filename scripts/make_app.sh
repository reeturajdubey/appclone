#!/bin/bash
# Builds AppClone.app into .build/. It isn't installed or sent anywhere.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product AppCloneApp
swift build -c release --product AppCloneLauncher
BIN=$(swift build -c release --show-bin-path)
APP=.build/AppClone.app
codesign --verify "$BIN/AppCloneLauncher" 2>/dev/null || codesign --force --sign - "$BIN/AppCloneLauncher"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"  # docs/images/icon.svg at 128 px and up; macOS frames smaller ones in grey
cp "$BIN/AppCloneApp" "$BIN/AppCloneLauncher" "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.appclone.app</string>
  <key>CFBundleName</key><string>AppClone</string>
  <key>CFBundleExecutable</key><string>AppCloneApp</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.4.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
# A clone counts as made by another version if its launcher came from a different file.
cmp "$BIN/AppCloneLauncher" "$APP/Contents/MacOS/AppCloneLauncher"
echo "Built $PWD/$APP"
