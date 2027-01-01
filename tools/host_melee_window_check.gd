extends Node2D

## Real physics queries and delayed host melee; only world startup and hit audio are isolated.
const KNIFE = preload("res://object/weapon_knife.tres")
const PLAYER = preload("res://object/player.tscn")
const CHARACTER = preload("res://object/character_nobita.tres")
class TestWorld extends "res://script/network_world.gd":
	var queries: Array[int] = []
	var shot_confirmations: Array[Array] = []
	func _send_to_ready_clients(method: StringName, args: Array = []) -> void:
		if method == &"ranged_shot_presentation":
			shot_confirmations.append(args)
	func _ready() -> void:
		set_process(false)
		set_physics_process(false)
	func _exit_tree() -> void:
		pass
	func _perform_host_melee_attack(node: CharacterBody2D, wd: WeaponData, head: bool, second: bool = false) -> int:
		queries.append(Time.get_ticks_usec())
		return super._perform_host_melee_attack(node, wd, head, second)
	func _play_host_melee_hit_sfx(_node: CharacterBody2D, _wd: WeaponData, _second: bool) -> void:
		pass
class Enemy extends CharacterBody2D:
	var hits: int = 0
	var last_damage: float = 0.0
	func _ready() -> void:
		add_to_group("enemy")
	func take_damage(damage: float, _kb: float, _dir: Vector2, _head: bool,
			_stun: float, _hitstun: float, _source: int, _element: int) -> void:
		hits += 1
		last_damage = damage
var _world: TestWorld
var _player: CharacterBody2D
var _enemy: Enemy
var _state: PlayerState
var _weapon: WeaponData
var _checks: int = 0
var _fails: int = 0

func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
	print("HOST_MELEE_CHECK %s %s" % ["PASS" if ok else "FAIL", label])

func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	Players.clear_seats()
	_state = PlayerState.new()
	_state.character = CHARACTER
	_state.character_path = CHARACTER.resource_path
	_state.owner_peer_id = 2
	_state.current_hp = CHARACTER.get_effective_max_hp()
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
	_world = TestWorld.new()
	add_child(_world)
	_world.net = Net
	_weapon = KNIFE.duplicate() as WeaponData
	_weapon.melee_attack_char_sequence = [0, 1, 2]
	_weapon.melee_attack_frame_durations = [0.04, 0.12, 0.6]
	_weapon.melee_hit_at_sequence_indices = [1] as Array[int]
	_weapon.melee_attack2_enabled = true
	_weapon.melee_attack2_frame_durations = [0.04, 0.22, 0.6]
	_weapon.hit_sound = null
	_weapon.attack_sound = null
	_state.equipment["primary"] = _weapon
	_enemy = Enemy.new()
	_enemy.collision_layer = 8
	_enemy.collision_mask = 0
	var collision := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	rect.size = Vector2(8, 8)
	collision.shape = rect
	_enemy.add_child(collision)
	_enemy.position = Vector2(-4000, -4000)
	add_child(_enemy)
	_world._enemies[1] = {"node_id": _enemy.get_instance_id()}
	await get_tree().physics_frame
	await _empty_window(1, 0.12)
	await _empty_window(2, 0.22)
	await _arrival(1, 0.12, true)
	await _arrival(1, 0.23, false)
	await _arrival(2, 0.18, true)
	await _arrival(2, 0.34, false)
	for stage: int in [1, 2]:
		for direction: Vector2 in [Vector2.RIGHT, Vector2.UP, Vector2.LEFT, Vector2.DOWN]:
			await _moving_window(stage, direction)
	_enemy.hits = 0
	_enemy.position = _world._melee_center(_player, _weapon, false)
	_world._schedule_host_melee_hit(_player, _weapon, false, 1)
	_player.apply_oil_barrel_carry(true)
	await get_tree().create_timer(0.35).timeout
	_check(_enemy.hits == 0, "picking up a barrel cancels queued host melee damage")
	_player.apply_oil_barrel_carry(false)
	_check(_checks == 27, "all 27 original melee assertions reached")
	_player._adrenaline_until_msec = Time.get_ticks_msec() + 10000
	_enemy.position = _world._melee_center(_player, _weapon, true)
	await get_tree().physics_frame
	await get_tree().physics_frame
	_world._perform_host_melee_attack(_player, _weapon, false, true)
	_check(is_equal_approx(_enemy.last_damage, 2.0 * _weapon.get_effective_damage() * _weapon.get_melee_attack2_damage_mult()),
		"adrenaline doubles authority melee damage and preserves combo multiplier")
	_enemy.position = Vector2(-4000, -4000)
	await get_tree().physics_frame
	await _check_ranged_fire()
	_world.queue_free()
	_player.queue_free()
	_enemy.queue_free()
	await get_tree().process_frame
	Players.clear_seats()
	print("HOST_MELEE_RESULT checks=%d failures=%d" % [_checks, _fails])
	get_tree().quit(0 if _fails == 0 else 1)

