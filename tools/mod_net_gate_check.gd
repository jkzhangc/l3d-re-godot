extends SceneTree

## M1 第四片验收：模组引导单实例注入 + 联机/进局门禁 + 入口硬拦
## 只创建/删除 user:// 下的临时目录；不触碰玩家存档、模组目录与工程资源。
## 运行：Godot --headless --path <项目> --script res://tools/mod_net_gate_check.gd
##
## 覆盖：工具模式不自动引导、未引导=原版放行、假服务门禁正反例（联机/进局/FAILED/SAFE_MODE）、
##      三处消费者拿到同一实例、引导跳过（无图块目录）、单实例幂等、解绑回原版、
##      NetworkManager 两个入口在 leave() 之前硬拦、大厅错误文案改走门禁原因、
##      SAVE_SCHEMA_VERSION 与 SaveManager 不漂移、project.godot 未新增 autoload。

const MOD_BOOTSTRAP = preload("res://script/mod/mod_bootstrap.gd")
const MOD_SAVE_POLICY = preload("res://script/mod/mod_save_policy.gd")
const MAP_ROUTER = preload("res://script/map/map_router.gd")
const CAMPAIGN_CATALOG = preload("res://script/campaign_catalog.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")

const NET_MANAGER_SRC := "res://script/network_manager.gd"
const LOBBY_SRC := "res://script/network_lobby.gd"
const PROJECT_SRC := "res://project.godot"

var _checks: int = 0
var _fails: int = 0
var _root: String = ""
var _sm: Script = null


## 假模组服务：只实现门禁与三处消费者读取的只读接口。
class FakeService extends RefCounted:
	var order_ids: Array = []
	var state: String = "READY"
	var fingerprint_value: String = "f".repeat(64)

	func is_gameplay_modded() -> bool:
		return not order_ids.is_empty()

	func order() -> Array:
		return order_ids.duplicate()

	func entry(mod_id: String) -> Dictionary:
		return {"version": "1.0.0", "sha256": "a".repeat(64)} if order_ids.has(mod_id) else {}

	func fingerprint() -> String:
		return fingerprint_value

	func has_content(kind: String, id: String) -> bool:
		return kind == "map" and id.ends_with(":street")

	func state_name() -> String:
		return state

	func multiplayer_gate_reason() -> String:
		if order_ids.is_empty():
			return ""
		return "模组联网尚未支持：当前启用 %d 个模组，请先禁用后再联机" % order_ids.size()


## 极简服务：没有 state_name / multiplayer_gate_reason，验证兜底文案。
class MinimalService extends RefCounted:
	func is_gameplay_modded() -> bool:
		return true


func _init() -> void:
	_run.call_deferred()


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
	print("[%s] %s" % ["PASS" if ok else "FAIL", label])


func _run() -> void:
	await process_frame
	_sm = load("res://script/save_manager.gd") as Script
	_check(_sm != null, "工具：存档脚本可加载")
	_root = "user://mod_gate_test_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(_root)

	_check_unbooted()
	_check_fake_gates()
	_check_handshake()
	_check_wiring()
	_check_bootstrap_instance()
	_check_skip()
	_check_sources()
	_check_versions()

	MOD_BOOTSTRAP.reset_for_tests()
	_rmrf(_root)
	_finish()


# ═══════════════════════════════════════
# 未引导 = 原版
# ═══════════════════════════════════════

func _check_unbooted() -> void:
	MOD_BOOTSTRAP.reset_for_tests()
	_check(not MOD_BOOTSTRAP.should_bootstrap(), "引导：--script 工具模式不自动引导")
	_check(not MOD_BOOTSTRAP.booted(), "引导：测试开始时未引导")
	var snap: Dictionary = MOD_BOOTSTRAP.snapshot()
	_check(str(snap.get("state", "")) == "UNINITIALIZED", "引导：未引导快照状态")
	_check(bool(snap.get("multiplayer_allowed", false)), "引导：未引导允许联机")
	_check(bool(snap.get("can_enter_game", false)), "引导：未引导允许进局")
	_check(bool(MOD_BOOTSTRAP.net_gate("host").get("ok", false)), "门禁：未引导开房放行")
	_check(bool(MOD_BOOTSTRAP.net_gate("join").get("ok", false)), "门禁：未引导加入放行")
	_check(bool(MOD_BOOTSTRAP.enter_game_gate().get("ok", false)), "门禁：未引导进局放行")
	_check(not MOD_SAVE_POLICY.is_modded(), "接线：未引导存档策略按原版")
	_check(not MAP_ROUTER.has_service(), "接线：未引导地图路由未接服务")
	_check(not CAMPAIGN_CATALOG.has_service(), "接线：未引导战役目录未接服务")


