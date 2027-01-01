extends State

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：玩家状态机 ｜ 层：玩法（State）
## 联机：仅单机/Host 结算近战
## 职责：近战攻击状态：在命中帧创建判定区域并只检测一次，随后清理 hitbox 回到 READY。
## 依赖：WeaponData、PlayerState、敌人伤害接口

## 近战判定在配置的命中帧创建/执行一次，随后由状态机清理 hitbox 并回到 READY。
##
## 【2026-10-08 武器状态统一】原 `PlayerKnifeAttackState`，现为**所有近战武器共用**的攻击状态
## （小刀/平底锅/金属球棒）。武器差异一律从 `WeaponData`（`_wd`）读取。
## 攻击动画: melee_attack_char_sequence（或回退 attack_char_sequence）
## 在 melee_hit_at_sequence_indices 列出的每个序列索引创建判定区域（可配多个命中帧）
## 动画结束后切回**近战举起状态**（READY 阶段，跳过举起动画），由 WeaponData.get_state_node_name() 路由
##
## 【2026-10-26 两连击】第二击（`WeaponData.melee_attack2_enabled`，**默认关闭**）：
##   第一击的**后摇期间**（命中帧之后）再按一次确定键 → 记一个缓冲；
##   第一击整套动画（含攻击后动画）播完时若缓冲仍在 → 原地切到第二击序列继续播，
##   判定位/伤害改用第二击参数。第二击打完就回就绪，不再接第三击。
##   缓冲只在「命中帧之后」打开 —— 前摇期间连按不算数（避免一击变两击的误触）。
##   HOLD 模式不受影响：按住仍是重复第一击（连击需要一次新的按下）。

## 命中判据工具（preload 常量，不用 class_name —— 见该文件头说明）。
const HitResolver := preload("res://script/hit_resolver.gd")
## 命中音增益（与子弹共用同一张表：普通命中音统一 +3dB，见 element_fx.gd）。
const ELEMENT_FX := preload("res://script/element_fx.gd")
## 调试可视化节点（TAB 开关打开时才创建；见该脚本头部的「为什么单独开节点」）。
const DebugRegion := preload("res://script/debug_attack_region.gd")

var _wd: WeaponData = null
var _seq_idx: int = 0
var _timer: float = 0.0
var _hit_done: bool = false
var _hit_steps: Array[int] = []   ## 本击的命中步号（升序，来自 WeaponData.get_melee_hit_indices）
var _hitbox_step: int = -1        ## 当前判定区域挂在哪个步号上（-1 = 没挂）
var _hitbox: Area2D = null
var _debug_region: Node2D = null   ## 攻击区域可视化（仅 debug_visuals 开时非空）
var _last_backstab: bool = false   ## 本次命中是否走了背刺（供击杀归属：即死击杀成就）
var _is_headshot: bool = false   ## 本次攻击是否暴击（对所有命中目标生效）
var _post_attack_active: bool = false  ## 是否正在播放攻击后动画
var _wait_frames: int = 0              ## 攻击完成后等待帧计数器（fire rate 控制）
## 咲夜：本次攻击是否消耗了イクシード蓄力（炎属性强化斩）
var _exceed_fire: bool = false
## 当前是第几段近战（1 = 第一击，2 = 第二击）
var _stage: int = 1
## 第二击输入是否已缓冲（后摇内按过确定键）
var _combo_buffered: bool = false
## 后摇窗口是否已打开（命中帧之后置 true；窗口内按确定键才算连击输入）
var _combo_window_open: bool = false


