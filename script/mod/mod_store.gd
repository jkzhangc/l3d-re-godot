extends RefCounted

## 模组安装事务与状态存储（L1）
## ── 架构定位 ──
## 系统：模组加载 ｜ 层：文件系统/状态（RefCounted，无节点）
## 职责：
##   - staging 限额解压 → 校验 → 原子提交到 installed/<id>/<version>-<sha256>/
##   - 扫描并重新核验已安装版本（清单、大小、SHA-256、无未声明文件）
##   - 读写 mods_state.json 的 active/pending 指针（原子替换）
##   - 回收未被引用的旧版本与残留 staging
## 依赖：mod_package、mod_manifest、mod_json、mod_paths。
## 约束：
##   - 不可变版本目录：已存在且内容一致则幂等复用；同版本不同哈希一律拒绝，不覆盖。
##   - 同进程绝不删除当前 active/pending 引用的目录；回收只删未引用版本。
##   - 所有写操作限定在注入的 root 内，路径先 simplify 再比对前缀，防穿越。
##   - 状态文件坏掉时不静默当“无模组”：返回 corrupted=true，由服务层降级 SAFE_MODE。
## 调用方：
##   const MOD_STORE = preload("res://script/mod/mod_store.gd")
##   var store = MOD_STORE.new("user://mods")
##   var r = store.install_package("user://mods/downloads/x.zip")
##   store.set_pending(["a.b"], [{"id":"a.b","version":"1.0.0","sha256":"..."}])

const MOD_JSON = preload("res://script/mod/mod_json.gd")
const MOD_MANIFEST = preload("res://script/mod/mod_manifest.gd")
const MOD_PACKAGE = preload("res://script/mod/mod_package.gd")

const STATE_SCHEMA_VERSION := 1
const STATE_FILE := "mods_state.json"
const STATE_BACKUP := "mods_state.json.bak"
const STATE_TEMP := "mods_state.json.tmp"
const MAX_SCAN_DIRS := 4096
const MAX_TREE_DEPTH := 32
const MAX_STATE_BYTES := 1048576

var _root: String = "user://mods"
var _errors: Array[String] = []
var _id_re: RegEx
var _version_re: RegEx


func _init(root: String = "user://mods") -> void:
	var trimmed: String = root.strip_edges()
	if trimmed.ends_with("/"):
		trimmed = trimmed.substr(0, trimmed.length() - 1)
	_root = trimmed if not trimmed.is_empty() else "user://mods"
	_id_re = RegEx.new()
	_id_re.compile("^[a-z0-9_]+(\\.[a-z0-9_]+)*$")
	_version_re = RegEx.new()
	_version_re.compile("^[0-9]{1,4}\\.[0-9]{1,4}\\.[0-9]{1,4}$")


func root() -> String:
	return _root


func installed_root() -> String:
	return _root.path_join("installed")


func staging_root() -> String:
	return _root.path_join("staging")


func downloads_root() -> String:
	return _root.path_join("downloads")


func state_path() -> String:
	return _root.path_join(STATE_FILE)


func errors() -> Array[String]:
	return _errors.duplicate()


## ── 安装 ────────────────────────────────────────────────────────────────

