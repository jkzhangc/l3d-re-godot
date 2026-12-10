extends RefCounted

## 创作工坊 战役模型（多图顺序 + 跨图引用校验 + 发布输入）
## ── 架构定位 ──
## 系统：创作工坊 / 战役 ｜ 层：编辑模型（RefCounted，无节点）
## 职责：把项目目录里的若干 `.l3dmap` 按顺序组成一个战役，校验跨图引用，
##       再组装成 `mod_publisher.build/publish` 的输入。
## 依赖：map_doc、map_key、mod_publisher。
## 约束：
##   - 关卡只有顺序一个可变属性；地图 id / 尺寸 / 文档内容仍以文件为准。
##   - 每次校验/发布都**重新读盘**，不信任加入时的快照——编辑器保存后要立刻生效。
##   - 跨图传送：目标 `mod://` 必须是本战役内的图，非空 `target_arrival_id`
##     必须在目标图的 arrival_points 里精确存在（与 `mod_content_loader` 同口径）。
##   - 失败一律返回结构化错误，不静默丢关卡、不自动改顺序。
## 调用方：
##   const CAMPAIGN_CORE = preload("res://script/creator/campaign_core.gd")
##   var core = CAMPAIGN_CORE.new()
##   core.add_map("user://creator/maps/a.l3dmap")
##   var check: Dictionary = core.validate()

const MAP_DOC = preload("res://script/map/map_doc.gd")
const MAP_KEY = preload("res://script/map/map_key.gd")
const PUBLISHER = preload("res://script/creator/mod_publisher.gd")

const MAX_LEVELS := 64
const MAX_ERRORS := 24

## 战役元数据（发布面板可覆盖）。
var campaign_local: String = "campaign"
var campaign_name: String = ""
var campaign_description: String = ""
var campaign_index: int = 0
## 由第一张加入的图推导；后续图的命名空间必须一致。
var mod_id: String = ""

## levels[i] = {path, local_id, doc, name, w, h}
var levels: Array = []


func clear() -> void:
	levels.clear()
	mod_id = ""
	campaign_name = ""
	campaign_description = ""
	campaign_index = 0


func level_count() -> int:
	return levels.size()


## 加入一张地图。成功返回 {ok, level_index, local_id, errors}。
func add_map(path: String) -> Dictionary:
	if levels.size() >= MAX_LEVELS:
		return _fail([MAP_DOC.error("campaign_full", "levels", "关卡数超过 %d" % MAX_LEVELS)])
	var loaded: Dictionary = _load_doc(path, "", "")
	if not bool(loaded.get("ok", false)):
		return _fail(loaded.get("errors", []))
	var doc: Dictionary = loaded["doc"]
	var parts: PackedStringArray = str(doc.get("id", "")).split(":", true, 1)
	if parts.size() != 2:
		return _fail([MAP_DOC.error("map_id_invalid", "id", "地图文档 id 不是 <mod_id>:<local_id>")])
	var doc_mod: String = parts[0]
	var doc_local: String = parts[1]
	if mod_id.is_empty():
		mod_id = doc_mod
	elif doc_mod != mod_id:
		return _fail([MAP_DOC.error("id_mod_mismatch", "id",
			"地图命名空间 %s 与战役模组 %s 不一致" % [doc_mod, mod_id])])
	for index: int in levels.size():
		if str((levels[index] as Dictionary).get("local_id", "")) == doc_local:
			return _fail([MAP_DOC.error("level_duplicate", "levels",
				"地图 ID 重复：%s" % doc_local)])
	var size: Dictionary = doc.get("size", {})
	levels.append({
		"path": path,
		"local_id": doc_local,
		"doc": doc,
		"name": str(doc.get("name", doc_local)),
		"w": int(size.get("w", 0)),
		"h": int(size.get("h", 0)),
	})
	if campaign_name.strip_edges().is_empty():
		campaign_name = str(doc.get("name", doc_local))
	return {"ok": true, "level_index": levels.size() - 1, "local_id": doc_local, "errors": []}


