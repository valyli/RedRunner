## 跑测模式（自动加载，名字 Bench）：BENCH-SPEC.md 的 Godot 实现，合并了 Unity 版的 BenchHooks / BenchRunner / BenchBot / J 四个类。
## - 配置：Android = getExternalFilesDir("bench")/bench.cfg；桌面 = $BENCH_OUT/bench.cfg，没设就 user://bench.cfg。
##   解析规则照 Unity BenchHooks.Init（第 8.3 节）：逐行 trim，空行和 [ ; # 开头的跳过，去掉 ; 后面的注释，按第一个 = 切开，值去引号。
## - bench=1 才开（On = true），否则这个节点什么都不做，游戏照常玩。
## - 三条随机流：TerrainRng = seed，BackgroundRng = seed+1，ChestRng = seed+2（mulberry32）。
## - 输出：out_dir/bench.log（一行一个 JSON）+ shot_tNN.png，同时 print("BENCH|" + json)。
## - 数字格式和 Unity 的 J.Num 一样：保留 3 位小数，去掉多余的 0（35.84、0、-1）。
## 所有坐标、速度都是 Unity 单位（Godot 像素 / 100，y 向上），由 U 负责换算。
extends Node

## 平时固定 1.0（一直往右）；probe=1 时由物理实测按阶段改成 0 / 1（BENCH-SPEC 第 9 节）
var BotHorizontal := 1.0
const SkipAfter := 3.0
const SkipProgress := 1.0
const LAYER_GROUND := 9

var On := false
var G1 := false          # g1=1：G1 功能对照场景测试（tools/g1/），和 bench=1 互斥，On 保持 false、游戏规则不变
var _g1: Node = null
## G2 物理对齐用（BENCH-SPEC 第 9 节，默认都关）：trace=1 每个物理帧记轨迹到 trace.log；probe=1 不跑机器人，改做物理实测
var Trace := false
var Probe := false
var Running := false
var Cfg := {}
var OutDir := ""
var CfgSrc := ""
var TerrainRng: Mulberry32
var BackgroundRng: Mulberry32
var ChestRng: Mulberry32
var Jumps := 0
var Falls := 0
var Hits := 0
var Blocks := 0
var Skips := 0
var _last_hit := {}     # 敌人实例 id → 上次计 hit 的真实时间
var _jump_down := false

# ---- BenchRunner ----
var _log_file: FileAccess
var _run_start_rt := -1.0
var _target_fps := 60
var _start_logged := false
var _menu_ready := false
var _pressed := false
var _done := false
var _t60 := false
var _press_at := 0.0
var _start_x := 0.0
var _start_coins := 0
var _char: Node = null      # RedCharacter 组件
var _next_tick := 10.0
## pf=<秒>（EXP-0078 p9，A15 第一分钟慢查因）：开跑后每隔这么久打一条 pf：这段的帧率 / 帧时长、绘制调用、在画的界面和粒子、镜头位置
var _next_pf := 0.0
var _pf_d: PackedFloat32Array = PackedFloat32Array()
var _shot_times: Array = []
var _seg_idx := 0
var _rec := false
var _seg_shot := false
var _seg_end := 0.0
var _deltas: PackedFloat32Array = PackedFloat32Array()
var _mains: PackedFloat32Array = PackedFloat32Array()
var _gpus: PackedFloat32Array = PackedFloat32Array()
var _vp_rid: RID
var _ab_done := false
var _abu_done := false
var _occ_prev := [0, 0]
var _abo: Array = []      # ab_occ=<秒,秒,…>：开跑后这些时刻各拍一对「遮挡剔除开 / 关」
var _abo_busy := false
var _occd: Array = []     # occ_dump=<秒,秒,…>：排查哪里没盖住（打到 stdout 的 OCC_DUMP 行）
var _abd_done := false
var _knobs = null          # knobs=…（A15 GPU 排查）：knobs.gd，测量期间轮换开关

# ---- BenchBot ----
var LastGrounded := Vector2.ZERO
var JumpPit := 0
var JumpBlock := 0
var JumpStuck := 0
var _bot_on := false
var _best_x := 0.0
var _progress_at := 0.0
var _stuck := 0.0
var _last_jump := -10.0

func _init() -> void:
	# Unity 是 RuntimeInitializeOnLoadMethod(BeforeSceneLoad)；自动加载节点在主场景之前创建，效果一样
	_read_cfg()

func _read_cfg() -> void:
	On = false
	OutDir = _out_dir()
	var p := OutDir + "bench.cfg"
	if not FileAccess.file_exists(p):
		return
	CfgSrc = p
	var f := FileAccess.open(p, FileAccess.READ)
	if f == null:
		print("BENCH_ERR|cfg open failed " + p)
		return
	for raw in f.get_as_text().split("\n"):
		var line: String = raw.strip_edges()
		if line.is_empty() or line.begins_with("[") or line.begins_with(";") or line.begins_with("#"):
			continue
		var sc := line.find(";")
		if sc >= 0:
			line = line.substr(0, sc).strip_edges()
		var i := line.find("=")
		if i < 0:
			continue
		Cfg[line.substr(0, i).strip_edges()] = line.substr(i + 1).strip_edges().lstrip("\"").rstrip("\"")
	if F("bench", 0.0) != 1.0:
		if F("g1", 0.0) == 1.0:
			# G1 只固定宝箱金币的随机流（金币个数和弹出力度两边可比），地形照常由 TerrainGenerator 按引擎随机数生成
			G1 = true
			ChestRng = Mulberry32.new((int(F("seed", 78.0)) + 2) & 0xFFFFFFFF)
		return
	On = true
	Trace = F("trace", 0.0) == 1.0
	Probe = F("probe", 0.0) == 1.0
	var seed := int(F("seed", 78.0)) & 0xFFFFFFFF
	TerrainRng = Mulberry32.new(seed)
	BackgroundRng = Mulberry32.new((seed + 1) & 0xFFFFFFFF)
	ChestRng = Mulberry32.new((seed + 2) & 0xFFFFFFFF)