## 安装一个 L1 ZIP。返回 {ok, id, version, sha256, dir, reused, errors}
func install_package(zip_path: String) -> Dictionary:
	_errors.clear()
	var result: Dictionary = {
		"ok": false, "id": "", "version": "", "sha256": "", "dir": "", "reused": false, "errors": [],
	}
	if not FileAccess.file_exists(zip_path):
		return _install_fail(result, "包不存在：%s" % zip_path)
	var package_sha: String = FileAccess.get_sha256(zip_path)
	if not _is_sha256(package_sha):
		return _install_fail(result, "无法计算包哈希：%s" % zip_path)

	var pkg: RefCounted = MOD_PACKAGE.new()
	if not bool(pkg.call("open_package", zip_path)):
		var open_errors: Array = pkg.call("errors")
		return _install_fail(result, _join_errors(open_errors, "包结构校验失败"))
	if not bool(pkg.call("load_manifest")):
		var manifest_errors: Array = pkg.call("errors")
		return _install_fail(result, _join_errors(manifest_errors, "清单校验失败"))

	var manifest: Dictionary = pkg.call("manifest")
	var mod_id: String = str(pkg.call("mod_id"))
	var version: String = str(manifest.get("version", ""))
	if not _valid_id(mod_id):
		return _install_fail(result, "清单 id 非法：%s" % mod_id)
	if not _valid_version(version):
		return _install_fail(result, "清单 version 非法：%s" % version)

	result["id"] = mod_id
	result["version"] = version
	result["sha256"] = package_sha
	var dest: String = _version_dir(mod_id, version, package_sha)
	result["dir"] = dest

	# 幂等：完全相同的包已安装 → 复核后直接复用。
	if DirAccess.dir_exists_absolute(_global(dest)):
		var existing: Dictionary = verify_installed(dest)
		if bool(existing.get("ok", false)):
			result["ok"] = true
			result["reused"] = true
			return result
		return _install_fail(result, "已存在的不可变目录内容不一致：%s" % dest)

	# 同版本但不同内容：拒绝，避免静默覆盖版本语义。
	var same_version: String = _find_version_dir(mod_id, version)
	if not same_version.is_empty():
		return _install_fail(result, "版本 %s 已安装但哈希不同（现有 %s），拒绝覆盖；请提升版本号" % [
			version, same_version.get_file().substr(version.length() + 1)
		])

	var stage: String = staging_root().path_join("%s-%d" % [mod_id, Time.get_ticks_usec()])
	if DirAccess.make_dir_recursive_absolute(_global(stage)) != OK:
		return _install_fail(result, "无法创建暂存目录：%s" % stage)
	if not bool(pkg.call("materialize", stage, true)):
		var write_errors: Array = pkg.call("errors")
		_remove_tree(stage)
		return _install_fail(result, _join_errors(write_errors, "写入暂存目录失败"))

	# 清单本身不在 files 声明内，需单独原样落盘，供启动复核与不可变目录自证。
	if not bool(pkg.call("extract_manifest", stage.path_join("mod.json"))):
		var manifest_errors2: Array = pkg.call("errors")
		_remove_tree(stage)
		return _install_fail(result, _join_errors(manifest_errors2, "写入清单失败"))

	# 落盘后再独立复核一次（不信任写入过程的中间状态）。
	var staged: Dictionary = verify_installed(stage)
	if not bool(staged.get("ok", false)):
		_remove_tree(stage)
		return _install_fail(result, "暂存内容复核失败：%s" % ", ".join(staged.get("errors", [])))

	var parent: String = dest.get_base_dir()
	if DirAccess.make_dir_recursive_absolute(_global(parent)) != OK:
		_remove_tree(stage)
		return _install_fail(result, "无法创建安装目录：%s" % parent)
	if DirAccess.rename_absolute(_global(stage), _global(dest)) != OK:
		_remove_tree(stage)
		return _install_fail(result, "原子提交失败：%s → %s" % [stage, dest])

	result["ok"] = true
	return result


func _install_fail(result: Dictionary, message: String) -> Dictionary:
	_errors.append(message)
	(result["errors"] as Array).append(message)
	result["ok"] = false
	return result


## ── 已安装扫描与核验 ────────────────────────────────────────────────────

