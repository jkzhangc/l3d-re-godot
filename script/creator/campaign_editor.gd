extends Control

## 创作工坊 战役编辑器（多图顺序 + 校验 + 发布）
## ── 架构定位 ──
## 系统：创作工坊 / 战役 ｜ 层：编辑器外壳（Control）
## 职责：把多张 `.l3dmap` 排成一个战役，展示跨图引用问题，按整章打包成 L1 模组。
## 依赖：campaign_core（模型）、mod_publisher（经 core 调用）。
## 约束：
##   - 只改顺序和战役元数据；地图内容仍由地图编辑器维护。
##   - 校验 / 发布前都会重新读盘，编辑器里刚保存的改动不需要额外刷新。
##   - 门禁走 `add_level/remove_level/move_level/validate_campaign/publish_campaign`，
##     不点按钮、不弹系统文件对话框。
## 调用方：
##   scene/creator/campaign_editor.tscn（根 Control）
##   script/creator/studio.gd（页签内嵌）
##   tools/campaign_editor_check.gd

const CORE = preload("res://script/creator/campaign_core.gd")
const PUBLISHER = preload("res://script/creator/mod_publisher.gd")
const LAUNCHER = preload("res://script/creator/playtest_launcher.gd")
const MAP_THUMBNAIL = preload("res://script/creator/map_thumbnail.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const CREATOR_UI = preload("res://script/creator/creator_ui.gd")

## 关卡行缩略图尺寸（逻辑像素）。列表窄，够看清布局即可。
const THUMB_SIZE := Vector2i(72, 54)

const META_SPECS: Array = [
	["campaign_name", "战役名"],
	["campaign_local", "战役 ID（小写）"],
	["version", "版本（MAJOR.MINOR.PATCH）"],
	["author", "作者"],
]

var core: RefCounted = null
var list_box: VBoxContainer = null
var status_label: Label = null
var summary_label: Label = null
var completion_label: Label = null
var description_edit: TextEdit = null
var _meta_fields: Dictionary = {}
var _last_action: Dictionary = {}
var _project_dir: String = "user://creator/maps"
var _file_dialog: FileDialog = null
var _playtest_result: Dictionary = {}
## 拖拽排序：拖动中的关卡路径（用 path 而不是下标——下标会在移动中变化）。
var _drag_path: String = ""
## 拖拽时显示的插入位置（0..关卡数，= 落在第 slot 行之前）。
var _drop_slot: int = -1
var _creator_ui: RefCounted = CREATOR_UI.new()


## 关卡列表容器：只做「把 y 交给外壳换算 slot」与接收拖放，不持有模型。
## 单独成类是因为 `_can_drop_data` / `_drop_data` 必须定义在**被拖入的那个控件**上。
class LevelList extends VBoxContainer:
	var on_can_drop: Callable = Callable()
	var on_drop: Callable = Callable()
	## 当前悬停的插入间隙（0..子节点数）；-1 表示不画。
	var drop_slot: int = -1
	var row_count: int = 0

	func _can_drop_data(at_position: Vector2, data: Variant) -> bool:
		if on_can_drop.is_valid():
			var ok: bool = bool(on_can_drop.call(at_position, data))
			drop_slot = int(get_meta("hover_slot", -1))
			queue_redraw()
			return ok
		return false

	func _drop_data(at_position: Vector2, data: Variant) -> void:
		if on_drop.is_valid():
			on_drop.call(at_position, data)
		drop_slot = -1
		queue_redraw()

	## 插入线：在空白间隙画一条亮色横线，让落点可预期。
	func _draw() -> void:
		if drop_slot < 0:
			return
		var y: float = _slot_y(drop_slot)
		draw_line(Vector2(2, y), Vector2(size.x - 2, y), Color(1.0, 0.85, 0.35, 0.95), 3.0)

	func _slot_y(slot: int) -> float:
		if get_child_count() == 0:
			return 2.0
		## 与 `slot_for_y` 同口径：按行序累加高度，不读 position（布局未算时全 0）。
		var top: float = 0.0
		for index: int in get_child_count():
			if index == slot:
				return top
			var child: Control = get_child(index) as Control
			if child == null:
				continue
			var height: float = child.size.y
			if height <= 0.0:
				height = child.get_combined_minimum_size().y
			top += height
		return top


func _ready() -> void:
	_creator_ui.install(self)
	if core == null:
		core = CORE.new()
	_build_ui()
	_creator_ui.bind_responsive(self, _apply_responsive_layout)
	refresh()


func _apply_responsive_layout() -> void:
	var width: float = _creator_ui.viewport_size(self).x
	var margin := 12 if width <= 1280.0 else 16
	if width <= 1280.0:
		if list_box != null:
			list_box.add_theme_constant_override("separation", 2)
	else:
		if list_box != null:
			list_box.add_theme_constant_override("separation", 4)
	for node in get_children():
		if node is MarginContainer:
			for side in ["left", "right", "top", "bottom"]:
				node.add_theme_constant_override("margin_" + side, margin)


# ── 公开 API（门禁/外壳用）────────────────────────────

func set_project_dir(path: String) -> void:
	if not path.is_empty():
		_project_dir = path


func project_dir() -> String:
	return _project_dir


func add_level(path: String) -> Dictionary:
	var result: Dictionary = core.add_map(path)
	_last_action = {"action": "add", "ok": bool(result.get("ok", false)), "path": path,
		"errors": result.get("errors", [])}
	refresh()
	return result


## 把项目目录下所有 `.l3dmap` 按文件名顺序加入（跳过已在战役里的同名路径）。
func add_all_from_project() -> Dictionary:
	var dir: DirAccess = DirAccess.open(_project_dir)
	if dir == null:
		var missing: Dictionary = {"ok": false, "added": 0,
			"errors": [PUBLISHER.error("project_dir", _project_dir, "项目目录不存在")]}
		_last_action = {"action": "add_all", "ok": false, "errors": missing["errors"]}
		refresh()
		return missing
	var names: Array[String] = []
	for name: String in dir.get_files():
		if name.get_extension().to_lower() == "l3dmap":
			names.append(name)
	names.sort()
	var errors: Array = []
	var added: int = 0
	for name: String in names:
		var path: String = _project_dir.path_join(name)
		if _has_path(path):
			continue
		var result: Dictionary = core.add_map(path)
		if bool(result.get("ok", false)):
			added += 1
		else:
			for item: Variant in result.get("errors", []):
				errors.append(item)
	_last_action = {"action": "add_all", "ok": errors.is_empty(), "added": added, "errors": errors}
	refresh()
	return {"ok": errors.is_empty(), "added": added, "errors": errors}


func remove_level(index: int) -> bool:
	var ok: bool = core.remove_level(index)
	_last_action = {"action": "remove", "ok": ok, "index": index, "errors": []}
	refresh()
	return ok


func move_level(index: int, delta: int) -> bool:
	var ok: bool = core.move_level(index, delta)
	_last_action = {"action": "move", "ok": ok, "index": index, "delta": delta, "errors": []}
	refresh()
	return ok


# ── 拖拽排序 ─────────────────────────────────────────
##
## 落点 `slot` 是**间隙**下标：0 = 最前，n = 最后（n 为关卡数）。
## 语义与 `campaign_core.move_level_to_slot()` 一致；门禁直接调这个函数，不模拟鼠标。

## 按路径把关卡移到间隙 slot。返回 {ok, from, to, errors}。
func drop_level_at(from_path: String, slot: int) -> Dictionary:
	var from_index: int = _index_of_path(from_path)
	if from_index < 0:
		return _drop_fail("level_missing", "找不到要移动的关卡：%s" % from_path)
	if slot < 0 or slot > core.level_count():
		return _drop_fail("slot_range", "落点 %d 超出 0..%d" % [slot, core.level_count()])
	## 拖到自己原位的前后间隙都是空操作，不算失败（避免状态栏报错）。
	if slot == from_index or slot == from_index + 1:
		_last_action = {"action": "drag_move", "ok": true, "from": from_index,
			"to": from_index, "unchanged": true, "errors": []}
		refresh()
		return {"ok": true, "from": from_index, "to": from_index, "errors": []}
	var ok: bool = core.move_level_to_slot(from_index, slot)
	var to_index: int = _index_of_path(from_path)
	_last_action = {"action": "drag_move", "ok": ok, "from": from_index, "to": to_index, "errors": []}
	refresh()
	if not ok:
		return _drop_fail("move_failed", "移动失败")
	return {"ok": true, "from": from_index, "to": to_index, "errors": []}


## 方便门禁/调用方用「最终下标」而不是间隙：等价于拖到第 to_index 行所在位置。
func drop_level_to_index(from_index: int, to_index: int) -> bool:
	var rows: Array = core.level_rows()
	if from_index < 0 or from_index >= rows.size() or to_index < 0 or to_index >= rows.size():
		return false
	var path: String = str((rows[from_index] as Dictionary).get("path", ""))
	var slot: int = to_index + (1 if to_index > from_index else 0)
	var result: Dictionary = drop_level_at(path, slot)
	return bool(result.get("ok", false))


## 把列表内的 y 坐标换算成间隙 slot（落在某行上半 => 该行之前，下半 => 之后）。
## 用「按行序累加高度」而不是 `child.position.y`：容器布局未计算时 position 全是 0，
## 直接读 position 会把每一行都判成第一行。
func slot_for_y(local_y: float) -> int:
	if list_box == null:
		return 0
	var rows: int = core.level_count()
	var top: float = 0.0
	for index: int in rows:
		var child: Control = list_box.get_child(index) as Control
		if child == null:
			continue
		var height: float = child.size.y
		if height <= 0.0:
			height = child.get_combined_minimum_size().y
		var middle: float = top + height * 0.5
		if local_y < middle:
			return index
		top += height
	return rows


func drag_path() -> String:
	return _drag_path


func drop_slot() -> int:
	return _drop_slot


func _index_of_path(path: String) -> int:
	var rows: Array = core.level_rows()
	for index: int in rows.size():
		if str((rows[index] as Dictionary).get("path", "")) == path:
			return index
	return -1


func _drop_fail(code: String, message: String) -> Dictionary:
	var errors: Array = [PUBLISHER.error(code, "levels", message)]
	_last_action = {"action": "drag_move", "ok": false, "errors": errors}
	_set_status("拖拽排序失败：%s" % message)
	return {"ok": false, "from": -1, "to": -1, "errors": errors}

func level_rows() -> Array:
	return core.level_rows()


func validate_campaign() -> Dictionary:
	_sync_meta()
	var result: Dictionary = core.validate()
	_last_action = {"action": "validate", "ok": bool(result.get("ok", false)),
		"errors": result.get("errors", []), "warnings": result.get("warnings", []),
		"completion": result.get("completion", {})}
	refresh()
	_show_validate_text(result)
	return result


## 校验 → 打包并安装（pending，重启生效）。opts 只给门禁改输出目录/模组根。
func publish_campaign(opts: Dictionary = {}) -> Dictionary:
	_sync_meta()
	var result: Dictionary = core.publish(meta(), opts)
	_last_action = {"action": "publish", "ok": bool(result.get("ok", false)),
		"errors": result.get("errors", []), "warnings": result.get("warnings", []),
		"completion": core.completion_report()}
	refresh()
	_show_publish_text(result)
	return result


## 末关完成性摘要（UI 与门禁都从这里读，避免各自解析文案）。
func completion_report() -> Dictionary:
	return core.completion_report()


## 作为草稿发布：放行「末关没有可打通出口」这一条，其余校验仍必须通过。
func submit_playable_draft(opts: Dictionary = {}) -> Dictionary:
	var merged: Dictionary = opts.duplicate(true)
	merged["allow_playable_draft"] = true
	return publish_campaign(merged)


## 试玩整章：把全部关卡落盘到章节目录，再起**独立子进程**从首关开始跑。
## `dry_run=true` 只准备文件与命令行，不真起进程（门禁用）。
## 返回 {ok, dir, first_map_key, pid, command, order, errors}。
func playtest_chapter(dry_run: bool = false) -> Dictionary:
	_sync_meta()
	## 先整章校验：与其起个跑不动的窗口，不如在编辑器里说清楚哪里不对。
	var check: Dictionary = core.validate()
	if not bool(check.get("ok", false)):
		_last_action = {"action": "playtest_chapter", "ok": false,
			"errors": check.get("errors", [])}
		_set_status("整章试玩失败：%s" % _join_errors(check))
		_playtest_result = {"ok": false, "dir": "", "first_map_key": "",
			"pid": -1, "command": PackedStringArray(), "order": [], "errors": check.get("errors", [])}
		return _playtest_result
	var levels: Array = []
	for level_value: Variant in core.levels:
		var level: Dictionary = level_value
		levels.append({"local_id": str(level.get("local_id", "")), "doc": level.get("doc", {})})
	var prepared: Dictionary = LAUNCHER.prepare_chapter(levels, core.campaign_local)
	if not bool(prepared.get("ok", false)):
		_last_action = {"action": "playtest_chapter", "ok": false,
			"errors": prepared.get("errors", [])}
		_set_status("整章试玩准备失败：%s" % _join_errors(prepared))
		_playtest_result = {"ok": false, "dir": "", "first_map_key": "",
			"pid": -1, "command": PackedStringArray(), "order": [],
			"errors": prepared.get("errors", [])}
		return _playtest_result
	var spawned: Dictionary = LAUNCHER.spawn_chapter(str(prepared["dir"]), dry_run)
	_playtest_result = {
		"ok": bool(spawned.get("ok", false)),
		"dir": str(prepared.get("dir", "")),
		"abs_dir": str(prepared.get("abs_dir", "")),
		"first_map_key": str(prepared.get("first_map_key", "")),
		"order": prepared.get("order", []),
		"pid": int(spawned.get("pid", -1)),
		"command": spawned.get("command", PackedStringArray()),
		"errors": spawned.get("errors", []),
	}
	_last_action = {"action": "playtest_chapter", "ok": bool(_playtest_result["ok"]),
		"errors": _playtest_result["errors"]}
	if bool(_playtest_result["ok"]):
		_set_status("已启动整章试玩：%d 关，从 %s 开始" % [
			(levels as Array).size(), str(_playtest_result["first_map_key"])])
	else:
		_set_status("整章试玩启动失败：%s" % _join_errors(spawned))
	return _playtest_result


func last_playtest_result() -> Dictionary:
	return _playtest_result.duplicate(true)


func meta() -> Dictionary:
	return {
		"mod_name": meta_field("campaign_name"),
		"version": meta_field("version"),
		"author": meta_field("author"),
		"description": description_edit.text.strip_edges() if description_edit != null else "",
	}


func meta_field(key: String) -> String:
	var edit: Variant = _meta_fields.get(key, null)
	return "" if edit == null else (edit as LineEdit).text.strip_edges()


func set_meta_field(key: String, value: String) -> void:
	var edit: Variant = _meta_fields.get(key, null)
	if edit != null:
		(edit as LineEdit).text = value


func last_action() -> Dictionary:
	return _last_action.duplicate(true)


func campaign_local_id() -> String:
	return core.campaign_local


func campaign_mod_id() -> String:
	return core.mod_id


func is_file_dialog_open() -> bool:
	return _file_dialog != null and _file_dialog.visible


# ── UI ────────────────────────────────────────────────

func _build_ui() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side: String in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 16)
	add_child(margin)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	margin.add_child(row)

	## 左：关卡顺序
	var left := VBoxContainer.new()
	## 440px：行内要同时放「序号 + 缩略图 + 名称 + 刷怪数 + 上移/下移/移除」，
	## 380 会把名称挤成省略号（实测只剩「刷怪 0」）。
	left.custom_minimum_size = Vector2(440, 0)
	left.add_theme_constant_override("separation", 6)
	row.add_child(left)
	var left_title := Label.new()
	left_title.text = "关卡顺序（从上到下）"
	left.add_child(left_title)
	var left_actions := HBoxContainer.new()
	left_actions.add_theme_constant_override("separation", 6)
	var add_button := Button.new()
	add_button.text = "添加地图…"
	add_button.pressed.connect(_on_add_pressed)
	left_actions.add_child(add_button)
	var add_all := Button.new()
	add_all.text = "全部加入"
	add_all.tooltip_text = "把项目目录里的每张 .l3dmap 按文件名顺序加入"
	add_all.pressed.connect(add_all_from_project)
	left_actions.add_child(add_all)
	left.add_child(left_actions)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left.add_child(scroll)
	list_box = LevelList.new()
	list_box.name = "LevelList"
	list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list_box.add_theme_constant_override("separation", 4)
	scroll.add_child(list_box)
	## 拖放回调直接连到外壳：列表只负责几何，不持有模型。
	(list_box as LevelList).on_can_drop = func(at_position: Vector2, data: Variant) -> bool:
		return _can_drop_on_list(at_position, data)
	(list_box as LevelList).on_drop = func(at_position: Vector2, data: Variant) -> void:
		_drop_on_list(at_position, data)

	## 右：元数据 + 动作 + 结果
	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 6)
	row.add_child(right)

	var meta_title := Label.new()
	meta_title.text = "战役信息"
	right.add_child(meta_title)
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 10)
	grid.add_theme_constant_override("v_separation", 4)
	right.add_child(grid)
	for spec: Variant in META_SPECS:
		var item: Array = spec
		var label := Label.new()
		label.text = str(item[1])
		grid.add_child(label)
		var edit := LineEdit.new()
		edit.name = "Field_%s" % str(item[0])
		edit.custom_minimum_size = Vector2(280, 0)
		edit.text_changed.connect(_on_meta_changed)
		grid.add_child(edit)
		_meta_fields[str(item[0])] = edit

	var desc_label := Label.new()
	desc_label.text = "简介"
	right.add_child(desc_label)
	description_edit = TextEdit.new()
	description_edit.name = "Description"
	description_edit.custom_minimum_size = Vector2(0, 72)
	right.add_child(description_edit)

	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 8)
	var check_button := Button.new()
	check_button.text = "校验"
	check_button.pressed.connect(validate_campaign)
	actions.add_child(check_button)
	var playtest_button := Button.new()
	playtest_button.text = "试玩整章 ▶"
	playtest_button.tooltip_text = "另开一个窗口从首关开始跑；走进传送点会按关卡顺序切图"
	playtest_button.pressed.connect(playtest_chapter)
	actions.add_child(playtest_button)
	var publish_button := Button.new()
	publish_button.text = "整章发布…"
	publish_button.tooltip_text = "把全部关卡与一个战役打包为模组并安装（重启后生效）"
	publish_button.pressed.connect(publish_campaign)
	actions.add_child(publish_button)
	var draft_button := Button.new()
	draft_button.text = "作为草稿发布"
	draft_button.tooltip_text = "末关还没有可打通的出口时，先发一个自己能试玩的草稿（不保证能通关）"
	draft_button.pressed.connect(submit_playable_draft)
	actions.add_child(draft_button)
	right.add_child(actions)

	summary_label = Label.new()
	summary_label.name = "Summary"
	summary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	right.add_child(summary_label)

	completion_label = Label.new()
	completion_label.name = "Completion"
	completion_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	right.add_child(completion_label)

	status_label = Label.new()
	status_label.name = "Status"
	status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_label.size_flags_vertical = Control.SIZE_EXPAND_FILL
	status_label.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	right.add_child(status_label)

	_file_dialog = FileDialog.new()
	_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_file_dialog.filters = PackedStringArray(["*.l3dmap ; L3D 地图"])
	_file_dialog.title = "添加地图"
	_file_dialog.size = Vector2i(720, 480)
	_file_dialog.file_selected.connect(_on_file_selected)
	add_child(_file_dialog)


