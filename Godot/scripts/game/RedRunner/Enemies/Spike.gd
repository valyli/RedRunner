## Spike.cs 的移植（跑测：Kill 先走 Bench.Hit，BENCH-SPEC 8.10）。
## 法线约定：U 的碰撞分发按 Unity 的规则给法线（从对方指向自己），角色站在尖刺上时 normal.y ≈ -1。
## FixedJoint2D → 运行时建一个 PinJoint2D（角度锁死），把角色骨架的身体钉在尖刺上。
class_name Spike
extends Enemy

@export var m_Collider2D: Node
@export var m_FixedJoint2D: Node

var Collider2D: Node:
	get: return m_Collider2D

func OnCollisionStay2D(c: Dictionary) -> void:
	var character := Enemy.char_of(c.collider)
	if character != null and not character.IsDead.value:
		var isTop := false
		for ct in c.contacts:
			if not isTop:
				isTop = ct.normal.y < -0.7 and ct.normal.y >= -1.0
			else:
				break
		if isTop:
			Kill(character)

func Kill(target) -> void:
	if Bench.Hit(self):
		return
	target.Die(true)
	var sk = U.comp(target.go, Skeleton)
	if sk != null and m_FixedJoint2D != null:
		_connect(sk.Body)
	AudioManager.Singleton.PlaySpikeSound(position)

func _connect(body: Node) -> void:
	var b := U._body_of(body)
	var me := U._body_of(go)
	if b == null or me == null:
		return
	var j := PinJoint2D.new()
	j.angular_limit_enabled = true
	j.angular_limit_lower = 0.0
	j.angular_limit_upper = 0.0
	me.add_child(j)
	j.global_position = (b as Node2D).global_position
	j.node_a = j.get_path_to(me)
	j.node_b = j.get_path_to(b)
