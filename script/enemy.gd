extends CharacterBody2D

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：敌人实体 ｜ 层：玩法（CharacterBody2D）
## 联机：Host 权威 / Client 表现
## 职责：敌人实体：属性与外观配置、视野判定、受击/击退/死亡表现、尸体管理与联机表现接口；AI 规则交由 Enemy/*State。
## 依赖：StateMachine、EnemyChaseState、NetworkWorld（联机）


## Host 伤害判定完成后由 NetworkWorld 转发给客户端的纯表现事件。
signal network_damage_applied(damage: float, position: Vector2, is_headshot: bool, backstab: bool)
## Host：正面抗性「無効」表现转发（2026-09-25）。0 伤害**走不了** network_damage_applied
## （那条通道在 NetworkWorld 侧有 `damage > 0.0` 闸），于是客户端永远看不到弹开/「無効」飘字
## —— 用户实测「红色猎杀者正面无敌提示文字客户端不显示」。
signal network_block_applied(position: Vector2)

## 死亡信号（2026-09-15）：_die() 是全部死亡路径的唯一入口，在这里发一次。
## 挂点用途：HoldoutMachine 杀怪式（KILL_COUNT）击杀计数等。
signal died(enemy: Node)

## 敵人 — CharacterBody2D + AI 状态机
##
## VX Ace 精灵渲染（与玩家相同逻辑）
##
## 单机或联机 Host 执行目标搜索、寻路、攻击判定、受伤、击退和死亡；Client 只应用
## NetworkWorld 快照并播放受击表现。敌人参数来自场景/白名单，不能由客户端 RPC 提供。
## enemy.gd 管实体生命周期与表现，Enemy/*State.gd 管状态机规则。
# ═══════════════════════════════════════
# 精灵帧常量
# ═══════════════════════════════════════
## 【2026-10-08】帧常量的**唯一真源**已随渲染逻辑移到 enemy_sprite_renderer.gd；
## 这里做转发别名，避免两处各写一份导致漂移（enemy 侧仍有 _on_animation_timer_timeout
## 用到 WALK_SEQUENCE.size()）。
const FRAME_W: int = SpriteRenderer.FRAME_W
const FRAME_H: int = SpriteRenderer.FRAME_H
const CHARS_PER_ROW: int = SpriteRenderer.CHARS_PER_ROW
const DIRECTIONS: int = SpriteRenderer.DIRECTIONS
const WALK_SEQUENCE: Array[int] = SpriteRenderer.WALK_SEQUENCE
const STAND_FRAME: int = SpriteRenderer.STAND_FRAME
const DIR_ROWS: Array[int] = SpriteRenderer.DIR_ROWS
const DAMAGE_SOURCE_COOLDOWN_MSEC: int = 1000  ## 同一伤害源对当前敌人的重复命中冷却（毫秒）
## ★敌人死亡掉落（2026-10-01 用户需求：原作里敌人死后会掉药品/武器）。
## 只由单机 / Host 权威侧调用；掉落物落进 ground_pickup 组，由 NetworkWorld 收编后同步给 Client。
const LOOT_DROPPER := preload("res://script/director/loot_dropper.gd")
## 成就系统入口（preload 常量而不是 class_name：本项目 class_name 不进全局类缓存）。
const ACHIEVEMENTS := preload("res://script/achievements.gd")
## 特效动画播放器（舌头攻击 Client 表现用）。
const VX_ANIM := preload("res://script/vx_anim_sprite.gd")
## 精灵渲染服务（2026-10-08 拆分：渲染逻辑抽到 enemy_sprite_renderer.gd，本文件保留转发门面）。
## ⚠ 用 preload 常量而非 class_name（见 MEMORY「class_name 不跨文件」）。
const SpriteRenderer := preload("res://script/enemy_sprite_renderer.gd")
## 调试可视化服务（2026-10-08 拆分：调试绘制抽到 enemy_debug_drawer.gd）。
const DebugDrawer := preload("res://script/enemy_debug_drawer.gd")

## 帧尺寸覆盖（0 = 用默认 48×64）。
##
## 背景：项目常量帧尺寸是 RM VX Ace 标准 48×64。但部分素材（如 T-002 暴君，
## 单帧 128×144）是放大版精灵表，直接按 48×64 切会错位。VX 规格本身不限定像素
## 尺寸，只要求「每角色格 = 3 帧 × 4 方向」，因此帧宽高由素材反算：
##     frame_w = texture_width  / (CHARS_PER_ROW * 3)
##     frame_h = texture_height / (DIRECTIONS * 2)
## 新增放大版素材时填 0，让 _sync_frame_size_to_texture() 自动推断即可。
@export_group("外观 — 帧尺寸（放大版素材）")
## 单帧宽（px）。0 = 自动按 48。
@export var sprite_frame_w: int = 0
## 单帧高（px）。0 = 自动按 64。
@export var sprite_frame_h: int = 0

@export_group("外观 — 附加动作表（特感）")
## 攻击动作表（独立贴图）。非空时攻击状态自动切到这张表。
## 配合 attack_char_sequence 指定该表内的角色格索引。
@export var attack_texture: Texture2D = null
## 死亡动作表（独立贴图）。非空时死亡状态自动切到这张表。
@export var death_texture: Texture2D = null
## 死亡动画使用的角色格索引（death_texture 内）。-1 = 用 death_char_index 默认值。
@export var death_texture_char_index: int = -1

enum FaceDir { DOWN = 0, LEFT = 1, RIGHT = 2, UP = 3 }

# ═══════════════════════════════════════
# 导出参数
# ═══════════════════════════════════════
@export_group("属性")
@export var max_hp: float = 100.0
@export var move_speed: float = 120.0
@export var attack_damage: float = 10.0
## 攻击属性（WeaponData.Element：0=无 1=炎 2=雷 3=氷 4=酸）。酸命中玩家触发「削り」。
@export var attack_element: int = 0
## Heat 攻击（原作 §4.6，如 Hunter 系"首狩り"）：命中玩家 → Heat 状态
## （禁止见切/反击、TP 停止回复、Guts 停止）+ 削り。
@export var attack_causes_heat: bool = false
@export var attack_range: Vector2 = Vector2(80, 64)  ## 攻击触发矩形（宽×高），跟随朝向旋转，玩家进入则攻击
@export var attack_range_forward_offset: float = 20.0     ## 攻击触发矩形前方偏移
@export var attack_hit_range: Vector2 = Vector2(48, 32)  ## 攻击判定矩形（宽×高）
@export var attack_hit_forward_offset: float = 28.0       ## 攻击判定前方偏移
@export var attack_cooldown_frames: int = 30              ## 攻击后摇帧数（≈0.5秒@60fps）

# ── 步行/跑步双移动模式（暴君・猎杀者，2026-09-13 用户指定）──
## 远距离 = 跑步逼近（切 run_char_index 行 + run_speed），近距离 = 步行。
## 素材索引映射（用户钦定）：T-002 body 表 跑步=索引0/走路=索引1；
## ハンター1 走路=索引0/跑步=索引1。-1 = 无跑步模式（普通丧尸/女巫不注入）。
@export_group("跑步模式（特感）")
@export var run_char_index: int = -1        ## 跑步行走图角色索引（-1 = 禁用）
@export var run_speed: float = 0.0          ## 跑步移速（px/s，0 = 禁用）
@export var run_trigger_distance: float = 0.0  ## 超过该距离切跑步（0 = 默认 320；带回滞）

@export_group("受击碰撞体")
@export var hurtbox_size: Vector2 = Vector2(28, 44)  ## 受击碰撞体尺寸
@export var hurtbox_offset: Vector2 = Vector2(0, -8)  ## 受击碰撞体偏移（相对角色原点）

@export_group("外观")
@export var walk_texture: Texture2D            ## 精灵表
@export var walk_char_index: int = 0           ## 角色索引
## 行走动画帧时长（秒）。0 = 按移动速度自动算（2026-09-15 默认：
## duration = 0.18 × 150 / move_speed，速度越快帧间隔越短，含跑步/狂暴换速）；
## >0 = 手动固定（个别怪微调用）。ZombieVariant 注入 >0 同样视为手动固定。
@export var walk_frame_duration: float = 0.0
@export var initial_facing: int = FaceDir.DOWN

@export_group("视野")
@export var vision_angle: float = 90.0         ## 视野角度（度）
@export var vision_range: float = 200.0        ## 视野距离（像素）

@export_group("初始行为")
## 一登场就进入追击：跳过 Idle 徘徊与 Discover 提示，开场立即锁定最近的存活玩家。
## 特感（Hunter 系 / 女巫）与 Tank 使用 —— 它们不是"路过时才注意到你"的杂兵，
## 而是带着压迫感登场的威胁，不该在玩家面前漫无目的地游荡或先发一个"!"。
## 普通僵尸保持 false（保留"发现玩家"的节奏缓冲与街道巡逻感）。
@export var starts_in_chase: bool = false
## 开场锁定的目标距离上限（px）。0 = 不限距离，直接锁最近的存活玩家。
## 需要"只在玩家接近到某距离才立刻警觉"时填正值。
@export var chase_acquire_range: float = 0.0

## 登场即追击是否已成功锁定目标（成功后退订重试）。
var _chase_acquired: bool = false

@export_group("蹭墙 / 拐角平滑")
## 与玩家同一套像素级蹭墙机制（算法在 script/corner_assist.gd）：某一轴被墙面挡住时，
## 沿另一轴做限速小位移蹭过去。敌人用它解决"卡在门框/墙角上摩擦"的老问题。
@export var corner_assist_enabled: bool = true
## 侧移速度上限（像素/秒）
@export var corner_assist_speed: float = 160.0
## 侧移试探的最大距离（像素）。不要随意调大（见 player.gd 中同名参数的说明）
@export var corner_assist_max_shift: float = 16.0
## 试探步长（像素）。敌人数量多，取 4 以减少 test_move 次数
@export var corner_assist_step: float = 4.0
## 敌人没有玩家入力，侧移方向不做入力优先（固定正向优先）
@export var corner_assist_follow_input: bool = false
## 只把「图块」层（bit 1）算作静态墙面，避免被玩家/其它敌人/掉落物干扰探测
@export var corner_assist_world_mask: int = CornerAssist.WORLD_LAYER_BIT

@export_group("友军伤害")
@export var can_damage_enemies: bool = false       ## 是否可对其他敌人造成伤害（默认关闭）

@export_group("受击反馈")
## 受击反馈模式：0=闪（瞬间变色→逐渐恢复），1=渐隐（变色→渐渐消失）
@export var hit_feedback_mode: int = 0
## 受击反馈持续时间（秒）
@export var hit_feedback_duration: float = 0.5
## 受伤表现偏移（2026-09-15）：伤害数字/受击表现相对角色原点的偏移。
## 大体型敌人（T-002）原点在脚部，配 (0, -60) 一类的值把表现抬到躯干。
@export var hurt_effect_offset: Vector2 = Vector2.ZERO

@export_group("攻击动画")
@export var attack_char_sequence: Array[int] = [1, 2, 3, 1, 0]  ## 攻击动画序列
## 攻击动画每帧持续时间（秒），长度应与 attack_char_sequence 一致
## 为空时使用默认 0.1 秒
@export var attack_frame_durations: Array[float] = []
@export var hit_at_sequence_idx: int = 2       ## 在此序列索引处判定伤害（该帧时长拉长=停顿）

@export_group("死亡")
@export var death_char_index: int = 4          ## 普通死亡角色索引
@export var headshot_char_index_1: int = 5     ## 爆头死亡帧1
@export var headshot_char_index_2: int = 6     ## 爆头死亡帧2（最终保持）

@export_group("回收")
## true = 「离玩家太远就清除」的回收机制会跳过该敌人（用于必须留在原地的事件敌人）。
@export var recycle_exempt: bool = false

# ── 僵尸变体（由 Director 从 ZombieVariant 池注入，不手工编辑）──
## 狂暴形态行走图（クリムゾンヘッド）。null = 该外观没有狂暴形态。
var variant_rage_texture: Texture2D = null
var variant_rage_move_speed: float = 0.0        ## 狂暴移动速度（0 = 沿用当前值不变）
var variant_rage_attack_damage: float = 0.0     ## 狂暴攻击伤害**倍率增量**（0 = 不放大；>0 时攻击力 = 普通 × (1 + 该值)）
var variant_rage_discover_sound: AudioStream = null  ## 狂暴状态下的发现/吼叫音效
## 狂暴发现音效随机池（ZombieVariant 注入；非空时等概率抽一条）。
var variant_rage_discover_sound_pool: Array[AudioStream] = []
var variant_rage_discover_pitch: float = 1.0         ## 狂暴吼叫音调（ZombieVariant 注入，0/1=原调）
## 狂暴力竭阈值（秒）：狂暴态累计**移动**达到该值 → 力竭倒地（EnemyExhaustedState）。
## 原作说明书（enemy.html クリムゾンヘッド条）：「中身はエキストラ（一般人）であるため
## この状態で１０秒ほど走り回されると倒れてしまう」——逼玩家占位、边打边走的核心谜题。
## 0 = 该变体禁用力竭。
var variant_rage_exhaust_seconds: float = 0.0
var variant_rage_exhaust_down_seconds: float = 1.0  ## 力竭倒地时长（秒），起身直接换回普通形态（2026-11-04 改 1 秒）
var _rage: bool = false                         ## 当前是否处于狂暴（クリムゾンヘッド）形态
var _rage_elapsed: float = 0.0                 ## 狂暴态累计时间（秒），达到阈值就倒地
var _rage_exhaust_target: float = 0.0           ## 本次狂暴的力竭阈值（含 ±抖动，防同批同时倒）
var _exhausted: bool = false                    ## 是否处于力竭倒地
var _base_walk_texture: Texture2D = null        ## 变体注入前的普通行走图（set_rage(false) 恢复用）
## 附加动作表栈（特感攻击/死亡贴图）。空 = 用行走表。
var _action_texture_stack: Array[Texture2D] = []
var _action_texture_prev: Texture2D = null
var _frame_w_prev: int = 0
var _frame_h_prev: int = 0
## 死亡表现是否已切到专用死亡表（death_texture）。防快照路径重复覆盖（见 apply_death_appearance）。
var _death_appearance_applied: bool = false
## 精灵渲染服务（_ready 创建；持有本实体引用，见 script/enemy_sprite_renderer.gd）。
var _sprite_renderer: SpriteRenderer = null
## 调试可视化服务（_ready 创建；见 script/enemy_debug_drawer.gd）。
var _debug_drawer: DebugDrawer = null
## ★Client 侧死亡音效是否已播（2026-09-30 修「敌人死亡有时没有死亡音效」）。
## 见 _play_network_death_sfx_once()：
##   `apply_network_presentation` 的 is_dead 分支**只切外观、不播音效**，而
##   `apply_network_death` 开头又有 `if _is_dead: return` —— 只要死亡先被快照路径
##   （可靠世界重同步 / 死亡 RPC 到达时实体尚未注册被静默丢弃）标记，
##   `_is_dead` 就已被置位 → 后续可靠的死亡 RPC 被早退吞掉 → **这一条命永远没有死亡音效**。
var _network_death_sfx_done: bool = false
## ── 每张贴图各自的帧尺寸缓存 ──
##
## 为什么需要它：自动推断（_guess_frame_dim）只在"整表恰好 4 个角色格宽"时可靠，
## T-002 的三张表实际是 **6 列 × 4 行**，推断会得出帧高 72（= 144 的一半）→
## 每个角色都被水平腰斩。而 .tres 里 `sprite_frame_w/h` 只描述**行走表**，
## push_action_texture() 切到攻击/死亡表时会把它们清零重推，于是显式值被丢掉。
## 做法：按贴图记住"首次确定的帧尺寸"，切表时优先复用；
## 行走表则把 .tres 的显式值当作它的缓存，永远不会被推断覆盖。
var _frame_size_by_texture: Dictionary = {}
var _base_move_speed: float = 0.0
var _base_attack_damage: float = 0.0
@export var headshot_pause_frames: int = 90    ## 以 60fps 表示首帧时长，最低保持 1.5 秒
## 爆头音独立增益，不影响普通死亡/受击音效。
@export_range(-24.0, 12.0, 0.5) var headshot_sound_volume_db: float = 6.0
@export var headshot_effect: PackedScene = preload("res://anim/_rvdata_生化计划无名/anim_首とび.tscn")
## 叠加到动画自身 position_offset/cell 偏移上；不改作者原始动画资源。
@export var headshot_effect_offset: Vector2 = Vector2(0, -18)
var _headshot_effect_played: bool = false
var _network_headshot_fall_started: bool = false

@export_group("音效")
@export var hurt_sound: AudioStream = null
## 各音效可独立设置音调（2026-09-15）：1.0=原调，>1 变高、<1 变低。
@export var hurt_sound_pitch: float = 1.0
## 击中目标音效（攻击命中玩家且实际掉血时播放；起手挥击音之外的中掌声）。
## 默认 噛む（咬）＋ 音调 1.3（2026-09-15 用户定稿）。
@export var hit_target_sound: AudioStream = preload("res://sound/噛む.ogg")
@export var hit_target_sound_pitch: float = 1.3

## 正面抗性「弹开」音效（2026-09-16 用户反馈补足）：Hunter β 正面完全回避 /
## Tyrant Normalize 生效时播放，配合金色闪白 + 「無効」飘字，让玩家立刻明白
## "这个方向打不进去"（原先只有 0.08s 闪白、无音效，被读作"怪无敌/枪打不到"）。
@export var frontal_block_sound: AudioStream = preload("res://sound/コピー ～ 弾き.ogg")
@export_range(0.0, 4.0, 0.1) var frontal_block_sound_pitch: float = 1.0

# ── 属性抗性表（原作说明书 §4.5/§7：○=有抗性 ×=无抗性；默认全部无抗性=普通丧尸）──
## 酸在原作是"抗性持有者最少"的属性（实际最泛用）。
@export_group("属性抗性")
@export var resist_fire: bool = false       ## 炎抗性：不被点燃
@export var resist_lightning: bool = false  ## 雷抗性：不被感电
@export var resist_ice: bool = false        ## 氷抗性：不被冻结
@export var resist_acid: bool = false       ## 酸抗性：抗性持有者最少（预留）

# ── 属性状态参数（原作数值无公开精确值，按体感设定，Inspector 不可调）──
const BURN_STATUS := preload("res://script/burning_status.gd")
const BURN_TIME: float = BURN_STATUS.DURATION            ## 燃烧持续时间（秒）
const BURN_DPS: float = BURN_STATUS.BASE_DPS             ## 燃烧每秒掉血（燃烧中仍会攻击，非即效性）
const ELECTRO_TIME: float = 3.0         ## 感电持续时间（攻击不能，直到解除）
const FREEZE_TIME: float = 2.5          ## 冻结持续时间
const FROZEN_DMG_MULT: float = 1.5      ## 原作：冻结中受 1.5 倍伤害（"一击粉碎"的数值化）

## 普通小硬直门槛（2026-11-02 用户要求）：单次伤害 ≥ 40 的武器才打出几帧硬直。
## 手枪/冲锋枪这类低伤武器不再把敌人钉在原地；爆炸（含外圈）有自己的震慑硬直，
## 不受此闸限制；属性注入的感电/冻结在下面才结算，也不会被这道闸误清。
const HITSTUN_MIN_DAMAGE: float = 40.0
## Boss 级（`tank_enemies` 组）击退门槛：单次伤害 ≥ 200 才推得动，
## **包括爆炸与外圈**（外圈按主爆 20% 伤害算，所以普通手雷推不动 Boss）。
const BOSS_KNOCKBACK_MIN_DAMAGE: float = 200.0

## 特感（`special_enemies` 组）控制抗性（2026-11-02 用户需求）：
## 「特感受到的击退和硬直要比丧尸低」—— 击退力度 ×0.45、位移时长 ×0.6、硬直 ×0.5。
## 位移量 ≈ force × stun，合起来约为普通丧尸的 27%（爆炸 160px → 约 43px）。
## 元素注入的感电/冻结时长也走硬直倍率，否则特感被液氮冻 2.5s 一样是白给。
const SPECIAL_KNOCKBACK_FORCE_SCALE: float = 0.45
const SPECIAL_KNOCKBACK_STUN_SCALE: float = 0.6
const SPECIAL_HITSTUN_SCALE: float = 0.5

