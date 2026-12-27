## Unity 兼容层（自动加载，名字 U）：单位换算、GetComponent、SetActive、标签、物理回调分发、射线、协程等待、
## 时间、输入、存档、粒子、实例化。
## 约定：转换工具把每个 Unity GameObject 转成一个 Godot 节点（有刚体 → RigidBody2D / AnimatableBody2D / StaticBody2D，
## 只有触发器 → Area2D，UI → Control，其余 Node2D）；每个 MonoBehaviour 是物体节点下带 ucomp 元数据的子节点（脚本继承 UB）；
## 精灵 / 动画 / 粒子 / 音源 / 碰撞体是子节点（SpriteRenderer / Animator / ParticleSystem / AudioSource / *Collider）。
## 脚本里一律用 Unity 单位（1 单位 = 100 像素，y 向上），进出 Godot 时用这里的函数换算。
extends Node

const PPU := 100.0

# Unity 层号（ProjectSettings/TagManager.asset）
const LAYER_GROUND := 9
const LAYER_CHARACTERS := 10

## Unity 单位 → Godot 像素（y 翻转）
static func g(v: Vector2) -> Vector2:
	return Vector2(v.x * PPU, -v.y * PPU)

## Godot 像素 → Unity 单位
static func u(p: Vector2) -> Vector2:
	return Vector2(p.x / PPU, -p.y / PPU)

## 节点的世界位置（Unity 单位）
static func pos(n: Node) -> Vector2:
	if n is Node2D:
		return u(n.global_position)
	if n is Control:
		return u(n.global_position)
	return Vector2.ZERO

static func set_pos(n: Node, v: Vector2) -> void:
	if n is RigidBody2D and not n.freeze:
		# 刚体瞬移：节点和物理服务器两边都设，否则下一个物理帧会被旧位置覆盖
		var t: Transform2D = n.global_transform
		t.origin = g(v)
		n.global_transform = t
		PhysicsServer2D.body_set_state(n.get_rid(), PhysicsServer2D.BODY_STATE_TRANSFORM, t)
		if n.physics_interpolation_mode != Node.PHYSICS_INTERPOLATION_MODE_OFF:
			n.reset_physics_interpolation()
	elif n is Node2D:
		n.global_position = g(v)

## 局部位置（Unity 单位，相对父物体）
static func lpos(n: Node2D) -> Vector2:
	return Vector2(n.position.x / PPU, -n.position.y / PPU)

static func set_lpos(n: Node2D, v: Vector2) -> void:
	n.position = Vector2(v.x * PPU, -v.y * PPU)

## 刚体速度（Unity 单位 / 秒）
## 注意：Godot 4.8 里每帧给 linear_velocity 赋值后，节点上缓存的 linear_velocity 不再跟物理服务器同步
## （读到的永远是上次赋的值，重力像没了一样）。所以刚体速度一律从物理服务器的直接状态读。
static func vel(b: Node) -> Vector2:
	if b is RigidBody2D and b.is_inside_tree():
		var st := PhysicsServer2D.body_get_direct_state(b.get_rid())
		if st:
			return u(st.linear_velocity)
	return u(b.linear_velocity)

static func set_vel(b: Node, v: Vector2) -> void:
	b.linear_velocity = g(v)

## 物体的缩放节点（刚体的缩放转换工具放在 _v 子节点上，Godot 刚体不能缩放）
static func scale_node(n: Node) -> Node2D:
	var v := n.get_node_or_null("_v")
	return v if v != null else n

static func local_scale(n: Node) -> Vector2:
	return scale_node(n).scale

static func set_local_scale(n: Node, s: Vector2) -> void:
	scale_node(n).scale = s

## 欧拉角 z（度，逆时针为正，Unity 习惯）
static func rot_z(n: Node2D) -> float:
	return -rad_to_deg(n.global_rotation)

static func set_rot_z(n: Node2D, deg: float) -> void:
	n.global_rotation = -deg_to_rad(deg)

# ---------------- 时间 ----------------

## Unity 的 Time.timeScale（GameManager.StopGame 会设成 0）
# Unity 改 timeScale 马上对本帧剩下的 FixedUpdate / 物理步生效；Godot 一帧的物理步数和每步的 time_scale 在帧开头就定了，
# 物理帧里设成 0 的话本帧剩下的物理步照常走（场景加载那一帧有 17 步，角色在开始界面先掉 0.34 秒）。
# 这里在物理帧里设成 0 时先停掉 2D 物理服务器，到本帧 _process（物理步都走完了）再打开。
var time_scale := 1.0:
	set(v):
		var was := time_scale
		time_scale = v
		Engine.time_scale = v
		if v == 0.0 and was != 0.0 and Engine.is_in_physics_frame():
			PhysicsServer2D.set_active(false)
			_phys_held = true
var _phys_held := false

## Time.unscaledDeltaTime / Time.deltaTime / Time.time / Time.fixedTime / Time.realtimeSinceStartup
var unscaled_delta := 0.0
var delta := 0.0
var time := 0.0
var fixed_time := 0.0
var fixed_delta := 0.02
var frame := 0
var _last_us := 0
## G1 场景测试（Bench.G1）配合 --fixed-fps 60 用：每帧固定 1/60 秒，unscaledDeltaTime 也按固定步长走（对应 Unity Time.captureFramerate）。默认 0 = 照真实时间。
var fixed_step := 0.0

static func realtime() -> float:
	return Time.get_ticks_usec() / 1e6

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = -1000
	process_physics_priority = -1000
	_last_us = Time.get_ticks_usec()
	fixed_delta = 1.0 / float(Engine.physics_ticks_per_second)
	_occ_init()
	get_tree().node_added.connect(_on_node_added)
	_late_runner = _LateRunner.new()
	_late_runner.name = "LateUpdate"
	_late_runner.u = self
	add_child(_late_runner)
	_phys_runner = _PhysRunner.new()
	_phys_runner.name = "PhysicsCallbacks"
	_phys_runner.u = self
	add_child(_phys_runner)
	_load_save()
	update_direct.call_deferred()

func _on_node_added(n: Node) -> void:
	_phys_node(n)
	_occ_add(n)
	if n is CanvasItem and n.material is ShaderMaterial and n.material.shader != null and n.material.shader.resource_path.ends_with("ui_blur.gdshader"):
		if not _blur_nodes.has(n):
			_blur_nodes.append(n)
		if not n.visibility_changed.is_connected(update_direct):
			n.visibility_changed.connect(update_direct)
		n.tree_exited.connect(func(): _blur_nodes.erase(n); update_direct(), CONNECT_ONE_SHOT)
		update_direct.call_deferred()
	if n is CPUParticles2D and n.has_meta("ufill"):
		_apply_fill(n)
	if n is CPUParticles2D and n.material == null and unlit_on():
		n.material = _unlit_mat()
	elif _lean_kind(n) and n.material == null and lean_sprites_on():
		n.material = _unlit_mat()
	if n is Area2D and n.has_meta("utrigger") and not n.has_meta("uhooked"):
		n.set_meta("uhooked", true)
		hook_trigger(n)
	elif n is RigidBody2D and n.has_meta("uwatch") and not _bodies.has(n):
		watch(n)
	elif n is CollisionObject2D and n.has_meta("ukin_contacts") and not _kins.has(n):
		_kins.append(n)
	elif n is CPUParticles2D and n.has_meta("ucollide"):
		ps_sim.call_deferred(n)

## EXP-0078 A15 GPU 优化：大贴图粒子（云）改画贴合轮廓的三角形（tools/perf/fill_poly.py 写的 metadata/ufill），
## 少画约 40% 的透明像素。要引擎补丁 CPUParticles2D.fill_polygon（engine-patches/godot-p8）；原版引擎没有这个属性就跳过。
## 工程设置 u/particle_fill_polygon=false 或跑测 cfg fill=0 关掉（对照用）。
func fill_on() -> bool:
	if not ProjectSettings.get_setting("u/particle_fill_polygon", true):
		return false
	var b = get_node_or_null("/root/Bench")
	return b == null or str(b.Cfg.get("fill", "1")) != "0"

func _apply_fill(n: CPUParticles2D) -> void:
	if fill_on() and "fill_polygon" in n:
		n.set("fill_polygon", n.get_meta("ufill"))

