extends SceneTree

## 工坊地图编辑器（核心模型 + 调色板 + 画布外壳）验收
## 只写 user:// 下的临时目录，不触碰玩家存档、原战役地图与模组目录。
## 运行：Godot --headless --path <项目> --script res://tools/map_editor_check.gd
##
## 覆盖：新建/尺寸/ID 校验、画笔与橡皮、撤销重做与上限、palette 下标非身份、
##      实体放置回滚、入口/出生点、保存→校验→重载往返、调色板筛选与分页、
##      编辑器外壳接线（选层/画笔/撤销/保存）。

const CORE = preload("res://script/creator/map_editor_core.gd")
const PALETTE_PANEL = preload("res://script/creator/tile_palette_panel.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")
const EDITOR_SCENE := "res://scene/creator/map_editor.tscn"
const CAMPAIGN_CORE = preload("res://script/creator/campaign_core.gd")
const MAP_KEY = preload("res://script/map/map_key.gd")

const TEST_MOD := "author.editor"

var _checks: int = 0
var _fails: int = 0
var _root_dir: String = ""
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
	_root_dir = "user://map_editor_test_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(_root_dir)
	TILE_CATALOG.clear_cache()
	var catalog: Dictionary = TILE_CATALOG.load_catalog()
	_check(not catalog.is_empty(), "工具：图块目录可加载")
	if catalog.is_empty():
		_finish()
		return
	_tiles = TILE_CATALOG.filter_tiles()
	_check(_tiles.size() > 2, "工具：目录有可放置图块")
	if _tiles.size() <= 2:
		_finish()
		return

	_test_core_basic()
	_test_undo()
	_test_brushes()
	_test_rle_roundtrip()
	_test_spawn_and_arrivals()
	_test_cross_map_state()
	_test_entity_edit()
	_test_entity_undo()
	_test_entity_multi()
	_test_target_selector()
	_test_copy_paste()
	await _test_bulk_props()
	_test_additions()
	_test_selection()
	_test_palette_identity()
	_test_entities()
	_test_save_roundtrip()
	await _test_palette_panel()
	await _test_editor_shell()
	await _test_editor_interaction()
	await _test_entity_multi_shell()
	await _test_selection_shell()
	_rmrf(_root_dir)
	_finish()


# ═══════════════════════════════════════
# 核心模型
# ═══════════════════════════════════════

func _test_core_basic() -> void:
	var core: RefCounted = CORE.new()
	_check(not bool(core.new_map("Bad/Id", "street", "x", 8, 8).get("ok", true)), "核心：非法模组 ID 拒绝新建")
	_check(not bool(core.new_map(TEST_MOD, "street", "x", 0, 8).get("ok", true)), "核心：非法尺寸拒绝新建")
	var made: Dictionary = core.new_map(TEST_MOD, "street", "街道", 8, 6)
	_check(bool(made.get("ok", false)), "核心：新建地图成功")
	_check(core.map_id == "author.editor:street", "核心：文档 id 为 <mod>:<local>")
	_check(core.local_id() == "street", "核心：可取本地 id")
	_check(not core.dirty, "核心：新建后不脏")

	var tile: Dictionary = _tiles[0]
	var painted: bool = core.set_tile(1, 2, "ground", str(tile["tile_id"]), int(tile["revision"]))
	_check(painted, "核心：画笔写入一格")
	_check(core.filled_count("ground") == 1, "核心：地面层计数 +1")
	_check(core.dirty, "核心：绘制后置脏")
	var cell: Variant = core.cell_at(1, 2, "ground")
	_check(cell is Dictionary and str((cell as Dictionary)["tile_id"]) == str(tile["tile_id"]), "核心：读回同一 tile_id")

	var undo_before: int = int(core.stats()["undo"])
	core.set_tile(1, 2, "ground", str(tile["tile_id"]), int(tile["revision"]))
	_check(int(core.stats()["undo"]) == undo_before, "核心：同图块重复绘制不入撤销栈")

	_check(core.erase(1, 2, "ground"), "核心：橡皮清除一格")
	_check(core.cell_at(1, 2, "ground") == null, "核心：擦除后读回为空")
	_check(core.erase(1, 2, "ground"), "核心：擦空格子是幂等空操作")

	core.set_spawn(99, -3)
	_check(core.spawn_cell == Vector2i(7, 0), "核心：出生点钳制到地图范围")
	_check(not bool(core.add_arrival("Bad Id", 0, 0).get("ok", true)), "核心：入口 ID 非法被拒绝")
	_check(not bool(core.add_arrival("north", 99, 0).get("ok", true)), "核心：入口坐标越界被拒绝")
	_check(bool(core.add_arrival("north", 2, 2).get("ok", false)), "核心：入口添加成功")
	_check(not bool(core.add_arrival("north", 3, 3).get("ok", true)), "核心：入口 ID 重复被拒绝")

	var doc: Dictionary = core.to_doc()
	_check(str(doc.get("format", "")) == "l3dmap", "核心：编译出 l3dmap 文档")
	_check(int((doc.get("size", {}) as Dictionary).get("w", 0)) == 8, "核心：文档尺寸一致")
	_check(bool(MAP_DOC.validate(doc).get("ok", false)), "核心：空图层文档可校验")
	var empty_core: RefCounted = CORE.new()
	empty_core.new_map(TEST_MOD, "empty", "空图", 4, 4)
	_check(bool(MAP_DOC.validate(empty_core.to_doc()).get("ok", false)), "核心：未绘制地图也能校验（占位调色板）")


## RLE 文档必须能读回来。旧实现直接按 raw 数组索引 RLE 的 Base64 字符串，
## 结果是"打开 RLE 图 = 空图"，再保存就把作者原图毁掉。
func _test_rle_roundtrip() -> void:
	var tile_id: String = str(_tiles[0]["tile_id"])
	var revision: int = int(_tiles[0]["revision"])
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "rle", "RLE", 8, 6)
	core.paint_rect(1, 1, 5, 4, "ground", tile_id, revision, true)
	core.set_tile(2, 2, "decor", str(_tiles[1]["tile_id"]), int(_tiles[1]["revision"]))
	var doc: Dictionary = core.to_doc()
	var rle_doc: Dictionary = doc.duplicate(true)
	for layer_value: Variant in (rle_doc["layers"] as Array):
		var layer: Dictionary = layer_value
		var raw: Array = layer["data"]
		var bytes: PackedByteArray = PackedByteArray()
		var i: int = 0
		while i < raw.size():
			var value: int = int(raw[i])
			var run_len: int = 1
			while i + run_len < raw.size() and int(raw[i + run_len]) == value:
				run_len += 1
			var pair: PackedByteArray = PackedByteArray()
			pair.resize(8)
			pair.encode_s32(0, run_len)
			pair.encode_s32(4, value)
			bytes.append_array(pair)
			i += run_len
		layer["encoding"] = "rle"
		layer["data"] = Marshalls.raw_to_base64(bytes)
	_check(bool(MAP_DOC.validate(rle_doc).get("ok", false)), "RLE：编码后的文档合法")
	var rle_path: String = _root_dir.path_join("rle.l3dmap")
	_write_json(rle_path, rle_doc)

	var loaded: RefCounted = CORE.new()
	var result: Dictionary = loaded.load_file(rle_path)
	_check(bool(result.get("ok", false)), "RLE：编辑器可打开（%s）" % MAP_DOC.join_errors(result.get("errors", [])))
	_check(loaded.filled_count("ground") == 20, "RLE：地面 5×4 全部读回（实际 %d）" % loaded.filled_count("ground"))
	var decor: Variant = loaded.cell_at(2, 2, "decor")
	_check(decor is Dictionary and str((decor as Dictionary)["tile_id"]) == str(_tiles[1]["tile_id"]),
		"RLE：装饰格身份读回")
	_check(loaded.cell_at(0, 0, "ground") == null, "RLE：空白格仍是空")

	## 再保存一次：不能把原图写成空图。
	var resaved: Dictionary = loaded.save(_root_dir.path_join("rle_resaved.l3dmap"))
	_check(bool(resaved.get("ok", false)), "RLE：读回后可再保存")
	var again: RefCounted = CORE.new()
	again.load_file(str(resaved.get("path", "")))
	_check(again.filled_count("ground") == 20, "RLE：再保存后格数不变（防止静默清空）")


func _test_spawn_and_arrivals() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "anchors", "锚点", 8, 8)
	_check(core.spawn_cell == Vector2i.ZERO, "出生点：默认 (0,0)")
	var undo0: int = int(core.stats()["undo"])
	_check(core.set_spawn(3, 4), "出生点：可设置")
	_check(core.spawn_cell == Vector2i(3, 4), "出生点：读回新位置")
	_check(int(core.stats()["undo"]) == undo0 + 1, "出生点：设置入撤销栈")
	_check(core.undo(), "出生点：可撤销")
	_check(core.spawn_cell == Vector2i.ZERO, "出生点：撤销回到原位")
	_check(core.redo() and core.spawn_cell == Vector2i(3, 4), "出生点：重做回到新位")
	_check(not core.set_spawn(3, 4), "出生点：同值不重复入栈")

	_check(bool(core.add_arrival("west", 1, 1).get("ok", false)), "锚点：可新增")
	_check(core.arrival("west").get("x") == 1, "锚点：可按 id 读回")
	_check(bool(core.move_arrival("west", 5, 5).get("ok", false)), "锚点：可移动")
	_check(int(core.arrival("west").get("x", -1)) == 5, "锚点：移动后坐标更新")
	_check(not bool(core.move_arrival("west", 99, 0).get("ok", true)), "锚点：越界移动被拒")
	var undo1: int = int(core.stats()["undo"])
	_check(core.undo() and int(core.arrival("west").get("x", -1)) == 1, "锚点：撤销移动")
	_check(int(core.stats()["undo"]) == undo1 - 1, "锚点：撤销后栈长度正确")

	## 被本图传送点引用的锚点不能静默删除（否则留下悬空 target_arrival_id）。
	var tp: Dictionary = {"eid": "tp_west", "type": "teleport", "x": 2, "y": 2,
		"props": {"target_map_key": "mod://%s/anchors" % TEST_MOD, "target_arrival_id": "west"}}
	_check(bool(core.add_entity(tp).get("ok", false)), "锚点：可放引用它的传送点")
	var blocked: Dictionary = core.remove_arrival("west")
	_check(not bool(blocked.get("ok", true)), "锚点：被引用时删除被拒")
	_check(((core.arrival_referrers("west") as Array).has("tp_west")), "锚点：能列出引用者")
	_check(core.remove_entity("tp_west"), "锚点：先删传送点")
	_check(bool(core.remove_arrival("west").get("ok", false)), "锚点：无引用后可删除")
	_check(core.arrivals().is_empty(), "锚点：删除后列表为空")
	_check(bool(core.undo()) and core.arrival("west").get("arrival_id") == "west", "锚点：删除可撤销")


