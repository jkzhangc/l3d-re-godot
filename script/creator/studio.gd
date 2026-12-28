extends Control

## 创作工坊 Studio 外壳
## ── 架构定位 ──
## 系统：创作工坊 / UI ｜ 层：外壳（Control）
## 职责：把「我的地图（项目列表）」「地图编辑器」「模组管理」收进同一个窗口，
##       提供新建 / 打开 / 切换页签；不重写任何子页面的逻辑。
## 依赖：map_editor.tscn、campaign_editor.tscn、mod_manager.tscn、map_doc.gd。
## 约束：
##   - 子页面**懒加载**：编辑器要建 6954 个图块缩略图，开机就建会让 Studio 白屏几百毫秒；
##     没打开项目前只显示欢迎页。
##   - 只扫描 `user://creator/maps/*.l3dmap`；列表用轻量 JSON 头（id/name/size），
##     不做整文档校验——校验留给打开/试玩前的装载器，列表不该因为一张坏图整页报错。
##   - 不做假按钮：没有实现的模块不摆在导航里。
## 调用方：
##   scene/creator/studio.tscn（根 Control）
##   tools/studio_check.gd

const MAP_KEY = preload("res://script/map/map_key.gd")
const PROJECT_STORE = preload("res://script/creator/project_store.gd")
const CREATOR_UI = preload("res://script/creator/creator_ui.gd")

const PROJECT_DIR := "user://creator/maps"
const EDITOR_SCENE := "res://scene/creator/map_editor.tscn"
const CAMPAIGN_SCENE := "res://scene/creator/campaign_editor.tscn"
const MODS_SCENE := "res://scene/creator/mod_manager.tscn"
const TAB_LABELS := {"projects": "我的地图", "campaign": "战役", "mods": "模组"}

var tab_buttons: Dictionary = {}
var project_list_box: VBoxContainer = null
var content_host: Control = null
var status_label: Label = null
var welcome_page: Control = null
var editor_page: Control = null
var campaign_page: Control = null
var mods_page: Control = null
var new_map_panel: Control = null

var _current_tab: String = "projects"
var _rows: Array = []
var _current_path: String = ""
var _last_action: Dictionary = {}
var _new_fields: Dictionary = {}
## 项目目录可被外壳替换：门禁指向自己的临时目录，绝不碰玩家的 `user://creator/maps`。
var _project_dir: String = PROJECT_DIR
var _creator_ui: RefCounted = CREATOR_UI.new()


func _ready() -> void:
	_creator_ui.install(self)
	_build_ui()
	_creator_ui.bind_responsive(self, _apply_responsive_layout)
	switch_tab("projects")
	refresh_projects()


func _apply_responsive_layout() -> void:
	var width: float = _creator_ui.viewport_size(self).x
	if width < 1420.0:
		if content_host != null:
			content_host.add_theme_constant_override("separation", 4)
		if status_label != null:
			status_label.add_theme_font_size_override("font_size", 18)
	else:
		if status_label != null:
			status_label.add_theme_font_size_override("font_size", 24)


# ── 公开 API（门禁/跳转用）────────────────────────────

func current_tab() -> String:
	return _current_tab


func switch_tab(tab: String) -> void:
	if not TAB_LABELS.has(tab):
		return
	_current_tab = tab
	for key: Variant in tab_buttons.keys():
		(tab_buttons[key] as Button).set_pressed_no_signal(str(key) == tab)
	## 先建页再设可见：页是懒加载的，第一次切过去时 mods_page 还是 null。
	if tab == "mods":
		_ensure_mods()
	elif tab == "campaign":
		_ensure_campaign()
	if welcome_page != null:
		welcome_page.visible = tab == "projects" and editor_page == null
	if editor_page != null:
		editor_page.visible = tab == "projects"
	if campaign_page != null:
		campaign_page.visible = tab == "campaign"
	if mods_page != null:
		mods_page.visible = tab == "mods"


## 项目行：{path, id, name, w, h, mtime, entities, ok, error}
func project_rows() -> Array:
	return _rows.duplicate(true)


func project_dir() -> String:
	return _project_dir


## 换项目目录（只在门禁/多项目工作区用；玩家默认目录见 `PROJECT_DIR`）。
func set_project_dir(path: String) -> void:
	_project_dir = path if not path.is_empty() else PROJECT_DIR
	if campaign_page != null:
		campaign_page.call("set_project_dir", _project_dir)
	refresh_projects()


