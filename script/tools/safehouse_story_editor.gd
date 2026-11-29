extends PanelContainer

## 独立的安全屋编辑模式。保留原始「台词 key / A-B-C 批次 / 角色」结构，不迁移普通剧情。
const STORE := preload("res://script/tools/safehouse_story_store.gd")
const DATA := preload("res://script/safehouse_dialogue_data.gd")
const NAMES: Array[String] = ["大雄", "静香", "小夫", "胖虎", "出木杉", "咲夜", "健治", "安雄", "圣奈", "莎夏"]

var _dialogues: Dictionary = {}
var _bindings: Dictionary = {}
var _data_source: String = ""
var _bindings_source: String = ""
var _data_dirty: bool = false
var _bindings_dirty: bool = false
var _loading: bool = false
var _key: String = ""
var _stage: String = "a"
var _character: String = "nobita"
var _map_path: String = ""
var _keys: OptionButton
var _stages: OptionButton
var _characters: OptionButton
var _lines: TextEdit
var _npc_name: LineEdit
var _npc_lines: TextEdit
var _npc_presentation: TextEdit
var _presentation_error: String = ""
var _presentation_drafts: Dictionary = {}
var _presentation_errors: Dictionary = {}
var _status: Label
var _map_status: Label
var _maps: ItemList
var _map_filter: LineEdit
var _binding_options: OptionButton
var _confirm: ConfirmationDialog
var _tabs: TabContainer


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#252526")
	style.set_content_margin_all(12)
	add_theme_stylebox_override("panel", style)
	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 10)
	add_child(root)
	var bar := HBoxContainer.new()
	root.add_child(bar)
	bar.add_child(_label("安全屋台词 / 地图绑定"))
	bar.add_child(_button("保存当前页  Ctrl+S", save_current))
	bar.add_child(_button("重新加载当前页", _request_reload))
	var gap := Control.new()
	gap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.add_child(gap)
	bar.add_child(_button("返回普通剧情（保留未保存修改）", hide))
	_tabs = TabContainer.new()
	_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(_tabs)
	_build_dialogue_tab()
	_build_binding_tab()
	_status = _label("")
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root.add_child(_status)
	_confirm = ConfirmationDialog.new()
	_confirm.title = "放弃当前页未保存修改？"
	_confirm.dialog_text = "重新加载会丢弃当前页的编辑，其他页不受影响。"
	var reload_action: Callable = func(): _reload_current()
	_confirm.confirmed.connect(reload_action)
	add_child(_confirm)
	_reload_dialogues()
	_reload_bindings()


func _label(text: String) -> Label:
	var item := Label.new()
	item.text = text
	item.add_theme_font_size_override("font_size", 18)
	return item


func _button(text: String, action: Callable) -> Button:
	var item := Button.new()
	item.text = text
	item.add_theme_font_size_override("font_size", 18)
	item.pressed.connect(action)
	return item


