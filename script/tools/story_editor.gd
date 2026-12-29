extends Control

## ── 架构定位 ──
## 系统：剧情可视化编辑器 ｜ 层：工具（**独立运行场景**，可在编辑器外启动）
## 联机：不涉及
## 职责：读取 / 编辑 `script/story/story_script_data.gd` 的 SCRIPTS 台词表。
##       采用 RM2K 事件编辑器式「步骤列表」模型：按顺序执行，支持
##       对话页 / 播放音效 / 角色条件分支 / 兜底分支，可任意嵌套与排序。
## 依赖：BROWSER（贴图与音频选择）、CATALOG（角色名候选）；无 autoload。
##
## 【为什么是独立场景而不是 @tool】
## 同 item_editor：Godot 2D 编辑器视图不会把鼠标事件交给场景里的 Control。
## 用法：`打开剧情编辑器.cmd`，或在 Godot 里 F6 运行 scene/story_editor.tscn。
##
## 【存盘格式】
## 数据块必须是合法 GDScript 字典字面量（JSON 风格）。保存用 `JSON.stringify` 生成。
## 贴图/音频在表里存**路径字符串**，运行侧再 load。
##
## 【步骤类型】（story_script_data.compile 负责解释）
##   page      对话页：speaker / lines / portrait
##   sound     播放音效：path / volume_db / pitch（在**下一张对话页显示前**播放）
##   character 角色条件：character 匹配当前角色时才展开 entries
##   fallback  兜底分支：没有任何 character 命中时才展开 entries
## 旧格式（common/by_character/fallback/closing）在读取时自动转换成等价步骤列表。

const STORY_PATH := "res://script/story/story_script_data.gd"
const BEGIN_MARK := "# ==== STORY_DATA_BEGIN ===="
const END_MARK := "# ==== STORY_DATA_END ===="
const BROWSER := preload("res://script/tools/asset_browser.gd")
const CATALOG := preload("res://script/character_catalog.gd")
const EDITOR_UI := preload("res://script/tools/editor_ui.gd")

const C_BG := Color("#1e1e1e")
const C_PANEL := Color("#252526")
const C_PANEL2 := Color("#2d2d30")
const C_BORDER := Color("#3f3f46")
const C_TEXT := Color("#d4d4d4")
const C_MUTED := Color("#9a9a9a")
const C_ACCENT := Color("#4a9eff")
const C_OK := Color("#6fbf73")
const C_WARN := Color("#e0b050")
const C_ERR := Color("#e06c6c")

var _scripts: Dictionary = {}
var _current_key: String = ""
var _dirty: bool = false
var _font: Font
var _list: ItemList
var _search: LineEdit
var _form: VBoxContainer
var _status: Label
var _path_label: Label
var _browser: Control = null
var _confirm: ConfirmationDialog
var _pending_confirm: Callable = Callable()
var _safehouse_editor: Control = null


func _ready() -> void:
	_font = EDITOR_UI.system_font()
	theme = EDITOR_UI.make_theme(15)
	EDITOR_UI.fit(self)
	get_viewport().size_changed.connect(_on_viewport_size_changed)
	_build_ui()
	_reload()


func _on_viewport_size_changed() -> void:
	EDITOR_UI.fit(self)


# ═══════════════════════════════════════
# UI
# ═══════════════════════════════════════
func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.color = C_BG
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side: String in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 10)
	add_child(margin)

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 8)
	margin.add_child(root)

	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 6)
	root.add_child(bar)
	bar.add_child(_label("剧情编辑器", 18, C_TEXT))
	bar.add_child(_gap(10))
	bar.add_child(_button("重新加载", _reload))
	bar.add_child(_button("保存  Ctrl+S", _save))
	bar.add_child(_button("新建剧情", _new_story))
	bar.add_child(_button("删除剧情", _delete_story))
	bar.add_child(_button("安全屋台词 / 地图绑定", _open_safehouse_editor))
	_status = _label("", 12, C_MUTED)
	_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	bar.add_child(_status)

	var split := HSplitContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(split)

	var left := VBoxContainer.new()
	left.custom_minimum_size = Vector2(310, 0)
	left.add_theme_constant_override("separation", 6)
	split.add_child(left)
	_search = LineEdit.new()
	_search.placeholder_text = "搜索 key / NPC 名"
	_search.add_theme_font_override("font", _font)
	_search.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
	_search.text_changed.connect(func(_t: String): _rebuild_list())
	left.add_child(_search)
	_list = ItemList.new()
	_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_list.add_theme_font_override("font", _font)
	_list.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
	_list.item_selected.connect(_on_list_selected)
	left.add_child(_list)

	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 4)
	split.add_child(right)
	_path_label = _label("", 11, C_MUTED)
	right.add_child(_path_label)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right.add_child(scroll)
	_form = VBoxContainer.new()
	_form.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_form.custom_minimum_size = Vector2(760, 0)
	_form.add_theme_constant_override("separation", 10)
	scroll.add_child(_form)

	_confirm = ConfirmationDialog.new()
	_confirm.title = "确认"
	_confirm.ok_button_text = "确定"
	_confirm.cancel_button_text = "取消"
	add_child(_confirm)
	_confirm.confirmed.connect(func():
		var action: Callable = _pending_confirm
		_pending_confirm = Callable()
		if action.is_valid():
			action.call())


