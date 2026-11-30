extends Node2D
const FIX := preload("res://tools/contact_fire_fixture.gd")
class TrackingWorld extends "res://script/network_world.gd":
	var shove_hits: int = 0
	func _ready() -> void:
		net = get_node("/root/Net")
		_players_parent = get_parent()
		set_process(false)
		set_physics_process(false)
	func _exit_tree() -> void: pass
	func _perform_host_shove(node: CharacterBody2D, wd: WeaponData, facing: Vector2) -> void:
		shove_hits += 1
		super._perform_host_shove(node, wd, facing)
var world: Node
var host: bool = false
var client_id: int = 0
var checks: int = 0
var failures: int = 0
var done: bool = false
func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok: failures += 1
	print("COMBAT_DUAL %s role=%s %s" % ["PASS" if ok else "FAIL", "host" if host else "client", label])
func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	Global._run_active = false
	Global._run_recorded = true
	Players.clear_seats()
	var port: int = 28356
	for arg: String in OS.get_cmdline_user_args():
		if arg == "--role=host": host = true
		if arg.begins_with("--port="): port = int(arg.trim_prefix("--port="))
	world = TrackingWorld.new()
	world.name = "NetworkWorld"
	add_child(world)
	Net.upnp_enabled = false
	if host:
		check(Net.host_game(port) == OK, "ENet host starts")
		add_player(1)
		world._host_world_ready = true
		print("COMBAT_DUAL_HOST_READY")
	else:
		Net.handshake_completed.connect(handshake)
		check(Net.join_game("127.0.0.1",port) == OK, "ENet client joins")
func add_player(peer: int) -> void:
	var p: CharacterBody2D = FIX.player(self, peer)
	p.get_node("StateMachine").set_process(false)
	p.get_node("StateMachine").set_physics_process(false)
	p.animation_timer.stop()
	p._mukiri_last_attempt_msec = -10000
	p.position = Vector2(400, 400) + Vector2(peer % 2 * 60, 0)
	world._players[peer] = {"node":p, "state":Players.get_state_for_entity(p), "input":Vector2.ZERO,"moving":false,"walking":false}
func handshake() -> void:
	world._client_local_ready = true
	world._quest_flags_synced = true
	ready_on_host.rpc_id(1)
@rpc("any_peer", "call_remote", "reliable")
func ready_on_host() -> void:
	if not host: return
	client_id = multiplayer.get_remote_sender_id()
	add_player(client_id)
	world._ready_client_peers[client_id] = true
	var entry: Dictionary = world._players[client_id]
	entry.state.support_item = load("res://object/item_painkiller.tres")
	for peer: int in [1, client_id]:
		world._players[peer].node.apply_oil_barrel_carry(true)
	var pickup: Node2D = load("res://object/healing_pickup.tscn").instantiate()
	pickup.item = load("res://object/item_adrenaline.tres")
	add_child(pickup)
	pickup.position = entry.node.position
	pickup.set_process(false)
	var id: int = world._register_host_pickup(pickup)
	world._send_pickup_snapshot_to_ready_clients()
	world._broadcast_reliable_world_snapshot()
	inspect_pickup.rpc_id(client_id, id)
@rpc("authority", "call_remote", "reliable")
func inspect_pickup(id: int) -> void:
	await get_tree().create_timer(0.2).timeout
	var entry: Dictionary = world._players.get(Net.get_my_peer_id(), {})
	check(not entry.is_empty(), "Client receives own entity")
	if entry.is_empty(): finish_on_host.rpc_id(1); return
	check(entry.state.carried_oil_barrel and entry.node.is_carrying_oil_barrel(), "Client carry state mirrors Host")
	check(entry.state.support_item != null and entry.state.support_item.item_id == "painkiller_01", "initial support mirrors")
	check(world._pickups.has(id), "replacement pickup mirrors")
	world.request_pickup(id, entry.node.global_position)
	for i: int in range(60):
		if entry.state.support_item != null and entry.state.support_item.item_id == "adrenaline_01": break
		await get_tree().physics_frame
	check(entry.state.support_item != null and entry.state.support_item.item_id == "adrenaline_01", "Client request replaces support authoritatively")
	await get_tree().create_timer(0.15).timeout
	check(count_pickups("painkiller_01") == 1, "Client sees exactly one dropped old support")
	check(count_pickups("adrenaline_01") == 0, "consumed support never reappears")
	start_parry_on_host.rpc_id(1)
func count_pickups(id: String) -> int:
	var count: int = 0
	for node: Node in world._pickups.values():
		if not is_instance_valid(node) or node.is_queued_for_deletion(): continue
		if id == "oil" and node.get("is_oil_barrel") == true: count += 1
		elif node.get("item") is ItemData and node.item.item_id == id: count += 1
	return count