# ═══════════════════════════════════════
# 假服务门禁规则
# ═══════════════════════════════════════

func _check_fake_gates() -> void:
	var empty := FakeService.new()
	_check(bool(MOD_BOOTSTRAP.evaluate_gate(empty, "host").get("ok", false)), "门禁：READY 无模组开房放行")
	_check(bool(MOD_BOOTSTRAP.evaluate_gate(empty, "join").get("ok", false)), "门禁：READY 无模组加入放行")
	_check(bool(MOD_BOOTSTRAP.evaluate_gate(empty, "enter_game").get("ok", false)), "门禁：READY 无模组进局放行")

	var modded := FakeService.new()
	modded.order_ids = ["a.one", "b.two", "c.three"]
	var host_gate: Dictionary = MOD_BOOTSTRAP.evaluate_gate(modded, "host")
	_check(not bool(host_gate.get("ok", true)), "门禁：启用模组时开房被拒")
	_check(str(host_gate.get("reason", "")).contains("3"), "门禁：拒绝原因带启用数量")
	_check(not bool(MOD_BOOTSTRAP.evaluate_gate(modded, "join").get("ok", true)), "门禁：启用模组时加入被拒")
	_check(bool(MOD_BOOTSTRAP.evaluate_gate(modded, "enter_game").get("ok", false)), "门禁：启用模组仍可单人进局")

	var failed := FakeService.new()
	failed.state = "FAILED"
	var failed_gate: Dictionary = MOD_BOOTSTRAP.evaluate_gate(failed, "host")
	_check(not bool(failed_gate.get("ok", true)), "门禁：FAILED 拒绝联机")
	_check(str(failed_gate.get("reason", "")).contains("重启"), "门禁：FAILED 提示重启")
	_check(not bool(MOD_BOOTSTRAP.evaluate_gate(failed, "enter_game").get("ok", true)), "门禁：FAILED 拒绝进局")

	var safe := FakeService.new()
	safe.state = "SAFE_MODE"
	_check(bool(MOD_BOOTSTRAP.evaluate_gate(safe, "host").get("ok", false)), "门禁：SAFE_MODE 按原版放行联机")
	_check(bool(MOD_BOOTSTRAP.evaluate_gate(safe, "enter_game").get("ok", false)), "门禁：SAFE_MODE 允许进局")

	var minimal := MinimalService.new()
	var minimal_gate: Dictionary = MOD_BOOTSTRAP.evaluate_gate(minimal, "join")
	_check(not bool(minimal_gate.get("ok", true)), "门禁：缺 reason 接口时仍拒绝")
	_check(str(minimal_gate.get("reason", "")) == "启用模组时暂不支持联机", "门禁：缺 reason 接口时给兜底文案")


# ═══════════════════════════════════════
# 握手载荷与比对（协议级第二道门禁）
# ═══════════════════════════════════════

