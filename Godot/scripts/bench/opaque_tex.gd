## EXP-0078 p10：列出能当挡板的贴图，写 res://converted/opaque_textures.json（{贴图路径: "full" 或 [[x,y,w,h]…]，单位贴图像素}）。
##   full = 每个像素 alpha=255；矩形列表 = 斜坡地块（竖井两侧的斜土块）：从某个角起，每行完全不透明的像素连成一段、贴着那条边，
##   取一条 45° 斜边 x+y=c 使斜边内侧的每一点都落在完全不透明的像素里（半透明的边缘像素不算），再每 16 行切一条、取条内都在斜边内侧的矩形（阶梯，保守）。
## 兼容层的遮挡剔除（scripts/u/u.gd _occ_*）只拿这些贴图的 Sprite2D / NinePatchRect 当挡板。
## 用法：godot --headless --path <工程> --script res://scripts/bench/opaque_tex.gd（工程里那份是本文件的复制）
extends SceneTree

const BAND := 16.0

func _walk(dir: String, out: Array) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for f in d.get_files():
		if f.to_lower().ends_with(".png"):
			out.append(dir.path_join(f))
	for s in d.get_directories():
		_walk(dir.path_join(s), out)

## 左上角起的三角形：第 y 行从 x=0 起连续完全不透明的像素数 r(y)；c = min(r(y) + y)，再要求 c 至少是边长的 0.9
func _tri_tl(img: Image, fx: bool, fy: bool) -> float:
	var w := img.get_width(); var h := img.get_height()
	if w != h:
		return -1.0
	var c := INF
	for y in h:
		var yy := h - 1 - y if fy else y
		var r := 0
		while r < w and img.get_pixel(w - 1 - r if fx else r, yy).a8 == 255:
			r += 1
		c = minf(c, r + y)
	return c if c >= 0.9 * w else -1.0

func _init() -> void:
	var files := []
	_walk("res://assets", files)
	var out := {}
	var tri := 0
	for f in files:
		var img := Image.load_from_file(ProjectSettings.globalize_path(f))
		if img == null or img.is_empty():
			continue
		if img.detect_alpha() == Image.ALPHA_NONE:
			out[f] = "full"
			continue
		img.convert(Image.FORMAT_RGBA8)
		var w := float(img.get_width()); var h := float(img.get_height())
		for o in [[false, false], [true, false], [false, true], [true, true]]:
			var c := _tri_tl(img, o[0], o[1])
			if c < 0.0:
				continue
			var p := []
			var y0 := 0.0
			while y0 + BAND <= c:
				var bw := c - (y0 + BAND)
				if bw >= 1.0:
					p.append([w - bw if o[0] else 0.0, h - y0 - BAND if o[1] else y0, bw, BAND])
				y0 += BAND
			out[f] = p
			tri += 1
			print("TRI ", f, " c=", c, " bands=", p.size(), " first=", p[0])
			break
	var fa := FileAccess.open("res://converted/opaque_textures.json", FileAccess.WRITE)
	fa.store_string(JSON.stringify(out, "\t", true))
	fa.close()
	print("OPAQUE full=%d tri=%d / %d" % [out.size() - tri, tri, files.size()])
	quit()
