@tool
extends "res://script/distance_ambient_sound.gd"

## 警报：Host监听开门flag启动限时环境声；Client只按可靠消息播放本机空间音。
## 丧尸只收到固定声源坐标，不获得玩家引用、发现状态或狂暴。
const MAP_LOCATOR = preload("res://script/map/map_locator.gd")
@export var trigger_flag: String = ""
@export_range(32.0, 8192.0, 16.0) var attraction_radius: float = 1200.0
@export_range(0.1, 10.0, 0.1) var attraction_interval: float = 0.75
@export_range(0.1, 30.0, 0.1) var investigation_memory: float = 2.5

var _triggered: bool = false
var _noise_timer: float = 0.0
var _pending_broadcast: bool = false


func _ready() -> void:
	if not Engine.is_editor_hint():
		# 警报只能由权威触发，不能随地图autoplay或已存档的flag重播。
		autoplay = false
		add_to_group("alarm_emitter")
	super._ready()
	if Engine.is_editor_hint():
		return
	Global.quest_flag_changed.connect(_on_flag_changed)


func _on_flag_changed(key: String, value: bool) -> void:
	if key != trigger_flag or not value or not _is_authority() or _triggered:
		return
	_triggered = true
	_noise_timer = 0.0
	start_emitting()
	_pending_broadcast = true
	_broadcast_if_ready()


func _process(delta: float) -> void:
	super._process(delta)
	if Engine.is_editor_hint() or not _is_authority():
		return
	if _pending_broadcast:
		_broadcast_if_ready()
	if not is_emitting():
		return
	_noise_timer -= delta
	if _noise_timer > 0.0:
		return
	_noise_timer = maxf(0.1, attraction_interval)
	for enemy: Node in get_tree().get_nodes_in_group("enemy"):
		if enemy is Node2D and (enemy as Node2D).global_position.distance_to(global_position) <= attraction_radius:
			if enemy.has_method("investigate_sound"):
				enemy.call("investigate_sound", global_position, investigation_memory)


func _broadcast_if_ready() -> void:
	var map: Node = MAP_LOCATOR.get_map_root(get_tree())
	if map == null:
		return
	var world: Node = map.find_child("NetworkWorld", true, false)
	if world == null or not world.has_method("broadcast_alarm_state"):
		return
	_pending_broadcast = false
	world.call("broadcast_alarm_state", map.get_path_to(self), get_playback_age())


## 只供NetworkWorld的authority RPC调用；不接受Client提供音效资源、半径或时长。
func apply_alarm_state(age_seconds: float) -> void:
	if _triggered or _is_authority():
		return
	_triggered = true
	start_emitting(maxf(age_seconds, 0.0))


func _is_authority() -> bool:
	var net: Node = get_node_or_null("/root/Net")
	return net == null or not net.has_method("is_online_session") or not bool(net.call("is_online_session")) or bool(net.get("is_host"))
