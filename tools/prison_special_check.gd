extends Node2D

const FIX := preload("res://tools/contact_fire_fixture.gd")
const SUPPLY := preload("res://script/prop/extinguisher_supply.gd")
const POUNCE := preload("res://script/enemy/EnemyPounceState.gd")
var checks: int = 0
var failures: int = 0
var transitions: Array[String] = []

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
	print("PRISON_SPECIAL %s %s" % ["PASS" if ok else "FAIL", label])

func _ready() -> void:
	call_deferred("_run")

func frames(count: int = 3) -> void:
	for i: int in range(count):
		await get_tree().physics_frame
		await get_tree().process_frame

func _run() -> void:
	Director.set_process(false)
	Global._run_active = false
	Global._run_recorded = true
	Players.clear_seats()
	await frames()
	await test_collision()
	await test_supply()
	await test_pounce()
	await test_spider()
	await test_teammate_markers()
	Players.clear_seats()
	await get_tree().create_timer(1.0).timeout
	print("PRISON_SPECIAL_COMPLETE checks=%d failures=%d" % [checks, failures])
	get_tree().quit(0 if failures == 0 else 1)

func test_collision() -> void:
	var prop: Node2D = FIX.prop(self)
	prop.position = Vector2(1400, 1400)
	await frames()
	var body: StaticBody2D = prop.get_node("Collision")
	var shape: CollisionShape2D = body.get_node("Shape")
	check(body.collision_layer == 0 and shape.disabled, "serialized body disabled when blocking false before ready")
	var query := PhysicsPointQueryParameters2D.new()
	query.position = prop.position
	query.collision_mask = 33
	check(get_world_2d().direct_space_state.intersect_point(query).is_empty(), "disabled prop no physical player or bullet obstruction")
	prop.blocking = true
	await frames()
	check(body.collision_layer == 33 and not shape.disabled, "runtime blocking true restores scene body")
	check(not get_world_2d().direct_space_state.intersect_point(query).is_empty(), "enabled body really participates in physics")
	prop.blocking = false
	await frames()
	check(get_world_2d().direct_space_state.intersect_point(query).is_empty(), "runtime blocking false removes physical obstruction")
	prop.blocking = true
	await frames()
	prop.consumed = true
	prop._apply_consumed_visual()
	await frames()
	check(body.collision_layer == 0 and shape.disabled, "extinguishing disables authored body")
	prop._create_collision()
	await frames()
	check(body.collision_layer == 0, "consumed prop cannot recreate collision")
	prop.queue_free()
	await frames()

func clear_pickups() -> void:
	for item: Node in get_tree().get_nodes_in_group(&"healing_pickup"):
		item.queue_free()
	await frames()

func test_supply() -> void:
	var p: CharacterBody2D = FIX.player(self, 1)
	p.position = Vector2(400, 400)
	var fire: Node2D = FIX.prop(self)
	fire.contact_fire_enabled = true
	var supply: Node = SUPPLY.new()
	add_child(supply)
	supply.set_process(false)
	check(supply.ensure_supply() == 3, "zero stock while fire alive grants three bottles")
	check(supply.available_stock() == 3, "deferred spawns reserve stock immediately")
	check(supply.ensure_supply() == 0, "same frame second death cannot duplicate emergency supply")
	await frames()
	check(supply.available_stock() == 3, "three actual pickups registered")
	for item: Node in get_tree().get_nodes_in_group(&"healing_pickup"):
		check(item.item.item_id == "nitrogen_01" and item.cap_exempt, "bottles are correct item and exempt from junk cap")
	await clear_pickups()
	var state: PlayerState = Players.get_seat(0)
	state.throwable = load("res://object/item_nitrogen.tres")
	state.throwable_count = 2
	check(supply.available_stock() == 2 and supply.ensure_supply() == 0, "player carried stack prevents duplicate emergency supply")
	supply.kill_drop_chance = 1.0
	var enemy: CharacterBody2D = FIX.enemy(self, 270, false)
	await frames()
	enemy.died.emit(enemy)
	check(supply.available_stock() == 3, "real enemy death signal grants one bottle at low stock")
	enemy.died.emit(enemy)
	check(supply.available_stock() == 3, "stock target limits extra kill drops")
	await frames()
	await clear_pickups()
	state.throwable = null
	state.throwable_count = 0
	fire.consumed = true
	check(supply.ensure_supply() == 0, "all fire extinguished stops emergency supply")
	fire.consumed = false
	supply.enabled = false
	check(supply.ensure_supply() == 0, "supply Inspector switch disables grants")
	supply.enabled = true
	var peer := ENetMultiplayerPeer.new()
	check(peer.create_server(0, 1) == OK, "authority gate fixture creates isolated ENet peer")
	multiplayer.multiplayer_peer = peer
	Net.handshake_ok = true
	Net.is_host = false
	check(supply.ensure_supply() == 0, "Client cannot create emergency pickups")
	Net.handshake_ok = false
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	peer.close()
	Net.is_host = false
	enemy.queue_free()
	supply.queue_free()
	fire.queue_free()
	p.queue_free()
	await frames()
	Players.clear_seats()
	var map: Node = load("res://scene/maps/死亡岛-第二关-监狱内.tscn").instantiate()
	check(map.get_node_or_null("ExtinguisherSupply") != null, "real prison map has dedicated supply controller")
	check(map.get_node("ExtinguisherSupply").emergency_count == 3, "real map config three emergency bottles")
	map.free()

