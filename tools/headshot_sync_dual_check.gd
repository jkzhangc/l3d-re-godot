extends Node

## 真实 ENet + 生产 NetworkWorld：死亡事件先到、可靠快照先到、晚加入尸体及重复消息。
## 不启用自动战役、不写存档/配置，分别观察两端实际生成的动画节点。
const ENEMY := preload("res://object/enemy.tscn")
const SESSION := preload("res://script/flow/game_session.gd")
const FX_PATH := "res://anim/_rvdata_生化计划无名/anim_首とび.tscn"

class TestWorld extends "res://script/network_world.gd":
	func _ready() -> void:
		net = get_node("/root/Net")
		_players_parent = get_parent().get_node("DecorLayer")
		_quest_flags_synced = true
		set_process(false)
		set_physics_process(false)
	func _exit_tree() -> void:
		pass

var _host: bool = false
var _port: int = 28361
var _client: int = 0
var _world: TestWorld
var _map: Node2D
var _checks: int = 0
var _failures: int = 0
var _fx_positions: Array[Vector2] = []
var _alive_ready: bool = false
var _done: bool = false

func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		push_error("HEADSHOT_SYNC_FAILED " + label)
	print("HEADSHOT_SYNC_CHECK %s %s %s" % ["HOST" if _host else "CLIENT", "PASS" if ok else "FAIL", label])

func _ready() -> void:
	await get_tree().process_frame
	Global._run_active = false
	Global._run_recorded = true
	Director.set_process(false)
	for arg: String in OS.get_cmdline_user_args():
		if arg == "--role=host":
			_host = true
		elif arg.begins_with("--port="):
			_port = int(arg.trim_prefix("--port="))
	Players.clear_seats()
	var session: Node = SESSION.ensure(get_tree())
	_map = Node2D.new()
	_map.name = "FixtureMap"
	_map.scene_file_path = "res://tools/headshot_sync_dual_check.tscn"
	session.map_host.add_child(_map)
	session.active_map = _map
	get_tree().current_scene = session
	for layer_name: String in ["DecorLayer", "GroundLayer"]:
		var layer := Node2D.new()
		layer.name = layer_name
		_map.add_child(layer)
	_world = TestWorld.new()
	_world.name = "NetworkWorld"
	_map.add_child(_world)
	get_tree().node_added.connect(_observe_fx)
	Net.upnp_enabled = false
	Net.player_name = "HeadshotHost" if _host else "HeadshotClient"
	if _host:
		_check(Net.host_game(_port) == OK, "host listening")
		_world._host_world_ready = true
		print("HEADSHOT_SYNC_HOST_READY")
	else:
		Net.handshake_completed.connect(_handshake)
		_check(Net.join_game("127.0.0.1", _port) == OK, "client connecting")

func _observe_fx(node: Node) -> void:
	if node.scene_file_path == FX_PATH:
		# node_added 早于 _ready 中的 position_offset 应用；检查最终实装坐标。
		node.ready.connect(func() -> void: _fx_positions.append((node as Node2D).global_position), CONNECT_ONE_SHOT)

func _handshake() -> void:
	_world._client_local_ready = true
	client_ready.rpc_id(1)

func _enemy(entity_id: int) -> Node2D:
	return _world._resolve_enemy_entry(_world._enemies.get(entity_id, {}) as Dictionary)

func _spawn(at: Vector2) -> Node2D:
	var enemy: Node2D = ENEMY.instantiate()
	_map.get_node("DecorLayer").add_child(enemy)
	enemy.global_position = at
	_world._register_untracked_host_enemies()
	return enemy

