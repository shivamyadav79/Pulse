#!/bin/zsh
# Builds Pulse.app for this Mac only: MacBookPro15,1 · Intel Core i7-8850H (Coffee Lake, x86_64) · macOS 15.
set -euo pipefail
cd "${0:A:h}"

APP=build/Pulse.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# x86_64 only, whole-module optimisation, Skylake-class codegen (Coffee Lake = Skylake µarch: AVX2, FMA, BMI2),
# no runtime exclusivity checks, dead-code stripping.
xcrun swiftc -O -wmo -swift-version 5 \
  -target x86_64-apple-macos14.0 \
  -Xcc -march=skylake -Xllvm -mcpu=skylake \
  -enforce-exclusivity=unchecked \
  -Xlinker -dead_strip \
  Sources/*.swift -o "$APP/Contents/MacOS/Pulse"

strip -x "$APP/Contents/MacOS/Pulse"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Pulse</string>
  <key>CFBundleDisplayName</key><string>Pulse</string>
  <key>CFBundleIdentifier</key><string>local.pulse.app</string>
  <key>CFBundleExecutable</key><string>Pulse</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSAppleEventsUsageDescription</key><string>Pulse asks Finder to empty the Trash and shows the restart dialog.</string>
  <key>NSDesktopFolderUsageDescription</key><string>Pulse looks for unused and large files on your Desktop.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Pulse looks for unused and large files in Documents.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Pulse looks for unused and large files in Downloads.</string>
</dict>
</plist>
PLIST

if [[ ! -f build/AppIcon.icns ]]; then
  xcrun swift scripts/make_icon.swift build/AppIcon.iconset >/dev/null
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1))"
