## G1 功能对照的场景测试（EXP-0078 阶段 9）。配置 g1=1 时由 Bench 挂上；和 bench=1 互斥，Bench.On 保持 false，
## 游戏规则不变（敌人照常杀人、掉水照常死、存档照常写）。g1_scene=<名> 选场景，每个场景单独起一次进程。
## Unity 版是 redrunner-unity-bench/Assets/Scripts/Bench/BenchG1.cs：两边的场景步骤、日志字段一一对应，
## 比对脚本是 tools/g1/g1_diff.py。
## 输出：<out>/g1.log（一行一个 JSON，数字保留 3 位小数，键的顺序和 Unity 一样），截图 <out>/g1_<场景>_<名>.png，
## 同时 print("G1|" + json)。
## 场景：basic（翻滚、脚步 / 起跳 / 落地声、相机震动）、spike / saw / water / mace / chest（把一个地形块放到 x=1000 再把角色
## 放到目标正上方）、ui（弹窗、分享、声音开关、Esc / 返回键）、exit（退出 + 存档）、exit_check（读上一局的存档）。
extends Node

const X0 := 1000.0
const Y0 := 20.0
const LAYER_GROUND := 9
const START := 1     # UIScreen.UIScreenInfo
const END := 2
const PAUSE := 3
const INGAME := 4

var scene := "basic"
var out := ""
var _f: FileAccess
var _t0 := 0.0
var _phase := ""
var _scr := {}
var _win := {}
var _windows: Array = []
var _dead := false
var _ch: Node = null
var _quitting := false
var _f0 := 0

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	scene = str(Bench.Cfg.get("g1_scene", "basic"))
	out = Bench.OutDir
	DirAccess.make_dir_recursive_absolute(out)
	_f = FileAccess.open(out + "g1.log", FileAccess.WRITE)
	# 用 --fixed-fps 60 启动时（tools/g1/godot_g1.sh 默认这样跑）每帧固定 1/60 秒游戏时间，和画面渲染快慢无关；
	# 本机 llvmpipe 软渲染只有几帧每秒，不固定的话物理一帧补跑很多步、计时全乱。Unity 侧对应 Time.captureFramerate = 60。
	# --fixed-fps 被引擎吃掉、脚本读不到，所以同一个数再写进配置 g1_fps（godot_g1.sh 两处一起给）
	var ff := str(Bench.Cfg.get("g1_fps", "0")).to_float()
	if ff > 0.0:
		U.fixed_step = 1.0 / ff
	_t0 = U.realtime()
	_f0 = Engine.get_process_frames()
	Engine.max_fps = 60
	L(JL.new().s("ev", "boot").s("engine", "godot").s("scene", scene).s("ver", Engine.get_version_info().string)
		.n("fixed_step", U.fixed_step))
	_run()

func _exit_tree() -> void:
	# 进程退出时（ExitGame → get_tree().quit()）场景树析构，这里最后记一笔；Unity 版是 Application.quitting
	L(JL.new().s("ev", "quitting"))
	if _f:
		_f.close()
		_f = null

# ---------------- 钩子（Bench 转过来） ----------------

func on_sound(audio: Node, clip: AudioStream) -> void:
	var src := "?"
	if audio != null and audio.get_parent() != null:
		src = str(audio.get_parent().name)
	var j := JL.new().s("ev", "sound").s("src", src).s("clip", _clip(clip))
	# 只在 Godot 记（Unity 那边已跑完）：脚步声发出时动画的 Speed 参数、状态、角色水平速度，用来查站着时多出来的脚步声
	if _clip(clip).begins_with("Footstep") and _ch != null and is_instance_valid(_ch):
		j.s("anim_speed", str(_ch.m_Animator.get_float("Speed"))).s("state", _ch.m_Animator.current_state(0)).s("vx", str(U.vel(_ch.m_Rigidbody2D).x))
	L(j)

func on_kill(enemy: Object) -> void:
	var nm := "?"
	if enemy != null and enemy.get_script() != null:
		nm = enemy.get_script().get_global_name()
	var p := U.pos(enemy.go) if enemy is Node and enemy.go is Node2D else Vector2.ZERO
	L(JL.new().s("ev", "kill").s("by", nm).n("ex", p.x - X0).n("ey", p.y - Y0))

func on_share(url: String) -> void:
	L(JL.new().s("ev", "share").s("url", url))

# ---------------- 每帧：界面 / 弹窗 / 死亡状态变化 ----------------

