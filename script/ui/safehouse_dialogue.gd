extends CanvasLayer
const Pointer := preload("res://script/ui/menu_pointer.gd")

## ── 架构定位 ──
## 系统：安全屋台词 ｜ 层：表现（CanvasLayer）
## 联机：**纯本地表现，零 RPC** —— 各端自己开自己的窗口、显示**自己角色**的台词。
##       原作的口径就是这样"各说各的"；同步反而会让四个人的台词互相覆盖。
## 职责：RM2K3 风格的台词窗口（窗口皮 + 头像 + 名字 + 台词 + ▼ 继续标记）。
##       按「确定键」翻到下一段；最后一段再按即关闭。
## 依赖：Global.apply_ui_font（字体唯一入口）、CharacterData.portrait_texture()（按索引裁好的头像）、
##       Global.lock_movement/unlock_movement（台词期间锁本地移动）
##
## 【不暂停画面；单人只冻结敌人】（2026-11-28 用户定稿）：
##   - 不暂停 SceneTree，BGM、环境音、特效与UI继续运行；单人才冻结敌人，联机不影响队友；
##   - 本机玩家移动与动作均锁定，不能举枪、开火、装填或投掷。
## 本层所有节点 mouse_filter = IGNORE，绝不拦截鼠标。

signal dialogue_closed
## 每一页真正显示时发出（index 从 0 开始）。剧情节点用它触发「第 N 页前的音效」。
signal page_shown(index: int)

@export_group("行为")
## 台词最多显示几段。普通安全屋 2~3 段；死亡岛第三关有「多啦A梦迎接+说明4屏+收尾」
## 夹在角色应答/道谢之间，最多 8 段 —— 上限必须覆盖它。
@export var max_pages: int = 8
## 台词出现的最小间隔（秒）——防止反复进出安全屋时刷屏。
@export var cooldown_seconds: float = 3.0

@onready var _window: Control = $Root/Window
@onready var _portrait_box: Control = $Root/Window/Content/PortraitBox
@onready var _portrait: TextureRect = $Root/Window/Content/PortraitBox/Portrait
@onready var _speaker: Label = $Root/Window/Content/TextBox/SpeakerLabel
@onready var _line: Label = $Root/Window/Content/TextBox/LineLabel
@onready var _mark: Label = $Root/Window/ContinueMark

var _pages: Array[String] = []
## 每页各自的说话人 / 头像（2026-10-30：A/B 两页可以随机到不同角色）。
var _page_speakers: Array[String] = []
var _page_portraits: Array[Texture2D] = []
var _page_before: Array[Array] = []
var _page_transitioning: bool = false
var _presentation_token: int = 0
const STORY_DATA := preload("res://script/story/story_script_data.gd")
var _page_index: int = 0
var _opened: bool = false
var _last_closed_msec: int = -100000
## 单人对话期间持有敌人冻结计数；联机不冻结，任何模式都不暂停 SceneTree。
var _enemies_frozen: bool = false


func _ready() -> void:
	## 窗口独立处理输入；对话冻结敌人不改变 SceneTree.paused。
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_process_unhandled_input(true)
	_window.visible = false
	Pointer.hit(_window, _advance)
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("apply_ui_font"):
		g.call("apply_ui_font", _speaker, 24)
		g.call("apply_ui_font", _line, 24)
		g.call("apply_ui_font", _mark, 24)
	_speaker.add_theme_color_override("font_color", Color("e8c44b"))
	_line.add_theme_color_override("font_color", Color("e7e4d7"))
	_mark.add_theme_color_override("font_color", Color("e7e4d7"))
	_mark.text = "▼"


## 打开台词窗口。pages 为待显示的段落（已按上限裁剪）；speaker 为显示名；
## portrait 为空时自动隐藏头像框（等美术素材到位后再接）。
func open(pages: Array, speaker_name: String, portrait: Texture2D = null) -> void:
	if pages.is_empty() or _too_soon():
		return
	var flat: Array[String] = []
	for p: Variant in pages:
		var s: String = str(p).strip_edges()
		if not s.is_empty():
			flat.append(s)
	if flat.is_empty():
		return
	_page_speakers.clear()
	_page_portraits.clear()
	_page_before.clear()
	for _i: int in range(flat.size()):
		_page_speakers.append(speaker_name)
		_page_portraits.append(portrait)
		_page_before.append([])
	_present(flat)


