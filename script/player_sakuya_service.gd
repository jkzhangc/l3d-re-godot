extends RefCounted

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")
const SHOWDOWN_CONFIG := preload("res://script/showdown_config.gd")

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
const SFX_WIND := preload("res://sound/風10.ogg")
const SFX_BATTO := preload("res://sound/抜刀.ogg")
const SFX_WHIFF := preload("res://sound/回避2.ogg")
const SFX_IMPACT := preload("res://sound/大地5.ogg")
const VX_ANIM_SPRITE := preload("res://script/vx_anim_sprite.gd")
const ELEMENT_FX := preload("res://script/element_fx.gd")
const ACHIEVEMENTS := preload("res://script/achievements.gd")

## 技能动作/表现贴图（角色行走图与武器攻击图集）。
const TEX_TAUNT := preload("res://art/Characters/咲夜セット挑発.png")
const TEX_MELEE_SINGLE := preload("res://art/Characters/咲夜セット近接武器.png")
const TEX_MELEE_DUAL := preload("res://art/Characters/咲夜セット近接武器B.png")
## 红后 / 赤姫 三连斩图集（#446：段1 赤姫、段2 赤姫左、段3 赤姫ショウダウン；炎强化用对应炎图）
const TEX_SLASH_BASE1 := preload("res://art/WeaponAttack/赤姫/赤姫_attack1.png")
const TEX_SLASH_BASE2 := preload("res://art/WeaponAttack/赤姫左/赤姫左_attack1.png")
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

## ショウダウン（搓招连段）：时序 / 判定 / 逐段倍率全部读当前武器的 `WeaponData.showdown`
## （SHOWDOWN_CONFIG，物品编辑器「搓招连段」可微调并预览；默认值 = 原作换算：
##  前摇 800ms（#449 蓄力 4+4 段 WAIT 0.1，普通形态可被受击取消、觉醒中不取消）、
##  动作序列 6 步 × 140ms、后摇 600ms、前 5 段基数 60、末段 120（对照赤姫一段 30 → ×2.0 / ×4.0）、半径 122px）。
## 时序规则：前摇期间不播放动作序列与图集；动作序列逐帧播完一遍后，后摇期间保持最后一帧；
## 命中时刻 = 前摇 + 命中帧步号 × 单帧时长；整段总时长 = 前摇 + 步数×单帧时长 + 后摇（自动计算）。
const SHOWDOWN_DEFAULT_STARTUP_MSEC: int = 800
const SHOWDOWN_DEFAULT_RECOVERY_MSEC: int = 600
const SHOWDOWN_DEFAULT_FRAME_MSEC: int = 140
const SHOWDOWN_DEFAULT_RADIUS: float = 122.0
## 原作 #446：MAXBED 666 = 25/50/100，对照赤姫连段一段 30 的比值（觉醒 ×3 另乘）。
const MAXIMUM_BASE_RATIO: Array[float] = [25.0 / 30.0, 50.0 / 30.0, 100.0 / 30.0]
## デビルブリンガー投掷轨迹：前投/背投飞行时间与落点距离。
const THROW_FLIGHT_FRONT_MSEC: int = 280
const THROW_FLIGHT_BACK_MSEC: int = 330
const THROW_DISTANCE_FRONT: float = 92.0
const THROW_DISTANCE_BACK: float = 82.0
## マキシマムベッド：长按分 3 段（秒）。原作扣 5 TP 的代码被 GOTO L16 跳过 → 实际不耗 TP。
const MAXIMUM_TIER_MSEC: Array[int] = [500, 1000, 1500]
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
# ── ショウダウン（连段第二段结束前按推击 → 第二段结束后直接发动）──
## 已预约：在武器连段第 2 段动作结束前按下推击键；第 2 段结束时由 update() 直接发动。
var _showdown_buffered: bool = false
## Host 联机广播用：已发动但还没通知 NetworkWorld 广播表现。
var _showdown_started_unannounced: bool = false
## 专属近战连段（数据驱动：WeaponData.melee_combo_stages）
var _slash_stage: int = 0          ## 当前段（1 起，兼容旧测试/日志）
var _combo_index: int = -1         ## 当前段下标（0 起；-1 = 未在连段中）
var _combo_weapon: WeaponData = null  ## 当前连段所属武器（换武器自动从第 1 段开始）
var _combo_expire_msec: int = 0    ## 连段保持截止时间（超时下一次从第 1 段开始）
var _combo_ready_msec: int = 0     ## 当前段动作结束时间（可接下一段的最早时间）
var _last_combo_cast: Dictionary = {}  ## 最近一次施放的连段 {weapon_id, stage, fire}（联机广播）
## マキシマムベッド 剑气波（飞行判定 + 视觉）
var _max_bed_waves: Array[Dictionary] = []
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
## 逐帧纹理覆盖（与 _pose_seq 同下标；空 = 全程用 _pose_tex）。
var _pose_texs: Array = []
var _pose_frame_ms: int = 100
var _pose_loop: bool = true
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


## 原作 #446：MAXBED 蓄力值（每 0.1s +10，上限 150；未在蓄力时 0）。HUD 图标按档位 50/100/150 换 1/2/3。
func get_max_charge_value() -> int:
	if not _max_charging:
		return 0
	var v: int = int((_now() - _max_charge_started_msec) / 100) * 10
	return clampi(v, 0, 150)


func is_invincible() -> bool:
	var now: int = _now()
	return now >= _invincible_from_msec and now < _invincible_until_msec


## 动作锁定：抓取/投掷、ショウダウン、マキシマム蓄力期间吞掉普通攻击/推击/换武器输入。
func is_busy() -> bool:
	return _grab_target != null or _max_charging or not _pending_hits.is_empty() \
		or not _pending_throws.is_empty() or _now() < _busy_until_msec


## 是否禁止移动：抓取拖行时允许边走边拖（false）；投掷飞行/蓄力/收招期间禁止。
## 专属近战连段（レッドクイーン / 赤姫 多段斩）允许边走边挥，不锁移动（2026-12-31 用户需求）。
func locks_movement() -> bool:
	if _grab_target != null:
		return false
	if _max_charging or _showdown_in_progress or not _pending_throws.is_empty():
		return true
	if _combo_index >= 0 and _now() < _combo_ready_msec:
		return false
	return not _pending_hits.is_empty() or _now() < _busy_until_msec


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
	_update_max_beds(now)
	_update_showdown_buffer(now)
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
		## 字典驱动的斬击图集在收招结束时统一清掉。
		_clear_fx()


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
		## 2026-12-31 用户定稿：觉醒形态不固定给第一格或第二格 —
		## 按「当前举起的武器所在格」举对应格的觉醒武器；没举武器时发动 → 默认举起第一格（閻魔刀マキシマム）。
		var slot: String = st.active_weapon_slot
		if slot != "primary" and slot != "secondary":
			slot = "primary"
		st.active_weapon_slot = slot
		if _p.is_weapon_mode_active():
			var wd: WeaponData = st.get_active_weapon()
			if wd != null:
				_p.rebind_weapon_after_equip(wd)
		else:
			st.active_weapon_slot = "primary"
			_p.sakuya_form_auto_raise("primary")
		print("[咲夜] ウィルス活性化：形态切换 → 第一格 閻魔刀マキシマム / 第二格 レッドクイーンW（当前格 %s）" % [st.active_weapon_slot])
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


## 只还原 PlayerState 上的形态标志（不碰状态机；切人/死亡清理用）。
## 不恢复进入觉醒前的槽位：现在槽位由玩家（数字键/放下武器）决定，觉醒/解除都不该偷偷改槽。
func _restore_awaken_state_flags() -> void:
	var st: PlayerState = _state()
	if st != null and st.awaken_form_active:
		st.awaken_form_active = false
	_awaken_form_active = false
	_pre_awaken_slot = ""


# ═══════════════════════════════════════
# 技能短动作（角色本体贴图覆盖）
# ═══════════════════════════════════════

