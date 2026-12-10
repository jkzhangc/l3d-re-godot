extends RefCounted

## 模组启动冻结门面（L1）
## ── 架构定位 ──
## 系统：模组加载 ｜ 层：服务门面（RefCounted，无节点）
## 职责：把「状态文件 → 已安装校验 → 依赖排序 → 逐模组事务加载 → 冻结 → 指纹」
##       串成一次不可回退的启动流程，并对外暴露 READY / FAILED / SAFE_MODE。
## 依赖：mod_store、mod_resolver、mod_registry、mod_fingerprint。
## 约束：
##   - 只在启动期调用一次；初始化后不再接受新模组或 active 变更（要改就重启）。
##   - 内容加载失败只回滚该模组事务并级联禁用必需依赖者，不污染其他模组与基础内容。
##   - 上下文缺字段视为程序错误 → FAILED；玩家数据损坏/版本缺失 → SAFE_MODE 并可原版进局。
##   - 未完成联机门禁前，只要启用任意模组就禁止开房/加入；不提供“以原版加入”。
## 调用方（未来由 autoload 或标题屏持有，本文件不自行注册 autoload）：
##   const MOD_SERVICE = preload("res://script/mod/mod_service.gd")
##   var svc = MOD_SERVICE.new("user://mods")
##   var result = svc.initialize({...})

const MOD_STORE = preload("res://script/mod/mod_store.gd")
const MOD_RESOLVER = preload("res://script/mod/mod_resolver.gd")
const MOD_REGISTRY = preload("res://script/mod/mod_registry.gd")
const MOD_FINGERPRINT = preload("res://script/mod/mod_fingerprint.gd")

enum State { UNINITIALIZED, LOADING, READY, FAILED, SAFE_MODE }

const MAX_LOAD_ROUNDS := 3
const REQUIRED_CONTEXT := [
	"base_game_version", "base_content_version", "map_schema_version",
	"save_schema_version", "tile_catalog",
]

var _store: RefCounted
var _registry: RefCounted
var _resolver: RefCounted
var _state: int = State.UNINITIALIZED
var _order: Array = []
var _disabled: Array = []
var _errors: Array[String] = []
var _warnings: Array[String] = []
var _fingerprint: String = ""
var _registry_hash: String = ""
var _snapshot: Dictionary = {}
## 已装载模组 → {dir, manifest, version}：只给已通过安装核验的条目，供地图/战役解析。
var _entries: Dictionary = {}


func _init(store_root: String = "user://mods") -> void:
	_store = MOD_STORE.new(store_root)
	_registry = MOD_REGISTRY.new()
	_resolver = MOD_RESOLVER.new()


func store() -> RefCounted:
	return _store


func registry() -> RefCounted:
	return _registry


func state() -> int:
	return _state


func state_name() -> String:
	match _state:
		State.UNINITIALIZED:
			return "UNINITIALIZED"
		State.LOADING:
			return "LOADING"
		State.READY:
			return "READY"
		State.FAILED:
			return "FAILED"
		State.SAFE_MODE:
			return "SAFE_MODE"
		_:
			return "UNKNOWN"


func is_ready() -> bool:
	return _state == State.READY


func fingerprint() -> String:
	return _fingerprint


func short_fingerprint() -> String:
	return MOD_FINGERPRINT.short(_fingerprint)


func order() -> Array:
	return _order.duplicate()


## 单个已启用模组的安装信息；未启用/不存在返回空字典。
func entry(mod_id: String) -> Dictionary:
	if not _entries.has(mod_id):
		return {}
	return (_entries[mod_id] as Dictionary).duplicate(true)


func entry_dir(mod_id: String) -> String:
	if not _entries.has(mod_id):
		return ""
	return str((_entries[mod_id] as Dictionary).get("dir", ""))


## 冻结注册表里是否登记了某类内容（读档门禁验证 `mod://` 引用用）。
## 只查已启用模组的内容；服务未就绪时返回 false，不猜目录。
func has_content(kind: String, id: String) -> bool:
	if _state != State.READY:
		return false
	return _registry.has(kind, id)


func disabled() -> Array:
	return _disabled.duplicate(true)


func errors() -> Array[String]:
	return _errors.duplicate()


func warnings() -> Array[String]:
	return _warnings.duplicate()


## 只要启用了任何模组就算 gameplay_modded；不采信作者 cosmetic_only 自报。
func is_gameplay_modded() -> bool:
	return not _order.is_empty()


