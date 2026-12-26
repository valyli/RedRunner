## RectTransform 的替身：挂在转换出来的 Control 上，保存 Unity 的锚点 / 锚点位置 / 尺寸 / 轴心，
## 任何一项改了（动画会改 anchored_position、size_delta）就重新算 Godot 的锚点和 offset。
## 换算（Unity y 向上，Godot y 向下）：
##   anchor_left = min.x, anchor_right = max.x, anchor_top = 1-max.y, anchor_bottom = 1-min.y
##   offsetMin = pos - size*pivot, offsetMax = pos + size*(1-pivot)
##   offset_left = offsetMin.x, offset_right = offsetMax.x, offset_top = -offsetMax.y, offset_bottom = -offsetMin.y
## 轴心 → pivot_offset（缩放 / 旋转中心）；尺寸为 0 的文字靠 grow_direction 按轴心方向长大（代替 ContentSizeFitter）。
extends Control

@export var anchor_min := Vector2.ZERO:
	set(v):
		anchor_min = v
		_apply()
@export var anchor_max := Vector2.ONE:
	set(v):
		anchor_max = v
		_apply()
@export var anchored_position := Vector2.ZERO:
	set(v):
		anchored_position = v
		_apply()
@export var size_delta := Vector2.ZERO:
	set(v):
		size_delta = v
		_apply()
@export var pivot := Vector2(0.5, 0.5):
	set(v):
		pivot = v
		_apply()

func _ready() -> void:
	_apply()
	resized.connect(_update_pivot)

func _apply() -> void:
	if not is_node_ready():
		return
	set_anchor(SIDE_LEFT, anchor_min.x, true, false)
	set_anchor(SIDE_RIGHT, anchor_max.x, true, false)
	set_anchor(SIDE_TOP, 1.0 - anchor_max.y, true, false)
	set_anchor(SIDE_BOTTOM, 1.0 - anchor_min.y, true, false)
	var omin := anchored_position - size_delta * pivot
	var omax := anchored_position + size_delta * (Vector2.ONE - pivot)
	offset_left = omin.x
	offset_right = omax.x
	offset_top = -omax.y
	offset_bottom = -omin.y
	grow_horizontal = GROW_DIRECTION_END if pivot.x <= 0.01 else (GROW_DIRECTION_BEGIN if pivot.x >= 0.99 else GROW_DIRECTION_BOTH)
	grow_vertical = GROW_DIRECTION_BEGIN if pivot.y <= 0.01 else (GROW_DIRECTION_END if pivot.y >= 0.99 else GROW_DIRECTION_BOTH)
	_update_pivot()

func _update_pivot() -> void:
	pivot_offset = Vector2(size.x * pivot.x, size.y * (1.0 - pivot.y))