func _process(_d: float) -> void:
	if UIManager.Singleton == null:
		return
	for s in UIManager.Singleton.m_Screens:
		if s == null:
			continue
		var k: String = UIScreen.UIScreenInfo.find_key(s.ScreenInfo)
		if bool(_scr.get(k, false)) != bool(s.IsOpen):
			_scr[k] = s.IsOpen
			L(JL.new().s("ev", "screen").s("name", k).b("open", s.IsOpen))
	if _windows.is_empty():
		for w in get_tree().current_scene.find_children("UIWindow", "", true, false):
			_windows.append(w)
	for w in _windows:
		var nm := str(w.go.name)
		if bool(_win.get(nm, false)) != bool(w.m_Open):
			_win[nm] = w.m_Open
			L(JL.new().s("ev", "window").s("name", nm).b("open", w.m_Open))
	if _ch != null and is_instance_valid(_ch) and _ch.IsDead.value != _dead:
		_dead = _ch.IsDead.value
		var p := U.pos(_ch.go)
		L(JL.new().s("ev", "dead").b("v", _dead).n("x", p.x - X0).n("y", p.y - Y0).n("scale_y", U.local_scale(_ch.go).y))

# ---------------- 工具 ----------------

func L(d: JL) -> void:
	d.n("t", _now())
	if _phase != "":
		d.s("phase", _phase)
	var s := d.text()
	print("G1|" + s)
	if _f != null:
		_f.store_line(s)
		_f.flush()

func _clip(c: AudioStream) -> String:
	if c == null:
		return "null"
	return c.resource_path.get_file().get_basename()

func _names(a: Array) -> String:
	var r: PackedStringArray = PackedStringArray()
	for c in a:
		r.append(_clip(c))
	return ",".join(r)

func _wait(sec: float) -> void:
	await get_tree().create_timer(sec, true, false, true).timeout

func _frame() -> void:
	await get_tree().process_frame

## 游戏时钟：固定步长时 = 帧数 × 1/60（不受暂停影响），否则 = 真实时间
func _now() -> float:
	if U.fixed_step > 0.0:
		return (Engine.get_process_frames() - _f0) * U.fixed_step
	return U.realtime() - _t0

## 真实时间（只用来记 WaitForSecondsRealtime 一类按真实时间走的等待，Unity 侧 captureFramerate 不管它）
func _rt() -> float:
	return U.realtime() - _t0

func _screen(info: int) -> Node:
	return UIManager.Singleton.GetUIScreen(info) if UIManager.Singleton != null else null

func _open(info: int) -> bool:
	var s := _screen(info)
	return s != null and s.IsOpen

## 等某个界面打开（真实时间），超时返回 false
func _wait_open(info: int, limit: float) -> bool:
	var t := 0.0
	while not _open(info):
		await _wait(0.05)
		t += 0.05
		if t > limit:
			return false
	return true

func _shot(name: String) -> void:
	# 直接画到屏幕时读不到画面（get_image 返回空，发布模板对空 Image 调方法会段错误），先临时切回再拍（同 bench.gd _shot）
	var was_direct: bool = U.direct
	U.direct_hold += 1
	U.update_direct()
	if was_direct:
		await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	U.direct_hold -= 1
	U.update_direct()
	if img == null or img.is_empty():
		L(JL.new().s("ev", "error").s("msg", "shot empty " + name))
		return
	var fn := "g1_%s_%s.png" % [scene, name]
	img.save_png(out + fn)
	L(JL.new().s("ev", "shot").s("file", fn).i("w", img.get_width()).i("h", img.get_height()))

## 按场景里的物体名找按钮组件（under = 路径里要有的祖先名）
func _btn(go_name: String, under: String) -> Node:
	for n in get_tree().current_scene.find_children(go_name, "", true, false):
		if under in str(n.get_path()):
			var b := U.comp(n, UIButton)
			if b != null:
				return b
	return null

## 点按钮：和 Unity 版的 ExecuteEvents（按下 → 抬起 → 点击）一样，按下时放点击音效（声音按钮在按下时切换），点击时跑回调
func _click(go_name: String, under: String) -> bool:
	var b := _btn(go_name, under)
	var ok: bool = b != null and b.IsActive() and b.IsInteractable()
	L(JL.new().s("ev", "click").s("name", go_name).b("ok", ok))
	if ok:
		b.OnPointerDown(null)
		b.invoke_click()
	return ok

func _key(k: Key, down: bool) -> void:
	var e := InputEventKey.new()
	e.keycode = k
	e.physical_keycode = k
	e.pressed = down
	Input.parse_input_event(e)

func _tap(k: Key) -> void:
	_key(k, true)
	await _wait(0.1)
	_key(k, false)

func _hold(k: Key, sec: float) -> void:
	_key(k, true)
	await _wait(sec)
	_key(k, false)

func _quit() -> void:
	if _quitting:
		return
	_quitting = true
	L(JL.new().s("ev", "end"))
	await _wait(0.5)
	get_tree().quit()

func _find_script(n: Node, file: String) -> Node:
	var s = n.get_script()
	if s != null and str(s.resource_path).ends_with(file):
		return n
	for c in n.get_children():
		var r := _find_script(c, file)
		if r != null:
			return r
	return null

