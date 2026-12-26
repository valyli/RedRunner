## RedCharacter.cs 的移植（跑测改动照 BENCH-CHANGES 1～4：掉坑走 Bench.Fall、机器人输入、OnJump 计数、Die 直接返回）。
## Unity → Godot：
##   transform.localScale → U.local_scale / U.set_local_scale（缩放落在 _v 子节点上，刚体本身不缩放）
##   rigidbody.linearVelocity → U.vel / U.set_vel（Unity 单位，y 向上）
##   Animator → u_animator.gd；ParticleSystem → CPUParticles2D（U.ps_*）
##   StartCoroutine(CloseEye) → async 函数 + _co_gen
##   Die(bool) 的两个重载合成一个带默认参数的函数
class_name RedCharacter
extends Character

@export var m_MaxRunSpeed: float = 8.0
@export var m_RunSmoothTime: float = 5.0
@export var m_RunSpeed: float = 5.0
@export var m_WalkSpeed: float = 1.75
@export var m_JumpStrength: float = 10.0
@export var m_Actions: Array = []
@export var m_CurrentActionIndex: int = 0
@export var m_Rigidbody2D: Node
@export var m_Collider2D: Node
@export var m_Animator: Node
@export var m_GroundCheck: Node
@export var m_RunParticleSystem: Node
@export var m_JumpParticleSystem: Node
@export var m_WaterParticleSystem: PackedScene
@export var m_BloodParticleSystem: PackedScene
@export var m_Skeleton: Node
@export var m_RollSpeed: float = 12.0
@export var m_RollDuration: float = 0.4
@export var m_RollCooldown: float = 0.8
@export var m_MainAudioSource: Node
@export var m_FootstepAudioSource: Node
@export var m_JumpAndGroundedAudioSource: Node
@export var m_OnCharacterDead: Array = []   # 场景里有这个 UnityEvent，C# 代码没触发过它（原版就是这样）

var m_ClosingEye := false
var m_Guard := false
var m_Block := false
var m_Speed := Vector2.ZERO
var m_CurrentRunSpeed := 0.0
var m_CurrentSmoothVelocity := 0.0
var m_CurrentFootstepSoundIndex := 0
var m_InitialScale := Vector2.ONE
var m_InitialPosition := Vector2.ZERO
var m_RollTimeRemaining := 0.0
var m_RollCooldownRemaining := 0.0
var m_RollDirection := 1.0

var MaxRunSpeed: float:
	get: return m_MaxRunSpeed
var RunSpeed: float:
	get: return m_RunSpeed
var JumpStrength: float:
	get: return m_JumpStrength
var Speed: Vector2:
	get: return m_Speed
var GroundCheck_: Node:
	get: return m_GroundCheck
var Rigidbody2D_: Node:
	get: return m_Rigidbody2D
var Collider2D_: Node:
	get: return m_Collider2D
var Skeleton_: Node:
	get: return m_Skeleton
var Audio: Node:
	get: return m_MainAudioSource
var CurrentAction: String:
	get: return m_Actions[m_CurrentActionIndex]
var IsRolling: bool:
	get: return m_RollTimeRemaining > 0.0

func Awake() -> void:
	m_InitialPosition = U.pos(go)
	m_InitialScale = U.local_scale(go)
	m_GroundCheck.OnGrounded.append(GroundCheck_OnGrounded)
	m_Skeleton.OnActiveChanged.append(Skeleton_OnActiveChanged)
	IsDead = UProperty.new(false)
	m_ClosingEye = false
	m_Guard = false
	m_Block = false
	m_CurrentFootstepSoundIndex = 0
	GameManager.OnReset.append(GameManager_OnReset)

func OnDestroy() -> void:
	GameManager.OnReset.erase(GameManager_OnReset)

func Update() -> void:
	var gm := GameManager.Singleton
	if not gm.gameStarted or not gm.gameRunning:
		return
	if U.pos(go).y < 0.0:
		if not Bench.Fall(self):   # 跑测：不死，falls+1 并放回
			Die()
	var v := U.vel(m_Rigidbody2D)
	m_Speed = Vector2(absf(v.x), absf(v.y))
	m_CurrentRunSpeed = m_RunSpeed
	if m_Speed.x >= m_RunSpeed:
		var r := U.smooth_damp(m_Speed.x, m_MaxRunSpeed, m_CurrentSmoothVelocity, m_RunSmoothTime, U.delta)
		m_CurrentRunSpeed = r[0]
		m_CurrentSmoothVelocity = r[1]
	if m_RollTimeRemaining > 0.0:
		m_RollTimeRemaining -= U.delta
		if m_RollTimeRemaining <= 0.0:
			m_Animator.reset_trigger("Roll")
	if m_RollCooldownRemaining > 0.0:
		m_RollCooldownRemaining -= U.delta
	Move(Bench.BotHorizontal if Bench.On else U.get_axis("Horizontal"))
	if Bench.ConsumeBotJump() if Bench.On else U.get_button_down("Jump"):
		Jump()
	if IsDead.value and not m_ClosingEye:
		CloseEye()
	if not Bench.On and U.get_button_down("Guard"):   # 跑测：不读键盘
		m_Guard = not m_Guard
	if m_Guard:
		if U.get_button_down("Fire"):
			m_Animator.set_trigger(m_Actions[m_CurrentActionIndex])
			if m_CurrentActionIndex < m_Actions.size() - 1:
				m_CurrentActionIndex += 1
			else:
				m_CurrentActionIndex = 0
	if not Bench.On and U.get_button_down("Roll"):   # 跑测：不读键盘
		Roll()

