extends Node2D

## 真实ENet双实例：生产NetworkWorld RPC/服务 + FinaleTrigger + 容器 + 当前数据表定义的完整演出。
## 仅ED入口替换为计数，防测试解锁玩家成就/写存档。手工/runner传 --role=host|client --port=。
class EnemyProbe extends CharacterBody2D:
	var ticks: int = 0
	func _ready() -> void:
		add_to_group("enemy")
	func _physics_process(delta: float) -> void:
		ticks += 1
		position.x += delta * 90.0

class PlayerProbe extends CharacterBody2D:
	var current_hp: float = 100.0
	var facing: int = 0
	func is_network_dead() -> bool:
		return false

class TriggerProbe extends "res://script/director/finale_trigger.gd":
	var endings: int = 0
	var rejections: int = 0
	func _start_local_ending(_host_authorized: bool = false) -> void:
		endings += 1
	func reset_network_request() -> void:
		super.reset_network_request()
		rejections += 1

class TestWorld extends "res://script/network_world.gd":
	func _ready() -> void:
		net = get_node("/root/Net")
		set_process(false)
		set_physics_process(false)
	func _clear_host_combat_state_for_dead_peer(_peer_id: int) -> void:
		pass
	func _broadcast_reliable_world_snapshot() -> void:
		pass
	func _exit_tree() -> void:
		if _finale_service != null:
			_finale_service.cancel()

var _enemy: EnemyProbe
var _late_enemy: EnemyProbe
var _frozen_position: Vector2
var _freeze_before: int = 0
var _freeze_checked: bool = false
var _expected_presentation_seconds: float = 0.0
var _host: bool = false
var _world: TestWorld
var _trigger: TriggerProbe
var _container: Node
var _client_id: int = 0
var _phase: int = 0
var _age: float = 0.0
var _started_msec: int = 0
var _client_finished: bool = false
var _reported: bool = false


func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	var story: Script = load("res://script/story/story_script_data.gd")
	for step: Dictionary in story.SCRIPTS["map0033_port_escape"]["entries"]:
		if step.get("type", "") == "wait" or (step.get("type", "") == "screen_tint" and bool(step.get("wait", false))):
			_expected_presentation_seconds += float(step.get("seconds", 0.0))
	_freeze_before = Global._enemy_freeze_count
	_enemy = EnemyProbe.new()
	add_child(_enemy)
	var port: int = 28347
	for arg: String in OS.get_cmdline_user_args():
		if arg == "--role=host":
			_host = true
		if arg.begins_with("--port="):
			port = int(arg.trim_prefix("--port="))
	_container = load("res://object/oil_barrel_container.tscn").instantiate()
	_container.name = "Fuel"
	_container.set("required_count", 5)
	add_child(_container)
	var upper := TileMapLayer.new()
	upper.name = "UpperLayer"
	add_child(upper)
	_trigger = TriggerProbe.new()
	_trigger.name = "FinaleTrigger"
	_trigger.required_oil_containers = [NodePath("../Fuel")]
	_trigger.require_all_alive_near = false
	_trigger.presentation_story_key = "map0033_port_escape"
	add_child(_trigger)
	_world = TestWorld.new()
	_world.name = "NetworkWorld"
	add_child(_world)
	Net.upnp_enabled = false
	Net.player_name = "FinaleHost" if _host else "FinaleClient"
	if _host:
		if Net.host_game(port) != OK:
			_fail("host_create")
		_add_player(1)
		_world.set("_host_world_ready", true)
		print("FINALE_DUAL_HOST_READY")
	else:
		Net.handshake_completed.connect(_client_handshake)
		if Net.join_game("127.0.0.1", port) != OK:
			_fail("client_connect")


func _add_player(peer_id: int) -> void:
	if _world.get("_players").has(peer_id):
		return
	var player := PlayerProbe.new()
	player.name = "Seat%d" % peer_id
	add_child(player)
	var state := PlayerState.new()
	state.current_hp = 100.0
	_world.get("_players")[peer_id] = {"node": player, "state": state, "input": Vector2.ZERO}


func _client_handshake() -> void:
	_world.set("_client_local_ready", true)
	_world.set("_initial_world_received", true)
	_add_player(1)
	_add_player(Net.get_my_peer_id())
	fixture_ready.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func fixture_ready() -> void:
	if not _host:
		return
	_client_id = multiplayer.get_remote_sender_id()
	_add_player(_client_id)
	_world.get("_ready_client_peers")[_client_id] = true
	_world.get("_ready_client_peers")[1] = false
	_world.get("_ready_client_peers").erase(1)
	client_begin.rpc_id(_client_id)


@rpc("authority", "call_remote", "reliable")
func client_begin() -> void:
	_phase = 1
	_world.request_finale_trigger(NodePath("FinaleTrigger"))


