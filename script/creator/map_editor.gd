extends Control

## 工坊地图编辑器（外壳：图层 / 画笔族 / 调色板 / 实体检查器 / 保存 / 校验）
## ── 架构定位 ──
## 系统：创作工坊 / UI ｜ 层：编辑器外壳（Control）
## 职责：把 `map_editor_core` 的模型接到画布与调色板：选层、选图块、画笔族、撤销重做、保存、校验，
##       并通过"发布…"面板把当前地图打成模组包装到本机（`creator/mod_publisher`）。
## 依赖：creator/map_editor_core.gd、creator/tile_palette_panel.gd、creator/mod_publisher.gd、
##       tile_catalog.gd、map_doc.gd。
## 约束：
##   - UI 只调 core 的公开 API；文档编译/校验/落盘都在 core，UI 不拼 `.l3dmap`。
##   - 发布不自己做安装：ZIP 生成与 ModStore 安装都在 publisher，UI 只收集字段与展示结果。
##   - 编辑器不进入游戏会话、不挂导演、不改原战役资源；产物只在 `user://creator/`。
##   - 缩略图一律走 `TILE_CATALOG.thumbnail_texture()`：内嵌纹理图块的 display 路径是伪路径，
##     自己按文件 load 会让画布与调色板出现空白格。
##   - 一次拖拽 / 一次矩形 / 一次油漆桶 = 一个撤销步（core.begin_stroke/end_stroke）。
## 调用方：
##   scene/creator/map_editor.tscn（本脚本挂在根 Control）
##   editor.new_map("author.mod", "street", "街道", 40, 30)