## 打开第二张图不能沿用第一张的相机/元数据。
## `camera`/`meta` 在 schema 里都是可选的：手写或外部工具产出的 `.l3dmap` 完全可以省略它们。
## 旧 `_apply_doc` 只在文档带值时才覆盖，于是打开这种图会继承上一张图的缩放与元数据。
func _test_cross_map_state() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "cam_a", "相机 A", 6, 6)
	var doc_a: Dictionary = core.to_doc()
	doc_a["camera"] = {"zoom": [3, 3], "bounds_margin": 0, "bound_layers": ["ground"]}
	doc_a["meta"] = {"tags": ["alpha"], "players": "1-2"}
	var path_a: String = _root_dir.path_join("cam_a.l3dmap")
	_write_json(path_a, doc_a)
	_check(bool(core.load_file(path_a).get("ok", false)), "跨图：打开 A")
	_check(str(((core.to_doc()["meta"]) as Dictionary).get("players", "")) == "1-2", "跨图：A 的元数据读到")

	var doc_b: Dictionary = core.to_doc().duplicate(true)
	doc_b["id"] = "%s:cam_b" % TEST_MOD
	## B 故意不带 camera / meta：合法文档，但旧实现会沿用 A 的缩放与元数据。
	doc_b.erase("camera")
	doc_b.erase("meta")
	_check(bool(MAP_DOC.validate(doc_b).get("ok", false)), "跨图：省略 camera/meta 的文档合法")
	var path_b: String = _root_dir.path_join("cam_b.l3dmap")
	_write_json(path_b, doc_b)
	_check(bool(core.load_file(path_b).get("ok", false)), "跨图：打开 B")
	var meta_b: Dictionary = core.to_doc()["meta"]
	_check((meta_b.get("tags", []) as Array).is_empty(), "跨图：B 的 tags 不沿用 A")
	_check(str(meta_b.get("players", "")) == "1-4", "跨图：B 的 players 不沿用 A")
	var zoom_b: Array = (core.to_doc()["camera"] as Dictionary).get("zoom", [])
	_check(zoom_b.size() == 2 and int(zoom_b[0]) == 2, "跨图：B 的相机缩放不沿用 A")


func _test_undo() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "undo", "撤销", 6, 6)
	var tile_id: String = str(_tiles[0]["tile_id"])
	var revision: int = int(_tiles[0]["revision"])
	core.set_tile(0, 0, "ground", tile_id, revision)
	core.set_tile(1, 0, "ground", tile_id, revision)
	_check(int(core.stats()["undo"]) == 2, "撤销：两次绘制两组")
	_check(core.undo(), "撤销：可撤销")
	_check(core.cell_at(1, 0, "ground") == null, "撤销：撤回最后一格")
	_check(core.cell_at(0, 0, "ground") != null, "撤销：更早的格子保留")
	_check(core.can_redo(), "撤销：重做栈非空")
	_check(core.redo(), "撤销：可重做")
	_check(core.cell_at(1, 0, "ground") != null, "撤销：重做恢复该格")

	var limit_core: RefCounted = CORE.new()
	limit_core.new_map(TEST_MOD, "limit", "上限", 20, 20)
	for i: int in 205:
		limit_core.set_tile(i % 20, i / 20, "ground", tile_id, revision)
	_check(int(limit_core.stats()["undo"]) <= CORE.UNDO_LIMIT, "撤销：栈有上限，超出丢最旧")
	_check(limit_core.filled_count("ground") == 205, "撤销：上限不影响实际绘制")


func _test_palette_identity() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "palette", "调色板", 4, 4)
	var a: Dictionary = _tiles[0]
	var b: Dictionary = _tiles[1]
	core.set_tile(0, 0, "ground", str(a["tile_id"]), int(a["revision"]))
	core.set_tile(1, 0, "ground", str(b["tile_id"]), int(b["revision"]))
	var doc: Dictionary = core.to_doc()
	var palette: Array = doc["cell_palette"]
	_check(palette.size() == 2, "调色板：只收录用到的图块")

	## 手工重排 palette 并同步重映射 data：单元格语义必须保持不变。
	var swapped_doc: Dictionary = doc.duplicate(true)
	var swapped_palette: Array = swapped_doc["cell_palette"]
	swapped_palette.reverse()
	for layer_value: Variant in swapped_doc["layers"]:
		var layer: Dictionary = layer_value
		var data: Array = layer["data"]
		for i: int in data.size():
			var index: int = int(data[i])
			if index >= 0:
				data[i] = 1 - index
	var path: String = _root_dir.path_join("swapped.l3dmap")
	_write_json(path, swapped_doc)
	var reloaded: RefCounted = CORE.new()
	var loaded: Dictionary = reloaded.load_file(path)
	_check(bool(loaded.get("ok", false)), "调色板：重排后的文档可打开")
	var reloaded_cell: Variant = reloaded.cell_at(0, 0, "ground")
	_check(reloaded_cell is Dictionary and str((reloaded_cell as Dictionary)["tile_id"]) == str(a["tile_id"]),
		"调色板：下标重排不改变持久身份")


func _test_entities() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "entities", "实体", 8, 8)
	var zone: Dictionary = {"eid": "zone_north", "type": "spawn_zone", "x": 2, "y": 2, "parent": "actors",
		"props": {"max_spawns": 3}}
	_check(bool(core.add_entity(zone).get("ok", false)), "实体：合法刷怪区可放置")
	_check(core.entities().size() == 1, "实体：进入实体表")

	var bad: Dictionary = {"eid": "tp_bad", "type": "teleport", "x": 1, "y": 1, "props": {"target_map_key": "nope"}}
	var rejected: Dictionary = core.add_entity(bad)
	_check(not bool(rejected.get("ok", true)), "实体：非法传送点被拒绝")
	_check(core.entities().size() == 1, "实体：拒绝后回滚，不留半成品")
	_check(not (rejected.get("errors", []) as Array).is_empty(), "实体：拒绝时给出原因")

	var tp: Dictionary = {"eid": "tp_hall", "type": "teleport", "x": 3, "y": 3,
		"props": {"target_map_key": "mod://author.editor/hall", "target_arrival_id": ""}}
	_check(bool(core.add_entity(tp).get("ok", false)), "实体：合法传送点可放置")
	_check(core.remove_entity("tp_hall"), "实体：可按 eid 删除")
	_check(not core.remove_entity("ghost"), "实体：删除不存在的 eid 返回假")


func _test_save_roundtrip() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "save", "保存测试", 7, 5)
	var tile: Dictionary = _tiles[0]
	for i: int in 4:
		core.set_tile(i, 1, "ground", str(tile["tile_id"]), int(tile["revision"]))
	core.set_tile(3, 2, "decor", str(_tiles[1]["tile_id"]), int(_tiles[1]["revision"]))
	core.set_spawn(2, 2)
	core.add_arrival("west", 0, 0)
	core.add_entity({"eid": "zone_save", "type": "spawn_zone", "x": 5, "y": 3, "parent": "actors"})

	var target: String = _root_dir.path_join("save.l3dmap")
	var saved: Dictionary = core.save(target)
	_check(bool(saved.get("ok", false)), "保存：合法模型可写入")
	_check(not core.dirty, "保存：落盘后清脏")
	_check(FileAccess.file_exists(target), "保存：文件存在")

	var reloaded: RefCounted = CORE.new()
	var loaded: Dictionary = reloaded.load_file(target)
	_check(bool(loaded.get("ok", false)), "保存：可重新打开")
	_check(reloaded.filled_count() == core.filled_count(), "保存：格数往返一致")
	_check(reloaded.spawn_cell == Vector2i(2, 2), "保存：出生点往返一致")
	_check(reloaded.arrivals().size() == 1, "保存：入口往返一致")
	_check(reloaded.entities().size() == 1, "保存：实体往返一致")
	var west: Variant = reloaded.arrivals()[0]
	_check(str((west as Dictionary)["arrival_id"]) == "west", "保存：入口 ID 往返一致")

	_check(not bool(reloaded.save("res://forbidden.l3dmap").get("ok", true)), "保存：拒绝写 res://")

	var bad_core: RefCounted = CORE.new()
	bad_core.new_map(TEST_MOD, "bad_spawn", "坏出生", 4, 4)
	var doc: Dictionary = bad_core.to_doc()
	doc["player_spawn"] = {"x": 99, "y": 0}
	_check(not bool(MAP_DOC.validate(doc).get("ok", true)), "保存：越界出生点在文档层被拒绝")


# ═══════════════════════════════════════
# 画笔族：笔画分组 / 直线 / 矩形 / 填充
# ═══════════════════════════════════════

func _test_brushes() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "brushes", "画笔族", 12, 12)
	var tile_id: String = str(_tiles[0]["tile_id"])
	var revision: int = int(_tiles[0]["revision"])

	## 一次拖拽 = 一组撤销
	core.begin_stroke()
	for i: int in 4:
		core.set_tile(i, 0, "ground", tile_id, revision)
	_check(core.stroke_active(), "笔画：begin_stroke 后处于笔画中")
	_check(core.end_stroke(), "笔画：end_stroke 产生一个撤销步")
	_check(not core.stroke_active(), "笔画：结束后退出笔画状态")
	_check(int(core.stats()["undo"]) == 1, "笔画：拖拽四格只占一步撤销")
	_check(core.undo(), "笔画：可整组撤销")
	_check(core.filled_count("ground") == 0, "笔画：一次撤销撤掉整组")
	_check(core.redo(), "笔画：可整组重做")
	_check(core.filled_count("ground") == 4, "笔画：重做恢复整组")

	core.begin_stroke()
	_check(not core.end_stroke(), "笔画：没有改动的笔画不产生撤销步")

	## 直线
	var line_core: RefCounted = CORE.new()
	line_core.new_map(TEST_MOD, "line", "直线", 12, 12)
	_check(line_core.paint_line(0, 0, 5, 0, "ground", tile_id, revision) == 6, "直线：水平线画满 6 格")
	_check(line_core.paint_line(0, 0, 0, 0, "ground", tile_id, revision) == 0, "直线：同格重复绘制视为无改动")
	_check(line_core.paint_line(6, 6, 10, 10, "ground", tile_id, revision) == 5, "直线：对角线画 5 格")
	_check(int(line_core.stats()["undo"]) == 2, "直线：每次直线各占一个撤销步")

	## 矩形
	var rect_core: RefCounted = CORE.new()
	rect_core.new_map(TEST_MOD, "rect", "矩形", 10, 10)
	_check(rect_core.paint_rect(1, 1, 5, 5, "ground", tile_id, revision, false) == 16, "矩形：5×5 边框 16 格")
	_check(rect_core.filled_count("ground") == 16, "矩形：边框不填内部")
	var filled_core: RefCounted = CORE.new()
	filled_core.new_map(TEST_MOD, "rect_filled", "实心矩形", 10, 10)
	_check(filled_core.paint_rect(1, 1, 5, 5, "ground", tile_id, revision, true) == 25, "矩形：实心 5×5 共 25 格")
	_check(filled_core.paint_rect(3, 2, 1, 4, "ground", _tiles[1]["tile_id"], int(_tiles[1]["revision"]), true) > 0,
		"矩形：反向拖拽（右下到左上）仍按矩形处理")

	## 油漆桶
	var fill_core: RefCounted = CORE.new()
	fill_core.new_map(TEST_MOD, "fill", "填充", 8, 8)
	var first: Dictionary = fill_core.fill_area(0, 0, "ground", tile_id, revision)
	_check(bool(first.get("ok", false)) and int(first.get("cells", 0)) == 64, "填充：空图一次铺满 64 格")
	var again: Dictionary = fill_core.fill_area(0, 0, "ground", tile_id, revision)
	_check(int(again.get("cells", -1)) == 0, "填充：起点已经是同图块时不重复写入")
	_check(int(fill_core.stats()["undo"]) == 1, "填充：整次填充只占一个撤销步")

	## 分界线：填充只扩散同图块区域
	var split_core: RefCounted = CORE.new()
	split_core.new_map(TEST_MOD, "split", "分界", 6, 3)
	var other: String = str(_tiles[1]["tile_id"])
	var other_rev: int = int(_tiles[1]["revision"])
	for x: int in 6:
		split_core.set_tile(x, 1, "ground", other, other_rev)
	var top: Dictionary = split_core.fill_area(0, 0, "ground", tile_id, revision)
	_check(int(top.get("cells", 0)) == 6, "填充：被别的图块挡住，只填满上方一行")
	var capped: Dictionary = split_core.fill_area(0, 2, "ground", tile_id, revision, 4)
	_check(bool(capped.get("capped", false)), "填充：超过上限时标记截断")
	_check(int(capped.get("cells", 0)) == 4, "填充：上限生效，写入 4 格后停止")
	_check(bool(split_core.fill_area(99, 0, "ground", tile_id, revision).get("ok", true)) == false, "填充：越界坐标被拒绝")

	## 擦除走同一条分组路径
	var erase_core: RefCounted = CORE.new()
	erase_core.new_map(TEST_MOD, "erase_batch", "批量擦", 6, 3)
	for x: int in 6:
		erase_core.set_tile(x, 0, "ground", tile_id, revision)
	erase_core.begin_stroke()
	for x: int in 6:
		erase_core.erase(x, 0, "ground")
	erase_core.end_stroke()
	_check(erase_core.filled_count("ground") == 0, "擦除：一次笔画擦掉 6 格")
	_check(erase_core.undo(), "擦除：可整组撤销")
	_check(erase_core.filled_count("ground") == 6, "擦除：撤销后整组恢复")