func _label(text: String, size: int, color: Color) -> Label:
	var out := Label.new()
	out.text = text
	out.add_theme_font_override("font", _font)
	out.add_theme_font_size_override("font_size", EDITOR_UI.fs(size))
	out.add_theme_color_override("font_color", color)
	return out


func _gap(width: int) -> Control:
	var out := Control.new()
	out.custom_minimum_size = Vector2(width, 0)
	return out


func _button(text: String, action: Callable) -> Button:
	var out := Button.new()
	out.text = text
	out.focus_mode = Control.FOCUS_NONE
	out.add_theme_font_override("font", _font)
	out.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
	out.custom_minimum_size = Vector2(0, 30)
	out.add_theme_stylebox_override("normal", _panel_sb(C_PANEL2, C_BORDER, 3))
	out.add_theme_stylebox_override("hover", _panel_sb(Color("#343438"), C_BORDER, 3))
	out.add_theme_stylebox_override("pressed", _panel_sb(Color("#202022"), C_BORDER, 3))
	out.pressed.connect(action)
	return out


func _small_button(text: String, action: Callable) -> Button:
	var out := _button(text, action)
	out.custom_minimum_size = Vector2(0, 34)
	out.add_theme_font_size_override("font_size", EDITOR_UI.fs(11))
	return out


func _panel_sb(fill: Color, border: Color, radius: int) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = fill
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(radius)
	sb.content_margin_left = 8
	sb.content_margin_right = 8
	sb.content_margin_top = 6
	sb.content_margin_bottom = 6
	return sb


func _section(title: String) -> VBoxContainer:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 4))
	_form.add_child(panel)
	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", 6)
	panel.add_child(outer)
	var head := Label.new()
	head.text = title
	head.add_theme_font_override("font", _font)
	head.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
	head.add_theme_color_override("font_color", C_ACCENT)
	outer.add_child(head)
	var body := VBoxContainer.new()
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 6)
	outer.add_child(body)
	return body


func _card(parent: Control) -> VBoxContainer:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL2, C_BORDER, 3))
	parent.add_child(panel)
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 4)
	panel.add_child(vb)
	return vb


# ═══════════════════════════════════════
# 数据读取 / 保存
# ═══════════════════════════════════════
func _reload() -> void:
	## CACHE_MODE_REPLACE：外部手改过 .gd 后点「重新加载」要拿到磁盘新版本，不能用旧缓存。
	var script: Script = ResourceLoader.load(STORY_PATH, "", ResourceLoader.CACHE_MODE_REPLACE) as Script
	if script == null:
		_set_status("加载失败：%s" % STORY_PATH, C_ERR)
		return
	var consts: Dictionary = script.get_script_constant_map()
	var data: Variant = consts.get("SCRIPTS", {})
	if not (data is Dictionary):
		_set_status("SCRIPTS 不是字典", C_ERR)
		return
	_scripts = (data as Dictionary).duplicate(true)
	var converted: bool = false
	for key: Variant in _scripts.keys():
		var entry: Variant = _scripts[key]
		if entry is Dictionary and not ((entry as Dictionary).get("entries") is Array):
			(entry as Dictionary)["entries"] = _legacy_to_entries(entry as Dictionary)
			for old_key: String in ["common", "by_character", "fallback", "closing"]:
				(entry as Dictionary).erase(old_key)
			converted = true
	_dirty = false
	_rebuild_list()
	if converted:
		_set_status("已加载 %d 条；旧格式已转成步骤列表（保存后写回）" % _scripts.size(), C_WARN)
	else:
		_set_status("已加载 %d 条剧情" % _scripts.size(), C_OK)


