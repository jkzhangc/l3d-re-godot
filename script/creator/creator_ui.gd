extends RefCounted

## 创意工坊统一 UI 主题与响应式尺寸。

const PAPER := Color("eee9d8")
const DIM := Color("abb5ad")
const RED := Color("ac2a22")
const GOLD := Color("ecbf75")
const PANEL := Color("182320f2")
const PANEL_2 := Color("25312fe8")
const LINE := Color("53635b")
const CHECKBOX_ICONS := preload("res://script/ui/ui_checkbox_icons.gd")

func install(root: Control) -> Theme:
	var theme := Theme.new()
	var global_node := root.get_node_or_null("/root/Global")
	if global_node != null and global_node.has_method("get_ui_font"):
		theme.default_font = global_node.call("get_ui_font")
	theme.default_font_size = 24
	var normal := _box(PANEL_2, LINE, 1, 8, 12)
	var hover := _box(Color("644039"), GOLD, 1, 8, 12)
	var pressed := _box(RED, GOLD, 2, 8, 12)
	var disabled := _box(Color("1a211f99"), Color("39443f99"), 1, 8, 12)
	var field := _box(Color("101715cc"), LINE, 1, 6, 10)
	var panel := _box(PANEL, Color("394a43"), 1, 10, 14)
	var focus := _box(Color.TRANSPARENT, GOLD, 2, 8, 12)
	for kind: String in ["Button", "MenuButton", "OptionButton"]:
		theme.set_stylebox("normal", kind, normal)
		theme.set_stylebox("hover", kind, hover)
		theme.set_stylebox("pressed", kind, pressed)
		theme.set_stylebox("disabled", kind, disabled)
		theme.set_stylebox("focus", kind, focus)
		theme.set_color("font_color", kind, PAPER)
		theme.set_color("font_hover_color", kind, PAPER)
		theme.set_color("font_pressed_color", kind, PAPER)
		theme.set_color("font_disabled_color", kind, DIM)
		theme.set_font_size("font_size", kind, 24)
	theme.set_stylebox("normal", "LineEdit", field)
	theme.set_stylebox("focus", "LineEdit", _box(Color("101715ee"), GOLD, 2, 6, 10))
	theme.set_color("font_color", "LineEdit", PAPER)
	theme.set_color("caret_color", "LineEdit", GOLD)
	theme.set_font_size("font_size", "LineEdit", 24)
	theme.set_stylebox("panel", "PanelContainer", panel)
	theme.set_stylebox("panel", "Panel", panel)
	theme.set_color("font_color", "Label", PAPER)
	theme.set_font_size("font_size", "Label", 24)
	theme.set_color("font_color", "CheckBox", PAPER)
	theme.set_font_size("font_size", "CheckBox", 24)
	CHECKBOX_ICONS.install(theme)
	theme.set_constant("separation", "VBoxContainer", 8)
	theme.set_constant("separation", "HBoxContainer", 8)
	root.theme = theme
	root.add_theme_color_override("font_color", PAPER)
	return theme


func bind_responsive(root: Control, callback: Callable) -> void:
	var viewport := root.get_viewport()
	if viewport != null and not viewport.size_changed.is_connected(callback):
		viewport.size_changed.connect(callback)
	callback.call()


func viewport_size(root: Control) -> Vector2:
	var viewport := root.get_viewport()
	return viewport.size if viewport != null else Vector2(1728, 972)


func _box(bg: Color, border: Color, border_width: int, radius: int, pad: int) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = bg
	style.border_color = border
	style.border_width_left = border_width
	style.border_width_top = border_width
	style.border_width_right = border_width
	style.border_width_bottom = border_width
	style.corner_radius_top_left = radius
	style.corner_radius_top_right = radius
	style.corner_radius_bottom_left = radius
	style.corner_radius_bottom_right = radius
	style.content_margin_left = pad
	style.content_margin_right = pad
	style.content_margin_top = 6
	style.content_margin_bottom = 6
	return style
