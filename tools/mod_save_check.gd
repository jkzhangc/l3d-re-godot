extends SceneTree

## M1 第五片验收：存档目录/槽位隔离 + v3 mod_state + 读档门禁
## 只读写 user:// 下的测试槽 19；原文件逐字节备份并恢复，不触碰玩家 0..14 存档。
## 运行：Godot --headless --path <项目> --script res://tools/mod_save_check.gd
##
## 覆盖：原版/模组目录分离、槽位路径、mod_state 结构、成就档案切换、
##      门禁正反例（版本/座位/地图键/战役/指纹/清单差异/未启用模组）、
##      保存写入 v3 字段、门禁拒绝时不修改运行时、列表可读性标记。

const SAVE_GATE = preload("res://script/save_gate.gd")
const MOD_SAVE_POLICY = preload("res://script/mod/mod_save_policy.gd")
const MOD_REGISTRY = preload("res://script/mod/mod_registry.gd")
const CAMPAIGN_CATALOG = preload("res://script/campaign_catalog.gd")

const SLOT: int = 19
const MOD_ID := "fixture.save"
const MOD_MAP := "mod://fixture.save/street"
const MOD_CAMPAIGN := "fixture.save:main"
const BASE_SCENE := "res://scene/maps/突袭-第一关-街道.tscn"
const FP_OK := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const FP_OTHER := "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const HASH_OK := "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"

var _checks: int = 0
var _fails: int = 0
## 运行期加载：这两个脚本引用 Global/Players，解析期预加载会早于 autoload 注册。
var _sm: Script = null
var _ach: Script = null
var _backup: Dictionary = {}
var _service: RefCounted = null
var _base_campaign_id: String = ""
var _base_campaign_path: String = ""
var _previous_campaign: Variant = null


## 假模组服务：只实现存档策略/门禁/目录需要的只读接口，不落盘、不加载内容。
class FakeService extends RefCounted:
	var order_ids: Array = []
	var entries: Dictionary = {}
	var fingerprint_value: String = ""
	var registry_value: RefCounted = null

	func is_gameplay_modded() -> bool:
		return not order_ids.is_empty()

	func order() -> Array:
		return order_ids.duplicate()

	func entry(mod_id: String) -> Dictionary:
		return (entries.get(mod_id, {}) as Dictionary).duplicate(true)

	func fingerprint() -> String:
		return fingerprint_value

	func has_content(kind: String, id: String) -> bool:
		return registry_value != null and registry_value.call("has", kind, id)

	func state_name() -> String:
		return "READY"

	func registry() -> RefCounted:
		return registry_value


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
	_ach = load("res://script/achievements.gd") as Script
	_check(_sm != null, "工具：存档脚本可加载")
	_check(_ach != null, "工具：成就脚本可加载")
	if _sm == null or _ach == null:
		_finish()
		return
	_prepare()
	if _base_campaign_path.is_empty():
		_finish()
		return

	_check_policy()
	_check_gate()
	await _check_save_and_load()
	_check_dirs()

	MOD_SAVE_POLICY.attach_service(null)
	CAMPAIGN_CATALOG.attach_service(null)
	_restore()
	_finish()


# ═══════════════════════════════════════
# 准备 / 清理
# ═══════════════════════════════════════

func _prepare() -> void:
	for path: String in [_sm.slot_path(SLOT), _sm.bak_path(SLOT),
			MOD_SAVE_POLICY.MODDED_DIR + "slot_%02d.json" % SLOT,
			MOD_SAVE_POLICY.MODDED_DIR + "slot_%02d.json.bak" % SLOT]:
		_backup[path] = FileAccess.get_file_as_bytes(path) if FileAccess.file_exists(path) else null
	for path2: String in CampaignData.campaign_resource_paths():
		var res: Resource = load(path2) if ResourceLoader.exists(path2) else null
		if res is CampaignData and not (res as CampaignData).campaign_id.is_empty():
			_base_campaign_path = path2
			_base_campaign_id = (res as CampaignData).campaign_id
			break
	var global: Node = root.get_node_or_null("Global")
	if global != null:
		_previous_campaign = global.get("selected_campaign")


func _restore() -> void:
	var global: Node = root.get_node_or_null("Global")
	if global != null:
		global.set("selected_campaign", _previous_campaign)
	for path_value: Variant in _backup.keys():
		var path: String = str(path_value)
		var bytes: Variant = _backup[path]
		if bytes == null:
			if FileAccess.file_exists(path):
				DirAccess.remove_absolute(path)
		else:
			DirAccess.make_dir_recursive_absolute(path.get_base_dir())
			var f: FileAccess = FileAccess.open(path, FileAccess.WRITE)
			if f != null:
				f.store_buffer(bytes as PackedByteArray)
				f.close()


