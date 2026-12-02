#!/bin/zsh
# Builds Reel.app with Xcode (needed for Siri / Shortcuts actions). `./build.sh install` also copies it to ~/Applications.
# Needs Xcode 16+ and XcodeGen (`brew install xcodegen`).
set -euo pipefail
cd ${0:A:h}
xcodegen generate --quiet
xcodebuild -project Reel.xcodeproj -scheme Reel -configuration Release -derivedDataPath build/dd -destination "platform=macOS,arch=arm64" \
  CURRENT_PROJECT_VERSION=$(git rev-list --count HEAD 2>/dev/null || echo 1) -quiet build
rm -rf build/Reel.app
cp -R build/dd/Build/Products/Release/Reel.app build/Reel.app
if [[ ${1:-} == install ]]; then
  pkill -x Reel 2>/dev/null || true
  rm -rf ~/Applications/Reel.app
  cp -R build/Reel.app ~/Applications/
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/Reel.app
  echo "Installed ~/Applications/Reel.app (open it when you're ready; this doesn't bring it to the front)"
fi
