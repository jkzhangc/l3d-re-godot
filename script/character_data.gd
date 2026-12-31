class_name CharacterData extends Resource

## ── 架构定位 ──
## 系统：角色数据 ｜ 层：数据（Resource）
## 联机：角色表须 Host 校验后广播
## 职责：角色配置：基础属性与成长率、初始装备、行走/跑步/死亡精灵表、逐武器行走图（举起/攻击）、武器槽限制、枪口与特效偏移。
## 依赖：被 Player、CharacterCatalog、玩家状态读取

## 角色参数数据 — 可在检查器中可视化编辑

@export_group("基础属性")
## 角色显示名（安全屋台词 / 存档 / 选择界面）
@export var character_name: String = "のび太"
## 稳定数据键（如 "nobita"）。武器侧的「按角色子弹发射点偏移」等按角色配置的数据用它做键；
## 留空则回退 tres 文件名（character_nobita.tres → nobita）。
@export var character_id: String = ""
## 未完成角色：仅在调试构建且 Global.debug_enabled 开启时出现在选角/联机目录。
@export var debug_only: bool = false
## 女性角色标记。成就「三流色情片」（ハンターγ 丸呑み 女性）靠它判定 ——
## 不要用名字字符串猜：将来加 聖奈 / 咲夜 等角色时在这里勾上即可。
@export var is_female: bool = false
## 背包数量（2026-10-29）：普通角色 1 个；スネ夫 = 2（被动「バックパック」）。
## 每个背包提供「左起第 1 格 / 第 2 格」两个武器格；切换背包 = 交换两套武器。
@export_range(1, 2, 1) var backpack_count: int = 1
## 初始等级
@export var level: int = 1
## 最大 HP
@export var max_hp: int = 100
## 最大 MP
@export var max_mp: int = 50
@export var max_tp: int = 100                  ## TP（技能点/气力，后续技能系统使用）

@export_group("TP 回复")
@export var tp_regen_amount: int = 1           ## 每次自动回复的 TP 量
@export var tp_regen_interval: float = 5.0     ## 每隔多少秒自动回复一次（0=不自动回复）

@export_group("战斗属性")
## 基础攻击力
@export var base_attack: int = 15
## 基础防御力
@export var base_defense: int = 5
## 受伤倍率，0.5 表示承受一半伤害。
@export_range(0.0, 5.0, 0.05) var incoming_damage_scale: float = 1.0
## 基础移动速度倍率（1.0 = 标准）
@export var base_speed: float = 1.0
@export var critical_rate: float = 0.05    ## 暴击率 (0~1)
@export var critical_damage: float = 1.5    ## 暴击倍率

@export_group("初始装备")
## 角色出生自带的主武器。未配置时 PlayerState 统一发放手枪，
## 保证单机与联机每个角色出场都有一把可举起的武器。
@export var initial_weapon: WeaponData = null
## 空副槽时由当前形态提供，不参与掉落或装备存档。
@export var innate_secondary: WeaponData

@export_group("成长率")
## 每级 HP 成长
@export var hp_growth: int = 10
## 每级 MP 成长
@export var mp_growth: int = 5
## 每级攻击成长
@export var atk_growth: int = 3
## 每级防御成长
@export var def_growth: int = 2

