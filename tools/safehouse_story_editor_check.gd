extends Node

## 安全屋编辑针对性回归：只做内存转换/校验与只读快照，不写真实数据、存档或 config。
const DATA := preload("res://script/safehouse_dialogue_data.gd")
const BINDINGS := preload("res://script/safehouse_dialogue_bindings.gd")
const STORE := preload("res://script/tools/safehouse_story_store.gd")
const EDITOR := preload("res://script/tools/safehouse_story_editor.gd")
var _checks: int = 0
var _failed: int = 0


func _ready() -> void:
	_check(STORE.validate_dialogues(DATA.DIALOGUES).is_empty(), "原有全部台词通过严格结构校验")
	_check(STORE.validate_bindings(BINDINGS.MAP_BINDINGS, DATA.DIALOGUES).is_empty(), "实际映射表引用有效")
	_check_mapping()
	_check_roundtrip()
	_check_validation()
	_check_speakers()
	await _check_ui()
	print("SAFEHOUSE_STORY_EDITOR_RESULT checks=%d failed=%d" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)


func _check(ok: bool, message: String) -> void:
	_checks += 1
	if ok:
		print("PASS " + message)
	else:
		_failed += 1
		push_error("[安全屋编辑回归] " + message)


func _check_mapping() -> void:
	var path: String = "res://scene/maps/突袭-第一关-开头安全屋-户外.tscn"
	var death: String = "res://scene/maps/死亡岛-第一关-开头安全屋.tscn"
	var night: String = "res://scene/maps/夜行猎手-第一关-开头安全屋.tscn"
	_check(DATA.resolve_scene_key(path, {}) == "ch1_start", "旧突袭自动解析不变")
	_check(DATA.resolve_scene_key(death, {}) == "death1_start", "死亡岛优先于通用关键词")
	_check(DATA.resolve_scene_key(night, {}) == "night1_start", "夜行猎手优先于通用关键词")
	_check(DATA.resolve_scene_key(path, {path: "death1_start"}) == "death1_start", "显式绑定覆盖自动规则")
	_check(DATA.resolve_scene_key(path, {path: ""}) == "", "显式空串禁用自动台词")
	_check(DATA.resolve_scene_key(path, {path: "missing"}) == "", "悬空引用不会错误回退到自动台词")
	var custom: String = "res://scene/maps/自定义地图.tscn"
	_check(DATA.resolve_scene_key(custom, {custom: "night2_end"}) == "night2_end", "原先无台词的地图可显式绑定")
	_check(DATA.resolve_scene_key(path, BINDINGS.MAP_BINDINGS) == DATA.key_for_scene(path), "生产入口与编辑器预览共用解析器")
	for pair: Array in DATA.SCENE_KEYS:
		var legacy_path: String = "res://scene/maps/" + str(pair[0]) + ".tscn"
		_check(DATA.automatic_key_for_scene(legacy_path) == pair[1], "原有自动绑定保留：" + str(pair[0]))


func _check_roundtrip() -> void:
	var source: String = STORE.read_text(STORE.DATA_PATH)
	var source_bindings: String = STORE.read_text(STORE.BINDINGS_PATH)
	var copy: Dictionary = DATA.DIALOGUES.duplicate(true)
	copy["ch1_start"]["a"]["nobita"] = ["测试首行", "测试第二行"]
	var candidate: String = STORE.build_source(source, STORE.DATA_BEGIN, STORE.DATA_END, "DIALOGUES", copy)
	_check(not candidate.is_empty(), "生成的完整台词脚本可解析且常量一致")
	var parsed := GDScript.new()
	parsed.source_code = candidate
	_check(parsed.reload() == OK, "编辑器写入候选可重新编译")
	var result: Dictionary = parsed.get_script_constant_map().get("DIALOGUES", {})
	_check(result.get("ch1_start", {}).get("a", {}).get("nobita", []) == ["测试首行", "测试第二行"], "编辑首屏台词能往返")
	_check(result.get("death3_end") == DATA.DIALOGUES["death3_end"], "其他角色与 NPC 页未经编辑保持不变")
	_check(source.substr(source.find(STORE.DATA_END)) == candidate.substr(candidate.find(STORE.DATA_END)), "写回只替换数据块，随机规则与函数逐字保留")
	var mapping: Dictionary = {"res://scene/maps/突袭-第一关-开头安全屋-户外.tscn": "night1_start"}
	_check(not STORE.build_source(source_bindings, STORE.BINDINGS_BEGIN, STORE.BINDINGS_END, "MAP_BINDINGS", mapping).is_empty(), "纯数据映射可编译往返")
	_check(STORE.build_source(source + STORE.DATA_BEGIN, STORE.DATA_BEGIN, STORE.DATA_END, "DIALOGUES", copy).is_empty(), "重复标记拒绝写入")
	_check(STORE.build_source("extends RefCounted", STORE.DATA_BEGIN, STORE.DATA_END, "DIALOGUES", copy).is_empty(), "缺失标记拒绝写入")
	_check(STORE.read_text(STORE.DATA_PATH) == source and STORE.read_text(STORE.BINDINGS_PATH) == source_bindings, "回归不修改生产数据")
	_check(EDITOR.text_to_lines("第一句\n第二句") == ["第一句", "第二句"], "同屏多行不错误拆页")
	_check(EDITOR.text_to_lines("").is_empty(), "空台词保持无台词")
	_check(EDITOR.text_to_pages("第一页\n同屏第二行\n\n第二页") == [["第一页", "同屏第二行"], ["第二页"]], "NPC 空行分页规则正确")