func test_pounce() -> void:
	var p: CharacterBody2D = FIX.player(self, 1)
	var enemy: CharacterBody2D = FIX.enemy(self, 280, false)
	enemy.get_node("StateMachine").set_process(false)
	enemy.get_node("StateMachine").set_physics_process(false)
	p.position = enemy.position + Vector2(1000, 0)
	enemy._player_ref = p
	var data: SpecialEnemyData = load("res://tres/specials/ハンターγ.tres").duplicate()
	data.pounce_char_sequence = [1, 2, 3]
	data.pounce_frame_durations = [0.1, 0.2, 0.3]
	data.apply_to_enemy(enemy)
	check(enemy.pounce_char_sequence == [1, 2, 3] and enemy.pounce_frame_durations == [0.1, 0.2, 0.3], "resource injects independent sequence and durations")
	enemy.pounce_windup_seconds = 0.0
	enemy.pounce_hold_frame_during_dash = false
	enemy.attack_cooldown_frames = 30
	var walk: Texture2D = enemy.walk_texture
	var walk_index: int = enemy.walk_char_index
	var state: State = POUNCE.new()
	state.character = enemy
	state.transition_requested.connect(func(next: String): transitions.append(next))
	state.enter()
	check(enemy.get_network_visual_char_index() == 1, "pounce starts at dedicated sequence first frame")
	check(enemy.walk_texture == enemy.attack_texture and enemy.has_action_texture(), "pounce switches to attack sheet")
	state.process_update(0.11)
	check(enemy.get_network_visual_char_index() == 2, "pounce advances with dedicated frame duration")
	state._enter_recover(enemy)
	check(enemy.get_network_visual_char_index() == 2 and enemy.has_action_texture(), "dash ending does not jump last frame or restore walk")
	state.process_update(0.21)
	check(enemy.get_network_visual_char_index() == 3 and transitions.is_empty(), "remaining sequence finishes after dash before cooldown")
	state.process_update(0.28)
	check(transitions.is_empty() and enemy.has_action_texture(), "sequence duration cannot consume recovery early")
	state.process_update(0.49)
	check(transitions.is_empty() and enemy.get_network_visual_char_index() == 3 and enemy.has_action_texture(), "recovery holds last frame and action sheet")
	state.process_update(0.02)
	check(transitions == ["Chase"], "only after full sequence and recovery return to chase")
	state.exit()
	check(enemy.walk_texture == walk and enemy.walk_char_index == walk_index and not enemy.has_action_texture(), "exit restores original walk sheet and index")
	check(enemy.get_network_visual_char_index() == walk_index, "network visual frame restored on state exit")
	state.free()
	enemy.pounce_char_sequence.clear()
	enemy.pounce_frame_durations.clear()
	enemy.pounce_hold_frame_during_dash = true
	enemy._player_ref = p
	state = POUNCE.new()
	state.character = enemy
	state.enter()
	check(state._sequence == enemy.attack_char_sequence, "empty custom sequence falls back to attack sequence")
	check(enemy.get_network_visual_char_index() == enemy.attack_char_sequence[1], "legacy hold-frame behavior preserved in dash")
	state.exit()
	state.free()
	enemy.queue_free()
	p.queue_free()
	await frames()
	Players.clear_seats()

