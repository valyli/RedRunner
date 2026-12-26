## UIWindow.cs 的移植。Opened / Closed 由窗口动画的事件调用。
class_name UIWindow
extends UB

var OnOpened: Array = []
var OnClosed: Array = []

@export var m_Animator: Node
@export var m_CanvasGroup: Node
@export var m_OnOpened: Array = []
@export var m_OnClosed: Array = []
@export var m_OnOpen: Array = []
@export var m_OnClose: Array = []
@export var m_Open: bool = false

func _invoke(ev: Array) -> void:
	for pc in ev:
		var t := get_node_or_null(pc.get("target"))
		if t != null and t.has_method(pc.get("method", "")):
			t.call(pc["method"], self)

func Open() -> void:
	_invoke(m_OnOpen)
	m_Animator.set_bool("Open", true)

func Close() -> void:
	_invoke(m_OnClose)
	m_Animator.set_bool("Open", false)

func Opened(_a = null) -> void:
	for cb in OnOpened.duplicate():
		cb.call()
	OnOpened.clear()
	_invoke(m_OnOpened)
	OpenChanged(true)

func Closed(_a = null) -> void:
	for cb in OnClosed.duplicate():
		cb.call()
	OnClosed.clear()
	_invoke(m_OnClosed)
	OpenChanged(false)

func OpenChanged(isOpen: bool) -> void:
	m_Open = isOpen
	m_CanvasGroup.interactable = m_Open
	m_CanvasGroup.blocks_raycasts = m_Open
