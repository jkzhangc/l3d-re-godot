extends Control
const Pointer := preload("res://script/ui/menu_pointer.gd")
## ── 架构定位 ──
## 标题和局内菜单共用。键盘、触摸点选和虚拟摇杆共用同一行索引。
signal closed
const UI := preload("res://script/ui/front_style.gd")
const Prefs := preload("res://script/player_preferences.gd")
const TABS := ["画面", "音频", "游戏", "键盘", "触控"]
const DISPLAY := ["画面比例", "分辨率", "显示模式", "帧率上限", "垂直同步", "缩放过滤", "2D 抗锯齿", "灯光闪烁", "人物影子", "遮挡阴影", "影子质量"]
const SOUND := ["音乐音量", "音效音量", "环境音量"]
const GAME := ["固定朝向", "拾取方式", "智能提示", "界面字体", "窗口样式", "文字居中", "血液颜色", "血液特效"]
const TOUCH := ["按键大小", "摇杆大小", "不透明度", "菜单操作", "按键布局", "恢复触控默认值"]
var p := Global.preferences
var tab := 0
var cursor := 0
var _tabs: Array[Button] = []
var _rows: Array[Button] = []
var _items: Array = []
var _body: VBoxContainer
var _scroll: ScrollContainer
var _help: Label
var _status: Label
var _saved := false
var _apply_button: Button
var _capture := ""
var _editing := false
var _box: VBoxContainer

func _ready() -> void:
	process_mode = PROCESS_MODE_ALWAYS
	add_to_group(&"direct_touch_ui")
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	UI.panel(self, Vector2.ZERO, Color("070d0f"))
	var box := VBoxContainer.new()
	add_child(box)
	box.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	box.offset_left = 80
	box.offset_right = -80
	box.offset_top = 42
	box.offset_bottom = -42
	box.add_theme_constant_override("separation", 14)
	_box = box
	var head := HBoxContainer.new()
	box.add_child(head)
	var heading := UI.label(head, "选项", 48)
	heading.size_flags_horizontal = SIZE_EXPAND_FILL
	_status = UI.label(head, "", 24, UI.GOLD)
	_apply_button = UI.button(head, "  应用并保存  ", _apply_and_save)
	_apply_button.focus_mode = FOCUS_NONE
	var back := UI.button(head, "  返回  ", _back)
	back.focus_mode = FOCUS_NONE
	UI.apply_title_button(back, 24, false, HORIZONTAL_ALIGNMENT_CENTER, 8.0)
	var tabs := HBoxContainer.new()
	box.add_child(tabs)
	for i in TABS.size():
		var b := UI.button(tabs, TABS[i], _page.bind(i))
		b.focus_mode = FOCUS_NONE
		b.size_flags_horizontal = SIZE_EXPAND_FILL
		_tabs.append(b)
	_scroll = ScrollContainer.new()
	box.add_child(_scroll)
	_scroll.size_flags_vertical = SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_body = VBoxContainer.new()
	_body.size_flags_horizontal = SIZE_EXPAND_FILL
	_scroll.add_child(_body)
	_help = UI.label(box, "", 24, UI.GOLD)
	_help.clip_text = true
	_page(0)

func _back() -> void:
	if _editing:
		return
	if _capture != "":
		_capture = ""
		_refresh()
		return
	closed.emit()
	queue_free()

func _page(index: int) -> void:
	if _editing:
		return
	tab = posmod(index, TABS.size())
	_capture = ""
	for i in TABS.size():
		_tabs[i].add_theme_stylebox_override("normal", UI.box(UI.RED if i == tab else Color("25312f")))
	cursor = 0
	_scroll.scroll_vertical = 0
	for child in _body.get_children():
		_body.remove_child(child)
		child.queue_free()
	_rows.clear()
	_items = [DISPLAY, SOUND, GAME, Prefs.ACTIONS + ["恢复默认按键"], TOUCH][tab].duplicate()
	if tab == 0 and Global.is_mobile_platform():
		_items.erase("分辨率")
		_items.erase("显示模式")
	if tab == 4 and (Global.touch_controls() == null or not Global.touch_controls().supports_layout_edit()):
		_items.erase("按键布局")
	for i in _items.size():
		var row := HBoxContainer.new()
		_body.add_child(row)
		var b := UI.button(row, "", _adjust.bind(i, 1))
		b.size_flags_horizontal = SIZE_EXPAND_FILL
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.focus_mode = FOCUS_NONE
		var value := UI.label(b, "", 24, UI.PAPER)
		value.name = "Value"
		value.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
		value.offset_right = -24
		value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		_rows.append(b)
		if tab != 3 and _items[i] not in ["按键布局", "恢复触控默认值"]:
			for step in [-1, 1]:
				var arrow := UI.button(row, "＜" if step < 0 else "＞", _adjust.bind(i, step))
				arrow.focus_mode = FOCUS_NONE
				arrow.custom_minimum_size.x = 76
	_refresh()

