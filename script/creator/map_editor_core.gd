extends RefCounted

## 地图编辑器核心（无节点：模型 / 绘制 / 撤销 / 保存）
## ── 架构定位 ──
## 系统：创作工坊 ｜ 层：编辑模型（RefCounted）
## 职责：维护可编辑地图模型（三层格子 + 出生/入口 + 实体），支持画笔/橡皮、撤销重做、
##       编译为 `.l3dmap` 并通过 `MapDoc.validate()`、落盘到 `user://creator/maps/`。
## 依赖：map_doc.gd、tile_catalog.gd、map_entity_factory.gd（仅取 schema，不建节点）。
## 约束：
##   - 不写 `res://`、不碰原战役资源与 TileSet；产物只在 `user://creator/`。
##   - 持久身份只存 tile_id + revision；palette 下标是编译期产物，重排不影响身份。
##   - 一次绘制 = 一个撤销组；撤销栈有上限，超出丢最旧。
##   - 选区是编辑期状态（不写进文档）：框选后可整块移动 / 删除 / 填充，整块操作各占一个撤销步。
##   - 实体只按 `MapDoc.ENTITY_SCHEMAS` 收 props，未知字段整条拒绝（不静默丢弃）。
## 调用方：
##   const MAP_EDITOR_CORE = preload("res://script/creator/map_editor_core.gd")
##   var core = MAP_EDITOR_CORE.new()
##   core.new_map("author.mod", "street", "街道", 40, 30)

const MAP_DOC = preload("res://script/map/map_doc.gd")
const PROJECT_STORE = preload("res://script/creator/project_store.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")
const MAP_KEY = preload("res://script/map/map_key.gd")

const ROLES: Array[String] = ["ground", "decor", "upper"]
## 碰撞 / 遮光附加层：与 `MapDoc.ADDITION_KEYS` 同一份词汇，值只有 0/1。
const ADDITION_ROLES: Array = MAP_DOC.ADDITION_KEYS
const UNDO_LIMIT := 200
const DEFAULT_DIR := "user://creator/maps"

var map_id: String = ""
var map_name: String = ""
var width: int = 0
var height: int = 0
var spawn_cell: Vector2i = Vector2i.ZERO
var dirty: bool = false

## role → {cell_index: [tile_id, revision]}
var _cells: Dictionary = {}
## kind → {cell_index: true}：挡人 / 挡子弹 / 遮光，与图块层互不影响。
var _additions: Dictionary = {}
## [{x, y, role, before, after}] 或分组 {"ops": [...]}；before/after 为 [tile_id, revision] 或 null
var _undo: Array = []
var _redo: Array = []
## 笔画累积：一次拖拽 / 一次矩形填充 / 一次油漆桶只占一个撤销步。
var _stroke: Array = []
var _stroke_open: bool = false
var _entities: Array = []
var _arrivals: Array = []
## 框选：{cell_index: true}。纯编辑期状态，不写进 `.l3dmap`。
var _selection: Dictionary = {}
## 实体多选：{eid: true}。同样只是编辑期状态，不写进文档。
var _selected_eids: Dictionary = {}
## 实体剪贴板：整表快照列表。跨地图保留（换图后仍能粘贴），但不写进文档。
var _clipboard: Array = []
var _doc_name: String = ""
var _mod_id: String = ""
var _camera_zoom: Array = [2, 2]
var _meta: Dictionary = {}


func new_map(mod_id: String, local_id: String, name: String, w: int, h: int) -> Dictionary:
	if not MAP_KEY.is_valid_mod_id(mod_id) or not MAP_KEY.is_valid_local_id(local_id):
		return {"ok": false, "errors": [MAP_DOC.error("map_id_invalid", "id", "模组 ID 或地图 ID 不合法")]}
	if w < 1 or w > MAP_DOC.MAX_SIZE or h < 1 or h > MAP_DOC.MAX_SIZE:
		return {"ok": false, "errors": [MAP_DOC.error("size_invalid", "size", "尺寸必须在 1..%d" % MAP_DOC.MAX_SIZE)]}
	map_id = "%s:%s" % [mod_id, local_id]
	_mod_id = mod_id
	map_name = name
	width = w
	height = h
	spawn_cell = Vector2i.ZERO
	_cells.clear()
	for role: String in ROLES:
		_cells[role] = {}
	_clear_additions()
	_undo.clear()
	_redo.clear()
	_entities.clear()
	_arrivals.clear()
	_selection.clear()
	_selected_eids.clear()
	_meta = {"tags": [], "players": "1-4"}
	dirty = false
	return {"ok": true, "errors": []}


## 打开已有 `.l3dmap`。失败时保持当前模型不变。
func load_file(path: String) -> Dictionary:
	var loaded: Dictionary = MAP_DOC.load_file(path)
	if not bool(loaded.get("ok", false)):
		return {"ok": false, "errors": loaded.get("errors", [])}
	var doc: Dictionary = loaded["doc"]
	var validated: Dictionary = MAP_DOC.validate(doc, {"require_catalog": true})
	if not bool(validated.get("ok", false)):
		return {"ok": false, "errors": validated.get("errors", [])}
	_apply_doc(doc)
	dirty = false
	return {"ok": true, "errors": []}


func local_id() -> String:
	var parts: PackedStringArray = map_id.split(":", true, 1)
	return parts[1] if parts.size() == 2 else ""


func set_name(value: String) -> void:
	map_name = value
	dirty = true


## 设置出生格（越界钳到地图内）。同值不写、不入撤销栈。
func set_spawn(x: int, y: int) -> bool:
	var target := Vector2i(clampi(x, 0, maxi(width - 1, 0)), clampi(y, 0, maxi(height - 1, 0)))
	if target == spawn_cell:
		return false
	var before: Vector2i = spawn_cell
	spawn_cell = target
	_record({"spawn": {"before": [before.x, before.y], "after": [target.x, target.y]}})
	dirty = true
	return true


func spawn() -> Vector2i:
	return spawn_cell


func add_arrival(arrival_id: String, x: int, y: int) -> Dictionary:
	if not _is_id(arrival_id):
		return {"ok": false, "errors": [MAP_DOC.error("arrival_id_invalid", "arrival_id", "入口 ID 只允许小写字母/数字/下划线")]}
	for item: Variant in _arrivals:
		if str((item as Dictionary).get("arrival_id", "")) == arrival_id:
			return {"ok": false, "errors": [MAP_DOC.error("arrival_duplicate", "arrival_id", "入口 ID 重复")]}
	if x < 0 or x >= width or y < 0 or y >= height:
		return {"ok": false, "errors": [MAP_DOC.error("arrival_range", "arrival_id", "坐标越界")]}
	var before: Array = _arrivals.duplicate(true)
	_arrivals.append({"arrival_id": arrival_id, "x": x, "y": y})
	_record({"arrivals": {"before": before, "after": _arrivals.duplicate(true)}})
	dirty = true
	return {"ok": true, "errors": []}


func arrivals() -> Array:
	return _arrivals.duplicate(true)


## 按 arrival_id 取入口（副本）；不存在返回空字典。
func arrival(arrival_id: String) -> Dictionary:
	for item: Variant in _arrivals:
		var row: Dictionary = item
		if str(row.get("arrival_id", "")) == arrival_id:
			return row.duplicate(true)
	return {}