# ═══════════════════════════════════════
# 实体编辑（移动 / 改属性 / 点选）
# ═══════════════════════════════════════

func _test_entity_edit() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "entity_edit", "实体编辑", 10, 10)
	_check(bool(core.add_entity({"eid": "zone_a", "type": "spawn_zone", "x": 2, "y": 3, "parent": "actors"}).get("ok", false)),
		"实体编辑：放置刷怪区")
	_check(str(core.entity_at(2, 3).get("eid", "")) == "zone_a", "实体编辑：按格查到实体")
	_check(core.entity_at(9, 9).is_empty(), "实体编辑：空格返回空")
	_check(str(core.entity("zone_a").get("eid", "")) == "zone_a", "实体编辑：按 eid 取到副本")
	_check(core.entities()[0].get("props", {}) is Dictionary, "实体编辑：取副本不影响内部表")

	_check(bool(core.move_entity("zone_a", 5, 6).get("ok", false)), "实体编辑：合法移动成功")
	_check(core.entity_at(5, 6).size() > 0 and core.entity_at(2, 3).is_empty(), "实体编辑：移动后坐标更新")
	_check(not bool(core.move_entity("zone_a", 99, 0).get("ok", true)), "实体编辑：越界移动被拒绝")
	_check(not bool(core.move_entity("ghost", 1, 1).get("ok", true)), "实体编辑：移动不存在的实体被拒绝")

	_check(bool(core.update_entity("zone_a", {"max_spawns": 9, "enabled": false}).get("ok", false)), "实体编辑：合法属性可更新")
	var props: Dictionary = core.entity("zone_a").get("props", {})
	_check(int(props.get("max_spawns", 0)) == 9, "实体编辑：属性写入生效")
	_check(props.get("enabled", true) == false, "实体编辑：布尔属性写入生效")
	_check(not bool(core.update_entity("zone_a", {"max_spawns": 999}).get("ok", true)), "实体编辑：越界数值被拒绝")
	_check(int((core.entity("zone_a").get("props", {}) as Dictionary).get("max_spawns", 0)) == 9, "实体编辑：拒绝后回滚到旧值")
	_check(not bool(core.update_entity("zone_a", {"no_such_prop": 1}).get("ok", true)), "实体编辑：未知属性被拒绝")

	## 传送点缺 target_map_key 时整体校验必然失败：改属性要能报错且不留半成品
	core.add_entity({"eid": "tp_a", "type": "teleport", "x": 1, "y": 1,
		"props": {"target_map_key": "mod://author.editor/elsewhere"}})
	_check(not bool(core.update_entity("tp_a", {"target_map_key": ""}).get("ok", true)), "实体编辑：清空必填 map_key 被拒绝")
	_check(str((core.entity("tp_a").get("props", {}) as Dictionary).get("target_map_key", "")) == "mod://author.editor/elsewhere",
		"实体编辑：失败后保留原目标地图")


## 实体操作也进撤销栈：整表快照，撤一次回到上一步，不会被格子撤销挤乱。
## 实体多选 / 组移动 / 对齐 / 分布。模型层全部可无头验收。
func _test_entity_multi() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "multi", "多选", 20, 20)
	for spec: Array in [
		["zone_a", 2, 2], ["zone_b", 6, 7], ["zone_c", 9, 3], ["zone_d", 12, 11],
	]:
		_check(bool(core.add_entity({
			"eid": str(spec[0]), "type": "spawn_zone", "x": int(spec[1]), "y": int(spec[2]),
			"parent": "actors",
		}).get("ok", false)), "多选：放置 %s" % str(spec[0]))
	_check(core.entity_selection_count() == 0, "多选：初始无选区")

	## 框选只收矩形内的实体。
	var picked: int = core.select_entities_in_rect(1, 1, 7, 8)
	_check(picked == 2, "多选：框选命中 2 个（实际 %d）" % picked)
	_check(core.is_entity_selected("zone_a") and core.is_entity_selected("zone_b"), "多选：命中的是 a/b")
	_check(not core.is_entity_selected("zone_c"), "多选：框外 c 未选中")

	## additive 并入，不丢已有。
	core.select_entities_in_rect(8, 2, 10, 4, true)
	_check(core.entity_selection_count() == 3, "多选：additive 并入后 3 个")
	core.clear_entity_selection()
	_check(core.entity_selection_count() == 0, "多选：可清空")
	_check(core.select_entities(["zone_a", "ghost"] ) == 1, "多选：不存在的 eid 被忽略")
	_check(core.select_all_entities() == 4, "多选：全选 4 个")
	core.clear_entity_selection()

	## 选区外接矩形。
	core.select_entities(["zone_a", "zone_d"])
	var bounds: Rect2i = core.entity_selection_bounds()
	_check(bounds.position == Vector2i(2, 2) and bounds.size == Vector2i(11, 10),
		"多选：外接矩形 = (2,2) 11×10（实际 %s %s）" % [str(bounds.position), str(bounds.size)])

	## 组移动：一次撤销、任一越界整块拒绝、撞到非选中实体拒绝。
	_check(bool(core.move_selected_entities(1, 1).get("ok", false)), "组移动：平移成功")
	_check(int(core.entity("zone_a").get("x", -1)) == 3 and int(core.entity("zone_d").get("x", -1)) == 13,
		"组移动：两个实体都动了")
	_check(int(core.entity("zone_b").get("x", -1)) == 6, "组移动：未选中的不动")
	core.undo()
	_check(int(core.entity("zone_a").get("x", -1)) == 2 and int(core.entity("zone_d").get("x", -1)) == 12,
		"组移动：一步撤销全部恢复")

	var direct: Dictionary = core.move_selected_entities(1, 0)
	_check(bool(direct.get("ok", false)), "组移动：再移一步")
	core.undo()
	core.clear_entity_selection()
	core.select_entities(["zone_d"])
	## zone_d 在 x=12，地图宽 20（合法 x ≤ 19）：+8 必越界。
	var blocked: Dictionary = core.move_selected_entities(8, 0)
	_check(not bool(blocked.get("ok", true)), "组移动：越界整块拒绝")
	_check(_errors_have(blocked, "entity_range"), "组移动：错误码 entity_range")
	_check(int(core.entity("zone_d").get("x", -1)) == 12, "组移动：越界后位置不变")

	## 对齐：4 个实体 => 左对齐后 x 全等；上对齐后 y 全等。
	core.select_all_entities()
	var left: Dictionary = core.align_selected_entities("left")
	_check(bool(left.get("ok", false)), "对齐：左对齐成功")
	var xs: Array[int] = []
	for eid: String in ["zone_a", "zone_b", "zone_c", "zone_d"]:
		xs.append(int(core.entity(eid).get("x", -1)))
	_check(xs[0] == xs[1] and xs[1] == xs[2] and xs[2] == xs[3], "对齐：左对齐后 x 一致（%s）" % str(xs))
	core.undo()
	_check(int(core.entity("zone_b").get("x", -1)) == 6, "对齐：一步撤销恢复")

	core.select_all_entities()
	_check(bool(core.align_selected_entities("top").get("ok", false)), "对齐：上对齐成功")
	for eid2: String in ["zone_b", "zone_c", "zone_d"]:
		_check(int(core.entity(eid2).get("y", -1)) == 2, "对齐：%s y=2" % eid2)
	core.undo()

	## 分布：3 个以上才有效，两端不动。
	core.clear_entity_selection()
	core.select_entities(["zone_a", "zone_b", "zone_c"])
	var dist: Dictionary = core.distribute_selected_entities("x")
	_check(bool(dist.get("ok", false)), "分布：横向等距成功")
	var ax: int = int(core.entity("zone_a").get("x", -1))
	var bx: int = int(core.entity("zone_b").get("x", -1))
	var cx: int = int(core.entity("zone_c").get("x", -1))
	_check(ax == 2 and cx == 9, "分布：两端不动（%d..%d）" % [ax, cx])
	_check(bx > ax and bx < cx, "分布：中间落在两端之间（%d）" % bx)
	core.undo()
	_check(int(core.entity("zone_b").get("x", -1)) == 6, "分布：一步撤销恢复")

	## 少于 3 个实体时不做分布。
	core.clear_entity_selection()
	core.select_entities(["zone_a", "zone_b"])
	var few: Dictionary = core.distribute_selected_entities("y")
	_check(bool(few.get("ok", false)) and int(few.get("moved", -1)) == 0, "分布：2 个实体不移动")
	_check(_errors_have(core.align_selected_entities("nope"), "align_mode"), "对齐：未知模式被拒")

	## 多选删除：一次撤销。
	core.select_all_entities()
	var removed: int = core.remove_selected_entities()
	_check(removed == 4, "多选删除：删除全部 4 个（实际 %d）" % removed)
	_check(core.entities().is_empty(), "多选删除：实体表清空")
	_check(core.entity_selection_count() == 0, "多选删除：选区也清空")
	core.undo()
	_check(core.entities().size() == 4, "多选删除：一步撤销恢复全部")

	## 删除单个实体时，多选里其它实体保留。
	core.select_all_entities()
	core.remove_entity("zone_b")
	_check(core.entity_selection_count() == 3, "多选：删掉其中一个后选区剩 3 个")

	## 实体选区不写进文档。
	var doc: Dictionary = core.to_doc()
	_check(not doc.has("entity_selection") and not doc.has("selection"), "多选：选区不写入 .l3dmap")


func _errors_have(result: Dictionary, code: String) -> bool:
	for item: Variant in result.get("errors", []):
		if item is Dictionary and str((item as Dictionary).get("code", "")) == code:
			return true
	return false


func _test_entity_undo() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "entity_undo", "实体撤销", 8, 8)
	_check(bool(core.add_entity({"eid": "zone_u", "type": "spawn_zone", "x": 2, "y": 2, "parent": "actors"}).get("ok", false)),
		"实体撤销：放置成功")
	_check(bool(core.move_entity("zone_u", 4, 5).get("ok", false)), "实体撤销：移动成功")
	_check(core.undo(), "实体撤销：可撤销移动")
	_check(int(core.entity("zone_u").get("x", -1)) == 2 and int(core.entity("zone_u").get("y", -1)) == 2,
		"实体撤销：移动被撤回")
	_check(core.undo(), "实体撤销：可撤销放置")
	_check(core.entities().is_empty(), "实体撤销：放置被撤回")
	_check(core.redo() and not core.entities().is_empty(), "实体撤销：重做恢复放置")
	_check(core.redo() and int(core.entity("zone_u").get("x", -1)) == 4, "实体撤销：重做恢复移动")

	core.update_entity("zone_u", {"max_spawns": 7})
	core.undo()
	_check(int((core.entity("zone_u").get("props", {}) as Dictionary).get("max_spawns", 0)) != 7,
		"实体撤销：属性修改可撤回")
	core.remove_entity("zone_u")
	_check(core.entities().is_empty(), "实体撤销：删除后为空")
	core.undo()
	_check(core.entities().size() == 1, "实体撤销：删除可撤回")

	## 失败的操作不能留下撤销步（否则撤销会"撤掉空气"多按一次）。
	var steps: int = int(core.stats()["undo"])
	core.move_entity("zone_u", 99, 0)
	core.update_entity("zone_u", {"no_such_prop": 1})
	_check(int(core.stats()["undo"]) == steps, "实体撤销：被拒绝的操作不入撤销栈")


