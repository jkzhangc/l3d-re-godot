extends RefCounted

## 冻结内容注册表（L1 纯数据）
## ── 架构定位 ──
## 系统：模组加载 ｜ 层：注册表（RefCounted，无节点）
## 职责：按模组事务登记地图/战役/机关等纯数据条目；检测 ID 冲突；冻结后只读；
##       提供规范化哈希，供会话指纹与存档门禁使用。
## 依赖：canonical_json。
## 约束：
##   - 只接受命名空间 ID（`<mod_id>:<local_id>`），基础内容不从这里注册，避免覆盖原版。
##   - 冻结后任何写入都返回 false，不做“先改再校验”；不存在热注册后门。
##   - 事务按模组回滚：abort 只撤销该模组本次登记的条目，不触碰他人已提交内容。
##   - 哈希只对已校验的逻辑数据计算，不序列化 Resource/Node/instance_id/临时路径。
## 调用方：
##   const MOD_REGISTRY = preload("res://script/mod/mod_registry.gd")
##   var reg = MOD_REGISTRY.new()
##   reg.begin_mod("a.b")
##   reg.register("campaign", "a.b:main", {...})
##   reg.commit_mod()
##   reg.freeze()  # -> true
##   reg.register(...)  # -> false

const CANONICAL_JSON = preload("res://script/util/canonical_json.gd")

enum State { BUILDING, READY, FAILED, SAFE_MODE }

const SCHEMA_VERSION := 1
const KINDS := [
	"campaign", "map", "entity", "story", "safehouse_dialogue", "ed_dialogue",
	"director_config", "drop_pool", "item", "weapon", "bullet", "character",
	"enemy_variant", "special_enemy", "skill", "patch",
]
const MAX_ENTRIES := 8192

var _state: int = State.BUILDING
var _entries: Dictionary = {}
var _journal: Array = []
var _active_mod: String = ""
var _errors: Array[String] = []
var _mod_status: Dictionary = {}
var _freeze_reason: String = ""


func state() -> int:
	return _state


func state_name() -> String:
	match _state:
		State.BUILDING:
			return "BUILDING"
		State.READY:
			return "READY"
		State.FAILED:
			return "FAILED"
		State.SAFE_MODE:
			return "SAFE_MODE"
		_:
			return "UNKNOWN"


func is_frozen() -> bool:
	return _state != State.BUILDING


func errors() -> Array[String]:
	return _errors.duplicate()


func mod_status() -> Dictionary:
	return _mod_status.duplicate(true)


func begin_mod(mod_id: String) -> bool:
	if is_frozen():
		_errors.append("注册表已冻结，拒绝开启事务：%s" % mod_id)
		return false
	if not _active_mod.is_empty():
		_errors.append("已有进行中的事务：%s" % _active_mod)
		return false
	if mod_id.is_empty():
		_errors.append("事务缺少模组 id")
		return false
	_active_mod = mod_id
	_journal.clear()
	return true


func register(kind: String, id: String, value: Variant) -> bool:
	if is_frozen():
		_errors.append("注册表已冻结，拒绝注册：%s/%s" % [kind, id])
		return false
	if _active_mod.is_empty():
		_errors.append("注册必须在模组事务内进行：%s/%s" % [kind, id])
		return false
	if not KINDS.has(kind):
		_errors.append("未知内容类型：%s" % kind)
		return false
	if not (value is Dictionary):
		_errors.append("L1 注册值必须是纯数据对象：%s/%s" % [kind, id])
		return false
	if not id.begins_with(_active_mod + ":"):
		_errors.append("内容 ID 必须带当前模组命名空间 %s：%s" % [_active_mod, id])
		return false
	if id.length() > 200:
		_errors.append("内容 ID 过长：%s" % id)
		return false
	if _count_entries() >= MAX_ENTRIES:
		_errors.append("注册条目超过上限 %d" % MAX_ENTRIES)
		return false

	if not _entries.has(kind):
		_entries[kind] = {}
	var bucket: Dictionary = _entries[kind]
	if bucket.has(id):
		_errors.append("内容 ID 冲突：%s/%s" % [kind, id])
		return false
	bucket[id] = {"mod_id": _active_mod, "value": (value as Dictionary).duplicate(true)}
	_journal.append({"kind": kind, "id": id})
	return true


