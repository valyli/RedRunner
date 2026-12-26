#!/usr/bin/env python3
"""转换总入口：Unity 文本工程 → Godot 工程里的 converted/（场景、预制体、动画、控制器、设置）和 assets/（贴图、字体、声音）。

用法: convert.py [--only <Unity 相对路径>...]
输出日志: tools/u2g/out/convert-log.txt（警告）+ convert-stats.json（计数）
"""
import os, sys, json, glob, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import unity_yaml as UY
import scene_conv as SC
import anim_conv
from assets import AssetDB
from tscn import Doc

HERE = os.path.dirname(os.path.abspath(__file__))
# 仓库布局：根目录 = Unity 工程，Godot/ = 输出工程；Assets/Sounds 已是合成替身音
REPO = os.path.abspath(os.path.join(HERE, '..', '..'))
UNITY = os.environ.get('U2G_UNITY', REPO)
GODOT = os.environ.get('U2G_GODOT', os.path.join(REPO, 'Godot'))
SYNTH = os.environ.get('U2G_SYNTH', os.path.join(UNITY, 'Assets', 'Sounds'))
SKIP_DIRS = ('Assets/Standard Assets/', 'Assets/SaveGameFree/', 'Assets/Editor/')


def load_settings(pr):
    tm = next(iter(UY.load(os.path.join(pr.root, 'ProjectSettings/TagManager.asset')).values())).d
    SC.SORT_LAYERS[:] = [(s['name'], int(s['uniqueID']) & 0xffffffff) for s in tm['m_SortingLayers']]
    ph = next(iter(UY.load(os.path.join(pr.root, 'ProjectSettings/Physics2DSettings.asset')).values())).d
    hexs = ph['m_LayerCollisionMatrix']
    for L in range(32):
        row = bytes.fromhex(hexs[L * 8:(L + 1) * 8])
        bits = int.from_bytes(row, 'little')
        SC.NO_COLLIDE[L] = {i for i in range(32) if not (bits >> i) & 1}
    dm = (ph.get('m_DefaultMaterial') or {})
    return dm


def script_map(pr):
    m = {}
    for guid, rel in pr.guid2path.items():
        if not rel.endswith('.cs') or rel.startswith(SKIP_DIRS):
            continue
        cls = os.path.splitext(os.path.basename(rel))[0]
        sub = rel[len('Assets/Scripts/'):] if rel.startswith('Assets/Scripts/') else rel[len('Assets/'):]
        m[guid] = (cls, 'res://scripts/game/' + os.path.splitext(sub)[0] + '.gd')
    return m


def convert_asset(pr, adb, log, smap, rel):
    """ScriptableObject .asset → .tres（脚本 = 移植后的 Resource 类）"""
    o = next(o for o in UY.load(os.path.join(pr.root, rel)).values() if o.type == 'MonoBehaviour')
    cls, script = smap[o.d['m_Script']['guid']]
    res = SC.asset_res(rel)
    sc = SC.SceneConverter(pr, adb, log, smap, res)
    sc.doc = Doc('resource', 'Resource', script_class=cls)
    sc.gos, sc.tr_go, sc.comp_owner = {}, {}, {}
    sc.doc.res_props['script'] = sc.doc.ext_res('Script', script)
    for k, v in o.d.items():
        if k in SC.SKIP_FIELDS:
            continue
        val, _ = sc.conv_value(v, '.')
        if val is not None:
            sc.doc.res_props[k] = val
    sc.doc.save(os.path.join(GODOT, res[len('res://'):]))
    return res


def main():
    t0 = time.time()
    only = sys.argv[sys.argv.index('--only') + 1:] if '--only' in sys.argv else None
    pr = UY.Project(UNITY)
    log = SC.Log()
    dm = load_settings(pr)
    adb = AssetDB(pr, GODOT, SYNTH, log)
    smap = script_map(pr)
    jobs = []
    for f in sorted(glob.glob(os.path.join(UNITY, 'Assets/Prefabs/**/*.prefab'), recursive=True)):
        jobs.append((os.path.relpath(f, UNITY), 'prefab'))
    jobs.append(('Assets/Scenes/Play.unity', 'scene'))
    if only:
        jobs = [j for j in jobs if j[0] in only]
    else:
        # 动画库按内容哈希起名，内容变了旧文件不会被覆盖；全量转换前先清掉，免得导出时带上过时的库
        import shutil
        shutil.rmtree(os.path.join(GODOT, 'converted', 'anims'), ignore_errors=True)
    done = []
    for rel, kind in jobs:
        res = SC.prefab_res(rel) if kind == 'prefab' else 'res://converted/scenes/' + os.path.splitext(os.path.basename(rel))[0] + '.tscn'
        sc = SC.SceneConverter(pr, adb, log, smap, res)
        if dm.get('guid'):
            mo = next(iter(UY.load(os.path.join(pr.root, pr.ref_path(dm))).values())).d
            sc.default_mat = (float(mo.get('friction', 0.4)), float(mo.get('bounciness', 0)))
        try:
            doc = sc.convert(os.path.join(UNITY, rel), kind)
        except Exception as e:
            import traceback
            traceback.print_exc()
            log.warn(f'转换失败 {rel}: {e!r}')
            continue
        doc.save(os.path.join(GODOT, res[len('res://'):]))
        done.append(res)
        log.inc('tscn')
    if not only:
        convert_asset(pr, adb, log, smap, 'Assets/Generation Settings.asset')
    os.makedirs(os.path.join(HERE, 'out'), exist_ok=True)
    with open(os.path.join(HERE, 'out', 'convert-log.txt'), 'w', encoding='utf-8') as f:
        f.write('\n'.join(log.warns) + '\n')
    stats = dict(log.counts, **adb.stats, seconds=round(time.time() - t0, 1), warnings=len(log.warns))
    with open(os.path.join(HERE, 'out', 'convert-stats.json'), 'w', encoding='utf-8') as f:
        json.dump(stats, f, ensure_ascii=False, indent=1)
    print(json.dumps(stats, ensure_ascii=False))
    print(f'警告 {len(log.warns)} 条，见 tools/u2g/out/convert-log.txt')


if __name__ == '__main__':
    main()
