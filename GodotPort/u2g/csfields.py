#!/usr/bin/env python3
"""从 C# 源码里粗抽字段类型（只为两件事）：
1. 转换场景时把 YAML 里的值转成字段的真实类型（Unity 把 bool 存成 0/1，float 字段可能存成整数），
   否则 GDScript 带类型的变量赋值会报错；
2. 生成移植脚本开头的 @export 声明（gen 模式：csfields.py gen <类名>），手工移植时直接贴进 .gd。

用法: csfields.py gen <类名>...   打印 @export 行
"""
import os, re, sys, glob, functools

HERE = os.path.dirname(os.path.abspath(__file__))
UNITY = os.path.abspath(os.path.join(HERE, '..', '..', 'redrunner-unity-text'))

_DECL = re.compile(r'(?:\[[^\]]*\]\s*)*(?:(public|protected|private|internal)\s+)?(?:(static|const|readonly)\s+)?'
                   r'([A-Za-z_][\w.]*(?:<[\w, .]+>)?(?:\[\])?)\s+([A-Za-z_]\w*)\s*(=[^;{]*)?;')
_CLASS = re.compile(r'\bclass\s+(\w+)(?:\s*<[^>]*>)?\s*(?::\s*([\w.]+))?')
_SKIP_T = {'return', 'new', 'using', 'namespace', 'else', 'yield', 'throw', 'goto', 'case', 'var', 'out', 'ref', 'in'}


def _strip(src):
    src = re.sub(r'/\*.*?\*/', '', src, flags=re.S)
    src = re.sub(r'//[^\n]*', '', src)
    src = re.sub(r'"(?:\\.|[^"\\])*"', '""', src)
    return src


@functools.lru_cache(maxsize=None)
def _index():
    """类名 → (文件, 基类, {字段: 类型})（只看类体最外层的声明：花括号深度 = 类深度 + 1）"""
    out = {}
    for f in glob.glob(os.path.join(UNITY, 'Assets', '**', '*.cs'), recursive=True):
        if 'Standard Assets' in f:
            continue
        src = _strip(open(f, encoding='utf-8', errors='replace').read())
        # 按类切：找到 class 声明后，取它的花括号块
        for m in _CLASS.finditer(src):
            i = src.find('{', m.end())
            if i < 0:
                continue
            depth, j = 0, i
            body_top = []
            buf = []
            while j < len(src):
                ch = src[j]
                if ch == '{':
                    depth += 1
                    if depth == 2:
                        body_top.append(''.join(buf))
                        buf = []
                elif ch == '}':
                    depth -= 1
                    if depth == 0:
                        break
                    if depth == 1:
                        buf.append(';')
                elif depth == 1:
                    buf.append(ch)
                j += 1
            body_top.append(''.join(buf))
            top = ''.join(body_top)
            fields = {}
            for d in _DECL.finditer(top):
                acc, mod, typ, name, init = d.groups()
                if typ in _SKIP_T or mod in ('static', 'const'):
                    continue
                attrs = d.group(0).split(typ, 1)[0]
                serial = acc == 'public' or 'SerializeField' in attrs
                if 'NonSerialized' in attrs:
                    serial = False
                fields[name] = (typ, serial, (init or '')[1:].strip())
            out.setdefault(m.group(1), (f, m.group(2), fields))
    return out


def fields(cls):
    """类（含基类）的字段 {名字: (C# 类型, 是否序列化, 初值)}"""
    idx = _index()
    res = {}
    chain = []
    c = cls
    while c and c in idx and c not in chain:
        chain.append(c)
        c = idx[c][1]
        if c:
            c = c.split('.')[-1]
    for c in reversed(chain):
        res.update(idx[c][2])
    return res


def cast(cs_type, v):
    """YAML 值 → 按 C# 类型转换（只处理基础类型和它们的数组）"""
    t = cs_type.replace('[]', '')
    arr = cs_type.endswith('[]') or cs_type.startswith('List<')
    if cs_type.startswith('List<'):
        t = cs_type[5:-1]

    def one(x):
        if isinstance(x, bool) or x is None:
            return x
        if t == 'bool' and isinstance(x, (int, float)):
            return bool(x)
        if t in ('float', 'double') and isinstance(x, (int, float)):
            return float(x)
        if t in ('int', 'long', 'short', 'byte', 'uint') and isinstance(x, (int, float)):
            return int(x)
        if t == 'string' and x is not None and not isinstance(x, str):
            return str(x)
        return x
    if arr and isinstance(v, list):
        return [one(x) for x in v]
    return one(v)


_GD = {'bool': 'bool', 'float': 'float', 'double': 'float', 'int': 'int', 'long': 'int', 'string': 'String',
       'Vector2': 'Vector2', 'Vector3': 'Vector3', 'Color': 'Color', 'AudioClip': 'AudioStream', 'Sprite': 'Texture2D',
       'Font': 'FontFile', 'AnimationCurve': 'Array', 'Texture2D': 'Texture2D', 'LayerMask': 'int', 'Quaternion': 'Quaternion'}
_NODE = {'GameObject', 'Transform', 'Collider2D', 'Rigidbody2D', 'Animator', 'SpriteRenderer', 'ParticleSystem',
         'AudioSource', 'Camera', 'Text', 'Image', 'Button', 'CanvasGroup', 'RectTransform', 'MonoBehaviour',
         'BoxCollider2D', 'CircleCollider2D', 'PolygonCollider2D', 'Selectable', 'Canvas', 'Component', 'Renderer'}


def gd_type(t):
    if t.endswith('[]') or t.startswith('List<'):
        inner = t[:-2] if t.endswith('[]') else t[5:-1]
        it = gd_type(inner)
        return f'Array[{it}]' if it not in ('Variant',) else 'Array'
    if t in _GD:
        return _GD[t]
    if t in _NODE or t in _index():
        f = _index().get(t)
        return 'Node'
    if 'Event' in t:
        return 'Array'
    return 'Variant'


if __name__ == '__main__':
    if len(sys.argv) > 2 and sys.argv[1] == 'gen':
        for cls in sys.argv[2:]:
            print(f'# ---- {cls}（csfields.py 生成）')
            for n, (t, s, init) in fields(cls).items():
                if not s:
                    continue
                gt = gd_type(t)
                if gt == 'Variant':
                    print(f'var {n}  # C#: {t}')
                else:
                    print(f'@export var {n}: {gt}  # C#: {t}' + (f' = {init}' if init else ''))