const CORE = preload("res://script/creator/map_editor_core.gd")
const PALETTE_PANEL = preload("res://script/creator/tile_palette_panel.gd")
const PUBLISHER = preload("res://script/creator/mod_publisher.gd")
const LAUNCHER = preload("res://script/creator/playtest_launcher.gd")
const LIBRARY_PANEL = preload("res://script/creator/object_library_panel.gd")
const OBJECT_LIBRARY = preload("res://script/creator/object_library.gd")
const EDITOR_CANVAS = preload("res://script/creator/editor_canvas.gd")
const CAMPAIGN_CORE = preload("res://script/creator/campaign_core.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const PROJECT_STORE = preload("res://script/creator/project_store.gd")
const CREATOR_UI = preload("res://script/creator/creator_ui.gd")

const CELL_PX := 32
## 画布缩放档：25%–400%，只走离散档位，避免像素图块非整数缩放糊边。
const ZOOM_STEP := 1.25
const ZOOM_MIN := 0.25
const ZOOM_MAX := 4.0

## 保存成功后通知外壳（Studio 用它刷新项目列表）。
signal project_saved(path: String)
const TOOL_LABELS := {
	"brush": "画笔",
	"eraser": "橡皮",
	"line": "直线",
	"rect": "矩形",
	"rect_filled": "实心矩形",
	"fill": "填充",
	"picker": "吸管",
	"spawn": "出生点",
	"entity": "实体",
	"select": "框选",
}
const TOOL_ORDER: Array[String] = ["brush", "eraser", "line", "rect", "rect_filled", "fill", "picker", "spawn", "entity", "select"]
## 附加层画笔（与图块工具互斥但不互锁：可同时开多个，一次落笔写全部开启的层）。
const ADDITION_LABELS := {
	"actor_block": "挡人",
	"projectile_block": "挡子弹",
	"light_occlusion": "遮光",
}
const ADDITION_COLORS := {
	"actor_block": Color(0.95, 0.30, 0.30),
	"projectile_block": Color(0.95, 0.70, 0.20),
	"light_occlusion": Color(0.45, 0.32, 0.95),
}

var core: RefCounted = null
var canvas: Control = null
var canvas_scroll: ScrollContainer = null
var top_dock: PanelContainer = null
var left_dock: PanelContainer = null
var right_dock: PanelContainer = null
var dock_toggles: Dictionary = {}
## 顶栏的进阶行（动作/附加层/选区/实体）。收起后顶栏只剩一行。
var advanced_box: VBoxContainer = null
var advanced_toggle: Button = null
var palette: Control = null
var object_library: Control = null
var status_label: Label = null
var layer_buttons: Dictionary = {}
var tool_buttons: Dictionary = {}
var addition_buttons: Dictionary = {}
var entity_type_option: OptionButton = null
var inspector_title: Label = null
var inspector_box: VBoxContainer = null
var arrivals_box: VBoxContainer = null
var arrival_id_edit: LineEdit = null

var _current_role: String = "ground"
var _current_tool: String = "brush"
var _current_tile: Dictionary = {}
var zoom_label: Label = null
## 当前选中的物体库条目（空 = 只按类型放默认属性）
var _current_object: Dictionary = {}
var _zoom: float = 1.0
var _hover: Vector2i = Vector2i(-1, -1)
var _stroke_start: Vector2i = Vector2i(-1, -1)
var _stroke_preview: Array[Vector2i] = []
var _dragging: bool = false
var _thumb_cache: Dictionary = {}
var _cells_cache: Dictionary = {}
var _addition_cache: Dictionary = {}
## 已开启的附加层（kind → true）；空 = 普通图块编辑。
var _addition_modes: Dictionary = {}
## 实体拖动：按下实体时记录，松手结束一个撤销组。
var _drag_entity: String = ""
## 组拖动：按下时的起点格与已应用的位移，用来把「绝对格」换成「增量」。
var _drag_start_cell: Vector2i = Vector2i(-1, -1)
var _drag_applied_delta: Vector2i = Vector2i.ZERO
## 实体框选（实体工具下从空白处拖出）
var _entity_band_start: Vector2i = Vector2i(-1, -1)
## 框选：按下起点 + 拖拽中的预览格；松手才落到 core。
var _select_start: Vector2i = Vector2i(-1, -1)
var _selection_preview: Array[Vector2i] = []
## core 选区的画布缓存（避免每次重绘都 duplicate 整个字典）。
var _sel_cells: Array[Vector2i] = []
var _selected_eid: String = ""
var _prop_fields: Array = []
## 批量修改字段：{name, kind, enable: CheckBox, control, edits}
var _bulk_fields: Array = []
var _pos_edits: Array = []
## 发布面板（覆盖层，默认隐藏）：字段与最近一次结果都留在外壳上，便于无头验收。
var publish_panel: Control = null
var publish_result_label: Label = null
var _publish_fields: Dictionary = {}
var _publish_result: Dictionary = {}
var _playtest_result: Dictionary = {}
var _current_path: String = ""
var _autosave_timer: Timer = null
var _creator_ui: RefCounted = CREATOR_UI.new()
const AUTOSAVE_SECONDS := 120.0


func _ready() -> void:
	_creator_ui.install(self)
	core = CORE.new()
	_build_ui()
	_creator_ui.bind_responsive(self, _apply_responsive_layout)
	_autosave_timer = Timer.new()
	_autosave_timer.wait_time = AUTOSAVE_SECONDS
	_autosave_timer.one_shot = false
	_autosave_timer.timeout.connect(_on_autosave_timeout)
	add_child(_autosave_timer)
	_autosave_timer.start()
	if core.width == 0:
		core.new_map("author.demo", "street", "未命名地图", 40, 30)
	_refresh_all()


func _apply_responsive_layout() -> void:
	var width: float = _creator_ui.viewport_size(self).x
	var left_width := 320.0
	var right_width := 320.0
	if width >= 1200.0 and width <= 1280.0:
		left_width = 320.0
		right_width = 280.0
	elif width < 1500.0:
		left_width = 320.0
		right_width = 288.0
	if left_dock != null:
		left_dock.offset_right = left_width
		left_dock.custom_minimum_size = Vector2(left_width, left_dock.custom_minimum_size.y)
	if right_dock != null:
		right_dock.offset_left = -right_width
		right_dock.custom_minimum_size = Vector2(right_width, right_dock.custom_minimum_size.y)
	if top_dock != null:
		top_dock.add_theme_constant_override("separation", 4 if width >= 1200.0 and width <= 1280.0 else 8)
	_sync_dock_insets()


# ── 公开 API（工具/测试用）─────────────────────────────

func new_map(mod_id: String, local_id: String, name: String, w: int, h: int) -> Dictionary:
	var result: Dictionary = core.new_map(mod_id, local_id, name, w, h)
	if bool(result.get("ok", false)):
		_current_path = ""
	_selected_eid = ""
	_refresh_all()
	return result


func open_map(path: String) -> Dictionary:
	var result: Dictionary = core.load_file(path)
	if bool(result.get("ok", false)):
		_current_path = path
	_selected_eid = ""
	_refresh_all()
	return result


func save_map(path: String = "") -> Dictionary:
	var target := path if not path.is_empty() else _current_path
	var result: Dictionary = core.save(target)
	_refresh_all()
	if bool(result.get("ok", false)):
		_current_path = str(result.get("path", target))
		PROJECT_STORE.clear_recovery(_current_path)
		_set_status("已保存：%s" % str(result.get("path", "")))
		project_saved.emit(str(result.get("path", "")))
	else:
		_set_status("保存失败：%s" % _join_errors(result))
	return result


func validate_map() -> Dictionary:
	var result: Dictionary = core.validate()
	if bool(result.get("ok", false)):
		_set_status("校验通过：%d 格 · %d 实体" % [core.filled_count(), core.entities().size()])
	else:
		_set_status("校验失败：%s" % _join_errors(result))
	return result


## 原地试玩：文档落盘到 `user://creator/playtest/`，再起**独立进程**跑 playtest 场景。
## 编辑器进程内的状态一概不共享；试玩窗口关掉就回到编辑器。
## `dry_run=true` 只准备文件与命令行、不真起进程（门禁用）。
func playtest(dry_run: bool = false) -> Dictionary:
	autosave()
	var prepared: Dictionary = LAUNCHER.prepare(core.to_doc())
	if not bool(prepared.get("ok", false)):
		_playtest_result = {"ok": false, "path": "", "map_key": "", "pid": -1,
			"command": PackedStringArray(), "errors": prepared.get("errors", [])}
		_set_status("试玩失败：%s" % _join_errors(prepared))
		return _playtest_result
	LAUNCHER.cleanup_stale(str(prepared["path"]))
	var spawned: Dictionary = LAUNCHER.spawn(str(prepared["path"]), dry_run)
	_playtest_result = {
		"ok": bool(spawned.get("ok", false)),
		"path": str(prepared["path"]),
		"abs_path": str(prepared["abs_path"]),
		"map_key": str(prepared["map_key"]),
		"pid": int(spawned.get("pid", -1)),
		"command": spawned.get("command", PackedStringArray()),
		"errors": spawned.get("errors", []),
	}
	if bool(_playtest_result["ok"]):
		_set_status("已启动试玩窗口：%s" % str(_playtest_result["map_key"]))
	else:
		_set_status("试玩启动失败：%s" % _join_errors(spawned))
	return _playtest_result


func last_playtest_result() -> Dictionary:
	return _playtest_result.duplicate(true)


func current_path() -> String:
	return _current_path


func recovery_path() -> String:
	return PROJECT_STORE.recovery_path(_current_path) if not _current_path.is_empty() else ""


func autosave() -> Dictionary:
	if core == null or _current_path.is_empty() or not core.dirty:
		return {"ok": true, "skipped": true, "path": _current_path}
	var check: Dictionary = core.validate()
	if not bool(check.get("ok", false)):
		return {"ok": false, "skipped": false, "path": _current_path, "errors": check.get("errors", [])}
	var result: Dictionary = PROJECT_STORE.save_json(_current_path, core.to_doc(), true)
	if bool(result.get("ok", false)):
		_set_status("自动保存：%s" % _current_path.get_file())
	return result


func recover_map() -> Dictionary:
	if _current_path.is_empty():
		return {"ok": false, "errors": ["当前项目没有恢复文件"]}
	var backup := PROJECT_STORE.recovery_path(_current_path)
	if backup.is_empty():
		return {"ok": false, "errors": ["没有较新的自动保存"]}
	var loaded: Dictionary = core.load_file(backup)
	if not bool(loaded.get("ok", false)):
		return loaded
	var saved: Dictionary = core.save(_current_path)
	if bool(saved.get("ok", false)):
		PROJECT_STORE.clear_recovery(_current_path)
		_refresh_all()
		_set_status("已从自动保存恢复")
	return saved


func _on_autosave_timeout() -> void:
	autosave()


func set_active_layer(role: String) -> void:
	if not CORE.ROLES.has(role):
		return
	_current_role = role
	_refresh_layer_buttons()
	_refresh_canvas()


## 画布缩放（工具/门禁入口）。钳到 25%–400%，同步画布尺寸与状态文字。
func set_zoom(value: float) -> float:
	_zoom = clampf(value, ZOOM_MIN, ZOOM_MAX)
	if canvas != null:
		canvas.custom_minimum_size = Vector2(CELL_PX * maxi(core.width, 1), CELL_PX * maxi(core.height, 1)) * _zoom
		canvas.call("set_cell_size", float(CELL_PX) * _zoom)
		canvas.queue_redraw()
	if zoom_label != null:
		zoom_label.text = "%d%%" % roundi(_zoom * 100.0)
	return _zoom


func zoom() -> float:
	return _zoom


func set_tool(tool: String) -> void:
	if not TOOL_LABELS.has(tool):
		return
	_current_tool = tool
	_stroke_preview.clear()
	_selection_preview.clear()
	_drag_entity = ""
	## 框选与附加层画笔互斥：进框选就收起附加层，避免"左键到底是选中还是涂层"打架。
	if tool == "select":
		_addition_modes.clear()
		_refresh_addition_buttons()
	_refresh_tool_buttons()
	_refresh_canvas()
	if tool == "select":
		_set_status("工具：框选（拖出方框选中，右键取消；选中后可整块移动 / 删除 / 填充）")
	else:
		_set_status("工具：%s" % str(TOOL_LABELS[tool]))


func current_tool() -> String:
	return _current_tool


func set_tile(tile_id: String, revision: int) -> void:
	var tile: Dictionary = TILE_CATALOG.get_tile(tile_id)
	if tile.is_empty():
		return
	_current_tile = {"tile_id": tile_id, "revision": revision}
	_set_status("已选图块：%s（rev %d）" % [tile_id, revision])


## 画一格（工具/测试入口，忽略当前工具状态）。
func paint_cell(x: int, y: int) -> bool:
	if _current_tile.is_empty():
		return false
	var changed: bool = core.set_tile(x, y, _current_role, str(_current_tile["tile_id"]), int(_current_tile["revision"]))
	if changed:
		_invalidate_cells()
		_refresh_canvas()
	return changed


func erase_cell(x: int, y: int) -> bool:
	var changed: bool = core.erase(x, y, _current_role)
	if changed:
		_invalidate_cells()
		_refresh_canvas()
	return changed


## 直线/矩形/填充的公开入口（测试与工具栏共用）。
func paint_line(x0: int, y0: int, x1: int, y1: int) -> int:
	if _current_tile.is_empty():
		return 0
	var changed: int = core.paint_line(x0, y0, x1, y1, _current_role,
		str(_current_tile["tile_id"]), int(_current_tile["revision"]))
	_invalidate_cells()
	_refresh_canvas()
	return changed


func paint_rect(x0: int, y0: int, x1: int, y1: int, filled: bool) -> int:
	if _current_tile.is_empty():
		return 0
	var changed: int = core.paint_rect(x0, y0, x1, y1, _current_role,
		str(_current_tile["tile_id"]), int(_current_tile["revision"]), filled)
	_invalidate_cells()
	_refresh_canvas()
	return changed


func flood_fill(x: int, y: int) -> Dictionary:
	if _current_tile.is_empty():
		return {"ok": false, "cells": 0, "reason": "未选图块"}
	var result: Dictionary = core.fill_area(x, y, _current_role,
		str(_current_tile["tile_id"]), int(_current_tile["revision"]))
	_invalidate_cells()
	_refresh_canvas()
	return result


func undo() -> void:
	if core.undo():
		_invalidate_cells()
		_refresh_canvas()
		_set_status("已撤销")


func redo() -> void:
	if core.redo():
		_invalidate_cells()
		_refresh_canvas()
		_set_status("已重做")


func hover_cell() -> Vector2i:
	return _hover


## 实体放置（测试入口）：按当前实体类型放在格中心。
func place_entity(type: String, x: int, y: int) -> Dictionary:
	var entity: Dictionary = _make_entity(type, x, y)
	if entity.is_empty():
		return {"ok": false, "errors": [MAP_DOC.error("entity_type", "entities.type", "未知实体类型：%s" % type)]}
	var result: Dictionary = core.add_entity(entity)
	if bool(result.get("ok", false)):
		_selected_eid = str(entity.get("eid", ""))
		core.select_entities([_selected_eid])
		_refresh_all()
	return result


func select_entity(eid: String) -> void:
	_selected_eid = eid
	## 单选入口同时把实体多选收敛到这一个（检查器只显示单个实体的属性）。
	core.select_entities([eid] if not eid.is_empty() else [])
	_refresh_inspector()
	_refresh_canvas()


func selected_entity() -> Dictionary:
	return core.entity(_selected_eid)


# ── 实体多选 / 对齐 / 分布 ────────────────────────────

## 实体选区（eid 列表）。门禁与 UI 共用；检查器仍显示 `_selected_eid` 那一个。
func selected_entities() -> Array[String]:
	return core.entity_selection()


func entity_selection_count() -> int:
	return core.entity_selection_count()


## 设置实体选区。`additive=true` 并入已有；`focus_eid` 决定检查器显示哪一个
## （留空则取选区内第一个）。返回选中数量。
func select_entities(eids: Array, additive: bool = false, focus_eid: String = "") -> int:
	var count: int = core.select_entities(eids, additive)
	var focus: String = focus_eid
	if focus.is_empty():
		var current: Array[String] = core.entity_selection()
		focus = current[0] if not current.is_empty() else ""
	if not focus.is_empty() and core.entity(focus).is_empty():
		focus = ""
	_selected_eid = focus
	_refresh_inspector()
	_refresh_canvas()
	_set_status("已选 %d 个实体" % count)
	return count


func clear_entity_selection() -> void:
	core.clear_entity_selection()
	_selected_eid = ""
	_refresh_inspector()
	_refresh_canvas()
	_set_status("已取消实体选择")


func select_all_entities() -> int:
	var count: int = core.select_all_entities()
	var eids: Array[String] = core.entity_selection()
	_selected_eid = eids[0] if not eids.is_empty() else ""
	_refresh_inspector()
	_refresh_canvas()
	_set_status("已全选 %d 个实体" % count)
	return count


## 组拖动一格（工具栏方向按钮用）；越界或撞到非选中实体时整块拒绝。
func move_selected_entities(dx: int, dy: int) -> Dictionary:
	var result: Dictionary = core.move_selected_entities(dx, dy)
	if bool(result.get("ok", false)):
		_invalidate_cells()
		_refresh_canvas()
		_refresh_inspector()
		_set_status("组移动 (%+d, %+d)：%d 个实体" % [dx, dy, int(result.get("moved", 0))])
	else:
		_set_status("组移动被拒绝：%s" % _join_errors(result))
	return result


## 对齐。mode 见 `CORE.ALIGN_MODES`。
func align_entities(mode: String) -> Dictionary:
	var result: Dictionary = core.align_selected_entities(mode)
	if bool(result.get("ok", false)):
		_invalidate_cells()
		_refresh_canvas()
		_refresh_inspector()
		_set_status("对齐 %s：%d 个实体" % [mode, int(result.get("moved", 0))])
	else:
		_set_status("对齐被拒绝：%s" % _join_errors(result))
	return result


## 等距分布。axis 为 "x" / "y"。
func distribute_entities(axis: String) -> Dictionary:
	var result: Dictionary = core.distribute_selected_entities(axis)
	if bool(result.get("ok", false)):
		_invalidate_cells()
		_refresh_canvas()
		_refresh_inspector()
		_set_status("分布 %s：%d 个实体移动" % [axis, int(result.get("moved", 0))])
	else:
		_set_status("分布被拒绝：%s" % _join_errors(result))
	return result


# ── 复制 / 粘贴 ───────────────────────────────────────

## 复制选中实体到剪贴板（跨地图保留，不写文档）。
func copy_entities() -> Dictionary:
	var result: Dictionary = core.copy_selected_entities()
	if bool(result.get("ok", false)):
		_set_status("已复制 %d 个实体" % int(result.get("count", 0)))
	else:
		_set_status("复制失败：%s" % _join_errors(result))
	return result


## 粘贴到相对偏移。默认 (0,0) 会与源重叠，所以偏移 +1 格更实用；
## 这里保留原始语义，`duplicate_selected_entities()` 才是「原地复制」。
func paste_entities(dx: int = 1, dy: int = 0) -> Dictionary:
	var result: Dictionary = core.paste_clipboard(dx, dy)
	if bool(result.get("ok", false)):
		var eids: Array = result.get("eids", [])
		_selected_eid = str(eids[0]) if not eids.is_empty() else ""
		_invalidate_cells()
		_refresh_all()
		_set_status("已粘贴 %d 个实体" % int(result.get("count", 0)))
	else:
		_set_status("粘贴失败：%s" % _join_errors(result))
		_refresh_inspector()
		_refresh_canvas()
	return result


## 原地复制（Ctrl+D 语义）：复制选中并立刻粘贴到 +1 格，避免与源重叠。
func duplicate_selected_entities() -> Dictionary:
	var copied: Dictionary = core.copy_selected_entities()
	if not bool(copied.get("ok", false)):
		_set_status("原地复制失败：%s" % _join_errors(copied))
		return copied
	return paste_entities(1, 0)


func clipboard_count() -> int:
	return core.clipboard_count()


## 删除全部选中实体（一次撤销）。
func delete_selected_entities() -> int:
	if core.entity_selection_count() == 0:
		_set_status("没有选中的实体")
		return 0
	var removed: int = core.remove_selected_entities()
	_selected_eid = ""
	_refresh_inspector()
	_refresh_canvas()
	_set_status("已删除 %d 个实体" % removed)
	return removed


# ── 出生点 / 到达锚点 ─────────────────────────────────

## 设置出生格（工具与门禁共用）。同值不写、不脏。
func set_spawn_cell(x: int, y: int) -> bool:
	var changed: bool = core.set_spawn(x, y)
	_refresh_canvas()
	if changed:
		_set_status("出生点 → (%d, %d)" % [core.spawn_cell.x, core.spawn_cell.y])
	return changed


func spawn_cell() -> Vector2i:
	return core.spawn_cell


## 加到达锚点；入口 ID 非法 / 重复 / 越界由 core 拒绝并给原因。
func add_arrival(arrival_id: String, x: int, y: int) -> Dictionary:
	var result: Dictionary = core.add_arrival(arrival_id, x, y)
	_refresh_arrivals_panel()
	_refresh_canvas()
	if bool(result.get("ok", false)):
		_set_status("已加入达锚点 %s @ (%d, %d)" % [arrival_id, x, y])
	else:
		_set_status("加入达锚点失败：%s" % _join_errors(result))
	return result


## 删除到达锚点；被本图传送点引用时拒绝（先改传送点，避免留下悬空引用）。
func remove_arrival(arrival_id: String) -> Dictionary:
	var result: Dictionary = core.remove_arrival(arrival_id)
	_refresh_arrivals_panel()
	_refresh_canvas()
	if bool(result.get("ok", false)):
		_set_status("已删除到达锚点 %s" % arrival_id)
	else:
		_set_status("删除到达锚点失败：%s" % _join_errors(result))
	return result


func move_arrival(arrival_id: String, x: int, y: int) -> Dictionary:
	var result: Dictionary = core.move_arrival(arrival_id, x, y)
	_refresh_arrivals_panel()
	_refresh_canvas()
	return result


func arrival_rows() -> Array:
	return core.arrivals()


# ── 选区（框选 / 整块移动 / 整块删除 / 填充）─────────────

## 框选一个矩形（工具与门禁共用的入口）。
func select_rect(x0: int, y0: int, x1: int, y1: int) -> int:
	var count: int = core.select_rect(x0, y0, x1, y1)
	_sync_selection_view()
	_set_status("已选中 %d 格（拖动可整块移动，←↑↓→ 微调，Delete 删除）" % count)
	return count


func select_all() -> int:
	var count: int = core.select_all()
	_sync_selection_view()
	_set_status("已全选 %d 格" % count)
	return count


func clear_selection() -> void:
	core.clear_selection()
	_sync_selection_view()
	_set_status("已取消选区")


func selection_count() -> int:
	return core.selection_count()


## 选区格列表（按行优先，门禁与 UI 都用它判断）。
func selected_cells() -> Array:
	var out: Array = []
	for key_value: Variant in core.selection().keys():
		var index: int = int(key_value)
		out.append(Vector2i(index % core.width, index / core.width))
	return out


func has_selection() -> bool:
	return core.selection_count() > 0


## 整块删除：三层图块 + 附加层一起清，只占一个撤销步。
func delete_selection() -> int:
	if not has_selection():
		_set_status("没有选区：先用「框选」工具拖一个范围")
		return 0
	var changed: int = core.delete_selection()
	_invalidate_cells()
	_sync_selection_view()
	_set_status("已删除选区内容（%d 项）" % changed)
	return changed


## 用当前图块铺满选区（当前图层）。
func fill_selection() -> int:
	if not has_selection():
		_set_status("没有选区：先用「框选」工具拖一个范围")
		return 0
	if _current_tile.is_empty():
		_set_status("填充选区：还没选图块")
		return 0
	var changed: int = core.fill_selection(_current_role,
		str(_current_tile["tile_id"]), int(_current_tile["revision"]))
	_invalidate_cells()
	_sync_selection_view()
	_set_status("已用当前图块铺满选区（%d 格）" % changed)
	return changed


## 整块平移（选区一起走）；越界整块拒绝并说明。
func move_selection(dx: int, dy: int) -> Dictionary:
	if not has_selection():
		_set_status("没有选区：先用「框选」工具拖一个范围")
		return {"ok": false, "moved": 0, "errors": []}
	var result: Dictionary = core.move_selection(dx, dy)
	_invalidate_cells()
	_sync_selection_view()
	if bool(result.get("ok", false)):
		_set_status("整块移动 (%+d, %+d)：%d 格" % [dx, dy, int(result.get("moved", 0))])
	else:
		_set_status("整块移动被拒绝：%s" % _join_errors(result))
	return result


## core 选区 → 画布缓存（每次选区或内容变化后调用）。
func _sync_selection_view() -> void:
	_sel_cells.clear()
	for key_value: Variant in core.selection().keys():
		var index: int = int(key_value)
		_sel_cells.append(Vector2i(index % core.width, index / core.width))
	_refresh_canvas()


# ── 物体库（预设 + 拖放）─────────────────────────────

## 物体库条目（顺序与左侧「物体」页一致）。
func object_entries() -> Array:
	return OBJECT_LIBRARY.entries()


func current_object_id() -> String:
	return str(_current_object.get("id", ""))


## 选中一个预设：同步实体类型下拉；之后用「实体」工具点放会带上预设属性。
func set_current_object(object_id: String) -> Dictionary:
	var entry: Dictionary = OBJECT_LIBRARY.entry(object_id)
	if entry.is_empty():
		_current_object = {}
		_set_status("未知物体：%s" % object_id)
		return {"ok": false, "errors": [MAP_DOC.error("object_unknown", "object", "未知物体：%s" % object_id)]}
	_current_object = entry
	_sync_type_option(str(entry.get("type", "")))
	if object_library != null:
		object_library.call("set_selected", object_id)
	return {"ok": true, "errors": []}


func clear_current_object() -> void:
	_current_object = {}
	if object_library != null:
		object_library.call("set_selected", "")


## 按预设放置（点放与拖放共用同一条落表路径）。
func place_object(object_id: String, x: int, y: int) -> Dictionary:
	var entry: Dictionary = OBJECT_LIBRARY.entry(object_id)
	if entry.is_empty():
		return {"ok": false, "errors": [MAP_DOC.error("object_unknown", "object", "未知物体：%s" % object_id)]}
	var type: String = str(entry.get("type", ""))
	var entity: Dictionary = OBJECT_LIBRARY.make_entity(object_id, x, y, _next_eid(type))
	if entity.is_empty():
		return {"ok": false, "errors": [MAP_DOC.error("object_invalid", "object", "物体定义无效：%s" % object_id)]}
	## 传送点的目标地图是必填项：预设只带「传法」，落点默认指回本图，再让作者改。
	if type == "teleport":
		(entity["props"] as Dictionary)["target_map_key"] = _default_teleport_target()
	var result: Dictionary = core.add_entity(entity)
	if bool(result.get("ok", false)):
		_selected_eid = str(entity.get("eid", ""))
		core.select_entities([_selected_eid])
		_refresh_all()
	return result


## 拖放落点：只放空格，越界 / 未知 / 已有实体都拒绝并说明原因。
func handle_object_drop(object_id: String, cell: Vector2i) -> Dictionary:
	if cell.x < 0 or cell.y < 0 or cell.x >= core.width or cell.y >= core.height:
		_set_status("拖放失败：落点在地图外 (%d, %d)" % [cell.x, cell.y])
		return {"ok": false, "errors": [MAP_DOC.error("object_out_of_bounds", "cell", "落点在地图外：(%d, %d)" % [cell.x, cell.y])]}
	var existing: Dictionary = core.entity_at(cell.x, cell.y)
	if not existing.is_empty():
		select_entity(str(existing.get("eid", "")))
		_set_status("该格已有实体：%s" % str(existing.get("eid", "")))
		return {"ok": false, "errors": [MAP_DOC.error("object_cell_taken", "cell", "该格已有实体")]}
	var picked: Dictionary = set_current_object(object_id)
	if not bool(picked.get("ok", false)):
		return picked
	var result: Dictionary = place_object(object_id, cell.x, cell.y)
	if bool(result.get("ok", false)):
		_set_status("已放置 %s（%s）@ (%d, %d)" % [_selected_eid, OBJECT_LIBRARY.label_of(object_id), cell.x, cell.y])
	else:
		_set_status("拖放失败：%s" % _join_errors(result))
	return result


func _on_object_selected(object_id: String) -> void:
	set_current_object(object_id)
	_set_status("已选物体：%s · 双击或拖到画布放置" % OBJECT_LIBRARY.label_of(object_id))


## 双击：有悬停格就放那儿，否则放地图中心。
func _on_object_activated(object_id: String) -> void:
	var cell: Vector2i = _hover
	if cell.x < 0 or cell.y < 0 or cell.x >= core.width or cell.y >= core.height:
		cell = Vector2i(core.width / 2, core.height / 2)
	handle_object_drop(object_id, cell)


func _on_object_drag_started(object_id: String) -> void:
	_set_status("拖动「%s」：松手放到画布上" % OBJECT_LIBRARY.label_of(object_id))


func _on_object_dropped(object_id: String, cell: Vector2i) -> void:
	handle_object_drop(object_id, cell)


func _on_drop_hover(cell: Vector2i, valid: bool) -> void:
	_set_status("松手放置 @ (%d, %d) · %s" % [cell.x, cell.y, "可放" if valid else "图外，不能放"])


func _sync_type_option(type: String) -> void:
	if entity_type_option == null:
		return
	for i: int in entity_type_option.item_count:
		if entity_type_option.get_item_text(i) == type:
			## select() 不触发 item_selected，不会反过来清掉预设。
			entity_type_option.select(i)
			return


func _on_entity_type_selected(index: int) -> void:
	if entity_type_option == null or index < 0:
		return
	var type: String = entity_type_option.get_item_text(index)
	## 手动换类型时，预设只在同类型下保留，否则退回该类型默认属性。
	if not _current_object.is_empty() and str(_current_object.get("type", "")) != type:
		clear_current_object()


# ── 附加层（挡人 / 挡子弹 / 遮光）─────────────────────

func set_addition_mode(kind: String, on: bool) -> void:
	if not ADDITION_LABELS.has(kind):
		return
	if on:
		_addition_modes[kind] = true
		## 开着框选时点附加层，自动切回画笔：不然左键永远只选框。
		if _current_tool == "select":
			_current_tool = "brush"
			_selection_preview.clear()
			_refresh_tool_buttons()
	else:
		_addition_modes.erase(kind)
	_refresh_addition_buttons()
	_refresh_canvas()
	var names: Array[String] = []
	for key: String in addition_modes():
		names.append(str(ADDITION_LABELS[key]))
	if names.is_empty():
		_set_status("附加层画笔：关闭（左键正常画图块）")
	else:
		_set_status("附加层画笔：%s（左键涂、右键擦）" % " / ".join(names))


func addition_modes() -> Array:
	var out: Array = []
	for kind: String in ADDITION_LABELS.keys():
		if _addition_modes.has(kind):
			out.append(kind)
	return out


func has_addition_mode() -> bool:
	return not _addition_modes.is_empty()


## 画布按格输入：外壳与门禁共用这条路径（坐标换算在外层，这里只认格）。
func handle_cell_press(cell: Vector2i, button_index: int = MOUSE_BUTTON_LEFT, double_click: bool = false) -> void:
	if _current_tool == "select":
		if button_index == MOUSE_BUTTON_RIGHT:
			clear_selection()
			return
		_dragging = true
		_select_start = cell
		_update_selection_preview(cell)
		return
	if _current_tool == "spawn":
		if button_index == MOUSE_BUTTON_LEFT:
			set_spawn_cell(cell.x, cell.y)
		return
	if has_addition_mode():
		if button_index == MOUSE_BUTTON_LEFT and not double_click:
			_dragging = true
			core.begin_stroke()
		_apply_addition_at(cell, button_index != MOUSE_BUTTON_RIGHT)
		return
	if button_index == MOUSE_BUTTON_RIGHT:
		if _current_tool == "entity":
			_create_entity_at(cell)
		elif _current_tool in ["brush", "eraser"]:
			## 右键拖动 = 橡皮：按下就开笔画，拖过的格子由 handle_cell_drag 继续擦。
			_dragging = true
			core.begin_stroke()
			_apply_at(cell, true)
		else:
			erase_cell(cell.x, cell.y)
		return
	if _current_tool == "entity":
		if double_click:
			if core.entity_at(cell.x, cell.y).is_empty():
				_create_entity_at(cell)
			else:
				select_entity(str(core.entity_at(cell.x, cell.y).get("eid", "")))
			return
		_press_entity(cell)
		return
	_on_press(cell)


func handle_cell_drag(cell: Vector2i, button_index: int = MOUSE_BUTTON_LEFT) -> void:
	if not _dragging:
		return
	if _current_tool == "select":
		_update_selection_preview(cell)
		return
	if has_addition_mode():
		_apply_addition_at(cell, button_index != MOUSE_BUTTON_RIGHT)
		return
	if _current_tool == "entity":
		if not _drag_entity.is_empty():
			_move_dragged_entity(cell)
		elif _entity_band_start.x >= 0:
			_update_entity_band(cell)
		return
	if _current_tool in ["brush", "eraser"]:
		## 右键拖动 = 橡皮（文档承诺的"右键=橡皮"）：之前只在按下那一格擦，拖过的地方不动。
		_apply_at(cell, button_index == MOUSE_BUTTON_RIGHT)
	elif button_index != MOUSE_BUTTON_LEFT:
		return
	elif _current_tool in ["line", "rect", "rect_filled"]:
		_update_preview(cell)


func handle_cell_release(cell: Vector2i) -> void:
	if not _dragging:
		return
	if _current_tool == "select":
		_dragging = false
		_selection_preview.clear()
		if _select_start.x >= 0:
			select_rect(_select_start.x, _select_start.y, cell.x, cell.y)
		_select_start = Vector2i(-1, -1)
		return
	if not _drag_entity.is_empty():
		_drag_entity = ""
		_dragging = false
		_drag_start_cell = Vector2i(-1, -1)
		_drag_applied_delta = Vector2i.ZERO
		core.end_stroke()
		_invalidate_cells()
		_refresh_canvas()
		_refresh_inspector()
		return
	if _entity_band_start.x >= 0:
		_finish_entity_band(cell)
		return
	if has_addition_mode():
		_dragging = false
		core.end_stroke()
		_invalidate_cells()
		_refresh_canvas()
		return
	_on_release(cell)


# ── UI 构建 ───────────────────────────────────────────

## 布局：画布铺满整块区域，工具栏 / 图块栏 / 检查器作为**浮层**压在画布上。
## 理由：编辑器是宽屏/大屏工具，画布才是主内容；固定左右栏会让 16:9 屏幕上
## 画布只剩中间一条。浮层可折叠，需要看全图时把面板收起来即可。
##
## 结构：
##   MapEditor(Control, full rect)
##   ├─ CanvasScroll(ScrollContainer, full rect) -> Canvas
##   ├─ TopDock   (顶部：工具栏，可折叠)
##   ├─ LeftDock  (左侧：图层 + 图块/物体，可折叠)
##   ├─ RightDock (右侧：检查器 + 到达锚点，可折叠)
##   └─ PublishPanel(浮层)
func _build_ui() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	## 画布在最底层铺满；浮层后来居上。
	canvas_scroll = ScrollContainer.new()
	canvas_scroll.name = "CanvasScroll"
	canvas_scroll.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(canvas_scroll)
	canvas = EDITOR_CANVAS.new()
	canvas.name = "Canvas"
	canvas.custom_minimum_size = Vector2(CELL_PX * 40, CELL_PX * 30)
	canvas.draw.connect(_on_canvas_draw)
	canvas.gui_input.connect(_on_canvas_input)
	canvas.mouse_filter = Control.MOUSE_FILTER_STOP
	canvas.connect("object_dropped", _on_object_dropped)
	canvas.connect("drop_hover", _on_drop_hover)
	canvas_scroll.add_child(canvas)

	## 顶栏：工具 + 动作 + 图层 + 附加层 + 选区 + 实体 + 缩放，整体是一个可折叠浮层。
	top_dock = _make_dock("TopDock", Control.PRESET_TOP_WIDE)
	## PRESET_TOP_WIDE 只定锚点，宽高仍可被内容撑；显式锁定横向铺满与顶部贴边，
	## 否则 HFlowContainer 拿不到可用宽度，会退化成竖排（实测截图里工具按钮排成一列）。
	top_dock.set_anchors_preset(Control.PRESET_TOP_WIDE, true)
	top_dock.offset_left = 0
	top_dock.offset_right = 0
	top_dock.offset_top = 0
	top_dock.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(top_dock)
	var top_box := VBoxContainer.new()
	top_box.add_theme_constant_override("separation", 4)
	top_dock.add_child(top_box)
	## 常驻只有一行：工具 + 图层 + 面板开关。其余行收进 `advanced_box`。
	var head := HFlowContainer.new()
	head.add_theme_constant_override("h_separation", 4)
	head.add_theme_constant_override("v_separation", 4)
	var tool_row := _build_tool_row()
	## ⚠ 工具行必须横向吃满剩余宽度：它是 `head` 的第一个子节点，默认只拿到最小宽度，
	## HFlow 在 72px 宽里会把 9 个按钮排成竖列（实测顶栏被撑到 400+ 高）。
	tool_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(tool_row)
	head.add_child(_build_layer_row())
	head.add_child(_build_dock_toggles())
	top_box.add_child(head)
	## 进阶行：动作 / 附加层 / 选区 / 实体 / 缩放。默认展开，但一键可收，
	## 因为宽屏下这几行不碍事，窄屏或看全图时收起来能多露出画布。
	advanced_box = VBoxContainer.new()
	advanced_box.name = "AdvancedRows"
	advanced_box.add_theme_constant_override("separation", 4)
	top_box.add_child(advanced_box)
	advanced_box.add_child(_build_action_row())
	advanced_box.add_child(_build_addition_row())
	advanced_box.add_child(_build_selection_row())
	advanced_box.add_child(_build_entity_row())

	## 左侧：图块 / 物体
	left_dock = _make_dock("LeftDock", Control.PRESET_LEFT_WIDE)
	left_dock.custom_minimum_size = Vector2(320, 0)
	add_child(left_dock)
	var left_box := VBoxContainer.new()
	left_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_box.add_theme_constant_override("separation", 4)
	left_dock.add_child(left_box)
	## 左栏两页：图块 / 物体。TabContainer 用子节点名当页签标题。
	var tabs := TabContainer.new()
	tabs.name = "LeftTabs"
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_box.add_child(tabs)
	palette = PALETTE_PANEL.new()
	palette.name = "图块"
	palette.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tabs.add_child(palette)
	palette.tile_selected.connect(_on_tile_selected)
	object_library = LIBRARY_PANEL.new()
	object_library.name = "物体"
	object_library.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tabs.add_child(object_library)
	object_library.connect("object_selected", _on_object_selected)
	object_library.connect("object_activated", _on_object_activated)
	object_library.connect("drag_started", _on_object_drag_started)

	## 右侧：实体检查器 + 到达锚点
	right_dock = _make_dock("RightDock", Control.PRESET_RIGHT_WIDE)
	right_dock.custom_minimum_size = Vector2(280, 0)
	add_child(right_dock)
	right_dock.add_child(_build_inspector())

	## 状态栏：底部一行细条（也压在画布上，避免占掉画布高度）。
	## 用 PanelContainer 垫半透明底：否则文字会直接叠在画布图块上，读不清。
	var status_bar := PanelContainer.new()
	status_bar.name = "StatusBar"
	var status_style := StyleBoxFlat.new()
	status_style.bg_color = Color(0.05, 0.06, 0.08, 0.88)
	status_style.border_color = Color(0.20, 0.22, 0.26, 1.0)
	status_style.border_width_top = 1
	status_style.content_margin_left = 10
	status_style.content_margin_right = 10
	status_style.content_margin_top = 2
	status_style.content_margin_bottom = 2
	status_bar.add_theme_stylebox_override("panel", status_style)
	status_bar.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	status_bar.offset_top = -24
	status_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(status_bar)
	status_label = Label.new()
	status_label.name = "Status"
	status_label.text = "就绪"
	status_label.clip_text = true
	status_bar.add_child(status_label)

	## 顶栏最后抬到最上层：它和左右浮层在视觉上有交界，被侧栏盖住会显得按钮缺一块。
	if top_dock != null:
		move_child(top_dock, get_child_count() - 1)

	add_child(_build_publish_panel())

	palette.setup()
	object_library.call("setup")
	_sync_dock_insets()
	## 顶栏高度要等布局算完才准：首帧的 size 是内容最小尺寸（实测 28），不是最终 153。
	## 用 resized 信号兜住"什么时候算完"，比 defer 一帧更可靠。
	if top_dock != null and not top_dock.resized.is_connected(_sync_dock_insets):
		top_dock.resized.connect(_sync_dock_insets)
	call_deferred("_sync_dock_insets")


## 浮层 dock：锚到某一侧、带半透明底，视觉上与画布区分。
func _make_dock(dock_name: String, preset: int) -> PanelContainer:
	var dock := PanelContainer.new()
	dock.name = dock_name
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.06, 0.07, 0.09, 0.92)
	style.border_color = Color(0.22, 0.24, 0.29, 1.0)
	style.set_border_width_all(1)
	style.content_margin_left = 8
	style.content_margin_right = 8
	style.content_margin_top = 6
	style.content_margin_bottom = 6
	dock.add_theme_stylebox_override("panel", style)
	dock.set_anchors_and_offsets_preset(preset)
	## ⚠ 锚点只定"贴哪边"，PanelContainer 仍会按内容收缩。顶部铺满要额外把右锚拉到 1.0；
	## `PRESET_TOP_WIDE` 虽然设了 anchor_right=1，但 PanelContainer 的最小尺寸计算会让
	## HFlowContainer 在窄容器里退化成竖排（实测：工具按钮排成一列，顶栏高 400+）。
	## 这里显式写死四个 offset 并给子内容一个"宽度跟随父"的钩子。
	if preset == Control.PRESET_TOP_WIDE:
		dock.anchor_left = 0.0
		dock.anchor_right = 1.0
		dock.anchor_top = 0.0
		dock.anchor_bottom = 0.0
		dock.offset_left = 0
		dock.offset_right = 0
		dock.offset_top = 0
		dock.offset_bottom = 0
	elif preset == Control.PRESET_RIGHT_WIDE:
		## `PRESET_RIGHT_WIDE` 把左右锚点都设成 1.0，宽度 = offset_right - offset_left = 0，
		## 面板被压成一条线（实测右栏整块看不见）。显式给固定宽度：左锚拉到 1、再向里推。
		dock.anchor_left = 1.0
		dock.anchor_right = 1.0
		dock.anchor_top = 0.0
		dock.anchor_bottom = 1.0
		dock.offset_right = 0
		dock.offset_left = -320
		dock.offset_top = 0
		dock.offset_bottom = 0
	elif preset == Control.PRESET_LEFT_WIDE:
		## 左栏同理：给固定宽度，避免被内容撑开后盖住画布中线。
		dock.anchor_left = 0.0
		dock.anchor_right = 0.0
		dock.anchor_top = 0.0
		dock.anchor_bottom = 1.0
		dock.offset_left = 0
		dock.offset_right = 320
		dock.offset_top = 0
		dock.offset_bottom = 0
	dock.mouse_filter = Control.MOUSE_FILTER_STOP
	return dock