func enter() -> void:
	_wd = _get_weapon()
	if not _wd:
		transition_requested.emit("Idle")
		return

	_stage = 1
	_combo_buffered = false
	_combo_window_open = false
	_seq_idx = 0
	_timer = _frame_duration(0)
	_hit_done = false
	_hit_steps = _wd.get_melee_hit_indices(false)
	_hitbox_step = -1
	_hitbox = null
	_post_attack_active = false
	_wait_frames = 0
	## 咲夜：イクシード蓄力只强化「普通形态的レッドクイーン斩击」（原作 #4：开关1502 赤姫判定 +
	## 变量796>=1 → 伤害 +50%，觉醒中 796 只换炎表图、不增伤也不消耗）。
	_exceed_fire = false
	if _wd.item_id == "red_queen" \
			and not (character.has_method("is_awaken_active") and character.is_awaken_active()) \
			and character.has_method("sakuya_consume_exceed_charge"):
		_exceed_fire = character.sakuya_consume_exceed_charge()
		if _exceed_fire and character.has_method("sakuya_play_fire_slash_fx"):
			character.sakuya_play_fire_slash_fx()

	# 掷骰判定本次攻击是否暴击
	_is_headshot = _roll_critical()

	# 确保武器模式开启（上一个武器状态 exit 时可能关闭了）
	character.enter_weapon_mode(_wd)
	character.player_in_weapon_state = true
	# 攻击外观：配了「武器攻击行走图」就切过去，没配则仍是举起图（2026-10-26）
	character.set_weapon_attack_pose(true)
	character.set_melee_attack_stage(_stage)

	_set_attack_frame(_seq_idx)
	_spawn_debug_region()
	if _is_hit_step(_seq_idx):
		_begin_hit_step(_seq_idx)


func exit() -> void:
	character.player_in_weapon_state = false
	_cleanup_hitbox()
	_free_debug_region()
	# 先退出攻击外观，再恢复武器就绪外观（否则就绪帧会被画在攻击图上）
	character.set_weapon_attack_pose(false)
	character.set_melee_attack_stage(1)
	# 恢复武器就绪外观
	if _wd:
		character.set_weapon_ready_frame()
	# 关闭武器模式（下一个状态 enter 会重新开启）
	character.exit_weapon_mode()
	# 标记跳过举起动画
	character.set_meta("weapon_skip_raise", true)


func process_update(delta: float) -> void:
	if not _wd:
		transition_requested.emit("Idle")
		return

	# 每帧同步调试框（命中帧前是预测虚线，命中帧后吸附到真实判定区）
	_update_debug_region()

	# 连击输入：只在第一击的后摇窗口里登记（见 _poll_combo_input）
	_poll_combo_input()

	# --- 等待帧阶段（攻击完成后的冷却） ---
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

		## 命中区只活在配置的命中帧（每个命中步各一段），不延伸到后摇/等待阶段。
		if _hitbox_step == _seq_idx:
			_cleanup_hitbox()
			_hitbox_step = -1
			_hit_done = true
			_free_debug_region()
		_seq_idx += 1
		if _seq_idx >= _current_sequence().size():
			# 攻击动画结束 → 检查是否有攻击后动画（かいりき 被动：近战无硬直）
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

		_timer = _frame_duration(_seq_idx)
		_set_attack_frame(_seq_idx)
		# 过了首个命中帧 → 打开连击输入窗口（"后摇"从此开始）
		if _seq_idx >= _first_hit_step():
			_combo_window_open = true

		# 在命中索引发射判定区域（可多个命中步：每到一步重新建框/播放特效与攻击音）
		if _is_hit_step(_seq_idx):
			_begin_hit_step(_seq_idx)


func physics_update(delta: float) -> void:
	var move_dir: Vector2 = Global.move_input()
	character.velocity = move_dir * character.run_speed
	character.move_with_corner_assist()
	# 攻击中允许转向
	if move_dir != Vector2.ZERO:
		character.update_facing(move_dir)

	# 近战判定区域存在时检测命中（只检测一次）
	if _hitbox:
		_sync_melee_hitbox()
		if not _hit_done:
			_check_melee_hits()

	# 转向发生在上面 —— 预测框放最后更新，避免比角色朝向晚一帧
	_update_debug_region()


## ── 分段取值（第一击 / 第二击）──
## 这五个函数是**唯一**的分段口径：动画序列、帧时长、命中步号、判定框、前伸偏移。
## `_stage == 1` 时全部等价于旧代码的直读字段，因此没配第二击的武器零行为变化。
func _current_sequence() -> Array[int]:
	if _stage == 2:
		return _wd.get_melee_attack2_char_sequence()
	return _wd.get_melee_attack_char_sequence()


