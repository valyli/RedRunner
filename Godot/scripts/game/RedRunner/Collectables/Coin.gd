## Coin.cs 的移植。SpriteRenderer.enabled → visible。
class_name Coin
extends Collectable

@export var m_ParticleSystem: Node
@export var m_SpriteRenderer: Node
@export var m_Collider2D: Node
@export var m_Animator: Node
@export var m_UseOnTriggerEnter2D: bool = true
@export var m_destructTime: float = 0.0
var m_PoolTag: int = ObjectPool.PoolTag.None

var Collider2D: Node:
	get: return m_Collider2D

## Physics2D.IgnoreCollision(角色, 金币触发器, true/false) 的替身（见 Chest.gd 开头说明）
var _ignore_go: Node = null
var _ignore_until := -1.0

func ignore_until(character: Node, secs: float) -> void:
	_ignore_go = character.go
	_ignore_until = U.time + secs
	await U.wait(secs)
	if not is_instance_valid(self) or _ignore_go == null or not is_instance_valid(_ignore_go):
		return
	var g := _ignore_go
	_ignore_go = null
	var area := U._body_of(m_Collider2D)
	if area is Area2D and U.collider_enabled(m_Collider2D) and U.active_h(self) and (area as Area2D).overlaps_body(g):
		OnTriggerEnter2D(g)

func OnTriggerEnter2D(other: Node) -> void:
	if _ignore_go != null and other == _ignore_go and U.time < _ignore_until:
		return
	var character := U.comp(other, Character)
	if m_UseOnTriggerEnter2D and character != null:
		Collect()

func OnCollisionEnter2D(c: Dictionary) -> void:
	var character := U.comp(c.collider, Character)
	if not m_UseOnTriggerEnter2D and character != null:
		Collect()

func Collect() -> void:
	GameManager.Singleton.m_Coin.value += 1
	m_Animator.set_trigger(COLLECT_TRIGGER)
	U.ps_play(m_ParticleSystem)
	m_SpriteRenderer.visible = false
	U.set_collider_enabled(m_Collider2D, false)
	AudioManager.Singleton.PlayCoinSound(position)
	ReturnToPool()

func OnSpawn(tag: int) -> void:
	m_PoolTag = tag
	m_SpriteRenderer.visible = true
	U.set_collider_enabled(m_Collider2D, true)
	m_Animator.rebind()

func ReturnToPool() -> void:
	if m_PoolTag == ObjectPool.PoolTag.None or ObjectPool.Instance == null:
		return
	var delay := m_destructTime if m_destructTime > 0.0 else U.ps_duration(m_ParticleSystem)
	ObjectPool.Instance.ReturnToPool(m_PoolTag, self, delay)
	m_PoolTag = ObjectPool.PoolTag.None