## 删除入口。被传送点引用的入口不允许静默删除：返回 {ok:false, errors} 让外壳提示。
func remove_arrival(arrival_id: String) -> Dictionary:
	var index: int = -1
	for i: int in _arrivals.size():
		if str((_arrivals[i] as Dictionary).get("arrival_id", "")) == arrival_id:
			index = i
			break
	if index < 0:
		return {"ok": false, "errors": [MAP_DOC.error("arrival_missing", "arrival_id", "找不到入口：%s" % arrival_id)]}
	var users: Array[String] = arrival_referrers(arrival_id)
	if not users.is_empty():
		return {"ok": false, "errors": [MAP_DOC.error("arrival_in_use", "arrival_id",
			"入口 %s 仍被传送点引用：%s" % [arrival_id, ", ".join(users)])]}
	var before: Array = _arrivals.duplicate(true)
	_arrivals.remove_at(index)
	_record({"arrivals": {"before": before, "after": _arrivals.duplicate(true)}})
	dirty = true
	return {"ok": true, "errors": []}


## 移动入口到新格。越界拒绝。
func move_arrival(arrival_id: String, x: int, y: int) -> Dictionary:
	if x < 0 or x >= width or y < 0 or y >= height:
		return {"ok": false, "errors": [MAP_DOC.error("arrival_range", "arrival_id", "坐标越界")]}
	var index: int = -1
	for i: int in _arrivals.size():
		if str((_arrivals[i] as Dictionary).get("arrival_id", "")) == arrival_id:
			index = i
			break
	if index < 0:
		return {"ok": false, "errors": [MAP_DOC.error("arrival_missing", "arrival_id", "找不到入口：%s" % arrival_id)]}
	var before: Array = _arrivals.duplicate(true)
	var row: Dictionary = (_arrivals[index] as Dictionary).duplicate(true)
	if int(row.get("x", -1)) == x and int(row.get("y", -1)) == y:
		return {"ok": true, "errors": []}
	row["x"] = x
	row["y"] = y
	_arrivals[index] = row
	_record({"arrivals": {"before": before, "after": _arrivals.duplicate(true)}})
	dirty = true
	return {"ok": true, "errors": []}


## 该图内哪些传送点的 target_arrival_id 指向这个入口（本图自引用才算）。
func arrival_referrers(arrival_id: String) -> Array[String]:
	var out: Array[String] = []
	var own_key: String = "mod://%s/%s" % [_mod_id, local_id()]
	for item: Variant in _entities:
		var entity: Dictionary = item
		if str(entity.get("type", "")) != "teleport":
			continue
		var props: Dictionary = entity.get("props", {})
		if str(props.get("target_arrival_id", "")) != arrival_id:
			continue
		if str(props.get("target_map_key", "")) != own_key:
			continue
		out.append(str(entity.get("eid", "")))
	return out


## 画一格。before == after 时不入撤销栈、不置脏。
func set_tile(x: int, y: int, role: String, tile_id: String, revision: int) -> bool:
	if not _in_bounds(x, y) or not ROLES.has(role):
		return false
	var before: Variant = _raw_cell(x, y, role)
	if before != null and str((before as Array)[0]) == tile_id and int((before as Array)[1]) == revision:
		return true
	var after: Variant = null
	if not tile_id.is_empty():
		after = [tile_id, revision]
	_record({"x": x, "y": y, "role": role, "before": before, "after": after})
	_write_cell(x, y, role, after)
	dirty = true
	return true


func erase(x: int, y: int, role: String) -> bool:
	if not _in_bounds(x, y) or not ROLES.has(role):
		return false
	var before: Variant = _raw_cell(x, y, role)
	if before == null:
		return true
	_record({"x": x, "y": y, "role": role, "before": before, "after": null})
	_write_cell(x, y, role, null)
	dirty = true
	return true


# ── 碰撞 / 遮光附加层 ─────────────────────────────────

## 写一格附加层（kind 见 ADDITION_ROLES）。同值不写、不入撤销栈。
func set_addition(x: int, y: int, kind: String, on: bool) -> bool:
	if not _in_bounds(x, y) or not ADDITION_ROLES.has(kind):
		return false
	var before: bool = addition_at(x, y, kind)
	if before == on:
		return true
	var store: Dictionary = _additions.get(kind, {})
	var key: int = y * width + x
	if on:
		store[key] = true
	else:
		store.erase(key)
	_additions[kind] = store
	_record({"kind": kind, "x": x, "y": y, "before": before, "after": on})
	dirty = true
	return true


func addition_at(x: int, y: int, kind: String) -> bool:
	if not _in_bounds(x, y) or not _additions.has(kind):
		return false
	return (_additions[kind] as Dictionary).has(y * width + x)


## 只读视图 {cell_index: true}，画布按层缓存。
func additions(kind: String) -> Dictionary:
	var store: Dictionary = _additions.get(kind, {})
	return store.duplicate()


func addition_count(kind: String = "") -> int:
	if not kind.is_empty():
		return (_additions.get(kind, {}) as Dictionary).size()
	var total: int = 0
	for name: String in ADDITION_ROLES:
		total += (_additions.get(name, {}) as Dictionary).size()
	return total


func _clear_additions() -> void:
	_additions.clear()
	for kind: String in ADDITION_ROLES:
		_additions[kind] = {}


# ── 选区（框选 / 整块移动 / 整块删除）────────────────────

## 矩形框选（起点终点任意方向）。`only_filled=true` 时只收该层有内容的格子。
func select_rect(x0: int, y0: int, x1: int, y1: int, role: String = "", only_filled: bool = false) -> int:
	_selection.clear()
	var left: int = clampi(mini(x0, x1), 0, maxi(width - 1, 0))
	var right: int = clampi(maxi(x0, x1), 0, maxi(width - 1, 0))
	var top: int = clampi(mini(y0, y1), 0, maxi(height - 1, 0))
	var bottom: int = clampi(maxi(y0, y1), 0, maxi(height - 1, 0))
	for y: int in range(top, bottom + 1):
		for x: int in range(left, right + 1):
			if only_filled and not role.is_empty() and _raw_cell(x, y, role) == null:
				continue
			_selection[y * width + x] = true
	return _selection.size()


## 整图选择（快捷键 / 工具按钮用）。
func select_all() -> int:
	return select_rect(0, 0, width - 1, height - 1)


## 直接指定选区（cell_index 列表），越界项忽略。
func set_selection(indices: Array) -> int:
	_selection.clear()
	for value: Variant in indices:
		var index: int = int(value)
		if index >= 0 and index < width * height:
			_selection[index] = true
	return _selection.size()


func add_selection(indices: Array) -> int:
	for value: Variant in indices:
		var index: int = int(value)
		if index >= 0 and index < width * height:
			_selection[index] = true
	return _selection.size()


func clear_selection() -> void:
	_selection.clear()


## 只读视图 {cell_index: true}。
func selection() -> Dictionary:
	return _selection.duplicate()


func selection_count() -> int:
	return _selection.size()


func is_selected(x: int, y: int) -> bool:
	return _in_bounds(x, y) and _selection.has(y * width + x)


## 选区外接矩形；空选区返回 `Rect2i()`（size 为 0）。
func selection_bounds() -> Rect2i:
	if _selection.is_empty():
		return Rect2i()
	var left: int = width
	var top: int = height
	var right: int = 0
	var bottom: int = 0
	for key_value: Variant in _selection.keys():
		var index: int = int(key_value)
		var x: int = index % width
		var y: int = index / width
		left = mini(left, x)
		top = mini(top, y)
		right = maxi(right, x)
		bottom = maxi(bottom, y)
	return Rect2i(left, top, right - left + 1, bottom - top + 1)


## 清空选区内所有内容（三层图块 + 附加层），一次操作 = 一个撤销步。
func delete_selection() -> int:
	if _selection.is_empty():
		return 0
	var group: bool = not _stroke_open
	if group:
		begin_stroke()
	var changed: int = 0
	for key_value: Variant in _selection.keys():
		var index: int = int(key_value)
		var x: int = index % width
		var y: int = index / width
		for role: String in ROLES:
			if _raw_cell(x, y, role) != null:
				erase(x, y, role)
				changed += 1
		for kind: String in ADDITION_ROLES:
			if addition_at(x, y, kind):
				set_addition(x, y, kind, false)
				changed += 1
	if group:
		end_stroke()
	return changed


