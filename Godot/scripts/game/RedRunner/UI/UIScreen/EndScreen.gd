## EndScreen.cs 的移植（HomeButton / ExitButton 在原版里没绑动作，照抄）。
extends UIScreen

@export var ResetButton: Node
@export var HomeButton: Node
@export var ExitButton: Node

func Start() -> void:
	ResetButton.set_button_action(func():
		GameManager.Singleton.Reset()
		UIManager.Singleton.OpenScreen(UIManager.Singleton.GetUIScreen(UIScreenInfo.IN_GAME_SCREEN))
		GameManager.Singleton.StartGame())