# ── 正面抗性（特感专用：Hunter β 正面枪击回避 / Tyrant Normalize）──
## 设计（2026-09-12，对齐设计总纲 §3.1）：
##   · Hunter β：`frontal_damage_mult = 0.0` + `frontal_arc_degrees = 120`
##     → 正面 120° 扇区内的枪击完全无伤，逼玩家绕背或改用格斗武器；
##   · Tyrant：`frontal_damage_mult` 用较小值（如 0.4）实现"Normalize"式硬抗，
##     单发高伤被削得更多（见 _apply_frontal_resist 的 normalize 选项）。
## 判定基于"伤害来源方向 vs 敌人当前朝向"，由 take_damage 的 direction 参数推导，
## 因此对子弹/近战/投掷全部一致，且 Host 权威下天然同步（Client 只跑表现）。
@export_group("正面抗性（特感）")
## 正面扇区内受到的伤害倍率：1.0 = 无减免（默认）；0.0 = 完全回避。
@export var frontal_damage_mult: float = 1.0
## 正面扇区半角（度）：60 = 以朝向为中心的 ±60°（合计 120°）算作"正面"。
@export var frontal_arc_degrees: float = 60.0
## Normalize 模式（Tyrant）：开启后正面伤害改为"减免固定值"而非按倍率缩放 ——
## 单发伤害越高削得越多（对齐原作"单发伤害越高削越多 → 平衡连射 vs 单发"）。
@export var frontal_normalize: bool = false
## Normalize 减免系数：实际伤害 = max(0, 伤害 - 伤害 * 本值)。
## 例如 0.6 → 100 伤只吃 40，10 伤只吃 4（高伤被削得更狠）。
@export var frontal_normalize_ratio: float = 0.6
## ★正面走位（2026-10-31 用户纠正）：猎杀者**不是无敌**，而是被正面打中时
## 会以很快的速度侧向换位（走位），让玩家难以预判 —— 但仍然朝玩家推进，不会乱走。
## >0 = 开启：正面扇区内被命中时，除了照常吃伤害，还触发一次侧向位移（力度 = 本值 px/s）。
## 0 = 关闭（绝大多数敌人）。配合 `frontal_damage_mult = 1.0` 使用（不减免）。
@export var frontal_dodge_force: float = 0.0
## 走位位移的持续时间（秒）；位移结束后立刻回 Chase 继续扑向玩家。
@export_range(0.02, 0.6, 0.01) var frontal_dodge_stun: float = 0.05
## ★闪避第二段（2026-10-31 用户补充「原作不只是侧移，还会高速往玩家身上扑一会」）：
## 侧移结束后立刻以本速度朝**最近玩家**高速突进，持续 `frontal_dodge_dash_time` 秒。
## 0 = 只侧移不突进（旧行为）。
@export var frontal_dodge_dash_force: float = 700.0
@export_range(0.03, 0.8, 0.01) var frontal_dodge_dash_time: float = 0.08

## 本次命中是否触发正面走位（_apply_frontal_resist 置位，take_damage 消费）。
var _frontal_dodge_pending: bool = false
## 走位方向左右交替（每次触发翻转，避免"总往同一边闪"被玩家算死）。
var _dodge_sign: int = 1
## 本次走位是否还要接一段「朝玩家高速突进」（由 Knockback 状态消费）。
var _dodge_dash_pending: bool = false

# ── 気まぐれ撤离（ティンダロス，2026-10-19）──
## 原作 enemy.html：「やや気まぐれなところもあり、何をしに来たのかを忘れて勝手に
## 帰ってしまうこともある」。被 SpecialEnemyData.apply_to_enemy 注入（默认关闭）。
@export_group("気まぐれ撤离（ティンダロス）")
@export var disengage_enabled: bool = false
@export var disengage_min_seconds: float = 18.0
@export var disengage_max_seconds: float = 32.0
@export var disengage_check_interval: float = 4.0
@export_range(0.0, 1.0, 0.01) var disengage_chance: float = 0.35
@export var disengage_flee_seconds: float = 2.5

# ── 属性状态运行时 ──
## 本次命中是否被正面抗性完全回避（供 take_damage 跳过"推击"分支的误打印/二次闪白，
## 但保留受击转向、Idle→Discover 等既有副作用）。2026-09-16。
var _front_blocked_this_hit: bool = false
var _burning_time: float = 0.0
var _burn_tick: float = 0.0
var _frozen_time: float = 0.0
var _electro_time: float = 0.0
@export var death_sound: AudioStream = null
## 爆头相关默认音效（2026-09-17 用户指定）：命中=首粉々、倒地=首ゴロ。tres 可逐敌覆盖。
@export var headshot_sound: AudioStream = preload("res://sound/首粉々.ogg")
@export var headshot_fall_sound: AudioStream = preload("res://sound/首ゴロ.ogg")
@export var attack_sound: AudioStream = null
@export var discover_sound: AudioStream = null
## 对应音效的音调（每音效独立；1.0=原调）
@export var death_sound_pitch: float = 1.0
@export var headshot_sound_pitch: float = 1.0
@export var headshot_fall_sound_pitch: float = 1.0
@export var attack_sound_pitch: float = 1.0
@export var discover_sound_pitch: float = 1.0

## ── 音效随机池（2026-10-29 用户需求）──
## 每个音效槽都可以再挂一组候选：**非空时等概率抽一条**，空则用上面的单条。
## 与单条字段并存（向后兼容）：旧 .tres 不填池子 = 行为不变。
@export_group("音效 — 随机池（等概率）")
@export var discover_sound_pool: Array[AudioStream] = []
@export var hurt_sound_pool: Array[AudioStream] = []
@export var attack_sound_pool: Array[AudioStream] = []
@export var hit_target_sound_pool: Array[AudioStream] = []
@export var death_sound_pool: Array[AudioStream] = []
@export var headshot_sound_pool: Array[AudioStream] = []
@export var headshot_fall_sound_pool: Array[AudioStream] = []
@export var frontal_block_sound_pool: Array[AudioStream] = []
@export var pounce_sound_pool: Array[AudioStream] = []
@export var spit_sound_pool: Array[AudioStream] = []
@export var witch_scream_sound_pool: Array[AudioStream] = []
@export var witch_alert_sound_pool: Array[AudioStream] = []
@export var water_enter_sound_pool: Array[AudioStream] = []
@export var water_exit_sound_pool: Array[AudioStream] = []
@export var tongue_sound_pool: Array[AudioStream] = []

@export_group("首狩り突进（ハンター 系）")
## 首狩り（クビカリ）突进总开关。仅ハンター 系特感开启；普通僵尸保持 false。
@export var pounce_enabled: bool = false
## 突击专用角色格序列；留空沿用普通攻击，兼容旧特感数据。
@export var pounce_char_sequence: Array[int] = []
## 每格秒数，缺省项沿用 pounce_dash_frame_seconds（0 时按冲刺时长均分）。
@export var pounce_frame_durations: Array[float] = []

## 触发首狩り的最小距离（px）：比这更近就直接走普通 Attack（近距离不必起跳）。
@export var pounce_trigger_min_dist: float = 110.0
## 触发首狩り的最大距离（px）：比这更远够不着，继续正常追击。
## 2026-10-29 用户要求「默认触发距离改短」：340 → 260。
@export var pounce_trigger_max_dist: float = 260.0
## 蓄力（预备）时长（秒）：给玩家反应窗口，避免"无预警瞬移"。
@export var pounce_windup_seconds: float = 0.28
## 冲刺持续时长（秒）。⚠ 2026-10-29 起仅在 `pounce_dash_distance <= 0` 时兜底。
@export var pounce_dash_seconds: float = 0.42
## ★冲刺距离（px，2026-10-29）：按向前移动的像素数结束冲刺（旧口径是按时间）。
@export var pounce_dash_distance: float = 220.0
## ★冲刺动作每帧时长（秒，2026-10-29）：<=0 = 均摊到整个冲刺时长。
@export var pounce_dash_frame_seconds: float = 0.1
## ★扑击前前方挡路判定半径（px，2026-10-29）：前方这个半径内有其它敌人就不扑。0 = 关闭。
@export var pounce_block_radius: float = 26.0
## 冲刺速度倍率（相对 move_speed）。1.8 ≈ 冲刺感明显但仍可被预判。
@export var pounce_speed_mult: float = 1.8
## 突进绝对速度（2026-09-15）：>0 时直接用作冲刺速度，忽略 move_speed×pounce_speed_mult。
## 猎杀者系 move_speed 低、乘系数难调时用这个定值（ハンター=400）。
@export var pounce_dash_speed: float = 0.0
## 命中半径（px）：突进途中与玩家距离小于此值即判定命中。
@export var pounce_hit_radius: float = 42.0
## 吸附转向速率（0~1）：冲刺途中 _dash_dir 朝玩家的插值系数。
## 位移通常小于触发带宽，纯直线必然扑空，故默认开启吸附（0.08 偏"有惯性"）。
## 设 0 则退回纯直线突进（需要把触发带收窄到位移可达范围）。
## ★2026-10-31 用户定稿：扑杀是**纯直线**，不做追踪导弹式转向。
## 0 = 完全不修正方向（起手那一刻定死航线，扑空就是扑空）。
@export var pounce_homing_turn_rate: float = 0.0
## 冲刺末帧命中宽容倍率：终点时距离 ≤ hit_radius × 此值即视作接触命中。
## 兜底防止「差几像素就空扑」，1.6 表示允许 42×1.6≈67px。
@export var pounce_hit_tolerance: float = 1.6
## 命中伤害倍率（相对 attack_damage）。
@export var pounce_damage_mult: float = 1.2
## 命中击退力度。
@export var pounce_knockback_force: float = 180.0
## 起跳音效。留空则用 attack_sound。
@export var pounce_sound: AudioStream = null
@export var pounce_sound_pitch: float = 1.0
## 首狩り冷却（秒）：两次首狩り之间的最短间隔，防止连续扑咬把玩家按死。
@export var pounce_cooldown_seconds: float = 2.5
## 冲刺期间锁定突刺帧：true = 整个 DASH 保持攻击序列第 1 帧（ハンターγ 的突刺姿势）。
## 原作「直到突刺移动结束之前，一直保持1」。默认 false 保持既有ハンター 的进度式推进。
@export var pounce_hold_frame_during_dash: bool = false

# ── 首狩り运行时 ──
var _pounce_cooldown_left: float = 0.0

@export_group("远程吐酸（ブレインディモス）")
## 远程吐酸总开关（全工程首个敌人远程攻击）。由 Director 从 SpecialEnemyData 注入。
## 原作依据（enemy.html ブレインディモス条）：「遠距離から酸をはきかけてくる」
## 「この酸には削り効果があり、連続で食らうと武器があっという間にダメにされてしまう」。
@export var spit_enabled: bool = false
## 是否启用近战攻击（玩家进攻击矩形时切 Attack）。false = 纯远程（贴脸也只吐酸）。
@export var melee_enabled: bool = true
## 吐酸触发距离带（px）：更近走普通近战 Attack（melee_enabled 时），更远继续追击。
@export var spit_trigger_min_dist: float = 96.0
@export var spit_trigger_max_dist: float = 200.0
## 吐酸冷却（秒）：从后摇结束后起算（与首狩り同规则）。
@export var spit_cooldown_seconds: float = 1.8
## 蓄力（后仰）时长（秒）。
@export var spit_windup_seconds: float = 0.35
## 吐酸后摇（秒）。
@export var spit_recover_seconds: float = 0.6
## 酸弹飞行速度（px/s）。2026-09-17 用户：加快 → 450。
@export var spit_projectile_speed: float = 450.0
## 酸弹从发射点起的最大飞行距离（像素），速度改变不影响射程。
@export_range(1.0, 4096.0, 1.0) var spit_projectile_range: float = 256.0
## 酸弹伤害（削り由 element=4 命中自动触发，不走此数值）。
@export var spit_damage: float = 8.0
## 吐酸动画角色格序列（空 = 沿用 attack_char_sequence）。
@export var spit_char_sequence: Array[int] = []
## 在此序列索引处发射酸弹（0 起始；别配 0 —— 帧步进后检查的永假边界）。
@export var spit_fire_at_sequence_idx: int = 1
## 吐酸音效（酸弹场景自播着弾音；此处是发射音）。
@export var spit_sound: AudioStream = null
@export var spit_sound_pitch: float = 1.0
## 酸弹命中/落地特效（VXAnimSprite 场景）与染色。由 Director 从 SpecialEnemyData 注入；
## 空 = 不播特效（命中玩家与撞墙/落地共用）。
@export var spit_impact_effect: PackedScene = null
@export var spit_impact_tone: Color = Color(1, 1, 1, 1)
## 吐酸场景（酸弹投射物）。留空 = 由 EnemySpitState 用内置默认。
@export var spit_projectile_scene: PackedScene = null

# ── 吐酸运行时 ──
var _spit_cooldown_left: float = 0.0

@export_group("舌头攻击（バイオゲラス，2026-10-29）")
## 中距离停步 → 蓄力 → 播放「舌头 + 本体新动作」特效 → 前方矩形判定 → 后摇。
@export var tongue_enabled: bool = false
## 触发距离带（px）。
@export var tongue_trigger_min_dist: float = 100.0
@export var tongue_trigger_max_dist: float = 300.0
## 蓄力 / 后摇 / 冷却（秒）。
@export var tongue_windup_seconds: float = 0.35
@export var tongue_recover_seconds: float = 0.7
@export var tongue_cooldown_seconds: float = 3.0
## 舌头伤害（会乘难度倍率）。
@export var tongue_damage: float = 30.0
## 命中矩形：前方长度 × 横向宽度（px）。
@export var tongue_hit_range: Vector2 = Vector2(220, 56)
## 蓄力本体帧（攻击表角色格）。
@export var tongue_body_frame: int = 0
## 舌头特效场景（左右下 / 上）。
@export var tongue_effect: PackedScene = null
@export var tongue_effect_up: PackedScene = null
## 四朝向帧序列（5×5 动画表）。
@export var tongue_frames_right: Array[int] = [4, 5, 6, 7]
@export var tongue_frames_left: Array[int] = [10, 13, 14, 17, 18]
@export var tongue_frames_down: Array[int] = [20, 21, 22, 23, 24]
@export var tongue_frames_up: Array[int] = [8, 12, 13, 15, 17, 19]
## 特效每帧秒数。
@export var tongue_effect_frame_seconds: float = 0.09
## 判定触发位置：舌头特效帧序列中的索引（0 = 第 1 帧，按该朝向的帧序列计）。
## -1 = 旧口径（按总时长的 45% 估算）；≥ 序列长度 = 取最后一帧。
## 时间换算走 tongue_effect_frame_seconds 均摊（不看特效场景内的 frame_durations）。
@export var tongue_hit_at_sequence_idx: int = -1
## 音效 / 音调。⚠ 随机池 tongue_sound_pool 非空时池优先，本条不会播（同 attack 等槽）。
@export var tongue_sound: AudioStream = null
@export var tongue_sound_pitch: float = 1.0
## 冷却剩余（EnemyRocketState 收尾置位，_process 递减）。
var _rocket_cooldown_left: float = 0.0

@export_group("火箭筒（ネメシス，2026-11-01）")
## 触发带内举起 → 举着继续靠近 → 进开火带开火 → 倒放举起动作放下武器 → 回追击。
@export var rocket_enabled: bool = false
## 触发带（px）：玩家落在 [min, max] 内才开始掏火箭筒。
@export var rocket_trigger_min_dist: float = 120.0
@export var rocket_trigger_max_dist: float = 420.0
## 开火带（px）：举起后继续靠近，进到 [min, max] 才开火；比 min 还近（贴脸）直接开火。
@export var rocket_fire_min_dist: float = 80.0
@export var rocket_fire_max_dist: float = 300.0
## 举枪动作：角色格序列 + 每格时长（口径同 attack_char_sequence / attack_frame_durations）。
@export var rocket_raise_char_sequence: Array[int] = [4]
@export var rocket_raise_frame_durations: Array[float] = [0.2]
## 开火动作：角色格序列 + 每格时长 + 在第几个下标发射。
@export var rocket_fire_char_sequence: Array[int] = [5]
@export var rocket_fire_frame_durations: Array[float] = [0.25]
@export var rocket_fire_at_sequence_idx: int = 0
## 帧时长兜底（durations 比序列短时用）。
@export var rocket_frame_seconds: float = 0.12
## 举着火箭筒接近时的移速倍率（相对 move_speed）。
@export var rocket_approach_speed_mult: float = 1.0
## 火箭弹：伤害 / 速度 / 最大射程 / 爆炸半径 / 视觉缩放。
@export var rocket_damage: float = 80.0
@export var rocket_speed: float = 460.0
@export var rocket_max_range: float = 720.0
@export var rocket_explosion_radius: float = 96.0
@export var rocket_visual_scale: float = 1.0
@export var rocket_explosion_effect: PackedScene = preload("res://anim/anim_effect_RPG爆炸动画.tscn")
@export var rocket_explode_sound: AudioStream = preload("res://sound/ロケットランチャー爆発.ogg")
@export var rocket_fire_sound: AudioStream = preload("res://sound/ロケットランチャー.ogg")
## 举枪 / 放枪音：默认与玩家火箭筒一致（カチャ），可被 SpecialEnemyData 覆盖。
@export var rocket_raise_sound: AudioStream = preload("res://sound/カチャ.ogg")
@export var rocket_lower_sound: AudioStream = preload("res://sound/カチャ.ogg")
@export var rocket_cooldown_seconds: float = 6.0
## 冷却剩余（EnemyTongueState 收尾置位，_process 递减）。
var _tongue_cooldown_left: float = 0.0
## Client 舌头表现进行中（防重入）。
var _tongue_net_playing: bool = false


## 舌头帧序列（Host 状态机与 Client 表现共用，保证两端同一套帧）。
func tongue_frames_for_facing(facing: int) -> Array[int]:
	match facing:
		1:
			return tongue_frames_left
		3:
			return tongue_frames_up
		0:
			return tongue_frames_down
		_:
			return tongue_frames_right


## 舌头特效锚点（按素材实测；Host/Client 共用）。
func tongue_effect_offset_for_facing(facing: int) -> Vector2:
	match facing:
		0:   # 下（身体在格顶，舌头向下伸）
			return Vector2(8.0, 34.0)
		1:   # 左
			return Vector2(-10.0, -74.0)
		3:   # 上
			return Vector2(0.0, -82.0)
		_:   # 右
			return Vector2(10.0, -74.0)


func tongue_effect_scene_for_facing(facing: int) -> PackedScene:
	return tongue_effect_up if facing == 3 else tongue_effect


## Host：舌头攻击表现广播（Client 播同一套帧/锚点，伤害仍 Host 权威）。
func announce_tongue(facing: int) -> void:
	if not Net.is_host or network_entity_id <= 0:
		return
	var tree := get_tree()
	if tree == null or MAP_SCENE_QUERY.get_map_root(tree) == null:
		return
	var world: Node = MAP_SCENE_QUERY.get_map_root(tree).get_node_or_null("NetworkWorld")
	if world != null and world.has_method("announce_enemy_tongue"):
		world.call("announce_enemy_tongue", self, facing)


## Client 表现接口（NetworkWorld.enemy_tongue_presentation 调用）：
## 隐藏本体 → 在敌人位置播「舌头 + 本体」特效 → 结束后恢复。
func play_network_tongue_presentation(facing: int) -> void:
	if _tongue_net_playing or _is_dead:
		return
	var seq: Array[int] = tongue_frames_for_facing(facing)
	var packed: PackedScene = tongue_effect_scene_for_facing(facing)
	if packed == null or seq.is_empty():
		return
	_tongue_net_playing = true
	## 吐舌音效：Client 不跑状态机，Host 的 _play_sound 也不转发舌头音（不在
	## NETWORK_SFX_FIELDS 表里）—— 在这里用本地同名字段补播一条，两端都听得到。
	## 资源不过网络（同 A3 音效事件化铁律）。
	if tongue_sound or not tongue_sound_pool.is_empty():
		_play_pool(tongue_sound_pool, tongue_sound, tongue_sound_pitch)
	var frame_sec: float = maxf(0.03, tongue_effect_frame_seconds)
	var anim: Node2D = VX_ANIM.from_scene(packed)
	var played: bool = false
	if anim != null:
		anim.set("frame_sequence", seq)
		anim.set("fps", 1.0 / frame_sec)
		anim.set("auto_free", true)
		anim.set("position_offset", tongue_effect_offset_for_facing(facing))
		anim.set("follow_target", self)
		anim.set("follow_enabled", true)
		anim.global_position = global_position
		var parent: Node = MAP_SCENE_QUERY.get_map_root(get_tree()) if get_tree() != null else get_parent()
		if parent != null:
			parent.add_child(anim)
			played = true
		else:
			anim.queue_free()
	if played and sprite != null:
		sprite.visible = false
	## ★等特效**真的**结束再恢复本体（2026-11-01 用户实测「特效结束有一帧本体不显示」）：
	## 特效场景自带的 frame_durations 让实际时长 ≠ 帧数 × tongue_effect_frame_seconds，
	## 按固定时长睡一觉会估早/估晚；直接挂在节点离场上，恢复时机与特效寿命严格对齐。
	if played and anim != null and is_instance_valid(anim) and anim.is_inside_tree():
		await anim.tree_exited
	else:
		await get_tree().create_timer(float(seq.size()) * frame_sec + 0.05).timeout
	if is_instance_valid(self):
		if sprite != null:
			sprite.visible = true
		_tongue_net_playing = false

@export_group("即死耐性")
## 集中射撃（覚醒）即死弹免疫：true = 走 Boss 同款结算（伤害 ×1.5 + 0.8s 怯み，不死）。
## 原作 enemy.html ブレインディモス条：即死 ×。由 Director 从 SpecialEnemyData 注入。
@export var instant_kill_immune: bool = false

