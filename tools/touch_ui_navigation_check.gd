extends Node

const TOUCH = preload("res://scene/ui/touch_controls.tscn")
const CHOICE = preload("res://scene/ui/choice_dialog.tscn")
# Real lobby layout/signals; skip only internet discovery (no external network in this regression).
class QuietLobby extends "res://script/network_lobby.gd":
	var returned := 0
	func _setup_connection_tabs() -> void:
		pass
	func _on_back_to_title_pressed() -> void:
		returned += 1

class QuietTitle extends "res://script/title_screen.gd":
	func _maybe_show_update_log_on_first_launch() -> void:
		pass # Test must never persist the seen-version key.

class QuietCampaign extends "res://script/campaign_select.gd":
	var returned := 0
	func _go_back() -> void:
		returned += 1

class QuietDifficulty extends "res://script/difficulty_select.gd":
	var confirmed := 0
	func _confirm() -> void:
		confirmed += 1

class QuietCharacters extends "res://script/character_select_menu.gd":
	var returned := 0
	var started := 0
	func _go_back() -> void:
		returned += 1
	func _confirm_team() -> void:
		started += 1 # Test UI only; never replace the real party or change scenes.

class OnlineChoice extends "res://script/ui/choice_dialog.gd":
	func _is_online_session() -> bool:
		return true

class OnlineDialogue extends "res://script/ui/safehouse_dialogue.gd":
	func _is_online_session() -> bool:
		return true

var _completed_stages := 0
var _checks := 0
var _failures := 0
var _answers: Array[bool] = []
var _tc: CanvasLayer

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	call_deferred("_run")

func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		push_error("TOUCH_UI FAIL " + label)
	else:
		print("TOUCH_UI PASS " + label)

func _frames(count: int = 3) -> void:
	for i in count:
		await get_tree().process_frame

func _touch(index: int, pos: Vector2, pressed: bool) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = pos
	event.pressed = pressed
	get_viewport().push_input(event, true)
	Input.flush_buffered_events()
	await _frames()

func _drag(index: int, pos: Vector2) -> void:
	var event := InputEventScreenDrag.new()
	event.index = index
	event.position = pos
	get_viewport().push_input(event, true)
	Input.flush_buffered_events()
	await _frames()

func _stick(direction: Vector2, release: bool = true) -> void:
	var joy: Control = _tc.get_node("Joystick")
	var origin := joy.get_global_rect().get_center()
	await _touch(7, origin, true)
	await _drag(7, origin + direction * 95.0)
	if release:
		await _touch(7, origin + direction * 95.0, false)

func _button(path: String) -> void:
	var button: Control = _tc.get_node(path)
	_check(button.is_visible_in_tree(), "virtual button visible " + path)
	var pos := button.get_global_rect().get_center()
	await _touch(8, pos, true)
	await _touch(8, pos, false)