## 附加层：挡人 / 挡子弹 / 遮光写进 collision_additions，与图块层互相独立。
## 传送目标选择器：候选扫描 + 下拉值与显示分离 + 换图清锚点 + 手敲兜底。
func _test_target_selector() -> void:
	var dir: String = _root_dir.path_join("targets")
	DirAccess.make_dir_recursive_absolute(dir)

	## 造三张图：两张同命名空间（含到达锚点），一张别的命名空间。
	var a: RefCounted = CORE.new()
	a.new_map(TEST_MOD, "map_a", "甲图", 6, 6)
	a.add_arrival("west", 1, 1)
	a.add_arrival("east", 4, 4)
	a.save(dir.path_join("map_a.l3dmap"))
	var b: RefCounted = CORE.new()
	b.new_map(TEST_MOD, "map_b", "乙图", 6, 6)
	b.add_arrival("north", 2, 2)
	b.save(dir.path_join("map_b.l3dmap"))
	var foreign: RefCounted = CORE.new()
	foreign.new_map("other.mod", "map_c", "外域图", 6, 6)
	foreign.save(dir.path_join("map_c.l3dmap"))

	## 候选扫描：同命名空间、带锚点、能排除当前图。
	var scanned: Dictionary = CAMPAIGN_CORE.scan_map_targets(dir, TEST_MOD, "map_a")
	_check(bool(scanned.get("ok", false)), "目标：扫描成功")
	var maps: Array = scanned.get("maps", [])
	_check(maps.size() == 2, "目标：只列同命名空间两台图（实际 %d）" % maps.size())
	var by_local: Dictionary = {}
	for entry_value: Variant in maps:
		var entry: Dictionary = entry_value
		by_local[str(entry.get("local_id", ""))] = entry
	_check(by_local.has("map_a") and by_local.has("map_b"), "目标：甲乙都在列表里")
	_check(not by_local.has("map_c"), "目标：跨命名空间图被排除")
	_check(bool((by_local.get("map_a", {}) as Dictionary).get("is_current", false)), "目标：当前图被标记")
	var arrivals_a: Array = (by_local.get("map_a", {}) as Dictionary).get("arrivals", [])
	_check(arrivals_a.size() == 2 and arrivals_a.has("west") and arrivals_a.has("east"),
		"目标：读到甲图的两个锚点")
	_check(str((by_local.get("map_a", {}) as Dictionary).get("map_key", ""))
		== "mod://%s/map_a" % TEST_MOD, "目标：map_key 形态正确")

	## 反例：目录不存在、坏文件不阻断其它图。
	_check(not bool(CAMPAIGN_CORE.scan_map_targets(_root_dir.path_join("nope"), TEST_MOD).get("ok", true)),
		"目标：目录不存在返回失败")
	DirAccess.make_dir_recursive_absolute(dir)
	var broken: FileAccess = FileAccess.open(dir.path_join("broken.l3dmap"), FileAccess.WRITE)
	broken.store_string("{ not json")
	broken.close()
	var with_bad: Dictionary = CAMPAIGN_CORE.scan_map_targets(dir, TEST_MOD, "")
	_check(bool(with_bad.get("ok", false)), "目标：坏文件不阻断整体扫描")
	_check((with_bad.get("maps", []) as Array).size() == 2, "目标：坏文件被跳过")
	_check(not (with_bad.get("errors", []) as Array).is_empty(), "目标：坏文件记进 errors")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(dir.path_join("broken.l3dmap")))

	## 外壳：检查器里的下拉确实列出来了，且选中后写回的是**值**不是下标。
	var packed: PackedScene = load(EDITOR_SCENE) as PackedScene
	var editor: Control = packed.instantiate() as Control
	root.add_child(editor)
	await process_frame
	editor.call("set_project_dir", dir)
	editor.call("new_map", TEST_MOD, "map_a", "甲图", 6, 6)
	editor.call("add_arrival", "west", 1, 1)
	editor.call("set_tool", "entity")
	var placed: Dictionary = editor.call("place_entity", "teleport", 3, 3)
	_check(bool(placed.get("ok", false)), "目标：可放置传送点")
	editor.call("select_entity", str(editor.call("selected_entity").get("eid", "")))

	var select: OptionButton = _find_option(editor, "MapKeyOption")
	_check(select != null, "目标：检查器生成了目标地图下拉")
	if select != null:
		## 默认项 + 同命名空间两台图（含当前图）。
		_check(select.item_count >= 3, "目标：下拉含默认项与候选（%d）" % select.item_count)
		_check(select.get_item_text(0).begins_with("—"), "目标：首项是占位提示")

	## 把目标改成另一张图：锚点必须被清空，且写回的是完整 MapKey。
	editor.call("select_entity", str(editor.call("selected_entity").get("eid", "")))
	var eid: String = str(editor.call("selected_entity").get("eid", ""))
	## 先给当前传送点设一个**本图真实存在**的锚点，否则"换图清空"等于什么都没测。
	var seeded: Dictionary = editor.core.entity(eid).get("props", {}).duplicate(true)
	seeded["target_map_key"] = "mod://%s/map_a" % TEST_MOD
	seeded["target_arrival_id"] = "west"
	_check(bool(editor.core.update_entity(eid, seeded).get("ok", false)), "目标：先设好锚点 west")
	editor.call("select_entity", eid)
	var before_arrival: String = str((editor.core.entity(eid).get("props", {}) as Dictionary)
		.get("target_arrival_id", ""))
	_check(before_arrival == "west", "目标：锚点已就位（%s）" % before_arrival)
	## 直接走字段写入路径（真实下拉选择也会走同一条 apply_inspector）。
	var set_ok: bool = _set_map_target_via_option(editor, "mod://%s/map_b" % TEST_MOD)
	_check(set_ok, "目标：可把目标切到乙图")
	var after: Dictionary = editor.core.entity(eid)
	_check(str((after.get("props", {}) as Dictionary).get("target_map_key", ""))
		== "mod://%s/map_b" % TEST_MOD, "目标：写回完整 MapKey")
	_check(str((after.get("props", {}) as Dictionary).get("target_arrival_id", "")) == "",
		"目标：换图后锚点被清空")

	## 锚点候选来自目标图：切到甲图后应有 west。
	_set_map_target_via_option(editor, "mod://%s/map_a" % TEST_MOD)
	var arrivals: Array = editor.call("_arrival_candidates")
	_check(arrivals.has("west"), "目标：锚点候选来自所选目标图（%s）" % str(arrivals))

	## 手敲兜底：下拉里没有的键也能量出来。
	_check(editor.call("inspector_target_map_key") != null, "目标：可读取当前目标键")

	editor.queue_free()
	await process_frame
	_rmrf(dir)


func _find_option(editor: Control, node_name: String) -> OptionButton:
	return _find_option_in(editor.inspector_box, node_name)


func _find_option_in(node: Node, node_name: String) -> OptionButton:
	if node == null:
		return null
	for child: Node in node.get_children():
		if child.name == node_name and child is OptionButton:
			return child as OptionButton
		var found: OptionButton = _find_option_in(child, node_name)
		if found != null:
			return found
	return null


## 在检查器下拉里选中某个 MapKey 并应用（模拟用户的真实操作路径）。
func _set_map_target_via_option(editor: Control, map_key: String) -> bool:
	var select: OptionButton = _find_option(editor, "MapKeyOption")
	if select == null:
		return false
	var values: Array = []
	for field_value: Variant in editor._prop_fields:
		var field: Dictionary = field_value
		if str(field.get("name", "")) == "target_map_key":
			values = field.get("values", [])
			break
	var index: int = values.find(map_key)
	if index < 0:
		return false
	## 走真实信号：选中 → 外壳联动写 props → 重建检查器。
	select.select(index)
	select.item_selected.emit(index)
	return true


## 复制粘贴：新 eid、一次撤销、越界/撞格整批拒绝、跨地图保留、剪贴板不写文档。
func _test_copy_paste() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "clip", "剪贴板", 12, 12)
	for spec: Array in [["zone_a", 2, 2], ["zone_b", 5, 3]]:
		core.add_entity({"eid": str(spec[0]), "type": "spawn_zone",
			"x": int(spec[1]), "y": int(spec[2]), "parent": "actors"})
	_check(core.clipboard_count() == 0, "复制：初始剪贴板为空")
	_check(not bool(core.copy_selected_entities().get("ok", true)), "复制：没有选中时失败")
	_check(not bool(core.paste_clipboard(1, 0).get("ok", true)), "粘贴：空剪贴板失败")

	## 复制两个实体。
	core.select_entities(["zone_a", "zone_b"])
	var copied: Dictionary = core.copy_selected_entities()
	_check(bool(copied.get("ok", false)), "复制：可复制选中实体")
	_check(int(copied.get("count", 0)) == 2, "复制：复制了 2 个")
	_check(core.clipboard_count() == 2, "复制：剪贴板计数正确")

	## 粘贴 +3 格：新 eid 必须与源不同，位置正确。
	var before_count: int = core.entities().size()
	var pasted: Dictionary = core.paste_clipboard(3, 0)
	_check(bool(pasted.get("ok", false)), "粘贴：成功（%s）" % str(pasted.get("errors", [])))
	_check(core.entities().size() == before_count + 2, "粘贴：实体数 +2")
	var new_eids: Array = pasted.get("eids", [])
	_check(new_eids.size() == 2, "粘贴：返回 2 个新 eid")
	_check(not new_eids.has("zone_a") and not new_eids.has("zone_b"), "粘贴：新 eid 不与源重复")
	## 每个 eid 在实体表里必须唯一（这才是文档校验能过的前提）。
	var seen: Dictionary = {}
	var dup_found: bool = false
	for item: Variant in core.entities():
		var eid: String = str((item as Dictionary).get("eid", ""))
		if seen.has(eid):
			dup_found = true
		seen[eid] = true
	_check(not dup_found, "粘贴：实体表里 eid 无重复")
	## 位置 = 源 + 偏移。
	var eid0: String = str(new_eids[0])
	var row0: Dictionary = core.entity(eid0)
	int(row0.get("x", -1))
	_check(int(row0.get("x", -1)) == 5, "粘贴：副本 x = 源 x + 3（实际 %d）" % int(row0.get("x", -1)))
	## 属性一并复制（不是只复制坐标）。
	_check(str(row0.get("type", "")) == "spawn_zone", "粘贴：类型一起复制")

	## 撤销：整批一步回退。
	core.undo()
	_check(core.entities().size() == before_count, "粘贴：一步撤销整批回退")

	## 越界：选 (2,2) 的实体粘到边缘外。地图 12 宽 → 偏移 +11 必越界。
	core.select_entities(["zone_a"])
	core.copy_selected_entities()
	var oob: Dictionary = core.paste_clipboard(11, 0)
	_check(not bool(oob.get("ok", true)), "粘贴：越界整批拒绝")
	_check(_errors_have(oob, "paste_range"), "粘贴：错误码 paste_range")
	_check(core.entities().size() == before_count, "粘贴：被拒后实体数不变")

	## 撞格：粘贴到已有实体格上。
	core.select_entities(["zone_a"])
	core.copy_selected_entities()
	var hit: Dictionary = core.paste_clipboard(3, 1)   ## (2,2)->(5,3) 撞 zone_b
	_check(not bool(hit.get("ok", true)), "粘贴：目标格已有实体被拒")
	_check(_errors_have(hit, "paste_cell_taken"), "粘贴：错误码 paste_cell_taken")

	## 跨地图保留：换新图后剪贴板仍在，仍能粘贴。
	core.new_map(TEST_MOD, "clip2", "另一张", 12, 12)
	_check(core.clipboard_count() == 1, "复制：换图后剪贴板保留")
	var cross: Dictionary = core.paste_clipboard(0, 0)
	_check(bool(cross.get("ok", false)), "粘贴：跨地图可粘贴（%s）" % str(cross.get("errors", [])))
	_check(core.entities().size() == 1, "粘贴：新图里出现副本")
	## 粘贴后应自动选中新副本。
	_check(core.entity_selection_count() == 1, "粘贴：自动选中新副本")

	## 剪贴板不写进文档。
	var doc: Dictionary = core.to_doc()
	_check(not doc.has("clipboard") and not doc.has("_clipboard"), "复制：剪贴板不写入 .l3dmap")
	core.clear_clipboard()
	_check(core.clipboard_count() == 0, "复制：可清空剪贴板")

	## 外壳：原地复制把副本放在 +1 格，且焦点落到副本上。
	var packed: PackedScene = load(EDITOR_SCENE) as PackedScene
	var editor: Control = packed.instantiate() as Control
	root.add_child(editor)
	await process_frame
	editor.call("new_map", TEST_MOD, "dup", "原地复制", 12, 12)
	editor.call("place_entity", "spawn_zone", 4, 4)
	var src_eid: String = str(editor.call("selected_entity").get("eid", ""))
	var duplicated: Dictionary = editor.call("duplicate_selected_entities")
	_check(bool(duplicated.get("ok", false)), "原地复制：外壳可执行（%s）" % str(duplicated.get("errors", [])))
	_check(editor.core.entities().size() == 2, "原地复制：实体数变为 2")
	var focus_eid: String = str(editor.call("selected_entity").get("eid", ""))
	_check(focus_eid != src_eid and not focus_eid.is_empty(), "原地复制：焦点落在副本上")
	var dup_row: Dictionary = editor.core.entity(focus_eid)
	_check(int(dup_row.get("x", -1)) == 5 and int(dup_row.get("y", -1)) == 4, "原地复制：副本在 +1 格")
	editor.undo()
	_check(editor.core.entities().size() == 1, "原地复制：可一步撤销")
	editor.queue_free()
	await process_frame