@export_group("女巫徘徊（ブレアウィッチ）")
## 女巫模式总开关。开启后初始状态为 WitchIdle（徘徊，不主动接近/攻击），
## **被惊动**（攻击她 / 贴脸 / 在刺激圈里停留过久）后才全力追杀。仅女巫特感开启。
@export var witch_enabled: bool = false
## 徘徊移速（px/s）。女巫平时"うずくまって泣いている"，移动应极慢。
@export var witch_wander_speed: float = 18.0
## 警戒圈半径（px）：玩家进圈 → 她停止徘徊、转向玩家、低吼一次（= "她注意到你了"）。
## 这一圈**不累积**刺激值，只是给玩家一个可读的"该绕开了"信号。
@export var witch_alert_radius: float = 200.0
## 刺激圈半径（px）：只有在这个圈里停留才累积刺激值，累积满 → 惊叫追杀。
## ⚠ 旧值 160 配合"越近越快"实测几乎绕不开（2× 缩放下屏幕半宽仅 320px，走廊必进圈）。
@export var witch_stim_radius: float = 110.0
## 刺激圈**边缘**的累积速度（每秒）。0.25 ⇒ 站在圈边约 4 秒才惊动。
@export var witch_stim_edge_rate: float = 0.25
## 刺激圈**中心**的累积速度（每秒）。3.0 ⇒ 贴到圈心约 0.33 秒惊动。
@export var witch_stim_close_rate: float = 3.0
## 离开刺激圈后刺激值的回落速度（每秒）。玩家退开就能"降火"。
@export var witch_stim_decay: float = 0.4
## 全局倍率（保留兼容）：最终累积速度 = 曲线速率 × 本值。
@export var witch_stim_speed: float = 1.0
## 贴脸半径（px）：进入即**立刻**惊动（原作「近づきすぎたり…怒り」）。相当于撞到她。
@export var witch_touch_radius: float = 46.0
## 激怒后的移速倍率（相对 base 移速）。
@export var witch_enrage_speed_mult: float = 2.2
## 激怒尖叫音效。留空则用 discover_sound。
@export var witch_scream_sound: AudioStream = null
@export var witch_scream_sound_pitch: float = 1.0
## 警戒低吼音效（进警戒圈时播一次）。留空 = 用 discover_sound 降调。
@export var witch_alert_sound: AudioStream = null

## 女巫是否已被激怒（激怒不可逆）。由 EnemyWitchIdleState 置位。
var witch_enraged: bool = false

@export_group("丸呑み（ハンターγ）")
## 丸呑み（零距离必杀）总开关。仅ハンターγ 开启：玩家贴脸时吞入 → 咀嚼 → 吐出即死。
@export var swallow_enabled: bool = false
## 触发距离（px）：玩家在此距离内才可能被丸呑み（原作「零距離で」）。
## ⚠ 必须**明显大于**本敌人攻击矩形的前伸距离（`attack_range_forward_offset + attack_range.y/2`）：
## 否则敌人一进入攻击距离就停下开打，永远走不到丸吞判定区（2026-10-01 用户实测反馈）。
@export var swallow_trigger_range: float = 52.0
## 吞入判定帧（帧 1）的距离宽容（px）：**判定已开始后不再因为几像素漂移而作废**。
## 原作把"丸吞判定区"放在张嘴那一帧，但精确复刻同一阈值会让"贴脸站定"也频繁取消
## （玩家/敌人被推挤一点点 → 判定帧不通过 → 白张嘴 + 直接吃 6s 冷却）。
## 实际判定距离 = `swallow_trigger_range + swallow_bite_tolerance`。
@export var swallow_bite_tolerance: float = 8.0
## 触发概率（0~1）：满足距离时的单次判定成功率，避免贴脸必被吞。
@export var swallow_chance: float = 0.45
## 咀嚼循环次数（2→3 循环次数）。原作「多次后回到 1」。
@export var swallow_chew_cycles: int = 3
## 单轮咀嚼时长（秒）。
@export var swallow_chew_interval: float = 0.28
## 吐出后恢复待机的停顿（秒）。原作「过一会回到 0」。
@export var swallow_recover_seconds: float = 0.9
## 丸呑み动作表（独立贴图）。空 = 复用 texture。
@export var swallow_texture: Texture2D = null
## 丸呑み动画角色索引序列：[0]=准备, [1]=吞入判定, [2]=咀嚼A, [3]=咀嚼B。
@export var swallow_char_sequence: Array[int] = [0, 1, 2, 3]
## 丸呑み是否无视ガッツ直接致死（原作：伤害是致死）。
@export var swallow_is_lethal: bool = true
## 丸呑み的多段削り总量（武器弹药/耐久削减）。
@export var swallow_weapon_attrition: float = 0.0

## 丸呑み冷却（秒）：避免连续触发把玩家锁死。
@export var swallow_cooldown_seconds: float = 6.0
## 丸呑み冷却剩余。由 EnemySwallowState 在收尾时置位。
var _swallow_cooldown_left: float = 0.0
## 丸呑み诊断日志节流（2026-10-01，仅 `Global.debug_enabled`）：回答"贴脸却不丸吞"卡在哪一道闸。
var _swallow_diag_left: float = 0.0

@export_group("水面行走（ハンターγ）")
## 两栖：能在**水面图块**上行走（原作 enemy.html「水陸両用のハンター改良種」）。
## 判定靠地图 TileSet 的自定义数据层 `is_water`（自动转换的地图由生成器按 RM2K3 水面 ID 标好）。
## 开启后：①寻路允许直接跨水（不再绕岸）②水面格跳过图块碰撞 ③下半身半透明 + 进出水音效。
@export var water_walk_enabled: bool = false
## 下水时「没入水中的下半身」占比（0.5 = 下半身）。
@export_range(0.0, 0.95, 0.05) var water_submerge_ratio: float = 0.5
## 水下部分的透明度（0.45 = 半透）。
@export_range(0.0, 1.0, 0.01) var water_submerge_alpha: float = 0.45
## 入水音效（陆地 → 水面的瞬间，播放一次）。
@export var water_enter_sound: AudioStream = null
## 上岸音效（水面 → 陆地的瞬间，播放一次）。
@export var water_exit_sound: AudioStream = null

## 当前是否浸在水里（决定下半身透明/音效；由 `_update_water_state()` 每帧维护）。
var _water_submerged: bool = false
## 下半身覆盖精灵（没入水中的部分用半透明另外画一层；懒创建，同 Sprite2D 的兄弟节点）。
var _water_overlay: Sprite2D = null
## Sprite2D 的原始 offset（拆分上下半身时要在此基础上加偏移）。
var _sprite_base_offset: Vector2 = Vector2.ZERO

@export_group("动画特效")
## 攻击命中时的特效场景，拖入 anim/ 目录下的 .tscn 文件
@export var attack_effect_anim: PackedScene = null
## 攻击特效是否跟随玩家实体移动（开启后特效每帧跟随玩家位置）
@export var attack_effect_follow: bool = false
## 攻击特效位置偏移覆盖（非零时替换 .tscn 内置的 position_offset）
@export var attack_effect_offset_override: Vector2 = Vector2.ZERO

# ═══════════════════════════════════════
# 运行时状态
# ═══════════════════════════════════════
var current_hp: float = 100.0
var _facing: int = FaceDir.DOWN
var _anim_step: int = 0
var _moving: bool = false
var _player_ref: CharacterBody2D = null       ## 发现的玩家引用
var _player_in_sight: bool = false
var _is_dead: bool = false                     ## 是否已死亡
var _knockback_dir: Vector2 = Vector2.ZERO     ## 击退方向（由 take_damage 设置）
var _knockback_force: float = 0.0              ## 击退力度
var _knockback_stun: float = 0.0               ## 击退硬直时长
var _hitstun_duration: float = 0.0             ## 命中硬直时长（无击退位移）
## 击退结束后是否追加原地硬直（2026-10-30）：爆炸/胖虎 SA 这类"击退 + 震慑"效果。
## 旧规则「有击退就不进硬直」会把 explosion 的几秒震慑吞掉，只剩 0.3s 位移。
var _hitstun_after_knockback: bool = false
var _recent_damage_sources: Dictionary = {}    ## source_id → hit_time_msec（防同一源头重复判定）

## ── 防守战目标锁定（由 HoldoutMachine → EventManager 注入）──
## 锁定期间敌人无视视野扇形与距离，直扑指定玩家；目标倒下后自动改锁其他存活玩家。
## 防守战结束调用 release_forced_target() 即恢复普通 AI（视野发现 → 追击）。
var _forced_target: CharacterBody2D = null
var _forced_target_locked: bool = false

## 联机表现层：Host 保持 AI 与伤害权威；Client 只接收并渲染快照。
var network_entity_id: int = 0
var network_presentation_only: bool = false
## 独立表现版本：可靠状态事件与高频位置包跨通道到达时，只允许新版本更新目标/狂暴/发现。
var _network_behavior_revision: int = -1
var _network_ai_state: String = ""
var _network_forced_target_peer_id: int = 0
## Host 侧：spawn_special_enemy 注入的特感数据引用（联机 spawn 快照据此反查
## NetworkWorld.NETWORK_SPECIALS 白名单 id 下发）。Client 重建节点不走本字段 ——
## 由 network_world 按 special_id 拿到同一份 tres 后调 apply_to_enemy 注入。
var special_data: SpecialEnemyData = null
## Host 侧：spawn_enemy 按 zombie_pool 选中的变体数据（联机快照反查
## NETWORK_VARIANTS 白名单 id）。与 special_data 互斥 —— 普通丧尸走本字段。
var variant_data: ZombieVariant = null
var _network_target_position: Vector2 = Vector2.ZERO
var _network_has_target: bool = false
var _network_headshot_death: bool = false
var _current_char_index: int = 0
## 远端敌人位置插值：快照样本按固定延迟渲染，取代旧的指数平滑
## （旧的每帧 lerp 会让远端实体起停带"摩擦力"观感）。
const NETWORK_SNAPSHOT_INTERP := preload("res://script/network_snapshot_interp.gd")
## 敌人快照跟随 player_snapshot 到达（60Hz）。
## 2026-10-10（用户：敌人移动"一卡一卡"，要求延迟降到 ~15ms）：曾把下限压到 0.015
##   —— 但 15ms **低于** 60Hz 快照间隔 16.7ms，纯插值每周期都会缓冲干涸，
##   只能靠受限外推硬撑；一旦丢包/抖动（间隔 > 外推上限）就"停一下再跳" → 反而更顿。
## 2026-10-13（用户再反馈"一卡一卡"）：把基延迟抬到 **略高于快照间隔**（1.25×16.7≈21ms），
##   使每个渲染周期都有 ≥ 1 个完整样本可插值，干涸窗口消失 → 抖动时也平滑。
##   代价是远端敌人延迟约 +6ms（21ms 起），换取无停顿的匀速运动，性价比更高。
const NETWORK_RENDER_DELAY := 0.021
## 生效延迟**硬上限**（抖动时不无限膨胀，延迟可预期）。抖动时按到达间隔自适应上调，
## 上限放宽到 0.06 以便抖动期吸收更多样本、避免外推不足造成的停顿跳变。
const NETWORK_MAX_RENDER_DELAY := 0.060

var _remote_interp: Variant = null

# ═══════════════════════════════════════
# A* 调试字段（由 EnemyChaseState 写入，_draw() 读取）
# ═══════════════════════════════════════
var _debug_path: Array = []
var _debug_path_found: bool = false
var _debug_start_grid: Vector2i = Vector2i.ZERO
var _debug_end_grid: Vector2i = Vector2i.ZERO
var _debug_start_walkable: bool = false
var _debug_end_walkable: bool = false
var _debug_astar_iters: int = 0
var _debug_walk_cache: Dictionary = {}
var _debug_path_idx: int = 0
var _debug_cell_size: float = 32.0  ## 由 EnemyChaseState 在 enter() 中设置

# ═══════════════════════════════════════
# 节点引用
# ═══════════════════════════════════════
@onready var sprite: Sprite2D = $Sprite2D
@onready var animation_timer: Timer = $AnimationTimer
@onready var vision_area: Area2D = $VisionArea
@onready var discover_label: Label = $DiscoverLabel
@onready var hurt_area: Area2D = _setup_hurt_area()


func _init() -> void:
	## ⚠ 精灵渲染/调试服务必须在 `_init` 创建，**不能放 `_ready`**：
	## Godot 的 `_ready` 顺序是**子节点先于父节点**，而 StateMachine（enemy 的子节点）
	## 在自己的 `_ready` 里就会进 `EnemyIdleState.enter()` → `update_moving()`
	## → `_refresh_sprite()`。若服务在 enemy._ready 才建，这条早期链路会命中 null 服务
	## （player.gd 上实测过：`Nonexistent function 'refresh_sprite' in base 'Nil'`）。
	## 服务构造只保存宿主引用、不读任何字段，故此时创建安全。
	_sprite_renderer = SpriteRenderer.new(self)
	_debug_drawer = DebugDrawer.new(self)


func _ready() -> void:
	## 难度缩放（2026-09-16 用户反馈「不管哪个难度丧尸血量都一样」）：
	## 此前 Global.difficulty_multipliers 的 enemy_hp 全仓零消费 → 敌人血量与难度完全无关。
	## 只在 Host / 单机应用 —— Client 的 HP 由 Host 快照驱动，两端各乘会算出不同血量。
	## 必须赶在 current_hp = max_hp 之前，否则第一条命仍是未缩放的旧值。
	if not network_presentation_only:
		max_hp *= Global.difficulty_enemy_hp()
	current_hp = max_hp
	_facing = initial_facing
	_remote_interp = NETWORK_SNAPSHOT_INTERP.new(NETWORK_RENDER_DELAY, NETWORK_MAX_RENDER_DELAY, true)
	# 俯视角：浮动模式，所有碰撞都是墙壁
	motion_mode = MOTION_MODE_FLOATING
	# 敌人之间正常碰撞（move_and_collide 滑墙会自然推开）
	_update_facing_sprite()

	# 加入敌人组（用于友军伤害等场景查找）
	# 行走图包一层 CanvasTexture（带法线）：此后所有 sprite.texture = walk_texture 都带法线。
	# 没配法线图的敌人自动原样返回，零开销。
	walk_texture = NormalMaps.canvas(walk_texture)
	_base_walk_texture = walk_texture
	_base_move_speed = move_speed
	_base_attack_damage = attack_damage
	add_to_group("enemy")

	# 放大版素材（帧尺寸非 48×64）自动推断帧宽高，避免硬编码常量切错。
	_sync_frame_size_to_texture()

	# 登记行走表的帧尺寸。此后切到攻击/死亡表再切回来，直接复用这份值，
	# 不再走推断（推断对 6 列布局的表会算错）。
	_frame_w_prev = sprite_frame_w
	_frame_h_prev = sprite_frame_h
	if walk_texture != null and sprite_frame_w > 0 and sprite_frame_h > 0:
		_frame_size_by_texture[walk_texture] = Vector2i(sprite_frame_w, sprite_frame_h)

	if animation_timer:
		animation_timer.wait_time = _current_anim_frame_duration()
		animation_timer.timeout.connect(_on_animation_timer_timeout)
		animation_timer.start()

	if discover_label:
		discover_label.hide()

	_refresh_sprite()
	## 水面行走：记下 Sprite2D 的原始 offset（上下半身拆分时在此基础上叠加）
	if sprite:
		_sprite_base_offset = sprite.offset
	if network_presentation_only:
		# 活的镜像保留实体碰撞，否则客户端预测可以穿过敌人而 Host 会被挡住 → 回弹。
		_disable_network_simulation(true)

	# ── 女巫：初始进徘徊态（不主动接近/攻击）──
	# 状态机的 initial_state 在 .tscn 里硬编码为 Idle，各特感不宜各自改内核；
	# 这里在就绪后按参数切换，保持"新增敌种=加配置"的约定。
	# ⚠ 必须 call_deferred：子节点 StateMachine 的 _ready 在本节点之后才跑，
	#   此刻 states 字典仍为空，直接调用会被 _on_transition_requested 静默丢弃。
	#
	# 女巫与"登场即追击"语义相反（她是被激怒才追），故 witch_enabled 优先：
	# 即使 tres 里 starts_in_chase 忘了关，女巫也不会开场直冲玩家。
	if witch_enabled and not network_presentation_only:
		_enter_witch_idle_deferred.call_deferred()
	elif should_start_in_chase():
		_enter_chase_deferred.call_deferred()


## 「登场即追击」的唯一判据 —— _ready 的初始分支与 _process 的补锁重试**必须共用本函数**，
## 否则两条路径会各自漂移（曾出过：_ready 分支被 witch_enabled 挡住，但 _process
## 重试没挡，导致女巫每帧被强推进 Chase）。
func should_start_in_chase() -> bool:
	if network_presentation_only:
		return false
	if not starts_in_chase:
		return false
	# 女巫是"被激怒才追"，与"登场即追"语义相反 —— 她永远不走本路径。
	# 这条不能只是"数据里记得填 false"，必须是代码级硬约束。
	return not witch_enabled


## 一登场就追击：跳过 Idle 徘徊与 Discover，开场直接锁定最近的存活玩家并进 Chase。
##
## 与女巫分支互斥（`elif`）：女巫是"被激怒才追"，特感/Tank 是"登场即追"，
## 两者语义相反，同时开会自相矛盾（女巫被激怒后本来就会转 Chase）。
func _enter_chase_deferred() -> void:
	if not is_instance_valid(self) or _is_dead:
		return
	if _try_enter_chase_now():
		_chase_acquired = true


## 尝试锁定目标并切 Chase。成功返回 true（此时 _chase_acquired 应被置位，停止重试）。
func _try_enter_chase_now() -> bool:
	var sm: Node = get_node_or_null("StateMachine")
	if sm == null or not sm.has_method("_on_transition_requested"):
		return false
	if not sm.get("states").has("Chase"):
		return false
	# 锁最近的存活玩家（_is_player_body 会剔除倒地/死亡玩家，不会锁尸体）
	var target: Node2D = _find_player_in_scene()
	if not is_instance_valid(target) or not _is_player_body(target):
		# 场上还没有可追目标（例如玩家尚未生成 / 已全灭）→ 保持 Idle，
		# 之后 Idle 的视野轮询会在玩家出现时自然接管。
		return false
	if chase_acquire_range > 0.0 \
			and target.global_position.distance_to(global_position) > chase_acquire_range:
		return false
	_player_ref = target
	_player_in_sight = true
	# 登场即面朝玩家，避免"背对着敌人冲过来"的滑稽表现
	update_facing_from_direction(target.global_position - global_position)
	sm._on_transition_requested("Chase")
	return true


func _enter_witch_idle_deferred() -> void:
	if not is_instance_valid(self) or _is_dead:
		return
	var sm_w: Node = get_node_or_null("StateMachine")
	if sm_w and sm_w.has_method("_on_transition_requested") \
			and sm_w.get("states").has("WitchIdle"):
		sm_w._on_transition_requested("WitchIdle")


## ── 惊动女巫（唯一入口，2026-10-25）──
## 尖叫 + 加速 + 转入 Chase。三个触发点都必须走这里：
##   ① 被攻击（take_damage 里接管）② 贴脸（WitchIdle 的 touch 半径）③ 刺激值满（WitchIdle）
##
## 为什么必须做成 Enemy 上的公共方法：旧实现把"激怒"整段写在 EnemyWitchIdleState 里，
## 于是**被子弹打中根本走不到那条路** —— 女巫初始状态是 WitchIdle（不是 Idle），
## take_damage 的 `current_state == "Idle"` 分支不成立；而子弹自带击退会把她推进
## Knockback → 结束后回 Chase。结果"被打的女巫"既不尖叫也不加速，看起来就是个普通怪，
## 玩家也感受不到"别开枪"的代价。原作：「攻撃すると怒り、全力で襲いかかってくる」。
func startle_witch(reason: String = "") -> bool:
	if not witch_enabled or witch_enraged or _is_dead:
		return false
	witch_enraged = true
	## 成就「绅士」：本局只要惊动过一只女巫，通关时就不给（攻击 / 贴脸 / 刺激值满都走这里）。
	ACHIEVEMENTS.on_witch_startled()
	move_speed *= witch_enrage_speed_mult

	var snd: AudioStream = _pick_pool_stream(witch_scream_sound_pool)
	if snd == null:
		snd = witch_scream_sound if witch_scream_sound != null else discover_sound
	var pitch: float = witch_scream_sound_pitch if witch_scream_sound != null else discover_sound_pitch
	if snd != null:
		_play_sound(snd, pitch)

	## 锁定最近的存活玩家。近距离惊动时他就是"惊动她的人"；
	## 远距离狙击有可能锁到别人，但 Chase 每帧都会按可追目标重锁，
	## 不值得为此引入 peer_id → 节点映射。
	var target: Node2D = _find_player_in_scene()
	if is_instance_valid(target) and _is_player_body(target):
		_player_ref = target
		_player_in_sight = true
		update_facing_from_direction(target.global_position - global_position)

	print("[敵人] 女巫被惊动（%s）→ 全力追杀！移速 → %d" % [reason, int(move_speed)])
	var sm: Node = get_node_or_null("StateMachine")
	if sm != null and sm.has_method("_on_transition_requested") \
			and sm.get("states").has("Chase"):
		sm._on_transition_requested("Chase")
	return true


# ═══════════════════════════════════════
# 蹭墙 / 拐角平滑（与玩家共用 script/corner_assist.gd）
# ═══════════════════════════════════════

## 带蹭墙辅助的移动入口 —— 使用 `move_and_slide()` 的敌人状态应改调本方法。
func move_with_corner_assist() -> void:
	# 同点落地时，硬碰撞恢复能让整组静止敌人每帧同向滑出一个身位。
	# 与追逐一致，仅在自身移动期间忽略同伴，保留墙体、物体及玩家。
	var saved_mask := collision_mask
	collision_mask = saved_mask & ~EnemyChaseState.ENEMY_LAYER_BIT
	CornerAssist.move_with_assist(self, velocity,
		corner_assist_enabled, corner_assist_speed, corner_assist_max_shift,
		corner_assist_step, corner_assist_follow_input, corner_assist_world_mask)
	collision_mask = saved_mask


func move_against_world_and_players(motion: Vector2) -> void:
	var saved_mask := collision_mask
	collision_mask = saved_mask & ~EnemyChaseState.ENEMY_LAYER_BIT
	move_and_collide(motion)
	collision_mask = saved_mask


