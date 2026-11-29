@tool
class_name HoldoutMachine extends Node2D

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：导演系统 ｜ 层：玩法（Node2D, @tool）
## 联机：仅单机/Host 启动，结果广播
## 职责：防守战机器：靠近按确定键开启限时防守，驱动 HUD 倒计时、专属 BGM、结束传送点与联机同步。
## 依赖：EventManager、CombatHud、HoldoutTeleportConfig、TeleportPoint

## 防守战机器 — 放在地图上，玩家靠近按「确定键」启动一场限时防守战。
##
## @tool：让行走图（Sprite2D）在编辑器里实时显示，方便摆位与配帧；
## 游戏逻辑（玩家检测 / 倒计时 / 联机广播）在编辑器里全部跳过，避免无 Players/Director 时报错。
##
## 与已有雏形的关系：
##   ScriptedEventTrigger（event_trigger.gd）是「玩家踩进 Area2D 自动触发」的防守事件雏形。
##   本节点是它的交互式改良版，复用同一套 Director → EventManager 剧本事件管线
##   （start_scripted_event / on_event_completed），并额外提供：
##     1) 行走图实体 + 靠近按键交互（沿用 TeleportPoint / SafeDoor 的交互范式）+ 32×32 碰撞体
##     2) 倒计时 UI 完全托管给地图内 CombatHUD（位置/样式在 combat_hud.tscn 里改，本节点无 UI 参数）
##     3) 刷怪节奏由本节点独立配置（「刷怪节奏（防守战专属）」参数组），与普通尸潮参数分离；
##        刷出的丧尸走普通 AI、不会直扑玩家
##     4) 倒计时结束触发可配置的完成事件（隐藏节点 / 显示节点 / 生成多个传送点 / 自定义回调）
##     5) 防守战期间播放专属 BGM，结束/中止时停止
##
## 联机说明：剧本事件与敌人生成是 Host 权威（Director 在 Client 上直接 return），
## 因此本机器只允许单机或 Host 启动；Client 靠近时提示需由主机操作。

# ═══════════════════════════════════════
# 常量
# ═══════════════════════════════════════
const FRAME_W: int = 48
const FRAME_H: int = 64
const CHARS_PER_ROW: int = 4
const DIRECTIONS: int = 4
## 行走图文件名特殊前缀（`$` = 单角色表）解析，见 script/vx_walk_sheet.gd
const WALK := preload("res://script/vx_walk_sheet.gd")
## 提示文字统一渲染层（不被角色/图块遮挡、不吃夜图暗度），见 script/ui/hint_text_layer.gd
const HINT_LAYER := preload("res://script/ui/hint_text_layer.gd")
## 撤离前的「存活玩家到齐」判定（与 FinaleTrigger 共用）
const EVAC_GATE := preload("res://script/director/evac_gate.gd")

## 机器碰撞体（32×32 正方形，居中于节点原点）
const COLLISION_NODE: String = "Collision"
const COLLISION_SHAPE_NODE: String = "Shape"
const COLLISION_SIZE: float = 32.0
## 固定刷怪点节点脚本（2026-09-26）。用 preload 常量做类型判定 ——
## 新建脚本的 class_name 要等编辑器重扫才进全局类缓存，headless 下按类名引用会 Parse Error。
const HOLDOUT_SPAWN_POINT := preload("res://script/director/holdout_spawn_point.gd")

# 显式 preload 保证类型在编辑器热重载期间也已注册
const TELEPORT_POINT_SCRIPT := preload("res://script/director/teleport_point.gd")
## 交互优先级仲裁（2026-11-02：拾取优先于防守战机器等其余交互）。
const INTERACT_PRIORITY := preload("res://script/interact_priority.gd")
## 击杀计数过滤用（enemy.gd 无 class_name，node_added 时机早于 add_to_group，
## 不能用 "enemy" 组过滤新刷的丧尸，按脚本比对）
const ENEMY_SCRIPT := preload("res://script/enemy.gd")

## 防守战阶段（与 CombatHud 的 countdown 区块一致，用 int 跨 RPC 传递）。
##   0=IDLE（隐藏） 1=PREPARE（准备） 2=ACTIVE（进行） 3=SETTLE（结算）
enum Phase { IDLE = 0, PREPARE = 1, ACTIVE = 2, SETTLE = 3 }

## 结束模式（对照《原作突袭战役防守战时间.md》的原作ラッシュ三分类，2026-09-15）。
##   0=TIMER 耐久型  1=KILL_COUNT 杀怪式  2=EXTERNAL 永续型（外部驱动）
enum EndMode { TIMER = 0, KILL_COUNT = 1, EXTERNAL = 2 }

# ═══════════════════════════════════════
# 信号
# ═══════════════════════════════════════
signal holdout_started(event_name: String)
signal holdout_finished(event_name: String)

# ═══════════════════════════════════════
# 配置 — 外观（VX Ace 行走图，与武器掉落物同一套渲染规则）
# ═══════════════════════════════════════
@export_group("外观（行走图）")
@export var walk_texture: Texture2D                       ## 精灵表，例如 art/misc/[2K-VX]-cps_obj01.png
@export_range(0, 7, 1) var walk_char_index: int = 0       ## 精灵表中的角色索引
@export_range(0, 3, 1) var walk_direction: int = 0        ## 朝向（0=下 1=左 2=右 3=上）
@export var sprite_offset: Vector2 = Vector2(0, -8)       ## 精灵相对节点原点的偏移
@export var step_frames: Array[int] = [1]                 ## 踏步帧序列（0~2）
@export_range(0.02, 5.0, 0.01) var step_duration: float = 0.25
@export var animated: bool = false                        ## 是否播放踏步动画

## ── 朝向动画（2026-10-27 用户需求）──
## 与踏步动画同款，只是循环的是**朝向**而不是踏步帧；两者**各自独立计时**，
## 同时开 = 一边踏步一边转朝向。默认关 → 固定用 `walk_direction`，老地图零变化。
@export_group("朝向动画")
## 朝向帧序列（0=下 1=左 2=右 3=上），按顺序循环。
@export var facing_frames: Array[int] = [0]
## 每档朝向持续秒数。
@export_range(0.02, 5.0, 0.01) var facing_duration: float = 0.25
## 是否播放朝向动画。关掉 = 固定用 `walk_direction`。
@export var facing_animated: bool = false

# ═══════════════════════════════════════
# 配置 — 交互
# ═══════════════════════════════════════
@export_group("交互")
@export var interact_label: String = "启动机器"            ## 待机时的提示文字
@export var interact_label_running: String = "防守中…"     ## 防守战进行中的提示文字
@export var interact_label_done: String = ""              ## 完成后的提示文字（留空=不显示）
@export_range(8.0, 512.0, 1.0) var interact_range: float = 56.0  ## 交互触发距离（像素）
@export var one_shot: bool = true                         ## 只能启动一次
@export var auto_start_on_approach: bool = false          ## true=玩家靠近即自动启动，无需按键

# ═══════════════════════════════════════
# 配置 — 防守战本体
# ═══════════════════════════════════════
@export_group("防守战")
@export var event_name: String = ""                       ## 事件标识（留空=用节点名），用于日志/信号

## 结束模式（原作ラッシュ三分类，数据来源《原作突袭战役防守战时间.md》）：
##   TIMER      耐久型 —— holdout_duration 倒计时归零结束，杀敌不影响开门
##               （原作全战役唯一计时型 = 第二关学校 120s；计时器归零开シャッター）
##   KILL_COUNT 杀怪式 —— 无时长限制，杀满 kill_target 只结束
##               （原作 147 终章：杀满 4 只组1丧尸 var1391≥4 → 暴君窗口关闭、开门）
##   EXTERNAL   永续型 —— 无自动结束，外部（到达点/剧情事件）调用 complete_external() 结束
##               （原作坑道：杀到楼梯 EV0059 为止，无计时器；跑得越快越短）
@export var end_mode: EndMode = EndMode.TIMER
@export_range(1, 500, 1) var kill_target: int = 4         ## KILL_COUNT：目标击杀数（原作 147 终章=4）
## KILL_COUNT 计数过滤（2026-09-15 用户需求「杀4只暴君」）：
##   ALL  = 所有敌人都算（原作 147 组1丧尸语义）
##   TANK = 只计 tank_enemies 组（坦克/暴君级；防守战 Tank 通道刷出，需地图 DirectorConfig
##          开 holdout_tank_enabled，否则永远凑不满会卡死——列车台已开）
enum KillFilter { ALL = 0, TANK = 1 }
@export var kill_count_filter: KillFilter = KillFilter.ALL
@export_range(1.0, 1800.0, 1.0) var holdout_duration: float = 120.0  ## TIMER：倒计时总时长（秒；原作学校防守=120）
@export_range(0.0, 30.0, 0.5) var prepare_duration: float = 3.0   ## 准备阶段时长（秒，0=直接进入进行）
@export_range(0.0, 30.0, 0.5) var settle_duration: float = 0.0    ## 结算阶段时长（秒；0=杀满/归零后立即开门。2026-09-15 用户要求去掉结束延迟）
##
## 【刷怪节奏】防守战的刷怪节奏由本节点独立配置（下方「刷怪节奏（防守战专属）」参数组），
## 与普通尸潮（SpawnManager 的 horde_* 参数）完全分离、互不影响：
##   每批数量 = spawn_per_wave、批次间隔 = spawn_interval、
##   存活上限 = max_active（0 = 沿用全局 SpawnManager.max_active_common）。
## 刷出的丧尸会被强制锁定「最近玩家」并直接追击（无视视野/距离，直到防守战结束统一解锁）：
##   单人 = 锁定唯一玩家；联机 = 每个丧尸锁定离自己最近的玩家。
## 开局时机器附近的已存在丧尸（enemy_lock_radius 半径内）也会一并被锁定，立刻投入防守战。
@export_range(64.0, 3000.0, 16.0) var enemy_lock_radius: float = 640.0  ## 开局时，此半径内已存在的丧尸也会被强制锁定追击

# ═══════════════════════════════════════
# 配置 — 刷怪节奏（防守战专属，与普通尸潮参数分离）
# ═══════════════════════════════════════
## 防守战期间 EventManager 按这组参数分批刷怪，不再读取 SpawnManager 的
## horde_batch_size / horde_batch_interval —— 调尸潮不会影响防守战，反之亦然。
## 每台机器可单独配置：想要"开门红大波"就把首批调大，想要"持续小股"就缩短间隔减小批次。
@export_range(1, 50, 1) var spawn_per_wave: int = 4            ## 每批同时刷出几个丧尸
@export_range(0.5, 30.0, 0.5) var spawn_interval: float = 3.0  ## 两批之间的间隔（秒）。设短=连续涌出，设长=一波一波有节奏
@export_range(0, 500, 1) var max_active: int = 0               ## 防守战期间场上最大存活敌人。0 = 沿用全局 max_active_common

# ═══════════════════════════════════════
# 配置 — 音乐
# ═══════════════════════════════════════
@export_group("音乐")
@export var holdout_music: AudioStream                    ## 防守战期间播放的专属 BGM（留空=不播放）
@export_range(-80.0, 12.0, 0.5) var holdout_music_volume_db: float = 0.0
@export var holdout_music_loop: bool = true               ## 播完自动重头播（防守战时长通常大于曲长）
@export var stop_music_on_finish: bool = true             ## 防守战结束 / 中止时停止该 BGM

