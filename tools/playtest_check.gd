extends SceneTree

## 原地试玩验收：文档落盘 / 子进程命令行 / 参数往返 / 路径白名单 / 预览装配前置
## 只写 `user://creator/playtest` 与本工具自己的临时目录，结束整棵删除。
## 运行：Godot --headless --path <项目> --script res://tools/playtest_check.gd
##
## 覆盖：prepare 落盘与读回、MapKey 与文档 id 同源、is_allowed_path 白名单（目录/扩展名/`..`/相对路径）、
##      command_line 形状、spawn 的 dry_run 与两类拒绝、parse_args 往返与三种失败、
##      cleanup_stale 只清同目录、request_document 的三条拒绝路径与 id 不匹配、
##      文档在真实目录下的离树构建、编辑器「试玩」按钮接线、playtest 场景可加载、
##      以及「试玩不写玩家存档」的源码断言。

const CORE = preload("res://script/creator/map_editor_core.gd")
const LAUNCHER = preload("res://script/creator/playtest_launcher.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const MAP_DOC_BUILDER = preload("res://script/map/map_doc_builder.gd")
const MAP_KEY = preload("res://script/map/map_key.gd")
const MAP_ROUTER = preload("res://script/map/map_router.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")

const TMP_ROOT := "user://_playtest_check"
const EDITOR_SCENE := "res://scene/creator/map_editor.tscn"
const HOST_SCENE := "res://scene/creator/playtest.tscn"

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
	_rmrf(LAUNCHER.ROOT_DIR)
	TILE_CATALOG.load_catalog()
	_check(TILE_CATALOG.tile_count() > 0, "工具：图块目录可用")

	_test_prepare()
	_test_paths()
	_test_command()
	_test_args()
	_test_cleanup()
	_test_router_gates()
	_test_build()
	await _test_editor_wiring()
	_test_host_scene()
	_test_source_guards()

	_rmrf(LAUNCHER.ROOT_DIR)
	_clean()
	_finish()


func _finish() -> void:
	print("PLAYTEST_CHECK: %d checks / %d failed" % [_checks, _fails])
	quit(0 if _fails == 0 else 1)


# ═══════════════════════════════════════ 文档准备

func _sample_core(mod_id: String = "playtest.demo", local_id: String = "draft") -> RefCounted:
	var core: RefCounted = CORE.new()
	core.new_map(mod_id, local_id, "试玩样例", 12, 9)
	var tiles: Array = TILE_CATALOG.filter_tiles()
	if not tiles.is_empty():
		var tile: Dictionary = tiles[0]
		for i: int in 6:
			core.set_tile(i, 1, "ground", str(tile["tile_id"]), int(tile["revision"]))
	core.set_spawn(2, 2)
	return core


func _test_prepare() -> void:
	var core: RefCounted = _sample_core()
	var doc: Dictionary = core.to_doc()
	_check(str(doc.get("id", "")) == "playtest.demo:draft", "准备：文档 id 形如 <mod_id>:<local_id>")

	var key: String = LAUNCHER.map_key_for(doc)
	_check(key == "mod://playtest.demo/draft", "准备：MapKey 由文档 id 同源生成")
	var parsed: Dictionary = MAP_KEY.parse(key)
	_check(bool(parsed.get("ok", false)) and str(parsed.get("kind", "")) == "mod", "准备：MapKey 可解析为模组键")

	var prepared: Dictionary = LAUNCHER.prepare(doc)
	_check(bool(prepared.get("ok", false)), "准备：落盘成功")
	_check(str(prepared.get("path", "")).begins_with(LAUNCHER.ROOT_DIR + "/"), "准备：写入试玩目录")
	_check(str(prepared.get("path", "")).ends_with("draft.l3dmap"), "准备：文件名取本地 id")
	_check(str(prepared.get("abs_path", "")).is_absolute_path(), "准备：给出绝对路径给子进程")
	_check(str(prepared.get("map_key", "")) == key, "准备：返回 MapKey 与 map_key_for 一致")

	var loaded: Dictionary = MAP_DOC.load_file(str(prepared["path"]))
	_check(bool(loaded.get("ok", false)), "准备：落盘文件可被文档装载器读回")
	if bool(loaded.get("ok", false)):
		var back: Dictionary = loaded["doc"]
		_check(str(back.get("id", "")) == "playtest.demo:draft", "准备：读回 id 不变")
		_check(int((back.get("size", {}) as Dictionary).get("w", 0)) == 12, "准备：读回尺寸不变")

	var empty: Dictionary = LAUNCHER.prepare({})
	_check(not bool(empty.get("ok", true)) and _has_code(empty, "doc_empty"), "准备：空文档被拒")

	var bad_id: Dictionary = MAP_DOC.load_file(str(prepared["path"]))
	if bool(bad_id.get("ok", false)):
		var broken: Dictionary = (bad_id["doc"] as Dictionary).duplicate(true)
		broken["id"] = "NoSlash"
		var rejected: Dictionary = LAUNCHER.prepare(broken)
		_check(not bool(rejected.get("ok", true)) and _has_code(rejected, "doc_id_invalid"), "准备：非法 id 被拒")

	## 文档 id 与请求键不同源：prepare 用 id 自己算键，所以这里只验 build 侧会拒。
	var mismatched: Dictionary = MAP_DOC.load_file(str(prepared["path"]))
	if bool(mismatched.get("ok", false)):
		var built: Dictionary = MAP_DOC_BUILDER.build(mismatched["doc"], {"map_key": "mod://other.mod/draft"})
		_check(not bool(built.get("ok", true)) and _has_code(built, "id_mod_mismatch"), "准备：id 与键不同源时构建被拒")


func _test_paths() -> void:
	var valid: String = LAUNCHER.ROOT_DIR.path_join("anything.l3dmap")
	_check(LAUNCHER.is_allowed_path(valid), "白名单：试玩目录内的 .l3dmap 通过")
	_check(LAUNCHER.is_allowed_path(ProjectSettings.globalize_path(valid)), "白名单：同一文件的绝对路径通过")
	_check(not LAUNCHER.is_allowed_path("user://saves/slot15.l3dmap"), "白名单：存档目录被拒")
	_check(not LAUNCHER.is_allowed_path("res://scene/creator/playtest.tscn"), "白名单：非 .l3dmap 被拒")
	_check(not LAUNCHER.is_allowed_path(LAUNCHER.ROOT_DIR + "/../maps/x.l3dmap"), "白名单：含 .. 被拒")
	_check(not LAUNCHER.is_allowed_path("creator/playtest/x.l3dmap"), "白名单：相对路径被拒")
	_check(not LAUNCHER.is_allowed_path(""), "白名单：空路径被拒")


func _test_command() -> void:
	var core: RefCounted = _sample_core()
	var prepared: Dictionary = LAUNCHER.prepare(core.to_doc())
	_check(bool(prepared.get("ok", false)), "命令行：准备样例")
	var cmd: PackedStringArray = LAUNCHER.command_line(str(prepared["path"]))
	_check(cmd.size() >= 6, "命令行：参数个数足够")
	_check(cmd[0] == OS.get_executable_path(), "命令行：首项是可执行文件")
	_check(cmd[1] == "--path", "命令行：显式指定项目路径")
	_check(cmd[3] == LAUNCHER.SCENE_PATH, "命令行：运行试玩场景")
	_check(cmd[4] == "--", "命令行：用户参数在分隔符之后")
	_check(cmd[5] == LAUNCHER.ARG_PREFIX + str(prepared["abs_path"]), "命令行：携带绝对试玩路径")

	var dry: Dictionary = LAUNCHER.spawn(str(prepared["path"]), true)
	_check(bool(dry.get("ok", false)), "启动：dry_run 成功")
	_check(int(dry.get("pid", 0)) == -1, "启动：dry_run 不起进程")
	_check((dry.get("command", PackedStringArray()) as PackedStringArray).size() == cmd.size(), "启动：dry_run 返回同一套命令行")

	var outside: Dictionary = LAUNCHER.spawn("user://saves/whatever.l3dmap", true)
	_check(not bool(outside.get("ok", true)), "启动：目录外路径被拒")
	_check(_contains_text(outside.get("errors", []), "试玩文件必须在"), "启动：拒绝原因指向目录约束")

	var missing: Dictionary = LAUNCHER.spawn(LAUNCHER.ROOT_DIR.path_join("no_such_map.l3dmap"), true)
	_check(not bool(missing.get("ok", true)), "启动：不存在的试玩文件被拒")


func _test_args() -> void:
	var core: RefCounted = _sample_core()
	var prepared: Dictionary = LAUNCHER.prepare(core.to_doc())
	var abs_path: String = str(prepared["abs_path"])

	var ok_args: Dictionary = LAUNCHER.parse_args(PackedStringArray(["--unrelated", LAUNCHER.ARG_PREFIX + abs_path]))
	_check(bool(ok_args.get("ok", false)), "参数：能从中挑出试玩路径")
	_check(str(ok_args.get("doc_path", "")) == abs_path, "参数：路径原样返回")

	var none: Dictionary = LAUNCHER.parse_args(PackedStringArray(["--unrelated"]))
	_check(not bool(none.get("ok", true)) and _contains_text(none.get("errors", []), "缺少"), "参数：缺参数时失败")

	var evil: Dictionary = LAUNCHER.parse_args(PackedStringArray([LAUNCHER.ARG_PREFIX + "/tmp/evil.l3dmap"]))
	_check(not bool(evil.get("ok", true)), "参数：目录外路径失败")

	var ghost: Dictionary = LAUNCHER.parse_args(PackedStringArray([
		LAUNCHER.ARG_PREFIX + ProjectSettings.globalize_path(LAUNCHER.ROOT_DIR.path_join("ghost.l3dmap")),
	]))
	_check(not bool(ghost.get("ok", true)) and _contains_text(ghost.get("errors", []), "不存在"), "参数：文件不存在时失败")


func _test_cleanup() -> void:
	var keep: String = LAUNCHER.ROOT_DIR.path_join("keep_me.l3dmap")
	var drop: String = LAUNCHER.ROOT_DIR.path_join("drop_me.l3dmap")
	_check(bool(LAUNCHER.prepare(_sample_core("playtest.demo", "keep_me").to_doc()).get("ok", false)), "清理：写保留文件")
	_check(bool(LAUNCHER.prepare(_sample_core("playtest.demo", "drop_me").to_doc()).get("ok", false)), "清理：写待清文件")
	var removed: int = LAUNCHER.cleanup_stale(keep)
	_check(removed >= 1, "清理：删掉了同目录旧文件")
	_check(FileAccess.file_exists(keep), "清理：保留文件仍在")
	_check(not FileAccess.file_exists(drop), "清理：待清文件已不存在")


func _test_router_gates() -> void:
	var core: RefCounted = _sample_core()
	var prepared: Dictionary = LAUNCHER.prepare(core.to_doc())
	var path: String = str(prepared["path"])
	var key: String = str(prepared["map_key"])

	var err_key: Error = MAP_ROUTER.request_document(self, path, "res://scene/maps/x.tscn")
	_check(err_key == ERR_INVALID_PARAMETER, "路由：非模组键被拒")
	_check(str(MAP_ROUTER.last_error().get("code", "")) == "preview_key_invalid", "路由：拒绝原因指向键")

	var err_path: Error = MAP_ROUTER.request_document(self, "user://saves/copy.l3dmap", key)
	_check(err_path == ERR_INVALID_PARAMETER, "路由：目录外文档被拒")
	_check(str(MAP_ROUTER.last_error().get("code", "")) == "preview_path_invalid", "路由：拒绝原因指向路径")

	var err_missing: Error = MAP_ROUTER.request_document(self, LAUNCHER.ROOT_DIR.path_join("ghost.l3dmap"), key)
	_check(err_missing == ERR_INVALID_PARAMETER, "路由：不存在的文档被拒（不进装配）")

	var err_mismatch: Error = MAP_ROUTER.request_document(self, path, "mod://other.mod/draft")
	_check(err_mismatch == ERR_CANT_OPEN, "路由：键与文档 id 不同源时拒绝装配")
	_check(str(MAP_ROUTER.last_error().get("code", "")) == "id_mod_mismatch", "路由：拒绝原因来自文档校验")


func _test_build() -> void:
	var core: RefCounted = _sample_core()
	var prepared: Dictionary = LAUNCHER.prepare(core.to_doc())
	var loaded: Dictionary = MAP_DOC.load_file(str(prepared["path"]))
	_check(bool(loaded.get("ok", false)), "构建：样例文档可读")
	if not bool(loaded.get("ok", false)):
		return
	var built: Dictionary = MAP_DOC_BUILDER.build(loaded["doc"], {"map_key": str(prepared["map_key"])})
	_check(bool(built.get("ok", false)), "构建：离树构建成功")
	var map: Variant = built.get("map", null)
	_check(map is Node2D, "构建：产出地图节点")
	if map is Node2D:
		var node: Node2D = map
		_check(node.get_node_or_null("PlayerSpawn") != null, "构建：出生点存在")
		_check(node.get("map_key") == str(prepared["map_key"]), "构建：地图身份写的是试玩键")
		_check(node.get_node_or_null("ground") != null, "构建：地面层已生成")
		node.free()
	_check(not bool(built.get("errors", []).size() > 0), "构建：无错误")


# ═══════════════════════════════════════ 编辑器接线

func _test_editor_wiring() -> void:
	var packed: PackedScene = load(EDITOR_SCENE) as PackedScene
	_check(packed != null, "编辑器：场景可加载")
	if packed == null:
		return
	var editor: Control = packed.instantiate() as Control
	root.add_child(editor)
	await process_frame
	_check(editor.has_method("playtest"), "编辑器：暴露 playtest()")

	var result: Dictionary = editor.call("playtest", true)
	_check(bool(result.get("ok", false)), "编辑器：dry_run 试玩准备成功")
	_check(int(result.get("pid", 0)) == -1, "编辑器：dry_run 不真起进程")
	_check(str(result.get("map_key", "")).begins_with("mod://"), "编辑器：试玩键是模组形态")
	_check(str(result.get("path", "")).begins_with(LAUNCHER.ROOT_DIR + "/"), "编辑器：写在试玩目录")
	var cmd: PackedStringArray = result.get("command", PackedStringArray())
	_check(cmd.size() >= 6 and cmd[3] == LAUNCHER.SCENE_PATH, "编辑器：命令行指向试玩场景")

	var last: Dictionary = editor.call("last_playtest_result")
	_check(str(last.get("map_key", "")) == str(result.get("map_key", "")), "编辑器：结果可回读")

	editor.queue_free()
	await process_frame


func _test_host_scene() -> void:
	var packed: PackedScene = load(HOST_SCENE) as PackedScene
	_check(packed != null, "垫片：playtest 场景可加载")
	if packed == null:
		return
	var node: Node = packed.instantiate()
	_check(node != null and node.name == "PlaytestHost", "垫片：根节点名正确")
	_check(node.get_script() != null, "垫片：挂了脚本")
	_check(node.has_method("_fail"), "垫片：有失败面板入口")
	node.free()


func _test_source_guards() -> void:
	var host_src: String = FileAccess.get_file_as_string("res://script/creator/playtest_host.gd")
	_check(not host_src.is_empty(), "源码：垫片可读")
	_check(not host_src.contains("save_to_slot"), "源码：垫片不写存档槽")
	_check(not host_src.contains("Global.save"), "源码：垫片不调全局存档")
	_check(not host_src.contains("change_scene_to"), "源码：垫片不改场景（交给 GameSession）")

	var launcher_src: String = FileAccess.get_file_as_string("res://script/creator/playtest_launcher.gd")
	_check(launcher_src.contains("user://creator/playtest"), "源码：试玩目录固定")
	_check(not launcher_src.contains("user://saves"), "源码：启动器不碰存档目录")

	var router_src: String = FileAccess.get_file_as_string("res://script/map/map_router.gd")
	_check(router_src.contains("request_document"), "源码：路由暴露预览入口")
	_check(router_src.contains("_is_creator_path"), "源码：预览入口有路径白名单")


# ═══════════════════════════════════════ 工具

func _has_code(result: Dictionary, code: String) -> bool:
	for item: Variant in result.get("errors", []):
		if item is Dictionary and str((item as Dictionary).get("code", "")) == code:
			return true
	return false


func _contains_text(items: Variant, needle: String) -> bool:
	if not (items is Array):
		return str(items).contains(needle)
	for item: Variant in items:
		if str(item).contains(needle):
			return true
	return false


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
