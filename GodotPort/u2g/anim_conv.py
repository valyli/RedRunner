#!/usr/bin/env python3
"""Unity 动画（.anim + .controller）→ Godot AnimationLibrary（.tres）+ 控制器 JSON（给 scripts/u/u_animator.gd 解释）。

- 曲线：Unity 关键帧是 Hermite 插值（inSlope/outSlope），这里在 Python 里按原公式求值，60 帧/秒烘焙成线性关键帧，
  再把线性插值能还原（误差 < 1e-4）的中间点删掉。斜率无穷大 = 阶梯。
- 属性映射（轨道路径相对 Animator 所在物体）：
    Transform 位置 / 欧拉角 z / 缩放 → position:x/y（×100，y 取反）、rotation（取反、弧度）、scale:x/y
    RectTransform 锚点位置 / 尺寸 → u_rect.gd 的 anchored_position:x/y、size_delta:x/y；缩放 → scale
    SpriteRenderer m_Sprite → texture + offset（离散轨道）；m_Color → self_modulate
    Image/Text m_Color → self_modulate；CanvasGroup m_Alpha → CanvasGroup 节点的 alpha
- 动画事件 → 方法轨道，调 Animator 节点的 send_message(函数名, 参数)。
- Write Defaults：同一个控制器里别的片段动到、这个片段没动的属性，补一条常量轨道（值 = 场景初始值），
  这样切状态时和 Unity 一样回到默认值。
- 同一个控制器挂在结构相同的多个物体上（比如每个块里的金币），生成的库内容一样，按内容哈希只存一份。
"""
import math, os, re, json, hashlib
import unity_yaml as UY
from tscn import Doc, Raw, num, v2, col, nodepath, sname, pf32, safe_name

FPS = 60.0
_ctrl_done = {}
_lib_done = {}


# ---------------- 曲线求值 ----------------
def _inf(s):
    try:
        s = float(s)
    except (TypeError, ValueError):
        return True
    return math.isinf(s) or abs(s) > 1e30


def eval_curve(keys, t):
    """keys: [(time, value, inSlope, outSlope)]，Unity Hermite；前后都按 clamp"""
    if not keys:
        return 0.0
    if t <= keys[0][0]:
        return keys[0][1]
    if t >= keys[-1][0]:
        return keys[-1][1]
    for i in range(len(keys) - 1):
        t0, v0, _, o0 = keys[i]
        t1, v1, i1, _ = keys[i + 1]
        if t0 <= t <= t1:
            dt = t1 - t0
            if dt <= 0:
                return v1
            if _inf(o0) or _inf(i1):
                return v0
            s = (t - t0) / dt
            s2, s3 = s * s, s * s * s
            h00 = 2 * s3 - 3 * s2 + 1
            h10 = s3 - 2 * s2 + s
            h01 = -2 * s3 + 3 * s2
            h11 = s3 - s2
            return h00 * v0 + h10 * dt * float(o0) + h01 * v1 + h11 * dt * float(i1)
    return keys[-1][1]


def bake(keys, length, f=lambda v: v):
    """烘焙成 [(t, v)]，然后删掉线性可还原的点"""
    times = set(k[0] for k in keys if 0 <= k[0] <= length + 1e-6)
    n = int(math.ceil(length * FPS - 1e-6))
    for i in range(n + 1):
        times.add(min(length, i / FPS))
    pts = []
    for t in sorted(times):
        # 阶梯：关键帧时刻取右侧值，前一刻再补一个左侧值
        v = f(eval_curve(keys, t))
        pts.append((t, v))
    # 阶梯边界：斜率无穷的关键帧，前面紧挨着补一点保持旧值
    extra = []
    for i in range(1, len(keys)):
        if _inf(keys[i - 1][3]) or _inf(keys[i][2]):
            t = keys[i][0]
            if 0 < t <= length:
                extra.append((max(0.0, t - 1e-4), f(keys[i - 1][1])))
    pts = sorted(pts + extra)
    return _simplify(pts)


def _simplify(pts, eps=1e-4):
    if len(pts) <= 2:
        if len(pts) == 2 and abs(pts[0][1] - pts[1][1]) < eps:
            return [pts[0]]
        return pts
    out = [pts[0]]
    for i in range(1, len(pts) - 1):
        a = out[-1]
        b = pts[i]
        c = pts[i + 1]
        if c[0] - a[0] <= 0:
            continue
        lin = a[1] + (c[1] - a[1]) * (b[0] - a[0]) / (c[0] - a[0])
        if abs(lin - b[1]) > eps * max(1.0, abs(b[1])):
            out.append(b)
    out.append(pts[-1])
    if all(abs(p[1] - out[0][1]) < eps for p in out):
        return [out[0]]
    return out


