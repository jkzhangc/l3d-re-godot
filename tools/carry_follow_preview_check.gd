extends "res://tools/carry_melee_regression_check.gd"

const GRENADE := preload("res://object/item_grenade.tres")

func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	Players.clear_seats()
	_world = WorldProbe.new()
	_world.name = "NetworkWorld"
	_world.net = NetStub.new()
	add_child(_world)
	_state = PlayerState.new()
	_state.character = CHARACTER
	_state.character_path = CHARACTER.resource_path
	_state.owner_peer_id = 2
	_state.current_hp = CHARACTER.get_effective_max_hp()
	_state.equipment["primary"] = KNIFE
	var seat: int = Players.add_seat(_state)
	_player = PLAYER.instantiate()
	_player.configure_network_entity(2, 2)
	_player.current_character = CHARACTER
	add_child(_player)
	Players.register_entity(_player, seat)
	Players.set_local_entity(_player)
	_player.apply_network_spawn_state(CHARACTER, _state.current_hp, Vector2(400, 400), 0, true)
	_player.set_process(false)
	_player.animation_timer.stop()
	_world._players[2] = {"node": _player, "state": _state, "input": Vector2.ZERO,
		"moving": false, "walking": false}
	await _carry_shove()
	await _follow_melee()
	await _ready_preview()
	_world.queue_free()
	_player.queue_free()
	await get_tree().process_frame
	Players.clear_seats()
	await get_tree().create_timer(1.0).timeout
	_check(_checks == 47, "全部47条行为断言执行到末尾")
	print("CARRY_FOLLOW_PREVIEW_RESULT checks=%d failures=%d" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)

func _target(at: Vector2) -> EnemyProbe:
	var target := EnemyProbe.new()
	target.collision_layer = 8
	target.collision_mask = 0
	var collision := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	rect.size = Vector2(8, 8)
	collision.shape = rect
	target.add_child(collision)
	target.position = at
	add_child(target)
	return target

func _carry_shove() -> void:
	var wd := KNIFE.duplicate() as WeaponData
	wd.shove_sound = null
	wd.shove_hit_sound = null
	_state.equipment["primary"] = wd
	_player.apply_oil_barrel_carry(true)
	_player.unlock_facing()
	_player.update_facing(Vector2.DOWN)
	_world.net.is_host = true
	var target := _target(_player.global_position + Vector2.DOWN * wd.shove_range_forward_offset)
	_world._enemies[1] = {"node_id": target.get_instance_id()}
	await get_tree().physics_frame
	await get_tree().physics_frame
	# Input just_pressed uses process/physics frame domains; inject in the same process domain as capture.
	await get_tree().process_frame
	Input.action_press("推击键")
	_world._capture_shove_input()
	Input.action_release("推击键")
	_check(_player.is_shove_mode_active() and _state.carried_oil_barrel, "Host capture admits carry shove without dropping barrel")
	var packet: Dictionary = _world._public_state(2)
	_world._ensure_client_player(2, packet, false)
	_check(_player.is_shove_mode_active() and _player.get_weapon_data() != null, "carry snapshot preserves running shove animation data")
	var token: int = _player._network_attack_token
	_world._try_host_shove(2)
	_check(_player._network_attack_token == token, "carry shove still respects action busy window")
	_world._try_host_attack(2)
	_world._try_host_toggle_weapon(2)
	_check(_player._network_attack_token == token, "carry shove does not enable weapon attack or raise")
	await get_tree().create_timer(wd.get_shove_total_duration() + 0.18).timeout
	_check(target.hits == 1, "Host carry shove applies knockback through real physics once")
	_check(_state.carried_oil_barrel and not _player.is_weapon_mode_active() and not _player.is_shove_mode_active(), "network shove returns to carrying empty-hand pose")
	_check(not _player.is_facing_locked(), "carry shove does not leave facing locked")
	_world._combat_busy_until_msec.clear()
	_player._shove_cooldown_timer = 1.0
	_world._try_host_shove(2)
	_check(not _player.is_shove_mode_active(), "carry shove respects fatigue cooldown")
	_player._shove_cooldown_timer = 0.0
	_player._shove_fatigue_count = 0
	_player.network_controlled = false
	var sm := _player.get_node("StateMachine") as StateMachine
	Input.action_press("推击键")
	_player._try_shove_interrupt()
	Input.action_release("推击键")
	_check(sm.current_state_name() == "Shove" and _state.carried_oil_barrel, "single-player carry input enters real Shove state")
	var shove := sm.current_state
	for i: int in wd.get_shove_char_sequence().size():
		shove.process_update(wd.get_shove_frame_duration(i) + 0.001)
		await get_tree().physics_frame
		await get_tree().physics_frame
		if sm.current_state == shove:
			shove.physics_update(1.0 / 60.0)
	_check(target.hits == 2, "single-player carry shove also hits through real physics")
	_check(sm.current_state_name() == "Idle" and _state.carried_oil_barrel and not _player.is_weapon_mode_active(), "single-player shove returns to Idle holding barrel")
	_check(_player._shove_fatigue_count == 1, "single-player carry shove still consumes fatigue")
	_player.network_controlled = true
	_world.net.is_host = false
	_player.apply_oil_barrel_carry(false)
	_world._enemies.clear()
	target.queue_free()
	await get_tree().process_frame

