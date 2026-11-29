extends Node

## Real ENet + production Player/NetworkWorld, followed by real ED -> credits handoff.
## Only automatic campaign startup is isolated; no saves/config/achievements are written.
const CHARACTER = preload("res://object/character_nobita.tres")
const KNIFE = preload("res://object/weapon_knife.tres")
const GRENADE = preload("res://object/item_grenade.tres")
const OIL = preload("res://script/oil_barrel.gd")
const SESSION = preload("res://script/flow/game_session.gd")

class TestWorld extends "res://script/network_world.gd":
	func _ready() -> void:
		net = get_node("/root/Net")
		_players_parent = get_parent().get_node("DecorLayer")
		_quest_flags_synced = true
		set_process(false)
		set_physics_process(false)
	func _exit_tree() -> void:
		pass
	# The fixture disables periodic world simulation; publish the inventory snapshot it would normally emit.
	func _try_host_throw_throwable(peer_id: int) -> void:
		super._try_host_throw_throwable(peer_id)
		_broadcast_reliable_world_snapshot()

var _host: bool = false
var _client_id: int = 0
var _world: TestWorld
var _map: Node2D
var _container: Node2D
var _session: Node
var _phase: int = 0
var _checks: int = 0
var _fails: int = 0
var _hot_sent: int = 0
var _hot_start: int = 0
var _age: float = 0.0
var _credits: Node
var _credits_y: float = 0.0
var _credits_start: int = 0
var _client_credits_ok: bool = false
var _local_credits_ok: bool = false
var _ending: CampaignEnding

func _check(ok: bool, label: String) -> void:
	_checks += 1
	print("OIL_CREDITS_CHECK %s %s %s" % ["HOST" if _host else "CLIENT", "PASS" if ok else "FAIL", label])
	if not ok:
		_fails += 1
		push_error("OIL_CREDITS_FAILED " + label)
		get_tree().quit(1)

func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	Global._run_active = false
	Global._run_recorded = true
	for arg: String in OS.get_cmdline_user_args():
		if arg == "--role=host":
			_host = true
	var tex := GradientTexture2D.new()
	tex.width = 384
	tex.height = 256
	OIL.shared_appearance = {"texture": tex, "char_index": 0, "sprite_offset": Vector2.ZERO, "sprite_scale": 1.0}
	Players.clear_seats()
	_session = SESSION.ensure(get_tree())
	_map = Node2D.new()
	_map.name = "FixtureMap"
	_map.scene_file_path = "res://tools/oil_credits_dual_check.tscn"
	_session.map_host.add_child(_map)
	_session.active_map = _map
	get_tree().current_scene = _session
	var actors := Node2D.new()
	actors.name = "DecorLayer"
	_map.add_child(actors)
	var ground := Node2D.new()
	ground.name = "GroundLayer"
	_map.add_child(ground)
	_world = TestWorld.new()
	_world.name = "NetworkWorld"
	_map.add_child(_world)
	_container = load("res://object/oil_barrel_container.tscn").instantiate()
	_container.name = "Fuel"
	_container.required_count = 2
	_container.position = Vector2(440, 400)
	_container.fill_sound = null
	_map.add_child(_container)
	Net.upnp_enabled = false
	Net.player_name = "OilHost" if _host else "OilClient"
	if _host:
		_check(Net.host_game(28348) == OK, "host opened")
		_world._host_world_ready = true
		_add_player(1, Vector2(200, 400))
		print("OIL_CREDITS_HOST_READY")
	else:
		Net.handshake_completed.connect(_handshake)
		_check(Net.join_game("127.0.0.1", 28348) == OK, "client connecting")

func _add_player(peer_id: int, at: Vector2) -> void:
	var state := PlayerState.new()
	state.character = CHARACTER
	state.character_path = CHARACTER.resource_path
	state.owner_peer_id = peer_id
	state.current_hp = CHARACTER.get_effective_max_hp()
	state.equipment["primary"] = KNIFE
	var seat: int = Players.add_seat(state)
	var player: CharacterBody2D = _world._instantiate_player(at, peer_id)
	Players.register_entity(player, seat)
	player.apply_network_spawn_state(CHARACTER, state.current_hp, at, 0, true)
	_world._players[peer_id] = {"node": player, "state": state, "input": Vector2.ZERO, "moving": false, "walking": false}
	if peer_id == Net.get_my_peer_id():
		Players.set_local_entity(player)

