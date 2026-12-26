#!/usr/bin/env python3
"""g1_diff.py：比对 Unity / Godot 两边 G1 场景测试的 g1.log，逐项给出 一致 / 不一致 和依据。

用法：python3 tools/g1/g1_diff.py [runs/g1]
读 <根>/unity/<场景>/g1.log 和 <根>/godot/<场景>/g1.log，写 <根>/G1-diff.md 和 <根>/G1-diff.json。
每一项的规则在 CHECKS 里：先在各自引擎内部检查"功能按原版设计生效"（例如翻滚 0.5 秒那次被冷却挡掉），
再检查两边的数值 / 集合 / 顺序一致（容差写在规则里）。两条都过才算一致。
"""
import json
import os
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "..", "runs", "g1")
ROOT = os.path.abspath(ROOT)
ENG = ("unity", "godot")


def load(eng, scene):
    p = os.path.join(ROOT, eng, scene, "g1.log")
    out = []
    if not os.path.exists(p):
        return None
    for line in open(p, encoding="utf-8"):
        line = line.strip()
        if line:
            try:
                out.append(json.loads(line))
            except json.JSONDecodeError:
                pass
    return out


LOGS = {}


def L(eng, scene):
    k = (eng, scene)
    if k not in LOGS:
        LOGS[k] = load(eng, scene)
    return LOGS[k]


def ev(eng, scene, name, **kw):
    a = L(eng, scene) or []
    return [e for e in a if e.get("ev") == name and all(e.get(k) == v for k, v in kw.items())]


def one(eng, scene, name, **kw):
    a = ev(eng, scene, name, **kw)
    return a[0] if a else None


def sounds(eng, scene, phase=None):
    return [(e["src"], e["clip"]) for e in ev(eng, scene, "sound") if phase is None or e.get("phase") == phase]


def near(a, b, tol):
    return a is not None and b is not None and abs(float(a) - float(b)) <= tol


class R:
    """一项的结果：notes 是给人看的依据，fails 是不过的原因"""

    def __init__(self):
        self.notes, self.fails = [], []

    def ok(self, cond, msg):
        # "没有 xx / 缺 xx" 这类存在性检查只在不过时记下，过了不写进依据（免得读起来像缺东西）
        if cond and ("没有" in msg.split("：")[0] or msg.lstrip().startswith("缺") or ": 缺" in msg):
            return cond
        (self.notes if cond else self.fails).append(msg)
        return cond

    def note(self, msg):
        self.notes.append(msg)


def both(fn):
    return {e: fn(e) for e in ENG}


# ---------------- 各项规则 ----------------

def c3_roll(r):
    for e in ENG:
        x = one(e, "basic", "roll")
        if not r.ok(x is not None, f"{e} 没有 roll 事件"):
            continue
        starts = [float(v) for v in x["starts"].split(",") if v]
        durs = [float(v) for v in x["durs"].split(",") if v]
        r.note(f"{e}: 翻滚开始 {starts}、持续 {durs}、最大水平速度 {x['vx_max']}、动画 Roll={x['anim_roll']}、位移 {x['dx']}")
        r.ok(len(starts) == 2, f"{e}: 3 次按键应翻 2 次（0.5 秒那次在 0.8 秒冷却内），实际 {len(starts)} 次")
        r.ok(len(starts) == 2 and 0.7 <= starts[1] - starts[0] <= 1.1, f"{e}: 第二次翻滚应在冷却 0.8 秒过后、1.0 秒那次按键时开始")
        r.ok(all(near(d, 0.4, 0.06) for d in durs) and durs, f"{e}: 每次翻滚应持续约 0.4 秒")
        r.ok(near(x["vx_max"], 8, 0.4), f"{e}: 翻滚速度应约 8（预制体是 12，Play.unity 里覆盖成 8）")
        r.ok(x["anim_roll"], f"{e}: 翻滚时动画状态应是 Roll")
    u, g = one("unity", "basic", "roll"), one("godot", "basic", "roll")
    if u and g:
        us = [float(v) for v in u["starts"].split(",") if v]
        gs = [float(v) for v in g["starts"].split(",") if v]
        r.ok(len(us) == len(gs) and all(near(a, b, 0.1) for a, b in zip(us, gs)), f"两边翻滚开始时刻应相差 ≤0.1 秒：{us} vs {gs}")
        r.ok(near(u["dx"], g["dx"], 1.0), f"两边翻滚段位移应相差 ≤1：{u['dx']} vs {g['dx']}")


