class_name MeleeComboStage
extends Resource

## ── 架构定位 ──
## 系统：武器数据 ｜ 层：数据（Resource）
## 职责：描述「专属近战连段」其中一段的全部配置：伤害倍率、判定矩形、前后摇、
##       角色行走图动作序列、斩击图集、音效、击退/硬直。
## 依赖：被 WeaponData.melee_combo_stages 引用；由 player_sakuya_service 读取执行。
## 说明：创意工坊角色/武器可直接在检查器里逐段配置，无需改代码。

@export_group("伤害与判定")
## 本段伤害倍率：最终伤害 = 角色有效攻击 × 本倍率 ×（觉醒时角色 virus_melee_mult）。
@export var damage_mult: float = 1.0
## 本段是否启用额外增伤（例如「第 3 斩伤害提高」）。
@export var damage_bonus_enabled: bool = false
## 增伤百分比：50 = 本段伤害 +50%（仅在 damage_bonus_enabled 开启时生效；乘在 damage_mult 之上）。
@export var damage_bonus_percent: float = 0.0
## 攻击判定矩形（单位：格）：x = 正前方横向宽度（格数，居中），y = 前方纵深（格数）。
## 例：普通红后 (3,1) = 面前 3 格宽 × 1 格深；觉醒赤姫 (3,2) = 3 格宽 × 2 格深。
@export var range_cells: Vector2i = Vector2i(3, 1)
## 命中帧（相对起手）的延迟（毫秒）。
@export var startup_msec: int = 100
## 本段动作总时长（毫秒）：期间不能接下一段/不能触发其它攻击。
@export var total_msec: int = 300
## 本段结束后保持连段阶段的时间（毫秒）：超过这段时间没按下攻击键就重置连段，
## 下一次从第 1 段重新开始（2026-12-31 用户定稿：0.1 秒 = 100）。
@export var chain_window_msec: int = 100
## 本段击退距离（像素，0 = 无击退）。
@export var knockback: float = 0.0
## 击退后的硬直时间（秒）。
@export var knockback_stun: float = 0.0
## 命中后的普通硬直时间（秒）。
@export var stun: float = 0.35

@export_group("角色动作（行走图）")
## 本段专用角色行走图（可选）：留空则回退「角色 weapon_walk_textures[武器状态名] → 武器 weapon_walk_texture」。
@export var walk_texture: Texture2D = null
## 本段角色动作序列：实际行走图（见 walk_texture / 角色 weapon_walk_textures）上的 char_idx 序列。
@export var char_sequence: Array[int] = []
## 角色动作每帧时长（毫秒）。
@export var char_frame_msec: int = 90

@export_group("斩击图集表现")
## 本段斩击图集（3 列 × 4 行 / 或 4 列 × 4 行，由 fx_cols / fx_rows 指定）。
@export var fx_sheet: Texture2D = null
## 炎强化（イクシード / 炎状态）时替换的图集；留空则沿用 fx_sheet。
@export var fx_fire_sheet: Texture2D = null
## 斩击图集列数（普通斩 3 列；ショウダウン系 4 列）。
@export var fx_cols: int = 3
## 斩击图集行数（行 = 方向，顺序与角色行走图一致：下/左/右/上）。
@export var fx_rows: int = 4
## 角色动作步号 → 图集列号（键 = char_sequence 的下标/步号，0 起；值 = 图集列，0 起，可重复）。
## 空 = 按步号顺序（第 0 步→第 0 列、第 1 步→第 1 列……超出列数取末列）；
## 非空 = 图集列只跟字典走（缺键的步不显示图集）。
@export var fx_seq_cols: Dictionary = {}
## 统一偏移（像素）：挂在玩家身体中心（玩家原点 + (0,-16)）上；逐帧偏移没填的帧用它。
## （旧字段：不分角色/方向。新配置请用 fx_char_offsets / fx_step_offsets；本字段仅作兜底。）
@export var fx_offset: Vector2 = Vector2.ZERO
## 逐帧偏移（可选，按步号下标）：某步有 Vector2 条目就用它播该步的图集位置，
## 缺省/越界的步沿用 fx_offset。（旧字段：不分角色/方向，仅作兜底。）
@export var fx_frame_offsets: Array[Vector2] = []
## 角色基线偏移（四方向）：键 = 角色 id（CharacterData.get_character_key()，如 sakuya），
## 值 = WeaponEffectOffsets（down/left/right/up）。该角色所有步共用这份底稿。
@export var fx_char_offsets: Dictionary = {}
## 按步号的四方向偏移（与武器「偏移预览」同款）：键 = `<角色id>:<步号>`（如 sakuya:0），
## 或 `*:<步号>` 表示所有角色共用该步；值 = WeaponEffectOffsets（四方向）。
## 步号 = 角色动作步号（char_sequence 下标，同时决定图集列）。
## 命中优先级：`角色:步号` → `*:步号` → fx_char_offsets[角色] → fx_frame_offsets[步号] → fx_offset → (0,0)。
@export var fx_step_offsets: Dictionary = {}

@export_group("音效")
## 起手/挥空音效。
@export var attack_sfx: AudioStream = null
## 炎强化时额外播放的音效（留空不播）。
@export var fire_sfx: AudioStream = null


## 解析某角色某一步的偏移来源。返回 {offs: WeaponEffectOffsets|null, source: String}。
## source：`step` = 角色:步号 / `any` = *:步号 / `char` = 角色基线 /
##         `frame` = 旧逐帧 fx_frame_offsets[步号] / `legacy` = 旧统一 fx_offset / `none` = 全零。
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


## 该角色该方向第 step 步（图集帧下标）的最终偏移。
func get_fx_offset(char_key: String, facing: int, step: int) -> Vector2:
	var src: Dictionary = resolve_fx_offset(char_key, step)
	var offs: WeaponEffectOffsets = src.get("offs") as WeaponEffectOffsets
	if offs != null:
		return offs.get_offset(facing)
	if str(src.get("source", "")) == "frame":
		return fx_frame_offsets[clampi(step, 0, fx_frame_offsets.size() - 1)]
	return fx_offset


## 偏移来源（同 resolve_fx_offset 的 source），编辑器用来显示「当前值从哪一层来」。
func get_fx_offset_source(char_key: String, step: int) -> String:
	return str(resolve_fx_offset(char_key, step).get("source", "none"))


## 运行时用：按当前角色 + 朝向解析出逐步偏移数组（count < 0 时取 char_sequence / fx_frame_offsets 的较大项数）。
## 每步都按「角色:步号 → *:步号 → 角色基线 → 旧逐帧 → 旧统一 → 零」解析。
func resolve_fx_offsets(char_key: String, facing: int, count: int = -1) -> Array[Vector2]:
	if count < 0:
		count = maxi(char_sequence.size(), fx_frame_offsets.size())
	var out: Array[Vector2] = []
	for i: int in count:
		out.append(get_fx_offset(char_key, facing, i))
	return out


## 第 step 步（角色动作步号）应显示的图集列号；-1 = 这一步不显示图集。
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
