## EXP-0078 A15 GPU 排查（诊断用，cfg 里写了 knobs= 才开）：测量期间每 knob_secs 秒换一个开关、循环轮换，
## 每个开关切换后丢掉前 0.5 秒，按开关分别记帧间隔、主线程时间和 GPU 时间，跑完打 knob 事件。
## 开关（只用来分账，不是优化手段，除了 direct）：
##   base 什么都不改 · noclouds 藏远景云粒子（*_px 层下的 CPUParticles2D）· nobg 藏全部远景层（*_px 的 CanvasLayer）
##   noparts 藏所有粒子 · notiles 藏世界里的平铺块（NinePatchRect，不含界面）· nosprites 藏世界里的 Sprite2D · noblocks 藏远景山块（贴图在 Background/ 下的 Sprite2D）
##   noui 藏界面层 · direct / nodirect 根视口直接画到屏幕 / 不直接画（省一张中间缓冲和一次全屏拷贝；游戏默认开，见 scripts/u/u.gd update_direct）
##   nofill / fill 粒子改回整块方片 / 改画贴合轮廓的三角形（引擎补丁 CPUParticles2D.fill_polygon，见 scripts/u/u.gd _apply_fill）
##   用 + 连起来同时开几个，如 direct+nofill
extends RefCounted

var names: PackedStringArray
var secs := 6.0
var _cur := -1
var _since := 0.0
var _hidden: Array = []
var _dt := {}
var _mn := {}
var _gp := {}
var _root: Node

func _init(spec: String, knob_secs: float, root: Node) -> void:
	names = spec.split(",", false)
	secs = knob_secs
	_root = root
	for k in names:
		_dt[k] = PackedFloat32Array()
		_mn[k] = PackedFloat32Array()
		_gp[k] = PackedFloat32Array()

## 测量期间每帧调一次：t = 从第一段开始算的秒数
func frame(t: float, dt: float, main_ms: float, gpu_ms: float = -1.0) -> void:
	var idx := int(t / secs) % names.size()
	if idx != _cur:
		_revert()
		_cur = idx
		_since = t
		_apply(names[idx])
		return
	if t - _since < 0.5:
		return
	_dt[names[idx]].append(dt)
	if main_ms > 0.0:
		_mn[names[idx]].append(main_ms)
	if gpu_ms > 0.0:
		_gp[names[idx]].append(gpu_ms)

func finish() -> void:
	_revert()

func report(pct: Callable) -> Array:
	var out := []
	for k in names:
		var a: PackedFloat32Array = _dt[k]
		var s := 0.0
		for d in a:
			s += d
		out.append([k, a.size(), a.size() / (s / 1000.0) if s > 0.0 else 0.0, pct.call(a, 0.5), pct.call(a, 0.9), pct.call(_mn[k], 0.5), pct.call(_gp[k], 0.5)])
	return out

func _apply(spec: String) -> void:
	for k in spec.split("+", false):
		match k:
			"direct", "nodirect":
				U.direct_force = 1 if k == "direct" else 0
				U.update_direct()
				_hidden.append("direct")
			"fill", "nofill":
				_fill(_root, k == "fill")
				_hidden.append("fill1" if U.fill_on() else "fill0")
			"base":
				pass
			_:
				_collect(_root, k, false)

func _revert() -> void:
	for n in _hidden:
		if n is String:
			if n == "direct":
				U.direct_force = -1
				U.update_direct()
			else:
				_fill(_root, n == "fill1")
		elif is_instance_valid(n):
			n.visible = true
	_hidden.clear()

static func _fill(n: Node, on: bool) -> void:
	if n is CPUParticles2D and n.has_meta("ufill") and "fill_polygon" in n:
		n.set("fill_polygon", n.get_meta("ufill") if on else PackedVector2Array())
	for c in n.get_children():
		_fill(c, on)

func _collect(n: Node, k: String, in_px: bool) -> void:
	if n is CanvasLayer:
		in_px = n.name.ends_with("_px")
		var ui: bool = not in_px and n.get_child_count() > 0 and n.get_child(0) is Control
		if (k == "nobg" and in_px) or (k == "noui" and ui):
			if n.visible:
				n.visible = false
				_hidden.append(n)
			return
		if ui:
			return   # 其余开关不动界面
	if n is CanvasItem and n.visible:
		var hit := false
		match k:
			"noclouds": hit = in_px and n is CPUParticles2D
			"noparts": hit = n is CPUParticles2D
			"notiles": hit = not in_px and n is NinePatchRect
			"nosprites": hit = not in_px and n is Sprite2D
			"noblocks": hit = n is Sprite2D and n.texture != null and n.texture.resource_path.contains("/Background/")
		if hit:
			n.visible = false
			_hidden.append(n)
			return
	for c in n.get_children():
		_collect(c, k, in_px)
