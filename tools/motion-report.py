# Per transition: frames, largest single-frame change (scene score), median, and gaps > 25 ms between frames (stalls).
# Usage: motion-report.py <scene.txt from ffmpeg metadata=print> <pts.txt from ffprobe>
import sys,re
rows=[]; t=None
for l in open(sys.argv[1]):
    m=re.search(r'pts_time:([\d.]+)',l)
    if m: t=float(m.group(1))
    m=re.search(r'scene_score=([\d.]+)',l)
    if m and t is not None: rows.append((t,float(m.group(1))))
pts=[float(x) for x in open(sys.argv[2]) if x.strip()]
act=[(t,s) for t,s in rows if s>0.004]; segs=[]; cur=[]
for t,s in act:
    if cur and t-cur[-1][0]>0.25: segs.append(cur); cur=[]
    cur.append((t,s))
if cur: segs.append(cur)
for sg in segs:
    if len(sg)<4: continue
    a,b=sg[0][0],sg[-1][0]
    vals=[s for _,s in sg]; peak=max(sg,key=lambda x:x[1])
    inside=[p for p in pts if a-0.05<=p<=b+0.35]
    stalls=[round(y-x,3) for x,y in zip(inside,inside[1:]) if y-x>0.025]
    print(f"{a:6.2f}–{b:6.2f}s frames={len(sg):3d} peak={peak[1]:.3f}@{peak[0]:.2f} median={sorted(vals)[len(vals)//2]:.3f} stalls={stalls}")
