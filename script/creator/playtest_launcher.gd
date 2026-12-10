extends RefCounted

## 编辑器原地试玩启动器
## ── 架构定位 ──
## 系统：创作工坊 ｜ 层：适配（RefCounted，无节点）
## 职责：把编辑器里的文档写成临时 `.l3dmap`，再用**子进程**拉起
##       `scene/creator/playtest.tscn` 装图运行；本类不碰 GameSession。
## 依赖：map_doc.gd、map_key.gd。
## 约束：
##   - 只写 `user://creator/playtest/`，只允许从该目录读回；不写玩家存档目录。
##   - 试玩是**独立进程**：编辑器进程内的 Global/Players/Director/ModService 完全不受影响，
##     试玩崩了也炸不到编辑器。
##   - 子进程命令行走 `--` 之后的 user args；主进程参数一条都不改。
## 调用方：
##   const LAUNCHER = preload("res://script/creator/playtest_launcher.gd")
##   var prep: Dictionary = LAUNCHER.prepare(doc)
##   var spawned: Dictionary = LAUNCHER.spawn(str(prep["path"]))

const MAP_DOC = preload("res://script/map/map_doc.gd")
const MAP_KEY = preload("res://script/map/map_key.gd")

const ROOT_DIR := "user://creator/playtest"
## 整章试玩：每章一个子目录，避免上一章的残留文件与新章混在一起。
const CHAPTER_DIR := "user://creator/playtest/chapter"
const SCENE_PATH := "res://scene/creator/playtest.tscn"
const ARG_PREFIX := "--l3d-playtest="
## 整章试玩参数：值是**章节目录**（内含每关 `<local_id>.l3dmap` 与 `chapter.json`）。
const CHAPTER_ARG_PREFIX := "--l3d-playtest-chapter="
const MANIFEST_NAME := "chapter.json"


## 校验并落盘。返回 {ok, path, abs_path, map_key, errors}
## `path` 是 `user://` 形态（写文件用），`abs_path` 给子进程与门禁用。
static func prepare(doc: Dictionary) -> Dictionary:
	if doc.is_empty():
		return _fail([MAP_DOC.error("doc_empty", "", "没有可试玩的文档")])
	var parts: PackedStringArray = str(doc.get("id", "")).split(":", true, 1)
	if parts.size() != 2 or not MAP_KEY.is_valid_mod_id(parts[0]) or not MAP_KEY.is_valid_local_id(parts[1]):
		return _fail([MAP_DOC.error("doc_id_invalid", "id", "文档 id 必须是 <mod_id>:<local_id>")])
	var mod_id: String = parts[0]
	var local_id: String = parts[1]
	## 先用装载口径校验一遍：试玩不是「先起进程再报错」，错在编辑器里就要说清楚。
	var checked: Dictionary = MAP_DOC.validate(doc, {
		"require_catalog": true,
		"expected_mod_id": mod_id,
		"expected_map_id": local_id,
	})
	if not bool(checked.get("ok", false)):
		return _fail(checked.get("errors", []))

	var path: String = ROOT_DIR.path_join("%s.l3dmap" % local_id)
	if DirAccess.make_dir_recursive_absolute(ROOT_DIR) != OK:
		return _fail([MAP_DOC.error("playtest_dir", "", "无法创建试玩目录：%s" % ROOT_DIR)])
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return _fail([MAP_DOC.error("playtest_io", "", "无法写入试玩文件：%s" % path)])
	file.store_string(JSON.stringify(doc, "\t"))
	file.close()
	return {
		"ok": true,
		"path": path,
		"abs_path": ProjectSettings.globalize_path(path),
		"map_key": "mod://%s/%s" % [mod_id, local_id],
		"errors": [],
	}


## 文档身份 → MapKey。文档 id 与键必须同源，否则装载期会被 `expected_*` 拒绝。
static func map_key_for(doc: Dictionary) -> String:
	var parts: PackedStringArray = str(doc.get("id", "")).split(":", true, 1)
	if parts.size() != 2:
		return ""
	return MAP_KEY.make_mod(parts[0], parts[1])


## 子进程完整命令行（含可执行文件本身）。
static func command_line(doc_path: String) -> PackedStringArray:
	var exe: String = OS.get_executable_path()
	var project: String = ProjectSettings.globalize_path("res://")
	var abs_doc: String = doc_path
	if doc_path.begins_with("user://") or doc_path.begins_with("res://"):
		abs_doc = ProjectSettings.globalize_path(doc_path)
	return PackedStringArray([exe, "--path", project, SCENE_PATH, "--", ARG_PREFIX + abs_doc])