# ---------------- 场景节点查询 ----------------
def _node_index(sc):
    idx = {}
    for n in sc.doc.nodes:
        if n['parent'] is None:
            p = '.'
        elif n['parent'] == '.':
            p = n['name']
        else:
            p = n['parent'] + '/' + n['name']
        idx[p] = n
    return idx


_NUM = re.compile(r'-?[\d.]+(?:e-?\d+)?|inf|-inf')


def _parse(v):
    if isinstance(v, (int, float)):
        return [float(v)]
    if isinstance(v, str) and '(' in v:
        return [float(x) for x in _NUM.findall(v.split('(', 1)[1])]
    return None


def _default(node, prop, sub):
    """场景里这个节点属性的初始值（没写 = Godot 默认）"""
    p = node['props'].get(prop) if node else None
    vals = _parse(p) if p is not None else None
    defaults = {'position': [0, 0], 'scale': [1, 1], 'rotation': [0], 'self_modulate': [1, 1, 1, 1],
                'modulate': [1, 1, 1, 1], 'anchored_position': [0, 0], 'size_delta': [100, 100], 'alpha': [1],
                'offset': [0, 0]}
    if vals is None:
        vals = defaults.get(prop, [0])
    i = {'x': 0, 'y': 1, 'r': 0, 'g': 1, 'b': 2, 'a': 3, '': 0}[sub]
    return vals[i] if i < len(vals) else 0.0


def _find_go(sc, g, upath):
    """Unity 动画路径（a/b/c，相对 Animator 物体）→ GOInfo"""
    if not upath:
        return g
    cur = g
    for part in upath.split('/'):
        nxt = next((c for c in cur.children if c.name == part), None)
        if nxt is None:
            return None
        cur = nxt
    return cur


