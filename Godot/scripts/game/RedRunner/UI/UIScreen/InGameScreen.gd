## InGameScreen.cs 的移植。
extends UIScreen

@export var PauseButton: Node

func Start() -> void:
	PauseButton.set_button_action(func():
		UIManager.Singleton.OpenScreen(UIManager.Singleton.GetUIScreen(UIScreenInfo.PAUSE_SCREEN))
		GameManager.Singleton.StopGame())
