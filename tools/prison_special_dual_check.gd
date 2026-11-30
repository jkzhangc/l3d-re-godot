extends Node2D

const FIX := preload("res://tools/contact_fire_fixture.gd")
const SUPPLY := preload("res://script/prop/extinguisher_supply.gd")
const POUNCE := preload("res://script/enemy/EnemyPounceState.gd")
var world: Node
var supply: Node
var prop: Node2D
var state: State
var host: bool = false
var client_id: int = 0
var checks: int = 0
var failures: int = 0
var done: bool = false
var hud: CanvasLayer
var markers: Control

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
	print("PRISON_SPECIAL_DUAL_CHECK %s role=%s %s" % ["PASS" if ok else "FAIL", "host" if host else "client", label])

func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	Global._run_active = false
	Global._run_recorded = true
	Global.selected_difficulty = 1
	Players.clear_seats()
	var port: int = 28351
	for arg: String in OS.get_cmdline_user_args():
		if arg == "--role=host": host = true
		if arg.begins_with("--port="): port = int(arg.trim_prefix("--port="))
	world = FIX.World.new()
	world.name = "NetworkWorld"
	add_child(world)
	prop = FIX.prop(self)
	prop.contact_fire_enabled = true
	supply = SUPPLY.new()
	add_child(supply)
	supply.set_process(false)
	Net.upnp_enabled = false
	Net.player_name = "PrisonHost" if host else "PrisonClient"
	if host:
		check(Net.host_game(port) == OK, "ENet host starts")
		add_player(1)
		for info: Array in [[100, "res://tres/specials/ハンターγ.tres"], [200, "res://tres/specials/ブラックタイガー.tres"]]:
			var enemy: CharacterBody2D = FIX.enemy(self, info[0], false)
			var data: SpecialEnemyData = load(info[1])
			enemy.special_data = data
			data.apply_to_enemy(enemy)
			enemy.position = Vector2(1500, 1500)
			enemy.get_node("StateMachine").set_process(false)
			enemy.get_node("StateMachine").set_physics_process(false)
			world._enemies[info[0]] = {"node_id": enemy.get_instance_id(), "scene_path": ""}
		world._host_world_ready = true
		print("PRISON_SPECIAL_DUAL_HOST_READY")
	else:
		Net.handshake_completed.connect(handshake)
		check(Net.join_game("127.0.0.1", port) == OK, "ENet client joins")

func add_player(peer_id: int) -> void:
	var player: CharacterBody2D = FIX.player(self, peer_id)
	world._players[peer_id] = {"node": player, "state": Players.get_state_for_entity(player), "input": Vector2.ZERO, "moving": false, "walking": false}

func handshake() -> void:
	world._client_local_ready = true
	world._quest_flags_synced = true
	fixture_ready.rpc_id(1)

@rpc("any_peer", "call_remote", "reliable")
func fixture_ready() -> void:
	if not host: return
	client_id = multiplayer.get_remote_sender_id()
	add_player(client_id)
	setup_hud()
	world._ready_client_peers[client_id] = true
	check(supply.ensure_supply() == 3, "Host creates three emergency bottles")
	await get_tree().process_frame
	await get_tree().process_frame
	world._register_untracked_host_pickups(1.0)
	world._send_reliable_world_snapshot(client_id)
	inspect_phase.rpc_id(client_id, 0)

func setup_hud() -> void:
	var my_peer: int = Net.get_my_peer_id()
	Players.set_local_entity(world._players[my_peer]["node"])
	Players.active_seat_index = Players.find_seat_by_owner_peer_id(my_peer)
	hud = load("res://scene/ui/combat_hud.tscn").instantiate()
	add_child(hud)
	markers = hud.get_node("OffscreenTeammates")

func wait_for_marker_count(expected: int) -> void:
	for tick: int in range(40):
		markers.refresh_markers()
		if markers._markers.size() == expected: return
		await get_tree().physics_frame

func hunter() -> CharacterBody2D:
	return world._resolve_enemy_entry(world._enemies[100])

@rpc("authority", "call_remote", "reliable")
func inspect_phase(phase: int) -> void:
	await get_tree().process_frame
	var enemy: CharacterBody2D = hunter()
	match phase:
		0:
			setup_hud()
			check(markers != null and markers.FONT_SIZE == 12, "Client real CombatHud installs 12px marker control")
			check(world._pickups.size() == 3, "Client receives exactly three authoritative supply pickups")
			for entry: Variant in world._pickups.keys():
				var pickup: Node = world._pickup_node(int(entry))
				check(pickup != null and pickup.item.item_id == "nitrogen_01" and pickup.network_pickup_id == int(entry) and not pickup.network_presentation_only, "supply pickup is usable nitrogen mirror")
			check(supply.ensure_supply() == 0, "Client does not duplicate Host supply")
			var spider: CharacterBody2D = world._resolve_enemy_entry(world._enemies[200])
			check(spider.spit_enabled and spider.spit_char_sequence == spider.attack_char_sequence, "spider spit data restored from real enemy snapshot")
			check(spider.spit_projectile_scene != null and spider.spit_impact_effect != null, "Client snapshot restores custom purple projectile and impact scenes")
			check(spider.spit_damage == 56.0, "Client snapshot restores updated spider base damage without double scaling")
		1:
			check(enemy.has_action_texture() and enemy.walk_texture == enemy.attack_texture, "Client sees pounce attack sheet via production action RPC")
			check(enemy.get_network_visual_char_index() == 1, "Client pounce first frame matches Host snapshot")
		2:
			check(enemy.has_action_texture() and enemy.get_network_visual_char_index() == 2, "Client recovery holds final attack frame and sheet")
		3:
			check(not enemy.has_action_texture(), "Client restores walking sheet only after recovery")
			check(enemy.get_network_visual_char_index() == enemy.walk_char_index, "Client restores normal walking index")
			var spit_found: bool = false
			for child: Node in get_children():
				if child is EnemyAcidSpit and not child._authoritative:
					spit_found = child.max_distance == 256
					check_spider_purple_visual(child, "Client mirror")
			check(spit_found, "spider real spit RPC creates 256px harmless Client mirror")
		4:
			await wait_for_marker_count(1)
			check(markers._markers.size() == 1, "Client shows one remote arrow after actual world position snapshot")
			if markers._markers.size() == 1:
				check(markers._markers[0]["text"] == "1P" and markers._markers[0]["direction"].x < 0, "Client sees Host 1P on left edge, never labels itself")
		5:
			await wait_for_marker_count(0)
			check(markers._markers.is_empty(), "Client removes remote arrow when Host returns onscreen")
	phase_done.rpc_id(1, phase)