func refresh() -> void:
	if list_box == null:
		return
	for child: Node in list_box.get_children():
		list_box.remove_child(child)
		child.queue_free()
	var rows: Array = core.level_rows()
	if rows.is_empty():
		var empty := Label.new()
		empty.text = "还没有关卡。用「全部加入」或「添加地图…」把地图排进来。"
		empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		list_box.add_child(empty)
	else:
		for index: int in rows.size():
			list_box.add_child(_build_level_row(index, rows[index], rows.size()))
	_sync_meta_fields()
	_refresh_summary()
	_refresh_completion()


## 侧栏完成性条目：随关卡变化实时更新（不要求先点校验）。
func _refresh_completion() -> void:
	if completion_label == null:
		return
	var completion: Dictionary = core.completion_report()
	completion_label.text = _completion_line(completion)
	var ok: bool = bool(completion.get("complete", false))
	completion_label.add_theme_color_override("font_color",
		Color(0.55, 0.85, 0.55) if ok else Color(0.95, 0.75, 0.40))


## 行文本：名称（id）尺寸。刷怪区数由独立的 `Zones_` 标签显示（见 `_build_level_row`），
## 不在文本里重复——左栏只有 380px，重复一遍会把名称挤成省略号。
func _row_label(row: Dictionary) -> String:
	return "%s（%s）%d×%d" % [
		str(row.get("name", "")), str(row.get("local_id", "")),
		int(row.get("w", 0)), int(row.get("h", 0)),
	]


