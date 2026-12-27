#!/usr/bin/env python3
"""Unity 预制体 / 场景（文本 YAML）→ Godot .tscn。

映射规则（详细理由见 runs/godot-port-log.md 阶段 2）：
- 每个 GameObject → 一个"物体节点"：
    有 Rigidbody2D：动态 → RigidBody2D（不模拟 = 冻结 + 清空碰撞层）、运动学 → AnimatableBody2D、静态 → StaticBody2D；
    只有碰撞体：全是触发器 → Area2D，否则 StaticBody2D（混着的触发器放进子 Area2D）；
    RectTransform → Control 家族（有 Text → Label；有 Image → TextureRect / NinePatchRect / 没精灵 ColorRect）；
    Canvas → CanvasLayer（子物体挂在 _root 这个 Control 下，由 CanvasScaler 脚本缩放）；
    主相机 → Camera2D；其余 → Node2D。
- 每个 MonoBehaviour → 物体节点下一个 Node 子节点（名字 = 类名，元数据 ucomp），脚本 = 手工移植的 GDScript，序列化字段原名原值写进去。
- 组件子节点：SpriteRenderer（能合并就直接把物体节点做成 Sprite2D）、碰撞体（CollisionShape2D / CollisionPolygon2D）、
  Animator（UAnimator + 动画库）、AudioSource、ParticleSystem（CPUParticles2D）、HingeJoint2D（PinJoint2D）。
- 单位：位置 ×100 且 y 取反，旋转取反；脚本字段保持 Unity 单位。
- 层 / 标签：碰撞层 = 1<<Unity层，掩码 = Unity 碰撞矩阵那一行；标签 → 组 "tag:<名>"；Unity 层号记在元数据 ulayer。
- 排序层 + 层内顺序 → z_index（不相对父节点）。
- 远景（第 11 层 Parallax、z 深度不为 0）：用 CanvasLayer.follow_viewport_scale 模拟透视相机的视差缩放。
"""
import math, os, re, copy, json
import unity_yaml as UY
from tscn import Doc, Raw, num, v2, col, nodepath, pv2, safe_name, fmt
import anim_conv
import particles as PC
import csfields

# ---------- Unity 工程设置（层碰撞矩阵、排序层），由 convert.py 填 ----------
SORT_LAYERS = []          # [(name, uniqueID)]，顺序 = 渲染顺序
NO_COLLIDE = {}           # 层 → 不碰撞的层集合
BUILTIN = {               # UGUI 内置脚本 GUID（包缓存里没有源码，按 GUID 认）
    'fe87c0e1cc204ed48ad3b37840f39efc': 'Image',
    '5f7201a12d95ffc409449d95f23cf332': 'Text',
    'cfabb0440166ab443bba8876756fdfa9': 'Shadow',
    'e19747de3f5aca642ab2be37e372fb86': 'Outline',
    '3245ec927659c4140ac4f8d17403cc18': 'ContentSizeFitter',
    '306cc8c2b49d7114eaa3623786fc2126': 'LayoutElement',
    'dc42784cf147c0c48a680349fa168899': 'GraphicRaycaster',
    '0cd44c1031e13a943bb63640046fad76': 'CanvasScaler',
    '76c392e42b5098c458856cdf6ecaaaa1': 'EventSystem',
    '4f231c4fb786f3946a6b90b886c48677': 'StandaloneInputModule',
}
BUILTIN_SCRIPT = {
    'CanvasScaler': 'res://scripts/u/ui/canvas_scaler.gd',
    'ContentSizeFitter': 'res://scripts/u/ui/content_size_fitter.gd',
}
# Graphic / Image / Text 的内置字段：转成节点属性，不当脚本字段导出
GRAPHIC_FIELDS = {'m_Material', 'm_Color', 'm_RaycastTarget', 'm_RaycastPadding', 'm_Maskable', 'm_OnCullStateChanged',
                  'm_Sprite', 'm_Type', 'm_PreserveAspect', 'm_FillCenter', 'm_FillMethod', 'm_FillAmount',
                  'm_FillClockwise', 'm_FillOrigin', 'm_UseSpriteMesh', 'm_PixelsPerUnitMultiplier', 'm_FontData',
                  'm_Text'}
SKIP_FIELDS = {'m_ObjectHideFlags', 'm_CorrespondingSourceObject', 'm_PrefabInstance', 'm_PrefabAsset',
               'm_GameObject', 'm_Enabled', 'm_EditorHideFlags', 'm_Script', 'm_Name', 'm_EditorClassIdentifier',
               'serializedVersion'}


def sort_z(layer_id, order):
    idx = 2
    for i, (n, uid) in enumerate(SORT_LAYERS):
        if uid == layer_id or (uid - (1 << 32)) == layer_id or uid == layer_id + (1 << 32):
            idx = i
            break
    z = (idx - 6) * 200 + int(order or 0)
    return max(-4096, min(4096, z))


def mask_of(L):
    m = 0
    for i in range(32):
        if i in NO_COLLIDE.get(L, ()) or L in NO_COLLIDE.get(i, ()):
            continue
        m |= 1 << i
    return m


def quat_to_2d(q):
    """四元数 → (2D 角度(度, Unity 逆时针为正), y 轴是否翻转)，按 X 轴投影到 XY 平面"""
    x, y, z, w = q.get('x', 0), q.get('y', 0), q.get('z', 0), q.get('w', 1)
    # 旋转矩阵前两列
    r00 = 1 - 2 * (y * y + z * z); r10 = 2 * (x * y + z * w)
    r01 = 2 * (x * y - z * w); r11 = 1 - 2 * (x * x + z * z)
    ang = math.degrees(math.atan2(r10, r00))
    det = r00 * r11 - r01 * r10
    return ang, det < 0


class GOInfo:
    """一个 GameObject 在转换过程中的信息（第一遍定类型和节点路径，第二遍写节点）"""

    def __init__(self):
        self.parent = None
        self.children = []
        self.comp_path = {}
        self.comps = []
        self.monos = []
        self.props = {}
        self.sprite_path = None
        self.body = None
        self.attached_body = None
        self.px = None
        self.scale_on = None


class Log:
    def __init__(self):
        self.warns = []
        self.counts = {}

    def warn(self, s):
        if s not in self.warns:
            self.warns.append(s)

    def inc(self, k, n=1):
        self.counts[k] = self.counts.get(k, 0) + n