func remove_level(index: int) -> bool:
	if index < 0 or index >= levels.size():
		return false
	levels.remove_at(index)
	return true


## 上移（delta=-1）/下移（delta=+1）。越界返回 false，不动顺序。
func move_level(index: int, delta: int) -> bool:
	var target: int = index + delta
	if index < 0 or index >= levels.size() or target < 0 or target >= levels.size():
		return false
	var moved: Variant = levels[index]
	levels[index] = levels[target]
	levels[target] = moved
	return true


## 把 `from` 处的关卡移动到**最终下标** `to`（拖拽排序用）。
## 语义是「移动后它正好在 to 位」：`[A,B,C]` 的 0→2 得到 `[B,C,A]`。
## 越界或原地返回 false 且不改顺序。
func move_level_to(from_index: int, to_index: int) -> bool:
	if from_index < 0 or from_index >= levels.size():
		return false
	if to_index < 0 or to_index >= levels.size() or to_index == from_index:
		return false
	var slot: int = to_index + (1 if to_index > from_index else 0)
	return move_level_to_slot(from_index, slot)


## 把 `from` 处的关卡插入到**间隙** `slot`（0..size，0=最前，size=最后）。
## 拖拽落点用「落在某行上半/下半」换算出间隙，比直接算最终下标不容易错：
## 移除元素后，`from < slot` 的目标位置要左移一位。
func move_level_to_slot(from_index: int, slot: int) -> bool:
	var count: int = levels.size()
	if from_index < 0 or from_index >= count:
		return false
	if slot < 0 or slot > count:
		return false
	var insert_at: int = slot - (1 if from_index < slot else 0)
	if insert_at == from_index:
		return false
	var item: Variant = levels[from_index]
	levels.remove_at(from_index)
	levels.insert(insert_at, item)
	return true


## 关卡列表（副本，给 UI / 门禁读）。
func level_rows() -> Array:
	var out: Array = []
	for index: int in levels.size():
		var level: Dictionary = levels[index]
		var stats: Dictionary = _entity_stats(level.get("doc", {}))
		out.append({
			"index": index,
			"path": str(level.get("path", "")),
			"local_id": str(level.get("local_id", "")),
			"name": str(level.get("name", "")),
			"w": int(level.get("w", 0)),
			"h": int(level.get("h", 0)),
			## 实体统计：作者排关卡顺序时要能看出节奏（刷怪区多 = 强）。
			"entities": int(stats.get("total", 0)),
			"spawn_zones": int(stats.get("spawn_zone", 0)),
			"teleports": int(stats.get("teleport", 0)),
		})
	return out


## 从地图文档统计实体数（按 type 分类 + 总数）。
## 只读文档里的 `entities` 数组，不建节点、不查目录，成本与实体数线性相关。
func _entity_stats(doc_value: Variant) -> Dictionary:
	var out: Dictionary = {"total": 0, "spawn_zone": 0, "teleport": 0}
	if not (doc_value is Dictionary):
		return out
	var entities: Variant = (doc_value as Dictionary).get("entities", [])
	if not (entities is Array):
		return out
	out["total"] = (entities as Array).size()
	for item: Variant in (entities as Array):
		if not (item is Dictionary):
			continue
		var type: String = str((item as Dictionary).get("type", ""))
		if out.has(type):
			out[type] = int(out[type]) + 1
	return out


