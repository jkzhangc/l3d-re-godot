extends Node2D

const ALARM = preload("res://script/director/alarm_emitter.gd")
const AMBIENT = preload("res://script/distance_ambient_sound.gd")

class TestWorld extends "res://script/network_world.gd":
	func _ready() -> void:
		net = get_node("/root/Net")
		set_process(false)
		set_physics_process(false)
	func _exit_tree() -> void:
		pass

class EnemyProbe extends Node2D:
	var heard: int = 0
	func investigate_sound(_position: Vector2, _memory: float = 3.0) -> bool:
		heard += 1
		return true

var _host: bool = false
var _world: TestWorld
var _alarm: Node2D
var _enemy: EnemyProbe
var _fire: Node2D
var _fire_audio: Node2D
var _peer: int = 0
var _phase: int = 0
var _age: float = 0.0
var _phase_age: float = 0.0


func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	var port: int = 28349
	for arg: String in OS.get_cmdline_user_args():
		if arg == "--role=host":
			_host = true
		if arg.begins_with("--port="):
			port = int(arg.trim_prefix("--port="))
	_world = TestWorld.new()
	_world.name = "NetworkWorld"
	add_child(_world)
	_alarm = ALARM.new()
	_alarm.name = "Alarm"
	_alarm.stream = load("res://sound/警報ブザー.ogg")
	_alarm.trigger_flag = "test_alarm_dual"
	_alarm.duration = 2.5
	_alarm.start_delay = 0.1
	_alarm.repeat_gap = 0.05
	_alarm.attraction_interval = 0.1
	add_child(_alarm)
	_enemy = EnemyProbe.new()
	_enemy.add_to_group("enemy")
	add_child(_enemy)
	_fire = load("res://object/interactive_prop.tscn").instantiate()
	_fire.name = "Fire"
	_fire.set("free_after_consume", false)
	_fire.set("blocking", false)
	_fire_audio = AMBIENT.new()
	_fire_audio.name = "FireAmbientSound"
	_fire_audio.stream = load("res://sound/炎上.WAV")
	_fire_audio.follow_parent_consumed = true
	_fire.add_child(_fire_audio)
	add_child(_fire)
	Net.upnp_enabled = false
	Net.player_name = "AudioHost" if _host else "AudioClient"
	if _host:
		if Net.host_game(port) != OK:
			_fail("host_create")
		print("ALARM_DUAL_HOST_READY")
	else:
		Net.handshake_completed.connect(_handshake)
		if Net.join_game("127.0.0.1", port) != OK:
			_fail("join")


func _handshake() -> void:
	_world.set("_client_local_ready", true)
	_world.set("_initial_world_received", true)
	fixture_ready.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func fixture_ready() -> void:
	if not _host:
		return
	_peer = multiplayer.get_remote_sender_id()
	_world.get("_ready_client_peers")[_peer] = true
	_phase = 1
	_phase_age = 0.0
	Global.apply_quest_flag("test_alarm_dual", true)


func _process(delta: float) -> void:
	_age += delta
	_phase_age += delta
	if _age > 20.0:
		_fail("timeout_phase_%d" % _phase)
	if not is_instance_valid(_alarm):
		return
	if not _host and _phase == 0 and _alarm.is_emitting():
		if _enemy.heard > 0:
			_fail("client_ran_ai")
		_phase = 1
		print("ALARM_DUAL_CLIENT_STARTED")
		observed_started.rpc_id(1)
	if _host and _phase == 2 and _phase_age > 0.25:
		_phase = 3
		_phase_age = 0.0
		_fire.consume("test")
	if not _host and _phase == 1 and bool(_fire.get("consumed")):
		if _fire_audio.is_emitting():
			return
		_phase = 2
		print("ALARM_DUAL_CLIENT_FIRE_STOPPED")
		observed_fire_stopped.rpc_id(1)
	if not _host and _phase == 2 and not _alarm.is_emitting():
		_phase = 3
		print("ALARM_DUAL_CLIENT_WINDOW_ENDED plays=%d" % _alarm.get_play_count())
		if _enemy.heard > 0 or _alarm.get_play_count() < 2:
			_fail("client_ai_or_no_repeat")
		observed_finished.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func observed_started() -> void:
	if not _host or multiplayer.get_remote_sender_id() != _peer:
		return
	if not _alarm.is_emitting() or _enemy.heard == 0:
		_fail("host_not_active_or_not_heard")
	_phase = 2
	_phase_age = 0.0
	# 模拟scene-ready重发：不能重置已经响起的Client警报。
	_world._send_alarm_states_to(_peer)


@rpc("any_peer", "call_remote", "reliable")
func observed_fire_stopped() -> void:
	if _host and multiplayer.get_remote_sender_id() == _peer:
		if not bool(_fire.get("consumed")) or _fire_audio.is_emitting():
			_fail("host_fire_audio")
		print("ALARM_DUAL_HOST_FIRE_SYNC_OK")


@rpc("any_peer", "call_remote", "reliable")
func observed_finished() -> void:
	if not _host or multiplayer.get_remote_sender_id() != _peer:
		return
	if _alarm.is_emitting() or _enemy.heard == 0 or _alarm.get_play_count() < 2:
		_fail("host_window_or_repeat")
	print("ALARM_DUAL_HOST_ONLY_AI heard=%d plays=%d" % [_enemy.heard, _alarm.get_play_count()])
	# 已结束后再补发状态，Client不得重新起播。
	_world._send_alarm_states_to(_peer)
	finish.rpc_id(_peer)


@rpc("authority", "call_remote", "reliable")
func finish() -> void:
	await get_tree().process_frame
	if _alarm.is_emitting() or _enemy.heard != 0:
		_fail("expired_alarm_restarted")
	print("ALARM_DUAL_CLIENT_COMPLETE")
	ack.rpc_id(1)
	Net.flush_transport()
	await get_tree().create_timer(0.25).timeout
	_clean_quit()


@rpc("any_peer", "call_remote", "reliable")
func ack() -> void:
	if _host:
		print("ALARM_DUAL_HOST_COMPLETE")
		_clean_quit()


func _clean_quit() -> void:
	_phase = 9
	set_process(false)
	_alarm.queue_free()
	_fire.queue_free()
	_world.queue_free()
	await get_tree().process_frame
	Net.leave()
	await get_tree().create_timer(0.5).timeout
	get_tree().quit(0)


func _fail(reason: String) -> void:
	push_error("ALARM_DUAL_FAILED " + reason)
	get_tree().quit(1)