# =====================================================================
class SceneConverter:
    def __init__(self, pr, adb, log, script_map, out_res):
        self.pr = pr
        self.adb = adb
        self.log = log
        self.script_map = script_map      # 脚本 guid → (类名, res 路径)
        self.out_res = out_res            # 这个 .tscn 的 res 路径

    # ---------------- 预制体实例展开（场景里的 RedRunner） ----------------
    def merged_objects(self, path):
        objs = dict(UY.load(path))
        out = {k: v for k, v in objs.items() if not v.stripped and v.type != 'PrefabInstance'}
        alias = {}
        for inst in [o for o in objs.values() if o.type == 'PrefabInstance']:
            src_rel = self.pr.ref_path(inst.d.get('m_SourcePrefab'))
            src = UY.load(os.path.join(self.pr.root, src_rel))
            pre = f'p{inst.fid}_'
            remap = {fid: pre + str(fid) for fid in src}

            def rm(v):
                if isinstance(v, dict):
                    if set(v) <= {'fileID', 'guid', 'type'} and 'fileID' in v and not v.get('guid'):
                        f = v['fileID']
                        return {'fileID': remap.get(f, f)}
                    return {k: rm(x) for k, x in v.items()}
                if isinstance(v, list):
                    return [rm(x) for x in v]
                return v

            for fid, o in src.items():
                if o.stripped:
                    continue
                no = UY.UObj(o.cls, remap[fid], o.type, rm(copy.deepcopy(o.d)), False)
                out[remap[fid]] = no
            mod = inst.d.get('m_Modification') or {}
            for m in mod.get('m_Modifications') or []:
                tid = remap.get(m['target']['fileID'])
                if tid not in out:
                    continue
                val = m.get('value')
                oref = m.get('objectReference') or {}
                if oref.get('fileID'):
                    val = dict(oref)
                    if not oref.get('guid'):
                        val = {'fileID': oref['fileID']}  # 场景里的对象，后面统一解析
                _set_path(out[tid].d, m['propertyPath'], val)
            parent = (mod.get('m_TransformParent') or {}).get('fileID', 0)
            # 预制体根 Transform 挂到场景父节点
            for fid, o in src.items():
                if o.type in ('Transform', 'RectTransform') and not (o.d.get('m_Father') or {}).get('fileID'):
                    out[remap[fid]].d['m_Father'] = {'fileID': parent}
                    self.inst_roots = getattr(self, 'inst_roots', []) + [remap[fid]]
            for o in objs.values():
                if o.stripped and (o.d.get('m_PrefabInstance') or {}).get('fileID') == inst.fid:
                    alias[o.fid] = remap.get(o.d['m_CorrespondingSourceObject']['fileID'])
        # 场景对象里指向 stripped 占位的引用 → 换成展开后的对象
        def fix(v):
            if isinstance(v, dict):
                if 'fileID' in v and not v.get('guid') and v['fileID'] in alias:
                    return {'fileID': alias[v['fileID']]}
                return {k: fix(x) for k, x in v.items()}
            if isinstance(v, list):
                return [fix(x) for x in v]
            return v
        for o in out.values():
            o.d = fix(o.d)
        return out

    # ---------------- 主流程 ----------------
    def convert(self, upath, kind='prefab'):
        self.kind = kind
        self.objs = self.merged_objects(upath) if kind == 'scene' else dict(UY.load(upath))
        objs = self.objs
        self.doc = Doc('scene')
        self.gos = {}
        tr_of = {}
        for o in objs.values():
            if o.type in ('Transform', 'RectTransform') and not o.stripped:
                tr_of[o.d['m_GameObject']['fileID']] = o
        self.comp_owner = {}
        for o in objs.values():
            if o.type == 'GameObject' and o.fid in tr_of:
                g = GOInfo()
                g.fid, g.go, g.tr = o.fid, o, tr_of[o.fid]
                g.name = o.d.get('m_Name', 'GO')
                g.layer = int(o.d.get('m_Layer', 0))
                g.is_rect = g.tr.type == 'RectTransform'
                for c in o.d.get('m_Component', []):
                    co = objs.get(c['component']['fileID'])
                    if co is not None and co.type not in ('Transform', 'RectTransform'):
                        g.comps.append(co)
                        self.comp_owner[co.fid] = g
                g.monos = [c for c in g.comps if c.type == 'MonoBehaviour']
                self.gos[o.fid] = g
        self.tr_go = {t.fid: gid for gid, t in tr_of.items()}
        for g in self.gos.values():
            for ch in g.tr.d.get('m_Children', []):
                cg = self.gos.get(self.tr_go.get(ch['fileID']))
                if cg:
                    cg.parent = g
                    g.children.append(cg)
        roots = [g for g in self.gos.values() if g.parent is None]
        if kind == 'scene':
            order = []
            for o in objs.values():
                if o.type == 'SceneRoots':
                    for r in o.d.get('m_Roots', []):
                        gid = self.tr_go.get(r['fileID'])
                        if gid in self.gos:
                            order.append(self.gos[gid])
            for g in getattr(self, 'inst_roots', []):
                gid = self.tr_go.get(g)
                if gid in self.gos and self.gos[gid] not in order:
                    order.append(self.gos[gid])
            roots = order + [g for g in roots if g not in order]
            self.root_name = os.path.splitext(os.path.basename(upath))[0]
            self.root_go = None
            self.doc.node(self.root_name, 'Node2D')
        else:
            assert len(roots) == 1, upath
            self.root_go = roots[0]
        self.roots = roots
        # 第一遍：类型 / 路径
        for g in roots:
            self._z(g, 0.0)
        for g in roots:
            self._classify(g, None)
        for g in roots:
            self._assign_paths(g, None)
        # 第二遍：写节点
        for g in roots:
            self._emit(g)
        return self.doc

    # ---------------- 第一遍 ----------------
    def _z(self, g, base):
        z = base + float(g.tr.d.get('m_LocalPosition', {}).get('z', 0) or 0)
        g.world_z = z
        for c in g.children:
            self._z(c, z)

    def comps_of(self, g, t):
        return [c for c in g.comps if c.type == t]

    def mono_kind(self, c):
        guid = (c.d.get('m_Script') or {}).get('guid', '')
        if guid in BUILTIN:
            return BUILTIN[guid]
        if 'm_FontData' in c.d:
            return 'TextLike'
        if 'm_Sprite' in c.d and 'm_Type' in c.d:
            return 'ImageLike'
        return None

    def _classify(self, g, anc_body):
        rbs = self.comps_of(g, 'Rigidbody2D')
        cols = [c for c in g.comps if c.type.endswith('Collider2D')]
        g.attached_body = None
        if rbs:
            bt = int(rbs[0].d.get('m_BodyType', 0))
            g.kind = {0: 'rigid', 1: 'kinematic', 2: 'static'}[bt]
            g.body = rbs[0]
        elif any(c.type == 'Canvas' for c in g.comps):
            g.kind = 'canvas'
        elif g.is_rect:
            g.kind = 'control'
        elif any(c.type == 'Camera' for c in g.comps) and (g.go.d.get('m_TagString') == 'MainCamera'):
            g.kind = 'camera'
        elif cols:
            if anc_body is not None and not all(c.d.get('m_IsTrigger') for c in cols):
                # Unity：没有自己刚体的碰撞体挂在最近的祖先刚体上
                g.kind = 'node2d'
                g.attached_body = anc_body
                self.log.warn(f'{self.out_res}: {g.name} 的碰撞体挂在祖先刚体 {anc_body.name} 上，形状提到刚体节点下（不跟子物体动画）')
            elif all(c.d.get('m_IsTrigger') for c in cols):
                g.kind = 'area'
            else:
                g.kind = 'static'
        else:
            g.kind = 'node2d'
        nb = g if g.kind in ('rigid', 'kinematic', 'static') and rbs else anc_body
        for c in g.children:
            self._classify(c, nb)

    def _assign_paths(self, g, parent):
        if parent is None:
            g.path = '.' if self.kind == 'prefab' else safe_name(g.name)
            if self.kind == 'scene':
                g.path = self._uniq_root(safe_name(g.name))
        else:
            g.path = self._child(parent.cont, safe_name(g.name))
        # 远景：第 11 层且世界 z ≠ 0，并且父物体不在同一个远景层里
        g.px = None
        if g.layer == 11 and abs(g.world_z) > 1e-3 and not (parent and parent.px is not None and abs(parent.world_z - g.world_z) < 1e-3 and parent.layer == 11):
            g.px = g.world_z
        if g.px is not None and parent is not None:
            # 包一层 CanvasLayer：真正的物体节点在它下面
            lay = self._child(parent.cont, safe_name(g.name) + '_px')
            g.path = self._child(lay, safe_name(g.name))
            g.props['_px_layer'] = lay
        g.cont = g.path
        has_children = bool(g.children)
        if g.kind == 'rigid' and has_children:
            g.cont = self._child(g.path, '_v')
            g.scale_on = g.cont
        elif g.kind == 'canvas':
            g.cont = self._child(g.path, '_root')
        # 组件节点名字
        for c in g.comps:
            self._comp_path(g, c)
        for c in g.children:
            self._assign_paths(c, g)

    def _uniq_root(self, name):
        return self._child('.', name)

    def _child(self, parent, name):
        if not hasattr(self, '_used'):
            self._used = {}
        used = self._used.setdefault(parent, set())
        n, i = name, 2
        while n in used:
            n = f'{name} {i}'
            i += 1
        used.add(n)
        return n if parent == '.' else f'{parent}/{n}'

    def _comp_path(self, g, c):
        t = c.type
        if t == 'MonoBehaviour':
            mk = self.mono_kind(c)
            if mk in ('Image', 'Text', 'Shadow', 'Outline', 'GraphicRaycaster', 'LayoutElement', 'EventSystem',
                      'StandaloneInputModule'):
                g.comp_path[c.fid] = g.path
                return
            cls = self._script_class(c)
            if cls is None:
                g.comp_path[c.fid] = g.path
                return
            g.comp_path[c.fid] = self._child(g.path, cls)
        elif t == 'SpriteRenderer':
            g.comp_path[c.fid] = None   # 定稿时决定（可能合并）
        elif t.endswith('Collider2D'):
            g.comp_path[c.fid] = None
        elif t == 'Rigidbody2D':
            g.comp_path[c.fid] = g.path
        elif t == 'Animator':
            g.comp_path[c.fid] = self._child(g.path, 'Animator')
        elif t == 'AudioSource':
            g.comp_path[c.fid] = self._child(g.path, 'AudioSource')
        elif t == 'ParticleSystem':
            g.comp_path[c.fid] = None
        elif t == 'CanvasGroup':
            g.comp_path[c.fid] = self._child(g.path, 'CanvasGroup')
        elif t in ('HingeJoint2D', 'FixedJoint2D'):
            g.comp_path[c.fid] = self._child(g.path, t)
        else:
            g.comp_path[c.fid] = g.path
        # 精灵 / 粒子 / 碰撞体的节点路径
        if t == 'SpriteRenderer':
            if self._sprite_merge(g, c):
                g.comp_path[c.fid] = g.path
            else:
                g.comp_path[c.fid] = self._child(g.path, 'SpriteRenderer')
            g.sprite_path = g.comp_path[c.fid]
        if t == 'ParticleSystem':
            if g.kind == 'node2d' and not any(x.type == 'SpriteRenderer' for x in g.comps) and not g.children and g.px is None:
                g.comp_path[c.fid] = g.path
                g.props['_ps_merged'] = True
            else:
                g.comp_path[c.fid] = self._child(g.path, 'ParticleSystem')
        if t.endswith('Collider2D'):
            host = g
            if g.attached_body is not None:
                host = g.attached_body
            idx = sum(1 for x in host.comps if x.type.endswith('Collider2D'))
            base = host.path
            if host.kind == 'static' and c.d.get('m_IsTrigger') and g.attached_body is None:
                base = g.props.get('_trig_area') or self._child(g.path, 'Trigger')
                g.props['_trig_area'] = base
            elif host.kind in ('rigid', 'kinematic') and c.d.get('m_IsTrigger') and g.attached_body is None and \
                    any(not x.d.get('m_IsTrigger') for x in g.comps if x.type.endswith('Collider2D')):
                base = g.props.get('_trig_area') or self._child(g.path, 'Trigger')
                g.props['_trig_area'] = base
            g.comp_path[c.fid] = self._child(base, c.type.replace('2D', ''))

    def _sprite_merge(self, g, c):
        if g.kind != 'node2d' or g.px is not None:
            return False
        if not c.d.get('m_Enabled', 1) or c.d.get('m_DrawMode', 0) != 0:
            return False
        if g.children or any(x.type == 'ParticleSystem' for x in g.comps):
            return False
        sp = self.adb.sprite(c.d.get('m_Sprite'))
        if sp and abs(sp['scale'] - 1) > 1e-6:
            return False
        return True

    def _script_class(self, c):
        guid = (c.d.get('m_Script') or {}).get('guid', '')
        if guid in BUILTIN:
            n = BUILTIN[guid]
            return n if n in BUILTIN_SCRIPT else None
        sm = self.script_map.get(guid)
        if sm is None:
            self.log.warn(f'{self.out_res}: 不认识的脚本 guid {guid}')
            return None
        return sm[0]

    # ---------------- 第二遍：写节点 ----------------
    def rel(self, frm, to):
        """节点路径 frm → to 的相对 NodePath"""
        a = [] if frm == '.' else frm.split('/')
        b = [] if to == '.' else to.split('/')
        i = 0
        while i < len(a) and i < len(b) and a[i] == b[i]:
            i += 1
        parts = ['..'] * (len(a) - i) + b[i:]
        return '/'.join(parts) if parts else '.'

    def parent_of(self, p):
        if p == '.':
            return None
        return p.rsplit('/', 1)[0] if '/' in p else '.'

    def add(self, path, typ, props=None, groups=None, node_paths=None):
        if path == '.':
            return self.doc.node(self.root_go.name if self.root_go else self.root_name, typ, None, props, groups=groups,
                                 node_paths=node_paths)
        par = self.parent_of(path)
        return self.doc.node(path.rsplit('/', 1)[-1], typ, par, props, groups=groups, node_paths=node_paths)

    def node_type(self, g):
        k = g.kind
        if k == 'rigid':
            return 'RigidBody2D'
        if k == 'kinematic':
            return 'AnimatableBody2D'
        if k == 'static':
            return 'StaticBody2D'
        if k == 'area':
            return 'Area2D'
        if k == 'camera':
            return 'Camera2D'
        if k == 'canvas':
            return 'CanvasLayer'
        if k == 'control':
            img = self._graphic(g, 'image')
            txt = self._graphic(g, 'text')
            if txt is not None:
                return 'Label'
            if img is not None:
                sp = self.adb.sprite(img.d.get('m_Sprite'))
                if sp is None:
                    return 'ColorRect'
                if int(img.d.get('m_Type', 0)) in (1, 2):
                    return 'NinePatchRect'
                return 'TextureRect'
            return 'Control'
        if g.sprite_path == g.path:
            return 'Sprite2D'
        if g.props.get('_ps_merged'):
            return 'CPUParticles2D'
        return 'Node2D'

    def _graphic(self, g, what):
        for c in g.monos:
            mk = self.mono_kind(c)
            if what == 'text' and (mk == 'Text' or mk == 'TextLike'):
                return c
            if what == 'image' and (mk == 'Image' or mk == 'ImageLike'):
                return c
        return None

    def _emit(self, g):
        d = self.doc
        tr = g.tr.d
        lp = tr.get('m_LocalPosition', {}) or {}
        ls = tr.get('m_LocalScale', {}) or {}
        ang, flipy = quat_to_2d(tr.get('m_LocalRotation', {}) or {})
        sx, sy = float(ls.get('x', 1)), float(ls.get('y', 1))
        if flipy:
            sy = -sy
        typ = self.node_type(g)
        props = {}
        groups = []
        tag = g.go.d.get('m_TagString', 'Untagged')
        if tag and tag != 'Untagged':
            groups.append('tag:' + tag)
        meta = {'ulayer': g.layer}
        z = float(lp.get('z', 0) or 0)
        if abs(z) > 1e-6:
            meta['uz'] = z   # Unity 的 z（远景深度）；运行时生成的背景块靠它放进对应的视差层
        np_fields = []
        # 远景层
        if g.px is not None and '_px_layer' in g.props:
            dd = g.px + 10.0
            k = 9.0 / (math.tan(math.radians(30)) * dd) if dd > 0.1 else 1.0
            self.add(g.props['_px_layer'], 'CanvasLayer', {
                'layer': -100 + max(-90, min(90, -int(round(g.px)))) // 1,
                'follow_viewport_enabled': True, 'follow_viewport_scale': k})
            self.log.inc('parallax_layers')
        if g.kind in ('control',):
            props.update(self._control_props(g))
        elif g.kind == 'canvas':
            cv = next(c for c in g.comps if c.type == 'Canvas')
            cam = self.objs.get((cv.d.get('m_Camera') or {}).get('fileID'))
            depth = float(cam.d.get('m_Depth', 0)) if cam else 0
            props['layer'] = int(10 * depth) if depth > 0 else 1
        else:
            pos = (float(lp.get('x', 0)) * 100, -float(lp.get('y', 0)) * 100)
            if g.px is not None and g.parent is not None:
                # 远景物体挂在相机下：每帧跟着相机走（脚本 u_px_follow），局部偏移用 Unity 单位存
                meta['upx_offset'] = Raw(f'Vector2({num(float(lp.get("x", 0)))}, {num(float(lp.get("y", 0)))})')
                props['script'] = d.ext_res('Script', 'res://scripts/u/u_px_follow.gd')
            if abs(pos[0]) > 1e-6 or abs(pos[1]) > 1e-6:
                props['position'] = v2(*pos)
            if abs(ang) > 1e-6:
                props['rotation'] = -math.radians(ang)
            if g.kind == 'rigid':
                if g.scale_on and (abs(sx - 1) > 1e-6 or abs(sy - 1) > 1e-6):
                    pass  # 缩放放 _v
            elif abs(sx - 1) > 1e-6 or abs(sy - 1) > 1e-6:
                props['scale'] = v2(sx, sy)
        if g.kind == 'camera':
            props.update(self._camera_props(g))
        if g.kind in ('rigid', 'kinematic', 'static', 'area'):
            props.update(self._body_props(g, meta))
        if not g.go.d.get('m_IsActive', 1):
            props['visible'] = False
            props['process_mode'] = 4
            meta['uinactive'] = True
        if g.sprite_path == g.path:
            sr = next(c for c in g.comps if c.type == 'SpriteRenderer')
            props.update(self._sprite_props(sr))
        if g.props.get('_ps_merged'):
            ps = next(c for c in g.comps if c.type == 'ParticleSystem')
            props.update(PC.convert(self, g, ps))
        for k, v in meta.items():
            props[f'metadata/{k}'] = v
        node = self.add(g.path, typ, props, groups)
        g.props['_node'] = node
        # _v / _root 容器
        if g.cont != g.path:
            if g.kind == 'canvas':
                self.add(g.cont, 'Control', {'mouse_filter': 2, 'metadata/ucanvas_root': True})
            else:
                cp = {}
                if abs(sx - 1) > 1e-6 or abs(sy - 1) > 1e-6:
                    cp['scale'] = v2(sx, sy)
                self.add(g.cont, 'Node2D', cp)
        # 组件
        for c in g.comps:
            self._emit_comp(g, c, (sx, sy))
        for c in g.children:
            self._emit(c)
        # 动画要在子节点都定好之后写
        for c in g.comps:
            if c.type == 'Animator':
                self._emit_animator(g, c)

    # ---------- 物理 ----------
    def _body_props(self, g, meta):
        p = {}
        L = g.layer
        p['collision_layer'] = 1 << L
        p['collision_mask'] = mask_of(L)
        rb = g.body
        if g.kind == 'area':
            p['metadata/utrigger'] = True
            p['monitorable'] = True
        if rb is not None:
            rd = rb.d
            simulated = int(rd.get('m_Simulated', 1))
            if g.kind == 'rigid':
                p['mass'] = float(rd.get('m_Mass', 1))
                p['gravity_scale'] = float(rd.get('m_GravityScale', 1))
                p['linear_damp_mode'] = 1
                p['linear_damp'] = float(rd.get('m_LinearDamping', rd.get('m_LinearDrag', 0)))
                p['angular_damp_mode'] = 1
                p['angular_damp'] = float(rd.get('m_AngularDamping', rd.get('m_AngularDrag', 0.05)))
                cons = int(rd.get('m_Constraints', 0))
                if cons & 4:
                    p['lock_rotation'] = True
                if cons & 3:
                    self.log.warn(f'{self.out_res}: {g.name} 冻结了 X/Y 位置，Godot 没有对应项')
                if int(rd.get('m_CollisionDetection', 0)) == 1:
                    p['continuous_cd'] = 2
                if int(rd.get('m_Interpolate', 0)):
                    p['physics_interpolation_mode'] = 1
                p['can_sleep'] = int(rd.get('m_SleepingMode', 1)) != 0
                meta['uwatch'] = True
                p['contact_monitor'] = True
                p['max_contacts_reported'] = 8
                if not simulated:
                    p['freeze'] = True
                    p['freeze_mode'] = 1
                    meta['usim_layer'] = p['collision_layer']
                    meta['usim_mask'] = p['collision_mask']
                    p['collision_layer'] = 0
                    p['collision_mask'] = 0
                    meta['usimulated'] = False
            elif g.kind == 'kinematic':
                p['sync_to_physics'] = False
                if int(rd.get('m_UseFullKinematicContacts', 0)):
                    meta['ukin_contacts'] = True
            mat = self._phys_mat(g, rb)
            if mat is not None and g.kind != 'area':
                p['physics_material_override'] = mat
        elif g.kind == 'static':
            mat = self._phys_mat(g, None)
            if mat is not None:
                p['physics_material_override'] = mat
        return p

    def _phys_mat(self, g, rb):
        ref = None
        for c in g.comps:
            if c.type.endswith('Collider2D') and (c.d.get('m_Material') or {}).get('guid'):
                ref = c.d['m_Material']
                break
        if ref is None and rb is not None and (rb.d.get('m_Material') or {}).get('guid'):
            ref = rb.d['m_Material']
        fr, bo = 0.0, 0.0  # 工程默认物理材质：Zero Friction
        if ref is not None:
            rel = self.pr.ref_path(ref)
            mo = next(iter(UY.load(os.path.join(self.pr.root, rel)).values()))
            fr = float(mo.d.get('friction', 0.4))
            bo = float(mo.d.get('bounciness', 0))
        elif hasattr(self, 'default_mat'):
            fr, bo = self.default_mat
        return self.doc.sub_res('PhysicsMaterial', {'friction': fr, 'bounce': bo}, key=('pm', fr, bo))

    def _shape(self, g, c, host_scale):
        """碰撞体 → (节点类型, 属性)"""
        t = c.type
        dd = c.d
        off = dd.get('m_Offset', {}) or {}
        ox, oy = float(off.get('x', 0)), float(off.get('y', 0))
        bsx, bsy = host_scale
        props = {}
        if t == 'BoxCollider2D':
            sz = dd.get('m_Size', {})
            sw, sh = float(sz.get('x', 1)), float(sz.get('y', 1))
            # Auto Tiling：同物体上的切片/平铺精灵改了尺寸，盒子跟着变（m_Size 存的是原始尺寸，Unity 运行时
            # 按 精灵现在的尺寸 - 记录的原始尺寸 加上去；中心按 pivot 挪）
            if int(dd.get('m_AutoTiling', 0) or 0):
                sr = next((x for x in g.comps if x.type == 'SpriteRenderer' and int(x.d.get('m_DrawMode', 0)) != 0), None)
                tp = dd.get('m_SpriteTilingProperty') or {}
                if sr is not None and tp.get('oldSize'):
                    ns, os_ = sr.d.get('m_Size') or {}, tp['oldSize']
                    dx = float(ns.get('x', 0)) - float(os_.get('x', 0))
                    dy = float(ns.get('y', 0)) - float(os_.get('y', 0))
                    pv = tp.get('pivot') or {}
                    sw += dx
                    sh += dy
                    ox += dx * (0.5 - float(pv.get('x', 0.5)))
                    oy += dy * (0.5 - float(pv.get('y', 0.5)))
                    self.log.inc('auto_tiling_boxes')
            w, h = sw * 100 * abs(bsx), sh * 100 * abs(bsy)
            er = float(dd.get('m_EdgeRadius', 0) or 0) * 100
            if er > 0:
                # 带圆角半径的盒子（Box2D 是直角盒往外"膨胀" r）：Godot 没有这种形状，用凸多边形精确描出来
                # （四个角各一段 1/4 圆弧，每段 8 份）
                pts = []
                for cx, cy, a0 in ((w / 2, -h / 2, -90), (w / 2, h / 2, 0), (-w / 2, h / 2, 90), (-w / 2, -h / 2, 180)):
                    for k in range(9):
                        a = math.radians(a0 + k * 90 / 8)
                        pts.append((cx + er * math.cos(a), cy + er * math.sin(a)))
                props['shape'] = self.doc.sub_res('ConvexPolygonShape2D', {'points': pv2(pts)},
                                                  key=('rrect', round(w, 4), round(h, 4), round(er, 4)))
                self.log.inc('rounded_boxes')
            else:
                props['shape'] = self.doc.sub_res('RectangleShape2D', {'size': v2(w, h)}, key=('rect', round(w, 4), round(h, 4)))
            typ = 'CollisionShape2D'
        elif t == 'CircleCollider2D':
            r = float(dd.get('m_Radius', 0.5)) * 100 * max(abs(bsx), abs(bsy))
            props['shape'] = self.doc.sub_res('CircleShape2D', {'radius': r}, key=('circ', round(r, 4)))
            typ = 'CollisionShape2D'
        elif t == 'CapsuleCollider2D':
            sz = dd.get('m_Size', {})
            w, h = float(sz.get('x', 1)) * 100 * abs(bsx), float(sz.get('y', 1)) * 100 * abs(bsy)
            horiz = int(dd.get('m_Direction', 0)) == 1
            if horiz:
                w, h = h, w
                props['rotation'] = math.pi / 2
            props['shape'] = self.doc.sub_res('CapsuleShape2D', {'radius': w / 2, 'height': max(h, w)},
                                              key=('cap', round(w, 4), round(h, 4)))
            typ = 'CollisionShape2D'
        elif t == 'PolygonCollider2D':
            paths = ((dd.get('m_Points') or {}).get('m_Paths')) or []
            polys = []
            for path in paths:
                polys.append([((float(p['x']) + ox) * 100 * bsx, -(float(p['y']) + oy) * 100 * bsy) for p in path])
            ox = oy = 0
            typ = 'CollisionPolygon2D'
            props['polygon'] = pv2(polys[0]) if polys else pv2([])
            if len(polys) > 1:
                props['metadata/uextra_paths'] = len(polys) - 1
                self.log.warn(f'{self.out_res}: {g.name} 多路径多边形碰撞体只取第一条')
        elif t == 'EdgeCollider2D':
            pts = dd.get('m_Points') or []
            typ = 'CollisionShape2D'
            props['shape'] = self.doc.sub_res('ConcavePolygonShape2D', {'segments': pv2([((p['x'] + ox) * 100, -(p['y'] + oy) * 100) for p in pts])})
            ox = oy = 0
        else:
            self.log.warn(f'{self.out_res}: 不支持的碰撞体 {t}')
            return None, None
        if abs(ox) > 1e-9 or abs(oy) > 1e-9:
            props['position'] = v2(ox * 100 * bsx, -oy * 100 * bsy)
        if not dd.get('m_Enabled', 1):
            props['disabled'] = True
        props['metadata/ushape'] = True
        if dd.get('m_IsTrigger'):
            props['metadata/utrigger_shape'] = True
        self.log.inc('colliders')
        return typ, props

    # ---------- 精灵 ----------
    def _sprite_props(self, sr):
        dd = sr.d
        p = {}
        sp = self.adb.sprite(dd.get('m_Sprite'))
        z = sort_z(int(dd.get('m_SortingLayerID', 0)), dd.get('m_SortingOrder', 0))
        if z:
            p['z_index'] = z
        p['z_as_relative'] = False
        c = dd.get('m_Color') or {}
        if any(abs(float(c.get(k, 1)) - 1) > 1e-6 for k in 'rgba'):
            p['self_modulate'] = col(c)
        if not dd.get('m_Enabled', 1):
            p['visible'] = False
        # EXP-0078 第十六轮：Unity 内置 Sprites-Default（10754）不算光照，Godot 侧运行时给它换精简着色器（scripts/u/u.gd lean_sprites_on）；
        # 用了别的材质的标 metadata/unolean，运行时不换（本工程 1431 个 SpriteRenderer 全是 10754，没有要标的）
        mats = dd.get('m_Materials') or []
        m0 = mats[0] if mats else {}
        if m0 and int(m0.get('fileID', 0)) != 10754:
            p['metadata/unolean'] = True
            self.log.warn(f'{self.out_res}: SpriteRenderer 材质不是内置 Sprites-Default（{m0}），不换精简着色器')
            self.log.inc('sprite_nolean')
        if sp is None:
            return p
        p['texture'] = self.doc.ext_res('Texture2D', sp['tex'])
        w, h = sp['size']
        px, py = sp['pivot']
        off = ((0.5 - px) * w, (py - 0.5) * h)
        if abs(off[0]) > 1e-6 or abs(off[1]) > 1e-6:
            p['offset'] = v2(*off)
        if dd.get('m_FlipX'):
            p['flip_h'] = True
        if dd.get('m_FlipY'):
            p['flip_v'] = True
        if sp['filter'] == 0:
            p['texture_filter'] = 1
        self.log.inc('sprites')
        return p

    def _emit_sprite_child(self, g, sr, path):
        dd = sr.d
        sp = self.adb.sprite(dd.get('m_Sprite'))
        dm = int(dd.get('m_DrawMode', 0))
        if dm == 0 or sp is None:
            p = self._sprite_props(sr)
            if sp is not None and abs(sp['scale'] - 1) > 1e-6:
                p['scale'] = v2(sp['scale'], sp['scale'])
            self.add(path, 'Sprite2D', p)
            return
        # 切片 / 平铺 → NinePatchRect（平铺用 TILE 模式）
        p = {}
        z = sort_z(int(dd.get('m_SortingLayerID', 0)), dd.get('m_SortingOrder', 0))
        if z:
            p['z_index'] = z
        p['z_as_relative'] = False
        c = dd.get('m_Color') or {}
        if any(abs(float(c.get(k, 1)) - 1) > 1e-6 for k in 'rgba'):
            p['self_modulate'] = col(c)
        if not dd.get('m_Enabled', 1):
            p['visible'] = False
        s = sp['scale']
        size = dd.get('m_Size') or {}
        W, H = float(size.get('x', 1)) * 100 / s, float(size.get('y', 1)) * 100 / s
        px, py = sp['pivot']
        p['texture'] = self.doc.ext_res('Texture2D', sp['sheet'])
        gx, gy, gw, gh = sp['region']
        p['region_rect'] = Raw(f'Rect2({num(gx)}, {num(gy)}, {num(gw)}, {num(gh)})')
        l, b, r, t = sp['border']
        if l: p['patch_margin_left'] = int(round(l))
        if r: p['patch_margin_right'] = int(round(r))
        if t: p['patch_margin_top'] = int(round(t))
        if b: p['patch_margin_bottom'] = int(round(b))
        if dm == 2:
            p['axis_stretch_horizontal'] = 1
            p['axis_stretch_vertical'] = 1
            p['texture_repeat'] = 2
            if (l or r or t or b) and abs(W - gw) > 0.5:
                pass
        p['offset_left'] = -px * W
        p['offset_top'] = -(1 - py) * H
        p['offset_right'] = (1 - px) * W
        p['offset_bottom'] = py * H
        p['mouse_filter'] = 2
        p['focus_mode'] = 0
        sc = [s, s]
        if dd.get('m_FlipX'):
            sc[0] = -s
        if dd.get('m_FlipY'):
            sc[1] = -s
        if sc != [1, 1]:
            p['scale'] = v2(*sc)
        if sp['filter'] == 0:
            p['texture_filter'] = 1
        p['metadata/usliced'] = True
        self.log.inc('sprites_9patch')
        self.add(path, 'NinePatchRect', p)

    # ---------- UI ----------
    def _control_props(self, g):
        tr = g.tr.d
        p = {}
        amin = tr.get('m_AnchorMin', {'x': .5, 'y': .5})
        amax = tr.get('m_AnchorMax', {'x': .5, 'y': .5})
        ap = tr.get('m_AnchoredPosition', {'x': 0, 'y': 0})
        sd = tr.get('m_SizeDelta', {'x': 100, 'y': 100})
        pv = tr.get('m_Pivot', {'x': .5, 'y': .5})
        f = lambda d, k: float(d.get(k, 0))
        p['script'] = self.doc.ext_res('Script', 'res://scripts/u/ui/u_rect.gd')
        p['anchor_min'] = v2(f(amin, 'x'), f(amin, 'y'))
        p['anchor_max'] = v2(f(amax, 'x'), f(amax, 'y'))
        p['anchored_position'] = v2(f(ap, 'x'), f(ap, 'y'))
        p['size_delta'] = v2(f(sd, 'x'), f(sd, 'y'))
        p['pivot'] = v2(f(pv, 'x'), f(pv, 'y'))
        # 先把 Godot 的锚点 / 偏移也写好（编辑器里看着对；运行时 u_rect.gd 会再算一遍）
        p['anchor_left'] = f(amin, 'x'); p['anchor_right'] = f(amax, 'x')
        p['anchor_top'] = 1 - f(amax, 'y'); p['anchor_bottom'] = 1 - f(amin, 'y')
        p['offset_left'] = f(ap, 'x') - f(pv, 'x') * f(sd, 'x')
        p['offset_right'] = f(ap, 'x') + (1 - f(pv, 'x')) * f(sd, 'x')
        p['offset_top'] = -(f(ap, 'y') + (1 - f(pv, 'y')) * f(sd, 'y'))
        p['offset_bottom'] = -(f(ap, 'y') - f(pv, 'y') * f(sd, 'y'))
        ls = tr.get('m_LocalScale', {}) or {}
        sx, sy = float(ls.get('x', 1)), float(ls.get('y', 1))
        if abs(sx - 1) > 1e-6 or abs(sy - 1) > 1e-6:
            p['scale'] = v2(sx, sy)
        ang, _ = quat_to_2d(tr.get('m_LocalRotation', {}) or {})
        if abs(ang) > 1e-6:
            p['rotation'] = -math.radians(ang)
        p['focus_mode'] = 0
        p['mouse_filter'] = 2
        img = self._graphic(g, 'image')
        txt = self._graphic(g, 'text')
        gr = txt or img
        if gr is not None:
            c = gr.d.get('m_Color') or {}
            if any(abs(float(c.get(k, 1)) - 1) > 1e-6 for k in 'rgba'):
                p['self_modulate'] = col(c)
            if gr.d.get('m_RaycastTarget', 1):
                p['mouse_filter'] = 0
            if not gr.d.get('m_Enabled', 1):
                p['visible'] = False
                p['metadata/ugraphic_disabled'] = True
        shadow = next((c for c in g.monos if self.mono_kind(c) in ('Shadow', 'Outline')), None)
        if txt is not None:
            fd = txt.d.get('m_FontData') or {}
            font = self.pr.ref_path(fd.get('m_Font'))
            if font:
                p['theme_override_fonts/font'] = self.doc.ext_res('FontFile', self.adb.ensure(font))
            p['theme_override_font_sizes/font_size'] = int(fd.get('m_FontSize', 14))
            al = int(fd.get('m_Alignment', 0))
            p['horizontal_alignment'] = al % 3
            p['vertical_alignment'] = al // 3
            p['text'] = str(txt.d.get('m_Text', '') if txt.d.get('m_Text') is not None else '')
            if int(fd.get('m_HorizontalOverflow', 0)) == 0:
                p['autowrap_mode'] = 3
            if int(fd.get('m_FontStyle', 0)):
                self.log.warn(f'{self.out_res}: {g.name} 字体样式（粗/斜）没转')
            if abs(float(fd.get('m_LineSpacing', 1)) - 1) > 1e-6:
                p['metadata/uline_spacing'] = float(fd['m_LineSpacing'])
            if shadow is not None:
                sc = shadow.d.get('m_EffectColor') or {}
                dist = shadow.d.get('m_EffectDistance') or {}
                p['theme_override_colors/font_shadow_color'] = col(sc)
                p['theme_override_constants/shadow_offset_x'] = int(round(float(dist.get('x', 1))))
                p['theme_override_constants/shadow_offset_y'] = int(round(-float(dist.get('y', -1))))
                p['theme_override_constants/shadow_outline_size'] = 0
            self.log.inc('ui_text')
        elif img is not None:
            sp = self.adb.sprite(img.d.get('m_Sprite'))
            mat = img.d.get('m_Material') or {}
            if mat.get('guid'):
                mrel = self.pr.ref_path(mat)
                if mrel and 'Blur' in mrel:
                    p['material'] = self.doc.ext_res('Material', 'res://scripts/u/ui/ui_blur.tres')
                    self.log.inc('ui_blur')
                else:
                    # 第十六轮：UI/Default 以外的材质不换精简着色器（见 _sprite_props）
                    p['metadata/unolean'] = True
                    self.log.inc('ui_nolean')
            if sp is None:
                p['color'] = col((1, 1, 1, 1))
            else:
                ty = int(img.d.get('m_Type', 0))
                if ty in (1, 2):
                    p['texture'] = self.doc.ext_res('Texture2D', sp['sheet'])
                    gx, gy, gw, gh = sp['region']
                    p['region_rect'] = Raw(f'Rect2({num(gx)}, {num(gy)}, {num(gw)}, {num(gh)})')
                    l, b, r, t = sp['border']
                    # UI 里切片边距按 Image.pixelsPerUnitMultiplier 与精灵 PPU / 画布参考 PPU 换算（这里都是 100 / 1）
                    if l: p['patch_margin_left'] = int(round(l / sp['f']))
                    if r: p['patch_margin_right'] = int(round(r / sp['f']))
                    if t: p['patch_margin_top'] = int(round(t / sp['f']))
                    if b: p['patch_margin_bottom'] = int(round(b / sp['f']))
                    if ty == 2:
                        p['axis_stretch_horizontal'] = 1
                        p['axis_stretch_vertical'] = 1
                    if not img.d.get('m_FillCenter', 1):
                        p['draw_center'] = False
                else:
                    p['texture'] = self.doc.ext_res('Texture2D', sp['tex'])
                    p['expand_mode'] = 1
                    p['stretch_mode'] = 5 if img.d.get('m_PreserveAspect') else 0
                    if ty == 3:
                        self.log.warn(f'{self.out_res}: {g.name} Filled 图片按普通图片画')
            if shadow is not None:
                g.props['_img_shadow'] = shadow
            self.log.inc('ui_image')
        if any(self.mono_kind(c) == 'ContentSizeFitter' for c in g.monos):
            p['metadata/ufit'] = True
        return p

    def _emit_img_shadow(self, g):
        shadow = g.props.get('_img_shadow')
        if shadow is None:
            return
        img = self._graphic(g, 'image')
        node = g.props['_node']
        sc = shadow.d.get('m_EffectColor') or {}
        dist = shadow.d.get('m_EffectDistance') or {}
        c = img.d.get('m_Color') or {}
        a = float(sc.get('a', 1)) * (float(c.get('a', 1)) if shadow.d.get('m_UseGraphicAlpha', 1) else 1)
        p = {'show_behind_parent': True, 'mouse_filter': 2, 'focus_mode': 0,
             'anchor_right': 1.0, 'anchor_bottom': 1.0,
             'offset_left': float(dist.get('x', 1)), 'offset_right': float(dist.get('x', 1)),
             'offset_top': -float(dist.get('y', -1)), 'offset_bottom': -float(dist.get('y', -1)),
             'self_modulate': col((float(sc.get('r', 0)), float(sc.get('g', 0)), float(sc.get('b', 0)), a)),
             'metadata/ushadow': True}
        for k in ('texture', 'expand_mode', 'stretch_mode', 'region_rect', 'patch_margin_left', 'patch_margin_right',
                  'patch_margin_top', 'patch_margin_bottom', 'axis_stretch_horizontal', 'axis_stretch_vertical', 'color'):
            if k in node['props']:
                p[k] = node['props'][k]
        self.add(self._child(g.path, 'Shadow'), node['type'], p)
        self.log.inc('ui_shadow')

    # ---------- 相机 ----------
    def _camera_props(self, g):
        cam = next(c for c in g.comps if c.type == 'Camera')
        p = {'script': self.doc.ext_res('Script', 'res://scripts/u/u_camera.gd'),
             'ortho_size': float(cam.d.get('orthographic size', 5)),
             'physics_interpolation_mode': 1}
        # 清屏颜色取最先画的那台相机（深度最小、清屏方式 = 纯色）
        cams = [c for c in self.objs.values() if c.type == 'Camera']
        solid = sorted([c for c in cams if int(c.d.get('m_ClearFlags', 1)) == 2], key=lambda c: c.d.get('m_Depth', 0))
        if solid:
            p['clear_color'] = col(solid[0].d['m_BackGroundColor'])
        return p

    # ---------- 组件 ----------
    def _emit_comp(self, g, c, scale):
        t = c.type
        path = g.comp_path.get(c.fid)
        if t == 'SpriteRenderer':
            if path != g.path:
                self._emit_sprite_child(g, c, path)
        elif t.endswith('Collider2D'):
            host = g.attached_body or g
            hs = (1.0, 1.0)
            if host.kind == 'rigid':
                hs = scale if host is g else (1.0, 1.0)
            typ, props = self._shape(g, c, hs)
            if typ is None:
                return
            if g.attached_body is not None:
                # 相对刚体的变换（转换时算死）
                ox, oy = self._rel_offset(g, g.attached_body)
                if 'position' in props:
                    pass
                props['position'] = v2(ox, oy)
            base = self.parent_of(path)
            if base != host.path and base not in self._made:
                # 静态体 / 刚体里混着的触发器 → 子 Area2D
                self._made.add(base)
                L = g.layer
                self.add(base, 'Area2D', {'collision_layer': 1 << L, 'collision_mask': mask_of(L),
                                          'metadata/utrigger': True, 'metadata/utrig_of': True, 'metadata/ulayer': L})
            self.add(path, typ, props)
        elif t == 'MonoBehaviour':
            self._emit_mono(g, c, path)
        elif t == 'Animator':
            pass  # 子节点写完后再写
        elif t == 'AudioSource':
            self._emit_audio(g, c, path)
        elif t == 'ParticleSystem':
            if path != g.path:
                props = PC.convert(self, g, c)
                self.add(path, 'CPUParticles2D', props)
        elif t == 'CanvasGroup':
            self.add(path, 'Node', {'script': self.doc.ext_res('Script', 'res://scripts/u/ui/canvas_group.gd'),
                                    'alpha': float(c.d.get('m_Alpha', 1)),
                                    'interactable': bool(c.d.get('m_Interactable', 1)),
                                    'blocks_raycasts': bool(c.d.get('m_BlocksRaycasts', 1)),
                                    'ignore_parent_groups': bool(c.d.get('m_IgnoreParentGroups', 0)),
                                    'metadata/ucomp': True})
        elif t == 'HingeJoint2D':
            other = self._ref_node((c.d.get('m_ConnectedRigidBody') or {}))
            anc = c.d.get('m_Anchor') or {}
            p = {'position': v2(float(anc.get('x', 0)) * 100, -float(anc.get('y', 0)) * 100),
                 'node_a': nodepath('..'), 'disable_collision': not c.d.get('m_EnableCollision', 0)}
            if other:
                p['node_b'] = nodepath(self.rel(path, other))
            if c.d.get('m_UseLimits'):
                lim = c.d.get('m_AngleLimits') or {}
                p['angular_limit_enabled'] = True
                p['angular_limit_lower'] = -math.radians(float(lim.get('m_UpperAngle', 0)))
                p['angular_limit_upper'] = -math.radians(float(lim.get('m_LowerAngle', 0)))
            self.add(path, 'PinJoint2D', p)
            self.log.inc('joints')
        elif t == 'FixedJoint2D':
            # 原版尖刺的 FixedJoint2D 一开始没连东西（connectedBody 运行时才设）；这里只放一个占位节点，脚本运行时建 PinJoint2D
            self.add(path, 'Node2D', {'metadata/ufixed_joint': True,
                                      'metadata/ufreq': float(c.d.get('m_Frequency', 0)),
                                      'metadata/udamp': float(c.d.get('m_DampingRatio', 0))})
            self.log.inc('joints')
        elif t in ('Camera', 'AudioListener', 'ParticleSystemRenderer', 'CanvasRenderer', 'Rigidbody2D', 'Canvas'):
            pass
        else:
            self.log.warn(f'{self.out_res}: 没转的组件 {t}（{g.name}）')
        if t == 'MonoBehaviour' and g.props.get('_img_shadow') is not None and not g.props.get('_shadow_done'):
            g.props['_shadow_done'] = True
            self._emit_img_shadow(g)

    @property
    def _made(self):
        if not hasattr(self, '_made_set'):
            self._made_set = set()
        return self._made_set

    def _rel_offset(self, g, anc):
        """g 相对祖先 anc 的位置（Godot 像素），只累加位置和缩放（这些碰撞子物体都没旋转）"""
        x = y = 0.0
        n = g
        chain = []
        while n is not anc:
            chain.append(n)
            n = n.parent
        for n in reversed(chain):
            lp = n.tr.d.get('m_LocalPosition', {})
            x, y = x + float(lp.get('x', 0)), y + float(lp.get('y', 0))
        return x * 100, -y * 100

    # ---------- 音源 ----------
    def _emit_audio(self, g, c, path):
        dd = c.d
        clip = self.pr.ref_path(dd.get('m_Resource')) or self.pr.ref_path(dd.get('m_audioClip'))
        pan = ((dd.get('panLevelCustomCurve') or {}).get('m_Curve') or [{'value': 0}])
        spatial = any(float(k.get('value', 0)) > 0.01 for k in pan)
        p = {'script': self.doc.ext_res('Script', 'res://scripts/u/u_audio_source.gd'), 'metadata/ucomp': True}
        if clip:
            p['stream'] = self.doc.ext_res('AudioStream', self.adb.ensure(clip))
        vol = float(dd.get('m_Volume', 1))
        p['volume'] = vol
        p['pitch'] = float(dd.get('m_Pitch', 1))
        p['loop'] = bool(dd.get('Loop', 0))
        p['mute'] = bool(dd.get('Mute', 0))
        p['play_on_awake'] = bool(dd.get('m_PlayOnAwake', 1))
        p['enabled'] = bool(dd.get('m_Enabled', 1))
        typ = 'AudioStreamPlayer'
        if spatial:
            typ = 'AudioStreamPlayer2D'
            p['max_distance'] = float(dd.get('MaxDistance', 500)) * 100
            p['attenuation'] = 1.0 if int(dd.get('rolloffMode', 0)) == 1 else 2.0
            self.log.inc('audio_2d')
        else:
            self.log.inc('audio_flat')
        self.add(path, typ, p)

    # ---------- 脚本 ----------
    def _emit_mono(self, g, c, path):
        if path == g.path:
            return
        mk = self.mono_kind(c)
        if mk in BUILTIN_SCRIPT:
            script = BUILTIN_SCRIPT[mk]
            cls = mk
        else:
            cls, script = self.script_map[(c.d.get('m_Script') or {}).get('guid')]
        ftypes = csfields.fields(cls)
        props = {'script': self.doc.ext_res('Script', script)}
        node_paths = []
        skip = SKIP_FIELDS | (GRAPHIC_FIELDS if mk in ('TextLike', 'ImageLike') else set())
        for k, v in c.d.items():
            if k in skip:
                continue
            if k in ftypes:
                v = csfields.cast(ftypes[k][0], v)
            val, isnode = self.conv_value(v, path)
            if val is None:
                continue
            props[k] = val
            # 数组不进 node_paths：导出成 .scn 后，无类型 Array 里的 NodePath 按 node_paths 解析出来是 Nil（编辑器里读 .tscn 不会，release 包里开始界面打不开，EXP-0078 真机 p1）。
            # 数组保持纯 NodePath，脚本在 Awake 里 get_node（UIManager / PathDefinition / UIShareButtons 都这么写）
            if isnode and not isinstance(val, list):
                node_paths.append(k)
        props['enabled'] = bool(c.d.get('m_Enabled', 1))
        props['metadata/ucomp'] = True
        self.add(path, 'Node', props, node_paths=node_paths)
        self.log.inc('scripts')

    def _ref_node(self, ref):
        """场景内对象引用（fileID）→ 节点路径"""
        f = ref.get('fileID') if isinstance(ref, dict) else None
        if not f:
            return None
        if f in self.gos:
            return self.gos[f].path
        if f in self.tr_go:
            return self.gos[self.tr_go[f]].path
        if f in self.comp_owner:
            g = self.comp_owner[f]
            return g.comp_path.get(f) or g.path
        return None

    def conv_value(self, v, here):
        """序列化字段值 → (tscn 值, 是否节点引用)"""
        if isinstance(v, dict):
            keys = set(v)
            if 'fileID' in keys and keys <= {'fileID', 'guid', 'type'}:
                if v.get('guid'):
                    return self.asset_ref(v), False
                if not v.get('fileID'):
                    return None, False
                p = self._ref_node(v)
                if p is None:
                    self.log.warn(f'{self.out_res}: 解析不了的引用 {v}')
                    return None, False
                return nodepath(self.rel(here, p)), True
            if keys == {'x', 'y'}:
                return v2(float(v['x']), float(v['y'])), False
            if keys == {'x', 'y', 'z'}:
                return Raw(f"Vector3({num(float(v['x']))}, {num(float(v['y']))}, {num(float(v['z']))})"), False
            if keys == {'x', 'y', 'z', 'w'}:
                return Raw(f"Quaternion({num(float(v['x']))}, {num(float(v['y']))}, {num(float(v['z']))}, {num(float(v['w']))})"), False
            if keys == {'r', 'g', 'b', 'a'}:
                return col(v), False
            if 'm_Bits' in keys:
                return int(v['m_Bits']), False
            if 'm_PersistentCalls' in keys:
                return self.unity_event(v, here), False
            if 'm_Curve' in keys:
                return [{'t': float(k['time']), 'v': float(k['value']), 'i': _slope(k['inSlope']), 'o': _slope(k['outSlope'])}
                        for k in v.get('m_Curve') or []], False
            out = {}
            for k, x in v.items():
                if k == 'serializedVersion':
                    continue
                cv, isn = self.conv_value(x, here)
                if isn:
                    cv = cv  # 字典里的 NodePath：运行时相对脚本节点解析
                out[k] = cv
            return out, False
        if isinstance(v, list):
            items = [self.conv_value(x, here) for x in v]
            isn = bool(items) and all(i[1] for i in items)
            vals = [i[0] for i in items]
            if isn:
                return vals, True
            return vals, False
        if isinstance(v, str):
            return v, False
        if v is None:
            return None, False
        return v, False

    def unity_event(self, v, here):
        calls = []
        for cl in ((v.get('m_PersistentCalls') or {}).get('m_Calls') or []):
            tgt = self._ref_node(cl.get('m_Target') or {})
            args = cl.get('m_Arguments') or {}
            mode = int(cl.get('m_Mode', 1))
            arg = None
            if mode == 2:
                p = self._ref_node(args.get('m_ObjectArgument') or {})
                arg = nodepath(self.rel(here, p)) if p else None
            elif mode == 3:
                arg = int(args.get('m_IntArgument', 0))
            elif mode == 4:
                arg = float(args.get('m_FloatArgument', 0))
            elif mode == 5:
                arg = args.get('m_StringArgument', '')
            elif mode == 6:
                arg = bool(args.get('m_BoolArgument', 0))
            calls.append({'target': nodepath(self.rel(here, tgt)) if tgt else None, 'method': cl.get('m_MethodName', ''),
                          'mode': mode, 'arg': arg, 'state': int(cl.get('m_CallState', 2))})
            self.log.inc('unity_event_calls')
        return calls

    def asset_ref(self, v):
        rel = self.pr.ref_path(v)
        if rel is None:
            return None
        low = rel.lower()
        if low.endswith('.prefab'):
            return self.doc.ext_res('PackedScene', prefab_res(rel))
        if low.endswith('.png'):
            sp = self.adb.sprite(v)
            if int(v.get('fileID', 0)) == 2800000 or sp is None:
                return self.doc.ext_res('Texture2D', self.adb.ensure(rel))
            return self.doc.ext_res('Texture2D', sp['tex'])
        if low.endswith(('.wav', '.mp3', '.ogg')):
            return self.doc.ext_res('AudioStream', self.adb.ensure(rel))
        if low.endswith(('.ttf', '.otf')):
            return self.doc.ext_res('FontFile', self.adb.ensure(rel))
        if low.endswith('.asset'):
            return self.doc.ext_res('Resource', asset_res(rel))
        if low.endswith('.controller'):
            return 'res://converted/controllers/' + os.path.splitext(os.path.basename(rel))[0] + '.json'
        if low.endswith(('.mat', '.mixer', '.shader')):
            return None
        self.log.warn(f'{self.out_res}: 没处理的资源引用 {rel}')
        return None

    # ---------- 动画 ----------
    def _emit_animator(self, g, c):
        path = g.comp_path[c.fid]
        ctrl = self.pr.ref_path(c.d.get('m_Controller'))
        p = {'script': self.doc.ext_res('Script', 'res://scripts/u/u_animator.gd'), 'root_node': nodepath('..'),
             'metadata/ucomp': True}
        if ctrl:
            lib_res, json_res = anim_conv.for_animator(self, g, ctrl)
            p['controller_json'] = json_res
            if lib_res:
                p['libraries'] = Raw('{\n"": ' + str(self.doc.ext_res('AnimationLibrary', lib_res)) + '\n}')
        p['update_mode'] = int(c.d.get('m_UpdateMode', 0))
        p['enabled'] = bool(c.d.get('m_Enabled', 1))
        self.add(path, 'AnimationPlayer', p)
        self.log.inc('animators')


