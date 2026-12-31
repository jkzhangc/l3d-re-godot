extends State

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：玩家状态机 ｜ 层：玩法（State）
## 联机：Host 权威；Client 表现
## 职责：**远程武器**举起状态（所有 is_ranged 武器共用）：READY 允许移动与开火，
##       RAISE/LOWER 锁定过渡动画避免被快照打断。
## 依赖：WeaponData、Player 实体、PlayerState
##
## 【2026-10-08 武器状态统一】原 `PlayerPistolState`，现为**远程武器共用**举起状态。
## 全部远程武器（手枪/霰弹/步枪/冲锋枪/狙击/马格南/榴弹/火箭筒/十字弩）都由本状态承载，
## 具体武器差异一律从 `WeaponData`（`_wd`）读取，与旧版"每武器一个同构节点"行为等价 ——
## 旧版那些节点本就指向同一个脚本，只是节点名不同（详见 weapon_data.get_state_node_name）。
## 路由节点名由 `WeaponData.get_state_node_name()` 给出（远程恒 "Ranged"）。
##
## 举起动画：正向播放 weapon_raise_char_sequence
## 放下动画：反向播放 weapon_raise_char_sequence
## 举起后可移动，按「确定键」→ 攻击，按「装填键」→ 装弹

enum Phase { RAISE, READY, LOWER }

var _phase: int = Phase.RAISE
var _seq_idx: int = 0        ## 当前在 raise_char_sequence 中的索引
var _timer: float = 0.0
var _wd: WeaponData = null


func enter() -> void:
	_wd = _get_weapon()
	if not _wd:
		transition_requested.emit("Idle")
		return

	character.enter_weapon_mode(_wd)
	character.player_in_weapon_state = true

	if character.has_meta("weapon_skip_raise") and character.get_meta("weapon_skip_raise"):
		character.remove_meta("weapon_skip_raise")
		_phase = Phase.READY
		character.set_weapon_ready_frame()
		character.update_appearance(false, false)
	else:
		_phase = Phase.RAISE
		_seq_idx = 0
		_timer = _wd.get_raise_frame_duration(0)
		character.set_weapon_frame(0)
		character.velocity = Vector2.ZERO
		if _wd.raise_sound:
			_play_sound(_wd.raise_sound)


func exit() -> void:
	character.player_in_weapon_state = false
	character.exit_weapon_mode()