static func _hex(c: Color) -> String:
	return "%02x%02x%02x" % [roundi(c.r * 255.0), roundi(c.g * 255.0), roundi(c.b * 255.0)]

# ---------------- 共同开头：加载界面随机图、背景音乐、音效表、等开始界面 ----------------

func _prelude() -> bool:
	await _wait(0.3)
	var r := _find_script(get_tree().current_scene, "UIImageRandom.gd")
	if r != null:
		var items: PackedStringArray = PackedStringArray()
		var idx := -1
		var tex: Texture2D = r.m_PatternImage.texture
		var col: Color = r.m_ColorImage.self_modulate
		for i in r.m_RandomItems.size():
			var it: Dictionary = r.m_RandomItems[i]
			var c: Color = it.get("color", Color.WHITE)
			var sp: Texture2D = it.get("sprite")
			items.append("%s:%s:%s" % [sp.resource_path.get_file().get_basename() if sp else "null", _hex(c), JL.num(c.a)])
			if idx < 0 and sp == tex and _hex(c) == _hex(col) and is_equal_approx(r.m_PatternImage.self_modulate.a, c.a):
				idx = i
		L(JL.new().s("ev", "rand_image").i("n", r.m_RandomItems.size()).i("index", idx)
			.s("sprite", tex.resource_path.get_file().get_basename() if tex else "null").s("color", _hex(col))
			.n("pattern_a", r.m_PatternImage.self_modulate.a).s("items", ";".join(items)))
	await _wait(0.7)
	var am: AudioManager = AudioManager.Singleton
	var ms: Node = am.m_MusicAudioSource
	L(JL.new().s("ev", "music").s("clip", _clip(am.m_MusicClip)).b("loop", ms.loop).b("playing", ms.is_playing_u())
		.n("volume", ms.volume))
	L(JL.new().s("ev", "audio_sets").s("footstep", _names(am.m_FootstepSounds)).s("grounded", _names(am.m_GroundedSounds))
		.s("jump", _clip(am.m_JumpSound)).s("coin", _clip(am.m_CoinSound)).s("chest", _clip(am.m_ChestSound))
		.s("water", _clip(am.m_WaterSplashSound)).s("spike", _clip(am.m_SpikeSound)).s("mace", _clip(am.m_MaceSlamSound))
		.s("click", _clip(am.m_ButtonClickSound)).s("music", _clip(am.m_MusicClip)))
	if not await _wait_open(START, 30.0):
		L(JL.new().s("ev", "error").s("msg", "start screen not open"))
		return false
	await _wait(1.0)
	_ch = Bench._find_char(get_tree().current_scene)
	var p := U.pos(_ch.go)
	L(JL.new().s("ev", "ready").n("x", p.x).n("y", p.y))
	return true

func _play() -> void:
	_click("Play Button", "Start Screen")
	await _wait_open(INGAME, 3.0)
	await _wait(1.0)

func _run() -> void:
	if not await _prelude():
		_quit()
		return
	match scene:
		"basic": await _basic()
		"spike": await _enemy("Middle", "Spike")
		"saw": await _enemy("Middle_4", "Saw")
		"water": await _enemy("Middle_13", "Water")
		"mace": await _mace()
		"chest": await _chest()
		"ui": await _ui()
		"exit": await _exit()
		"exit_check": await _exit_check()
		_: L(JL.new().s("ev", "error").s("msg", "unknown scene " + scene))
	_quit()

# ---------------- basic：脚步 / 翻滚 / 起跳 / 落地 / 相机震动 ----------------

