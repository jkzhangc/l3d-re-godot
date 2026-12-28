extends Control
const Pointer := preload("res://script/ui/menu_pointer.gd")

## ── 架构定位 ──
## 系统：操作说明 ｜ 层：表现（Control，独立场景，标题菜单进入）
## 联机：不涉及
## 职责：RM 窗口（角色选择/选择战役同款 WindowBg+WindowFrame）内滚动展示操作说明；
##       内容单一来源 = 工程根「操作说明.txt」（txt 也随发布带出，两处不会不同步）。
##       分类折叠 + 像素键帽；键盘/摇杆选择、确认展开，鼠标/触摸点按和拖动。
## 依赖：Global（字体/色表/阴影）、PanoramaBackdrop

const TITLE_SCENE := "res://scene/title_screen.tscn"
const GUIDE_TXT_PATH := "res://操作说明.txt"
## 本界面专用 BGM（2026-10-31 用户指定）。与大厅共用播放器，离开时由 stop_lobby_music 收尾。
const GUIDE_MUSIC_PATH := "res://music/瀬上純 - Advertise Prof.Omochao.mp3"

const BACKDROP_PATH := "res://art/Panorama/地下.png"
const WINDOW_BG_PATH := "res://art/System/Window background color.png"
const WINDOW_FRAME_PATH := "res://art/System/Window frame.png"
const COLOR_SHEET_PATH := "res://art/System/Text color, 20 types (each 16 x 16).png"

const COLOR_SHEET_UID := "uid://b0colwtfjbllj"

@export var window_size: Vector2 = Vector2(960, 840)
@export var scroll_speed: float = 420.0        ## ↑↓ 按住时的滚动速度（px/s）
@export var section_gap: float = 18.0          ## 段落标题上方的额外间距
@export var keycap_min_size: Vector2 = Vector2(44, 32)

var _content: Control = null
var _scroll: ScrollContainer = null
var _sections: Array[Dictionary] = []
var _selected_section: int = 0
var _nav_direction: int = 0
var _nav_repeat: float = 0.0
var _scroll_y: float = 0.0
var _font: Font = null
var _color_img: Image = null
var _text_color_index: int = 1
var _text_color_row: int = 0
var _accent_color_index: int = 5
var _accent_color_row: int = 1
## 是否移动端（_ready 时定一次；txt 里的键名据此本地化）。
var _is_mobile: bool = false


## ── 手机端键名映射（2026-09-30 用户需求）──
## 手机玩家没有键盘 —— txt 里写的 `[D]` / `[Z]` / `[X 或 Esc]` 对他们毫无意义。
## 这张表把 txt 里出现的**字面键名**翻成触摸层按钮名，让 `操作说明.txt` 保持单一来源
## （不需要维护两份文件），只在解析阶段按平台替换。
## ⚠ 与 `Global.KEY_HINT_TABLE` 的第二列保持同义（改触摸层按钮文字时两处都要改）。
const MOBILE_KEY_ALIAS: Dictionary = {
	"Z": "攻击", "X": "取消", "Esc": "取消", "P": "菜单", "D": "功能",
	"A": "装填", "S": "推击", "C": "SA", "E": "丢弃", "Q": "切人",
	"1": "第1格", "2": "第2格", "3": "治疗", "4": "辅助", "5": "投掷",
	## 2026-09-30：触摸层补齐了这三个按钮，手机端也有对应键帽名了
	"Ctrl": "慢走", "Shift": "举枪", "空格": "觉醒",
	## 方向键：手机上就是摇杆（菜单里也用摇杆上下选择）
	"↑↓←→": "摇杆", "↑↓": "摇杆",
}


