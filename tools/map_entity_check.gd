extends SceneTree

## 工坊地图实体 schema + 受控工厂 + 构建/装载交叉引用 验收
## 只写 user:// 下的临时目录，不触碰玩家存档、模组目录与工程资源。
## 运行：Godot --headless --path <项目> --script res://tools/map_entity_check.gd
##
## 覆盖：spawn_zone / teleport 正反例（未知类型/未知属性/必填/值域/地图键/入口 ID/父级/坐标）、
##      eid 唯一与格式、工厂字段映射与格中心换算、构建器入树父级与失败释放、
##      内容装载器的跨图传送目标与入口引用校验。

const MAP_DOC = preload("res://script/map/map_doc.gd")
const MAP_ENTITY_FACTORY = preload("res://script/map/map_entity_factory.gd")
const MAP_DOC_BUILDER = preload("res://script/map/map_doc_builder.gd")
const MOD_CONTENT_LOADER = preload("res://script/mod/mod_content_loader.gd")
const MOD_REGISTRY = preload("res://script/mod/mod_registry.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")

const TEST_MOD := "test.entities"
const ROOM := "room"
const HALL := "hall"
const OTHER_MOD := "other.mod"

var _checks: int = 0
var _fails: int = 0
var _root: String = ""
var _air: Dictionary = {}


func _init() -> void:
	_run.call_deferred()


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
	print("[%s] %s" % ["PASS" if ok else "FAIL", label])


func _run() -> void:
	await process_frame
	_root = "user://map_entity_test_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(_root)
	TILE_CATALOG.clear_cache()
	_check(not TILE_CATALOG.load_catalog().is_empty(), "工具：图块目录可加载")
	_pick_tile()
	_check(not _air.is_empty(), "工具：目录中存在可用空地图块")
	if _air.is_empty():
		_finish()
		return

	_test_validate()
	_test_factory()
	_test_builder()
	_test_loader_refs()
	_rmrf(_root)
	_finish()


# ═══════════════════════════════════════
# schema 校验
# ═══════════════════════════════════════

