## Enemy.cs（抽象基类）的移植。子类覆盖 Kill。
class_name Enemy
extends UB

func Kill(_target) -> void:
	pass

## 碰撞回调参数里的对方物体 → Character 组件（collision2D.collider.GetComponent<Character>()）
static func char_of(other: Node) -> Character:
	return U.comp(other, Character) as Character
