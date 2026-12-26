## UICoinText.cs 的移植。
extends UIText

@export var m_CoinTextFormat: String = "x {0}"

func Start() -> void:
	var gm := GameManager.Singleton
	if gm == null:
		push_error("UICoinText: GameManager not found in scene; coin UI will be disabled.")
		enabled = false
		return
	gm.m_Coin.add_event_and_fire(UpdateCoinsText, self)

func UpdateCoinsText(newCoinValue: int) -> void:
	var animator := go.get_node_or_null("Animator")
	if animator != null:
		animator.set_trigger("Collect")
	text = m_CoinTextFormat.replace("{0}", str(newCoinValue))