## 扫描 installed/ 下所有版本目录并逐项核验。
## 返回 [{id, version, sha256, dir, ok, errors, manifest}]
func scan_installed() -> Array:
	var out: Array = []
	var base_global: String = _global(installed_root())
	if not DirAccess.dir_exists_absolute(base_global):
		return out
	var id_dirs: Array[String] = _list_dirs(installed_root())
	for id_dir: String in id_dirs:
		if not _valid_id(id_dir):
			out.append({"id": id_dir, "version": "", "sha256": "", "dir": "", "ok": false, "errors": ["安装目录名不是合法模组 id"], "manifest": {}, "manifest_hash": "", "files": {}})
			continue
		var mod_root: String = installed_root().path_join(id_dir)
		for version_dir: String in _list_dirs(mod_root):
			var parsed: Dictionary = _parse_version_dir(version_dir)
			var item: Dictionary = {
				"id": id_dir,
				"version": str(parsed.get("version", "")),
				"sha256": str(parsed.get("sha256", "")),
				"dir": mod_root.path_join(version_dir),
				"ok": false,
				"errors": [],
				"manifest": {},
			}
			if parsed.is_empty():
				(item["errors"] as Array).append("版本目录名不是 <version>-<sha256>：%s" % version_dir)
				out.append(item)
				continue
			var verified: Dictionary = verify_installed(str(item["dir"]))
			item["ok"] = bool(verified.get("ok", false))
			item["errors"] = verified.get("errors", [])
			item["manifest"] = verified.get("manifest", {})
			item["manifest_hash"] = str(verified.get("manifest_hash", ""))
			item["files"] = verified.get("files", {})
			out.append(item)
	return out


## 核验一个不可变版本目录：清单可读、字段合法、文件集合与哈希完全一致。
## 返回 {ok, errors, manifest, files}
func verify_installed(dir: String) -> Dictionary:
	var errors: Array[String] = []
	var manifest_path: String = dir.path_join("mod.json")
	if not FileAccess.file_exists(manifest_path):
		return {"ok": false, "errors": ["缺少 mod.json：%s" % dir], "manifest": {}, "files": {}, "manifest_hash": ""}

	var json: RefCounted = MOD_JSON.new()
	var text: String = FileAccess.get_file_as_string(manifest_path)
	if text.length() > MAX_STATE_BYTES:
		return {"ok": false, "errors": ["mod.json 过大"], "manifest": {}, "files": {}, "manifest_hash": ""}
	var parsed: Variant = json.call("parse_text", text)
	if parsed == null:
		return {"ok": false, "errors": ["mod.json 无法解析：%s" % str(json.call("last_error"))], "manifest": {}, "files": {}, "manifest_hash": ""}

	var mv: RefCounted = MOD_MANIFEST.new()
	if not bool(mv.call("validate", parsed)):
		var mv_errors: Array = mv.call("errors")
		for item: Variant in mv_errors:
			errors.append(str(item))
		return {"ok": false, "errors": errors, "manifest": {}, "files": {}, "manifest_hash": ""}

	var manifest: Dictionary = mv.call("manifest")
	# mod.json 自身不在 files 声明内（方案约定 files 覆盖载荷），但它必须存在于目录中。
	var declared: Dictionary = {"mod.json": true}
	var files: Dictionary = {}
	for entry_value: Variant in manifest.get("files", []):
		var entry: Dictionary = entry_value
		var path: String = str(entry["path"])
		declared[path] = true
		var target: String = dir.path_join(path)
		if not FileAccess.file_exists(target):
			errors.append("声明文件缺失：%s" % path)
			continue
		var size: int = _file_size(target)
		if size != int(entry["size"]):
			errors.append("文件大小不符：%s（实际 %d，声明 %d）" % [path, size, int(entry["size"])])
			continue
		var sha: String = FileAccess.get_sha256(target)
		if sha != str(entry["sha256"]):
			errors.append("文件哈希不符：%s" % path)
			continue
		files[path] = sha

	for found: String in _list_files_recursive(dir):
		if not declared.has(found):
			errors.append("存在未声明文件：%s" % found)

	return {
		"ok": errors.is_empty(),
		"errors": errors,
		"manifest": manifest,
		"files": files,
		"manifest_hash": str(mv.call("manifest_hash")),
	}


