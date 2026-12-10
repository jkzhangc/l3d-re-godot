extends RefCounted

## `mod.json` 清单校验与规范化
## ── 架构定位 ──
## 系统：模组加载 ｜ 层：数据校验（RefCounted，无节点）
## 职责：校验 L1 清单的必填字段、类型、ID/版本/能力/路径/角色与内容交叉引用，
##       输出规范化副本与清单哈希（供指纹使用）。
## 依赖：mod_json（调用方负责解析）、mod_paths、canonical_json。
## 约束：作者标签 save_safe/cosmetic_only/multiplayer 只是提示，不产生安全或兼容豁免；
##       L2/L3 字段在此直接拒绝，不能靠清单自报获得执行能力。
## 调用方：
##   const MOD_MANIFEST = preload("res://script/mod/mod_manifest.gd")
##   var mv = MOD_MANIFEST.new()
##   if not mv.validate(doc): print(mv.errors())

const MOD_PATHS = preload("res://script/mod/mod_paths.gd")
const CANONICAL_JSON = preload("res://script/util/canonical_json.gd")

const SCHEMA_VERSION := 1
const MOD_API_VERSION := 1
const MAX_NAME_CHARS := 200
const MAX_DESCRIPTION_CHARS := 4000
const MAX_TAGS := 8
const MAX_TAG_CHARS := 32
const MAX_DEPS := 64
const MAX_FILES := 4096
const MAX_FILE_BYTES := 67108864
const MAX_OPTIONAL_TEXT := 512

const KNOWN_FIELDS := [
	"schema_version", "mod_api_version", "id", "name", "version", "author",
	"description", "type", "game_version", "required_capabilities", "tags",
	"dependencies", "load_after", "content", "files", "package", "patches",
	"entry", "permissions", "multiplayer", "save_safe", "save_compatibility",
	"cosmetic_only", "license", "homepage",
]

const TYPES := [
	"campaign", "map", "character", "weapon", "item", "enemy",
	"gameplay", "cosmetic", "language", "mixed",
]

## 首发只接受**地图文档层真的能构建**的能力。
## 注意：能力一旦列进 V1，作者就能在 mod.json 里声明它通过校验；因此这里必须与
## `MapDoc.SUPPORTED_ENTITY_TYPES` / 实体工厂保持一致。
## `entity.safe_door.v1` 与 `entity.bgs.v1` 目前只有名字、没有文档层 schema 与工厂，
## 留在这里会造成"清单能声明、地图里放不了"的假承诺，故先归入未开放。
const V1_CAPABILITIES := [
	"map.v1", "campaign.v1", "arrival_points.v1",
	"entity.teleport.v1", "entity.spawn_zone.v1",
]

## 方案中明确后置的能力：给出“尚未开放”而不是笼统的未知错误。
const DEFERRED_CAPABILITIES := [
	"entity.infinite_horde.v1", "entity.oil_barrel.v1", "entity.finale_trigger.v1",
	"entity.safe_door.v1", "entity.bgs.v1",
	"character.v1", "item.v1", "weapon.v1", "enemy.v1", "gameplay.v1",
	"story.v1", "safehouse_dialogue.v1", "language.v1", "patch.v1", "script.v1",
]

const CONTENT_KEYS := ["campaigns", "maps"]
const FILE_ROLES := ["runtime", "ui_preview"]

var _errors: Array[String] = []
var _manifest: Dictionary = {}
var _hash: String = ""
var _id: String = ""
var _id_re: RegEx
var _version_re: RegEx
var _sha_re: RegEx
var _locale_re: RegEx


func _init() -> void:
	_id_re = RegEx.new()
	_id_re.compile("^[a-z0-9_]+(\\.[a-z0-9_]+)*$")
	_version_re = RegEx.new()
	_version_re.compile("^[0-9]{1,4}\\.[0-9]{1,4}\\.[0-9]{1,4}$")
	_sha_re = RegEx.new()
	_sha_re.compile("^[0-9a-f]{64}$")
	_locale_re = RegEx.new()
	_locale_re.compile("^[a-z]{2,3}(_[A-Za-z0-9]{1,8})*$")


