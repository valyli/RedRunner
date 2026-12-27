## 带碰撞的粒子（Unity ParticleSystem 的 Collision 模块，World + 2D 模式）。
## Godot 的 CPUParticles2D 不能和物理世界碰撞，GPUParticles2D 只能碰 LightOccluder2D 而且 Compatibility 渲染器不支持，
## 所以这几种粒子（金币 / 宝箱星星、水花、血，共 82 个）改成脚本自己模拟：
## - 转换工具照常生成 CPUParticles2D（所有参数都在它身上），只是不让它自己发射（emitting=false），另加元数据
##   ucollide = [bounce, dampen, radius_scale, 层掩码]、uplay = 唤醒时是否自动播放；
## - U 层在节点进场景树时给它挂上本脚本当子节点，U.ps_play / ps_stop / ps_emit 遇到 ucollide 改调这里；
## - 这里按 CPUParticles2D 的语义（一个周期 = lifetime，explosiveness=1 时周期开头一次发完 amount 个）发射，
##   每帧积分重力，用物理射线（只打实心碰撞体，层掩码照 Unity 的 collidesWith）检测碰撞，
##   碰到后：法向速度反向 × bounce，整体速度 × (1 - dampen)，和 Unity 一样；
## - 自己画（draw_texture_rect），颜色、初始颜色渐变、大小、大小曲线、角度都照 CPUParticles2D 的参数。
extends Node2D

var ps: CPUParticles2D
var bounce := 1.0
var dampen := 0.0
var radius_scale := 1.0
var mask := 0xFFFFFFFF
var playing := false
var _cycle_t := 0.0
var _emitted := 0      # 本周期已发数量
var _extra := 0        # Emit(n) 要求额外发的数量
var _parts: Array = []  # 每个：[pos, vel, age, life, scale, color, angle]
var _tex_size := Vector2(64, 64)
var _drawn := false     # 上一次 _draw 画过粒子

func setup(p: CPUParticles2D) -> void:
	ps = p
	var c: Array = p.get_meta("ucollide")
	bounce = float(c[0])
	dampen = float(c[1])
	radius_scale = float(c[2])
	mask = int(c[3]) & 0xFFFFFFFF
	if p.texture:
		_tex_size = p.texture.get_size()
	# 世界坐标模拟时自己脱离父节点的变换，画的时候直接用世界坐标
	top_level = not p.local_coords
	z_as_relative = true
	z_index = 0
	process_mode = Node.PROCESS_MODE_INHERIT

func _ready() -> void:
	if top_level:
		global_transform = Transform2D.IDENTITY
	if ps.get_meta("uplay", false):
		play()

func play() -> void:
	playing = true
	_cycle_t = 0.0
	_emitted = 0

func stop() -> void:
	playing = false

func emit(n: int) -> void:
	_extra += n

func is_alive() -> bool:
	return playing or not _parts.is_empty()

func part_count() -> int:
	return _parts.size()

func dump_parts() -> Array:
	return _parts

func _process(dt: float) -> void:
	if ps == null or not is_instance_valid(ps):
		return
	if not ps.is_visible_in_tree() and _parts.is_empty() and not playing:
		return
	_emit_step(dt)
	_sim(dt)
	# 没有粒子时只在上一帧画过东西的那一帧重画一次（把旧画面清掉），之后不再每帧重画
	if not _parts.is_empty() or _drawn:
		queue_redraw()

func _emit_step(dt: float) -> void:
	while _extra > 0:
		_extra -= 1
		_spawn()
	if not playing:
		return
	var life := maxf(ps.lifetime, 0.001)
	_cycle_t += dt
	var want: int
	if ps.explosiveness >= 0.999:
		want = ps.amount
	else:
		want = mini(ps.amount, int(floor(_cycle_t / life * ps.amount)) + 1)
	while _emitted < want:
		_emitted += 1
		_spawn()
	if _cycle_t >= life:
		if ps.one_shot:
			playing = false
		else:
			_cycle_t -= life
			_emitted = 0