func _basic() -> void:
	await _play()
	# 往左跑 1 秒（出生点 x≈7.2，左边是块的起点 0，右边第一个坑在 x≈18）：听脚步声
	_phase = "run_left"
	await _hold(KEY_LEFT, 1.0)
	await _wait(0.8)
	# 轻点一下右键转回朝右
	_phase = "face_right"
	await _hold(KEY_RIGHT, 0.1)
	await _wait(0.6)
	# 翻滚：0 秒按（应翻）、0.5 秒按（冷却 0.8 秒内，应不翻）、1.0 秒按（应翻）
	_phase = "roll"
	var p0 := U.pos(_ch.go)
	L(JL.new().s("ev", "roll_begin").n("x", p0.x).n("scale_x", U.local_scale(_ch.go).x))
	var t0 := _now()
	var presses := [0.0, 0.5, 1.0]
	var pi := 0
	var was := false
	var starts: PackedStringArray = PackedStringArray()
	var durs: PackedStringArray = PackedStringArray()
	var st := 0.0
	var vmax := 0.0
	var anim_roll := false
	var down_at := -1.0
	while _now() - t0 < 1.9:
		var tt := _now() - t0
		if pi < presses.size() and tt >= presses[pi]:
			_key(KEY_S, true)
			down_at = tt
			L(JL.new().s("ev", "roll_press").i("i", pi).n("at", tt))
			pi += 1
		if down_at >= 0.0 and tt - down_at >= 0.1:
			_key(KEY_S, false)
			down_at = -1.0
		await _frame()
		var r: bool = _ch.IsRolling
		var v := U.vel(_ch.m_Rigidbody2D)
		if r:
			vmax = maxf(vmax, absf(v.x))
			if _ch.m_Animator.current_state(0) in ["Roll", "Roll in Jump"]:
				anim_roll = true
		if r and not was:
			st = _now() - t0
			starts.append(JL.num(st))
		if was and not r:
			durs.append(JL.num(_now() - t0 - st))
		was = r
	_key(KEY_S, false)
	var p1 := U.pos(_ch.go)
	L(JL.new().s("ev", "roll").s("starts", ",".join(starts)).s("durs", ",".join(durs)).n("vx_max", vmax)
		.b("anim_roll", anim_roll).n("dx", p1.x - p0.x))
	await _wait(0.5)
	# 原地起跳：起跳声 + 落地声（落地声从 2 个里随机挑）
	_phase = "jump"
	var y0 := U.pos(_ch.go).y
	var ymax := y0
	_key(KEY_SPACE, true)
	var tj := _now()
	var released := false
	while _now() - tj < 2.2:   # 起跳到落地约 1.6 秒，留够落地声
		await _frame()
		if not released and _now() - tj >= 0.1:
			_key(KEY_SPACE, false)
			released = true
		ymax = maxf(ymax, U.pos(_ch.go).y)
	L(JL.new().s("ev", "jump").n("height", ymax - y0).b("grounded", _ch.m_GroundCheck.IsGrounded))
	# 相机震动：原版场景里没有挂 CameraControl、也没人调 Shake，这里运行时挂一个，调 Shake(3, 30, 300) 看抖动过程
	_phase = "shake"
	await _shake()
	_phase = ""

func _shake() -> void:
	var main := Node2D.new()
	main.name = "G1 Camera Axis"
	var sh := Node2D.new()
	sh.name = "Shake Axis"
	main.add_child(sh)
	U.set_lpos(sh, Vector2(0.5, 0.25))
	var cc := CameraControl.new()
	cc.name = "CameraControl"
	cc.set_meta("ucomp", true)
	cc.MainAxis = main
	cc.ShakeAxis = sh
	main.add_child(cc)
	get_tree().current_scene.add_child(main)
	await _frame()
	await _frame()
	await _frame()
	var base := U.lpos(sh)
	L(JL.new().s("ev", "shake_ready").b("enabled", cc.enabled).n("base_x", base.x).n("base_y", base.y))
	var t0 := _now()
	cc.Shake(3.0, 30, 300.0)
	var maxoff := 0.0
	var frames := 0
	var moved := 0
	var last := base
	while cc.IsShaking and _now() - t0 < 5.0:
		await _frame()
		frames += 1
		var lp := U.lpos(sh)
		var off := lp - base
		maxoff = maxf(maxoff, maxf(absf(off.x), absf(off.y)))
		if lp.distance_to(last) > 1e-4:
			moved += 1
		last = lp
	var end := U.lpos(sh)
	L(JL.new().s("ev", "shake").n("secs", _now() - t0).i("frames", frames).i("moved_frames", moved).n("max_off", maxoff)
		.n("end_dx", end.x - base.x).n("end_dy", end.y - base.y).b("shaking", cc.IsShaking).b("enabled", cc.enabled)
		.i("count_left", cc._shakeCount))
	main.queue_free()

# ---------------- 地形块场景 ----------------

func _block(bname: String) -> Node:
	var tg = TerrainGenerator.Singleton
	tg.enabled = false   # 不再生成 / 销毁地形块（原有的块留在 x<200 附近，离测试块很远）
	for ps in tg.Settings.MiddleBlocks + tg.Settings.StartBlocks:
		if ps.resource_path.get_file().get_basename() == bname:
			var n: Node = U.instantiate(ps, Vector2(X0, Y0))
			L(JL.new().s("ev", "block").s("name", bname).n("x", X0).n("y", Y0))
			return n
	L(JL.new().s("ev", "error").s("msg", "no block " + bname))
	return null

## 块里某类组件，按 (x, y) 排序取第一个
func _targets(root: Node, cls) -> Array:
	var a: Array = U.comps_in_children(root, cls, [])
	a.sort_custom(func(p, q):
		var pp := U.pos(p.go)
		var qq := U.pos(q.go)
		return pp.x < qq.x or (pp.x == qq.x and pp.y < qq.y))
	return a

