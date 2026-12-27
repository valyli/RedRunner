## Unity Animator（Mecanim 状态机）在 Godot 里的替身：AnimationPlayer + 自己解释转换工具导出的控制器 JSON。
## 为什么不用 AnimationTree：Unity 的 Trigger、Any State、小数 Exit Time、按源状态长度算的过渡时间、
## 转换偏移这些 Godot 状态机没有一一对应的东西，自己解释一遍语义更贴原版（工具转出来就能用，不用手调）。
## 支持：Float / Int / Bool / Trigger 参数；Any State / 普通转换；条件 If / IfNot / Greater / Less / Equals / NotEqual；
##      Has Exit Time（< 1 时每一圈到点判一次，≥ 1 只判一次）；固定 / 相对过渡时间（用 AnimationPlayer 的混合）；
##      转换偏移；状态速度 + 速度参数；多层（每层一个 AnimationPlayer，后面的层覆盖前面的）；
##      1D 混合树（近似：取权重最大的子动画，换子动画时 0.1 秒混合——Godot AnimationPlayer 不能同时按权重混多条）；
##      动画事件（方法轨道 → send_message，像 Unity SendMessage 一样发给这个物体上所有脚本）。
class_name UAnimator
extends AnimationPlayer

## 混合树补发动画事件时（Godot 才需要）：参数绝对值 < BLEND_PARAM_EPS 当 0，子动画权重 < BLEND_EVENT_MIN_W 当 0。
## Box2D 静止的刚体速度正好是 0（休眠），Godot 站着时还有残余速度：G1 实测 basic 约 8e-7、chest 1.5e-4、mace 3.3e-4，
## 不挡的话站着也会每 0.8 秒补发一次 New Run 的脚步声（Unity 没有）。不能只靠权重挡：真在跑时也有很小的权重，
## 比如速度 4.5004 时 New Run(7) 的权重 1.6e-4，Unity 照发（G1 basic 第一步就是这样，挡了少 1 个脚步声）。
## 所以噪声只在 0 附近挡（0.01 的速度，起跑那一两帧才会落在里面）。
const BLEND_PARAM_EPS := 0.01
const BLEND_EVENT_MIN_W := 0.000001

@export_file("*.json") var controller_json := ""
## 0 = Normal（受 time_scale 影响），1 = AnimatePhysics，2 = UnscaledTime（暂停时 UI 动画照样播）
@export var update_mode := 0
@export var enabled := true:
	set(v):
		enabled = v
		if _core != null:
			_core.set_enabled(v)
@export var anim_speed := 1.0:
	set(v):
		anim_speed = v
		if _core != null:
			_core.set_anim_speed(v)

static var _cache := {}

var ctrl := {}
var params := {}
var ptypes := {}
var layers: Array = []
var _last_us := 0
var _go: Node
## EXP-0078 A15 GPU 优化：动画把自己颜色（self_modulate）透明度调到 0 的叶子节点——关着的暂停 / 结束界面的全屏半透明底，
## Godot 照样每帧画一整屏透明方块（渲染服务器只在 modulate 透明度为 0 时跳过整棵子树，self_modulate 为 0 不管）。
## 这里在动画更新后让渲染服务器跳过它们（只改 RenderingServer 的可见性，节点的 visible 不动；有子节点的不管，免得连孩子一起藏）。
## 同样处理动画缩放到 0 的界面节点（关着的帮助 / 信息窗口、暂停界面的按钮）：缩成一个点画不出像素，但 Godot 照样每个都发绘制命令；
## 缩放 0 时整棵子树都看不见，所以连孩子一起跳过（挂了 CanvasGroup 替身的不管，它自己也按透明度设可见性）。
var _fade: Array = []   # [节点, 上次设给渲染服务器的可见性, 0 = 透明度 / 1 = 缩放]

## EXP-0078 第十五轮：每帧的状态机推进（tick 以下、到事件补发）在引擎分支的 u_animator_core 模块里有一份逐行对照的 C++ 版（UAnimatorCore），
## 参数字典、控制器 JSON、屏幕外检测、透明 / 缩放裁剪表都和这里共用同一份；引擎里有这个类、u/anim_native 没关（跑测 cfg anim_native=0/1 可覆盖）时用它，
## 否则照旧走下面的 GDScript。两边规则必须一起改。
var _core = null
var _lp: Array = []   # C++ 版时第 2 层起的 AnimationPlayer（GDScript 版放在 layers[i].player）
static var _native := -1

