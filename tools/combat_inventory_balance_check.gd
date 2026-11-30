extends Node2D

## Real production inventory/death/projectile regression; no save or export writes.
const FIX := preload("res://tools/contact_fire_fixture.gd")
const BULLET := preload("res://script/bullet.gd")
const OIL := preload("res://script/oil_barrel.gd")
var checks: int = 0
var failures: int = 0

class Target extends StaticBody2D:
	var damage_received: float = 0.0
	var headshot: bool = false
	func take_damage(amount: float, _kb: float = 0.0, _dir: Vector2 = Vector2.ZERO, critical: bool = false, _stun: float = 0.0, _inv: float = 0.0, _sid: int = 0, _element: int = 0, _heat: bool = false) -> void:
		damage_received += amount
		headshot = critical

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok: failures += 1
	print("COMBAT_INVENTORY %s %s" % ["PASS" if ok else "FAIL", label])

func barrel_count() -> int:
	var count: int = 0
	for node: Node in get_tree().get_nodes_in_group("ground_pickup"):
		if node.get_script() == OIL and not node.is_queued_for_deletion(): count += 1
	return count

func new_player() -> CharacterBody2D:
	var p: CharacterBody2D = FIX.player(self, 1)
	p.network_controlled = false
	p.get_node("StateMachine").set_process(false)
	p.get_node("StateMachine").set_physics_process(false)
	p.animation_timer.stop()
	return p

func make_bullet(wd: WeaponData, scale: float = 1.0) -> Node2D:
	var bd: BulletData = wd.bullet_list[0]
	var b: Node2D = load("res://object/bullet.tscn").instantiate()
	add_child(b)
	b.setup(bd.build_setup_params(wd, bd.get_effective_damage(wd.attack_power) * scale, false))
	b.set_physics_process(false)
	return b

