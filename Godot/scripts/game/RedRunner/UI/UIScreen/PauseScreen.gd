## PauseScreen.cs 的移植（SoundButton / ExitButton 由按钮自己的脚本和 m_OnClick 处理）。
extends UIScreen

@export var ResumeButton: Node
@export var HomeButton: Node
@export var SoundButton: Node
@export var ExitButton: Node

func Start() -> void:
	ResumeButton.set_button_action(func():
		UIManager.Singleton.OpenScreen(UIManager.Singleton.GetUIScreen(UIScreenInfo.IN_GAME_SCREEN))
		GameManager.Singleton.StartGame())
	HomeButton.set_button_action(func(): GameManager.Singleton.Init())
