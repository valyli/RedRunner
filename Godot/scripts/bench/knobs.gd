## EXP-0078 A15 GPU 排查（诊断用，cfg 里写了 knobs= 才开）：测量期间每 knob_secs 秒换一个开关、循环轮换，
## 每个开关切换后丢掉前 0.5 秒，按开关分别记帧间隔、主线程时间和 GPU 时间，跑完打 knob 事件。
## 开关（只用来分账，不是优化手段，除了 direct）：
##   base 什么都不改 · noclouds 藏远景云粒子（*_px 层下的 CPUParticles2D）· nobg 藏全部远景层（*_px 的 CanvasLayer）
##   noparts 藏所有粒子 · notiles 藏世界里的平铺块（NinePatchRect，不含界面）· nosprites 藏世界里的 Sprite2D · noblocks 藏远景山块（贴图在 Background/ 下的 Sprite2D）
##   noui 藏界面层 · direct / nodirect 根视口直接画到屏幕 / 不直接画（省一张中间缓冲和一次全屏拷贝；游戏默认开，见 scripts/u/u.gd update_direct）
##   nofill / fill 粒子改回整块方片 / 改画贴合轮廓的三角形（引擎补丁 CPUParticles2D.fill_polygon，见 scripts/u/u.gd _apply_fill）
##   unsh 远景云粒子换成无光照着色器（render_mode unshaded，Unity 旧版粒子着色器本来就不算光照）· nomint 只藏地平线三层（Mint / Mint 2 / Sky Waves）
##   p12 起游戏默认已给粒子加无光照材质（scripts/u/u.gd unlit_on），下面三个只换远景层粒子：shaded 换回默认 2D 着色器（不加材质，p11 以前的样子）·
##   lean 无光照 + 自己写 COLOR = 贴图 × 顶点色（模板里 MSDF / LCD / 裁 UV 这几支分支算出的颜色被覆盖，编译器会删掉）· leanmp 同 lean 再用 mediump（Mali 上半精度两倍吞吐）
##   leanspr / noleanspr 第十六轮：贴图类节点（Sprite2D / NinePatchRect / TextureRect）用 / 不用精简着色器（scripts/u/u.gd lean_sprites_on；游戏默认用）
##   occ / noocc 遮挡剔除开 / 关（盖满屏幕时不画远景层，见 scripts/u/u.gd _occ_update；游戏默认开）
##   用 + 连起来同时开几个，如 direct+nofill
## fshared / mmring 第十四轮引擎实验开关（只在 EXP-0078 自己编的模板里有，别的模板上什么都不做）：fshared 一帧里各画布层共用一份每帧数据、一帧只插一个 fence；
##   mmring 粒子整块上传时轮流写 3 个缓冲，不再每帧重新分配正在被 GPU 读的那个；cfg 里 gl_exp=fshared+mmring 则整局打开（bench.gd）；nofshared / nommring 反过来关掉
## 第十四轮：每个开关窗口前后读一次 /proc/self/task/*/stat，按开关分别算主线程、Mali 驱动后台线程（mali-cmar-backe）、
## 全部 mali-* 线程和整个进程的 CPU（占一个核的百分比），用来看 A15 上 Mali 那条线程的时间跟着哪样东西走。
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
var _unsh_mat: ShaderMaterial
var _mats := {}
var _cpu := {}       # 开关 → [主线程 tick, mali-cmar tick, mali-* tick, 进程 tick, 秒数]
var _snap := []      # 窗口开始时的 [tick…, 时间]
var _pid := OS.get_process_id()
const GL_EXP := {"fshared": "rendering/gl_compatibility/exp0078_frame_shared_buffers", "mmring": "rendering/gl_compatibility/exp0078_multimesh_upload_ring"}
const LEAN := "shader_type canvas_item;\nrender_mode unshaded;\nvarying %s vec4 vc;\nvoid vertex() { vc = COLOR; }\nvoid fragment() { %s vec4 t = texture(TEXTURE, UV); COLOR = t * vc; }\n"

func _init(spec: String, knob_secs: float, root: Node) -> void:
	names = spec.split(",", false)
	secs = knob_secs
	_root = root
	for k in names:
		_dt[k] = PackedFloat32Array()
		_mn[k] = PackedFloat32Array()
		_gp[k] = PackedFloat32Array()
		_cpu[k] = [0, 0, 0, 0, 0.0]

## 测量期间每帧调一次：t = 从第一段开始算的秒数
func frame(t: float, dt: float, main_ms: float, gpu_ms: float = -1.0) -> void:
	var idx := int(t / secs) % names.size()
	if idx != _cur:
		_cpu_close()
		_revert()
		_cur = idx
		_since = t
		_apply(names[idx])
		return
	if t - _since < 0.5:
		return
	if _snap.is_empty():
		_snap = _ticks()
	_dt[names[idx]].append(dt)
	if main_ms > 0.0:
		_mn[names[idx]].append(main_ms)
	if gpu_ms > 0.0:
		_gp[names[idx]].append(gpu_ms)