## 用当前图块铺满选区（只写指定图层）。
func fill_selection(role: String, tile_id: String, revision: int) -> int:
	if _selection.is_empty() or not ROLES.has(role):
		return 0
	var group: bool = not _stroke_open
	if group:
		begin_stroke()
	var changed: int = 0
	for key_value: Variant in _selection.keys():
		var index: int = int(key_value)
		if _apply_cell(index % width, index / width, role, tile_id, revision):
			changed += 1
	if group:
		end_stroke()
	return changed


## 整块平移：三层图块 + 附加层一起搬，选区跟着走。
## 任何一个「有内容的格子」会移出地图就整块拒绝（不做半搬运）。
func move_selection(dx: int, dy: int) -> Dictionary:
	if _selection.is_empty():
		return {"ok": false, "moved": 0, "errors": [MAP_DOC.error("selection_empty", "selection", "没有选中任何格子")]}
	if dx == 0 and dy == 0:
		return {"ok": true, "moved": 0, "errors": []}
	## 先规划：把要搬的内容读成快照，越界立刻失败，避免留下"搬了一半"的地图。
	var content: Array = []
	for key_value: Variant in _selection.keys():
		var index: int = int(key_value)
		var x: int = index % width
		var y: int = index / width
		var filled: Dictionary = {}
		for role: String in ROLES:
			var raw: Variant = _raw_cell(x, y, role)
			if raw != null:
				filled[role] = raw
		var marks: Array = []
		for kind: String in ADDITION_ROLES:
			if addition_at(x, y, kind):
				marks.append(kind)
		if filled.is_empty() and marks.is_empty():
			continue
		var tx: int = x + dx
		var ty: int = y + dy
		if not _in_bounds(tx, ty):
			return {"ok": false, "moved": 0, "errors": [MAP_DOC.error("selection_range", "selection",
				"整块移动会超出地图边界：(%d, %d) → (%d, %d)" % [x, y, tx, ty])]}
		content.append({"tx": tx, "ty": ty, "filled": filled, "marks": marks})
	if content.is_empty():
		_shift_selection(dx, dy)
		return {"ok": true, "moved": 0, "errors": []}
	var group: bool = not _stroke_open
	if group:
		begin_stroke()
	## 选区和内容一起进这一步撤销：撤销后选区也回到原位，不然下一次整块操作会框在空气上。
	var sel_before: Array = _selection.keys()
	var sel_after: Array = _shifted_indices(dx, dy)
	_record({"selection": {"before": sel_before, "after": sel_after}})
	## 先清源区域再写目标：选区与自己重叠时，靠这个顺序才能得到正确结果。
	for key_value2: Variant in _selection.keys():
		var index2: int = int(key_value2)
		var x2: int = index2 % width
		var y2: int = index2 / width
		for role2: String in ROLES:
			if _raw_cell(x2, y2, role2) != null:
				erase(x2, y2, role2)
		for kind2: String in ADDITION_ROLES:
			if addition_at(x2, y2, kind2):
				set_addition(x2, y2, kind2, false)
	for item_value: Variant in content:
		var item: Dictionary = item_value
		var filled2: Dictionary = item["filled"]
		for role3: Variant in filled2.keys():
			var pair: Array = filled2[role3]
			_apply_cell(int(item["tx"]), int(item["ty"]), str(role3), str(pair[0]), int(pair[1]))
		var marks2: Array = item["marks"]
		for kind3: Variant in marks2:
			set_addition(int(item["tx"]), int(item["ty"]), str(kind3), true)
	if group:
		end_stroke()
	_shift_selection(dx, dy)
	return {"ok": true, "moved": content.size(), "errors": []}


## 选区整体偏移（移出地图的格子被丢弃）。先算目标下标再清空，否则算子读的是空字典。
func _shift_selection(dx: int, dy: int) -> void:
	var moved: Array = _shifted_indices(dx, dy)
	_selection.clear()
	for index: int in moved:
		_selection[index] = true


## 平移后的选区下标列表（不落库），撤销栈与 `_shift_selection` 共用一份算法。
func _shifted_indices(dx: int, dy: int) -> Array:
	var out: Array = []
	for key_value: Variant in _selection.keys():
		var index: int = int(key_value)
		var x: int = index % width + dx
		var y: int = index / width + dy
		if _in_bounds(x, y):
			out.append(y * width + x)
	return out


# ── 笔画分组 / 批量工具 ─────────────────────────────────

## 开始一段笔画：期间所有改动合并成一个撤销步（拖拽连画、矩形、油漆桶）。
func begin_stroke() -> void:
	_stroke_open = true
	_stroke = []


## 结束笔画。没有任何实际改动时返回 false，且不产生空的撤销步。
func end_stroke() -> bool:
	if not _stroke_open:
		return false
	_stroke_open = false
	var ops: Array = _stroke
	_stroke = []
	if ops.is_empty():
		return false
	_undo.append({"ops": ops})
	_trim_undo()
	_redo.clear()
	dirty = true
	return true


func stroke_active() -> bool:
	return _stroke_open


## 直线（Bresenham）。返回实际改动格数。
func paint_line(x0: int, y0: int, x1: int, y1: int, role: String, tile_id: String, revision: int) -> int:
	var group: bool = not _stroke_open
	if group:
		begin_stroke()
	var changed: int = 0
	var dx: int = absi(x1 - x0)
	var dy: int = -absi(y1 - y0)
	var sx: int = 1 if x0 < x1 else -1
	var sy: int = 1 if y0 < y1 else -1
	var err: int = dx + dy
	var x: int = x0
	var y: int = y0
	while true:
		if _apply_cell(x, y, role, tile_id, revision):
			changed += 1
		if x == x1 and y == y1:
			break
		var e2: int = err * 2
		if e2 >= dy:
			err += dy
			x += sx
		if e2 <= dx:
			err += dx
			y += sy
	if group:
		end_stroke()
	return changed


## 矩形：filled=false 只画边框（含四角），true 填满。返回实际改动格数。
func paint_rect(x0: int, y0: int, x1: int, y1: int, role: String, tile_id: String, revision: int, filled: bool = false) -> int:
	var group: bool = not _stroke_open
	if group:
		begin_stroke()
	var left: int = mini(x0, x1)
	var right: int = maxi(x0, x1)
	var top: int = mini(y0, y1)
	var bottom: int = maxi(y0, y1)
	var changed: int = 0
	for y: int in range(top, bottom + 1):
		for x: int in range(left, right + 1):
			if not filled and x != left and x != right and y != top and y != bottom:
				continue
			if _apply_cell(x, y, role, tile_id, revision):
				changed += 1
	if group:
		end_stroke()
	return changed


