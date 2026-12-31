extends State

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")
const SCREEN_SHAKE := preload("res://script/screen_shake.gd")

## ── 架构定位 ──
## 系统：玩家状态机 ｜ 层：玩法（State）
## 联机：仅单机/Host 生成权威子弹
## 职责：远程攻击状态：按序列播攻击动画，在配置帧触发一次发射，并按开火模式决定是否连发。
## 依赖：WeaponData、BulletData、PlayerState、子弹场景

## 攻击帧只触发一次发射；单机本地或 Host 才能生成权威子弹，Client 仅播放攻击表现。
##
## 【2026-10-08 武器状态统一】原 `PlayerPistolAttackState`，现为**所有远程武器共用**的攻击状态
## （旧版 ShotgunAttack/RifleAttack/SmgAttack/SniperAttack 是无人发射的**死节点**，
## 因举起状态硬编码 emit "PistolAttack" —— 本次一并删除）。
## 攻击动画: attack_char_sequence（默认 [3,4,3,2]）
## 在 fire_at_sequence_idx 处发射子弹
## 动画结束后切回**远程举起状态**（READY 阶段，跳过举起动画），由 WeaponData.get_state_node_name() 路由

var _wd: WeaponData = null
var _seq_idx: int = 0
var _timer: float = 0.0
var _fired: bool = false
var _post_attack_active: bool = false  ## 是否正在播放攻击后动画
var _wait_frames: int = 0              ## 攻击完成后等待帧计数器（fire rate 控制）
## 本次开火动作**开始时**弹夹里的弹数。
## ★为什么需要它（2026-11-10 用户实测「换完弹被攻击，子弹没出但弹夹少了」）：
##   「削り」（酸 / Heat 攻击命中）会在攻击动画**播放中途**直接扣弹夹（`_apply_attrition`，
##   每次 -2）。对 1 发弹夹的榴弹炮 / 火箭筒来说，这一下必然把弹夹清零，于是开火帧
##   `current <= 0` → 静默 return：子弹没出来，弹夹却少了 —— 玩家看到的就是「攻击被吞」。
##   有了这个快照，「动作开始时还有弹」就视为**已上膛**，开火帧照常发射（不再扣弹）。
var _ammo_at_attack_start: int = 0

## 锁定打击（便携式地对空导弹）运行时节点，见 script/lock_on_strike.gd
const LOCK_ON_STRIKE := preload("res://script/lock_on_strike.gd")


func enter() -> void:
	_wd = _get_weapon()
	if not _wd:
		transition_requested.emit("Idle")
		return

	# 远程武器：弹夹为空 → 先尝试**自动换弹**；真的打光了才播空弹音效，不进入攻击动画
	if _wd.is_ranged and _wd.magazine_capacity > 0:
		var current: int = get_player_state().get_magazine_ammo(_wd.item_id)
		if current <= 0:
			if _try_auto_reload():
				return
			print("[手枪] 弹夹为空！咔嚓——")
			if _wd.empty_fire_sound:
				_play_attack_sound(_wd.empty_fire_sound)
			transition_requested.emit(_wd.get_state_node_name())
			return

	## ★锁定打击（便携式地对空导弹，2026-11-02 用户口径）：范围内一个可锁目标都没有
	## → 不消耗弹药、不进攻击动画，只播空弹音效（等同"没锁定就不发射"）。
	if _uses_lock_on() and not _has_lock_on_target():
		print("[锁定] 范围内无可锁定目标，开空火")
		if _wd.empty_fire_sound:
			_play_attack_sound(_wd.empty_fire_sound)
		transition_requested.emit(_wd.get_state_node_name())
		return

	_seq_idx = 0
	_timer = _wd.get_attack_frame_duration(_seq_idx)
	_fired = false
	_post_attack_active = false
	_wait_frames = 0
	## 记下「动作开始时」的弹数：削り 会在动画中途清空弹夹，见字段注释。
	_ammo_at_attack_start = get_player_state().get_magazine_ammo(_wd.item_id)

	# 确保武器模式开启（上一个武器状态 exit 时可能关闭了）
	character.enter_weapon_mode(_wd)
	character.player_in_weapon_state = true
	# 攻击外观：配了「武器攻击行走图」就切过去，没配则仍是举起图（2026-10-26）
	character.set_weapon_attack_pose(true)

	# 设置攻击动画第一帧
	_set_attack_frame(_seq_idx)
	_try_fire_at_current_frame()