func _run() -> void:
	Global._run_active = false
	Global._run_recorded = true
	await _frames()
	_tc = Global.touch_controls() as CanvasLayer
	if _tc == null:
		_tc = TOUCH.instantiate()
		_tc.name = "TouchControls"
		Global.add_child(_tc)
	_tc.visible = true
	# 此组覆盖可选的「点按 + 摇杆」模式，直接点按由 widescreen_check 覆盖。
	Global.preferences.direct_touch = false
	await _frames()
	var marker := Node.new()
	marker.name = "GameInit"
	add_child(marker)
	_tc.call("_apply_mode")
	_check(not _tc.call("is_menu_mode"), "gameplay starts in combat mode")
	await _check_gameplay_touch_lifecycle()
	var dlg: ChoiceDialog = CHOICE.instantiate()
	add_child(dlg)
	dlg.chosen.connect(func(yes: bool): _answers.append(yes))
	dlg.open("要打开门吗？")
	await _frames()
	_check(_tc.call("is_menu_mode"), "choice enables menu controls in map")
	_check(_tc.layer == 110, "choice raises touch layer")
	_check(not _tc.get_node("ActionPad/BtnReload").visible, "choice hides combat-only controls")
	await _stick(Vector2.DOWN)
	_check(dlg._index == 1, "real touch joystick selects No")
	_check(not Input.is_action_pressed("下"), "joystick release clears direction")
	await _stick(Vector2.UP)
	_check(dlg._index == 0, "real touch joystick selects Yes")
	var down := InputEventKey.new()
	down.keycode = KEY_DOWN
	down.physical_keycode = KEY_DOWN
	down.pressed = true
	get_viewport().push_input(down, true)
	await _frames()
	_check(dlg._index == 1, "keyboard down mapped to project and ui actions moves only once")
	down.pressed = false
	get_viewport().push_input(down, true)
	await _stick(Vector2.UP)
	_check(dlg._index == 0, "virtual up still works after keyboard navigation")
	await _button("ActionPad/BtnAttack")
	_check(_answers == [true], "touch confirm emits exactly one Yes")
	_check(not _tc.call("is_menu_mode"), "close restores combat controls")
	dlg.open("要打开门吗？")
	await _frames()
	await _button("SystemPad/BtnCancel")
	_check(_answers == [true, false], "touch cancel emits exactly one No")
	dlg.open("要打开门吗？")
	await _frames()
	await _stick(Vector2.DOWN, false)
	await _button("ActionPad/BtnAttack")
	var joy: Control = _tc.get_node("Joystick")
	await _touch(7, joy.get_global_rect().get_center() + Vector2(0, 95), false)
	_check(_answers == [true, false, false] and not Input.is_action_pressed("下"), "second finger confirms No while joystick held, then releases")
	dlg.open("要打开门吗？")
	await _frames()
	dlg.queue_free()
	await _frames()
	_check(not _tc.call("has_menu_overlay"), "free open choice clears overlay")
	_check(not Global.movement_locked, "free open choice unlocks movement")
	await _check_dialogue()
	await _check_pause()
	await _check_summary()
	await _check_existing_menus()
	marker.queue_free()
	await _frames()
	_tc.call("_apply_mode")
	await _check_frontend()
	await _check_lobby()
	await get_tree().create_timer(1.0, true).timeout
	_check(_completed_stages == 6, "all six regression stages completed")
	_check(not Global.movement_locked and not Global.actions_locked, "all modal locks balanced")
	_check(not _tc.call("has_menu_overlay"), "all overlays released")
	print("TOUCH_UI_COMPLETE checks=%d failures=%d" % [_checks, _failures])
	get_tree().quit(1 if _failures else 0)


func _check_dialogue() -> void:
	var enemy := Node.new()
	enemy.add_to_group("enemy")
	add_child(enemy)
	var dialogue: Node = load("res://scene/ui/safehouse_dialogue.tscn").instantiate()
	add_child(dialogue)
	dialogue.cooldown_seconds = 0
	dialogue.open(["第一段", "第二段"], "测试")
	await _frames()
	_check(_tc.call("is_menu_mode"), "dialogue switches to menu controls")
	_check(enemy.process_mode == Node.PROCESS_MODE_DISABLED and not get_tree().paused, "offline dialogue freezes enemies only")
	await _button("ActionPad/BtnAttack")
	_check(dialogue._page_index == 1 and dialogue._opened, "touch confirm advances dialogue")
	await _button("SystemPad/BtnCancel")
	_check(not dialogue._opened and not _tc.call("has_menu_overlay"), "touch cancel closes dialogue and overlay")
	_check(enemy.process_mode == Node.PROCESS_MODE_INHERIT, "dialogue close restores enemies")
	dialogue.open(["直接销毁"], "测试")
	dialogue.queue_free()
	await _frames()
	_check(not _tc.call("has_menu_overlay") and not Global.movement_locked, "destroy dialogue releases controls")
	var online: Node = load("res://scene/ui/safehouse_dialogue.tscn").instantiate()
	online.set_script(OnlineDialogue)
	add_child(online)
	online.open(["联机台词"], "测试")
	_check(enemy.process_mode == Node.PROCESS_MODE_INHERIT, "online dialogue does not freeze team world")
	var choice: ChoiceDialog = CHOICE.instantiate()
	choice.set_script(OnlineChoice)
	add_child(choice)
	online.dialogue_closed.connect(func(): choice.open("继续？"))
	online.close()
	await _frames()
	_check(_tc.call("is_menu_mode") and choice.is_open(), "dialogue to choice transfers menu ownership")
	_check(enemy.process_mode == Node.PROCESS_MODE_INHERIT, "online choice does not freeze enemies")
	online.queue_free()
	await _frames()
	_check(_tc.call("is_menu_mode"), "free previous dialogue preserves active choice overlay")
	choice.close()
	choice.queue_free()
	enemy.queue_free()
	await _frames()

	_completed_stages += 1

