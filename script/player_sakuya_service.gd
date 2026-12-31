extends RefCounted

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：玩家特殊行动（咲夜 / 桜井咲夜 专属机制）｜ 层：服务类（RefCounted，由 player 持有）
## 联机：单机与 Host 权威路径为主；Client 表现沿用既有 player 转发
## 职责：デビルブリンガー（抓取投掷）、挑発（TP 回复）、イクシード（红后蓄力炎斩）、
##       ウィルス活性化（觉醒持续耗 TP / 回血 / 格斗强化）、ショウダウン（X→X→Z 无敌连段）、
##       マキシマムベッド（蓄力冲击波）、伤害积攒 TP 与二刀流伤害倍率。
## 依赖：player 实体（_p）、Players / Global / SkillData / CharacterData / WeaponData
##
## 【原作依据】`outputs/orig_db/公共事件_名称与注釈.md` + `docs/07-原作参考/咲夜_原作机制整理.md`
## （公共事件 #430-452 / #715 / #543 解码）。数值按本项目现有角色与武器体系缩放。

const SFX_GRAB := preload("res://sound/咲夜_キック・掴み.ogg")
const SFX_THROW_A := preload("res://sound/咲夜_投げ.ogg")
const SFX_THROW_B := preload("res://sound/咲夜_投げ２.ogg")
const SFX_TAUNT_A := preload("res://sound/咲夜_挑発１.ogg")
const SFX_TAUNT_B := preload("res://sound/咲夜_挑発２.ogg")
const SFX_EXCEED := preload("res://sound/咲夜_イクシード.ogg")
const SFX_SHOWDOWN_A := preload("res://sound/咲夜_ショウダウン１.ogg")
const SFX_SHOWDOWN_B := preload("res://sound/咲夜_ショウダウン２.ogg")
const SFX_FIRE_CHARGE := preload("res://sound/炎6.ogg")
const SFX_FIRE_SLASH := preload("res://sound/炎1.ogg")
const SFX_BLADE := preload("res://sound/剣3.ogg")
const SFX_BATTO := preload("res://sound/抜刀.ogg")
const SFX_WHIFF := preload("res://sound/回避2.ogg")
const SFX_IMPACT := preload("res://sound/大地5.ogg")

## 技能动作/表现贴图（角色行走图与武器攻击图集）。
const TEX_TAUNT := preload("res://art/Characters/咲夜セット挑発.png")
const TEX_MELEE_SINGLE := preload("res://art/Characters/咲夜セット近接武器.png")
const TEX_MELEE_DUAL := preload("res://art/Characters/咲夜セット近接武器B.png")
const TEX_SHOWDOWN_SWORD := preload("res://art/WeaponAttack/赤姫ショウダウン(剣)/赤姫ショウダウン(剣)_attack1.png")
const TEX_SHOWDOWN_FIRE := preload("res://art/WeaponAttack/赤姫ショウダウン(炎剣)/赤姫ショウダウン(炎剣)_attack1.png")
const TEX_FIRE_SLASH := preload("res://art/WeaponAttack/赤姫炎/赤姫炎_attack1.png")
const TEX_FIRE_SLASH2 := preload("res://art/WeaponAttack/赤姫左炎/赤姫左炎_attack1.png")
## マキシマムベッド方向图：1=下 / 2=左 / 3=右 / 4=上（与原作图编号一致）。
const TEX_MAX_BED: Array[Texture2D] = [
	preload("res://art/WeaponAttack/マキシマムベッド/マキシマムベッド１.png"),
	preload("res://art/WeaponAttack/マキシマムベッド/マキシマムベッド２.png"),
	preload("res://art/WeaponAttack/マキシマムベッド/マキシマムベッド３.png"),
	preload("res://art/WeaponAttack/マキシマムベッド/マキシマムベッド４.png"),
]

## ショウダウン：前摇（秒）内被打会取消；之后无敌到收招结束。
const SHOWDOWN_STARTUP_MSEC: int = 320
const SHOWDOWN_TOTAL_MSEC: int = 1150
const SHOWDOWN_HIT_COUNT: int = 6
const SHOWDOWN_HIT_INTERVAL_MSEC: int = 140
const SHOWDOWN_RADIUS: float = 122.0
## デビルブリンガー投掷轨迹：前投/背投飞行时间与落点距离。
const THROW_FLIGHT_FRONT_MSEC: int = 280
const THROW_FLIGHT_BACK_MSEC: int = 330
const THROW_DISTANCE_FRONT: float = 92.0
const THROW_DISTANCE_BACK: float = 82.0
## マキシマムベッド：长按分 3 段（秒），每段消耗 5 TP。
const MAXIMUM_TIER_MSEC: Array[int] = [500, 1000, 1500]
const MAXIMUM_TP_COST: int = 5
const MAXIMUM_RADIUS: float = 175.0

var _p: Node = null

