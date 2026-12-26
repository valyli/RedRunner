## 无界面自测：godot --headless --script res://scripts/u/test_rng.gd
## 打出 seed=78 前 10 个数（uint32 和 [0,1) 浮点），和 tools/u2g/mulberry32_ref.py、Unity C# 版对照
extends SceneTree

func _init() -> void:
	var r := Mulberry32.new(78)
	for i in 10:
		var u := r.next_u32()
		print("RNG|", i, " ", u, " ", String.num(float(u) / 4294967296.0, 17))
	quit()
