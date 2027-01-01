class_name WeaponData extends ItemData

const SHOWDOWN_CONFIG := preload("res://script/showdown_config.gd")

## ── 架构定位 ──
## 系统：武器数据 ｜ 层：数据（Resource）
## 联机：ID/路径白名单，禁止远端传 Resource
## 职责：武器配置：伤害/射速/射程、主副槽位、开火模式、装填模式、举枪/攻击/装填/后坐力动画序列、
##       近战第二击（两连击）、枪声惊动范围。
## 依赖：继承 ItemData；被 BulletData 列表与玩家武器状态读取

## 武器数据 — 继承 ItemData，增加战斗属性和武器动画

enum WeaponSlot { PRIMARY, SECONDARY }  ## PRIMARY=主武器, SECONDARY=副武器
enum ReloadMode { NORMAL = 0, SHOTGUN = 1 }  ## NORMAL=普通装填（一次装满）, SHOTGUN=霰弹枪装填（逐发装填）
enum FireMode { TAP = 0, HOLD = 1 }  ## TAP=点按（按一次打一发）, HOLD=按住连发（自动步枪/冲锋枪）

## 属性（原作说明书 §4.5）：炎=持续燃烧掉血；雷=感电（攻击不能）；氷=冻结（受 1.5 倍伤）；酸=仅大伤害（抗性持有者最少，最泛用）。
## 武器/投掷物带属性时，命中敌人按其抗性表结算（enemy.gd 的 resist_*）。
enum Element { NONE = 0, FIRE = 1, LIGHTNING = 2, ICE = 3, ACID = 4 }


@export_group("战斗属性")
@export var attack_power: int = 10            ## 基础攻击力
@export var attack_speed: float = 1.0         ## 攻击速度倍率
## 开火时的镜头震动幅度（世界像素）。默认 0 = 不震动；只影响开火者本机画面。
@export_range(0.0, 18.0, 0.1) var screen_shake_amplitude: float = 0.0
@export var attack_range: float = 48.0        ## 攻击范围（像素）
## 无视背刺判定（2026-11-26）：命中敌人时不检查背面、不触发背刺翻倍与背刺成就。
## 用于喷雾 / 火焰 / 范围性这类「方向没有意义」的武器 —— 灭火器边走边喷时，
## 玩家朝向与敌人相对位置随时在变，不该被判定成背刺。
@export var ignore_backstab: bool = false
@export var weapon_sprite: Texture2D          ## 武器在地图上的精灵（攻击判定用）


## 每颗弹丸的非暴击基础伤害，按实际飞行路程线性衰减；关闭时完全沿用原伤害/暴击率。
## 覚醒等开火增伤仍在端点值之上相乘，暴击倍率/目标抗性/背刺继续走统一命中入口。
@export_group("距离衰减（伤害 / 暴击率）")
## 是否启用按飞行距离衰减伤害/暴击率（关闭时沿用固定伤害与固定暴击率）。
@export var distance_falloff_enabled: bool = false
## 衰减起点距离（像素）：弹丸飞行距离 ≤ 此值时按近端数值结算。
@export_range(0.0, 2000.0, 1.0) var falloff_near_distance: float = 0.0
## 衰减终点距离（像素）：飞行距离 ≥ 此值时按远端数值结算。
@export_range(0.0, 2000.0, 1.0) var falloff_far_distance: float = 160.0
## 近端（衰减起点内）的单发基础伤害。
@export_range(0.0, 10000.0, 1.0) var falloff_near_damage: float = 40.0
## 远端（衰减终点外）的单发基础伤害。
@export_range(0.0, 10000.0, 1.0) var falloff_far_damage: float = 30.0
## 近端的暴击率（百分比，0~100）。
@export_range(0.0, 100.0, 1.0) var falloff_near_critical_rate: float = 100.0
## 远端的暴击率（百分比，0~100）。
@export_range(0.0, 100.0, 1.0) var falloff_far_critical_rate: float = 20.0


@export_group("武器动画")
## 外观/被动查询键 —— 不是状态机节点名。
## 角色行走图字典 CharacterData.weapon_walk_textures / shove_walk_textures 按这个值匹配。
## 同类武器共用同一个键（如 4 把 Pistol 变种都是 "Pistol"）；外观不同的武器要给不同的值。
## 状态机路由请用 get_state_node_name()（远程恒 "Ranged" / 近战恒 "Melee"），与本项无关。
@export var weapon_state_name: String = ""
@export var weapon_walk_texture: Texture2D    ## 武器举起后的行走图精灵表
## 武器**攻击时**的行走图精灵表（布局与 weapon_walk_texture 相同：4 方向 × 4 角色格 × 3 帧）。
## **默认留空 = 攻击时继续用举起武器行走图**（零改动、旧数据完全不受影响）。
## 配置后：攻击与攻击后动画（`attack_char_sequence` / `melee_attack_char_sequence` /
## `post_attack_char_sequence` 里的 char_idx）都改在这张图上取；
## 举起 / 放下 / 装填 / 推击 仍在 weapon_walk_texture 上取。
## 角色侧 `CharacterData.weapon_attack_walk_textures` 优先于本字段（见 get_attack_walk_texture）。
@export var weapon_attack_walk_texture: Texture2D = null

## 武器举起/放下动画：角色索引序列
## 举起时正向播放，放下时反向播放
@export var weapon_raise_char_sequence: Array[int] = [1, 2]
## 武器举起/放下动画：每帧持续时间（秒），长度应与 weapon_raise_char_sequence 一致
@export var weapon_raise_frame_durations: Array[float] = [0.12, 0.12]
## 举起完成后的「就绪姿态」角色索引（精灵表上的 char_idx，第几组 3 帧姿态）。
## 站立 = 该格的中间帧；行走 = 在该格的 3 帧间踏步。
## **-1 = 沿用 weapon_raise_char_sequence 的最后一帧**（旧行为，默认）。
## 什么时候要单独设：举起动画末帧只是过渡动作，站稳后应换另一格时。
## ⚠ 索引按**实际使用的行走图**算：角色在 CharacterData.weapon_walk_textures
## 配了同名武器行走图时用角色的图（各角色格位可能不同），否则用 weapon_walk_texture。
@export var weapon_ready_char_index: int = -1
## 弹夹打空后的「待机姿态」角色索引（-1 = 不区分，沿用就绪格）。
## 例：RPG 只有 1 发，射完后筒身是空的 → 换另一格（本作 = 6）。
## 只对**远程武器且 magazine_capacity > 0** 生效；装填/换弹后自动回到普通就绪格。
## ⚠ 与 `weapon_ready_char_index` 同口径：索引按实际使用的行走图算。
@export var weapon_empty_char_index: int = -1


