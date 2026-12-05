#!/bin/sh
# Headless screenshot, run inside the minicine-build image (Xvfb 1500x940). Mount an output dir at /out.
#   docker run --rm -v "$PWD:/src" -v minicine-nuget:/root/.nuget -v minicine-data:/root/.local/share/minicine \
#     -v "$HOME/Downloads:/Downloads:ro" -v /tmp/shots:/out -e MINICINE_DIRS=/Downloads minicine-build \
#     sh -c 'dotnet build linux/Minicine.Linux && linux/test/screenshot.sh 40 home.png'
# Extra args go to the app (test hooks: --open-details <search>, --tab movies, --search q, --no-focus, --play-first).
# HOVER="x y" moves the pointer there before the shot.
WAIT=$1; OUT=$2; shift 2
export DISPLAY=:9 GTK_A11Y=none NO_AT_BRIDGE=1
Xvfb :9 -screen 0 1500x940x24 >/dev/null 2>&1 &
sleep 1
dotnet "$(dirname "$0")/../Minicine.Linux/bin/Debug/net10.0/minicine.dll" "$@" > /out/app.log 2>&1 &
sleep "$WAIT"
[ -n "$HOVER" ] && xdotool mousemove $HOVER && sleep 1.5
import -window root "/out/$OUT"
echo "shot $OUT"