# ═══════════════════════════════════════
# 配置 — 音效（2026-09-13 用户需求）
# ═══════════════════════════════════════
@export_group("音效")
@export var prepare_sound: AudioStream                    ## 预备音效：PREPARE 阶段开始时播放（留空=不播）
@export var alert_sound: AudioStream                      ## 特殊预警音效：ACTIVE 正式开始前播（留空=不播）
## ★预警提前量（秒，2026-10-28 用户需求）：alert_sound 不再等 ACTIVE 才响，
## 改为 PREPARE 倒计时剩余 <= 本值时播放（默认 2 秒 → 玩家提前两秒听到"要来了"）。
## 0 = 仍在 ACTIVE 开始时播；prepare_duration 比本值还短时，PREPARE 一开始就响。
@export_range(0.0, 10.0, 0.1) var alert_lead_time: float = 2.0
## ★防守战**正常打完**的结束音效（2026-09-30 用户需求）。默认 = `カギ開け`（开锁声），
## 对应原作「防守战结束 → 开门放行」的听感。
## ⚠ 与「终章 ED」的 `ending_sound` **不是同一个东西**：`ending_sound` 是防
##    守完成后再交互、进入黑屏结局演出时才响；本项在**防守战结束那一刻**就响。
## ⚠ 只在 `_finish_holdout()`（正常完成，含客户端收到完成广播）播；
##    `abort()`（全灭冻结 / 换图中止）不播 —— 那不是"打完"。
## ⚠ 留空 = 不播；一场防守战最多响一次（`_play_finish_sound_once` 幂等）。
@export var finish_sound: AudioStream = preload("res://sound/カギ開け.ogg")
## ★防守战结束时**播放场景里的音频节点**（2026-10-27 用户需求）。
## 填场景中已摆好的 `AudioStreamPlayer` / `AudioStreamPlayer2D` 的路径：
## 依次按 **相对本机器** → **相对场景根** → **末级节点名全场景搜** 解析（同完成事件的节点路径）。
## ⚠ 与上面的 `finish_sound` 是**两条独立通道**：这条用于需要独立音量 / 总线 / 循环设置的
##   现成音频节点；两者可以同时配。一场只播一次（与 `finish_sound` 同一个幂等闸）。
@export var finish_audio_node_path: NodePath

# ═══════════════════════════════════════
# 配置 — 终章 ED（战役最终防守战专用，2026-09-13）
# ═══════════════════════════════════════
@export_group("终章 ED")
## 开启后：防守完成 → 机器再次交互（文字=finished_interact_label）→ 功能键触发终章流程
## （播 ending_sound → 黑屏淡出 → 角色结局对话 → 战役总结 → 滚动名单 → 标题）。
@export var ending_enabled: bool = false
## 防守完成后的交互文字（如「进入列车」；留空 = 沿用 interact_label_done）
@export var finished_interact_label: String = ""
## 确认进入列车时播放的音效（与黑屏淡出同时；留空=不播）
@export var ending_sound: AudioStream
@export_range(0.5, 6.0, 0.1) var ending_fade_seconds: float = 1.5   ## 黑屏淡出时长（秒）
## 联机撤离条件（2026-11-21）：所有**存活**玩家都在 `ending_gather_radius` 内才允许起 ED。
## 单机不检查；FinaleTrigger 会把自己的触发点传进来，按触发点判定。
@export var require_all_alive_near_for_ending: bool = true
@export_range(8.0, 512.0, 1.0) var ending_gather_radius: float = 96.0
## 防守战**正常打完**后是否保持"导演挂起"，不再恢复常规编排（2026-09-28 用户需求）。
## 默认 false = 老行为（打完 → `set_director_suspended(false)`，节奏/常规刷怪从喘息重新开始）。
## 开启后：打完不再恢复 → PacingController / SpawnManager / FrontSpawner / AmbientZone 全部保持冻结，
## 不会出现"防守战都结束了还在往场上刷敌人"（最终章专用：这一段之后直接走终章演出，不需要再刷怪）。
## ⚠ 只作用于 `_finish_holdout()`（正常完成）；`abort()`（提前中止，如全灭冻结）照常恢复。
## ⚠ 挂起计数由 Director 在**换图**时自动复位（Director 是 autoload，见 `_check_scene_change`），
##    所以这里"保持挂起"不会污染下一张图 / 下一局。
@export var shutdown_director_on_finish: bool = false
@export_file("*.tscn") var credits_scene_path: String = "res://scene/ui/credits.tscn"  ## 名单场景（流程终点）

# ═══════════════════════════════════════
# 配置 — 倒计时 UI
# ═══════════════════════════════════════
##
## 本节点**不再持有任何 UI 参数**。倒计时的位置、字号、颜色、背板等一律
## 在 scene/ui/combat_hud.tscn 的 HoldoutCountdown 节点树里直接编辑（编辑器里所见即所得）。
## 机器只负责在正确时机调用 CombatHud.show_holdout() / update_holdout() / hide_holdout()。

# ═══════════════════════════════════════
# 配置 — 完成事件：隐藏 / 显示节点
# ═══════════════════════════════════════
@export_group("完成事件 · 节点显隐")
@export var hide_node_paths: Array[NodePath] = []         ## 倒计时结束后隐藏这些节点（如挡路的门/墙）
@export var show_node_paths: Array[NodePath] = []         ## 倒计时结束后显示这些节点
## 隐藏延迟（秒，2026-10-28 用户需求）：防守战结束 → 等这么久再隐藏。0 = 立即（旧行为）。
## 用子 Timer 计时：机器随场景释放时计时一并作废，不会回调到已释放的节点。
@export_range(0.0, 30.0, 0.1) var hide_delay_seconds: float = 0.0
## 显示延迟（秒）：防守战结束 → 等这么久再显示。0 = 立即。
@export_range(0.0, 30.0, 0.1) var show_delay_seconds: float = 0.0
@export var disable_collision_on_hidden: bool = true      ## 隐藏节点时同步禁用其碰撞体（否则看不见但还挡路）
@export var hide_self_on_complete: bool = false           ## 完成后隐藏机器自身

# ═══════════════════════════════════════
# 配置 — 完成事件：添加传送点
# ═══════════════════════════════════════
@export_group("完成事件 · 添加传送点")
## 防守战结束后动态生成的传送点，一个条目 = 一个传送点，可配置多个。
## 若只是「显示场景里已摆好但默认隐藏的传送点」，请用上面的 show_node_paths。
@export var teleport_points: Array[HoldoutTeleportConfig] = []

# ═══════════════════════════════════════
# 配置 — 完成事件：自定义回调
# ═══════════════════════════════════════
@export_group("完成事件 · 自定义回调")
@export var notify_node_paths: Array[NodePath] = []       ## 完成后对这些节点调用 notify_method
@export var notify_method: String = ""                    ## 无参方法名，例如 "open_gate"

# ═══════════════════════════════════════
# 运行时
# ═══════════════════════════════════════
var _started: bool = false          ## 是否已经启动过（配合 one_shot）
var _active: bool = false           ## 防守战是否进行中
var _completed: bool = false        ## 是否已完成
var _ending_started: bool = false   ## 终章 ED 流程是否已触发（终章配置时，完成后再交互 = 进 ED）
var _ending_local_started: bool = false   ## 本端是否已经真正起了 ED 演出（联机 Client 由广播触发）
var _can_interact: bool = false
## 提示 Label 的缓存（2026-10-28）：提示文字会被搬到 HintTextLayer，之后按名字查不到。
var _hint_label: Label = null
## 撤离到齐的临时提示（联机队友没到齐时显示 2 秒，之后恢复正常文案）
var _gate_hint_until_msec: int = 0
var _gate_hint_text: String = ""
var _step_index: int = 0
var _step_timer: float = 0.0
var _facing_index: int = 0
var _facing_timer: float = 0.0
## 阶段机运行时
var _phase: int = Phase.IDLE
var _phase_timer: float = 0.0
var _phase_total: float = 0.0
var _local_hud_shown: bool = false  ## 本机 CombatHUD 是否已 show_holdout（用于幂等，防止重复叠加）
var _net_token: int = 0             ## 联网权威令牌：标识一次防守战实例，用于丢弃旧场景残留包
## 被「结束哨兵」覆盖掉的那一场 token（2026-09-26）：Host 的完成广播必须能对上号，
## 否则节点显隐在客户端不执行。
var _last_net_token: int = 0
var _music_player: AudioStreamPlayer = null  ## 防守战专属 BGM（懒创建，挂在机器下）
## KILL_COUNT 杀怪式运行时
var _kills: int = 0                 ## ACTIVE 期间已击杀敌人数
var _tree_hooked: bool = false      ## 是否已挂 SceneTree.node_added（补连新刷丧尸的死亡信号）
## 结束音效是否已播（一场防守战只响一次）—— Host 的 `_finish_holdout` 与客户端的
## `apply_remote_completion` 都可能到达，中途加入补发也会重放完成广播，必须幂等。
var _finish_sound_played: bool = false
## `holdout_finished` 是否已发（2026-10-27）：Host 的 `_finish_holdout` 与客户端的
## `apply_remote_completion` 都可能到达（含本地回环），信号必须只发一次。
var _finished_emitted: bool = false
## alert_sound 是否已播（2026-10-28）：PREPARE 末尾提前播一次，ACTIVE 分支只做兜底。
var _alert_played: bool = false
## 开打前导演系统本来是不是「关的」（2026-10-28 用户需求）：本图不自动生成
## （DirectorConfig.spawn_enabled=false）或已被别的系统挂起。打完不把它打开 ——
## 否则节奏恢复后又开始刷怪，出现「防守战结束了还有怪」。
var _director_off_before: bool = false
## Client 侧镜像的防守战进行态（2026-10-13）：客户端 `_active` 恒为 false（启动权在
## Host），但 label 需据此显示「防守中…」—— 否则站在机器旁永远显示「启动机器」（未启动态）。
var _remote_active: bool = false
## Client 侧镜像的阶段（用于只在 **进入 PREPARE / ACTIVE** 的边沿各播一次音效，
## 避免 500ms 周期包重复触发）。0=IDLE 与默认值一致。
var _remote_phase: int = Phase.IDLE
## Client 侧是否已播过本场的 prepare_sound / alert_sound（边沿去重，防周期包重放）。
var _remote_prepare_played: bool = false
var _remote_alert_played: bool = false


# ═══════════════════════════════════════
# 生命周期
# ═══════════════════════════════════════

func _ready() -> void:
	if event_name.is_empty():
		event_name = name if not name.is_empty() else "HoldoutMachine"
	if step_frames.is_empty():
		step_frames = [1]
	## 全灭冻结时由 Director 统一收尾（停 BGM / 停刷怪 / 解锁定）——见 Director._freeze_for_death。
	add_to_group("holdout_machine")

	_ensure_children()
	_refresh_sprite()
	_update_label()

	_step_timer = step_duration
	_facing_timer = facing_duration

	if Engine.is_editor_hint():
		# 编辑器预览：只跑行走图刷新 / 踏步 / 朝向动画，不跑游戏逻辑（无 Players / Director）
		return

	# Boss BGM 优先（2026-09-14）：Boss 登场时防守战 BGM 挂起（stream_paused，
	# 不丢播放进度），Boss 全灭 Director 会广播 false → 恢复播放。
	var director: Node = get_node_or_null("/root/Director")
	if director and director.has_signal("boss_music_changed"):
		director.boss_music_changed.connect(_on_boss_music_changed)


func _on_boss_music_changed(active: bool) -> void:
	if _music_player and is_instance_valid(_music_player):
		_music_player.stream_paused = active
		print("[HoldoutMachine] 防守战 BGM %s（Boss BGM 优先）" % ("挂起" if active else "恢复"))


