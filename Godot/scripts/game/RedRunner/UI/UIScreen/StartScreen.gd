## StartScreen.cs 的移植。Button.SetButtonAction → UIButton.set_button_action。
extends UIScreen

@export var PlayButton: Node
@export var HelpButton: Node
@export var InfoButton: Node
@export var ExitButton: Node

func Start() -> void:
	PlayButton.set_button_action(func():
		var uiManager := UIManager.Singleton
		var inGame := uiManager.GetUIScreen(UIScreenInfo.IN_GAME_SCREEN)
		if inGame != null:
			uiManager.OpenScreen(inGame)
			GameManager.Singleton.StartGame())
	ExitButton.set_button_action(func(): GameManager.Singleton.ExitGame())
