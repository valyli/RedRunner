## CameraControl.cs 的移植（镜头平移 + 抖动辅助；本游戏场景里没用到，只在 CameraMainAxis 预制体里挂着）。
class_name CameraControl
extends UB

@export var MoveSpeed: float = 10.0
@export var SnapDistance: float = 0.25
@export var MainAxis: Node
@export var ShakeAxis: Node

var IsMoving := false
var _newPosition := Vector2.ZERO
var _currentMoveSpeed := 0.0
var _isShaking := false
var _shakeCount := 0
var _shakeIntensity := 0.0
var _shakeSpeed := 0.0
var _baseX := 0.0
var _baseY := 0.0
var _nextShakePosition := Vector2.ZERO

var IsShaking: bool:
	get: return _isShaking

func Start() -> void:
	enabled = false
	var lp := U.lpos(ShakeAxis)
	_baseX = lp.x
	_baseY = lp.y

func Update() -> void:
	if not enabled:
		return
	if IsMoving:
		U.set_pos(MainAxis, U.move_towards(U.pos(MainAxis), _newPosition, U.delta * _currentMoveSpeed))
		if U.pos(MainAxis).distance_to(_newPosition) < SnapDistance:
			U.set_pos(MainAxis, _newPosition)
			IsMoving = false
			if not _isShaking:
				enabled = false
	if _isShaking:
		U.set_lpos(ShakeAxis, U.move_towards(U.lpos(ShakeAxis), _nextShakePosition, U.delta * _shakeSpeed))
		if U.lpos(ShakeAxis).distance_to(_nextShakePosition) < _shakeIntensity / 5.0:
			_shakeCount -= 1
			if _shakeCount <= 0:
				_isShaking = false
				U.set_lpos(ShakeAxis, Vector2(_baseX, _baseY))
				if not IsMoving:
					enabled = false
			elif _shakeCount <= 1:
				_nextShakePosition = Vector2(_baseX, _baseY)
			else:
				DetermineNextShakePosition()

func Move(x: float, y: float, speed := 0.0) -> void:
	_currentMoveSpeed = speed if speed > 0.0 else MoveSpeed
	var p := U.pos(go)
	_newPosition = Vector2(p.x + x, p.y + y)
	IsMoving = true
	enabled = true

func SetPosition(p: Vector2) -> void:
	U.set_pos(MainAxis, p)

func Shake(intensity: float, shakes: int, speed: float) -> void:
	enabled = true
	_isShaking = true
	_shakeCount = shakes
	_shakeIntensity = intensity
	_shakeSpeed = speed
	DetermineNextShakePosition()

func DetermineNextShakePosition() -> void:
	_nextShakePosition = Vector2(randf_range(-_shakeIntensity, _shakeIntensity), randf_range(-_shakeIntensity, _shakeIntensity))
