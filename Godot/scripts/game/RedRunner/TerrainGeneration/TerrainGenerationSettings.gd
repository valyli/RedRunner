## TerrainGenerationSettings.cs（ScriptableObject）→ Resource。字段由转换工具从 .asset 写进 Generation Settings.tres。
class_name TerrainGenerationSettings
extends Resource

@export var m_LevelLength := 200.0
@export var m_StartBlocksCount := 1
@export var m_MiddleBlocksCount := -1
@export var m_EndBlocksCount := 1
@export var m_StartBlocks: Array = []   # PackedScene（带 DefaultBlock 组件的预制体）
@export var m_MiddleBlocks: Array = []
@export var m_EndBlocks: Array = []
## BackgroundLayer 结构体数组：{name, Blocks: [PackedScene], LastBlock, CurrentX, PreviousX}
@export var m_BackgroundLayers: Array = []

var LevelLength: float:
	get: return m_LevelLength
var StartBlocksCount: int:
	get: return m_StartBlocksCount
var MiddleBlocksCount: int:
	get: return m_MiddleBlocksCount
var EndBlocksCount: int:
	get: return m_EndBlocksCount
var StartBlocks: Array:
	get: return m_StartBlocks
var MiddleBlocks: Array:
	get: return m_MiddleBlocks
var EndBlocks: Array:
	get: return m_EndBlocks
var BackgroundLayers: Array:
	get: return m_BackgroundLayers
