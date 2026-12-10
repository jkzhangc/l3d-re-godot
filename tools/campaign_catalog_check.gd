extends SceneTree

## M1 第四片验收：战役 JSON schema / 模组内容装载器 / CampaignCatalog / 切图入口
## 只读写 user:// 下的临时目录，不触碰战役资源、玩家存档与项目配置。
## 运行：Godot --headless --path <项目> --script res://tools/campaign_catalog_check.gd
##
## 覆盖：战役 JSON 字段白名单/值域/语言表、关卡 MapKey 必须属于本模组且已声明、
##      装载器对地图/战役的预检与注册、非法内容整模组失败、
##      目录合并基础与模组战役、按 campaign_id 解析、SAFE_MODE 退回基础、
##      目录哈希对战役内容敏感、路由能构建战役关卡。

const MOD_STORE = preload("res://script/mod/mod_store.gd")
const MOD_SERVICE = preload("res://script/mod/mod_service.gd")
const MOD_CONTENT_LOADER = preload("res://script/mod/mod_content_loader.gd")
const MOD_CAMPAIGN = preload("res://script/mod/mod_campaign.gd")
const MOD_REGISTRY = preload("res://script/mod/mod_registry.gd")
const MOD_PACKAGE = preload("res://script/mod/mod_package.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const MAP_KEY = preload("res://script/map/map_key.gd")
const MAP_ROUTER = preload("res://script/map/map_router.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")
const CAMPAIGN_CATALOG = preload("res://script/campaign_catalog.gd")

const MOD_ID := "fixture.campaign"
const CAMPAIGN_ID := "fixture.campaign:main"
const SECOND_ID := "fixture.campaign:second"
const STREET := "mod://fixture.campaign/street"
const SCHOOL := "mod://fixture.campaign/school"
const BAD_ID := "fixture.bad"

const SIGNATURE_PNG := [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
const BASE_GAME_VERSION := "0.47.0"

var _checks: int = 0
var _fails: int = 0
var _root: String = ""
var _solid: Dictionary = {}
var _air: Dictionary = {}
var _zip_index: int = 0
var _service: RefCounted = null


func _init() -> void:
	_run.call_deferred()


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
	print("[%s] %s" % ["PASS" if ok else "FAIL", label])


func _run() -> void:
	await process_frame
	_root = "user://campaign_catalog_test_%d" % Time.get_ticks_usec()
	_rmrf(_root)
	DirAccess.make_dir_recursive_absolute(_global(_root))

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

	var orphans_before: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_test_campaign_schema()
	_test_loader_negatives()
	_test_registry_hash()
	_test_install_and_service()
	_test_catalog()
	_test_router()
	_test_safe_mode()
	_test_detach()
	_check(int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) == orphans_before,
		"未入树地图/目录不留下孤儿节点")
	_finish()


# ── 战役 JSON schema ────────────────────────────────────

func _test_campaign_schema() -> void:
	var known: Dictionary = {"street": true, "school": true}
	var opts: Dictionary = {"mod_id": MOD_ID, "known_maps": known, "file": "data/main.json"}
	var base: Dictionary = _campaign_doc()

	var ok: Dictionary = MOD_CAMPAIGN.validate(base, opts)
	_check(bool(ok.get("ok", false)), "战役：合法文档通过")
	var entry: Dictionary = ok.get("campaign", {})
	_check(str(entry.get("id", "")) == CAMPAIGN_ID, "战役：规范化 ID 为 <mod>:<local>")
	_check(str(entry.get("local_id", "")) == "main", "战役：条目保留本地 ID")
	_check(MOD_CAMPAIGN.display_text(entry.get("name", "")) == "模组战役", "战役：显示名优先 zh_Hans")
	_check(int(entry.get("index", -1)) == 40, "战役：index 保留")
	_check((entry.get("levels", []) as Array).size() == 2, "战役：关卡顺序保留")
	_check(str((entry.get("levels", []) as Array)[0]) == STREET, "战役：首关是街道 MapKey")

	_check(_schema_has("id_missing", _with(base, "id", null), opts), "战役：缺少 id 拒绝")
	_check(_schema_has("id_format", _with(base, "id", "main"), opts), "战役：未命名空间 id 拒绝")
	_check(_schema_has("id_mod_mismatch", _with(base, "id", "other.mod:main"), opts), "战役：跨模组命名空间拒绝")
	_check(_schema_has("id_local_invalid", _with(base, "id", "%s:Main" % MOD_ID), opts), "战役：大写本地 ID 拒绝")
	_check(_schema_has("field_missing", _with(base, "name", null), opts), "战役：缺少 name 拒绝")
	_check(_schema_has("field_empty", _with(base, "name", "  "), opts), "战役：空白 name 拒绝")
	_check(_schema_has("locale_invalid", _with(base, "name", {"ZH": "x"}), opts), "战役：非法语言键拒绝")
	_check(_schema_has("field_type", _with(base, "name", {"zh_Hans": 3}), opts), "战役：语言表值非字符串拒绝")
	_check(_schema_has("unknown_field", _with(base, "icon", "preview.png"), opts), "战役：未知字段拒绝")
	_check(_schema_has("schema_version_unsupported", _with(base, "schema_version", 2), opts), "战役：schema 版本不支持拒绝")

	_check(bool(MOD_CAMPAIGN.validate(_with(base, "description", ""), opts).get("ok", false)),
		"战役：description 可缺省/空串")
	_check(_schema_has("field_length", _with(base, "description", "x".repeat(4001)), opts),
		"战役：description 超长拒绝")
	_check(_schema_has("field_type", _with(base, "index", "1"), opts), "战役：index 非整数拒绝")
	_check(_schema_has("field_range", _with(base, "index", -1), opts), "战役：index 负数拒绝")

	_check(_schema_has("levels_missing", _with(base, "levels", null), opts), "战役：缺少 levels 拒绝")
	_check(_schema_has("levels_count", _with(base, "levels", []), opts), "战役：空 levels 拒绝")
	var many: Array = []
	for i: int in 65:
		many.append(STREET)
	_check(_schema_has("levels_count", _with(base, "levels", many), opts), "战役：关卡数超上限拒绝")
	_check(_schema_has("level_type", _with(base, "levels", [STREET, 3]), opts), "战役：关卡非字符串拒绝")
	_check(_schema_has("level_key_invalid", _with(base, "levels", ["res://scene/maps/a.tscn"]), opts),
		"战役：基础路径不能当关卡")
	_check(_schema_has("level_cross_mod", _with(base, "levels", ["mod://other.mod/street"]), opts),
		"战役：关卡不能跨模组")
	_check(_schema_has("level_map_undeclared", _with(base, "levels", ["mod://%s/missing" % MOD_ID]), opts),
		"战役：关卡地图未声明拒绝")
	_check(_schema_has("level_duplicate", _with(base, "levels", [STREET, STREET]), opts),
		"战役：重复关卡拒绝")

	var missing: Dictionary = MOD_CAMPAIGN.load_file(_root.path_join("nope.json"), opts)
	_check(not bool(missing.get("ok", false)), "战役：文件不存在返回失败")


func _schema_has(code: String, doc: Variant, opts: Dictionary) -> bool:
	var result: Dictionary = MOD_CAMPAIGN.validate(doc, opts)
	return _has_error(result, code)


# ── 装载器反例（直接目录，不进包） ─────────────────────

func _test_loader_negatives() -> void:
	var loader = MOD_CONTENT_LOADER.new()

	var cross_dir: String = _make_dir("cross")
	_write_text(cross_dir.path_join("maps/street.l3dmap"), _map_doc_text("street", BAD_ID))
	var cross_campaign: Dictionary = _campaign_doc(BAD_ID)
	cross_campaign["levels"] = ["mod://other.mod/street"]
	_write_text(cross_dir.path_join("data/main.json"), JSON.stringify(cross_campaign))
	var cross_entry: Dictionary = _direct_entry(cross_dir, BAD_ID, ["maps/street.l3dmap"],
		["data/main.json"])
	_check(_loader_has(loader, cross_entry, "level_cross_mod"), "装载器：战役跨模组引用使整模组失败")

	var undeclared_dir: String = _make_dir("undeclared")
	_write_text(undeclared_dir.path_join("maps/street.l3dmap"), _map_doc_text("street", BAD_ID))
	var undeclared_campaign: Dictionary = _campaign_doc(BAD_ID)
	undeclared_campaign["levels"] = ["mod://%s/missing" % BAD_ID]
	_write_text(undeclared_dir.path_join("data/main.json"), JSON.stringify(undeclared_campaign))
	var undeclared_entry: Dictionary = _direct_entry(undeclared_dir, BAD_ID, ["maps/street.l3dmap"],
		["data/main.json"])
	_check(_loader_has(loader, undeclared_entry, "level_map_undeclared"), "装载器：关卡地图未声明使失败")

	var dup_dir: String = _make_dir("dup_maps")
	_write_text(dup_dir.path_join("maps/a.l3dmap"), _map_doc_text("dup", BAD_ID))
	_write_text(dup_dir.path_join("maps/b.l3dmap"), _map_doc_text("dup", BAD_ID))
	var dup_entry: Dictionary = _direct_entry(dup_dir, BAD_ID, ["maps/a.l3dmap", "maps/b.l3dmap"], [])
	_check(_loader_has(loader, dup_entry, "地图 id 重复"), "装载器：两个文件同地图 id 使失败")

	var bad_json_dir: String = _make_dir("bad_json")
	_write_text(bad_json_dir.path_join("maps/street.l3dmap"), _map_doc_text("street", BAD_ID))
	_write_text(bad_json_dir.path_join("data/main.json"), "{not json")
	var bad_json_entry: Dictionary = _direct_entry(bad_json_dir, BAD_ID, ["maps/street.l3dmap"],
		["data/main.json"])
	_check(_loader_has(loader, bad_json_entry, "campaign_json_invalid"), "装载器：战役 JSON 损坏使失败")

	var bad_map_dir: String = _make_dir("bad_map")
	_write_text(bad_map_dir.path_join("maps/street.l3dmap"), "{\"format\":\"l3dmap\"}")
	var bad_map_entry: Dictionary = _direct_entry(bad_map_dir, BAD_ID, ["maps/street.l3dmap"], [])
	_check(_loader_has(loader, bad_map_entry, "format_version"), "装载器：地图文档不合法使失败")

	var budget_dir: String = _make_dir("budget")
	_write_text(budget_dir.path_join("maps/street.l3dmap"), _map_doc_text("street", BAD_ID))
	var budget_manifest: Dictionary = _direct_manifest(budget_dir, BAD_ID, ["maps/street.l3dmap"], [])
	var budget_files: Array = budget_manifest["files"]
	(budget_files[0] as Dictionary)["size"] = 64 * 1024 * 1024 + 1
	var budget_entry: Dictionary = {"id": BAD_ID, "dir": budget_dir, "manifest": budget_manifest}
	_check(_loader_has(loader, budget_entry, "超过上限"), "装载器：声明内容总量超限时先拒绝再读文件")


func _loader_has(loader: RefCounted, entry: Dictionary, needle: String) -> bool:
	var registry: RefCounted = MOD_REGISTRY.new()
	registry.begin_mod(str(entry.get("id", "")))
	var result: Dictionary = loader.load_mod(entry, registry)
	registry.abort_mod()
	if bool(result.get("ok", false)):
		return false
	for item: Variant in result.get("errors", []):
		if str(item).contains(needle):
			return true
	return false


# ── 注册表哈希 ─────────────────────────────────────────

func _test_registry_hash() -> void:
	var first: String = _registry_hash_with_name("战役甲")
	var second: String = _registry_hash_with_name("战役乙")
	_check(not first.is_empty() and not second.is_empty(), "注册表：战役条目可冻结并给出哈希")
	_check(first != second, "注册表：战役内容变化会改变目录哈希")


func _registry_hash_with_name(campaign_name: String) -> String:
	var registry: RefCounted = MOD_REGISTRY.new()
	registry.begin_mod(MOD_ID)
	var entry: Dictionary = {
		"id": CAMPAIGN_ID,
		"local_id": "main",
		"file": "data/main.json",
		"name": campaign_name,
		"description": "",
		"index": 40,
		"levels": [STREET],
		"level_count": 1,
	}
	registry.register("campaign", CAMPAIGN_ID, entry)
	registry.commit_mod()
	registry.freeze()
	return str(registry.registry_hash())


# ── 真实安装 + 服务初始化 ──────────────────────────────

func _test_install_and_service() -> void:
	var store: RefCounted = MOD_STORE.new(_root)
	var zip_path: String = _write_fixture_zip()
	var installed: Dictionary = store.install_package(zip_path)
	_check(bool(installed.get("ok", false)), "夹具包安装成功")
	if not bool(installed.get("ok", false)):
		return
	_check(store.set_pending([], [{
		"id": installed["id"],
		"version": installed["version"],
		"sha256": installed["sha256"],
	}])["ok"], "夹具写入 pending")
	_check(store.promote_pending_to_active(), "夹具提升 active")

	var loader = MOD_CONTENT_LOADER.new()
	_service = MOD_SERVICE.new(_root)
	var ready: Dictionary = _service.initialize(_service_context(loader.load_mod))
	_check(str(ready.get("state", "")) == "READY", "内容装载后服务进入 READY")
	_check((ready.get("order", []) as Array).has(MOD_ID), "夹具模组在有效顺序中")
	_check(str(ready.get("fingerprint", "")).length() == 64, "内容装载后仍给出完整指纹")
	var registry: RefCounted = _service.registry()
	_check(registry.ids_of("map").size() == 2, "冻结注册表登记两张地图")
	_check(registry.ids_of("campaign").size() == 2, "冻结注册表登记两个战役")
	_check(registry.has("campaign", CAMPAIGN_ID) and registry.has("campaign", SECOND_ID),
		"战役 ID 带模组命名空间且互不覆盖")
	var descriptor: Dictionary = registry.get_value("map", "%s:street" % MOD_ID)
	_check(str(descriptor.get("file", "")) == "maps/street.l3dmap", "地图条目记录包内相对路径")
	_check(int(descriptor.get("w", 0)) == 4, "地图条目记录尺寸")


func _service_context(loader: Callable) -> Dictionary:
	return {
		"base_game_version": BASE_GAME_VERSION,
		"base_content_version": "0.47.0",
		"map_schema_version": "1",
		"save_schema_version": "3",
		"tile_catalog": {
			"catalog_id": str(TILE_CATALOG.load_catalog().get("catalog_id", "")),
			"catalog_version": TILE_CATALOG.catalog_version(),
			"catalog_hash": TILE_CATALOG.catalog_hash(),
		},
		"content_loader": loader,
	}


# ── 目录 ───────────────────────────────────────────────

func _test_catalog() -> void:
	if _service == null:
		_check(false, "目录：服务未初始化，跳过")
		return
	CAMPAIGN_CATALOG.attach_service(_service)
	var rows: Array = CAMPAIGN_CATALOG.entries()
	_check(not rows.is_empty(), "目录：至少返回基础战役")
	var row: Dictionary = _row(rows, CAMPAIGN_ID)
	_check(not row.is_empty(), "目录：包含模组战役")
	_check(str(row.get("source", "")) == "mod", "目录：模组战役 source=mod")
	_check(str(row.get("mod_id", "")) == MOD_ID, "目录：记录所属模组")
	_check(str(row.get("campaign_name", "")) == "模组战役", "目录：战役显示名正确")
	_check(int(row.get("index", -1)) == 40, "目录：战役序号正确")
	_check((row.get("levels", []) as Array).size() == 2, "目录：关卡数正确")

	var second: Dictionary = _row(rows, SECOND_ID)
	_check(not second.is_empty() and int(second.get("index", -1)) == 0, "目录：未标注序号的战役也入目录")
	_check(_position(rows, CAMPAIGN_ID) < _position(rows, SECOND_ID), "目录：未标注序号（0）排在已标注之后")

	var cd: Variant = CAMPAIGN_CATALOG.resolve(CAMPAIGN_ID)
	_check(cd is CampaignData, "目录：按 campaign_id 解析出 CampaignData")
	if cd is CampaignData:
		var campaign: CampaignData = cd as CampaignData
		_check(campaign.campaign_id == CAMPAIGN_ID, "目录：实例 ID 与目录一致")
		_check(campaign.level_scenes.size() == 2 and campaign.level_scenes[0] == STREET,
			"目录：实例 level_scenes 是 MapKey")
		_check(campaign.get_meta("source", "") == "mod", "目录：实例带模组来源标记")
		_check(campaign.resource_path.is_empty(), "目录：不伪造模组资源路径")

	_check(CAMPAIGN_CATALOG.has("assault"), "目录：基础战役仍可解析")
	_check(CAMPAIGN_CATALOG.resolve("assault") is CampaignData, "目录：基础战役返回实例")
	_check(CAMPAIGN_CATALOG.campaign_id_for_resource_path("res://object/campaign_assault.tres") == "assault",
		"目录：基础资源路径可迁移回稳定 ID")
	_check(CAMPAIGN_CATALOG.campaign_id_for_resource_path("mod://%s/street" % MOD_ID).is_empty(),
		"目录：不把模组键当基础资源路径")
	_check(CAMPAIGN_CATALOG.resolve("fixture.campaign:missing") == null, "目录：未知战役返回 null")

	var base_index: int = -1
	var mod_index: int = -1
	for i: int in rows.size():
		var source: String = str((rows[i] as Dictionary).get("source", ""))
		if source == "base" and base_index < 0:
			base_index = i
		if source == "mod" and mod_index < 0:
			mod_index = i
	_check(base_index >= 0 and mod_index > base_index, "目录：基础战役排在模组战役之前")
	_check(_position(rows, CAMPAIGN_ID) < _position(rows, SECOND_ID), "目录：index 40 排在 index 0 之前")
	_check(CAMPAIGN_CATALOG.errors().is_empty(), "目录：无构建错误")


func _position(rows: Array, campaign_id: String) -> int:
	for i: int in rows.size():
		if str((rows[i] as Dictionary).get("campaign_id", "")) == campaign_id:
			return i
	return -1


func _row(rows: Array, campaign_id: String) -> Dictionary:
	for row_value: Variant in rows:
		var row: Dictionary = row_value
		if str(row.get("campaign_id", "")) == campaign_id:
			return row
	return {}


# ── 路由 ───────────────────────────────────────────────

func _test_router() -> void:
	if _service == null:
		return
	MAP_ROUTER.attach_service(_service)
	var built: Dictionary = MAP_ROUTER.build_mod_map(STREET)
	_check(bool(built.get("ok", false)), "路由：战役首关可离树构建")
	if bool(built.get("ok", false)):
		var map: Node2D = built.get("map") as Node2D
		_check(map != null, "路由：构建结果为 Node2D")
		_check(map != null and str(map.get("map_key")) == STREET, "路由：构建图带 MapKey")
		if map != null:
			map.free()
	var missing: Dictionary = MAP_ROUTER.build_mod_map("mod://%s/missing" % MOD_ID)
	_check(not bool(missing.get("ok", false)), "路由：未声明地图拒绝构建")


# ── SAFE_MODE / 解绑 ───────────────────────────────────

func _test_safe_mode() -> void:
	var safe_root: String = _root.path_join("safe")
	DirAccess.make_dir_recursive_absolute(_global(safe_root))
	_write_text(safe_root.path_join("mods_state.json"), "broken json")
	var loader = MOD_CONTENT_LOADER.new()
	var svc: RefCounted = MOD_SERVICE.new(safe_root)
	var state: Dictionary = svc.initialize(_service_context(loader.load_mod))
	_check(str(state.get("state", "")) == "SAFE_MODE", "状态损坏时服务降级 SAFE_MODE")
	CAMPAIGN_CATALOG.attach_service(svc)
	_check(CAMPAIGN_CATALOG.resolve(CAMPAIGN_ID) == null, "SAFE_MODE 下不暴露模组战役")
	_check(CAMPAIGN_CATALOG.resolve("assault") is CampaignData, "SAFE_MODE 下基础战役仍可用")


func _test_detach() -> void:
	CAMPAIGN_CATALOG.attach_service(null)
	_check(CAMPAIGN_CATALOG.resolve(CAMPAIGN_ID) == null, "解绑服务后模组战役消失")
	_check(CAMPAIGN_CATALOG.resolve("assault") is CampaignData, "解绑服务后基础战役仍在")
	MAP_ROUTER.attach_service(null)


# ── 夹具 ───────────────────────────────────────────────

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


func _campaign_doc(mod_id: String = MOD_ID, local_id: String = "main", index: int = 40) -> Dictionary:
	var levels: Array = [STREET, SCHOOL] if mod_id == MOD_ID else ["mod://%s/street" % mod_id]
	return {
		"schema_version": 1,
		"id": "%s:%s" % [mod_id, local_id],
		"name": {"zh_Hans": "模组战役", "en": "Fixture Campaign"},
		"description": {"zh_Hans": "目录门禁夹具"},
		"index": index,
		"levels": levels,
	}


func _map_doc(map_id: String, mod_id: String = MOD_ID) -> Dictionary:
	var catalog: Dictionary = TILE_CATALOG.load_catalog()
	return {
		"format": "l3dmap",
		"format_version": 1,
		"id": "%s:%s" % [mod_id, map_id],
		"name": "夹具地图 %s" % map_id,
		"size": {"w": 4, "h": 3},
		"tile_size": 32,
		"tile_catalog": {
			"catalog_id": str(catalog.get("catalog_id", "")),
			"catalog_version": TILE_CATALOG.catalog_version(),
			"catalog_hash": TILE_CATALOG.catalog_hash(),
		},
		"cell_palette": [
			{"tile_id": str(_solid.get("tile_id", "")), "revision": int(_solid.get("revision", 0))},
			{"tile_id": str(_air.get("tile_id", "")), "revision": int(_air.get("revision", 0))},
		],
		"layers": [
			{"lid": "ground", "role": "ground", "parent": "map", "encoding": "raw",
				"data": [0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1]},
		],
		"actor_container": {"cid": "decor", "parent": "map", "name": "DecorLayer", "y_sort": true},
		"player_spawn": {"x": 1, "y": 0},
		"arrival_points": [{"arrival_id": "entry", "x": 2, "y": 2}],
		"camera": {"zoom": [2, 2], "bounds_margin": 16, "bound_layers": ["ground"]},
	}


func _map_doc_text(map_id: String, mod_id: String = MOD_ID) -> String:
	return JSON.stringify(_map_doc(map_id, mod_id))


func _write_fixture_zip() -> String:
	var payloads: Dictionary = {
		"maps/street.l3dmap": _map_doc_text("street"),
		"maps/school.l3dmap": _map_doc_text("school"),
		"data/main.json": JSON.stringify(_campaign_doc()),
		"data/second.json": JSON.stringify(_campaign_doc(MOD_ID, "second", 0)),
	}
	var preview: PackedByteArray = _png(64, 36)
	var files: Array = []
	var maps: Array = []
	var campaigns: Array = []
	var paths: Array = payloads.keys()
	paths.sort()
	for path_value: Variant in paths:
		var rel: String = str(path_value)
		var bytes: PackedByteArray = (payloads[path_value] as String).to_utf8_buffer()
		files.append({"path": rel, "size": bytes.size(), "sha256": _sha256(bytes), "role": "runtime"})
		if rel.begins_with("maps/"):
			maps.append(rel)
		else:
			campaigns.append(rel)
	files.append({"path": "preview.png", "size": preview.size(), "sha256": _sha256(preview), "role": "ui_preview"})

	var manifest: Dictionary = {
		"schema_version": 1,
		"mod_api_version": 1,
		"required_capabilities": ["map.v1", "campaign.v1"],
		"id": MOD_ID,
		"name": {"zh_Hans": "战役目录夹具"},
		"version": "1.0.0",
		"author": "fixture",
		"description": "战役 JSON / 装载器 / 目录门禁夹具",
		"type": "campaign",
		"game_version": ">=0.47.0 <1.0.0",
		"tags": ["test"],
		"dependencies": [],
		"load_after": [],
		"content": {"campaigns": campaigns, "maps": maps},
		"files": files,
	}
	var entries: Array = [{"name": "mod.json", "data": JSON.stringify(manifest).to_utf8_buffer()}]
	for path_value2: Variant in paths:
		entries.append({"name": str(path_value2), "data": (payloads[path_value2] as String).to_utf8_buffer()})
	entries.append({"name": "preview.png", "data": preview})
	return _write_zip_file(entries)


func _direct_entry(dir: String, mod_id: String, maps: Array, campaigns: Array) -> Dictionary:
	return {"id": mod_id, "dir": dir, "manifest": _direct_manifest(dir, mod_id, maps, campaigns)}


func _direct_manifest(dir: String, mod_id: String, maps: Array, campaigns: Array) -> Dictionary:
	var files: Array = []
	for rel_value: Variant in maps + campaigns:
		var rel: String = str(rel_value)
		var path: String = dir.path_join(rel)
		var bytes: PackedByteArray = FileAccess.get_file_as_bytes(path)
		files.append({"path": rel, "size": bytes.size(), "sha256": _sha256(bytes), "role": "runtime"})
	return {"id": mod_id, "content": {"campaigns": campaigns, "maps": maps}, "files": files}


func _make_dir(key: String) -> String:
	var dir: String = _root.path_join("direct/%s" % key)
	DirAccess.make_dir_recursive_absolute(_global(dir.path_join("maps")))
	DirAccess.make_dir_recursive_absolute(_global(dir.path_join("data")))
	return dir


func _with(doc: Dictionary, key: String, value: Variant) -> Variant:
	var copy: Dictionary = doc.duplicate(true)
	if value == null:
		copy.erase(key)
	else:
		copy[key] = value
	return copy


func _has_error(result: Dictionary, code: String) -> bool:
	for item: Variant in result.get("errors", []):
		if item is Dictionary and str((item as Dictionary).get("code", "")) == code:
			return true
	return false


# ── ZIP / PNG ──────────────────────────────────────────

func _write_zip_file(entries: Array) -> String:
	_zip_index += 1
	var path: String = _root.path_join("fixture_%02d.zip" % _zip_index)
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		_check(false, "无法写入夹具包：%s" % path)
		return path
	file.store_buffer(_build_zip(entries))
	file.close()
	return path


func _build_zip(entries: Array) -> PackedByteArray:
	var out: PackedByteArray = PackedByteArray()
	var central: Array = []
	for entry_value: Variant in entries:
		var entry: Dictionary = entry_value
		var name: String = str(entry["name"])
		var data: PackedByteArray = entry["data"]
		var crc: int = MOD_PACKAGE.crc32_value(data)
		var name_bytes: PackedByteArray = name.to_utf8_buffer()
		var offset: int = out.size()
		out.append_array(_u32b(0x04034b50))
		out.append_array(_u16b(20))
		out.append_array(_u16b(0x0800))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u32b(crc))
		out.append_array(_u32b(data.size()))
		out.append_array(_u32b(data.size()))
		out.append_array(_u16b(name_bytes.size()))
		out.append_array(_u16b(0))
		out.append_array(name_bytes)
		out.append_array(data)
		central.append({"name": name_bytes, "crc": crc, "size": data.size(), "offset": offset})

	var cd_start: int = out.size()
	for item: Dictionary in central:
		var nb: PackedByteArray = item["name"]
		out.append_array(_u32b(0x02014b50))
		out.append_array(_u16b(20))
		out.append_array(_u16b(20))
		out.append_array(_u16b(0x0800))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u32b(int(item["crc"])))
		out.append_array(_u32b(int(item["size"])))
		out.append_array(_u32b(int(item["size"])))
		out.append_array(_u16b(nb.size()))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u32b(0))
		out.append_array(_u32b(int(item["offset"])))
		out.append_array(nb)
	var cd_size: int = out.size() - cd_start

	out.append_array(_u32b(0x06054b50))
	out.append_array(_u16b(0))
	out.append_array(_u16b(0))
	out.append_array(_u16b(central.size()))
	out.append_array(_u16b(central.size()))
	out.append_array(_u32b(cd_size))
	out.append_array(_u32b(cd_start))
	out.append_array(_u16b(0))
	return out


