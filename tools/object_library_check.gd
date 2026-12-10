extends SceneTree

## 物体库（预设目录 + 左栏面板 + 画布拖放）验收
## 不写任何文件；只读图块目录以构造真实文档。
## 运行：Godot --headless --path <项目> --script res://tools/object_library_check.gd
##
## 覆盖：预设条目与 schema 一致性、make_entity 组装与属性覆盖、预设放进真实文档可通过校验、
##      面板行渲染与选中/拖放载荷、画布格子换算与边界判定、编辑器 set_current_object /
##      place_object / handle_object_drop（成功、越界、已有实体、未知 id）、双击放置、
##      实体工具点放带预设、以及「拖放不改场景、不写存档」源码断言。

const OBJECT_LIBRARY = preload("res://script/creator/object_library.gd")
const LIBRARY_PANEL = preload("res://script/creator/object_library_panel.gd")
const EDITOR_CANVAS = preload("res://script/creator/editor_canvas.gd")
const CORE = preload("res://script/creator/map_editor_core.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")
const EDITOR_SCENE := "res://scene/creator/map_editor.tscn"

const TEST_MOD := "author.objects"

var _checks: int = 0
var _fails: int = 0
var _tiles: Array = []


func _init() -> void:
	_run.call_deferred()


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
	print("[%s] %s" % ["PASS" if ok else "FAIL", label])


func _run() -> void:
	await process_frame
	TILE_CATALOG.clear_cache()
	var catalog: Dictionary = TILE_CATALOG.load_catalog()
	_check(not catalog.is_empty(), "工具：图块目录可加载")
	if catalog.is_empty():
		_finish()
		return
	_tiles = TILE_CATALOG.filter_tiles()
	_check(_tiles.size() > 0, "工具：目录有可放置图块")

	_test_catalog()
	_test_make_entity()
	_test_presets_validate()
	await _test_panel()
	await _test_canvas()
	await _test_editor()
	_test_source_contract()
	_finish()


func _finish() -> void:
	print("OBJECT_LIBRARY_CHECK: %d checks / %d failed" % [_checks, _fails])
	quit(0 if _fails == 0 else 1)


# ═══════════════════════════════════════ 预设目录

func _test_catalog() -> void:
	var entries: Array = OBJECT_LIBRARY.entries()
	_check(entries.size() >= 4, "目录：至少四条预设")
	var ids: Array = OBJECT_LIBRARY.ids()
	var unique: Dictionary = {}
	for id: Variant in ids:
		unique[str(id)] = true
	_check(unique.size() == ids.size(), "目录：条目 id 唯一")
	_check(OBJECT_LIBRARY.has("spawn.common"), "目录：has 命中")
	_check(not OBJECT_LIBRARY.has("spawn.nope"), "目录：has 未命中")
	_check(OBJECT_LIBRARY.entry("spawn.nope").is_empty(), "目录：未知 id 返回空字典")
	_check(OBJECT_LIBRARY.type_of("spawn.common") == "spawn_zone", "目录：条目带实体类型")
	_check(OBJECT_LIBRARY.type_of("nope").is_empty(), "目录：未知 id 类型为空")
	_check(not OBJECT_LIBRARY.label_of("spawn.common").is_empty(), "目录：条目有名称")
	_check(not OBJECT_LIBRARY.hint_of("teleport.interact").is_empty(), "目录：条目有说明")

	var all_types_known: bool = true
	var all_props_known: bool = true
	var all_labels: bool = true
	for item: Variant in entries:
		var row: Dictionary = item
		var type: String = str(row.get("type", ""))
		if not MAP_DOC.ENTITY_SCHEMAS.has(type):
			all_types_known = false
			continue
		var schema: Dictionary = MAP_DOC.ENTITY_SCHEMAS[type]
		for key: Variant in (row.get("props", {}) as Dictionary).keys():
			if not schema.has(str(key)):
				all_props_known = false
		if str(row.get("label", "")).is_empty() or str(row.get("id", "")).is_empty():
			all_labels = false
	_check(all_types_known, "目录：所有条目类型都在 ENTITY_SCHEMAS 里")
	_check(all_props_known, "目录：预设属性都在该类型 schema 里")
	_check(all_labels, "目录：条目都有 id 与名称")

	var sanitized: Dictionary = OBJECT_LIBRARY.sanitized_props("spawn.ambient")
	_check(sanitized.size() == 5, "目录：sanitized 保留全部合法属性")
	_check(int(sanitized.get("max_spawns", 0)) == 4, "目录：sanitized 保留数值")
	_check(OBJECT_LIBRARY.sanitized_props("nope").is_empty(), "目录：未知条目 sanitized 为空")

	var teleports: Array = OBJECT_LIBRARY.ids_of_type("teleport")
	_check(teleports.size() == 2, "目录：按类型取到两条传送点")
	_check(OBJECT_LIBRARY.ids_of_type("nope").is_empty(), "目录：未知类型无条目")
	_check(OBJECT_LIBRARY.ids_of_type("spawn_zone").size() == entries.size() - 2, "目录：刷怪区条目数与总数对得上")


