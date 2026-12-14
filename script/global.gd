extends Node

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")
const MAP_KEY_QUERY = preload("res://script/map/map_key.gd")

## ── 架构定位 ──
## 系统：全局配置 ｜ 层：单例（autoload: Global）
## 联机：仅本机设置，不放权威事实
## 职责：跨场景共享的本机设置：调试开关、文字渲染默认值、色表缓存、音量总线、死亡演出参数、待生效到达点与检查点。
## 依赖：被几乎所有脚本读取；不反向依赖玩法实体

## 全局单例 — 跨场景共享的数据和开关
##
## 这里适合放本机设置、UI 缓存、战役选择和跨场景配置；不要把联机 HP、背包、伤害、敌人等
## 权威事实写在 Global。联机状态由 PlayerState + Players 保存，并由 Host 的 NetworkWorld/Net 写入。
##
## 【2026-10-08 拆分进展】字体职责已抽到 `script/font_service.gd`（本节保留转发门面）。
## 后续可按同样「服务类 + 转发门面」模式继续抽出音频 / 触摸布局 / checkpoint。
##
## ⚠ 服务类用 **preload 常量**引用，不用 class_name（本项目 class_name 不进全局类缓存，
##   跨文件按名字引用会在 headless / 导出时报 Parse Error —— 见 MEMORY「class_name 不跨文件」）。
const FontService := preload("res://script/font_service.gd")
const AudioService := preload("res://script/audio_service.gd")
const TouchLayoutService := preload("res://script/touch_layout_service.gd")
## 模组引导（2026-12-09）：不新增 autoload，由本单例在 `_ready` 末尾惰性引导一次，
## 语义等价"启动期只初始化一次的节点"。无头工具（--script）自动跳过，见 mod_bootstrap。
const MOD_BOOTSTRAP := preload("res://script/mod/mod_bootstrap.gd")
# ═══════════════════════════════════════
# Debug 开关
# ═══════════════════════════════════════
## config.json 里的**用户意图**（编辑器里可开，会持久化到磁盘）。
var debug_requested: bool = true
## **有效值** = `debug_requested and OS.is_debug_build()`。
## ★2026-09-28 用户需求「打包时自动把 debug 功能关掉」：导出包（release）里恒为 false ——
## 抓图器 / 主机调试热键 / 跳转章节按钮 / TAB 可视化全部不生效，**无需手动改配置**。
## 编辑器与调试模板（headless 回归同理）仍尊重 config.json 的 `debug` 字段。
## 接线点：`_ready`（是否创建 DebugCapture/DebugHotkeys）、`_input`（TAB 可视化闸门）、
## `debug_host_hotkeys._can_jump()`（跳转章节按钮）。
var debug_enabled: bool = true:
	set(v):
		debug_enabled = v
		print("[Global] debug = %s" % v)

var debug_visuals: bool = false

# ═══════════════════════════════════════
# 设置（音量 / 固定朝向）
# ═══════════════════════════════════════
## ⚠ `music_volume` / `sfx_volume` 的定义已移到「音频总管理」节的**属性代理**处
## （真实值在 AudioService）—— 此处不可重复声明。
var facing_lock_mode: int = 0   ## 固定朝向模式: 0=切换式, 1=按住式
var menu_item_centered: bool = true  ## 标题菜单文字居中排列（设置里可开关，2026-09-14 用户要求默认居中）
## 物品获取 / 替换的交互方式（2026-10-26 用户需求）：false = **点一下**（默认），true = 按住。
## 影响三处：武器掉落物拾取与替换（功能键 D）、药品类掉落物拾取（功能键 D）、
## 已持有投掷物时的替换（确定键）。按住模式沿用 `hold_time`（默认 1.2s）+ 进度环。
var pickup_hold_mode: bool = false

## ── 智能按键提示（2026-10-28 用户需求）──
## 右下角「按 1 举枪 / Shift 放下 / Z 攻击 …」提示块是否显示。
## 默认：PC = 开；手机 = 关（屏幕小，且触摸层本身就把按键摆出来了）。
## config.json 里**没有**该键时按平台取默认；玩家在设置里改过就以配置为准。
var show_action_hints: bool = true

## ── 灯光 / 影子（2026-11-04 用户需求：手机端开灯时卡顿）──────────────────
## 四项都由 `NightOverlay` 每帧读取，改完立即生效（不用重开地图）。
##
## ① 灯光静态：true = 所有灯不再闪烁（火苗/坏灯管的明暗抖动全部停止）。
##    省的是每帧对每盏灯重掷目标值 + 写 `PointLight2D.energy`（32 盏 × 60fps 的常量开销），
##    顺带让画面更"稳"，对光敏感 / 手机发热的玩家更友好。
var light_static: bool = false
## ② 人物影子：整组角色拖影（`NightShadow` 剪影精灵 + 羽化着色器）的总开关。
##    这是夜景里**单帧最贵**的一项：每个角色每帧都要遍历全部灯光挑"最亮的那盏"，
##    再把剪影按距离拉长、写一堆着色器参数。手机卡顿首推先关这个。
var char_shadows: bool = true
## ③ 遮挡效果：墙体 / 家具 / 光源被挡住时的投影（`PointLight2D.shadow_enabled`）。
##    关掉等于每盏灯都不再生成阴影贴图 —— 手机上通常是最立竿见影的一项，
##    代价是光会"穿墙"照进隔壁房间（小地图/窄走廊尤其明显）。
var light_occluders: bool = true
## ④ 影子质量：0 = 低（无滤波，最快）/ 1 = 中（PCF5）/ 2 = 高（PCF13，最软最慢）。
##    只影响**遮挡投影**的滤波与柔化半径；人物拖影的柔化另有 `shadow_softness`。
var shadow_quality: int = 1


## 影子质量档位的显示文案（设置界面用）。
func shadow_quality_label() -> String:
	return ["低", "中", "高"][clampi(shadow_quality, 0, 2)]


## 灯光静态的显示文案。
func light_static_label() -> String:
	return "静态" if light_static else "动态"


## 「开 / 关」通用文案（影子 / 遮挡这类纯开关）。
func on_off_label(on: bool) -> String:
	return "开" if on else "关"


# ── 画面和谐（2026-11-10 用户需求：有玩家要直播，血腥画面播不了）──
## 血液特效总开关。关 = 「血」类动画根本不生成（见 `VXAnimSprite.play_scene`）。
## 只影响血液，不影响枪口 / 爆炸 / 酸液等其他特效。
var blood_enabled: bool = true
## 血液颜色：0 = 红（原色）/ 1 = 绿 / 2 = 紫 / 3 = 灰。
## 实现是色相重映射着色器（`shader/blood_recolor.gdshader`）—— 纯乘法做不到红→绿。
var blood_color_option: int = 0
const BLOOD_COLOR_NAMES: Array[String] = ["红", "绿", "紫", "灰"]


func blood_color_label() -> String:
	return BLOOD_COLOR_NAMES[clampi(blood_color_option, 0, BLOOD_COLOR_NAMES.size() - 1)]


func set_blood_enabled(on: bool) -> void:
	blood_enabled = on
	save_config()


func set_blood_color_option(v: int) -> void:
	blood_color_option = clampi(v, 0, BLOOD_COLOR_NAMES.size() - 1)
	save_config()


func cycle_blood_color(delta: int) -> void:
	set_blood_color_option(posmod(blood_color_option + delta, BLOOD_COLOR_NAMES.size()))


# ═══════════════════════════════════════
# 游戏模式 / 竞速与游玩记录（2026-11-10 用户需求）
# ═══════════════════════════════════════
## 单人玩法的模式。0 = 标准模式（原玩法），1 = 计时竞速，2 = 限时挑战。
## 由「开始游戏 → 游戏模式」选择写入；**不落 config**（每局重选，继续游戏按标准处理）。
var run_mode: int = 0
const RUN_MODE_STANDARD: int = 0
const RUN_MODE_SPEEDRUN: int = 1
const RUN_MODE_TIMED: int = 2
const RUN_MODE_NAMES: Array[String] = ["标准模式", "计时竞速", "限时挑战"]
const RUN_MODE_DESCS: Array[String] = [
	"原汁原味的玩法：尸潮、补给、安全屋推进。没有计时压力，慢慢打。",
	"HUD 中下方常驻计时器，整局一直在走。每次通关（或中途放弃）都会留下一条记录："
	+ "用时、死亡次数、击杀数 —— 想刷成绩就从头再开一局。",
	"每张关卡都有固定时限（安全屋不计时），倒计时归零即挑战失败。"
	+ "击杀敌人换时间：普通击杀 +0.1 秒，连杀每满 10 人再加 0.5 / 1.0 / 1.5 秒……"
	+ "通关或失败都会留下记录。",
]

## 竞速记录：**只记竞速模式**，最新在前，最多保留 30 条。
## 每项 {campaign, campaign_id, mode, difficulty, cleared, seconds, deaths, kills, at}
var speedrun_records: Array = []
## 限时挑战记录：只记限时挑战模式，最新在前，最多 30 条。
## 每项 {campaign, campaign_id, difficulty, cleared, timed_out, seconds, kills, deaths,
##       levels, best_combo, at}
var timed_records: Array = []
## 总游玩统计（两种模式都累计，仿 L4D2 的总览页）。
## {runs, clears, seconds, kills, headshots, deaths, damage_dealt, damage_taken, healing_items}
var play_stats: Dictionary = {}

## 本局是否正在进行 / 是否已经记过账（防「ED 记一次、回标题又记一次」）。
var _run_active: bool = false
var _run_recorded: bool = true
const SPEEDRUN_RECORD_CAP: int = 30
const TIMED_RECORD_CAP: int = 30


func run_mode_name() -> String:
	return RUN_MODE_NAMES[clampi(run_mode, 0, RUN_MODE_NAMES.size() - 1)]


func is_speedrun() -> bool:
	return run_mode == RUN_MODE_SPEEDRUN


func is_timed_challenge() -> bool:
	return run_mode == RUN_MODE_TIMED


## 本局不允许存档（竞速 / 限时挑战）：存档点节点在场景里自移除，见 `save_point.gd`。
## ★口径：只挡**手动存档点**。安全屋里那份内存 checkpoint 照旧存在 ——
##   它是死亡复活的锚点（不写磁盘），不算「存档」。
func is_no_save_mode() -> bool:
	return is_speedrun() or is_timed_challenge()


## 新局开始（init_new_game 调）：登记本局，供结束时报账。
func begin_run() -> void:
	_run_active = true
	_run_recorded = false
	## 限时挑战的时间银行随新局清零（上一局的剩余时间不能带进这一局）。
	var tc: Node = get_node_or_null("/root/TimedChallenge")
	if tc != null and tc.has_method("reset"):
		tc.call("reset")


func record_expert_party() -> void:
	if selected_campaign == null or selected_difficulty != difficulty_multipliers.keys().max():
		return
	var ids: Array = play_stats.get("expert_party", [])
	for i in Players.seat_count():
		var seat := Players.get_seat(i)
		if seat and seat.character and not ids.has(seat.character.character_id):
			ids.append(seat.character.character_id)
	play_stats["expert_party"] = ids
	Net.invalidate_character_whitelist()


## 本局结束（ED 通关 = cleared=true；回标题中途放弃 = false）。
## 幂等：同一局重复调用只记一次。
func finish_run(cleared: bool) -> void:
	if not _run_active or _run_recorded:
		return
	_run_recorded = true
	_run_active = false

	var seconds: float = 0.0
	var kills: int = 0
	var headshots: int = 0
	var deaths: int = 0
	var dmg_dealt: float = 0.0
	var dmg_taken: float = 0.0
	var heals: int = 0
	var stats: Node = get_node_or_null("/root/ChapterStats")
	if stats != null:
		seconds = float(stats.call("get_campaign_elapsed_seconds"))
		var t: Dictionary = stats.call("get_campaign_totals")
		kills = int(t.get("kills", 0))
		headshots = int(t.get("headshots", 0))
		deaths = int(t.get("deaths", 0))
		dmg_dealt = float(t.get("damage_dealt", 0.0))
		dmg_taken = float(t.get("damage_taken", 0.0))
		heals = int(t.get("healing_items", 0))

	_ensure_play_stats()
	play_stats["runs"] = int(play_stats["runs"]) + 1
	if cleared:
		record_expert_party()
		play_stats["clears"] = int(play_stats["clears"]) + 1
	play_stats["seconds"] = int(play_stats["seconds"]) + int(round(seconds))
	play_stats["kills"] = int(play_stats["kills"]) + kills
	play_stats["headshots"] = int(play_stats["headshots"]) + headshots
	play_stats["deaths"] = int(play_stats["deaths"]) + deaths
	play_stats["damage_dealt"] = float(play_stats["damage_dealt"]) + dmg_dealt
	play_stats["damage_taken"] = float(play_stats["damage_taken"]) + dmg_taken
	play_stats["healing_items"] = int(play_stats["healing_items"]) + heals

	var campaign_name: String = ""
	var campaign_id: String = ""
	if selected_campaign != null:
		campaign_name = selected_campaign.campaign_name
		campaign_id = selected_campaign.campaign_id

	if run_mode == RUN_MODE_TIMED:
		## 限时挑战的额外字段来自 TimedChallenge（必须**先**取快照再 reset）。
		var snap: Dictionary = {}
		var tc: Node = get_node_or_null("/root/TimedChallenge")
		if tc != null and tc.has_method("snapshot"):
			snap = tc.call("snapshot") as Dictionary
		timed_records.push_front({
			"campaign": campaign_name,
			"campaign_id": campaign_id,
			"difficulty": selected_difficulty,
			"cleared": cleared,
			"timed_out": bool(snap.get("timed_out", false)),
			"seconds": snappedf(seconds, 0.1),
			"kills": kills,
			"deaths": deaths,
			## 到达过的非安全屋关卡数（= 进度）与最长连杀。
			"levels": int(snap.get("levels", 0)),
			"best_combo": int(snap.get("best_combo", 0)),
			"at": Time.get_datetime_string_from_system(false, true).replace("T", " "),
		})
		if timed_records.size() > TIMED_RECORD_CAP:
			timed_records.resize(TIMED_RECORD_CAP)
		print("[记录] 限时挑战本局结束：通关=%s 时间到=%s 到达 %d 关 用时 %.1fs" % [
			str(cleared), str(bool(snap.get("timed_out", false))),
			int(snap.get("levels", 0)), seconds])
	elif run_mode == RUN_MODE_SPEEDRUN:
		speedrun_records.push_front({
			"campaign": campaign_name,
			"campaign_id": campaign_id,
			"difficulty": selected_difficulty,
			"cleared": cleared,
			"seconds": snappedf(seconds, 0.1),
			"deaths": deaths,
			"kills": kills,
			"at": Time.get_datetime_string_from_system(false, true).replace("T", " "),
		})
		if speedrun_records.size() > SPEEDRUN_RECORD_CAP:
			speedrun_records.resize(SPEEDRUN_RECORD_CAP)
		print("[记录] 竞速本局结束：通关=%s 用时=%.1fs 死亡=%d" % [str(cleared), seconds, deaths])
	else:
		print("[记录] 标准本局结束：通关=%s 用时=%.1fs" % [str(cleared), seconds])
	## 本局到此为止：限时挑战的倒计时必须停（ED 不是地图场景，没人会去停它）。
	var tc_stop: Node = get_node_or_null("/root/TimedChallenge")
	if tc_stop != null and tc_stop.has_method("stop"):
		tc_stop.call("stop")
	save_config()


func _ensure_play_stats() -> void:
	const TEMPLATE: Dictionary = {
		"runs": 0, "clears": 0, "seconds": 0, "kills": 0, "headshots": 0,
		"deaths": 0, "damage_dealt": 0.0, "damage_taken": 0.0, "healing_items": 0,
	}
	for key: Variant in TEMPLATE.keys():
		if not play_stats.has(key):
			play_stats[key] = TEMPLATE[key]


## 竞速记录的「最好成绩」：按战役取用时最短的通关记录（没有则空）。
func speedrun_best_for(campaign_id: String) -> Dictionary:
	var best: Dictionary = {}
	for row: Variant in speedrun_records:
		if not (row is Dictionary):
			continue
		var r: Dictionary = row
		if not bool(r.get("cleared", false)):
			continue
		if campaign_id != "" and str(r.get("campaign_id", "")) != campaign_id:
			continue
		if best.is_empty() or float(r.get("seconds", 0.0)) < float(best.get("seconds", 0.0)):
			best = r
	return best


## 限时挑战的「最好成绩」：先看是否通关，再看到达关卡数（深 = 好），再比用时短。
func timed_best_for(campaign_id: String) -> Dictionary:
	var best: Dictionary = {}
	for row: Variant in timed_records:
		if not (row is Dictionary):
			continue
		var r: Dictionary = row
		if campaign_id != "" and str(r.get("campaign_id", "")) != campaign_id:
			continue
		if best.is_empty() or _timed_row_better(r, best):
			best = r
	return best