func _test_validate() -> void:
	_check(bool(MAP_DOC.validate(_doc_with([_zone()])).get("ok", false)), "校验：spawn_zone 最小文档通过")
	_check(bool(MAP_DOC.validate(_doc_with([_teleport()])).get("ok", false)), "校验：teleport 最小文档通过")

	var partial_zone: Dictionary = {"eid": "z1", "type": "spawn_zone", "x": 1, "y": 1, "parent": "actors"}
	_check(bool(MAP_DOC.validate(_doc_with([partial_zone])).get("ok", false)), "校验：spawn_zone 可省略全部可选属性")

	var unknown_type: Dictionary = {"eid": "x1", "type": "oil_barrel", "x": 0, "y": 0}
	_check(_has(_validate_entities_only([unknown_type]), "entity_unsupported"), "校验：未开放类型被拒绝")

	var unknown_prop: Dictionary = _zone()
	unknown_prop["props"] = {"zone_size": [64, 64], "max_alive": 9}
	_check(_has(_validate_entities_only([unknown_prop]), "entity_prop_unknown"), "校验：未知属性被拒绝")

	var missing_target: Dictionary = {"eid": "tp1", "type": "teleport", "x": 0, "y": 0, "props": {}}
	_check(_has(_validate_entities_only([missing_target]), "entity_prop_missing"), "校验：teleport 缺目标地图被拒绝")

	var bad_key: Dictionary = _teleport()
	bad_key["props"]["target_map_key"] = "MOD://Bad/Map"
	_check(_has(_validate_entities_only([bad_key]), "entity_prop_map_key"), "校验：非法地图键被拒绝")

	var l3dmap_target: Dictionary = _teleport()
	l3dmap_target["props"]["target_map_key"] = "res://scene/maps/room.l3dmap"
	_check(_has(_validate_entities_only([l3dmap_target]), "entity_prop_map_key"), "校验：基础键不能是 .l3dmap")

	var other_mod: Dictionary = _teleport()
	other_mod["props"]["target_map_key"] = "mod://%s/%s" % [OTHER_MOD, HALL]
	var other_result: Dictionary = MAP_DOC.validate(_doc_with([other_mod]), {"expected_mod_id": TEST_MOD})
	_check(_has(other_result, "entity_prop_map_key"), "校验：不能跨模组传送")

	var outside_maps: Dictionary = _teleport()
	outside_maps["props"]["target_map_key"] = "res://script/player.gd"
	_check(_has(_validate_entities_only([outside_maps]), "entity_prop_map_key"), "校验：基础目标必须在 scene/maps 下")

	var base_target: Dictionary = _teleport()
	base_target["props"]["target_map_key"] = "res://scene/maps/突袭-第一关-街道.tscn"
	_check(bool(MAP_DOC.validate(_doc_with([base_target])).get("ok", false)), "校验：合法基础地图目标通过")

	var bad_size: Dictionary = _zone()
	bad_size["props"]["zone_size"] = [64]
	_check(_has(_validate_entities_only([bad_size]), "entity_prop_type"), "校验：zone_size 必须是 [x, y]")

	var range_size: Dictionary = _zone()
	range_size["props"]["zone_size"] = [4, 64]
	_check(_has(_validate_entities_only([range_size]), "entity_prop_range"), "校验：zone_size 超下限被拒绝")

	var negative_spawns: Dictionary = _zone()
	negative_spawns["props"]["max_spawns"] = -1
	_check(_has(_validate_entities_only([negative_spawns]), "entity_prop_range"), "校验：max_spawns 负数被拒绝")

	var bad_mode: Dictionary = _teleport()
	bad_mode["props"]["interaction_mode"] = 7
	_check(_has(_validate_entities_only([bad_mode]), "entity_prop_range"), "校验：interaction_mode 超范围被拒绝")

	var bad_arrival: Dictionary = _teleport()
	bad_arrival["props"]["target_arrival_id"] = "West"
	_check(_has(_validate_entities_only([bad_arrival]), "entity_prop_id"), "校验：入口 ID 必须是小写标识符")

	var empty_arrival: Dictionary = _teleport()
	empty_arrival["props"]["target_arrival_id"] = ""
	_check(bool(MAP_DOC.validate(_doc_with([empty_arrival])).get("ok", false)), "校验：空入口 ID 表示默认出生点")

	var bad_eid: Dictionary = _zone()
	bad_eid["eid"] = "Zone-A"
	_check(_has(_validate_entities_only([bad_eid]), "entity_eid_invalid"), "校验：eid 必须是小写标识符")

	var duplicate: Array = [_zone(), _zone()]
	_check(_has(_validate_entities_only(duplicate), "entity_eid_duplicate"), "校验：eid 重复被拒绝")

	var out_of_bounds: Dictionary = _zone()
	out_of_bounds["x"] = 99
	_check(_has(_validate_entities_only([out_of_bounds]), "field_range"), "校验：实体坐标超出地图范围被拒绝")

	var bad_parent: Dictionary = _zone()
	bad_parent["parent"] = "ui"
	_check(_has(_validate_entities_only([bad_parent]), "entity_parent_invalid"), "校验：父级只能是 map/actors")

	var props_not_object: Dictionary = _zone()
	props_not_object["props"] = [1, 2]
	_check(_has(_validate_entities_only([props_not_object]), "entity_props_type"), "校验：props 必须是对象")

	var bad_bool: Dictionary = _zone()
	bad_bool["props"]["enabled"] = 1
	_check(_has(_validate_entities_only([bad_bool]), "entity_prop_type"), "校验：布尔属性不接受整数")

	var interp_minmax: Dictionary = _zone()
	interp_minmax["props"]["ambient_spawn_interval_min"] = 30.0
	interp_minmax["props"]["ambient_spawn_interval_max"] = 10.0
	## 单项都合法；这是作者意图错误，不在 schema 层强制，文档记录为待补断言。
	_check(bool(MAP_DOC.validate(_doc_with([interp_minmax])).get("ok", false)),
		"校验：区间倒置目前只做值域校验（记录为已知缺口）")

	var summary: Dictionary = MAP_DOC.validate(_doc_with([_zone(), _teleport()]))
	_check(int((summary.get("summary", {}) as Dictionary).get("entities", 0)) == 2, "校验：summary 统计实体数量")