@export_group("武器类型")
@export var is_ranged: bool = true            ## true=远程, false=近战
@export var weapon_slot: WeaponSlot = WeaponSlot.PRIMARY  ## 主武器/副武器（决定装备到哪个槽位）
@export var critical_rate: float = 0.0        ## 暴击率（0-100，如 100=100% 爆头，50=50% 几率爆头）
@export var critical_damage: float = 2.0      ## 暴击伤害倍率（暴击时最终伤害 = 基础伤害 × 此值，黄色伤害数字）

@export_group("属性与耐久")
## 属性（原作 §4.5）：NONE/FIRE/LIGHTNING/ICE/ACID。命中敌人时按其抗性表附加状态：
## 炎→持续燃烧、雷→感电（攻击不能）、氷→冻结（受 1.5 倍）、酸→无附加（最泛用）。
## 酸与 Heat 攻击还会触发「削り」——削减玩家武器弹药/耐久。
@export var element: Element = Element.NONE
## 最大耐久（近战武器用）。0 = 无耐久概念（原作"无限耐久武器"，免疫削り）。
## 削り攻击命中持械玩家时，近战武器耐久 -削り量，归零武器损坏（卸下）。
@export var max_durability: float = 0.0


@export_group("攻击输入")
@export var fire_mode: int = FireMode.TAP     ## 攻击按键模式：TAP=点按, HOLD=按住连发
@export var post_press_wait_frames: int = 0   ## 按下后等待帧数（攻击完成后多少帧不检测按键。0=立即响应）


@export_group("音效")
@export var attack_sound: AudioStream = null    ## 攻击音效（远程/近战共用）
## 攻击音效的增益（dB）。0 = 原样，负值压低。
## 【为什么需要】音效素材来自不同来源、响度天生不齐：冲锋枪/步枪共用的
## `csol-m4a1_shoot1.ogg` 实测峰值 **+5.3dB（已削顶）**、RMS −6.9dB，比手枪（−16.4）
## 和霰弹枪（−14.3）高 6~10dB → 一开火就把别的音效盖住（2026-11-04 用户实测）。
## 用本字段逐条配平，不去改音频文件本身。
@export_range(-24.0, 6.0, 0.5) var attack_sound_volume_db: float = 0.0
## 空弹音效：弹夹为空**且没有备弹可装**时扣扳机播放（2026-09-30 用户指定默认值；
## 有备弹的情况现在会**自动换弹**，不再空放）。tres 可逐武器覆盖。
@export var empty_fire_sound: AudioStream = preload("res://sound/リロード.ogg")
@export var raise_sound: AudioStream = null      ## 举起武器音效
@export var lower_sound: AudioStream = null      ## 放下武器音效
@export var hit_sound: AudioStream = null        ## 击中目标音效（子弹/近战命中时播放）
@export var gunshot_range: float = 500.0         ## 枪声传播范围（像素）。0=静音武器（近战），>0=开火时范围内敌人会被惊动
## 推击**动作**音效（挥空也响）。默认「回避2」（2026-11-04 用户指定）。
## 推击是空手/枪托都能做的动作，因此**不按武器区分**，所有武器共用一个默认值；tres 可逐个覆盖。
@export var shove_sound: AudioStream = preload("res://sound/回避2.ogg")
## 推击**推中敌人**时的击中音（挥空不响）。默认「打撃3」（2026-11-04 用户指定）。
## 与上面的 `shove_sound` 分工：那是起手/挥击声，这条只有真正命中了才播。
@export var shove_hit_sound: AudioStream = preload("res://sound/(効果音)打撃3.ogg")


@export_group("装填/装弹")
@export var reload_mode: int = ReloadMode.NORMAL  ## 装填模式：NORMAL=一次装满, SHOTGUN=逐发装填

## --- 普通装填（NORMAL 模式）---
@export var reload_char_sequence: Array[int] = []        ## 装填动画帧序列（空=使用默认 [3, 4, 3, 2]）
@export var reload_frame_durations: Array[float] = []    ## 装填动画每帧时长（空=默认 0.1s）
@export var reload_sound: AudioStream = preload("res://sound/チャキッ.ogg")  ## 装填音效（2026-09-17 用户指定默认；tres 可逐武器覆盖）

## --- 霰弹枪装填（SHOTGUN 模式）---
@export var shotgun_reload_loop_char_sequence: Array[int] = []     ## 单发装填循环帧序列
@export var shotgun_reload_loop_frame_durations: Array[float] = [] ## 循环每帧时长
@export var shotgun_reload_loop_sound: AudioStream = null           ## 单发装填音效
@export var shotgun_reload_end_char_sequence: Array[int] = []      ## 装填结束帧序列（上膛动作）
@export var shotgun_reload_end_frame_durations: Array[float] = []  ## 结束帧每帧时长
@export var shotgun_reload_end_sound: AudioStream = null            ## 装填结束音效（上膛声）

## --- 共用 ---
@export var reload_wait_duration: float = 0.3            ## 装填完成后等待时长（秒）

## 从地图/随机掉落物初次拾取本武器时给予的备弹数量（对应 ammo_item_id 的弹药）。
## 0 = 不给备弹。掉落物上转移来的旧武器备弹（weapon_pickup.pickup_reserve_ammo）优先于本值。
@export var initial_reserve_ammo: int = 0


@export_group("攻击后动画")
## 攻击动画播放完毕后、切回举起状态前的过渡动画帧序列。空则无攻击后动画。
@export var post_attack_char_sequence: Array[int] = []
## 攻击后动画每帧持续时间（秒），空则默认 0.1s
@export var post_attack_frame_durations: Array[float] = []
## 攻击后动画音效
@export var post_attack_sound: AudioStream = null


@export_group("动画特效")
## 向下攻击特效场景（FaceDir.DOWN=0），拖入 anim/ 目录下的 .tscn 文件
@export var attack_effect_anim_down: PackedScene = null
## 向左攻击特效场景（FaceDir.LEFT=1）
@export var attack_effect_anim_left: PackedScene = null
## 向右攻击特效场景（FaceDir.RIGHT=2）
@export var attack_effect_anim_right: PackedScene = null
## 向上攻击特效场景（FaceDir.UP=3）
@export var attack_effect_anim_up: PackedScene = null
## 攻击特效是否跟随角色实体移动（开启后特效每帧跟随角色位置）
@export var attack_effect_follow: bool = false
## 攻击特效位置偏移覆盖（非零时替换 .tscn 内置的 position_offset）
@export var attack_effect_offset_override: Vector2 = Vector2.ZERO
## 击中目标时的特效场景，拖入 anim/ 目录下的 .tscn 文件
@export var hit_effect_anim: PackedScene = null
## 命中特效是否跟随目标实体移动（开启后特效每帧跟随目标位置）
@export var hit_effect_follow: bool = false
## 命中特效位置偏移覆盖（非零时替换 .tscn 内置的 position_offset）
@export var hit_effect_offset_override: Vector2 = Vector2.ZERO

