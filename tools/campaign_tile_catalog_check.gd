extends SceneTree

## 全战役语义图块目录验收（M0 门禁）
## 只读目录产物与源 TileSet，不写任何文件、不改原资源。
## 运行：Godot --headless --path <项目> --script res://tools/campaign_tile_catalog_check.gd
##
## 覆盖：目录结构/哈希、tile_id 唯一性与注册表一致、来源可解析、语义保真
##      （挡人/挡弹/遮光/水域/动画逐项重算比对）、定义数覆盖、同像异语义反例、功能标记排除。

const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")

const CATALOG_PATH := "res://object/creator/campaign_tile_catalog.json"
const IDS_PATH := "res://object/creator/campaign_tile_ids.json"
const SOURCES_PATH := "res://object/creator/campaign_tile_sources.json"
const SOLID_BIT := 1
const BULLET_BIT := 32

var _checks: int = 0
var _fails: int = 0


func _init() -> void:
	_run.call_deferred()


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
	print("[%s] %s" % ["PASS" if ok else "FAIL", label])


func _run() -> void:
	await process_frame
	var doc: Dictionary = TILE_CATALOG.load_catalog(CATALOG_PATH)
	_check(not doc.is_empty(), "目录可被运行时层加载：%s" % TILE_CATALOG.last_error())
	if doc.is_empty():
		quit(1)
		return

	_check(int(doc.get("schema_version", 0)) == 1, "schema_version = 1")
	_check(str(doc.get("catalog_id", "")) == TILE_CATALOG.EXPECTED_CATALOG_ID, "catalog_id = %s" % TILE_CATALOG.EXPECTED_CATALOG_ID)
	_check(not TILE_CATALOG.catalog_hash().is_empty(), "catalog_hash 非空")
	_check(TILE_CATALOG.compute_hash(doc) == TILE_CATALOG.catalog_hash(), "catalog_hash 与正文一致（无手改漂移）")

	var tiles: Array = doc.get("tiles", [])
	_check(tiles.size() > 0, "目录包含图块条目")
	_check(tiles.size() == int((doc.get("counts", {}) as Dictionary).get("tiles", -1)), "counts.tiles 与实际条目数一致")

	# 唯一性与注册表一致
	var seen_ids: Dictionary = {}
	var duplicated: Array[String] = []
	var dup_semantic: Dictionary = {}
	var duplicate_pairs: int = 0
	for entry: Variant in tiles:
		var tile: Dictionary = entry
		var tile_id: String = str(tile.get("tile_id", ""))
		if seen_ids.has(tile_id):
			duplicated.append(tile_id)
		seen_ids[tile_id] = true
		var pair: String = "%s|%s" % [str(tile.get("visual_id", "")), str(tile.get("semantic_hash", ""))]
		if dup_semantic.has(pair):
			duplicate_pairs += 1
		dup_semantic[pair] = true
	_check(duplicated.is_empty(), "tile_id 全局唯一（重复 %d）" % duplicated.size())
	_check(duplicate_pairs == 0, "同视觉同语义未被拆成多条（重复 %d）" % duplicate_pairs)

	var registry: Dictionary = _read_json(IDS_PATH)
	var reg_tiles: Dictionary = registry.get("tiles", {})
	_check(not reg_tiles.is_empty(), "注册表可读")
	var reg_mismatch: int = 0
	for tile_id: Variant in reg_tiles:
		if not seen_ids.has(tile_id):
			reg_mismatch += 1
	_check(reg_mismatch == 0, "注册表 ID 均存在于目录（游离 %d）" % reg_mismatch)

	# 来源可解析 + 语义保真
	var ts_cache: Dictionary = {}
	var resolve_fail: Array[String] = []
	var flag_fail: Array[String] = []
	var revision_fail: int = 0
	for entry2: Variant in tiles:
		var tile2: Dictionary = entry2
		var resolved: Dictionary = TILE_CATALOG.resolve(str(tile2.get("tile_id", "")), int(tile2.get("revision", -1)))
		if resolved.is_empty():
			revision_fail += 1
			resolve_fail.append(str(tile2.get("tile_id", "")))
			continue
		var ts_path: String = str(resolved["tileset"])
		if not ts_cache.has(ts_path):
			ts_cache[ts_path] = load(ts_path) as TileSet
		var ts: TileSet = ts_cache[ts_path]
		if ts == null or ts.get_source(int(resolved["source_id"])) == null:
			resolve_fail.append(str(tile2.get("tile_id", "")))
			continue
		var source: TileSetSource = ts.get_source(int(resolved["source_id"]))
		if not (source is TileSetAtlasSource):
			resolve_fail.append(str(tile2.get("tile_id", "")))
			continue
		var atlas: TileSetAtlasSource = source as TileSetAtlasSource
		var coords: Vector2i = resolved["atlas"]
		if not atlas.has_tile(coords):
			resolve_fail.append(str(tile2.get("tile_id", "")))
			continue
		var tile_data: TileData = atlas.get_tile_data(coords, int(resolved["alternative"]))
		if tile_data == null:
			resolve_fail.append(str(tile2.get("tile_id", "")))
			continue
		var expected: Dictionary = _recompute_flags(ts, tile_data, atlas, coords)
		var stored: Dictionary = tile2.get("flags", {})
		for key: String in ["solid", "bullet_block", "occlude", "water", "animated"]:
			if bool(stored.get(key, false)) != bool(expected.get(key, false)):
				flag_fail.append("%s.%s" % [str(tile2.get("tile_id", "")), key])
				break
	_check(resolve_fail.is_empty(), "全部 tile_id 可解析到源图块（失败 %d）" % resolve_fail.size())
	_check(revision_fail == 0, "全部 revision 与目录一致")
	_check(flag_fail.is_empty(), "挡人/挡弹/遮光/水域/动画标记与源重算一致（不一致 %d）" % flag_fail.size())

	# 定义数覆盖：逐 TileSet 重算非动画帧定义数，与目录 origins 数比对
	var origin_counts: Dictionary = {}
	for entry3: Variant in tiles:
		for origin: Variant in (entry3 as Dictionary).get("origins", []):
			var ts_part: String = str(origin).split("|")[0]
			origin_counts[ts_part] = int(origin_counts.get(ts_part, 0)) + 1
	var coverage_fail: Array[String] = []
	for ts_path2: Variant in (doc.get("tilesets", []) as Array):
		var path: String = str(ts_path2)
		var expected_count: int = _expected_definitions(load(path) as TileSet)
		var actual_count: int = int(origin_counts.get(path, 0))
		if expected_count != actual_count:
			coverage_fail.append("%s 期望 %d 实际 %d" % [path.get_file(), expected_count, actual_count])
	_check(coverage_fail.is_empty(), "每个 TileSet 的已定义图块全部入目录（不符 %d）" % coverage_fail.size())
	for detail: String in coverage_fail.slice(0, 5):
		print("       ", detail)

	# 功能标记不混入美术库
	var functional_leak: Array[String] = []
	for ts_path3: Variant in (doc.get("tilesets", []) as Array):
		if "no_spawn" in str(ts_path3):
			functional_leak.append(str(ts_path3))
	_check(functional_leak.is_empty(), "禁刷怪等功能标记 TileSet 未进入画笔目录")

	# 同像异语义真实反例：安全屋指路标识 (0,0)
	var case_a: Dictionary = _find_sign_tile(tiles, "Map0031_upper_tileset")
	var case_b: Dictionary = _find_sign_tile(tiles, "Map0136_upper_tileset")
	_check(not case_a.is_empty() and not case_b.is_empty(), "两处安全屋路牌图块都在目录中")
	if not case_a.is_empty() and not case_b.is_empty():
		_check(str(case_a["tile_id"]) != str(case_b["tile_id"]), "同像不同碰撞/遮光未被合并")
		_check(bool((case_a["flags"] as Dictionary).get("solid", false)) != bool((case_b["flags"] as Dictionary).get("solid", false)), "两者挡人语义保持不同")
		_check(str(case_a.get("visual_id", "")) == str(case_b.get("visual_id", "")), "两者仍归入同一视觉组（供调色板显示变体）")

	# 采集范围与来源清单一致
	var sources: Dictionary = _read_json(SOURCES_PATH)
	var include_set: Dictionary = {}
	for entry4: Variant in sources.get("include", []):
		include_set[str((entry4 as Dictionary).get("scene", ""))] = true
	var catalog_maps: Dictionary = {}
	for map_doc: Variant in (doc.get("maps", []) as Array):
		catalog_maps[str((map_doc as Dictionary).get("scene", ""))] = true
	var map_missing: int = 0
	for scene: Variant in include_set:
		if not catalog_maps.has(scene):
			map_missing += 1
	_check(map_missing == 0, "来源清单中的地图全部进入目录（缺失 %d）" % map_missing)
	_check(include_set.size() == catalog_maps.size(), "目录地图数与来源清单一致")

	# 别名可解析
	var alias_fail: int = 0
	for entry5: Variant in tiles:
		for alias: Variant in (entry5 as Dictionary).get("aliases", []):
			if TILE_CATALOG.canonical_id(str(alias)).is_empty():
				alias_fail += 1
	_check(alias_fail == 0, "全部别名可解析到当前 tile_id（失败 %d）" % alias_fail)

	# 缺失引用必须被拒绝，而不是静默回退
	var missing: Array[Dictionary] = TILE_CATALOG.validate_refs([
		{"tile_id": "t_does_not_exist", "revision": 1},
		{"tile_id": str(tiles[0].get("tile_id", "")), "revision": 9999},
	])
	_check(missing.size() == 2, "未知 tile_id / 错 revision 被拒绝")

	print("[catalog-check] %d 项检查，失败 %d 项" % [_checks, _fails])
	quit(0 if _fails == 0 else 1)