func _frame_duration(seq_idx: int) -> float:
	if _stage == 2:
		return _wd.get_melee_attack2_frame_duration(seq_idx)
	return _wd.get_melee_attack_frame_duration(seq_idx)


func _is_hit_step(idx: int) -> bool:
	return _hit_steps.has(idx)


## 首个命中步（连击输入窗口从这里之后打开）。
func _first_hit_step() -> int:
	return _hit_steps[0] if not _hit_steps.is_empty() else 0


## 进入一个命中步：建判定框 + 播放攻击特效与攻击音（每个命中步各一次）。
func _begin_hit_step(idx: int) -> void:
	_hit_done = false
	_hitbox_step = idx
	_cleanup_hitbox()
	_create_melee_hitbox()
	# 播放攻击特效
	var effect_scene: PackedScene = _wd.get_attack_effect_anim(character.facing)
	if effect_scene:
		## 特效偏移（2026-09-23 迁移）：按键改为武器数据（键=角色 id），与子弹偏移同构。
		var effect_offset: Vector2 = _wd.get_attack_effect_offset(character.current_character, character.facing, _wd.attack_effect_offset_override)
		var follow: Node2D = character if _wd.attack_effect_follow else null
		VXAnimSprite.play_scene(effect_scene, character.global_position, MAP_SCENE_QUERY.get_map_root(character.get_tree()), 10.0, follow, effect_offset)
	# 播放攻击音效
	if _wd.attack_sound:
		_play_attack_sound(_wd.attack_sound, _wd.attack_sound_volume_db)


func _range_size() -> Vector2:
	if _stage == 2:
		return _wd.get_melee_attack2_range_size()
	return _wd.melee_range_size


func _range_forward() -> float:
	if _stage == 2:
		return _wd.get_melee_attack2_range_forward_offset()
	return _wd.melee_range_forward_offset


## 实际用于碰撞盒/调试框的尺寸：按**当前朝向**取（左右时宽高对调 = 矩形随方向转 90°）。
## 与 `_range_size()` 的区别：后者是数据里的正放尺寸（下/上的口径）。
func _hitbox_size() -> Vector2:
	return _wd.get_melee_range_size_for_facing(int(character.facing), _stage == 2)


## 第二击伤害倍率（第一击恒 1.0）。
func _stage_damage_mult() -> float:
	if _stage == 2:
		return _wd.get_melee_attack2_damage_mult()
	return 1.0


## 连击输入登记：第一击**命中帧之后**（后摇窗口）按一次确定键 → 记缓冲。
## 前摇期间按不算（防误触把一击变两击）；HOLD 模式按住不算（需要一次新的按下）。
func _poll_combo_input() -> void:
	if _stage != 1 or _combo_buffered or not _combo_window_open:
		return
	if _wait_frames > 0:
		## 攻击完成后的等待帧（post_press_wait_frames）不算"后摇"：那一轮已经结算完了，
		## 此时按键只当作下一次普通攻击的输入，不做连击缓冲。
		return
	if _wd == null or not _wd.has_melee_attack2():
		return
	if Input.is_action_just_pressed("确定键"):
		_combo_buffered = true
		print("[近战] 连击输入已登记（%s）" % _wd.item_name)


## 切到第二击：原地换序列，不重进状态（保持武器模式/朝向/连击手感连续）。
func _start_second_attack() -> void:
	_stage = 2
	_combo_buffered = false
	_combo_window_open = false
	_seq_idx = 0
	_timer = _frame_duration(0)
	_hit_done = false
	_hit_steps = _wd.get_melee_hit_indices(true)
	_hitbox_step = -1
	_cleanup_hitbox()
	_post_attack_active = false
	_wait_frames = 0
	# 第二击独立掷骰（与第一击不共享暴击结果）
	_is_headshot = _roll_critical()
	character.set_melee_attack_stage(_stage)
	_set_attack_frame(_seq_idx)
	_spawn_debug_region()
	if _is_hit_step(_seq_idx):
		_begin_hit_step(_seq_idx)
	print("[近战] 第二击开始（%s）" % _wd.item_name)


