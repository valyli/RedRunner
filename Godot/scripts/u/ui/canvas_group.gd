## CanvasGroup 的替身：alpha → 所在 Control 的 modulate.a；
## blocks_raycasts=false（或上层组这样设）时把子树里所有 Control 的 mouse_filter 改成 IGNORE，恢复时还原，
## 这样关着的界面不会挡住下面的按钮（Unity 里关着的界面就是靠这个放行点击）；
## interactable 给 UIButton 查（U 里没有，按钮自己往上找 CanvasGroup）。
## EXP-0078 A15 GPU 优化：alpha 为 0 时让渲染服务器跳过这棵子树（只改 RenderingServer 的可见性，节点的 visible 不动，
## 不和游戏脚本冲突）。Godot 对透明度 0 的节点照样画：关着的界面每帧白画，开始界面的模糊底图（ui_blur）还要每帧拷一次整屏、生成 mip。
extends Node

@export var alpha := 1.0:
	set(v):
		alpha = v
		var c := get_parent() as CanvasItem
		if c:
			c.modulate.a = v
			_cull(c)
@export var interactable := true
@export var blocks_raycasts := true:
	set(v):
		var changed := v != blocks_raycasts
		blocks_raycasts = v
		if changed and is_node_ready():
			refresh(get_parent())
@export var ignore_parent_groups := false
@export var enabled := true

func _ready() -> void:
	add_to_group("u_canvas_group")  # 只给跑测 pf 事件数在画的界面用
	var c := get_parent() as CanvasItem
	if c:
		# 节点自己改 visible 时 Godot 会重设渲染服务器的可见性，这里再按 alpha 盖一次
		c.visibility_changed.connect(_cull.bind(c))
	alpha = alpha
	refresh(get_parent())

func _cull(c: CanvasItem) -> void:
	if not ProjectSettings.get_setting("u/cull_zero_alpha", true):
		return
	RenderingServer.canvas_item_set_visible(c.get_canvas_item(), c.visible and alpha > 0.0)
	if is_inside_tree():
		U.update_direct()

## 这个节点（及其祖先）上的 CanvasGroup 是否都放行
static func _groups_allow(n: Node, key: String) -> bool:
	var cur := n
	while cur != null:
		for c in cur.get_children():
			if c.get_script() == preload("res://scripts/u/ui/canvas_group.gd") and c.enabled:
				if not c.get(key):
					return false
				if c.ignore_parent_groups:
					return true
		cur = cur.get_parent()
		if cur is CanvasLayer or cur is Viewport:
			break
	return true

static func interactable_at(n: Node) -> bool:
	return _groups_allow(n, "interactable")

static func refresh(n: Node) -> void:
	if n == null:
		return
	_refresh(n, _groups_allow(n, "blocks_raycasts"))

static func _refresh(n: Node, allow: bool) -> void:
	for c in n.get_children():
		if c.get_script() == preload("res://scripts/u/ui/canvas_group.gd") and c.enabled:
			allow = c.blocks_raycasts and (allow or c.ignore_parent_groups)
	if n is Control:
		if not n.has_meta("umouse"):
			n.set_meta("umouse", n.mouse_filter)
		n.mouse_filter = int(n.get_meta("umouse")) if allow else Control.MOUSE_FILTER_IGNORE
	for c in n.get_children():
		if c is Control:
			_refresh(c, allow)
