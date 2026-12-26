## PathDefinition.cs 的移植。C# 的 IEnumerator<PathPoint>（来回走的无限迭代器）改成一个小对象：current / move_next()。
## 编辑器里按子物体刷新 m_Points 的那段（#if UNITY_EDITOR）不搬。
class_name PathDefinition
extends UB

@export var m_Points: Array = []
@export var m_UseGlobalDelay: bool = false
@export var m_GlobalDelay: float = 0.0
@export var m_ContinueToStart: bool = false
var m_CurrentPointIndex := 0

var Points: Array:
	get: return m_Points
var UseGlobalDelay: bool:
	get: return m_UseGlobalDelay
var GlobalDelay: float:
	get: return m_GlobalDelay
var ContinueToStart: bool:
	get: return m_ContinueToStart
var CurrentPointIndex: int:
	get: return m_CurrentPointIndex

func Awake() -> void:
	# 场景里存的是 NodePath 数组，这里解析成节点
	for i in m_Points.size():
		if m_Points[i] is NodePath:
			m_Points[i] = get_node_or_null(m_Points[i])

class PathEnum:
	var d: PathDefinition
	var index := 0
	var direction := 1
	var started := false
	var current: Node = null

	func move_next() -> bool:
		var pts: Array = d.m_Points
		if pts == null or pts.size() < 1:
			current = null
			return false
		if not started:
			started = true
			index = 0
			direction = 1
			d.m_CurrentPointIndex = index
		elif pts.size() != 1:
			if index <= 0:
				direction = 1
			elif index >= pts.size() - 1:
				direction = -1
			if index == pts.size() - 1 and d.m_ContinueToStart:
				index = 0
			else:
				index = index + direction
			d.m_CurrentPointIndex = index
		current = pts[index]
		return true

func GetPathEnumerator() -> PathEnum:
	var e := PathEnum.new()
	e.d = self
	return e