## EXP-0078 p12 A15 GPU 优化：粒子一律换一个精简的 2D 着色器——不算光照、只做"贴图 × 顶点色"、中精度（mediump）。
## 转换器只转了 Unity 内置旧版粒子着色器 10721（Legacy Shaders/Particles/Alpha Blended，本来就不算光照、lowp），
## Godot 默认的 2D 着色器每个像素都走一遍 MSDF / LCD / 裁剪矩形的分支，还全程 highp，Mali-G57 上地图开头三层大云很贵。
## 自定义 fragment 覆盖 COLOR 后模板里那些分支成了死代码，GPU 编译器会删掉，引擎不用改。实际顶点色（含每个粒子的颜色）
## 在 vertex() 之前已经乘好，原样传下来即可。p12c A15 同一局换着测，地图开头那段上屏帧率：默认 35 → 只关光照 35～37（没用）
## → 精简 highp 42～49 → 精简 mediump 47～58；同一帧截图：highp 逐像素相同，mediump 0.3% 像素差 1/255（肉眼看不出）。
## 只给没有材质的粒子加，共用一份材质。默认开；工程设置 u/particle_unlit=false 或跑测 cfg unlit=0 关掉（对照用）。
const LEAN_SHADER := "shader_type canvas_item;\nrender_mode unshaded;\nvarying mediump vec4 vc;\nvoid vertex() { vc = COLOR; }\nvoid fragment() { mediump vec4 t = texture(TEXTURE, UV); COLOR = t * vc; }\n"
var _unlit: ShaderMaterial

func unlit_on() -> bool:
	if not ProjectSettings.get_setting("u/particle_unlit", true):
		return false
	var b = get_node_or_null("/root/Bench")
	return b == null or str(b.Cfg.get("unlit", "1")) != "0"

func _unlit_mat() -> ShaderMaterial:
	if _unlit == null:
		var sh := Shader.new()
		sh.code = LEAN_SHADER
		_unlit = ShaderMaterial.new()
		_unlit.shader = sh
	return _unlit

## EXP-0078 第十六轮 ②：同一份精简着色器再给贴图类节点（Sprite2D / NinePatchRect / TextureRect，自己没材质、也不沿用父节点材质的）。
## Unity 这几样用的是 Sprites/Default、UI/Default，本来就不算光照；场景里没有 2D 灯光和 CanvasModulate，所以无光照不改画面。
## 不碰文字（Label 等字体要走模板里的 MSDF / LCD 分支）；转换器给 Unity 里用了别的材质的节点标 metadata/unolean（tools/u2g/scene_conv.py），也不碰。共用粒子那份材质，同材质的相邻节点还能合批。
## 默认开；工程设置 u/lean_sprites=false 或跑测 cfg lean_sprites=0 关；knobs.gd 的 leanspr / noleanspr 同一局里切换（lean_sprites_force）。
var lean_sprites_force := -1

func lean_sprites_on() -> bool:
	if lean_sprites_force >= 0:
		return lean_sprites_force == 1
	if not ProjectSettings.get_setting("u/lean_sprites", true):
		return false
	var b = get_node_or_null("/root/Bench")
	return b == null or str(b.Cfg.get("lean_sprites", "1")) != "0"

func _lean_kind(n: Node) -> bool:
	return (n is Sprite2D or n is NinePatchRect or n is TextureRect) and not (n as CanvasItem).use_parent_material and not n.has_meta("unolean")

## 跑测切换用：整棵树重新按 lean_sprites_on() 给 / 撤精简材质（只动材质是空或是这份精简材质的节点）
func lean_sprites_apply(n: Node = null) -> void:
	if n == null:
		n = get_tree().root
	if _lean_kind(n):
		var ci := n as CanvasItem
		if lean_sprites_on() and ci.material == null:
			ci.material = _unlit_mat()
		elif not lean_sprites_on() and ci.material != null and ci.material == _unlit:
			ci.material = null
	for c in n.get_children():
		lean_sprites_apply(c)

## 当前挂着精简着色器的图片节点数（跑测日志用，证明开关真的换上了）
func lean_count(n: Node = null) -> int:
	if n == null:
		n = get_tree().root
	var c := 1 if _lean_kind(n) and (n as CanvasItem).material != null and (n as CanvasItem).material == _unlit else 0
	for ch in n.get_children():
		c += lean_count(ch)
	return c

## EXP-0078 A15 GPU 优化：根视口直接画到屏幕（RenderingServer.viewport_set_render_direct_to_screen，Godot 自带），
## 省一张全屏中间缓冲和每帧一次全屏拷贝。代价是读不到屏幕纹理：用屏幕纹理的界面模糊背景（ui/ui_blur.gdshader）显示期间自动切回。
## 第十六轮起默认开（见 direct_on）；工程设置 u/direct_to_screen=false 或跑测 cfg direct=0 关；direct_hold 给截图用（直接画屏时读不到画面）。
var _blur_nodes: Array = []
var direct := false

func direct_on() -> bool:
	# p8 A15（Mali-G57）上直接画到屏幕反而慢（38 对 55 帧），第十六轮 p17c 查清是每个画布层一个同步点造成的：
	# 打开引擎补丁"整帧共用缓冲"后开 / 关只差 0.4 帧，关掉补丁再开直接画屏就慢 9%。整局打开省 33～57 MiB 内存、主线程少 1～2 个点（p17b）。
	# 所以只在补丁在、而且开着时默认开。原版引擎读 project.godot 也会有这个键（has_setting 为真），
	# 只有引擎自己登记过（GLOBAL_DEF）的设置才有默认值，所以用 property_get_revert 不是 null 判断补丁在不在
	if not ProjectSettings.get_setting("u/direct_to_screen", true):
		return false
	const FS := "rendering/gl_compatibility/exp0078_frame_shared_buffers"
	if ProjectSettings.property_get_revert(FS) == null or not ProjectSettings.get_setting(FS, false):
		return false
	var b = get_node_or_null("/root/Bench")
	return b == null or str(b.Cfg.get("direct", "1")) != "0"

## 跑测用：direct_force = -1 自动、0 强制关、1 强制开（开关轮换 knobs.gd）；direct_hold > 0 时一律关（截图要读画面，bench.gd）。
## 界面透明度一变就会回调 update_direct（canvas_group.gd），所以强制状态要记在这里，不能只改一次 direct
var direct_force := -1
var direct_hold := 0

func update_direct(force_off := false) -> void:
	if not is_inside_tree():
		return   # 退出时 U 先离开场景树，界面节点后离开还会回调到这里
	var want := not force_off and direct_hold == 0 and direct_on()
	if want:
		for n in _blur_nodes:
			if is_instance_valid(n) and n.is_inside_tree() and _drawn(n):
				want = false
				break
	if direct_force >= 0 and direct_hold == 0 and not force_off:
		want = direct_force == 1
	if want != direct:
		direct = want
		RenderingServer.viewport_set_render_direct_to_screen(get_viewport().get_viewport_rid(), want)

## 真的会画出来：在树里可见、自己和上层的透明度都不是 0（CanvasGroup 透明度为 0 时不画，见 ui/canvas_group.gd）
static func _drawn(n: CanvasItem) -> bool:
	if not n.is_visible_in_tree():
		return false
	var c: Node = n
	while c is CanvasItem:
		if c.modulate.a <= 0.0:
			return false
		c = c.get_parent()
	return true

# ---------------- 遮挡剔除 ----------------
## EXP-0078 p10 A15 GPU 优化：2D 没有深度测试，开场竖井里满屏是土墙，墙后的远景（云粒子、远山）照样整屏画一遍（knobs noclouds：32→56 帧）。
## 这里每帧画之前（RenderingServer.frame_pre_draw）检查：主画布里完全不透明的地块（贴图每个像素 alpha=255，或斜坡地块里完全不透明的那半边，tools/occ/opaque_tex.gd 预先列出，
## 不旋转、无材质、自己和上层透明度都是 1）拼起来能不能盖满整个屏幕（按像素中心算，四边各多留 1 像素）；盖满时把所有远景层（layer < 0 的 CanvasLayer，
## 一律画在主画布之前）下的节点在渲染服务器里设成不画。只改渲染服务器的可见性，节点自己的 visible 不变，粒子照常模拟，盖不满时原样恢复，画面逐像素不变。
## 默认开；工程设置 u/occlusion_cull=false 或跑测 cfg occ=0 关；occ_force 给开关轮换用（-1 自动、0 关、1 开）。
var occ_force := -1
var occ_hidden := false
var occ_stats := [0, 0]   # [盖满的帧数, 检查的帧数]
var _occ_tex := {}
var _occ_nodes: Array = []
var _occ_layers: Array = []
var _occ_off: Array = []
var _occ_on := true
var _occ_cfg := true