## loop=false：序列播完停在最后一帧直到 duration 结束（挥砍动作不该循环播放）。
## delay_msec > 0：延迟到 delay_msec 后开始播放；延迟期间不覆盖角色显示（如ショウダウン前摇）。
## duration_ms 从调用时刻起算（含延迟段），到点后恢复普通显示。
func _set_pose(mode: String, tex: Texture2D, seq: Array[int], frame_ms: int, duration_ms: int,
		loop: bool = true, frame_textures: Array = [], delay_msec: int = 0) -> void:
	if (tex == null and frame_textures.is_empty()) or seq.is_empty():
		_clear_pose()
		return
	var t0: int = _now()
	_pose_mode = mode
	_pose_tex = tex
	_pose_seq = seq.duplicate()
	_pose_texs = frame_textures.duplicate()
	_pose_frame_ms = maxi(1, frame_ms)
	_pose_loop = loop
	_pose_start_msec = t0 + maxi(0, delay_msec)
	_pose_until_msec = maxi(t0 + maxi(1, duration_ms), _pose_start_msec + 1)
	_grab_pose_shown = false
	if t0 < _pose_start_msec:
		## 延迟段：不播放序列（也不沿用上一段动作覆盖），角色保持普通显示。
		if not _grab_pose_shown:
			_p.clear_special_anim_override()
	else:
		_update_pose(t0)


func _update_pose(now: int) -> void:
	if _pose_mode == "":
		return
	if now >= _pose_until_msec:
		_clear_pose()
		return
	if now < _pose_start_msec:
		## 延迟段（前摇）：还没开始播放动作序列，保持普通显示。
		return
	var idx: int = int((now - _pose_start_msec) / _pose_frame_ms)
	if _pose_loop:
		idx %= _pose_seq.size()
	else:
		idx = mini(idx, _pose_seq.size() - 1)
	var tex: Texture2D = _pose_tex
	if idx < _pose_texs.size() and _pose_texs[idx] is Texture2D and (_pose_texs[idx] as Texture2D) != null:
		tex = _pose_texs[idx] as Texture2D
	_p.set_special_anim_override(tex, _pose_seq[idx])


func _clear_pose() -> void:
	if _pose_mode == "":
		return
	_pose_mode = ""
	_pose_tex = null
	_pose_seq.clear()
	_pose_texs.clear()
	_pose_loop = true
	if not _grab_pose_shown:
		_p.clear_special_anim_override()


func _show_grab_pose() -> void:
	if _grab_pose_shown or _pose_mode != "":
		return
	var cd: CharacterData = _char()
	var gtex: Texture2D = TEX_MELEE_SINGLE
	if cd != null and cd.sakuya_grab_pose_texture != null:
		gtex = cd.sakuya_grab_pose_texture
	_p.set_special_anim_override(gtex, 3)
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

## 内置定时图集特效（仅内部用：イクシード炎斩等自带 2 帧图集，不是可配置数据）。
func _spawn_timed_sheet_fx(sheet: Texture2D, sheet_cols: int, sheet_rows: int, row: int,
		cols: Array, col_ms: int, loop: bool = false, offset: Vector2 = Vector2.ZERO) -> void:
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
		"mode": "timed", "node": sp, "cw": cw, "ch": ch, "row": row, "cols": cols.duplicate(),
		"col_ms": maxi(1, col_ms), "start": _now(), "follow": true, "offset": offset,
		"frame_offsets": [], "loop": loop, "delay": 0, "ttl": 0,
	})


## 字典驱动斩击图集：图集列只按「角色动作步号 → 图集列号（seq_cols）」走，没有帧时长/延迟/持续配置。
## 存活跟随角色动作时间轴（char_step_info：start/frame_msec/count/loop），直到 ttl_msec 到点或 _clear_fx；
## appear_at_msec = 到点前隐藏（如连段第 i 段的命中时刻），不是表里的延迟配置。
func _spawn_dict_sheet_fx(sheet: Texture2D, sheet_cols: int, sheet_rows: int, row: int,
		seq_cols: Dictionary, offset: Vector2, frame_offsets: Array,
		char_step_info: Dictionary, ttl_msec: int = 0, appear_at_msec: int = 0) -> void:
	if sheet == null:
		return
	var tree: SceneTree = _p.get_tree()
	if tree == null:
		return
	var map_root: Node = MAP_SCENE_QUERY.get_map_root(tree)
	if map_root == null:
		return
	var cw: int = int(sheet.get_width() / maxi(1, sheet_cols))
	var ch: int = int(sheet.get_height() / maxi(1, sheet_rows))
	var first_off: Vector2 = offset
	if not frame_offsets.is_empty() and frame_offsets[0] is Vector2:
		first_off = frame_offsets[0] as Vector2
	var sp := Sprite2D.new()
	sp.texture = sheet
	sp.region_enabled = true
	sp.centered = true
	sp.z_index = 3
	sp.region_rect = Rect2(0, row * ch, cw, ch)
	sp.global_position = _p.global_position + Vector2(0, -16) + first_off
	map_root.add_child(sp)
	var anim: Dictionary = {
		"mode": "dict", "node": sp, "cw": cw, "ch": ch, "row": row,
		"sheet_cols": maxi(1, sheet_cols),
		"seq_cols": seq_cols.duplicate() if not seq_cols.is_empty() else {},
		"char_step": char_step_info.duplicate() if not char_step_info.is_empty() else {},
		"offset": offset, "frame_offsets": frame_offsets.duplicate(),
		"follow": true, "start": _now(), "ttl": maxi(0, ttl_msec),
		"appear": maxi(0, appear_at_msec),
	}
	_fx_anims.append(anim)
	_update_dict_fx(anim, sp, _now())


## 字典驱动图集逐帧：按角色动作步号取列（seq_cols 空 → 按步号顺序；缺键 → 隐藏），应用逐步偏移。
func _update_dict_fx(a: Dictionary, node: Sprite2D, now: int) -> void:
	if now < int(a.get("appear", 0)):
		if node.visible:
			node.visible = false
		return
	var info: Dictionary = a.get("char_step", {}) if a.get("char_step") is Dictionary else {}
	var step_i: int = 0
	var holding: bool = false
	if not info.is_empty():
		var p_el: int = now - int(info.get("start", now))
		var fm: int = maxi(1, int(info.get("frame_msec", 140)))
		var cnt: int = maxi(1, int(info.get("count", 1)))
		step_i = maxi(0, int(p_el / fm))
		if bool(info.get("loop", true)):
			step_i %= cnt
		else:
			## 不循环：序列播完后（后摇）保持最后一帧。
			if step_i >= cnt:
				holding = true
			step_i = mini(step_i, cnt - 1)
	var seq_cols: Dictionary = a.get("seq_cols", {}) if a.get("seq_cols") is Dictionary else {}
	var max_col: int = maxi(0, int(a.get("sheet_cols", 1)) - 1)
	var col_i: int = -1
	if seq_cols.is_empty():
		col_i = clampi(step_i, 0, max_col)
	elif seq_cols.has(step_i):
		col_i = clampi(int(seq_cols[step_i]), 0, max_col)
	elif holding:
		## 后摇保持最后一帧：末步在列映射里缺键时，回退到 <= 当前步最后一个有映射的步。
		var found_step: int = -1
		for k: Variant in seq_cols.keys():
			var ki: int = int(k)
			if ki <= step_i and ki > found_step:
				found_step = ki
		if found_step >= 0:
			col_i = clampi(int(seq_cols[found_step]), 0, max_col)
	if col_i < 0:
		if node.visible:
			node.visible = false
		return
	var cw: int = int(a.get("cw", 1))
	var ch: int = int(a.get("ch", 1))
	node.visible = true
	node.region_rect = Rect2(col_i * cw, int(a.get("row", 0)) * ch, cw, ch)
	if bool(a.get("follow", true)) and is_instance_valid(_p):
		var foff: Vector2 = a.get("offset", Vector2.ZERO) as Vector2
		var fo: Array = a.get("frame_offsets", [])
		if step_i >= 0 and step_i < fo.size() and fo[step_i] is Vector2:
			foff = fo[step_i] as Vector2
		node.global_position = _p.global_position + Vector2(0, -16) + foff