@export_group("武器单体动作图（人物与武器分开显示）")
## 4 方向 × 3 帧的「武器单独攻击动作图」。
## 布局：**3 列 = 前摇 / 挥动(带残影) / 后摇**，**4 行 = 下 / 左 / 右 / 上**（与 FaceDir 同序）。
## `art/WeaponAttack/<武器>/<武器>_attack1.png` 就是按这个布局生成的；`_attack2.png` 是第二段连招。
## **留空 = 不显示单独武器**，只靠角色行走图表现（= 旧行为，零改动）。
@export var melee_weapon_sprite: Texture2D = null
## 攻击序列步号 → 动作图列号（0=前摇 / 1=挥动 / 2=后摇）。
## **键 = `melee_attack_char_sequence` 的下标**（第 1 步 = 0），**值 = 动作图用第几列**。
## 例：`{1: 0, 2: 1, 3: 2}` = 动作图第 1/2/3 帧分别落在角色攻击的第 2/3/4 步；
## 没列出的步号（如第 1 步）就不显示武器。
## 字典为空 → 自动按步序推：第 1 步=前摇、最后 1 步=后摇、中间都算挥动。
@export var melee_weapon_sprite_seq_cols: Dictionary = {}
## 动作图相对角色格中心的偏移（像素）。键 = CharacterData.character_id
## （留空回退 tres 文件名），值 = WeaponEffectOffsets（四方向 Vector2）。
## 留空字典 = 全零，即动作图画布中心对齐角色格中心。
## ⚠ 这是**角色基线**：同一个角色所有攻击步号共用。要让每一帧（前摇/挥动/后摇）各偏一点，
## 用下面的 `melee_weapon_sprite_step_offsets`（命中时优先于本表）。
@export var melee_weapon_sprite_offsets: Dictionary = {}
## 动作图偏移「按攻击步号」单独覆盖。键 = `<角色id>:<步号>`（步号从 0 起），
## 也支持 `*:<步号>` 表示所有角色共用这一步的偏移；值 = WeaponEffectOffsets（四方向 Vector2）。
## 命中优先级：`角色:步号` → `*:步号` → `melee_weapon_sprite_offsets[角色]` → 零。
## 为什么需要：动作图的画布是固定大小的，但**每一列（前摇/挥动/后摇）武器的位置不同**，
## 用同一个偏移会让某几帧明显错位（2026-10-23 用户实测：防火斧挥动帧偏移与后摇差很多）。
@export var melee_weapon_sprite_step_offsets: Dictionary = {}
## 朝上（背对镜头）时把动作图画在人物**身后**。
## **默认关（2026-10-24 用户口径）**：朝上时也要画在人物上方 —— 动作图是「举起来挥」的
## 独立武器，压在身体下面会被挡掉半截，反而看不出挥砍。只有确实想表现「武器收在身前被身体遮住」
## 的武器才打开。
@export var melee_weapon_sprite_behind_on_up: bool = false
## 强制在「专用近战身体」上也叠动作图。
## 默认关：**只有行走图文件名带「近战 / 近接」的通用近战身体才会自动叠**。
## 原因（2026-10-23 用户口径）：专用身体（のび太セットナイフ / ジャイアンセット金属バット…）
## 的**攻击帧本身自带武器**，再叠一层就成两把武器；而通用近战身体往往只有举起帧带武器、
## 攻击帧是空手（`のび太セット近战1.png` 实测 idx3/4/5/2 全是空手）→ 正好由动作图补。
@export var melee_weapon_sprite_force: bool = false


## 行走图是不是「通用近战身体」（文件名带 近战 / 近接）—— 只有这类才需要叠动作图。
## 这是**数据侧的口径检查**，渲染层拿它当默认开关（`melee_weapon_sprite_force` 可强制打开）。
func is_generic_melee_body(tex: Texture2D) -> bool:
	if tex == null or tex.resource_path.is_empty():
		return false
	var n: String = tex.resource_path.get_file()
	return n.contains("近战") or n.contains("近接")


## 该武器是否配了单独的动作图（`second=true` 看第二击那张，空则沿用第一击的）。
func has_melee_weapon_sprite(second: bool = false) -> bool:
	return get_melee_weapon_sprite(second) != null or get_melee_weapon_sprite(second, true) != null


## 当前该用哪张动作图：第二击配了专用图就用它，否则一律回退第一击那张。
## charged=true 时（咲夜イクシード蓄力中）优先用「炎强化版」动作图，未配置则回退普通图。
func get_melee_weapon_sprite(second: bool = false, charged: bool = false) -> Texture2D:
	if charged:
		if second and melee_weapon_sprite_charged_attack2 != null:
			return melee_weapon_sprite_charged_attack2
		if not second and melee_weapon_sprite_charged != null:
			return melee_weapon_sprite_charged
	if second and melee_weapon_sprite_attack2 != null:
		return melee_weapon_sprite_attack2
	return melee_weapon_sprite


## 攻击序列步号 → 动作图列号；**-1 = 这一步不显示武器**。
## `seq_idx` 是攻击序列的下标（第 1 步 = 0），不是 char_idx ——
## 同一个 char_idx 在序列里出现多次时，按步号才能区分是前摇还是后摇。
## `second=true` 时步号按**第二击序列**算，列号表优先 `melee_weapon_sprite_attack2_seq_cols`
## （空则沿用第一击的表）。见 `melee_weapon_sprite_seq_cols` 的两种模式（显式表 / 按步序自动推）。
func get_melee_weapon_sprite_col(seq_idx: int, second: bool = false) -> int:
	if not has_melee_weapon_sprite(second) or seq_idx < 0:
		return -1
	var seq: Array[int] = get_melee_attack2_char_sequence() if second else get_melee_attack_char_sequence()
	if seq_idx >= seq.size():
		return -1
	var cols: Dictionary = melee_weapon_sprite_seq_cols
	if second and not melee_weapon_sprite_attack2_seq_cols.is_empty():
		cols = melee_weapon_sprite_attack2_seq_cols
	if not cols.is_empty():
		if not cols.has(seq_idx):
			return -1
		return clampi(int(cols[seq_idx]), 0, 2)
	if seq.size() <= 1:
		return 1
	if seq_idx == 0:
		return 0
	if seq_idx == seq.size() - 1:
		return 2
	return 1


## 取某角色在该武器下的动作图偏移（按朝向）。无条目 → Vector2.ZERO。
## `seq_idx` = 攻击序列的下标（第 1 步 = 0）；传 -1 表示「不看步号」，只取角色基线（旧行为）。
## `second=true` = 第二击（先查第二击步号表，缺条目再回退第一击的）。
## 与 `get_attack_effect_offset` 同构，只是没有武器级兜底（画布中心对齐已足够）。
func get_melee_weapon_sprite_offset(cd: CharacterData, facing: int,
		seq_idx: int = -1, second: bool = false) -> Vector2:
	if cd == null:
		return Vector2.ZERO
	return get_melee_weapon_sprite_offset_by_key(cd.get_character_key(), facing, seq_idx, second)