## 输出目录（末尾带 /）
func _out_dir() -> String:
	if OS.get_name() == "Android" and Engine.has_singleton("AndroidRuntime"):
		var ctx = Engine.get_singleton("AndroidRuntime").getApplicationContext()
		var f = ctx.getExternalFilesDir("bench") if ctx else null
		if f:
			return str(f.getAbsolutePath()) + "/"
		print("BENCH_ERR|no external files dir")
	var e := OS.get_environment("BENCH_OUT")
	if not e.is_empty():
		return e if e.ends_with("/") else e + "/"
	return OS.get_user_data_dir() + "/"

## 配置里的数字（float.TryParse 失败 = 默认值）
func F(k: String, def: float) -> float:
	if not Cfg.has(k):
		return def
	var s: String = Cfg[k]
	if s.is_valid_float() or s.is_valid_int():
		return s.to_float()
	return def

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	# 在场景脚本之后、U 之后跑（U 是 -1000）；物理里机器人在角色 FixedUpdate 之前跑没关系（Unity 的组件顺序也没定）
	process_priority = 1000
	if not On and OS.has_environment("UI_TOUR") and OS.has_feature("pc"):
		add_child(preload("res://scripts/bench/ui_tour.gd").new())
	if G1:
		_g1 = load("res://scripts/bench/g1_scenes.gd").new()
		add_child(_g1)
	if not On:
		set_process(false)
		set_physics_process(false)
		return
	# BenchRunner.Awake
	DirAccess.make_dir_recursive_absolute(OutDir)
	_log_file = FileAccess.open(OutDir + "bench.log", FileAccess.WRITE)
	if _log_file == null:
		print("BENCH_ERR|log open failed " + OutDir)
	Log(J.new().s("ev", "boot").i("epoch_ms", _epoch_ms()))
	_apply_fps()
	# fade=0（EXP-0078 p9 对照用）：关掉 u_animator 里"透明度 / 缩放为 0 的界面节点不画"（ui/canvas_group.gd 那一层照旧）
	if F("fade", 1.0) == 0.0:
		ProjectSettings.set_setting("u/cull_fade", false)
	# animskip=0（EXP-0078 p14 对照用）：关掉 u_animator 里"屏幕外的金币 / 水面不推进动画"
	if F("animskip", 1.0) == 0.0:
		ProjectSettings.set_setting("u/anim_offscreen_skip", false)
	if F("shots", 1.0) == 1.0:
		_shot_times = [5.0, 30.0, 90.0]
	# shots=2（EXP-0078 第十七轮）：截图都放在计时窗口外——预热期内两张（5、12 秒），全部段跑完后再拍一张收尾的，拍完才退出
	elif F("shots", 1.0) == 2.0:
		_shot_times = [5.0, 12.0]
	if Cfg.has("occ_dump"):
		_occd = Array(str(Cfg["occ_dump"]).split(",", false)).map(func(v): return float(v))
	if Cfg.has("ab_occ"):
		_abo = Array(str(Cfg["ab_occ"]).split(",", false)).map(func(v): return float(v))
	_vp_rid = get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(_vp_rid, true)

# ---------------- 第 8 节的钩子（游戏脚本调） ----------------

func SkipRoll(lastBlock, currentX: float, limitX: float) -> bool:
	return On and lastBlock != null and not (currentX + lastBlock.Width < limitX)

func OnBlock(bname: String, x: float) -> void:
	if not On:
		return
	_log_start()   # Unity 的 start 在 BenchRunner 第一次 Update 里写，总在第一个块之前；这里保证同样的顺序
	var i := Blocks
	Blocks += 1
	if i < 60:
		Log(J.new().s("ev", "block").i("i", i).s("name", bname).n("x", x))

func RequestJump() -> void:
	_jump_down = true

var JumpPending: bool:
	get: return _jump_down

func ConsumeBotJump() -> bool:
	var j := _jump_down
	_jump_down = false
	return j

func OnJump() -> void:
	if On and Running:
		Jumps += 1

func Hit(enemy: Object) -> bool:
	if not On:
		if _g1 != null:
			_g1.on_kill(enemy)
		return false
	if Running:
		var now := U.realtime()
		var id := enemy.get_instance_id()
		if not _last_hit.has(id) or now - float(_last_hit[id]) >= 1.0:
			Hits += 1
			_last_hit[id] = now
	return true

## AudioManager.PlaySoundOn 调：G1 记一笔放了什么声音（不影响播放）
func Sound(audio: Node, clip: AudioStream) -> void:
	if _g1 != null:
		_g1.on_sound(audio, clip)

## GameManager.Share 调：G1 时只记下要打开的网址、不真去开浏览器（返回 true = 已处理）
func Share(url: String) -> bool:
	if _g1 == null:
		return false
	_g1.on_share(url)
	return true

func Fall(c: Node) -> bool:
	if not On:
		return false
	if Running:
		Falls += 1
	var before: Vector2 = U.pos(c.go)
	GameManager.Singleton.RespawnCharacter(c)
	if U.pos(c.go).distance_to(before) < 1e-5:
		U.set_pos(c.go, LastGrounded + Vector2(0, 2.56))
		U.set_vel(c.m_Rigidbody2D, Vector2.ZERO)
	var p := SurfaceAhead(U.pos(c.go).x, 0.0, 60.0)
	if not GroundUnder(U.pos(c.go), 5.0) and not p.is_empty():
		U.set_pos(c.go, p[0])
		U.set_vel(c.m_Rigidbody2D, Vector2.ZERO)
	if Running:
		var now: Vector2 = U.pos(c.go)
		Log(J.new().s("ev", "fall").n("x", before.x).n("y", before.y).n("to_x", now.x).n("to_y", now.y))
	return true

