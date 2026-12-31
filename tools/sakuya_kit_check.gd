extends Node

## 咲夜（桜井咲夜）专属机制回归（2026-12-30）
##   ① 角色资源：固定副装备レッドクイーン、TP 不自动回复、SA / 觉醒 / 反击配置
##   ② イクシード：丢弃键蓄力 3 层、红后斩击消耗 1 层变炎属性
##   ③ 挑発：辅助品槽为空 + 举武器 → 附近敌人数量 ×5 TP
##   ④ 伤害积攒 TP：50 伤害 +1（ウィルス活性化中/ショウダウン中不积攒）
##   ⑤ ウィルス活性化：TP 持续消耗、格斗 ×3、被伤 ×0.5、回血
##   ⑥ ハイキック反击：前方超推 + TP +2
##   ⑦ デビルブリンガー：抓取 → 前投/背投，动作中无敌
##   ⑧ ショウダウン：推击×2→确定键，前摇可打断，之后无敌多段
##   ⑨ マキシマムベッド：长按三段蓄力，消耗 5 TP 放冲击波
##   ⑩ 二刀流：打刀伤害 ×1.25
## 用法：godot --headless --path . res://tools/sakuya_kit_check.tscn

const PLAYER_SCENE := preload("res://object/player.tscn")
const SAKUYA_PATH := "res://object/character_sakuya.tres"
const RED_QUEEN_PATH := "res://object/weapon_red_queen.tres"
const UCHI_PATH := "res://object/weapon_uchigatana.tres"
const WHITELIST := preload("res://script/network_whitelist.gd")
const CATALOG := preload("res://script/item_catalog_data.gd")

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

	print("=== 10) ショウダウン（推击×2→确定键） ===")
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
	_check("第一段推击 = 放行推击（蓄势 1/2）", bool(player.call("sakuya_try_showdown_shove")), false)
	_check("第二段推击 = 连段输入", bool(player.call("sakuya_try_showdown_shove")), true)
	_check("确定键收尾 → 发动", bool(player.call("sakuya_try_showdown_finish")), true)
	_check("进入动作锁定", bool(player.call("sakuya_is_busy")), true)
	## 前摇期间未无敌、受击取消
	_check("前摇未无敌", bool(player.call("sakuya_is_invincible")), false)
	svc.call("on_incoming_hit")
	_check("觉醒中前摇受击不取消（锁定保持）", bool(player.call("sakuya_is_busy")), true)
	## 再发动并推进到无敌帧
	player.call("sakuya_try_showdown_shove")
	player.call("sakuya_try_showdown_shove")
	player.call("sakuya_try_showdown_finish")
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

	print("=== 12) 无觉醒：MAXBED 不可蓄力，ショウダウン可发动（X→X→Z 不要求觉醒） ===")
	_check("未觉醒不可蓄力", bool(player.call("sakuya_can_maximum", rq)), false)
	player.call("enter_weapon_mode", rq)
	_check("普通形态第一段推击放行推击", bool(player.call("sakuya_try_showdown_shove")), false)
	_check("普通形态第二段推击消费", bool(player.call("sakuya_try_showdown_shove")), true)
	_check("普通形态确定键可发动", bool(player.call("sakuya_try_showdown_finish")), true)
	svc.call("on_incoming_hit")
	_check("普通形态前摇可被受击取消", bool(player.call("sakuya_is_busy")), false)
	svc.set("_busy_until_msec", 0)
	svc.set("_invincible_until_msec", 0)
	svc.set("_invincible_from_msec", 0)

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
