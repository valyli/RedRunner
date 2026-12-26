"""EXP-0078 p10: 用 dumpsys SurfaceFlinger --latency 的三列（期望上屏 / 实际上屏 / 画完时刻）按开跑时间分段，
看每帧"画完"间隔（GPU 吞吐）和"交出到画完"（GPU 排队 + 执行）。用法：python3 sf_gpu.py <bench 目录>"""
import sys, re, json, glob, statistics as st
B = sys.argv[1]
segs = {}  # pkg -> list of (desired, present, ready) ns
cur = None; off = []
for line in open(B + "/sf_latency.txt"):
    if line.startswith("==="):
        p = line.split()
        ep = float(p[1]); pkg = re.search(r"\[(com\.[^/]+)/", line).group(1); cur = (pkg, ep); continue
    a = line.split()
    if len(a) == 3 and cur and a[1] != "0" and int(a[1]) < 9e18 and int(a[2]) < 9e18:
        segs.setdefault(cur[0], {}).setdefault(cur[1], []).append(tuple(int(x) for x in a))
def run_start_epoch(pkg):
    f = [x for x in glob.glob(B + "/files_*/**/bench.log", recursive=True) if pkg + "-" in x or pkg in x.split("files_")[1].split("/")[0]]
    boot = None
    for l in open(f[0]):
        try: d = json.loads(l)
        except Exception: continue
        if d.get("ev") == "boot": boot = (d["epoch_ms"] / 1000.0, d["t"])
        if d.get("ev") == "run_start": return boot[0] + d["t"] - boot[1]
for pkg, dumps in segs.items():
    rows = {}
    offs = []
    for ep, r in dumps.items():
        offs.append(ep - max(x[1] for x in r) / 1e9)
        for x in r: rows[x[1]] = x
    o = st.median(offs)
    rs = run_start_epoch(pkg)
    fr = sorted(rows.values(), key=lambda x: x[1])
    print("==", pkg, "frames", len(fr))
    for lo, hi in [(3, 30), (55, 75), (100, 150)]:
        w = [x for x in fr if lo <= x[1] / 1e9 + o - rs < hi]
        if len(w) < 10: print(lo, hi, "n", len(w)); continue
        ready = sorted(x[2] for x in w)
        ri = [(b - a) / 1e6 for a, b in zip(ready, ready[1:]) if 0 < b - a < 2e8]
        pi = [(b[1] - a[1]) / 1e6 for a, b in zip(w, w[1:])]
        lat = [(x[2] - x[0]) / 1e6 for x in w]
        q = lambda v, p: sorted(v)[int(len(v) * p)]
        print(f"t {lo}-{hi}s n={len(w)} 上屏间隔 p50 {q(pi,.5):.1f} | 画完间隔 p50 {q(ri,.5):.1f} p90 {q(ri,.9):.1f} 均值 {st.mean(ri):.1f} | 交出→画完 p50 {q(lat,.5):.1f} p90 {q(lat,.9):.1f}")
