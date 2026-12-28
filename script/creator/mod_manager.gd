extends Control

## 工坊模组管理页（启用 / 停用 / 卸载）
## ── 架构定位 ──
## 系统：创作工坊 / UI ｜ 层：模组管理外壳（Control）
## 职责：把 `ModStore` 的已安装版本与 active/pending 状态摊成一张列表，让玩家决定
##       下一次启动加载哪些模组、删除哪些不再需要的版本。
## 依赖：mod/mod_store.gd、mod/mod_bootstrap.gd。
## 约束：
##   - 只改 pending，不碰 active：运行中的模组进程内不卸载、不热插拔，改完必须重启生效。
##   - 卸载被 active/pending 引用的版本一律拒绝（先停用并重启），避免删掉正在读的目录。
##   - 不重新校验包内容：是否可用以 `ModStore.verify_installed()` 为准，UI 不自己算哈希。
##   - 门禁可直接用 `state_rows()` / `last_action()` 断言，不依赖按钮文案。
## 调用方：
##   scene/creator/mod_manager.tscn（根 Control）
##   tools/mod_manager_check.gd

const MOD_STORE = preload("res://script/mod/mod_store.gd")
const MOD_BOOTSTRAP = preload("res://script/mod/mod_bootstrap.gd")
const CREATOR_UI = preload("res://script/creator/creator_ui.gd")

## 状态键 → 展示文案。`state_rows()` 暴露键，门禁断言键而不是中文文案。
const STATE_LABELS := {
	"active": "已启用",
	"pending_enable": "待启用（重启后）",
	"pending_disable": "待停用（重启后）",
	"disabled": "已停用",
	"broken": "不可用",
}

var store: RefCounted = null
var list_box: VBoxContainer = null
var status_label: Label = null
var process_label: Label = null
var restart_label: Label = null
var _rows: Array = []
var _row_actions: Array = []
var _last_action: Dictionary = {}
var _creator_ui: RefCounted = CREATOR_UI.new()


func _ready() -> void:
	_creator_ui.install(self)
	if store == null:
		store = MOD_STORE.new()
	_build_ui()
	_creator_ui.bind_responsive(self, _apply_responsive_layout)
	refresh()


func _apply_responsive_layout() -> void:
	var width: float = _creator_ui.viewport_size(self).x
	var margin := 12 if width <= 1280.0 else 24
	for node in get_children():
		if node is MarginContainer:
			for side in ["left", "right", "top", "bottom"]:
				node.add_theme_constant_override("margin_" + side, margin)


## 门禁入口：换一个临时的模组根目录，不触碰玩家真实目录。
func setup(root_path: String) -> void:
	store = MOD_STORE.new(root_path)
	if list_box != null:
		refresh()


## 逻辑列表：每项 {id, version, sha256, dir, name, author, state, state_key, enabled_next,
##   active, pending}。`ok == false` 的安装项也会列出来（state_key = broken）。
func state_rows() -> Array:
	return _rows.duplicate(true)


func last_action() -> Dictionary:
	return _last_action.duplicate(true)


func row_count() -> int:
	return _rows.size()


# ── 动作 ──────────────────────────────────────────────

## 启用/停用第 index 行（下一次启动生效）。返回 {ok, enabled, errors}。
func toggle_mod(index: int) -> Dictionary:
	if index < 0 or index >= _rows.size():
		return _fail("行号越界")
	var row: Dictionary = _rows[index]
	var enabled_next: bool = bool(row.get("enabled_next", false))
	var result: Dictionary = store.call("set_mod_enabled", str(row["id"]), str(row["version"]),
		str(row["sha256"]), not enabled_next)
	if not bool(result.get("ok", false)):
		return _fail(_join(result.get("errors", [])))
	_last_action = {
		"action": "disable" if enabled_next else "enable",
		"id": str(row["id"]),
		"version": str(row["version"]),
		"ok": true,
	}
	refresh()
	_set_status("%s：%s %s（重启游戏后生效）" % [
		"已停用" if enabled_next else "已启用", str(row["id"]), str(row["version"])])
	return {"ok": true, "enabled": not enabled_next, "errors": []}