@rpc("any_peer", "call_remote", "reliable")
func start_parry_on_host() -> void:
	if not host: return
	for peer: int in [1, client_id]:
		var entry: Dictionary = world._players[peer]
		entry.state.equipment["primary"] = load("res://object/weapon_pistol.tres")
		entry.state.active_weapon_slot = "primary"
		if peer == client_id:
			entry.node.apply_oil_barrel_carry(false)
			entry.node.enter_weapon_mode(entry.state.get_active_weapon())
			entry.node.player_in_weapon_state = true
	world._broadcast_reliable_world_snapshot()
	await get_tree().process_frame
	# Host keyboard/virtual button path while carrying (SA capture is skipped in that path).
	var p: CharacterBody2D = world._players[1].node
	Input.action_press("推击键")
	world._capture_shove_input()
	Input.action_release("推击键")
	check(p._mukiri_window_until_msec > Time.get_ticks_msec(), "Host shove opens mukiri while carrying")
	var hp: float = p.current_hp
	p.take_damage(10.0, 0.0, Vector2.UP)
	check(p.current_hp == hp and not p.is_shove_mode_active(), "Host success cancels shove without damage")
	check(not world._is_host_combat_busy(1, true), "Host successful mukiri clears interrupted shove recovery")
	await get_tree().physics_frame
	start_client_parry.rpc_id(client_id)
@rpc("authority", "call_remote", "reliable")
func start_client_parry() -> void:
	await get_tree().create_timer(0.1).timeout
	check(world._client_ready_to_send(), "Client input readiness is established by real snapshot")
	var p: CharacterBody2D = world._players[Net.get_my_peer_id()].node
	check(p.is_weapon_mode_active(), "Client has raised weapon before parry")
	Input.action_press("确定键")
	world._capture_sa_input()
	Input.action_release("确定键")
	await get_tree().process_frame
	Input.action_press("推击键")
	world._capture_shove_input()
	Input.action_release("推击键")
	verify_parry_on_host.rpc_id(1)
@rpc("any_peer", "call_remote", "reliable")
func verify_parry_on_host() -> void:
	if not host: return
	var p: CharacterBody2D = world._players[client_id].node
	check(p._mukiri_window_until_msec > Time.get_ticks_msec(), "Client shove RPC opens authoritative mukiri window")
	check(p.is_shove_mode_active(), "Client shove begins before success")
	var hp: float = p.current_hp
	var token: int = p._network_attack_token
	p.take_damage(10.0, 0.0, Vector2.UP)
	check(p.current_hp == hp, "Client mukiri request negates Host damage")
	check(not p.is_shove_mode_active() and p._network_attack_token != token, "successful Client parry cancels old shove generation")
	check(not world._is_host_combat_busy(client_id, true), "Client successful mukiri clears Host recovery lock")
	world._broadcast_reliable_world_snapshot()
	await get_tree().create_timer(0.5).timeout
	check(world.shove_hits == 0, "interrupted Host and Client shoves never execute delayed damage")
	# Positive control: the same delayed production shove does execute without a parry.
	var wd: WeaponData = world._players[client_id].state.get_active_weapon()
	p.play_network_shove_presentation(wd)
	world._schedule_host_shove_hit(p, wd, p.get_facing_vector())
	await get_tree().create_timer(maxf(0.3, wd.get_shove_hit_delay() + 0.2)).timeout
	check(world.shove_hits == 1, "uncancelled delayed shove positive control executes")
	inspect_client_parry.rpc_id(client_id)
@rpc("authority", "call_remote", "reliable")
func inspect_client_parry() -> void:
	await get_tree().create_timer(0.1).timeout
	for entry: Dictionary in world._players.values():
		check(not entry.node.is_shove_mode_active(), "Client observes mukiri interrupt without stale shove")
	check(world._players[Net.get_my_peer_id()].node._mukiri_success_frame >= 0, "mukiri presentation reaches requesting Client")
	death_on_host.rpc_id(1)
@rpc("any_peer", "call_remote", "reliable")
func death_on_host() -> void:
	if not host: return
	check(world._players[client_id].state.support_item.item_id == "adrenaline_01", "Host stores requested support")
	check(count_pickups("painkiller_01") == 1 and count_pickups("adrenaline_01") == 0, "Host replacement has no duplicate pickup")
	for peer: int in [1, client_id]:
		var entry: Dictionary = world._players[peer]
		entry.node.apply_oil_barrel_carry(true)
		entry.node.current_hp = 0
		entry.state.current_hp = 0
		entry.node._die()
		check(not entry.state.carried_oil_barrel, "Host drops dying peer %d barrel" % peer)
	check(count_pickups("oil") == 2, "both deaths produce exactly two authoritative barrels")
	world._broadcast_reliable_world_snapshot()
	inspect_death.rpc_id(client_id)
@rpc("authority", "call_remote", "reliable")
func inspect_death() -> void:
	await get_tree().create_timer(0.25).timeout
	check(count_pickups("oil") == 2, "Client mirrors both death barrels without extra spawns")
	for entry: Dictionary in world._players.values():
		check(not entry.state.carried_oil_barrel and not entry.node.is_carrying_oil_barrel(), "dead entity no longer carries ghost barrel")
	check(count_pickups("painkiller_01") == 1, "support drop survives player death")
	finish_on_host.rpc_id(1)
@rpc("any_peer", "call_remote", "reliable")
func finish_on_host() -> void:
	if not host: return
	finish.rpc_id(client_id)
	await get_tree().create_timer(0.2).timeout
	_finish()
@rpc("authority", "call_remote", "reliable")
func finish() -> void:
	_finish()
func _finish() -> void:
	if done: return
	done = true
	for child: Node in get_children(): child.queue_free()
	await get_tree().process_frame
	Players.clear_seats()
	Net.leave()
	await get_tree().create_timer(0.8).timeout
	print("COMBAT_DUAL_COMPLETE role=%s checks=%d failures=%d" % ["host" if host else "client", checks, failures])
	get_tree().quit(0 if failures == 0 else 1)
