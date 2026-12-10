extends SceneTree

## 战役编辑器验收：多图顺序 / 跨图引用 / 整章发布 / Studio 内嵌
## 只写 `user://campaign_editor_check`，结束整棵删除；不碰玩家项目、存档与模组目录。
## 运行：Godot --headless --path <项目> --script res://tools/campaign_editor_check.gd
##
## 覆盖：加入/去重/命名空间一致、顺序上下移与移除、重新读盘、
##      跨图传送目标与入口校验、校验正反例、整章发布（两图 + 两关战役）、
##      安装后内容装载器登记、编辑器外壳接线、Studio 页签懒加载。

const CORE = preload("res://script/creator/map_editor_core.gd")
const CAMPAIGN_CORE = preload("res://script/creator/campaign_core.gd")
const PUBLISHER = preload("res://script/creator/mod_publisher.gd")
const LAUNCHER = preload("res://script/creator/playtest_launcher.gd")
const MAP_THUMBNAIL = preload("res://script/creator/map_thumbnail.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const MAP_KEY = preload("res://script/map/map_key.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")
const MOD_STORE = preload("res://script/mod/mod_store.gd")
const MOD_REGISTRY = preload("res://script/mod/mod_registry.gd")
const MOD_CONTENT_LOADER = preload("res://script/mod/mod_content_loader.gd")

const TEST_MOD := "author.campaign"
const TMP_ROOT := "user://campaign_editor_check"
const PROJECT_DIR := "user://campaign_editor_check/maps"
const OUT_ROOT := "user://campaign_editor_check/published"
const STORE_ROOT := "user://campaign_editor_check/mods"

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
	_rmrf(TMP_ROOT)
	DirAccess.make_dir_recursive_absolute(PROJECT_DIR)
	TILE_CATALOG.clear_cache()
	var catalog: Dictionary = TILE_CATALOG.load_catalog()
	_check(not catalog.is_empty(), "工具：图块目录可加载")
	if catalog.is_empty():
		_finish()
		return
	_tiles = TILE_CATALOG.filter_tiles()
	_check(_tiles.size() > 4, "工具：目录有可放置图块")
	if _tiles.size() <= 4:
		_finish()
		return

	_write_fixture()
	_test_add_and_order()
	_test_drag_order()
	_test_completion()
	_test_chapter_playtest()
	_test_level_thumbnails()
	_test_level_entity_stats()
	_test_cross_refs()
	_test_republish_reads_disk()
	_test_publish()
	await _test_editor_shell()
	await _test_studio_tab()
	_rmrf(TMP_ROOT)
	_finish()


func _finish() -> void:
	## 自检：脚本中途崩溃（例如渲染抛错中断协程）会让后面的断言一条不跑，
	## 最后仍打印 "0 failed" —— 那是假绿。用最小检查数兜住。
	if _checks < 190:
		_fails += 1
		print("[FAIL] 自检：检查数异常偏少（%d < 190），疑似中途崩溃跳过断言" % _checks)
	print("CAMPAIGN_EDITOR_CHECK: %d checks / %d failed" % [_checks, _fails])
	quit(0 if _fails == 0 else 1)


# ═══════════════════════════════════════ 夹具

## 两张图：room 里一个传送点指向 hall 的 "entry" 入口。
func _write_fixture() -> void:
	var room: Dictionary = _make_doc("room", "房间", 1)
	var teleport: Dictionary = {
		"eid": "to_hall", "type": "teleport", "x": 1, "y": 4, "parent": "actors",
		"props": {"target_map_key": MAP_KEY.make_mod(TEST_MOD, "hall"), "target_arrival_id": "entry"},
	}
	room["entities"].append(teleport)
	room["arrival_points"] = [{"arrival_id": "start", "x": 1, "y": 1}]
	_check(bool(MAP_DOC.validate(room, {"require_catalog": true}).get("ok", false)),
		"夹具：room 文档合法")
	_write_doc("room", room)

	var hall: Dictionary = _make_doc("hall", "大厅", 3)
	hall["arrival_points"] = [{"arrival_id": "entry", "x": 2, "y": 2}]
	## 末关必须有离开战役的出口，否则发布会被 completion 校验阻断。
	## 出口放在出生点(1,1)可达的地面格上（地面铺的是 1..4 的 4×4 方块）。
	hall["entities"].append({
		"eid": "exit_city", "type": "teleport", "x": 3, "y": 3, "parent": "actors",
		"props": {"target_map_key": "res://scene/maps/死亡岛-第一关-监狱外.tscn"},
	})
	_check(bool(MAP_DOC.validate(hall, {"require_catalog": true}).get("ok", false)),
		"夹具：hall 文档合法")
	_write_doc("hall", hall)


func _make_doc(local_id: String, display: String, seed_index: int) -> Dictionary:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, local_id, display, 6, 6)
	var ground: Dictionary = _tiles[seed_index % _tiles.size()]
	var decor: Dictionary = _tiles[(seed_index + 1) % _tiles.size()]
	core.paint_rect(1, 1, 4, 4, "ground", str(ground["tile_id"]), int(ground["revision"]), true)
	core.set_tile(2, 2, "decor", str(decor["tile_id"]), int(decor["revision"]))
	core.set_spawn(1, 1)
	return core.to_doc()


func _write_doc(name: String, doc: Dictionary) -> String:
	var path: String = PROJECT_DIR.path_join("%s.l3dmap" % name)
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify(doc, "\t"))
		file.close()
	return path


func _room_path() -> String:
	return PROJECT_DIR.path_join("room.l3dmap")


func _hall_path() -> String:
	return PROJECT_DIR.path_join("hall.l3dmap")


# ═══════════════════════════════════════ 加入与排序

func _test_add_and_order() -> void:
	var core: RefCounted = CAMPAIGN_CORE.new()
	_check(core.level_count() == 0, "加入：新建战役为空")

	var added: Dictionary = core.add_map(_room_path())
	_check(bool(added.get("ok", false)), "加入：第一张图成功")
	_check(core.mod_id == TEST_MOD, "加入：模组 ID 从地图 id 推导")
	_check(core.level_count() == 1, "加入：关卡数 +1")
	_check(core.campaign_name == "房间", "加入：战役名取首图名")

	var dup: Dictionary = core.add_map(_room_path())
	_check(not bool(dup.get("ok", true)), "加入：同一张图重复加入被拒")
	_check(str(dup).contains("level_duplicate"), "加入：拒绝原因是 level_duplicate")

	var second: Dictionary = core.add_map(_hall_path())
	_check(bool(second.get("ok", false)), "加入：第二张图成功")
	_check(core.level_count() == 2, "加入：两关")
	var rows: Array = core.level_rows()
	_check(str((rows[0] as Dictionary)["local_id"]) == "room"
		and str((rows[1] as Dictionary)["local_id"]) == "hall", "加入：顺序按加入次序")

	_check(core.move_level(1, -1), "排序：第二关上移")
	rows = core.level_rows()
	_check(str((rows[0] as Dictionary)["local_id"]) == "hall", "排序：上移后顺序改变")
	_check(not core.move_level(0, -1), "排序：首关上移被拒")
	_check(not core.move_level(0, 9), "排序：越界下移被拒")
	_check(core.move_level(0, 1), "排序：可移回")

	## 命名空间不一致必须拒绝，否则发布会产出跨模组关卡。
	var foreign: Dictionary = _make_doc("room", "外域", 5)
	foreign["id"] = "other.mod:room"
	_write_doc("foreign", foreign)
	var mixed: Dictionary = core.add_map(PROJECT_DIR.path_join("foreign.l3dmap"))
	_check(not bool(mixed.get("ok", true)), "加入：跨模组地图被拒")
	_check(str(mixed).contains("id_mod_mismatch"), "加入：拒绝原因是 id_mod_mismatch")

	_check(core.remove_level(1), "移除：可移除非首关")
	_check(core.level_count() == 1, "移除：关卡数 -1")
	_check(not core.remove_level(5), "移除：越界被拒")
	_check(bool(core.add_map(_hall_path()).get("ok", false)), "移除：可重新加入")


