#!/usr/bin/env python3
"""Godot 4 文本场景 / 资源（.tscn / .tres）写出器 + 值格式化。只用标准库。"""
import math, os, json


class Raw(str):
    """原样写出的值（Vector2(...)、ExtResource("x") 这类）"""


def num(x):
    if isinstance(x, bool):
        return 'true' if x else 'false'
    if isinstance(x, int):
        return str(x)
    if x is None:
        return 'null'
    x = float(x)
    if math.isinf(x):
        return 'inf' if x > 0 else '-inf'
    if math.isnan(x):
        return '0.0'
    r = repr(round(x, 6))
    return r if ('.' in r or 'e' in r) else r + '.0'


def v2(x, y):
    return Raw(f'Vector2({num(x)}, {num(y)})')


def col(c):
    if isinstance(c, dict):
        return Raw(f"Color({num(c.get('r', 1))}, {num(c.get('g', 1))}, {num(c.get('b', 1))}, {num(c.get('a', 1))})")
    r, g, b, a = c
    return Raw(f'Color({num(r)}, {num(g)}, {num(b)}, {num(a)})')


def nodepath(p):
    return Raw('NodePath(%s)' % json.dumps(p, ensure_ascii=False))


def sname(s):
    return Raw('&' + json.dumps(s, ensure_ascii=False))


def pv2(points):
    return Raw('PackedVector2Array(' + ', '.join(f'{num(x)}, {num(y)}' for x, y in points) + ')')


def pf32(vals):
    return Raw('PackedFloat32Array(' + ', '.join(num(v) for v in vals) + ')')


def pstr(vals):
    return Raw('PackedStringArray(' + ', '.join(json.dumps(v, ensure_ascii=False) for v in vals) + ')')


def fmt(v):
    if isinstance(v, Raw):
        return str(v)
    if isinstance(v, (bool, int, float)) or v is None:
        return num(v)
    if isinstance(v, str):
        return json.dumps(v, ensure_ascii=False)
    if isinstance(v, (list, tuple)):
        return '[' + ', '.join(fmt(x) for x in v) + ']'
    if isinstance(v, dict):
        return '{' + ', '.join(f'{fmt(k)}: {fmt(x)}' for k, x in v.items()) + '}'
    raise TypeError(f'不认识的值 {v!r}')


class Doc:
    """一个 .tscn 或 .tres：外部资源 / 内嵌资源 / 节点（或 [resource]）"""

    def __init__(self, kind='scene', res_type=None, script_class=None):
        self.kind = kind
        self.res_type = res_type
        self.script_class = script_class
        self.ext = {}      # (type, path) -> id
        self.ext_list = []
        self.subs = []     # (type, id, props)
        self.nodes = []    # dict(name, type, parent, props, instance, groups, node_paths)
        self.res_props = {}
        self._sid = 0

    def ext_res(self, typ, path):
        k = (typ, path)
        if k not in self.ext:
            i = str(len(self.ext_list) + 1)
            self.ext[k] = i
            self.ext_list.append((typ, path, i))
        return Raw(f'ExtResource("{self.ext[k]}")')

    def sub_res(self, typ, props, key=None):
        """key 相同的内嵌资源只写一份"""
        if key is not None:
            for t, i, p, k in self.subs:
                if k == key:
                    return Raw(f'SubResource("{i}")')
        self._sid += 1
        i = f'{typ}_{self._sid}'
        self.subs.append((typ, i, props, key))
        return Raw(f'SubResource("{i}")')

    def node(self, name, typ=None, parent=None, props=None, instance=None, groups=None, node_paths=None, index=None):
        n = dict(name=name, type=typ, parent=parent, props=props if props is not None else {}, instance=instance,
                 groups=groups or [], node_paths=node_paths or [])
        self.nodes.append(n)
        return n

    def text(self):
        out = []
        steps = len(self.ext_list) + len(self.subs) + 1
        if self.kind == 'scene':
            out.append(f'[gd_scene load_steps={steps} format=3]\n')
        else:
            sc = f' script_class="{self.script_class}"' if self.script_class else ''
            out.append(f'[gd_resource type="{self.res_type}"{sc} load_steps={steps} format=3]\n')
        for typ, path, i in self.ext_list:
            out.append(f'[ext_resource type="{typ}" path="{path}" id="{i}"]')
        if self.ext_list:
            out.append('')
        for typ, i, props, _ in self.subs:
            out.append(f'[sub_resource type="{typ}" id="{i}"]')
            for k, v in props.items():
                out.append(f'{k} = {fmt(v)}')
            out.append('')
        if self.kind == 'scene':
            for n in self.nodes:
                h = f'[node name={json.dumps(n["name"], ensure_ascii=False)}'
                if n['type'] and not n['instance']:
                    h += f' type="{n["type"]}"'
                if n['parent'] is not None:
                    h += f' parent={json.dumps(n["parent"], ensure_ascii=False)}'
                if n['node_paths']:
                    h += ' node_paths=' + str(pstr(n['node_paths']))
                if n['instance']:
                    h += f' instance={n["instance"]}'
                if n['groups']:
                    h += ' groups=[' + ', '.join(json.dumps(g, ensure_ascii=False) for g in n['groups']) + ']'
                out.append(h + ']')
                for k, v in n['props'].items():
                    out.append(f'{k} = {fmt(v)}')
                out.append('')
        else:
            out.append('[resource]')
            for k, v in self.res_props.items():
                out.append(f'{k} = {fmt(v)}')
            out.append('')
        return '\n'.join(out)

    def save(self, path):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'w', encoding='utf-8') as f:
            f.write(self.text())


def safe_name(s):
    """Godot 节点名不能有 . : @ / " %"""
    for ch in '.:@/"%':
        s = s.replace(ch, '_')
    return s.strip() or '_'