## 同上，但直接给角色键（编辑器用：拿到的是 character_id，不必先实例化 CharacterData）。
func get_melee_weapon_sprite_offset_by_key(char_key: String, facing: int,
		seq_idx: int = -1, second: bool = false) -> Vector2:
	var src: Dictionary = resolve_melee_weapon_sprite_offset(char_key, seq_idx, second)
	var offs: WeaponEffectOffsets = src.get("offs") as WeaponEffectOffsets
	if offs == null:
		return Vector2.ZERO
	return offs.get_offset(facing)


## 偏移来源：`step`（角色:步号） / `any`（*:步号） / `char`（角色基线） / `none`。
## 编辑器用它告诉用户「当前显示的值是从哪一层来的」。
func get_melee_weapon_sprite_offset_source(char_key: String, seq_idx: int,
		second: bool = false) -> String:
	return str(resolve_melee_weapon_sprite_offset(char_key, seq_idx, second).get("source", "none"))


## 解析命中的偏移条目。返回 {offs: WeaponEffectOffsets|null, source: String}。
## `second=true` 时优先级：第二击步号表 → 第一击步号表 → 角色基线。
func resolve_melee_weapon_sprite_offset(char_key: String, seq_idx: int,
		second: bool = false) -> Dictionary:
	if char_key.is_empty():
		return {"offs": null, "source": "none"}
	var step_dicts: Array[Dictionary] = []
	if second and not melee_weapon_sprite_attack2_step_offsets.is_empty():
		step_dicts.append(melee_weapon_sprite_attack2_step_offsets)
	if not melee_weapon_sprite_step_offsets.is_empty():
		step_dicts.append(melee_weapon_sprite_step_offsets)
	if seq_idx >= 0:
		var exact: String = "%s:%d" % [char_key, seq_idx]
		var wild: String = "*:%d" % seq_idx
		for d: Dictionary in step_dicts:
			if d.has(exact):
				return {"offs": d[exact] as WeaponEffectOffsets, "source": "step"}
			if d.has(wild):
				return {"offs": d[wild] as WeaponEffectOffsets, "source": "any"}
	if melee_weapon_sprite_offsets.has(char_key):
		return {
			"offs": melee_weapon_sprite_offsets[char_key] as WeaponEffectOffsets,
			"source": "char",
		}
	return {"offs": null, "source": "none"}


@export_group("子弹发射点（按角色 × 方向）")
## 每个角色的枪口额外偏移。键 = CharacterData.character_id（如 "nobita"；留空回退 tres 文件名），
## 值 = WeaponEffectOffsets（四方向 Vector2）。
## 最终生成点 = 角色位置 + 朝向 × BulletData.spawn_offset + 本偏移。
## **配置了条目的角色，其偏移替换 BulletData 的 offset_down/up/left/right**；
## 未配置的角色完全沿用旧行为（逐子弹的 offset_*），因此留空字典 = 无行为变化。
## 何时需要：同一把枪在不同角色手里，枪口像素位置不同（行走图各异），
## 贴脸射击时会有"子弹从身体里冒出来"的观感 —— 用本表按角色/朝向精修。
@export var bullet_spawn_offsets: Dictionary = {}


## 该角色是否配置了枪口偏移条目（键存在且值为 WeaponEffectOffsets）。
## 配置判定与「值是否为零」解耦：显式 (0,0) = 角色中心线，不再触发回退。
func has_bullet_spawn_offset(cd: CharacterData) -> bool:
	if cd == null or bullet_spawn_offsets.is_empty():
		return false
	var key: String = cd.get_character_key()
	if key.is_empty() or not bullet_spawn_offsets.has(key):
		return false
	return bullet_spawn_offsets[key] is WeaponEffectOffsets


## 取某角色在该武器下的枪口额外偏移（四方向）。
## 无条目 / 空键 / 值类型不对 → 返回 Vector2.ZERO，调用方回退 BulletData 的逐方向偏移。
## ⚠ 判定"是否配置"请用 has_bullet_spawn_offset（零值是合法配置，≠未配置）。
func get_bullet_spawn_offset(cd: CharacterData, facing: int) -> Vector2:
	if cd == null or bullet_spawn_offsets.is_empty():
		return Vector2.ZERO
	var key: String = cd.get_character_key()
	if key.is_empty() or not bullet_spawn_offsets.has(key):
		return Vector2.ZERO
	var offs: WeaponEffectOffsets = bullet_spawn_offsets[key] as WeaponEffectOffsets
	if offs == null:
		return Vector2.ZERO
	return offs.get_offset(facing)


@export_group("攻击特效位置（按角色 × 方向）")
## 每个角色的攻击特效额外偏移。键 = CharacterData.character_id（如 "nobita"；留空回退 tres 文件名），
## 值 = WeaponEffectOffsets（四方向 Vector2）。与 bullet_spawn_offsets 完全同构。
##
## **配置了条目的角色 → 该角色拿这把武器时的特效位置用本偏移**；未配置 → 回退
## attack_effect_offset_override（武器级兜底，默认 (0,0) = 特效 .tscn 内置位置）。
## 何时需要：同一把枪在不同角色手里，行走图枪口像素位置不同，攻击特效会偏。
##
## 2026-09-23 用户定稿：原先在 CharacterData.attack_effect_offsets（键为武器 state 名），
## 现全部迁到武器数据（键为角色 id），与子弹偏移统一「以后都在武器数据里设置」。
@export var attack_effect_offsets: Dictionary = {}


## 该角色是否配置了特效偏移条目（键存在且值为 WeaponEffectOffsets）。
## 判定与「值是否为零」解耦：显式 (0,0) = 无额外偏移，不再触发回退。
func has_attack_effect_offset(cd: CharacterData) -> bool:
	if cd == null or attack_effect_offsets.is_empty():
		return false
	var key: String = cd.get_character_key()
	if key.is_empty() or not attack_effect_offsets.has(key):
		return false
	return attack_effect_offsets[key] is WeaponEffectOffsets


## 取某角色在该武器下的攻击特效偏移（按朝向）。无条目 / 值类型不对 → 返回 fallback，
## 调用方传 attack_effect_offset_override（武器级兜底）。
func get_attack_effect_offset(cd: CharacterData, facing: int, fallback: Vector2 = Vector2.ZERO) -> Vector2:
	if cd == null or attack_effect_offsets.is_empty():
		return fallback
	var key: String = cd.get_character_key()
	if key.is_empty() or not attack_effect_offsets.has(key):
		return fallback
	var offs: WeaponEffectOffsets = attack_effect_offsets[key] as WeaponEffectOffsets
	if offs == null:
		return fallback
	return offs.get_offset(facing)


