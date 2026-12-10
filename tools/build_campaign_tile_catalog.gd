extends SceneTree

## 全战役语义图块目录构建器（M0）
## 只读战役场景与 TileSet 源资源，只写 object/creator/ 下的目录产物；
## 不改原地图、原 TileSet、UID 或任何玩家配置。
##
## 运行：
##   Godot --headless --path <项目> --script res://tools/build_campaign_tile_catalog.gd
##   Godot --headless --path <项目> --script res://tools/build_campaign_tile_catalog.gd -- --verify
##
## 产物：
##   object/creator/campaign_tile_sources.json  战役地图包含/排除清单（首次自动生成，之后作为审核输入）
##   object/creator/campaign_tile_ids.json      持久 tile_id/revision/alias 注册表
##   object/creator/campaign_tile_catalog.json  编辑器/运行时共用只读目录

const CAMPAIGN = preload("res://script/campaign_data.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")

const CATALOG_ID := "base.campaign_tiles"
const CATALOG_VERSION := "1"
const SCHEMA_VERSION := 1
const CREATOR_DIR := "res://object/creator"
const SOURCES_PATH := CREATOR_DIR + "/campaign_tile_sources.json"
const IDS_PATH := CREATOR_DIR + "/campaign_tile_ids.json"
const CATALOG_PATH := CREATOR_DIR + "/campaign_tile_catalog.json"
const MAP_DIR := "res://scene/maps/"
const GENERATOR := "res://tools/build_campaign_tile_catalog.gd"

## 整图预览 / 试验场不进入美术目录；按完整路径排除，不按目录关键字模糊判断。
const EXCLUDE_SCENES: Array[String] = [
	"res://scene/maps/test.tscn",
	"res://scene/maps/测试-敌人试验场.tscn",
	"res://scene/maps_auto/Map0141_CP2-1.tscn",
]
const EXCLUDE_PREFIXES: Array[String] = ["res://scene/maps_auto/"]

## 与现有工程一致的碰撞位：layer 0 挡人，bit 32 挡弹（bullet.tscn mask=56）。
const SOLID_LAYER_BIT := 1
const BULLET_LAYER_BIT := 32

var _texture_digest_cache: Dictionary = {}
var _tileset_cache: Dictionary = {}
var _warnings: Array[String] = []


func _init() -> void:
	_run.call_deferred()


func _run() -> void:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var verify: bool = "--verify" in args
	var ok: bool = _build_and_write(verify)
	if not ok:
		printerr("[catalog] 构建失败，未提交目录")
	quit(0 if ok else 1)


func _build_and_write(verify: bool) -> bool:
	var started: int = Time.get_ticks_msec()
	DirAccess.make_dir_recursive_absolute(CREATOR_DIR)
	var sources: Dictionary = _load_or_build_sources()
	if sources.is_empty():
		return false
	var scan: Dictionary = _scan_all(sources)
	if scan.get("origins", {}).is_empty():
		printerr("[catalog] 未采集到任何图块，拒绝写入空目录")
		return false
	var registry: Dictionary = _load_registry()
	var catalog: Dictionary = _assemble(scan, sources, registry)
	catalog["catalog_hash"] = TILE_CATALOG.compute_hash(catalog)

	var passed: bool = true
	if verify:
		passed = _verify_determinism(sources, str(catalog.get("catalog_hash", "")))
		if not passed:
			printerr("[catalog] 确定性校验失败：连续两次构建立场不一致")

	_write_json(IDS_PATH, registry)
	_write_json(CATALOG_PATH, catalog)
	_print_summary(catalog, scan, Time.get_ticks_msec() - started)
	for w: String in _warnings:
		printerr("[catalog][warn] " + w)
	return passed


# ── 来源清单 ───────────────────────────────────────────────

func _load_or_build_sources() -> Dictionary:
	if FileAccess.file_exists(SOURCES_PATH):
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(SOURCES_PATH))
		if parsed is Dictionary and (parsed as Dictionary).get("include") is Array:
			var doc: Dictionary = parsed
			for entry: Variant in doc.get("include", []):
				var scene: String = str((entry as Dictionary).get("scene", ""))
				if not ResourceLoader.exists(scene):
					_warnings.append("来源清单引用了不存在的场景：" + scene)
			return doc
		_warnings.append("campaign_tile_sources.json 无法解析，按工程规则重建")
	var built: Dictionary = _bootstrap_sources()
	_write_json(SOURCES_PATH, built)
	return built