func _update_fx(now: int) -> void:
	var i: int = 0
	while i < _fx_anims.size():
		var a: Dictionary = _fx_anims[i]
		var node: Sprite2D = a.get("node") as Sprite2D
		if node == null or not is_instance_valid(node):
			_fx_anims.remove_at(i)
			continue
		var elapsed: int = now - int(a.get("start", now))
		var ttl: int = int(a.get("ttl", 0))
		if str(a.get("mode", "timed")) == "dict":
			_update_dict_fx(a, node, now)
			if ttl > 0 and elapsed >= ttl:
				node.queue_free()
				_fx_anims.remove_at(i)
				continue
			i += 1
			continue
		var cols: Array = a.get("cols", [])
		var col_ms: int = int(a.get("col_ms", 100))
		var idx: int = mini(int(elapsed / col_ms), maxi(0, cols.size() - 1))
		if bool(a.get("loop", false)) and not cols.is_empty():
			idx = int(elapsed / col_ms) % cols.size()
		var cw: int = int(a.get("cw", 1))
		var ch: int = int(a.get("ch", 1))
		var col_i: int = int(cols[idx]) if not cols.is_empty() else 0
		node.region_rect = Rect2(col_i * cw, int(a.get("row", 0)) * ch, cw, ch)
		if bool(a.get("follow", true)) and is_instance_valid(_p):
			var foff: Vector2 = a.get("offset", Vector2.ZERO) as Vector2
			var fo: Array = a.get("frame_offsets", [])
			if idx >= 0 and idx < fo.size() and fo[idx] is Vector2:
				foff = fo[idx] as Vector2
			node.global_position = _p.global_position + Vector2(0, -16) + foff
		var expired_by_ttl: bool = ttl > 0 and elapsed >= ttl
		var expired_by_frames: bool = not bool(a.get("loop", false)) and elapsed >= col_ms * cols.size()
		if expired_by_ttl or expired_by_frames:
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


## 依当前朝向取マキシマムベッド 图：CharacterData.sakuya_max_bed_textures 按 FaceDir 顺序
## [下, 左, 右, 上] 配置；留空回退内置图（原作 图1=上∩ / 2=右") / 3=下∪ / 4=左(，
## 本作 FaceDir 为 DOWN=0/LEFT=1/RIGHT=2/UP=3 → 索引依次为 3/4/2/1）。
func _max_bed_texture_for_facing(cd: CharacterData) -> Texture2D:
	var fidx: int = clampi(_p._facing, 0, 3)
	if cd != null and cd.sakuya_max_bed_textures.size() >= 4:
		var t: Texture2D = cd.sakuya_max_bed_textures[fidx]
		if t != null:
			return t
	const WAKE_DIR_TO_TEX: Array[int] = [2, 3, 1, 0]
	return TEX_MAX_BED[WAKE_DIR_TO_TEX[fidx]]


## イクシード炎斩命中/挥出时播放火焰斩击图集特效。
func play_fire_slash_fx() -> void:
	if not is_sakuya():
		return
	var sheet: Texture2D = TEX_FIRE_SLASH2 if (_fire_fx_toggle & 1) == 1 else TEX_FIRE_SLASH
	_fire_fx_toggle += 1
	_spawn_timed_sheet_fx(sheet, 3, 4, _p._facing, [1, 2], 115, false, Vector2.ZERO)


## 受击时由 Player.take_damage 在最前调用：仅ショウダウン前摇中的受击会取消技能。
func on_incoming_hit() -> void:
	## 原作 #449：蓄力中「1295 OFF 且受击标记 1539 ON」才取消 —— 觉醒中不可被打断。
	if _p.is_awaken_active():
		return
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
	## 原作投掷/连摔是 咲夜_投げ + 風10，没有剣3（之前误播剑音）。
	_play(SFX_WIND)
	var tcd: CharacterData = _char()
	var ttex: Texture2D = TEX_MELEE_SINGLE
	if tcd != null and tcd.sakuya_throw_pose_texture != null:
		ttex = tcd.sakuya_throw_pose_texture
	_set_pose("throw", ttex, [5, 6, 5], 120, duration)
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
	var taunt_tex: Texture2D = TEX_TAUNT
	if cd.sakuya_taunt_texture != null:
		taunt_tex = cd.sakuya_taunt_texture
	_set_pose("taunt", taunt_tex, [2, 1, 2, 1], 100, 400)
	_busy_until_msec = maxi(_busy_until_msec, now + 400)
	## 原作 #101/#102：5×5 区域去掉中心共 24 格逐格取敌，每个有敌的格子 → 全体 SP+5（无上限）。
	## 本作一格 32px：玩家所在格 ±2 格、排除中心格即 24 格。
	var cell: float = maxf(1.0, cd.taunt_cell_size_px)
	var trange: int = maxi(1, cd.taunt_range_cells)
	var count: int = 0
	for e: Node2D in _p.get_tree().get_nodes_in_group("enemy"):
		if not is_instance_valid(e) or e.get("_is_dead") == true or e.get("_is_dying") == true:
			continue
		var d: Vector2 = e.global_position - _p.global_position
		var gx: int = int(round(d.x / cell))
		var gy: int = int(round(d.y / cell))
		if absi(gx) > trange or absi(gy) > trange or (gx == 0 and gy == 0):
			continue
		count += 1
	if count > 0:
		var gain: int = count * cd.taunt_tp_per_enemy
		_p.restore_tp(gain)
		print("[咲夜] 挑発：5×5 内 %d 个敌人 → TP +%d" % [count, gain])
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
# レッドクイーン（红后）/ 赤姫 三连斩（原作 #446：911=1/2/3）
#   普通形态红后：30/30/30（基准 ×1.0），イクシード层数>0 时每段 ×1.5 并消耗 1 层
#   觉醒第二格（赤姫/レッドクイーンW）：45/30/90（×1.5/×1.0/×3.0）× virus_mult；
#     段 3 重斩带 0.2s 前摇 + 较长后摇 + 超击退；イクシード只换炎图不加伤不耗层。
# ═══════════════════════════════════════

## 是否正处在可自动续段的连段窗口中（按住确定键自动连斩用）。
func can_chain_combo(wd: WeaponData) -> bool:
	if wd == null or not wd.has_melee_combo():
		return false
	var now: int = _now()
	return _combo_weapon == wd and _combo_index >= 0 and now <= _combo_expire_msec and now >= _combo_ready_msec