# ═══════════════════════════════════════ 跨图引用

## 拖拽排序：间隙语义（slot 0=最前，n=最后）与最终下标语义都要对。
func _test_drag_order() -> void:
	var core: RefCounted = CAMPAIGN_CORE.new()
	## 夹具只有 room / hall 两张图，先额外造一张 third 凑三关，才能测「移动到中间」。
	var third: Dictionary = _make_doc("third", "第三图", 2)
	_write_doc("third", third)
	for name: String in ["room", "hall", "third"]:
		_check(bool(core.add_map(PROJECT_DIR.path_join("%s.l3dmap" % name)).get("ok", false)),
			"拖拽：加入 %s" % name)
	_check(_level_ids(core) == PackedStringArray(["room", "hall", "third"]), "拖拽：初始顺序")

	## 0 → 最后。slot = 3（末尾间隙）。
	_check(core.move_level_to_slot(0, 3), "拖拽：0→末尾成功")
	_check(_level_ids(core) == PackedStringArray(["hall", "third", "room"]),
		"拖拽：0→末尾后顺序（%s）" % str(_level_ids(core)))

	## 最后 → 最前。slot = 0。
	_check(core.move_level_to_slot(2, 0), "拖拽：末尾→最前成功")
	_check(_level_ids(core) == PackedStringArray(["room", "hall", "third"]),
		"拖拽：末尾→最前后顺序（%s）" % str(_level_ids(core)))

	## 中间互换：把第 0 个插到 hall 之后的间隙（slot=2）。
	_check(core.move_level_to_slot(0, 2), "拖拽：0→间隙 2 成功")
	_check(_level_ids(core) == PackedStringArray(["hall", "room", "third"]),
		"拖拽：0→间隙 2 后顺序（%s）" % str(_level_ids(core)))

	## 原地间隙（自己前 / 自己后）是空操作，返回 false 且顺序不变。
	_check(not core.move_level_to_slot(1, 1), "拖拽：落到自己前一个间隙不改")
	_check(not core.move_level_to_slot(1, 2), "拖拽：落到自己后一个间隙不改")
	_check(_level_ids(core) == PackedStringArray(["hall", "room", "third"]), "拖拽：空操作后顺序不变")

	## 越界与非法下标。
	_check(not core.move_level_to_slot(0, 4), "拖拽：slot 超出 size 被拒")
	_check(not core.move_level_to_slot(0, -1), "拖拽：负 slot 被拒")
	_check(not core.move_level_to_slot(5, 0), "拖拽：越界源下标被拒")
	_check(_level_ids(core) == PackedStringArray(["hall", "room", "third"]), "拖拽：被拒后顺序不变")

	## 「最终下标」语义：0→2 应得到 [room, third, hall]。
	_check(core.move_level_to(0, 2), "拖拽：最终下标 0→2 成功")
	_check(_level_ids(core) == PackedStringArray(["room", "third", "hall"]),
		"拖拽：最终下标 0→2 后顺序（%s）" % str(_level_ids(core)))
	_check(not core.move_level_to(1, 1), "拖拽：最终下标原地不动返回 false")
	_check(not core.move_level_to(0, 9), "拖拽：最终下标越界被拒")

	## 上移/下移按钮的老路径不能被改坏。
	_check(core.move_level(0, 1), "拖拽：按钮下移仍可用")
	_check(_level_ids(core) == PackedStringArray(["third", "room", "hall"]),
		"拖拽：按钮下移后顺序（%s）" % str(_level_ids(core)))
	_check(core.move_level(1, -1), "拖拽：按钮上移仍可用")
	_check(_level_ids(core) == PackedStringArray(["room", "third", "hall"]), "拖拽：按钮上移后顺序")

	## 清理：third 只为本用例存在，留着会让后面的「全部加入」多出一关。
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PROJECT_DIR.path_join("third.l3dmap")))


func _level_ids(core: RefCounted) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for row: Dictionary in core.level_rows():
		out.append(str(row.get("local_id", "")))
	return out


