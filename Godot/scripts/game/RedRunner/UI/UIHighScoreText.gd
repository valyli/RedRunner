## UIHighScoreText.cs 的移植。
extends UIText

func Awake() -> void:
	GameManager.OnScoreChanged.append(GameManager_OnScoreChanged)

func OnDestroy() -> void:
	GameManager.OnScoreChanged.erase(GameManager_OnScoreChanged)

func GameManager_OnScoreChanged(_newScore: float, highScore: float, _lastScore: float) -> void:
	text = Extensions.ToLength(highScore)
