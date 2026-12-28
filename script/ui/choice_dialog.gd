class_name ChoiceDialog extends CanvasLayer
const Pointer := preload("res://script/ui/menu_pointer.gd")

## ── 架构定位 ──
## 系统：通用选项窗口（RM2K 风格）｜ 层：UI（CanvasLayer，layer 96）
## 联机：纯本地 UI；只在单人冻结敌人，不暂停场景树；锁本机玩家操作。
## 职责：复用对话框同款窗口（240,660)-(1040,916)，在窗口内左上显示纵向选项列表：
##       深色底 + 白字 + 选中白框；方向键上下、确定键确认、取消键选「否」，鼠标可点。
##       发出 `chosen(yes)`。
## 用法：
##   var dlg := CHOICE_SCENE.instantiate()
##   root.add_child(dlg)
##   dlg.chosen.connect(func(yes): ...)
##   dlg.open("要打开门吗？", "是", "否")

signal chosen(yes: bool)

const C_TEXT := Color("#f2f2f2")
const C_BORDER := Color("#d8d8d8")

@onready var _root: Control = $Root
@onready var _question_label: Label = $Root/Window/Options/Content/Question
@onready var _vbox: VBoxContainer = $Root/Window/Options/Content/VBox

var _items: Array[Dictionary] = []
var _index: int = 0
var _open: bool = false
var _locked: bool = false
var _enemies_frozen: bool = false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_root.visible = false
	Global.apply_ui_font(_question_label, 24)
	_question_label.add_theme_color_override("font_color", C_TEXT)


func open(question: String, yes_text: String = "是", no_text: String = "否") -> void:
	_question_label.text = question.strip_edges()
	_question_label.visible = not _question_label.text.is_empty()
	_items = [
		{"label": yes_text, "value": true},
		{"label": no_text, "value": false},
	]
	_index = 0
	_root.visible = true
	_open = true
	_set_touch_menu(true)
	_lock()
	_freeze_enemies()
	_rebuild()


func close() -> void:
	if not _open:
		return
	_open = false
	_set_touch_menu(false)
	_root.visible = false
	_unlock()
	_unfreeze_enemies()


func is_open() -> bool:
	return _open


func _item_style(selected: bool) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0)
	if selected:
		sb.border_color = C_BORDER
		sb.set_border_width_all(2)
		sb.set_corner_radius_all(3)
	sb.content_margin_left = 16
	sb.content_margin_right = 16
	sb.content_margin_top = 7
	sb.content_margin_bottom = 7
	return sb


func _rebuild() -> void:
	for child: Node in _vbox.get_children():
		_vbox.remove_child(child)
		child.queue_free()
	for i: int in _items.size():
		var entry: Dictionary = _items[i]
		var row := PanelContainer.new()
		row.mouse_filter = Control.MOUSE_FILTER_STOP
		row.add_theme_stylebox_override("panel", _item_style(i == _index))
		var label := Label.new()
		label.text = str(entry.get("label", ""))
		label.add_theme_font_size_override("font_size", 24)
		label.add_theme_color_override("font_color", C_TEXT)
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.custom_minimum_size = Vector2(400, 0)
		var g: Node = get_node_or_null("/root/Global")
		if g != null and g.has_method("apply_hint_font"):
			g.call("apply_hint_font", label, 24)
		row.add_child(label)
		var idx: int = i
		row.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		row.gui_input.connect(func(event: InputEvent):
			if event is InputEventMouseMotion and event.relative != Vector2.ZERO and idx != _index:
				_index = idx
				for item in _vbox.get_children():
					item.add_theme_stylebox_override("panel", _item_style(item.get_index() == idx))
			if event is InputEventMouseButton and (event as InputEventMouseButton).pressed \
					and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
				_index = idx
				_confirm())
		_vbox.add_child(row)


func _move(delta: int) -> void:
	if _items.is_empty():
		return
	_index = posmod(_index + delta, _items.size())
	_rebuild()


func _confirm() -> void:
	if not _open or _index < 0 or _index >= _items.size():
		return
	var value: bool = bool(_items[_index].get("value", _index == 0))
	close()
	chosen.emit(value)


func _input(event: InputEvent) -> void:
	if _open and Pointer.back(event):
		get_viewport().set_input_as_handled()
		_index = 1 if _items.size() > 1 else 0
		_confirm()

func _unhandled_input(event: InputEvent) -> void:
	if not _open:
		return
	if event.is_action_pressed("上") or event.is_action_pressed("ui_up"):
		get_viewport().set_input_as_handled()
		_move(-1)
	elif event.is_action_pressed("下") or event.is_action_pressed("ui_down"):
		get_viewport().set_input_as_handled()
		_move(1)
	elif event.is_action_pressed("确定键"):
		get_viewport().set_input_as_handled()
		_confirm()
	elif event.is_action_pressed("取消键"):
		get_viewport().set_input_as_handled()
		_index = 1 if _items.size() > 1 else 0
		_confirm()


func _lock() -> void:
	if _locked:
		return
	_locked = true
	var g: Node = get_node_or_null("/root/Global")
	if g != null:
		if g.has_method("lock_movement"):
			g.call("lock_movement")
		if g.has_method("lock_actions"):
			g.call("lock_actions")


func _unlock() -> void:
	if not _locked:
		return
	_locked = false
	var g: Node = get_node_or_null("/root/Global")
	if g != null:
		if g.has_method("unlock_movement"):
			g.call("unlock_movement")
		if g.has_method("unlock_actions"):
			g.call("unlock_actions")


func _freeze_enemies() -> void:
	if _enemies_frozen or _is_online_session():
		return
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("freeze_enemies"):
		g.call("freeze_enemies")
	_enemies_frozen = true


func _unfreeze_enemies() -> void:
	if not _enemies_frozen:
		return
	_enemies_frozen = false
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("unfreeze_enemies"):
		g.call("unfreeze_enemies")


func _is_online_session() -> bool:
	var net: Node = get_node_or_null("/root/Net")
	return net != null and net.has_method("is_online_session") and bool(net.call("is_online_session"))


func _exit_tree() -> void:
	close()


## 地图内的对话/结算也必须切菜单模式；只抬层不切模式会残留战斗键。
func _set_touch_menu(active: bool) -> void:
	var tc: Node = Global.touch_controls()
	if tc == null:
		return
	if active:
		tc.push_menu_overlay(self)
	else:
		tc.pop_menu_overlay(self)