func errors() -> Array:
	return _errors.duplicate()


func is_ok() -> bool:
	return _errors.is_empty() and not _manifest.is_empty()


func manifest() -> Dictionary:
	return _manifest.duplicate(true)


func manifest_hash() -> String:
	return _hash


func mod_id() -> String:
	return _id


func content_files() -> Array:
	var out: Array = []
	var content: Dictionary = _manifest.get("content", {})
	for kind: String in CONTENT_KEYS:
		for path: Variant in content.get(kind, []):
			out.append(str(path))
	return out


## 校验并规范化。成功返回 true，失败原因见 errors()。
func validate(doc: Variant) -> bool:
	_errors.clear()
	_manifest = {}
	_hash = ""
	_id = ""
	if not (doc is Dictionary):
		return _fail("mod.json 顶层必须是对象")
	var m: Dictionary = doc
	for key: Variant in m.keys():
		if not KNOWN_FIELDS.has(str(key)):
			return _fail("未知字段：%s" % str(key))

	if not _int_is(m, "schema_version", SCHEMA_VERSION):
		return false
	if not _int_is(m, "mod_api_version", MOD_API_VERSION):
		return false

	var id: String = _required_string(m, "id", 64)
	if id.is_empty():
		return false
	if _id_re.search(id) == null:
		return _fail("id 必须为小写 author.mod_name：%s" % id)
	_id = id

	var version: String = _required_string(m, "version", 32)
	if version.is_empty():
		return false
	if _version_re.search(version) == null:
		return _fail("version 必须为 MAJOR.MINOR.PATCH：%s" % version)

	var mod_type: String = _required_string(m, "type", 32)
	if mod_type.is_empty():
		return false
	if not TYPES.has(mod_type):
		return _fail("type 非法：%s" % mod_type)

	if _required_string(m, "game_version", 64).is_empty():
		return false
	if _required_string(m, "author", 128).is_empty():
		return false
	if not _text_field(m, "name", MAX_NAME_CHARS):
		return false
	if not _text_field(m, "description", MAX_DESCRIPTION_CHARS):
		return false

	var caps: Array = _string_array(m.get("required_capabilities"), "required_capabilities", 32, 64)
	if not _errors.is_empty():
		return false
	if caps.is_empty():
		return _fail("required_capabilities 不能为空")
	for cap: Variant in caps:
		if DEFERRED_CAPABILITIES.has(str(cap)):
			return _fail("能力尚未开放：%s" % str(cap))
		if not V1_CAPABILITIES.has(str(cap)):
			return _fail("未知能力：%s" % str(cap))

	if m.has("tags"):
		var tags: Array = _string_array(m["tags"], "tags", MAX_TAG_CHARS, MAX_TAGS)
		if not _errors.is_empty():
			return false

	if m.has("dependencies") and not _validate_dependencies(m["dependencies"], id):
		return false
	if m.has("load_after") and not _validate_load_after(m["load_after"], id):
		return false

	# 后置能力字段一律拒绝，避免“写了就像能用”。
	if m.has("package"):
		return _fail("L2 内容包尚未开放，不能声明 package")
	if m.has("entry"):
		return _fail("L3 脚本入口尚未开放，不能声明 entry")
	if m.has("save_compatibility"):
		return _fail("save_compatibility 尚未定义，不能声明")
	if m.has("patches"):
		var patches: Variant = m["patches"]
		if not (patches is Array):
			return _fail("patches 必须是数组")
		if not (patches as Array).is_empty():
			return _fail("声明式补丁尚未开放")
	if m.has("permissions"):
		var perms: Variant = m["permissions"]
		if not (perms is Array):
			return _fail("permissions 必须是数组")
		if not (perms as Array).is_empty():
			return _fail("permissions 仅 L3 使用，L1 不能声明")

	if m.has("multiplayer"):
		if not _validate_multiplayer(m["multiplayer"]):
			return false
	for flag_key: String in ["save_safe", "cosmetic_only"]:
		if m.has(flag_key) and typeof(m[flag_key]) != TYPE_BOOL:
			return _fail("%s 必须是布尔值" % flag_key)
	for text_key: String in ["license", "homepage"]:
		if m.has(text_key):
			if typeof(m[text_key]) != TYPE_STRING:
				return _fail("%s 必须是字符串" % text_key)
			if str(m[text_key]).length() > MAX_OPTIONAL_TEXT:
				return _fail("%s 超过 %d 字符" % [text_key, MAX_OPTIONAL_TEXT])

	if not _validate_content_and_files(m):
		return false

	_manifest = _normalize(m)
	_hash = CANONICAL_JSON.hash_of(_manifest)
	return true