func _timed_row_better(a: Dictionary, b: Dictionary) -> bool:
	if bool(a.get("cleared", false)) != bool(b.get("cleared", false)):
		return bool(a.get("cleared", false))
	var la: int = int(a.get("levels", 0))
	var lb: int = int(b.get("levels", 0))
	if la != lb:
		return la > lb
	return float(a.get("seconds", 0.0)) > float(b.get("seconds", 0.0))


## 关卡限时的紧凑写法（横幅用）：4:00 / 12:30 —— 不带十分之一秒，读着更干净。
static func format_limit_time(seconds: float) -> String:
	var total: int = int(round(maxf(0.0, seconds)))
	return "%d:%02d" % [total / 60, total % 60]


## 时长格式化：01:23.4（不足 1 小时） / 1:02:03（超过 1 小时）。
static func format_run_time(seconds: float) -> String:
	var s: float = maxf(0.0, seconds)
	if s >= 3600.0:
		var h: int = int(s) / 3600
		var m: int = (int(s) % 3600) / 60
		var sec: int = int(s) % 60
		return "%d:%02d:%02d" % [h, m, sec]
	var mm: int = int(s) / 60
	return "%02d:%04.1f" % [mm, s - float(mm * 60)]


## 总游玩时长的可读写法（统计页用）：3 小时 12 分 / 12 分。
static func format_total_playtime(seconds: int) -> String:
	var h: int = seconds / 3600
	var m: int = (seconds % 3600) / 60
	if h > 0:
		return "%d 小时 %02d 分" % [h, m]
	return "%d 分" % m

## ── 触摸布局（手机端自由拖动按键 / 摇杆位置）2026-09-30 用户需求 ──
## 【2026-10-08 拆分】逻辑已抽到 `script/touch_layout_service.gd`（TouchLayoutService），
## 这里只保留**同名转发门面 + 属性代理** → 外部（menu_controller / title_screen /
## touch_controls）的 `Global.touch_layout` / `Global.touch_hidden` / `Global.xxx()` 零改动。
##
## 存法：元素名 → Vector2(dx, dy)，单位是**相对逻辑画布的偏移比例**（不是像素）。
## ★为什么用比例：换设备分辨率 / 逻辑画布尺寸变化时像素值会整体跑偏，比例不会。
var _touch_service: TouchLayoutService = null


## 元素名 → 相对偏移比例（代理到 TouchLayoutService；touch_controls.gd 会直接 get 本属性）。
var touch_layout: Dictionary:
	get:
		return _touch_service.layout if _touch_service != null else {}
	set(v):
		if _touch_service != null:
			_touch_service.layout = v


## 被玩家隐藏的元素名（代理到 TouchLayoutService）。
var touch_hidden: Array:
	get:
		return _touch_service.hidden if _touch_service != null else []
	set(v):
		if _touch_service != null:
			_touch_service.hidden = v


## 该元素是否被玩家隐藏。
func touch_hidden_is(elem_name: String) -> bool:
	return _touch_service.hidden_is(elem_name) if _touch_service != null else false


## 设置某元素的隐藏状态。`persist=false` 用于编辑过程中的临时切换（保存时才落盘）。
func set_touch_hidden(elem_name: String, is_hidden: bool, persist: bool = true) -> void:
	if _touch_service != null:
		_touch_service.set_hidden(elem_name, is_hidden, persist)


## 从 config 读隐藏列表。⚠ 缺字段时**保留原值**（与其它设置字段一致）。
func _apply_touch_hidden(raw: Variant) -> void:
	if _touch_service != null:
		_touch_service.apply_hidden(raw)


## 取某元素的布局偏移（比例）。未自定义过 → (0, 0)。
func touch_layout_offset(elem_name: String) -> Vector2:
	return _touch_service.layout_offset(elem_name) if _touch_service != null else Vector2.ZERO


## 写入某元素的布局偏移（比例）。传 (0,0) 等价于清除该项（回到 tscn 默认位置）。
## `persist=false` 用于拖动过程中的高频写入（先攒着，松手/保存时再落盘）。
func set_touch_layout_offset(elem_name: String, ratio: Vector2, persist: bool = true) -> void:
	if _touch_service != null:
		_touch_service.set_layout_offset(elem_name, ratio, persist)


## 是否自定义过布局（设置页显示「默认 / 自定义」用）。隐藏按钮也算自定义。
func has_custom_touch_layout() -> bool:
	return _touch_service.has_custom() if _touch_service != null else false


## 恢复默认布局（清空全部偏移 + 隐藏列表 + 落盘）。返回是否真的有改动。
func reset_touch_layout() -> bool:
	return _touch_service.reset() if _touch_service != null else false


## 从 config 读布局。⚠ 缺字段 / 类型不对时**保留原值**（与其它设置字段一致的行为）。
func _apply_touch_layout(raw: Variant) -> void:
	if _touch_service != null:
		_touch_service.apply_layout(raw)


## 序列化成 JSON 友好形式（Vector2 不能直接进 JSON）。
func _touch_layout_to_json() -> Dictionary:
	return _touch_service.layout_to_json() if _touch_service != null else {}


## 武器/物品快捷键（1~5）统一轮询入口。
## Godot 动作默认子集匹配：Ctrl+1 会同时命中「主武器键」(裸1)——表现为
## Ctrl+1~3 切换队员的同时举起武器（2026-09-14 用户报告）。这里在 Ctrl 按住时
## 统一忽略 1~5，让位给「选择队员N键」。
## ⚠ 行走键=Ctrl（按住式）：按住 Ctrl 行走期间 1~5 暂不可用，松开 Ctrl 再按即可。
func item_key_just_pressed(action: StringName) -> bool:
	return Input.is_action_just_pressed(action) and not Input.is_physical_key_pressed(KEY_CTRL)


# ═══════════════════════════════════════
# 移动输入闸门（安全屋台词等「临时不让玩家走动」的场合）
# ═══════════════════════════════════════
## 是否临时封锁移动轴。为 true 时 move_input() 恒返回零向量。
## ★只锁**移动**（左/右/上/下），不锁攻击/开火/使用物品 —— 台词期间玩家站着看完即可。
var movement_locked: bool = false
## 锁计数：多个来源同时锁时，最后一个解锁前一直保持锁定（防互相覆盖）。
var _movement_lock_count: int = 0

## ── 全局加载画面（2026-10-30 用户需求）──
## 常驻 Global、懒创建：跨场景存活，换图期间才能真正盖住画面。
## 单机由 GameInit 在新图就绪后关闭；联机由 NetworkWorld 等所有 peer ready 后关闭。
const LOADING_SCREEN_SCRIPT := preload("res://script/ui/loading_screen.gd")
## 切图入口：基础路径与模组 MapKey 共用一套会话装配（见 loading_change_scene）。
const MAP_ROUTER := preload("res://script/map/map_router.gd")
var _loading_screen: CanvasLayer = null
var _loading_active: bool = false


## 显示加载画面。重复调用幂等（联机 start_game 与本地切图可能都会调）。
func show_loading_screen() -> void:
	## ★报错界面在场时**不许**亮加载黑幕（2026-11-02 用户反馈「加载画面把报错界面覆盖了」）。
	## 报错界面是模态且必须可读的：加载黑幕即使层级更低，也会把整块画面压暗、并遮住报错面板
	## 周围的内容；更糟的是玩家关掉报错后还被黑幕挡着。这里直接从源头拒绝。
	if _error_screen != null and is_instance_valid(_error_screen) and _error_screen.visible:
		return
	if _loading_screen == null:
		_loading_screen = LOADING_SCREEN_SCRIPT.new()
		add_child(_loading_screen)
	_loading_active = true
	_loading_screen.call("show_loading")


## 关闭加载画面（淡出）。没有显示时幂等。
func hide_loading_screen() -> void:
	_loading_active = false
	if _loading_screen != null:
		_loading_screen.call("finish")


func is_loading_active() -> bool:
	return _loading_active


## 单机/无 Net 的切图入口：先亮加载画面再换图；失败立即收起。
## 统一走 MapRouter：基础 `.tscn` 仍交给 GameSession.request_map，
## 模组 `mod://<mod_id>/<map_id>` 键由它离树构建后交给同一会话生命周期。
func loading_change_scene(path: String) -> Error:
	show_loading_screen()
	var err: Error = MAP_ROUTER.request(get_tree(), path)
	if err != OK:
		hide_loading_screen()
	return err


## 玩家移动输入的**唯一入口**。单机（各 Player*State）与联机（NetworkWorld._read_local_direction）
## 都必须走这里，否则闸门会漏掉其中一条路径。
func move_input() -> Vector2:
	if movement_locked or _loading_active:
		return Vector2.ZERO
	return Input.get_vector("左", "右", "上", "下")


func lock_movement() -> void:
	_movement_lock_count += 1
	movement_locked = true


func unlock_movement() -> void:
	_movement_lock_count = maxi(0, _movement_lock_count - 1)
	movement_locked = _movement_lock_count > 0


# ═══════════════════════════════════════
# 动作输入闸门（对话 / 选项期间禁止攻击、举枪、投掷、换弹）
# ═══════════════════════════════════════
## 是否临时封锁**本地玩家**的全部操作（不止移动）。
## 只锁本机实体：联机时远端队友的镜像不能被一起冻结。
var actions_locked: bool = false
var _action_lock_count: int = 0
var _action_locked_players: Array[Node] = []


func lock_actions() -> void:
	_action_lock_count += 1
	actions_locked = true
	if _action_lock_count > 1:
		return
	var player: Node = Players.get_local_entity() if Players != null else null
	if not is_instance_valid(player):
		return
	player.set_meta("_prev_process_mode", player.process_mode)
	# 禁操作不等于移除物理体：NetworkWorld仍会在外部调用移动入口。
	# 默认DISABLE_MODE_REMOVE会让body脱离space，安全屋对话期间每帧报错。
	if player is CollisionObject2D:
		player.set_meta("_action_prev_disable_mode", (player as CollisionObject2D).disable_mode)
		(player as CollisionObject2D).disable_mode = CollisionObject2D.DISABLE_MODE_KEEP_ACTIVE
	player.process_mode = Node.PROCESS_MODE_DISABLED
	_action_locked_players.append(player)


func unlock_actions() -> void:
	_action_lock_count = maxi(0, _action_lock_count - 1)
	actions_locked = _action_lock_count > 0
	if actions_locked:
		return
	for node: Node in _action_locked_players:
		if is_instance_valid(node):
			node.process_mode = int(node.get_meta("_prev_process_mode", Node.PROCESS_MODE_INHERIT))
			if node is CollisionObject2D and node.has_meta("_action_prev_disable_mode"):
				(node as CollisionObject2D).disable_mode = int(node.get_meta("_action_prev_disable_mode"))
				node.remove_meta("_action_prev_disable_mode")
	_action_locked_players.clear()


# ═══════════════════════════════════════
# 对话期间冻结敌人（不暂停整棵 SceneTree）
# ═══════════════════════════════════════
## 只停敌人：`"enemy"` 组节点 process_mode=DISABLED，特效 / UI / 玩家动画 / BGM
## 都不受影响。`get_tree().paused` 会把整个画面冻住，已不再使用。
var _enemy_freeze_count: int = 0
var _frozen_enemies: Array[Node] = []


func freeze_enemies() -> void:
	_enemy_freeze_count += 1
	if _enemy_freeze_count > 1:
		return
	var tree: SceneTree = get_tree()
	if tree == null:
		return
	for node: Node in tree.get_nodes_in_group("enemy"):
		_freeze_enemy_node(node)
	## 对话期间 Director 仍在刷怪：新生成的敌人也要一起冻结，否则选项框一开
	## 玩家会看到新敌人在走（2026-11-28 用户实测）。
	if not tree.node_added.is_connected(_on_enemy_added):
		tree.node_added.connect(_on_enemy_added)


func unfreeze_enemies() -> void:
	_enemy_freeze_count = maxi(0, _enemy_freeze_count - 1)
	if _enemy_freeze_count > 0:
		return
	var tree: SceneTree = get_tree()
	if tree != null and tree.node_added.is_connected(_on_enemy_added):
		tree.node_added.disconnect(_on_enemy_added)
	for node: Node in _frozen_enemies:
		if is_instance_valid(node):
			node.process_mode = int(node.get_meta("_prev_process_mode", Node.PROCESS_MODE_INHERIT))
	_frozen_enemies.clear()


func _on_enemy_added(node: Node) -> void:
	if _enemy_freeze_count <= 0:
		return
	## enemy.gd 在 _ready 里才 add_to_group("enemy")，node_added 早于 _ready →
	## 延迟一帧再判断分组。
	call_deferred("_freeze_enemy_if_needed", node)


func _freeze_enemy_if_needed(node: Node) -> void:
	if _enemy_freeze_count <= 0 or not is_instance_valid(node):
		return
	if not node.is_in_group("enemy") or _frozen_enemies.has(node):
		return
	_freeze_enemy_node(node)


func _freeze_enemy_node(node: Node) -> void:
	if not is_instance_valid(node) or _frozen_enemies.has(node):
		return
	node.set_meta("_prev_process_mode", node.process_mode)
	node.process_mode = Node.PROCESS_MODE_DISABLED
	_frozen_enemies.append(node)


## 角色显示名映射（CharacterData.character_name 日文键 → 中文显示）。
## 终章 ED 对话与 credits 战报共用（2026-09-14）。查不到的键原样返回。
const CHARACTER_NAME_ZH: Dictionary = {
	"のび太": "野比大雄",
	"ジャイアン": "刚田武（胖虎）",
	## character_bigg.tres 的 character_name 实际是「ジャイ」（原作资源名就这么短），
	## 别名必须一并登记，否则该角色在 ED 台词表 / 战报里都会回退成默认名与共通台词。
	"ジャイ": "刚田武（胖虎）",
	"静香": "源静香",
	"スネ夫": "骨川小夫",
	"聖奈": "绿川圣奈",
	"健治": "翁蛾健治",
	"出木杉": "出木杉英才",
	"安雄": "手雷安雄",
	"サーシャ": "莎莎",
	"咲夜": "樱井咲夜",
}

## 角色**短名**映射（同上表的日文键 → 短名）。
## ★只给「安全屋台词框」用 —— 原作台词框显示的就是短名（大雄/静香/小夫/胖虎）；
## 全名版（CHARACTER_NAME_ZH）继续给 ED 对话与战报用。
const CHARACTER_NAME_SHORT: Dictionary = {
	"のび太": "大雄",
	"ジャイアン": "胖虎",
	"ジャイ": "胖虎",
	"静香": "静香",
	"スネ夫": "小夫",
	"聖奈": "圣奈",
	"健治": "健治",
	"出木杉": "出木杉",
	"安雄": "安雄",
	"サーシャ": "萨夏",
	"咲夜": "咲夜",
}

# ═══════════════════════════════════════
# 文字渲染全局设置（各 UI 场景读取这些默认值）
# ═══════════════════════════════════════
@export_group("文字默认")
## ⚠ 2026-09-24：字体路径**不再从这里取**。界面字体统一由「设置 → 界面字体」选择，
## 并经 get_ui_font() / resolve_ui_font_path() / apply_ui_font() 三个入口提供
## （见下方「界面字体」区块）。旧的 text_font_path(ark-16px，实测缺字 1513/1733)
## 与 text_font_path_small(ark-12px，缺 56) 已删除 —— 它们是「同一界面两套字体家族
## 混用」与「玩家机器上缺字」的来源之一。
@export var text_color_sheet_path: String = "res://art/System/Text color, 20 types (each 16 x 16).png"
@export var text_color_index: int = 0
@export var text_color_row: int = 0
@export var text_bold: bool = false
@export var text_outline: bool = false
## 2026-11-17 用户定稿：描边用**纯黑**（深蓝那版看不出边，已改回）。
@export var text_outline_color: Color = Color.BLACK
@export var text_outline_width: float = 1.0
@export var text_shadow: bool = true
@export var text_shadow_color: Color = Color(0, 0, 0, 1)
@export var text_shadow_offset: Vector2 = Vector2(2, 2)

