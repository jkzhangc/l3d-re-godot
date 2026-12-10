extends SceneTree

## M1 第三片验收：MapKey / `.l3dmap` 校验 / 受控 TileSet / 离树构建 / 路由门控
## 只读写 user:// 下的临时目录，不触碰战役资源、玩家存档与项目配置。
## 运行：Godot --headless --path <项目> --script res://tools/map_doc_check.gd
##
## 覆盖：键格式与非法片段、文档字段白名单与值域、调色板引用与 revision、
##      图层 raw/RLE 解码长度与溢出、出生/入口/相机/附加层边界、
##      受控 TileSet 复制碰撞与遮挡且不污染源资源、变换走备选图块、
##      离树构建的落点/容器/相机绑定、失败不留孤儿节点、路由对未启用模组的门控。

const MAP_KEY = preload("res://script/map/map_key.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const MAP_TILESET = preload("res://script/map/map_tileset_builder.gd")
const MAP_DOC_BUILDER = preload("res://script/map/map_doc_builder.gd")
const MAP_ROUTER = preload("res://script/map/map_router.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")
const CONTEXT = preload("res://script/map/map_context.gd")
const GAME_SESSION = preload("res://script/flow/game_session.gd")
const LOCATOR = preload("res://script/map/map_locator.gd")

const TEST_MOD := "test.mod"
const TEST_MAP := "room"


class FakeService extends RefCounted:
	var ids: Array = []
	var entries: Dictionary = {}

	func order() -> Array:
		return ids

	func entry(mod_id: String) -> Dictionary:
		return entries.get(mod_id, {})


var _checks: int = 0
var _fails: int = 0
var _solid: Dictionary = {}
var _air: Dictionary = {}
var _tmp: String = ""


func _init() -> void:
	_run.call_deferred()


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
	print("[%s] %s" % ["PASS" if ok else "FAIL", label])


func _run() -> void:
	await process_frame
	var orphans_before: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	TILE_CATALOG.clear_cache()
	var catalog: Dictionary = TILE_CATALOG.load_catalog()
	_check(not catalog.is_empty(), "语义图块目录可加载")
	if catalog.is_empty():
		_finish()
		return
	_pick_tiles()
	_check(not _solid.is_empty() and not _air.is_empty(), "目录中存在可用实心/空地图块")
	if _solid.is_empty() or _air.is_empty():
		_finish()
		return

	_test_map_key()
	_test_nul_escape_guard()
	_test_validate()
	_test_tileset_builder()
	_test_builder()
	_test_router()
	await _test_live_mount()
	_test_orphans(orphans_before)
	_finish()


# ── 用例 ────────────────────────────────────────────────


func _test_map_key() -> void:
	var base: Dictionary = MAP_KEY.parse("res://scene/maps/Map0027_lower.tscn")
	_check(bool(base.get("ok", false)) and str(base.get("kind", "")) == "base", "MapKey：基础场景路径解析为 base")
	_check(bool(MAP_KEY.parse("res://scene/maps/a.l3dmap").get("ok", false)) == false, "MapKey：运行时文档不能冒充基础地图")
	_check(bool(MAP_KEY.parse("res://scene/maps/../secret.tscn").get("ok", false)) == false, "MapKey：基础路径拒绝 ..")
	_check(bool(MAP_KEY.parse("").get("ok", false)) == false, "MapKey：空键拒绝")
	_check(str(MAP_KEY.parse("").get("reason", "")) != "", "MapKey：拒绝时给出原因")

	var mod_key: String = MAP_KEY.make_mod(TEST_MOD, TEST_MAP)
	_check(mod_key == "mod://test.mod/room", "MapKey：拼装模组键")
	var mod: Dictionary = MAP_KEY.parse(mod_key)
	_check(bool(mod.get("ok", false)) and str(mod.get("mod_id", "")) == TEST_MOD and str(mod.get("map_id", "")) == TEST_MAP,
		"MapKey：解析模组键命名空间与本地 ID")
	_check(MAP_KEY.is_mod(mod_key) and not MAP_KEY.is_base(mod_key), "MapKey：is_mod/is_base 判别")
	_check(bool(MAP_KEY.parse("mod://test.mod/room").get("ok", false)) == true, "MapKey：合法键复检")
	_check(bool(MAP_KEY.parse("mod://Test.Mod/room").get("ok", false)) == false, "MapKey：模组 ID 拒绝大写")
	_check(bool(MAP_KEY.parse("mod://test.mod").get("ok", false)) == false, "MapKey：缺少地图 ID 拒绝")
	_check(bool(MAP_KEY.parse("mod://test.mod/room/extra").get("ok", false)) == false, "MapKey：多级路径拒绝")
	_check(bool(MAP_KEY.parse("mod://test.mod/ro..om").get("ok", false)) == false, "MapKey：模组键拒绝 ..")
	_check(bool(MAP_KEY.parse("mod://test.mod/room\\x").get("ok", false)) == false, "MapKey：模组键拒绝反斜杠")
	_check(MAP_KEY.parse("res://" + "a".repeat(300) + ".tscn").get("ok", false) == false, "MapKey：超长键拒绝")
	_check(MAP_KEY.make_mod(TEST_MOD, "Room_1") == "", "MapKey：非法本地 ID 拼装为空串")


func _test_validate() -> void:
	var good: Dictionary = _make_doc()
	var ok: Dictionary = MAP_DOC.validate(good)
	_check(bool(ok.get("ok", false)), "文档：最小合法文档通过（%s）" % MAP_DOC.join_errors(ok.get("errors", [])))
	_check(int((ok.get("summary", {}) as Dictionary).get("layers", 0)) == 1, "文档：摘要统计图层数")
	_check(int((ok.get("summary", {}) as Dictionary).get("cells", 0)) == 6, "文档：摘要按整图估算格数")

	_check(_has(_validate_with("format", "l3dmap2"), "format_unknown"), "文档：format 必须是 l3dmap")
	_check(_has(_validate_with("format_version", 2), "format_version_unsupported"), "文档：拒绝未支持的 format_version")
	_check(_has(_validate_with("tile_size", 16), "tile_size_unsupported"), "文档：拒绝非 32px 格")
	_check(_has(_validate_with("bogus", 1), "unknown_field"), "文档：未知字段拒绝")
	_check(_has(_validate_with("tile_catalog", {"catalog_id": "x", "catalog_version": "1", "catalog_hash": "0".repeat(64)}),
		"tile_catalog_mismatch"), "文档：目录哈希不一致拒绝")

	var bad_tile: Dictionary = _make_doc()
	(bad_tile["cell_palette"] as Array)[1] = {"tile_id": "t_0000000000000000", "revision": 1}
	_check(_has(MAP_DOC.validate(bad_tile), "palette_unknown_tile"), "文档：调色板引用未知 tile_id 拒绝")

	var bad_rev: Dictionary = _make_doc()
	var rev: int = int(_rev(_air)) + 1
	(bad_rev["cell_palette"] as Array)[1] = {"tile_id": _id(_air), "revision": rev}
	_check(_has(MAP_DOC.validate(bad_rev), "palette_revision_mismatch"), "文档：调色板 revision 不一致拒绝")

	var dup_lid: Dictionary = _make_doc()
	(dup_lid["layers"] as Array).append({"lid": "ground", "role": "decor", "parent": "map", "encoding": "raw", "data": _blank_cells()})
	_check(_has(MAP_DOC.validate(dup_lid), "layer_lid_duplicate"), "文档：重复图层 lid 拒绝")

	var short_raw: Dictionary = _make_doc()
	((short_raw["layers"] as Array)[0] as Dictionary)["data"] = [0, 1]
	_check(_has(MAP_DOC.validate(short_raw), "data_length_mismatch"), "文档：raw 长度不符拒绝")

	var range_raw: Dictionary = _make_doc()
	((range_raw["layers"] as Array)[0] as Dictionary)["data"] = [0, 5, 1, 1, 1, 1]
	_check(_has(MAP_DOC.validate(range_raw), "data_out_of_range"), "文档：raw 引用越界拒绝")

	var rle_doc: Dictionary = _make_doc()
	((rle_doc["layers"] as Array)[0] as Dictionary)["encoding"] = "rle"
	((rle_doc["layers"] as Array)[0] as Dictionary)["data"] = _encode_rle([0, 1, 1, 1, 1, 1])
	_check(bool(MAP_DOC.validate(rle_doc).get("ok", false)), "文档：RLE 图层通过校验")
	var decoded: Dictionary = MAP_DOC.decode_block({"encoding": "rle", "data": _encode_rle([0, 1, 1, 1, 1, 1])}, 6, 1)
	_check(bool(decoded.get("ok", false)) and Array(decoded["cells"]) == [0, 1, 1, 1, 1, 1], "文档：RLE 展开与输入一致")

	var rle_short: Dictionary = _make_doc()
	((rle_short["layers"] as Array)[0] as Dictionary)["encoding"] = "rle"
	((rle_short["layers"] as Array)[0] as Dictionary)["data"] = _encode_rle([1, 1, 1, 1, 1])
	_check(_has(MAP_DOC.validate(rle_short), "rle_short"), "文档：RLE 展开不足拒绝")

	var rle_bad: Dictionary = _make_doc()
	((rle_bad["layers"] as Array)[0] as Dictionary)["encoding"] = "rle"
	((rle_bad["layers"] as Array)[0] as Dictionary)["data"] = "AAAA"
	_check(_has(MAP_DOC.validate(rle_bad), "rle_bad_base64"), "文档：RLE 非 8 字节整块拒绝")

	_check(_has(_validate_with("entities", [{"eid": "e1", "type": "enemy", "x": 0, "y": 0, "parent": "actors"}]),
		"entity_unsupported"), "文档：未开放实体类型拒绝")
	_check(_has(_validate_with("player_spawn", {"x": 99, "y": 0}), "field_range"), "文档：出生格越界拒绝")

	var spawn_edge: Dictionary = _make_doc()
	(spawn_edge["player_spawn"] as Dictionary)["y"] = 1
	_check(bool(MAP_DOC.validate(spawn_edge).get("ok", false)), "文档：出生格贴边合法")

	_check(_has(_validate_with("arrival_points", [{"arrival_id": "a", "x": 0, "y": 0}, {"arrival_id": "a", "x": 1, "y": 0}]),
		"arrival_id_duplicate"), "文档：重复入口 ID 拒绝")
	_check(_has(_validate_with("camera", {"zoom": [2, 2], "bound_layers": ["nope"]}), "camera_bound_layer_unknown"),
		"文档：相机绑定未知图层拒绝")
	_check(_has(_validate_with("director", {"config": {"wave": 1}}), "director_config_unsupported"),
		"文档：作者导演配置拒绝")
	_check(_has(_validate_with("env", {"bgm": "res://x.ogg"}), "env_unsupported"), "文档：作者音频引用拒绝")

	var additions: Dictionary = _make_doc()
	additions["collision_additions"] = {
		"actor_block": {"encoding": "raw", "data": [1, 0, 0, 0, 0, 0]},
		"projectile_block": {"encoding": "raw", "data": [0, 0, 0, 0, 0, 0]},
		"light_occlusion": {"encoding": "raw", "data": [0, 0, 0, 0, 0, 0]},
	}
	var add_ok: Dictionary = MAP_DOC.validate(additions)
	_check(bool(add_ok.get("ok", false)), "文档：碰撞附加层通过（%s）" % MAP_DOC.join_errors(add_ok.get("errors", [])))
	_check(int((add_ok.get("summary", {}) as Dictionary).get("cells", 0)) == 24, "文档：附加层计入格数预算")

	var add_bad: Dictionary = _make_doc()
	add_bad["collision_additions"] = {"actor_block": {"encoding": "raw", "data": [2, 0, 0, 0, 0, 0]}}
	_check(_has(MAP_DOC.validate(add_bad), "data_out_of_range"), "文档：附加层取值必须是 0/1")

	var mismatch: Dictionary = MAP_DOC.validate(_make_doc(), {"expected_mod_id": "other.mod", "expected_map_id": TEST_MAP})
	_check(_has(mismatch, "id_mod_mismatch"), "文档：命名空间与请求模组不符拒绝")

	var big: Dictionary = _make_doc()
	big["size"] = {"w": 512, "h": 512}
	big["layers"] = []
	for i: int in 5:
		(big["layers"] as Array).append({"lid": "l%d" % i, "role": "ground", "parent": "map", "encoding": "rle",
			"data": _rle_runs([[262144, 1]])})
	big["player_spawn"] = {"x": 0, "y": 0}
	_check(_has(MAP_DOC.validate(big), "cells_budget_exceeded"), "文档：总格数预算拒绝")


func _test_tileset_builder() -> void:
	var resolved: Dictionary = TILE_CATALOG.resolve(_id(_solid), _rev(_solid))
	var src_ts: TileSet = load(str(resolved["tileset"])) as TileSet
	var source_count_before: int = src_ts.get_source_count()
	var built: Dictionary = MAP_TILESET.build([
		{"tile_id": _id(_solid), "revision": _rev(_solid)},
		{"tile_id": _id(_air), "revision": _rev(_air)},
	], 32)
	_check(bool(built.get("ok", false)), "TileSet：按调色板构建成功（%s）" % JSON.stringify(built.get("errors", [])))
	if not bool(built.get("ok", false)):
		return
	var ts: TileSet = built["tileset"]
	_check(ts.tile_size == Vector2i(32, 32), "TileSet：格尺寸 32")
	_check(ts.get_physics_layers_count() > 0, "TileSet：继承物理层配置")
	_check(src_ts.get_source_count() == source_count_before, "TileSet：未向源资源追加来源")

	var group_key: String = "%s#%d" % [str(resolved["tileset"]), int(resolved["source_id"])]
	var sources: Dictionary = built["sources"]
	_check(sources.has(group_key), "TileSet：来源映射可回查")
	var dst_atlas: TileSetAtlasSource = ts.get_source(int(sources[group_key])) as TileSetAtlasSource
	_check(dst_atlas != null, "TileSet：新 atlas 源可读")
	var src_atlas: TileSetAtlasSource = src_ts.get_source(int(resolved["source_id"])) as TileSetAtlasSource
	_check(dst_atlas != null and src_atlas != null and dst_atlas != src_atlas, "TileSet：新建 atlas 而非复用源实例")
	_check(dst_atlas != null and src_atlas != null and dst_atlas.texture == src_atlas.texture,
		"TileSet：复用纹理实例，不复制像素")
	var data: TileData = dst_atlas.get_tile_data(resolved["atlas"], 0) if dst_atlas != null else null
	var src_data: TileData = src_atlas.get_tile_data(resolved["atlas"], 0) if src_atlas != null else null
	_check(data != null, "TileSet：调色板图块已创建")
	_check(data != null and _polygon_total(data, ts) > 0, "TileSet：复制了碰撞多边形")
	_check(data != null and src_data != null and _polygon_total(data, ts) == _polygon_total(src_data, src_ts),
		"TileSet：碰撞多边形数量与源一致")
	_check(data != null and src_data != null and _occluder_total(data, ts) == _occluder_total(src_data, src_ts),
		"TileSet：遮挡多边形数量与源一致")

	var flip: Dictionary = MAP_TILESET.build([
		{"tile_id": _id(_air), "revision": _rev(_air), "flip_h": true},
	], 32)
	_check(bool(flip.get("ok", false)), "TileSet：带翻转的调色板构建成功")
	var alts: PackedInt32Array = flip.get("alternatives", PackedInt32Array()) if bool(flip.get("ok", false)) else PackedInt32Array()
	_check(alts.size() == 1 and alts[0] > 0, "TileSet：翻转变换走备选图块")
	if alts.size() == 1 and alts[0] > 0:
		var air_res: Dictionary = TILE_CATALOG.resolve(_id(_air), _rev(_air))
		var air_key: String = "%s#%d" % [str(air_res["tileset"]), int(air_res["source_id"])]
		var flip_ts: TileSet = flip["tileset"]
		var flip_atlas: TileSetAtlasSource = flip_ts.get_source(int(flip["sources"][air_key])) as TileSetAtlasSource
		var flip_data: TileData = flip_atlas.get_tile_data(air_res["atlas"], alts[0])
		_check(flip_data != null and flip_data.flip_h, "TileSet：备选图块保留 flip_h")

	var bad: Dictionary = MAP_TILESET.build([{"tile_id": "t_0000000000000000", "revision": 1}], 32)
	_check(not bool(bad.get("ok", false)), "TileSet：未知 tile_id 构建失败")

	var additions: Dictionary = MAP_TILESET.build_additions(32)
	_check(bool(additions.get("ok", false)), "TileSet：附加碰撞层构建成功")
	var add_map: Dictionary = additions.get("sources", {}) if bool(additions.get("ok", false)) else {}
	_check(add_map.has("actor") and add_map.has("projectile") and add_map.has("light"), "TileSet：附加层三源齐备")


func _test_builder() -> void:
	var doc: Dictionary = _make_doc()
	var built: Dictionary = MAP_DOC_BUILDER.build(doc, {"map_key": MAP_KEY.make_mod(TEST_MOD, TEST_MAP)})
	_check(bool(built.get("ok", false)), "构建：合法文档离树构建成功（%s）" % MAP_DOC.join_errors(built.get("errors", [])))
	if not bool(built.get("ok", false)):
		return
	var map: Node2D = built["map"] as Node2D
	_check(is_instance_of(map, CONTEXT), "构建：返回 MapContext")
	_check(map != null and not map.is_inside_tree(), "构建：结果为离树节点")
	_check(map != null and str(map.call("get_map_key")) == "mod://test.mod/room", "构建：身份写回 MapKey")
	_check(map != null and map.has_meta("map_label") and str(map.get_meta("map_label")) == "测试房间",
		"构建：写入存档显示名（运行时图没有源路径）")

	var container: Node2D = map.call("get_actor_container") as Node2D if map != null else null
	_check(container != null and str(container.name) == "DecorLayer", "构建：角色容器按声明创建")
	_check(container != null and container.y_sort_enabled, "构建：角色容器启用 Y 排序")

	var ground: Node = map.get_node_or_null("ground") if map != null else null
	_check(ground is TileMapLayer, "构建：地面图层为 TileMapLayer")
	_check(ground != null and (ground as TileMapLayer).tile_set != null, "构建：图层绑定受控 TileSet")
	_check(ground != null and (ground as TileMapLayer).get_used_cells().size() == 6, "构建：逐格写入调色板图块")

	var spawn: Node2D = map.call("get_player_spawn_marker") as Node2D if map != null else null
	_check(spawn != null and spawn.position == Vector2(48, 16), "构建：出生点落在格中心")
	_check(map != null and (map.get_node_or_null("Arrival_entry") as Node2D) != null, "构建：入口点节点已创建")
	var arrival: Node2D = map.get_node_or_null("Arrival_entry") as Node2D if map != null else null
	_check(arrival != null and arrival.position == Vector2(80, 48), "构建：入口点落在格中心")
	_check(arrival != null and str(arrival.get("point_id")) == "entry", "构建：入口点 ID 写回")

	var bounds: Array = map.call("get_camera_boundary_layers") if map != null else []
	_check((bounds as Array).size() == 1, "构建：相机绑定图层可解析")
	_check(map != null and map.get("camera_zoom") == Vector2(2, 2), "构建：相机缩放写入")
	_check(map != null and is_equal_approx(float(map.get("camera_bounds_margin")), 16.0), "构建：相机边距写入")
	if map != null:
		map.free()

	var blocked: Dictionary = _make_doc()
	(blocked["player_spawn"] as Dictionary)["x"] = 0
	var blocked_result: Dictionary = MAP_DOC_BUILDER.build(blocked, {"map_key": MAP_KEY.make_mod(TEST_MOD, TEST_MAP)})
	_check(not bool(blocked_result.get("ok", false)), "构建：出生在实心格上失败")
	_check(_has(blocked_result, "spawn_blocked"), "构建：失败原因为 spawn_blocked")
	_check(blocked_result.get("map", null) == null, "构建：失败不返回半成品地图")

	var upper: Dictionary = _make_doc()
	(upper["layers"] as Array).append({"lid": "canopy", "role": "upper", "parent": "map", "encoding": "raw",
		"data": [0, 0, 0, 0, 0, 0]})
	((upper["layers"] as Array)[1] as Dictionary)["z_index"] = 5
	var upper_result: Dictionary = MAP_DOC_BUILDER.build(upper, {"map_key": MAP_KEY.make_mod(TEST_MOD, TEST_MAP)})
	_check(bool(upper_result.get("ok", false)), "构建：上层装饰层不影响出生判定")
	if bool(upper_result.get("ok", false)):
		var upper_map: Node2D = upper_result["map"] as Node2D
		var canopy: Node = upper_map.get_node_or_null("canopy")
		_check(canopy != null and (canopy as Node2D).z_index == 5, "构建：图层 z_index 写入")
		upper_map.free()

	var actors_layer: Dictionary = _make_doc()
	var decorate: Dictionary = {"lid": "props", "role": "decor", "parent": "actors", "encoding": "raw",
		"data": [0, 1, 0, 0, 0, 0]}
	(actors_layer["layers"] as Array).append(decorate)
	var actors_result: Dictionary = MAP_DOC_BUILDER.build(actors_layer, {"map_key": MAP_KEY.make_mod(TEST_MOD, TEST_MAP)})
	_check(bool(actors_result.get("ok", false)), "构建：actor 父层构建成功")
	if bool(actors_result.get("ok", false)):
		var actors_map: Node2D = actors_result["map"] as Node2D
		var props: Node = actors_map.get_node_or_null("DecorLayer/props")
		_check(props is TileMapLayer, "构建：actor 父层挂到角色容器")
		actors_map.free()

	var with_add: Dictionary = _make_doc()
	with_add["collision_additions"] = {
		"actor_block": {"encoding": "raw", "data": [1, 0, 0, 0, 0, 0]},
		"light_occlusion": {"encoding": "rle", "data": _encode_rle([0, 1, 0, 0, 0, 0])},
	}
	var add_result: Dictionary = MAP_DOC_BUILDER.build(with_add, {"map_key": MAP_KEY.make_mod(TEST_MOD, TEST_MAP)})
	_check(bool(add_result.get("ok", false)), "构建：碰撞附加层地图构建成功")
	if bool(add_result.get("ok", false)):
		var add_map: Node2D = add_result["map"] as Node2D
		var actor_block: Node = add_map.get_node_or_null("CollisionAdditions/actor_block")
		_check(actor_block is TileMapLayer and (actor_block as TileMapLayer).get_used_cells().size() == 1,
			"构建：附加挡人层按格写入")
		var light: Node = add_map.get_node_or_null("CollisionAdditions/light_occlusion")
		_check(light is TileMapLayer and (light as TileMapLayer).get_used_cells().size() == 1,
			"构建：附加遮光层按格写入")
		add_map.free()

	var bad_key: Dictionary = MAP_DOC_BUILDER.build(_make_doc(), {"map_key": "nonsense"})
	_check(_has(bad_key, "map_key_invalid"), "构建：非法 MapKey 拒绝")

	var wrong_ns: Dictionary = MAP_DOC_BUILDER.build(_make_doc(), {"map_key": "mod://other.mod/room"})
	_check(_has(wrong_ns, "id_mod_mismatch"), "构建：请求模组与文档命名空间不符拒绝")

	var bad_doc: Dictionary = _make_doc()
	bad_doc["nope"] = true
	var bad_doc_result: Dictionary = MAP_DOC_BUILDER.build(bad_doc, {"map_key": MAP_KEY.make_mod(TEST_MOD, TEST_MAP)})
	_check(_has(bad_doc_result, "unknown_field"), "构建：未知字段在构建前被拦下")


func _test_router() -> void:
	_check(int(MAP_ROUTER.request(self, "nonsense")) == ERR_INVALID_PARAMETER, "路由：非法键返回参数错误")
	_check(str(MAP_ROUTER.last_error().get("code", "")) == "map_key_invalid", "路由：非法键记录原因")
	var missing: Error = MAP_ROUTER.request(self, "res://scene/maps/__missing_map__.tscn")
	_check(int(missing) == ERR_CANT_OPEN, "路由：基础图缺失返回打不开")
	_check(str(MAP_ROUTER.last_error().get("code", "")) == "base_map_load_failed", "路由：基础图失败记录原因")

	MAP_ROUTER.attach_service(null)
	var no_service: Dictionary = MAP_ROUTER.build_mod_map("mod://test.mod/room")
	_check(_has(no_service, "mod_service_missing"), "路由：未注入服务时拒绝模组图")

	var service := FakeService.new()
	MAP_ROUTER.attach_service(service)
	var not_enabled: Dictionary = MAP_ROUTER.build_mod_map("mod://test.mod/room")
	_check(_has(not_enabled, "mod_not_enabled"), "路由：未启用模组拒绝")

	service.ids = [TEST_MOD]
	service.entries = {TEST_MOD: {}}
	var no_dir: Dictionary = MAP_ROUTER.build_mod_map("mod://test.mod/room")
	_check(_has(no_dir, "mod_dir_missing"), "路由：缺少安装目录拒绝")

	_tmp = "user://map_doc_test_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_tmp.path_join("maps")))
	var doc: Dictionary = _make_doc()
	doc["id"] = "%s:%s" % [TEST_MOD, TEST_MAP]
	var file: FileAccess = FileAccess.open(_tmp.path_join("maps/room.l3dmap"), FileAccess.WRITE)
	file.store_string(JSON.stringify(doc))
	file.close()
	service.entries = {
		TEST_MOD: {
			"dir": _tmp,
			"manifest": {"content": {"maps": ["maps/room.l3dmap"]}},
		},
	}
	var built: Dictionary = MAP_ROUTER.build_mod_map("mod://test.mod/room")
	_check(bool(built.get("ok", false)), "路由：按清单 content.maps 找到并构建（%s）" % MAP_DOC.join_errors(built.get("errors", [])))
	if bool(built.get("ok", false)):
		var map: Node2D = built["map"] as Node2D
		_check(map != null and str(map.call("get_map_key")) == "mod://test.mod/room", "路由：构建结果身份正确")
		if map != null:
			map.free()

	var unknown_map: Dictionary = MAP_ROUTER.build_mod_map("mod://test.mod/other")
	_check(_has(unknown_map, "mod_map_not_found"), "路由：清单未声明的地图拒绝")

	MAP_ROUTER.attach_service(null)
	_cleanup_tmp()


## 只验证挂载管线：关闭 MapContext 自装配，避免本用例触碰存档与 GameInit 全局状态。
func _test_live_mount() -> void:
	var built: Dictionary = MAP_DOC_BUILDER.build(_make_doc(), {"map_key": MAP_KEY.make_mod(TEST_MOD, TEST_MAP)})
	if not bool(built.get("ok", false)):
		_check(false, "会话：挂载用例的测试图构建失败")
		return
	var map: Node2D = built["map"] as Node2D
	map.set("session_enabled", false)
	var err: Error = GAME_SESSION.request_built_map(self, MAP_KEY.make_mod(TEST_MOD, TEST_MAP), map)
	_check(int(err) == OK, "会话：运行时构建图请求入队")
	for _frame: int in range(6):
		await process_frame
	var session: Node = GAME_SESSION.find(self)
	_check(session != null, "会话：常驻会话已创建")
	_check(session != null and session.get("active_map") == map, "会话：构建图成为活动地图")
	_check(session != null and map.get_parent() == session.get("map_host"), "会话：构建图挂在 MapHost 下")
	_check(current_scene == session, "会话：current_scene 指向会话而非源场景")
	_check(LOCATOR.get_map_key(self) == "mod://test.mod/room", "会话：MapLocator 身份取 MapKey")
	GAME_SESSION.end_session(self)
	current_scene = null
	await process_frame
	await process_frame
	_check(GAME_SESSION.find(self) == null, "会话：离局释放常驻会话")


func _test_orphans(orphans_before: int) -> void:
	var orphans_after: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_check(orphans_after <= orphans_before, "构建：失败路径与释放后无孤儿节点（%d → %d）" % [orphans_before, orphans_after])


# ── 辅助 ────────────────────────────────────────────────


func _pick_tiles() -> void:
	for entry: Variant in TILE_CATALOG.all_tiles():
		var tile: Dictionary = entry
		var primary: Dictionary = tile.get("primary", {})
		if int(primary.get("alternative", 0)) != 0:
			continue
		if int(tile.get("revision", 0)) < 1:
			continue
		var solid: bool = bool((tile.get("flags", {}) as Dictionary).get("solid", false))
		if solid and _solid.is_empty():
			_solid = tile
		elif not solid and _air.is_empty():
			_air = tile


func _make_doc() -> Dictionary:
	var catalog: Dictionary = TILE_CATALOG.load_catalog()
	return {
		"format": "l3dmap",
		"format_version": 1,
		"id": "%s:%s" % [TEST_MOD, TEST_MAP],
		"name": "测试房间",
		"size": {"w": 3, "h": 2},
		"tile_size": 32,
		"tile_catalog": {
			"catalog_id": str(catalog.get("catalog_id", "")),
			"catalog_version": TILE_CATALOG.catalog_version(),
			"catalog_hash": TILE_CATALOG.catalog_hash(),
		},
		"cell_palette": [
			{"tile_id": _id(_solid), "revision": _rev(_solid)},
			{"tile_id": _id(_air), "revision": _rev(_air)},
		],
		"layers": [
			{"lid": "ground", "role": "ground", "parent": "map", "encoding": "raw", "data": [0, 1, 1, 1, 1, 1]},
		],
		"actor_container": {"cid": "decor", "parent": "map", "name": "DecorLayer", "y_sort": true},
		"player_spawn": {"x": 1, "y": 0},
		"arrival_points": [{"arrival_id": "entry", "x": 2, "y": 1}],
		"camera": {"zoom": [2, 2], "bounds_margin": 16, "bound_layers": ["ground"]},
		"meta": {"tags": ["test"], "players": "1-4"},
	}


func _validate_with(key: String, value: Variant) -> Dictionary:
	var doc: Dictionary = _make_doc()
	doc[key] = value
	return MAP_DOC.validate(doc)


func _blank_cells() -> Array:
	return [0, 0, 0, 0, 0, 0]


func _has(result: Dictionary, code: String) -> bool:
	for item: Variant in result.get("errors", []):
		if item is Dictionary and str((item as Dictionary).get("code", "")) == code:
			return true
	return false


func _id(tile: Dictionary) -> String:
	return str(tile.get("tile_id", ""))


func _rev(tile: Dictionary) -> int:
	return int(tile.get("revision", 0))


func _polygon_total(data: TileData, ts: TileSet) -> int:
	var total: int = 0
	for layer: int in ts.get_physics_layers_count():
		total += data.get_collision_polygons_count(layer)
	return total


func _occluder_total(data: TileData, ts: TileSet) -> int:
	var total: int = 0
	for layer: int in ts.get_occlusion_layers_count():
		total += data.get_occluder_polygons_count(layer)
	return total


func _encode_rle(cells: Array) -> String:
	var bytes := PackedByteArray()
	var i: int = 0
	while i < cells.size():
		var value: int = int(cells[i])
		var run: int = 1
		while i + run < cells.size() and int(cells[i + run]) == value:
			run += 1
		var offset: int = bytes.size()
		bytes.resize(offset + 8)
		bytes.encode_s32(offset, run)
		bytes.encode_s32(offset + 4, value)
		i += run
	return Marshalls.raw_to_base64(bytes)


func _rle_runs(runs: Array) -> String:
	var bytes := PackedByteArray()
	for pair: Variant in runs:
		var item: Array = pair
		var offset: int = bytes.size()
		bytes.resize(offset + 8)
		bytes.encode_s32(offset, int(item[0]))
		bytes.encode_s32(offset + 4, int(item[1]))
	return Marshalls.raw_to_base64(bytes)


func _cleanup_tmp() -> void:
	if _tmp.is_empty():
		return
	for name: String in ["maps/room.l3dmap"]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(_tmp.path_join(name)))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(_tmp.path_join("maps")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(_tmp))
	_tmp = ""