@export_group("外观")
## 头像图。★RM2K3 的 FaceSet 惯例是**一张图装多个头像**的网格（本项目 art/Face/ 的
## 素材均为 384×384，4 列 × 4 行，每格 96×96），用 portrait_index 挑其中一格。
@export var portrait: Texture2D
## 头像在头像表里的**格号**。★索引规则与行走图一致：`index = 行 × 列数 + 列`（从 0 起，
## 一行 portrait_grid_cols 个）。设 0 即左上角第一个头像。只有一格时该值被忽略。
@export var portrait_index: int = 0
## 头像表每行几个头像（列数）。
@export var portrait_grid_cols: int = 4
## 头像表共几行。
@export var portrait_grid_rows: int = 4
@export var walk_texture: Texture2D          ## 行走图精灵表
@export var walk_char_index: int = 0         ## 行走图角色索引
## 步行动画帧时长（秒）。0 = 按全局基准与 walk_speed 自动算（2026-09-15：
## duration = 0.18 × 150 / walk_speed，默认即 0.18）；>0 = 手动固定。
@export var walk_frame_duration: float = 0.0
@export var run_texture: Texture2D           ## 跑步图精灵表
@export var run_char_index: int = 1          ## 跑步图角色索引
## 跑步动画帧时长（秒）。0 = 按全局基准与 run_speed 自动算（默认 250 速 → 0.108s）；>0 = 手动固定。
@export var run_frame_duration: float = 0.0
@export var death_texture: Texture2D         ## 死亡图精灵表（留空回退 walk_texture）
@export var death_char_index: int = 7        ## 死亡角色索引

@export_group("武器行走图")
## 每个武器状态名 → 该角色在此武器下的行走图精灵表
## 键=weapon_state_name（如 "Pistol"/"Knife"），值=Texture2D
## 若某武器的键不存在，渲染时回退到 WeaponData.weapon_walk_texture
@export var weapon_walk_textures: Dictionary = {}
## 每个武器状态名 → 该角色在此武器下的**攻击行走图**精灵表
## 键=weapon_state_name（如 "Pistol"/"Knife"），值=Texture2D
## 攻击时优先用它 → 回退 WeaponData.weapon_attack_walk_texture → 再回退举起武器行走图。
## 与 weapon_walk_textures 完全同构，只是只在攻击（含攻击后动画）期间生效。
@export var weapon_attack_walk_textures: Dictionary = {}

@export_group("投掷物行走图")
## 该角色在投掷物举起行走图（ThrowableData.held_walk_texture）中的角色索引
@export var throwable_walk_char_idx: int = 0

@export_group("武器限制")
## 允许使用的主武器 item_id 列表。空数组=所有主武器允许
@export var allowed_primary_weapons: Array[String] = []
## 允许使用的副武器 item_id 列表。空数组=所有副武器允许
@export var allowed_secondary_weapons: Array[String] = []
## ★武器锁定（2026-11-17 用户需求）：true = 该角色的武器**不可丢弃、也不可被拾取物替换**。
## 用于「专属武器」角色（哆啦A梦的空气炮）。与上面的白名单互补：
##   白名单管「能拿什么」，本开关管「现有武器能不能动」。
## 落地：player_death_service / network_world 的「丢弃全部武器」直接跳过；
##       weapon_pickup 的形状提示与长按进度都不出现（等价于「不能拿」）。
@export var weapon_locked: bool = false

@export_group("空手（槽位无武器）")
## 空手举拳时使用的行走图精灵表。
## 布局与武器行走图完全一致：4 方向 × 角色格 × 3 帧；char_idx 与指虎同口径
## （举起/放下 = 1，攻击 = 4→5→5，见 `object/player_fists.tres`）。
## 留空 → 回退 `weapon_walk_textures["Fists"]` → 再回退武器自带通用近战图。
@export var fist_walk_texture: Texture2D

@export_group("推击行走图")
## 角色通用的推击行走图精灵表（武器 shove_walk_texture 和 shove_walk_textures 都为空时回退到这里）
@export var shove_walk_texture: Texture2D
## 每个武器状态名 → 该角色在此武器下的推击行走图精灵表
## 键=weapon_state_name（如 "Pistol"/"Knife"），值=Texture2D
## 若某武器的键不存在，回退到 shove_walk_texture
@export var shove_walk_textures: Dictionary = {}

@export_group("推击疲劳")
## 连续推击多少次后进入冷却（0=禁用疲劳系统）
@export var shove_fatigue_limit: int = 3
## 疲劳冷却时长（秒）
@export var shove_cooldown_duration: float = 2.0
## 停止推击多久后重置疲劳计数（秒）
@export var shove_fatigue_reset_time: float = 3.0