@export_group("界面文字样式（渐变 + 描边，2026-11-17）")
## 全局文字样式：顶部白 → 底部淡蓝的纵向渐变 + 黑色描边（参考图风格）。
## 落地在两个唯一入口：
##   · `GradientLabel`（菜单/标题/剧情等自绘文字节点）
##   · `Global.apply_ui_font()` / `apply_hint_font()`（原生 Label 的统一字体入口）
## ⚠ **只对「白色系」文字生效**：色表里显式配了红/黄/绿等语义色时保持纯色（只加描边），
##   否则会把「危险/状态色」统一染成蓝白，丢掉信息。
@export var ui_text_gradient_enabled: bool = true
@export var ui_text_gradient_top_color: Color = Color(1, 1, 1, 1)
## 渐变底部色 = 顶部色（= 字体自身颜色）× 本系数（2026-11-17 用户定稿：
## 不要固定蓝，用「字体颜色的深色」）。白色文字 → 灰白；将来若给彩色文字套渐变，
## 也会自动得到同色系的深色，不会串色。
@export_range(0.2, 1.0, 0.01) var ui_text_gradient_bottom_scale: float = 0.65
## 从文本块高度的多少比例开始往底部色过渡（0.35 = 上面 35% 保持纯白）。
@export_range(0.0, 1.0, 0.05) var ui_text_gradient_pivot: float = 0.35
## 描边粗细 = 字号 × 本系数（24px→7、36px→10、48px→13，上限 12px）。设 0 = 不加描边。
## 0.10 → 0.12 → 0.20 仍偏细；2026-11-17 深夜按用户要求提到 0.28（并要求改回纯黑）。
@export_range(0.0, 0.5, 0.01) var ui_text_outline_ratio: float = 0.28


# ═══════════════════════════════════════
# 文字资源缓存（避免重复 Image.load_from_file）
# ═══════════════════════════════════════
var _cached_color_img: Image = null
var _cached_color_img_path: String = ""


## 返回缓存的色表 Image，供 GradientLabel 共享使用。
## Image.load_from_file() 无缓存，统一从这里获取避免重复 I/O。
func get_cached_color_image() -> Image:
	if _cached_color_img and _cached_color_img_path == text_color_sheet_path:
		return _cached_color_img
	var color_texture := ResourceLoader.load(text_color_sheet_path) as Texture2D
	_cached_color_img = color_texture.get_image() if color_texture else null
	_cached_color_img_path = text_color_sheet_path
	if _cached_color_img:
		print("[Global] 色表缓存: %d×%d" % [_cached_color_img.get_width(), _cached_color_img.get_height()])
	else:
		printerr("[Global] 色表加载失败: %s" % text_color_sheet_path)
	return _cached_color_img


# ═══════════════════════════════════════
# 统一文字样式辅助（普通 Label 的 GradientLabel 等价路径）
# ═══════════════════════════════════════
## 拿不到 GradientLabel 的场合（多行自动换行 / 容器内 Label / 运行时创建的提示字），
## 用这两个方法套上全局字体与阴影；参数一律以本文件的 text_* 导出项为准，
## 改这里的值即可整体调整全游戏字体效果。

## 取全局界面字体。2026-09-24 起**不再按字号分 12/16px 两个家族** —— 界面字体统一为
## 可切换的 12px 基底字体，字号只由调用方给（须是 12 的整数倍，见 apply_ui_font）。
func get_text_font(_font_size: int = UI_FONT_BASE_SIZE) -> Font:
	var ff := get_ui_font()
	return ff if ff else ThemeDB.fallback_font


## 给普通 Label 套全局阴影（Label 原生 shadow 主题项）。
## GradientLabel 与 style_plain_label 内部也走同一组参数。
func apply_text_shadow(lbl: Label) -> void:
	if lbl == null:
		return
	if text_shadow:
		lbl.add_theme_color_override("font_shadow_color", text_shadow_color)
		lbl.add_theme_constant_override("shadow_offset_x", int(round(text_shadow_offset.x)))
		lbl.add_theme_constant_override("shadow_offset_y", int(round(text_shadow_offset.y)))


# ═══════════════════════════════════════
# 界面字体（可切换）—— 全 UI 取字体的唯一入口
# ═══════════════════════════════════════
## 【2026-10-08 拆分】字体逻辑已抽到 `script/font_service.gd`（FontService），
## 本节只保留**同名转发门面**：外部一切 `Global.xxx` 调用点无需改动。
## 为什么拆：字体约 270 行、与 Global 其它职责无关，且外部一律经 `Global.` 访问。
##
## 【铁律】任何 UI 都不许再硬编码 .ttf 路径 —— 一律经 resolve_ui_font_path() /
## get_ui_font() / apply_ui_font() 取值。否则「切换字体」覆盖不到那个窗口。
##
## 字体族常量与缺字提示的**唯一真源**在 FontService；这里做转发别名，保持旧引用可用。
const FONT_OPTION_PATHS: Array[String] = FontService.FONT_OPTION_PATHS
const FONT_OPTION_LABELS: Array[String] = FontService.FONT_OPTION_LABELS
const FONT_OPTION_MISSING_HINT: Array[int] = FontService.FONT_OPTION_MISSING_HINT
## 界面字号基底（铁律：界面字号必须是它的整数倍，否则像素字体缩放会糊）。
const UI_FONT_BASE_SIZE: int = FontService.UI_FONT_BASE_SIZE
## 自检样本（缺任何一个都会在启动日志里点名，用来直接回答「为什么缺字」）。
const FONT_SELF_CHECK_TEXT: String = FontService.FONT_SELF_CHECK_TEXT

## 字体切换广播（运行中需要立刻换字的 UI 可连它重新套字体；常规路径由
## set_font_option → reapply_ui_font_recursive 统一处理，一般不必自己连）。
signal font_changed(font_path: String)

## 字体服务实例（`_ready` 创建；持有字体状态与根 Theme）。
var _font_service: FontService = null
## 已看过的更新日志版本（首次启动 / 换版本时自动弹一次；见 title_screen._maybe_show_update_log）。
var changelog_seen_version: String = ""
## 自动化用例专用：抑制受击表现（闪红 Tween + 伤害数字）。
## 【为什么需要它】2026-09-25：给灼烧 DoT 补上权威侧表现后，headless harness 里反复 tick
## 会累积活 Tween，退出时必踩引擎
## BUG: Unreferenced static string to 0: Physics2DConstraintSolveIslands -> 进程挂死。
## 只影响测试进程（游戏内正常运行无此问题）；**默认 false**，任何游戏逻辑都不得依赖它。
var suppress_hit_presentation: bool = false

## 互联网大厅（Master Server）基址。**默认指向已部署的公网服务器**，玩家可在
## 互联网面板里改（改后写入 user://config.json，手机端也可持久化）。
## ⚠ 明文 http：Android 的 cleartext 限制主要作用于 Java 网络栈，而 Godot 的
## `HTTPRequest` 走引擎自带的原生 socket，**是否被拦尚需真机实测**（2026-10-10 结论放宽）。
## 若手机端确实失败，改填 `https://` 域名即可。详见 lobby_client.gd 的 setup()。
var master_server_url: String = "http://8.138.99.96:10000"

## 上次使用的房间名（大厅「创建互联网房间」表单回填用）。
var last_room_name: String = ""

## 玩家昵称（大厅里设置，互联网 / 局域网**共用一份**，持久化到 config.json）。
## 空串 = 未设置 → 大厅回填默认「玩家」。名字真源仍是 `Net.player_name`，
## 各连接入口从 `Net.player_name` 读取；本变量只负责跨启动保存与两页签共用。
var player_name: String = ""


## 当前字体选项索引（代理到 FontService，保持 `Global.font_option` 读写语义）。
var font_option: int:
	get:
		return _font_service.font_option if _font_service != null else 0
	set(v):
		if _font_service != null:
			_font_service.font_option = v


func ui_font_option_count() -> int:
	return _font_service.ui_font_option_count() if _font_service != null else FONT_OPTION_PATHS.size()


## 当前选项的显示名（设置面板用）。
func font_option_label() -> String:
	return _font_service.font_option_label() if _font_service != null else ""


## 当前界面字体路径（**唯一真源**）。
func get_ui_font_path() -> String:
	return _font_service.get_ui_font_path() if _font_service != null else FONT_OPTION_PATHS[0]


## 按路径取字体（带缓存）。加载失败时醒目报错（见 FontService 同函数注释）。
func load_ui_font(path: String) -> FontFile:
	return _font_service.load_ui_font(path) if _font_service != null else null


## 把字体设成「像素字体」应有的样子（关抗锯齿/次像素定位，钉 1:1 栅格化）。
## ⚠ 外部存在鸭子类型调用（gradient_label.gd: `g.has_method("make_pixel_crisp")`）→ 必须保留。
func make_pixel_crisp(ff: FontFile) -> void:
	if _font_service != null:
		_font_service.make_pixel_crisp(ff)


## 当前界面字体资源。加载失败返回 null（调用方自行回退 ThemeDB.fallback_font）。
func get_ui_font() -> FontFile:
	return _font_service.get_ui_font() if _font_service != null else null


## 解析一个「可能被场景或脚本烘死的字体路径」（规则见 FontService）。
func resolve_ui_font_path(path: String) -> String:
	return _font_service.resolve_ui_font_path(path) if _font_service != null else path


## 解析路径并加载（给「自己持有字体路径」的窗口用）。
func resolve_and_load_font(path: String) -> Font:
	if _font_service != null:
		return _font_service.resolve_and_load_font(path)
	return ThemeDB.fallback_font


## 把界面字体套到 Label 上。字号被夹到 UI_FONT_BASE_SIZE 的整数倍（像素字体铁律）。
func apply_ui_font(lbl: Label, size: int = UI_FONT_BASE_SIZE) -> void:
	if _font_service != null:
		_font_service.apply_ui_font(lbl, size)


## 兼容旧名（2026-09-17 起各玩法节点调用）：等价 apply_ui_font。
func apply_hint_font(lbl: Label, size: int = UI_FONT_BASE_SIZE) -> void:
	apply_ui_font(lbl, size)


## 显式给一个 Label 套「渐变 + 描边」样式（2026-11-17）。
## apply_ui_font 已经会自动调用它；这个转发是给「不走 apply_ui_font 但也要同款样式」的
## 少数场景（例如运行时自建、只设了 font_size 的提示标签）。返回是否套了渐变。
func style_ui_text(lbl: Label, size: int = UI_FONT_BASE_SIZE) -> bool:
	if _font_service == null:
		return false
	return _font_service.apply_text_style(lbl, size)


## 渐变底部色：字体颜色（= 顶部色）压暗一档。
## 单独成函数是为了让 GradientLabel 与 FontService 用**同一套**派生规则，
## 不会出现「菜单文字白→灰、HUD 文字白→蓝」这种两套色。
func get_ui_text_gradient_bottom(top: Color) -> Color:
	return Color(
		clampf(top.r * ui_text_gradient_bottom_scale, 0.0, 1.0),
		clampf(top.g * ui_text_gradient_bottom_scale, 0.0, 1.0),
		clampf(top.b * ui_text_gradient_bottom_scale, 0.0, 1.0),
		top.a)


## ── 全 UI 文字样式：扫全树（2026-11-17）──
## 【为什么需要扫树】UI 文字有三条来源：
##   ① GradientLabel（自绘文字，自己处理）；
##   ② 走 apply_ui_font() 的 Label（入口已套好）；
##   ③ **场景里直接摆 / 代码里自建的 Label**（标题菜单、HUD 的 Time/HP/TP…）——
##      它们只吃根 Theme，没有任何统一入口。
## ③ 占 UI 文字的多数，所以用 node_added 兜住：新节点延迟一帧再套（让调用方先把
## font_size / font_color 设完），启动时再递归扫一遍已有的树。
func _setup_ui_text_style() -> void:
	var tree := get_tree()
	if tree == null:
		return
	if not tree.node_added.is_connected(_on_ui_node_added):
		tree.node_added.connect(_on_ui_node_added)
	call_deferred("_style_ui_text_tree")


func _on_ui_node_added(node: Node) -> void:
	if node is Label:
		## ★不能把节点引用直接交给 call_deferred：排队期间 Label 可能已被 queue_free，
		## 引擎在调用前做参数转换时会报「Cannot convert argument 1 from Object to Object」
		## （即使形参写成 Object 也一样）。改传 instance_id，回调里用
		## instance_from_id() 判空 —— 已释放时返回 null，静默跳过。
		call_deferred("_style_ui_label_by_id", node.get_instance_id())


func _style_ui_label_by_id(instance_id: int) -> void:
	var obj: Object = instance_from_id(instance_id)
	if obj == null:
		return
	_style_ui_label(obj)


## 直接调用入口（调用方保证对象有效）。延迟调用请走 `_style_ui_label_by_id`。
func _style_ui_label(lbl: Object) -> void:
	if lbl == null or not is_instance_valid(lbl):
		return
	var label: Label = lbl as Label
	if label == null or not label.is_inside_tree():
		return
	var size: int = int(label.get_theme_font_size("font_size"))
	if size <= 0:
		return
	## 同字号只套一次：样式会改主题覆盖 → 可能再次触发 minimum_size_changed，
	## 用「上次套用的字号」当幂等闸门，避免自激循环。
	if int(label.get_meta("ui_text_style_size", -1)) == size:
		return
	label.set_meta("ui_text_style_size", size)
	style_ui_text(label, size)
	## 字号在创建后才被改的标签（HUD 的 TP/弹药等）→ 尺寸变化时按新字号重套。
	## 用 meta 标记只连一次（带 bind 的 Callable 无法用无 bind 的 is_connected 判重）。
	if not label.has_meta("ui_text_style_hooked"):
		label.set_meta("ui_text_style_hooked", true)
		label.minimum_size_changed.connect(_on_label_min_size_changed.bind(label))


func _on_label_min_size_changed(lbl: Label) -> void:
	if not is_instance_valid(lbl):
		return
	call_deferred("_style_ui_label_by_id", lbl.get_instance_id())


func _style_ui_text_tree() -> void:
	var tree := get_tree()
	if tree == null or tree.root == null:
		return
	_style_ui_text_recursive(tree.root)


func _style_ui_text_recursive(node: Node) -> void:
	if node is Label:
		_style_ui_label(node)
	for child: Node in node.get_children():
		_style_ui_text_recursive(child)


## 根 Theme：让**未显式指定字体**的控件（Label/Button/RichTextLabel…）也拿到界面字体。
func ensure_root_ui_theme() -> Theme:
	return _font_service.ensure_root_ui_theme() if _font_service != null else null


## 递归给一棵 UI 树换字体（运行中切换字体用）。返回改动过的 Label 数。
func reapply_ui_font_recursive(root: Node) -> int:
	return _font_service.reapply_ui_font_recursive(root) if _font_service != null else 0


## 切换界面字体：写盘 + 立刻重套当前场景可见 UI + 广播。
func set_font_option(index: int) -> void:
	if _font_service == null:
		return
	_font_service.apply_font_option(index)
	save_config()
	font_changed.emit(get_ui_font_path())


## 启动自检：把「字体能不能用、缺哪些字」直接写进日志。
func _log_font_self_check() -> void:
	if _font_service != null:
		_font_service.log_font_self_check()


## UI 字体审计：找出**没有跟随界面字体**的可见 Label（漏接全局链接的窗口）。
## 返回 {"total": int, "foreign": Array[String]}。供 harness / 手动排查使用。
func audit_ui_fonts(root: Node) -> Dictionary:
	if _font_service != null:
		return _font_service.audit_ui_fonts(root)
	return {"total": 0, "foreign": []}


# ═══════════════════════════════════════
# 全队共享数据
# ═══════════════════════════════════════
## gold 为全队共享资源；每名玩家状态由 Players / PlayerState 管理。
var gold: int = 0
# ═══════════════════════════════════════
# 行走动画频率基准（2026-09-15）
# ═══════════════════════════════════════
## 玩家默认步行 150px/s ↔ 每帧 0.18s（= 每帧走 27px）。角色/敌人的移动动画帧时长
## 按当前速度换算：duration = ANIM_BASE_FRAME_DURATION × ANIM_BASE_SPEED / 当前速度
## （速度越快帧间隔越短）。固定常量：改角色速度不影响敌人动画基准。
const ANIM_BASE_SPEED: float = 150.0
const ANIM_BASE_FRAME_DURATION: float = 0.18