## 数据驱动的专属近战连段（咲夜 レッドクイーン / 赤姫 三连斩，以及创意工坊同款武器）。
## 段与段之间：在 `chain_window_msec` 内可接下一段；最后一段后按 `melee_combo_loop_to_first`
## 回到第 1 段（不再重复末段）。每段的伤害倍率 / 判定矩形 / 动作图 / 图集 / 音效 / 击退全部读
## `MeleeComboStage`，实现「数据与表现分离」。
func try_weapon_combo(wd: WeaponData) -> bool:
	if wd == null or not wd.has_melee_combo() or _p._is_dying:
		return false
	if _showdown_in_progress or _grab_target != null or _max_charging \
			or not _pending_hits.is_empty() or not _pending_throws.is_empty():
		return false
	var now: int = _now()
	if now < _combo_ready_msec:
		return false
	var stages: Array[MeleeComboStage] = wd.melee_combo_stages
	var count: int = stages.size()
	var idx: int = 0
	if _combo_weapon == wd and _combo_index >= 0 and now <= _combo_expire_msec:
		if _combo_index + 1 < count:
			idx = _combo_index + 1
		elif wd.melee_combo_loop_to_first:
			idx = 0
		else:
			idx = count - 1
	var stage: MeleeComboStage = stages[idx]
	if stage == null:
		return false
	_combo_index = idx
	_combo_weapon = wd
	_slash_stage = idx + 1
	_combo_ready_msec = now + maxi(1, stage.total_msec)
	_busy_until_msec = maxi(_busy_until_msec, _combo_ready_msec)
	_combo_expire_msec = _combo_ready_msec + maxi(0, stage.chain_window_msec)
	var st: PlayerState = _state()
	## 伤害基数 = 武器攻击力（与通用近战 `WeaponData.get_effective_damage()` 同一入口）；
	## 之前误用角色基础攻击 base_attack(14) → 专属武器伤害只有通用近战的零头。
	var base: float = float(wd.get_effective_damage())
	var mult: float = stage.damage_mult
	## 本段额外增伤（数据可配：是否启用 + 增伤百分比）。
	if stage.damage_bonus_enabled:
		mult *= 1.0 + stage.damage_bonus_percent / 100.0
	## 觉醒 ×3 / 打刀二刀流 ×1.25：与通用近战同一入口
	mult *= _p.sakuya_get_melee_damage_mult(wd)
	## アドレナリン等攻击倍率（与通用近战一致）
	mult *= _p.get_attack_damage_mult()
	## イクシード/蓄力层数：普通红后消耗 1 层并 ×exceed_mult；觉醒赤姫只换炎图（consumes=false）。
	var fire: bool = get_exceed_charges() > 0
	if fire and wd.melee_combo_exceed_consumes_charge:
		mult *= wd.melee_combo_exceed_damage_mult
		if st != null:
			st.sakuya_exceed_charges = maxi(0, st.sakuya_exceed_charges - 1)
	## 暴击（与通用近战一致：每次挥砍掷一次，全段目标共用）
	var crit: bool = _roll_weapon_crit(wd)
	if crit:
		mult *= wd.critical_damage
	var dmg: float = base * mult
	## 角色动作（行走图）：本段序列 / 帧时长 / 图集全部来自数据。
	_play_combo_stage_visuals(wd, stage, fire)
	## 联机 Host 广播用：记下最近一次施放的段号与炎标志（Client 重播表现只认这两个值）。
	_last_combo_cast = {"weapon_id": wd.item_id, "stage": idx, "fire": fire}
	var dir: Vector2 = _p.get_facing_vector()
	_spawn_debug_attack_rect(stage.range_cells, dir, stage.total_msec, stage.startup_msec)
	_pending_hits.append({
		"at": now + maxi(0, stage.startup_msec),
		"damage": dmg,
		"dir": dir,
		"shape": "rect",
		"rect_w": maxi(1, stage.range_cells.x),
		"rect_d": maxi(1, stage.range_cells.y),
		"knockback": stage.knockback,
		"kb_stun": stage.knockback_stun,
		"stun": stage.stun,
		"element": WeaponData.Element.FIRE if fire else WeaponData.Element.NONE,
		"label": "%s %d段目" % [wd.item_name, idx + 1],
		"sound": null,
		## 命中音效（原作 #447/#472：斬る8）——只在真的打到敌人时播一次。
		"hit_sound": wd.hit_sound,
		## 命中特效（hit_effect_anim）与暴击标志：由 _run_scheduled_hit 统一播放/传递。
		"weapon": wd,
		"crit": crit,
	})
	print("[咲夜] %s %d/%d（伤害 %.1f，判定 %d×%d 格，%s）" % [
		wd.item_name, idx + 1, count, dmg, stage.range_cells.x, stage.range_cells.y,
		"炎" if fire else "通常"])
	return true


## 旧接口兼容：等价 try_weapon_combo。
func try_red_slash(wd: WeaponData) -> bool:
	return try_weapon_combo(wd)


## 最近一次成功施放的连段（联机 Host 广播表现用）：{weapon_id, stage, fire}；没放过为空字典。
func get_last_combo_cast() -> Dictionary:
	return _last_combo_cast


## 联机 Client 表现：按 Host 广播的段号 / 炎标志重播本段动作与斩击图集（不结算伤害、不改层数）。
func play_combo_presentation(wd: WeaponData, stage_index: int, fire: bool) -> void:
	if wd == null or not wd.has_melee_combo():
		return
	var stage: MeleeComboStage = wd.get_melee_combo_stage(stage_index)
	if stage == null:
		return
	_play_combo_stage_visuals(wd, stage, fire)


## 连段表现：角色动作（行走图序列）+ 斩击图集（按方向取行、按步号→列号字典取列，逐帧偏移按
## 「角色 × 朝向 × 步号」解析，与物品编辑器「动作图预览」同一口径）+ 音效。
func _play_combo_stage_visuals(wd: WeaponData, stage: MeleeComboStage, fire: bool) -> void:
	var cd: CharacterData = _char()
	var char_key: String = cd.get_character_key() if cd != null else ""
	var pose_tex: Texture2D = stage.walk_texture
	if pose_tex == null:
		pose_tex = _resolve_combo_walk_texture(wd)
	if pose_tex != null and not stage.char_sequence.is_empty():
		## 连段动作序列只播一遍（播完停在末帧到本段结束），不循环（否则帧数×帧长 < total_msec 时会播两次）。
		_set_pose("slash", pose_tex, stage.char_sequence, stage.char_frame_msec, stage.total_msec, false)
	## 斩击图集：炎强化时优先用本段炎图。
	var sheet: Texture2D = stage.fx_sheet
	if fire and wd.melee_combo_exceed_fire_fx and stage.fx_fire_sheet != null:
		sheet = stage.fx_fire_sheet
	var step_count: int = maxi(1, stage.char_sequence.size())
	var offsets: Array[Vector2] = stage.resolve_fx_offsets(char_key, _p._facing, step_count)
	var step_start: int = _pose_start_msec if _pose_mode == "slash" else _now()
	var char_step_info: Dictionary = {
		"start": step_start, "frame_msec": maxi(1, stage.char_frame_msec),
		"count": step_count, "loop": false,
	}
	## 图集列只跟 fx_seq_cols 字典（步号→列号）走，存活到本段结束（total_msec）。
	_spawn_dict_sheet_fx(sheet, maxi(1, stage.fx_cols), maxi(1, stage.fx_rows), _p._facing,
		stage.fx_seq_cols, stage.fx_offset, offsets, char_step_info, maxi(0, stage.total_msec))
	if stage.attack_sfx != null:
		_play(stage.attack_sfx)
	if fire and stage.fire_sfx != null:
		_play(stage.fire_sfx)


## 调试可视化（Global.debug_visuals 开启时）：在玩家位置画出本次斩击的判定矩形
## （宽 range_cells.x 格 × 纵深 range_cells.y 格，朝当前朝向），持续本段动作时长。
func _spawn_debug_attack_rect(range_cells: Vector2i, dir: Vector2, duration_msec: int, startup_msec: int) -> void:
	if not Global.debug_visuals:
		return
	var tree: SceneTree = _p.get_tree()
	if tree == null:
		return
	var map_root: Node = MAP_SCENE_QUERY.get_map_root(tree)
	if map_root == null:
		return
	var dbg := AttackRectDebug.new()
	dbg.rect_cells = range_cells
	dbg.dir = dir
	dbg.cell_size = 32.0
	dbg.global_position = _p.global_position
	dbg.z_index = 30
	map_root.add_child(dbg)
	var tw := dbg.create_tween()
	tw.tween_interval(float(maxi(60, duration_msec)) / 1000.0)
	tw.tween_callback(dbg.queue_free)


func _resolve_combo_walk_texture(wd: WeaponData) -> Texture2D:
	var cd: CharacterData = _char()
	if cd != null:
		if not wd.weapon_state_name.is_empty() and cd.weapon_walk_textures.has(wd.weapon_state_name):
			var t: Texture2D = cd.weapon_walk_textures[wd.weapon_state_name] as Texture2D
			if t != null:
				return t
		if _p.is_awaken_active() and cd.sakuya_dual_blade_texture != null:
			return cd.sakuya_dual_blade_texture
		if cd.sakuya_single_blade_texture != null:
			return cd.sakuya_single_blade_texture
	if wd.weapon_walk_texture != null:
		return wd.weapon_walk_texture
	return TEX_MELEE_DUAL if _p.is_awaken_active() else TEX_MELEE_SINGLE