## 油漆桶：只扩散「当前与起点相同」的格子，带格数上限防止大图铺满冻结。
func fill_area(x: int, y: int, role: String, tile_id: String, revision: int, limit: int = 4096) -> Dictionary:
	if not _in_bounds(x, y) or not ROLES.has(role):
		return {"ok": false, "cells": 0, "reason": "坐标越界或图层非法"}
	var target: Variant = _raw_cell(x, y, role)
	if _same_cell(target, tile_id, revision):
		return {"ok": true, "cells": 0, "reason": "与起点相同，无需填充"}
	var group: bool = not _stroke_open
	if group:
		begin_stroke()
	var stack: Array[Vector2i] = [Vector2i(x, y)]
	var seen: Dictionary = {}
	var changed: int = 0
	var capped: bool = false
	while not stack.is_empty():
		var cell: Vector2i = stack.pop_back()
		## 越界先挡掉再算键：负数坐标的 y*w+x 会和上一行末尾撞键，导致边缘格被误判「已访问」。
		if not _in_bounds(cell.x, cell.y):
			continue
		var key: int = cell.y * width + cell.x
		if seen.has(key):
			continue
		seen[key] = true
		if not _same_cell(_raw_cell(cell.x, cell.y, role), _cell_tile(target), _cell_revision(target)):
			continue
		if changed >= limit:
			capped = true
			break
		if _apply_cell(cell.x, cell.y, role, tile_id, revision):
			changed += 1
		stack.append(Vector2i(cell.x + 1, cell.y))
		stack.append(Vector2i(cell.x - 1, cell.y))
		stack.append(Vector2i(cell.x, cell.y + 1))
		stack.append(Vector2i(cell.x, cell.y - 1))
	if group:
		end_stroke()
	return {
		"ok": true,
		"cells": changed,
		"reason": "" if not capped else "超过上限 %d 格，已截断" % limit,
		"capped": capped,
	}


func cell_at(x: int, y: int, role: String) -> Variant:
	var raw: Variant = _raw_cell(x, y, role)
	if raw == null:
		return null
	var pair: Array = raw
	return {"tile_id": str(pair[0]), "revision": int(pair[1])}


## 内部形态：`[tile_id, revision]` 或 null。撤销栈与写格子都用它，避免两套形态互转。
func _raw_cell(x: int, y: int, role: String) -> Variant:
	if not _in_bounds(x, y) or not _cells.has(role):
		return null
	var store: Dictionary = _cells[role]
	var key: int = y * width + x
	if not store.has(key):
		return null
	var pair: Array = store[key]
	return [str(pair[0]), int(pair[1])]


## 只读视图：该层全部已画格子 {cell_index: {tile_id, revision}}。
## 画布每帧都要遍历，调用方应自行缓存（UI 层按层缓存，改一格才失效）。
func filled_cells(role: String) -> Dictionary:
	var store: Dictionary = _cells.get(role, {})
	var out: Dictionary = {}
	for key: Variant in store.keys():
		var pair: Array = store[key]
		out[int(key)] = {"tile_id": str(pair[0]), "revision": int(pair[1])}
	return out


func filled_count(role: String = "") -> int:
	if not role.is_empty():
		return (_cells.get(role, {}) as Dictionary).size()
	var total: int = 0
	for role_name: String in ROLES:
		total += (_cells.get(role_name, {}) as Dictionary).size()
	return total


func can_undo() -> bool:
	return not _undo.is_empty()


func can_redo() -> bool:
	return not _redo.is_empty()


func undo() -> bool:
	if _undo.is_empty():
		return false
	var op: Dictionary = _undo.pop_back()
	_revert_op(op, false)
	_redo.append(op)
	dirty = true
	return true


func redo() -> bool:
	if _redo.is_empty():
		return false
	var op: Dictionary = _redo.pop_back()
	_revert_op(op, true)
	_undo.append(op)
	dirty = true
	return true


## 撤销/重做统一走这里：单个 op、笔画分组（{"ops": [...]}）、实体快照三种形态，
## 语义都是"把这一步改回 before / 推回 after"。
func _revert_op(op: Dictionary, forward: bool) -> void:
	if op.has("ops"):
		var ops: Array = op["ops"]
		if forward:
			for item: Variant in ops:
				_revert_op(item as Dictionary, true)
		else:
			for i: int in range(ops.size() - 1, -1, -1):
				_revert_op(ops[i] as Dictionary, false)
		return
	if op.has("selection"):
		var block: Dictionary = op["selection"]
		var target: Array = block.get("after" if forward else "before", [])
		_selection.clear()
		for value: Variant in target:
			_selection[int(value)] = true
		return
	if op.has("entities"):
		var block: Dictionary = op["entities"]
		var target: Variant = block.get("after" if forward else "before", [])
		_entities = (target as Array).duplicate(true)
		return
	if op.has("spawn"):
		var spawn_block: Dictionary = op["spawn"]
		var pair_value: Variant = spawn_block.get("after" if forward else "before", [0, 0])
		var pair: Array = pair_value
		spawn_cell = Vector2i(int(pair[0]), int(pair[1]))
		return
	if op.has("arrivals"):
		var arrivals_block: Dictionary = op["arrivals"]
		var arrivals_value: Variant = arrivals_block.get("after" if forward else "before", [])
		_arrivals = (arrivals_value as Array).duplicate(true)
		return
	if op.has("kind"):
		var kind: String = str(op["kind"])
		var store: Dictionary = _additions.get(kind, {})
		var key: int = int(op["y"]) * width + int(op["x"])
		if bool(op.get("after" if forward else "before", false)):
			store[key] = true
		else:
			store.erase(key)
		_additions[kind] = store
		return
	_write_cell(int(op["x"]), int(op["y"]), str(op["role"]), op["after"] if forward else op["before"])


func entities() -> Array:
	return _entities.duplicate(true)


## 放一个实体：先合入实体表，再用完整文档校验；失败回滚。
func add_entity(entity: Dictionary) -> Dictionary:
	var candidate: Dictionary = entity.duplicate(true)
	if str(candidate.get("parent", "")).is_empty():
		candidate["parent"] = "actors"
	var before: Array = _entities.duplicate(true)
	_entities.append(candidate)
	var check: Dictionary = validate()
	if not bool(check.get("ok", false)):
		_entities = before
		return {"ok": false, "errors": _entity_errors(check)}
	_record_entities(before)
	dirty = true
	return {"ok": true, "errors": []}


func remove_entity(eid: String) -> bool:
	for i: int in _entities.size():
		if str((_entities[i] as Dictionary).get("eid", "")) == eid:
			var before: Array = _entities.duplicate(true)
			_entities.remove_at(i)
			_selected_eids.erase(eid)
			_record_entities(before)
			dirty = true
			return true
	return false


## 按 eid 取实体（副本）；不存在返回空字典。
func entity(eid: String) -> Dictionary:
	for item: Variant in _entities:
		if str((item as Dictionary).get("eid", "")) == eid:
			return (item as Dictionary).duplicate(true)
	return {}


## 取该格上的实体（第一优先，用于点击选中）。
func entity_at(x: int, y: int) -> Dictionary:
	for item: Variant in _entities:
		var entity_doc: Dictionary = item
		if int(entity_doc.get("x", -1)) == x and int(entity_doc.get("y", -1)) == y:
			return entity_doc.duplicate(true)
	return {}


## 移动实体：落在非法格或校验失败时回滚，返回 {ok, errors}。
func move_entity(eid: String, x: int, y: int) -> Dictionary:
	if not _in_bounds(x, y):
		return {"ok": false, "errors": [MAP_DOC.error("entity_range", "entities.x", "坐标越界")]}
	return _mutate_entity(eid, {"x": x, "y": y})


## 覆盖实体属性（整组替换 props，不是增量合并）；未知字段与越界由文档校验拒绝。
func update_entity(eid: String, props: Dictionary) -> Dictionary:
	return _mutate_entity(eid, {"props": props.duplicate(true)})


