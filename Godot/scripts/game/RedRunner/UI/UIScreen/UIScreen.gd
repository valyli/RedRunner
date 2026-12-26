## UIScreen.cs 的移植（UIScreenInfo 枚举原来在 UIManager.cs 里，这里放到 UIScreen 上）。
class_name UIScreen
extends UB

enum UIScreenInfo { LOADING_SCREEN, START_SCREEN, END_SCREEN, PAUSE_SCREEN, IN_GAME_SCREEN }

@export var ScreenInfo: int = 0
@export var m_Animator: Node
@export var m_CanvasGroup: Node

var IsOpen := false

func UpdateScreenStatus(open: bool) -> void:
	m_Animator.set_bool("Open", open)
	m_CanvasGroup.interactable = open
	m_CanvasGroup.blocks_raycasts = open
	IsOpen = open
