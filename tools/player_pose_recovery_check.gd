extends Node2D

## 行走/朝向恢复回归：真实 Player、Timer 和网络表现入口；不写存档/配置。
## 与实际双端 ENet 回归互补，不把本夹具称作手机真机或联机端到端测试。
const FIX = preload("res://tools/contact_fire_fixture.gd")
const WEAPONS: Array[String] = ["pistol", "rifle", "shotgun", "knife"]
const DIRS: Array[Vector2] = [Vector2.DOWN, Vector2.LEFT, Vector2.RIGHT, Vector2.UP]
var _player: CharacterBody2D
var _checks: int = 0
var _failures: int = 0
var _deadline: int = 0

func _ready() -> void:
	_deadline = Time.get_ticks_msec() + 150000
	call_deferred("_run")

func _process(_delta: float) -> void:
	if Time.get_ticks_msec() > _deadline:
		push_error("PLAYER_POSE_RECOVERY deadline")
		get_tree().quit(1)

func _check(ok: bool, label_: String) -> void:
	_checks += 1
	if not ok: _failures += 1
	print("PLAYER_POSE_RECOVERY %s %s" % ["PASS" if ok else "FAIL", label_])

func _wait(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout

func _reset(wd: WeaponData, raised: bool, locked: bool) -> void:
	_player._network_attack_token += 1
	_player.exit_shove_mode()
	_player.exit_weapon_mode()
	_player.player_in_weapon_state = false
	_player.unlock_facing()
	_player.update_appearance(false, false)
	_player.update_facing(Vector2.DOWN)
	if raised:
		_player.enter_weapon_mode(wd)
		_player.set_weapon_ready_frame()
	if locked: _player.lock_facing()

func _walk(label_: String, locked: bool = false) -> void:
	for direction: int in DIRS.size():
		_player.update_facing(DIRS[direction])
		_player.update_appearance(true, false)
		var rects: Array[Rect2] = []
		for i: int in 7:
			await _wait(0.07)
			if not rects.has(_player.sprite.region_rect): rects.append(_player.sprite.region_rect)
		var want: int = 0 if locked else direction
		_check(_player.facing == want and rects.size() > 1 and not _player.animation_timer.is_stopped(),
			"%s dir=%s face=%s frames=%s" % [label_, direction, _player.facing, rects.size()])
	_player.update_appearance(false, false)

func _run() -> void:
	await get_tree().process_frame
	Global._run_active = false
	Global._run_recorded = true
	Director.set_process(false)
	Director.set_physics_process(false)
	ChapterStats.set_process(false)
	TimedChallenge.set_process(false)
	Players.clear_seats()
	_player = FIX.player(self, 1)
	var state: PlayerState = Players.get_state_for_entity(_player)
	for fps: int in [15, 60]:
		Engine.max_fps = fps
		for weapon_name: String in WEAPONS:
			var wd: WeaponData = load("res://object/weapon_%s.tres" % weapon_name)
			# 只装配测试槽位，不触发真实收藏落盘。
			state.equipment["primary"] = wd
			state.active_weapon_slot = "primary"
			for locked: bool in [false, true]:
				var tag_: String = "%dfps/%s/locked=%s" % [fps, weapon_name, locked]
				_reset(wd, true, locked)
				_player.play_network_shove_presentation(wd)
				_check(_player.is_facing_locked(), tag_ + "/shove-locks-impact-direction")
				await _wait(wd.get_shove_total_duration() + 0.45)
				_check(_player.is_facing_locked() == locked and not _player.is_shove_mode_active()
					and _player.is_weapon_mode_active() and not _player.player_in_weapon_state, tag_ + "/shove-complete")
				# 切实观察 Timer 自动换帧，而不是直接调用 timeout 伪造动画。
				if weapon_name == "pistol": await _walk(tag_ + "/raised", locked)
				_player.play_network_weapon_transition(wd, false)
				await _wait(0.8)
				_check(not _player.is_facing_locked() and not _player.is_weapon_mode_active()
					and not _player.is_shove_mode_active(), tag_ + "/lower-unlocks")
				if weapon_name == "pistol": await _walk(tag_ + "/lowered")
			# 推击被其他表现抢占时，旧协程因 token 失效早退，清理必须由新姿态负责。
			for next_action: String in ["lower", "attack", "reload", "raise", "barrel"]:
				_reset(wd, true, false)
				_player.play_network_shove_presentation(wd)
				await _wait(0.02)
				match next_action:
					"lower": _player.play_network_weapon_transition(wd, false)
					"raise": _player.play_network_weapon_transition(wd, true)
					"attack": _player.play_network_attack_presentation(wd)
					"reload": _player.play_network_reload_presentation(wd, 1)
					"barrel": _player.apply_oil_barrel_carry(true)
				_check(not _player.is_shove_mode_active() and _player._shove_texture == null
					and not _player.is_facing_locked(), "%dfps/%s/interrupt=%s" % [fps, weapon_name, next_action])
				# 等旧协程醒来，不能再次写回已废弃的推击姿态。
				await _wait(0.25)
				_check(not _player.is_shove_mode_active(), "%dfps/%s/stale-callback=%s" % [fps, weapon_name, next_action])
				if next_action == "reload":
					var deadline_: int = Time.get_ticks_msec() + 5000
					while _player.player_in_weapon_state and Time.get_ticks_msec() < deadline_:
						await _wait(0.05)
					_check(not _player.is_facing_locked() and not _player.player_in_weapon_state,
						"%dfps/%s/reload-finish-unlocks" % [fps, weapon_name])
				_player.apply_oil_barrel_carry(false)
			if weapon_name == "pistol":
				_reset(wd, true, true)
				_player.play_network_shove_presentation(wd)
				await _wait(0.02)
				_player.play_network_reload_presentation(wd, 1)
				await _wait(1.5)
				_check(_player.is_facing_locked() and not _player.is_shove_mode_active()
					and not _player.player_in_weapon_state, "%dfps/manual-lock-survives-reload-interrupt" % fps)
			_reset(wd, false, false)
			_player.play_network_shove_presentation(wd)
			await _wait(wd.get_shove_total_duration() + 0.45)
			_check(not _player.is_weapon_mode_active() and not _player.is_facing_locked()
				and not _player.is_shove_mode_active(), "%dfps/%s/unraised-shove" % [fps, weapon_name])
	# 低帧率/连续输入：后一次推击不能把前一次临时举枪固化为真实举枪。
	var chain_weapon: WeaponData = load("res://object/weapon_pistol.tres")
	_reset(chain_weapon, false, false)
	_player.play_network_shove_presentation(chain_weapon)
	await _wait(0.02)
	_player.play_network_shove_presentation(chain_weapon)
	await _wait(chain_weapon.get_shove_total_duration() + 0.45)
	_check(not _player.is_weapon_mode_active() and not _player.is_facing_locked()
		and not _player.is_shove_mode_active(), "chained-unraised-shove-restores-pose")
	# 全部六名内置角色：空手与四类武器均必须有有效贴图并自动换帧。
	for character_name: String in ["nobita", "shizuka", "suneo", "bigg", "doraemon", "anyu"]:
		var cd: CharacterData = load("res://object/character_%s.tres" % character_name)
		state.character = cd
		_player.current_character = cd
		_player.refresh_after_switch()
		for weapon_name: String in ["none", "pistol", "rifle", "shotgun", "knife"]:
			var wd: WeaponData = load("res://object/weapon_%s.tres" % weapon_name) if weapon_name != "none" else null
			_reset(wd, wd != null, false)
			_player.update_appearance(true, false)
			var frames_: Array[Rect2] = []
			for sample_: int in 7:
				await _wait(0.07)
				if not frames_.has(_player.sprite.region_rect): frames_.append(_player.sprite.region_rect)
			_check(_player.sprite.texture != null and frames_.size() > 1,
				"character=%s weapon=%s frames=%s" % [character_name, weapon_name, frames_.size()])
	_reset(load("res://object/weapon_pistol.tres"), true, false)
	_player.play_network_shove_presentation(_player.get_weapon_data())
	await _wait(0.02)
	_player.apply_network_health_state(0.0, true, false)
	_player.apply_network_health_state(_player.max_hp, false, false)
	await _wait(0.8)
	_check(not _player._is_dying and not _player.animation_timer.is_stopped()
		and not _player.is_shove_mode_active(), "death-revive-clears-pose")
	_player.exit_weapon_mode()
	_player.unlock_facing()
	await _walk("death-revive-walk")
	Engine.max_fps = 0
	_player.queue_free()
	await get_tree().process_frame
	Players.clear_seats()
	print("PLAYER_POSE_RECOVERY COMPLETE checks=%s failures=%s" % [_checks, _failures])
	get_tree().quit(0 if _failures == 0 else 1)