func occ_on() -> bool:
	if occ_force >= 0:
		return occ_force == 1
	if _occ_cfg:
		_occ_cfg = false
		_occ_on = ProjectSettings.get_setting("u/occlusion_cull", true)
		var b = get_node_or_null("/root/Bench")
		if b != null and str(b.Cfg.get("occ", "1")) == "0":
			_occ_on = false
	return _occ_on

func _occ_init() -> void:
	var fa := FileAccess.open("res://converted/opaque_textures.json", FileAccess.READ)
	if fa != null:
		var d: Dictionary = JSON.parse_string(fa.get_as_text())
		for f in d:
			var v = d[f]
			if v is Array:
				var rr: Array = []
				for q in v:
					rr.append(Rect2(q[0], q[1], q[2], q[3]))
				_occ_tex[f] = rr
			else:
				_occ_tex[f] = null
	RenderingServer.frame_pre_draw.connect(_occ_update)
	RenderingServer.frame_pre_draw.connect(_anim_jump_check)

## u_animator 屏幕外不推进动画（EXP-0078 p14）的兜底：检测范围只比图大一圈（至少 128 像素），镜头一帧跳得比这还远
## （跑测把卡住的角色挪过去、掉下去拉回来）时，进屏幕的图来不及被检测到。镜头一帧移动超过 ANIM_JUMP 世界像素时，
## 在画之前把所有欠着时间的动画补齐。anim_owing：欠着时间的 UAnimator → true
const ANIM_JUMP := 64.0
var anim_owing := {}
var _anim_ct := Transform2D()

func _anim_jump_check() -> void:
	var ct := get_viewport().canvas_transform
	var sc := ct.get_scale().x
	var jump := sc > 0.0 and (ct.origin - _anim_ct.origin).length() / sc > ANIM_JUMP
	_anim_ct = ct
	if jump and not anim_owing.is_empty():
		for a in anim_owing.keys():
			if is_instance_valid(a):
				a.flush_all()
		anim_owing.clear()

func _occ_add(n: Node) -> void:
	if n is CanvasLayer:
		if n.layer < 0:
			_occ_layers.append(n)
	elif (n is Sprite2D or n is NinePatchRect) and n.texture != null and _occ_tex.has(n.texture.resource_path):
		_occ_nodes.append(n)

## 节点画在主画布、可见、不旋转时，把它完全不透明的部分在屏幕上的矩形加进 out（透明度另查 _occ_opaque）。
## 整张不透明的贴图是整个矩形；斜坡地块是 opaque_tex.gd 切好的阶梯矩形，只认不裁区域、不分帧的 Sprite2D（翻转时跟着翻）
func _occ_rects(n: CanvasItem, out: Array) -> void:
	if n.material != null or not n.is_visible_in_tree() or n.get_canvas_layer_node() != null:
		return
	if n.texture == null or not _occ_tex.has(n.texture.resource_path):
		return   # 运行中换了贴图
	var part = _occ_tex[n.texture.resource_path]
	var lr: Rect2
	if n is Sprite2D:
		if part != null and (n.region_enabled or n.hframes > 1 or n.vframes > 1):
			return
		lr = n.get_rect()
	else:
		if not n.draw_center or part != null:
			return
		lr = Rect2(Vector2.ZERO, n.size)
	var t: Transform2D = n.get_global_transform_with_canvas()
	if absf(t.x.y) > 1e-5 or absf(t.y.x) > 1e-5:
		return
	if part == null:
		out.append((t * lr).abs())
		return
	var ts: Vector2 = n.texture.get_size()
	var k := lr.size / ts
	for q in part:
		var x: float = ts.x - q.end.x if n.flip_h else q.position.x
		var y: float = ts.y - q.end.y if n.flip_v else q.position.y
		out.append((t * Rect2(lr.position + Vector2(x, y) * k, q.size * k)).abs())

## 屏幕像素坐标（窗口拉伸后的）下的屏幕矩形，四边各多 1 像素
func _occ_screen() -> Rect2:
	var vp := get_viewport()
	return (vp.get_final_transform() * vp.get_visible_rect()).abs().grow(1.0)

## 挡板换成屏幕像素坐标、四边各缩 OCC_SHRINK 像素，再换成它盖住的像素中心范围（像素 i 的中心是 i+0.5，光栅化只看中心落没落在里面）：
## 相邻地块的位置是浮点数，接缝处常有 0.004 像素这样的缝，不按像素中心算会一直判"没盖满"；缝里没有像素中心就不会漏出底下的东西
const OCC_SHRINK := 0.01
## 先算屏幕上的部分、再查透明度（往上逐级查父节点）：屏幕外的地块（几百个里大多数）不用查透明度（EXP-0078 p14）
func _occ_collect(n: CanvasItem, scr: Rect2, rs: Array, ft: Transform2D) -> void:
	var tmp: Array = []
	_occ_rects(n, tmp)
	if tmp.is_empty():
		return
	var got: Array = []
	for r in tmp:
		var q: Rect2 = (ft * r).abs().grow(-OCC_SHRINK)
		var x0 := ceilf(q.position.x - 0.5); var x1 := ceilf(q.end.x - 0.5)
		var y0 := ceilf(q.position.y - 0.5); var y1 := ceilf(q.end.y - 0.5)
		if x1 > x0 and y1 > y0:
			var pr := Rect2(x0, y0, x1 - x0, y1 - y0)
			if pr.intersects(scr):
				got.append(pr.intersection(scr))
	if not got.is_empty() and _occ_opaque(n):
		rs.append_array(got)

## 自己和上层的透明度都是 1、不裁子节点
static func _occ_opaque(n: CanvasItem) -> bool:
	if n.self_modulate.a < 1.0 or n.clip_children != CanvasItem.CLIP_CHILDREN_DISABLED:
		return false
	var c: Node = n
	while c is CanvasItem:
		if c.modulate.a < 1.0:
			return false
		c = c.get_parent()
	return true

## 没藏时（绝大多数时间：只有开场竖井这类地方盖得满）每 OCC_EVERY 帧才查一次。晚几帧藏只是少省几帧 GPU，画面不变；
## 藏着时每帧都查，一盖不满当帧就恢复。A15 跑测里 39 个 10 秒窗口只有 3 个盖满过，每帧全查本机要 1.4 毫秒（EXP-0078 p14 剖析）。
## 开关轮换 / 逐像素对比（occ_force ≥ 0）时每帧查，测试照旧
const OCC_EVERY := 6
var _occ_wait := 0

func _occ_update() -> void:
	var want := false
	if occ_on() and not _occ_layers.is_empty():
		if occ_force < 0 and not occ_hidden and _occ_wait > 0:
			_occ_wait -= 1
			return
		var scr := _occ_screen()
		var ft := get_viewport().get_final_transform()
		var rs: Array = []
		var i := 0
		while i < _occ_nodes.size():
			var n = _occ_nodes[i]
			if not is_instance_valid(n) or not n.is_inside_tree():
				_occ_nodes.remove_at(i)
				continue
			i += 1
			_occ_collect(n, scr, rs, ft)
		want = _occ_covers(scr, rs)
		occ_stats[1] += 1
		if want:
			occ_stats[0] += 1
		else:
			_occ_wait = OCC_EVERY - 1
	if occ_force == 2:
		want = true   # 排查用：不管盖没盖满都藏（bench ab_occ_all=1）
	if want:
		_occ_hide()
	elif occ_hidden:
		_occ_show()

## 一组轴对齐矩形的并集是否盖满 scr：按所有竖边切成竖条，每条里把盖住整条宽的矩形的纵向区间合并，看能否从上连到下
static func _occ_covers(scr: Rect2, rs: Array, miss: Array = []) -> bool:
	if rs.is_empty():
		miss.append(scr.get_center())
		return false
	var xs := PackedFloat32Array([scr.position.x, scr.end.x])
	for r in rs:
		xs.append(r.position.x)
		xs.append(r.end.x)
	xs.sort()
	var x0 := scr.position.x
	for x1 in xs:
		if x1 - x0 < 1e-3:
			continue
		var mid := (x0 + x1) * 0.5
		var iv: Array = []
		for r in rs:
			if r.position.x < mid and r.end.x > mid:
				iv.append(Vector2(r.position.y, r.end.y))
		if iv.is_empty():
			miss.append(Vector2(mid, scr.get_center().y))
			return false
		iv.sort_custom(func(a, b): return a.x < b.x)
		var y := scr.position.y
		for v in iv:
			if v.x > y + 1e-3:
				miss.append(Vector2(mid, (y + v.x) * 0.5))
				return false
			y = maxf(y, v.y)
		if y < scr.end.y - 1e-3:
			miss.append(Vector2(mid, (y + scr.end.y) * 0.5))
			return false
		x0 = x1
	return true