func _bootstrap_sources() -> Dictionary:
	var include: Array[Dictionary] = []
	var excluded: Array[Dictionary] = []
	var seen: Dictionary = {}
	for campaign_path: String in CAMPAIGN.campaign_resource_paths():
		if not ResourceLoader.exists(campaign_path):
			continue
		var res: Resource = load(campaign_path)
		if not (res is CAMPAIGN):
			continue
		var cd: CampaignData = res as CampaignData
		for raw_scene: Variant in cd.level_scenes:
			var scene: String = str(raw_scene)
			if scene.is_empty() or not ResourceLoader.exists(scene):
				continue
			var reason: String = _scene_exclusion_reason(scene)
			if not reason.is_empty():
				excluded.append({"scene": scene, "reason": reason})
				continue
			if seen.has(scene):
				continue
			seen[scene] = true
			include.append({"scene": scene, "campaign": cd.campaign_id, "origin": "level_scenes"})

	# 战役表之外但按现有战役名前缀归属的地图（例：突袭矿洞/实验室/列车台）。
	var dir: DirAccess = DirAccess.open(MAP_DIR)
	if dir != null:
		dir.list_dir_begin()
		var file_name: String = dir.get_next()
		while not file_name.is_empty():
			if not dir.current_is_dir() and file_name.ends_with(".tscn"):
				var scene_path: String = MAP_DIR + file_name
				var reason2: String = _scene_exclusion_reason(scene_path)
				if not reason2.is_empty():
					if not seen.has(scene_path):
						excluded.append({"scene": scene_path, "reason": reason2})
				elif not seen.has(scene_path):
					var campaign_id: String = CAMPAIGN.campaign_id_for_scene(scene_path)
					if campaign_id.is_empty():
						excluded.append({"scene": scene_path, "reason": "不属于任何已登记战役"})
					else:
						seen[scene_path] = true
						include.append({"scene": scene_path, "campaign": campaign_id, "origin": "campaign_prefix"})
			file_name = dir.get_next()
		dir.list_dir_end()

	include.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["scene"]) < str(b["scene"]))
	excluded.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["scene"]) < str(b["scene"]))
	return {
		"schema_version": SCHEMA_VERSION,
		"note": "战役地图采集清单。首次由工具生成，之后由开发者审核维护；exclude 只作说明，不参与采集。",
		"generator": GENERATOR,
		"include": include,
		"exclude": excluded,
	}


func _scene_exclusion_reason(scene_path: String) -> String:
	if scene_path in EXCLUDE_SCENES:
		return "测试/试验场景"
	for prefix: String in EXCLUDE_PREFIXES:
		if scene_path.begins_with(prefix):
			return "整图预览或自动生成预览"
	return ""


# ── 采集 ───────────────────────────────────────────────────

func _scan_all(sources: Dictionary) -> Dictionary:
	var maps: Array[Dictionary] = []
	var tileset_paths: Dictionary = {}
	var origins: Dictionary = {}
	var errors: Array[Dictionary] = []

	for entry: Variant in sources.get("include", []):
		var item: Dictionary = entry
		var scene_path: String = str(item.get("scene", ""))
		var campaign_id: String = str(item.get("campaign", ""))
		var map_doc: Dictionary = _scan_map(scene_path, campaign_id)
		if not (map_doc.get("error", "") as String).is_empty():
			errors.append({"scene": scene_path, "error": map_doc["error"]})
			continue
		maps.append(map_doc)
		for ts_path: Variant in map_doc.get("tilesets", []):
			tileset_paths[str(ts_path)] = true
		print("[catalog] map %d/%d %s layers=%d" % [maps.size(), (sources.get("include", []) as Array).size(), scene_path.get_file(), (map_doc.get("layers", []) as Array).size()])

	var unsupported: Array[Dictionary] = []
	var sorted_tilesets: Array = tileset_paths.keys()
	sorted_tilesets.sort()
	for ts_path: String in sorted_tilesets:
		var ts_doc: Dictionary = _scan_tileset(ts_path)
		print("[catalog] tileset %s raw=%d" % [ts_path.get_file(), int(ts_doc.get("raw_count", 0))])
		if not (ts_doc.get("error", "") as String).is_empty():
			unsupported.append({"tileset": ts_path, "reason": ts_doc["error"]})
			continue
		for reason: Variant in ts_doc.get("unsupported", []):
			unsupported.append(reason)
		var tiles: Dictionary = ts_doc.get("tiles", {})
		for origin_key: Variant in tiles:
			origins[origin_key] = tiles[origin_key]

	# 地图使用情况并回来源。
	for map_doc2: Dictionary in maps:
		for layer_doc: Dictionary in map_doc2.get("layers", []):
			var usage: Dictionary = layer_doc.get("used", {})
			for origin_key2: Variant in usage:
				if not origins.has(origin_key2):
					# 只可能是内嵌 TileSet 或动画帧等未入目录项；记录而不是静默丢弃。
					var missing: Dictionary = origins.get(origin_key2, {})
					if missing.is_empty():
						_warnings.append("地图使用了目录外图块：" + str(origin_key2))
					continue
				var tile: Dictionary = origins[origin_key2]
				var by_map: Dictionary = tile.get("usage", {})
				by_map[map_doc2["scene"]] = int(by_map.get(map_doc2["scene"], 0)) + int(usage[origin_key2])
				tile["usage"] = by_map
				var roles: Array = tile.get("roles", [])
				var role: String = str(layer_doc.get("role", "solid"))
				if role not in roles:
					roles.append(role)
					roles.sort()
					tile["roles"] = roles

	return {
		"maps": maps,
		"origins": origins,
		"unsupported": unsupported,
		"errors": errors,
	}


func _scan_map(scene_path: String, campaign_id: String) -> Dictionary:
	if not ResourceLoader.exists(scene_path):
		return {"error": "场景不存在"}
	var packed: PackedScene = load(scene_path) as PackedScene
	if packed == null:
		return {"error": "场景无法加载"}
	var root: Node = packed.instantiate()
	if root == null:
		return {"error": "场景实例化失败"}
	var out: Dictionary = {
		"scene": scene_path,
		"campaign": campaign_id,
		"layers": [],
		"tilesets": [],
	}
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is TileMapLayer:
			var layer: TileMapLayer = node
			var ts: TileSet = layer.tile_set
			if ts == null:
				_warnings.append("%s 的 %s 没有 TileSet" % [scene_path, layer.name])
			else:
				var ts_path: String = ts.resource_path
				if ts_path.is_empty():
					out["layers"].append({
						"name": str(layer.name),
						"role": _layer_role(str(layer.name)),
						"functional": _is_functional_layer(layer),
						"tileset": "",
						"unsupported": "内嵌 TileSet",
					})
					_warnings.append("%s 的 %s 使用内嵌 TileSet，未纳入目录" % [scene_path, layer.name])
				else:
					var functional: bool = _is_functional_layer(layer)
					if not functional and ts_path not in out["tilesets"]:
						out["tilesets"].append(ts_path)
					var layer_doc: Dictionary = {
						"name": str(layer.name),
						"role": _layer_role(str(layer.name)),
						"functional": functional,
						"tileset": ts_path,
						"z_index": layer.z_index,
						"y_sort_enabled": layer.y_sort_enabled,
						"light_mask": layer.light_mask,
						# 功能标记（禁刷怪等）不是美术画笔，不参与目录与使用统计。
						"used": {} if functional else _collect_layer_usage(layer, ts_path),
					}
					out["layers"].append(layer_doc)
		for child: Node in node.get_children():
			stack.append(child)
	if is_instance_valid(root):
		root.free()
	return out