func exit() -> void:
	character.player_in_weapon_state = false
	# 先退出攻击外观，再恢复武器就绪外观（否则就绪帧会被画在攻击图上）
	character.set_weapon_attack_pose(false)
	# 恢复武器就绪外观（char_idx_2）
	if _wd:
		character.set_weapon_ready_frame()
	# 关闭武器模式（下一个状态 enter 会重新开启）
	character.exit_weapon_mode()
	# 标记跳过举起动画，下次进入 Pistol 时直接 READY
	character.set_meta("weapon_skip_raise", true)


func process_update(delta: float) -> void:
	if not _wd:
		transition_requested.emit("Idle")
		return

	# --- 等待帧阶段（攻击完成后的 fire rate 冷却） ---
	if _wait_frames > 0:
		_wait_frames -= 1
		if _wait_frames <= 0:
			if _try_continue_attack():
				return
			transition_requested.emit(_wd.get_state_node_name())
		return

	_timer -= delta
	if _timer <= 0.0:
		if _post_attack_active:
			# 攻击后动画帧切换
			_seq_idx += 1
			var post_seq: Array[int] = _wd.get_post_attack_char_sequence()
			if _seq_idx >= post_seq.size():
				_on_attack_complete()
				return
			_timer = _wd.get_post_attack_frame_duration(_seq_idx)
			_set_post_attack_frame(_seq_idx)
			return

		_seq_idx += 1
		if _seq_idx >= _wd.attack_char_sequence.size():
			# 攻击动画结束 → 检查是否有攻击后动画（コマンドー 被动：机枪/散弹/马格南无硬直）
			var post_seq: Array[int] = _wd.get_post_attack_char_sequence()
			if post_seq.size() > 0 and not character.skip_post_attack(_wd.weapon_state_name):
				_post_attack_active = true
				_seq_idx = 0
				_timer = _wd.get_post_attack_frame_duration(0)
				_set_post_attack_frame(0)
				if _wd.post_attack_sound:
					_play_attack_sound(_wd.post_attack_sound)
			else:
				_on_attack_complete()
			return

		_timer = _wd.get_attack_frame_duration(_seq_idx)
		_set_attack_frame(_seq_idx)

		_try_fire_at_current_frame()


func _try_fire_at_current_frame() -> void:
	if not _fired and _seq_idx < _wd.attack_char_sequence.size() and _seq_idx == _wd.fire_at_sequence_idx:
		_fired = true
		_fire_bullet()


func physics_update(delta: float) -> void:
	var move_dir: Vector2 = Global.move_input()
	character.velocity = move_dir * character.run_speed
	character.move_with_corner_assist()
	# 攻击中允许转向
	if move_dir != Vector2.ZERO:
		character.update_facing(move_dir)


func _set_attack_frame(seq_idx: int) -> void:
	var char_idx: int = _wd.attack_char_sequence[seq_idx]
	character.set_attack_char_index(char_idx)


func _set_post_attack_frame(seq_idx: int) -> void:
	var char_idx: int = _wd.get_post_attack_char_sequence()[seq_idx]
	character.set_attack_char_index(char_idx)