# ═══════════════════════════════════════
# ショウダウン（普通/觉醒均可：武器连段第二段结束前按推击 → 第二段结束后直接发动）
#   对应原作 X→X→Z：前两段メインB 攻击打完后按 メインA 接ショウダウン；
#   本作三连段共用确定键，故「确定键打到第 2 段后、第 2 段结束前按推击键」作为搓招输入。
# ═══════════════════════════════════════

func _current_showdown_weapon() -> WeaponData:
	var st: PlayerState = _state()
	var wd: WeaponData = _p._weapon_data as WeaponData
	if wd == null and st != null:
		wd = st.get_active_weapon()
	return wd


func _can_showdown() -> bool:
	## 原作 #449：X→X→Z 即可发动，普通形态也能放（觉醒只是伤害 ×3 + 判定更大）。
	## 蓄力/抓取/投掷飞行/已在ショウダウン中不可。
	if not is_sakuya() or _p._is_dying:
		return false
	if _max_charging or _grab_target != null or _showdown_in_progress or not _pending_throws.is_empty():
		return false
	var cd: CharacterData = _char()
	if cd == null or cd.awaken_type != "virus":
		return false
	if not _p.is_weapon_mode_active():
		return false
	var wd: WeaponData = _current_showdown_weapon()
	if wd == null or wd.is_ranged:
		return false
	## 只有配置了 `showdown`（SHOWDOWN_CONFIG）的武器能搓招：レッドクイーン / 赤姫；
	## 拳、打刀、閻魔刀等未配置的武器不触发（之前任何近战都能蓄势 → 拳击连按也响剣3）。
	return wd.showdown != null


## 当前武器上的ショウダウン配置；未配置返回 null。
func _showdown_config() -> SHOWDOWN_CONFIG:
	var wd: WeaponData = _current_showdown_weapon()
	return wd.showdown if wd != null else null


## 解析ショウダウン时间参数（毫秒）：
## {startup 前摇, frame_msec 默认单帧时长, seq_count 动作序列步数, seq_duration 序列时长,
##  recovery 后摇, total 整段总时长(前摇+序列+后摇), count 命中段数}。
## 没配（联机纯表现/兜底）时用默认值。
func _showdown_timing(cfg: SHOWDOWN_CONFIG) -> Dictionary:
	var startup: int = maxi(0, cfg.startup_msec) if cfg != null else SHOWDOWN_DEFAULT_STARTUP_MSEC
	var frame_ms: int = cfg.get_frame_msec() if cfg != null else SHOWDOWN_DEFAULT_FRAME_MSEC
	var seq_count: int = cfg.get_sequence_frame_count() if cfg != null else 6
	var recovery: int = maxi(0, cfg.recovery_msec) if cfg != null else SHOWDOWN_DEFAULT_RECOVERY_MSEC
	var seq_duration: int = seq_count * frame_ms
	var count: int = cfg.get_hit_count() if cfg != null else 6
	var total: int = cfg.get_full_duration_msec() if cfg != null else startup + seq_duration + recovery
	return {
		"startup": startup, "frame_msec": frame_ms, "seq_count": seq_count,
		"seq_duration": seq_duration, "recovery": recovery, "total": total, "count": count,
	}


## 第 hit_index 段命中时刻（毫秒，相对发动时刻）：有配置读命中帧数组，没配兜底均分。
func _showdown_hit_time_rel(cfg: SHOWDOWN_CONFIG, tm: Dictionary, hit_index: int) -> int:
	if cfg != null:
		return cfg.get_hit_time_msec(hit_index)
	var startup: int = int(tm.get("startup", SHOWDOWN_DEFAULT_STARTUP_MSEC))
	var frame_ms: int = int(tm.get("frame_msec", SHOWDOWN_DEFAULT_FRAME_MSEC))
	var seq_count: int = maxi(1, int(tm.get("seq_count", 6)))
	var count: int = maxi(1, int(tm.get("count", 6)))
	var fi: int = clampi(int(clampi(hit_index, 0, count - 1) * seq_count / count), 0, seq_count - 1)
	return startup + fi * frame_ms


## 推击键（搓招输入）：当前正处在武器连段**第 2 段**且该段尚未结束（含连段窗口内）→
## 记录预约，返回 true = 本次推击键被消费（不执行普通推击）。第 2 段动作结束时由
## `_update_showdown_buffer()` 直接发动ショウダウン；输入本身不播音效。
func try_buffer_showdown() -> bool:
	if not _can_showdown():
		return false
	var wd: WeaponData = _current_showdown_weapon()
	if _combo_index != 1 or _combo_weapon != wd:
		return false
	var now: int = _now()
	if now > _combo_expire_msec:
		return false
	if _showdown_buffered:
		return true
	_showdown_buffered = true
	print("[咲夜] ショウダウン 予約：第 2 段结束时发动")
	return true


## 每帧检查预约：第 2 段动作结束时间到达（_combo_ready_msec）→ 直接进入ショウダウン。
func _update_showdown_buffer(now: int) -> void:
	if not _showdown_buffered:
		return
	if not _can_showdown():
		_showdown_buffered = false
		return
	var wd: WeaponData = _current_showdown_weapon()
	if _combo_index != 1 or _combo_weapon != wd:
		_showdown_buffered = false
		return
	if now >= _combo_ready_msec:
		_showdown_buffered = false
		_start_showdown()


## Host 联机：取走「刚发动ショウダウン、还没广播表现」标志（NetworkWorld 每帧轮询）。
func consume_showdown_started() -> bool:
	if not _showdown_started_unannounced:
		return false
	_showdown_started_unannounced = false
	return true


func _start_showdown() -> void:
	var cd: CharacterData = _char()
	if cd == null:
		return
	var now: int = _now()
	## 接在连段出招中时：取消当前连段状态与旧斩击特效，避免残留连段 busy/图集。
	_showdown_buffered = false
	_showdown_started_unannounced = true
	_combo_index = -1
	_combo_weapon = null
	_combo_ready_msec = 0
	_combo_expire_msec = 0
	_slash_stage = 0
	_clear_fx()
	var dir: Vector2 = _p.get_facing_vector()
	var awakened: bool = _p.is_awaken_active()
	## 伤害基数 = 当前武器攻击力（普通红后 / 觉醒赤姫）× 觉醒近战倍率 × 攻击增益。
	var st_sd: PlayerState = _state()
	var wd_sd: WeaponData = st_sd.get_active_weapon() if st_sd != null else null
	var base: float = float(wd_sd.get_effective_damage()) if wd_sd != null else float(cd.get_effective_attack())
	if wd_sd != null:
		base *= _p.sakuya_get_melee_damage_mult(wd_sd)
	base *= _p.get_attack_damage_mult()
	## 时序 / 逐段倍率 / 判定全部来自武器配置 `WeaponData.showdown`（SHOWDOWN_CONFIG）。
	var cfg: SHOWDOWN_CONFIG = _showdown_config()
	var tm: Dictionary = _showdown_timing(cfg)
	var startup: int = int(tm["startup"])
	var count: int = int(tm["count"])
	var total: int = int(tm["total"])
	var hit_radius: float = cfg.radius if cfg != null else SHOWDOWN_DEFAULT_RADIUS
	_showdown_in_progress = true
	_showdown_startup_until_msec = now + startup
	_invincible_from_msec = now + startup
	_invincible_until_msec = now + total
	_busy_until_msec = _invincible_until_msec
	_pending_hits.clear()
	## 演出：双持姿态（咲夜セット近接武器B idx 6→7→3…）+ 4×4 斩击图集 + 发动音。
	## （段数音 SFX_SHOWDOWN_A/B 由下面调度命中的 sound 字段各自触发，避免重复播。）
	_play_showdown_visuals(false)
	for i: int in count:
		## 命中时刻 = 前摇 + 命中帧步号 × 单帧时长（命中帧数组由配置指定）。
		var at: int = now + _showdown_hit_time_rel(cfg, tm, i)
		var is_last: bool = i == count - 1
		var mult: float = cfg.get_damage_mult(i) if cfg != null else (4.0 if is_last else 2.0)
		var dmg: float = base * mult
		_pending_hits.append({
			"at": at,
			"damage": dmg,
			"dir": dir,
			"radius": hit_radius,
			"dot": 0.05,
			"knockback": (cfg.knockback if cfg != null else 460.0) if is_last else 0.0,
			"kb_stun": (cfg.knockback_stun if cfg != null else 0.45) if is_last else 0.0,
			"stun": cfg.stun if cfg != null else 0.5,
			"element": WeaponData.Element.NONE,
			"label": "ショウダウン %d段目" % (i + 1),
			"sound": SFX_SHOWDOWN_A if i == 0 else (SFX_SHOWDOWN_B if i == 3 else null),
			"weapon": wd_sd,
			"hit_sound": wd_sd.hit_sound if wd_sd != null else null,
		})
	print("[咲夜] ショウダウン発動！%d 段連撃（前摇 %dms %s，之后无敌 %dms）" % [
		count, startup, "觉醒中不可打断" if awakened else "可被受击取消", total])


