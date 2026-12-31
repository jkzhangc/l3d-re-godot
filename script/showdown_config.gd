extends Resource

## ── 架构定位 ──
## 系统：武器数据 ｜ 层：数据（Resource）
## 职责：描述「搓招连段（ショウダウン）」的节奏、判定、伤害与表现配置：
##       前摇 / 段间隔 / 收招时长 / 半径 / 逐段伤害倍率 / 击退硬直，
##       以及角色攻击动作序列（行走图 + char_sequence + 每帧时长）与斩击图集（fx_sheet + 序列 + 偏移）。
## 依赖：被 WeaponData.showdown 引用（留空 = 该武器不能搓招）；由 player_sakuya_service 读取执行；
##       物品编辑器「编辑 / 节奏预览」面板可逐项微调，并打开「动作图预览 / 微调」（同连段预览）。
## 说明：搓招输入 = 武器连段第 2 段结束前按推击键，第 2 段动作结束时发动本连段。

@export_group("节奏（毫秒）")
## 前摇/蓄势时长：0 到此时刻之间只蓄势不命中（普通形态可被受击打断；觉醒中不可打断）；
## 第 1 段命中也在这一刻。原作约 0.8 秒（4+4 段 WAIT 0.1）。
@export_range(0, 5000, 10) var startup_msec: int = 800
## 两段命中之间的间隔（毫秒）。改小 = 连斩更密更快。
@export_range(20, 2000, 10) var hit_interval_msec: int = 220
## 前摇结束后到收招（无敌结束、动作锁定解除）的总时长（毫秒）。
## 若小于「最后一段命中时刻 + 一个段间隔」会自动兜底延长，避免命中还没打完就解锁。
@export_range(0, 8000, 10) var total_msec: int = 1450

@export_group("判定与伤害")
## 每段判定半径（像素，圆心 = 玩家面前 1 格 = 朝向前方 32px）。
@export_range(0, 1000, 1) var radius: float = 122.0
## 每段伤害倍率（数组长度 = 段数，默认 6 段：前 5 段 2.0、末段 4.0）：
## 最终伤害 = 武器攻击力 × 觉醒/攻击倍率 × 本倍率。
@export var hit_damage_mults: Array[float] = [2.0, 2.0, 2.0, 2.0, 2.0, 4.0]
## 末段击退力度（像素/秒，0 = 不击退）。
@export_range(0, 2000, 10) var knockback: float = 460.0
## 末段击退硬直时间（秒）。
@export_range(0, 3, 0.01) var knockback_stun: float = 0.45
## 每段命中后的普通硬直时间（秒）。
@export_range(0, 3, 0.01) var stun: float = 0.5

@export_group("角色攻击动作（行走图）")
## 本连段专用角色动作行走图（可选）：留空 → 角色默认（咲夜 = CharacterData.sakuya_showdown_pose_texture / 咲夜セット近接武器B）。
@export var walk_texture: Texture2D = null
## 角色动作序列（char_idx 序列；默认 [6,7,7,3,3,0] = 蓄势 6 → 双持 7 → 劈 3 → 收 0）。
@export var char_sequence: Array[int] = [6, 7, 7, 3, 3, 0]
## 角色动作每帧时长（毫秒）。
@export_range(20, 1000, 10) var char_frame_msec: int = 140
## 角色动作是否循环（false = 播完停在末帧到整段结束）。
@export var char_loop: bool = true

