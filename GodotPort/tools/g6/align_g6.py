#!/usr/bin/env python3
"""EXP-0078 阶段 8（G6 包体口径对齐）：把 redrunner-godot-g6/ 的音频、贴图导入设置改成和 Unity 包实际用的一样。
只改 redrunner-godot-g6/，不碰 redrunner-godot/。依据是打包机上 G6Inspect 导出的 runs/g6/unity-box/{audio,textures,atlases}.tsv。

用法：
  python3 tools/g6/align_g6.py plan      只打印要做什么（音频转码清单写到 runs/g6/audio-plan.tsv，给 prepare_g6.sh 用）
  python3 tools/g6/align_g6.py refs      从 redrunner-godot 同步脚本和场景后：音频引用改成 .ogg、贴图导入设置重做（不重新转码）
  python3 tools/g6/align_g6.py apply     音频转码完成后：删已转成 ogg 的原 wav/mp3 及其 .import、改场景里的引用路径、
                                         两个 PCM 的 wav 改 compress/mode=0、贴图 .import 按 Unity 实际格式改 compress/mode
结果清单写 runs/g6/align-audio.tsv、runs/g6/align-textures.tsv。
"""
import csv, os, re, sys

H = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
P = os.path.join(H, "redrunner-godot-g6")
UB = os.path.join(H, "runs/g6/unity-box")
OUT = os.path.join(H, "runs/g6")
LAUNCHER_ICON = "Assets/Sprites/RedRunner/Icons/Icon_128.png"  # export_presets 的 launcher_icons/main_192x192


def tsv(path):
    with open(path, newline="", encoding="utf-8") as f:
        return list(csv.DictReader(f, delimiter="\t"))


def g_path(unity_path):
    # Unity 的 Assets/... 对应 Godot 工程的 assets/...
    assert unity_path.startswith("Assets/")
    return os.path.join(P, "assets", unity_path[len("Assets/"):])


def audio_plan():
    rows = []
    for r in tsv(os.path.join(UB, "audio.tsv")):
        src = g_path(r["path"])
        if not os.path.exists(src):
            continue
        fmt = r["compressionFormat"]
        if fmt == "Vorbis":
            dst = os.path.splitext(src)[0] + ".ogg"
            rows.append(("vorbis", src, dst, r["quality"], r["freq"], r["channels"], r["compSize"]))
        elif fmt == "PCM":
            rows.append(("pcm", src, src, r["quality"], r["freq"], r["channels"], r["compSize"]))
        else:
            rows.append((fmt.lower(), src, src, r["quality"], r["freq"], r["channels"], r["compSize"]))
    return rows


def set_param(text, key, value):
    pat = re.compile(r"^" + re.escape(key) + r"=.*$", re.M)
    if pat.search(text):
        return pat.sub(key + "=" + value, text)
    return text.rstrip("\n") + "\n" + key + "=" + value + "\n"


def all_renames():
    """按 Unity audio.tsv 算出全部「原 wav/mp3 → .ogg」改名（只要 g6 里已经有转好的 .ogg），不管原文件还在不在。
    同步主目录的场景后用：同步过来的场景里还是旧路径。"""
    ren = {}
    for r in tsv(os.path.join(UB, "audio.tsv")):
        if r["compressionFormat"] != "Vorbis":
            continue
        src = g_path(r["path"])
        dst = os.path.splitext(src)[0] + ".ogg"
        if src != dst and os.path.exists(dst):
            ren["res://" + os.path.relpath(src, P)] = "res://" + os.path.relpath(dst, P)
    return ren


def rewrite_refs(renames):
    # 改引用路径（场景、资源、脚本、json）
    n_files = 0
    for root, _, files in os.walk(P):
        if "/.godot" in root:
            continue
        for fn in files:
            if not fn.endswith((".tscn", ".tres", ".gd", ".json", ".cfg")):
                continue
            fp = os.path.join(root, fn)
            t = open(fp, encoding="utf-8").read()
            t2 = t
            for a, b in renames.items():
                t2 = t2.replace('"' + a + '"', '"' + b + '"')
            if t2 != t:
                open(fp, "w", encoding="utf-8").write(t2)
                n_files += 1
    left = []
    for root, _, files in os.walk(P):
        for fn in files:
            if fn.endswith((".tscn", ".tres", ".gd")):
                t = open(os.path.join(root, fn), encoding="utf-8").read()
                for a in renames:
                    if a in t:
                        left.append((fn, a))
    if left:
        sys.exit(f"还有没改掉的引用：{left[:5]}")
    return n_files


