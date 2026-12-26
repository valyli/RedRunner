#!/usr/bin/env python3
"""把 .prefab / .unity 的物体层级打成缩进文本（物体名 [层/标签] 组件列表），转换前看结构用。
用法: dump_tree.py <unity工程> <文件> [--fields 组件类型名...]"""
import os, sys
sys.path.insert(0, os.path.dirname(__file__))
import unity_yaml as U


def script_name(pr, ref):
    p = pr.ref_path(ref)
    return os.path.splitext(os.path.basename(p))[0] if p else '?script'


def comp_label(pr, o):
    if o.type == 'MonoBehaviour':
        return script_name(pr, o.d.get('m_Script'))
    return o.type


def main():
    root, path = sys.argv[1], sys.argv[2]
    show = set(sys.argv[sys.argv.index('--fields') + 1:]) if '--fields' in sys.argv else set()
    pr = U.Project(root)
    objs = U.load(path)
    tr_of_go = {}
    for o in objs.values():
        if o.type in ('Transform', 'RectTransform') and not o.stripped:
            tr_of_go[o.d['m_GameObject']['fileID']] = o

    def walk(tr, depth):
        go = objs.get(tr.d['m_GameObject']['fileID'])
        if go is None:
            return
        comps = []
        for c in go.d.get('m_Component', []):
            co = objs.get(c['component']['fileID'])
            if co is not None and co.type not in ('Transform', 'RectTransform'):
                comps.append(co)
        lp = tr.d.get('m_LocalPosition', {})
        ls = tr.d.get('m_LocalScale', {})
        extra = ''
        if lp and any(abs(lp.get(k, 0)) > 1e-6 for k in 'xyz'):
            extra += f" p=({lp.get('x',0):g},{lp.get('y',0):g},{lp.get('z',0):g})"
        if ls and any(abs(ls.get(k, 1) - 1) > 1e-6 for k in 'xy'):
            extra += f" s=({ls.get('x',1):g},{ls.get('y',1):g})"
        lr = tr.d.get('m_LocalRotation', {})
        if lr and abs(lr.get('z', 0)) > 1e-6:
            import math
            extra += f" r={math.degrees(2*math.atan2(lr['z'], lr['w'])):.1f}"
        act = '' if go.d.get('m_IsActive', 1) else ' (inactive)'
        print('  ' * depth + f"{go.d.get('m_Name')}{act} [L{go.d.get('m_Layer')} {go.d.get('m_TagString')}]{extra} :: " +
              ', '.join(comp_label(pr, c) for c in comps))
        for c in comps:
            if comp_label(pr, c) in show:
                for k, v in c.d.items():
                    if k.startswith('m_') and k not in ('m_ObjectHideFlags', 'm_CorrespondingSourceObject', 'm_PrefabInstance', 'm_PrefabAsset', 'm_GameObject', 'm_Script', 'm_EditorHideFlags', 'm_EditorClassIdentifier'):
                        print('  ' * depth + f'    {k} = {str(v)[:300]}')
        for ch in tr.d.get('m_Children', []):
            c = objs.get(ch['fileID'])
            if c is None:
                continue
            if c.stripped:
                print('  ' * (depth + 1) + f"<prefab instance child {c.fid} of {c.d.get('m_PrefabInstance')}>")
                continue
            walk(c, depth + 1)

    roots = [t for t in tr_of_go.values() if not (t.d.get('m_Father') or {}).get('fileID')]
    for t in roots:
        walk(t, 0)
    for o in objs.values():
        if o.type == 'PrefabInstance':
            src = pr.ref_path(o.d.get('m_SourcePrefab'))
            par = (o.d.get('m_Modification') or {}).get('m_TransformParent', {}).get('fileID')
            mods = (o.d.get('m_Modification') or {}).get('m_Modifications') or []
            name = next((m['value'] for m in mods if m['propertyPath'] == 'm_Name'), '')
            print(f'PrefabInstance {o.fid}: {src} name={name!r} parent={par} mods={len(mods)}')


if __name__ == '__main__':
    main()