## 末关完成性：有出口 / 无出口 / 出口被地形隔断 / 只有原地传送 / 草稿放行。
func _test_completion() -> void:
	## 正常夹具：hall 有指向外部的出口，且出口在出生点可达的地面上。
	var ok_core: RefCounted = CAMPAIGN_CORE.new()
	ok_core.add_map(_room_path())
	ok_core.add_map(_hall_path())
	ok_core.campaign_name = "完成性"
	var ok_report: Dictionary = ok_core.completion_report()
	_check(bool(ok_report.get("complete", false)), "完成性：有可达出口即可打通")
	_check(str(ok_report.get("kind", "")) == "ok", "完成性：kind=ok")
	_check(str(ok_report.get("exit_eid", "")) == "exit_city", "完成性：记录出口 eid")

	## 无出口：把 hall 的出口删掉。
	var no_exit_core: RefCounted = CAMPAIGN_CORE.new()
	no_exit_core.add_map(_room_path())
	var hall: Dictionary = MAP_DOC.load_file(_hall_path())["doc"]
	var saved_entities: Array = (hall["entities"] as Array).duplicate(true)
	hall["entities"] = []
	_write_doc("hall_noexit", hall)
	var no_exit_path: String = PROJECT_DIR.path_join("hall_noexit.l3dmap")
	## 文件名不同但文档 id 相同会撞 local_id；先改名。
	hall["id"] = "%s:hall" % TEST_MOD
	_write_doc("hall_noexit", hall)
	var added: Dictionary = no_exit_core.add_map(no_exit_path)
	_check(bool(added.get("ok", false)), "完成性：可加入无出口末关（%s）" % str(added.get("errors", [])))
	var missing: Dictionary = no_exit_core.completion_report()
	_check(not bool(missing.get("complete", true)), "完成性：无出口判为打不通")
	_check(_errors_have(missing, "finale_no_exit"), "完成性：错误码 finale_no_exit")

	## 发布必须被阻断，除非明确要求草稿。
	no_exit_core.campaign_name = "无出口"
	var blocked: Dictionary = no_exit_core.publish({"version": "1.0.0"},
		{"output_root": TMP_ROOT.path_join("completion_out"), "store_root": TMP_ROOT.path_join("completion_mods")})
	_check(not bool(blocked.get("ok", true)), "完成性：末关无出口时默认阻断发布")
	_check(_errors_have(blocked, "finale_no_exit"), "完成性：阻断原因透传 finale_no_exit")
	var draft: Dictionary = no_exit_core.publish({"version": "1.0.0"},
		{"output_root": TMP_ROOT.path_join("completion_out"),
		"store_root": TMP_ROOT.path_join("completion_mods"), "allow_playable_draft": true})
	_check(bool(draft.get("ok", false)), "完成性：草稿发布放行（%s）" % PUBLISHER.join_errors(draft.get("errors", [])))

	## 出口被地形隔断：把出生点挪到孤立的一格（周围全是空地面）。
	var iso_core: RefCounted = CAMPAIGN_CORE.new()
	iso_core.add_map(_room_path())
	var hall2: Dictionary = get_tree_doc(_hall_path())
	## 清掉 (0..1, 0..5) 一整列，让出生点 (1,1) 与出口 (3,3) 之间的 4×4 方块的左边界断开。
	var ground: Dictionary = hall2["layers"][0]
	var w: int = int((hall2["size"] as Dictionary)["w"])
	for y: int in int((hall2["size"] as Dictionary)["h"]):
		(ground["data"] as Array)[y * w + 2] = -1
	hall2["player_spawn"] = {"x": 1, "y": 1}
	## (1,1) 仍在方块内 -> 需要再断开方块与出生点之间；改为把出生点放到左边缘空地。
	hall2["player_spawn"] = {"x": 0, "y": 0}
	_write_doc("hall_iso", hall2)
	var iso_added: Dictionary = iso_core.add_map(PROJECT_DIR.path_join("hall_iso.l3dmap"))
	if bool(iso_added.get("ok", false)):
		var iso: Dictionary = iso_core.completion_report()
		_check(not bool(iso.get("complete", true)), "完成性：出口被地形隔断判为打不通")
		_check(_errors_have(iso, "finale_no_exit"), "完成性：隔断也报 finale_no_exit")
	else:
		_check(false, "完成性：隔离夹具应可加入（%s）" % str(iso_added.get("errors", [])))

	## 只有原地传送：把出口改成指回本图。
	var loop_core: RefCounted = CAMPAIGN_CORE.new()
	loop_core.add_map(_room_path())
	var hall3: Dictionary = get_tree_doc(_hall_path())
	for entity_value: Variant in hall3["entities"]:
		var entity: Dictionary = entity_value
		if str(entity.get("eid", "")) == "exit_city":
			(entity["props"] as Dictionary)["target_map_key"] = MAP_KEY.make_mod(TEST_MOD, "hall")
	_write_doc("hall_loop", hall3)
	## 直接改内存里的关卡文档，避免再写一个同 id 文件。
	loop_core.add_map(PROJECT_DIR.path_join("hall_loop.l3dmap"))
	var loop_report: Dictionary = loop_core.completion_report()
	_check(not bool(loop_report.get("complete", true)), "完成性：原地传送不算出口")

	## 清理本用例临时文件。
	for name: String in ["hall_noexit.l3dmap", "hall_iso.l3dmap", "hall_loop.l3dmap"]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PROJECT_DIR.path_join(name)))


func get_tree_doc(path: String) -> Dictionary:
	var loaded: Dictionary = MAP_DOC.load_file(path)
	return (loaded.get("doc", {}) as Dictionary).duplicate(true)


func _errors_have(result: Dictionary, code: String) -> bool:
	for item: Variant in result.get("errors", []):
		if item is Dictionary and str((item as Dictionary).get("code", "")) == code:
			return true
	return false