func test_spider() -> void:
	var data: SpecialEnemyData = load("res://tres/specials/ブラックタイガー.tres")
	check(data.boss_tier and data.spit_enabled, "black tiger spider boss has spit enabled")
	check(data.spit_char_sequence == data.attack_char_sequence, "spider spit sequence initially matches attack sequence")
	var enemy: CharacterBody2D = FIX.enemy(self, 290, false)
	data.apply_to_enemy(enemy)
	check(enemy.spit_enabled and enemy.spit_projectile_range == 256, "spider data injects spit and range")
	var prior_difficulty: int = Global.selected_difficulty
	enemy.add_to_group("tank_enemies")
	for difficulty: int in [0, 1, 2, 3]:
		Global.selected_difficulty = difficulty
		var expected: float = 50.4 * Global.difficulty_enemy_damage()
		check(is_equal_approx(enemy.get_spit_damage(), expected), "spider actual Boss poison follows difficulty %d" % difficulty)
	Global.selected_difficulty = prior_difficulty
	enemy.remove_from_group("tank_enemies")
	check(data.spit_projectile_scene != null and enemy.spit_projectile_scene == data.spit_projectile_scene, "spider custom projectile survives data application")
	check(data.spit_impact_effect != null and enemy.spit_impact_effect == data.spit_impact_effect, "spider purple impact survives data application")
	var projectile: EnemyAcidSpit = data.spit_projectile_scene.instantiate()
	projectile.position = Vector2(4000, 4000)
	projectile.impact_effect = enemy.spit_impact_effect
	projectile.impact_tone = enemy.spit_impact_tone
	add_child(projectile)
	projectile.set_physics_process(false)
	check(projectile._sprite.texture.resource_path == "res://art/misc/蜘蛛紫毒弾.png", "spider flying sheet uses dedicated purple texture")
	check(projectile._sprite.hframes == 3 and projectile._sprite.vframes == 4, "purple flying sheet preserves directional animation layout")
	projectile._play_impact_effect()
	var impact_found: bool = false
	for child: Node in get_children():
		if child is VXAnimSprite and child.texture.resource_path == "res://art/Animations/蜘蛛紫毒.png":
			impact_found = true
			check(child.tone == Color.WHITE, "purple impact is not multiplied by shared green tint")
			check(child.position_offset == Vector2(0, -12) and child.frame_sequence == [15, 16, 17, 18, 5], "purple impact preserves frame sequence and offset")
			check(not child._sprites.is_empty() and child._sprites[0].texture == child.texture, "purple impact actually renders its imported texture")
			child.queue_free()
	check(impact_found, "authoritative projectile spawns purple impact through production path")
	projectile.queue_free()
	var original: EnemyAcidSpit = load("res://object/enemy_acid_spit.tscn").instantiate()
	check(original.get_node("Sprite2D").texture.resource_path == "res://art/misc/ブレインディモス酸弾.png", "shared acid projectile remains unchanged and green")
	original.free()
	var ordinary: SpecialEnemyData = load("res://tres/specials/ブレインディモス.tres")
	check(ordinary.spit_projectile_scene == null, "other acid spitter keeps shared default projectile")
	var target := CharacterBody2D.new()
	add_child(target)
	for distance: float in [95.0, 96.0, 200.0, 201.0]:
		target.position = enemy.position + Vector2(distance, 0)
		check(enemy.get_node("StateMachine/Chase")._can_spit(enemy, target) == (distance >= 96 and distance <= 200), "spider trigger boundary %.0f" % distance)
	enemy.queue_free()
	target.queue_free()
	await frames()