## 悬停提示：文件路径 + 实体构成，方便核对地图实现。
func _row_tooltip(row: Dictionary) -> String:
	return "%s\n实体 %d（刷怪区 %d / 传送点 %d）" % [
		str(row.get("path", "")), int(row.get("entities", 0)),
		int(row.get("spawn_zones", 0)), int(row.get("teleports", 0)),
	]


func _build_level_row(index: int, row: Dictionary, total: int) -> Control:
	var panel := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.07, 0.08, 0.10, 0.85)
	style.border_color = Color(0.2, 0.22, 0.26)
	style.set_border_width_all(1)
	style.content_margin_left = 8
	style.content_margin_right = 8
	style.content_margin_top = 4
	style.content_margin_bottom = 4
	panel.add_theme_stylebox_override("panel", style)

	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 6)
	panel.add_child(line)

	var order := Label.new()
	order.text = "%d." % (index + 1)
	order.custom_minimum_size = Vector2(28, 0)
	line.add_child(order)

	## 缩略图：让作者一眼认出哪张是哪张，不用靠文字名。
	var thumb := TextureRect.new()
	thumb.name = "Thumb_%s" % str(row.get("local_id", ""))
	thumb.custom_minimum_size = Vector2(THUMB_SIZE)
	thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	thumb.texture = _level_thumbnail(row)
	line.add_child(thumb)

	var name_label := Label.new()
	name_label.text = _row_label(row)
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_label.clip_text = true
	name_label.tooltip_text = _row_tooltip(row)
	name_label.gui_input.connect(_on_row_gui_input.bind(index))
	line.add_child(name_label)

	## 刷怪区数量单独标色：它是关卡强度的主要指标，作者排顺序时要一眼看到。
	var zones := Label.new()
	zones.name = "Zones_%s" % str(row.get("local_id", ""))
	zones.text = "刷怪 %d" % int(row.get("spawn_zones", 0))
	zones.custom_minimum_size = Vector2(64, 0)
	var zone_count: int = int(row.get("spawn_zones", 0))
	zones.add_theme_color_override("font_color",
		Color(0.55, 0.85, 0.55) if zone_count > 0 else Color(0.62, 0.65, 0.70))
	line.add_child(zones)

	var up := Button.new()
	up.text = "↑"
	up.custom_minimum_size = Vector2(36, 0)
	up.disabled = index == 0
	up.pressed.connect(move_level.bind(index, -1))
	line.add_child(up)
	var down := Button.new()
	down.text = "↓"
	down.custom_minimum_size = Vector2(36, 0)
	down.disabled = index >= total - 1
	down.pressed.connect(move_level.bind(index, 1))
	line.add_child(down)
	var remove := Button.new()
	remove.text = "移除"
	remove.custom_minimum_size = Vector2(56, 0)
	remove.pressed.connect(remove_level.bind(index))
	line.add_child(remove)
	## 拖拽把手：整行文字区与把手都可拖。按钮不参与拖拽（否则点按钮会误触发拖动）。
	var handle := Button.new()
	handle.text = "⣿"
	handle.tooltip_text = "拖动调整顺序"
	handle.custom_minimum_size = Vector2(24, 0)
	handle.mouse_filter = Control.MOUSE_FILTER_PASS
	handle.set_drag_forwarding(Callable(), _can_start_row_drag.bind(index), Callable())
	## 必须加到 `line` 再调整次序：handle 是 panel 的子节点，对 line 调 move_child 会抛
	## "Child is not a child of this node."（真实窗口下会直接弹错误框）。
	line.add_child(handle)
	line.move_child(handle, 0)
	_attach_row_drag(panel, index, row)
	return panel


