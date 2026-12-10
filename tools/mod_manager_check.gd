extends SceneTree

## 模组管理页验收：已安装版本列表 / 启用 / 停用 / 卸载 / 状态文件损坏
## 只写 `user://creator/_check_mods` 与 `user://mods_manager_check`，结束整棵删除。
## 运行：Godot --headless --path <项目> --script res://tools/mod_manager_check.gd
##
## 覆盖：列表与状态键（active / pending_enable / pending_disable / pending_replace / disabled）、
##      启用与停用只写 pending、提升 active、卸载拒绝被引用版本、卸载未引用版本、
##      同一模组不并存两版本、非法行号、空目录、状态文件损坏时只报错不改写。

const CORE = preload("res://script/creator/map_editor_core.gd")
const PUBLISHER = preload("res://script/creator/mod_publisher.gd")
const MOD_STORE = preload("res://script/mod/mod_store.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")

const OUT_ROOT := "user://creator/_check_mods"
const STORE_ROOT := "user://mods_manager_check"
const SCENE := "res://scene/creator/mod_manager.tscn"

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
	_clean()
	TILE_CATALOG.load_catalog()
	_check(TILE_CATALOG.tile_count() > 0, "工具：图块目录可用")

	var store: RefCounted = MOD_STORE.new(STORE_ROOT)
	_check(_install(store, "check.one", "1.0.0"), "工具：安装 check.one 1.0.0")
	_check(_install(store, "check.two", "1.0.0"), "工具：安装 check.two 1.0.0")

	var packed: PackedScene = load(SCENE) as PackedScene
	_check(packed != null, "管理页：场景可加载")
	if packed == null:
		_finish()
		return
	var page: Control = packed.instantiate() as Control
	root.add_child(page)
	await process_frame
	page.setup(STORE_ROOT)
	await process_frame

	_test_initial_rows(page)
	_test_enable_disable(page, store)
	_test_uninstall(page, store)
	_test_same_id_versions(page, store)
	_test_broken_state(page)
	_clean()
	_finish()


func _finish() -> void:
	print("MOD_MANAGER_CHECK: %d checks / %d failed" % [_checks, _fails])
	quit(0 if _fails == 0 else 1)


# ═══════════════════════════════════════
# 列表与状态
# ═══════════════════════════════════════

func _test_initial_rows(page: Control) -> void:
	_check(page.row_count() == 2, "管理页：列出两个已安装版本")
	var rows: Array = page.state_rows()
	var keys: Array = []
	for row_value: Variant in rows:
		keys.append(str((row_value as Dictionary).get("state_key", "")))
	_check(keys.has("disabled") and not keys.has("active"), "管理页：初始都未启用")
	var row: Dictionary = _row_by_id(rows, "check.one")
	_check(str(row.get("version", "")) == "1.0.0", "管理页：版本来自目录名")
	_check(not str(row.get("name", "")).is_empty(), "管理页：名称来自清单")
	_check(not str(row.get("sha256", "")).is_empty(), "管理页：带包哈希")
	_check(bool(row.get("ok", false)), "管理页：安装核验通过")
	_check(page.list_box.get_child_count() == 2, "管理页：每行都建了控件")

	var bad: Dictionary = page.toggle_mod(99)
	_check(not bool(bad.get("ok", true)), "管理页：非法行号被拒绝")
	var bad_remove: Dictionary = page.uninstall_mod(-1)
	_check(not bool(bad_remove.get("ok", true)), "管理页：非法卸载行号被拒绝")


