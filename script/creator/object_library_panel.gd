extends VBoxContainer

## 物体库面板（编辑器左侧「物体」页）
## ── 架构定位 ──
## 系统：创作工坊 / UI ｜ 层：面板（Control）
## 职责：把 object_library.gd 的预设条目渲染成可拖拽行，输出条目 id。
## 依赖：object_library.gd（只读预设）、Global（字体，可缺省）。
## 约束：
##   - 只管交互与展示，不建实体、不写文档：拖放结果由编辑器 core 校验后落表。
##   - 拖放载荷固定为 {"l3d_object": "<条目 id>"}，画布只认这个键，不认界面文案。
##   - 面板不持有 eid 计数器，也不缓存实体表。
## 调用方：
##   const LIBRARY_PANEL = preload("res://script/creator/object_library_panel.gd")
##   var panel: Control = LIBRARY_PANEL.new()
##   panel.object_selected.connect(func(id): ...)
##   panel.setup()

const OBJECT_LIBRARY = preload("res://script/creator/object_library.gd")

## 单击（选中，供实体工具点放）/ 双击（立即在画布中心放一个）/ 开始拖拽
signal object_selected(object_id: String)
signal object_activated(object_id: String)
signal drag_started(object_id: String)


## 可拖拽行：只负责产出拖放载荷与预览，不改任何状态。
class ObjectRow extends Button:
	signal drag_payload_ready(object_id: String)

	var object_id: String = ""
	var display_label: String = ""

	func _get_drag_data(_at_position: Vector2) -> Variant:
		if object_id.is_empty():
			return null
		var preview := Label.new()
		preview.text = "＋ %s" % display_label
		preview.add_theme_color_override("font_color", Color(1.0, 0.92, 0.62))
		set_drag_preview(preview)
		drag_payload_ready.emit(object_id)
		return {"l3d_object": object_id, "from": "object_library"}


var _list: VBoxContainer = null
var _hint: Label = null
var _rows: Array = []
var _selected_id: String = ""


## 构建面板；可重复调用（幂等）。
func setup() -> void:
	if _list != null:
		return
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 6)

	var tip := Label.new()
	tip.text = "拖到画布即放置；单击选中后也可用「实体」工具点放。"
	tip.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tip.add_theme_color_override("font_color", Color(0.72, 0.76, 0.86))
	add_child(tip)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)
	_list = VBoxContainer.new()
	_list.name = "ObjectList"
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 4)
	scroll.add_child(_list)

	_hint = Label.new()
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.custom_minimum_size = Vector2(0, 40)
	_hint.add_theme_color_override("font_color", Color(0.66, 0.70, 0.80))
	add_child(_hint)

	_rebuild()


func _rebuild() -> void:
	_rows.clear()
	for child: Node in _list.get_children():
		_list.remove_child(child)
		child.queue_free()
	for item: Variant in OBJECT_LIBRARY.entries():
		var entry: Dictionary = item
		var id: String = str(entry.get("id", ""))
		var row := ObjectRow.new()
		row.name = "Object_%s" % id.replace(".", "_")
		row.object_id = id
		row.display_label = str(entry.get("label", id))
		row.text = row.display_label
		row.alignment = HORIZONTAL_ALIGNMENT_LEFT
		row.toggle_mode = true
		row.tooltip_text = "%s\n%s\n拖到画布放置" % [str(entry.get("label", id)), str(entry.get("hint", ""))]
		row.pressed.connect(_on_row_pressed.bind(id))
		row.gui_input.connect(_on_row_input.bind(id))
		row.drag_payload_ready.connect(_on_row_drag)
		row.mouse_entered.connect(_on_row_hover.bind(id))
		_list.add_child(row)
		_rows.append(row)
	_refresh_selection()


## 所有行的条目 id（顺序与面板一致），供门禁断言。
func row_ids() -> Array:
	var out: Array = []
	for row: Variant in _rows:
		out.append(str((row as ObjectRow).object_id))
	return out


func rows() -> Array:
	return _rows.duplicate()


func row_for(object_id: String) -> Button:
	for row: Variant in _rows:
		if str((row as ObjectRow).object_id) == object_id:
			return row as Button
	return null


func set_selected(object_id: String) -> void:
	_selected_id = object_id
	_refresh_selection()


func selected_id() -> String:
	return _selected_id


func selected_hint() -> String:
	return _hint.text if _hint != null else ""


## 拖放载荷的规范形态（面板与画布共享同一份定义）。
static func drag_payload(object_id: String) -> Dictionary:
	return {"l3d_object": object_id, "from": "object_library"}


static func is_object_payload(data: Variant) -> bool:
	return data is Dictionary and (data as Dictionary).has("l3d_object")


func _refresh_selection() -> void:
	for row: Variant in _rows:
		var button: ObjectRow = row
		button.set_pressed_no_signal(button.object_id == _selected_id)


func _on_row_pressed(object_id: String) -> void:
	set_selected(object_id)
	_hint.text = OBJECT_LIBRARY.hint_of(object_id)
	object_selected.emit(object_id)


func _on_row_input(event: InputEvent, object_id: String) -> void:
	if not (event is InputEventMouseButton):
		return
	var mouse: InputEventMouseButton = event as InputEventMouseButton
	if not mouse.pressed or not mouse.double_click or mouse.button_index != MOUSE_BUTTON_LEFT:
		return
	set_selected(object_id)
	object_activated.emit(object_id)


func _on_row_drag(object_id: String) -> void:
	set_selected(object_id)
	_hint.text = OBJECT_LIBRARY.hint_of(object_id)
	drag_started.emit(object_id)


func _on_row_hover(object_id: String) -> void:
	_hint.text = OBJECT_LIBRARY.hint_of(object_id)