# ═══════════════════════════════════════
# 受控工厂
# ═══════════════════════════════════════

func _test_factory() -> void:
	var zone_result: Dictionary = MAP_ENTITY_FACTORY.create(_zone())
	_check(bool(zone_result.get("ok", false)), "工厂：spawn_zone 创建成功")
	var zone: Node = zone_result.get("node", null) as Node
	if zone != null:
		_check(zone.name == "spawn_zone_a", "工厂：节点名取自 eid")
		_check(zone.get_parent() == null, "工厂：返回未入树节点")
		_check(zone.position == MAP_DOC.cell_to_px(1, 1), "工厂：位置按格中心换算")
		_check(zone.get("zone_size") == Vector2(96, 64), "工厂：zone_size 映射为 Vector2")
		_check(int(zone.get("max_spawns")) == 4, "工厂：整数属性映射")
		_check(abs(float(zone.get("ambient_spawn_interval_min")) - 6.5) < 0.001, "工厂：浮点属性映射")
		_check(bool(zone.get("enabled")) == false, "工厂：布尔属性映射")
		zone.free()

	var default_zone: Dictionary = {"eid": "z_default", "type": "spawn_zone", "x": 0, "y": 0}
	var default_result: Dictionary = MAP_ENTITY_FACTORY.create(default_zone)
	var default_node: Node = default_result.get("node", null) as Node
	if default_node != null:
		_check(default_node.get("zone_size") == Vector2(64, 64), "工厂：缺失属性用 schema 默认值")
		default_node.free()

	var tp_result: Dictionary = MAP_ENTITY_FACTORY.create(_teleport())
	_check(bool(tp_result.get("ok", false)), "工厂：teleport 创建成功")
	var tp: Node = tp_result.get("node", null) as Node
	if tp != null:
		_check(str(tp.get("target_scene")) == "mod://%s/%s" % [TEST_MOD, HALL], "工厂：目标地图键写入 target_scene")
		_check(str(tp.get("target_arrival_id")) == "entry", "工厂：入口 ID 映射")
		_check(bool(tp.get("use_target_arrival_position")) == true, "工厂：坐标优先开关映射")
		_check(tp.get("target_arrival_position") == Vector2(320, 160), "工厂：目标坐标映射为 Vector2")
		_check(int(tp.get("interaction_mode")) == 1, "工厂：互动方式映射")
		_check(str(tp.get("interact_label")) == "进入大厅", "工厂：提示文字映射")
		_check(bool(tp.get("animated")) == false, "工厂：本版不开放作者贴图，关掉踏步动画")
		_check(tp.get_parent() == null, "工厂：传送点同样未入树")
		tp.free()

	var bad_type: Dictionary = MAP_ENTITY_FACTORY.create({"eid": "x", "type": "unknown", "x": 0, "y": 0})
	_check(not bool(bad_type.get("ok", true)), "工厂：未知类型拒绝创建")
	_check(str(((bad_type.get("errors", []) as Array)[0] as Dictionary).get("code", "")) == "entity_unsupported",
		"工厂：未知类型给出明确 code")

	var no_eid: Dictionary = MAP_ENTITY_FACTORY.create({"eid": "", "type": "spawn_zone", "x": 0, "y": 0})
	_check(not bool(no_eid.get("ok", true)), "工厂：缺 eid 拒绝创建")


# ═══════════════════════════════════════
# 构建器
# ═══════════════════════════════════════

func _test_builder() -> void:
	var orphans_before: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var built: Dictionary = MAP_DOC_BUILDER.build(_doc_with([_zone(), _teleport()]), {"map_key": "mod://%s/%s" % [TEST_MOD, ROOM]})
	_check(bool(built.get("ok", false)), "构建：含实体的文档构建成功")
	var map: Node = built.get("map", null) as Node
	if map != null:
		var zone: Node = map.find_child("spawn_zone_a", true, false)
		var tp: Node = map.find_child("teleport_hall", true, false)
		_check(zone != null and zone.get_parent().name == "DecorLayer", "构建：parent=actors 的实体进角色容器")
		_check(tp != null, "构建：传送点存在于构建图")
		if tp != null:
			_check(tp.get_parent() == map, "构建：parent=map 的实体挂在图根")
		_check(map.get_meta("map_label", "") == "实体测试", "构建：文档名写入 meta")
		map.free()
	_check(int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) <= orphans_before,
		"构建：拆图后孤儿节点不增加")

	var invalid: Dictionary = _doc_with([_zone()])
	invalid["entities"][0]["x"] = 99
	var failed: Dictionary = MAP_DOC_BUILDER.build(invalid, {})
	_check(not bool(failed.get("ok", true)), "构建：校验失败直接返回错误")
	_check(failed.get("map", null) == null, "构建：失败不返回半成品图")
	_check(int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) <= orphans_before,
		"构建：失败路径不泄漏节点")