static func _use_native() -> bool:
	if _native < 0:
		_native = 1 if ClassDB.class_exists("UAnimatorCore") and ProjectSettings.get_setting("u/anim_native", true) else 0
		var b = (Engine.get_main_loop() as SceneTree).root.get_node_or_null("Bench")
		if b != null and str(b.Cfg.get("anim_native", "")) in ["0", "1"]:
			_native = 1 if str(b.Cfg.anim_native) == "1" and ClassDB.class_exists("UAnimatorCore") else 0
	return _native == 1

func _ready() -> void:
	callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	callback_mode_method = AnimationMixer.ANIMATION_CALLBACK_MODE_METHOD_IMMEDIATE
	_go = get_node_or_null(root_node)
	if controller_json == "":
		return
	if not _cache.has(controller_json):
		var f := FileAccess.open(controller_json, FileAccess.READ)
		_cache[controller_json] = JSON.parse_string(f.get_as_text()) if f else {}
	ctrl = _cache[controller_json]
	_last_us = Time.get_ticks_usec()
	if _use_native():
		_core = ClassDB.instantiate("UAnimatorCore")
		_core.setup(self, ctrl, params, ptypes, U.anim_owing, _fade, update_mode)
		_core.set_enabled(enabled)
		_core.set_anim_speed(anim_speed)
		set_process(update_mode != 1)
		set_physics_process(update_mode == 1)
	_setup_offscreen()
	rebind()
	_collect_fade()

func _collect_fade() -> void:
	if not ProjectSettings.get_setting("u/cull_zero_alpha", true) or not ProjectSettings.get_setting("u/cull_fade", true):
		return
	var root := get_node_or_null(root_node)
	if root == null:
		return
	var seen := {}
	for ln in get_animation_library_list():
		var lib := get_animation_library(ln)
		for an in lib.get_animation_list():
			var a := lib.get_animation(an)
			for t in a.get_track_count():
				var p := a.track_get_path(t)
				var sub := str(p.get_concatenated_subnames())
				var kind := 0 if sub == "self_modulate:a" else 1 if sub in ["scale", "scale:x", "scale:y"] else -1
				if kind < 0:
					continue
				var n := root.get_node_or_null(NodePath(str(p.get_concatenated_names())))
				if not (n is CanvasItem) or seen.has(n):
					continue
				if kind == 0 and n.get_children().any(func(c): return c is CanvasItem):
					continue
				if kind == 1 and (not (n is Control) or n.get_children().any(func(c): return c.get_script() == preload("res://scripts/u/ui/canvas_group.gd"))):
					continue
				seen[n] = true
				var e := [n, n.visible, kind]
				_fade.append(e)
				n.add_to_group("u_fade")  # 跑测 pf 事件数用
				# 节点自己改 visible 时 Godot 会重设渲染服务器的可见性，下一帧按透明度再盖一次
				n.visibility_changed.connect(func(): e[1] = n.visible)

## EXP-0078 p14 CPU 优化：屏幕外的金币、水面不推进动画。
## 条件：根节点在主画布里；库里每个动画都只有值轨道、只改 Sprite2D / 界面节点的贴图、偏移、颜色、帧这类只影响画面的属性。
## 根节点下挂一个比图大一圈的屏幕可见检测（VisibleOnScreenNotifier2D，引擎渲染时顺带判断），不在屏幕上、当前动画循环播放、
## 又在上面的空闲快路径里时，只记下欠的时间；一回到屏幕（检测范围比图大一圈，图露出来之前就回来了）或要切状态时，
## 直接跳到"一直在播的话现在该到的位置"（seek 带更新，取那一刻的值），所以画面和逻辑都和一直推进一样。原版 Unity 是"一直播"（Always Animate）
const VIS_PROPS := ["texture", "offset", "modulate", "self_modulate", "frame", "frame_coords", "flip_h", "flip_v", "region_rect", "color"]
static var _vis_only := {}   # Animation → 是否只改画面
var _vis: VisibleOnScreenNotifier2D
var _vis_frame := 0
var _vis_anims := {}         # 动画名 → 可以在屏幕外不推进
var _vis_targets: Array = []  # 这些动画改的节点
## 跑测自查（cfg animcheck=1）：每帧画之前，欠着时间（没推进）的动画机，它改的图有没有落在屏幕里——有就说明这一帧画出了旧样子。
## stale = [画出旧样子的次数, 欠着时间的动画机·帧数]，bench 的 pf 事件里记 astale
static var stale := [0, 0]
static var _chk := -1