## 从 (x+d, 80) 往下 100 打地面（不含触发器），d 从 from 到 to 每次 +1；打到返回 [位置]，否则 []
func SurfaceAhead(x: float, from: float, to: float) -> Array:
	var d := from
	while d <= to:
		var h := U.raycast(Vector2(x + d, 80.0), Vector2(0, -1), 100.0, U.mask([LAYER_GROUND]), false)
		if not h.is_empty():
			return [Vector2(x + d, h.point.y + 1.0)]
		d += 1.0
	return []

func GroundUnder(p: Vector2, length: float) -> bool:
	return not U.raycast(p, Vector2(0, -1), length, U.mask([LAYER_GROUND]), false).is_empty()

# ---------------- BenchBot（FixedUpdate） ----------------

func _bot_init(c: Node) -> void:
	_char = c
	LastGrounded = U.pos(c.go)
	_best_x = U.pos(c.go).x
	_progress_at = U.fixed_time
	_bot_on = true

func _physics_process(_d: float) -> void:
	if not _bot_on or _char == null or not is_instance_valid(_char) or not GameManager.Singleton.gameRunning:
		return
	# trace=1 / probe=1（BENCH-SPEC 第 9 节）：先记这一物理帧的轨迹；probe 模式不跑下面的机器人规则
	if Trace or Probe:
		_phys_frame()
		if Probe:
			return
	var c := _char
	var p := U.pos(c.go)
	if p.x > _best_x + SkipProgress:
		_best_x = p.x
		_progress_at = U.fixed_time
	elif U.fixed_time - _progress_at >= SkipAfter:
		_skip()
		return
	var vx := U.vel(c.m_Rigidbody2D).x
	_stuck = _stuck + U.fixed_delta if absf(vx) < 0.5 else 0.0
	if not c.m_GroundCheck.IsGrounded:
		return
	LastGrounded = p
	if U.fixed_time - _last_jump < 0.25:
		return
	var b := U.bounds(c.m_Collider2D)
	var feet := Vector2(b.position.x + b.size.x * 0.5, b.position.y)
	var pit := U.raycast(feet + Vector2(1.2, 0), Vector2(0, -1), 3.0, U.mask([LAYER_GROUND]), false).is_empty()
	var block := not pit and _blocked(feet + Vector2(0, 0.5), 1.0)
	var stuck := not pit and not block and _stuck >= 0.3
	if pit or block or stuck:
		if pit:
			JumpPit += 1
		elif block:
			JumpBlock += 1
		else:
			JumpStuck += 1
		RequestJump()
		_last_jump = U.fixed_time
		_stuck = 0.0

func _skip() -> void:
	var x := U.pos(_char.go).x
	var p := SurfaceAhead(x, 2.0, 40.0)
	if not p.is_empty():
		U.set_pos(_char.go, p[0])
		U.set_vel(_char.m_Rigidbody2D, Vector2.ZERO)
		Skips += 1
		Log(J.new().s("ev", "skip").n("from_x", x).n("to_x", p[0].x).n("to_y", p[0].y))
	_progress_at = U.fixed_time

## 向右打一条含触发器、不限层的射线；跳过角色自己（和子物体）的碰撞体；地面层的实心碰撞体或敌人算挡路
func _blocked(o: Vector2, length: float) -> bool:
	var me: Node = _char.go
	for h in U.raycast_all(o, Vector2.RIGHT, length, 0xFFFFFFFF, true):
		var sh: Node = h.collider
		if sh == null:
			continue
		if sh == me or me.is_ancestor_of(sh):
			continue
		if U.layer_of(sh) == LAYER_GROUND and not U.is_trigger(sh):
			return true
		if U.comp_in_parent(h.go, Enemy) != null:
			return true
	return false

# ---------------- trace / probe（BENCH-SPEC 第 9 节，Unity 版 BenchPhys.cs 的移植，逐项一致） ----------------
# trace=1：开跑后前 trace_secs（默认 25）秒，每个物理帧（物理步之前）往 out_dir/trace.log 写一行：
#   {"ev":"tr","f","ft","t_run","uf","x","y","vx","vy","g","under","rs","sv","jr"}（字段含义见 BENCH-SPEC 第 9 节）
# probe=1：先放到 Start 块 GrassMid 平地左端（probe_x=28.6, probe_y=3.5）→ 静止 25 步 → 跑 150 步记 vx → 停稳 25 步跳一次记最高点和滞空 → 停稳 25 步放到 6 个单位高处自由落 25 步反推 g

var _tr_file: FileAccess
var _tr_f := 0
var _tr_inited := false
var _tr_frame0 := 0
var _pr_done := false
var _pr_ph := 0
var _pr_k := 0
var _pr_run_speed := NAN
var _pr_jump_h := NAN
var _pr_air_t := NAN
var _pr_g := NAN
var _pr_y0 := 0.0
var _pr_ymax := 0.0
var _pr_tup := -1.0
var _pr_runx0 := 0.0
var _pr_runx := 0.0
var _pr_prev_y := 0.0
var _pr_prev_vy := 0.0
var _pr_rt0 := -1.0
var _pr_uf0 := 0

func _under() -> String:
	var b := U.bounds(_char.m_Collider2D)
	var h := U.raycast(Vector2(b.position.x + b.size.x * 0.5, b.position.y + 0.05), Vector2(0, -1), 0.3, U.mask([LAYER_GROUND]), false)
	return "-" if h.is_empty() or h.go == null else str(h.go.name)