func LateUpdate() -> void:
	var v := U.vel(m_Rigidbody2D)
	m_Animator.set_float("Speed", m_Speed.x)
	m_Animator.set_float("VelocityX", absf(v.x))
	m_Animator.set_float("VelocityY", v.y)
	m_Animator.set_bool("IsGrounded", m_GroundCheck.IsGrounded)
	m_Animator.set_bool("IsDead", IsDead.value)
	m_Animator.set_bool("Block", m_Block)
	m_Animator.set_bool("Guard", m_Guard)

func CloseEye() -> void:
	var gen := _co_gen
	m_ClosingEye = true
	await U.wait(0.6)
	var re: Node2D = m_Skeleton.RightEye
	var le: Node2D = m_Skeleton.LeftEye
	while gen == _co_gen and is_instance_valid(re) and U.local_scale(re).y > 0.0:
		var s := U.local_scale(re)
		if s.y > 0.0:
			s.y -= 0.1
			U.set_local_scale(re, s)
		s = U.local_scale(le)
		if s.y > 0.0:
			s.y -= 0.1
			U.set_local_scale(le, s)
		await U.wait(0.05)

## 动画事件（run 片段里的 PlayFootstepSound / EmitRunParticle），由 u_animator.send_message 调过来
func PlayFootstepSound(_arg = null) -> void:
	if m_GroundCheck.IsGrounded:
		m_CurrentFootstepSoundIndex = AudioManager.Singleton.PlayFootstepSound(m_FootstepAudioSource, m_CurrentFootstepSoundIndex)

func Move(horizontalAxis: float) -> void:
	if IsDead.value:
		return
	var v := U.vel(m_Rigidbody2D)
	if IsRolling:
		v.x = m_RollDirection * m_RollSpeed
		U.set_vel(m_Rigidbody2D, v)
		return
	v.x = m_CurrentRunSpeed * horizontalAxis
	U.set_vel(m_Rigidbody2D, v)
	if horizontalAxis != 0.0:
		var s := U.local_scale(go)
		s.x = signf(horizontalAxis)
		U.set_local_scale(go, s)

func Jump() -> void:
	if IsDead.value:
		return
	if m_GroundCheck.IsGrounded:
		var v := U.vel(m_Rigidbody2D)
		v.y = m_JumpStrength
		U.set_vel(m_Rigidbody2D, v)
		Bench.OnJump()   # 跑测：jumps+1
		m_Animator.reset_trigger("Jump")
		m_Animator.set_trigger("Jump")
		U.ps_play(m_JumpParticleSystem)
		AudioManager.Singleton.PlayJumpSound(m_JumpAndGroundedAudioSource)

func Roll() -> void:
	if IsDead.value or IsRolling or m_RollCooldownRemaining > 0.0:
		return
	m_RollDirection = -1.0 if U.local_scale(go).x < 0.0 else 1.0
	m_RollTimeRemaining = m_RollDuration
	m_RollCooldownRemaining = m_RollCooldown
	var v := U.vel(m_Rigidbody2D)
	v.x = m_RollDirection * m_RollSpeed
	U.set_vel(m_Rigidbody2D, v)
	m_Animator.reset_trigger("Roll")
	m_Animator.set_trigger("Roll")

func Die(blood := false) -> void:
	if Bench.On:   # 跑测：不进死亡流程（兜底）
		return
	if not IsDead.value:
		IsDead.value = true
		m_Skeleton.SetActive(true, U.vel(m_Rigidbody2D))
		if blood:
			var particle: Node = U.instantiate(m_BloodParticleSystem, U.pos(go))
			U.destroy(particle, U.ps_duration(U.comp(particle, "CPUParticles2D") if not (particle is CPUParticles2D) else particle))
		CameraController.Singleton.fastMove = true

func EmitRunParticle(_arg = null) -> void:
	if not IsDead.value:
		U.ps_emit(m_RunParticleSystem, 1)

func Reset() -> void:
	IsDead.value = false
	m_ClosingEye = false
	m_Guard = false
	m_Block = false
	m_CurrentFootstepSoundIndex = 0
	m_RollTimeRemaining = 0.0
	m_RollCooldownRemaining = 0.0
	m_Animator.reset_trigger("Roll")
	U.set_local_scale(go, m_InitialScale)
	U.set_vel(m_Rigidbody2D, Vector2.ZERO)
	m_Skeleton.SetActive(false, U.vel(m_Rigidbody2D))
	stop_all_coroutines()   # 原版 CloseEye 协程会被 m_ClosingEye 复位后再次启动；这里显式停掉旧的

func GameManager_OnReset() -> void:
	U.set_pos(go, m_InitialPosition)
	Reset()

func Skeleton_OnActiveChanged(active: bool) -> void:
	m_Animator.enabled = not active
	U.set_collider_enabled(m_Collider2D, not active)
	U.set_simulated(m_Rigidbody2D, not active)

func GroundCheck_OnGrounded() -> void:
	if not IsDead.value:
		U.ps_play(m_JumpParticleSystem)
		AudioManager.Singleton.PlayGroundedSound(m_JumpAndGroundedAudioSource)
