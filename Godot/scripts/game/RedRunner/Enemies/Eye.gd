## Eye.cs 的移植：狼牙棒的眼珠跟着角色转。transform = 眼睛物体，transform.parent = 狼牙棒。
## 原版速度按每帧移动距离算（不乘 deltaTime），照抄。
class_name Eye
extends UB

@export var m_Radius: float = 1.0
@export var m_Pupil: Node
@export var m_Eyelid: Node
@export var m_MaximumDistance: float = 5.0
@export var m_InitialPosition: Vector3 = Vector3.ZERO
@export var m_Speed: float = 0.01
@export var m_DeadSpeed: float = 0.005
@export var m_DeadPosition: Vector3 = Vector3.ZERO

var m_LatestCharacter: Character
var m_PupilDestination := Vector2.ZERO

func Update() -> void:
	var parent_pos := U.pos(go.get_parent())
	for sh in U.overlap_circle(parent_pos, m_MaximumDistance, U.mask([U.LAYER_CHARACTERS])):
		var character := U.comp(U.go_of(sh), Character) as Character
		if character != null:
			m_LatestCharacter = character
	SetupPupil()

func SetupPupil() -> void:
	if m_LatestCharacter == null or not is_instance_valid(m_LatestCharacter):
		return
	var speed := m_Speed
	var cpos: Vector2 = m_LatestCharacter.position
	var to := cpos - U.pos(m_Pupil)
	if m_LatestCharacter.IsDead.value:
		speed = m_DeadSpeed
		to = U.clamp_magnitude(Vector2(m_DeadPosition.x, m_DeadPosition.y), m_Radius)
	else:
		var distance := cpos.distance_to(U.pos(go.get_parent()))
		if distance <= m_MaximumDistance:
			to = U.clamp_magnitude(to, m_Radius)
		else:
			to = U.clamp_magnitude(Vector2(m_InitialPosition.x, m_InitialPosition.y), m_Radius)
	m_PupilDestination = position + to
	U.set_pos(m_Pupil, U.move_towards(U.pos(m_Pupil), m_PupilDestination, speed))
