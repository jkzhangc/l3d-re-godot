extends RefCounted

## 存档隔离策略（原版 / 模组）
## ── 架构定位 ──
## 系统：模组 / 存档 ｜ 层：策略（RefCounted，纯静态）
## 职责：决定本次会话的存档目录与槽位路径，产出存档里的 `mod_state`，
##       并在模组档案下切换成就落盘路径。
## 依赖：ModService（外部注入，未注入 = 原版）、achievements.gd。
## 约束：
##   - **未注入服务时一律按原版**：不猜目录、不读 `user://mods`。
##   - 目录分离是硬边界：原版只写 `user://saves/`，模组只写 `user://saves/modded/`；
##     两者槽位号相同也互不覆盖。
##   - `gameplay_modded` 是单调标记：一旦写入存档就永久为真，不因后续禁用模组而清除。
##   - 这里只负责"哪里存"，不负责"能不能读"；读档校验见 `script/save_gate.gd`。
## 调用方：
##   const MOD_SAVE_POLICY = preload("res://script/mod/mod_save_policy.gd")
##   MOD_SAVE_POLICY.attach_service(mod_service)
##   var dir: String = MOD_SAVE_POLICY.save_dir()

const BASE_DIR := "user://saves/"
const MODDED_DIR := "user://saves/modded/"
const SLOT_COUNT: int = 20
const MOD_STATE_SCHEMA: int = 1
const PROFILE_BASE := "base"
const PROFILE_MODDED := "modded"
const ACHIEVEMENTS_SCRIPT := "res://script/achievements.gd"

static var _service: RefCounted = null


## 注入/替换模组服务（null = 回到原版档案）。
## 注入即同步成就落盘路径：模组档案不写原版成就文件。
static func attach_service(service: RefCounted) -> void:
	_service = service
	_sync_achievements()


## 当前是否处于模组档案。只看服务自报的 `is_gameplay_modded()`，不信任作者自报的 cosmetic。
static func is_modded() -> bool:
	if _service == null or not _service.has_method("is_gameplay_modded"):
		return false
	return bool(_service.call("is_gameplay_modded"))


static func profile_name() -> String:
	return PROFILE_MODDED if is_modded() else PROFILE_BASE


static func save_dir() -> String:
	return MODDED_DIR if is_modded() else BASE_DIR


static func slot_path(idx: int) -> String:
	return save_dir() + "slot_%02d.json" % clampi(idx, 0, SLOT_COUNT - 1)


static func bak_path(idx: int) -> String:
	return slot_path(idx) + ".bak"


## 只创建当前档案目录；返回是否可用。
static func ensure_dir() -> bool:
	var dir: String = save_dir()
	if DirAccess.dir_exists_absolute(dir):
		return true
	return DirAccess.make_dir_recursive_absolute(dir) == OK


static func fingerprint() -> String:
	if _service == null or not _service.has_method("fingerprint"):
		return ""
	return str(_service.call("fingerprint"))


## 存档里 `mod_state` 的唯一构造入口。
## 原版档案不写指纹（没有服务可复算），只写 `gameplay_modded=false` + 空列表。
static func mod_state() -> Dictionary:
	var modded: bool = is_modded()
	var mods: Array = []
	if modded:
		for id_value: Variant in order():
			var mod_id: String = str(id_value)
			var entry: Dictionary = {}
			if _service != null and _service.has_method("entry"):
				var value: Variant = _service.call("entry", mod_id)
				if value is Dictionary:
					entry = value as Dictionary
			mods.append({
				"id": mod_id,
				"version": str(entry.get("version", "")),
				"hash": str(entry.get("sha256", "")),
			})
	return {
		"schema_version": MOD_STATE_SCHEMA,
		"fingerprint": fingerprint() if modded else "",
		"gameplay_modded": modded,
		"mods": mods,
	}


static func order() -> Array:
	if _service == null or not _service.has_method("order"):
		return []
	var value: Variant = _service.call("order")
	return (value as Array).duplicate() if value is Array else []


## 冻结注册表里是否登记了某类内容（仅模组命名空间）。
static func has_content(kind: String, id: String) -> bool:
	if _service == null or not _service.has_method("has_content"):
		return false
	return bool(_service.call("has_content", kind, id))


## 模组地图 id 是否已登记：`<mod_id>:<map_id>`。
static func has_map(mod_id: String, map_id: String) -> bool:
	if mod_id.is_empty() or map_id.is_empty():
		return false
	return has_content("map", "%s:%s" % [mod_id, map_id])


static func has_campaign(campaign_id: String) -> bool:
	if campaign_id.is_empty():
		return false
	return has_content("campaign", campaign_id)


## 成就隔离：模组档案写独立文件，禁用/解绑后恢复原版路径并重读。
## 运行期加载：achievements.gd 引用 Global/Players，不能在纯静态预加载链里编译。
static func _sync_achievements() -> void:
	var script: Script = load(ACHIEVEMENTS_SCRIPT) as Script
	if script == null:
		return
	script.set_profile(is_modded())