# ═══════════════════════════════════════
# 战役 / 难度
# ═══════════════════════════════════════
var selected_campaign: CampaignData = null
var selected_difficulty: int = 0  ## 0=Easy, 1=Normal, 2=Hard, 3=Expert
## 难度倍率表（2026-10-29 晚 用户二次定稿）。
##   enemy_hp / enemy_damage —— 敌人血量 / 对玩家伤害（比例回到原档）
##   director_intensity      —— 紧张度换算（高难度更快攒压力 → 特感更早出现）
##   spawn_scale             —— **尸潮相关**的刷怪量（多人只按人数；单人再乘难度）
##   active_cap              —— 同屏存活上限（给高难度更大的尸潮留余量）
## ⚠ 「正常补怪」（游荡者 / 加压预算 / 喘息补位）**不吃难度**，见 Players.ambient_spawn_scale()。
##   horde_interval_*        —— 尸潮**基线**间隔（秒）：智能尸潮的目标时长由它反推
##                              （击杀会在此基础上提前）；关掉智能尸潮时就是纯定时。
##   intensity_pressure      —— **紧张度 → 压力表填充**的放大系数（2026-10-31 接入）：
##                              实际填充倍率 = 1 + 本值 × 紧张度。0 = 紧张度不影响压力。
##   intensity_mob           —— **紧张度 → 尸潮规模**的放大系数：实际规模 = 基准 × (1 + 本值 × 紧张度)。
## ★2026-10-31 逐档重标定：此前四档全是 180~300 → 难度对尸潮时间零影响，
##   而且 180~300s 在 3~4 分钟的短图上意味着「一波都遇不到」（用户实测零尸潮）。
##   现在按「一张 3~4 分钟的图遇到 2~3 波」标定；**首波**用同一张表（普通 ≈ 2 分钟）。
## ⚠ 普通档的紧张度加成刻意压低（压力 +22%、规模 +15% 上限）：用户 2026-10-31 要求
##   「普通难度加压不要太大」—— 紧张度在普通档只做微调，高难度才明显放大。
var difficulty_multipliers: Dictionary = {
	0: {"enemy_hp": 0.7, "enemy_damage": 0.5, "director_intensity": 0.6, "spawn_scale": 0.5,
		"active_cap": 0.8, "horde_interval_min": 125.0, "horde_interval_max": 170.0,
		"intensity_pressure": 0.10, "intensity_mob": 0.08},
	1: {"enemy_hp": 1.0, "enemy_damage": 1.0, "director_intensity": 1.0, "spawn_scale": 0.75,
		"active_cap": 1.0, "horde_interval_min": 110.0, "horde_interval_max": 145.0,
		"intensity_pressure": 0.22, "intensity_mob": 0.15},
	2: {"enemy_hp": 1.5, "enemy_damage": 1.5, "director_intensity": 1.5, "spawn_scale": 1.0,
		"active_cap": 1.15, "horde_interval_min": 80.0, "horde_interval_max": 112.0,
		"intensity_pressure": 0.40, "intensity_mob": 0.28},
	3: {"enemy_hp": 2.0, "enemy_damage": 2.0, "director_intensity": 2.0, "spawn_scale": 1.25,
		"active_cap": 1.3, "horde_interval_min": 65.0, "horde_interval_max": 95.0,
		"intensity_pressure": 0.55, "intensity_mob": 0.40},
}


## ── 难度倍率的统一查询入口（2026-09-16 用户反馈「不管哪个难度丧尸血量攻击伤害都一样」）──
## 此前这张表里只有 enemy_damage 被消费过一处，而且还是**玩家自己**的灼烧 DoT；
## enemy_hp / director_intensity 全仓零引用 → 难度对敌人完全没生效。
## 现在接线：enemy_hp → 敌人最大生命（enemy._ready）、enemy_damage → 敌人对玩家的攻击伤害
## （EnemyAttackState / EnemyPounceState）、director_intensity → 紧张度（IntensityTracker）。
func difficulty_mult(key: String) -> float:
	var cfg: Variant = difficulty_multipliers.get(selected_difficulty, null)
	if cfg is Dictionary and cfg.has(key):
		return float(cfg[key])
	return 1.0


func difficulty_enemy_hp() -> float:
	return difficulty_mult("enemy_hp")


func difficulty_enemy_damage() -> float:
	return difficulty_mult("enemy_damage")


func difficulty_director_intensity() -> float:
	return difficulty_mult("director_intensity")


## ── ★单人难度 → 刷怪数量倍率（2026-10-01 用户拍板）──
## 简单 0.5 / 普通 0.75 / 困难 1.0 / 最高 1.25。
## ⚠ **只在单人生效**：多人联机仍只按真人数（见 Players.spawn_scale），
## 否则 4 人 + 最高难度会叠成 2.0×1.25 = 2.5×，多人平衡会跟着变。
func difficulty_spawn_scale() -> float:
	return difficulty_mult("spawn_scale")


## ── 同屏存活上限的难度倍率（2026-10-29 晚恢复）──
## 它只是"天花板"，不主动生成：高难度尸潮更大时需要更多余量，低难度也自然更稀。
func difficulty_active_cap() -> float:
	return difficulty_mult("active_cap")


## ── 紧张度 → 压力表填充系数（2026-10-31 用户需求「把紧张度接入压力表」）──
## 实际填充倍率 = 1 + 本值 × 紧张度；0 = 不影响。
func difficulty_intensity_pressure() -> float:
	return difficulty_mult("intensity_pressure")


## ── 紧张度 → 尸潮规模系数（2026-10-31 用户需求「接入尸潮规模」）──
## 实际规模 = 基准 × (1 + 本值 × 紧张度)。
func difficulty_intensity_mob() -> float:
	return difficulty_mult("intensity_mob")


## ── 尸潮间隔（秒）：两次「峰值开始」之间的目标间隔 ──
## ⚠ **智能尸潮（无交战计时）默认接管**，本表只在关掉智能尸潮时生效（各难度统一 180~300s）。
func difficulty_horde_interval() -> Vector2:
	var lo: float = difficulty_mult("horde_interval_min")
	var hi: float = difficulty_mult("horde_interval_max")
	if lo <= 0.0 or hi <= 0.0:
		return Vector2(180.0, 300.0)
	return Vector2(minf(lo, hi), maxf(lo, hi))


# ═══════════════════════════════════════
# 开局附加参数（2026-10-31 用户需求）
# ═══════════════════════════════════════
## 难度选择界面下方的开关组。**随存档槽位与死亡检查点一起保存/恢复**。
## 键名同时是存档字段名；读取一律走 `horde_modifier()`，不要直接碰字典。
## 语义（三者互相独立，可以任意组合）：
##   · `berserk`          —— 尸潮期间普通丧尸是否切换狂暴形态（クリムゾンヘッド）。关掉只是不变红，
##                           **不改变血量/伤害/速度**（速度加成挂在狂暴形态上，见 ZombieVariant）。
##   · `no_build_pressure`—— 强制不加压：导演不再「持续供水」（加压预算 / 喘息补位 / 屏外补怪 /
##                           换区游荡者）。作者摆的 SpawnZone、尸潮、特感、Boss 不受影响。
##   · `no_horde`         —— 关闭尸潮：节奏永不进入峰值（BUILD ↔ COOLDOWN 循环），
##                           尸潮 BGM / 预警音 / 尸潮狂暴自然都不会发生。
## 两个都开 ≈ 纯探索模式（只剩地图自带的区域刷怪）。
const HORDE_MODIFIER_DEFAULTS: Dictionary = {
	"berserk": true,
	"no_build_pressure": false,
	"no_horde": false,
}
var horde_modifiers: Dictionary = HORDE_MODIFIER_DEFAULTS.duplicate()


## 唯一读取入口。未知键 / 缺键一律回落默认值（读旧档不会炸）。
func horde_modifier(key: String) -> bool:
	if horde_modifiers.has(key):
		return bool(horde_modifiers[key])
	return bool(HORDE_MODIFIER_DEFAULTS.get(key, false))


## 写入并**立即生效**：消费方（导演/节奏控制器/刷怪管理器）在各自的下一个决策点读 Global。
func set_horde_modifier(key: String, value: bool) -> void:
	if not HORDE_MODIFIER_DEFAULTS.has(key):
		push_warning("[Global] 未知附加参数键：%s" % key)
		return
	horde_modifiers[key] = value


## 翻转一个开关（UI 用）。返回翻转后的值。
func toggle_horde_modifier(key: String) -> bool:
	set_horde_modifier(key, not horde_modifier(key))
	return horde_modifier(key)


## 回到「全是默认值」。新开局 / 新战役时调用。
func reset_horde_modifiers() -> void:
	horde_modifiers = HORDE_MODIFIER_DEFAULTS.duplicate()


## 存档用快照（只含已知键，保证写进 JSON 的结构稳定）。
func horde_modifiers_snapshot() -> Dictionary:
	var out: Dictionary = {}
	for key: String in HORDE_MODIFIER_DEFAULTS.keys():
		out[key] = horde_modifier(key)
	return out


## 读档用：缺键回落默认值（旧存档没有这个字段也不会被清成全 false）。
func apply_horde_modifiers(data: Dictionary) -> void:
	var out: Dictionary = HORDE_MODIFIER_DEFAULTS.duplicate()
	for key: String in HORDE_MODIFIER_DEFAULTS.keys():
		if data.has(key):
			out[key] = bool(data[key])
	horde_modifiers = out


## 中文显示名（UI 与日志共用一套措辞，避免两处漂移）。
const HORDE_MODIFIER_LABELS: Dictionary = {
	"berserk": "尸潮狂暴",
	"no_build_pressure": "强制不加压",
	"no_horde": "关闭尸潮",
}
## 每个开关的「开/关」状态描述（UI 第二段文字）。
const HORDE_MODIFIER_ON_TEXT: Dictionary = {
	"berserk": "丧尸变红加速",
	"no_build_pressure": "导演不补零星怪",
	"no_horde": "不再出现尸潮",
}
const HORDE_MODIFIER_OFF_TEXT: Dictionary = {
	"berserk": "保持普通形态",
	"no_build_pressure": "正常加压",
	"no_horde": "正常触发",
}
## UI 展示顺序（数组顺序 = 界面从上到下）。
const HORDE_MODIFIER_ORDER: Array[String] = ["berserk", "no_horde", "no_build_pressure"]

# ═══════════════════════════════════════
# 尸体管理
# ═══════════════════════════════════════
var corpse_list: Array = []
@export var max_corpses: int = 20
@export var corpses_to_remove: int = 10

# ═══════════════════════════════════════
# 死亡处理
# ═══════════════════════════════════════
@export var death_music_path: String = "res://sound/残念なお知らせ.ogg"  ## 死亡音乐文件路径（如 "res://music/death.ogg"）
@export var death_fade_duration: float = 8.0  ## 死亡黑屏淡入时长（秒）。总黑屏 = 本值 + death_black_hold，之后才开始重载场景（2026-09-14 用户定稿：总时长目标 ≈15 秒）
@export var death_black_hold: float = 2.0     ## 死亡全黑后等待时长（秒）
@export var death_music_volume_db: float = -10.0  ## 死亡音乐音量（dB, 0 为原始音量）
const CONFIG_FILE: String = "res://config.json"
## ★移动端 `res://` 是 **APK 内的只读资源** → 运行时写入必须落 `user://`（2026-09-29 修复）。
## 读：先 `res://`（随包默认 / 开发时手改的那个）→ 再 `user://` 覆盖；写：移动端 `user://`，桌面端仍 `res://`。
const CONFIG_FILE_USER: String = "user://config.json"


func _ready() -> void:
	## ★必须最先创建字体/音频服务：`_load_config()` 会写 `font_option` / `music_volume` /
	## `sfx_volume`，它们的 setter 都依赖对应实例已存在。
	_font_service = FontService.new(self)
	_audio_service = AudioService.new(self)
	_touch_service = TouchLayoutService.new(self)
	_load_config()
	_ensure_audio_buses()
	## BGS 总线路由兜底（2026-11-22）：BGS 总线运行时才有，编辑器选不到 →
	## 任何名为 `BGS` / 在 `bgs` 组的播放器一入树就挂到 BGS 总线（早于 autoplay）。
	get_tree().node_added.connect(_on_node_added_route_bgs)
	## 移动平台：横屏 + 全屏（4:3 画布居中留黑边）；桌面端直接早退，行为不变。
	_setup_platform_display()
	## 触摸操作层（2026-09-29 改为全局创建）：见 _setup_touch_controls 的注释。
	_setup_touch_controls()
	## ★2026-09-28：调试工具只在 debug_enabled 时创建 —— 导出包（release）里该值恒 false
	##（见 _refresh_debug_enabled），所以打包即自动关闭调试功能，无需手动改配置。
	if debug_enabled:
		_setup_debug_capture()
		_setup_debug_hotkeys()
	else:
		print("[Global] 调试功能未启用（导出包 / config.debug=false）")
	# 界面字体：先建根主题（未显式指定字体的控件也拿到像素字体），再打自检日志
	ensure_root_ui_theme()
	_log_font_self_check()
	## 报错捕获与报错界面（2026-10-02 用户需求）——放最后：字体/主题都已就绪，
	## 之后引擎打出的任何错误都会进日志文件，并能弹报错界面。
	_setup_error_capture()
	## 界面文字样式（2026-11-17）：全 UI 的渐变 + 描边。
	_setup_ui_text_style()
	## 模组引导放最后：字体/音频/报错捕获都已就绪，失败也只警告不打断启动。
	_bootstrap_mods()


## ── 模组引导（2026-12-09）──
## 【为什么不做 autoload】本项目 `project.godot` 不能随便动（编辑器会回写、不能写注释），
## 既有约定是"不新增 autoload"。这里只调用一次 ensure()：内部保证单实例，
## 并把**同一个** ModService 同时注入存档策略 / 地图路由 / 战役目录。
## 无头工具不走这里（`--script` 时 should_bootstrap() 为假），测试必须显式注入。
func _bootstrap_mods() -> void:
	if not MOD_BOOTSTRAP.should_bootstrap():
		return
	MOD_BOOTSTRAP.ensure()


## ── 报错捕获（2026-10-02）──
## 【为什么在 Global 里注册】GDScript 没有异常机制，脚本层的错（空引用/越界/类型错）只有
## `OS.add_logger()` 能截到；而 Global 是第一个 autoload，注册得最早。
## ⚠ 不新增 autoload：`project.godot` 不能随便动（编辑器会回写、且不能写注释）。
const GAME_LOG := preload("res://script/game_log.gd")
const GAME_ERROR_CAPTURE := preload("res://script/game_error_capture.gd")
const ERROR_SCREEN := preload("res://script/ui/error_screen.gd")

## 必须先持有引用再注册：`OS.add_logger` 不接管所有权，局部变量会被 GC 掉 → 捕获静默失效。
var _error_capture: Logger = null
## 最近一次弹出的报错界面。用途只有一个：**报错界面在场时不许亮加载黑幕**
##（2026-11-02 用户反馈「报错的时候加载画面把报错界面覆盖了」）。
var _error_screen: CanvasLayer = null


func _setup_error_capture() -> void:
	GAME_LOG.begin_session(str(ProjectSettings.get_setting("application/config/version", "?")))
	_error_capture = GAME_ERROR_CAPTURE.new()
	_error_capture.error_captured.connect(_on_game_error_captured)
	OS.add_logger(_error_capture)


func _on_game_error_captured(info: Dictionary) -> void:
	## ★自动化环境下**只写日志、绝不弹窗**：报错界面会 `paused = true` 冻结整棵树 →
	## 双端联机回归（`tools/net_regression.py`）与 batch 会直接卡死 / 大面积假回归。
	## 判据取"无头环境"或"联机自动测试参数"——真实玩家两者都不满足，照常弹窗。
	if not _error_popups_enabled():
		return
	## 节流：同一条错误 3 秒内只弹一次、一个会话最多弹 6 次（超出的仍然写进日志文件）——
	## 否则一个"每帧都错"的 bug 会让玩家陷入弹窗地狱，反而看不到日志。
	if not ERROR_SCREEN.should_show(info):
		return
	## ★报错优先级最高（2026-11-02）：报错瞬间先把加载黑幕收掉 —— 玩家必须能看见错误信息。
	## 之后 `show_loading_screen()` 也会因为 `_error_screen` 在场而拒绝再亮（见该函数）。
	hide_loading_screen()
	## 延后一帧建节点：错误经常发生在 `change_scene_to_file()` 期间，此时场景树正忙于
	## 增删子节点，直接 `add_child` 会触发「Parent node is busy adding/removing children」。
	call_deferred("_present_error_screen", info)


func _present_error_screen(info: Dictionary) -> void:
	_error_screen = ERROR_SCREEN.new(info)
	add_child(_error_screen)


## 是否允许弹报错界面（玩家手玩 = 允许；自动化 = 不允许，但日志照写）。
func _error_popups_enabled() -> bool:
	if DisplayServer.get_name() == "headless":
		return false
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--net-test"):
			return false
	return true


## ── 触摸操作层（2026-09-29 从「按地图挂」改为「全局挂」）──
## 【为什么必须全局】触摸层原先由每张地图的 `GameInit._spawn_touch_controls()` 创建 →
## 标题画面（= 主场景）与角色选择 / 难度 / 章节选择 / 结算页这些**非地图场景**没有触摸层；
## 而它们全是 RM2K3 光标式（Button 数 = 0，只认 `确定键`/`上`/`下`/`取消键`，且这些动作只绑键盘）
## → **手机上卡死在标题画面**。现在挂到 Global 上只创建一次、跨场景常驻；
## 触摸层自己按当前场景切「菜单模式 / 关卡模式」，决定显示哪些按钮。
const TOUCH_CONTROLS_SCENE: PackedScene = preload("res://scene/ui/touch_controls.tscn")


