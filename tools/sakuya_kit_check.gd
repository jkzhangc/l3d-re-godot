extends Node

## 咲夜（桜井咲夜）专属机制回归（2026-12-30）
##   ① 角色资源：固定副装备レッドクイーン、TP 不自动回复、SA / 觉醒 / 反击配置
##   ② イクシード：丢弃键蓄力 3 层、红后斩击消耗 1 层变炎属性
##   ③ 挑発：辅助品槽为空 + 举武器 → 附近敌人数量 ×5 TP
##   ④ 伤害积攒 TP：50 伤害 +1（ウィルス活性化中/ショウダウン中不积攒）
##   ⑤ ウィルス活性化：TP 持续消耗、格斗 ×3、被伤 ×0.5、回血
##   ⑥ ハイキック反击：前方超推 + TP +2
##   ⑦ デビルブリンガー：抓取 → 前投/背投，动作中无敌
##   ⑧ ショウダウン：连段第 2 段结束前按推击预约 → 第 2 段结束直接发动，前摇可打断，之后无敌多段
##   ⑨ マキシマムベッド：长按三段蓄力，消耗 5 TP 放冲击波
##   ⑩ 二刀流：打刀伤害 ×1.25
## 用法：godot --headless --path . res://tools/sakuya_kit_check.tscn

const PLAYER_SCENE := preload("res://object/player.tscn")
const SAKUYA_PATH := "res://object/character_sakuya.tres"
const RED_QUEEN_PATH := "res://object/weapon_red_queen.tres"
const UCHI_PATH := "res://object/weapon_uchigatana.tres"
const WHITELIST := preload("res://script/network_whitelist.gd")
const CATALOG := preload("res://script/item_catalog_data.gd")
const SHOWDOWN_CONFIG := preload("res://script/showdown_config.gd")
const SHOWDOWN_FX_ENTRY := preload("res://script/showdown_fx_entry.gd")

var _fail: int = 0


class FakeEnemy extends Node2D:
	var _is_dead: bool = false
	var _is_dying: bool = false
	var current_hp: float = 1000.0
	var last_damage: float = 0.0
	var last_knockback: float = 0.0
	var last_element: int = -1
	var last_direction: Vector2 = Vector2.ZERO
	var hit_count: int = 0
	func take_damage(damage: float, knockback_force: float = 0.0, direction: Vector2 = Vector2.ZERO,
			_headshot: bool = false, _knockback_stun: float = 0.0, _hitstun: float = 0.0,
			_source_id: int = 0, element: int = 0, _explosive: bool = false, _keep: bool = false) -> void:
		hit_count += 1
		last_damage = damage
		last_knockback = knockback_force
		last_element = element
		last_direction = direction
		current_hp = maxf(0.0, current_hp - damage)
	func is_special_enemy() -> bool:
		return false


func _check(label: String, got, want) -> void:
	var ok: bool = false
	if (got is float or got is int) and (want is float or want is int):
		ok = absf(float(got) - float(want)) <= 0.001
	else:
		ok = is_same(got, want)
	if ok:
		print("  OK   %s = %s" % [label, str(got)])
	else:
		_fail += 1
		print("  FAIL %s = %s（期望 %s）" % [label, str(got), str(want)])


func _check_range(label: String, got: float, lo: float, hi: float) -> void:
	if got >= lo and got <= hi:
		print("  OK   %s = %.2f（%.1f~%.1f）" % [label, got, lo, hi])
		return
	_fail += 1
	print("  FAIL %s = %.2f（期望 %.1f~%.1f）" % [label, got, lo, hi])


func _make_enemy(pos: Vector2, hp: float = 1000.0) -> FakeEnemy:
	var e: FakeEnemy = FakeEnemy.new()
	e.current_hp = hp
	e.global_position = pos
	e.add_to_group("enemy")
	add_child(e)
	return e


## 让咲夜进入武器连段第 2 段（出招中，尚未结束）：段1 → 快进 → 段2。
func _enter_combo_stage2(pl: Node, svc: RefCounted, wd: WeaponData) -> void:
	svc.call("reset_transient")
	pl.call("sakuya_try_red_slash", wd)
	svc.set("_combo_ready_msec", 0)
	(svc.get("_pending_hits") as Array).clear()
	pl.call("sakuya_try_red_slash", wd)
	(svc.get("_pending_hits") as Array).clear()
	svc.set("_busy_until_msec", 0)


## 快进到第 2 段结束并驱动一次服务 update。
func _finish_combo_stage2(svc: RefCounted) -> void:
	svc.set("_combo_ready_msec", Time.get_ticks_msec() - 1)
	svc.call("update", 0.0, false)