## 蹭墙修正的"手动版"：供 EnemyChaseState 这类自己用 `move_and_collide()` 走位、
## 不走 `move_and_slide()` 的代码路径复用。返回本帧实际施加的侧移向量（ZERO = 未修正）。
##
## `move_dir` 是期望前进方向，`motion` 是本帧应有的位移量（用于判断哪一轴被挡）。
func apply_corner_nudge(move_dir: Vector2, motion: Vector2) -> Vector2:
	if not corner_assist_enabled or move_dir.is_zero_approx():
		return Vector2.ZERO
	var nudge: Vector2 = CornerAssist.nudge_for(self, move_dir, motion,
		corner_assist_max_shift, corner_assist_step,
		corner_assist_follow_input, corner_assist_world_mask)
	if nudge == Vector2.ZERO:
		return Vector2.ZERO
	var max_step: float = maxf(corner_assist_speed, 0.0) * get_physics_process_delta_time()
	var applied: Vector2 = nudge.normalized() * minf(nudge.length(), max_step)
	# 同伴可以让位，但侧移不能直接写进玩家或静态物体。
	var before := global_position
	move_against_world_and_players(applied)
	return global_position - before


func _process(delta: float) -> void:
	# 行走动画帧时长随移动速度换算（2026-09-15）：每帧刷新 wait_time，
	# 覆盖步行/跑步/狂暴所有换速点；动作表激活期 timer 已停，此处只改数值无副作用。
	if animation_timer:
		animation_timer.wait_time = _current_anim_frame_duration()
	## ★「在移动却没有踏步动画」自愈（2026-11-04 用户实测：狂暴解除后有个别丧尸平移）：
	## 行走动画**完全由 AnimationTimer 驱动**，任何一个状态 / 联机分支把它停掉后忘了恢复，
	## 表现就是「整张贴图平移」。这里只在「确实在移动 + 不在动作表 + timer 已停」时拉起：
	##   · 动作表期间（攻击/突进/张嘴）的正常停表不受影响（has_action_texture 为真时不碰）；
	##   · 本行在 `network_presentation_only` 早退**之前**，Host 与 Client 一并覆盖。
	if _moving and animation_timer and animation_timer.is_stopped() and not has_action_texture():
		animation_timer.start()
	## ★卡墙自救（2026-10-02 用户实测「敌人会把其他敌人挤进墙里/屋顶里」）：
	## 与 `Player._rescue_if_stuck()` 同构。必须在 `network_presentation_only`
	## 早退**之前**调用 —— 远端镜像实体由快照定位、不需要自救，权威侧才需要。
	_rescue_if_stuck(delta)
	## ★気まぐれ撤离（2026-10-19）：与卡墙自救同位置 —— 在 network_presentation_only
	## 早退之前调用，但函数内部对镜像实体直接跳过（只有权威侧决定/执行离场）。
	_update_disengage(delta)
	if network_presentation_only:
		if _network_has_target:
			# 远端实体：按固定延迟在两个快照样本间插值，起停干脆、匀速贴合。
			var render_position: Variant = _remote_interp.sample_render_position()
			if render_position != null:
				global_position = render_position
		# 步行/跑步模式：**Client 不跑本地距离启发式**（2026-10-13 修「坦克走路无动画」）。
		# 旧实现让 Client 本地调 `_update_run_mode()`，但它的清除点 `notify_run_mode_hit()`
		# 只在被禁用的状态机里被调用 → `_run_mode` 一旦置真就永久锁死 → 与 Host 权威形态
		# 分叉（走路时会误停动画 timer → 平移）。现改为完全跟随快照的 `visual_char_index`
		# （在 `apply_network_presentation` 里更新），零网络改动、两端形态必然一致。
		## ★水面表现（2026-11-02）：Client 以前在 `_update_water_state()` 里直接早退，
		## 于是联机时只有 Host 看得到 γ 下半身没入水中，Client 看到的是整只站在水面上。
		## 这里在快照插值之后补一次纯表现更新（不跑 AI、不改权威状态）。
		_update_water_state()
		if Global.debug_visuals:
			queue_redraw()
		return
	if Global.debug_visuals:
		queue_redraw()

	# 属性状态（炎/雷/氷）更新：燃烧掉血、感电/冻结计时与褪色
	_update_element_status(delta)

	# 狂暴力竭计时（クリムゾンヘッド）：狂暴持续达到阈值（默认 10 秒）→ 切 Exhausted（倒地 1 秒）。
	# ★2026-11-04 用户实测「现在不会倒了」：旧实现**只累计 `_moving`**（真在跑才算），
	#   而尸潮里十几只挤在玩家身边基本都在 Attack 状态（moving=false）→ 永远攒不到 10 秒，
	#   峰值结束时又被 set_rage(false) 清零 → 从头到尾看不到一只倒下。
	#   现改为按**狂暴持续时间**计：手册写「跑约 10 秒」，那是放风筝时的上限描述；
	#   实际玩法里围殴同样是消耗，只算移动会让这个机制在真实尸潮里几乎不可触发。
	if _rage and not _exhausted and _rage_exhaust_target > 0.0:
		_rage_elapsed += delta
		if _rage_elapsed >= _rage_exhaust_target:
			_enter_exhausted()

	# 防守战锁定维持：目标倒下则改锁、被视野轮询抢走则夺回（未锁定时是空操作）
	_maintain_forced_target()

	# 登场即追击的补锁：特感/Tank 若因"生成时玩家尚未就绪/超出 acquire_range"
	# 而没能在 _ready 里进 Chase，这里持续重试，直到拿到目标为止。
	if should_start_in_chase() and not _chase_acquired:
		if _try_enter_chase_now():
			_chase_acquired = true

	# 步行/跑步双移动模式（暴君・猎杀者）：按与目标的距离切速与行走图行
	_update_run_mode()

	# 首狩り冷却（ハンター 系）：两次突进之间的最短间隔
	if _pounce_cooldown_left > 0.0:
		_pounce_cooldown_left = maxf(0.0, _pounce_cooldown_left - delta)

	# 吐酸冷却（ブレインディモス）：两次吐酸之间的最短间隔
	if _spit_cooldown_left > 0.0:
		_spit_cooldown_left = maxf(0.0, _spit_cooldown_left - delta)
	if _tongue_cooldown_left > 0.0:
		_tongue_cooldown_left = maxf(0.0, _tongue_cooldown_left - delta)
	# 火箭筒冷却（ネメシス）：从放下武器结束起算
	if _rocket_cooldown_left > 0.0:
		_rocket_cooldown_left = maxf(0.0, _rocket_cooldown_left - delta)

	# 丸呑み冷却（ハンターγ）：两次零距离必杀之间的最短间隔
	if _swallow_cooldown_left > 0.0:
		_swallow_cooldown_left = maxf(0.0, _swallow_cooldown_left - delta)
	if _swallow_diag_left > 0.0:
		_swallow_diag_left = maxf(0.0, _swallow_diag_left - delta)

	# 水面行走（ハンターγ）：水陆切换 → 下半身透明 + 进出水音效
	_update_water_state()


# ═══════════════════════════════════════
# 水面行走（ハンターγ）
# ═══════════════════════════════════════

## 两栖判定（供 EnemyChaseState 决定「能否直接跨水」）。
func is_amphibious() -> bool:
	return water_walk_enabled and not _is_dead and not network_presentation_only


## 当前是否浸在水里（渲染器据此拆分上下半身）。
func is_water_submerged() -> bool:
	return _water_submerged


## 每帧维护「是否在水面」：只在**切换瞬间**做三件事 —— 播进出水音效、重画精灵、切碰撞。
## 常驻开销 = 一次格子查询（水面层不存在时立即返回）。
func _update_water_state() -> void:
	## `network_presentation_only`（Client 镜像）也要更新：它只改本地渲染/音效，
	## 不参与 AI 与权威结算。旧实现把 Client 一起早退，导致联机两端水面表现不同步。
	if not water_walk_enabled or _is_dead:
		return
	var wet: bool = EnemyChaseState.is_water_at(global_position)
	if wet == _water_submerged:
		return
	_water_submerged = wet
	## 水陆切换音效（踩水/上岸）
	var stream: AudioStream = _pick_pool_stream(water_enter_sound_pool if wet else water_exit_sound_pool)
	if stream == null:
		stream = water_enter_sound if wet else water_exit_sound
	if stream != null:
		var g: Node = get_node_or_null("/root/Global")
		if g and g.has_method("play_sfx_managed"):
			var tree: SceneTree = get_tree()
			if tree:
				g.play_sfx_managed(stream, MAP_SCENE_QUERY.get_map_root(tree))
	## 立即重画（上/下半身拆分由 EnemySpriteRenderer 负责）
	_refresh_sprite()


## 下半身覆盖精灵：与 Sprite2D 同父、同坐标，只在没入水中的部分显示。
## 用「第二个精灵」而不是 shader —— 敌人贴图是 CanvasTexture（带法线），
## 自定义 canvas_item shader 必须自己重写 NORMAL_TEXTURE 采样，风险远大于收益。
func water_overlay() -> Sprite2D:
	if _water_overlay != null and is_instance_valid(_water_overlay):
		return _water_overlay
	if sprite == null or sprite.get_parent() == null:
		return null
	_water_overlay = Sprite2D.new()
	_water_overlay.name = "WaterSubmergeOverlay"
	_water_overlay.centered = true
	_water_overlay.region_enabled = true
	_water_overlay.z_index = sprite.z_index
	_water_overlay.z_as_relative = sprite.z_as_relative
	_water_overlay.visible = false
	_water_overlay.modulate = Color(1.0, 1.0, 1.0, water_submerge_alpha)
	sprite.get_parent().add_child(_water_overlay)
	_water_overlay.position = sprite.position
	return _water_overlay


# ═══════════════════════════════════════
# 联机表现接口（由 NetworkWorld 调用）
# ═══════════════════════════════════════

## Host 侧：特感白名单 id（非特感返回空串，快照不带该字段）。
func get_network_special_id() -> String:
	return String(special_data.id) if special_data != null else ""


## Host 侧：僵尸变体白名单 id（无变体/特感返回空串，快照不带该字段）。
func get_network_variant_id() -> String:
	return String(variant_data.id) if variant_data != null else ""


## entity_id 为 Host 分配的稳定实体 ID。presentation_only=true 时关闭本地 AI/判定。
func configure_network_entity(entity_id: int, presentation_only: bool) -> void:
	if presentation_only and network_entity_id != entity_id:
		_network_behavior_revision = -1
		_network_ai_state = ""
		_network_forced_target_peer_id = 0
		_forced_target_locked = false
		_forced_target = null
	network_entity_id = entity_id
	network_presentation_only = presentation_only
	velocity = Vector2.ZERO
	if network_presentation_only and is_node_ready():
		# 同 _ready：镜像存活期间保留实体碰撞（两端物理规则必须一致）。
		# 已知死亡时不要重新打开 —— apply_network_presentation 的 is_dead 分支与
		# apply_network_death 都会走无参版本把碰撞关掉，这里不能抢先开回来。
		if not _is_dead:
			_disable_network_simulation(true)


## Client 专用：应用 Host 快照；位置在 _process 中平滑，攻击/死亡帧由 Host 当前角色索引驱动。
func apply_network_presentation(new_position: Vector2, new_facing: int, moving: bool, hp: float, visual_char_index: int, is_dead: bool, is_headshot: bool, snap: bool = false, element_state: int = -1) -> void:
	if not network_presentation_only:
		return
	# 敌人实体不会原地复活：可靠死亡后跨通道迟到的存活热包不得恢复贴图/AI 表现。
	if _is_dead and not is_dead:
		return
	var was_dead := _is_dead
	var previous_hp := current_hp
	current_hp = clampf(hp, 0.0, max_hp)
	if not snap and not _is_dead and current_hp < previous_hp:
		var damage := previous_hp - current_hp
		_play_hit_feedback(Color.RED)
		var tree := get_tree()
		if tree and MAP_SCENE_QUERY.get_map_root(tree):
			DamageNumber.spawn(global_position + hurt_effect_offset, damage, MAP_SCENE_QUERY.get_map_root(tree))
		_play_pool(hurt_sound_pool, hurt_sound, hurt_sound_pitch)
	_facing = clampi(new_facing, FaceDir.DOWN, FaceDir.UP)
	_network_headshot_death = is_headshot
	## 尸体位置冻结（2026-09-24 用户实测「客户端丧尸变成尸体后位置有时会变一下」）：
	## 已经是尸体的实体不再接受任何权威坐标矫正。Host 的死亡坐标比客户端看到的最后位置
	## 领先约一个 RTT（客户端是在本地插值出来的位置上定格成尸体的），把快照坐标写回去
	## 就是肉眼可见的瞬移 —— 而 apply_network_death 早已把 _network_has_target 清空并
	## 期望尸体原地不动，此处却因「_network_has_target == false → 直接写 global_position」
	## 又把它拉回权威坐标。
	## ⚠ 只拦「已成尸体」：晚加入的 Client 首次从快照拿到一具尸体时 _is_dead 还是 false，
	## 必须照常吃 spawn/快照坐标，否则尸体会落在原点。
	var corpse_frozen: bool = _is_dead and is_dead
	if not corpse_frozen:
		if snap:
			_remote_interp.reset(new_position)
			global_position = new_position
			_network_target_position = new_position
			_network_has_target = false
		else:
			if not _network_has_target:
				global_position = new_position
			_remote_interp.push_sample(new_position)
			_network_target_position = new_position
			_network_has_target = true

	if is_dead:
		_is_dead = true
		_moving = false
		_disable_network_simulation()
		# 已切过死亡表的不动；未切的（晚加入 Client 只拿到快照）补一次死亡表现。
		if not _death_appearance_applied:
			apply_death_appearance(is_headshot)
			if death_texture == null:
				_refresh_sprite_with_index(visual_char_index if visual_char_index >= 0 else (headshot_char_index_2 if is_headshot else death_char_index))
		# ★补死亡音效（2026-09-30）：快照是**先于**可靠 death RPC 把 `_is_dead` 置位的
		# 另一条路径，而它以前完全不播音（RPC 到达后又被 `_is_dead` 早退吞掉）→
		# 「敌人死亡时有时候不会播放死亡音效」。
		# ⚠ 只补「本端看着它从活到死」：`snap`（首次同步/重连）里的既有尸体不补，
		#    否则中途加入时会一次性叠播一串死亡音。
		if not was_dead and not snap:
			_play_network_death_sfx_once(is_headshot)
		return

	_is_dead = false
	## ★客户端形态跟随（2026-10-13 用户实测「坦克走路无动画、只有跑步有，像平移」）：
	## 客户端的本地 `_run_mode` 会**永久锁死**——它的清除点 `notify_run_mode_hit()` 只在
	## 状态机（攻击/突进状态）里被调用，而 Client 的 StateMachine 被 `PROCESS_MODE_DISABLED`
	## （见 `_disable_network_simulation`）→ 一旦曾判定为跑步形态就再也回不到步行 →
	## 本地 `walk_char_index` 恒为跑步行。此后 Host 走路下发行走行时，下面旧逻辑把它
	## 误判成"非行走的动作帧"→ **停掉 animation_timer**、只画一张站立帧 → 走路变平移。
	## 修法：非动作表期间，**直接跟随快照的 `visual_char_index` 更新本地行走行**，
	## 使客户端形态与 Host 权威形态始终一致。动作表（攻击/突进）期间不受影响 —— 那由
	## `enemy_action_presentation` RPC 维护的 `has_action_texture()` + 快照动作帧驱动。
	if visual_char_index >= 0 and not has_action_texture() \
			and visual_char_index != walk_char_index:
		walk_char_index = visual_char_index
		_anim_step = 0
	# 旧热位置包可能晚于可靠 Discover 事件到达，不能把发现停顿恢复成追击踏步。
	update_moving(moving and _network_ai_state != "Discover")
	# 联机（09-22 实测「客户端丧尸攻击动画反复抽搐」根因）：Client 敌人显示动作帧
	# （攻击/突进/张嘴等非行走角色格）期间**必须停掉行走动画 timer** —— timer 回调
	# _on_animation_timer_timeout → _refresh_sprite() 会按 _anim_step 把 walk_char 的
	# 行走帧插进动作帧之间，与快照下发的动作帧互相覆盖，表现为「第二帧瞬间跳第一帧、又跳回
	# 第二帧」。与 Host 动作状态同规则（动作表激活期间禁 _refresh_sprite）。
	# ★判据用 `has_action_texture()`（由 announce_enemy_action RPC 同步），而非
	# `visual_char_index != walk_char_index` —— 后者会把「客户端锁死形态」误当动作帧。
	if has_action_texture():
		_anim_step = 0
		if animation_timer and not animation_timer.is_stopped():
			animation_timer.stop()
		if visual_char_index >= 0:
			_refresh_sprite_with_index(visual_char_index)
	elif animation_timer and animation_timer.is_stopped():
		animation_timer.start()
	# P0-B3 元素染色（炎/雷/氷）随快照同步；-1 = 本包未携带，保持现状。
	if element_state >= 0:
		apply_network_element_tint(element_state)


## Host 侧：把当前视觉状态压成 1 字节随敌人快照下发。
## bit0=炎 bit1=氷 bit2=雷（P0-B3）｜bit3=狂暴换皮（A5：尸潮 peak 的クリムゾンヘッド形态，
## Client 经 apply_network_element_tint 里的 set_rage 复现换皮；普通/狂暴图同布局，帧索引通用）。
func get_network_element_state() -> int:
	var state: int = 0
	if _burning_time > 0.0:
		state |= 1
	if _frozen_time > 0.0:
		state |= 2
	if _electro_time > 0.0:
		state |= 4
	if _rage:
		state |= 8
	return state


## Client 专用：按快照字节设置视觉状态（染色与狂暴换皮）。
## 染色与 _apply_element_tint 同一配色与优先级：氷 > 雷 > 炎。Client 不跑
## _update_element_status，染色完全由快照驱动，状态结束 Host 发 state=0 还原白。
## bit3=狂暴：set_rage 自带幂等闸（_rage == on 直接 no-op），不会每包重切贴图；
## 无狂暴图（variant_rage_texture == null）的实体自动 no-op。
func apply_network_element_tint(state: int) -> void:
	if state & 1 and not _is_dead:
		BurnEffect.attach(self)
	else:
		BurnEffect.detach(self)
	if not sprite:
		return
	# 新协议的狂暴状态由独立版本可靠事件驱动；旧热包不得回滚它。
	# 未收到新协议行为状态的旧服务端仍沿用 bit3。音效已有独立可靠事件。
	if _network_behavior_revision < 0:
		set_rage(bool(state & 8))
	if state & 2:
		sprite.modulate = ELEMENT_TINT_ICE
	elif state & 4:
		sprite.modulate = ELEMENT_TINT_ELECTRO
	elif state & 1:
		sprite.modulate = ELEMENT_TINT_BURN
	else:
		sprite.modulate = ELEMENT_TINT_NONE


## Client 只保存权威目标与发现表现；绝不调用状态机 enter/transition 或本地伤害。
func apply_network_behavior(revision: int, ai_state: String, locked: bool, peer_id: int,
		rage: bool, target: CharacterBody2D) -> void:
	if not network_presentation_only or revision < _network_behavior_revision:
		return
	_network_behavior_revision = revision
	_network_ai_state = ai_state
	_forced_target_locked = locked
	_network_forced_target_peer_id = peer_id if locked else 0
	_forced_target = target if locked and is_instance_valid(target) else null
	if locked:
		_player_ref = _forced_target
		_player_in_sight = is_instance_valid(_forced_target)
	# 释放锁定与 Host 一样保留当前追击目标，只停止强制绑定。
	# 发现/狂暴音已由 enemy_sfx_presentation 可靠转发，此处只更新贴图，避免双播。
	if not _is_dead:
		set_rage(rage)
	if ai_state == "Discover":
		update_moving(false)
	if discover_label:
		discover_label.visible = ai_state == "Discover" and not _is_dead


func get_network_forced_target_peer_id() -> int:
	return _network_forced_target_peer_id


## 玩家镜像可能晚于敌人创建，按保留的 peer 键重新绑定，不驱动 AI。
func refresh_network_forced_target(target: CharacterBody2D) -> void:
	if not network_presentation_only or not _forced_target_locked:
		return
	_forced_target = target if is_instance_valid(target) else null
	_player_ref = _forced_target
	_player_in_sight = is_instance_valid(_forced_target)


## Client 专用：立即应用 Host 可靠广播的死亡表现。
## 高频紧凑快照会跳过尸体（死物位置不再变化），死亡若只靠快照传递，
## Client 要等 2 秒一次的可靠世界重同步才能看到尸体 —— 期间丧尸会保持
## 最后一次快照的移动状态原地踏步。爆头死亡按 Host 相同节奏播放两帧倒地。
func apply_network_death(is_headshot: bool) -> void:
	if not network_presentation_only:
		return
	if _is_dead:
		# 快照路径可能已先一步置位 `_is_dead`（且那条路径不播音）→ 这里**补一次**音效。
		# 旧实现直接 return，等于把「已由快照标记死亡」的敌人永久静音（2026-09-30 修复）。
		_play_network_death_sfx_once(is_headshot)
		return
	_is_dead = true
	_network_headshot_death = is_headshot
	_moving = false
	_disable_network_simulation()
	# 尸体不再消费位置样本；留在当前位置，避免向 Host 死亡坐标跳帧。
	_network_has_target = false
	_remote_interp.reset(global_position)
	# Client 不走 _register_corpse()（尸体表是 Host 侧的），所以贴地要在这里单独接一次，
	# 否则联机时尸体留在 DecorLayer 按 y 排序，会盖住玩家 —— 用户报的"有时候在玩家上方"。
	_lay_corpse_on_ground()
	# 尸体 3 秒渐隐同理：Client 也走 _register_corpse()，这里必须单独启动一次，
	# 否则联机下只有 Host 侧的尸体会消失，Client 留下一具永久站立不动的"活尸"。
	if not is_headshot or death_texture != null:
		_start_corpse_lifecycle()
	_play_network_death_sfx_once(is_headshot)
	if is_headshot:
		if death_texture != null:
			# 特感：headshot_char_index_1/2 是行走表索引，不适用 → 直接死亡表终帧。
			apply_death_appearance(true)
		else:
			_refresh_sprite_with_index(headshot_char_index_1)
			_schedule_network_headshot_fall()
	else:
		apply_death_appearance(false)