## 卸载第 index 行。被 active/pending 引用时拒绝并给出原因。
func uninstall_mod(index: int) -> Dictionary:
	if index < 0 or index >= _rows.size():
		return _fail("行号越界")
	var row: Dictionary = _rows[index]
	var result: Dictionary = store.call("uninstall", str(row["id"]), str(row["version"]), str(row["sha256"]))
	if not bool(result.get("ok", false)):
		return _fail(_join(result.get("errors", [])))
	_last_action = {
		"action": "uninstall",
		"id": str(row["id"]),
		"version": str(row["version"]),
		"ok": true,
	}
	refresh()
	_set_status("已卸载：%s %s" % [str(row["id"]), str(row["version"])])
	return {"ok": true, "errors": []}


func refresh() -> void:
	if store == null:
		return
	var loaded: Dictionary = store.call("load_state")
	var corrupt: bool = bool(loaded.get("corrupted", false))
	var state: Dictionary = loaded.get("state", {})
	var active: Dictionary = _index_slot(state.get("active", {}))
	var pending: Dictionary = _index_slot(state.get("pending", {}))

	_rows.clear()
	for item_value: Variant in store.call("scan_installed"):
		var item: Dictionary = item_value
		var id: String = str(item.get("id", ""))
		var version: String = str(item.get("version", ""))
		var sha: String = str(item.get("sha256", ""))
		var manifest: Dictionary = item.get("manifest", {})
		var key: String = "%s|%s|%s" % [id, version, sha]
		var row: Dictionary = {
			"id": id,
			"version": version,
			"sha256": sha,
			"dir": str(item.get("dir", "")),
			"name": str(manifest.get("name", id)),
			"author": str(manifest.get("author", "")),
			"ok": bool(item.get("ok", false)),
			"errors": item.get("errors", []),
			"active": active.has(key),
			"pending": pending.has(key),
			"enabled_next": pending.has(key),
			"state_key": "",
			"state": "",
		}
		row["state_key"] = _row_state_key(row, active, pending)
		row["state"] = str(STATE_LABELS.get(str(row["state_key"]), ""))
		_rows.append(row)

	if corrupt:
		_set_status("模组状态文件损坏：%s" % _join(loaded.get("errors", [])))
	else:
		_set_status("共 %d 个已安装版本 · 改动需重启游戏后生效" % _rows.size())
	_rebuild_list()
	_refresh_process_line()


func _row_state_key(row: Dictionary, active: Dictionary, pending: Dictionary) -> String:
	if not bool(row.get("ok", false)):
		return "broken"
	var key: String = "%s|%s|%s" % [str(row["id"]), str(row["version"]), str(row["sha256"])]
	if pending.has(key):
		return "active" if active.has(key) else "pending_enable"
	if active.has(key):
		return "pending_disable"
	## 同一模组被另一个版本替换时，这一行下次启动就是"不再加载"，按停用展示即可。
	return "disabled"


func _index_slot(slot: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for mod_value: Variant in slot.get("mods", []):
		var mod: Dictionary = mod_value
		out["%s|%s|%s" % [str(mod.get("id", "")), str(mod.get("version", "")), str(mod.get("sha256", ""))]] = true
	return out


# ── UI ───────────────────────────────────────────────

func _build_ui() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side: String in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 24)
	add_child(margin)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	margin.add_child(box)

	var title := Label.new()
	title.text = "模组管理"
	box.add_child(title)

	process_label = Label.new()
	process_label.name = "ProcessState"
	process_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(process_label)

	restart_label = Label.new()
	restart_label.text = "启用 / 停用只写「下次启动」配置：改完请重启游戏，本次运行不受影响。"
	restart_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(restart_label)

	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 8)
	var refresh_button := Button.new()
	refresh_button.text = "刷新"
	refresh_button.pressed.connect(refresh)
	actions.add_child(refresh_button)
	var open_button := Button.new()
	open_button.text = "打开模组目录"
	open_button.pressed.connect(_open_mod_dir)
	actions.add_child(open_button)
	box.add_child(actions)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(scroll)
	list_box = VBoxContainer.new()
	list_box.name = "ModList"
	list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list_box.add_theme_constant_override("separation", 6)
	scroll.add_child(list_box)

	status_label = Label.new()
	status_label.name = "Status"
	status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(status_label)