func _check_handshake() -> void:
	var base_payload: Dictionary = MOD_BOOTSTRAP.handshake_payload(null)
	_check(str(base_payload.get("mod_api_version", "")) == MOD_BOOTSTRAP.MOD_API_VERSION, "握手：未引导载荷带 API 版本")
	_check(not bool(base_payload.get("gameplay_modded", true)), "握手：未引导载荷不标记模组")
	_check(str(base_payload.get("mod_fingerprint", "x")).is_empty(), "握手：未引导载荷指纹为空")
	_check((base_payload.get("mod_order", [1]) as Array).is_empty(), "握手：未引导载荷顺序为空")

	var modded := FakeService.new()
	modded.order_ids = ["a.one", "b.two"]
	var mod_payload: Dictionary = MOD_BOOTSTRAP.handshake_payload(modded)
	_check(bool(mod_payload.get("gameplay_modded", false)), "握手：模组载荷标记 gameplay_modded")
	_check(str(mod_payload.get("mod_fingerprint", "")) == str(modded.fingerprint_value), "握手：载荷带完整指纹")
	_check((mod_payload.get("mod_order", []) as Array).size() == 2, "握手：载荷带有效顺序")

	_check(bool(MOD_BOOTSTRAP.compare_handshake(modded, mod_payload).get("ok", false)), "握手：同配置比对通过")

	var other := FakeService.new()
	other.order_ids = ["a.one", "b.two"]
	other.fingerprint_value = "e".repeat(64)
	var fp_gate: Dictionary = MOD_BOOTSTRAP.compare_handshake(modded, MOD_BOOTSTRAP.handshake_payload(other))
	_check(not bool(fp_gate.get("ok", true)), "握手：指纹不同被拒绝")
	_check(_has_field(fp_gate, "mod_fingerprint"), "握手：差异字段含指纹")

	var reordered := FakeService.new()
	reordered.order_ids = ["b.two", "a.one"]
	var order_gate: Dictionary = MOD_BOOTSTRAP.compare_handshake(modded, MOD_BOOTSTRAP.handshake_payload(reordered))
	_check(not bool(order_gate.get("ok", true)), "握手：顺序不同被拒绝")
	_check(_has_field(order_gate, "mod_order"), "握手：差异字段含顺序")

	var missing: Dictionary = base_payload.duplicate(true)
	missing.erase("mod_fingerprint")
	var missing_gate: Dictionary = MOD_BOOTSTRAP.compare_handshake(null, missing)
	_check(not bool(missing_gate.get("ok", true)), "握手：缺字段被拒绝")
	_check(_has_field(missing_gate, "mod_fingerprint"), "握手：缺字段记为差异")

	var empty_remote: Dictionary = MOD_BOOTSTRAP.compare_handshake(null, {})
	_check(not bool(empty_remote.get("ok", true)), "握手：空载荷被拒绝")
	_check((empty_remote.get("mismatches", []) as Array).size() >= 4, "握手：空载荷逐字段列出差异")

	var extra: Dictionary = base_payload.duplicate(true)
	extra["unknown_author_field"] = "ignored"
	_check(bool(MOD_BOOTSTRAP.compare_handshake(null, extra).get("ok", false)), "握手：未知附加字段不参与比对")

	var mode_mismatch: Dictionary = base_payload.duplicate(true)
	mode_mismatch["gameplay_modded"] = true
	_check(not bool(MOD_BOOTSTRAP.compare_handshake(null, mode_mismatch).get("ok", true)), "握手：原版与模组端不能互通")

	var api_mismatch: Dictionary = base_payload.duplicate(true)
	api_mismatch["mod_api_version"] = "999"
	_check(not bool(MOD_BOOTSTRAP.compare_handshake(null, api_mismatch).get("ok", true)), "握手：API 版本不同被拒绝")

	var reason_text: String = str(fp_gate.get("reason", ""))
	_check(reason_text.contains("模组配置不一致"), "握手：拒绝文案说明原因")


# ═══════════════════════════════════════
# 三处消费者拿到同一实例
# ═══════════════════════════════════════