# ── デビルブリンガー ──
var _grab_target: Node2D = null
var _grab_skill: SkillData = null
var _grab_until_msec: int = 0
# ── 无敌窗口（from <= now < until）──
var _invincible_from_msec: int = 0
var _invincible_until_msec: int = 0
# ── 动作锁定（连段/投掷收招/蓄力）──
var _busy_until_msec: int = 0
var _max_charging: bool = false
var _max_charge_started_msec: int = 0
# ── 挑発冷却 ──
var _taunt_ready_msec: int = 0
# ── ショウダウン输入序列（X→X→Z）──
var _combo_step: int = 0
var _combo_until_msec: int = 0
# ── ショウダウン命中调度与取消窗口 ──
var _pending_hits: Array[Dictionary] = []
var _showdown_in_progress: bool = false
var _showdown_startup_until_msec: int = 0
# ── ウィルス活性化回血小数累加器 ──
var _virus_hp_accum: float = 0.0
# ── 投掷飞行中的目标（前投/背投的移动轨迹；落地才结算伤害）──
var _pending_throws: Array[Dictionary] = []
# ── 觉醒形态切换（赤姫 + 閻魔刀）──
var _awaken_form_active: bool = false
var _pre_awaken_slot: String = ""
# ── 技能短动作：角色本体贴图覆盖（挑発/ショウダウン/蓄力/投掷等）──
var _pose_mode: String = ""
var _pose_tex: Texture2D = null
var _pose_seq: Array[int] = []
var _pose_frame_ms: int = 100
var _pose_start_msec: int = 0
var _pose_until_msec: int = 0
var _grab_pose_shown: bool = false
# ── 地图根下的斩击/冲击波特效精灵 ──
var _fx_anims: Array[Dictionary] = []
var _fire_fx_toggle: int = 0


func _init(player: Node) -> void:
	_p = player


# ═══════════════════════════════════════
# 查询
# ═══════════════════════════════════════

func _now() -> int:
	return Time.get_ticks_msec()


func _char() -> CharacterData:
	return _p.current_character as CharacterData


func _state() -> PlayerState:
	return Players.get_state_for_entity(_p)


func is_sakuya() -> bool:
	var cd: CharacterData = _char()
	return cd != null and cd.character_id == "sakuya"


func is_grabbing() -> bool:
	return _grab_target != null


func is_max_charging() -> bool:
	return _max_charging


func is_invincible() -> bool:
	var now: int = _now()
	return now >= _invincible_from_msec and now < _invincible_until_msec


## 动作锁定：抓取/投掷、ショウダウン、マキシマム蓄力期间吞掉普通攻击/推击/换武器输入。
func is_busy() -> bool:
	return _grab_target != null or _max_charging or not _pending_hits.is_empty() \
		or not _pending_throws.is_empty() or _now() < _busy_until_msec


## 是否禁止移动：抓取拖行时允许边走边拖（false）；投掷飞行/连段/蓄力/收招期间禁止。
func locks_movement() -> bool:
	if _grab_target != null:
		return false
	return _max_charging or _showdown_in_progress or not _pending_hits.is_empty() \
		or not _pending_throws.is_empty() or _now() < _busy_until_msec


func get_exceed_charges() -> int:
	var st: PlayerState = _state()
	return st.sakuya_exceed_charges if st != null else 0


## 咲夜觉醒形态下的左手副武器（閻魔刀）；未在觉醒形态时返回 null。
func get_offhand_weapon() -> WeaponData:
	if not _awaken_form_active:
		return null
	var st: PlayerState = _state()
	if st != null and not st.awaken_form_active:
		return null
	var cd: CharacterData = _char()
	return cd.awaken_offhand_weapon if cd != null else null


# ═══════════════════════════════════════
# 每帧驱动
# ═══════════════════════════════════════

## allow_input：本机玩家才读 Input（远端联机实体只做时间推进）。
func update(delta: float, allow_input: bool) -> void:
	var now: int = _now()
	var cd: CharacterData = _char()
	# 觉醒形态切换：ウィルス活性化开/关时切换 赤姫 + 閻魔刀 / 还原 レッドクイーン
	_sync_awaken_form()
	# ウィルス活性化：每秒回复 HP（原作 15 帧 +1 HP；按角色数值适配）
	if cd != null and cd.awaken_type == "virus" and is_sakuya() and _p.is_awaken_active() \
			and not _p._is_dying and _p.current_hp > 0.0:
		_virus_hp_accum += cd.virus_hp_regen_per_sec * delta
		var whole: int = int(_virus_hp_accum)
		if whole > 0 and _p.current_hp < _p.max_hp:
			_virus_hp_accum -= float(whole)
			_p.current_hp = minf(_p.max_hp, _p.current_hp + float(whole))
			var st: PlayerState = _state()
			if st != null:
				st.current_hp = _p.current_hp
		elif _p.current_hp >= _p.max_hp:
			_virus_hp_accum = 0.0
	_update_pose(now)
	_update_throws(now)
	_update_fx(now)
	# 抓取中：目标钉在面前，等 Z/X 出招；超时/目标消失自动放开
	if _grab_target != null:
		if not is_instance_valid(_grab_target) or _grab_target.get("_is_dead") == true \
				or _grab_target.get("_is_dying") == true:
			_release_grab()
		else:
			var hold_pos: Vector2 = _p.global_position + _p.get_facing_vector() * 26.0
			_grab_target.global_position = hold_pos
			if _grab_target is CharacterBody2D:
				(_grab_target as CharacterBody2D).velocity = Vector2.ZERO
			## 站立抓取时摆出抓取姿态；拖行中恢复普通行走图（边走边拖）。
			if _p._moving or _p.velocity.length() > 10.0:
				_clear_grab_pose()
			elif _pose_mode == "":
				_show_grab_pose()
			if allow_input:
				if Input.is_action_just_pressed("确定键"):
					_throw_grab(true)
				elif Input.is_action_just_pressed("取消键"):
					_throw_grab(false)
			if _grab_target != null and _now() >= _grab_until_msec:
				_release_grab()
	elif _grab_pose_shown:
		_clear_grab_pose()
	# 调度命中（ショウダウン多段）
	var i: int = 0
	while i < _pending_hits.size():
		var h: Dictionary = _pending_hits[i]
		if now >= int(h.get("at", 0)):
			_pending_hits.remove_at(i)
			_run_scheduled_hit(h)
		else:
			i += 1
	if _showdown_in_progress and _pending_hits.is_empty() and now >= _invincible_until_msec:
		_showdown_in_progress = false


