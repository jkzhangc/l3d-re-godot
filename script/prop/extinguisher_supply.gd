extends Node

## 地图专用灭火补给兜底。只在单机/Host创建地面拾取，Client走既有拾取快照。
## 仅在仍有未熄灭火焰时生效；无库存必补，击杀概率作为额外低库存补给。
const HIT := preload("res://script/hit_resolver.gd")
const LOOT := preload("res://script/director/loot_dropper.gd")
const MAP := preload("res://script/map/map_locator.gd")

@export var enabled: bool = true
@export var supply_item: ItemData = preload("res://object/item_nitrogen.tres")
@export_range(1, 10, 1) var emergency_count: int = 3
@export_range(0.1, 30.0, 0.1) var check_interval: float = 2.0
@export_range(0.0, 1.0, 0.01) var kill_drop_chance: float = 0.35
@export_range(1, 20, 1) var low_stock_threshold: int = 3

var _timer: float = 0.0
var _pending: Array[WeakRef] = []


func _ready() -> void:
	if not HIT.is_damage_authority():
		return
	get_tree().node_added.connect(_on_node_added)
	for enemy: Node in get_tree().get_nodes_in_group(&"enemy"):
		_bind_enemy(enemy)


func _process(delta: float) -> void:
	if not enabled or not HIT.is_damage_authority():
		return
	_timer -= delta
	if _timer <= 0.0:
		_timer = maxf(0.1, check_interval)
		ensure_supply()


func _on_node_added(node: Node) -> void:
	# node_added早于_ready的组注册；物理回调中也不做掉落入树。
	_bind_enemy.call_deferred(node)


func _bind_enemy(node: Node) -> void:
	if not is_instance_valid(node) or not node.is_inside_tree():
		return
	var map: Node = MAP.get_map_root(get_tree())
	if map == null or not map.is_ancestor_of(node) or not node.has_signal("died"):
		return
	if not node.is_connected("died", _on_enemy_died):
		node.connect("died", _on_enemy_died)


func has_active_fire() -> bool:
	var map: Node = MAP.get_map_root(get_tree())
	for prop: Node in get_tree().get_nodes_in_group(&"interactive_prop"):
		if map != null and map.is_ancestor_of(prop) and not prop.is_queued_for_deletion() \
				and prop.get("contact_fire_enabled") == true and prop.get("consumed") != true:
			return true
	return false


func available_stock() -> int:
	if supply_item == null:
		return 0
	var count: int = 0
	var map: Node = MAP.get_map_root(get_tree())
	for pickup: Node in get_tree().get_nodes_in_group(&"healing_pickup"):
		if pickup.is_queued_for_deletion() or map == null or not map.is_ancestor_of(pickup):
			continue
		var item: ItemData = pickup.get("item") as ItemData
		if item != null and item.item_id == supply_item.item_id:
			count += 1
	for index: int in range(Players.seat_count()):
		var seat: PlayerState = Players.get_seat(index)
		if seat != null and seat.is_alive() and seat.throwable != null \
				and seat.throwable.item_id == supply_item.item_id:
			count += maxi(0, seat.throwable_count)
	# 同一物理帧多只敌人死亡时，deferred入树之前也占库存，不能连补几十瓶。
	var waiting: Array[WeakRef] = []
	for ref: WeakRef in _pending:
		var pickup: Node = ref.get_ref() as Node
		if is_instance_valid(pickup) and not pickup.is_queued_for_deletion() and not pickup.is_inside_tree():
			waiting.append(ref)
			count += 1
	_pending = waiting
	return count


func ensure_supply() -> int:
	if not enabled or not HIT.is_damage_authority() or supply_item == null or not has_active_fire():
		return 0
	if available_stock() > 0:
		return 0
	return _spawn_supply(emergency_count)


func _on_enemy_died(_enemy: Node) -> void:
	if not enabled or not HIT.is_damage_authority() or supply_item == null or not has_active_fire():
		return
	var stock: int = available_stock()
	if stock == 0:
		_spawn_supply(emergency_count)
	elif stock < low_stock_threshold and randf() < kill_drop_chance:
		_spawn_supply(1)


func _spawn_supply(count: int) -> int:
	var anchor: Node2D = Players.get_local_entity()
	if not is_instance_valid(anchor) or anchor.get("_is_dying") == true:
		anchor = null
		for candidate: Node2D in Players.all_entities(true):
			anchor = candidate
			break
	if anchor == null:
		return 0
	var spawned: int = 0
	for i: int in range(maxi(0, count)):
		var pos: Vector2 = anchor.global_position + Vector2.from_angle(TAU * float(i) / float(maxi(1, count))) * 64.0
		# 关卡必需物不受地面杂物上限淘汰，仍由既有安全落点与网络拾取管理。
		var pickup: Node2D = LOOT.spawn_resource(supply_item, pos, anchor, true)
		if pickup != null:
			_pending.append(weakref(pickup))
			spawned += 1
	return spawned
