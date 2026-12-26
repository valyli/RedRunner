#!/usr/bin/env python3
"""资源搬运：贴图 / 字体 / 声音拷进 Godot 工程，精灵 → AtlasTexture .tres，写 .import 参数（压缩、尺寸上限、过滤）。

规则：
- 贴图、字体从 Unity 工程 Assets/ 原样拷到 res://assets/<同相对路径>；声音用 audio-synth/Sounds/ 里的替身（同相对路径）。
- 一张贴图里的精灵如果正好是整张图，直接用贴图；否则生成 AtlasTexture（res://converted/sprites/<贴图名>/<精灵名>.tres）。
- Unity 导入设置里的最大尺寸（Android 覆盖优先）→ Godot `process/size_limit`；精灵矩形按缩放比例换算。
- 贴图压缩：Unity 安卓用的是压缩格式（ETC2/ASTC），Godot 这边统一 VRAM 压缩（compress/mode=2），不生成 mipmap（Unity 这些精灵也没开）。
"""
import os, shutil, hashlib
from tscn import Doc, Raw, num


class AssetDB:
    def __init__(self, pr, gd_root, synth_sounds, log):
        self.pr = pr
        self.gd = gd_root
        self.synth = synth_sounds
        self.log = log
        self.copied = {}
        self.sprite_res = {}
        self.stats = dict(textures=0, sprites_tres=0, fonts=0, sounds=0)

    # ---------- 路径 ----------
    def res_path(self, rel):
        """Unity 相对路径（Assets/...）→ res:// 路径（只换前缀）"""
        assert rel.startswith('Assets/'), rel
        return 'res://assets/' + rel[len('Assets/'):]

    def _abs(self, res):
        return os.path.join(self.gd, res[len('res://'):])

    def ensure(self, rel):
        """把一个资源拷进 Godot 工程，返回 res:// 路径"""
        if rel in self.copied:
            return self.copied[rel]
        res = self.res_path(rel)
        dst = self._abs(res)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        low = rel.lower()
        if low.startswith('assets/sounds/'):
            src = os.path.join(self.synth, rel[len('Assets/Sounds/'):])
            if not os.path.exists(src):
                self.log.warn(f'声音替身缺失：{rel}，用原文件')
                src = os.path.join(self.pr.root, rel)
            self.stats['sounds'] += 1
        else:
            src = os.path.join(self.pr.root, rel)
            if low.endswith(('.ttf', '.otf')):
                self.stats['fonts'] += 1
        if not os.path.exists(dst) or os.path.getmtime(dst) < os.path.getmtime(src):
            shutil.copy2(src, dst)
        if low.endswith('.png'):
            self._write_import(rel, dst, res)
            self.stats['textures'] += 1
        self.copied[rel] = res
        return res

    def tex_info(self, rel):
        """贴图导入后在 Godot 里的尺寸（按 Unity 最大尺寸缩小）与缩放比"""
        guid = self.pr.path2guid.get(rel)
        sps = self.pr.sprites_of(guid) if guid else {}
        any_sp = next(iter(sps.values()), None)
        w, h = (any_sp['tex_w'], any_sp['tex_h']) if any_sp else (0, 0)
        if not w:
            from unity_yaml import png_size
            w, h = png_size(os.path.join(self.pr.root, rel))
        lim = any_sp['max_size'] if any_sp else 0
        f = 1.0
        if lim and max(w, h) > lim:
            f = lim / max(w, h)
        return w, h, f, any_sp

    def _write_import(self, rel, dst, res):
        w, h, f, sp = self.tex_info(rel)
        lim = int(round(max(w, h) * f)) if f < 1 else 0
        filt = sp['filter'] if sp else 1
        params = [
            'compress/mode=2', 'compress/high_quality=false', 'compress/lossy_quality=0.7',
            'compress/normal_map=0', 'compress/channel_pack=0', 'mipmaps/generate=false',
            'mipmaps/limit=-1', 'roughness/mode=0', 'process/fix_alpha_border=true',
            'process/premult_alpha=false', 'process/normal_map_invert_y=false',
            'process/hdr_as_srgb=false', 'process/hdr_clamp_exposure=false',
            f'process/size_limit={lim}', 'detect_3d/compress_to=0',
        ]
        imp = dst + '.import'
        body = ('[remap]\n\nimporter="texture"\ntype="CompressedTexture2D"\n\n[deps]\n\n'
                f'source_file="{res}"\n\n[params]\n\n' + '\n'.join(params) + '\n')
        old = open(imp, encoding='utf-8').read() if os.path.exists(imp) else ''
        # 已经被 Godot 导入过（带 uid / path 行）且参数一样就不动，避免重复导入
        if '[params]' in old and old.split('[params]', 1)[1].strip() == '\n'.join(params).strip():
            return
        with open(imp, 'w', encoding='utf-8') as fo:
            fo.write(body)

    # ---------- 精灵 ----------
    def sprite(self, ref):
        """精灵引用 → dict(tex=res 路径(贴图或 AtlasTexture), sheet=整张贴图 res, region=(x,y,w,h) Godot 像素(左上原点),
        size=(w,h) Godot 像素, scale=显示缩放, pivot, border=(l,b,r,t) 按导入缩放, filter, wrap)；找不到返回 None"""
        rel, sp = self.pr.sprite(ref)
        if not rel or not sp:
            return None
        key = (rel, sp['name'], tuple(sp['rect']))
        if key in self.sprite_res:
            return self.sprite_res[key]
        sheet = self.ensure(rel)
        w, h, f, _ = self.tex_info(rel)
        x, y, rw, rh = sp['rect']
        # Unity 矩形以左下为原点 → Godot 左上
        gx, gy, gw, gh = x * f, (h - y - rh) * f, rw * f, rh * f
        whole = abs(x) < 0.5 and abs(y) < 0.5 and abs(rw - w) < 0.5 and abs(rh - h) < 0.5
        if whole:
            tex = sheet
        else:
            base = os.path.splitext(rel[len('Assets/'):])[0]
            tex = f'res://converted/sprites/{base}/{_safe(sp["name"])}.tres'
            d = Doc('resource', 'AtlasTexture')
            d.res_props['atlas'] = d.ext_res('Texture2D', sheet)
            d.res_props['region'] = Raw(f'Rect2({num(gx)}, {num(gy)}, {num(gw)}, {num(gh)})')
            d.res_props['filter_clip'] = True
            d.save(self._abs(tex))
            self.stats['sprites_tres'] += 1
        # 显示缩放：Unity 世界大小 = 矩形像素 / PPU；Godot 1 单位 = 100 像素
        scale = (100.0 / sp['ppu']) / f
        l, b, r, t = sp['border']
        info = dict(tex=tex, sheet=sheet, region=(gx, gy, gw, gh), size=(gw, gh), scale=scale, pivot=sp['pivot'],
                    border=(l * f, b * f, r * f, t * f), filter=sp['filter'], wrap=sp['wrap'], name=sp['name'],
                    whole=whole, ppu=sp['ppu'], f=f)
        self.sprite_res[key] = info
        return info


def _safe(s):
    for ch in '/\\:*?"<>|':
        s = s.replace(ch, '_')
    return s


def stable_hash(s):
    return hashlib.sha1(s.encode('utf-8')).hexdigest()[:10]