## 让整行都能拖：面板接收拖拽，行内文本区也转发。
func _attach_row_drag(panel: PanelContainer, index: int, row: Dictionary) -> void:
	panel.mouse_filter = Control.MOUSE_FILTER_PASS
	panel.set_drag_forwarding(
		Callable(),
		_can_start_row_drag.bind(index),
		Callable()
	)
	panel.set_meta("level_path", str(row.get("path", "")))


## 只有左键按住并移动超过阈值才起拖（避免误触）。
func _can_start_row_drag(at_position: Vector2, index: int) -> Variant:
	if index < 0 or index >= core.level_count():
		return null
	var rows: Array = core.level_rows()
	if index >= rows.size():
		return null
	_drag_path = str((rows[index] as Dictionary).get("path", ""))
	_set_status("拖动关卡 %d：松开落到目标位置" % (index + 1))
	var preview := Label.new()
	preview.text = "%d. %s" % [index + 1, str((rows[index] as Dictionary).get("name", ""))]
	preview.custom_minimum_size = Vector2(240, 0)
	var box := Control.new()
	box.add_child(preview)
	set_drag_preview(box)
	return {"l3d_level": _drag_path, "from_index": index}


## 列表容器接收落点：按 y 换算间隙 slot。
func _can_drop_on_list(at_position: Vector2, data: Variant) -> bool:
	if not (data is Dictionary) or not (data as Dictionary).has("l3d_level"):
		return false
	var slot: int = slot_for_y(at_position.y)
	_drop_slot = slot
	if list_box != null:
		list_box.set_meta("hover_slot", slot)
	return true