# ═══════════════════════════════════════
# 内容装载器的跨图引用
# ═══════════════════════════════════════

func _test_loader_refs() -> void:
	var ok_dir: String = _write_pack("ok", [ROOM, HALL], "mod://%s/%s" % [TEST_MOD, HALL], "entry")
	var ok_result: Dictionary = _load_pack(ok_dir)
	_check(bool(ok_result.get("ok", false)), "装载：包内跨图传送目标与入口都存在时通过")

	var missing_map_dir: String = _write_pack("missing_map", [ROOM], "mod://%s/ghost" % TEST_MOD, "")
	var missing_result: Dictionary = _load_pack(missing_map_dir)
	_check(not bool(missing_result.get("ok", true)), "装载：目标地图未随包提供被拒绝")
	_check(_text_has(missing_result, "传送目标地图未随包提供"), "装载：报错说明缺失的地图")

	var bad_arrival_dir: String = _write_pack("bad_arrival", [ROOM, HALL], "mod://%s/%s" % [TEST_MOD, HALL], "west")
	var bad_arrival: Dictionary = _load_pack(bad_arrival_dir)
	_check(not bool(bad_arrival.get("ok", true)), "装载：目标入口不存在被拒绝")
	_check(_text_has(bad_arrival, "目标入口不存在"), "装载：报错说明缺失的入口")

	var base_dir: String = _write_pack("base_ref", [ROOM], "res://scene/maps/突袭-第一关-街道.tscn", "")
	var base_result: Dictionary = _load_pack(base_dir)
	_check(bool(base_result.get("ok", false)), "装载：基础地图目标不要求随包提供")


# ═══════════════════════════════════════
# 夹具
# ═══════════════════════════════════════

func _zone() -> Dictionary:
	return {
		"eid": "spawn_zone_a",
		"type": "spawn_zone",
		"x": 1,
		"y": 1,
		"parent": "actors",
		"props": {
			"zone_size": [96, 64],
			"zone_type": 1,
			"enabled": false,
			"max_spawns": 4,
			"ambient_budget": 3,
			"ambient_spawn_interval_min": 6.5,
			"ambient_spawn_interval_max": 12.0,
			"facing": 2,
			"random_facing": true,
		},
	}


func _teleport() -> Dictionary:
	return {
		"eid": "teleport_hall",
		"type": "teleport",
		"x": 2,
		"y": 1,
		"parent": "map",
		"props": {
			"target_map_key": "mod://%s/%s" % [TEST_MOD, HALL],
			"target_arrival_id": "entry",
			"use_target_arrival_position": true,
			"target_position": [320, 160],
			"capture_checkpoint": false,
			"interaction_mode": 1,
			"interact_label": "进入大厅",
		},
	}


func _doc_with(entities: Array) -> Dictionary:
	var catalog: Dictionary = TILE_CATALOG.load_catalog()
	return {
		"format": "l3dmap",
		"format_version": 1,
		"id": "%s:%s" % [TEST_MOD, ROOM],
		"name": "实体测试",
		"size": {"w": 4, "h": 3},
		"tile_size": 32,
		"tile_catalog": {
			"catalog_id": str(catalog.get("catalog_id", "")),
			"catalog_version": TILE_CATALOG.catalog_version(),
			"catalog_hash": TILE_CATALOG.catalog_hash(),
		},
		"cell_palette": [{"tile_id": str(_air.get("tile_id", "")), "revision": int(_air.get("revision", 0))}],
		"layers": [
			{"lid": "ground", "role": "ground", "parent": "map", "encoding": "raw", "data": _blank_cells(4 * 3)},
		],
		"actor_container": {"cid": "decor", "parent": "map", "name": "DecorLayer", "y_sort": true},
		"player_spawn": {"x": 0, "y": 0},
		"entities": entities,
	}


