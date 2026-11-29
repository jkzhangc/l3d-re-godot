extends Node

const AMBIENT = preload("res://script/distance_ambient_sound.gd")
const ALARM = preload("res://script/director/alarm_emitter.gd")
var _checks: int = 0
var _failures: int = 0

class FireStub extends Node2D:
	signal extinguished
	var consumed: bool = false

class EnemyStub extends Node2D:
	var heard: int = 0
	var heard_position: Vector2
	func investigate_sound(pos: Vector2, _memory: float = 3.0) -> bool:
		heard += 1
		heard_position = pos
		return true


func _ready() -> void:
	call_deferred("_run")


func _run() -> void:
	var clip: AudioStreamWAV = AudioStreamWAV.new()
	clip.mix_rate = 8000
	clip.format = AudioStreamWAV.FORMAT_8_BITS
	var samples: PackedByteArray = PackedByteArray()
	samples.resize(320)
	samples.fill(128)
	clip.data = samples
	var sound: Node2D = AMBIENT.new()
	sound.stream = clip
	sound.autoplay = false
	sound.duration = 0.8
	sound.repeat_gap = 0.01
	sound.max_distance = 700.0
	add_child(sound)
	await get_tree().process_frame
	_check(sound.gain_at_distance(0.0) == 1.0, "声源处满增益")
	_check(sound.gain_at_distance(100.0) > sound.gain_at_distance(500.0), "远离时音量递减")
	_check(sound.gain_at_distance(700.0) == 0.0 and sound.gain_at_distance(900.0) == 0.0, "最大距离外静音")
	sound.start_emitting()
	_check(sound.is_emitting(), "手动启动成功")
	_check(sound.get_node("BGS").bus == "BGS", "环境音使用BGS总线")
	var count: int = sound.get_play_count()
	sound.start_emitting()
	_check(sound.get_play_count() == count, "重复启动不叠音")
	await get_tree().create_timer(0.55).timeout
	_check(sound.get_play_count() >= 2, "短音频结束后重复播放")
	await get_tree().create_timer(0.4).timeout
	_check(not sound.is_emitting() and not sound.get_node("BGS").playing, "窗口结束停止重复与残留声")
	sound.queue_free()

	var fire: FireStub = FireStub.new()
	var fire_sound: Node2D = AMBIENT.new()
	fire_sound.stream = clip
	fire_sound.follow_parent_consumed = true
	fire.add_child(fire_sound)
	add_child(fire)
	await get_tree().process_frame
	_check(fire_sound.is_emitting(), "火堆音源自动开始")
	fire.consumed = true
	fire.extinguished.emit()
	_check(not fire_sound.is_emitting(), "本机熄灭信号立即停声")
	fire.consumed = false
	fire_sound.start_emitting()
	fire.consumed = true
	await get_tree().process_frame
	_check(not fire_sound.is_emitting(), "远端仅更新consumed也停声")
	fire.queue_free()

	var alarm: Node2D = ALARM.new()
	alarm.stream = clip
	alarm.duration = 0.25
	alarm.start_delay = 0.1
	alarm.audio_bus = "SFX"
	alarm.trigger_flag = "test_alarm_local_only"
	alarm.attraction_radius = 200.0
	alarm.attraction_interval = 0.1
	var near: EnemyStub = EnemyStub.new()
	near.position = Vector2(40, 0)
	near.add_to_group("enemy")
	var far: EnemyStub = EnemyStub.new()
	far.position = Vector2(400, 0)
	far.add_to_group("enemy")
	add_child(near)
	add_child(far)
	add_child(alarm)
	await get_tree().process_frame
	alarm._on_flag_changed("other", true)
	_check(not alarm._triggered, "不相关flag不触发警报")
	alarm._on_flag_changed(alarm.trigger_flag, true)
	_check(not alarm.is_emitting(), "警报遵守起播延迟")
	await get_tree().create_timer(0.2).timeout
	_check(alarm.is_emitting() and near.heard > 0, "声音起播后通知范围内丧尸")
	_check(near.heard_position == alarm.global_position and far.heard == 0, "只通知听觉半径内并传声源坐标")
	_check(alarm.get_node("SpatialSFX").bus == "SFX", "警报遵守SFX滑条")
	await get_tree().create_timer(0.3).timeout
	var heard: int = near.heard
	alarm._on_flag_changed(alarm.trigger_flag, true)
	await get_tree().process_frame
	_check(not alarm.is_emitting() and near.heard == heard, "重复flag和窗口结束不重启引怪")
	alarm.queue_free()
	near.queue_free()
	far.queue_free()
	await get_tree().process_frame
	_check(get_tree().get_nodes_in_group("alarm_emitter").is_empty(), "卸载清除警报注册")
	_test_maps()
	print("DISTANCE_AMBIENT_RESULT checks=%d failures=%d" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _test_maps() -> void:
	var packed: PackedScene = load("res://scene/maps/死亡岛-第二关-监狱内.tscn")
	var map: Node = packed.instantiate()
	var paths: Array[String] = ["InteractiveProp", "UpperLayer/InteractiveProp2", "UpperLayer/InteractiveProp3", "UpperLayer/InteractiveProp4"]
	for path: String in paths:
		var emitter: Node = map.get_node(path + "/FireAmbientSound")
		_check(emitter.stream.resource_path == "res://sound/炎上.WAV" and emitter.follow_parent_consumed, "现有火堆复用燃烧瓶声且跟随熄灭：" + path)
	map.free()
	packed = load("res://scene/maps/死亡岛-第三关-监狱后院.tscn")
	map = packed.instantiate()
	var alarm: Node = map.get_node("DecorLayer/Alarm_RM2K3_E0072")
	_check(alarm.duration == 30.0 and alarm.trigger_flag == "ch3_warehouse_open", "后院警报限时30秒由仓库门触发")
	_check(alarm.position == Vector2(2512, 1168), "警报位置保留原作72号事件坐标")
	_check(map.get_node("DecorLayer/ChoiceDoor_RM2K3_E0068").alarm_sound == null, "移除原门的单次警报避免叠音")
	map.free()


func _check(ok: bool, message: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
	print(("PASS " if ok else "FAIL ") + message)