func _finish() -> void:
	print("MOD_SAVE_CHECK: %d checks / %d failed" % [_checks, _fails])
	quit(0 if _fails == 0 else 1)


# ═══════════════════════════════════════
# 策略
# ═══════════════════════════════════════

func _check_policy() -> void:
	MOD_SAVE_POLICY.attach_service(null)
	_check(not MOD_SAVE_POLICY.is_modded(), "策略：未注入服务按原版")
	_check(MOD_SAVE_POLICY.profile_name() == "base", "策略：原版档案名")
	_check(MOD_SAVE_POLICY.save_dir() == MOD_SAVE_POLICY.BASE_DIR, "策略：原版目录")
	_check(MOD_SAVE_POLICY.slot_path(SLOT).begins_with("user://saves/"), "策略：原版槽位路径")
	_check(not MOD_SAVE_POLICY.slot_path(SLOT).contains("modded"), "策略：原版路径不含 modded")
	_check(_ach.profile_path() == str(_ach_const("SAVE_PATH")), "策略：原版成就文件")
	var base_slot: String = MOD_SAVE_POLICY.slot_path(SLOT)

	_service = _make_service()
	MOD_SAVE_POLICY.attach_service(_service)
	_check(MOD_SAVE_POLICY.is_modded(), "策略：注入模组服务后为模组档案")
	_check(MOD_SAVE_POLICY.profile_name() == "modded", "策略：模组档案名")
	_check(MOD_SAVE_POLICY.save_dir() == MOD_SAVE_POLICY.MODDED_DIR, "策略：模组目录")
	_check(MOD_SAVE_POLICY.slot_path(SLOT) != base_slot, "策略：同槽号目录不同")
	_check(MOD_SAVE_POLICY.slot_path(SLOT).contains("/modded/"), "策略：模组槽位落在 modded 目录")
	_check(_ach.profile_path() == str(_ach_const("MODDED_SAVE_PATH")), "策略：模组成就文件独立")

	var state: Dictionary = MOD_SAVE_POLICY.mod_state()
	_check(int(state.get("schema_version", 0)) == MOD_SAVE_POLICY.MOD_STATE_SCHEMA, "mod_state：schema 版本")
	_check(bool(state.get("gameplay_modded", false)), "mod_state：标记为模组玩法")
	_check(str(state.get("fingerprint", "")) == FP_OK, "mod_state：指纹来自服务")
	var mods: Array = state.get("mods", [])
	_check(mods.size() == 1, "mod_state：模组清单数量")
	_check(not mods.is_empty() and str((mods[0] as Dictionary).get("id", "")) == MOD_ID, "mod_state：模组 ID")
	_check(not mods.is_empty() and str((mods[0] as Dictionary).get("version", "")) == "1.0.0", "mod_state：模组版本")
	_check(not mods.is_empty() and str((mods[0] as Dictionary).get("hash", "")) == HASH_OK, "mod_state：包哈希")

	MOD_SAVE_POLICY.attach_service(null)
	_check(not MOD_SAVE_POLICY.is_modded(), "策略：解绑回到原版")
	_check(MOD_SAVE_POLICY.slot_path(SLOT) == base_slot, "策略：解绑恢复原版槽位")
	_check(_ach.profile_path() == str(_ach_const("SAVE_PATH")), "策略：解绑恢复原版成就文件")
	var base_state: Dictionary = MOD_SAVE_POLICY.mod_state()
	_check(not bool(base_state.get("gameplay_modded", true)), "mod_state：原版不标记模组玩法")
	_check((base_state.get("mods", []) as Array).is_empty(), "mod_state：原版模组清单为空")
	_check(str(base_state.get("fingerprint", "x")).is_empty(), "mod_state：原版不写指纹")
	MOD_SAVE_POLICY.attach_service(_service)