func _phys_frame() -> void:
	if not _tr_inited:
		_tr_inited = true
		_tr_frame0 = Engine.get_process_frames()
		if Trace:
			_tr_file = FileAccess.open(OutDir + "trace.log", FileAccess.WRITE)
	var c := _char
	if _tr_file != null:
		var tr := _t_run()
		if tr > F("trace_secs", 25.0):
			_tr_file.close()
			_tr_file = null
		else:
			var p := U.pos(c.go)
			var v := U.vel(c.m_Rigidbody2D)
			_tr_file.store_line(J.new().s("ev", "tr").i("f", _tr_f).n("ft", _tr_f * U.fixed_delta).n("t_run", tr)
				.i("uf", Engine.get_process_frames() - _tr_frame0).n("x", p.x).n("y", p.y).n("vx", v.x).n("vy", v.y)
				.i("g", 1 if c.m_GroundCheck.IsGrounded else 0).s("under", _under())
				.n("rs", c.m_CurrentRunSpeed).n("sv", c.m_CurrentSmoothVelocity).i("jr", 1 if _jump_down else 0).text())
			if _tr_f % 50 == 0:
				_tr_file.flush()
	_tr_f += 1
	if Probe:
		_probe_step()

var _pr_placed := false

func _place(np: Vector2) -> void:
	U.set_pos(_char.go, np)
	U.set_vel(_char.m_Rigidbody2D, Vector2.ZERO)

func _settled() -> bool:
	var v := U.vel(_char.m_Rigidbody2D)
	return _char.m_GroundCheck.IsGrounded and absf(v.y) < 0.01 and absf(v.x) < 0.01

func _probe_step() -> void:
	if _pr_done:
		return
	if _pr_rt0 < 0.0:
		_pr_rt0 = U.realtime()
		_pr_uf0 = Engine.get_process_frames()
	var dt := U.fixed_delta
	var c := _char
	var p := U.pos(c.go)
	var v := U.vel(c.m_Rigidbody2D)
	match _pr_ph:
		0:  # 先放到 Start 块里最长的一段平地（GrassMid，x≈28.3～48.6、地面 y≈3.02）左端，静止着地 25 步
			BotHorizontal = 0.0
			if not _pr_placed:
				_pr_placed = true
				_place(Vector2(F("probe_x", 28.6), F("probe_y", 3.5)))
				return
			_pr_k = _pr_k + 1 if _settled() else 0
			if _pr_k >= 25:
				_pr_ph = 1
				_pr_k = 0
				_pr_runx0 = p.x
				BotHorizontal = 1.0
		1:  # 跑 150 步（3 秒）
			BotHorizontal = 1.0
			if _pr_k >= 150:
				_pr_run_speed = v.x
				_pr_runx = p.x - _pr_runx0
				_pr_ph = 2
				_pr_k = 0
				BotHorizontal = 0.0
			else:
				_pr_k += 1
		2:  # 停稳 25 步后跳
			BotHorizontal = 0.0
			_pr_k = _pr_k + 1 if _settled() else 0
			if _pr_k >= 25:
				_pr_y0 = p.y
				_pr_ymax = p.y
				_pr_tup = -1.0
				_pr_k = 0
				_pr_ph = 3
				RequestJump()
		3:  # 跳：每步记 y
			_pr_k += 1
			if p.y > _pr_ymax:
				_pr_ymax = p.y
			if _pr_tup < 0.0 and v.y > 0.0:
				_pr_tup = _pr_k * dt   # 速度已被 Jump() 改成向上、下一步开始升高
			elif _pr_tup >= 0.0 and _pr_k * dt > _pr_tup + dt and p.y <= _pr_y0 + 0.02:
				# 落回起跳高度：在上一步和这一步之间按上一步的下落速度插值出穿过 y0 的时刻
				var frac := clampf((_pr_prev_y - _pr_y0) / (-_pr_prev_vy * dt), 0.0, 1.0) if _pr_prev_vy < 0.0 else 1.0
				_pr_air_t = (_pr_k - 1) * dt + frac * dt - _pr_tup
				_pr_jump_h = _pr_ymax - _pr_y0
				_pr_ph = 4
				_pr_k = 0
			elif _pr_k > 200:
				_pr_ph = 4
				_pr_k = 0
			_pr_prev_y = p.y
			_pr_prev_vy = v.y
		4:  # 停稳 25 步后放到 6 个单位高处
			_pr_k = _pr_k + 1 if _settled() else 0
			if _pr_k >= 25:
				_place(Vector2(p.x, _pr_y0 + 6.0))
				_pr_k = 0
				_pr_ph = 5
		5:  # 25 步（0.5 秒）自由下落
			_pr_k += 1
			if _pr_k >= 25:
				_pr_g = -v.y / (_pr_k * dt)
				_pr_done = true
				var rt := U.realtime() - _pr_rt0
				Log(J.new().s("ev", "probe").n("run_speed", _pr_run_speed).n("jump_h", _pr_jump_h).n("air_t", _pr_air_t)
					.n("g", _pr_g).n("run_x", _pr_runx).n("fixed_dt", dt)
					.n("fps", (Engine.get_process_frames() - _pr_uf0) / rt if rt > 0.0 else 0.0)
					.n("gravity_scale", c.m_Rigidbody2D.gravity_scale))

# ---------------- BenchRunner（每帧） ----------------

func _apply_fps() -> void:
	var mf := F("max_fps", 0.0)
	var refresh := DisplayServer.screen_get_refresh_rate()
	_target_fps = int(mf) if mf > 0.0 else maxi(60, roundi(refresh))
	# Godot：垂直同步开着，max_fps = 0（不另外限帧）；配置给了 max_fps 才限
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED)
	Engine.max_fps = int(mf) if mf > 0.0 else 0
	# 第十四轮：gl_exp=fshared+mmring 整局打开引擎里的实验开关（见 knobs.gd 同名开关）
	for k in str(Cfg.get("gl_exp", "")).split("+", false):
		var key: String = load("res://scripts/bench/knobs.gd").GL_EXP.get(k, "")
		if key != "" and ProjectSettings.has_setting(key):
			ProjectSettings.set_setting(key, true)
	# 第十六轮：direct_force=1 整局直接画到屏幕（游戏默认关、cfg direct=1 打不开，见 scripts/u/u.gd direct_on），比整局显存用
	if F("direct_force", -1.0) >= 0.0:
		U.direct_force = int(F("direct_force", -1.0))
		U.update_direct()
	# 第十六轮：phase=5 打开引擎里的主循环分段计时（每 5 秒往日志打一行 EXP0078_PHASE / EXP0078_NODES，只在 EXP-0078 自己编的模板里有）
	if F("phase", 0.0) > 0.0:
		ProjectSettings.set_setting("debug/exp0078/phase_profile_secs", F("phase", 0.0))

