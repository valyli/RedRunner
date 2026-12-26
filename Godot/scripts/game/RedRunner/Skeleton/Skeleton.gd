## Skeleton.cs 的移植：死亡时把身体各部分切成真刚体（布娃娃），复活时切回去。
## Rigidbody2D.simulated → U.set_simulated（冻结 + 清碰撞层，见 u.gd）。
class_name Skeleton
extends UB

var OnActiveChanged: Array = []

@export var m_Body: Node
@export var m_RightFoot: Node
@export var m_LeftFoot: Node
@export var m_RightHand: Node
@export var m_LeftHand: Node
@export var m_RightArm: Node
@export var m_LeftArm: Node
@export var m_LeftEye: Node
@export var m_RightEye: Node
@export var m_IsActive: bool = false

var Body: Node:
	get: return m_Body
var LeftEye: Node:
	get: return m_LeftEye
var RightEye: Node:
	get: return m_RightEye
var IsActive: bool:
	get: return m_IsActive

func SetActive(active: bool, velocity: Vector2) -> void:
	if m_IsActive != active:
		if not active:
			U.set_vel(m_Body, velocity)   # 原版就是在关掉时设速度（看着像写反了，照抄）
		m_IsActive = active
		for b in [m_Body, m_RightFoot, m_LeftFoot, m_RightHand, m_LeftHand, m_RightArm, m_LeftArm]:
			U.set_simulated(b, active)
		for cb in OnActiveChanged.duplicate():
			cb.call(active)
