extends RefCounted

## 实体工厂（受控映射）
## ── 架构定位 ──
## 系统：创作工坊 / 地图 ｜ 层：装配（RefCounted，无节点宿主）
## 职责：把已通过 `MapDoc.validate()` 的实体数据映射为**已有玩法脚本**的节点，
##       只写 schema 白名单字段，返回**未入树**节点交给 MapDocBuilder。
## 依赖：map_doc.gd（schema 唯一真源）、director/spawn_zone.gd、director/teleport_point.gd。
## 约束：
##   - 不提供 generic `scene`/`props` 注入，不做反射式属性写入；type → 固定脚本。
##   - 不 `add_child` 到活动树、不跑作者代码；节点由调用方决定父级后再入树。
##   - 坐标一律 `MapDoc.cell_to_px()`（格中心），与出生点/入口用同一映射。
##   - 缺失属性取 schema 默认值；未知 type 直接失败，不静默跳过。
## 调用方：
##   const MAP_ENTITY_FACTORY = preload("res://script/map/map_entity_factory.gd")
##   var result: Dictionary = MAP_ENTITY_FACTORY.create(entity)

const MAP_DOC = preload("res://script/map/map_doc.gd")
## 玩法脚本**运行期**加载：teleport_point 经 vx_anim_sprite 间接引用 autoload `Global`，
## 解析期 preload 会在 autoload 注册前编译失败（无头工具必踩）。首次创建时缓存。
const SPAWN_ZONE_PATH := "res://script/director/spawn_zone.gd"
const TELEPORT_PATH := "res://script/director/teleport_point.gd"

static var _spawn_zone_script: Script = null
static var _teleport_script: Script = null


## 返回 {ok, node: Node|null, errors: [{code,path,message}]}
static func create(entity: Dictionary) -> Dictionary:
	var type: String = str(entity.get("type", ""))
	if not MAP_DOC.SUPPORTED_ENTITY_TYPES.has(type):
		return _fail("entity_unsupported", str(entity.get("eid", "")), "未开放实体类型：%s" % type)
	var eid: String = str(entity.get("eid", ""))
	if eid.is_empty():
		return _fail("entity_eid_invalid", "", "实体缺少 eid")
	var props: Dictionary = _merged_props(type, entity.get("props", {}))
	var node: Node2D = null
	match type:
		"spawn_zone":
			node = _make_spawn_zone(props)
		"teleport":
			node = _make_teleport(props)
		_:
			return _fail("entity_unsupported", eid, "未开放实体类型：%s" % type)
	if node == null:
		return _fail("entity_factory_failed", eid, "实体节点创建失败")
	node.name = eid
	node.position = MAP_DOC.cell_to_px(int(entity.get("x", 0)), int(entity.get("y", 0)))
	return {"ok": true, "node": node, "errors": []}


## schema 默认值 + 作者值（作者值已在 validate 阶段校验过类型与值域）。
static func _merged_props(type: String, props_value: Variant) -> Dictionary:
	var schema: Dictionary = MAP_DOC.ENTITY_SCHEMAS.get(type, {})
	var out: Dictionary = {}
	for key: Variant in schema.keys():
		var spec: Dictionary = schema[key]
		if spec.has("default"):
			out[str(key)] = spec["default"]
	if props_value is Dictionary:
		for key2: Variant in (props_value as Dictionary).keys():
			out[str(key2)] = (props_value as Dictionary)[key2]
	return out


static func _make_spawn_zone(props: Dictionary) -> Node2D:
	if _spawn_zone_script == null:
		_spawn_zone_script = load(SPAWN_ZONE_PATH) as Script
	if _spawn_zone_script == null:
		return null
	var zone: Node2D = _spawn_zone_script.new()
	var size_value: Array = props.get("zone_size", [64, 64])
	zone.set("zone_size", Vector2(float(size_value[0]), float(size_value[1])))
	zone.set("zone_type", int(props.get("zone_type", 0)))
	zone.set("enabled", bool(props.get("enabled", true)))
	zone.set("max_spawns", int(props.get("max_spawns", 5)))
	zone.set("ambient_budget", int(props.get("ambient_budget", 6)))
	zone.set("ambient_spawn_interval_min", float(props.get("ambient_spawn_interval_min", 8.0)))
	zone.set("ambient_spawn_interval_max", float(props.get("ambient_spawn_interval_max", 16.0)))
	zone.set("facing", int(props.get("facing", 0)))
	zone.set("random_facing", bool(props.get("random_facing", false)))
	return zone


static func _make_teleport(props: Dictionary) -> Node2D:
	if _teleport_script == null:
		_teleport_script = load(TELEPORT_PATH) as Script
	if _teleport_script == null:
		return null
	var point: Node2D = _teleport_script.new()
	point.set("target_scene", str(props.get("target_map_key", "")))
	point.set("target_arrival_id", str(props.get("target_arrival_id", "")))
	point.set("use_target_arrival_position", bool(props.get("use_target_arrival_position", false)))
	var pos_value: Array = props.get("target_position", [0, 0])
	point.set("target_arrival_position", Vector2(float(pos_value[0]), float(pos_value[1])))
	point.set("capture_checkpoint", bool(props.get("capture_checkpoint", true)))
	point.set("interaction_mode", int(props.get("interaction_mode", 0)))
	point.set("interact_label", str(props.get("interact_label", "前往")))
	## 本版不开放作者贴图引用：实体先作为"有提示文字的传送触发点"存在，
	## 外观目录（目录 ID → 行走图）随调色板 UI 一起开放；不要在这里写死 res:// 路径。
	point.set("animated", false)
	return point


static func _fail(code: String, path: String, message: String) -> Dictionary:
	return {"ok": false, "node": null, "errors": [MAP_DOC.error(code, path, message)]}
