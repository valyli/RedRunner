#!/usr/bin/env python3
"""EXP-0078 G6：从 Unity 打包日志的 Build Report（每个资源的未压缩大小）+ 贴图 .meta + PNG 尺寸，反推每张贴图在 Android 包里的格式。
每像素字节：RGBA32=4、RGB24=3、ETC2_RGBA8/ASTC4x4=1、ETC2_RGB/ASTC6x6≈0.44/0.5 ... 用 大小/(宽*高) 判断。
用法：python3 tools/g6/unity_tex_infer.py > runs/g6/unity-textures.tsv"""
import re, struct, sys, os, glob
H = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
P = H + '/redrunner-unity-bench'
LOG = H + '/runs/android/build-android.log'
lines = open(LOG, encoding='utf-8', errors='replace').read().split('\n')
i0 = next(i for i, l in enumerate(lines) if l.startswith('Used Assets and files'))
U = {'kb': 1024, 'mb': 1024 * 1024, 'gb': 1 << 30}
rows = []
for l in lines[i0 + 1:]:
    m = re.match(r'\s*([\d.]+) (kb|mb|gb)\t\s*[\d.]+% (.*)$', l)
    if not m: break
    rows.append((float(m[1]) * U[m[2]], m[3]))
def pngsize(f):
    with open(f, 'rb') as fh: d = fh.read(24)
    return struct.unpack('>II', d[16:24])
# 图集里的精灵（不单独出贴图）
atlas_guids = set(re.findall(r'- ([0-9a-f]{32}): 21300000', open(P + '/Assets/Sprites/RedRunner/Tiles Atlas.spriteatlas').read()))
def meta(f):
    t = open(f + '.meta').read()
    guid = re.search(r'guid: (\w+)', t)[1]
    plat = {}
    for blk in re.split(r'\n  - serializedVersion: \d+\n', t)[1:]:
        bt = re.search(r'buildTarget: (\w+)', blk)
        if not bt: continue
        g = lambda k: int(re.search(k + r': (-?\d+)', blk)[1])
        plat[bt[1]] = dict(max=g('maxTextureSize'), fmt=g('textureFormat'), comp=g('textureCompression'), ov=g('overridden'))
    mip = int(re.search(r'enableMipMap: (\d)', t)[1])
    return guid, plat, mip
out = []
tot = {}
print('size_bytes\tw\th\tbpp\tinfer\tcomp\tfmt\tov\tmip\tpath')
for sz, name in rows:
    if not name.lower().endswith('.png'): continue
    f = P + '/' + name
    if not os.path.exists(f): print(f'{int(sz)}\t?\t?\t?\tmissing\t\t\t\t\t{name}'); continue
    w, h = pngsize(f)
    guid, plat, mip = meta(f)
    a = plat.get('Android', {})
    d = plat.get('DefaultTexturePlatform', {})
    s = a if a.get('ov') else d
    mx = s.get('max', 2048)
    sc = min(1.0, mx / max(w, h))
    W, Hh = max(1, round(w * sc)), max(1, round(h * sc))
    px = W * Hh * (4 / 3 if mip else 1)
    bpp = sz / px
    inferred = 'RGBA32' if bpp > 3.3 else 'RGB24' if bpp > 2.5 else 'RGBA16?' if bpp > 1.5 else 'ETC2_RGBA8/ASTC4x4' if bpp > 0.75 else 'ETC2_RGB/ASTC5x5~6x6' if bpp > 0.3 else 'ASTC8x8?'
    if guid in atlas_guids: inferred += '(in atlas?)'
    tot[inferred] = tot.get(inferred, 0) + sz
    print(f'{int(sz)}\t{W}\t{Hh}\t{bpp:.2f}\t{inferred}\t{s.get("comp")}\t{s.get("fmt")}\t{a.get("ov")}\t{mip}\t{name}')
for k, v in sorted(tot.items(), key=lambda x: -x[1]): print(f'# {k}\t{v/1048576:.2f} MiB', file=sys.stderr)