## 联机 Client 表现：按 Host 广播重播ショウダウン演出（姿态 + 斩击图集 + 音效）；
## 纯表现 —— 不排命中、不给无敌、不置 _showdown_in_progress / _busy_until_msec。
func play_showdown_presentation() -> void:
	if not is_sakuya():
		return
	_play_showdown_visuals(true)


## ショウダウン演出本体（Host 真实发动与 Client 纯表现共用）。
## schedule_sfx=true 时自己按时间表播段数音 SFX_SHOWDOWN_A/B；Host 真实发动传 false，
## 段数音由 `_pending_hits` 里各段条目的 "sound" 触发。
func _play_showdown_visuals(schedule_sfx: bool) -> void:
	var cd: CharacterData = _char()
	var cfg: SHOWDOWN_CONFIG = _showdown_config()
	var sd_pose: Texture2D = TEX_MELEE_DUAL
	if cd != null and cd.sakuya_showdown_pose_texture != null:
		sd_pose = cd.sakuya_showdown_pose_texture
	## 配置了 walk_texture 就用配置的（ShowdownConfig「角色攻击动作」可改动作图与序列）。
	if cfg != null and cfg.walk_texture != null:
		sd_pose = cfg.walk_texture
	var sd_sheet: Texture2D = TEX_SHOWDOWN_SWORD
	if cd != null and cd.sakuya_showdown_fx_sheet != null:
		sd_sheet = cd.sakuya_showdown_fx_sheet
	if cfg != null and cfg.fx_sheet != null:
		sd_sheet = cfg.fx_sheet
	var tm: Dictionary = _showdown_timing(cfg)
	var startup: int = int(tm["startup"])
	var count: int = int(tm["count"])
	var total: int = int(tm["total"])
	## 动作序列 / 单帧时长 / 图集列行帧与偏移全部来自 ShowdownConfig（缺省 = 旧默认）。
	## 序列固定播一遍（不循环）：动作序列在 startup 之后开始（前摇不播），播完保持最后一帧到整段结束（后摇）。
	var pose_seq: Array[int] = cfg.get_effective_char_sequence() if cfg != null else [6, 7, 7, 3, 3, 0]
	var pose_msec: int = int(tm["frame_msec"])
	## 逐帧行走图：ShowdownConfig.walk_sheets + char_frame_sheets（可多张、可重复）；
	## 未配时每帧都回退 sd_pose（walk_texture / 角色默认）。
	var pose_texs: Array = []
	if cfg != null:
		pose_texs = cfg.get_walk_frame_textures(sd_pose, pose_seq.size())
	else:
		for _fi: int in pose_seq.size():
			pose_texs.append(sd_pose)
	_set_pose("showdown", sd_pose, pose_seq, pose_msec, total, false, pose_texs, startup)
	## 角色动作步号时间轴（给图集列映射 seq_cols 用，和 _update_pose 同一口径）：
	## start = 前摇结束（动作序列开始播放），loop=false → 序列播完后保持最后一帧进后摇。
	var char_step_info: Dictionary = {
		"start": _pose_start_msec, "frame_msec": pose_msec,
		"count": maxi(1, pose_seq.size()), "loop": false,
	}
	var fx_cols: int = 4
	var fx_rows: int = 4
	var fx_off: Vector2 = Vector2.ZERO
	var fx_frame_offs: Array[Vector2] = []
	var char_key: String = cd.get_character_key() if cd != null else ""
	var now_sd: int = _now()
	if cfg != null:
		fx_cols = maxi(1, cfg.fx_cols)
		fx_rows = maxi(1, cfg.fx_rows)
		fx_off = cfg.fx_offset
		fx_frame_offs = cfg.resolve_fx_offsets(char_key, _p._facing, pose_seq.size())
	if cfg != null and cfg.has_fx_cycle():
		## 多图集轮换（ShowdownConfig.fx_entries）：第 i 段条目从「最早连续映射步」开始出现
		## （命中前一帧若在 seq_cols 里也照常显示，不再卡在命中时刻），
		## 图集列只按条目自己的 seq_cols 字典走（角色动作步号→图集列号），存活到连段结束被清掉。
		for hi: int in count:
			var hit_entries: Array = cfg.get_fx_entries_for_hit(hi)
			for item: Variant in hit_entries:
				var entry: Resource = item as Resource
				if entry == null:
					continue
				## 出现时刻 = 条目自己的最早连续映射步（含命中前一帧）→ 前摇后即可能显示，
				## 不再一律卡在命中时刻（否则 seq_cols 里命中上一帧那一列永远看不到）。
				var appear_at: int = now_sd + cfg.get_fx_entry_appear_msec(hi, entry)
				var e_sheet: Texture2D = entry.get("sheet") as Texture2D
				if e_sheet == null:
					e_sheet = sd_sheet
				if e_sheet == null:
					continue
				var e_cols: int = maxi(1, int(entry.get("cols")))
				var e_rows: int = maxi(1, int(entry.get("rows")))
				var e_off: Vector2 = entry.get("offset") if entry.get("offset") is Vector2 else Vector2.ZERO
				## 逐帧/按步/方向四向偏移解析（条目自己的 step_offsets / char_offsets / frame_offsets → offset）。
				var e_frame_offs: Array = []
				if entry.has_method("resolve_fx_offsets"):
					e_frame_offs = entry.call("resolve_fx_offsets", char_key, _p._facing, pose_seq.size()) as Array
				var e_seq_cols: Dictionary = entry.get("seq_cols") \
					if entry.get("seq_cols") is Dictionary else {}
				_spawn_dict_sheet_fx(e_sheet, e_cols, e_rows, _p._facing, e_seq_cols, e_off,
					e_frame_offs, char_step_info, total, appear_at)
	else:
		var legacy_seq_cols: Dictionary = cfg.fx_seq_cols if cfg != null and cfg.fx_seq_cols is Dictionary else {}
		_spawn_dict_sheet_fx(sd_sheet, fx_cols, fx_rows, _p._facing, legacy_seq_cols, fx_off,
			fx_frame_offs, char_step_info, total, now_sd + startup)
	## 原作 #449：4 段 WAIT 0.1 蓄势（前摇一半）后 SE 咲夜_イクシード + 剣3；前摇满才无敌开砍。
	## 时长全部跟 SHOWDOWN_CONFIG 走（前摇/命中帧/单帧时长改了音效节点自动跟着移动）。
	_delayed_sfx(SFX_EXCEED, startup / 2)
	_delayed_sfx(SFX_BLADE, startup / 2)
	if schedule_sfx:
		_delayed_sfx(SFX_SHOWDOWN_A, _showdown_hit_time_rel(cfg, tm, 0))
		var b_idx: int = clampi(3, 0, maxi(0, count - 1))
		_delayed_sfx(SFX_SHOWDOWN_B, _showdown_hit_time_rel(cfg, tm, b_idx))