@export_group("双持交替开火（按角色）")
## 双持武器（咲夜双持冲锋枪等）轮流开火：连续射击时第 1 发用基础偏移、第 2 发用
## 第二把枪偏移（动画特效偏移 + 子弹枪口偏移各自独立），第 3 发回到第 1 发，如此循环。
## 开关 + 该角色在下面两张 alt 表里有条目才生效（单持角色/未配置武器完全不受影响）。
@export var alternate_shot_enabled: bool = false
## 第二发（另一把枪）的子弹枪口偏移。键 = 角色 id，值 = WeaponEffectOffsets（四方向）。
## 缺条目回退 `bullet_spawn_offsets`（再回退 BulletData 的逐方向 offset_*）。
@export var alt_bullet_spawn_offsets: Dictionary = {}
## 第二发（另一把枪）的攻击特效动画偏移。键 = 角色 id，值 = WeaponEffectOffsets（四方向）。
## 缺条目回退 `attack_effect_offsets`（再回退 `attack_effect_offset_override`）。
@export var alt_attack_effect_offsets: Dictionary = {}


## 该角色在这把武器上是否启用双持交替开火（开关 ON 且 alt 表里配置了该角色任一偏移）。
func has_alternate_shot(cd: CharacterData) -> bool:
	if not alternate_shot_enabled or cd == null:
		return false
	var key: String = cd.get_character_key()
	if key.is_empty():
		return false
	return alt_bullet_spawn_offsets.get(key) is WeaponEffectOffsets \
		or alt_attack_effect_offsets.get(key) is WeaponEffectOffsets


## 某发（phase：0=第一把枪，1=第二把枪）该角色是否有枪口偏移配置。
func has_shot_bullet_spawn_offset(cd: CharacterData, phase: int = 0) -> bool:
	if cd == null:
		return false
	if alternate_shot_enabled and (phase & 1) == 1:
		var alt: Variant = alt_bullet_spawn_offsets.get(cd.get_character_key())
		if alt is WeaponEffectOffsets:
			return true
	return has_bullet_spawn_offset(cd)


## 某发的子弹枪口偏移。第二发优先 alt 表，未配置回退基础表。
func get_shot_bullet_spawn_offset(cd: CharacterData, facing: int, phase: int = 0) -> Vector2:
	if cd != null and alternate_shot_enabled and (phase & 1) == 1:
		var alt: Variant = alt_bullet_spawn_offsets.get(cd.get_character_key())
		if alt is WeaponEffectOffsets:
			return (alt as WeaponEffectOffsets).get_offset(facing)
	return get_bullet_spawn_offset(cd, facing)


## 某发的攻击特效动画偏移。第二发优先 alt 表，未配置回退基础表 → fallback。
func get_shot_attack_effect_offset(cd: CharacterData, facing: int, fallback: Vector2 = Vector2.ZERO,
		phase: int = 0) -> Vector2:
	if cd != null and alternate_shot_enabled and (phase & 1) == 1:
		var alt: Variant = alt_attack_effect_offsets.get(cd.get_character_key())
		if alt is WeaponEffectOffsets:
			return (alt as WeaponEffectOffsets).get_offset(facing)
	return get_attack_effect_offset(cd, facing, fallback)


@export_group("远程攻击")
@export var magazine_capacity: int = 0        ## 弹夹容量（0=无需弹药/近战武器）
@export var ammo_item_id: String = ""         ## 对应弹药 ItemData.item_id
@export var ammo_is_infinite: bool = false     ## true=此武器的备弹无限；弹夹仍会耗尽，耗尽后仍需换弹
## 攻击动画：角色索引序列（在 weapon_walk_texture 上的 char_idx）
@export var attack_char_sequence: Array[int] = [3, 4, 3, 2]
## 攻击动画每帧持续时间（秒），长度应与 attack_char_sequence 一致
@export var attack_frame_durations: Array[float] = []
@export var fire_at_sequence_idx: int = 1     ## 在此序列索引发射子弹（远程）
## 每次攻击发射的子弹列表。每颗子弹可独立配置外观、弹道、角度/方向、偏移。
@export var bullet_list: Array[BulletData] = []


@export_group("硬直")
## 命中后敌人硬直时长（秒），无击退位移的原地冻结。0=无硬直
@export var hitstun_duration: float = 0.0


@export_group("近战攻击")
## 近战攻击动画：角色索引序列。为空则回退到 attack_char_sequence
@export var melee_attack_char_sequence: Array[int] = []
## 近战攻击动画每帧持续时间（秒）。为空则回退到 attack_frame_durations
@export var melee_attack_frame_durations: Array[float] = []
@export var melee_range_size: Vector2 = Vector2(48, 32)  ## 近战判定矩形（宽×高）
@export var melee_range_forward_offset: float = 24.0      ## 以角色方向为准的前方偏移量
## 在此序列索引处创建近战判定区域（数组 = 可配多个步号，每到一个列出的步触发一次判定；默认 [1]）。
@export var melee_hit_at_sequence_indices: Array[int] = [1]
## 判定矩形是否**随朝向旋转**（2026-10-26 用户需求，**默认开启**）。
## 开：`melee_range_size` 按「宽 = 侧向、高 = 纵深」解释，面朝左/右时宽高对调
##     （等价于矩形旋转 90°，与敌人攻击矩形 `_is_target_in_hit_rect` 的投影口径一致）；
## 关：矩形恒为轴对齐的正放尺寸（旧行为 —— 左右挥击时判定仍是横向长条，与挥击方向不符）。
## 第一击与第二击共用本开关，第二击只是尺寸来源不同（`melee_attack2_range_size`）。
@export var melee_range_follow_facing: bool = true