func _setup_offscreen() -> void:
	if not ProjectSettings.get_setting("u/anim_offscreen_skip", true):
		return
	var root := get_node_or_null(root_node)
	if not (root is Node2D) or not root.is_inside_tree() or root.get_canvas_layer_node() != null:
		return
	var inv: Transform2D = root.get_global_transform().affine_inverse()
	var rect := Rect2()
	var have := false
	for ln in get_animation_library_list():
		var lib := get_animation_library(ln)
		for an in lib.get_animation_list():
			var a := lib.get_animation(an)
			if not _vis_only.has(a):
				var ok := a.get_track_count() > 0
				for t in a.get_track_count():
					var sub := str(a.track_get_path(t).get_concatenated_subnames()).get_slice(":", 0)
					if a.track_get_type(t) != Animation.TYPE_VALUE or not sub in VIS_PROPS:
						ok = false
						break
				_vis_only[a] = ok
			if not _vis_only[a]:
				return
			for t in a.get_track_count():
				var n := root.get_node_or_null(NodePath(str(a.track_get_path(t).get_concatenated_names())))
				var lr: Rect2
				if n is Sprite2D:
					lr = n.get_rect()
				elif n is Control:
					lr = Rect2(Vector2.ZERO, n.size)
				else:
					return
				if not _vis_targets.has(n):
					_vis_targets.append(n)
				var r: Rect2 = (inv * n.get_global_transform() * lr).abs()
				rect = rect.merge(r) if have else r
				have = true
			_vis_anims[an] = a.loop_mode != Animation.LOOP_NONE
	if not have:
		return
	_vis = VisibleOnScreenNotifier2D.new()
	_vis.name = "AnimVis"
	_vis.rect = rect.grow(maxf(128.0, maxf(rect.size.x, rect.size.y)))
	_vis_frame = Engine.get_frames_drawn()
	root.add_child.call_deferred(_vis, false, Node.INTERNAL_MODE_BACK)   # 内部子节点：get_children / get_child_count 看不到，不影响游戏脚本按序号找子物体
	# 对象池取出（显示 + rebind）、重新显示时，检测结果还是上一次画的时候的，等画过一帧再信它
	root.visibility_changed.connect(_on_root_visibility)
	if _core != null:
		_core.set_vis(_vis, _vis_anims)
		_core.set_vis_frame(_vis_frame)
	if _chk < 0:
		var b = get_node_or_null("/root/Bench")
		_chk = 1 if b != null and str(b.Cfg.get("animcheck", "0")) == "1" else 0
	if _chk == 1:
		RenderingServer.frame_pre_draw.connect(_check_stale)

func _on_root_visibility() -> void:
	_vis_frame = Engine.get_frames_drawn()
	if _core != null:
		_core.set_vis_frame(_vis_frame)

func _check_stale() -> void:
	if not is_inside_tree():
		return
	var owed := false
	if _core != null:
		owed = _core.owed()
	for L in layers:
		if L.pend > 0.0:
			owed = true
	if not owed:
		return
	stale[1] += 1
	var vr := get_viewport().get_visible_rect()
	for n in _vis_targets:
		if is_instance_valid(n) and n.is_visible_in_tree():
			var lr: Rect2 = n.get_rect() if n is Sprite2D else Rect2(Vector2.ZERO, n.size)
			if (n.get_global_transform_with_canvas() * lr).abs().intersects(vr):
				stale[0] += 1
				return