func _log_start() -> void:
	if _start_logged:
		return
	_start_logged = true
	_apply_fps()
	var c := J.new()
	for k in Cfg:
		c.s(k, Cfg[k])
	var probe := Mulberry32.new(int(F("seed", 78.0)) & 0xFFFFFFFF)
	var ws := DisplayServer.window_get_size()
	var vs := DisplayServer.window_get_vsync_mode()
	Log(J.new().s("ev", "start").s("engine", "godot " + str(Engine.get_version_info()["string"]))
		.s("renderer", RenderingServer.get_current_rendering_method())
		.s("api", RenderingServer.get_current_rendering_driver_name())
		.s("gpu", RenderingServer.get_video_adapter_name())
		.s("api_version", RenderingServer.get_video_adapter_api_version())
		.s("size", "(%d, %d)" % [ws.x, ws.y])
		.s("refresh", "%.2f" % DisplayServer.screen_get_refresh_rate())
		.i("target_fps", _target_fps).i("vsync_count", 0 if vs == DisplayServer.VSYNC_DISABLED else 1)
		.s("model", OS.get_model_name()).s("build", "debug" if OS.is_debug_build() else "release")
		.b("frame_timing", true).b("anim_native", UAnimator._use_native())
		.n("rng_check", probe.next01())
		.s("out_dir", OutDir).o("cfg", c))

var _last_us := 0

func _process(delta: float) -> void:
	_log_start()
	var _now := Time.get_ticks_usec()
	var _prev := _last_us
	_last_us = _now
	if not _menu_ready:
		var ui = UIManager.Singleton
		var ss = ui.GetUIScreen(UIScreen.UIScreenInfo.START_SCREEN) if ui != null and is_instance_valid(ui) else null
		if ss != null and ss.IsOpen:
			_menu_ready = true
			# press_wait=<秒>（EXP-0078 p9）：开始界面停多久再按开始，默认 1 秒；拉长用来分开"刚启动慢"和"地图开头这段重"
			_press_at = U.realtime() + F("press_wait", 1.0)
			Log(J.new().s("ev", "menu_ready").i("epoch_ms", _epoch_ms()))
		return
	if not _pressed:
		if U.realtime() < _press_at:
			return
		# 开跑相位（BENCH-SPEC 第 9 节）：Unity 暂停（timeScale=0）时固定步长的累计时间冻住，恢复后物理步的相位每次一样；
		# Godot 暂停时物理帧照走、相位跟着真实时间漂。这里等到本帧物理步之后的累计比例在 [1/6, 1/3) 再按 Play，
		# 让按下后的帧序列和 Unity 实测一致：下一帧走 1 个物理步、再下一帧不走、再下一帧走（60 fps / 50 Hz 时每 6 帧必有一帧落在这个区间）
		if F("start_phase", 1.0) == 1.0:
			var fr := Engine.get_physics_interpolation_fraction()
			if fr < 1.0 / 6.0 or fr >= 1.0 / 3.0:
				return
		_pressed = true
		_press_play()
		return
	if _done:
		return
	# probe=1（BENCH-SPEC 第 9 节）：不测段、不打 tick，物理实测做完就打 done 退出
	if Probe:
		if _pr_done:
			_done = true
			Log(J.new().s("ev", "done").m(_stats()))
			if F("quit", 1.0) == 1.0:
				_quit()
		return
	var tr := _t_run()
	# 帧间隔用真实时间（Unity 是 unscaledDeltaTime；Godot 的 delta 会乘 time_scale）
	var dt := (_now - _prev) / 1000.0 if _prev > 0 else delta * 1000.0
	if F("pf", 0.0) > 0.0:
		_pf_d.append(dt)
		if tr >= _next_pf:
			if _next_pf > 0.0:
				_log_pf()
			_next_pf = (floor(tr / F("pf", 0.0)) + 1.0) * F("pf", 0.0)
	if _rec:
		_deltas.append(dt)
		var main_ms := (Performance.get_monitor(Performance.TIME_PROCESS) + Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)) * 1000.0 \
			+ RenderingServer.get_frame_setup_time_cpu()
		if main_ms > 0.0:
			_mains.append(main_ms)
		var gpu_ms := RenderingServer.viewport_get_measured_render_time_gpu(_vp_rid)
		if gpu_ms > 0.0:
			_gpus.append(gpu_ms)
		if _knobs != null:
			_knobs.frame(tr - F("warmup", 15.0), dt, main_ms, gpu_ms)
		if tr >= _seg_end:
			_end_seg()
	var segs := int(F("segs", 3.0))
	var warm := F("warmup", 15.0)
	var seg_secs := F("seg_secs", 60.0)
	if not _abd_done and F("ab_direct", -1.0) > 0.0 and tr >= F("ab_direct", -1.0):
		_abd_done = true
		_ab_direct()
	# ab_shot=<秒>：开跑后这一刻暂停整棵树，同一帧分别拍「贴合轮廓」和「整块方片」两张（fill_polygon 补丁不改画面的逐像素证据）
	if not _ab_done and F("ab_shot", -1.0) > 0.0 and tr >= F("ab_shot", -1.0):
		_ab_done = true
		_ab_shot()
	# ab_unsh=<秒>：p11b 后加。这一刻暂停整棵树，同一帧分别拍远景云「原着色器」和「无光照着色器」两张（换着色器不改画面的逐像素证据）
	if not _abu_done and F("ab_unsh", -1.0) > 0.0 and tr >= F("ab_unsh", -1.0):
		_abu_done = true
		_ab_unsh(tr)
	if _occd.size() > 0 and tr >= float(_occd[0]):
		_occd.pop_front()
		for l in U.occ_dump():
			print("OCC_DUMP t=%.1f %s" % [tr, l])
	if not _abo_busy and not _abo.is_empty() and tr >= float(_abo[0]):
		_abo.pop_front()
		_ab_occ(tr)
	if _knobs == null and str(Cfg.get("knobs", "")) != "" and tr >= warm:
		_knobs = load("res://scripts/bench/knobs.gd").new(str(Cfg["knobs"]), F("knob_secs", 6.0), get_tree().root)
	if not _rec and _seg_idx < segs and tr >= warm + _seg_idx * seg_secs:
		_rec = true
		_seg_shot = false
		_seg_end = warm + (_seg_idx + 1) * seg_secs
		_deltas.clear()
		_mains.clear()
		_gpus.clear()
	while tr >= _next_tick:
		var p := U.pos(_char.go)
		Log(J.new().s("ev", "tick").m(_stats()).n("x", p.x).n("y", p.y).n("vx", U.vel(_char.m_Rigidbody2D).x))
		_next_tick += 10.0
	if not _t60 and tr >= 60.0:
		_t60 = true
		Log(J.new().s("ev", "t60").m(_stats()))
	if _shot_times.size() > 0 and tr >= float(_shot_times[0]):
		var st: float = _shot_times.pop_front()
		if _rec:
			_seg_shot = true
		_shot(st)
	if _seg_idx >= segs and not _rec:
		if _knobs != null:
			_knobs.finish()
			for r in _knobs.report(_pct):
				var c: Array = _knobs.cpu_report(r[0])
				Log(J.new().s("ev", "knob").s("name", r[0]).i("frames", r[1]).n("fps", r[2]).n("ft_p50", r[3]).n("ft_p90", r[4]).n("main_p50", r[5]).n("gpu_p50", r[6]).n("cpu_main", c[0]).n("cpu_mali", c[1]).n("cpu_mali_all", c[2]).n("cpu_proc", c[3]))
		_done = true
		Log(J.new().s("ev", "done").m(_stats()))
		if F("shots", 1.0) == 2.0:
			await _shot(tr)
		if F("quit", 1.0) == 1.0:
			_quit()

