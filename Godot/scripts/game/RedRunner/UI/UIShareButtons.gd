## UIShareButtons.cs 的移植：分享按钮组展开 / 收起。
extends UB

@export var m_ShareBackground: Node
@export var m_ShareButtons: Array = []
var m_IsOpen := false

func Awake() -> void:
	var arr: Array = []
	for p in m_ShareButtons:
		arr.append(get_node(p) if p is NodePath else p)
	m_ShareButtons = arr

func Toggle() -> void:
	if m_IsOpen:
		m_IsOpen = false
		SetTrigger("Close")
	else:
		m_IsOpen = true
		SetTrigger("Open")

func SetTrigger(trigger: String) -> void:
	m_ShareBackground.set_trigger(trigger)
	for b in m_ShareButtons:
		b.set_trigger(trigger)