func _check_ranged_fire() -> void:
	var gun := preload("res://object/weapon_shotgun.tres").duplicate() as WeaponData
	gun.attack_char_sequence = [0, 1, 2]
	gun.attack_frame_durations = [0.2, 0.15, 0.15]
	gun.fire_at_sequence_idx = 1
	gun.attack_sound = null
	_state.equipment["primary"] = gun
	_state.set_magazine_ammo(gun.item_id, 2)
	_world._players[2] = {"node": _player, "state": _state}
	Net.is_host = true
	_player.enter_weapon_mode(gun)
	var first_bullet: int = _world._next_bullet_id
	_world._try_host_attack(2)
	await get_tree().create_timer(0.08).timeout
	_check(_world._next_bullet_id == first_bullet and _state.get_magazine_ammo(gun.item_id) == 2,
		"ranged windup does not spawn or consume ammo")
	await get_tree().create_timer(0.15).timeout
	_check(_world._next_bullet_id == first_bullet + gun.bullet_list.size() and _state.get_magazine_ammo(gun.item_id) == 1,
		"fire frame spawns the volley and deducts exactly one round")
	_check(_world.shot_confirmations == [[2, gun.item_id, _player.facing]],
		"shotgun volley sends exactly one authority presentation confirmation")
	var bullet: Node2D = _world._bullets.get(first_bullet)
	_check(is_instance_valid(bullet) and is_equal_approx(bullet.damage, 2.0 * gun.bullet_list[0].get_effective_damage(gun.attack_power)),
		"adrenaline doubles the actual authority projectile damage")
	_world._last_attack_msec.clear()
	_player.enter_weapon_mode(gun)
	_world._try_host_attack(2)
	_player.apply_oil_barrel_carry(true)
	await get_tree().create_timer(0.25).timeout
	_check(_world._next_bullet_id == first_bullet + gun.bullet_list.size() and _state.get_magazine_ammo(gun.item_id) == 1,
		"interrupted windup neither fires nor consumes ammo")
	_player.apply_oil_barrel_carry(false)
	var lock_bullet := gun.bullet_list[0].duplicate() as BulletData
	lock_bullet.lock_on_enabled = true
	gun.bullet_list = [lock_bullet]
	_enemy.position = _player.global_position + _player.get_facing_vector() * 40.0
	_world._last_attack_msec.clear()
	_player.enter_weapon_mode(gun)
	var previous_token: int = _player._network_attack_token
	_world._try_host_attack(2)
	_check(_player._network_attack_token > previous_token, "lock-on begins while a target is available")
	_enemy.position = Vector2(-4000, -4000)
	await get_tree().create_timer(0.25).timeout
	_check(_state.get_magazine_ammo(gun.item_id) == 1 and _world._next_bullet_id == first_bullet + preload("res://object/weapon_shotgun.tres").bullet_list.size(),
		"losing all lock-on targets before the fire frame preserves ammo")
	_check(_world.shot_confirmations.size() == 1,
		"neither interrupted fire nor lost lock-on sends a presentation confirmation")
	for live_bullet: Node in _world._bullets.values():
		if is_instance_valid(live_bullet):
			live_bullet.queue_free()
	_world._bullets.clear()
	await get_tree().create_timer(0.6).timeout
	Net.is_host = false


func _empty_window(stage: int, duration: float) -> void:
	_world.queries.clear()
	await _world._schedule_host_melee_hit(_player, _weapon, false, stage)
	_check(_world.queries.size() >= 5, "stage %d retries across configured frame rather than fixed four frames" % stage)
	var span: float = (_world.queries[-1] - _world.queries[0]) / 1000000.0
	_check(span >= duration - 0.04 and span <= duration + 0.025, "stage %d query span %.3fs matches %.3fs hit frame" % [stage, span, duration])
	await get_tree().physics_frame

func _arrival(stage: int, delay: float, expected: bool) -> void:
	_enemy.position = Vector2(-4000, -4000)
	_enemy.hits = 0
	await get_tree().physics_frame
	await get_tree().physics_frame
	_world._schedule_host_melee_hit(_player, _weapon, false, stage)
	await get_tree().create_timer(delay).timeout
	_enemy.position = _world._melee_center(_player, _weapon, stage == 2)
	await get_tree().create_timer(0.4).timeout
	_check(_enemy.hits == (1 if expected else 0), "stage %d enemy arriving at %.2fs hits=%d expected=%s" % [stage, delay, _enemy.hits, expected])
	if expected:
		await get_tree().create_timer(0.1).timeout
		_check(_enemy.hits == 1, "stage %d cannot apply repeated lingering damage" % stage)

func _moving_window(stage: int, direction: Vector2) -> void:
	_player.global_position = Vector2(400, 400)
	_player.unlock_facing()
	_player.update_facing(Vector2.DOWN)
	_enemy.global_position = Vector2(-4000, -4000)
	_enemy.hits = 0
	var old_center: Vector2 = _world._melee_center(_player, _weapon, stage == 2)
	var stale := Enemy.new()
	stale.collision_layer = 8
	stale.collision_mask = 0
	var collision := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	rect.size = Vector2(8, 8)
	collision.shape = rect
	stale.add_child(collision)
	stale.position = Vector2(-5000, -5000)
	add_child(stale)
	_world._enemies[2] = {"node_id": stale.get_instance_id()}
	await get_tree().physics_frame
	await get_tree().physics_frame
	_world._schedule_host_melee_hit(_player, _weapon, false, stage)
	await get_tree().create_timer(0.07).timeout
	_player.global_position += Vector2(500, 400)
	_player.update_facing(direction)
	stale.global_position = old_center
	_enemy.global_position = _world._melee_center(_player, _weapon, stage == 2)
	await get_tree().create_timer(0.4).timeout
	_check(_enemy.hits == 1, "stage %d authoritative window follows moving player and facing %s" % [stage, direction])
	_check(stale.hits == 0, "stage %d no ghost hit at old location after movement %s" % [stage, direction])
	_world._enemies.erase(2)
	stale.queue_free()
	await get_tree().process_frame
