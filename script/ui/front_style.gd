extends RefCounted
## ── 架构定位 ──
## 标题、设置和联机共用的色板及控件。
const INK := Color("101715")
const PAPER := Color("eee9d8")
const DIM := Color("abb5ad")
const RED := Color("ac2a22")
const GOLD := Color("ecbf75")
const LIGHT := Color("fffaf2")
const OUTLINE := Color("201511")
const HIGHLIGHT_FROM := Color("a91d1cc8")
const HIGHLIGHT_TO := Color("4c000000")
const DISABLED := Color("6f6a66")
const ROW_EDGE := Color("abb5ad66")
const ROW_EDGE_DISABLED := Color("abb5ad33")

## 标题画面选项行的自绘底板：选中时为向左实、向右渐隐的红条 + 上下 2px 红线；
## 未选中时只画上下 2px 灰色细边，提示可点击区域。与 title_navigation.gd 的高亮同一套红值。
class RowStyle extends StyleBox:
	var highlight: Texture2D
	var solid: Texture2D
	var accent: Color
	var edge: Color
	var lit := false

	func _draw(canvas: RID, rect: Rect2) -> void:
		if rect.size.x <= 0.0 or rect.size.y <= 0.0:
			return
		var top := Rect2(rect.position, Vector2(rect.size.x, 2.0))
		var bottom := Rect2(rect.position + Vector2(0.0, rect.size.y - 2.0),
			Vector2(rect.size.x, 2.0))
		if not lit:
			solid.draw_rect(canvas, top, false, edge)
			solid.draw_rect(canvas, bottom, false, edge)
			return
		highlight.draw_rect(canvas, rect, false, Color.WHITE)
		solid.draw_rect(canvas, top, false, accent)
		solid.draw_rect(canvas, bottom, false, accent)

static var _bar_texture: GradientTexture2D = null
static var _solid_texture: ImageTexture = null

static func _ensure_row_textures() -> void:
	if _bar_texture == null:
		_bar_texture = GradientTexture2D.new()
		var gradient := Gradient.new()
		gradient.offsets = PackedFloat32Array([0.0, 1.0])
		gradient.colors = PackedColorArray([HIGHLIGHT_FROM, HIGHLIGHT_TO])
		_bar_texture.gradient = gradient
		_bar_texture.width = 64
		_bar_texture.height = 8
		_bar_texture.fill_from = Vector2(0, 0)
		_bar_texture.fill_to = Vector2(1, 0)
	if _solid_texture == null:
		var img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
		img.fill(Color.WHITE)
		_solid_texture = ImageTexture.create_from_image(img)

static func _row_style(lit: bool, pad: float, edge: Color = ROW_EDGE) -> StyleBox:
	_ensure_row_textures()
	var style := RowStyle.new()
	style.highlight = _bar_texture
	style.solid = _solid_texture
	style.accent = RED
	style.edge = edge
	style.lit = lit
	style.set_content_margin(SIDE_LEFT, pad)
	style.set_content_margin(SIDE_RIGHT, pad)
	style.set_content_margin(SIDE_TOP, 0.0)
	style.set_content_margin(SIDE_BOTTOM, 0.0)
	return style

static func _on_row_hover(enabled: bool, button: Button) -> void:
	button.set_meta(&"title_row_hover", enabled)
	_refresh_row_outline(button)

static func _on_row_toggled(_pressed: bool, button: Button) -> void:
	_refresh_row_outline(button)

static func _refresh_row_outline(button: Button) -> void:
	if not is_instance_valid(button):
		return
	var primary: bool = bool(button.get_meta(&"title_row_primary", false))
	var hovered: bool = bool(button.get_meta(&"title_row_hover", false))
	var lit: bool = primary or hovered or button.has_focus() or (button.toggle_mode and button.button_pressed)
	button.add_theme_constant_override("outline_size", 3 if lit else 1)

## 把任意按钮套成标题画面的选项行：透明底、常态灰字、悬停/聚焦/选中/主操作显示红条。
## 传 pixels <= 0 时保留按钮当前字号（不覆盖面板已有字号设置）。
static func apply_title_button(button: Button, pixels := -1, primary := false,
		align := HORIZONTAL_ALIGNMENT_LEFT, pad := 16.0) -> void:
	if pixels > 0:
		button.add_theme_font_size_override("font_size", pixels)
	button.alignment = align
	button.add_theme_color_override("font_color", LIGHT if primary else DIM)
	button.add_theme_color_override("font_hover_color", LIGHT)
	button.add_theme_color_override("font_pressed_color", LIGHT)
	button.add_theme_color_override("font_hover_pressed_color", LIGHT)
	button.add_theme_color_override("font_focus_color", LIGHT)
	button.add_theme_color_override("font_disabled_color", DISABLED)
	button.add_theme_color_override("font_outline_color", OUTLINE)
	button.add_theme_stylebox_override("normal", _row_style(primary, pad))
	button.add_theme_stylebox_override("hover", _row_style(true, pad))
	button.add_theme_stylebox_override("pressed", _row_style(true, pad))
	button.add_theme_stylebox_override("hover_pressed", _row_style(true, pad))
	button.add_theme_stylebox_override("disabled", _row_style(false, pad, ROW_EDGE_DISABLED))
	button.add_theme_stylebox_override("focus", _row_style(true, pad))
	button.set_meta(&"title_row_applied", true)
	button.set_meta(&"title_row_primary", primary)
	if not button.has_meta(&"title_row_wired"):
		button.set_meta(&"title_row_wired", true)
		button.set_meta(&"title_row_hover", false)
		button.mouse_entered.connect(_on_row_hover.bind(true, button))
		button.mouse_exited.connect(_on_row_hover.bind(false, button))
		button.focus_entered.connect(_refresh_row_outline.bind(button))
		button.focus_exited.connect(_refresh_row_outline.bind(button))
		button.toggled.connect(_on_row_toggled.bind(button))
	_refresh_row_outline(button)

static func title_button(parent: Node, caption: String, callback: Callable, pixels := 36,
		primary := false, align := HORIZONTAL_ALIGNMENT_LEFT, pad := 16.0) -> Button:
	var b := Button.new()
	b.text = caption
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.custom_minimum_size.y = 54
	apply_title_button(b, pixels, primary, align, pad)
	b.pressed.connect(callback)
	parent.add_child(b)
	return b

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
	var p := Panel.new()
	p.add_theme_stylebox_override("panel", box(color))
	parent.add_child(p)
	p.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	p.offset_left = inset.x
	p.offset_right = -inset.x
	p.offset_top = inset.y
	p.offset_bottom = -inset.y
	return p
