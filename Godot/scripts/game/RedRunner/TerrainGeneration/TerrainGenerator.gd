## TerrainGenerator.cs 的移植（含跑测改动，标「跑测」的行对应 BENCH-CHANGES / BENCH-SPEC 第 3、8 节）。
## 和 C# 的差别：
## - 预制体在 Godot 里是 PackedScene，没有"预制体上的组件"可以直接读字段；这里第一次用到时实例化一份读
##   Block 组件的 Width / Probability / MinWidth / MaxWidth 和根节点的 y、z（_info），之后缓存。
## - Unity 的 float 是 32 位，GDScript 是 64 位。为了 block 事件的 x 和 Unity 逐位一致，m_CurrentX 的累加、
##   权重比较都按 32 位舍入（_f32）。
## - 背景块的 z（远景深度）决定它放进哪个视差 CanvasLayer（U.px_layer）。
class_name TerrainGenerator
extends UB

static var Singleton: TerrainGenerator

@export var m_Settings: TerrainGenerationSettings
@export var m_DestroyRange := 100.0
@export var m_GenerateRange := 100.0
@export var m_BackgroundGenerateRange := 200.0
@export var m_Character: Node

var m_Blocks := {}            # Vector2(x, y) → Block 组件
var m_BackgroundBlocks := {}
var m_BackgroundLayers: Array = []
var m_PreviousX := 0.0
var m_CurrentX := 0.0
var m_FathestBackgroundX := 0.0
var m_GeneratedStartBlocksCount := 0
var m_GeneratedMiddleBlocksCount := 0
var m_GeneratedEndBlocksCount := 0
var m_LastBlock: Node
var m_LastBackgroundBlock: Node
var m_RemoveTime := 0.0
var m_Reset := false

static var _infos := {}

var PreviousX: float:
	get: return m_PreviousX
var CurrentX: float:
	get: return m_CurrentX
var Settings: TerrainGenerationSettings:
	get: return m_Settings

static func _f32(v: float) -> float:
	var a := PackedFloat32Array([v])
	return a[0]

## 预制体上 Block 组件的字段（预制体名 = 文件名，和 Unity 的 prefab.name 一样）
static func _info(ps: PackedScene) -> Dictionary:
	if _infos.has(ps):
		return _infos[ps]
	var n := ps.instantiate()
	var b: Node = null
	for c in n.get_children():
		if c is Block:
			b = c
			break
	var d := {"name": ps.resource_path.get_file().get_basename(), "width": _f32(b.m_Width) if b else 0.0,
		"probability": _f32(b.m_Probability) if b else 1.0, "min": b.get("m_MinWidth") if b else 1.0,
		"max": b.get("m_MaxWidth") if b else 1.0, "y": U.u(n.position).y if n is Node2D else 0.0,
		"z": float(n.get_meta("uz", 0.0))}
	n.free()
	_infos[ps] = d
	return d

func Awake() -> void:
	if Singleton != null and is_instance_valid(Singleton):
		destroy_go()
		return
	Singleton = self
	m_Blocks = {}
	m_BackgroundBlocks = {}
	m_BackgroundLayers = []
	for L in m_Settings.BackgroundLayers:
		# 结构体是值类型：复制一份
		m_BackgroundLayers.append({"name": L.name, "Blocks": L.Blocks, "LastBlock": null,
			"CurrentX": float(L.CurrentX), "PreviousX": float(L.PreviousX)})
	GameManager.OnReset.append(Reset)

func Reset() -> void:
	m_Reset = true
	RemoveAll()
	m_CurrentX = 0.0
	m_LastBlock = null
	m_LastBackgroundBlock = null
	for L in m_BackgroundLayers:
		L.CurrentX = 0.0
		L.PreviousX = 0.0
		L.LastBlock = null
	m_FathestBackgroundX = 0.0
	m_Blocks.clear()
	m_BackgroundBlocks.clear()
	m_GeneratedStartBlocksCount = 0
	m_GeneratedMiddleBlocksCount = 0
	m_GeneratedEndBlocksCount = 0
	m_Reset = false

func OnDestroy() -> void:
	if Singleton == self:
		Singleton = null
	GameManager.OnReset.erase(Reset)

func Update() -> void:
	if m_Reset:
		return
	if m_RemoveTime < U.time:
		m_RemoveTime = U.time + 5.0
		Remove()
	Generate()

func _width(b: Node) -> float:
	return b.Width if is_instance_valid(b) else 0.0