func _validate_entities_only(entities: Array) -> Dictionary:
	return MAP_DOC.validate(_doc_with(entities))


func _blank_cells(count: int) -> Array:
	var out: Array = []
	for _i: int in count:
		out.append(0)
	return out


## 写一个模组内容目录：maps/room.l3dmap 固定，hall.l3dmap 可选；
## room 里放一条指向 target 的传送点（arrival 为空则该属性省略）。
func _write_pack(tag: String, maps: Array, target: String, arrival: String) -> String:
	var dir: String = _root.path_join(tag)
	DirAccess.make_dir_recursive_absolute(dir.path_join("maps"))
	var files: Array = []
	for map_id: String in maps:
		var doc: Dictionary = _doc_with([])
		doc["id"] = "%s:%s" % [TEST_MOD, map_id]
		doc["name"] = map_id
		if map_id == ROOM:
			var tp: Dictionary = _teleport()
			tp["props"]["target_map_key"] = target
			if arrival.is_empty():
				tp["props"].erase("target_arrival_id")
			else:
				tp["props"]["target_arrival_id"] = arrival
			doc["entities"] = [tp]
		if map_id == HALL:
			doc["arrival_points"] = [{"arrival_id": "entry", "x": 1, "y": 1}]
		var rel: String = "maps/%s.l3dmap" % map_id
		var text: String = JSON.stringify(doc, "\t")
		var path: String = dir.path_join(rel)
		var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
		file.store_string(text)
		file.close()
		files.append({"path": rel, "size": text.to_utf8_buffer().size(), "role": "runtime"})
	var entry: Dictionary = {
		"id": TEST_MOD,
		"dir": dir,
		"version": "1.0.0",
		"manifest": {
			"content": {"maps": files.map(func(f): return str(f["path"])), "campaigns": []},
			"files": files,
		},
	}
	var entry_path: String = dir.path_join("entry.json")
	var entry_file: FileAccess = FileAccess.open(entry_path, FileAccess.WRITE)
	entry_file.store_string(JSON.stringify(entry))
	entry_file.close()
	return entry_path


func _load_pack(entry_path: String) -> Dictionary:
	var entry: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(entry_path))
	var registry: RefCounted = MOD_REGISTRY.new()
	var loader: RefCounted = MOD_CONTENT_LOADER.new()
	registry.begin_mod(TEST_MOD)
	var result: Dictionary = loader.load_mod(entry, registry)
	if bool(result.get("ok", false)):
		registry.commit_mod()
	else:
		registry.abort_mod("测试失败")
	return result


func _text_has(result: Dictionary, text: String) -> bool:
	for item: Variant in result.get("errors", []):
		if str(item).contains(text):
			return true
	return false


func _has(result: Dictionary, code: String) -> bool:
	for item: Variant in result.get("errors", []):
		if item is Dictionary and str((item as Dictionary).get("code", "")) == code:
			return true
	return false


func _pick_tile() -> void:
	for entry: Variant in TILE_CATALOG.all_tiles():
		var tile: Dictionary = entry
		if bool((tile.get("flags", {}) as Dictionary).get("solid", false)):
			continue
		if int(tile.get("revision", 0)) < 1:
			continue
		if int((tile.get("primary", {}) as Dictionary).get("alternative", 0)) != 0:
			continue
		_air = tile
		return


func _rmrf(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	var dir: DirAccess = DirAccess.open(path)
	if dir == null:
		return
	for file_name: String in dir.get_files():
		DirAccess.remove_absolute(path.path_join(file_name))
	for sub: String in dir.get_directories():
		_rmrf(path.path_join(sub))
	DirAccess.remove_absolute(path)


func _finish() -> void:
	print("MAP_ENTITY_CHECK: %d checks / %d failed" % [_checks, _fails])
	quit(0 if _fails == 0 else 1)