func _read_text(path: String) -> String:
	var f: FileAccess = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var text: String = f.get_as_text()
	f.close()
	return text


func _write_text(path: String, text: String) -> bool:
	var f: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(text)
	f.close()
	return true


func _save() -> void:
	if _scripts.is_empty():
		return
	var text: String = _read_text(STORY_PATH)
	if text.is_empty():
		_set_status("读取失败：%s" % STORY_PATH, C_ERR)
		return
	var begin: int = text.find(BEGIN_MARK)
	var end: int = text.find(END_MARK)
	if begin < 0 or end < 0 or end <= begin:
		_set_status("找不到 STORY_DATA_BEGIN/END 标记，拒绝写入", C_ERR)
		return
	var head: String = text.substr(0, begin + BEGIN_MARK.length())
	var tail: String = text.substr(end)
	var json: String = JSON.stringify(_scripts, "\t", false)
	var out: String = head + "\nconst SCRIPTS: Dictionary = " + json + "\n" + tail
	## 先备份原文件，再用 CACHE_MODE_REPLACE 重新加载校验；失败自动回滚。
	_write_text(STORY_PATH + ".bak", text)
	if not _write_text(STORY_PATH, out):
		_set_status("写入失败：%s" % STORY_PATH, C_ERR)
		return
	var check: Script = ResourceLoader.load(STORY_PATH, "", ResourceLoader.CACHE_MODE_REPLACE) as Script
	var ok: bool = check != null
	if ok:
		var consts: Dictionary = check.get_script_constant_map()
		ok = consts.has("SCRIPTS") and consts["SCRIPTS"] is Dictionary
	if not ok:
		_write_text(STORY_PATH, text)
		_set_status("保存失败：生成的 GDScript 无法解析，已回滚（备份 .bak）", C_ERR)
		return
	_dirty = false
	_set_status("已保存：%s（.bak 备份）" % STORY_PATH.get_file(), C_OK)
	_rebuild_list()


func _mark_dirty() -> void:
	_dirty = true
	_set_status("● 未保存的修改", C_WARN)


func _set_status(text: String, color: Color) -> void:
	if _status == null:
		return
	_status.text = text
	_status.add_theme_color_override("font_color", color)


# ═══════════════════════════════════════
# 列表
# ═══════════════════════════════════════
func _rebuild_list() -> void:
	var keep: String = _current_key
	var query: String = _search.text.strip_edges().to_lower() if _search != null else ""
	_list.clear()
	var keys: Array = _scripts.keys()
	keys.sort()
	for key_v: Variant in keys:
		var key: String = str(key_v)
		var data: Variant = _scripts[key]
		var npc: String = ""
		if data is Dictionary:
			npc = str((data as Dictionary).get("npc_name", ""))
		if not query.is_empty() and not key.to_lower().contains(query) and not npc.to_lower().contains(query):
			continue
		var idx: int = _list.add_item("%s    ·    %s" % [key, npc])
		_list.set_item_metadata(idx, key)
		_list.set_item_tooltip(idx, "%s\nnpc_name: %s" % [key, npc])
	if _list.item_count == 0:
		_current_key = ""
		_rebuild_form()
		return
	var select: int = 0
	for i: int in _list.item_count:
		if str(_list.get_item_metadata(i)) == keep:
			select = i
			break
	_list.select(select)
	_current_key = str(_list.get_item_metadata(select))
	_rebuild_form()


func _on_list_selected(index: int) -> void:
	var key: String = str(_list.get_item_metadata(index))
	if key == _current_key:
		return
	_current_key = key
	_rebuild_form()