## 顶栏里的三个折叠开关：画布被压住时一键收起面板看全图。
func _build_dock_toggles() -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	var label := Label.new()
	label.text = "面板："
	row.add_child(label)
	for spec: Variant in [
		["left", "图块栏"], ["right", "检查器"], ["top", "工具栏"],
	]:
		var item: Array = spec
		var button := Button.new()
		button.text = str(item[1])
		button.toggle_mode = true
		button.button_pressed = true
		button.pressed.connect(toggle_dock.bind(str(item[0])))
		row.add_child(button)
		dock_toggles[str(item[0])] = button
	## 顶栏进阶行开关：收起后顶栏只剩一行工具。
	advanced_toggle = Button.new()
	advanced_toggle.text = "更多"
	advanced_toggle.toggle_mode = true
	advanced_toggle.button_pressed = true
	advanced_toggle.tooltip_text = "展开/收起动作、附加层、选区、实体等进阶行"
	advanced_toggle.pressed.connect(toggle_advanced_rows)
	row.add_child(advanced_toggle)
	return row


## 展开/收起顶栏进阶行。门禁直接调；返回收起后是否可见。
func toggle_advanced_rows(visible_override: Variant = null) -> bool:
	if advanced_box == null:
		return false
	var want: bool = (not advanced_box.visible) if visible_override == null else bool(visible_override)
	advanced_box.visible = want
	if advanced_toggle != null:
		advanced_toggle.set_pressed_no_signal(want)
	if top_dock != null:
		top_dock.reset_size()
	## 顶栏高度变了，左右浮层的起点要跟着挪；否则收起后中间留一条空档。
	_sync_dock_insets()
	return want