func _check_pause() -> void:
	var menu: Node = load("res://scene/menu.tscn").instantiate()
	add_child(menu)
	menu.call("_open_menu")
	await _frames()
	_check(get_tree().paused and _tc.call("is_menu_mode"), "pause menu uses menu controls while paused")
	await _stick(Vector2.DOWN)
	_check(menu._cursor_idx == 1, "paused menu responds to real touch joystick")
	menu.call("_enter_settings")
	await _frames()
	var before: int = menu._settings_cursor_idx
	await _stick(Vector2.DOWN)
	_check(menu._settings_cursor_idx != before, "pause settings touch navigation")
	await _button("SystemPad/BtnCancel")
	_check(not menu._in_settings and menu._menu_open, "pause settings touch cancel returns to menu")
	await _button("SystemPad/BtnCancel")
	_check(not get_tree().paused and not menu._menu_open, "pause menu touch cancel resumes")
	_check(not _tc.call("has_menu_overlay"), "pause close restores combat controls")
	menu.call("_open_menu")
	menu.call("reset_for_map_change")
	get_tree().paused = false # map-change orchestrator owns unpause in production
	_check(not _tc.call("has_menu_overlay"), "map reset removes pause overlay")
	menu.queue_free()
	await _frames()

	_completed_stages += 1

func _check_summary() -> void:
	var summary := ChapterSummary.new()
	summary.auto_show = false
	summary.summary_music = null
	add_child(summary)
	summary.show_summary()
	await get_tree().create_timer(0.4, true).timeout
	_check(get_tree().paused and _tc.call("is_menu_mode"), "chapter summary registers menu while paused")
	await _button("ActionPad/BtnAttack")
	_check((not is_instance_valid(summary) or not summary.visible) and not get_tree().paused, "summary touch confirm completes and resumes")
	_check(not _tc.call("has_menu_overlay"), "summary completion restores touch mode")
	if is_instance_valid(summary):
		summary.queue_free()
	await _frames()
	var other := ChapterSummary.new()
	other.auto_show = false
	other.pause_game = false
	add_child(other)
	other.show_summary()
	other.queue_free()
	await _frames()
	_check(not _tc.call("has_menu_overlay"), "destroy active summary cleans menu overlay")

	_completed_stages += 1

func _check_existing_menus() -> void:
	# These paths are read-only: no saving/loading slots and no gameplay scene change.
	for path: String in ["game_mode_menu", "save_point_menu", "save_slot_menu"]:
		var menu: Node = load("res://script/ui/" + path + ".gd").new()
		if path == "save_point_menu":
			menu.pause_game = false
		add_child(menu)
		await _frames()
		var before: int = menu._cursor
		await _stick(Vector2.DOWN)
		_check(menu._cursor != before, path + " real touch navigation")
		await _button("SystemPad/BtnCancel")
		_check(not is_instance_valid(menu) or menu.is_queued_for_deletion(), path + " virtual cancel closes")
		if is_instance_valid(menu):
			menu.queue_free()
		await _frames()
		_check(not _tc.call("has_menu_overlay"), path + " overlay released")

	_completed_stages += 1

func _check_lobby() -> void:
	var lobby: Control = load("res://scene/network_lobby.tscn").instantiate()
	lobby.set_script(QuietLobby)
	add_child(lobby)
	await _frames(6)
	lobby.name_edit.grab_focus()
	await _stick(Vector2.DOWN)
	var focus: Control = get_viewport().gui_get_focus_owner()
	_check(focus != null and focus != lobby.name_edit and focus.is_visible_in_tree(), "lobby native focus moves from virtual joystick")
	lobby.upnp_check.grab_focus()
	var was_checked: bool = lobby.upnp_check.button_pressed
	await _button("ActionPad/BtnAttack")
	_check(lobby.upnp_check.button_pressed != was_checked, "lobby checkbox toggles once with virtual confirm")
	_check(not Input.is_action_pressed("确定键"), "native confirm release leaves no held action")
	# Room settings use the real selector/checkbox widgets, without creating any network peer.
	lobby._connected = true
	lobby._sync_panels()
	lobby._open_room_settings()
	await _frames(5)
	lobby.friendly_fire_check.grab_focus()
	was_checked = lobby.friendly_fire_check.button_pressed
	await _button("ActionPad/BtnAttack")
	_check(lobby.friendly_fire_check.disabled and lobby.friendly_fire_check.button_pressed == was_checked, "client settings cannot change host-only checkbox")
	await _stick(Vector2.DOWN)
	focus = get_viewport().gui_get_focus_owner()
	_check(focus != null and lobby._settings_overlay.is_ancestor_of(focus), "settings focus stays inside modal")
	lobby._settings_done_btn.grab_focus()
	await _button("ActionPad/BtnAttack")
	_check(not lobby._settings_overlay.visible, "room settings native Done virtual confirm")
	lobby._open_room_settings()
	await _frames()
	await _button("SystemPad/BtnCancel")
	_check(not lobby._settings_overlay.visible and lobby.returned == 0, "settings cancel only closes settings")
	await _button("SystemPad/BtnCancel")
	_check(lobby.returned == 1, "lobby virtual cancel returns once")
	lobby._connected = false
	lobby.queue_free()
	Global.stop_lobby_music()
	await _frames()

	_completed_stages += 1