# ═══════════════════════════════════════
# 表单
# ═══════════════════════════════════════
func _rebuild_form() -> void:
	for child: Node in _form.get_children():
		_form.remove_child(child)
		child.queue_free()
	if not _scripts.has(_current_key):
		_path_label.text = "（未选择）"
		return
	_path_label.text = "%s  ·  %s" % [STORY_PATH, _current_key]
	var data: Dictionary = _scripts[_current_key]
	if not (data.get("entries") is Array):
		data["entries"] = _legacy_to_entries(data)
		for old_key: String in ["common", "by_character", "fallback", "closing"]:
			data.erase(old_key)

	var basic := _section("基本")
	_add_text_field(basic, "key", _current_key, "唯一 id（改后请确认引用它的 StorySequence）",
		func(v: String): _rename_key(v))
	_add_text_field(basic, "npc_name", str(data.get("npc_name", "")), "固定 NPC 名（仅调试日志）",
		func(v: String):
			data["npc_name"] = v
			_mark_dirty())

	var entries: Array = data["entries"]
	var body := _section("剧情步骤（按顺序执行） · %d 步" % entries.size())
	if entries.is_empty():
		body.add_child(_label("（空：至少加一个「对话页」）", 11, C_MUTED))
	_build_steps(body, entries, 0)
	body.add_child(_add_step_bar(entries, _rebuild_form))
	## 角色名候选（只是参考，实际键允许任意日文名）。
	var holders: Array[String] = []
	for path: String in CATALOG.get_available_character_paths():
		if not ResourceLoader.exists(path):
			continue
		var res: Resource = load(path)
		if res is CharacterData:
			var cname: String = (res as CharacterData).character_name
			if not cname.is_empty():
				holders.append(cname)
	if not holders.is_empty():
		var hint := _label("可用角色名（日文原名）：" + "、".join(holders), 10, Color("#7f8f7f"))
		hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		body.add_child(hint)


func _add_text_field(parent: VBoxContainer, label_text: String, value: String,
		hint: String, on_commit: Callable) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	parent.add_child(row)
	var name_label := _label(label_text, 12, C_MUTED)
	name_label.custom_minimum_size = Vector2(150, 0)
	row.add_child(name_label)
	var le := LineEdit.new()
	le.text = value
	le.placeholder_text = hint
	le.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	le.add_theme_font_override("font", _font)
	le.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
	row.add_child(le)
	var last: String = value
	var commit := func():
		var now: String = le.text.strip_edges()
		if now == last:
			return
		last = now
		on_commit.call(now)
	le.text_submitted.connect(func(_t: String): commit.call())
	le.focus_exited.connect(func(): commit.call())


# ═══════════════════════════════════════
# 旧格式 → 步骤列表
# ═══════════════════════════════════════
func _legacy_to_entries(data: Dictionary) -> Array:
	if data.get("entries") is Array:
		return (data["entries"] as Array).duplicate(true)
	var out: Array = []
	var common: Variant = data.get("common", [])
	if common is Array:
		for page: Variant in (common as Array):
			out.append(_page_step(page))
	var by: Variant = data.get("by_character", {})
	if by is Dictionary:
		var names: Array = (by as Dictionary).keys()
		names.sort()
		for name: Variant in names:
			var sub: Array = []
			var pages: Variant = (by as Dictionary)[name]
			if pages is Array:
				for page: Variant in (pages as Array):
					sub.append(_page_step(page))
			out.append({"type": "character", "character": str(name), "entries": sub})
	var fallback: Variant = data.get("fallback", [])
	if fallback is Array and not (fallback as Array).is_empty():
		var sub: Array = []
		for page: Variant in (fallback as Array):
			sub.append(_page_step(page))
		out.append({"type": "fallback", "entries": sub})
	var closing: Variant = data.get("closing", [])
	if closing is Array:
		for page: Variant in (closing as Array):
			out.append(_page_step(page))
	return out


func _page_step(page: Variant) -> Dictionary:
	if not (page is Dictionary):
		return {"type": "page", "speaker": "", "lines": [""], "portrait": null}
	var d: Dictionary = page
	var lines: Array = []
	var raw: Variant = d.get("lines", [])
	if raw is Array:
		for line: Variant in (raw as Array):
			lines.append(str(line))
	else:
		lines.append(str(raw))
	if lines.is_empty():
		lines.append("")
	var result: Dictionary = {"type": "page", "speaker": str(d.get("speaker", "")),
		"lines": lines, "portrait": d.get("portrait")}
	for field: String in ["portrait_index", "portrait_grid_cols", "portrait_grid_rows"]:
		if d.has(field):
			result[field] = d[field]
	return result


# ═══════════════════════════════════════
# 步骤列表
# ═══════════════════════════════════════
func _build_steps(parent: VBoxContainer, entries: Array, depth: int) -> void:
	for i: int in entries.size():
		if not (entries[i] is Dictionary):
			continue
		_build_step_card(parent, entries, i, entries[i] as Dictionary, depth)