@rpc("any_peer", "call_remote", "reliable")
func phase_done(phase: int) -> void:
	if not host or multiplayer.get_remote_sender_id() != client_id: return
	var enemy: CharacterBody2D = hunter()
	match phase:
		0:
			enemy.pounce_char_sequence.assign([1, 2])
			enemy.pounce_frame_durations.assign([0.1, 0.1])
			enemy.pounce_windup_seconds = 0.0
			enemy.pounce_hold_frame_during_dash = false
			enemy.attack_cooldown_frames = 30
			enemy._player_ref = world._players[1]["node"]
			state = POUNCE.new()
			state.character = enemy
			state.enter()
		1:
			state._enter_recover(enemy)
			state.process_update(0.21)
			check(enemy.has_action_texture() and enemy.get_network_visual_char_index() == 2, "Host holds full pounce sequence in recovery")
		2:
			state.process_update(0.5)
			state.exit()
			state.free()
			check(not enemy.has_action_texture(), "Host recovery ends before restoring walk sheet")
			var spider: CharacterBody2D = world._resolve_enemy_entry(world._enemies[200])
			spider.add_to_group("tank_enemies")
			spider._player_ref = world._players[1]["node"]
			spider.get_node("StateMachine/Spit")._seq = spider.spit_char_sequence
			spider.get_node("StateMachine/Spit")._fire_acid(spider)
			var authoritative_found: bool = false
			for child: Node in get_children():
				if child is EnemyAcidSpit and child._authoritative:
					authoritative_found = true
					check_spider_purple_visual(child, "Host projectile")
					check(is_equal_approx(child.damage, 50.4), "Host projectile deals approximately 50 normal difficulty damage after Boss scaling")
			check(authoritative_found, "Host real spit path creates authoritative purple projectile")
		3:
			world._players[1]["node"].global_position = Vector2(-1200, 480)
			world._players[client_id]["node"].global_position = Vector2(2400, 480)
			markers.refresh_markers()
			check(markers._markers.size() == 1, "Host shows remote arrow after remote player leaves viewport")
			if markers._markers.size() == 1:
				check(markers._markers[0]["text"] == "2P" and markers._markers[0]["direction"].x > 0, "Host sees Client 2P on right edge, never labels itself")
		4:
			world._players[1]["node"].global_position = Vector2(500, 400)
			world._players[client_id]["node"].global_position = Vector2(700, 400)
			markers.refresh_markers()
			check(markers._markers.is_empty(), "Host removes remote arrow when Client returns onscreen")
		5:
			check(true, "Client verified supply, special skills and teammate HUD over ENet")
			finish.rpc_id(client_id)
			await get_tree().create_timer(0.5).timeout
			_finish()
			return
	world._send_reliable_world_snapshot(client_id)
	inspect_phase.rpc_id(client_id, phase + 1)

func check_spider_purple_visual(projectile: EnemyAcidSpit, origin: String) -> void:
	check(projectile._sprite.texture.resource_path == "res://art/misc/蜘蛛紫毒弾.png", origin + " uses purple flying animation")
	check(projectile.impact_effect != null and projectile.impact_effect.resource_path == "res://anim/anim_effect_蜘蛛紫毒.tscn", origin + " carries purple impact animation")
	projectile._play_impact_effect()
	var found: bool = false
	for child: Node in get_children():
		if child is VXAnimSprite and child.texture.resource_path == "res://art/Animations/蜘蛛紫毒.png":
			found = child.tone == Color.WHITE and not child._sprites.is_empty() and child._sprites[0].texture == child.texture
			child.queue_free()
	check(found, origin + " renders purple impact through production path")

@rpc("authority", "call_remote", "reliable")
func finish() -> void:
	await get_tree().create_timer(0.2).timeout
	_finish()

func _finish() -> void:
	if done: return
	done = true
	for child: Node in get_children(): child.queue_free()
	await get_tree().process_frame
	Players.clear_seats()
	Net.leave()
	# 和接触火焰双端夹具一致：先释放实体并正常退房，再等音频/异步回调完成。
	await get_tree().create_timer(0.8).timeout
	print("PRISON_SPECIAL_DUAL_COMPLETE role=%s checks=%d failures=%d" % ["host" if host else "client", checks, failures])
	get_tree().quit(0 if failures == 0 else 1)
