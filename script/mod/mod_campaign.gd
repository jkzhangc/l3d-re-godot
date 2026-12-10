extends RefCounted

## 模组战役 JSON 的严格校验与受控工厂
## ── 架构定位 ──
## 系统：创作工坊 / 战役 ｜ 层：数据校验 + 工厂（RefCounted，无节点）
## 职责：有界读取 → 字段白名单/值域 → 关卡 MapKey 闭合校验 → 规范化条目 → CampaignData 实例。
## 依赖：mod_json（有界严格 JSON）、map_key、canonical_json；不加载作者 .tres/.tscn。
## 约束：
##   - 关卡只能引用**本模组**已声明的地图 id；不写相对路径、不跨模组、不读安装目录。
##   - 未知字段/错误类型/空关卡/重复关卡一律报错，不静默降级。
##   - 条目是纯数据（可进冻结注册表/哈希）；CampaignData 只由它派生，不反向序列化。
## 调用方：
##   const MOD_CAMPAIGN = preload("res://script/mod/mod_campaign.gd")
##   var loaded: Dictionary = MOD_CAMPAIGN.load_file(path, {"mod_id": "a.b", "known_maps": {"street": true}})

const MOD_JSON = preload("res://script/mod/mod_json.gd")
const MAP_KEY = preload("res://script/map/map_key.gd")
const CAMPAIGN_DATA = preload("res://script/campaign_data.gd")

const SCHEMA_VERSION := 1
const MAX_BYTES := 1024 * 1024
const MAX_LEVELS := 64
const MAX_NAME_CHARS := 120
const MAX_DESCRIPTION_CHARS := 4000
const MAX_INDEX := 9999
const MAX_ERRORS := 32
const KEYS := ["schema_version", "id", "name", "description", "index", "levels"]


static func error(code: String, path: String, message: String) -> Dictionary:
	return {"code": code, "path": path, "message": message}


static func join_errors(errors: Array) -> String:
	var parts: Array[String] = []
	for item: Variant in errors:
		if item is Dictionary:
			parts.append("%s@%s: %s" % [
				str((item as Dictionary).get("code", "")),
				str((item as Dictionary).get("path", "")),
				str((item as Dictionary).get("message", "")),
			])
		else:
			parts.append(str(item))
	return "; ".join(parts)


## 读取战役 JSON。opts 同 validate()。
## 返回 {ok, campaign, errors}
static func load_file(path: String, opts: Dictionary) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"ok": false, "campaign": {}, "errors": [error("campaign_missing", "", "文件不存在：%s" % path)]}
	var f: FileAccess = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "campaign": {}, "errors": [error("campaign_unreadable", "", "无法读取：%s" % path)]}
	var size: int = int(f.get_length())
	if size > MAX_BYTES:
		f.close()
		return {"ok": false, "campaign": {}, "errors": [error("campaign_too_large", "",
			"文档 %d 字节超过上限 %d" % [size, MAX_BYTES])]}
	var bytes: PackedByteArray = f.get_buffer(size)
	f.close()
	return parse_bytes(bytes, opts)


static func parse_bytes(bytes: PackedByteArray, opts: Dictionary) -> Dictionary:
	if bytes.size() > MAX_BYTES:
		return {"ok": false, "campaign": {}, "errors": [error("campaign_too_large", "",
			"文档 %d 字节超过上限 %d" % [bytes.size(), MAX_BYTES])]}
	var parser: RefCounted = MOD_JSON.new()
	var parsed: Variant = parser.call("parse_bytes", bytes, MAX_BYTES)
	var parse_error: String = str(parser.call("last_error"))
	if not parse_error.is_empty() or parsed == null:
		return {"ok": false, "campaign": {}, "errors": [error("campaign_json_invalid", "",
			parse_error if not parse_error.is_empty() else "JSON 解析失败")]}
	return validate(parsed, opts)