func _build_step_card(parent: VBoxContainer, entries: Array, index: int,
		entry: Dictionary, depth: int) -> void:
	## 缩进：嵌套的角色/兜底分支用左边距表现层级。
	var indent := MarginContainer.new()
	indent.add_theme_constant_override("margin_left", mini(depth, 6) * 16)
	parent.add_child(indent)
	var card := _card(indent)

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 6)
	card.add_child(head)
	var type: String = str(entry.get("type", "page"))
	head.add_child(_label("%d. %s" % [index + 1, _step_type_label(type)], 12, _step_type_color(type)))
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(spacer)
	_step_action_buttons(head, entries, index, _rebuild_form)

	match type:
		"page":
			_build_page_step(card, entry)
		"sound":
			_build_sound_step(card, entry)
		"character":
			_build_container_step(card, entry, depth, "角色名（日文原名，与 CharacterData.character_name 一致）")
		"fallback":
			_build_container_step(card, entry, depth, "兜底分支：没有任何角色条件命中时才执行")
		"random":
			_add_text_field(card, "触发概率(0~1)", str(entry.get("chance", 0.333333333333333)), "例如0.333333表示三分之一", func(v: String):
				if v.is_valid_float():
					entry["chance"] = clampf(float(v), 0.0, 1.0)
					_mark_dirty())
			_build_container_step(card, entry, depth, "概率分支：每次播放时抽取，不改变角色分支")
		_:
			_build_presentation_step(card, entry, type)


func _step_type_label(type: String) -> String:
	match type:
		"page": return "对话页"
		"sound": return "播放音效"
		"character": return "角色条件"
		"fallback": return "兜底分支"
		"random": return "概率分支"
		"wait": return "等待"
		"music_stop": return "停止背景音乐"
		"screen_tint": return "画面色调"
		"direction": return "节点朝向"
		"visibility": return "节点显隐"
		"tile_replace": return "清除指定图集块"
		"animation": return "动画特效"
		_: return type


func _step_type_color(type: String) -> Color:
	match type:
		"page": return C_TEXT
		"sound": return Color("#d0a0e0")
		"character": return Color("#7fc0e0")
		"fallback": return Color("#e0b070")
		_: return C_MUTED


func _step_action_buttons(head: HBoxContainer, entries: Array, index: int, on_change: Callable) -> void:
	var up := _small_button("↑", func():
		if index <= 0:
			return
		var tmp: Variant = entries[index - 1]
		entries[index - 1] = entries[index]
		entries[index] = tmp
		_mark_dirty()
		on_change.call())
	head.add_child(up)
	var down := _small_button("↓", func():
		if index >= entries.size() - 1:
			return
		var tmp: Variant = entries[index + 1]
		entries[index + 1] = entries[index]
		entries[index] = tmp
		_mark_dirty()
		on_change.call())
	head.add_child(down)
	var del := _small_button("删除", func():
		entries.remove_at(index)
		_mark_dirty()
		on_change.call())
	head.add_child(del)