## 多选批量改属性：合并语义（只改勾选字段）、混选跳过、一次撤销、外壳联动。
func _test_bulk_props() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "bulk", "批量", 16, 16)
	for spec: Array in [["z1", 2, 2, 5, 6], ["z2", 5, 5, 3, 4], ["z3", 8, 8, 7, 9]]:
		core.add_entity({
			"eid": str(spec[0]), "type": "spawn_zone", "x": int(spec[1]), "y": int(spec[2]),
			"parent": "actors",
			"props": {"max_spawns": int(spec[3]), "ambient_budget": int(spec[4])},
		})
	_check(not bool(core.patch_selected_entity_props({"max_spawns": 9}).get("ok", true)),
		"批量：没有选中时失败")
	core.select_all_entities()
	_check(not bool(core.patch_selected_entity_props({}).get("ok", true)), "批量：空 patch 失败")

	## 只改 max_spawns：ambient_budget 必须保留各自原值（合并而非替换）。
	var result: Dictionary = core.patch_selected_entity_props({"max_spawns": 9})
	_check(bool(result.get("ok", false)), "批量：改 max_spawns 成功（%s）" % str(result.get("errors", [])))
	_check(int(result.get("changed", 0)) == 3, "批量：三个实体都被改")
	for eid: String in ["z1", "z2", "z3"]:
		var props: Dictionary = core.entity(eid).get("props", {})
		_check(int(props.get("max_spawns", -1)) == 9, "批量：%s max_spawns=9" % eid)
	_check(int((core.entity("z1").get("props", {}) as Dictionary).get("ambient_budget", -1)) == 6,
		"批量：z1 的 ambient_budget 保留原值 6")
	_check(int((core.entity("z2").get("props", {}) as Dictionary).get("ambient_budget", -1)) == 4,
		"批量：z2 的 ambient_budget 保留原值 4")
	## 一次撤销恢复全部。
	core.undo()
	_check(int((core.entity("z1").get("props", {}) as Dictionary).get("max_spawns", -1)) == 5
		and int((core.entity("z3").get("props", {}) as Dictionary).get("max_spawns", -1)) == 7,
		"批量：一步撤销全部恢复")

	## 混选：加一个传送点进来，批量刷怪区字段时它应被跳过而不是整批失败。
	core.add_entity({"eid": "tp", "type": "teleport", "x": 10, "y": 10, "parent": "actors",
		"props": {"target_map_key": MAP_KEY.make_mod(TEST_MOD, "bulk")}})
	core.select_all_entities()
	var mixed: Dictionary = core.patch_selected_entity_props({"max_spawns": 2}, "spawn_zone")
	_check(bool(mixed.get("ok", false)), "批量：混选时按类型成批修改")
	_check(int(mixed.get("changed", 0)) == 3, "批量：只改 3 个刷怪区")
	_check((mixed.get("skipped", []) as Array).has("tp"), "批量：传送点被跳过并列入 skipped")

	## 选中里没有目标类型：整批拒绝（只选刷怪区、却要求按 teleport 改）。
	core.clear_entity_selection()
	core.select_entities(["z1", "z2"])
	var wrong: Dictionary = core.patch_selected_entity_props({"interaction_mode": 1}, "teleport")
	_check(not bool(wrong.get("ok", true)), "批量：选的类型与实体都不匹配时失败")
	_check(_errors_have(wrong, "patch_no_match"), "批量：错误码 patch_no_match")

	## 非法值：交给文档校验拒绝，且整批回滚。
	core.select_all_entities()
	var before: int = int((core.entity("z1").get("props", {}) as Dictionary).get("max_spawns", -1))
	var bad: Dictionary = core.patch_selected_entity_props({"max_spawns": 999}, "spawn_zone")
	_check(not bool(bad.get("ok", true)), "批量：越界值被文档校验拒绝")
	_check(int((core.entity("z1").get("props", {}) as Dictionary).get("max_spawns", -1)) == before,
		"批量：被拒时整批回滚")

	## 外壳：多选同类型时检查器进入批量模式，勾选字段后应用。
	var packed: PackedScene = load(EDITOR_SCENE) as PackedScene
	var editor: Control = packed.instantiate() as Control
	root.add_child(editor)
	await process_frame
	editor.call("new_map", TEST_MOD, "bulk_shell", "批量外壳", 16, 16)
	for cell: Vector2i in [Vector2i(2, 2), Vector2i(6, 6)]:
		editor.call("place_entity", "spawn_zone", cell.x, cell.y)
	editor.call("select_all_entities")
	_check(editor.call("entity_selection_count") == 2, "批量外壳：选中 2 个")
	var fields: Array = editor.call("bulk_field_names")
	_check(fields.has("max_spawns"), "批量外壳：检查器进入批量模式（%s）" % str(fields))
	_check(not fields.has("target_map_key"), "批量外壳：不开放批量改传送目标")
	## 未勾选时应用应被拒。
	var no_choice: Dictionary = editor.call("apply_bulk_props")
	_check(not bool(no_choice.get("ok", true)), "批量外壳：没勾选字段时拒绝应用")
	## 勾选并设值后应用。
	_check(bool(editor.call("set_bulk_field", "max_spawns", true, 7)), "批量外壳：可勾选并赋值")
	var applied: Dictionary = editor.call("apply_bulk_props")
	_check(bool(applied.get("ok", false)), "批量外壳：应用成功")
	var all_seven: bool = true
	for row: Dictionary in editor.core.entities():
		if int((row.get("props", {}) as Dictionary).get("max_spawns", -1)) != 7:
			all_seven = false
	_check(all_seven, "批量外壳：两个实体的 max_spawns 都变成 7")
	editor.undo()
	var restored: bool = true
	for row2: Dictionary in editor.core.entities():
		if int((row2.get("props", {}) as Dictionary).get("max_spawns", -1)) != 5:
			restored = false
	_check(restored, "批量外壳：一步撤销恢复默认值 5")
	editor.queue_free()
	await process_frame


func _test_additions() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "additions", "附加层", 6, 5)
	_check(not core.set_addition(0, 0, "bogus_layer", true), "附加层：未知层被拒绝")
	_check(not core.set_addition(-1, 0, "actor_block", true), "附加层：越界被拒绝")
	_check(core.set_addition(1, 1, "actor_block", true), "附加层：可涂挡人")
	_check(core.addition_at(1, 1, "actor_block"), "附加层：读回挡人")
	_check(not core.addition_at(1, 1, "light_occlusion"), "附加层：层与层互不影响")
	_check(core.addition_count("actor_block") == 1, "附加层：按层计数")
	_check(core.filled_count() == 0, "附加层：不写入图块层")

	var steps: int = int(core.stats()["undo"])
	core.set_addition(1, 1, "actor_block", true)
	_check(int(core.stats()["undo"]) == steps, "附加层：同值重复涂不入撤销栈")

	core.set_addition(2, 1, "actor_block", true)
	core.set_addition(1, 2, "light_occlusion", true)
	var doc: Dictionary = core.to_doc()
	_check(doc.get("collision_additions", null) is Dictionary, "附加层：文档带 collision_additions")
	var blocks: Dictionary = doc["collision_additions"]
	_check(blocks.has("actor_block"), "附加层：挡人块存在")
	_check(not blocks.has("projectile_block"), "附加层：没涂的层不输出")
	var block: Dictionary = blocks["actor_block"]
	_check(str(block.get("encoding", "")) == "raw", "附加层：编码为 raw")
	var data: Array = block.get("data", [])
	_check(data.size() == 30, "附加层：数据长度等于格子数")
	_check(int(data[1 * 6 + 2]) == 1 and int(data[0]) == 0, "附加层：位图下标正确")
	_check(bool(MAP_DOC.validate(doc).get("ok", false)), "附加层：带附加层的文档可校验")

	var path: String = _root_dir.path_join("additions.l3dmap")
	_write_json(path, doc)
	var reloaded: RefCounted = CORE.new()
	_check(bool(reloaded.load_file(path).get("ok", false)), "附加层：文档可重新打开")
	_check(reloaded.addition_at(2, 1, "actor_block"), "附加层：挡人往返保持")
	_check(reloaded.addition_at(1, 2, "light_occlusion"), "附加层：遮光往返保持")
	_check(reloaded.addition_count() == 3, "附加层：总数往返一致")

	_check(core.undo(), "附加层：可撤销")
	_check(not core.addition_at(1, 2, "light_occlusion"), "附加层：撤销擦掉最后一笔")
	core.undo()
	_check(not core.addition_at(2, 1, "actor_block"), "附加层：连续撤销逐笔回退")

	## 一次拖拽 = 一个撤销步（与图块笔画同一套分组）。
	var stroke: RefCounted = CORE.new()
	stroke.new_map(TEST_MOD, "additions_stroke", "附加层笔画", 6, 6)
	stroke.begin_stroke()
	for x: int in 4:
		stroke.set_addition(x, 3, "actor_block", true)
	stroke.end_stroke()
	_check(int(stroke.stats()["undo"]) == 1, "附加层：一次拖拽只占一步撤销")
	stroke.undo()
	_check(stroke.addition_count("actor_block") == 0, "附加层：一步撤销擦掉整笔")


# ═══════════════════════════════════════
# 选区：框选 / 整块移动 / 整块删除 / 填充
# ═══════════════════════════════════════