func _drop_on_list(at_position: Vector2, data: Variant) -> void:
	if not (data is Dictionary):
		return
	var path: String = str((data as Dictionary).get("l3d_level", ""))
	var slot: int = slot_for_y(at_position.y)
	_drop_slot = -1
	_drag_path = ""
	drop_level_at(path, slot)


func _notification(what: int) -> void:
	if what == NOTIFICATION_DRAG_END:
		_drag_path = ""
		_drop_slot = -1
		if list_box != null:
			list_box.queue_redraw()


## 双击关卡 = 提示文件路径（不在这里嵌地图编辑器：Studio 已有地图页）。
func _on_row_gui_input(event: InputEvent, index: int) -> void:
	if not (event is InputEventMouseButton):
		return
	var mouse: InputEventMouseButton = event
	if mouse.double_click and mouse.button_index == MOUSE_BUTTON_LEFT:
		var rows: Array = core.level_rows()
		if index >= 0 and index < rows.size():
			_set_status("地图文件：%s" % str((rows[index] as Dictionary).get("path", "")))


func _on_add_pressed() -> void:
	if _file_dialog == null:
		return
	DirAccess.make_dir_recursive_absolute(_project_dir)
	_file_dialog.current_dir = ProjectSettings.globalize_path(_project_dir)
	_file_dialog.popup_centered()