## 与 EnemyChaseState._layer_role 保持一致：wall 整格阻挡，ground/floor 提供地面。
func _layer_role(layer_name: String) -> String:
	var lower: String = layer_name.to_lower()
	if "wall" in lower:
		return "wall"
	if "ground" in lower or "floor" in lower:
		return "ground"
	if "upper" in lower:
		return "upper"
	if "decor" in lower:
		return "decor"
	return "solid"


func _is_functional_layer(layer: TileMapLayer) -> bool:
	var lower: String = str(layer.name).to_lower()
	if "nospawn" in lower or "no_spawn" in lower:
		return true
	var script: Script = layer.get_script() as Script
	if script != null:
		return "no_spawn_layer" in script.resource_path
	return false


func _collect_layer_usage(layer: TileMapLayer, ts_path: String) -> Dictionary:
	var used: Dictionary = {}
	for cell: Vector2i in layer.get_used_cells():
		var source_id: int = layer.get_cell_source_id(cell)
		if source_id < 0:
			continue
		var atlas_coords: Vector2i = layer.get_cell_atlas_coords(cell)
		var alternative: int = layer.get_cell_alternative_tile(cell)
		var key: String = _origin_key(ts_path, source_id, atlas_coords, alternative)
		used[key] = int(used.get(key, 0)) + 1
	return used


func _origin_key(ts_path: String, source_id: int, atlas: Vector2i, alternative: int) -> String:
	return "%s|%d|%d,%d|%d" % [ts_path, source_id, atlas.x, atlas.y, alternative]


# ── TileSet 采集 ───────────────────────────────────────────

func _scan_tileset(ts_path: String) -> Dictionary:
	if _tileset_cache.has(ts_path):
		return _tileset_cache[ts_path]
	var ts: TileSet = load(ts_path) as TileSet
	if ts == null:
		return {"error": "TileSet 无法加载"}
	var layer_config: Dictionary = _tileset_layer_config(ts)
	var tiles: Dictionary = {}
	var unsupported: Array[Dictionary] = []
	var frame_coords: Dictionary = {}
	var atlas_cache: Array[TileSetAtlasSource] = []
	var source_ids: Array[int] = []
	for i: int in ts.get_source_count():
		source_ids.append(ts.get_source_id(i))
	source_ids.sort()
	for sid: int in source_ids:
		var source: TileSetSource = ts.get_source(sid)
		if source is TileSetAtlasSource:
			var atlas: TileSetAtlasSource = source as TileSetAtlasSource
			atlas_cache.append(atlas)
			for coords: Vector2i in _animation_frame_coords(atlas):
				frame_coords["%d|%d,%d" % [sid, coords.x, coords.y]] = true
		else:
			unsupported.append({
				"tileset": ts_path,
				"source_id": sid,
				"reason": "非 atlas 源（%s）不支持首发目录" % source.get_class(),
			})

	var raw_count: int = 0
	for sid2: int in source_ids:
		var source2: TileSetSource = ts.get_source(sid2)
		if not (source2 is TileSetAtlasSource):
			continue
		var atlas2: TileSetAtlasSource = source2 as TileSetAtlasSource
		if atlas2.texture == null:
			unsupported.append({"tileset": ts_path, "source_id": sid2, "reason": "atlas 缺少纹理"})
			continue
		var texture_doc: Dictionary = _texture_doc(atlas2.texture)
		var region_size: Vector2i = atlas2.texture_region_size
		for tile_index: int in atlas2.get_tiles_count():
			var coords2: Vector2i = atlas2.get_tile_id(tile_index)
			if frame_coords.has("%d|%d,%d" % [sid2, coords2.x, coords2.y]):
				continue
			var alt_ids: Array[int] = [0]
			for ai: int in atlas2.get_alternative_tiles_count(coords2):
				var alt_id: int = atlas2.get_alternative_tile_id(coords2, ai)
				if alt_id != 0 and alt_id not in alt_ids:
					alt_ids.append(alt_id)
			alt_ids.sort()
			for alt: int in alt_ids:
				if not atlas2.has_tile(coords2) and alt == 0:
					continue
				var tile_data: TileData = atlas2.get_tile_data(coords2, alt)
				if tile_data == null:
					unsupported.append({
						"tileset": ts_path,
						"source_id": sid2,
						"atlas": [coords2.x, coords2.y],
						"alternative": alt,
						"reason": "缺少 TileData",
					})
					continue
				raw_count += 1
				var visual_doc: Dictionary = _visual_doc(atlas2, coords2, texture_doc, region_size)
				var semantic_doc: Dictionary = _semantic_doc(layer_config, tile_data, ts)
				# 视觉身份只由实际像素内容与动画决定，不看资源路径：同一张图放在不同路径仍应同组。
				var visual_identity: Dictionary = visual_doc.duplicate(true)
				(visual_identity["texture"] as Dictionary).erase("path")
				var visual_id: String = "v_" + _hash_json(visual_identity).substr(0, 16)
				var semantic_hash: String = _hash_json(semantic_doc)
				var key: String = _origin_key(ts_path, sid2, coords2, alt)
				tiles[key] = {
					"origin_key": key,
					"tileset": ts_path,
					"source_id": sid2,
					"atlas": [coords2.x, coords2.y],
					"alternative": alt,
					"visual_id": visual_id,
					"semantic_hash": semantic_hash,
					"visual": visual_doc,
					"flags": _flags(tile_data, ts, visual_doc),
					"usage": {},
					"roles": [],
				}
	var doc: Dictionary = {
		"tiles": tiles,
		"unsupported": unsupported,
		"raw_count": raw_count,
		"atlas_count": atlas_cache.size(),
		"layer_config": layer_config,
	}
	_tileset_cache[ts_path] = doc
	return doc