func _build_dialogue_tab() -> void:
	var scroll := ScrollContainer.new()
	scroll.name = "安全屋台词"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_tabs.add_child(scroll)
	var tab := VBoxContainer.new()
	tab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tab.add_theme_constant_override("separation", 8)
	scroll.add_child(tab)
	var hint := _label("A / B / C 是连续翻页；同一批的多行同屏显示。角色头像继续使用 CharacterData。清空角色台词 = 该角色该批保持安静。")
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tab.add_child(hint)
	var selectors := HBoxContainer.new()
	tab.add_child(selectors)
	_keys = OptionButton.new()
	_keys.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	selectors.add_child(_keys)
	var choose_key: Callable = func(index: int):
		_key = str(_keys.get_item_metadata(index))
		_show_dialogue()
	_keys.item_selected.connect(choose_key)
	_stages = OptionButton.new()
	for stage: String in STORE.STAGES:
		_stages.add_item("批次 " + stage.to_upper())
	selectors.add_child(_stages)
	var choose_stage: Callable = func(index: int):
		_stage = STORE.STAGES[index]
		_show_dialogue()
	_stages.item_selected.connect(choose_stage)
	_characters = OptionButton.new()
	for index: int in STORE.CHARACTERS.size():
		_characters.add_item(NAMES[index] + " / " + STORE.CHARACTERS[index])
	selectors.add_child(_characters)
	var choose_character: Callable = func(index: int):
		_character = STORE.CHARACTERS[index]
		_show_dialogue()
	_characters.item_selected.connect(choose_character)
	tab.add_child(_label("当前角色台词（一行一句，不拆成独立页）"))
	_lines = TextEdit.new()
	_lines.custom_minimum_size.y = 120
	_lines.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_lines.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	tab.add_child(_lines)
	var edit_lines: Callable = func():
		if _loading or not _dialogues.has(_key):
			return
		var entry: Dictionary = _dialogues[_key]
		if not entry.has(_stage):
			entry[_stage] = {}
		entry[_stage][_character] = text_to_lines(_lines.text)
		_data_dirty = true
		_set_status("安全屋台词有未保存修改")
	_lines.text_changed.connect(edit_lines)
	var npc_row := HBoxContainer.new()
	tab.add_child(npc_row)
	npc_row.add_child(_label("固定 NPC 说话人"))
	_npc_name = LineEdit.new()
	_npc_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_npc_name.placeholder_text = "无 NPC 时留空；不影响角色分支"
	npc_row.add_child(_npc_name)
	var edit_name: Callable = func(text: String):
		if _loading or not _dialogues.has(_key):
			return
		_dialogues[_key]["npc_name"] = text
		_data_dirty = true
		_set_status("NPC 说话人有未保存修改")
	_npc_name.text_changed.connect(edit_name)
	tab.add_child(_label("本批 NPC 页（空行分隔多页；每批先播 NPC 页，再播角色页；留空 = 本批无 NPC 页）"))
	_npc_lines = TextEdit.new()
	_npc_lines.custom_minimum_size.y = 150
	_npc_lines.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_npc_lines.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	tab.add_child(_npc_lines)
	var edit_npc: Callable = func():
		if _loading or not _dialogues.has(_key):
			return
		var entry: Dictionary = _dialogues[_key]
		var pages: Array = text_to_pages(_npc_lines.text)
		if not pages.is_empty():
			if not entry.has("npc"):
				entry["npc"] = {}
			entry["npc"][_stage] = pages
		elif entry.has("npc"):
			entry["npc"].erase(_stage)
			if entry["npc"].is_empty():
				entry.erase("npc")
		_data_dirty = true
		_set_status("NPC 页有未保存修改")
	_npc_lines.text_changed.connect(edit_npc)
	var presentation_hint := _label("NPC 展示元数据 JSON（a/b/c 与台词页一一对应；头像 portrait/index，页前 before 按顺序支持 sound/wait；原作声像 0.5 = 居中）")
	presentation_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tab.add_child(presentation_hint)
	_npc_presentation = TextEdit.new()
	_npc_presentation.custom_minimum_size.y = 120
	_npc_presentation.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_npc_presentation.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	tab.add_child(_npc_presentation)
	var edit_presentation: Callable = func():
		if _loading or not _dialogues.has(_key):
			return
		_data_dirty = true
		var parser := JSON.new()
		var text: String = _npc_presentation.text.strip_edges()
		_presentation_drafts[_key] = text
		if not text.is_empty() and parser.parse(text) != OK:
			_presentation_error = "NPC 展示 JSON 格式无效：" + parser.get_error_message()
			_presentation_errors[_key] = _presentation_error
			_set_status(_presentation_error)
			return
		var value: Variant = {} if text.is_empty() else parser.data
		_presentation_error = STORE.validate_npc_presentation(value, _dialogues[_key].get("npc", {}))
		if not _presentation_error.is_empty():
			_presentation_errors[_key] = _presentation_error
			_set_status(_presentation_error)
			return
		_presentation_errors.erase(_key)
		_presentation_drafts.erase(_key)
		if value.is_empty():
			_dialogues[_key].erase("npc_presentation")
		else:
			_dialogues[_key]["npc_presentation"] = value
		_set_status("NPC 展示元数据有未保存修改")
	_npc_presentation.text_changed.connect(edit_presentation)


