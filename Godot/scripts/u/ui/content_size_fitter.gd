## ContentSizeFitter 的替身（只处理 Preferred Size）：Godot 的 Label 本来就按内容撑开最小尺寸，
## 再配合 u_rect.gd 的 grow_direction 按轴心长大，这里只需要关掉自动换行，免得宽度 0 时一个字一行。
extends Node

@export var m_HorizontalFit := 0
@export var m_VerticalFit := 0
@export var enabled := true

func _ready() -> void:
	var p := get_parent()
	if p is Label and m_HorizontalFit != 0:
		p.autowrap_mode = TextServer.AUTOWRAP_OFF