@export_group("推击默认动作序列")
## 角色默认推击动作序列（char_idx，行走图见 shove_walk_texture / shove_walk_textures）。
## 留空 → 沿用武器自己的 shove_char_sequence（旧行为）；非空 → 该角色所有武器共用这套推击动作。
@export var shove_char_sequence: Array[int] = []
## 推击动画**每帧**等待时间（秒），与 shove_char_sequence 一一对应；
## 空/条目不足的下标回退 shove_frame_duration（配置方式同武器攻击序列）。
@export var shove_frame_durations: Array[float] = []
## 推击动画统一帧时长兜底（秒）：shove_frame_durations 覆盖不到的下标用它。
@export var shove_frame_duration: float = 0.05

@export_group("选择界面")
## 角色选择界面使用的小头像（如未设置则用 portrait）
@export var select_portrait: Texture2D
## 选择界面图标行走图（未设置时界面回退到默认图标表）
@export var select_icon_sheet: Texture2D
## 图标行走图中的角色索引（横向第几组三帧，0~3）
@export var select_icon_index: int = 0
## 图标行走图的朝向行（0=下 1=左 2=右 3=上；这张表不同朝向行指向不同角色）
@export var select_icon_direction: int = 0

@export_group("音效")
@export var hurt_sound: AudioStream = null   ## 受伤音效
@export var death_sound: AudioStream = null  ## 死亡音效

@export_group("安全屋台词")
## 到达安全屋后的随机台词。章节总结会显示当前操作角色的一句。
@export var safehouse_lines: Array[String] = []

@export_group("技能")
## 角色拥有的技能列表（SkillData 资源）。SA 主动技 = command_trigger 填 "SA键" 的条目。
@export var skills: Array[SkillData] = []

@export_group("说明书设定（L3D 原作 §6）")
## 反击类型：见切成功后触发的反击招式（原作每角色专属）。
## punch=拳打（のび太/スネ夫）、heavy=强打（ジャイアン/聖奈）、issen=一闪·超Push+即死（静香/出木杉/健治）、
## high_kick=ハイキック（咲夜：超Push + 回复 TP2）。
@export_enum("none", "punch", "heavy", "issen", "high_kick") var counter_type: String = "none"
## 反击音效（见切成功触发反击时播放，如 静香_カウンター１）。留空=不播放。
@export var counter_sound: AudioStream = null

@export_group("见切动画（见切成功时播放，配置方式同举枪动画）")
## 见切时切换到的行走图精灵表（576×512 同布局；空 = 回退推击图/反撃套）。
@export var mukiri_walk_texture: Texture2D
## 见切动画的角色索引序列（char_idx，图上第几组姿态；空=不播动画）。
@export var mukiri_char_sequence: Array[int] = []
## 每帧持续时间（秒）；条目不足时用默认 0.08。
@export var mukiri_frame_durations: Array[float] = []
## 看护：自己使用治疗品时，全队玩家同时回复相同 HP。
@export var nursing: bool = false
## スプレー+1：急救喷雾携带上限 +1 并开局自带一瓶（喷雾库存系统接入后生效）。
@export var spray_plus_one: bool = false
## コマンドー：机枪/散弹/马格南攻击后无硬直（跳过攻击后动画）。
@export var commando: bool = false
## デモリション：投掷爆炸类无发射硬直（投掷状态接入后生效）。
@export var demolition: bool = false
## 怪力（かいりき）：近战武器攻击后无硬直（跳过攻击后动画）。
@export var kairiki: bool = false
## 安雄魂（原作 §6「グレネード安雄」）：TP10 发动，**5 秒内每次受到的伤害固定为 1**；
## 生效中可再发动，每次 +5 秒（时长叠加，HUD 显示 ×N）。
## 发动键与「覚醒」共用（構え中按覚醒键）：安雄没有覚醒，同一颗键走这条分支。
## 说明书「可换人传递」→ 状态挂在**玩家实体**上（`Player._soul_shield_until_msec`），换座位不丢。
@export var yasuo_soul: bool = false
## 自爆无效体质（原作 §6）：**自己打出的爆炸**（榴弹 / 火箭 / 手雷）不伤自己。
## 只免疫「爆炸 + 来源是自己」，队友的爆炸照样会伤 —— 与原作「零距离爆破战术」一致。
@export var self_blast_immune: bool = false