func process_update(delta: float) -> void:
	match _phase:
		Phase.RAISE:
			_timer -= delta
			if _timer <= 0.0:
				_seq_idx += 1
				var seq: Array[int] = _wd.get_raise_char_sequence()
				if _seq_idx >= seq.size():
					# 举起完成 → 就绪
					_phase = Phase.READY
					character.update_appearance(false, false)
				else:
					_timer = _wd.get_raise_frame_duration(_seq_idx)
					character.set_weapon_frame(_seq_idx)

		Phase.READY:
			## 咲夜动作锁定中（抓取投掷 / 连段 / 蓄力）：吞掉射击与物品输入，Z・X 由服务处理。
			if character.has_method("sakuya_is_busy") and character.sakuya_is_busy():
				var busy_move: Vector2 = Global.move_input()
				var move_locked: bool = character.has_method("sakuya_locks_movement") and character.sakuya_locks_movement()
				if move_locked:
					character.update_appearance(false, false)
				else:
					## デビルブリンガー抓取拖行：允许边走边拖（目标每帧钉在面前）。
					character.update_appearance(busy_move != Vector2.ZERO, false)
					if busy_move != Vector2.ZERO:
						character.update_facing(busy_move)
				return
			# （旧「按住技能键搓招」已移除：技能键动作删除，主动技 = SA 键 C，见 player._update_sa_state）

			# --- 覚醒键（空格，2026-09-13 用户改版）：構え中按空格 = 发动集中射撃 ---
			# （按住Z+按X 的组合键在攻击后摇/时序上容易吞输入，用户拍板改专用键。
			#   空格已从「确定键」摘除 → 不会同时开枪。）
			if Input.is_action_just_pressed("覚醒键"):
				character.try_activate_awaken()

			# --- 固定朝向输入处理 ---
			if Global.facing_lock_mode == 0:
				# 切换式：按取消键切换朝向锁定
				if Input.is_action_just_pressed("取消键"):
					character.toggle_facing_lock()
			else:
				# 按住式：按住取消键锁定朝向，松开解锁
				if Input.is_action_pressed("取消键"):
					if not character.is_facing_locked():
						character.lock_facing()
				elif character.is_facing_locked():
					character.unlock_facing()

			var move_dir: Vector2 = Global.move_input()
			character.update_appearance(move_dir != Vector2.ZERO, false)
			if move_dir != Vector2.ZERO:
				character.update_facing(move_dir)

			# 主武器键：同槽位→放下；不同槽位→切换并举起（觉醒形态下不放下：只切格）
			if Global.item_key_just_pressed("主武器键"):
				if get_player_state().awaken_form_active:
					if get_player_state().active_weapon_slot != "primary":
						_try_raise_weapon("primary")
					return
				if get_player_state().active_weapon_slot == "primary":
					_begin_lower()
				else:
					_try_raise_weapon("primary")
				return

			# 副武器键：同槽位→放下；不同槽位→切换并举起（觉醒形态下不放下：只切格）
			if Global.item_key_just_pressed("副武器键"):
				if get_player_state().awaken_form_active:
					if get_player_state().active_weapon_slot != "secondary":
						_try_raise_weapon("secondary")
					return
				if get_player_state().active_weapon_slot == "secondary":
					_begin_lower()
				else:
					_try_raise_weapon("secondary")
				return

			# 使用消耗品
			if Global.item_key_just_pressed("治疗品键"):
				character.use_healing_item()
				return
			if Global.item_key_just_pressed("辅助品键"):
				character.use_support_item()
				return

			# ★投掷物键：**举着武器时也能举起投掷物**（2026-10-03 用户需求）。
			# 旧实现只有空手三状态（Idle/Walk/Run）处理该键 → 举着枪/刀按 5 毫无反应，
			# 玩家必须先收枪才能掏手榴弹（用户实测「只有在不举起武器的时候才能举起手榴弹」）。
			# ⚠ 没带投掷物就不切：否则 `ThrowableState.enter()` 会立刻退回 Idle ——
			#   连手里举着的武器也一并被放下，比"没反应"更糟。
			if Global.item_key_just_pressed("投掷物键"):
				if get_player_state().throwable:
					## 记下"举着武器"这个姿态：放下手雷后回到举枪，而不是被丢回空手
					##（状态切换会清空武器字段，投掷物状态自己读不到，见 Player._return_pose_state）。
					character.remember_return_pose_state()
					transition_requested.emit("Throwable")
				return

			if Input.is_action_just_pressed("举起放下武器键"):
				_begin_lower()

			## 推击键的读取已上移到 `Player._try_shove_interrupt()`（2026-10-03）：
			## 推击要能打断**任何**武器状态（攻击中/换弹中…），逐个状态各写一份必然漏，
			## 收敛为 Player 层唯一入口。这里不再重复读键（否则同帧双触发）。
			## 详见 player.gd 的 `_try_shove_interrupt` 注释。

			if character.consume_fire_input():
				# 2026-09-13 用户定稿：武器替换已改「按住功能键(D)」，点按 Z 在拾取物旁
				# 也照常攻击 —— 旧「拾取物旁禁攻击」限制（_near_pickup 门）废除。
				# 路由按武器类型（远程 → RangedAttack）。
				# ★2026-10-30：走 consume_fire_input，后摇期间按下的那一下会在回到
				# READY 时兑现（180ms 缓冲），不再被直接丢掉。
				transition_requested.emit(_wd.get_attack_state_node_name())
			elif _wd.fire_mode == WeaponData.FireMode.HOLD and Input.is_action_pressed("确定键") \
					and _can_hold_fire_now():
				## ★2026-10-30 用户实测「单机步枪按住时偶尔射不出子弹」：
				## HOLD 武器在自动换弹结束/举枪完成回到 READY 时，玩家通常还按着开火键，
				## 但 READY 只认 just_pressed → 必须松手重按才会继续。按住即续射。
				## 弹夹空且无备弹时不续射，避免每帧空响。
				transition_requested.emit(_wd.get_attack_state_node_name())

			if Input.is_action_just_pressed("装填键"):
				transition_requested.emit("Reload")

		Phase.LOWER:
			_timer -= delta
			if _timer <= 0.0:
				_seq_idx -= 1
				if _seq_idx < 0:
					# 放下完成 → 退出
					transition_requested.emit("Idle")
				else:
					_timer = _wd.get_raise_frame_duration(_seq_idx)
					character.set_weapon_frame(_seq_idx)