## 延迟播一次音效（毫秒）；实体已失效/离树则跳过。
func _delayed_sfx(stream: AudioStream, delay_msec: int) -> void:
	if stream == null or not is_instance_valid(_p):
		return
	var tree: SceneTree = _p.get_tree()
	if tree == null:
		return
	await tree.create_timer(maxf(0.01, float(delay_msec) / 1000.0)).timeout
	if is_instance_valid(_p) and _p.is_inside_tree():
		_play(stream)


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
	## 觉醒两格：第一格（閻魔刀マキシマム）长按蓄力剑气；第二格（レッドクイーンW）是三连斩。
	var st: PlayerState = _state()
	if st != null and st.active_weapon_slot != "primary":
		return false
	return true


func begin_maximum() -> void:
	if _max_charging:
		return
	_max_charging = true
	_max_charge_started_msec = _now()
	_play(SFX_BATTO)
	## 原作蓄力姿态：咲夜セット近接武器 idx=3
	var ccd: CharacterData = _char()
	var ctex: Texture2D = TEX_MELEE_SINGLE
	if ccd != null and ccd.sakuya_single_blade_texture != null:
		ctex = ccd.sakuya_single_blade_texture
	_set_pose("charge", ctex, [3], 500, 600000)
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
	var cd: CharacterData = _char()
	var tier_ms: Array[int] = MAXIMUM_TIER_MSEC
	if cd != null and cd.sakuya_max_bed_tier_msec.size() >= 3:
		tier_ms = cd.sakuya_max_bed_tier_msec
	var tier: int = 0
	for i: int in tier_ms.size():
		if held >= tier_ms[i]:
			tier = i + 1
	if tier <= 0:
		print("[咲夜] マキシマムベッド：蓄力不足（<第一档），取消")
		return false
	if cd == null:
		return false
	var dir: Vector2 = _p.get_facing_vector()
	## 伤害基数 = 当前武器（觉醒第一格 閻魔刀マキシマム）攻击力 × 觉醒近战倍率 × 攻击增益；
	## 之前用角色基础攻击(14) → 剑气伤害只有几十点。
	var st_mb: PlayerState = _state()
	var wd_mb: WeaponData = st_mb.get_active_weapon() if st_mb != null else null
	var base: float = float(wd_mb.get_effective_damage()) if wd_mb != null else float(cd.get_effective_attack())
	if wd_mb != null:
		base *= _p.sakuya_get_melee_damage_mult(wd_mb)
	base *= _p.get_attack_damage_mult()
	var mults: Array[float] = MAXIMUM_BASE_RATIO
	if cd.sakuya_max_bed_tier_damage_mult.size() >= 3:
		mults = cd.sakuya_max_bed_tier_damage_mult
	var kb: Array[float] = [520.0, 620.0, 720.0]
	var stuns: Array[float] = [0.8, 1.0, 1.2]
	var dmg: float = base * mults[clampi(tier - 1, 0, mults.size() - 1)]
	var now: int = _now()
	_play(SFX_BATTO)
	## 原作 MAXBED 释放 SE 是 抜刀 + 風10（不是剣3）。
	_play(SFX_WIND)
	_launch_max_bed_waves(cd, tier, dir, dmg, kb[tier - 1], stuns[tier - 1], now, wd_mb)
	_busy_until_msec = maxi(_busy_until_msec, now + 350)
	print("[咲夜] マキシマムベッド %d段（蓄力 %.2fs）：剑气前进 %d 格 × %d 道（伤害 %.0f/道）" % [
		tier, float(held) / 1000.0,
		cd.sakuya_max_bed_tier_range_cells[clampi(tier - 1, 0, cd.sakuya_max_bed_tier_range_cells.size() - 1)] \
			if cd.sakuya_max_bed_tier_range_cells.size() >= 3 else 5,
		cd.sakuya_max_bed_tier_lanes[clampi(tier - 1, 0, cd.sakuya_max_bed_tier_lanes.size() - 1)] \
			if cd.sakuya_max_bed_tier_lanes.size() >= 3 else 1,
		dmg])
	return true


## マキシマムベッド：生成前进的剑气波（原作 こうげき1 页14/8 自主移动 0.0 前进 5/25 格）。
## tier 1/2：单道 3 格宽 × 5 格；tier 3（满蓄）：中心 + 左右各隔 1/2 格共 5 道并行 × 25 格。
func _launch_max_bed_waves(cd: CharacterData, tier: int, dir: Vector2, dmg: float,
		kb: float, stun: float, now: int, wd: WeaponData = null) -> void:
	var range_cells: int = 5
	if cd.sakuya_max_bed_tier_range_cells.size() >= 3:
		range_cells = cd.sakuya_max_bed_tier_range_cells[clampi(tier - 1, 0, 2)]
	var lanes: int = 1
	if cd.sakuya_max_bed_tier_lanes.size() >= 3:
		lanes = maxi(1, cd.sakuya_max_bed_tier_lanes[clampi(tier - 1, 0, 2)])
	var speed: float = maxf(32.0, cd.sakuya_max_bed_wave_speed)
	var width_cells: int = maxi(1, cd.sakuya_max_bed_wave_width_cells)
	var dist: float = float(range_cells) * 32.0
	var dur_ms: int = maxi(60, int(dist / speed * 1000.0))
	var origin: Vector2 = _p.global_position
	var dvec: Vector2 = dir.normalized() if dir.length() > 0.001 else Vector2.DOWN
	var lvec: Vector2 = Vector2(-dvec.y, dvec.x)
	var tex: Texture2D = _max_bed_texture_for_facing(cd)
	var map_root: Node = MAP_SCENE_QUERY.get_map_root(_p.get_tree()) if _p.get_tree() != null else null
	for i: int in lanes:
		var off: float = (float(i) - float(lanes - 1) / 2.0) * 32.0
		var start_pos: Vector2 = origin + lvec * off
		_max_bed_waves.append({
			"dir": dvec, "lvec": lvec, "lane_off": off, "origin": origin,
			"range_px": dist, "width_px": float(width_cells) * 32.0,
			"start": now, "duration": dur_ms, "dmg": dmg, "knockback": kb,
			"stun": stun, "hit": {}, "weapon": wd,
		})
		if map_root != null and tex != null:
			var sp := Sprite2D.new()
			sp.texture = tex
			sp.centered = true
			sp.z_index = 3
			sp.global_position = start_pos + Vector2(0, -16)
			map_root.add_child(sp)
			var tw := sp.create_tween()
			tw.set_parallel(true)
			tw.tween_property(sp, "global_position", start_pos + dvec * dist + Vector2(0, -16),
				float(dur_ms) / 1000.0).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
			tw.tween_property(sp, "modulate", Color(1, 1, 1, 0), 0.12).set_delay(float(dur_ms) / 1000.0)
			tw.chain().tween_callback(sp.queue_free)


