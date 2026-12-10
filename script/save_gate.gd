extends RefCounted

## 读档门禁
## ── 架构定位 ──
## 系统：存档 ｜ 层：校验（RefCounted，纯静态）
## 职责：在**修改任何运行时状态之前**校验存档：schema 版本、座位、地图键、战役引用、
##       以及 `mod_state` 与当前冻结模组是否一致；不一致就返回可解释的拒绝原因。
## 依赖：map_key.gd、mod_save_policy.gd、campaign_catalog.gd。
## 约束：
##   - 只读：不加载场景、不写文件、不改 Global/Players。
##   - 不把未知高版本当旧版读；不把 `mod://` 引用当原版兜底。
##   - 指纹不一致一律阻止读档，不做"尽力而为"的部分恢复（差异放 details 供 UI 展示）。
## 调用方：
##   const SAVE_GATE = preload("res://script/save_gate.gd")
##   var gate: Dictionary = SAVE_GATE.check(data)

const MAP_KEY = preload("res://script/map/map_key.gd")
const MOD_SAVE_POLICY = preload("res://script/mod/mod_save_policy.gd")
const CAMPAIGN_CATALOG = preload("res://script/campaign_catalog.gd")

## 当前程序能读到的最高存档版本（v3 = v2 + mod_state + campaign_id）。
const SUPPORTED_VERSION: int = 3
const MIN_VERSION: int = 1
const MOD_STATE_SCHEMA: int = 1
const HEX64_LENGTH: int = 64


## 返回 {ok, code, message, details, version, gameplay_modded}
## 失败时 code 供程序判断，message 供 UI 显示；details 只放结构化差异，不放资源对象。
static func check(data: Dictionary) -> Dictionary:
	if data.is_empty():
		return _fail("save_empty", "存档为空")
	var version: int = _read_version(data)
	if version < MIN_VERSION:
		return _fail("save_version_invalid", "存档版本字段缺失或不是整数")
	if version > SUPPORTED_VERSION:
		return _fail("save_version_unsupported",
			"存档版本 v%d 高于本程序支持的 v%d" % [version, SUPPORTED_VERSION])

	if version >= 2:
		var seats_value: Variant = data.get("seats", null)
		if not (seats_value is Array) or (seats_value as Array).is_empty():
			return _fail("seats_missing", "存档没有可用队伍数据")

	var scene: Dictionary = _check_scene(str(data.get("scene_path", "")))
	if not bool(scene.get("ok", false)):
		return _with_version(scene, version)

	var state: Dictionary = _check_mod_state(data, version)
	if not bool(state.get("ok", false)):
		return _with_version(state, version)
	## 反向不一致：使用模组地图却声称原版玩法（手改/混档），同样拒绝。
	if MAP_KEY.is_mod(str(data.get("scene_path", ""))) and not bool(state.get("gameplay_modded", false)):
		return _with_version(_fail("mod_state_inconsistent",
			"存档使用模组地图但未标记模组玩法"), version)

	var campaign: Dictionary = _check_campaign(data)
	if not bool(campaign.get("ok", false)):
		return _with_version(campaign, version)

	return {
		"ok": true,
		"code": "",
		"message": "",
		"details": {},
		"version": version,
		"gameplay_modded": bool(state.get("gameplay_modded", false)),
	}


static func is_loadable(data: Dictionary) -> bool:
	return bool(check(data).get("ok", false))


## JSON 数字统一是 float；只接受整值，避免 "3.5" 这类脏数据被截断成 v3。
static func _read_version(data: Dictionary) -> int:
	var raw: Variant = data.get("save_version", 1)
	if raw is int:
		return int(raw)
	if raw is float:
		var value: float = raw
		if is_equal_approx(value, roundf(value)):
			return int(roundf(value))
	return 0