## 从目标上方往下打射线（triggers = 是否算触发器；尖刺 / 锯片上方有一排金币触发器，要不算触发器才打得到）：先在目标正中 x 打一条，第一下打到的就是目标就用它；
## 否则在目标位置 ±4 内每 0.125 找"第一下打到的就是目标"的 x，取中间那个；返回 [x, 打到的 y] 或 []
func _aim(target_go: Node, triggers := true) -> Array:
	var c := U.pos(target_go)
	var h0 := U.raycast(Vector2(c.x, c.y + 15.0), Vector2(0, -1), 30.0, 0xFFFFFFFF, triggers)
	if not h0.is_empty() and (h0.go == target_go or target_go.is_ancestor_of(h0.go)):
		return [c.x, h0.point.y]
	var xs: Array = []
	var x := c.x - 4.0
	while x <= c.x + 4.0 + 1e-6:
		var h := U.raycast(Vector2(x, c.y + 15.0), Vector2(0, -1), 30.0, 0xFFFFFFFF, triggers)
		if not h.is_empty() and (h.go == target_go or target_go.is_ancestor_of(h.go)):
			xs.append([x, h.point.y])
		x += 0.125
	if xs.is_empty():
		return []
	return xs[xs.size() / 2]

## 调试：角色位置 / 速度 / 正在碰的物体
func _track() -> void:
	var p := U.pos(_ch.go)
	var v := U.vel(_ch.m_Rigidbody2D)
	var rb = _ch.m_Rigidbody2D
	var names: PackedStringArray = PackedStringArray()
	if rb is RigidBody2D:
		for b in rb.get_colliding_bodies():
			names.append(str(b.name))
	L(JL.new().s("ev", "track").n("x", p.x - X0).n("y", p.y - Y0).n("vx", v.x).n("vy", v.y).s("touch", ",".join(names))
		.s("rb", str(rb.name) if rb else "null").b("monitor", rb.contact_monitor if rb is RigidBody2D else false))

func _place(p: Vector2) -> void:
	U.set_pos(_ch.go, p)
	U.set_vel(_ch.m_Rigidbody2D, Vector2.ZERO)
	_snap_cam()

## 相机跟随每帧只走 1 个单位（原版没乘 deltaTime），角色瞬移到 x≈1000 后要十几秒才跟上；这里当场把 Follow 调到不再变（两边一样）
func _snap_cam() -> void:
	var cc = CameraController.Singleton
	if cc == null:
		return
	var n := 0
	var last := U.pos(cc.go)
	while n < 5000:
		cc.Follow()
		n += 1
		var p := U.pos(cc.go)
		if p == last:
			break
		last = p
	L(JL.new().s("ev", "cam_snap").i("steps", n).n("x", last.x - X0).n("y", last.y - Y0))

func _enemy(bname: String, cls_name: String) -> void:
	await _play()
	var root := _block(bname)
	await _frame()
	await _frame()
	var cls = {"Spike": Spike, "Saw": Saw, "Water": Water}[cls_name]
	var ts := _targets(root, cls)
	L(JL.new().s("ev", "targets").s("cls", cls_name).i("n", ts.size()))
	if ts.is_empty():
		return
	var tgt: Node = ts[0]
	var tp := U.pos(tgt.go)
	var aim := _aim(tgt.go, cls_name == "Water")
	L(JL.new().s("ev", "aim").n("tx", tp.x - X0).n("ty", tp.y - Y0).b("hit", not aim.is_empty())
		.n("ax", (aim[0] - X0) if not aim.is_empty() else 0.0).n("ay", (aim[1] - Y0) if not aim.is_empty() else 0.0))
	if aim.is_empty():
		return
	var r0 := 0.0
	if cls_name == "Saw":
		# 每帧转 m_Speed 度（原版没乘 deltaTime）：看 1 秒，逐帧累加转角（跨 ±180 要回绕）
		r0 = U.rot_z(tgt.targetRotation)
		var acc := 0.0
		var frames := 0
		var ts0 := _now()
		while _now() - ts0 < 1.0:
			await _frame()
			var r1 := U.rot_z(tgt.targetRotation)
			acc += wrapf(r1 - r0, -180.0, 180.0)
			r0 = r1
			frames += 1
		L(JL.new().s("ev", "saw_spin").n("deg_per_frame", acc / float(frames)).i("frames", frames)
			.n("speed", tgt.m_Speed).b("clockwise", tgt.m_RotateClockwise))
	_phase = "drop"
	_place(Vector2(aim[0], aim[1] + 3.0))
	var t0 := _now()
	var nt := 0.0
	while not _ch.IsDead.value and _now() - t0 < 4.0:
		await _frame()
		if _now() - t0 >= nt:
			_track()
			nt += 0.25
	if not _ch.IsDead.value:
		L(JL.new().s("ev", "error").s("msg", "not dead"))
		return
	var td := _now()
	var tdr := _rt()
	await _wait(0.3)
	await _shot("death")
	await _wait_open(END, 4.0)
	L(JL.new().s("ev", "end_screen").b("open", _open(END)).n("after_death", _now() - td).n("after_death_rt", _rt() - tdr))
	await _wait(1.0)
	_phase = ""