func _validate_dependencies(value: Variant, self_id: String) -> bool:
	if not (value is Array):
		return _fail("dependencies 必须是数组")
	var deps: Array = value
	if deps.size() > MAX_DEPS:
		return _fail("dependencies 超过 %d 项" % MAX_DEPS)
	var seen: Dictionary = {}
	for entry: Variant in deps:
		if not (entry is Dictionary):
			return _fail("dependencies 条目必须是对象")
		var dep: Dictionary = entry
		for key: Variant in dep.keys():
			if not ["id", "version", "optional"].has(str(key)):
				return _fail("dependencies 条目含未知字段：%s" % str(key))
		var dep_id: String = str(dep.get("id", ""))
		if dep_id.is_empty() or _id_re.search(dep_id) == null:
			return _fail("依赖 id 非法：%s" % dep_id)
		if dep_id == self_id:
			return _fail("模组不能依赖自身")
		if seen.has(dep_id):
			return _fail("依赖重复：%s" % dep_id)
		seen[dep_id] = true
		if str(dep.get("version", "")).is_empty():
			return _fail("依赖 %s 缺少 version" % dep_id)
		if dep.has("optional") and typeof(dep["optional"]) != TYPE_BOOL:
			return _fail("依赖 %s 的 optional 必须是布尔值" % dep_id)
	return true


func _validate_load_after(value: Variant, self_id: String) -> bool:
	if not (value is Array):
		return _fail("load_after 必须是数组")
	var seen: Dictionary = {}
	for entry: Variant in value:
		var dep_id: String = str(entry)
		if dep_id.is_empty() or _id_re.search(dep_id) == null:
			return _fail("load_after 含非法 id：%s" % dep_id)
		if dep_id == self_id:
			return _fail("load_after 不能包含自身")
		if seen.has(dep_id):
			return _fail("load_after 重复：%s" % dep_id)
		seen[dep_id] = true
	return true


func _validate_multiplayer(value: Variant) -> bool:
	if not (value is Dictionary):
		return _fail("multiplayer 必须是对象")
	var mp: Dictionary = value
	for key: Variant in mp.keys():
		if str(key) != "compatible":
			return _fail("multiplayer 含未知字段：%s" % str(key))
	if mp.has("compatible") and typeof(mp["compatible"]) != TYPE_BOOL:
		return _fail("multiplayer.compatible 必须是布尔值")
	return true