@export_group("近战第二击（两连击）")
## ★**默认关闭**（2026-10-26 用户口径）：不打开就永远是单段攻击，与旧版逐字段等价。
## 打开后：第一击的**后摇期间**（命中帧之后）再按一次确定键 → 后摇结束立刻接第二击；
## 没按就只有第一击。第二击打完回到举起就绪（不再接第三击）。
## 下面每一项都可以独立留空/留默认值 → 回退到上面「近战攻击」那一套。
@export var melee_attack2_enabled: bool = false
## 第二击动画：角色索引序列。空 → 回退 melee_attack_char_sequence
@export var melee_attack2_char_sequence: Array[int] = []
## 第二击动画每帧持续时间（秒）。空/条目不足 → 回退 melee_attack_frame_durations
@export var melee_attack2_frame_durations: Array[float] = []
## 第二击在哪些序列索引创建判定区域（数组，可多个）；留空 → 回退 melee_hit_at_sequence_indices
@export var melee_attack2_hit_at_sequence_indices: Array[int] = []
## 第二击判定矩形（宽×高）。任一分量 <= 0 → 回退 melee_range_size
@export var melee_attack2_range_size: Vector2 = Vector2.ZERO
## 第二击判定前方偏移（像素）。< 0 → 回退 melee_range_forward_offset
@export var melee_attack2_range_forward_offset: float = -1.0
## 第二击伤害倍率（乘在第一击伤害公式之后；1.0 = 与第一击相同）
@export var melee_attack2_damage_mult: float = 1.0
## 第二击专用的「武器单体动作图」（素材里的 `<武器>_attack2.png`）。
## 空 → 沿用 melee_weapon_sprite（第一击那张）。
@export var melee_weapon_sprite_attack2: Texture2D = null
## 第二击动作图：攻击步号 → 列号。空 → 回退 melee_weapon_sprite_seq_cols
@export var melee_weapon_sprite_attack2_seq_cols: Dictionary = {}
## 第二击动作图偏移「按攻击步号」覆盖：键 = `<角色id>:<步号>`，也支持 `*:<步号>`。
## 空/缺条目 → 回退 melee_weapon_sprite_step_offsets → 再回退 melee_weapon_sprite_offsets。
@export var melee_weapon_sprite_attack2_step_offsets: Dictionary = {}
## イクシード蓄力中（咲夜专属）的炎强化版武器动作图。留空 → 沿用普通动作图。
## 第一击用 `melee_weapon_sprite_charged`（赤姫炎_attack1），
## 第二击用 `melee_weapon_sprite_charged_attack2`（赤姫左炎_attack1）。
@export var melee_weapon_sprite_charged: Texture2D = null
## 第二击的炎强化版武器动作图（赤姫左炎_attack1）；留空沿用普通动作图。
@export var melee_weapon_sprite_charged_attack2: Texture2D = null


@export_group("专属近战连段（多段斩 / 数据驱动）")
## 逐段配置：伤害倍率、判定矩形（格）、前后摇、连段窗口、角色动作序列、斩击图集、音效、击退。
## 配了非空数组即启用「专属连段」：按确定键不再走通用 MeleeAttack，改由
## `player_sakuya_service.try_weapon_combo()` 按段执行（咲夜红后/赤姫三连斩、工坊同款角色）。
@export var melee_combo_stages: Array[MeleeComboStage] = []
## 按住攻击键（确定键）时，本段动作结束自动接下一段；松开则停在当前段（超时归 1 段）。
@export var melee_combo_hold_auto: bool = true
## 最后一段打完后，下一次是否回到第 1 段重新开始（而不是重复末段）。
@export var melee_combo_loop_to_first: bool = true
## イクシード/蓄力层数强化：有层数时本段伤害倍率。
@export var melee_combo_exceed_damage_mult: float = 1.5
## イクシード强化是否消耗 1 层蓄力（原作：普通红后消耗；觉醒赤姫只换炎图不消耗不加伤）。
@export var melee_combo_exceed_consumes_charge: bool = true
## イクシード层数 > 0 时是否使用各段的 `fx_fire_sheet` 炎图集。
@export var melee_combo_exceed_fire_fx: bool = true


@export_group("搓招连段（ショウダウン：工具「编辑 / 节奏预览」）")
## 搓招连段配置（前摇 / 段间隔 / 收招时长 / 半径 / 逐段伤害倍率 / 击退）；
## 留空 = 本武器不能搓招。输入：武器连段第 2 段结束前按推击键 → 第 2 段结束时发动本连段。
## 在物品编辑器本字段的「编辑 / 节奏预览」里微调，带时间轴与动作图集预览。
@export var showdown: SHOWDOWN_CONFIG = null


@export_group("近战推击")
## 推击动画：角色索引序列（在推击行走图上的 char_idx）
@export var shove_char_sequence: Array[int] = [0, 1, 1]
## 推击动画**每帧**持续时间（秒），长度与 `shove_char_sequence` 对应。
## 2026-11-04 用户需求：与「武器举起/放下动画」的每帧时长同款（`weapon_raise_frame_durations`），
## 前摇/推击/收势可以逐帧调快慢。默认 `[0.1, 0.05, 0.2]`（用户指定：抬手慢、推出快、收势更慢）。
## 空 / 条目不足时回退下面的 `shove_frame_duration`。
@export var shove_frame_durations: Array[float] = [0.1, 0.05, 0.2]
## 推击动画的**统一帧时长**（秒）：`shove_frame_durations` 覆盖不到的下标用它兜底。
## 保留这个字段是为了兼容旧数据与「自定义了更长帧序列但只想调一个数」的场景。
@export var shove_frame_duration: float = 0.05
## 推击行走图精灵表。空→回退 CharacterData.shove_walk_texture → 回退 weapon_walk_texture
@export var shove_walk_texture: Texture2D
## 推击判定矩形（宽×高）
@export var shove_range_size: Vector2 = Vector2(48, 32)
## 推击判定前方偏移量（以角色方向为准）
@export var shove_range_forward_offset: float = 24.0
## 在此序列索引创建推击判定区域
@export var shove_hit_at_sequence_idx: int = 1
## 推击击退力度（像素/秒，作为初始推力速度）
@export var shove_knockback_force: float = 300.0
## 推击击退/硬直时长（秒）
@export var shove_knockback_duration: float = 2.0
## 推击溅射半径（像素）。推中敌人时，此范围内的其他敌人也会被击退。0=仅命中目标
@export var shove_splash_radius: float = 64.0


func _init() -> void:
	item_type = ItemType.WEAPON


## 获取槽位键名（用于 PlayerState.equipment 字典查找）
func get_slot_key() -> String:
	return "primary" if weapon_slot == WeaponSlot.PRIMARY else "secondary"


## ── 状态机路由名（2026-10-08 武器状态统一）──
## 返回该武器应进入的**举起/就绪状态节点名**。远程统一走 "Ranged"，近战统一走 "Melee"。
##
## 【为什么与 weapon_state_name 分开】`weapon_state_name` 是**双重身份**：
##   ① 状态机路由（旧用途，本次改由本函数接管）；
##   ② 外观/被动查询键 —— `CharacterData.weapon_walk_textures` / `shove_walk_textures` 的字典键
##      （键就是 "Pistol"/"Knife"/"Sniper"…），以及 `Player.skip_post_attack()` 的特技判据
##      （"Knife" / "Smg"/"Shotgun"/"Magnum"）。
##   若把 weapon_state_name 本身改成 "Ranged"，②会全部失配（行走图查不到、かいりき/コマンドー 被动失效）。
##   因此**保留 weapon_state_name 原值不动**，路由改用本函数 —— 二者职责正交。
##
## 【收益】player.tscn 里每类武器从"一武器一节点"收敛为"远程一节点 + 近战一节点"；
##   新增武器只需配好 is_ranged，**不必再手建同名状态节点**（旧架构的扩展成本来源）。
func get_state_node_name() -> String:
	return "Ranged" if is_ranged else "Melee"