## ── 覚醒コマンド（原作：構え中 Z+X）──
## 觉醒类型。none = 该角色没有觉醒（原作我方四人只有のび太有）。
## concentrated_fire = 集中射撃（のび太）：发动中 TP 缓慢消耗，射击威力上升，
## 子弹附带即死・怯み（对 tank_enemies 组 Boss 无效 → 伤害 ×1.5 + 怯み）。
## virus = ウィルス活性化（咲夜）：发动中持续消耗 TP，格斗威力 ×virus_melee_mult、
## 受伤 ×virus_incoming_scale、每秒回复 virus_hp_regen_per_sec HP。
@export_enum("none", "concentrated_fire", "form", "virus") var awaken_type: String = "none"
## 目标角色独立配置外观与 skills。沿用座位血量、TP 和背包。
@export var awaken_form: CharacterData
## 变身形态是否允许在未举武器时发动（仅普通 form 类型生效；咲夜的 virus 类型单独放行）。
@export var form_allow_unarmed: bool = false


@export_group("咲夜（原作联动角色机制）")
## 挑発：举着武器且辅助品槽为空时，按辅助品键发动；附近每个敌人回复 TP。
@export var taunt_enabled: bool = false
## 挑発每命中一个敌人格回复的 TP 点数。
@export var taunt_tp_per_enemy: int = 5
## （旧版）挑発圆形半径（像素）；现改为按网格格数判定，保留仅为兼容旧数据。
@export var taunt_radius: float = 120.0
## （旧版）挑発最多计入的敌人数；现改为逐格无上限，保留仅为兼容旧数据。
@export var taunt_max_targets: int = 6
## 伤害积攒 TP：对敌造成伤害累计达到该阈值回复 1 TP（ウィルス活性化中不积攒）。
## 0 = 禁用（普通角色保持原有的定时自动回复）。
@export var tp_gain_damage_threshold: float = 0.0
## イクシード：レッドクイーン攻击前丢弃（E）蓄力，每层让下一次斩击变为炎属性强化斩。
@export var exceed_max_charges: int = 3
## ウィルス活性化（觉醒）数值。
@export var virus_melee_mult: float = 3.0
## 觉醒中受到伤害的倍率（0.5 = 只受一半伤害）。
@export var virus_incoming_scale: float = 0.5
## 觉醒中每秒回复的 HP 点数。
@export var virus_hp_regen_per_sec: float = 4.0
## 觉醒中每秒消耗的 TP 点数（耗尽后自动解除觉醒）。
@export var virus_tp_drain_per_sec: float = 4.0
## 二刀流（咲夜同时持有打刀与固定レッドクイーン时的伤害倍率）。
@export var dual_blade_damage_mult: float = 1.25
## 覚醒「ウィルス活性化」形态切换后的两个专属武器（原作 #446：1295 ON 时
## 右手赤姫 + 左手閻魔刀刃）：
##   · awaken_main_weapon   = 右手主武器「赤姫」（替换 secondary 槽的レッドクイーン）
##   · awaken_offhand_weapon = 左手副武器「閻魔刀」（觉醒中占用 primary 槽、只做副手表现）
## 觉醒结束后自动还原原本的レッドクイーン与槽位。
@export var awaken_main_weapon: WeaponData = null
## 觉醒形态切换后左手副武器（咲夜：閻魔刀マキシマム；只做副手表现与第一格武器）。
@export var awaken_offhand_weapon: WeaponData = null


