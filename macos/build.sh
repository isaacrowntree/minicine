#!/bin/zsh
# Builds Minicine.app with Xcode (needed for Siri / Shortcuts actions). `./build.sh install` also copies it to ~/Applications.
# Needs Xcode 16+ and XcodeGen (`brew install xcodegen`).
set -euo pipefail
cd ${0:A:h}
xcodegen generate --quiet
xcodebuild -project Minicine.xcodeproj -scheme Minicine -configuration Release -derivedDataPath build/dd -destination "platform=macOS,arch=arm64" \
  CURRENT_PROJECT_VERSION=$(git rev-list --count HEAD 2>/dev/null || echo 1) -quiet build
rm -rf build/Minicine.app
cp -R build/dd/Build/Products/Release/Minicine.app build/Minicine.app
if [[ ${1:-} == install ]]; then
  pkill -x Minicine 2>/dev/null || true
  rm -rf ~/Applications/Minicine.app
  cp -R build/Minicine.app ~/Applications/
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/Minicine.app
  echo "Installed ~/Applications/Minicine.app (open it when you're ready; this doesn't bring it to the front)"
fi