func _make_service() -> RefCounted:
	var service := FakeService.new()
	service.order_ids = [MOD_ID]
	service.entries = {
		MOD_ID: {"version": "1.0.0", "sha256": HASH_OK, "dir": "user://fake", "manifest": {}},
	}
	service.fingerprint_value = FP_OK
	var reg: RefCounted = MOD_REGISTRY.new()
	reg.call("begin_mod", MOD_ID)
	reg.call("register", "map", "%s:%s" % [MOD_ID, "street"], {"id": "%s:street" % MOD_ID})
	reg.call("register", "campaign", MOD_CAMPAIGN, {
		"schema_version": 1,
		"id": MOD_CAMPAIGN,
		"name": {"zh_Hans": "夹具战役"},
		"description": "",
		"index": 40,
		"levels": [MOD_MAP],
		"file": "data/main.json",
	})
	reg.call("commit_mod")
	reg.call("freeze")
	service.registry_value = reg
	CAMPAIGN_CATALOG.attach_service(service)
	return service


# ═══════════════════════════════════════
# 门禁
# ═══════════════════════════════════════

func _check_gate() -> void:
	_check(SAVE_GATE.SUPPORTED_VERSION == 3, "门禁：支持到 v3")
	_check(int(_sm_const("SAVE_VERSION")) == 3, "存档：写入版本为 v3")

	var legacy: Dictionary = _base_save(2)
	_check(bool(SAVE_GATE.check(legacy).get("ok", false)), "门禁：v2 原版旧档可读")
	_check(_code(_base_save(1)) == "", "门禁：v1 单值旧档可读")
	_check(_code({"save_version": 99, "scene_path": BASE_SCENE, "seats": [{}]}) == "save_version_unsupported",
		"门禁：高版本拒绝")
	_check(_code({"save_version": "3", "scene_path": BASE_SCENE, "seats": [{}]}) == "save_version_invalid",
		"门禁：非数字版本拒绝")
	var no_seats: Dictionary = _base_save(3)
	no_seats["seats"] = []
	_check(_code(no_seats) == "seats_missing", "门禁：空座位表拒绝")
	var missing_scene: Dictionary = _base_save(2)
	missing_scene["scene_path"] = "res://scene/maps/不存在.tscn"
	_check(_code(missing_scene) == "scene_missing", "门禁：基础地图不存在拒绝")
	var bad_key: Dictionary = _base_save(2)
	bad_key["scene_path"] = "user://save.tscn"
	_check(_code(bad_key) == "scene_key_invalid", "门禁：非法地图键拒绝")

	var v3_base: Dictionary = _base_save(3)
	_check(_code(v3_base) == "", "门禁：v3 原版档可读")
	var v3_no_state: Dictionary = _base_save(3)
	v3_no_state.erase("mod_state")
	_check(_code(v3_no_state) == "mod_state_missing", "门禁：v3 缺 mod_state 拒绝")

	var synthetic_mod: Dictionary = _base_save(2)
	synthetic_mod["scene_path"] = MOD_MAP
	_check(_code(synthetic_mod) == "mod_state_missing", "门禁：旧档带模组地图但无状态拒绝")

	var mod_save: Dictionary = _mod_save()
	_check(_code(mod_save) == "", "门禁：模组档指纹一致可读")
	var clean_mod_scene: Dictionary = _mod_save()
	clean_mod_scene["mod_state"]["gameplay_modded"] = false
	clean_mod_scene["mod_state"]["fingerprint"] = ""
	clean_mod_scene["mod_state"]["mods"] = []
	_check(_code(clean_mod_scene) == "mod_state_inconsistent", "门禁：模组地图却标记原版拒绝")
	var wrong_fp: Dictionary = _mod_save(FP_OTHER)
	var result: Dictionary = SAVE_GATE.check(wrong_fp)
	_check(str(result.get("code", "")) == "mod_fingerprint_mismatch", "门禁：指纹不一致拒绝")
	_check((result.get("details", {}) as Dictionary).has("missing"), "门禁：指纹差异含结构细节")
	var missing_mod: Dictionary = _mod_save(FP_OK, [])
	missing_mod["mod_state"]["mods"] = [{"id": "other.mod", "version": "1.0.0", "hash": HASH_OK}]
	_check(_code(missing_mod) == "mod_fingerprint_mismatch", "门禁：清单不同拒绝")
	var state_missing: Dictionary = _mod_save(FP_OK, [])
	state_missing["mod_state"]["mods"] = []
	_check(_code(state_missing) == "mod_state_inconsistent", "门禁：模组玩法空清单拒绝")
	var no_mods: Dictionary = _mod_save(FP_OK, [])
	no_mods["mod_state"]["gameplay_modded"] = false
	no_mods["mod_state"]["fingerprint"] = ""
	_check(_code(no_mods) == "mod_state_inconsistent", "门禁：非模组玩法带模组清单拒绝")
	var bad_fp: Dictionary = _mod_save("short")
	_check(_code(bad_fp) == "mod_fingerprint_invalid", "门禁：指纹格式非法拒绝")
	var bad_schema: Dictionary = _mod_save()
	bad_schema["mod_state"]["schema_version"] = 9
	_check(_code(bad_schema) == "mod_state_schema", "门禁：mod_state schema 不支持拒绝")
	var unregistered: Dictionary = _mod_save()
	unregistered["scene_path"] = "mod://fixture.save/unknown"
	_check(_code(unregistered) == "scene_unregistered", "门禁：未登记地图拒绝")
	var unknown_campaign: Dictionary = _base_save(3)
	unknown_campaign["campaign_id"] = "nobody:none"
	_check(_code(unknown_campaign) == "campaign_unknown", "门禁：未知战役拒绝")
	var base_campaign: Dictionary = _base_save(3)
	base_campaign["campaign_id"] = _base_campaign_id
	_check(_code(base_campaign) == "", "门禁：基础战役 ID 可读")
	var mod_campaign_save: Dictionary = _mod_save()
	mod_campaign_save["campaign_id"] = MOD_CAMPAIGN
	_check(_code(mod_campaign_save) == "", "门禁：模组战役 ID 可读")
	var legacy_mod_campaign: Dictionary = _base_save(3)
	legacy_mod_campaign["selected_campaign"] = "mod://fixture.save/main"
	_check(_code(legacy_mod_campaign) == "campaign_path_invalid", "门禁：旧档模组战役路径拒绝")
	var missing_campaign: Dictionary = _base_save(2)
	missing_campaign["selected_campaign"] = "res://object/campaign_不存在.tres"
	_check(_code(missing_campaign) == "campaign_missing", "门禁：旧档战役资源缺失拒绝")

	MOD_SAVE_POLICY.attach_service(null)
	var inactive: Dictionary = _mod_save()
	var inactive_gate: Dictionary = SAVE_GATE.check(inactive)
	_check(str(inactive_gate.get("code", "")) == "mods_not_active", "门禁：未启用模组时拒绝模组档")
	MOD_SAVE_POLICY.attach_service(_service)