func _rebuild_list() -> void:
	if list_box == null:
		return
	for child: Node in list_box.get_children():
		list_box.remove_child(child)
		child.queue_free()
	_row_actions.clear()
	if _rows.is_empty():
		var empty := Label.new()
		empty.text = "还没有安装任何模组。用地图编辑器的「发布…」打包一个，或把 ZIP 放到模组目录后重启。"
		empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		list_box.add_child(empty)
		return
	for index: int in _rows.size():
		list_box.add_child(_build_row(index, _rows[index]))


func _build_row(index: int, row: Dictionary) -> Control:
	var panel := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.07, 0.08, 0.10, 0.85)
	style.border_color = Color(0.2, 0.22, 0.26)
	style.set_border_width_all(1)
	style.content_margin_left = 10
	style.content_margin_right = 10
	style.content_margin_top = 6
	style.content_margin_bottom = 6
	panel.add_theme_stylebox_override("panel", style)

	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 10)
	panel.add_child(line)

	var name_label := Label.new()
	name_label.text = "%s（%s）" % [str(row.get("name", "")), str(row.get("id", ""))]
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_label.clip_text = true
	line.add_child(name_label)

	var version_label := Label.new()
	version_label.text = "v%s" % str(row.get("version", ""))
	version_label.custom_minimum_size = Vector2(90, 0)
	line.add_child(version_label)

	var state_label := Label.new()
	state_label.text = str(row.get("state", ""))
	state_label.custom_minimum_size = Vector2(150, 0)
	state_label.add_theme_color_override("font_color", _state_color(str(row.get("state_key", ""))))
	line.add_child(state_label)

	var toggle := Button.new()
	toggle.text = "停用" if bool(row.get("enabled_next", false)) else "启用"
	toggle.custom_minimum_size = Vector2(72, 0)
	toggle.disabled = not bool(row.get("ok", false))
	toggle.pressed.connect(toggle_mod.bind(index))
	line.add_child(toggle)

	var remove := Button.new()
	remove.text = "卸载"
	remove.custom_minimum_size = Vector2(72, 0)
	## 仍被引用时按钮置灰，原因由 store 负责（UI 不复制一遍判定规则）。
	remove.disabled = bool(row.get("active", false)) or bool(row.get("pending", false))
	remove.pressed.connect(uninstall_mod.bind(index))
	line.add_child(remove)

	_row_actions.append({"toggle": toggle, "uninstall": remove})
	return panel


func _state_color(state_key: String) -> Color:
	match state_key:
		"active":
			return Color(0.55, 0.85, 0.55)
		"pending_enable", "pending_disable", "pending_replace":
			return Color(0.95, 0.80, 0.40)
		"broken":
			return Color(0.95, 0.45, 0.45)
		_:
			return Color(0.72, 0.75, 0.80)


func _refresh_process_line() -> void:
	if process_label == null:
		return
	var snapshot: Dictionary = MOD_BOOTSTRAP.snapshot()
	var state: String = str(snapshot.get("state", ""))
	if state == "SKIPPED":
		process_label.text = "本次启动：未加载模组（工具/无引导模式）"
		return
	if state == "FAILED":
		process_label.text = "本次启动：模组系统失败——%s" % _join(snapshot.get("errors", []))
		return
	var count: int = (snapshot.get("order", []) as Array).size()
	if count == 0:
		process_label.text = "本次启动：原版（未启用模组）"
	else:
		process_label.text = "本次启动：%d 个模组 · 指纹 %s" % [count, str(snapshot.get("short_fingerprint", ""))]


func _open_mod_dir() -> void:
	if store == null:
		return
	var path: String = ProjectSettings.globalize_path(str(store.call("root")))
	DirAccess.make_dir_recursive_absolute(path)
	OS.shell_open(path)


func _set_status(text: String) -> void:
	if status_label != null:
		status_label.text = text


func _fail(reason: String) -> Dictionary:
	_last_action = {"action": "", "ok": false, "errors": [reason]}
	_set_status(reason)
	return {"ok": false, "errors": [reason]}


func _join(items: Variant) -> String:
	if not (items is Array):
		return str(items)
	var parts: Array[String] = []
	for item: Variant in items:
		parts.append(str(item))
	return "；".join(parts)