## opts:
##   mod_id: String（必填）声明该战役的模组
##   known_maps: Dictionary（必填）{map_local_id: true}，来自清单 content.maps 已解析文档
##   file: String（可选）包内相对路径，仅记录来源
## 返回 {ok, campaign, errors}
static func validate(doc: Variant, opts: Dictionary) -> Dictionary:
	var errors: Array = []
	if not (doc is Dictionary):
		errors.append(error("campaign_not_object", "", "顶层必须是对象"))
		return {"ok": false, "campaign": {}, "errors": errors}
	var d: Dictionary = doc
	for key: Variant in d.keys():
		if not KEYS.has(str(key)):
			errors.append(error("unknown_field", "", "未知字段：%s" % str(key)))

	if int(d.get("schema_version", -1)) != SCHEMA_VERSION or typeof(d.get("schema_version")) != TYPE_INT:
		errors.append(error("schema_version_unsupported", "schema_version",
			"只支持 %d" % SCHEMA_VERSION))

	var mod_id: String = str(opts.get("mod_id", ""))
	var campaign_id: String = _read_id(d, mod_id, errors)
	var name_value: Variant = _read_text(d, "name", MAX_NAME_CHARS, true, errors)
	var description_value: Variant = _read_text(d, "description", MAX_DESCRIPTION_CHARS, false, errors)
	var index: int = _read_index(d, errors)

	var known_maps: Dictionary = {}
	var maps_value: Variant = opts.get("known_maps", {})
	if maps_value is Dictionary:
		known_maps = maps_value
	var levels: Array[String] = _read_levels(d, mod_id, known_maps, errors)

	if not errors.is_empty():
		return {"ok": false, "campaign": {}, "errors": _capped(errors)}

	var local_id: String = campaign_id.split(":", true, 1)[1]
	var campaign: Dictionary = {
		"schema_version": SCHEMA_VERSION,
		"id": campaign_id,
		"local_id": local_id,
		"file": str(opts.get("file", "")),
		"name": _normalize_text(name_value),
		"description": _normalize_text(description_value),
		"index": index,
		"levels": levels,
		"level_count": levels.size(),
	}
	return {"ok": true, "campaign": campaign, "errors": []}


## 由冻结条目派生 CampaignData 实例。level_scenes 里是 MapKey（`mod://`），不是磁盘路径。
static func to_campaign_data(entry: Dictionary) -> Variant:
	var campaign_id: String = str(entry.get("id", ""))
	var levels_value: Variant = entry.get("levels", [])
	if campaign_id.is_empty() or not (levels_value is Array):
		return null
	var levels: Array[String] = []
	for level_value: Variant in levels_value:
		var key: String = str(level_value)
		if not MAP_KEY.is_mod(key):
			return null
		levels.append(key)
	var cd: Resource = CAMPAIGN_DATA.new()
	cd.set("campaign_id", campaign_id)
	cd.set("campaign_name", display_text(entry.get("name", "")))
	cd.set("description", display_text(entry.get("description", "")))
	cd.set("campaign_index", int(entry.get("index", 0)))
	cd.set("level_scenes", levels)
	cd.set_meta("source", "mod")
	cd.set_meta("mod_id", campaign_id.split(":", true, 1)[0])
	cd.set_meta("campaign_file", str(entry.get("file", "")))
	return cd


## 显示文本：字符串原样；语言表优先 zh_Hans → zh → en → 键名排序首个。
static func display_text(value: Variant) -> String:
	if value is String:
		return value
	if not (value is Dictionary):
		return ""
	var table: Dictionary = value
	if table.is_empty():
		return ""
	for preferred: String in ["zh_Hans", "zh", "en"]:
		if table.has(preferred):
			return str(table[preferred])
	var keys: Array = table.keys()
	keys.sort()
	return str(table[keys[0]])


static func _read_id(d: Dictionary, mod_id: String, errors: Array) -> String:
	if not d.has("id"):
		errors.append(error("id_missing", "id", "缺少 id"))
		return ""
	var value: Variant = d["id"]
	if not (value is String):
		errors.append(error("id_type", "id", "id 必须是字符串"))
		return ""
	var text: String = value
	if text.length() > 200:
		errors.append(error("id_too_long", "id", "id 超过 200 字符"))
		return ""
	var parts: PackedStringArray = text.split(":", true, 1)
	if parts.size() != 2:
		errors.append(error("id_format", "id", "必须是 <mod_id>:<local_id>"))
		return ""
	if mod_id.is_empty() or parts[0] != mod_id:
		errors.append(error("id_mod_mismatch", "id", "命名空间 %s ≠ 当前模组 %s" % [parts[0], mod_id]))
		return ""
	if not MAP_KEY.is_valid_local_id(parts[1]):
		errors.append(error("id_local_invalid", "id", "本地 ID 不合法：%s" % parts[1]))
		return ""
	return text


