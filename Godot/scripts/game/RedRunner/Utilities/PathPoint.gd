## PathPoint.cs 的移植：路径上的一个点（位置 = 所在物体）。
class_name PathPoint
extends UB

enum MoveType { MoveTowards, Lerp, SmoothDamp, Acceleration }

@export var moveType: int = MoveType.MoveTowards
@export var delay: float = 0.0
@export var speed: float = 1.0
@export var smoothTime: float = 0.3
@export var acceleration: float = 1.0
@export var maxSpeed: float = 60.0
