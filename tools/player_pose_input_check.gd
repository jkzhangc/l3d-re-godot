extends Node2D
## 真实状态机 + 键盘映射事件/ScreenTouch 操作；不写配置与存档。
const FIX = preload("res://tools/contact_fire_fixture.gd")
var p: CharacterBody2D
var tc: CanvasLayer
var failures: int = 0
var deadline: int = 0
func _ready() -> void:
	deadline = Time.get_ticks_msec() + 220000
	call_deferred("run")
func _process(_delta: float) -> void:
	if Time.get_ticks_msec() > deadline:
		push_error("POSE_PROBE deadline")
		get_tree().quit(1)
func frames(n: int = 3) -> void:
	for i in n: await get_tree().process_frame
func touch(index: int, pos: Vector2, pressed: bool) -> void:
	# 在节点 _process 前注入，与原生输入同阶段；Timer.timeout 后注入会丢失 just_pressed。
	await frames(1)
	var e := InputEventScreenTouch.new()
	e.index = index; e.position = pos; e.pressed = pressed
	get_viewport().push_input(e, true)
	Input.flush_buffered_events()
	await frames()
func drag(index: int, pos: Vector2) -> void:
	var e := InputEventScreenDrag.new()
	e.index = index; e.position = pos
	get_viewport().push_input(e, true)
	Input.flush_buffered_events()
	await frames()
func button(path: String) -> void:
	var b: Control = tc.get_node(path)
	var pos: Vector2 = b.get_global_rect().get_center()
	await touch(8, pos, true)
	await touch(8, pos, false)
func action(name_: String, pressed: bool) -> void:
	var found: bool = false
	for binding: InputEvent in InputMap.action_get_events(name_):
		if binding is InputEventKey:
			var event: InputEventKey = binding.duplicate()
			event.pressed = pressed
			event.echo = false
			Input.parse_input_event(event)
			found = true
			break
	if not found:
		failures += 1
		push_error("POSE_PROBE missing keyboard binding: " + name_)
	await frames()
func control(name_: String, mobile: bool, down: bool) -> void:
	if not mobile:
		await action(name_, down)
		return
	var paths: Dictionary = {"举起放下武器键": "ActionPad/BtnHold", "取消键": "SystemPad/BtnCancel", "确定键": "ActionPad/BtnAttack", "装填键": "ActionPad/BtnReload", "推击键": "ActionPad/BtnPush"}
	var target: Control = tc.get_node(paths[name_])
	await touch(9 if name_ == "举起放下武器键" else 8, target.get_global_rect().get_center(), down)
func tap(name_: String, mobile: bool) -> void:
	await control(name_, mobile, true)
	await control(name_, mobile, false)
func sample(label_: String, direction: Vector2, mobile: bool) -> void:
	var joy: Control = tc.get_node("Joystick")
	var center := joy.get_global_rect().get_center()
	if mobile:
		await touch(7, center, true)
		await drag(7, center + direction * 95.0)
	else:
		await action(_direction_action(direction), true)
	var rects: Array[Rect2] = []
	var start: Vector2 = p.position
	for i in 7:
		await get_tree().create_timer(0.07).timeout
		if not rects.has(p.sprite.region_rect): rects.append(p.sprite.region_rect)
	var want: int = [Vector2.DOWN, Vector2.LEFT, Vector2.RIGHT, Vector2.UP].find(direction)
	var ok: bool = p.facing == want and rects.size() > 1 and p.position.distance_to(start) > 1.0 and p._weapon_mode == label_.ends_with("/raised")
	if not ok: failures += 1
	print("POSE_PROBE %s %s face=%s expected=%s rects=%s moving=%s locked=%s dying=%s timer=%s weapon=%s state=%s" % ["PASS" if ok else "FAIL", label_, p.facing, want, rects.size(), p._moving, p.is_facing_locked(), p._is_dying, p.animation_timer.is_stopped(), p._weapon_mode, p.get_node("StateMachine").current_state_name()])
	if mobile: await touch(7, center + direction * 95.0, false)
	else: await action(_direction_action(direction), false)
	await frames()
func _direction_action(direction: Vector2) -> String:
	return {Vector2.DOWN: "下", Vector2.LEFT: "左", Vector2.RIGHT: "右", Vector2.UP: "上"}[direction]
func directions(label_: String, mobile: bool) -> void:
	for dir_: Vector2 in [Vector2.DOWN, Vector2.LEFT, Vector2.RIGHT, Vector2.UP]:
		await sample(label_, dir_, mobile)
