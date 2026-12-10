extends SceneTree

## Studio 外壳验收：项目列表 / 新建 / 打开 / 页签切换 / 懒加载 / 坏文件容错
## 只写 `user://_studio_check`，结束整棵删除；不碰玩家 `user://creator/maps`。
## 运行：Godot --headless --path <项目> --script res://tools/studio_check.gd
##
## 覆盖：场景与公开 API、项目目录可替换、空目录提示、新建落盘与列表回读、
##      坏 JSON 与缺 id 的文件被列出但不阻断、非 .l3dmap 被忽略、打开项目与打开失败、
##      页签切换与子页面可见性、模组页懒加载、新建面板字段往返与非法输入、
##      编辑器保存信号、以及「外壳不跳场景」源码断言。

const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")

const TMP_ROOT := "user://_studio_check"
const SCENE := "res://scene/creator/studio.tscn"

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

	var packed: PackedScene = load(SCENE) as PackedScene
	_check(packed != null, "外壳：场景可加载")
	if packed == null:
		_finish()
		return

	var studio: Control = packed.instantiate() as Control
	_check(studio != null, "外壳：可实例化")
	if studio == null:
		_finish()
		return
	## 入树前换目录：`_ready` 里的刷新就会落到临时目录，不创建玩家目录。
	studio.call("set_project_dir", TMP_ROOT)
	root.add_child(studio)
	await process_frame

	_check(studio.name == "Studio", "外壳：根节点名正确")
	_check(studio.call("project_dir") == TMP_ROOT, "外壳：项目目录可替换")
	_check(studio.call("current_tab") == "projects", "外壳：默认页签是项目")
	_check(studio.call("project_rows").is_empty(), "列表：空目录没有项目")
	_check(studio.call("current_mods_page") == null, "懒加载：未切到模组页前不建模组页")
	_check(studio.call("current_editor") == null, "懒加载：未打开项目前不建编辑器")

	_test_create(studio)
	_test_rows(studio)
	_test_bad_files(studio)
	_test_open(studio)
	_test_tabs(studio)
	_test_new_panel(studio)
	_test_signal(studio)
	_test_source()

	studio.queue_free()
	await process_frame
	_clean()
	_finish()


func _finish() -> void:
	print("STUDIO_CHECK: %d checks / %d failed" % [_checks, _fails])
	quit(0 if _fails == 0 else 1)


# ═══════════════════════════════════════ 项目

func _test_create(studio: Control) -> void:
	var made: Dictionary = studio.call("create_project", "studio.demo", "first_map", "第一张", 20, 15)
	_check(bool(made.get("ok", false)), "新建：返回成功")
	var path: String = str(made.get("path", ""))
	_check(path == TMP_ROOT.path_join("first_map.l3dmap"), "新建：落在项目目录且按本地 id 命名")
	_check(FileAccess.file_exists(path), "新建：文件已落盘")
	_check(str(studio.call("current_project_path")) == path, "新建：自动成为当前项目")
	_check(studio.call("current_editor") != null, "新建：编辑器已实例化")

	var editor: Control = studio.call("current_editor")
	_check(editor.get_parent() != null and editor.name == "MapEditorPage", "新建：编辑器挂在内容区")
	var core: Variant = editor.get("core")
	_check(core != null and str(core.get("map_id")) == "studio.demo:first_map", "新建：编辑器载入的是这张图")
	_check(core != null and int(core.get("width")) == 20, "新建：尺寸按输入")

	var rejected: Dictionary = studio.call("create_project", "Bad Id", "x", "坏", 8, 8)
	_check(not bool(rejected.get("ok", true)), "新建：非法模组 ID 被拒")
	_check((studio.call("last_action").get("errors", []) as Array).size() > 0, "新建：失败带原因")

	## 同名覆盖会把当前未保存的图连同磁盘文件一起干掉，必须提前挡住。
	var size_before: int = FileAccess.get_file_as_bytes(path).size()
	var dup: Dictionary = studio.call("create_project", "studio.demo", "first_map", "重名", 30, 30)
	_check(not bool(dup.get("ok", true)), "新建：同名地图被拒")
	_check(str(dup.get("errors", [])).contains("同名"), "新建：拒绝原因说明同名")
	_check(FileAccess.get_file_as_bytes(path).size() == size_before, "新建：被拒时不覆盖原文件")
	_check(str(studio.call("current_project_path")) == path, "新建：被拒时不切换当前项目")


