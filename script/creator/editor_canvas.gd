extends Control

## 编辑画布控件（只做格子换算 + 拖放落点，不改文档）
## ── 架构定位 ──
## 系统：创作工坊 / UI ｜ 层：画布（Control）
## 职责：把本地像素坐标换算成格坐标；接收物体库拖放并转成 (object_id, cell) 信号。
## 依赖：无（不 preload 面板/目录，避免循环）。
## 约束：
##   - 不写核心模型、不建实体：落点校验与落表由 map_editor 负责。
##   - 只认 {"l3d_object": "<id>"} 载荷；其余一律拒绝，不做文本/文件拖入。
##   - 绘制与 gui_input 仍由编辑器连，这里不抢输入。
## 调用方：
##   const EDITOR_CANVAS = preload("res://script/creator/editor_canvas.gd")
##   var canvas: Control = EDITOR_CANVAS.new()
##   canvas.object_dropped.connect(_on_object_dropped)

## 拖放落点（格子坐标）；已通过边界判定才会发。
signal object_dropped(object_id: String, cell: Vector2i)
## 拖拽经过：valid=false 表示落在图外，编辑器可据此提示
signal drop_hover(cell: Vector2i, valid: bool)

## 单格像素（含缩放），由编辑器同步。
var cell_size: float = 32.0
## 地图格数；为 0 时不做边界限制（文档尚未新建）。
var grid_size: Vector2i = Vector2i.ZERO


func cell_at(local_position: Vector2) -> Vector2i:
	var step: float = maxf(cell_size, 1.0)
	return Vector2i(floori(local_position.x / step), floori(local_position.y / step))


func in_bounds(cell: Vector2i) -> bool:
	if grid_size.x <= 0 or grid_size.y <= 0:
		return cell.x >= 0 and cell.y >= 0
	return cell.x >= 0 and cell.y >= 0 and cell.x < grid_size.x and cell.y < grid_size.y


func set_grid(size: Vector2i) -> void:
	grid_size = size


func set_cell_size(px: float) -> void:
	cell_size = maxf(px, 1.0)


static func payload_object_id(data: Variant) -> String:
	if not (data is Dictionary):
		return ""
	return str((data as Dictionary).get("l3d_object", ""))


func _can_drop_data(at_position: Vector2, data: Variant) -> bool:
	if payload_object_id(data).is_empty():
		return false
	var cell: Vector2i = cell_at(at_position)
	var ok: bool = in_bounds(cell)
	drop_hover.emit(cell, ok)
	return ok


func _drop_data(at_position: Vector2, data: Variant) -> void:
	var object_id: String = payload_object_id(data)
	if object_id.is_empty():
		return
	object_dropped.emit(object_id, cell_at(at_position))
