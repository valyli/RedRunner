## UIButton.cs（继承 UnityEngine.UI.Button）的移植：Button / Selectable 的行为也在这里补上。
## - 输入：接所在 Control 的 gui_input（鼠标或触摸；Godot 默认把触摸转成鼠标事件）
## - 按下（OnPointerDown）：放点击音效；松开时还在按钮上 = onClick（先跑场景里的持久回调 m_OnClick，再跑代码加的监听）
## - 过渡 = Animation（场景里 18 个按钮全是 m_Transition=3）：Normal / Highlighted / Pressed / Disabled 触发器
## - CanvasGroup.interactable=false 或 m_Interactable=false 时不响应
## 场景里的 Selectable 字段（m_Navigation、m_Colors 等）类型杂，用不带类型的变量接住。
## 这些字段和 m_OnClick 都标 @export_storage：导出（release / 真机包）时场景会重新打包，只保留带存储标记的属性，
## 不标的话场景里写的持久回调全丢（G1 release 实测：Info / Help 窗口打不开、分享面板不弹）。编辑器里跑不受影响。
class_name UIButton
extends UB

const CanvasGroupU := preload("res://scripts/u/ui/canvas_group.gd")

@export_storage var m_Navigation = {}
@export_storage var m_Transition = 3
@export_storage var m_Colors = {}
@export_storage var m_SpriteState = {}
@export_storage var m_AnimationTriggers = {"m_NormalTrigger": "Normal", "m_HighlightedTrigger": "Highlighted",
	"m_PressedTrigger": "Pressed", "m_SelectedTrigger": "Highlighted", "m_DisabledTrigger": "Disabled"}
@export_storage var m_Interactable = true
@export var m_TargetGraphic: Node
@export_storage var m_OnClick = []

var _listeners: Array = []
var _hover := false
var _down := false
var _animator: Node

var image: Control:
	get: return go as Control

func Awake() -> void:
	m_Interactable = bool(m_Interactable)
	_animator = go.get_node_or_null("Animator")
	var c := go as Control
	if c:
		c.gui_input.connect(_on_gui_input)
		c.mouse_entered.connect(func(): _hover = true; _anim_state())
		c.mouse_exited.connect(func(): _hover = false; _down = false; _anim_state())
		# 子节点的图 / 字也要把点击交给按钮（Unity 里子物体的点击会冒泡到按钮）
		for ch in c.find_children("*", "Control", true, false):
			if ch.mouse_filter == Control.MOUSE_FILTER_STOP:
				ch.mouse_filter = Control.MOUSE_FILTER_PASS
				ch.set_meta("umouse", Control.MOUSE_FILTER_PASS)

func OnEnable() -> void:
	_anim_state()

func IsInteractable() -> bool:
	return bool(m_Interactable) and CanvasGroupU.interactable_at(go)

func IsActive() -> bool:
	return is_active_and_enabled()

func _on_gui_input(e: InputEvent) -> void:
	if not (e is InputEventMouseButton) or e.button_index != MOUSE_BUTTON_LEFT:
		return
	if not IsActive() or not IsInteractable():
		return
	if e.pressed:
		_down = true
		OnPointerDown(e)
		_anim_state()
	elif _down:
		_down = false
		var inside := (go as Control).get_global_rect().has_point((go as Control).get_global_mouse_position()) or _hover
		_anim_state()
		if inside:
			invoke_click()

func OnPointerDown(_e = null) -> void:
	if IsActive() and IsInteractable():
		AudioManager.Singleton.PlayClickSound()

## Button.onClick.Invoke()：持久回调（场景里配的）+ 运行时监听
func invoke_click() -> void:
	for pc in m_OnClick:
		_invoke_persistent(pc)
	for cb in _listeners.duplicate():
		if cb.is_valid():
			cb.call()

func _invoke_persistent(pc: Dictionary) -> void:
	var tp = pc.get("target")
	var t: Node = get_node_or_null(tp) if tp is NodePath else tp
	if t == null:
		return
	var m: String = pc.get("method", "")
	var arg = pc.get("arg")
	if arg is NodePath:
		arg = get_node_or_null(arg)
	if m == "SetActive" and not (t is UB):
		U.set_active(t, bool(arg))
		return
	if not t.has_method(m):
		push_warning("UIButton: %s 没有方法 %s" % [t.name, m])
		return
	if int(pc.get("mode", 1)) == 1:
		t.call(m)
	else:
		t.call(m, arg)

## UtilsUI.SetButtonAction：清掉运行时监听，再加一个
func set_button_action(cb: Callable) -> void:
	_listeners.clear()
	_listeners.append(cb)

func add_listener(cb: Callable) -> void:
	_listeners.append(cb)

func _anim_state() -> void:
	if _animator == null or int(m_Transition) != 3:
		return
	var tr: Dictionary = m_AnimationTriggers
	var trig: String
	if not IsInteractable():
		trig = tr.get("m_DisabledTrigger", "Disabled")
	elif _down:
		trig = tr.get("m_PressedTrigger", "Pressed")
	elif _hover:
		trig = tr.get("m_HighlightedTrigger", "Highlighted")
	else:
		trig = tr.get("m_NormalTrigger", "Normal")
	for k in ["m_NormalTrigger", "m_HighlightedTrigger", "m_PressedTrigger", "m_DisabledTrigger"]:
		_animator.reset_trigger(tr.get(k, ""))
	_animator.set_trigger(trig)