## 起子进程。`dry_run=true` 只返回命令行，供门禁断言（不真开窗口）。
static func spawn(doc_path: String, dry_run: bool = false) -> Dictionary:
	if not is_allowed_path(doc_path):
		return {"ok": false, "pid": -1, "command": PackedStringArray(),
			"errors": ["试玩文件必须在 %s 下" % ROOT_DIR]}
	if not FileAccess.file_exists(doc_path):
		return {"ok": false, "pid": -1, "command": PackedStringArray(),
			"errors": ["试玩文件不存在：%s" % doc_path]}
	var cmd: PackedStringArray = command_line(doc_path)
	if dry_run:
		return {"ok": true, "pid": -1, "command": cmd, "errors": []}
	## 导出版没有项目路径概念，`--path` 会被忽略、拉起的是游戏本体而不是场景。
	## 试玩是编辑器能力，导出包里直接拒绝，不制造半个能跑的子进程。
	if not OS.has_feature("editor"):
		return {"ok": false, "pid": -1, "command": cmd, "errors": ["试玩只在编辑器内可用"]}
	var pid: int = OS.create_process(cmd[0], cmd.slice(1))
	if pid <= 0:
		return {"ok": false, "pid": -1, "command": cmd, "errors": ["无法启动试玩进程"]}
	return {"ok": true, "pid": pid, "command": cmd, "errors": []}


## 子进程侧解析：只认 `--` 之后的 `--l3d-playtest=`，且必须落在允许目录。
static func parse_args(args: PackedStringArray) -> Dictionary:
	for arg: String in args:
		if not arg.begins_with(ARG_PREFIX):
			continue
		var doc_path: String = arg.substr(ARG_PREFIX.length())
		if not is_allowed_path(doc_path):
			return {"ok": false, "doc_path": doc_path, "errors": ["试玩文件路径非法"]}
		if not FileAccess.file_exists(doc_path):
			return {"ok": false, "doc_path": doc_path, "errors": ["试玩文件不存在"]}
		return {"ok": true, "doc_path": doc_path, "errors": []}
	return {"ok": false, "doc_path": "", "errors": ["缺少 %s 参数" % ARG_PREFIX]}


## 允许目录判定：绝对路径归一后必须以试玩根为前缀、扩展名 `.l3dmap`、不含 `..`。
## 只做字符级判断，不做 IO；`user://`/`res://` 形态先 globalize。
static func is_allowed_path(path: String) -> bool:
	if path.is_empty() or path.contains(".."):
		return false
	var abs_path: String = path
	if path.begins_with("user://") or path.begins_with("res://"):
		abs_path = ProjectSettings.globalize_path(path)
	elif not path.is_absolute_path():
		return false
	abs_path = abs_path.simplify_path()
	if abs_path.get_extension().to_lower() != "l3dmap":
		return false
	var abs_root: String = ProjectSettings.globalize_path(ROOT_DIR).simplify_path()
	return abs_path.begins_with(abs_root + "/")


## 清掉上次试玩残留（同目录其它 `.l3dmap`），避免 user:// 越积越多。
## 只删本目录下的直接子文件，不递归。
static func cleanup_stale(keep_path: String = "") -> int:
	var dir: DirAccess = DirAccess.open(ROOT_DIR)
	if dir == null:
		return 0
	var keep_abs: String = ProjectSettings.globalize_path(keep_path).simplify_path() if not keep_path.is_empty() else ""
	var removed: int = 0
	for name: String in dir.get_files():
		if name.get_extension().to_lower() != "l3dmap":
			continue
		var child: String = ROOT_DIR.path_join(name)
		if not keep_abs.is_empty() and ProjectSettings.globalize_path(child).simplify_path() == keep_abs:
			continue
		if dir.remove(name) == OK:
			removed += 1
	return removed


static func _fail(errors: Array) -> Dictionary:
	return {"ok": false, "path": "", "abs_path": "", "map_key": "", "errors": errors}