func _build_binding_tab() -> void:
	var tab := VBoxContainer.new()
	tab.name = "地图绑定"
	tab.add_theme_constant_override("separation", 8)
	_tabs.add_child(tab)
	var hint := _label("显式绑定优先于自动关键词。禁用可屏蔽原有自动台词；恢复自动会删除覆盖。只保存映射表，不重写地图。\n多个地图绑定同一 key 会共用该 key 的已读状态，旧存档已读机制保持不变。")
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tab.add_child(hint)
	_map_filter = LineEdit.new()
	_map_filter.placeholder_text = "搜索地图路径（包含自动识别的安全屋和没有台词的地图）"
	tab.add_child(_map_filter)
	var filter_maps: Callable = func(_text: String): _rebuild_maps()
	_map_filter.text_changed.connect(filter_maps)
	_maps = ItemList.new()
	_maps.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tab.add_child(_maps)
	var select_map: Callable = func(index: int):
		_map_path = str(_maps.get_item_metadata(index))
		_show_binding()
	_maps.item_selected.connect(select_map)
	_map_status = _label("")
	_map_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tab.add_child(_map_status)
	_binding_options = OptionButton.new()
	tab.add_child(_binding_options)
	var choose_binding: Callable = func(index: int):
		if _loading or _map_path.is_empty():
			return
		var value: Variant = _binding_options.get_item_metadata(index)
		if value == null:
			_bindings.erase(_map_path)
		else:
			_bindings[_map_path] = value
		_bindings_dirty = true
		_set_status("地图绑定有未保存修改")
		_rebuild_maps()
	_binding_options.item_selected.connect(choose_binding)


static func text_to_lines(text: String) -> Array:
	var lines: Array = []
	if text.strip_edges().is_empty():
		return lines
	for line: String in text.replace("\r\n", "\n").split("\n"):
		lines.append(line)
	return lines


static func text_to_pages(text: String) -> Array:
	var pages: Array = []
	var page: Array = []
	for line: String in text.replace("\r\n", "\n").split("\n"):
		if line.strip_edges().is_empty():
			if not page.is_empty():
				pages.append(page)
				page = []
		else:
			page.append(line)
	if not page.is_empty():
		pages.append(page)
	return pages


func _reload_dialogues() -> void:
	_presentation_drafts.clear()
	_presentation_errors.clear()
	_data_source = STORE.read_text(STORE.DATA_PATH)
	_dialogues = STORE.read_constant(STORE.DATA_PATH, "DIALOGUES")
	_data_dirty = false
	_keys.clear()
	var keys: Array = _dialogues.keys()
	keys.sort()
	var selected: int = 0
	for key: String in keys:
		var index: int = _keys.item_count
		_keys.add_item(key)
		_keys.set_item_metadata(index, key)
		if key == _key:
			selected = index
	if not keys.is_empty():
		_keys.select(selected)
		_key = str(_keys.get_item_metadata(selected))
	_show_dialogue()
	_set_status("安全屋台词已加载；不会重置玩家已读记录")


func _reload_bindings() -> void:
	_bindings_source = STORE.read_text(STORE.BINDINGS_PATH)
	_bindings = STORE.read_constant(STORE.BINDINGS_PATH, "MAP_BINDINGS")
	_bindings_dirty = false
	_rebuild_maps()
	_set_status("地图绑定已加载")


func _show_dialogue() -> void:
	_loading = true
	var entry: Dictionary = _dialogues.get(_key, {})
	var by_character: Dictionary = entry.get(_stage, {})
	_lines.text = "\n".join(by_character.get(_character, []))
	_npc_name.text = str(entry.get("npc_name", ""))
	var parts: Array[String] = []
	var npc: Dictionary = entry.get("npc", {})
	for page: Array in npc.get(_stage, []):
		parts.append("\n".join(page))
	_npc_lines.text = "\n\n".join(parts)
	_npc_presentation.text = str(_presentation_drafts.get(_key, JSON.stringify(entry.get("npc_presentation", {}), "\t", false)))
	_presentation_error = str(_presentation_errors.get(_key, ""))
	_loading = false