func _follow_melee() -> void:
	var wd := KNIFE.duplicate() as WeaponData
	wd.melee_attack_char_sequence = [0, 1, 2]
	wd.melee_attack_frame_durations = [0.05, 0.5, 1.0]
	wd.melee_hit_at_sequence_indices = [1] as Array[int]
	wd.melee_range_size = Vector2(64, 20)
	wd.melee_range_forward_offset = 44.0
	wd.melee_attack2_enabled = true
	wd.melee_attack2_frame_durations = [0.05, 0.6, 1.0]
	wd.melee_attack2_range_size = Vector2(36, 12)
	wd.melee_attack2_range_forward_offset = 70.0
	wd.attack_sound = null
	wd.hit_sound = null
	wd.critical_rate = 0
	_state.equipment["primary"] = wd
	Global.debug_visuals = true
	var attack := MELEE.new()
	attack.character = _player
	_player.add_child(attack)
	attack.enter()
	for stage: int in [1, 2]:
		if stage == 2:
			attack._start_second_attack()
		attack.process_update(0.051)
		for direction: Vector2 in [Vector2.RIGHT, Vector2.UP, Vector2.LEFT, Vector2.DOWN]:
			_player.global_position += Vector2(113, 97)
			_player.unlock_facing()
			_player.update_facing(direction)
			attack.physics_update(1.0 / 60.0)
			var forward: float = 44.0 if stage == 1 else 70.0
			_check(attack._hitbox.global_position.is_equal_approx(_player.global_position + direction * forward), "stage %d hitbox follows movement + directional offset %s" % [stage, direction])
			var shape: RectangleShape2D = (attack._hitbox.get_child(0) as CollisionShape2D).shape
			_check(shape.size == wd.get_melee_range_size_for_facing(_player.facing, stage == 2), "stage %d directional rectangle matches real shape %s" % [stage, direction])
		var target := _target(attack._hitbox.global_position)
		await get_tree().physics_frame
		await get_tree().physics_frame
		_player.global_position += Vector2(300, 200)
		_player.update_facing(Vector2.RIGHT)
		attack.physics_update(1.0 / 60.0)
		_check(target.hits == 0, "stage %d stale Area overlap at previous location cannot deal damage" % stage)
		target.global_position = attack._hitbox.global_position
		await get_tree().physics_frame
		await get_tree().physics_frame
		attack.physics_update(1.0 / 60.0)
		_check(target.hits == 1, "stage %d target at moving hitbox receives damage once" % stage)
		_player.global_position += Vector2(200, 160)
		_player.update_facing(Vector2.UP)
		attack.physics_update(1.0 / 60.0)
		_check(attack._hitbox.global_position.is_equal_approx(_player.global_position + Vector2.UP * (44.0 if stage == 1 else 70.0)), "stage %d hitbox still follows after first hit until active frame ends" % stage)
		attack.process_update(0.501 if stage == 1 else 0.601)
		_check(attack._hitbox == null and attack._debug_region == null, "stage %d moving hitbox still expires at configured hit frame end" % stage)
		target.queue_free()
		await get_tree().process_frame
	attack.exit()
	attack.queue_free()
	Global.debug_visuals = false
	await get_tree().process_frame

func _ready_preview() -> void:
	_world.net.is_host = true
	_world._combat_busy_until_msec.clear()
	_state.throwable = GRENADE
	_state.throwable_count = 2
	_player.unlock_facing()
	_world._try_host_set_throwable_held(2, true)
	_check(is_instance_valid(_player._network_throw_aim_indicator), "held READY state displays trajectory before attack input")
	_check(not _world._get_host_throwable_state(2).aiming and not _player.is_facing_locked(), "showing READY trajectory does not enter AIM or lock facing")
	_world._try_host_throw_throwable(2)
	_check(_state.throwable_count == 2 and _world._is_host_throwable_held(2), "releasing prepare without AIM cannot throw or consume inventory")
	for direction: Vector2 in [Vector2.RIGHT, Vector2.UP, Vector2.LEFT, Vector2.DOWN]:
		_player.update_facing(direction)
		_player._process(0.0)
		_check(_player._network_throw_aim_indicator.direction == direction, "READY trajectory follows facing %s" % direction)
	_player.apply_network_throwable_presentation(GRENADE, true, false, 4, false)
	_check(_player._network_throw_aim_indicator.range_tiles == 4, "READY preview updates range without attack input")
	_world._try_host_set_throwable_aiming(2, true)
	_check(_world._get_host_throwable_state(2).aiming and _player.is_facing_locked() and is_instance_valid(_player._network_throw_aim_indicator), "attack press still enters AIM with visible trajectory")
	_world._try_host_set_throwable_aiming(2, false)
	_check(is_instance_valid(_player._network_throw_aim_indicator) and not _player.is_facing_locked(), "cancel AIM keeps READY preview and unlocks facing")
	_world._try_host_set_throwable_held(2, false)
	_check(_player._network_throw_aim_indicator == null and _state.throwable_count == 2, "putting throwable away clears preview without consuming inventory")
	_world.net.is_host = false