## 批量改属性：把同类型选中的实体一次改成同一组 props。
## 与 `update_entity` 不同，这里**合并而非替换**：只改 `patch` 里给出的字段，
## 其余字段保留各自的现有值 —— 作者通常只想统一调 `max_spawns`，不是把别的设置抹平。
## 整批一次校验、一次撤销；任一失败整批回滚（含"选中的实体类型不一致"）。
## 返回 {ok, changed, skipped, errors}。
func patch_selected_entity_props(patch: Dictionary, expected_type: String = "") -> Dictionary:
	var eids: Array[String] = entity_selection()
	if eids.is_empty():
		return {"ok": false, "changed": 0, "skipped": [], "errors": [
			MAP_DOC.error("selection_empty", "entities", "没有选中任何实体")]}
	if patch.is_empty():
		return {"ok": false, "changed": 0, "skipped": [], "errors": [
			MAP_DOC.error("patch_empty", "props", "没有要修改的属性")]}
	var type: String = expected_type
	if type.is_empty():
		type = str(entity(eids[0]).get("type", ""))
	var skipped: Array[String] = []
	var targets: Array[String] = []
	for eid: String in eids:
		var row: Dictionary = entity(eid)
		if row.is_empty():
			skipped.append(eid)
			continue
		## 混选不同类型时跳过不匹配的，而不是整批失败：
		## 作者框选了一大片，里面混了个传送点，不该因此丢掉所有刷怪区的修改。
		if str(row.get("type", "")) != type:
			skipped.append(eid)
			continue
		targets.append(eid)
	if targets.is_empty():
		return {"ok": false, "changed": 0, "skipped": skipped, "errors": [
			MAP_DOC.error("patch_no_match", "entities",
				"选中的实体都不是 %s 类型" % type)]}
	var backup: Array = _entities.duplicate(true)
	for eid2: String in targets:
		_patch_entity_props_in_table(eid2, patch)
	var check: Dictionary = validate()
	if not bool(check.get("ok", false)):
		_entities = backup
		return {"ok": false, "changed": 0, "skipped": skipped, "errors": _entity_errors(check)}
	_record_entities(backup)
	dirty = true
	return {"ok": true, "changed": targets.size(), "skipped": skipped, "errors": []}


## 就地合并 props（不改实体表结构，不做校验）。调用方负责校验与撤销记录。
func _patch_entity_props_in_table(eid: String, patch: Dictionary) -> void:
	for i: int in _entities.size():
		var row: Dictionary = _entities[i]
		if str(row.get("eid", "")) != eid:
			continue
		var props: Dictionary = (row.get("props", {}) as Dictionary).duplicate(true)
		for key: Variant in patch.keys():
			props[str(key)] = patch[key]
		row["props"] = props
		_entities[i] = row
		return


func _mutate_entity(eid: String, patch: Dictionary) -> Dictionary:
	var index: int = -1
	for i: int in _entities.size():
		if str((_entities[i] as Dictionary).get("eid", "")) == eid:
			index = i
			break
	if index < 0:
		return {"ok": false, "errors": [MAP_DOC.error("entity_missing", "entities", "找不到实体：%s" % eid)]}
	var backup: Array = _entities.duplicate(true)
	var target: Dictionary = _entities[index]
	for key: Variant in patch.keys():
		target[str(key)] = patch[key]
	_entities[index] = target
	var check: Dictionary = validate()
	if not bool(check.get("ok", false)):
		_entities = backup
		return {"ok": false, "errors": _entity_errors(check)}
	_record_entities(backup)
	dirty = true
	return {"ok": true, "errors": []}


## 实体改动整表快照入撤销栈：实体数量是个位数，比逐字段 diff 简单且不会漏字段。
func _record_entities(before: Array) -> void:
	_record({"entities": {"before": before, "after": _entities.duplicate(true)}})


# ── 实体多选 / 整块移动 / 对齐分布 ─────────────────────

# ── 复制粘贴 ──────────────────────────────────────────
##
## 复制：把选中的实体深拷贝进剪贴板（按当前实体表顺序，保证粘贴顺序稳定）。
## 剪贴板不写进 `.l3dmap`，且**跨地图保留**——在 A 图复制、切到 B 图仍可粘贴。
## 返回 {ok, count, errors}。
func copy_selected_entities() -> Dictionary:
	var picks: Array = []
	for item: Variant in _entities:
		var row: Dictionary = item
		if _selected_eids.has(str(row.get("eid", ""))):
			picks.append(row.duplicate(true))
	if picks.is_empty():
		return {"ok": false, "count": 0, "errors": [MAP_DOC.error("copy_empty", "entities", "没有选中的实体")]}
	_clipboard = picks
	return {"ok": true, "count": picks.size(), "errors": []}


## 剪贴板内容（副本，给 UI/门禁看）。空表示没复制过。
func clipboard() -> Array:
	return _clipboard.duplicate(true)


func clipboard_count() -> int:
	return _clipboard.size()


func clear_clipboard() -> void:
	_clipboard.clear()


## 粘贴到相对偏移 (dx, dy)。每个副本**必须生成新 eid**：
## 复用原 eid 会让文档校验直接拒绝（eid 重复），而且会与源实体互相覆盖。
## 整批一次校验、一次撤销；任一副本越界或撞到已有实体就整批拒绝（不做半粘贴）。
## 返回 {ok, count, eids, errors}。
func paste_clipboard(dx: int = 0, dy: int = 0) -> Dictionary:
	if _clipboard.is_empty():
		return {"ok": false, "count": 0, "eids": [], "errors": [
			MAP_DOC.error("paste_empty", "entities", "剪贴板为空")]}
	## 先算目标位置与 eid，全部合法才落表。
	var occupied: Dictionary = {}
	for item: Variant in _entities:
		var row: Dictionary = item
		occupied["%d,%d" % [int(row.get("x", -1)), int(row.get("y", -1))]] = str(row.get("eid", ""))
	var planned: Array = []
	var reserved: Dictionary = {}
	## 本批已分配的 eid 也要计入查重：副本还没 append 进 _entities，
	## 只查实体表会让同一批的第二个副本拿到和第一个相同的 eid（实测撞车）。
	var reserved_eids: Dictionary = {}
	for item2: Variant in _clipboard:
		var src: Dictionary = item2
		var tx: int = int(src.get("x", 0)) + dx
		var ty: int = int(src.get("y", 0)) + dy
		if not _in_bounds(tx, ty):
			return {"ok": false, "count": 0, "eids": [], "errors": [MAP_DOC.error("paste_range",
				"entities", "粘贴会超出地图边界：(%d, %d)" % [tx, ty])]}
		var cell_key: String = "%d,%d" % [tx, ty]
		if occupied.has(cell_key):
			return {"ok": false, "count": 0, "eids": [], "errors": [MAP_DOC.error("paste_cell_taken",
				"entities", "目标格已有实体 %s：（%d, %d）" % [str(occupied[cell_key]), tx, ty])]}
		## 同一批里两个副本落到同一格也要拒绝（源实体本来就不可能同格，偏移一致时不会发生；
		## 这里防御性地检查，避免未来支持"逐个偏移"时出现重复）。
		if reserved.has(cell_key):
			return {"ok": false, "count": 0, "eids": [], "errors": [MAP_DOC.error("paste_duplicate",
				"entities", "两个副本落在同一格：（%d, %d）" % [tx, ty])]}
		reserved[cell_key] = true
		var copy: Dictionary = src.duplicate(true)
		copy["x"] = tx
		copy["y"] = ty
		var new_eid: String = _next_free_eid(str(copy.get("type", "entity")), reserved_eids)
		reserved_eids[new_eid] = true
		copy["eid"] = new_eid
		planned.append(copy)
	if planned.is_empty():
		return {"ok": false, "count": 0, "eids": [], "errors": [
			MAP_DOC.error("paste_empty", "entities", "剪贴板为空")]}
	var before: Array = _entities.duplicate(true)
	for row2: Variant in planned:
		_entities.append(row2)
	var check: Dictionary = validate()
	if not bool(check.get("ok", false)):
		_entities = before
		return {"ok": false, "count": 0, "eids": [], "errors": _entity_errors(check)}
	_record_entities(before)
	## 粘贴后选中新副本（作者通常紧接着要挪位置），焦点取第一个。
	_selected_eids.clear()
	var eids: Array[String] = []
	for row3: Variant in planned:
		var eid: String = str((row3 as Dictionary).get("eid", ""))
		_selected_eids[eid] = true
		eids.append(eid)
	dirty = true
	return {"ok": true, "count": eids.size(), "eids": eids, "errors": []}