func _ready() -> void:
	## 操作说明用自己的 BGM（2026-10-31 用户指定）；离开本界面时 stop_lobby_music 照常收尾。
	Global.play_lobby_music(GUIDE_MUSIC_PATH)
	_is_mobile = Global.is_mobile_platform()
	var g: Node = get_node_or_null("/root/Global")
	if g:
		## 字体（2026-09-24）：统一走 Global —— 跟随「设置 → 界面字体」。
		## 旧实现硬编码 ark-pixel-16px（实测缺字 1513/1733，绝大多数中文会走系统字体）。
		_font = g.get_ui_font() if g.has_method("get_ui_font") else g.get_text_font(16)
		var sheet_path: String = g.text_color_sheet_path if g.text_color_sheet_path != "" else COLOR_SHEET_PATH
		var sheet := load(sheet_path) as Texture2D
		_color_img = sheet.get_image() if sheet else null
		_text_color_index = g.text_color_index
		_text_color_row = g.text_color_row
	if _font == null:
		_font = ThemeDB.fallback_font
	_build_backdrop()
	_build_window()


## 下滚全景背景（角色选择同款），垫底。
func _build_backdrop() -> void:
	if ResourceLoader.exists(BACKDROP_PATH):
		var backdrop := PanoramaBackdrop.new()
		backdrop.texture_path = BACKDROP_PATH
		backdrop.bg_scale = 2.0
		backdrop.scroll_speed = 20.0
		backdrop.dim_alpha = 0.45
		add_child(backdrop)
		move_child(backdrop, 0)


func _build_window() -> void:
	var win := Control.new()
	win.name = "MenuWindow"
	win.size = window_size
	win.position = ((get_viewport_rect().size - window_size) * 0.5).floor()
	add_child(win)

	var bg_tex: Texture2D = load(WINDOW_BG_PATH) as Texture2D
	if bg_tex:
		var bg := TextureRect.new()
		bg.texture = bg_tex
		# 渐变底图整体拉伸（默认 STRETCH_SCALE），不平铺——渐变条平铺会出色带
		bg.size = window_size
		bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		win.add_child(bg)

	var frame_tex: Texture2D = load(WINDOW_FRAME_PATH) as Texture2D
	if frame_tex:
		var frame := NinePatchRect.new()
		frame.texture = frame_tex
		frame.patch_margin_left = 20
		frame.patch_margin_top = 20
		frame.patch_margin_right = 20
		frame.patch_margin_bottom = 20
		frame.size = window_size
		frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
		win.add_child(frame)

	# 标题 + 分隔线（角色选择同款）
	var title := _make_label("操作说明", 36, _text_color_index, _text_color_row, true)
	title.position = Vector2(28, 14)
	win.add_child(title)
	var sep := ColorRect.new()
	sep.color = Color(0.5, 0.5, 0.7, 0.5)
	sep.position = Vector2(20, 56)
	sep.size = Vector2(window_size.x - 40, 2)
	win.add_child(sep)

	var intro := _make_label("先选分类，再展开查看；各分类可独立收起。", 24,
		_text_color_index, _text_color_row, false)
	intro.position = Vector2(28, 76)
	win.add_child(intro)
	var expand := _make_toolbar_button("全部展开", Vector2(624, 68))
	expand.pressed.connect(_set_all_sections.bind(true))
	win.add_child(expand)
	var collapse := _make_toolbar_button("全部收起", Vector2(772, 68))
	collapse.pressed.connect(_set_all_sections.bind(false))
	win.add_child(collapse)
	var back := _make_toolbar_button("返回", Vector2(772, 12))
	back.pressed.connect(_go_back)
	win.add_child(back)

	# 原生滚动容器支持滚轮、滚动条与手机拖动，不手动补触摸坐标。
	_scroll = ScrollContainer.new()
	_scroll.name = "ScrollClip"
	_scroll.position = Vector2(24, 124)
	_scroll.size = Vector2(window_size.x - 48, window_size.y - 204)
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.follow_focus = false
	_scroll.scroll_deadzone = 12
	win.add_child(_scroll)
	var flow := VBoxContainer.new()
	flow.name = "Content"
	flow.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	flow.add_theme_constant_override("separation", 12)
	_scroll.add_child(flow)
	_content = flow
	_parse_and_build(GUIDE_TXT_PATH)

	var hint_text: String = "摇杆上下：选择 / 滚动　确认：展开 / 收起　取消：返回" if _is_mobile \
		else "↑↓ 选择 / 滚动　%s 展开 / 收起　← 收起　→ 展开　%s / Esc 返回" % [Global.key_hint(&"确定键"), Global.key_hint(&"取消键")]
	var hint := _make_label(hint_text, 24, _text_color_index, _text_color_row, false)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.position = Vector2(28, window_size.y - 68)
	hint.size = Vector2(window_size.x - 56, 56)
	win.add_child(hint)


