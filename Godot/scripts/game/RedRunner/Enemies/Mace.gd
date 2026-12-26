## Mace.cs 的移植（跑测：Kill 先走 Bench.Hit；跑测模式不压扁角色，BENCH-SPEC 8.9 / 8.10）。
## 狼牙棒是运动学体，和静态地面的接触由 U 每帧用形状查询补报（原版开了 useFullKinematicContacts）。
class_name Mace
extends Enemy

@export var m_Collider2D: Node
@export var m_Animator: Node
@export var m_PathFollower: Node
@export var m_MaulSpeed: float = 0.5
@export var m_MaulScale: float = 0.8
@export var m_ParticleSystem: PackedScene

var Collider2D: Node:
	get: return m_Collider2D

func Awake() -> void:
	GameManager.OnReset.append(Reset)

func OnDestroy() -> void:
	GameManager.OnReset.erase(Reset)

func Reset() -> void:
	m_Animator.set_trigger("Reset")
	m_PathFollower.Stopped = false

func OnCollisionEnter2D(c: Dictionary) -> void:
	if c.contacts.is_empty():
		return
	var p: Vector2 = c.contacts[0].point
	var character := Enemy.char_of(c.collider)
	var v: Vector2 = m_PathFollower.Velocity
	var pressable := false
	for ct in c.contacts:
		if not pressable:
			var n: Vector2 = ct.normal
			pressable = (n.y >= 0.8 and n.y <= 1.0 and v.y > m_MaulSpeed) \
				or (n.y <= -0.8 and n.y >= -1.0 and v.y < m_MaulSpeed) \
				or (n.x >= 0.8 and n.x <= 1.0 and v.x < m_MaulSpeed) \
				or (n.x <= -0.8 and n.x >= -1.0 and v.x > m_MaulSpeed)
		else:
			break
	if pressable and character == null and not U.compare_tag(c.collider, "Player"):
		Slam(p)
	if character != null and not character.IsDead.value:
		if pressable:
			Slam(p)
			if not Bench.On:
				var s := U.local_scale(character.go)
				s.y = m_MaulScale
				U.set_local_scale(character.go, s)
		Kill(character)

func Slam(p: Vector2) -> void:
	AudioManager.Singleton.PlayMaceSlamSound(position)
	var particle := U.instantiate(m_ParticleSystem, p)
	U.ps_play(particle)
	U.destroy(particle, U.ps_duration(particle))

func Kill(target) -> void:
	if Bench.Hit(self):
		return
	m_PathFollower.Stopped = true
	target.Die(true)
	m_Animator.set_trigger("Smile")
	AudioManager.Singleton.PlaySpikeSound(position)
