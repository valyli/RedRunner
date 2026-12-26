## Unity AudioSource 的替身。转换工具按 spatialBlend 选 AudioStreamPlayer（2D 声）或 AudioStreamPlayer2D（带衰减），
## 两种节点都挂这个脚本（脚本继承 Node，所以两种都能挂；播放相关的调用走 call / set 避免绑死类型）。
## 移植脚本里的写法：audio.clip = x; audio.Play() → audio.clip = x; audio.play_u()
extends Node

@export var volume := 1.0:
	set(v):
		volume = v
		_apply()
@export var pitch := 1.0:
	set(v):
		pitch = v
		_apply()
@export var loop := false
@export var mute := false:
	set(v):
		mute = v
		_apply()
@export var play_on_awake := false
@export var enabled := true

## 同一个 WAV 要循环播时共用一份打开循环的副本（G5：原来每个播放器各复制一份，Water.wav 每份 4 MB，水多的地块一块就 36 MB）
static var _looped := {}

## AudioSource.clip
var clip: AudioStream:
	get:
		return get("stream")
	set(v):
		set("stream", v)

## EXP-0078 A15：循环播放的带衰减声音离听者超过 max_distance 时音量本来就是 0（Godot 的衰减在 max_distance 处到 0），
## 但 Godot 照样每帧解码、混音（实测游戏中在播 26～27 个、24～25 个在范围外，多数是 Vorbis 水声）；Unity 的 FMOD 会把这种声音变成虚拟声道不解码。
## 这里在范围外暂停、回到范围内接着播，听到的完全一样（只差循环相位）。工程设置 u/cull_far_audio=false 关掉（对照用）
var _far := false
var _far_tick := 0

func _ready() -> void:
	_apply()
	set_physics_process(loop and is_class("AudioStreamPlayer2D") and ProjectSettings.get_setting("u/cull_far_audio", true))
	if play_on_awake and enabled and clip != null and U.active_h(self):
		play_u()

func _apply() -> void:
	if not is_inside_tree() and not is_node_ready():
		pass
	set("volume_db", -80.0 if mute else linear_to_db(max(volume, 0.0001)))
	set("pitch_scale", max(pitch, 0.01))

## AudioSource.Play()：从头播
func play_u() -> void:
	if not enabled or clip == null:
		return
	var s: AudioStream = clip
	if loop and s is AudioStreamWAV and s.loop_mode == AudioStreamWAV.LOOP_DISABLED:
		var key := s.get_instance_id()
		if not _looped.has(key):
			var d: AudioStreamWAV = s.duplicate()
			d.loop_mode = AudioStreamWAV.LOOP_FORWARD
			d.loop_end = int(d.get_length() * d.mix_rate)
			_looped[key] = d
		clip = _looped[key]
	elif loop and "loop" in s:
		s.set("loop", true)
	_far = false
	set("stream_paused", false)
	call("play")

func stop_u() -> void:
	_far = false
	set("stream_paused", false)
	call("stop")

func is_playing_u() -> bool:
	return _far or bool(get("playing"))

func _physics_process(_dt: float) -> void:
	_far_tick += 1
	if _far_tick % 6 != 0 or not (_far or bool(get("playing"))):
		return
	# 听者位置和 AudioStreamPlayer2D 自己算的一样：没有 AudioListener2D 时取视口画面中心
	var vp := get_viewport()
	var listener: Vector2 = vp.get_canvas_transform().affine_inverse() * (vp.get_visible_rect().size * 0.5)
	var far := (get("global_position") as Vector2).distance_to(listener) > float(get("max_distance"))
	# play() 后要到下一个物理帧才在 AudioServer 登记播放流，登记前设的暂停会丢，所以按实际状态比、每次都补
	if far != _far or far != bool(get("stream_paused")):
		_far = far
		set("stream_paused", far)