func _make_toolbar_button(text: String, pos: Vector2) -> Button:
	var button := Button.new()
	button.text = text
	button.position = pos
	button.size = Vector2(136, 40)
	button.focus_mode = Control.FOCUS_NONE
	button.add_theme_font_override("font", _font)
	button.add_theme_font_size_override("font_size", 24)
	return button


## TXT 是游戏内和随包说明的唯一来源；每个【标题】成为独立可折叠分类。
func _parse_and_build(path: String) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_content.add_child(_make_plain_label("操作说明暂时无法读取，请返回重试。", _content_width()))
		return
	var body: VBoxContainer = null
	var title_skipped := false
	while not f.eof_reached():
		var line: String = f.get_line().strip_edges()
		if line.is_empty() or line.begins_with("="):
			continue
		if line.begins_with("@pc") or line.begins_with("@phone"):
			var only_phone: bool = line.begins_with("@phone")
			if _is_mobile != only_phone:
				continue
			line = line.substr(6 if only_phone else 3).strip_edges()
		if not title_skipped:
			title_skipped = true
			continue
		if line.begins_with("【"):
			body = _add_section(line.trim_prefix("【").trim_suffix("】"))
			continue
		if body == null:
			continue
		if line.begins_with("[") and line.find("]") > 1:
			var close: int = line.find("]")
			body.add_child(_build_keycap_row(line.substr(1, close - 1),
				_localize_inline(line.substr(close + 1).strip_edges())))
		else:
			body.add_child(_make_plain_label(
				_localize_inline(line.trim_prefix("·").strip_edges()), _content_width()))
	_select_section(0)


func _add_section(title: String) -> VBoxContainer:
	var index: int = _sections.size()
	var section := VBoxContainer.new()
	section.name = "Section%d" % index
	section.add_theme_constant_override("separation", 8)
	_content.add_child(section)
	var header := Button.new()
	header.name = "Header"
	header.alignment = HORIZONTAL_ALIGNMENT_LEFT
	header.custom_minimum_size.y = 52
	header.focus_mode = Control.FOCUS_NONE
	header.add_theme_font_override("font", _font)
	header.add_theme_font_size_override("font_size", 24)
	header.pressed.connect(_toggle_section.bind(index))
	section.add_child(header)
	var margin := MarginContainer.new()
	margin.name = "BodyMargin"
	margin.add_theme_constant_override("margin_left", 16)
	margin.add_theme_constant_override("margin_right", 16)
	margin.add_theme_constant_override("margin_bottom", 12)
	section.add_child(margin)
	var body := VBoxContainer.new()
	body.name = "Body"
	body.add_theme_constant_override("separation", 10)
	margin.add_child(body)
	_sections.append({"title": title, "header": header, "body": margin, "expanded": index == 0})
	_refresh_section(index)
	return body


func _refresh_section(index: int) -> void:
	var section: Dictionary = _sections[index]
	var expanded: bool = section["expanded"]
	section["body"].visible = expanded
	var header: Button = section["header"]
	header.text = "  %s  %02d  %s" % ["▼" if expanded else "▶", index + 1, section["title"]]
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.14, 0.23, 0.28, 0.96) if index == _selected_section else Color(0.09, 0.12, 0.17, 0.94)
	style.border_color = Color(0.5, 0.85, 0.82) if index == _selected_section else Color(0.28, 0.37, 0.46)
	style.set_border_width_all(2 if index == _selected_section else 1)
	style.set_content_margin_all(8)
	header.add_theme_stylebox_override("normal", style)
	var hover := style.duplicate() as StyleBoxFlat
	hover.bg_color = Color(0.2, 0.32, 0.36, 0.98)
	header.add_theme_stylebox_override("hover", hover)
	header.add_theme_stylebox_override("pressed", hover)