func _test_make_entity() -> void:
	var entity: Dictionary = OBJECT_LIBRARY.make_entity("spawn.special", 3, 5, "zone_x")
	_check(str(entity.get("eid", "")) == "zone_x", "组装：eid 用调用方给的")
	_check(str(entity.get("type", "")) == "spawn_zone", "组装：类型来自条目")
	_check(int(entity.get("x", -1)) == 3 and int(entity.get("y", -1)) == 5, "组装：坐标原样带入")
	_check(str(entity.get("parent", "")) == "actors", "组装：父容器固定 actors")
	var props: Dictionary = entity.get("props", {})
	_check(int(props.get("zone_type", -1)) == 1, "组装：预设覆盖默认属性")
	_check(bool(props.get("enabled", false)), "组装：未覆盖的属性取 schema 默认")
	_check(props.has("zone_size") and props.has("ambient_budget"), "组装：全量 schema 属性都在")

	var ambient: Dictionary = OBJECT_LIBRARY.make_entity("spawn.ambient", 0, 0, "e")
	var aprops: Dictionary = ambient.get("props", {})
	_check(int(aprops.get("max_spawns", 0)) == 4, "组装：氛围预设改上限")
	_check(is_equal_approx(float(aprops.get("ambient_spawn_interval_min", 0.0)), 8.0), "组装：氛围预设改最小间隔")

	var tp: Dictionary = OBJECT_LIBRARY.make_entity("teleport.interact", 1, 1, "t")
	var tprops: Dictionary = tp.get("props", {})
	_check(int(tprops.get("interaction_mode", -1)) == 1, "组装：传送预设改交互模式")
	_check(str(tprops.get("target_map_key", "x")).is_empty(), "组装：传送目标留给编辑器填")
	_check(OBJECT_LIBRARY.make_entity("nope", 0, 0, "e").is_empty(), "组装：未知条目返回空")

	## 副本隔离：改返回值不影响下一次组装
	props["zone_type"] = 99
	_check(int((OBJECT_LIBRARY.make_entity("spawn.special", 0, 0, "e2").get("props", {}) as Dictionary).get("zone_type", -1)) == 1,
		"组装：预设不被调用方改坏")


## 每个预设放进真实文档都要过整文档校验（否则拖放出来就是坏图）。
func _test_presets_validate() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "presets", "预设校验", 12, 10)
	var tile: Dictionary = _tiles[0]
	core.set_tile(0, 0, "ground", str(tile["tile_id"]), int(tile["revision"]))
	core.set_spawn(1, 1)
	for item: Variant in OBJECT_LIBRARY.entries():
		var id: String = str((item as Dictionary)["id"])
		var entity: Dictionary = OBJECT_LIBRARY.make_entity(id, 2, 2, "e_" + id.replace(".", "_"))
		## 传送点必填目标地图：编辑器在 _make_entity 里补，这里照同样口径补一次
		if str(entity.get("type", "")) == "teleport":
			(entity["props"] as Dictionary)["target_map_key"] = "mod://author.objects/presets"
		var added: Dictionary = core.add_entity(entity)
		_check(bool(added.get("ok", false)), "校验：预设 %s 可加入文档" % id)
	## 同一格允许叠放是核心的既有语义（eid 去重即可），这里只确认整文档仍然合法
	var checked: Dictionary = core.validate()
	_check(bool(checked.get("ok", false)), "校验：带全部预设的文档通过整文档校验")


# ═══════════════════════════════════════ 面板