func _fire_bullet() -> void:
	# 消耗弹夹内子弹；备弹可无限，但弹夹仍然会空
	## ★弹夹容量 0 = **无弹夹武器**（空气炮等，2026-11-17）：不查弹、不扣弹。
	## 旧实现无条件按「弹夹为 0 → 空响」处理，容量 0 的远程武器永远打不出子弹。
	var uses_magazine: bool = _wd.magazine_capacity > 0
	var current: int = get_player_state().get_magazine_ammo(_wd.item_id)
	## ★开火帧弹夹为空、但**动作开始时还有弹** → 这一发已上膛，照常发射（见 `_ammo_at_attack_start`）。
	var chambered: bool = _ammo_at_attack_start > 0
	if uses_magazine and current <= 0 and not chambered:
		print("[手枪] 弹夹为空！咔嚓——")
		return
	var bullet_count: int = _wd.bullet_list.size()
	print("[手枪] 发射！弹夹剩余: %d / %d | 子弹数: %d" % [current, _wd.magazine_capacity, bullet_count])

	# 加载子弹场景（只加载一次）
	var bullet_scene: PackedScene = load("res://object/bullet.tscn") as PackedScene
	if not bullet_scene:
		print("[手枪] 错误：无法加载子弹场景")
		return

	var base_dir: Vector2 = character.get_facing_vector()
	var base_pos: Vector2 = character.global_position
	var fired_any: bool = false
	## 双持交替开火（咲夜双持冲锋枪等）：第 1 发用第一把枪偏移，第 2 发用 alt 偏移，
	## 之后 1→0→1 循环；每发只读一次相位，发射成功后才翻转（空枪/全跳过不翻）。
	var cur_cd: CharacterData = character.current_character
	var alt_phase: int = 0
	if _wd.has_alternate_shot(cur_cd):
		alt_phase = get_player_state().alternate_shot_phase

	# 遍历 bullet_list，每颗子弹独立配置
	for bd: BulletData in _wd.bullet_list:
		## 每次开火各 roll 一次随机扰动（角度 / 横向 / 速度 / 射程，2026-11-25）。
		## 全为 0 的参数不消耗随机数 → 旧武器的弹道与之前逐帧一致。
		var variation: Dictionary = bd.roll_shot_variation()
		# 方向：BulletData 控制角度/方向覆盖（随机角度叠加在 angle_offset 上）
		var dir_vec: Vector2 = bd.get_fire_direction(base_dir, float(variation["angle_deg"]))
		var damage: float = bd.get_effective_damage(_wd.attack_power)
		# 覚醒「集中射撃」：射撃威力 ×1.5，子弹附带即死・怯み（bullet 侧对 Boss 自动降级为 ×1.5+怯み）
		# 咲夜「ウィルス活性化」只强化格斗，射击不享受倍率/即死附魔。
		var awaken: bool = character.is_awaken_active()
		var virus_awaken: bool = character.current_character != null \
			and String(character.current_character.awaken_type) == "virus"
		if awaken and not virus_awaken:
			damage *= character.AWAKEN_DAMAGE_MULT
		var bullet_awaken: bool = awaken and not virus_awaken
		# アドレナリン（原作 強化アイテム）：15 秒内出伤 ×2
		damage *= character.get_attack_damage_mult()

		## ★锁定打击（便携式地对空导弹，2026-11-02）：本颗子弹不飞行 —— 开火帧锁定目标，
		## 在锁定点显示准星，延时后定点爆炸。目标在**开火帧**算好后交给节点，避免二次选取不一致。
		if bd.lock_on_enabled:
			var targets: Array[Node2D] = LOCK_ON_STRIKE.collect_targets(
				character.get_tree(), base_pos, base_dir,
				bd.get_lock_on_radius(_wd), bd.lock_on_max_targets, bd.lock_on_cone_degrees)
			if targets.is_empty():
				# 预检之后目标全没了：这一颗不发射，也不扣弹（见下方 fired_any）
				print("[锁定] 开火帧无可锁定目标，跳过")
				continue
			var strike: Node2D = LOCK_ON_STRIKE.new()
			strike.setup(bd, _wd, character, damage, bullet_awaken or bd.instant_kill, targets)
			MAP_SCENE_QUERY.get_map_root(character.get_tree()).add_child(strike)
			fired_any = true
			continue

		var bullet: Node2D = bullet_scene.instantiate()

		if bullet.has_method("setup"):
			# 参数由 BulletData.build_setup_params 统一给出（与联机 Host 同一入口，
			# 避免任一侧新增字段时漏传 —— 2026-09-24「联机弓弩不爆炸」的教训）。
			var params: Dictionary = bd.build_setup_params(_wd, damage, bullet_awaken or bd.instant_kill)
			params["direction"] = dir_vec
			params["shooter"] = character
			params["speed"] = float(params["speed"]) * float(variation["speed_scale"])
			params["max_range"] = float(params["max_range"]) * float(variation["range_scale"])
			bullet.setup(params)

		# 子弹初始位置 = 角色位置 + 前方偏移 + 枪口偏移
		# 枪口偏移（2026-09-16）：角色专属（WeaponData.bullet_spawn_offsets）**配置了条目即生效**
		# （显式 (0,0) = 角色中心线，合法配置）；未配置该角色时沿用 BulletData 的逐方向 offset_*。
		# 单机与 Host（network_world._spawn_host_bullet）必须同规则。
		var extra: Vector2 = bd.get_extra_offset(character.facing)
		if _wd.has_shot_bullet_spawn_offset(cur_cd, alt_phase):
			extra = _wd.get_shot_bullet_spawn_offset(cur_cd, character.facing, alt_phase)
		bullet.position = base_pos + dir_vec * bd.spawn_offset + extra \
			+ dir_vec.orthogonal() * float(variation["lateral"])

		# 添加到场景树
		MAP_SCENE_QUERY.get_map_root(character.get_tree()).add_child(bullet)
		fired_any = true

	## 一颗都没发出去（锁定打击没锁到目标）→ 不扣弹、不播开枪音效/特效。
	if not fired_any:
		return
	## 双持交替：本次发射成功 → 下一发换另一把枪的偏移。
	if _wd.has_alternate_shot(cur_cd):
		get_player_state().advance_alternate_shot_phase()
	SCREEN_SHAKE.weapon_fired(character, _wd)

	## ★扣弹放在**子弹全部生成之后**（2026-10-25 修复「被打断时子弹没出但弹药减少」）：
	## 原来是先扣弹再生成子弹；一旦生成过程中途异常中止（受击硬直/参数为空等），
	## 弹药已经扣掉、子弹却没有 —— 玩家看到的就是"空扣一发"。
	## 现在先造子弹，全部落地后才扣弹；中途异常中止就不会损失弹药。
	## ★无弹夹武器（容量 0，如空气炮）不写弹药表 —— 避免在 PlayerState 里
	##   留下无意义的 0 记录，也让 HUD/存档的弹药字段保持干净。
	if uses_magazine:
		get_player_state().set_magazine_ammo(_wd.item_id, maxi(0, current - 1))
	# 播放开枪音效（只播一次，不是每颗子弹都播）
	# 播放开枪特效
	var effect_scene: PackedScene = _wd.get_attack_effect_anim(character.facing)
	if effect_scene:
		## 特效偏移（2026-09-23 迁移）：按键改为武器数据（键=角色 id），与子弹偏移同构。
		## 双持交替：第二发走 alt 特效偏移（两把枪枪口火光位置不同）。
		var effect_offset: Vector2 = _wd.get_shot_attack_effect_offset(
			character.current_character, character.facing, _wd.attack_effect_offset_override, alt_phase)
		var follow: Node2D = character if _wd.attack_effect_follow else null
		VXAnimSprite.play_scene(effect_scene, character.global_position, MAP_SCENE_QUERY.get_map_root(character.get_tree()), 10.0, follow, effect_offset)

	if _wd.attack_sound:
		_play_attack_sound(_wd.attack_sound, _wd.attack_sound_volume_db)

	# 枪声惊动范围内敌人
	if _wd.gunshot_range > 0.0:
		_alert_nearby_enemies()