## 完整校验。返回 {ok, errors, warnings, levels}。
## 每次重新读盘：编辑器保存后不用手动"刷新关卡"。
func validate() -> Dictionary:
	var errors: Array = []
	var warnings: Array = []
	if levels.is_empty():
		errors.append(MAP_DOC.error("levels_empty", "levels", "战役至少需要一张地图"))
		return {"ok": false, "errors": errors, "warnings": warnings, "levels": level_rows()}
	if not MAP_KEY.is_valid_mod_id(mod_id):
		errors.append(MAP_DOC.error("mod_id_invalid", "mod_id", "模组 ID 不合法：%s" % mod_id))
	if not MAP_KEY.is_valid_local_id(campaign_local):
		errors.append(MAP_DOC.error("campaign_id_invalid", "campaign.local_id",
			"战役 ID 不合法：%s" % campaign_local))
	if campaign_name.strip_edges().is_empty():
		errors.append(MAP_DOC.error("campaign_name_empty", "campaign.name", "战役名不能为空"))

	var arrivals_by_map: Dictionary = {}
	var seen: Dictionary = {}
	for index: int in levels.size():
		var level: Dictionary = levels[index]
		var path: String = str(level.get("path", ""))
		var local_id: String = str(level.get("local_id", ""))
		var loaded: Dictionary = _load_doc(path, mod_id, local_id)
		if not bool(loaded.get("ok", false)):
			for item: Variant in loaded.get("errors", []):
				errors.append(_prefix_error(item, "levels[%d]" % index))
			continue
		var doc: Dictionary = loaded["doc"]
		var size: Dictionary = doc.get("size", {})
		level["doc"] = doc
		level["name"] = str(doc.get("name", local_id))
		level["w"] = int(size.get("w", 0))
		level["h"] = int(size.get("h", 0))
		levels[index] = level
		var arrivals: Dictionary = {}
		for arrival_value: Variant in doc.get("arrival_points", []):
			arrivals[str((arrival_value as Dictionary).get("arrival_id", ""))] = true
		arrivals_by_map[local_id] = arrivals
		if seen.has(local_id):
			errors.append(MAP_DOC.error("level_duplicate", "levels[%d]" % index, "地图 ID 重复：%s" % local_id))
		seen[local_id] = true

	## 跨图引用只在「所有图都读成功」时才有意义；缺图的报错已经给了。
	for index2: int in levels.size():
		var level2: Dictionary = levels[index2]
		var doc2_value: Variant = level2.get("doc", null)
		if not (doc2_value is Dictionary):
			continue
		var local2: String = str(level2.get("local_id", ""))
		for entity_value: Variant in (doc2_value as Dictionary).get("entities", []):
			var entity: Dictionary = entity_value
			if str(entity.get("type", "")) != "teleport":
				continue
			var props: Dictionary = entity.get("props", {})
			var target: String = str(props.get("target_map_key", ""))
			var parsed: Dictionary = MAP_KEY.parse(target)
			if not bool(parsed.get("ok", false)) or str(parsed.get("kind", "")) != "mod":
				continue      ## 基础地图目标不要求随包；格式由 map_doc 校验
			var target_map: String = str(parsed.get("map_id", ""))
			var where: String = "levels[%d].%s" % [index2, str(entity.get("eid", "teleport"))]
			if not seen.has(target_map):
				errors.append(MAP_DOC.error("teleport_target_missing", where,
					"传送目标地图不在战役中：%s" % target_map))
				continue
			var arrival_id: String = str(props.get("target_arrival_id", ""))
			if arrival_id.is_empty():
				continue
			if not (arrivals_by_map.get(target_map, {}) as Dictionary).has(arrival_id):
				errors.append(MAP_DOC.error("teleport_arrival_missing", where,
					"目标入口不存在：%s#%s" % [target_map, arrival_id]))
		## 首关没有到达锚点不阻断，但提示作者：从标题进战役会落在出生点。
		if index2 == 0 and (doc2_value as Dictionary).get("arrival_points", []).is_empty():
			warnings.append("首关 %s 没有到达锚点，战役入口会使用出生点" % local2)

	return {
		"ok": errors.is_empty(),
		"errors": _capped(errors),
		"warnings": warnings,
		"levels": level_rows(),
		"completion": completion_report(),
	}