## 联机门禁尚未实现并验收：有模组就禁止开房与加入（含直连/晚加入）。
func can_start_multiplayer() -> bool:
	return not is_gameplay_modded()


func multiplayer_gate_reason() -> String:
	if is_gameplay_modded():
		return "模组联网尚未支持：当前启用 %d 个模组，请先禁用后再联机" % _order.size()
	return ""


func snapshot() -> Dictionary:
	if not _snapshot.is_empty():
		return _snapshot.duplicate(true)
	return {
		"state": state_name(),
		"order": _order.duplicate(),
		"disabled": _disabled.duplicate(true),
		"errors": _errors.duplicate(),
		"warnings": _warnings.duplicate(),
		"fingerprint": _fingerprint,
		"short_fingerprint": short_fingerprint(),
		"registry_hash": _registry_hash,
		"gameplay_modded": is_gameplay_modded(),
		"multiplayer_allowed": can_start_multiplayer(),
	}


## 启动期一次性冻结。
## context 必需：base_game_version / base_content_version / map_schema_version /
##   save_schema_version / tile_catalog{catalog_id,catalog_version,catalog_hash}
## context 可选：mod_api_version("1")、manifest_schema_version("1")、
##   local_overrides_hash(空覆盖规范哈希)、content_loader(Callable(entry, registry) -> {ok, errors})
func initialize(context: Dictionary) -> Dictionary:
	if _state != State.UNINITIALIZED:
		return snapshot()

	_state = State.LOADING
	var missing: Array[String] = []
	for key: String in REQUIRED_CONTEXT:
		if not context.has(key):
			missing.append(key)
	if not missing.is_empty():
		return _fail("启动上下文缺字段：%s" % ", ".join(missing))
	if not (context.get("tile_catalog") is Dictionary):
		return _fail("启动上下文 tile_catalog 必须是对象")

	var loaded: Dictionary = _store.load_state()
	if bool(loaded.get("corrupted", false)):
		return _safe_mode("模组状态文件损坏：%s" % _join(loaded.get("errors", [])))

	var pending: Dictionary = _store.resolve_pending_entries()
	if not bool(pending.get("ok", false)):
		return _safe_mode("已启用的模组不可用：%s" % _join(pending.get("errors", [])))

	var working: Array = pending.get("entries", [])
	_entries.clear()
	for entry_value: Variant in working:
		var entry: Dictionary = entry_value
		_entries[str(entry.get("id", ""))] = {
			"dir": str(entry.get("dir", "")),
			"version": str(entry.get("version", "")),
			"sha256": str(entry.get("sha256", "")),
			"manifest": (entry.get("manifest", {}) as Dictionary).duplicate(true),
		}
	if working.is_empty():
		if not _registry.freeze():
			return _fail("空注册表冻结失败：%s" % _join(_registry.errors()))
		_registry_hash = str(_registry.registry_hash())
		var empty_fp: Dictionary = _compute_fingerprint(context, [])
		if not bool(empty_fp.get("ok", false)):
			return _fail("指纹计算失败：%s" % _join(empty_fp.get("errors", [])))
		_fingerprint = str(empty_fp["fingerprint"])
		return _finish_ready()

	var options: Dictionary = {
		"user_order": [],
		"base_game_version": str(context["base_game_version"]),
	}
	var pending_state: Dictionary = (loaded["state"] as Dictionary)["pending"]
	options["user_order"] = pending_state.get("order", [])

	var extra_disabled: Dictionary = {}
	var loaded_ids: Dictionary = {}
	var resolved: Dictionary = {}
	var loader: Variant = context.get("content_loader", null)

	for round_index: int in MAX_LOAD_ROUNDS:
		var filtered: Array = []
		for entry_value: Variant in working:
			var entry: Dictionary = entry_value
			if not extra_disabled.has(str(entry["id"])):
				filtered.append(entry)
		resolved = _resolver.resolve(filtered, options)
		var progressed: bool = false
		for id_value: Variant in resolved.get("enabled", []):
			var id: String = str(id_value)
			if loaded_ids.has(id):
				continue
			var entry2: Dictionary = _entry_by_id(working, id)
			if entry2.is_empty():
				extra_disabled[id] = "内部错误：找不到已解析条目"
				progressed = true
				continue
			var load_result: Dictionary = _load_mod(entry2, loader)
			if bool(load_result.get("ok", false)):
				loaded_ids[id] = true
			else:
				extra_disabled[id] = str(load_result.get("reason", "内容加载失败"))
				progressed = true
		if not progressed:
			break

	if not _registry.freeze():
		return _fail("注册表冻结失败：%s" % _join(_registry.errors()))

	_registry_hash = str(_registry.registry_hash())
	_order = []
	for id2_value: Variant in resolved.get("enabled", []):
		var id2: String = str(id2_value)
		if loaded_ids.has(id2):
			_order.append(id2)

	_disabled = (resolved.get("disabled", []) as Array).duplicate(true)
	for id3: Variant in extra_disabled.keys():
		_disabled.append({
			"id": str(id3),
			"kind": "content_load_failed",
			"reason": str(extra_disabled[id3]),
		})
	_warnings = (resolved.get("warnings", []) as Array).duplicate()
	for item: Variant in _disabled:
		_warnings.append("模组已禁用：%s（%s）" % [str((item as Dictionary)["id"]), str((item as Dictionary)["reason"])])

	var fingerprint_result: Dictionary = _compute_fingerprint(context, working)
	if not bool(fingerprint_result.get("ok", false)):
		return _fail("指纹计算失败：%s" % _join(fingerprint_result.get("errors", [])))
	_fingerprint = str(fingerprint_result["fingerprint"])
	return _finish_ready()