## 找“安全屋指路标识.png”(0,0) 的条目：按纹理路径而非固定 source_id，避免作者重排源后误判。
func _find_sign_tile(tiles: Array, tileset_stem: String) -> Dictionary:
	for entry: Variant in tiles:
		var tile: Dictionary = entry
		var texture_path: String = str((tile.get("display", {}) as Dictionary).get("texture_path", ""))
		if not texture_path.ends_with("安全屋指路标识.png"):
			continue
		var atlas: Array = (tile.get("primary", {}) as Dictionary).get("atlas", [])
		if atlas.size() != 2 or int(atlas[0]) != 0 or int(atlas[1]) != 0:
			continue
		for origin: Variant in tile.get("origins", []):
			if tileset_stem in str(origin):
				return tile
	return {}


func _read_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if parsed is Dictionary else {}


func _recompute_flags(ts: TileSet, tile_data: TileData, atlas: TileSetAtlasSource, coords: Vector2i) -> Dictionary:
	var solid: bool = false
	var bullet: bool = false
	for layer: int in ts.get_physics_layers_count():
		if tile_data.get_collision_polygons_count(layer) <= 0:
			continue
		var bits: int = ts.get_physics_layer_collision_layer(layer)
		if bits & SOLID_BIT:
			solid = true
		if bits & BULLET_BIT:
			bullet = true
	var occlude: bool = false
	for layer2: int in ts.get_occlusion_layers_count():
		if tile_data.get_occluder_polygons_count(layer2) > 0:
			occlude = true
	var water: bool = false
	if ts.has_custom_data_layer_by_name("is_water"):
		water = bool(tile_data.get_custom_data("is_water"))
	return {
		"solid": solid,
		"bullet_block": bullet,
		"occlude": occlude,
		"water": water,
		"animated": atlas.get_tile_animation_frames_count(coords) > 1,
	}


