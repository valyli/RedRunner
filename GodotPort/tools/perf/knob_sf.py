"""EXP-0078 p11: 同一个包跑两次、cfg 里 knobs= 每 knob_secs 秒轮换开关。用 dumpsys SurfaceFlinger --latency 的逐帧时刻，
按"第几个开关窗口"分账（窗口从 warmup 秒开始，切换后丢 0.5 秒，和 knobs.gd 一样），再用 pf 事件的相机 cx 只留地图开头那段。
用法：python3 knob_sf.py <bench 目录> [cx 上限，默认 20400]"""
import sys, re, glob, json, statistics as st

B = sys.argv[1]
CX = float(sys.argv[2]) if len(sys.argv) > 2 else 20400.0
dumps = {}  # epoch -> rows (desired, present, ready) ns
cur = None
for line in open(B + "/sf_latency.txt"):
    if line.startswith("==="):
        cur = float(line.split()[1]); continue
    a = line.split()
    if len(a) == 3 and cur and a[1] != "0" and int(a[1]) < 9e18 and int(a[2]) < 9e18:
        dumps.setdefault(cur, []).append(tuple(int(x) for x in a))
offs = [ep - max(x[1] for x in r) / 1e9 for ep, r in dumps.items()]
o = st.median(offs)  # 单调时钟 → epoch
rows = {}
for r in dumps.values():
    for x in r: rows[x[1]] = x
fr = sorted(rows.values(), key=lambda x: x[1])

runs = []
for f in sorted(glob.glob(B + "/files_*/**/bench.log", recursive=True)):
    ev = [json.loads(l) for l in open(f) if l.startswith("{")]
    cfg = next(e for e in ev if e.get("ev") == "start")["cfg"]
    boot = next(e for e in ev if e.get("ev") == "boot")
    rs = boot["epoch_ms"] / 1000.0 + next(e for e in ev if e.get("ev") == "run_start")["t"] - boot["t"]
    pf = [(e["t_run"], e["cx"]) for e in ev if e.get("ev") == "pf"]
    end = next(e for e in ev if e.get("ev") == "done")["t_run"]
    runs.append((f.split("files_")[1].split("-")[0], rs, end, cfg, pf))

q = lambda v, p: sorted(v)[min(len(v) - 1, int(len(v) * p))]
for name, rs, end, cfg, pf in runs:
    if "knobs" not in cfg: continue
    names = cfg["knobs"].split(","); secs = float(cfg.get("knob_secs", 6)); warm = float(cfg.get("warmup", 15))
    def cx_at(t):  # pf 每 5 秒一条，取最近的一条（窗口内相机位置）
        return min(pf, key=lambda p: abs(p[0] - t))[1] if pf else 0.0
    acc = {k: {"pi": [], "ri": [], "lat": [], "win": 0} for k in names}
    w = [x for x in fr if 0 <= x[1] / 1e9 + o - rs < end]
    nwin = int((end - warm) / secs)
    for i in range(nwin):
        lo = warm + i * secs + 0.5; hi = warm + (i + 1) * secs
        if cx_at((lo + hi) / 2) > CX: continue
        k = names[i % len(names)]
        s = [x for x in w if lo <= x[1] / 1e9 + o - rs < hi]
        if len(s) < 5: continue
        acc[k]["win"] += 1
        acc[k]["pi"] += [(b[1] - a[1]) / 1e6 for a, b in zip(s, s[1:])]
        rd = sorted(x[2] for x in s)
        acc[k]["ri"] += [(b - a) / 1e6 for a, b in zip(rd, rd[1:]) if 0 < b - a < 2e8]
        acc[k]["lat"] += [(x[2] - x[0]) / 1e6 for x in s]
    print(f"== 第 {name} 次（cx ≤ {CX:.0f}）")
    for k in names:
        a = acc[k]
        if not a["pi"]: print(k, "无窗口"); continue
        fps = 1000.0 / st.mean(a["pi"])
        print(f"{k:7s} 窗口 {a['win']:2d} 帧率 {fps:5.1f} | 画完间隔 均值 {st.mean(a['ri']):5.1f} p50 {q(a['ri'], .5):5.1f} | 交出→画完 p50 {q(a['lat'], .5):5.1f} p90 {q(a['lat'], .9):5.1f}")