## 排查用（bench occ_dump）：这一帧哪一点没盖住、屏幕上盖着这一点的都是什么节点
func occ_dump() -> Array:
	var scr := _occ_screen()
	var rs: Array = []
	for n in _occ_nodes:
		if is_instance_valid(n) and n.is_inside_tree():
			_occ_collect(n, scr, rs, get_viewport().get_final_transform())
	var miss: Array = []
	var ok := _occ_covers(scr, rs, miss)
	var out := ["covered=%s rects=%d miss=%s" % [ok, rs.size(), str(miss)]]
	if miss.is_empty():
		return out
	var pt: Vector2 = get_viewport().get_final_transform().affine_inverse() * miss[0]
	for n in get_tree().root.find_children("*", "CanvasItem", true, false):
		if not (n is Node2D or n is Control) or not n.is_visible_in_tree():
			continue
		var cl = n.get_canvas_layer_node()
		if cl != null and cl.layer >= 0:
			continue
		var lr := Rect2()
		if n is Sprite2D:
			lr = n.get_rect()
		elif n is Control:
			lr = Rect2(Vector2.ZERO, n.size)
		elif n is Polygon2D:
			var pts: PackedVector2Array = n.polygon
			if pts.size() > 0:
				lr = Rect2(pts[0], Vector2.ZERO)
				for q in pts:
					lr = lr.expand(q)
		elif n.has_method("get_rect"):
			lr = n.get_rect()
		else:
			continue
		var r: Rect2 = (n.get_global_transform_with_canvas() * lr).abs()
		if r.intersects(Rect2(pt - Vector2(160, 160), Vector2(320, 320))):
			var tex = n.get("texture")
			out.append("L=%s %s %s z=%d tex=%s opq=%s rect=%s mod=%s mat=%s" % [str(cl.layer) if cl != null else "main", n.get_class(), str(n.get_path()).right(70), n.z_index, tex.resource_path if tex != null else "-", _occ_tex.has(tex.resource_path) if tex != null else false, str(r), str(n.modulate) + "/" + str(n.self_modulate), n.material != null])
	return out

func _occ_hide() -> void:
	occ_hidden = true
	var i := 0
	while i < _occ_layers.size():
		var L = _occ_layers[i]
		if not is_instance_valid(L) or not L.is_inside_tree():
			_occ_layers.remove_at(i)
			continue
		i += 1
		for c in L.get_children():
			if c is CanvasItem and not _occ_off.has(c):
				_occ_off.append(c)
				RenderingServer.canvas_item_set_visible(c.get_canvas_item(), false)

func _occ_show() -> void:
	occ_hidden = false
	for c in _occ_off:
		if is_instance_valid(c):
			RenderingServer.canvas_item_set_visible(c.get_canvas_item(), c.visible)
	_occ_off.clear()

# ---------------- Start 队列 ----------------
# Unity：场景里（和上一帧新建）的物体，Start 都在下一个 FixedUpdate / 物理步之前调完。
# Godot 一帧里先跑物理步再跑 _process，原来 Start 等到第一次 _process / _physics_process 才调：
# 场景刚加载那一帧间隔大，会先跑满 17 个物理步（0.34 秒）GameManager.Start → Init → EndGame 才把 timeScale 设成 0，
# 角色在开始界面就已经往下掉了 0.9（EXP-0078 阶段 7 trace：开跑时 Unity y=12.59、vy=0，Godot y=11.69、vy=-5.0）。
# 这里 UB 唤醒时排进队列，U 在每个物理帧 / 渲染帧最前面（优先级 -1000）把队列里的 Start 调完。
var _start_q: Array = []

func queue_start(b: Node) -> void:
	_start_q.append(b)

func _flush_starts() -> void:
	while not _start_q.is_empty():
		var q: Array = _start_q
		_start_q = []
		for b in q:
			if is_instance_valid(b) and b.is_inside_tree():
				b._ensure_start()

func _physics_process(_d: float) -> void:
	_flush_starts()

func _process(d: float) -> void:
	if _phys_held:
		_phys_held = false
		PhysicsServer2D.set_active(true)
	_flush_starts()
	var now := Time.get_ticks_usec()
	unscaled_delta = fixed_step if fixed_step > 0.0 else min((now - _last_us) / 1e6, 1.0)   # Unity 的 unscaledDeltaTime 不限；这里只防挂起后的超大值
	_last_us = now
	delta = d
	time += d
	frame += 1
	_poll_input()

# ---------------- LateUpdate ----------------
var _late_q: Array = []
var _late_runner: Node

class _LateRunner extends Node:
	var u
	func _ready() -> void:
		process_mode = Node.PROCESS_MODE_ALWAYS
		process_priority = 100000
	func _process(_d: float) -> void:
		var q: Array = u._late_q
		u._late_q = []
		for b in q:
			if is_instance_valid(b):
				b.call("LateUpdate")

func late(b: Node) -> void:
	_late_q.append(b)

# ---------------- GetComponent ----------------

## GetComponent<T>()：节点本身或它的组件子节点里第一个是 T 的
static func comp(n: Node, t) -> Node:
	if n == null:
		return null
	if is_instance_of(n, t):
		return n
	for c in n.get_children():
		if c.has_meta("ucomp") and is_instance_of(c, t):
			return c
	return null

static func comp_in_parent(n: Node, t) -> Node:
	while n != null:
		var c := comp(n, t)
		if c != null:
			return c
		n = n.get_parent()
	return null

static func comp_in_children(n: Node, t) -> Node:
	var c := comp(n, t)
	if c != null:
		return c
	for ch in n.get_children():
		if ch.has_meta("ucomp"):
			continue
		c = comp_in_children(ch, t)
		if c != null:
			return c
	return null

static func comps_in_children(n: Node, t, out: Array = []) -> Array:
	for ch in n.get_children():
		if ch.has_meta("ucomp") and is_instance_of(ch, t):
			out.append(ch)
		elif not ch.has_meta("ucomp"):
			comps_in_children(ch, t, out)
	return out

## 碰撞体节点 → 它代表的 GameObject 节点（碰撞体子节点 / 触发器子节点都往上找）
static func go_of(n: Node) -> Node:
	while n != null and n.has_meta("ushape"):
		n = n.get_parent()
	if n != null and n.has_meta("utrig_of"):
		return n.get_parent()
	return n

static func compare_tag(n: Node, tag: String) -> bool:
	return n != null and n.is_in_group("tag:" + tag)

## 物体（或碰撞体）的 Unity 层号
static func layer_of(n: Node) -> int:
	while n != null:
		if n.has_meta("ulayer"):
			return int(n.get_meta("ulayer"))
		n = n.get_parent()
	return 0

# ---------------- SetActive ----------------

## 物体在层级里是不是激活的（自己和所有祖先都没被 SetActive(false)）
static func active_h(n: Node) -> bool:
	while n != null:
		if n.get_meta("uinactive", false):
			return false
		n = n.get_parent()
	return true

static func active(n: Node) -> bool:
	return not n.get_meta("uinactive", false)

## GameObject.SetActive：隐藏 + 停处理 + 移出物理（CollisionObject2D 默认 disable_mode = 移除），
## 再给子树里的组件补 Awake / OnEnable / OnDisable
static func set_active(n: Node, on: bool) -> void:
	if n == null or active(n) == on:
		return
	var was := active_h(n)
	if n is CanvasItem:
		n.visible = on
	elif n is CanvasLayer:
		n.visible = on
	n.process_mode = Node.PROCESS_MODE_INHERIT if on else Node.PROCESS_MODE_DISABLED
	n.set_meta("uinactive", not on)
	var now := active_h(n)
	if now and not was:
		_walk_activate(n, true)
	elif was and not now:
		_walk_activate(n, false)

static func _walk_activate(n: Node, on: bool) -> void:
	for c in n.get_children():
		if c.has_meta("ucomp"):
			if c.has_method("_u_activate"):
				if on:
					c._u_activate()
				else:
					c._u_deactivate()
		elif not c.get_meta("uinactive", false):
			_walk_activate(c, on)

