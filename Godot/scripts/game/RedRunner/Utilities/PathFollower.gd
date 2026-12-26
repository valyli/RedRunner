## PathFollower.cs 的移植：狼牙棒沿路径点来回移动。
## Velocity 原版是 (上一帧位置 - 这一帧位置) / deltaTime（符号是反的，狼牙棒的判定就按这个写的），照抄。
## WaitForEndOfFrame 的测速协程 → 每帧 Update 开头记位置、LateUpdate 里算速度（同一帧内移动前后的差）。
## 狼牙棒是运动学体（AnimatableBody2D），位置直接设，物理随后同步。
class_name PathFollower
extends UB

@export var m_PathDefinition: Node
@export var m_Step: float = 0.1
@export var m_FollowSpeeds: bool = true
@export var m_Speed: float = 1.0
@export var m_FollowDelays: bool = true
@export var m_Delay: float = 0.0
@export var m_Smart: bool = false
@export var m_RangeSize: Vector3 = Vector3(4, 4, 4)
@export var m_RangeOffset: Vector3 = Vector3.ZERO
var m_Stopped := false
var m_CurrentPoint = null
var m_IsMovingNext := false
var m_LastPosition := Vector2.ZERO
var m_Velocity := Vector2.ZERO
var m_SmoothVelocity := Vector2.ZERO
var m_OverTimeSpeed := 0.0
var _calc := false

var Stopped: bool:
	get: return m_Stopped
	set(v): m_Stopped = v
var Velocity: Vector2:
	get: return m_Velocity

func Awake() -> void:
	m_Stopped = m_Smart

func Start() -> void:
	if m_PathDefinition == null:
		return
	m_CurrentPoint = m_PathDefinition.GetPathEnumerator()
	m_CurrentPoint.move_next()
	if m_CurrentPoint.current == null:
		return
	position = U.pos(m_CurrentPoint.current.go)
	_calc = true
	m_LastPosition = position

func Update() -> void:
	if _calc:
		m_LastPosition = position
	if m_Smart:
		var c := Vector2(m_RangeOffset.x, m_RangeOffset.y) + position
		for sh in U.overlap_box(c, Vector2(m_RangeSize.x, m_RangeSize.y), U.mask([U.LAYER_CHARACTERS])):
			if U.comp(U.go_of(sh), Character) != null:
				m_Stopped = false
	else:
		m_Stopped = false
	if m_CurrentPoint == null or m_CurrentPoint.current == null or m_Stopped or not GameManager.Singleton.gameRunning:
		return
	var cur: PathPoint = m_CurrentPoint.current
	var target := U.pos(cur.go)
	var speed := U.delta * cur.speed
	match cur.moveType:
		PathPoint.MoveType.MoveTowards:
			position = U.move_towards(position, target, speed)
		PathPoint.MoveType.Lerp:
			position = position.lerp(target, clampf(speed, 0.0, 1.0))
		PathPoint.MoveType.SmoothDamp:
			var r := U.smooth_damp_v(position, target, m_SmoothVelocity, cur.smoothTime, U.delta)
			m_SmoothVelocity = r[1]
			position = r[0]
		PathPoint.MoveType.Acceleration:
			position = U.move_towards(position, target, m_OverTimeSpeed)
			m_OverTimeSpeed += cur.acceleration
			if m_OverTimeSpeed > cur.maxSpeed:
				m_OverTimeSpeed = cur.maxSpeed
	if position.distance_squared_to(target) < m_Step * m_Step:
		m_Stopped = true
		if not m_IsMovingNext:
			MoveNext()

func LateUpdate() -> void:
	if _calc and U.delta > 0.0:
		m_Velocity = (m_LastPosition - position) / U.delta

func MoveNext() -> void:
	m_IsMovingNext = true
	var delay: float = m_CurrentPoint.current.delay
	if m_FollowDelays and m_PathDefinition.UseGlobalDelay:
		delay = m_PathDefinition.GlobalDelay
	elif not m_FollowDelays:
		delay = m_Delay
	var gen := _co_gen
	await U.wait(delay)
	if gen != _co_gen or not is_instance_valid(self):
		return
	m_OverTimeSpeed = 0.0
	m_CurrentPoint.move_next()
	m_IsMovingNext = false