# ═══════════════════════════════════════
# 觉醒形态切换（赤姫 + 閻魔刀）
# ═══════════════════════════════════════

func _sync_awaken_form() -> void:
	var want: bool = is_sakuya() and not _p._is_dying and _p.is_awaken_active()
	if want == _awaken_form_active:
		return
	if want:
		var cd: CharacterData = _char()
		if cd == null or cd.awaken_main_weapon == null or cd.awaken_offhand_weapon == null:
			return
	_apply_awaken_form(want)


func _apply_awaken_form(active: bool) -> void:
	var st: PlayerState = _state()
	if st == null:
		return
	var cd: CharacterData = _char()
	_awaken_form_active = active
	if active:
		_pre_awaken_slot = st.active_weapon_slot
		st.awaken_form_active = true
		st.active_weapon_slot = "secondary"
		if _p.is_weapon_mode_active() and cd != null and cd.awaken_main_weapon != null:
			_p.rebind_weapon_after_equip(cd.awaken_main_weapon)
		print("[咲夜] ウィルス活性化：形态切换 → 赤姫 + 閻魔刀")
	else:
		if _pose_mode == "showdown" or _pose_mode == "charge":
			_clear_pose()
		_restore_awaken_state_flags()
		if _p.is_weapon_mode_active():
			var wd: WeaponData = st.get_active_weapon()
			if wd != null:
				_p.rebind_weapon_after_equip(wd)
		print("[咲夜] ウィルス活性化解除：形态还原 → レッドクイーン")
	if _p.sprite != null:
		_p._refresh_sprite()


## 只还原 PlayerState 上的形态标志与槽位（不碰状态机；切人/死亡清理用）。
func _restore_awaken_state_flags() -> void:
	var st: PlayerState = _state()
	if st != null and st.awaken_form_active:
		st.awaken_form_active = false
		if not _pre_awaken_slot.is_empty():
			st.active_weapon_slot = _pre_awaken_slot
	_awaken_form_active = false
	_pre_awaken_slot = ""


# ═══════════════════════════════════════
# 技能短动作（角色本体贴图覆盖）
# ═══════════════════════════════════════

func _set_pose(mode: String, tex: Texture2D, seq: Array[int], frame_ms: int, duration_ms: int) -> void:
	if tex == null or seq.is_empty():
		_clear_pose()
		return
	_pose_mode = mode
	_pose_tex = tex
	_pose_seq = seq.duplicate()
	_pose_frame_ms = maxi(1, frame_ms)
	_pose_start_msec = _now()
	_pose_until_msec = _pose_start_msec + maxi(1, duration_ms)
	_grab_pose_shown = false
	_update_pose(_now())


func _update_pose(now: int) -> void:
	if _pose_mode == "":
		return
	if now >= _pose_until_msec:
		_clear_pose()
		return
	var idx: int = int((now - _pose_start_msec) / _pose_frame_ms) % _pose_seq.size()
	_p.set_special_anim_override(_pose_tex, _pose_seq[idx])


func _clear_pose() -> void:
	if _pose_mode == "":
		return
	_pose_mode = ""
	_pose_tex = null
	_pose_seq.clear()
	if not _grab_pose_shown:
		_p.clear_special_anim_override()


func _show_grab_pose() -> void:
	if _grab_pose_shown or _pose_mode != "":
		return
	_p.set_special_anim_override(TEX_MELEE_SINGLE, 3)
	_grab_pose_shown = true


func _clear_grab_pose() -> void:
	if not _grab_pose_shown:
		return
	_grab_pose_shown = false
	if _pose_mode == "":
		_p.clear_special_anim_override()


# ═══════════════════════════════════════
# 技能演出特效（图集斩击 / 冲击波）
# ═══════════════════════════════════════

func _spawn_sheet_fx(sheet: Texture2D, sheet_cols: int, sheet_rows: int, row: int,
		cols: Array, col_ms: int, follow: bool, offset: Vector2 = Vector2.ZERO) -> void:
	if sheet == null or cols.is_empty():
		return
	var tree: SceneTree = _p.get_tree()
	if tree == null:
		return
	var map_root: Node = MAP_SCENE_QUERY.get_map_root(tree)
	if map_root == null:
		return
	var cw: int = int(sheet.get_width() / maxi(1, sheet_cols))
	var ch: int = int(sheet.get_height() / maxi(1, sheet_rows))
	var sp := Sprite2D.new()
	sp.texture = sheet
	sp.region_enabled = true
	sp.centered = true
	sp.z_index = 3
	sp.region_rect = Rect2(int(cols[0]) * cw, row * ch, cw, ch)
	sp.global_position = _p.global_position + Vector2(0, -16) + offset
	map_root.add_child(sp)
	_fx_anims.append({
		"node": sp, "cw": cw, "ch": ch, "row": row, "cols": cols.duplicate(),
		"col_ms": maxi(1, col_ms), "start": _now(), "follow": follow, "offset": offset,
	})