func _check_frontend() -> void:
	var title: Control = load("res://scene/title_screen.tscn").instantiate()
	title.set_script(QuietTitle)
	add_child(title)
	await _frames(5)
	await _stick(Vector2.DOWN)
	_check(title._cursor_idx == 1, "title joystick moves once")
	title._enter_settings()
	await _frames()
	await _stick(Vector2.DOWN)
	_check(title._settings_cursor_idx == 1, "title settings virtual navigation")
	await _button("SystemPad/BtnCancel")
	_check(not title._in_settings, "title settings touch cancel")
	title._open_update_log(false)
	await _frames(4)
	await _stick(Vector2.RIGHT)
	_check(title._log_selected_index == 1, "changelog joystick selects history")
	var expanded: bool = title._log_sections[1]["body"].visible
	await _button("ActionPad/BtnAttack")
	_check(title._log_sections[1]["body"].visible != expanded, "changelog touch confirm folds history")
	await _button("SystemPad/BtnCancel")
	_check(title._update_log_panel == null, "changelog virtual cancel")
	title.queue_free()
	await _frames()
	var campaign: Control = load("res://scene/campaign_select.tscn").instantiate()
	campaign.set_script(QuietCampaign)
	add_child(campaign)
	await _frames(5)
	await _stick(Vector2.DOWN)
	_check(campaign._cursor_idx == 1, "campaign joystick navigation")
	await _button("SystemPad/BtnCancel")
	_check(campaign.returned == 1, "campaign virtual back")
	campaign.queue_free()
	await _frames()
	var characters: Control = load("res://scene/character_select.tscn").instantiate()
	characters.set_script(QuietCharacters)
	add_child(characters)
	_tc.call("_apply_mode", "character_select_menu")
	await _frames(5)
	await _stick(Vector2.RIGHT)
	_check(characters._cursor_idx == 1, "character grid joystick right")
	await _button("ActionPad/BtnAttack")
	_check(characters._team_selection == [1], "character virtual confirm selects exactly once")
	await _button("ActionPad/BtnStart")
	_check(characters.started == 1, "character touch Start dispatches start action")
	await _button("SystemPad/BtnCancel")
	_check(characters._team_selection.is_empty(), "character virtual cancel undoes pick")
	await _button("SystemPad/BtnCancel")
	_check(characters.returned == 1, "character virtual cancel returns when empty")
	characters.queue_free()
	await _frames()
	_tc.call("_apply_mode")
	var difficulty: Control = load("res://scene/difficulty_select.tscn").instantiate()
	difficulty.set_script(QuietDifficulty)
	add_child(difficulty)
	await _frames(5)
	var difficulty_before: int = difficulty._cursor_idx
	await _stick(Vector2.DOWN)
	_check(difficulty._cursor_idx == difficulty_before + 1, "difficulty virtual joystick navigation")
	await _button("ActionPad/BtnAttack")
	_check(difficulty.confirmed == 1, "difficulty virtual confirm once without launching a run")
	difficulty.queue_free()
	await _frames()
	var collection: Node = load("res://script/ui/collection_menu.gd").new()
	add_child(collection)
	await _frames(5)
	await _stick(Vector2.UP)
	_check(collection._focus_tabs, "collection joystick enters category tabs")
	await _stick(Vector2.RIGHT)
	_check(collection._tab_idx == 1, "collection virtual category navigation")
	await _button("ActionPad/BtnAttack")
	_check(not collection._focus_tabs, "collection virtual confirm enters list")
	await _button("SystemPad/BtnCancel")
	_check(not is_instance_valid(collection), "collection virtual cancel closes")
	var records: Node = load("res://script/ui/records_menu.gd").new()
	add_child(records)
	await _frames()
	records._content_h = records._clip_h + 400.0 # Synthetic scroll extent, no persisted record changes.
	await _stick(Vector2.DOWN)
	_check(records._scroll > 0.0, "records joystick scrolls")
	await _button("SystemPad/BtnCancel")
	_check(not is_instance_valid(records), "records virtual cancel closes")
	var achievements: Control = load("res://script/ui/achievements_menu.gd").new()
	achievements.closed.connect(achievements.queue_free)
	add_child(achievements)
	await _frames()
	await _button("ActionPad/BtnAttack")
	_check(not is_instance_valid(achievements), "achievements virtual confirm closes")
	var guide: Control = load("res://script/controls_guide.gd").new()
	add_child(guide)
	await _frames(5)
	await _stick(Vector2.DOWN, false)
	await get_tree().create_timer(0.12, true).timeout
	_check(guide._selected_section > 0 or guide._scroll_y > 0.0, "controls guide joystick navigates accordion or scrolls expanded body")
	var joy: Control = _tc.get_node("Joystick")
	await _touch(7, joy.get_global_rect().get_center() + Vector2(0, 95), false)
	guide.queue_free()
	Global.stop_lobby_music()
	await _frames()
	_completed_stages += 1


