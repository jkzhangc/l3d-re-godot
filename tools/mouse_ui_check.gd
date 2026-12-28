extends Node
## 通过视口投递真实鼠标事件。替代切场和写盘回调，避免改变玩家配置或存档。
class Campaign extends "res://script/campaign_select.gd":
	var chosen := -1
	func _confirm() -> void:
		chosen = _cursor_idx

class Difficulty extends "res://script/difficulty_select.gd":
	var chosen := -1
	func _confirm() -> void:
		chosen = _cursor_idx

class Characters extends "res://script/character_select_menu.gd":
	var started := false
	func _confirm_team() -> void:
		started = true

class Preferences extends "res://script/ui/preferences_menu.gd":
	var saves := 0
	func _save() -> void:
		saves += 1
		_saved = true
		_refresh()

var failures := 0
var checks := 0

func check(ok: bool, message: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		push_error("MOUSE FAIL " + message)

func frames() -> void:
	for i in 4:
		await get_tree().process_frame

func move(pos: Vector2) -> void:
	var motion := InputEventMouseMotion.new()
	motion.position = pos
	motion.relative = Vector2.ONE
	get_viewport().push_input(motion, true)

func click(pos: Vector2, key := MOUSE_BUTTON_LEFT) -> void:
	move(pos)
	for down in [true, false]:
		var event := InputEventMouseButton.new()
		event.position = pos
		event.button_index = key
		event.pressed = down
		get_viewport().push_input(event, true)
	await frames()

func center(node: Control) -> Vector2:
	return node.get_global_rect().get_center()

func _ready() -> void:
	process_mode = PROCESS_MODE_ALWAYS
	await frames()
	for classic in [false, true]:
		Global.preferences.classic = classic
		Global.preferences.apply(get_window(), false, false)
		await frames()
		await selections()
		await overlays()
	var prefs := Preferences.new()
	add_child(prefs)
	await frames()
	var p := Global.preferences
	p.fullscreen = true
	prefs._refresh()
	var width := p.width
	await click(center(prefs._rows[1]))
	check(p.width == width and prefs.saves == 0 and prefs._rows[1].disabled, "全屏锁定桌面分辨率")
	p.fullscreen = false
	prefs._refresh()
	var before := p.linear
	await click(center(prefs._rows[5]))
	check(p.linear != before and prefs.saves == 1, "即时调整")
	get_window().msaa_2d = (p.msaa + 1) % 4
	await click(center(prefs._apply_button))
	check(get_window().msaa_2d == p.msaa and prefs.saves == 2, "应用并保存")
	await click(Vector2.ONE, MOUSE_BUTTON_RIGHT)
	check(not is_instance_valid(prefs), "设置右键返回")
	Global.stop_lobby_music()
	print("MOUSE_RESULT checks=", checks, " failures=", failures)
	get_tree().quit(1 if failures else 0)

func selections() -> void:
	var campaign = load("res://scene/campaign_select.tscn").instantiate()
	campaign.set_script(Campaign)
	add_child(campaign)
	await frames()
	var i: int = campaign._item_labels.size() - 1
	await click(campaign._item_labels[i].global_position + Vector2(90, 18))
	check(campaign.chosen == i, "选择战役")
	campaign.free()
	var chars = load("res://scene/character_select.tscn").instantiate()
	chars.set_script(Characters)
	add_child(chars)
	await frames()
	var pos := center(chars._icon_rects[1])
	move(pos)
	check(chars._cursor_idx == 1 and chars._depart.disabled, "悬停预览")
	await click(pos)
	check(chars._team_selection == [1] and not chars._depart.disabled, "加入队伍")
	await click(center(chars._depart))
	check(chars.started, "出发")
	await click(pos)
	check(chars._team_selection.is_empty(), "移除队员")
	chars.free()
	var diff = load("res://scene/difficulty_select.tscn").instantiate()
	diff.set_script(Difficulty)
	add_child(diff)
	await frames()
	await click(diff._item_labels[2].global_position + Vector2(80, 20))
	check(diff.chosen == 2, "选择难度")
	move(diff._mod_labels[0].global_position + Vector2(50, 18))
	check(diff._cursor_idx == diff._item_labels.size(), "难度附加参数")
	diff.free()

func overlays() -> void:
	var pause = load("res://scene/menu.tscn").instantiate()
	add_child(pause)
	pause._open_menu()
	await frames()
	await click(pause._item_labels[1].global_position + Vector2(60, 12))
	check(pause._in_settings, "暂停菜单进入设置")
	await click(Vector2.ONE, MOUSE_BUTTON_RIGHT)
	check(pause._menu_open and not pause._in_settings, "只返回一层")
	await click(pause._item_labels[0].global_position + Vector2(60, 12))
	check(not pause._menu_open and not get_tree().paused, "继续游戏")
	pause.free()
	var point := preload("res://script/ui/save_point_menu.gd").new()
	add_child(point)
	await frames()
	await click(center(point._labels[1]))
	check(point._state == point.State.DIFFICULTY, "存档点难度")
	await click(center(point._back_button))
	check(point._state == point.State.MAIN, "返回存档点")
	await click(center(point._labels[0]))
	var slots = point._slot_menu
	check(slots != null, "打开档案")
	if slots:
		await click(center(slots._cells[1]), MOUSE_BUTTON_WHEEL_DOWN)
		check(slots._scroll_top == 1, "档案滚轮")
		await click(center(slots._arrow_up))
		check(slots._scroll_top == 0, "档案滚动箭头")
		move(center(slots._cells[2]))
		check(slots._cursor == 2, "档案悬停")
		await click(Vector2.ONE, MOUSE_BUTTON_RIGHT)
		check(is_instance_valid(point) and point._slot_menu == null, "档案右键只关顶层")
	if is_instance_valid(point):
		await click(Vector2.ONE, MOUSE_BUTTON_RIGHT)
	var dialogue = load("res://scene/ui/safehouse_dialogue.tscn").instantiate()
	add_child(dialogue)
	dialogue.open(["甲", "乙"], "对话")
	await frames()
	await click(center(dialogue._window))
	check(dialogue._page_index == 1, "对话翻页")
	await click(Vector2.ONE, MOUSE_BUTTON_RIGHT)
	check(not dialogue.is_open(), "关闭对话")
	dialogue.free()
	var choice = load("res://scene/ui/choice_dialog.tscn").instantiate()
	add_child(choice)
	choice.open("测试")
	await frames()
	move(center(choice._vbox.get_child(1)))
	check(choice._index == 1, "选择框预览")
	await click(Vector2.ONE, MOUSE_BUTTON_RIGHT)
	check(not choice.is_open(), "选择框取消")
	choice.free()
	var summary := ChapterSummary.new()
	summary.auto_show = false
	summary.summary_music = null
	add_child(summary)
	summary.show_summary()
	await get_tree().create_timer(0.4, true).timeout
	await click(center(summary._prompt_label))
	check(not get_tree().paused and (not is_instance_valid(summary) or not summary.visible), "结算继续")
	if is_instance_valid(summary):
		summary.queue_free()
