extends Node

## 剧情表现回归：question 布局、全角色头像、遮罩 Z 层与渐隐、73 号纯音效门。
## 不写存档/config，不启动战役，不改作者地图数据。
const DATA := preload("res://script/story/story_script_data.gd")
var _checks: int = 0
var _failed: int = 0


func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	await _check_question()
	_check_portraits()
	await _check_map()
	_check_editor_roundtrip()
	await get_tree().process_frame
	await get_tree().process_frame
	## 让尚在播放的一次性开门音自然结束、释放播放器，避免退出时误报音源泄漏。
	await get_tree().create_timer(1.8).timeout
	_check(_checks + 1 == 49, "49条检查全部执行到结尾")
	print("STORY_PRESENTATION_RESULT checks=%d failed=%d" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)


func _check(ok: bool, message: String) -> void:
	_checks += 1
	if not ok:
		_failed += 1
		push_error("[剧情表现回归] " + message)
	else:
		print("PASS " + message)


func _check_question() -> void:
	var enemy := Node2D.new()
	enemy.add_to_group("enemy")
	add_child(enemy)
	var dlg: Node = load("res://scene/ui/choice_dialog.tscn").instantiate()
	add_child(dlg)
	dlg.call("open", "门上贴着防盗警告。\n要打开门吗？", "打开", "暂时不开")
	for i: int in 4:
		await get_tree().process_frame
	var question: Label = dlg.get_node("Root/Window/Options/Content/Question")
	var options: VBoxContainer = dlg.get_node("Root/Window/Options/Content/VBox")
	var window: Control = dlg.get_node("Root/Window")
	_check(question.text == "门上贴着防盗警告。\n要打开门吗？", "question 文字确实显示")
	_check(question.visible and question.get_theme_font_size("font_size") == 24, "问题字号24且可见")
	_check(window.size == Vector2(800, 256), "选项窗口保持800x256")
	_check(options.get_global_rect().position.y >= question.get_global_rect().end.y, "选项位于问题下方，不重叠")
	_check(window.get_global_rect().encloses(options.get_global_rect()), "问题和两行选项不溢出窗口")
	_check(enemy.process_mode == Node.PROCESS_MODE_DISABLED and not get_tree().paused, "单人选项只冻结敌人、不暂停树")
	dlg.call("_move", 1)
	_check(int(dlg.get("_index")) == 1 and question.text.contains("要打开门吗"), "切换选项不清除问题")
	dlg.call("close")
	_check(enemy.process_mode == Node.PROCESS_MODE_INHERIT and int(Global.get("_enemy_freeze_count")) == 0, "关闭选项恢复敌人")
	dlg.call("open", "", "是", "否")
	_check(not question.visible, "空question不占空白行")
	dlg.call("close")
	dlg.queue_free()
	enemy.queue_free()
	await get_tree().process_frame


func _check_portraits() -> void:
	var names: Array[String] = ["のび太", "ジャイアン", "スネ夫", "しずか", "出木杉", "安雄", "聖奈", "咲夜", "健治", "サーシャ", "ジャイ", "静香", "哆啦A梦"]
	for name_value: String in names:
		var all_valid: bool = true
		var pages: Array = DATA.compile_many(["map0030_doraemon_meet", "map0030_doraemon_quest"], name_value).get("pages", [])
		for page: Dictionary in pages:
			var face: Texture2D = DATA.resolve_portrait(page)
			all_valid = all_valid and face is AtlasTexture and face.get_size() == Vector2(96, 96)
		_check(all_valid and not pages.is_empty(), "入口剧情头像完整：" + name_value)
	_check(str(DATA.pages_for("map0030_doraemon_meet", "ジャイ")[1].get("speaker")) == "胖虎", "正式胖虎别名命中专属台词")
	_check(str(DATA.pages_for("map0030_doraemon_meet", "静香")[1].get("speaker")) == "静香", "正式静香命中专属台词")
	for key: String in ["map0031_doraemon_ask", "map0031_doraemon_give"]:
		for page: Dictionary in DATA.pages_for(key, "のび太"):
			var face: Texture2D = DATA.resolve_portrait(page)
			_check(face != null and face.get_size() == Vector2(96, 96) and page["speaker"] == "多啦A梦", "后院只保留哆啦A梦台词并带头像：" + key)
	var plain: Texture2D = DATA.resolve_portrait({"portrait": "res://art/Face/主人公顔.png"})
	_check(plain != null and plain.get_size() == Vector2(384, 384), "旧整图portrait格式保持兼容")
	_check(DATA.resolve_portrait({"portrait": null}) == null, "空头像保持兼容")