## 组装发布输入（不打包）。`meta` 可覆盖 mod_name/version/author/description。
func to_publish_input(meta: Dictionary = {}) -> Dictionary:
	var maps: Array = []
	var level_ids: Array = []
	for level_value: Variant in levels:
		var level: Dictionary = level_value
		var doc_value: Variant = level.get("doc", {})
		maps.append({"local_id": str(level.get("local_id", "")), "doc": doc_value})
		level_ids.append(str(level.get("local_id", "")))
	var description: String = str(meta.get("description", campaign_description)).strip_edges()
	return {
		"mod_id": mod_id,
		"mod_name": str(meta.get("mod_name", campaign_name)),
		"version": str(meta.get("version", "1.0.0")),
		"author": str(meta.get("author", "")),
		"description": description,
		"campaign": {
			"local_id": campaign_local,
			"name": campaign_name,
			"description": description,
			"index": campaign_index,
		},
		"maps": maps,
		"levels": level_ids,
	}


## 校验 → 打包并安装（写入 pending）。返回 publisher 结果，失败时带 `errors`。
## 末关没有可打通的完成路径时**默认阻断**发布，避免把打不通的战役当成品发出去；
## `opts.allow_playable_draft=true` 放行（只记 warning），用于确实只想先试玩的草稿。
func publish(meta: Dictionary = {}, opts: Dictionary = {}) -> Dictionary:
	var check: Dictionary = validate()
	if not bool(check.get("ok", false)):
		return {"ok": false, "errors": check.get("errors", []), "warnings": check.get("warnings", [])}
	var completion: Dictionary = check.get("completion", completion_report())
	if not bool(completion.get("complete", false)) and not bool(opts.get("allow_playable_draft", false)):
		var errors: Array = (completion.get("errors", []) as Array).duplicate()
		return {
			"ok": false,
			"errors": errors,
			"warnings": check.get("warnings", []),
			"completion": completion,
		}
	return PUBLISHER.new().publish(to_publish_input(meta), opts)


## ── 末关「能不能打通」的静态评估 ─────────────────────
##
## 首发只开放 `spawn_zone` / `teleport`，**没有**终局/撤离实体，所以这里不假装能验证结局演出。
## 能判定的是「当前能力下存在离开战役的路线」：
##
##   1. 末关必须有**非本图**的传送点（`target_map_key` 指向别的图或基础地图）。
##      原地传送回本图不算出口 —— 战斗战役能"完"，是因为能离开。
##   2. 出口必须**可达**：从出生点沿 `ground` 层已绘制格做 4 邻接洪泛，
##      要能走到某个出口格；隔一道墙的出口等于没有出口。
##   3. 口径只到「能离开」：不校验演出、结算与奖励事务，也不检查图块自身碰撞位（保守近似）。
##
## 返回 {complete, kind, exit_level, exit_eid, warnings, errors}；
## kind ∈ {"none", "unreachable", "ok"}。
func completion_report() -> Dictionary:
	var result: Dictionary = {
		"complete": false, "kind": "none", "exit_level": "", "exit_eid": "",
		"warnings": [], "errors": [],
	}
	if levels.is_empty():
		return result
	var by_local: Dictionary = {}
	for level_value: Variant in levels:
		var level: Dictionary = level_value
		by_local[str(level.get("local_id", ""))] = level
	var last_local: String = str((levels[levels.size() - 1] as Dictionary).get("local_id", ""))
	if not by_local.has(last_local):
		result["kind"] = "unreachable"
		result["errors"].append(MAP_DOC.error("finale_level_missing", "levels",
			"末关 %s 无法解析" % last_local))
		return result
	var exit: Dictionary = _find_reachable_exit(by_local[last_local])
	if bool(exit.get("ok", false)):
		result["complete"] = true
		result["kind"] = "ok"
		result["exit_level"] = last_local
		result["exit_eid"] = str(exit.get("eid", ""))
		return result
	result["kind"] = "unreachable"
	result["errors"].append(MAP_DOC.error("finale_no_exit", "levels",
		"末关 %s 没有可打通的完成路径：%s" % [last_local, str(exit.get("reason", ""))]))
	return result