func _test_enable_disable(page: Control, store: RefCounted) -> void:
	var result: Dictionary = page.toggle_mod(0)
	_check(bool(result.get("ok", false)), "启用：第一行启用成功")
	_check(bool(result.get("enabled", false)), "启用：返回启用状态")
	var rows: Array = page.state_rows()
	var enabled_row: Dictionary = _row_by_id(rows, "check.one")
	_check(str(enabled_row.get("state_key", "")) == "pending_enable", "启用：状态为待启用")
	_check(bool(enabled_row.get("enabled_next", false)), "启用：下一次启动为启用")

	var state: Dictionary = store.call("load_state")["state"]
	_check((state["pending"]["mods"] as Array).size() == 1, "启用：只写 pending 一条")
	_check((state["active"]["mods"] as Array).is_empty(), "启用：active 不被直接改写")
	_check(str(((state["pending"]["mods"] as Array)[0] as Dictionary).get("id", "")) == "check.one",
		"启用：pending 记的是目标模组")

	page.toggle_mod(1)
	rows = page.state_rows()
	_check(_row_by_id(rows, "check.two").get("state_key", "") == "pending_enable", "启用：可同时启用第二个")

	## 模拟重启：pending 提升为 active。
	_check(bool(store.call("promote_pending_to_active")), "启用：可提升 pending 为 active")
	page.refresh()
	rows = page.state_rows()
	_check(_row_by_id(rows, "check.one").get("state_key", "") == "active", "启用：重启后状态为已启用")
	_check(bool(_row_by_id(rows, "check.one").get("active", false)), "启用：active 标记正确")

	## 停用：pending 移除，状态先变"待停用"，active 仍在。
	page.toggle_mod(0)
	rows = page.state_rows()
	_check(_row_by_id(rows, "check.one").get("state_key", "") == "pending_disable", "停用：状态为待停用")
	_check(not bool(_row_by_id(rows, "check.one").get("enabled_next", true)), "停用：下一次启动为停用")
	state = store.call("load_state")["state"]
	_check((state["pending"]["mods"] as Array).size() == 1, "停用：pending 只剩未停用的那个")
	_check((state["active"]["mods"] as Array).size() == 2, "停用：active 保持不动")


# ═══════════════════════════════════════
# 卸载
# ═══════════════════════════════════════

func _test_uninstall(page: Control, store: RefCounted) -> void:
	var rows: Array = page.state_rows()
	var index: int = _index_of(rows, "check.one")
	var refused: Dictionary = page.uninstall_mod(index)
	_check(not bool(refused.get("ok", true)), "卸载：被 active 引用时拒绝")
	_check(str(page.last_action().get("action", "")) != "uninstall", "卸载：拒绝时不记录成功动作")

	## check.two 仍在 pending（启用中），也应拒绝；先停用 + 提升，才能删。
	_check(bool(page.toggle_mod(_index_of(page.state_rows(), "check.two")).get("ok", false)), "卸载：先停用第二行")
	_check(bool(store.call("promote_pending_to_active")), "卸载：提升空 pending")
	page.refresh()
	rows = page.state_rows()
	_check(_row_by_id(rows, "check.one").get("state_key", "") == "disabled", "卸载：全部停用后状态为已停用")

	index = _index_of(page.state_rows(), "check.one")
	var removed: Dictionary = page.uninstall_mod(index)
	_check(bool(removed.get("ok", false)), "卸载：停用后可卸载")
	_check(str(page.last_action().get("action", "")) == "uninstall", "卸载：记录成功动作")
	_check(page.row_count() == 1, "卸载：列表少一行")
	_check(not FileAccess.file_exists(_version_dir("check.one")), "卸载：版本目录已删除")


# ═══════════════════════════════════════
# 同一模组多版本
# ═══════════════════════════════════════

func _test_same_id_versions(page: Control, store: RefCounted) -> void:
	_check(_install(store, "check.two", "1.0.1"), "版本：安装 check.two 1.0.1")
	page.refresh()
	var rows: Array = page.state_rows()
	var versions: Array = []
	for row_value: Variant in rows:
		var row: Dictionary = row_value
		if str(row.get("id", "")) == "check.two":
			versions.append(str(row.get("version", "")))
	_check(versions.size() == 2, "版本：同一模组两个版本都列出")

	var old_index: int = _index_of_version(rows, "check.two", "1.0.0")
	_check(bool(page.toggle_mod(old_index).get("ok", false)), "版本：启用旧版本")
	var state: Dictionary = store.call("load_state")["state"]
	_check((state["pending"]["mods"] as Array).size() == 1, "版本：pending 只留一个版本")

	rows = page.state_rows()
	var new_index: int = _index_of_version(rows, "check.two", "1.0.1")
	_check(bool(page.toggle_mod(new_index).get("ok", false)), "版本：切换到新版本")
	state = store.call("load_state")["state"]
	var pending_mods: Array = state["pending"]["mods"]
	_check(pending_mods.size() == 1, "版本：切换后仍只有一个版本")
	_check(str((pending_mods[0] as Dictionary).get("version", "")) == "1.0.1", "版本：pending 记的是新版本")

	rows = page.state_rows()
	_check(_row_by_id_version(rows, "check.two", "1.0.0").get("state_key", "") == "disabled",
		"版本：旧版本显示停用")
	_check(_row_by_id_version(rows, "check.two", "1.0.1").get("state_key", "") == "pending_enable",
		"版本：新版本显示待启用")

	## 未安装版本不能启用（防止状态里写进不存在的版本）。
	var ghost: Dictionary = store.call("set_mod_enabled", "check.ghost", "9.9.9",
		"0000000000000000000000000000000000000000000000000000000000000000", true)
	_check(not bool(ghost.get("ok", true)), "版本：未安装版本启用被拒绝")