func _check_map() -> void:
	var map: Node = load("res://scene/maps/死亡岛-第三关-监狱后院.tscn").instantiate()
	map.set("session_enabled", false)
	add_child(map)
	await get_tree().process_frame
	var mask: TileMapLayer = map.get_node("一个房间内遮罩")
	var hider: Node = map.get_node("TileRegionHider_仓库遮罩")
	hider.set_process(false)
	_check(mask.z_index == 10 and not mask.z_as_relative and not mask.y_sort_enabled, "遮罩绝对Z=10且不按Y排序")
	var player: Node2D = load("res://object/player.tscn").instantiate()
	var enemy: Node2D = load("res://object/enemy.tscn").instantiate()
	_check(mask.z_index > player.z_index and mask.z_index > enemy.z_index, "遮罩高于真实玩家及敌人场景层级")
	player.free()
	enemy.free()
	hider.set("fade_duration", 0.12)
	hider.call("_apply_hide")
	## 手动推进时间，避免大图资源加载的一帧耗时超过整个淡出时长造成假回归。
	var fade: Tween = hider.get("_tween") as Tween
	fade.pause()
	fade.custom_step(0.06)
	_check(mask.visible and mask.modulate.a > 0.0 and mask.modulate.a < 1.0, "遮罩淡出有中间透明度")
	fade.custom_step(0.12)
	_check(not mask.visible, "遮罩淡出后隐藏")
	hider.call("_apply_show")
	var show_fade: Tween = hider.get("_tween") as Tween
	show_fade.pause()
	show_fade.custom_step(0.2)
	_check(mask.visible and is_equal_approx(mask.modulate.a, 1.0), "遮罩淡入后完整恢复")
	var safe: Node2D = map.get_node("DecorLayer/SafeDoor_东安全屋")
	_check(safe.position == Vector2(3504, 2880), "保留作者调整的安全门位置")
	var door: Node = map.get_node("DecorLayer/ChoiceDoor_RM2K3_E0073")
	_check(bool(door.get("sound_only")) and not bool(door.get("ask_choice")), "73号门为纯音效模式")
	_check(str(door.get("story_key")).is_empty() and str(door.get("locked_story_key")).is_empty(), "73号门解绑所有对话")
	_check((door.get("locked_sound") as AudioStream).resource_path.ends_with("カギ.ogg"), "锁门音为原作カギ")
	_check((door.get("unlock_sound") as AudioStream).resource_path.ends_with("カギ開け.ogg"), "开锁音为原作カギ開け")
	Global.quest_flags.erase("ch3_safehouse_key")
	Global.quest_flags.erase("ch3_sealed_door_open")
	door.call("_start_flow")
	_check(not bool(door.get("_opened")) and is_instance_valid(door.get_node_or_null("Body")), "无钥匙交互保留碰撞")
	_check(not Global.actions_locked and int(Global.get("_enemy_freeze_count")) == 0, "锁门音不打开对话、不锁动作、不冻结敌人")
	Global.quest_flags["ch3_safehouse_key"] = true
	door.set("unlock_delay", 0.08)
	door.call("_start_flow")
	_check(bool(door.get("_playing")) and not bool(door.get("_opened")), "解锁先播音效，开门保持间隔")
	await get_tree().create_timer(0.2).timeout
	_check(bool(door.get("_opened")) and not (door as Node2D).visible, "有钥匙开门后透明")
	_check(door.get_node_or_null("Body") == null and Global.has_quest_flag("ch3_sealed_door_open"), "开门移除碰撞且设置持久标记")
	_check(not Global.actions_locked and not get_tree().paused, "纯音效开门不锁玩家与画面")
	map.queue_free()
	await get_tree().process_frame
	await get_tree().process_frame


func _check_editor_roundtrip() -> void:
	var editor: Control = load("res://scene/story_editor.tscn").instantiate()
	add_child(editor)
	var converted: Array = editor.call("_legacy_to_entries", DATA.SCRIPTS["map0030_doraemon_quest"])
	var common: Dictionary = converted[0]
	_check(int(common.get("portrait_index", -1)) == 2, "剧情编辑器旧数据迁移保留头像格号")
	var serialized: String = JSON.stringify(converted)
	var parsed: Variant = JSON.parse_string(serialized)
	_check(parsed is Array and int(parsed[0].get("portrait_index", -1)) == 2, "头像参数JSON往返不丢失")
	var normalized: Dictionary = DATA._page_of(common)
	_check(int(normalized.get("portrait_index", -1)) == 2, "步骤编译保留头像格号")
	editor.queue_free()