func _check_wiring() -> void:
	var modded := FakeService.new()
	modded.order_ids = ["a.one", "b.two"]
	MOD_BOOTSTRAP.set_service_for_tests(modded)

	_check(MOD_BOOTSTRAP.service() == modded, "接线：引导持有注入的同一实例")
	_check(MOD_SAVE_POLICY.is_modded(), "接线：存档策略看到模组档案")
	_check(MOD_SAVE_POLICY.profile_name() == "modded", "接线：档案名为 modded")
	_check(MOD_SAVE_POLICY.slot_path(3) == MOD_SAVE_POLICY.MODDED_DIR + "slot_03.json", "接线：模组槽位落在 modded 目录")
	_check(MOD_SAVE_POLICY.bak_path(3).ends_with("slot_03.json.bak"), "接线：备份路径跟随槽位")
	_check(MOD_SAVE_POLICY.fingerprint() == str(modded.fingerprint_value), "接线：指纹取自同一实例")
	_check(MOD_SAVE_POLICY.has_map("a.one", "street"), "接线：内容查询走同一实例")
	_check(not MOD_SAVE_POLICY.has_campaign("nope"), "接线：非地图类型不被误判")
	_check(not MOD_SAVE_POLICY.has_map("", "street"), "接线：空模组 id 直接拒绝")

	var state: Dictionary = MOD_SAVE_POLICY.mod_state()
	_check(bool(state.get("gameplay_modded", false)), "接线：mod_state 标记 gameplay_modded")
	_check(int(state.get("schema_version", 0)) == MOD_SAVE_POLICY.MOD_STATE_SCHEMA, "接线：mod_state schema 一致")
	_check((state.get("mods", []) as Array).size() == 2, "接线：mod_state 写入启用清单")
	_check(str(state.get("fingerprint", "")) == str(modded.fingerprint_value), "接线：mod_state 写入指纹")

	_check(MAP_ROUTER.has_service(), "接线：地图路由已接服务")
	_check(CAMPAIGN_CATALOG.has_service(), "接线：战役目录已接服务")
	_check(not bool(MOD_BOOTSTRAP.net_gate("host").get("ok", true)), "接线：接入模组后开房被拒")

	MOD_BOOTSTRAP.reset_for_tests()
	_check(not MOD_BOOTSTRAP.booted(), "接线：解绑后回到未引导")
	_check(not MOD_SAVE_POLICY.is_modded(), "接线：解绑后存档策略回原版")
	_check(MOD_SAVE_POLICY.slot_path(3) == MOD_SAVE_POLICY.BASE_DIR + "slot_03.json", "接线：解绑后槽位回原版目录")
	_check(not MAP_ROUTER.has_service(), "接线：解绑后地图路由清空")
	_check(not CAMPAIGN_CATALOG.has_service(), "接线：解绑后战役目录清空")


# ═══════════════════════════════════════
# 真实引导：单实例 / 幂等 / 默认上下文
# ═══════════════════════════════════════

func _check_bootstrap_instance() -> void:
	MOD_BOOTSTRAP.reset_for_tests()
	var first = MOD_BOOTSTRAP.ensure(_root)
	_check(first != null, "引导：临时根目录可完成引导")
	if first == null:
		return
	_check(MOD_BOOTSTRAP.booted(), "引导：完成后标记已引导")
	_check(MOD_BOOTSTRAP.service() == first, "引导：service() 返回同实例")
	_check(str(first.state_name()) == "READY", "引导：空目录进入 READY")
	_check(not bool(first.is_gameplay_modded()), "引导：空目录不计 gameplay_modded")
	_check(not MOD_SAVE_POLICY.is_modded(), "引导：空目录按原版档案")
	_check(MAP_ROUTER.has_service() and CAMPAIGN_CATALOG.has_service(), "引导：三处同时接线")
	_check(bool(MOD_BOOTSTRAP.net_gate("join").get("ok", false)), "引导：空目录联机放行")

	var second = MOD_BOOTSTRAP.ensure(_root)
	_check(second == first, "引导：重复 ensure 返回同一实例（不二次初始化）")
	_check(str(MOD_BOOTSTRAP.snapshot().get("state", "")) == "READY", "引导：快照可读")

	var ctx: Dictionary = MOD_BOOTSTRAP.default_context()
	_check(ctx.has("base_game_version") and not str(ctx.get("base_game_version", "")).is_empty(), "上下文：游戏版本非空")
	_check(str(ctx.get("map_schema_version", "")) == str(MAP_DOC.FORMAT_VERSION), "上下文：地图 schema 版本来自 map_doc")
	_check(str(ctx.get("save_schema_version", "")) == str(MOD_BOOTSTRAP.SAVE_SCHEMA_VERSION), "上下文：存档 schema 版本来自常量")
	_check(str(ctx.get("base_content_version", "")) == str(MOD_BOOTSTRAP.BASE_CONTENT_VERSION), "上下文：内容版本来自常量")
	var catalog: Variant = ctx.get("tile_catalog", null)
	_check(catalog is Dictionary, "上下文：含图块目录")
	if catalog is Dictionary:
		var catalog_doc: Dictionary = catalog
		_check(not str(catalog_doc.get("catalog_id", "")).is_empty(), "上下文：目录 id 非空")
		_check(not str(catalog_doc.get("catalog_version", "")).is_empty(), "上下文：目录版本非空")
		_check(str(catalog_doc.get("catalog_hash", "")).length() == 64, "上下文：目录哈希 64 位")
	MOD_BOOTSTRAP.reset_for_tests()