# ---------------- 控制器 ----------------
def controller_json(sc, ctrl_rel):
    if ctrl_rel in _ctrl_done:
        return _ctrl_done[ctrl_rel]
    objs = UY.load(os.path.join(sc.pr.root, ctrl_rel))
    ac = next(o for o in objs.values() if o.type == 'AnimatorController')
    clips = {}   # guid → 动画名

    def clip_name(ref):
        guid = (ref or {}).get('guid')
        if not guid:
            return None
        if guid not in clips:
            rel = sc.pr.ref_path(ref)
            base = os.path.splitext(os.path.basename(rel))[0] if rel else guid[:8]
            n, i = base, 2
            while n in clips.values():
                n = f'{base} {i}'
                i += 1
            clips[guid] = n
        return clips[guid]

    def motion(ref):
        if not ref or not ref.get('fileID'):
            return None
        if ref.get('guid'):
            return clip_name(ref)
        bt = objs.get(ref['fileID'])
        if bt is None or bt.type != 'BlendTree':
            return None
        if int(bt.d.get('m_BlendType', 0)) != 0:
            sc.log.warn(f'{ctrl_rel}: 2D 混合树按 1D（第一个参数）处理')
        ch = []
        for c in bt.d.get('m_Childs') or []:
            m = motion(c.get('m_Motion'))
            if isinstance(m, dict):
                sc.log.warn(f'{ctrl_rel}: 嵌套混合树只取第一层')
                continue
            ch.append({'motion': m or '', 'threshold': float(c.get('m_Threshold', 0)),
                       'timescale': float(c.get('m_TimeScale', 1))})
        return {'param': bt.d.get('m_BlendParameter', ''), 'children': ch}

    def trans(t):
        d = t.d
        dst = objs.get((d.get('m_DstState') or {}).get('fileID'))
        if (d.get('m_DstStateMachine') or {}).get('fileID'):
            sc.log.warn(f'{ctrl_rel}: 转到子状态机的转换没处理')
        if d.get('m_Mute'):
            return None
        return {'dst': dst.d['m_Name'] if dst else '',
                'conds': [[int(c['m_ConditionMode']), c['m_ConditionEvent'], float(c.get('m_EventTreshold', 0))]
                          for c in d.get('m_Conditions') or []],
                'has_exit': bool(d.get('m_HasExitTime', 0)), 'exit_time': float(d.get('m_ExitTime', 0)),
                'duration': float(d.get('m_TransitionDuration', 0)), 'fixed': bool(d.get('m_HasFixedDuration', 1)),
                'offset': float(d.get('m_TransitionOffset', 0)), 'is_exit': bool(d.get('m_IsExit', 0)),
                'can_self': bool(d.get('m_CanTransitionToSelf', 1))}

    params = []
    for p in ac.d.get('m_AnimatorParameters') or []:
        ty = int(p['m_Type'])
        dv = {1: float(p.get('m_DefaultFloat', 0)), 3: int(p.get('m_DefaultInt', 0)), 4: bool(p.get('m_DefaultBool', 0)),
              9: False}.get(ty, 0)
        params.append({'name': p['m_Name'], 'type': ty, 'default': dv})
    layers = []
    for L in ac.d.get('m_AnimatorLayers') or []:
        sm = objs[L['m_StateMachine']['fileID']]
        if sm.d.get('m_ChildStateMachines'):
            sc.log.warn(f'{ctrl_rel}: 子状态机没展开')
        states = {}
        wd = {}
        for cs in sm.d.get('m_ChildStates') or []:
            st = objs[cs['m_State']['fileID']]
            sd = st.d
            trs = [x for x in (trans(objs[t['fileID']]) for t in sd.get('m_Transitions') or []) if x]
            states[sd['m_Name']] = {'motion': motion(sd.get('m_Motion')), 'speed': float(sd.get('m_Speed', 1)),
                                    'speed_param': sd.get('m_SpeedParameter') if sd.get('m_SpeedParameterActive') else '',
                                    'transitions': trs, 'write_defaults': bool(sd.get('m_WriteDefaultValues', 1))}
        any_t = [x for x in (trans(objs[t['fileID']]) for t in sm.d.get('m_AnyStateTransitions') or []) if x]
        dfl = objs.get((sm.d.get('m_DefaultState') or {}).get('fileID'))
        if int(L.get('m_BlendingMode', 0)) != 0:
            sc.log.warn(f'{ctrl_rel}: 叠加层按覆盖层处理')
        layers.append({'name': L.get('m_Name', ''), 'default': dfl.d['m_Name'] if dfl else '', 'states': states,
                       'any': any_t, 'weight': float(L.get('m_DefaultWeight', 1))})
        if sm.d.get('m_EntryTransitions'):
            sc.log.warn(f'{ctrl_rel}: 入口转换没处理')
    data = {'params': params, 'layers': layers}
    name = os.path.splitext(os.path.basename(ctrl_rel))[0]
    res = f'res://converted/controllers/{name}.json'
    out = os.path.join(sc.adb.gd, res[len('res://'):])
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, 'w', encoding='utf-8') as f:
        json.dump(data, f, ensure_ascii=False, indent=1)
    # 片段 guid → 名字 一并记下
    _ctrl_done[ctrl_rel] = (res, clips)
    sc.log.inc('controllers')
    return _ctrl_done[ctrl_rel]