## 设置攻击帧。**步号必须一并传下去** —— 「武器单体动作图」按
## `WeaponData.melee_weapon_sprite_seq_cols` 用步号选列（前摇/挥动/后摇），
## 只传 char_idx 无法区分同一姿态在序列里的不同位置。
func _set_attack_frame(seq_idx: int) -> void:
	var sequence: Array[int] = _current_sequence()
	var char_idx: int = sequence[clampi(seq_idx, 0, sequence.size() - 1)]
	character.set_attack_char_index(char_idx, seq_idx)


func _set_post_attack_frame(seq_idx: int) -> void:
	var char_idx: int = _wd.get_post_attack_char_sequence()[seq_idx]
	character.set_attack_char_index(char_idx)


func _roll_critical() -> bool:
	## 掷骰判定是否暴击（爆头）
	if _wd.critical_rate <= 0.0:
		return false
	if _wd.critical_rate >= 100.0:
		return true
	return randf() * 100.0 < _wd.critical_rate


func _create_melee_hitbox() -> void:
	_hitbox = Area2D.new()
	_hitbox.name = "MeleeHitbox"
	_hitbox.collision_layer = 0   ## 不需要属于任何层
	_hitbox.collision_mask = HitResolver.ENEMY_HIT_MASK   ## 层 4（敌人物理体）+ 层 5（受击碰撞体）

	var shape: CollisionShape2D = CollisionShape2D.new()
	var rect: RectangleShape2D = RectangleShape2D.new()
	rect.size = _hitbox_size()
	shape.shape = rect
	shape.position = Vector2.ZERO
	_hitbox.add_child(shape)

	# 先挂入地图再设置全局坐标，兼容带变换的地图根。
	var offset: Vector2 = _get_melee_offset()
	MAP_SCENE_QUERY.get_map_root(character.get_tree()).add_child(_hitbox)
	_sync_melee_hitbox()
	print("[小刀] 近战判定区域已创建 | 段=%d | 偏移=%s | 大小=%s" % [_stage, offset, _hitbox_size()])


## 命中帧内随玩家移动/转向；分段偏移和横纵尺寸共用原武器口径。
func _sync_melee_hitbox() -> void:
	_hitbox.global_position = character.global_position + _get_melee_offset()
	var collision := _hitbox.get_child(0) as CollisionShape2D
	var rect := collision.shape as RectangleShape2D
	rect.size = _hitbox_size()


func _get_melee_offset() -> Vector2:
	var fv: Vector2 = character.get_facing_vector()
	return fv * _range_forward()


