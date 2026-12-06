extends Node

## 安全屋禁自动补给、全战役补给池、真实丧尸掉落与即用回复；不写存档或配置。
const SESSION = preload("res://script/flow/game_session.gd")
const ITEM_MANAGER = preload("res://script/director/item_manager.gd")
const ENEMY = preload("res://object/enemy.tscn")
const INSTANTS = [preload("res://object/item_greenherbs.tres"), preload("res://object/item_mineralwater.tres")]
const WHITELIST = preload("res://script/network_whitelist.gd")
const COMBAT = "res://scene/maps/突袭-第一关-街道.tscn"
var checks := 0
var failures := 0

class GuardProbe extends "res://script/director/item_manager.gd":
	var decisions := 0
	var rescues := 0
	func _evaluate_and_spawn(_player: Node2D) -> void:
		decisions += 1
	func _maybe_fail_safe(_player: Node2D) -> bool:
		rescues += 1
		return false

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		printerr("SUPPLY_CHECK FAIL " + label)

func find_config(node: Node) -> DirectorConfig:
	if node is DirectorConfig:
		return node
	for child: Node in node.get_children():
		var cfg := find_config(child)
		if cfg != null:
			return cfg
	return null

func check_pool(pool: DropPoolData, label: String) -> void:
	check(pool != null, label + " has pool")
	if pool == null:
		return
	check(pool.items.size() == pool.weights.size(), label + " weight count")
	for item: ItemData in INSTANTS:
		var at := pool.items.find(item)
		check(at >= 0 and pool.items.count(item) == 1, label + " contains once " + item.item_id)
		if at >= 0:
			check(pool.weights[at] > 0, label + " positive weight " + item.item_id)

func settle(path: String) -> bool:
	var deadline := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < deadline:
		var session: Node = SESSION.find(get_tree())
		if session and is_instance_valid(session.active_map) and session.active_map.scene_file_path == path and session.active_map.has_meta("session_initialized"):
			for i in range(4):
				await get_tree().process_frame
			return true
		await get_tree().process_frame
	check(false, "map settled " + path)
	return false

func new_items(before: Array, id: String) -> Array:
	var found := []
	for node: Node in get_tree().get_nodes_in_group("ground_pickup"):
		if not before.has(node) and "item" in node and node.item != null and node.item.item_id == id:
			found.append(node)
	return found

func _ready() -> void:
	call_deferred("run")