func _offscreen() -> bool:
	return _vis != null and Engine.get_frames_drawn() > _vis_frame + 1 and _vis.is_inside_tree() and not _vis.is_on_screen()

func flush_all() -> void:
	if _core != null:
		_core.flush_all()
		return
	for L in layers:
		if L.pend > 0.0:
			_flush(L)

func _exit_tree() -> void:
	U.anim_owing.erase(self)

func _flush(L: Dictionary) -> void:
	var a: Animation = L.player.get_animation(L.an) if L.player.has_animation(L.an) else null
	if a != null and L.player.current_animation == L.an:
		L.player.seek(fposmod(L.player.current_animation_position + L.pend, a.length), true)
	L.pend = 0.0

func _cull_fade() -> void:
	for e in _fade:
		var n: CanvasItem = e[0]
		if not is_instance_valid(n):
			continue
		var want: bool = n.visible and (n.self_modulate.a >= 0.007 if e[2] == 0 else absf(n.scale.x) > 0.0001 and absf(n.scale.y) > 0.0001)
		if want != e[1]:
			e[1] = want
			RenderingServer.canvas_item_set_visible(n.get_canvas_item(), want)

## Animator.Rebind()：参数回默认、每层回默认状态从头播
func rebind() -> void:
	_vis_frame = Engine.get_frames_drawn()
	params.clear()
	ptypes.clear()
	for p in ctrl.get("params", []):
		ptypes[p.name] = int(p.type)
		params[p.name] = p.default
	if _core != null:
		_core.set_vis_frame(_vis_frame)
		for pl in _lp:
			pl.queue_free()
		_lp.clear()
		var pls: Array = [self]
		for i in range(1, ctrl.get("layers", []).size()):
			var pl := _layer_player(i)
			_lp.append(pl)
			pls.append(pl)
		_core.rebind(pls)
		return
	for L in layers:
		if L.player != self:
			L.player.queue_free()
	layers.clear()
	var i := 0
	for ld in ctrl.get("layers", []):
		var pl: AnimationPlayer = self
		if i > 0:
			pl = _layer_player(i)
		var L := {"d": ld, "player": pl, "cur": "", "t": 0.0, "len": 1.0, "blend": 0.0, "child": -1, "efix": -1.0, "an": "", "first": false, "src": {}, "sp": -1.0, "gate": null, "skip": false, "pend": 0.0}
		layers.append(L)
		if ld.get("default", "") != "":
			_enter(L, ld.default, 0.0, 0.0)
		i += 1

func _layer_player(i: int) -> AnimationPlayer:
	var pl := AnimationPlayer.new()
	pl.name = "Layer%d" % i
	pl.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	for ln in get_animation_library_list():
		pl.add_animation_library(ln, get_animation_library(ln))
	add_child(pl)
	pl.root_node = NodePath("../" + str(root_node))
	return pl

func set_float(n: String, v: float) -> void: params[n] = v
func set_integer(n: String, v: int) -> void: params[n] = v
func set_bool(n: String, v: bool) -> void: params[n] = v
func set_trigger(n: String) -> void: params[n] = true
func reset_trigger(n: String) -> void: params[n] = false
func get_bool(n: String) -> bool: return bool(params.get(n, false))
func get_float(n: String) -> float: return float(params.get(n, 0.0))

func current_state(layer := 0) -> String:
	if _core != null:
		return _core.current_state(layer)
	return layers[layer].cur if layer < layers.size() else ""

func normalized_time(layer := 0) -> float:
	if _core != null:
		return _core.normalized_time(layer)
	var L = layers[layer]
	return L.t / max(L.len, 0.0001)

func _process(delta: float) -> void:
	if _core != null:
		_core.process(delta, U.fixed_step)
		return
	if update_mode == 1:
		return
	var dt := delta
	var now := Time.get_ticks_usec()
	if update_mode == 2:
		dt = U.fixed_step if U.fixed_step > 0.0 else min((now - _last_us) / 1e6, 1.0)
	_last_us = now
	tick(dt)

func _physics_process(delta: float) -> void:
	if _core != null:
		_core.physics(delta)
		return
	if update_mode == 1:
		tick(delta)

