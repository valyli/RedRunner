## UIManager.cs 的移植。光标贴图：Unity Cursor.SetCursor → Input.set_custom_mouse_cursor。
class_name UIManager
extends UB

static var Singleton: UIManager

@export var m_Screens: Array = []
@export var m_CursorDefaultTexture: Texture2D
@export var m_CursorClickTexture: Texture2D
@export var m_CursorHideDelay: float = 1.0

var m_ActiveScreen: Node
var m_ActiveWindow: Node
var cursorTimer := 0.0
var lastCursorPosition := Vector2.ZERO

var UISCREENS: Array:
	get: return m_Screens

func GetUIScreen(screenInfo: int) -> Node:
	for s in m_Screens:
		if s != null and s.ScreenInfo == screenInfo:
			return s
	return null

func Awake() -> void:
	if Singleton != null and is_instance_valid(Singleton) and Singleton != self:
		destroy_go()
		return
	Singleton = self
	# 场景里存的是节点路径，这里换成节点
	var arr: Array = []
	for p in m_Screens:
		arr.append(get_node(p) if p is NodePath else p)
	m_Screens = arr
	_set_cursor(m_CursorDefaultTexture)

func Start() -> void:
	Init()

func Init() -> void:
	OpenScreen(GetUIScreen(UIScreen.UIScreenInfo.LOADING_SCREEN))

var _mouse_down := false

func Update() -> void:
	if U.get_button_down("Cancel"):
		var pauseScreen := GetUIScreen(UIScreen.UIScreenInfo.PAUSE_SCREEN)
		var ingameScreen := GetUIScreen(UIScreen.UIScreenInfo.IN_GAME_SCREEN)
		if not pauseScreen.IsOpen:
			if m_ActiveScreen == ingameScreen:
				if IsAsScreenOpen():
					CloseAllScreens()
				OpenScreen(pauseScreen)
				GameManager.Singleton.StopGame()
		else:
			if m_ActiveScreen == pauseScreen:
				CloseScreen(pauseScreen)
				OpenScreen(ingameScreen)
				GameManager.Singleton.ResumeGame()
	# 桌面上的光标：按下换贴图、静止一段时间隐藏（手机上没有光标，不影响）
	if OS.has_feature("pc"):
		var down := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
		var was := _mouse_down
		_mouse_down = down
		if down and not was:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			cursorTimer = 0.0
			_set_cursor(m_CursorClickTexture)
		elif was and not down:
			_set_cursor(m_CursorDefaultTexture)
		var mp := get_viewport().get_mouse_position()
		if lastCursorPosition == mp:
			if cursorTimer < m_CursorHideDelay:
				cursorTimer += U.delta
			elif Input.mouse_mode != Input.MOUSE_MODE_HIDDEN:
				Input.mouse_mode = Input.MOUSE_MODE_HIDDEN
		else:
			if Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			cursorTimer = 0.0
		lastCursorPosition = mp

func _set_cursor(t: Texture2D) -> void:
	if t != null and OS.has_feature("pc") and DisplayServer.get_name() != "headless":
		# 转换工具给贴图统一用了显存压缩，光标要未压缩的图，这里解压一份
		# 直接从源 png 读（压缩纹理在不支持 ETC2 的桌面上 get_image 会报转换错误）；读不到再退回 get_image
		var img: Image = Image.load_from_file(t.resource_path) if FileAccess.file_exists(t.resource_path) else null
		if img == null:
			img = t.get_image()
			if img != null and img.is_compressed():
				img.decompress()
		Input.set_custom_mouse_cursor(ImageTexture.create_from_image(img) if img != null else t)

func OpenWindow(window: Node) -> void:
	window.Open()
	m_ActiveWindow = window

func CloseWindow(window: Node) -> void:
	if m_ActiveWindow == window:
		m_ActiveWindow = null
	window.Close()

func CloseActiveWindow() -> void:
	if m_ActiveWindow != null:
		CloseWindow(m_ActiveWindow)

func OpenScreen(screen: Node) -> void:
	CloseAllScreens()
	screen.UpdateScreenStatus(true)
	m_ActiveScreen = screen

func CloseScreen(screen: Node) -> void:
	if m_ActiveScreen == screen:
		m_ActiveScreen = null
	screen.UpdateScreenStatus(false)

func CloseAllScreens() -> void:
	for s in m_Screens:
		CloseScreen(s)

func IsAsScreenOpen() -> bool:
	for s in m_Screens:
		if s.IsOpen:
			return true
	return false