func _setup_touch_controls() -> void:
	## 桌面端：只在调试开关打开时创建（release 里 debug_enabled 恒 false → 零开销）。
	## 移动平台一律创建；是否可见由触摸层自己按平台 / force_show_on_desktop 决定。
	if not is_mobile_platform() and not debug_enabled:
		return
	if get_node_or_null("TouchControls") != null:
		return
	var tc: Node = TOUCH_CONTROLS_SCENE.instantiate()
	tc.name = "TouchControls"
	add_child(tc)


## 触摸层实例（未创建时返回 null）。设置页进入「按键布局」调整、调试与用例走这里。
func touch_controls() -> Node:
	return get_node_or_null("TouchControls")

## ── 虚拟按钮 / 摇杆的统一「动作派发」入口（2026-09-29 手机实测修复）──
## ★`Input.action_press()` **只改动作状态、不派发任何事件**（探针实测收到 0 个 InputEventAction）：
##   玩法侧 `Input.get_vector()` / `is_action_pressed()` 靠**轮询状态** → 生效；
##   但 RM2K3 光标式菜单读的是 `_input(event).is_action_pressed()` → **收不到事件 → 按了没反应**。
##   所以虚拟输入必须「改状态 + 补发真事件」两步都做，才能与真键盘完全等价。
##   （实测症状：手机上菜单里「取消」点不动、摇杆也推不动 —— 都是这一步缺的。）
func dispatch_virtual_action(act: StringName, pressed: bool) -> void:
	if act == &"":
		return
	if pressed:
		Input.action_press(act)
	else:
		Input.action_release(act)
	## 补发真事件：只认 `_input` 的代码（菜单 / 一次性按键动作）靠它才能收到。
	var ev: InputEventAction = InputEventAction.new()
	ev.action = act
	ev.pressed = pressed
	ev.strength = 1.0 if pressed else 0.0
	Input.parse_input_event(ev)


## ── 返回标题画面（唯一入口，2026-09-29）──
## 暂停菜单里原来是「退出游戏」直接 `get_tree().quit()`，太粗暴（玩家往往只想回主界面）。
## 改成回标题。这里统一做三件事 —— **少做任何一件都会留下"看起来正常、其实已经坏掉"的状态**：
##   ① 解除暂停：标题画面是独立场景，留着 `paused = true` 会让它整场点不动、看起来像卡死；
##   ② 退出联机会话：否则 `Net` 残留 host / handshake 状态，标题画面会以为还在局里；
##   ③ 切场景。
## ⚠ 走这个入口而不是散落的 `change_scene_to_file(标题)`，避免以后又漏掉 ①②。
const TITLE_SCENE_PATH: String = "res://scene/title_screen.tscn"




func go_to_title_screen() -> void:
	get_tree().paused = false
	## 竞速 / 总统计：中途回标题 = 本局结束（未通关）。幂等，已记过账（ED）不会再记。
	finish_run(false)
	## 模式不跨局：回标题后回到标准模式，下次从「开始游戏」重选。
	run_mode = RUN_MODE_STANDARD
	## 限时挑战的时间银行也一并清掉（finish_run 已经取过快照，这里只是收尾）。
	var tc: Node = get_node_or_null("/root/TimedChallenge")
	if tc != null and tc.has_method("reset"):
		tc.call("reset")
	var net: Node = get_node_or_null("/root/Net")
	if net != null and net.has_method("leave"):
		net.leave()
	## ⑤ **释放隧道**（2026-10-10）：隧道客户端已升级为 autoload，跨场景常驻 ——
	## 它不再随大厅场景释放，所以从局内（暂停菜单）回标题时必须显式停掉，
	## 否则中继上的公网端口会一直被占着（房主已走，端口泄漏）。幂等：未注册时停也无害。
	var tunnel: Node = get_node_or_null("/root/Tunnel")
	if tunnel != null and tunnel.has_method("stop") and bool(tunnel.call("is_active")):
		tunnel.call("stop")
	## ④ **清空本局会话状态**（2026-10-02 用户实测补上）：
	## 少了这一步，「打完一局 → 回标题 → 重新开房」会**继承上一局**的座位表与 checkpoint ——
	## 表现为「选了新角色，进游戏还是上一把的角色/血量/武器」，以及「下次玩自动读取之前的存档」
	## （根因：`try_load_or_init()` 见 `Players.seats_authored == true` 就保留当前状态，
	##  不再走 `init_new_game()`）。checkpoint 残留还会让新局第一次死亡重载回上一局的安全屋。
	_reset_session_state()
	## ④ **导演系统收尾**（2026-10-03 用户实测「回标题后尸潮音乐还在播 / 再开一局刚出
	## 安全屋就尸潮、丧尸还是狂暴形态」）：Director 是 autoload，其子节点（Pacing /
	## SpawnManager / EventManager）与尸潮 BGM 播放器跨场景存活，而 `_freeze_for_death()`
	## 只在**全员死亡**时跑 —— 主动回标题时玩家没死，上一局的 peak 阶段 / 狂暴形态 /
	## 剧本事件 / BGM 全部原样带进下一局。详见 `Director.reset_for_title_return()`。
	## ⚠ 必须在 change_scene_to_file **之前**调：换图后 _check_scene_change 会按新场景重灌
	##   DirectorConfig，收尾必须先于它。
	var director: Node = get_node_or_null("/root/Director")
	if director != null and director.has_method("reset_for_title_return"):
		director.call("reset_for_title_return")
	var session_script: Script = load("res://script/flow/game_session.gd") as Script
	session_script.end_session(get_tree())
	var err: Error = get_tree().change_scene_to_file(TITLE_SCENE_PATH)
	if err != OK:
		printerr("[Global] 返回标题画面失败: %d" % err)


## 放弃本局时的会话清理（回标题 / 开新局共用）。
## ⚠ 只清**内存态**，不动 `SaveManager` 的磁盘存档 —— 「返回标题」不该销毁玩家的存档文件。
func _reset_session_state() -> void:
	var players: Node = get_node_or_null("/root/Players")
	if players != null and players.has_method("clear_seats"):
		players.call("clear_seats")   ## 含 seats_authored = false，让下一局重新 init_new_game
	checkpoint.clear()
	quest_flags.clear()
	seen_safehouse_dialogues.clear()
	map_pickup_rolls.clear()
	corpse_list.clear()
	gold = 0
	## 本局尸潮曲目失效：下一局开局会重新抽（`_last_run_horde_track` 不清，
	## 用来避免连续两局同一首）。
	horde_music_track = -1
	## 战役墙钟（ED「通关时长」）：回标题 = 离开这一局 → 停表，标题停留时间不计。
	var chapter_stats: Node = get_node_or_null("/root/ChapterStats")
	if chapter_stats != null and chapter_stats.has_method("stop_campaign_clock"):
		chapter_stats.call("stop_campaign_clock")
	print("[Global] 会话状态已清空（座位表 / checkpoint / 任务旗标 / 金币）")


## ── 画面适配（2026-09-28 移动端需求 / 2026-09-29 改为运行时自适应）──
## 基准画布 1280×960（4:3）。缩放口径由 `stretch/mode=viewport` ＋ `aspect=keep` 决定：
## 「按较紧的一边缩放，另一方向留黑边」（用户选定「4:3 + 黑边」策略）。
## 手机端额外锁横屏 + 全屏；桌面端不加任何窗口操作。
const BASE_VIEWPORT_SIZE: Vector2 = Vector2(1280, 960)

## ── 逻辑画布横向扩展上限（2026-09-29 手机端「按键放两侧」需求）──
## 手机屏普遍 16:9~20:9，而基准画布是 4:3 → 左右黑边能吃掉 40% 屏宽。
## 而黑边在 viewport **之外**（实测 viewport / canvas_items 两种 stretch 模式都放不进 UI），
## 所以改成把**逻辑画布按屏幕比例横向加宽**（上限 16:9）：视野变宽后，摇杆与按键就能摆到
## 屏幕两侧的空位上，中间视野干净。
## ⚠ 副作用：视野宽度随设备变 → 「屏外刷怪」判定必须钉死，见 `FrontSpawner.LOGIC_VIEW_HALF`。
const MAX_LOGICAL_ASPECT: float = 16.0 / 9.0

## ★为什么缩放口径必须**运行时**按分辨率算，而不是写死在 project.godot：
## `stretch/scale_mode="integer"` 只能放大、**不能缩小** —— 可用倍率 < 1 时 Godot 把它钳到 1，
## 画布就按 1280×960 原尺寸**左上角对齐**，右/下溢出的部分被窗口直接**裁掉**。
## 玩家实测（1280×720 的 720p 手机）：底部 240px 内容消失、「开始游戏」下面那个按钮只剩半截、
## 圆形按钮贴边残缺 —— 用户报的「比例不对」就是它。
## 各机型分辨率/屏幕比例千差万别，写死任何单一 `scale_mode` 都会在某一类机器上出错。
func _setup_platform_display() -> void:
	if is_mobile_platform():
		DisplayServer.screen_set_orientation(DisplayServer.SCREEN_SENSOR_LANDSCAPE)
		var win: Window = get_window()
		if win != null:
			win.mode = Window.MODE_FULLSCREEN
		print("[Global] 移动平台：横屏 + 全屏（4:3 画布居中，多余方向留黑边）")
	_setup_adaptive_stretch()


## 挂上「窗口尺寸变化 → 重算缩放口径」的钩子，并立刻判一次。
## ⚠ Android 全屏 / 旋转后真实分辨率是在**稍后**才写进 `Window.size` 的，
## 所以首帧判一次之外，再延后一帧补判一次（否则会按旧尺寸定错口径）。
func _setup_adaptive_stretch() -> void:
	var win: Window = get_window()
	if win == null:
		return
	if not win.size_changed.is_connected(_on_window_resized):
		win.size_changed.connect(_on_window_resized)
	_on_window_resized()
	call_deferred("_on_window_resized")


## 窗口尺寸/朝向变化：先按屏幕比例定逻辑画布宽度，再定缩放口径（顺序不能反 ——
## 缩放口径要按**扩展后**的画布算）。
func _on_window_resized() -> void:
	_refresh_logical_canvas()
	_refresh_content_scale_stretch()
	## ★临时诊断（2026-09-30）：手机端「画面上下没拉伸好 + 触摸位置对不上」还在定位，
	## 先把窗口与画布的真实数值打出来。定位完删掉。
	var w: Window = get_window()
	if w != null:
		print("[诊断-布局] win=%s logical=%s stretch=%d aspect=%d final=%s visible=%s" % [
			w.size, w.content_scale_size, w.content_scale_stretch,
			w.content_scale_aspect, w.get_final_transform(),
			get_viewport().get_visible_rect() if get_viewport() != null else Rect2()])


## 移动端：把逻辑画布按屏幕比例横向加宽（上限 `MAX_LOGICAL_ASPECT`）。
## 桌面端不动（仍是 1280×960），保证桌面行为零变化。
## 注意：`content_scale_size` 同时也决定了 UI（含触摸层）的坐标空间 ——
## 所以触摸层里靠右的按钮必须用 **右锚点** 定位，否则会跟着画布加宽而偏左。
## ⚠⚠ 2026-09-30 **暂时停用「横向加宽逻辑画布」** ⚠⚠
## 现象：加宽之后手机端出现两件顽疾 —— ① 触摸位置与按钮视觉位置对不上（摇杆/按钮都要
## 在旁边的空白处点）② 画面上下方向拉伸异常。两者都在加宽之前不存在。
## 高度怀疑是**运行时改 `content_scale_size` 让 Godot 的输入坐标变换与画布尺寸脱节**
##（画布尺寸变了但触摸变换矩阵没跟着更新），而 `_to_logical()` 那类"手动补变换"反而更糟
##（实测：加宽前按钮判定是对的，说明 Godot 本来就转过了）。
## → 先退回「固定 4:3 + 左右黑边」这个**已知可玩**的状态，把触摸确认干净，再谈两侧放按键。
## 这里显式设回 base size，避免上一次运行残留的加宽值继续生效。
func _refresh_logical_canvas() -> void:
	var win: Window = get_window()
	if win == null:
		return
	var base: Vector2i = Vector2i(BASE_VIEWPORT_SIZE)
	if win.content_scale_size != base:
		win.content_scale_size = base
		print("[Global] 逻辑画布回到基准 %s" % base)


## 按当前窗口尺寸选「整数缩放 / 分数缩放」。这是**唯一的缩放口径入口**。
## 规则（fit = min(宽/1280, 高/960)，与 aspect=keep 同口径）：
##   ① fit < 1  → **只能分数缩放**：整数缩放做不到 1 倍以下，硬用会溢出裁切（见上）；
##   ② 移动端   → **一律分数缩放**：手机屏幕比例几乎不可能是 4:3，fit 永远不是整数，
##                此刻整数缩放只会把画面压到屏幕中间一小块（1080p 机只占 55% 宽）。
##                手机屏小、像素密度高，1.125 倍这种分数缩放肉眼几乎无差 → 优先**填满屏幕**；
##   ③ 其余（桌面且 fit ≥ 1）→ **整数缩放**：与改动前行为完全一致（默认窗口 1280×960 时 fit=1.0）。
func _refresh_content_scale_stretch() -> void:
	var win: Window = get_window()
	if win == null:
		return
	var ws: Vector2 = Vector2(win.size)
	## 窗口还没定尺寸时（headless / 启动瞬间，实测为 64×64）不要拍板，否则会白切一次。
	if ws.x < 256.0 or ws.y < 192.0:
		return
	var want: int = pick_content_scale_stretch(ws, is_mobile_platform())
	if win.content_scale_stretch == want:
		return
	win.content_scale_stretch = want
	print("[Global] 自适应缩放：窗口 %s → %s（可用倍率 %.4f）" % [
		ws, "整数" if want == Window.CONTENT_SCALE_STRETCH_INTEGER else "分数",
		minf(ws.x / BASE_VIEWPORT_SIZE.x, ws.y / BASE_VIEWPORT_SIZE.y)])


## ★缩放口径的**唯一决策**（纯函数，不碰窗口 → 可在无窗口环境下被用例逐分辨率验证）。
## `fit` = 较紧一边的可用倍率，与 `aspect=keep` 同口径。
static func pick_content_scale_stretch(win_size: Vector2, mobile: bool) -> int:
	var fit: float = minf(win_size.x / BASE_VIEWPORT_SIZE.x, win_size.y / BASE_VIEWPORT_SIZE.y)
	if fit < 1.0 or mobile:
		return Window.CONTENT_SCALE_STRETCH_FRACTIONAL
	return Window.CONTENT_SCALE_STRETCH_INTEGER


## 是否移动平台（Android / iOS）。**触摸按钮与画面适配都以它为准**：
## 触摸层只在移动平台实例化；桌面端可用调试开关强制显示以便调布局。
func is_mobile_platform() -> bool:
	return OS.has_feature("mobile") or OS.get_name() in ["Android", "iOS"]


## ── 按键提示文案（PC 键名 ↔ 移动端虚拟按钮名）2026-09-30 用户需求 ──
## 手机端**不应该出现键盘键名**（「按 D」「X / Esc」）—— 玩家手上根本没有键盘。
## 所有**玩家可见**的按键提示统一走这里：PC 显示键盘键名，移动端显示虚拟按钮名。
##
## 表结构：动作名 → [PC 显示名, 移动端按钮名]。
## 移动端列留空 = 该动作在触摸层没有对应按钮 → `has_key_hint()` 返回 false，
## 调用方据此**整条不显示**（例：操作说明里 Ctrl / Shift / F1 那几行）。
##
## ⚠ 第二列必须与 `scene/ui/touch_controls.tscn` 各按钮的 `text` 一致
##   （改按钮文字时同步这张表，否则提示与实际按钮名对不上）。
const KEY_HINT_TABLE: Dictionary = {
	&"确定键": ["Z", "攻击"],
	&"开始游戏键": ["回车", "开始"],
	&"取消键": ["X", "取消"],
	&"菜单键": ["P", "菜单"],
	&"功能键": ["D", "功能"],
	&"装填键": ["A", "装填"],
	&"SA键": ["C", "SA"],
	&"推击键": ["S", "推击"],
	&"主武器键": ["1", "第1格"],
	&"副武器键": ["2", "第2格"],
	&"治疗品键": ["3", "治疗"],
	&"辅助品键": ["4", "辅助"],
	&"投掷物键": ["5", "投掷"],
	## 投掷瞄准的加/减格数（2026-10-28 补登）：**触摸层没有对应按钮 → 第二列留空**，
	## has_key_hint() 在手机上返回 false，智能提示据此整行不显示（手机上确实按不了）。
	## 2026-11-01：减格键 S → D（S 与「推击键」撞键，瞄准时按 S 会误触推击）。
	## ⚠ D 同时是「功能键」—— 投掷瞄准时若身边有可交互物，两者会同时响应（已知遗留）。
	&"投掷加格键": ["A", ""],
	&"投掷减格键": ["D", ""],
	&"丢弃武器键": ["E", "丢弃"],
	&"切换角色键": ["Q", "切人"],
	&"举起放下武器键": ["Shift", "举枪"],
	&"行走键": ["Ctrl", "慢走"],
	&"覚醒键": ["空格", "觉醒"],
}