func _press_play() -> void:
	var ss = UIManager.Singleton.GetUIScreen(UIScreen.UIScreenInfo.START_SCREEN)
	var btn = ss.PlayButton if ss != null else null
	if btn == null:
		Log(J.new().s("ev", "error").s("msg", "no PlayButton"))
		return
	_char = _find_char(get_tree().current_scene)
	_start_coins = GameManager.Singleton.m_Coin.value
	btn.invoke_click()
	_start_x = U.pos(_char.go).x
	_bot_init(_char)
	_run_start_rt = U.realtime()
	Running = true
	Log(J.new().s("ev", "run_start").n("x", _start_x).n("y", U.pos(_char.go).y))

## FindAnyObjectByType<RedCharacter>()
func _find_char(n: Node) -> Node:
	if n is RedCharacter:
		return n
	for ch in n.get_children():
		var r := _find_char(ch)
		if r != null:
			return r
	return null

func _stats() -> J:
	var has := _char != null and is_instance_valid(_char)
	var x := U.pos(_char.go).x if has else 0.0
	return J.new().n("dist", x - _start_x if has else 0.0).i("coins", _coins()) \
		.i("jumps", Jumps).i("falls", Falls).i("hits", Hits).i("skips", Skips)

func _log_pf() -> void:
	var secs := 0.0; var mx := 0.0; var jank := 0
	for d in _pf_d:
		secs += d; mx = maxf(mx, d)
		if d > 2000.0 / _target_fps:
			jank += 1
	var ui := []
	for g in get_tree().get_nodes_in_group("u_canvas_group"):
		var c := g.get_parent() as CanvasItem
		if c != null and c.is_visible_in_tree() and g.alpha > 0.0:
			ui.append("%s:%.2f" % [c.name, g.alpha])
	var fade := [0, 0]   # 透明度或缩放为 0、被 u_animator 跳过的界面节点 / 一共几个（ui 里列的界面开着、却看不见时就是它们）
	for n in get_tree().get_nodes_in_group("u_fade"):
		fade[1] += 1
		if n.is_visible_in_tree() and (n.self_modulate.a < 0.007 or absf(n.scale.x) <= 0.0001 or absf(n.scale.y) <= 0.0001):
			fade[0] += 1
	var parts := 0; var pn := 0
	for n in get_tree().current_scene.find_children("*", "CPUParticles2D", true, false):
		if n.is_visible_in_tree() and n.emitting:
			pn += 1; parts += n.amount
	var cam := get_viewport().get_camera_2d()
	var cp: Vector2 = cam.get_screen_center_position() if cam != null else Vector2.ZERO
	Log(J.new().s("ev", "pf").n("fps", _pf_d.size() / (secs / 1000.0) if secs > 0.0 else 0.0) \
		.n("ft_p50", _pct(_pf_d, 0.5)).n("ft_p90", _pct(_pf_d, 0.9)).n("ft_max", mx).i("jank", jank) \
		.i("dc", int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))) \
		.i("prim", int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME))) \
		.i("obj", int(Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME))) \
		.i("vmem_mb", int(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0)) \
		.i("pnodes", pn).i("parts", parts).s("ui", ",".join(ui)).s("fade", "%d/%d" % fade).n("cx", cp.x).n("cy", cp.y) \
		.i("occ", U.occ_stats[0] - _occ_prev[0]).i("occn", U.occ_stats[1] - _occ_prev[1]).i("occ_nodes", U._occ_nodes.size()).s("astale", "%d/%d" % UAnimator.stale))
	_occ_prev = U.occ_stats.duplicate()
	_pf_d.clear()

