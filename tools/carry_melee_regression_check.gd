extends Node2D

## 真实Player/碰撞/生产快照回归；仅网络发送与ED入口替换，不写存档或成就。
const PLAYER := preload("res://object/player.tscn")
const CHARACTER := preload("res://object/character_nobita.tres")
const KNIFE := preload("res://object/weapon_knife.tres")
const MELEE := preload("res://script/player/PlayerMeleeAttackState.gd")
const OIL := preload("res://script/oil_barrel.gd")

class NetStub extends RefCounted:
	var is_host: bool = false
	var my_peer_id: int = 2
	func is_online_session() -> bool:
		return true
	func get_peer_ids() -> Array:
		return [1, 2]
	func get_player_name(peer_id: int) -> String:
		return "Probe%d" % peer_id

class WorldProbe extends "res://script/network_world.gd":
	func _ready() -> void:
		set_process(false)
		set_physics_process(false)
	func _exit_tree() -> void:
		pass
	func _send_to_ready_clients(_method: StringName, _args: Array = []) -> void:
		pass
	func _broadcast_reliable_world_snapshot() -> void:
		pass

class EnemyProbe extends CharacterBody2D:
	var hits: int = 0
	var ticks: int = 0
	func _ready() -> void:
		add_to_group("enemy")
	func _process(_delta: float) -> void:
		ticks += 1
	func take_damage(_damage: float, _kb: float = 0.0, _direction: Vector2 = Vector2.ZERO,
			_head: bool = false, _stun: float = 0.0, _hitstun: float = 0.0,
			_source: int = 0, _element: int = 0) -> void:
		hits += 1

class TriggerProbe extends "res://script/director/finale_trigger.gd":
	var online: bool = false
	func _is_online_session() -> bool:
		return online
	func _network_world() -> Node:
		return null
	func _start_local_ending(_authorized: bool = false) -> void:
		pass

var _checks: int = 0
var _failed: int = 0
var _player: CharacterBody2D
var _state: PlayerState
var _world: WorldProbe

func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failed += 1
	print("CARRY_MELEE_CHECK %s %s" % ["PASS" if ok else "FAIL", label])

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
	await _carry()
	await _melee()
	await _freeze()
	_world.queue_free()
	_player.queue_free()
	await get_tree().process_frame
	Players.clear_seats()
	await get_tree().create_timer(1.0).timeout
	_check(_checks == 31, "全部31条行为断言执行到末尾")
	print("CARRY_MELEE_RESULT checks=%d failures=%d" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)

func _carry() -> void:
	var tex := GradientTexture2D.new()
	tex.width = 384
	tex.height = 256
	OIL.shared_appearance = {"texture": tex, "char_index": 0, "sprite_offset": Vector2.ZERO, "sprite_scale": 1.0}
	_player.enter_weapon_mode(KNIFE)
	_player.play_network_weapon_transition(KNIFE, true)
	_player.apply_oil_barrel_carry(true)
	_check(_state.carried_oil_barrel and not _player.is_weapon_mode_active(), "持桶收起正在举起的武器")
	await get_tree().create_timer(0.2).timeout
	_check(not _player.is_weapon_mode_active() and not _player.player_in_weapon_state, "旧举枪协程不恢复武器姿势")
	for i: int in 120:
		var compact: Array = _world._build_compact_player_snapshot()[0]
		_world._ensure_client_player(2, _world._normalize_player_snapshot(compact), false)
	_check(_state.carried_oil_barrel, "120个未携带低频字段的移动包不清空搬运状态")
	_player._update_carried_barrel_sprite()
	var sprite: Sprite2D = _player.get_node_or_null("CarriedOilBarrel")
	_check(sprite != null and sprite.visible and sprite.texture == tex, "客户端真实持桶精灵可见")
	_player.play_network_attack_presentation(KNIFE)
	_player.play_network_weapon_transition(KNIFE, true)
	_check(not _player.is_weapon_mode_active(), "迟到攻击/举枪表现不能覆盖持桶")
	var packet: Dictionary = _world._public_state(2)
	packet["weapon_raised"] = true
	_world._ensure_client_player(2, packet, false)
	_check(not _player.is_weapon_mode_active(), "陈旧武器外观与持桶冲突时优先持桶")
	_world.net.is_host = true
	_world._try_host_toggle_weapon(2)
	_world._try_host_attack(2)
	_check(not _player.is_weapon_mode_active() and _world._is_host_combat_busy(2), "Host权威拒绝持桶举枪与攻击")
	_check(_world._perform_host_melee_attack(_player, KNIFE, false) == 0, "已排队近战不在持桶后结算")
	_check(_world._capture_oil_barrel_input(), "联机搬运输入接管并屏蔽普通战斗输入")
	_world.net.is_host = false
	packet["carried_oil_barrel"] = false
	packet["weapon_raised"] = false
	_world._ensure_client_player(2, packet, false)
	_check(not _state.carried_oil_barrel and not sprite.visible, "明确false可靠包解除搬运并隐藏精灵")
	_check(not _world._capture_oil_barrel_input(), "放下后恢复普通联机输入")
	_player.apply_oil_barrel_carry(true)
	_world._ensure_client_player(2, {"carried_oil_barrel": false, "hp": _state.current_hp}, false, false)
	_check(not _state.carried_oil_barrel, "低频显式状态在不应用动态位置时仍收敛")

