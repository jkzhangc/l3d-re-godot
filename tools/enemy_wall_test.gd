extends Node2D
## 复用两张战役地图的实际碰撞层，绕开剧情、随机刷怪和战斗。
const RESOLVER = preload("res://script/director/spawn_spot_resolver.gd")
var failures := 0


func _enemy(at: Vector2) -> CharacterBody2D:
	var body := preload("res://object/enemy.tscn").instantiate() as CharacterBody2D
	body.position = at
	add_child(body)
	body.get_node("StateMachine").set_physics_process(false)
	body.get_node("StateMachine").set_process(false)
	return body


func _layers(scene: Node) -> void:
	for n in scene.get_children():
		if n is TileMapLayer and n.name in ["GroundLayer", "UpperLayer"]:
			for child in n.get_children():
				child.free()
			scene.remove_child(n)
			add_child(n)


func _ready() -> void:
	var street := preload("res://scene/maps/突袭-第一关-街道.tscn").instantiate()
	_layers(street)
	street.free()
	await get_tree().physics_frame
	await get_tree().physics_frame
	var pair := [_enemy(Vector2(1004, 4680)), _enemy(Vector2(1004, 4680))]
	var left := 1004.0
	for i in 12:
		await get_tree().physics_frame
		for body in pair:
			body.move_with_corner_assist()
			left = minf(left, body.position.x)
	print("STREET leftmost body edge=", left - 10, " wall=992")
	if left < 1001.99:
		failures += 1
	for n in get_children():
		n.free()
	var station := preload("res://scene/maps/突袭-第四关-列车台（最终场景）.tscn").instantiate()
	_layers(station)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var enemies: Array[CharacterBody2D] = []
	for point in station.get_node("列车门/HoldoutMachine").get_children():
		if point.name not in ["HoldoutSpawnPoint2", "HoldoutSpawnPoint4"]:
			continue
		var start: Vector2 = point.position + point.get_parent().position + point.get_parent().get_parent().position
		var cfg := {"mode": point.entry_mode, "to": start + point.entry_target_offset}
		for i in 2:
			var landing: Variant = Director._resolve_entry_landing(cfg, self)
			if not landing is Vector2:
				failures += 1
				continue
			var body := _enemy(start)
			Director._play_entry_performance(body, cfg, landing)
			enemies.append(body)
	station.free()
	var peak := 0.0
	var checks := 0
	for i in 100:
		await get_tree().physics_frame
		for body in enemies:
			if body.has_node("EntryPerformance"):
				continue
			var old := body.position
			body.move_with_corner_assist()
			peak = maxf(peak, body.position.distance_to(old))
			checks += 1
			if not RESOLVER.is_static_geometry_free(body, body.position):
				failures += 1
	if peak > 0.1 or checks < 100 or enemies.size() != 4:
		failures += 1
	if enemies.size() == 4:
		for i in [0, 2]:
			if enemies[i].position.distance_to(enemies[i+1].position) < 28.0:
				failures += 1
	print("STATION peak=", peak, " checks=", checks, " failures=", failures)
	get_tree().quit(int(failures > 0))