## ★Client 死亡音效的**唯一出口**（2026-09-30）。幂等：同一条命只播一次，
## 无论死亡先由哪条路径（可靠 death RPC / 可靠世界重同步快照）传递到本端。
func _play_network_death_sfx_once(is_headshot: bool) -> void:
	if _network_death_sfx_done:
		return
	_network_death_sfx_done = true
	_play_sound(_death_stream(is_headshot),
		headshot_sound_pitch if is_headshot else death_sound_pitch,
		headshot_sound_volume_db if is_headshot else 0.0)
	if is_headshot:
		_play_headshot_effect_once()
		if death_texture == null:
			# 死亡 RPC 与快照任一先到，都保持首帧到同一个本地截止时间。
			_death_appearance_applied = true
			_refresh_sprite_with_index(headshot_char_index_1)
			_schedule_network_headshot_fall()


## ── 死亡音效取流（2026-10-02 修「有时候死亡没声音」）──
## 根因：`headshot_sound` **全项目无人配置**（`enemy.tscn` 与所有 enemy/special 的 .tres 都没有
## 这一行 → 恒为 null）→ `_play_sound(null)` 直接早退 → **每一次爆头死亡都是静音的**。
## 用户报的"有时候"正是"爆头的那几次"。
##
## 处理：**取不到专属爆头音就回退到普通死亡音**，保证任何死亡路径都必有声。
## （想要更狠的爆头反馈，在敌人 Inspector 里给 `headshot_sound` 指定专属音即可，
## 例如 `sound/グシャア.ogg`，无需改代码。）
func _death_stream(is_headshot: bool) -> AudioStream:
	if is_headshot:
		var hs: AudioStream = _pick_pool_stream(headshot_sound_pool)
		if hs != null:
			return hs
		if headshot_sound != null:
			return headshot_sound
	var ds: AudioStream = _pick_pool_stream(death_sound_pool)
	return ds if ds != null else death_sound


func get_headshot_pause_duration() -> float:
	return maxf(1.5, float(headshot_pause_frames) / 60.0)


func _play_headshot_effect_once() -> void:
	if _headshot_effect_played or headshot_effect == null or not is_inside_tree():
		return
	_headshot_effect_played = true
	var scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	if is_instance_valid(scene):
		VXAnimSprite.play_scene(headshot_effect, global_position, scene, 10.0, null, headshot_effect_offset)


func _schedule_network_headshot_fall() -> void:
	if _network_headshot_fall_started or not is_inside_tree():
		return
	_network_headshot_fall_started = true
	var tree := get_tree()
	if not tree:
		return
	# 单/多人统一按真实秒计，避免高刷新率下首帧提前结束。
	await tree.create_timer(get_headshot_pause_duration(), false).timeout
	if is_inside_tree() and _is_dead:
		_refresh_sprite_with_index(headshot_char_index_2)
		_play_pool(headshot_fall_sound_pool, headshot_fall_sound, headshot_fall_sound_pitch)
		_start_corpse_lifecycle()


func get_network_facing() -> int:
	return _facing


func is_moving_for_network() -> bool:
	return _moving


func get_network_ai_state() -> String:
	if _is_dead:
		return "HeadshotDeath" if _network_headshot_death else "Death"
	if network_presentation_only:
		return _network_ai_state
	var sm: Node = get_node_or_null("StateMachine")
	return sm.current_state.name if sm and sm.current_state else ""


func get_network_visual_char_index() -> int:
	return _current_char_index


func is_network_dead() -> bool:
	return _is_dead


func is_network_headshot_dead() -> bool:
	return _network_headshot_death


## 在状态机读取目标前验证实例仍存活且仍是有效目标，处理断线/切图时
## queue_free 的延迟释放边界。
## 【存活校验】目标玩家倒地/死亡（HP=0、躺地）后 _player_ref 仍指向它；
## 不在这里复核的话丧尸会继续追着尸体走、对着尸体空挥攻击动画。
## 校验失败时立即清空目标 —— Chase/Attack 随之回 Idle，Idle 的视野轮询
## 会自动改找附近仍在视野内的存活玩家；一个都没有就保持 Idle 待机。
func has_valid_player_target() -> bool:
	if is_instance_valid(_player_ref):
		if _is_player_body(_player_ref):
			return true
		_player_ref = null
		_player_in_sight = false
	velocity = Vector2.ZERO
	return false


## Host 专用：断线玩家释放前清除追击目标，避免状态机读取已释放节点。
func clear_target_if_matches(target: Node) -> void:
	if _player_ref != target:
		return
	_player_ref = null
	_player_in_sight = false
	velocity = Vector2.ZERO
	if _is_dead:
		return
	var sm: Node = get_node_or_null("StateMachine")
	if sm and sm.get_node_or_null("Idle"):
		sm._on_transition_requested("Idle")


## 关停本节点的本地模拟。
##
## `keep_body_collision`：**活的** Client 镜像要保留实体碰撞（见下），尸体不要。
##
## ★ 为什么镜像必须保留碰撞（2026-10-19 用户拍板方案 A）：
## Host 用真实物理模拟**所有**玩家（`network_world._simulate_host_players` →
## `move_with_corner_assist()` → `move_and_slide()`），而玩家 `collision_mask = 11`
## 含敌人层 8 → 玩家会被敌人实体挡住。Client 镜像原本把 `CollisionShape2D` 一起关掉，
## 本机预测于是直接穿身而过 —— **同一段输入两端物理规则不同**：Host 停在僵尸边缘，
## Client 已经推进 70px 量级。纠偏死区只有 `max(0.5, 最近速度 × RTT)`（跑动约 10~14px），
## 远超死区 → 逐帧回拽，就是用户报的「回弹」。
## 保留碰撞后两端规则一致；镜像的 `global_position` 是快照直写（不走 `move_and_slide`），
## 所以镜像之间只会重叠、不会互相推挤，也不会被玩家推动 —— 受影响的只有"玩家撞上去"。
## 剩余偏差只有镜像自身的插值滞后（敌速 × 滞后时间），量级落在死区附近，可接受。
##
## AI 状态机 / 视野 / 受击盒仍然要关：那些是"消费输入并产出结果"的模拟，
## 客户端再跑一遍就是双份结算（伤害已另有权威门控，这里不重复依赖它）。
func _disable_network_simulation(keep_body_collision: bool = false) -> void:
	velocity = Vector2.ZERO
	if $CollisionShape2D and not keep_body_collision:
		$CollisionShape2D.set_deferred("disabled", true)
	if vision_area:
		vision_area.set_deferred("monitoring", false)
		vision_area.set_deferred("monitorable", false)
	if hurt_area:
		hurt_area.set_deferred("monitoring", false)
		hurt_area.set_deferred("monitorable", false)
	var sm: Node = get_node_or_null("StateMachine")
	if sm:
		sm.process_mode = Node.PROCESS_MODE_DISABLED
	if discover_label:
		discover_label.hide()


func _setup_hurt_area() -> Area2D:
	## 创建受击碰撞体（Area2D + RectangleShape2D），位于独立的 hurtbox 层
	var area := Area2D.new()
	area.name = "HurtArea"
	area.collision_layer = 16   ## Layer 5 — hurtbox 层
	area.collision_mask = 0     ## 不需要检测任何东西

	var shape := CollisionShape2D.new()
	shape.name = "HurtShape"
	var rect := RectangleShape2D.new()
	rect.size = hurtbox_size
	shape.shape = rect
	shape.position = hurtbox_offset
	area.add_child(shape)

	add_child(area)
	return area


func guard_dead() -> bool:
	# 检查是否已死亡（HP<=0），如果未标记死亡则触发死亡流程
	# 返回 true 表示敌人已死亡，调用者应立即 return
	if _is_dead:
		return true
	if current_hp <= 0.0:
		_die(false)
		return true
	return false


func _on_animation_timer_timeout() -> void:
	if _moving:
		_anim_step = (_anim_step + 1) % WALK_SEQUENCE.size()
	_refresh_sprite()


# ═══════════════════════════════════════
# 外观
# ═══════════════════════════════════════

func update_facing_from_direction(move_dir: Vector2) -> void:
	if move_dir == Vector2.ZERO:
		return
	var new_facing: int
	if abs(move_dir.x) > abs(move_dir.y):
		new_facing = FaceDir.RIGHT if move_dir.x > 0 else FaceDir.LEFT
	else:
		new_facing = FaceDir.DOWN if move_dir.y > 0 else FaceDir.UP
	if new_facing != _facing:
		_facing = new_facing
		_refresh_sprite()


func set_facing(f: int) -> void:
	_facing = f
	_update_facing_sprite()


func _update_facing_sprite() -> void:
	_refresh_sprite()


func update_moving(moving: bool) -> void:
	_moving = moving
	if not moving:
		_anim_step = 0
	## 动作表激活期（攻击/突进）不重绘——帧归状态机管。否则攻击后摇的 update_moving(false)
	## 会按当前 walk_char_index（跑步形态=0）在攻击表上重画一帧站立（2026-09-15 用户反馈：
	## 后摇角色索引从 3 变 0），与 _apply_run_mode 的动作表保护同规则。
	if not has_action_texture():
		_refresh_sprite()


## 暴君（Tank / Boss 级）对玩家伤害缩放（2026-10-30 用户要求：整体减少 10%）。
## 只作用于 tank_enemies 组；普通感染者 / 特感不受影响。
const BOSS_PLAYER_DAMAGE_SCALE: float = 0.9


func _player_damage_scale() -> float:
	return BOSS_PLAYER_DAMAGE_SCALE if is_in_group("tank_enemies") else 1.0


## 敌人对玩家的最终攻击伤害 = attack_damage × 难度 enemy_damage 倍率（2026-09-16 用户反馈
## 「不管哪个难度攻击伤害都一样」—— 此前该倍率只被玩家**自己**的灼烧 DoT 消费过一处）。
## 普通攻击与首狩り都走这个入口，别再直接读 attack_damage。
## Client 侧不缩放：伤害由 Host 权威结算，两端各乘会造成数值分歧。
func get_final_attack_damage() -> float:
	if network_presentation_only:
		return attack_damage
	return attack_damage * Global.difficulty_enemy_damage() * _player_damage_scale()


## 酸弹最终伤害 = spit_damage × 难度 enemy_damage 倍率（与 get_final_attack_damage 同规则：
## Host/单机缩放，Client 不缩放，避免两端数值分歧）。
func get_spit_damage() -> float:
	if network_presentation_only:
		return spit_damage
	return spit_damage * Global.difficulty_enemy_damage() * _player_damage_scale()


## 舌头攻击最终伤害 = tongue_damage × 难度 enemy_damage 倍率（与吐酸同规则）。
func get_tongue_damage() -> float:
	if network_presentation_only:
		return tongue_damage
	return tongue_damage * Global.difficulty_enemy_damage() * _player_damage_scale()


## 火箭筒最终伤害 = rocket_damage × 难度 enemy_damage 倍率（与舌头/吐酸同规则）。
func get_rocket_damage() -> float:
	if network_presentation_only:
		return rocket_damage
	return rocket_damage * Global.difficulty_enemy_damage() * _player_damage_scale()


## 近战/突进/吐酸等敌人攻击的 source_id：实例 ID + 递增序列。
## （2026-09-17 女巫"隔下掉血"修复）玩家受击侧有 1s 源头去重，而近战每次挥击都传同一个
## 实例 ID → 攻击周期 <1s 的敌人（女巫/丧尸）第二爪必撞冷却窗被吞，第三爪放行，
## 表现为"1 有 2 无 3 有 4 无"。改成每次攻击唯一 ID：去重仍然拦得住"同一次挥击的
## 双路径重复判定"，但不再误杀合法的连续攻击。
var _attack_seq: int = 0

func next_attack_source_id() -> int:
	_attack_seq = (_attack_seq + 1) % 0xFFFFF
	return int(get_instance_id()) + _attack_seq


func get_facing_vector() -> Vector2:
	match _facing:
		FaceDir.DOWN:  return Vector2(0, 1)
		FaceDir.UP:    return Vector2(0, -1)
		FaceDir.LEFT:  return Vector2(-1, 0)
		FaceDir.RIGHT: return Vector2(1, 0)
	return Vector2(0, 1)


# ═══════════════════════════════════════
# 背刺（必杀）—— 原作 system.html ◆必殺
# ═══════════════════════════════════════
## 原作规则：「**从背后攻击** → 非 Boss 属性敌人**即死**，无视武器威力」；
## 实际判定 = **敌人与自己朝向相同**（玩家必须面朝敌人才能命中，所以"朝向相同"就是玩家站在敌人背后）。
## Boss 免疫即死 → 改吃 **1.5 倍伤害**。
##
## 【2026-10-02 用户补充】原作只有几何判定、实战很难撞上 →
## 再补一条：**尚未察觉玩家的敌人（Idle / 女巫徘徊 WitchIdle）从任意方向命中都算背刺**。
## 这同时兑现原作对女巫的说明「趁其安静绕背击杀」。
##
## ⚠ 背刺免疫**只认 Boss**（`tank_enemies` 组）：原作抗性表里「即死」与「必杀」是两列 ——
## ブレインディモス 即死 × 但**必杀 ○**，所以这里**不能**用 `instant_kill_immune` 当背刺免疫判据。
const BACKSTAB_FACING_DOT: float = 0.7    ## 敌我同向判据：cos45°≈0.707，留一点容差
const BACKSTAB_BOSS_MULT: float = 1.5     ## Boss 免疫即死 → 改吃 1.5 倍
@export var backstab_enabled: bool = true ## 总开关（留作按敌种关闭的口子）
## 背刺伤害数字的颜色（2026-10-02 用户要求）：**紫色** —— 与既有四种都不撞
## （白=普通 / 黄=爆头 / 红=玩家受伤 / 橙=燃烧），同屏一眼能认出「这是必杀」。
const BACKSTAB_DMG_COLOR: Color = Color(0.78, 0.45, 1.0)

## ── 卡墙自救（2026-10-02 用户实测「敌人会把其他敌人挤进墙里/屋顶里」）──
## 与 `Player._rescue_if_stuck()` 完全同构（同间隔 / 同确认次数 / 同探测半径），
## 判据**只看地图**（图块挡住 / 不在任何图块上）—— 故意不看同伴，
## 否则被敌人挤一下就误判成卡墙、把整群敌人反复瞬移。
const STUCK_CHECK_INTERVAL: float = 0.5   ## 检查间隔（秒）
const STUCK_CONFIRM_HITS: int = 2         ## 连续命中几次才动手（≈1 秒，滤掉瞬时假阳性）
const STUCK_PROBE_RADIUS: float = 16.0    ## 与 SpawnSpotResolver.PROBE_RADIUS 同口径
var _stuck_timer: float = 0.0
var _stuck_hits: int = 0

## ── 気まぐれ撤离运行时（ティンダロス，2026-10-19）──
## 触发与移动分离：本文件只负责"决定何时走"，实际位移由 EnemyChaseState 调 tick_flee。
var _disengage_age: float = 0.0
var _disengage_age_limit: float = -1.0   ## <0 = 尚未抽取（每只个体在 min~max 间随机）
var _disengage_roll_left: float = 0.0
var _flee_left: float = 0.0
var _flee_dir: Vector2 = Vector2.DOWN

## 本击是否为背刺。**由 apply_backstab 置位，take_damage 开头消费并清零** ——
## 用一次性标志而不是加参数，是为了不动 take_damage 的既有签名（调用点很多）。
var _backstab_this_hit: bool = false


## 是否"尚未察觉玩家"（Idle=还没进 Discover；女巫徘徊态同理）。
func is_undiscovered() -> bool:
	var sm: Node = get_node_or_null("StateMachine")
	if sm == null or sm.current_state == null:
		return false
	var n: String = sm.current_state.name
	return n == "Idle" or n == "WitchIdle"


## 这一击是否构成背刺。`direction` 语义与 take_damage 一致（伤害传播前向）。
func is_backstab_hit(direction: Vector2) -> bool:
	if not backstab_enabled or _is_dead:
		return false
	if is_undiscovered():
		return true                       ## 未察觉 → 任意方向可背刺
	if direction == Vector2.ZERO:
		return false
	return get_facing_vector().dot(direction.normalized()) >= BACKSTAB_FACING_DOT


## 背刺结算：改写这一击的伤害。
## 非 Boss → 拉满到「当前 HP + 1」（走正常死亡路径：尸体 / 死亡动画 / 掉落照常）；
## Boss → 免疫即死，只吃 BACKSTAB_BOSS_MULT 倍。
func apply_backstab(final_damage: float) -> float:
	_backstab_this_hit = true   ## 供 take_damage 把伤害数字染成紫色
	if is_in_group("tank_enemies"):
		print("[背刺] Boss 免疫必杀 → 改吃 %.1f 倍伤（%.0f → %.0f）"
			% [BACKSTAB_BOSS_MULT, final_damage, final_damage * BACKSTAB_BOSS_MULT])
		return final_damage * BACKSTAB_BOSS_MULT
	print("[背刺] ★必杀！%s（%s）" % [name, "未察觉" if is_undiscovered() else "绕背同向"])
	return maxf(final_damage, current_hp + 1.0)


## ── 正面抗性结算 ──
## 判定"这一击是否落在敌人正面扇区内"，并按配置缩放伤害。
##
## direction 语义（调用方约定）：伤害的**传播前向** ——
##   · 子弹：子弹飞行方向；
##   · 近战/推击：攻击者的朝向 get_facing_vector()；
##   · 投掷爆炸：从爆心指向敌人的方向。
## 三种都满足"该向量指向敌人被击中的那一侧"，因此：
##   把 direction 反向（= 从敌人指向攻击者的方向），与敌人自身朝向比夹角，
##   夹角 ≤ frontal_arc_degrees 即视为"敌人在正面承受这一击"。
##
## 完全回避（mult=0）时返回 0：调用方后续的属性结算/掉血/硬直都会自然停摆
## 命中方向是否落在「正面扇区」内：取反得到"敌人指向攻击者"的方向，与朝向点积 ≥ cos(半角)。
## 扇区半角 = `frontal_arc_degrees`（60 → 合计 120°）。
func _is_in_frontal_arc(direction: Vector2) -> bool:
	if direction == Vector2.ZERO:
		return false
	var to_attacker: Vector2 = -direction.normalized()
	if to_attacker == Vector2.ZERO:
		return false
	var facing_vec: Vector2 = get_facing_vector()
	if facing_vec == Vector2.ZERO:
		return false
	var arc: float = clampf(frontal_arc_degrees, 0.0, 180.0)
	return to_attacker.dot(facing_vec) >= cos(deg_to_rad(arc))


## （damage>0 的分支全部跳过），但依然走完"被弹开"的红色闪白与音效。
func _apply_frontal_resist(damage: float, direction: Vector2) -> float:
	var in_arc: bool = _is_in_frontal_arc(direction)
	## ★正面走位（2026-10-31 用户纠正「猎杀者前方无敌是错的」）：
	## 正面命中**照常吃伤害**，但要额外触发一次快速侧向换位（见 take_damage 的消费点）。
	## 注意放在下面「倍率 = 1.0 直接返回」之前，否则默认配置下永远走不到。
	if in_arc and frontal_dodge_force > 0.0:
		_frontal_dodge_pending = true
	if frontal_damage_mult >= 1.0 and not frontal_normalize:
		return damage
	if not in_arc:
		return damage  # 落在背面/侧面 → 全额
	var before: float = damage
	if frontal_normalize:
		# Normalize：减免与伤害成比例 → 高伤削得多（对齐原作 Tyrant 设计意图）
		damage = maxf(0.0, damage - damage * clampf(frontal_normalize_ratio, 0.0, 1.0))
	else:
		damage = damage * clampf(frontal_damage_mult, 0.0, 1.0)
	if damage < before:
		# 反馈：正面抗性触发的"弹开"表现（金色偏白闪 + 弹开音效）
		_play_hit_feedback(Color(1.0, 0.95, 0.6, 1.0), 0.08)
		if damage <= 0.0:
			## 完全回避（Hunter β 正面 120°）：加足反馈 —— 弹开音效 + 「無効」飘字。
			## 2026-09-16 用户实测反馈：只有闪白时玩家以为"打不死/枪坏了"。
			_play_pool(frontal_block_sound_pool, frontal_block_sound, frontal_block_sound_pitch)
			var tree := get_tree()
			if tree and MAP_SCENE_QUERY.get_map_root(tree):
				DamageNumber.spawn(global_position + hurt_effect_offset, 0.0,
					MAP_SCENE_QUERY.get_map_root(tree), 0, Color(1.0, 0.95, 0.6), "無効")
			## 联机：整段表现必须一起转发（0 伤害走不了伤害通道，见 network_block_applied 注释）。
			network_block_applied.emit(global_position + hurt_effect_offset)
		print("[敵人] 正面抗性: %d → %d（扇区 ±%d°）" % [int(before), int(damage), int(frontal_arc_degrees)])
	return damage