# ---------------- 实例化 / 销毁 ----------------

## Instantiate(prefab, position)：加到 parent（默认当前场景根）下，位置是 Unity 世界坐标
func instantiate(ps: PackedScene, at = null, parent: Node = null) -> Node:
	var n := ps.instantiate()
	if at != null and n is Node2D:
		n.position = g(at)
	if parent == null:
		parent = get_tree().current_scene
	if not parent.is_node_ready():
		# 父节点还在 _ready 链里（场景刚加载、Awake 里实例化，比如对象池预生成）：Godot 不让这时 add_child，推迟到这一帧末尾。
		# 位置先按父节点局部坐标放（这种情况父节点都在原点附近，之后 SpawnFromPool 会重新设位置）
		parent.add_child.call_deferred(n)
		return n
	parent.add_child(n)
	if at != null and n is Node2D:
		n.global_position = g(at)
		if n is RigidBody2D:
			n.reset_physics_interpolation()
	return n

## Destroy(obj, t)
func destroy(n: Node, t := 0.0) -> void:
	if n == null or not is_instance_valid(n):
		return
	if t <= 0.0:
		n.queue_free()
		return
	await wait(t)
	if is_instance_valid(n):
		n.queue_free()

## 远景深度 z 对应的视差层（和转换工具 scene_conv.py 里同一个公式：Unity 透视远景相机 FOV 60、在 z=-10，
## 前景正交 9 → 缩放系数 9 / (tan30° × (z+10))）。运行时生成的背景块放进去。z = 0 返回场景根。
var _px_layers := {}

func px_layer(z: float) -> Node:
	var root := get_tree().current_scene
	if abs(z) < 1e-3:
		return root
	if _px_layers.has(z) and is_instance_valid(_px_layers[z]):
		return _px_layers[z]
	var dd := z + 10.0
	var k := 9.0 / (tan(deg_to_rad(30.0)) * dd) if dd > 0.1 else 1.0
	var L := CanvasLayer.new()
	L.name = "px_%d" % int(round(z))
	L.layer = -100 + clampi(-int(round(z)), -90, 90)
	L.follow_viewport_enabled = true
	L.follow_viewport_scale = k
	root.add_child(L)
	_px_layers[z] = L
	return L

## SetParent(parent, worldPositionStays = true)
static func set_parent(n: Node, p: Node) -> void:
	if n.get_parent() == p:
		return
	var gt = n.global_transform if n is Node2D else null
	n.get_parent().remove_child(n)
	p.add_child(n)
	if gt != null:
		n.global_transform = gt

# ---------------- 协程等待 ----------------

## WaitForSeconds（受 time_scale 影响）和 WaitForSecondsRealtime
func wait(s: float) -> Signal:
	return get_tree().create_timer(s, false, false, false).timeout

func wait_realtime(s: float) -> Signal:
	return get_tree().create_timer(s, true, false, true).timeout

## yield return null（等一帧）
func next_frame() -> Signal:
	return get_tree().process_frame

# ---------------- 碰撞体 ----------------

## Collider2D.bounds（Unity 单位，Rect2.position = min，y 向上）
static func bounds(sh: CollisionShape2D) -> Rect2:
	if sh == null or sh.shape == null:
		return Rect2()
	var r: Rect2 = sh.shape.get_rect()
	var t: Transform2D = sh.global_transform
	var pts := [t * r.position, t * Vector2(r.end.x, r.position.y), t * r.end, t * Vector2(r.position.x, r.end.y)]
	var mn: Vector2 = pts[0]
	var mx: Vector2 = pts[0]
	for p in pts:
		mn = mn.min(p)
		mx = mx.max(p)
	var a := u(mn)
	var b := u(mx)
	return Rect2(Vector2(a.x, b.y), Vector2(b.x - a.x, a.y - b.y))

static func is_trigger(sh: Node) -> bool:
	return sh != null and (sh.has_meta("utrigger_shape") or sh.get_parent() is Area2D)

## Collider2D.enabled
static func set_collider_enabled(sh: Node, on: bool) -> void:
	if sh is CollisionShape2D or sh is CollisionPolygon2D:
		sh.set_deferred("disabled", not on)

static func collider_enabled(sh: Node) -> bool:
	return sh != null and not sh.disabled

## Rigidbody2D.simulated：关 = 冻结成运动学体 + 清碰撞层（转换工具把原层存在 usim_layer / usim_mask 里）
static func set_simulated(b: Node, on: bool) -> void:
	if not (b is CollisionObject2D):
		return
	if not b.has_meta("usim_layer"):
		b.set_meta("usim_layer", b.collision_layer)
		b.set_meta("usim_mask", b.collision_mask)
	# 碰撞回调里（物理服务器正在发查询结果）不能改刚体模式，只能延到这一帧末尾；层可以直接改
	var defer := Engine.is_in_physics_frame()
	if on:
		b.collision_layer = b.get_meta("usim_layer")
		b.collision_mask = b.get_meta("usim_mask")
		if b is RigidBody2D:
			if defer:
				b.set_deferred("freeze", false)
			else:
				b.freeze = false
	else:
		b.collision_layer = 0
		b.collision_mask = 0
		if b is RigidBody2D:
			b.freeze_mode = RigidBody2D.FREEZE_MODE_KINEMATIC
			if defer:
				b.set_deferred("freeze", true)
			else:
				b.freeze = true
	b.set_meta("usimulated", on)

static func simulated(b: Node) -> bool:
	return b.get_meta("usimulated", true)

## Rigidbody2D.AddForce(f, Impulse)
static func add_impulse(b: RigidBody2D, f: Vector2) -> void:
	b.apply_central_impulse(Vector2(f.x, -f.y) * PPU)

# ---------------- 射线 / 重叠查询 ----------------

## 层号列表 → 掩码（LayerMask.GetMask）
static func mask(layers: Array) -> int:
	var m := 0
	for l in layers:
		m |= 1 << int(l)
	return m

## Physics2D.Raycast：返回 {point, normal, collider(碰撞体节点), go, distance}，没打到返回空字典。
## Unity 工程设置 queriesHitTriggers = 1、queriesStartInColliders = 1，所以默认含触发器、起点在碰撞体里也算打到。
func raycast(origin: Vector2, dir: Vector2, dist: float, layer_mask: int, triggers := true, exclude: Array = []) -> Dictionary:
	var space := get_viewport().world_2d.direct_space_state
	var q := PhysicsRayQueryParameters2D.create(g(origin), g(origin + dir.normalized() * dist), layer_mask, exclude)
	q.collide_with_areas = triggers
	q.collide_with_bodies = true
	q.hit_from_inside = true
	var r := space.intersect_ray(q)
	if r.is_empty():
		return {}
	return _hit(r, origin)

## Physics2D.RaycastAll / Raycast(..., results)：沿射线所有命中，近的在前（每次排除已命中的物体再打，最多 16 个）
func raycast_all(origin: Vector2, dir: Vector2, dist: float, layer_mask: int, triggers := true, exclude: Array = []) -> Array:
	var out: Array = []
	var ex: Array = exclude.duplicate()
	for i in 16:
		var space := get_viewport().world_2d.direct_space_state
		var q := PhysicsRayQueryParameters2D.create(g(origin), g(origin + dir.normalized() * dist), layer_mask, ex)
		q.collide_with_areas = triggers
		q.hit_from_inside = true
		var r := space.intersect_ray(q)
		if r.is_empty():
			break
		out.append(_hit(r, origin))
		ex.append(r.rid)
	return out

func _hit(r: Dictionary, origin: Vector2) -> Dictionary:
	var obj: Object = r.collider
	var sh: Node = obj
	if obj is CollisionObject2D:
		var owner_id: int = obj.shape_find_owner(r.shape)
		var o = obj.shape_owner_get_owner(owner_id)
		if o is Node:
			sh = o
	var p := u(r.position)
	return {"point": p, "normal": Vector2(r.normal.x, -r.normal.y), "collider": sh, "body": obj,
		"go": go_of(sh), "distance": p.distance_to(origin)}

## Physics2D.OverlapCircleAll / OverlapBoxAll：返回碰撞体节点数组
func overlap_circle(center: Vector2, radius: float, layer_mask: int) -> Array:
	var s := CircleShape2D.new()
	s.radius = radius * PPU
	return _overlap(s, Transform2D(0, g(center)), layer_mask)

func overlap_box(center: Vector2, size: Vector2, layer_mask: int) -> Array:
	var s := RectangleShape2D.new()
	s.size = size * PPU
	return _overlap(s, Transform2D(0, g(center)), layer_mask)