func test_teammate_markers() -> void:
	var ui_script: GDScript = load("res://script/ui/offscreen_teammates.gd")
	var bounds := Rect2(0, 0, 1280, 960)
	for target: Vector2 in [Vector2(-100, 480), Vector2(1500, 480), Vector2(640, -100), Vector2(640, 1200), Vector2(-900, -900), Vector2(2200, -900), Vector2(-900, 1800), Vector2(2200, 1800)]:
		var marker: Dictionary = ui_script.make_marker(target, bounds, 2)
		check(not marker.is_empty() and bounds.encloses(marker["tag"]), "offscreen marker stays in viewport %s" % target)
		check((marker["direction"] as Vector2).dot((target - (marker["tip"] as Vector2)).normalized()) > 0.999, "arrow points toward teammate %s" % target)
	check(ui_script.make_marker(Vector2(640, 2000), bounds, 1)["tip"].y <= 904, "bottom marker reserves existing latency/footer HUD")
	check(ui_script.make_marker(Vector2(640, 480), bounds, 1).is_empty(), "onscreen teammate has no arrow")
	check(ui_script.make_marker(Vector2(0, 480), bounds, 1).is_empty(), "visible left boundary has no arrow")
	check(not ui_script.make_marker(Vector2(1280, 480), bounds, 1).is_empty(), "outside right boundary shows arrow")
	var layer := CanvasLayer.new()
	add_child(layer)
	var ui: Control = ui_script.new()
	layer.add_child(ui)
	ui.set_process(false)
	check(ui.mouse_filter == Control.MOUSE_FILTER_IGNORE and ui.focus_mode == Control.FOCUS_NONE and ui_script.FONT_SIZE == 24, "24px marker cannot capture mouse, focus or virtual controls")
	var marker_font: Font = Global.get_ui_font()
	for seat: int in range(4):
		var text_size: Vector2 = marker_font.get_string_size("%dP" % (seat + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, ui_script.FONT_SIZE)
		check(text_size.x <= ui_script.TAG_SIZE.x - 8 and marker_font.get_height(ui_script.FONT_SIZE) <= ui_script.TAG_SIZE.y - 4, "24px seat %d label fits enlarged background" % (seat + 1))
	var actors: Array[Node2D] = []
	for peer: int in [1, 2, 3, 4]:
		var state := PlayerState.new()
		state.owner_peer_id = peer
		var seat: int = Players.add_seat(state)
		var actor := Node2D.new()
		actor.position = bounds.get_center()
		add_child(actor)
		Players.register_entity(actor, seat)
		actors.append(actor)
	Players.set_local_entity(actors[0])
	actors[1].position = Vector2(-100, 480)
	ui.refresh_markers()
	check(ui._markers.is_empty(), "singleplayer never shows multiplayer directions")
	Net.upnp_enabled = false
	check(Net.host_game(0) == OK, "isolated local marker network starts")
	ui.refresh_markers()
	check(ui._markers.size() == 1 and ui._markers[0]["text"] == "2P", "only real offscreen remote seat is labelled")
	Players.active_seat_index = 2
	actors[2].position = Vector2(1500, 480)
	ui.refresh_markers()
	check(ui._markers.size() == 2, "stale active seat does not hide a remote teammate")
	var hud: CanvasLayer = load("res://script/ui/combat_hud.gd").new()
	check(hud._remote_seat_indices() == [1, 2, 3], "remote HP list uses peer ownership, not stale active seat")
	hud.free()
	actors[2].position = Vector2(-120, 480)
	actors[3].position = Vector2(-140, 480)
	ui.refresh_markers()
	check(ui._markers.size() == 3, "three same-edge teammates remain visible")
	for i: int in range(ui._markers.size()):
		for j: int in range(i):
			check(not (ui._markers[i]["tag"] as Rect2).intersects(ui._markers[j]["tag"]), "same-edge player labels do not overlap")
	var old_transform: Transform2D = get_viewport().canvas_transform
	get_viewport().canvas_transform = Transform2D(Vector2(2, 0), Vector2(0, 2), Vector2(1000, -300))
	ui.refresh_markers()
	check(ui._markers.is_empty(), "camera pan and zoom correctly bring remote players onscreen")
	get_viewport().canvas_transform = old_transform
	actors[1].hide()
	ui.refresh_markers()
	check(ui._markers.size() == 2, "hidden map-transition actors have no marker")
	actors[1].show()
	actors[3].queue_free()
	await frames()
	ui.refresh_markers()
	check(ui._markers.size() == 2, "freed teammate reference is pruned safely")
	Net.leave()
	ui.refresh_markers()
	check(ui._markers.is_empty(), "leaving multiplayer clears stale arrows")
	for actor: Node2D in actors:
		if is_instance_valid(actor): actor.queue_free()
	layer.queue_free()
	Players.clear_seats()
	await frames()