## 动画附属帧不作为独立画笔：返回所有 frame>=1 的 atlas 坐标。
func _animation_frame_coords(atlas: TileSetAtlasSource) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var region: Vector2i = atlas.texture_region_size
	var stride: Vector2i = region + atlas.separation
	for i: int in atlas.get_tiles_count():
		var coords: Vector2i = atlas.get_tile_id(i)
		var frames: int = atlas.get_tile_animation_frames_count(coords)
		if frames <= 1:
			continue
		for f: int in range(1, frames):
			var rect: Rect2i = atlas.get_tile_texture_region(coords, f)
			var offset: Vector2i = rect.position - atlas.margins
			var frame_coords := Vector2i(
				int(round(float(offset.x) / float(stride.x))),
				int(round(float(offset.y) / float(stride.y)))
			)
			if frame_coords not in out:
				out.append(frame_coords)
	return out


func _visual_doc(atlas: TileSetAtlasSource, coords: Vector2i, texture_doc: Dictionary, region_size: Vector2i) -> Dictionary:
	var frames: int = atlas.get_tile_animation_frames_count(coords)
	var doc: Dictionary = {
		"texture": texture_doc,
		"region": [coords.x, coords.y],
		"region_size": [region_size.x, region_size.y],
		"margins": [atlas.margins.x, atlas.margins.y],
		"separation": [atlas.separation.x, atlas.separation.y],
		"animation": null,
	}
	if frames > 1:
		var durations: Array[int] = []
		for f: int in frames:
			durations.append(atlas.get_tile_animation_frame_duration(coords, f))
		doc["animation"] = {
			"frames": frames,
			"columns": atlas.get_tile_animation_columns(coords),
			"separation": [atlas.get_tile_animation_separation(coords).x, atlas.get_tile_animation_separation(coords).y],
			"speed": atlas.get_tile_animation_speed(coords),
			"mode": atlas.get_tile_animation_mode(coords),
			"durations": durations,
		}
	return doc


func _tileset_layer_config(ts: TileSet) -> Dictionary:
	var physics: Array = []
	for i: int in ts.get_physics_layers_count():
		physics.append({
			"collision_layer": ts.get_physics_layer_collision_layer(i),
			"collision_mask": ts.get_physics_layer_collision_mask(i),
			"priority": ts.get_physics_layer_collision_priority(i),
			"material": _resource_key(ts.get_physics_layer_physics_material(i)),
		})
	var occlusion: Array = []
	for i2: int in ts.get_occlusion_layers_count():
		occlusion.append({
			"light_mask": ts.get_occlusion_layer_light_mask(i2),
			"sdf": ts.get_occlusion_layer_sdf_collision(i2),
		})
	var navigation: Array = []
	for i3: int in ts.get_navigation_layers_count():
		navigation.append({
			"layers": ts.get_navigation_layer_layers(i3),
		})
	var terrain_sets: Array = []
	for i4: int in ts.get_terrain_sets_count():
		terrain_sets.append({
			"mode": ts.get_terrain_set_mode(i4),
			"terrains": ts.get_terrains_count(i4),
		})
	var custom_data: Array = []
	for i5: int in ts.get_custom_data_layers_count():
		custom_data.append({
			"name": str(ts.get_custom_data_layer_name(i5)),
			"type": ts.get_custom_data_layer_type(i5),
		})
	return {
		"physics": physics,
		"occlusion": occlusion,
		"navigation": navigation,
		"terrain_sets": terrain_sets,
		"custom_data": custom_data,
	}