func refresh_projects() -> Array:
	_rows.clear()
	if project_list_box != null:
		for child: Node in project_list_box.get_children():
			project_list_box.remove_child(child)
			child.queue_free()
	DirAccess.make_dir_recursive_absolute(_project_dir)
	var dir: DirAccess = DirAccess.open(_project_dir)
	if dir != null:
		for name: String in dir.get_files():
			if name.get_extension().to_lower() != "l3dmap":
				continue
			_rows.append(_read_row(_project_dir.path_join(name)))
	_rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("mtime", 0)) > int(b.get("mtime", 0)))
	if project_list_box != null:
		if _rows.is_empty():
			var empty := Label.new()
			empty.text = "还没有地图。点「新建地图」开始。"
			empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			project_list_box.add_child(empty)
		else:
			for row: Dictionary in _rows:
				project_list_box.add_child(_build_project_row(row))
	return _rows.duplicate(true)


func open_project(path: String) -> Dictionary:
	var editor: Control = _ensure_editor()
	var result: Dictionary = editor.call("open_map", path)
	if not bool(result.get("ok", false)):
		_last_action = {"action": "open", "ok": false, "path": path, "errors": result.get("errors", [])}
		_set_status("打开失败：%s" % _join_errors(result))
		return _last_action
	_current_path = path
	switch_tab("projects")
	_last_action = {"action": "open", "ok": true, "path": path, "errors": []}
	_set_status("已打开：%s" % path.get_file())
	return _last_action


func recover_project(path: String) -> Dictionary:
	var editor: Control = _ensure_editor()
	var opened: Dictionary = editor.call("open_map", path)
	if not bool(opened.get("ok", false)):
		return {"action": "recover", "ok": false, "path": path, "errors": opened.get("errors", [])}
	var recovered: Dictionary = editor.call("recover_map")
	if not bool(recovered.get("ok", false)):
		_set_status("恢复失败：%s" % _join_errors(recovered))
		return {"action": "recover", "ok": false, "path": path, "errors": recovered.get("errors", [])}
	_current_path = path
	refresh_projects()
	switch_tab("projects")
	_last_action = {"action": "recover", "ok": true, "path": path, "errors": []}
	_set_status("已从自动保存恢复：%s" % path.get_file())
	return _last_action


func create_project(mod_id: String, local_id: String, name: String, w: int, h: int) -> Dictionary:
	## 先挡同名再动编辑器：`new_map` 会清掉当前这张图，同名覆盖等于把用户没保存的活干掉了。
	if not MAP_KEY.is_valid_mod_id(mod_id) or not MAP_KEY.is_valid_local_id(local_id):
		_last_action = {"action": "create", "ok": false, "path": "",
			"errors": [{"code": "id_invalid", "path": "id", "message": "模组 ID 或地图 ID 不合法"}]}
		_set_status("新建失败：模组 ID 或地图 ID 不合法")
		return _last_action
	var target: String = _project_dir.path_join("%s.l3dmap" % local_id)
	if FileAccess.file_exists(target):
		_last_action = {"action": "create", "ok": false, "path": target,
			"errors": [{"code": "project_exists", "path": target, "message": "同名地图已存在"}]}
		_set_status("已存在同名地图：%s" % target.get_file())
		return _last_action

	var editor: Control = _ensure_editor()
	var made: Dictionary = editor.call("new_map", mod_id, local_id, name, w, h)
	if not bool(made.get("ok", false)):
		_last_action = {"action": "create", "ok": false, "path": "", "errors": made.get("errors", [])}
		_set_status("新建失败：%s" % _join_errors(made))
		return _last_action
	## 显式给路径：core 的默认目录是玩家目录，Studio 在门禁里要能改到临时目录。
	var saved: Dictionary = editor.call("save_map", target)
	if not bool(saved.get("ok", false)):
		_last_action = {"action": "create", "ok": false, "path": "", "errors": saved.get("errors", [])}
		_set_status("保存失败：%s" % _join_errors(saved))
		return _last_action
	var path: String = str(saved.get("path", ""))
	_current_path = path
	refresh_projects()
	switch_tab("projects")
	_last_action = {"action": "create", "ok": true, "path": path, "errors": []}
	_set_status("已新建：%s" % path.get_file())
	return _last_action


func current_project_path() -> String:
	return _current_path


func current_editor() -> Control:
	return editor_page


func current_campaign_page() -> Control:
	return campaign_page


func current_mods_page() -> Control:
	return mods_page


func last_action() -> Dictionary:
	return _last_action.duplicate(true)


func is_new_map_panel_open() -> bool:
	return new_map_panel != null and new_map_panel.visible


func open_new_map_panel() -> void:
	if new_map_panel == null:
		return
	_fill_new_defaults()
	new_map_panel.visible = true


func close_new_map_panel() -> void:
	if new_map_panel != null:
		new_map_panel.visible = false