func _handshake() -> void:
	_client_id = Net.get_my_peer_id()
	_world._client_local_ready = true
	fixture_ready.rpc_id(1)

@rpc("any_peer", "call_remote", "reliable")
func fixture_ready() -> void:
	if not _host:
		return
	_client_id = multiplayer.get_remote_sender_id()
	_add_player(_client_id, Vector2(400, 400))
	_world._ready_client_peers[_client_id] = true
	_spawn_barrel(Vector2(400, 400))
	_world._broadcast_reliable_world_snapshot()
	begin_pickup.rpc_id(_client_id, 1)

func _spawn_barrel(at: Vector2) -> void:
	var barrel: Node2D = load("res://object/oil_barrel.tscn").instantiate()
	barrel.apply_shared_appearance()
	_map.get_node("GroundLayer").add_child(barrel)
	barrel.global_position = at
	_world._register_host_pickup(barrel)

@rpc("authority", "call_remote", "reliable")
func begin_pickup(pickup_id: int) -> void:
	_check(_world._players.size() == 2 and _world._initial_world_received, "production snapshot spawned both real Players")
	_check(_world._pickups.has(pickup_id), "ground barrel mirrored")
	_world.request_pickup(pickup_id, _player().global_position)
	_phase = 1

func _player() -> CharacterBody2D:
	return _world._players[_client_id]["node"]

func _carrying() -> bool:
	return _player().is_carrying_oil_barrel()

func _visible_barrel() -> bool:
	var sprite: Sprite2D = _player().get_node_or_null("CarriedOilBarrel")
	return sprite != null and sprite.is_visible_in_tree() and sprite.texture != null

@rpc("any_peer", "call_remote", "reliable")
func carrying_observed() -> void:
	if not _host or multiplayer.get_remote_sender_id() != _client_id:
		return
	_check(_carrying() and _visible_barrel(), "Host sees Client holding actual barrel")
	_check(_world._pickups.is_empty(), "pickup removed authoritatively")
	_hot_start = Time.get_ticks_msec()
	_phase = 2

@rpc("authority", "call_remote", "reliable")
func attack_and_deposit() -> void:
	_check(_carrying() and _visible_barrel(), "120 real hot RPC packets preserve carry state and visible sprite")
	_world.weapon_toggle_request.rpc_id(1)
	_world.fire_request.rpc_id(1)
	await get_tree().create_timer(0.25).timeout
	_check(not _player().is_weapon_mode_active(), "Client cannot raise or attack while carrying")
	# Exercise the actual Client input -> shove RPC -> Host confirmation -> presentation chain.
	await get_tree().process_frame
	Input.action_press("推击键")
	_world._capture_shove_input()
	Input.action_release("推击键")
	for i: int in 90:
		if _player().is_shove_mode_active():
			break
		await get_tree().process_frame
	_check(_player().is_shove_mode_active() and _carrying() and _visible_barrel(), "Client carry shove confirmed and barrel stays visible")
	verify_carry_shove.rpc_id(1)
	await get_tree().create_timer(0.05).timeout
	_check(_player().is_shove_mode_active() and _player().get_weapon_data() != null and _visible_barrel(), "carry snapshot does not interrupt Client shove")
	await get_tree().create_timer(KNIFE.get_shove_total_duration() + 0.1).timeout
	_check(_carrying() and not _player().is_weapon_mode_active() and not _player().is_shove_mode_active(), "Client returns to carry pose after shove")
	_check(_player().can_drop_oil_barrel(), "pickup key guard elapsed")
	_press_drop()
	_phase = 3

func _press_drop() -> void:
	Input.action_press("功能键")
	_check(_world._capture_oil_barrel_input(), "D pressed through production carry-input capture")
	Input.action_release("功能键")

@rpc("any_peer", "call_remote", "reliable")
func deposit_observed() -> void:
	if not _host or multiplayer.get_remote_sender_id() != _client_id:
		return
	_check(not _carrying() and not _player().is_weapon_mode_active(), "Host rejects Client weapon/attack RPCs while holding barrel")
	_check(_container.get_filled_count() == 1 and _world._pickups.is_empty(), "D delivered exactly once rather than dropping on ground")
	_container.position = Vector2(1000, 400)
	_spawn_barrel(_player().global_position)
	_world._broadcast_reliable_world_snapshot()
	begin_second.rpc_id(_client_id, 2)

