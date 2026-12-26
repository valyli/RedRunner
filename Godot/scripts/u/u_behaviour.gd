## MonoBehaviour 的替身：所有移植过来的游戏脚本都继承它。
## 转换工具把每个 MonoBehaviour 转成物体节点下的一个 Node 子节点（名字 = C# 类名，元数据 ucomp），
## 所以这里的 go（gameObject）= 父节点，transform 操作都落在父节点上。
## 生命周期按 Unity 的顺序模拟：
##   Awake：物体第一次处于激活状态时（加进场景树那一刻，或之后第一次 SetActive(true)），enabled=false 也调
##   OnEnable / OnDisable：组件 enabled 或物体激活状态变化时
##   Start：下一个物理帧 / 渲染帧最前面（U 的 Start 队列，和 Unity 一样在第一个 FixedUpdate 之前），最晚第一次 Update / FixedUpdate 之前
##   Update / LateUpdate / FixedUpdate：脚本里定义了才开处理（省得几百个空节点每帧跑）
## 脚本里的方法名照抄 C#（Awake / Start / Update / OnTriggerEnter2D …），这样移植时能一行对一行。
class_name UB
extends Node

## @export_storage：导出时场景重新打包只保留带存储标记的属性，不标的话场景里的 enabled = false 在 release / 真机包里丢掉
@export_storage var enabled := true:
	set(v):
		if v == enabled:
			return
		enabled = v
		if not _awoken or not U.active_h(self):
			return
		if v:
			_u_enable()
		else:
			_u_disable()

var _awoken := false
var _started := false
var _enabled_called := false
## 协程代数：StopAllCoroutines / StopCoroutine 时加一，协程每次 await 回来对一下，不对就退出
var _co_gen := 0

## gameObject
var go: Node:
	get:
		return get_parent()

func _ready() -> void:
	# 只有 Start 没有 Update 的组件也要开一帧处理，等 Start 调完再关
	set_process(has_method("Update") or has_method("LateUpdate") or has_method("Start"))
	set_physics_process(has_method("FixedUpdate"))
	if U.active_h(self):
		_u_awake()

## U.set_active 激活一棵子树时调
func _u_activate() -> void:
	if not _awoken:
		_u_awake()
	elif enabled:
		_u_enable()

func _u_deactivate() -> void:
	if _awoken and enabled:
		_u_disable()

func _u_awake() -> void:
	_awoken = true
	if has_method("Awake"):
		call("Awake")
	if enabled and is_inside_tree():
		_u_enable()
		U.queue_start(self)  # Start 在下一个物理帧 / 渲染帧最前面调（见 u.gd「Start 队列」）

func _u_enable() -> void:
	if _enabled_called:
		return
	_enabled_called = true
	if has_method("OnEnable"):
		call("OnEnable")

func _u_disable() -> void:
	if not _enabled_called:
		return
	_enabled_called = false
	if has_method("OnDisable"):
		call("OnDisable")

func _ensure_start() -> bool:
	if not enabled or not _awoken:
		return false
	if not _started:
		_started = true
		if has_method("Start"):
			call("Start")
	return true

## 有没有 Update / LateUpdate 第一次用时查一次记下（脚本运行中不会换），省掉每帧每个脚本几次 has_method（EXP-0078 p14）
var _upd := -1

func _process(_d: float) -> void:
	if not _ensure_start():
		return
	if _upd < 0:
		_upd = (1 if has_method("Update") else 0) | (2 if has_method("LateUpdate") else 0)
	if _upd == 0:
		set_process(false)
		return
	if _upd & 1:
		call(&"Update")
	if _upd & 2:
		U.late(self)

func _physics_process(_d: float) -> void:
	if not _ensure_start():
		return
	call("FixedUpdate")

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		if _awoken and has_method("OnDestroy"):
			call("OnDestroy")

# ---------------- 常用写法 ----------------

## transform.position（Unity 单位，世界坐标）
var position: Vector2:
	get:
		return U.pos(go)
	set(v):
		U.set_pos(go, v)

## GetComponent<T>()：先找同一物体，再找物体本身
func get_component(t) -> Node:
	return U.comp(go, t)

func get_component_in_parent(t) -> Node:
	return U.comp_in_parent(go, t)

func get_component_in_children(t) -> Node:
	return U.comp_in_children(go, t)

func compare_tag(tag: String) -> bool:
	return U.compare_tag(go, tag)

## StopAllCoroutines：正在 await 的协程回来后发现代数变了就退出
func stop_all_coroutines() -> void:
	_co_gen += 1

## Destroy(gameObject)
func destroy_go(t := 0.0) -> void:
	U.destroy(go, t)

func is_active_and_enabled() -> bool:
	return enabled and U.active_h(self)