@rpc("any_peer", "call_remote", "reliable")
func client_ready() -> void:
	if not _host or _client != 0:
		return
	_client = multiplayer.get_remote_sender_id()
	_world._ready_client_peers[_client] = true
	_spawn(Vector2(100, 100))
	_spawn(Vector2(200, 100))
	_spawn(Vector2(400, 100))
	inspect_alive.rpc_id(_client)
	while not _alive_ready:
		await get_tree().process_frame
	# A：可靠死亡 RPC 先于快照。
	_enemy(1)._die(true)
	_world._announce_host_enemy_deaths()
	# B：可靠完整快照先于死亡 RPC；该生产路径对既有镜像按实时死亡处理。
	_enemy(2)._die(true)
	_world.world_snapshot.rpc_id(_client, 1, [], _world._build_enemy_snapshot(), [])
	_world._announce_host_enemy_deaths()
	# 普通死亡不得播放爆头喷血。
	_enemy(3)._die(false)
	_world._announce_host_enemy_deaths()
	# C：客户端首次同步时已经死亡，模拟晚加入/重连：只恢复尸体，不重放喷血。
	var historical: Node2D = ENEMY.instantiate()
	historical.configure_network_entity(4, false)
	_map.get_node("DecorLayer").add_child(historical)
	historical.global_position = Vector2(300, 100)
	historical._die(true)
	historical._refresh_sprite_with_index(historical.headshot_char_index_2)
	_world._enemies[4] = {"node_id": historical.get_instance_id(), "scene_path": ""}
	_world._announced_dead_enemy_ids[4] = true
	_world.spawn_network_enemy.rpc_id(_client, _world._public_enemy_state(4))
	_check(_fx_positions.size() == 3, "host plays one FX per headshot, none for ordinary death")
	_check(_enemy(1)._current_char_index == _enemy(1).headshot_char_index_1, "host first frame")
	inspect_deaths.rpc_id(_client)
	await get_tree().create_timer(0.35).timeout
	# 确实穿过生产 RPC，重复可靠事件与快照不能重启特效或首帧计时。
	_world.enemy_death_presentation.rpc_id(_client, 1, true)
	_world.enemy_death_presentation.rpc_id(_client, 2, true)
	_world.world_snapshot.rpc_id(_client, 2, [], _world._build_enemy_snapshot(), [])
	await get_tree().create_timer(0.7).timeout
	for id: int in [1, 2]:
		_check(_enemy(id)._current_char_index == _enemy(id).headshot_char_index_1, "host first frame held 1s id=%d" % id)
	await get_tree().create_timer(0.8).timeout
	for id: int in [1, 2]:
		_check(_enemy(id)._current_char_index == _enemy(id).headshot_char_index_2, "host final frame id=%d" % id)

@rpc("authority", "call_remote", "reliable")
func inspect_alive() -> void:
	_check(not _host and _world._enemies.size() == 3, "three living mirrors received through spawn RPC")
	for id: int in [1, 2, 3]:
		var enemy: Node2D = _enemy(id)
		_check(is_instance_valid(enemy) and enemy.network_presentation_only and not enemy.is_network_dead(), "living client mirror id=%d" % id)
	alive_ack.rpc_id(1)

@rpc("any_peer", "call_remote", "reliable")
func alive_ack() -> void:
	if _host and multiplayer.get_remote_sender_id() == _client:
		_alive_ready = true

@rpc("authority", "call_remote", "reliable")
func inspect_deaths() -> void:
	_check(_fx_positions.size() == 2, "RPC-first and snapshot-first each play FX exactly once")
	for id: int in [1, 2]:
		var enemy: Node2D = _enemy(id)
		_check(enemy.is_network_headshot_dead() and enemy._headshot_effect_played and enemy._network_death_sfx_done, "headshot flag, FX and audio synced id=%d" % id)
		_check(_fx_positions.has(enemy.global_position + enemy.headshot_effect_offset), "FX offset matches local enemy id=%d" % id)
		_check(enemy._current_char_index == enemy.headshot_char_index_1 and not enemy.has_meta("_corpse_tween"), "first frame before corpse lifetime id=%d" % id)
	_check(not _enemy(3)._headshot_effect_played, "ordinary death does not play headshot FX")
	_check(not _enemy(4)._headshot_effect_played and not _enemy(4)._network_death_sfx_done, "historical corpse does not replay FX or sound")
	_check(_enemy(4)._current_char_index == _enemy(4).headshot_char_index_2, "historical corpse restores supplied final frame")
	await get_tree().create_timer(1.05).timeout
	for id: int in [1, 2]:
		_check(_enemy(id)._current_char_index == _enemy(id).headshot_char_index_1, "client holds first frame at 1s id=%d" % id)
	await get_tree().create_timer(0.8).timeout
	for id: int in [1, 2]:
		_check(_enemy(id)._current_char_index == _enemy(id).headshot_char_index_2 and _enemy(id).has_meta("_corpse_tween"), "client final frame and corpse lifetime id=%d" % id)
	_check(_fx_positions.size() == 2, "duplicate deaths and snapshots do not replay FX")
	client_complete.rpc_id(1, _failures)

@rpc("any_peer", "call_remote", "reliable")
func client_complete(failures: int) -> void:
	if not _host or multiplayer.get_remote_sender_id() != _client:
		return
	_check(failures == 0, "client checks complete")
	finish.rpc_id(_client)
	Net.flush_transport()
	await get_tree().create_timer(0.3).timeout
	_finish()

@rpc("authority", "call_remote", "reliable")
func finish() -> void:
	_finish()

func _finish() -> void:
	if _done:
		return
	_done = true
	print("HEADSHOT_SYNC_%s_COMPLETE checks=%d failures=%d" % ["HOST" if _host else "CLIENT", _checks, _failures])
	get_tree().current_scene.queue_free()
	Net.leave()
	Players.clear_seats()
	await get_tree().create_timer(1.5).timeout
	get_tree().quit(0 if _failures == 0 else 1)