## 取某动作的按键提示名（平台感知）。未登记的动作原样返回动作名（不炸）。
func key_hint(action: StringName) -> String:
	var row: Array = KEY_HINT_TABLE.get(action, [])
	if row.is_empty():
		return String(action)
	if is_mobile_platform():
		var mobile_name: String = str(row[1])
		if not mobile_name.is_empty():
			return mobile_name
	return str(row[0])


## 该动作在当前平台是否有可显示的按键提示。
## 移动端要求表里登记了按钮名 —— 没有按钮的动作（Ctrl 慢走 / Shift 举枪 / F1 日志）
## 在手机上无法操作，提示也不该出现（否则教玩家按一个不存在的键）。
func has_key_hint(action: StringName) -> bool:
	var row: Array = KEY_HINT_TABLE.get(action, [])
	if row.is_empty():
		return false
	if not is_mobile_platform():
		return true
	return not str(row[1]).is_empty()


## 现场抓取器（F2 连拍+报告 / F4 只写报告）。挂在 Global 上，所有场景都能用，
## 不落进任何 .tscn，避免污染关卡场景。见 script/debug_capture.gd。
func _setup_debug_capture() -> void:
	if get_node_or_null("DebugCapture") != null:
		return
	var cap: Node = (load("res://script/debug_capture.gd") as GDScript).new()
	cap.name = "DebugCapture"
	add_child(cap)


## 主机调试热键（Ctrl+R 集结队友 / Ctrl+H 全体满血+复活）。同样不落 .tscn。
## 见 script/debug_host_hotkeys.gd（触发口）与 NetworkWorld.debug_*（权威结算）。
func _setup_debug_hotkeys() -> void:
	if get_node_or_null("DebugHotkeys") != null:
		return
	var node: Node = (load("res://script/debug_host_hotkeys.gd") as GDScript).new()
	node.name = "DebugHotkeys"
	add_child(node)


# ═══════════════════════════════════════
# 内存 Checkpoint（安全屋存档点）
# ═══════════════════════════════════════
var checkpoint: Dictionary = {}  ## 安全屋捕获的快照（仅在内存中，不写磁盘）

# ═══════════════════════════════════════
# 剧情机关 flag（钥匙/炸药/门/墙等流程进度）
# ═══════════════════════════════════════
## 「获得提示 + 全局 flag」路线的存储核心：key=flag 名（如 "ch3_got_key"），
## value=true。刻意**不参与 checkpoint 回滚**——死亡回安全屋不会重置已开门/已炸墙，
## 否则会出现「门开着 flag 却关了」的矛盾存档；进度只随存档文件持久化。
## 联机：Host 权威，由 NetworkWorld 广播（apply_quest_flag）；Client 通过
## request_quest_flag 提交意图。命名约定：加章节前缀（ch3_），换章不自动清。
signal quest_flag_changed(flag_name: String, value: bool)
var quest_flags: Dictionary = {}
## 全量同步期间只恢复机关结果，不重放开锁/警报等一次性表现。
var quest_flags_restoring: bool = false
## 已看过的安全屋台词 key（ch1_start / ch1_end / ch2_end / ch3_end）。
## 随槽位持久化（同 quest_flags）：读档后已看过的不再重放（2026-10-05 用户需求）。
var seen_safehouse_dialogues: Dictionary = {}

## 本机直接写入并广播信号。**只有** NetworkWorld 的同步回包与离线路径应调用；
## 玩法节点请走 request_quest_flag()。
func apply_quest_flag(flag_name: String, value: bool = true) -> void:
	if flag_name.is_empty():
		return
	var changed: bool = quest_flags.get(flag_name, false) != value
	quest_flags[flag_name] = value
	if changed:
		quest_flag_changed.emit(flag_name, value)
		print("[Global] quest_flag[%s] = %s" % [flag_name, str(value)])

func has_quest_flag(flag_name: String) -> bool:
	return quest_flags.get(flag_name, false)

func get_quest_flag(flag_name: String) -> bool:
	return has_quest_flag(flag_name)

## 玩法节点的统一入口：单机/Host 立即生效并广播；联机 Client 转交 Host 复核。
## 在联机 Client 上返回 false（尚未生效，等 Host 回包）。
func request_quest_flag(flag_name: String, value: bool = true) -> bool:
	if flag_name.is_empty():
		return false
	var net: Node = get_node_or_null("/root/Net")
	if net and net.has_method("is_online_session") and bool(net.is_online_session()):
		var scene := MAP_SCENE_QUERY.get_map_root(get_tree()) if get_tree() else null
		var world := scene.find_child("NetworkWorld", true, false) if scene else null
		if world and world.has_method("submit_quest_flag"):
			world.call("submit_quest_flag", flag_name, value)
			return false
		printerr("[Global] 联机中找不到 NetworkWorld，flag[%s] 未提交" % flag_name)
		return false
	apply_quest_flag(flag_name, value)
	return true


## 是否已看过该安全屋的台词（key 见 SafehouseDialogueData.key_for_scene）。
func has_seen_safehouse_dialogue(key: String) -> bool:
	return key != "" and bool(seen_safehouse_dialogues.get(key, false))


## 标记该安全屋台词已看过（只有真正会显示时才调）。
func mark_safehouse_dialogue_seen(key: String) -> void:
	if key != "":
		seen_safehouse_dialogues[key] = true


# ═══════════════════════════════════════
# 地图预摆拾取物的「已消耗」持久化（2026-10-12）
# ═══════════════════════════════════════
## 【为什么需要】地图里预摆的 random_pickup（急救喷雾 / 冲锋枪类 …）在拾取后 `queue_free()`，
## 但这是**运行时**行为、不落盘。而死亡重载 / 读档都会**从 .tscn 重新实例化整个场景** →
## 已捡走的补给**复活**（玩家身上武器却在）→ 出现「身上有 + 地上又刷」的重复。
## 关键道具走 `item_pickup_point`（手工配 `pickup_flag`）能持久化，但普通补给没有。
##
## 【方案】复用 `quest_flags` 的持久化语义（随存档存、**不随 checkpoint 回滚** ——
## 「世界进度」性质正合适）。key 由**场景路径 + 节点路径**自动生成，无需手工配置。
## 另存一次「本图的 roll 结果」，保证同一局重载时同一补给点内容不变（否则每次重载
## 都会重新随机：这次冲锋枪、下次霰弹枪）。
## key 形如 "mappickup::<场景路径>::<节点路径>"。
const MAP_PICKUP_KEY_PREFIX := "mappickup::"

## 自动生成地图拾取点 key（联机两端算法一致，故 Host 广播的 flag 名两端相同）。
func map_pickup_key(scene_path: String, node_path: String) -> String:
	if scene_path.is_empty() or node_path.is_empty():
		return ""
	return "%s%s::%s" % [MAP_PICKUP_KEY_PREFIX, scene_path, node_path]


## 该地图补给点是否已被消耗（已拾取）。
func is_map_pickup_consumed(key: String) -> bool:
	return key != "" and has_quest_flag(key)


## 标记地图补给点已被消耗（走 quest_flags 持久化：随存档、不随 checkpoint 回滚）。
## 联机 Host 权威：Client 侧由 Host 广播的 flag 回包写入。
func mark_map_pickup_consumed(key: String) -> void:
	if key != "":
		request_quest_flag(key, true)


## 地图补给点的「本次 roll 结果」（item_id）持久化 —— 保证同一局重载内容不变。
## key → item_id（字符串）；非 bool，故不与 quest_flags 混存。
var map_pickup_rolls: Dictionary = {}

func get_map_pickup_roll(key: String) -> String:
	return str(map_pickup_rolls.get(key, ""))

func set_map_pickup_roll(key: String, item_id: String) -> void:
	if key != "" and not item_id.is_empty():
		map_pickup_rolls[key] = item_id


# ═══════════════════════════════════════
# 本局尸潮曲目（一局一首，2026-10-29 用户需求）
# ═══════════════════════════════════════
## 本局尸潮 BGM 的曲目下标，**一局只抽一次**（不再是每次尸潮重抽）。
## -1 = 还没抽：回标题后 / 旧存档里没有该键。
## 存的是「池内下标」，播放时按 `% 池大小` 取 —— 某张图把随机池改小了也不会越界。
## 随槽位持久化：读档继续同一局时用的是同一首；旧档没有这个键 → 当场补抽。
var horde_music_track: int = -1
## 上一局抽到的曲目：只在本进程内保留（不进存档、`_reset_session_state` 也不清），
## 用来保证「连续两局不会撞到同一首」。小概率重复对玩家来说就等于没随机。
var _last_run_horde_track: int = -1


## 抽一次本局尸潮曲目。只该在「开新局 / 读旧档缺这个键」时调。
## 池大小由 Director 传进来（Global 不持有随机池）。
func roll_horde_music_track(pool_size: int) -> int:
	if pool_size <= 0:
		horde_music_track = -1
		return -1
	var idx: int = randi_range(0, pool_size - 1)
	## 和上一局撞了就顺移一格：仍是均匀分布（每首 1/N），只是把"刚听过的那首"换掉
	if pool_size > 1 and idx == _last_run_horde_track:
		idx = (idx + randi_range(1, pool_size - 1)) % pool_size
	horde_music_track = idx
	_last_run_horde_track = idx
	print("[Global] 本局尸潮曲目抽签 → #%d/%d" % [idx + 1, pool_size])
	return idx


## 全队投掷物槽里是否还有「能炸墙的爆炸物」（explosion_radius>0 且叠数>0）。
## 供保底补给点的激活条件使用。
func team_has_explosive_throwable() -> bool:
	for s: PlayerState in Players.seats:
		if s and s.throwable and s.throwable.explosion_radius > 0 and s.throwable_count > 0:
			return true
	return false


## 队伍是否携带**能炸开可爆破墙**的投掷物（炸药）。2026-09-16 用户定稿：墙体只认炸药，
## 手雷/火箭筒/榴弹一律炸不开 —— 与上面「有爆炸物」（含手雷）的语义区分开，
## 供 blast_wall 提示文案用（否则"有手雷"会误报"能炸开"）。
func team_has_wall_breaker() -> bool:
	for s: PlayerState in Players.seats:
		if s and s.throwable and s.throwable.breaks_blast_wall and s.throwable_count > 0:
			return true
	return false


# 仅单机使用的一次性跨场景入口信息；联机由 Net 在场景转换握手中同步。
var _pending_arrival_scene: String = ""
var _pending_arrival_id: String = ""
var _pending_arrival_position: Variant = null

func set_pending_arrival(scene_path: String, arrival_id: String, arrival_position: Variant = null) -> void:
	_pending_arrival_scene = scene_path
	_pending_arrival_id = arrival_id.strip_edges()
	_pending_arrival_position = arrival_position if arrival_position is Vector2 else null


func consume_pending_arrival(scene_path: String) -> Dictionary:
	if _pending_arrival_scene != scene_path:
		if not _pending_arrival_scene.is_empty():
			push_warning("[Global] 丢弃失配的待到达入口: expected=%s actual=%s" % [_pending_arrival_scene, scene_path])
		_pending_arrival_scene = ""
		_pending_arrival_id = ""
		_pending_arrival_position = null
		return {}
	var arrival := {
		"id": _pending_arrival_id,
		"position": _pending_arrival_position,
	}
	_pending_arrival_scene = ""
	_pending_arrival_id = ""
	_pending_arrival_position = null
	return arrival


# ── 跨场景「到达音」（2026-11-26）──
# 传送节点在切图前把"关门"音存这里，新场景的 GameInit._ready 取走并播放。
# 关门的瞬间正好是场景切换的那一刻，本节点会随旧场景销毁，只能靠 autoload 中转。
var _pending_arrive_sound: AudioStream = null

## 存一个「到达新场景后播放」的音效（会覆盖上一个未消费的）。
func set_pending_arrive_sound(stream: AudioStream) -> void:
	_pending_arrive_sound = stream

## 取走待播放的到达音（取一次就清空，避免每张图都响）。
func consume_pending_arrive_sound() -> AudioStream:
	var snd := _pending_arrive_sound
	_pending_arrive_sound = null
	return snd


## 传送 / 开关门音效的统一入口。
##
## 【为什么 parent 传 self】`play_sfx_managed` 会把播放器 add_child 到 parent 下。
## 开门音是在 `change_scene_to_file` **之前**触发的，如果挂在当前场景上，
## 切图的同一瞬间播放器被销毁 → 声音被掐断（`play_ui_sfx` 的注释里也提到过同一坑，
## 它把播放器挂在宿主 Global 下）。这里显式挂 autoload：跨场景常驻。
func play_door_sfx(stream: AudioStream, volume_db: float = 0.0) -> void:
	if stream == null:
		return
	play_sfx_managed(stream, self, false, 1.0, Vector2.INF, volume_db)


## 在安全屋捕获 checkpoint —— 深拷贝当前状态为快照
func capture_checkpoint() -> void:
	## 地图身份用 MapKey：运行时构建图没有源场景路径，不能再写空串。
	var scene_path: String = MAP_SCENE_QUERY.get_map_key(get_tree()) if get_tree() else ""

	var seat_clones: Array[PlayerState] = []
	for s: PlayerState in Players.seats:
		seat_clones.append(s.clone())

	var checkpoint_map_pickups: Dictionary = {}
	for key: Variant in quest_flags.keys():
		var flag_name := str(key)
		if flag_name.begins_with(MAP_PICKUP_KEY_PREFIX) and bool(quest_flags[key]):
			checkpoint_map_pickups[flag_name] = true
	checkpoint = {
		"scene_path": scene_path,
		"seats": seat_clones,
		"active_seat_index": Players.active_seat_index,
		"team_spray_count": Players.team_spray_count,
		"map_pickup_consumed": checkpoint_map_pickups,
		"map_pickup_rolls": map_pickup_rolls.duplicate(),
		## ★2026-10-03：必须连 `team_spray_item` 一起存（此前只存了 count）。
		## `restore_checkpoint()` 里的 `Players.clear_seats()` 会把 `team_spray_item` 置 null，
		## 而 `consume_team_spray()` 判的是 `team_spray_count <= 0` → count 被恢复成 >0、
		## item 却是 null → `use_healing_item()` 拿到 null 直接 return false，
		## 表现为「死了一次后急救喷雾就失效了」，而且**每按一次白扣一支**。
		"team_spray_item": Players.team_spray_item,
		"gold": gold,
		"selected_campaign": selected_campaign,
		"selected_difficulty": selected_difficulty,
		## ★2026-10-31：附加参数（尸潮狂暴 / 强制不加压 / 关闭尸潮）属于**本局设置**，
		## 死亡重载必须跟着回来，否则「关掉尸潮」在一次团灭后就悄悄失效了。
		"horde_modifiers": horde_modifiers_snapshot(),
	}
	print("[Checkpoint] 已捕获: 场景=%s 座位=%d %s" % [
		scene_path, seat_clones.size(), Players.get_active_state().describe(),
	])

## 安全屋出门前刷新物资快照；普通传送点不能把死亡锚点覆盖成战斗地图。
## 无安全屋的独立测试图仍允许建立一次初始锚点，避免无快照死档。
func capture_departure_checkpoint() -> void:
	var map: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	if map == null:
		return
	var path: String = MAP_SCENE_QUERY.get_map_key(get_tree())
	if checkpoint.is_empty() or is_safehouse_scene(path):
		capture_checkpoint()


func is_safehouse_scene(path: String) -> bool:
	return "安全屋" in path or "safe" in path.get_file().to_lower()


## 返回 checkpoint 中的安全屋场景路径（用于死亡后切回安全屋）
func get_checkpoint_scene() -> String:
	return checkpoint.get("scene_path", "")

## 急救喷雾的兜底资源（checkpoint 缺 `team_spray_item` 键时按 item_id 载入）。
## ★`class_name` 不跨文件（headless/导出期 Parse Error），所以用运行时 `load()` 自校验。
const DEFAULT_SPRAY_ITEM_ID := "first_aid_spray"
const DEFAULT_SPRAY_ITEM_PATH := "res://object/item_first_aid_spray.tres"

