extends Resource

## ── 架构定位 ──
## 系统：武器数据 ｜ 层：数据（Resource）
## 职责：搓招连段（ショウダウン）斩击图集轮换条目：一张图集 + 步号→列号字典，可配多条轮流使用。
## 依赖：被 ShowdownConfig.fx_entries 引用；运行期 player_sakuya_service._play_showdown_visuals
##       与预览 script/tools/showdown_preview.gd / combo_preview.gd 读取；物品编辑器「搓招连段」面板列表编辑。
## 说明：原作 6 段依次轮换多套图集（剣 / 炎剣 / Ｎソード 等）；hit_indices 留空 = 按段自动轮流。
##       图集列**只按 seq_cols 字典（角色动作步号 → 图集列号）走**，没有帧时长 / 延迟 / 持续等定时配置；
##       存活跟随角色动作时间轴，直到连段结束被清掉（不会自己按帧数消失）。

@export_group("图集")
## 斩击图集（列 = 帧，行 = 方向：下/左/右/上）；留空 = 用 ShowdownConfig 的默认/单张图集。
@export var sheet: Texture2D = null
## 图集列数。
@export_range(1, 16, 1) var cols: int = 4
## 图集行数（行 = 方向）。
@export_range(1, 8, 1) var rows: int = 4
## 角色动作步号 → 图集列号（键 = char_sequence 的下标/步号，0 起；值 = 图集列号，0 起，可重复）。
## 空 = 按步号顺序（第 0 步→第 0 列、第 1 步→第 1 列……超出列数取末列）；
## 非空 = 图集列只跟字典走（第 k 步显示 seq_cols[k] 列，缺键的步不显示这张图集）；
## 命中前的连续映射步（如命中上一帧的蓄势列）也会在命中前就显示（见 ShowdownConfig.get_fx_entry_appear_step）。
@export var seq_cols: Dictionary = {}

@export_group("时机")
## 适用段（0 起，逗号分隔，如 `0, 2`）：指定后仅这些段出现本条目；
## 留空 = 自动轮流（第 0 段用第 1 条、第 1 段用第 2 条……按条目数取模）。
@export var hit_indices: Array[int] = []

@export_group("偏移")
## 统一偏移（像素，相对玩家身体中心）：逐帧/按步/方向都没配时用它。
@export var offset: Vector2 = Vector2.ZERO
## 逐帧偏移（按步号下标，与角色动作步号对应）：不分角色/方向，仅作兜底。
@export var frame_offsets: Array[Vector2] = []
## 角色基线偏移（四方向）：键 = 角色 id（如 sakuya），值 = WeaponEffectOffsets（down/left/right/up）。
@export var char_offsets: Dictionary = {}
## 按步号的四方向偏移：键 = `<角色id>:<步号>`（如 sakuya:0），或 `*:<步号>` 所有角色共用；
## 值 = WeaponEffectOffsets。优先级：`角色:步号` → `*:步号` → char_offsets[角色] → frame_offsets[步号] → offset → (0,0)。
@export var step_offsets: Dictionary = {}


## 第 step 步（角色动作步号）应显示的图集列号；-1 = 这一步不显示本图集。
## seq_cols 为空 → 按步号顺序取列（第 0 步→第 0 列…超出列数取末列）；
## seq_cols 非空 → 只认字典，缺键的步返回 -1。
func get_col_for_step(step: int) -> int:
	if step < 0:
		return -1
	var max_col: int = maxi(0, cols - 1)
	if seq_cols.is_empty():
		return clampi(step, 0, max_col)
	if not seq_cols.has(step):
		return -1
	return clampi(int(seq_cols[step]), 0, max_col)


## 是否适用第 hit_index 段。自动轮流由 ShowdownConfig.get_fx_entries_for_hit 统一算。
func matches_hit(hit_index: int) -> bool:
	return hit_indices.has(hit_index)


## ── 图集偏移解析（与 ShowdownConfig / MeleeComboStage 同一套规则）──
func resolve_fx_offset(char_key: String, step: int) -> Dictionary:
	if step >= 0:
		if not char_key.is_empty():
			var exact: String = "%s:%d" % [char_key, step]
			if step_offsets.get(exact) is WeaponEffectOffsets:
				return {"offs": step_offsets[exact] as WeaponEffectOffsets, "source": "step"}
		var wild: String = "*:%d" % step
		if step_offsets.get(wild) is WeaponEffectOffsets:
			return {"offs": step_offsets[wild] as WeaponEffectOffsets, "source": "any"}
	if not char_key.is_empty() and char_offsets.get(char_key) is WeaponEffectOffsets:
		return {"offs": char_offsets[char_key] as WeaponEffectOffsets, "source": "char"}
	if step >= 0 and step < frame_offsets.size():
		return {"offs": null, "source": "frame"}
	if offset != Vector2.ZERO:
		return {"offs": null, "source": "legacy"}
	return {"offs": null, "source": "none"}


func get_fx_offset(char_key: String, facing: int, step: int) -> Vector2:
	var src: Dictionary = resolve_fx_offset(char_key, step)
	var offs: WeaponEffectOffsets = src.get("offs") as WeaponEffectOffsets
	if offs != null:
		return offs.get_offset(facing)
	if str(src.get("source", "")) == "frame":
		return frame_offsets[clampi(step, 0, frame_offsets.size() - 1)]
	return offset


func get_fx_offset_source(char_key: String, step: int) -> String:
	return str(resolve_fx_offset(char_key, step).get("source", "none"))


## 按步号解析逐步偏移数组（count < 0 时取 seq_cols / frame_offsets 的较大项数）。
func resolve_fx_offsets(char_key: String, facing: int, count: int = -1) -> Array[Vector2]:
	if count < 0:
		count = maxi(seq_cols.size(), frame_offsets.size())
	var out: Array[Vector2] = []
	for i: int in count:
		out.append(get_fx_offset(char_key, facing, i))
	return out