func physics_update(delta: float) -> void:
	if _phase == Phase.READY:
		if character.has_method("sakuya_locks_movement") and character.sakuya_locks_movement():
			character.velocity = Vector2.ZERO
		else:
			character.velocity = Global.move_input() * character.run_speed
	else:
		character.velocity = Vector2.ZERO
	character.move_with_corner_assist()


func _begin_lower() -> void:
	## 开始放下动画：从序列倒数第二帧开始（最后一帧 = 就绪帧已在显示）
	## ★放下武器是**玩家意图明确的一次动作**（按了举起放下键 / 同槽位武器键），
	## 两个"离开武器模式才该发生"的收敛都挂在这里：
	##   · 取消固定朝向（锁是"举着武器时按取消键"的姿势能力，武器收起后没有途径解锁）
	##   · 解除覚醒（原作觉醒是构势系状态，武器收起即失效）
	## ⚠ 绝不能改挂到 `exit_weapon_mode()` —— 那个函数被攻击/装弹的状态切换复用，
	##   会让"开一枪"就把朝向锁和覚醒一起解掉（2026-10-03 用户实测）。
	character.unlock_facing()
	character.deactivate_awaken()
	var seq: Array[int] = _wd.get_raise_char_sequence()
	_seq_idx = seq.size() - 2
	_phase = Phase.LOWER
	if _seq_idx >= 0:
		_timer = _wd.get_raise_frame_duration(_seq_idx)
		character.set_weapon_frame(_seq_idx)
	else:
		# 序列只有1帧 → 直接退出
		transition_requested.emit("Idle")
		return
	if _wd.lower_sound:
		_play_sound(_wd.lower_sound)


func _play_sound(stream: AudioStream) -> void:
	Global.play_sfx_managed(stream, MAP_SCENE_QUERY.get_map_root(character.get_tree()))


func _get_weapon() -> WeaponData:
	return get_player_state().get_active_weapon()


## 按住续射的弹药闸门：弹夹空且没有备弹时不再自动进入攻击（否则每帧空响）。
## 弹夹空但有备弹 → 允许进攻击，攻击状态会先自动装填。
func _can_hold_fire_now() -> bool:
	if not _wd.is_ranged or _wd.magazine_capacity <= 0:
		return true
	if get_player_state().get_magazine_ammo(_wd.item_id) > 0:
		return true
	return _wd.has_infinite_ammo() or get_player_state().count_ammo_item(_wd.ammo_item_id) > 0


func _try_raise_weapon(slot: String) -> void:
	## 先切槽位再取武器：槽位为空时 `get_active_weapon()` 会派生返回虚拟拳套
	## （空手举拳，2026-11-17），于是「举着枪按 2 而第 2 格是空的」= 换成举拳。
	var ps: PlayerState = get_player_state()
	## 觉醒形态：允许在第一格（閻魔刀マキシマム）/ 第二格（レッドクイーンW）间切换（2026-12-31 用户定稿）。
	ps.active_weapon_slot = slot
	var wd: WeaponData = ps.get_active_weapon()
	if not wd or wd.weapon_state_name.is_empty():
		return
	# 目标槽位可能是近战武器 → 路由按该武器类型决定，而非本地硬编码。
	transition_requested.emit(wd.get_state_node_name())
