extends RefCounted
## ── 架构定位 ──
## 显示与操作偏好。由 Global 负责持久化，场景只读已校验过的值。
const WIDE := Vector2i(1728, 972)
const CLASSIC := Vector2i(1280, 960)
const WIDTHS := [960, 1280, 1440, 1600, 1920, 2560, 3840]
const CAPS := [0, 30, 45, 60, 90, 120, 144, 165, 240]
const ACTIONS := ["上", "下", "左", "右", "确定键", "取消键", "菜单键", "开始游戏键",
	"举起放下武器键", "行走键", "装填键", "推击键", "SA键", "功能键", "覚醒键",
	"主武器键", "副武器键", "治疗品键", "辅助品键", "投掷物键", "投掷加格键",
	"投掷减格键", "丢弃武器键", "切换角色键", "选择队员1键", "选择队员2键", "选择队员3键", "选择队员4键"]
const BOOT_FILE := "user://mobile_view.cfg"
var classic := false
var fullscreen := false
var width := 1280
var fps := 0
var vsync := true
var linear := false
var msaa := 0
var keymap := {}
var button_size := 90
var stick_size := 100
var opacity := 80
var direct_touch := true
## 窗口皮肤：0 = 原有 RM03 皮肤，1 = RMVA Window.png。默认使用 RMVA。
var window_skin := 1
var _defaults := {}

func _init() -> void:
	for action: String in ACTIONS:
		_defaults[action] = InputMap.action_get_events(action)

func to_dict() -> Dictionary:
	return {"classic":classic, "fullscreen":fullscreen, "width":width, "fps":fps,
		"vsync":vsync, "linear":linear, "msaa":msaa, "keymap":keymap.duplicate(),
		"button_size":button_size, "stick_size":stick_size, "opacity":opacity, "direct_touch":direct_touch,
		"window_skin": window_skin}

func restore(data: Variant) -> void:
	if not data is Dictionary:
		return
	for key: String in ["classic", "fullscreen", "vsync", "linear", "direct_touch"]:
		if data.get(key) is bool:
			set(key, data[key])
	for key: String in ["width", "fps", "msaa", "button_size", "stick_size", "opacity"]:
		if typeof(data.get(key)) not in [TYPE_INT, TYPE_FLOAT]:
			continue
		var value := int(data[key])
		match key:
			"width":
				if value in WIDTHS:
					width = value
			"fps":
				if value in CAPS:
					fps = value
			"msaa": msaa = clampi(value, 0, 3)
			"button_size": button_size = clampi(value, 60, 110)
			"stick_size": stick_size = clampi(value, 60, 125)
			"opacity": opacity = clampi(value, 15, 100)
	if typeof(data.get("window_skin")) in [TYPE_INT, TYPE_FLOAT]:
		window_skin = clampi(int(data.window_skin), 0, 1)
	if data.get("keymap") is Dictionary:
		reset_keys()
		for action: String in ACTIONS:
			var code: Variant = data.keymap.get(action)
			if typeof(code) in [TYPE_INT, TYPE_FLOAT] and int(code) > 0 and int(code) != KEY_ESCAPE:
				keymap[action] = int(code)
				_apply_key(action)

func key_name(action: String) -> String:
	var events := InputMap.action_get_events(action)
	return events[0].as_text().replace(" - Physical", "").replace(" (Physical)", "").replace("（物理）", "") if not events.is_empty() else "—"

func rebind(action: String, code: int) -> String:
	if action not in ACTIONS or code <= 0 or code in [KEY_ESCAPE, KEY_F1, KEY_TAB]:
		return "该键由系统保留"
	var event := InputEventKey.new()
	event.physical_keycode = code
	event.ctrl_pressed = action.begins_with("选择队员")
	# 原作装填和投掷加格、功能和减格同键。保留已有共用，禁止意外新增冲突。
	for other: String in ACTIONS:
		if other == action or other.begins_with("选择队员") != action.begins_with("选择队员"):
			continue
		if InputMap.action_has_event(other, event) and not InputMap.action_has_event(action, event):
			return "已用于「%s」，请选择其他按键" % other
	keymap[action] = code
	_apply_key(action)
	return ""

func _apply_key(action: String) -> void:
	Input.action_release(action)
	InputMap.action_erase_events(action)
	var k := InputEventKey.new()
	k.physical_keycode = int(keymap[action])
	k.ctrl_pressed = action.begins_with("选择队员")
	InputMap.action_add_event(action, k)
	for old: InputEvent in _defaults[action]:
		if not old is InputEventKey or old.physical_keycode == KEY_ESCAPE:
			InputMap.action_add_event(action, old)

func reset_keys() -> void:
	for action: String in keymap:
		Input.action_release(action)
		InputMap.action_erase_events(action)
		for event: InputEvent in _defaults[action]:
			InputMap.action_add_event(action, event)
	keymap.clear()

func canvas() -> Vector2i:
	return CLASSIC if classic else WIDE

func resolution() -> Vector2i:
	return Vector2i(width, roundi(width * float(canvas().y) / canvas().x))

func save_mobile_canvas() -> Error:
	# 启动阶段由引擎建立画布和输入变换。运行中的手机不重设 content_scale_size。
	var boot := ConfigFile.new()
	boot.set_value("display", "window/size/viewport_width", canvas().x)
	boot.set_value("display", "window/size/viewport_height", canvas().y)
	return boot.save(BOOT_FILE)

func apply(win: Window, mobile: bool, resize: bool = true) -> void:
	if not mobile and win.content_scale_size != canvas():
		win.content_scale_size = canvas()
	win.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS if linear else Window.CONTENT_SCALE_MODE_VIEWPORT
	win.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_LINEAR if linear else Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	win.msaa_2d = msaa
	Engine.max_fps = fps
	if DisplayServer.get_name() == "headless":
		return
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if vsync else DisplayServer.VSYNC_DISABLED)
	if mobile or not resize:
		return
	win.mode = Window.MODE_FULLSCREEN if fullscreen else Window.MODE_WINDOWED
	if not fullscreen:
		var area := DisplayServer.screen_get_usable_rect(win.current_screen)
		var target := resolution()
		var fit := minf(1.0, minf(float(area.size.x) / target.x, float(area.size.y - 48) / target.y))
		win.size = Vector2i((Vector2(target) * fit).round())
		if not OS.get_cmdline_args().has("--position"):
			win.position = area.position + (area.size - win.size) / 2
