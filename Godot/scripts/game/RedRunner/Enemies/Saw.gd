## Saw.cs 的移植（跑测：Kill 先走 Bench.Hit）。
## 原版每帧欧拉角 z 加 m_Speed 度（不乘 deltaTime，照抄）。
## 场景里音源 / 两个音效都没赋值（原版在 Stay 里会空引用报错），这里判空跳过。
class_name Saw
extends Enemy

@export var m_Collider2D: Node
@export var targetRotation: Node
@export var m_Speed: float = 1.0
@export var m_RotateClockwise: bool = false
@export var m_DefaultSound: AudioStream
@export var m_SawingSound: AudioStream
@export var m_AudioSource: Node

var Collider2D: Node:
	get: return m_Collider2D

func Start() -> void:
	if targetRotation == null:
		targetRotation = go

func Update() -> void:
	var z := U.rot_z(targetRotation)
	if not m_RotateClockwise:
		z += m_Speed
	else:
		z -= m_Speed
	U.set_rot_z(targetRotation, z)

func OnCollisionEnter2D(c: Dictionary) -> void:
	var character := Enemy.char_of(c.collider)
	if character != null:
		Kill(character)

func OnCollisionStay2D(c: Dictionary) -> void:
	if m_AudioSource == null:
		return
	if U.compare_tag(c.collider, "Player"):
		if m_AudioSource.clip != m_SawingSound:
			m_AudioSource.clip = m_SawingSound
		elif not m_AudioSource.is_playing_u():
			m_AudioSource.play_u()

func OnCollisionExit2D(c: Dictionary) -> void:
	if m_AudioSource == null:
		return
	if U.compare_tag(c.collider, "Player"):
		if m_AudioSource.clip != m_DefaultSound:
			m_AudioSource.clip = m_DefaultSound
		m_AudioSource.play_u()

func Kill(target) -> void:
	if Bench.Hit(self):
		return
	target.Die(true)
