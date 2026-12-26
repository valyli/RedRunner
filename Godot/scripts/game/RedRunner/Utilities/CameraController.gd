## CameraController.cs 的移植。MoveTowards 每帧走 speed 个单位（原版没乘 deltaTime，照抄）。
class_name CameraController
extends UB

static var Singleton: CameraController

var onCameraTranslate: Array = []

@export var m_Camera: Node
@export var m_Followee: Node
@export var m_MinY: float = 0.0
@export var m_MinX: float = 0.0
@export var m_ShakeControl: Node
@export var m_FastMoveSpeed: float = 10.0
@export var m_Speed: float = 1.0

var m_FastMove := false
var m_OldPosition := Vector2.ZERO

var fastMove: bool:
	get: return m_FastMove
	set(v): m_FastMove = v

func Awake() -> void:
	Singleton = self
	m_ShakeControl = U.comp(go, CameraControl)

func Start() -> void:
	m_OldPosition = U.pos(go)

func Update() -> void:
	Follow()
	var p := U.pos(go)
	if p != m_OldPosition:
		var delta := m_OldPosition - p
		for cb in onCameraTranslate.duplicate():
			cb.call(delta)
		m_OldPosition = p

func Follow() -> void:
	var speed := m_FastMoveSpeed if m_FastMove else m_Speed
	var camPos := U.pos(go)
	var target := U.pos(m_Followee)
	var ortho: float = m_Camera.ortho_size
	var aspect: float = m_Camera.aspect
	var cp := camPos
	if target.x - ortho * aspect > m_MinX:
		cp.x = target.x
	else:
		cp.x = m_MinX + ortho * aspect
	if target.y - ortho > m_MinY:
		cp.y = target.y
	else:
		cp.y = m_MinY + ortho
	var np := U.move_towards(camPos, cp, speed)
	U.set_pos(go, np)
	if np == target and m_FastMove:
		m_FastMove = false