func _build_page_step(card: VBoxContainer, entry: Dictionary) -> void:
	var sp_row := HBoxContainer.new()
	sp_row.add_theme_constant_override("separation", 8)
	card.add_child(sp_row)
	sp_row.add_child(_label("说话人", 11, C_MUTED))
	var speaker := LineEdit.new()
	speaker.text = str(entry.get("speaker", ""))
	speaker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	speaker.add_theme_font_override("font", _font)
	speaker.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
	sp_row.add_child(speaker)
	var speaker_last: String = speaker.text
	speaker.text_changed.connect(func(t: String):
		if t == speaker_last:
			return
		speaker_last = t
		entry["speaker"] = t
		_mark_dirty())

	card.add_child(_label("台词（一行一句）", 11, C_MUTED))
	var lines_edit := TextEdit.new()
	lines_edit.custom_minimum_size = Vector2(0, 62)
	lines_edit.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	lines_edit.add_theme_font_override("font", _font)
	lines_edit.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
	var lines: Variant = entry.get("lines", [])
	if lines is Array:
		var parts: Array[String] = []
		for line: Variant in (lines as Array):
			parts.append(str(line))
		lines_edit.text = "\n".join(parts)
	card.add_child(lines_edit)
	lines_edit.text_changed.connect(func():
		var out: Array = []
		for line: String in lines_edit.text.split("\n"):
			if not line.strip_edges().is_empty():
				out.append(line.strip_edges())
		entry["lines"] = out
		_mark_dirty())

	var portrait_row := HBoxContainer.new()
	portrait_row.add_theme_constant_override("separation", 8)
	card.add_child(portrait_row)
	var portrait_label := _label("头像 portrait", 11, C_MUTED)
	portrait_label.custom_minimum_size = Vector2(96, 0)
	portrait_row.add_child(portrait_label)
	var portrait_edit := LineEdit.new()
	var portrait_value: Variant = entry.get("portrait")
	portrait_edit.text = str(portrait_value) if portrait_value is String else ""
	portrait_edit.placeholder_text = "留空 = 无头像；可点 … 选贴图"
	portrait_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	portrait_edit.add_theme_font_override("font", _font)
	portrait_edit.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
	portrait_row.add_child(portrait_edit)
	var apply_portrait := func():
		var t: String = portrait_edit.text.strip_edges()
		entry["portrait"] = t if not t.is_empty() else null
		_mark_dirty()
	portrait_edit.text_submitted.connect(func(_t: String): apply_portrait.call())
	portrait_edit.focus_exited.connect(func(): apply_portrait.call())
	var pick := _button("…", func(): _pick_asset(BROWSER.Mode.TEXTURE, portrait_edit, apply_portrait))
	pick.custom_minimum_size = Vector2(34, 26)
	portrait_row.add_child(pick)
	var grid_row := HBoxContainer.new()
	grid_row.add_theme_constant_override("separation", 8)
	card.add_child(grid_row)
	grid_row.add_child(_label("头像格号（-1 = 整图；0 起按行编号）", 12, C_MUTED))
	var index_edit := SpinBox.new()
	index_edit.min_value = -1
	index_edit.max_value = 255
	index_edit.set_value_no_signal(int(entry.get("portrait_index", -1)))
	index_edit.custom_minimum_size = Vector2(100, 0)
	index_edit.value_changed.connect(func(v: float):
		if v < 0:
			entry.erase("portrait_index")
		else:
			entry["portrait_index"] = int(v)
		_mark_dirty())
	grid_row.add_child(index_edit)
	for field: String in ["portrait_grid_cols", "portrait_grid_rows"]:
		grid_row.add_child(_label("列数" if field.ends_with("cols") else "行数", 12, C_MUTED))
		var count_edit := SpinBox.new()
		count_edit.min_value = 1
		count_edit.max_value = 32
		count_edit.set_value_no_signal(int(entry.get(field, 4)))
		count_edit.custom_minimum_size = Vector2(80, 0)
		var field_name: String = field
		count_edit.value_changed.connect(func(v: float):
			entry[field_name] = int(v)
			_mark_dirty())
		grid_row.add_child(count_edit)


func _build_sound_step(card: VBoxContainer, entry: Dictionary) -> void:
	card.add_child(_label("在下一张对话页显示前播放（放在最前 = 开场音效；放在最后 = 收尾音效）", 10, C_MUTED))
	var path_row := HBoxContainer.new()
	path_row.add_theme_constant_override("separation", 8)
	card.add_child(path_row)
	path_row.add_child(_label("音频 path", 11, C_MUTED))
	var path_edit := LineEdit.new()
	path_edit.text = str(entry.get("path", ""))
	path_edit.placeholder_text = "res://sound/xxx.ogg"
	path_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	path_edit.add_theme_font_override("font", _font)
	path_edit.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
	path_row.add_child(path_edit)
	var apply_path := func():
		entry["path"] = path_edit.text.strip_edges()
		_mark_dirty()
	path_edit.text_submitted.connect(func(_t: String): apply_path.call())
	path_edit.focus_exited.connect(func(): apply_path.call())
	var pick := _button("…", func():
		_pick_asset(BROWSER.Mode.AUDIO, path_edit, apply_path))
	pick.custom_minimum_size = Vector2(34, 26)
	path_row.add_child(pick)

	var params := HBoxContainer.new()
	params.add_theme_constant_override("separation", 8)
	card.add_child(params)
	params.add_child(_label("音量 dB", 11, C_MUTED))
	var volume := SpinBox.new()
	volume.min_value = -80.0
	volume.max_value = 24.0
	volume.step = 1.0
	volume.allow_greater = true
	volume.allow_lesser = true
	volume.set_value_no_signal(float(entry.get("volume_db", 0.0)))
	volume.custom_minimum_size = Vector2(100, 0)
	volume.add_theme_font_override("font", _font)
	volume.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
	volume.value_changed.connect(func(v: float):
		entry["volume_db"] = v
		_mark_dirty())
	params.add_child(volume)
	params.add_child(_label("音高", 11, C_MUTED))
	var pitch := SpinBox.new()
	pitch.min_value = 0.1
	pitch.max_value = 4.0
	pitch.step = 0.05
	pitch.allow_greater = true
	pitch.allow_lesser = true
	pitch.set_value_no_signal(float(entry.get("pitch", 1.0)))
	pitch.custom_minimum_size = Vector2(100, 0)
	pitch.add_theme_font_override("font", _font)
	pitch.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
	pitch.value_changed.connect(func(v: float):
		entry["pitch"] = v
		_mark_dirty())
	params.add_child(pitch)