# ═══════════════════════════════════════
# 引导跳过 / 失败降级
# ═══════════════════════════════════════

func _check_skip() -> void:
	MOD_BOOTSTRAP.reset_for_tests()
	## 目录文件不存在 → 不创建服务，按原版运行（不把玩家卡在 FAILED）。
	var skipped = MOD_BOOTSTRAP.ensure(_root, {}, "res://object/creator/definitely_missing_catalog.json")
	_check(skipped == null, "跳过：图块目录缺失时不创建服务")
	_check(str(MOD_BOOTSTRAP.snapshot().get("state", "")) == "SKIPPED", "跳过：快照标记 SKIPPED")
	_check(str(MOD_BOOTSTRAP.skip_reason()).contains("图块目录"), "跳过：记录可读原因")
	_check(bool(MOD_BOOTSTRAP.net_gate("host").get("ok", false)), "跳过：按原版放行联机")
	_check(bool(MOD_BOOTSTRAP.enter_game_gate().get("ok", false)), "跳过：按原版允许进局")
	MOD_BOOTSTRAP.reset_for_tests()

	## 目录存在但内容非法（空对象）→ ModService FAILED：只拦联机/进局。
	var failed = MOD_BOOTSTRAP.ensure(_root, {"tile_catalog": {}})
	_check(failed != null, "失败：非法图块目录仍创建服务（便于诊断）")
	if failed != null:
		_check(str(failed.state_name()) == "FAILED", "失败：非法图块目录进入 FAILED")
		_check(not bool(failed.is_gameplay_modded()), "失败：FAILED 不标记 gameplay_modded")
		_check(not bool(MOD_BOOTSTRAP.net_gate("host").get("ok", true)), "失败：FAILED 拒绝联机")
		_check(not bool(MOD_BOOTSTRAP.enter_game_gate().get("ok", true)), "失败：FAILED 拒绝进局")
	MOD_BOOTSTRAP.reset_for_tests()

	_check(not TILE_CATALOG.load_catalog().is_empty(), "跳过：工程图块目录可重新加载")


# ═══════════════════════════════════════
# 入口硬拦（源码级：限定函数体）
# ═══════════════════════════════════════