func _mace() -> void:
	await _play()
	var root := _block("Middle_1")
	await _frame()
	await _frame()
	var ts := _targets(root, Mace)
	L(JL.new().s("ev", "targets").s("cls", "Mace").i("n", ts.size()))
	if ts.is_empty():
		return
	var m: Node = ts[0]
	# 狼牙棒是 Smart 的：角色进了它下面 7x10 的范围才动。先把角色放到它左边 2.5 的地面上（在范围里、砸不到），看 4 秒路径
	_phase = "path"
	var mp0 := U.pos(m.go)
	var g0 := U.raycast(Vector2(mp0.x - 2.5, mp0.y - 1.5), Vector2(0, -1), 30.0, U.mask([LAYER_GROUND]), false)
	L(JL.new().s("ev", "side_ground").b("hit", not g0.is_empty()).n("gy", (g0.point.y - Y0) if not g0.is_empty() else 0.0))
	if g0.is_empty():
		return
	_place(Vector2(mp0.x - 2.5, g0.point.y + 1.0))
	var t0 := _now()
	var ymin := 1e9
	var ymax := -1e9
	var xs := 0.0
	var samples: PackedStringArray = PackedStringArray()
	var next_s := 0.0
	while _now() - t0 < 4.0:
		await _frame()
		var p := U.pos(m.go)
		ymin = minf(ymin, p.y)
		ymax = maxf(ymax, p.y)
		xs = p.x
		if _now() - t0 >= next_s:
			samples.append(JL.num(p.y - Y0))
			next_s += 0.25
	L(JL.new().s("ev", "path").n("x", xs - X0).n("y_min", ymin - Y0).n("y_max", ymax - Y0).s("y_every_0.25s", ",".join(samples)))
	# 把角色放到狼牙棒正下方的地面上，等它砸下来
	_phase = "slam"
	var mp := U.pos(m.go)
	var g := U.raycast(Vector2(mp.x, mp.y - 1.5), Vector2(0, -1), 30.0, U.mask([LAYER_GROUND]), false)
	L(JL.new().s("ev", "ground").b("hit", not g.is_empty()).n("gy", (g.point.y - Y0) if not g.is_empty() else 0.0))
	if g.is_empty():
		return
	# 等狼牙棒回到高处（离最高点 0.5 以内）再放角色
	var tw := _now()
	while U.pos(m.go).y < ymax - 0.5 and _now() - tw < 6.0:
		await _frame()
	var smile0: bool = m.m_Animator.current_state(0) == "Smile"
	_place(Vector2(mp.x, g.point.y + 1.0))
	var t1 := _now()
	var nt := 0.0
	while not _ch.IsDead.value and _now() - t1 < 8.0:
		await _frame()
		if _now() - t1 >= nt:
			_track()
			L(JL.new().s("ev", "mace_track").n("y", U.pos(m.go).y - Y0).b("stopped", m.m_PathFollower.Stopped))
			nt += 0.5
	if not _ch.IsDead.value:
		L(JL.new().s("ev", "error").s("msg", "not dead"))
		return
	var yk := U.pos(m.go).y
	var td := _now()
	var tdr := _rt()
	await _wait(0.3)
	await _shot("death")
	await _wait(0.7)
	L(JL.new().s("ev", "mace_after").b("smile_before", smile0).b("smile", m.m_Animator.current_state(0) == "Smile")
		.n("y_at_kill", yk - Y0).n("y_after_1s", U.pos(m.go).y - Y0).b("stopped", m.m_PathFollower.Stopped)
		.n("char_scale_y", U.local_scale(_ch.go).y))
	await _wait_open(END, 4.0)
	L(JL.new().s("ev", "end_screen").b("open", _open(END)).n("after_death", _now() - td).n("after_death_rt", _rt() - tdr))
	_phase = ""

func _pool_n() -> int:
	var pool = ObjectPool.Instance
	if pool == null or not pool.HasPool(ObjectPool.PoolTag.ChestCoins):
		return -1
	return pool.m_poolDictionary[ObjectPool.PoolTag.ChestCoins].size()

