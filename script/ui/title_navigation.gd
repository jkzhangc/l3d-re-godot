extends Control
const Pointer := preload("res://script/ui/menu_pointer.gd")
## ── 架构定位 ──
## 标题海报轮播、纵向菜单与侧展菜单。这里只派发意图，切场景由标题页负责。
signal chosen(action: String)
const UI := preload("res://script/ui/front_style.gd")
const SHEET := preload("res://art/Title/modes.png")
const BORDER := preload("res://art/Title/print_border.png")
const LOGO := preload("res://art/Title/wordmark.png")
const MODES := ["战役模式", "联机游戏", "计时竞速", "限时挑战", "继续游戏", "收藏馆"]
const DESCS := [
	"独自踏上逃生之路，或与队友一起完成战役。",
	"创建或加入房间，与最多三名队友并肩作战。",
	"从第一步开始计时，刷新你的战役通关纪录。",
	"在倒计时结束前撤离，击杀感染者能争取更多时间。",
	"读取存档，从上次抵达的存档点继续。",
	"查看旅途中收集的武器、道具和装备。"
]
const MENU := ["成就", "选项", "游玩记录", "操作说明", "更新日志", "退出游戏"]
const BRANCHES := {
	"战役模式":["单人战役", "联机游戏", "继续游戏"],
	"选项":["画面", "音频", "游戏", "键盘", "触控"],
	"游玩记录":["游玩统计", "竞速记录", "限时挑战记录"]
}
const LIGHT := Color("fffaf2")
const DIM := Color("aaa5a1")
const RED := Color("cc1815")
var mode := 0
var cursor := 0
var side := -1
var rows: Array[Button] = []
var items: Array[Button] = []
var cards: Array[Button] = []
var _left: Button
var _right: Button
var _border: TextureRect
var _desc: Label
var _brand: TextureRect
var _caption: Label
var _anchor := Vector2.ZERO
var _pop := Vector2.ZERO
var _fade: GradientTexture2D
var _highlight: GradientTexture2D
var _tween: Tween
var _outside: Button

func _ready() -> void:
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	_fade = _gradient(Color("010103eb"), Color("02010300"))
	_highlight = _gradient(Color("a91d1cc8"), Color("4c000000"))
	_brand = _picture(self, LOGO)
	_brand.set_anchors_and_offsets_preset(PRESET_TOP_LEFT)
	_brand.modulate = Color("ddd4c75c")
	_caption = UI.label(self, "のび太的求生之路", 36, Color("d6cec5ae"))
	_caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_caption.add_theme_constant_override("outline_size", 0)
	_caption.modulate.a = 0.75
	for i in MODES.size():
		var b := _button(self, "", _card_click.bind(i))
		b.mouse_entered.connect(_card_hover.bind(i))
		_picture(b, null)
		cards.append(b)
	_border = _picture(cards[0], BORDER)
	_left = _button(self, "◀", turn.bind(-1))
	_right = _button(self, "▶", turn.bind(1))
	for i in MENU.size() + 1:
		var b := _button(self, "" if i == 0 else MENU[i - 1], _click.bind(i))
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.mouse_entered.connect(_hover.bind(i))
		rows.append(b)
	_desc = UI.label(self, "", 24)
	_outside = _button(self, "", dismiss)
	_outside.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	_outside.hide()
	for i in 5:
		var b := _button(self, "", _side_click.bind(i), 24)
		b.mouse_entered.connect(_side_hover.bind(i))
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		items.append(b)
	resized.connect(_layout)
	_layout()
	_refresh()

func _gradient(a: Color, b: Color) -> GradientTexture2D:
	var tex := GradientTexture2D.new()
	tex.gradient = Gradient.new()
	tex.gradient.colors = PackedColorArray([a,b])
	return tex

func _picture(parent: Control, tex: Texture2D) -> TextureRect:
	var pic := TextureRect.new()
	pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	pic.texture = tex
	pic.texture_filter = TEXTURE_FILTER_LINEAR
	pic.mouse_filter = MOUSE_FILTER_IGNORE
	parent.add_child(pic)
	pic.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	return pic

func _button(parent: Control, text: String, callback: Callable, pixels := 36) -> Button:
	var b := UI.button(parent, text, callback, pixels)
	b.focus_mode = FOCUS_NONE
	b.custom_minimum_size = Vector2.ZERO
	for state in ["normal", "hover", "pressed"]:
		b.add_theme_stylebox_override(state, StyleBoxEmpty.new())
	return b

func _layout() -> void:
	var x := roundf(size.x * 0.116)
	var top := 388.0
	var large := minf(314.0, size.x * 0.218)
	var first := maxf(x + large + 92, size.x * 0.355)
	var small := floorf((size.x - x - first - 40) / 5)
	_anchor = Vector2(x, 410)
	_brand.size = Vector2(716, 168)
	_brand.position = Vector2(size.x - x - 674, 42)
	_caption.position = Vector2(size.x - x - 544, 165)
	_caption.size = Vector2(420, 44)
	for i in cards.size():
		var b := cards[i]
		var edge := large if i == 0 else small
		b.size = Vector2.ONE * edge
		b.pivot_offset = b.size * 0.5
		b.position = Vector2(x if i == 0 else first + (i-1)*(small+10), top - edge).round()
	cards[0].rotation_degrees = -3.2
	_left.position = Vector2(x-75, top-62)
	_right.position = Vector2(x+large+12, top-62)
	for arrow in [_left,_right]:
		arrow.size = Vector2(64,74)
	_desc.position = _anchor + Vector2(0, 50)
	_desc.size = Vector2(size.x - 2*x, 36)
	for i in rows.size():
		rows[i].position = Vector2(x, _anchor.y if i == 0 else 516 + (i-1)*50)
		rows[i].size = Vector2(340, 50)
	_layout_side()
	queue_redraw()