func _update_fx(now: int) -> void:
	var i: int = 0
	while i < _fx_anims.size():
		var a: Dictionary = _fx_anims[i]
		var node: Sprite2D = a.get("node") as Sprite2D
		if node == null or not is_instance_valid(node):
			_fx_anims.remove_at(i)
			continue
		var cols: Array = a.get("cols", [])
		var col_ms: int = int(a.get("col_ms", 100))
		var elapsed: int = now - int(a.get("start", now))
		var idx: int = mini(int(elapsed / col_ms), maxi(0, cols.size() - 1))
		var cw: int = int(a.get("cw", 1))
		var ch: int = int(a.get("ch", 1))
		node.region_rect = Rect2(int(cols[idx]) * cw, int(a.get("row", 0)) * ch, cw, ch)
		if bool(a.get("follow", true)) and is_instance_valid(_p):
			node.global_position = _p.global_position + Vector2(0, -16) + (a.get("offset", Vector2.ZERO) as Vector2)
		if elapsed >= col_ms * cols.size():
			node.queue_free()
			_fx_anims.remove_at(i)
		else:
			i += 1


func _clear_fx() -> void:
	for a: Dictionary in _fx_anims:
		var node: Sprite2D = a.get("node") as Sprite2D
		if node != null and is_instance_valid(node):
			node.queue_free()
	_fx_anims.clear()


func _spawn_max_bed_fx(dir: Vector2) -> void:
	var tree: SceneTree = _p.get_tree()
	if tree == null:
		return
	var map_root: Node = MAP_SCENE_QUERY.get_map_root(tree)
	if map_root == null:
		return
	var idx: int = clampi(_p._facing, 0, TEX_MAX_BED.size() - 1)
	var sp := Sprite2D.new()
	sp.texture = TEX_MAX_BED[idx]
	sp.centered = true
	sp.z_index = 2
	sp.global_position = _p.global_position + dir * 78.0 + Vector2(0, -10)
	map_root.add_child(sp)
	var tw := sp.create_tween()
	tw.set_parallel(true)
	tw.tween_property(sp, "scale", Vector2(1.1, 1.1), 0.18).from(Vector2(0.55, 0.55)) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tw.tween_property(sp, "modulate", Color(1, 1, 1, 0), 0.34).set_delay(0.06)
	tw.chain().tween_callback(sp.queue_free)


## イクシード炎斩命中/挥出时播放火焰斩击图集特效。
func play_fire_slash_fx() -> void:
	if not is_sakuya():
		return
	var sheet: Texture2D = TEX_FIRE_SLASH2 if (_fire_fx_toggle & 1) == 1 else TEX_FIRE_SLASH
	_fire_fx_toggle += 1
	_spawn_sheet_fx(sheet, 3, 4, _p._facing, [1, 2], 115, true, Vector2.ZERO)


## 受击时由 Player.take_damage 在最前调用：仅ショウダウン前摇中的受击会取消技能。
func on_incoming_hit() -> void:
	if _showdown_in_progress and _now() < _showdown_startup_until_msec:
		_showdown_in_progress = false
		_pending_hits.clear()
		_busy_until_msec = 0
		_invincible_from_msec = 0
		_invincible_until_msec = 0
		if _pose_mode == "showdown":
			_clear_pose()
		_clear_fx()
		print("[咲夜] ショウダウン被攻击打断（前摇取消）")


# ═══════════════════════════════════════
# デビルブリンガー（SA，TP0）
# ═══════════════════════════════════════

func start_devil_bringer(skill: SkillData) -> bool:
	if not is_sakuya() or skill == null:
		return false
	if _grab_target != null:
		return false
	var target: Node2D = _find_grab_target(skill.grab_range)
	if target == null:
		_play(SFX_WHIFF)
		print("[咲夜] デビルブリンガー：前方没有可抓取的目标")
		return false
	_grab_target = target
	_grab_skill = skill
	var now: int = _now()
	_grab_until_msec = now + int(skill.hold_seconds * 1000.0)
	# 抓取与投掷动作期间无敌（原作「投げ動作の最中は無敵」）
	_invincible_from_msec = now
	_invincible_until_msec = maxi(_invincible_until_msec, _grab_until_msec + 600)
	# 抓取期间玩家与目标之间关闭碰撞（否则拖行时目标挡在面前 → 朝目标方向走不动）
	_add_grab_exception(target)
	_play(SFX_GRAB)
	# 定住目标：source_is_explosive=true 跳过「小伤害不硬直」门槛；零伤害只给硬直
	if target.has_method("take_damage"):
		target.take_damage(0.0, 0.0, _p.get_facing_vector(), false, 0.0,
			skill.hold_seconds + 0.4, 0, 0, true)
	print("[咲夜] デビルブリンガー：抓住 %s（Z 前投 / X 背投）" % target.name)
	return true


func _find_grab_target(grab_range: float) -> Node2D:
	var facing: Vector2 = _p.get_facing_vector()
	var best: Node2D = null
	var best_dist: float = grab_range + 1.0
	for e: Node2D in _p.get_tree().get_nodes_in_group("enemy"):
		if not is_instance_valid(e) or e.get("_is_dead") == true or e.get("_is_dying") == true:
			continue
		if e.is_in_group("tank_enemies"):
			continue
		if not e.has_method("take_damage"):
			continue
		var to_e: Vector2 = e.global_position - _p.global_position
		var dist: float = to_e.length()
		if dist > grab_range or dist < 1.0:
			continue
		if to_e.normalized().dot(facing) < 0.15:
			continue
		if dist < best_dist:
			best_dist = dist
			best = e
	return best