func _refresh() -> void:
	for i in _items.size():
		var key: String = _items[i]
		var b := _rows[i]
		b.add_theme_stylebox_override("normal", UI.box(UI.RED if i == cursor else Color("1b2524"), 24))
		if key == "分辨率":
			for button in b.get_parent().get_children():
				button.disabled = p.fullscreen
		b.text = key.replace("覚醒", "觉醒")
		b.get_node("Value").text = "请按新键  /  Esc 取消" if key == _capture else _value(key)
	_help.text = "上下选择   左右调整   Tab 切页   Esc 返回     ·     自动保存"
	if tab == 4:
		_help.text = "标题、选项和联机默认直接点按。布局编辑时可拖动按键，轻触切换显隐"
	elif Global.is_mobile_platform():
		_help.text = "点选分类和箭头调整，画面比例重启后生效"
	elif tab == 3:
		_help.text = "点选操作后按新键，Esc 取消。直选队员会自动添加 Ctrl"
	elif tab == 0 and p.fullscreen:
		_help.text = "全屏使用桌面分辨率，切回窗口后应用所选尺寸"

func _value(key: String) -> String:
	match key:
		"画面比例": return "4:3   标准" if p.classic else "16:9   宽屏"
		"分辨率": return "跟随桌面" if p.fullscreen else "%d × %d" % [p.resolution().x, p.resolution().y]
		"显示模式": return "全屏" if p.fullscreen else "窗口"
		"帧率上限": return str(p.fps) + " FPS" if p.fps else "不限"
		"垂直同步": return Global.on_off_label(p.vsync)
		"缩放过滤": return "线性" if p.linear else "邻近像素"
		"2D 抗锯齿": return ["关", "MSAA 2×", "MSAA 4×", "MSAA 8×"][p.msaa]
		"灯光闪烁": return Global.light_static_label()
		"人物影子": return Global.on_off_label(Global.char_shadows)
		"遮挡阴影": return Global.on_off_label(Global.light_occluders)
		"影子质量": return Global.shadow_quality_label()
		"固定朝向": return "按住式" if Global.facing_lock_mode else "切换式"
		"拾取方式": return Global.pickup_hold_label()
		"智能提示": return Global.action_hints_label()
		"界面字体": return Global.font_option_label()
		"窗口样式": return "RMVA 新窗口" if int(p.window_skin) == 1 else "原窗口"
		"文字居中": return Global.on_off_label(Global.menu_item_centered)
		"血液颜色": return Global.blood_color_label()
		"血液特效": return Global.on_off_label(Global.blood_enabled)
		"音乐音量": return "%d%%" % Global.music_volume
		"音效音量": return "%d%%" % Global.sfx_volume
		"环境音量": return "%d%%" % Global.bgs_volume
		"按键大小": return "%d%%" % p.button_size
		"摇杆大小": return "%d%%" % p.stick_size
		"不透明度": return "%d%%" % p.opacity
		"菜单操作": return "直接点按" if p.direct_touch else "点按 + 摇杆"
		"按键布局": return "拖动位置 / 显隐  ›"
	return p.key_name(key) if key in Prefs.ACTIONS else "重置"