func _coins() -> int:
	return GameManager.Singleton.m_Coin.value - _start_coins if GameManager.Singleton != null else 0

func _end_seg() -> void:
	_rec = false
	var secs := 0.0
	for d in _deltas:
		secs += d
	secs /= 1000.0
	var budget := 1000.0 / _target_fps
	var jank := 0
	for d in _deltas:
		if d > 2.0 * budget:
			jank += 1
	var j := J.new().s("ev", "seg").s("name", "run%d" % (_seg_idx + 1)).i("frames", _deltas.size()).n("secs", secs) \
		.n("fps", _deltas.size() / secs if secs > 0.0 else 0.0) \
		.n("ft_p50", _pct(_deltas, 0.5)).n("ft_p90", _pct(_deltas, 0.9)).n("ft_p99", _pct(_deltas, 0.99)) \
		.n("main_p50", _pct(_mains, 0.5)).n("main_p90", _pct(_mains, 0.9)) \
		.n("gpu_p50", _pct(_gpus, 0.5)).n("gpu_p90", _pct(_gpus, 0.9)).i("gpu_n", _gpus.size()) \
		.i("jank", jank).i("nodes", _count_objects(get_tree().current_scene)) \
		.n("dist", U.pos(_char.go).x - _start_x).i("coins", _coins()) \
		.i("target_fps", _target_fps)
	if _seg_shot:
		j.b("shot", true)
	j.b("direct", U.direct)
	j.s("aud", _audio_stats())
	Log(j)
	_seg_idx += 1

## Unity 数的是激活的 Transform（= 激活的 GameObject）。Godot 这边组件、碰撞体、精灵都是单独的节点，
## 只数"物体"节点：不是组件（ucomp）、不是碰撞体（ushape）、自己和祖先都没被 SetActive(false)。
## 段末在播的声音：总数 / 其中带衰减的 / 其中解码 Vorbis 的 / 其中离镜头超出 max_distance（听不见）的 / 其中被兼容层暂停、不混音的（EXP-0078 A15 音频线程查因）
func _audio_stats() -> String:
	var all := 0; var pos := 0; var ogg := 0; var far := 0; var paused := 0
	var cam := get_viewport().get_camera_2d()
	var cpos: Vector2 = cam.get_screen_center_position() if cam else Vector2.ZERO
	for n in get_tree().root.find_children("*", "AudioStreamPlayer2D", true, false) + get_tree().root.find_children("*", "AudioStreamPlayer", true, false):
		if not n.playing and not n.stream_paused:
			continue
		all += 1
		if n.stream_paused:
			paused += 1
		if n.stream is AudioStreamOggVorbis:
			ogg += 1
		if n is AudioStreamPlayer2D:
			pos += 1
			if n.global_position.distance_to(cpos) > n.max_distance:
				far += 1
				if str(Cfg.get("aud_debug", "0")) == "1" and not n.stream_paused:
					var vp2 := n.get_viewport()
					var lis: Vector2 = vp2.get_canvas_transform().affine_inverse() * (vp2.get_visible_rect().size * 0.5)
					print("AUD_FARX|d_cam=%.0f d_lis=%.0f max=%.0f _far=%s tick=%s playing=%s script=%s" % [n.global_position.distance_to(cpos), n.global_position.distance_to(lis), n.max_distance, n.get("_far"), n.get("_far_tick"), n.playing, n.get_script().resource_path if n.get_script() else "-"])
					print("AUD_FAR|%s loop=%s can_process=%s phys=%s stream=%s" % [n.get_path(), n.get("loop"), n.can_process(), n.is_physics_processing(), n.stream.resource_path.get_file() if n.stream else "-"])
	return "%d/%d/%d/%d/%d" % [all, pos, ogg, far, paused]

func _count_objects(n: Node) -> int:
	if n.get_meta("uinactive", false):
		return 0
	var k := 0 if (n.has_meta("ucomp") or n.has_meta("ushape")) else 1
	for ch in n.get_children():
		k += _count_objects(ch)
	return k

static func _pct(a: PackedFloat32Array, q: float) -> float:
	if a.size() == 0:
		return -1.0
	var b := a.duplicate()
	b.sort()
	return b[clampi(int(q * (b.size() - 1)), 0, b.size() - 1)]

func _shot(t: float) -> void:
	# 直接画到屏幕时读不到画面（get_image 返回空，正式版模板对空 Image 调方法会段错误，EXP-0078 p6 A15），先临时切回再拍
	var was_direct: bool = U.direct
	U.direct_hold += 1
	U.update_direct()
	if was_direct:
		await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	U.direct_hold -= 1
	U.update_direct()
	var fn := "shot_t%02d.png" % roundi(t)
	if img == null or img.is_empty():
		print("BENCH_ERR|shot empty")
		return
	var err := img.save_png(OutDir + fn)
	if err != OK:
		print("BENCH_ERR|shot %d" % err)
	Log(J.new().s("ev", "shot").s("file", fn).i("w", img.get_width()).i("h", img.get_height()))

func _ab_shot() -> void:
	var K = load("res://scripts/bench/knobs.gd")
	get_tree().paused = true
	U.direct_hold += 1
	U.update_direct()
	await RenderingServer.frame_post_draw
	for on in [true, false]:
		K._fill(get_tree().root, on)
		for i in 3:
			await RenderingServer.frame_post_draw
		var fn := "ab_%s.png" % ("fill" if on else "nofill")
		get_viewport().get_texture().get_image().save_png(OutDir + fn)
		Log(J.new().s("ev", "ab_shot").s("file", fn).i("fill_on", 1 if U.fill_on() else 0))
	K._fill(get_tree().root, U.fill_on())
	U.direct_hold -= 1
	U.update_direct()
	get_tree().paused = false

