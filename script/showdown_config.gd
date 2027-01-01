extends Resource

const SHOWDOWN_FX_ENTRY := preload("res://script/showdown_fx_entry.gd")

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
## 本连段专用角色动作行走图（可选，单张兜底）：留空 → 角色默认（咲夜 = CharacterData.sakuya_showdown_pose_texture / 咲夜セット近接武器B）。
## 配了 walk_sheets 时以 walk_sheets 为准。
@export var walk_texture: Texture2D = null
## 多张角色行走图（可加任意多张，可在 char_frame_sheets 里任意重复选用）。
@export var walk_sheets: Array[Texture2D] = []
## 角色动作序列（char_idx 序列；默认 [6,7,7,3,3,0] = 蓄势 6 → 双持 7 → 劈 3 → 收 0）。
@export var char_sequence: Array[int] = [6, 7, 7, 3, 3, 0]
## 角色动作每帧时长（毫秒）。
@export_range(20, 1000, 10) var char_frame_msec: int = 140
## 角色动作是否循环（false = 播完停在末帧到整段结束）。
@export var char_loop: bool = true
## 逐帧用哪张行走图（与 char_sequence 同下标，值 = walk_sheets 下标，可重复，如 [0,0,1,0,2,2]）：
## 留空 = 全部第 0 张；下标越界按最后一张。
@export var char_frame_sheets: Array[int] = []

@export_group("斩击图集表现")
## 本连段斩击图集（列 = 帧，行 = 方向：下/左/右/上）；留空 → 角色默认（赤姫ショウダウン(剣)_attack1）。
@export var fx_sheet: Texture2D = null
## 斩击图集列数（默认 4 列）。
@export_range(1, 16, 1) var fx_cols: int = 4
## 斩击图集行数（行 = 方向，默认 4 行：下/左/右/上）。
@export_range(1, 8, 1) var fx_rows: int = 4
## 角色动作步号 → 图集列号（键 = char_sequence 下标，0 起；值 = 图集列，0 起，可重复）。
## 空 = 按步号顺序（第 0 步→第 0 列、第 1 步→第 1 列……超出列数取末列）；
## 非空 = 图集列只跟字典走（缺键的步不显示）。多图集轮换时各条目用各自的 seq_cols。
@export var fx_seq_cols: Dictionary = {}
## 统一偏移（像素）：挂在玩家身体中心（玩家原点 + (0,-16)）上；逐帧/按步没填的帧用它。
@export var fx_offset: Vector2 = Vector2.ZERO
## 逐帧偏移（按步号下标，与角色动作步号对应）：不分角色/方向，仅作兜底。
@export var fx_frame_offsets: Array[Vector2] = []
## 角色基线偏移（四方向）：键 = 角色 id（如 sakuya），值 = WeaponEffectOffsets（down/left/right/up）。
@export var fx_char_offsets: Dictionary = {}
## 按步号的四方向偏移：键 = `<角色id>:<步号>`（如 sakuya:0），或 `*:<步号>` 表示所有角色共用；
## 值 = WeaponEffectOffsets。命中优先级：`角色:步号` → `*:步号` → fx_char_offsets[角色] → fx_frame_offsets[步号] → fx_offset → (0,0)。
@export var fx_step_offsets: Dictionary = {}

@export_group("斩击图集轮换（多图集轮流）")
## 段 → 图集条目下标序列（0 起，可重复；如 [0,2,0,1] = 第 1 段第 1 条、第 2 段第 3 条、第 3 段第 1 条……）：
## 有填时完全按它走（可重复、可跳着用、可一直用同一条）；留空 = 自动轮流 / 条目 hit_indices。
@export var fx_sequence: Array[int] = []
## 多张图集按段轮流表现（如原作 6 段轮换 剣 / 炎剣 / Ｎソード 三套）。
## 留空 = 沿用上面的单张 `fx_sheet` 表现（整段循环播放）；
## 非空 = 每段命中按条目出现：优先按 `fx_sequence` 逐段指定（可重复，如 [0,0,1,2,1]），
## `fx_sequence` 留空时回退条目 `hit_indices`（填了 = 只在列出的段出现）与自动轮流（第 i 段取第 i % 条目数 个）。
## 单条目的图集/列行/帧序列/时长/偏移全部独立配置。
@export var fx_entries: Array[SHOWDOWN_FX_ENTRY] = []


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


