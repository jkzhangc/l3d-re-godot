extends RefCounted

## `.l3dmap` 受控 TileSet 构建
## ── 架构定位 ──
## 系统：创作工坊 / 地图 ｜ 层：资源构建（RefCounted，无节点）
## 职责：把 `cell_palette` 引用的精确 tile_id 转成**新建的** TileSet：
##       按需创建 atlas 源，复制纹理区域、物理多边形、遮挡、导航与自定义数据。
## 依赖：script/map/tile_catalog.gd（只读目录）。
## 约束：
##   - 只读加载原战役 TileSet，绝不修改共享源；新图块全部写进新建资源。
##   - 物理层按 (collision_layer, collision_mask) 去重合并，保留原掩码语义，
##     不假设「第 0 层=挡人、第 1 层=挡弹」在所有战役 TileSet 里都成立。
##   - 本版不支持 alternative 图块与动画帧；调用方必须先拒绝。
## 调用方：
##   const MAP_TILESET = preload("res://script/map/map_tileset_builder.gd")
##   var built: Dictionary = MAP_TILESET.build(palette)

const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")

const MAX_SOURCE_CACHE := 96
const ADDITION_ACTOR_LAYER := 1
const ADDITION_ACTOR_MASK := 14
const ADDITION_PROJECTILE_LAYER := 32
const ADDITION_PROJECTILE_MASK := 1

static var _tileset_cache: Dictionary = {}
static var _blank_texture: ImageTexture = null


static func clear_cache() -> void:
	_tileset_cache.clear()