func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	Global._run_active = false
	Global._run_recorded = true
	Players.clear_seats()
	var p: CharacterBody2D = new_player()
	var state: PlayerState = Players.get_state_for_entity(p)
	state.carried_oil_barrel = true
	var count: int = barrel_count()
	p.current_hp = 0
	p._die()
	check(not state.carried_oil_barrel, "single-player death clears carried barrel")
	check(barrel_count() == count + 1, "single-player death drops exactly one barrel")
	p._apply_drop_local(p.position)
	check(barrel_count() == count + 1, "repeated drop is idempotent")
	p.queue_free()
	await get_tree().process_frame
	Players.clear_seats()
	p = new_player()
	state = Players.get_state_for_entity(p)
	state.carried_oil_barrel = true
	check(Players.try_add_team_spray(load("res://object/item_first_aid_spray.tres")), "seed isolated auto-revive spray")
	count = barrel_count()
	p.current_hp = 0
	p._die()
	check(p.current_hp > 0 and not p._is_dying, "auto-spray revives before death")
	check(state.carried_oil_barrel and barrel_count() == count, "auto-revive retains carried barrel")
	state.carried_oil_barrel = false
	var old: ItemData = load("res://object/item_painkiller.tres")
	var fresh: ItemData = load("res://object/item_adrenaline.tres")
	state.support_item = old
	var pickup: Node2D = load("res://object/healing_pickup.tscn").instantiate()
	pickup.item = fresh
	add_child(pickup)
	pickup.set_process(false)
	pickup._player_ref = p
	check(pickup._is_slot_replacement(state) and pickup._needs_key_press(state), "full support slot requires explicit replacement")
	check(pickup._do_pickup(), "support replacement succeeds")
	check(state.support_item == fresh, "new support stored")
	var drops: Array[Node] = []
	for child: Node in get_children():
		if child.get_script() == pickup.get_script() and child != pickup and not child.is_queued_for_deletion(): drops.append(child)
	check(drops.size() == 1 and drops[0].item == old, "old support drops instead of disappearing")
	if not drops.is_empty():
		check(drops[0].global_position.distance_to(p.global_position) < 100, "replacement lands near player")
		check(drops[0]._needs_key_press(state), "dropped support cannot auto-swap repeatedly")
		state.support_item = null
		check(not drops[0]._is_slot_replacement(state), "empty support slot preserves automatic pickup")
	for filename: String in ["weapon_shotgun", "weapon_shotgun_02", "weapon_shotgun_03"]:
		var wd: WeaponData = load("res://object/%s.tres" % filename)
		var b: Node2D = make_bullet(wd)
		for row: Array in [[-1, 40, 100], [0, 40, 100], [80, 35, 60], [160, 30, 20], [500, 30, 20]]:
			check(is_equal_approx(b.get_damage_at_distance(row[0]), row[1]) and is_equal_approx(b.get_critical_rate_at_distance(row[0]), row[2]), "%s distance=%s damage/crit" % [filename, row[0]])
		var target := Target.new()
		add_child(target)
		b._hit(target, 0.0)
		check(target.headshot and is_equal_approx(target.damage_received, 40 * wd.critical_damage), "%s actual close hit guarantees critical" % filename)
		b.queue_free()
		target.queue_free()
		b = make_bullet(wd, 1.5)
		check(is_equal_approx(b.get_damage_at_distance(0), 60) and is_equal_approx(b.get_damage_at_distance(160), 45), "falloff preserves firing damage multiplier")
		b.queue_free()
	var pistol: WeaponData = load("res://object/weapon_pistol.tres")
	var normal: Node2D = make_bullet(pistol)
	check(not pistol.distance_falloff_enabled and is_equal_approx(normal.get_damage_at_distance(500), normal.damage), "other guns retain original damage")
	check(is_equal_approx(normal.get_critical_rate_at_distance(500), pistol.critical_rate), "other guns retain original critical chance")
	normal.queue_free()
	var custom: WeaponData = load("res://object/weapon_shotgun.tres").duplicate()
	custom.falloff_near_distance = 40
	custom.falloff_far_distance = 240
	custom.falloff_near_critical_rate = 0
	custom.falloff_far_critical_rate = 0
	var b: Node2D = make_bullet(custom)
	check(is_equal_approx(b.get_damage_at_distance(140), 35), "editable distance endpoints respected")
	var target := Target.new()
	add_child(target)
	b._hit(target, 240)
	check(not target.headshot and is_equal_approx(target.damage_received, 30), "actual far hit uses endpoint damage")
	b.queue_free()
	target.queue_free()
	# Real swept collision: each penetrated victim uses its own contact distance.
	b = make_bullet(custom)
	b.position = Vector2(2000, 2000)
	b._area.collision_mask = 16384
	b.destroy_on_hit = false
	b.penetration = 10
	b._distance_traveled = 20
	b._hit_effect_anim = null
	b._silent_hit = true
	var targets: Array[StaticBody2D] = []
	for x: int in [50, 120]:
		var victim := Target.new()
		victim.collision_layer = 16384
		victim.collision_mask = 0
		var shape := CollisionShape2D.new()
		var rect := RectangleShape2D.new()
		rect.size = Vector2(2, 10)
		shape.shape = rect
		victim.add_child(shape)
		add_child(victim)
		victim.position = b.position + Vector2(x, 0)
		targets.append(victim)
	await get_tree().physics_frame
	await get_tree().physics_frame
	b._sweep(b.position, b.position + Vector2(200, 0))
	check(absf(targets[0].damage_received - b.get_damage_at_distance(69)) < 0.1, "swept first collision uses true path distance")
	check(absf(targets[1].damage_received - b.get_damage_at_distance(139)) < 0.1, "penetration uses each target contact not frame endpoint")
	b.queue_free()
	for victim: Node in targets: victim.queue_free()
	for row: Array in [["knife",20], ["combat_knife",35], ["knuckles",25], ["frypan",30], ["pipe",35], ["metal_bat",45], ["shovel",50], ["uchigatana",60], ["fire_axe",70], ["sledgehammer",75]]:
		var wd: WeaponData = load("res://object/weapon_%s.tres" % row[0])
		check(wd.critical_rate >= row[1], "%s melee critical increased" % row[0])
	var scene: PackedScene = load("res://scene/maps/死亡岛-第四关-港口.tscn")
	var ss: SceneState = scene.get_state()
	var interval: float = 0
	for i: int in ss.get_node_count():
		if ss.get_node_name(i) == &"InfiniteHordeMachine":
			for j: int in ss.get_node_property_count(i):
				if ss.get_node_property_name(i,j) == &"spawn_interval": interval = ss.get_node_property_value(i,j)
	check(interval == 5.0, "harbor endless horde interval is five seconds")
	# Single-player production input and actual Shove state cancellation.
	var cd: CharacterData = p.current_character.duplicate()
	cd.mukiri_walk_texture = p.walk_texture
	cd.mukiri_char_sequence = [0, 1]
	cd.mukiri_frame_durations = [0.08, 0.08]
	p.current_character = cd
	var wd: WeaponData = load("res://object/weapon_pistol.tres")
	state.equipment["primary"] = wd
	state.active_weapon_slot = "primary"
	var sm: Node = p.get_node("StateMachine")
	p.set_meta("weapon_skip_raise", true)
	sm.request_state("Ranged")
	p._mukiri_last_attempt_msec = -10000
	p._mukiri_window_until_msec = 0
	Input.action_press("确定键")
	p._update_sa_state(0.0)
	check(p._mukiri_window_until_msec == 0, "attack button no longer opens mukiri window")
	Input.action_release("确定键")
	await get_tree().process_frame
	Input.action_press("推击键")
	p._update_sa_state(0.0)
	check(p._mukiri_window_until_msec > Time.get_ticks_msec(), "shove button opens mukiri while weapon raised")
	Input.action_release("推击键")
	p.remember_return_pose_state()
	sm.request_state("Shove")
	var shove: Node = sm.current_state
	shove._create_shove_hitbox()
	check(sm.current_state_name() == "Shove" and is_instance_valid(shove._hitbox), "real shove started with hitbox")
	check(p._should_negate_hit(10.0), "raised weapon mukiri negates incoming hit")
	check(sm.current_state_name() == "Ranged" and not p.is_shove_mode_active(), "successful mukiri interrupts shove and restores raised pose")
	check(shove._hitbox == null, "successful mukiri synchronously removes shove hitbox")
	check(not p.can_shove(), "mukiri has priority over same-frame shove input")
	var parry_rect: Rect2 = p.sprite.region_rect
	p.set_attack_char_index(5)
	p._refresh_sprite()
	check(p.sprite.region_rect == parry_rect, "state and timer refresh cannot overwrite mukiri animation")
	for tick: int in range(120):
		if not p._mukiri_anim_busy: break
		await get_tree().physics_frame
	check(not p._mukiri_anim_busy and p.is_weapon_mode_active(), "mukiri finishes without lowering raised weapon busy=%s mode=%s state=%s" % [p._mukiri_anim_busy, p.is_weapon_mode_active(), sm.current_state_name()])
	# Empty-handed shove must restore Idle before checking the original counter rule.
	sm.request_state("Idle")
	p.exit_weapon_mode()
	p._mukiri_last_attempt_msec = -10000
	p._try_mukiri_input()
	p.remember_return_pose_state()
	sm.request_state("Shove")
	p._counter_cooldown_until_msec = 0
	check(p._should_negate_hit(10), "empty-handed shove also allows successful mukiri")
	check(sm.current_state_name() == "Idle" and not p.is_weapon_mode_active(), "empty-handed mukiri never leaves weapon raised")
	check(p._counter_cooldown_until_msec > Time.get_ticks_msec(), "empty-handed successful mukiri still triggers character counter")
	for tick: int in range(120):
		if not p._mukiri_anim_busy: break
		await get_tree().physics_frame
	await get_tree().process_frame
	cd.mukiri_char_sequence = []
	p._mukiri_last_attempt_msec = -10000
	p._try_mukiri_input()
	p.remember_return_pose_state()
	sm.request_state("Shove")
	check(p._should_negate_hit(1) and not p.is_shove_mode_active(), "missing animation still interrupts shove")
	check(not p.can_shove(), "missing animation still prevents same-frame shove restart")
	await get_tree().process_frame
	# Keep existing Heat/life/cinematic/throw guards.
	for guard: String in ["heat", "death", "swallowed", "finale", "throwable"]:
		p._mukiri_window_until_msec = 0
		p._mukiri_last_attempt_msec = -10000
		p._heat_time = 1.0 if guard == "heat" else 0.0
		p._is_dying = guard == "death"
		p.network_swallow_locked = guard == "swallowed"
		p.set_meta("finale_cinematic", guard == "finale")
		p._throwable_mode = guard == "throwable"
		p._try_mukiri_input()
		check(p._mukiri_window_until_msec == 0, "mukiri retains %s guard" % guard)
	p._heat_time = 0
	p._is_dying = false
	p.network_swallow_locked = false
	p.remove_meta("finale_cinematic")
	p._throwable_mode = false
	for child: Node in get_children(): child.queue_free()
	await get_tree().process_frame
	Players.clear_seats()
	await get_tree().create_timer(1.0).timeout
	print("COMBAT_INVENTORY_COMPLETE checks=%d failures=%d" % [checks, failures])
	get_tree().quit(0 if failures == 0 else 1)