func _default_spray_item() -> ItemData:
	if ResourceLoader.exists(DEFAULT_SPRAY_ITEM_PATH):
		var res: Resource = load(DEFAULT_SPRAY_ITEM_PATH)
		if res is ItemData:
			return res as ItemData
	push_warning("[Global] 找不到默认急救喷雾资源：%s" % DEFAULT_SPRAY_ITEM_PATH)
	return null


## 从内存 checkpoint 恢复游戏状态（死亡时调用）
func restore_checkpoint() -> void:
	if checkpoint.is_empty():
		print("[Checkpoint] 无 checkpoint，保持当前状态")
		return
	var net_session: Node = get_node_or_null("/root/Net")
	var online_host: bool = net_session != null and net_session.is_online_session() and net_session.is_host
	var seat_clones: Array = checkpoint.get("seats", [])
	if not seat_clones.is_empty():
		Players.clear_seats()
		for s: PlayerState in seat_clones:
			# 旧快照中的已离线玩家不得复活成幽灵座位。
			if online_host and s.owner_peer_id not in net_session.get_peer_ids():
				continue
			Players.add_seat(s.clone())
		if online_host:
			# 中途加入者没有安全屋快照，按大厅角色初始装备归队，不保留死亡时物资。
			for peer_id: int in net_session.get_peer_ids():
				if Players.find_seat_by_owner_peer_id(peer_id) >= 0:
					continue
				var path: String = net_session.get_player_character_path(peer_id)
				if path.is_empty():
					path = Players.DEFAULT_CHARACTER_PATH
				var character: CharacterData = load(path) as CharacterData
				var state := PlayerState.new()
				state.init_from_character(character.duplicate() as CharacterData, path)
				state.owner_peer_id = peer_id
				Players.add_seat(state)
		Players.seats_authored = true
		Players.active_seat_index = clampi(
			checkpoint.get("active_seat_index", 0), 0, Players.seat_count() - 1
		)
	gold = checkpoint.get("gold", 0)
	Players.team_spray_count = int(checkpoint.get("team_spray_count", Players.team_spray_count))
	## ★2026-10-03 补：上面那行 `clear_seats()` 已把 team_spray_item 清成 null，
	## 这里必须把 ItemData 一起恢复，否则「count>0 但 item=null」→
	## consume_team_spray() 返回 null → 急救喷雾彻底失效（死一次就再也用不了）。
	## 兼容旧 checkpoint（没这个键）：count>0 时回落到当前已有的 item；
	## 仍为空则按 item_id 载入一次资源（存档是内存态，ItemData 引用本身不会被序列化丢失，
	## 但玩家中途换过拾取物资源时兜底重载更稳）。
	var spray_item: Variant = checkpoint.get("team_spray_item", null)
	if spray_item is ItemData:
		Players.team_spray_item = spray_item as ItemData
	elif Players.team_spray_item == null and Players.team_spray_count > 0:
		Players.team_spray_item = _default_spray_item()
		print("[Checkpoint] 急救喷雾数据缺失（count=%d），已按默认资源回填"
			% Players.team_spray_count)
	# 地图补给的已消耗状态属于 checkpoint 世界快照；恢复时先清理当前会话中
	# 不属于该快照的 mappickup flag，避免死亡后把后续场景刚拾取的物资带回去。
	var checkpoint_pickups: Dictionary = checkpoint.get("map_pickup_consumed", {})
	for key: Variant in quest_flags.keys().duplicate():
		var flag_name := str(key)
		if flag_name.begins_with(MAP_PICKUP_KEY_PREFIX):
			quest_flags.erase(key)
	for key: Variant in checkpoint_pickups.keys():
		quest_flags[str(key)] = bool(checkpoint_pickups[key])
	map_pickup_rolls = (checkpoint.get("map_pickup_rolls", {}) as Dictionary).duplicate()
	selected_campaign = checkpoint.get("selected_campaign")
	selected_difficulty = checkpoint.get("selected_difficulty", 0)
	## 附加参数（2026-10-31）：旧 checkpoint 没有这个键 → `apply_horde_modifiers({})`
	## 会把它们全部回落默认值，等价于旧行为（不会把当前值莫名其妙留着）。
	apply_horde_modifiers(checkpoint.get("horde_modifiers", {}))
	# 联机团灭重载由 NetworkWorld 驱动；Host 的 Net 会话状态必须同步指向
	# checkpoint 恢复后的座位对象，否则下一张图仍会拿旧的 HP/装备/物资状态。
	var net: Node = get_node_or_null("/root/Net")
	if net and net.has_method("is_online_session") and bool(net.is_online_session()) \
			and bool(net.get("is_host")) and net.has_method("set_session_player_state"):
		for state: PlayerState in Players.seats:
			if state and state.owner_peer_id > 0:
				net.call("set_session_player_state", state.owner_peer_id, state)
	print("[Checkpoint] 已恢复: 座位=%d %s" % [
		Players.seat_count(), Players.get_active_state().describe(),
	])

# ═══════════════════════════════════════
# 手动存档（2026-10-03）：从槽位读档并进入
# ═══════════════════════════════════════

## 读档后是否要在新场景补一次 `capture_checkpoint()`（由 GameInit 消费）。
## ★为什么需要：checkpoint 是**内存态**、读档时为空 → 若玩家读档后、抵达下一个安全屋前死亡，
## `restore_checkpoint()` 只能走「无 checkpoint，保持当前状态」分支 → 队伍停在 HP=0 的死档。
## 因此读档进图后立刻把当前状态记为死亡锚点。
var _pending_checkpoint_capture: bool = false

## 最近一次读档失败原因（给标题画面提示用；成功后清空）。
var _last_load_error: String = ""

func last_load_error() -> String:
	return _last_load_error

func consume_pending_checkpoint_capture() -> bool:
	var v: bool = _pending_checkpoint_capture
	_pending_checkpoint_capture = false
	return v


## ── 读档时抑制章节总结（2026-10-27 用户需求）──
## 读档会重新进入存档所在的场景；若该场景是**结尾安全屋**，场景里预置的 ChapterSummary
## 会按 `auto_show` 再弹一次「章节完成」—— 但玩家并没有刚打完这一章，重复弹出只是噪音。
## 记录「本次读档的目标场景路径」，由 ChapterSummary._ready 消费；路径不符则直接丢弃，
## 避免一次失败/中断的读档把抑制状态泄漏到之后正常进入的图。
var _pending_summary_suppress_scene: String = ""

func suppress_chapter_summary_on_scene(scene_path: String) -> void:
	_pending_summary_suppress_scene = scene_path


## ChapterSummary 调用：本次进入该场景是否应跳过自动弹出。命中一次即消费。
func consume_chapter_summary_suppression(scene_path: String) -> bool:
	var pending: String = _pending_summary_suppress_scene
	_pending_summary_suppress_scene = ""
	return not pending.is_empty() and pending == scene_path


## 读取指定槽位并切入其记录的场景（玩家落回存档点坐标）。返回 false = 失败。
## 供标题画面「继续游戏」调用。
func load_from_slot(slot_index: int) -> bool:
	_last_load_error = ""
	var sm: GDScript = load("res://script/save_manager.gd")
	var data: Dictionary = sm.load_slot(slot_index)
	if data.is_empty():
		var reason: Dictionary = sm.last_error()
		_last_load_error = str(reason.get("message", "存档不可用"))
		printerr("[Global] 读取槽位 %d 失败：%s" % [slot_index, _last_load_error])
		return false

	var scene_path: String = str(data.get("scene_path", ""))
	## 基础图与运行时构建图都只认 MapKey；`mod://` 不是文件路径，不能用 ResourceLoader 判存在。
	var parsed: Dictionary = MAP_KEY_QUERY.parse(scene_path)
	if not bool(parsed.get("ok", false)):
		_last_load_error = "存档地图身份不合法：%s" % str(parsed.get("reason", ""))
		printerr("[Global] 读取槽位 %d 失败：%s" % [slot_index, _last_load_error])
		return false
	if str(parsed.get("kind", "")) == "base" and not ResourceLoader.exists(str(parsed["path"])):
		_last_load_error = "存档地图不存在：%s" % str(parsed["path"])
		printerr("[Global] 读取槽位 %d 失败：%s" % [slot_index, _last_load_error])
		return false

	## 读档等同开新一局：先清掉上一局残留（Director 子状态是 autoload、跨场景存活）。
	var director: Node = get_node_or_null("/root/Director")
	if director and director.has_method("reset_for_title_return"):
		director.call("reset_for_title_return")
	corpse_list.clear()
	_pending_checkpoint_capture = true

	var spawn: Variant = sm.spawn_position_of(data)
	set_pending_arrival(scene_path, "", spawn)
	## ★读档不再重复弹章节总结（2026-10-27 用户需求）：只对这一张「读档目标图」生效，
	## ChapterSummary._ready 消费后立即清除。
	suppress_chapter_summary_on_scene(scene_path)

	var tree: SceneTree = get_tree()
	if tree == null:
		suppress_chapter_summary_on_scene("")
		return false
	print("[Global] 读档进入: %s (槽位 %d)" % [scene_path, slot_index])
	var err: Error = loading_change_scene(scene_path)
	if err != OK:
		var route_error: Dictionary = MAP_ROUTER.last_error()
		_last_load_error = str(route_error.get("message", "地图装载失败"))
		printerr("[Global] 读档切场景失败: %s (err=%d, %s)" % [scene_path, err, _last_load_error])
		## 切图失败 → 清掉抑制标记，避免之后正常进入同一张图时被误抑制。
		suppress_chapter_summary_on_scene("")
		return false
	return true


# ═══════════════════════════════════════
# 队伍管理 —— 已迁至 Players（script/player_registry.gd）
# ═══════════════════════════════════════

## 过渡期 shim：队伍规模。新代码请直接用 Players.seat_count()。
func get_team_size() -> int:
	return Players.seat_count()


func _input(event: InputEvent) -> void:
	if not debug_enabled:
		return  ## 打包后 TAB 调试可视化一并关闭（见 debug_enabled 的说明）
	if event.is_action_pressed("调试可视化键"):
		debug_visuals = not debug_visuals
		print("[Global] 调试可视化: %s" % ("开启" if debug_visuals else "关闭"))
		# 切换导航网格可视化
		ProjectSettings.set_setting("debug/navigation/enable_edge_lines", debug_visuals)
		ProjectSettings.set_setting("debug/navigation/enable_geometry_face_random_color", debug_visuals)
		var tree: SceneTree = get_tree()
		if tree:
			var root: Window = tree.root
			if root:
				_trigger_redraw_recursive(root)


func _trigger_redraw_recursive(node: Node) -> void:
	if node is CanvasItem:
		(node as CanvasItem).queue_redraw()
	for child: Node in node.get_children():
		_trigger_redraw_recursive(child)


func _load_config() -> void:
	## ① 随包发布的默认配置（开发时手改的就是这个；移动端 res:// 只读）
	_apply_config_file(CONFIG_FILE)
	## ② 运行时写入的配置（**覆盖** ① 的同名字段）。★移动端只能写这里：
	##    旧实现只读写 res://config.json → 手机上 res:// 是 APK 内只读资源，
	##    任何设置都存不下来（音量 / 字体 / 已看更新日志每次启动都被重置）。
	_apply_config_file(CONFIG_FILE_USER)
	_refresh_debug_enabled()


## 把单个配置文件的字段叠加到当前值上（缺字段保留原值 → ② 天然成为 ① 的覆盖层）。
func _apply_config_file(path: String) -> void:
	if not FileAccess.file_exists(path):
		return
	var f: FileAccess = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return
	var text: String = f.get_as_text()
	f.close()
	var cfg: Dictionary = JSON.parse_string(text) if text else {}
	if not cfg:
		return
	debug_requested = bool(cfg.get("debug", debug_requested))
	music_volume = int(cfg.get("music_volume", music_volume))
	sfx_volume = int(cfg.get("sfx_volume", sfx_volume))
	bgs_volume = int(cfg.get("bgs_volume", bgs_volume))
	for id: Variant in cfg.get("collection_ids", []):
		var sid := str(id)
		if not sid.is_empty() and not collection_ids.has(sid):
			collection_ids.append(sid)
	facing_lock_mode = int(cfg.get("facing_lock_mode", facing_lock_mode))
	pickup_hold_mode = bool(cfg.get("pickup_hold_mode", pickup_hold_mode))
	show_action_hints = bool(cfg.get("show_action_hints", not is_mobile_platform()))
	light_static = bool(cfg.get("light_static", light_static))
	char_shadows = bool(cfg.get("char_shadows", char_shadows))
	light_occluders = bool(cfg.get("light_occluders", light_occluders))
	shadow_quality = clampi(int(cfg.get("shadow_quality", shadow_quality)), 0, 2)
	blood_enabled = bool(cfg.get("blood_enabled", blood_enabled))
	blood_color_option = clampi(int(cfg.get("blood_color_option", blood_color_option)), 0, 3)
	var cfg_records: Variant = cfg.get("speedrun_records", null)
	if cfg_records is Array:
		speedrun_records = (cfg_records as Array).duplicate(true)
	var cfg_timed: Variant = cfg.get("timed_records", null)
	if cfg_timed is Array:
		timed_records = (cfg_timed as Array).duplicate(true)
	var cfg_stats: Variant = cfg.get("play_stats", null)
	if cfg_stats is Dictionary:
		play_stats = (cfg_stats as Dictionary).duplicate(true)
	font_option = clampi(int(cfg.get("font_option", font_option)), 0, FONT_OPTION_PATHS.size() - 1)
	changelog_seen_version = str(cfg.get("changelog_seen_version", changelog_seen_version))
	## ★空串视为"未设置"，不覆盖 —— 否则随包的旧 config.json（或手机上的空值）会把
	## 代码里的默认大厅地址顶掉，玩家会看到"连不上 127.0.0.1"这种莫名其妙的现象。
	var cfg_url := str(cfg.get("master_server_url", "")).strip_edges()
	if not cfg_url.is_empty():
		master_server_url = cfg_url
	last_room_name = str(cfg.get("last_room_name", last_room_name))
	player_name = str(cfg.get("player_name", player_name))
	_apply_touch_layout(cfg.get("touch_layout", null))
	_apply_touch_hidden(cfg.get("touch_hidden", null))


## 收敛 debug 的**有效值**（2026-09-28）：导出包（release）一律关闭；
## 编辑器 / 调试模板（headless 回归同理）尊重 config.json 的 `debug` 字段。
func _refresh_debug_enabled() -> void:
	debug_enabled = debug_requested and OS.is_debug_build()


func save_config() -> void:
	var cfg: Dictionary = {
		## 写**用户意图**而不是有效值：导出包跑过之后 `debug_enabled` 已被压成 false，
		## 若直接写回，会连编辑器里的调试开关一起永久关掉（配置被运行环境污染）。
		"debug": debug_requested,
		"music_volume": music_volume,
		"sfx_volume": sfx_volume,
		"bgs_volume": bgs_volume,
		"collection_ids": Array(collection_ids),
		"facing_lock_mode": facing_lock_mode,
		"pickup_hold_mode": pickup_hold_mode,
		"show_action_hints": show_action_hints,
		"light_static": light_static,
		"char_shadows": char_shadows,
		"light_occluders": light_occluders,
		"shadow_quality": shadow_quality,
		"blood_enabled": blood_enabled,
		"blood_color_option": blood_color_option,
		"speedrun_records": speedrun_records.duplicate(true),
		"timed_records": timed_records.duplicate(true),
		"play_stats": play_stats.duplicate(true),
		"font_option": font_option,
		"changelog_seen_version": changelog_seen_version,
		"master_server_url": master_server_url,
		"last_room_name": last_room_name,
		"player_name": player_name,
		"touch_layout": _touch_layout_to_json(),
		"touch_hidden": touch_hidden.duplicate()
	}
	## 移动端与导出包的 res:// 都可能在只读 PCK/APK 内，必须写 user://。
	## 仅编辑器构建的桌面开发环境仍写 res://config.json，保留手改 debug 的工作流。
	## _load_config 已按 res:// 默认值 → user:// 覆盖读取，昵称可跨启动保存。
	var path: String = CONFIG_FILE_USER if is_mobile_platform() or not OS.has_feature("editor") else CONFIG_FILE
	var f: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(cfg, "\t"))
		f.close()
	else:
		printerr("[Global] 配置写入失败: %s" % path)


# ═══════════════════════════════════════
# 音频总管理
# ═══════════════════════════════════════
## 【2026-10-08 拆分】音频运行时逻辑已抽到 `script/audio_service.gd`（AudioService），
## 本节只保留 **@export 配置项**（Inspector 语义不变）+ **同名转发门面**（外部调用点零改动）。
##
## ⚠ `music_volume` / `sfx_volume` 是**属性代理**（真实值在 AudioService）：
##   这样 `_apply_config_file` / `save_config` 里的 `music_volume` 读写零改动。

