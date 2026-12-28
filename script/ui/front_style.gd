extends RefCounted
## ── 架构定位 ──
## 标题、设置和联机共用的色板及控件。
const INK := Color("101715")
const PAPER := Color("eee9d8")
const DIM := Color("abb5ad")
const RED := Color("ac2a22")
const GOLD := Color("ecbf75")

static func box(color: Color, pad := 0) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.content_margin_left = pad
	style.content_margin_right = pad
	return style

static func label(parent: Node, caption: String, pixels := 24, tint := PAPER) -> Label:
	var l := Label.new()
	l.text = caption
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Global.apply_ui_font(l, pixels)
	l.add_theme_color_override("font_color", tint)
	parent.add_child(l)
	return l

static func button(parent: Node, caption: String, callback: Callable, pixels := 24) -> Button:
	var b := Button.new()
	b.text = caption
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.custom_minimum_size.y = 54
	# 按钮继承 Global 的根主题，切换界面字体时同步更新。
	b.add_theme_font_size_override("font_size", pixels)
	b.add_theme_color_override("font_color", PAPER)
	b.add_theme_stylebox_override("normal", box(Color("25312fe8"), 16))
	b.add_theme_stylebox_override("hover", box(Color("644039"), 16))
	b.add_theme_stylebox_override("pressed", box(RED, 16))
	var focus := box(Color.TRANSPARENT)
	focus.border_width_left = 5
	focus.border_color = GOLD
	b.add_theme_stylebox_override("focus", focus)
	b.pressed.connect(callback)
	parent.add_child(b)
	return b

static func panel(parent: Node, inset: Vector2, color: Color) -> Control:
	var p := ColorRect.new()
	p.color = color
	parent.add_child(p)
	p.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	p.offset_left = inset.x
	p.offset_right = -inset.x
	p.offset_top = inset.y
	p.offset_bottom = -inset.y
	return p