def c13_steps(r):
    sets = both(lambda e: one(e, "basic", "audio_sets"))
    for e in ENG:
        st = sounds(e, "basic", "run_left")
        fs = [c for s, c in st if s == "Footstep Audio Source"]
        r.note(f"{e}: 往左跑 1 秒的脚步声 {len(fs)} 个，前几个 {fs[:4]}")
        r.ok(len(fs) >= 2, f"{e}: 跑步时应有脚步声")
        if sets[e]:
            allowed = sets[e]["footstep"].split(",")
            r.ok(all(c in allowed for c in fs), f"{e}: 脚步声都应来自 m_FootstepSounds")
            r.ok(fs[:len(fs)] == allowed[:len(fs)], f"{e}: 脚步声应按顺序 Footstep_1、2、3…：实际 {fs[:6]}")
        js = sounds(e, "basic", "jump")
        jl = [c for s, c in js if s == "Jump & Land Audio Source"]
        r.note(f"{e}: 起跳段 Jump & Land 音源依次放了 {jl}")
        r.ok(len(jl) >= 2 and jl[0] == "Jump", f"{e}: 起跳应先放 Jump")
        if sets[e]:
            gr = sets[e]["grounded"].split(",")
            r.ok(any(c in gr for c in jl[1:]), f"{e}: 落地应放 Grounded_1/2 之一")
    u = [c for s, c in sounds("unity", "basic", "run_left") if s == "Footstep Audio Source"]
    g = [c for s, c in sounds("godot", "basic", "run_left") if s == "Footstep Audio Source"]
    r.ok(abs(len(u) - len(g)) <= 1, f"两边脚步声个数应相差 ≤1：{len(u)} vs {len(g)}")
    # 整局按阶段数脚步声：站着不该有、跑步每步一对（速度 4.5～7 混合树两个子动画都发）、翻滚过渡里各 1 个（旧混合树按速度 8 发）
    per = {}
    for e in ENG:
        c = {}
        for x in ev(e, "basic", "sound"):
            if x.get("src") == "Footstep Audio Source":
                ph = x.get("phase", "开局")
                c[ph] = c.get(ph, 0) + 1
        per[e] = c
    r.note(f"整局各阶段脚步声：unity {per['unity']} / godot {per['godot']}")
    r.ok(per["unity"] == per["godot"], f"两边各阶段脚步声个数应相同：unity {per['unity']} / godot {per['godot']}")
    # 别的场景也比脚步声个数：角色站着（开箱、等狼牙棒）时 Unity 一个都不放，Godot 物理残余速度曾让混合树补发出脚步声
    cnt = {}
    for sc in ("basic", "spike", "saw", "water", "mace", "chest", "ui", "exit"):
        if L("unity", sc) is None or L("godot", sc) is None:
            continue
        cnt[sc] = tuple(sum(1 for src, _ in sounds(e, sc) if src == "Footstep Audio Source") for e in ENG)
    r.note(f"各场景脚步声个数（unity, godot）：{cnt}")
    bad = {k: v for k, v in cnt.items() if abs(v[0] - v[1]) > 1}
    r.ok(not bad, f"每个场景两边脚步声个数应相差 ≤1：不符的 {bad}")