## 投掷：松开抓取，目标沿抛物线飞到玩家前方/背后再落地结算伤害（有可见移动轨迹）。
func _throw_grab(front: bool) -> void:
	var skill: SkillData = _grab_skill
	var target: Node2D = _grab_target
	_grab_target = null
	_grab_skill = null
	_grab_until_msec = 0
	_clear_grab_pose()
	if skill == null:
		return
	var face_dir: Vector2 = _p.get_facing_vector()
	var travel_dir: Vector2 = face_dir if front else -face_dir
	var start_pos: Vector2 = target.global_position if is_instance_valid(target) \
		else _p.global_position + face_dir * 26.0
	var dist: float = THROW_DISTANCE_FRONT if front else THROW_DISTANCE_BACK
	var end_pos: Vector2 = _p.global_position + travel_dir * dist
	var mid: Vector2 = (start_pos + end_pos) * 0.5 + Vector2(0, -54.0) \
		+ face_dir.orthogonal() * (16.0 if front else -16.0)
	var now: int = _now()
	var duration: int = THROW_FLIGHT_FRONT_MSEC if front else THROW_FLIGHT_BACK_MSEC
	_pending_throws.append({
		"target": target,
		"skill": skill,
		"start": start_pos,
		"control": mid,
		"end": end_pos,
		"start_msec": now,
		"duration_msec": duration,
		"dir": travel_dir,
		"front": front,
	})
	_busy_until_msec = maxi(_busy_until_msec, now + duration + 220)
	_invincible_from_msec = now
	_invincible_until_msec = maxi(_invincible_until_msec, now + duration + 220)
	_play(SFX_THROW_B if randf() < 0.25 else SFX_THROW_A)
	_play(SFX_BLADE)
	_set_pose("throw", TEX_MELEE_SINGLE, [5, 6, 5], 120, duration)
	print("[咲夜] デビルブリンガー：%s投掷（飞行 %dms → %s）" % [
		"前方" if front else "背后", duration, end_pos.round()])


func _valid_target(raw: Variant) -> Node2D:
	if raw == null:
		return null
	if not is_instance_valid(raw):
		return null
	if raw is Node2D:
		return raw as Node2D
	return null


func _update_throws(now: int) -> void:
	var i: int = 0
	while i < _pending_throws.size():
		var t: Dictionary = _pending_throws[i]
		var target: Node2D = _valid_target(t.get("target"))
		var elapsed: int = now - int(t.get("start_msec", now))
		var dur: int = maxi(1, int(t.get("duration_msec", 1)))
		var k: float = clampf(float(elapsed) / float(dur), 0.0, 1.0)
		if target != null:
			var pos: Vector2 = _quadratic_bezier(
				t.get("start", Vector2.ZERO) as Vector2,
				t.get("control", Vector2.ZERO) as Vector2,
				t.get("end", Vector2.ZERO) as Vector2, k)
			target.global_position = pos
			if target is CharacterBody2D:
				(target as CharacterBody2D).velocity = Vector2.ZERO
			if k < 1.0:
				target.rotation = sin(k * PI) * (0.85 if bool(t.get("front", true)) else -0.85)
			else:
				target.rotation = 0.0
		if elapsed >= dur:
			_pending_throws.remove_at(i)
			_resolve_throw_impact(t)
		else:
			i += 1


func _quadratic_bezier(a: Vector2, c: Vector2, b: Vector2, t: float) -> Vector2:
	var u: float = 1.0 - t
	return a * (u * u) + c * (2.0 * u * t) + b * (t * t)


func _resolve_throw_impact(t: Dictionary) -> void:
	var skill: SkillData = t.get("skill") as SkillData
	if skill == null:
		return
	var target: Node2D = _valid_target(t.get("target"))
	if target != null:
		target.rotation = 0.0
		target.global_position = t.get("end", target.global_position) as Vector2
		_remove_grab_exception(target)
	var dir: Vector2 = t.get("dir", Vector2.RIGHT) as Vector2
	var center: Vector2 = t.get("end", _p.global_position) as Vector2
	var cd: CharacterData = _char()
	var base: float = float(cd.get_effective_attack()) if cd != null else 10.0
	var dmg: float = base * skill.throw_damage_mult
	var hit_count: int = 0
	for e: Node2D in _p.get_tree().get_nodes_in_group("enemy"):
		if not is_instance_valid(e) or e.get("_is_dead") == true or e.get("_is_dying") == true:
			continue
		if not e.has_method("take_damage"):
			continue
		if e.is_in_group("tank_enemies"):
			continue
		var to_e: Vector2 = e.global_position - center
		var is_target: bool = (e == target)
		if not is_target:
			if to_e.length() > skill.throw_radius:
				continue
			if to_e.length() > 1.0 and to_e.normalized().dot(dir) < -0.35:
				continue
		e.take_damage(dmg, skill.throw_knockback, dir, false, 0.3,
			skill.throw_stun, 0, 0)
		hit_count += 1
	_play(SFX_IMPACT)
	print("[咲夜] デビルブリンガー：%s投掷落地！命中 %d 个敌人（伤害 %.0f，推力 %.0f）" % [
		"前方" if bool(t.get("front", true)) else "背后", hit_count, dmg, skill.throw_knockback])


func _release_grab() -> void:
	if is_instance_valid(_grab_target):
		_remove_grab_exception(_grab_target)
	_grab_target = null
	_grab_skill = null
	_grab_until_msec = 0
	_clear_grab_pose()
	print("[咲夜] デビルブリンガー：放开了目标")


func _add_grab_exception(target: Node) -> void:
	if _p is PhysicsBody2D and target is PhysicsBody2D:
		(_p as PhysicsBody2D).add_collision_exception_with(target as PhysicsBody2D)


func _remove_grab_exception(target: Node) -> void:
	if _p is PhysicsBody2D and is_instance_valid(target) and target is PhysicsBody2D:
		(_p as PhysicsBody2D).remove_collision_exception_with(target as PhysicsBody2D)