static func _check_scene(key: String) -> Dictionary:
	var parsed: Dictionary = MAP_KEY.parse(key)
	if not bool(parsed.get("ok", false)):
		return _fail("scene_key_invalid", "地图身份不合法：%s" % str(parsed.get("reason", "")), {})
	if str(parsed.get("kind", "")) == "base":
		var path: String = str(parsed["path"])
		if not ResourceLoader.exists(path):
			return _fail("scene_missing", "存档指向的基础地图不存在：%s" % path, {"path": path})
		return _ok()
	if not MOD_SAVE_POLICY.is_modded():
		return _fail("mods_not_active", "该存档需要模组地图，但当前没有启用模组",
			{"mod_id": str(parsed["mod_id"]), "map_id": str(parsed["map_id"])})
	if not MOD_SAVE_POLICY.has_map(str(parsed["mod_id"]), str(parsed["map_id"])):
		return _fail("scene_unregistered", "当前启用模组中没有该地图：%s" % key, {"key": key})
	return _ok()


static func _check_mod_state(data: Dictionary, version: int) -> Dictionary:
	var value: Variant = data.get("mod_state", null)
	if value == null:
		if version >= 3:
			return _fail("mod_state_missing", "存档缺少模组状态字段（v3 必需）", {})
		if _has_mod_refs(data):
			return _fail("mod_state_missing", "旧版存档含模组引用但缺少模组状态", {})
		return _ok()

	if not (value is Dictionary):
		return _fail("mod_state_type", "mod_state 必须是对象", {})
	var state: Dictionary = value

	var schema: int = int(state.get("schema_version", 0))
	if schema != MOD_STATE_SCHEMA:
		return _fail("mod_state_schema", "mod_state.schema_version 不受支持：%d" % schema, {"schema_version": schema})

	var modded_value: Variant = state.get("gameplay_modded", null)
	if not (modded_value is bool):
		return _fail("mod_state_type", "mod_state.gameplay_modded 必须是布尔值", {})
	var gameplay_modded: bool = modded_value

	var fingerprint: String = str(state.get("fingerprint", ""))
	var mods_value: Variant = state.get("mods", [])
	if not (mods_value is Array):
		return _fail("mod_state_type", "mod_state.mods 必须是数组", {})
	var mods: Array = mods_value

	if not gameplay_modded:
		if not mods.is_empty():
			return _fail("mod_state_inconsistent",
				"存档标记为非模组玩法却带有模组清单", {"count": mods.size()})
		if not fingerprint.is_empty() and not _is_hex64(fingerprint):
			return _fail("mod_fingerprint_invalid", "模组指纹格式不合法", {})
		if not fingerprint.is_empty():
			return _fail("mod_state_inconsistent", "非模组存档不应带模组指纹", {})
		return {"ok": true, "code": "", "message": "", "details": {}, "gameplay_modded": false}

	if mods.is_empty():
		return _fail("mod_state_inconsistent", "存档标记为模组玩法却没有模组清单", {})
	if not _is_hex64(fingerprint):
		return _fail("mod_fingerprint_invalid", "模组指纹必须是 %d 位小写十六进制" % HEX64_LENGTH, {})
	if not MOD_SAVE_POLICY.is_modded():
		var ids: Array = []
		for item_value: Variant in mods:
			ids.append(str((item_value as Dictionary).get("id", "")))
		return _fail("mods_not_active", "该存档需要模组：%s" % ", ".join(ids), {"mods": ids})

	var saved: Dictionary = _index_mods(mods)
	if saved.is_empty():
		return _fail("mod_state_inconsistent", "模组清单没有合法条目", {})

	var current_state: Dictionary = MOD_SAVE_POLICY.mod_state()
	var current: Dictionary = _index_mods(current_state.get("mods", []))
	var diff: Dictionary = _diff_mods(saved, current)
	var current_fp: String = str(current_state.get("fingerprint", ""))
	## 指纹由完整清单派生；清单不同时即使指纹碰巧相同也必须拒绝（手改存档的典型形态）。
	if fingerprint != current_fp or not _diff_empty(diff):
		return _fail("mod_fingerprint_mismatch",
			_mod_mismatch_message(diff), diff)
	return {"ok": true, "code": "", "message": "", "details": {}, "gameplay_modded": true}


