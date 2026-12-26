## UISoundButton.cs 的移植：按下切换声音开关，图标跟着变。
extends UIButton

@export var m_DisabledSoundSprite: Texture2D
var m_DefaultSprite: Texture2D

func Awake() -> void:
	m_DefaultSprite = go.texture
	GameManager.OnAudioEnabled.append(GameManager_OnAudioEnabled)
	super.Awake()

func OnDestroy() -> void:
	GameManager.OnAudioEnabled.erase(GameManager_OnAudioEnabled)

func OnPointerDown(e = null) -> void:
	GameManager.Singleton.ToggleAudioEnabled()
	super.OnPointerDown(e)

func GameManager_OnAudioEnabled(active: bool) -> void:
	go.texture = m_DefaultSprite if active else m_DisabledSoundSprite
