extends State

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：玩家状态机 ｜ 层：玩法（State）
## 联机：Host 权威；Client 表现
## 职责：**近战武器**举起状态（所有非 is_ranged 武器共用）：举/放动画正反向播放，
##       READY 期允许移动与近战。
## 依赖：WeaponData、Player 实体、PlayerState
##
## 【2026-10-08 武器状态统一】原 `PlayerKnifeState`，现为**近战武器共用**举起状态
## （小刀/平底锅/金属球棒等）。具体武器差异一律从 `WeaponData`（`_wd`）读取，
## 与旧版"每武器一个同构节点"行为等价。路由节点名由 `WeaponData.get_state_node_name()`
## 给出（近战恒 "Melee"）。
##
## 伤害只在近战攻击状态的命中帧结算。
## 举起动画：正向播放 weapon_raise_char_sequence
## 放下动画：反向播放 weapon_raise_char_sequence
## 举起后可移动，按「确定键」→ 攻击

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
			## 咲夜动作锁定中（デビルブリンガー抓取 / ショウダウン / マキシマムベッド蓄力）：
			## 吞掉武器/消耗品/攻击输入，Z・X 由 player_sakuya_service 自己读取；仅更新移动外观。
			if character.has_method("sakuya_is_busy") and character.sakuya_is_busy():
				if character.sakuya_is_max_charging() and not Input.is_action_pressed("确定键"):
					## 原作 MAXBED：松开时蓄力不足（<50）→ 取消，不攻击（不是回退普通攻击）。
					character.sakuya_release_maximum()
					return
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
			if Input.is_action_just_pressed("覚醒键"):
				if character.try_activate_awaken():
					return
			# （旧「按住技能键搓招」已移除：技能键动作删除，主动技 = SA 键 C，见 player._update_sa_state）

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

			# ★投掷物键：举着武器时也能举起投掷物（2026-10-03 用户需求）。
			# 详见 PlayerPistolState 同段的说明（没带投掷物就不切，避免连武器一起放下）。
			if Global.item_key_just_pressed("投掷物键"):
				if get_player_state().throwable:
					## 记下"举着武器"姿态，放下手雷后回到举刀（见 Player._return_pose_state）。
					character.remember_return_pose_state()
					transition_requested.emit("Throwable")
				return

			if Input.is_action_just_pressed("举起放下武器键"):
				_begin_lower()

			## 推击键的读取已上移到 `Player._try_shove_interrupt()`（2026-10-03）：
			## 推击要能打断**任何**武器状态（攻击中/换弹中…），收敛为 Player 层唯一入口。
			## 详见 player.gd 的 `_try_shove_interrupt` 注释。

			## 咲夜：推击→推击→确定键 收尾 → ショウダウン（普通/觉醒均可，优先于 MAXBED 与普通攻击）。
			if Input.is_action_just_pressed("确定键"):
				if character.has_method("sakuya_try_showdown_finish") and character.sakuya_try_showdown_finish():
					return
			## 咲夜：觉醒中且当前是第一格（閻魔刀マキシマム）→ 长按确定键 = マキシマムベッド蓄力
			## （必须在普通攻击判定之前；按下即进入蓄力，松开由上面的锁定分支放出/取消）。
			if character.has_method("sakuya_can_maximum") and character.sakuya_can_maximum(_wd):
				if Input.is_action_just_pressed("确定键"):
					character.sakuya_begin_maximum()
					return

			## 专属近战连段（数据驱动：WeaponData.melee_combo_stages）：
			## 点按 = 出下一段；按住且武器开了 `melee_combo_hold_auto` → 动作结束自动续段
			## （原作咲夜按住攻击键自动连斩，3 段后回到第 1 段；不再要求反复点按）。
			var combo_input: bool = Input.is_action_just_pressed("确定键")
			if not combo_input and _wd.has_melee_combo() and _wd.melee_combo_hold_auto \
					and Input.is_action_pressed("确定键") \
					and character.has_method("sakuya_can_chain_combo") and character.sakuya_can_chain_combo(_wd):
				combo_input = true
			if combo_input and _wd.has_melee_combo() \
					and character.has_method("sakuya_try_red_slash") and character.sakuya_try_red_slash(_wd):
				return
			if Input.is_action_just_pressed("确定键"):
				# 同远程：武器替换已改「按住功能键(D)」，拾取物旁点按 Z 照常攻击
				# 路由按武器类型（近战 → MeleeAttack）。
				transition_requested.emit(_wd.get_attack_state_node_name())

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
	## ★放下武器是玩家意图明确的动作 → 朝向锁与覚醒都在这里收尾（详见 PlayerPistolState 同段注释：
	## 不能挂到 `exit_weapon_mode()`，那会被攻击/装弹的状态切换误伤）。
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


func _try_raise_weapon(slot: String) -> void:
	## 先切槽位再取武器：槽位为空时 `get_active_weapon()` 会派生返回虚拟拳套
	## （空手举拳，2026-11-17），于是「举着刀按 1 而第 1 格是空的」= 换成举拳。
	var ps: PlayerState = get_player_state()
	## 觉醒形态：允许在第一格（閻魔刀マキシマム）/ 第二格（レッドクイーンW）间切换（2026-12-31 用户定稿）。
	ps.active_weapon_slot = slot
	var wd: WeaponData = ps.get_active_weapon()
	if not wd or wd.weapon_state_name.is_empty():
		return
	# 目标槽位可能是远程武器 → 路由按该武器类型决定，而非本地硬编码。
	transition_requested.emit(wd.get_state_node_name())
