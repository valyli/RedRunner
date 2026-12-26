## AudioManager.cs 的移植。AudioSource → u_audio_source.gd（clip + play_u）。
class_name AudioManager
extends UB

static var Singleton: AudioManager

@export var m_MusicAudioSource: Node
@export var m_SoundAudioSource: Node
@export var m_CoinAudioSource: Node
@export var m_DieAudioSource: Node
@export var m_MaceSlamAudioSource: Node
@export var m_UIAudioSource: Node
@export var m_MusicClip: AudioStream
@export var m_CoinSound: AudioStream
@export var m_ChestSound: AudioStream
@export var m_WaterSplashSound: AudioStream
@export var m_SpikeSound: AudioStream
@export var m_GroundedSounds: Array = []
@export var m_JumpSound: AudioStream
@export var m_FootstepSounds: Array = []
@export var m_MaceSlamSound: AudioStream
@export var m_ButtonClickSound: AudioStream

func Awake() -> void:
	Singleton = self
	PlayMusic()

func PlayMusic() -> void:
	m_MusicAudioSource.clip = m_MusicClip
	m_MusicAudioSource.play_u()

func PlaySoundOn(audio: Node, clip: AudioStream) -> void:
	if audio == null:
		return
	audio.clip = clip
	audio.play_u()
	Bench.Sound(audio, clip)   # G1 场景测试记录（BENCH-CHANGES.md），平时不做事

func PlayChestSound(_p = null) -> void:
	PlaySoundOn(m_CoinAudioSource, m_ChestSound)

func PlayCoinSound(_p = null) -> void:
	PlaySoundOn(m_CoinAudioSource, m_CoinSound)

func PlayWaterSplashSound(_p = null) -> void:
	PlaySoundOn(m_DieAudioSource, m_WaterSplashSound)

func PlayMaceSlamSound(_p = null) -> void:
	PlaySoundOn(m_MaceSlamAudioSource, m_MaceSlamSound)

func PlaySpikeSound(_p = null) -> void:
	PlaySoundOn(m_DieAudioSource, m_SpikeSound)

func PlayGroundedSound(audio: Node) -> void:
	if m_GroundedSounds.size() > 0:
		PlaySoundOn(audio, GetRandomClip(m_GroundedSounds))

func PlayJumpSound(audio: Node) -> void:
	PlaySoundOn(audio, m_JumpSound)

## PlayFootstepSound(audio, ref index)：C# 的 ref 参数改成返回新的 index
func PlayFootstepSound(audio: Node, index := -1) -> int:
	if m_FootstepSounds.size() <= 0:
		return index
	if index < 0:
		PlaySoundOn(audio, GetRandomClip(m_FootstepSounds))
		return index
	PlaySoundOn(audio, m_FootstepSounds[index])
	if index < m_FootstepSounds.size() - 1:
		return index + 1
	return 0

func PlayClickSound() -> void:
	PlaySoundOn(m_UIAudioSource, m_ButtonClickSound)

func GetRandomClip(clips: Array) -> AudioStream:
	if clips.size() > 0:
		return clips[randi_range(0, clips.size() - 1)]
	return null