## 从 `<type>_N` 起找第一个没被占用的 eid。
## `reserved` 是本批已分配但尚未入表的 eid：不带上它，连续分配会互相撞车。
func _next_free_eid(type: String, reserved: Dictionary = {}) -> String:
	var prefix: String = type if not type.is_empty() else "entity"
	var index: int = 1
	while true:
		var candidate: String = "%s_%d" % [prefix, index]
		if reserved.has(candidate):
			index += 1
			continue
		var taken: bool = false
		for item: Variant in _entities:
			if str((item as Dictionary).get("eid", "")) == candidate:
				taken = true
				break
		if not taken:
			return candidate
		index += 1
	return "%s_%d" % [prefix, index]


##
## 选区按 eid 记，不按下标：撤销恢复整表快照后 eid 仍稳定，选区不会指向别的实体。
## 选区本身**不进撤销栈**（与格子选区不同：格子有内容被搬动才需要回位，实体只有位置变，
## 撤销后 eid 一样、选区照旧即可）。

func entity_selection() -> Array[String]:
	var out: Array[String] = []
	for item: Variant in _entities:
		var eid: String = str((item as Dictionary).get("eid", ""))
		if _selected_eids.has(eid):
			out.append(eid)
	return out


func entity_selection_count() -> int:
	return entity_selection().size()


func is_entity_selected(eid: String) -> bool:
	return _selected_eids.has(eid)


## 设置实体选区；additive=true 时并入已有选区。返回选区数量。
func select_entities(eids: Array, additive: bool = false) -> int:
	if not additive:
		_selected_eids.clear()
	for value: Variant in eids:
		var eid: String = str(value)
		if eid.is_empty() or entity(eid).is_empty():
			continue
		_selected_eids[eid] = true
	return entity_selection_count()


func clear_entity_selection() -> void:
	_selected_eids.clear()


## 框选实体：矩形内（含边界）的实体全选。additive=true 时并入。
func select_entities_in_rect(x0: int, y0: int, x1: int, y1: int, additive: bool = false) -> int:
	if not additive:
		_selected_eids.clear()
	var left: int = mini(x0, x1)
	var right: int = maxi(x0, x1)
	var top: int = mini(y0, y1)
	var bottom: int = maxi(y0, y1)
	for item: Variant in _entities:
		var entity_doc: Dictionary = item
		var x: int = int(entity_doc.get("x", -1))
		var y: int = int(entity_doc.get("y", -1))
		if x >= left and x <= right and y >= top and y <= bottom:
			_selected_eids[str(entity_doc.get("eid", ""))] = true
	return entity_selection_count()


func select_all_entities() -> int:
	return select_entities(_entity_eids())


## 选区外接矩形（格坐标）；空选区返回 `Rect2i()`。
func entity_selection_bounds() -> Rect2i:
	var eids: Array[String] = entity_selection()
	if eids.is_empty():
		return Rect2i()
	var left: int = 1 << 20
	var top: int = 1 << 20
	var right: int = -1
	var bottom: int = -1
	for eid: String in eids:
		var row: Dictionary = entity(eid)
		if row.is_empty():
			continue
		var x: int = int(row.get("x", 0))
		var y: int = int(row.get("y", 0))
		left = mini(left, x)
		top = mini(top, y)
		right = maxi(right, x)
		bottom = maxi(bottom, y)
	if right < 0:
		return Rect2i()
	return Rect2i(left, top, right - left + 1, bottom - top + 1)


## 多选整体平移。任一实体越界就**整块拒绝**（不做半搬运），成功时只占一个撤销步。
## 目标格已有**非选中**实体时同样拒绝：避免两个实体叠在同一格、eid 仍各自独立却无法点选。
func move_selected_entities(dx: int, dy: int) -> Dictionary:
	var eids: Array[String] = entity_selection()
	if eids.is_empty():
		return {"ok": false, "moved": 0, "errors": [MAP_DOC.error("selection_empty", "entities", "没有选中任何实体")]}
	if dx == 0 and dy == 0:
		return {"ok": true, "moved": 0, "errors": []}
	var planned: Array = []
	var occupied: Dictionary = {}
	for item: Variant in _entities:
		var entity_doc: Dictionary = item
		var eid: String = str(entity_doc.get("eid", ""))
		if not _selected_eids.has(eid):
			occupied["%d,%d" % [int(entity_doc.get("x", -1)), int(entity_doc.get("y", -1))]] = eid
	var changes: Array = []
	for item2: Variant in _entities:
		var entity_doc2: Dictionary = item2
		var eid2: String = str(entity_doc2.get("eid", ""))
		if not _selected_eids.has(eid2):
			continue
		var tx: int = int(entity_doc2.get("x", 0)) + dx
		var ty: int = int(entity_doc2.get("y", 0)) + dy
		if not _in_bounds(tx, ty):
			return {"ok": false, "moved": 0, "errors": [MAP_DOC.error("entity_range", "entities",
				"整块移动会超出地图边界：%s (%d, %d) → (%d, %d)" % [
					eid2, int(entity_doc2.get("x", 0)), int(entity_doc2.get("y", 0)), tx, ty])]}
		var key: String = "%d,%d" % [tx, ty]
		if occupied.has(key):
			return {"ok": false, "moved": 0, "errors": [MAP_DOC.error("entity_cell_taken", "entities",
				"目标格已有实体 %s：（%d, %d）" % [str(occupied[key]), tx, ty])]}
		changes.append({"eid": eid2, "x": tx, "y": ty})
	if changes.is_empty():
		return {"ok": true, "moved": 0, "errors": []}
	var backup: Array = _entities.duplicate(true)
	for change: Variant in changes:
		var row: Dictionary = change
		for i: int in _entities.size():
			var target: Dictionary = _entities[i]
			if str(target.get("eid", "")) != str(row["eid"]):
				continue
			target["x"] = int(row["x"])
			target["y"] = int(row["y"])
			_entities[i] = target
			break
	var check: Dictionary = validate()
	if not bool(check.get("ok", false)):
		_entities = backup
		return {"ok": false, "moved": 0, "errors": _entity_errors(check)}
	_record_entities(backup)
	dirty = true
	return {"ok": true, "moved": changes.size(), "errors": []}


## 对齐模式：left / right / top / bottom / center_x / center_y。
## 以选区外接矩形为基准；实体坐标是**整格**，"右对齐"= 全部取选区最右列，
## "center_x" = 全部取选区中间列（偶数宽度时向下取整）。
const ALIGN_MODES: Array[String] = ["left", "right", "top", "bottom", "center_x", "center_y"]


func align_selected_entities(mode: String) -> Dictionary:
	if not ALIGN_MODES.has(mode):
		return {"ok": false, "moved": 0, "errors": [MAP_DOC.error("align_mode", "align", "未知对齐模式：%s" % mode)]}
	var bounds: Rect2i = entity_selection_bounds()
	if bounds.size.x <= 0:
		return {"ok": false, "moved": 0, "errors": [MAP_DOC.error("selection_empty", "entities", "没有选中任何实体")]}
	if entity_selection_count() < 2:
		return {"ok": true, "moved": 0, "errors": []}
	var target_x: int = bounds.position.x
	var target_y: int = bounds.position.y
	match mode:
		"right":
			target_x = bounds.position.x + bounds.size.x - 1
		"top":
			target_y = bounds.position.y
		"bottom":
			target_y = bounds.position.y + bounds.size.y - 1
		"center_y":
			target_y = bounds.position.y + (bounds.size.y - 1) / 2
		"center_x":
			target_x = bounds.position.x + (bounds.size.x - 1) / 2
	return _apply_alignment(mode, target_x, target_y)


