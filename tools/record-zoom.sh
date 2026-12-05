#!/bin/zsh
# Records the details zoom (open/close on three cards) at 60 fps from a background demo window and reports,
# per transition, the largest single-frame change and any frame stalls. Nothing comes to the front.
#   tools/record-zoom.sh            (needs the demo library: docs/demo/make-demo-library.sh /tmp/minicine-demo)
set -euo pipefail
cd ${0:A:h}/..
OUT=${TMPDIR:-/tmp}/minicine-motion; DEMO=${MINICINE_DEMO_DIR:-/tmp/minicine-demo}
mkdir -p $OUT
[[ -d $DEMO/library ]] || docs/demo/make-demo-library.sh $DEMO >/dev/null
swiftc -O -o $OUT/wincap tools/wincap.swift 2>/dev/null; swiftc -O -o $OUT/winof tools/winof.swift 2>/dev/null
(cd macos && ./build.sh >/dev/null)
open -g -n macos/build/Minicine.app --env MINICINE_DIRS=$DEMO/library --env MINICINE_DATA=$DEMO/data --env MINICINE_WATCH_LATER=$DEMO/data/watch_later --env MINICINE_DEMO=zoom
for i in {1..40}; do PID=$(pgrep -nf 'macos/build/Minicine.app' || true); W=$([[ -n $PID ]] && $OUT/winof $PID || true); [[ -n $W ]] && break; sleep 0.25; done
$OUT/wincap $W 20 $OUT/zoom.mov >/dev/null; kill $PID
ffprobe -v error -select_streams v -show_entries frame=pts_time -of csv=p=0 $OUT/zoom.mov > $OUT/pts.txt
ffmpeg -v quiet -i $OUT/zoom.mov -vf "scale=320:-2,select='gte(scene,0)',metadata=print:file=$OUT/scene.txt" -f null - || true
echo "recording: $OUT/zoom.mov"
python3 tools/motion-report.py $OUT/scene.txt $OUT/pts.txt
