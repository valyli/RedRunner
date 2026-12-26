## UICoinImage.cs（继承 Image）的移植。场景里这个 Image 组件是关着的（m_Enabled=0），原版 Start 不会跑，这里同样不会跑。
extends UB

@export var m_ParticleSystem: Node

func Start() -> void:
	var gm := GameManager.Singleton
	if gm == null:
		push_error("UICoinImage: GameManager not found in scene; coin UI will be disabled.")
		enabled = false
		return
	gm.m_Coin.add_event_and_fire(Coin_OnCoinCollected, self)

func Coin_OnCoinCollected(_v: int) -> void:
	var animator := go.get_node_or_null("Animator")
	if animator != null:
		animator.set_trigger("Collect")

func PlayParticleSystem(_a = null) -> void:
	U.ps_play(m_ParticleSystem)