@export_group("咲夜：技能表现与参数（数据驱动）")
## 挑発动作行走图（原作 咲夜セット挑発）。
@export var sakuya_taunt_texture: Texture2D = null
## デビルブリンガー抓取姿态行走图；留空回退单持近接武器图。
@export var sakuya_grab_pose_texture: Texture2D = null
## 投掷动作行走图；留空回退单持近接武器图。
@export var sakuya_throw_pose_texture: Texture2D = null
## 单持近战角色行走图（普通红后三连 / 抓取等默认姿态）；留空回退 WeaponData.weapon_walk_texture。
@export var sakuya_single_blade_texture: Texture2D = null
## 双持角色行走图（觉醒赤姫+閻魔刀三连等）；留空回退 WeaponData.weapon_walk_texture。
@export var sakuya_dual_blade_texture: Texture2D = null
## ショウダウン 斩击图集（4 列 × 4 行）。
@export var sakuya_showdown_fx_sheet: Texture2D = null
## ショウダウン 炎强化斩击图集（4 列 × 4 行）。
@export var sakuya_showdown_fire_fx_sheet: Texture2D = null
## ショウダウン 双持姿态行走图。
@export var sakuya_showdown_pose_texture: Texture2D = null
## マキシマムベッド 蓝色剑气图（顺序按 Godot FaceDir：下 / 左 / 右 / 上）。
@export var sakuya_max_bed_textures: Array[Texture2D] = []
## MAXBED 蓄力三档所需按住时长（毫秒）。
@export var sakuya_max_bed_tier_msec: Array[int] = [500, 1000, 1500]
## MAXBED 三档伤害倍率（相对角色有效攻击；觉醒时再乘 virus_melee_mult）。
@export var sakuya_max_bed_tier_damage_mult: Array[float] = [0.8333333, 1.6666666, 3.3333333]
## MAXBED 三档剑气前进距离（格）：原作 1/2 档 5 格，满蓄 5 道并行 25 格。
@export var sakuya_max_bed_tier_range_cells: Array[int] = [5, 5, 25]
## MAXBED 三档并行的剑气道数（1 = 单发 3 格宽；5 = 中心 + 左右各 1/2 格偏移，5 道并行）。
@export var sakuya_max_bed_tier_lanes: Array[int] = [1, 1, 5]
## 剑气前进速度（像素/秒）。
@export var sakuya_max_bed_wave_speed: float = 420.0
## 单道剑气判定宽度（格，居中）。
@export var sakuya_max_bed_wave_width_cells: int = 3
## 挑発判定：以自身格为中心 ±taunt_range_cells 的方形去掉中心格；每格有敌全体 +TP。
@export var taunt_range_cells: int = 2
## 挑発判定的一格像素大小（本作标准格 = 32px）。
@export var taunt_cell_size_px: float = 32.0


func can_awaken_unarmed() -> bool:
	## 咲夜「ウィルス活性化」：未举武器也能按觉醒键发动（原作 Z+X 同按不要求构え）；
	## 发动后由咲夜服务自动举起第一格武器（閻魔刀マキシマム）。其它 virus 角色（哆啦A梦）维持原规则。
	if character_id == "sakuya" and awaken_type == "virus":
		return true
	return awaken_type == "form" and form_allow_unarmed and awaken_form != null


@export_group("变身形态（form 专用）")
## 变身后每秒消耗的 TP 点数。
@export_range(0, 999) var form_tp_cost: int = 35
## 变身持续时间（秒）。
@export_range(0.1, 600.0) var form_duration: float = 40.0
## 是否锁定为单人操作形态（例如某角色变身期间切换限制）。
@export var lock_solo_switch: bool = false
## 非空时需队内有指定角色并在最高难度通关战役。
@export var unlock_party_id: String = ""
## 变身形态替换/强化的武器 item_id（留空 = 不替换武器）。
@export var enhanced_weapon_id: String = ""
## 变身形态下的武器威力倍率（1.0 = 不变）。
@export_range(0.1, 10.0) var weapon_power_scale: float = 1.0
## 变身形态下的武器射速/时间倍率（1.0 = 不变）。
@export_range(0.1, 10.0) var weapon_time_scale: float = 1.0