func _check_melee_hits() -> void:
	if not _hitbox:
		return

	# Area 的重叠缓存要等下一物理帧才刷新，移动/转向后不能拿旧位置伤人。
	# 用当前变换即时查询，同时保留原 Area 供调试/生命周期管理。
	var query := PhysicsShapeQueryParameters2D.new()
	query.shape = (_hitbox.get_child(0) as CollisionShape2D).shape
	query.transform = _hitbox.global_transform
	query.collision_mask = HitResolver.ENEMY_HIT_MASK
	query.collide_with_bodies = true
	query.collide_with_areas = true
	var bodies: Array[Node2D] = []
	var areas: Array[Area2D] = []
	for result: Dictionary in character.get_world_2d().direct_space_state.intersect_shape(query, 128):
		var collider := result.get("collider") as Node2D
		if collider is Area2D:
			areas.append(collider as Area2D)
		elif collider != null:
			bodies.append(collider)

	## 暴击时伤害按武器倍率放大（数值与黄色伤害数字一致）；第二击再乘自己的伤害倍率。
	var damage: float = _wd.get_effective_damage() * (_wd.critical_damage if _is_headshot else 1.0)
	damage *= _stage_damage_mult()
	# アドレナリン（原作 強化アイテム）：15 秒内出伤 ×2
	damage *= character.get_attack_damage_mult()
	## 咲夜：ウィルス活性化格斗强化（×3）/ 打刀二刀流倍率
	if character.has_method("sakuya_get_melee_damage_mult"):
		damage *= character.sakuya_get_melee_damage_mult(_wd)
	## 咲夜：イクシード蓄力 → 本次斩击炎属性 + 伤害 ×1.5
	var hit_element: int = _wd.element
	if _exceed_fire:
		damage *= 1.5
		hit_element = WeaponData.Element.FIRE
	var hit_any: bool = false
	var hit_ids: Array[int] = []  ## 已命中目标 instance_id（防双次命中）

	for body: Node2D in bodies:
		if body == character:
			continue
		if _is_target_dead(body) or body.is_in_group("player"):
			continue
		if body.has_method("take_damage"):
			var bid: int = body.get_instance_id()
			if bid in hit_ids:
				continue
			hit_ids.append(bid)
			var hp_before: float = float(body.get("current_hp")) if body.get("current_hp") != null else 0.0
			body.take_damage(_backstab_damage(body, damage), 0.0, character.get_facing_vector(), _is_headshot, 0.0, _wd.hitstun_duration, 0, hit_element)
			var hp_after: float = float(body.get("current_hp")) if body.get("current_hp") != null else hp_before
			_record_chapter_hit(hp_before, hp_after, _last_backstab, body)
			var dealt_body: float = maxf(0.0, hp_before - hp_after)
			if dealt_body > 0.0 and character.has_method("sakuya_on_damage_dealt"):
				character.sakuya_on_damage_dealt(dealt_body)
			if _wd.hit_effect_anim:
				var hf: Node2D = body if _wd.hit_effect_follow else null
				## 偏移优先级：武器覆盖 > 目标自身 hurt_effect_offset（大体型敌人抬到躯干）
				var fx_offset: Vector2 = _wd.hit_effect_offset_override
				if fx_offset == Vector2.ZERO and "hurt_effect_offset" in body:
					fx_offset = body.hurt_effect_offset
				VXAnimSprite.play_scene(_wd.hit_effect_anim, body.global_position, MAP_SCENE_QUERY.get_map_root(character.get_tree()), 10.0, hf, fx_offset)
			if _wd.hit_sound:
				_play_attack_sound(_wd.hit_sound, ELEMENT_FX.HIT_SOUND_VOLUME_DB)
			print("[小刀] 击中 body: %s | 伤害=%d | 爆头=%s" % [body.name, int(damage), str(_is_headshot)])
			hit_any = true
		else:
			print("[小刀] 击中 body: %s（无 take_damage 方法）" % body.name)

	for area: Area2D in areas:
		var parent: Node = area.get_parent()
		if parent == character or parent == _hitbox:
			continue
		if _is_target_dead(parent) or (parent and parent.is_in_group("player")):
			continue
		if parent and parent.has_method("take_damage"):
			var pid: int = parent.get_instance_id()
			if pid in hit_ids:
				continue
			hit_ids.append(pid)
			var hp_before: float = float(parent.get("current_hp")) if parent.get("current_hp") != null else 0.0
			parent.take_damage(_backstab_damage(parent, damage), 0.0, character.get_facing_vector(), _is_headshot, 0.0, _wd.hitstun_duration, 0, hit_element)
			var hp_after: float = float(parent.get("current_hp")) if parent.get("current_hp") != null else hp_before
			_record_chapter_hit(hp_before, hp_after, _last_backstab, parent)
			var dealt_area: float = maxf(0.0, hp_before - hp_after)
			if dealt_area > 0.0 and character.has_method("sakuya_on_damage_dealt"):
				character.sakuya_on_damage_dealt(dealt_area)
			if _wd.hit_effect_anim:
				var hf2: Node2D = parent if _wd.hit_effect_follow else null
				var fx_offset2: Vector2 = _wd.hit_effect_offset_override
				if fx_offset2 == Vector2.ZERO and "hurt_effect_offset" in parent:
					fx_offset2 = parent.hurt_effect_offset
				VXAnimSprite.play_scene(_wd.hit_effect_anim, parent.global_position, MAP_SCENE_QUERY.get_map_root(character.get_tree()), 10.0, hf2, fx_offset2)
			if _wd.hit_sound:
				_play_attack_sound(_wd.hit_sound, ELEMENT_FX.HIT_SOUND_VOLUME_DB)
			print("[小刀] 击中 area: %s | 伤害=%d | 爆头=%s" % [parent.name, int(damage), str(_is_headshot)])
			hit_any = true

	## 可交互机关（火堆等，2026-11-25）：机关在 世界/子弹阻挡 层，上面的敌人判定框扫不到，
	## 这里用同一块矩形单独查一遍；是否熄灭由机关自己的 `melee_trigger_ids` 决定。
	var prop_hit: bool = _notify_melee_props()

	# 只在真正命中时标记完成，避免物理服务器延迟导致空判
	if hit_any or prop_hit:
		_hit_done = true