func _on_attack_complete() -> void:
	## 攻击动画（含攻击后动画）全部播完。
	## 根据 fire_mode 和 post_press_wait_frames 决定等待/连发/切回就绪。
	if _wd.post_press_wait_frames > 0:
		_wait_frames = _wd.post_press_wait_frames
	elif _try_continue_attack():
		return
	else:
		transition_requested.emit(_wd.get_state_node_name())


func _try_continue_attack() -> bool:
	## ★2026-10-30：点按武器也吃 180ms 开火缓冲 —— 猛点时落在后摇里的那一下，
	## 会在本轮结束时补发一次（与 HOLD 的"按住继续"并列）。
	var buffered_tap: bool = _wd.fire_mode == WeaponData.FireMode.TAP \
		and character.consume_buffered_fire()
	if buffered_tap or (_wd.fire_mode == WeaponData.FireMode.HOLD and Input.is_action_pressed("确定键")):
		## 弹夹空：有备弹 → 自动装填（返回 true，调用方不要切回 Ranged）；
		## 真打光 → 空弹音效并返回 false，让调用方正常收尾。
		if _magazine_empty():
			if _try_auto_reload():
				return true
			if _wd.empty_fire_sound:
				_play_attack_sound(_wd.empty_fire_sound)
			return false
		_restart_attack()
		return true
	return false