## Boss BGM 是否正在播（Director 权威）。防守战 BGM 与它互斥（Boss 优先）。
## ⚠ 只监听 boss_music_changed 信号**不够**：信号只在状态**切换**时发出，而防守战 BGM
## 会在「单曲循环重播（finished → play()）」和「重新开始」时把 stream_paused 复位。
## 若此刻 Boss BGM 已在播，两首就叠加了（2026-09-24 用户实测「防守战 BGM 与坦克
## Boss BGM 重叠播放」）。因此每一处「开始 / 重播」都必须按当前权威状态重新判定。
func _boss_music_playing() -> bool:
	var director: Node = get_node_or_null("/root/Director")
	return director != null and director.has_method("is_boss_music_active") \
			and bool(director.call("is_boss_music_active"))


## 统一闸门：按当前 Boss BGM 状态同步防守战 BGM 的可听性。
## 状态未变时不打印、不赋值（循环重播每首都会走一次，避免刷日志）。
func _sync_holdout_music_gate() -> void:
	if _music_player == null or not is_instance_valid(_music_player):
		return
	var boss_playing: bool = _boss_music_playing()
	if _music_player.stream_paused == boss_playing:
		return
	_music_player.stream_paused = boss_playing
	print("[HoldoutMachine] 防守战 BGM %s（Boss BGM 优先）" % ("挂起" if boss_playing else "恢复"))


func _process(delta: float) -> void:
	if Engine.is_editor_hint():
		# 编辑器里持续根据导出项刷新行走图（贴图/角色索引/朝向/偏移变化即可见），
		# 并播放踏步 / 朝向动画 —— 摆点即可确认动效（同 teleport_point / save_point）。
		if animated and step_frames.size() > 1:
			_step_timer -= delta
			if _step_timer <= 0.0:
				_step_timer += maxf(step_duration, 0.02)
				_step_index = (_step_index + 1) % step_frames.size()
		if facing_animated and facing_frames.size() > 1:
			_facing_timer -= delta
			if _facing_timer <= 0.0:
				_facing_timer += maxf(facing_duration, 0.02)
				_facing_index = (_facing_index + 1) % facing_frames.size()
		_refresh_sprite()
		return

	## ★BGM 互斥自校正（2026-09-26）：`boss_music_changed` 只在状态**切换**时发出，
	## 而任何 play()（起播 / 单曲循环重播）都会把 stream_paused 复位 —— 只靠信号在
	## 客户端会漏（用户实测「多人下 Tank BGM 与防守战 BGM 同时播放」）。
	## 这里每帧按权威状态(`Director.is_boss_music_active()`)重新上闸：状态没变就早退，
	## 成本只是几次属性读取，且客户端也照常执行（客户端的 _active 为 false，但 BGM 要管）。
	_sync_holdout_music_gate()

	# 踏步动画（静态机器也要继续跑距离检测，不能在这里 return）
	if animated and step_frames.size() > 1:
		_step_timer -= delta
		if _step_timer <= 0.0:
			_step_timer += maxf(step_duration, 0.02)
			_step_index = (_step_index + 1) % step_frames.size()
			_refresh_sprite()

	# 朝向动画（与踏步**各自独立计时**：两个都开 = 边走边转）
	if facing_animated and facing_frames.size() > 1:
		_facing_timer -= delta
		if _facing_timer <= 0.0:
			_facing_timer += maxf(facing_duration, 0.02)
			_facing_index = (_facing_index + 1) % facing_frames.size()
			_refresh_sprite()

	_check_player_proximity()

	if _active:
		_tick_countdown(delta)
	elif _can_interact and auto_start_on_approach:
		trigger()
	elif _can_interact and not Players.local_player_is_throwing() \
			and not INTERACT_PRIORITY.pickup_blocks_function_key(get_tree(), self) \
			and Input.is_action_just_pressed("功能键"):
		## ★2026-10-02 用户反馈「有玩家互动不了防守战机器」→ 改用**轮询**取键。
		## 旧实现走 `_unhandled_input`：那条路依赖"没有任何节点先 consume 掉功能键"，
		## 一旦别处 consume（或焦点被某个 Control 抢走）就静默失效，且**举枪 / 其它模式下
		## 都可能是不同结果**。轮询不受事件派发影响，也与医疗箱 / 武器拾取的取键方式一致。
		if _completed and _ending_pending():
			_start_ending()
		else:
			trigger()

	if Global.debug_visuals:
		queue_redraw()


## 【为什么没有 _unhandled_input】互动键已改为 `_process` 里的**轮询**（见上面那段）。
## 事件路径依赖"功能键没有被任何节点先 consume"，任何一处 consume 都会让它静默失效
## （2026-10-02 用户反馈「互动不了」）。这里保留函数名会与轮询**双触发**，故不再实现。
## ⚠ 排查结论：**举枪不会消费功能键** —— 全项目只有 `player.gd` 的「丢弃武器键」
## 会 `set_input_as_handled`；但轮询方案顺带把这类风险彻底清零。


## 终章 ED（用户 2026-09-13）：防守完成后再交互 →
## 播 ending_sound → 黑屏淡出 → 角色对话 → 战役总结 → 滚动名单 → 标题。
## 编排细节在 CampaignEnding（script/director/campaign_ending.gd）。
func _start_ending(center: Vector2 = Vector2.INF, radius: float = -1.0) -> void:
	if _ending_started:
		return
	## 联机 Client：本地按键**不**自起 ED（两端各起一份会时序分叉），改为**请求 Host**。
	## ⚠ 旧实现在这里先 `_ending_started = true` 再 return —— 客户端按了键既不产生任何动静，
	## 还把自己后续的请求路径一起封死（用户实测「多人下打完防守战就没然后了」）。
	if _is_network_client():
		request_remote_ending(center, radius)
		return
	_ending_started = true
	## Host（联机）：把「进 ED」广播给所有 Client（2026-09-26 用户实测根因见下）。
	var world: Node = _find_network_world()
	if _is_online_session() and world != null and world.has_method("broadcast_campaign_ending"):
		world.broadcast_campaign_ending(ending_fade_seconds)
	_begin_ending(ending_fade_seconds)


## 客户端按键 → 请求 Host 起 ED（Host 权威；演出由 Host 经 broadcast_campaign_ending
## 广播给所有端重放）。Host 端的 `_ending_started` 幂等闸保证连点/多人同时按只起一次。
func request_remote_ending(center: Vector2 = Vector2.INF, radius: float = -1.0) -> void:
	var world: Node = _find_network_world()
	if world != null and world.has_method("holdout_ending_request"):
		world.call("holdout_ending_request", center, radius)
	else:
		push_warning("[HoldoutMachine] 联机 Client 请求进 ED，但找不到 NetworkWorld（请求未发出）")


## 联机撤离条件：所有**存活**玩家到齐（单机恒通过）。
## center = Vector2.INF 时用本机位置；radius <= 0 时用 ending_gather_radius。
func _ending_gate_ok(center: Vector2 = Vector2.INF, radius: float = -1.0) -> bool:
	if not _is_online_session() or not require_all_alive_near_for_ending:
		return true
	var at: Vector2 = global_position if center == Vector2.INF else center
	var r: float = ending_gather_radius if radius <= 0.0 else radius
	var counts: Dictionary = EVAC_GATE.counts(at, r)
	var near: int = int(counts["near"])
	var total: int = int(counts["total"])
	if total > 0 and near >= total:
		return true
	_gate_hint_text = "等待队友到齐（%d/%d）" % [near, total]
	_gate_hint_until_msec = Time.get_ticks_msec() + 2000
	_update_label()
	print("[HoldoutMachine] 撤离条件未满足：存活队友未到齐 (%d/%d)" % [near, total])
	return false


## 客户端按键 → 请求 Host 权威启动防守战（2026-10-12 用户需求）。
## 与 request_remote_ending 同一寻址方式（NetworkWorld 专用通道），Host 侧幂等闸防重复。
func request_remote_start() -> void:
	var world: Node = _find_network_world()
	if world != null and world.has_method("holdout_start_request"):
		world.call("holdout_start_request")
	else:
		push_warning("[HoldoutMachine] 联机 Client 请求开启防守战，但找不到 NetworkWorld（请求未发出）")


## Host 收到客户端「开启防守战」请求后调用：由主机权威地启动（复用 trigger 的幂等闸）。
func start_from_peer() -> void:
	if _is_network_client():
		return  ## 只认 Host 端；客户端再怎么被调也不本地启动
	trigger()


## Host 收到客户端「进 ED」请求后调用：由主机权威地起 ED 并广播。
func start_ending_from_peer(center: Vector2 = Vector2.INF, radius: float = -1.0) -> void:
	if _is_network_client():
		return  ## 只认 Host 端；客户端再怎么被调也不本地起 ED
	if not _ending_gate_ok(center, radius):
		return
	_start_ending(center, radius)


## 场景里独立摆放的结局触发器（`script/director/finale_trigger.gd`）用它起 ED。
## 与「防守完成后再与本机交互」走**同一条路径**：联机 Client 会转成向 Host 请求，
## Host 广播给全体 —— 两端时序不分叉。本方法不做 `ending_enabled` 门槛判断：
## 摆下触发器的作者意图已经足够明确。
func start_finale_ending(center: Vector2 = Vector2.INF, radius: float = -1.0) -> void:
	if not _ending_gate_ok(center, radius):
		return
	_start_ending(center, radius)


## Client 收到 Host 的「终章 ED 启动」广播：重放同一段本地演出
##（黑屏淡出 → 章节结算 → ED BGM + 角色结局话语 → 滚动名单）。
func apply_remote_ending(fade_seconds_value: float) -> void:
	var label: Label = _hint_label
	if label and is_instance_valid(label):
		label.hide()
	_begin_ending(fade_seconds_value)


## 真正起 ED 演出（Host / 单机 / 被广播唤起的 Client 共用同一条路径）。
func _begin_ending(fade_seconds_value: float) -> void:
	if _ending_local_started:
		return
	_ending_local_started = true
	## ★单一所有者不变量（2026-09-27）：先收掉任何残留的 CampaignEnding。
	## 上一轮 ED 若因为调试跳转 / 异常路径离开名单，旧实例会带着它那份仍在播的 l3d_ed
	## 永远挂在 /root 下 → 新一轮 ED 变成两份 BGM 叠响，而且 credits 找第一个匹配实例时
	## 可能取到"已播完"的那份 → 误判"没在播"再自播一份（用户实测「进入制作人员名单时
	## ED BGM 又再次播放了」）。这里保证"同一时刻只有一个 ED 所有者"。
	for node: Node in get_tree().root.get_children():
		if node is CampaignEnding:
			(node as CampaignEnding).stop_ending_music()
	if ending_sound:
		Global.play_sfx_managed(ending_sound, MAP_SCENE_QUERY.get_map_root(get_tree()))
	var ending: CampaignEnding = CampaignEnding.new()
	ending.fade_seconds = fade_seconds_value
	# 挂 root：本节点可能藏在"列车门"子树下，且后续场景切换会释放本节点
	get_tree().root.add_child(ending)
	ending.start()
	print("[HoldoutMachine] ★ 终章 ED 启动（client=%s）" % str(_is_network_client()))


func _draw() -> void:
	if Engine.is_editor_hint():
		return
	if not Global.debug_visuals:
		return
	# 交互范围可视化（与项目其它调试绘制一致，仅调试开关打开时显示）
	var color: Color = Color(0.2, 1.0, 0.4, 0.75) if _can_interact else Color(1.0, 0.7, 0.2, 0.5)
	draw_arc(Vector2.ZERO, interact_range, 0.0, TAU, 48, color, 1.5)