## 近战命中「可交互机关」的通知（不改动敌人命中流程）。
## 返回 true = 打到了至少一个机关（调用方据此结束本次判定，避免逐帧重复查）。
func _notify_melee_props() -> bool:
	if _wd == null or character == null or not is_instance_valid(character):
		return false
	var touched: bool = false
	var query := PhysicsShapeQueryParameters2D.new()
	var shape := RectangleShape2D.new()
	shape.size = _hitbox_size()
	query.shape = shape
	query.transform = Transform2D(0.0, character.global_position + _get_melee_offset())
	query.collision_mask = 1 | 32   ## 世界(1) + 子弹阻挡(32)
	query.collide_with_bodies = true
	query.collide_with_areas = false
	var results: Array[Dictionary] = character.get_world_2d().direct_space_state.intersect_shape(query, 32)
	for r: Dictionary in results:
		var collider: Node = r.get("collider") as Node
		if not is_instance_valid(collider):
			continue
		var prop: Node = collider if collider.is_in_group("interactive_prop") else collider.get_parent()
		if prop != null and prop.is_in_group("interactive_prop") and prop.has_method("on_melee_hit"):
			prop.call("on_melee_hit", _wd.item_id)
			touched = true
	return touched


## 背刺（必杀）：玩家**从背后**（敌我朝向同向）或打**尚未察觉**的敌人 → 非 Boss 即死（原作 §4.3）。
## 近战没有子弹方向，判定向量就用角色朝向（与 take_damage 的 direction 语义一致）。
func _backstab_damage(target: Node, base_damage: float) -> float:
	_last_backstab = false
	if target == null or not target.has_method("is_backstab_hit"):
		return base_damage
	if bool(target.call("is_backstab_hit", character.get_facing_vector())):
		_last_backstab = true
		## 成就「必殺仕事人」计的是发动次数 → 在这里记（每次背刺命中记一次）。
		var st: PlayerState = Players.get_state_for_entity(character)
		ACHIEVEMENTS.on_backstab(st.seat_index if st else ACHIEVEMENTS.TEAM_SEAT)
		return float(target.call("apply_backstab", base_damage))
	return base_damage


func _record_chapter_hit(hp_before: float, hp_after: float, backstab: bool = false, target: Node = null) -> void:
	var player: Node2D = character as Node2D
	if not player:
		return
	var player_state: PlayerState = Players.get_state_for_entity(player)
	if not player_state:
		return
	var chapter_stats: Node = get_node_or_null("/root/ChapterStats")
	if not chapter_stats:
		return
	var actual_damage: float = maxf(0.0, hp_before - hp_after)
	if chapter_stats.has_method("record_damage_dealt"):
		chapter_stats.record_damage_dealt(player_state.seat_index, actual_damage)
	if hp_before > 0.0 and hp_after <= 0.0 and chapter_stats.has_method("record_kill"):
		chapter_stats.record_kill(player_state.seat_index, _is_headshot, target, true)
	## 成就：击杀计数 + 即死击杀（背刺即死属于即死级手段）
	ACHIEVEMENTS.on_kill(player_state.seat_index, backstab)


func _is_target_dead(target: Node) -> bool:
	## 检查目标是否已死亡（敌人 _is_dead 或 玩家 _is_dying）—— 判据收敛到 HitResolver。
	return HitResolver.is_removed(target)


