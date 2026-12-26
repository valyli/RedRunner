## GroundCheck.cs 的移植：碰撞盒底边中线左中右三条向下的射线，只认 Ground 层且标签 Ground。
class_name GroundCheck
extends UB

const GROUND_TAG := "Ground"

var OnGrounded: Array = []

@export var m_Collider2D: Node
@export var m_RayDistance: float = 0.5

var m_IsGrounded := false
var IsGrounded: bool:
	get: return m_IsGrounded

func Awake() -> void:
	m_IsGrounded = false

func Update() -> void:
	var b := U.bounds(m_Collider2D)
	var cy := b.get_center().y
	var mask := U.mask([U.LAYER_GROUND])
	var grounded := false
	for x in [b.end.x, b.get_center().x, b.position.x]:
		var hit := U.raycast(Vector2(x, cy), Vector2(0, -1), m_RayDistance, mask)
		if not hit.is_empty() and U.compare_tag(hit.go, GROUND_TAG):
			grounded = true
			break
	if grounded and not m_IsGrounded:
		for cb in OnGrounded.duplicate():
			cb.call()
	m_IsGrounded = grounded