func _overlap(s: Shape2D, t: Transform2D, layer_mask: int) -> Array:
	var q := PhysicsShapeQueryParameters2D.new()
	q.shape = s
	q.transform = t
	q.collision_mask = layer_mask
	q.collide_with_areas = true
	var out: Array = []
	for r in get_viewport().world_2d.direct_space_state.intersect_shape(q, 32):
		var obj: Object = r.collider
		var sh: Node = obj
		if obj is CollisionObject2D:
			var o = obj.shape_owner_get_owner(obj.shape_find_owner(r.shape))
			if o is Node:
				sh = o
		out.append(sh)
	return out

# ---------------- 物理回调分发（OnCollisionEnter2D / Stay / Exit） ----------------
# Godot 的静态体不报碰撞，只有开了 contact_monitor 的 RigidBody2D 报。这里每个物理帧把所有被监控刚体的接触
# 读出来（带法线），按 Unity 的规则发给双方：法线 = 从对方指向收消息的一方（Unity ContactPoint2D.normal 的约定，
# 原版尖刺用 normal.y < -0.7 判断角色踩在上面、狼牙棒用 normal.y >= 0.8 判断往下砸）。
# 运动学体开了 useFullKinematicContacts（狼牙棒）的，Godot 不报它和静态体的接触，这里每帧用形状查询补上。
var _bodies: Array = []
var _prev := {}  # body_id -> {other_id: other}
const _EMPTY := {}
var _kins: Array = []
var _phys_runner: Node

class _PhysRunner extends Node:
	var u
	func _ready() -> void:
		process_mode = Node.PROCESS_MODE_ALWAYS
		# 在所有脚本的 FixedUpdate 之后、下一步物理之前分发（Unity 是物理步之后马上分发，效果一样：都在下一个 FixedUpdate 之前）
		process_physics_priority = 100000
	func _physics_process(d: float) -> void:
		u.fixed_time += d
		u._collect_contacts()
		u._toi_pass(d)

# ---------------- Rigidbody2D.collisionDetectionMode = Continuous ----------------
# Unity（Box2D）的 Continuous：刚体对静态碰撞体做扫掠 + TOI，这一步会穿进去的话停在接触点、去掉法向速度、切向速度照留，所以高速落地不会陷进地面。
# Godot 的 continuous_cd 只在一步位移超过物体在运动方向尺寸的 30% 才启用（godot_body_pair_2d.cpp 写死），
# 角色（胶囊高 1.41）落地速度 14.5 一步位移 0.29 不够，于是一步陷进地面 0.25：落在两块地砖接缝附近时，Godot 按最小穿透轴把角色往左推，
# 横向速度被清掉（原版 RedCharacter 每帧读物理 vx 做 SmoothDamp 反馈，速度一丢就要重新加速）。EXP-0078 阶段 7 trace 实测的第一个分叉就是这个。
# 这里在每一步物理之前（所有 FixedUpdate 之后）对开了 continuous_cd 的刚体做同样的事：
# 按这一步会走的位移（速度加上本步重力）做一次形状扫掠，碰到静态 / 运动学碰撞体、而且这一步会穿进去超过 1 像素，
# 就把刚体沿法线挪到接触点、去掉朝向表面的法向速度（摩擦按 0、弹性按 0，和本工程所有地面材质一致），切向位移照常交给物理步。
const TOI_SLOP_PX := 1.0
var _toi_bodies: Array = []

var _toi_scanned := false
var _toi_prm: PhysicsTestMotionParameters2D
var _toi_res: PhysicsTestMotionResult2D

func _toi_pass(d: float) -> void:
	if not _toi_scanned:
		# 主场景在 U 连上 node_added 之前就进树了，第一次先把已有的刚体扫一遍
		_toi_scanned = true
		_toi_scan(get_tree().root)
	if _toi_bodies.is_empty():
		return
	var dead := 0
	for b in _toi_bodies:
		if not is_instance_valid(b):
			dead += 1
			continue
		if b.freeze or not b.is_inside_tree() or b.sleeping or b.process_mode == Node.PROCESS_MODE_DISABLED:
			continue
		_toi_body(b, d)
	if dead > 0:
		_toi_bodies = _toi_bodies.filter(func(x): return is_instance_valid(x))

## 主场景在 U 连上 node_added 之前就进树的节点：第一次物理帧把整棵树按「新进树」登记一遍
## （TOI / 外皮，还有接触回调 uwatch、运动学接触 ukin_contacts、触发器 utrigger、粒子碰撞；都有去重，重复登记没事）。
## 原来这里只做 TOI / 外皮，Play.tscn 里的角色 RedRunner（和 7 个布娃娃部件、Ground Check 触发器）一直没登记接触回调，
## 角色撞尖刺 / 锯 / 狼牙棒都收不到 OnCollisionEnter2D，碰不死（EXP-0078 G1 场景测试发现：U._bodies 里只有 20 个金币）。
func _toi_scan(n: Node) -> void:
	_on_node_added(n)
	for c in n.get_children():
		_toi_scan(c)

## 新进树的节点：登记 Continuous 刚体、给方框 / 多边形碰撞体加外皮
func _phys_node(n: Node) -> void:
	if n is RigidBody2D and n.continuous_cd != RigidBody2D.CCD_MODE_DISABLED and not _toi_bodies.has(n):
		_toi_bodies.append(n)
	elif (n is CollisionShape2D or n is CollisionPolygon2D) and n.get_parent() is PhysicsBody2D:
		_skin(n)

# ---------------- 方框 / 多边形碰撞体的外皮（Physics2D Default Contact Offset） ----------------
# Box2D 的多边形（Unity 的 Box / Polygon Collider 2D）都带一层半径 = Default Contact Offset 的圆角外皮，
# 本工程 Physics2DSettings 是 0.01（= 1 像素）；圆和胶囊不带。Godot 的形状没有外皮，
# EXP-0078 阶段 7 trace 实测站在平地上 Godot 比 Unity 低 0.010（3.009 对 3.019），差的就是这层。
# 这里在碰撞体进树时把方框四边各放宽 1 像素、多边形向外圆角偏移 1 像素（按世界尺度算，刚体缩放放在形状上的也对）。
# 只改实体碰撞体（父节点是 PhysicsBody2D），触发器（Area2D）不改。形状资源先复制一份，避免共用资源被放宽两次。
const SKIN_PX := 1.0

func _skin(n: Node) -> void:
	if n.has_meta("u_skin"):
		return
	n.set_meta("u_skin", true)
	var sc: Vector2 = n.global_transform.get_scale().abs()
	if sc.x < 1e-6 or sc.y < 1e-6:
		return
	if n is CollisionShape2D:
		var s: Shape2D = n.shape
		if s is RectangleShape2D:
			s = s.duplicate()
			s.size += Vector2(2.0 * SKIN_PX / sc.x, 2.0 * SKIN_PX / sc.y)
			n.shape = s
		elif s is ConvexPolygonShape2D:
			var pts := _skin_poly(s.points, sc)
			if pts.size() >= 3:
				s = s.duplicate()
				s.points = pts
				n.shape = s
	elif n.build_mode == CollisionPolygon2D.BUILD_SOLIDS:
		var pts := _skin_poly(n.polygon, sc)
		if pts.size() >= 3:
			n.polygon = pts

static func _skin_poly(pts: PackedVector2Array, sc: Vector2) -> PackedVector2Array:
	var w := PackedVector2Array()
	for q in pts:
		w.append(q * sc)
	var r := Geometry2D.offset_polygon(w, SKIN_PX, Geometry2D.JOIN_ROUND)
	var out := PackedVector2Array()
	if r.size() != 1:
		return out
	for q in r[0]:
		out.append(q / sc)
	return out