func _select_section(index: int) -> void:
	if _sections.is_empty():
		return
	var previous: int = _selected_section
	_selected_section = clampi(index, 0, _sections.size() - 1)
	_refresh_section(previous)
	_refresh_section(_selected_section)
	_ensure_selected_visible.call_deferred()


func _toggle_section(index: int) -> void:
	_select_section(index)
	_sections[index]["expanded"] = not _sections[index]["expanded"]
	_refresh_section(index)
	_ensure_selected_visible.call_deferred()


func _set_all_sections(expanded: bool) -> void:
	for i: int in _sections.size():
		_sections[i]["expanded"] = expanded
		_refresh_section(i)
	_ensure_selected_visible.call_deferred()


func _ensure_selected_visible() -> void:
	# VBox 的隐藏/展开布局延后一帧；收起长文后滚动范围也会由原生控件收敛。
	await get_tree().process_frame
	if is_inside_tree() and not _sections.is_empty():
		_scroll.ensure_control_visible(_sections[_selected_section]["header"])


## 把普通行里**内联**的键名替换成本平台的说法（例：`按 [Z] 看下一句` → `按 [攻击] 看下一句`）。
## 只认 `[X]` 形式 —— txt 里的裸键名已统一写成方括号，避免误伤普通文字。
func _desktop_cap(key: String) -> String:
	for action: StringName in Global.KEY_HINT_TABLE:
		if Global.KEY_HINT_TABLE[action][0] == key:
			return Global.key_hint(action)
	return key


func _localize_inline(text: String) -> String:
	var parts := text.split("[")
	for i in range(1, parts.size()):
		var end := parts[i].find("]")
		if end < 0:
			continue
		var key := parts[i].left(end)
		var caption := str(MOBILE_KEY_ALIAS.get(key, key)) if _is_mobile else _desktop_cap(key)
		parts[i] = caption + parts[i].substr(end)
	return "[".join(parts)


func _content_width() -> float:
	return _scroll.size.x - 60.0 if _scroll != null else 820.0


func _make_spacer(h: float) -> Control:
	var sp := Control.new()
	sp.custom_minimum_size = Vector2(0, h)
	return sp


## 普通文本行：显式宽度 + 自动换行（VBox 依实际高度堆叠，不再手算行数）。
func _make_plain_label(text: String, width: float) -> Label:
	var lbl := _make_label(text, 24, _text_color_index, _text_color_row, false)
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lbl.custom_minimum_size = Vector2(maxf(width - 8.0, 100.0), 0)
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return lbl


func _build_keycap_row(key_text: String, desc: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)

	## 键名拆分：
	## · `X 或 Esc` → 两个键帽（PC 一直如此）；
	## · `A / S` → **只在手机端**拆成「装填」「推击」两个键帽；
	##   ⚠ 只在 `/` 两侧**都是已知键名**时才拆 —— 否则 `Ctrl+1/2/3` 会被拆成
	##   「Ctrl+1」「2」「3」三个键帽（用例 ⑪ 抓到过）。
	##   PC 端一律不拆，保持原样的单个 `A / S` 键帽。
	var groups: PackedStringArray = key_text.split(" 或 ")
	if _is_mobile:
		var expanded := PackedStringArray()
		for g: String in groups:
			var parts: PackedStringArray = g.split("/")
			var all_known: bool = parts.size() > 1
			for p: String in parts:
				if not MOBILE_KEY_ALIAS.has(p.strip_edges()):
					all_known = false
					break
			if all_known:
				expanded.append_array(parts)
			else:
				expanded.append(g)
		groups = expanded

	var names := PackedStringArray()
	for token: String in groups:
		var t: String = token.strip_edges()
		if t.is_empty():
			continue
		if _is_mobile:
			t = str(MOBILE_KEY_ALIAS.get(t, t))
		else:
			t = _desktop_cap(t)
		## 手机端两个键可能映射到同一个按钮（X 与 Esc 都是「取消」）→ 只画一个键帽
		if names.has(t):
			continue
		names.append(t)
	for n: String in names:
		row.add_child(_make_keycap(n))

	if not desc.is_empty():
		var lbl := _make_label(desc, 24, _text_color_index, _text_color_row, false)
		lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(lbl)
	return row