func _ready() -> void:
	var director: Node = get_node_or_null("/root/Director")
	if director != null:
		director.set("auto_spawn_enabled", false)
	await get_tree().process_frame

	var cd: CharacterData = load(SAKUYA_PATH) as CharacterData
	var rq: WeaponData = load(RED_QUEEN_PATH) as WeaponData
	var uchi: WeaponData = load(UCHI_PATH) as WeaponData
	_check("角色资源可加载", cd != null, true)
	_check("レッドクイーン可加载", rq != null, true)
	if cd == null or rq == null:
		print("\n失败 %d 项" % (_fail + 1))
		get_tree().quit(1)
		return

	print("=== 1) 角色资源 ===")
	_check("character_id = sakuya", cd.character_id, "sakuya")
	_check("is_female = true", cd.is_female, true)
	_check("TP 不自动回复（interval = 0）", cd.tp_regen_interval, 0.0)
	_check("initial_weapon 为空（由固定副装备出战）", cd.initial_weapon == null, true)
	_check("innate_secondary = レッドクイーン", cd.innate_secondary == rq, true)
	_check("技能数 = 1", cd.skills.size(), 1)
	if cd.skills.size() > 0:
		_check("SA 技能 = デビルブリンガー", cd.skills[0].skill_id, "sa_devil_bringer")
		_check("SA skill_type = SA_DEVIL_BRINGER", cd.skills[0].skill_type, SkillData.SkillType.SA_DEVIL_BRINGER)
		_check("SA TP 消耗 = 0", cd.skills[0].tp_cost, 0)
	_check("counter_type = high_kick", cd.counter_type, "high_kick")
	_check("awaken_type = virus", cd.awaken_type, "virus")
	_check("taunt_enabled", cd.taunt_enabled, true)
	_check("tp_gain_damage_threshold = 50", cd.tp_gain_damage_threshold, 50.0)
	_check("exceed_max_charges = 3", cd.exceed_max_charges, 3)
	_check("virus_melee_mult = 3", cd.virus_melee_mult, 3.0)
	_check("virus_incoming_scale = 0.5", cd.virus_incoming_scale, 0.5)
	_check("头像非空", cd.portrait != null, true)
	_check("头像裁切可取出", cd.portrait_texture() != null, true)
	_check("レッドクイーン可装备（有图）", cd.can_use_weapon(rq), true)
	_check("打刀可装备（有图）", cd.can_use_weapon(uchi), true)
	_check("手枪可装备", cd.can_use_weapon(load("res://object/weapon_pistol.tres")), true)
	_check("空气炮不可装备", cd.can_use_weapon(load("res://object/weapon_air_cannon.tres")), false)
	_check("联机白名单含 red_queen", WHITELIST.weapon_by_id("red_queen") == rq, true)
	_check("初始红后行走图为单持", cd.get_weapon_walk_texture("RedQueen") != null \
		and not cd.get_weapon_walk_texture("RedQueen").resource_path.contains("近接武器B"), true)
	var smg: WeaponData = load("res://object/weapon_smg.tres") as WeaponData
	_check("冲锋枪双持交替开启（咲夜）", smg.has_alternate_shot(cd), true)
	_check("双持第二发枪口偏移不同", smg.get_shot_bullet_spawn_offset(cd, 0, 0) \
		!= smg.get_shot_bullet_spawn_offset(cd, 0, 1), true)
	## 觉醒形态切换专属武器（赤姫 / 閻魔刀）
	var rp: WeaponData = load("res://object/weapon_red_princess.tres") as WeaponData
	var enma: WeaponData = load("res://object/weapon_enma_blade.tres") as WeaponData
	_check("赤姫可加载", rp != null, true)
	_check("閻魔刀可加载", enma != null, true)
	if rp != null and enma != null:
		_check("awaken_main_weapon = 赤姫", cd.awaken_main_weapon == rp, true)
		_check("awaken_offhand_weapon = 閻魔刀", cd.awaken_offhand_weapon == enma, true)
		_check("赤姫有第一击武器动作图", rp.get_melee_weapon_sprite(false) != null, true)
		_check("赤姫有第二击武器动作图", rp.get_melee_weapon_sprite(true) != null, true)
		_check("赤姫有炎强化动作图", rp.get_melee_weapon_sprite(false, true) != null, true)
		_check("閻魔刀有副手动作图", enma.get_melee_weapon_sprite(false) != null, true)
		_check("咲夜有红公主双持行走图", cd.get_weapon_walk_texture("RedPrincess") != null, true)
		_check("咲夜觉醒双持攻击图存在", cd.get_weapon_attack_walk_texture("RedPrincess") != null, true)
		_check("联机白名单含 red_princess", WHITELIST.weapon_by_id("red_princess") == rp, true)
		_check("联机白名单含 enma_blade", WHITELIST.weapon_by_id("enma_blade") == enma, true)
	var in_catalog: bool = false
	for e: Dictionary in CATALOG.ENTRIES:
		if str(e.get("id", "")) == "red_queen":
			in_catalog = true
	_check("物品总表含 red_queen", in_catalog, true)

	print("=== 2) 初始出战：固定副装备派生 ===")
	var state: PlayerState = PlayerState.new()
	state.init_from_character(cd.duplicate(), SAKUYA_PATH)
	_check("active_weapon_slot = secondary", state.active_weapon_slot, "secondary")
	_check("装备槽不占用（固定装备）", state.get_equipped_weapon("primary") == null \
		and state.get_equipped_weapon("secondary") == null, true)
	_check("当前武器 = レッドクイーン", state.get_active_weapon() == rq, true)
	_check("初始 TP = 100", state.current_tp, 100)
	var no_auto: bool = cd.tp_regen_interval <= 0.0
	_check("TP 无自动回复", no_auto, true)
	## 专属固定装备保护：副武器槽被红后占用且不可替换/不可写入
	var pistol: WeaponData = load("res://object/weapon_pistol.tres") as WeaponData
	_check("副武器槽视为固定占用", state.is_innate_locked_slot("secondary"), true)
	_check("拾取副武器改放空的主武器槽", state.resolve_weapon_slot(pistol), "primary")
	state.equip_weapon_in_slot(pistol, "secondary")
	_check("固定副槽拒绝写入其它武器", state.get_equipped_weapon("secondary") == null, true)
	_check("当前武器仍是レッドクイーン", state.get_active_weapon() == rq, true)

	print("=== 3) 玩家实体与服务 ===")
	var player: Node2D = PLAYER_SCENE.instantiate()
	add_child(player)
	await get_tree().process_frame
	var sakuya: CharacterData = (cd as CharacterData).duplicate()
	player.set("current_character", sakuya)
	var pst: PlayerState = Players.get_state_for_entity(player)
	_check("拿到 PlayerState", pst != null, true)
	if pst == null:
		print("\n失败 %d 项" % (_fail + 1))
		get_tree().quit(1)
		return
	pst.character = sakuya
	pst.equipment = {"primary": null, "secondary": null}
	pst.active_weapon_slot = "secondary"
	pst.current_hp = float(sakuya.get_effective_max_hp())
	player.set("current_hp", pst.current_hp)
	var svc: RefCounted = player.get("_sakuya")
	player.call("enter_weapon_mode", rq)
	player.call("update_facing", Vector2.RIGHT)
	_check("举着レッドクイーン", player.call("is_weapon_mode_active"), true)

	print("=== 4) イクシード：丢弃键蓄力 ===")
	_check("初始蓄力 0", pst.sakuya_exceed_charges, 0)
	_check("按丢弃键（1层）", player.call("sakuya_try_charge_exceed"), true)
	_check("蓄力 1", pst.sakuya_exceed_charges, 1)
	player.call("sakuya_try_charge_exceed")
	player.call("sakuya_try_charge_exceed")
	_check("蓄力 3（上限）", pst.sakuya_exceed_charges, 3)
	player.call("sakuya_try_charge_exceed")
	_check("满层不再增加", pst.sakuya_exceed_charges, 3)
	_check("消耗 1 层成功", player.call("sakuya_consume_exceed_charge"), true)
	_check("剩 2 层", pst.sakuya_exceed_charges, 2)

	print("=== 5) 挑発：附近敌人数量 ×5 TP ===")
	pst.support_item = null
	pst.current_tp = 0
	var near1: FakeEnemy = _make_enemy(Vector2(60, 0))
	var near2: FakeEnemy = _make_enemy(Vector2(-50, 30))
	var far1: FakeEnemy = _make_enemy(Vector2(400, 0))
	## use_support_item 里 intercept：无辅助品 + 举武器 → 挑発
	var used: bool = bool(player.call("use_support_item"))
	_check("无辅助品时辅助品键触发挑発", used, true)
	_check("2 个近敌 → TP +10", pst.current_tp, 10)
	near1.free()
	near2.free()
	far1.free()

	print("=== 6) 伤害积攒 TP（50 伤害 +1） ===")
	pst.current_tp = 0
	pst.sakuya_tp_damage_accum = 0.0
	player.set("_awaken_active", false)
	player.call("sakuya_on_damage_dealt", 49.0)
	_check("49 伤害不加 TP", pst.current_tp, 0)
	player.call("sakuya_on_damage_dealt", 1.0)
	_check("累计 50 伤害 → TP +1", pst.current_tp, 1)
	player.call("sakuya_on_damage_dealt", 100.0)
	_check("再 100 伤害 → TP +3", pst.current_tp, 3)

	print("=== 7) ハイキック反击 ===")
	pst.current_tp = 10
	var target: FakeEnemy = _make_enemy(Vector2(40, 0))
	player.set("_counter_cooldown_until_msec", 0)
	player.call("_try_counter")
	_check("反击命中 1 次", target.hit_count, 1)
	_check_range("反击伤害 = 固定 30（空手，原作 #356）", target.last_damage, 29.5, 30.5)
	_check("反击 TP +2", pst.current_tp, 12)
	target.free()

	print("=== 8) ウィルス活性化（觉醒） ===")
	pst.current_tp = 100
	player.set("_awaken_active", false)
	_check("觉醒发动成功", bool(player.call("_activate_awaken_core")), true)
	_check("觉醒生效", bool(player.call("is_awaken_active")), true)
	svc.call("update", 0.0, false)
	_check("觉醒形态切换标志", pst.awaken_form_active, true)
	_check("觉醒右手主武器 = 赤姫", pst.get_active_weapon() == rp, true)
	_check("觉醒左手副武器 = 閻魔刀", pst.get_combat_weapon("primary") == enma, true)
	_check("副手武器接口 = 閻魔刀", player.call("get_offhand_weapon") == enma, true)
	_check("觉醒形态切换后手持武器 = 赤姫", player.get("_weapon_data") == rp, true)
	_check("觉醒射击倍率 = 1（不强化射击）", float(player.call("get_awaken_damage_mult")), 1.0)
	_check("格斗倍率（赤姫）= 3", float(player.call("sakuya_get_melee_damage_mult", rp)), 3.0)
	_check("格斗倍率（红后）= 3", float(player.call("sakuya_get_melee_damage_mult", rq)), 3.0)
	## 受伤减半：HP=150 吃 100 → 实际 50
	player.set("current_hp", 150.0)
	pst.current_hp = 150.0
	player.call("take_damage", 100.0, 0.0, Vector2.RIGHT, false, 0.0, 0.0, 0, 0, false)
	_check("ウィルス活性化中受伤 ×0.5", float(player.get("current_hp")), 100.0)
	## TP 持续消耗 / HP 回复（各推进 1 秒）
	pst.current_tp = 50
	player.call("_update_awaken", 1.0)
	_check("1 秒 TP -4", pst.current_tp, 46)
	player.set("current_hp", 100.0)
	pst.current_hp = 100.0
	svc.call("update", 1.0, false)
	_check("1 秒 HP +4", float(player.get("current_hp")), 104.0)
	## ウィルス活性化中不积攒伤害 TP
	pst.current_tp = 10
	pst.sakuya_tp_damage_accum = 0.0
	player.call("sakuya_on_damage_dealt", 100.0)
	_check("觉醒中伤害不积攒 TP", pst.current_tp, 10)
	## 二刀流：打刀 ×1.25（在病毒倍率之上）
	_check("二刀流倍率 = 3 × 1.25", float(player.call("sakuya_get_melee_damage_mult", uchi)), 3.75)
	player.call("deactivate_awaken")
	svc.call("update", 0.0, false)
	_check("觉醒解除", bool(player.call("is_awaken_active")), false)
	_check("觉醒形态还原", pst.awaken_form_active, false)
	_check("还原后主武器 = レッドクイーン", pst.get_active_weapon() == rq, true)
	_check("还原后副手武器为空", player.call("get_offhand_weapon") == null, true)
	_check("解除后二刀流倍率 = 1.25", float(player.call("sakuya_get_melee_damage_mult", uchi)), 1.25)

	print("=== 9) デビルブリンガー ===")
	pst.current_tp = 0
	var grabber: FakeEnemy = _make_enemy(Vector2(50, 0))
	var skill: SkillData = sakuya.skills[0]
	player.call("enter_weapon_mode", rq)
	player.call("sakuya_start_devil_bringer", skill)
	_check("抓取成功", bool(player.call("sakuya_is_grabbing")), true)
	_check("抓取时无敌", bool(player.call("sakuya_is_invincible")), true)
	_check("抓取拖行允许移动", bool(player.call("sakuya_locks_movement")), false)
	_check("按住方向时朝向 = 右", player.call("get_facing_vector"), Vector2.RIGHT)
	svc.call("update", 0.016, false)
	var expect_pos: Vector2 = (player as Node2D).global_position + Vector2(26, 0)
	_check("目标被拉到面前", grabber.global_position.distance_to(expect_pos) < 4.0, true)
	svc.call("_throw_grab", true)
	_check("投掷后不再抓取", bool(player.call("sakuya_is_grabbing")), false)
	_check("投掷飞行中禁止移动", bool(player.call("sakuya_locks_movement")), true)
	var pending_front: Array = svc.get("_pending_throws")
	_check("前投飞行轨迹已调度", pending_front.size(), 1)
	if pending_front.size() > 0:
		(pending_front[0] as Dictionary)["start_msec"] = Time.get_ticks_msec() - 400
	svc.call("update", 0.0, false)
	_check("前投落地后清空轨迹", (svc.get("_pending_throws") as Array).size(), 0)
	_check("前投伤害命中", grabber.hit_count >= 1, true)
	_check_range("投掷伤害 = 攻击×8", grabber.last_damage, 110.0, 114.0)
	var forward_end: Vector2 = (player as Node2D).global_position + Vector2(92, 0)
	_check("前投落点在玩家前方", grabber.global_position.distance_to(forward_end) < 4.0, true)
	_check("投掷收招仍无敌", bool(player.call("sakuya_is_invincible")), true)
	grabber.free()
	## 背投：目标应被扔到玩家背后并有飞行轨迹
	var back_target: FakeEnemy = _make_enemy(Vector2(45, 0))
	player.call("sakuya_start_devil_bringer", skill)
	svc.call("update", 0.016, false)
	svc.call("_throw_grab", false)
	var pending_back: Array = svc.get("_pending_throws")
	_check("背投飞行轨迹已调度", pending_back.size(), 1)
	if pending_back.size() > 0:
		(pending_back[0] as Dictionary)["start_msec"] = Time.get_ticks_msec() - 400
	svc.call("update", 0.0, false)
	var behind_end: Vector2 = (player as Node2D).global_position + Vector2(-82, 0)
	_check("背投落点在玩家背后", back_target.global_position.distance_to(behind_end) < 4.0, true)
	_check("背投命中并朝背后击退", back_target.last_direction.x < -0.5, true)
	back_target.free()
	## 没有目标时 SA 失败（挥空）
	var none: bool = bool(player.call("sakuya_start_devil_bringer", skill))
	_check("无目标不进入抓取", none, false)

	print("=== 10) ショウダウン（连段第 2 段结束前按推击 → 第 2 段结束直接发动） ===")
	pst.current_tp = 100
	pst.sakuya_exceed_charges = 0
	## 清掉上一段投掷收招的短暂锁定（测试不等待真实时间）
	svc.set("_busy_until_msec", 0)
	svc.set("_invincible_until_msec", 0)
	svc.set("_invincible_from_msec", 0)
	player.call("enter_weapon_mode", rq)
	player.call("_activate_awaken_core")
	svc.call("update", 0.0, false)
	_check("ショウダウン时已切换赤姫", pst.get_active_weapon() == rp, true)
	player.set("current_hp", 150.0)
	pst.current_hp = 150.0
	var dummy: FakeEnemy = _make_enemy(Vector2(50, 0), 2000.0)
	player.call("update_facing", Vector2.RIGHT)
	_enter_combo_stage2(player, svc, rp)
	_check("第 2 段出招中（阶段 2）", int(svc.get("_slash_stage")), 2)
	_check("第 2 段结束前按推击 → 预约成功（消费推击键）", bool(player.call("sakuya_try_buffer_showdown")), true)
	_check("预约后尚未立刻发动（等第 2 段结束）", bool(svc.get("_showdown_in_progress")), false)
	_finish_combo_stage2(svc)
	_check("第 2 段结束 → 直接发动ショウダウン", bool(svc.get("_showdown_in_progress")), true)
	_check("进入动作锁定", bool(player.call("sakuya_is_busy")), true)
	## 前摇期间未无敌、受击取消
	_check("前摇未无敌", bool(player.call("sakuya_is_invincible")), false)
	svc.call("on_incoming_hit")
	_check("觉醒中前摇受击不取消（锁定保持）", bool(player.call("sakuya_is_busy")), true)
	## 再发动并推进到无敌帧
	_enter_combo_stage2(player, svc, rp)
	_check("再次预约（觉醒）", bool(player.call("sakuya_try_buffer_showdown")), true)
	_finish_combo_stage2(svc)
	_check("再次发动成功", bool(svc.get("_showdown_in_progress")), true)
	svc.set("_showdown_startup_until_msec", Time.get_ticks_msec() - 1)
	svc.set("_invincible_from_msec", Time.get_ticks_msec() - 1)
	_check("发动后无敌", bool(player.call("sakuya_is_invincible")), true)
	## 立即执行全部调度命中
	var hits: Array = svc.get("_pending_hits")
	_check("调度 6 段命中", hits.size(), 6)
	if hits.size() > 0:
		var first: Dictionary = (hits[0] as Dictionary).duplicate()
		svc.call("_run_scheduled_hit", first)
		_check_range("第一段伤害 = 赤姫攻击230×3(觉醒)×2.0", dummy.last_damage, 1379.0, 1381.0)
	dummy.free()
	(svc.get("_pending_hits") as Array).clear()
	svc.set("_showdown_in_progress", false)
	svc.set("_invincible_until_msec", 0)
	svc.set("_invincible_from_msec", 0)
	svc.set("_busy_until_msec", 0)
	player.call("deactivate_awaken")
	svc.call("update", 0.0, false)
	_check("ショウダウン后还原红后", pst.get_active_weapon() == rq, true)

	print("=== 10.2) 搓招连段数据驱动（WeaponData.showdown / ShowdownConfig） ===")
	var rq_cfg: Resource = rq.showdown
	var fists_data: WeaponData = load("res://object/player_fists.tres") as WeaponData
	_check("红后已配置搓招连段", rq_cfg != null, true)
	_check("赤姫已配置搓招连段", rp.showdown != null, true)
	_check("拳未配置搓招连段", fists_data.showdown == null, true)
	var def_cfg: SHOWDOWN_CONFIG = SHOWDOWN_CONFIG.new()
	_check("ShowdownConfig 默认值：前摇 800 / 后摇 600 / 单帧 140 / 6 段 / 自动总长 2240 / 半径 122",
		"%d,%d,%d,%d,%d,%d" % [def_cfg.startup_msec, def_cfg.recovery_msec, def_cfg.frame_msec,
		def_cfg.get_hit_count(), def_cfg.get_full_duration_msec(), roundi(def_cfg.radius)],
		"800,600,140,6,2240,122")
	if rq_cfg != null:
		## 作者可在编辑器里调时序/倍率（不写死具体数值），只查配置完整可用。
		_check("红后搓招连段配置完整（命中段数 ≥ 1、半径 > 0）",
			int(rq_cfg.call("get_hit_count")) >= 1 and float(rq_cfg.get("radius")) > 0.0, true)
	var custom_cfg: SHOWDOWN_CONFIG = SHOWDOWN_CONFIG.new()
	custom_cfg.startup_msec = 300
	custom_cfg.recovery_msec = 150
	custom_cfg.frame_msec = 90
	custom_cfg.radius = 80.0
	var custom_mults: Array[float] = [1.0, 2.0, 3.0]
	custom_cfg.hit_damage_mults = custom_mults
	custom_cfg.char_sequence = [3, 4, 5, 7, 8, 9] as Array[int]
	custom_cfg.hit_frames = [] as Array[int]
	custom_cfg.fx_seq_cols = {0: 0, 1: 1} as Dictionary
	custom_cfg.fx_offset = Vector2(5, 6)
	_check("命中帧留空自动均分（6 步 3 段 → 步 0/2/4）",
		"%d,%d,%d" % [custom_cfg.get_hit_frame(0), custom_cfg.get_hit_frame(1), custom_cfg.get_hit_frame(2)],
		"0,2,4")
	_check("命中时刻 = 前摇 300 + 命中步号×90（300/480/660）",
		"%d,%d,%d" % [custom_cfg.get_hit_time_msec(0), custom_cfg.get_hit_time_msec(1),
			custom_cfg.get_hit_time_msec(2)], "300,480,660")
	_check("总时长自动计算 = 前摇 300 + 6步×90 + 后摇 150 = 990", custom_cfg.get_full_duration_msec(), 990)
	var explicit_cfg: SHOWDOWN_CONFIG = SHOWDOWN_CONFIG.new()
	explicit_cfg.startup_msec = 100
	explicit_cfg.frame_msec = 50
	explicit_cfg.recovery_msec = 0
	explicit_cfg.char_sequence = [6, 7, 7] as Array[int]
	explicit_cfg.hit_damage_mults = [1.0, 2.0, 3.0] as Array[float]
	explicit_cfg.hit_frames = [2, 0, 9] as Array[int]
	_check("命中帧数组指定序列帧（段数=命中帧条数；越界钳到末步）",
		"%d,%d,%d,%d" % [explicit_cfg.get_hit_count(), explicit_cfg.get_hit_frame(0),
			explicit_cfg.get_hit_frame(1), explicit_cfg.get_hit_frame(2)], "3,2,0,2")
	_check("命中帧时刻按步号×单帧时长：200 / 100 / 200",
		"%d,%d,%d" % [explicit_cfg.get_hit_time_msec(0), explicit_cfg.get_hit_time_msec(1),
			explicit_cfg.get_hit_time_msec(2)], "200,100,200")
	_check("总时长仍按整个序列步数自动算 = 100 + 3×50 + 0 = 250", explicit_cfg.get_full_duration_msec(), 250)
	rq.showdown = custom_cfg
	pst.active_weapon_slot = "secondary"
	_enter_combo_stage2(player, svc, rq)
	_check("改配置后仍可预约", bool(player.call("sakuya_try_buffer_showdown")), true)
	_finish_combo_stage2(svc)
	var now_ms: int = Time.get_ticks_msec()
	_check("表现配置：角色动作序列来自配置 [3,4,5,7,8,9]", str(svc.get("_pose_seq")), str([3, 4, 5, 7, 8, 9]))
	_check("表现配置：角色动作每帧 90ms", int(svc.get("_pose_frame_ms")), 90)
	_check("动作序列固定播一遍（不循环，后摇保持末帧）", bool(svc.get("_pose_loop")), false)
	_check("前摇期间不播放动作序列（延迟 300ms 起播）",
		int(svc.get("_pose_start_msec")) - now_ms >= 250 and int(svc.get("_pose_start_msec")) - now_ms <= 310, true)
	_check("前摇期角色无动作覆盖（未 set_special_anim_override）", player.get("_special_anim_texture") == null, true)
	_check("整段锁定到自动总时长（≈990ms）",
		int(svc.get("_pose_until_msec")) - now_ms >= 940 and int(svc.get("_pose_until_msec")) - now_ms <= 1010, true)
	var sd_fx_anims: Array = svc.get("_fx_anims")
	_check("表现配置：斩击图集已生成", sd_fx_anims.size(), 1)
	if sd_fx_anims.size() > 0:
		var fa: Dictionary = sd_fx_anims[0] as Dictionary
		_check("表现配置：图集走字典驱动（mode=dict）", str(fa.get("mode", "")), "dict")
		_check("表现配置：列映射字典来自配置", str(fa.get("seq_cols", {})), str({0: 0, 1: 1}))
		_check("表现配置：角色动作步长 = 配置 90ms", int((fa.get("char_step", {}) as Dictionary).get("frame_msec", 0)), 90)
		_check("表现配置：图集跟随前摇结束起播 + 不循环 + 总时长兜底", 
			int((fa.get("char_step", {}) as Dictionary).get("start", 0)) == int(svc.get("_pose_start_msec"))
			and not bool((fa.get("char_step", {}) as Dictionary).get("loop", true)) and int(fa.get("ttl", 0)) == 990, true)
		_check("前摇期间图集隐藏（未到 appear）", (fa.get("node") as Sprite2D).visible, false)
		_check("表现配置：图集无定时字段（帧数/每帧/循环已移除）",
			fa.get("cols") == null and fa.get("col_ms") == null and fa.get("loop") == null, true)
	## 后摇保持最后一帧：把起播时间往前拨到序列结束后（后摇中）再刷新姿态
	svc.set("_pose_start_msec", now_ms - (6 * 90 + 100))
	svc.call("_update_pose", now_ms)
	_check("后摇保持动作序列最后一帧（char_idx=9）", int(player.get("_special_anim_char_idx")), 9)
	svc.set("_pose_start_msec", now_ms - 40)
	svc.call("_update_pose", now_ms)
	_check("前摇结束即时播放第 1 帧（步 0 → char_idx=3）", int(player.get("_special_anim_char_idx")), 3)
	var ch_hits: Array = svc.get("_pending_hits")
	_check("改配置后按配置段数调度（3 段）", ch_hits.size(), 3)
	if ch_hits.size() >= 3:
		var h0: Dictionary = ch_hits[0] as Dictionary
		var h1: Dictionary = ch_hits[1] as Dictionary
		var h2: Dictionary = ch_hits[2] as Dictionary
		_check("第 1 段命中时刻 ≈ 前摇 300ms", int(h0["at"]) - now_ms >= 250 and int(h0["at"]) - now_ms <= 340, true)
		_check("第 2/3 段命中按命中帧均分（间隔 180ms）",
			int(h1["at"]) - int(h0["at"]) == 180 and int(h2["at"]) - int(h1["at"]) == 180, true)
		_check("命中半径来自配置 = 80", float(h0["radius"]), 80.0)
		_check_range("第 1 段伤害 = 武器 170 × 倍率 1.0", float(h0["damage"]), 169.5, 170.5)
		_check_range("第 3 段伤害 = 武器 170 × 倍率 3.0", float(h2["damage"]), 509.5, 510.5)
		_check("末段带击退、前两段无", float(h0["knockback"]) == 0.0 and float(h2["knockback"]) > 0.0, true)
	_check("无敌区间按自动总长（前摇 300 + 序列 540 + 后摇 150 ≈ 990ms）",
		int(svc.get("_invincible_until_msec")) - now_ms >= 930
		and int(svc.get("_invincible_until_msec")) - now_ms <= 1010, true)
	(svc.get("_pending_hits") as Array).clear()
	svc.call("reset_transient")
	rq.showdown = rq_cfg

	print("=== 10.3) 多图集轮换（fx_entries：按段轮流 / 显式段 / 列映射字典 / 偏移） ===")
	## 武器默认配置（作者可调）：只验证结构有效，不写死条目数与具体图集
	_check("红后已配置轮换图集且每组都有图集", (rq_cfg.call("get_fx_entries") as Array).size() > 0 \
		and (rq_cfg.call("get_fx_entries") as Array).all(func(e: Variant): return (e as Resource).get("sheet") != null), true)
	_check("赤姫已配置轮换图集且每组都有图集", (rp.showdown.call("get_fx_entries") as Array).size() > 0 \
		and (rp.showdown.call("get_fx_entries") as Array).all(func(e: Variant): return (e as Resource).get("sheet") != null), true)
	## 合成 3 条验证自动轮流顺序（第 i 段取第 i % 3 条）
	var rot_cfg: SHOWDOWN_CONFIG = SHOWDOWN_CONFIG.new()
	var rot_e: Array[SHOWDOWN_FX_ENTRY] = []
	for ri: int in 3:
		var re := SHOWDOWN_FX_ENTRY.new()
		rot_e.append(re)
	rot_cfg.fx_entries = rot_e
	_check("自动轮流：第 1 段 → 第 1 条", bool((rot_cfg.get_fx_entries_for_hit(0) as Array)[0] == rot_e[0]), true)
	_check("自动轮流：第 2 段 → 第 2 条", bool((rot_cfg.get_fx_entries_for_hit(1) as Array)[0] == rot_e[1]), true)
	_check("自动轮流：第 3 段 → 第 3 条", bool((rot_cfg.get_fx_entries_for_hit(2) as Array)[0] == rot_e[2]), true)
	_check("自动轮流：第 4 段 → 轮回到第 1 条", bool((rot_cfg.get_fx_entries_for_hit(3) as Array)[0] == rot_e[0]), true)
	_check("自动轮流：第 6 段 → 第 3 条", bool((rot_cfg.get_fx_entries_for_hit(5) as Array)[0] == rot_e[2]), true)
	rot_e[0].cols = 3
	rot_e[0].seq_cols = {0: 2, 1: 1, 2: 0} as Dictionary
	_check("条目列映射：步0→列2 / 步1→列1 / 缺键步返回 -1",
		"%d,%d,%d,%d" % [rot_e[0].get_col_for_step(0), rot_e[0].get_col_for_step(1),
			rot_e[0].get_col_for_step(2), rot_e[0].get_col_for_step(5)],
		"2,1,0,-1")
	var rot_empty := SHOWDOWN_FX_ENTRY.new()
	rot_empty.cols = 3
	_check("条目列映射空 → 按步号顺序取列（超出取末列）",
		"%d,%d,%d" % [rot_empty.get_col_for_step(0), rot_empty.get_col_for_step(1), rot_empty.get_col_for_step(9)],
		"0,1,2")
	var cyc_cfg: SHOWDOWN_CONFIG = SHOWDOWN_CONFIG.new()
	cyc_cfg.startup_msec = 200
	cyc_cfg.frame_msec = 100
	cyc_cfg.recovery_msec = 0
	cyc_cfg.hit_frames = [0, 1, 2] as Array[int]
	cyc_cfg.hit_damage_mults = [1.0, 1.0, 1.0] as Array[float]
	var ce_auto_a := SHOWDOWN_FX_ENTRY.new()
	ce_auto_a.offset = Vector2(3, 4)
	var ce_explicit := SHOWDOWN_FX_ENTRY.new()
	ce_explicit.hit_indices = [0] as Array[int]
	var ce_auto_b := SHOWDOWN_FX_ENTRY.new()
	cyc_cfg.fx_entries = [ce_auto_a, ce_explicit, ce_auto_b] as Array[SHOWDOWN_FX_ENTRY]
	_check("轮换启用", bool(cyc_cfg.has_fx_cycle()), true)
	_check("第 1 段 = 显式条目 + 自动第 1 条", (cyc_cfg.get_fx_entries_for_hit(0) as Array).size(), 2)
	_check("第 2 段 = 自动第 2 条", bool((cyc_cfg.get_fx_entries_for_hit(1) as Array)[0] == ce_auto_b), true)
	_check("第 3 段 = 自动轮回到第 1 条", bool((cyc_cfg.get_fx_entries_for_hit(2) as Array)[0] == ce_auto_a), true)
	_check("显式条目只在第 1 段出现", (cyc_cfg.get_fx_entries_for_hit(1) as Array).size(), 1)
	_check("条目不再有延迟/持续/帧序列字段（全按字典）",
		ce_auto_a.get("delay_msec") == null and ce_auto_a.get("duration_msec") == null
		and ce_auto_a.get("frames") == null and ce_auto_a.get("frame_msec") == null
		and ce_auto_a.get("loop") == null, true)
	rq.showdown = cyc_cfg
	pst.active_weapon_slot = "secondary"
	_enter_combo_stage2(player, svc, rq)
	_check("轮换配置可预约", bool(player.call("sakuya_try_buffer_showdown")), true)
	_finish_combo_stage2(svc)
	var cyc_anims: Array = svc.get("_fx_anims")
	## 第 1 段 2 条（ce_explicit + ce_auto_a）+ 第 2 段 1 条 + 第 3 段 1 条 = 4 个精灵
	_check("轮换生成 4 个图集精灵（1 段 2 条 + 2/3 段各 1 条）", cyc_anims.size(), 4)
	if cyc_anims.size() >= 4:
		var ca0: Dictionary = cyc_anims[0] as Dictionary
		var ca1: Dictionary = cyc_anims[1] as Dictionary
		var now_cyc: int = Time.get_ticks_msec()
		## 第 1 段：显式条目先入列（anim[0]），自动条目后入列（anim[1]）
		_check("显式条目（第 1 段）：字典驱动 + ttl=总长 800 + 出现在命中时刻（≈前摇 200）",
			str(ca0.get("mode", "")) == "dict" and int(ca0.get("ttl", -1)) == 800
			and absi(int(ca0.get("appear", 0)) - (now_cyc + 200)) <= 120, true)
		_check("自动条目（第 1 段）：出现在命中时刻（≈前摇 200）",
			absi(int(ca1.get("appear", 0)) - (now_cyc + 200)) <= 120, true)
		_check("自动条目：偏移来自条目 (3,4)", ca1.get("offset", Vector2.ZERO) as Vector2, Vector2(3, 4))
		_check("未到点前隐藏", (ca1.get("node") as Sprite2D).visible, false)
		_check("第 2 段（自动第 2 条）：出现 ≈ 200 + 100 = 300",
			absi(int((cyc_anims[2] as Dictionary).get("appear", 0)) - (now_cyc + 300)) <= 120, true)
		_check("第 3 段（自动轮回到第 1 条）：出现 ≈ 200 + 2×100 = 400",
			absi(int((cyc_anims[3] as Dictionary).get("appear", 0)) - (now_cyc + 400)) <= 120, true)
	(svc.get("_pending_hits") as Array).clear()
	svc.call("reset_transient")

	print("=== 10.35) 轮换条目命中前一帧（seq_cols 连续前序步提前出现） ===")
	var pre_cfg: SHOWDOWN_CONFIG = SHOWDOWN_CONFIG.new()
	pre_cfg.startup_msec = 200
	pre_cfg.frame_msec = 100
	pre_cfg.recovery_msec = 0
	pre_cfg.char_sequence = [6, 7, 7, 4, 5, 5, 4, 5] as Array[int]
	pre_cfg.hit_frames = [2, 6] as Array[int]
	pre_cfg.hit_damage_mults = [1.0, 1.0] as Array[float]
	var pre_e0 := SHOWDOWN_FX_ENTRY.new()
	pre_e0.cols = 3
	pre_e0.seq_cols = {0: 0, 1: 1, 2: 2} as Dictionary
	var pre_e1 := SHOWDOWN_FX_ENTRY.new()
	pre_e1.cols = 3
	pre_e1.seq_cols = {4: 0, 5: 1, 6: 2} as Dictionary
	pre_cfg.fx_entries = [pre_e0, pre_e1] as Array[SHOWDOWN_FX_ENTRY]
	_check("命中步 2 + seq_cols 映射 0/1/2 → 从步 0 开始出现（命中上一帧也显示）",
		pre_cfg.get_fx_entry_appear_step(0, pre_e0), 0)
	_check("出现时刻 = 前摇 200 + 步 0×100 = 200（早于命中时刻 400）",
		pre_cfg.get_fx_entry_appear_msec(0, pre_e0), 200)
	_check("第 2 段命中步 6 + seq_cols 映射 4/5/6 → 从连续映射的步 4 开始",
		"%d,%d" % [pre_cfg.get_fx_entry_appear_step(1, pre_e1), pre_cfg.get_fx_entry_appear_msec(1, pre_e1)],
		"4,600")
	var pre_e_plain := SHOWDOWN_FX_ENTRY.new()
	_check("seq_cols 空 → 不提前，仍在命中步 6", pre_cfg.get_fx_entry_appear_step(1, pre_e_plain), 6)
	var pre_e_gap := SHOWDOWN_FX_ENTRY.new()
	pre_e_gap.seq_cols = {6: 0} as Dictionary
	_check("命中前一帧未映射（seq_cols 只有步 6）→ 不提前", pre_cfg.get_fx_entry_appear_step(1, pre_e_gap), 6)
	rq.showdown = pre_cfg
	svc.call("reset_transient")
	pst.active_weapon_slot = "secondary"
	_enter_combo_stage2(player, svc, rq)
	_check("命中前一帧配置可预约", bool(player.call("sakuya_try_buffer_showdown")), true)
	_finish_combo_stage2(svc)
	var pre_anims: Array = svc.get("_fx_anims")
	_check("命中前一帧配置生成 2 个图集精灵", pre_anims.size(), 2)
	if pre_anims.size() >= 2:
		var now_pre: int = Time.get_ticks_msec()
		_check("第 1 段条目在前摇结束时出现（≈200，早于命中 400）",
			absi(int((pre_anims[0] as Dictionary).get("appear", 0)) - (now_pre + 200)) <= 60, true)
		_check("第 2 段条目从命中上一帧出现（≈600，早于命中 800）",
			absi(int((pre_anims[1] as Dictionary).get("appear", 0)) - (now_pre + 600)) <= 60, true)
	(svc.get("_pending_hits") as Array).clear()
	svc.call("reset_transient")

	print("=== 10.4) 多重行走图逐帧切换 + fx_sequence 逐段指定（可重复） ===")
	var tex_a: Texture2D = load("res://art/Characters/咲夜セット近接武器B.png") as Texture2D
	var tex_b: Texture2D = load("res://art/Characters/咲夜セット.png") as Texture2D
	_check("两张测试行走图已加载", tex_a != null and tex_b != null, true)
	var walk_cfg: SHOWDOWN_CONFIG = SHOWDOWN_CONFIG.new()
	walk_cfg.char_sequence = [6, 7, 7, 3, 3] as Array[int]
	walk_cfg.walk_texture = tex_a
	_check("未配 walk_sheets → 全部回退 walk_texture", walk_cfg.get_walk_frame_textures(tex_b, 5)[2] == tex_a, true)
	walk_cfg.walk_sheets = [tex_a, tex_b] as Array[Texture2D]
	_check("未配 char_frame_sheets → 全部用第 0 张", walk_cfg.get_walk_frame_textures(tex_b, 5)[3] == tex_a, true)
	walk_cfg.char_frame_sheets = [0, 1, 0, 1, 0] as Array[int]
	var walk_texs: Array = walk_cfg.get_walk_frame_textures(tex_b, 5)
	_check("逐帧切图 + 重复：0→A,1→B,2→A,3→B,4→A",
		walk_texs[0] == tex_a and walk_texs[1] == tex_b and walk_texs[2] == tex_a and walk_texs[3] == tex_b and walk_texs[4] == tex_a, true)
	walk_cfg.char_frame_sheets = [1] as Array[int]
	var walk_short: Array = walk_cfg.get_walk_frame_textures(tex_b, 3)
	_check("逐帧表比序列短 → 缺的后帧用第 0 张", walk_short[0] == tex_b and walk_short[1] == tex_a and walk_short[2] == tex_a, true)
	walk_cfg.char_frame_sheets = [99] as Array[int]
	_check("下标越界 → 按最后一张", walk_cfg.get_walk_frame_textures(tex_b, 2)[0] == tex_b, true)

	## fx_sequence：不是固定顺序、可重复（[1,1,0] = 第 1/2 段都第 2 条、第 3 段第 1 条）
	cyc_cfg.fx_sequence = [1, 1, 0] as Array[int]
	_check("fx_sequence 第 1 段 → 第 2 条", (cyc_cfg.get_fx_entries_for_hit(0) as Array)[0] == ce_explicit, true)
	_check("fx_sequence 第 2 段重复 → 仍是第 2 条（允许重复）", (cyc_cfg.get_fx_entries_for_hit(1) as Array)[0] == ce_explicit, true)
	_check("fx_sequence 第 3 段 → 第 1 条", (cyc_cfg.get_fx_entries_for_hit(2) as Array)[0] == ce_auto_a, true)
	## 运行期：行走图逐帧覆盖 + fx_sequence 重复
	cyc_cfg.walk_sheets = [tex_a, tex_b] as Array[Texture2D]
	cyc_cfg.char_sequence = [6, 7, 7] as Array[int]
	cyc_cfg.char_frame_sheets = [0, 1, 0] as Array[int]
	rq.showdown = cyc_cfg
	svc.call("reset_transient")
	pst.active_weapon_slot = "secondary"
	_enter_combo_stage2(player, svc, rq)
	_check("多重行走图配置可预约", bool(player.call("sakuya_try_buffer_showdown")), true)
	_finish_combo_stage2(svc)
	var pose_texs: Array = svc.get("_pose_texs")
	_check("运行期逐帧行走图 = [A, B, A]（可重复）",
		pose_texs.size() == 3 and pose_texs[0] == tex_a and pose_texs[1] == tex_b and pose_texs[2] == tex_a, true)
	var seq_anims: Array = svc.get("_fx_anims")
	_check("fx_sequence 3 段各 1 个精灵（不再自动轮流成 3 张不同条目）", seq_anims.size(), 3)
	if seq_anims.size() >= 3:
		var now_seq: int = Time.get_ticks_msec()
		var sa0: Dictionary = seq_anims[0] as Dictionary
		var sa1: Dictionary = seq_anims[1] as Dictionary
		var sa2: Dictionary = seq_anims[2] as Dictionary
		_check("第 1 段 = 第 2 条（字典驱动 + 出现≈前摇 200）",
			str(sa0.get("mode", "")) == "dict" and absi(int(sa0.get("appear", 0)) - (now_seq + 200)) <= 120, true)
		_check("第 2 段重复第 2 条（出现≈300）",
			str(sa1.get("mode", "")) == "dict" and absi(int(sa1.get("appear", 0)) - (now_seq + 300)) <= 120, true)
		_check("第 3 段 = 第 1 条（偏移 (3,4) + 出现≈400）",
			(sa2.get("offset", Vector2.ZERO) as Vector2) == Vector2(3, 4)
			and absi(int(sa2.get("appear", 0)) - (now_seq + 400)) <= 120, true)
	(svc.get("_pending_hits") as Array).clear()
	svc.call("reset_transient")

	print("=== 10.45) 图集条目逐帧/四方向偏移（按步号分别设置生效果） ===")
	var off_e := SHOWDOWN_FX_ENTRY.new()
	off_e.seq_cols = {0: 0, 1: 1} as Dictionary
	off_e.offset = Vector2(2, 3)
	_check("条目没配任何偏移表 → 回退统一 offset", off_e.get_fx_offset("sakuya", 0, 0), Vector2(2, 3))
	off_e.frame_offsets = [Vector2(5, 6)] as Array[Vector2]
	_check("条目逐帧偏移优先于统一 offset", off_e.get_fx_offset("sakuya", 0, 0), Vector2(5, 6))
	var o_step: WeaponEffectOffsets = WeaponEffectOffsets.new()
	o_step.down = Vector2(11, 22)
	o_step.left = Vector2(-11, -22)
	off_e.step_offsets = {"sakuya:1": o_step} as Dictionary
	_check("条目按步四方向：步1 下=(11,22)", off_e.get_fx_offset("sakuya", 0, 1), Vector2(11, 22))
	_check("条目按步四方向：步1 左=(-11,-22)", off_e.get_fx_offset("sakuya", 1, 1), Vector2(-11, -22))
	_check("条目没设的步仍走逐帧/统一", off_e.get_fx_offset("sakuya", 0, 0), Vector2(5, 6))
	_check("条目逐帧偏移数组按步解析 = [步0(5,6), 步1(11,22)]",
		str(off_e.resolve_fx_offsets("sakuya", 0)), str([Vector2(5, 6), Vector2(11, 22)]))
	off_e.char_offsets = {"sakuya": o_step} as Dictionary
	off_e.step_offsets = {} as Dictionary
	off_e.frame_offsets = [] as Array[Vector2]
	off_e.offset = Vector2.ZERO
	_check("条目角色基线四方向生效（步0 下=(11,22)）", off_e.get_fx_offset("sakuya", 0, 0), Vector2(11, 22))
	off_e.step_offsets = {"*:0": o_step} as Dictionary
	var o_any: WeaponEffectOffsets = WeaponEffectOffsets.new()
	o_any.down = Vector2(7, 8)
	off_e.step_offsets["*:0"] = o_any
	_check("条目 *:步号 对所有角色生效", off_e.get_fx_offset("other", 0, 0), Vector2(7, 8))
	## 运行期：逐帧偏移传进 _spawn_sheet_fx → _update_fx 每帧按步取偏移
	var off_cfg: SHOWDOWN_CONFIG = SHOWDOWN_CONFIG.new()
	off_cfg.startup_msec = 100
	off_cfg.frame_msec = 60
	off_cfg.recovery_msec = 0
	off_cfg.hit_frames = [0, 1] as Array[int]
	off_cfg.hit_damage_mults = [1.0, 1.0] as Array[float]
	var off_e2 := SHOWDOWN_FX_ENTRY.new()
	var o_step2: WeaponEffectOffsets = WeaponEffectOffsets.new()
	o_step2.down = Vector2(-4, 40)
	off_e2.step_offsets = {"sakuya:1": o_step2} as Dictionary
	off_cfg.fx_entries = [off_e2] as Array[SHOWDOWN_FX_ENTRY]
	rq.showdown = off_cfg
	svc.call("reset_transient")
	pst.active_weapon_slot = "secondary"
	player.call("update_facing", Vector2.DOWN)
	_enter_combo_stage2(player, svc, rq)
	player.call("sakuya_try_buffer_showdown")
	_finish_combo_stage2(svc)
	var off_anims: Array = svc.get("_fx_anims")
	_check("条目偏移：生成 2 段精灵", off_anims.size(), 2)
	if off_anims.size() > 0:
		var fo_run: Array = (off_anims[0] as Dictionary).get("frame_offsets", [])
		_check("运行期条目逐帧偏移按步解析（步1=( -4,40)）",
			fo_run.size() >= 2 and (fo_run[0] as Vector2) == Vector2.ZERO and (fo_run[1] as Vector2) == Vector2(-4, 40), true)
	(svc.get("_pending_hits") as Array).clear()
	svc.call("reset_transient")

	print("=== 10.46) 图集列映射 seq_cols（跟随角色动作步号，缺键隐藏） ===")
	var sc_cfg: SHOWDOWN_CONFIG = SHOWDOWN_CONFIG.new()
	sc_cfg.startup_msec = 0
	sc_cfg.frame_msec = 100
	sc_cfg.recovery_msec = 0
	sc_cfg.hit_damage_mults = [1.0] as Array[float]
	sc_cfg.char_sequence = [6, 7, 7] as Array[int]
	var sc_e := SHOWDOWN_FX_ENTRY.new()
	sc_e.seq_cols = {0: 2, 2: 1} as Dictionary
	sc_cfg.fx_entries = [sc_e] as Array[SHOWDOWN_FX_ENTRY]
	rq.showdown = sc_cfg
	svc.call("reset_transient")
	pst.active_weapon_slot = "secondary"
	_enter_combo_stage2(player, svc, rq)
	player.call("sakuya_try_buffer_showdown")
	_finish_combo_stage2(svc)
	var sc_anims2: Array = svc.get("_fx_anims")
	_check("seq_cols 配置：生成 1 个图集精灵", sc_anims2.size(), 1)
	if sc_anims2.size() > 0:
		var sc_anim: Dictionary = sc_anims2[0] as Dictionary
		var sc_node: Sprite2D = sc_anim.get("node") as Sprite2D
		var sc_info: Dictionary = sc_anim.get("char_step", {}) as Dictionary
		_check("seq_cols 传入运行期", (sc_anim.get("seq_cols", {}) as Dictionary).has(0), true)
		var now_sc: int = Time.get_ticks_msec()
		var cw_sc: float = float(int(sc_node.texture.get_width() / 4))
		sc_info["start"] = now_sc - 150  ## 角色动作第 2 步（下标 1）→ seq_cols 未配 → 不显示
		svc.call("_update_fx", now_sc + 1)
		_check("seq_cols 缺键步 → 隐藏图集", sc_node.visible, false)
		sc_info["start"] = now_sc - 250  ## 角色动作第 3 步（下标 2）→ 映射列 1
		svc.call("_update_fx", now_sc + 1)
		_check("seq_cols 命中步 → 显示并取映射列 1", sc_node.visible and is_equal_approx(sc_node.region_rect.position.x, cw_sc), true)
		sc_info["start"] = now_sc - 50   ## 第 1 步（下标 0）→ 映射列 2
		svc.call("_update_fx", now_sc + 1)
		_check("seq_cols 第 1 步 → 映射列 2", sc_node.visible and is_equal_approx(sc_node.region_rect.position.x, cw_sc * 2.0), true)
	(svc.get("_pending_hits") as Array).clear()
	svc.call("reset_transient")
	rq.showdown = rq_cfg

	print("=== 10.5) ショウダウン输入边界（只认第 2 段推击预约；第 1 段/拳/打刀不触发） ===")
	player.call("enter_weapon_mode", rq)
	pst.active_weapon_slot = "secondary"
	svc.call("reset_transient")
	_check("不在连段中按推击 → 不预约", bool(player.call("sakuya_try_buffer_showdown")), false)
	_check("第 1 段出招中按推击 → 不预约", bool(player.call("sakuya_try_red_slash", rq))
		and not bool(player.call("sakuya_try_buffer_showdown")), true)
	_enter_combo_stage2(player, svc, rq)
	_check("第 2 段出招中按推击 → 预约", bool(player.call("sakuya_try_buffer_showdown")), true)
	_check("重复按推击仍为已预约（幂等）", bool(player.call("sakuya_try_buffer_showdown")), true)
	svc.call("reset_transient")
	var fists_w: WeaponData = load("res://object/player_fists.tres") as WeaponData
	player.call("enter_weapon_mode", fists_w)
	_check("拳（空手）不能预约ショウダウン", bool(player.call("sakuya_try_buffer_showdown")), false)
	player.call("enter_weapon_mode", uchi)
	_check("打刀不能预约ショウダウン", bool(player.call("sakuya_try_buffer_showdown")), false)
	player.call("enter_weapon_mode", rq)
	pst.active_weapon_slot = "secondary"
	svc.call("reset_transient")

	print("=== 11) マキシマムベッド ===")
	player.call("enter_weapon_mode", rq)
	pst.current_tp = 50
	player.call("_activate_awaken_core")
	svc.call("update", 0.0, false)
	_check("蓄力前已切换赤姫", pst.get_active_weapon() == rp, true)
	_check("第二格（赤姫/红后W）不可蓄力", bool(player.call("sakuya_can_maximum", rp)), false)
	pst.switch_to_slot("primary")
	player.call("sakuya_form_auto_raise", "primary")
	_check("觉醒中切到第一格 = 閻魔刀", pst.get_active_weapon() == enma, true)
	_check("切格不解除觉醒", bool(player.call("is_awaken_active")), true)
	_check("第一格（閻魔刀）可蓄力", bool(player.call("sakuya_can_maximum", enma)), true)
	player.call("sakuya_begin_maximum")
	_check("蓄力中", bool(player.call("sakuya_is_max_charging")), true)
	_check("蓄力中锁定", bool(player.call("sakuya_is_busy")), true)
	var max_target: FakeEnemy = _make_enemy(Vector2(60, 0), 2000.0)
	player.call("update_facing", Vector2.RIGHT)
	svc.set("_max_charge_started_msec", Time.get_ticks_msec() - 1600)
	player.call("sakuya_release_maximum")
	_check("蓄力结束", bool(player.call("sakuya_is_max_charging")), false)
	_check("不消耗 TP（原作 GOTO 跳过扣 TP）", pst.current_tp, 50)
	## 剑气现在是向前飞行的波：快进波开始时间后跑一次更新，确认命中（方向朝右，敌人在正前方 60px）
	var waves: Array = svc.get("_max_bed_waves")
	_check("满蓄生成 5 道并行剑气", waves.size(), 5)
	for wi: int in waves.size():
		var wv: Dictionary = waves[wi]
		wv["start"] = int(wv.get("start", 0)) - 1500
		waves[wi] = wv
	svc.call("_update_max_beds", Time.get_ticks_msec())
	_check("冲击波命中（并行剑气可重叠多段）", max_target.hit_count >= 1, true)
	_check_range("三段伤害 = 閻魔刀攻击230×3(觉醒)×(100/30)", max_target.last_damage, 2299.0, 2301.0)
	_check("剑气波带命中反馈武器", (waves[0] as Dictionary).get("weapon") == enma, true)
	max_target.free()
	svc.set("_busy_until_msec", 0)
	player.call("deactivate_awaken")
	svc.call("update", 0.0, false)
	_check("觉醒解除后形态还原", pst.awaken_form_active, false)
	_check("解除后槽位保持第一格（不偷偷改槽）", pst.active_weapon_slot, "primary")
	pst.active_weapon_slot = "secondary"
	_check("切回第二格 = レッドクイーン", pst.get_active_weapon() == rq, true)

	print("=== 12) 无觉醒：MAXBED 不可蓄力，ショウダウン可发动（第 2 段推击预约，不要求觉醒） ===")
	_check("未觉醒不可蓄力", bool(player.call("sakuya_can_maximum", rq)), false)
	player.call("enter_weapon_mode", rq)
	pst.active_weapon_slot = "secondary"
	## 前摇可被打断依赖前摇 > 0（作者可把 startup_msec 调成 0 → 无前摇）；用带前摇的临时配置测取消逻辑。
	var cancel_cfg: SHOWDOWN_CONFIG = rq_cfg.duplicate(true) as SHOWDOWN_CONFIG
	cancel_cfg.startup_msec = maxi(300, cancel_cfg.startup_msec)
	rq.showdown = cancel_cfg
	_enter_combo_stage2(player, svc, rq)
	_check("普通形态第 2 段结束前按推击 → 预约", bool(player.call("sakuya_try_buffer_showdown")), true)
	_finish_combo_stage2(svc)
	_check("普通形态第 2 段结束 → 发动", bool(svc.get("_showdown_in_progress")), true)
	svc.call("on_incoming_hit")
	_check("普通形态前摇可被受击取消", bool(player.call("sakuya_is_busy")), false)
	rq.showdown = rq_cfg
	svc.set("_busy_until_msec", 0)
	svc.set("_invincible_until_msec", 0)
	svc.set("_invincible_from_msec", 0)
	svc.call("reset_transient")

	print("=== 12.5) 角色默认推击动作序列（CharacterData 优先于武器）+ 联机ショウダウン表现 ===")
	_check("咲夜默认推击序列 = [7,7]", str(cd.shove_char_sequence), str([7, 7]))
	_check("咲夜推击逐帧等待 = [0.08,0.15]", str(cd.shove_frame_durations), str([0.08, 0.15]))
	_check("解析推击序列：角色默认覆盖武器", str(cd.resolve_shove_sequence(rq)), str([7, 7]))
	_check("解析推击帧时长[0] = 0.08", cd.resolve_shove_frame_duration(rq, 0), 0.08)
	_check("解析推击帧时长[1] = 0.15", cd.resolve_shove_frame_duration(rq, 1), 0.15)
	_check("解析推击帧时长越界回退兜底 0.05", cd.resolve_shove_frame_duration(rq, 5), 0.05)
	_check("解析推击整段时长 = 0.23", cd.resolve_shove_total_duration(rq), 0.23)
	_check("解析推击命中前延迟（命中帧1）= 0.08", cd.resolve_shove_hit_delay(rq), 0.08)
	var plain_cd: CharacterData = CharacterData.new()
	_check("未配角色默认推击序列 → 回退武器 [0,1,1]", str(plain_cd.resolve_shove_sequence(rq)), str([0, 1, 1]))
	_check("未配角色默认序列 → 回退武器总时长 0.35", rq.get_shove_total_duration(), 0.35)
	_check("Player 推击解析：咲夜 → [7,7]", str(player.call("get_shove_sequence", rq)), str([7, 7]))
	_check("Player 推击整段时长 = 0.23", float(player.call("get_shove_total_duration", rq)), 0.23)
	## 联机 Client 纯表现：重播ショウダウン演出（不排命中、不给无敌、不锁定）
	svc.call("reset_transient")
	player.call("play_network_showdown_presentation")
	_check("联机表现：姿态切到 showdown", str(svc.get("_pose_mode")), "showdown")
	## 期望精灵数按当前武器配置动态算（轮换条目数/适用段是作者可调数据，不写死）
	var sd_anim_expect: int = 1
	var sd_now: Variant = (player.get("_weapon_data") as WeaponData).showdown \
		if player.get("_weapon_data") != null else null
	if sd_now != null and sd_now.has_method("has_fx_cycle") and bool(sd_now.call("has_fx_cycle")):
		sd_anim_expect = 0
		for hi_e: int in int(sd_now.call("get_hit_count")):
			sd_anim_expect += (sd_now.call("get_fx_entries_for_hit", hi_e) as Array).size()
	_check("联机表现：生成轮换斩击图集精灵（按配置逐段条目数）", (svc.get("_fx_anims") as Array).size(), sd_anim_expect)
	_check("联机表现：不排命中（纯表现）", (svc.get("_pending_hits") as Array).size(), 0)
	_check("联机表现：不进入ショウダウン锁定", bool(svc.get("_showdown_in_progress")), false)
	_check("联机表现：不给无敌", bool(player.call("sakuya_is_invincible")), false)
	svc.call("reset_transient")

	print("=== 13) 觉醒二刀流武器表现（主手赤姫 + 副手閻魔刀叠层） ===")
	pst.current_tp = 50
	player.set("_awaken_active", false)
	player.call("_activate_awaken_core")
	svc.call("update", 0.0, false)
	player.call("enter_weapon_mode", rp)
	var ws: Sprite2D = player.get("weapon_sprite") as Sprite2D
	var oh: Sprite2D = player.get("offhand_sprite") as Sprite2D
	_check("主手武器精灵存在", ws != null, true)
	_check("副手武器精灵存在", oh != null, true)
	if ws != null and oh != null:
		player.set("_weapon_attack_pose", true)
		player.set("_melee_attack_stage", 1)
		player.set("_current_weapon_seq_idx", 1)
		player.call("_refresh_sprite")
		_check("攻击时主手赤姫动作图可见", ws.visible, true)
		_check("主手使用赤姫_attack1（挥动列）", ws.texture == rp.get_melee_weapon_sprite(false), true)
		_check("攻击时副手閻魔刀动作图可见", oh.visible, true)
		_check("副手使用閻魔刀刃(咲夜)动作图", oh.texture == enma.get_melee_weapon_sprite(false), true)
		_check("武器叠层列 = 挥动（列1）", int(ws.region_rect.position.x / (ws.texture.get_width() / 3.0)), 1)
		## イクシード蓄力中：主手切炎强化版（赤姫炎）
		pst.sakuya_exceed_charges = 2
		player.call("_refresh_sprite")
		_check("蓄力中主手换赤姫炎动作图", ws.texture == rp.get_melee_weapon_sprite(false, true), true)
		_check("蓄力中仍使用赤姫手持武器（可蓄力）", bool(player.call("sakuya_try_charge_exceed")), true)
		pst.sakuya_exceed_charges = 0
		## 非攻击步（seq=-1）→ 两个叠层都隐藏
		player.set("_current_weapon_seq_idx", -1)
		player.call("_refresh_sprite")
		_check("非攻击步主手叠层隐藏", ws.visible, false)
		_check("非攻击步副手叠层隐藏", oh.visible, false)
		player.set("_weapon_attack_pose", false)
	player.call("deactivate_awaken")
	svc.call("update", 0.0, false)

	print("=== 14) 未举武器也能觉醒；觉醒后默认举起第一格 ===")
	player.call("exit_weapon_mode")
	pst.active_weapon_slot = "secondary"
	player.set("_awaken_active", false)
	svc.call("update", 0.0, false)
	pst.current_tp = 50
	_check("咲夜允许未举武器觉醒", bool(cd.can_awaken_unarmed()), true)
	_check("未举武器觉醒发动成功", bool(player.call("_activate_awaken_core")), true)
	svc.call("update", 0.0, false)
	_check("觉醒后默认举起第一格", pst.active_weapon_slot, "primary")
	_check("觉醒后手持第一格 = 閻魔刀", player.get("_weapon_data") == enma, true)
	_check("觉醒后进入武器模式", bool(player.call("is_weapon_mode_active")), true)
	player.call("deactivate_awaken")
	svc.call("update", 0.0, false)

	print("=== 15) 红后/赤姫 三连斩（数据驱动：矩形判定 / 3 段后回第 1 段 / 按住自动续段） ===")
	pst.current_tp = 50
	player.set("_awaken_active", false)
	svc.call("update", 0.0, false)
	svc.call("reset_transient")
	pst.active_weapon_slot = "secondary"
	player.call("enter_weapon_mode", rq)
	_check("红后配了 3 段专属连段（数据）", rq.melee_combo_stages.size(), 3)
	_check("红后连段开启按住自动续段", rq.melee_combo_hold_auto, true)
	_check("命中步号是数组（第一击默认 [1]）", str(rq.get_melee_hit_indices(false)), str([1]))
	_check("第二击命中步号数组来自配置 [2]", str(rq.get_melee_hit_indices(true)), str([2]))
	var hit_arr_w: WeaponData = WeaponData.new()
	hit_arr_w.melee_attack_char_sequence = [4, 5, 5] as Array[int]
	hit_arr_w.melee_hit_at_sequence_indices = [0, 2, 2, 9] as Array[int]
	_check("命中步号数组：钳到序列内 + 去重 + 升序 → [0, 2]", str(hit_arr_w.get_melee_hit_indices(false)), str([0, 2]))
	hit_arr_w.melee_attack2_char_sequence = [6, 7] as Array[int]
	_check("第二击数组留空 → 回退第一击并钳到第二击序列 → [0, 1]", str(hit_arr_w.get_melee_hit_indices(true)), str([0, 1]))
	hit_arr_w.melee_attack2_hit_at_sequence_indices = [1] as Array[int]
	_check("第二击数组非空 → 用自己的 [1]", str(hit_arr_w.get_melee_hit_indices(true)), str([1]))
	hit_arr_w.melee_hit_at_sequence_indices = [] as Array[int]
	_check("第一击数组被清空 → 兜底 [1]（仍会命中，不会永不命中）", str(hit_arr_w.get_melee_hit_indices(false)), str([1]))
	var stage_empty: MeleeComboStage = MeleeComboStage.new()
	stage_empty.fx_cols = 3
	_check("连段图集列映射：空字典 → 按步号顺序取列（超出取末列）",
		"%d,%d,%d" % [stage_empty.get_fx_col_for_step(0), stage_empty.get_fx_col_for_step(1),
			stage_empty.get_fx_col_for_step(5)], "0,1,2")
	var stage_dict: MeleeComboStage = MeleeComboStage.new()
	stage_dict.fx_cols = 3
	stage_dict.fx_seq_cols = {1: 2} as Dictionary
	_check("连段图集列映射：字典缺键 → -1 不显示 / 有键取字典列",
		"%d,%d" % [stage_dict.get_fx_col_for_step(0), stage_dict.get_fx_col_for_step(1)], "-1,2")
	_check("赤姫配了 3 段专属连段（数据）", rp.melee_combo_stages.size(), 3)
	_check("普通红后段1 判定 3×1", rq.melee_combo_stages[0].range_cells, Vector2i(3, 1))
	_check("觉醒赤姫段3 判定 3×2", rp.melee_combo_stages[2].range_cells, Vector2i(3, 2))
	## 武器攻击力：专属起码跟打刀(167)差不多，觉醒两把更高
	var uchi_w: WeaponData = load(UCHI_PATH) as WeaponData
	_check("红后攻击力 ≥ 打刀", rq.attack_power >= uchi_w.attack_power, true)
	_check("赤姫攻击力 > 红后（觉醒更强）", rp.attack_power > rq.attack_power, true)
	_check("閻魔刀攻击力 > 红后（觉醒更强）", enma.attack_power > rq.attack_power, true)
	_check("红后配置命中特效动画", rq.hit_effect_anim != null, true)
	_check("赤姫配置命中特效动画", rp.hit_effect_anim != null, true)
	_check("閻魔刀配置命中特效动画", enma.hit_effect_anim != null, true)
	_check("閻魔刀命中音效 = 斬る8", enma.hit_sound.resource_path.get_file() if enma.hit_sound else "", "斬る8.ogg")
	_check("连段段支持逐帧偏移字段", rq.melee_combo_stages[0].get("fx_frame_offsets") is Array, true)
	## 关掉暴击率让伤害断言可预期（单独再测 100% 暴击）
	rq.critical_rate = 0.0
	rp.critical_rate = 0.0
	## 判定矩形：普通红后前方 1 格深 × 3 格宽（居中）
	var slash_target: FakeEnemy = _make_enemy(Vector2(32, 0), 5000.0)
	var mid_target: FakeEnemy = _make_enemy(Vector2(64, 0), 5000.0)
	var behind_target: FakeEnemy = _make_enemy(Vector2(96, 0), 5000.0)
	var side_target: FakeEnemy = _make_enemy(Vector2(32, 64), 5000.0)
	_check("普通红后按 Z 进入三连斩 1 段", bool(player.call("sakuya_try_red_slash", rq)), true)
	_check("段1 调度 1 条命中", (svc.get("_pending_hits") as Array).size(), 1)
	var sh: Array = svc.get("_pending_hits")
	if sh.size() > 0:
		var raw_h1: Dictionary = sh[0] as Dictionary
		_check("连段调度带命中特效武器", raw_h1.get("weapon") == rq, true)
		_check("连段调度带暴击标志", raw_h1.has("crit"), true)
		_check("连段调度带命中音效", raw_h1.get("hit_sound") == rq.hit_sound, true)
		var h1: Dictionary = raw_h1.duplicate()
		sh.clear()
		pst.sakuya_tp_damage_accum = 0.0
		var tp_before_hit: int = pst.current_tp
		svc.call("_run_scheduled_hit", h1)
		_check_range("普通红后段1 伤害 = 武器攻击170 ×1.0（矩形内命中）", slash_target.last_damage, 169.5, 170.5)
		_check("连段命中积攒 TP（170 伤害 → +3 TP）", pst.current_tp - tp_before_hit, 3)
		## 数据可配「本段是否额外增伤 + 百分比」：开启 +50% → 21
		var st_bonus: MeleeComboStage = rq.melee_combo_stages[0]
		st_bonus.damage_bonus_enabled = true
		st_bonus.damage_bonus_percent = 50.0
		svc.set("_combo_ready_msec", 0)
		svc.set("_combo_index", -1)
		svc.set("_combo_expire_msec", 0)
		_check("开启本段增伤后重新出斩", bool(player.call("sakuya_try_red_slash", rq)), true)
		var shb: Array = svc.get("_pending_hits")
		if shb.size() > 0:
			var hb: Dictionary = (shb[0] as Dictionary).duplicate()
			shb.clear()
			svc.call("_run_scheduled_hit", hb)
			_check_range("+50% 增伤生效：170 ×1.5", slash_target.last_damage, 254.5, 255.5)
		st_bonus.damage_bonus_enabled = false
		st_bonus.damage_bonus_percent = 0.0
		## 恢复「刚打完第 1 段、处于连段窗口内」的状态以便继续验证续段
		svc.set("_combo_ready_msec", 0)
		svc.set("_combo_index", 0)
		svc.set("_slash_stage", 1)
		svc.set("_combo_weapon", rq)
		svc.set("_combo_expire_msec", Time.get_ticks_msec() + 5000)
		_check("前方 2 格（纵深外）不被 3×1 命中", mid_target.hit_count, 0)
		_check("前方 3 格（纵深外）不被 3×1 命中", behind_target.hit_count, 0)
		_check("侧向 2 格（宽度外）不被 3×1 命中", side_target.hit_count, 0)
	svc.set("_combo_ready_msec", 0)
	_check("段1 后按住键可自动续段", bool(player.call("sakuya_can_chain_combo", rq)), true)
	_check("普通红后按 Z 进入 2 段", bool(player.call("sakuya_try_red_slash", rq)), true)
	_check("服务连段阶段 = 2", int(svc.get("_slash_stage")), 2)
	_check("第 2 段角色动作序列来自数据 [6,7]", str(rq.melee_combo_stages[1].char_sequence), str([6, 7]))
	(svc.get("_pending_hits") as Array).clear()
	svc.set("_combo_ready_msec", 0)
	_check("普通红后按 Z 进入 3 段", bool(player.call("sakuya_try_red_slash", rq)), true)
	_check("服务连段阶段 = 3", int(svc.get("_slash_stage")), 3)
	(svc.get("_pending_hits") as Array).clear()
	svc.set("_combo_ready_msec", 0)
	_check("3 段后下一次从第 1 段重新开始（不重复第 3 段）", bool(player.call("sakuya_try_red_slash", rq)), true)
	_check("回绕后阶段 = 1", int(svc.get("_slash_stage")), 1)
	(svc.get("_pending_hits") as Array).clear()
	## 0.1 秒连段窗口（2026-12-31 用户定稿）：超时没按下 → 不接上一击，回到第 1 段重新计时
	_check("红后 3 段连段窗口均为 0.1 秒", str([rq.melee_combo_stages[0].chain_window_msec,
		rq.melee_combo_stages[1].chain_window_msec, rq.melee_combo_stages[2].chain_window_msec]), str([100, 100, 100]))
	_check("赤姫 3 段连段窗口均为 0.1 秒", str([rp.melee_combo_stages[0].chain_window_msec,
		rp.melee_combo_stages[1].chain_window_msec, rp.melee_combo_stages[2].chain_window_msec]), str([100, 100, 100]))
	svc.call("reset_transient")
	_check("超时测试：第 1 斩", bool(player.call("sakuya_try_red_slash", rq)), true)
	_check("超时测试：阶段 1", int(svc.get("_slash_stage")), 1)
	(svc.get("_pending_hits") as Array).clear()
	svc.set("_combo_ready_msec", 0)
	svc.set("_combo_expire_msec", Time.get_ticks_msec() - 1)
	_check("超过 0.1 秒没按：不再接上一击，回到第 1 段", bool(player.call("sakuya_try_red_slash", rq)), true)
	_check("超时后重新计时：阶段仍为 1", int(svc.get("_slash_stage")), 1)
	var sh_exp: Array = svc.get("_pending_hits")
	if sh_exp.size() > 0:
		_check("连段调度条带命中音效 hit_sound（斬る8）", (sh_exp[0] as Dictionary).get("hit_sound") == rq.hit_sound, true)
		sh_exp.clear()
	## 音效配置（#446 三段均为 回避2；#447/#472 命中音 斬る8）
	_check("红后 3 段攻击音效均为 回避2", rq.melee_combo_stages[0].attack_sfx.resource_path.get_file()
		+ "," + rq.melee_combo_stages[1].attack_sfx.resource_path.get_file() + ","
		+ rq.melee_combo_stages[2].attack_sfx.resource_path.get_file(), "回避2.ogg,回避2.ogg,回避2.ogg")
	_check("赤姫 3 段攻击音效均为 回避2", rp.melee_combo_stages[0].attack_sfx.resource_path.get_file()
		+ "," + rp.melee_combo_stages[1].attack_sfx.resource_path.get_file() + ","
		+ rp.melee_combo_stages[2].attack_sfx.resource_path.get_file(), "回避2.ogg,回避2.ogg,回避2.ogg")
	_check("红后命中音效 = 斬る8", rq.hit_sound.resource_path.get_file() if rq.hit_sound else "", "斬る8.ogg")
	_check("赤姫命中音效 = 斬る8", rp.hit_sound.resource_path.get_file() if rp.hit_sound else "", "斬る8.ogg")
	_check("咲夜受伤音效 = 咲夜_ダメージ（#431）", cd.hurt_sound.resource_path.get_file() if cd.hurt_sound else "", "咲夜_ダメージ.ogg")
	_check("咲夜死亡音效 = 咲夜_やられ（#13）", cd.death_sound.resource_path.get_file() if cd.death_sound else "", "咲夜_やられ.ogg")
	## 暴击与通用近战一致：critical_rate=100 → 伤害 × critical_damage(2.0)
	svc.call("reset_transient")
	rq.critical_rate = 100.0
	slash_target.last_damage = 0.0
	_check("暴击测试出斩", bool(player.call("sakuya_try_red_slash", rq)), true)
	var sh_crit: Array = svc.get("_pending_hits")
	var crit_flag: bool = false
	if sh_crit.size() > 0:
		var hc: Dictionary = (sh_crit[0] as Dictionary).duplicate()
		sh_crit.clear()
		crit_flag = bool(hc.get("crit", false))
		svc.call("_run_scheduled_hit", hc)
		_check_range("暴击伤害 = 170 ×2.0", slash_target.last_damage, 339.5, 340.5)
	_check("暴击标志写入调度条", crit_flag, true)
	rq.critical_rate = 0.0
	## 普通红后：イクシード层数 >0 → 本段 ×1.5 并扣 1 层
	svc.call("reset_transient")
	pst.sakuya_exceed_charges = 1
	_check("普通红后带层数出斩", bool(player.call("sakuya_try_red_slash", rq)), true)
	_check("イクシード消耗 1 层", pst.sakuya_exceed_charges, 0)
	var sh2: Array = svc.get("_pending_hits")
	if sh2.size() > 0:
		var h2: Dictionary = (sh2[0] as Dictionary).duplicate()
		sh2.clear()
		svc.call("_run_scheduled_hit", h2)
		_check_range("普通红后带炎伤害 = 170 ×1.5", slash_target.last_damage, 254.5, 255.5)
	## 觉醒第二格（赤姫/レッドクイーンW）：段1 = 攻击 ×3 ×1.5；矩形 3×2
	pst.current_tp = 50
	player.set("_awaken_active", false)
	svc.call("reset_transient")
	player.call("_activate_awaken_core")
	svc.call("update", 0.0, false)
	_check("觉醒后当前武器 = 赤姫", pst.get_active_weapon() == rp, true)
	_check("觉醒赤姫按 Z 进入 1 段", bool(player.call("sakuya_try_red_slash", rp)), true)
	var sh3: Array = svc.get("_pending_hits")
	if sh3.size() > 0:
		var h3: Dictionary = (sh3[0] as Dictionary).duplicate()
		sh3.clear()
		svc.call("_run_scheduled_hit", h3)
		_check_range("觉醒赤姫段1 伤害 = 230 ×3(觉醒) ×1.5", slash_target.last_damage, 1034.5, 1035.5)
		_check_range("觉醒赤姫段1 矩形 3×2：前方 2 格命中", mid_target.last_damage, 1034.5, 1035.5)
		_check("觉醒赤姫段1 矩形 3×2：前方 3 格仍不命中", behind_target.hit_count, 0)
		_check("觉醒赤姫段1 矩形 3×2：侧向 2 格外不命中", side_target.hit_count, 0)
	(svc.get("_pending_hits") as Array).clear()
	svc.call("reset_transient")
	player.call("deactivate_awaken")
	svc.call("update", 0.0, false)
	player.call("exit_weapon_mode")
	mid_target.free()
	behind_target.free()
	side_target.free()
	slash_target.free()

	print("=== 17) 连段偏移按 角色×步号×方向 解析 + 运行时应用 + 联机表现入口 ===")
	var st_off: MeleeComboStage = MeleeComboStage.new()
	st_off.fx_cols = 3
	st_off.fx_rows = 4
	st_off.fx_offset = Vector2(2, 34)
	st_off.fx_frame_offsets = [Vector2(2, 34), Vector2(0, 28), Vector2(0, 28)]
	_check("旧字段兜底：步0 来源=frame", st_off.get_fx_offset_source("sakuya", 0), "frame")
	_check("旧字段兜底：步1 用旧逐帧偏移", st_off.get_fx_offset("sakuya", 1, 1), Vector2(0, 28))
	var base_rq: WeaponEffectOffsets = WeaponEffectOffsets.new()
	base_rq.down = Vector2(4, 8)
	base_rq.left = Vector2(-6, 0)
	base_rq.right = Vector2(6, 0)
	base_rq.up = Vector2(0, -8)
	st_off.fx_char_offsets["sakuya"] = base_rq
	_check("角色基线来源=char", st_off.get_fx_offset_source("sakuya", 0), "char")
	_check("角色基线：下方向", st_off.get_fx_offset("sakuya", 0, 0), Vector2(4, 8))
	_check("角色基线：左方向", st_off.get_fx_offset("sakuya", 1, 0), Vector2(-6, 0))
	_check("角色基线：右方向", st_off.get_fx_offset("sakuya", 2, 0), Vector2(6, 0))
	_check("角色基线：上方向", st_off.get_fx_offset("sakuya", 3, 0), Vector2(0, -8))
	_check("其他角色不吃 sakuya 基线（回退旧逐帧）", st_off.get_fx_offset("nobita", 1, 0), Vector2(2, 34))
	var step1_offs: WeaponEffectOffsets = WeaponEffectOffsets.new()
	step1_offs.down = Vector2(10, 12)
	step1_offs.left = Vector2(-14, 6)
	st_off.fx_step_offsets["sakuya:1"] = step1_offs
	_check("角色:步号 来源=step", st_off.get_fx_offset_source("sakuya", 1), "step")
	_check("角色:步号：步1 下方向", st_off.get_fx_offset("sakuya", 0, 1), Vector2(10, 12))
	_check("角色:步号：步1 左方向", st_off.get_fx_offset("sakuya", 1, 1), Vector2(-14, 6))
	_check("角色:步号只影响该步（步0 仍用角色基线）", st_off.get_fx_offset("sakuya", 0, 0), Vector2(4, 8))
	var any2: WeaponEffectOffsets = WeaponEffectOffsets.new()
	any2.up = Vector2(1, -2)
	st_off.fx_step_offsets["*:2"] = any2
	_check("*:步号 来源=any", st_off.get_fx_offset_source("nobita", 2), "any")
	_check("*:步号 对所有角色生效", st_off.get_fx_offset("nobita", 3, 2), Vector2(1, -2))
	var s2: WeaponEffectOffsets = WeaponEffectOffsets.new()
	s2.down = Vector2(3, 3)
	s2.left = Vector2(3, 3)
	st_off.fx_step_offsets["sakuya:2"] = s2
	_check("角色:步号 优先于 *:步号", st_off.get_fx_offset_source("sakuya", 2), "step")
	_check("角色:步号 优先于 *:步号（值）", st_off.get_fx_offset("sakuya", 0, 2), Vector2(3, 3))
	_check("*:步号 仍对其他角色生效", st_off.get_fx_offset("nobita", 3, 2), Vector2(1, -2))
	var res_left: Array[Vector2] = st_off.resolve_fx_offsets("sakuya", 1)
	_check("resolve_fx_offsets 长度 = 图集帧数", res_left.size(), 3)
	_check("resolve_fx_offsets：左方向 步0=角色基线", res_left[0], Vector2(-6, 0))
	_check("resolve_fx_offsets：左方向 步1=角色:步号", res_left[1], Vector2(-14, 6))
	_check("resolve_fx_offsets：左方向 步2=角色:步号", res_left[2], Vector2(3, 3))
	## 运行时：把新表挂到红后段1，朝左出斩 → 图集精灵按左方向逐帧偏移摆放
	var st_rq: MeleeComboStage = rq.melee_combo_stages[0]
	var save_step: Dictionary = st_rq.fx_step_offsets
	var save_char: Dictionary = st_rq.fx_char_offsets
	st_rq.fx_step_offsets = st_off.fx_step_offsets
	st_rq.fx_char_offsets = st_off.fx_char_offsets
	pst.active_weapon_slot = "secondary"
	pst.sakuya_exceed_charges = 0
	player.call("enter_weapon_mode", rq)
	svc.call("reset_transient")
	player.set("_facing", 1)
	_check("运行时：朝左出斩段1", bool(player.call("sakuya_try_red_slash", rq)), true)
	var fx_anims: Array = svc.get("_fx_anims")
	_check("运行时：生成 1 个斩击图集精灵", fx_anims.size(), 1)
	if fx_anims.size() > 0:
		var fa: Dictionary = fx_anims[0] as Dictionary
		_check("运行时：连段图集走字典驱动（mode=dict）", str(fa.get("mode", "")), "dict")
		var fo: Array = fa.get("frame_offsets", [])
		_check("运行时：逐帧偏移按左方向解析 步0", fo.size() > 0 and fo[0] == Vector2(-6, 0), true)
		_check("运行时：逐帧偏移按左方向解析 步1", fo.size() > 1 and fo[1] == Vector2(-14, 6), true)
		var sp: Sprite2D = fa.get("node") as Sprite2D
		_check("运行时：图集精灵已生成", sp != null, true)
		if sp != null:
			_check("运行时：首帧位置 = 玩家位置 + (0,-16) + 左方向偏移",
				sp.global_position, player.global_position + Vector2(0, -16) + Vector2(-6, 0))
			_check("运行时：图集行 = 左方向（row 1）", int(fa.get("row", -1)), 1)
	## 联机表现入口：Client 按 Host 广播的段号/炎标志重播（不排命中、不扣层、不改状态）
	svc.call("reset_transient")
	pst.sakuya_exceed_charges = 1
	player.set("_facing", 0)
	player.call("play_network_weapon_combo_presentation", rq, 1, true)
	_check("联机表现：重播后生成图集精灵", (svc.get("_fx_anims") as Array).size(), 1)
	_check("联机表现：不排命中（纯表现）", (svc.get("_pending_hits") as Array).size(), 0)
	_check("联机表现：不扣 exceed 层数", pst.sakuya_exceed_charges, 1)
	pst.sakuya_exceed_charges = 0
	_check("联机表现：连段阶段不推进（_slash_stage 仍 0）", int(svc.get("_slash_stage")), 0)
	## 联机 Host 读最近一次施放信息（广播用）
	svc.call("reset_transient")
	player.set("_facing", 0)
	pst.sakuya_exceed_charges = 0
	_check("Host：出斩段1", bool(player.call("sakuya_try_red_slash", rq)), true)
	var lc: Dictionary = player.call("sakuya_get_last_combo_cast")
	_check("Host：最近施放段号 = 0", int(lc.get("stage", -1)), 0)
	_check("Host：最近施放炎标志 = false", bool(lc.get("fire", true)), false)
	_check("连段出招期间仍允许移动（不锁移动）", bool(player.call("sakuya_locks_movement")), false)
	_check("连段出招期间仍处于动作忙碌（吞掉其它输入）", bool(player.call("sakuya_is_busy")), true)
	## 段3（红后）动作序列 [4,5] ×110ms = 220ms < total_msec 420ms：旧实现取模循环会播两遍
	svc.call("reset_transient")
	player.call("play_network_weapon_combo_presentation", rq, 2, false)
	_check("连段姿态不循环（_pose_loop=false）", bool(svc.get("_pose_loop")), false)
	svc.set("_pose_start_msec", Time.get_ticks_msec() - 250)
	svc.call("_update_pose", Time.get_ticks_msec())
	_check("段3 走过 250ms 停在末帧 5（不会回到首帧 4 重播）", int(player.get("_special_anim_char_idx")), 5)
	svc.call("reset_transient")
	## 单段专用行走图 walk_texture：设了用本段专用，留空沿用原解析链
	var save_walk: Texture2D = st_rq.walk_texture
	var alt_tex: Texture2D = load("res://art/Characters/咲夜セット挑発.png")
	pst.active_weapon_slot = "secondary"
	player.set("_facing", 0)
	st_rq.walk_texture = null
	_check("未设 walk_texture 出斩", bool(player.call("sakuya_try_red_slash", rq)), true)
	_check("未设 walk_texture → 沿用角色/武器默认行走图",
		svc.get("_pose_tex") == svc.call("_resolve_combo_walk_texture", rq), true)
	(svc.get("_pending_hits") as Array).clear()
	svc.call("reset_transient")
	st_rq.walk_texture = alt_tex
	_check("设了 walk_texture 出斩", bool(player.call("sakuya_try_red_slash", rq)), true)
	_check("walk_texture 生效：本段动作改用专用行走图", svc.get("_pose_tex") == alt_tex, true)
	st_rq.walk_texture = save_walk
	(svc.get("_pending_hits") as Array).clear()
	svc.call("reset_transient")
	st_rq.fx_step_offsets = save_step
	st_rq.fx_char_offsets = save_char
	(svc.get("_pending_hits") as Array).clear()
	svc.call("reset_transient")
	player.call("exit_weapon_mode")

	print("=== 16) HUD 觉醒专属图标切换 / 退出觉醒还原（空主格不残留） ===")
	var hud: CanvasLayer = preload("res://scene/ui/combat_hud.tscn").instantiate()
	add_child(hud)
	await get_tree().process_frame
	await get_tree().process_frame
	var p_icon: TextureRect = hud.get_node_or_null("PrimaryWeaponIcon")
	var s_icon: TextureRect = hud.get_node_or_null("SecondaryWeaponIcon")
	_check("HUD 图标节点存在", p_icon != null and s_icon != null, true)
	if p_icon != null and s_icon != null:
		var empty_tex: Texture2D = load("res://art/Ui/装備アイコン.png")
		var enma_awaken_tex: Texture2D = load("res://art/Ui/装備アイコン閻魔刀マキシマム.png")
		var rq_w_tex: Texture2D = load("res://art/Ui/装備アイコンレッドクイーンW.png")
		pst.awaken_form_active = false
		pst.active_weapon_slot = "secondary"
		await get_tree().process_frame
		await get_tree().process_frame
		_check("普通形态：主格空槽显示占位图标", p_icon.texture == empty_tex, true)
		_check("普通形态：副格显示レッドクイーン图标", s_icon.texture == rq.icon, true)
		pst.awaken_form_active = true
		await get_tree().process_frame
		await get_tree().process_frame
		_check("觉醒形态：主格显示閻魔刀マキシマム图标", p_icon.texture == enma_awaken_tex, true)
		_check("觉醒形态：副格显示レッドクイーンW图标", s_icon.texture == rq_w_tex, true)
		pst.awaken_form_active = false
		await get_tree().process_frame
		await get_tree().process_frame
		_check("退出觉醒：主格空槽还原为占位图标（不残留閻魔刀マキシマム）", p_icon.texture == empty_tex, true)
		_check("退出觉醒：副格图标还原为レッドクイーン", s_icon.texture == rq.icon, true)
	hud.queue_free()
	player.queue_free()
	print("\n失败 %d 项" % _fail)
	await get_tree().process_frame
	get_tree().quit(1 if _fail > 0 else 0)
