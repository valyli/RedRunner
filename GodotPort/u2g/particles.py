#!/usr/bin/env python3
"""Unity ParticleSystem（Shuriken）→ Godot CPUParticles2D 属性。

只转本工程用到的模块（按 96 个粒子系统统计）：Initial（寿命 / 速度 / 大小 / 颜色 / 重力 / 最大数量）、Emission（速率 / 爆发）、
Shape（圆 10 / 单边线段 12 / 圆锥 4）、Size over Lifetime。
差异（FEATURES 里标 ⚠️）：
- Collision 模块（金币 / 宝箱星星、水花、血）：CPUParticles2D 不能和物理世界碰撞，改由 U 层脚本粒子模拟
  （metadata/ucollide = [bounce, dampen, radiusScale, collidesWith 层掩码]，见 scripts/u/u_ps_collide.gd）。
- 圆形发射：Unity 是从圆心往外射，Godot 方向和出生位置不相关（spread 180 随机方向）。
- 爆发数量 [min,max] 随机 → Godot 粒子数量固定，取平均。
- Velocity over Lifetime（跑步 / 跳跃烟）没转。
- 粒子着色器 10721（内置旧版粒子 Alpha Blended）按普通 Alpha 混合画；_TintColor 0.5 在旧版粒子着色器里 ×2 = 原色，所以不另外调色。
  这个着色器不算光照；Godot 默认的 2D 着色器带光照代码，入门机上每个像素更贵。g6 系列在 U 层给没有材质的粒子统一加无光照材质
  （redrunner-godot-g6/scripts/u/u.gd 的 unlit_on，EXP-0078 p12），这里不改输出，主工程 redrunner-godot 保持原样。
"""
import math, os
import unity_yaml as UY
from tscn import Raw, num, v2, col, pf32


def _mm(x):
    """MinMaxCurve → (min, max, 曲线或 None)"""
    if not isinstance(x, dict):
        return 0.0, 0.0, None
    s = int(x.get('minMaxState', 0))
    sc = float(x.get('scalar', 0))
    if s == 0:
        return sc, sc, None
    if s == 3:
        return float(x.get('minScalar', 0)), sc, None
    keys = (x.get('maxCurve') or {}).get('m_Curve') or []
    return sc, sc, keys


def _grad(g):
    """Unity Gradient → (offsets, colors)"""
    nc, na = int(g.get('m_NumColorKeys', 2)), int(g.get('m_NumAlphaKeys', 2))
    ck = [(g[f'ctime{i}'] / 65535.0, g[f'key{i}']) for i in range(nc)]
    ak = [(g[f'atime{i}'] / 65535.0, float(g[f'key{i}']['a'])) for i in range(na)]

    def at(keys, t, f):
        if t <= keys[0][0]:
            return f(keys[0][1])
        for i in range(len(keys) - 1):
            if keys[i][0] <= t <= keys[i + 1][0]:
                d = keys[i + 1][0] - keys[i][0]
                s = 0 if d <= 0 else (t - keys[i][0]) / d
                a, b = f(keys[i][1]), f(keys[i + 1][1])
                return [x + (y - x) * s for x, y in zip(a, b)]
        return f(keys[-1][1])
    ts = sorted(set([t for t, _ in ck] + [t for t, _ in ak]))
    cols = []
    for t in ts:
        r, gg, b = at(ck, t, lambda c: [float(c['r']), float(c['g']), float(c['b'])])
        a = at(ak, t, lambda a: [a])[0]
        cols.append((r, gg, b, a))
    return ts, cols


def _gradient_res(sc, ts, cols):
    return sc.doc.sub_res('Gradient', {
        'offsets': pf32(ts),
        'colors': Raw('PackedColorArray(' + ', '.join(', '.join(num(x) for x in c) for c in cols) + ')')})


def _curve_res(sc, keys, mul=1.0):
    data = []
    for k in keys:
        def sl(s):
            try:
                s = float(s)
            except (TypeError, ValueError):
                return 0.0
            return 0.0 if math.isinf(s) or abs(s) > 1e6 else s * mul
        data.append(f'Vector2({num(float(k["time"]))}, {num(float(k["value"]) * mul)}), {num(sl(k.get("inSlope", 0)))}, '
                    f'{num(sl(k.get("outSlope", 0)))}, 0, 0')
    return sc.doc.sub_res('Curve', {'_data': Raw('[' + ', '.join(data) + ']'), 'point_count': len(keys)})