func finish() -> void:
	_cpu_close()
	_revert()

func _cpu_close() -> void:
	if _snap.is_empty() or _cur < 0:
		return
	var now := _ticks()
	var acc: Array = _cpu[names[_cur]]
	for i in 4:
		acc[i] += now[i] - _snap[i]
	acc[4] += (now[4] - _snap[4]) / 1e6
	_snap = []

## 读本进程所有线程的 utime + stime（单位 1/100 秒）：[主线程, mali-cmar*, mali-*, 全部, 当前微秒]
func _ticks() -> Array:
	var r := [0, 0, 0, 0, Time.get_ticks_usec()]
	for tid in DirAccess.get_directories_at("/proc/self/task"):
		var f := FileAccess.open("/proc/self/task/%s/stat" % tid, FileAccess.READ)
		if f == null:
			continue
		var line := f.get_line()
		var a := line.find("(")
		var b := line.rfind(")")
		if a < 0 or b < 0:
			continue
		var comm := line.substr(a + 1, b - a - 1)
		var fs := line.substr(b + 2).split(" ")
		if fs.size() < 13:
			continue
		var tk := int(fs[11]) + int(fs[12])
		r[3] += tk
		if comm.begins_with("GLThread") or int(tid) == _pid:
			r[0] += tk
		if comm.begins_with("mali-"):
			r[2] += tk
			if comm.begins_with("mali-cmar"):
				r[1] += tk
	return r

## 每个开关的 [主线程 %, mali-cmar %, mali-* %, 进程 %]（占一个核）
func cpu_report(k: String) -> Array:
	var c: Array = _cpu[k]
	if c[4] <= 0.0:
		return [-1, -1, -1, -1]
	return [c[0] / c[4], c[1] / c[4], c[2] / c[4], c[3] / c[4]]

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
			"occ", "noocc":
				U.occ_force = 1 if k == "occ" else 0
				_hidden.append("occ")
			"fill", "nofill":
				_fill(_root, k == "fill")
				_hidden.append("fill1" if U.fill_on() else "fill0")
			"unsh":
				if _unsh_mat == null:
					var sh := Shader.new()
					sh.code = "shader_type canvas_item;\nrender_mode unshaded;\n"
					_unsh_mat = ShaderMaterial.new()
					_unsh_mat.shader = sh
				_unsh(_root, false, _unsh_mat)
			"shaded":
				_unsh(_root, false, null)
			"lean", "leanmp":
				if not _mats.has(k):
					var p := "highp" if k == "lean" else "mediump"
					var sh := Shader.new()
					sh.code = LEAN % [p, p]
					_mats[k] = ShaderMaterial.new()
					_mats[k].shader = sh
				_unsh(_root, false, _mats[k])
			"leanspr", "noleanspr":
				U.lean_sprites_force = 1 if k == "leanspr" else 0
				U.lean_sprites_apply()
				_hidden.append("leanspr")
			"fshared", "mmring", "nofshared", "nommring":
				# 第十六轮加 nofshared / nommring：关掉（工程默认已打开），查直接画到屏幕变快是不是这个开关带来的
				var on := not k.begins_with("no")
				var key: String = GL_EXP[k.trim_prefix("no")]
				if ProjectSettings.has_setting(key):
					_hidden.append("ps|%s|%d" % [key, 1 if ProjectSettings.get_setting(key) else 0])
					ProjectSettings.set_setting(key, on)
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
			elif n == "occ":
				U.occ_force = -1
			elif n == "leanspr":
				U.lean_sprites_force = -1
				U.lean_sprites_apply()
			elif n.begins_with("ps|"):
				var f: PackedStringArray = (n as String).split("|")
				ProjectSettings.set_setting(f[1], f[2] == "1")
			else:
				_fill(_root, n == "fill1")
		elif n is Array:
			if is_instance_valid(n[0]):
				n[0].material = n[1]
		elif is_instance_valid(n):
			n.visible = true
	_hidden.clear()

static func _fill(n: Node, on: bool) -> void:
	if n is CPUParticles2D and n.has_meta("ufill") and "fill_polygon" in n:
		n.set("fill_polygon", n.get_meta("ufill") if on else PackedVector2Array())
	for c in n.get_children():
		_fill(c, on)

func _unsh(n: Node, in_px: bool, mat: Material) -> void:
	if n is CanvasLayer:
		in_px = n.name.ends_with("_px")
	if in_px and n is CPUParticles2D:
		_hidden.append([n, n.material])
		n.material = mat
	for c in n.get_children():
		_unsh(c, in_px, mat)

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
			"nomint": hit = in_px and n is CPUParticles2D and (str(n.get_parent().name).begins_with("Mint") or str(n.get_parent().name).begins_with("Sky Waves") or str(n.name).begins_with("Mint") or str(n.name).begins_with("Sky Waves"))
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
