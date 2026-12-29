extends RefCounted
## 自绘菜单的点击区域使用父控件的局部坐标，由 Godot 处理缩放、裁剪和遮挡。
const UI := preload("res://script/ui/front_style.gd")

static func back(event: InputEvent) -> bool:
	return event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT

static func hit(parent: Control, activate: Callable, hover := Callable(), rect := Rect2()) -> Button:
	var button := Button.new()
	button.flat = true
	button.focus_mode = Control.FOCUS_NONE
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	for state in ["normal", "hover", "pressed", "hover_pressed"]:
		button.add_theme_stylebox_override(state, StyleBoxEmpty.new())
	parent.add_child(button)
	if rect.has_area():
		button.position = rect.position
		button.size = rect.size
	else:
		button.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if hover.is_valid():
		# 只在指针移动时更新，避免弹窗打开、键盘滚动时抢走选中项。
		button.gui_input.connect(func(event: InputEvent):
			if event is InputEventMouseMotion and event.relative != Vector2.ZERO:
				hover.call())
	button.pressed.connect(activate)
	return button

static func row(panel: Control, label: Control, height: float, offset: float, activate: Callable, hover: Callable) -> void:
	var button := hit(panel, activate, hover, Rect2(24, 0, panel.size.x - 48, height))
	# 渐变文字首帧完成排版后才有实际高度。
	var align := func():
		button.position.y = label.position.y + (label.size.y - height) * 0.5 + offset
	label.resized.connect(align)
	align.call()

static func action(parent: Node, callback: Callable, caption := "返回") -> Button:
	var button := UI.button(parent, caption, callback)
	button.focus_mode = Control.FOCUS_NONE
	button.custom_minimum_size = Vector2(120, 44)
	## 与标题菜单 / 联机大厅统一：常态透明底灰字 + 上下灰边，悬停亮红条。
	UI.apply_title_button(button, 24, false, HORIZONTAL_ALIGNMENT_CENTER, 8.0)
	button.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	button.offset_left = -152
	button.offset_right = -32
	button.offset_top = 24
	button.offset_bottom = 68
	return button
