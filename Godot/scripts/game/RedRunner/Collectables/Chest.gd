## Chest.cs 的移植（跑测：金币个数和每个金币的冲量走 Bench.ChestRng，BENCH-SPEC 第 3 节）。
## OnChestOpened 是开箱动画里的动画事件。
## Physics2D.IgnoreCollision(角色碰撞体, 金币触发器) 0.3 秒：触发器在 Godot 是 Area2D，没有按物体的碰撞例外，
## 改成金币记下"忽略到什么时候"，这段时间内触发器回调不算；到点后如果角色还在触发器里，补一次进入（和 Unity 恢复后重新报 Enter 一样）。
class_name Chest
extends Collectable

@export var m_Animator: Node
@export var m_Collider2D: Node
@export var m_SpriteRenderer: Node
@export var m_UseOnTriggerEnter2D: bool = true
@export var m_MinimumCoins: int = 5
@export var m_MaximumCoins: int = 10
@export var m_CoinRigidbody2D: PackedScene
@export var m_SpawnPoint: Node
@export var m_ParticleSystem: Node
@export var m_RandomForceYMinimum: float = -10.0
@export var m_RandomForceYMaximum: float = 10.0
@export var m_RandomForceXMinimum: float = -10.0
@export var m_RandomForceXMaximum: float = 10.0
var m_CurrentCharacter: Character

func OnCollisionEnter2D(c: Dictionary) -> void:
	var character := U.comp(c.collider, Character) as Character
	if not m_UseOnTriggerEnter2D and character != null:
		m_CurrentCharacter = character
		Collect()

func OnTriggerEnter2D(other: Node) -> void:
	var character := U.comp(other, Character) as Character
	if m_UseOnTriggerEnter2D and character != null:
		m_CurrentCharacter = character
		Collect()

func Collect() -> void:
	m_Animator.set_bool("Open", true)

func OnChestOpened(_arg = null) -> void:
	AudioManager.Singleton.PlayChestSound(position)
	U.ps_play(m_ParticleSystem)
	# Random.Range(int, int) 不含上限，rangei 同样
	var coinsCount: int = Bench.ChestRng.rangei(m_MinimumCoins, m_MaximumCoins) if Bench.ChestRng != null else randi_range(m_MinimumCoins, m_MaximumCoins - 1)
	for i in coinsCount:
		var coin := SpawnCoin()
		var x: float = Bench.ChestRng.rangef(m_RandomForceXMinimum, m_RandomForceXMaximum) if Bench.ChestRng != null else randf_range(m_RandomForceXMinimum, m_RandomForceXMaximum)
		var y: float = Bench.ChestRng.rangef(m_RandomForceYMinimum, m_RandomForceYMaximum) if Bench.ChestRng != null else randf_range(m_RandomForceYMinimum, m_RandomForceYMaximum)
		U.add_impulse(coin.m_Rigidbody2D, Vector2(x, y))
		if m_CurrentCharacter != null:
			IgnoreAndEnableCollision(m_CurrentCharacter, coin)

func SpawnCoin() -> CoinRigidbody2D:
	var pool := ObjectPool.Instance
	var sp := U.pos(m_SpawnPoint)
	if pool != null and pool.HasPool(ObjectPool.PoolTag.ChestCoins):
		var pooled := pool.SpawnFromPool(ObjectPool.PoolTag.ChestCoins, sp) as CoinRigidbody2D
		if pooled != null:
			U.set_parent(pooled.go, go)
			return pooled
	var n := U.instantiate(m_CoinRigidbody2D, sp, go)
	return U.comp(n, CoinRigidbody2D) as CoinRigidbody2D

func IgnoreAndEnableCollision(character: Character, coin: Coin) -> void:
	coin.ignore_until(character, 0.3)

func ReturnToPool() -> void:
	pass