func _semantic_doc(layer_config: Dictionary, tile_data: TileData, ts: TileSet) -> Dictionary:
	var physics_layers: Array = []
	var used_physics: Array[int] = []
	for layer_index: int in ts.get_physics_layers_count():
		if tile_data.get_collision_polygons_count(layer_index) > 0:
			used_physics.append(layer_index)
	used_physics.sort()
	for layer_index2: int in used_physics:
		var polygons: Array = []
		for p: int in tile_data.get_collision_polygons_count(layer_index2):
			polygons.append({
				"points": _packed_points(tile_data.get_collision_polygon_points(layer_index2, p)),
				"one_way": tile_data.is_collision_polygon_one_way(layer_index2, p),
				"one_way_margin": tile_data.get_collision_polygon_one_way_margin(layer_index2, p),
			})
		physics_layers.append({
			"layer": layer_index2,
			"config": (layer_config.get("physics", []) as Array)[layer_index2] if layer_index2 < (layer_config.get("physics", []) as Array).size() else {},
			"polygons": polygons,
		})

	var occlusion_layers: Array = []
	var used_occlusion: Array[int] = []
	for layer_index3: int in ts.get_occlusion_layers_count():
		if tile_data.get_occluder_polygons_count(layer_index3) > 0:
			used_occlusion.append(layer_index3)
	used_occlusion.sort()
	for layer_index4: int in used_occlusion:
		var polygons2: Array = []
		for p2: int in tile_data.get_occluder_polygons_count(layer_index4):
			var occluder: OccluderPolygon2D = tile_data.get_occluder_polygon(layer_index4, p2)
			polygons2.append({
				"vertices": _packed_points(occluder.polygon) if occluder != null else [],
				"closed": occluder.closed if occluder != null else true,
				"cull": occluder.cull_mode if occluder != null else 0,
			})
		occlusion_layers.append({
			"layer": layer_index4,
			"config": (layer_config.get("occlusion", []) as Array)[layer_index4] if layer_index4 < (layer_config.get("occlusion", []) as Array).size() else {},
			"polygons": polygons2,
		})

	var navigation_layers: Array = []
	for layer_index5: int in ts.get_navigation_layers_count():
		var nav_poly: NavigationPolygon = tile_data.get_navigation_polygon(layer_index5, 0)
		if nav_poly == null or nav_poly.vertices.is_empty():
			continue
		navigation_layers.append({
			"layer": layer_index5,
			"config": (layer_config.get("navigation", []) as Array)[layer_index5] if layer_index5 < (layer_config.get("navigation", []) as Array).size() else {},
			"polygon": _nav_poly_key(nav_poly),
		})

	var custom_values: Dictionary = {}
	var custom_layers: Array = layer_config.get("custom_data", [])
	for entry: Variant in custom_layers:
		var layer_doc: Dictionary = entry
		var data_name: String = str(layer_doc.get("name", ""))
		if data_name.is_empty():
			continue
		custom_values[data_name] = _canon(tile_data.get_custom_data(data_name))

	return {
		"texture_origin": [tile_data.texture_origin.x, tile_data.texture_origin.y],
		"y_sort_origin": tile_data.y_sort_origin,
		"z_index": tile_data.z_index,
		"terrain_set": tile_data.terrain_set,
		"terrain": tile_data.terrain,
		"probability": tile_data.probability,
		"physics": physics_layers,
		"occlusion": occlusion_layers,
		"navigation": navigation_layers,
		"custom_data": custom_values,
		"terrain_schema": layer_config.get("terrain_sets", []),
	}


func _nav_poly_key(poly: NavigationPolygon) -> Dictionary:
	if poly == null:
		return {}
	var vertices: Array = []
	for v: Vector2 in poly.vertices:
		vertices.append([snappedf(v.x, 0.0001), snappedf(v.y, 0.0001)])
	var outlines: Array = []
	for i: int in poly.get_outline_count():
		var points: Array = []
		for p: Vector2 in poly.get_outline(i):
			points.append([snappedf(p.x, 0.0001), snappedf(p.y, 0.0001)])
		outlines.append(points)
	return {"vertices": vertices, "outlines": outlines}


func _flags(tile_data: TileData, ts: TileSet, visual_doc: Dictionary) -> Dictionary:
	var solid: bool = false
	var bullet: bool = false
	for layer_index: int in ts.get_physics_layers_count():
		if tile_data.get_collision_polygons_count(layer_index) <= 0:
			continue
		var bits: int = ts.get_physics_layer_collision_layer(layer_index)
		if bits & SOLID_LAYER_BIT:
			solid = true
		if bits & BULLET_LAYER_BIT:
			bullet = true
	var occlude: bool = false
	for layer_index2: int in ts.get_occlusion_layers_count():
		if tile_data.get_occluder_polygons_count(layer_index2) > 0:
			occlude = true
	var water: bool = false
	var custom_name: String = ""
	for i: int in ts.get_custom_data_layers_count():
		var nm: String = str(ts.get_custom_data_layer_name(i))
		if nm == "is_water":
			custom_name = nm
	if not custom_name.is_empty():
		water = bool(tile_data.get_custom_data(custom_name))
	var animation: Variant = visual_doc.get("animation")
	return {
		"solid": solid,
		"bullet_block": bullet,
		"occlude": occlude,
		"water": water,
		"z_index": tile_data.z_index,
		"y_sort_origin": tile_data.y_sort_origin,
		"animated": animation != null,
	}


# ── 合并与身份 ─────────────────────────────────────────────