def enemy_common(r, scene, killer, death_clip):
    for e in ENG:
        k = ev(e, scene, "kill")
        d = one(e, scene, "dead", v=True)
        es = one(e, scene, "end_screen")
        ss = [c for s, c in sounds(e, scene)]
        r.note(f"{e}: kill={[x['by'] for x in k]}，死亡={'是' if d else '否'}，音效 {ss}，"
               f"结束界面 {'%.2f 秒后打开' % es['after_death'] if es and 'after_death' in es else ('打开' if es and es.get('open') else '没打开')}")
        if killer:
            r.ok(any(x["by"] == killer for x in k), f"{e}: 应由 {killer}.Kill 杀死")
        r.ok(d is not None, f"{e}: 角色应死亡")
        if death_clip:
            r.ok(death_clip in ss, f"{e}: 应放 {death_clip} 音效")
        else:
            # Saw.Kill 原版只有 target.Die(true)，不放死亡音效（锯声是锯子自己的 AudioSource 直接 Play，不经 AudioManager）
            r.ok(not any(c.startswith(("Spike", "Mace")) for c in ss), f"{e}: 原版锯子杀人不放死亡音效")
        r.ok(es is not None and es.get("open"), f"{e}: 死后应打开结束界面")
        if es and "after_death" in es:
            # DeathCrt 是 WaitForSecondsRealtime(1.5)：Unity 的 captureFramerate 不管真实时间等待，所以按真实时间（after_death_rt）看；
            # Godot 的 --fixed-fps 让真实时间计时器也按固定步长走，所以按游戏时钟（after_death）看。两个里有一个约 1.5 秒就算对。
            a, b = es["after_death"], es.get("after_death_rt", es["after_death"])
            r.ok(near(a, 1.5, 0.35) or near(b, 1.5, 0.35), f"{e}: 结束界面应在死后约 1.5 秒打开（DeathCrt），实际 游戏时钟 {a} / 真实 {b}")
        r.ok(one(e, scene, "shot") is not None, f"{e}: 有死亡截图")


def c23_spike(r):
    enemy_common(r, "spike", "Spike", both(lambda e: (one(e, "spike", "audio_sets") or {}).get("spike", "Spike"))["unity"])


def c24_saw(r):
    enemy_common(r, "saw", "Saw", None)
    for e in ENG:
        s = one(e, "saw", "saw_spin")
        if r.ok(s is not None, f"{e}: 没有 saw_spin"):
            want = -s["speed"] if s["clockwise"] else s["speed"]
            r.note(f"{e}: 锯子每帧转 {s['deg_per_frame']} 度（m_Speed={s['speed']}，顺时针={s['clockwise']}，{s['frames']} 帧）")
            r.ok(near(s["deg_per_frame"], want, 0.05), f"{e}: 每帧应转 m_Speed 度")


def c25_mace(r):
    mc = (one("unity", "mace", "audio_sets") or {}).get("mace", "Mace Slam 2")
    enemy_common(r, "mace", "Mace", mc)
    for e in ENG:
        m = one(e, "mace", "mace_after")
        if r.ok(m is not None, f"{e}: 没有 mace_after"):
            r.note(f"{e}: 杀人后 1 秒狼牙棒动画 Smile={m['smile']}，角色压扁 scale_y={m['char_scale_y']}，狼牙棒还在动（y {m['y_at_kill']}→{m['y_after_1s']}）")
            r.ok(m["smile"], f"{e}: 杀人后狼牙棒应切到 Smile 动画")
            r.ok(near(m["char_scale_y"], 0.8, 0.02), f"{e}: 角色应被压扁到 0.8")
        sl = [x for x in sounds(e, "mace") if x[0] == "Mace Slam Audio Source"]
        r.ok(len(sl) >= 1, f"{e}: 砸地应放砸地音效")