func _ab_unsh(tr: float) -> void:
	# ab_mats=base,shaded,lean,leanmp（p12 加，默认 base,unsh）：依次换成这些开关各拍一张，base 是游戏当前默认
	var names := str(Cfg.get("ab_mats", "base,unsh")).split(",", false)
	var k = load("res://scripts/bench/knobs.gd").new(",".join(names), 999.0, get_tree().root)
	get_tree().paused = true
	U.direct_hold += 1
	U.update_direct()
	await RenderingServer.frame_post_draw
	for nm in names:
		k._revert()
		k._apply(nm)
		for i in 3:
			await RenderingServer.frame_post_draw
		var fn := "abu_t%04.1f_%s.png" % [tr, nm]
		get_viewport().get_texture().get_image().save_png(OutDir + fn)
		Log(J.new().s("ev", "ab_unsh").s("file", fn).i("swapped", k._hidden.size()).i("was_unlit", k._hidden.filter(func(h): return h is Array and h[1] != null).size()).i("lean", U.lean_count()))
	k._revert()
	U.direct_hold -= 1
	U.update_direct()
	get_tree().paused = false

## ab_occ：## ab_occ：暂停整棵树，同一帧分别拍遮挡剔除开 / 关（逐像素一致的证据），记下这一帧有没有盖满（covered=1 才真的藏了远景）
func _ab_occ(tr: float) -> void:
	_abo_busy = true
	get_tree().paused = true
	PhysicsServer2D.set_active(false)
	var ts: float = U.time_scale
	U.time_scale = 0.0
	U.direct_hold += 1
	U.update_direct()
	await RenderingServer.frame_post_draw
	var cov := 0
	for on in [true, false]:
		U.occ_force = (2 if F("ab_occ_all", 0.0) == 1.0 else 1) if on else 0
		for i in 3:
			await RenderingServer.frame_post_draw
		if on:
			cov = 1 if U.occ_hidden else 0
		var fn := "abo_t%05.1f_%s.png" % [tr, "occ" if on else "noocc"]
		get_viewport().get_texture().get_image().save_png(OutDir + fn)
		Log(J.new().s("ev", "ab_occ").s("file", fn).i("covered", cov))
	U.occ_force = -1
	U.direct_hold -= 1
	U.update_direct()
	U.time_scale = ts
	PhysicsServer2D.set_active(true)
	get_tree().paused = false
	_abo_busy = false

## ab_direct=<秒>（本机用；兼容层停不干净，开跑后角色还会动，所以要放在开跑前、开始界面淡出后，比如 4 秒）：暂停整棵树，同一帧先「直接画到屏幕」再切回，各保持 2 秒、打 AB_DIRECT 标记，
## 由外部从 X 屏幕截图对比（直接画屏时游戏里读不到画面，tools/perf/direct_ab.sh）
func _ab_direct() -> void:
	get_tree().paused = true
	PhysicsServer2D.set_active(false)   # 兼容层 U 是 PROCESS_MODE_ALWAYS、自己推物理，只暂停树角色还会走
	var ts: float = U.time_scale
	U.time_scale = 0.0   # 兼容层的 Unity Time.timeScale（同时设 Engine.time_scale）
	for on in [true, false]:
		U.direct_force = 1 if on else 0
		U.update_direct()
		for i in 3:
			await RenderingServer.frame_post_draw
		# 直接画屏真的生效时，根视口的中间缓冲不再画，读出来是空的（反证开关起作用了）
		var img := get_viewport().get_texture().get_image()
		print("AB_DIRECT|%d tex_empty=%d" % [1 if on else 0, 1 if img == null or img.is_empty() else 0])
		await get_tree().create_timer(2.0, true, false, true).timeout
	var bl := []
	for n in U._blur_nodes:
		bl.append("%s drawn=%s" % [n.get_path(), U._drawn(n)])
	print("AB_DIRECT|end blur=%s" % [bl])
	U.direct_force = -1
	U.update_direct()
	U.time_scale = ts
	PhysicsServer2D.set_active(true)
	get_tree().paused = false

func _quit() -> void:
	await get_tree().create_timer(1.0, true, false, true).timeout
	if _log_file != null:
		_log_file.close()
		_log_file = null
	get_tree().quit()

func _t_run() -> float:
	return -1.0 if _run_start_rt < 0.0 else U.realtime() - _run_start_rt

static func _epoch_ms() -> int:
	return int(Time.get_unix_time_from_system() * 1000.0)

func Log(d: J) -> void:
	d.n("t", U.realtime()).n("t_run", _t_run())
	var s := d.text()
	print("BENCH|" + s)
	if _log_file != null:
		_log_file.store_line(s)
		_log_file.flush()

## J.cs：按顺序拼 JSON（键的顺序和 Unity 版一样）
class J:
	var parts: PackedStringArray = PackedStringArray()

	static func q(v: String) -> String:
		return "\"" + v.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n") + "\""

	## Math.Round(v, 3) + 不变区域 ToString：35.84 / 0 / -1 / 7.24
	static func num(v: float) -> String:
		var r := snappedf(v, 0.001)
		if absf(r) < 0.0005:
			return "0"
		if r == floorf(r) and absf(r) < 1e15:
			return str(int(r))
		var s := String.num(r, 3)
		return s

	func s(k: String, v: String) -> J:
		parts.append(q(k) + ":" + q(v))
		return self
	func n(k: String, v: float) -> J:
		parts.append(q(k) + ":" + num(v))
		return self
	func i(k: String, v: int) -> J:
		parts.append(q(k) + ":" + str(v))
		return self
	func b(k: String, v: bool) -> J:
		parts.append(q(k) + ":" + ("true" if v else "false"))
		return self
	func o(k: String, v: J) -> J:
		parts.append(q(k) + ":" + v.text())
		return self
	func m(other: J) -> J:
		if other != null:
			parts.append_array(other.parts)
		return self
	func text() -> String:
		return "{" + ",".join(parts) + "}"