# ── 引擎级：脚本里禁止出现 NUL 转义 ────────────────────
## GDScript 会把「反斜杠 u0000」这种转义字面量编译成真正的 NUL 字符，引擎解析该串时会打
## `Unicode parsing error … Unexpected NUL character`；本工程启动时因此刷 3 条，
## 游戏还会弹报错界面（用户 2026-12-09 反馈）。判 NUL 必须逐码点比，不能构造 NUL 串。
func _test_nul_escape_guard() -> void:
	_check(not MAP_KEY.has_nul("res://scene/maps/a.tscn"), "MapKey：正常键不含 NUL")
	_check(not MAP_KEY.has_nul(""), "MapKey：空串不含 NUL")
	var src: String = _read_text("res://script/map/map_key.gd")
	_check(src.contains("unicode_at"), "MapKey：NUL 判定逐码点（不构造 NUL 串）")
	## needle 用两个字符拼出「反斜杠 + u0000」，自身不含 NUL
	var needle: String = "\\" + "u0000"
	_check(not src.contains(needle), "MapKey：源码不含 NUL 转义")
	var offenders: Array = []
	_scan_script_dir("res://script", needle, offenders)
	_check(offenders.is_empty(), "脚本：script/ 下无 NUL 转义%s" % (
		"" if offenders.is_empty() else "（%s）" % ", ".join(PackedStringArray(offenders))))


func _read_text(path: String) -> String:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var text: String = file.get_as_text()
	file.close()
	return text


func _scan_script_dir(dir_path: String, needle: String, out: Array) -> void:
	var dir: DirAccess = DirAccess.open(dir_path)
	if dir == null:
		return
	for name: String in dir.get_files():
		if name.get_extension().to_lower() != "gd":
			continue
		if _read_text(dir_path.path_join(name)).contains(needle):
			out.append(dir_path.path_join(name).replace("res://", ""))
	for sub: String in dir.get_directories():
		_scan_script_dir(dir_path.path_join(sub), needle, out)


func _finish() -> void:
	_cleanup_tmp()
	print("")
	print("map-doc-check: %d checks, %d failed" % [_checks, _fails])
	if _fails == 0:
		print("ALL PASS")
	quit(0 if _fails == 0 else 1)