func _assemble(scan: Dictionary, sources: Dictionary, registry: Dictionary) -> Dictionary:
	var origins: Dictionary = scan["origins"]
	var groups: Dictionary = {}
	for origin_key: Variant in origins:
		var tile: Dictionary = origins[origin_key]
		var group_key: String = "%s|%s" % [tile["visual_id"], tile["semantic_hash"]]
		if not groups.has(group_key):
			groups[group_key] = []
		(groups[group_key] as Array).append(tile)

	var reg_origins: Dictionary = registry.get("origins", {})
	var reg_tiles: Dictionary = registry.get("tiles", {})
	var reg_aliases: Dictionary = registry.get("aliases", {})
	var new_origins: Dictionary = {}
	var new_tiles: Dictionary = {}
	var new_aliases: Dictionary = _duplicate_dict(reg_aliases)
	var tiles_out: Array[Dictionary] = []
	var visual_tiles: Dictionary = {}
	var alias_count: int = 0
	var revision_bumps: int = 0

	var group_keys: Array = groups.keys()
	group_keys.sort()
	for group_key2: String in group_keys:
		var members: Array = groups[group_key2]
		members.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["origin_key"]) < str(b["origin_key"]))
		var counts: Dictionary = {}
		for member: Dictionary in members:
			var known: String = str(reg_origins.get(member["origin_key"], ""))
			if not known.is_empty():
				counts[known] = int(counts.get(known, 0)) + 1
		var primary: Dictionary = members[0]
		var semantic_hash: String = str(primary["semantic_hash"])
		var known_ids: Array = counts.keys()
		known_ids.sort()
		var chosen: String = ""
		var claimed: bool = false
		# 优先复用「语义哈希未变」的已发布 ID，避免正常重建把 revision 抬高。
		for tid: String in known_ids:
			var rec: Dictionary = reg_tiles.get(tid, {})
			if rec.is_empty() or new_tiles.has(tid):
				continue
			if str(rec.get("semantic_hash", "")) == semantic_hash:
				chosen = tid
				claimed = true
				break
		if chosen.is_empty():
			var best: int = -1
			for tid2: String in known_ids:
				var rec2: Dictionary = reg_tiles.get(tid2, {})
				if rec2.is_empty() or new_tiles.has(tid2):
					continue
				if int(counts[tid2]) > best:
					best = int(counts[tid2])
					chosen = tid2
			claimed = not chosen.is_empty()
		if chosen.is_empty():
			var salt: int = 0
			chosen = _mint_tile_id(str(primary["visual_id"]), semantic_hash, salt)
			while new_tiles.has(chosen):
				salt += 1
				chosen = _mint_tile_id(str(primary["visual_id"]), semantic_hash, salt)
		var revision: int = 1
		if claimed:
			var old: Dictionary = reg_tiles.get(chosen, {})
			revision = int(old.get("revision", 1))
			if str(old.get("semantic_hash", "")) != semantic_hash:
				revision += 1
				revision_bumps += 1
				_warnings.append("%s 语义变化，revision → %d（origin=%s）" % [chosen, revision, str(primary["origin_key"])])

		var aliases: Array[String] = []
		for tid2: String in known_ids:
			if tid2 != chosen and tid2 not in aliases:
				aliases.append(tid2)
				new_aliases[tid2] = chosen
				alias_count += 1

		var origin_keys: Array[String] = []
		var maps: Array[String] = []
		var roles: Array[String] = []
		var cells: int = 0
		for member2: Dictionary in members:
			var ok: String = str(member2["origin_key"])
			origin_keys.append(ok)
			new_origins[ok] = chosen
			for map_path: Variant in (member2.get("usage", {}) as Dictionary):
				if map_path not in maps:
					maps.append(str(map_path))
				cells += int((member2["usage"] as Dictionary)[map_path])
			for role: Variant in member2.get("roles", []):
				if role not in roles:
					roles.append(str(role))
		maps.sort()
		roles.sort()

		var display: Dictionary = _display_doc(primary)
		var flags: Dictionary = primary["flags"]
		var tile_doc: Dictionary = {
			"tile_id": chosen,
			"revision": revision,
			"visual_id": str(primary["visual_id"]),
			"semantic_hash": semantic_hash,
			"primary": {
				"tileset": str(primary["tileset"]),
				"source_id": int(primary["source_id"]),
				"atlas": primary["atlas"],
				"alternative": int(primary["alternative"]),
			},
			"origins": origin_keys,
			"aliases": aliases,
			"maps": maps,
			"cells": cells,
			"suggested_layers": roles,
			"display": display,
			"flags": flags,
		}
		tiles_out.append(tile_doc)
		new_tiles[chosen] = {
			"revision": revision,
			"semantic_hash": semantic_hash,
			"visual_id": str(primary["visual_id"]),
		}
		if not visual_tiles.has(str(primary["visual_id"])):
			visual_tiles[str(primary["visual_id"])] = {
				"visual_id": str(primary["visual_id"]),
				"tile_ids": [],
				"texture": (primary["visual"] as Dictionary).get("texture", {}),
				"region": (primary["visual"] as Dictionary).get("region", []),
				"animation": (primary["visual"] as Dictionary).get("animation"),
			}
		((visual_tiles[str(primary["visual_id"])] as Dictionary)["tile_ids"] as Array).append(chosen)

	tiles_out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["tile_id"]) < str(b["tile_id"]))
	var visuals_out: Array[Dictionary] = []
	var visual_keys: Array = visual_tiles.keys()
	visual_keys.sort()
	for vk: String in visual_keys:
		var vdoc: Dictionary = visual_tiles[vk]
		(vdoc["tile_ids"] as Array).sort()
		visuals_out.append(vdoc)

	# 清理已合并/失效 ID，避免注册表无限膨胀；alias 仍保留解析。
	for old_tid: Variant in reg_tiles.keys():
		if not new_tiles.has(old_tid) and not new_aliases.has(old_tid):
			new_aliases[old_tid] = ""

	registry["schema_version"] = SCHEMA_VERSION
	registry["catalog_id"] = CATALOG_ID
	registry["tiles"] = new_tiles
	registry["origins"] = new_origins
	registry["aliases"] = new_aliases

	var maps_out: Array[Dictionary] = []
	for map_doc: Dictionary in scan["maps"]:
		var layer_summaries: Array[Dictionary] = []
		for layer_doc2: Dictionary in map_doc.get("layers", []):
			layer_summaries.append({
				"name": str(layer_doc2.get("name", "")),
				"role": str(layer_doc2.get("role", "")),
				"functional": bool(layer_doc2.get("functional", false)),
				"tileset": str(layer_doc2.get("tileset", "")),
				"z_index": int(layer_doc2.get("z_index", 0)),
				"y_sort": bool(layer_doc2.get("y_sort_enabled", false)),
			})
		maps_out.append({
			"scene": str(map_doc["scene"]),
			"campaign": str(map_doc.get("campaign", "")),
			"layers": layer_summaries,
		})
	maps_out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["scene"]) < str(b["scene"]))

	var tileset_list: Array[String] = []
	for ts_doc: Dictionary in scan["maps"]:
		for ts_path2: Variant in ts_doc.get("tilesets", []):
			if str(ts_path2) not in tileset_list:
				tileset_list.append(str(ts_path2))
	tileset_list.sort()

	var functional_layers: int = 0
	for map_doc3: Dictionary in maps_out:
		for l: Dictionary in map_doc3["layers"]:
			if bool(l.get("functional", false)):
				functional_layers += 1

	var counts: Dictionary = {
		"maps": maps_out.size(),
		"layers": _count_layers(maps_out),
		"functional_layers_excluded": functional_layers,
		"tilesets": tileset_list.size(),
		"atlas_sources": _sum_atlas_sources(scan),
		"raw_definitions": _sum_raw(scan),
		"tiles": tiles_out.size(),
		"visuals": visuals_out.size(),
		"aliases": alias_count,
		"revision_bumps": revision_bumps,
		"unsupported": (scan["unsupported"] as Array).size(),
	}

	var catalog: Dictionary = {
		"schema_version": SCHEMA_VERSION,
		"catalog_id": CATALOG_ID,
		"catalog_version": CATALOG_VERSION,
		"generator": GENERATOR,
		"note": "由构建工具生成，禁止手改。tile_id 为持久语义身份；cell_palette 下标不是身份。",
		"godot": Engine.get_version_info().get("string", ""),
		"counts": counts,
		"tiles": tiles_out,
		"visuals": visuals_out,
		"unsupported": scan["unsupported"],
		"maps": maps_out,
		"tilesets": tileset_list,
	}
	return catalog