## palette: 文档 `cell_palette` 原样数组。
## 返回 {ok, tileset: TileSet, sources: {"<tileset>#<source_id>": 新 source_id},
##       alternatives: PackedInt32Array（与 palette 等长，0=基础图块）, errors}
static func build(palette: Array, tile_size: int) -> Dictionary:
	var errors: Array[Dictionary] = []
	var groups: Dictionary = {}
	var entry_group: Array[String] = []
	var entry_coords: Array[Vector2i] = []
	for i: int in palette.size():
		var entry: Dictionary = palette[i]
		var resolved: Dictionary = TILE_CATALOG.resolve(str(entry.get("tile_id", "")), int(entry.get("revision", -1)))
		entry_group.append("")
		entry_coords.append(Vector2i.ZERO)
		if resolved.is_empty():
			errors.append(_error("palette_resolve_failed", "cell_palette[%d]" % i, "无法解析图块引用"))
			continue
		var source_key := str(resolved.get("texture_path", ""))
		if source_key.is_empty():
			source_key = "%s#%d" % [str(resolved["tileset"]), int(resolved["source_id"])]
		var group_key: String = source_key
		if not groups.has(group_key):
			groups[group_key] = {
				"tileset": str(resolved["tileset"]),
				"source_id": int(resolved["source_id"]),
				"texture_path": str(resolved.get("texture_path", "")),
				"coords": {},
			}
		(groups[group_key]["coords"] as Dictionary)[resolved["atlas"]] = true
		entry_group[i] = group_key
		entry_coords[i] = resolved["atlas"]
	if not errors.is_empty():
		return {"ok": false, "tileset": null, "sources": {}, "errors": errors}
	if groups.size() > MAX_SOURCE_CACHE:
		return {"ok": false, "tileset": null, "sources": {}, "errors": [
			_error("tileset_sources_too_many", "", "调色板引用 %d 个 atlas 源，超过 %d" % [groups.size(), MAX_SOURCE_CACHE])]}

	var ts := TileSet.new()
	ts.tile_size = Vector2i(tile_size, tile_size)

	var physics_configs: Dictionary = {}
	var occlusion_masks: Dictionary = {}
	var navigation_masks: Dictionary = {}
	var custom_layers: Dictionary = {}
	var loaded: Dictionary = {}
	for group_key: String in groups.keys():
		var group: Dictionary = groups[group_key]
		var path: String = str(group["tileset"])
		var src_ts: TileSet = _load_tileset(path)
		if src_ts == null and str(group.get("texture_path", "")).begins_with("res://"):
			var external_texture: Texture2D = load(str(group["texture_path"])) as Texture2D
			if external_texture == null:
				errors.append(_error("texture_load_failed", "", "无法加载原作图块纹理：%s" % str(group["texture_path"])))
				continue
		elif src_ts == null:
			errors.append(_error("tileset_load_failed", "", "无法加载图块源：%s" % path))
			continue
		loaded[group_key] = src_ts
		if src_ts == null:
			continue
		for i: int in src_ts.get_physics_layers_count():
			var cfg: String = "%d/%d" % [
				src_ts.get_physics_layer_collision_layer(i),
				src_ts.get_physics_layer_collision_mask(i),
			]
			if not physics_configs.has(cfg):
				physics_configs[cfg] = {
					"layer": src_ts.get_physics_layer_collision_layer(i),
					"mask": src_ts.get_physics_layer_collision_mask(i),
					"priority": src_ts.get_physics_layer_collision_priority(i),
				}
		for i: int in src_ts.get_occlusion_layers_count():
			occlusion_masks[str(src_ts.get_occlusion_layer_light_mask(i))] = src_ts.get_occlusion_layer_light_mask(i)
		for i: int in src_ts.get_navigation_layers_count():
			navigation_masks[str(src_ts.get_navigation_layer_layers(i))] = src_ts.get_navigation_layer_layers(i)
		for i: int in src_ts.get_custom_data_layers_count():
			var name: String = str(src_ts.get_custom_data_layer_name(i))
			if not custom_layers.has(name):
				custom_layers[name] = src_ts.get_custom_data_layer_type(i)
	if not errors.is_empty():
		return {"ok": false, "tileset": null, "sources": {}, "errors": errors}

	var physics_index: Dictionary = {}
	var ordered_cfgs: Array = physics_configs.keys()
	ordered_cfgs.sort()
	for cfg_value: Variant in ordered_cfgs:
		var cfg: String = str(cfg_value)
		var info: Dictionary = physics_configs[cfg]
		ts.add_physics_layer()
		var idx: int = ts.get_physics_layers_count() - 1
		ts.set_physics_layer_collision_layer(idx, int(info["layer"]))
		ts.set_physics_layer_collision_mask(idx, int(info["mask"]))
		ts.set_physics_layer_collision_priority(idx, float(info["priority"]))
		physics_index[cfg] = idx

	var occlusion_index: Dictionary = {}
	if not occlusion_masks.is_empty():
		var ordered_occ: Array = occlusion_masks.keys()
		ordered_occ.sort()
		for mask_value: Variant in ordered_occ:
			ts.add_occlusion_layer()
			var idx: int = ts.get_occlusion_layers_count() - 1
			ts.set_occlusion_layer_light_mask(idx, int(occlusion_masks[mask_value]))
			occlusion_index[str(mask_value)] = idx

	var navigation_index: Dictionary = {}
	if not navigation_masks.is_empty():
		var ordered_nav: Array = navigation_masks.keys()
		ordered_nav.sort()
		for mask_value: Variant in ordered_nav:
			ts.add_navigation_layer()
			var idx: int = ts.get_navigation_layers_count() - 1
			ts.set_navigation_layer_layers(idx, int(navigation_masks[mask_value]))
			navigation_index[str(mask_value)] = idx

	var ordered_custom: Array = custom_layers.keys()
	ordered_custom.sort()
	for name_value: Variant in ordered_custom:
		var name: String = str(name_value)
		ts.add_custom_data_layer()
		var idx: int = ts.get_custom_data_layers_count() - 1
		ts.set_custom_data_layer_name(idx, name)
		ts.set_custom_data_layer_type(idx, int(custom_layers[name_value]))

	var sources: Dictionary = {}
	for group_key: String in groups.keys():
		if not loaded.has(group_key):
			continue
		var group: Dictionary = groups[group_key]
		var src_ts: TileSet = loaded[group_key]
		var src_atlas: TileSetAtlasSource = src_ts.get_source(int(group["source_id"])) as TileSetAtlasSource if src_ts != null else null
		if src_atlas == null and str(group.get("texture_path", "")).begins_with("res://"):
			var external_texture: Texture2D = load(str(group["texture_path"])) as Texture2D
			if external_texture == null:
				errors.append(_error("texture_load_failed", "", "无法加载原作图块纹理：%s" % str(group["texture_path"])))
				continue
			var dst_external := TileSetAtlasSource.new()
			dst_external.texture = external_texture
			dst_external.texture_region_size = Vector2i(tile_size, tile_size)
			var external_source_id: int = ts.add_source(dst_external)
			sources[group_key] = external_source_id
			## 保留旧的 tileset#source_id 查找键。地图文档和旧门禁使用
			## 这个身份键，外部纹理组则以 texture_path 聚合，必须同时提供别名。
			var legacy_key := "%s#%d" % [str(group["tileset"]), int(group["source_id"])]
			sources[legacy_key] = external_source_id
			for coords_value: Variant in (group["coords"] as Dictionary).keys():
				var coords_external: Vector2i = coords_value
				if not dst_external.has_tile(coords_external):
					dst_external.create_tile(coords_external)
			continue
		if src_atlas == null or src_atlas.texture == null:
			errors.append(_error("tileset_source_invalid", "", "%s 的源 %d 不是 atlas 或缺少纹理" % [
				str(group["tileset"]), int(group["source_id"])]))
			continue
		var dst_atlas := TileSetAtlasSource.new()
		dst_atlas.texture = src_atlas.texture
		dst_atlas.texture_region_size = src_atlas.texture_region_size
		dst_atlas.margins = src_atlas.margins
		dst_atlas.separation = src_atlas.separation
		dst_atlas.use_texture_padding = src_atlas.use_texture_padding
		var dst_source_id: int = ts.add_source(dst_atlas)
		sources[group_key] = dst_source_id
		var coords_map: Dictionary = group["coords"]
		var coords_list: Array = coords_map.keys()
		coords_list.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
			if a.x != b.x:
				return a.x < b.x
			return a.y < b.y)
		for coords_value: Variant in coords_list:
			var coords: Vector2i = coords_value
			var src_data: TileData = src_atlas.get_tile_data(coords, 0)
			if src_data == null:
				errors.append(_error("tileset_tile_missing", "", "%s 缺少图块 %s" % [str(group["tileset"]), str(coords)]))
				continue
			## has_tile 只查询不报错；直接 get_tile_data 探测会往日志里刷「no tile」错误。
			if not dst_atlas.has_tile(coords):
				dst_atlas.create_tile(coords)
			var dst_data: TileData = dst_atlas.get_tile_data(coords, 0)
			if dst_data == null:
				errors.append(_error("tileset_tile_create_failed", "", "无法创建图块 %s" % str(coords)))
				continue
			_copy_tile_data(src_ts, src_data, dst_data, physics_index, occlusion_index, navigation_index)
	if not errors.is_empty():
		return {"ok": false, "tileset": null, "sources": sources, "alternatives": PackedInt32Array(), "errors": errors}

	## 变换（翻转/转置）在 Godot 里是**备选图块**，不能作为 set_cell 的额外参数传。
	## 这里为每个带变换的调色板条目各建一个备选图块，并把 id 回传给绘制层。
	var alternatives := PackedInt32Array()
	alternatives.resize(palette.size())
	for i: int in palette.size():
		var entry: Dictionary = palette[i]
		var flip_h: bool = bool(entry.get("flip_h", false))
		var flip_v: bool = bool(entry.get("flip_v", false))
		var transpose: bool = bool(entry.get("transpose", false))
		if not flip_h and not flip_v and not transpose:
			continue
		var group_key: String = entry_group[i]
		if not sources.has(group_key):
			errors.append(_error("tileset_source_missing", "cell_palette[%d]" % i, "变换图块缺少来源"))
			continue
		var atlas: TileSetAtlasSource = ts.get_source(int(sources[group_key])) as TileSetAtlasSource
		if atlas == null:
			errors.append(_error("tileset_source_invalid", "cell_palette[%d]" % i, "变换图块来源不是 atlas"))
			continue
		var coords: Vector2i = entry_coords[i]
		var alt_id: int = atlas.create_alternative_tile(coords)
		if alt_id < 0:
			errors.append(_error("tileset_alternative_failed", "cell_palette[%d]" % i, "无法创建变换图块"))
			continue
		var alt_data: TileData = atlas.get_tile_data(coords, alt_id)
		if alt_data == null:
			errors.append(_error("tileset_alternative_failed", "cell_palette[%d]" % i, "变换图块缺少数据"))
			continue
		alt_data.flip_h = flip_h
		alt_data.flip_v = flip_v
		alt_data.transpose = transpose
		alternatives[i] = alt_id
	if not errors.is_empty():
		return {"ok": false, "tileset": null, "sources": sources, "alternatives": PackedInt32Array(), "errors": errors}
	return {"ok": true, "tileset": ts, "sources": sources, "alternatives": alternatives, "errors": []}