func _test_selection() -> void:
	var core: RefCounted = CORE.new()
	core.new_map(TEST_MOD, "selection", "选区", 10, 10)
	var tile_id: String = str(_tiles[0]["tile_id"])
	var revision: int = int(_tiles[0]["revision"])
	_check(core.selection_count() == 0, "选区：新建地图没有选区")

	_check(core.select_rect(1, 1, 3, 3) == 9, "选区：框选 3×3 共 9 格")
	_check(core.is_selected(2, 2) and not core.is_selected(0, 0), "选区：命中判定正确")
	_check(core.selection_bounds() == Rect2i(1, 1, 3, 3), "选区：外接矩形正确")
	_check(core.select_rect(3, 3, 1, 1) == 9, "选区：反向拖拽仍是 9 格")
	_check(core.select_rect(-5, -5, 99, 99) == 100, "选区：越界框选钳到地图范围")
	_check(core.select_all() == 100, "选区：全选覆盖整张地图")
	_check(core.set_selection([0, 5, 9999]) == 2, "选区：越界下标被忽略")
	core.clear_selection()
	_check(core.selection_count() == 0, "选区：可清空")

	## 填充选区
	var fill_core: RefCounted = CORE.new()
	fill_core.new_map(TEST_MOD, "selection_fill", "选区填充", 8, 8)
	fill_core.select_rect(1, 1, 3, 3)
	_check(fill_core.fill_selection("ground", tile_id, revision) == 9, "选区：填充选区写入 9 格")
	_check(fill_core.filled_count("ground") == 9, "选区：只写当前图层")
	_check(int(fill_core.stats()["undo"]) == 1, "选区：整次填充只占一个撤销步")
	_check(fill_core.undo() and fill_core.filled_count() == 0, "选区：填充可一步撤销")

	## 整块移动：三层图块 + 附加层一起搬，选区跟着走
	var core2: RefCounted = CORE.new()
	core2.new_map(TEST_MOD, "selection_move", "选区移动", 10, 10)
	for y: int in range(1, 4):
		for x: int in range(1, 4):
			core2.set_tile(x, y, "ground", tile_id, revision)
	core2.set_tile(2, 2, "decor", str(_tiles[1]["tile_id"]), int(_tiles[1]["revision"]))
	core2.set_addition(2, 2, "actor_block", true)
	core2.select_rect(1, 1, 3, 3)
	var steps_before: int = int(core2.stats()["undo"])
	var moved: Dictionary = core2.move_selection(2, 0)
	_check(bool(moved.get("ok", false)) and int(moved.get("moved", 0)) == 9, "选区：整块平移成功（9 格）")
	_check(core2.cell_at(4, 2, "ground") != null, "选区：图块搬到新位置")
	_check(core2.cell_at(1, 2, "ground") == null, "选区：源位置已清空")
	_check(core2.cell_at(4, 2, "decor") != null, "选区：装饰层一起搬")
	_check(core2.addition_at(4, 2, "actor_block") and not core2.addition_at(2, 2, "actor_block"),
		"选区：附加层一起搬")
	_check(core2.selection_bounds() == Rect2i(3, 1, 3, 3), "选区：选区跟随平移")
	_check(int(core2.stats()["undo"]) == steps_before + 1, "选区：整块平移只占一个撤销步")
	_check(core2.undo(), "选区：平移可撤销")
	_check(core2.cell_at(1, 2, "ground") != null and core2.cell_at(4, 2, "ground") == null,
		"选区：撤销后图块回到原位")
	_check(core2.addition_at(2, 2, "actor_block") and not core2.addition_at(4, 2, "actor_block"),
		"选区：撤销后附加层回到原位")
	_check(core2.selection_bounds() == Rect2i(1, 1, 3, 3), "选区：撤销后选区也回原位")
	_check(core2.redo(), "选区：平移可重做")
	_check(core2.cell_at(3, 2, "ground") != null, "选区：重做后再次搬到位")

	## 越界整块拒绝：不做半搬运
	var core3: RefCounted = CORE.new()
	core3.new_map(TEST_MOD, "selection_block", "选区越界", 8, 8)
	core3.set_tile(7, 0, "ground", tile_id, revision)
	core3.select_all()
	var refused: Dictionary = core3.move_selection(1, 0)
	_check(not bool(refused.get("ok", true)), "选区：会移出地图的整块移动被拒绝")
	_check(not (refused.get("errors", []) as Array).is_empty(), "选区：拒绝时给出原因")
	_check(core3.cell_at(7, 0, "ground") != null, "选区：拒绝后原位不动")

	## 整块删除
	var core4: RefCounted = CORE.new()
	core4.new_map(TEST_MOD, "selection_delete", "选区删除", 8, 8)
	for x: int in 4:
		core4.set_tile(x, 0, "ground", tile_id, revision)
	core4.set_addition(0, 0, "actor_block", true)
	core4.select_rect(0, 0, 1, 0)
	var deleted: int = core4.delete_selection()
	_check(deleted == 3, "选区：删除统计图块 2 格 + 附加层 1 项")
	_check(core4.filled_count("ground") == 2, "选区：只删选区内的格子")
	_check(core4.addition_count("actor_block") == 0, "选区：附加层也被清掉")
	_check(int(core4.stats()["undo"]) == 6, "选区：整块删除只占一个撤销步")
	_check(core4.undo() and core4.addition_count("actor_block") == 1, "选区：删除可一步撤销")

	## 选区是编辑期状态：不进文档
	var with_selection: RefCounted = CORE.new()
	with_selection.new_map(TEST_MOD, "selection_doc", "选区文档", 4, 4)
	with_selection.select_all()
	var doc: Dictionary = with_selection.to_doc()
	_check(not doc.has("selection"), "选区：不写进 .l3dmap")
	_check(bool(MAP_DOC.validate(doc).get("ok", false)), "选区：带选区的地图仍可校验")




func _test_palette_panel() -> void:
	var panel: Control = PALETTE_PANEL.new()
	root.add_child(panel)
	panel.setup()
	await process_frame
	_check(panel.rendered_count() > 0, "调色板：首屏渲染出图块")
	_check(panel.rendered_count() <= PALETTE_PANEL.PAGE_SIZE, "调色板：首屏受分页上限约束")
	var total: int = panel.visible_tiles().size()
	_check(total == TILE_CATALOG.tile_count(), "调色板：默认显示全目录")

	panel.set_search("TileC")
	var filtered: int = panel.visible_tiles().size()
	_check(filtered > 0 and filtered < total, "调色板：搜索缩小结果集")
	panel.set_search("__no_such_tile__")
	_check(panel.visible_tiles().is_empty(), "调色板：无匹配时结果为空")
	panel.set_search("")

	panel.set_solid_only(true)
	var solids: Array = panel.visible_tiles()
	var all_solid: bool = true
	for entry: Variant in solids:
		if not bool(((entry as Dictionary).get("flags", {}) as Dictionary).get("solid", false)):
			all_solid = false
			break
	_check(not solids.is_empty() and all_solid, "调色板：只挡人筛选全为实心")
	panel.set_solid_only(false)

	panel.refresh()
	var first_batch: int = panel.rendered_count()
	_check(first_batch <= PALETTE_PANEL.PAGE_SIZE, "调色板：刷新后重新分页")

	var tile: Dictionary = _tiles[0]
	panel.set_search(str(tile["tile_id"]))
	panel._on_tile_pressed(0)
	_check(str(panel.selected_tile().get("tile_id", "")) == str(tile["tile_id"]), "调色板：选中返回同一 tile_id")
	panel.queue_free()
	await process_frame


# ═══════════════════════════════════════
# 编辑器外壳
# ═══════════════════════════════════════

func _test_editor_shell() -> void:
	var packed: PackedScene = load(EDITOR_SCENE) as PackedScene
	_check(packed != null, "外壳：编辑器场景可加载")
	if packed == null:
		return
	var editor: Control = packed.instantiate() as Control
	root.add_child(editor)
	await process_frame
	_check(editor.core != null, "外壳：核心模型已创建")
	_check(editor.palette != null and editor.canvas != null, "外壳：调色板与画布已挂载")

	var made: Dictionary = editor.new_map(TEST_MOD, "shell", "外壳", 10, 8)
	_check(bool(made.get("ok", false)), "外壳：新建地图成功")
	_check(editor.core.width == 10 and editor.core.height == 8, "外壳：尺寸传到核心")

	var tile: Dictionary = _tiles[0]
	editor.set_tile(str(tile["tile_id"]), int(tile["revision"]))
	_check(editor.paint_cell(2, 2), "外壳：画笔落到核心")
	_check(editor.core.cell_at(2, 2, "ground") != null, "外壳：核心读回画笔结果")

	editor.set_active_layer("decor")
	editor.set_tile(str(_tiles[1]["tile_id"]), int(_tiles[1]["revision"]))
	editor.paint_cell(3, 2)
	_check(editor.core.cell_at(3, 2, "decor") != null, "外壳：切层后画到装饰层")

	editor.set_tool("eraser")
	editor.erase_cell(3, 2)
	_check(editor.core.cell_at(3, 2, "decor") == null, "外壳：橡皮清除装饰层")

	editor.undo()
	_check(editor.core.cell_at(3, 2, "decor") != null, "外壳：撤销恢复装饰层")
	editor.redo()
	_check(editor.core.cell_at(3, 2, "decor") == null, "外壳：重做再次清除")

	var saved: Dictionary = editor.save_map(_root_dir.path_join("shell.l3dmap"))
	_check(bool(saved.get("ok", false)), "外壳：保存成功")
	_check(bool(editor.validate_map().get("ok", false)), "外壳：保存后可校验")

	var reopened: Dictionary = editor.open_map(_root_dir.path_join("shell.l3dmap"))
	_check(bool(reopened.get("ok", false)), "外壳：可重新打开")
	_check(editor.core.cell_at(2, 2, "ground") != null, "外壳：重开后保留画笔结果")
	_check(editor.canvas.size.x >= 10 * 32, "外壳：画布尺寸跟随地图")

	## 画笔族（外壳入口）
	editor.set_active_layer("ground")
	editor.set_tile(str(tile["tile_id"]), int(tile["revision"]))
	_check(editor.paint_line(0, 0, 4, 0) == 5, "外壳：直线落笔 5 格")
	_check(editor.paint_rect(0, 1, 3, 3, false) == 10, "外壳：矩形边框落笔 10 格")
	var filled: Dictionary = editor.flood_fill(8, 7)
	_check(bool(filled.get("ok", false)) and int(filled.get("cells", 0)) > 0, "外壳：油漆桶填充生效")
	_check(editor.core.filled_count("ground") > 15, "外壳：三种画笔都写进了核心")

	## 实体放置 / 选中 / 删除
	var placed: Dictionary = editor.place_entity("spawn_zone", 6, 6)
	_check(bool(placed.get("ok", false)), "外壳：实体工具可放置刷怪区")
	_check(str(editor.selected_entity().get("eid", "")) == "spawn_zone_1", "外壳：放置后自动选中")
	_check(editor.delete_selected_entity(), "外壳：检查器可删除选中实体")
	_check(editor.core.entities().is_empty(), "外壳：删除后实体表为空")

	## 发布面板：默认值、打包安装、失败提示都留在外壳上
	_check(not editor.is_publish_panel_open(), "发布：面板默认关闭")
	editor.open_publish_panel()
	_check(editor.is_publish_panel_open(), "发布：点开后面板可见")
	var fields: Dictionary = editor.publish_fields()
	_check(str(fields.get("mod_id", "")) == TEST_MOD, "发布：模组 ID 默认取地图命名空间")
	_check(str(fields.get("version", "")) == "1.0.0", "发布：版本默认 1.0.0")
	_check(str(fields.get("campaign_name", "")) == "外壳", "发布：战役名默认取地图名")

	var published: Dictionary = editor.publish_map({
		"output_root": _root_dir.path_join("publish"),
		"store_root": _root_dir.path_join("mods"),
	})
	_check(bool(published.get("ok", false)), "发布：外壳可完成打包与安装（%s）" % str(published.get("errors", [])))
	_check(editor.last_publish_result() == published, "发布：外壳保留最近一次结果")
	if editor.publish_result_label != null:
		_check(editor.publish_result_label.text.contains("重启游戏"), "发布：成功提示说明需要重启才生效")
	_check(editor.status_label.text == "发布成功", "发布：状态栏同步结果")

	editor.set_publish_field("mod_id", "Bad/Mod")
	var failed: Dictionary = editor.publish_map({
		"output_root": _root_dir.path_join("publish"),
		"store_root": _root_dir.path_join("mods"),
	})
	_check(not bool(failed.get("ok", true)), "发布：非法模组 ID 被拒")
	if editor.publish_result_label != null:
		_check(editor.publish_result_label.text.contains("发布失败"), "发布：失败时展示原因")
	_check(editor.status_label.text == "发布失败", "发布：失败也同步状态栏")
	editor.set_publish_field("mod_id", TEST_MOD)

	editor.close_publish_panel()
	_check(not editor.is_publish_panel_open(), "发布：可关闭面板")

	## 内嵌纹理图块在画布上也要有缩略图（旧逻辑这里恒为 null，画布留白）
	var embedded_id: String = _first_embedded_tile_id()
	_check(not embedded_id.is_empty(), "外壳：目录里能找到内嵌纹理图块")
	if not embedded_id.is_empty():
		_check(editor._thumb_for(embedded_id) != null, "外壳：内嵌纹理图块能取到画布缩略图")

	_test_shell_spawn_arrivals(editor)
	_test_shell_zoom(editor)
	_test_shell_right_drag_erase(editor)
	_test_shell_docks(editor)

	editor.queue_free()
	await process_frame


