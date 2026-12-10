extends RefCounted

## 战役目录（基础 .tres + 冻结模组战役）
## ── 架构定位 ──
## 系统：战役 ｜ 层：目录服务（RefCounted，无节点）
## 职责：把基础 `campaign_*.tres` 与冻结注册表里的模组战役合成一份稳定清单，
##       按 campaign_id（基础 "assault" / 模组 "<mod_id>:<local_id>"）解析实例。
## 依赖：campaign_data、mod_campaign；模组服务由调用方显式注入。
## 约束：
##   - 基础资源仍走原扫描/兜底；不为模组实例伪造 resource_path 或 .tres 路径。
##   - 只在服务 READY 时读取冻结注册表；SAFE_MODE/FAILED 自动退回纯基础。
##   - 目录结果缓存，服务状态或启用集合变化必须显式 invalidate()（启动期一次）。
## 调用方：
##   const CAMPAIGN_CATALOG = preload("res://script/campaign_catalog.gd")
##   CAMPAIGN_CATALOG.attach_service(mod_service)
##   for row in CAMPAIGN_CATALOG.entries(): print(row["campaign_id"])
##   var cd: CampaignData = CAMPAIGN_CATALOG.resolve("assault")

const CAMPAIGN_DATA = preload("res://script/campaign_data.gd")
const MOD_CAMPAIGN = preload("res://script/mod/mod_campaign.gd")

const SOURCE_BASE := "base"
const SOURCE_MOD := "mod"

static var _service: RefCounted = null
static var _rows: Array = []
static var _built: bool = false
static var _errors: Array[String] = []


## 注入/替换模组服务（null = 只看基础内容）。注入即失效缓存。
static func attach_service(service: RefCounted) -> void:
	_service = service
	invalidate()


## 是否已经接过服务（引导自检用：三处必须同时为真）。
static func has_service() -> bool:
	return _service != null


static func invalidate() -> void:
	_built = false
	_rows.clear()
	_errors.clear()


## [{campaign_id, campaign_name, index, source, mod_id, file, levels, campaign}]
static func entries() -> Array:
	_ensure_built()
	return _rows.duplicate(true)


static func campaigns() -> Array:
	_ensure_built()
	var out: Array = []
	for row_value: Variant in _rows:
		out.append((row_value as Dictionary).get("campaign"))
	return out


## 按稳定 campaign_id 解析；未知/类型不符返回 null。
static func resolve(campaign_id: String) -> Variant:
	if campaign_id.is_empty():
		return null
	_ensure_built()
	for row_value: Variant in _rows:
		var row: Dictionary = row_value
		if str(row.get("campaign_id", "")) == campaign_id:
			return row.get("campaign")
	return null


static func has(campaign_id: String) -> bool:
	return resolve(campaign_id) != null


static func errors() -> Array[String]:
	_ensure_built()
	return _errors.duplicate()


## 旧存档只存资源路径时的受控迁移入口：只认基础战役，模组路径不猜。
static func campaign_id_for_resource_path(resource_path: String) -> String:
	if resource_path.is_empty() or not resource_path.begins_with("res://"):
		return ""
	_ensure_built()
	for row_value: Variant in _rows:
		var row: Dictionary = row_value
		if str(row.get("source", "")) == SOURCE_BASE and str(row.get("file", "")) == resource_path:
			return str(row.get("campaign_id", ""))
	return ""


static func _ensure_built() -> void:
	if _built:
		return
	_built = true
	_rows.clear()
	_errors.clear()
	_build_base()
	_build_mod()
	_rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		## campaign_index=0 表示未标注，按既有约定排在已标注战役之后。
		var ia: int = _order_key(a)
		var ib: int = _order_key(b)
		if ia != ib:
			return ia < ib
		var ra: int = _source_rank(str(a.get("source", "")))
		var rb: int = _source_rank(str(b.get("source", "")))
		if ra != rb:
			return ra < rb
		return str(a.get("campaign_id", "")) < str(b.get("campaign_id", "")))


static func _build_base() -> void:
	for path: String in CAMPAIGN_DATA.campaign_resource_paths():
		if not ResourceLoader.exists(path):
			continue
		var res: Resource = load(path)
		if not (res is CampaignData):
			_errors.append("基础战役不是 CampaignData：%s" % path)
			continue
		var cd: CampaignData = res as CampaignData
		if cd.campaign_id.is_empty():
			_errors.append("基础战役缺少 campaign_id：%s" % path)
			continue
		if _index_of(cd.campaign_id) >= 0:
			_errors.append("基础战役 ID 重复：%s" % cd.campaign_id)
			continue
		_rows.append(_row_from(cd, SOURCE_BASE, "", path))


static func _build_mod() -> void:
	if _service == null:
		return
	if str(_service.call("state_name")) != "READY":
		return
	var registry_value: Variant = _service.call("registry")
	if not (registry_value is RefCounted):
		return
	var registry: RefCounted = registry_value
	for mod_id_value: Variant in _service.call("order"):
		var mod_id: String = str(mod_id_value)
		for id_value: Variant in registry.call("ids_of", "campaign"):
			var id: String = str(id_value)
			## 注册表已按命名空间校验；这里再做一次防御，避免未来目录串线。
			if not id.begins_with(mod_id + ":"):
				continue
			var value: Variant = registry.call("get_value", "campaign", id)
			if not (value is Dictionary):
				continue
			var cd2: Variant = MOD_CAMPAIGN.to_campaign_data(value as Dictionary)
			if cd2 == null:
				_errors.append("模组战役条目无法实例化：%s" % id)
				continue
			_rows.append(_row_from(cd2 as CampaignData, SOURCE_MOD, mod_id,
				str((value as Dictionary).get("file", ""))))


static func _row_from(cd: CampaignData, source: String, mod_id: String, file: String) -> Dictionary:
	return {
		"campaign_id": cd.campaign_id,
		"campaign_name": cd.campaign_name,
		"index": int(cd.campaign_index),
		"source": source,
		"mod_id": mod_id,
		"file": file,
		"levels": cd.level_scenes.duplicate(),
		"campaign": cd,
	}


static func _index_of(campaign_id: String) -> int:
	for i: int in _rows.size():
		if str((_rows[i] as Dictionary).get("campaign_id", "")) == campaign_id:
			return i
	return -1


static func _order_key(row: Dictionary) -> int:
	var index: int = int(row.get("index", 0))
	return 999999 if index <= 0 else index


static func _source_rank(source: String) -> int:
	return 0 if source == SOURCE_BASE else 1
