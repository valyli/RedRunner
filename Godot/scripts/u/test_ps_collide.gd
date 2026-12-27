## 无界面自测：godot --headless --script res://scripts/u/test_ps_collide.gd
## 在 y=0（像素）放一块地面（Ground 层），上方 2 米放血粒子预制体并播放，跑 2 秒物理：
## 带碰撞的脚本粒子应该落在地面上方（y ≤ 0 + 半径），并且有粒子碰过地面（速度被反弹过）。
## 环境变量 PS_NATIVE=1 时测引擎里的 C++ 版（UPsCollide）；固定随机种子并加 --fixed-fps 60 跑，
## 两个版本打印的 digest 应该一样（同样的随机序列、同样的积分和反弹）。
extends SceneTree

var t := 0.0
var sim: Node
var max_y := -INF
var bounced := 0
var done := false

func _init() -> void:
	var ground := StaticBody2D.new()
	ground.collision_layer = 1 << 9
	var cs := CollisionShape2D.new()
	var r := RectangleShape2D.new()
	r.size = Vector2(4000, 200)
	cs.shape = r
	cs.position = Vector2(0, 100)
	ground.add_child(cs)
	root.add_child(ground)
	var ps: Node = load("res://converted/prefabs/Particles/Blood Particle System.tscn").instantiate()
	root.add_child(ps)
	ps.position = Vector2(0, -200)
	var cpu: CPUParticles2D = ps if ps is CPUParticles2D else ps.find_children("*", "CPUParticles2D")[0]
	print("ucollide = ", cpu.get_meta("ucollide"), " emitting = ", cpu.emitting)
	seed(12345)
	var native := OS.get_environment("PS_NATIVE") == "1"
	sim = ClassDB.instantiate("UPsCollide") if native else preload("res://scripts/u/u_ps_collide.gd").new()
	print("PSTEST|impl=", "native" if native else "gdscript")
	sim.setup(cpu)
	cpu.add_child(sim)
	sim.play()

func _physics_process(dt: float) -> bool:
	t += dt
	for p in sim.dump_parts():
		max_y = maxf(max_y, p[0].y if not sim.top_level else p[0].y)
		if p[1].y < -1.0 and p[0].y > -60.0:
			bounced += 1
	if t >= 2.0 and not done:
		done = true
		var dig := ""
		for p in sim.dump_parts():
			dig += "%.2f,%.2f;" % [p[0].x, p[0].y]
		print("PSTEST|parts=%d max_y=%.1f bounced_samples=%d digest=%s" % [sim.part_count(), max_y, bounced, dig.md5_text()])
		print("PSTEST|" + ("PASS" if max_y <= 5.0 and bounced > 0 else "FAIL"))
		return true
	return false