func _mint_tile_id(visual_id: String, semantic_hash: String, salt: int) -> String:
	var text: String = "tile|%s|%s|%d" % [visual_id, semantic_hash, salt]
	return "t_" + _hash_text(text).substr(0, 16)


func _display_doc(tile: Dictionary) -> Dictionary:
	var texture: Dictionary = (tile["visual"] as Dictionary).get("texture", {})
	var path: String = str(texture.get("path", ""))
	var stem: String = path.get_file().get_basename() if not path.is_empty() else str(tile["tileset"]).get_file().get_basename()
	var atlas: Array = tile["atlas"]
	var name: String = "%s %d,%d" % [stem, int(atlas[0]), int(atlas[1])]
	if int(tile["alternative"]) != 0:
		name += " alt%d" % int(tile["alternative"])
	var flags: Dictionary = tile["flags"]
	var tags: Array[String] = []
	if bool(flags.get("solid", false)):
		tags.append("挡人")
	if bool(flags.get("bullet_block", false)):
		tags.append("挡弹")
	if bool(flags.get("occlude", false)):
		tags.append("投影")
	if bool(flags.get("water", false)):
		tags.append("水域")
	if bool(flags.get("animated", false)):
		tags.append("动画")
	return {
		"name": name,
		"texture_path": path,
		"tags": tags,
		"category_hint": _category_hint(tile),
	}


## 仅按资源命名与使用角色给“提示”，不当自动识图结果。
func _category_hint(tile: Dictionary) -> String:
	var roles: Array = tile.get("roles", [])
	if "wall" in roles:
		return "wall"
	if "ground" in roles:
		return "ground"
	if "upper" in roles:
		return "upper"
	var lower: String = str(tile["tileset"]).to_lower()
	if "wall" in lower:
		return "wall"
	if "lower" in lower:
		return "ground"
	if "upper" in lower:
		return "upper"
	return "decor"


# ── 校验 ───────────────────────────────────────────────────

func _verify_determinism(sources: Dictionary, expected: String) -> bool:
	_tileset_cache.clear()
	_texture_digest_cache.clear()
	_warnings.clear()
	var scan2: Dictionary = _scan_all(sources)
	var registry2: Dictionary = _load_registry()
	var catalog2: Dictionary = _assemble(scan2, sources, registry2)
	var actual: String = TILE_CATALOG.compute_hash(catalog2)
	print("[catalog] 确定性: 首次=%s 复算=%s" % [expected.substr(0, 16), actual.substr(0, 16)])
	return actual == expected and int((catalog2.get("counts", {}) as Dictionary).get("tiles", 0)) > 0


# ── 工具函数 ───────────────────────────────────────────────

func _load_registry() -> Dictionary:
	if not FileAccess.file_exists(IDS_PATH):
		return {"schema_version": SCHEMA_VERSION, "catalog_id": CATALOG_ID, "tiles": {}, "origins": {}, "aliases": {}}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(IDS_PATH))
	if not (parsed is Dictionary):
		_warnings.append("campaign_tile_ids.json 无法解析，按空注册表重建（ID 可能重新分配）")
		return {"schema_version": SCHEMA_VERSION, "catalog_id": CATALOG_ID, "tiles": {}, "origins": {}, "aliases": {}}
	var doc: Dictionary = parsed
	if not (doc.get("tiles") is Dictionary):
		doc["tiles"] = {}
	if not (doc.get("origins") is Dictionary):
		doc["origins"] = {}
	if not (doc.get("aliases") is Dictionary):
		doc["aliases"] = {}
	return doc


func _write_json(path: String, data: Dictionary) -> void:
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		printerr("[catalog] 无法写入 " + path)
		return
	file.store_string(JSON.stringify(data, "\t", true))
	file.close()


func _hash_json(data: Variant) -> String:
	return _hash_text(JSON.stringify(data, "", true))