def _dir_from_rot(q):
    """粒子系统物体的 3D 旋转 → 局部 +Z（圆锥发射方向）在 XY 平面上的投影（Godot 方向，y 向下）"""
    x, y, z, w = (float(q.get(k, d)) for k, d in (('x', 0), ('y', 0), ('z', 0), ('w', 1)))
    zx = 2 * (x * z + y * w)
    zy = 2 * (y * z - x * w)
    if abs(zx) + abs(zy) < 0.2:
        return (0.0, -1.0)
    l = math.hypot(zx, zy)
    return (zx / l, -zy / l)


def convert(sc, g, ps):
    d = ps.d
    ini = d.get('InitialModule') or {}
    em = d.get('EmissionModule') or {}
    sh = d.get('ShapeModule') or {}
    p = {}
    rend = next((c for c in g.comps if c.type == 'ParticleSystemRenderer'), None)
    tex_px = 64.0
    if rend is not None:
        from scene_conv import sort_z
        z = sort_z(int(rend.d.get('m_SortingLayerID', 0)), rend.d.get('m_SortingOrder', 0))
        if z:
            p['z_index'] = z
        p['z_as_relative'] = False
        if not rend.d.get('m_Enabled', 1):
            p['visible'] = False
        mats = rend.d.get('m_Materials') or []
        mrel = sc.pr.ref_path(mats[0]) if mats else None
        if mrel:
            mo = next(iter(UY.load(os.path.join(sc.pr.root, mrel)).values())).d
            texs = ((mo.get('m_SavedProperties') or {}).get('m_TexEnvs')) or []
            for t in texs:
                if '_MainTex' in t:
                    trel = sc.pr.ref_path(t['_MainTex'].get('m_Texture'))
                    if trel:
                        p['texture'] = sc.doc.ext_res('Texture2D', sc.adb.ensure(trel))
                        w, h, f, _ = sc.adb.tex_info(trel)
                        tex_px = max(w, h) * f or 64.0
            shader = (mo.get('m_Shader') or {}).get('fileID')
            if shader not in (10721,):
                sc.log.warn(f'{sc.out_res}: 粒子材质 {mrel} 着色器 {shader} 按 Alpha 混合画')
    life_min, life_max, _ = _mm(ini.get('startLifetime'))
    life = max(life_max, 0.01)
    p['lifetime'] = life
    if life_max > 0 and life_min < life_max:
        p['lifetime_randomness'] = 1 - life_min / life_max
    sp_min, sp_max, _ = _mm(ini.get('startSpeed'))
    p['initial_velocity_min'] = sp_min * 100
    p['initial_velocity_max'] = sp_max * 100
    s_min, s_max, _ = _mm(ini.get('startSize'))
    # Max Particle Size（Renderer 模块，默认 0.5）不转：Unity 按视口**宽度**的比例限制（Camera::CalculateFarPlaneWorldSpaceLength
    # 取的是远平面横向长度），横屏手机上半宽 ≈ 1.1 倍屏高，本工程最大的云（Mint 100 单位 @ z110）也到不了，不起作用。
    # 12/24 试过按视口高度限制，Unity 截图里有 800 px 宽的单朵近云（> 半个屏高 540 px），证明不是按高度，已撤回。
    p['scale_amount_min'] = s_min * 100 / tex_px
    p['scale_amount_max'] = s_max * 100 / tex_px
    r_min, r_max, _ = _mm(ini.get('startRotation'))
    if r_min or r_max:
        p['angle_min'] = -math.degrees(r_max)
        p['angle_max'] = -math.degrees(r_min)
    gm, _, _ = _mm(ini.get('gravityModifier'))
    p['gravity'] = v2(0, 981 * gm)
    maxp = int(ini.get('maxNumParticles', 1000))
    # 颜色
    scol = ini.get('startColor') or {}
    cm = int(scol.get('minMaxState', 0))
    if cm == 0:
        c = scol.get('maxColor') or {}
        if any(abs(float(c.get(k, 1)) - 1) > 1e-6 for k in 'rgba'):
            p['color'] = col(c)
    elif cm == 2:
        p['color_initial_ramp'] = _gradient_res(sc, [0, 1], [tuple(float(scol['minColor'][k]) for k in 'rgba'),
                                                             tuple(float(scol['maxColor'][k]) for k in 'rgba')])
    else:
        ts, cols = _grad(scol.get('maxGradient') or {})
        p['color_initial_ramp'] = _gradient_res(sc, ts, cols)
    # 大小随寿命
    szm = d.get('SizeModule') or {}
    if szm.get('enabled'):
        mn, mx, keys = _mm(szm.get('curve'))
        if keys:
            p['scale_amount_curve'] = _curve_res(sc, keys, mx)
    # 发射
    looping = bool(d.get('looping', 1))
    rate, _, _ = _mm(em.get('rateOverTime'))
    bursts = em.get('m_Bursts') or []
    if em.get('enabled', 1) and bursts:
        b0, b1, _ = _mm(bursts[0].get('countCurve'))
        n = int(round((b0 + b1) / 2))
        p['amount'] = max(1, min(maxp, n))
        p['explosiveness'] = 1.0
        if b0 != b1:
            sc.log.inc('ps_burst_avg')
    else:
        p['amount'] = max(1, min(maxp, int(math.ceil(rate * life))))
        if rate * life < 1:
            # 速率极低（远景云 0.02/秒）：Godot 至少 1 个；寿命按 1/速率 放慢发射节奏
            p['lifetime'] = max(life, 1.0 / max(rate, 1e-6))
    p['one_shot'] = not looping
    p['emitting'] = bool(d.get('playOnAwake', 1)) and bool(em.get('enabled', 1))
    if d.get('prewarm') and looping:
        p['preprocess'] = p['lifetime']
    p['local_coords'] = int(d.get('moveWithTransform', 0)) == 0
    # 形状
    st = int(sh.get('type', 0)) if sh.get('enabled', 1) else -1
    rad = float((sh.get('radius') or {}).get('value', 1)) * 100
    arc = float((sh.get('arc') or {}).get('value', 360))
    if st == 10:
        p['emission_shape'] = 1
        p['emission_sphere_radius'] = rad
        if arc >= 359:
            p['direction'] = v2(1, 0)
            p['spread'] = 180.0
        else:
            mid = math.radians(arc / 2)
            p['direction'] = v2(math.cos(mid), -math.sin(mid))
            p['spread'] = arc / 2
        sc.log.inc('ps_circle')
    elif st == 12:
        p['emission_shape'] = 3
        p['emission_rect_extents'] = v2(rad, 1)
        p['direction'] = v2(0, -1)
        p['spread'] = 0.0
    elif st == 4:
        dx, dy = _dir_from_rot(g.tr.d.get('m_LocalRotation') or {})
        p['emission_shape'] = 1
        p['emission_sphere_radius'] = rad
        p['direction'] = v2(dx, dy)
        p['spread'] = float(sh.get('angle', 25))
        sc.log.warn(f'{sc.out_res}: {g.name} 圆锥发射按 2D 扇形近似')
    else:
        p['direction'] = v2(0, -1)
        p['spread'] = 0.0
    if (d.get('VelocityModule') or {}).get('enabled'):
        sc.log.warn(f'{sc.out_res}: {g.name} 粒子 Velocity over Lifetime 没转')
    cm = d.get('CollisionModule') or {}
    if cm.get('enabled'):
        # 碰撞：交给 U 层的脚本粒子（scripts/u/u_ps_collide.gd）模拟；CPUParticles2D 只当参数容器，自己不发射
        bo, _, _ = _mm(cm.get('m_Bounce'))
        da, _, _ = _mm(cm.get('m_Dampen'))
        bits = int((cm.get('collidesWith') or {}).get('m_Bits', 0xFFFFFFFF)) & 0xFFFFFFFF
        p['metadata/ucollide'] = Raw(f'[{num(bo)}, {num(da)}, {num(float(cm.get("radiusScale", 1)))}, {bits}]')
        p['metadata/uplay'] = bool(p['emitting'])
        p['emitting'] = False
        if int(cm.get('type', 1)) != 1 or int(cm.get('collisionMode', 1)) != 1:
            sc.log.warn(f'{sc.out_res}: {g.name} 粒子碰撞不是 World/2D 模式，按 World/2D 处理')
        sc.log.inc('ps_collision_script')
    p['metadata/uduration'] = float(d.get('lengthInSec', 5))
    p['metadata/ucomp'] = True
    sc.log.inc('particles')
    return p