func _test_panel() -> void:
	var panel: Control = LIBRARY_PANEL.new()
	root.add_child(panel)
	panel.call("setup")
	panel.call("setup")
	await process_frame
	var ids: Array = panel.call("row_ids")
	_check(ids.size() == OBJECT_LIBRARY.entries().size(), "面板：行数与条目数一致（重复 setup 不翻倍）")
	_check(ids == OBJECT_LIBRARY.ids(), "面板：行顺序与目录一致")
	_check(panel.call("row_for", "spawn.common") != null, "面板：按 id 取到行")
	_check(panel.call("row_for", "nope") == null, "面板：未知 id 无行")

	panel.call("set_selected", "spawn.special")
	_check(str(panel.call("selected_id")) == "spawn.special", "面板：可选中条目")
	var row: Button = panel.call("row_for", "spawn.special")
	_check(row.button_pressed, "面板：选中行处于按下态")
	var other: Button = panel.call("row_for", "spawn.common")
	_check(not other.button_pressed, "面板：其余行未按下")

	var got: Array = []
	panel.connect("object_selected", func(object_id: String) -> void: got.append(object_id))
	other.pressed.emit()
	_check(got.size() == 1 and str(got[0]) == "spawn.common", "面板：单击发出 object_selected")
	_check(str(panel.call("selected_id")) == "spawn.common", "面板：单击后选中随之切换")
	_check(not str(panel.call("selected_hint")).is_empty(), "面板：选中后显示说明")

	## 载荷形状走静态定义（面板与画布共用同一份）；不在此处真起拖拽
	## —— 非拖拽状态下调 `_get_drag_data()` 会触发引擎 set_drag_preview 断言。
	_check(other.has_method("_get_drag_data"), "面板：行实现了拖放入口")
	var payload: Dictionary = LIBRARY_PANEL.drag_payload("spawn.common")
	_check(str(payload.get("l3d_object", "")) == "spawn.common", "面板：载荷带条目 id")
	_check(str(payload.get("from", "")) == "object_library", "面板：载荷标明来源")
	_check(LIBRARY_PANEL.is_object_payload(payload), "面板：载荷识别通过")
	_check(not LIBRARY_PANEL.is_object_payload("text"), "面板：非字典载荷不识别")
	_check(not LIBRARY_PANEL.is_object_payload({"x": 1}), "面板：缺键载荷不识别")
	_check(LIBRARY_PANEL.drag_payload("a.b") == {"l3d_object": "a.b", "from": "object_library"}, "面板：载荷构造与定义同形")

	panel.queue_free()
	await process_frame


# ═══════════════════════════════════════ 画布

func _test_canvas() -> void:
	var canvas: Control = EDITOR_CANVAS.new()
	root.add_child(canvas)
	canvas.call("set_cell_size", 32.0)
	canvas.call("set_grid", Vector2i(4, 3))
	await process_frame

	_check(canvas.call("cell_at", Vector2(0, 0)) == Vector2i(0, 0), "画布：左上角为 (0,0)")
	_check(canvas.call("cell_at", Vector2(31, 31)) == Vector2i(0, 0), "画布：格内右下仍属本格")
	_check(canvas.call("cell_at", Vector2(32, 0)) == Vector2i(1, 0), "画布：跨格进位")
	_check(canvas.call("cell_at", Vector2(95, 63)) == Vector2i(2, 1), "画布：多格换算正确")
	canvas.call("set_cell_size", 64.0)
	_check(canvas.call("cell_at", Vector2(70, 10)) == Vector2i(1, 0), "画布：缩放后按新格宽换算")
	canvas.call("set_cell_size", 32.0)

	_check(bool(canvas.call("in_bounds", Vector2i(0, 0))), "画布：左上在图内")
	_check(bool(canvas.call("in_bounds", Vector2i(3, 2))), "画布：右下在图内")
	_check(not bool(canvas.call("in_bounds", Vector2i(4, 0))), "画布：越右界不算在图内")
	_check(not bool(canvas.call("in_bounds", Vector2i(-1, 0))), "画布：负坐标不算在图内")

	var payload: Dictionary = {"l3d_object": "spawn.common"}
	_check(bool(canvas.call("_can_drop_data", Vector2(40, 40), payload)), "画布：图内可接收拖放")
	_check(not bool(canvas.call("_can_drop_data", Vector2(400, 40), payload)), "画布：图外拒绝拖放")
	_check(not bool(canvas.call("_can_drop_data", Vector2(40, 40), "text")), "画布：非物体载荷拒绝")
	_check(not bool(canvas.call("_can_drop_data", Vector2(40, 40), {})), "画布：缺键载荷拒绝")

	var hover: Array = []
	canvas.connect("drop_hover", func(cell: Vector2i, valid: bool) -> void: hover.append([cell, valid]))
	canvas.call("_can_drop_data", Vector2(40, 40), payload)
	_check(hover.size() == 1 and bool((hover[0] as Array)[1]), "画布：悬停发出可放信号")
	canvas.call("_can_drop_data", Vector2(400, 40), payload)
	_check(hover.size() == 2 and not bool((hover[1] as Array)[1]), "画布：越界悬停标记不可放")

	var dropped: Array = []
	canvas.connect("object_dropped", func(object_id: String, cell: Vector2i) -> void: dropped.append([object_id, cell]))
	canvas.call("_drop_data", Vector2(70, 40), payload)
	_check(dropped.size() == 1, "画布：落点发出 object_dropped")
	_check(str((dropped[0] as Array)[0]) == "spawn.common", "画布：落点带条目 id")
	_check((dropped[0] as Array)[1] == Vector2i(2, 1), "画布：落点带格子坐标")
	canvas.call("_drop_data", Vector2(70, 40), {})
	_check(dropped.size() == 1, "画布：空载荷不发信号")

	canvas.queue_free()
	await process_frame