func _hash_text(text: String) -> String:
	return text.sha256_text()


func _texture_doc(texture: Texture2D) -> Dictionary:
	var path: String = texture.resource_path
	var key: String = path if not path.is_empty() else str(texture.get_instance_id())
	if _texture_digest_cache.has(key):
		return _texture_digest_cache[key]
	var digest: String = ""
	var embedded: bool = path.is_empty() or "::" in path
	if not path.is_empty() and not embedded and FileAccess.file_exists(path):
		digest = FileAccess.get_sha256(path)
	else:
		var image: Image = texture.get_image()
		if image != null:
			digest = _hash_bytes(image.get_data())
	var doc: Dictionary = {
		"path": path,
		"embedded": embedded,
		"digest": digest,
		"size": [texture.get_width(), texture.get_height()],
	}
	_texture_digest_cache[key] = doc
	return doc


func _hash_bytes(data: PackedByteArray) -> String:
	var ctx: HashingContext = HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(data)
	return ctx.finish().hex_encode()


func _packed_points(points: PackedVector2Array) -> Array:
	var out: Array = []
	for p: Vector2 in points:
		out.append([snappedf(p.x, 0.0001), snappedf(p.y, 0.0001)])
	return out


func _resource_key(res: Resource) -> String:
	if res == null:
		return ""
	if not res.resource_path.is_empty():
		return res.resource_path
	return "%s#%d" % [res.get_class(), res.get_instance_id()]


func _canon(value: Variant) -> String:
	match typeof(value):
		TYPE_NIL:
			return "null"
		TYPE_BOOL:
			return "true" if bool(value) else "false"
		TYPE_INT:
			return str(int(value))
		TYPE_FLOAT:
			return "%.4f" % snappedf(float(value), 0.0001)
		TYPE_STRING, TYPE_STRING_NAME:
			return JSON.stringify(str(value))
		TYPE_VECTOR2:
			var v2: Vector2 = value
			return "v2(%.4f,%.4f)" % [snappedf(v2.x, 0.0001), snappedf(v2.y, 0.0001)]
		TYPE_VECTOR2I:
			var v2i: Vector2i = value
			return "v2i(%d,%d)" % [v2i.x, v2i.y]
		TYPE_RECT2:
			var r2: Rect2 = value
			return "r2(%.4f,%.4f,%.4f,%.4f)" % [snappedf(r2.position.x, 0.0001), snappedf(r2.position.y, 0.0001), snappedf(r2.size.x, 0.0001), snappedf(r2.size.y, 0.0001)]
		TYPE_RECT2I:
			var r2i: Rect2i = value
			return "r2i(%d,%d,%d,%d)" % [r2i.position.x, r2i.position.y, r2i.size.x, r2i.size.y]
		TYPE_COLOR:
			var c: Color = value
			return "c(%.4f,%.4f,%.4f,%.4f)" % [snappedf(c.r, 0.0001), snappedf(c.g, 0.0001), snappedf(c.b, 0.0001), snappedf(c.a, 0.0001)]
		TYPE_ARRAY, TYPE_PACKED_VECTOR2_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_VECTOR3_ARRAY, TYPE_PACKED_COLOR_ARRAY:
			var parts: Array[String] = []
			for item: Variant in value:
				parts.append(_canon(item))
			return "[" + ",".join(parts) + "]"
		TYPE_DICTIONARY:
			var keys: Array = (value as Dictionary).keys()
			keys.sort_custom(func(a: Variant, b: Variant) -> bool: return str(a) < str(b))
			var parts2: Array[String] = []
			for k: Variant in keys:
				parts2.append("%s:%s" % [str(k), _canon((value as Dictionary)[k])])
			return "{" + ",".join(parts2) + "}"
		TYPE_OBJECT:
			var res: Resource = value as Resource
			if res != null:
				return "res(" + _resource_key(res) + ")"
			return "obj"
		_:
			return str(value)


func _duplicate_dict(source: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k: Variant in source:
		out[k] = source[k]
	return out


func _count_layers(maps: Array[Dictionary]) -> int:
	var total: int = 0
	for m: Dictionary in maps:
		total += (m["layers"] as Array).size()
	return total


func _sum_atlas_sources(scan: Dictionary) -> int:
	var total: int = 0
	for ts_path: String in _tileset_cache.keys():
		total += int((_tileset_cache[ts_path] as Dictionary).get("atlas_count", 0))
	return total


func _sum_raw(scan: Dictionary) -> int:
	var total: int = 0
	for ts_path: String in _tileset_cache.keys():
		total += int((_tileset_cache[ts_path] as Dictionary).get("raw_count", 0))
	return total


func _print_summary(catalog: Dictionary, scan: Dictionary, elapsed_ms: int) -> void:
	var counts: Dictionary = catalog.get("counts", {})
	print("[catalog] 目录写入完成：%s" % CATALOG_PATH)
	print("[catalog] maps=%d layers=%d tilesets=%d atlas=%d raw=%d tiles=%d visuals=%d unsupported=%d aliases=%d rev_bumps=%d 耗时=%dms" % [
		int(counts.get("maps", 0)),
		int(counts.get("layers", 0)),
		int(counts.get("tilesets", 0)),
		int(counts.get("atlas_sources", 0)),
		int(counts.get("raw_definitions", 0)),
		int(counts.get("tiles", 0)),
		int(counts.get("visuals", 0)),
		int(counts.get("unsupported", 0)),
		int(counts.get("aliases", 0)),
		int(counts.get("revision_bumps", 0)),
		elapsed_ms,
	])
	print("[catalog] catalog_hash=%s" % str(catalog.get("catalog_hash", "")))
