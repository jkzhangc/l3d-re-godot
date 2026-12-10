extends RefCounted

## 模组服务引导（单实例 + 三处注入）
## ── 架构定位 ──
## 系统：模组 ｜ 层：引导（RefCounted，纯静态，无节点）
## 职责：正常启动时创建**唯一** ModService，并把**同一个**实例注入
##       `MOD_SAVE_POLICY`、`MAP_ROUTER`、`CAMPAIGN_CATALOG`；
##       同时为联机入口 / 进局提供统一门禁判定。
## 依赖：mod_service、mod_content_loader、mod_save_policy、map_router、
##       campaign_catalog、map/tile_catalog、map/map_doc。
## 约束：
##   - **不加 autoload**：项目既有约定（见 `global.gd` 报错捕获段注释）是 `project.godot`
##     不随便动（编辑器会回写、不能写注释）。改由 `Global._ready()` 惰性引导，
##     语义等同一个只初始化一次的启动节点。
##   - 三处必须拿到同一个实例：attach 顺序固定，任何一处失败都不留下"半注入"。
##   - 未引导 / 引导跳过 = 原版：`is_modded()` 为假，联机与进局一律放行。
##   - 无头工具（`--script`）默认不引导：测试必须显式注入，避免被本机 `user://mods` 污染。
##   - 引导失败不打断启动：FAILED 只拦"进局 / 联机"，SAFE_MODE 按原版放行。
## 调用方：
##   const MOD_BOOTSTRAP = preload("res://script/mod/mod_bootstrap.gd")
##   MOD_BOOTSTRAP.ensure()                       # Global._ready 一次
##   var gate: Dictionary = MOD_BOOTSTRAP.net_gate("host")

const MOD_SERVICE = preload("res://script/mod/mod_service.gd")
const MOD_CONTENT_LOADER = preload("res://script/mod/mod_content_loader.gd")
const MOD_SAVE_POLICY = preload("res://script/mod/mod_save_policy.gd")
const MAP_ROUTER = preload("res://script/map/map_router.gd")
const CAMPAIGN_CATALOG = preload("res://script/campaign_catalog.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")

const DEFAULT_ROOT := "user://mods"
## 模组握手 API 版本：握手字段语义变化时 +1（与 PROTOCOL_VERSION 分开走）。
const MOD_API_VERSION := "1"
## 基础内容版本只用于指纹基线；改动内容目录时手动 +1，别跟游戏版本混用。
const BASE_CONTENT_VERSION := "1"
## 必须与 `SaveManager.SAVE_VERSION` 一致（`tools/mod_net_gate_check.gd` 有漂移断言）。
## 这里不 preload save_manager 是有意为之：它经 achievements 间接引用 Global，
## 引导层要保持纯静态可测。
const SAVE_SCHEMA_VERSION := "3"

static var _service: RefCounted = null
static var _booted: bool = false
static var _skip_reason: String = ""
static var _snapshot: Dictionary = {}


## 正常启动入口：只创建一次服务。返回服务实例；跳过/失败返回 null（= 原版）。
## context_override / catalog_path 只给门禁工具用；正常启动一律用默认参数。
static func ensure(root: String = DEFAULT_ROOT, context_override: Dictionary = {},
		catalog_path: String = TILE_CATALOG.DEFAULT_PATH) -> RefCounted:
	if _service != null:
		return _service
	if not _skip_reason.is_empty():
		return null
	_booted = true
	var context: Dictionary = default_context(catalog_path)
	for key: Variant in context_override.keys():
		context[str(key)] = context_override[key]
	if not context.has("tile_catalog"):
		## 图块目录不可用 = 无法冻结注册表；按原版运行而不是把玩家卡在 FAILED。
		_skip_reason = "图块目录不可用：%s" % TILE_CATALOG.last_error()
		push_warning("[Mod] 跳过模组引导（按原版运行）：%s" % _skip_reason)
		return null
	var loader: RefCounted = MOD_CONTENT_LOADER.new()
	context["content_loader"] = loader.load_mod
	var svc: RefCounted = MOD_SERVICE.new(root)
	_snapshot = svc.initialize(context)
	_service = svc
	_attach(svc)
	print("[Mod] 引导完成 state=%s order=%d fingerprint=%s" % [
		svc.state_name(), (svc.order() as Array).size(), svc.short_fingerprint(),
	])
	if not (svc.errors() as Array).is_empty():
		for message: Variant in svc.errors():
			push_warning("[Mod] %s" % str(message))
	return svc


## 正常启动默认上下文。图块目录读不到时缺 `tile_catalog` 键 → ensure() 跳过引导。
static func default_context(catalog_path: String = TILE_CATALOG.DEFAULT_PATH) -> Dictionary:
	var catalog: Dictionary = TILE_CATALOG.load_catalog(catalog_path)
	var context: Dictionary = {
		"base_game_version": str(ProjectSettings.get_setting("application/config/version", "0")),
		"base_content_version": BASE_CONTENT_VERSION,
		"map_schema_version": str(MAP_DOC.FORMAT_VERSION),
		"save_schema_version": SAVE_SCHEMA_VERSION,
	}
	if not catalog.is_empty():
		context["tile_catalog"] = {
			"catalog_id": str(catalog.get("catalog_id", "")),
			"catalog_version": str(catalog.get("catalog_version", "")),
			"catalog_hash": str(catalog.get("catalog_hash", "")),
		}
	return context


## `--script` 工具模式不自动引导；`--mod-no-bootstrap` 供回归手动关闭。
static func should_bootstrap() -> bool:
	if "--script" in OS.get_cmdline_args():
		return false
	if "--mod-no-bootstrap" in OS.get_cmdline_user_args():
		return false
	return true


