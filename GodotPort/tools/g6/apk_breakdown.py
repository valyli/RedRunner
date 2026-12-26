#!/usr/bin/env python3
"""EXP-0078 阶段 8：把 APK 分成 引擎本体 / 代码 / 贴图 / 音频 / 字体 / 其他，给出压缩前（文件原始大小）和压缩后（APK 里占的字节）。
用法：apk_breakdown.py <名字>=<apk> [...]    例：apk_breakdown.py unity=build/redrunner-unity.apk godot=build/redrunner-godot.apk
      加 --unity-packed runs/g6/unity-box/packed.tsv 时，Unity 的 *.assets（按 1MB 切片）先拼回整文件，
      再按 Build Report 里每个对象的偏移和大小归类；每个对象单独 zlib 压一遍估它的可压性，按比例分摊切片在 APK 里的实际压缩后大小。
归类：
  引擎本体：lib/ 下引擎运行库（libunity.so / libgodot_android.so / libc++_shared.so / libmain.so）、classes.dex（Java 层）、Unity 引擎自带资源（unity default resources、unity_builtin_extra）
  代码：Unity 的 libil2cpp.so（游戏脚本 + .NET 基础库 + UnityEngine 托管层的 AOT 结果）、lib_burst_generated.so、global-metadata.dat、*.dll-resources.dat；Godot 的 .gd/.gdc
  贴图：Unity 的 Texture2D 对象（含精灵图集、启动画面图）；Godot 的 .ctex 等
  音频：Unity 的 sharedassets0.resource 和 AudioClip 对象；Godot 的 .oggvorbisstr/.sample/.mp3str
  字体：Unity 的 Font 对象和字体源文件导出的贴图；Godot 的 .fontdata/.ttf/.otf
  其他：场景、预制、动画、精灵/粒子数据、工程设置、清单、res/、签名等
输出 markdown 表到 stdout，明细 tsv 写 runs/g6/breakdown-<名字>.tsv。
"""
import collections, csv, os, re, sys, zipfile, zlib

H = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
CATS = ["引擎本体", "代码", "贴图", "音频", "字体", "其他"]
ENGINE_LIBS = ("libunity.so", "libgodot_android.so", "libc++_shared.so", "libmain.so")


def cat_entry(name):
    b = os.path.basename(name)
    low = name.lower()
    if name.startswith("lib/"):
        return "引擎本体" if b in ENGINE_LIBS else "代码"
    if name == "classes.dex" or re.match(r"classes\d*\.dex$", name):
        return "引擎本体"
    if b in ("unity default resources", "unity_builtin_extra"):
        return "引擎本体"
    if low.endswith(("global-metadata.dat", ".dll-resources.dat", ".gd", ".gdc")):
        return "代码"
    if low.endswith((".ctex", ".etc2.ctex", ".astc.ctex", ".s3tc.ctex", ".image")) or (name.startswith("assets/") and low.endswith((".png", ".jpg", ".webp"))):
        return "贴图"
    if low.endswith((".oggvorbisstr", ".sample", ".mp3str", ".ogg", ".wav", ".mp3")) or b == "sharedassets0.resource":
        return "音频"
    if low.endswith((".fontdata", ".ttf", ".otf")):
        return "字体"
    return "其他"


def cat_unity_obj(typ, source):
    s = source.lower()
    if typ == "Font" or s.endswith((".ttf", ".otf")):
        return "字体"
    if typ in ("Texture2D", "Cubemap", "Texture3D", "RenderTexture"):
        return "贴图"
    if typ == "AudioClip":
        return "音频"
    return "其他"


def deflate_len(b):
    c = zlib.compressobj(6, zlib.DEFLATED, -15)
    return len(c.compress(b) + c.flush())