# ═══════════════════════════════════════
# 保存 / 读取 / 目录隔离
# ═══════════════════════════════════════

func _check_save_and_load() -> void:
	var global: Node = root.get_node_or_null("Global")
	if global == null:
		_check(false, "存档：缺少 Global")
		return
	var flag_key: String = "mod_save_check_flag"
	var before: bool = bool(global.call("get_quest_flag", flag_key))

	## ① 模组档案下的真实写入
	var modded_path: String = MOD_SAVE_POLICY.slot_path(SLOT)
	DirAccess.make_dir_recursive_absolute(modded_path.get_base_dir())
	global.set("selected_campaign", load(_base_campaign_path))
	_check(_sm.save_to_slot(SLOT), "保存：模组档案写入成功")
	_check(FileAccess.file_exists(modded_path), "保存：文件落在 modded 目录")
	var base_slot_path: String = MOD_SAVE_POLICY.BASE_DIR + "slot_%02d.json" % SLOT
	var expected_base: Variant = _backup.get(base_slot_path)
	if expected_base == null:
		_check(not FileAccess.file_exists(base_slot_path), "保存：未覆盖原版同号槽位")
	else:
		_check(FileAccess.get_file_as_bytes(base_slot_path) == expected_base,
			"保存：原版同号槽位字节不变")
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(modded_path))
	_check(data is Dictionary, "保存：JSON 可解析")
	if data is Dictionary:
		var saved: Dictionary = data
		_check(int(saved.get("save_version", 0)) == 3, "保存：版本为 v3")
		_check(str(saved.get("campaign_id", "")) == _base_campaign_id, "保存：写入稳定 campaign_id")
		var state: Dictionary = saved.get("mod_state", {})
		_check(bool(state.get("gameplay_modded", false)), "保存：mod_state 标记模组玩法")
		_check(str(state.get("fingerprint", "")) == FP_OK, "保存：mod_state 指纹")
		_check((state.get("mods", []) as Array).size() == 1, "保存：mod_state 清单")

	## ② 门禁拒绝时不得修改运行时
	global.call("apply_quest_flag", flag_key, true)
	var before_gate: bool = bool(global.call("get_quest_flag", flag_key))
	var bad: Dictionary = _mod_save(FP_OTHER)
	_write_json(modded_path, bad)
	var info: Dictionary = _sm.slot_info(SLOT)
	_check(not bool(info.get("loadable", true)), "列表：指纹不符标记不可读")
	_check(str(info.get("blocked_code", "")) == "mod_fingerprint_mismatch", "列表：给出拒绝原因")
	_check(_sm.load_slot(SLOT).is_empty(), "读取：门禁拒绝返回空")
	_check(str(_sm.last_error().get("code", "")) == "mod_fingerprint_mismatch", "读取：错误码")
	_check(bool(global.call("get_quest_flag", flag_key)) == before_gate, "读取：拒绝时不改任务状态")
	_check(not bool(global.call("load_from_slot", SLOT)), "读取：生产入口同样拒绝")
	_check(not str(global.call("last_load_error")).is_empty(), "读取：生产入口给出原因")

	## ③ 目录隔离：解绑后槽位路径回到原版，看不到模组档案内容
	MOD_SAVE_POLICY.attach_service(null)
	var base_had: bool = _backup.get(base_slot_path) != null
	_check(_sm.slot_path(SLOT) == base_slot_path, "目录：解绑后槽位回到原版路径")
	_check(_sm.has_slot(SLOT) == base_had, "目录：原版档案看不到模组槽位")
	_check(_sm.slot_info(SLOT).is_empty() == (not base_had), "目录：原版槽位摘要按原版文件")
	MOD_SAVE_POLICY.attach_service(_service)

	## ④ 原版档案写入
	MOD_SAVE_POLICY.attach_service(null)
	_check(_sm.save_to_slot(SLOT), "保存：原版档案写入成功")
	var base_path: String = MOD_SAVE_POLICY.slot_path(SLOT)
	var base_data: Variant = JSON.parse_string(FileAccess.get_file_as_string(base_path))
	_check(base_data is Dictionary, "保存：原版 JSON 可解析")
	if base_data is Dictionary:
		var base_saved: Dictionary = base_data
		_check(int(base_saved.get("save_version", 0)) == 3, "保存：原版也是 v3")
		var base_state: Dictionary = base_saved.get("mod_state", {})
		_check(not bool(base_state.get("gameplay_modded", true)), "保存：原版不标记模组玩法")
		_check((base_state.get("mods", []) as Array).is_empty(), "保存：原版模组清单为空")
	MOD_SAVE_POLICY.attach_service(_service)

	global.call("apply_quest_flag", flag_key, before)
	_check(bool(global.call("get_quest_flag", flag_key)) == before, "收尾：任务标记已还原")


