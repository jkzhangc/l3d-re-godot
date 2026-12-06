extends Node

## 真实 GameSession + 安全屋/战斗图；不读写玩家存档或配置。
const SESSION = preload("res://script/flow/game_session.gd")
const SPRITE = preload("res://script/player_sprite_renderer.gd")
const SAFE := "res://scene/maps/突袭-第一关-开头安全屋-户外.tscn"
const COMBAT := "res://scene/maps/突袭-第一关-街道.tscn"
const DORA := "res://object/character_doraemon.tres"
# 保留生产收包/举枪逻辑，仅观察调用武器刷新时角色是否已经就绪。
class SpawnOrderWorld extends "res://script/network_world.gd":
	var character_before_weapon := false
	func _ready() -> void:
		set_process(false)
		set_physics_process(false)
	func _apply_client_weapon_snapshot(state: PlayerState, node: CharacterBody2D, public_state: Dictionary) -> WeaponData:
		character_before_weapon = node.current_character != null
		return super._apply_client_weapon_snapshot(state, node, public_state)

var checks := 0
var failures := 0

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
	print("RESPAWN_CHECK %s %s" % ["PASS" if ok else "FAIL", label])

func settle(path: String, previous: Node = null) -> void:
	var deadline := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < deadline:
		var session: Node = SESSION.find(get_tree())
		if session and is_instance_valid(session.active_map) and session.active_map != previous \
				and session.active_map.scene_file_path == path and session.active_map.has_meta("session_initialized"):
			for i: int in range(5):
				await get_tree().process_frame
			return
		await get_tree().process_frame
	check(false, "map settled: " + path)

func state_for(path: String) -> PlayerState:
	var state := PlayerState.new()
	state.init_from_character((load(path) as CharacterData).duplicate() as CharacterData, path)
	return state

