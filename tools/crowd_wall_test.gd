extends Node2D
## 用真实追击移动和软分离压墙，不触发攻击、死亡或导演补怪。
var player = preload("res://object/player.tscn").instantiate()
var crowd: Array[CharacterBody2D] = []
var frames := 0
var failures := 0


func _ready() -> void:
	# 图块右缘 2px 薄墙，墙两侧都有地板。上方用物体层静态墙。
	var tiles := TileSet.new()
	tiles.tile_size = Vector2i(32, 32)
	tiles.add_physics_layer()
	var atlas := TileSetAtlasSource.new()
	atlas.texture = ImageTexture.create_from_image(Image.create(64, 32, false, Image.FORMAT_RGBA8))
	atlas.texture_region_size = tiles.tile_size
	tiles.add_source(atlas, 0)
	atlas.create_tile(Vector2i.ZERO)
	atlas.create_tile(Vector2i.RIGHT)
	var data := atlas.get_tile_data(Vector2i.RIGHT, 0)
	data.add_collision_polygon(0)
	data.set_collision_polygon_points(0, 0, PackedVector2Array([Vector2(14,-16), Vector2(16,-16), Vector2(16,16), Vector2(14,16)]))
	var layer := TileMapLayer.new()
	layer.tile_set = tiles
	add_child(layer)
	for x in range(-4, 12):
		for y in range(-4, 12):
			layer.set_cell(Vector2i(x,y), 0, Vector2i.RIGHT if x == -1 else Vector2i.ZERO)
	var wall := StaticBody2D.new()
	wall.collision_layer = 2
	var shape := CollisionShape2D.new()
	shape.shape = RectangleShape2D.new()
	shape.shape.size = Vector2(800, 2)
	wall.position = Vector2(100, -1)
	wall.add_child(shape)
	add_child(wall)
	player.current_character = preload("res://object/character_nobita.tres")
	player.position = Vector2(14, 12)
	add_child(player)
	player.get_node("StateMachine").process_mode = Node.PROCESS_MODE_DISABLED
	for i in 100:
		var enemy := preload("res://object/enemy.tscn").instantiate() as CharacterBody2D
		enemy.position = Vector2(30 + (i % 10) * 15, 17 + floori(i / 10.0) * 16)
		add_child(enemy)
		enemy.get_node("StateMachine").process_mode = Node.PROCESS_MODE_DISABLED
		enemy.set_process(false)
		enemy.set_physics_process(false)
		enemy._player_ref = player
		crowd.append(enemy)


func _physics_process(delta: float) -> void:
	frames += 1
	if frames == 1:
		return
	if frames == 2:
		player.apply_world_correction(Vector2(-32, 0))
		_check(player.position.x >= 12 and player.position.x < 14, "薄图块扫掠")
		player.apply_world_correction(Vector2(0, -40))
		_check(player.position.y >= 10 and player.position.y < 12, "物体层扫掠")
		player.apply_world_correction(Vector2(0, 8))
		_check(player.position.y > 17, "允许离墙")
	for enemy in crowd:
		enemy.get_node("StateMachine/Chase")._move_direct(enemy, player.position - enemy.position, 130.0, delta)
	player.velocity = Vector2.ZERO if frames < 122 else Vector2(-100, -100)
	player.move_with_corner_assist()
	_check(player.position.x >= 11.999 and player.position.y >= 9.999, "墙角越界")
	_check(player.position.length() < 45, "异常脱困")
	if frames == 241:
		var corner_end: Vector2 = player.position
		player.debug_hard_teleport(Vector2(16, 300))
		player.apply_world_correction(Vector2(-3, 0))
		player.position.x = 6  # 模拟外部机关挤入薄墙
		player._rescue_if_stuck(0.6)
		player._rescue_if_stuck(0.6)
		_check(player.position == Vector2(16, 300), "同侧自救")
		player.debug_hard_teleport(Vector2(380, 360))
		player.apply_world_correction(Vector2(12, 0))
		_check(player.position.x < 384, "空地图边缘")
		player.debug_hard_teleport(Vector2(14, 300))
		player.network_controlled = true
		player.set_network_local_prediction(true)
		player.set_network_downed(true)
		player.velocity = Vector2.ZERO
		player.apply_network_authority_target(Vector2(-18, 300), 0)
		player._process(0.2)
		_check(player.position.x >= 12 and player.position.x < 14, "倒地预测纠偏")
		player.velocity = Vector2(-100, 0)
		player.move_with_corner_assist()
		_check(player.position.x >= 11.999, "倒地贴墙")
		print("CROWD_WALL_TEST enemies=100 ticks=240 failures=", failures, " corner_end=", corner_end)
		get_tree().quit(int(failures > 0))


func _check(ok: bool, label: String) -> void:
	if not ok:
		if failures < 5:
			push_error("%s frame=%s pos=%s" % [label, frames, player.position])
		failures += 1
