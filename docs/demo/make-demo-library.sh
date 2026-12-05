#!/usr/bin/env bash
# Builds a demo library for screenshots: placeholder video files named after public-domain and
# freely licensed films (artwork comes from Cinemeta), plus some watch progress.
# Usage: docs/demo/make-demo-library.sh <out-dir>   then run Minicine with MINICINE_DIRS=<out-dir>/library MINICINE_DATA=<out-dir>/data
set -euo pipefail
OUT=${1:?out dir}; LIB=$OUT/library; mkdir -p "$LIB" "$OUT/data/watch_later"
SRT=$(mktemp); trap 'rm -f "$SRT"' EXIT; printf '1\n00:00:00,000 --> 00:00:05,000\n.\n' > "$SRT"

# video <file> <seconds> <WxH> <hdr:yes|no> <audio-lang> [sub-lang]
video() {
  local f=$LIB/$1 dur=$2 size=$3 hdr=$4 alang=$5 slang=${6:-}
  [[ -f $f ]] && return
  mkdir -p "$(dirname "$f")"
  local v=(-c:v libx264 -preset ultrafast -pix_fmt yuv420p)
  [[ $hdr == yes ]] && v=(-c:v libx265 -preset ultrafast -pix_fmt yuv420p10le -x265-params "log-level=none:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:hdr10=1"
                         -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc)
  local subs=() smap=()
  [[ -n $slang ]] && subs=(-i "$SRT") && smap=(-map 2:s -c:s srt -metadata:s:s:0 "language=$slang")
  ffmpeg -v error -y -f lavfi -i "color=c=0x202024:s=$size:r=0.05:d=$dur" -f lavfi -i "anullsrc=r=8000:cl=stereo" "${subs[@]}" \
    -map 0:v -map 1:a "${smap[@]}" "${v[@]}" -c:a aac -b:a 6k -ac 6 -metadata:s:a:0 "language=$alang" -t "$dur" "$f"
}

video "Night of the Living Dead (1968) [2160p HDR10]/Night.of.the.Living.Dead.1968.2160p.HDR10.mkv" 5760 3840x2160 yes eng eng
video "Metropolis (1927) 2160p HDR.mkv"              8880 3840x2160 yes und eng
video "Nosferatu (1922) 1080p.mkv"                   5640 1920x1080 no  und eng
video "Charade (1963) 1080p.mkv"                     6780 1920x1080 no  eng
video "The General (1926) 1080p.mkv"                 4740 1920x1080 no  und eng
video "Sita Sings the Blues (2008) 1080p.mkv"        4920 1920x1080 no  eng
for e in 1 2 3 4 5 6; do video "Pioneer One/Pioneer One - S01E0$e.mkv" 2100 1920x1080 no eng eng; done

# Progress: episodes 1-2 watched, episode 3 a third of the way in, Charade half watched.
python3 - "$LIB" "$OUT/data" <<'PY'
import hashlib, json, os, sys, time
lib, data = sys.argv[1], sys.argv[2]
def path(rel): return os.path.join(lib, rel)
def rid(p): return hashlib.md5(p.encode()).hexdigest()[:16]
now = time.time() * 1000
eps = [path(f"Pioneer One/Pioneer One - S01E0{e}.mkv") for e in range(1, 7)]
state = {"played": {rid(eps[0]): now - 9e7, rid(eps[1]): now - 8e7, rid(eps[2]): now - 3e6, rid(path("Charade (1963) 1080p.mkv")): now - 5e7},
         "watched": {rid(eps[0]): now - 9e7, rid(eps[1]): now - 8e7}}
json.dump(state, open(os.path.join(data, "state.json"), "w"))
for p, t in [(eps[2], 700), (path("Charade (1963) 1080p.mkv"), 3400)]:
    open(os.path.join(data, "watch_later", hashlib.md5(p.encode()).hexdigest().upper()), "w").write(f"start={t}.000000\n")
PY
echo "MINICINE_DIRS=$LIB MINICINE_DATA=$OUT/data MINICINE_WATCH_LATER=$OUT/data/watch_later"