func _check_dirs() -> void:
	var base_slot: String = MOD_SAVE_POLICY.BASE_DIR + "slot_%02d.json" % SLOT
	var mod_slot: String = MOD_SAVE_POLICY.MODDED_DIR + "slot_%02d.json" % SLOT
	_check(base_slot != mod_slot, "目录：原版与模组槽位路径不同")
	_check(base_slot.ends_with("slot_19.json"), "目录：槽位文件名按槽号")
	_check(int(_sm_const("SLOT_COUNT")) == 20, "目录：槽位总数保持 20")


# ═══════════════════════════════════════
# 夹具
# ═══════════════════════════════════════

func _base_save(version: int) -> Dictionary:
	var data: Dictionary = {
		"save_version": version,
		"scene_path": BASE_SCENE,
		"seats": [{}],
		"selected_campaign": "",
	}
	if version >= 3:
		data["mod_state"] = {
			"schema_version": 1,
			"fingerprint": "",
			"gameplay_modded": false,
			"mods": [],
		}
	return data


func _mod_save(fingerprint: String = FP_OK, mods: Array = []) -> Dictionary:
	var list: Array = mods
	if list.is_empty():
		list = [{"id": MOD_ID, "version": "1.0.0", "hash": HASH_OK}]
	return {
		"save_version": 3,
		"scene_path": MOD_MAP,
		"seats": [{}],
		"selected_campaign": "",
		"mod_state": {
			"schema_version": 1,
			"fingerprint": fingerprint,
			"gameplay_modded": true,
			"mods": list,
		},
	}


func _sm_const(name: String) -> Variant:
	if _sm == null:
		return null
	return (_sm.get_script_constant_map() as Dictionary).get(name)


func _ach_const(name: String) -> Variant:
	if _ach == null:
		return null
	return (_ach.get_script_constant_map() as Dictionary).get(name)


func _code(data: Dictionary) -> String:
	return str(SAVE_GATE.check(data).get("code", ""))


func _write_json(path: String, data: Dictionary) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify(data, "\t"))
	f.close()