func advanced_rows_visible() -> bool:
	return advanced_box != null and advanced_box.visible


## 折叠/展开某个 dock。门禁直接调这个，不点按钮。
func toggle_dock(name_key: String, visible_override: Variant = null) -> bool:
	var dock: Control = _dock_for(name_key)
	var button: Variant = dock_toggles.get(name_key, null)
	if dock == null:
		return false
	var want: bool = (not dock.visible) if visible_override == null else bool(visible_override)
	dock.visible = want
	if button is Button:
		(button as Button).set_pressed_no_signal(want)
	_sync_dock_insets()
	_refresh_canvas()
	return want


func dock_visible(name_key: String) -> bool:
	var dock: Control = _dock_for(name_key)
	return dock != null and dock.visible


func _dock_for(name_key: String) -> Control:
	match name_key:
		"left":
			return left_dock
		"right":
			return right_dock
		"top":
			return top_dock
		_:
			return null


## 画布底边/左右留出状态栏与浮层的位置，避免最后一行被压住。
## 浮层是覆盖式，画布本身仍铺满；这里只让 ScrollContainer 的内边距避让状态栏。
func _sync_dock_insets() -> void:
	if canvas_scroll == null:
		return
	canvas_scroll.offset_bottom = -26.0
	## 左右浮层从顶栏下方开始：否则左栏会把顶栏盖住（子节点顺序决定 z 序，后加的在上面）。
	## 顶栏收起进阶行后高度会变小，这里跟着同步，避免中间留一条空档。
	var top_height: float = 0.0 if (top_dock == null or not top_dock.visible) else top_dock.size.y
	if left_dock != null and left_dock.visible:
		left_dock.offset_top = top_height
	if right_dock != null and right_dock.visible:
		right_dock.offset_top = top_height
		## 底边避让状态栏：否则"应用修改/删除实体"两个按钮会被压在状态条底下。
		right_dock.offset_bottom = -26.0


func _build_layer_row() -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	for role: String in CORE.ROLES:
		var button := Button.new()
		button.text = role
		button.toggle_mode = true
		button.pressed.connect(set_active_layer.bind(role))
		row.add_child(button)
		layer_buttons[role] = button
	return row


## 工具行：九个画图工具。常驻顶栏第一行。
func _build_tool_row() -> Control:
	var tools := HFlowContainer.new()
	tools.add_theme_constant_override("h_separation", 4)
	tools.add_theme_constant_override("v_separation", 4)
	for tool: String in TOOL_ORDER:
		var button := Button.new()
		button.text = str(TOOL_LABELS[tool])
		button.toggle_mode = true
		button.pressed.connect(set_tool.bind(tool))
		tools.add_child(button)
		tool_buttons[tool] = button
	return tools


## 动作行：撤销/重做/保存/校验/发布/试玩 + 实体类型 + 缩放。
func _build_action_row() -> Control:
	var actions := HFlowContainer.new()
	actions.add_theme_constant_override("h_separation", 4)
	actions.add_theme_constant_override("v_separation", 4)
	var undo_button := Button.new()
	undo_button.text = "撤销"
	undo_button.pressed.connect(undo)
	actions.add_child(undo_button)
	var redo_button := Button.new()
	redo_button.text = "重做"
	redo_button.pressed.connect(redo)
	actions.add_child(redo_button)
	var save_button := Button.new()
	save_button.text = "保存"
	save_button.pressed.connect(save_map)
	actions.add_child(save_button)
	var check_button := Button.new()
	check_button.text = "校验"
	check_button.pressed.connect(validate_map)
	actions.add_child(check_button)
	var publish_button := Button.new()
	publish_button.text = "发布…"
	publish_button.pressed.connect(open_publish_panel)
	actions.add_child(publish_button)
	var playtest_button := Button.new()
	playtest_button.text = "试玩 ▶"
	playtest_button.tooltip_text = "把当前地图写成临时文件，另开一个窗口跑起来（不影响编辑器）"
	playtest_button.pressed.connect(playtest)
	actions.add_child(playtest_button)

	entity_type_option = OptionButton.new()
	for type: Variant in MAP_DOC.ENTITY_SCHEMAS.keys():
		entity_type_option.add_item(str(type))
	entity_type_option.tooltip_text = "实体工具放置的类型；左侧「物体」页可选带属性的预设"
	entity_type_option.item_selected.connect(_on_entity_type_selected)
	actions.add_child(entity_type_option)

	## 缩放：`_zoom` 之前只有读取点、没有入口，画布永远 100%。给 4 档 + 当前倍率。
	var zoom_out := Button.new()
	zoom_out.text = "－"
	zoom_out.tooltip_text = "缩小画布"
	zoom_out.pressed.connect(set_zoom.bind(_zoom / ZOOM_STEP))
	actions.add_child(zoom_out)
	zoom_label = Label.new()
	zoom_label.text = "100%"
	zoom_label.custom_minimum_size = Vector2(52, 0)
	zoom_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	actions.add_child(zoom_label)
	var zoom_in := Button.new()
	zoom_in.text = "＋"
	zoom_in.tooltip_text = "放大画布"
	zoom_in.pressed.connect(set_zoom.bind(_zoom * ZOOM_STEP))
	actions.add_child(zoom_in)
	return actions


## 附加层开关行：独立开关（可同时开），与图块工具互不影响。
func _build_addition_row() -> Control:
	var row := HFlowContainer.new()
	row.add_theme_constant_override("h_separation", 4)
	row.add_theme_constant_override("v_separation", 4)
	var label := Label.new()
	label.text = "附加层："
	row.add_child(label)
	for kind: String in ADDITION_LABELS.keys():
		var button := Button.new()
		button.text = str(ADDITION_LABELS[kind])
		button.toggle_mode = true
		button.tooltip_text = "开启后用左键涂、右键擦这一层；不影响图块"
		button.pressed.connect(_on_addition_toggle.bind(kind))
		row.add_child(button)
		addition_buttons[kind] = button
	return row


func _on_addition_toggle(kind: String) -> void:
	var button: Variant = addition_buttons.get(kind, null)
	set_addition_mode(kind, button != null and (button as Button).button_pressed)


## 选区工具行：整块操作全部走外壳公开 API（不依赖键盘焦点）。
func _build_selection_row() -> Control:
	var row := HFlowContainer.new()
	row.add_theme_constant_override("h_separation", 4)
	row.add_theme_constant_override("v_separation", 4)
	var label := Label.new()
	label.text = "选区："
	row.add_child(label)
	var all_button := Button.new()
	all_button.text = "全选"
	all_button.tooltip_text = "选中整张地图"
	all_button.pressed.connect(select_all)
	row.add_child(all_button)
	var fill_button := Button.new()
	fill_button.text = "填充"
	fill_button.tooltip_text = "用当前图层 + 当前图块铺满选区"
	fill_button.pressed.connect(fill_selection)
	row.add_child(fill_button)
	var delete_button := Button.new()
	delete_button.text = "删除"
	delete_button.tooltip_text = "清空选区内三层图块与附加层（可一步撤销）"
	delete_button.pressed.connect(delete_selection)
	row.add_child(delete_button)
	for spec: Variant in [["←", -1, 0], ["↑", 0, -1], ["↓", 0, 1], ["→", 1, 0]]:
		var item: Array = spec
		var button := Button.new()
		button.text = str(item[0])
		button.custom_minimum_size = Vector2(30, 0)
		button.tooltip_text = "整块移动一格"
		button.pressed.connect(move_selection.bind(int(item[1]), int(item[2])))
		row.add_child(button)
	var cancel_button := Button.new()
	cancel_button.text = "取消"
	cancel_button.tooltip_text = "取消选区"
	cancel_button.pressed.connect(clear_selection)
	row.add_child(cancel_button)
	return row


## 实体行：实体多选的对齐 / 分布 / 组移动 / 删除。全部走公开 API，不依赖键盘焦点。
func _build_entity_row() -> Control:
	var row := HFlowContainer.new()
	row.add_theme_constant_override("h_separation", 4)
	row.add_theme_constant_override("v_separation", 4)
	var label := Label.new()
	label.text = "实体："
	row.add_child(label)
	var all_button := Button.new()
	all_button.text = "全选"
	all_button.tooltip_text = "选中全部实体"
	all_button.pressed.connect(select_all_entities)
	row.add_child(all_button)
	## 对齐：6 个模式直接铺成小按钮（左/右/上/下/横中/纵中）。
	for spec: Variant in [
		["left", "左对齐"], ["right", "右对齐"], ["top", "上对齐"],
		["bottom", "下对齐"], ["center_x", "水平居中"], ["center_y", "垂直居中"],
	]:
		var item: Array = spec
		var button := Button.new()
		button.text = str(item[1])
		button.tooltip_text = "按选区外接矩形对齐（至少 2 个实体）"
		button.pressed.connect(align_entities.bind(str(item[0])))
		row.add_child(button)
	var dist_x := Button.new()
	dist_x.text = "横向等距"
	dist_x.tooltip_text = "两端不动，中间实体横向均分（至少 3 个）"
	dist_x.pressed.connect(distribute_entities.bind("x"))
	row.add_child(dist_x)
	var dist_y := Button.new()
	dist_y.text = "纵向等距"
	dist_y.tooltip_text = "两端不动，中间实体纵向均分（至少 3 个）"
	dist_y.pressed.connect(distribute_entities.bind("y"))
	row.add_child(dist_y)
	var copy_button := Button.new()
	copy_button.text = "复制"
	copy_button.tooltip_text = "复制选中实体（可在另一张图粘贴）"
	copy_button.pressed.connect(copy_entities)
	row.add_child(copy_button)
	var paste_button := Button.new()
	paste_button.text = "粘贴"
	paste_button.tooltip_text = "粘贴到 +1 格"
	paste_button.pressed.connect(paste_entities)
	row.add_child(paste_button)
	var dup_button := Button.new()
	dup_button.text = "原地复制"
	dup_button.tooltip_text = "复制并立刻粘贴到 +1 格"
	dup_button.pressed.connect(duplicate_selected_entities)
	row.add_child(dup_button)
	for spec2: Variant in [["←", -1, 0], ["↑", 0, -1], ["↓", 0, 1], ["→", 1, 0]]:
		var item2: Array = spec2
		var button2 := Button.new()
		button2.text = str(item2[0])
		button2.custom_minimum_size = Vector2(30, 0)
		button2.tooltip_text = "选中实体整体移动一格"
		button2.pressed.connect(move_selected_entities.bind(int(item2[1]), int(item2[2])))
		row.add_child(button2)
	var delete_button := Button.new()
	delete_button.text = "删除"
	delete_button.tooltip_text = "删除全部选中实体（可一步撤销）"
	delete_button.pressed.connect(delete_selected_entities)
	row.add_child(delete_button)
	var clear_button := Button.new()
	clear_button.text = "取消"
	clear_button.tooltip_text = "取消实体选择"
	clear_button.pressed.connect(clear_entity_selection)
	row.add_child(clear_button)
	return row


