## mulberry32 伪随机数（和 JS 常见版本、C# uint 版逐位一致，BENCH-SPEC 第 3 节）。
## GDScript 的 int 是 64 位，乘法拆成高低 16 位做，保证不溢出，每步都 & 0xFFFFFFFF 截断。
class_name Mulberry32
extends RefCounted

var state: int = 0

func _init(seed: int = 0) -> void:
	state = seed & 0xFFFFFFFF

## 32 位乘法取低 32 位（等价 JS 的 Math.imul 再 >>> 0）
static func imul(a: int, b: int) -> int:
	a &= 0xFFFFFFFF
	b &= 0xFFFFFFFF
	var lo := (a * (b & 0xFFFF)) & 0xFFFFFFFF
	var hi := ((a * (b >> 16)) & 0xFFFF) << 16
	return (lo + hi) & 0xFFFFFFFF

func next_u32() -> int:
	state = (state + 0x6D2B79F5) & 0xFFFFFFFF
	var t := state
	t = imul(t ^ (t >> 15), t | 1)
	t = t ^ ((t + imul(t ^ (t >> 7), t | 61)) & 0xFFFFFFFF)
	return (t ^ (t >> 14)) & 0xFFFFFFFF

## [0,1)
func next01() -> float:
	return float(next_u32()) / 4294967296.0

## 浮点 range(a,b) = a + (b-a)*next01()
func rangef(a: float, b: float) -> float:
	return a + (b - a) * next01()

## 整数 range(a,b) = a + floor((b-a)*next01())
func rangei(a: int, b: int) -> int:
	return a + int(floor(float(b - a) * next01()))
