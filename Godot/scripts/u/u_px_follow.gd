## 远景物体（Unity 里是相机的子物体、z 很远，透视相机看过去有视差）：
## 转换工具把它放进 follow_viewport_scale = 视差系数的 CanvasLayer 里，这里每帧把它放到"相机位置 + 原局部偏移"，
## 画面上就等于原来跟着相机走、按深度缩小的效果。
extends Node2D

var _cam: Node2D
var _off := Vector2.ZERO

func _ready() -> void:
	_off = get_meta("upx_offset", Vector2.ZERO)
	# 节点路径：相机 / <名>_px / 本节点
	var p := get_parent()
	if p is CanvasLayer:
		_cam = p.get_parent() as Node2D
	process_priority = 1000
	_follow()

func _process(_d: float) -> void:
	_follow()

func _follow() -> void:
	if _cam != null:
		position = U.g(U.pos(_cam) + _off)