## 获取攻击动画每帧持续时间（秒）
## 优先使用 attack_frame_durations[seq_idx]，为空则使用默认值
func get_attack_frame_duration(seq_idx: int) -> float:
	if attack_frame_durations.size() > seq_idx:
		return attack_frame_durations[seq_idx]
	return 0.1


# ═══════════════════════════════════════
# 伤害
# ═══════════════════════════════════════

## 是否为特感（`special_enemies` 组 或 已注入 SpecialEnemyData）。
## ⚠ Boss 级特感**同时**在 `special_enemies` 与 `tank_enemies` 里 —— 调用方必须先判 Boss，
## 否则会把 Boss 当成普通特感做倍率削减（应完全免疫硬直）。
func is_special_enemy() -> bool:
	return special_data != null or is_in_group("special_enemies")


## source_is_explosive：本次伤害是否来自**爆炸家族**（RPG/榴弹/弩等，即 bullet 的
## explosion_radius > 0）。2026-09-27 新增，专供 Tank（暴君）抗打断判定 —— 见下方抗打断门。
func take_damage(damage: float, knockback_force: float, direction: Vector2, is_headshot: bool = false, knockback_stun: float = 0.0, hitstun_duration: float = 0.0, source_id: int = 0, element: int = 0, source_is_explosive: bool = false, keep_knockback_on_freeze: bool = false) -> void:
	# 镜像只消费 Host 的受击表现，不允许本地弹丸/状态误调用扣血或迁移 AI。
	if network_presentation_only or _is_dead:
		return
	## 每击重新判定「正面走位」，避免上一击的标记泄漏到背刺/侧击上。
	_frontal_dodge_pending = false

	# ── 正面抗性（特感：Hunter β 回避 / Tyrant Normalize）──
	# ★背刺一次性标志：**在这里（受击入口）消费并清零**，而不是在伤害数字那一行 ——
	#   避免中途任何早退把标志泄漏给同一次敌人的下一次受击。
	var backstab_hit: bool = _backstab_this_hit
	_backstab_this_hit = false

	# 必须在属性结算与 HP 扣减之前：完全回避时不应触发燃烧/冻结/掉血，
	# 但仍要播放"被弹开"的反馈，让玩家知道"这个方向打不进去"。
	if damage > 0.0:
		damage = _apply_frontal_resist(damage, direction)
		## 完全回避（Hunter β 正面扇区）时标记：后续"推击"分支据此跳过误打印与二次闪白，
		## 但**不早退** —— 受击转向、Idle→Discover、击退/硬直等既有副作用必须照常走
		## （2026-09-16 回归：早退会让敌人停在 Idle，正面抗性测试 45° 用例因此失败）。
		_front_blocked_this_hit = damage <= 0.0

	# ── 属性结算（原作 §4.5，按抗性表）──
	# 氷：冻结中受 1.5 倍（"一击粉碎"的数值化）
	if _frozen_time > 0.0:
		damage *= FROZEN_DMG_MULT
	## ★普通小硬直门槛（2026-11-02）：单次伤害 < 40 的武器不产生硬直。
	## 放在属性结算**之前** —— 感电/冻结会在下面重新注入 hitstun，不能被误清。
	if not source_is_explosive and damage < HITSTUN_MIN_DAMAGE:
		hitstun_duration = 0.0

	## ── 控制抗性（2026-11-02 用户需求）──
	## Boss（tank_enemies）与特感（special_enemies）都比普通丧尸抗打断：
	##   · Boss：**完全免疫硬直**（含爆炸震慑、感电/冻结定身），只有「爆炸 + 单次伤害 ≥ 200」
	##     才吃一段短击退 —— 否则玩家拿 RPG 连射就能把 Boss 永久钉在原地。
	##   · 特感：击退力度/时长与硬直按倍率削减，元素定身同样缩短。
	## 倍率必须在**属性注入之前**算好：元素时长若在注入后再缩，会与 maxf 互相覆盖。
	var boss_control_immune: bool = is_in_group("tank_enemies")
	var special_control: bool = not boss_control_immune and is_special_enemy()
	if special_control:
		knockback_force *= SPECIAL_KNOCKBACK_FORCE_SCALE
		knockback_stun *= SPECIAL_KNOCKBACK_STUN_SCALE
		hitstun_duration *= SPECIAL_HITSTUN_SCALE
	var control_hitstun_scale: float = SPECIAL_HITSTUN_SCALE if special_control else 1.0

	## ★氷 = 真冻结（2026-10-27 修复）：液体窒素这类**爆炸型**投掷物必带击退，而下面
	## `has_hitstun` 的条件是"**没有**击退" → 2.5s 冻结硬直从来没生效过（实测只剩蓝色染色
	## 与 1.5 倍易伤，敌人 0.3s 击退后照常行动）。这里给氷开"冻结优先"通道：
	## 清掉击退位移、改走原地 Hitstun，并允许从 Idle / Discover / Attack 打断。
	var ice_freeze: bool = false
	# 雷=感电 / 氷=冻结：并入硬直（Hitstun 状态即"原地冻结、攻击不能"）
	match element:
		WeaponData.Element.LIGHTNING:
			## Boss 免疫定身（2026-11-02）：跳过注入 = 不感电、不染色、不进硬直。
			if not resist_lightning and not boss_control_immune:
				var electro_sec: float = ELECTRO_TIME * control_hitstun_scale
				hitstun_duration = maxf(hitstun_duration, electro_sec)
				_electro_time = electro_sec
		WeaponData.Element.ICE:
			if not resist_ice and not boss_control_immune:
				ice_freeze = true
				## 默认清击退 = "冻在原地"（2026-10-27 让冻结硬直真正生效的关键）。
				## 例外：爆炸外圈的冲击波传 `keep_knockback_on_freeze = true`，
				## 允许"推飞 + 冻住"同时发生 —— 否则冰属性爆炸的外圈就不推人了。
				if not keep_knockback_on_freeze:
					knockback_force = 0.0
					knockback_stun = 0.0
				var freeze_sec: float = FREEZE_TIME * control_hitstun_scale
				hitstun_duration = maxf(hitstun_duration, freeze_sec)
				_frozen_time = freeze_sec
		WeaponData.Element.FIRE:
			if not resist_fire:
				# tick 只在首燃清零（防火海连续点燃饿死 DoT）；重复点燃只重置持续时间
				if _burning_time <= 0.0:
					_burn_tick = 0.0
				_burning_time = BURN_TIME
				BurnEffect.attach(self)  # 跟随火焰行走图（重复点燃复用同一实例）
		_:
			pass
	_apply_element_tint()

	# 源头去重 + 调试打印
	if source_id != 0:
		var _now: int = Time.get_ticks_msec()
		_clean_expired_damage_sources(_now)
		if source_id in _recent_damage_sources:
			if _now - _recent_damage_sources[source_id] < DAMAGE_SOURCE_COOLDOWN_MSEC:
				print("[敵人] ★★★ 源头去重拦截！source_id=%d 帧=%d ★★★" % [source_id, Engine.get_physics_frames()])
				return
		_recent_damage_sources[source_id] = _now

	# 提前获取当前状态（用于推击闪白判定）
	var sm: Node = get_node_or_null("StateMachine")
	var current_state: String = sm.current_state.name if sm and sm.current_state else ""

	var hp_before := current_hp
	current_hp = maxf(0.0, current_hp - damage)
	var actual_damage := maxf(0.0, hp_before - current_hp)
	if actual_damage > 0.0:
		network_damage_applied.emit(actual_damage, global_position + hurt_effect_offset, is_headshot, backstab_hit)
	if damage > 0.0:
		print("[敵人] 受到伤害: %d | HP: %.0f/%.0f | 爆头=%s | source=%d" % [int(damage), current_hp, max_hp, str(is_headshot), source_id])
		_play_hit_feedback(Color.RED)
	elif not _front_blocked_this_hit:
		print("[敵人] 被推击 | HP: %.0f/%.0f" % [current_hp, max_hp])
		# 已在击退/硬直状态中，不重复播放闪白
		if current_state != "Knockback" and current_state != "Hitstun":
			_play_hit_feedback(Color(3, 3, 3, 1), 0.08)

	# 弹出伤害数字（0 伤害如推击不弹出）
	if damage > 0.0:
		var tree := get_tree()
		if tree and MAP_SCENE_QUERY.get_map_root(tree):
			## 颜色优先级：背刺（紫）> 爆头（黄）> 普通（白）
			var dmg_color: Color = BACKSTAB_DMG_COLOR if backstab_hit \
				else (Color(1.0, 0.85, 0.2) if is_headshot else Color.WHITE)
			DamageNumber.spawn(global_position + hurt_effect_offset, damage, MAP_SCENE_QUERY.get_map_root(tree), 0, dmg_color)

	# 播放受伤音效（0 伤害不播放）
	if damage > 0.0:
		_play_pool(hurt_sound_pool, hurt_sound, hurt_sound_pitch)

	## ★Tank / Boss 抗打断（2026-11-02 二次收紧）：
	## 旧规则「非爆炸免疫、爆炸 ≥200 可推且照吃 1.7s 震慑」被 RPG 连射打穿 ——
	## 爆炸的震慑硬直现在**对 Boss 完全无效**，无论多少伤害都不进 Hitstun；
	## 只有「爆炸家族 + 单次伤害 ≥200」才保留一段 0.2s 的击退位移作打击反馈。
	if boss_control_immune:
		hitstun_duration = 0.0
		if not source_is_explosive or damage < BOSS_KNOCKBACK_MIN_DAMAGE:
			knockback_force = 0.0
			knockback_stun = 0.0

	# 设置击退参数（所有状态统一设置，包括 Idle）
	## 记下旧力度：已在击退中时，只有「明显更强」的一击才允许重启击退（见下方状态切换）。
	var prev_kb_force: float = _knockback_force
	var has_knockback: bool = knockback_force > 0.0 and knockback_stun > 0.0
	if has_knockback:
		_knockback_dir = direction.normalized()
		_knockback_force = knockback_force
		_knockback_stun = knockback_stun

	## ★正面走位（2026-10-31 用户纠正「猎杀者前方无敌」）：被正面命中时**不是后退**，
	## 而是以很快的速度侧向换位（左右交替），让玩家难以预判；位移结束立刻回 Chase 继续扑人。
	## 覆盖上面的标准击退参数；不减免伤害（`frontal_damage_mult` 保持 1.0）。
	if _frontal_dodge_pending:
		_frontal_dodge_pending = false
		if direction != Vector2.ZERO:
			_dodge_sign = -_dodge_sign
			_knockback_dir = direction.normalized().orthogonal() * float(_dodge_sign)
			_knockback_force = frontal_dodge_force
			_knockback_stun = frontal_dodge_stun
			hitstun_duration = 0.0
			_hitstun_after_knockback = false
			## 第二阶段：侧移结束后朝玩家高速突进（由 Knockback 状态执行）。
			_dodge_dash_pending = frontal_dodge_dash_force > 0.0 and frontal_dodge_dash_time > 0.0
			has_knockback = true
			print("[敵人] 正面走位：侧移 %.0f / %.2fs" % [frontal_dodge_force, frontal_dodge_stun])

	# 设置硬直时长（无击退位移的原地冻结，击退优先）
	var has_hitstun: bool = hitstun_duration > 0.0 and not has_knockback
	## ★2026-10-30：击退 + 硬直可以叠加 —— 先被推开，位移结束后原地硬直。
	## 爆炸物「击退 + 几秒震慑」与胖虎 SA 都依赖这条；没有它，hitstun 会被
	## `not has_knockback` 吞掉，只剩 0.3s 击退位移。
	_hitstun_after_knockback = has_knockback and hitstun_duration > 0.0
	if hitstun_duration > 0.0:
		_hitstun_duration = hitstun_duration
	if has_hitstun:
		_knockback_dir = direction.normalized()  # 仅用于朝向伤害来源

	## ── 女巫：被攻击 = 立刻惊动（2026-10-25）──
	## 必须放在下面 Idle / Knockback 分支**之前**：女巫的初始状态是 WitchIdle，
	## `current_state == "Idle"` 不成立；而子弹自带击退，会把她推进 Knockback → 结束后回 Chase，
	## 全程既不尖叫也不加速 —— 玩家看到的就是"一只会站桩的普通怪"。这里直接接管状态路由。
	## 代价是女巫不吃击退/硬直：原作里被惊动的女巫本来就不该被打退。
	if witch_enabled and not witch_enraged:
		## 成就「绅士」：**打到就算刺激**，哪怕这一击直接打死她（下面会走 _die 早退，
		## 不会经过 startle_witch，所以钩子必须在这之前）。重复调用是幂等的。
		ACHIEVEMENTS.on_witch_startled()
		if current_hp <= 0.0:
			_die(is_headshot)
			return
		startle_witch("被攻击")
		return

	# 如果处于 Idle 状态（未发现玩家）→ 被发现 + 击退/Discover
	# 注意：Idle 状态下硬直不生效，先进 Discover（"！"发现玩家）
	if current_state == "Idle":
		_try_find_player()
		update_facing_from_direction(-direction)
		_play_sound(get_discover_sound(), get_discover_pitch())

		if current_hp <= 0.0:
			_die(is_headshot)
			return

		if sm:
			## 冻结优先进 Hitstun（原地冻住，不播"！"→Discover 解锁流程）。
			## 2026-11-01 例外：`keep_knockback_on_freeze`（爆炸外圈）会保留击退 →
			## `has_knockback` 为真时改走 Knockback，把敌人**先推飞**，
			## 位移结束再由 `_hitstun_after_knockback` 接回 Hitstun 冻住。
			if ice_freeze and not has_knockback and sm.get_node_or_null("Hitstun"):
				sm._on_transition_requested("Hitstun")
			elif has_knockback and sm.get_node_or_null("Knockback"):
				sm._on_transition_requested("Knockback")
			else:
				sm._on_transition_requested("Discover")
		return

	if current_hp <= 0.0:
		_die(is_headshot)
		return

	# 击退/硬直判定（非 Idle 状态）
	# 硬直仅在追击状态下生效，攻击/发现状态不跳过
	# Exhausted（力竭倒地）视同受控例外：只掉血+闪色，不被击退/硬直打断 ——
	# 倒地是给玩家的输出窗口，不能被流弹搅成反复起倒。
	if sm:
		## ★2026-10-31 用户实测修复：**硬直中再被推/炸应当继续后退**。
		## 旧实现把 "Knockback"/"Hitstun" 一起放进 blocked_states → 硬直期间推击完全没反应。
		## 现在：
		##   · Hitstun → 允许直接切 Knockback（硬直可被击退打断）；
		##   · 已在 Knockback → 只有力度明显更大（>1.2 倍）才重启，避免连锁推挤每帧刷新把敌人钉住。
		var blocked_states: Array[String] = ["Death", "HeadshotDeath", "Exhausted"]
		var can_knock: bool = has_knockback and not current_state in blocked_states
		## ★2026-10-31 二次调整：门槛 1.2 → 1.0，且改成**严格小于**才忽略 ——
		## 同样力度的一击（比如连着两次同种推击）也要能重新触发，否则"推了没反应"依旧会出现。
		if can_knock and current_state == "Knockback" and knockback_force < prev_kb_force * 1.0:
			can_knock = false
		if can_knock:
			if sm.get_node_or_null("Knockback"):
				sm._on_transition_requested("Knockback")
			else:
				print("[敵人] StateMachine 中未找到 Knockback 状态节点")
		elif has_hitstun and (current_state == "Chase" or (ice_freeze and not current_state in blocked_states)):
			if sm.get_node_or_null("Hitstun"):
				sm._on_transition_requested("Hitstun")
			else:
				print("[敵人] StateMachine 中未找到 Hitstun 状态节点")


func play_network_hurt_presentation(damage: float, impact_position: Vector2 = global_position,
		is_headshot: bool = false, backstab: bool = false) -> void:
	if damage <= 0.0:
		return
	_play_hit_feedback(Color.RED)
	var tree := get_tree()
	if tree and MAP_SCENE_QUERY.get_map_root(tree):
		## 颜色优先级同 take_damage：背刺（紫）> 爆头（黄）> 普通（白）
		var dmg_color := BACKSTAB_DMG_COLOR if backstab \
			else (Color(1.0, 0.85, 0.2) if is_headshot else Color.WHITE)
		DamageNumber.spawn(impact_position, damage, MAP_SCENE_QUERY.get_map_root(tree), 0, dmg_color)
	_play_pool(hurt_sound_pool, hurt_sound, hurt_sound_pitch)


## Client 表现接口（NetworkWorld.enemy_block_presentation 调用）：重放正面抗性的
## 「弹开」表现 —— 金色偏白闪 + 弹开音效 + 「無効」飘字。只做表现，不动 HP。
func play_network_block_presentation(impact_position: Vector2 = global_position) -> void:
	_play_hit_feedback(Color(1.0, 0.95, 0.6, 1.0), 0.08)
	_play_pool(frontal_block_sound_pool, frontal_block_sound, frontal_block_sound_pitch)
	var tree := get_tree()
	if tree and MAP_SCENE_QUERY.get_map_root(tree):
		DamageNumber.spawn(impact_position, 0.0, MAP_SCENE_QUERY.get_map_root(tree), 0,
			Color(1.0, 0.95, 0.6), "無効")


func _clean_expired_damage_sources(now: int) -> void:
	## 清理超过冷却时间的伤害源记录，防止字典无限增长
	var to_erase: Array[int] = []
	for sid: int in _recent_damage_sources:
		if now - _recent_damage_sources[sid] >= DAMAGE_SOURCE_COOLDOWN_MSEC:
			to_erase.append(sid)
	for sid: int in to_erase:
		_recent_damage_sources.erase(sid)

## 播放受击反馈（闪红/渐隐/闪白）
## hit_color: 变色目标颜色（受击=红，推击=亮白）
## duration: 持续时间（秒），<0 则使用节点默认 hit_feedback_duration
func _play_hit_feedback(hit_color: Color = Color.RED, duration: float = -1.0) -> void:
	## 自动化用例开关（默认 false）：见 Global.suppress_hit_presentation 注释。
	if Global.suppress_hit_presentation:
		return
	if duration < 0.0:
		duration = hit_feedback_duration
	if not sprite:
		return
	# 终止已有的反馈 tween
	if has_meta("_hf_tween"):
		var old: Tween = get_meta("_hf_tween")
		if old and old.is_valid():
			old.kill()
	if hit_feedback_mode == 0:
		# 闪模式：瞬间变色 → 渐变恢复
		## ⚠ 恢复目标不是写死的白：冻结/感电期间被打，旧实现 tween 回 WHITE 就把元素染色洗掉了，
		## 只剩"闪一下白"——这是"冻住了看不出被冻"的主要原因。恢复到当前元素色，
		## 末尾再补一次回调：tween 期间状态可能刚好结束，按**当时**状态重上一次才准。
		var tween := create_tween()
		set_meta("_hf_tween", tween)
		tween.tween_property(sprite, "modulate", hit_color, 0.0)
		tween.tween_property(sprite, "modulate", element_tint_color(), duration)
		tween.tween_callback(_apply_element_tint)
	else:
		# 渐隐模式：变色 → 颜色渐渐消失
		sprite.modulate = hit_color
		var tween := create_tween()
		set_meta("_hf_tween", tween)
		tween.tween_property(sprite, "modulate", element_tint_color(), duration)
		tween.tween_callback(_apply_element_tint)
	print("[受击反馈] color=%s duration=%.2fs mode=%d" % [hit_color, duration, hit_feedback_mode])


func _die(is_headshot: bool) -> void:
	_is_dead = true
	_network_headshot_death = is_headshot
	died.emit(self)  ## 击杀统计挂点（防重复：_is_dead 已挡住重复进入 _die）
	BurnEffect.detach(self)  ## 烧死的尸体不留火焰（_update_element_status 死态早退不摘，在此统一摘）
	_maybe_drop_loot()  ## ★掉落结算：所有死亡路径（含爆头）的唯一汇合点，_is_dead 已保证只算一次
	print("[敵人] 死亡！类型=%s" % ("爆头" if is_headshot else "普通"))

	_play_sound(_death_stream(is_headshot),
		headshot_sound_pitch if is_headshot else death_sound_pitch,
		headshot_sound_volume_db if is_headshot else 0.0)
	if is_headshot:
		_play_headshot_effect_once()

	var sm: Node = get_node_or_null("StateMachine")
	if sm:
		var death_state_name: String = "HeadshotDeath" if is_headshot else "Death"
		if sm.get_node_or_null(death_state_name):
			sm._on_transition_requested(death_state_name)
		else:
			_become_corpse(is_headshot)