func _find_reachable_exit(level: Dictionary) -> Dictionary:
	var doc_value: Variant = level.get("doc", null)
	if not (doc_value is Dictionary):
		return {"ok": false, "reason": "地图文档缺失"}
	var doc: Dictionary = doc_value
	var local_id: String = str(level.get("local_id", ""))
	var own_key: String = "mod://%s/%s" % [mod_id, local_id]
	## 只收「真正离开本图」的传送点；原地传送不算出口。
	var exits: Dictionary = {}
	for entity_value: Variant in doc.get("entities", []):
		var entity: Dictionary = entity_value
		if str(entity.get("type", "")) != "teleport":
			continue
		var props: Dictionary = entity.get("props", {})
		var target: String = str(props.get("target_map_key", ""))
		if target.is_empty() or target == own_key:
			continue
		exits["%d,%d" % [int(entity.get("x", -1)), int(entity.get("y", -1))]] = str(entity.get("eid", ""))
	if exits.is_empty():
		return {"ok": false, "reason": "没有指向其他地图的传送点（末关需要有出口才能通关）"}
	var reachable: Dictionary = _reachable_cells(doc)
	for key: Variant in exits.keys():
		var parts: PackedStringArray = str(key).split(",")
		if parts.size() != 2:
			continue
		if reachable.has("%d,%d" % [int(parts[0]), int(parts[1])]):
			return {"ok": true, "eid": str(exits[key])}
	return {"ok": false, "reason": "出口被地形隔断，从出生点走不到"}


## 出生点可达格集合（`"x,y"` 键）。只看 ground 层格子是否为空：-1 视为不可走。
## 保守近似，不检查图块自身碰撞位 —— 宁可提示"走不到"让作者自己确认。
func _reachable_cells(doc: Dictionary) -> Dictionary:
	var reachable: Dictionary = {}
	var size: Dictionary = doc.get("size", {})
	var w: int = int(size.get("w", 0))
	var h: int = int(size.get("h", 0))
	if w <= 0 or h <= 0:
		return reachable
	var ground: Variant = null
	for layer_value: Variant in doc.get("layers", []):
		var layer: Dictionary = layer_value
		if str(layer.get("role", "")) == "ground":
			ground = layer
			break
	var spawn: Dictionary = doc.get("player_spawn", {})
	var start := Vector2i(int(spawn.get("x", -1)), int(spawn.get("y", -1)))
	if ground == null:
		reachable["%d,%d" % [start.x, start.y]] = true
		return reachable
	var decoded: Dictionary = MAP_DOC.decode_block(ground, w * h, 1 << 30)
	if not bool(decoded.get("ok", false)):
		return reachable
	var cells: PackedInt32Array = decoded["cells"]
	if start.x < 0 or start.y < 0 or start.x >= w or start.y >= h:
		return reachable
	var stack: Array[Vector2i] = [start]
	while not stack.is_empty():
		var cell: Vector2i = stack.pop_back()
		if cell.x < 0 or cell.y < 0 or cell.x >= w or cell.y >= h:
			continue
		var key: String = "%d,%d" % [cell.x, cell.y]
		if reachable.has(key):
			continue
		if int(cells[cell.y * w + cell.x]) < 0:
			continue
		reachable[key] = true
		stack.append(Vector2i(cell.x + 1, cell.y))
		stack.append(Vector2i(cell.x - 1, cell.y))
		stack.append(Vector2i(cell.x, cell.y + 1))
		stack.append(Vector2i(cell.x, cell.y - 1))
	return reachable


# ── 内部 ─────────────────────────────────────────────