## 演出步骤按字段类型生成可视化控件；不执行任意属性/脚本。
func _build_presentation_step(card: VBoxContainer, entry: Dictionary, type: String) -> void:
	var schema: Dictionary = {
		"wait": {"seconds": 1.0},
		"music_stop": {},
		"screen_tint": {"color": [1.0, 1.0, 1.0, 0.2], "seconds": 1.0, "wait": true},
		"direction": {"target": "self", "direction": 0},
		"visibility": {"target": "self", "visible": true},
		"tile_replace": {"target": "UpperLayer", "source_id": 0, "atlas_cells": [[0, 0]]},
		"animation": {"target": "self", "path": "", "seconds": 0.0},
	}
	var defaults: Dictionary = schema.get(type, {})
	for key: String in defaults:
		var sample: Variant = defaults[key]
		var value: Variant = entry.get(key, sample)
		if sample is bool:
			var toggle := CheckBox.new()
			toggle.text = key
			toggle.set_pressed_no_signal(bool(value))
			var bool_key: String = key
			toggle.toggled.connect(func(v: bool):
				entry[bool_key] = v
				_mark_dirty())
			card.add_child(toggle)
		elif sample is float or sample is int:
			var row := HBoxContainer.new()
			row.add_child(_label(key, 12, C_MUTED))
			var spin := SpinBox.new()
			spin.max_value = 300
			spin.min_value = 0
			spin.step = 1.0 if sample is int else 0.05
			spin.set_value_no_signal(float(value))
			var number_key: String = key
			var integer: bool = sample is int
			spin.value_changed.connect(func(v: float):
				entry[number_key] = int(v) if integer else v
				_mark_dirty())
			row.add_child(spin)
			card.add_child(row)
		elif sample is Array:
			var json_key: String = key
			_add_text_field(card, key, JSON.stringify(value), "JSON数组；color为RGBA，atlas_cells为[[列,行],...]", func(text: String):
				var parsed: Variant = JSON.parse_string(text)
				if parsed is Array:
					entry[json_key] = parsed
					_mark_dirty()
				else:
					_set_status("数组格式错误，未写入：" + json_key, C_ERR))
		else:
			var text_key: String = key
			_add_text_field(card, key, str(value), "self=演出主体，其它节点填源地图相对路径", func(text: String):
				entry[text_key] = text
				_mark_dirty())
	if type == "music_stop":
		card.add_child(_label("停止导演及地图Music总线播放器；不停止环境音或音效。", 12, C_MUTED))


func _build_container_step(card: VBoxContainer, entry: Dictionary, depth: int, hint: String) -> void:
	var type: String = str(entry.get("type", "character"))
	if type == "character":
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		card.add_child(row)
		row.add_child(_label("角色", 11, C_MUTED))
		var name_edit := LineEdit.new()
		name_edit.text = str(entry.get("character", ""))
		name_edit.placeholder_text = "例：のび太"
		name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_edit.add_theme_font_override("font", _font)
		name_edit.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		row.add_child(name_edit)
		var last: String = name_edit.text
		var commit := func():
			var now: String = name_edit.text.strip_edges()
			if now == last:
				return
			last = now
			entry["character"] = now
			_mark_dirty()
		name_edit.text_submitted.connect(func(_t: String): commit.call())
		name_edit.focus_exited.connect(func(): commit.call())
	card.add_child(_label(hint, 10, C_MUTED))
	var sub: Variant = entry.get("entries", [])
	if not (sub is Array):
		sub = []
		entry["entries"] = sub
	var sub_entries: Array = sub
	if sub_entries.is_empty():
		card.add_child(_label("（空：该分支命中时没有任何台词）", 10, C_MUTED))
	_build_steps(card, sub_entries, depth + 1)
	card.add_child(_add_step_bar(sub_entries, _rebuild_form))


