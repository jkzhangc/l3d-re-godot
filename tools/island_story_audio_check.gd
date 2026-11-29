extends Node

## 死亡岛剧情针对性回归：只读资源与内存候选，不保存剧情、地图、存档或配置。
const STORY := preload("res://script/story/story_script_data.gd")
const SAFE := preload("res://script/safehouse_dialogue_data.gd")
const STORE := preload("res://script/tools/safehouse_story_store.gd")
const EDITOR := preload("res://script/tools/safehouse_story_editor.gd")
const DIALOGUE := preload("res://scene/ui/safehouse_dialogue.tscn")
var _checks: int = 0
var _failed: int = 0
var _shown: Array[int] = []


func _ready() -> void:
	_check_story()
	_check_safehouse_data()
	_check_validation()
	await _check_dialogue()
	await _check_editor()
	print("ISLAND_STORY_AUDIO_RESULT checks=%d failed=%d" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)


func _check(ok: bool, message: String) -> void:
	_checks += 1
	if not ok:
		_failed += 1
		push_error("[死亡岛剧情回归] " + message)
	else:
		print("PASS " + message)


func _same_data(a: Variant, b: Variant) -> bool:
	# JSON将整数读成float；递归比较内容而非Dictionary的严格Variant类型。
	if (a is int or a is float) and (b is int or b is float):
		return is_equal_approx(float(a), float(b))
	if a is Dictionary and b is Dictionary:
		if a.size() != b.size():
			return false
		for key: Variant in a:
			if not b.has(key) or not _same_data(a[key], b[key]):
				return false
		return true
	if a is Array and b is Array:
		if a.size() != b.size():
			return false
		for i: int in a.size():
			if not _same_data(a[i], b[i]):
				return false
		return true
	return a == b


func _check_story() -> void:
	var steps: Array = STORY.playback_steps_for("map0030_doraemon_meet", "のび太")
	_check(steps.size() == 6, "原作65号大雄初见为音效、等待及四页")
	_check(steps[0].get("path") == "res://sound/あたり1.ogg" and steps[0].get("pitch") == 0.5 and steps[0].get("volume_db") == 0.0 and steps[0].get("pan") == 0.5, "入口首音量100、音高50、居中50")
	_check(steps[1].get("type") == "wait" and steps[1].get("seconds") == 0.5, "入口首音后等待0.5秒")
	var expected: Dictionary = {
		"のび太": [2, 9, 11, 12], "ジャイ": [2, 8, 11, 8],
		"スネ夫": [2, 4, 11, 6], "静香": [2, 1, 11, 2],
		"出木杉": [2, 3, 11, 6], "安雄": [2, 4, 11, 4], "聖奈": [2, 13, 2, 0]
	}
	for character: String in expected:
		var pages: Array = STORY.pages_for("map0030_doraemon_meet", character)
		var indices: Array = []
		for page: Dictionary in pages:
			indices.append(page.get("portrait_index"))
			var face: Texture2D = STORY.resolve_portrait(page)
			_check(face is AtlasTexture and face.get_size() == Vector2(96, 96), "原作格头像可裁切：" + character)
		_check(indices == expected[character], "初见全部表情格匹配原作：" + character)
	_check(STORY.pages_for("map0030_doraemon_meet", "静香")[1].get("portrait") == "res://art/Face/主人公顔k.png", "静香使用原作k头像表")
	for character: String in ["咲夜", "健治", "サーシャ"]:
		_check(STORY.pages_for("map0030_doraemon_meet", character).size() == 1, "原作无初见应答不补猜测fallback：" + character)
	var quest_faces: Dictionary = {"のび太": 0, "ジャイ": 10, "スネ夫": 6, "静香": 0, "出木杉": 6, "咲夜": 0, "健治": 1, "安雄": 4, "聖奈": 0, "サーシャ": 3}
	for character: String in quest_faces:
		var pages: Array = STORY.pages_for("map0030_doraemon_quest", character)
		_check(pages.size() >= 5 and pages[3].get("portrait_index") == quest_faces[character], "委托各角色应答表情格匹配原作：" + character)
	var raw: Array = STORY.SCRIPTS["map0030_doraemon_quest"]["entries"]
	var random: Dictionary = raw[-2]
	_check(random.get("type") == "random" and is_equal_approx(float(random.get("chance")), 1.0 / 3.0), "原作随机1..3等于1保留为1/3分支")
	_check(random["entries"][0].get("portrait_index") == 2 and random["entries"][1].get("portrait_index") == 11, "随机尾声两页表情格为2和11")
	for chance: float in [0.0, 1.0]:
		var branch: Dictionary = random.duplicate(true)
		branch["chance"] = chance
		var flat: Array = []
		STORY._flatten_playback([branch, raw.back()], "のび太", flat)
		_check(flat.size() == (1 if chance == 0.0 else 3), "随机分支确定边界不产生半组页面：%s" % chance)
		_check(flat.back().get("path") == "res://sound/ドア開け4.ogg" and flat.back().get("pitch") == 1.0, "尾音在随机分支外且始终最后播放")
	_check(_same_data(JSON.parse_string(JSON.stringify(STORY.SCRIPTS)), STORY.SCRIPTS), "剧情新格式JSON往返无损")
	var sequence: Script = load("res://script/story/story_sequence.gd") as Script
	var probe: Node = sequence.new()
	probe.set("story_key", "map0030_doraemon_meet")
	probe.set("follow_up_story_key", "map0030_doraemon_quest")
	var combined: Array = probe.call("_presentation_steps")
	_check(not combined.is_empty() and combined[0].get("type") == "sound" and combined[1].get("type") == "wait" and combined.back().get("path") == "res://sound/ドア開け4.ogg", "生产StorySequence保持初见与委托连播及首尾时序")
	probe.free()


