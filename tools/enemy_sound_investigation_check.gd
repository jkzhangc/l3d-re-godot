extends Node2D

## 固定声源调查回归；由父任务串行运行，不写存档/config。
const ENEMY := preload("res://object/enemy.tscn")
const CHASE := preload("res://script/enemy/EnemyChaseState.gd")

class PlayerProbe extends CharacterBody2D:
	var current_hp: float = 100.0
	func get_weapon_data() -> Resource:
		return null

var _checks: int = 0
var _failed: int = 0
var _enemy: CharacterBody2D
var _idle: Node
var _sm: Node
var _ground: TileMapLayer
var _wall: TileMapLayer


func _ready() -> void:
	Director.set("auto_spawn_enabled", false)
	await get_tree().physics_frame
	_build_map()
	_enemy = ENEMY.instantiate() as CharacterBody2D
	_enemy.position = Vector2(80.0, 80.0)
	add_child(_enemy)
	_enemy.set_process(false)
	_sm = _enemy.get_node("StateMachine")
	_sm.set_process(false)
	_sm.set_physics_process(false)
	_idle = _sm.get_node("Idle")
	CHASE.notify_map_changed()
	CHASE.prebuild()
	for _frame: int in range(100):
		await get_tree().physics_frame
		CHASE.tick_build()
		if not CHASE._grid_building:
			break
	_check(CHASE._astar_grid != null and not CHASE._grid_building, "共享寻路网格就绪")
	_gates()
	_path_and_memory()
	await _vision_priority()
	_enemy.queue_free()
	await get_tree().process_frame
	# Discover音效在物理线程异步启动，等尾音和自动播放器释放再退出。
	await get_tree().create_timer(1.5).timeout
	CHASE.notify_map_changed()
	print("ENEMY_SOUND_INVESTIGATION_RESULT checks=%d failed=%d" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)


func _check(ok: bool, text: String) -> void:
	_checks += 1
	if ok:
		print("PASS " + text)
	else:
		_failed += 1
		push_error(text)


func _build_map() -> void:
	var image: Image = Image.create(32, 32, false, Image.FORMAT_RGBA8)
	image.fill(Color.WHITE)
	var atlas := TileSetAtlasSource.new()
	atlas.texture = ImageTexture.create_from_image(image)
	atlas.texture_region_size = Vector2i(32, 32)
	atlas.create_tile(Vector2i.ZERO)
	var tiles := TileSet.new()
	tiles.tile_size = Vector2i(32, 32)
	tiles.add_source(atlas, 0)
	_ground = TileMapLayer.new()
	_ground.name = "GroundLayer"
	_ground.tile_set = tiles
	add_child(_ground)
	_ground.add_to_group("tilemap")
	_wall = TileMapLayer.new()
	_wall.name = "WallLayer"
	_wall.tile_set = tiles
	add_child(_wall)
	for x: int in range(12):
		for y: int in range(11):
			_ground.set_cell(Vector2i(x, y), 0, Vector2i.ZERO)
	for y: int in range(7):
		_wall.set_cell(Vector2i(5, y), 0, Vector2i.ZERO)
	var body := StaticBody2D.new()
	body.position = Vector2(176.0, 112.0)
	body.collision_layer = 1
	var collision := CollisionShape2D.new()
	var rectangle := RectangleShape2D.new()
	rectangle.size = Vector2(32.0, 224.0)
	collision.shape = rectangle
	body.add_child(collision)
	add_child(body)


func _gates() -> void:
	var point := Vector2(272.0, 80.0)
	_check(_enemy.investigate_sound(point), "普通 Idle 接受固定坐标")
	_check(_enemy.get("_player_ref") == null and not _enemy.get("_player_in_sight"), "声源不写玩家引用或发现标志")
	_check(_sm.current_state == _idle and not _enemy.get("_rage"), "声源不切 Discover 或狂暴")
	_enemy.set("network_presentation_only", true)
	_check(not _enemy.investigate_sound(point), "Client 镜像拒绝")
	_enemy.set("network_presentation_only", false)
	_enemy.add_to_group("special_enemies")
	_check(not _enemy.investigate_sound(point), "特感拒绝")
	_enemy.remove_from_group("special_enemies")
	_enemy.add_to_group("tank_enemies")
	_check(not _enemy.investigate_sound(point), "Tank 拒绝")
	_enemy.remove_from_group("tank_enemies")
	_enemy.set("_forced_target_locked", true)
	_check(not _enemy.investigate_sound(point), "强制目标锁拒绝")
	_enemy.set("_forced_target_locked", false)
	_enemy.set("_exhausted", true)
	_check(not _enemy.investigate_sound(point), "力竭拒绝")
	_enemy.set("_exhausted", false)
	for state_name: String in ["Knockback", "Hitstun", "Death", "HeadshotDeath", "Exhausted", "Chase", "Attack", "Discover"]:
		_sm.current_state = _sm.get_node(state_name)
		_check(not _enemy.investigate_sound(point), state_name + " 状态不被声音打断")
	_sm.current_state = _idle
	_enemy.set("_is_dead", true)
	_check(not _enemy.investigate_sound(point), "死亡拒绝")
	_enemy.set("_is_dead", false)
	_enemy.set("current_hp", 0.0)
	_check(not _enemy.investigate_sound(point), "零血量但未结算死亡也拒绝")
	_enemy.set("current_hp", 100.0)
	_check(not _enemy.investigate_sound(point, 0.0) and not _enemy.investigate_sound(Vector2(INF, 0.0)), "非法时间或坐标拒绝")
	var target := PlayerProbe.new()
	add_child(target)
	_enemy.set("_player_ref", target)
	_check(not _enemy.investigate_sound(point), "已有有效玩家目标拒绝")
	_enemy.set("_player_ref", null)
	target.free()
	get_tree().paused = true
	_check(not _enemy.investigate_sound(point), "树暂停不刷新调查")
	get_tree().paused = false
	Global.freeze_enemies()
	_check(not _enemy.investigate_sound(point), "剧情冻结不刷新调查")
	Global.unfreeze_enemies()


