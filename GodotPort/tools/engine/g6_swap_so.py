#!/usr/bin/env python3
"""EXP-0078 G6 补算：把包体对齐版（build/redrunner-godot-g6.apk）里的引擎 .so 换成按游戏裁剪的那份，其余条目原样（压缩方式不变），只用来量包体。
用法：python3 tools/engine/g6_swap_so.py <g6.apk> <裁剪版 apk（取它的 libgodot_android.so）> <输出未签名.apk>；之后 zipalign + apksigner
"""
import sys, zipfile
src, donor, out = sys.argv[1:4]
SO = 'lib/arm64-v8a/libgodot_android.so'
new_so = zipfile.ZipFile(donor).read(SO)
with zipfile.ZipFile(src) as zi, zipfile.ZipFile(out, 'w') as zo:
    for it in zi.infolist():
        if it.filename.startswith('META-INF/'):
            continue  # 旧签名不要
        data = new_so if it.filename == SO else zi.read(it.filename)
        ni = zipfile.ZipInfo(it.filename, it.date_time); ni.compress_type = it.compress_type; ni.external_attr = it.external_attr
        zo.writestr(ni, data)