## 整章试玩：落盘多关卡 + 清单、参数往返、路径白名单、命令行形状、真实目录装载。
func _test_chapter_playtest() -> void:
	var core: RefCounted = CAMPAIGN_CORE.new()
	core.add_map(_room_path())
	core.add_map(_hall_path())
	core.campaign_name = "整章试玩"
	core.campaign_local = "chapter1"
	var check: Dictionary = core.validate()
	_check(bool(check.get("ok", false)), "整章：前置校验通过")

	var levels: Array = []
	for level_value: Variant in core.levels:
		var level: Dictionary = level_value
		levels.append({"local_id": str(level.get("local_id", "")), "doc": level.get("doc", {})})
	var prepared: Dictionary = LAUNCHER.prepare_chapter(levels, "chapter1")
	_check(bool(prepared.get("ok", false)), "整章：落盘成功（%s）" % LAUNCHER_MSG(prepared))
	if not bool(prepared.get("ok", false)):
		return
	var dir: String = str(prepared.get("dir", ""))
	_check(dir.begins_with("user://creator/playtest/chapter"), "整章：目录在试玩根下")
	_check(FileAccess.file_exists(dir.path_join("room.l3dmap")), "整章：首关文件已写")
	_check(FileAccess.file_exists(dir.path_join("hall.l3dmap")), "整章：次关文件已写")
	_check(FileAccess.file_exists(dir.path_join("chapter.json")), "整章：清单已写")
	_check(str(prepared.get("first_map_key", "")) == MAP_KEY.make_mod(TEST_MOD, "room"),
		"整章：首关键正确")
	var order: Array = prepared.get("order", [])
	_check(order.size() == 2 and str(order[0]) == "room" and str(order[1]) == "hall", "整章：顺序与关卡一致")

	## 清单能被子进程侧解析回来。
	var parsed: Dictionary = LAUNCHER.parse_chapter_args(PackedStringArray([
		"--l3d-playtest-chapter=%s" % str(prepared.get("abs_dir", ""))]))
	_check(bool(parsed.get("ok", false)), "整章：清单可被解析（%s）" % LAUNCHER_MSG(parsed))
	_check(str((parsed.get("manifest", {}) as Dictionary).get("format", "")) == "l3d_playtest_chapter",
		"整章：清单格式正确")

	## 命令行形状：必须带章节参数、不能混入单图参数。
	var dry: Dictionary = LAUNCHER.spawn_chapter(dir, true)
	_check(bool(dry.get("ok", false)), "整章：dry_run 成功")
	var cmd: PackedStringArray = dry.get("command", PackedStringArray())
	_check(cmd.size() >= 6, "整章：命令行含可执行+参数")
	_check(_has_arg_prefix(cmd, "--l3d-playtest-chapter="), "整章：命令行带章节参数")
	_check(not _has_arg_prefix(cmd, "--l3d-playtest="), "整章：命令行不混入单图参数")
	_check(not FileAccess.file_exists("res://scene/creator/playtest.tscn")
		== false, "整章：垫片场景存在")

	## 白名单：章节根外一律拒绝；`..` 拒绝。
	_check(LAUNCHER.is_allowed_chapter_dir("user://creator/playtest/chapter/chapter1"), "整章：章节根内放行")
	_check(not LAUNCHER.is_allowed_chapter_dir("user://creator/playtest/chapter1"), "整章：根外拒绝")
	_check(not LAUNCHER.is_allowed_chapter_dir("user://creator/playtest/chapter/../x"), "整章：含 .. 拒绝")
	_check(not LAUNCHER.is_allowed_chapter_dir(""), "整章：空路径拒绝")

	## 反例：空关卡、重复 local_id、缺文档。
	_check(not bool(LAUNCHER.prepare_chapter([]).get("ok", true)), "整章：空关卡被拒")
	var dup: Array = [levels[0].duplicate(true), levels[0].duplicate(true)]
	_check(not bool(LAUNCHER.prepare_chapter(dup).get("ok", true)), "整章：重复关卡被拒")
	_check(not bool(LAUNCHER.prepare_chapter([{"local_id": "x"}]).get("ok", true)), "整章：缺文档被拒")

	## 真实目录下：每关都能被装载口径重新校验（子进程会做同样的事）。
	for level2: Variant in levels:
		var doc: Dictionary = (level2 as Dictionary)["doc"]
		var local: String = str((level2 as Dictionary)["local_id"])
		var saved: Dictionary = MAP_DOC.load_file(dir.path_join("%s.l3dmap" % local))
		_check(bool(saved.get("ok", false)), "整章：%s 可读回" % local)
		if bool(saved.get("ok", false)):
			var validated: Dictionary = MAP_DOC.validate(saved["doc"], {
				"require_catalog": true, "expected_mod_id": TEST_MOD, "expected_map_id": local})
			_check(bool(validated.get("ok", false)), "整章：%s 装载口径通过" % local)

	## 清理章节残留（下一章不应读到旧关卡）。
	_write_text(dir.path_join("stale.l3dmap"), "{}")
	var again: Dictionary = LAUNCHER.prepare_chapter(levels, "chapter1")
	_check(bool(again.get("ok", false)), "整章：第二章重新落盘成功")
	_check(not FileAccess.file_exists(dir.path_join("stale.l3dmap")), "整章：旧关卡被清掉")

	## 外壳接线：试玩整章 dry_run 不起进程，但仍要落盘并给出命令行。
	var packed: PackedScene = load("res://scene/creator/campaign_editor.tscn") as PackedScene
	var editor: Control = packed.instantiate() as Control
	editor.call("set_project_dir", PROJECT_DIR)
	root.add_child(editor)
	await process_frame
	editor.call("add_all_from_project")
	await process_frame
	editor.call("set_meta_field", "campaign_local", "shell_chapter")
	var shell: Dictionary = editor.call("playtest_chapter", true)
	_check(bool(shell.get("ok", false)), "整章外壳：dry_run 成功（%s）" % LAUNCHER_MSG(shell))
	_check(int(shell.get("pid", 0)) == -1, "整章外壳：dry_run 不起进程")
	_check((shell.get("command", PackedStringArray()) as PackedStringArray).size() > 0,
		"整章外壳：返回命令行")
	_check(str(editor.call("last_action").get("action", "")) == "playtest_chapter",
		"整章外壳：记录动作")
	## 校验不过时不能起进程。清空全部关卡是最直接的非法态（levels_empty）。
	while editor.call("level_rows").size() > 0:
		editor.call("remove_level", 0)
	var blocked: Dictionary = editor.call("playtest_chapter", true)
	_check(not bool(blocked.get("ok", true)), "整章外壳：校验失败不起进程")
	_check(int(blocked.get("pid", 0)) == -1, "整章外壳：失败时没有进程号")
	editor.queue_free()
	await process_frame

	## 清理本章目录，避免污染后续用例。
	DirAccess.remove_absolute(ProjectSettings.globalize_path(dir))


func LAUNCHER_MSG(result: Dictionary) -> String:
	return PUBLISHER.join_errors(result.get("errors", []))


func _has_arg_prefix(args: PackedStringArray, prefix: String) -> bool:
	for arg: String in args:
		if arg.begins_with(prefix):
			return true
	return false


