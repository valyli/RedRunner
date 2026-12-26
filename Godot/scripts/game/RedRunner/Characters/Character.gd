## Character.cs（抽象基类）的移植。GDScript 没有 abstract，子类覆盖这些方法。
class_name Character
extends UB

var OnDead: Array = []
var IsDead: UProperty

func Move(_horizontalAxis: float) -> void: pass
func Jump() -> void: pass
func Die(_blood := false) -> void: pass
func EmitRunParticle() -> void: pass
func Reset() -> void: pass