func _validate_content_and_files(m: Dictionary) -> bool:
	if not m.has("files") or not (m["files"] is Array):
		return _fail("files 必须是数组")
	var files: Array = m["files"]
	if files.is_empty():
		return _fail("files 不能为空")
	if files.size() > MAX_FILES:
		return _fail("files 超过 %d 项" % MAX_FILES)

	var declared: Dictionary = {}
	var case_keys: Dictionary = {}
	var role_by_path: Dictionary = {}
	var previews: Array = []
	for entry: Variant in files:
		if not (entry is Dictionary):
			return _fail("files 条目必须是对象")
		var f: Dictionary = entry
		for key: Variant in f.keys():
			if not ["path", "size", "sha256", "role"].has(str(key)):
				return _fail("files 条目含未知字段：%s" % str(key))
		var path: String = str(f.get("path", ""))
		var norm: Dictionary = MOD_PATHS.normalize(path)
		if not bool(norm.get("ok", false)):
			return _fail(str(norm.get("error", "路径非法")))
		if path == "mod.json":
			return _fail("mod.json 不能列入 files")
		if declared.has(path):
			return _fail("files 路径重复：%s" % path)
		var case_key: String = MOD_PATHS.case_key(path)
		if case_keys.has(case_key):
			return _fail("files 路径仅大小写不同：%s" % path)
		declared[path] = true
		case_keys[case_key] = true

		if typeof(f.get("size")) != TYPE_INT:
			return _fail("files 条目 size 必须是整数：%s" % path)
		var size: int = int(f["size"])
		if size < 0 or size > MAX_FILE_BYTES:
			return _fail("files 条目 size 越界：%s" % path)
		var sha: String = str(f.get("sha256", ""))
		if _sha_re.search(sha) == null:
			return _fail("files 条目 sha256 必须是 64 位小写十六进制：%s" % path)
		var role: String = str(f.get("role", ""))
		if not FILE_ROLES.has(role):
			return _fail("files 条目 role 非法：%s" % role)
		role_by_path[path] = role
		if role == "ui_preview":
			previews.append(path)

	if previews.size() != 1 or str(previews[0]) != "preview.png":
		return _fail("必须且只能声明一个 preview.png（role=ui_preview）")

	if not m.has("content") or not (m["content"] is Dictionary):
		return _fail("content 必须是对象")
	var content: Dictionary = m["content"]
	if content.is_empty():
		return _fail("content 不能为空")
	for key: Variant in content.keys():
		if not CONTENT_KEYS.has(str(key)):
			return _fail("content 含未开放类型：%s" % str(key))

	var referenced: Dictionary = {}
	for kind: String in CONTENT_KEYS:
		var list_value: Variant = content.get(kind, [])
		if not (list_value is Array):
			return _fail("content.%s 必须是数组" % kind)
		var list: Array = list_value
		if list.is_empty():
			return _fail("content.%s 不能为空数组" % kind)
		var expected_ext: String = ".l3dmap" if kind == "maps" else ".json"
		for path_value: Variant in list:
			if not (path_value is String):
				return _fail("content.%s 只能包含路径字符串" % kind)
			var path: String = str(path_value)
			if referenced.has(path):
				return _fail("content 引用重复：%s" % path)
			referenced[path] = true
			if not declared.has(path):
				return _fail("content 引用的文件未在 files 声明：%s" % path)
			if str(role_by_path.get(path, "")) != "runtime":
				return _fail("content 只能引用 role=runtime 的文件：%s" % path)
			if not path.ends_with(expected_ext):
				return _fail("content.%s 文件类型不匹配（需要 %s）：%s" % [kind, expected_ext, path])
	return true


func _normalize(m: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	out["schema_version"] = int(m.get("schema_version", SCHEMA_VERSION))
	out["mod_api_version"] = int(m.get("mod_api_version", MOD_API_VERSION))
	out["id"] = str(m["id"])
	out["version"] = str(m["version"])
	out["author"] = str(m["author"])
	out["type"] = str(m["type"])
	out["game_version"] = str(m["game_version"])
	out["name"] = _normalize_text(m["name"])
	out["description"] = _normalize_text(m["description"])
	out["required_capabilities"] = _sorted_strings(m["required_capabilities"])
	out["tags"] = _sorted_strings(m.get("tags", []))
	out["dependencies"] = _normalize_dependencies(m.get("dependencies", []))
	out["load_after"] = _sorted_strings(m.get("load_after", []))
	var content: Dictionary = m["content"]
	out["content"] = {
		"campaigns": _sorted_strings(content.get("campaigns", [])),
		"maps": _sorted_strings(content.get("maps", [])),
	}
	out["files"] = _normalize_files(m["files"])
	var mp: Dictionary = m.get("multiplayer", {})
	out["multiplayer"] = {"compatible": bool(mp.get("compatible", false))}
	out["save_safe"] = bool(m.get("save_safe", false))
	out["cosmetic_only"] = bool(m.get("cosmetic_only", false))
	out["license"] = str(m.get("license", ""))
	out["homepage"] = str(m.get("homepage", ""))
	return out


func _normalize_text(value: Variant) -> Variant:
	if value is Dictionary:
		var src: Dictionary = value
		var dst: Dictionary = {}
		for key: Variant in src.keys():
			dst[str(key)] = str(src[key])
		return dst
	return str(value)


func _normalize_dependencies(value: Array) -> Array:
	var out: Array = []
	for entry: Variant in value:
		var dep: Dictionary = entry
		out.append({
			"id": str(dep.get("id", "")),
			"version": str(dep.get("version", "")),
			"optional": bool(dep.get("optional", false)),
		})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["id"]) < str(b["id"]))
	return out