func _adjust(i: int, step: int) -> void:
	if _editing:
		return
	cursor = i
	_capture = ""
	var key: String = _items[i]
	match key:
		"画面比例":
			p.classic = not p.classic
			if Global.is_mobile_platform() and p.save_mobile_canvas() != OK:
				p.classic = not p.classic
				_help.text = "无法保存启动画面比例"
				return
		"分辨率":
			if p.fullscreen:
				return
			p.width = Prefs.WIDTHS[posmod(Prefs.WIDTHS.find(p.width) + step, Prefs.WIDTHS.size())]
		"显示模式": p.fullscreen = not p.fullscreen
		"帧率上限": p.fps = Prefs.CAPS[posmod(Prefs.CAPS.find(p.fps) + step, Prefs.CAPS.size())]
		"垂直同步": p.vsync = not p.vsync
		"缩放过滤": p.linear = not p.linear
		"2D 抗锯齿": p.msaa = posmod(p.msaa + step, 4)
		"灯光闪烁": Global.set_light_static(not Global.light_static)
		"人物影子": Global.set_char_shadows(not Global.char_shadows)
		"遮挡阴影": Global.set_light_occluders(not Global.light_occluders)
		"影子质量": Global.cycle_shadow_quality(step)
		"固定朝向": Global.set_facing_lock_mode(1 - Global.facing_lock_mode)
		"拾取方式": Global.set_pickup_hold_mode(not Global.pickup_hold_mode)
		"智能提示": Global.set_show_action_hints(not Global.show_action_hints)
		"界面字体": Global.set_font_option(posmod(Global.font_option + step, Global.ui_font_option_count()))
		"窗口样式":
			p.window_skin = posmod(int(p.window_skin) + step, 2)
			Global.window_skin.refresh(get_tree(), p.window_skin == 1)
		"文字居中": Global.menu_item_centered = not Global.menu_item_centered
		"血液颜色": Global.cycle_blood_color(step)
		"血液特效": Global.set_blood_enabled(not Global.blood_enabled)
		"音乐音量": Global.set_music_volume(clampi(Global.music_volume + step * 5, 0, 100))
		"音效音量": Global.set_sfx_volume(clampi(Global.sfx_volume + step * 5, 0, 100))
		"环境音量": Global.set_bgs_volume(clampi(Global.bgs_volume + step * 5, 0, 100))
		"菜单操作": p.direct_touch = not p.direct_touch
		"按键大小": p.button_size = clampi(p.button_size + step * 5, 60, 110)
		"摇杆大小": p.stick_size = clampi(p.stick_size + step * 5, 60, 125)
		"不透明度": p.opacity = clampi(p.opacity + step * 5, 15, 100)
		"恢复默认按键": p.reset_keys()
		"恢复触控默认值":
			p.button_size = 90
			p.stick_size = 100
			p.opacity = 80
			p.direct_touch = true
			Global.reset_touch_layout()
		"按键布局":
			var tc := Global.touch_controls()
			if tc.enter_layout_edit():
				_editing = true
				_box.hide()
				tc.layout_edit_finished.connect(_restore, CONNECT_ONE_SHOT)
			return
		_:
			_capture = key
			_status.text = ""
			_refresh()
			return
	if tab == 4 and Global.touch_controls():
		Global.touch_controls().apply_saved_layout()
	if tab == 0:
		_apply_and_save(key in ["画面比例", "分辨率", "显示模式"])
	else:
		_save()

func _apply_and_save(resize := true) -> void:
	_capture = ""
	p.apply(get_window(), Global.is_mobile_platform(), resize)
	_save()
	# 窗口管理器可能在下一帧才报告新尺寸。
	await get_tree().process_frame
	await get_tree().process_frame
	_show_status()

func _save() -> void:
	_saved = Global.save_config()
	_refresh()
	_show_status()

func _show_status() -> void:
	if not _saved:
		_status.text = "保存失败，请检查写入权限"
		return
	var win := get_window()
	if Global.is_mobile_platform():
		_status.text = "已保存，比例重启生效" if win.content_scale_size != p.canvas() else "已应用并保存"
		return
	var actual := win.size
	var full := win.mode in [Window.MODE_FULLSCREEN, Window.MODE_EXCLUSIVE_FULLSCREEN]
	var note := "已应用并保存"
	if full != p.fullscreen or (not full and actual != p.resolution()):
		note = "已保存，窗口受限"
	_status.text = "%s  ·  %s %d × %d  " % [note, "全屏" if full else "窗口", actual.x, actual.y]

func _restore(_saved: bool) -> void:
	_editing = false
	_box.show()
	_refresh()

func _input(event: InputEvent) -> void:
	if _editing or not is_visible_in_tree():
		return
	if Pointer.back(event):
		_back()
	elif _capture != "":
		if event is InputEventKey and event.pressed and not event.echo:
			var code: int = event.physical_keycode if event.physical_keycode else event.keycode
			if code == KEY_ESCAPE:
				_back()
			else:
				var err := p.rebind(_capture, code)
				if err.is_empty():
					_capture = ""
					_save()
				else:
					_help.text = err
		elif event is InputEventAction and event.is_action_pressed("取消键"):
			_back()
		else:
			return
	elif event.is_action_pressed("取消键"):
		_back()
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_TAB:
		_page(tab + (-1 if event.shift_pressed else 1))
	elif event.is_action_pressed("上") or event.is_action_pressed("下"):
		cursor = posmod(cursor + (-1 if event.is_action_pressed("上") else 1), _items.size())
		_refresh()
		_scroll.ensure_control_visible(_rows[cursor])
	elif event.is_action_pressed("确定键") or event.is_action_pressed("开始游戏键"):
		_adjust(cursor, 1)
	elif event.is_action_pressed("左") or event.is_action_pressed("右"):
		var step := -1 if event.is_action_pressed("左") else 1
		if tab == 3:
			_page(tab + step)
		else:
			_adjust(cursor, step)
	else:
		return
	get_viewport().set_input_as_handled()