func _chest() -> void:
	await _play()
	var root := _block("Middle_9")
	await _frame()
	await _frame()
	var ts := _targets(root, Chest)
	L(JL.new().s("ev", "targets").s("cls", "Chest").i("n", ts.size()))
	if ts.is_empty():
		return
	var c: Node = ts[0]
	# 宝箱是 7x7 的触发器、上面一排金币也是触发器，射线挑不出来：直接把角色放进触发器（宝箱位置往上 1.5）
	var cp := U.pos(c.go)
	var aim := [cp.x, cp.y - 1.5]
	L(JL.new().s("ev", "aim").b("hit", true).n("ax", aim[0] - X0).n("ay", aim[1] - Y0))
	var coin0: int = GameManager.Singleton.m_Coin.value
	L(JL.new().s("ev", "pool").s("at", "before").i("n", _pool_n()).i("coin", coin0))
	_phase = "open"
	_place(Vector2(aim[0], aim[1] + 3.0))
	var t0 := _now()
	var coins: Array = []
	while _now() - t0 < 5.0:
		await _frame()
		coins = U.comps_in_children(c.go, CoinRigidbody2D, [])
		var act: Array = coins.filter(func(k): return U.active_h(k))
		if act.size() > 0:
			coins = act
			break
	L(JL.new().s("ev", "coins_spawned").i("n", coins.size()).i("pool_left", _pool_n()).b("chest_open", c.m_Animator.get_bool("Open")))
	if coins.is_empty():
		return
	# 0.1 秒后每个金币的速度（冲量 / 质量 + 重力）
	await _wait(0.1)
	var vs: PackedStringArray = PackedStringArray()
	for k in coins:
		var v := U.vel(k.m_Rigidbody2D)
		vs.append("%s:%s" % [JL.num(v.x), JL.num(v.y)])
	L(JL.new().s("ev", "coin_vel").s("v", ";".join(vs)).n("mass", coins[0].m_Rigidbody2D.mass)
		.n("gravity_scale", coins[0].m_Rigidbody2D.gravity_scale))
	await _wait(0.5)
	await _shot("coins")
	for at in [2.0, 4.0, 8.0]:
		while _now() - t0 < at:
			await _wait(0.1)
		L(JL.new().s("ev", "pool").s("at", "t%d" % int(at)).i("n", _pool_n()).i("coin", GameManager.Singleton.m_Coin.value - coin0))
	# 只在 Godot 补测（Unity 侧没有这一步）：这一局 Godot 的金币落点没碰到角色、没捡到，金币回池那条路径没走到；
	# 把角色放到一个还在场上的宝箱金币上方，捡到后等 3 秒，看池里多回来的个数 = 捡到的个数（Unity 那局自然接到 1 个、t4 回池）
	var left: Array = U.comps_in_children(c.go, CoinRigidbody2D, []).filter(func(k): return U.active_h(k) and U.collider_enabled(k.m_Collider2D))
	if not left.is_empty():
		var pn0 := _pool_n()
		var m0: int = GameManager.Singleton.m_Coin.value
		_place(U.pos(left[0].go) + Vector2(0, 0.6))
		var tp := _now()
		while _now() - tp < 3.0:
			await _wait(0.1)
		L(JL.new().s("ev", "pool_probe").i("left", left.size()).i("n_before", pn0).i("n", _pool_n()).i("coin", GameManager.Singleton.m_Coin.value - m0))
	var ci := _find_script(get_tree().current_scene, "UICoinImage.gd")
	L(JL.new().s("ev", "coin_image").b("enabled", ci.enabled if ci else false)
		.s("state", ci.go.get_node("Animator").current_state(0) if ci else "none"))
	_phase = ""

# ---------------- ui：弹窗、分享、声音开关、Esc / 返回键 ----------------