func tick(dt: float) -> void:
	if _core != null:
		_core.tick(dt)
		return
	if not enabled or ctrl.is_empty():
		return
	for L in layers:
		_tick_layer(L, dt * anim_speed)
	_cull_fade()

func _state_speed(L: Dictionary) -> float:
	var s: Dictionary = L.d.states[L.cur]
	var sp := float(s.get("speed", 1.0))
	if s.get("speed_param", "") != "":
		sp *= float(params.get(s.speed_param, 1.0))
	if L.child >= 0:
		sp *= float(s.motion.children[L.child].get("timescale", 1.0))
	return sp

## EXP-0078 p14 CPU 优化：每帧 70 来个动画机（金币、按钮、锤子……）绝大多数时间停在一个状态里等触发参数，
## 照原样每帧要查十几次字典（速度、任意状态过渡、本状态过渡、条件、混合树、补发事件）。进状态时（_enter）先算好：
## 速度不跟参数走（L.sp）、不是混合树、所有过渡都不看退出时间且每条都要求某个触发 / 布尔参数为真（L.gate 列出这些参数）。
## 这样的状态在不混合、没有待补发事件时，只要 gate 里的参数都不为真，就一定没有过渡能触发，直接推进时间——和下面完整路径的结果一样。
func _compile(L: Dictionary) -> void:
	L.sp = -1.0
	L.gate = null
	L.skip = _vis != null and _vis_anims.get(L.an, false)
	var s: Dictionary = L.d.states[L.cur]
	if L.child >= 0 or s.get("speed_param", "") != "":
		return
	var gate: Array = []
	for tr in L.d.get("any", []) + s.get("transitions", []):
		if tr.get("has_exit", false):
			return
		var p = null
		for c in tr.conds:
			if int(c[0]) == 1:
				p = c[1]
				break
		if p == null:
			return
		if not gate.has(p):
			gate.append(p)
	L.sp = float(s.get("speed", 1.0))
	L.gate = gate

func _tick_layer(L: Dictionary, dt: float) -> void:
	if L.cur == "":
		return
	if L.gate != null and L.blend <= 0.0 and L.efix < 0.0:
		var idle := true
		for p in L.gate:
			if params.get(p, false):
				idle = false
				break
		if idle:
			var fdt: float = dt * L.sp
			L.t += fdt
			L.first = false
			if L.skip and _offscreen():
				if L.pend <= 0.0:
					U.anim_owing[self] = true
				L.pend += fdt
				return
			if L.pend > 0.0:
				_flush(L)
			L.player.advance(fdt)
			return
	if L.pend > 0.0:
		_flush(L)
	var prev: float = L.t / max(L.len, 0.0001)
	var sdt := dt * _state_speed(L)
	L.t += sdt
	var now: float = L.t / max(L.len, 0.0001)
	if L.blend > 0.0:
		L.blend -= dt
		if not L.src.is_empty():
			_src_events(L, dt)
	else:
		var tr = _pick(L, prev, now)
		if tr != null:
			_fire(L, tr)
			L.player.advance(0.0)
			return
	_update_blend_child(L)
	if L.get("efix", -1.0) >= 0.0 and sdt > 0.0:
		_fire_keys(L, L.efix, L.efix + sdt)
		L.efix = -1.0
	if L.child >= 0 and sdt > 0.0:
		_blend_extra_events(L, prev, now, bool(L.get("first", false)))
	L.first = false
	L.player.advance(sdt)

func _cond_ok(conds: Array) -> bool:
	for c in conds:
		var mode := int(c[0])
		var v = params.get(c[1], null)
		if v == null:
			return false
		var th := float(c[2])
		match mode:
			1: if not bool(v): return false
			2: if bool(v): return false
			3: if not float(v) > th: return false
			4: if not float(v) < th: return false
			6: if not int(v) == int(th): return false
			7: if not int(v) != int(th): return false
	return true

func _exit_ok(tr: Dictionary, prev: float, now: float) -> bool:
	if not tr.get("has_exit", false):
		return true
	var et := float(tr.exit_time)
	if et >= 1.0:
		return prev < et and now >= et
	# < 1：每一圈到 et 那一刻判一次
	return floor(now - et) > floor(prev - et) and now >= et