func _ready() -> void:
	await get_tree().process_frame
	Global._run_active = false
	Global._run_recorded = true
	Director.set_process(false)
	var debug_before: bool = Global.debug_enabled
	Global.debug_enabled = false
	check(DORA not in CharacterCatalog.get_available_character_paths(), "release-like catalog hides unfinished character")
	Global.debug_enabled = true
	check((DORA in CharacterCatalog.get_available_character_paths()) == OS.is_debug_build(), "debug catalog exposes flagged Doraemon only in debug build")
	check((load(DORA) as CharacterData).debug_only, "Doraemon resource flagged")
	var extra := CharacterData.new()
	extra.debug_only = true
	check(CharacterCatalog._is_character_visible(extra) == OS.is_debug_build(), "visibility uses data, not Doraemon name")
	Global.debug_enabled = debug_before

	Players.clear_seats()
	Players.add_seat(state_for("res://object/character_bigg.tres"))
	Players.add_seat(state_for("res://object/character_suneo.tres"))
	Players.seats_authored = true
	Global.checkpoint.clear()
	var session: Node = SESSION.ensure(get_tree())
	get_tree().current_scene = session # runner remains a root sibling throughout reloads
	check(SESSION.request_map(get_tree(), COMBAT) == OK, "standalone combat map first boot")
	await settle(COMBAT)
	check(not Global.checkpoint.is_empty() and (Global.checkpoint["seats"][0] as PlayerState).current_hp > 0, "no-safehouse debug start still has live fallback checkpoint")
	check(SESSION.request_map(get_tree(), SAFE) == OK, "load real safehouse")
	await settle(SAFE)
	var shotgun := load("res://object/weapon_shotgun_03.tres") as WeaponData
	var pistol := load("res://object/weapon_pistol.tres") as WeaponData
	var actor: Node = Players.get_local_entity()
	check(actor.current_character.get_character_key() == "bigg", "real player bound to Gian")
	for weapon: WeaponData in [pistol, shotgun]:
		actor.enter_weapon_mode(weapon)
		var renderer := SPRITE.new(actor)
		check(renderer._weapon_body_texture(weapon) == actor.current_character.get_weapon_walk_texture(weapon.weapon_state_name), "Gian own weapon art: " + weapon.item_id)
	actor.exit_weapon_mode()
	var unbound: Node = (load("res://object/player.tscn") as PackedScene).instantiate()
	unbound.configure_network_entity(99, 99)
	get_tree().root.add_child(unbound)
	unbound.enter_weapon_mode(shotgun)
	check(not SPRITE._missing_body_warned.has("<无角色>/Shotgun"), "unbound network actor does not falsely report missing shotgun art")
	unbound.apply_network_spawn_state(Players.get_seat(0).character, 100, Vector2.ZERO, 0)
	check(SPRITE.new(unbound)._weapon_body_texture(shotgun) == Players.get_seat(0).character.get_weapon_walk_texture("Shotgun"), "late spawn binding resolves correct weapon body")
	unbound.queue_free()

	var state: PlayerState = Players.get_seat(0)
	state.equipment["primary"] = shotgun
	state.weapon_magazines[shotgun.item_id] = 3
	state.weapon_durability["knife_01"] = 41.0
	state.current_tp = 23
	state.healing_item = load("res://object/item_first_aid_spray.tres")
	state.healing_item_count = 2
	state.support_item = load("res://object/item_adrenaline.tres")
	state.throwable = load("res://object/item_grenade.tres")
	state.throwable_count = 2
	var second: PlayerState = Players.get_seat(1)
	second.equipment_alt["secondary"] = pistol
	second.backpack_index = 1
	second.active_weapon_slot = "secondary"
	Players.team_spray_item = state.healing_item
	Players.team_spray_count = 2
	Global.gold = 123
	Global.capture_departure_checkpoint()
	var expected: Array = [state.to_dict(), second.to_dict()]
	var snapshot: PlayerState = Global.checkpoint["seats"][0]
	check(snapshot != state, "checkpoint owns separate PlayerState")
	for round_index: int in range(2):
		check(SESSION.request_map(get_tree(), COMBAT) == OK, "leave safehouse round %d" % round_index)
		await settle(COMBAT)
		Global.capture_departure_checkpoint()
		check(Global.get_checkpoint_scene() == SAFE, "combat teleport does not replace safehouse anchor")
		for seat: PlayerState in Players.seats:
			seat.current_hp = 0
			seat.current_tp = 0
			seat.equipment.clear()
			seat.equipment_alt.clear()
			seat.weapon_magazines.clear()
			seat.weapon_durability.clear()
			seat.inventory.clear()
			seat.healing_item_count = 0
			seat.support_item = null
			seat.throwable = null
			seat.throwable_count = 0
		Global.gold = 0
		Players.team_spray_count = 0
		Players.team_spray_item = null
		var old_map: Node = session.active_map
		actor = Players.get_local_entity()
		if round_index == 0:
			actor._reload_from_save()
		else:
			# 第二轮走完整死亡 → 黑屏 → 等待 → 自动重载；仅缩短本进程表现时长。
			Global.death_fade_duration = 0.05
			Global.death_black_hold = 0.05
			actor.current_hp = 0
			actor._die()
		await settle(SAFE, old_map)
		check(Players.seat_count() == 2, "repeat death retains whole team")
		for i: int in range(2):
			var actual: Dictionary = Players.get_seat(i).to_dict()
			for field: String in ["equipment", "equipment_alt", "backpack_index", "active_weapon_slot", "weapon_magazines", "weapon_durability", "inventory", "current_hp", "current_tp", "healing_item", "healing_item_count", "support_item", "throwable", "throwable_count"]:
				check(actual[field] == expected[i][field], "round %d seat %d restores %s" % [round_index, i, field])
		check(Global.gold == 123 and Players.team_spray_count == 2 and Players.team_spray_item != null, "gold and spray pool restored as pair")
		check(Players.get_local_entity().current_character.get_character_key() == "bigg", "respawn actor bound to restored character")
		check(Players.get_state_for_entity(Players.get_local_entity()) == Players.get_seat(0), "respawn entity uses new checkpoint seat, not dead state")
	Global._run_active = false
	Global._run_recorded = true
	SESSION.end_session(get_tree())
	await get_tree().process_frame
	await get_tree().process_frame
	# 在受控本机 Host 上模拟快照后掉线/中途加入，不伪造远端 RPC。
	var host_state: PlayerState = Players.get_seat(0)
	var left_state: PlayerState = Players.get_seat(1)
	host_state.owner_peer_id = 1
	left_state.owner_peer_id = 2
	Global.capture_checkpoint()
	Net.upnp_enabled = false
	check(Net.host_game(0) == OK, "isolated host for roster restoration")
	Net._player_names = {1: "Host", 3: "Late"}
	Net._player_character_paths = {1: host_state.character_path, 3: left_state.character_path}
	Global.restore_checkpoint()
	check(Players.seat_count() == 2 and Players.find_seat_by_owner_peer_id(2) < 0, "disconnected checkpoint peer not resurrected")
	var late: PlayerState = Players.get_seat(Players.find_seat_by_owner_peer_id(3))
	check(late != null and late.character_path == left_state.character_path and late.current_hp > 0, "late joiner gets chosen character and live state")
	check(Net.get_session_player_state(1) == Players.get_seat(Players.find_seat_by_owner_peer_id(1)), "Host session cache references restored seat")
	check(Net.get_session_player_state(3) == late, "late join session cache references fresh seat")
	Net.leave()
	await get_tree().process_frame
	var mirror := SpawnOrderWorld.new()
	add_child(mirror)
	mirror.net = Net
	mirror._players_parent = mirror
	var packet := {"character_path": "res://object/character_bigg.tres", "hp": 100.0,
		"primary_weapon_id": shotgun.item_id, "active_weapon_slot": "primary", "weapon_raised": true,
		"position": Vector2.ZERO, "facing": 0}
	mirror._ensure_client_player(99, packet, true)
	check(mirror.character_before_weapon, "production Client first raised-weapon snapshot binds character before weapon")
	var mirrored: Node = mirror._players[99]["node"]
	check(mirrored.current_character.get_character_key() == "bigg" and mirrored.is_weapon_mode_active(), "production Client creates Gian with raised shotgun")
	check(SPRITE.new(mirrored)._weapon_body_texture(shotgun) == mirrored.current_character.get_weapon_walk_texture("Shotgun"), "production Client uses Gian shotgun body")
	var initial_character: CharacterData = mirrored.current_character
	mirror._ensure_client_player(99, packet, false)
	check(mirrored.current_character == initial_character, "movement snapshot does not respawn existing Client entity")
	mirror._remove_player(99)
	mirror.queue_free()
	await get_tree().process_frame
	await get_tree().create_timer(0.2).timeout
	print("RESPAWN_RESULT checks=%d failures=%d" % [checks, failures])
	get_tree().quit(0 if failures == 0 else 1)