## ── 状态（active / pending） ────────────────────────────────────────────

func empty_state() -> Dictionary:
	return {
		"schema_version": STATE_SCHEMA_VERSION,
		"active": {"order": [], "mods": []},
		"pending": {"order": [], "mods": []},
	}


## 返回 {state, corrupted, errors}
func load_state() -> Dictionary:
	var path: String = state_path()
	if not FileAccess.file_exists(path):
		return {"state": empty_state(), "corrupted": false, "errors": []}
	var text: String = FileAccess.get_file_as_string(path)
	if text.length() > MAX_STATE_BYTES:
		return {"state": empty_state(), "corrupted": true, "errors": ["状态文件过大"]}
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return {"state": empty_state(), "corrupted": true, "errors": ["状态文件不是合法 JSON 对象"]}
	var doc: Dictionary = parsed
	var errors: Array[String] = []
	if int(doc.get("schema_version", -1)) != STATE_SCHEMA_VERSION:
		errors.append("状态 schema 版本不支持：%s" % str(doc.get("schema_version", "")))
	var state: Dictionary = empty_state()
	for slot: String in ["active", "pending"]:
		var raw: Variant = doc.get(slot, {})
		if not (raw is Dictionary):
			errors.append("%s 不是对象" % slot)
			continue
		var parsed_slot: Dictionary = _parse_slot(raw, errors, slot)
		state[slot] = parsed_slot
	if not errors.is_empty():
		return {"state": empty_state(), "corrupted": true, "errors": errors}
	return {"state": state, "corrupted": false, "errors": []}


func _parse_slot(raw: Dictionary, errors: Array[String], label: String) -> Dictionary:
	var order: Array = []
	var ids: Dictionary = {}
	var mods: Array = []
	var raw_order: Variant = raw.get("order", [])
	if raw_order is Array:
		for item: Variant in raw_order:
			var id: String = str(item)
			if _valid_id(id) and not ids.has(id):
				order.append(id)
				ids[id] = true
	var raw_mods: Variant = raw.get("mods", [])
	if raw_mods is Array:
		for entry_value: Variant in raw_mods:
			if not (entry_value is Dictionary):
				errors.append("%s.mods 含非对象条目" % label)
				continue
			var entry: Dictionary = entry_value
			var id2: String = str(entry.get("id", ""))
			var version: String = str(entry.get("version", ""))
			var sha: String = str(entry.get("sha256", ""))
			if not _valid_id(id2) or not _valid_version(version) or not _is_sha256(sha):
				errors.append("%s 条目字段非法：%s" % [label, id2])
				continue
			mods.append({"id": id2, "version": version, "sha256": sha})
			if not ids.has(id2):
				order.append(id2)
				ids[id2] = true
	return {"order": order, "mods": mods}


## 原子写状态：先写 tmp，再把现有文件轮转为 bak，最后替换。
func save_state(state: Dictionary) -> bool:
	_errors.clear()
	if DirAccess.make_dir_recursive_absolute(_global(_root)) != OK:
		_errors.append("无法创建模组根目录：%s" % _root)
		return false
	var text: String = JSON.stringify(state, "  ", true)
	var tmp: String = _root.path_join(STATE_TEMP)
	var file: FileAccess = FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		_errors.append("无法写入临时状态：%s" % tmp)
		return false
	file.store_string(text)
	file.flush()
	file.close()
	if FileAccess.get_file_as_string(tmp) != text:
		_errors.append("状态临时文件校验失败")
		return false

	var target: String = state_path()
	var backup: String = _root.path_join(STATE_BACKUP)
	if FileAccess.file_exists(target):
		if FileAccess.file_exists(backup):
			DirAccess.remove_absolute(_global(backup))
		DirAccess.rename_absolute(_global(target), _global(backup))
	if DirAccess.rename_absolute(_global(tmp), _global(target)) != OK:
		# 回滚到备份，避免出现“无状态文件”的中间态。
		if FileAccess.file_exists(backup):
			DirAccess.rename_absolute(_global(backup), _global(target))
		_errors.append("状态文件替换失败")
		return false
	return true