# ═══════════════════════════════════════
# 挑発（举着武器 + 无辅助品，按辅助品键）
# ═══════════════════════════════════════

func try_taunt() -> bool:
	var cd: CharacterData = _char()
	if cd == null or not cd.taunt_enabled:
		return false
	var st: PlayerState = _state()
	if st == null:
		return false
	if st.support_item != null:
		return false
	if not _p.is_weapon_mode_active():
		return false
	var now: int = _now()
	if now < _taunt_ready_msec:
		return true
	if is_busy():
		return true
	_taunt_ready_msec = now + 500
	_play(SFX_TAUNT_B if randf() < 0.5 else SFX_TAUNT_A)
	## 挑発动作（原作 #446：咲夜セット挑発 idx 2→1→2→1，每帧 0.1s）
	_set_pose("taunt", TEX_TAUNT, [2, 1, 2, 1], 100, 400)
	_busy_until_msec = maxi(_busy_until_msec, now + 400)
	var count: int = 0
	for e: Node2D in _p.get_tree().get_nodes_in_group("enemy"):
		if not is_instance_valid(e) or e.get("_is_dead") == true or e.get("_is_dying") == true:
			continue
		if e.global_position.distance_to(_p.global_position) <= cd.taunt_radius:
			count += 1
	if count > 0:
		var gain: int = mini(count, cd.taunt_max_targets) * cd.taunt_tp_per_enemy
		_p.restore_tp(gain)
		print("[咲夜] 挑発：附近 %d 个敌人 → TP +%d" % [count, gain])
	else:
		print("[咲夜] 挑発：附近没有敌人，TP 未回复")
	return true


# ═══════════════════════════════════════
# イクシード（红后蓄力炎斩）
# ═══════════════════════════════════════

## 丢弃键（E）在举着レッドクイーン时改为蓄力：+1 层（上限 exceed_max_charges）。
## 返回 true = 已消费这次按键（不丢武器）。
func try_charge_exceed() -> bool:
	if not is_sakuya():
		return false
	if not _p.is_weapon_mode_active():
		return false
	var st: PlayerState = _state()
	var cd: CharacterData = _char()
	if st == null or cd == null:
		return false
	## 以「当前正举着的武器」为准（状态直接读 `_weapon_data`；未举武器时回退当前槽位武器）。
	var wd: WeaponData = _p._weapon_data as WeaponData
	if wd == null:
		wd = st.get_active_weapon()
	if wd == null or (wd.item_id != "red_queen" and wd.item_id != "red_princess"):
		return false
	if st.sakuya_exceed_charges >= cd.exceed_max_charges:
		_play(SFX_WHIFF)
		print("[咲夜] イクシード：已满 %d 层" % cd.exceed_max_charges)
		return true
	st.sakuya_exceed_charges += 1
	_play(SFX_FIRE_CHARGE)
	print("[咲夜] イクシード蓄力：%d / %d（下一次红后斩击附带炎属性强化）" % [
		st.sakuya_exceed_charges, cd.exceed_max_charges])
	return true


## 消耗 1 层蓄力。返回是否消耗成功（成功=本次斩击应变成炎属性强化斩）。
func consume_exceed_charge() -> bool:
	if not is_sakuya():
		return false
	var st: PlayerState = _state()
	if st == null or st.sakuya_exceed_charges <= 0:
		return false
	st.sakuya_exceed_charges -= 1
	_play(SFX_FIRE_SLASH)
	return true


# ═══════════════════════════════════════
# 伤害积攒 TP（原作 #4：输出累计 50 攻击力 → TP +1）
# ═══════════════════════════════════════

func on_damage_dealt(amount: float) -> void:
	if not is_sakuya() or amount <= 0.0:
		return
	var cd: CharacterData = _char()
	var st: PlayerState = _state()
	if cd == null or st == null or cd.tp_gain_damage_threshold <= 0.0:
		return
	# ウィルス活性化中/ショウダウン中は TP 回復なし（原作 #4 条件 1295/1647）
	if cd.awaken_type == "virus" and _p.is_awaken_active():
		return
	if _showdown_in_progress:
		return
	st.sakuya_tp_damage_accum += amount
	while st.sakuya_tp_damage_accum >= cd.tp_gain_damage_threshold:
		st.sakuya_tp_damage_accum -= cd.tp_gain_damage_threshold
		_p.restore_tp(1)


# ═══════════════════════════════════════
# ショウダウン（ウィルス活性化中：X→X→Z）
# ═══════════════════════════════════════

func _can_showdown() -> bool:
	if not is_sakuya() or is_busy():
		return false
	var cd: CharacterData = _char()
	if cd == null or cd.awaken_type != "virus" or not _p.is_awaken_active():
		return false
	if not _p.is_weapon_mode_active():
		return false
	var st: PlayerState = _state()
	if st == null:
		return false
	var wd: WeaponData = _p._weapon_data as WeaponData
	if wd == null:
		wd = st.get_active_weapon()
	return wd != null and not wd.is_ranged


## 推击键（对应原作 X）：记录前两段。返回 true = 已作为连段输入消费（不要执行推击）。
func try_showdown_shove() -> bool:
	if not _can_showdown():
		return false
	if _max_charging:
		_max_charging = false
	var now: int = _now()
	if now <= _combo_until_msec and _combo_step >= 1:
		_combo_step = mini(_combo_step + 1, 2)
	else:
		_combo_step = 1
	_combo_until_msec = now + 1500
	_play(SFX_BLADE)
	print("[咲夜] ショウダウン 蓄势 %d/2（推击→推击→确定键）" % _combo_step)
	return true


