extends RefCounted

## 地图稳定身份 MapKey
## ── 架构定位 ──
## 系统：地图 / 模组 ｜ 层：数据访问（RefCounted，无节点）
## 职责：构造与解析两种地图键——
##   基础地图：`res://scene/maps/xxx.tscn`（源场景路径）
##   模组地图：`mod://<mod_id>/<map_id>`（存档/联机只认这个，不写安装目录）
## 约束：
##   - MapKey 只描述身份，不保证目标存在；解析成功 ≠ 可装载。
##   - 模组键只允许相对语义 ID，不含 `..`、盘符、反斜杠、冒号、空段。
##   - 基础键必须是 `.tscn`：运行时构建的 `.l3dmap` 没有源场景，不能冒充基础地图。
## 调用方：
##   const MAP_KEY = preload("res://script/map/map_key.gd")
##   var parsed: Dictionary = MAP_KEY.parse(key)

const MOD_SCHEME := "mod://"
const BASE_SCHEME := "res://"
const MOD_ID_MAX := 64
const LOCAL_ID_MAX := 64
const KEY_MAX := 255

const _MOD_ID_CHARS := "abcdefghijklmnopqrstuvwxyz0123456789_."
const _LOCAL_ID_CHARS := "abcdefghijklmnopqrstuvwxyz0123456789_.-"


## `mod://author.mod/map_local_id`
static func make_mod(mod_id: String, map_id: String) -> String:
	if not is_valid_mod_id(mod_id) or not is_valid_local_id(map_id):
		return ""
	return MOD_SCHEME + mod_id + "/" + map_id


## 解析键。返回 {ok, kind: "base"|"mod"|"", mod_id, map_id, path, reason}
static func parse(key: String) -> Dictionary:
	var out: Dictionary = {
		"ok": false, "kind": "", "mod_id": "", "map_id": "", "path": "", "reason": "",
	}
	if key.is_empty() or key.length() > KEY_MAX:
		out["reason"] = "空键或超过 %d 字符" % KEY_MAX
		return out
	if key.begins_with(MOD_SCHEME):
		var rest: String = key.substr(MOD_SCHEME.length())
		if rest.contains("\\") or rest.contains(":") or rest.contains(".."):
			out["reason"] = "模组键含非法字符"
			return out
		var slash: int = rest.find("/")
		if slash <= 0 or slash >= rest.length() - 1:
			out["reason"] = "模组键必须是 mod://<mod_id>/<map_id>"
			return out
		var mod_id: String = rest.substr(0, slash)
		var map_id: String = rest.substr(slash + 1)
		if not is_valid_mod_id(mod_id):
			out["reason"] = "模组 ID 不合法：%s" % mod_id
			return out
		if not is_valid_local_id(map_id):
			out["reason"] = "地图 ID 不合法：%s" % map_id
			return out
		out["ok"] = true
		out["kind"] = "mod"
		out["mod_id"] = mod_id
		out["map_id"] = map_id
		return out
	if key.begins_with(BASE_SCHEME):
		if key.contains("\\") or key.contains("..") or has_nul(key):
			out["reason"] = "基础路径含非法片段"
			return out
		if not key.ends_with(".tscn"):
			out["reason"] = "基础地图键必须是 .tscn"
			return out
		out["ok"] = true
		out["kind"] = "base"
		out["path"] = key
		return out
	out["reason"] = "未知键前缀：%s" % key.left(16)
	return out


static func is_valid(key: String) -> bool:
	return bool(parse(key).get("ok", false))


## 是否含 NUL 字符（U+0000）。
## ⚠ 不要用「反斜杠 u0000」这种转义字面量去判：GDScript 会把它编译成真正的 NUL，
##   引擎解析含 NUL 的串时会打 `Unicode parsing error … Unexpected NUL character`，
##   每次编译该脚本都刷 3 条，游戏还会弹报错界面。这里逐字符比码点，不构造 NUL 串。
static func has_nul(key: String) -> bool:
	for index: int in key.length():
		if key.unicode_at(index) == 0:
			return true
	return false


static func is_base(key: String) -> bool:
	return str(parse(key).get("kind", "")) == "base"


static func is_mod(key: String) -> bool:
	return str(parse(key).get("kind", "")) == "mod"


static func mod_id(key: String) -> String:
	return str(parse(key).get("mod_id", ""))


static func local_id(key: String) -> String:
	return str(parse(key).get("map_id", ""))


## `author.mod_name`：小写字母/数字/下划线/点，点不连续、不首尾。
static func is_valid_mod_id(text: String) -> bool:
	if text.is_empty() or text.length() > MOD_ID_MAX:
		return false
	if text.begins_with(".") or text.ends_with(".") or text.contains(".."):
		return false
	for i: int in text.length():
		if not _MOD_ID_CHARS.contains(text[i]):
			return false
	return true


## 模组地图本地 ID：小写字母/数字/下划线/点/连字符；不含层级分隔符。
static func is_valid_local_id(text: String) -> bool:
	if text.is_empty() or text.length() > LOCAL_ID_MAX:
		return false
	if text.begins_with(".") or text.begins_with("-") or text.ends_with(".") or text.ends_with("-"):
		return false
	for i: int in text.length():
		if not _LOCAL_ID_CHARS.contains(text[i]):
			return false
	return true
