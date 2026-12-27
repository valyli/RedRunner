## 界面巡检（只在桌面、设了环境变量 UI_TOUR=<输出目录> 时由 Bench 节点挂上；不属于 BENCH-SPEC，跑测模式要关着）。
## 按真人操作的顺序走一遍：开始界面 → 点「开始」→ 按住右方向键跑 1.5 秒 → 截图 → 点暂停 → 截图 → 点继续
## → 一直往右跑不跳，等角色掉进第一个坑的水里死掉 → 死亡瞬间截图（水花）→ 结束界面截图 → 点「重来」→ 再跑一会截图。
## 点按钮用真的鼠标事件（Input.parse_input_event，坐标 = 按钮中心），1 秒内界面没切换才退回直接调按钮回调，并在日志里记下来。
## 每一步打印 "UITOUR|..."，截图存 <输出目录>/ui_*.png。
extends Node

var out := ""
var log_lines: PackedStringArray = PackedStringArray()

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	out = OS.get_environment("UI_TOUR")
	if not out.ends_with("/"):
		out += "/"
	DirAccess.make_dir_recursive_absolute(out)
	_run()

func _say(s: String) -> void:
	var line := "UITOUR|%.2f|%s" % [U.realtime(), s]
	print(line)
	log_lines.append(line)

func _wait(sec: float) -> void:
	await get_tree().create_timer(sec, true, false, true).timeout

func _screen(info: int) -> Node:
	return UIManager.Singleton.GetUIScreen(info)

func _shot(name: String) -> void:
	# 直接画到屏幕时先临时切回再拍（同 bench.gd _shot）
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
		_say("shot empty " + name)
		return
	img.save_png(out + name)
	_say("shot " + name)

func _key(k: Key, down: bool) -> void:
	var e := InputEventKey.new()
	e.keycode = k
	e.physical_keycode = k
	e.pressed = down
	Input.parse_input_event(e)

## 真鼠标点按钮；1 秒内 want_open 那个界面没打开就直接调回调
func _click(btn: Node, label: String, want_open: int) -> void:
	var c := btn.go as Control
	var p := c.get_global_rect().get_center()
	var sp := get_viewport().get_screen_transform() * p
	for down in [true, false]:
		var e := InputEventMouseButton.new()
		e.button_index = MOUSE_BUTTON_LEFT
		e.pressed = down
		e.position = sp
		e.global_position = sp
		Input.parse_input_event(e)
		await _wait(0.08)
	var t := 0.0
	while t < 1.0:
		var s = _screen(want_open)
		if s != null and s.IsOpen:
			_say("click %s ok（鼠标 @ %s）" % [label, sp])
			return
		await _wait(0.1)
		t += 0.1
	_say("click %s（鼠标 @ %s）: 鼠标点击 1 秒内没切到界面 %d，改为直接调按钮回调" % [label, sp, want_open])
	btn.invoke_click()

func _run() -> void:
	var t := 0.0
	while UIManager.Singleton == null or _screen(UIScreen.UIScreenInfo.START_SCREEN) == null or not _screen(UIScreen.UIScreenInfo.START_SCREEN).IsOpen:
		await _wait(0.2)
		t += 0.2
		if t > 30.0:
			_say("开始界面 30 秒没出来")
			_end()
			return
	await _wait(2.0)
	await _shot("ui_start.png")
	var ss = _screen(UIScreen.UIScreenInfo.START_SCREEN)
	await _click(ss.PlayButton, "Play", UIScreen.UIScreenInfo.IN_GAME_SCREEN)
	# 按住右键跑 1.5 秒（还在出生的平台上，第一个坑在 x≈18），截游戏中画面
	_key(KEY_RIGHT, true)
	await _wait(1.5)
	_key(KEY_RIGHT, false)
	await _shot("ui_ingame.png")
	var ig = _screen(UIScreen.UIScreenInfo.IN_GAME_SCREEN)
	await _click(ig.PauseButton, "Pause", UIScreen.UIScreenInfo.PAUSE_SCREEN)
	await _wait(1.5)
	await _shot("ui_pause.png")
	_say("time_scale 暂停时 = %s" % Engine.time_scale)
	var ps = _screen(UIScreen.UIScreenInfo.PAUSE_SCREEN)
	await _click(ps.ResumeButton, "Resume", UIScreen.UIScreenInfo.IN_GAME_SCREEN)
	_say("time_scale 继续后 = %s" % Engine.time_scale)
	# 不跳了，一直往右，等死
	_key(KEY_RIGHT, true)
	t = 0.0
	var es = _screen(UIScreen.UIScreenInfo.END_SCREEN)
	var ch: Node = get_parent()._find_char(get_tree().current_scene)
	var death_shot := false
	while not es.IsOpen and t < 40.0:
		await _wait(0.05)
		t += 0.05
		# 死亡瞬间（掉水里）0.3 秒后截一张，看水花粒子
		if not death_shot and ch != null and ch.IsDead.value:
			death_shot = true
			await _wait(0.3)
			t += 0.3
			await _shot("ui_death.png")
	_key(KEY_RIGHT, false)
	if not es.IsOpen:
		_say("40 秒没死，结束界面没出来")
		_end()
		return
	_say("点继续后 %.1f 秒角色掉水死亡、结束界面打开；分数 %s 金币 %s 最高分 %s" % [t, GameManager.Singleton.m_Score,
		GameManager.Singleton.m_Coin.value, GameManager.Singleton.m_HighScore])
	await _wait(2.0)
	await _shot("ui_end.png")
	await _click(es.ResetButton, "Reset", UIScreen.UIScreenInfo.IN_GAME_SCREEN)
	_key(KEY_RIGHT, true)
	await _wait(3.0)
	_key(KEY_RIGHT, false)
	await _shot("ui_restart.png")
	_end()

func _end() -> void:
	var f := FileAccess.open(out + "ui_tour.log", FileAccess.WRITE)
	if f:
		f.store_string("\n".join(log_lines) + "\n")
		f.close()
	await _wait(0.5)
	get_tree().quit()