# ── 发布面板 ─────────────────────────────────────────

## 发布字段：[键, 标签, 默认值来源]。默认值只在字段为空时填，避免覆盖用户已改的内容。
const PUBLISH_FIELD_SPECS: Array = [
	["mod_id", "模组 ID（小写 author.mod）", ""],
	["mod_name", "模组名", ""],
	["version", "版本（MAJOR.MINOR.PATCH）", "1.0.0"],
	["author", "作者", ""],
	["campaign_name", "战役名", ""],
]


func _build_publish_panel() -> Control:
	var panel := PanelContainer.new()
	panel.name = "PublishPanel"
	panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	panel.visible = false
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.06, 0.08, 0.94)
	style.border_color = Color(0.25, 0.28, 0.33, 1.0)
	style.set_border_width_all(1)
	panel.add_theme_stylebox_override("panel", style)

	var margin := MarginContainer.new()
	for side: String in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 24)
	panel.add_child(margin)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	margin.add_child(box)

	var title := Label.new()
	title.text = "发布为模组"
	box.add_child(title)

	var hint := Label.new()
	hint.text = "把当前地图与一个单关战役打成模组包并安装到本机。本版模组只在游戏启动时加载，所以发布后需要重启游戏，才能在战役选择里看到。"
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(hint)

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 12)
	grid.add_theme_constant_override("v_separation", 6)
	box.add_child(grid)
	for spec: Variant in PUBLISH_FIELD_SPECS:
		var row: Array = spec
		var label := Label.new()
		label.text = str(row[1])
		grid.add_child(label)
		var edit := LineEdit.new()
		edit.name = "Field_%s" % str(row[0])
		edit.custom_minimum_size = Vector2(360, 0)
		edit.placeholder_text = str(row[2])
		grid.add_child(edit)
		_publish_fields[str(row[0])] = edit

	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 8)
	var confirm := Button.new()
	confirm.text = "打包并安装"
	confirm.pressed.connect(_on_publish_pressed)
	buttons.add_child(confirm)
	var cancel := Button.new()
	cancel.text = "关闭"
	cancel.pressed.connect(close_publish_panel)
	buttons.add_child(cancel)
	box.add_child(buttons)

	publish_result_label = Label.new()
	publish_result_label.name = "PublishResult"
	publish_result_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	publish_result_label.custom_minimum_size = Vector2(0, 140)
	publish_result_label.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	box.add_child(publish_result_label)

	publish_panel = panel
	return panel


func open_publish_panel() -> void:
	if publish_panel == null:
		return
	_fill_publish_defaults()
	publish_panel.visible = true


func close_publish_panel() -> void:
	if publish_panel != null:
		publish_panel.visible = false


func is_publish_panel_open() -> bool:
	return publish_panel != null and publish_panel.visible


func publish_field(key: String) -> String:
	var edit: Variant = _publish_fields.get(key, null)
	return "" if edit == null else (edit as LineEdit).text.strip_edges()


func set_publish_field(key: String, value: String) -> void:
	var edit: Variant = _publish_fields.get(key, null)
	if edit != null:
		(edit as LineEdit).text = value


func publish_fields() -> Dictionary:
	var out: Dictionary = {}
	for key: Variant in _publish_fields.keys():
		out[str(key)] = publish_field(str(key))
	return out


## 最近一次发布结果（无则空字典）。UI 与门禁都从这里读，避免各自解析文案。
func last_publish_result() -> Dictionary:
	return _publish_result.duplicate(true)


func _fill_publish_defaults() -> void:
	if core == null:
		return
	var mod_part: String = str(core.map_id).split(":", true, 1)[0]
	var defaults: Dictionary = {
		"mod_id": mod_part,
		"mod_name": core.map_name,
		"version": "1.0.0",
		"author": "匿名作者",
		"campaign_name": core.map_name,
	}
	for key: Variant in defaults.keys():
		if publish_field(str(key)).is_empty():
			set_publish_field(str(key), str(defaults[key]))


func _on_publish_pressed() -> void:
	publish_map()


## 打包并安装当前地图。opts 只给门禁工具改输出目录/模组根；正常调用留空。
func publish_map(opts: Dictionary = {}) -> Dictionary:
	if core == null:
		_publish_result = {"ok": false, "errors": [PUBLISHER.error("no_map", "", "还没有打开或新建地图")]}
		_show_publish_result()
		return _publish_result
	_fill_publish_defaults()
	var check: Dictionary = core.validate()
	if not bool(check.get("ok", false)):
		_publish_result = {"ok": false, "errors": check.get("errors", [])}
		_show_publish_result()
		return _publish_result
	var input: Dictionary = {
		"mod_id": publish_field("mod_id"),
		"mod_name": publish_field("mod_name"),
		"version": publish_field("version"),
		"author": publish_field("author"),
		"campaign": {
			"local_id": "campaign",
			"name": publish_field("campaign_name"),
			"description": "",
			"index": 0,
		},
		"maps": [{"local_id": core.local_id(), "doc": core.to_doc()}],
	}
	_publish_result = PUBLISHER.new().publish(input, opts)
	_show_publish_result()
	return _publish_result


func _show_publish_result() -> void:
	var ok: bool = bool(_publish_result.get("ok", false))
	var lines: Array[String] = []
	if ok:
		lines.append("发布成功。")
		lines.append("包文件：%s" % str(_publish_result.get("zip_path", "")))
		var install: Dictionary = _publish_result.get("install", {})
		lines.append("安装目录：%s" % str(install.get("dir", "")))
		if bool(install.get("reused", false)):
			lines.append("（内容与已安装版本一致，直接复用）")
		lines.append("重启游戏后，在战役选择里会出现《%s》。" % publish_field("campaign_name"))
		lines.append("要停用或卸载，双击根目录「打开模组管理.cmd」；改动同样在重启后生效。")
	else:
		lines.append("发布失败：")
		for item: Variant in _publish_result.get("errors", []):
			if item is Dictionary:
				lines.append("· %s %s" % [str((item as Dictionary).get("path", "")), str((item as Dictionary).get("message", ""))])
			else:
				lines.append("· %s" % str(item))
	var text: String = "\n".join(lines)
	if publish_result_label != null:
		publish_result_label.text = text
	if status_label != null:
		status_label.text = "发布成功" if ok else "发布失败"


func _build_inspector() -> Control:
	var panel := VBoxContainer.new()
	panel.custom_minimum_size = Vector2(260, 0)
	panel.add_theme_constant_override("separation", 6)
	inspector_title = Label.new()
	inspector_title.text = "实体：未选中"
	panel.add_child(inspector_title)

	## 到达锚点区：跨图传送依赖它，之前只有 core API 没有界面。
	var arrivals_title := Label.new()
	arrivals_title.text = "到达锚点"
	panel.add_child(arrivals_title)
	var arrival_add := HBoxContainer.new()
	arrival_add.add_theme_constant_override("separation", 4)
	arrival_id_edit = LineEdit.new()
	arrival_id_edit.name = "ArrivalId"
	arrival_id_edit.placeholder_text = "入口 ID（west）"
	arrival_id_edit.custom_minimum_size = Vector2(110, 0)
	arrival_add.add_child(arrival_id_edit)
	var add_button := Button.new()
	add_button.text = "加到出生点"
	add_button.tooltip_text = "用输入框的 ID，在出生点格建一个到达锚点（之后可改坐标）"
	add_button.pressed.connect(_on_add_arrival_pressed)
	arrival_add.add_child(add_button)
	panel.add_child(arrival_add)
	arrivals_box = VBoxContainer.new()
	arrivals_box.name = "Arrivals"
	arrivals_box.add_theme_constant_override("separation", 2)
	panel.add_child(arrivals_box)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	panel.add_child(scroll)
	inspector_box = VBoxContainer.new()
	inspector_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	inspector_box.add_theme_constant_override("separation", 4)
	scroll.add_child(inspector_box)

	var apply_button := Button.new()
	apply_button.text = "应用修改"
	apply_button.name = "ApplyButton"
	apply_button.pressed.connect(_on_apply_pressed)
	panel.add_child(apply_button)
	var delete_button := Button.new()
	delete_button.text = "删除实体"
	delete_button.pressed.connect(delete_selected_entity)
	panel.add_child(delete_button)
	return panel


## 「应用修改」按当前模式分派：批量（多选同类型）走 patch，单选走 update_entity。
func _on_apply_pressed() -> void:
	if not _bulk_fields.is_empty():
		apply_bulk_props()
	else:
		apply_inspector()


# ── 画布 ──────────────────────────────────────────────

func _refresh_all() -> void:
	_invalidate_cells()
	if canvas != null:
		canvas.custom_minimum_size = Vector2(CELL_PX * maxi(core.width, 1), CELL_PX * maxi(core.height, 1)) * _zoom
		canvas.call("set_cell_size", float(CELL_PX) * _zoom)
		canvas.call("set_grid", Vector2i(core.width, core.height))
		canvas.queue_redraw()
	_refresh_layer_buttons()
	_refresh_tool_buttons()
	_refresh_addition_buttons()
	_refresh_arrivals_panel()
	if zoom_label != null:
		zoom_label.text = "%d%%" % roundi(_zoom * 100.0)
	_sync_selection_view()
	_refresh_inspector()
	_set_status("%s · %d×%d · %d 格 · 实体 %d · 附加层 %d" % [
		core.map_name, core.width, core.height, core.filled_count(),
		core.entities().size(), core.addition_count()])


func _refresh_canvas() -> void:
	if canvas != null:
		canvas.queue_redraw()


## 任何改格之后调用：丢弃画布用的按层缓存（绘制回调里不再逐格 cell_at）。
func _invalidate_cells() -> void:
	_cells_cache.clear()
	_addition_cache.clear()


func _refresh_layer_buttons() -> void:
	for role: Variant in layer_buttons.keys():
		var button: Button = layer_buttons[role]
		button.set_pressed_no_signal(str(role) == _current_role)


func _refresh_tool_buttons() -> void:
	for tool: Variant in tool_buttons.keys():
		var button: Button = tool_buttons[tool]
		button.set_pressed_no_signal(str(tool) == _current_tool)


func _refresh_addition_buttons() -> void:
	for kind: Variant in addition_buttons.keys():
		var button: Button = addition_buttons[kind]
		button.set_pressed_no_signal(_addition_modes.has(str(kind)))


func _on_tile_selected(tile_id: String, revision: int) -> void:
	set_tile(tile_id, revision)


## 到达锚点列表：每行 ID + 坐标（可编辑）+ 删除；被传送点引用的行标出引用者。
func _refresh_arrivals_panel() -> void:
	if arrivals_box == null:
		return
	for child: Node in arrivals_box.get_children():
		arrivals_box.remove_child(child)
		child.queue_free()
	var rows: Array = core.arrivals()
	if rows.is_empty():
		var hint := Label.new()
		hint.text = "还没有到达锚点（跨图传送要用它）"
		hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		arrivals_box.add_child(hint)
		return
	for row_value: Variant in rows:
		var row: Dictionary = row_value
		var line := HBoxContainer.new()
		line.add_theme_constant_override("separation", 4)
		var arrival_id: String = str(row.get("arrival_id", ""))
		var name_label := Label.new()
		var users: Array[String] = core.arrival_referrers(arrival_id)
		name_label.text = arrival_id if users.is_empty() else "%s（被 %s 引用）" % [arrival_id, ", ".join(users)]
		name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_label.clip_text = true
		line.add_child(name_label)
		var x_edit := LineEdit.new()
		x_edit.name = "X_%s" % arrival_id
		x_edit.text = str(int(row.get("x", 0)))
		x_edit.custom_minimum_size = Vector2(48, 0)
		line.add_child(x_edit)
		var y_edit := LineEdit.new()
		y_edit.name = "Y_%s" % arrival_id
		y_edit.text = str(int(row.get("y", 0)))
		y_edit.custom_minimum_size = Vector2(48, 0)
		line.add_child(y_edit)
		var apply := Button.new()
		apply.text = "移动"
		apply.custom_minimum_size = Vector2(52, 0)
		apply.pressed.connect(_on_move_arrival_pressed.bind(arrival_id, x_edit, y_edit))
		line.add_child(apply)
		var remove := Button.new()
		remove.text = "删除"
		remove.custom_minimum_size = Vector2(52, 0)
		remove.disabled = not users.is_empty()
		remove.tooltip_text = "仍被传送点引用，先改传送点" if not users.is_empty() else ""
		remove.pressed.connect(remove_arrival.bind(arrival_id))
		line.add_child(remove)
		arrivals_box.add_child(line)


