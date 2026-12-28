extends Control
const Pointer := preload("res://script/ui/menu_pointer.gd")

## ── 架构定位 ──
## 系统：成就 ｜ 层：表现（Control，**代码构建、无 tscn**；由标题画面叠加打开）
## 联机：不涉及（纯本地查看）
## 职责：成就一览 —— 列出全部目录条目、达成状态与进度；确定/取消关闭。
## 依赖：Achievements、Global（字体）
##
## 【为什么做成叠加层而不是独立场景】独立场景要手写 tscn（锚点/字体/Theme 三处易错），
## 而这里只需要"盖在标题之上、关闭即销毁"，用 `add_child` 叠加最省事也最稳。

signal closed

const UI := preload("res://script/ui/front_style.gd")
const ACHIEVEMENTS := preload("res://script/achievements.gd")
const SHEET := preload("res://art/Title/modes.png")
const ICONS := {"clear_attack":0, "clear_night_hunter":1, "left_1_dead":2,
	"untouchable":5, "speedrun":3, "gentleman":0, "dark_finale":1, "no_save":4,
	"instakill_100":1, "backstab_100":0, "counter_100":3, "pills_10":5,
	"kill_1000":2, "swallow_female":1}
var _scroll := ScrollContainer.new()
var _done: Button


func _ready() -> void:
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	add_to_group(&"direct_touch_ui")
	process_mode = Node.PROCESS_MODE_ALWAYS
	ACHIEVEMENTS.load_progress()
	UI.panel(self, Vector2.ZERO, Color("0403059a"))
	var brand := TextureRect.new()
	brand.texture = preload("res://art/Title/wordmark.png")
	brand.mouse_filter = MOUSE_FILTER_IGNORE
	brand.modulate.a = 0.16
	add_child(brand)
	brand.size = Vector2(716, 168)
	brand.position = Vector2(size.x * 0.884 - 674, 42)
	var band := UI.panel(self, Vector2.ZERO, Color("01010190"))
	band.anchor_bottom = 0
	band.offset_top = 66
	band.offset_bottom = 176
	UI.label(band, "我的成就", 48).position = Vector2(size.x * 0.10, 4)
	UI.label(band, "查看已解锁的成就和下一项目标。", 24, UI.DIM).position = Vector2(size.x * 0.10, 66)

	var box := VBoxContainer.new()
	add_child(box)
	box.set_anchors_and_offsets_preset(PRESET_CENTER)
	box.offset_left = -480
	box.offset_right = 480
	box.offset_top = -240
	box.offset_bottom = 424
	box.add_theme_constant_override("separation", 10)
	var count := ACHIEVEMENTS.unlocked_count()
	var total := ACHIEVEMENTS.CATALOG.size()
	_bar(box, count, total)
	UI.label(box, "已解锁  %d / %d" % [count, total])
	box.add_child(_scroll)
	_scroll.size_flags_vertical = SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.follow_focus = true
	var list := VBoxContainer.new()
	list.size_flags_horizontal = SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", 7)
	_scroll.add_child(list)
	for entry: Dictionary in ACHIEVEMENTS.CATALOG:
		_entry(list, entry.id)
	_done = UI.button(box, "◀  完成", closed.emit)
	_done.size_flags_horizontal = SIZE_SHRINK_BEGIN
	_done.custom_minimum_size.x = 160
	_done.add_theme_stylebox_override("normal", UI.box(UI.RED))


func _bar(parent: Control, amount: int, total: int) -> void:
	var bar := ProgressBar.new()
	bar.show_percentage = false
	bar.max_value = total
	bar.value = amount
	bar.custom_minimum_size = Vector2(180, 16)
	bar.add_theme_stylebox_override("background", UI.box(Color("343233")))
	bar.add_theme_stylebox_override("fill", UI.box(Color("b9b7b4")))
	parent.add_child(bar)


func _entry(parent: Control, id: String) -> void:
	var unlocked := ACHIEVEMENTS.is_unlocked_any(id)
	var card := PanelContainer.new()
	parent.add_child(card)
	var style := UI.box(Color("272425f5") if unlocked else Color("1c1b1ceb"), 10)
	style.content_margin_top = 10
	style.content_margin_bottom = 10
	style.border_width_left = 4
	style.border_color = UI.RED if unlocked else Color("454043")
	card.add_theme_stylebox_override("panel", style)
	var row := HBoxContainer.new()
	card.add_child(row)
	row.add_theme_constant_override("separation", 16)
	var art := TextureRect.new()
	art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	art.custom_minimum_size = Vector2(78, 78)
	art.size_flags_vertical = SIZE_SHRINK_CENTER
	var tex := AtlasTexture.new()
	tex.atlas = SHEET
	var index: int = ICONS.get(id, 0)
	tex.region = Rect2(index % 3 * 384, floori(index / 3.0) * 384, 384, 384)
	art.texture = tex
	if not unlocked:
		art.modulate = Color("959392")
	row.add_child(art)
	var body := VBoxContainer.new()
	body.size_flags_horizontal = SIZE_EXPAND_FILL
	body.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_child(body)
	UI.label(body, ACHIEVEMENTS.name_of(id), 24, UI.GOLD if unlocked else UI.PAPER)
	var desc := UI.label(body, ACHIEVEMENTS.desc_of(id), 24, UI.DIM)
	desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var target := ACHIEVEMENTS.target_of(id)
	if target > 1:
		var amount := target if unlocked else ACHIEVEMENTS.progress_of(ACHIEVEMENTS.TEAM_SEAT, id)
		var progress := VBoxContainer.new()
		progress.alignment = BoxContainer.ALIGNMENT_CENTER
		row.add_child(progress)
		UI.label(progress, "%d / %d" % [amount, target])
		_bar(progress, amount, target)
	else:
		UI.label(row, "已达成" if unlocked else "未达成", 24, UI.GOLD if unlocked else UI.DIM)


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("取消键") or Pointer.back(event) or event.is_action_pressed("确定键"):
		get_viewport().set_input_as_handled()
		closed.emit()
	elif event.is_action_pressed("上", true) or event.is_action_pressed("下", true):
		_scroll.scroll_vertical += -105 if event.is_action_pressed("上", true) else 105
		get_viewport().set_input_as_handled()
