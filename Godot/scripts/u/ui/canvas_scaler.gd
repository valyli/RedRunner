## CanvasScaler（Scale With Screen Size + Match Width Or Height）的替身。
## 挂在 Canvas（CanvasLayer）下，管同级的 _root Control：_root 尺寸 = 屏幕 / 缩放，_root.scale = 缩放。
## 缩放 = 2^lerp(log2(屏宽/参考宽), log2(屏高/参考高), match)，和 Unity 一样。
extends Node

@export var m_UiScaleMode := 1
@export var m_ReferencePixelsPerUnit := 100.0
@export var m_ScaleFactor := 1.0
@export var m_ReferenceResolution := Vector2(800, 600)
@export var m_ScreenMatchMode := 0
@export var m_MatchWidthOrHeight := 0.0
@export var m_PhysicalUnit := 3
@export var m_FallbackScreenDPI := 96.0
@export var m_DefaultSpriteDPI := 96.0
@export var m_DynamicPixelsPerUnit := 1.0
@export var m_PresetInfoIsWorld := 0
@export var enabled := true

var _root: Control

func _ready() -> void:
	_root = get_parent().get_node_or_null("_root")
	get_viewport().size_changed.connect(_apply)
	_apply()

func _apply() -> void:
	if _root == null:
		return
	var scr := get_viewport().get_visible_rect().size
	var s := m_ScaleFactor
	if m_UiScaleMode == 1:
		match m_ScreenMatchMode:
			0:
				var lw := log(scr.x / m_ReferenceResolution.x) / log(2.0)
				var lh := log(scr.y / m_ReferenceResolution.y) / log(2.0)
				s = pow(2.0, lerpf(lw, lh, m_MatchWidthOrHeight))
			1:
				s = minf(scr.x / m_ReferenceResolution.x, scr.y / m_ReferenceResolution.y)
			2:
				s = maxf(scr.x / m_ReferenceResolution.x, scr.y / m_ReferenceResolution.y)
	_root.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_root.position = Vector2.ZERO
	_root.scale = Vector2(s, s)
	_root.size = scr / s
