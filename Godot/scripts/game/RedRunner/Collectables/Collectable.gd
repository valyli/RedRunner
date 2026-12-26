## Collectable.cs（抽象基类，含 IPoolable）的移植。
class_name Collectable
extends UB

const COLLECT_TRIGGER := "Collect"

func Collect() -> void: pass
func OnSpawn(_tag: int) -> void: pass
func ReturnToPool() -> void: pass
