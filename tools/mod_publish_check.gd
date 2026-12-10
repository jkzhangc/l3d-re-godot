extends SceneTree

## 发布链路验收：编辑器地图 → L1 模组包 → 正式安装 → pending → 内容注册
## 只写 `user://creator/_check_published` 与 `user://mods_check`，结束整棵删除，不碰玩家模组目录。
## 运行：Godot --headless --path <项目> --script res://tools/mod_publish_check.gd
##
## 覆盖：包结构（STORE/UTF-8/无目录条目）、清单能力与内容引用、预览图有效且非纯色、
##      重复构建字节一致、安装幂等、同版本改内容被拒、提升版本可装、
##      pending 写入与解析、内容装载器把地图与战役注册进冻结注册表、错误输入正反例。

const CORE = preload("res://script/creator/map_editor_core.gd")
const PUBLISHER = preload("res://script/creator/mod_publisher.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const MOD_PACKAGE = preload("res://script/mod/mod_package.gd")
const MOD_STORE = preload("res://script/mod/mod_store.gd")
const MOD_REGISTRY = preload("res://script/mod/mod_registry.gd")
const MOD_CONTENT_LOADER = preload("res://script/mod/mod_content_loader.gd")

const MOD_ID := "check.publish"
const MAP_LOCAL := "street"
const OUT_ROOT := "user://creator/_check_published"
const STORE_ROOT := "user://mods_check"

var _checks: int = 0
var _fails: int = 0
var _tiles: Array = []


func _init() -> void:
	_run.call_deferred()


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
	print("[%s] %s" % ["PASS" if ok else "FAIL", label])


func _run() -> void:
	await process_frame
	_clean()
	TILE_CATALOG.load_catalog()
	_tiles = TILE_CATALOG.filter_tiles()
	_check(_tiles.size() > 4, "工具：图块目录可用")

	_check_publish_happy_path()
	_check_zip_structure()
	_check_install_and_enable()
	_check_idempotent_and_versioning()
	_check_content_registration()
	_check_negative_inputs()
	_clean()
	_finish()


func _finish() -> void:
	print("MOD_PUBLISH_CHECK: %d checks / %d failed" % [_checks, _fails])
	quit(0 if _fails == 0 else 1)


# ═══════════════════════════════════════
# 正常路径：画一张小图 → 发布
# ═══════════════════════════════════════

func _check_publish_happy_path() -> void:
	var doc: Dictionary = _sample_doc("我的街道", 1)
	var input: Dictionary = _input(doc, "1.0.0")
	var result: Dictionary = PUBLISHER.new().build(input, {"output_root": OUT_ROOT})
	_check(bool(result.get("ok", false)), "发布：合法地图可打包")
	_check(FileAccess.file_exists(str(result.get("zip_path", ""))), "发布：ZIP 落盘")
	_check(str(result.get("zip_path", "")).begins_with(OUT_ROOT), "发布：产物在指定输出根目录")
	_check(str(result.get("zip_path", "")).ends_with("%s-1.0.0.zip" % MOD_ID), "发布：包名带版本")
	var manifest: Dictionary = result.get("manifest", {})
	_check(str(manifest.get("id", "")) == MOD_ID, "发布：清单 id 正确")
	_check(str(manifest.get("type", "")) == "campaign", "发布：类型为战役")
	_check((manifest.get("required_capabilities", []) as Array).has("map.v1"), "发布：声明 map.v1")
	_check((manifest.get("required_capabilities", []) as Array).has("campaign.v1"), "发布：声明 campaign.v1")
	_check((manifest.get("required_capabilities", []) as Array).has("entity.spawn_zone.v1"), "发布：用了刷怪区就声明对应能力")
	_check(not (manifest.get("required_capabilities", []) as Array).has("entity.teleport.v1"),
		"发布：未用传送点不虚报能力")
	_check(bool((manifest.get("multiplayer", {}) as Dictionary).get("compatible", true)) == false,
		"发布：模组不宣称联机兼容")

	var describe: Dictionary = PUBLISHER.new().describe(input)
	_check(bool(describe.get("ok", false)), "预览：describe 可列出待发布内容")
	var files: Array = (describe.get("summary", {}) as Dictionary).get("files", [])
	var paths: Array = []
	for item: Variant in files:
		paths.append(str((item as Dictionary).get("path", "")))
	_check(paths.has("maps/%s.l3dmap" % MAP_LOCAL), "预览：包含地图文件")
	_check(paths.has("campaigns/campaign.json"), "预览：包含战役文件")
	_check(paths.has("preview.png"), "预览：包含预览图")

	## 清单要求 author/description 非空：留空时用占位值，而不是让作者卡在最后一步。
	var blank_meta: Dictionary = _input(_sample_doc("留空", 1), "1.0.0")
	blank_meta["author"] = ""
	blank_meta["description"] = ""
	var blank_result: Dictionary = PUBLISHER.new().build(blank_meta, {"output_root": OUT_ROOT})
	_check(bool(blank_result.get("ok", false)), "发布：作者/描述留空仍可打包")
	_check(str((blank_result.get("manifest", {}) as Dictionary).get("author", "")) == "匿名作者",
		"发布：留空作者写成占位作者")
	_check(not str((blank_result.get("manifest", {}) as Dictionary).get("description", "")).is_empty(),
		"发布：留空描述写成默认说明")

	## 同一输入两次构建应得到完全相同的字节：预览图与 ZIP 时间戳都不含随机量。
	var first: Dictionary = PUBLISHER.new().build(input, {"output_root": OUT_ROOT})
	var first_hash: String = FileAccess.get_sha256(str(first.get("zip_path", "")))
	var second: Dictionary = PUBLISHER.new().build(input, {"output_root": OUT_ROOT})
	var second_hash: String = FileAccess.get_sha256(str(second.get("zip_path", "")))
	_check(first_hash == second_hash, "发布：同输入重复构建字节一致（可复现）")


# ═══════════════════════════════════════
# 包结构：读取器能通过，预览图真的画了东西
# ═══════════════════════════════════════

func _check_zip_structure() -> void:
	var input: Dictionary = _input(_sample_doc("结构校验", 2), "1.0.0")
	var result: Dictionary = PUBLISHER.new().build(input, {"output_root": OUT_ROOT})
	var pkg: RefCounted = MOD_PACKAGE.new()
	_check(bool(pkg.call("open_package", str(result["zip_path"]))), "包：读取器打开成功")
	_check(bool(pkg.call("load_manifest")), "包：清单可解析并自校验")
	_check(str(pkg.call("mod_id")) == MOD_ID, "包：读取器拿到的 id 一致")
	var paths: Array = pkg.call("entry_paths")
	_check(paths.size() == 4, "包：共 4 个条目（清单+地图+战役+预览）")
	_check(paths.has("mod.json") and not paths.has("maps/") and not paths.has("campaigns/"),
		"包：没有目录条目，只有文件")

	var preview: PackedByteArray = pkg.call("read_entry", "preview.png", 2097152)
	_check(preview.size() > 8, "预览：能读出字节")
	_check(preview.size() <= 2097152, "预览：不超过 2MB")
	_check(preview[0] == 0x89 and preview[1] == 0x50 and preview[2] == 0x4E and preview[3] == 0x47,
		"预览：PNG magic 正确")
	if preview.size() >= 24:
		var width: int = (int(preview[16]) << 24) | (int(preview[17]) << 16) | (int(preview[18]) << 8) | int(preview[19])
		var height: int = (int(preview[20]) << 24) | (int(preview[21]) << 16) | (int(preview[22]) << 8) | int(preview[23])
		_check(width > 0 and width <= 1280 and height > 0 and height <= 720,
			"预览：尺寸 %dx%d 在 1280x720 内" % [width, height])
	var image: Image = Image.new()
	_check(image.load_png_from_buffer(preview) == OK, "预览：可解码为图像")
	if not image.is_empty():
		var colors: Dictionary = {}
		var step: int = maxi(1, image.get_width() / 32)
		for y: int in range(0, image.get_height(), step):
			for x: int in range(0, image.get_width(), step):
				colors[image.get_pixel(x, y).to_rgba32()] = true
		_check(colors.size() > 2, "预览：不是纯色，确实画上了图块（%d 色）" % colors.size())


# ═══════════════════════════════════════
# 安装 + pending
# ═══════════════════════════════════════

func _check_install_and_enable() -> void:
	_clean()
	var input: Dictionary = _input(_sample_doc("安装", 3), "1.0.0")
	var result: Dictionary = PUBLISHER.new().publish(input, {"output_root": OUT_ROOT, "store_root": STORE_ROOT})
	_check(bool(result.get("ok", false)), "安装：发布并安装成功")
	var installed: Dictionary = result.get("install", {})
	_check(bool(installed.get("ok", false)), "安装：安装结果 ok")
	_check(bool(installed.get("reused", true)) == false, "安装：首次安装不是复用")
	var dir: String = str(installed.get("dir", ""))
	_check(dir.begins_with(STORE_ROOT.path_join("installed")), "安装：落在 installed/<id>/<version>-<sha> 下")
	_check(FileAccess.file_exists(dir.path_join("mod.json")), "安装：目录内有清单原件")

	var store: RefCounted = MOD_STORE.new(STORE_ROOT)
	var verified: Dictionary = store.call("verify_installed", dir)
	_check(bool(verified.get("ok", false)), "安装：不可变目录复核通过")

	var scanned: Array = store.call("scan_installed")
	_check(scanned.size() == 1, "安装：扫描到一个版本")
	if scanned.size() == 1:
		_check(bool((scanned[0] as Dictionary).get("ok", false)), "安装：扫描条目核验通过")

	var pending: Dictionary = result.get("pending", {})
	_check(bool(pending.get("ok", false)), "启用：pending 写入成功")
	_check((pending.get("order", []) as Array).has(MOD_ID), "启用：order 含本模组")
	var resolved: Dictionary = store.call("resolve_pending_entries")
	_check(bool(resolved.get("ok", false)), "启用：pending 可解析回安装条目")
	_check((resolved.get("entries", []) as Array).size() == 1, "启用：解析出一个条目")

	var state: Dictionary = store.call("load_state")
	var active: Dictionary = (state["state"] as Dictionary).get("active", {})
	_check((active.get("mods", []) as Array).is_empty(), "启用：只写 pending，不动当前 active")


# ═══════════════════════════════════════
# 幂等与版本不可变
# ═══════════════════════════════════════

func _check_idempotent_and_versioning() -> void:
	_clean()
	var doc: Dictionary = _sample_doc("幂等", 4)
	var input: Dictionary = _input(doc, "1.0.0")
	var first: Dictionary = PUBLISHER.new().publish(input, {"output_root": OUT_ROOT, "store_root": STORE_ROOT})
	_check(bool(first.get("ok", false)), "幂等：首次发布成功")
	var second: Dictionary = PUBLISHER.new().publish(input, {"output_root": OUT_ROOT, "store_root": STORE_ROOT})
	_check(bool(second.get("ok", false)), "幂等：相同内容再次发布成功")
	_check(bool((second.get("install", {}) as Dictionary).get("reused", false)), "幂等：第二次复用同一安装目录")

	## 同版本改内容 → 必须失败，提示提升版本号（不静默覆盖）。
	var changed_input: Dictionary = _input(_sample_doc("幂等（改了名）", 4), "1.0.0")
	var changed: Dictionary = PUBLISHER.new().publish(changed_input, {"output_root": OUT_ROOT, "store_root": STORE_ROOT})
	_check(not bool(changed.get("ok", true)), "版本：同版本不同内容被拒绝")
	_check(PUBLISHER.join_errors(changed.get("errors", [])).contains("版本"), "版本：错误提示提到版本号")

	var bumped_input: Dictionary = _input(_sample_doc("幂等（改了名）", 4), "1.0.1")
	var bumped: Dictionary = PUBLISHER.new().publish(bumped_input, {"output_root": OUT_ROOT, "store_root": STORE_ROOT})
	_check(bool(bumped.get("ok", false)), "版本：提升版本后可安装")
	var store: RefCounted = MOD_STORE.new(STORE_ROOT)
	var scanned: Array = store.call("scan_installed")
	_check(scanned.size() == 2, "版本：两个版本并存，旧版本未被删除")

	## 同一次发布只应让 pending 里出现一次。
	var resolved: Dictionary = store.call("resolve_pending_entries")
	var ids: Array = []
	for item: Variant in resolved.get("entries", []):
		ids.append(str((item as Dictionary).get("id", "")))
	_check(ids.count(MOD_ID) == 1, "启用：pending 中同一模组只有一份")


# ═══════════════════════════════════════
# 内容注册：装好的包真的能被解析成战役
# ═══════════════════════════════════════

func _check_content_registration() -> void:
	_clean()
	var input: Dictionary = _input(_sample_doc("注册", 5), "2.0.0")
	var result: Dictionary = PUBLISHER.new().publish(input, {"output_root": OUT_ROOT, "store_root": STORE_ROOT})
	_check(bool(result.get("ok", false)), "注册：发布成功")

	var store: RefCounted = MOD_STORE.new(STORE_ROOT)
	var resolved: Dictionary = store.call("resolve_pending_entries")
	var entries: Array = resolved.get("entries", [])
	if entries.is_empty():
		_check(false, "注册：没有可解析条目")
		return
	var entry: Dictionary = entries[0]

	var registry: RefCounted = MOD_REGISTRY.new()
	_check(bool(registry.call("begin_mod", MOD_ID)), "注册：注册表开始事务")
	var loaded: Dictionary = MOD_CONTENT_LOADER.new().load_mod(entry, registry)
	_check(bool(loaded.get("ok", false)), "注册：内容装载器接受整包（%s）" % PUBLISHER.join_errors(loaded.get("errors", [])))
	_check(bool(registry.call("commit_mod")), "注册：事务提交")
	_check(registry.call("has", "map", "%s:%s" % [MOD_ID, MAP_LOCAL]), "注册：地图已登记")
	var campaign: Variant = registry.call("get_value", "campaign", "%s:campaign" % MOD_ID)
	_check(campaign is Dictionary, "注册：战役已登记")
	if campaign is Dictionary:
		var levels: Array = (campaign as Dictionary).get("levels", [])
		_check(levels.size() == 1 and str(levels[0]) == "mod://%s/%s" % [MOD_ID, MAP_LOCAL],
			"注册：关卡是 mod:// 键且指向本模组地图")
		_check(str((campaign as Dictionary).get("name", "")) == "检查用战役", "注册：战役名来自发布输入")

	## 预览图声明的能力与实际内容一致：没传送点就不该有传送能力。
	var manifest: Dictionary = entry.get("manifest", {})
	_check(not (manifest.get("required_capabilities", []) as Array).has("entity.teleport.v1"),
		"注册：能力清单不含未用到的传送")


# ═══════════════════════════════════════
# 反例
# ═══════════════════════════════════════

func _check_negative_inputs() -> void:
	var good: Dictionary = _sample_doc("反例", 6)

	var bad_id: Dictionary = _input(good, "1.0.0")
	bad_id["mod_id"] = "Bad/Mod"
	var r1: Dictionary = PUBLISHER.new().build(bad_id, {"output_root": OUT_ROOT})
	_check(not bool(r1.get("ok", true)), "反例：非法模组 ID 被拒")
	_check(PUBLISHER.join_errors(r1.get("errors", [])).contains("mod_id_invalid"), "反例：错误码是 mod_id_invalid")

	var no_maps: Dictionary = _input(good, "1.0.0")
	no_maps["maps"] = []
	var r2: Dictionary = PUBLISHER.new().build(no_maps, {"output_root": OUT_ROOT})
	_check(not bool(r2.get("ok", true)), "反例：没有地图被拒")
	_check(PUBLISHER.join_errors(r2.get("errors", [])).contains("maps_empty"), "反例：错误码是 maps_empty")

	var wrong_ns: Dictionary = _input(good, "1.0.0")
	var foreign: Dictionary = good.duplicate(true)
	foreign["id"] = "other.mod:%s" % MAP_LOCAL
	wrong_ns["maps"] = [{"local_id": MAP_LOCAL, "doc": foreign}]
	var r3: Dictionary = PUBLISHER.new().build(wrong_ns, {"output_root": OUT_ROOT})
	_check(not bool(r3.get("ok", true)), "反例：地图命名空间与模组不符被拒")
	_check(PUBLISHER.join_errors(r3.get("errors", [])).contains("map_doc_mod"), "反例：错误码是 map_doc_mod")

	var bad_version: Dictionary = _input(good, "1.0")
	var r4: Dictionary = PUBLISHER.new().build(bad_version, {"output_root": OUT_ROOT})
	_check(not bool(r4.get("ok", true)), "反例：版本号不是 MAJOR.MINOR.PATCH 被拒")
	_check(PUBLISHER.join_errors(r4.get("errors", [])).contains("version"), "反例：错误提到 version")

	## 地图文档本身违规（尺寸 0）必须在打包前被 map_doc 拦住，不能写进包里。
	var broken: Dictionary = _input(good, "1.0.0")
	var broken_doc: Dictionary = good.duplicate(true)
	broken_doc["size"] = {"w": 0, "h": 5}
	broken["maps"] = [{"local_id": MAP_LOCAL, "doc": broken_doc}]
	var r5: Dictionary = PUBLISHER.new().build(broken, {"output_root": OUT_ROOT})
	_check(not bool(r5.get("ok", true)), "反例：非法地图尺寸被拒")
	_check(PUBLISHER.join_errors(r5.get("errors", [])).contains("map_invalid"), "反例：错误码是 map_invalid")


# ═══════════════════════════════════════
# 夹具
# ═══════════════════════════════════════

## 用编辑器核心真的画一张 6x6 的小图：地面铺一种、装饰放一格、一个入口、一个刷怪区。
func _sample_doc(name: String, seed_index: int) -> Dictionary:
	var core: RefCounted = CORE.new()
	core.new_map(MOD_ID, MAP_LOCAL, name, 6, 6)
	var ground: Dictionary = _tiles[seed_index % _tiles.size()]
	var decor: Dictionary = _tiles[(seed_index + 1) % _tiles.size()]
	core.paint_rect(1, 1, 4, 4, "ground", str(ground["tile_id"]), int(ground["revision"]), true)
	core.set_tile(2, 2, "decor", str(decor["tile_id"]), int(decor["revision"]))
	core.set_spawn(3, 3)
	core.add_arrival("from_street", 1, 1)
	core.add_entity({"eid": "zone_a", "type": "spawn_zone", "x": 4, "y": 4, "parent": "actors"})
	return core.to_doc()


func _input(doc: Dictionary, version: String) -> Dictionary:
	return {
		"mod_id": MOD_ID,
		"mod_name": "检查用模组",
		"description": "发布链路验收",
		"author": "验收工具",
		"version": version,
		"campaign": {"local_id": "campaign", "name": "检查用战役", "description": "", "index": 0},
		"maps": [{"local_id": MAP_LOCAL, "doc": doc}],
	}


func _clean() -> void:
	_remove_tree(OUT_ROOT)
	_remove_tree(STORE_ROOT)


func _remove_tree(path: String) -> void:
	var dir: DirAccess = DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var name: String = dir.get_next()
	while not name.is_empty():
		var full: String = path.path_join(name)
		if dir.current_is_dir():
			_remove_tree(full)
		else:
			DirAccess.remove_absolute(ProjectSettings.globalize_path(full))
		name = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