func _png(width: int, height: int) -> PackedByteArray:
	var out: PackedByteArray = PackedByteArray()
	for byte: int in SIGNATURE_PNG:
		out.append(byte)
	var ihdr: PackedByteArray = PackedByteArray()
	ihdr.append_array(_u32be(width))
	ihdr.append_array(_u32be(height))
	ihdr.append_array(PackedByteArray([8, 6, 0, 0, 0]))
	out.append_array(_chunk("IHDR", ihdr))
	out.append_array(_chunk("IEND", PackedByteArray()))
	return out


func _chunk(chunk_type: String, data: PackedByteArray) -> PackedByteArray:
	var out: PackedByteArray = PackedByteArray()
	out.append_array(_u32be(data.size()))
	var type_bytes: PackedByteArray = chunk_type.to_ascii_buffer()
	out.append_array(type_bytes)
	out.append_array(data)
	var crc_input: PackedByteArray = type_bytes.duplicate()
	crc_input.append_array(data)
	out.append_array(_u32be(MOD_PACKAGE.crc32_value(crc_input)))
	return out


func _sha256(bytes: PackedByteArray) -> String:
	var ctx: HashingContext = HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


func _u16b(value: int) -> PackedByteArray:
	return PackedByteArray([value & 0xFF, (value >> 8) & 0xFF])