func _check_sources() -> void:
	var net_src: String = FileAccess.get_file_as_string(NET_MANAGER_SRC)
	_check(not net_src.is_empty(), "源码：联机管理脚本可读")
	var host_body: String = _func_body(net_src, "host_game")
	var join_body: String = _func_body(net_src, "join_game")
	_check(not host_body.is_empty(), "源码：找到 host_game 函数体")
	_check(not join_body.is_empty(), "源码：找到 join_game 函数体")
	_check(host_body.contains('_check_mod_gate("host")'), "源码：开房先过模组门禁")
	_check(join_body.contains('_check_mod_gate("join")'), "源码：加入先过模组门禁")
	_check(_index_of(host_body, '_check_mod_gate("host")') < _index_of(host_body, "leave()"), "源码：开房门禁早于 leave()")
	_check(_index_of(join_body, '_check_mod_gate("join")') < _index_of(join_body, "leave()"), "源码：加入门禁早于 leave()")
	_check(_index_of(host_body, "leave()") >= 0, "源码：开房函数体含 leave()")
	var gate_body: String = _func_body(net_src, "_check_mod_gate")
	_check(gate_body.contains("ERR_UNAVAILABLE"), "源码：门禁拒绝返回 ERR_UNAVAILABLE")
	_check(gate_body.contains("mod_gate_reason"), "源码：门禁写入 mod_gate_reason")

	_check(net_src.contains("l3d_main_v8_lobby"), "源码：协议版本已升到 v8_lobby")
	var hello_body: String = _func_body(net_src, "hello")
	var ack_body: String = _func_body(net_src, "hello_ack")
	_check(hello_body.contains("_reject_mod_mismatch"), "源码：Host 握手比对模组配置")
	_check(ack_body.contains("_reject_mod_mismatch"), "源码：Client 复核 Host 模组配置")
	_check(ack_body.contains("leave()"), "源码：Client 不一致时主动离房（不留幽灵连接）")
	_check(_func_body(net_src, "_on_connected_to_server").contains("_mod_handshake_info()"), "源码：加入时携带握手载荷")
	_check(net_src.contains("signal mod_mismatch"), "源码：暴露 mod_mismatch 事件")

	var lobby_src: String = FileAccess.get_file_as_string(LOBBY_SRC)
	_check(not lobby_src.is_empty(), "源码：大厅脚本可读")
	_check(_func_body(lobby_src, "_net_error_text").contains("mod_gate_reason"), "源码：大厅优先显示门禁原因")
	_check(_count_occurrences(lobby_src, "_net_error_text(err)") == 3 and lobby_src.contains("_create_from_draft(data.character)"), "源码：开房/加入失败文案都走门禁原因")
	_check(lobby_src.contains("mod_mismatch.connect"), "源码：大厅订阅握手不一致事件")
	_check(_func_body(lobby_src, "_on_mod_mismatch").contains("差异字段"), "源码：大厅展示字段级差异")

	var project_src: String = FileAccess.get_file_as_string(PROJECT_SRC)
	_check(not project_src.contains("mod_bootstrap"), "源码：project.godot 未新增模组 autoload")
	_check(not project_src.contains("ModService"), "源码：project.godot 未注册 ModService")


# ═══════════════════════════════════════
# 版本不漂移
# ═══════════════════════════════════════

func _check_versions() -> void:
	if _sm == null:
		_check(false, "版本：存档脚本未加载，无法比对 SAVE_VERSION")
		return
	var save_version: Variant = (_sm.get_script_constant_map() as Dictionary).get("SAVE_VERSION")
	_check(save_version != null, "版本：存档脚本暴露 SAVE_VERSION")
	_check(str(save_version) == str(MOD_BOOTSTRAP.SAVE_SCHEMA_VERSION), "版本：引导存档 schema 与 SaveManager 一致")


# ═══════════════════════════════════════
# 工具
# ═══════════════════════════════════════

## 截取函数体：从 `func name(` 到下一个顶格 `func `/`# ──` 之前。限定函数体可避免
## 把别的函数里的同名调用算进来。
func _func_body(source: String, name: String) -> String:
	var marker: String = "func %s(" % name
	var start: int = source.find(marker)
	if start < 0:
		return ""
	var rest: String = source.substr(start + marker.length())
	var end: int = rest.find("\nfunc ")
	var hash_end: int = rest.find("\n# ──")
	if hash_end >= 0 and (end < 0 or hash_end < end):
		end = hash_end
	if end < 0:
		return rest
	return rest.substr(0, end)


func _index_of(haystack: String, needle: String) -> int:
	return haystack.find(needle)


## 差异里是否包含某字段（不依赖顺序）。
func _has_field(result: Dictionary, field: String) -> bool:
	for item: Variant in result.get("mismatches", []):
		if str((item as Dictionary).get("field", "")) == field:
			return true
	return false


func _count_occurrences(haystack: String, needle: String) -> int:
	var count: int = 0
	var from: int = 0
	while true:
		var at: int = haystack.find(needle, from)
		if at < 0:
			break
		count += 1
		from = at + needle.length()
	return count


func _rmrf(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	var dir: DirAccess = DirAccess.open(path)
	if dir == null:
		return
	for file_name: String in dir.get_files():
		DirAccess.remove_absolute(path.path_join(file_name))
	for sub: String in dir.get_directories():
		_rmrf(path.path_join(sub))
	DirAccess.remove_absolute(path)


func _finish() -> void:
	print("MOD_NET_GATE_CHECK: %d checks / %d failed" % [_checks, _fails])
	quit(0 if _fails == 0 else 1)