@rpc("authority", "call_remote", "reliable")
func begin_second(pickup_id: int) -> void:
	_container.position = Vector2(1000, 400)
	_world.request_pickup(pickup_id, _player().global_position)
	_phase = 4

@rpc("any_peer", "call_remote", "reliable")
func dropped_observed() -> void:
	if not _host or multiplayer.get_remote_sender_id() != _client_id:
		return
	_check(not _carrying() and not _visible_barrel(), "Host cleared carry after dropping")
	_check(_world._pickups.size() == 1 and _container.get_filled_count() == 1, "remote D drop created one authoritative barrel")
	var host_state: PlayerState = _world._players[1]["state"]
	host_state.throwable = GRENADE
	host_state.throwable_count = 2
	_world._try_host_set_throwable_held(1, true)
	var host_player: CharacterBody2D = _world._players[1]["node"]
	_check(is_instance_valid(host_player._network_throw_aim_indicator) and not _world._get_host_throwable_state(1).aiming, "Host READY throwable also previews before aiming")
	_world._try_host_set_throwable_held(1, false)
	var client_state: PlayerState = _world._players[_client_id]["state"]
	client_state.throwable = GRENADE
	client_state.throwable_count = 2
	_world._broadcast_reliable_world_snapshot()
	begin_throw_preview.rpc_id(_client_id)

@rpc("authority", "call_remote", "reliable")
func prepare_credits() -> void:
	_phase = 8
	if not _host:
		credits_ready.rpc_id(1)

@rpc("any_peer", "call_remote", "reliable")
func credits_ready() -> void:
	if not _host or multiplayer.get_remote_sender_id() != _client_id:
		return
	_ending = CampaignEnding.new()
	_ending.name = "CampaignEnding"
	get_tree().root.add_child(_ending)
	# Invoke the real ending handoff, skipping only achievement/summary playback.
	_ending._go_credits()

@rpc("any_peer", "call_remote", "reliable")
func client_credits_complete(count: int) -> void:
	if _host and multiplayer.get_remote_sender_id() == _client_id:
		_check(count == 22, "Client executed all 22 assertions")
		_client_credits_ok = true

@rpc("authority", "call_remote", "reliable")
func success_exit() -> void:
	print("OIL_CREDITS_CLIENT_COMPLETE checks=%d failures=%d" % [_checks, _fails])
	final_ack.rpc_id(1)
	Net.flush_transport()
	await get_tree().create_timer(0.3).timeout
	_clean_quit()

@rpc("any_peer", "call_remote", "reliable")
func final_ack() -> void:
	if _host and multiplayer.get_remote_sender_id() == _client_id:
		print("OIL_CREDITS_HOST_COMPLETE checks=%d failures=%d" % [_checks, _fails])
		_clean_quit()

func _clean_quit() -> void:
	get_tree().current_scene.queue_free()
	if is_instance_valid(_ending):
		_ending.queue_free()
	await get_tree().process_frame
	Net.leave()
	Players.clear_seats()
	await get_tree().create_timer(1.5).timeout
	get_tree().quit(0 if _fails == 0 else 1)