## 附加碰撞层：使用独立的空白纹理源，只承载整格挡人/挡弹/遮光。
## 返回 {ok, tileset, sources: {actor, projectile, light}}
static func build_additions(tile_size: int) -> Dictionary:
	var ts := TileSet.new()
	ts.tile_size = Vector2i(tile_size, tile_size)
	ts.add_physics_layer()
	ts.set_physics_layer_collision_layer(0, ADDITION_ACTOR_LAYER)
	ts.set_physics_layer_collision_mask(0, ADDITION_ACTOR_MASK)
	ts.add_physics_layer()
	ts.set_physics_layer_collision_layer(1, ADDITION_PROJECTILE_LAYER)
	ts.set_physics_layer_collision_mask(1, ADDITION_PROJECTILE_MASK)
	ts.add_occlusion_layer()
	ts.set_occlusion_layer_light_mask(0, 1)

	var texture: Texture2D = _get_blank_texture(tile_size)
	var points := PackedVector2Array([
		Vector2(-tile_size * 0.5, -tile_size * 0.5),
		Vector2(tile_size * 0.5, -tile_size * 0.5),
		Vector2(tile_size * 0.5, tile_size * 0.5),
		Vector2(-tile_size * 0.5, tile_size * 0.5),
	])
	var ids: Dictionary = {}
	for entry: Array in [["actor", 0], ["projectile", 1], ["light", 2]]:
		var atlas := TileSetAtlasSource.new()
		atlas.texture = texture
		atlas.texture_region_size = Vector2i(tile_size, tile_size)
		var source_id: int = ts.add_source(atlas)
		atlas.create_tile(Vector2i.ZERO)
		var data: TileData = atlas.get_tile_data(Vector2i.ZERO, 0)
		match int(entry[1]):
			0:
				data.add_collision_polygon(0)
				data.set_collision_polygon_points(0, 0, points)
			1:
				data.add_collision_polygon(1)
				data.set_collision_polygon_points(1, 0, points)
			2:
				var occluder := OccluderPolygon2D.new()
				occluder.polygon = points
				occluder.closed = true
				data.add_occluder_polygon(0)
				data.set_occluder_polygon(0, 0, occluder)
		ids[str(entry[0])] = source_id
	return {"ok": true, "tileset": ts, "sources": ids, "errors": []}


