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

@export_group("时序（毫秒）")
## 前摇时长：发动后到开始播放动作序列与图集之前；前摇期间不播放动作序列与图集序列
## （普通形态可被受击打断；觉醒中不可打断）；第 1 段命中也只会落在动作序列开始之后。
@export_range(0, 5000, 10) var startup_msec: int = 800
## 后摇时长：动作序列播完后继续保持最后一帧动作序列与图集序列的时间
## （之后解除动作锁定与无敌）。
@export_range(0, 8000, 10) var recovery_msec: int = 600
## 默认单个序列帧持续时长（毫秒）：角色动作序列与图集序列都按它逐帧推进。
## 整段总时长自动计算 = 前摇 + 动作序列步数 × 本时长 + 后摇，不需要也不能手填。
@export_range(20, 1000, 10) var frame_msec: int = 140
## 命中帧（动作序列步号数组，0 起）：在列出的每一步触发一段命中；每项按顺序对应
## `hit_damage_mults` 的倍率（越界取末项）。留空 = 按段数自动均分到动作序列各步。
## 段数 = 本数组条数（留空时取 `hit_damage_mults` 条数）。
@export var hit_frames: Array[int] = []

@export_group("判定与伤害")
## 每段判定半径（像素，圆心 = 玩家面前 1 格 = 朝向前方 32px）。
@export_range(0, 1000, 1) var radius: float = 122.0
## 每段伤害倍率（默认 6 段：前 5 段 2.0、末段 4.0）：
## 最终伤害 = 武器攻击力 × 觉醒/攻击倍率 × 本倍率；段数取命中帧条数（见 hit_frames）。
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
## 每步时长 = 时序里的默认单帧时长 frame_msec；步号同时用于命中帧（hit_frames）与图集列映射。
@export var char_sequence: Array[int] = [6, 7, 7, 3, 3, 0]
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
## 留空 = 沿用上面的单张 `fx_sheet` 表现（整段跟随动作序列播放）；
## 非空 = 每段命中按条目出现：优先按 `fx_sequence` 逐段指定（可重复，如 [0,0,1,2,1]），
## `fx_sequence` 留空时回退条目 `hit_indices`（填了 = 只在列出的段出现）与自动轮流（第 i 段取第 i % 条目数 个）。
## 单条目的图集/列行/帧序列/偏移全部独立配置。
@export var fx_entries: Array[SHOWDOWN_FX_ENTRY] = []

## 实际用于播放的角色动作序列（空 → 旧默认 6 步）。
func get_effective_char_sequence() -> Array[int]:
	if not char_sequence.is_empty():
		return char_sequence
	return [6, 7, 7, 3, 3, 0]


## 默认单个序列帧持续时长（毫秒，至少 1）。
func get_frame_msec() -> int:
	return maxi(1, frame_msec)


## 动作序列步数（至少 1）。
func get_sequence_frame_count() -> int:
	return maxi(1, get_effective_char_sequence().size())


## 动作序列整段播放时长（步数 × 默认单帧时长，毫秒）。
func get_sequence_duration_msec() -> int:
	return get_sequence_frame_count() * get_frame_msec()


## 命中段数：填了 hit_frames 就按它的条数；留空回退 hit_damage_mults 条数（至少 1）。
func get_hit_count() -> int:
	if not hit_frames.is_empty():
		return hit_frames.size()
	return maxi(1, hit_damage_mults.size())


## 第 hit_index 段命中发生在动作序列的第几步（0 起）。
## 填了 hit_frames → 钳制到序列范围内的该值；留空 → 按段数均分到序列各步。
func get_hit_frame(hit_index: int) -> int:
	var frame_count: int = get_sequence_frame_count()
	var count: int = get_hit_count()
	if not hit_frames.is_empty():
		var fi: int = clampi(hit_index, 0, hit_frames.size() - 1)
		return clampi(hit_frames[fi], 0, frame_count - 1)
	var i: int = clampi(hit_index, 0, count - 1)
	return clampi(int(i * frame_count / count), 0, frame_count - 1)


## 第 hit_index 段命中的时刻（毫秒，相对发动时刻 = 前摇 + 命中帧步号 × 每帧时长）。
func get_hit_time_msec(hit_index: int) -> int:
	return maxi(0, startup_msec) + get_hit_frame(hit_index) * get_frame_msec()


## 整段总时长（毫秒，自动计算）= 前摇 + 动作序列步数 × 单帧时长 + 后摇。
func get_full_duration_msec() -> int:
	return maxi(0, startup_msec) + get_sequence_duration_msec() + maxi(0, recovery_msec)


## 第 index 段的伤害倍率（越界取末项）。
func get_damage_mult(index: int) -> float:
	if hit_damage_mults.is_empty():
		return 1.0
	return hit_damage_mults[clampi(index, 0, hit_damage_mults.size() - 1)]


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
		count = maxi(get_sequence_frame_count(), fx_frame_offsets.size())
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
	var count: int = frame_count if frame_count >= 0 else maxi(1, get_effective_char_sequence().size())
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


## 第 hit_index 段的轮换条目从哪一步（角色动作步号）开始显示：
## 默认 = 命中帧步号；条目 seq_cols 映射了命中前连续的前序步（蓄势/挥出帧）时，
## 一并从最早那个连续映射步开始显示 —— 否则「命中上一帧的图集」会被命中时刻挡掉、永远不出现。
## seq_cols 为空（按步号顺序取列）→ 不提前，仍在命中帧出现。
func get_fx_entry_appear_step(hit_index: int, entry: Resource) -> int:
	var hit_step: int = get_hit_frame(hit_index)
	if entry == null:
		return hit_step
	var sc_v: Variant = entry.get("seq_cols")
	if not (sc_v is Dictionary) or (sc_v as Dictionary).is_empty():
		return hit_step
	var seq_cols: Dictionary = sc_v as Dictionary
	var step: int = hit_step
	while step > 0 and seq_cols.has(step - 1):
		step -= 1
	return step


## 第 hit_index 段条目的出现时刻（毫秒，相对发动时刻）：开始显示步号 × 单帧时长 + 前摇。
func get_fx_entry_appear_msec(hit_index: int, entry: Resource) -> int:
	return maxi(0, startup_msec) + get_fx_entry_appear_step(hit_index, entry) * get_frame_msec()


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