def breakdown(apk, packed=None):
    z = zipfile.ZipFile(apk)
    rows = []  # (cat, item, uncompressed, compressed)
    split = collections.defaultdict(list)
    for zi in z.infolist():
        m = re.match(r"(assets/bin/Data/.+\.assets)\.split(\d+)$", zi.filename)
        if packed is not None and m:
            split[m.group(1)].append((int(m.group(2)), zi))
            continue
        if packed is not None and zi.filename.startswith("assets/bin/Data/") and os.path.basename(zi.filename) in packed and os.path.basename(zi.filename) != "sharedassets0.resource":
            split[zi.filename].append((0, zi))
            continue
        rows.append((cat_entry(zi.filename), zi.filename, zi.file_size, zi.compress_size))
    for fname, parts in split.items():
        parts.sort()
        data = b"".join(z.read(zi) for _, zi in parts)
        actual = sum(zi.compress_size for _, zi in parts)
        objs = sorted(packed.get(os.path.basename(fname), []), key=lambda o: o[2])
        pieces = []  # (cat, label, size, est_comp)
        pos = 0
        for typ, src, off, size in objs:
            if off > pos:
                pieces.append(("其他", "（文件头/对象表/对齐）", off - pos, deflate_len(data[pos:off])))
            pieces.append((cat_unity_obj(typ, src), typ, size, deflate_len(data[off:off + size])))
            pos = max(pos, off + size)
        if pos < len(data):
            pieces.append(("其他", "（文件头/对象表/对齐）", len(data) - pos, deflate_len(data[pos:])))
        est = sum(p[3] for p in pieces) or 1
        agg = collections.defaultdict(lambda: [0, 0.0])
        for c, label, size, e in pieces:
            agg[(c, label)][0] += size
            agg[(c, label)][1] += e * actual / est
        for (c, label), (u, comp) in agg.items():
            rows.append((c, f"{os.path.basename(fname)}:{label}", u, int(round(comp))))
    return rows, os.path.getsize(apk)


def load_packed(path):
    d = collections.defaultdict(list)
    with open(path, encoding="utf-8") as f:
        for line in f:
            if line.startswith("#") or line.startswith("file\t"):
                continue
            p = line.rstrip("\n").split("\t")
            if len(p) < 5:
                continue
            d[p[0]].append((p[1], p[2], int(p[3]), int(p[4])))
    return d


def mib(n):
    return f"{n / 1048576:.2f}"


def main(argv):
    packed = None
    if "--unity-packed" in argv:
        i = argv.index("--unity-packed")
        packed = load_packed(argv[i + 1])
        argv = argv[:i] + argv[i + 2:]
    results = {}
    for a in argv:
        name, apk = a.split("=", 1)
        rows, total = breakdown(apk, packed if name.startswith("unity") else None)
        results[name] = (rows, total)
        with open(os.path.join(H, f"runs/g6/breakdown-{name}.tsv"), "w", encoding="utf-8") as f:
            f.write("类别\t条目\t压缩前字节\tAPK里字节\n")
            for r in sorted(rows, key=lambda r: (CATS.index(r[0]), -r[3])):
                f.write("\t".join(map(str, r)) + "\n")
    names = list(results)
    print("| 类别 | " + " | ".join(f"{n} 压缩前 MiB | {n} APK 里 MiB" for n in names) + " |")
    print("|---|" + "---:|---:|" * len(names))
    for c in CATS:
        cells = []
        for n in names:
            rows = results[n][0]
            u = sum(r[2] for r in rows if r[0] == c)
            k = sum(r[3] for r in rows if r[0] == c)
            cells += [mib(u), mib(k)]
        print(f"| {c} | " + " | ".join(cells) + " |")
    cells = []
    for n in names:
        rows, total = results[n]
        cells += [mib(sum(r[2] for r in rows)), mib(total)]
    print("| 合计（APK 文件大小） | " + " | ".join(cells) + " |")
    for n in names:
        rows, total = results[n]
        print(f"{n}: APK {total} 字节，条目压缩后合计 {sum(r[3] for r in rows)}（差的是 zip 头和对齐）")


if __name__ == "__main__":
    main(sys.argv[1:])