## 校验并写入 pending。order 只做偏好排序，实际顺序由 resolver 决定。
## 返回 {ok, order, errors}
func set_pending(order: Array, mods: Array) -> Dictionary:
	_errors.clear()
	var known: Dictionary = {}
	var installed: Array = scan_installed()
	for item_value: Variant in installed:
		var item: Dictionary = item_value
		if bool(item.get("ok", false)):
			known["%s|%s|%s" % [str(item["id"]), str(item["version"]), str(item["sha256"])]] = true

	var normalized_mods: Array = []
	var seen: Dictionary = {}
	for mod_value: Variant in mods:
		if not (mod_value is Dictionary):
			_errors.append("pending mods 含非对象条目")
			continue
		var mod: Dictionary = mod_value
		var id: String = str(mod.get("id", ""))
		var version: String = str(mod.get("version", ""))
		var sha: String = str(mod.get("sha256", ""))
		var key: String = "%s|%s|%s" % [id, version, sha]
		if not known.has(key):
			_errors.append("未安装或内容已变更，不能设为本版本：%s %s" % [id, version])
			continue
		if seen.has(id):
			_errors.append("pending 中同一模组出现多次：%s" % id)
			continue
		seen[id] = true
		normalized_mods.append({"id": id, "version": version, "sha256": sha})
	if not _errors.is_empty():
		return {"ok": false, "order": [], "errors": _errors.duplicate()}

	var normalized_order: Array = []
	var placed: Dictionary = {}
	if order is Array:
		for item2: Variant in order:
			var id2: String = str(item2)
			if seen.has(id2) and not placed.has(id2):
				normalized_order.append(id2)
				placed[id2] = true
	var leftovers: Array[String] = []
	for id3: Variant in seen.keys():
		if not placed.has(str(id3)):
			leftovers.append(str(id3))
	leftovers.sort()
	normalized_order.append_array(leftovers)

	var loaded: Dictionary = load_state()
	if bool(loaded.get("corrupted", false)):
		return {"ok": false, "order": [], "errors": ["现有状态文件已损坏，拒绝覆盖：%s" % ", ".join(loaded.get("errors", []))]}
	var state: Dictionary = loaded["state"]
	state["pending"] = {"order": normalized_order, "mods": normalized_mods}
	if not save_state(state):
		return {"ok": false, "order": [], "errors": _errors.duplicate()}
	return {"ok": true, "order": normalized_order, "errors": []}


## 重启成功后把本次 pending 提升为 active。
func promote_pending_to_active() -> bool:
	var loaded: Dictionary = load_state()
	if bool(loaded.get("corrupted", false)):
		_errors.append("状态文件损坏，不能提升 active")
		return false
	var state: Dictionary = loaded["state"]
	state["active"] = (state["pending"] as Dictionary).duplicate(true)
	return save_state(state)


## 只读解析 pending 引用的具体安装条目；返回 {ok, entries, errors}
func resolve_pending_entries() -> Dictionary:
	var loaded: Dictionary = load_state()
	if bool(loaded.get("corrupted", false)):
		return {"ok": false, "entries": [], "errors": loaded.get("errors", [])}
	var state: Dictionary = loaded["state"]
	var pending: Dictionary = state["pending"]
	var by_key: Dictionary = {}
	for item_value: Variant in scan_installed():
		var item: Dictionary = item_value
		if not bool(item.get("ok", false)):
			continue
		by_key["%s|%s|%s" % [str(item["id"]), str(item["version"]), str(item["sha256"])]] = item

	var entries: Array = []
	var errors: Array[String] = []
	for mod_value: Variant in pending.get("mods", []):
		var mod: Dictionary = mod_value
		var key: String = "%s|%s|%s" % [str(mod["id"]), str(mod["version"]), str(mod["sha256"])]
		if not by_key.has(key):
			errors.append("找不到已安装版本或内容已变：%s %s" % [str(mod["id"]), str(mod["version"])])
			continue
		var entry: Dictionary = (by_key[key] as Dictionary).duplicate(true)
		entry["manifest"] = (entry.get("manifest", {}) as Dictionary).duplicate(true)
		entries.append(entry)
	if not errors.is_empty():
		return {"ok": false, "entries": [], "errors": errors}
	return {"ok": true, "entries": entries, "errors": []}