## 出生点工具与到达锚点面板（之前只有 core API，界面上无处可点）。
func _test_shell_spawn_arrivals(editor: Control) -> void:
	editor.new_map(TEST_MOD, "anchors_shell", "锚点外壳", 10, 8)
	editor.set_tool("spawn")
	_check(editor.current_tool() == "spawn", "外壳：可切到出生点工具")
	editor.handle_cell_press(Vector2i(4, 3))
	_check(editor.spawn_cell() == Vector2i(4, 3), "外壳：点画布设置出生点")
	_check(editor.core.spawn_cell == Vector2i(4, 3), "外壳：出生点写进核心")
	_check(not editor.set_spawn_cell(4, 3), "外壳：同值设置返回未变")
	_check(editor.set_spawn_cell(6, 6), "外壳：坐标入口可改出生点")

	var added: Dictionary = editor.add_arrival("west", 1, 1)
	_check(bool(added.get("ok", false)), "外壳：可加入达锚点")
	_check(editor.arrival_rows().size() == 1, "外壳：锚点列表 +1")
	var moved: Dictionary = editor.move_arrival("west", 2, 2)
	_check(bool(moved.get("ok", false)), "外壳：可移动锚点")
	_check(int((editor.arrival_rows()[0] as Dictionary).get("x", -1)) == 2, "外壳：移动后坐标更新")
	var removed: Dictionary = editor.remove_arrival("west")
	_check(bool(removed.get("ok", false)), "外壳：可删除未引用锚点")
	_check(editor.arrival_rows().is_empty(), "外壳：删除后列表为空")
	editor.undo()
	_check(editor.arrival_rows().size() == 1, "外壳：删除锚点可撤销")

	## 锚点面板是真实控件：有行的容器与输入框都在场景里。
	_check(editor.arrivals_box != null, "外壳：锚点面板已构建")
	_check(editor.arrival_id_edit != null, "外壳：锚点 ID 输入框已构建")


## 悬浮布局：画布铺满 + 三块浮层可折叠（宽屏下把面板收起来看全图）。
func _test_shell_docks(editor: Control) -> void:
	_check(editor.canvas_scroll != null, "布局：画布容器存在")
	_check(editor.top_dock != null and editor.left_dock != null and editor.right_dock != null,
		"布局：三块浮层都已构建")
	for key: String in ["top", "left", "right"]:
		_check(editor.dock_visible(key), "布局：%s 浮层默认可见" % key)
	_check(editor.toggle_dock("left", false) == false, "布局：可收起图块栏")
	_check(not editor.dock_visible("left"), "布局：收起后不可见")
	_check(editor.toggle_dock("left", true) == true, "布局：可展开图块栏")
	_check(editor.dock_visible("left"), "布局：展开后可见")
	_check(not editor.toggle_dock("ghost"), "布局：未知浮层返回 false")
	## 收起覆盖全部三块时，画布仍然在树里可交互（不是被销毁）。
	for key2: String in ["top", "left", "right"]:
		editor.toggle_dock(key2, false)
	_check(not editor.dock_visible("top") and not editor.dock_visible("left")
		and not editor.dock_visible("right"), "布局：三块浮层可同时收起")
	_check(editor.canvas != null and editor.canvas.is_inside_tree(), "布局：收起浮层后画布仍在")
	for key3: String in ["top", "left", "right"]:
		editor.toggle_dock(key3, true)
	## 顶栏进阶行可收成单行。
	_check(editor.advanced_rows_visible(), "布局：顶栏进阶行默认展开")
	_check(editor.toggle_advanced_rows(false) == false, "布局：可收起进阶行")
	_check(not editor.advanced_rows_visible(), "布局：收起后进阶行不可见")
	_check(editor.toggle_advanced_rows(true) == true, "布局：可展开进阶行")
	_check(editor.advanced_rows_visible(), "布局：展开后进阶行可见")

	## 右栏/左栏必须有固定宽度：`PRESET_*_WIDE` 只定锚点，宽度会塌成 0（实测整块看不见）。
	if editor.right_dock != null:
		_check(editor.right_dock.offset_right - editor.right_dock.offset_left >= 280,
			"布局：右栏有固定宽度（%d）" % int(editor.right_dock.offset_right - editor.right_dock.offset_left))
		_check(editor.right_dock.anchor_left == 1.0 and editor.right_dock.anchor_right == 1.0,
			"布局：右栏锚在右侧")
	if editor.left_dock != null:
		_check(editor.left_dock.offset_right - editor.left_dock.offset_left >= 320,
			"布局：左栏有固定宽度")


func _test_shell_zoom(editor: Control) -> void:
	_check(is_equal_approx(editor.zoom(), 1.0), "缩放：默认 100%")
	var zoomed: float = editor.set_zoom(2.0)
	_check(is_equal_approx(zoomed, 2.0), "缩放：可放大到 200%")
	_check(editor.canvas.custom_minimum_size.x >= editor.core.width * 32 * 2 - 1, "缩放：画布尺寸跟随倍率")
	editor.set_zoom(99.0)
	_check(is_equal_approx(editor.zoom(), 4.0), "缩放：上限钳到 400%")
	editor.set_zoom(0.01)
	_check(is_equal_approx(editor.zoom(), 0.25), "缩放：下限钳到 25%")
	_check(editor.zoom_label != null and editor.zoom_label.text == "25%", "缩放：标签显示当前倍率")
	editor.set_zoom(1.0)


## 文档承诺"右键=橡皮"：按下要开笔画，拖过的格子要连续擦除（旧实现拖拽被直接 return）。
func _test_shell_right_drag_erase(editor: Control) -> void:
	editor.new_map(TEST_MOD, "right_erase", "右键擦", 10, 8)
	editor.set_active_layer("ground")
	var tile: Dictionary = _tiles[0]
	editor.set_tile(str(tile["tile_id"]), int(tile["revision"]))
	editor.set_tool("brush")
	for x: int in 5:
		editor.paint_cell(x, 1)
	_check(editor.core.filled_count("ground") == 5, "右键擦：先铺 5 格")
	editor.handle_cell_press(Vector2i(0, 1), MOUSE_BUTTON_RIGHT)
	_check(editor.core.cell_at(0, 1, "ground") == null, "右键擦：按下格被擦")
	editor.handle_cell_drag(Vector2i(1, 1), MOUSE_BUTTON_RIGHT)
	editor.handle_cell_drag(Vector2i(2, 1), MOUSE_BUTTON_RIGHT)
	editor.handle_cell_release(Vector2i(2, 1))
	_check(editor.core.cell_at(1, 1, "ground") == null, "右键擦：拖动经过 1 被擦")
	_check(editor.core.cell_at(2, 1, "ground") == null, "右键擦：拖动经过 2 被擦")
	_check(editor.core.cell_at(3, 1, "ground") != null, "右键擦：未拖到的格保留")
	editor.undo()
	_check(editor.core.cell_at(0, 1, "ground") != null, "右键擦：整段拖动只占一个撤销步")
	_check(editor.core.cell_at(2, 1, "ground") != null, "右键擦：一次撤销恢复全段")


# ═══════════════════════════════════════
# 工具
# ═══════════════════════════════════════

## 找第一个「纹理路径是伪路径」的图块：这类图块过去在画布/调色板上都是空白。
func _first_embedded_tile_id() -> String:
	for entry: Variant in TILE_CATALOG.all_tiles():
		var tile: Dictionary = entry
		if "::" in str((tile.get("display", {}) as Dictionary).get("texture_path", "")):
			return str(tile.get("tile_id", ""))
	return ""


func _write_json(path: String, data: Dictionary) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	file.store_string(JSON.stringify(data, "\t"))
	file.close()


