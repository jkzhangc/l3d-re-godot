extends RefCounted

## 物体库（编辑器左侧「物体」页的预设目录）
## ── 架构定位 ──
## 系统：创作工坊 / 数据 ｜ 层：纯静态目录
## 职责：把「实体类型 + 一组默认属性」封装成可拖拽的具名条目，供面板渲染与编辑器落盘。
## 依赖：map_doc.gd（ENTITY_SCHEMAS 是唯一属性白名单）。
## 约束：
##   - 只做预设，不新增实体类型：type 必须是 ENTITY_SCHEMAS 的键，props 只许出现该类型的 schema 键。
##   - 不碰文件系统、不建节点：返回纯字典，落盘由 map_editor_core 负责。
##   - 条目 id 稳定（写进门禁与后续工坊分享），不随界面文案变化。
## 调用方：
##   const OBJECT_LIBRARY = preload("res://script/creator/object_library.gd")
##   OBJECT_LIBRARY.entries() / .entry(id) / .make_entity(id, x, y, eid)

const MAP_DOC = preload("res://script/map/map_doc.gd")

## 条目：{id, type, label, hint, props}。顺序即面板顺序（常用在前）。
const ENTRIES: Array = [
	{
		"id": "spawn.common",
		"type": "spawn_zone",
		"label": "刷怪区 · 普通",
		"hint": "常规丧尸，按导演节奏补怪；默认 64×64 格区。",
		"props": {"zone_type": 0},
	},
	{
		"id": "spawn.special",
		"type": "spawn_zone",
		"label": "刷怪区 · 特感",
		"hint": "只出特殊感染者，搭配窄路口更明显。",
		"props": {"zone_type": 1},
	},
	{
		"id": "spawn.mixed",
		"type": "spawn_zone",
		"label": "刷怪区 · 兼容",
		"hint": "普通与特感都可能出，适合街区中央。",
		"props": {"zone_type": 2},
	},
	{
		"id": "spawn.ambient",
		"type": "spawn_zone",
		"label": "刷怪区 · 氛围",
		"hint": "小规模持续冒怪（上限 4、8~14 秒一波），不做尸潮。",
		"props": {
			"zone_type": 0,
			"max_spawns": 4,
			"ambient_budget": 4,
			"ambient_spawn_interval_min": 8.0,
			"ambient_spawn_interval_max": 14.0,
		},
	},
	{
		"id": "teleport.local",
		"type": "teleport",
		"label": "传送点 · 踏入即走",
		"hint": "踩到就传，目标默认指向本图，需要再选到达点。",
		"props": {"interaction_mode": 0, "interact_label": "前往"},
	},
	{
		"id": "teleport.interact",
		"type": "teleport",
		"label": "传送点 · 需交互",
		"hint": "要按功能键才走，适合门口/车辆。",
		"props": {"interaction_mode": 1, "interact_label": "上车"},
	},
]


## 全部条目（深拷贝，调用方可随意改）。
static func entries() -> Array:
	return ENTRIES.duplicate(true)


## 按条目 id 取一条；不存在返回空字典。
static func entry(object_id: String) -> Dictionary:
	for item: Variant in ENTRIES:
		var row: Dictionary = item
		if str(row.get("id", "")) == object_id:
			return row.duplicate(true)
	return {}


static func has(object_id: String) -> bool:
	return not entry(object_id).is_empty()


## 条目 id 列表，顺序与面板一致。
static func ids() -> Array:
	var out: Array = []
	for item: Variant in ENTRIES:
		out.append(str((item as Dictionary).get("id", "")))
	return out


## 只保留该类型 schema 认识的属性，并剔除越界值：面板不替文档校验兜底，但预设本身必须干净。
static func sanitized_props(object_id: String) -> Dictionary:
	var row: Dictionary = entry(object_id)
	if row.is_empty():
		return {}
	var type: String = str(row.get("type", ""))
	if not MAP_DOC.ENTITY_SCHEMAS.has(type):
		return {}
	var schema: Dictionary = MAP_DOC.ENTITY_SCHEMAS[type]
	var raw: Dictionary = row.get("props", {})
	var out: Dictionary = {}
	for key: Variant in raw.keys():
		if schema.has(str(key)):
			out[str(key)] = raw[key]
	return out


## 组装一条可交给 map_editor_core.add_entity() 的实体（未入表）。
## eid 由调用方给，避免目录持有全局计数器。
static func make_entity(object_id: String, x: int, y: int, eid: String) -> Dictionary:
	var row: Dictionary = entry(object_id)
	if row.is_empty():
		return {}
	var type: String = str(row.get("type", ""))
	var schema: Dictionary = MAP_DOC.ENTITY_SCHEMAS.get(type, {})
	if schema.is_empty():
		return {}
	var props: Dictionary = {}
	for key: Variant in schema.keys():
		var spec: Dictionary = schema[key]
		if spec.has("default"):
			props[str(key)] = _clone(spec["default"])
	var overrides: Dictionary = sanitized_props(object_id)
	for key2: Variant in overrides.keys():
		props[str(key2)] = _clone(overrides[key2])
	return {
		"eid": eid,
		"type": type,
		"x": x,
		"y": y,
		"parent": "actors",
		"props": props,
	}


## 该条目对应的实体类型（非法 id 返回空串）。
static func type_of(object_id: String) -> String:
	return str(entry(object_id).get("type", ""))


static func label_of(object_id: String) -> String:
	return str(entry(object_id).get("label", object_id))


static func hint_of(object_id: String) -> String:
	return str(entry(object_id).get("hint", ""))


## 按实体类型列出可用条目 id（面板按类型分组用）。
static func ids_of_type(type: String) -> Array:
	var out: Array = []
	for item: Variant in ENTRIES:
		var row: Dictionary = item
		if str(row.get("type", "")) == type:
			out.append(str(row.get("id", "")))
	return out


static func _clone(value: Variant) -> Variant:
	if value is Array:
		return (value as Array).duplicate(true)
	if value is Dictionary:
		return (value as Dictionary).duplicate(true)
	return value
