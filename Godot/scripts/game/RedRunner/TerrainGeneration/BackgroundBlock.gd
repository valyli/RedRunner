## BackgroundBlock.cs：背景块，宽度在 [m_MinWidth, m_MaxWidth) 里随机。
class_name BackgroundBlock
extends Block

@export var m_MinWidth := 1.0
@export var m_MaxWidth := 10.0

var MinWidth: float:
	get: return m_MinWidth
var MaxWidth: float:
	get: return m_MaxWidth

func Start() -> void:
	pass