func _path_and_memory() -> void:
	var point := Vector2(272.0, 80.0)
	_enemy.investigate_sound(point)
	_idle.physics_update(1.0 / 60.0)
	var chase: Node = _sm.get_node("Chase")
	var path: Array = chase.get("_path")
	_check(path.size() >= 3, "声源隔墙时生成绕行航点")
	var detour: bool = false
	for waypoint: Vector2 in path:
		if waypoint.y >= 240.0:
			detour = true
	_check(detour, "绕行路径经过墙底开口")
	var crossed_wall: bool = false
	for frame: int in range(1500):
		if frame % 60 == 0:
			_enemy.investigate_sound(point)
		_idle.physics_update(1.0 / 60.0)
		var p: Vector2 = _enemy.global_position
		if p.x > 150.0 and p.x < 202.0 and p.y < 237.0:
			crossed_wall = true
		if bool(_idle.get("_sound_arrived")):
			break
	_check(not crossed_wall, "实际碰撞移动不穿墙")
	_check(bool(_idle.get("_sound_arrived")), "持续警报刷新记忆后能够绕墙到达")
	_check(_enemy.get("_player_ref") == null and not _enemy.get("_player_in_sight") and _sm.current_state == _idle, "调查全程不直接发现玩家")
	var arrived_at: Vector2 = _enemy.global_position
	_enemy.investigate_sound(point, 0.25)
	_idle.physics_update(0.1)
	_check(_enemy.global_position.is_equal_approx(arrived_at) and _enemy.velocity == Vector2.ZERO, "到点后保持停留")
	_idle.physics_update(0.2)
	_check(is_zero_approx(float(_idle.get("_sound_memory_left"))) and not bool(_idle.get("_walking")), "超时清记忆并恢复 Idle 停顿")
	_enemy.investigate_sound(point)
	_idle.exit()
	_check(is_zero_approx(float(_idle.get("_sound_memory_left"))) and (chase.get("_path") as Array).is_empty(), "被其他状态打断时清记忆和路径")
	# 封死整列，确保没有路径时不使用 Chase 的直冲降级。
	for y: int in range(7, 11):
		_wall.set_cell(Vector2i(5, y), 0, Vector2i.ZERO)
		CHASE._astar_grid.set_point_solid(Vector2i(5, y), true)
		CHASE._tile_walk_cache[Vector2i(5, y)] = false
	_enemy.global_position = Vector2(80.0, 80.0)
	_enemy.investigate_sound(point, 10.0)
	for _frame: int in range(240):
		_idle.physics_update(1.0 / 60.0)
	_check(_enemy.global_position.is_equal_approx(Vector2(80.0, 80.0)), "无路径多次重试仍只等待，不直冲墙壁")


func _vision_priority() -> void:
	_enemy.global_position = Vector2(80.0, 80.0)
	_enemy.update_facing_from_direction(Vector2.RIGHT)
	_enemy.investigate_sound(Vector2(80.0, 272.0))
	var player := PlayerProbe.new()
	player.position = Vector2(128.0, 80.0)
	player.collision_layer = 4
	var shape := CollisionShape2D.new()
	var rectangle := RectangleShape2D.new()
	rectangle.size = Vector2(16.0, 16.0)
	shape.shape = rectangle
	player.add_child(shape)
	add_child(player)
	await get_tree().physics_frame
	await get_tree().physics_frame
	_idle.physics_update(1.0 / 60.0)
	_check(_enemy.get("_player_ref") == player and _sm.current_state.name == "Discover", "真实视野优先于声源调查并沿原流程发现")
	_check(is_zero_approx(float(_idle.get("_sound_memory_left"))), "正常发现后立即清调查记忆")
	player.free()