# ═══════════════════════════════════════
# 子节点构建
# ═══════════════════════════════════════

func _ensure_children() -> void:
	var sprite: Sprite2D = get_node_or_null("Sprite2D") as Sprite2D
	if not sprite:
		sprite = Sprite2D.new()
		sprite.name = "Sprite2D"
		sprite.centered = true
		sprite.position = sprite_offset
		add_child(sprite)

	var label: Label = _hint_label
	if label == null or not is_instance_valid(label):
		label = get_node_or_null("HintLabel") as Label
	var label_created: bool = false
	if not label:
		label = Label.new()
		label.name = "HintLabel"
		## ⚠ 宽度与 position.x **必须满足 `position.x == -size.x / 2`** 才会以机器为中心
		## （Label 的居中是相对自身尺寸而言，不是相对世界坐标）—— 改尺寸时务必成对改。
		label.position = Vector2(-160, -70)
		label.size = Vector2(320, 24)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		label.add_theme_color_override("font_color", Color(1.0, 0.9, 0.32))
		label.hide()
		label_created = true

	## 字体/阴影**每次进树都套**（2026-09-25 修）：此前这两行写在「新创建 Label」分支内，
	## 于是 object/holdout_machine.tscn 里预置的 HintLabel 永远拿不到界面字体
	## （走 ThemeDB 兜底 = 16px + 系统字体 → 机器提示文字不跟随「设置 → 界面字体」开关，
	## 也正是「同一份游戏在不同电脑上字形不同」的来源）。一律经 Global 单一入口取字体。
	## 本脚本是 @tool、编辑器里也会执行此函数，autoload 必须判空。
	var g: Node = get_node_or_null("/root/Global")
	if g:
		## ★2026-10-03 用户实机反馈「防守战机器的提示文字太大了」→ 24 调回 **12**。
		##   高度已同步从 48 收到 24（铁律：改字号必须连带改 Label 尺寸，
		##   否则会残留一块「按 24 号设计的框」—— 与 10-02 放大时是同一个坑的镜像）。
		##   ⚠ 宽度 320 / position.x -160 保持不变：二者成对满足居中关系，动一个就会偏。
		g.apply_hint_font(label, 12)
		g.apply_text_shadow(label)

	if label_created:
		add_child(label)
	_hint_label = label
	## ★提示文字层（2026-10-28）：搬到提示层（layer=89；不被角色/图块遮挡、不吃夜图暗度）。
	HINT_LAYER.attach(label)

	# ── 32×32 碰撞体：机器是实体，玩家/敌人不能穿过去 ──
	# 正常由 object/holdout_machine.tscn 预制体提供；这里是给旧实例的兜底，
	# 保证拖进地图的老机器也能自动补上碰撞。
	_ensure_collision()


## 确保存在 Collision(StaticBody2D) → Shape(CollisionShape2D，32×32 矩形)。
func _ensure_collision() -> void:
	var body: StaticBody2D = get_node_or_null(COLLISION_NODE) as StaticBody2D
	if not body:
		body = StaticBody2D.new()
		body.name = COLLISION_NODE
		body.collision_layer = 1
		body.collision_mask = 0
		add_child(body)

	var shape_node: CollisionShape2D = body.get_node_or_null(COLLISION_SHAPE_NODE) as CollisionShape2D
	if not shape_node:
		shape_node = CollisionShape2D.new()
		shape_node.name = COLLISION_SHAPE_NODE
		body.add_child(shape_node)

	if not shape_node.shape:
		var rect := RectangleShape2D.new()
		rect.size = Vector2(COLLISION_SIZE, COLLISION_SIZE)
		shape_node.shape = rect


func _refresh_sprite() -> void:
	var sprite: Sprite2D = get_node_or_null("Sprite2D") as Sprite2D
	if not sprite:
		return
	sprite.texture = walk_texture
	sprite.visible = walk_texture != null
	sprite.position = sprite_offset
	if not walk_texture:
		return

	sprite.region_enabled = true
	var frame_index: int = clampi(step_frames[_step_index % step_frames.size()], 0, 2)
	## 文件名带 `$` 前缀时按单角色表取帧（帧尺寸 = 图/3×4），见 vx_walk_sheet.gd
	sprite.region_rect = WALK.region_rect(walk_texture, walk_char_index,
		_current_facing(), frame_index)


## 当前应显示的朝向：朝向动画开着取序列里的值，否则用 walk_direction。
## 序列为空也回退 walk_direction（作者删空数组不该让精灵跳到第 0 行）。
func _current_facing() -> int:
	if not facing_animated or facing_frames.is_empty():
		return clampi(walk_direction, 0, 3)
	return clampi(facing_frames[_facing_index % facing_frames.size()], 0, 3)


# ═══════════════════════════════════════
# 玩家检测
# ═══════════════════════════════════════

func _is_online_session() -> bool:
	var net: Node = get_node_or_null("/root/Net")
	return net != null and net.has_method("is_online_session") and bool(net.is_online_session())


func _is_network_client() -> bool:
	var net: Node = get_node_or_null("/root/Net")
	if not net or not net.has_method("is_online_session"):
		return false
	return bool(net.is_online_session()) and not bool(net.get("is_host"))


func _check_player_proximity() -> void:
	# 联机时提示只能基于本机操控的角色，不能因远端玩家靠近而在本机亮起
	var candidate: Node2D = Players.get_local_entity() if _is_online_session() else Players.nearest_entity_to(global_position)
	var reachable: bool = (
		candidate != null
		and is_instance_valid(candidate)
		and candidate.global_position.distance_to(global_position) <= interact_range
	)
	# 终章配置下：防守完成后机器保持可交互（再次交互 = 触发 ED），不再被 one_shot 封死
	var blocked: bool = _completed and one_shot and not _ending_pending()
	_can_interact = reachable and not blocked
	_update_label()


func _ending_pending() -> bool:
	return ending_enabled and not _ending_started


## ── 交互输入仲裁（2026-10-27 用户需求）──
## 语义：此刻按「功能键」，本节点会不会真的做事（供存档点让路，见 interact_priority.gd）。
## 三种不占用功能键的情形：
##   ① 防守战进行中（`_active` / 客户端镜像 `_remote_active`）—— 按键不做事；
##   ② `auto_start_on_approach` —— 靠近自动启动，本来就不读按键；
##   ③ 已完成的 one_shot 且无终章待触发 —— `_can_interact` 已为 false。
func can_use_function_key() -> bool:
	if Engine.is_editor_hint():
		return false
	if _active or _remote_active:
		return false
	if auto_start_on_approach:
		return false
	return _can_interact


func _update_label() -> void:
	# Editor preview has no live key bindings / Global singleton.
	if Engine.is_editor_hint():
		return
	var label: Label = _hint_label
	if label == null or not is_instance_valid(label):
		return
	## 撤离到齐的临时提示优先（2 秒），之后恢复常规文案
	if Time.get_ticks_msec() < _gate_hint_until_msec:
		label.text = _gate_hint_text
		label.visible = true
		return

	## ★`_remote_active` 供 Client 用（客户端 `_active` 恒 false，进行态经广播镜像）。
	if _active or _remote_active:
		label.text = interact_label_running
		label.visible = _can_interact and not interact_label_running.is_empty()
		return

	# 终章待触发：显示「进入列车」一类文字（用户 2026-09-13）
	if _completed and _ending_pending():
		var t: String = finished_interact_label if not finished_interact_label.is_empty() else interact_label_done
		## 2026-10-12：客户端也能按键触发（转交 Host），不再标注「需主机操作」。
		label.text = "%s  [%s]" % [t, Global.key_hint(&"功能键")]
		label.visible = _can_interact and not t.is_empty()
		return

	if _completed and one_shot:
		label.text = interact_label_done
		label.visible = _can_interact and not interact_label_done.is_empty()
		return

	## 2026-10-12：客户端也能开启防守战（转交 Host 权威）→ 正常显示按键提示。
	if auto_start_on_approach:
		label.text = interact_label
	else:
		label.text = "%s  [%s]" % [interact_label, Global.key_hint(&"功能键")]
	label.visible = _can_interact


# ═══════════════════════════════════════
# 启动 / 结束
# ═══════════════════════════════════════

## 导演系统此刻是不是「关的」（2026-10-28 用户需求）。
## 两种含义都算：
##   ① 本图不自动生成 —— `auto_spawn_enabled=false`（DirectorConfig.spawn_enabled 未勾）；
##   ② 已被别的系统挂起 —— `director_suspended=true`（走计数，另一方仍持有）。
## 只在 `trigger()` 里取一次快照，用于决定打完要不要把它恢复成「开」。
func _director_is_off(director: Node) -> bool:
	if director == null:
		return false
	if director.get("auto_spawn_enabled") == false:
		return true
	return bool(director.get("director_suspended"))

## 手动启动防守战（也可由其它脚本/事件直接调用）。
## 联机：Client 靠近按功能键 → 本方法转交 Host 权威启动（2026-10-12 用户需求：
## 客户端也应能开启防守战）。启动、剧本事件、刷怪都是 Host 权威，Client 只发请求。
func trigger() -> void:
	if _active:
		return
	if _started and one_shot:
		return

	# Client 不能本地启动（否则本地倒计时/刷怪与 Host 权威漂移）→ 转交 Host。
	if _is_network_client():
		request_remote_start()
		return

	var director: Node = get_node_or_null("/root/Director")
	if not director:
		printerr("[HoldoutMachine] Director autoload 未找到，无法启动防守战")
		return
	if director.has_method("is_scripted_event_active") and director.is_scripted_event_active():
		print("[HoldoutMachine] 已有剧本事件进行中，%s 暂不启动" % event_name)
		return
	if not director.has_method("start_scripted_event"):
		printerr("[HoldoutMachine] Director 缺少 start_scripted_event 方法")
		return

	_started = true
	_active = true
	_completed = false
	_phase = Phase.PREPARE
	_phase_timer = prepare_duration
	_phase_total = prepare_duration
	_local_hud_shown = false
	_finish_sound_played = false  ## 新一场防守战：结束音效重新武装
	_finished_emitted = false     ## 新一场：holdout_finished 重新武装
	_alert_played = false         ## 新一场：预警音效重新武装
	## ★必须在下面 set_director_suspended(true) **之前**取快照，否则读到的永远是自己挂起的 true。
	_director_off_before = _director_is_off(director)
	# 本次防守战实例令牌：Client 用它校验收到的包是否来自当前场景的这场战斗，
	# 丢弃旧场景残留的过期 RPC，避免在新场景里弹出幽灵 HUD。
	_net_token = randi_range(1, 1000000)
	print("[HoldoutMachine] ★ 防守战启动: %s（%s | 准备 %.1fs → %s → 结算 %.1fs）" % [
		event_name, ["耐久型", "杀怪式", "永续型"][end_mode], prepare_duration,
		("进行 %.0fs" % holdout_duration) if end_mode == EndMode.TIMER else "无限时", settle_duration
	])

	# 准备阶段立即在本地显示 HUD（单机/Host），并通知所有 Client
	_drive_local_hud(Phase.PREPARE, _phase_timer, _phase_total)
	_broadcast_state(Phase.PREPARE, _phase_timer, _phase_total, true)
	# BGM 不在预备阶段播（用户 2026-09-13）：移到 _begin_active() 正式开始时。
	# 预备音效（用户 2026-09-13 新增）：预备倒计时开始时响一声。
	if prepare_sound:
		Global.play_sfx_managed(prepare_sound, MAP_SCENE_QUERY.get_map_root(get_tree()))
	_update_label()
	# 冻结常规导演编排（尸潮节奏/常规刷怪），防止尸潮 BGM 与防守战 BGM 叠加、
	# 尸潮刷怪/狂暴干扰防守战；防守战自身刷怪走 EventManager 剧本事件管线不受影响。
	if not _is_network_client() and director.has_method("set_director_suspended"):
		director.set_director_suspended(true)
	# ⚠ 2026-09-30 用户实测：狂暴**不能**在预备阶段就开 —— 预备倒计时里，附近由导演系统
	# 刷出的**普通丧尸会被一起切成狂暴形态**，玩家还没开打就先看到一片红。
	# 已移到 `_begin_active()`（防守战正式波次开始）才切。这里只负责"挂起常规编排"。
	# 防守战 Tank 通道开启：重置首只延迟（防守战里 Tank 是核心压迫源，频率与常规不同）。
	if not _is_network_client() and director.has_method("notify_holdout_started"):
		director.call("notify_holdout_started", _tank_demand_total())
	holdout_started.emit(event_name)