static func _copy_tile_data(
	src_ts: TileSet,
	src_data: TileData,
	dst_data: TileData,
	physics_index: Dictionary,
	occlusion_index: Dictionary,
	navigation_index: Dictionary,
) -> void:
	dst_data.z_index = src_data.z_index
	dst_data.y_sort_origin = src_data.y_sort_origin
	dst_data.texture_origin = src_data.texture_origin
	dst_data.probability = src_data.probability

	for layer: int in src_ts.get_physics_layers_count():
		var cfg: String = "%d/%d" % [
			src_ts.get_physics_layer_collision_layer(layer),
			src_ts.get_physics_layer_collision_mask(layer),
		]
		if not physics_index.has(cfg):
			continue
		var dst_layer: int = int(physics_index[cfg])
		var count: int = src_data.get_collision_polygons_count(layer)
		for i: int in count:
			dst_data.add_collision_polygon(dst_layer)
			var dst_polygon: int = dst_data.get_collision_polygons_count(dst_layer) - 1
			dst_data.set_collision_polygon_points(dst_layer, dst_polygon, src_data.get_collision_polygon_points(layer, i))
			dst_data.set_collision_polygon_one_way(dst_layer, dst_polygon, src_data.is_collision_polygon_one_way(layer, i))
			dst_data.set_collision_polygon_one_way_margin(dst_layer, dst_polygon,
				src_data.get_collision_polygon_one_way_margin(layer, i))

	for layer: int in src_ts.get_occlusion_layers_count():
		var key: String = str(src_ts.get_occlusion_layer_light_mask(layer))
		if not occlusion_index.has(key):
			continue
		var dst_layer: int = int(occlusion_index[key])
		var count: int = src_data.get_occluder_polygons_count(layer)
		for i: int in count:
			var polygon: OccluderPolygon2D = src_data.get_occluder_polygon(layer, i, false, false, false)
			if polygon == null:
				continue
			dst_data.add_occluder_polygon(dst_layer)
			var dst_polygon: int = dst_data.get_occluder_polygons_count(dst_layer) - 1
			dst_data.set_occluder_polygon(dst_layer, dst_polygon, polygon)

	for layer: int in src_ts.get_navigation_layers_count():
		var key: String = str(src_ts.get_navigation_layer_layers(layer))
		if not navigation_index.has(key):
			continue
		var polygon: NavigationPolygon = src_data.get_navigation_polygon(layer, false, false, false)
		if polygon != null:
			dst_data.set_navigation_polygon(int(navigation_index[key]), polygon)

	for layer: int in src_ts.get_custom_data_layers_count():
		var name: String = str(src_ts.get_custom_data_layer_name(layer))
		if src_data.has_custom_data(name):
			dst_data.set_custom_data(name, src_data.get_custom_data(name))


static func _load_tileset(path: String) -> TileSet:
	if _tileset_cache.has(path):
		var cached: Variant = _tileset_cache[path]
		return cached as TileSet
	if not ResourceLoader.exists(path):
		return null
	var loaded: Resource = load(path)
	var ts: TileSet = loaded as TileSet
	if ts == null:
		return null
	if _tileset_cache.size() >= MAX_SOURCE_CACHE:
		_tileset_cache.clear()
	_tileset_cache[path] = ts
	return ts


static func _get_blank_texture(tile_size: int) -> Texture2D:
	if _blank_texture != null:
		return _blank_texture
	var image := Image.create(tile_size, tile_size, false, Image.FORMAT_RGBA8)
	image.fill(Color(0, 0, 0, 0))
	_blank_texture = ImageTexture.create_from_image(image)
	return _blank_texture


static func _error(code: String, path: String, message: String) -> Dictionary:
	return {"code": code, "path": path, "message": message}