## 启用 / 停用一个已安装版本：只改 pending（下次启动生效），同一模组最多保留一个版本。
## 停用不存在的条目按幂等成功处理；启用要求该版本确实已安装且哈希一致。
## 返回 {ok, enabled, order, errors}
func set_mod_enabled(mod_id: String, version: String, sha256: String, enabled: bool) -> Dictionary:
	_errors.clear()
	if not _valid_id(mod_id) or not _valid_version(version) or not _is_sha256(sha256):
		return {"ok": false, "enabled": false, "order": [], "errors": ["模组 ID / 版本 / 哈希格式非法"]}
	var installed_key: String = "%s|%s|%s" % [mod_id, version, sha256]
	var found: bool = false
	for item_value: Variant in scan_installed():
		var item: Dictionary = item_value
		if not bool(item.get("ok", false)):
			continue
		if "%s|%s|%s" % [str(item["id"]), str(item["version"]), str(item["sha256"])] == installed_key:
			found = true
			break
	if enabled and not found:
		return {"ok": false, "enabled": false, "order": [], "errors": ["该版本未安装或内容已变更：%s %s" % [mod_id, version]]}

	var loaded: Dictionary = load_state()
	if bool(loaded.get("corrupted", false)):
		return {"ok": false, "enabled": false, "order": [], "errors": ["状态文件损坏，拒绝修改：%s" % ", ".join(loaded.get("errors", []))]}
	var state: Dictionary = loaded["state"]
	var pending: Dictionary = state["pending"]
	var mods: Array = []
	for mod_value: Variant in pending.get("mods", []):
		var mod: Dictionary = mod_value
		if str(mod.get("id", "")) != mod_id:
			mods.append({"id": str(mod["id"]), "version": str(mod["version"]), "sha256": str(mod["sha256"])})
			continue
		## 同一 id 只留一个版本：启用 = 换成目标版本；停用 = 整条移除。
		if enabled and str(mod.get("version", "")) == version and str(mod.get("sha256", "")) == sha256:
			mods.append({"id": mod_id, "version": version, "sha256": sha256})
	if enabled:
		var already: bool = false
		for mod2_value: Variant in mods:
			if str((mod2_value as Dictionary).get("id", "")) == mod_id:
				already = true
				break
		if not already:
			mods.append({"id": mod_id, "version": version, "sha256": sha256})

	var order: Array = []
	for id_value: Variant in pending.get("order", []):
		var id: String = str(id_value)
		for mod3_value: Variant in mods:
			if str((mod3_value as Dictionary).get("id", "")) == id and not order.has(id):
				order.append(id)
				break
	if enabled and not order.has(mod_id):
		order.append(mod_id)

	var result: Dictionary = set_pending(order, mods)
	if not bool(result.get("ok", false)):
		return {"ok": false, "enabled": false, "order": [], "errors": result.get("errors", [])}
	return {"ok": true, "enabled": enabled, "order": result.get("order", []), "errors": []}