## 提交当前事务；该模组状态记为 ok。
func commit_mod() -> bool:
	if _active_mod.is_empty():
		_errors.append("没有进行中的事务可提交")
		return false
	_mod_status[_active_mod] = "ok"
	_active_mod = ""
	_journal.clear()
	return true


## 回滚当前事务登记的条目（逆序删除，避免遗留半成品）。
func abort_mod(reason: String = "") -> void:
	if _active_mod.is_empty():
		return
	for index: int in range(_journal.size() - 1, -1, -1):
		var item: Dictionary = _journal[index]
		var kind: String = str(item["kind"])
		var id: String = str(item["id"])
		if _entries.has(kind):
			(_entries[kind] as Dictionary).erase(id)
	_mod_status[_active_mod] = "failed" if reason.is_empty() else "failed: " + reason
	_active_mod = ""
	_journal.clear()


func get_value(kind: String, id: String) -> Variant:
	if not _entries.has(kind):
		return null
	var bucket: Dictionary = _entries[kind]
	if not bucket.has(id):
		return null
	return ((bucket[id] as Dictionary).get("value", {}) as Dictionary).duplicate(true)


func has(kind: String, id: String) -> bool:
	return _entries.has(kind) and (_entries[kind] as Dictionary).has(id)


## 某类型的全部 id（已排序，便于确定性遍历）。
func ids_of(kind: String) -> Array[String]:
	var out: Array[String] = []
	if not _entries.has(kind):
		return out
	for id: Variant in (_entries[kind] as Dictionary).keys():
		out.append(str(id))
	out.sort()
	return out


func counts() -> Dictionary:
	var out: Dictionary = {}
	for kind: Variant in _entries.keys():
		out[str(kind)] = (_entries[str(kind)] as Dictionary).size()
	return out


func total_entries() -> int:
	return _count_entries()


## 冻结为 READY；成功返回 true。
func freeze() -> bool:
	if _state == State.READY:
		return true
	if _state != State.BUILDING:
		_errors.append("当前状态不可冻结：%s" % state_name())
		return false
	if not _active_mod.is_empty():
		_errors.append("仍有未提交事务：%s" % _active_mod)
		return false
	_state = State.READY
	_freeze_reason = ""
	return true


## 预检失败且无不可逆副作用时，显式降级为纯基础 SAFE_MODE。
func enter_safe_mode(reason: String) -> void:
	_entries.clear()
	_journal.clear()
	_active_mod = ""
	_mod_status.clear()
	_state = State.SAFE_MODE
	_freeze_reason = reason
	if not reason.is_empty():
		_errors.append(reason)


func fail(reason: String) -> void:
	_state = State.FAILED
	_freeze_reason = reason
	if not reason.is_empty():
		_errors.append(reason)


func freeze_reason() -> String:
	return _freeze_reason


## 只对已冻结内容计算；构建期调用返回空串。
func registry_hash() -> String:
	if _state == State.BUILDING:
		return ""
	var doc: Dictionary = {"schema_version": SCHEMA_VERSION, "content": {}}
	for kind: String in KINDS:
		if not _entries.has(kind):
			continue
		var bucket: Dictionary = _entries[kind]
		var rows: Array = []
		for id: String in ids_of(kind):
			rows.append({"id": id, "value": (bucket[id] as Dictionary)["value"]})
		(doc["content"] as Dictionary)[kind] = rows
	return CANONICAL_JSON.hash_of(doc)


func _count_entries() -> int:
	var total: int = 0
	for kind: Variant in _entries.keys():
		total += (_entries[str(kind)] as Dictionary).size()
	return total
