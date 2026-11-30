extends RefCounted

## 隔离持久化的真实玩家/敌人夹具。关闭自动 AI/移动，仅手动驱动本轮待测生产方法。
const CHARACTER := preload("res://object/character_nobita.tres")

class World extends "res://script/network_world.gd":
	func _ready() -> void:
		net = get_node("/root/Net")
		_players_parent = get_parent()
		set_process(false)
		set_physics_process(false)
	func _exit_tree() -> void:
		pass

static func player(parent: Node, peer_id: int) -> CharacterBody2D:
	var state := PlayerState.new()
	state.character = CHARACTER
	state.character_path = CHARACTER.resource_path
	state.owner_peer_id = peer_id
	state.current_hp = 10000.0
	var seat: int = Players.add_seat(state)
	var node: CharacterBody2D = load("res://object/player.tscn").instantiate()
	node.configure_network_entity(peer_id, peer_id)
	node.current_character = CHARACTER
	parent.add_child(node)
	Players.register_entity(node, seat)
	node.apply_network_spawn_state(CHARACTER, 10000.0, Vector2(400, 400), 0, true)
	node.current_hp = 10000.0
	state.current_hp = 10000.0
	node.set_process(false)
	node.set_physics_process(false)
	return node

static func enemy(parent: Node, entity_id: int, mirror: bool) -> CharacterBody2D:
	var node: CharacterBody2D = load("res://object/enemy.tscn").instantiate()
	# 首先按镜像装配，以免自动 AI/随机变体/导演接管隔离夹具。
	node.configure_network_entity(entity_id, true)
	parent.add_child(node)
	node.network_presentation_only = mirror
	if not mirror and node.vision_area:
		node.vision_area.monitoring = true
		node.vision_area.set_deferred("monitoring", true)
	node.set_process(false)
	node.set_physics_process(false)
	node.current_hp = 10000.0
	node.max_hp = 10000.0
	node.position = Vector2(400, 400)
	return node

static func prop(parent: Node) -> Node2D:
	var node: Node2D = load("res://object/interactive_prop.tscn").instantiate()
	node.name = "ContactFire"
	node.blocking = false
	node.animated = false
	node.free_after_consume = false
	node.contact_fire_radius = 40.0
	node.contact_fire_damage = 2.0
	node.position = Vector2(400, 400)
	parent.add_child(node)
	node.set_process(false)
	return node
