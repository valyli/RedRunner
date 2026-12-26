#!/usr/bin/env python3
"""EXP-0078 A15 GPU 优化：给大贴图的 CPUParticles2D 算"贴合轮廓"的三角形，写进场景 metadata/ufill。

Godot 的粒子一律画整张贴图大小的方片，透明边也要逐像素采样、混合；本游戏的云贴图只有约 52% 的像素 alpha>0。
引擎补丁（engine-patches/godot-p8，CPUParticles2D.fill_polygon）让粒子改画这里给的三角形；运行时由 scripts/u/u_fill.gd 设上
（引擎没有这个属性就跳过 = 原版行为）。画面不变：多边形包住所有 alpha>0 的像素再外扩 PAD 像素（盖住双线性过滤和 ETC2 压缩块的边）。
做法：贴图按高度切 BANDS 条，每条取覆盖像素的最左 / 最右 → 矩形（阶梯形），相邻同宽的条合并。
用法: fill_poly.py <场景.tscn>...（原地改，已有 metadata/ufill 的先删再写）
"""
import re, subprocess, sys, os
import numpy as np

BANDS, PAD, MIN_PX, MIN_SAVE = 16, 3, 128, 0.2
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'redrunner-godot')


def rgba(p):
    w, h = [int(x) for x in subprocess.run(['ffprobe', '-v', 'error', '-select_streams', 'v', '-show_entries', 'stream=width,height',
                                            '-of', 'csv=p=0', p], capture_output=True, text=True, check=True).stdout.strip().split(',')]
    raw = subprocess.run(['ffmpeg', '-loglevel', 'error', '-i', p, '-f', 'rawvideo', '-pix_fmt', 'rgba', '-'], capture_output=True, check=True).stdout
    return np.frombuffer(raw, np.uint8).reshape(h, w, 4)


def stair(path):
    a = rgba(path)
    h, w = a.shape[:2]
    if max(w, h) < MIN_PX:
        return None, 1.0
    m = a[..., 3] > 0
    for _ in range(PAD):
        d = m.copy()
        d[1:] |= m[:-1]; d[:-1] |= m[1:]; d[:, 1:] |= m[:, :-1]; d[:, :-1] |= m[:, 1:]
        m = d
    rects = []
    for i in range(BANDS):
        y0, y1 = i * h // BANDS, (i + 1) * h // BANDS
        cols = np.where(m[y0:y1].any(0))[0]
        if not len(cols):
            continue
        x0, x1 = int(cols[0]), int(cols[-1]) + 1
        if rects and rects[-1][3] == y0 and rects[-1][0] == x0 and rects[-1][2] == x1:
            rects[-1][3] = y1
        else:
            rects.append([x0, y0, x1, y1])
    area = sum((r[2] - r[0]) * (r[3] - r[1]) for r in rects) / (w * h)
    tris = []
    for x0, y0, x1, y1 in rects:
        tris += [(x0, y0), (x1, y0), (x1, y1), (x1, y1), (x0, y1), (x0, y0)]
    return tris, area


def main(paths):
    cache = {}
    for scene in paths:
        s = open(scene, encoding='utf-8').read()
        s = re.sub(r'\nmetadata/ufill = PackedVector2Array\([^)]*\)', '', s)
        ext = dict(re.findall(r'\[ext_resource type="Texture2D"[^\]]*path="res://([^"]+)" id="([^"]+)"\]', s))
        ext = {v: k for k, v in ext.items()}
        out, n = [], 0
        for sec in re.split(r'(?=\n\[node )', s):
            if 'type="CPUParticles2D"' in sec.split('\n', 2)[1] if sec.startswith('\n[node') else False:
                mt = re.search(r'\ntexture = ExtResource\("([^"]+)"\)', sec)
                if mt and mt.group(1) in ext:
                    rel = ext[mt.group(1)]
                    if rel not in cache:
                        cache[rel] = stair(os.path.join(ROOT, rel))
                    tris, area = cache[rel]
                    if tris and 1 - area >= MIN_SAVE:
                        line = '\nmetadata/ufill = PackedVector2Array(' + ', '.join(f'{x}, {y}' for x, y in tris) + ')'
                        sec = sec[:mt.end()] + line + sec[mt.end():]
                        n += 1
                        name = re.search(r'name="([^"]+)"', sec).group(1)
                        parent = re.search(r'parent="([^"]+)"', sec)
                        print(f'{os.path.basename(scene)}: {parent.group(1) if parent else ""}/{name} {os.path.basename(rel)} '
                              f'{len(tris) // 3} 三角形，面积 {area:.2f}')
            out.append(sec)
        open(scene, 'w', encoding='utf-8').write(''.join(out))
        print(f'{scene}: {n} 个粒子写了 ufill')


if __name__ == '__main__':
    main(sys.argv[1:])