func _on_add_arrival_pressed() -> void:
	if arrival_id_edit == null:
		return
	var arrival_id: String = arrival_id_edit.text.strip_edges().to_lower()
	if arrival_id.is_empty():
		_set_status("请先输入入口 ID（小写字母/数字/下划线）")
		return
	var spawn: Vector2i = core.spawn_cell
	var result: Dictionary = add_arrival(arrival_id, spawn.x, spawn.y)
	if bool(result.get("ok", false)):
		arrival_id_edit.text = ""


func _on_move_arrival_pressed(arrival_id: String, x_edit: LineEdit, y_edit: LineEdit) -> void:
	var x: int = int(x_edit.text.strip_edges().to_int())
	var y: int = int(y_edit.text.strip_edges().to_int())
	var result: Dictionary = move_arrival(arrival_id, x, y)
	if not bool(result.get("ok", false)):
		_set_status("移动锚点失败：%s" % _join_errors(result))


## 画布绘制：图层按 ground→decor→upper 叠加，当前层全不透明、其余层压暗，
## 再叠加笔画预览、出生点、入口与实体标记。
func _on_canvas_draw() -> void:
	var cell_size: float = float(CELL_PX) * _zoom
	canvas.draw_rect(Rect2(Vector2.ZERO, Vector2(core.width, core.height) * cell_size), Color(0.10, 0.10, 0.12))
	for role: String in CORE.ROLES:
		var modulate: Color = Color.WHITE if role == _current_role else Color(1, 1, 1, 0.45)
		for key_value: Variant in _painted_cells(role):
			var pair: Array = key_value
			var cell: Vector2i = pair[0]
			var texture: Texture2D = _thumb_for(str((pair[1] as Dictionary).get("tile_id", "")))
			if texture == null:
				continue
			canvas.draw_texture_rect(texture, Rect2(Vector2(cell) * cell_size, Vector2(cell_size, cell_size)), false, modulate)
	## 附加层：开启中的层更亮（提示"现在涂这个"），未开启的只留淡色底，避免盖住图块。
	for kind: String in ADDITION_LABELS.keys():
		var base: Color = ADDITION_COLORS[kind]
		var fill := Color(base.r, base.g, base.b, 0.34 if _addition_modes.has(kind) else 0.12)
		var edge := Color(base.r, base.g, base.b, 0.85 if _addition_modes.has(kind) else 0.35)
		for index_value: Variant in _painted_additions(kind):
			var index: int = int(index_value)
			var rect := Rect2(Vector2(Vector2i(index % core.width, index / core.width)) * cell_size,
				Vector2(cell_size, cell_size))
			canvas.draw_rect(rect, fill, true)
			canvas.draw_rect(rect, edge, false, 1.0)
	var grid_color := Color(1, 1, 1, 0.06)
	for x: int in core.width + 1:
		canvas.draw_line(Vector2(x * cell_size, 0), Vector2(x * cell_size, core.height * cell_size), grid_color)
	for y: int in core.height + 1:
		canvas.draw_line(Vector2(0, y * cell_size), Vector2(core.width * cell_size, y * cell_size), grid_color)
	## 选区：淡蓝底 + 外框；拖拽中的预览只画描边（还没真正落选）。
	if not _sel_cells.is_empty():
		var sel_min := Vector2i(1 << 20, 1 << 20)
		var sel_max := Vector2i(-1, -1)
		for cell: Vector2i in _sel_cells:
			canvas.draw_rect(Rect2(Vector2(cell) * cell_size, Vector2(cell_size, cell_size)),
				Color(0.30, 0.85, 1.0, 0.20))
			sel_min = Vector2i(mini(sel_min.x, cell.x), mini(sel_min.y, cell.y))
			sel_max = Vector2i(maxi(sel_max.x, cell.x), maxi(sel_max.y, cell.y))
		canvas.draw_rect(Rect2(Vector2(sel_min) * cell_size,
			Vector2(sel_max - sel_min + Vector2i.ONE) * cell_size), Color(0.35, 0.90, 1.0, 0.95), false, 2.0)
	for cell: Vector2i in _selection_preview:
		canvas.draw_rect(Rect2(Vector2(cell) * cell_size, Vector2(cell_size, cell_size)), Color(0.35, 0.90, 1.0, 0.40), false, 1.0)
	for cell: Vector2i in _stroke_preview:
		canvas.draw_rect(Rect2(Vector2(cell) * cell_size, Vector2(cell_size, cell_size)), Color(1.0, 0.85, 0.2, 0.45))
	var spawn: Rect2 = Rect2(Vector2(core.spawn_cell) * cell_size, Vector2(cell_size, cell_size))
	canvas.draw_rect(spawn, Color(0.2, 0.8, 1.0, 0.9), false, 2.0)
	## 到达锚点：绿色菱形框 + 内缩方框，与出生点（蓝）区分。
	for arrival_value: Variant in core.arrivals():
		var arrival: Dictionary = arrival_value
		var a_origin := Vector2(int(arrival.get("x", 0)), int(arrival.get("y", 0))) * cell_size
		var a_box := Rect2(a_origin + Vector2(6, 6), Vector2(cell_size - 12, cell_size - 12))
		canvas.draw_rect(a_box, Color(0.35, 0.95, 0.55, 0.85), false, 2.0)
	for entity_value: Variant in core.entities():
		var entity: Dictionary = entity_value
		var origin := Vector2(int(entity.get("x", 0)), int(entity.get("y", 0))) * cell_size
		var box := Rect2(origin + Vector2(2, 2), Vector2(cell_size - 4, cell_size - 4))
		var eid: String = str(entity.get("eid", ""))
		var focus: bool = eid == _selected_eid
		var selected: bool = core.is_entity_selected(eid)
		var color := Color(1.0, 0.4, 0.9, 0.95) if focus else Color(1.0, 0.85, 0.35, 0.9) if selected else Color(1.0, 0.6, 0.2, 0.8)
		canvas.draw_rect(box, color, false, 2.0 if selected else 1.0)
		## 多选中的实体再叠一层淡底，和单选焦点区分开。
		if selected:
			canvas.draw_rect(box, Color(1.0, 0.85, 0.35, 0.16))
	if _hover.x >= 0 and _hover.x < core.width and _hover.y >= 0 and _hover.y < core.height:
		canvas.draw_rect(Rect2(Vector2(_hover) * cell_size, Vector2(cell_size, cell_size)), Color(1, 1, 1, 0.7), false, 1.0)


## 取某层已画格子，返回 [[Vector2i, {tile_id}], ...]；避免在绘制回调里逐格 cell_at。
func _painted_cells(role: String) -> Array:
	if _cells_cache.has(role):
		return _cells_cache[role]
	var out: Array = []
	var store: Dictionary = core.filled_cells(role)
	for key_value: Variant in store.keys():
		var index: int = int(key_value)
		out.append([Vector2i(index % core.width, index / core.width), store[key_value]])
	_cells_cache[role] = out
	return out


## 取某附加层已涂格子（cell_index 列表）；与图块缓存一样按层缓存，改动才失效。
func _painted_additions(kind: String) -> Array:
	if _addition_cache.has(kind):
		return _addition_cache[kind]
	var out: Array = []
	var store: Dictionary = core.additions(kind)
	for key: Variant in store.keys():
		out.append(int(key))
	_addition_cache[kind] = out
	return out


func _thumb_for(tile_id: String) -> Texture2D:
	if tile_id.is_empty():
		return null
	if _thumb_cache.has(tile_id):
		return _thumb_cache[tile_id]
	var tile: Dictionary = TILE_CATALOG.get_tile(tile_id)
	var texture: Texture2D = TILE_CATALOG.thumbnail_texture(tile) if not tile.is_empty() else null
	_thumb_cache[tile_id] = texture
	return texture


func _on_canvas_input(event: InputEvent) -> void:
	if not (event is InputEventMouse):
		return
	var mouse: InputEventMouse = event
	var cell_size: float = float(CELL_PX) * _zoom
	var cell := Vector2i(floori(mouse.position.x / cell_size), floori(mouse.position.y / cell_size))
	if cell != _hover:
		_hover = cell
		if _dragging and _drag_entity.is_empty() and not has_addition_mode() \
				and _current_tool in ["line", "rect", "rect_filled"]:
			_update_preview(cell)
		elif status_label != null:
			_set_status("坐标 (%d, %d) · 层 %s" % [cell.x, cell.y, _current_role])

	if event is InputEventMouseButton:
		var button_event: InputEventMouseButton = event as InputEventMouseButton
		if button_event.pressed:
			handle_cell_press(cell, button_event.button_index, button_event.double_click)
		else:
			handle_cell_release(cell)
		return

	if event is InputEventMouseMotion:
		var motion: InputEventMouseMotion = event as InputEventMouseMotion
		var right: bool = (motion.button_mask & MOUSE_BUTTON_MASK_RIGHT) != 0
		if (motion.button_mask & (MOUSE_BUTTON_MASK_LEFT | MOUSE_BUTTON_MASK_RIGHT)) == 0:
			return
		handle_cell_drag(cell, MOUSE_BUTTON_RIGHT if right else MOUSE_BUTTON_LEFT)


func _on_press(cell: Vector2i) -> void:
	match _current_tool:
		"brush", "eraser":
			_dragging = true
			core.begin_stroke()
			_apply_at(cell)
		"line", "rect", "rect_filled":
			_dragging = true
			_stroke_start = cell
			_update_preview(cell)
		"fill":
			var result: Dictionary = flood_fill(cell.x, cell.y)
			_set_status("填充 %d 格%s" % [int(result.get("cells", 0)), "" if str(result.get("reason", "")).is_empty() else "（%s）" % str(result.get("reason", ""))])
		"picker":
			_pick_at(cell)
		"entity":
			## 正常路径由 handle_cell_press 分流；这里只做防御（实体工具不再"点了就建"）。
			_press_entity(cell)


func _on_release(cell: Vector2i) -> void:
	if not _dragging:
		return
	_dragging = false
	match _current_tool:
		"brush", "eraser":
			core.end_stroke()
		"line":
			paint_line(_stroke_start.x, _stroke_start.y, cell.x, cell.y)
		"rect", "rect_filled":
			paint_rect(_stroke_start.x, _stroke_start.y, cell.x, cell.y, _current_tool == "rect_filled")
	_stroke_preview.clear()
	_refresh_canvas()
	_refresh_inspector()


func _apply_at(cell: Vector2i, force_erase: bool = false) -> void:
	if force_erase or _current_tool == "eraser":
		core.erase(cell.x, cell.y, _current_role)
	elif not _current_tile.is_empty():
		core.set_tile(cell.x, cell.y, _current_role, str(_current_tile["tile_id"]), int(_current_tile["revision"]))
	_invalidate_cells()
	_refresh_canvas()


func _update_preview(cell: Vector2i) -> void:
	_stroke_preview.clear()
	if _current_tool == "line":
		_stroke_preview = _line_cells(_stroke_start, cell)
	else:
		var left: int = mini(_stroke_start.x, cell.x)
		var right: int = maxi(_stroke_start.x, cell.x)
		var top: int = mini(_stroke_start.y, cell.y)
		var bottom: int = maxi(_stroke_start.y, cell.y)
		for y: int in range(top, bottom + 1):
			for x: int in range(left, right + 1):
				if _current_tool == "rect" and x != left and x != right and y != top and y != bottom:
					continue
				_stroke_preview.append(Vector2i(x, y))
	_refresh_canvas()


## 框选预览：与松手后的 core.select_rect 用同一套矩形（钳到地图内），所见即所得。
func _update_selection_preview(cell: Vector2i) -> void:
	_selection_preview.clear()
	if _select_start.x < 0:
		return
	var left: int = clampi(mini(_select_start.x, cell.x), 0, maxi(core.width - 1, 0))
	var right: int = clampi(maxi(_select_start.x, cell.x), 0, maxi(core.width - 1, 0))
	var top: int = clampi(mini(_select_start.y, cell.y), 0, maxi(core.height - 1, 0))
	var bottom: int = clampi(maxi(_select_start.y, cell.y), 0, maxi(core.height - 1, 0))
	for y: int in range(top, bottom + 1):
		for x: int in range(left, right + 1):
			_selection_preview.append(Vector2i(x, y))
	_set_status("框选 (%d, %d) → (%d, %d)：%d 格" % [left, top, right, bottom, _selection_preview.size()])
	_refresh_canvas()


## 实体框选预览：只统计框内实体，松手落 `core.select_entities_in_rect`。
func _update_entity_band(cell: Vector2i) -> void:
	_selection_preview.clear()
	if _entity_band_start.x < 0:
		return
	_selection_preview = _band_cells(_entity_band_start, cell)
	var hits: int = 0
	for value: Variant in _selection_preview:
		var c: Vector2i = value
		if not core.entity_at(c.x, c.y).is_empty():
			hits += 1
	_set_status("框选实体：框内 %d 个" % hits)
	_refresh_canvas()


func _finish_entity_band(cell: Vector2i) -> void:
	var start: Vector2i = _entity_band_start
	_entity_band_start = Vector2i(-1, -1)
	_dragging = false
	_selection_preview.clear()
	## 没拖动（起点=终点）视为单击空白：清空选择，而不是把脚下那个实体选进来。
	if start == cell:
		if core.entity_selection_count() > 0:
			clear_entity_selection()
		else:
			_set_status("空白格不新建实体：双击空白或右键空白放置「%s」" % _current_entity_type())
		_refresh_canvas()
		return
	var count: int = core.select_entities_in_rect(start.x, start.y, cell.x, cell.y)
	var eids: Array[String] = core.entity_selection()
	_selected_eid = eids[0] if not eids.is_empty() else ""
	_refresh_inspector()
	_refresh_canvas()
	_set_status("框选实体：%d 个" % count if count > 0 else "框选范围内没有实体")