## 返回该武器应进入的**攻击状态节点名**（远程 "RangedAttack" / 近战 "MeleeAttack"）。
## 与 get_state_node_name 同源派生；旧架构里 ShotgunAttack/RifleAttack/SmgAttack/SniperAttack
## 是**不可达死节点**（发射方硬编码 "PistolAttack"），本次一并收敛。
func get_attack_state_node_name() -> String:
	return "RangedAttack" if is_ranged else "MeleeAttack"


## 获取武器基础伤害
func get_effective_damage() -> float:
	return float(attack_power)


func has_infinite_ammo() -> bool:
	return ammo_is_infinite


## 获取举起动画每帧持续时间（秒）
func get_raise_frame_duration(seq_idx: int) -> float:
	if weapon_raise_frame_durations.size() > seq_idx:
		return weapon_raise_frame_durations[seq_idx]
	return 0.12


## 获取攻击动画每帧持续时间（秒）
func get_attack_frame_duration(seq_idx: int) -> float:
	if attack_frame_durations.size() > seq_idx:
		return attack_frame_durations[seq_idx]
	return 0.1


## 获取举起动画的角色序列
func get_raise_char_sequence() -> Array[int]:
	if weapon_raise_char_sequence.size() > 0:
		return weapon_raise_char_sequence
	return [1, 2]


## 举起完成后的就绪姿态角色索引（站立与行走都用这一格）。
## `weapon_ready_char_index` >= 0 时直接用它；否则沿用举起序列的最后一帧（旧行为）。
## 【为什么要单独一格】有些武器举起动画只有 1 帧（如防火斧 [0]），
## 那一帧是"掏出武器"的过渡动作，站稳后应该换到持武器的姿态格。
func get_ready_char_index(empty: bool = false) -> int:
	if empty and weapon_empty_char_index >= 0:
		return weapon_empty_char_index
	if weapon_ready_char_index >= 0:
		return weapon_ready_char_index
	var seq: Array[int] = get_raise_char_sequence()
	if seq.is_empty():
		return 0
	return seq[seq.size() - 1]


## ── 武器攻击行走图（2026-10-26）──
## 攻击时该用哪张行走图：**角色专属攻击图 > 武器攻击图**；都没配 → null。
## 返回 null 时调用方必须回退「举起武器行走图」（= 旧行为）。
## 与「举起图」的取值口径同构（角色按 weapon_state_name 查，武器自带兜底），
## 只是多加了一层 weapon_attack_walk_texture。
func get_attack_walk_texture(cd: CharacterData) -> Texture2D:
	if cd != null:
		var t: Texture2D = cd.get_weapon_attack_walk_texture(weapon_state_name)
		if t != null:
			return t
	return weapon_attack_walk_texture


## 是否配了「攻击行走图」（角色侧或武器侧任一）。渲染层据此决定要不要换图。
func has_attack_walk_texture(cd: CharacterData) -> bool:
	return get_attack_walk_texture(cd) != null


## 根据朝向获取攻击特效场景
## facing: FaceDir 枚举值（DOWN=0, LEFT=1, RIGHT=2, UP=3）
func get_attack_effect_anim(facing: int) -> PackedScene:
	var dir_anims: Array[PackedScene] = [
		attack_effect_anim_down,
		attack_effect_anim_left,
		attack_effect_anim_right,
		attack_effect_anim_up,
	]
	if facing >= 0 and facing < dir_anims.size():
		return dir_anims[facing]
	return null


## 获取近战攻击动画的角色序列（优先近战字段，空则回退远程字段）
func get_melee_attack_char_sequence() -> Array[int]:
	if melee_attack_char_sequence.size() > 0:
		return melee_attack_char_sequence
	return attack_char_sequence


## 获取近战攻击动画每帧持续时间（优先近战字段，空则回退远程字段）
func get_melee_attack_frame_duration(seq_idx: int) -> float:
	if melee_attack_frame_durations.size() > seq_idx:
		return melee_attack_frame_durations[seq_idx]
	return get_attack_frame_duration(seq_idx)


# ═══════════════════════════════════════
# 近战第二击（两连击）—— 每项都可留空回退第一击
# ═══════════════════════════════════════

## 第二击是否可用。**唯一开关**：false = 完全是单段攻击（旧行为）。
func has_melee_attack2() -> bool:
	return melee_attack2_enabled


## 第二击动画角色序列（空 → 回退第一击）
func get_melee_attack2_char_sequence() -> Array[int]:
	if melee_attack2_char_sequence.size() > 0:
		return melee_attack2_char_sequence
	return get_melee_attack_char_sequence()


## 第二击每帧持续时间（条目不足 → 回退第一击的对应帧）
func get_melee_attack2_frame_duration(seq_idx: int) -> float:
	if melee_attack2_frame_durations.size() > seq_idx:
		return melee_attack2_frame_durations[seq_idx]
	return get_melee_attack_frame_duration(seq_idx)


## 这一段近战的命中步号数组（升序、去重、钳到序列内；至少 1 项）。
## `second=true` 时：第二击数组非空用它，空则回退第一击数组。
func get_melee_hit_indices(second: bool = false) -> Array[int]:
	var seq: Array[int] = get_melee_attack2_char_sequence() if second else get_melee_attack_char_sequence()
	var last: int = maxi(seq.size() - 1, 0)
	var src: Array[int] = melee_hit_at_sequence_indices
	if second and not melee_attack2_hit_at_sequence_indices.is_empty():
		src = melee_attack2_hit_at_sequence_indices
	var out: Array[int] = []
	for raw: int in src:
		var v: int = clampi(raw, 0, last)
		if not out.has(v):
			out.append(v)
	if out.is_empty():
		out.append(clampi(1, 0, last))
	out.sort()
	return out


## 第二击的命中步号数组（空表 → 回退第一击）。
func get_melee_attack2_hit_indices() -> Array[int]:
	return get_melee_hit_indices(true)


## 第二击的**首个**命中步号（兼容旧调用；完整命中帧请用 get_melee_attack2_hit_indices）。
func get_melee_attack2_hit_idx() -> int:
	var idxs: Array[int] = get_melee_hit_indices(true)
	return idxs[0] if not idxs.is_empty() else 0


## 第一击的**首个**命中步号（兼容旧调用）。
func get_melee_hit_idx() -> int:
	var idxs: Array[int] = get_melee_hit_indices(false)
	return idxs[0] if not idxs.is_empty() else 0


## 第二击判定矩形（任一分量 <= 0 → 回退第一击）
func get_melee_attack2_range_size() -> Vector2:
	if melee_attack2_range_size.x > 0.0 and melee_attack2_range_size.y > 0.0:
		return melee_attack2_range_size
	return melee_range_size


