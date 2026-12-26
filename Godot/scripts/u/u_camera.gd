## Unity 正交相机 → Camera2D。orthographicSize = 半屏高（Unity 单位），换算成缩放：
## 可见高度（画布单位）/ (2 × ortho × 100)。窗口比例变了（手机横屏各种比例）每帧重算，宽度跟着比例走，和 Unity 一样。
extends Camera2D

@export var ortho_size := 5.0
@export var clear_color := Color(0, 0, 0, 1)

## Camera.aspect
var aspect: float:
	get:
		var r := get_viewport().get_visible_rect().size
		return r.x / max(r.y, 1.0)

func _ready() -> void:
	var c := clear_color
	c.a = 1.0
	RenderingServer.set_default_clear_color(c)
	ignore_rotation = true
	_fit()

func _process(_d: float) -> void:
	_fit()

func _fit() -> void:
	var h := get_viewport().get_visible_rect().size.y
	var z := h / (2.0 * ortho_size * U.PPU)
	if not is_equal_approx(zoom.x, z):
		zoom = Vector2(z, z)
