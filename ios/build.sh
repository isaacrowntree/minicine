#!/bin/zsh
# Builds Minicine for iPhone. Needs Xcode and XcodeGen (`brew install xcodegen`).
#   ./build.sh sim       build, install and open it in the booted iOS Simulator
#   ./build.sh device    build, sign and install it on the iPhone that's plugged in (or on Wi-Fi) and unlocked
# Signing uses your Apple Development team: MINICINE_TEAM=<team id>, or the first one found in the keychain.
set -euo pipefail
cd ${0:A:h}
team() {
  security find-certificate -a -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p' | head -1
}
export MINICINE_TEAM=${MINICINE_TEAM:-$(team)}
xcodegen generate --quiet
build=$(git rev-list --count HEAD 2>/dev/null || echo 1)
case ${1:-sim} in
  sim)
    xcodebuild -project Minicine.xcodeproj -scheme Minicine -configuration Debug -derivedDataPath build/dd \
      -destination "generic/platform=iOS Simulator" ARCHS=arm64 CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION=$build -quiet build
    app=build/dd/Build/Products/Debug-iphonesimulator/Minicine.app
    xcrun simctl install booted $app && xcrun simctl launch booted com.isaacrowntree.minicine
    ;;
  device)
    [[ -n $MINICINE_TEAM ]] || { echo "No Apple Development team found. Sign in to Xcode (Settings → Accounts), or set MINICINE_TEAM."; exit 1 }
    xcodebuild -project Minicine.xcodeproj -scheme Minicine -configuration Release -derivedDataPath build/dd \
      -destination "generic/platform=iOS" -allowProvisioningUpdates CURRENT_PROJECT_VERSION=$build -quiet build
    app=build/dd/Build/Products/Release-iphoneos/Minicine.app
    id=$(xcrun devicectl list devices 2>/dev/null | awk '/connected|available \(paired\)/ && /iPhone|iPad/ && !/simulated/ {for(i=1;i<=NF;i++) if ($i ~ /^[0-9A-F-]{25,}$/) {print $i; exit}}')
    [[ -n $id ]] || { echo "Built $app, but no iPhone is connected. Plug it in, unlock it, and run this again."; exit 1 }
    xcrun devicectl device install app --device $id $app
    echo "Installed on the iPhone. The first time, trust the developer in Settings → General → VPN & Device Management."
    ;;
  *) echo "usage: build.sh [sim|device]"; exit 2 ;;
esac