func _on_file_selected(path: String) -> void:
	add_level(path)


func _on_meta_changed(_text: String) -> void:
	_sync_meta()
	_refresh_summary()


## 关卡行缩略图：按「路径 + 尺寸」缓存，刷新列表（排序/增删）不重复渲染。
## 渲染很便宜（抽样绘制），但列表刷新频繁，缓存能避免每次重建都重绘所有图。
var _thumb_cache: Dictionary = {}


func _level_thumbnail(row: Dictionary) -> Texture2D:
	var path: String = str(row.get("path", ""))
	var key: String = "%s|%dx%d" % [path, int(row.get("w", 0)), int(row.get("h", 0))]
	if _thumb_cache.has(key):
		return _thumb_cache[key]
	var loaded: Dictionary = MAP_DOC.load_file(path)
	var texture: Texture2D = null
	if bool(loaded.get("ok", false)):
		var image: Image = MAP_THUMBNAIL.render(loaded["doc"], {
			"max_w": THUMB_SIZE.x,
			"max_h": THUMB_SIZE.y,
			"max_cells": 2048,
		})
		if not image.is_empty():
			texture = ImageTexture.create_from_image(image)
	_thumb_cache[key] = texture
	return texture


## 清空缩略图缓存：地图文件在外部改过时由调用方决定何时丢弃。
func clear_thumbnail_cache() -> void:
	_thumb_cache.clear()