## 确定键（对应原作 Z）收尾。返回 true = 已发动ショウダウン（不要走普通攻击）。
func try_showdown_finish() -> bool:
	if not _can_showdown():
		_combo_step = 0
		_combo_until_msec = 0
		return false
	var now: int = _now()
	if now <= _combo_until_msec and _combo_step >= 2:
		_combo_step = 0
		_combo_until_msec = 0
		_start_showdown()
		return true
	_combo_step = 0
	_combo_until_msec = 0
	return false


func _start_showdown() -> void:
	var cd: CharacterData = _char()
	if cd == null:
		return
	var now: int = _now()
	var dir: Vector2 = _p.get_facing_vector()
	var fire: bool = consume_exceed_charge()
	var base: float = float(cd.get_effective_attack()) * maxf(1.0, cd.virus_melee_mult)
	var mults: Array[float] = [1.2, 1.2, 1.5, 1.5, 1.8, 2.5]
	_showdown_in_progress = true
	_showdown_startup_until_msec = now + SHOWDOWN_STARTUP_MSEC
	_invincible_from_msec = now + SHOWDOWN_STARTUP_MSEC
	_invincible_until_msec = now + SHOWDOWN_STARTUP_MSEC + SHOWDOWN_TOTAL_MSEC
	_busy_until_msec = _invincible_until_msec
	_pending_hits.clear()
	## 演出：双持姿态（咲夜セット近接武器B idx 6→7→3…）+ 4×4 斩击图集（炎剑强化时换炎剑版）
	_set_pose("showdown", TEX_MELEE_DUAL, [6, 7, 7, 3, 3, 0], 140,
		SHOWDOWN_STARTUP_MSEC + SHOWDOWN_TOTAL_MSEC)
	_spawn_sheet_fx(TEX_SHOWDOWN_FIRE if fire else TEX_SHOWDOWN_SWORD, 4, 4, _p._facing,
		[0, 0, 1, 1, 2, 2, 3, 3], 135, true, Vector2.ZERO)
	for i: int in SHOWDOWN_HIT_COUNT:
		var at: int = now + SHOWDOWN_STARTUP_MSEC + i * SHOWDOWN_HIT_INTERVAL_MSEC
		var is_last: bool = i == SHOWDOWN_HIT_COUNT - 1
		var dmg: float = base * mults[i % mults.size()] * (1.5 if fire else 1.0)
		_pending_hits.append({
			"at": at,
			"damage": dmg,
			"dir": dir,
			"radius": SHOWDOWN_RADIUS,
			"dot": 0.05,
			"knockback": 460.0 if is_last else (120.0 if i >= 3 else 0.0),
			"kb_stun": 0.45 if is_last else 0.15,
			"stun": 0.5,
			"element": WeaponData.Element.FIRE if fire else WeaponData.Element.NONE,
			"label": "ショウダウン %d段目" % (i + 1),
			"sound": SFX_SHOWDOWN_A if i == 0 else (SFX_SHOWDOWN_B if i == 3 else null),
		})
	_play(SFX_EXCEED)
	print("[咲夜] ショウダウン発動！%d 段連撃（前摇 %dms 可被打断，之后无敌 %dms%s）" % [
		SHOWDOWN_HIT_COUNT, SHOWDOWN_STARTUP_MSEC, SHOWDOWN_TOTAL_MSEC,
		"，炎剑强化" if fire else ""])


# ═══════════════════════════════════════
# マキシマムベッド（ウィルス活性化中、长按确定键蓄力后放开）
# ═══════════════════════════════════════

func can_maximum(wd: WeaponData) -> bool:
	if not is_sakuya() or wd == null or wd.is_ranged:
		return false
	if is_busy() and not _max_charging:
		return false
	var cd: CharacterData = _char()
	if cd == null or cd.awaken_type != "virus" or not _p.is_awaken_active():
		return false
	return true


func begin_maximum() -> void:
	if _max_charging:
		return
	_max_charging = true
	_max_charge_started_msec = _now()
	_play(SFX_BATTO)
	## 原作蓄力姿态：咲夜セット近接武器 idx=3
	_set_pose("charge", TEX_MELEE_SINGLE, [3], 500, 600000)
	print("[咲夜] マキシマムベッド：蓄力开始（0.5 / 1.0 / 1.5 秒三段）")


func cancel_maximum() -> void:
	if not _max_charging:
		return
	_max_charging = false
	_max_charge_started_msec = 0
	if _pose_mode == "charge":
		_clear_pose()