def c27_path(r):
    for e in ENG:
        p = one(e, "mace", "path")
        if r.ok(p is not None, f"{e}: 没有 path"):
            r.note(f"{e}: 狼牙棒 4 秒内 y {p['y_min']}～{p['y_max']}，每 0.25 秒 {p['y_every_0.25s']}")
    u, g = one("unity", "mace", "path"), one("godot", "mace", "path")
    if u and g:
        r.ok(near(u["y_min"], g["y_min"], 0.1) and near(u["y_max"], g["y_max"], 0.1), "两边路径上下端点应相差 ≤0.1")
        r.ok(near(u["x"], g["x"], 0.01), "两边路径 x 应相同")
        us = [float(v) for v in u["y_every_0.25s"].split(",")]
        gs = [float(v) for v in g["y_every_0.25s"].split(",")]
        n = min(len(us), len(gs))
        diff = max(abs(a - b) for a, b in zip(us[:n], gs[:n])) if n else 99
        r.note(f"两边逐 0.25 秒采样最大差 {diff:.3f}")
        r.ok(diff <= 0.6, "两边同一时刻的位置应相差 ≤0.6（起点时刻差一两帧会有偏差）")


def c28_kill(r):
    for e in ENG:
        ks = {s: [x["by"] for x in ev(e, s, "kill")] for s in ("spike", "saw", "mace")}
        r.note(f"{e}: {ks}；掉水走 Water.Kill（Fall 返回 false 后照常死），死亡={'是' if one(e, 'water', 'dead', v=True) else '否'}")
        for s, cls in (("spike", "Spike"), ("saw", "Saw"), ("mace", "Mace")):
            r.ok(cls in ks[s], f"{e}: {s} 场景应由 {cls}.Kill 杀死")
        r.ok(one(e, "water", "dead", v=True) is not None, f"{e}: 掉水应死")
        ws = [c for s, c in sounds(e, "water")]
        wc = (one(e, "water", "audio_sets") or {}).get("water", "Water splash Fx")
        r.ok(wc in ws, f"{e}: 掉水应放 {wc}")
    for s in ("spike", "saw", "mace", "water"):
        u, g = one("unity", s, "dead", v=True), one("godot", s, "dead", v=True)
        if u and g:
            r.note(f"{s}: 死亡位置 unity ({u['x']},{u['y']}) / godot ({g['x']},{g['y']})")


def chest_vals(e):
    cs = one(e, "chest", "coins_spawned")
    cv = one(e, "chest", "coin_vel")
    vs = []
    if cv:
        vs = [tuple(float(t) for t in v.split(":")) for v in cv["v"].split(";") if v]
    return cs, cv, vs


def c31_coins(r):
    for e in ENG:
        cs, cv, vs = chest_vals(e)
        if r.ok(cs is not None and cv is not None, f"{e}: 没有金币事件"):
            r.note(f"{e}: 弹出 {cs['n']} 个金币，质量 {cv['mass']}，重力倍数 {cv['gravity_scale']}，0.1 秒后速度 {cv['v']}")
            r.ok(cs["n"] >= 5, f"{e}: 应弹出 5～9 个金币")
    (uc, ucv, uv), (gc, gcv, gv) = chest_vals("unity"), chest_vals("godot")
    if uc and gc:
        r.ok(uc["n"] == gc["n"], f"两边金币个数应相同（同一个箱子流 seed+2）：{uc['n']} vs {gc['n']}")
        if len(uv) == len(gv) and uv:
            d = max(max(abs(a[0] - b[0]), abs(a[1] - b[1])) for a, b in zip(sorted(uv), sorted(gv)))
            r.note(f"两边金币速度（排序后逐个比）最大差 {d:.2f}")
            r.ok(d <= 1.5, "两边金币 0.1 秒后的速度应相差 ≤1.5（冲量相同、开箱帧有一帧误差 + 物理引擎不同）")
        r.ok(near(ucv["mass"], gcv["mass"], 0.001) and near(ucv["gravity_scale"], gcv["gravity_scale"], 0.001), "两边金币质量 / 重力倍数应相同")


def c32_chest(r):
    for e in ENG:
        cs, _, _ = chest_vals(e)
        ss = sounds(e, "chest")
        cc = (one(e, "chest", "audio_sets") or {}).get("chest", "Chest")
        r.note(f"{e}: 开箱={cs and cs['chest_open']}，音效 {[c for s, c in ss]}")
        r.ok(cs is not None and cs["chest_open"], f"{e}: 箱子应打开（Animator Open=true）")
        r.ok(cc in [c for s, c in ss], f"{e}: 应放 {cc} 音效")
        r.ok(one(e, "chest", "shot") is not None, f"{e}: 有开箱截图")


