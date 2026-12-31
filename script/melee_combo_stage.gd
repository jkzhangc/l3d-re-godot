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
## 本段角色动作序列：实际行走图（见 walk_texture / 角色 weapon_walk_textures）上的 char_idx 序列。
@export var char_sequence: Array[int] = []
## 角色动作每帧时长（毫秒）。
@export var char_frame_msec: int = 90
## 可选：本段专用角色行走图；留空则回退「角色 weapon_walk_textures[武器状态名] → 武器 weapon_walk_texture」。
@export var walk_texture: Texture2D = null

@export_group("斩击图集表现")
## 本段斩击图集（3 列 × 4 行 / 或 4 列 × 4 行，由 fx_cols / fx_rows 指定）。
@export var fx_sheet: Texture2D = null
## 炎强化（イクシード / 炎状态）时替换的图集；留空则沿用 fx_sheet。
@export var fx_fire_sheet: Texture2D = null
## 斩击图集列数（普通斩 3 列；ショウダウン系 4 列）。
@export var fx_cols: int = 3
## 斩击图集行数（行 = 方向，顺序与角色行走图一致：下/左/右/上）。
@export var fx_rows: int = 4
## 图集播放的列序列（列号从 0 开始）。
@export var fx_frames: Array[int] = [0, 1, 2]
## 图集每帧时长（毫秒）。
@export var fx_frame_msec: int = 60
## 统一偏移（像素）：挂在玩家身体中心（玩家原点 + (0,-16)）上；逐帧偏移没填的帧用它。
@export var fx_offset: Vector2 = Vector2.ZERO
## 逐帧偏移（可选，与 fx_frames 同下标）：某帧有 Vector2 条目就用它播该帧的图集位置，
## 缺省/越界的帧沿用 fx_offset。物品编辑器「动作图预览」里拖动图集即逐帧写入。
@export var fx_frame_offsets: Array[Vector2] = []

@export_group("音效")
## 起手/挥空音效。
@export var attack_sfx: AudioStream = null
## 炎强化时额外播放的音效（留空不播）。
@export var fire_sfx: AudioStream = null