# ── 整章试玩 ─────────────────────────────────────────
##
## 把整章的每张地图写到 `user://creator/playtest/chapter/<local_id>.l3dmap`，
## 再写一份 `chapter.json` 记录顺序与首关。子进程用 `--l3d-playtest-chapter=<目录>` 启动，
## 主机从首关开始装配；玩家走进传送点时由 `TeleportPoint → Global.loading_change_scene
## → MapRouter.request` 逐关切换，和正式游戏走同一条切图路径。
##
## 这与单图试玩的区别只在「多张图 + 一个目录清单」，不引入新的运行时机制：
## 关卡间跳转、到达锚点、出生点全部由地图文档自己描述。
##
## `levels` 是 `[{local_id, doc}]`，顺序即关卡顺序。返回 {ok, dir, abs_dir, first_map_key, errors}。
static func prepare_chapter(levels: Array, chapter_local: String = "chapter") -> Dictionary:
	if levels.is_empty():
		return _chapter_fail([MAP_DOC.error("chapter_empty", "levels", "没有可试玩的关卡")])
	if not MAP_KEY.is_valid_local_id(chapter_local):
		return _chapter_fail([MAP_DOC.error("chapter_id_invalid", "chapter", "章节 id 不合法：%s" % chapter_local)])
	var dir: String = CHAPTER_DIR.path_join(chapter_local if chapter_local != "chapter" else "")
	dir = dir.trim_suffix("/")
	if DirAccess.make_dir_recursive_absolute(dir) != OK:
		return _chapter_fail([MAP_DOC.error("chapter_dir", "dir", "无法创建章节目录：%s" % dir)])
	## 先清旧关卡：否则上一章多出来的图会留在目录里，子进程可能读到过期文件。
	_remove_chapter_maps(dir)

	var order: Array[String] = []
	var seen: Dictionary = {}
	for i: int in levels.size():
		var item: Dictionary = levels[i]
		var doc_value: Variant = item.get("doc", null)
		if not (doc_value is Dictionary):
			return _chapter_fail([MAP_DOC.error("chapter_doc", "levels[%d]" % i, "缺少地图文档")])
		var doc: Dictionary = doc_value
		var parts: PackedStringArray = str(doc.get("id", "")).split(":", true, 1)
		if parts.size() != 2:
			return _chapter_fail([MAP_DOC.error("chapter_doc_id", "levels[%d].id" % i,
				"文档 id 必须是 <mod_id>:<local_id>")])
		var local_id: String = parts[1]
		if seen.has(local_id):
			return _chapter_fail([MAP_DOC.error("chapter_dup", "levels[%d]" % i,
				"关卡 id 重复：%s" % local_id)])
		seen[local_id] = true
		## 与单图试玩同一套校验：装载口径先过一遍，错在编辑器里说清楚。
		var checked: Dictionary = MAP_DOC.validate(doc, {
			"require_catalog": true,
			"expected_mod_id": parts[0],
			"expected_map_id": local_id,
		})
		if not bool(checked.get("ok", false)):
			for err: Variant in checked.get("errors", []):
				return _chapter_fail([MAP_DOC.error("chapter_map_invalid", "levels[%d]" % i,
					MAP_DOC.join_errors([err]))])
		var path: String = dir.path_join("%s.l3dmap" % local_id)
		var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
		if file == null:
			return _chapter_fail([MAP_DOC.error("chapter_io", "levels[%d]" % i,
				"无法写入：%s" % path)])
		file.store_string(JSON.stringify(doc, "\t"))
		file.close()
		order.append(local_id)

	var manifest: Dictionary = {
		"format": "l3d_playtest_chapter",
		"version": 1,
		"chapter_local": chapter_local,
		"order": order,
		"first": order[0],
	}
	var manifest_path: String = dir.path_join(MANIFEST_NAME)
	var mf: FileAccess = FileAccess.open(manifest_path, FileAccess.WRITE)
	if mf == null:
		return _chapter_fail([MAP_DOC.error("chapter_io", "manifest", "无法写入：%s" % manifest_path)])
	mf.store_string(JSON.stringify(manifest, "\t"))
	mf.close()

	var first_parts: PackedStringArray = str((levels[0] as Dictionary)["doc"].get("id", "")).split(":", true, 1)
	return {
		"ok": true,
		"dir": dir,
		"abs_dir": ProjectSettings.globalize_path(dir),
		"first_map_key": "mod://%s/%s" % [first_parts[0], order[0]],
		"order": order,
		"errors": [],
	}