func _test_rows(studio: Control) -> void:
	var rows: Array = studio.call("refresh_projects")
	_check(rows.size() == 1, "列表：一个项目")
	if rows.is_empty():
		return
	var row: Dictionary = rows[0]
	_check(bool(row.get("ok", false)), "列表：项目可用")
	_check(str(row.get("id", "")) == "studio.demo:first_map", "列表：读到文档 id")
	_check(str(row.get("name", "")) == "第一张", "列表：读到显示名")
	_check(int(row.get("w", 0)) == 20 and int(row.get("h", 0)) == 15, "列表：读到尺寸")
	_check(str(row.get("path", "")) == TMP_ROOT.path_join("first_map.l3dmap"), "列表：路径正确")

	## 非 .l3dmap 不该出现在列表里。
	_write_text(TMP_ROOT.path_join("note.txt"), "hello")
	var after: Array = studio.call("refresh_projects")
	_check(after.size() == 1, "列表：忽略非 .l3dmap 文件")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_ROOT.path_join("note.txt")))


func _test_bad_files(studio: Control) -> void:
	_write_text(TMP_ROOT.path_join("broken.l3dmap"), "{ this is not json")
	_write_text(TMP_ROOT.path_join("noid.l3dmap"), "{\"size\":{\"w\":4,\"h\":4}}")
	var rows: Array = studio.call("refresh_projects")
	_check(rows.size() == 3, "坏文件：仍被列出来（不藏起来）")

	var broken: Dictionary = _find(rows, "broken.l3dmap")
	_check(not broken.is_empty(), "坏文件：坏 JSON 有一行")
	_check(not bool(broken.get("ok", true)), "坏文件：标记为不可用")
	_check(not str(broken.get("error", "")).is_empty(), "坏文件：给出原因")

	var noid: Dictionary = _find(rows, "noid.l3dmap")
	_check(not noid.is_empty() and not bool(noid.get("ok", true)), "坏文件：缺 id/尺寸标记不可用")

	var good: Dictionary = _find(rows, "first_map.l3dmap")
	_check(not good.is_empty() and bool(good.get("ok", false)), "坏文件：不影响正常项目")

	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_ROOT.path_join("broken.l3dmap")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_ROOT.path_join("noid.l3dmap")))
	studio.call("refresh_projects")


func _test_open(studio: Control) -> void:
	var path: String = TMP_ROOT.path_join("first_map.l3dmap")
	var opened: Dictionary = studio.call("open_project", path)
	_check(bool(opened.get("ok", false)), "打开：成功")
	_check(str(studio.call("current_project_path")) == path, "打开：当前项目更新")

	var before: String = str(studio.call("current_project_path"))
	var missing: Dictionary = studio.call("open_project", TMP_ROOT.path_join("ghost.l3dmap"))
	_check(not bool(missing.get("ok", true)), "打开：不存在的项目失败")
	_check(str(studio.call("current_project_path")) == before, "打开：失败不改变当前项目")
	_check(not bool(studio.call("last_action").get("ok", true)), "打开：last_action 记录失败")