func run() -> void:
	Global._run_active = false
	Global._run_recorded = true
	Director.set_process(false)
	check_pool(load("res://object/drop_pool_enemy_default.tres"), "enemy default")
	var safe_paths: Array[String] = []
	var combat_pools := 0
	for filename: String in DirAccess.get_files_at("res://scene/maps"):
		if not filename.ends_with(".tscn"):
			continue
		var path := "res://scene/maps/" + filename
		var scene: Node = (load(path) as PackedScene).instantiate()
		var cfg := find_config(scene)
		if Director._scene_is_safe_room(scene):
			safe_paths.append(path)
		elif cfg != null and cfg.drop_pool != null:
			check_pool(cfg.drop_pool, filename)
			combat_pools += 1
		scene.free()
	check(combat_pools == 18, "all 18 combat director pools covered")
	check(not safe_paths.is_empty(), "safehouse maps found")
	for item: ItemData in INSTANTS:
		check(item.use_on_pickup and WHITELIST.NETWORK_SUPPORTS.get(item.item_id) == item, "immediate use and network whitelist " + item.item_id)
	Players.clear_seats()
	var state := PlayerState.new()
	var character: CharacterData = load("res://object/character_bigg.tres").duplicate()
	state.init_from_character(character, "res://object/character_bigg.tres")
	Players.add_seat(state)
	Players.seats_authored = true
	Global.checkpoint.clear()
	var session: Node = SESSION.ensure(get_tree())
	get_tree().current_scene = session
	var probe := GuardProbe.new()
	add_child(probe)
	probe.setup(Director)
	for path: String in safe_paths:
		check(SESSION.request_map(get_tree(), path) == OK, "load " + path.get_file())
		if not await settle(path):
			continue
		var before := get_tree().get_nodes_in_group("ground_pickup")
		var actor: Node = Players.get_local_entity()
		actor.current_hp = 1
		Players.get_active_state().current_hp = 1
		probe._downed_seen = true
		probe._low_hp_time[actor.get_instance_id()] = 999.0
		probe._check_timer = 0.0
		probe.update(120.0, &"cooldown", 1)
		check(probe.decisions == 0 and probe.rescues == 0, path.get_file() + " no regular or fail-safe decision")
		check(probe._low_hp_time.is_empty() and not probe._downed_seen, path.get_file() + " clears low-health debt")
		for use_pool: bool in [true, false]:
			probe._spawn_pickup("副武器", actor.global_position, use_pool)
			probe._spawn_pickup("急救喷雾", actor.global_position, use_pool)
		await get_tree().process_frame
		check(before == get_tree().get_nodes_in_group("ground_pickup"), path.get_file() + " no automatic ground items")
		var summary: Node = session.active_map.find_child("ChapterSummary", true, false)
		if summary != null and summary.visible:
			summary.call("_finish_summary")
	check(SESSION.request_map(get_tree(), COMBAT) == OK, "load combat")
	await settle(COMBAT)
	Director._check_scene_change()
	var cfg: DirectorConfig = Director.current_config
	check(cfg != null, "combat config active")
	var manager: Node = Director.get_node("ItemManager")
	var actor: Node = Players.get_local_entity()
	var enemy: Node2D = ENEMY.instantiate()
	session.active_map.add_child(enemy)
	enemy.set_process(false)
	enemy.set_physics_process(false)
	enemy.global_position = actor.global_position + Vector2(160, 0)
	enemy.variant_data = null
	enemy.special_data = null
	cfg.enemy_drop_chance_common = 1.0
	for item: ItemData in INSTANTS:
		var pool := DropPoolData.new()
		pool.items = [item]
		pool.weights = [1.0]
		cfg.drop_pool = pool
		cfg.enemy_drop_pool = pool
		var before := get_tree().get_nodes_in_group("ground_pickup")
		enemy._maybe_drop_loot()
		await get_tree().process_frame
		await get_tree().process_frame
		check(new_items(before, item.item_id).size() == 1, "production zombie death drop " + item.item_id)
		before = get_tree().get_nodes_in_group("ground_pickup")
		manager._spawn_pickup("急救喷雾", actor.global_position + Vector2(220, 0))
		await get_tree().process_frame
		await get_tree().process_frame
		var dropped := new_items(before, item.item_id)
		check(dropped.size() == 1, "production director drop " + item.item_id)
		if dropped.size() == 1:
			state = Players.get_active_state()
			actor.current_hp = 1
			state.current_hp = 1
			state.current_tp = 0
			var inventory: Variant = state.to_dict()["inventory"]
			dropped[0]._player_ref = actor
			check(dropped[0]._do_pickup_use_immediately(state), "pickup consumes immediately " + item.item_id)
			check(state.current_hp > 1 if item.hp_restore > 0 else state.current_tp > 0, "pickup restores correct stat " + item.item_id)
			check(state.to_dict()["inventory"] == inventory, "instant item not stored " + item.item_id)
		await get_tree().process_frame
	enemy.queue_free()
	probe.queue_free()
	Global._run_active = false
	Global._run_recorded = true
	SESSION.end_session(get_tree())
	await get_tree().process_frame
	print("SUPPLY_RESULT checks=%d failures=%d safehouses=%d combat_pools=%d" % [checks, failures, safe_paths.size(), combat_pools])
	get_tree().quit(0 if failures == 0 else 1)