## 界面 → 模型。战役 ID 只认合法标识符；非法值原样留在输入框里等作者改。
func _sync_meta() -> void:
	core.campaign_name = meta_field("campaign_name")
	core.campaign_description = description_edit.text.strip_edges() if description_edit != null else ""
	var local: String = meta_field("campaign_local")
	if not local.is_empty():
		core.campaign_local = local


## 模型 → 界面（只填空字段，不覆盖作者已输入的内容）。
func _sync_meta_fields() -> void:
	if meta_field("campaign_name").is_empty() and not core.campaign_name.is_empty():
		set_meta_field("campaign_name", core.campaign_name)
	if meta_field("campaign_local").is_empty() and not core.campaign_local.is_empty():
		set_meta_field("campaign_local", core.campaign_local)
	if meta_field("version").is_empty():
		set_meta_field("version", "1.0.0")
	if meta_field("author").is_empty():
		set_meta_field("author", "匿名作者")
	if description_edit != null and description_edit.text.is_empty() and not core.campaign_description.is_empty():
		description_edit.text = core.campaign_description


func _refresh_summary() -> void:
	if summary_label == null:
		return
	var rows: Array = core.level_rows()
	if rows.is_empty():
		summary_label.text = "0 关 · 还没有可发布内容"
		return
	var first: Dictionary = rows[0]
	var last: Dictionary = rows[rows.size() - 1]
	summary_label.text = "%d 关 · %s → %s · 模组 %s" % [
		rows.size(), str(first.get("local_id", "")), str(last.get("local_id", "")),
		core.mod_id if not core.mod_id.is_empty() else "（未定）",
	]