func _layout_side() -> void:
	_pop = rows[cursor].position + Vector2(350, 0)
	for i in items.size():
		items[i].position = _pop + Vector2(18, 44*i)
		items[i].size = Vector2(424, 44)

func _draw() -> void:
	if rows.is_empty():
		return
	draw_texture_rect(_fade, Rect2(0, _anchor.y - 8, size.x * 0.82, 99), false, Color(1,1,1,0.87))
	if side >= 0 or cursor != 0:
		var pos := rows[cursor].position
		var width := 350 if side >= 0 else 284
		draw_texture_rect(_highlight, Rect2(pos, Vector2(width, 50)), false)
		draw_line(pos, pos + Vector2(width,0), RED, 2)
		draw_line(pos + Vector2(0,50), pos + Vector2(width,50), RED, 2)
	if side >= 0:
		var height := _choices().size() * 44.0
		draw_rect(Rect2(_pop, Vector2(452,height)), Color("060404ee"))
		draw_texture_rect(_fade, Rect2(_pop + Vector2(452,0), Vector2(84,height)), false)
		draw_line(_pop, _pop + Vector2(452,0), RED, 2)
		draw_line(_pop + Vector2(0,50), _pop + Vector2(0,height), RED, 2)
		draw_line(_pop + Vector2(0,height), _pop + Vector2(452,height), RED, 2)

func _action() -> String:
	return MODES[mode] if cursor == 0 else MENU[cursor - 1]

func _choices() -> Array:
	return BRANCHES.get(_action(), [])

func _tint(b: Button, active: bool) -> void:
	for state in ["font_color", "font_hover_color", "font_pressed_color"]:
		b.add_theme_color_override(state, LIGHT if active else DIM)
	b.add_theme_color_override("font_outline_color", Color("201511"))
	b.add_theme_constant_override("outline_size", 3 if active else 1)

func _refresh() -> void:
	rows[0].text = MODES[mode]
	_desc.text = DESCS[mode]
	_desc.visible = side < 0 or cursor != 0
	_desc.modulate.a = 1.0 if cursor == 0 else 0.66
	for i in cards.size():
		var idx := (mode + i) % cards.size()
		var pic := cards[i].get_child(0) as TextureRect
		if cards[i].get_meta(&"mode", -1) != idx:
			var tex := AtlasTexture.new()
			tex.atlas = SHEET
			tex.region = Rect2((idx%3)*384, floori(idx/3.0)*384,384,384)
			pic.texture = tex
			cards[i].set_meta(&"mode", idx)
		pic.modulate = Color.WHITE if cursor == 0 else Color("969390")
	_border.visible = cursor == 0
	for i in rows.size():
		_tint(rows[i], i == cursor)
	_outside.visible = side >= 0
	var options := _choices()
	for i in items.size():
		items[i].visible = side >= 0 and i < options.size()
		if items[i].visible:
			items[i].text = options[i]
			_tint(items[i], i == side)
	_layout_side()
	queue_redraw()

func _card_hover(i: int) -> void:
	if i == 0:
		_hover(0)

func _card_click(i: int) -> void:
	if i == 0:
		_click(0)
	else:
		turn(i)

func turn(step: int) -> void:
	cursor = 0
	mode = posmod(mode + step, MODES.size())
	Global.play_ui_sfx("cursor")
	_refresh()
	if _tween:
		_tween.kill()
	cards[0].scale = Vector2.ONE * 0.92
	_tween = create_tween()
	_tween.tween_property(cards[0], "scale", Vector2.ONE, 0.16).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)

func _hover(index: int) -> void:
	if side < 0 and cursor != index:
		cursor = index
		_refresh()

func _click(index: int) -> void:
	cursor = index
	Global.play_ui_sfx("confirm")
	if not _choices().is_empty():
		side = 0
		_refresh()
	else:
		chosen.emit(_action())

func _side_hover(index: int) -> void:
	if side >= 0 and side != index:
		side = index
		_refresh()

func _side_click(index: int) -> void:
	var action: String = _choices()[index]
	dismiss()
	chosen.emit(action)

func dismiss() -> void:
	side = -1
	_refresh()

func navigate(event: InputEvent) -> bool:
	if event.is_action_pressed("取消键") or Pointer.back(event):
		if side < 0:
			return false
		dismiss()
	elif event.is_action_pressed("确定键") or event.is_action_pressed("开始游戏键"):
		if side >= 0:
			_side_click(side)
		else:
			_click(cursor)
	elif event.is_action_pressed("上") or event.is_action_pressed("下"):
		var step := -1 if event.is_action_pressed("上") else 1
		if side >= 0:
			side = posmod(side + step, _choices().size())
		else:
			cursor = posmod(cursor + step, rows.size())
		Global.play_ui_sfx("cursor")
		_refresh()
	elif event.is_action_pressed("左") or event.is_action_pressed("右"):
		var step := -1 if event.is_action_pressed("左") else 1
		if side >= 0:
			if step < 0:
				dismiss()
			else:
				_side_click(side)
		elif cursor == 0:
			turn(step)
		elif step > 0 and not _choices().is_empty():
			_click(cursor)
		else:
			return false
	else:
		return false
	return true
