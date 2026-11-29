@tool
extends Node2D

## 距离环境声：各端本地混音；不修改共享音频资源的 loop/import 配置。
## 持续音随宿主切图释放，duration=0 持续循环；正数为限时重复。
## 听觉衰减使用项目现有 AudioStreamPlayer2D（随本机相机/监听者）。
signal playback_started
signal playback_stopped
signal sound_pulse

@export var stream: AudioStream
@export_enum("BGS", "SFX") var audio_bus: String = "BGS"
@export_range(-60.0, 12.0, 0.5) var volume_db: float = 0.0
@export_range(0.1, 4.0, 0.05) var pitch_scale: float = 1.0
@export_range(32.0, 8192.0, 16.0) var max_distance: float = 800.0
@export_range(0.1, 8.0, 0.1) var attenuation: float = 1.4
@export_range(0.0, 2.0, 0.1) var panning_strength: float = 0.8
@export var autoplay: bool = true
## 挂在可熄灭火堆下时启用：本机或网络熄灭后立即停声。
@export var follow_parent_consumed: bool = false
## 0=持续；正数为第一次响起后持续的秒数（包括重复间隔）。
@export_range(0.0, 600.0, 0.1) var duration: float = 0.0
@export_range(0.0, 60.0, 0.05) var start_delay: float = 0.0
## 每次音频结束后到下一次播放的间隔，不叠加相同声源。
@export_range(0.0, 60.0, 0.05) var repeat_gap: float = 0.0

var _player: AudioStreamPlayer2D
var _active: bool = false
var _elapsed: float = 0.0
var _repeat_wait: float = 0.0
var _play_count: int = 0


func _ready() -> void:
	if Engine.is_editor_hint():
		set_process(false)
		return
	_ensure_player()
	set_process(false)
	if follow_parent_consumed and get_parent().has_signal("extinguished"):
		get_parent().connect("extinguished", stop_emitting)
	if autoplay and not _parent_is_consumed():
		start_emitting()


func _ensure_player() -> void:
	if is_instance_valid(_player):
		return
	_player = AudioStreamPlayer2D.new()
	_player.name = "BGS" if audio_bus == "BGS" else "SpatialSFX"
	if audio_bus == "BGS":
		_player.set_meta("audio_bus", "BGS")
	_player.finished.connect(_on_sound_finished)
	add_child(_player)


## 重复 start 幂等；elapsed_seconds 可用于主机补发剩余播放窗口。
func start_emitting(elapsed_seconds: float = 0.0) -> void:
	if Engine.is_editor_hint() or _active or stream == null or not is_inside_tree():
		return
	_ensure_player()
	_player.stream = stream
	_player.bus = audio_bus
	_player.volume_db = volume_db
	_player.pitch_scale = maxf(0.1, pitch_scale)
	_player.max_distance = maxf(1.0, max_distance)
	_player.attenuation = maxf(0.1, attenuation)
	_player.panning_strength = panning_strength
	_elapsed = maxf(0.0, elapsed_seconds) - maxf(0.0, start_delay)
	if duration > 0.0 and _elapsed >= duration:
		return
	_repeat_wait = 0.0
	_active = true
	set_process(true)
	playback_started.emit()
	_process(0.0)


func _process(delta: float) -> void:
	if not _active or Engine.is_editor_hint():
		return
	if _parent_is_consumed():
		stop_emitting()
		return
	_elapsed += delta
	if _elapsed < 0.0:
		return
	if duration > 0.0 and _elapsed >= duration:
		stop_emitting()
		return
	if _player.playing:
		return
	_repeat_wait -= delta
	if _repeat_wait <= 0.0:
		_player.play()
		_play_count += 1
		sound_pulse.emit()


func _on_sound_finished() -> void:
	_repeat_wait = maxf(0.0, repeat_gap)


func stop_emitting() -> void:
	var was_active: bool = _active
	_active = false
	set_process(false)
	if is_instance_valid(_player):
		_player.stop()
	if was_active:
		playback_stopped.emit()


func _parent_is_consumed() -> bool:
	if not follow_parent_consumed:
		return false
	var parent: Node = get_parent()
	if not is_instance_valid(parent):
		return true
	for property: Dictionary in parent.get_property_list():
		if property.get("name") == "consumed":
			return bool(parent.get("consumed"))
	return false


func is_emitting() -> bool:
	return _active and _elapsed >= 0.0


func get_elapsed_seconds() -> float:
	return maxf(0.0, _elapsed)


func get_play_count() -> int:
	return _play_count


func get_playback_age() -> float:
	return maxf(0.0, _elapsed + maxf(0.0, start_delay))


## 与原生2D音源一致的距离增益，供检查器工具和回归验证使用。
func gain_at_distance(distance: float) -> float:
	return pow(clampf(1.0 - maxf(0.0, distance) / maxf(max_distance, 1.0), 0.0, 1.0), maxf(attenuation, 0.1))