func resolve_fx_offsets(char_key: String, facing: int, count: int = -1) -> Array[Vector2]:
	if count < 0:
		count = maxi(char_sequence.size(), fx_frame_offsets.size())
	var out: Array[Vector2] = []
	for i: int in count:
		out.append(get_fx_offset(char_key, facing, i))
	return out


## 第 step 步（角色动作步号）单张 fx_sheet 应显示的图集列号；-1 = 这一步不显示。
## fx_seq_cols 为空 → 按步号顺序取列（第 0 步→第 0 列…超出列数取末列）；非空 → 缺键返回 -1。
func get_fx_col_for_step(step: int) -> int:
	if step < 0:
		return -1
	var max_col: int = maxi(0, fx_cols - 1)
	if fx_seq_cols.is_empty():
		return clampi(step, 0, max_col)
	if not fx_seq_cols.has(step):
		return -1
	return clampi(int(fx_seq_cols[step]), 0, max_col)


## 有效轮换条目（过滤 null）。
func get_fx_entries() -> Array:
	var out: Array = []
	for e: Variant in fx_entries:
		if e != null:
			out.append(e)
	return out


## 是否启用多图集轮换（有至少一条有效条目）。
func has_fx_cycle() -> bool:
	return not get_fx_entries().is_empty()


## 逐帧解析角色行走图（返回与 char_sequence 等长的 Texture2D 数组）。
## 优先级：walk_sheets[char_frame_sheets[i]]（越界按最后一张）→ walk_texture → default_tex。
func get_walk_frame_textures(default_tex: Texture2D, frame_count: int = -1) -> Array:
	var count: int = frame_count if frame_count >= 0 else maxi(1, char_sequence.size())
	var out: Array = []
	var sheets: Array = []
	for t: Variant in walk_sheets:
		if t is Texture2D:
			sheets.append(t as Texture2D)
	for i: int in count:
		var tex: Texture2D = null
		if not sheets.is_empty():
			var si: int = 0
			if i < char_frame_sheets.size():
				si = clampi(char_frame_sheets[i], 0, sheets.size() - 1)
			tex = sheets[si]
		if tex == null:
			tex = walk_texture if walk_texture != null else default_tex
		out.append(tex)
	return out


## 第 hit_index 段（0 起）应出现的轮换条目（按 fx_entries 顺序）。
## 规则：配了 fx_sequence 就完全按它（下标 0 起，可重复，越界按最后一条）；
## 否则命中 hit_indices 的显式条目全收 + hit_indices 为空的条目自动轮流（按自动条目序号取模）。
func get_fx_entries_for_hit(hit_index: int) -> Array:
	var entries: Array = get_fx_entries()
	if entries.is_empty():
		return []
	if not fx_sequence.is_empty():
		var sel: int = clampi(fx_sequence[hit_index % fx_sequence.size()], 0, entries.size() - 1)
		return [entries[sel]]
	return _get_fx_entries_for_hit_legacy(hit_index, entries)


func _get_fx_entries_for_hit_legacy(hit_index: int, entries: Array) -> Array:
	var explicit_hits: Array = []
	var auto_entries: Array = []
	for e: Variant in entries:
		var idx_list: Array = e.get("hit_indices") as Array if e.get("hit_indices") is Array else []
		if idx_list.is_empty():
			auto_entries.append(e)
		elif idx_list.has(hit_index):
			explicit_hits.append(e)
	if not auto_entries.is_empty():
		explicit_hits.append(auto_entries[hit_index % auto_entries.size()])
	return explicit_hits