# ═══════════════════════════════════════
# 运行时 HP（不保存到 .tres，由存档系统管理）
# ═══════════════════════════════════════
var current_hp: float = 0.0
var current_tp: int = 0


## 初始化运行时 HP 为最大 HP
func init_runtime_hp() -> void:
	current_hp = float(get_effective_max_hp())


## 初始化运行时 TP 为最大 TP
func init_runtime_tp() -> void:
	current_tp = get_effective_max_tp()


## 受到伤害，返回是否死亡
func take_damage(damage: float) -> bool:
	current_hp = maxf(0.0, current_hp - damage)
	return current_hp <= 0.0


## 恢复 HP
func heal(amount: float) -> void:
	current_hp = minf(float(get_effective_max_hp()), current_hp + amount)


## 计算当前等级的实际属性
func get_effective_attack() -> int:
	return base_attack + (level - 1) * atk_growth


func get_effective_defense() -> int:
	return base_defense + (level - 1) * def_growth


func get_effective_max_hp() -> int:
	return max_hp + (level - 1) * hp_growth


func get_effective_max_mp() -> int:
	return max_mp + (level - 1) * mp_growth


func get_effective_max_tp() -> int:
	return max_tp


## 获取该角色的武器行走图纹理
## weapon_state_name: WeaponData.weapon_state_name（如 "Pistol"/"Knife"/"FireAxe"）
## 返回 Texture2D 或 null（null 表示回退到 WeaponData 的 weapon_walk_texture）
func get_weapon_walk_texture(weapon_state_name: String) -> Texture2D:
	if weapon_walk_textures.has(weapon_state_name):
		return weapon_walk_textures[weapon_state_name] as Texture2D
	return null


## 获取该角色在指定武器下的**攻击行走图**（按武器状态名查找）。
## 返回 null 表示未配置 → 调用方回退 WeaponData.weapon_attack_walk_texture
## → 再回退举起武器行走图。
func get_weapon_attack_walk_texture(weapon_state_name: String) -> Texture2D:
	if weapon_attack_walk_textures.has(weapon_state_name):
		return weapon_attack_walk_textures[weapon_state_name] as Texture2D
	return null


## 获取该角色的推击行走图纹理（按武器状态名查找，回退到通用推击图）
func get_shove_walk_texture(weapon_state_name: String) -> Texture2D:
	if shove_walk_textures.has(weapon_state_name):
		return shove_walk_textures[weapon_state_name] as Texture2D
	return shove_walk_texture


## 推击动作序列：角色配了默认推击序列（shove_char_sequence 非空）就用它（覆盖武器配置）；
## 否则回退武器自己的 shove_char_sequence。
func resolve_shove_sequence(wd: WeaponData) -> Array[int]:
	if not shove_char_sequence.is_empty():
		return shove_char_sequence
	return wd.get_shove_char_sequence() if wd != null else []


## 推击第 seq_idx 帧等待秒数：用角色默认序列时取角色的逐帧表 → 不足回退 shove_frame_duration；
## 未配置默认序列则回退武器配置。
func resolve_shove_frame_duration(wd: WeaponData, seq_idx: int) -> float:
	if not shove_char_sequence.is_empty():
		if seq_idx >= 0 and seq_idx < shove_frame_durations.size():
			return maxf(shove_frame_durations[seq_idx], 0.01)
		return maxf(shove_frame_duration, 0.01)
	return wd.get_shove_frame_duration(seq_idx) if wd != null else maxf(shove_frame_duration, 0.01)


## 推击整段时长（秒）：按解析后的序列逐帧求和。
func resolve_shove_total_duration(wd: WeaponData) -> float:
	var seq: Array[int] = resolve_shove_sequence(wd)
	var total: float = 0.0
	for index: int in range(seq.size()):
		total += resolve_shove_frame_duration(wd, index)
	return total