## PNG 分块长度/CRC 是大端，ZIP 是小端；夹具必须按各自规范写，否则会被读取器正确拒绝。
func _u32be(value: int) -> PackedByteArray:
	return PackedByteArray([(value >> 24) & 0xFF, (value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF])


func _u32b(value: int) -> PackedByteArray:
	return PackedByteArray([value & 0xFF, (value >> 8) & 0xFF, (value >> 16) & 0xFF, (value >> 24) & 0xFF])


func _write_text(path: String, text: String) -> void:
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(text)
	file.close()


func _global(path: String) -> String:
	return ProjectSettings.globalize_path(path)


func _rmrf(path: String) -> void:
	var dir: DirAccess = DirAccess.open(_global(path))
	if dir == null:
		return
	dir.list_dir_begin()
	var name: String = dir.get_next()
	while not name.is_empty():
		var full: String = path.path_join(name)
		if dir.current_is_dir():
			_rmrf(full)
		else:
			DirAccess.remove_absolute(_global(full))
		name = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(_global(path))


func _finish() -> void:
	_rmrf(_root)
	print("")
	print("campaign-catalog-check: %d checks, %d failed" % [_checks, _fails])
	if _fails == 0:
		print("ALL PASS")
	quit(0 if _fails == 0 else 1)
