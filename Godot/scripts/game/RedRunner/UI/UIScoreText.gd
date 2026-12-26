## UIScoreText.cs 的移植：破纪录时播一次 Collect 动画。
extends UIText

var m_Collected := false

func Awake() -> void:
	GameManager.OnScoreChanged.append(GameManager_OnScoreChanged)
	GameManager.OnReset.append(GameManager_OnReset)

func OnDestroy() -> void:
	GameManager.OnScoreChanged.erase(GameManager_OnScoreChanged)
	GameManager.OnReset.erase(GameManager_OnReset)

func GameManager_OnReset() -> void:
	m_Collected = false

func GameManager_OnScoreChanged(newScore: float, highScore: float, _lastScore: float) -> void:
	text = Extensions.ToLength(newScore)
	if newScore > highScore and not m_Collected:
		m_Collected = true
		go.get_node("Animator").set_trigger("Collect")