func _spawn() -> void:
	var lp := Vector2.ZERO
	match ps.emission_shape:
		CPUParticles2D.EMISSION_SHAPE_SPHERE:
			lp = Vector2.from_angle(randf() * TAU) * ps.emission_sphere_radius * sqrt(randf())
		CPUParticles2D.EMISSION_SHAPE_SPHERE_SURFACE:
			lp = Vector2.from_angle(randf() * TAU) * ps.emission_sphere_radius
		CPUParticles2D.EMISSION_SHAPE_RECTANGLE:
			lp = Vector2(randf_range(-1, 1) * ps.emission_rect_extents.x, randf_range(-1, 1) * ps.emission_rect_extents.y)
	var a := ps.direction.angle() + deg_to_rad(randf_range(-ps.spread, ps.spread))
	var v := Vector2.from_angle(a) * lerpf(ps.initial_velocity_min, ps.initial_velocity_max, randf())
	if top_level:
		var xf := ps.global_transform
		lp = xf * lp
		v = xf.basis_xform(v)
	var life := ps.lifetime * (1.0 - ps.lifetime_randomness * randf())
	var col := ps.color
	if ps.color_initial_ramp:
		col *= ps.color_initial_ramp.sample(randf())
	_parts.append([lp, v, 0.0, maxf(life, 0.001), lerpf(ps.scale_amount_min, ps.scale_amount_max, randf()), col,
		deg_to_rad(lerpf(ps.angle_min, ps.angle_max, randf()))])

func _sim(dt: float) -> void:
	if _parts.is_empty():
		return
	var g := ps.gravity
	var to_world := Transform2D.IDENTITY if top_level else ps.global_transform
	if not top_level:
		g = ps.global_transform.affine_inverse().basis_xform(g)
	var space := get_world_2d().direct_space_state
	var q := PhysicsRayQueryParameters2D.new()
	q.collision_mask = mask
	q.collide_with_areas = false
	q.collide_with_bodies = true
	q.hit_from_inside = false
	var i := 0
	while i < _parts.size():
		var p: Array = _parts[i]
		p[2] += dt
		if p[2] >= p[3]:
			_parts.remove_at(i)
			continue
		var v: Vector2 = p[1] + g * dt
		var from: Vector2 = p[0]
		var to: Vector2 = from + v * dt
		if v.length_squared() > 1e-6 and space:
			var r := _size(p) * 0.5 * radius_scale
			var wf := to_world * from
			var wt := to_world * (to + v.normalized() * r)
			q.from = wf
			q.to = wt
			var h := space.intersect_ray(q)
			if not h.is_empty():
				var n: Vector2 = h.normal
				var wv := to_world.basis_xform(v)
				var vn := n * wv.dot(n)
				wv = (wv - vn - vn * bounce) * (1.0 - dampen)
				var wp: Vector2 = h.position + n * maxf(r, 0.5)
				var inv := to_world.affine_inverse()
				to = inv * wp
				v = inv.basis_xform(wv)
		p[0] = to
		p[1] = v
		i += 1

func _size(p: Array) -> float:
	var s: float = p[4]
	if ps.scale_amount_curve:
		s *= ps.scale_amount_curve.sample(p[2] / p[3])
	return maxf(_tex_size.x, _tex_size.y) * s

func _draw() -> void:
	_drawn = false
	if ps == null or ps.texture == null or not ps.visible:
		return
	for p in _parts:
		var s: float = p[4]
		if ps.scale_amount_curve:
			s *= ps.scale_amount_curve.sample(p[2] / p[3])
		var sz := _tex_size * s
		draw_set_transform(p[0], p[6], Vector2.ONE)
		draw_texture_rect(ps.texture, Rect2(-sz * 0.5, sz), false, p[5])
		_drawn = true
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
