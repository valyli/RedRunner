#!/usr/bin/env python3
"""Unity 文本序列化（YAML）读取 + .meta 里的 GUID ↔ 文件路径映射。

Unity 的 YAML 每个对象以 `--- !u!<classID> &<fileID>[ stripped]` 开头，PyYAML 不认 `!u!` 标签，
这里先按文档切开，每段单独用 PyYAML（有 C 加速就用 CSafeLoader）解析。
只用标准库 + PyYAML。
"""
import os, re, sys, functools
import yaml

try:
    _Loader = yaml.CSafeLoader
except AttributeError:  # 没有 libyaml
    _Loader = yaml.SafeLoader

_HDR = re.compile(r'^--- !u!(\d+) &(-?\d+)( stripped)?', re.M)

# 常用 classID（https://docs.unity3d.com/Manual/ClassIDReference.html）
CLS = {
    1: 'GameObject', 4: 'Transform', 20: 'Camera', 82: 'AudioSource', 81: 'AudioListener',
    95: 'Animator', 114: 'MonoBehaviour', 198: 'ParticleSystem', 199: 'ParticleSystemRenderer',
    212: 'SpriteRenderer', 222: 'CanvasRenderer', 223: 'Canvas', 224: 'RectTransform', 225: 'CanvasGroup',
    50: 'Rigidbody2D', 58: 'CircleCollider2D', 60: 'PolygonCollider2D', 61: 'BoxCollider2D',
    68: 'EdgeCollider2D', 70: 'CapsuleCollider2D', 66: 'CompositeCollider2D', 255: 'FixedJoint2D',
    1001: 'PrefabInstance', 1660057539: 'SceneRoots', 21: 'Material', 74: 'AnimationClip',
    91: 'AnimatorController', 1101: 'AnimatorStateTransition', 1102: 'AnimatorState',
    1107: 'AnimatorStateMachine', 1109: 'AnimatorTransition', 206: 'BlendTree', 62: 'PhysicsMaterial2D',
    120: 'LineRenderer', 96: 'TrailRenderer', 157: 'LightmapSettings', 104: 'RenderSettings',
    196: 'NavMeshSettings', 29: 'OcclusionCullingSettings', 1093: 'SpriteMask', 483693784: 'TilemapRenderer',
}


class UObj:
    """一个 Unity 对象：cls = classID，fid = 文件内 ID，type = 类型名，d = 字段字典，stripped = 预制体实例里的占位对象"""
    __slots__ = ('cls', 'fid', 'type', 'd', 'stripped')

    def __init__(self, cls, fid, typ, d, stripped):
        self.cls, self.fid, self.type, self.d, self.stripped = cls, fid, typ, d, stripped

    def __repr__(self):
        return f'<{self.type} {self.fid}{" stripped" if self.stripped else ""}>'


@functools.lru_cache(maxsize=None)
def load(path):
    """读一个 .prefab / .unity / .anim / .controller / .asset / .mat，返回 {fileID: UObj}（保持文件顺序）"""
    with open(path, encoding='utf-8', errors='replace') as f:
        text = f.read()
    if not text.startswith('%YAML'):
        raise ValueError(f'不是文本序列化: {path}')
    out = {}
    hs = list(_HDR.finditer(text))
    for i, m in enumerate(hs):
        body = text[m.end():hs[i + 1].start() if i + 1 < len(hs) else len(text)]
        doc = yaml.load(body, Loader=_Loader) or {}
        (typ, d), = doc.items() if doc else (('?', {}),)
        cls, fid = int(m.group(1)), int(m.group(2))
        out[fid] = UObj(cls, fid, typ, d or {}, bool(m.group(3)))
    return out


def load_meta(path):
    with open(path, encoding='utf-8', errors='replace') as f:
        return yaml.load(f, Loader=_Loader)


