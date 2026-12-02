#!/bin/zsh
# Builds Reel.app. `./build.sh install` also copies it to ~/Applications.
set -euo pipefail
cd ${0:A:h}
swift build -c release
APP=build/Reel.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cp .build/release/Reel $APP/Contents/MacOS/Reel
cp Reel.icns $APP/Contents/Resources/Reel.icns
cat > $APP/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Reel</string>
  <key>CFBundleDisplayName</key><string>Reel</string>
  <key>CFBundleIdentifier</key><string>com.isaacrowntree.reel</string>
  <key>CFBundleExecutable</key><string>Reel</string>
  <key>CFBundleIconFile</key><string>Reel</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>$(git rev-list --count HEAD 2>/dev/null || echo 1)</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.entertainment</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDownloadsFolderUsageDescription</key><string>Reel shows the videos in your Downloads folder.</string>
</dict></plist>
PLIST
codesign --force --sign - $APP
if [[ ${1:-} == install ]]; then
  pkill -x Reel 2>/dev/null || true
  rm -rf ~/Applications/Reel.app
  cp -R $APP ~/Applications/
  echo "Installed ~/Applications/Reel.app (open it when you're ready; this doesn't bring it to the front)"
fi