## 推击命中帧之前的累计延迟（秒）= 前 shove_hit_at_sequence_idx 帧时长之和。
func resolve_shove_hit_delay(wd: WeaponData) -> float:
	var seq: Array[int] = resolve_shove_sequence(wd)
	var hit_idx: int = wd.shove_hit_at_sequence_idx if wd != null else 0
	var upto: int = clampi(hit_idx, 0, seq.size())
	var total: float = 0.0
	for index: int in range(upto):
		total += resolve_shove_frame_duration(wd, index)
	return total


## 空手（拳）的行走图：专用字段优先，其次 weapon_walk_textures["Fists"]。
## 返回 null = 未配 → 调用方回退 `player_fists.tres` 的通用近战图。
func get_fist_walk_texture() -> Texture2D:
	if fist_walk_texture != null:
		return fist_walk_texture
	return get_weapon_walk_texture("Fists")


## 检查该角色是否可以使用指定武器
## wd: WeaponData 资源
## 两道关：① Inspector 里的主/副武器白名单（非空即启用）
##         ② **必须画了这把武器的行走图** —— 见 has_weapon_walk_art()
func can_use_weapon(wd: WeaponData) -> bool:
	if not wd:
		return false
	var restrictions: Array[String]
	if wd.weapon_slot == WeaponData.WeaponSlot.PRIMARY:
		restrictions = allowed_primary_weapons
	else:
		restrictions = allowed_secondary_weapons
	if not restrictions.is_empty() and not restrictions.has(wd.item_id):
		return false
	return has_weapon_walk_art(wd)


## 本角色是否画了这把武器的**行走图**（2026-11-04 用户定稿口径）。
##
## 【为什么用「有没有图」当可用性判据】
## 角色举起武器时用的是**角色专属**的武器行走图（`weapon_walk_textures[状态名]`）；
## 没有时渲染会回退 `WeaponData.weapon_walk_texture` —— 那张图是**按大雄画的**，
## 于是小夫捡起 M202 四联火箭会整只变成大雄（玩家实测）。与其猜一张「近似的图」，
## 不如直接不允许拾取：**没画 = 不许拿**。
##
## 例外：武器自带的是「通用近战身体」（文件名带 近战 / 近接）时，四个角色共用同一张，
## 这是设计如此（近战武器基本都靠这张图），不能一刀切禁掉。
func has_weapon_walk_art(wd: WeaponData) -> bool:
	if wd == null:
		return true
	if wd.weapon_state_name.is_empty():
		return true
	if get_weapon_walk_texture(wd.weapon_state_name) != null:
		return true
	return wd.is_generic_melee_body(wd.weapon_walk_texture)


## 稳定数据键：优先 character_id，留空回退 tres 文件名（character_nobita.tres → nobita）。
## 供「按角色」配置的资源做字典键（如 WeaponData.bullet_spawn_offsets / attack_effect_offsets）。
func get_character_key() -> String:
	if not character_id.is_empty():
		return character_id
	if resource_path and not resource_path.is_empty():
		return resource_path.get_file().get_basename()
	return character_name


## 取「按 portrait_index 裁好」的头像纹理，供台词窗口 / 名牌等直接用。
## 未设头像返回 null；网格只有一格时原样返回整图；索引越界会钳到最后一格（不返回空纹理）。
func portrait_texture() -> Texture2D:
	if portrait == null:
		return null
	var cols: int = maxi(1, portrait_grid_cols)
	var rows: int = maxi(1, portrait_grid_rows)
	var total: int = cols * rows
	if total <= 1:
		return portrait
	var idx: int = clampi(portrait_index, 0, total - 1)
	var img_size: Vector2 = portrait.get_size()
	var cell: Vector2 = Vector2(img_size.x / float(cols), img_size.y / float(rows))
	var atlas := AtlasTexture.new()
	atlas.atlas = portrait
	atlas.region = Rect2(
		Vector2(float(idx % cols) * cell.x, float(idx / cols) * cell.y), cell)
	return atlas
