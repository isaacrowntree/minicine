#!/bin/zsh
# Installs Reel: a LaunchAgent that keeps the server running, and ~/Applications/Reel.app
# which opens it in a chromeless Chrome window.
set -euo pipefail
DIR=${0:A:h}
BUN=$(command -v bun)
LABEL=com.isaacrowntree.reel
PLIST=~/Library/LaunchAgents/$LABEL.plist
APP=~/Applications/Reel.app

mkdir -p ~/Library/LaunchAgents ~/Applications "$HOME/Library/Logs"
cat > $PLIST <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$BUN</string><string>$DIR/server.ts</string></array>
  <key>WorkingDirectory</key><string>$DIR</string>
  <key>EnvironmentVariables</key><dict><key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/reel.log</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/reel.log</string>
</dict></plist>
EOF
launchctl bootout gui/$(id -u)/$LABEL 2>/dev/null || true
launchctl bootstrap gui/$(id -u) $PLIST

rm -rf $APP
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cat > $APP/Contents/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Reel</string>
  <key>CFBundleIdentifier</key><string>$LABEL.app</string>
  <key>CFBundleExecutable</key><string>Reel</string>
  <key>CFBundleIconFile</key><string>Reel</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
cat > $APP/Contents/MacOS/Reel <<EOF
#!/bin/zsh
curl -sf -o /dev/null http://localhost:7477/api/library || launchctl kickstart -k gui/\$(id -u)/$LABEL
for i in {1..20}; do curl -sf -o /dev/null http://localhost:7477/ && break; sleep 0.25; done
open -na "Google Chrome" --args --app=http://localhost:7477/ --user-data-dir="\$HOME/Library/Application Support/Reel/window" --start-maximized --no-first-run
EOF
chmod +x $APP/Contents/MacOS/Reel
[[ -f $DIR/Reel.icns ]] && cp $DIR/Reel.icns $APP/Contents/Resources/
echo "Installed. Open Reel from ~/Applications (or Spotlight). Server log: ~/Library/Logs/reel.log"
