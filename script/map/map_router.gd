extends RefCounted

## 地图路由（薄适配）
## ── 架构定位 ──
## 系统：地图 / 模组 ｜ 层：入口适配（RefCounted，无节点）
## 职责：MapKey → 基础 `.tscn`（走现有 request_map）或模组 `.l3dmap`
##       （离树构建后交给 GameSession.request_built_map）；不另造生命周期。
## 依赖：map_key.gd、map_doc.gd、map_doc_builder.gd、flow/game_session.gd、ModService（外部注入）。
## 约束：
##   - 只解析已启用模组的安装目录与 `content.maps` 声明；不接受任意路径、`res://`、`user://` 或 UID。
##   - 构建失败不留下任何入树节点；失败原因放 `last_error()`。
##   - 未注入 ModService 时模组键一律拒绝（不猜测目录）。
## 调用方：
##   const MAP_ROUTER = preload("res://script/map/map_router.gd")
##   MAP_ROUTER.attach_service(mod_service)
##   var err: Error = MAP_ROUTER.request(tree, "mod://author.mod/street")

const MAP_KEY = preload("res://script/map/map_key.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const MAP_DOC_BUILDER = preload("res://script/map/map_doc_builder.gd")
const GAME_SESSION = preload("res://script/flow/game_session.gd")

static var _service: RefCounted = null
static var _last_error: Dictionary = {}


static func attach_service(service: RefCounted) -> void:
	_service = service


## 是否已经接过服务（引导自检用：三处必须同时为真）。
static func has_service() -> bool:
	return _service != null


static func last_error() -> Dictionary:
	return _last_error.duplicate(true)


## 统一请求入口。返回 OK 只代表已排入 deferred 装配，不代表图已入树。
static func request(tree: SceneTree, key: String) -> Error:
	_last_error = {}
	var parsed: Dictionary = MAP_KEY.parse(key)
	if not bool(parsed.get("ok", false)):
		return _fail(ERR_INVALID_PARAMETER, "map_key_invalid", str(parsed.get("reason", "")))
	if str(parsed.get("kind", "")) == "base":
		var err: Error = GAME_SESSION.request_map(tree, str(parsed["path"]))
		if err != OK:
			_fail(err, "base_map_load_failed", str(parsed["path"]))
		return err
	var built: Dictionary = build_mod_map(key)
	if not bool(built.get("ok", false)):
		return _fail(ERR_CANT_OPEN, str((built["errors"][0] as Dictionary).get("code", "map_build_failed")),
			MAP_DOC.join_errors(built.get("errors", [])))
	return GAME_SESSION.request_built_map(tree, key, built["map"])


## 试玩 / 工坊预览专用：从受控目录下的 `.l3dmap` 直接构建并入树，**不查 ModService**。
## 只允许 `user://creator/` 下的文件，且键与文档 id 必须同源（交给 builder 的 expected_* 校验）。
## 生产路径仍是 `request()`；本入口不是「绕过模组门禁的第二条路」。
static func request_document(tree: SceneTree, doc_path: String, map_key: String) -> Error:
	_last_error = {}
	var parsed: Dictionary = MAP_KEY.parse(map_key)
	if not bool(parsed.get("ok", false)) or str(parsed.get("kind", "")) != "mod":
		return _fail(ERR_INVALID_PARAMETER, "preview_key_invalid", "预览键必须是 mod://<mod_id>/<map_id>")
	if not _is_creator_path(doc_path):
		return _fail(ERR_INVALID_PARAMETER, "preview_path_invalid", "预览文档必须在 user://creator/ 下且为 .l3dmap")
	var loaded: Dictionary = MAP_DOC.load_file(doc_path)
	if not bool(loaded.get("ok", false)):
		return _fail(ERR_CANT_OPEN, "preview_doc_unreadable", MAP_DOC.join_errors(loaded.get("errors", [])))
	var built: Dictionary = MAP_DOC_BUILDER.build(loaded["doc"], {"map_key": map_key})
	if not bool(built.get("ok", false)):
		var errors: Array = built.get("errors", [])
		var code: String = "map_build_failed"
		if not errors.is_empty():
			code = str((errors[0] as Dictionary).get("code", code))
		return _fail(ERR_CANT_OPEN, code, MAP_DOC.join_errors(errors))
	var err: Error = GAME_SESSION.request_built_map(tree, map_key, built["map"])
	if err != OK:
		var leaked: Variant = built.get("map", null)
		if leaked is Node:
			(leaked as Node).free()
		_fail(err, "session_refused", "会话拒绝装配预览地图")
	return err


## 只构建不入树：供发布校验、工坊预览与门禁用。
## 返回 {ok, map, errors, warnings, doc, doc_path, summary}
static func build_mod_map(key: String) -> Dictionary:
	_last_error = {}
	var parsed: Dictionary = MAP_KEY.parse(key)
	if not bool(parsed.get("ok", false)) or str(parsed.get("kind", "")) != "mod":
		return {"ok": false, "map": null, "errors": [MAP_DOC.error("map_key_invalid", "", "不是模组地图键")],
			"warnings": [], "doc": {}, "doc_path": "", "summary": {}}
	if _service == null:
		return {"ok": false, "map": null, "errors": [MAP_DOC.error("mod_service_missing", "", "未注入模组服务，拒绝解析模组地图")],
			"warnings": [], "doc": {}, "doc_path": "", "summary": {}}
	var mod_id: String = str(parsed["mod_id"])
	var map_id: String = str(parsed["map_id"])
	if not _is_enabled(mod_id):
		return {"ok": false, "map": null, "errors": [MAP_DOC.error("mod_not_enabled", "", "模组未启用：%s" % mod_id)],
			"warnings": [], "doc": {}, "doc_path": "", "summary": {}}
	var entry: Dictionary = _service.call("entry", mod_id)
	var dir: String = str(entry.get("dir", ""))
	if dir.is_empty():
		return {"ok": false, "map": null, "errors": [MAP_DOC.error("mod_dir_missing", "", "找不到安装目录：%s" % mod_id)],
			"warnings": [], "doc": {}, "doc_path": "", "summary": {}}
	var found: Dictionary = _find_doc_path(dir, entry, mod_id, map_id)
	if not bool(found.get("ok", false)):
		return {"ok": false, "map": null, "errors": found.get("errors", []) as Array,
			"warnings": [], "doc": {}, "doc_path": "", "summary": {}}
	var doc_path: String = str(found["path"])
	var loaded: Dictionary = MAP_DOC.load_file(doc_path)
	if not bool(loaded.get("ok", false)):
		return {"ok": false, "map": null, "errors": loaded.get("errors", []) as Array,
			"warnings": [], "doc": {}, "doc_path": doc_path, "summary": {}}
	var doc: Dictionary = loaded["doc"]
	var result: Dictionary = MAP_DOC_BUILDER.build(doc, {"map_key": key})
	result["doc"] = doc
	result["doc_path"] = doc_path
	return result


## 在清单声明的 content.maps 里按文档 id 匹配，绝不扫描任意目录。
static func _find_doc_path(dir: String, entry: Dictionary, mod_id: String, map_id: String) -> Dictionary:
	var manifest: Dictionary = entry.get("manifest", {})
	var content: Dictionary = manifest.get("content", {})
	var maps_value: Variant = content.get("maps", [])
	var maps: Array = maps_value if maps_value is Array else []
	if maps.is_empty():
		return {"ok": false, "errors": [MAP_DOC.error("mod_maps_missing", "", "模组未声明地图：%s" % mod_id)]}
	var seen_errors: Array = []
	for rel_value: Variant in maps:
		var rel: String = str(rel_value)
		var path: String = dir.path_join(rel)
		if not FileAccess.file_exists(path):
			seen_errors.append(MAP_DOC.error("mod_map_file_missing", rel, "声明的地图文件不存在"))
			continue
		var loaded: Dictionary = MAP_DOC.load_file(path)
		if not bool(loaded.get("ok", false)):
			seen_errors.append(MAP_DOC.error("mod_map_unreadable", rel,
				MAP_DOC.join_errors(loaded.get("errors", []))))
			continue
		var doc: Dictionary = loaded["doc"]
		if str(doc.get("id", "")) == "%s:%s" % [mod_id, map_id]:
			return {"ok": true, "path": path, "errors": []}
	return {"ok": false, "errors": [MAP_DOC.error("mod_map_not_found", "",
		"content.maps 中没有 id=%s:%s" % [mod_id, map_id])] + seen_errors}


## 预览文档白名单：`user://creator/` 下的 `.l3dmap`，且实际存在。
## 子进程传进来的是绝对路径（`user://` 在别的进程里不可解析），所以两种形态都要认。
static func _is_creator_path(path: String) -> bool:
	if path.is_empty() or path.contains(".."):
		return false
	if path.get_extension().to_lower() != "l3dmap":
		return false
	var abs_root: String = ProjectSettings.globalize_path("user://creator").simplify_path()
	var abs_path: String = path
	if path.begins_with("user://") or path.begins_with("res://"):
		abs_path = ProjectSettings.globalize_path(path)
	elif not path.is_absolute_path():
		return false
	if not abs_path.simplify_path().begins_with(abs_root + "/"):
		return false
	return FileAccess.file_exists(path)


static func _is_enabled(mod_id: String) -> bool:
	if _service == null:
		return false
	for id_value: Variant in _service.call("order"):
		if str(id_value) == mod_id:
			return true
	return false


static func _fail(err: Error, code: String, message: String) -> Error:
	_last_error = {"code": code, "path": "", "message": message}
	return err
