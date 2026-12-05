#!/bin/bash
# Builds the Android app (APK). `build.sh` builds; `build.sh install` also puts it on the connected phone or emulator.
# Needs JDK 17 and the Android SDK (ANDROID_HOME, platform 37). arm64 only: phones, and emulators on Apple silicon.
set -euo pipefail
cd "$(dirname "$0")"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
./gradlew -q :core:test :app:assembleDebug
APK=app/build/outputs/apk/debug/app-debug.apk
echo "Built $APK ($(/usr/bin/du -h "$APK" | cut -f1))"
if [ "${1:-}" = install ]; then
  "$ANDROID_HOME/platform-tools/adb" install -r "$APK"
  "$ANDROID_HOME/platform-tools/adb" shell am start -n com.isaacrowntree.minicine/.MainActivity >/dev/null
fi
