## ObjectPool.cs 的移植。m_pools 在场景里是字典数组 {m_tag, m_prefab(PackedScene), m_size}。
class_name ObjectPool
extends UB

enum PoolTag { None = 0, Coins = 1, ChestCoins = 2 }

static var Instance: ObjectPool

@export var m_pools: Array = []
var m_poolDictionary := {}        # tag → Array[Collectable]（当队列用）
var m_poolPrefabDictionary := {}  # tag → 池配置

func Awake() -> void:
	if Instance != null and is_instance_valid(Instance) and Instance != self:
		push_warning("More than one ObjectPool in the scene; using the first one.")
		return
	Instance = self
	Initialize()

func OnDestroy() -> void:
	if Instance == self:
		Instance = null

func HasPool(tag: int) -> bool:
	return m_poolDictionary.has(tag)

func Initialize() -> void:
	m_poolDictionary = {}
	m_poolPrefabDictionary = {}
	for pool in m_pools:
		var q: Array = []
		for i in int(pool.m_size):
			var obj := _make(pool.m_prefab)
			U.set_active(obj.go, false)
			q.append(obj)
		m_poolDictionary[int(pool.m_tag)] = q
		if not m_poolPrefabDictionary.has(int(pool.m_tag)):
			m_poolPrefabDictionary[int(pool.m_tag)] = pool
		else:
			push_warning("Duplicate pool tag %d detected in pool prefabs." % int(pool.m_tag))

## Instantiate(prefab) + SetParent(transform)：先挂到池物体下（Unity 实例化时 Awake 立刻执行，这里同样加进树就 Awake）
func _make(ps: PackedScene) -> Collectable:
	var n := U.instantiate(ps, null, go)
	return U.comp(n, Collectable) as Collectable

func SpawnFromPool(tag: int, p: Vector2, _rot = null) -> Collectable:
	if not HasPool(tag):
		push_warning("Pool with tag %d doesn't exist." % tag)
		return null
	var q: Array = m_poolDictionary[tag]
	var obj: Collectable = null
	if q.size() > 0:
		obj = q.pop_front()
	elif m_poolPrefabDictionary.has(tag):
		obj = _make(m_poolPrefabDictionary[tag].m_prefab)
	if obj != null:
		U.set_pos(obj.go, p)
		(obj.go as Node2D).rotation = 0.0
		if obj.go is RigidBody2D:
			obj.go.reset_physics_interpolation()
		U.set_active(obj.go, true)
		obj.OnSpawn(tag)
	return obj

func ReturnToPool(tag: int, obj: Collectable, delay: float) -> void:
	var gen := _co_gen
	await U.wait(delay)
	if gen != _co_gen or obj == null or not is_instance_valid(obj):
		return
	if not HasPool(tag):
		push_warning("Pool with tag %d doesn't exist." % tag)
		return
	U.set_active(obj.go, false)
	U.set_parent(obj.go, go)
	m_poolDictionary[tag].append(obj)