func _write_text(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file != null:
		file.store_string(text)
		file.close()


## 关卡缩略图：RLE/raw 都能画、尺寸受限、纯空图给底色、行内有 TextureRect、缓存生效。
func _test_level_thumbnails() -> void:
	var room_doc: Dictionary = MAP_DOC.load_file(_room_path())["doc"]
	## 基础渲染：非空、尺寸在限额内、确实画了颜色（不是纯底）。
	var image: Image = MAP_THUMBNAIL.render(room_doc, {"max_w": 72, "max_h": 54, "max_cells": 2048})
	_check(not image.is_empty(), "缩略图：raw 文档可渲染")
	_check(image.get_width() <= 72 and image.get_height() <= 54,
		"缩略图：尺寸在限额内（%dx%d）" % [image.get_width(), image.get_height()])
	var colors: Dictionary = {}
	var step_x: int = maxi(1, image.get_width() / 16)
	var step_y: int = maxi(1, image.get_height() / 16)
	for y: int in range(0, image.get_height(), step_y):
		for x: int in range(0, image.get_width(), step_x):
			colors[image.get_pixel(x, y).to_rgba32()] = true
	_check(colors.size() > 1, "缩略图：画出了图块而不是纯底色（%d 色）" % colors.size())

	## RLE 文档必须同样能画：这是 `_preview_png` 旧实现崩掉的场景。
	var rle_doc: Dictionary = _to_rle(room_doc)
	_check(bool(MAP_DOC.validate(rle_doc).get("ok", false)), "缩略图：RLE 文档本身合法")
	var rle_image: Image = MAP_THUMBNAIL.render(rle_doc, {"max_w": 72, "max_h": 54, "max_cells": 2048})
	_check(not rle_image.is_empty(), "缩略图：RLE 文档可渲染（走 decode_block）")
	_check(rle_image.get_width() == image.get_width() and rle_image.get_height() == image.get_height(),
		"缩略图：RLE 与 raw 输出尺寸一致")

	## 反例：空文档 / 尺寸非法 → 空 Image，不抛错。
	_check(MAP_THUMBNAIL.render({}).is_empty(), "缩略图：空文档返回空图")
	_check(MAP_THUMBNAIL.render({"size": {"w": 0, "h": 0}}).is_empty(), "缩略图：尺寸 0 返回空图")
	_check(MAP_THUMBNAIL.render(null).is_empty(), "缩略图：null 返回空图")
	## 纯空图给底色而不是透明：发布包里预览图必须是合法 PNG。
	var empty_core: RefCounted = CORE.new()
	empty_core.new_map(TEST_MOD, "blank", "空", 8, 8)
	var blank_png: PackedByteArray = MAP_THUMBNAIL.render_png(empty_core.to_doc(),
		{"max_w": 72, "max_h": 54})
	_check(not blank_png.is_empty(), "缩略图：空地图也能出 PNG")
	var blank_image: Image = Image.new()
	_check(blank_image.load_png_from_buffer(blank_png) == OK, "缩略图：空地图 PNG 可解码")

	## 行内控件：每条关卡行必须有缩略图 TextureRect。
	var packed: PackedScene = load("res://scene/creator/campaign_editor.tscn") as PackedScene
	var editor: Control = packed.instantiate() as Control
	editor.call("set_project_dir", PROJECT_DIR)
	root.add_child(editor)
	await process_frame
	editor.call("add_all_from_project")
	await process_frame
	var list: Control = editor.get("list_box") as Control
	_check(list != null and list.get_child_count() == 2, "缩略图：两条关卡行已建")
	if list != null and list.get_child_count() > 0:
		var row_body: Control = (list.get_child(0) as Control).get_child(0) as Control
		var thumb: TextureRect = _find_texture_rect(row_body, "Thumb_")
		_check(thumb != null, "缩略图：关口行内嵌 TextureRect")
		if thumb != null:
			_check(thumb.texture != null, "缩略图：TextureRect 真的带纹理")
			_check(thumb.custom_minimum_size == Vector2(72, 54), "缩略图：尺寸与常量一致")
	## 缓存：同一张图重复取应返回同一 Texture 实例，不重复渲染。
	var first: Texture2D = editor.call("_level_thumbnail", editor.call("level_rows")[0])
	var second: Texture2D = editor.call("_level_thumbnail", editor.call("level_rows")[0])
	_check(first != null and first == second, "缩略图：同一关卡命中缓存")
	editor.call("clear_thumbnail_cache")
	var third: Texture2D = editor.call("_level_thumbnail", editor.call("level_rows")[0])
	_check(third != null and third != first, "缩略图：清缓存后重新渲染")
	editor.queue_free()
	await process_frame


## 把 raw 层转成 RLE（小端 int32 [run, value]），用于验证解码路径。
func _to_rle(doc: Dictionary) -> Dictionary:
	var out: Dictionary = doc.duplicate(true)
	for layer_value: Variant in (out["layers"] as Array):
		var layer: Dictionary = layer_value
		var raw: Array = layer["data"]
		var bytes: PackedByteArray = PackedByteArray()
		var i: int = 0
		while i < raw.size():
			var value: int = int(raw[i])
			var run_len: int = 1
			while i + run_len < raw.size() and int(raw[i + run_len]) == value:
				run_len += 1
			var pair: PackedByteArray = PackedByteArray()
			pair.resize(8)
			pair.encode_s32(0, run_len)
			pair.encode_s32(4, value)
			bytes.append_array(pair)
			i += run_len
		layer["encoding"] = "rle"
		layer["data"] = Marshalls.raw_to_base64(bytes)
	return out


func _find_texture_rect(node: Node, name_prefix: String) -> TextureRect:
	if node == null:
		return null
	for child: Node in node.get_children():
		if child is TextureRect and str(child.name).begins_with(name_prefix):
			return child as TextureRect
		var found: TextureRect = _find_texture_rect(child, name_prefix)
		if found != null:
			return found
	return null


## 关卡实体统计：总数/刷怪区/传送点分类正确，行文本与提示带出统计。
func _test_level_entity_stats() -> void:
	var core: RefCounted = CAMPAIGN_CORE.new()
	core.add_map(_room_path())
	core.add_map(_hall_path())
	_check(core.level_count() == 2, "统计：两关就绪")
	var rows: Array = core.level_rows()
	## room 夹具：1 个 teleport + 1 个 arrival（arrival 不算实体）。
	var room_row: Dictionary = {}
	var hall_row: Dictionary = {}
	for row_value: Variant in rows:
		var row: Dictionary = row_value
		if str(row.get("local_id", "")) == "room":
			room_row = row
		elif str(row.get("local_id", "")) == "hall":
			hall_row = row
	_check(not room_row.is_empty() and not hall_row.is_empty(), "统计：两关都能取到行")
	## room 里只有 to_hall 一个传送点，没有刷怪区。
	_check(int(room_row.get("teleports", -1)) == 1, "统计：room 传送点 1 个")
	_check(int(room_row.get("spawn_zones", -1)) == 0, "统计：room 刷怪区 0 个")
	_check(int(room_row.get("entities", -1)) == 1, "统计：room 实体总数 1")
	## hall 里只有 exit_city 一个传送点。
	_check(int(hall_row.get("teleports", -1)) == 1, "统计：hall 传送点 1 个")
	_check(int(hall_row.get("entities", -1)) == 1, "统计：hall 实体总数 1")

	## 加刷怪区后统计要跟着变（走真实 join 路径，不伪造数据）。
	var with_zones: RefCounted = CAMPAIGN_CORE.new()
	with_zones.add_map(_room_path())
	var doc: Dictionary = MAP_DOC.load_file(_room_path())["doc"]
	## 必须有独立 local_id：同 id 会被 `level_duplicate` 拒（这是正确行为）。
	doc["id"] = "%s:stats_room" % TEST_MOD
	doc["entities"] = (doc["entities"] as Array).duplicate(true)
	doc["entities"].append({"eid": "z1", "type": "spawn_zone", "x": 2, "y": 2, "parent": "actors"})
	doc["entities"].append({"eid": "z2", "type": "spawn_zone", "x": 4, "y": 4, "parent": "actors"})
	var extra_path: String = PROJECT_DIR.path_join("stats_room.l3dmap")
	_write_doc("stats_room", doc)
	var added: Dictionary = with_zones.add_map(extra_path)
	_check(bool(added.get("ok", false)), "统计：带刷怪区的图可加入（%s）" % str(added.get("errors", [])))
	var enriched: Array = with_zones.level_rows()
	var stats_row: Dictionary = {}
	for row_value: Variant in enriched:
		if str((row_value as Dictionary).get("local_id", "")) == "stats_room":
			stats_row = row_value
	_check(not stats_row.is_empty(), "统计：能按 local_id 找到新增的图")
	if not stats_row.is_empty():
		_check(int(stats_row.get("spawn_zones", -1)) == 2, "统计：刷怪区计为 2")
		_check(int(stats_row.get("teleports", -1)) == 1, "统计：传送点仍为 1")
		_check(int(stats_row.get("entities", -1)) == 3, "统计：实体总数 3")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(extra_path))

	## 外壳：行内出现独立的刷怪区标签，且文本/提示带统计。
	var packed: PackedScene = load("res://scene/creator/campaign_editor.tscn") as PackedScene
	var editor: Control = packed.instantiate() as Control
	editor.call("set_project_dir", PROJECT_DIR)
	root.add_child(editor)
	await process_frame
	editor.call("add_all_from_project")
	await process_frame
	var list: Control = editor.get("list_box") as Control
	_check(list != null and list.get_child_count() == 2, "统计外壳：两行已建")
	if list != null and list.get_child_count() > 0:
		var body: Control = (list.get_child(0) as Control).get_child(0) as Control
		var zones_label: Label = _find_label_named(body, "Zones_")
		_check(zones_label != null, "统计外壳：行内有刷怪区标签")
		if zones_label != null:
			_check(zones_label.text.begins_with("刷怪 "), "统计外壳：标签文本以「刷怪」开头（%s）" % zones_label.text)
		var name_label: Label = _find_label_named(body, "")
		_check(name_label != null, "统计外壳：行内有名称标签")
		_check(editor.call("_row_tooltip", editor.call("level_rows")[0]).contains("传送点"),
			"统计外壳：提示含实体构成")
	editor.queue_free()
	await process_frame