func _load_mod(entry: Dictionary, loader: Variant) -> Dictionary:
	var mod_id: String = str(entry.get("id", ""))
	if not bool(_registry.begin_mod(mod_id)):
		return {"ok": false, "reason": "无法开启注册事务：%s" % _join(_registry.errors())}
	if loader is Callable and (loader as Callable).is_valid():
		var outcome: Variant = (loader as Callable).call(entry, _registry)
		if not (outcome is Dictionary) or not bool((outcome as Dictionary).get("ok", false)):
			var reason: String = "内容加载失败"
			if outcome is Dictionary:
				reason = _join((outcome as Dictionary).get("errors", []))
			_registry.abort_mod(reason)
			return {"ok": false, "reason": reason}
	if not bool(_registry.commit_mod()):
		_registry.abort_mod("事务提交失败")
		return {"ok": false, "reason": "注册事务提交失败"}
	return {"ok": true, "reason": ""}


func _compute_fingerprint(context: Dictionary, entries: Array) -> Dictionary:
	var by_id: Dictionary = {}
	for entry_value: Variant in entries:
		var entry: Dictionary = entry_value
		by_id[str(entry.get("id", ""))] = entry
	var rows: Array = []
	for id: String in _order:
		var entry2: Dictionary = by_id.get(id, {})
		var manifest: Dictionary = entry2.get("manifest", {})
		var files_hash: String = str(entry2.get("manifest_hash", ""))
		var file_hash: String = MOD_FINGERPRINT.runtime_files_hash(
			entry2.get("files", {}),
			files_hash,
		)
		rows.append({
			"id": id,
			"version": str(entry2.get("version", "")),
			"runtime_files_hash": file_hash,
		})
	return MOD_FINGERPRINT.compute({
		"base_content_version": str(context["base_content_version"]),
		"mod_api_version": str(context.get("mod_api_version", "1")),
		"manifest_schema_version": str(context.get("manifest_schema_version", "1")),
		"map_schema_version": str(context["map_schema_version"]),
		"save_schema_version": str(context["save_schema_version"]),
		"tile_catalog": context["tile_catalog"],
		"local_overrides_hash": str(context.get("local_overrides_hash", MOD_FINGERPRINT.empty_overrides_hash())),
		"effective_registry_hash": _registry_hash,
		"effective_mods_in_final_load_order": rows,
	})


func _entry_by_id(entries: Array, id: String) -> Dictionary:
	for entry_value: Variant in entries:
		var entry: Dictionary = entry_value
		if str(entry.get("id", "")) == id:
			return entry
	return {}


func _finish_ready() -> Dictionary:
	_state = State.READY
	_snapshot = {}
	return snapshot()


func _safe_mode(reason: String) -> Dictionary:
	_registry.enter_safe_mode(reason)
	_order.clear()
	_entries.clear()
	_disabled.clear()
	_errors.append(reason)
	_state = State.SAFE_MODE
	_snapshot = {}
	return snapshot()


func _fail(reason: String) -> Dictionary:
	_registry.fail(reason)
	_state = State.FAILED
	_order.clear()
	_entries.clear()
	_disabled.clear()
	_errors.append(reason)
	_snapshot = {}
	return snapshot()


func _join(items: Variant) -> String:
	if not (items is Array):
		return str(items)
	var parts: Array[String] = []
	for item: Variant in items:
		parts.append(str(item))
	return "; ".join(parts)