func _scan_scenes(directory: String, out: Array[String]) -> void:
	var access := DirAccess.open(directory)
	if access == null:
		return
	for filename: String in access.get_files():
		if filename.ends_with(".tscn"):
			out.append(directory.path_join(filename))
	for subdirectory: String in access.get_directories():
		if not subdirectory.begins_with("."):
			_scan_scenes(directory.path_join(subdirectory), out)


func _rebuild_maps() -> void:
	if _maps == null:
		return
	var paths: Array[String] = []
	_scan_scenes("res://scene/maps", paths)
	_scan_scenes("res://scene/maps_auto", paths)
	for path: String in _bindings:
		if not paths.has(path):
			paths.append(path)
	paths.sort()
	_maps.clear()
	var query: String = _map_filter.text.strip_edges().to_lower()
	for path: String in paths:
		if not query.is_empty() and not path.to_lower().contains(query):
			continue
		var key: String = DATA.resolve_scene_key(path, _bindings)
		var mode: String = "覆盖" if _bindings.has(path) else "自动"
		var index: int = _maps.add_item("%s  →  %s [%s]" % [path.get_file(), key if not key.is_empty() else "无台词", mode])
		_maps.set_item_metadata(index, path)
		_maps.set_item_tooltip(index, path)
		if path == _map_path:
			_maps.select(index)
	if _map_path.is_empty() and _maps.item_count > 0:
		_maps.select(0)
		_map_path = str(_maps.get_item_metadata(0))
	_show_binding()


func _show_binding() -> void:
	if _binding_options == null:
		return
	_loading = true
	_binding_options.clear()
	_binding_options.add_item("恢复自动识别（删除显式覆盖）")
	_binding_options.set_item_metadata(0, null)
	_binding_options.add_item("禁用此地图的初始台词（覆盖自动规则）")
	_binding_options.set_item_metadata(1, "")
	var keys: Array = _dialogues.keys()
	keys.sort()
	for key: String in keys:
		var index: int = _binding_options.item_count
		_binding_options.add_item("显式绑定：" + key)
		_binding_options.set_item_metadata(index, key)
		if _bindings.has(_map_path) and _bindings[_map_path] == key:
			_binding_options.select(index)
	if not _bindings.has(_map_path):
		_binding_options.select(0)
	elif _bindings[_map_path] == "":
		_binding_options.select(1)
	_binding_options.disabled = _map_path.is_empty()
	var automatic: String = DATA.automatic_key_for_scene(_map_path)
	var resolved: String = DATA.resolve_scene_key(_map_path, _bindings)
	_map_status.text = "%s\n自动识别：%s；当前实际：%s" % [_map_path, automatic if not automatic.is_empty() else "无", resolved if not resolved.is_empty() else "无台词"]
	_loading = false


func save_current() -> void:
	var is_dialogue: bool = _tabs.current_tab == 0
	if is_dialogue and not _presentation_errors.is_empty():
		_set_status("保存失败：请修正 NPC 展示元数据，草稿仍保留：" + str(_presentation_errors))
		return
	var path: String = STORE.DATA_PATH if is_dialogue else STORE.BINDINGS_PATH
	var source: String = _data_source if is_dialogue else _bindings_source
	var value: Dictionary = _dialogues if is_dialogue else _bindings
	## 绑定只能引用已落盘的台词 key，避免保存顺序产生悬空引用。
	var persisted: Dictionary = STORE.read_constant(STORE.DATA_PATH, "DIALOGUES")
	var error: String = STORE.save_table(path, source, value, persisted)
	if not error.is_empty():
		_set_status("保存失败：" + error)
		return
	if is_dialogue:
		_data_source = STORE.read_text(path)
		_data_dirty = false
	else:
		_bindings_source = STORE.read_text(path)
		_bindings_dirty = false
	_set_status("已保存 " + path.get_file() + "；新启动地图使用新数据，玩家已读状态不变")


func _request_reload() -> void:
	if (_tabs.current_tab == 0 and _data_dirty) or (_tabs.current_tab == 1 and _bindings_dirty):
		_confirm.popup_centered()
	else:
		_reload_current()


func _reload_current() -> void:
	if _tabs.current_tab == 0:
		_reload_dialogues()
		_rebuild_maps()
	else:
		_reload_bindings()


func _set_status(text: String) -> void:
	if _status != null:
		_status.text = text