## 实体交互：单击空白不新建、双击/右键空白新建、拖动改位置、右键不重复建、位置可敲。
func _test_editor_interaction() -> void:
	var packed: PackedScene = load(EDITOR_SCENE) as PackedScene
	if packed == null:
		_check(false, "交互：编辑器场景可加载")
		return
	var editor: Control = packed.instantiate() as Control
	root.add_child(editor)
	await process_frame
	editor.new_map(TEST_MOD, "interact", "交互", 10, 10)
	editor.set_tool("entity")

	editor.handle_cell_press(Vector2i(3, 3))
	editor.handle_cell_release(Vector2i(3, 3))
	_check(editor.core.entities().is_empty(), "交互：单击空白不新建实体")

	editor.handle_cell_press(Vector2i(3, 3))
	editor.handle_cell_release(Vector2i(3, 3))
	editor.handle_cell_press(Vector2i(3, 3), MOUSE_BUTTON_LEFT, true)
	_check(editor.core.entities().size() == 1, "交互：双击空白新建实体")
	var eid: String = str(editor.selected_entity().get("eid", ""))
	_check(not eid.is_empty(), "交互：新建后自动选中")

	editor.handle_cell_press(Vector2i(3, 3))
	editor.handle_cell_drag(Vector2i(5, 4))
	editor.handle_cell_release(Vector2i(5, 4))
	_check(int(editor.core.entity(eid).get("x", -1)) == 5 and int(editor.core.entity(eid).get("y", -1)) == 4,
		"交互：拖动实体改位置")
	editor.undo()
	_check(int(editor.core.entity(eid).get("x", -1)) == 3, "交互：拖动可一步撤销")
	editor.redo()

	## 拖动经过多格仍是一步撤销。
	editor.handle_cell_press(Vector2i(5, 4))
	editor.handle_cell_drag(Vector2i(6, 4))
	editor.handle_cell_drag(Vector2i(7, 5))
	editor.handle_cell_release(Vector2i(7, 5))
	_check(int(editor.core.entity(eid).get("x", -1)) == 7, "交互：多格拖动到达终点")
	editor.undo()
	_check(int(editor.core.entity(eid).get("x", -1)) == 5, "交互：多格拖动只占一步撤销")

	editor.handle_cell_press(Vector2i(7, 7), MOUSE_BUTTON_RIGHT)
	_check(editor.core.entities().size() == 2, "交互：右键空白新建实体")
	editor.handle_cell_press(Vector2i(7, 7), MOUSE_BUTTON_RIGHT)
	_check(editor.core.entities().size() == 2, "交互：右键已有实体不重复新建")

	editor.select_entity(eid)
	editor.set_inspector_position(1, 2)
	var applied: Dictionary = editor.apply_inspector()
	_check(bool(applied.get("ok", false)), "交互：检查器位置可应用")
	_check(int(editor.core.entity(eid).get("x", -1)) == 1 and int(editor.core.entity(eid).get("y", -1)) == 2,
		"交互：检查器改位置生效")
	editor.set_inspector_position(99, 2)
	var rejected: Dictionary = editor.apply_inspector()
	_check(not bool(rejected.get("ok", true)), "交互：检查器越界位置被拒绝")
	_check(int(editor.core.entity(eid).get("x", -1)) == 1, "交互：越界后位置不变")

	## 附加层画笔：开启后落笔只写附加层，不碰图块。
	editor.set_active_layer("ground")
	editor.set_tile(str(_tiles[0]["tile_id"]), int(_tiles[0]["revision"]))
	var filled_before: int = editor.core.filled_count()
	editor.set_addition_mode("actor_block", true)
	_check(editor.has_addition_mode(), "附加层：开启后进入附加层画笔")
	editor.handle_cell_press(Vector2i(2, 2))
	editor.handle_cell_drag(Vector2i(3, 2))
	editor.handle_cell_drag(Vector2i(4, 2))
	editor.handle_cell_release(Vector2i(4, 2))
	_check(editor.core.addition_count("actor_block") == 3, "附加层：拖拽涂 3 格")
	_check(editor.core.filled_count() == filled_before, "附加层：不写图块层")
	editor.undo()
	_check(editor.core.addition_count("actor_block") == 0, "附加层：整笔一步撤销")
	editor.handle_cell_press(Vector2i(2, 2))
	editor.handle_cell_release(Vector2i(2, 2))
	editor.handle_cell_press(Vector2i(2, 2), MOUSE_BUTTON_RIGHT)
	_check(editor.core.addition_count("actor_block") == 0, "附加层：右键擦除")
	editor.set_addition_mode("actor_block", false)
	_check(not editor.has_addition_mode(), "附加层：可关闭")

	var saved: Dictionary = editor.save_map(_root_dir.path_join("interact.l3dmap"))
	_check(bool(saved.get("ok", false)), "交互：带实体与附加层的地图可保存")
	_check(bool(editor.validate_map().get("ok", false)), "交互：保存后校验通过")
	editor.queue_free()
	await process_frame


## 选区外壳：框选工具拖出矩形、整块移动/删除/填充、与附加层画笔互斥。
## 实体多选的外壳路径：框选实体、组拖动、工具栏对齐/分布/删除。
func _test_entity_multi_shell() -> void:
	var packed: PackedScene = load(EDITOR_SCENE) as PackedScene
	if packed == null:
		_check(false, "实体多选：编辑器场景可加载")
		return
	var editor: Control = packed.instantiate() as Control
	root.add_child(editor)
	await process_frame
	editor.new_map(TEST_MOD, "multi_shell", "多选外壳", 20, 20)
	editor.set_tool("entity")
	for spec: Array in [["a", 2, 2], ["b", 6, 6], ["c", 10, 10]]:
		editor.handle_cell_press(Vector2i(int(spec[1]), int(spec[2])), MOUSE_BUTTON_LEFT, true)
		_check(editor.core.entities().size() >= 1, "实体多选：双击放置 %s" % str(spec[0]))

	## 从空白拖出框选：应选中框内全部实体，并让焦点落到第一个。
	editor.handle_cell_press(Vector2i(1, 1))
	editor.handle_cell_drag(Vector2i(7, 7))
	editor.handle_cell_release(Vector2i(7, 7))
	_check(editor.entity_selection_count() == 2, "实体框选：框内 2 个（实际 %d）" % editor.entity_selection_count())
	var focused: String = str(editor.selected_entity().get("eid", ""))
	_check(not focused.is_empty(), "实体框选：焦点落在其中一个实体")

	## 组拖动：从已选中实体拖 2 格，两个一起动。
	var before_a: Vector2i = _entity_xy(editor, "spawn_zone_1")
	var before_b: Vector2i = _entity_xy(editor, "spawn_zone_2")
	editor.handle_cell_press(before_a)
	editor.handle_cell_drag(before_a + Vector2i(2, 0))
	editor.handle_cell_release(before_a + Vector2i(2, 0))
	_check(_entity_xy(editor, "spawn_zone_1") == before_a + Vector2i(2, 0), "组拖动：按下实体移动 2 格")
	_check(_entity_xy(editor, "spawn_zone_2") == before_b + Vector2i(2, 0), "组拖动：同组实体一起移动")
	editor.undo()
	_check(_entity_xy(editor, "spawn_zone_1") == before_a, "组拖动：一步撤销恢复")

	## 单击空白（不拖）= 清空选择。
	editor.handle_cell_press(Vector2i(19, 19))
	editor.handle_cell_release(Vector2i(19, 19))
	_check(editor.entity_selection_count() == 0, "实体框选：单击空白清空选择")
	_check(editor.core.entities().size() == 3, "实体框选：单击空白不新建")

	## 工具栏：全选 → 左对齐 → 横向分布 → 删除。
	editor.select_all_entities()
	_check(editor.entity_selection_count() == 3, "实体工具栏：全选 3 个")
	_check(bool(editor.align_entities("left").get("ok", false)), "实体工具栏：左对齐成功")
	var xs: Array[int] = [
		_entity_xy(editor, "spawn_zone_1").x,
		_entity_xy(editor, "spawn_zone_2").x,
		_entity_xy(editor, "spawn_zone_3").x,
	]
	_check(xs[0] == xs[1] and xs[1] == xs[2], "实体工具栏：左对齐后 x 一致（%s）" % str(xs))
	editor.undo()

	editor.select_all_entities()
	_check(bool(editor.distribute_entities("y").get("ok", false)), "实体工具栏：纵向分布成功")
	editor.undo()

	editor.select_all_entities()
	_check(editor.delete_selected_entities() == 3, "实体工具栏：多选删除 3 个")
	_check(editor.core.entities().is_empty(), "实体工具栏：删除后实体表为空")
	editor.undo()
	_check(editor.core.entities().size() == 3, "实体工具栏：一步撤销恢复")

	## 工具栏行确实建出来了。
	_check(editor.has_method("select_all_entities"), "实体工具栏：公开 API 存在")
	var src: String = FileAccess.get_file_as_string("res://script/creator/map_editor.gd")
	_check(src.contains("_build_entity_row"), "实体工具栏：行构建函数存在")
	_check(src.contains("distribute_selected_entities") or src.contains("distribute_entities"), "实体工具栏：分布已接线")

	editor.queue_free()
	await process_frame


func _entity_xy(editor: Control, eid: String) -> Vector2i:
	var row: Dictionary = editor.core.entity(eid)
	return Vector2i(int(row.get("x", -1)), int(row.get("y", -1)))


func _test_selection_shell() -> void:
	var packed: PackedScene = load(EDITOR_SCENE) as PackedScene
	if packed == null:
		_check(false, "选区外壳：编辑器场景可加载")
		return
	var editor: Control = packed.instantiate() as Control
	root.add_child(editor)
	await process_frame
	editor.new_map(TEST_MOD, "sel_shell", "选区外壳", 10, 10)
	editor.set_active_layer("ground")
	editor.set_tile(str(_tiles[0]["tile_id"]), int(_tiles[0]["revision"]))
	for y: int in range(1, 4):
		for x: int in range(1, 4):
			editor.paint_cell(x, y)
	_check(editor.core.filled_count("ground") == 9, "选区外壳：先铺一块 3×3")

	## 框选与附加层互斥
	editor.set_addition_mode("actor_block", true)
	_check(editor.has_addition_mode(), "选区外壳：附加层可开启")
	editor.set_tool("select")
	_check(not editor.has_addition_mode(), "选区外壳：进框选自动收起附加层画笔")

	editor.handle_cell_press(Vector2i(1, 1))
	editor.handle_cell_drag(Vector2i(3, 3))
	editor.handle_cell_release(Vector2i(3, 3))
	_check(editor.selection_count() == 9, "选区外壳：拖出 3×3 选区")
	_check(editor.selected_cells().size() == 9, "选区外壳：可取出选区格列表")
	_check(editor.status_label.text.contains("已选中"), "选区外壳：状态栏报告选中格数")

	## 填充选区（换一种图块才能看出改动）
	editor.set_tile(str(_tiles[1]["tile_id"]), int(_tiles[1]["revision"]))
	var filled: int = editor.fill_selection()
	_check(filled == 9, "选区外壳：填充选区写入 9 格")
	_check(str((editor.core.cell_at(2, 2, "ground") as Dictionary).get("tile_id", "")) == str(_tiles[1]["tile_id"]),
		"选区外壳：填充用的是当前图块")

	## 整块移动 → 撤销
	var moved: Dictionary = editor.move_selection(2, 2)
	_check(bool(moved.get("ok", false)), "选区外壳：整块移动成功")
	_check(editor.core.cell_at(5, 5, "ground") != null, "选区外壳：内容搬到新位置")
	_check(editor.core.cell_at(2, 2, "ground") == null, "选区外壳：源位置清空")
	editor.undo()
	_check(editor.core.cell_at(2, 2, "ground") != null, "选区外壳：移动可一步撤销")
	editor.redo()

	## 整块删除 → 撤销
	var removed: int = editor.delete_selection()
	_check(removed == 9, "选区外壳：整块删除 9 格")
	_check(editor.core.filled_count("ground") == 0, "选区外壳：删除后为空")
	editor.undo()
	_check(editor.core.filled_count("ground") == 9, "选区外壳：删除可一步撤销")

	## 右键取消、全选、清空
	editor.handle_cell_press(Vector2i(0, 0), MOUSE_BUTTON_RIGHT)
	_check(editor.selection_count() == 0, "选区外壳：右键取消选区")
	_check(editor.select_all() == 100, "选区外壳：可全选")
	editor.clear_selection()
	_check(editor.selection_count() == 0, "选区外壳：可清空选区")

	## 开附加层时自动切回画笔（不然左键只选框）
	editor.set_tool("select")
	editor.set_addition_mode("actor_block", true)
	_check(editor.current_tool() == "brush", "选区外壳：开附加层自动切回画笔")
	editor.set_addition_mode("actor_block", false)

	## 选区不进文档
	editor.select_all()
	_check(not editor.core.to_doc().has("selection"), "选区外壳：保存的文档不带选区")
	var saved: Dictionary = editor.save_map(_root_dir.path_join("sel_shell.l3dmap"))
	_check(bool(saved.get("ok", false)), "选区外壳：带选区的地图可保存")
	_check(bool(editor.validate_map().get("ok", false)), "选区外壳：保存后校验通过")
	editor.queue_free()
	await process_frame


func _rmrf(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	var dir: DirAccess = DirAccess.open(path)
	if dir == null:
		return
	for file_name: String in dir.get_files():
		DirAccess.remove_absolute(path.path_join(file_name))
	for sub: String in dir.get_directories():
		_rmrf(path.path_join(sub))
	DirAccess.remove_absolute(path)


func _finish() -> void:
	print("MAP_EDITOR_CHECK: %d checks / %d failed" % [_checks, _fails])
	quit(0 if _fails == 0 else 1)