def _slope(s):
    try:
        s = float(s)
    except (TypeError, ValueError):
        return 0.0
    if math.isinf(s) or abs(s) > 1e30:
        return 1e30 if s > 0 else -1e30
    return s


def prefab_res(rel):
    base = rel[len('Assets/Prefabs/'):] if rel.startswith('Assets/Prefabs/') else rel[len('Assets/'):]
    return 'res://converted/prefabs/' + os.path.splitext(base)[0] + '.tscn'


def asset_res(rel):
    return 'res://converted/settings/' + os.path.splitext(os.path.basename(rel))[0] + '.tres'


def _set_path(d, path, val):
    """按 Unity propertyPath（a.b.Array.data[3].c）改字段"""
    parts = re.findall(r'Array\.data\[(\d+)\]|Array\.size|([^.]+)', path)
    toks = []
    for idx, name in parts:
        if idx:
            toks.append(int(idx))
        elif name == 'Array':
            continue
        elif name:
            toks.append(name)
    if path.endswith('Array.size'):
        toks = toks[:-1] if toks and toks[-1] == 'size' else toks
        cur = d
        for t in toks[:-1]:
            cur = cur.setdefault(t, {}) if isinstance(t, str) else cur[t]
        lst = cur.get(toks[-1])
        n = int(val)
        if isinstance(lst, list):
            del lst[n:]
        return
    cur = d
    for j, t in enumerate(toks[:-1]):
        nxt_list = isinstance(toks[j + 1], int)
        if isinstance(t, int):
            while len(cur) <= t:
                cur.append([] if nxt_list else {})
            cur = cur[t]
        else:
            if not isinstance(cur.get(t), (dict, list)):
                cur[t] = [] if nxt_list else {}
            cur = cur[t]
    last = toks[-1]
    if isinstance(last, int):
        while len(cur) <= last:
            cur.append(None)
        cur[last] = val
    else:
        cur[last] = val