## 等距分布：`axis="x"` 横向、`axis="y"` 纵向；至少 3 个实体才有意义。
## 两端保持不动，中间按格均分（整数除法，余数落在靠后的间隔上，保持单调）。
func distribute_selected_entities(axis: String) -> Dictionary:
	if axis != "x" and axis != "y":
		return {"ok": false, "moved": 0, "errors": [MAP_DOC.error("distribute_axis", "distribute", "axis 只能是 x 或 y")]}
	var eids: Array[String] = entity_selection()
	if eids.size() < 3:
		return {"ok": true, "moved": 0, "errors": []}
	var rows: Array = []
	for eid: String in eids:
		var row: Dictionary = entity(eid)
		if not row.is_empty():
			rows.append(row)
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ka: int = int(a.get("x" if axis == "x" else "y", 0))
		var kb: int = int(b.get("x" if axis == "x" else "y", 0))
		if ka == kb:
			return str(a.get("eid", "")) < str(b.get("eid", ""))
		return ka < kb)
	var first: int = int((rows[0] as Dictionary).get("x" if axis == "x" else "y", 0))
	var last: int = int((rows[rows.size() - 1] as Dictionary).get("x" if axis == "x" else "y", 0))
	var steps: int = rows.size() - 1
	var total: int = last - first
	var backup: Array = _entities.duplicate(true)
	for index: int in range(1, steps):
		var wanted: int = first + int(round(float(total) * float(index) / float(steps)))
		var row2: Dictionary = rows[index]
		row2["x" if axis == "x" else "y"] = wanted
		_patch_entity_row(row2)
	var check: Dictionary = validate()
	if not bool(check.get("ok", false)):
		_entities = backup
		return {"ok": false, "moved": 0, "errors": _entity_errors(check)}
	_record_entities(backup)
	dirty = true
	return {"ok": true, "moved": maxi(0, steps - 1), "errors": []}


## 多选删除：一次撤销。返回实际删除数量。
func remove_selected_entities() -> int:
	var eids: Array[String] = entity_selection()
	if eids.is_empty():
		return 0
	var backup: Array = _entities.duplicate(true)
	var kept: Array = []
	for item: Variant in _entities:
		if not _selected_eids.has(str((item as Dictionary).get("eid", ""))):
			kept.append(item)
	var removed: int = _entities.size() - kept.size()
	if removed <= 0:
		return 0
	_entities = kept
	_record_entities(backup)
	_selected_eids.clear()
	dirty = true
	return removed


func _entity_eids() -> Array[String]:
	var out: Array[String] = []
	for item: Variant in _entities:
		out.append(str((item as Dictionary).get("eid", "")))
	return out


## 把一整行实体写回实体表（按 eid 匹配，找不到就忽略）。
func _patch_entity_row(row: Dictionary) -> void:
	var eid: String = str(row.get("eid", ""))
	for i: int in _entities.size():
		if str((_entities[i] as Dictionary).get("eid", "")) == eid:
			_entities[i] = row
			return


func _apply_alignment(mode: String, target_x: int, target_y: int) -> Dictionary:
	var backup: Array = _entities.duplicate(true)
	var horizontal: bool = mode in ["left", "right", "center_x"]
	var changed: int = 0
	for i: int in _entities.size():
		var row: Dictionary = _entities[i]
		if not _selected_eids.has(str(row.get("eid", ""))):
			continue
		var before: int = int(row.get("x" if horizontal else "y", 0))
		var after: int = target_x if horizontal else target_y
		if before == after:
			continue
		row["x" if horizontal else "y"] = after
		_entities[i] = row
		changed += 1
	if changed == 0:
		return {"ok": true, "moved": 0, "errors": []}
	var check: Dictionary = validate()
	if not bool(check.get("ok", false)):
		_entities = backup
		return {"ok": false, "moved": 0, "errors": _entity_errors(check)}
	_record_entities(backup)
	dirty = true
	return {"ok": true, "moved": changed, "errors": []}



## 编译为 `.l3dmap` 文档（不落盘）。
func to_doc() -> Dictionary:
	var palette: Array = []
	var palette_index: Dictionary = {}
	var layers: Array = []
	for role: String in ROLES:
		var store: Dictionary = _cells.get(role, {})
		var data: Array = []
		data.resize(width * height)
		for i: int in data.size():
			data[i] = -1
		for key_value: Variant in store.keys():
			var cell_index: int = int(key_value)
			var pair: Array = store[key_value]
			var identity: String = "%s#%d" % [str(pair[0]), int(pair[1])]
			if not palette_index.has(identity):
				palette_index[identity] = palette.size()
				palette.append({"tile_id": str(pair[0]), "revision": int(pair[1])})
			data[cell_index] = int(palette_index[identity])
		if data.all(func(value): return int(value) < 0) and role != "ground":
			continue
		layers.append({
			"lid": role,
			"role": role,
			"parent": "map",
			"encoding": "raw",
			"data": data,
		})
	if palette.is_empty():
		## 校验要求调色板至少一项；空图给一个目录内空地图块占位，数据仍全 -1。
		var fallback: Dictionary = _fallback_tile()
		if not fallback.is_empty():
			palette.append({"tile_id": str(fallback.get("tile_id", "")), "revision": int(fallback.get("revision", 0))})
	return {
		"format": MAP_DOC.FORMAT,
		"format_version": MAP_DOC.FORMAT_VERSION,
		"id": map_id,
		"name": map_name,
		"size": {"w": width, "h": height},
		"tile_size": MAP_DOC.TILE_SIZE,
		"tile_catalog": {
			"catalog_id": str(TILE_CATALOG.load_catalog().get("catalog_id", "base.original_campaign_tiles")),
			"catalog_version": TILE_CATALOG.catalog_version(),
			"catalog_hash": TILE_CATALOG.catalog_hash(),
		},
		"cell_palette": palette,
		"layers": layers,
		"collision_additions": _compile_additions(),
		"actor_container": {"cid": "decor", "parent": "map", "name": "DecorLayer", "y_sort": true},
		"player_spawn": {"x": spawn_cell.x, "y": spawn_cell.y},
		"arrival_points": _arrivals.duplicate(true),
		"camera": {"zoom": _camera_zoom.duplicate(), "bounds_margin": 0, "bound_layers": ["ground"]},
		"director": {"config": null},
		"entities": _entities.duplicate(true),
		"env": {"bgm": null, "bgs": null},
		"meta": _meta.duplicate(true),
	}


func validate() -> Dictionary:
	return MAP_DOC.validate(to_doc(), {"require_catalog": true})


## 附加层编译：只输出非空 kind，data 为 0/1 的 raw 数组（与引擎构建端解码约定一致）。
func _compile_additions() -> Dictionary:
	var out: Dictionary = {}
	for kind: String in ADDITION_ROLES:
		var store: Dictionary = _additions.get(kind, {})
		if store.is_empty():
			continue
		var data: Array = []
		data.resize(width * height)
		for i: int in data.size():
			data[i] = 0
		for key: Variant in store.keys():
			data[int(key)] = 1
		out[kind] = {"encoding": "raw", "data": data}
	return out