func _check_safehouse_data() -> void:
	_check(SAFE.key_for_scene("res://scene/maps/死亡岛-第三关-结束安全屋.tscn") == "death3_end", "场景绑定真实death3_end")
	var indices: Array = []
	for stage: String in ["a", "b", "c"]:
		for entry: Dictionary in SAFE.npc_entries_for("death3_end", stage):
			indices.append(entry.get("portrait_index"))
			_check(STORY.resolve_portrait(entry) != null, "安全屋NPC页均有真实头像")
	_check(indices == [2, 2, 11, 2, 2, 2], "安全屋六页头像顺序匹配原作")
	var first: Dictionary = SAFE.npc_entries_for("death3_end", "a")[0]
	_check(first.get("before", []).size() == 2 and first["before"][0].get("pitch") == 0.5 and first["before"][1].get("seconds") == 0.5, "安全屋先音效再等待的元数据完整")
	var candidates: Array[String] = ["nobita", "shizuka", "bigg"]
	var picks: Array[String] = SAFE.pick_stage_speakers("death3_end", candidates, 3)
	_check(picks.size() == 3 and picks[0] != picks[1] and picks[2].is_empty(), "安全屋随机A/B去重且不凭空增加角色C")


func _check_validation() -> void:
	_check(STORE.validate_dialogues(SAFE.DIALOGUES).is_empty(), "安全屋全表通过新增结构校验")
	var npc: Dictionary = SAFE.DIALOGUES["death3_end"]["npc"]
	var original: Dictionary = SAFE.DIALOGUES["death3_end"]["npc_presentation"]
	for field: String in ["pages", "portrait_index", "path", "pitch", "volume_db", "pan", "seconds", "type", "unknown"]:
		var copy: Dictionary = original.duplicate(true)
		match field:
			"pages": copy["b"].pop_back()
			"portrait_index": copy["a"][0][field] = 16
			"path": copy["a"][0]["before"][0][field] = "user://private.ogg"
			"pitch": copy["a"][0]["before"][0][field] = "错误类型"
			"volume_db": copy["a"][0]["before"][0][field] = INF
			"pan": copy["a"][0]["before"][0][field] = 0.0
			"seconds": copy["a"][0]["before"][1][field] = -1
			"type": copy["a"][0]["before"][0][field] = "任意脚本"
			"unknown": copy["a"][0][field] = 1
		_check(not STORE.validate_npc_presentation(copy, npc).is_empty(), "拒绝不合法NPC元数据：" + field)
	var source: String = STORE.read_text(STORE.DATA_PATH)
	var candidate: String = STORE.build_source(source, STORE.DATA_BEGIN, STORE.DATA_END, "DIALOGUES", SAFE.DIALOGUES)
	_check(not candidate.is_empty(), "完整安全屋候选脚本可编译往返且不落盘")
	var json_values: Dictionary = JSON.parse_string(JSON.stringify(SAFE.DIALOGUES))
	_check(not STORE.build_source(source, STORE.DATA_BEGIN, STORE.DATA_END, "DIALOGUES", json_values).is_empty(), "JSON编辑数字转换后仍能编译安全保存候选")
	_check(STORE.read_text(STORE.DATA_PATH) == source, "回归不重写生产台词文件")