static func _check_campaign(data: Dictionary) -> Dictionary:
	var campaign_id: String = str(data.get("campaign_id", ""))
	if not campaign_id.is_empty():
		if not (CAMPAIGN_CATALOG.resolve(campaign_id) is Resource):
			return _fail("campaign_unknown", "存档中的战役不存在或未启用：%s" % campaign_id,
				{"campaign_id": campaign_id})
		return _ok()
	## v2 旧档只有资源路径；模组路径不允许冒充战役资源。
	var path: String = str(data.get("selected_campaign", ""))
	if path.is_empty():
		return _ok()
	if not path.begins_with("res://") or not path.ends_with(".tres") or path.contains(".."):
		return _fail("campaign_path_invalid", "存档中的战役路径不合法：%s" % path, {"path": path})
	if not ResourceLoader.exists(path):
		return _fail("campaign_missing", "存档中的战役资源不存在：%s" % path, {"path": path})
	var res: Resource = load(path)
	if not (res is CampaignData):
		return _fail("campaign_type", "存档中的战役资源类型不正确：%s" % path, {"path": path})
	return _ok()


## 旧档没有 mod_state 时，只凭可识别的模组引用判断"这不该按原版读"。
static func _has_mod_refs(data: Dictionary) -> bool:
	for key: String in ["scene_path", "campaign_id", "selected_campaign"]:
		var text: String = str(data.get(key, ""))
		if text.begins_with("mod://"):
			return true
		## 战役稳定 ID 是 `<mod_id>:<local_id>`；资源路径里的 `res://` 不算。
		if key == "campaign_id" and text.contains(":"):
			return true
	return false


static func _index_mods(mods: Array) -> Dictionary:
	var out: Dictionary = {}
	for item_value: Variant in mods:
		if not (item_value is Dictionary):
			continue
		var item: Dictionary = item_value
		var mod_id: String = str(item.get("id", ""))
		if mod_id.is_empty():
			continue
		out[mod_id] = {
			"version": str(item.get("version", "")),
			"hash": str(item.get("hash", item.get("sha256", ""))),
		}
	return out


static func _diff_mods(saved: Dictionary, current: Dictionary) -> Dictionary:
	var missing: Array = []
	var extra: Array = []
	var changed: Array = []
	for mod_id: Variant in saved.keys():
		if not current.has(mod_id):
			missing.append(str(mod_id))
			continue
		var a: Dictionary = saved[mod_id]
		var b: Dictionary = current[mod_id]
		if str(a.get("version", "")) != str(b.get("version", "")) \
				or str(a.get("hash", "")) != str(b.get("hash", "")):
			changed.append(str(mod_id))
	for mod_id2: Variant in current.keys():
		if not saved.has(mod_id2):
			extra.append(str(mod_id2))
	missing.sort()
	extra.sort()
	changed.sort()
	return {"missing": missing, "extra": extra, "changed": changed}


static func _diff_empty(diff: Dictionary) -> bool:
	return (diff.get("missing", []) as Array).is_empty() \
		and (diff.get("extra", []) as Array).is_empty() \
		and (diff.get("changed", []) as Array).is_empty()


static func _mod_mismatch_message(diff: Dictionary) -> String:
	var parts: Array[String] = []
	if not (diff.get("missing", []) as Array).is_empty():
		parts.append("缺少 " + ", ".join(diff["missing"]))
	if not (diff.get("extra", []) as Array).is_empty():
		parts.append("多出 " + ", ".join(diff["extra"]))
	if not (diff.get("changed", []) as Array).is_empty():
		parts.append("版本不同 " + ", ".join(diff["changed"]))
	if parts.is_empty():
		return "模组状态指纹不一致（清单相同，配置或加载顺序已变化）"
	return "模组状态不一致：" + "；".join(parts)


static func _is_hex64(text: String) -> bool:
	if text.length() != HEX64_LENGTH:
		return false
	for i: int in text.length():
		var c: String = text[i]
		if not ("0123456789abcdef".contains(c)):
			return false
	return true


static func _ok() -> Dictionary:
	return {"ok": true, "code": "", "message": "", "details": {}}


static func _fail(code: String, message: String, details: Dictionary = {}) -> Dictionary:
	return {"ok": false, "code": code, "message": message, "details": details}


static func _with_version(result: Dictionary, version: int) -> Dictionary:
	result["version"] = version
	result["gameplay_modded"] = false
	return result