## 卸载一个已安装版本：被 active/pending 引用时拒绝（先停用 + 重启，避免"运行中删自己"）。
## 返回 {ok, removed_dir, errors}
func uninstall(mod_id: String, version: String, sha256: String) -> Dictionary:
	_errors.clear()
	if not _valid_id(mod_id) or not _valid_version(version) or not _is_sha256(sha256):
		return {"ok": false, "removed_dir": "", "errors": ["模组 ID / 版本 / 哈希格式非法"]}
	var loaded: Dictionary = load_state()
	if bool(loaded.get("corrupted", false)):
		return {"ok": false, "removed_dir": "", "errors": ["状态文件损坏，拒绝卸载：%s" % ", ".join(loaded.get("errors", []))]}
	var state: Dictionary = loaded["state"]
	for slot: String in ["active", "pending"]:
		for mod_value: Variant in (state[slot] as Dictionary).get("mods", []):
			var mod: Dictionary = mod_value
			if str(mod.get("id", "")) != mod_id:
				continue
			if str(mod.get("version", "")) == version and str(mod.get("sha256", "")) == sha256:
				return {"ok": false, "removed_dir": "", "errors": [
					"该版本仍被 %s 引用：请先停用并重启游戏，再卸载" % ("当前运行" if slot == "active" else "待生效配置")]}
	var dir: String = _version_dir(mod_id, version, sha256)
	if not DirAccess.dir_exists_absolute(_global(dir)):
		dir = _find_version_dir(mod_id, version)
		if dir.is_empty():
			return {"ok": false, "removed_dir": "", "errors": ["找不到安装目录：%s %s" % [mod_id, version]]}
	if not _remove_tree(dir):
		return {"ok": false, "removed_dir": "", "errors": ["无法删除安装目录：%s" % dir]}
	## 版本目录删完就顺手清掉空的 <id>/，避免列表里留下空壳。
	var parent: String = dir.get_base_dir()
	var parent_dir: DirAccess = DirAccess.open(_global(parent))
	if parent_dir != null and parent_dir.get_files().is_empty() and parent_dir.get_directories().is_empty():
		DirAccess.remove_absolute(_global(parent))
	return {"ok": true, "removed_dir": dir, "errors": []}



## 未被 active/pending 引用的旧版本与残留 staging。dry_run=true 只报告。
## 返回 {ok, removed:[], kept:[], errors}
func collect_garbage(dry_run: bool = true) -> Dictionary:
	_errors.clear()
	var keep: Dictionary = {}
	var loaded: Dictionary = load_state()
	if not bool(loaded.get("corrupted", false)):
		var state: Dictionary = loaded["state"]
		for slot: String in ["active", "pending"]:
			var bucket: Dictionary = state[slot]
			for mod_value: Variant in bucket.get("mods", []):
				var mod: Dictionary = mod_value
				keep["%s/%s-%s" % [str(mod["id"]), str(mod["version"]), str(mod["sha256"])]] = true

	var removed: Array[String] = []
	var kept: Array[String] = []
	for item_value: Variant in scan_installed():
		var item: Dictionary = item_value
		if str(item.get("dir", "")).is_empty():
			continue
		var key: String = "%s/%s-%s" % [str(item["id"]), str(item["version"]), str(item["sha256"])]
		if keep.has(key):
			kept.append(key)
			continue
		if dry_run:
			removed.append(key)
			continue
		if _remove_tree(str(item["dir"])):
			removed.append(key)
		else:
			_errors.append("无法删除目录：%s" % str(item["dir"]))

	# staging 一律可清（运行时绝不从这里解析）。
	for name: String in _list_dirs(staging_root()):
		var path: String = staging_root().path_join(name)
		if dry_run:
			removed.append("staging/" + name)
		elif _remove_tree(path):
			removed.append("staging/" + name)
		else:
			_errors.append("无法删除暂存目录：%s" % path)

	return {"ok": _errors.is_empty(), "removed": removed, "kept": kept, "errors": _errors.duplicate()}


## ── 内部工具 ────────────────────────────────────────────────────────────

func _version_dir(mod_id: String, version: String, sha: String) -> String:
	return installed_root().path_join(mod_id).path_join("%s-%s" % [version, sha])


