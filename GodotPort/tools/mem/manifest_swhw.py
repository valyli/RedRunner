#!/usr/bin/env python3
"""EXP-0078 G5：给 Godot 包的 GodotApp 活动加 android:hardwareAccelerated="false"（Unity 包默认就是这样）。
Godot 画面在 SurfaceView 里自己用 GL/Vulkan 画，活动主窗口只画启动图；主窗口开硬件加速时系统给它留 3 块整屏缓冲（每块 ≈10 MB），
关掉后按软件绘制，缓冲更少。不走 gradle 导出改不了 Java/主题，这里直接改二进制清单：
模板清单的字符串池里没有 hardwareAccelerated，就把同一活动上取默认值的 excludeFromRecents=false 那一条改成它——
改资源映射表里这条字符串对应的属性 ID（框架按属性 ID 认属性，不看字符串），值写 false，再按属性 ID 重排这个元素的属性（同长度原地改）。
用法: manifest_swhw.py <in.apk> <out_unsigned.apk>"""
import struct, sys, zipfile

# 字符串池解析照抄 tools/fix_manifest.py（那份脚本导入时就会执行，不能 import）
def strings(buf, off):
    _, hsz, _ = struct.unpack_from('<HHI', buf, off)
    cnt, _, flags, sstart, _ = struct.unpack_from('<IIIII', buf, off + 8)
    utf8 = flags & 0x100
    offs = struct.unpack_from('<%dI' % cnt, buf, off + hsz)
    out = []
    for o in offs:
        p = off + sstart + o
        if utf8:
            n = buf[p]; p += 2 if n & 0x80 else 1
            n = buf[p]
            if n & 0x80: n = ((n & 0x7f) << 8) | buf[p + 1]; p += 2
            else: p += 1
            out.append(buf[p:p + n].decode('utf-8', 'replace'))
        else:
            n = struct.unpack_from('<H', buf, p)[0]; p += 2
            out.append(buf[p:p + 2 * n].decode('utf-16le', 'replace'))
    return out


HW = 0x010102d3

def patch(buf):
    buf = bytearray(buf)
    pos = 8; strs = None; resmap_off = None; resn = 0; done = 0
    while pos < len(buf):
        typ, hsz, size = struct.unpack_from('<HHI', buf, pos)
        if typ == 0x0001:
            strs = strings(buf, pos)
        elif typ == 0x0180:
            resmap_off = pos + hsz; resn = (size - hsz) // 4
        elif typ == 0x0102:
            ename = struct.unpack_from('<I', buf, pos + 16 + 4)[0]
            astart, asize, acnt, idi, cli, sti = struct.unpack_from('<HHHHHH', buf, pos + 16 + 8)
            base = pos + 16 + astart
            recs = [bytes(buf[base + i * asize: base + (i + 1) * asize]) for i in range(acnt)]
            def nm(r): return strs[struct.unpack_from('<I', r, 4)[0]]
            def rid(r):
                k = struct.unpack_from('<I', r, 4)[0]
                return struct.unpack_from('<I', buf, resmap_off + 4 * k)[0] if k < resn else 0xFFFFFFFF
            names = {nm(r): r for r in recs}
            r = names.get('name')
            if strs[ename] == 'activity' and r is not None and struct.unpack_from('<B', r, 15)[0] == 0x03 \
                    and strs[struct.unpack_from('<I', r, 16)[0]] == 'com.godot.game.GodotApp':
                assert (idi, cli, sti) == (0, 0, 0), '元素带 id/class/style 下标，重排要另算'
                assert 'excludeFromRecents' in names, '活动上没有 excludeFromRecents，没法借用'
                ex = names['excludeFromRecents']
                k = struct.unpack_from('<I', ex, 4)[0]
                assert k < resn and struct.unpack_from('<B', ex, 15)[0] == 0x12 and struct.unpack_from('<I', ex, 16)[0] == 0, '借用的属性不是默认值 false'
                assert sum(1 for i in range(len(strs)) if strs[i] == 'excludeFromRecents') == 1
                struct.pack_into('<I', buf, resmap_off + 4 * k, HW)
                recs.sort(key=rid)
                assert [rid(x) for x in recs] == sorted(rid(x) for x in recs)
                for i, x in enumerate(recs):
                    buf[base + i * asize: base + (i + 1) * asize] = x
                done += 1
        pos += size
    assert done == 1, done
    return bytes(buf)

if __name__ == '__main__':
    src, dst = sys.argv[1], sys.argv[2]
    with zipfile.ZipFile(src) as zi, zipfile.ZipFile(dst, 'w') as zo:
        for it in zi.infolist():
            if it.filename.startswith('META-INF/'):
                continue
            data = zi.read(it.filename)
            if it.filename == 'AndroidManifest.xml':
                data = patch(data); print('hardwareAccelerated=false 已写入 GodotApp')
            zo.writestr(it, data, compress_type=it.compress_type)
