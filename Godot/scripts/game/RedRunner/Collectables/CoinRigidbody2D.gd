## CoinRigidbody2D.cs 的移植：宝箱里蹦出来的带刚体金币。
class_name CoinRigidbody2D
extends Coin

@export var m_Rigidbody2D: Node
@export var m_SecondCollider2D: Node

var Rigidbody2D_: Node:
	get: return m_Rigidbody2D

func Collect() -> void:
	U.set_collider_enabled(m_SecondCollider2D, false)
	super.Collect()

func OnSpawn(tag: int) -> void:
	super.OnSpawn(tag)
	U.set_collider_enabled(m_SecondCollider2D, true)
	U.set_vel(m_Rigidbody2D, Vector2.ZERO)
	m_Rigidbody2D.angular_velocity = 0.0