func _normalize_files(value: Array) -> Array:
	var out: Array = []
	for entry: Variant in value:
		var f: Dictionary = entry
		out.append({
			"path": str(f.get("path", "")),
			"size": int(f.get("size", 0)),
			"sha256": str(f.get("sha256", "")),
			"role": str(f.get("role", "")),
		})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["path"]) < str(b["path"]))
	return out


func _sorted_strings(value: Variant) -> Array:
	var out: Array = []
	if value is Array:
		for item: Variant in value:
			out.append(str(item))
	out.sort()
	return out


func _int_is(m: Dictionary, key: String, expected: int) -> bool:
	if typeof(m.get(key)) != TYPE_INT:
		return _fail("%s 必须是整数" % key)
	if int(m[key]) != expected:
		return _fail("%s 不匹配：需要 %d，实际 %d" % [key, expected, int(m[key])])
	return true


func _required_string(m: Dictionary, key: String, max_chars: int) -> String:
	if typeof(m.get(key)) != TYPE_STRING:
		_fail("%s 必须是字符串" % key)
		return ""
	var text: String = str(m[key])
	if text.is_empty():
		_fail("%s 不能为空" % key)
		return ""
	if text.length() > max_chars:
		_fail("%s 超过 %d 字符" % [key, max_chars])
		return ""
	return text


func _text_field(m: Dictionary, key: String, max_chars: int) -> bool:
	if not m.has(key):
		return _fail("缺少字段：%s" % key)
	var value: Variant = m[key]
	if value is String:
		var text: String = str(value)
		if text.strip_edges().is_empty():
			return _fail("%s 不能为空" % key)
		if text.length() > max_chars:
			return _fail("%s 超过 %d 字符" % [key, max_chars])
		return true
	if value is Dictionary:
		var table: Dictionary = value
		if table.is_empty():
			return _fail("%s 的语言表不能为空" % key)
		for locale: Variant in table.keys():
			if _locale_re.search(str(locale)) == null:
				return _fail("%s 含非法语言键：%s" % [key, str(locale)])
			if not (table[locale] is String):
				return _fail("%s.%s 必须是字符串" % [key, str(locale)])
			if str(table[locale]).strip_edges().is_empty():
				return _fail("%s.%s 不能为空" % [key, str(locale)])
			if str(table[locale]).length() > max_chars:
				return _fail("%s.%s 超过 %d 字符" % [key, str(locale), max_chars])
		return true
	return _fail("%s 必须是字符串或语言表" % key)


## 字符串数组校验；失败时写入 errors 并返回空数组。
func _string_array(value: Variant, label: String, max_chars: int, max_items: int) -> Array:
	var out: Array = []
	if not (value is Array):
		_fail("%s 必须是数组" % label)
		return out
	var items: Array = value
	if items.size() > max_items:
		_fail("%s 超过 %d 项" % [label, max_items])
		return out
	var seen: Dictionary = {}
	for item: Variant in items:
		if not (item is String):
			_fail("%s 只能包含字符串" % label)
			return []
		var text: String = str(item)
		if text.is_empty() or text.length() > max_chars:
			_fail("%s 含空值或超长项：%s" % [label, text])
			return []
		if seen.has(text):
			_fail("%s 重复：%s" % [label, text])
			return []
		seen[text] = true
		out.append(text)
	return out


func _fail(message: String) -> bool:
	if _errors.size() < 32:
		_errors.append(message)
	return false