@export var max_sfx_concurrency: int = 2  ## 同一音效最大同时播放数（防止音量叠加；2026-09-13 用户要求 4→2）

@export_group("世界音效距离衰减")
## 世界内音效（敌人叫声/攻击、联机其他玩家开枪等）随「与本地玩家的距离」变小
## （2026-10-20 用户需求）。以下三项由 AudioService.play_sfx_managed 的 2D 分支读取。
##
## 调参参考（视口 1280×960、zoom 2x → 可见半径约 640×480，屏角 ≈800）：
##   attenuation=1.4 / max_distance=1000 时，实测线性音量约为
##     320px≈0.58(-4.7dB) / 640px≈0.24(-12.4dB) / 800px≈0.11(-19.6dB) / ≥1000px 静音，
##   即「身边正常、屏边明显变小、屏外基本听不见」，同时保留屏内远处的一点预警声。
@export var world_sfx_max_distance: float = 1000.0  ## 超过此距离完全无声（世界像素）
@export_range(0.1, 8.0, 0.1) var world_sfx_attenuation: float = 1.4  ## 衰减指数：1=线性，越大远处掉得越快
@export_range(0.0, 2.0, 0.05) var world_sfx_panning_strength: float = 0.8  ## 左右声像强度（0=不偏声）

@export_group("UI 窗口音效")
## 各界面窗口通用的光标（选择）/确定/取消音效（2026-09-15）。
## 各界面脚本可用自己的 sfx_cursor/sfx_confirm/sfx_cancel_path 导出覆盖（留空=用这里的全局值）。
@export_file("*.wav", "*.ogg", "*.mp3") var ui_cursor_sfx_path: String = "res://sound/カーソル1.ogg"
@export_file("*.wav", "*.ogg", "*.mp3") var ui_confirm_sfx_path: String = "res://sound/決定1.ogg"
@export_file("*.wav", "*.ogg", "*.mp3") var ui_cancel_sfx_path: String = "res://sound/キャンセル1.ogg"

@export_group("拾取音效")
## 拾取掉落物（武器/物品/重要物品）的全局默认音效（2026-09-15 用户定稿 bio1_アイテム入手２）。
## 数据资源（ItemData.pickup_sound）与拾取点（ItemPickupPoint.pickup_sound）留空时回退到这里。
@export_file("*.wav", "*.ogg", "*.mp3") var default_pickup_sfx_path: String = "res://sound/bio1_アイテム入手２.ogg"

## 音频服务实例（`_ready` 创建）。
var _audio_service: AudioService = null


## 音乐音量 0–100（代理到 AudioService，保持 `Global.music_volume` 读写语义）。
var music_volume: int:
	get:
		return _audio_service.music_volume if _audio_service != null else 80
	set(v):
		if _audio_service != null:
			_audio_service.music_volume = v


## 音效音量 0–100（代理到 AudioService）。
var sfx_volume: int:
	get:
		return _audio_service.sfx_volume if _audio_service != null else 80
	set(v):
		if _audio_service != null:
			_audio_service.sfx_volume = v


## ── 收藏馆（2026-10-23）──
## 「拿到过」的物品 id 集合。**跨存档全局**（收藏馆属于元进度，不清档），
## 落在 config.json 的 `collection_ids` 里，掉落/购买/调试召唤一旦入包就记一笔。
## 只记 id，不记数量 —— 界面按 `ItemCatalogData.ENTRIES` 全表对照，命中才显示。
var collection_ids: PackedStringArray = []


func mark_collected(item_id: String) -> void:
	if item_id.is_empty() or collection_ids.has(item_id):
		return
	collection_ids.append(item_id)
	save_config()


func has_collected(item_id: String) -> bool:
	return collection_ids.has(item_id)


## BGS（环境音）音量 0–100（代理到 AudioService）。地图里的 `BGS` 节点走 "BGS" 总线。
var bgs_volume: int:
	get:
		return _audio_service.bgs_volume if _audio_service != null else 80
	set(v):
		if _audio_service != null:
			_audio_service.bgs_volume = v


## 播放拾取音效（override 优先，否则全局默认）。
func play_pickup_sfx(override: AudioStream = null, pitch: float = 1.0) -> void:
	if _audio_service != null:
		_audio_service.play_pickup_sfx(override, pitch)


## 播放音效（带并发限制 + voice stealing）。pos/positional/at_position/volume_db 语义见 AudioService。
func play_sfx_managed(stream: AudioStream, parent: Node, positional: bool = false, pitch: float = 1.0,
		at_position: Vector2 = Vector2.INF, volume_db: float = 0.0) -> void:
	if _audio_service != null:
		_audio_service.play_sfx_managed(stream, parent, positional, pitch, at_position, volume_db)


## 播放玩家音效：单机/联机同一入口。联机中「非本机玩家」的声音自动走 2D 定位，
## 按与本地玩家的距离衰减（详见 AudioService.play_player_sfx）。
func play_player_sfx(stream: AudioStream, player_node: Node, pitch: float = 1.0,
		volume_db: float = 0.0) -> void:
	if _audio_service != null:
		_audio_service.play_player_sfx(stream, player_node, pitch, volume_db)


## 播放界面窗口音效。kind = "cursor" | "confirm" | "cancel"。
func play_ui_sfx(kind: String, override_path: String = "") -> void:
	if _audio_service != null:
		_audio_service.play_ui_sfx(kind, override_path)


# ═══════════════════════════════════════
# 物品使用表现：全屏闪烁（2026-10-23）
# ═══════════════════════════════════════
## 治疗品 / 辅助品「用掉了」的统一视觉反馈。颜色与时长由 `ItemData.use_flash_color` /
## `use_flash_duration` 逐物品决定，这里只负责画。
##
## 层级取 88：在 UI（HUD 通常 90+ 之外的部分）之上、黑幕(90)/ED(95)/章节总结(100) 之下，
## 既盖住世界画面，又不会糊住过场字幕。节点挂在 Global（autoload）下，跨场景常驻不泄漏。
@export_group("物品使用表现")
## 使用音效的全局默认（ItemData.use_sound 留空时使用）。
@export var default_item_use_sound: AudioStream = preload("res://sound/回復1.ogg")
## 闪烁峰值不透明度上限；ItemData.use_flash_color 的 alpha 会再乘这个值。
@export_range(0.0, 1.0, 0.01) var item_use_flash_peak_alpha: float = 0.38

var _item_flash_layer: CanvasLayer = null
var _item_flash_rect: ColorRect = null
var _item_flash_tween: Tween = null


## 全屏闪一下。duration <= 0 直接忽略（等价「本物品不闪」）。
func flash_screen(color: Color, duration: float = 0.3) -> void:
	if duration <= 0.0:
		return
	_ensure_item_flash()
	if _item_flash_rect == null:
		return
	if _item_flash_tween != null and _item_flash_tween.is_valid():
		_item_flash_tween.kill()
	var peak: float = clampf(item_use_flash_peak_alpha, 0.0, 1.0) * clampf(color.a, 0.0, 1.0)
	_item_flash_rect.color = Color(color.r, color.g, color.b, 0.0)
	_item_flash_rect.visible = true
	var fade_in: float = minf(duration * 0.25, 0.08)
	_item_flash_tween = create_tween()
	_item_flash_tween.tween_property(_item_flash_rect, "color:a", peak, fade_in)
	_item_flash_tween.tween_property(_item_flash_rect, "color:a", 0.0, maxf(duration - fade_in, 0.01))
	_item_flash_tween.tween_callback(_on_item_flash_done)


func _on_item_flash_done() -> void:
	if is_instance_valid(_item_flash_rect):
		_item_flash_rect.visible = false


## 惰性建节点：没人用物品时零成本（不占 CanvasLayer 绘制）。
func _ensure_item_flash() -> void:
	if is_instance_valid(_item_flash_rect):
		return
	_item_flash_layer = CanvasLayer.new()
	_item_flash_layer.name = "ItemUseFlashLayer"
	_item_flash_layer.layer = 88
	add_child(_item_flash_layer)
	_item_flash_rect = ColorRect.new()
	_item_flash_rect.name = "ItemUseFlash"
	_item_flash_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_item_flash_rect.color = Color(1.0, 1.0, 1.0, 0.0)
	_item_flash_rect.visible = false
	_item_flash_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_item_flash_layer.add_child(_item_flash_rect)


func _ensure_audio_buses() -> void:
	if _audio_service != null:
		_audio_service.ensure_audio_buses()


## 节点入树时只对音频播放器做一次极轻量判断（其余节点立即返回）。
func _on_node_added_route_bgs(node: Node) -> void:
	if _audio_service == null:
		return
	if node is AudioStreamPlayer or node is AudioStreamPlayer2D:
		_audio_service.route_bgs_player(node)


## 地图载入后把作者摆的 `BGS` 播放器统一挂到 BGS 总线；返回修正数量。
## 通常不需要手动调用（node_added 已覆盖），留作地图热重载/工具场景的显式入口。
func route_map_bgs(root: Node) -> int:
	if _audio_service == null:
		return 0
	return _audio_service.route_bgs_players(root)


func _apply_volume() -> void:
	if _audio_service != null:
		_audio_service.apply_volume()


func set_music_volume(pct: int) -> void:
	if _audio_service != null:
		_audio_service.set_music_volume(pct)


func set_sfx_volume(pct: int) -> void:
	if _audio_service != null:
		_audio_service.set_sfx_volume(pct)


func set_bgs_volume(pct: int) -> void:
	if _audio_service != null:
		_audio_service.set_bgs_volume(pct)


func set_facing_lock_mode(mode: int) -> void:
	facing_lock_mode = clampi(mode, 0, 1)
	save_config()


## 物品获取 / 替换的交互方式（false = 点一下，true = 按住）。持久化到 config.json。
func set_pickup_hold_mode(on: bool) -> void:
	pickup_hold_mode = on
	save_config()


## 设置页显示用文本。
func pickup_hold_label() -> String:
	return "按住" if pickup_hold_mode else "点击一下"


## ── 灯光 / 影子设置的写入口（2026-11-04）──
## 全部立即写盘并**即时生效**：NightOverlay 每帧读这些字段，不需要重开地图。
func set_light_static(on: bool) -> void:
	light_static = on
	save_config()


func set_char_shadows(on: bool) -> void:
	char_shadows = on
	save_config()


func set_light_occluders(on: bool) -> void:
	light_occluders = on
	save_config()


## 设置影子质量档位（0 低 / 1 中 / 2 高）。
func set_shadow_quality(quality: int) -> void:
	shadow_quality = clampi(quality, 0, 2)
	save_config()


## 按方向循环切换影子质量（设置页左右键用）。delta = ±1。
func cycle_shadow_quality(delta: int) -> void:
	shadow_quality = posmod(shadow_quality + delta, 3)
	save_config()


## 右下角智能按键提示开关（持久化到 config.json）。
func set_show_action_hints(on: bool) -> void:
	show_action_hints = on
	save_config()


## 设置页显示用文本。
func action_hints_label() -> String:
	return "显示" if show_action_hints else "隐藏"


# ═══════════════════════════════════════
# 大厅音乐（2026-09-13 用户需求）
# ═══════════════════════════════════════
## 【2026-10-08 拆分】实现已并入 AudioService；这里保留同名转发门面。
## 选角色 / 选战役 / 选难度三个界面共用一首 BGM：播放器挂在 autoload 上，
## 切界面不释放 → 音乐连续不断；难度确认（正式开局）时 stop。
const LOBBY_MUSIC_PATH: String = AudioService.LOBBY_MUSIC_PATH

## 播放大厅音乐。幂等：已在播同曲时直接返回（切界面不会重头播）。
## 播放大厅音乐。`path_override` 非空时用该曲（操作说明界面 2026-10-31 起用自己的 BGM）。
func play_lobby_music(path_override: String = "", volume_db: float = 0.0) -> void:
	if _audio_service != null:
		_audio_service.play_lobby_music(path_override, volume_db)


## 停止大厅音乐（难度确认 / 回标题等正式离开大厅时调用）。
func stop_lobby_music() -> void:
	if _audio_service != null:
		_audio_service.stop_lobby_music()


# ═══════════════════════════════════════
# 尸体管理
# ═══════════════════════════════════════

func register_corpse(corpse: Node2D) -> void:
	corpse_list.append(corpse)
	print("[Global] 尸体注册: 当前 %d 具（上限 %d）" % [corpse_list.size(), max_corpses])
	if corpse_list.size() > max_corpses:
		_cleanup_corpses()


## 尸体淡出结束后的摘除（2026-09-16：尸体改为「3 秒生命周期」，见 enemy._start_corpse_lifecycle）。
## 不摘除也不会出错（_cleanup_corpses 会剔除失效引用），但会让列表堆积无效项、虚增计数。
func unregister_corpse(corpse: Node2D) -> void:
	corpse_list.erase(corpse)


func _cleanup_corpses() -> void:
	var valid_corpses: Array = []
	for corpse: Variant in corpse_list:
		if corpse == null:
			continue
		if not is_instance_valid(corpse):
			continue
		if corpse is Node2D:
			valid_corpses.append(corpse)
		else:
			continue

	var overflow: int = maxi(0, valid_corpses.size() - max_corpses)
	if overflow <= 0:
		corpse_list = valid_corpses
		return

	var remove_count: int = mini(corpses_to_remove, overflow)
	print("[Global] 尸体超限！移除最旧 %d 具..." % remove_count)
	for i: int in range(remove_count):
		var corpse: Node2D = valid_corpses[i] as Node2D
		if corpse and is_instance_valid(corpse):
			corpse.queue_free()
	valid_corpses = valid_corpses.slice(remove_count)
	corpse_list = valid_corpses


# ═══════════════════════════════════════
# 游戏初始化
# ═══════════════════════════════════════

func init_new_game() -> void:
	# 成就：新战役开始 → 载入进度、重置本局统计（无伤/不存档/用时都从这里算）
	ACHIEVEMENTS.begin_campaign()
	# 座位表为空时 Players.get_active_state() 会懒创建座位 0（のび太，单角色回退模式），
	# 所以旧实现那条独立的「回退分支」不再需要 —— 两条初始化路径已统一。
	Players.get_active_state()
	Players.active_seat_index = 0
	# 新游戏不得继承上一局的 checkpoint（否则死亡重载会回到上一局的安全屋）
	checkpoint.clear()
	gold = 0
	corpse_list.clear()
	quest_flags.clear()
	seen_safehouse_dialogues.clear()
	map_pickup_rolls.clear()
	# 战役累计统计（终章 ED 排名用）同步清零
	var chapter_stats: Node = get_node_or_null("/root/ChapterStats")
	if chapter_stats and chapter_stats.has_method("reset_campaign"):
		chapter_stats.reset_campaign()
	## 竞速 / 总统计（2026-11-10）：本局从这里开始记账，ED 或回标题时结算。
	begin_run()
	## 本局尸潮曲目：**开局抽一次**（一局固定一首，见 `horde_music_track`）。
	## 池子归 Director 管（它会按 DirectorConfig 解析），所以抽签入口也在它那儿。
	var director: Node = get_node_or_null("/root/Director")
	if director != null and director.has_method("roll_new_run_horde_track"):
		director.call("roll_new_run_horde_track")
	print("[Global] 新游戏初始化完成 座位=%d %s" % [
		Players.seat_count(), Players.get_active_state().describe(),
	])


func try_load_or_init() -> void:
	# checkpoint 的恢复**只**由死亡重载路径（player._reload_from_save）显式调用，
	# 这里不再代劳 —— 否则每次进安全屋都会把队伍回滚到上一个 capture 点：
	# 座位/操控角色/HP/装备全部退回，用户表现为「进安全屋后我选的角色变了」（2026-09-13 回归）。
	# 座位表不是「菜单/存档/checkpoint 填出来的」才初始化新游戏；
	# 否则保留当前内存状态（从菜单流程过来 / 死亡重载但从未进入过安全屋）。
	# 用 seats_authored 而不是 seat_count()==0 判断 —— 因为任何一次对 Global
	# per-player shim 属性的读取都会触发座位懒创建，seat_count() 不可靠。
	if not Players.seats_authored:
		init_new_game()
	else:
		print("[Global] try_load_or_init: 保留当前状态 | 座位=%d %s" % [
			Players.seat_count(), Players.get_active_state().describe(),
		])

## 成就系统入口（**preload 常量而不是 class_name**：本项目 class_name 不进全局类缓存，
## 跨文件按名字引用会在 headless / 导出时报 Parse Error —— 见 MEMORY「class_name 不跨文件」）。
const ACHIEVEMENTS := preload("res://script/achievements.gd")