func _ui() -> void:
	for w in [["Info Button", "Info Window", "info"], ["Help Button", "Help Window", "help"]]:
		_phase = w[2]
		_click(w[0], "Start Screen")
		await _wait(1.0)
		await _shot(w[2])
		var wn = get_tree().current_scene.find_children(w[1], "", true, false)
		if not wn.is_empty():
			var uw = U.comp(wn[0], UIWindow)
			L(JL.new().s("ev", "win_dbg").s("state", uw.m_Animator.current_state(0)).n("nt", uw.m_Animator.normalized_time(0))
				.b("open", uw.m_Open).b("cg", uw.m_CanvasGroup.interactable).b("anim_open", uw.m_Animator.get_bool("Open")))
		_click("Close Button", w[1])
		await _wait(1.0)
	_phase = "share"
	_click("Share Button", "Start Screen")
	await _wait(1.0)
	var bg := get_tree().current_scene.find_children("Share Buttons Background", "", true, false)
	var st: String = bg[0].get_node("Animator").current_state(0) if not bg.is_empty() else "none"
	L(JL.new().s("ev", "share_panel").s("state", st))
	await _shot("share")
	for b in ["Share Twitter Button", "Share Google Plus Button", "Share Facebook Button"]:
		_click(b, "Start Screen")
		await _wait(0.3)
	_click("Share Button", "Start Screen")
	await _wait(1.0)
	st = bg[0].get_node("Animator").current_state(0) if not bg.is_empty() else "none"
	L(JL.new().s("ev", "share_panel").s("state", st))
	_phase = "sound"
	await _play()
	_click("Pause Button", "In-Game Screen")
	await _wait_open(PAUSE, 3.0)
	await _wait(1.0)
	L(JL.new().s("ev", "time_scale").n("v", Engine.time_scale))
	for i in 2:
		_click("Sound Button", "Pause Screen")
		await _wait(0.5)
		var sb := _btn("Sound Button", "Pause Screen")
		var tex: Texture2D = sb.go.texture
		L(JL.new().s("ev", "sound_state").b("audio", GameManager.Singleton.audioEnabled)
			.n("listener", 0.0 if AudioServer.is_bus_mute(0) else db_to_linear(AudioServer.get_bus_volume_db(0)))
			.s("sprite", tex.resource_path.get_file().get_basename() if tex else "null")
			.b("is_disabled_sprite", tex == sb.m_DisabledSoundSprite))
		await _shot("sound_%d" % i)
	_click("Resume Button", "Pause Screen")
	await _wait_open(INGAME, 3.0)
	await _wait(1.0)
	var ci := _find_script(get_tree().current_scene, "UICoinImage.gd")
	L(JL.new().s("ev", "coin_image").b("enabled", ci.enabled if ci else false)
		.s("state", ci.go.get_node("Animator").current_state(0) if ci else "none")
		.b("visible", ci.go.is_visible_in_tree() if ci else false))
	# Esc（Cancel 键）：游戏中按 = 暂停，暂停时按 = 继续
	_phase = "escape"
	for i in 2:
		await _tap(KEY_ESCAPE)
		await _wait(0.6)
		L(JL.new().s("ev", "escape").i("i", i).s("method", "key").b("pause_open", _open(PAUSE)).n("time_scale", Engine.time_scale))
	# 安卓返回键：Godot 是 NOTIFICATION_WM_GO_BACK_REQUEST（Unity 安卓返回键 = Escape 键，走上面同一条路）
	_phase = "back"
	for i in 2:
		get_tree().root.propagate_notification(NOTIFICATION_WM_GO_BACK_REQUEST)
		await _wait(0.6)
		L(JL.new().s("ev", "back").i("i", i).b("pause_open", _open(PAUSE)).n("time_scale", Engine.time_scale)
			.b("quit_on_go_back", get_tree().quit_on_go_back))
	_phase = ""

# ---------------- exit：退出按钮 + 退出时存档；exit_check：下一次启动读档 ----------------

func _exit() -> void:
	await _play()
	await _hold(KEY_RIGHT, 1.0)
	await _wait(0.8)
	_click("Pause Button", "In-Game Screen")
	await _wait_open(PAUSE, 3.0)
	await _wait(1.0)
	_click("Sound Button", "Pause Screen")   # 关声音：看声音开关有没有存档
	await _wait(0.3)
	_phase = "pause_exit"
	_click("Exit Button", "Pause Screen")    # 原版暂停界面的退出按钮没接回调
	await _wait(1.0)
	L(JL.new().s("ev", "alive").b("v", true))
	_phase = "home"
	_click("Home Button", "Pause Screen")
	var ok := await _wait_open(START, 8.0)
	await _wait(1.0)
	var gm := GameManager.Singleton
	L(JL.new().s("ev", "pre_exit").b("start_open", ok).i("coin", gm.m_Coin.value).n("score", gm.m_Score)
		.n("high", gm.m_HighScore).n("last", gm.m_LastScore).b("audio", gm.audioEnabled))
	_phase = "start_exit"
	_click("Exit Button", "Start Screen")
	await _wait(3.0)
	L(JL.new().s("ev", "no_quit"))
	_phase = ""

func _exit_check() -> void:
	var gm := GameManager.Singleton
	L(JL.new().s("ev", "loaded").i("coin", gm.m_Coin.value).n("last", gm.m_LastScore).n("high", gm.m_HighScore)
		.b("audio", gm.audioEnabled))

## J.cs 的数字格式（和 bench.gd 的 J 一样）
class JL:
	var parts: PackedStringArray = PackedStringArray()

	static func q(v: String) -> String:
		return "\"" + v.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n") + "\""

	static func num(v: float) -> String:
		var r := snappedf(v, 0.001)
		if absf(r) < 0.0005:
			return "0"
		if r == floorf(r) and absf(r) < 1e15:
			return str(int(r))
		return String.num(r, 3)

	func s(k: String, v: String) -> JL:
		parts.append(q(k) + ":" + q(v))
		return self
	func n(k: String, v: float) -> JL:
		parts.append(q(k) + ":" + num(v))
		return self
	func i(k: String, v: int) -> JL:
		parts.append(q(k) + ":" + str(v))
		return self
	func b(k: String, v: bool) -> JL:
		parts.append(q(k) + ":" + ("true" if v else "false"))
		return self
	func text() -> String:
		return "{" + ",".join(parts) + "}"