def c33_pool(r):
    for e in ENG:
        ps = {x["at"]: x for x in ev(e, "chest", "pool")}
        cs, _, _ = chest_vals(e)
        if not r.ok("before" in ps and cs is not None, f"{e}: 缺 pool 事件"):
            continue
        n0 = ps["before"]["n"]
        r.note(f"{e}: 池里 ChestCoins 开箱前 {n0}，弹出后剩 {cs['pool_left']}，"
               + "，".join(f"{k} 池 {v['n']} / 捡到 {v['coin']}" for k, v in ps.items() if k != "before"))
        r.ok(n0 == 20, f"{e}: 池大小应是 20")
        r.ok(cs["pool_left"] == n0 - cs["n"], f"{e}: 弹出 n 个后池里应少 n 个")
        last = ps.get("t8")
        if last:
            r.ok(last["n"] == cs["pool_left"] + last["coin"], f"{e}: 捡到的金币应回到池里（回收数 = 捡到数）")
    pp = one("godot", "chest", "pool_probe")
    if pp:
        r.note(f"godot 补测（只在 Godot 跑）：把角色放到场上剩下的 {pp['left']} 个金币之一上，捡到 {pp['coin']} 个，池 {pp['n_before']} → {pp['n']}")
        r.ok(pp["coin"] >= 1 and pp["n"] == pp["n_before"] + pp["coin"], "godot 补测：捡到的金币应回到池里（池增加数 = 捡到数）")
    for e in ENG:
        got = (ev(e, "chest", "pool") or [{}])[-1].get("coin", 0) if ev(e, "chest", "pool") else 0
        if e == "godot" and pp:
            got = max(got, pp["coin"])
        r.ok(got >= 1, f"{e}: 应至少有 1 个金币被捡到并回池，回池路径才算测到")
    u = {x["at"]: x["coin"] for x in ev("unity", "chest", "pool")}
    g = {x["at"]: x["coin"] for x in ev("godot", "chest", "pool")}
    if u and g:
        r.note(f"两边捡到的金币数：unity {u} / godot {g}（落点由物理决定，不要求相等）")


def c35_shake(r):
    for e in ENG:
        s = one(e, "basic", "shake")
        sr = one(e, "basic", "shake_ready")
        if not r.ok(s is not None and sr is not None, f"{e}: 没有 shake 事件"):
            continue
        r.note(f"{e}: Start 后 enabled={sr['enabled']}；Shake(3,30,300) 抖了 {s['secs']} 秒 / {s['frames']} 帧（{s['moved_frames']} 帧在动），"
               f"最大偏移 {s['max_off']}，结束偏差 ({s['end_dx']},{s['end_dy']})，结束后 enabled={s['enabled']}")
        r.ok(not sr["enabled"], f"{e}: Start 里应自己关掉（enabled=false）")
        lim = 3.0 + max(abs(sr["base_x"]), abs(sr["base_y"])) + 1e-3   # 下一个点取在 ±intensity 的方框里、相对 0 不相对 base
        r.ok(0.5 < s["max_off"] <= lim, f"{e}: 偏移应在 ±intensity(3)+|base| 之内且确实抖了")
        r.ok(abs(s["end_dx"]) < 1e-3 and abs(s["end_dy"]) < 1e-3, f"{e}: 抖完应回到原位")
        r.ok(not s["shaking"] and not s["enabled"] and s["count_left"] <= 0, f"{e}: 抖完应停下并关掉自己")
    u, g = one("unity", "basic", "shake"), one("godot", "basic", "shake")
    if u and g:
        r.ok(abs(u["frames"] - g["frames"]) <= max(4, 0.15 * u["frames"]), f"两边抖动帧数应接近：{u['frames']} vs {g['frames']}（目标点随机）")