func new_field(key: String) -> String:
	var edit: Variant = _new_fields.get(key, null)
	return (edit as LineEdit).text if edit is LineEdit else ""


func set_new_field(key: String, value: String) -> void:
	var edit: Variant = _new_fields.get(key, null)
	if edit is LineEdit:
		(edit as LineEdit).text = value


func submit_new_map() -> Dictionary:
	var result: Dictionary = create_project(
		new_field("mod_id"), new_field("local_id"), new_field("name"),
		int(new_field("width")), int(new_field("height")))
	if bool(result.get("ok", false)):
		close_new_map_panel()
	return result


# ── UI ────────────────────────────────────────────────

func _build_ui() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var root := VBoxContainer.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_theme_constant_override("separation", 6)
	add_child(root)
	root.add_child(_build_header())

	var body := HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 8)
	root.add_child(body)
	body.add_child(_build_sidebar())

	content_host = Control.new()
	content_host.name = "ContentHost"
	content_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_child(content_host)
	content_host.add_child(_build_welcome())

	status_label = Label.new()
	status_label.name = "StatusLabel"
	status_label.text = "就绪"
	status_label.clip_text = true
	root.add_child(status_label)

	add_child(_build_new_map_panel())


func _build_header() -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	var title := Label.new()
	title.text = "创作工坊"
	row.add_child(title)
	for tab: String in TAB_LABELS.keys():
		var button := Button.new()
		button.text = str(TAB_LABELS[tab])
		button.toggle_mode = true
		button.pressed.connect(switch_tab.bind(str(tab)))
		row.add_child(button)
		tab_buttons[str(tab)] = button
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(spacer)
	var open_dir := Button.new()
	open_dir.text = "打开项目目录"
	open_dir.pressed.connect(_open_project_dir)
	row.add_child(open_dir)
	return row


func _build_sidebar() -> Control:
	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(240, 0)
	box.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	box.add_theme_constant_override("separation", 6)
	var new_button := Button.new()
	new_button.text = "＋ 新建地图"
	new_button.pressed.connect(open_new_map_panel)
	box.add_child(new_button)
	var row := HBoxContainer.new()
	var refresh := Button.new()
	refresh.text = "刷新"
	refresh.pressed.connect(refresh_projects)
	row.add_child(refresh)
	var hint := Label.new()
	hint.text = "新建或打开后进入编辑器"
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	row.add_child(hint)
	box.add_child(row)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(scroll)
	project_list_box = VBoxContainer.new()
	project_list_box.name = "ProjectList"
	project_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	project_list_box.add_theme_constant_override("separation", 2)
	scroll.add_child(project_list_box)
	return box


func _build_welcome() -> Control:
	welcome_page = VBoxContainer.new()
	welcome_page.name = "Welcome"
	welcome_page.alignment = BoxContainer.ALIGNMENT_CENTER
	welcome_page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var title := Label.new()
	title.text = "选择左侧的地图开始编辑"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	welcome_page.add_child(title)
	var hint := Label.new()
	hint.text = "画完点「试玩 ▶」立刻开一个新窗口跑；满意了点「发布…」打包成模组。"
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	welcome_page.add_child(hint)
	return welcome_page


func _build_new_map_panel() -> Control:
	new_map_panel = ColorRect.new()
	new_map_panel.name = "NewMapPanel"
	new_map_panel.color = Color(0, 0, 0, 0.55)
	new_map_panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	new_map_panel.visible = false
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	new_map_panel.add_child(center)
	var panel := PanelContainer.new()
	center.add_child(panel)
	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(420, 0)
	box.add_theme_constant_override("separation", 8)
	panel.add_child(box)
	for spec: Array in [
		["mod_id", "模组 ID", "author.my_map"],
		["local_id", "地图 ID", "street"],
		["name", "显示名", "街道"],
		["width", "宽（格）", "40"],
		["height", "高（格）", "30"],
	]:
		var row := HBoxContainer.new()
		var label := Label.new()
		label.text = str(spec[1])
		label.custom_minimum_size = Vector2(90, 0)
		row.add_child(label)
		var edit := LineEdit.new()
		edit.name = "Field_%s" % str(spec[0])
		edit.placeholder_text = str(spec[2])
		edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(edit)
		box.add_child(row)
		_new_fields[str(spec[0])] = edit
	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_END
	var cancel := Button.new()
	cancel.text = "取消"
	cancel.pressed.connect(close_new_map_panel)
	buttons.add_child(cancel)
	var confirm := Button.new()
	confirm.text = "创建"
	confirm.pressed.connect(submit_new_map)
	buttons.add_child(confirm)
	box.add_child(buttons)
	return new_map_panel


