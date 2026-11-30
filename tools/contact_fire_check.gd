extends Node2D

const FIX := preload("res://tools/contact_fire_fixture.gd")
const STATUS := preload("res://script/burning_status.gd")
const HAZARD := preload("res://script/hazard_damage.gd")
var checks: int = 0
var failures: int = 0

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
	print("CONTACT_FIRE_CHECK %s %s" % ["PASS" if ok else "FAIL", label])

func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	Global._run_active = false
	Global._run_recorded = true
	Players.clear_seats()
	var old_difficulty: int = Global.selected_difficulty
	Global.selected_difficulty = 1
	var p: CharacterBody2D = FIX.player(self, 1)
	var e: CharacterBody2D = FIX.enemy(self, 100, false)
	var prop: Node2D = FIX.prop(self)
	check(not prop.contact_fire_enabled, "generic prop defaults off")
	prop._process(0.5)
	check(p.current_hp == 10000 and e.current_hp == 10000, "disabled no damage")
	prop.contact_fire_enabled = true
	prop._process(0.01)
	check(p.current_hp == 9998 and e.current_hp == 9998, "static prop damages player and enemy")
	check(p._burning_time > 0 and e._burning_time > 0, "contact applies burning to both")
	check(p.has_node("BurnEffect") and e.has_node("BurnEffect"), "both have attached flames")
	prop._process(0.01)
	check(p.current_hp == 9998, "contact interval prevents per-frame damage")
	prop._process(0.2)
	check(p.current_hp == 9996 and e.current_hp == 9996, "contact repeats on interval")
	for difficulty: int in range(4):
		Global.selected_difficulty = difficulty
		var expected: float = 15.0 * Global.difficulty_enemy_damage()
		p.current_hp = 10000
		e.current_hp = 10000
		p._burn_tick = 0
		e._burn_tick = 0
		p._ignite_burn()
		e._burning_time = STATUS.DURATION
		p._update_burn_status(0.01)
		e._update_element_status(0.01)
		check(is_equal_approx(10000.0 - p.current_hp, expected), "player difficulty tick %d" % difficulty)
		check(is_equal_approx(10000.0 - e.current_hp, expected), "enemy difficulty tick %d" % difficulty)
		check(is_equal_approx(Players.get_state_for_entity(p).current_hp, p.current_hp), "DoT syncs seat HP %d" % difficulty)
		var before: float = p.current_hp
		p._update_burn_status(0.1)
		check(p.current_hp == before, "DoT does not tick before 0.5 sec %d" % difficulty)
	Global.selected_difficulty = 1
	# 持续点燃不能反复重置 tick，饿死燃烧伤害。
	p.current_hp = 10000
	p._burn_tick = 0
	for i: int in range(20):
		p._ignite_burn()
		p._update_burn_status(0.2)
	check(p.current_hp <= 9895.0, "repeated ignition cannot starve DoT ticks")
	var before: float = p.current_hp
	p.set_meta("finale_cinematic", true)
	p._update_burn_status(0.6)
	check(p.current_hp == before, "finale protects player from burning")
	p.remove_meta("finale_cinematic")
	# 半径/偏移/分类开关互不影响火堆贴图或挡路碰撞。
	p.position = prop.position + Vector2(100, 0)
	e.position = p.position
	before = p.current_hp
	prop._process(1.0)
	check(p.current_hp == before, "outside radius no direct damage")
	prop.contact_fire_offset = Vector2(100, 0)
	prop.contact_fire_hurts_enemies = false
	var enemy_before: float = e.current_hp
	prop._process(1.0)
	check(p.current_hp == before - 2 and e.current_hp == enemy_before, "offset and enemy toggle")
	prop.contact_fire_hurts_players = false
	prop.contact_fire_hurts_enemies = true
	before = p.current_hp
	prop._process(1.0)
	check(p.current_hp == before and e.current_hp == enemy_before - 2, "player toggle independent")
	prop.contact_fire_hurts_players = true
	prop.contact_fire_ignites = false
	p._burning_time = 0
	e._burning_time = 0
	prop._process(1.0)
	check(p._burning_time == 0 and e._burning_time == 0, "can disable debuff separately")
	prop.consume("test")
	before = p.current_hp
	prop._process(1.0)
	check(p.current_hp == before and prop.consumed, "consumed prop stops damage immediately")
	# 与燃烧瓶共用的入口、敌人抗火及训练木偶组。
	e.resist_fire = true
	HAZARD.apply_radius(get_tree(), e.position, 40, 2, WeaponData.Element.FIRE, false)
	check(e._burning_time == 0, "enemy fire resistance preserved")
	var patch := FirePatch.new()
	patch._radius = 1
	patch._damage = 3
	patch._source_is_player_origin = false
	add_child(patch)
	patch.set_process(false)
	patch.position = p.position
	before = p.current_hp
	patch._burn()
	check(p.current_hp == before - 3 and p._burning_time > 0, "molotov shares damage and debuff path")
	patch.queue_free()
	# DoT 自然结束时仍冰冻也要摘火焰；镜像染色切换不会丢失火焰状态位。
	e.resist_fire = false
	e._burning_time = 0.01
	e._frozen_time = 10
	e._update_element_status(0.02)
	await get_tree().process_frame
	check(not e.has_node("BurnEffect"), "burn expiry removes fire while frozen")
	e.network_presentation_only = true
	e.apply_network_element_tint(3)
	check(e.has_node("BurnEffect"), "enemy mirror fire bit works alongside ice")
	e.apply_network_element_tint(2)
	await get_tree().process_frame
	check(not e.has_node("BurnEffect"), "enemy mirror clears fire without clearing ice")
	# 实际地图只给现有十处火堆启用，保留其他作者数据。
	var map_scene: PackedScene = load("res://scene/maps/死亡岛-第二关-监狱内.tscn")
	var state: SceneState = map_scene.get_state()
	var enabled: int = 0
	for i: int in state.get_node_count():
		for j: int in state.get_node_property_count(i):
			if state.get_node_property_name(i, j) == &"contact_fire_enabled" and state.get_node_property_value(i, j):
				enabled += 1
	check(enabled > 0, "authored prison fires opt in to contact damage")
	await check_spit()
	p.queue_free()
	e.queue_free()
	prop.queue_free()
	await get_tree().process_frame
	Players.clear_seats()
	Global.selected_difficulty = old_difficulty
	await get_tree().create_timer(1.0).timeout
	print("CONTACT_FIRE_COMPLETE checks=%d failures=%d" % [checks, failures])
	get_tree().quit(0 if failures == 0 else 1)