@export_group("斩击图集表现")
## 本连段斩击图集（列 = 帧，行 = 方向：下/左/右/上）；留空 → 角色默认（赤姫ショウダウン(剣)_attack1）。
@export var fx_sheet: Texture2D = null
## 斩击图集列数（默认 4 列）。
@export_range(1, 16, 1) var fx_cols: int = 4
## 斩击图集行数（行 = 方向，默认 4 行：下/左/右/上）。
@export_range(1, 8, 1) var fx_rows: int = 4
## 图集播放的列序列（列号从 0 开始）。
@export var fx_frames: Array[int] = [0, 0, 1, 1, 2, 2, 3, 3]
## 图集每帧时长（毫秒）。
@export_range(20, 1000, 5) var fx_frame_msec: int = 135
## 图集是否循环播放。
@export var fx_loop: bool = true
## 统一偏移（像素）：挂在玩家身体中心（玩家原点 + (0,-16)）上；逐帧/按步没填的帧用它。
@export var fx_offset: Vector2 = Vector2.ZERO
## 逐帧偏移（旧字段，与 fx_frames 同下标）：不分角色/方向，仅作兜底。
@export var fx_frame_offsets: Array[Vector2] = []
## 角色基线偏移（四方向）：键 = 角色 id（如 sakuya），值 = WeaponEffectOffsets（down/left/right/up）。
@export var fx_char_offsets: Dictionary = {}
## 按步号的四方向偏移：键 = `<角色id>:<步号>`（如 sakuya:0），或 `*:<步号>` 表示所有角色共用；
## 值 = WeaponEffectOffsets。命中优先级：`角色:步号` → `*:步号` → fx_char_offsets[角色] → fx_frame_offsets[步号] → fx_offset → (0,0)。
@export var fx_step_offsets: Dictionary = {}


## 段数（= hit_damage_mults 长度，至少 1 段）。
func get_hit_count() -> int:
	return maxi(1, hit_damage_mults.size())


## 第 index 段的伤害倍率（越界取末项）。
func get_damage_mult(index: int) -> float:
	if hit_damage_mults.is_empty():
		return 1.0
	return hit_damage_mults[clampi(index, 0, hit_damage_mults.size() - 1)]


## 收招总时长的有效值（兜底覆盖最后一段命中 + 一个段间隔）。
func get_effective_total_msec() -> int:
	var interval: int = maxi(1, hit_interval_msec)
	return maxi(maxi(0, total_msec), (get_hit_count() - 1) * interval + interval)


## 从发动开始到收招结束的整段时间（前摇 + 有效收招总时长，毫秒）。
func get_full_duration_msec() -> int:
	return maxi(0, startup_msec) + get_effective_total_msec()


## ── 斩击图集偏移解析（与 MeleeComboStage 同一套规则/字段名）──
func resolve_fx_offset(char_key: String, step: int) -> Dictionary:
	if step >= 0:
		if not char_key.is_empty():
			var exact: String = "%s:%d" % [char_key, step]
			if fx_step_offsets.get(exact) is WeaponEffectOffsets:
				return {"offs": fx_step_offsets[exact] as WeaponEffectOffsets, "source": "step"}
		var wild: String = "*:%d" % step
		if fx_step_offsets.get(wild) is WeaponEffectOffsets:
			return {"offs": fx_step_offsets[wild] as WeaponEffectOffsets, "source": "any"}
	if not char_key.is_empty() and fx_char_offsets.get(char_key) is WeaponEffectOffsets:
		return {"offs": fx_char_offsets[char_key] as WeaponEffectOffsets, "source": "char"}
	if step >= 0 and step < fx_frame_offsets.size():
		return {"offs": null, "source": "frame"}
	if fx_offset != Vector2.ZERO:
		return {"offs": null, "source": "legacy"}
	return {"offs": null, "source": "none"}


func get_fx_offset(char_key: String, facing: int, step: int) -> Vector2:
	var src: Dictionary = resolve_fx_offset(char_key, step)
	var offs: WeaponEffectOffsets = src.get("offs") as WeaponEffectOffsets
	if offs != null:
		return offs.get_offset(facing)
	if str(src.get("source", "")) == "frame":
		return fx_frame_offsets[clampi(step, 0, fx_frame_offsets.size() - 1)]
	return fx_offset


func get_fx_offset_source(char_key: String, step: int) -> String:
	return str(resolve_fx_offset(char_key, step).get("source", "none"))


func resolve_fx_offsets(char_key: String, facing: int) -> Array[Vector2]:
	var count: int = maxi(fx_frames.size(), fx_frame_offsets.size())
	var out: Array[Vector2] = []
	for i: int in count:
		out.append(get_fx_offset(char_key, facing, i))
	return out
