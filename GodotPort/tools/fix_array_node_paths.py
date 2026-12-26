#!/usr/bin/env python3
"""EXP-0078：把已生成的 .tscn 里"值是数组"的属性从节点头的 node_paths 里去掉（和 tools/u2g/scene_conv.py 的修正同一口径，不用整套重转）。
原因：导出成 .scn 后，无类型 Array 里的 NodePath 按 node_paths 解析出来是 Nil，release 包里开始界面打不开（真机 p1）。
用法：python3 tools/fix_array_node_paths.py <工程目录>...（原地改，打印改了哪些）"""
import re, sys, pathlib
HDR = re.compile(r'^(\[node [^\n]*?) node_paths=PackedStringArray\(([^)]*)\)([^\n]*\])$')
def fix(text):
    lines = text.split('\n'); changed = []
    for i, ln in enumerate(lines):
        m = HDR.match(ln)
        if not m:
            continue
        names = re.findall(r'"([^"]*)"', m.group(2))
        arr = set()
        for j in range(i + 1, len(lines)):
            if lines[j].startswith('['):
                break
            pm = re.match(r'^([A-Za-z_][\w/]*) = \[', lines[j])
            if pm and pm.group(1) in names:
                arr.add(pm.group(1))
        if not arr:
            continue
        keep = [n for n in names if n not in arr]
        mid = (' node_paths=PackedStringArray(' + ', '.join(f'"{n}"' for n in keep) + ')') if keep else ''
        lines[i] = m.group(1) + mid + m.group(3)
        changed += sorted(arr)
    return '\n'.join(lines), changed
for root in sys.argv[1:]:
    for p in sorted(pathlib.Path(root).rglob('*.tscn')):
        if '.godot' in p.parts:
            continue
        t = p.read_text()
        nt, ch = fix(t)
        if ch:
            p.write_text(nt)
            print(f'{p}: {",".join(ch)}')