# ---------------- 动画库 ----------------
def for_animator(sc, g, ctrl_rel):
    json_res, clips = controller_json(sc, ctrl_rel)
    idx = _node_index(sc)
    anim_path = g.comp_path[[c for c in g.comps if c.type == 'Animator'][0].fid]
    lib = Doc('resource', 'AnimationLibrary')
    tracks_per_clip = {}
    all_props = {}  # (path, prop) → 默认值
    for guid, aname in clips.items():
        rel = sc.pr.guid2path.get(guid)
        if not rel:
            continue
        clip = next(iter(UY.load(os.path.join(sc.pr.root, rel)).values())).d
        tracks_per_clip[aname] = (clip, _clip_tracks(sc, g, clip, rel, idx, lib, anim_path))
        for (p, kind), tr in tracks_per_clip[aname][1].items():
            if kind == 'value' and (p, kind) not in all_props:
                all_props[(p, kind)] = tr['default']
    data = {}
    for aname, (clip, tracks) in tracks_per_clip.items():
        st = clip.get('m_AnimationClipSettings') or {}
        length = max(float(st.get('m_StopTime', 0)) - float(st.get('m_StartTime', 0)), 1.0 / FPS)
        props = {'resource_name': aname, 'length': length, 'step': 1.0 / FPS}
        if st.get('m_LoopTime'):
            props['loop_mode'] = 1
        i = 0
        merged = dict(tracks)
        for key, dflt in all_props.items():
            if key not in merged and dflt is not None:
                merged[key] = {'path': key[0], 'times': [0.0], 'values': [dflt], 'update': 1 if isinstance(dflt, Raw) else 0,
                               'default': dflt}
        for key in sorted(merged, key=lambda k: (k[1] != 'value', k[0])):
            tr = merged[key]
            pre = f'tracks/{i}/'
            if key[1] == 'method':
                props[pre + 'type'] = 'method'
                props[pre + 'imported'] = False
                props[pre + 'enabled'] = True
                props[pre + 'path'] = nodepath(tr['path'])
                props[pre + 'interp'] = 1
                props[pre + 'loop_wrap'] = True
                props[pre + 'keys'] = {'times': pf32(tr['times']), 'transitions': pf32([1] * len(tr['times'])),
                                       'values': tr['values']}
            else:
                props[pre + 'type'] = 'value'
                props[pre + 'imported'] = False
                props[pre + 'enabled'] = True
                props[pre + 'path'] = nodepath(tr['path'])
                props[pre + 'interp'] = 0 if tr['update'] == 1 else 1
                props[pre + 'loop_wrap'] = True
                props[pre + 'keys'] = {'times': pf32(tr['times']), 'transitions': pf32([1] * len(tr['times'])),
                                       'update': tr['update'], 'values': tr['values']}
            i += 1
        data[aname] = lib.sub_res('Animation', props)
        sc.log.inc('clips')
    lib.res_props['_data'] = Raw('{\n' + ',\n'.join(f'{sname(k)}: {v}' for k, v in data.items()) + '\n}')
    text = lib.text()
    h = hashlib.sha1(text.encode('utf-8')).hexdigest()[:10]
    name = safe_name(os.path.splitext(os.path.basename(ctrl_rel))[0])
    res = f'res://converted/anims/{name}_{h}.tres'
    if res not in _lib_done:
        out = os.path.join(sc.adb.gd, res[len('res://'):])
        os.makedirs(os.path.dirname(out), exist_ok=True)
        with open(out, 'w', encoding='utf-8') as f:
            f.write(text)
        _lib_done[res] = True
        sc.log.inc('anim_libs')
    return res, json_res


