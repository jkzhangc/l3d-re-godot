extends Node
## ── 架构定位 ──
## 双画布、输入偏好、标题取景、触摸布局。仅修改当前进程的内存状态。
const Prefs := preload("res://script/player_preferences.gd")
class QuietTitle extends "res://script/title_screen.gd":
	func _maybe_show_update_log_on_first_launch() -> void:
		pass

var checks := 0
var failed := 0

func check(ok: bool, message: String) -> void:
	checks += 1
	if not ok:
		failed += 1
		push_error("WIDE FAIL " + message)
	else:
		print("WIDE PASS " + message)

func frames(count := 3) -> void:
	for i in count:
		await get_tree().process_frame

func click(b: Button) -> void:
	# Android 主触点由引擎派发鼠标点击，按当前逻辑坐标命中原生控件。
	for pressed in [true, false]:
		var e := InputEventMouseButton.new()
		e.position = b.get_global_rect().get_center()
		e.button_index = MOUSE_BUTTON_LEFT
		e.pressed = pressed
		get_viewport().push_input(e, true)
		await frames()

func _ready() -> void:
	await frames()
	var p := Global.preferences
	p.reset_keys()
	p.restore(Prefs.new().to_dict())
	check(p.canvas() == Vector2i(1728, 972) and p.resolution() == Vector2i(1280, 720), "默认 16:9")
	check(p.rebind("确定键", KEY_V).is_empty() and Global.key_hint(&"确定键") == "V", "改键与提示")
	check(not p.rebind("装填键", KEY_V).is_empty(), "拒绝键位冲突")
	check(not p.rebind("选择队员2键", KEY_1).is_empty(), "拒绝 Ctrl 快捷键冲突")
	check(p.rebind("取消键", KEY_B).is_empty() and InputMap.action_get_events("取消键").size() == 2, "保留 Esc")
	var saved: Dictionary = JSON.parse_string(JSON.stringify(p.to_dict()))
	p.reset_keys()
	check(p.key_name("确定键") == "Z", "恢复原键")
	p.restore(saved)
	check(p.key_name("确定键") == "V", "配置往返")
	p.reset_keys()
	p.restore({"width":0, "fps":-40, "msaa":90, "opacity":-100})
	check(p.width == 1280 and p.fps == 0 and p.msaa == 3 and p.opacity == 15, "无效配置保护")
	p.restore(Prefs.new().to_dict())
	p.apply(get_window(), false, false)
	var tc := Global.touch_controls()
	if tc == null:
		tc = Global.TOUCH_CONTROLS_SCENE.instantiate()
		tc.name = "TouchControls"
		Global.add_child(tc)
	tc.visible = true
	var title := preload("res://scene/title_screen.tscn").instantiate()
	title.set_script(QuietTitle)
	add_child(title)
	await frames()
	check(not tc.visible and not title._world.location.is_empty(), "标题允许直接点按")
	var count := 0
	var world = title._world
	for path in CampaignData.campaign_resource_paths():
		var cd := load(path) as CampaignData
		for view in cd.title_views:
			check(world.show_view(cd, view) and world.walkers.size() == cd.title_walkers, "机位 " + str(view))
			count += 1
	check(count > 0 and get_tree().get_nodes_in_group("enemy").is_empty(), "标题无战斗实体")
	var start: Array = world.walkers.map(func(w): return w.position)
	var camera: Vector2 = world.position
	await frames(120)
	check(world.position == camera and start != world.walkers.map(func(w): return w.position), "镜头固定，丧尸在移动")
	var nav = title._nav
	# 保护字标右下角 RE 的两条底边，防止提取字形时再次丢失渐变下半部。
	var logo: Image = nav._brand.texture.get_image()
	var suffix := logo.get_region(Rect2i(294, 0, 64, 84)).get_used_rect()
	check(suffix.size.y >= 26 and suffix.end.y >= 73 and suffix.end.y < logo.get_height(), "RE 轮廓及底部留白")
	for classic in [true, false]:
		p.classic = classic
		p.apply(get_window(), false, false)
		await frames()
		var viewport := get_viewport().get_visible_rect()
		var fits := viewport.encloses(nav._brand.get_global_rect())
		for card in nav.cards:
			fits = fits and viewport.encloses(card.get_global_rect()) and not nav._brand.get_global_rect().intersects(card.get_global_rect())
		check(fits, "海报与字标 " + str(viewport))
	await click(nav.cards[1])
	check(nav.mode == 1, "点小海报切换联机")
	await click(nav._left)
	check(nav.mode == 0, "左箭头回到战役")
	await click(nav.rows[0])
	check(nav.side == 0 and nav.items[0].text == "单人战役", "战役侧栏")
	nav.dismiss()
	await click(nav.rows[1])
	var page = title._achievements_overlay
	check(page != null and not tc.visible and page._scroll.get_v_scroll_bar().max_value > page._scroll.size.y, "成就页支持滚动")
	await click(page._done)
	check(title._achievements_overlay == null and nav.visible, "成就页直接返回")
	await click(nav.rows[2])
	check(nav.side == 0 and nav.items[4].visible, "选项侧栏")
	await click(nav.items[3])
	check(title._in_settings and title._settings_panel.tab == 3, "侧展菜单直达键盘设置")
	title._settings_panel._back()
	await frames()
	await click(nav.rows[2])
	await click(nav.items[0])
	check(title._in_settings and not tc.visible, "直触打开设置")
	var settings = title._settings_panel
	await click(settings._tabs[4])
	check(settings.tab == 4 and settings._items.has("按键布局"), "切换触控页")
	await click(settings._rows[settings._items.find("按键布局")])
	check(tc.visible and tc.is_layout_edit(), "直触进入编辑")
	tc.exit_layout_edit(false)
	await frames()
	check(not tc.visible and settings._box.visible, "编辑完成回到直触设置")
	title.queue_free()
	await frames()
	check(tc.visible, "离开菜单恢复虚拟层")
	var marker := Node.new()
	marker.name = "GameInit"
	add_child(marker)
	tc._apply_mode()
	var hud := preload("res://scene/ui/combat_hud.tscn").instantiate()
	add_child(hud)
	p.opacity = 55
	p.button_size = 110
	p.stick_size = 125
	for classic in [false, true]:
		p.classic = classic
		p.apply(get_window(), false, false)
		await frames()
		tc.apply_saved_layout()
		var viewport := get_viewport().get_visible_rect()
		check(viewport.size == Vector2(p.canvas()), "实际画布 " + str(viewport))
		check(hud.hp_frame.position.x == 6 and hud.primary_icon.position.x == viewport.size.x - 256, "HUD 左右贴边")
		var attack: Control = tc.get_node("ActionPad/BtnAttack")
		check(is_equal_approx(attack.scale.x, 1.1) and is_equal_approx(attack.modulate.a, 0.55), "触控透明度与大小")
		var valid := true
		for e: Control in tc._layout_elements():
			if e.visible and not viewport.encloses(e.get_global_rect()):
				valid = false
		check(valid, "最大尺寸控件不越界")
		for pressed in [true, false]:
			var event := InputEventScreenTouch.new()
			event.index = 3
			event.position = attack.get_global_rect().get_center()
			event.pressed = pressed
			get_viewport().push_input(event, true)
			await frames()
			check(Input.is_action_pressed("确定键") == pressed, "攻击中心按下和释放 " + str(pressed))
	p.linear = true
	p.msaa = 2
	p.fps = 120
	p.apply(get_window(), false, false)
	await frames()
	check(get_window().msaa_2d == 2 and Engine.max_fps == 120, "抗锯齿与帧率")
	check(get_window().canvas_item_default_texture_filter == Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_LINEAR, "线性过滤")
	check(get_viewport().get_visible_rect().size.is_equal_approx(Vector2(Prefs.CLASSIC)), "线性模式视野保持")
	print("WIDE_RESULT checks=%d failed=%d" % [checks, failed])
	get_tree().quit(1 if failed or checks < 41 else 0)