func check_spit() -> void:
	var data: SpecialEnemyData = load("res://tres/specials/ブレインディモス.tres")
	var enemy: CharacterBody2D = FIX.enemy(self, 200, false)
	data.apply_to_enemy(enemy)
	check(enemy.spit_trigger_min_dist == 96 and enemy.spit_trigger_max_dist == 200, "authored spit trigger band 96..200")
	check(enemy.spit_projectile_range == 256, "spit data injects 256px range")
	var chase: Node = enemy.get_node("StateMachine/Chase")
	var target := CharacterBody2D.new()
	add_child(target)
	for distance: float in [95.0, 96.0, 150.0, 200.0, 201.0]:
		target.position = enemy.position + Vector2(distance, 0)
		check(chase._can_spit(enemy, target) == (distance >= 96 and distance <= 200), "spit trigger boundary %.0f" % distance)
	for mirror: bool in [false, true]:
		for speed: float in [100.0, 600.0, 1200.0]:
			var acid: EnemyAcidSpit = load("res://object/enemy_acid_spit.tscn").instantiate()
			acid.position = Vector2(2000, 2000)
			acid.direction = Vector2(1, 1)
			acid.speed = speed
			acid._authoritative = not mirror
			add_child(acid)
			acid.set_physics_process(false)
			acid.get_node("ImpactSound").stream = null
			var start: Vector2 = acid.position
			for i: int in range(300):
				if acid._dead:
					break
				acid._physics_process(0.01)
			check(is_equal_approx(acid.position.distance_to(start), 256.0), "range independent of speed mirror=%s speed=%.0f" % [mirror, speed])
			check(acid._dead, "acid expires at range")
			acid.queue_free()
		enemy.network_presentation_only = mirror
		# 真实 EnemySpitState 发射参数透传。
	var spit: Node = enemy.get_node("StateMachine/Spit")
	enemy._player_ref = target
	enemy.network_presentation_only = false
	spit._seq = [3, 4]
	spit._fire_acid(enemy)
	var fired: EnemyAcidSpit
	for child: Node in get_children():
		if child is EnemyAcidSpit and not child.is_queued_for_deletion():
			fired = child
	check(fired != null and fired.max_distance == 256, "real firing state passes range")
	if fired:
		fired.queue_free()
	target.queue_free()
	enemy.queue_free()
	await get_tree().process_frame