## 兼容旧接口：事件编排器完成回调。当前防守战由机器自身阶段机驱动，
## 正常流程不会由此触发；保留为安全入口，统一收敛到 _finish_holdout。
func on_event_completed() -> void:
	if not _active:
		return
	_finish_holdout()


## 外部完成入口（EXTERNAL 永续型专用，2026-09-15 原作坑道式：到达目标点即结束）。
## 由到达点 / 剧情事件 / 其它脚本调用；立即进入结算（开门/传送点等完成事件照常执行）。
func complete_external() -> void:
	if not _active or _phase != Phase.ACTIVE:
		return
	if end_mode != EndMode.EXTERNAL:
		print("[HoldoutMachine] %s 非 EXTERNAL 模式，忽略外部完成调用" % event_name)
		return
	print("[HoldoutMachine] 外部完成信号: %s（永续型防守结束）" % event_name)
	_begin_settle()


# ═══════════════════════════════════════
# 击杀计数（KILL_COUNT 杀怪式）
# ═══════════════════════════════════════

## 挂击杀钩子：ACTIVE 开始时的存量丧尸 + 之后新刷的（node_added 补连）都算。
## 对齐原作 147 语义：组1丧尸逐杀 +1（CE693），杀满 4 只开门。
## 本场防守战需要玩家杀几只 Tank 才能推进（0 = 不靠 Tank 推进）。
## 只有 KILL_COUNT + TANK 过滤才成立 —— TIMER / ALL / EXTERNAL 不该让导演进入需求模式，
## 否则会破坏它们原本的节奏（例如学校 120s 计时战不该被坦克刷屏）。
func _tank_demand_total() -> int:
	if end_mode != EndMode.KILL_COUNT or kill_count_filter != KillFilter.TANK:
		return 0
	return maxi(kill_target, 0)


func _connect_kill_hooks() -> void:
	_kills = 0
	for enemy: Node in get_tree().get_nodes_in_group("enemy"):
		_hook_enemy(enemy)
	if not _tree_hooked:
		get_tree().node_added.connect(_on_node_added)
		_tree_hooked = true


func _disconnect_kill_hooks() -> void:
	if _tree_hooked:
		if is_instance_valid(get_tree()):
			get_tree().node_added.disconnect(_on_node_added)
		_tree_hooked = false
	## 存活连接逐个摘除；已释放的（尸体被回收）会随对象自动断开
	if is_inside_tree():
		for enemy: Node in get_tree().get_nodes_in_group("enemy"):
			if enemy.has_signal("died") and enemy.is_connected("died", _on_enemy_died):
				enemy.died.disconnect(_on_enemy_died)


## node_added 时机早于敌人的 add_to_group("enemy")，所以这里按脚本比对过滤
func _on_node_added(node: Node) -> void:
	if _phase != Phase.ACTIVE or end_mode != EndMode.KILL_COUNT:
		return
	if node.get_script() == ENEMY_SCRIPT:
		_hook_enemy(node)


func _hook_enemy(enemy: Node) -> void:
	if enemy.has_signal("died") and not enemy.is_connected("died", _on_enemy_died):
		enemy.died.connect(_on_enemy_died)


func _on_enemy_died(_enemy: Node) -> void:
	if not _active or _phase != Phase.ACTIVE or end_mode != EndMode.KILL_COUNT:
		return
	## TANK 过滤：只计坦克/暴君级（tank_enemies 组），普通丧尸不计
	if kill_count_filter == KillFilter.TANK and not _enemy.is_in_group("tank_enemies"):
		return
	_kills += 1
	## 需求驱动 Tank 供给（2026-10-25）：这场防守战靠杀 Tank 推进时，
	## 把"还剩几只"告诉导演 —— 否则导演按 90~150s 环境冷却放坦克，门可能永远开不了。
	if end_mode == EndMode.KILL_COUNT and kill_count_filter == KillFilter.TANK:
		var d: Node = get_node_or_null("/root/Director")
		if d != null and d.has_method("set_holdout_tank_demand"):
			d.call("set_holdout_tank_demand", maxi(kill_target - _kills, 0))
	print("[HoldoutMachine] 击杀计数: %d / %d" % [_kills, kill_target])
	if _kills >= kill_target:
		_begin_settle()


## 提前中止防守战（外部条件触发或机器被移除时）。隐藏 HUD、解除敌人锁定并复位状态。
func abort() -> void:
	## ★`_started` 必须一起复位（2026-10-03 用户实测「防守战机器有时候开不了」）：
	## `trigger()` 开头有 `if _started and one_shot: return`，而 `one_shot` 默认 **true**。
	## 旧实现只清 `_active` 不清 `_started` → 任何一次 abort（全灭冻结 / 换图 / 事件中止 /
	## 玩家主动放弃）之后，这台机器在**同一场景内**就永久开不了第二次：按功能键毫无反应，
	## 提示也不变（因为 `_can_interact` 仍为 true，走的是 trigger 的静默早退）。
	## 语义上 abort = 「这场没打完」，理应允许重开 —— 与 one_shot「只完成一次」不冲突
	## （完成态由 `_completed` + `_finish_holdout` 把关，机器完成后仍不给重开）。
	if not _active:
		## 即使当前不在进行中，也清掉可能残留的 `_started`（幂等兜底：跨场景/异常路径）。
		_started = false
		return
	_active = false
	_started = false
	_phase = Phase.IDLE
	_disconnect_kill_hooks()
	var director: Node = get_node_or_null("/root/Director")
	if director and director.has_method("abort_scripted_event"):
		director.abort_scripted_event()
	if not _is_network_client() and director and director.has_method("set_director_suspended") \
			and not _director_off_before:
		director.set_director_suspended(false)  ## 恢复常规导演编排（开打前就是关的则保持关闭）
	if not _is_network_client() and director and director.has_method("set_holdout_rage"):
		director.set_holdout_rage(false)  ## 防守战丧尸恢复普通形态
	if not _is_network_client() and director and director.has_method("notify_holdout_finished"):
		director.notify_holdout_finished()  ## 防守战 Tank 通道收尾
	_drive_local_hud(Phase.IDLE, 0.0, 0.0)
	_broadcast_state(Phase.IDLE, 0.0, 0.0, true)
	_stop_holdout_music()
	_update_label()
	print("[HoldoutMachine] 防守战提前中止: %s" % event_name)


## 阶段机主循环：PREPARE → ACTIVE → SETTLE → IDLE。
## 每帧推进权威倒计时并下发；仅在 _active 时由 _process 调用。单机与联机 Host 走此路径。
## ACTIVE 的结束条件按 end_mode 分流（2026-09-15 原作三分类）：
##   TIMER      倒计时归零结算
##   KILL_COUNT 击杀数驱动（_on_enemy_died 里推进），无数字显示
##   EXTERNAL   外部驱动（complete_external()），无数字显示
func _tick_countdown(delta: float) -> void:
	match _phase:
		Phase.PREPARE:
			_phase_timer -= delta
			## ★预警提前（2026-10-28 用户需求）：倒计时进入最后 alert_lead_time 秒就响，
			## 不再等 ACTIVE 才播。`_play_alert_sound_once` 自带幂等闸，每场只响一次。
			if not _alert_played and _phase_timer <= alert_lead_time:
				_play_alert_sound_once()
			if _phase_timer <= 0.0:
				_begin_active()
		Phase.ACTIVE:
			if end_mode == EndMode.TIMER:
				_phase_timer -= delta
				if _phase_timer <= 0.0:
					_begin_settle()
			## KILL_COUNT / EXTERNAL：由击杀回调 / complete_external() 推进，这里不倒计时
		Phase.SETTLE:
			_phase_timer -= delta
			if _phase_timer <= 0.0:
				_finish_holdout()
				return
	if _phase == Phase.ACTIVE and end_mode != EndMode.TIMER:
		return  ## 杀怪式/永续型：ACTIVE 期间不下发数字（HUD 已收起，2026-09-15 用户定稿）
	var remaining := maxf(_phase_timer, 0.0)
	var total := _phase_total
	_drive_local_hud(_phase, remaining, total)
	_broadcast_state(_phase, remaining, total)


func _begin_active() -> void:
	_phase = Phase.ACTIVE
	_phase_timer = holdout_duration
	_phase_total = holdout_duration
	_kills = 0
	# BGM 从「正式开始」才播（2026-09-13 用户反馈：预备阶段不播）。
	# 原先在 _start_holdout（PREPARE）就播，导致倒计时 3 秒里 BGM 先响。
	_play_holdout_music()
	# 特殊预警音效（用户 2026-09-13 新增）：兜底入口 —— 正常已经在 PREPARE 末尾提前响过。
	_play_alert_sound_once()
	# 正式启动剧本事件：由 EventManager 按尸潮节奏刷怪（Host 权威）
	var director: Node = get_node_or_null("/root/Director")
	if director and director.has_method("start_scripted_event"):
		director.start_scripted_event(_build_config())
	## ★防守战狂暴**从这里才开始**（2026-09-30 用户需求）：
	## 预备阶段由导演系统刷在附近的普通丧尸保持原形态，只有正式波次（ACTIVE）才统一切狂暴。
	if not _is_network_client() and director and director.has_method("set_holdout_rage"):
		director.set_holdout_rage(true)
	# 杀怪式：挂击杀计数钩子（存量丧尸 + ACTIVE 期间新刷的都算，对齐原作组1计数语义）
	if end_mode == EndMode.KILL_COUNT:
		_connect_kill_hooks()
	# 杀怪式/永续型：ACTIVE 无计时数字可显（2026-09-15 用户定稿：不显示击杀数），
	# 收起倒计时面板（PREPARE 的 3-2-1 照常显示过）
	if end_mode != EndMode.TIMER:
		_drive_local_hud(Phase.ACTIVE, 0.0, 0.0)
		_broadcast_state(Phase.ACTIVE, 0.0, 0.0, true)


## 预警音效的唯一播放口（2026-10-28）：Host 在 PREPARE 剩余 <= alert_lead_time 时调用，
## ACTIVE 开始时再调一次做兜底（prepare_duration=0 / 包丢失等），由 `_alert_played` 去重。
func _play_alert_sound_once() -> void:
	if _alert_played:
		return
	_alert_played = true
	if alert_sound and not _is_network_client():
		Global.play_sfx_managed(alert_sound, MAP_SCENE_QUERY.get_map_root(get_tree()))