func _find_version_dir(mod_id: String, version: String) -> String:
	var mod_root: String = installed_root().path_join(mod_id)
	for name: String in _list_dirs(mod_root):
		var parsed: Dictionary = _parse_version_dir(name)
		if str(parsed.get("version", "")) == version:
			return mod_root.path_join(name)
	return ""


func _parse_version_dir(name: String) -> Dictionary:
	var parts: PackedStringArray = name.split("-")
	if parts.size() != 2:
		return {}
	if not _valid_version(parts[0]) or not _is_sha256(parts[1]):
		return {}
	return {"version": parts[0], "sha256": parts[1]}


func _valid_id(id: String) -> bool:
	return not id.is_empty() and id.length() <= 64 and _id_re.search(id) != null


func _valid_version(version: String) -> bool:
	return not version.is_empty() and _version_re.search(version) != null


func _is_sha256(text: String) -> bool:
	if text.length() != 64:
		return false
	for index: int in text.length():
		var code: int = text.unicode_at(index)
		if not ((code >= 48 and code <= 57) or (code >= 97 and code <= 102)):
			return false
	return true


func _list_dirs(path: String) -> Array[String]:
	var out: Array[String] = []
	var dir: DirAccess = DirAccess.open(_global(path))
	if dir == null:
		return out
	dir.list_dir_begin()
	var name: String = dir.get_next()
	while not name.is_empty():
		if dir.current_is_dir() and not name.begins_with("."):
			out.append(name)
		name = dir.get_next()
	dir.list_dir_end()
	out.sort()
	if out.size() > MAX_SCAN_DIRS:
		out.resize(MAX_SCAN_DIRS)
	return out


func _list_files_recursive(path: String) -> Array[String]:
	var out: Array[String] = []
	_collect_files(path, "", out, 0)
	out.sort()
	return out


func _collect_files(base: String, relative: String, out: Array[String], depth: int) -> void:
	if depth > MAX_TREE_DEPTH:
		return
	var current: String = base if relative.is_empty() else base.path_join(relative)
	var dir: DirAccess = DirAccess.open(_global(current))
	if dir == null:
		return
	dir.list_dir_begin()
	var name: String = dir.get_next()
	while not name.is_empty():
		var rel: String = name if relative.is_empty() else relative.path_join(name)
		if dir.current_is_dir():
			if not name.begins_with("."):
				_collect_files(base, rel, out, depth + 1)
		else:
			out.append(rel)
		name = dir.get_next()
	dir.list_dir_end()


func _remove_tree(path: String) -> bool:
	if not _inside_root(path):
		return false
	if not DirAccess.dir_exists_absolute(_global(path)):
		return false
	var entries: Array[String] = _list_dirs(path)
	for name: String in entries:
		_remove_tree(path.path_join(name))
	var dir: DirAccess = DirAccess.open(_global(path))
	if dir == null:
		return false
	dir.list_dir_begin()
	var file_name: String = dir.get_next()
	while not file_name.is_empty():
		if not dir.current_is_dir():
			DirAccess.remove_absolute(_global(path.path_join(file_name)))
		file_name = dir.get_next()
	dir.list_dir_end()
	return DirAccess.remove_absolute(_global(path)) == OK


func _global(path: String) -> String:
	return ProjectSettings.globalize_path(path)


func _inside_root(path: String) -> bool:
	var normalized: String = path.simplify_path()
	var root_normalized: String = _root.simplify_path()
	if normalized == root_normalized:
		return true
	return normalized.begins_with(root_normalized + "/")


func _file_size(path: String) -> int:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return -1
	var size: int = file.get_length()
	file.close()
	return size


func _join_errors(errors: Array, fallback: String) -> String:
	var parts: Array[String] = []
	for item: Variant in errors:
		parts.append(str(item))
	if parts.is_empty():
		return fallback
	return "%s：%s" % [fallback, "; ".join(parts)]