static func service() -> RefCounted:
	return _service


static func booted() -> bool:
	return _service != null


static func skip_reason() -> String:
	return _skip_reason


static func snapshot() -> Dictionary:
	if _service != null:
		if _snapshot.is_empty():
			return {}
		return _snapshot.duplicate(true)
	return {
		"state": "UNINITIALIZED" if _skip_reason.is_empty() else "SKIPPED",
		"reason": _skip_reason,
		"gameplay_modded": false,
		"multiplayer_allowed": true,
		"can_enter_game": true,
	}


## 联机门禁。action 只用于日志/文案（"host" / "join" / "multiplayer"）。
## 返回 {ok, reason, action}；未引导时恒为放行。
static func net_gate(action: String = "multiplayer") -> Dictionary:
	return evaluate_gate(_service, action)


## 握手载荷（双方必须回传同一组字段）。未引导 = 原版空载荷。
static func handshake_payload(service: RefCounted = null) -> Dictionary:
	var svc: RefCounted = service if service != null else _service
	if svc == null:
		return {
			"mod_api_version": MOD_API_VERSION,
			"gameplay_modded": false,
			"mod_fingerprint": "",
			"mod_order": [],
		}
	var order_value: Variant = svc.call("order") if svc.has_method("order") else []
	return {
		"mod_api_version": MOD_API_VERSION,
		"gameplay_modded": bool(svc.call("is_gameplay_modded")) if svc.has_method("is_gameplay_modded") else false,
		"mod_fingerprint": str(svc.call("fingerprint")) if svc.has_method("fingerprint") else "",
		"mod_order": (order_value as Array).duplicate() if order_value is Array else [],
	}


## 握手比对：仅比较完整指纹 + 有效顺序 + gameplay 标记 + API 版本，不做"部分兼容"。
## 返回 {ok, reason, mismatches:[{field, local, remote}]}；remote 缺字段也算不一致。
static func compare_handshake(local_service: RefCounted, remote: Dictionary) -> Dictionary:
	var local: Dictionary = handshake_payload(local_service)
	var mismatches: Array = []
	for field: String in ["mod_api_version", "gameplay_modded", "mod_fingerprint", "mod_order"]:
		if not remote.has(field):
			mismatches.append({"field": field, "local": local.get(field), "remote": "<missing>"})
			continue
		var local_value: Variant = local.get(field)
		var remote_value: Variant = remote.get(field)
		if field == "mod_order":
			if not (remote_value is Array):
				mismatches.append({"field": field, "local": local_value, "remote": remote_value})
				continue
			var local_order: Array = local_value
			var remote_order: Array = remote_value
			if local_order.size() != remote_order.size():
				mismatches.append({"field": field, "local": local_order, "remote": remote_order})
				continue
			for i: int in local_order.size():
				if str(local_order[i]) != str(remote_order[i]):
					mismatches.append({"field": field, "local": local_order, "remote": remote_order})
					break
			continue
		if str(local_value) != str(remote_value):
			mismatches.append({"field": field, "local": local_value, "remote": remote_value})
	if mismatches.is_empty():
		return {"ok": true, "reason": "", "mismatches": []}
	var fields: Array[String] = []
	for item: Variant in mismatches:
		fields.append(str((item as Dictionary).get("field", "?")))
	return {
		"ok": false,
		"reason": "模组配置不一致：%s（双方必须是同一批模组与同一顺序）" % ", ".join(fields),
		"mismatches": mismatches,
	}


## 进局门禁：FAILED（上下文缺失等程序错误）拒绝开局，其余放行。
static func enter_game_gate() -> Dictionary:
	return evaluate_gate(_service, "enter_game")


## 纯判定，便于门禁用假服务验收。
## 规则：无服务放行；FAILED 一律拦；启用任意模组时拦联机（进局不受影响）。
static func evaluate_gate(service: RefCounted, action: String) -> Dictionary:
	if service == null:
		return {"ok": true, "reason": "", "action": action}
	var state_name: String = ""
	if service.has_method("state_name"):
		state_name = str(service.call("state_name"))
	if state_name == "FAILED":
		return {"ok": false, "reason": "模组启动失败，需要重启后再进游戏", "action": action}
	var modded: bool = false
	if service.has_method("is_gameplay_modded"):
		modded = bool(service.call("is_gameplay_modded"))
	if not modded:
		return {"ok": true, "reason": "", "action": action}
	if action == "enter_game":
		return {"ok": true, "reason": "", "action": action}
	var reason: String = ""
	if service.has_method("multiplayer_gate_reason"):
		reason = str(service.call("multiplayer_gate_reason"))
	if reason.is_empty():
		reason = "启用模组时暂不支持联机"
	return {"ok": false, "reason": reason, "action": action}


## 测试/门禁专用：注入外部服务并完成与 ensure() 相同的三处接线。
static func set_service_for_tests(service: RefCounted) -> void:
	_service = service
	_booted = true
	_skip_reason = ""
	_snapshot = {}
	_attach(service)


## 测试/门禁专用：回到"未引导"状态，并把三处消费者解绑。
static func reset_for_tests() -> void:
	_service = null
	_booted = false
	_skip_reason = ""
	_snapshot = {}
	_attach(null)


## 三处接线必须同进同退：同一实例一次性注入，禁止分步（分步会出现"门禁放行、
## 地图/战役解析失败"的错位）。
static func _attach(service: RefCounted) -> void:
	MOD_SAVE_POLICY.attach_service(service)
	MAP_ROUTER.attach_service(service)
	CAMPAIGN_CATALOG.attach_service(service)