## ★敌人死亡掉落结算（2026-10-01 用户需求："原作是敌人死亡后会掉一些物品，药品和武器都会掉"）。
##
## 池的优先级：敌人自身专属池（ZombieVariant.drop_pool / SpecialEnemyData.drop_pool）
##   → 回落地图的 DirectorConfig.enemy_drop_pool。两者都空 = 这只不掉东西。
## 概率同理：敌人自身 drop_chance（≥ 0 才生效）→ 地图按类别的默认值
##   （普通 12% / 特感 50% / Boss 必掉，全部可在 DirectorConfig 里调）。
##
## ⚠ **权威唯一出口**：Client 是纯表现镜像（network_presentation_only）→ 一律不本地 roll，
## 否则两端各抽一次会多出 Host 不认的物件（与 random_pickup 的 09-22 教训同源）。
## 掉落物落进 `ground_pickup` 组 → NetworkWorld `_register_untracked_host_pickups` 自动收编下发。
func _maybe_drop_loot() -> void:
	if network_presentation_only:
		return
	var director: Node = get_node_or_null("/root/Director")
	if director == null:
		return
	var cfg_raw: Variant = director.get("current_config")
	if cfg_raw == null or not is_instance_valid(cfg_raw):
		return
	var cfg: Node = cfg_raw as Node
	if cfg == null:
		return

	var pool: Resource = null
	var chance: float = -1.0
	if special_data != null:
		pool = special_data.drop_pool
		chance = special_data.drop_chance
	elif variant_data != null:
		pool = variant_data.drop_pool
		chance = variant_data.drop_chance
	if pool == null:
		pool = cfg.get("enemy_drop_pool") as Resource
	if pool == null:
		return

	if chance < 0.0:
		if is_in_group("tank_enemies"):
			chance = float(cfg.get("enemy_drop_chance_boss"))
		elif special_data != null:
			chance = float(cfg.get("enemy_drop_chance_special"))
		else:
			chance = float(cfg.get("enemy_drop_chance_common"))
	if chance <= 0.0 or randf() > clampf(chance, 0.0, 1.0):
		return

	var dropped: Node2D = LOOT_DROPPER.spawn_from_pool(pool, global_position, self)
	if dropped != null:
		print("[敵人] 死亡掉落: %s @ (%d, %d)" % [
			dropped.name, int(global_position.x), int(global_position.y)])


func _become_corpse(is_headshot: bool) -> void:
	_network_headshot_death = is_headshot
	if is_headshot:
		_play_headshot_effect_once()
	_disable_for_corpse()

	if is_headshot:
		if death_texture != null:
			# 特感：headshot_char_index_1/2 是行走表索引，不适用 → 直接死亡表终帧。
			apply_death_appearance(true)
			_register_corpse()
			return
		_refresh_sprite_with_index(headshot_char_index_1)
		var delay_timer: Timer = Timer.new()
		delay_timer.wait_time = get_headshot_pause_duration()
		delay_timer.one_shot = true
		delay_timer.timeout.connect(_on_headshot_delay_done.bind(delay_timer))
		add_child(delay_timer)
		delay_timer.start()
	else:
		apply_death_appearance(false)

	_register_corpse()


func _on_headshot_delay_done(timer: Timer) -> void:
	_refresh_sprite_with_index(headshot_char_index_2)
	_play_pool(headshot_fall_sound_pool, headshot_fall_sound, headshot_fall_sound_pitch)
	timer.queue_free()


func _disable_for_corpse() -> void:
	if $CollisionShape2D:
		$CollisionShape2D.set_deferred("disabled", true)
	# 尸体贴地（reparent 到 GroundLayer）在 _register_corpse() 里统一做 ——
	# 那是所有死亡路径的唯一汇合点，放在这里会被其它路径漏掉（2026-09-11 实际发生过）。
	if vision_area:
		vision_area.set_deferred("monitoring", false)
		vision_area.set_deferred("monitorable", false)
	if hurt_area:
		hurt_area.set_deferred("monitoring", false)
		hurt_area.set_deferred("monitorable", false)
	var sm: Node = get_node_or_null("StateMachine")
	if sm:
		sm.set_process(false)
		sm.set_physics_process(false)
	if animation_timer:
		animation_timer.stop()
	if discover_label:
		discover_label.hide()
	_moving = false
	velocity = Vector2.ZERO


## 变成尸体的唯一收尾点：贴到最底层 + 注册进全局尸体表。
## ⚠ 三条 Host 侧死亡路径（EnemyDeathState / EnemyHeadshotDeathState / _become_corpse 兜底）
## 全部只经过这里，所以「尸体永远在所有单位下方」这条规则不会再被某条路径漏掉；
## Client 侧的表现路径见 apply_network_death()。
## 尸体生命周期（2026-09-16 用户定）：尸体不再永久保留。
## 死亡后保持 CORPSE_DELAY 秒 → 渐隐 CORPSE_FADE 秒 → 摘除注册并清除实体。合计 3.0 秒。
## 实现要点：
##   · 淡出用**自身 Node2D 的 modulate**，与 sprite.modulate 的受击闪白/元素染色相乘，
##     互不干扰（enemy.gd 只改 sprite.modulate，self.modulate 全程空闲）。
##   · 用 Tween 而非 _process 计时 —— 进 Death 状态后 _disable_for_corpse() 会关掉处理循环。
const CORPSE_DELAY: float = 1.2   ## 死亡后保持不透明的时间（秒）
const CORPSE_FADE: float = 1.8    ## 渐隐时长（秒）

func _register_corpse() -> void:
	_lay_corpse_on_ground()
	_start_corpse_lifecycle()
	if not Global:
		return
	Global.register_corpse(self)


## 启动尸体淡出。幂等（重复调用只生效一次）；联机 Client 侧由 apply_network_death 调用。
func _start_corpse_lifecycle() -> void:
	if not is_inside_tree():
		return
	if has_meta("_corpse_tween"):
		return
	modulate = Color(1, 1, 1, 1)
	var tw: Tween = create_tween()
	set_meta("_corpse_tween", tw)
	tw.tween_interval(CORPSE_DELAY)
	tw.tween_property(self, "modulate:a", 0.0, CORPSE_FADE)
	tw.tween_callback(_despawn_corpse)


## 淡出结束：摘除全局尸体注册并清除敌人实体。
func _despawn_corpse() -> void:
	if Global and Global.has_method("unregister_corpse"):
		Global.unregister_corpse(self)
	queue_free()


## 尸体贴地（用户规则 2026-09-11）：尸体必须永远画在**所有活体单位之下**。
## 做法 = reparent 到 GroundLayer：树序上它在 DecorLayer 之前，而玩家与敌人全部挂在
## DecorLayer(y_sort) 里，于是尸体自然落在「地面图块之上、所有单位之下」。
## ⚠ 不能用负 z_index 实现 —— 那会让尸体沉到地面图块下面被直接盖住。
## 走 deferred 是因为死亡常发生在物理回调里；重复调用是安全的（内部已判重）。
func _lay_corpse_on_ground() -> void:
	if is_inside_tree():
		call_deferred("_reparent_to_ground_layer")


# ═══════════════════════════════════════
# 属性状态（炎/雷/氷）
# ═══════════════════════════════════════

## 灼烧 tick 的伤害数字/受击闪光颜色（与玩家侧燃烧数字一致：橙红）。
## 元素染色是覆层 modulate，数字颜色必须走这里的字面色，否则会被染色带偏。
const BURN_HIT_FLASH_COLOR: Color = Color(1.0, 0.55, 0.2)


## 每帧更新：燃烧 DoT（燃烧中仍会攻击，非即效性）+ 状态计时与褪色。
func _update_element_status(delta: float) -> void:
	if _is_dead:
		return
	if _burning_time > 0.0:
		_burning_time -= delta
		_burn_tick -= delta
		if _burn_tick <= 0.0:
			_burn_tick = BURN_STATUS.TICK_INTERVAL
			## ⚠ HP 只在**权威侧**扣（2026-09-25）：客户端镜像的 HP 一律来自快照，
			## 此前镜像也在本地扣血，会先于 Host 自行死亡/露血条空，属越权预测。
			if not network_presentation_only:
				var tick_damage: float = BURN_STATUS.tick_damage()
				current_hp = maxf(0.0, current_hp - tick_damage)
				## 表现与普通受击一致（2026-09-25 用户实测：敌人被灼烧扣血时
				## 「主机端没有伤害数字与受击闪烁、客户端反而有、单机也显示不出来」）。
				## 成因：客户端镜像在 apply_network_presentation 里按"快照 HP 下降"自己弹
				## 数字+闪红，而权威侧（单机/Host）这里是直接改 current_hp —— 什么都不播。
				## 因此权威侧必须自己播；镜像侧**不播**（否则它会同时收到快照差与本次表现 → 弹两个）。
				_play_hit_feedback(BURN_HIT_FLASH_COLOR, 0.12)
				var burn_tree := get_tree()
				if burn_tree and MAP_SCENE_QUERY.get_map_root(burn_tree):
					DamageNumber.spawn(global_position + hurt_effect_offset, tick_damage,
						MAP_SCENE_QUERY.get_map_root(burn_tree), 0, BURN_HIT_FLASH_COLOR)
				if current_hp <= 0.0:
					_die(false)
					return
	if _burning_time <= 0.0:
		BurnEffect.detach(self)
	if _frozen_time > 0.0:
		_frozen_time -= delta
	if _electro_time > 0.0:
		_electro_time -= delta
	if _burning_time <= 0.0 and _frozen_time <= 0.0 and _electro_time <= 0.0:
		_clear_element_tint()


## ── 元素状态染色（2026-11-01：要「看得见」的表现，不再是几乎察觉不到的一点点偏色）──
## 口径是**乘算 + alpha**：>1 的通道提亮，alpha < 1 让本体半透明（同玩家「覚醒」的整体染色手感）。
##   · 氷 = 半透明天蓝（冰块通透感，肉眼一眼能看出被冻住）
##   · 雷 = 半透明淡黄（感电呆滞）
##   · 炎 = 橙红（保持不透明，燃烧时本体仍然清晰）
## 单机（`_apply_element_tint`）与联机 Client（`apply_network_element_tint`）**必须共用这组常量**，
## 否则两端颜色会漂移。
const ELEMENT_TINT_NONE := Color(1.0, 1.0, 1.0, 1.0)
const ELEMENT_TINT_ICE := Color(0.86, 1.14, 1.60, 0.66)
const ELEMENT_TINT_ELECTRO := Color(1.48, 1.36, 0.60, 0.84)
const ELEMENT_TINT_BURN := Color(1.80, 0.90, 0.55, 1.0)


## 当前元素状态对应的染色（优先级 氷 > 雷 > 炎；无状态 = 白且不透明）。
## 受击闪白结束时也回到这里 —— 否则闪一下白就把染色洗掉了（旧实现的观感问题根源）。
func element_tint_color() -> Color:
	if _frozen_time > 0.0:
		return ELEMENT_TINT_ICE
	if _electro_time > 0.0:
		return ELEMENT_TINT_ELECTRO
	if _burning_time > 0.0:
		return ELEMENT_TINT_BURN
	return ELEMENT_TINT_NONE


## 按当前状态染色（覆层 modulate；状态结束由 _clear_element_tint 还原）。
func _apply_element_tint() -> void:
	if not sprite:
		return
	sprite.modulate = element_tint_color()

func _clear_element_tint() -> void:
	if sprite:
		sprite.modulate = ELEMENT_TINT_NONE


## 尸体 reparent 到 GroundLayer（物理回调里不能直接改树，走 deferred）。
func _reparent_to_ground_layer() -> void:
	var tree := get_tree()
	if not tree or not MAP_SCENE_QUERY.get_map_root(tree) or not is_inside_tree():
		return
	var ground: Node = MAP_SCENE_QUERY.get_map_root(tree).find_child("GroundLayer", true, false)
	if not ground or get_parent() == ground:
		return
	var gp := global_position
	get_parent().remove_child(self)
	ground.add_child(self)
	global_position = gp
	# z=1（2026-09-17 用户反馈：尸体被上层图块 z=0 图块盖住）：
	# 与玩家/单位同为 z=1 → 压过上层图块里 z=0 的图块；GroundLayer 树序在 DecorLayer
	# 之前 → 同 z 下仍画在所有活体单位之下；z≥2 的上层图块（树冠类）照常遮尸体。
	z_index = 1


# ═══════════════════════════════════════
# 玩家查找
# ═══════════════════════════════════════

## 判断目标是否为玩家（仅玩家拥有 get_weapon_data 方法）
##
## 【HP 归零豁免】current_hp <= 0 的玩家（联机倒地/真死亡、单机死亡瞬间）
## 不再算有效目标 —— 他们已经躺地免伤，继续索敌只会让感染者围尸、
## 压住前来救援的队友。倒地玩家的碰撞体虽然被 NetworkWorld 重新打开
## （为了允许爬行），这里仍会按 HP 把他们从视野/近身目标中剔除。
func _is_player_body(body: Node) -> bool:
	if not body is CharacterBody2D:
		return false
	if not body.has_method("get_weapon_data") or body == self:
		return false
	var hp: Variant = body.get("current_hp")
	if hp != null and float(hp) <= 0.0:
		return false
	return true


func _try_find_player() -> void:
	if vision_area:
		var bodies: Array[Node2D] = vision_area.get_overlapping_bodies()
		for body: Node2D in bodies:
			if _is_player_body(body):
				_player_ref = body
				_player_in_sight = true
				print("[敵人] 从 VisionArea 找到玩家: %s" % body.name)
				return

	# 场景树兜底同样只认存活玩家：最近的实体若是倒地/死亡玩家则放弃，
	# 交给 Idle 状态继续轮询，绝不锁定尸体。
	var nearest := _find_player_in_scene()
	if is_instance_valid(nearest) and _is_player_body(nearest):
		_player_ref = nearest
		_player_in_sight = true
		print("[敵人] 从场景树找到玩家: %s" % _player_ref.name)


func _find_player_in_scene() -> CharacterBody2D:
	return Players.nearest_entity_to(global_position) as CharacterBody2D


# ═══════════════════════════════════════
# 防守战目标锁定
# ═══════════════════════════════════════

## 锁定一名玩家为固定追击目标（防守战期间由 EventManager 调用）。
## 与普通发现流程的区别：无视视野扇形/朝向/距离，且不会因为丢失视野而放弃目标。
## 传入 null 或已倒下的目标时，自动在存活玩家中随机挑一个（单人模式下即唯一玩家）。
func lock_forced_target(target: Node2D = null) -> void:
	if network_presentation_only or _is_dead:
		return
	if not _is_player_body(target):
		target = _pick_random_living_player()
	if target == null:
		return
	_forced_target = target as CharacterBody2D
	_forced_target_locked = true
	_apply_forced_target()


## 解除锁定 → 恢复普通 AI。保留当前目标，后续按视野规则正常追击/放弃。
func release_forced_target() -> void:
	if network_presentation_only:
		return
	_forced_target_locked = false
	_forced_target = null


func has_forced_target() -> bool:
	return _forced_target_locked


func get_forced_target() -> CharacterBody2D:
	return _forced_target if is_instance_valid(_forced_target) else null


## 把锁定目标写入 _player_ref，并在 Idle 时踢进 Discover（→ Chase）。
func _apply_forced_target() -> void:
	if not is_instance_valid(_forced_target):
		return
	_player_ref = _forced_target
	_player_in_sight = true
	var sm: Node = get_node_or_null("StateMachine")
	if not sm or not sm.current_state:
		return
	if sm.current_state.name == "Idle" and sm.get_node_or_null("Discover"):
		sm._on_transition_requested("Discover")


## 每帧维持锁定：
## 1) 目标倒下/失效 → 随机改锁另一名存活玩家（全员倒下则暂时空转，等复活）
## 2) 目标被其他逻辑（Idle 视野轮询、枪声惊动）改掉 → 重新夺回
func _maintain_forced_target() -> void:
	if not _forced_target_locked or _is_dead or network_presentation_only:
		return
	if not is_instance_valid(_forced_target) or not _is_player_body(_forced_target):
		var replacement: CharacterBody2D = _pick_random_living_player()
		if replacement == null:
			_forced_target = null
			return
		_forced_target = replacement
	if _player_ref != _forced_target:
		_apply_forced_target()


## 在所有存活玩家中随机挑一个。单人模式下只有一个候选 → 必然锁定唯一玩家。
func _pick_random_living_player() -> CharacterBody2D:
	var candidates: Array[CharacterBody2D] = []
	for entity: Node2D in Players.all_entities(true):
		if _is_player_body(entity):
			candidates.append(entity as CharacterBody2D)
	if candidates.is_empty():
		return null
	return candidates[randi() % candidates.size()]


## 固定声源只吸引尚未发现玩家的普通丧尸，不建立玩家目标或切换发现状态。
func investigate_sound(position: Vector2, memory_seconds: float = 3.0) -> bool:
	if not position.is_finite() or not is_finite(memory_seconds) or memory_seconds <= 0.0:
		return false
	if not can_investigate_sound():
		return false
	var idle: Node = get_node_or_null("StateMachine/Idle")
	if idle == null or not idle.has_method("remember_sound"):
		return false
	idle.remember_sound(position, memory_seconds)
	return true


func can_investigate_sound() -> bool:
	if not is_inside_tree() or network_presentation_only or _is_dead or current_hp <= 0.0 or _exhausted:
		return false
	if is_special_enemy() or is_in_group("tank_enemies") or starts_in_chase or witch_enabled:
		return false
	if _forced_target_locked or is_instance_valid(_forced_target) or _player_in_sight:
		return false
	if is_instance_valid(_player_ref) and _is_player_body(_player_ref):
		return false
	var sm: Node = get_node_or_null("StateMachine")
	return sm != null and sm.can_process() and sm.current_state != null \
		and sm.current_state.name == "Idle"


## 被枪声惊动（由玩家开火时调用）。
## 仅影响尚未发现玩家的敌人（Idle 状态）。
func alert_by_gunshot(shooter: Node2D) -> void:
	if _is_dead:
		return
	if _player_ref != null:
		return  # 已经发现玩家，不需要重复惊动
	_player_ref = shooter as CharacterBody2D
	var sm := get_node_or_null("StateMachine") as StateMachine
	if sm and sm.current_state and sm.current_state.name == "Idle":
		print("[敌人] %s 被枪声惊动！" % name)
		sm._on_transition_requested("Discover")

# ═══════════════════════════════════════
# 视野检测
# ═══════════════════════════════════════

func _on_vision_area_body_entered(body: Node2D) -> void:
	if _is_dead:
		return
	if _is_player_body(body):
		if _is_in_vision_cone(body):
			_player_in_sight = true
			_player_ref = body


func _on_vision_area_body_exited(body: Node2D) -> void:
	if body == _player_ref:
		_player_in_sight = false


func _is_in_vision_cone(target: Node2D) -> bool:
	var dir_to: Vector2 = target.global_position - global_position
	var dist: float = dir_to.length()
	if dist > vision_range:
		return false
	var forward: Vector2 = get_facing_vector()
	var angle: float = rad_to_deg(dir_to.normalized().angle_to(forward))
	if abs(angle) >= vision_angle / 2.0:
		return false
	# ── LOS 视线遮挡（2026-09-13 用户回归：敌人透过墙壁看到玩家）──
	# 朝目标打一条墙层射线（图块墙物理层 bit1），被挡 = 看不见。
	# 排除自己与目标本体；目标必须同时过扇形+距离+LOS 三关。
	var space := get_world_2d().direct_space_state
	if space:
		var q := PhysicsRayQueryParameters2D.create(global_position, target.global_position, 1)
		q.exclude = [get_rid(), target.get_rid()]
		q.hit_from_inside = false
		if not space.intersect_ray(q).is_empty():
			return false
	return true


# ═══════════════════════════════════════
# 精灵渲染
# ═══════════════════════════════════════

## ── 精灵渲染（2026-10-08 拆分）──
## 实现已抽到 `script/enemy_sprite_renderer.gd`（SpriteRenderer 服务）；本节只保留
## **同名转发门面** → 外部（状态机 / NetworkWorld / debug_capture）调用点零改动。
## 状态变量（_action_texture_stack / _frame_size_by_texture / _frame_*_prev / _current_char_index
## / _death_appearance_applied）**仍留在本文件**，服务经 `_e.<字段>` 读写。

func set_attack_char_index(char_idx: int) -> void:
	_sprite_renderer.set_attack_char_index(char_idx)


## ── 附加动作表切换（特感：攻击/死亡使用独立贴图）──
## 详见 enemy_sprite_renderer.gd 的 push_action_texture 注释。
func push_action_texture(tex: Texture2D, char_idx: int = 0) -> void:
	_sprite_renderer.push_action_texture(tex, char_idx)


## 恢复到行走图（并恢复切换前的角色索引与帧尺寸）。
func restore_walk_texture() -> void:
	_sprite_renderer.restore_walk_texture()


## 当前是否处于附加动作表（供状态机判断是否需要恢复）。
func has_action_texture() -> bool:
	return _sprite_renderer.has_action_texture()


## ── 死亡表现统一入口（death_texture 接入，2026-09-13）──
## 详见 enemy_sprite_renderer.gd 的 apply_death_appearance 注释。
func apply_death_appearance(is_headshot: bool) -> void:
	_sprite_renderer.apply_death_appearance(is_headshot)


func _refresh_sprite() -> void:
	_sprite_renderer.refresh_sprite()


func _refresh_sprite_with_index(char_idx: int) -> void:
	_sprite_renderer.refresh_sprite_with_index(char_idx)



# ── 步行/跑步双移动模式（暴君・猎杀者）──
var _run_mode: bool = false            ## 当前是否处于跑步形态
var _walk_char_index_base: int = -1    ## 注入时的步行角色索引（切回步行用）
var _walk_speed_base: float = 0.0      ## 注入时的步行移速（切回步行用）
var _run_bases_cached: bool = false