class Project:
    """一个 Unity 工程：GUID → 资源路径、贴图里的精灵（fileID → 名字 / 矩形 / 轴心 / PPU）"""

    def __init__(self, root):
        self.root = os.path.abspath(root)
        self.assets = os.path.join(self.root, 'Assets')
        self.guid2path = {}
        self.path2guid = {}
        for dp, dns, fns in os.walk(self.assets):
            for fn in fns:
                if not fn.endswith('.meta'):
                    continue
                p = os.path.join(dp, fn)
                with open(p, encoding='utf-8', errors='replace') as f:
                    for line in f:
                        if line.startswith('guid:'):
                            g = line.split(':', 1)[1].strip()
                            rel = os.path.relpath(p[:-5], self.root)
                            self.guid2path[g] = rel
                            self.path2guid[rel] = g
                            break
        self._sprites = {}

    def path(self, guid):
        return self.guid2path.get(guid)

    def abspath(self, guid):
        p = self.guid2path.get(guid)
        return os.path.join(self.root, p) if p else None

    def ref_path(self, ref):
        """{fileID, guid, type} → 资源相对路径（内置资源 / 空引用返回 None）"""
        if not isinstance(ref, dict) or not ref.get('guid'):
            return None
        return self.guid2path.get(ref['guid'])

    def sprites_of(self, guid):
        """一张贴图里的精灵：{fileID: dict(name, rect=(x,y,w,h) 以左下为原点, pivot=(px,py), ppu, tex_w, tex_h, border)}"""
        if guid in self._sprites:
            return self._sprites[guid]
        rel = self.guid2path.get(guid)
        res = {}
        if rel:
            meta = load_meta(os.path.join(self.root, rel + '.meta'))
            ti = meta.get('TextureImporter') or {}
            ppu = float(ti.get('spritePixelsToUnits', 100))
            w, h = png_size(os.path.join(self.root, rel))
            mode = ti.get('spriteMode', 1)
            max_size = 0  # 导入时的最大尺寸（Android 覆盖了就用 Android 的）
            for ps in ti.get('platformSettings') or []:
                if ps.get('buildTarget') == 'DefaultTexturePlatform' and not max_size:
                    max_size = ps.get('maxTextureSize', 0)
            for ps in ti.get('platformSettings') or []:
                if ps.get('buildTarget') == 'Android' and ps.get('overridden'):
                    max_size = ps.get('maxTextureSize', max_size)
            base = dict(ppu=ppu, tex_w=w, tex_h=h, max_size=max_size, filter=(ti.get('textureSettings') or {}).get('filterMode', 1),
                        wrap=(ti.get('textureSettings') or {}).get('wrapU', 1), tex_type=ti.get('textureType'))
            if mode == 2:
                ids = {}
                table = (ti.get('spriteSheet') or {}).get('nameFileIdTable') or {}
                for sp in (ti.get('spriteSheet') or {}).get('sprites') or []:
                    r = sp['rect']
                    fid = sp.get('internalID') or table.get(sp['name'])
                    al = sp.get('alignment', 0)
                    piv = _ALIGN.get(al, (sp.get('pivot') or {}).get('x', .5), (sp.get('pivot') or {}).get('y', .5)) if al != 9 else ((sp['pivot']['x'], sp['pivot']['y']))
                    b = sp.get('border') or {}
                    res[int(fid)] = dict(base, name=sp['name'], rect=(r['x'], r['y'], r['width'], r['height']), pivot=piv,
                                         border=(b.get('x', 0), b.get('y', 0), b.get('z', 0), b.get('w', 0)))
            else:
                al = ti.get('alignment', 0)
                pv = ti.get('spritePivot') or {'x': .5, 'y': .5}
                piv = (pv['x'], pv['y']) if al == 9 else _ALIGN.get(al, (.5, .5))
                b = ti.get('spriteBorder') or {}
                name = os.path.splitext(os.path.basename(rel))[0]
                res[21300000] = dict(base, name=name, rect=(0, 0, w, h), pivot=piv,
                                     border=(b.get('x', 0), b.get('y', 0), b.get('z', 0), b.get('w', 0)))
        self._sprites[guid] = res
        return res

    def sprite(self, ref):
        """精灵引用 → (贴图相对路径, 精灵信息)；找不到返回 (None, None)"""
        if not isinstance(ref, dict) or not ref.get('guid'):
            return None, None
        sp = self.sprites_of(ref['guid']).get(int(ref.get('fileID', 0)))
        if sp is None:
            sps = self.sprites_of(ref['guid'])
            if len(sps) == 1:
                sp = next(iter(sps.values()))
        return self.guid2path.get(ref['guid']), sp


# 精灵对齐方式 → 轴心（Unity SpriteAlignment 枚举）
_ALIGN = {0: (.5, .5), 1: (0, 1), 2: (.5, 1), 3: (1, 1), 4: (0, .5), 5: (1, .5), 6: (0, 0), 7: (.5, 0), 8: (1, 0)}

_ALIGN_GET = _ALIGN.get


class _AlignTable(dict):
    def get(self, k, x=.5, y=.5):  # noqa: D401  自定义 = 9 时用 meta 里的 pivot
        return dict.get(self, k, (x, y))


_ALIGN = _AlignTable(_ALIGN)


def png_size(path):
    with open(path, 'rb') as f:
        head = f.read(24)
    if head[:8] != b'\x89PNG\r\n\x1a\n':
        return 0, 0
    import struct
    return struct.unpack('>II', head[16:24])


if __name__ == '__main__':
    pr = Project(sys.argv[1])
    print('guid 数:', len(pr.guid2path))
    for a in sys.argv[2:]:
        for fid, o in load(a).items():
            print(o, list(o.d)[:8])
