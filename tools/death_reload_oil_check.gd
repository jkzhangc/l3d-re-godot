extends Node2D

## Isolated production regressions: same-map RPC paths, quiet ready, dropped oil sprites.
const SESSION = preload("res://script/flow/game_session.gd")
const MAP = preload("res://script/map/map_context.gd")
const OIL = preload("res://script/oil_barrel.gd")
const WALK = preload("res://script/vx_walk_sheet.gd")

class NetStub extends RefCounted:
	var is_host: bool = false
	var pending: Dictionary = {2: true}
	func scene_identity_matches(a: String, b: String) -> bool:
		return a == b
	func clear_pending_scene_ready(peer_id: int) -> void:
		pending.erase(peer_id)

class WorldProbe extends "res://script/network_world.gd":
	var accepted: Array[int] = []
	func _ready() -> void:
		set_process(false)
		set_physics_process(false)
	func _exit_tree() -> void:
		pass
	func _accept_ready_peer(peer_id: int, _send_snapshot: bool = true) -> void:
		accepted.append(peer_id)

var _checks: int = 0
var _failures: int = 0

func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
	print("DEATH_OIL_CHECK %s %s" % ["PASS" if ok else "FAIL", label])

func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	Global._run_active = false
	Global._run_recorded = true
	var tree: SceneTree = get_tree()
	var session: Node = SESSION.ensure(tree)
	tree.current_scene = session
	var template := MAP.new()
	template.name = "ReloadProbe"
	template.session_enabled = false
	var ground := Node2D.new()
	ground.name = "GroundLayer"
	template.add_child(ground)
	ground.owner = template
	var packed := PackedScene.new()
	_check(packed.pack(template) == OK, "isolated map packed")
	template.free()
	await session._replace_map("probe", packed)
	var previous: Node = session.active_map
	for round_index: int in range(6):
		# physics_frame can precede process_frame AND deferred deletion in one iteration.
		await tree.physics_frame
		await session._replace_map("probe", packed)
		var map: Node = session.active_map
		_check(map.name == &"ReloadProbe", "reload %d retains authored RPC root name" % round_index)
		_check(map.get_path() == NodePath("/root/GameSession/MapHost/ReloadProbe"), "reload %d has stable absolute path" % round_index)
		_check(session.map_host.get_child_count() == 1 and previous != map, "reload %d removes old map before attaching new one" % round_index)
		previous = map

	var world := WorldProbe.new()
	world.name = "NetworkWorld"
	var net_stub := NetStub.new()
	world.net = net_stub
	world._scene_path = "probe"
	session.active_map.add_child(world)
	net_stub.is_host = true
	world._scene_transitioning = true
	world._on_game_scene_ready_received(2, "probe")
	_check(net_stub.pending.has(2) and world.accepted.is_empty(), "quiet old world preserves next-generation ready")
	world._scene_transitioning = false
	world._on_game_scene_ready_received(2, "other")
	_check(net_stub.pending.has(2) and world.accepted.is_empty(), "different map ready remains buffered")
	world._on_game_scene_ready_received(2, "probe")
	_check(net_stub.pending.is_empty() and world.accepted == [2], "live matching world consumes ready exactly once")
	net_stub.is_host = false
	var texture := GradientTexture2D.new()
	texture.width = 384
	texture.height = 256
	var source: Node2D = load("res://object/oil_barrel.tscn").instantiate()
	source.name = "AuthoredOil"
	source.texture = texture
	source.char_index = 2
	source.sprite_offset = Vector2(3, -10)
	source.sprite_scale = 1.5
	session.active_map.get_node("GroundLayer").add_child(source)
	_check(OIL.shared_appearance.get("texture") == texture, "authored map barrel populates local appearance cache")
	source.free()
	var empty: Node2D = load("res://object/oil_barrel.tscn").instantiate()
	session.active_map.add_child(empty)
	_check(empty.get_node("Sprite2D").texture == null and not empty.get_node("Sprite2D").visible, "negative control: uninitialized runtime barrel is invisible")
	empty.free()
	var packet: Dictionary = {"pickup_id": 99, "pickup_kind": "oil", "scene_path": "GroundLayer/DroppedOil", "position": Vector2(128, 96), "char_idx": 2, "direction": 0, "require_function_key": true}
	for direction: int in range(4):
		packet["direction"] = direction
		world._apply_client_pickup_snapshot([packet])
		var barrel: Node2D = world._pickups[99]
		var sprite: Sprite2D = barrel.get_node("Sprite2D")
		_check(sprite.is_visible_in_tree() and sprite.texture == texture, "drop direction %d shows actual ground sprite" % direction)
		_check(sprite.position == Vector2(3, -10) and sprite.scale == Vector2(1.5, 1.5), "drop direction %d retains appearance offset and scale" % direction)
		_check(sprite.region_rect == WALK.region_rect(texture, 2, direction, 0) and barrel.global_position == Vector2(128, 96), "drop direction %d retains sprite frame and network position" % direction)
	var mirror: Node2D = world._pickups[99]
	world._apply_client_pickup_snapshot([packet])
	_check(world._pickups.size() == 1 and world._pickups[99] == mirror, "reliable refresh reuses exactly one visible drop")
	world._apply_client_pickup_snapshot([])
	_check(world._pickups.is_empty() and not mirror.visible, "repick removes the mirror without leaving a ghost")
	world.queue_free()
	tree.current_scene = self
	SESSION.end_session(tree)
	await tree.process_frame
	await tree.process_frame
	_check(SESSION.find(tree) == null, "fixture session cleaned up")
	_check(_checks == 39, "all 39 behavior checks reached completion")
	print("DEATH_OIL_RESULT checks=%d failures=%d" % [_checks, _failures])
	tree.quit(0 if _failures == 0 else 1)