## ★2026-10-30：每页可以有不同的说话人 / 头像。
## entries = [{ "lines": Array[String], "speaker": String, "portrait": Texture2D }, ...]
## 用于「第 1 页随机到大雄、第 2 页随机到静香」的安全屋台词。
func open_mixed_pages(entries: Array[Dictionary]) -> void:
	if entries.is_empty() or _too_soon():
		return
	var texts: Array[String] = []
	var speakers: Array[String] = []
	var portraits: Array[Texture2D] = []
	var before: Array[Array] = []
	for entry: Dictionary in entries:
		var lines_v: Variant = entry.get("lines", [])
		var parts: Array[String] = []
		if lines_v is Array:
			for ln: Variant in (lines_v as Array):
				var s: String = str(ln).strip_edges()
				if not s.is_empty():
					parts.append(s)
		else:
			var one: String = str(lines_v).strip_edges()
			if not one.is_empty():
				parts.append(one)
		if parts.is_empty():
			continue
		texts.append("\n".join(parts))
		speakers.append(str(entry.get("speaker", "")))
		portraits.append(STORY_DATA.resolve_portrait(entry))
		var raw_before: Variant = entry.get("before", [])
		before.append(raw_before.duplicate(true) if raw_before is Array else [])
	if texts.is_empty():
		return
	_page_speakers = speakers
	_page_portraits = portraits
	_page_before = before
	_present(texts)


func _too_soon() -> bool:
	var now: int = Time.get_ticks_msec()
	return now - _last_closed_msec < int(cooldown_seconds * 1000.0)


func _present(flat: Array[String]) -> void:
	_pages = flat
	if max_pages > 0 and _pages.size() > max_pages:
		_pages = _pages.slice(0, max_pages)
		_page_speakers = _page_speakers.slice(0, max_pages)
		_page_portraits = _page_portraits.slice(0, max_pages)
		_page_before = _page_before.slice(0, max_pages)
	_page_index = 0
	_presentation_token += 1
	_opened = true
	_set_touch_menu(true)
	_window.visible = false
	_lock_movement()
	_lock_actions()
	_freeze_enemies_for_dialogue()
	_show_current_page()


## 安全屋首屏先响敲门声、等 0.5 秒再显示头像；关闭后不再恢复旧页。
func _show_current_page() -> void:
	var token: int = _presentation_token
	_page_transitioning = true
	var steps: Array = _page_before[_page_index] if _page_index < _page_before.size() else []
	for value: Variant in steps:
		if not _opened or token != _presentation_token:
			return
		if not value is Dictionary:
			continue
		var step: Dictionary = value
		match str(step.get("type", "")):
			"sound":
				var path: String = str(step.get("path", ""))
				var stream: AudioStream = load(path) as AudioStream if ResourceLoader.exists(path) else null
				var g: Node = get_node_or_null("/root/Global")
				if stream != null and g != null and g.has_method("play_sfx_managed"):
					## RM2K3 声像 50 = 居中；是本地 UI 声，不使用地图距离衰减。
					g.call("play_sfx_managed", stream, self, false,
						float(step.get("pitch", 1.0)), Vector2.INF, float(step.get("volume_db", 0.0)))
			"wait":
				var seconds: float = float(step.get("seconds", 0.0))
				if seconds > 0.0:
					await get_tree().create_timer(seconds, true).timeout
	if not _opened or token != _presentation_token:
		return
	_page_transitioning = false
	_window.visible = true
	_render_page()
	page_shown.emit(_page_index)


## 对话期间只冻结敌人；不暂停 SceneTree（否则整个画面 / 特效 / 动画都停）。
## 联机不冻结：Host/Client 各自本地冻结会造成「一边停一边走」的不同步。
func _freeze_enemies_for_dialogue() -> void:
	if _enemies_frozen or _is_online_session():
		return
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("freeze_enemies"):
		g.call("freeze_enemies")
	_enemies_frozen = true


func _unfreeze_enemies_after_dialogue() -> void:
	if not _enemies_frozen:
		return
	_enemies_frozen = false
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("unfreeze_enemies"):
		g.call("unfreeze_enemies")