## 文本字段：字符串或语言表；required=false 时缺省为 ""。
static func _read_text(d: Dictionary, key: String, max_chars: int, required: bool, errors: Array) -> Variant:
	if not d.has(key):
		if required:
			errors.append(error("field_missing", key, "缺少 %s" % key))
		return ""
	var value: Variant = d[key]
	if value is String:
		var text: String = value
		if text.strip_edges().is_empty():
			if not required:
				return ""
			errors.append(error("field_empty", key, "%s 不能为空" % key))
			return ""
		if text.length() > max_chars:
			errors.append(error("field_length", key, "%s 超过 %d 字符" % [key, max_chars]))
			return ""
		return text
	if value is Dictionary:
		var table: Dictionary = value
		if table.is_empty():
			if not required:
				return ""
			errors.append(error("field_empty", key, "%s 的语言表不能为空" % key))
			return ""
		for locale: Variant in table.keys():
			if not _is_locale(str(locale)):
				errors.append(error("locale_invalid", "%s.%s" % [key, str(locale)], "非法语言键"))
				continue
			if not (table[locale] is String):
				errors.append(error("field_type", "%s.%s" % [key, str(locale)], "必须是字符串"))
				continue
			var text2: String = str(table[locale])
			if text2.strip_edges().is_empty():
				errors.append(error("field_empty", "%s.%s" % [key, str(locale)], "不能为空"))
			elif text2.length() > max_chars:
				errors.append(error("field_length", "%s.%s" % [key, str(locale)], "超过 %d 字符" % max_chars))
		return value
	errors.append(error("field_type", key, "%s 必须是字符串或语言表" % key))
	return ""


static func _read_index(d: Dictionary, errors: Array) -> int:
	if not d.has("index"):
		return 0
	var value: Variant = d["index"]
	if not (value is int):
		errors.append(error("field_type", "index", "index 必须是整数"))
		return 0
	var index: int = value
	if index < 0 or index > MAX_INDEX:
		errors.append(error("field_range", "index", "index 超出 [0, %d]" % MAX_INDEX))
		return 0
	return index


static func _read_levels(d: Dictionary, mod_id: String, known_maps: Dictionary, errors: Array) -> Array[String]:
	var out: Array[String] = []
	var value: Variant = d.get("levels", null)
	if not (value is Array):
		errors.append(error("levels_missing", "levels", "levels 必须是数组"))
		return out
	var levels: Array = value
	if levels.is_empty() or levels.size() > MAX_LEVELS:
		errors.append(error("levels_count", "levels", "关卡数必须在 1..%d" % MAX_LEVELS))
		return out
	var seen: Dictionary = {}
	for i: int in levels.size():
		var path: String = "levels[%d]" % i
		var item: Variant = levels[i]
		if not (item is String):
			errors.append(error("level_type", path, "必须是 MapKey 字符串"))
			continue
		var key: String = item
		var parsed: Dictionary = MAP_KEY.parse(key)
		if not bool(parsed.get("ok", false)) or str(parsed.get("kind", "")) != "mod":
			errors.append(error("level_key_invalid", path, "不是模组地图键：%s" % key))
			continue
		if str(parsed.get("mod_id", "")) != mod_id:
			errors.append(error("level_cross_mod", path, "只能引用本模组地图：%s" % key))
			continue
		var map_id: String = str(parsed.get("map_id", ""))
		if known_maps.is_empty() or not known_maps.has(map_id):
			errors.append(error("level_map_undeclared", path, "地图未在 content.maps 声明：%s" % map_id))
			continue
		if seen.has(key):
			errors.append(error("level_duplicate", path, "重复关卡：%s" % key))
			continue
		seen[key] = true
		out.append(key)
	return out


static func _normalize_text(value: Variant) -> Variant:
	if value is Dictionary:
		var src: Dictionary = value
		var dst: Dictionary = {}
		var keys: Array = src.keys()
		keys.sort()
		for key: Variant in keys:
			dst[str(key)] = str(src[key])
		return dst
	return str(value)


static func _is_locale(text: String) -> bool:
	var parts: PackedStringArray = text.split("_")
	if parts.is_empty():
		return false
	var head: String = parts[0]
	if head.length() < 2 or head.length() > 3:
		return false
	for i: int in head.length():
		var ch: String = head[i]
		if ch < "a" or ch > "z":
			return false
	for index: int in range(1, parts.size()):
		var seg: String = parts[index]
		if seg.is_empty() or seg.length() > 8:
			return false
		for j: int in seg.length():
			var c: String = seg[j]
			if not ((c >= "a" and c <= "z") or (c >= "A" and c <= "Z") or (c >= "0" and c <= "9")):
				return false
	return true


static func _capped(errors: Array) -> Array:
	if errors.size() <= MAX_ERRORS:
		return errors
	var cut: Array = errors.slice(0, MAX_ERRORS)
	cut.append(error("errors_truncated", "", "另有 %d 条错误未列出" % (errors.size() - MAX_ERRORS)))
	return cut