func _cleanup_hitbox() -> void:
	if _hitbox:
		_hitbox.queue_free()
		_hitbox = null


# ═══════════════════════════════════════
# 攻击区域调试可视化（TAB）
# ═══════════════════════════════════════

## 进入攻击状态时创建（仅 `Global.debug_visuals` 打开时）。零开销：正常游玩不生成节点。
func _spawn_debug_region() -> void:
	if not Global.debug_visuals:
		return
	_debug_region = DebugRegion.new()
	_debug_region.name = "MeleeDebugRegion"
	MAP_SCENE_QUERY.get_map_root(character.get_tree()).add_child(_debug_region)
	_update_debug_region()


## 每帧刷新：命中帧前 = 角色位置 + 朝向 × 前伸偏移 的**预测框**（虚线，跟随转向）；
## 命中帧内 = 真实 hitbox 的位置（实线，同步跟随角色移动/转向）。
func _update_debug_region() -> void:
	if _debug_region == null or not is_instance_valid(_debug_region):
		return
	if not _wd:
		return
	var size: Vector2 = _hitbox_size()
	var text: String = "近战 %d×%d" % [roundi(size.x), roundi(size.y)]
	if _stage == 2:
		text = "近战② %d×%d" % [roundi(size.x), roundi(size.y)]
	if _hitbox and is_instance_valid(_hitbox):
		_debug_region.call("update_region", _hitbox.global_position, size, true, text)
		return
	var center: Vector2 = character.global_position \
		+ character.get_facing_vector() * _range_forward()
	_debug_region.call("update_region", center, size, false, text)


func _free_debug_region() -> void:
	if _debug_region and is_instance_valid(_debug_region):
		_debug_region.queue_free()
	_debug_region = null


func _on_attack_complete() -> void:
	## 攻击动画（含攻击后动画）全部播完。
	## ① 第一击且有连击缓冲 → 直接接第二击（不经过等待/连发逻辑）；
	## ② 否则按 fire_mode 和 post_press_wait_frames 决定等待/连发/切回就绪。
	if _stage == 1 and _combo_buffered and _wd.has_melee_attack2():
		_start_second_attack()
		return
	if _wd.post_press_wait_frames > 0:
		_wait_frames = _wd.post_press_wait_frames
	elif _try_continue_attack():
		return
	else:
		transition_requested.emit(_wd.get_state_node_name())


func _try_continue_attack() -> bool:
	## HOLD 模式下按住确定键 → 重新开始一轮攻击（**从第一击开始**）。
	## 返回 true 表示已重新开始攻击。
	if _wd.fire_mode == WeaponData.FireMode.HOLD and Input.is_action_pressed("确定键"):
		# 重新开始攻击
		_stage = 1
		_combo_buffered = false
		_combo_window_open = false
		_seq_idx = 0
		_timer = _frame_duration(_seq_idx)
		_hit_done = false
		_hit_steps = _wd.get_melee_hit_indices(false)
		_hitbox_step = -1
		_cleanup_hitbox()
		_post_attack_active = false
		# 重新掷骰暴击
		_is_headshot = _roll_critical()
		character.set_melee_attack_stage(_stage)
		_set_attack_frame(_seq_idx)
		if _is_hit_step(_seq_idx):
			_begin_hit_step(_seq_idx)
		return true
	return false


func _play_attack_sound(stream: AudioStream, volume_db: float = 0.0) -> void:
	Global.play_sfx_managed(stream, MAP_SCENE_QUERY.get_map_root(character.get_tree()),
		false, 1.0, Vector2.INF, volume_db)


func _get_weapon() -> WeaponData:
	return get_player_state().get_active_weapon()

## 成就系统入口（**preload 常量而不是 class_name**：本项目 class_name 不进全局类缓存，
## 跨文件按名字引用会在 headless / 导出时报 Parse Error —— 见 MEMORY「class_name 不跨文件」）。
const ACHIEVEMENTS := preload("res://script/achievements.gd")