def c41_windows(r):
    for e in ENG:
        ws = [(x["name"], x["open"], x.get("phase")) for x in ev(e, "ui", "window")]
        r.note(f"{e}: 弹窗事件 {ws}")
        for w, ph in (("Info Window", "info"), ("Help Window", "help")):
            seq = [o for n, o, p in ws if n == w]
            r.ok(seq[:2] == [True, False], f"{e}: {w} 应先打开、点关闭后关上")
        r.ok(len([x for x in ev(e, "ui", "shot") if x["file"].endswith(("_info.png", "_help.png"))]) == 2, f"{e}: 两个弹窗都有截图")


def c44_sound(r):
    for e in ENG:
        ss = ev(e, "ui", "sound_state")
        pre = one(e, "exit", "pre_exit")
        ld = one(e, "exit_check", "loaded")
        r.note(f"{e}: 点声音按钮两次 → " + "；".join(f"audio={x['audio']} 音量={x['listener']} 图标={x['sprite']}" for x in ss)
               + (f"；关声音后退出前 audio={pre['audio']}，重开后读到 audio={ld['audio']}" if pre and ld else ""))
        r.ok(len(ss) == 2 and not ss[0]["audio"] and ss[1]["audio"], f"{e}: 第一次点关、第二次点开")
        if len(ss) == 2:
            r.ok(ss[0]["is_disabled_sprite"] and not ss[1]["is_disabled_sprite"], f"{e}: 图标应在静音图标 / 默认图标间切换")
        r.ok(pre is not None and not pre["audio"], f"{e}: exit 场景关了声音")
        r.ok(ld is not None and ld["audio"], f"{e}: 声音开关原版不存档（只 Load 不 Save），重开应回到开")


def c45_share(r):
    u = [x["url"] for x in ev("unity", "ui", "share")]
    g = [x["url"] for x in ev("godot", "ui", "share")]
    r.note(f"unity 网址 {u}")
    r.note(f"godot 网址 {g}")
    r.ok(len(u) == 3 and u == g, "两边 3 个分享按钮拼出的网址应完全相同")
    for e in ENG:
        st = [x["state"] for x in ev(e, "ui", "share_panel")]
        r.note(f"{e}: 分享面板动画 {st}")
        r.ok(st == ["Open", "Close"], f"{e}: 分享按钮点一下展开（Open）、再点收起（Close）")


def c47_coinimg(r):
    for e in ENG:
        cs = ev(e, "ui", "coin_image") + ev(e, "chest", "coin_image")
        r.note(f"{e}: " + "；".join(f"enabled={x['enabled']} state={x['state']}" + (f" visible={x['visible']}" if 'visible' in x else "") for x in cs))
        r.ok(cs and all(not x["enabled"] for x in cs), f"{e}: 原版场景里 UICoinImage 组件是关着的，捡金币不播 Collect")
        r.ok(all(x["state"] != "Collect" for x in cs), f"{e}: 捡了金币后也不应在 Collect 动画")


def c48_rand(r):
    vals = {}
    for e in ENG:
        xs = [one(e, s, "rand_image") for s in ("basic", "spike", "saw", "water", "mace", "chest", "ui", "exit", "exit_check")]
        xs = [x for x in xs if x]
        if not r.ok(xs, f"{e}: 没有 rand_image"):
            continue
        idx = [x["index"] for x in xs]
        r.note(f"{e}: {len(xs)} 次启动挑到的序号 {idx}，候选 {xs[0]['n']} 个")
        r.ok(all(0 <= i < xs[0]["n"] for i in idx), f"{e}: 每次都应是候选里的一项（颜色 + 花纹 + 透明度对得上）")
        vals[e] = xs[0]
    if len(vals) == 2:
        uc = [it.split(":")[1:] for it in vals["unity"]["items"].split(";")]
        gc = [it.split(":")[1:] for it in vals["godot"]["items"].split(";")]
        r.ok(uc == gc, f"两边候选的颜色 / 透明度表应相同")
        us = [it.split(":")[0] for it in vals["unity"]["items"].split(";")]
        gs = [it.split(":")[0] for it in vals["godot"]["items"].split(";")]
        r.note(f"花纹：unity {us} / godot {gs}")