func _load_doc(path: String, expected_mod_id: String, expected_map_id: String) -> Dictionary:
	var loaded: Dictionary = MAP_DOC.load_file(path)
	if not bool(loaded.get("ok", false)):
		return {"ok": false, "doc": {}, "errors": loaded.get("errors", [])}
	var validated: Dictionary = MAP_DOC.validate(loaded["doc"], {
		"require_catalog": true,
		"expected_mod_id": expected_mod_id,
		"expected_map_id": expected_map_id,
	})
	if not bool(validated.get("ok", false)):
		return {"ok": false, "doc": {}, "errors": validated.get("errors", [])}
	return {"ok": true, "doc": loaded["doc"], "errors": []}


func _prefix_error(item: Variant, prefix: String) -> Variant:
	if not (item is Dictionary):
		return item
	var err: Dictionary = (item as Dictionary).duplicate(true)
	err["path"] = "%s.%s" % [prefix, str(err.get("path", ""))]
	return err


func _fail(errors: Array) -> Dictionary:
	return {"ok": false, "level_index": -1, "local_id": "", "errors": _capped(errors)}


func _capped(errors: Array) -> Array:
	if errors.size() <= MAX_ERRORS:
		return errors
	var cut: Array = errors.slice(0, MAX_ERRORS)
	cut.append(MAP_DOC.error("errors_truncated", "", "另有 %d 条错误未列出" % (errors.size() - MAX_ERRORS)))
	return cut


# ── 传送目标候选（检查器下拉用）────────────────────────
##
## 扫描一个目录下所有 `.l3dmap`，列出每张图的 MapKey、显示名、到达锚点。
## 供地图编辑器的传送点检查器做成下拉：作者不用手敲 `mod://` 与锚点 ID。
##
## 只做**只读**解析：坏文件跳过并在 `errors` 里记一笔，不阻断其它图。
## `exclude_local_id` 可排除当前正在编辑的图（避免下拉里出现"传送到自己"当默认项）。
##
## 返回 {ok, maps: [{map_key, local_id, name, path, arrivals: [id...], is_current}], errors}
static func scan_map_targets(dir_path: String, mod_id: String = "", exclude_local_id: String = "") -> Dictionary:
	var out: Dictionary = {"ok": true, "maps": [], "errors": []}
	var dir: DirAccess = DirAccess.open(dir_path)
	if dir == null:
		out["ok"] = false
		out["errors"].append(MAP_DOC.error("target_dir", "dir", "项目目录不存在：%s" % dir_path))
		return out
	var names: Array[String] = []
	for name: String in dir.get_files():
		if name.get_extension().to_lower() == "l3dmap":
			names.append(name)
	names.sort()
	for name: String in names:
		var path: String = dir_path.path_join(name)
		var loaded: Dictionary = MAP_DOC.load_file(path)
		if not bool(loaded.get("ok", false)):
			out["errors"].append(MAP_DOC.error("target_doc_unreadable", name,
				MAP_DOC.join_errors(loaded.get("errors", []))))
			continue
		var doc: Dictionary = loaded["doc"]
		var parts: PackedStringArray = str(doc.get("id", "")).split(":", true, 1)
		if parts.size() != 2:
			out["errors"].append(MAP_DOC.error("target_doc_id", name, "文档 id 不是 <mod_id>:<local_id>"))
			continue
		## 传了模组 id 就只列同命名空间的图：跨模组传送在本版 schema 里是被拒绝的。
		if not mod_id.is_empty() and parts[0] != mod_id:
			continue
		var local_id: String = parts[1]
		var arrivals: Array[String] = []
		for arrival_value: Variant in doc.get("arrival_points", []):
			arrivals.append(str((arrival_value as Dictionary).get("arrival_id", "")))
		out["maps"].append({
			"map_key": "mod://%s/%s" % [parts[0], local_id],
			"local_id": local_id,
			"name": str(doc.get("name", local_id)),
			"path": path,
			"arrivals": arrivals,
			"is_current": local_id == exclude_local_id,
		})
	return out