func _check_validation() -> void:
	_check(not STORE.validate_dialogues({"test": {"a": {"nobita": "错误字符串"}}}).is_empty(), "拒绝非数组台词")
	_check(not STORE.validate_dialogues({"test": {"a": {"typo": ["文本"]}}}).is_empty(), "拒绝错误角色 id")
	_check(not STORE.validate_dialogues({"test": {"z": {}}}).is_empty(), "拒绝不支持的批次")
	_check(not STORE.validate_dialogues({"test": {"npc": {"a": [["文本"]]}}}).is_empty(), "NPC 缺少说话人时拒绝保存")
	_check(not STORE.validate_bindings({"user://save.tscn": "ch1_start"}, DATA.DIALOGUES, false).is_empty(), "禁止写入玩家路径作为地图")
	_check(not STORE.validate_bindings({"res://scene/maps/../错误.tscn": "ch1_start"}, DATA.DIALOGUES, false).is_empty(), "拒绝非规范地图路径")
	_check(not STORE.validate_bindings({"res://scene/maps/不存在.tscn": "ch1_start"}, DATA.DIALOGUES).is_empty(), "拒绝不存在的地图")
	_check(not STORE.validate_bindings({"res://scene/maps/测试.tscn": "bad"}, DATA.DIALOGUES, false).is_empty(), "拒绝不存在的台词 key")
	_check(STORE.validate_bindings({"res://scene/maps/测试.tscn": ""}, DATA.DIALOGUES, false).is_empty(), "空串禁用通过验证")
	_check(not STORE.save_table("user://禁止.gd", "", {}, {}).is_empty(), "保存器白名单阻止 user:// 写入")
	_check(not STORE.save_table(STORE.DATA_PATH, "过期源文本", DATA.DIALOGUES, DATA.DIALOGUES).is_empty(), "磁盘并发改动拒绝覆盖")


func _check_speakers() -> void:
	var three: Array[String] = ["nobita", "shizuka", "suneo"]
	for key: String in ["ch1_start", "night2_end", "death1_start"]:
		var valid: bool = true
		for iteration: int in 32:
			var picks: Array[String] = DATA.pick_stage_speakers(key, three, 3)
			valid = valid and picks.size() == 3 and picks[0] != picks[1]
			if key != "ch1_start":
				valid = valid and picks[2] != picks[0] and picks[2] != picks[1]
			else:
				valid = valid and picks[2].is_empty()
		_check(valid, "逐批不重复且不存在的 C 批不多出页面：" + key)
	var solo: Array[String] = ["nobita"]
	_check(DATA.pick_stage_speakers("death1_start", solo, 3) == ["nobita", "nobita", "nobita"], "单人池不足时仍按旧规则允许重复")
	_check(DATA.lines_for("ch1_start", "missing", "a").is_empty(), "角色无台词保持安静")
	_check(DATA.pages_for("ch1_start", "nobita").size() == 2, "原有 A/B 两屏仍为连续两页")
	_check(DATA.npc_pages_for("death3_end", "b").size() == 4, "固定 NPC 四屏解释完整保留")


func _check_ui() -> void:
	var editor: Control = EDITOR.new()
	add_child(editor)
	await get_tree().process_frame
	_check((editor.get("_keys") as OptionButton).item_count == DATA.DIALOGUES.size(), "安全屋编辑界面列出全部现有台词")
	var maps: ItemList = editor.get("_maps") as ItemList
	_check(maps.item_count > 12, "地图编辑列出安全屋与其他地图")
	editor.set("_key", "death3_end")
	editor.set("_stage", "b")
	editor.call("_show_dialogue")
	var npc_lines: TextEdit = editor.get("_npc_lines") as TextEdit
	_check(EDITOR.text_to_pages(npc_lines.text).size() == 4, "编辑器 NPC 四屏显示为四组")
	var before: Dictionary = DATA.DIALOGUES.duplicate(true)
	var lines_edit: TextEdit = editor.get("_lines") as TextEdit
	lines_edit.text = "仅修改内存的安全屋应答"
	lines_edit.text_changed.emit()
	_check(bool(editor.get("_data_dirty")), "修改台词即标记未保存")
	_check(DATA.DIALOGUES == before, "UI 编辑副本不污染运行时常量")
	editor.queue_free()
	await get_tree().process_frame