func _build_project_row(row: Dictionary) -> Control:
	var button := Button.new()
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.clip_text = true
	if bool(row.get("ok", false)):
		button.text = "%s   %d×%d   %s" % [
			str(row.get("name", "")), int(row.get("w", 0)), int(row.get("h", 0)),
			str(row.get("id", "")),
		]
		if bool(row.get("recovery", false)):
			button.text += "   [可恢复]"
		button.tooltip_text = str(row.get("path", ""))
		button.pressed.connect(open_project.bind(str(row.get("path", ""))))
		if bool(row.get("recovery", false)):
			button.tooltip_text += "\n存在较新的自动保存，可调用 recover_project() 恢复"
	else:
		button.text = "%s   （无法读取）" % str(row.get("file", ""))
		button.disabled = true
		button.tooltip_text = str(row.get("error", ""))
	return button


func _ensure_editor() -> Control:
	if editor_page != null:
		return editor_page
	var packed: PackedScene = load(EDITOR_SCENE) as PackedScene
	editor_page = packed.instantiate() as Control
	editor_page.name = "MapEditorPage"
	editor_page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	editor_page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content_host.add_child(editor_page)
	if editor_page.has_signal("project_saved"):
		## 信号带 path，`refresh_projects` 不收参数，必须包一层。
		editor_page.connect("project_saved", _on_project_saved)
	return editor_page


func _on_project_saved(_path: String) -> void:
	refresh_projects()


func _ensure_mods() -> Control:
	if mods_page != null:
		return mods_page
	var packed: PackedScene = load(MODS_SCENE) as PackedScene
	mods_page = packed.instantiate() as Control
	mods_page.name = "ModsPage"
	mods_page.visible = false
	mods_page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mods_page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content_host.add_child(mods_page)
	return mods_page


## 战役编辑器懒加载：它只读地图头，不建 6954 个缩略图，但仍等作者切过去再建。
func _ensure_campaign() -> Control:
	if campaign_page != null:
		return campaign_page
	var packed: PackedScene = load(CAMPAIGN_SCENE) as PackedScene
	campaign_page = packed.instantiate() as Control
	campaign_page.name = "CampaignPage"
	campaign_page.visible = false
	campaign_page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	campaign_page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	campaign_page.call("set_project_dir", _project_dir)
	content_host.add_child(campaign_page)
	return campaign_page


# ── 内部 ─────────────────────────────────────────────

## 轻量读取：只解析 JSON 头，不做装载校验；坏文件也要能被列出来并说明原因。
func _read_row(path: String) -> Dictionary:
	var row: Dictionary = {
		"path": path, "file": path.get_file(), "id": "", "name": path.get_file(),
		"w": 0, "h": 0, "mtime": FileAccess.get_modified_time(path), "entities": 0,
		"ok": false, "error": "", "recovery": not PROJECT_STORE.recovery_path(path).is_empty(),
	}
	if not FileAccess.file_exists(path):
		row["error"] = "文件不存在"
		return row
	var text: String = FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		row["error"] = "不是合法 JSON"
		return row
	var doc: Dictionary = parsed
	var size: Dictionary = doc.get("size", {})
	row["id"] = str(doc.get("id", ""))
	row["name"] = str(doc.get("name", path.get_file()))
	row["w"] = int(size.get("w", 0))
	row["h"] = int(size.get("h", 0))
	row["entities"] = (doc.get("entities", []) as Array).size()
	row["ok"] = not str(row["id"]).is_empty() and int(row["w"]) > 0 and int(row["h"]) > 0
	if not bool(row["ok"]):
		row["error"] = "缺少 id / 尺寸"
	return row


func _fill_new_defaults() -> void:
	var index: int = 1
	for row: Dictionary in _rows:
		if str(row.get("name", "")).begins_with("新地图"):
			index += 1
	set_new_field("mod_id", "author.my_map")
	set_new_field("local_id", "map_%d" % index)
	set_new_field("name", "新地图 %d" % index)
	set_new_field("width", "40")
	set_new_field("height", "30")


func _open_project_dir() -> void:
	DirAccess.make_dir_recursive_absolute(_project_dir)
	var err: Error = OS.shell_open(ProjectSettings.globalize_path(_project_dir))
	_set_status("已打开项目目录" if err == OK else "无法打开目录：%s" % error_string(err))


func _set_status(text: String) -> void:
	if status_label != null:
		status_label.text = text


func _join_errors(result: Dictionary) -> String:
	var parts: Array[String] = []
	for item: Variant in result.get("errors", []):
		if item is Dictionary:
			parts.append("%s：%s" % [str((item as Dictionary).get("path", "")), str((item as Dictionary).get("message", ""))])
		else:
			parts.append(str(item))
	return "；".join(parts)
