extends RefCounted

## `.l3dmap` → 离树 MapContext 构建器
## ── 架构定位 ──
## 系统：创作工坊 / 地图 ｜ 层：装配（RefCounted，无节点宿主）
## 职责：校验文档 → 构建受控 TileSet → 绘制层 / 碰撞附加层 / 角色容器 / 出生与入口，
##       返回**未入树**的 MapContext；失败返回受控错误并释放暂存节点。
## 依赖：map_doc.gd、map_tileset_builder.gd、tile_catalog.gd、map_context.gd、map_key.gd。
## 约束：
##   - 不 add_child 到活动树、不跑作者 `_ready()`、不执行任何作者代码。
##   - 出生/入口/图块/实体统一用 `MapDoc.cell_to_px()` 的格中心规则；超界或落点被挡直接失败。
##   - 入树后再由 `MapContext._ready()` 走会话装配；本类不 attach 会话。
## 调用方：
##   var built: Dictionary = MAP_DOC_BUILDER.build(doc, {"map_key": key})

const CONTEXT = preload("res://script/map/map_context.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const MAP_TILESET = preload("res://script/map/map_tileset_builder.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")
const MAP_KEY = preload("res://script/map/map_key.gd")
const ARRIVAL_SCRIPT = preload("res://script/director/arrival_point.gd")
const MAP_ENTITY_FACTORY = preload("res://script/map/map_entity_factory.gd")

const MAP_NODE_NAME := "WorkshopMap"
const SPAWN_NODE_NAME := "PlayerSpawn"


## 返回 {ok, map: MapContext|null, errors: [{code,path,message}], warnings: [], summary: {}}
static func build(doc: Dictionary, opts: Dictionary = {}) -> Dictionary:
	var expected_mod_id: String = ""
	var expected_map_id: String = ""
	var map_key: String = str(opts.get("map_key", ""))
	if not map_key.is_empty():
		var parsed: Dictionary = MAP_KEY.parse(map_key)
		if not bool(parsed.get("ok", false)):
			return _fail([_error("map_key_invalid", "", str(parsed.get("reason", "")))])
		if str(parsed.get("kind", "")) == "mod":
			expected_mod_id = str(parsed["mod_id"])
			expected_map_id = str(parsed["map_id"])
	var check: Dictionary = MAP_DOC.validate(doc, {
		"require_catalog": true,
		"expected_mod_id": expected_mod_id,
		"expected_map_id": expected_map_id,
	})
	if not bool(check.get("ok", false)):
		return _fail(check.get("errors", []))

	var w: int = int(check["summary"]["w"])
	var h: int = int(check["summary"]["h"])
	var palette: Array = doc["cell_palette"]

	var resolved_palette: Array = []
	var palette_errors: Array[Dictionary] = []
	for i: int in palette.size():
		var entry: Dictionary = palette[i]
		var resolved: Dictionary = TILE_CATALOG.resolve(str(entry["tile_id"]), int(entry["revision"]))
		if resolved.is_empty():
			palette_errors.append(_error("palette_resolve_failed", "cell_palette[%d]" % i, "无法解析图块引用"))
			continue
		resolved["source_key"] = "%s#%d" % [str(resolved["tileset"]), int(resolved["source_id"])]
		resolved["alternative"] = int(resolved.get("alternative", 0))
		resolved["flip_h"] = bool(entry.get("flip_h", false))
		resolved["flip_v"] = bool(entry.get("flip_v", false))
		resolved["transpose"] = bool(entry.get("transpose", false))
		resolved_palette.append(resolved)
	if not palette_errors.is_empty():
		return _fail(palette_errors)

	var tileset_result: Dictionary = MAP_TILESET.build(palette, MAP_DOC.TILE_SIZE)
	if not bool(tileset_result.get("ok", false)):
		return _fail(tileset_result.get("errors", []))
	var tile_set: TileSet = tileset_result["tileset"]
	var source_map: Dictionary = tileset_result["sources"]
	var alternatives: PackedInt32Array = tileset_result.get("alternatives", PackedInt32Array())

	var map: Node2D = CONTEXT.new()
	map.name = MAP_NODE_NAME
	map.set("map_key", map_key)
	map.set("map_id", str(doc.get("id", "")))
	## 存档槽位显示用（运行时构建图没有源路径，标题只能取文档显示名）。
	map.set_meta("map_label", str(doc.get("name", "")))
	map.set("camera_follow_speed", 6.0)

	var container_cfg: Dictionary = doc.get("actor_container", {})
	var container_name: String = str(container_cfg.get("name", "DecorLayer"))
	var actor_container := Node2D.new()
	actor_container.name = container_name
	actor_container.y_sort_enabled = bool(container_cfg.get("y_sort", true))
	map.add_child(actor_container)
	map.set("actor_container_path", NodePath(container_name))

	var warnings: Array = []
	var layers_by_id: Dictionary = {}
	var layer_nodes: Dictionary = {}
	for i: int in (doc["layers"] as Array).size():
		var layer_cfg: Dictionary = (doc["layers"] as Array)[i]
		var lid: String = str(layer_cfg["lid"])
		var tilemap := TileMapLayer.new()
		tilemap.name = lid
		tilemap.tile_set = tile_set
		_apply_transform(tilemap, layer_cfg)
		tilemap.z_index = int(layer_cfg.get("z_index", 0))
		tilemap.y_sort_enabled = bool(layer_cfg.get("y_sort", false))
		var decoded: Dictionary = MAP_DOC.decode_block(layer_cfg, w * h, palette.size() - 1)
		if not bool(decoded.get("ok", false)):
			map.free()
			return _fail(decoded.get("errors", []))
		var cells: PackedInt32Array = decoded["cells"]
		for index: int in cells.size():
			var palette_index: int = cells[index]
			if palette_index < 0:
				continue
			var resolved: Dictionary = resolved_palette[palette_index]
			var source_id: int = int(source_map.get(str(resolved["source_key"]), -1))
			if source_id < 0:
				map.free()
				return _fail([_error("tileset_source_missing", "layers[%d]" % i, "调色板源未构建")])
			var cell := Vector2i(index % w, index / w)
			var alternative: int = alternatives[palette_index] if palette_index < alternatives.size() else 0
			tilemap.set_cell(cell, source_id, resolved["atlas"], alternative)
		if str(layer_cfg.get("parent", "map")) == "actors":
			actor_container.add_child(tilemap)
		else:
			map.add_child(tilemap)
		layers_by_id[lid] = layer_cfg
		layer_nodes[lid] = tilemap

	_build_additions(map, doc, w, h)

	var spawn_cfg: Dictionary = doc.get("player_spawn", {})
	var spawn_cell := Vector2i(int(spawn_cfg.get("x", 0)), int(spawn_cfg.get("y", 0)))
	var spawn := Marker2D.new()
	spawn.name = SPAWN_NODE_NAME
	spawn.position = MAP_DOC.cell_to_px(spawn_cell.x, spawn_cell.y)
	map.add_child(spawn)
	map.set("player_spawn_path", NodePath(SPAWN_NODE_NAME))
	if _cell_blocked(tile_set, layer_nodes, layers_by_id, spawn_cell):
		map.free()
		return _fail([_error("spawn_blocked", "player_spawn", "出生格被碰撞图块占用")])

	for index: int in (doc.get("arrival_points", []) as Array).size():
		var arrival_cfg: Dictionary = (doc.get("arrival_points", []) as Array)[index]
		var point: Node2D = ARRIVAL_SCRIPT.new()
		point.name = "Arrival_" + str(arrival_cfg["arrival_id"])
		point.set("point_id", str(arrival_cfg["arrival_id"]))
		point.position = MAP_DOC.cell_to_px(int(arrival_cfg["x"]), int(arrival_cfg["y"]))
		map.add_child(point)

	var bound_paths: Array[NodePath] = []
	var camera_cfg: Variant = doc.get("camera", null)
	if camera_cfg is Dictionary:
		var camera: Dictionary = camera_cfg
		if camera.get("zoom", null) != null:
			var zoom: Array = camera["zoom"]
			map.set("camera_zoom", Vector2(float(zoom[0]), float(zoom[1])))
		if camera.has("bounds_margin"):
			map.set("camera_bounds_margin", float(camera["bounds_margin"]))
		for lid_value: Variant in camera.get("bound_layers", []):
			var lid: String = str(lid_value)
			var node: Node = layer_nodes.get(lid, null) as Node
			if node == null:
				continue
			bound_paths.append(NodePath(_relative_path(node, map)))
	map.set("camera_boundary_paths", bound_paths)

	if not (doc.get("entities", []) as Array).is_empty():
		var entity_errors: Array = []
		var entities: Array = doc.get("entities", [])
		for index: int in entities.size():
			var entity: Dictionary = entities[index]
			var created: Dictionary = MAP_ENTITY_FACTORY.create(entity)
			if not bool(created.get("ok", false)):
				for item: Variant in created.get("errors", []):
					var err: Dictionary = (item as Dictionary).duplicate()
					err["path"] = "entities[%d]" % index if str(err.get("path", "")).is_empty() else "entities[%d].%s" % [index, str(err.get("path", ""))]
					entity_errors.append(err)
				continue
			var entity_node: Node2D = created["node"]
			if str(entity.get("parent", "map")) == "actors":
				actor_container.add_child(entity_node)
			else:
				map.add_child(entity_node)
		if not entity_errors.is_empty():
			map.free()
			return _fail(entity_errors)

	return {
		"ok": true,
		"map": map,
		"errors": [],
		"warnings": warnings,
		"summary": check.get("summary", {}),
	}


static func _apply_transform(node: Node2D, layer_cfg: Dictionary) -> void:
	var transform_cfg: Variant = layer_cfg.get("transform", null)
	if not (transform_cfg is Dictionary):
		return
	var t: Dictionary = transform_cfg
	var position: Array = t.get("position", [0, 0])
	node.position = Vector2(float(position[0]), float(position[1]))
	node.rotation = float(t.get("rotation", 0.0))
	var scale_value: Array = t.get("scale", [1, 1])
	node.scale = Vector2(float(scale_value[0]), float(scale_value[1]))


static func _build_additions(map: Node2D, doc: Dictionary, w: int, h: int) -> void:
	var additions_cfg: Variant = doc.get("collision_additions", null)
	if not (additions_cfg is Dictionary):
		return
	var additions: Dictionary = additions_cfg
	if additions.is_empty():
		return
	var built: Dictionary = MAP_TILESET.build_additions(MAP_DOC.TILE_SIZE)
	if not bool(built.get("ok", false)):
		return
	var tile_set: TileSet = built["tileset"]
	var sources: Dictionary = built["sources"]
	var holder := Node2D.new()
	holder.name = "CollisionAdditions"
	holder.z_index = 0
	map.add_child(holder)
	for key: String in MAP_DOC.ADDITION_KEYS:
		if not additions.has(key):
			continue
		var block: Dictionary = additions[key]
		var decoded: Dictionary = MAP_DOC.decode_block(block, w * h, 1)
		if not bool(decoded.get("ok", false)):
			continue
		var tilemap := TileMapLayer.new()
		tilemap.name = key
		tilemap.tile_set = tile_set
		var source_key: String = "actor"
		if key == "projectile_block":
			source_key = "projectile"
		elif key == "light_occlusion":
			source_key = "light"
		var source_id: int = int(sources.get(source_key, -1))
		if source_id < 0:
			continue
		var cells: PackedInt32Array = decoded["cells"]
		for index: int in cells.size():
			if cells[index] == 0:
				continue
			tilemap.set_cell(Vector2i(index % w, index / w), source_id, Vector2i.ZERO)
		holder.add_child(tilemap)


## 出生格挡判定：只看地面/装饰层，`upper`（树冠、屋檐等）不算挡住落点。
static func _cell_blocked(tile_set: TileSet, layer_nodes: Dictionary, layers_by_id: Dictionary, cell: Vector2i) -> bool:
	if tile_set == null:
		return false
	for lid_value: Variant in layer_nodes.keys():
		var lid: String = str(lid_value)
		var cfg: Dictionary = layers_by_id.get(lid, {})
		if str(cfg.get("role", "")) == "upper":
			continue
		var layer: TileMapLayer = layer_nodes[lid_value] as TileMapLayer
		if layer == null:
			continue
		var source_id: int = layer.get_cell_source_id(cell)
		if source_id < 0:
			continue
		var atlas_coords: Vector2i = layer.get_cell_atlas_coords(cell)
		var source: TileSetAtlasSource = tile_set.get_source(source_id) as TileSetAtlasSource
		if source == null:
			continue
		var data: TileData = source.get_tile_data(atlas_coords, 0)
		if data == null:
			continue
		for physics_layer: int in tile_set.get_physics_layers_count():
			if data.get_collision_polygons_count(physics_layer) > 0:
				return true
	return false


static func _relative_path(node: Node, root: Node) -> String:
	var parts: Array[String] = []
	var current: Node = node
	while current != null and current != root:
		parts.push_front(str(current.name))
		current = current.get_parent()
	return "/".join(parts)


static func _fail(errors: Array) -> Dictionary:
	return {"ok": false, "map": null, "errors": errors, "warnings": [], "summary": {}}


static func _error(code: String, path: String, message: String) -> Dictionary:
	return {"code": code, "path": path, "message": message}