func _add_step_bar(target: Array, on_change: Callable) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	row.add_child(_label("添加：", 11, C_MUTED))
	row.add_child(_small_button("对话页", func():
		target.append({"type": "page", "speaker": "", "lines": [""], "portrait": null})
		_mark_dirty()
		on_change.call()))
	row.add_child(_small_button("播放音效", func():
		target.append({"type": "sound", "path": "", "volume_db": 0.0, "pitch": 1.0})
		_mark_dirty()
		on_change.call()))
	row.add_child(_small_button("角色条件", func():
		target.append({"type": "character", "character": "", "entries": []})
		_mark_dirty()
		on_change.call()))
	row.add_child(_small_button("兜底分支", func():
		target.append({"type": "fallback", "entries": []})
		_mark_dirty()
		on_change.call()))
	var effects := OptionButton.new()
	effects.add_item("添加演出步骤…")
	var types: Array[String] = ["wait", "music_stop", "screen_tint", "direction", "visibility", "tile_replace", "animation", "random"]
	for type: String in types:
		effects.add_item(_step_type_label(type))
	effects.item_selected.connect(func(index: int):
		if index <= 0:
			return
		var type: String = types[index - 1]
		var defaults: Dictionary = {
			"wait": {"seconds": 1.0}, "music_stop": {},
			"screen_tint": {"color": [1.0, 1.0, 1.0, 0.2], "seconds": 1.0, "wait": true},
			"direction": {"target": "self", "direction": 0},
			"visibility": {"target": "self", "visible": true},
			"tile_replace": {"target": "UpperLayer", "source_id": 0, "atlas_cells": [[0, 0]]},
			"animation": {"target": "self", "path": "", "seconds": 0.0},
			"random": {"chance": 0.333333333333333, "entries": []}}
		var entry: Dictionary = defaults[type].duplicate(true)
		entry["type"] = type
		target.append(entry)
		_mark_dirty()
		on_change.call())
	row.add_child(effects)
	return row


# ═══════════════════════════════════════
# 资源选择
# ═══════════════════════════════════════
func _pick_asset(mode: int, target: LineEdit, apply: Callable) -> void:
	if _browser != null:
		return
	var browser: Control = BROWSER.new()
	_browser = browser
	add_child(browser)
	browser.picked.connect(func(path: String):
		target.text = path
		apply.call()
		if is_instance_valid(browser):
			browser.queue_free()
		_browser = null)
	browser.closed.connect(func():
		if is_instance_valid(browser):
			browser.queue_free()
		_browser = null)
	browser.open(mode, target.text)


# ═══════════════════════════════════════
# key / 剧情增删
# ═══════════════════════════════════════
func _rename_key(new_key: String) -> void:
	var trimmed: String = new_key.strip_edges()
	if trimmed.is_empty() or trimmed == _current_key:
		_rebuild_form()
		return
	if _scripts.has(trimmed):
		_set_status("key 已存在：%s" % trimmed, C_ERR)
		_rebuild_form()
		return
	var value: Variant = _scripts[_current_key]
	_scripts.erase(_current_key)
	_scripts[trimmed] = value
	_current_key = trimmed
	_mark_dirty()
	_rebuild_list()


func _new_story() -> void:
	var base: String = "new_story"
	var key: String = base
	var n: int = 1
	while _scripts.has(key):
		n += 1
		key = "%s_%d" % [base, n]
	_scripts[key] = {
		"npc_name": "",
		"entries": [{"type": "page", "speaker": "", "lines": [""], "portrait": null}],
	}
	_current_key = key
	_mark_dirty()
	_rebuild_list()


func _delete_story() -> void:
	if _current_key.is_empty():
		return
	_pending_confirm = func():
		_scripts.erase(_current_key)
		_current_key = ""
		_mark_dirty()
		_rebuild_list()
	_confirm.dialog_text = "删除剧情 %s？\n（保存后才会写回 .gd 文件）" % _current_key
	_confirm.popup_centered(Vector2i(420, 140))


func _open_safehouse_editor() -> void:
	if _safehouse_editor == null:
		_safehouse_editor = load("res://script/tools/safehouse_story_editor.gd").new()
		add_child(_safehouse_editor)
	_safehouse_editor.show()


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.ctrl_pressed and event.keycode == KEY_S:
		if _safehouse_editor != null and _safehouse_editor.visible:
			_safehouse_editor.call("save_current")
		else:
			_save()
		get_viewport().set_input_as_handled()