func _pick(L: Dictionary, prev: float, now: float):
	for tr in L.d.get("any", []):
		if tr.dst == L.cur and not tr.get("can_self", true):
			continue
		if _exit_ok(tr, prev, now) and _cond_ok(tr.conds):
			return tr
	var s: Dictionary = L.d.states[L.cur]
	for tr in s.get("transitions", []):
		if tr.get("has_exit", false) and tr.conds.is_empty():
			if _exit_ok(tr, prev, now):
				return tr
		elif _exit_ok(tr, prev, now) and _cond_ok(tr.conds):
			return tr
	return null

func _fire(L: Dictionary, tr: Dictionary) -> void:
	for c in tr.conds:
		if ptypes.get(c[1], 0) == 9:
			params[c[1]] = false
	var dst: String = tr.dst
	if dst == "" or tr.get("is_exit", false):
		dst = L.d.get("default", "")
	var dur := float(tr.get("duration", 0.0))
	if not tr.get("fixed", true):
		dur *= L.len
	var src := {}
	if L.child >= 0 and dur > 0.0:
		src = {"st": L.cur, "n": L.t / max(L.len, 0.0001), "out": L.an}
	_enter(L, dst, dur, float(tr.get("offset", 0.0)))
	L.src = src

func _motion_anim(L: Dictionary, s: Dictionary) -> String:
	var m = s.get("motion", null)
	if m == null:
		L.child = -1
		return ""
	if m is String:
		L.child = -1
		return m
	L.child = _blend_pick(m)
	return m.children[L.child].motion if L.child >= 0 else ""

func _blend_pick(m: Dictionary) -> int:
	var ch: Array = m.children
	if ch.is_empty():
		return -1
	var v := float(params.get(m.param, 0.0))
	var best := 0
	var bd := INF
	for i in ch.size():
		var d: float = abs(float(ch[i].threshold) - v)
		if d < bd:
			bd = d
			best = i
	return best

func _update_blend_child(L: Dictionary) -> void:
	if L.child < 0:
		return
	var m: Dictionary = L.d.states[L.cur].motion
	var c := _blend_pick(m)
	if c != L.child and c >= 0:
		var nt: float = L.t / max(L.len, 0.0001)
		L.child = c
		var an: String = m.children[c].motion
		if an != "" and L.player.has_animation(an):
			L.an = an
			L.len = L.player.get_animation(an).length
			L.player.play(an, 0.1)
			L.t = fposmod(nt, 1.0) * L.len
			L.player.seek(L.t, false)

func _enter(L: Dictionary, sname: String, blend: float, offset: float) -> void:
	if not L.d.states.has(sname):
		return
	L.cur = sname
	var an := _motion_anim(L, L.d.states[sname])
	L.len = 1.0
	L.blend = blend
	L.efix = -1.0
	L.an = an
	L.first = true
	if an != "" and L.player.has_animation(an):
		L.len = max(L.player.get_animation(an).length, 0.0001)
		L.player.play(an, blend)
		L.t = offset * L.len
		if offset > 0.0:
			L.player.seek(L.t, false)
		if blend > 0.0:
			L.efix = L.t
	else:
		L.t = offset
	_compile(L)

## 交叉淡入时补发新状态开头的动画事件。
## Godot AnimationPlayer 混合开始时新动画权重从 0 起算（1 - 旧动画剩余权重，且先算当前动画再扣旧动画），
## play 之后的 advance(0) 和下一个 advance(dt) 两次权重都是 0，方法轨道权重为 0 时跳过（animation_mixer.cpp TYPE_METHOD），
## 于是 [起点, 起点 + 第一步] 里的事件丢了；之后权重 > 0 照常发。Unity 过渡期间目标状态的事件照发（窗口 Open 动画 0.0167 秒的 Opened、
## 金币图标 Collect 0 秒的 PlayParticleSystem 都在这里）。EXP-0078 G1 用 tools/g1/animtest 实测：补发后和不混合时触发的键、帧一致，没有重复。
func _fire_keys(L: Dictionary, t0: float, t1: float) -> void:
	var a: Animation = L.player.get_animation(L.an) if L.player.has_animation(L.an) else null
	if a == null:
		return
	var root: Node = L.player.get_node_or_null(L.player.root_node)
	if root == null:
		return
	for i in a.get_track_count():
		if a.track_get_type(i) != Animation.TYPE_METHOD or not a.track_is_enabled(i):
			continue
		for k in a.track_get_key_count(i):
			var kt := a.track_get_key_time(i, k)
			if kt >= t0 - 0.00001 and kt <= t1 + 0.00001:
				var tgt := root.get_node_or_null(a.track_get_path(i))
				if tgt != null:
					tgt.callv(a.method_track_get_name(i, k), a.method_track_get_params(i, k))

