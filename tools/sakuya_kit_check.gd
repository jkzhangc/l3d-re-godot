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
	var hit_count: int = 0
	func take_damage(damage: float, knockback_force: float = 0.0, _direction: Vector2 = Vector2.ZERO,
			_headshot: bool = false, _knockback_stun: float = 0.0, _hitstun: float = 0.0,
			_source_id: int = 0, element: int = 0, _explosive: bool = false, _keep: bool = false) -> void:
		hit_count += 1
		last_damage = damage
		last_knockback = knockback_force
		last_element = element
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
	_check_range("反击伤害 = 攻击×2.5", target.last_damage, 34.5, 36.0)
	_check("反击 TP +2", pst.current_tp, 12)
	target.free()

	print("=== 8) ウィルス活性化（觉醒） ===")
	pst.current_tp = 100
	player.set("_awaken_active", false)
	_check("觉醒发动成功", bool(player.call("_activate_awaken_core")), true)
	_check("觉醒生效", bool(player.call("is_awaken_active")), true)
	_check("觉醒射击倍率 = 1（不强化射击）", float(player.call("get_awaken_damage_mult")), 1.0)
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
	var svc: RefCounted = player.get("_sakuya")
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
	_check("觉醒解除", bool(player.call("is_awaken_active")), false)
	_check("解除后二刀流倍率 = 1.25", float(player.call("sakuya_get_melee_damage_mult", uchi)), 1.25)

	print("=== 9) デビルブリンガー ===")
	pst.current_tp = 0
	var grabber: FakeEnemy = _make_enemy(Vector2(50, 0))
	var skill: SkillData = sakuya.skills[0]
	player.call("sakuya_start_devil_bringer", skill)
	_check("抓取成功", bool(player.call("sakuya_is_grabbing")), true)
	_check("抓取时无敌", bool(player.call("sakuya_is_invincible")), true)
	_check("按住方向时朝向 = 右", player.call("get_facing_vector"), Vector2.RIGHT)
	svc.call("update", 0.016, false)
	var expect_pos: Vector2 = (player as Node2D).global_position + Vector2(26, 0)
	_check("目标被拉到面前", grabber.global_position.distance_to(expect_pos) < 4.0, true)
	svc.call("_throw_grab", true)
	_check("前投伤害命中", grabber.hit_count >= 1, true)
	_check_range("投掷伤害 = 攻击×8", grabber.last_damage, 110.0, 114.0)
	_check("投掷后不再抓取", bool(player.call("sakuya_is_grabbing")), false)
	_check("投掷收招仍无敌", bool(player.call("sakuya_is_invincible")), true)
	grabber.free()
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
	player.set("current_hp", 150.0)
	pst.current_hp = 150.0
	var dummy: FakeEnemy = _make_enemy(Vector2(50, 0), 2000.0)
	_check("第一段推击 = 连段输入", bool(player.call("sakuya_try_showdown_shove")), true)
	_check("第二段推击 = 连段输入", bool(player.call("sakuya_try_showdown_shove")), true)
	_check("确定键收尾 → 发动", bool(player.call("sakuya_try_showdown_finish")), true)
	_check("进入动作锁定", bool(player.call("sakuya_is_busy")), true)
	## 前摇期间未无敌、受击取消
	_check("前摇未无敌", bool(player.call("sakuya_is_invincible")), false)
	svc.call("on_incoming_hit")
	_check("前摇受击取消（锁定解除）", bool(player.call("sakuya_is_busy")), false)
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
		_check_range("第一段伤害 = 攻击×3×1.2", dummy.last_damage, 49.0, 52.0)
	dummy.free()
	svc.set("_pending_hits", [])
	svc.set("_showdown_in_progress", false)
	svc.set("_invincible_until_msec", 0)
	svc.set("_invincible_from_msec", 0)
	svc.set("_busy_until_msec", 0)
	player.call("deactivate_awaken")

	print("=== 11) マキシマムベッド ===")
	player.call("enter_weapon_mode", rq)
	pst.current_tp = 50
	player.call("_activate_awaken_core")
	player.call("sakuya_begin_maximum")
	_check("蓄力中", bool(player.call("sakuya_is_max_charging")), true)
	_check("蓄力中锁定", bool(player.call("sakuya_is_busy")), true)
	var max_target: FakeEnemy = _make_enemy(Vector2(60, 0), 2000.0)
	svc.set("_max_charge_started_msec", Time.get_ticks_msec() - 1600)
	player.call("sakuya_release_maximum")
	_check("蓄力结束", bool(player.call("sakuya_is_max_charging")), false)
	_check("消耗 5 TP", pst.current_tp, 45)
	_check("冲击波命中", max_target.hit_count, 1)
	_check_range("三段伤害 = 攻击×3×4.5", max_target.last_damage, 187.0, 191.0)
	max_target.free()
	svc.set("_busy_until_msec", 0)
	player.call("deactivate_awaken")

	print("=== 12) 无觉醒时不可蓄力/连段 ===")
	_check("未觉醒不可蓄力", bool(player.call("sakuya_can_maximum", rq)), false)
	_check("未觉醒不可进入连段", bool(player.call("sakuya_try_showdown_shove")), false)

	player.queue_free()
	print("\n失败 %d 项" % _fail)
	await get_tree().process_frame
	get_tree().quit(1 if _fail > 0 else 0)
