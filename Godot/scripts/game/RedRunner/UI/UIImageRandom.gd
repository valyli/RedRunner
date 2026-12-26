## UIImageRandom.cs 的移植：加载界面随机挑一种底色 + 花纹（用引擎随机数，和原版一样不走跑测随机流）。
extends UB

@export var m_RandomItems: Array = []
@export var m_ColorImage: Node
@export var m_PatternImage: Node

func Start() -> void:
	if m_RandomItems.size() > 0:
		var index := randi_range(0, m_RandomItems.size() - 1)
		var it: Dictionary = m_RandomItems[index]
		m_PatternImage.texture = it.get("sprite")
		var c: Color = it.get("color", Color.WHITE)
		m_ColorImage.self_modulate = Color(c.r, c.g, c.b, 1.0)
		m_PatternImage.self_modulate = Color(1, 1, 1, c.a)