def c55_music(r):
    for e in ENG:
        m = one(e, "basic", "music")
        if r.ok(m is not None, f"{e}: 没有 music"):
            r.note(f"{e}: 背景音乐 {m['clip']}，循环={m['loop']}，在放={m['playing']}，音量 {m['volume']}")
            if m["clip"] == "null":
                r.note(f"{e}: 原版场景和 Audio Manager 预制体里 m_MusicClip 都是空的（fileID 0），PlayMusic 放的是空片段、不出声")
                r.ok(not m["playing"], f"{e}: 片段为空时应不在播放")
            else:
                r.ok(m["playing"] and m["loop"], f"{e}: 启动后应循环播放背景音乐")
    u, g = one("unity", "basic", "music"), one("godot", "basic", "music")
    if u and g:
        r.ok(u["clip"] == g["clip"] and u["loop"] == g["loop"] and u["playing"] == g["playing"] and near(u["volume"], g["volume"], 0.01),
             "两边音乐片段、循环、是否在放、音量应相同")


def c56_sfx(r):
    u, g = one("unity", "basic", "audio_sets"), one("godot", "basic", "audio_sets")
    if r.ok(u is not None and g is not None, "缺 audio_sets"):
        diff = [k for k in u if k not in ("ev", "t", "phase") and u.get(k) != g.get(k)]
        r.ok(not diff, f"AudioManager 里每个音效槽两边应是同一个片段：不同的 {diff}")
    pairs = {}
    for e in ENG:
        s = set()
        for sc in ("basic", "spike", "saw", "water", "mace", "chest", "ui", "exit"):
            s |= set(sounds(e, sc))
        pairs[e] = s
        r.note(f"{e}: 全部场景里出现过的（音源, 片段）{len(s)} 种")
    # 脚步声编号、落地声随机挑选两边可能不同，只比较去掉编号后的种类
    def norm(s):
        return {(a, b.split("_")[0]) for a, b in s}
    du = norm(pairs["unity"]) - norm(pairs["godot"])
    dg = norm(pairs["godot"]) - norm(pairs["unity"])
    r.ok(not du and not dg, f"两边放过的音效种类应相同：只在 unity {sorted(du)}；只在 godot {sorted(dg)}")
    for e in ENG:
        cl = [c for s, c in sounds(e, "ui") if s == "UI Audio Source"]
        r.ok("Click" in cl, f"{e}: 点按钮应放 Click")


def c58_mute(r):
    for e in ENG:
        ss = ev(e, "ui", "sound_state")
        r.note(f"{e}: 音量 " + " → ".join(str(x["listener"]) for x in ss))
        r.ok(len(ss) == 2 and ss[0]["listener"] == 0 and near(ss[1]["listener"], 1, 0.001), f"{e}: 关声音 = 全局音量 0，开 = 1")