## 松开确定键：蓄力足够则放冲击波并返回 true；蓄力不足（轻点）返回 false，
## 由调用方回退为普通攻击（本作只有一个攻击键，轻点不能变成没反应）。
func release_maximum() -> bool:
	if not _max_charging:
		return false
	var held: int = _now() - _max_charge_started_msec
	_max_charging = false
	_max_charge_started_msec = 0
	if _pose_mode == "charge":
		_clear_pose()
	var tier: int = 0
	for i: int in MAXIMUM_TIER_MSEC.size():
		if held >= MAXIMUM_TIER_MSEC[i]:
			tier = i + 1
	if tier <= 0:
		print("[咲夜] マキシマムベッド：蓄力不足，回退普通攻击")
		return false
	var st: PlayerState = _state()
	if st == null or st.current_tp < MAXIMUM_TP_COST:
		print("[咲夜] マキシマムベッド：TP 不足（需要 %d）" % MAXIMUM_TP_COST)
		_play(SFX_WHIFF)
		return true
	st.change_tp(-MAXIMUM_TP_COST)
	var cd: CharacterData = _char()
	var dir: Vector2 = _p.get_facing_vector()
	var base: float = float(cd.get_effective_attack()) * maxf(1.0, cd.virus_melee_mult)
	var mults: Array[float] = [2.0, 3.0, 4.5]
	var kb: Array[float] = [520.0, 620.0, 720.0]
	var stuns: Array[float] = [0.8, 1.0, 1.2]
	var dmg: float = base * mults[tier - 1]
	var now: int = _now()
	_play(SFX_BATTO)
	_play(SFX_BLADE)
	## 原作マキシマムベッド方向图（1=下/2=左/3=右/4=上）冲击波表现
	_spawn_max_bed_fx(dir)
	var hit_count: int = 0
	var origin: Vector2 = _p.global_position + dir * 40.0
	for e: Node2D in _p.get_tree().get_nodes_in_group("enemy"):
		if not is_instance_valid(e) or e.get("_is_dead") == true or e.get("_is_dying") == true:
			continue
		if not e.has_method("take_damage"):
			continue
		var to_e: Vector2 = e.global_position - origin
		if to_e.length() > MAXIMUM_RADIUS:
			continue
		if to_e.length() > 1.0 and to_e.normalized().dot(dir) < 0.15:
			continue
		e.take_damage(dmg, kb[tier - 1], dir, false, 0.35, stuns[tier - 1], 0, WeaponData.Element.NONE)
		hit_count += 1
	_busy_until_msec = maxi(_busy_until_msec, now + 350)
	print("[咲夜] マキシマムベッド %d段（蓄力 %.2fs）：命中 %d 个敌人（伤害 %.0f，TP -%d）" % [
		tier, float(held) / 1000.0, hit_count, dmg, MAXIMUM_TP_COST])
	return true


# ═══════════════════════════════════════
# 调度命中 / 清理
# ═══════════════════════════════════════

func _run_scheduled_hit(h: Dictionary) -> void:
	var dir: Vector2 = h.get("dir", _p.get_facing_vector())
	var origin: Vector2 = _p.global_position + dir * 32.0
	var radius: float = float(h.get("radius", 100.0))
	var min_dot: float = float(h.get("dot", 0.0))
	var element: int = int(h.get("element", 0))
	var dmg: float = float(h.get("damage", 0.0))
	var kb: float = float(h.get("knockback", 0.0))
	var kb_stun: float = float(h.get("kb_stun", 0.0))
	var stun: float = float(h.get("stun", 0.0))
	var count: int = 0
	for e: Node2D in _p.get_tree().get_nodes_in_group("enemy"):
		if not is_instance_valid(e) or e.get("_is_dead") == true or e.get("_is_dying") == true:
			continue
		if not e.has_method("take_damage"):
			continue
		var to_e: Vector2 = e.global_position - origin
		if to_e.length() > radius:
			continue
		if to_e.length() > 1.0 and to_e.normalized().dot(dir) < min_dot:
			continue
		e.take_damage(dmg, kb, dir, false, kb_stun, stun, 0, element)
		count += 1
	var snd: AudioStream = h.get("sound", null)
	if snd != null:
		_play(snd)
	print("[咲夜] %s：命中 %d 个敌人（伤害 %.0f%s）" % [
		String(h.get("label", "攻击")), count, dmg,
		"，炎" if element == WeaponData.Element.FIRE else ""])


## 角色切换 / 死亡 / 复活时清掉所有临时状态（不丢 PlayerState 里的蓄力层数）。
func reset_transient() -> void:
	if is_instance_valid(_grab_target):
		_remove_grab_exception(_grab_target)
	for t: Dictionary in _pending_throws:
		var target: Node2D = _valid_target(t.get("target"))
		if target != null:
			target.rotation = 0.0
			_remove_grab_exception(target)
	_pending_throws.clear()
	_grab_target = null
	_grab_skill = null
	_grab_until_msec = 0
	_invincible_from_msec = 0
	_invincible_until_msec = 0
	_busy_until_msec = 0
	_max_charging = false
	_max_charge_started_msec = 0
	_combo_step = 0
	_combo_until_msec = 0
	_pending_hits.clear()
	_showdown_in_progress = false
	_showdown_startup_until_msec = 0
	_virus_hp_accum = 0.0
	_clear_pose()
	_grab_pose_shown = false
	_clear_fx()
	_restore_awaken_state_flags()


# ═══════════════════════════════════════
# 二刀流 / 格斗倍率
# ═══════════════════════════════════════

## 近战伤害倍率：
##   · ウィルス活性化中：× virus_melee_mult（原作 #4：格斗攻击力 ×3）
##   · 二刀流：装备打刀时与固定レッドクイーン协战，× dual_blade_damage_mult
func get_melee_damage_mult(wd: WeaponData) -> float:
	if not is_sakuya() or wd == null:
		return 1.0
	var cd: CharacterData = _char()
	if cd == null:
		return 1.0
	var mult: float = 1.0
	if cd.awaken_type == "virus" and _p.is_awaken_active():
		mult *= cd.virus_melee_mult
	if wd.item_id == "uchigatana":
		mult *= cd.dual_blade_damage_mult
	return mult


func _play(stream: AudioStream) -> void:
	if stream == null or _p == null:
		return
	var tree: SceneTree = _p.get_tree()
	if tree == null:
		return
	Global.play_sfx_managed(stream, MAP_SCENE_QUERY.get_map_root(tree))
