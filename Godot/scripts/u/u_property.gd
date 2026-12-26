## Utils/Property.cs 的移植：带回调的值。赋值就触发（值没变也触发，和原版一样）。
## 回调登记时带上属主组件 mb：属主被销毁 → 自动移除；属主没激活或 enabled=false → 不调（除非 call_even_if_disabled）。
class_name UProperty
extends RefCounted

var _cbs: Array = []  # [{cb, mb, has_mb, even, prev}]
var _v

func _init(default_value = null) -> void:
	_v = default_value

## AddEvent(Action<T>) / AddEvent(Action<T,T>)：with_prev = true 时回调收 (新值, 旧值)
func add_event(cb: Callable, mb: Node, call_even_if_disabled := false, with_prev := false) -> void:
	_cbs.append({"cb": cb, "mb": mb, "has_mb": mb != null, "even": call_even_if_disabled, "prev": with_prev})

func add_event_and_fire(cb: Callable, mb: Node, call_even_if_disabled := false, with_prev := false) -> void:
	add_event(cb, mb, call_even_if_disabled, with_prev)
	if with_prev:
		cb.call(_v, _v)
	else:
		cb.call(_v)

func remove_event(cb: Callable) -> void:
	_cbs = _cbs.filter(func(e): return e.cb != cb)

func remove_event_mb(mb: Node) -> void:
	_cbs = _cbs.filter(func(e): return e.mb != mb)

func remove_all_events() -> void:
	_cbs.clear()

func fire() -> void:
	_change(_v)

var value:
	get:
		return _v
	set(nv):
		_change(nv)

func _change(nv, only_mb: Node = null) -> void:
	var old = _v
	_v = nv
	for e in _cbs.duplicate():
		if e.has_mb and not is_instance_valid(e.mb):
			continue
		var ok: bool = not e.has_mb or e.even or (U.active_h(e.mb) and e.mb.get("enabled") != false)
		if ok and (only_mb == null or e.mb == only_mb):
			if e.prev:
				e.cb.call(_v, old)
			else:
				e.cb.call(_v)
	# 属主已销毁的回调移除（原版 RemoveAll 里 Mb == null 的分支）
	_cbs = _cbs.filter(func(e): return not e.has_mb or is_instance_valid(e.mb))