## 1D 混合树的事件：Unity 把权重 > 0 的每个子动画的事件都发一遍（子动画按同一个归一化时间走）。
## 这里只放离参数最近的那个子动画（见 FEATURES #6），它的事件由 AnimationPlayer 自己发；
## 参数夹在两个相邻阈值中间时，另一个子动画的事件在这里按同一段归一化时间补发。
## 原版 Move 混合树是 Idle(0) / New Run(4.5) / New Run(7, 1.2 倍速)：速度在 4.5～7 之间时 Unity 每一步发两次
## PlayFootstepSound / EmitRunParticle（脚步声序号一次加 2、烟尘 2 个）；速度 ≥7 时只有一个子动画、发一次。
## EXP-0078 G1 basic 场景实测：往左跑 1 秒 Unity 6 个脚步声（3 步、每步一对），补发前 Godot 3 个。
## 权重 < BLEND_EVENT_MIN_W 的子动画不补发（见下面），站着时的物理残余速度不算跑。
func _blend_extra_events(L: Dictionary, n0: float, n1: float, first: bool) -> void:
	var m: Dictionary = L.d.states[L.cur].motion
	var ch: Array = m.children
	if ch.size() < 2:
		return
	var v := _ev_param(m)
	for i in ch.size() - 1:
		var a := float(ch[i].threshold)
		var b := float(ch[i + 1].threshold)
		if v > a and v < b:
			var other: int = i + 1 if L.child == i else (i if L.child == i + 1 else -1)
			if other < 0:
				return
			# 另一个子动画的权重太小就当 0（见 BLEND_PARAM_EPS / BLEND_EVENT_MIN_W）
			var w_other := (v - a) / (b - a) if other == i + 1 else (b - v) / (b - a)
			if w_other < BLEND_EVENT_MIN_W:
				return
			var an: String = ch[other].motion
			if an == "" or not L.player.has_animation(an):
				return
			var a2: Animation = L.player.get_animation(an)
			var len2: float = max(a2.length, 0.0001)
			# 归一化时间 (n0, n1]，跨过整数（循环一圈）时拆成两段、新一圈从 0 起含 0
			var c0 := floorf(n0)
			var c1 := floorf(n1)
			if c1 == c0:
				_fire_anim_keys(L, a2, (n0 - c0) * len2, (n1 - c1) * len2, first)
			else:
				_fire_anim_keys(L, a2, (n0 - c0) * len2, len2, first)
				_fire_anim_keys(L, a2, 0.0, (n1 - c1) * len2, true)
			return

## 1D 混合树各子动画的权重（Unity 的分段线性：夹在相邻两个阈值之间按距离分，两头外面全给端点）
func _blend_weights(m: Dictionary, v: float) -> Array:
	var ch: Array = m.children
	var w := []
	w.resize(ch.size())
	w.fill(0.0)
	if ch.is_empty():
		return w
	if v <= float(ch[0].threshold):
		w[0] = 1.0
		return w
	if v >= float(ch[ch.size() - 1].threshold):
		w[ch.size() - 1] = 1.0
		return w
	for i in ch.size() - 1:
		var a := float(ch[i].threshold)
		var b := float(ch[i + 1].threshold)
		if v >= a and v <= b:
			w[i] = (b - v) / (b - a)
			w[i + 1] = (v - a) / (b - a)
			break
	return w