func run() -> void:
	await frames()
	Global._run_active = false; Global._run_recorded = true
	Director.set_process(false); Director.set_physics_process(false)
	ChapterStats.set_process(false); TimedChallenge.set_process(false)
	Players.clear_seats()
	p = FIX.player(self, 1)
	p.network_controlled = false
	p._stuck_timer = -10000.0
	p.set_process(true)
	var sm: Node = p.get_node("StateMachine")
	sm.set_process(true); sm.set_physics_process(true); sm.request_state("Idle")
	var st: PlayerState = Players.get_state_for_entity(p)
	var wd: WeaponData = load("res://object/weapon_pistol.tres")
	# 仅装配姿态夹具，避免装备获取入口给真实收藏记账。
	st.equipment["primary"] = wd; st.active_weapon_slot = "primary"
	st.set_magazine_ammo(wd.item_id, wd.magazine_capacity)
	var marker := Node.new(); marker.name = "GameInit"; add_child(marker)
	tc = Global.touch_controls()
	if tc == null:
		tc = load("res://scene/ui/touch_controls.tscn").instantiate()
		Global.add_child(tc)
	tc.visible = true; tc.call("_apply_mode")
	await frames(5)
	print("POSE_PROBE START input=%s viewport=%s" % [Global.move_input(), get_viewport().get_visible_rect()])
	var saved_lock_mode: int = Global.facing_lock_mode
	var input_fps: Array[int] = []
	if not "--pose-combos-only" in OS.get_cmdline_user_args():
		input_fps.assign([15, 60])
	for fps: int in input_fps:
		Engine.max_fps = fps
		for lock_mode: int in [0, 1]:
			Global.facing_lock_mode = lock_mode
			for mobile: bool in [false, true]:
				var tag_: String = "%dfps/lock=%s/%s" % [fps, lock_mode, "touch" if mobile else "keyboard"]
				await directions(tag_ + "/ground", mobile)
				await tap("举起放下武器键", mobile)
				await get_tree().create_timer(0.8).timeout
				await directions(tag_ + "/raised", mobile)
				await control("取消键", mobile, true)
				if not p.is_facing_locked():
					failures += 1
					print("POSE_PROBE FAIL lock-input " + tag_)
				await tap("举起放下武器键", mobile)
				await control("取消键", mobile, false)
				await get_tree().create_timer(0.8).timeout
				await directions(tag_ + "/lowered", mobile)
	Engine.max_fps = 60
	for mobile: bool in [false, true]:
		for weapon_path: String in ["res://object/weapon_pistol.tres", "res://object/weapon_rifle.tres", "res://object/weapon_shotgun.tres", "res://object/weapon_knife.tres"]:
			var weapon: WeaponData = load(weapon_path)
			st.equipment["primary"] = weapon; st.active_weapon_slot = "primary"
			st.set_magazine_ammo(weapon.item_id, weapon.magazine_capacity)
			p.set_meta("weapon_skip_raise", true)
			sm.request_state(weapon.get_state_node_name())
			for key: String in ["取消键", "确定键", "装填键", "推击键"]:
				await control(key, mobile, true)
				if key == "推击键": p._should_negate_hit(1.0)
				await get_tree().create_timer(0.15).timeout
				await control(key, mobile, false)
			await get_tree().create_timer(2.5).timeout
			var settle_deadline: int = Time.get_ticks_msec() + 6000
			while Time.get_ticks_msec() < settle_deadline:
				var name_: String = sm.current_state_name()
				if name_ in ["Idle", "Walk", "Run"] or (name_ in ["Ranged", "Melee"] and sm.current_state._phase == 1): break
				await frames(1)
			print("POSE_PROBE COMBO_READY mobile=%s weapon=%s mode=%s state=%s" % [mobile, weapon.item_id, p._weapon_mode, sm.current_state_name()])
			if p._weapon_mode:
				await tap("举起放下武器键", mobile)
				await get_tree().create_timer(0.8).timeout
			print("POSE_PROBE COMBO_AFTER_LOWER mobile=%s weapon=%s mode=%s state=%s" % [mobile, weapon.item_id, p._weapon_mode, sm.current_state_name()])
			await directions("combo/%s/%s" % ["touch" if mobile else "keyboard", weapon.item_id], mobile)
	Global.facing_lock_mode = saved_lock_mode
	Engine.max_fps = 0
	print("POSE_PROBE COMPLETE failures=%d" % failures)
	p.queue_free(); await frames()
	Players.clear_seats(); await frames()
	get_tree().quit(0 if failures == 0 else 1)