## 按与最近存活玩家的距离切步行/跑步（2026-09-13 用户定稿规则）：
##   - 步行态：距离 > trigger → 切跑步；
##   - 跑步态：**保持跑步，直到命中玩家**（notify_run_mode_hit）才切回步行——
##     不做「离得近就自动降速」（用户：暴君贴脸变散步很怪），切回后恢复距离判定；
##   - 无目标（玩家全灭/死亡/切人）→ 步行（玩家死亡后 T-002 徘徊必须显示走路图，索引1）。
## 距离规则在 Host/Client 两侧确定性一致 → Client 本地推导即可，零网络改动。
## 只动 walk_char_index 与 move_speed 两个变量：攻击/突进状态推自己的动作表与帧，
## 不受影响；切表时（has_action_texture）不立即刷新，等回到行走表自然生效。
func _update_run_mode() -> void:
	if run_char_index < 0 or run_speed <= 0.0 or _is_dead:
		return
	if not _run_bases_cached:
		_walk_char_index_base = walk_char_index
		_walk_speed_base = move_speed
		_run_bases_cached = true
	var target: Node2D = _player_ref
	if not is_instance_valid(target) or target.get("_is_dying") == true:
		var players_node: Node = get_node_or_null("/root/Players")
		if players_node and players_node.has_method("nearest_entity_to"):
			target = players_node.nearest_entity_to(global_position)
	var dist: float = INF
	var has_target: bool = false
	if is_instance_valid(target) and target.get("_is_dying") != true:
		dist = global_position.distance_to(target.global_position)
		has_target = true
	var trigger: float = run_trigger_distance if run_trigger_distance > 0.0 else 320.0
	var want_run: bool = _run_mode if _run_mode else (has_target and dist > trigger)
	if want_run == _run_mode:
		return
	_apply_run_mode(want_run)


## 实际切跑步/步行形态（行走图行 + 移速 + 立即刷新行走帧）。
func _apply_run_mode(run: bool) -> void:
	_run_mode = run
	if not _run_bases_cached:
		_walk_char_index_base = walk_char_index
		_walk_speed_base = move_speed
		_run_bases_cached = true
	if _run_mode:
		walk_char_index = run_char_index
		move_speed = run_speed
	else:
		walk_char_index = _walk_char_index_base
		move_speed = _walk_speed_base
	# 行走图行切换立即生效（动作表激活期不动——帧归状态机管）
	if not has_action_texture():
		_refresh_sprite()


## 命中玩家 → 跑步切回步行（用户定稿：跑步只在打到玩家后结束）。
## 由 EnemyAttackState._do_attack_hit / EnemyPounceState._do_pounce_hit 调用。
func notify_run_mode_hit() -> void:
	if not _run_mode:
		return
	_apply_run_mode(false)


func _draw_sprite_rect(char_idx: int, frame: int) -> void:
	_sprite_renderer.draw_sprite_rect(char_idx, frame)


## 按贴图实际尺寸自动推断帧宽高（详见 enemy_sprite_renderer.gd）。
func _sync_frame_size_to_texture() -> void:
	_sprite_renderer.sync_frame_size_to_texture()


## 推断一维帧尺寸（详见 enemy_sprite_renderer.gd）。
func _guess_frame_dim(total: int, horizontal: bool) -> int:
	return _sprite_renderer.guess_frame_dim(total, horizontal)


## 按当前帧高把精灵"脚底"对齐到节点原点上方 16px（详见 enemy_sprite_renderer.gd）。
func _apply_sprite_anchor() -> void:
	_sprite_renderer.apply_sprite_anchor()


# ═══════════════════════════════════════
# 音效工具
# ═══════════════════════════════════════

## 行走动画帧时长（秒）：walk_frame_duration >0 = 手动固定；0 = 按全局基准
## （玩家默认步行 150px/s↔0.18s）与当前移动速度自动换算（2026-09-15）。
## move_speed 已被跑步/狂暴换速逻辑维护为「当前实际速度」，直接取值即可。
func _current_anim_frame_duration() -> float:
	if walk_frame_duration > 0.0:
		return walk_frame_duration
	var d: float = Global.ANIM_BASE_FRAME_DURATION * Global.ANIM_BASE_SPEED / maxf(move_speed, 1.0)
	return clampf(d, 0.05, 0.5)


## 从随机池等概率抽一条；空池返回 null。
func _pick_pool_stream(pool: Array[AudioStream]) -> AudioStream:
	if pool.is_empty():
		return null
	return pool[randi() % pool.size()]


## 播放「随机池优先」音效：池非空等概率抽一条，否则用单条 fallback。
func _play_pool(pool: Array[AudioStream], fallback: AudioStream, pitch: float = 1.0) -> void:
	var stream: AudioStream = _pick_pool_stream(pool)
	_play_sound(stream if stream != null else fallback, pitch)


func _play_sound(stream: AudioStream, pitch: float = 1.0, volume_db: float = 0.0) -> void:
	if not stream:
		return
	# 敌人是世界内声源：走 2D 定位（随距离衰减+声像）。旧的非定位播放让屏外
	# 丧尸叫和贴脸一样响，叠加并发上限内多实例 → 用户反馈「叫声音量大得离谱」。
	# pitch：每音效独立音调（2026-09-15）。
	Global.play_sfx_managed(stream, self, true, pitch, Vector2.INF, volume_db)
	_announce_network_sfx(stream, pitch)


## ── A3 联机音效事件化 ──
## Client 敌人不跑状态机 → 攻击/发现/女巫尖叫/β 格挡音 Host 才有。反查表：
## Host _play_sound 播到下列字段的音时按 key 转发，Client 从本地节点同名字段
## 解析 AudioStream（资源不过网络，与武器/特感/变体白名单同铁律）。
## 不进表的音效已有专门通道：hurt（受击表现 RPC）、headshot/death/headshot_fall
## （死亡表现 RPC）、spit（A2 酸弹镜像）——进表反而双播。
const NETWORK_SFX_FIELDS: Dictionary = {
	"attack": "attack_sound",
	"discover": "discover_sound",
	"rage_discover": "variant_rage_discover_sound",
	"witch_scream": "witch_scream_sound",
	"frontal_block": "frontal_block_sound",
}

## 随机池字段（2026-10-29）：与 NETWORK_SFX_FIELDS 同 key。
## Host 从池里抽中第 N 条时，把 N 一并转发，Client 播同一条（资源仍不经网络）。
const SOUND_POOL_FIELDS: Dictionary = {
	"attack": "attack_sound_pool",
	"discover": "discover_sound_pool",
	"rage_discover": "variant_rage_discover_sound_pool",
	"witch_scream": "witch_scream_sound_pool",
	"frontal_block": "frontal_block_sound_pool",
}


## 反查 stream 对应的转发 key（表外音效返回 ""，不转发）。
## 发现音的动态回退天然兼容：rage 时播 variant_rage_discover_sound 命中
## rage_discover；rage 音为空回退 discover_sound 命中 discover——两端同字段取值。
## ★2026-10-29：随机池成员也能反查 —— 先查单条字段（index=-1），再查各池（index>=0）。
func _sfx_ref_for(stream: AudioStream) -> Dictionary:
	for sfx_key: String in NETWORK_SFX_FIELDS:
		if get(NETWORK_SFX_FIELDS[sfx_key]) == stream:
			return {"key": sfx_key, "index": -1}
	for sfx_key: String in SOUND_POOL_FIELDS:
		var pool: Variant = get(SOUND_POOL_FIELDS[sfx_key])
		if pool is Array:
			var idx: int = (pool as Array).find(stream)
			if idx >= 0:
				return {"key": sfx_key, "index": idx}
	return {}


## ── A4 动作表事件化（视觉预警：攻击/突进/丸呑み张嘴的独立动作表不跨端，Client
##    快照帧号会落在行走表上显示错图）──
## 反查转发表（同 NETWORK_SFX_FIELDS 定式）：key→enemy 字段名。只收 Client 侧
## 需要 push_action_texture 的动作表；death_texture 走死亡表现通道（A1）、
## 狂暴换皮走 element_state bit3（A5），均不进表避免双播。
const NETWORK_TEXTURE_FIELDS: Dictionary = {
	"attack": "attack_texture",
	"swallow": "swallow_texture",
}


## 反查动作表对应的转发 key（表外贴图返回 ""，不转发）。
func _texture_key_for(tex: Texture2D) -> String:
	for tex_key: String in NETWORK_TEXTURE_FIELDS:
		if get(NETWORK_TEXTURE_FIELDS[tex_key]) == tex:
			return tex_key
	return ""


## Host：联机会话下把动作表切换转发 Client（单机 is_host=false / 未收编 id=0
## 直接跳过）。⚠ 引用 autoload `Net`（大写），同 _announce_network_sfx。
func _announce_network_action(tex_key: String, char_idx: int, active: bool) -> void:
	if not Net.is_host or network_entity_id <= 0:
		return
	var tree := get_tree()
	var world: Node = MAP_SCENE_QUERY.get_map_root(tree).get_node_or_null("NetworkWorld") \
			if tree != null and MAP_SCENE_QUERY.get_map_root(tree) != null else null
	if world != null and world.has_method("announce_enemy_action"):
		world.call("announce_enemy_action", self, tex_key, char_idx, active)


## Client 表现接口（NetworkWorld.enemy_action_presentation 调用）：
## active=true 按本地节点字段解析动作表并 push（后续帧号由快照 visual_char_index
## 继续驱动，落在动作表上）；active=false 恢复行走表（幂等：栈空时内部早退）。
func apply_network_action_texture(tex_key: String, char_idx: int, active: bool) -> void:
	if active:
		var field: String = NETWORK_TEXTURE_FIELDS.get(tex_key, "")
		if field == "":
			return
		var tex: Texture2D = get(field)
		if tex == null:
			return
		push_action_texture(tex, char_idx)
	else:
		restore_walk_texture()


## Host：联机会话下把缺口音效转发 Client（单机 is_host=false / 未收编 id=0 直接跳过）。
## ⚠ 此处引用的是 autoload `Net`（大写）——network_world.gd 的小写 net 是它自己的成员。
func _announce_network_sfx(stream: AudioStream, pitch: float) -> void:
	if not Net.is_host or network_entity_id <= 0:
		return
	var ref: Dictionary = _sfx_ref_for(stream)
	if ref.is_empty():
		return
	var sfx_key: String = str(ref.get("key", ""))
	if sfx_key == "":
		return
	var tree := get_tree()
	var world: Node = MAP_SCENE_QUERY.get_map_root(tree).get_node_or_null("NetworkWorld") \
			if tree != null and MAP_SCENE_QUERY.get_map_root(tree) != null else null
	if world != null and world.has_method("announce_enemy_sfx"):
		world.call("announce_enemy_sfx", self, sfx_key, pitch, int(ref.get("index", -1)))


## Client 表现接口（NetworkWorld.enemy_sfx_presentation 调用）：
## 按 key 从本地节点字段取 stream 播放。直接走 play_sfx_managed，
## 不经 _play_sound（避免再进转发判定）。
## `pool_index >= 0` = Host 抽中的池下标，Client 播同一条（保证两端同声）。
func play_network_sfx(sfx_key: String, pitch: float, pool_index: int = -1) -> void:
	var stream: AudioStream = null
	if pool_index >= 0:
		var pool_field: String = SOUND_POOL_FIELDS.get(sfx_key, "")
		if pool_field != "":
			var pool: Variant = get(pool_field)
			if pool is Array and pool_index < (pool as Array).size():
				stream = (pool as Array)[pool_index]
	if stream == null:
		var field: String = NETWORK_SFX_FIELDS.get(sfx_key, "")
		if field == "":
			return
		stream = get(field)
	if stream == null:
		return
	Global.play_sfx_managed(stream, self, true, pitch)


# ═══════════════════════════════════════
# Debug 可视化
# ═══════════════════════════════════════

## 调试可视化（2026-10-08 拆分）：实现已抽到 script/enemy_debug_drawer.gd。
## ⚠ `_draw()` 是 CanvasItem 回调、必须留在节点上；它同步调用服务的 draw()，
##   服务内 `_e.draw_*` 因此落在同一次绘制通道内（行为等价）。
func _draw() -> void:
	_debug_drawer.draw()


# ═══════════════════════════════════════
# 僵尸变体：狂暴（クリムゾンヘッド）形态
# ═══════════════════════════════════════

func set_rage(on: bool) -> void:
	## 狂暴形态切换：尸潮（peak 阶段）触发时行走图切为对应的クリムゾンヘッド并加速加攻，
	## 尸潮结束恢复普通形态。该外观没有狂暴图（variant_rage_texture == null）时是 no-op。
	##
	## ⚠ 只换行走图、不改角色帧索引 —— 本项目所有角色图都是同一转换器产出的同布局图
	## （576×512，走/攻/死/爆头帧索引一致），索引直接复用。
	if _rage == on:
		return
	if on and variant_rage_texture == null:
		return  ## 无狂暴形态的外观（如中年ゾンビ）保持普通
	_rage = on
	if network_presentation_only:
		# 镜像只切外观；不改权威速度/攻击、不抽力竭随机数，也不启动本地状态机。
		walk_texture = NormalMaps.canvas(variant_rage_texture) if on else _base_walk_texture
		_anim_step = 0
		_refresh_sprite()
		return
	if on:
		walk_texture = NormalMaps.canvas(variant_rage_texture)
		if variant_rage_move_speed > 0.0:
			move_speed = variant_rage_move_speed
		if variant_rage_attack_damage > 0.0:
			attack_damage = _base_attack_damage * (1.0 + variant_rage_attack_damage)
		if variant_rage_discover_sound != null or not variant_rage_discover_sound_pool.is_empty():
			_play_pool(variant_rage_discover_sound_pool, variant_rage_discover_sound,
				variant_rage_discover_pitch if variant_rage_discover_pitch > 0.0 else 1.0)  ## 狂暴化瞬间的吼叫
		# 力竭阈值重置并加 ±20% 抖动：同批狂暴的丧尸不会整整齐齐一起倒
		_rage_elapsed = 0.0
		_rage_exhaust_target = (
			variant_rage_exhaust_seconds * randf_range(0.85, 1.2)
			if variant_rage_exhaust_seconds > 0.0 else 0.0
		)
	else:
		walk_texture = _base_walk_texture
		if variant_rage_move_speed > 0.0:
			move_speed = _base_move_speed
		if variant_rage_attack_damage > 0.0:
			attack_damage = _base_attack_damage
		_rage_elapsed = 0.0
		_rage_exhaust_target = 0.0
	## 换形态 = 整张贴图替换：踏步相位归零，立刻按新图重画一帧。
	## 不归零的话会沿用上一形态停在的那个 `_anim_step`，换图后第一帧看起来像"卡住"。
	_anim_step = 0
	_refresh_sprite()


func _enter_exhausted() -> void:
	## 狂暴力竭 → 切 Exhausted 状态（倒地）。已在力竭/死亡/无状态机时忽略。
	if _exhausted or _is_dead:
		return
	var sm: Node = get_node_or_null("StateMachine")
	if sm and sm.get_node_or_null("Exhausted"):
		_exhausted = true
		sm._on_transition_requested("Exhausted")


func is_exhausted() -> bool:
	return _exhausted


func is_rage() -> bool:
	return _rage


func get_discover_sound() -> AudioStream:
	## 发现玩家的音效：狂暴状态下用狂暴叫声（クリム_叫び），否则普通ゾンビ声。
	## 2026-10-29：每个槽优先从随机池等概率抽一条。
	if _rage:
		var rs: AudioStream = _pick_pool_stream(variant_rage_discover_sound_pool)
		if rs != null:
			return rs
		if variant_rage_discover_sound != null:
			return variant_rage_discover_sound
	var ds: AudioStream = _pick_pool_stream(discover_sound_pool)
	if ds != null:
		return ds
	return discover_sound


func get_discover_pitch() -> float:
	## 与 get_discover_sound 配套：狂暴叫声用狂暴音调，否则普通发现音调。
	if _rage and (variant_rage_discover_sound != null or not variant_rage_discover_sound_pool.is_empty()):
		return variant_rage_discover_pitch if variant_rage_discover_pitch > 0.0 else 1.0
	return discover_sound_pitch


## 卡墙自救：同伴推挤 / 出生点重叠会把敌人挤进墙格或屋顶，进去就再也出不来。
## 流程与玩家版一致：每 0.5s 查一次、连续 2 次才动手（滤掉推挤过程中的瞬时重叠），
## 落点用 `find_near(require_tile=true)` —— 既不落墙里、也不落地图外的虚空。
## ⚠ 只有单机与联机 **Host** 侧的权威实体执行；Client 镜像由快照定位，等 Host 修正。
func _rescue_if_stuck(delta: float) -> void:
	_stuck_timer += delta
	if _stuck_timer < STUCK_CHECK_INTERVAL:
		return
	_stuck_timer = 0.0
	if _is_dead:
		_stuck_hits = 0                ## 尸体不阻挡，位置无意义
		return
	if network_presentation_only:
		return
	var net: Node = get_node_or_null("/root/Net")
	if net != null and bool(net.get("handshake_ok")) and not bool(net.get("is_host")):
		_stuck_hits = 0                ## 联机 Client：等 Host 权威修正
		return
	if not is_inside_tree():
		return
	var here: Vector2 = global_position
	## 与玩家同口径（2026-10-19）：薄碰撞（围栏等，宽或高 < 32px）不算卡墙，
	## 否则敌人贴着围栏站一会也会被整只瞬移走。
	var in_wall: bool = SPOT_RESOLVER.is_tile_blocked(self, here, true)
	var off_map: bool = not SPOT_RESOLVER.has_tile(self, here)
	if not (in_wall or off_map):
		_stuck_hits = 0
		return
	_stuck_hits += 1
	if _stuck_hits < STUCK_CONFIRM_HITS:
		return
	var fixed: Variant = SPOT_RESOLVER.find_near(self, here, STUCK_PROBE_RADIUS, Callable(), true, true)
	if fixed is Vector2:
		var target: Vector2 = fixed
		## 敌人被纠正时要停掉速度，否则下一帧的残余速度又会把它推回墙里。
		velocity = Vector2.ZERO
		global_position = target
		_stuck_hits = 0
		if Global.debug_visuals:
			print("[卡墙自救] 敌人 %s 卡在 %s（%s）→ 纠正到 %s" % [
				name, here.round(), "墙里" if in_wall else "地图外/虚空", target.round()])
	else:
		if Global.debug_visuals:
			print("[卡墙自救] 敌人 %s 在 %s 四周找不到可站点（下次继续尝试）" % [name, here.round()])

## 卡墙自救用的可通行判定（与玩家同一入口；preload 常量而非 class_name，见 MEMORY）。
const SPOT_RESOLVER := preload("res://script/director/spawn_spot_resolver.gd")


# ═══════════════════════════════════════
# 気まぐれ撤离（ティンダロス，2026-10-19）
# ═══════════════════════════════════════
## 原作 enemy.html：「やや気まぐれなところもあり、何をしに来たのかを忘れて
## 勝手に帰ってしまうこともある」。实现分两段：
##   ① 本文件的 `_update_disengage` 只做**判定**（存活够久 + 到点掷骰）；
##   ② 命中后置 `_flee_left` 与远离玩家的方向，由 `EnemyChaseState.physics_update`
##      调 `tick_flee` 执行位移 —— 追击状态本来就在跑移动，不另建状态可避免与
##      攻击/受击/突进的状态互斥表打架。
## ⚠ 只有权威侧（单机 / Host）执行：Client 镜像走快照，实体消失会由快照收敛移除。

## 是否处于撤离移动中（追击状态据此改走"远离玩家"）。
func is_fleeing() -> bool:
	return _flee_left > 0.0


## 撤离判定（每帧由 `_process` 调用）。只在权威侧生效。
func _update_disengage(delta: float) -> void:
	if not disengage_enabled or _is_dead or network_presentation_only:
		return
	if _flee_left > 0.0:
		return                      ## 撤离移动中：计时与位移由 tick_flee 负责
	if _disengage_age_limit < 0.0:
		## 每只个体随机化离场门槛，避免同批特感在同一秒集体走人。
		var lo: float = maxf(disengage_min_seconds, 1.0)
		var hi: float = maxf(disengage_max_seconds, lo)
		_disengage_age_limit = randf_range(lo, hi)
	_disengage_age += delta
	if _disengage_age < _disengage_age_limit:
		return
	_disengage_roll_left -= delta
	if _disengage_roll_left > 0.0:
		return
	_disengage_roll_left = maxf(disengage_check_interval, 0.5)
	if randf() > disengage_chance:
		return
	var target: Node2D = _player_ref if is_instance_valid(_player_ref) else null
	if not is_instance_valid(target):
		return
	var away: Vector2 = global_position - target.global_position
	if away.length() < 1.0:
		away = Vector2.DOWN
	_flee_dir = away.normalized()
	_flee_left = maxf(disengage_flee_seconds, 0.3)
	_disengage_roll_left = disengage_check_interval
	## 撤离期间不再被"发现/攻击"打断：清掉当前受击减速，速度由 tick_flee 直接驱动。
	velocity = Vector2.ZERO
	if Global.debug_visuals:
		print("[敌人] %s 気まぐれ撤离：远离玩家 %s，%.1fs 后离场"
			% [name, str(target.global_position.round()), _flee_left])


## 撤离移动（追击状态每物理帧调用）。返回 true = 本帧已被撤离逻辑接管。
func tick_flee(delta: float) -> bool:
	if _flee_left <= 0.0:
		return false
	_flee_left -= delta
	velocity = _flee_dir * maxf(move_speed, 1.0)
	move_with_corner_assist()
	if _flee_left <= 0.0:
		## 原作「勝手に帰ってしまう」：直接离场，不留尸体（不是死亡）。
		if Global.debug_visuals:
			print("[敌人] %s 撤离结束，离场" % name)
		queue_free()
	return true
