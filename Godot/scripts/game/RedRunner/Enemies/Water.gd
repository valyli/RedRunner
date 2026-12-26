## Water.cs 的移植（跑测：掉水 = Bench.Fall，没有水花，BENCH-SPEC 8.9 / 8.10）。
class_name Water
extends Enemy

@export var m_Collider2D: Node

var Collider2D: Node:
	get: return m_Collider2D

func OnTriggerEnter2D(other: Node) -> void:
	var character := Enemy.char_of(other)
	if character != null:
		Kill(character)

func Kill(target) -> void:
	if Bench.Fall(target):
		return
	target.Die()
	var p: Vector2 = target.position
	p.y += -1.0
	var particle := U.instantiate(target.m_WaterParticleSystem, p)
	U.ps_play(particle)
	U.destroy(particle, U.ps_duration(particle))
	AudioManager.Singleton.PlayWaterSplashSound(position)
