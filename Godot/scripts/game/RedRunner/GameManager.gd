## GameManager.cs 的移植。静态事件 → 静态 Callable 数组；Property<int> → UProperty；
## SaveGameFree → U.save_*（ConfigFile）；Time.timeScale → U.time_scale（= Engine.time_scale）。
class_name GameManager
extends UB

static var OnReset: Array = []          # func()
static var OnScoreChanged: Array = []   # func(newScore, highScore, lastScore)
static var OnAudioEnabled: Array = []   # func(active)

static var Singleton: GameManager

@export var m_MainCharacter: Node
@export var m_ShareText := ""
@export var m_ShareUrl := ""

var m_StartScoreX := 0.0
var m_HighScore := 0.0
var m_LastScore := 0.0
var m_Score := 0.0
var m_GameStarted := false
var m_GameRunning := false
var m_AudioEnabled := true
var m_Coin := UProperty.new(0)
var _death_gen := 0

var gameStarted: bool:
	get: return m_GameStarted
var gameRunning: bool:
	get: return m_GameRunning
var audioEnabled: bool:
	get: return m_AudioEnabled

static func fire(list: Array, args: Array = []) -> void:
	for cb in list.duplicate():
		if cb.is_valid():
			cb.callv(args)

func Awake() -> void:
	if Singleton != null and is_instance_valid(Singleton):
		destroy_go()
		return
	Singleton = self
	m_Score = 0.0
	m_Coin.value = int(U.save_load("coin", 0))
	SetAudioEnabled(bool(U.save_load("audioEnabled", true)))
	m_LastScore = float(U.save_load("lastScore", 0.0))
	m_HighScore = float(U.save_load("highScore", 0.0))
	get_tree().auto_accept_quit = false
	# 安卓返回键：Unity 把它当 Escape 键（UIManager 里 Cancel → 暂停 / 继续），不退出；Godot 默认返回键直接退出，这里关掉
	get_tree().quit_on_go_back = false

func UpdateDeathEvent(isDead: bool) -> void:
	if isDead:
		DeathCrt()
	else:
		_death_gen += 1   # StopCoroutine("DeathCrt")

func DeathCrt() -> void:
	var gen := _death_gen
	m_LastScore = m_Score
	if m_Score > m_HighScore:
		m_HighScore = m_Score
	fire(OnScoreChanged, [m_Score, m_HighScore, m_LastScore])
	await U.wait_realtime(1.5)
	if gen != _death_gen or not is_instance_valid(self):
		return
	EndGame()
	var endScreen = UIManager.Singleton.GetUIScreen(UIScreen.UIScreenInfo.END_SCREEN)
	UIManager.Singleton.OpenScreen(endScreen)

func Start() -> void:
	m_MainCharacter.IsDead.add_event_and_fire(UpdateDeathEvent, self)
	m_StartScoreX = U.pos(m_MainCharacter.go).x
	Init()

func Init() -> void:
	EndGame()
	UIManager.Singleton.Init()
	Load()

func Update() -> void:
	if m_GameRunning:
		var x: float = U.pos(m_MainCharacter.go).x
		if x > m_StartScoreX and x > m_Score:
			m_Score = x
			fire(OnScoreChanged, [m_Score, m_HighScore, m_LastScore])

func Load() -> void:
	var startScreen = UIManager.Singleton.GetUIScreen(UIScreen.UIScreenInfo.START_SCREEN)
	await U.wait_realtime(3.0)
	UIManager.Singleton.OpenScreen(startScreen)

## OnApplicationQuit：Godot 里是关窗 / 返回键退出的通知
func _notification(what: int) -> void:
	super._notification(what)
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		OnApplicationQuit()
		get_tree().quit()
	elif what == NOTIFICATION_WM_GO_BACK_REQUEST:
		U.tap_button("Cancel")

func OnApplicationQuit() -> void:
	if m_Score > m_HighScore:
		m_HighScore = m_Score
	U.save_store("coin", m_Coin.value)
	U.save_store("lastScore", m_Score)
	U.save_store("highScore", m_HighScore)

func ExitGame() -> void:
	OnApplicationQuit()
	get_tree().quit()

func ToggleAudioEnabled() -> void:
	SetAudioEnabled(not m_AudioEnabled)

func SetAudioEnabled(active: bool) -> void:
	m_AudioEnabled = active
	U.set_listener_volume(1.0 if active else 0.0)
	fire(OnAudioEnabled, [active])

func StartGame() -> void:
	m_GameStarted = true
	ResumeGame()

func StopGame() -> void:
	m_GameRunning = false
	U.time_scale = 0.0

func ResumeGame() -> void:
	m_GameRunning = true
	U.time_scale = 1.0

func EndGame() -> void:
	m_GameStarted = false
	StopGame()

func RespawnMainCharacter() -> void:
	RespawnCharacter(m_MainCharacter)

func RespawnCharacter(character: Node) -> void:
	var block: Node = TerrainGenerator.Singleton.GetCharacterBlock()
	if block != null:
		var p := U.pos(block.go)
		p.y += 2.56
		p.x += 1.28
		U.set_pos(character.go, p)
		character.Reset()

func Reset() -> void:
	m_Score = 0.0
	fire(OnReset)

func ShareOnTwitter() -> void:
	Share("https://twitter.com/intent/tweet?text={0}&url={1}")

func ShareOnGooglePlus() -> void:
	Share("https://plus.google.com/share?text={0}&href={1}")

func ShareOnFacebook() -> void:
	Share("https://www.facebook.com/sharer/sharer.php?u={1}")

func Share(url: String) -> void:
	# string.Format 不做转义，原版也一样直接拼
	var u := url.replace("{0}", m_ShareText).replace("{1}", m_ShareUrl)
	if Bench.Share(u):   # G1 场景测试只记网址、不开浏览器
		return
	OS.shell_open(u)