func _is_online_session() -> bool:
	var net: Node = get_node_or_null("/root/Net")
	return net != null and net.has_method("is_online_session") and bool(net.call("is_online_session"))


func close() -> void:
	if not _opened:
		return
	_opened = false
	_set_touch_menu(false)
	_presentation_token += 1
	_page_transitioning = false
	_window.visible = false
	_unlock_movement()
	_unlock_actions()
	## 先恢复树再发 dialogue_closed：监听方（ChoiceDoor）可能在回调里立刻
	## 弹选项/继续流程，不能在 paused 状态下创建交互 UI。
	_unfreeze_enemies_after_dialogue()
	_last_closed_msec = Time.get_ticks_msec()
	dialogue_closed.emit()


## ★保险：窗口被直接释放（换场景 / 父节点销毁）时也要解锁，
## 否则 movement_locked 一直为 true → 玩家再也走不动。
func _exit_tree() -> void:
	if _opened:
		_unlock_movement()
		_unlock_actions()
	_opened = false
	_set_touch_menu(false)
	_presentation_token += 1
	_page_transitioning = false
	_unfreeze_enemies_after_dialogue()


func _lock_movement() -> void:
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("lock_movement"):
		g.call("lock_movement")


func _unlock_movement() -> void:
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("unlock_movement"):
		g.call("unlock_movement")


## 对话期间连攻击/举枪/投掷一起锁（2026-11-28 用户需求），不只锁移动。
func _lock_actions() -> void:
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("lock_actions"):
		g.call("lock_actions")


func _unlock_actions() -> void:
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("unlock_actions"):
		g.call("unlock_actions")


func is_open() -> bool:
	return _opened


## 显示**某角色的专有台词**。
## ★原作把「谁说什么」写死在事件文本里（说话人行 = `\>\C[4]名字\C[0]\<`），**不随机抽**。
##
## `pages` 是**页数组**（外层一页、内层该页的多行）：
##   - **同一页的多行同屏显示**（原作对话框一次显示说话人 + 数行正文）；
##   - 按确定键翻到下一页 —— 原作里 A 批（刚进安全屋）与 B 批（接着说）就是连续两页。
## 也兼容直接传扁平的 `Array[String]`（每个元素各自成一页）。
func open_character(pages: Array, speaker_name: String, portrait: Texture2D = null) -> void:
	var flat: Array = []
	for page: Variant in pages:
		if page is Array:
			var lines: Array = []
			for ln: Variant in (page as Array):
				var s: String = str(ln).strip_edges()
				if not s.is_empty():
					lines.append(s)
			if not lines.is_empty():
				flat.append("\n".join(lines))
			continue
		var one: String = str(page).strip_edges()
		if not one.is_empty():
			flat.append(one)
	open(flat, speaker_name, portrait)


func _render_page() -> void:
	if _page_index < 0 or _page_index >= _pages.size():
		return
	_line.text = _pages[_page_index]
	if _page_index < _page_speakers.size():
		_speaker.text = _page_speakers[_page_index]
	var portrait: Texture2D = _page_portraits[_page_index] if _page_index < _page_portraits.size() else null
	_portrait.texture = portrait
	_portrait_box.visible = portrait != null
	## ★每段都显示 ▼（用户 09-28：翻到第二句箭头就没了 —— 原著窗口里 ▼ 一直都在，
	## 它表示"按确定键继续"，而不是"后面还有一句"）。
	_mark.visible = true


func _advance() -> void:
	if _page_transitioning:
		return
	_page_index += 1
	if _page_index >= _pages.size():
		close()
		return
	_show_current_page()


func _input(event: InputEvent) -> void:
	if _opened and Pointer.back(event):
		get_viewport().set_input_as_handled()
		close()

func _unhandled_input(event: InputEvent) -> void:
	if not _opened:
		return
	if event.is_action_pressed("确定键"):
		get_viewport().set_input_as_handled()
		_advance()
	elif event.is_action_pressed("取消键"):
		get_viewport().set_input_as_handled()
		close()


## 地图内的对话/结算也必须切菜单模式；只抬层不切模式会残留战斗键。
func _set_touch_menu(active: bool) -> void:
	var tc: Node = Global.touch_controls()
	if tc == null:
		return
	if active:
		tc.push_menu_overlay(self)
	else:
		tc.pop_menu_overlay(self)