## 补发事件用的混合参数：0 附近的物理残余速度当 0（见 BLEND_PARAM_EPS）
func _ev_param(m: Dictionary) -> float:
	var v := float(params.get(m.param, 0.0))
	return 0.0 if absf(v) < BLEND_PARAM_EPS else v

## 过渡期间旧状态的事件：Unity 过渡时旧状态还在按当前参数求值，它的子动画事件照发。
## 原版 Move→Roll 过渡 0.25 秒：按翻滚那一帧速度已经是 8，旧的 Move 混合树切到 New Run(7)，过渡里发一次脚步声和烟尘；
## Godot 这边淡出的是按下前的 Idle（站着），没有事件。这里按 Unity 的规则补发：旧混合树按当前参数算权重，
## 权重 ≥ BLEND_EVENT_MIN_W 且不是 AnimationPlayer 自己正在淡出的那个子动画，就发它在这一段归一化时间里的事件。
## EXP-0078 G1 basic 实测：翻滚两次 Unity 各有 1 个脚步声（翻滚开始后 0.23 / 0.2 秒），补发前 Godot 0 个。
func _src_events(L: Dictionary, dt: float) -> void:
	var st: Dictionary = L.d.states.get(L.src.st, {})
	var m = st.get("motion", null)
	if not (m is Dictionary):
		return
	var ch: Array = m.children
	var w := _blend_weights(m, _ev_param(m))
	var dur := 0.0
	for i in ch.size():
		var an: String = ch[i].motion
		if float(w[i]) > 0.0 and an != "" and L.player.has_animation(an):
			dur += float(w[i]) * L.player.get_animation(an).length / max(float(ch[i].get("timescale", 1.0)), 0.0001)
	if dur <= 0.0:
		return
	var sp := float(st.get("speed", 1.0))
	if st.get("speed_param", "") != "":
		sp *= float(params.get(st.speed_param, 1.0))
	var n0: float = L.src.n
	var n1: float = n0 + dt * sp / dur
	L.src.n = n1
	var skipped := false   # Move 树里两个子动画都是 New Run，只跳过淡出的那一个
	for i in ch.size():
		var an: String = ch[i].motion
		if float(w[i]) < BLEND_EVENT_MIN_W or an == "" or not L.player.has_animation(an):
			continue
		if an == L.src.out and not skipped:
			skipped = true
			continue
		var a2: Animation = L.player.get_animation(an)
		var len2: float = max(a2.length, 0.0001)
		var c0 := floorf(n0)
		var c1 := floorf(n1)
		if c1 == c0:
			_fire_anim_keys(L, a2, (n0 - c0) * len2, (n1 - c1) * len2, false)
		else:
			_fire_anim_keys(L, a2, (n0 - c0) * len2, len2, false)
			_fire_anim_keys(L, a2, 0.0, (n1 - c1) * len2, true)

## 发动画 a 在 (t0, t1] 里的方法键（incl0 = true 时含 t0）
func _fire_anim_keys(L: Dictionary, a: Animation, t0: float, t1: float, incl0: bool) -> void:
	var root: Node = L.player.get_node_or_null(L.player.root_node)
	if root == null:
		return
	for i in a.get_track_count():
		if a.track_get_type(i) != Animation.TYPE_METHOD or not a.track_is_enabled(i):
			continue
		for k in a.track_get_key_count(i):
			var kt := a.track_get_key_time(i, k)
			if (kt > t0 + 0.000001 or (incl0 and kt >= t0 - 0.000001)) and kt <= t1 + 0.000001:
				var tgt := root.get_node_or_null(a.track_get_path(i))
				if tgt != null:
					tgt.callv(a.method_track_get_name(i, k), a.method_track_get_params(i, k))

## 动画事件：照 Unity SendMessage，发给本物体（root_node）和它下面挂的所有组件脚本节点
func send_message(fn: String, arg = null) -> void:
	if _go == null:
		_go = get_node_or_null(root_node)
	if _go == null:
		return
	var targets: Array = [_go]
	for c in _go.get_children():
		if c.has_meta("ucomp"):
			targets.append(c)
	for t in targets:
		if t.has_method(fn):
			if arg == null:
				t.call(fn)
			else:
				t.call(fn, arg)