## 与构建器同规则的“应入目录定义数”：跳过动画附属帧，包含全部 alternative。
func _expected_definitions(ts: TileSet) -> int:
	if ts == null:
		return 0
	var frames: Dictionary = {}
	for i: int in ts.get_source_count():
		var source: TileSetSource = ts.get_source(ts.get_source_id(i))
		if not (source is TileSetAtlasSource):
			continue
		var atlas: TileSetAtlasSource = source as TileSetAtlasSource
		var stride: Vector2i = atlas.texture_region_size + atlas.separation
		for t: int in atlas.get_tiles_count():
			var coords: Vector2i = atlas.get_tile_id(t)
			var count: int = atlas.get_tile_animation_frames_count(coords)
			if count <= 1:
				continue
			for f: int in range(1, count):
				var rect: Rect2i = atlas.get_tile_texture_region(coords, f)
				var offset: Vector2i = rect.position - atlas.margins
				var frame_coords := Vector2i(int(round(float(offset.x) / float(stride.x))), int(round(float(offset.y) / float(stride.y))))
				frames["%d|%d,%d" % [ts.get_source_id(i), frame_coords.x, frame_coords.y]] = true
	var total: int = 0
	for i2: int in ts.get_source_count():
		var sid: int = ts.get_source_id(i2)
		var source2: TileSetSource = ts.get_source(sid)
		if not (source2 is TileSetAtlasSource):
			continue
		var atlas2: TileSetAtlasSource = source2 as TileSetAtlasSource
		for t2: int in atlas2.get_tiles_count():
			var coords2: Vector2i = atlas2.get_tile_id(t2)
			if frames.has("%d|%d,%d" % [sid, coords2.x, coords2.y]):
				continue
			total += 1
			for a: int in atlas2.get_alternative_tiles_count(coords2):
				if atlas2.get_alternative_tile_id(coords2, a) != 0:
					total += 1
	return total
