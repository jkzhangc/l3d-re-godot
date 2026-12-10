extends Node2D

const FIX := preload("res://tools/contact_fire_fixture.gd")
const SPOT := preload("res://script/director/spawn_spot_resolver.gd")
var checks: int = 0
var failures: int = 0

class MobileGuide extends "res://script/controls_guide.gd":
	func _parse_and_build(path: String) -> void:
		_is_mobile = true
		super._parse_and_build(path)

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok: failures += 1
	print("PROP_GUIDE %s %s" % ["PASS" if ok else "FAIL", label])

func frames(count: int = 3) -> void:
	for i: int in count: await get_tree().process_frame

func _ready() -> void:
	await frames()
	Director.set_process(false)
	Global._run_active = false
	Global._run_recorded = true
	Players.clear_seats()
	# Use the production harbor container at its authored location, on real nonblocking floor tiles.
	var ss: SceneState = load("res://scene/maps/死亡岛-第四关-港口.tscn").get_state()
	var pos := Vector2.ZERO
	for i: int in ss.get_node_count():
		if str(ss.get_node_path(i)).ends_with("UpperLayer/OilBarrelContainer"):
			for j: int in ss.get_node_property_count(i):
				if ss.get_node_property_name(i, j) == &"position": pos = ss.get_node_property_value(i, j)
	check(pos != Vector2.ZERO, "locate actual harbor oil container without hardcoded coordinate")
	var image := Image.create(32, 32, false, Image.FORMAT_RGBA8)
	image.fill(Color(0.15, 0.2, 0.2))
	var atlas := TileSetAtlasSource.new()
	atlas.texture = ImageTexture.create_from_image(image)
	atlas.texture_region_size = Vector2i(32, 32)
	atlas.create_tile(Vector2i.ZERO)
	var tiles := TileSet.new()
	tiles.tile_size = Vector2i(32, 32)
	tiles.add_source(atlas, 0)
	var floor_layer := TileMapLayer.new()
	floor_layer.tile_set = tiles
	add_child(floor_layer)
	var center: Vector2i = floor_layer.local_to_map(pos)
	for x: int in range(-8, 9):
		for y: int in range(-8, 9): floor_layer.set_cell(center + Vector2i(x,y), 0, Vector2i.ZERO)
	var container: Node2D = load("res://object/oil_barrel_container.tscn").instantiate()
	container.position = pos
	add_child(container)
	container.set_process(false)
	var p: CharacterBody2D = FIX.player(self, 1)
	p.network_controlled = false
	p.get_node("StateMachine").set_process(false)
	p.get_node("StateMachine").set_physics_process(false)
	p.global_position = pos + Vector2(18, 12)
	await get_tree().physics_frame
	await frames()
	check(not SPOT.is_tile_blocked(p, p.global_position, true), "old tile-only rescue misses production prop penetration")
	check(SPOT.has_tile(p, p.global_position), "reproduced on normal valid floor, not outside map")
	check(not SPOT.is_static_geometry_free(p, p.global_position, 2.0, false), "real foot shape detects deep prop penetration")
	var trapped: Vector2 = p.global_position
	p._rescue_if_stuck(0.5)
	check(p.global_position == trapped, "first penetration observation does not teleport")
	p._rescue_if_stuck(0.5)
	check(p.global_position != trapped, "confirmed penetration is rescued from container")
	check(SPOT.is_static_geometry_free(p, p.global_position), "landing clears complete foot box and static prop")
	check(SPOT.has_tile(p, p.global_position) and p.velocity.is_zero_approx(), "landing stays on map and clears residual velocity")
	p.global_position = pos + Vector2(29, 0)
	p._rescue_if_stuck(0.5)
	p._rescue_if_stuck(0.5)
	check(p.global_position == pos + Vector2(29, 0), "normal close contact with container never teleports")
	p.global_position = pos + Vector2(100, 0)
	var enemies: Array[Node] = []
	for i: int in 8:
		var e: CharacterBody2D = FIX.enemy(self, 300 + i, true)
		e.global_position = p.global_position
		enemies.append(e)
	await get_tree().physics_frame
	await frames()
	p._rescue_if_stuck(0.5)
	p._rescue_if_stuck(0.5)
	check(p.global_position == pos + Vector2(100, 0), "being surrounded by enemies alone never triggers rescue")
	check(SPOT.is_static_geometry_free(p, p.global_position), "enemy occupancy excluded from safe landing probe")
	for e: Node in enemies: e.queue_free()
	for guard: String in ["dead", "swallow", "cinematic", "client"]:
		p.global_position = trapped
		p._is_dying = guard == "dead"
		p.network_swallow_locked = guard == "swallow"
		p.set_meta("finale_cinematic", guard == "cinematic")
		Net.handshake_ok = guard == "client"
		Net.is_host = false
		p._rescue_if_stuck(0.5)
		p._rescue_if_stuck(0.5)
		check(p.global_position == trapped, "rescue respects %s authority/lifecycle guard" % guard)
	Net.handshake_ok = false
	p._is_dying = false
	p.network_swallow_locked = false
	p.remove_meta("finale_cinematic")
	p.queue_free()
	await frames()
	Players.clear_seats()
	var guide: Control = load("res://scene/controls_guide.tscn").instantiate()
	add_child(guide)
	await frames(6)
	check(guide._sections.size() == 11, "desktop has eleven independent categories")
	check(guide._sections[0].expanded and not guide._sections[1].expanded, "only quick start opens initially")
	guide._toggle_section(3)
	await frames()
	check(guide._sections[3].body.visible and guide._sections[0].body.visible, "opening one category preserves another expanded category")
	guide._sections[3].header.pressed.emit()
	await frames()
	check(not guide._sections[3].body.visible, "actual category button collapses its body")
	var ev := InputEventAction.new()
	ev.action = "确定键"; ev.pressed = true
	guide._unhandled_input(ev)
	await frames()
	check(is_instance_valid(guide) and guide._sections[3].expanded, "confirm expands selected category, never returns to title")
	ev.action = "左"; guide._unhandled_input(ev)
	check(not guide._sections[3].expanded, "left collapses selected category")
	ev.action = "右"; guide._unhandled_input(ev)
	check(guide._sections[3].expanded, "right expands selected category")
	guide._set_all_sections(false)
	await frames()
	var visible: int = 0
	for section: Dictionary in guide._sections:
		if section.body.visible: visible += 1
	check(visible == 0, "collapse all leaves every header usable")
	guide._set_all_sections(true)
	await frames(5)
	visible = 0
	for section: Dictionary in guide._sections:
		if section.body.visible: visible += 1
	check(visible == 11, "expand all reveals every desktop category")
	check(guide._content.size.y > guide._scroll.size.y and guide._scroll.horizontal_scroll_mode == ScrollContainer.SCROLL_MODE_DISABLED, "native vertical scrolling, no horizontal overflow mode")
	guide._scroll.scroll_vertical = 100000
	await frames()
	guide._set_all_sections(false)
	await frames(5)
	check(guide._scroll.scroll_vertical <= guide._scroll.get_v_scroll_bar().max_value, "collapse clamps old long-page scroll range")
	guide._select_section(0)
	Input.action_press("下")
	await frames(4)
	Input.action_release("下")
	check(guide._selected_section == 1, "held keyboard/joystick direction selects next header")
	check(guide._sections[0].header.get_theme_font_size("font_size") == 24, "section title uses house pixel-font size")
	guide.queue_free()
	await frames()
	var mobile: Control = MobileGuide.new()
	add_child(mobile)
	await frames(5)
	check(mobile._sections.size() == 12, "mobile includes dedicated touch category")
	check(mobile._localize_inline("按[S]见切，[Shift]举武器，[D]互动") == "按[推击]见切，[举枪]举武器，[功能]互动", "mobile inline key names match actual virtual buttons")
	var row: Control = mobile._build_keycap_row("A / D", "调整落点")
	mobile.add_child(row)
	check(row.get_child_count() == 3, "mobile throw distance has separate reload/function keycaps")
	mobile._set_all_sections(true)
	await frames(5)
	check(mobile._content.get_combined_minimum_size().x <= mobile._scroll.size.x, "expanded mobile layout fits horizontal viewport")
	mobile.queue_free()
	Global.stop_lobby_music()
	for child: Node in get_children(): child.queue_free()
	await frames()
	await get_tree().create_timer(1.0).timeout
	print("PROP_GUIDE_COMPLETE checks=%d failures=%d" % [checks, failures])
	get_tree().quit(0 if failures == 0 else 1)