func _toi_body(b: RigidBody2D, d: float) -> void:
	var rid := b.get_rid()
	var st := PhysicsServer2D.body_get_direct_state(rid)
	if st == null:
		return
	var v: Vector2 = st.linear_velocity + st.total_gravity * d
	var motion := v * d
	if motion.length() < TOI_SLOP_PX:
		return
	# 参数 / 结果对象复用（原来每步每个刚体各 new 一个）
	if _toi_prm == null:
		_toi_prm = PhysicsTestMotionParameters2D.new()
		_toi_res = PhysicsTestMotionResult2D.new()
	var prm := _toi_prm
	prm.from = st.transform
	prm.motion = motion
	var res := _toi_res
	if not PhysicsServer2D.body_test_motion(rid, prm, res):
		return
	var c := res.get_collider()
	if not (c is StaticBody2D or (c is RigidBody2D and c.freeze)):
		return
	var n := res.get_collision_normal()
	if res.get_travel().dot(n) >= 0.0:
		# 已经贴着 / 陷进表面（扫掠先往外推）：交给物理步的接触求解，Box2D 的 TOI 也只管这一步之前还没碰上的。
		# 不跳过的话站着不动时每步都被挪回「刚好贴着」、速度清零，下一步物理找不到接触，vy 一直是 −g·dt（EXP-0078 阶段 7 probe 卡住）
		return
	var vn := st.linear_velocity.dot(n)
	var into := -motion.dot(n) * (1.0 - res.get_collision_safe_fraction())
	if vn >= 0.0 or into <= TOI_SLOP_PX:
		return
	var t := st.transform
	t.origin += n * res.get_travel().dot(n)
	# 和 set_pos 一样节点和服务器两边都设（只设服务器的话，本帧节点有过变换通知会在物理步前把旧位置推回服务器，实测被覆盖）
	b.global_transform = t
	PhysicsServer2D.body_set_state(rid, PhysicsServer2D.BODY_STATE_TRANSFORM, t)
	st.linear_velocity -= n * vn

func watch(b: RigidBody2D) -> void:
	b.contact_monitor = true
	b.max_contacts_reported = max(b.max_contacts_reported, 8)
	_bodies.append(b)

## Physics2D.IgnoreCollision（Godot 的碰撞例外是按物体算的）
func ignore_collision(a: Node, b: Node, on: bool) -> void:
	a = _body_of(a)
	b = _body_of(b)
	if a is PhysicsBody2D and b is PhysicsBody2D:
		if on:
			a.add_collision_exception_with(b)
		else:
			a.remove_collision_exception_with(b)

static func _body_of(n: Node) -> Node:
	while n != null and not (n is CollisionObject2D):
		n = n.get_parent()
	return n

## EXP-0078 第十七轮：每帧几十个刚体大多没有接触，这时（本帧没接触、上一帧也没有）不建字典、不走 _diff，直接跳过；
## 已删除的刚体只在真有删除时才重建列表。发出的回调和顺序都不变。
func _collect_contacts() -> void:
	var dead := 0
	for b in _bodies:
		if not is_instance_valid(b):
			dead += 1
			continue
		var id: int = b.get_instance_id()
		var st: PhysicsDirectBodyState2D = null
		var cnt := 0
		if b.is_inside_tree() and b.can_process() and not b.freeze:
			st = PhysicsServer2D.body_get_direct_state(b.get_rid())
			if st:
				cnt = st.get_contact_count()
		if cnt == 0 and _prev.get(id, _EMPTY).is_empty():
			continue
		var cur := {}
		var contacts := {}
		if cnt > 0:
			for i in cnt:
				var o = st.get_contact_collider_object(i)
				if o == null or not (o is Node):
					continue
				var oid: int = o.get_instance_id()
				cur[oid] = o
				if not contacts.has(oid):
					contacts[oid] = []
				var nrm := st.get_contact_local_normal(i)
				contacts[oid].append({"point": u(st.get_contact_collider_position(i)), "normal": Vector2(nrm.x, -nrm.y)})
		_diff(b, id, cur, contacts)
	if dead > 0:
		_bodies = _bodies.filter(func(x): return is_instance_valid(x))
	dead = 0
	for k in _kins:
		if not is_instance_valid(k):
			dead += 1
			continue
		_kin_contacts(k)
	if dead > 0:
		_kins = _kins.filter(func(x): return is_instance_valid(x))

func _diff(b: Node, id: int, cur: Dictionary, contacts: Dictionary) -> void:
	var prev: Dictionary = _prev.get(id, {})
	for oid in cur:
		var ev := "OnCollisionStay2D" if prev.has(oid) else "OnCollisionEnter2D"
		_send(b, cur[oid], ev, contacts[oid])
	for oid in prev:
		if not cur.has(oid) and is_instance_valid(prev[oid]):
			_send(b, prev[oid], "OnCollisionExit2D", [])
	_prev[id] = cur

func _kin_contacts(k: CollisionObject2D) -> void:
	var id := k.get_instance_id()
	var cur := {}
	var contacts := {}
	if k.is_inside_tree() and k.can_process() and k.collision_layer != 0:
		var space := get_viewport().world_2d.direct_space_state
		for owner_id in k.get_shape_owners():
			var sh = k.shape_owner_get_owner(owner_id)
			if sh.disabled:
				continue
			var shapes: Array = []
			if sh is CollisionShape2D and sh.shape != null:
				shapes = [sh.shape]
			elif sh is CollisionPolygon2D:
				shapes = _kin_poly_shapes(sh)
			# 查询参数按形状缓存在碰撞体节点上（原来每帧每个形状 new 一个），每帧只更新位置和掩码
			var qs: Array = sh.get_meta("u_kq", [])
			if qs.size() != shapes.size():
				qs = []
				for shp in shapes:
					var nq := PhysicsShapeQueryParameters2D.new()
					nq.margin = 1.0
					nq.exclude = [k.get_rid()]
					qs.append(nq)
				sh.set_meta("u_kq", qs)
			for si in shapes.size():
				var q: PhysicsShapeQueryParameters2D = qs[si]
				if q.shape != shapes[si]:
					q.shape = shapes[si]
				q.transform = sh.global_transform
				q.collision_mask = k.collision_mask
				for r in space.intersect_shape(q, 8):
					var o = r.collider
					# 刚体那边已经报过（会代发给这边），这里只补静态体 / 运动学体
					if o == null or (o is RigidBody2D and o.contact_monitor):
						continue
					var oid: int = o.get_instance_id()
					if cur.has(oid):
						continue
					var info := space.get_rest_info(q)
					var nrm: Vector2 = info.get("normal", Vector2.UP)
					var pt: Vector2 = info.get("point", sh.global_position)
					cur[oid] = o
					contacts[oid] = [{"point": u(pt), "normal": Vector2(nrm.x, -nrm.y)}]
	var prev: Dictionary = _prev.get(id, {})
	for oid in cur:
		var ev := "OnCollisionStay2D" if prev.has(oid) else "OnCollisionEnter2D"
		_dispatch(go_of(k), ev, {"collider": go_of(cur[oid]), "gameObject": go_of(cur[oid]), "contacts": contacts[oid]})
	for oid in prev:
		if not cur.has(oid) and is_instance_valid(prev[oid]):
			_dispatch(go_of(k), "OnCollisionExit2D", {"collider": go_of(prev[oid]), "gameObject": go_of(prev[oid]), "contacts": []})
	_prev[id] = cur

## 多边形碰撞体（狼牙棒是 PolygonCollider2D）没有现成的 Shape2D 给形状查询用：按多边形切成凸块，缓存在节点上。
## 原来只认 CollisionShape2D，狼牙棒砸地面收不到 OnCollisionEnter2D，没有砸地声和粒子（EXP-0078 G1 场景测试发现）。
static func _kin_poly_shapes(cp: CollisionPolygon2D) -> Array:
	if cp.has_meta("u_kshapes"):
		return cp.get_meta("u_kshapes")
	var out: Array = []
	if cp.polygon.size() >= 3:
		for part in Geometry2D.decompose_polygon_in_convex(cp.polygon):
			var c := ConvexPolygonShape2D.new()
			c.points = part
			out.append(c)
	cp.set_meta("u_kshapes", out)
	return out

func _send(b: Node, o: Node, ev: String, contacts: Array) -> void:
	var go_b := go_of(b)
	var go_o := go_of(o)
	_dispatch(go_b, ev, {"collider": go_o, "gameObject": go_o, "contacts": contacts})
	# 对方如果没有被监控（静态体 / 运动学体），由这边代发，法线取反
	if not (o is RigidBody2D and o.contact_monitor):
		var inv: Array = []
		for c in contacts:
			inv.append({"point": c.point, "normal": -c.normal})
		_dispatch(go_o, ev, {"collider": go_b, "gameObject": go_b, "contacts": inv})

static func _dispatch(go: Node, fn: String, arg) -> void:
	if go == null or not is_instance_valid(go):
		return
	for c in go.get_children():
		if c.has_meta("ucomp") and c.has_method(fn) and is_instance_valid(c):
			if c.has_method("_u_activate") and not c._awoken:
				continue
			c.call(fn, arg)

