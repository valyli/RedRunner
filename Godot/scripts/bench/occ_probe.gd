## EXP-0078 p10 排查用：遮挡剔除在一个地图块上能盖满多少。把块放进空场景，相机（ortho 9，和游戏一样）按网格走一遍，
## 每个位置用兼容层同一套判定（U._occ_collect / _occ_covers）看主画布的不透明地块能不能盖满屏幕，打一张字符图（#=盖满 .=没盖满）。
## 用法：xvfb-run godot --path <工程> --resolution 2340x1080 res://scripts/bench/occ_probe.tscn -- <块场景,逗号分隔>
extends Node2D

## 环境变量 PROBE_FOCUS="x,y"（在它附近打没盖满的点）、PROBE_SHOTS="x,y;x,y"（在这些相机位置截图）
var FOCUS := Vector2(6100, -1000)
var SHOTS := [Vector2(5600, -984), Vector2(6600, -984), Vector2(6000, -1384), Vector2(6000, -584)]

static func _v(s: String) -> Vector2:
	var a := s.split(",")
	return Vector2(float(a[0]), float(a[1]))

func _ready() -> void:
	if OS.get_environment("PROBE_FOCUS") != "":
		FOCUS = _v(OS.get_environment("PROBE_FOCUS"))
	if OS.get_environment("PROBE_SHOTS") != "":
		SHOTS = []
		for t in OS.get_environment("PROBE_SHOTS").split(";"):
			SHOTS.append(_v(t))
	var args := OS.get_cmdline_user_args()
	var blocks: Array = (args[0] if args.size() > 0 else "res://converted/prefabs/Blocks/Middle_6.tscn").split(",")
	var x := 0.0
	for b in blocks:
		var inst: Node2D = load(b).instantiate()
		inst.position = Vector2(x, 0)
		add_child(inst)
		x += float(inst.get("Width") if inst.get("Width") != null else 0.0) * U.PPU
	var cam := Camera2D.new()
	cam.set_script(load("res://scripts/u/u_camera.gd"))
	cam.ortho_size = 9.0
	add_child(cam)
	cam.make_current()
	await get_tree().process_frame
	var bb := Rect2()
	var first := true
	for n in U._occ_nodes:
		if is_instance_valid(n) and n.is_inside_tree():
			var r: Rect2 = (n.get_global_transform() * (n.get_rect() if n is Sprite2D else Rect2(Vector2.ZERO, n.size))).abs()
			bb = r if first else bb.merge(r)
			first = false
	print("PROBE nodes=", U._occ_nodes.size(), " bounds=", bb, " zoom=", cam.zoom)
	var step := 200.0
	var tot := 0; var ok := 0
	var y := bb.position.y
	while y <= bb.end.y:
		var line := ""
		var xx := bb.position.x
		while xx <= bb.end.x:
			cam.position = Vector2(xx, y)
			cam.force_update_scroll()
			await get_tree().process_frame
			await get_tree().process_frame
			var scr := U._occ_screen()
			var rs: Array = []
			var ft := get_viewport().get_final_transform()
			for n in U._occ_nodes:
				if is_instance_valid(n) and n.is_inside_tree():
					U._occ_collect(n, scr, rs, ft)
			var miss: Array = []
			var c: bool = U._occ_covers(scr, rs, miss)
			if not c and absf(xx - FOCUS.x) <= 1000.0 and absf(y - FOCUS.y) <= 700.0:
				var w: Vector2 = get_viewport().get_canvas_transform().affine_inverse() * (get_viewport().get_final_transform().affine_inverse() * miss[0])
				print("PROBE miss cam=%s scr=%s world=%s" % [cam.position, miss[0], w])
				if cam.position.distance_to(FOCUS) < 150.0:
					for r in rs:
						if r.grow(30).has_point(miss[0]):
							print("PROBE   near ", r, " end=", r.end)
			line += "#" if c else "."
			tot += 1
			ok += int(c)
			xx += step
		print("PROBE y=%7.0f %s" % [y, line])
		y += step
	print("PROBE covered %d/%d" % [ok, tot])
	for sp in SHOTS:
		cam.position = sp
		cam.force_update_scroll()
		for k in 3:
			await RenderingServer.frame_post_draw
		var p := OS.get_environment("PROBE_OUT").path_join("probe_%d_%d.png" % [int(sp.x), int(sp.y)])
		get_viewport().get_texture().get_image().save_png(p)
		print("PROBE shot ", p)
	get_tree().quit()