func _process(delta: float) -> void:
	_age += delta
	if _age > 35.0:
		_check(false, "timeout phase_%d" % _phase)
		return
	if _phase == 8:
		var scene: Node = get_tree().current_scene
		if scene != null and scene.scene_file_path == "res://scene/ui/credits.tscn" and _credits_start == 0:
			_credits = scene
			_credits_y = scene._label.position.y
			_credits_start = Time.get_ticks_msec()
		if _credits_start > 0 and Time.get_ticks_msec() - _credits_start > 750 and not _local_credits_ok:
			_local_credits_ok = true
			_check(_credits is CanvasLayer and not is_instance_valid(_session) and not is_instance_valid(_map), "real CanvasLayer credits replaced GameSession and released old map")
			_check(_credits._label.position.y < _credits_y and not Global.is_loading_active(), "credits scrolling with loading screen closed")
			print("OIL_CREDITS_%s_CREDITS" % ["HOST" if _host else "CLIENT"])
			if not _host:
				client_credits_complete.rpc_id(1, _checks)
		if _host and _local_credits_ok and _client_credits_ok:
			_phase = 9
			success_exit.rpc_id(_client_id)
			Net.flush_transport()
		return
	if not is_instance_valid(_world) or _client_id == 0 or not _world._players.has(_client_id):
		return
	if _host and _phase == 2 and Time.get_ticks_msec() - _hot_start >= int(_hot_sent * 1000.0 / 60.0):
		_world._snapshot_epoch += 1
		_world.player_position_snapshot.rpc_id(_client_id, _world._snapshot_epoch, _world._build_compact_player_snapshot())
		_hot_sent += 1
		if _hot_sent >= 120:
			_check(_carrying() and not _player().is_weapon_mode_active(), "Host remains carrying after hot stream")
			_phase = 7
			attack_and_deposit.rpc_id(_client_id)
	if not _host and _phase == 1 and _carrying():
		_check(_visible_barrel(), "Client sees own carried barrel")
		_phase = 2
		carrying_observed.rpc_id(1)
	if not _host and _phase == 3 and not _carrying() and _container.get_filled_count() == 1:
		_check(not _visible_barrel() and _world._pickups.is_empty(), "Client container count and carry pose converged")
		_phase = 7
		deposit_observed.rpc_id(1)
	if not _host and _phase == 4 and _carrying() and _player().can_drop_oil_barrel():
		_press_drop()
		_phase = 5
	if not _host and _phase == 5 and not _carrying() and _world._pickups.size() == 1:
		_check(not _visible_barrel(), "Client sees dropped barrel and no carried ghost")
		_phase = 7
		dropped_observed.rpc_id(1)

@rpc("any_peer", "call_remote", "reliable")
func verify_carry_shove() -> void:
	if not _host or multiplayer.get_remote_sender_id() != _client_id:
		return
	_check(_carrying() and _player().is_shove_mode_active(), "Host accepts Client carry shove while retaining authoritative carry")
	_world._broadcast_reliable_world_snapshot()

func _wait_throw_state(held: bool, aiming: bool = false) -> void:
	for i: int in 120:
		var state: Dictionary = _world._network_throwable_state.get(_client_id, {})
		if bool(state.get("held", false)) == held and bool(state.get("aiming", false)) == aiming:
			return
		await get_tree().process_frame

@rpc("authority", "call_remote", "reliable")
func begin_throw_preview() -> void:
	_phase = 9
	_world.throwable_hold_request.rpc_id(1, true)
	await _wait_throw_state(true)
	_check(is_instance_valid(_player()._network_throw_aim_indicator), "Client READY trajectory visible before attack input")
	_check(not _world._network_throwable_state[_client_id].aiming and not _player().is_facing_locked(), "Client READY preview does not enter AIM or lock facing")
	_world.throwable_throw_request.rpc_id(1)
	await get_tree().create_timer(0.1).timeout
	_check(_world._network_throwable_state[_client_id].held and _world._players[_client_id]["state"].throwable_count == 2, "un-aimed release does not throw or consume inventory")
	_world.throwable_hold_request.rpc_id(1, false)
	await _wait_throw_state(false)
	_check(_player()._network_throw_aim_indicator == null and _world._players[_client_id]["state"].throwable_count == 2, "Client cancel clears preview without consuming inventory")
	_world.throwable_hold_request.rpc_id(1, true)
	await _wait_throw_state(true)
	_world.throwable_aim_request.rpc_id(1, true)
	await _wait_throw_state(true, true)
	_check(is_instance_valid(_player()._network_throw_aim_indicator) and _player().is_facing_locked(), "Client attack press enters AIM normally")
	_world.throwable_throw_request.rpc_id(1)
	await _wait_throw_state(false)
	for i: int in 120:
		if _world._players[_client_id]["state"].throwable_count == 1:
			break
		await get_tree().process_frame
	_check(_player()._network_throw_aim_indicator == null and _world._players[_client_id]["state"].throwable_count == 1, "Client release throws exactly once and removes trajectory")
	throw_preview_observed.rpc_id(1)

@rpc("any_peer", "call_remote", "reliable")
func throw_preview_observed() -> void:
	if not _host or multiplayer.get_remote_sender_id() != _client_id:
		return
	var state: PlayerState = _world._players[_client_id]["state"]
	_check(state.throwable_count == 1 and not _world._get_host_throwable_state(_client_id).held, "Host inventory and final throw state converge")
	prepare_credits.rpc_id(_client_id)
	prepare_credits()