func _test_tabs(studio: Control) -> void:
	studio.call("switch_tab", "mods")
	_check(studio.call("current_tab") == "mods", "页签：切到模组")
	var mods: Control = studio.call("current_mods_page")
	_check(mods != null, "页签：模组页按需实例化")
	if mods != null:
		_check(mods.visible, "页签：模组页可见")

	studio.call("switch_tab", "projects")
	_check(studio.call("current_tab") == "projects", "页签：切回项目")
	var editor: Control = studio.call("current_editor")
	_check(editor != null and editor.visible, "页签：编辑器重新可见")
	if mods != null:
		_check(not mods.visible, "页签：模组页隐藏")

	studio.call("switch_tab", "nope")
	_check(studio.call("current_tab") == "projects", "页签：未知页签被忽略")


func _test_new_panel(studio: Control) -> void:
	studio.call("open_new_map_panel")
	_check(bool(studio.call("is_new_map_panel_open")), "新建面板：可打开")
	_check(str(studio.call("new_field", "mod_id")) == "author.my_map", "新建面板：带默认模组 ID")

	studio.call("set_new_field", "mod_id", "studio.other")
	_check(str(studio.call("new_field", "mod_id")) == "studio.other", "新建面板：字段可写可读")
	studio.call("set_new_field", "local_id", "second_map")
	studio.call("set_new_field", "name", "第二张")
	studio.call("set_new_field", "width", "24")
	studio.call("set_new_field", "height", "18")

	var made: Dictionary = studio.call("submit_new_map")
	_check(bool(made.get("ok", false)), "新建面板：提交成功")
	_check(not bool(studio.call("is_new_map_panel_open")), "新建面板：成功后关闭")
	_check(str(made.get("path", "")) == TMP_ROOT.path_join("second_map.l3dmap"), "新建面板：用面板字段落盘")
	_check(studio.call("project_rows").size() == 2, "新建面板：列表多一项")

	studio.call("open_new_map_panel")
	studio.call("set_new_field", "mod_id", "BAD ID")
	var bad: Dictionary = studio.call("submit_new_map")
	_check(not bool(bad.get("ok", true)), "新建面板：非法 ID 被拒")
	_check(bool(studio.call("is_new_map_panel_open")), "新建面板：失败时保持打开")
	studio.call("close_new_map_panel")
	_check(not bool(studio.call("is_new_map_panel_open")), "新建面板：可手动关闭")


func _test_signal(studio: Control) -> void:
	var editor: Control = studio.call("current_editor")
	_check(editor != null and editor.has_signal("project_saved"), "信号：编辑器会通知保存完成")
	var rows_before: int = studio.call("project_rows").size()
	## 覆盖当前项目自身：保存是同步的，`project_saved` 立刻触发外壳刷新。
	editor.call("save_map", TMP_ROOT.path_join("first_map.l3dmap"))
	_check(studio.call("project_rows").size() == rows_before, "信号：保存后列表数量不变（原地更新）")


func _test_source() -> void:
	var src: String = FileAccess.get_file_as_string("res://script/creator/studio.gd")
	_check(not src.is_empty(), "源码：外壳可读")
	_check(src.contains("_ensure_editor"), "源码：编辑器懒加载")
	_check(src.contains("_ensure_mods"), "源码：模组页懒加载")
	_check(src.contains("set_project_dir"), "源码：项目目录可替换")
	_check(not src.contains("change_scene_to"), "源码：外壳不跳场景（子页面嵌入）")
	_check(not src.contains("user://saves"), "源码：外壳不碰存档目录")


# ═══════════════════════════════════════ 工具

func _find(rows: Array, file: String) -> Dictionary:
	for row: Dictionary in rows:
		if str(row.get("file", "")) == file:
			return row
	return {}


func _write_text(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file != null:
		file.store_string(text)
		file.close()


func _clean() -> void:
	_rmrf(TMP_ROOT)


func _rmrf(path: String) -> void:
	var dir: DirAccess = DirAccess.open(path)
	if dir == null:
		return
	for name: String in dir.get_files():
		dir.remove(name)
	for name: String in dir.get_directories():
		_rmrf(path.path_join(name))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