func Generate() -> void:
	var char_x: float = U.pos(m_Character.go).x
	if (m_CurrentX < m_Settings.LevelLength or m_Settings.LevelLength <= 0) \
			and not Bench.SkipRoll(m_LastBlock, m_CurrentX, char_x + m_GenerateRange):  # 跑测：不生成块的帧不掷骰子
		var isEnd := false
		var isStart := false
		var isMiddle := false
		var block: PackedScene = null
		var current := Vector2(m_CurrentX, 0.0)
		var newX := 0.0
		if m_GeneratedStartBlocksCount < m_Settings.StartBlocksCount or m_Settings.StartBlocksCount <= 0:
			isStart = true
			block = ChooseFrom(m_Settings.StartBlocks, Bench.TerrainRng)
		elif m_GeneratedMiddleBlocksCount < m_Settings.MiddleBlocksCount or m_Settings.MiddleBlocksCount <= 0:
			isMiddle = true
			block = ChooseFrom(m_Settings.MiddleBlocks, Bench.TerrainRng)
		elif m_GeneratedEndBlocksCount < m_Settings.EndBlocksCount or m_Settings.EndBlocksCount <= 0:
			isEnd = true
			block = ChooseFrom(m_Settings.EndBlocks, Bench.TerrainRng)
		if m_LastBlock != null:
			newX = _f32(m_CurrentX + _width(m_LastBlock))
		else:
			newX = 0.0
		if block != null and (m_LastBlock == null or newX < char_x + m_GenerateRange):
			if isStart:
				if m_Settings.StartBlocksCount > 0:
					m_GeneratedStartBlocksCount += 1
			elif isMiddle:
				if m_Settings.MiddleBlocksCount > 0:
					m_GeneratedMiddleBlocksCount += 1
			elif isEnd:
				if m_Settings.EndBlocksCount > 0:
					m_GeneratedEndBlocksCount += 1
			CreateBlock(block, current)
	for i in m_BackgroundLayers.size():
		var L: Dictionary = m_BackgroundLayers[i]
		var generate: bool = Bench.On or randi_range(0, 1) == 1
		if not generate or Bench.SkipRoll(L.LastBlock, L.CurrentX, char_x + m_BackgroundGenerateRange):
			continue
		var current := Vector2(L.CurrentX, 0.0)
		var block: PackedScene = ChooseFrom(L.Blocks, Bench.BackgroundRng)
		var newX := 0.0
		if L.LastBlock != null and is_instance_valid(L.LastBlock):
			newX = _f32(L.CurrentX + L.LastBlock.Width)
		else:
			newX = 0.0
		if block != null and (L.LastBlock == null or newX < char_x + m_BackgroundGenerateRange):
			CreateBackgroundBlock(block, current, L, i)

func Remove() -> void:
	# 原版判断条件是 块.x − m_CurrentX > m_DestroyRange，块永远在 m_CurrentX 左边，实际上从来不删（照抄）
	var to_remove: Array = []
	for k in m_Blocks:
		var b = m_Blocks[k]
		if U.pos(b.go).x - m_CurrentX > m_DestroyRange:
			to_remove.append(b)
	var bg_remove: Array = []
	for k in m_BackgroundBlocks:
		var b = m_BackgroundBlocks[k]
		if U.pos(b.go).x - m_FathestBackgroundX > m_DestroyRange:
			bg_remove.append(b)
	for b in to_remove:
		RemoveBlock(b)
	for b in bg_remove:
		RemoveBackgroundBlock(b)

func RemoveAll() -> void:
	for b in m_Blocks.values():
		RemoveBlock(b)
	for b in m_BackgroundBlocks.values():
		RemoveBackgroundBlock(b)

func RemoveBlock(block: Node) -> void:
	block.OnRemove(self)
	var key = m_Blocks.find_key(block)
	block.go.queue_free()
	m_Blocks.erase(key)

func RemoveBackgroundBlock(block: Node) -> void:
	block.OnRemove(self)
	var key = m_BackgroundBlocks.find_key(block)
	var g: Node = block.go
	g.queue_free()
	m_BackgroundBlocks.erase(key)

func _block_comp(n: Node) -> Node:
	for c in n.get_children():
		if c is Block:
			return c
	return null

func CreateBlock(blockPrefab: PackedScene, position_: Vector2) -> bool:
	if blockPrefab == null:
		return false
	var inst: Node = U.instantiate(blockPrefab, position_)
	var block: Node = _block_comp(inst)
	m_PreviousX = m_CurrentX
	m_CurrentX = _f32(m_CurrentX + _f32(block.Width))
	m_Blocks[position_] = block
	m_LastBlock = block
	Bench.OnBlock(_info(blockPrefab).name, position_.x)  # 跑测：block 事件
	return true

func CreateBackgroundBlock(blockPrefab: PackedScene, position_: Vector2, layer: Dictionary, _layerIndex: int) -> bool:
	if blockPrefab == null:
		return false
	var info := _info(blockPrefab)
	position_.y = info.y
	# 远景：按预制体的 z 放进对应视差层（Unity 里是透视相机按深度缩小、慢速移动）
	var inst: Node = U.instantiate(blockPrefab, position_, U.px_layer(info.z))
	var block: Node = _block_comp(inst)
	var width: float
	if Bench.On:
		width = _f32(Bench.BackgroundRng.rangef(block.MinWidth, block.MaxWidth))  # 跑测：背景流
	else:
		width = _f32(randf_range(block.MinWidth, block.MaxWidth))
	layer.PreviousX = layer.CurrentX
	layer.CurrentX = _f32(layer.CurrentX + width)
	block.Width = width
	layer.LastBlock = block
	m_BackgroundBlocks[Vector3(position_.x, position_.y, info.z)] = block
	if layer.CurrentX > m_FathestBackgroundX:
		m_FathestBackgroundX = layer.CurrentX
	return true

func GetCharacterBlock() -> Node:
	var cx: float = U.pos(m_Character.go).x
	for k in m_Blocks:
		var b = m_Blocks[k]
		if k.x <= cx and k.x + b.Width > cx:
			return b
	return null

## ChooseFrom：按权重挑。跑测模式用指定的随机数流（权重按 double 累加，和 C# BenchHooks.ChooseFrom 一样）
static func ChooseFrom(blocks: Array, bench_rng: Mulberry32 = null) -> PackedScene:
	if blocks.size() <= 0:
		return null
	if bench_rng != null:
		var total := 0.0
		for b in blocks:
			total += _info(b).probability
		var rp := bench_rng.next01() * total
		for b in blocks:
			var p: float = _info(b).probability
			if rp < p:
				return b
			rp -= p
		return blocks[blocks.size() - 1]
	var total32 := 0.0
	for b in blocks:
		total32 = _f32(total32 + _info(b).probability)
	var randomPoint := _f32(randf() * total32)
	for b in blocks:
		var p: float = _info(b).probability
		if randomPoint < p:
			return b
		randomPoint = _f32(randomPoint - p)
	return blocks[blocks.size() - 1]