func _check_gameplay_touch_lifecycle() -> void:
	var joy: Control = _tc.get_node("Joystick")
	var attack: Control = _tc.get_node("ActionPad/BtnAttack")
	await _stick(Vector2.RIGHT, false)
	_check(Input.is_action_pressed("右"), "gameplay joystick holds movement")
	for path: String in ["ActionPad/BtnPush", "ItemPad/BtnThrow", "ActionPad/BtnReload", "ActionPad/BtnHold", "ActionPad/BtnFunc", "SystemPad/BtnSwitch"]:
		var button: Control = _tc.get_node(path)
		button.set_custom_hidden(false)
		var pos := button.get_global_rect().get_center()
		await _touch(8, pos, true)
		_check(Input.is_action_pressed(button.action) and Input.is_action_pressed("右"), "multitouch gameplay action and movement " + String(button.action))
		await _touch(8, pos, false)
		_check(not Input.is_action_pressed(button.action) and Input.is_action_pressed("右"), "release action preserves movement " + String(button.action))
	await _touch(8, attack.get_global_rect().get_center(), true)
	_check(Input.is_action_pressed("确定键"), "attack can hold alongside joystick")
	attack.notification(NOTIFICATION_APPLICATION_FOCUS_OUT)
	joy.notification(NOTIFICATION_APPLICATION_FOCUS_OUT)
	await _frames()
	_check(not Input.is_action_pressed("确定键") and not Input.is_action_pressed("右"), "focus loss releases attack and movement without touch-up")
	_check(attack._touch_index == -2 and joy._active_index == -2, "focus loss clears finger ownership for next touch")
	# 失败也清理夹具输入，避免遮蔽后续原有菜单回归。
	attack._on_up()
	joy._release_all()
	await _stick(Vector2.LEFT, false)
	await _touch(8, attack.get_global_rect().get_center(), true)
	_tc.visible = false
	await _frames()
	_check(not Input.is_action_pressed("确定键") and not Input.is_action_pressed("左"), "hiding parent touch layer releases all held actions")
	attack._on_up()
	joy._release_all()
	await _touch(8, attack.get_global_rect().get_center(), false)
	await _touch(8, attack.get_global_rect().get_center(), true)
	_check(not Input.is_action_pressed("确定键"), "hidden touch layer cannot dispatch invisible attack")
	await _touch(8, attack.get_global_rect().get_center(), false)
	_tc.visible = true
	await _frames()
	await _touch(8, attack.get_global_rect().get_center(), true)
	_check(Input.is_action_pressed("确定键"), "returning from hidden layer accepts fresh attack")
	await _drag(8, Vector2(640, 300))
	_check(not Input.is_action_pressed("确定键"), "dragging attack finger out releases attack")
	await _touch(8, Vector2(640, 300), false)
	joy._release_all()
