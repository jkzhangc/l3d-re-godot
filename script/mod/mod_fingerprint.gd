extends RefCounted

## 会话指纹（联机一致性 / 存档门禁）
## ── 架构定位 ──
## 系统：模组加载 ｜ 层：纯函数（RefCounted，无状态）
## 职责：按方案 §3.11 的固定字段集计算完整 SHA-256 会话指纹，并校验字段完整性。
## 依赖：canonical_json。
## 约束：
##   - 模组数组保持「冻结后的最终有效顺序」，绝不排序：补丁/覆盖顺序不同必须不同指纹。
##   - 判定只用完整 64 位；short() 仅用于 UI 展示，不能参与相等比较。
##   - 任一字段缺失或哈希格式不对即拒绝计算，不用默认值兜底掩盖不一致。
## 调用方：
##   const MOD_FINGERPRINT = preload("res://script/mod/mod_fingerprint.gd")
##   var f = MOD_FINGERPRINT.compute({...})  # -> {ok, fingerprint, short, errors}

const CANONICAL_JSON = preload("res://script/util/canonical_json.gd")

const REQUIRED_STRING_FIELDS := [
	"base_content_version", "mod_api_version", "manifest_schema_version",
	"map_schema_version", "save_schema_version",
]
const MAX_MODS := 512
const MAX_TEXT := 64
const MAX_ID := 64


## parts: 见文件头；返回 {ok, fingerprint, short, errors}
static func compute(parts: Dictionary) -> Dictionary:
	var errors: Array[String] = []
	var doc: Dictionary = {}

	for field: String in REQUIRED_STRING_FIELDS:
		if not parts.has(field):
			errors.append("缺少字段：%s" % field)
			continue
		var raw: Variant = parts[field]
		if not (raw is String or raw is int):
			errors.append("%s 必须是字符串或整数" % field)
			continue
		var text: String = str(raw)
		if text.is_empty() or text.length() > MAX_TEXT:
			errors.append("%s 为空或过长" % field)
			continue
		doc[field] = text

	var catalog: Variant = parts.get("tile_catalog", null)
	if not (catalog is Dictionary):
		errors.append("缺少 tile_catalog")
	else:
		var cat: Dictionary = catalog
		var catalog_id: String = str(cat.get("catalog_id", ""))
		var catalog_version: String = str(cat.get("catalog_version", ""))
		var catalog_hash: String = str(cat.get("catalog_hash", ""))
		if catalog_id.is_empty() or catalog_id.length() > MAX_ID:
			errors.append("tile_catalog.catalog_id 非法")
		if catalog_version.is_empty() or catalog_version.length() > MAX_TEXT:
			errors.append("tile_catalog.catalog_version 非法")
		if not is_sha256(catalog_hash):
			errors.append("tile_catalog.catalog_hash 必须是 64 位小写十六进制")
		doc["tile_catalog"] = {
			"catalog_id": catalog_id,
			"catalog_version": catalog_version,
			"catalog_hash": catalog_hash,
		}

	for field2: String in ["local_overrides_hash", "effective_registry_hash"]:
		var value: String = str(parts.get(field2, ""))
		if not is_sha256(value):
			errors.append("%s 必须是 64 位小写十六进制（无覆盖时也要给出规范空值哈希）" % field2)
		doc[field2] = value

	var mods_value: Variant = parts.get("effective_mods_in_final_load_order", null)
	if not (mods_value is Array):
		errors.append("缺少 effective_mods_in_final_load_order")
	else:
		var mods: Array = mods_value
		if mods.size() > MAX_MODS:
			errors.append("模组数量超过 %d" % MAX_MODS)
		var rows: Array = []
		var seen: Dictionary = {}
		for index: int in mods.size():
			var item: Variant = mods[index]
			if not (item is Dictionary):
				errors.append("第 %d 个模组条目不是对象" % index)
				continue
			var row: Dictionary = item
			var id: String = str(row.get("id", ""))
			var version: String = str(row.get("version", ""))
			var files_hash: String = str(row.get("runtime_files_hash", ""))
			if id.is_empty() or id.length() > MAX_ID:
				errors.append("第 %d 个模组 id 非法" % index)
			if seen.has(id):
				errors.append("模组重复：%s" % id)
			seen[id] = true
			if version.is_empty() or version.length() > MAX_TEXT:
				errors.append("模组 %s 的 version 非法" % id)
			if not is_sha256(files_hash):
				errors.append("模组 %s 的 runtime_files_hash 非法" % id)
			rows.append({"id": id, "version": version, "runtime_files_hash": files_hash})
		doc["effective_mods_in_final_load_order"] = rows

	if not errors.is_empty():
		return {"ok": false, "fingerprint": "", "short": "", "errors": errors}
	return {
		"ok": true,
		"fingerprint": CANONICAL_JSON.hash_of(doc),
		"short": CANONICAL_JSON.hash_of(doc).substr(0, 8),
		"errors": [],
	}


## 无本地覆盖时的规范空值哈希（不是空串）。
static func empty_overrides_hash() -> String:
	return CANONICAL_JSON.hash_of({"schema_version": 1, "overrides": []})


## 只对已排序的「路径 → 哈希」清单计算运行时文件哈希，路径用规范化分隔符。
## manifest_hash 参与计算：清单语义（依赖、能力、内容映射）也是运行时内容的一部分。
static func runtime_files_hash(file_hashes: Dictionary, manifest_hash: String = "") -> String:
	var paths: Array = file_hashes.keys()
	paths.sort_custom(func(a: Variant, b: Variant) -> bool: return str(a) < str(b))
	var rows: Array = []
	for path: Variant in paths:
		rows.append({"path": str(path), "sha256": str(file_hashes[path])})
	var payload: Dictionary = {"files": rows}
	if not manifest_hash.is_empty():
		payload["manifest_hash"] = manifest_hash
	return CANONICAL_JSON.hash_of(payload)


static func is_sha256(text: String) -> bool:
	if text.length() != 64:
		return false
	for index: int in text.length():
		var code: int = text.unicode_at(index)
		var is_digit: bool = code >= 48 and code <= 57
		var is_lower_hex: bool = code >= 97 and code <= 102
		if not is_digit and not is_lower_hex:
			return false
	return true


## 仅用于 UI；参与任何相等判断都是错误的。
static func short(fingerprint: String) -> String:
	return fingerprint.substr(0, 8)