## 触发器：转换工具给每个 Area2D 打了 utrigger 元数据，这里统一接信号，发 OnTriggerEnter2D / Exit2D 给双方
func hook_trigger(a: Area2D) -> void:
	a.body_entered.connect(func(o): _trig(a, o, "OnTriggerEnter2D"))
	a.body_exited.connect(func(o): _trig(a, o, "OnTriggerExit2D"))
	a.area_entered.connect(func(o): _trig(a, o, "OnTriggerEnter2D"))
	a.area_exited.connect(func(o): _trig(a, o, "OnTriggerExit2D"))

func _trig(a: Area2D, o: Node, fn: String) -> void:
	if not is_instance_valid(a) or not is_instance_valid(o):
		return
	_dispatch(go_of(a), fn, go_of(o))
	# 对方是 Area2D 时它自己也会收到信号；不是 Area2D（刚体 / 静态体）时由这边代发
	if not (o is Area2D):
		_dispatch(go_of(o), fn, go_of(a))

# ---------------- 粒子（ParticleSystem.Play / Stop / Emit） ----------------

## 带碰撞的粒子交给脚本模拟（见 u_ps_collide.gd）；第一次用到时挂上。
## EXP-0078 第十七轮：引擎分支里有逐行对照的 C++ 版（UPsCollide），引擎里有这个类、u/ps_native 没关（跑测 cfg ps_native=0/1 可覆盖）时用它
static var _ps_native := -1

static func ps_use_native() -> bool:
	if _ps_native < 0:
		_ps_native = 1 if ClassDB.class_exists("UPsCollide") and ProjectSettings.get_setting("u/ps_native", true) else 0
		var b = (Engine.get_main_loop() as SceneTree).root.get_node_or_null("Bench")
		if b != null and str(b.Cfg.get("ps_native", "")) in ["0", "1"]:
			_ps_native = 1 if str(b.Cfg.ps_native) == "1" and ClassDB.class_exists("UPsCollide") else 0
	return _ps_native == 1

static func ps_sim(p: Node) -> Node:
	if not is_instance_valid(p):
		return null
	if p.has_meta("usim") and is_instance_valid(p.get_meta("usim")):
		return p.get_meta("usim")
	var s = ClassDB.instantiate("UPsCollide") if ps_use_native() else preload("res://scripts/u/u_ps_collide.gd").new()
	s.name = "UPsCollide"
	s.setup(p)
	p.set_meta("usim", s)
	p.add_child(s)
	return s

static func ps_play(p: Node) -> void:
	if p is CPUParticles2D and p.has_meta("ucollide"):
		ps_sim(p).play()
	elif p is CPUParticles2D:
		if p.one_shot:
			p.restart()
		p.emitting = true
	for c in p.get_children():
		if c is CPUParticles2D:
			ps_play(c)

static func ps_stop(p: Node) -> void:
	if p is CPUParticles2D and p.has_meta("ucollide"):
		ps_sim(p).stop()
	elif p is CPUParticles2D:
		p.emitting = false

## Emit(n)：CPUParticles2D 没有单个发射的接口；开一小段时间（n / 速率）再关
func ps_emit(p: CPUParticles2D, n: int) -> void:
	if p.has_meta("ucollide"):
		ps_sim(p).emit(n)
		return
	if p.emitting:
		return
	p.emitting = true
	var rate := float(p.amount) / maxf(p.lifetime, 0.01)
	await wait(float(n) / max(rate, 1.0))
	if is_instance_valid(p) and p.has_meta("ucomp"):
		p.emitting = false

static func ps_duration(p: Node) -> float:
	return float(p.get_meta("uduration", 1.0))

# ---------------- 输入（CrossPlatformInputManager.GetAxis / GetButtonDown，按 InputManager.asset 的键位） ----------------
const _BUTTONS := {
	"Jump": [KEY_SPACE, KEY_UP, KEY_W],
	"Fire": [KEY_CTRL, -1],
	"Guard": [KEY_SHIFT],
	"Roll": [KEY_SHIFT, KEY_S],
	"Cancel": [KEY_ESCAPE],
	"Submit": [KEY_ENTER, KEY_SPACE],
}
var _btn_now := {}
var _btn_prev := {}
var _btn_tap := {}

## 让某个按钮在下一次读输入时算"按下了一帧"（安卓返回键 → Cancel，和 Unity 安卓返回键 = Escape 一样）
func tap_button(n: String) -> void:
	_btn_tap[n] = true
var _axis_h := 0.0

func _poll_input() -> void:
	_btn_prev = _btn_now
	_btn_now = {}
	for b in _BUTTONS:
		var on := false
		for k in _BUTTONS[b]:
			if k == -1:
				on = on or Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
			elif Input.is_physical_key_pressed(k) or Input.is_key_pressed(k):
				on = true
		if _btn_tap.has(b):
			on = true
		_btn_now[b] = on
	_btn_tap.clear()
	# Horizontal：左右 / A D，Unity 默认 sensitivity 3、gravity 3、snap
	var target := 0.0
	if Input.is_physical_key_pressed(KEY_RIGHT) or Input.is_physical_key_pressed(KEY_D):
		target += 1.0
	if Input.is_physical_key_pressed(KEY_LEFT) or Input.is_physical_key_pressed(KEY_A):
		target -= 1.0
	var dt := unscaled_delta if time_scale == 0.0 else delta
	if target != 0.0 and sign(target) != sign(_axis_h) and _axis_h != 0.0:
		_axis_h = 0.0
	if target == 0.0:
		_axis_h = move_toward(_axis_h, 0.0, 3.0 * dt)
	else:
		_axis_h = move_toward(_axis_h, target, 3.0 * dt)

func get_axis(n: String) -> float:
	return _axis_h if n == "Horizontal" else 0.0

func get_button_down(n: String) -> bool:
	return _btn_now.get(n, false) and not _btn_prev.get(n, false)

func get_button(n: String) -> bool:
	return _btn_now.get(n, false)

# ---------------- 存档（SaveGameFree → ConfigFile） ----------------
const SAVE_PATH := "user://save.cfg"
var _save := ConfigFile.new()

func _load_save() -> void:
	_save.load(SAVE_PATH)

func save_exists(k: String) -> bool:
	return _save.has_section_key("save", k)

func save_load(k: String, def = null):
	return _save.get_value("save", k, def)

func save_store(k: String, v) -> void:
	_save.set_value("save", k, v)
	_save.save(SAVE_PATH)

# ---------------- 声音总开关（AudioListener.volume） ----------------
static func set_listener_volume(v: float) -> void:
	AudioServer.set_bus_volume_db(0, linear_to_db(max(v, 0.0001)))
	AudioServer.set_bus_mute(0, v <= 0.0)

# ---------------- 数学（Vector3.MoveTowards / ClampMagnitude / Mathf.SmoothDamp） ----------------
static func move_towards(a: Vector2, b: Vector2, d: float) -> Vector2:
	var v := b - a
	var l := v.length()
	if l <= d or l == 0.0:
		return b
	return a + v / l * d

static func clamp_magnitude(v: Vector2, m: float) -> Vector2:
	return v.limit_length(m)

## Mathf.SmoothDamp（Unity 源码同一公式）：返回 [新值, 新速度]
static func smooth_damp(cur: float, target: float, vel: float, smooth_time: float, dt: float, max_speed := INF) -> Array:
	smooth_time = max(0.0001, smooth_time)
	var omega := 2.0 / smooth_time
	var x := omega * dt
	var e := 1.0 / (1.0 + x + 0.48 * x * x + 0.235 * x * x * x)
	var change := cur - target
	var orig_to := target
	var max_change := max_speed * smooth_time
	change = clamp(change, -max_change, max_change)
	target = cur - change
	var temp := (vel + omega * change) * dt
	vel = (vel - omega * temp) * e
	var out := target + (change + temp) * e
	if (orig_to - cur > 0.0) == (out > orig_to):
		out = orig_to
		vel = (out - orig_to) / dt if dt > 0 else 0.0
	return [out, vel]

static func smooth_damp_v(cur: Vector2, target: Vector2, vel: Vector2, smooth_time: float, dt: float) -> Array:
	var rx := smooth_damp(cur.x, target.x, vel.x, smooth_time, dt)
	var ry := smooth_damp(cur.y, target.y, vel.y, smooth_time, dt)
	return [Vector2(rx[0], ry[0]), Vector2(rx[1], ry[1])]