## 保存到 `user://creator/maps/<local_id>.l3dmap`（或指定路径）。
func save(path: String = "") -> Dictionary:
	var check: Dictionary = validate()
	if not bool(check.get("ok", false)):
		return {"ok": false, "errors": check.get("errors", []), "path": ""}
	var target: String = path if not path.is_empty() else DEFAULT_DIR.path_join("%s.l3dmap" % local_id())
	if not target.begins_with("user://"):
		return {"ok": false, "errors": [MAP_DOC.error("save_dir", "path", "只允许写入 user://")], "path": ""}
	var stored: Dictionary = PROJECT_STORE.save_json(target, to_doc(), false)
	if not bool(stored.get("ok", false)):
		return {"ok": false, "errors": [MAP_DOC.error("save_io", "path", str(stored.get("errors", ["无法写入 %s" % target])[0]))], "path": ""}
	dirty = false
	return {"ok": true, "errors": [], "path": target}


func mark_dirty() -> void:
	dirty = true


func stats() -> Dictionary:
	return {
		"width": width,
		"height": height,
		"filled": filled_count(),
		"additions": addition_count(),
		"entities": _entities.size(),
		"arrivals": _arrivals.size(),
		"selection": _selection.size(),
		"entity_selection": entity_selection_count(),
		"dirty": dirty,
		"undo": _undo.size(),
		"redo": _redo.size(),
	}


# ── 内部 ─────────────────────────────────────────────

func _apply_doc(doc: Dictionary) -> void:
	map_id = str(doc.get("id", ""))
	var id_parts: PackedStringArray = map_id.split(":", true, 1)
	_mod_id = id_parts[0] if id_parts.size() == 2 else ""
	map_name = str(doc.get("name", ""))
	var size: Dictionary = doc.get("size", {})
	width = int(size.get("w", 0))
	height = int(size.get("h", 0))
	var spawn: Dictionary = doc.get("player_spawn", {})
	spawn_cell = Vector2i(int(spawn.get("x", 0)), int(spawn.get("y", 0)))
	_arrivals = (doc.get("arrival_points", []) as Array).duplicate(true)
	_entities = (doc.get("entities", []) as Array).duplicate(true)
	## 先回默认值再读文档：否则打开第二张图会沿用第一张图的相机/元数据（跨图状态泄漏）。
	_meta = {"tags": [], "players": "1-4"}
	var meta_value: Variant = doc.get("meta", null)
	if meta_value is Dictionary:
		for key: Variant in (meta_value as Dictionary).keys():
			_meta[str(key)] = (meta_value as Dictionary)[key]
	_camera_zoom = [2, 2]
	var camera: Dictionary = doc.get("camera", {})
	if camera.get("zoom", null) is Array:
		_camera_zoom = (camera["zoom"] as Array).duplicate()
	_cells.clear()
	for role: String in ROLES:
		_cells[role] = {}
	_clear_additions()
	var palette: Array = doc.get("cell_palette", [])
	for layer_value: Variant in doc.get("layers", []):
		var layer: Dictionary = layer_value
		var role: String = str(layer.get("role", ""))
		if not ROLES.has(role):
			continue
		## 必须走 decode_block：`data` 可能是 raw 数组，也可能是 RLE Base64 字符串。
		## 旧实现写 `var data: Array = layer.get("data", [])` 再按下标取值；遇到 RLE 文档时
		## 这句会把 String 赋给 Array，抛运行时类型错误并中断 `_apply_doc`（此时 `_cells` 已清空），
		## 结果是"打开 RLE 图 → 空图"，再保存就把作者原图毁掉。实测见 map_editor_check 的 RLE 用例。
		var decoded: Dictionary = MAP_DOC.decode_block(layer, width * height, palette.size())
		if not bool(decoded.get("ok", false)):
			continue
		var cells: PackedInt32Array = decoded["cells"]
		for i: int in mini(cells.size(), width * height):
			var palette_index: int = cells[i]
			if palette_index < 0 or palette_index >= palette.size():
				continue
			var entry: Dictionary = palette[palette_index]
			_write_cell(i % width, i / width, role, [str(entry.get("tile_id", "")), int(entry.get("revision", 0))])
	_load_additions(doc)
	_selection.clear()
	_selected_eids.clear()
	_undo.clear()
	_redo.clear()


## 读回附加层：文档里的 block 走 MapDoc.decode_block 解码，长度不符就整块跳过（宁可少画不报错）。
func _load_additions(doc: Dictionary) -> void:
	var raw: Variant = doc.get("collision_additions", null)
	if not (raw is Dictionary):
		return
	var blocks: Dictionary = raw
	for kind: String in ADDITION_ROLES:
		if not blocks.has(kind):
			continue
		var block_value: Variant = blocks[kind]
		if not (block_value is Dictionary):
			continue
		var decoded: Dictionary = MAP_DOC.decode_block(block_value, width * height, 1)
		if not bool(decoded.get("ok", false)):
			continue
		var cells: PackedInt32Array = decoded["cells"]
		var store: Dictionary = {}
		for i: int in cells.size():
			if cells[i] > 0:
				store[i] = true
		_additions[kind] = store


## 单个改动入栈；笔画进行中先累积，结束时整组入栈（一次拖拽 = 一步撤销）。
func _record(op: Dictionary) -> void:
	if _stroke_open:
		_stroke.append(op)
		return
	_undo.append(op)
	_trim_undo()
	_redo.clear()


func _trim_undo() -> void:
	while _undo.size() > UNDO_LIMIT:
		_undo.pop_front()


## 写一格（带 before/after 记录）。同值不写、不置脏，返回是否真的改动。
func _apply_cell(x: int, y: int, role: String, tile_id: String, revision: int) -> bool:
	if not _in_bounds(x, y) or not ROLES.has(role):
		return false
	var before: Variant = _raw_cell(x, y, role)
	if _same_cell(before, tile_id, revision):
		return false
	var after: Variant = null if tile_id.is_empty() else [tile_id, revision]
	_record({"x": x, "y": y, "role": role, "before": before, "after": after})
	_write_cell(x, y, role, after)
	dirty = true
	return true


func _same_cell(cell: Variant, tile_id: String, revision: int) -> bool:
	if cell == null:
		return tile_id.is_empty()
	var pair: Array = cell
	return str(pair[0]) == tile_id and int(pair[1]) == revision


func _cell_tile(cell: Variant) -> String:
	return "" if cell == null else str((cell as Array)[0])


func _cell_revision(cell: Variant) -> int:
	return -1 if cell == null else int((cell as Array)[1])


func _write_cell(x: int, y: int, role: String, value: Variant) -> void:
	var store: Dictionary = _cells.get(role, {})
	var key: int = y * width + x
	if value == null:
		store.erase(key)
	else:
		var pair: Array = value
		store[key] = [str(pair[0]), int(pair[1])]
	_cells[role] = store


func _in_bounds(x: int, y: int) -> bool:
	return x >= 0 and x < width and y >= 0 and y < height


func _is_id(text: String) -> bool:
	if text.is_empty() or text.length() > 32:
		return false
	var allowed := "abcdefghijklmnopqrstuvwxyz0123456789_"
	for ch: String in text:
		if not allowed.contains(ch):
			return false
	return true


func _entity_errors(result: Dictionary) -> Array:
	var out: Array = []
	for item: Variant in result.get("errors", []):
		if item is Dictionary and str((item as Dictionary).get("path", "")).begins_with("entities"):
			out.append(item)
	if out.is_empty():
		out = result.get("errors", [])
	return out


func _fallback_tile() -> Dictionary:
	TILE_CATALOG.load_catalog()
	for entry: Variant in TILE_CATALOG.all_tiles():
		var tile: Dictionary = entry
		if int(tile.get("revision", 0)) >= 1 and not bool((tile.get("flags", {}) as Dictionary).get("solid", false)):
			return tile
	return {}