func _find_label_named(node: Node, prefix: String) -> Label:
	if node == null:
		return null
	for child: Node in node.get_children():
		if child is Label:
			if prefix.is_empty():
				## 名称标签没有专门前缀：取第一个带「×」的尺寸文本。
				if (child as Label).text.contains("×"):
					return child as Label
			elif str(child.name).begins_with(prefix):
				return child as Label
		var found: Label = _find_label_named(child, prefix)
		if found != null:
			return found
	return null


func _test_cross_refs() -> void:
	var core: RefCounted = CAMPAIGN_CORE.new()
	core.add_map(_room_path())
	core.add_map(_hall_path())
	core.campaign_name = "第一章"
	var ok: Dictionary = core.validate()
	_check(bool(ok.get("ok", false)), "校验：目标入口存在时通过（%s）" % PUBLISHER.join_errors(ok.get("errors", [])))

	## 目标图没加入战役：传送目标缺失。
	var only_room: RefCounted = CAMPAIGN_CORE.new()
	only_room.add_map(_room_path())
	only_room.campaign_name = "缺图"
	var missing_target: Dictionary = only_room.validate()
	_check(not bool(missing_target.get("ok", true)), "校验：目标图不在战役内被拒")
	_check(_errors_contain(missing_target, "teleport_target_missing"), "校验：错误码 teleport_target_missing")

	## 目标入口不存在：把 hall 的到达锚点删掉再校验。
	var hall: Dictionary = MAP_DOC.load_file(_hall_path())["doc"]
	var saved_arrivals: Array = (hall["arrival_points"] as Array).duplicate(true)
	hall["arrival_points"] = []
	_write_doc("hall", hall)
	var missing_arrival: Dictionary = core.validate()
	_check(not bool(missing_arrival.get("ok", true)), "校验：目标入口不存在被拒")
	_check(_errors_contain(missing_arrival, "teleport_arrival_missing"), "校验：错误码 teleport_arrival_missing")
	hall["arrival_points"] = saved_arrivals
	_write_doc("hall", hall)

	## 空战役与非法战役 ID。
	var empty: RefCounted = CAMPAIGN_CORE.new()
	empty.campaign_name = "空"
	_check(not bool(empty.validate().get("ok", true)), "校验：空战役被拒")
	core.campaign_local = "Bad Id"
	_check(not bool(core.validate().get("ok", true)), "校验：非法战役 ID 被拒")
	core.campaign_local = "campaign"
	core.campaign_name = ""
	_check(not bool(core.validate().get("ok", true)), "校验：空战役名被拒")


func _test_republish_reads_disk() -> void:
	## 编辑器保存后不点刷新也要生效：validate 每次重新读盘。
	var core: RefCounted = CAMPAIGN_CORE.new()
	core.add_map(_room_path())
	core.add_map(_hall_path())
	core.campaign_name = "读盘"
	_check(bool(core.validate().get("ok", false)), "读盘：初始通过")
	var hall: Dictionary = MAP_DOC.load_file(_hall_path())["doc"]
	hall["name"] = "改过名的大厅"
	_write_doc("hall", hall)
	var after: Dictionary = core.validate()
	_check(bool(after.get("ok", false)), "读盘：改名后文档仍合法")
	var rows: Array = core.level_rows()
	_check(str((rows[1] as Dictionary)["name"]) == "改过名的大厅", "读盘：关卡名反映磁盘最新内容")
	## 恢复，避免影响后续发布用例。
	_write_fixture()


# ═══════════════════════════════════════ 整章发布