func _update_max_beds(now: int) -> void:
	var i: int = 0
	while i < _max_bed_waves.size():
		var w: Dictionary = _max_bed_waves[i]
		var elapsed: int = now - int(w.get("start", now))
		var dur: int = maxi(1, int(w.get("duration", 1)))
		var dist: float = float(w.get("range_px", 0.0))
		var front: float = dist * clampf(float(elapsed) / float(dur), 0.0, 1.0) + 12.0
		if elapsed > dur + 250:
			_max_bed_waves.remove_at(i)
			continue
		var dir: Vector2 = w.get("dir", Vector2.DOWN)
		var lvec: Vector2 = w.get("lvec", Vector2.RIGHT)
		var origin: Vector2 = w.get("origin", _p.global_position) as Vector2
		var lane_off: float = float(w.get("lane_off", 0.0))
		var half_w: float = float(w.get("width_px", 96.0)) * 0.5
		var hit: Dictionary = w.get("hit", {})
		for e: Node2D in _p.get_tree().get_nodes_in_group("enemy"):
			if not is_instance_valid(e) or e.get("_is_dead") == true or e.get("_is_dying") == true:
				continue
			if not e.has_method("take_damage"):
				continue
			var eid: int = e.get_instance_id()
			if hit.has(eid):
				continue
			var rel: Vector2 = e.global_position - origin
			var fwd: float = rel.dot(dir)
			if fwd < -12.0 or fwd > front:
				continue
			var lat: float = absf(rel.dot(lvec) - lane_off)
			if lat > half_w:
				continue
			hit[eid] = true
			var wave_wd: WeaponData = w.get("weapon", null) as WeaponData
			var hp_before: float = float(e.get("current_hp")) if e.get("current_hp") != null else 0.0
			e.take_damage(float(w.get("dmg", 0.0)), float(w.get("knockback", 0.0)), dir,
				false, 0.35, float(w.get("stun", 0.5)), 0, WeaponData.Element.NONE)
			var hp_after: float = float(e.get("current_hp")) if e.get("current_hp") != null else hp_before
			_after_hit_target(e, hp_before, hp_after, false, wave_wd)
			## 每道剑气最多播一次命中音（多敌人同帧命中不叠音）。
			if not bool(w.get("hit_sound_played", false)) and wave_wd != null and wave_wd.hit_sound != null:
				_play_hit_sfx(wave_wd.hit_sound)
				w["hit_sound_played"] = true
		w["hit"] = hit
		_max_bed_waves[i] = w
		i += 1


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
	var crit: bool = bool(h.get("crit", false))
	var fb_wd: WeaponData = h.get("weapon", null) as WeaponData
	var count: int = 0
	var rect_shape: bool = String(h.get("shape", "")) == "rect"
	var rect_w: int = int(h.get("rect_w", 3))
	var rect_d: int = int(h.get("rect_d", 1))
	var rect_half: int = (rect_w - 1) / 2
	var cell: float = 32.0
	for e: Node2D in _p.get_tree().get_nodes_in_group("enemy"):
		if not is_instance_valid(e) or e.get("_is_dead") == true or e.get("_is_dying") == true:
			continue
		if not e.has_method("take_damage"):
			continue
		if rect_shape:
			## 网格矩形判定：以玩家格为原点、沿朝向的「前方 rect_d 格 × 横向 rect_w 格（居中）」。
			var dvec: Vector2 = dir.normalized() if dir.length() > 0.001 else Vector2.DOWN
			var lvec: Vector2 = Vector2(-dvec.y, dvec.x)
			var rel: Vector2 = e.global_position - _p.global_position
			var fwd_cells: int = int(round(rel.dot(dvec) / cell))
			var lat_cells: int = int(round(rel.dot(lvec) / cell))
			if fwd_cells < 1 or fwd_cells > rect_d:
				continue
			if absi(lat_cells) > rect_half:
				continue
		else:
			var to_e: Vector2 = e.global_position - origin
			if to_e.length() > radius:
				continue
			if to_e.length() > 1.0 and to_e.normalized().dot(dir) < min_dot:
				continue
		var hp_before: float = float(e.get("current_hp")) if e.get("current_hp") != null else 0.0
		e.take_damage(dmg, kb, dir, crit, kb_stun, stun, 0, element)
		var hp_after: float = float(e.get("current_hp")) if e.get("current_hp") != null else hp_before
		_after_hit_target(e, hp_before, hp_after, crit, fb_wd)
		count += 1
	var snd: AudioStream = h.get("sound", null)
	if snd != null:
		_play(snd)
	var hsnd: AudioStream = h.get("hit_sound", null)
	if hsnd != null and count > 0:
		_play_hit_sfx(hsnd)
	print("[咲夜] %s：命中 %d 个敌人（伤害 %.0f%s%s）" % [
		String(h.get("label", "攻击")), count, dmg,
		"，炎" if element == WeaponData.Element.FIRE else "", "，暴击" if crit else ""])


## 一次命中后的统一反馈（与通用近战 PlayerMeleeAttackState._check_melee_hits 对齐）：
##   ① 伤害积攒 TP（咲夜 50 伤害 → 1 TP）② 章节统计/击杀/成就 ③ 命中特效 hit_effect_anim。
func _after_hit_target(target: Node2D, hp_before: float, hp_after: float, crit: bool, wd: WeaponData) -> void:
	var dealt: float = maxf(0.0, hp_before - hp_after)
	if dealt > 0.0 and _p.has_method("sakuya_on_damage_dealt"):
		_p.sakuya_on_damage_dealt(dealt)
	_record_chapter_hit(hp_before, hp_after, target, crit)
	_spawn_weapon_hit_effect(wd, target)


func _spawn_weapon_hit_effect(wd: WeaponData, target: Node2D) -> void:
	if wd == null or wd.hit_effect_anim == null or target == null or not is_instance_valid(target):
		return
	var tree: SceneTree = _p.get_tree()
	if tree == null:
		return
	var map_root: Node = MAP_SCENE_QUERY.get_map_root(tree)
	if map_root == null:
		return
	var hf: Node2D = target if wd.hit_effect_follow else null
	var fx_offset: Vector2 = wd.hit_effect_offset_override
	if fx_offset == Vector2.ZERO and "hurt_effect_offset" in target:
		fx_offset = target.hurt_effect_offset
	VX_ANIM_SPRITE.play_scene(wd.hit_effect_anim, target.global_position, map_root, 10.0, hf, fx_offset)


func _record_chapter_hit(hp_before: float, hp_after: float, target: Node, crit: bool) -> void:
	if _p == null or not _p.is_inside_tree():
		return
	var st: PlayerState = _state()
	if st == null:
		return
	var chapter_stats: Node = _p.get_node_or_null("/root/ChapterStats")
	if chapter_stats == null:
		return
	var actual_damage: float = maxf(0.0, hp_before - hp_after)
	if chapter_stats.has_method("record_damage_dealt"):
		chapter_stats.record_damage_dealt(st.seat_index, actual_damage)
	if hp_before > 0.0 and hp_after <= 0.0:
		if chapter_stats.has_method("record_kill"):
			chapter_stats.record_kill(st.seat_index, crit, target, true)
		ACHIEVEMENTS.on_kill(st.seat_index, false)


func _roll_weapon_crit(wd: WeaponData) -> bool:
	if wd == null or wd.critical_rate <= 0.0:
		return false
	if wd.critical_rate >= 100.0:
		return true
	return randf() * 100.0 < wd.critical_rate


## 命中音效：与通用近战同音量增益（ELEMENT_FX.HIT_SOUND_VOLUME_DB = +5dB）。
func _play_hit_sfx(stream: AudioStream) -> void:
	if stream == null or _p == null:
		return
	var tree: SceneTree = _p.get_tree()
	if tree == null:
		return
	Global.play_sfx_managed(stream, MAP_SCENE_QUERY.get_map_root(tree), false, 1.0,
		Vector2.INF, ELEMENT_FX.HIT_SOUND_VOLUME_DB)


## 角色切换 / 死亡 / 复活时清掉所有临时状态（不丢 PlayerState 里的蓄力层数）。
func reset_transient() -> void:
	_slash_stage = 0
	_combo_index = -1
	_combo_weapon = null
	_combo_expire_msec = 0
	_combo_ready_msec = 0
	_showdown_buffered = false
	_showdown_started_unannounced = false
	_last_combo_cast = {}
	_max_bed_waves.clear()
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


## 攻击判定矩形的调试绘制节点（红色半透明填充 + 亮红描边）。
class AttackRectDebug extends Node2D:
	var rect_cells: Vector2i = Vector2i(3, 1)
	var dir: Vector2 = Vector2.DOWN
	var cell_size: float = 32.0

	func _draw() -> void:
		var d: Vector2 = dir.normalized() if dir.length() > 0.001 else Vector2.DOWN
		var l: Vector2 = Vector2(-d.y, d.x)
		var half_w: float = float(rect_cells.x) * cell_size * 0.5
		var near_d: float = cell_size * 0.5
		var far_d: float = float(rect_cells.y) * cell_size + cell_size * 0.5
		var pts: PackedVector2Array = PackedVector2Array([
			-l * half_w + d * near_d,
			l * half_w + d * near_d,
			l * half_w + d * far_d,
			-l * half_w + d * far_d,
		])
		draw_colored_polygon(pts, Color(1.0, 0.15, 0.15, 0.28))
		var outline: PackedVector2Array = PackedVector2Array([pts[0], pts[1], pts[2], pts[3], pts[0]])
		draw_polyline(outline, Color(1.0, 0.25, 0.25, 0.95), 2.0)