func _on_page(index: int) -> void:
	_shown.append(index)


func _check_dialogue() -> void:
	var dlg: Node = DIALOGUE.instantiate()
	add_child(dlg)
	dlg.set("cooldown_seconds", 0.0)
	dlg.connect("page_shown", _on_page)
	var entries: Array[Dictionary] = SAFE.npc_entries_for("death3_end", "a")
	entries.append_array(SAFE.npc_entries_for("death3_end", "b"))
	entries.append_array(SAFE.npc_entries_for("death3_end", "c"))
	dlg.call("open_mixed_pages", entries)
	_check(bool(dlg.call("is_open")) and not (dlg.get_node("Root/Window") as Control).visible and _shown.is_empty(), "首屏等待期间锁定但不提前显示")
	var players: Array[Node] = dlg.get_children()
	var audio_ok: bool = false
	for node: Node in players:
		if node is AudioStreamPlayer:
			var audio: AudioStreamPlayer = node as AudioStreamPlayer
			audio_ok = audio.stream.resource_path == "res://sound/あたり1.ogg" and audio.pitch_scale == 0.5 and audio.volume_db == 0.0 and audio.process_mode == Node.PROCESS_MODE_ALWAYS
	_check(audio_ok, "实际生成本地SFX播放器且音高音量与暂停模式正确")
	dlg.call("_advance")
	_check(int(dlg.get("_page_index")) == 0, "等待中确认键不会跳过首屏")
	await get_tree().create_timer(0.6).timeout
	_check(_shown == [0] and (dlg.get_node("Root/Window") as Control).visible, "等待结束仅显示一次首屏")
	for index: int in range(1, entries.size()):
		dlg.call("_advance")
		_check(int(dlg.get("_page_index")) == index and (dlg.get_node("Root/Window/Content/PortraitBox/Portrait") as TextureRect).texture != null, "安全屋首中尾页完整显示：%d" % index)
	dlg.call("close")
	_shown.clear()
	dlg.call("open_mixed_pages", entries)
	dlg.call("close")
	await get_tree().create_timer(0.6).timeout
	_check(not bool(dlg.call("is_open")) and _shown.is_empty(), "等待期间关闭后不会复活旧页面")
	dlg.queue_free()
	await get_tree().process_frame


func _check_editor() -> void:
	var editor: Control = EDITOR.new()
	add_child(editor)
	editor.set("_key", "death3_end")
	editor.call("_show_dialogue")
	var text: TextEdit = editor.get("_npc_presentation") as TextEdit
	var value: Variant = JSON.parse_string(text.text)
	_check(_same_data(value, SAFE.DIALOGUES["death3_end"]["npc_presentation"]), "编辑器完整展示a/b/c元数据")
	_check((editor.get("_tabs") as TabContainer).get_child(0) is ScrollContainer, "新增元数据区域使用滚动布局不挤出窗口")
	text.text = "{错误JSON"
	text.text_changed.emit()
	editor.set("_key", "ch1_start")
	editor.call("_show_dialogue")
	editor.set("_key", "death3_end")
	editor.call("_show_dialogue")
	_check(text.text == "{错误JSON" and not (editor.get("_presentation_errors") as Dictionary).is_empty(), "无效元数据跨key切换保留草稿并阻止保存")
	text.text = JSON.stringify(SAFE.DIALOGUES["death3_end"]["npc_presentation"])
	text.text_changed.emit()
	_check((editor.get("_presentation_errors") as Dictionary).is_empty(), "修正JSON后可继续保存")
	_check(_same_data((editor.get("_dialogues") as Dictionary)["death3_end"], SAFE.DIALOGUES["death3_end"]), "编辑器元数据修正往返不丢台词、角色或音效")
	editor.queue_free()
	await get_tree().process_frame