def _clip_tracks(sc, g, clip, rel, idx, lib, anim_path):
    st = clip.get('m_AnimationClipSettings') or {}
    length = max(float(st.get('m_StopTime', 0)) - float(st.get('m_StartTime', 0)), 1.0 / FPS)
    tracks = {}

    def keys1(cv, comp=None):
        out = []
        for k in (cv.get('curve') or {}).get('m_Curve') or []:
            if comp is None:
                out.append((float(k['time']), float(k['value']), k.get('inSlope', 0), k.get('outSlope', 0)))
            else:
                out.append((float(k['time']), float(k['value'][comp]), (k.get('inSlope') or {}).get(comp, 0),
                            (k.get('outSlope') or {}).get(comp, 0)))
        return out

    def add_value(tg_path, prop, sub, keys, f, node):
        path = sc.rel(g.path, tg_path) + ':' + prop + (':' + sub if sub else '')
        pts = bake(keys, length, f)
        tracks[(path, 'value')] = {'path': path, 'times': [p[0] for p in pts], 'values': [p[1] for p in pts],
                                   'update': 0, 'default': _default(node, prop, sub)}

    for cv in clip.get('m_PositionCurves') or []:
        tg = _find_go(sc, g, cv.get('path') or '')
        if tg is None:
            sc.log.warn(f'{rel}: 路径 {cv.get("path")} 在 {sc.out_res} 里找不到')
            continue
        if tg.kind in ('control', 'canvas'):
            sc.log.warn(f'{rel}: UI 物体的 Transform 位置动画没转')
            continue
        node = idx.get(tg.path)
        add_value(tg.path, 'position', 'x', keys1(cv, 'x'), lambda v: v * 100, node)
        add_value(tg.path, 'position', 'y', keys1(cv, 'y'), lambda v: -v * 100, node)
    for cv in clip.get('m_EulerCurves') or []:
        tg = _find_go(sc, g, cv.get('path') or '')
        if tg is None:
            sc.log.warn(f'{rel}: 路径 {cv.get("path")} 在 {sc.out_res} 里找不到')
            continue
        ky = keys1(cv, 'y')
        if any(abs(abs(k[1]) - 180) < 30 for k in ky):
            sc.log.warn(f'{rel}: {cv.get("path")} 绕 Y 轴翻转 180° 的欧拉角动画只转了 z 角（2D 下会少一次镜像）')
        add_value(tg.path, 'rotation', '', keys1(cv, 'z'), lambda v: -math.radians(v), idx.get(tg.path))
    for cv in clip.get('m_ScaleCurves') or []:
        tg = _find_go(sc, g, cv.get('path') or '')
        if tg is None:
            sc.log.warn(f'{rel}: 路径 {cv.get("path")} 在 {sc.out_res} 里找不到')
            continue
        p = tg.scale_on or tg.path
        add_value(p, 'scale', 'x', keys1(cv, 'x'), lambda v: v, idx.get(p))
        add_value(p, 'scale', 'y', keys1(cv, 'y'), lambda v: v, idx.get(p))
    for cv in clip.get('m_FloatCurves') or []:
        tg = _find_go(sc, g, cv.get('path') or '')
        attr = cv.get('attribute', '')
        cls = int(cv.get('classID', 0))
        if tg is None:
            sc.log.warn(f'{rel}: 路径 {cv.get("path")} 在 {sc.out_res} 里找不到')
            continue
        m = re.match(r'(m_\w+)\.(\w)$', attr)
        if cls == 224 and m and m.group(1) in ('m_AnchoredPosition', 'm_SizeDelta'):
            prop = 'anchored_position' if m.group(1) == 'm_AnchoredPosition' else 'size_delta'
            add_value(tg.path, prop, m.group(2), keys1(cv), lambda v: v, idx.get(tg.path))
        elif cls in (114, 212) and m and m.group(1) == 'm_Color':
            p = tg.path if cls == 114 else (tg.sprite_path or tg.path)
            add_value(p, 'self_modulate', m.group(2), keys1(cv), lambda v: v, idx.get(p))
        elif cls == 225 and attr == 'm_Alpha':
            cgc = next((c for c in tg.comps if c.type == 'CanvasGroup'), None)
            p = tg.comp_path[cgc.fid]
            add_value(p, 'alpha', '', keys1(cv), lambda v: v, idx.get(p))
        else:
            sc.log.warn(f'{rel}: 没转的浮点曲线 classID={cls} {attr}')
    for cv in clip.get('m_PPtrCurves') or []:
        tg = _find_go(sc, g, cv.get('path') or '')
        if tg is None or cv.get('attribute') != 'm_Sprite':
            sc.log.warn(f'{rel}: 没转的引用曲线 {cv.get("attribute")} @ {cv.get("path")}')
            continue
        p = tg.sprite_path or tg.path
        node = idx.get(p)
        ts, tex, offs = [], [], []
        for k in cv.get('curve') or []:
            sp = sc.adb.sprite(k['value'])
            if sp is None:
                continue
            ts.append(float(k['time']))
            tex.append(lib.ext_res('Texture2D', sp['tex']))
            w, h = sp['size']
            px, py = sp['pivot']
            offs.append(v2((0.5 - px) * w, (py - 0.5) * h))
        if not ts:
            continue
        path = sc.rel(g.path, p)
        dt = node['props'].get('texture') if node else None
        tracks[(path + ':texture', 'value')] = {'path': path + ':texture', 'times': ts, 'values': tex, 'update': 1,
                                                'default': None}
        tracks[(path + ':offset', 'value')] = {'path': path + ':offset', 'times': ts, 'values': offs, 'update': 1,
                                               'default': node['props'].get('offset', v2(0, 0)) if node else v2(0, 0)}
        sc.log.inc('sprite_tracks')
    evs = clip.get('m_Events') or []
    if evs:
        path = sc.rel(g.path, anim_path)
        vals = []
        for e in evs:
            arg = None
            if e.get('data'):
                arg = e['data']
            elif float(e.get('floatParameter', 0) or 0):
                arg = float(e['floatParameter'])
            elif int(e.get('intParameter', 0) or 0):
                arg = int(e['intParameter'])
            vals.append({'args': [e['functionName'], arg], 'method': sname('send_message')})
        # 同一时刻的多个事件：Godot 一条轨道同一时刻只留一个关键帧，往后错开 0.1 毫秒
        ts = []
        for e in evs:
            t = float(e['time'])
            while ts and t <= ts[-1]:
                t = ts[-1] + 1e-4
            ts.append(t)
        tracks[(path, 'method')] = {'path': path, 'times': ts, 'values': vals}
        sc.log.inc('anim_events', len(evs))
    # 精灵贴图的默认值不好在资源库里引用场景里的外部资源，Write Defaults 不补 texture 轨道
    for k in [k for k, t in tracks.items() if k[1] == 'value' and t.get('default') is None]:
        tracks[k]['default'] = None
    return {k: v for k, v in tracks.items()}