func _begin_settle() -> void:
	## ★停刷怪必须在 settle 提前返回**之前**（2026-10-28 修复）：`settle_duration` 默认 0
	## （2026-09-15 用户要求去掉结束延迟）→ 旧实现直接 return 到 `_finish_holdout()`，
	## 下面那段 `abort_scripted_event()` 永远执行不到 → EventManager 的剧本事件（防守战波次）
	## 会一直刷到 `event_duration` 才停，表现就是「防守战都结束了还在出怪」。
	## 杀怪式 / 永续型没有倒计时，`event_duration` 与真实结束时刻更是完全脱钩。
	_stop_scripted_event()
	## 结算时长为 0：跳过 SETTLE 展示直接完成，开门/传送点不再等几秒
	if settle_duration <= 0.0:
		_finish_holdout()
		return
	_phase = Phase.SETTLE
	_phase_timer = settle_duration
	_phase_total = settle_duration
	_broadcast_state(Phase.SETTLE, _phase_timer, _phase_total, true)


## 中止防守战波次（幂等，仅权威端）。EventManager 的剧本事件一停就不会再往场上刷丧尸；
## 已锁定的存量丧尸由 EventManager 解除追击（继续以普通 AI 存在，不强制清场）。
func _stop_scripted_event() -> void:
	if _is_network_client():
		return
	var director: Node = get_node_or_null("/root/Director")
	if director and director.has_method("abort_scripted_event"):
		director.call("abort_scripted_event")


func _finish_holdout() -> void:
	_active = false
	_completed = true
	_phase = Phase.IDLE
	_local_hud_shown = false
	_disconnect_kill_hooks()
	## 兜底：`on_event_completed()` 直接调本函数时不经过 `_begin_settle`，也要停刷怪。
	_stop_scripted_event()
	_drive_local_hud(Phase.IDLE, 0.0, 0.0)
	_broadcast_state(Phase.IDLE, 0.0, 0.0, true)  # 通知所有 Client 隐藏 HUD
	_stop_holdout_music()
	## 结束音效（2026-09-30 用户需求）：防守战打完那一刻响一声（默认 カギ開け）。
	## 放在 _broadcast_completion() **之前** —— 客户端由广播触发同一个幂等入口。
	_play_finish_sound_once()
	_update_label()
	# 恢复常规导演编排（节奏/常规刷怪从喘息重新开始）——仅权威端，Client 的 Director 本就不跑生成
	if not _is_network_client():
		var director: Node = get_node_or_null("/root/Director")
		if director and director.has_method("set_director_suspended"):
			if shutdown_director_on_finish:
				## ★2026-09-28 用户需求（最终章）：打完**不恢复**常规编排 —— 保持挂起，
				## 导演不再往场上刷敌人（消除"防守战都结束了还在刷"）。挂起计数会在换图时由
				## Director._check_scene_change 自动复位，不会污染下一张图。
				print("[HoldoutMachine] 防守战结束：保持导演挂起，不再恢复常规刷怪")
			elif _director_off_before:
				## ★2026-10-28 用户需求：开打前导演系统本来就是「关」的（本图 spawn_enabled=false
				## 或已被别的系统挂起）→ 打完**保持关着**。这里不调用 set_director_suspended(false)：
				## 那会把节奏控制器解冻并重掷 cooldown，紧接着又按常规节奏刷怪 ——
				## 正是「防守战结束了，还有怪」的来源之一。
				## 挂起计数同样由 Director._check_scene_change 在换图时复位。
				print("[HoldoutMachine] 防守战结束：开打前导演系统就是关的 → 保持关闭")
			else:
				director.set_director_suspended(false)
		if director and director.has_method("set_holdout_rage"):
			director.set_holdout_rage(false)  ## 防守战丧尸恢复普通形态
		if director and director.has_method("notify_holdout_finished"):
			director.notify_holdout_finished()  ## 防守战 Tank 通道收尾
	# 完成事件（隐藏节点/传送点/回调）仅在权威端执行一次
	if not _is_network_client():
		_run_completion_events()
		_emit_finished_once()
		_broadcast_completion()  # Client 也执行节点显隐（传送点仅 Host 创建）


# ═══════════════════════════════════════
# 结束音效（2026-09-30 用户需求）
# ═══════════════════════════════════════

## 防守战正常打完的结束音效，**一场只响一次**。
## 三条到达路径都要靠它去重：① 权威端 `_finish_holdout()`
## ② 客户端 `apply_remote_completion()`（Host 广播）③ 中途加入补发完成广播。
## 与 `ending_sound`（终章 ED 黑屏演出时响）**互不相干**，别把两者合并。
## ★2026-10-27：这里同时负责「播放场景里的音频节点」（`finish_audio_node_path`），
##   两条通道共用同一个幂等闸 —— 客户端也能听到（与外观/节点显隐同源）。
func _play_finish_sound_once() -> void:
	if _finish_sound_played:
		return
	_finish_sound_played = true
	_play_finish_audio_node()
	if not finish_sound:
		return
	## 走 Global 的托管播放器（与 prepare_sound / alert_sound / ending_sound 同一入口，
	## 受全局音效音量与并发上限管理），不另建 AudioStreamPlayer。
	Global.play_sfx_managed(finish_sound, MAP_SCENE_QUERY.get_map_root(get_tree()))


## 播放「场景里的音频节点」（2026-10-27 用户需求）：与 `finish_sound` 各自独立，可同时配。
## 路径解析走 `_resolve_node`（相对本机器 → 相对场景根 → 末级名字全场景搜）。
func _play_finish_audio_node() -> void:
	if finish_audio_node_path.is_empty():
		return
	var node: Node = _resolve_node(finish_audio_node_path)
	if node == null:
		print("[HoldoutMachine] 结束音频节点找不到: %s" % str(finish_audio_node_path))
		return
	if node is AudioStreamPlayer:
		(node as AudioStreamPlayer).play()
	elif node is AudioStreamPlayer2D:
		(node as AudioStreamPlayer2D).play()
	else:
		print("[HoldoutMachine] 结束音频节点 %s 不是 AudioStreamPlayer(2D)，已跳过" % node.name)


## `holdout_finished` 的**唯一发射口**（2026-10-27）：
## 两端各发一次 —— Host 走 `_finish_holdout`，Client 走 `apply_remote_completion`。
## 场景物件（如 MoveNode）靠它做本地表现；本地回环可能两条路径都到 → 本闸去重。
func _emit_finished_once() -> void:
	if _finished_emitted:
		return
	_finished_emitted = true
	holdout_finished.emit(event_name)


func is_active() -> bool:
	return _active


func is_completed() -> bool:
	return _completed


func _build_config() -> Dictionary:
	## 复用 ScriptedEventTrigger 的 config 协议。
	## 不再传 trigger_node：防守战完成由机器自身阶段机驱动（_finish_holdout），
	## 避免与 EventManager 的完成回调重复触发。
	## 刷怪参数 = 本节点的「刷怪节奏（防守战专属）」参数组，与普通尸潮参数分离；
	## max_active = 0 时不传该字段，EventManager 回退到全局 SpawnManager.max_active_common。
	## target_lock = true：每批新刷出的丧尸锁定「最近玩家」并直接追击（无视视野）。
	## lock_nearby_at_start / center / radius：开局把机器附近已存在的丧尸也一并锁定，
	## 让"附近已刷出来的丧尸"在防守战一开始就扑向玩家。
	## 固定刷怪点（2026-09-26 用户需求）：有就把坐标写进事件配置 → EventManager 按点均分；
	## 一个都没有 → 配置里不带该字段 → 完全沿用原来的"屏幕外刷"。
	var spawn_points: Array = _collect_spawn_points()
	var cfg: Dictionary = {
		"event_name": event_name,
		"event_type": ScriptedEventTrigger.EventType.CRESCENDO,
		"event_duration": holdout_duration,
		"target_lock": true,
		"lock_nearby_at_start": true,
		"lock_nearby_center": global_position,
		"lock_nearby_radius": enemy_lock_radius,
		"spawn_per_wave": spawn_per_wave,
		"spawn_interval": spawn_interval,
	}
	## 杀怪式/永续型无时长上限：给 EventManager 一个足够大的刷怪时长，
	## 让刷怪持续到机器结算（_begin_settle 里 abort_scripted_event 收尾）为止
	if end_mode != EndMode.TIMER:
		cfg["event_duration"] = 3600.0
	if max_active > 0:
		cfg["max_active"] = max_active
	if not spawn_points.is_empty():
		cfg["spawn_positions"] = spawn_points
		var preview: Array[String] = []
		for entry: Variant in spawn_points:
			var p: Vector2 = spawn_entry_pos(entry)
			preview.append("%s%s" % [
				str(p.round()),
				"（画面内也刷）" if spawn_entry_allow_in_view(entry) else ""])
		print("[HoldoutMachine] 固定刷怪点 %d 个：%s" % [spawn_points.size(), ", ".join(preview)])
	return cfg


# ═══════════════════════════════════════
# 固定刷怪点收集（2026-09-26）
# ═══════════════════════════════════════

## 收集本次防守战可用的固定刷怪点。
##   ① 优先：**本节点的子树**（含孙节点）—— 归属明确，一台机器一套点；
##   ② 兜底：**全场景扫描** —— 允许作者把点集中摆在一处。
## 未启用（enabled=false）的点不参与；返回值顺序 = 树序（保证每批轮转可预期）。
##
## ★2026-10-03：元素从裸 `Vector2` 升级为
##   `{"pos": Vector2, "allow_in_view": bool}` —— 因为要支持「该点位在玩家画面内也照常刷怪」
##   这个**逐点位**开关（见 `HoldoutSpawnPoint.allow_in_view`）。只带坐标就丢掉了节点属性。
## ★2026-10-22：再加一个 `entry` 字段（出生演出配置，空 Dictionary = 不演出）。
##   ⚠ 下游（EventManager → Director.spawn_horde_nodes_at_positions）**同时兼容裸 Vector2**，
##     所以别处直接传坐标数组的老调用不受影响。
func _collect_spawn_points() -> Array:
	var out: Array = []
	_collect_spawn_points_recursive(self, out)
	if out.is_empty():
		var tree: SceneTree = get_tree()
		if tree != null and MAP_SCENE_QUERY.get_map_root(tree) != null:
			_collect_spawn_points_recursive(MAP_SCENE_QUERY.get_map_root(tree), out)
	_warn_points_in_no_spawn(out)
	return out


## 点位条目 → 坐标（兼容 `{"pos":..., "allow_in_view":...}` 与裸 `Vector2`）。
static func spawn_entry_pos(entry: Variant) -> Vector2:
	if entry is Dictionary:
		var v: Variant = (entry as Dictionary).get("pos", Vector2.ZERO)
		return v if v is Vector2 else Vector2.ZERO
	return entry if entry is Vector2 else Vector2.ZERO


## 点位条目 → 是否"画面内也刷"（裸 `Vector2` 视为 false，即沿用原来的屏蔽行为）。
static func spawn_entry_allow_in_view(entry: Variant) -> bool:
	if entry is Dictionary:
		return bool((entry as Dictionary).get("allow_in_view", false))
	return false