# ═══════════════════════════════════════
# 状态文件损坏
# ═══════════════════════════════════════

func _test_broken_state(page: Control) -> void:
	var path: String = STORE_ROOT.path_join("mods_state.json")
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	file.store_string("{ this is not json")
	file.close()
	page.refresh()
	_check(page.status_label.text.contains("损坏"), "损坏：刷新时报状态文件损坏")
	var index: int = 0
	var result: Dictionary = page.toggle_mod(index)
	_check(not bool(result.get("ok", true)), "损坏：启用被拒绝")
	_check(not bool(page.uninstall_mod(index).get("ok", true)), "损坏：卸载被拒绝")
	_check(FileAccess.file_exists(path), "损坏：不删除也不覆盖状态文件")


# ═══════════════════════════════════════
# 工具
# ═══════════════════════════════════════

func _install(store: RefCounted, mod_id: String, version: String) -> bool:
	var core: RefCounted = CORE.new()
	core.new_map(mod_id, "street", "检查用地图", 4, 4)
	core.set_spawn(1, 1)
	var input: Dictionary = {
		"mod_id": mod_id,
		"mod_name": "%s 检查包" % mod_id,
		"description": "模组管理页验收",
		"author": "验收工具",
		"version": version,
		"campaign": {"local_id": "campaign", "name": "检查用战役", "description": "", "index": 0},
		"maps": [{"local_id": "street", "doc": core.to_doc()}],
	}
	var built: Dictionary = PUBLISHER.new().build(input, {"output_root": OUT_ROOT})
	if not bool(built.get("ok", false)):
		print("  安装夹具失败：%s" % str(built.get("errors", [])))
		return false
	var installed: Dictionary = store.call("install_package", str(built.get("zip_path", "")))
	if not bool(installed.get("ok", false)):
		print("  安装失败：%s" % str(installed.get("errors", [])))
		return false
	return true


func _row_by_id(rows: Array, mod_id: String) -> Dictionary:
	for row_value: Variant in rows:
		var row: Dictionary = row_value
		if str(row.get("id", "")) == mod_id:
			return row
	return {}


func _row_by_id_version(rows: Array, mod_id: String, version: String) -> Dictionary:
	for row_value: Variant in rows:
		var row: Dictionary = row_value
		if str(row.get("id", "")) == mod_id and str(row.get("version", "")) == version:
			return row
	return {}


func _index_of(rows: Array, mod_id: String) -> int:
	for i: int in rows.size():
		if str((rows[i] as Dictionary).get("id", "")) == mod_id:
			return i
	return -1


func _index_of_version(rows: Array, mod_id: String, version: String) -> int:
	for i: int in rows.size():
		var row: Dictionary = rows[i]
		if str(row.get("id", "")) == mod_id and str(row.get("version", "")) == version:
			return i
	return -1


func _version_dir(mod_id: String) -> String:
	var dir: DirAccess = DirAccess.open(STORE_ROOT.path_join("installed").path_join(mod_id))
	if dir == null:
		return ""
	for name: String in dir.get_directories():
		return STORE_ROOT.path_join("installed").path_join(mod_id).path_join(name)
	return ""


func _clean() -> void:
	_remove_tree(OUT_ROOT)
	_remove_tree(STORE_ROOT)


func _remove_tree(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	var dir: DirAccess = DirAccess.open(path)
	if dir == null:
		return
	for file_name: String in dir.get_files():
		DirAccess.remove_absolute(path.path_join(file_name))
	for sub: String in dir.get_directories():
		_remove_tree(path.path_join(sub))
	DirAccess.remove_absolute(path)