func _melee() -> void:
	var wd := KNIFE.duplicate() as WeaponData
	wd.melee_attack_char_sequence = [0, 1, 2]
	wd.melee_attack_frame_durations = [0.05, 0.08, 1.0]
	wd.melee_hit_at_sequence_indices = [1] as Array[int]
	wd.melee_attack2_enabled = true
	wd.melee_attack2_frame_durations = [0.04, 0.12, 1.0]
	wd.attack_sound = null
	wd.critical_rate = 0
	_state.equipment["primary"] = wd
	_state.active_weapon_slot = "primary"
	var attack := MELEE.new()
	attack.character = _player
	_player.add_child(attack)
	Global.debug_visuals = true
	attack.enter()
	attack.process_update(0.051)
	_check(is_instance_valid(attack._hitbox), "第一击第二帧生成真实Area2D")
	attack.process_update(0.079)
	_check(is_instance_valid(attack._hitbox), "命中帧到期前判定仍存在")
	var old_center: Vector2 = attack._hitbox.global_position
	attack.process_update(0.002)
	_check(attack._hitbox == null and attack._debug_region == null, "第二帧到期即清理碰撞和调试框而非等待长后摇")
	var enemy := EnemyProbe.new()
	enemy.collision_layer = 8
	enemy.collision_mask = 0
	var shape := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	rect.size = Vector2(8, 8)
	shape.shape = rect
	enemy.add_child(shape)
	enemy.position = old_center
	add_child(enemy)
	await get_tree().physics_frame
	await get_tree().physics_frame
	attack.physics_update(1.0 / 60.0)
	_check(enemy.hits == 0, "后摇期间进入旧攻击位置的敌人不受伤")
	attack._start_second_attack()
	_check(is_instance_valid(attack._debug_region), "第二击可重新创建自己的预览框")
	attack.process_update(0.041)
	_check(is_instance_valid(attack._hitbox), "第二击按独立序列创建判定")
	await get_tree().physics_frame
	await get_tree().physics_frame
	attack._check_melee_hits()
	_check(enemy.hits == 1, "实际物理重叠在有效帧内受伤一次")
	attack.process_update(0.119)
	_check(is_instance_valid(attack._hitbox), "第二击使用自己的120ms命中帧")
	attack.process_update(0.002)
	_check(attack._hitbox == null and attack._debug_region == null, "第二击窗口结束同样清理")
	attack.physics_update(1.0 / 60.0)
	_check(enemy.hits == 1, "同一击不会延迟重复伤害")
	attack.exit()
	attack.queue_free()
	enemy.queue_free()
	Global.debug_visuals = false
	await get_tree().process_frame

func _freeze() -> void:
	var baseline: int = Global._enemy_freeze_count
	for online: bool in [false, true]:
		var enemy := EnemyProbe.new()
		add_child(enemy)
		var trigger := TriggerProbe.new()
		trigger.online = online
		add_child(trigger)
		trigger.begin_synced_presentation(1)
		var count: int = enemy.ticks
		await get_tree().create_timer(0.1).timeout
		_check(enemy.ticks == count and enemy.process_mode == Node.PROCESS_MODE_DISABLED,
			"撤离演出敌人冻结 online=%s" % online)
		_check(not get_tree().paused, "仅冻结敌人不暂停UI/演出 online=%s" % online)
		var late := EnemyProbe.new()
		add_child(late)
		await get_tree().process_frame
		await get_tree().process_frame
		_check(late.process_mode == Node.PROCESS_MODE_DISABLED, "演出中新增敌人也冻结 online=%s" % online)
		if online:
			trigger.cancel_synced_presentation(1)
			_check(Global._enemy_freeze_count == baseline, "联机取消撤离释放本端冻结引用")
		trigger.queue_free()
		await get_tree().process_frame
		await get_tree().process_frame
		_check(Global._enemy_freeze_count == baseline and enemy.process_mode != Node.PROCESS_MODE_DISABLED,
			"离开/取消后恢复敌人并无冻结泄漏 online=%s" % online)
		enemy.queue_free()
		late.queue_free()
		await get_tree().process_frame