## 整章子进程命令行。
static func chapter_command_line(chapter_dir: String) -> PackedStringArray:
	var exe: String = OS.get_executable_path()
	var project: String = ProjectSettings.globalize_path("res://")
	var abs_dir: String = chapter_dir
	if chapter_dir.begins_with("user://") or chapter_dir.begins_with("res://"):
		abs_dir = ProjectSettings.globalize_path(chapter_dir)
	return PackedStringArray([exe, "--path", project, SCENE_PATH, "--", CHAPTER_ARG_PREFIX + abs_dir])


## 起整章子进程。`dry_run=true` 只返回命令行。
static func spawn_chapter(chapter_dir: String, dry_run: bool = false) -> Dictionary:
	if not is_allowed_chapter_dir(chapter_dir):
		return {"ok": false, "pid": -1, "command": PackedStringArray(),
			"errors": ["章节目录必须在 %s 下" % CHAPTER_DIR]}
	if not FileAccess.file_exists(chapter_dir.path_join(MANIFEST_NAME)):
		return {"ok": false, "pid": -1, "command": PackedStringArray(),
			"errors": ["章节清单不存在：%s" % chapter_dir.path_join(MANIFEST_NAME)]}
	var cmd: PackedStringArray = chapter_command_line(chapter_dir)
	if dry_run:
		return {"ok": true, "pid": -1, "command": cmd, "errors": []}
	if not OS.has_feature("editor"):
		return {"ok": false, "pid": -1, "command": cmd, "errors": ["整章试玩只在编辑器内可用"]}
	var pid: int = OS.create_process(cmd[0], cmd.slice(1))
	if pid <= 0:
		return {"ok": false, "pid": -1, "command": cmd, "errors": ["无法启动整章试玩进程"]}
	return {"ok": true, "pid": pid, "command": cmd, "errors": []}


## 子进程侧解析整章参数。返回 {ok, chapter_dir, manifest, errors}。
static func parse_chapter_args(args: PackedStringArray) -> Dictionary:
	for arg: String in args:
		if not arg.begins_with(CHAPTER_ARG_PREFIX):
			continue
		var dir: String = arg.substr(CHAPTER_ARG_PREFIX.length())
		if not is_allowed_chapter_dir(dir):
			return {"ok": false, "chapter_dir": dir, "manifest": {}, "errors": ["章节目录路径非法"]}
		var manifest_path: String = dir.path_join(MANIFEST_NAME)
		if not FileAccess.file_exists(manifest_path):
			return {"ok": false, "chapter_dir": dir, "manifest": {}, "errors": ["章节清单不存在"]}
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(manifest_path))
		if not (parsed is Dictionary):
			return {"ok": false, "chapter_dir": dir, "manifest": {}, "errors": ["章节清单不是合法 JSON"]}
		var manifest: Dictionary = parsed
		if str(manifest.get("format", "")) != "l3d_playtest_chapter":
			return {"ok": false, "chapter_dir": dir, "manifest": {}, "errors": ["章节清单格式不匹配"]}
		return {"ok": true, "chapter_dir": dir, "manifest": manifest, "errors": []}
	return {"ok": false, "chapter_dir": "", "manifest": {}, "errors": ["缺少 %s 参数" % CHAPTER_ARG_PREFIX]}


## 章节目录白名单：归一后必须以章节根为前缀，不含 `..`。不要求扩展名（目录没有）。
static func is_allowed_chapter_dir(path: String) -> bool:
	if path.is_empty() or path.contains(".."):
		return false
	var abs_path: String = path
	if path.begins_with("user://") or path.begins_with("res://"):
		abs_path = ProjectSettings.globalize_path(path)
	elif not path.is_absolute_path():
		return false
	abs_path = abs_path.simplify_path()
	var abs_root: String = ProjectSettings.globalize_path(CHAPTER_DIR).simplify_path()
	return abs_path == abs_root or abs_path.begins_with(abs_root + "/")


## 取章节里某关的文档路径（子进程按序切图时用）。
static func chapter_map_path(chapter_dir: String, local_id: String) -> String:
	if not MAP_KEY.is_valid_local_id(local_id):
		return ""
	return chapter_dir.path_join("%s.l3dmap" % local_id)


static func _remove_chapter_maps(dir: String) -> void:
	var d: DirAccess = DirAccess.open(dir)
	if d == null:
		return
	for name: String in d.get_files():
		var ext: String = name.get_extension().to_lower()
		if ext == "l3dmap" or name == MANIFEST_NAME:
			d.remove(name)


static func _chapter_fail(errors: Array) -> Dictionary:
	return {"ok": false, "dir": "", "abs_dir": "", "first_map_key": "", "order": [], "errors": errors}
