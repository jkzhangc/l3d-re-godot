extends Node

const TITLE_SCENE = preload("res://scene/title_screen.tscn")
const TITLE_SCRIPT = preload("res://script/title_screen.gd")

# Do not enter the normal title _ready: it persists the seen-version key.
class QuietTitle extends "res://script/title_screen.gd":
	func _ready() -> void:
		set_process(false)
		set_process_input(false)

var _checks: int = 0
var _failures: int = 0

func _ready() -> void:
	call_deferred("_run")

func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		push_error("CHANGELOG_UI FAIL " + label)

func _frames(count: int = 3) -> void:
	for i in range(count):
		await get_tree().process_frame

func _run() -> void:
	Global._run_active = false
	Global._run_recorded = true
	var original_seen: String = Global.changelog_seen_version
	var versions: Array[Dictionary] = TITLE_SCRIPT.get_changelog_versions()
	_check(versions.size() == 7, "all seven versions kept")
	_check(versions[0]["version"] == "v0.49", "newest version first")
	var reconstructed: String = ""
	for version: Dictionary in versions:
		reconstructed += str(version["body"])
	_check(reconstructed == TITLE_SCRIPT.CHANGELOG_BODY, "grouping preserves every character and blank line")
	var title: Control = TITLE_SCENE.instantiate()
	title.set_script(QuietTitle)
	add_child(title)
	title.call("_open_update_log", false)
	await _frames(5)
	var sections: Array = title.get("_log_sections")
	_check(sections.size() == versions.size(), "one clickable header per version")
	_check(int(title.get("_log_selected_index")) == 0, "latest keyboard selection")
	_check((sections[0]["body"] as Control).visible, "latest starts expanded")
	for i in range(1, sections.size()):
		_check(not (sections[i]["body"] as Control).visible, "history starts collapsed " + str(i))
	# A real viewport GUI click must reach a header, not merely flip its test property.
	var first_button: Button = sections[0]["button"]
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.position = first_button.get_global_rect().get_center()
	click.pressed = true
	get_viewport().push_input(click, true)
	click = click.duplicate()
	click.pressed = false
	get_viewport().push_input(click, true)
	await _frames()
	_check(not (sections[0]["body"] as Control).visible, "viewport click actually collapses header")
	first_button.button_pressed = true
	await _frames()
	for entry: Dictionary in sections:
		var header_label: Label = entry["label"]
		_check(header_label.get_minimum_size().x < first_button.size.x - 12.0, "version header fits width")
	for argument: String in OS.get_cmdline_user_args():
		if argument.begins_with("--changelog-capture="):
			await RenderingServer.frame_post_draw
			var image: Image = get_viewport().get_texture().get_image()
			_check(image.save_png(argument.trim_prefix("--changelog-capture=")) == OK, "rendered screenshot saved")
	var latest_height: float = title.call("_log_scroll_max")
	_check(latest_height > 0.0, "latest can scroll to its last line")
	(sections[1]["button"] as Button).button_pressed = true
	await _frames()
	_check((sections[1]["body"] as Control).visible, "mouse/touch header expands history")
	_check(float(title.call("_log_scroll_max")) > latest_height, "expanded history extends scroll range")
	(sections[0]["button"] as Button).button_pressed = false
	(sections[1]["button"] as Button).button_pressed = false
	await _frames()
	_check(is_zero_approx(float(title.call("_log_scroll_max"))), "fully collapsed contents shrink")
	title.call("_select_changelog_version", -1)
	await _frames()
	_check(int(title.get("_log_selected_index")) == 0, "keyboard can select a previous version")
	var confirm := InputEventAction.new()
	confirm.action = &"确定键"
	confirm.pressed = true
	title.call("_input", confirm)
	await _frames()
	_check((sections[0]["body"] as Control).visible, "confirm expands rather than closes")
	_check(title.get("_update_log_panel") != null, "confirm keeps log open")
	for entry: Dictionary in sections:
		(entry["button"] as Button).button_pressed = true
	await _frames()
	title.call("_scroll_update_log", 100000.0)
	_check(is_equal_approx(float(title.get("_scroll_log_y")), float(title.call("_log_scroll_max"))), "scroll reaches last historical line")
	for entry: Dictionary in sections:
		(entry["button"] as Button).button_pressed = false
	await _frames()
	_check(is_zero_approx(float(title.get("_scroll_log_y"))), "collapse clamps stale scroll offset")
	var cancel := InputEventAction.new()
	cancel.action = &"取消键"
	cancel.pressed = true
	title.call("_input", cancel)
	_check(title.get("_update_log_panel") == null, "cancel closes log")
	title.call("_open_update_log", false)
	await _frames()
	_check((title.get("_log_sections")[0]["body"] as Control).visible, "reopening resets to latest")
	_check(Global.changelog_seen_version == original_seen, "test never modifies seen-version key")
	title.call("_close_update_log")
	title.queue_free()
	# Let managed close sounds finish and the audio thread release playback resources.
	await get_tree().create_timer(0.8).timeout
	await _frames(5)
	print("CHANGELOG_UI_RESULT checks=%d failures=%d" % [_checks, _failures])
	get_tree().quit(0 if _failures == 0 else 1)