## 第二击判定前伸偏移（< 0 → 回退第一击）
func get_melee_attack2_range_forward_offset() -> float:
	if melee_attack2_range_forward_offset >= 0.0:
		return melee_attack2_range_forward_offset
	return melee_range_forward_offset


## ── 判定矩形随朝向旋转（2026-10-26）──
## 按朝向取近战判定框尺寸（宽×高）。`facing` 用 FaceDir：0=下 1=左 2=右 3=上。
## 开启 `melee_range_follow_facing` 时，左/右把宽高对调 —— 等价于把矩形旋转 90°，
## 也就是「矩形也跟着挥击方向转向」。上下不需要转（本来就是正放）。
## ⚠ 物理查询 / 调试框 / 编辑器区域预览都必须走本函数，否则显示与实判会不一致。
func get_melee_range_size_for_facing(facing: int, second: bool = false) -> Vector2:
	var s: Vector2 = get_melee_attack2_range_size() if second else melee_range_size
	if melee_range_follow_facing and (facing == 1 or facing == 2):
		return Vector2(s.y, s.x)
	return s


## 第二击伤害倍率（< 0 视为 0：允许配成纯击退的 0 伤害，但要防止负伤害回血）
func get_melee_attack2_damage_mult() -> float:
	return maxf(0.0, melee_attack2_damage_mult)


## 某一段近战的完整时长（秒）：攻击序列 + （可选）攻击后动画。
## `second` = 第二击；`include_post_attack` 供联机侧计算「连击窗口/冷却」用。
func get_melee_attack_total_duration(second: bool, include_post_attack: bool = true) -> float:
	var seq: Array[int] = get_melee_attack2_char_sequence() if second else get_melee_attack_char_sequence()
	var total: float = 0.0
	for i: int in range(seq.size()):
		total += get_melee_attack2_frame_duration(i) if second else get_melee_attack_frame_duration(i)
	if include_post_attack:
		var post: Array[int] = get_post_attack_char_sequence()
		for i: int in range(post.size()):
			total += get_post_attack_frame_duration(i)
	return total


## 某一段近战「首个命中帧开始」的时间点（秒，从该段动画起算）。
func get_melee_hit_time(second: bool) -> float:
	var seq: Array[int] = get_melee_attack2_char_sequence() if second else get_melee_attack_char_sequence()
	var idxs: Array[int] = get_melee_hit_indices(second)
	var hit_idx: int = idxs[0] if not idxs.is_empty() else 0
	var t: float = 0.0
	for i: int in range(mini(hit_idx, seq.size())):
		t += get_melee_attack2_frame_duration(i) if second else get_melee_attack_frame_duration(i)
	return t


## 某一段近战「指定命中步」的开始时间点（秒，从该段动画起算）。
func get_melee_hit_time_at(second: bool, hit_idx: int) -> float:
	var seq: Array[int] = get_melee_attack2_char_sequence() if second else get_melee_attack_char_sequence()
	var t: float = 0.0
	for i: int in range(mini(hit_idx, seq.size())):
		t += get_melee_attack2_frame_duration(i) if second else get_melee_attack_frame_duration(i)
	return t


## 获取推击动画的角色序列
func get_shove_char_sequence() -> Array[int]:
	if shove_char_sequence.size() > 0:
		return shove_char_sequence
	return [3, 2]


## 获取推击动画**第 seq_idx 帧**的持续时间（秒）—— 与 `get_raise_frame_duration()` 同构。
## 条目不足（自定义了更长的帧序列 / 旧数据没配数组）回退 `shove_frame_duration`。
func get_shove_frame_duration(seq_idx: int) -> float:
	if seq_idx >= 0 and shove_frame_durations.size() > seq_idx:
		return shove_frame_durations[seq_idx]
	return maxf(shove_frame_duration, 0.01)


## 推击整段动画时长（秒）。Host 的「战斗忙」窗口按它封顶 —— 与逐帧播放保持一致。
func get_shove_total_duration() -> float:
	var total: float = 0.0
	for index: int in range(get_shove_char_sequence().size()):
		total += get_shove_frame_duration(index)
	return total


## 推击**命中帧之前**的累计延迟（秒）= 前 `shove_hit_at_sequence_idx` 帧时长之和。
## Host 用它决定何时做命中查询（旧的「统一时长 × 索引」在逐帧时长下会算错）。
func get_shove_hit_delay() -> float:
	var total: float = 0.0
	var upto: int = clampi(shove_hit_at_sequence_idx, 0, get_shove_char_sequence().size())
	for index: int in range(upto):
		total += get_shove_frame_duration(index)
	return total


## 获取装填动画每帧持续时间（秒）
func get_reload_frame_duration(seq_idx: int) -> float:
	if reload_frame_durations.size() > seq_idx:
		return reload_frame_durations[seq_idx]
	return 0.1


## 获取霰弹枪装填循环每帧持续时间（秒）
func get_shotgun_loop_frame_duration(seq_idx: int) -> float:
	if shotgun_reload_loop_frame_durations.size() > seq_idx:
		return shotgun_reload_loop_frame_durations[seq_idx]
	return 0.1


## 获取霰弹枪装填结束每帧持续时间（秒）
func get_shotgun_end_frame_duration(seq_idx: int) -> float:
	if shotgun_reload_end_frame_durations.size() > seq_idx:
		return shotgun_reload_end_frame_durations[seq_idx]
	return 0.1


## 获取装填动画帧序列（NORMAL 模式，空则返回默认序列）
func get_reload_char_sequence() -> Array[int]:
	if reload_char_sequence.size() > 0:
		return reload_char_sequence
	return [3, 4, 3, 2]


## 获取霰弹枪装填循环帧序列（空则返回默认序列）
func get_shotgun_loop_char_sequence() -> Array[int]:
	if shotgun_reload_loop_char_sequence.size() > 0:
		return shotgun_reload_loop_char_sequence
	return [3, 4, 3, 2]


## 获取霰弹枪装填结束帧序列（空则返回默认序列）
func get_shotgun_end_char_sequence() -> Array[int]:
	if shotgun_reload_end_char_sequence.size() > 0:
		return shotgun_reload_end_char_sequence
	return [3, 4, 3, 2]


## 获取攻击后动画帧序列（空则跳过攻击后动画）
func get_post_attack_char_sequence() -> Array[int]:
	return post_attack_char_sequence


## 获取攻击后动画每帧持续时间（秒）
func get_post_attack_frame_duration(seq_idx: int) -> float:
	if post_attack_frame_durations.size() > seq_idx:
		return post_attack_frame_durations[seq_idx]
	return 0.1


## 是否配置了专属近战连段。
func has_melee_combo() -> bool:
	return not melee_combo_stages.is_empty()


func get_melee_combo_stage(index: int) -> MeleeComboStage:
	if index < 0 or index >= melee_combo_stages.size():
		return null
	return melee_combo_stages[index]
