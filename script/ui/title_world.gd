extends Node2D
## ── 架构定位 ──
## 标题专用的固定取景图。仅复制镜头附近的图块，地图和机关始终不入树。
const SHEET := preload("res://script/vx_walk_sheet.gd")
const SKINS := [preload("res://art/Characters/[2K-VX]-男性ゾンビ1.png"),
	preload("res://art/Characters/[2K-VX]-女性ゾンビ.png"),
	preload("res://art/Characters/[2K-VX]-学生ゾンビ1.png")]
const STEP := [1, 0, 1, 2]
const DIRS := [Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP]
var location := ""
var walkers: Array[Sprite2D] = []
var _floor := {}
var _occupied := {}
var _center := Vector2.ZERO
var _rng := RandomNumberGenerator.new()

func _ready() -> void:
	get_viewport().size_changed.connect(_frame)
	_frame()

func pick_view() -> void:
	var candidates: Array = []
	for path in CampaignData.campaign_resource_paths():
		var campaign := load(path) as CampaignData
		if campaign:
			for view in campaign.title_views:
				if view.x >= 0 and view.x < campaign.level_scenes.size():
					candidates.append([campaign, view])
	while not candidates.is_empty():
		var choice: Array = candidates.pop_at(_rng.randi_range(0, candidates.size() - 1))
		if show_view(choice[0], choice[1]):
			return

func show_view(campaign: CampaignData, view: Vector3i) -> bool:
	var path := campaign.level_scenes[view.x]
	if not ResourceLoader.exists(path, "PackedScene"):
		return false
	var scene := load(path) as PackedScene
	if scene == null:
		return false
	var map := scene.instantiate()
	var ground := map.get_node_or_null("GroundLayer") as TileMapLayer
	if ground == null:
		map.free()
		return false
	var center := Vector2(view.y, view.z)
	var origin := ground.local_to_map(center - ground.position)
	var tiles := Rect2i(origin - Vector2i(16, 10), Vector2i(33, 21))
	var open := {}
	var layers: Array[TileMapLayer] = []
	for source in [ground, map.get_node_or_null("DecorLayer"), map.get_node_or_null("UpperLayer")]:
		if not source is TileMapLayer or not source.tile_set:
			continue
		var layer := TileMapLayer.new()
		layer.tile_set = source.tile_set
		layer.position = source.position - ground.position
		layer.collision_enabled = false
		layer.navigation_enabled = false
		layer.z_index = 0 if source == ground else 2
		layers.append(layer)
		for x in range(tiles.position.x, tiles.end.x):
			for y in range(tiles.position.y, tiles.end.y):
				var cell := Vector2i(x, y)
				var c: Vector2i = source.local_to_map(ground.map_to_local(cell) - layer.position)
				var tile: TileData = source.get_cell_tile_data(c)
				if tile == null:
					continue
				layer.set_cell(c, source.get_cell_source_id(c), source.get_cell_atlas_coords(c), source.get_cell_alternative_tile(c))
				if source == ground and (source.tile_set.get_physics_layers_count() == 0 or tile.get_collision_polygons_count(0) == 0):
					open[cell] = ground.map_to_local(cell)
				else:
					open.erase(cell)
	var local_center := center - ground.position
	for cell: Vector2i in open.keys():
		if (open[cell] as Vector2).distance_to(local_center) > 295:
			open.erase(cell)
	var spots: Array = []
	var reserve: Array = []
	for cell: Vector2i in open:
		var d: Vector2i = cell - origin
		if d.x < -2 or d.x > 9 or d.y < -5 or d.y > 6:
			continue
		for dir: Vector2i in DIRS:
			if open.has(cell + dir):
				# 优先安排在海报下方。地面不够时补用上方的可走格。
				if d.y >= -1:
					spots.append(cell)
				else:
					reserve.append(cell)
				break
	map.free()
	while spots.size() < campaign.title_walkers and not reserve.is_empty():
		spots.append(reserve.pop_at(_rng.randi_range(0, reserve.size() - 1)))
	if spots.is_empty():
		for layer in layers:
			layer.free()
		return false
	_center = local_center
	for old in get_children():
		old.free()
	for layer in layers:
		add_child(layer)
	_frame()
	var chapter := path.get_file().get_basename().get_slice("-", 2)
	location = campaign.campaign_name + "   /   " + (chapter if not chapter.is_empty() else CampaignData.level_label_for_scene(path))
	_floor = open
	_occupied.clear()
	walkers.clear()
	y_sort_enabled = true
	for i in mini(spots.size(), campaign.title_walkers):
		var cell: Vector2i = spots.pop_at(_rng.randi_range(0, spots.size() - 1))
		var actor := Sprite2D.new()
		actor.texture = SKINS[_rng.randi_range(0, SKINS.size() - 1)]
		actor.position = open[cell]
		actor.offset.y = -SHEET.frame_height(actor.texture) * 0.5 + 10
		actor.region_enabled = true
		actor.region_rect = SHEET.region_rect(actor.texture, 0, 0, 1)
		actor.z_index = 1
		actor.modulate = Color("c3c9b9")
		add_child(actor)
		walkers.append(actor)
		_occupied[cell] = true
	var starts := _occupied.keys()
	for i in walkers.size():
		_wander(walkers[i], starts[i], -1)
	return true

func _frame() -> void:
	scale = Vector2(2, 2)
	position = (get_viewport_rect().size * 0.5 - _center * scale).round()

func _wander(actor: Sprite2D, from: Vector2i, last: int) -> void:
	var dir := last
	if dir < 0 or _rng.randf() < 0.32:
		dir = _rng.randi_range(0, 3)
	var dest: Vector2i = from + DIRS[dir]
	var tween := actor.create_tween()
	if not _floor.has(dest) or _occupied.has(dest):
		tween.tween_interval(_rng.randf_range(0.3, 1.2))
		tween.tween_callback(_wander.bind(actor, from, -1))
		return
	_occupied[dest] = true
	tween.tween_interval(_rng.randf_range(0.0, 1.0))
	var duration := _rng.randf_range(1.0, 2.0)
	tween.tween_property(actor, "position", _floor[dest], duration)
	tween.parallel().tween_method(_step.bind(actor, dir), 0.0, 4.0, duration)
	tween.tween_callback(_release.bind(from))
	tween.tween_callback(_wander.bind(actor, dest, dir))

func _release(cell: Vector2i) -> void:
	_occupied.erase(cell)

func _step(t: float, actor: Sprite2D, dir: int) -> void:
	actor.region_rect = SHEET.region_rect(actor.texture, 0, dir, STEP[int(t) % 4])
