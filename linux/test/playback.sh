#!/bin/sh
# Playback check, run inside the minicine-build image after `dotnet build linux/Minicine.Linux`. Mount an output dir at /out.
# Generates a two-episode show (English audio default + Japanese; subs "Forced" (forced, default) + full English),
# starts Minicine with --play-first, and checks through mpv's IPC socket: aid/sid are 2/2 (Japanese + full English),
# seeking near the end auto-plays episode 2, and episode 1 is marked watched in state.json.
#   docker run --rm -v "$PWD:/src" -v minicine-nuget:/root/.nuget -v /tmp/shots:/out minicine-build \
#     sh -c 'dotnet build linux/Minicine.Linux && linux/test/playback.sh'
set -u
export DISPLAY=:9 GTK_A11Y=none NO_AT_BRIDGE=1 MINICINE_DIRS=/tmp/show
D=/tmp/show; mkdir -p $D
# No sound card in the container: a null audio output keeps the audio track selected.
mkdir -p /root/.config/mpv && echo "ao=null" > /root/.config/mpv/mpv.conf
printf '1\n00:00:01,000 --> 00:00:39,000\n[SIGN: forced]\n' > /tmp/forced.srt
printf '1\n00:00:01,000 --> 00:00:39,000\nFull English dialogue\n' > /tmp/full.srt
for n in 1 2; do
  ffmpeg -v error -y -f lavfi -i "testsrc2=size=640x360:rate=24:duration=40" \
    -f lavfi -i "sine=frequency=440:duration=40" -f lavfi -i "sine=frequency=660:duration=40" \
    -i /tmp/forced.srt -i /tmp/full.srt \
    -map 0 -map 1 -map 2 -map 3 -map 4 -c:v libx264 -preset ultrafast -c:a aac -c:s srt \
    -metadata:s:a:0 language=eng -metadata:s:a:1 language=jpn \
    -metadata:s:s:0 language=eng -metadata:s:s:0 title=Forced -metadata:s:s:1 language=eng -metadata:s:s:1 title=English \
    -disposition:a:0 default -disposition:a:1 0 -disposition:s:0 default+forced -disposition:s:1 0 \
    "$D/Test Show - S01E0$n.mkv"
done
ls -la $D
Xvfb :9 -screen 0 1500x940x24 >/dev/null 2>&1 &
sleep 1
dotnet "$(dirname "$0")/../Minicine.Linux/bin/Debug/net10.0/minicine.dll" --play-first > /out/play-app.log 2>&1 &
SOCK=/root/.local/share/minicine/minicine-mpv.sock
ipc() { echo "$1" | socat -t 2 - UNIX-CONNECT:$SOCK 2>/dev/null | grep request_id | head -1; }
for i in $(seq 1 40); do [ -S $SOCK ] && break; sleep 0.5; done
sleep 6
echo "--- playing episode 1"
ipc '{"command":["get_property","path"],"request_id":1}'
ipc '{"command":["get_property","aid"],"request_id":2}'
ipc '{"command":["get_property","sid"],"request_id":3}'
ipc '{"command":["get_property","current-vo"],"request_id":4}'
ipc '{"command":["get_property","time-pos"],"request_id":5}'
import -window root /out/linux-playing-mpv.png
# Minicine's window with the Now Playing bar (no WM: raise it over mpv directly)
W=$(xdotool search --name '^Minicine$' | head -1); [ -n "$W" ] && xdotool windowraise $W; sleep 1.5
import -window root /out/linux-nowplaying.png
echo "--- seek near the end"
ipc '{"command":["seek",38,"absolute"],"request_id":6}'
sleep 9
echo "--- after end of episode 1"
ipc '{"command":["get_property","path"],"request_id":7}'
ipc '{"command":["get_property","aid"],"request_id":8}'
ipc '{"command":["get_property","sid"],"request_id":9}'
echo "--- state.json"
cat /root/.local/share/minicine/state.json; echo
echo "--- ids"
for n in 1 2; do printf "ep$n id: "; printf '%s' "$D/Test Show - S01E0$n.mkv" | md5sum | cut -c1-16; done
ipc '{"command":["quit"],"request_id":10}'
sleep 2
grep -v -i "xkb\|keysym\|^>\|^Errors from" /out/play-app.log | tail -15