func _magazine_empty() -> bool:
	if not _wd.is_ranged or _wd.magazine_capacity <= 0:
		return false
	return get_player_state().get_magazine_ammo(_wd.item_id) <= 0


func _restart_attack() -> void:
	_wd = _get_weapon()
	_seq_idx = 0
	_timer = _wd.get_attack_frame_duration(_seq_idx)
	_fired = false
	_post_attack_active = false
	## 连发 / 缓冲补发的每一轮都要重新记快照，否则削り 之后会一直"免费续一发"。
	_ammo_at_attack_start = get_player_state().get_magazine_ammo(_wd.item_id)
	_set_attack_frame(_seq_idx)
	_try_fire_at_current_frame()


## ★自动换弹（2026-09-30 用户需求）：弹夹空 + 还有备弹（无限备弹武器恒成立）
## → 自动请求进入装填状态，免去每次手动按装填键。
##
## 与联机 Host 侧 `NetworkWorld._try_host_attack` 里那段 `HOST_AUTO_RELOAD` 是**同一规则**，
## 两端手感必须一致（联机时本状态机被 _disable_network_state_machine 停用，输入走 NetworkWorld）。
## 返回 true 表示已发出装填请求，调用方必须立即 return（不要再 emit 切回 Pistol）。
func _try_auto_reload() -> bool:
	if _wd == null or not _wd.is_ranged or _wd.magazine_capacity <= 0:
		return false
	if get_player_state().get_magazine_ammo(_wd.item_id) > 0:
		return false
	# 备弹无限 → 恒可装填；否则必须有真实备用弹药（与 PlayerReloadState.enter 同一判据）
	if not _wd.has_infinite_ammo() and get_player_state().count_ammo_item(_wd.ammo_item_id) <= 0:
		return false
	print("[自动换弹] 弹夹为空且有备弹 → 自动装填 %s" % _wd.item_name)
	transition_requested.emit("Reload")
	return true


func _play_attack_sound(stream: AudioStream, volume_db: float = 0.0) -> void:
	Global.play_sfx_managed(stream, MAP_SCENE_QUERY.get_map_root(character.get_tree()),
		false, 1.0, Vector2.INF, volume_db)


func _get_weapon() -> WeaponData:
	return get_player_state().get_active_weapon()


## ── 锁定打击（便携式地对空导弹）──
## 本武器是否**全部**子弹都是锁定打击。只有这种武器才在"无目标"时整枪拦下：
## 混合配置（锁定弹 + 普通弹）不拦 —— 普通弹照常发射，锁定弹自己跳过。
func _uses_lock_on() -> bool:
	if _wd.bullet_list.is_empty():
		return false
	for bd: BulletData in _wd.bullet_list:
		if not bd.lock_on_enabled:
			return false
	return true


## 是否至少有一个可锁定目标（只做存在性判断；真正的锁定在开火帧用 collect_targets 重算）。
## 口径与发射帧一致：同一半径、按 BulletData 的锁定上限取 1 个即可判定"有没有"。
func _has_lock_on_target() -> bool:
	for bd: BulletData in _wd.bullet_list:
		if not bd.lock_on_enabled:
			continue
		var targets: Array[Node2D] = LOCK_ON_STRIKE.collect_targets(
			character.get_tree(), character.global_position, character.get_facing_vector(),
			bd.get_lock_on_radius(_wd), 1, bd.lock_on_cone_degrees)
		if not targets.is_empty():
			return true
	return false


## 通知枪声范围内的敌人（仅影响 Idle 状态的敌人）
func _alert_nearby_enemies() -> void:
	var tree := character.get_tree()
	if not tree:
		return
	var enemies: Array[Node] = tree.get_nodes_in_group("enemy")
	var shoot_pos: Vector2 = character.global_position
	var rng: float = _wd.gunshot_range
	var count: int = 0
	for enemy in enemies:
		if not is_instance_valid(enemy):
			continue
		if enemy.global_position.distance_to(shoot_pos) > rng:
			continue
		if enemy.has_method("alert_by_gunshot"):
			enemy.alert_by_gunshot(character)
			count += 1
	if count > 0:
		print("[枪声] 惊动 %d 个敌人（范围 %.0fpx）" % [count, rng])