func _test_publish() -> void:
	var core: RefCounted = CAMPAIGN_CORE.new()
	core.add_map(_room_path())
	core.add_map(_hall_path())
	core.campaign_name = "检查用战役"
	core.campaign_local = "chapter1"

	var result: Dictionary = core.publish(
		{"version": "1.2.0", "author": "测试作者", "description": "两关"},
		{"output_root": OUT_ROOT, "store_root": STORE_ROOT})
	_check(bool(result.get("ok", false)), "发布：整章打包并安装（%s）" % PUBLISHER.join_errors(result.get("errors", [])))
	if not bool(result.get("ok", false)):
		return
	var zip_path: String = str(result.get("zip_path", ""))
	_check(FileAccess.file_exists(zip_path), "发布：ZIP 落盘")
	_check(zip_path.ends_with("%s-1.2.0.zip" % TEST_MOD), "发布：包名带模组与版本")

	var manifest: Dictionary = result.get("manifest", {})
	var content: Dictionary = manifest.get("content", {})
	var maps: Array = content.get("maps", [])
	_check(maps.size() == 2, "发布：清单声明两张地图")
	_check(maps.has("maps/room.l3dmap") and maps.has("maps/hall.l3dmap"), "发布：两张地图路径正确")
	_check((content.get("campaigns", []) as Array).has("campaigns/chapter1.json"), "发布：战役文件路径正确")

	var store: RefCounted = MOD_STORE.new(STORE_ROOT)
	var dir: String = str((result.get("install", {}) as Dictionary).get("dir", ""))
	var campaign_text: String = FileAccess.get_file_as_string(dir.path_join("campaigns/chapter1.json"))
	var campaign_doc: Variant = JSON.parse_string(campaign_text)
	_check(campaign_doc is Dictionary, "发布：战役 JSON 可解析")
	if campaign_doc is Dictionary:
		var levels: Array = (campaign_doc as Dictionary).get("levels", [])
		_check(levels.size() == 2, "发布：战役两关")
		_check(str(levels[0]) == MAP_KEY.make_mod(TEST_MOD, "room")
			and str(levels[1]) == MAP_KEY.make_mod(TEST_MOD, "hall"), "发布：关卡顺序与 mod:// 键")

	## 内容装载器整包核对：两张图 + 两关战役都进冻结注册表。
	var resolved: Dictionary = store.call("resolve_pending_entries")
	var entries: Array = resolved.get("entries", [])
	_check(entries.size() == 1, "发布：pending 解析出一个模组")
	if entries.is_empty():
		return
	var registry: RefCounted = MOD_REGISTRY.new()
	registry.call("begin_mod", TEST_MOD)
	var loaded: Dictionary = MOD_CONTENT_LOADER.new().load_mod(entries[0], registry)
	_check(bool(loaded.get("ok", false)), "发布：装载器接受整包（%s）" % PUBLISHER.join_errors(loaded.get("errors", [])))
	registry.call("commit_mod")
	_check(registry.call("has", "map", "%s:room" % TEST_MOD)
		and registry.call("has", "map", "%s:hall" % TEST_MOD), "发布：两张地图都登记")
	var campaign: Variant = registry.call("get_value", "campaign", "%s:chapter1" % TEST_MOD)
	_check(campaign is Dictionary, "发布：战役已登记")
	if campaign is Dictionary:
		_check(((campaign as Dictionary).get("levels", []) as Array).size() == 2, "发布：登记的战役有两关")
		_check(str((campaign as Dictionary).get("name", "")) == "检查用战役", "发布：战役名来自模型")

	## 能力清单：用了传送点就必须声明，不能虚报。
	var caps: Array = manifest.get("required_capabilities", [])
	_check(caps.has("entity.teleport.v1"), "发布：使用传送点声明 entity.teleport.v1")
	_check(caps.has("arrival_points.v1"), "发布：有到达锚点声明 arrival_points.v1")

	## 版本不可变：同内容重复发布复用，改内容同版本被拒。
	## 同一份元数据（作者/描述也要一致），否则清单字节不同会被当成"同版本改内容"。
	var same_meta: Dictionary = {"version": "1.2.0", "author": "测试作者", "description": "两关"}
	var same: Dictionary = core.publish(same_meta,
		{"output_root": OUT_ROOT, "store_root": STORE_ROOT})
	_check(bool(same.get("ok", false)), "发布：相同内容重复发布成功")
	_check(bool((same.get("install", {}) as Dictionary).get("reused", false)), "发布：重复发布复用安装目录")
	core.campaign_name = "改过的战役"
	var changed: Dictionary = core.publish(same_meta,
		{"output_root": OUT_ROOT, "store_root": STORE_ROOT})
	_check(not bool(changed.get("ok", true)), "发布：同版本不同内容被拒")
	core.campaign_name = "检查用战役"

	## 校验失败时不能打包。
	var bad: RefCounted = CAMPAIGN_CORE.new()
	bad.add_map(_room_path())
	bad.campaign_name = "缺目标"
	var blocked: Dictionary = bad.publish({}, {"output_root": OUT_ROOT, "store_root": STORE_ROOT})
	_check(not bool(blocked.get("ok", true)), "发布：校验失败不打包")
	_check(str(blocked).contains("teleport_target_missing"), "发布：错误透传跨图校验")


# ═══════════════════════════════════════ 编辑器外壳

func _test_editor_shell() -> void:
	## 外壳用例只留同一命名空间的两张图：跨命名空间在核心用例里已经验过，
	## 这里放一张 other.mod 的图会让「全部加入」按文件名先撞上别的命名空间。
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PROJECT_DIR.path_join("foreign.l3dmap")))
	var packed: PackedScene = load("res://scene/creator/campaign_editor.tscn") as PackedScene
	_check(packed != null, "外壳：场景可加载")
	if packed == null:
		return
	var editor: Control = packed.instantiate() as Control
	_check(editor != null, "外壳：可实例化")
	if editor == null:
		return
	editor.call("set_project_dir", PROJECT_DIR)
	root.add_child(editor)
	await process_frame

	_check(editor.call("level_rows").is_empty(), "外壳：初始没有关卡")
	_check(not bool(editor.call("is_file_dialog_open")), "外壳：文件对话框默认关闭")

	var added_all: Dictionary = editor.call("add_all_from_project")
	_check(bool(added_all.get("ok", false)), "外壳：全部加入成功")
	_check(int(added_all.get("added", 0)) == 2, "外壳：加入两张地图")
	var rows: Array = editor.call("level_rows")
	_check(rows.size() == 2, "外壳：两关")

	## 再次「全部加入」不会重复。
	var again: Dictionary = editor.call("add_all_from_project")
	_check(int(again.get("added", -1)) == 0, "外壳：重复全部加入不新增")
	_check(editor.call("campaign_mod_id") == TEST_MOD, "外壳：模组 ID 显示")

	_check(bool(editor.call("move_level", 1, -1)), "外壳：上移成功")
	rows = editor.call("level_rows")
	_check(int((rows[0] as Dictionary)["index"]) == 0, "外壳：列表重新排序")
	var mid_check: Dictionary = editor.call("validate_campaign")
	_check(str(editor.call("last_action").get("action", "")) == "validate", "外壳：校验记录动作")
	_check(not (mid_check.get("errors", []) as Array).is_empty() or bool(mid_check.get("ok", false)),
		"外壳：校验返回结构化结果")

	## 只留 room + hall（去掉 foreign 里 local_id 撞名的图已被 core 拒，这里直接按路径移除）。
	var kept: Array = []
	for row: Dictionary in editor.call("level_rows"):
		if str(row.get("local_id", "")) in ["room", "hall"]:
			kept.append(str(row.get("path", "")))
	while editor.call("level_rows").size() > 0:
		editor.call("remove_level", 0)
	for path: String in kept:
		editor.call("add_level", path)
	_check(editor.call("level_rows").size() == 2, "外壳：可重建为两关")

	_test_shell_drag(editor)

	editor.call("set_meta_field", "campaign_name", "外壳战役")
	editor.call("set_meta_field", "campaign_local", "shell")
	editor.call("set_meta_field", "version", "2.0.0")
	_check(str(editor.call("meta_field", "campaign_name")) == "外壳战役", "外壳：元数据可写可读")
	var valid: Dictionary = editor.call("validate_campaign")
	_check(bool(valid.get("ok", false)), "外壳：两关校验通过（%s）" % PUBLISHER.join_errors(valid.get("errors", [])))

	var published: Dictionary = editor.call("publish_campaign",
		{"output_root": TMP_ROOT.path_join("shell_out"), "store_root": TMP_ROOT.path_join("shell_mods")})
	_check(bool(published.get("ok", false)), "外壳：整章发布成功（%s）" % PUBLISHER.join_errors(published.get("errors", [])))
	_check(str(editor.call("last_action").get("action", "")) == "publish", "外壳：最近动作是 publish")

	var src: String = FileAccess.get_file_as_string("res://script/creator/campaign_editor.gd")
	_check(not src.is_empty(), "源码：外壳可读")
	_check(src.contains("add_all_from_project"), "源码：支持一键全部加入")
	_check(not src.contains("change_scene_to"), "源码：外壳不跳场景")

	editor.queue_free()
	await process_frame