## 点位落在作者禁刷层（NoSpawnLayer）里时提示一次。
## 这不影响行为（显式点位优先于禁刷层，见 `Director.is_holdout_spot_ok`），
## 只是提示作者"你的点位和禁刷区重叠了"，便于判断是不是摆错位置。
##
## ★★ 2026-10-03 用户实机报错修复：**这里绝不能用 `push_warning`**。
##   本项目注册了 `Logger` 子类（`game_error_capture.gd`）拦截引擎输出，
##   而 Godot 的 `push_warning` 与 `push_error` **走同一条 `_log_error` 通道**
##   （引擎不区分二者，`_log_message` 那个 error 布尔只覆盖 print/printerr）
##   → 结果是一条"完全正常、游戏照常运行"的作者提示，被当成错误弹出报错界面并暂停游戏。
##   判据沿用 MEMORY 铁律：**「预期情况别 printerr」——同理，预期情况也别 push_warning。**
##   凡是"有兜底/属正常状态"的信息一律用 `print`（控制台可见、不触发报错捕获）。
func _warn_points_in_no_spawn(points: Array) -> void:
	if points.is_empty():
		return
	## ⚠ 必须先确认自己在场景树里：`get_node_or_null("/root/Director")` 用绝对路径，
	## 而**未入树的节点**调它会直接抛 `Can't use get_node() with absolute paths from
	## outside the active scene tree`（用例里"不入树实例化机器"的场景必踩，也会被
	## 报错捕获记进日志）。这里只是作者提示，跳过即可。
	if not is_inside_tree():
		return
	var director: Node = get_node_or_null("/root/Director")
	if director == null or not director.has_method("_is_no_spawn"):
		return
	var overlapped: int = 0
	for entry: Variant in points:
		if bool(director.call("_is_no_spawn", spawn_entry_pos(entry))):
			overlapped += 1
	if overlapped > 0:
		print("[HoldoutMachine] 提示：固定刷怪点有 %d/%d 个落在作者禁刷层（NoSpawn）内 —— 按「显式点位优先」仍会照常使用；若本意是不要这个点，请把该节点 enabled 关掉"
			% [overlapped, points.size()])


func _collect_spawn_points_recursive(node: Node, out: Array) -> void:
	for child: Node in node.get_children():
		if _is_spawn_point(child) and bool(child.get("enabled")):
			out.append({
				"pos": (child as Node2D).global_position,
				## 该点位是否"画面内也照常刷"（2026-10-03 用户需求）。
				"allow_in_view": bool(child.get("allow_in_view")),
				## 出生演出（2026-10-22 用户需求）：空 Dictionary = 不演出，下游据此跳过。
				"entry": _spawn_entry_performance(child),
			})
		_collect_spawn_points_recursive(child, out)


## 刷怪点的「出生演出」配置 → 事件配置里的 `entry` 字段。
## 落点走 `HoldoutSpawnPoint.entry_target_global()`（与编辑器预览同源）。
## 返回空 Dictionary = 该点不演出（`entry_mode == NONE`）。
## ⚠ 这里**只做数据搬运**，落点的可站性校验与播放都在 Director 侧（那里才有物理探针）。
static func _spawn_entry_performance(node: Node) -> Dictionary:
	var mode: int = int(node.get("entry_mode"))
	if mode == 0:
		return {}
	var point: Node2D = node as Node2D
	var target: Vector2 = point.global_position
	if node.has_method("entry_target_global"):
		target = node.call("entry_target_global")
	return {
		"mode": mode,
		"to": target,
		"duration": float(node.get("entry_duration")),
		"arc_height": float(node.get("entry_arc_height")),
		"land_hold": float(node.get("entry_land_hold")),
		"sound": node.get("entry_sound"),
		"land_sound": node.get("entry_land_sound"),
	}


func _is_spawn_point(node: Node) -> bool:
	if not (node is Node2D):
		return false
	var script: Script = node.get_script()
	if script == null:
		return false
	return script == HOLDOUT_SPAWN_POINT \
		or String(script.resource_path).ends_with("holdout_spawn_point.gd")


# ═══════════════════════════════════════
# 倒计时 HUD（承载于地图内 CombatHUD）
# ═══════════════════════════════════════
#
# 设计：倒计时 UI 不再自建 CanvasLayer，而是复用关卡内已存在的 CombatHUD 节点
# （见 combat_hud.gd 末尾的「防守战倒计时」区块）。好处：
#   - 自动继承 CombatHUD 的 layer(10) 与生命周期：换图时随地图内 CombatHUD 一起释放，
#     不会残留悬空 UI 层（满足「不会残留或重复叠加」）。
#   - 与 HP/TP/武器图标同属一个 CanvasLayer，层级与排版天然兼容（满足布局兼容要求）。
#   - 单机：机器直接驱动本地 CombatHUD；联机：Host 机器计算权威值并经 NetworkWorld
#     可靠广播到所有 Client，Client 用同一份 combat_hud.tscn（场景导出值一致）驱动外观。
#     倒计时外观不经过网络传输，位置/字号/颜色/背板全在 combat_hud.tscn 里直接编辑。

## 把当前阶段/剩余时间应用到本机 CombatHUD。Host 与 Client 共用此入口，幂等可重入。
## 不再传任何外观配置：倒计时的位置/字号/颜色/背板一律以 combat_hud.tscn 里
## HoldoutCountdown 节点的编辑器设置为准，所见即所得。
func _drive_local_hud(phase: int, remaining: float, total: float) -> void:
	var hud: CombatHud = CombatHud.find_in_scene(self)
	if not hud:
		return
	if phase <= 0:
		hud.hide_holdout()
		_local_hud_shown = false
		return
	if not _local_hud_shown:
		hud.show_holdout()
		_local_hud_shown = true
	hud.update_holdout(phase, remaining, total)


## Client 收到 NetworkWorld 的权威包后调用，驱动本机 HUD。
## token 用于丢弃旧场景残留的过期包；-1 为「本场已结束」哨兵，忽略之后任何迟到/重放的旧包。
func apply_remote_holdout_state(phase: int, remaining: float, total: float, token: int) -> void:
	# 结束哨兵：本次防守战已结束。若收到的是「全新 token 的合法新防守战」则放行并清除哨兵；
	# 残留的旧 token 包（仅极端网络延迟下可能出现）会被忽略，避免幽灵 HUD。
	if _net_token == -1:
		if token != -1:
			_net_token = 0  # 新一场防守战，重置哨兵
		else:
			return
	if _net_token != 0 and token != _net_token:
		return  # 旧场景残留包，忽略
	_net_token = token
	## ★Client 侧镜像进行态（2026-10-13 用户实测）：客户端启动权在 Host，`_active` 恒 false，
	## 但 label 需要「防守中…」。此处按权威 phase 镜像；PREPARE/ACTIVE 视为进行中。
	_remote_active = phase == Phase.PREPARE or phase == Phase.ACTIVE
	## 音效边沿同步（prepare_sound / alert_sound 只在 Host 本地播 → 客户端静默，
	## 用户实测「客户端开机器 alert_sound 不响」）。只在**首次进入该阶段**播一次，
	## 500ms 周期包不重放；进入新一场（phase 回到 IDLE/PREPARE）时重新武装。
	if phase == Phase.IDLE or phase == Phase.SETTLE:
		_remote_prepare_played = false
		_remote_alert_played = false
	if phase == Phase.PREPARE and not _remote_prepare_played:
		_remote_prepare_played = true
		if prepare_sound:
			Global.play_sfx_managed(prepare_sound, MAP_SCENE_QUERY.get_map_root(get_tree()))
	## ★预警提前（2026-10-28）：与 Host 同口径 —— PREPARE 剩余 <= alert_lead_time 就响。
	## 周期包 500ms 一次，2 秒窗口内必然落到一个包；ACTIVE 分支保留为兜底。
	if phase == Phase.PREPARE and not _remote_alert_played and remaining <= alert_lead_time:
		_remote_alert_played = true
		if alert_sound:
			Global.play_sfx_managed(alert_sound, MAP_SCENE_QUERY.get_map_root(get_tree()))
	if phase == Phase.ACTIVE and not _remote_alert_played:
		_remote_alert_played = true
		if alert_sound:
			Global.play_sfx_managed(alert_sound, MAP_SCENE_QUERY.get_map_root(get_tree()))
	_remote_phase = phase
	if phase <= 0:
		## ★结束哨兵：必须**记住是哪一场结束了**（2026-09-26）——
		## Host 的 _finish_holdout 先广播 IDLE（本行把 _net_token 置 -1）、
		## 紧接着广播 holdout_completed(同一 token)；两条可靠包**同序到达**，
		## 旧实现因为 `_net_token == -1` 而把完成广播判成"旧场景残留包"直接丢弃 →
		## 客户端既不隐藏也不显示那些节点（用户实测必现，不是偶发）。
		_last_net_token = token
		_net_token = -1  # 结束哨兵：后续迟到包一律忽略，直到下一场 trigger 重置
	_drive_local_hud(phase, remaining, total)
	_drive_remote_holdout_music(phase)
	## ★label 也要随权威状态刷新（2026-10-13）：`_process` 每帧的 `_update_label()`
	## 依赖 `_remote_active`，此处置位后立即刷新一次，避免"站机器旁仍显示未启动"。
	_update_label()


## Client 防守战 BGM 驱动（A6，2026-09-18）：复用 holdout_state_sync 通道按
## phase 起停，不新增 RPC。ACTIVE 起播（500ms 周期包重复到达 → playing 幂等闸
## 防重头）；IDLE/SETTLE 停播（abort/完成都广播 IDLE；SETTLE 一并停防异常路径
## 残留幽灵 BGM）。中途加入的 Client 经 _accept_ready_peer 补发状态 → 自动起播。
## Boss BGM 优先级无需处理：Director.apply_network_music 在 Client 维护
## boss_music_changed 信号 → _on_boss_music_changed 的 stream_paused 照常工作。
func _drive_remote_holdout_music(phase: int) -> void:
	if phase == Phase.ACTIVE:
		## ⚠ `playing` 在 stream_paused = true 时返回 **false**（Godot 4.6 实测）。
		## 旧判据只查 playing → Boss BGM 挂起期间，500ms 周期包每来一次就把防守战 BGM
		## 拆了重播（play() 会复位暂停位、紧接着又被闸门挂起）→ 每半秒漏出一小段
		## ラッシュ１ 叠在 Boss BGM 上，正是用户实测的「多人下两首 BGM 同时播放」。
		## 判据改为「正在播 **或** 已挂起」= 这一场已经起过，不再重播；同时重新上闸。
		var started: bool = _music_player != null and is_instance_valid(_music_player) \
				and (_music_player.playing or _music_player.stream_paused)
		if started:
			_sync_holdout_music_gate()
			return  ## 幂等：周期包重复到达不重头播
		_play_holdout_music()
	elif phase == Phase.IDLE or phase == Phase.SETTLE:
		_stop_holdout_music()
	# PREPARE 不动：BGM 不在预备阶段播（用户 2026-09-13 定稿）。


## Client 收到防守战完成广播后执行本地完成事件（节点显隐等；传送点仅 Host 创建）。
## token 校验放行三种情况：①尚未开始（_net_token==0，中途加入/补发）
## ②就是当前这一场 ③当前这场已置结束哨兵（-1）但 token 与 **记录下的结束场次** 一致。
func apply_remote_completion(token: int) -> void:
	if token == 0:
		return
	var acceptable: bool = (_net_token == 0) or (token == _net_token) \
		or (_net_token == -1 and token == _last_net_token)
	if not acceptable:
		return
	## 与权威端保持一致：客户端也把本场标记为已结束（否则还能再"完成"一次、
	## 提示文字/标签状态与权威端不一致）。
	_active = false
	_remote_active = false
	_completed = true
	_local_hud_shown = false
	## 结束音效也两端同源（与外观/节点显隐一样）：客户端听到的完成音效由本路径负责。
	## ⚠ 幂等：Host 若因本地回环也走到这里，`_finish_holdout` 已经响过 → 不叠响。
	_play_finish_sound_once()
	_run_completion_events()
	## ★两端同源（2026-10-27）：Client 也要发 holdout_finished —— 场景物件（移动节点等）
	## 靠它做本地表现；没有这条，多人下只有 Host 那边的物件会动。
	_emit_finished_once()
	print("[HoldoutMachine] 完成事件已在本端执行（client=%s token=%d）" % [
		str(_is_network_client()), token])