# ═══════════════════════════════════════ 编辑器集成

func _test_editor() -> void:
	var packed: PackedScene = load(EDITOR_SCENE) as PackedScene
	_check(packed != null, "编辑器：场景可加载")
	if packed == null:
		return
	var editor: Control = packed.instantiate() as Control
	root.add_child(editor)
	await process_frame
	_check(editor.object_library != null, "编辑器：左栏「物体」页已挂载")
	_check(editor.object_library.get_parent() is TabContainer, "编辑器：物体页在左栏页签里")
	var tabs: TabContainer = editor.object_library.get_parent() as TabContainer
	_check(tabs != null and tabs.get_tab_count() == 2, "编辑器：左栏两页（图块 / 物体）")
	_check(tabs != null and tabs.get_tab_title(1) == "物体", "编辑器：第二页标题为「物体」")
	_check(editor.object_library.call("row_ids").size() == OBJECT_LIBRARY.entries().size(), "编辑器：物体页行数与目录一致")
	_check(editor.object_entries().size() == OBJECT_LIBRARY.entries().size(), "编辑器：object_entries 与目录同源")

	var made: Dictionary = editor.new_map(TEST_MOD, "lib", "物体库", 12, 10)
	_check(bool(made.get("ok", false)), "编辑器：新建地图成功")

	## 选中预设 → 类型下拉同步 → 实体工具点放带预设
	var picked: Dictionary = editor.set_current_object("spawn.special")
	_check(bool(picked.get("ok", false)), "编辑器：可选中预设")
	_check(editor.current_object_id() == "spawn.special", "编辑器：记住当前预设")
	_check(editor.entity_type_option.get_item_text(editor.entity_type_option.selected) == "spawn_zone",
		"编辑器：选中预设后类型下拉跟着走")
	editor.set_tool("entity")
	editor.handle_cell_press(Vector2i(4, 4), MOUSE_BUTTON_LEFT, true)
	var placed: Dictionary = editor.core.entity_at(4, 4)
	_check(not placed.is_empty(), "编辑器：双击空白放置实体")
	_check(int((placed.get("props", {}) as Dictionary).get("zone_type", -1)) == 1, "编辑器：点放带上预设属性")

	## 拖放：成功 / 已有实体 / 越界 / 未知
	var dropped: Dictionary = editor.handle_object_drop("teleport.local", Vector2i(7, 6))
	_check(bool(dropped.get("ok", false)), "拖放：空格放置成功")
	var tp: Dictionary = editor.core.entity_at(7, 6)
	_check(str(tp.get("type", "")) == "teleport", "拖放：落的是预设类型")
	_check(int((tp.get("props", {}) as Dictionary).get("interaction_mode", -1)) == 0, "拖放：落的是预设属性")
	_check(editor.current_object_id() == "teleport.local", "拖放：拖入后当前预设随之切换")
	var before: int = editor.core.entities().size()
	var taken: Dictionary = editor.handle_object_drop("spawn.common", Vector2i(7, 6))
	_check(not bool(taken.get("ok", true)), "拖放：已有实体的格子被拒绝")
	_check(editor.core.entities().size() == before, "拖放：被拒绝时不加实体")
	_check(str(editor.selected_entity().get("eid", "")) == str(tp.get("eid", "")), "拖放：撞到已有实体时选中它")
	_check(not bool(editor.handle_object_drop("spawn.common", Vector2i(99, 0)).get("ok", true)), "拖放：越界被拒绝")
	_check(not bool(editor.handle_object_drop("spawn.common", Vector2i(-1, 0)).get("ok", true)), "拖放：负坐标被拒绝")
	_check(not bool(editor.handle_object_drop("nope.nope", Vector2i(1, 1)).get("ok", true)), "拖放：未知物体被拒绝")
	_check(editor.core.entities().size() == before, "拖放：各类拒绝都不脏实体表")

	## 撤销：拖放出来的实体可撤回
	editor.core.undo()
	_check(editor.core.entity_at(7, 6).is_empty(), "拖放：撤销可回退实体")

	## 双击条目：落在悬停格；没有悬停时落地图中心
	editor.handle_object_drop("spawn.mixed", Vector2i(2, 2))
	editor._hover = Vector2i(9, 8)
	editor.call("_on_object_activated", "spawn.ambient")
	_check(not editor.core.entity_at(9, 8).is_empty(), "双击：放在悬停格")
	editor._hover = Vector2i(-1, -1)
	editor.call("_on_object_activated", "spawn.common")
	_check(not editor.core.entity_at(6, 5).is_empty(), "双击：没有有效悬停时落地图中心")

	## 手动改类型下拉会清掉预设（避免「选传送点却套刷怪区预设」）
	editor.set_current_object("spawn.ambient")
	editor.call("_on_entity_type_selected", 1)
	_check(editor.current_object_id().is_empty(), "编辑器：手动换类型清掉预设")
	_check(int((editor.call("_make_entity", "spawn_zone", 0, 0).get("props", {}) as Dictionary).get("max_spawns", -1)) == 5,
		"编辑器：清掉预设后回到 schema 默认")

	## 面板单击 → 编辑器同步当前预设
	var row: Button = editor.object_library.call("row_for", "teleport.interact")
	_check(row != null, "编辑器：能拿到物体页的行")
	if row != null:
		row.pressed.emit()
		_check(editor.current_object_id() == "teleport.interact", "编辑器：点物体页同步当前预设")

	## 拖放不改地图尺寸与图层内容
	_check(editor.core.width == 12 and editor.core.height == 10, "编辑器：拖放不改地图尺寸")

	## 接线：画布信号直达编辑器（真实 signal 路径，不是直接调函数）
	editor.canvas.emit_signal("object_dropped", "spawn.common", Vector2i(10, 1))
	_check(not editor.core.entity_at(10, 1).is_empty(), "接线：画布拖放信号直达编辑器")
	editor.canvas.emit_signal("drop_hover", Vector2i(0, 0), true)
	_check(editor.status_label.text.contains("可放"), "接线：悬停提示写进状态栏")
	editor.canvas.emit_signal("drop_hover", Vector2i(0, 0), false)
	_check(editor.status_label.text.contains("不能放"), "接线：图外悬停提示不可放")

	editor.queue_free()
	await process_frame


