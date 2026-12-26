## Block.cs：地形块基类（组件挂在块预制体根物体上）。
class_name Block
extends UB

@export var m_Width := 0.0
@export var m_Probability := 1.0

var Width: float:
	get: return m_Width
	set(v): m_Width = v

var Probability: float:
	get: return m_Probability

func OnRemove(_generator) -> void:
	pass

func PreGenerate(_generator) -> void:
	pass

func PostGenerate(_generator) -> void:
	pass