func _show_publish_text(result: Dictionary) -> void:
	if status_label == null:
		return
	var lines: Array[String] = []
	if bool(result.get("ok", false)):
		lines.append("发布成功。")
		lines.append("包文件：%s" % str(result.get("zip_path", "")))
		var install: Dictionary = result.get("install", {})
		lines.append("安装目录：%s" % str(install.get("dir", "")))
		lines.append("重启游戏后，战役选择里会出现《%s》。" % str(core.campaign_name))
	else:
		lines.append("发布失败：")
		for item: Variant in result.get("errors", []):
			if item is Dictionary:
				lines.append("· %s %s" % [str((item as Dictionary).get("path", "")),
					str((item as Dictionary).get("message", ""))])
			else:
				lines.append("· %s" % str(item))
		## 只是「末关打不通」而不是数据坏：明确告诉作者可以用草稿方式发布。
		if _only_completion_blocked(result):
			lines.append("")
			lines.append("这是「末关没有可打通的出口」造成的阻断，不是数据错误。")
			lines.append("只想先试玩可以点「作为草稿发布」；要正式发布，请给末关加上指向其他地图的传送点。")
	for warning: Variant in result.get("warnings", []):
		lines.append("提示：%s" % str(warning))
	status_label.text = "\n".join(lines)


## 校验结果展示：完成性优先，其次错误/警告。
func _show_validate_text(result: Dictionary) -> void:
	if status_label == null:
		return
	var lines: Array[String] = []
	var completion: Dictionary = result.get("completion", {})
	lines.append(_completion_line(completion))
	for item: Variant in completion.get("errors", []):
		if item is Dictionary:
			lines.append("· %s" % str((item as Dictionary).get("message", "")))
	for item2: Variant in result.get("errors", []):
		if item2 is Dictionary:
			lines.append("· %s %s" % [str((item2 as Dictionary).get("path", "")),
				str((item2 as Dictionary).get("message", ""))])
	for warning: Variant in result.get("warnings", []):
		lines.append("提示：%s" % str(warning))
	status_label.text = "\n".join(lines)


func _completion_line(completion: Dictionary) -> String:
	if completion.is_empty():
		return "末关完成性：未知"
	match str(completion.get("kind", "")):
		"ok":
			return "末关完成性：可打通（出口 %s，从出生点可达）" % str(completion.get("exit_eid", ""))
		"unreachable":
			return "末关完成性：✗ 不可打通（正式发布会被阻断）"
		_:
			return "末关完成性：✗ 没有关卡"


## 发布失败是否**只因**末关完成性（用于区分数据错误与可放行的草稿）。
func _only_completion_blocked(result: Dictionary) -> bool:
	var completion: Dictionary = result.get("completion", {})
	if completion.is_empty() or bool(completion.get("complete", true)):
		return false
	var errors: Array = result.get("errors", [])
	if errors.size() != (completion.get("errors", []) as Array).size():
		return false
	return true


func _join_errors(result: Dictionary) -> String:
	var parts: Array[String] = []
	for item: Variant in result.get("errors", []):
		if item is Dictionary:
			parts.append("%s：%s" % [str((item as Dictionary).get("path", "")),
				str((item as Dictionary).get("message", ""))])
		else:
			parts.append(str(item))
	return "；".join(parts)


func _set_status(text: String) -> void:
	if status_label != null:
		status_label.text = text


func _has_path(path: String) -> bool:
	for level_value: Variant in core.levels:
		if str((level_value as Dictionary).get("path", "")) == path:
			return true
	return false