# ═══════════════════════════════════════ 源码契约

func _test_source_contract() -> void:
	var editor_src: String = _read("res://script/creator/map_editor.gd")
	_check(editor_src.contains("object_library_panel.gd"), "源码：编辑器引用物体库面板")
	_check(editor_src.contains("editor_canvas.gd"), "源码：编辑器引用画布控件")
	_check(editor_src.contains("handle_object_drop"), "源码：编辑器有拖放入口")
	_check(not editor_src.contains("change_scene_to"), "源码：编辑器不跳场景")
	_check(not editor_src.contains("user://saves"), "源码：编辑器不碰玩家存档")

	var canvas_src: String = _read("res://script/creator/editor_canvas.gd")
	_check(canvas_src.contains("_can_drop_data") and canvas_src.contains("_drop_data"), "源码：画布实现拖放虚函数")
	_check(not canvas_src.contains("core."), "源码：画布不直接改核心模型")

	var library_src: String = _read("res://script/creator/object_library.gd")
	_check(library_src.contains("ENTITY_SCHEMAS"), "源码：预设目录以 schema 为白名单")
	_check(not library_src.contains("FileAccess"), "源码：预设目录不碰文件系统")


func _read(path: String) -> String:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var text: String = file.get_as_text()
	file.close()
	return text
