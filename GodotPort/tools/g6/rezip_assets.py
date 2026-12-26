#!/usr/bin/env python3
"""EXP-0078 阶段 8：导出后把 APK 里 assets/ 下被 Godot 存成 Stored 的资源改成 Deflate（不改 Godot 源码的做法）。
Godot 4.8 非 gradle 导出时由 platform/android/export/export_plugin.cpp 的 _should_compress_asset 决定：
.ctex/.scn/.webp/.cfb 和一串媒体扩展名、以及 RSCC 开头的资源一律 Stored，其余 Deflate，没有导出选项能改。
Unity 包的口径：除音频的 sharedassets0.resource 是 Stored 外，其他数据都 Deflate。这里照这个口径：
  - assets/ 下 Stored 的条目，除音频（.oggvorbisstr .sample .mp3str .ogg .wav .mp3）外，用 zlib 9 级 Deflate；
    压完不到原大小 95% 的才改（压不动的保持 Stored，和 aapt 的做法一样）
  - 其他条目（lib/*.so、classes.dex、resources.arsc、AndroidManifest.xml、已经 Deflate 的 assets）原样拷字节，不重新压
用法：rezip_assets.py <输入 apk（未签名）> <输出 apk（未签名，之后要 zipalign + apksigner）>
"""
import struct, sys, zipfile, zlib

AUDIO = (".oggvorbisstr", ".sample", ".mp3str", ".ogg", ".wav", ".mp3")


def main(src, dst):
    zin = zipfile.ZipFile(src)
    raw = open(src, "rb")
    out = open(dst, "wb")
    central = []
    changed = kept = 0
    saved = 0
    for zi in zin.infolist():
        raw.seek(zi.header_offset)
        h = raw.read(30)
        sig, ver, flag, meth, mtime, mdate, crc, csz, usz, nlen, xlen = struct.unpack("<IHHHHHIIIHH", h)
        assert sig == 0x04034B50, zi.filename
        raw.seek(zi.header_offset + 30 + nlen + xlen)
        data = raw.read(zi.compress_size)
        meth = zi.compress_type
        crc, csz, usz = zi.CRC, zi.compress_size, zi.file_size
        if zi.filename.startswith("assets/") and meth == zipfile.ZIP_STORED and usz > 0 and not zi.filename.lower().endswith(AUDIO):
            c = zlib.compressobj(9, zlib.DEFLATED, -15)
            d = c.compress(data) + c.flush()
            if len(d) < 0.95 * usz:
                saved += usz - len(d)
                data, meth, csz = d, zipfile.ZIP_DEFLATED, len(d)
                changed += 1
            else:
                kept += 1
        name = zi.filename.encode("utf-8")
        flag = zi.flag_bits & ~0x08  # 不用数据描述符，大小直接写进本地头
        if any(ord(ch) > 127 for ch in zi.filename):
            flag |= 0x800
        off = out.tell()
        dt = zi.date_time
        dosdate = ((dt[0] - 1980) << 9) | (dt[1] << 5) | dt[2]
        dostime = (dt[3] << 11) | (dt[4] << 5) | (dt[5] // 2)
        ver_need = 20 if meth == zipfile.ZIP_DEFLATED else 10
        out.write(struct.pack("<IHHHHHIIIHH", 0x04034B50, ver_need, flag, meth, dostime, dosdate, crc, csz, usz, len(name), 0))
        out.write(name)
        out.write(data)
        central.append(struct.pack("<IHHHHHHIIIHHHHHII", 0x02014B50, 20, ver_need, flag, meth, dostime, dosdate, crc, csz, usz,
                                   len(name), 0, 0, 0, 0, zi.external_attr, off) + name)
    cd_off = out.tell()
    for c in central:
        out.write(c)
    cd_size = out.tell() - cd_off
    out.write(struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, len(central), len(central), cd_size, cd_off, 0))
    out.close()
    # 自检：每个条目都能解出来、CRC 对
    bad = zipfile.ZipFile(dst).testzip()
    if bad:
        sys.exit(f"自检失败：{bad}")
    print(f"assets 里 Stored→Deflate {changed} 个、压不动保持 Stored {kept} 个，省 {saved} 字节")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