## 外壳拖拽落点：`drop_level_at(path, slot)` 是 UI 的真实入口，`slot_for_y` 决定 slot。
func _test_shell_drag(editor: Control) -> void:
	var rows: Array = editor.call("level_rows")
	_check(rows.size() == 2, "拖拽外壳：前置两关")
	if rows.size() != 2:
		return
	var first_path: String = str((rows[0] as Dictionary).get("path", ""))
	var first_id: String = str((rows[0] as Dictionary).get("local_id", ""))
	var second_id: String = str((rows[1] as Dictionary).get("local_id", ""))

	## 拖到末尾：slot = 关卡数。
	var result: Dictionary = editor.call("drop_level_at", first_path, 2)
	_check(bool(result.get("ok", false)), "拖拽外壳：拖到末尾成功")
	_check(int(result.get("from", -1)) == 0 and int(result.get("to", -1)) == 1,
		"拖拽外壳：返回 from=0 to=1（实际 %s）" % str(result))
	var after: Array = editor.call("level_rows")
	_check(str((after[0] as Dictionary).get("local_id", "")) == second_id
		and str((after[1] as Dictionary).get("local_id", "")) == first_id, "拖拽外壳：顺序已交换")
	_check(str(editor.call("last_action").get("action", "")) == "drag_move", "拖拽外壳：记录动作")

	## 拖回最前：slot = 0。
	_check(bool(editor.call("drop_level_at", first_path, 0).get("ok", false)), "拖拽外壳：拖回最前成功")
	after = editor.call("level_rows")
	_check(str((after[0] as Dictionary).get("local_id", "")) == first_id, "拖拽外壳：回到首位")

	## 落回自己位置附近：不改顺序，且不算失败。
	var unchanged: Dictionary = editor.call("drop_level_at", first_path, 0)
	_check(bool(unchanged.get("ok", false)), "拖拽外壳：落回自己前面不改顺序且不报错")
	_check(bool(editor.call("last_action").get("unchanged", false)), "拖拽外壳：标记 unchanged")

	## 反例：不存在的路径 / 越界 slot。
	var ghost: Dictionary = editor.call("drop_level_at", PROJECT_DIR.path_join("ghost.l3dmap"), 0)
	_check(not bool(ghost.get("ok", true)), "拖拽外壳：不存在的关卡被拒")
	_check(_errors_contain(ghost, "level_missing"), "拖拽外壳：错误码 level_missing")
	var bad_slot: Dictionary = editor.call("drop_level_at", first_path, 9)
	_check(not bool(bad_slot.get("ok", true)), "拖拽外壳：越界 slot 被拒")
	_check(_errors_contain(bad_slot, "slot_range"), "拖拽外壳：错误码 slot_range")
	_check(str((editor.call("level_rows")[0] as Dictionary).get("local_id", "")) == first_id,
		"拖拽外壳：被拒后顺序不变")

	## 最终下标入口：0→1 等价于拖到第二位。
	_check(bool(editor.call("drop_level_to_index", 0, 1)), "拖拽外壳：最终下标换算可用")
	after = editor.call("level_rows")
	_check(str((after[1] as Dictionary).get("local_id", "")) == first_id, "拖拽外壳：0→1 落到第二位")
	editor.call("drop_level_to_index", 1, 0)

	## slot_for_y：列表上半行 => 该行之前，下半行 => 之后。
	var list: Control = editor.list_box
	if list == null or list.get_child_count() < 2:
		_check(false, "拖拽外壳：列表行已构建")
		return
	var row0: Control = list.get_child(0) as Control
	var row1: Control = list.get_child(1) as Control
	## 用累加高度构造 y（headless 下 position 全为 0，不能直接读）。
	var h0: float = row0.size.y if row0.size.y > 0.0 else row0.get_combined_minimum_size().y
	var h1: float = row1.size.y if row1.size.y > 0.0 else row1.get_combined_minimum_size().y
	var above_mid: float = h0 * 0.25
	var below_mid: float = h0 * 0.75
	_check(editor.call("slot_for_y", above_mid) == 0, "拖拽落点：第一行上半 → slot 0")
	_check(editor.call("slot_for_y", below_mid) == 1, "拖拽落点：第一行下半 → slot 1")
	var past_end: float = h0 + h1 + 40.0
	_check(editor.call("slot_for_y", past_end) == 2, "拖拽落点：末尾以下 → slot n")

	## 列表容器是 LevelList（拖放回调挂在真正被拖入的控件上）。
	_check(list.has_method("_can_drop_data") and list.has_method("_drop_data"),
		"拖拽外壳：列表容器实现拖放接口")

	## 每行必须是 [panel] -> [line] 两层，把手在 line 里（曾把 panel 的子节点塞给 line.move_child
	## 触发 "Child is not a child of this node."，真实窗口会弹错误框）。
	var row_panel: Control = list.get_child(0) as Control
	var inner: Control = row_panel.get_child(0) as Control if row_panel != null else null
	_check(inner != null and inner.has_method("get_child") and inner.get_child_count() >= 5,
		"拖拽外壳：行内层容器已构建（把手指针/名称/上下移/移除）")
	if inner != null:
		var handle: Control = inner.get_child(0) as Control
		_check(handle != null and handle.get_parent() == inner, "拖拽外壳：把手是行内层容器的子节点")
		_check(handle.has_method("set_drag_forwarding"), "拖拽外壳：把手支持拖拽转发")


func _test_studio_tab() -> void:
	var packed: PackedScene = load("res://scene/creator/studio.tscn") as PackedScene
	_check(packed != null, "Studio：场景可加载")
	if packed == null:
		return
	var studio: Control = packed.instantiate() as Control
	studio.call("set_project_dir", PROJECT_DIR)
	root.add_child(studio)
	await process_frame

	_check(studio.call("current_campaign_page") == null, "Studio：战役页懒加载")
	studio.call("switch_tab", "campaign")
	_check(studio.call("current_tab") == "campaign", "Studio：切到战役页")
	var page: Control = studio.call("current_campaign_page")
	_check(page != null and page.visible, "Studio：战役页已实例化并可见")
	if page != null:
		_check(str(page.call("project_dir")) == PROJECT_DIR, "Studio：项目目录传给战役页")
		_check(page.call("level_rows").is_empty(), "Studio：战役页初始为空（不自动扫描玩家目录）")
	studio.call("switch_tab", "projects")
	if page != null:
		_check(not page.visible, "Studio：切回地图页后战役页隐藏")

	studio.queue_free()
	await process_frame


# ═══════════════════════════════════════ 工具

func _errors_contain(result: Dictionary, code: String) -> bool:
	for item: Variant in result.get("errors", []):
		if item is Dictionary and str((item as Dictionary).get("code", "")) == code:
			return true
		if str(item).contains(code):
			return true
	return false


func _rmrf(path: String) -> void:
	var dir: DirAccess = DirAccess.open(path)
	if dir == null:
		return
	for name: String in dir.get_files():
		dir.remove(name)
	for name: String in dir.get_directories():
		_rmrf(path.path_join(name))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