## 矩形内格子（钳到地图内）；框选预览与实体框选共用。
func _band_cells(from: Vector2i, to: Vector2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var left: int = clampi(mini(from.x, to.x), 0, maxi(core.width - 1, 0))
	var right: int = clampi(maxi(from.x, to.x), 0, maxi(core.width - 1, 0))
	var top: int = clampi(mini(from.y, to.y), 0, maxi(core.height - 1, 0))
	var bottom: int = clampi(maxi(from.y, to.y), 0, maxi(core.height - 1, 0))
	for y: int in range(top, bottom + 1):
		for x: int in range(left, right + 1):
			out.append(Vector2i(x, y))
	return out


func _line_cells(from: Vector2i, to: Vector2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var dx: int = absi(to.x - from.x)
	var dy: int = -absi(to.y - from.y)
	var sx: int = 1 if from.x < to.x else -1
	var sy: int = 1 if from.y < to.y else -1
	var err: int = dx + dy
	var x: int = from.x
	var y: int = from.y
	while true:
		out.append(Vector2i(x, y))
		if x == to.x and y == to.y:
			break
		var e2: int = err * 2
		if e2 >= dy:
			err += dy
			x += sx
		if e2 <= dx:
			err += dx
			y += sy
	return out


func _pick_at(cell: Vector2i) -> void:
	var found: Variant = null
	for role: String in CORE.ROLES:
		var cell_value: Variant = core.cell_at(cell.x, cell.y, role)
		if cell_value != null:
			found = cell_value
			_current_role = role
			_refresh_layer_buttons()
			break
	if found == null:
		_set_status("吸管：(%d, %d) 三层都是空的" % [cell.x, cell.y])
		return
	var tile_id: String = str((found as Dictionary).get("tile_id", ""))
	_current_tile = {"tile_id": tile_id, "revision": int((found as Dictionary).get("revision", 0))}
	_set_status("吸管：已取 %s（层 %s）" % [tile_id, _current_role])


## 实体工具左键：点实体 = 选中并准备拖动；点空白 = 只清空选择（不新建）。
func _press_entity(cell: Vector2i) -> void:
	var existing: Dictionary = core.entity_at(cell.x, cell.y)
	if existing.is_empty():
		## 空白处按下不定新建，而是开始实体框选（拖出矩形多选）。
		## 单击空白（不拖）在 release 时收敛为「清空选择」，与旧行为一致。
		_dragging = true
		_entity_band_start = cell
		_selection_preview.clear()
		_set_status("框选实体：拖出矩形；双击/右键空白放置「%s」" % _current_entity_type())
		return
	var eid: String = str(existing.get("eid", ""))
	## 点已选中的实体 = 保持整组并拖动；点未选中的实体 = 单选它再拖。
	if core.is_entity_selected(eid):
		_selected_eid = eid
	else:
		core.select_entities([eid])
		_selected_eid = eid
	_dragging = true
	_drag_entity = eid
	_drag_start_cell = cell
	_drag_applied_delta = Vector2i.ZERO
	core.begin_stroke()
	_refresh_inspector()
	_refresh_canvas()
	var count: int = core.entity_selection_count()
	_set_status("选中 %s（%d 个实体，拖动整组移动）" % [eid, count])


func _move_dragged_entity(cell: Vector2i) -> void:
	if _drag_entity.is_empty():
		return
	## 增量而不是绝对格：组拖动时所有选中实体要一起平移。
	var delta: Vector2i = cell - _drag_start_cell
	var step: Vector2i = delta - _drag_applied_delta
	if step == Vector2i.ZERO:
		return
	var result: Dictionary = core.move_selected_entities(step.x, step.y)
	if bool(result.get("ok", false)):
		_drag_applied_delta = delta
		_invalidate_cells()
		_refresh_canvas()
		## 拖动中不重建检查器（每格一次会卡），松手时统一刷新。
		_set_status("组移动 (%+d, %+d)：%d 个实体" % [delta.x, delta.y, int(result.get("moved", 0))])
	else:
		_set_status("移动失败：%s" % _join_errors(result))


## 新建实体（双击空白 / 右键空白）。同格已有实体时不覆盖。
func _create_entity_at(cell: Vector2i) -> Dictionary:
	var existing: Dictionary = core.entity_at(cell.x, cell.y)
	if not existing.is_empty():
		select_entity(str(existing.get("eid", "")))
		_set_status("该格已有实体：%s" % str(existing.get("eid", "")))
		return {"ok": false, "errors": []}
	var type: String = _current_entity_type()
	var result: Dictionary = place_entity(type, cell.x, cell.y)
	if bool(result.get("ok", false)):
		_set_status("已放置 %s @ (%d, %d)" % [_selected_eid, cell.x, cell.y])
	else:
		_set_status("放置失败：%s" % _join_errors(result))
	return result


## 附加层落笔：on=false 为橡皮（右键）。多个层同时开启时一次写全部。
func _apply_addition_at(cell: Vector2i, on: bool) -> void:
	if cell.x < 0 or cell.y < 0 or cell.x >= core.width or cell.y >= core.height:
		return
	for kind: String in _addition_modes.keys():
		core.set_addition(cell.x, cell.y, str(kind), on)
	_invalidate_cells()
	_refresh_canvas()
	if status_label != null:
		_set_status("%s (%d, %d) · %s" % ["涂" if on else "擦", cell.x, cell.y,
			"/".join(addition_modes())])


func _current_entity_type() -> String:
	if entity_type_option == null or entity_type_option.item_count == 0:
		return "spawn_zone"
	return entity_type_option.get_item_text(entity_type_option.selected)


func _make_entity(type: String, x: int, y: int) -> Dictionary:
	if not MAP_DOC.ENTITY_SCHEMAS.has(type):
		return {}
	var props: Dictionary = {}
	var schema: Dictionary = MAP_DOC.ENTITY_SCHEMAS[type]
	for key: Variant in schema.keys():
		var spec: Dictionary = schema[key]
		if spec.has("default"):
			props[str(key)] = _clone_value(spec["default"])
	## 物体库选中的预设：同类型才套用（换类型时已在 _on_entity_type_selected 清掉）。
	if not _current_object.is_empty() and str(_current_object.get("type", "")) == type:
		var overrides: Dictionary = OBJECT_LIBRARY.sanitized_props(str(_current_object.get("id", "")))
		for key2: Variant in overrides.keys():
			props[str(key2)] = _clone_value(overrides[key2])
	if type == "teleport":
		props["target_map_key"] = _default_teleport_target()
	return {
		"eid": _next_eid(type),
		"type": type,
		"x": x,
		"y": y,
		"parent": "actors",
		"props": props,
	}


## 传送点默认目标：指回本图（作者再改成别的图或别的到达点）。
func _default_teleport_target() -> String:
	return "mod://%s/%s" % [str(core.map_id).split(":", true, 1)[0], core.local_id()]


func _next_eid(type: String) -> String:
	var index: int = 1
	while true:
		var candidate: String = "%s_%d" % [type, index]
		var taken: bool = false
		for entity_value: Variant in core.entities():
			if str((entity_value as Dictionary).get("eid", "")) == candidate:
				taken = true
				break
		if not taken:
			return candidate
		index += 1
	return "%s_%d" % [type, index]


func _clone_value(value: Variant) -> Variant:
	if value is Array:
		return (value as Array).duplicate(true)
	if value is Dictionary:
		return (value as Dictionary).duplicate(true)
	return value


# ── 实体检查器 ────────────────────────────────────────

func _refresh_inspector() -> void:
	if inspector_box == null:
		return
	for child: Node in inspector_box.get_children():
		inspector_box.remove_child(child)
		child.queue_free()
	_prop_fields.clear()
	_pos_edits.clear()
	_bulk_fields.clear()
	var entity: Dictionary = selected_entity()
	if entity.is_empty():
		_selected_eid = ""
		if inspector_title != null:
			inspector_title.text = "实体：未选中（%d 个）" % core.entities().size()
		var hint := Label.new()
		hint.text = "「实体」工具：双击空白或右键空白放置；拖动实体改位置；单击空白不会新建。"
		hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		inspector_box.add_child(hint)
		return
	## 多选且类型一致时显示「批量修改」：只列出该类型的 schema 字段，
	## 留空的字段不参与修改（合并语义，不是把整组 props 替换成空）。
	var bulk_type: String = _bulk_selection_type()
	if not bulk_type.is_empty():
		_build_bulk_inspector(entity, bulk_type)
		return
	if inspector_title != null:
		inspector_title.text = "实体：%s" % str(entity.get("eid", ""))
	_add_readonly_row("类型", str(entity.get("type", "")))
	_add_position_row(entity)
	var type: String = str(entity.get("type", ""))
	var schema: Dictionary = MAP_DOC.ENTITY_SCHEMAS.get(type, {})
	var props: Dictionary = entity.get("props", {})
	for key: Variant in schema.keys():
		var name: String = str(key)
		var spec: Dictionary = schema[name]
		var value: Variant = props.get(name, spec.get("default", null))
		_add_prop_row(name, spec, value)


## 多选且全部同类型时返回该类型；否则空串（混选走单选检查器）。
func _bulk_selection_type() -> String:
	var eids: Array[String] = core.entity_selection()
	if eids.size() < 2:
		return ""
	var type: String = ""
	for eid: String in eids:
		var row: Dictionary = core.entity(eid)
		if row.is_empty():
			continue
		var row_type: String = str(row.get("type", ""))
		if type.is_empty():
			type = row_type
		elif type != row_type:
			return ""
	if type.is_empty() or not MAP_DOC.ENTITY_SCHEMAS.has(type):
		return ""
	return type


## 批量检查器：每个字段一个「启用」勾选 + 输入；只有勾选的字段会被写入。
## 这比"留空=不修改"更明确——`interact_label` 这类文本字段本来就可以被清空。
func _build_bulk_inspector(_focused: Dictionary, bulk_type: String) -> void:
	var count: int = core.entity_selection_count()
	if inspector_title != null:
		inspector_title.text = "批量修改：%d 个 %s" % [count, bulk_type]
	var hint := Label.new()
	hint.text = "勾选要统一的字段后点「应用到全部」。未勾选的字段保持各自原值。"
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	inspector_box.add_child(hint)
	var schema: Dictionary = MAP_DOC.ENTITY_SCHEMAS.get(bulk_type, {})
	for key: Variant in schema.keys():
		var name: String = str(key)
		var spec: Dictionary = schema[name]
		if spec.get("kind", "") == "map_key":
			## 批量改所有传送目标到同一张图没有实际意义且容易误操作，不开放。
			continue
		_add_bulk_prop_row(name, spec)


func _add_bulk_prop_row(name: String, spec: Dictionary) -> void:
	var kind: String = str(spec.get("kind", "text"))
	var row := VBoxContainer.new()
	row.add_theme_constant_override("separation", 2)
	var head := HBoxContainer.new()
	var enable := CheckBox.new()
	enable.name = "BulkEnable_%s" % name
	enable.text = name
	head.add_child(enable)
	row.add_child(head)
	var field: Dictionary = {"name": name, "kind": kind, "enable": enable}
	if kind == "bool":
		var check := CheckBox.new()
		check.text = "true"
		row.add_child(check)
		field["control"] = check
	elif kind == "vec2" or kind == "vec2_int":
		var pair := HBoxContainer.new()
		var edits: Array = []
		for i: int in 2:
			var edit := LineEdit.new()
			edit.text = str(spec.get("default", [0, 0])[i] if spec.has("default") else 0)
			edit.custom_minimum_size = Vector2(64, 0)
			pair.add_child(edit)
			edits.append(edit)
		row.add_child(pair)
		field["control"] = pair
		field["edits"] = edits
	else:
		var edit := LineEdit.new()
		edit.text = "" if not spec.has("default") else str(spec["default"])
		row.add_child(edit)
		field["control"] = edit
	## 勾选后才允许编辑，避免"看起来改了其实没勾选"的误解。
	enable.toggled.connect(_on_bulk_enable_toggled.bind(field))
	_bulk_set_field_enabled(field, false)
	_bulk_fields.append(field)
	inspector_box.add_child(row)


func _on_bulk_enable_toggled(enabled: bool, field: Dictionary) -> void:
	_bulk_set_field_enabled(field, enabled)


func _bulk_set_field_enabled(field: Dictionary, enabled: bool) -> void:
	var control: Variant = field.get("control", null)
	if control is CheckBox:
		(control as CheckBox).disabled = not enabled
	elif control is HBoxContainer:
		for edit: LineEdit in (field.get("edits", []) as Array):
			edit.editable = enabled
	elif control is LineEdit:
		## 文本字段即使勾选也能清空，但未勾选时禁用以示区分。
		(control as LineEdit).editable = enabled
	elif control is OptionButton:
		(control as OptionButton).disabled = not enabled


## 应用批量修改。只收集勾选的字段。
func apply_bulk_props() -> Dictionary:
	if _selected_eid.is_empty() and core.entity_selection_count() == 0:
		_set_status("批量修改：没有选中实体")
		return {"ok": false, "changed": 0, "skipped": [], "errors": []}
	var patch: Dictionary = {}
	for field_value: Variant in _bulk_fields:
		var field: Dictionary = field_value
		var enable: Variant = field.get("enable", null)
		if not (enable is CheckBox) or not (enable as CheckBox).button_pressed:
			continue
		var name: String = str(field.get("name", ""))
		var kind: String = str(field.get("kind", ""))
		match kind:
			"bool":
				patch[name] = (field["control"] as CheckBox).button_pressed
			"vec2", "vec2_int":
				var values: Array = []
				for edit: LineEdit in (field["edits"] as Array):
					values.append(_parse_number(edit.text, kind == "vec2_int"))
				patch[name] = values
			"int":
				patch[name] = _parse_number((field["control"] as LineEdit).text, true)
			"float":
				patch[name] = _parse_number((field["control"] as LineEdit).text, false)
			_:
				patch[name] = (field["control"] as LineEdit).text
	if patch.is_empty():
		_set_status("批量修改：没有勾选任何字段")
		return {"ok": false, "changed": 0, "skipped": [], "errors": []}
	var result: Dictionary = core.patch_selected_entity_props(patch, _bulk_selection_type())
	if bool(result.get("ok", false)):
		var skipped: Array = result.get("skipped", [])
		var suffix: String = "" if skipped.is_empty() else "（跳过 %d 个类型不符）" % skipped.size()
		_set_status("已批量修改 %d 个实体%s" % [int(result.get("changed", 0)), suffix])
		_invalidate_cells()
	else:
		_set_status("批量修改失败：%s" % _join_errors(result))
	_refresh_inspector()
	_refresh_canvas()
	return result


func bulk_field_names() -> Array[String]:
	var out: Array[String] = []
	for field_value: Variant in _bulk_fields:
		out.append(str((field_value as Dictionary).get("name", "")))
	return out


## 门禁/脚本入口：勾选并设置某字段（模拟用户操作）。
func set_bulk_field(name: String, enabled: bool, value: Variant = null) -> bool:
	for field_value: Variant in _bulk_fields:
		var field: Dictionary = field_value
		if str(field.get("name", "")) != name:
			continue
		var enable: Variant = field.get("enable", null)
		if enable is CheckBox:
			(enable as CheckBox).set_pressed_no_signal(enabled)
		_bulk_set_field_enabled(field, enabled)
		if value != null:
			var kind: String = str(field.get("kind", ""))
			var control: Variant = field.get("control", null)
			match kind:
				"bool":
					(control as CheckBox).set_pressed_no_signal(bool(value))
				"vec2", "vec2_int":
					var arr: Array = value
					var edits: Array = field.get("edits", [])
					for i: int in mini(arr.size(), edits.size()):
						(edits[i] as LineEdit).text = str(arr[i])
				_:
					(control as LineEdit).text = str(value)
		return true
	return false


func _add_readonly_row(label_text: String, value_text: String) -> void:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = label_text
	label.custom_minimum_size = Vector2(84, 0)
	row.add_child(label)
	var value := Label.new()
	value.text = value_text
	row.add_child(value)
	inspector_box.add_child(row)


## 位置行：两个可编辑格（拖不准时直接敲坐标），与画布拖动等效。
func _add_position_row(entity: Dictionary) -> void:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = "位置"
	label.custom_minimum_size = Vector2(84, 0)
	row.add_child(label)
	var values: Array = [int(entity.get("x", 0)), int(entity.get("y", 0))]
	for i: int in 2:
		var edit := LineEdit.new()
		edit.text = str(values[i])
		edit.custom_minimum_size = Vector2(64, 0)
		row.add_child(edit)
		_pos_edits.append(edit)
	inspector_box.add_child(row)


## 按 schema kind 生成控件：bool→勾选、vec2→两格、其余→单行文本。
func _add_prop_row(name: String, spec: Dictionary, value: Variant) -> void:
	var kind: String = str(spec.get("kind", "text"))
	var row := VBoxContainer.new()
	var label := Label.new()
	label.text = name
	row.add_child(label)
	if kind == "bool":
		var check := CheckBox.new()
		check.button_pressed = bool(value) if value is bool else bool(spec.get("default", false))
		row.add_child(check)
		_prop_fields.append({"name": name, "kind": kind, "control": check})
	elif kind == "vec2" or kind == "vec2_int":
		var pair := HBoxContainer.new()
		var values: Array = value if value is Array and (value as Array).size() == 2 else [0, 0]
		var edits: Array = []
		for i: int in 2:
			var edit := LineEdit.new()
			edit.text = str(values[i])
			edit.custom_minimum_size = Vector2(64, 0)
			pair.add_child(edit)
			edits.append(edit)
		row.add_child(pair)
		_prop_fields.append({"name": name, "kind": kind, "control": pair, "edits": edits})
	elif kind == "map_key":
		_add_map_key_control(name, row, str(value) if value != null else "")
	elif kind == "id_ref":
		_add_arrival_ref_control(name, row, str(value) if value != null else "")
	else:
		var edit := LineEdit.new()
		edit.text = "" if value == null else str(value)
		row.add_child(edit)
		_prop_fields.append({"name": name, "kind": kind, "control": edit})
	inspector_box.add_child(row)


## 传送目标下拉：列出项目目录里同命名空间的地图，避免手敲 `mod://` 键。
## 下拉项文本带显示名与尺寸提示，值存完整 MapKey。
func _add_map_key_control(name: String, row: VBoxContainer, current: String) -> void:
	var select := OptionButton.new()
	select.name = "MapKeyOption"
	select.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var maps: Array = _target_candidates()
	var values: Array[String] = []
	## 永远留一个「当前值（可能来自别处）」的槽位：下拉遇到未知键不能把值吞掉。
	select.add_item("— 选择目标地图 —")
	values.append("")
	var current_index: int = 0
	for entry_value: Variant in maps:
		var entry: Dictionary = entry_value
		var key: String = str(entry.get("map_key", ""))
		var label: String = "%s%s（%s）" % [
			str(entry.get("name", key)),
			" · 本图" if bool(entry.get("is_current", false)) else "",
			str(entry.get("local_id", "")),
		]
		select.add_item(label)
		values.append(key)
		if key == current:
			current_index = select.item_count - 1
	## 当前值不在候选里（例如手写过别的模组键）：补一个原始项，否则用户看不到自己写了什么。
	if not current.is_empty() and not values.has(current):
		select.add_item("（其它）%s" % current)
		values.append(current)
		current_index = select.item_count - 1
	select.select(current_index)
	row.add_child(select)
	## 键与下拉项分离：下拉项顺序随目录变化，不能拿下标当身份。
	_prop_fields.append({"name": name, "kind": "map_key",
		"control": select, "values": values})
	## 换目标图后旧锚点 ID 必然失效，直接把锚点清空再重建检查器：
	## 否则作者会看到"锚点还是上一张图那个"的假象，点应用才报错。
	select.item_selected.connect(_on_target_map_selected.bind(values))

	## 手敲兜底：下拉里没有的目标（或想临时试试）仍可直接输入。
	var manual := LineEdit.new()
	manual.name = "MapKeyManual"
	manual.placeholder_text = "或直接输入 mod://<mod>/<map>"
	manual.text = current
	row.add_child(manual)
	_prop_fields[_prop_fields.size() - 1]["manual"] = manual


## 切换目标地图：写入新键 + 清空锚点，然后重建检查器让锚点下拉跟着换。
func _on_target_map_selected(index: int, values: Array) -> void:
	if _selected_eid.is_empty() or index < 0 or index >= values.size():
		return
	var chosen: String = str(values[index])
	if chosen.is_empty():
		return
	var entity: Dictionary = core.entity(_selected_eid)
	if entity.is_empty():
		return
	var props: Dictionary = (entity.get("props", {}) as Dictionary).duplicate(true)
	if str(props.get("target_map_key", "")) == chosen:
		return
	props["target_map_key"] = chosen
	## 换图必然换锚点命名空间：清空是唯一安全的默认，避免带着旧 ID 通过不了的校验。
	if props.has("target_arrival_id"):
		props["target_arrival_id"] = ""
	var result: Dictionary = core.update_entity(_selected_eid, props)
	if bool(result.get("ok", false)):
		_set_status("目标地图 → %s（锚点已清空，请重新选择）" % chosen)
	else:
		_set_status("切换目标地图失败：%s" % _join_errors(result))
	_refresh_inspector()
	_refresh_canvas()


## 到达锚点下拉：候选来自「当前选中目标图」的 `arrival_points`。
func _add_arrival_ref_control(name: String, row: VBoxContainer, current: String) -> void:
	var select := OptionButton.new()
	select.name = "ArrivalOption"
	select.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var arrivals: Array[String] = _arrival_candidates()
	select.add_item("— 使用目标图出生点 —")
	var values: Array[String] = [""]
	var current_index: int = 0
	for arrival_id: String in arrivals:
		select.add_item(arrival_id)
		values.append(arrival_id)
		if arrival_id == current:
			current_index = select.item_count - 1
	if not current.is_empty() and not values.has(current):
		select.add_item("（缺失）%s" % current)
		values.append(current)
		current_index = select.item_count - 1
	select.select(current_index)
	row.add_child(select)
	_prop_fields.append({"name": name, "kind": "id_ref",
		"control": select, "values": values})


## 项目目录里可选为传送目标的地图（同命名空间）。
func _target_candidates() -> Array:
	if core == null or core.map_id.is_empty():
		return []
	var mod_id: String = str(core.map_id).split(":", true, 1)[0]
	var scanned: Dictionary = CAMPAIGN_CORE.scan_map_targets(
		_project_dir_for_targets(), mod_id, core.local_id())
	return scanned.get("maps", [])


## 到达锚点候选：取决于检查器里**当前填写**的 target_map_key。
func _arrival_candidates() -> Array[String]:
	var out: Array[String] = []
	var target: String = inspector_target_map_key()
	if target.is_empty():
		return out
	if target == _default_teleport_target():
		## 本图：直接读模型，不必重新读盘（可能有未保存的锚点）。
		for row_value: Variant in core.arrivals():
			out.append(str((row_value as Dictionary).get("arrival_id", "")))
		return out
	var mod_id: String = str(core.map_id).split(":", true, 1)[0]
	for entry_value: Variant in _target_candidates():
		var entry: Dictionary = entry_value
		if str(entry.get("map_key", "")) != target:
			continue
		for arrival_id: Variant in entry.get("arrivals", []):
			out.append(str(arrival_id))
		return out
	return out


## 检查器当前填写的目标地图键（下拉优先，其次手敲框）。
func inspector_target_map_key() -> String:
	for field_value: Variant in _prop_fields:
		var field: Dictionary = field_value
		if str(field.get("name", "")) != "target_map_key":
			continue
		var manual: Variant = field.get("manual", null)
		if manual is LineEdit and not (manual as LineEdit).text.strip_edges().is_empty():
			return (manual as LineEdit).text.strip_edges()
		var control: Variant = field.get("control", null)
		var values: Array = field.get("values", [])
		if control is OptionButton:
			var index: int = (control as OptionButton).selected
			if index >= 0 and index < values.size():
				return str(values[index])
	return ""


## 地图编辑器写到哪个项目目录（供检查器扫描候选）。
var _project_dir_for_targets_value: String = "user://creator/maps"


func _project_dir_for_targets() -> String:
	return _project_dir_for_targets_value


## 外壳可替换扫描目录（Studio/门禁指向自己的临时目录）。
func set_project_dir(path: String) -> void:
	if not path.is_empty():
		_project_dir_for_targets_value = path


## 收集检查器字段 → core.update_entity；类型按 schema 解析，非法值交给文档校验报错。
func apply_inspector() -> Dictionary:
	var entity: Dictionary = selected_entity()
	if entity.is_empty():
		_set_status("检查器：没有选中实体")
		return {"ok": false, "errors": []}
	var props: Dictionary = (entity.get("props", {}) as Dictionary).duplicate(true)
	for field_value: Variant in _prop_fields:
		var field: Dictionary = field_value
		var name: String = str(field.get("name", ""))
		var kind: String = str(field.get("kind", ""))
		match kind:
			"bool":
				props[name] = (field["control"] as CheckBox).button_pressed
			"vec2", "vec2_int":
				var values: Array = []
				for edit: LineEdit in (field["edits"] as Array):
					values.append(_parse_number(edit.text, kind == "vec2_int"))
				props[name] = values
			"int":
				props[name] = _parse_number((field["control"] as LineEdit).text, true)
			"float":
				props[name] = _parse_number((field["control"] as LineEdit).text, false)
			"map_key", "id_ref":
				## 两种下拉都以「值与显示项分离」存：先取手敲框，空则取下拉项的值。
				var manual: Variant = field.get("manual", null)
				var chosen: String = ""
				if manual is LineEdit:
					chosen = (manual as LineEdit).text.strip_edges()
				if chosen.is_empty():
					var values: Array = field.get("values", [])
					var index: int = (field["control"] as OptionButton).selected
					if index >= 0 and index < values.size():
						chosen = str(values[index])
				props[name] = chosen
			_:
				props[name] = (field["control"] as LineEdit).text
	var result: Dictionary = core.update_entity(_selected_eid, props)
	if not bool(result.get("ok", false)):
		_set_status("更新失败：%s" % _join_errors(result))
		return result
	## 位置：先改属性再移动（两步各自可撤销）；越界或非法格由 core 回滚并给出原因。
	if _pos_edits.size() == 2:
		var nx: int = int((_pos_edits[0] as LineEdit).text.strip_edges().to_int())
		var ny: int = int((_pos_edits[1] as LineEdit).text.strip_edges().to_int())
		var current: Dictionary = core.entity(_selected_eid)
		if nx != int(current.get("x", -1)) or ny != int(current.get("y", -1)):
			var moved: Dictionary = core.move_entity(_selected_eid, nx, ny)
			if not bool(moved.get("ok", false)):
				_refresh_inspector()
				_set_status("属性已保存，位置未移动：%s" % _join_errors(moved))
				return moved
	_refresh_inspector()
	_refresh_canvas()
	_set_status("已更新实体：%s" % _selected_eid)
	return result


func delete_selected_entity() -> bool:
	if _selected_eid.is_empty():
		_set_status("检查器：没有选中实体")
		return false
	if not core.remove_entity(_selected_eid):
		return false
	_set_status("已删除实体：%s" % _selected_eid)
	_selected_eid = ""
	## 删除单个后，若多选里还有别的，把焦点落到第一个，避免检查器空着但选中仍在。
	var remaining: Array[String] = core.entity_selection()
	if not remaining.is_empty():
		_selected_eid = remaining[0]
	_refresh_inspector()
	_refresh_canvas()
	return true


## 检查器的位置两格（门禁/脚本入口）：写完要调 apply_inspector() 才落库。
func set_inspector_position(x: int, y: int) -> void:
	if _pos_edits.size() != 2:
		return
	(_pos_edits[0] as LineEdit).text = str(x)
	(_pos_edits[1] as LineEdit).text = str(y)


func _parse_number(text: String, as_int: bool) -> Variant:
	var trimmed: String = text.strip_edges()
	if as_int:
		return int(trimmed.to_int())
	return trimmed.to_float()


func _set_status(text: String) -> void:
	if status_label != null:
		status_label.text = text


func _join_errors(result: Dictionary) -> String:
	var parts: Array[String] = []
	for item: Variant in result.get("errors", []):
		if item is Dictionary:
			parts.append("%s：%s" % [str((item as Dictionary).get("path", "")), str((item as Dictionary).get("message", ""))])
		else:
			parts.append(str(item))
	return "；".join(parts)
