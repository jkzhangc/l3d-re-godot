extends Control
## ── 架构定位 ──
## 全屏建房和选择页。只编辑草稿，确认后交回大厅，返回不会写入网络状态。
signal submitted(data: Dictionary)
signal cancelled
const UI := preload("res://script/ui/front_style.gd")
const SHEET := preload("res://script/vx_walk_sheet.gd")
var kind := ""
var _content: VBoxContainer
var _name: LineEdit
var _capacity: SpinBox
var _maps: Array[Dictionary]
var _campaign := ""
var _chapters: VBoxContainer
var _error: Label

static func portrait(path: String) -> Texture2D:
	if path.is_empty() or not ResourceLoader.exists(path, "Resource"):
		return null
	var cd := load(path) as CharacterData
	if cd == null or not cd.walk_texture:
		return null
	var frame := AtlasTexture.new()
	frame.atlas = cd.walk_texture
	frame.region = SHEET.region_rect(cd.walk_texture, cd.walk_char_index, 0, 1)
	return frame

func _ready() -> void:
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	UI.panel(self, Vector2.ZERO, UI.INK)
	_content = VBoxContainer.new()
	add_child(_content)
	_content.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	_content.offset_left = 80
	_content.offset_right = -80
	_content.offset_top = 68
	_content.offset_bottom = -80
	_content.add_theme_constant_override("separation", 24)
	var top := HBoxContainer.new()
	_content.add_child(top)
	var caption := UI.label(top, {"room":"创建房间","campaign":"选择战役","character":"选择角色"}[kind], 48)
	caption.size_flags_horizontal = SIZE_EXPAND_FILL
	var back := UI.title_button(top, "返回", cancelled.emit, 24, false, HORIZONTAL_ALIGNMENT_CENTER)
	back.custom_minimum_size = Vector2(120, 50)
	_error = UI.label(_content, "", 24, UI.GOLD)

func room(title: String, limit: int) -> void:
	_error.text = "设定房间名称和人数上限，人数包含房主"
	_name = LineEdit.new()
	_name.max_length = 32
	_name.placeholder_text = "房间名称"
	_name.text = title
	_name.add_theme_font_size_override("font_size", 36)
	_content.add_child(_name)
	_capacity = SpinBox.new()
	_capacity.min_value = 2
	_capacity.max_value = Net.MAX_CLIENTS
	_capacity.value = limit
	_capacity.prefix = "人数上限"
	_capacity.get_line_edit().add_theme_font_size_override("font_size", 36)
	_content.add_child(_capacity)
	UI.title_button(_content, "下一步    选择战役", _confirm_room, 36, false)
	_name.grab_focus()

func _confirm_room() -> void:
	if _name.text.strip_edges().is_empty():
		_error.text = "请填写房间名称"
		return
	if _capacity.get_line_edit().has_focus():
		_capacity.apply()
	submitted.emit({"name":_name.text.strip_edges(), "limit":int(_capacity.value)})

func campaigns(entries: Array[Dictionary], names: Array[String], selected: String) -> void:
	_error.text = "选择左侧战役，再选择起始关卡"
	_maps = entries
	var columns := HBoxContainer.new()
	columns.size_flags_vertical = SIZE_EXPAND_FILL
	columns.add_theme_constant_override("separation", 24)
	_content.add_child(columns)
	var categories := _list(columns)
	categories.get_parent().size_flags_stretch_ratio = 0.52
	_chapters = _list(columns)
	for title in names:
		var b := UI.title_button(categories, title, _select_campaign.bind(title), 36)
		b.custom_minimum_size.y = 78
		if selected == title:
			b.grab_focus()
	_select_campaign(selected)

func _list(parent: Control) -> VBoxContainer:
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	scroll.size_flags_horizontal = SIZE_EXPAND_FILL
	parent.add_child(scroll)
	var list := VBoxContainer.new()
	list.size_flags_horizontal = SIZE_EXPAND_FILL
	scroll.add_child(list)
	return list

func _select_campaign(title: String) -> void:
	_campaign = title
	for child in _chapters.get_children():
		_chapters.remove_child(child)
		child.queue_free()
	UI.label(_chapters, title + "   /   起始关卡", 24, UI.GOLD)
	var choices: Array[String] = []
	for entry in _maps:
		if entry.category == title:
			choices.append(entry.scene)
	for path in choices:
		var caption := CampaignData.level_label_for_scene(path)
		var b := UI.title_button(_chapters, caption if caption != "" else path.get_file().get_basename(),
			submitted.emit.bind({"scene":path, "campaign":title}), 36)
		b.clip_text = true

func characters(paths: Array[String], current: String) -> void:
	_error.text = "选择一位幸存者加入队伍，允许多人选择相同角色"
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	_content.add_child(scroll)
	var grid := GridContainer.new()
	grid.columns = 4
	grid.size_flags_horizontal = SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 12)
	grid.add_theme_constant_override("v_separation", 12)
	scroll.add_child(grid)
	for path in paths:
		var cd := load(path) as CharacterData
		if cd == null:
			continue
		var b := UI.title_button(grid, "", submitted.emit.bind({"character":path}), 36, false,
			HORIZONTAL_ALIGNMENT_CENTER, 0.0)
		b.custom_minimum_size = Vector2(0, 186)
		b.size_flags_horizontal = SIZE_EXPAND_FILL
		var icon := TextureRect.new()
		b.add_child(icon)
		icon.texture = portrait(path)
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.mouse_filter = MOUSE_FILTER_IGNORE
		icon.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
		icon.offset_top = 8
		icon.offset_bottom = -64
		var name_tag := UI.label(b, cd.character_name + "   HP " + str(cd.max_hp))
		name_tag.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		name_tag.set_anchors_and_offsets_preset(PRESET_BOTTOM_WIDE)
		name_tag.offset_top = -56
		if current == path or grid.get_child_count() == 1:
			b.grab_focus()

func reject(message: String) -> void:
	_error.text = message