def c60_exit(r):
    for e in ENG:
        a = L(e, "exit") or []
        clicks = [(x["name"], x.get("phase")) for x in a if x.get("ev") == "click"]
        alive = one(e, "exit", "alive")
        q = one(e, "exit", "quitting")
        nq = one(e, "exit", "no_quit")
        pre = one(e, "exit", "pre_exit")
        ld = one(e, "exit_check", "loaded")
        r.note(f"{e}: 暂停界面点退出后 1 秒仍在运行={alive is not None}；开始界面点退出 → 退出={q is not None and q.get('phase') == 'start_exit'}"
               + (f"；退出前 金币 {pre['coin']} 分数 {pre['score']} 最高 {pre['high']}，重开读到 金币 {ld['coin']} 上局 {ld['last']} 最高 {ld['high']}" if pre and ld else ""))
        r.ok(alive is not None, f"{e}: 暂停界面的退出按钮原版没接回调，点了应无反应")
        r.ok(q is not None and q.get("phase") == "start_exit" and nq is None, f"{e}: 开始界面的退出按钮应退出程序")
        if pre and ld:
            r.ok(ld["coin"] == pre["coin"], f"{e}: 退出时应存金币")
            r.ok(near(ld["last"], pre["score"], 0.01), f"{e}: 退出时上局分数 = 当前分数")
            r.ok(near(ld["high"], max(pre["high"], pre["score"]), 0.01), f"{e}: 退出时最高分 = max(最高, 当前)")
        es = ev(e, "ui", "escape")
        r.note(f"{e}: Esc 两次 → 暂停界面 {[x['pause_open'] for x in es]}（{es[0]['method'] if es else ''}）")
        if es and not es[0]["method"].startswith("skipped"):
            r.ok([x["pause_open"] for x in es] == [True, False], f"{e}: Esc 第一次暂停、第二次继续")
        elif es:
            r.note(f"{e}: Esc 没发出去（{es[0]['method']}），这条不计")
    bk = ev("godot", "ui", "back")
    r.note(f"godot: 安卓返回键（GO_BACK 通知）两次 → 暂停界面 {[x.get('pause_open') for x in bk]}，quit_on_go_back={bk[0].get('quit_on_go_back') if bk else None}")
    r.ok([x.get("pause_open") for x in bk] == [True, False] and one("godot", "ui", "quitting") is None or
         (one("godot", "ui", "quitting") or {}).get("phase") not in ("back",),
         "godot: 返回键应和 Unity（返回键 = Esc）一样切换暂停、不退出")


CHECKS = [
    (3, "翻滚", c3_roll),
    (13, "脚步 / 起跳 / 落地音效", c13_steps),
    (23, "尖刺", c23_spike),
    (24, "锯子", c24_saw),
    (25, "狼牙棒", c25_mace),
    (27, "路径移动", c27_path),
    (28, "敌人 Kill 接口", c28_kill),
    (31, "带刚体的金币", c31_coins),
    (32, "宝箱", c32_chest),
    (33, "对象池", c33_pool),
    (35, "相机震动", c35_shake),
    (41, "弹窗", c41_windows),
    (44, "声音开关 + 存档", c44_sound),
    (45, "分享", c45_share),
    (47, "金币图标动画", c47_coinimg),
    (48, "随机图", c48_rand),
    (55, "背景音乐", c55_music),
    (56, "音效", c56_sfx),
    (58, "全局静音", c58_mute),
    (60, "退出 / 返回键 / 退出存档", c60_exit),
]


def main():
    res = []
    for n, name, fn in CHECKS:
        r = R()
        try:
            fn(r)
        except Exception as ex:  # noqa: BLE001
            r.fails.append(f"比对脚本出错：{type(ex).__name__}: {ex}")
        res.append({"n": n, "name": name, "ok": not r.fails, "notes": r.notes, "fails": r.fails})
    ok = sum(1 for x in res if x["ok"])
    md = [f"# G1 场景测试比对（{ok}/{len(res)} 一致）", "",
          f"数据：`{ROOT}/unity/<场景>/g1.log`、`{ROOT}/godot/<场景>/g1.log`。规则见 tools/g1/g1_diff.py。", ""]
    for x in res:
        md.append(f"## #{x['n']} {x['name']}：{'一致' if x['ok'] else '不一致'}")
        md.append("")
        for t in x["notes"]:
            md.append(f"- {t}")
        for t in x["fails"]:
            md.append(f"- **不过**：{t}")
        md.append("")
    open(os.path.join(ROOT, "G1-diff.md"), "w", encoding="utf-8").write("\n".join(md))
    json.dump(res, open(os.path.join(ROOT, "G1-diff.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    for x in res:
        print(f"#{x['n']:<3}{'一致' if x['ok'] else '不一致'}  {x['name']}" + ("" if x["ok"] else "  ← " + x["fails"][0][:120]))
    print(f"{ok}/{len(res)} 一致")


if __name__ == "__main__":
    main()