@rpc("any_peer", "call_remote", "reliable")
func rejected_observed() -> void:
	if not _host or multiplayer.get_remote_sender_id() != _client_id:
		return
	if _world.is_finale_presentation_active() or _trigger.endings != 0:
		_fail("empty_fuel_started")
	for i: int in 5:
		_container.call("host_accept_barrel")
	print("FINALE_DUAL_HOST_FUEL_FULL")
	_phase = 2


@rpc("any_peer", "call_remote", "reliable")
func client_complete(direction: int, paused: bool, token: int) -> void:
	if not _host or multiplayer.get_remote_sender_id() != _client_id:
		return
	if direction != 1 or paused or token != 1:
		_fail("client_state")
	_client_finished = true


@rpc("authority", "call_remote", "reliable")
func success_exit() -> void:
	print("FINALE_DUAL_CLIENT_COMPLETE")
	final_ack.rpc_id(1)
	Net.flush_transport()
	get_tree().create_timer(0.2).timeout.connect(_clean_quit)


@rpc("any_peer", "call_remote", "reliable")
func final_ack() -> void:
	if _host and multiplayer.get_remote_sender_id() == _client_id:
		print("FINALE_DUAL_HOST_COMPLETE")
		_clean_quit()


func _clean_quit() -> void:
	_world.queue_free()
	_trigger.queue_free()
	_container.queue_free()
	await get_tree().process_frame
	await get_tree().process_frame
	if Global._enemy_freeze_count != _freeze_before:
		_fail("freeze_reference_leaked_after_exit")
		return
	print("FINALE_DUAL_%s_FREEZE_CLEAN" % ["HOST" if _host else "CLIENT"])
	_enemy.queue_free()
	if is_instance_valid(_late_enemy):
		_late_enemy.queue_free()
	Net.leave()
	## 等本次门音效尾音结束，避免无头进程退得比音频线程资源回收更早。
	await get_tree().create_timer(1.5).timeout
	get_tree().quit(0)


func _process(delta: float) -> void:
	_age += delta
	if _age > 60:
		_fail("timeout_phase_%d" % _phase)
	if not is_instance_valid(_trigger) or not Net.is_online_session():
		return
	if not _host and _phase == 1 and _trigger.rejections > 0:
		print("FINALE_DUAL_CLIENT_REJECTED_EMPTY_FUEL")
		_phase = 2
		rejected_observed.rpc_id(1)
	if not _host and _phase == 2 and bool(_container.call("is_full")):
		_phase = 3
		_trigger.trigger()
		print("FINALE_DUAL_CLIENT_REQUEST_FULL_FUEL")
	if bool(_trigger.get("_triggered")) and _started_msec == 0:
		_started_msec = Time.get_ticks_msec()
		if _enemy.process_mode != Node.PROCESS_MODE_DISABLED or Global._enemy_freeze_count <= _freeze_before:
			_fail("enemy_not_frozen_at_start")
		_frozen_position = _enemy.position
		_late_enemy = EnemyProbe.new()
		add_child(_late_enemy)
	if _started_msec > 0 and Time.get_ticks_msec() - _started_msec > 300 and not _freeze_checked:
		_freeze_checked = true
		if _enemy.position != _frozen_position or _late_enemy.process_mode != Node.PROCESS_MODE_DISABLED or get_tree().paused:
			_fail("existing_or_spawned_enemy_moved_during_presentation")
		print("FINALE_DUAL_%s_ENEMIES_FROZEN" % ["HOST" if _host else "CLIENT"])
	if _trigger.endings == 1 and not _reported:
		_reported = true
		if not _freeze_checked or _enemy.position != _frozen_position or _late_enemy.process_mode != Node.PROCESS_MODE_DISABLED:
			_fail("enemy_thawed_before_ed_transition")
		var elapsed: float = float(Time.get_ticks_msec() - _started_msec) / 1000.0
		if _expected_presentation_seconds <= 0.0 or elapsed < _expected_presentation_seconds - 0.35 or _trigger.walk_direction != 1 or get_tree().paused:
			_fail("presentation_timing_or_state")
		print("FINALE_DUAL_%s_ED elapsed=%.2f direction=%d count=%d" % ["HOST" if _host else "CLIENT", elapsed, _trigger.walk_direction, _trigger.endings])
		if not _host:
			client_complete.rpc_id(1, _trigger.walk_direction, get_tree().paused, int(_trigger.get("_presentation_token")))
	if _host and _reported and _client_finished and _phase != 9:
		_phase = 9
		success_exit.rpc_id(_client_id)
		Net.flush_transport()


func _fail(reason: String) -> void:
	push_error("FINALE_DUAL_FAILED " + reason)
	get_tree().quit(1)