## 像素键帽：深色底 + 浅色描边（StyleBoxFlat），中央字母/符号。
func _make_keycap(cap_text: String) -> Control:
	var cap := Panel.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.13, 0.13, 0.18, 0.95)
	style.border_color = Color(0.75, 0.75, 0.85, 0.95)
	style.set_border_width_all(2)
	style.set_corner_radius_all(3)
	cap.add_theme_stylebox_override("panel", style)

	var lbl := Label.new()
	lbl.text = cap_text
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	if _font:
		lbl.add_theme_font_override("font", _font)
	lbl.add_theme_font_size_override("font_size", 24)  ## 键帽文字略小于正文
	lbl.add_theme_color_override("font_color", Color(0.92, 0.92, 0.98))
	cap.add_child(lbl)

	var text_w: float = _font.get_string_size(cap_text, HORIZONTAL_ALIGNMENT_LEFT, -1, 24).x if _font else 30.0
	var w: float = maxf(keycap_min_size.x, text_w + 14.0)
	cap.custom_minimum_size = Vector2(w, keycap_min_size.y)
	lbl.set_anchors_preset(Control.PRESET_FULL_RECT)
	return cap


## 普通 Label（自动换行走不了 GradientLabel 单行渐变），补字体 + 色表着色 + 阴影。
func _make_label(text: String, font_size: int, color_index: int, color_row: int, bold: bool) -> Label:
	var lbl := Label.new()
	lbl.text = text
	GradientLabel.style_plain_label(lbl, _color_img, color_index, color_row, _font, font_size)
	if _font:
		lbl.add_theme_font_override("font", _font)
	lbl.add_theme_font_size_override("font_size", font_size)
	lbl.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 1))
	lbl.add_theme_constant_override("shadow_offset_x", 2)
	lbl.add_theme_constant_override("shadow_offset_y", 2)
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return lbl


## 长分类先连续滚动读完，再进入下一标题；折叠分类直接逐项选择。
func _process(delta: float) -> void:
	if _scroll == null or _sections.is_empty():
		return
	_scroll_y = float(_scroll.scroll_vertical)
	var dir: int = int(Input.is_action_pressed("下")) - int(Input.is_action_pressed("上"))
	if dir == 0:
		_nav_direction = 0
		_nav_repeat = 0.0
		return
	var section: Dictionary = _sections[_selected_section]
	var header: Control = section["header"]
	var body: Control = section["body"]
	var top: float = header.global_position.y - _content.global_position.y
	var bottom: float = body.global_position.y - _content.global_position.y + body.size.y
	if section["expanded"] and ((dir > 0 and bottom > _scroll_y + _scroll.size.y + 2.0) \
			or (dir < 0 and top < _scroll_y - 2.0)):
		_scroll_y = maxf(0.0, _scroll_y + float(dir) * scroll_speed * delta)
		_scroll.scroll_vertical = int(_scroll_y)
		_nav_direction = dir
		_nav_repeat = 0.15
		return
	_nav_repeat -= delta
	if dir != _nav_direction or _nav_repeat <= 0.0:
		_select_section(_selected_section + dir)
		_nav_repeat = 0.28 if dir != _nav_direction else 0.15
		_nav_direction = dir


func _input(event: InputEvent) -> void:
	if Pointer.back(event):
		get_viewport().set_input_as_handled()
		_go_back()

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("取消键"):
		get_viewport().set_input_as_handled()
		_go_back()
	elif not _sections.is_empty() and event.is_action_pressed("确定键"):
		get_viewport().set_input_as_handled()
		_toggle_section(_selected_section)
	elif not _sections.is_empty() and (event.is_action_pressed("左") or event.is_action_pressed("右")):
		get_viewport().set_input_as_handled()
		_sections[_selected_section]["expanded"] = event.is_action_pressed("右")
		_refresh_section(_selected_section)
		_ensure_selected_visible.call_deferred()


func _go_back() -> void:
	Global.stop_lobby_music()
	Global.go_to_title_screen()