def apply_audio(plan):
    log = []
    renames = {}  # res:// 旧路径 -> 新路径
    for kind, src, dst, q, freq, ch, comp in plan:
        rel_src = "res://" + os.path.relpath(src, P)
        if kind == "vorbis":
            if not os.path.exists(dst) or os.path.getsize(dst) == 0:
                sys.exit(f"缺转码结果 {dst}")
            if src != dst:
                os.remove(src)
                if os.path.exists(src + ".import"):
                    os.remove(src + ".import")
                renames[rel_src] = "res://" + os.path.relpath(dst, P)
            log.append((rel_src, "Vorbis→ogg", "res://" + os.path.relpath(dst, P), os.path.getsize(dst), comp))
        elif kind == "pcm":
            imp = src + ".import"
            t = open(imp, encoding="utf-8").read()
            t = set_param(t, "compress/mode", "0")  # 0 = PCM（不压缩），原来是 2 = QOA
            open(imp, "w", encoding="utf-8").write(t)
            log.append((rel_src, "PCM，wav 导入改 compress/mode=0", rel_src, os.path.getsize(src), comp))
    n_files = rewrite_refs(renames)
    with open(os.path.join(OUT, "align-audio.tsv"), "w", encoding="utf-8") as f:
        f.write("source\t处理\tgodot_file\tbytes\tunity_compSize\n")
        for row in log:
            f.write("\t".join(map(str, row)) + "\n")
    print(f"音频：{len(log)} 个，改名 {len(renames)} 个，改了 {n_files} 个引用文件")


def apply_textures():
    tex = {r["path"]: r for r in tsv(os.path.join(UB, "textures.tsv"))}
    atlas_dir = "Assets/Sprites/RedRunner/Tiles_256/"  # Tiles Atlas.spriteatlas 的 packables 是这个文件夹，图集打成 2048x2048 RGBA32（Uncompressed）
    counts = {}
    rows = []
    for root, _, files in os.walk(os.path.join(P, "assets")):
        for fn in files:
            if not fn.endswith(".import"):
                continue
            imp = os.path.join(root, fn)
            t = open(imp, encoding="utf-8").read()
            if 'importer="texture"' not in t:
                continue
            src = imp[: -len(".import")]
            up = "Assets/" + os.path.relpath(src, os.path.join(P, "assets"))
            r = tex.get(up)
            if up == LAUNCHER_ICON:
                ufmt, mode, why = (r["format"] if r else "?"), None, "启动器图标（导出时生成 res/ 里的 PNG/WebP，Unity 的应用图标也在 res/），保持移植版的无损"
            elif up.startswith(atlas_dir):
                ufmt, mode, why = "RGBA32（Tiles Atlas 图集）", "3", "图集 Uncompressed"
            elif r is None:
                ufmt, mode, why = "（Unity 工程里没有）", None, "保持原样"
            elif r["format"] in ("RGBA32", "RGB24", "ARGB32", "RGBA4444", "RGB565", "Alpha8"):
                ufmt, mode, why = r["format"], "3", "Unity 未压缩 → VRAM Uncompressed"
            elif r["format"].startswith(("ETC", "ASTC")):
                ufmt, mode, why = r["format"], "2", "Unity GPU 压缩 → ETC2"
            else:
                ufmt, mode, why = r["format"], None, "保持原样"
            old = re.search(r"^compress/mode=(\d+)", t, re.M)
            old = old.group(1) if old else "?"
            mips = "false"
            if r is not None and not up.startswith(atlas_dir) and int(r.get("mips") or 1) > 1:
                mips = "true"
            if mode is not None:
                t = set_param(t, "compress/mode", mode)
                t = set_param(t, "mipmaps/generate", mips)
                t = set_param(t, "process/size_limit", "2048")
                open(imp, "w", encoding="utf-8").write(t)
            counts[(old, mode or old)] = counts.get((old, mode or old), 0) + 1
            rows.append(("res://" + os.path.relpath(src, P), ufmt, old, mode or old, mips, why))
    with open(os.path.join(OUT, "align-textures.tsv"), "w", encoding="utf-8") as f:
        f.write("godot_file\tunity_format\told_mode\tnew_mode\tmipmaps\t说明\n")
        for row in sorted(rows):
            f.write("\t".join(row) + "\n")
    print("贴图 compress/mode 旧→新：", {f"{a}->{b}": n for (a, b), n in sorted(counts.items())})


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "plan"
    plan = audio_plan()
    if cmd == "plan":
        with open(os.path.join(OUT, "audio-plan.tsv"), "w", encoding="utf-8") as f:
            for row in plan:
                f.write("\t".join(row) + "\n")
        print(f"音频计划 {len(plan)} 条：", {k: sum(1 for p in plan if p[0] == k) for k in set(p[0] for p in plan)})
    elif cmd == "refs":  # 从 redrunner-godot 同步脚本和场景之后：只改音频引用路径 + 重做贴图那步（不重新转码）
        print(f"改了 {rewrite_refs(all_renames())} 个引用文件")
        apply_textures()
    elif cmd == "textures":  # 只重做贴图那步（音频已转码过时用，免得把已转好的 Birds.ogg 再编一遍）
        apply_textures()
    elif cmd == "apply":
        apply_audio(plan)
        apply_textures()
    else:
        sys.exit(__doc__)