## 联网时把权威状态交给 NetworkWorld 广播；单机无 NetworkWorld 时为空操作，
## 本地 HUD 仍由 _drive_local_hud 直接驱动（现有单机行为不变）。
func _broadcast_state(phase: int, remaining: float, total: float, force: bool = false) -> void:
	var world: Node = _find_network_world()
	if world and world.has_method("broadcast_holdout_state"):
		world.broadcast_holdout_state(phase, remaining, total, _net_token, force)


func _broadcast_completion() -> void:
	var world: Node = _find_network_world()
	if world and world.has_method("broadcast_holdout_completed"):
		world.broadcast_holdout_completed(_net_token)


func _find_network_world() -> Node:
	var tree := get_tree()
	if not tree:
		return null
	var scene := MAP_SCENE_QUERY.get_map_root(tree)
	if not scene:
		return null
	return scene.find_child("NetworkWorld", true, false)


# ═══════════════════════════════════════
# 完成事件
# ═══════════════════════════════════════

func _run_completion_events() -> void:
	## 显隐节点支持延迟（2026-10-28 用户需求）：0 = 当帧执行（旧行为）。
	_schedule_visibility(hide_node_paths, false, hide_delay_seconds, "隐藏")
	_schedule_visibility(show_node_paths, true, show_delay_seconds, "显示")

	# 传送点仅在权威端（单机或 Host）创建；Client 没有节点复制框架，
	# 若也创建会产生重复实例，因此客户端跳过（节点显隐/回调仍会在 Client 上同步执行）。
	if not teleport_points.is_empty() and not _is_network_client():
		_create_teleport_points()

	if not notify_method.is_empty():
		for path: NodePath in notify_node_paths:
			var node: Node = _resolve_node(path)
			if node and node.has_method(notify_method):
				node.call(notify_method)
				print("[HoldoutMachine] 完成事件：调用 %s.%s()" % [node.name, notify_method])
			elif node:
				push_warning("[HoldoutMachine] 节点 %s 没有方法 %s" % [node.name, notify_method])

	if hide_self_on_complete:
		_set_node_shown(self, false)


## 按延迟调度一组节点的显隐。延迟 0 → 当帧执行；> 0 → 挂一次性 Timer 子节点。
## 用子 Timer 而不是 SceneTree.create_timer：机器随场景释放时计时一并消失，
## 不会在已释放的节点上回调。
func _schedule_visibility(paths: Array[NodePath], shown: bool, delay: float, verb: String) -> void:
	if paths.is_empty():
		return
	if delay <= 0.0:
		_apply_visibility(paths, shown, verb)
		return
	var t := Timer.new()
	t.name = "VisibilityTimer_%d" % int(Time.get_ticks_msec())
	t.one_shot = true
	t.wait_time = delay
	add_child(t)
	t.timeout.connect(_apply_visibility.bind(paths, shown, verb))
	t.timeout.connect(t.queue_free)
	t.start()


## 真正执行显隐（延迟到点 / 无延迟时直接调用）。
func _apply_visibility(paths: Array[NodePath], shown: bool, verb: String) -> void:
	for path: NodePath in paths:
		var node: Node = _resolve_node(path)
		if node:
			_set_node_shown(node, shown)
			print("[HoldoutMachine] 完成事件：%s节点 %s" % [verb, node.name])
		elif not path.is_empty():
			push_warning("[HoldoutMachine] 完成事件找不到要%s的节点: %s" % [verb, path])


## 三级解析，尽量让 Inspector 里填的路径都能命中：
##   1) 相对本机器（如 "../大门"）
##   2) 相对场景根（如 "GroundLayer/大门"）
##   3) 兜底：取路径最后一段当节点名，在整棵场景树里递归查找
##      —— 兼容"在预制体上填了路径、实例化后路径失效"或只填了节点名的情况。
func _resolve_node(path: NodePath) -> Node:
	if path.is_empty():
		return null

	var node: Node = get_node_or_null(path)
	if node:
		return node

	var scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree()) if get_tree() else null
	if scene:
		node = scene.get_node_or_null(path)
		if node:
			return node

	var leaf := _leaf_node_name(String(path))
	if leaf.is_empty():
		return null
	if scene:
		node = scene.find_child(leaf, true, false)
		if node:
			return node
	# 当前场景里没有（例如路径指向的是机器自身所在分支之外），再退回机器子树
	return find_child(leaf, true, false)


## 取 NodePath 的最后一段作为节点名："../GroundLayer/大门" → "大门"
func _leaf_node_name(raw_path: String) -> String:
	var parts: PackedStringArray = raw_path.split("/", false)
	return parts[parts.size() - 1] if not parts.is_empty() else ""


func _set_node_shown(node: Node, shown: bool) -> void:
	if node is CanvasItem:
		(node as CanvasItem).visible = shown
	elif node.has_method("set_visible"):
		node.call("set_visible", shown)
	else:
		# 根节点不是 CanvasItem（如 Node2D/StaticBody2D 包装层）时，显隐其子级画布项，
		# 否则"隐藏节点"后子精灵仍然可见（用户 2026-09-11 反馈的"改隐藏的节点还是没隐藏"）
		for child: Node in node.get_children():
			if child is CanvasItem:
				(child as CanvasItem).visible = shown

	if not disable_collision_on_hidden:
		return
	# 隐藏时同步关掉碰撞，否则「看不见但还挡路」
	_set_collision_enabled(node, shown)


## 递归开关碰撞。只动真正决定"挡不挡路"的属性：
## CollisionShape2D.disabled 与 TileMapLayer.collision_enabled。
## 刻意不改 process_mode / collision_layer —— 前者会把节点连脚本一起冻住，
## 后者需要额外保存原值才能还原，都不适合做通用完成事件。
func _set_collision_enabled(node: Node, enabled: bool) -> void:
	if node is CollisionShape2D:
		(node as CollisionShape2D).set_deferred("disabled", not enabled)
	elif node is CollisionPolygon2D:
		(node as CollisionPolygon2D).set_deferred("disabled", not enabled)
	elif node is TileMapLayer:
		(node as TileMapLayer).set_deferred("collision_enabled", enabled)
	for child: Node in node.get_children():
		_set_collision_enabled(child, enabled)


## 按 teleport_points 数组逐条生成传送点（一个条目 = 一个传送点）。
## 任一条目配置不全只跳过该条并告警，不影响其它条目。
func _create_teleport_points() -> void:
	for i: int in teleport_points.size():
		var cfg: HoldoutTeleportConfig = teleport_points[i]
		if not cfg or not cfg.enabled:
			continue
		_create_one_teleport_point(cfg, i)


func _create_one_teleport_point(cfg: HoldoutTeleportConfig, index: int) -> void:
	if cfg.target_scene.is_empty():
		push_warning("[HoldoutMachine] teleport_points[%d] 未设置 target_scene，跳过" % index)
		return
	if not ResourceLoader.exists(cfg.target_scene):
		printerr("[HoldoutMachine] teleport_points[%d] 传送目标场景不存在: %s" % [index, cfg.target_scene])
		return

	var tp: TeleportPoint = TELEPORT_POINT_SCRIPT.new()
	tp.name = "%s_TeleportPoint%d" % [event_name, index]
	tp.target_scene = cfg.target_scene
	tp.target_arrival_id = cfg.target_arrival_id
	tp.use_target_arrival_position = cfg.use_target_arrival_position
	tp.target_arrival_position = cfg.target_arrival_position
	tp.walk_texture = cfg.walk_texture if cfg.walk_texture else walk_texture
	tp.walk_char_index = cfg.walk_char_index
	tp.walk_direction = cfg.walk_direction
	tp.interact_label = cfg.interact_label
	tp.interact_range = cfg.interact_range
	tp.capture_checkpoint = cfg.capture_checkpoint
	tp.animated = cfg.animated
	## 朝向动画（2026-10-27）：与机器自身 / TeleportPoint 的「朝向动画」组同口径。
	tp.facing_frames = cfg.facing_frames
	tp.facing_duration = cfg.facing_duration
	tp.facing_animated = cfg.facing_animated

	# 位置：优先用 marker 节点，其次用相对机器的偏移
	var marker: Node = _resolve_node(cfg.marker_path)
	var spawn_pos: Vector2 = global_position + cfg.offset
	if marker and marker is Node2D:
		spawn_pos = (marker as Node2D).global_position

	# 与机器同父级 → 继承同一图层的 z 排序
	var parent: Node = get_parent()
	if not parent:
		parent = MAP_SCENE_QUERY.get_map_root(get_tree())
	parent.add_child(tp)
	tp.global_position = spawn_pos
	# start_hidden 必须在 add_child 之后设置，否则会被 _ready 之后的状态覆盖
	if cfg.start_hidden:
		tp.visible = false
	print("[HoldoutMachine] 完成事件：已添加传送点[%d] → %s @ (%d, %d)%s" % [
		index, cfg.target_scene, int(spawn_pos.x), int(spawn_pos.y),
		"（初始隐藏）" if cfg.start_hidden else ""
	])


# ═══════════════════════════════════════
# 音乐
# ═══════════════════════════════════════

## 防守战开始时播放专属 BGM。与 safehouse_arrival_music / chapter_summary 同款做法：
## 懒建一个 AudioStreamPlayer 挂在本机下，走 "Music" 总线（音量受游戏内音乐音量控制）。
func _play_holdout_music() -> void:
	if not holdout_music:
		return
	if not _music_player:
		_music_player = AudioStreamPlayer.new()
		_music_player.name = "HoldoutMusicPlayer"
		_music_player.bus = &"Music"
		add_child(_music_player)
		# 曲子播完自动重头播：防守战时长通常大于单曲长度
		if holdout_music_loop:
			_music_player.finished.connect(_on_holdout_music_finished)
	_music_player.stop()
	_music_player.stream = holdout_music
	_music_player.volume_db = holdout_music_volume_db
	_music_player.play()
	# play() 会复位 stream_paused → 必须按当前 Boss BGM 状态重新上闸（见 _boss_music_playing）
	_sync_holdout_music_gate()


func _on_holdout_music_finished() -> void:
	# 只有防守战仍在进行（或刚结束但允许续播）时才重播；结束时会先 stop()，
	# 这里再判断一次避免在结算/结束后又把它拉起来。
	if _music_player and _music_player.playing:
		return
	if _active and _music_player:
		_music_player.play()
		# 循环重播同样会复位暂停位 → 重新上闸，否则 Boss BGM 期间会两首叠加
		_sync_holdout_music_gate()


## 防守战结束 / 中止时停止专属 BGM。
func _stop_holdout_music() -> void:
	if not stop_music_on_finish:
		return
	if _music_player and (_music_player.playing or _music_player.stream):
		_music_player.stop()
		print("[HoldoutMachine] 防守战 BGM 已停止")


func _exit_tree() -> void:
	# 防守战进行中机器被移除（如切图/卸载）：主动中止并隐藏本机 HUD，
	# 避免倒计时 UI 残留在已释放的 CombatHUD 之外或重复叠加。
	if _active:
		abort()
	_stop_holdout_music()
