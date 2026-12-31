extends Node

const SCREEN_SHAKE := preload("res://script/screen_shake.gd")

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

# @trace SCENE-002
const MAP_LOCATOR = preload("res://script/map/map_locator.gd")
const FINALE_NETWORK_SERVICE := preload("res://script/network/finale_network_service.gd")

## 独立撤离协议；RPC 留在本节点以维持稳定的联机场景路径。
var _finale_service: Variant = null

## ── 架构定位 ──
## 系统：联机世界 ｜ 层：网络（Node，场景内）
## 联机：Host 全量权威模拟
## 职责：联机世界：Host 权威模拟移动/战斗/拾取/复活，Client 只提交输入并渲染快照；禁用 MultiplayerSpawner/Synchronizer。
## 依赖：Net、Players、PlayerState、敌人/子弹/掉落物实体、快照插值

## 第一阶段联机世界：Host 全量权威移动，客户端只提交输入并渲染快照。
##
## 禁止使用 MultiplayerSpawner / MultiplayerSynchronizer；所有实体均由可靠 RPC 显式
## spawn/despawn，位置快照通过 unreliable_ordered 广播。
##
## 【阅读地图 / 数据流】
## - _ready()、_process()：按 Host/Client 分支初始化，并调度输入、模拟、快照与定期重同步；
## - submit_input() 及 attack/reload/throw/pickup 等 request RPC：Client 只能提交“操作意图”；
## - _host_*：唯一会改变 HP、弹药、背包、敌人、子弹、掉落物与复活进度的权威模拟；
## - *_snapshot / spawn_* / despawn_* RPC：Host 将权威结果复制为 Client 的表现状态；
## - _try_host_pickup()：掉落物事务的唯一提交点，先验证距离/归属/槽位，再修改 PlayerState 并广播；
## - 安全门、场景 ready 与 _scene_transitioning：跨图期间关闭旧节点的通信窗口。
##
## 重要边界：Client 可以做本地镜头和动画预测，但不能决定伤害、资源路径、武器参数或库存。
## NetworkManager 管连接与跨图 PlayerState；本节点只管理“当前场景”的实体引用，换图后会被释放。

const PLAYER_SCENE: PackedScene = preload("res://object/player.tscn")
const BULLET_SCENE: PackedScene = preload("res://object/bullet.tscn")
## 锁定打击（便携式地对空导弹）：Host 生成权威版，Client 生成纯表现版（见 lock_on_strike.gd）
const LOCK_ON_STRIKE := preload("res://script/lock_on_strike.gd")
const ENEMY_SCENE: PackedScene = preload("res://object/enemy.tscn")
const PICKUP_SCENE: PackedScene = preload("res://object/weapon_pickup.tscn")
## 武器拾取物脚本（静态工具：落点避让 find_free_drop_position 等）
const PICKUP_SCRIPT := preload("res://script/weapon_pickup.gd")
## 落点避墙工具（2026-09-25）：用 preload 常量而不是全局类名调用 ——
## 新建脚本的 class_name 要等编辑器重扫才会写进 global_script_class_cache，
## headless 跑用例时那份缓存是旧的，按类名引用会直接 Parse Error。
const SPOT_RESOLVER := preload("res://script/director/spawn_spot_resolver.gd")
## 命中判据工具（preload 常量，不用 class_name —— 见该文件头说明）。
const HitResolver := preload("res://script/hit_resolver.gd")
const HEALING_PICKUP_SCENE: PackedScene = preload("res://object/healing_pickup.tscn")
## 关键道具拾取物（2026-11-28）：kind = "key_item"，走同一套 Host 权威拾取事务。
const KEY_ITEM_PICKUP_SCENE: PackedScene = preload("res://object/key_item_pickup.tscn")
## 油桶掉落物（2026-11-21）：独立于 ItemData 的搬运物，掉落物快照 kind = "oil"
const OIL_BARREL_SCENE: PackedScene = preload("res://object/oil_barrel.tscn")
## 地图弹药补给节点类型白名单：上行只收节点路径，不能接受客户端指定补给量或资源。
const AMMO_SUPPLY_SCRIPT := preload("res://script/ammo_supply.gd")
## 互动开关（派生自 MoveNode）。2026-10-31：补齐它在联机下的 Host 权威通道（E1）。
const INTERACTIVE_SWITCH_SCRIPT := preload("res://script/director/interactive_switch_node.gd")
## 联机资源白名单（2026-10-08 拆分）：真源已移到 script/network_whitelist.gd。
## 这里保留**同名 const 转发别名** —— net_regression_harness.gd 子类直接引用
## NETWORK_KNIFE / NETWORK_WEAPONS 等常量，别名保证其零改动。
const Whitelist := preload("res://script/network_whitelist.gd")

const NETWORK_SPRAY: ItemData = Whitelist.NETWORK_SPRAY
## 投掷瞄准距离的**起步/兜底**格数（2026-11-01 用户要求 3 → 2）。
## 必须与 `PlayerThrowableState.DEFAULT_RANGE` 保持一致：这里是联机中继/快照缺失时
## 客户端预测用的兜底值，两边不一致会出现"按下去先跳一格"。
const THROW_RANGE_DEFAULT: int = 2
## ⚠ 2026-10-24：`NETWORK_PILLS` 随 `object/item_pills.tres` 的删除一并移除
##（该常量只剩镜像，无其它引用点）。
const NETWORK_HEALINGS: Dictionary = Whitelist.NETWORK_HEALINGS
const NETWORK_SUPPORTS: Dictionary = Whitelist.NETWORK_SUPPORTS

const NETWORK_PISTOL: WeaponData = Whitelist.NETWORK_PISTOL
const NETWORK_KNIFE: WeaponData = Whitelist.NETWORK_KNIFE
const NETWORK_RIFLE: WeaponData = Whitelist.NETWORK_RIFLE
const NETWORK_SMG: WeaponData = Whitelist.NETWORK_SMG
const NETWORK_SHOTGUN: WeaponData = Whitelist.NETWORK_SHOTGUN
const NETWORK_SNIPER: WeaponData = Whitelist.NETWORK_SNIPER
const NETWORK_MAGNUM: WeaponData = Whitelist.NETWORK_MAGNUM
const NETWORK_LAUNCHER: WeaponData = Whitelist.NETWORK_LAUNCHER
const NETWORK_ROCKET: WeaponData = Whitelist.NETWORK_ROCKET
const NETWORK_BOWGUN: WeaponData = Whitelist.NETWORK_BOWGUN
const NETWORK_LAUNCHER_ACID: WeaponData = Whitelist.NETWORK_LAUNCHER_ACID
const NETWORK_LAUNCHER_ICE: WeaponData = Whitelist.NETWORK_LAUNCHER_ICE
const NETWORK_LAUNCHER_THUNDER: WeaponData = Whitelist.NETWORK_LAUNCHER_THUNDER
const NETWORK_FRYSPAN: WeaponData = Whitelist.NETWORK_FRYSPAN
const NETWORK_BAT: WeaponData = Whitelist.NETWORK_BAT
const NETWORK_WEAPONS: Dictionary = Whitelist.NETWORK_WEAPONS

const NETWORK_GRENADE: ThrowableData = Whitelist.NETWORK_GRENADE
const NETWORK_MOLOTOV: ThrowableData = Whitelist.NETWORK_MOLOTOV
const NETWORK_FLASH: ThrowableData = Whitelist.NETWORK_FLASH
const NETWORK_THROWABLES: Dictionary = Whitelist.NETWORK_THROWABLES

const NETWORK_SPECIAL_GREEN: SpecialEnemyData = Whitelist.NETWORK_SPECIAL_GREEN
const NETWORK_SPECIAL_TYRANT: SpecialEnemyData = Whitelist.NETWORK_SPECIAL_TYRANT
const NETWORK_SPECIAL_HUNTER: SpecialEnemyData = Whitelist.NETWORK_SPECIAL_HUNTER
const NETWORK_SPECIAL_HUNTER_BETA: SpecialEnemyData = Whitelist.NETWORK_SPECIAL_HUNTER_BETA
const NETWORK_SPECIAL_HUNTER_GAMMA: SpecialEnemyData = Whitelist.NETWORK_SPECIAL_HUNTER_GAMMA
const NETWORK_SPECIAL_WITCH: SpecialEnemyData = Whitelist.NETWORK_SPECIAL_WITCH
const NETWORK_SPECIALDEMOS: SpecialEnemyData = Whitelist.NETWORK_SPECIALDEMOS
const NETWORK_SPECIALS: Dictionary = Whitelist.NETWORK_SPECIALS

const NETWORK_VARIANT_MALE: ZombieVariant = Whitelist.NETWORK_VARIANT_MALE
const NETWORK_VARIANT_FEMALE: ZombieVariant = Whitelist.NETWORK_VARIANT_FEMALE
const NETWORK_VARIANT_STUDENT: ZombieVariant = Whitelist.NETWORK_VARIANT_STUDENT
const NETWORK_VARIANT_CHUNEN: ZombieVariant = Whitelist.NETWORK_VARIANT_CHUNEN
const NETWORK_VARIANT_SHIKAN: ZombieVariant = Whitelist.NETWORK_VARIANT_SHIKAN
const NETWORK_VARIANT_JOSHI: ZombieVariant = Whitelist.NETWORK_VARIANT_JOSHI
const NETWORK_VARIANT_JIKKENTAI: ZombieVariant = Whitelist.NETWORK_VARIANT_JIKKENTAI
const NETWORK_VARIANT_KENKYUIN: ZombieVariant = Whitelist.NETWORK_VARIANT_KENKYUIN
const NETWORK_VARIANT_SHOKUIN: ZombieVariant = Whitelist.NETWORK_VARIANT_SHOKUIN
const NETWORK_VARIANT_KUNRENSEI: ZombieVariant = Whitelist.NETWORK_VARIANT_KUNRENSEI
const NETWORK_VARIANT_STUDENT_2: ZombieVariant = Whitelist.NETWORK_VARIANT_STUDENT_2
const NETWORK_VARIANT_JOSHI_2: ZombieVariant = Whitelist.NETWORK_VARIANT_JOSHI_2
const NETWORK_VARIANT_KUNRENSEI_2: ZombieVariant = Whitelist.NETWORK_VARIANT_KUNRENSEI_2
const NETWORK_VARIANT_KUNRENSEI_3: ZombieVariant = Whitelist.NETWORK_VARIANT_KUNRENSEI_3
const NETWORK_VARIANT_KUNRENSEI_4: ZombieVariant = Whitelist.NETWORK_VARIANT_KUNRENSEI_4
const NETWORK_VARIANT_KUNRENSEI_5: ZombieVariant = Whitelist.NETWORK_VARIANT_KUNRENSEI_5
const NETWORK_VARIANT_KUNRENSEI_FEMALE: ZombieVariant = Whitelist.NETWORK_VARIANT_KUNRENSEI_FEMALE
const NETWORK_VARIANT_KUNRENSEI_FEMALE_2: ZombieVariant = Whitelist.NETWORK_VARIANT_KUNRENSEI_FEMALE_2
const NETWORK_VARIANT_KUNREN_HEISHI: ZombieVariant = Whitelist.NETWORK_VARIANT_KUNREN_HEISHI
const NETWORK_VARIANT_KUNREN_HEISHI_2: ZombieVariant = Whitelist.NETWORK_VARIANT_KUNREN_HEISHI_2
const NETWORK_VARIANT_KUNREN_HEISHI_3: ZombieVariant = Whitelist.NETWORK_VARIANT_KUNREN_HEISHI_3
const NETWORK_VARIANT_BUKEI: ZombieVariant = Whitelist.NETWORK_VARIANT_BUKEI
const NETWORK_VARIANT_TOKKEI: ZombieVariant = Whitelist.NETWORK_VARIANT_TOKKEI
const NETWORK_VARIANT_TOKKEI_YELLOW: ZombieVariant = Whitelist.NETWORK_VARIANT_TOKKEI_YELLOW
const NETWORK_VARIANT_TOKKEI_BLACK: ZombieVariant = Whitelist.NETWORK_VARIANT_TOKKEI_BLACK
const NETWORK_VARIANT_HEISHI: ZombieVariant = Whitelist.NETWORK_VARIANT_HEISHI
const NETWORK_VARIANT_MAID: ZombieVariant = Whitelist.NETWORK_VARIANT_MAID
const NETWORK_VARIANT_CHUSEI_1: ZombieVariant = Whitelist.NETWORK_VARIANT_CHUSEI_1
const NETWORK_VARIANT_CHUSEI_2: ZombieVariant = Whitelist.NETWORK_VARIANT_CHUSEI_2
const NETWORK_VARIANT_KUNREN_JIKKENTAI: ZombieVariant = Whitelist.NETWORK_VARIANT_KUNREN_JIKKENTAI
const NETWORK_VARIANT_OSSAN: ZombieVariant = Whitelist.NETWORK_VARIANT_OSSAN
const NETWORK_VARIANT_KYOKA: ZombieVariant = Whitelist.NETWORK_VARIANT_KYOKA
const NETWORK_VARIANT_RUNNER: ZombieVariant = Whitelist.NETWORK_VARIANT_RUNNER
const NETWORK_VARIANT_TANK: ZombieVariant = Whitelist.NETWORK_VARIANT_TANK
const NETWORK_VARIANTS: Dictionary = Whitelist.NETWORK_VARIANTS
## 快照节拍说明：
## - Host 每帧运行真实玩家、敌人、子弹和伤害逻辑。
## - Client 只提交输入，并接收 Host 的表现数据。
## - 两条高频路径（2026-10-01 起**同为 60Hz**）：
##   ① 玩家状态 `player_position_snapshot`（最多29字段的紧凑数组，超预算时省略低频字段）；
##   ② 敌人/世界表现 `player_snapshot`（敌人为主，**玩家状态不再重复发** —— 合并成一个大包
##      会超过 ENet MTU，所以刻意分成两条RPC，并使用独立ENet channel）。
## - 高频快照使用 unreliable_ordered，因为旧位置没有保存价值；可靠快照只用于
##   首次进图、掉落物变化、实体列表收敛等结构性同步。
## 作者摆的「玩家出生槽位」脚本（2026-09-26 用户需求）。
## 用 preload 常量做类型判定 —— 新建脚本的 class_name 要等编辑器重扫才进全局类缓存。
const PLAYER_SPAWN_SLOT := preload("res://script/director/player_spawn_slot.gd")

## 本场景作者摆的玩家出生槽位：槽位号(1~4) → 全局坐标。场景初始化时收集一次。
var _player_spawn_slots: Dictionary = {}
## 本次进图是否应用了"传送抵达点" —— 应用了就**不使用槽位**：
## 槽位表达"关卡起点"，而抵达点是"从楼梯/安全门上来时站哪"，后者优先。
var _arrival_applied: bool = false

## 本场景初始化期间"已经分配给某个玩家"的补位落点（2026-09-26）。
## 用途：分配下一个玩家的落点时把它们排除掉。
## ⚠ 不能只依赖物理探测 —— 刚 `add_child` 的碰撞体在**当帧**可能还没进物理空间，
## 于是第二名玩家会和第一名落在同一格（引擎要过几帧才把两人推开）。
var _spawn_assignments: Array[Vector2] = []
## 敌人快照频率（2026-10-01 用户拍板 40 → **60Hz**）：代价是敌人流量 +50%，
## 换来的是远端敌人延迟从 ~55ms 降到 ~37ms 且更顺 —— 用户明确要求"最好让玩家感觉不到延迟"。
## ⚠ 本常量现在是**敌人/世界快照**的频率；玩家状态走下面 60Hz 的专用路径（两者已同频，
## 但仍是两条独立 RPC，玩家状态不在本路径里重复发，见 _physics_process 的说明）。
const SNAPSHOT_INTERVAL := 1.0 / 60.0
const PLAYER_SNAPSHOT_INTERVAL := 1.0 / 60.0
const LOCAL_INPUT_INTERVAL := 1.0 / 60.0
const RELIABLE_WORLD_RESYNC_INTERVAL := 2.0
const SPAWN_SEPARATION := 56.0
## 热路径只传位置与必要表现字段；昵称/角色/装备结构应由可靠状态承载。
## 当前先以稳定字节上限保护四人局，超过预算时丢弃低频字段而不改变权威状态。
const PLAYER_HOT_ROW_MAX_BYTES := 320
## Host 连续收不到 Client 输入时，停止沿用旧方向；避免短暂断流期间继续向前走，
## 让恢复后的权威位置一次性把本地预测拉回。
const REMOTE_INPUT_TIMEOUT_SECONDS := 0.20


# ═══════════════════════════════════════
# 调试热键（Ctrl+R 集结 / Ctrl+H 全体满血+复活）—— 2026-09-26 用户需求
# ═══════════════════════════════════════
#
# 触发口在 script/debug_host_hotkeys.gd（Global 动态挂载）；**权威结算一律在本文件**，
# 因为玩家坐标与生死都是 Host 权威数据。Client 侧不改任何权威状态：
# 位置与 HP 由常规快照（玩家 60Hz）回灌，只有"硬吸附"需要一次专门 RPC
# —— 否则客户端本地预测会把自己平滑地"滑"过去而不是瞬移。

## 集结时围绕主机排开的小环（px）。第一位落在正旁边，后续依次换方位，避免多人叠在一点。
const DEBUG_GATHER_OFFSETS: Array[Vector2] = [
	Vector2(56.0, 0.0), Vector2(-56.0, 0.0), Vector2(0.0, 56.0), Vector2(0.0, -56.0),
]


## Host：把其他玩家硬瞬移到自己身边（绕自己排开 + 自动避墙）。返回实际瞬移人数。
func debug_gather_players_to_host() -> int:
	if not net.is_host:
		return 0
	var host_id: int = int(net.my_peer_id)
	var host_node := _player_node(_players.get(host_id, {}) as Dictionary)
	if not is_instance_valid(host_node):
		return 0
	var base: Vector2 = host_node.global_position
	var moved: int = 0
	for value: Variant in _players.keys():
		var peer_id: int = int(value)
		if peer_id == host_id:
			continue
		var entry: Dictionary = _players[peer_id]
		var node := _player_node(entry)
		if not is_instance_valid(node):
			continue
		var wanted: Vector2 = base + DEBUG_GATHER_OFFSETS[moved % DEBUG_GATHER_OFFSETS.size()]
		## 落点避墙（与传送/补位同一套工具）：撞到物理层就挪到最近的空位，别把队友瞬进墙里。
		var target: Vector2 = SPOT_RESOLVER.resolve(node, wanted)
		if node.has_method("debug_hard_teleport"):
			node.call("debug_hard_teleport", target)
		else:
			node.global_position = target
		var state := entry.get("state") as PlayerState
		if state != null:
			state.position = target
		entry["input"] = Vector2.ZERO
		entry["moving"] = false
		entry["walking"] = false
		_players[peer_id] = entry
		## 只发给"被移动的那位"：其他客户端通过常规快照看到他的新位置（远端本来就走插值）。
		## ⚠ 必须传 **2 个参数**：`debug_snap_player` 的签名是 (target_peer_id, position)。
		## 旧实现只传了 position → 引擎在接收端直接报
		## 「Method expected 2 argument(s), but called with 1」并弹报错界面（用户实测）。
		## 接收方就是 peer_id 自己，故第一个参数即 peer_id。
		debug_snap_player.rpc_id(peer_id, peer_id, target)
		moved += 1
	print("[DebugHotkey] HOST_GATHER moved=%d base=%s" % [moved, str(base.round())])
	return moved


## Host → 被移动的 Client：硬吸附到权威坐标（清掉本地预测的插值目标）。
@rpc("authority", "call_remote", "reliable")
func debug_snap_player(target_peer_id: int, position: Vector2) -> void:
	if net.is_host:
		return
	var node := _player_node(_players.get(target_peer_id, {}) as Dictionary)
	if not is_instance_valid(node):
		return
	if node.has_method("debug_hard_teleport"):
		node.call("debug_hard_teleport", position)
	else:
		node.global_position = position
	print("[DebugHotkey] CLIENT_SNAP peer=%d pos=%s" % [target_peer_id, str(position.round())])


## Host：全体玩家满血 + 复活（倒地与真死亡都拉起来，并收掉进行中的救援尝试）。
## 返回处理的玩家数。表现侧统一走 apply_network_revive_state —— 它本身就是
## "清 _is_dying / 复位死亡相位 / 恢复移动碰撞与受击区 / set_network_downed(false)" 的完整复位。
func debug_heal_all_players() -> int:
	if not net.is_host:
		return 0
	var healed: int = 0
	for value: Variant in _players.keys():
		var peer_id: int = int(value)
		var entry: Dictionary = _players[peer_id]
		var state := entry.get("state") as PlayerState
		if state == null:
			continue
		var hp: float = state.get_max_hp()
		state.current_hp = hp
		entry["downed"] = false
		entry["dead"] = false
		entry["downed_hp"] = DOWNED_BLEED_HP
		entry["bleed_ratio"] = -1.0
		entry["revive_progress"] = 0.0
		_players[peer_id] = entry
		## 指向该玩家的救援尝试一并收掉：倒地标记已清，留着会在下一帧刷多余的 CANCEL 日志。
		for reviver: Variant in _revive_attempts.keys().duplicate():
			var attempt: Dictionary = _revive_attempts[reviver]
			if int(attempt.get("target", 0)) == peer_id:
				_revive_attempts.erase(reviver)
		var node := _player_node(entry)
		if is_instance_valid(node):
			node.apply_network_revive_state(hp)
			_update_network_revive_indicator(node, 0.0)
		healed += 1
	print("[DebugHotkey] HOST_HEAL_ALL players=%d" % healed)
	return healed


## 当前场景的玩家表：peer_id → {node, state, input, walking, moving, ...}。
## node 是临时场景节点；state 是 Host 的 PlayerState（跨图持久化副本在 Net 中），
## input 仅保存客户端最近一次意图，绝不可把它当作已验证的游戏结果。
var _players: Dictionary = {} # peer_id -> {node, state, input, walking, moving}
## 敌人表：Host 生成的稳定 entity_id → 当前场景节点及可重建资料。Client 只按 id 应用快照。
var _enemies: Dictionary = {} # entity_id -> {node, scene_path}
var _next_enemy_id := 1
## 已用可靠 RPC 广播过死亡的敌人 entity_id。紧凑快照会跳过尸体，死亡必须
## 主动广播，否则 Client 要等 2 秒一次的可靠重同步才看到尸体表现。
var _announced_dead_enemy_ids: Dictionary = {}
## 掉落物表：稳定 pickup_id → 武器或治疗/投掷物节点。所有拾取都必须由 Host 提交并广播变化，
## 这样多个 Client 同时按键也只会有一个获准拿到物品。
var _pickups: Dictionary = {} # pickup_id -> weapon/throwable pickup Node2D
var _next_pickup_id := 1
## 仅向已创建本场景 NetworkWorld 并报告 ready 的 Client 发送场景 RPC。
var _ready_client_peers: Dictionary = {}
## 客户端预置掉落物按场景相对路径缓存，可靠快照必须复用原节点，
## 否则主机删除后会留下未纳入 _pickups 的旧可见节点。
var _client_preplaced_pickups_by_path: Dictionary = {}

## 剧情机关 flag 是否已向 Host 拉取过全量（客户端首个世界快照后触发一次）
var _quest_flags_synced: bool = false
## 已确认安全门路径 -> true；Host 只跟踪最后一次有效确认的门，并权威统计到门人数。
var _safe_door_ready: Dictionary = {}
var _door_ready_status: Dictionary = {}
## 子弹表：稳定 bullet_id → 表现节点。命中和伤害由 Host 计算；Client 的同名节点只负责看见轨迹。
var _bullets: Dictionary = {} # bullet_id -> Bullet Node2D
var _next_bullet_id := 1
## 攻击冷却按「玩家 + Host 当前武器」独立记录，避免切换武器后互相影响。
var _last_attack_msec: Dictionary = {}
## 每个 attack_key 上一次用的是第几段近战（1/2）。冷却时长按段取（2026-10-26 两连击）。
var _last_attack_stage: Dictionary = {}
## 近战连击窗口：peer_id -> {"weapon_id": String, "open_msec": int, "close_msec": int}。
## 第一击结算后登记；窗口内再收到一次攻击请求 → 允许一次第二击（Host 权威，客户端不许自判）。
var _host_melee_combo_window: Dictionary = {}
## Host 记录会锁定攻击输入的短时战斗动作（目前用于装填，单位为 Time.get_ticks_msec）。
var _combat_busy_until_msec: Dictionary = {}
## peer_id -> {"held": bool, "aiming": bool, "range": int}; Host 是唯一写入者。
var _network_throwable_state: Dictionary = {}
## 投掷瞄准的本地镜像（2026-11-03：操作方式对齐单机 PlayerThrowableState）：
## 按住 Z 超过 0.20s → 落点压回最低；重复按同一方向键 → 落点推远一格。
var _throw_aim_hold: float = 0.0
var _throw_range_reset: bool = false
var _throw_last_dir: Vector2 = Vector2.ZERO
## reviver peer -> {"target": peer_id, "started_msec": int}; only Host advances or completes revives.
var _revive_attempts: Dictionary = {}
## peer_id -> "raising" / "lowering"; published so late snapshots never reset transition presentation.
var _weapon_transition_state: Dictionary = {}
## Client 尚未收到 Host 确认的朝向锁定意图：peer_id -> desired locked state。
var _facing_lock_requests: Dictionary = {}
const REVIVE_RANGE := 52.0
## 持续救援的**滞回距离**（2026-09-25 用户实测「有时救不了队友」）：
## 倒地玩家按设计**保留移动碰撞**（见 _update_host_downed 注释），施救时两人互相推挤、
## 倒地者还会爬行 —— 3 秒施救期间一旦漂出 REVIVE_RANGE(52px) 就会被 _update_host_revives
## **静默取消**，表现为"按了没反应 / 进度环莫名其妙归零"。
## 起救仍按 REVIVE_RANGE；只有"已在施救中"才享受放宽，不会让人隔着老远把人拉起来。
const REVIVE_HOLD_RANGE := 88.0
const REVIVE_DURATION_MSEC := 3000
const REVIVE_HP_RATIO := 0.30
## Client 长按救援期间的请求重发间隔：Host 受理是"静默拒绝"（不给回执），若只在目标
## 变化时发一次，首次被拒后整段长按再无重试机会（用户实测「按了没反应」）→ 周期重发兜底。
const REVIVE_REQUEST_RETRY_MSEC := 200
## 倒地（L4D2 式 incapacitated）：HP=0 不再直接死亡，而是先倒地 —— 躺地表现、
## 仍可按 DOWNED_CRAWL_SPEED 爬行，流血池按 DOWNED_BLEED_RATE 每秒递减，
## 耗尽后才转为真死亡（不可再救）。数值推进只发生在 Host；Client 通过快照观察。
const DOWNED_BLEED_HP := 100.0
const DOWNED_BLEED_RATE := 5.0
const DOWNED_CRAWL_SPEED := 60.0
## 团灭：全员非站立（全部倒地或死亡）→ 广播黑屏，FADE+HOLD 秒后由 Host 复用
## 既有切图协议重载本章（会话 PlayerState 满血重置）。倒地/死亡不跨场景持久化。
const WIPE_FADE_SECONDS := 2.0
const WIPE_HOLD_SECONDS := 1.0
## 救援进度环脚本。Host 与 Client 各自驱动：Host 来自权威 attempts，
## Client 来自快照 revive_progress 字段；两条路径共用同一个挂载/摘除函数。
const REVIVE_INDICATOR_SCRIPT := preload("res://script/network_revive_indicator.gd")
## 头顶名牌（1P/2P 编号 + 昵称 + 正式 HUD 血条），联机玩家实体注册时挂载。
const NAMEPLATE_SCRIPT := preload("res://script/player_nameplate.gd")
var _wipe_active := false
var _wipe_started_msec := 0
var _wipe_restart_requested := false
var _wipe_fade_overlay: ColorRect = null
var _snapshot_accumulator := 0.0
var _player_snapshot_accumulator := 0.0
var _reliable_resync_accumulator := 0.0
## Host 快照状态版本：每构建一批快照前自增，玩家热包 / 敌人分片 / 可靠全量**共用同一个
## 计数器**。三套独立计数器无法互相比较 —— 迟到的可靠全量包会覆盖更新的热状态。
var _snapshot_epoch: int = 0
var _last_player_hot_epoch: int = -1
var _last_enemy_hot_epoch: int = -1
## 同版本下已接收的敌人分片序号；分片必须共享版本但序号各不相同，否则只有第一片生效。
var _enemy_hot_epoch_chunks: Dictionary = {}
var _last_reliable_world_epoch: int = -1
## Host 版本仍全局递增；Client 按实体流独立比较，避免不同 channel 互相淘汰。
## 比本流水位旧的可靠包仍可补低频数据，但不能改动态状态或按旧列表删实体。
var _last_dynamic_epochs: Dictionary = {&"player": -1, &"enemy": -1, &"pickup": -1}
var _input_accumulator := 0.0
var _scene_path := ""
var _players_parent: Node = null
var _camera_bound_local_node: Node2D = null
var _initial_world_received := false
## 本地预置玩家已被接管后即可发送输入和战斗请求；完整世界快照只负责补齐远端实体/掉落物。
var _client_local_ready := false
## 客户端长按连发的本地请求节流；Host 仍执行武器、弹药和射速的最终校验。
var _last_client_fire_request_msec := 0
## Net 在双方真正换图前发出的过渡信号；置位后本场景不再发送任何 RPC，避免旧节点路径的在途包。
var _scene_transitioning := false
## 加载画面：Host 在所有 peer 都上报 scene-ready 后统一广播一次 loading_complete。
var _loading_complete_sent: bool = false
## Host 世界初始化（敌人/掉落物注册 + 首个可靠快照）是否已完成。
## 没完成就收起加载画面 = 客户端进去看到空世界，必须等 _finish_host_world_initialization。
var _host_world_ready: bool = false
var _last_logged_remote_input: Dictionary = {}
var _remote_input_age: Dictionary = {}
var _auto_client_fire_confirmed := false
var _auto_client_bullet_seen := false
## 自动双端回归统计本次攻击由 Host 确认并生成的视觉弹丸数量。
## 这会让单发步枪和多弹丸霰弹枪都能验证，而不是仅检查「至少看到一颗」。
var _auto_client_bullets_seen := 0
var _auto_client_attack_weapon_id := ""
## --net-test-features 专用：只统计 Client 收到的可靠受伤表现 RPC，不参与正式玩法。
var _auto_client_player_hurt_presentations := 0
var _auto_client_enemy_hurt_presentations := 0
## --net-test-features 专用：统计 Client 收到的可靠吐酸表现 RPC（A2 酸弹镜像回归断言用）。
var _auto_client_enemy_acid_spits := 0
## --net-test-features 专用：统计 Client 收到的可靠敌人音效事件 RPC（A3 回归断言用）。
var _auto_client_enemy_sfx := 0
var _auto_client_enemy_action := 0  ## A4：enemy_action_presentation 回归计数
## --net-test-features 专用：统计 Client 收到的可靠导演 BGM 事件 RPC（A6 回归断言用）。
var _auto_client_director_music := 0
## --net-test-features 专用：统计 Client 收到的可靠覚醒染色表现 RPC（C1 回归断言用）。
var _auto_client_awaken_presentations := 0
var _auto_client_sa_presentations := 0      ## C2：sa_presentation 回归计数
var _auto_client_swallow_presentations := 0 ## C3：swallow_presentation 回归计数
var _sa_crouch_hold_reported: bool = false  ## C2：Client 侧蹲下按住上报边沿记忆
## Host：当前覚醒中的玩家 peer 集合（C1）——中途加入的 Client 据此补发染色。
var _awaken_active_peers := {}
## --net-test-enemies 专用：统计 Client 收到的可靠敌人死亡表现 RPC。
var _auto_client_enemy_death_presentations := 0
var _auto_client_ready_input_seen_by_host := false
## --net-test-multi-disconnect 专用：Host 在玩家断线后通知留在房间的 Client 校验收敛。
var _auto_multi_disconnect_complete := false
## 多个留存 Client 都确认状态收敛后，Host 才统一让它们退出回归进程，避免测试自身触发第二次断线。
var _auto_multi_disconnect_acks: Dictionary = {}
var _auto_multi_disconnect_release := false
## --net-test-character-select 专用：Host 收到 Client 对进图角色状态的确认后才结束回归。
var _auto_character_world_acks: Dictionary = {}
## --net-test=slow-host-ready 专用：统计本场景发出的可靠世界快照次数，
## 用于断言"ready 报告先于 Host 场景就绪到达"的竞态下快照最终仍被补发。
var _auto_world_snapshot_sent_count := 0
## 避免依赖编辑器正在重载的全局 Autoload 标识符；运行时取常驻 Net 节点。
var net: Variant = null

## 防守战倒计时权威同步状态。由 Host 的 HoldoutMachine 每帧写入，供中途加入的 Client
## 补发（_accept_ready_peer），并用于丢弃旧场景残留的过期 RPC（token 不符即忽略）。
## 结构：{"phase":int, "remaining":float, "total":float, "token":int}；空字典表示当前无进行中的防守战。
var _holdout_state: Dictionary = {}
var _holdout_last_broadcast_msec: int = -999999


func _ready() -> void:
	net = get_node_or_null("/root/Net")
	if not net:
		push_error("[NetworkWorld] 未找到 Net Autoload")
		return
	# 无头回归确定性：facing_lock 的"显式 RPC 加锁"语义属于切换式（mode=0），
	# 绝不能继承 config.json 里可能残留的"按住式"（mode=1）。否则 Client 每帧的
	# _capture_facing_lock_input 会因未按住取消键而立即把锁解掉，导致 features 用例假失败。
	# 仅影响当前无头进程；不写回 config，真实玩家的设置不受影响。
	for _a in OS.get_cmdline_user_args():
		if _a.begins_with("--net-test"):
			Global.facing_lock_mode = 0
			break
	_scene_path = MAP_SCENE_QUERY.get_map_root(get_tree()).scene_file_path if MAP_SCENE_QUERY.get_map_root(get_tree()) else ""
	_players_parent = _find_players_parent()
	if not _players_parent:
		push_error("[NetworkWorld] 未找到预置 Player 的父节点")
		return

	net.peer_left.connect(_on_peer_left)
	net.game_scene_ready_received.connect(_on_game_scene_ready_received)
	net.scene_transition_started.connect(_on_scene_transition_started)

	if net.is_host:
		_host_initialize_world()
		Global.capture_departure_checkpoint()
	else:
		# 先接管地图预置 Player，阻止其继续执行离线状态机；随后才告知 Host 场景已就绪。
		_client_initialize_world()
		# ★新契约（2026-10-13）：客户端在收到 Host 首个世界快照（= Host 的
		# `<场景>/NetworkWorld` 已存在）之前**不发**场景节点 RPC，否则首图切换时
		# 命中 Host 尚未创建的节点路径而刷屏 `Node not found: "Map0136/NetworkWorld"`。
		# 这里只记录门控状态；实际输入由下方协程在快照到达后驱动并断言 Host 收到。
		if _is_auto_client_ready_input_test():
			print("[NetworkWorld] AUTO_CLIENT_READY_INPUT_CLIENT_GATED initial_world_received=%s send_ready=%s" % [_initial_world_received, _client_ready_to_send()])
		# 不能直接对场景根 RPC：Host 可能尚在切图；Net 是常驻 Autoload，会缓冲 ready。
		net.report_game_scene_ready.rpc_id(1, _scene_path)
		if "--net-test=client" in OS.get_cmdline_user_args():
			if _is_auto_multi_disconnect_test():
				call_deferred("_run_auto_client_multi_disconnect_test")
			elif _is_auto_team_wipe_test():
				# 团灭回归：第一次进图执行倒地/流血/团灭触发；换图后同一入口走验证分支。
				call_deferred("_run_auto_client_team_wipe_test")
			elif _is_auto_slow_host_ready_test():
				# 慢速主机回归：Client 先就绪并上报 ready，验证被缓冲的 ready 最终仍能收到世界快照。
				call_deferred("_run_auto_client_slow_host_ready_test")
			elif _is_auto_character_select_test():
				call_deferred("_run_auto_client_character_select_world_test")
			elif _is_auto_network_feature_test():
				call_deferred("_run_auto_client_feature_test")
			elif _is_auto_client_ready_input_test():
				call_deferred("_run_auto_client_ready_input_test")
			elif _is_auto_enemy_test_scene():
				call_deferred("_run_auto_client_enemy_test")
			elif _is_auto_appearance_test():
				call_deferred("_run_auto_client_appearance_test")
			elif _is_auto_safe_door_test_scene():
				call_deferred("_run_auto_client_safe_door_test")
			elif "--net-test-safe-door" not in OS.get_cmdline_user_args():
				call_deferred("_run_auto_client_input_test")
	if net.is_host:
		if _is_auto_multi_disconnect_test():
			call_deferred("_run_auto_host_multi_disconnect_test")
		elif _is_auto_team_wipe_test():
			# 团灭回归：第一次进图执行倒地/流血/团灭触发；换图后同一入口走验证分支。
			call_deferred("_run_auto_host_team_wipe_test")
		elif _is_auto_slow_host_ready_test():
			# 慢速主机回归：配合 game_init 的 --net-test-host-scene-delay-ms= 复现
			# "Client ready 报告先于 Host 场景就绪到达"竞态，断言世界快照最终仍被补发。
			call_deferred("_run_auto_host_slow_host_ready_test")
		elif _is_auto_character_select_test():
			call_deferred("_run_auto_host_character_select_world_test")
		elif _is_auto_network_feature_test():
			call_deferred("_run_auto_host_feature_test")
		elif _is_auto_client_ready_input_test():
			call_deferred("_run_auto_host_ready_input_test")
		elif _is_auto_enemy_test_scene():
			call_deferred("_run_auto_host_enemy_test")
		elif _is_auto_appearance_test():
			call_deferred("_run_auto_host_appearance_test")
		elif _is_auto_safe_door_test_scene():
			call_deferred("_run_auto_host_safe_door_test")
	print("[NetworkWorld] ready host=%s scene=%s" % [net.is_host, _scene_path])


func _exit_tree() -> void:
	if _finale_service != null:
		_finale_service.cancel()
	if not is_instance_valid(net):
		return
	if net.peer_left.is_connected(_on_peer_left):
		net.peer_left.disconnect(_on_peer_left)
	if net.game_scene_ready_received.is_connected(_on_game_scene_ready_received):
		net.game_scene_ready_received.disconnect(_on_game_scene_ready_received)
	if net.scene_transition_started.is_connected(_on_scene_transition_started):
		net.scene_transition_started.disconnect(_on_scene_transition_started)


func _on_scene_transition_started(target_scene_path: String) -> void:
	## 两端在同一可靠 start_game RPC 内进入静默期，保留旧树短暂排空此前的 RPC。
	if _scene_transitioning:
		return
	# Client 发起的传送也经这里；不能仅在 TeleportPoint 的 Host 本地分支捕获。
	if _wipe_active:
		# 两端都跳过重复章节总结；Client 不持有 Host 的 checkpoint。
		Global.suppress_chapter_summary_on_scene(target_scene_path)
	elif net.is_host:
		Global.capture_departure_checkpoint()
	_scene_transitioning = true
	if _finale_service != null:
		_finale_service.cancel()
	_client_local_ready = false
	# 进入新场景前清空防守战权威快照；旧场景的在途包也会因 _scene_transitioning 被 RPC 端丢弃。
	_holdout_state.clear()
	_oil_container_states.clear()
	print("[NetworkWorld] SCENE_TRANSITION_QUIET current=%s target=%s" % [_scene_path, target_scene_path])


## 每个物理帧的联机总调度入口。
##
## Host 分支的顺序很重要：先接收/采集输入，再模拟玩家，再注册 Director
## 新生成的敌人，最后发送快照。这样快照描述的是本帧模拟后的状态。
## Client 分支只负责发送输入和更新本地/远端表现，绝不能在这里执行权威伤害、
## 敌人 AI 或弹药扣除。
func _physics_process(delta: float) -> void:
	# 断线/自动回归收束期间，Net 仍是有效节点但其 ENet peer 已被 leave() 清空；
	# 此时再上传输入或广播快照会触发“no multiplayer peer is active”。
	if not is_instance_valid(net) or not net.has_network() or _scene_transitioning:
		if _finale_service != null:
			_finale_service.cancel()
		return
	var local_menu_open := _is_local_menu_open()
	var local_life := _get_local_player_life_state()
	# 丸呑み（C3）：本地玩家被吞期间输入全冻结（移动按 blocked 归零提交，
	# Host 侧由 network_swallow_locked 同步冻结，两端一致静止在吞入点）。
	var local_swallowed := _is_local_player_swallow_locked()
	# 输入冻结条件：菜单打开、本地玩家倒地/真死亡、团灭收束中、或被丸呑み吞入
	# ——这些状态都把移动输入归零；倒地只保留等待队友救援，不允许爬行。
	var loading_active: bool = false
	var global_node: Node = get_node_or_null("/root/Global")
	if global_node != null and global_node.has_method("is_loading_active"):
		loading_active = bool(global_node.call("is_loading_active"))
	var inputs_frozen := get_tree().paused or local_menu_open or local_life != 0 or _wipe_active or local_swallowed or loading_active or Global.actions_locked or is_finale_presentation_active()
	if not inputs_frozen and local_life == 0:
		# 救援占用功能键(D)、投掷占用确定键，都必须在普通战斗输入前优先处理。
		# 倒地/死亡的本地玩家不进入此分支：他们不能开火、装填、投掷或救援他人。
		var carry_input_active := _capture_oil_barrel_input()
		var revive_input_active := false if carry_input_active else _capture_revive_input()
		var throwable_input_active := false if carry_input_active or revive_input_active else _capture_throwable_input(delta)
		# 持桶只开放推击；举枪、开火和其它双手操作仍由下方及 Host 闸门拦截。
		if carry_input_active:
			_capture_shove_input()
		if not carry_input_active and not revive_input_active and not throwable_input_active:
			_capture_weapon_switch_input()
			_capture_weapon_raise_input()
			_capture_facing_lock_input()
			_capture_reload_input()
			_capture_shove_input()
			_capture_item_input()
			_capture_fire_input()
			_capture_awaken_input()
			_capture_sa_input()
	if net.is_host:
		_capture_host_input(inputs_frozen)
		_simulate_host_players(delta)
		## buff 显示同步（2026-11-09）：集合变化才发，倒计时由 Client 本地递减。
		_sync_host_buffs()
		# Host 权威推进顺序：先 reconcile 倒地表现与流血（可能把玩家转成真死亡），
		# 再推进救援（只认仍在流血期内的倒地目标），最后检测团灭与到时重启。
		_update_host_downed(delta)
		_update_host_revives()
		_check_host_team_wipe()
		_update_host_wipe()
		_register_untracked_host_enemies(delta)
		# 动态掉落物收编（09-22）：ItemManager 运行期投放的喷雾/药品/弹药堆。
		_register_untracked_host_pickups(delta)
		_announce_host_enemy_deaths(delta)
		_sync_host_enemy_behaviors()
		_refresh_host_safe_door_readiness()
		_snapshot_accumulator += delta
		_player_snapshot_accumulator += delta
		## ★快照「只构一次，再发给所有 Client」（2026-09-30 排查手机端联机卡顿）。
		## 旧实现把 `_build_compact_player_snapshot()` / `_build_enemy_snapshot(true)`
		## 写在 `for peer_id in _ready_client_peers` **里面** → N 个 Client 就把同一份
		## 快照重建 N 次：玩家快照 27 个字段/人、敌人快照要遍历全部敌人（每只还先分配一个
		## 13 键 Dictionary 再拆成 9 元素数组）并排序。4 人局（3 个 Client）时，
		## 两条高频路径合计 ≈ 300 次构建/秒 —— 而结果**完全相同**。
		## 手机做 Host 时这是最重的一笔纯浪费（构建在 Host CPU 上，编码/带宽本来就省不掉）。
		## 构建结果是只读的，同一份 Array 交给多次 `rpc_id` 是安全的。
		if _player_snapshot_accumulator >= PLAYER_SNAPSHOT_INTERVAL:
			_player_snapshot_accumulator = fmod(_player_snapshot_accumulator, PLAYER_SNAPSHOT_INTERVAL)
			_snapshot_epoch += 1
			var player_epoch: int = _snapshot_epoch
			var position_targets: Array = _active_client_peer_ids()
			if not position_targets.is_empty():
				var player_states: Array = _build_compact_player_snapshot()
				for peer_id: int in position_targets:
					player_position_snapshot.rpc_id(peer_id, player_epoch, player_states)
		if _snapshot_accumulator >= SNAPSHOT_INTERVAL:
			_snapshot_accumulator = fmod(_snapshot_accumulator, SNAPSHOT_INTERVAL)
			_snapshot_epoch += 1
			var enemy_epoch: int = _snapshot_epoch
			# 同一轮的所有分片共享 enemy_epoch，各自携带 chunk_index；
			# Client 按「版本 + 分片序号」收齐，不能只收第一片就丢掉同版本后续分片。
			# 高频不可靠快照使用紧凑数组格式，避免敌人数量增长后超过 ENet MTU。
			var snapshot_targets: Array = _active_client_peer_ids()
			if not snapshot_targets.is_empty():
				## ★玩家状态不再随本路径重复发送（2026-10-01）：上面 `player_position_snapshot`
				## 发的就是**同一份** 27 字段紧凑数组，本路径再发一遍等于把玩家状态流量翻一倍
				## （粗估每 Client 数十 KB/s），而两份内容完全相同 → 这里只发敌人。
				## 丢包容忍度不受影响：客户端插值缓冲按固定延迟渲染（player 0.037s ≈ 2.2 个快照间隔），
				## 且两条路径都是 unreliable_ordered（丢包由下一包覆盖）。
				## ⚠ 客户端 `_apply_client_snapshot(states, false)` 对空数组是 no-op
				## （「不在快照即回收」的收敛只走 snap=true 的可靠重同步），故传空数是安全的。
				var enemy_states: Array = _build_enemy_snapshot(true)
				## ★按条数切包（2026-10-10 修 MTU 报错）：敌人一多，整包序列化会超过
				## ENet MTU(1392)（实测 1448B），引擎报 "Sending ... above the MTU" 并丢包。
				## 切成多个不可靠小包：单包丢失只影响该包内的敌人，下一帧重发；客户端
				## `_apply_client_enemy_snapshot(states, false)` 对每包独立 ensure/更新，可安全分片。
				var chunks: Array = _chunk_enemy_snapshot(enemy_states)
				for chunk_index: int in range(chunks.size()):
					var chunk: Array = chunks[chunk_index]
					for peer_id: int in snapshot_targets:
						player_snapshot.rpc_id(peer_id, enemy_epoch, chunk_index, chunk)
		_reliable_resync_accumulator += delta
		if _reliable_resync_accumulator >= RELIABLE_WORLD_RESYNC_INTERVAL:
			_reliable_resync_accumulator = fmod(_reliable_resync_accumulator, RELIABLE_WORLD_RESYNC_INTERVAL)
			# 定期可靠重同步可恢复高延迟/丢包客户端的敌人、玩家与掉落物列表。
			_broadcast_reliable_world_snapshot()
	else:
		_predict_client_local_movement(inputs_frozen)
		_capture_client_input(delta, inputs_frozen)


## 当前真正可发快照的 Client 列表（已纳入同步名单 ∧ 仍在 ENet peer 列表里）。
## ★快照构建很贵（见 `_physics_process` 的说明），所以**先算出目标集合，
## 再决定要不要构建** —— 名单非空但没有有效 peer 时不应该白构一份。
func _active_client_peer_ids() -> Array:
	var out: Array = []
	for peer_id: int in _ready_client_peers.keys():
		if net.get_peer_ids().has(peer_id):
			out.append(peer_id)
	return out


## Host → **已就绪** Client 的表现/状态 RPC 分发入口。
##
## 【为什么必须收敛到这一处】`<节点>.rpc(...)` 是**广播给所有已连接 peer**，其中包含
## "本场景尚未加载完成、还没上报 scene-ready"的 Client。Godot 的 RPC 包按**节点路径**
## 寻址（本 NetworkWorld 的路径形如 `<场景根>/NetworkWorld`），而对端此刻树里根本没有
## 这个节点 → 引擎直接打印 `get_node: Node not found: "Map0136/NetworkWorld"` 并弹报错界面
## （用户实机反复命中；2026-10-10 只修了 `spawn_network_enemy` 一条，其余广播仍漏）。
## 快照路径（`_physics_process`）一直只发给 `_active_client_peer_ids()`；这里把其余表现
## 广播也收敛到同一口径。
## 未就绪 Client 不会因此漏状态：它 ready 后会在 `_accept_ready_peer` 收到**完整可靠世界快照**，
## 敌人/玩家/掉落物/防守战倒计时都会在那时一次性重建。
##
## ⚠ 需 Host 本地也生效的广播（如 `team_wipe_presentation`）仍走 `.rpc()`，否则 Host
## 自身收不到；但**凡能拆成「Host 本地应用 + 只发 ready 客户端」的**都应走本收口
## （`apply_quest_flag_rpc` 已于 2026-10-12 改造为此模式，见 `_broadcast_quest_flag`）。
## ⚠ `_scene_transitioning` 时一律不发：旧场景的 NetworkWorld 已静默，但客户端可能已
## 先一步切到新场景（其 `NetworkWorld` 尚未 deferred 建好）→ 同样会撞路径找不到。
func _send_to_ready_clients(method: StringName, args: Array = []) -> void:
	if not net.is_host or _scene_transitioning:
		return
	for peer_id: int in _active_client_peer_ids():
		callv("rpc_id", [peer_id, method] + args)


func _is_local_menu_open() -> bool:
	for menu: Node in get_tree().get_nodes_in_group("local_pause_menu"):
		if menu.has_method("is_menu_open") and menu.is_menu_open():
			return true
	return false


## 菜单需查询 NetworkWorld 的实际本地网络实体，不能依赖切图期间可能滞后的 Players 绑定。
func is_local_weapon_mode_active() -> bool:
	if not is_instance_valid(net):
		return false
	var entry: Dictionary = _players.get(int(net.my_peer_id), {})
	var node := _player_node(entry)
	return is_instance_valid(node) and node.is_weapon_mode_active()


## 本地玩家的三态生命状态，供输入闸门使用：
## 0 = 站立（可战斗、可救援他人）、1 = 倒地（只能爬行移动，等待救援）、2 = 死亡（全部输入冻结）。
## 【为什么需要三态】节点层的 is_network_dead() 对"倒地"与"真死亡"都返回 true
## （两者共用躺地表现），只有 NetworkWorld entry 的权威 downed 标记能区分二者；
## 而倒地玩家恰恰需要保留移动输入通道（爬行），所以不能用旧的二值 alive 判断。
func _get_local_player_life_state() -> int:
	if not is_instance_valid(net):
		return 2
	var entry: Dictionary = _players.get(int(net.my_peer_id), {})
	var node := _player_node(entry)
	if not is_instance_valid(node):
		return 2
	if not node.is_network_dead():
		return 0
	return 1 if bool(entry.get("downed", false)) else 2


## 本地玩家是否处于丸呑み被吞锁定（C3，供输入闸门使用）。
func _is_local_player_swallow_locked() -> bool:
	if not is_instance_valid(net):
		return false
	var entry: Dictionary = _players.get(int(net.my_peer_id), {})
	var node := _player_node(entry)
	return is_instance_valid(node) and node.get("network_swallow_locked") == true


# ---------------------------------------------------------------- Host simulation

## 初始化 Host 场景中的权威实体。
##
## 场景切换会销毁旧的 NetworkWorld，但 Net 单例中的 PlayerState 会保留跨场景
## 数据。因此这里必须先清除旧的实体绑定，再把当前地图节点绑定到已有状态，
## 而不是重新创建一套玩家数据。
func _host_initialize_world() -> void:
	# Scene switching must only discard old node bindings. Persistent PlayerState lives in Net.
	Players.clear_entity_bindings()
	_spawn_assignments.clear()
	_player_spawn_slots = _collect_player_slots()
	_arrival_applied = false
	_claim_local_network_state()
	var local_id: int = int(net.my_peer_id)
	var host_node := _find_preplaced_player()
	_arrival_applied = _apply_arrival_to_preplaced_player(host_node)
	if host_node:
		## 作者摆了 1 号槽位、且没有抵达点要应用 → 本机玩家先站到槽位上；
		## 随后其他玩家的兜底环形搜索也是以它（而非场景 PlayerSpawn）为锚点。
		_apply_own_spawn_slot(host_node, 1)
		_register_host_player(local_id, host_node, true)
	else:
		_register_host_player(local_id, _instantiate_player(_spawn_position(0), local_id), true)
	for peer_id: int in net.get_peer_ids():
		if peer_id > 1:
			_register_host_player(peer_id, _instantiate_player(_spawn_position(_players.size()), peer_id), false)
	# 【场景 ready 竞态】Client 的 scene-ready 报告可能先于 Host 场景加载完成到达
	# （Net 缓冲在 _pending_scene_ready）。这里必须走 _accept_ready_peer：
	# 它会把对端记入 _ready_client_peers 并补建实体。绝不能只调 _add_host_peer ——
	# 对端玩家已在上方 get_peer_ids() 循环里注册过，_add_host_peer 会整个 no-op，
	# ready 记录被这一行 take 掉之后就再也无人处理，Host 永远不会向该 Client 发送
	# 世界快照（客户端表现为画面永久卡死、远端精灵全部不刷出）。
	# 快照本身延后到 _finish_host_world_initialization（send_snapshot=false），
	# 因为敌人/掉落物要到那时才注册完毕，提前发会丢掉预置内容。
	for peer_id: int in net.take_pending_scene_ready(_scene_path):
		_accept_ready_peer(peer_id, false)
	_reconcile_network_seats(net.get_peer_ids())
	# Enemy/Pickup joins its groups from _ready(), so scan after the scene is completely ready.
	call_deferred("_finish_host_world_initialization")


func _finish_host_world_initialization() -> void:
	if not is_instance_valid(self) or not net.is_host:
		return
	_register_initial_host_enemies()
	_register_initial_host_pickups()
	_consume_pending_scene_ready()
	# 兜底补发：对"在 Host 世界初始化前就已 ready"的 Client（ready 被 Net 缓冲、
	# 上方只标记未发快照），此刻世界已完整，统一补发可靠世界快照。
	# 对已在 _accept_ready_peer 中收过快照的对端，重复收一次是幂等的可靠包。
	## 机关的已熄灭表是**场景内路径**，换图后整套失效 → 新图初始化时清空。
	_consumed_prop_paths.clear()
	_broadcast_reliable_world_snapshot()
	_host_world_ready = true
	_check_loading_complete()


## 初始化 Client 场景中的表现实体。
##
## Client 会先接管地图预置 Player，再向 Host 发送 scene-ready。此时玩家可以
## 立即显示和发送输入，但位置、装备和敌人列表仍要等待 Host 的可靠快照确认。
## Client 本地玩家使用 Host 权威位置，避免本地预测与 Host 模拟产生两套坐标。
func _client_initialize_world() -> void:
	# Keep snapshot data during map loads, only invalidate scene-node bindings.
	Players.clear_entity_bindings()
	_spawn_assignments.clear()
	_player_spawn_slots = _collect_player_slots()
	_arrival_applied = false
	_claim_local_network_state()
	var local_id: int = int(net.my_peer_id)
	var local_node := _find_preplaced_player()
	_arrival_applied = _apply_arrival_to_preplaced_player(local_node)
	if not local_node:
		local_node = _instantiate_player(_spawn_position(0), local_id)
	var state := _find_or_create_player_state(local_id, "", local_node.current_hp)
	# 与 Host 侧 _register_host_player 相同的章节推进复活兜底（详见彼处注释）：
	# Host 满血后会经快照同步，这里先行恢复，避免本地先以 0 HP 表现一帧。
	if state.current_hp <= 0.0:
		state.current_hp = state.get_max_hp()
	state.owner_peer_id = local_id
	# 先把本机状态写入联机座位表，再按 seat_index 选择 PlayerSpawnSlot。
	# 旧顺序在这里先 find_seat_by_owner_peer_id()，但状态尚未 add_seat，永远得到 -1，
	# 导致 Client 端预置 Player 不会站到作者槽位；随后才被 Host 快照拉回，表现为槽位节点无效。
	var seat_index := _ensure_player_state_seat(state)
	## 作者定点槽位（客户端本地预置）：按**自己的座位号**取，与 HUD 的「NP玩家」一致。
	## Host 的权威坐标随后会经快照确认；两端用同一套规则就不会出现"先站错再被拽过去"。
	if not _arrival_applied:
		_apply_own_spawn_slot(local_node, seat_index + 1)
	state.position = local_node.global_position
	state.facing = local_node.facing
	local_node.configure_network_entity(local_id, local_id)
	local_node.network_local_player = true
	# 本地预测：Client 立即按本地输入移动自己，Host 权威坐标经快照平滑纠偏。
	# 关闭预测会导致位置完全由 60Hz 快照硬赋值 —— 移动一顿一顿且输入延迟等于 RTT。
	local_node.set_network_local_prediction(true)
	local_node.apply_network_spawn_state(state.character, state.current_hp, state.position, state.facing, true)
	local_node.reset_network_prediction_sync()
	local_node.exit_weapon_mode()
	Players.register_entity(local_node, seat_index)
	local_node.resume_seat_form(state)
	_attach_player_nameplate(local_node, local_id, seat_index)
	_players[local_id] = {
		"node": local_node,
		"state": state,
		"input": Vector2.ZERO,
		"moving": false,
		"walking": false,
	}
	_remote_input_age[local_id] = 0.0
	_set_local_player(local_node, seat_index)
	_reconcile_network_seats(net.get_peer_ids())
	_prepare_client_preplaced_enemies()
	_prepare_client_preplaced_pickups()
	_client_local_ready = true
	print("[NetworkWorld] CLIENT_LOCAL_READY peer=%d" % local_id)


## 找到 peer_id 玩家救援范围内最近的"可救援目标"。
## 【倒地语义】只有 entry["downed"] 为 true 的玩家可被救援 —— 流血耗尽后的
## 真死亡（downed=false、dead=true）同样躺地、同样 is_network_dead()，但不再响应救援。
## reviver 自身倒地/死亡时在开头就被拦下（is_network_dead() 覆盖两种状态），
## 因此倒地玩家无法救他人，其未完成的救援尝试也会在 _update_host_revives 中自动取消。
## Host 用它做权威校验；Client 在 _capture_revive_input 里基于快照同步来的 downed
## 预估目标，Host 仍会重新验证身份、距离与状态。
func _find_revive_target_for(peer_id: int, max_range: float = REVIVE_RANGE) -> int:
	var entry: Dictionary = _players.get(peer_id, {})
	var node := _player_node(entry)
	if not is_instance_valid(node) or node.is_network_dead():
		return 0
	var closest_id := 0
	var closest_distance := max_range
	for value: Variant in _players.keys():
		var target_id := int(value)
		if target_id == peer_id:
			continue
		var target_entry: Dictionary = _players[target_id]
		if not bool(target_entry.get("downed", false)):
			continue
		var target_node := _player_node(target_entry)
		if is_instance_valid(target_node):
			var distance := node.global_position.distance_to(target_node.global_position)
			if distance <= closest_distance:
				closest_distance = distance
				closest_id = target_id
	return closest_id


func _capture_revive_input() -> bool:
	var peer_id := int(net.my_peer_id)
	## 2026-11-01：投掷物举起 / 瞄准期间 D 是「投掷减格键」，救援让位（同理见
	## `Players.local_player_is_throwing()`）；放下投掷物即可正常按住救援。
	if Input.is_action_pressed("功能键") and not Players.local_player_is_throwing():
		# ★按住期间**逐帧重算目标**（2026-10-11 用户实测「多人救不了玩家」）。
		# 旧实现只在 just_pressed 那一帧找目标：只要该帧快照的 downed 字段尚未同步
		# （target_id=0）或本地预测位置与目标距离瞬时超出范围，整段长按就作废，
		# 玩家必须松开重按 —— 表现为"按了没反应 / 救不了人"。
		# 改为按住期间持续重试：目标一旦进入可救状态/范围即补发请求，Host 仍做权威
		# 复核（`_try_host_start_revive` 幂等：已有进行中的救援不会被重复受理）。
		var ongoing: Dictionary = _revive_attempts.get(peer_id, {})
		var target_id := int(ongoing.get("target", 0))
		# 优先维持当前目标，避免三人以上时最近者切换或52→88px滞回间隙重起计时。
		if target_id <= 0 or not _is_host_revive_target_in_range(peer_id, target_id, REVIVE_HOLD_RANGE):
			target_id = _find_revive_target_for(peer_id)
		if target_id > 0:
			if net.is_host:
				_try_host_start_revive(peer_id, target_id, null, true)
			elif _client_ready_to_send():
				# 跟随宿主上报本机预测坐标（滞后补偿）：Host 的起救距离校验在权威坐标上做，
				# 不补偿会把"看着贴在队友身上"判成超出 52px 而静默拒绝。
				var attempt: Dictionary = _revive_attempts.get(peer_id, {})
				var now_msec := Time.get_ticks_msec()
				# 目标变了 → 立即补发；目标没变但已隔 REVIVE_REQUEST_RETRY_MSEC → 也重发一次。
				# 【为什么要周期重发】Host 的受理是"静默拒绝"（距离/战斗锁定等不满足就 return，
				# 不给回执）；若只在目标变化时发一次，首次被拒后整段长按就再无重试机会 ——
				# 仍是"按了没反应"。周期重发让玩家在按住期间持续争取受理（Host 幂等，重复无害）。
				if int(attempt.get("target", 0)) != target_id \
						or now_msec - int(attempt.get("sent_msec", 0)) >= REVIVE_REQUEST_RETRY_MSEC:
					_revive_attempts[peer_id] = {"target": target_id, "started_msec": 0, "sent_msec": now_msec}
					revive_start_request.rpc_id(1, target_id, _local_claim_position())
			return true
		# 按住但暂无目标：维持输入占用（避免同帧抢去触发投掷等），不误吞其它战斗输入。
		return _revive_attempts.has(peer_id)
	# 用松开后的持续状态而非just_released：菜单/倒地等门控可能错过释放那一帧。
	if _revive_attempts.has(peer_id):
		# 只有"本机按键发起"的救援才由按键状态取消；脚本/回归直接调用 Host 受理的救援
		# 与远程 Client 的请求不受本机输入影响（远程由 revive_cancel_request 取消）。
		if net.is_host and not bool((_revive_attempts[peer_id] as Dictionary).get("local_input", false)):
			return false
		if net.is_host:
			_cancel_host_revive(peer_id)
		elif _client_ready_to_send():
			_revive_attempts.erase(peer_id)
			revive_cancel_request.rpc_id(1)
		return true
	return _revive_attempts.has(peer_id)


## Host 权威受理救援开始。目标合法性在这里复核：
## 必须是距离内的"倒地"玩家（站立/真死亡都不行），reviver 自身必须站立且不在
## 战斗锁定（装填等）中。Client 的本地记录只是按键占位，这里才是唯一权威起点。
## `claimed_position`（可选）为 Client 自报的本机预测坐标（滞后补偿，同拾取/开火）：
## 真实外网 RTT 下客户端预测位置领先权威坐标 ≈ 速度×RTT，不补偿会把"看着贴着队友"
## 判成超出 REVIVE_RANGE(52px) 而静默拒绝 —— 这正是用户实测「多人救不了玩家」的成因之一。
func _try_host_start_revive(reviver_id: int, target_id: int, claimed_position: Variant = null,
		local_input: bool = false) -> void:
	if _host_finale_actions_blocked() or _wipe_active or not net.is_host or reviver_id == target_id \
			or not _players.has(reviver_id) or not _players.has(target_id):
		return
	# 长按期间Client每200ms重试，同目标已经受理时必须保留原始起点。
	# 先按持续救援的滞回范围复核，不能用起手范围把合法进行中的救援重置。
	var existing: Dictionary = _revive_attempts.get(reviver_id, {})
	if int(existing.get("target", 0)) == target_id \
			and _is_host_revive_target_in_range(reviver_id, target_id, REVIVE_HOLD_RANGE) \
			and not _is_host_combat_busy(reviver_id):
		return
	if claimed_position is Vector2:
		_apply_lag_compensated_position(reviver_id, _player_node(_players.get(reviver_id, {})), claimed_position)
	## 起救仍用 REVIVE_RANGE（严格）；一旦受理，后续按 REVIVE_HOLD_RANGE 滞回。
	## ⚠ 校验的是**客户端请求的那个目标**（而非 Host 侧重新算出的"最近者"）：
	## 两端对"最近倒地者"的选择可能因延迟/快照时序不同而发散，旧实现直接判 `!=` 拒绝，
	## 表现为"明明站在倒地队友身边却救不了"。现在只要求该目标本身合法且在范围内。
	if _is_host_combat_busy(reviver_id) or not _is_host_revive_target_in_range(reviver_id, target_id, REVIVE_RANGE):
		return
	_revive_attempts[reviver_id] = {
		"target": target_id,
		"started_msec": Time.get_ticks_msec(),
		# 仅用于 Host 本地玩家：区分"玩家按住功能键发起"与脚本/回归直接受理。
		"local_input": local_input,
	}
	print("[NetworkWorld] HOST_REVIVE_START reviver=%d target=%d" % [reviver_id, target_id])


## 指定的 (reviver, target) 组合是否构成一次合法救援起手：reviver 站立、target 倒地、
## 二者距离 ≤ max_range。与 `_find_revive_target_for` 的区别是**不做最近者筛选** ——
## Host 受理时只关心"客户端点名的那个目标是否合法"，避免两端最近者判定发散导致误拒。
func _is_host_revive_target_in_range(reviver_id: int, target_id: int, max_range: float) -> bool:
	var reviver_entry: Dictionary = _players.get(reviver_id, {})
	var reviver := _player_node(reviver_entry)
	if not is_instance_valid(reviver) or reviver.is_network_dead():
		return false
	var target_entry: Dictionary = _players.get(target_id, {})
	if not bool(target_entry.get("downed", false)):
		return false
	var target := _player_node(target_entry)
	if not is_instance_valid(target):
		return false
	return reviver.global_position.distance_to(target.global_position) <= max_range


## 诊断用：施救者与目标当前距离（目标无效时返回 -1）。配合上面的取消日志定位"为什么中断"。
func _revive_distance_to(reviver_id: int, target_id: int) -> float:
	var a := _player_node(_players.get(reviver_id, {}))
	var b := _player_node(_players.get(target_id, {}))
	if not is_instance_valid(a) or not is_instance_valid(b):
		return -1.0
	return a.global_position.distance_to(b.global_position)


func _cancel_host_revive(reviver_id: int) -> void:
	if _revive_attempts.erase(reviver_id):
		print("[NetworkWorld] HOST_REVIVE_CANCEL reviver=%d" % reviver_id)


func _update_host_revives() -> void:
	if not net.is_host or _revive_attempts.is_empty():
		return
	var now := Time.get_ticks_msec()
	for value: Variant in _revive_attempts.keys().duplicate():
		var reviver_id := int(value)
		var attempt: Dictionary = _revive_attempts[reviver_id]
		var target_id := int(attempt.get("target", 0))
		## 施救中放宽到 REVIVE_HOLD_RANGE（滞回）：见该常量注释 —— 碰撞推挤/倒地爬行
		## 导致的"中途静默取消"是用户实测「有时救不了」的直接成因。
		## ⚠ 校验的是**正在进行的这个目标**，而非"当前最近倒地者"：多人局里队友移动会
		## 让"最近者"在施救中途切换，旧实现据此误判 `!=` 并取消正在进行中的救援。
		if not _is_host_revive_target_in_range(reviver_id, target_id, REVIVE_HOLD_RANGE):
			var lost_range: float = _revive_distance_to(reviver_id, target_id)
			print("[NetworkWorld] HOST_REVIVE_CANCEL reviver=%d target=%d reason=超出滞回距离(%.0f) 或目标已非倒地"
				% [reviver_id, target_id, lost_range])
			_cancel_host_revive(reviver_id)
			continue
		if now - int(attempt.get("started_msec", now)) < REVIVE_DURATION_MSEC:
			continue
		var target_entry: Dictionary = _players.get(target_id, {})
		var target_node := _player_node(target_entry)
		var target_state := target_entry.get("state") as PlayerState
		# 目标必须是仍在流血期内的倒地玩家：is_network_dead() 无法区分倒地与真死亡
		# （共用躺地表现），权威依据是 entry["downed"]。目标若已流血耗尽或状态异常，
		# 一律取消本次救援，避免"把尸体扶起来"。
		if not is_instance_valid(target_node) or not target_state or not bool(target_entry.get("downed", false)):
			_cancel_host_revive(reviver_id)
			continue
		var hp := maxf(1.0, target_node.max_hp * REVIVE_HP_RATIO)
		target_state.current_hp = hp
		# 先清权威倒地标记再播放复活表现：entry 是快照与救援筛选的唯一事实来源；
		# apply_network_revive_state 会同步复位节点层的 network_downed/染色/碰撞。
		target_entry["downed"] = false
		target_entry["dead"] = false
		_players[target_id] = target_entry
		target_node.apply_network_revive_state(hp)
		_revive_attempts.erase(reviver_id)
		_send_to_ready_clients(&"revive_presentation", [target_id, hp])
		print("[NetworkWorld] HOST_REVIVE_COMPLETE reviver=%d target=%d hp=%.1f" % [reviver_id, target_id, hp])


## Host：倒地状态推进（每帧）。
## 职责一：把 entry 的 downed/dead 权威状态 reconcile 到节点表现 —— 倒地时重新
##         启用移动碰撞并染红（_die() 的 deferred 关闭在前一帧已生效，这里下一帧
##         覆盖为开启，时序安全）；真死亡时恢复关闭与普通染色。
## 职责二：推进流血池；耗尽后转真死亡（downed=false / dead=true），此后
##         _find_revive_target_for 不再返回该玩家，安全门也不再等他到常。
## 职责三：驱动 Host 本地的救援进度环（Client 侧由快照 revive_progress 驱动）。
func _update_host_downed(delta: float) -> void:
	if not net.is_host:
		return
	for value: Variant in _players.keys():
		var peer_id := int(value)
		var entry: Dictionary = _players[peer_id]
		var node := _player_node(entry)
		if not is_instance_valid(node):
			continue
		var downed := bool(entry.get("downed", false))
		if node.is_network_downed() != downed:
			node.set_network_downed(downed)
		if not downed:
			_update_network_revive_indicator(node, 0.0)
			continue
		var bleed_hp := maxf(0.0, float(entry.get("downed_hp", DOWNED_BLEED_HP)) - DOWNED_BLEED_RATE * delta)
		entry["downed_hp"] = bleed_hp
		_players[peer_id] = entry
		if bleed_hp <= 0.0:
			# 流血耗尽 → 真死亡：节点表现由下一帧 reconcile 回落（碰撞关闭、染色复位），
			# 未完成的"救他"尝试会在 _update_host_revives 的 downed 校验里被取消。
			entry["downed"] = false
			entry["dead"] = true
			_players[peer_id] = entry
			print("[NetworkWorld] HOST_BLEEDOUT peer=%d" % peer_id)
			continue
		_update_network_revive_indicator(node, _get_host_revive_progress_for(peer_id))


## 目标玩家当前被救援的进度（0–1）；没有任何进行中的救援尝试时返回 0。
## 仅供 Host 调用（attempts 是 Host 权威状态）；Client 的进度来自快照字段。
func _get_host_revive_progress_for(target_id: int) -> float:
	for attempt: Dictionary in _revive_attempts.values():
		if int(attempt.get("target", 0)) != target_id:
			continue
		var started := int(attempt.get("started_msec", 0))
		if started > 0:
			return clampf(float(Time.get_ticks_msec() - started) / float(REVIVE_DURATION_MSEC), 0.0, 1.0)
	return 0.0


## 在倒地玩家头顶挂/更新/摘除救援进度环。
## Host：进度来自 _revive_attempts（_update_host_downed 调用）；
## Client：进度来自快照 revive_progress（_ensure_client_player 调用）。
## progress <= 0 表示当前没有救援进行中 —— 摘除节点，避免常驻空绘制。
func _update_network_revive_indicator(node: CharacterBody2D, progress: float) -> void:
	if not is_instance_valid(node):
		return
	var indicator := node.get_node_or_null("NetworkReviveIndicator") as Node2D
	if progress <= 0.0:
		if indicator:
			indicator.queue_free()
		return
	if not indicator:
		indicator = Node2D.new()
		indicator.name = "NetworkReviveIndicator"
		indicator.z_index = 20
		indicator.set_script(REVIVE_INDICATOR_SCRIPT)
		node.add_child(indicator)
	# 用 set() 而非静态属性访问：indicator 声明为 Node2D，脚本字段需动态写入。
	indicator.set("progress", clampf(progress, 0.0, 1.0))


## Host：团灭检测 —— 全员非站立（全部倒地或死亡）即触发。
## _players 为空时跳过（切图间隙等无玩家瞬间不做误判）；
## _scene_transitioning 由 _physics_process 顶部统一拦截，这里无需重复判断。
func _check_host_team_wipe() -> void:
	if not net.is_host or _wipe_active or _players.is_empty():
		return
	for entry: Dictionary in _players.values():
		var node := _player_node(entry)
		if is_instance_valid(node) and not node.is_network_dead():
			return
	_trigger_host_team_wipe()


## Host：发起团灭收束 —— 置位 _wipe_active 冻结全部输入与移动（含倒地爬行），
## 清空未完成的救援尝试，广播黑屏表现（call_local：Host 自己也要看到遮罩）。
func _trigger_host_team_wipe() -> void:
	_wipe_active = true
	_wipe_started_msec = Time.get_ticks_msec()
	_wipe_restart_requested = false
	_revive_attempts.clear()
	team_wipe_presentation.rpc()
	print("[NetworkWorld] HOST_TEAM_WIPE players=%d" % _players.size())


## Host：黑屏淡出 + 停留结束后，恢复安全屋的完整 PlayerState 快照，
## 再复用既有切图协议返回安全屋（倒地/死亡 entry 随旧世界销毁）。
## Client 不需要单独的重启指令：request_scene_change 会经 start_game 广播，
## 双端按同一 serial 走"静默 → ack → flush → 换图"流程。
func _update_host_wipe() -> void:
	if not net.is_host or not _wipe_active or _wipe_restart_requested:
		return
	if Time.get_ticks_msec() - _wipe_started_msec < int((WIPE_FADE_SECONDS + WIPE_HOLD_SECONDS) * 1000.0):
		return
	_wipe_restart_requested = true
	var target: String = Global.get_checkpoint_scene()
	if target.is_empty():
		target = _scene_path
	Global.restore_checkpoint()
	# 没有快照的旧会话仍需兜底复活；正常路径使用完整快照而非只补 HP。
	if Global.checkpoint.is_empty():
		for entry: Dictionary in _players.values():
			var state := entry.get("state") as PlayerState
			if state:
				state.current_hp = state.get_max_hp()
	Global.suppress_chapter_summary_on_scene(target)
	print("[NetworkWorld] HOST_TEAM_WIPE_RESTART scene=%s checkpoint_restored=true" % target)
	net.request_scene_change(target)


## 团灭黑屏表现：authority + call_local，Host 与所有 Client 各自本地建遮罩。
## Client 同时置位 _wipe_active 冻结本地输入，直到切图协议接管（旧场景节点随
## 换图被释放，新场景的 NetworkWorld 会以全新状态启动）。
@rpc("authority", "call_local", "reliable")
func team_wipe_presentation() -> void:
	_wipe_active = true
	_wipe_started_msec = Time.get_ticks_msec()
	_revive_attempts.clear()
	_show_team_wipe_fade()
	print("[NetworkWorld] TEAM_WIPE_PRESENTATION host=%s" % net.is_host)


## 建一层顶层黑屏遮罩（layer=128，与单人死亡黑屏同级）。只建不重建：
## RPC 重复到达时复用已有节点，避免叠加多层遮罩；换图时随场景一起释放。
func _show_team_wipe_fade() -> void:
	var tree := get_tree()
	if not tree or not MAP_SCENE_QUERY.get_map_root(tree):
		return
	if is_instance_valid(_wipe_fade_overlay):
		return
	var canvas_layer := CanvasLayer.new()
	canvas_layer.name = "TeamWipeFadeCanvas"
	canvas_layer.layer = 128
	_wipe_fade_overlay = ColorRect.new()
	_wipe_fade_overlay.name = "TeamWipeFadeOverlay"
	_wipe_fade_overlay.color = Color(0, 0, 0, 0)
	_wipe_fade_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_wipe_fade_overlay.size = MAP_SCENE_QUERY.get_map_root(tree).get_viewport().get_visible_rect().size
	canvas_layer.add_child(_wipe_fade_overlay)
	MAP_SCENE_QUERY.get_map_root(tree).add_child(canvas_layer)


## 团灭黑屏渐变驱动（Host 与 Client 通用）。Host 到时后的重启在
## _update_host_wipe（物理帧）执行；遮罩随换图自动消失。
func _process(_delta: float) -> void:
	if not _wipe_active or not is_instance_valid(_wipe_fade_overlay):
		return
	var elapsed := float(Time.get_ticks_msec() - _wipe_started_msec) / 1000.0
	_wipe_fade_overlay.color = Color(0, 0, 0, clampf(elapsed / WIPE_FADE_SECONDS, 0.0, 1.0))


func _capture_throwable_input(delta: float = 0.0) -> bool:
	var local_id := int(net.my_peer_id)
	var local_throw_state: Dictionary = _network_throwable_state.get(local_id, {})
	var held := bool(local_throw_state.get("held", false))
	var aiming := bool(local_throw_state.get("aiming", false))
	if Global.item_key_just_pressed("投掷物键"):
		_throw_reset_aim_mirror()
		if net.is_host:
			_try_host_set_throwable_held(local_id, not held)
		elif _client_ready_to_send():
			throwable_hold_request.rpc_id(1, not held)
		return true
	if not held:
		return false
	if Global.item_key_just_pressed("主武器键") or Global.item_key_just_pressed("副武器键"):
		_throw_reset_aim_mirror()
		if net.is_host:
			_try_host_set_throwable_held(local_id, false)
		elif _client_ready_to_send():
			throwable_hold_request.rpc_id(1, false)
		return true
	## ★与单机 `PlayerThrowableState._process_ready` 对齐（2026-11-03 用户：联机投掷操作和单机不一致）：
	## READY（掏出但没按 Z）阶段也允许 A/D 调落点格数 —— 旧实现只在瞄准中可调。
	if not aiming:
		if Input.is_action_just_pressed("投掷加格键"):
			_request_throwable_range(1)
		elif Input.is_action_just_pressed("投掷减格键"):
			_request_throwable_range(-1)
	if not aiming and Input.is_action_just_pressed("确定键"):
		_throw_reset_aim_mirror()
		if net.is_host:
			_try_host_set_throwable_aiming(local_id, true)
		elif _client_ready_to_send():
			throwable_aim_request.rpc_id(1, true)
		return true
	if aiming:
		## 「按住 Z」的持续瞄准（单机 PlayerThrowableState._process_aim 同款）：
		##   ① 超过 0.20s → 落点压回最低，从最近处开始往外扫；
		##   ② 重复按同一个方向键 → 落点再推远一格（换方向保留距离）；
		##   ③ 方向键只转身不移动（移动冻结见 _predict_client_local_movement / _simulate_host_players）。
		_throw_aim_hold += delta
		if not _throw_range_reset and _throw_aim_hold >= 0.20:
			_throw_range_reset = true
			_request_throwable_range_to_min()
		var dir_pressed := _pressed_direction_key()
		if dir_pressed != Vector2.ZERO:
			if dir_pressed == _throw_last_dir:
				_request_throwable_range(1)
			_throw_last_dir = dir_pressed
		if Input.is_action_just_pressed("取消键"):
			_throw_reset_aim_mirror()
			if net.is_host:
				_try_host_set_throwable_aiming(local_id, false)
			elif _client_ready_to_send():
				throwable_aim_request.rpc_id(1, false)
		elif Input.is_action_just_pressed("投掷加格键"):
			_request_throwable_range(1)
		elif Input.is_action_just_pressed("投掷减格键"):
			_request_throwable_range(-1)
		elif Input.is_action_just_released("确定键"):
			_throw_reset_aim_mirror()
			if net.is_host:
				_try_host_throw_throwable(local_id)
			elif _client_ready_to_send():
				throwable_throw_request.rpc_id(1)
		return true
	return true


## 瞄准镜像复位（换出手/放下/进瞄准/投出时清）。
func _throw_reset_aim_mirror() -> void:
	_throw_aim_hold = 0.0
	_throw_range_reset = false
	_throw_last_dir = Vector2.ZERO


## 本帧刚按下的方向键（4 向）。单机同款：按住不放只算一次，必须松手再按才继续推远。
func _pressed_direction_key() -> Vector2:
	if Input.is_action_just_pressed("右"):
		return Vector2.RIGHT
	if Input.is_action_just_pressed("左"):
		return Vector2.LEFT
	if Input.is_action_just_pressed("下"):
		return Vector2.DOWN
	if Input.is_action_just_pressed("上"):
		return Vector2.UP
	return Vector2.ZERO


## 把落点距离直接设到最低（按住 Z 的"从最近处往外扫"）。
func _request_throwable_range_to_min() -> void:
	if net.is_host:
		_try_host_set_throwable_range_to_min(int(net.my_peer_id))
	elif _client_ready_to_send():
		throwable_range_min_request.rpc_id(1)


## 本地玩家是否正在投掷瞄准（移动冻结 / 方向键只转身的唯一判据）。
func _local_player_is_throw_aiming() -> bool:
	var state: Dictionary = _network_throwable_state.get(int(net.my_peer_id), {})
	return bool(state.get("aiming", false))


func _request_throwable_range(delta: int) -> void:
	if net.is_host:
		_try_host_adjust_throwable_range(int(net.my_peer_id), delta)
	elif _client_ready_to_send():
		throwable_range_request.rpc_id(1, clampi(delta, -1, 1))


## 联机禁用离线状态机后，搬桶的D交付/放下与双手占用必须在此接管。
func _capture_oil_barrel_input() -> bool:
	var entry: Dictionary = _players.get(int(net.my_peer_id), {})
	var state := entry.get("state") as PlayerState
	if state == null or not state.carried_oil_barrel:
		return false
	var player := _player_node(entry)
	if is_instance_valid(player) and player.can_drop_oil_barrel() \
			and Input.is_action_just_pressed("功能键"):
		player.drop_oil_barrel()
	return true


func _capture_weapon_switch_input() -> void:
	if Global.item_key_just_pressed("主武器键"):
		_request_weapon_switch("primary")
	elif Global.item_key_just_pressed("副武器键"):
		_request_weapon_switch("secondary")


func _capture_weapon_raise_input() -> void:
	if not Input.is_action_just_pressed("举起放下武器键"):
		return
	if net.is_host:
		_try_host_toggle_weapon(int(net.my_peer_id))
	elif _client_ready_to_send():
		weapon_toggle_request.rpc_id(1)


## 联机接管后离线武器状态机不再读取取消键，因此这里将固定朝向意图提交给 Host。
## 投掷瞄准会先由 _capture_throwable_input() 吞掉取消键，避免两种取消操作冲突。
func _capture_facing_lock_input() -> void:
	var local_id := int(net.my_peer_id)
	var entry: Dictionary = _players.get(local_id, {})
	var node := _player_node(entry)
	if not is_instance_valid(node) or node.current_hp <= 0.0:
		return
	## ⚠ 这里**不做**任何"自动清锁"（2026-10-03 试过两种判据都不行）：
	##   · "当前不在武器模式就清锁" —— features 用例是"空手状态下显式加锁"，会被当场解掉；
	##   · "武器模式 true→false 的边沿清锁" —— 联机快照有延迟，**迟到的"放下"表现**
	##     会落在"玩家已经加锁"之后 → 照样把锁解掉。
	## 真正的清锁点放在 **Host 的放下武器动作**里（`_try_host_toggle_weapon`）：
	## 那是玩家意图明确的一次操作，不受表现层延迟影响。
	var weapon_mode: bool = node.is_weapon_mode_active()
	if not weapon_mode or node.player_in_weapon_state:
		return
	if Global.facing_lock_mode == 0:
		if Input.is_action_just_pressed("取消键"):
			_request_facing_lock(true, false)
		return
	var should_lock := Input.is_action_pressed("取消键")
	if should_lock != node.is_facing_locked():
		_request_facing_lock(false, should_lock)


func _request_facing_lock(toggle: bool, locked: bool) -> void:
	var local_id := int(net.my_peer_id)
	if net.is_host:
		_try_host_set_facing_lock(local_id, toggle, locked)
	elif _client_ready_to_send():
		var entry: Dictionary = _players.get(local_id, {})
		var node := _player_node(entry)
		if not is_instance_valid(node):
			return
		var desired_locked: bool = (not node.is_facing_locked()) if toggle else locked
		_facing_lock_requests[local_id] = desired_locked
		facing_lock_request.rpc_id(1, false, desired_locked)
		# 仅做视觉预测；最终状态由 Host 的 facing_lock_presentation 覆盖。
		node.apply_facing_lock_state(desired_locked, node.facing)


func _request_weapon_switch(slot: String) -> void:
	if net.is_host:
		_try_host_weapon_switch(int(net.my_peer_id), slot)
	elif _client_ready_to_send():
		# Client 只提交槽位意图；Host 从自身 PlayerState 校验真实装备。
		weapon_switch_request.rpc_id(1, slot)


func _capture_reload_input() -> void:
	if not Input.is_action_just_pressed("装填键"):
		return
	if net.is_host:
		_try_host_reload(int(net.my_peer_id))
	elif _client_ready_to_send():
		# Client 仅请求装填；Host 校验库存并一次性提交权威弹药结果。
		reload_request.rpc_id(1)


func _capture_shove_input() -> void:
	if not Input.is_action_just_pressed("推击键"):
		return
	if net.is_host:
		_try_host_mukiri(int(net.my_peer_id))
		_try_host_shove(int(net.my_peer_id))
	elif _client_ready_to_send():
		# 带本机位置上报（滞后补偿）：Host 按权威坐标做命中查询，需要客户端位置提示。
		shove_request.rpc_id(1, _local_claim_position())


## 覚醒（集中射撃）输入收集（C1）：構え（武器模式）中按覚醒键上报请求，
## Host 校验 awaken_type/TP/存活后统一结算并发染色表现。
func _capture_awaken_input() -> void:
	if not Input.is_action_just_pressed("覚醒键"):
		return
	if net.is_host:
		_try_host_awaken(int(net.my_peer_id))
	elif _client_ready_to_send():
		# 轻量预校验（本地 node 的武器模式由表现接口维护）减少无效请求；TP 由 Host 权威校验。
		var entry: Dictionary = _players.get(int(net.my_peer_id), {})
		var node := _player_node(entry)
		if is_instance_valid(node) and (node.is_weapon_mode_active() or (node.current_character and node.current_character.can_awaken_unarmed())):
			awaken_request.rpc_id(1)


## Client 侧"本地显示域 TP 够不够放这个技能"预校验（只减少无效请求，
## **最终判定仍以 Host 权威域为准**）。技能无耗蓝 / 找不到技能时返回 true。
func _client_has_tp_for(node: Node2D, trigger: String) -> bool:
	if not is_instance_valid(node) or not node.has_method("local_skill_tp_cost"):
		return true
	var cost: int = int(node.call("local_skill_tp_cost", trigger))
	if cost <= 0:
		return true
	var state: PlayerState = Players.get_state_for_entity(node)
	return state != null and state.current_tp >= cost


## 治疗品（3）/ 辅助品（4）输入采集。
## ★为什么必须有它（2026-11-02 审计）：联机实体的状态机被
## `_disable_network_state_machine()` 整个关掉，而消耗品键只在
## `PlayerGroundState / PlayerMeleeState / PlayerRangedState` 里读取 ——
## 于是**联机下 Host 和 Client 都按不出治疗品 / 辅助品**（单机走状态机不受影响）。
## 这里补上唯一入口：Host 本机直接结算；Client 调 `use_healing_item()` /
## `use_support_item()`，两者内部各自提交请求（Host 权威扣减 + 快照回灌）。
func _capture_item_input() -> void:
	var host_local: bool = bool(net.is_host)
	if not _client_local_ready and not host_local:
		return
	var entry: Dictionary = _players.get(int(net.my_peer_id), {})
	var node := _player_node(entry)
	if not is_instance_valid(node):
		return
	if not host_local and not _client_ready_to_send():
		return
	if Global.item_key_just_pressed("治疗品键"):
		node.use_healing_item()
	elif Global.item_key_just_pressed("辅助品键"):
		node.use_support_item()


## SA 输入收集（C2）；见切窗口已统一并入推击请求（含持桶路径）。
## Host 本机也走这里：联机实体的 `player._update_sa_state` 不运行，
## 由本函数直接结算 Host 自己的技能（不发 RPC，避免双扣）；Client 只提交意图。
## 投掷瞄准（占用确定键）时与开火一样被外层跳过。搓招缓冲由
## poll_network_motion_input 按帧代为驱动，SA 请求信任 Client 的
## validate_skill_motion 预校验（Host 无法重放输入序列，与射击瞄准同类的意图信任）。
func _capture_sa_input() -> void:
	var host_local: bool = bool(net.is_host)
	## ★2026-10-30 修复「主机用不了技能」：`_client_local_ready` 只在
	## `_setup_client_local_player` 里置 true，**Host 永远不会置位**。
	## 旧实现无条件早退 → Host 本机的 SA 请求根本走不到下面的直接结算分支。
	if not _client_local_ready and not host_local:
		return
	var entry: Dictionary = _players.get(int(net.my_peer_id), {})
	var node := _player_node(entry)
	if not is_instance_valid(node):
		return
	node.poll_network_motion_input()
	if not host_local and not _client_ready_to_send():
		return
	# Host 本机直接结算，Client 只提交意图。
	if Input.is_action_just_pressed("SA键"):
		if host_local:
			if node.validate_skill_motion("SA键"):
				node._use_skill_core("SA键", true)
		elif node.validate_skill_motion("SA键") and _client_has_tp_for(node, "SA键"):
			sa_skill_request.rpc_id(1, "SA键")
	var crouch_active: bool = node.get("_sa_crouch_active") == true
	var hold := Input.is_action_pressed("SA键")
	if host_local:
		if crouch_active:
			node.set_network_crouch_hold(hold)
	elif crouch_active:
		if hold != _sa_crouch_hold_reported:
			_sa_crouch_hold_reported = hold
			sa_crouch_hold.rpc_id(1, hold)
	elif _sa_crouch_hold_reported:
		_sa_crouch_hold_reported = false
		sa_crouch_hold.rpc_id(1, false)


func _capture_fire_input() -> void:
	var local_id := int(net.my_peer_id)
	## 咲夜搓招前两段（确定键→确定键→推击键 = ショウダウン）：按下确定键时记录蓄势。
	## 只记录、不拦截本次普通攻击请求；真正发动在推击键（`_try_host_shove` 开头收尾）。
	if Input.is_action_just_pressed("确定键"):
		if net.is_host:
			_try_host_sakuya_showdown_attack(local_id)
		elif _client_ready_to_send():
			showdown_attack_request.rpc_id(1)
	var entry: Dictionary = _players.get(local_id, {})
	var state := entry.get("state") as PlayerState
	var weapon: WeaponData = state.get_active_weapon() if state else null
	## 专属近战连段（melee_combo_hold_auto）与按住连发武器同口径：按住确定键就持续提交请求，
	## 真正能否出下一段由 Host 的连段窗口（`_combo_ready_msec` / `_combo_expire_msec`）裁决。
	var held_fire: bool = weapon != null and (weapon.fire_mode == WeaponData.FireMode.HOLD \
		or (weapon.has_melee_combo() and weapon.melee_combo_hold_auto))
	if (not held_fire and not Input.is_action_just_pressed("确定键")) or (held_fire and not Input.is_action_pressed("确定键")):
		return
	if net.is_host:
		_try_host_attack(local_id)
	elif _client_ready_to_send():
		# Client 只提交攻击意图；位置、朝向、武器、弹药和伤害均由 Host 重建与校验。
		var now := Time.get_ticks_msec()
		var interval := _get_attack_cooldown_msec(weapon) if weapon else 100
		## 三连斩（melee_combo_stages）：出招节奏由 Host 的连段窗口门控，这里只需高频重试
		## （按住自动续段时保证在 chain_window_msec 窗口内总有请求到达 Host）。
		if weapon and weapon.has_melee_combo():
			interval = mini(interval, 60)
		## 两连击：第二击的输入窗口在第一击命中帧就打开，若沿用"整套时长"的门限，
		## 连按会被本地直接吞掉（请求根本到不了 Host）。窗口内放宽到命中时刻；
		## Host 侧另有权威窗口校验，多余的请求只会被静默忽略。
		elif weapon and not weapon.is_ranged and weapon.has_melee_attack2():
			interval = mini(interval, maxi(60, _melee_combo_open_msec(weapon)))
		if now - _last_client_fire_request_msec < interval:
			return
		_last_client_fire_request_msec = now
		# 带本机位置上报（滞后补偿）：Host 的形状查询/命中判定在权威坐标上做。
		fire_request.rpc_id(1, _local_claim_position())


## 客户端自报位置（滞后补偿用）：本地预测实体当前坐标；无有效实体返回 null。
func _local_claim_position() -> Variant:
	var entry: Dictionary = _players.get(int(net.my_peer_id), {})
	var node := _player_node(entry)
	return node.global_position if is_instance_valid(node) else null


## 客户端此刻是否可以向 Host 发送「场景节点 RPC」。
##
## ★必须同时满足两点：本地世界已初始化（`_client_local_ready`）+ **已收到 Host 的首个世界快照**
## （`_initial_world_received`，等价于「Host 的 `<场景>/NetworkWorld` 节点已存在」）。
##
## 【为什么】（2026-10-13 用户真机 + 无头复现，报错逐字一致）
## RPC 按**节点路径**寻址（形如 `<场景根>/NetworkWorld`）。首图切换时 Host 的场景更重
## （大图要额外跑一次性 A* 预构建）→ 其 `NetworkWorld` 的 deferred 创建**晚于** Client；
## 而 Client 一旦本地就绪就每 50ms 发 `submit_input` → Host 树里此刻还没有该节点 →
## 引擎刷屏 `get_node: Node not found: "Map0136/NetworkWorld"` +
## `Failed to get cached node from peer …` + `Invalid packet received. Requested node was not found.`。
## `0383c02d` 只收敛了**反向**（Host→Client，见 `_send_to_ready_clients`），本方向当时漏了。
## 未就绪期间 Client 仍照常**本地预测**移动/表现（那些不走 RPC），只是暂不向 Host 提交；
## Host 首个可靠世界快照到达后即解封，不丢任何权威请求（它们本就在此窗口后才该生效）。
func _client_ready_to_send() -> bool:
	return _client_local_ready and _initial_world_received


func _capture_host_input(blocked: bool = false) -> void:
	if not _players.has(net.my_peer_id):
		return
	_set_input(net.my_peer_id, Vector2.ZERO if blocked else _read_local_direction(), false if blocked else Input.is_action_pressed("行走键"))


## 按固定节拍向 Host 提交当前输入状态。
##
## 这里发送的是“持续状态”而不是按键事件，例如方向向量和是否慢走。
## RPC 丢失时，下一次输入包会覆盖旧状态；因此该 RPC 可以使用 unreliable_ordered。
## Host 收到后才会真正改变远端玩家的速度和位置。
func _capture_client_input(delta: float, blocked: bool = false) -> void:
	# ★必须等 Host 首个世界快照（= Host 的 `<场景>/NetworkWorld` 已存在）再发：否则首图
	# 切换时 Host 建世界更慢（大图要预构建 A*），本端 `submit_input` 会命中不存在的节点路径
	# 刷屏 `Node not found: "Map0136/NetworkWorld"`（2026-10-13 用户真机复现，见 `_client_ready_to_send`）。
	# 未就绪期间仅**本地预测**移动（`_predict_client_local_movement` 照常），手感不受影响。
	if not _client_ready_to_send():
		return
	_input_accumulator += delta
	if _input_accumulator < LOCAL_INPUT_INTERVAL:
		return
	_input_accumulator = fmod(_input_accumulator, LOCAL_INPUT_INTERVAL)
	submit_input.rpc_id(1, Vector2.ZERO if blocked else _read_local_direction(), false if blocked else Input.is_action_pressed("行走键"))


func _predict_client_local_movement(blocked: bool = false) -> void:
	## 纯本地预测（不发 RPC）—— 仅需本地世界就绪，不必等 Host 快照，
	## 否则加载期玩家会"按了不动"。
	if not _client_local_ready:
		return
	var peer_id := int(net.my_peer_id)
	var entry: Dictionary = _players.get(peer_id, {})
	var node := _player_node(entry)
	if not is_instance_valid(node) or not node.network_local_prediction:
		return
	# 收包节点ALWAYS、玩家PAUSABLE：总结暂停时仍可收确认，但不得模拟已离space的玩家。
	if not node.is_inside_tree() or node.is_queued_for_deletion() or not node.can_process() or not PhysicsServer2D.body_get_space(node.get_rid()).is_valid():
		node.velocity = Vector2.ZERO
		_set_input(peer_id, Vector2.ZERO, false)
		return
	## 倒地（downed）与真死亡都令 `is_network_dead()` 为真；当前设计是倒地期间
	## 所有玩家实体都不可移动，因此 downed 与 dead 都跳过本地预测。
	var downed: bool = bool(entry.get("downed", false))
	if node.is_network_dead():
		node.velocity = Vector2.ZERO
		_set_input(peer_id, Vector2.ZERO, false)
		return
	var direction := Vector2.ZERO if blocked else _read_local_direction()
	var walking := false if blocked else Input.is_action_pressed("行走键")
	## ★2026-11-03：投掷瞄准期间原地不动，方向键只转身（与单机 PlayerThrowableState.AIM 一致）。
	if _local_player_is_throw_aiming():
		if not direction.is_zero_approx():
			node.update_facing(direction)
		node.velocity = Vector2.ZERO
		node.update_appearance(false, false)
		_set_input(peer_id, direction, false)
		return
	var moving := not direction.is_zero_approx()
	node.velocity = direction * (node.walk_speed if walking else node.run_speed)
	if moving:
		node.update_facing(direction)
	node.move_with_corner_assist()
	node.update_appearance(moving, walking)
	_set_input(peer_id, direction, walking)


func _read_local_direction() -> Vector2:
	return Global.move_input()


func _set_input(peer_id: int, direction: Vector2, walking: bool) -> void:
	if not _players.has(peer_id):
		return
	if is_finale_presentation_active():
		direction = Vector2.ZERO
		walking = false
	var entry: Dictionary = _players[peer_id]
	var normalized := direction.limit_length(1.0)
	entry["input"] = normalized
	entry["walking"] = walking
	_players[peer_id] = entry
	if net.is_host and peer_id != int(net.my_peer_id):
		if _is_auto_client_ready_input_test() and normalized.x > 0.5:
			_auto_client_ready_input_seen_by_host = true
		var previous: Vector2 = _last_logged_remote_input.get(peer_id, Vector2.INF)
		if previous != normalized:
			_last_logged_remote_input[peer_id] = normalized
			print("[NetworkWorld] HOST_INPUT peer=%d dir=(%.2f, %.2f) walk=%s" % [peer_id, normalized.x, normalized.y, walking])


## Host 权威模拟所有玩家。
##
## `_players[peer_id]` 中的 input 是最近一次 Client 提交的输入。Host 不信任
## Client 上传的位置，而是用同一套速度、碰撞和 move_and_slide() 重新计算位置。
## 因此所有攻击距离、拾取距离和子弹出生点都必须使用这里产生的 Host 坐标。
func _simulate_host_players(delta: float) -> void:
	for key: Variant in _players.keys():
		var age := float(_remote_input_age.get(int(key), 0.0)) + delta
		_remote_input_age[int(key)] = age

		var peer_id := int(key)
		var entry: Dictionary = _players[peer_id]
		var node := _player_node(entry)
		if not is_instance_valid(node):
			continue
		if not node.is_inside_tree() or node.is_queued_for_deletion() or not node.can_process() or not PhysicsServer2D.body_get_space(node.get_rid()).is_valid():
			node.velocity = Vector2.ZERO
			_set_input(peer_id, Vector2.ZERO, false)
			continue
		if is_finale_presentation_active():
			node.velocity = Vector2.ZERO
			_set_input(peer_id, Vector2.ZERO, false)
			_sync_state_from_node(peer_id, node, false, false)
			continue
		if node.has_method("is_network_dead") and node.is_network_dead():
			_clear_host_combat_state_for_dead_peer(peer_id)
			# 倒地与真死亡都冻结移动。倒地只保留等待救援，不再允许爬行。
			node.velocity = Vector2.ZERO
			_set_input(peer_id, Vector2.ZERO, false)
			_sync_state_from_node(peer_id, node, false, false)
			continue
		if node.get("network_swallow_locked") == true:
			# 丸呑み（C3）：被吞玩家由 EnemySwallowState 冻结在吞入点，
			# 不吃提交输入（_hide_victim 的 set_physics_process(false) 挡不住
			# 本函数的直接移动，必须在此显式冻结，否则会从 Hunterγ 肚子里走出去）。
			node.velocity = Vector2.ZERO
			_set_input(peer_id, Vector2.ZERO, false)
			_sync_state_from_node(peer_id, node, false, false)
			continue
		var direction: Vector2 = entry.get("input", Vector2.ZERO)
		var walking: bool = bool(entry.get("walking", false))
		if peer_id != int(net.my_peer_id) and float(_remote_input_age.get(peer_id, 0.0)) > REMOTE_INPUT_TIMEOUT_SECONDS:
			## 仅在Host端清零过期远端输入；本地Host输入每帧会被_capture_host_input刷新。
			direction = Vector2.ZERO
			walking = false
		## ★2026-11-03：投掷瞄准期间原地不动、方向键只转身（与单机 PlayerThrowableState.AIM 一致）。
		## 输入方向仍用于转身（否则联机里无法改投掷方向），但不产生位移。
		if _is_host_throwable_aiming(peer_id):
			if not direction.is_zero_approx():
				node.update_facing(direction)
			node.velocity = Vector2.ZERO
			node.move_with_corner_assist()
			node.update_appearance(false, false)
			_sync_state_from_node(peer_id, node, false, false)
			continue
		var moving := not direction.is_zero_approx()
		node.velocity = direction * (node.walk_speed if walking else node.run_speed)
		if moving:
			node.update_facing(direction)
		node.move_with_corner_assist()
		node.update_appearance(moving, walking)
		_sync_state_from_node(peer_id, node, moving, walking)


func _sync_state_from_node(peer_id: int, node: CharacterBody2D, moving: bool, walking: bool) -> void:
	if not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var state := entry.get("state") as PlayerState
	if state:
		state.position = node.global_position
		state.facing = node.facing
		state.current_hp = node.current_hp
	entry["moving"] = moving
	entry["walking"] = walking
	_players[peer_id] = entry


func _register_host_player(peer_id: int, node: CharacterBody2D, is_preplaced: bool) -> void:
	if not is_instance_valid(node) or _players.has(peer_id):
		return
	var state := _find_or_create_player_state(peer_id, "", node.current_hp)
	# 章节推进复活：上一章真死亡的玩家在新场景按满血归队。
	# 倒地/死亡是场景运行时状态（entry 字段），换图后 entry 全新，无需清理；
	# 只有会话 PlayerState 的 HP 需要在这里兜底恢复，否则会以 0 HP 站立出场。
	# 这同时解决了"一人死亡、全员卡安全门"的软锁：过门后死者满血回归。
	if state.current_hp <= 0.0:
		state.current_hp = state.get_max_hp()
	state.owner_peer_id = peer_id
	node.configure_network_entity(peer_id, peer_id)
	node.exit_weapon_mode()
	# PlayerSpawnSlot 的编号与网络座位号一一对应，不能使用当前 _players.size()：
	# 掉线/重连和 Client 预置玩家初始化都会让字典顺序与座位号不同。
	var seat_index := _ensure_player_state_seat(state)
	if not is_preplaced:
		node.global_position = _spawn_position(seat_index)
	state.position = node.global_position
	state.facing = node.facing
	Players.register_entity(node, seat_index)
	_attach_player_nameplate(node, peer_id, seat_index)
	# Host 也走同一套表现初始化，保证新实体的角色、HP 和朝向与 PlayerState 一致。
	node.apply_network_spawn_state(state.character, state.current_hp, node.global_position, state.facing, true)
	if node.resume_seat_form(state):
		_awaken_active_peers[peer_id] = true
	# 角色绑定必须先于任何举枪渲染，避免新建镜像以「无角色」查武器图。
	if _is_network_regression_loadout():
		_configure_network_loadout(state, node)
	if peer_id == net.my_peer_id:
		_set_local_player(node, seat_index)
	_players[peer_id] = {
		"node": node,
		"state": state,
		"input": Vector2.ZERO,
		"moving": false,
		"walking": false,
	}
	_remote_input_age[peer_id] = 0.0
	_sync_state_from_node(peer_id, node, false, false)
	_connect_host_player_damage_signal(peer_id, node)
	print("[NetworkWorld] HOST_SPAWN peer=%d preplaced=%s" % [peer_id, is_preplaced])


func _connect_host_player_damage_signal(peer_id: int, node: CharacterBody2D) -> void:
	if not net.is_host or not is_instance_valid(node) or not node.has_signal("network_damage_applied"):
		return
	var callback := Callable(self, "_on_host_player_damage_applied").bind(peer_id)
	if not node.is_connected("network_damage_applied", callback):
		node.connect("network_damage_applied", callback)


func _connect_host_enemy_damage_signal(entity_id: int, node: CharacterBody2D) -> void:
	if not net.is_host or not is_instance_valid(node) or not node.has_signal("network_damage_applied"):
		return
	var callback := Callable(self, "_on_host_enemy_damage_applied").bind(entity_id)
	if not node.is_connected("network_damage_applied", callback):
		node.connect("network_damage_applied", callback)
	## 正面抗性「無効」表现（0 伤害，独立通道；2026-09-25 用户实测客户端看不到）
	if node.has_signal("network_block_applied"):
		var block_cb := Callable(self, "_on_host_enemy_block_applied").bind(entity_id)
		if not node.is_connected("network_block_applied", block_cb):
			node.connect("network_block_applied", block_cb)


## Host 收到玩家实体受伤信号（player.take_damage → network_damage_applied）。
## 【时序】信号在 take_damage() 内部、`_die()` 之前发出 —— 此刻 current_hp 已扣减，
## 但躺地表现尚未播放。这里只把"HP 归零"登记为权威倒地状态；躺地表现由
## player._die() 自己完成，碰撞再启用交给 _update_host_downed 下一帧 reconcile，
## 避免与 _apply_network_death_state 中 deferred 关闭碰撞的写入争抢顺序。
func _on_host_player_damage_applied(damage: float, position: Vector2, _is_headshot: bool, peer_id: int) -> void:
	if not net.is_host or damage <= 0.0:
		return
	_send_to_ready_clients(&"player_hurt_presentation", [peer_id, damage, position])
	var entry: Dictionary = _players.get(peer_id, {})
	var node := _player_node(entry)
	if is_instance_valid(node) and node.current_hp <= 0.0:
		_handle_host_player_downed(peer_id)


## Host：HP 归零的玩家被オートスプレー救回（player._die 联机分支）后调用。
## 伤害信号先于 _die() 把 entry["downed"] 登记为 true，喷雾复活必须清掉，
## 否则 _update_host_downed 下一帧会把满血玩家 reconcile 回倒地流血。
func notify_player_revived(node: Node2D) -> void:
	if not net.is_host:
		return
	var peer_id := _peer_id_for_node(node)
	if peer_id <= 0:
		return
	var entry: Dictionary = _players.get(peer_id, {})
	if bool(entry.get("downed", false)):
		entry["downed"] = false
		entry["downed_hp"] = 0.0
		_players[peer_id] = entry
		if is_instance_valid(node) and node.has_method("set_network_downed"):
			node.call("set_network_downed", false)
		print("[NetworkWorld] HOST_AUTO_SPRAY_REVIVE peer=%d" % peer_id)


## Host：把 HP 归零的玩家登记为倒地（可救援）。流血池从 DOWNED_BLEED_HP 满值起算。
## 已倒地/已真死亡的玩家直接忽略 —— take_damage 对躺地实体本就不生效
## （_is_dying 挡板），这里是防御性的二次进入保护。
func _handle_host_player_downed(peer_id: int) -> void:
	if not net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	if bool(entry.get("downed", false)) or bool(entry.get("dead", false)):
		return
	entry["downed"] = true
	entry["dead"] = false
	entry["downed_hp"] = DOWNED_BLEED_HP
	_players[peer_id] = entry
	print("[NetworkWorld] HOST_DOWNED peer=%d bleed_hp=%.0f" % [peer_id, DOWNED_BLEED_HP])


func _on_host_enemy_block_applied(position: Vector2, entity_id: int) -> void:
	if net.is_host:
		_send_to_ready_clients(&"enemy_block_presentation", [entity_id, position])


func _on_host_enemy_damage_applied(damage: float, position: Vector2, is_headshot: bool,
		backstab: bool, entity_id: int) -> void:
	if net.is_host and damage > 0.0:
		_send_to_ready_clients(&"enemy_hurt_presentation", [entity_id, damage, position, is_headshot, backstab])


func _add_host_peer(peer_id: int) -> void:
	if _players.has(peer_id):
		return
	var node := _instantiate_player(_spawn_position(_players.size() - 1), peer_id)
	_register_host_player(peer_id, node, false)
	_broadcast_spawn_player(peer_id)


# ---------------------------------------------------------------- Host-authoritative combat

func _is_network_regression_loadout() -> bool:
	return "--net-test=host" in OS.get_cmdline_user_args() and _get_network_primary_loadout_weapon() != null


func _configure_network_loadout(state: PlayerState, node: CharacterBody2D) -> void:
	var primary_weapon := _get_network_primary_loadout_weapon()
	if not state or not is_instance_valid(node) or not primary_weapon or not NETWORK_KNIFE:
		return
	# 不使用 WeaponData.weapon_slot：现有手枪和小刀资源都写成了 1。
	# 正常联机默认手枪；无头回归可由本机启动参数选择白名单中的主武器，仍不接受 Client RPC 的武器数据。
	state.equipment["primary"] = primary_weapon
	state.equipment["secondary"] = NETWORK_KNIFE
	state.active_weapon_slot = "primary"
	state.set_magazine_ammo(primary_weapon.item_id, primary_weapon.magazine_capacity)
	node.enter_weapon_mode(primary_weapon)
	node.set_weapon_ready_frame()


func _get_network_primary_loadout_weapon() -> WeaponData:
	var has_pickup_test := false
	for argument: String in OS.get_cmdline_user_args():
		if argument == "--net-test-pickup" or argument == "--net-test-throwable-pickup":
			has_pickup_test = true
			continue
		if not argument.begins_with("--net-test-weapon="):
			continue
		var weapon_id := argument.trim_prefix("--net-test-weapon=")
		var requested := _get_network_weapon_data_by_id(weapon_id)
		if requested and requested.is_ranged:
			return requested
		push_warning("[NetworkWorld] 忽略无效的联机回归主武器: %s" % weapon_id)
	# 掉落物回归必须从“已装备的另一把远程武器”开始，才能验证替换与旧武器回落。
	# 仅对专用无头测试提供默认值，不改变正常联机大厅的权威装备来源。
	return NETWORK_SMG if has_pickup_test else null

func _get_network_weapon_data_by_id(weapon_id: String) -> WeaponData:
	return Whitelist.weapon_by_id(weapon_id)


func _get_network_throwable_data_by_id(item_id: String) -> ThrowableData:
	return Whitelist.throwable_by_id(item_id)


func _get_network_special_data(special_id: String) -> SpecialEnemyData:
	return Whitelist.special_by_id(special_id)


func _get_network_variant_data(variant_id: String) -> ZombieVariant:
	return Whitelist.variant_by_id(variant_id)


func _get_host_throwable_state(peer_id: int) -> Dictionary:
	return _network_throwable_state.get(peer_id, {"held": false, "aiming": false, "range": THROW_RANGE_DEFAULT}) as Dictionary


func _is_host_throwable_held(peer_id: int) -> bool:
	return bool(_get_host_throwable_state(peer_id).get("held", false))


## 投掷瞄准中（单机 PlayerThrowableState.AIM：原地不动、方向键只转身）。
func _is_host_throwable_aiming(peer_id: int) -> bool:
	return bool(_get_host_throwable_state(peer_id).get("aiming", false))


## 玩家死亡后取消其投掷、主动救援和举放过渡；保留其他队友对该倒地玩家的救援进度。
func _clear_host_combat_state_for_dead_peer(peer_id: int) -> void:
	if not net.is_host:
		return
	if _is_host_throwable_held(peer_id):
		_network_throwable_state[peer_id] = {"held": false, "aiming": false, "range": THROW_RANGE_DEFAULT}
		_apply_host_throwable_presentation(peer_id)
	_revive_attempts.erase(peer_id)
	_weapon_transition_state.erase(peer_id)
	_combat_busy_until_msec.erase(peer_id)
	_host_melee_combo_window.erase(peer_id)
	_send_host_facing_lock_state(peer_id)


func _apply_host_throwable_presentation(peer_id: int) -> void:
	if not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if not is_instance_valid(node):
		return
	var throw_state := _get_host_throwable_state(peer_id)
	var td: ThrowableData = state.throwable if state else null
	node.apply_network_throwable_presentation(td, bool(throw_state.get("held", false)), bool(throw_state.get("aiming", false)), int(throw_state.get("range", THROW_RANGE_DEFAULT)))


func _try_host_set_throwable_held(peer_id: int, held: bool) -> void:
	if not net.is_host or not _players.has(peer_id) or _is_host_combat_busy(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if not is_instance_valid(node) or not state or node.current_hp <= 0.0:
		return
	var td: ThrowableData = state.throwable
	if held and not td:
		return
	_network_throwable_state[peer_id] = {"held": held, "aiming": false, "range": clampi(int(_get_host_throwable_state(peer_id).get("range", THROW_RANGE_DEFAULT)), 0, td.throw_range_max if td else 0)}
	if held:
		node.exit_weapon_mode()
		node.unlock_facing()
	_apply_host_throwable_presentation(peer_id)
	_send_to_ready_clients(&"throwable_state_presentation", [peer_id, td.item_id if td else "", held, false, int(_get_host_throwable_state(peer_id).get("range", THROW_RANGE_DEFAULT))])
	_send_host_facing_lock_state(peer_id)


func _try_host_set_throwable_aiming(peer_id: int, aiming: bool) -> void:
	if not net.is_host or not _players.has(peer_id) or _is_host_combat_busy(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	var throw_state := _get_host_throwable_state(peer_id)
	var td: ThrowableData = state.throwable if state else null
	if not is_instance_valid(node) or not td or not bool(throw_state.get("held", false)) or node.current_hp <= 0.0:
		return
	throw_state["aiming"] = aiming
	_network_throwable_state[peer_id] = throw_state
	_apply_host_throwable_presentation(peer_id)
	_send_to_ready_clients(&"throwable_state_presentation", [peer_id, td.item_id, true, aiming, int(throw_state.get("range", THROW_RANGE_DEFAULT))])
	_send_host_facing_lock_state(peer_id)


func _try_host_adjust_throwable_range(peer_id: int, delta: int) -> void:
	if _host_finale_actions_blocked() or not net.is_host or not _players.has(peer_id) or abs(delta) > 1:
		return
	var entry: Dictionary = _players[peer_id]
	var state := entry.get("state") as PlayerState
	var throw_state := _get_host_throwable_state(peer_id)
	var td: ThrowableData = state.throwable if state else null
	## 2026-11-03：READY（掏出未瞄准）阶段也允许调距 —— 与单机 PlayerThrowableState 一致。
	if not td or not bool(throw_state.get("held", false)):
		return
	throw_state["range"] = clampi(int(throw_state.get("range", THROW_RANGE_DEFAULT)) + delta,
		maxi(0, td.throw_range_min), td.throw_range_max)
	_network_throwable_state[peer_id] = throw_state
	_apply_host_throwable_presentation(peer_id)
	_send_to_ready_clients(&"throwable_state_presentation",
		[peer_id, td.item_id, true, bool(throw_state.get("aiming", false)), int(throw_state["range"])])


## 把落点距离直接压到最低（按住 Z 的"从最近处往外扫"）。
func _try_host_set_throwable_range_to_min(peer_id: int) -> void:
	if _host_finale_actions_blocked() or not net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var state := entry.get("state") as PlayerState
	var throw_state := _get_host_throwable_state(peer_id)
	var td: ThrowableData = state.throwable if state else null
	if not td or not bool(throw_state.get("held", false)):
		return
	throw_state["range"] = maxi(0, td.throw_range_min)
	_network_throwable_state[peer_id] = throw_state
	_apply_host_throwable_presentation(peer_id)
	_send_to_ready_clients(&"throwable_state_presentation",
		[peer_id, td.item_id, true, bool(throw_state.get("aiming", false)), int(throw_state["range"])])


func _try_host_throw_throwable(peer_id: int) -> void:
	if not net.is_host or not _players.has(peer_id) or _is_host_combat_busy(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	var throw_state := _get_host_throwable_state(peer_id)
	var td: ThrowableData = state.throwable if state else null
	if not is_instance_valid(node) or not td or node.current_hp <= 0.0 or not bool(throw_state.get("held", false)) or not bool(throw_state.get("aiming", false)):
		return
	var start := node.global_position
	var landing_position: Vector2 = start + node.get_facing_vector() * (clampi(int(throw_state.get("range", THROW_RANGE_DEFAULT)), 0, td.throw_range_max) * 32.0)
	state.consume_throwable()
	_network_throwable_state[peer_id] = {"held": false, "aiming": false, "range": THROW_RANGE_DEFAULT}
	if state.throwable and state.throwable_count > 0:
		# 炸药类叠数投掷物：槽没空 → 保留举起外观，只清瞄准状态
		node.apply_network_throwable_presentation(td, false, false, THROW_RANGE_DEFAULT)
		_send_to_ready_clients(&"throwable_state_presentation", [peer_id, td.item_id, false, false, 3])
	else:
		node.apply_network_throwable_presentation(null, false, false, THROW_RANGE_DEFAULT)
		_send_to_ready_clients(&"throwable_state_presentation", [peer_id, "", false, false, 3])
	## ★2026-11-01：末位 `damage_players` 由 false 改 true。
	## 原来写死 false → 联机里燃烧瓶/酸瓶的火海对玩家**完全无害**（单机却会烧到）。
	## 现在统一传 true，真正的开关交给房间设置 `HitResolver.hazard_hurts_players()`
	## （`FirePatch._burn()` 里判，单机恒 true、联机读房主选项）。
	ThrowableProjectile.spawn(td, start, landing_position, node, true, true)
	_send_to_ready_clients(&"throwable_presentation", [peer_id, td.item_id, start, landing_position])
	print("[NetworkWorld] HOST_THROWABLE peer=%d item=%s" % [peer_id, td.item_id])


## 一次攻击的冷却时长（毫秒）。`stage` = 这次用的段数（第二击时长通常不同）。
func _get_attack_cooldown_msec(wd: WeaponData, stage: int = 1) -> int:
	var seconds := 0.0
	if wd.is_ranged:
		for index: int in range(wd.attack_char_sequence.size()):
			seconds += wd.get_attack_frame_duration(index)
	elif stage == 2 and wd.has_melee_attack2():
		var seq2: Array[int] = wd.get_melee_attack2_char_sequence()
		for index: int in range(seq2.size()):
			seconds += wd.get_melee_attack2_frame_duration(index)
	else:
		var melee_sequence: Array[int] = wd.get_melee_attack_char_sequence()
		for index: int in range(melee_sequence.size()):
			seconds += wd.get_melee_attack_frame_duration(index)
	seconds = maxf(0.1, seconds / maxf(0.01, wd.attack_speed))
	return int(roundi(seconds * 1000.0))


func _is_host_combat_busy(peer_id: int, allow_carry_shove: bool = false) -> bool:
	var entry: Dictionary = _players.get(peer_id, {})
	var state := entry.get("state") as PlayerState
	return (not allow_carry_shove and state != null and state.carried_oil_barrel) or _host_finale_actions_blocked() \
		or Time.get_ticks_msec() < int(_combat_busy_until_msec.get(peer_id, 0))


func _get_network_weapon_transition_duration(wd: WeaponData) -> float:
	if not wd:
		return 0.1
	var duration := 0.0
	for index: int in range(wd.get_raise_char_sequence().size()):
		duration += wd.get_raise_frame_duration(index)
	return maxf(0.1, duration)


func _clear_host_weapon_transition_after(peer_id: int, duration: float) -> void:
	if duration > 0.0 and is_inside_tree():
		await get_tree().create_timer(duration).timeout
	if is_inside_tree():
		_weapon_transition_state.erase(peer_id)


## Host 侧武器举/放的**唯一发起入口**（「举起放下武器键」与「主/副武器键」共用）。
## 过渡期间锁住其它战斗输入；两端表现由 weapon_transition_presentation 统一驱动。
func _begin_host_weapon_transition(peer_id: int, node: Node2D, wd: WeaponData, raising: bool) -> void:
	var duration := _get_network_weapon_transition_duration(wd)
	_combat_busy_until_msec[peer_id] = Time.get_ticks_msec() + int(ceili(duration * 1000.0))
	_weapon_transition_state[peer_id] = "raising" if raising else "lowering"
	node.play_network_weapon_transition(wd, raising)
	_send_to_ready_clients(&"weapon_transition_presentation", [peer_id, wd.item_id, raising])
	_clear_host_weapon_transition_after(peer_id, duration)


## ★主/副武器键（数字键 1/2、手机「主武器」按钮）在联机下的语义 —— 必须与单机
## PlayerIdleState / PlayerWalkState / PlayerRunState / PlayerPistolState / PlayerKnifeState 完全一致：
##   未举枪 → **举起**该槽位武器；已举枪 + 同槽位 → 放下；已举枪 + 异槽位 → 切换并举起。
##
## 【2026-09-30 修复「手机端多人模式举不起武器」的根因】
## 旧实现只有一个分支：`if state.active_weapon_slot == slot: return` 然后
## `if node.is_weapon_mode_active(): node.enter_weapon_mode(wd)` —— 也就是说**未举枪时按
## 主武器键什么都不做**（未举枪时 active_weapon_slot 本就默认 primary，第一道闸门直接返回）。
## 结果：联机里唯一能举枪的入口只剩「举起放下武器键」(PC=Shift)。
## 手机端此前**没有**该按钮（BtnHold 是 09-30 才补的），玩家只能按「主武器」→ 永久举不起来。
## 单机同键走 PlayerIdleState._try_raise_weapon 能举起，所以只有联机坏 —— 与玩家反馈一致。
func _try_host_weapon_switch(peer_id: int, slot: String) -> void:
	if not net.is_host or not _players.has(peer_id):
		return
	if slot != "primary" and slot != "secondary":
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if not is_instance_valid(node) or not state or node.current_hp <= 0.0 or _is_host_combat_busy(peer_id) or _is_host_throwable_held(peer_id):
		return
	## ★空槽位 = 空手举拳（2026-11-17）：先切槽位，再由 get_active_weapon() 派生拳套。
	## 与单机 PlayerGroundState/_RangedState/_MeleeState 的 _try_raise_weapon 同一口径。
	var previous_slot: String = state.active_weapon_slot
	state.active_weapon_slot = slot
	var wd: WeaponData = state.get_active_weapon()
	if not wd or wd.weapon_state_name.is_empty():
		return
	if not node.is_weapon_mode_active():
		## 未举枪 → 举起（走与「举起放下武器键」同一条过渡链，保持表现一致）
		_begin_host_weapon_transition(peer_id, node, wd, true)
		print("[NetworkWorld] HOST_WEAPON_SWITCH peer=%d slot=%s weapon=%s raise=true" % [peer_id, slot, wd.item_id])
		return
	if previous_slot == slot:
		## 觉醒形态下数字键只切格、不放下（放下由「举起放下武器键」负责，且会解除觉醒）。
		if state.awaken_form_active:
			return
		## 已举枪 + 同槽位 → 放下（与单机 PlayerPistolState / PlayerKnifeState
		## 「同槽位→放下」对齐；旧实现是静默 return，与单机不一致）。
		_begin_host_weapon_transition(peer_id, node, wd, false)
		print("[NetworkWorld] HOST_WEAPON_SWITCH peer=%d slot=%s lower=true" % [peer_id, slot])
		return
	node.enter_weapon_mode(wd)
	node.set_weapon_ready_frame()
	print("[NetworkWorld] HOST_WEAPON_SWITCH peer=%d slot=%s weapon=%s" % [peer_id, slot, wd.item_id])


func _try_host_toggle_weapon(peer_id: int) -> void:
	if not net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	var wd: WeaponData = state.get_active_weapon() if state else null
	if not is_instance_valid(node) or not wd or node.current_hp <= 0.0 or _is_host_combat_busy(peer_id) or _is_host_throwable_held(peer_id):
		return
	var raising: bool = not node.is_weapon_mode_active()
	## ★2026-10-03：**放下武器**是"朝向锁"唯一该被解除的时机（它本是"举着武器时按取消键"
	## 的姿势能力，武器收起后玩家没有途径再解锁；锁残留会让人物无法转身）。
	## 判据挂在 Host 的这次**明确动作**上，而不是 `_capture_facing_lock_input` 的状态推断 ——
	## 后者会被"空手显式加锁"和"迟到的放下快照"两种时序误伤（详见该函数的注释）。
	if not raising and node.is_facing_locked():
		node.apply_facing_lock_state(false, node.facing)
		_send_host_facing_lock_state(peer_id)
	## 同上：放下的瞬间也解除覚醒（构势系状态，武器收起即失效）。
	if not raising and node.has_method("deactivate_awaken"):
		node.call("deactivate_awaken")
	_begin_host_weapon_transition(peer_id, node, wd, raising)
	print("[NetworkWorld] HOST_WEAPON_TOGGLE peer=%d transition=%s" % [peer_id, _weapon_transition_state[peer_id]])


## Host 保留唯一朝向权威：客户端仅提交操作意图，结果通过可靠确认回传。
func _try_host_set_facing_lock(peer_id: int, toggle: bool, locked: bool) -> void:
	if not net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	if not is_instance_valid(node) or node.current_hp <= 0.0 or not node.is_weapon_mode_active() or _is_host_combat_busy(peer_id) or _is_host_throwable_held(peer_id):
		_send_host_facing_lock_state(peer_id)
		return
	var desired_locked: bool = (not node.is_facing_locked()) if toggle else locked
	node.apply_facing_lock_state(desired_locked, node.facing)
	_send_host_facing_lock_state(peer_id)
	print("[NetworkWorld] HOST_FACING_LOCK peer=%d locked=%s" % [peer_id, node.is_facing_locked()])


func _send_host_facing_lock_state(peer_id: int) -> void:
	if not net.is_host or peer_id <= 1 or not _players.has(peer_id):
		return
	var node := _player_node(_players.get(peer_id, {}))
	if not is_instance_valid(node):
		return
	_send_to_ready_clients(&"facing_lock_presentation", [peer_id, node.is_facing_locked(), node.get_locked_facing()])


## Host 权威换弹：立即提交库存/弹夹结果，并在动画持续时间内锁住射击、切枪和举放。
## 这样客户端永远不能伪造备用弹药或通过重复 RPC 多扣/多装。
## ★返回值 = 是否**真的**开始了这次装填（2026-09-30）：空弹开火要自动接装填，
## 调用方必须能区分「已装填」与「没弹药/已满/正忙」——后者要退回空弹音效。
func _try_host_reload(peer_id: int) -> bool:
	if not net.is_host or not _players.has(peer_id) or _is_host_combat_busy(peer_id):
		return false
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if not is_instance_valid(node) or not state or node.current_hp <= 0.0 or not node.is_weapon_mode_active() or _is_host_throwable_held(peer_id):
		return false
	var wd := state.get_active_weapon()
	if not wd or not wd.is_ranged or wd.magazine_capacity <= 0:
		return false
	var current := state.get_magazine_ammo(wd.item_id)
	var missing := maxi(0, wd.magazine_capacity - current)
	if missing <= 0:
		return false
	## 无限备弹（WeaponData.ammo_is_infinite，如手枪）分支 —— 2026-09-26 用户实测
	## 「手枪无限备弹不是无限的，还是会被打完」的根因：本函数是联机装填的**唯一**权威
	## 路径，旧实现直接 `count_ammo_item` → 手枪根本不消耗 ammo_item，库存恒 0 →
	## `load_count = 0` → 静默 return → 弹夹打空后再也装不上（单机走 PlayerReloadState，
	## 那里一直有 `has_infinite_ammo()` 分支，所以只有联机坏）。规则与单机
	## PlayerReloadState._do_reload / _load_one_shell 完全对齐：装到满、不扣库存。
	var load_count: int = missing
	if not wd.has_infinite_ammo():
		var available := state.count_ammo_item(wd.ammo_item_id)
		load_count = mini(missing, available)
		if load_count <= 0:
			return false
		if state.consume_ammo_item(wd.ammo_item_id, load_count) != load_count:
			return false
	state.set_magazine_ammo(wd.item_id, current + load_count)
	var duration := _get_network_reload_duration(wd, load_count)
	_combat_busy_until_msec[peer_id] = Time.get_ticks_msec() + int(ceili(duration * 1000.0))
	node.play_network_reload_presentation(wd, load_count)
	_send_to_ready_clients(&"reload_presentation", [peer_id, wd.item_id, current + load_count, load_count])
	print("[NetworkWorld] HOST_RELOAD peer=%d weapon=%s loaded=%d ammo=%d" % [peer_id, wd.item_id, load_count, current + load_count])
	return true


func _get_network_reload_duration(wd: WeaponData, load_count: int) -> float:
	if not wd:
		return 0.1
	var duration := wd.reload_wait_duration
	if wd.reload_mode == WeaponData.ReloadMode.SHOTGUN:
		for index: int in range(wd.get_shotgun_loop_char_sequence().size()):
			duration += wd.get_shotgun_loop_frame_duration(index) * load_count
		for index: int in range(wd.get_shotgun_end_char_sequence().size()):
			duration += wd.get_shotgun_end_frame_duration(index)
	else:
		for index: int in range(wd.get_reload_char_sequence().size()):
			duration += wd.get_reload_frame_duration(index)
	return maxf(0.1, duration)


## Host 权威：记录咲夜搓招前两段（确定键）的蓄势（只记录输入，不消费普通攻击、不改状态）。
func _try_host_sakuya_showdown_attack(peer_id: int) -> void:
	if not net.is_host or _host_finale_actions_blocked() or not _players.has(peer_id):
		return
	var node := _player_node(_players[peer_id])
	if not is_instance_valid(node) or not node.has_method("sakuya_try_showdown_attack"):
		return
	node.call("sakuya_try_showdown_attack")


## Host 权威推击：客户端只发送一次意图；命中查询、击退和疲劳均只在 Host 执行。
func _try_host_shove(peer_id: int, claimed_position: Variant = null) -> void:
	if not net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	if not is_instance_valid(node):
		return
	## 咲夜搓招收尾（确定键→确定键→推击键 = ショウダウン）：先于推击校验（疲劳/忙碌也能发动，
	## 与单机 `_try_shove_interrupt` 同序）；发动成功 → 消费本次推击并广播表现给 Client。
	if not _host_finale_actions_blocked() and node.has_method("sakuya_try_showdown_finish") \
			and bool(node.call("sakuya_try_showdown_finish")):
		_broadcast_showdown_presentation(peer_id)
		return
	if _is_host_combat_busy(peer_id, true):
		return
	var state := entry.get("state") as PlayerState
	if not state or node.current_hp <= 0.0 or not node.can_shove() or _is_host_throwable_held(peer_id):
		return
	# 2026-10-30 用户需求：不举武器也能推击。与单机 _try_shove_interrupt 对齐，
	# 只要当前槽位有武器数据即可（空手状态也拿得到 active_weapon）。
	# 滞后补偿：推击的命中查询在权威坐标上做，先对齐客户端自报位置。
	_apply_lag_compensated_position(peer_id, node, claimed_position)
	var wd := state.get_active_weapon()
	if not wd:
		return
	## 2026-11-04：推击改为**逐帧时长**（同武器举放），整段长度必须逐帧求和 ——
	## 旧的「统一时长 × 帧数」在逐帧配置下会把战斗忙窗口算错。
	## 角色默认推击序列（CharacterData.shove_char_sequence）优先于武器配置，走 Player 统一解析。
	var duration := maxf(0.05, float(node.call("get_shove_total_duration", wd)) \
		if node.has_method("get_shove_total_duration") else wd.get_shove_total_duration())
	_combat_busy_until_msec[peer_id] = Time.get_ticks_msec() + int(ceili(duration * 1000.0))
	var facing: Vector2 = node.get_facing_vector()
	node.on_shove_performed()
	node.play_network_shove_presentation(wd)
	_send_to_ready_clients(&"shove_presentation", [peer_id, wd.item_id])
	_schedule_host_shove_hit(node, wd, facing)
	print("[NetworkWorld] HOST_SHOVE peer=%d weapon=%s" % [peer_id, wd.item_id])


## Host 确认发动ショウダウン后：广播给 Client 重播同一套演出（纯表现，不结算伤害/无敌）。
func _broadcast_showdown_presentation(peer_id: int) -> void:
	_send_to_ready_clients(&"showdown_presentation", [peer_id])
	print("[NetworkWorld] HOST_SHOWDOWN peer=%d" % peer_id)


@rpc("authority", "call_remote", "reliable")
func showdown_presentation(peer_id: int) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var node := _player_node(_players[peer_id])
	if is_instance_valid(node) and node.has_method("play_network_showdown_presentation"):
		node.call("play_network_showdown_presentation")
	print("[NetworkWorld] CLIENT_SHOWDOWN peer=%d" % peer_id)


@rpc("any_peer", "call_remote", "reliable")
func showdown_attack_request() -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	_try_host_sakuya_showdown_attack(sender)


func _schedule_host_shove_hit(node: CharacterBody2D, wd: WeaponData, facing: Vector2) -> void:
	var token: int = node._network_attack_token
	if not is_inside_tree():
		return
	## 命中帧之前的逐帧时长之和（旧写法「统一时长 × 索引」在逐帧配置下会提前/延后判定）。
	## 角色默认推击序列优先（Player 统一解析），未配则用武器自己的。
	var delay := float(node.call("get_shove_hit_delay", wd)) \
		if node.has_method("get_shove_hit_delay") else wd.get_shove_hit_delay()
	if delay > 0.0:
		await get_tree().create_timer(delay).timeout
	if is_inside_tree() and is_instance_valid(node) and node.is_inside_tree() \
			and token == node._network_attack_token and not node._is_dying:
		_perform_host_shove(node, wd, facing)


func _perform_host_shove(node: CharacterBody2D, wd: WeaponData, facing: Vector2) -> void:
	if _host_finale_actions_blocked():
		return
	var shape := RectangleShape2D.new()
	shape.size = wd.shove_range_size
	var query := PhysicsShapeQueryParameters2D.new()
	query.shape = shape
	var center := node.global_position + facing * wd.shove_range_forward_offset
	query.transform = Transform2D(0.0, center)
	query.collision_mask = HitResolver.ENEMY_HIT_MASK
	query.exclude = [node.get_rid()]
	query.collide_with_bodies = true
	query.collide_with_areas = true
	var results: Array[Dictionary] = node.get_world_2d().direct_space_state.intersect_shape(query, 64)
	var hit_enemies: Dictionary = {}
	var entries: Array = _enemies.values()
	for result: Dictionary in results:
		var collider := result.get("collider") as Node
		if not is_instance_valid(collider):
			continue
		## collider 可能是敌人的子碰撞体（HurtArea）；由 HitResolver 统一解析归属（含祖先判定）。
		var enemy := HitResolver.find_owning_enemy(collider, entries, _resolve_enemy_entry) as Node2D
		if enemy == null:
			continue
		var enemy_id := enemy.get_instance_id()
		if not hit_enemies.has(enemy_id):
			hit_enemies[enemy_id] = true
			enemy.take_damage(0.0, wd.shove_knockback_force, facing, false, wd.shove_knockback_duration, 0.0, int(Time.get_ticks_msec()))
			print("[NetworkWorld] HOST_SHOVE_HIT enemy=%s" % enemy.name)
	## 推中敌人的击中音（2026-11-04）：`wd.shove_sound`（起手动作音）已由
	## `play_network_shove_presentation` 在命中帧两端各播一次，这里补的是**真正推到人**
	## 那一声「打撃3」—— Host 本地播一次 + 广播给 Client（挥空不响）。
	if not hit_enemies.is_empty() and wd.shove_hit_sound:
		var shove_scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
		if shove_scene != null:
			Global.play_sfx_managed(wd.shove_hit_sound, shove_scene, true, 1.0, center)
		_send_to_ready_clients(&"shove_hit_sfx_presentation", [wd.item_id, center])
	if hit_enemies.is_empty() or wd.shove_splash_radius <= 0.0:
		return
	for enemy_entry: Dictionary in _enemies.values():
		var enemy := _resolve_enemy_entry(enemy_entry)
		if not is_instance_valid(enemy) or enemy.get("_is_dead") == true or hit_enemies.has(enemy.get_instance_id()):
			continue
		var distance := enemy.global_position.distance_to(center)
		if distance > wd.shove_splash_radius:
			continue
		var splash_direction := (enemy.global_position - center).normalized()
		if splash_direction.is_zero_approx():
			splash_direction = facing
		## 衰减曲线与单机推击共用 HitResolver.splash_falloff（两端手感一致）。
		var falloff := HitResolver.splash_falloff(distance, wd.shove_splash_radius)
		enemy.take_damage(0.0, wd.shove_knockback_force * falloff, splash_direction, false, wd.shove_knockback_duration * falloff, 0.0, int(Time.get_ticks_msec()))


func _try_host_attack(peer_id: int, claimed_position: Variant = null) -> void:
	if not net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if not is_instance_valid(node) or not state or node.current_hp <= 0.0 or _is_host_combat_busy(peer_id) or _is_host_throwable_held(peer_id):
		return
	# 滞后补偿：近战形状查询/子弹出生点都在权威坐标上算，先对齐客户端自报位置
	# （近战尤其敏感——实测 weapon 用例在无补偿时连续挥空）。
	_apply_lag_compensated_position(peer_id, node, claimed_position)
	# 武器完全从 Host 当前 PlayerState 读取，客户端 RPC 不携带 weapon_id/目标/伤害等参数。
	var wd := state.get_active_weapon()
	if not wd or not node.is_weapon_mode_active():
		return
	var now := Time.get_ticks_msec()
	## 专属近战连段（数据驱动三连斩：WeaponData.melee_combo_stages）：Host 权威直走
	## 咲夜服务的 `try_weapon_combo`（段推进 / 伤害 / 矩形判定 / 图集表现都在服务里，
	## Host 的 `_sakuya.update()` 每帧结算 `_pending_hits`），再把「第几段 + 是否炎」
	## 广播给 Client 重播同一套动作与斩击图集。不能落进下面的通用近战路径。
	if wd.has_melee_combo():
		_host_try_weapon_combo(peer_id, node, state, wd)
		return
	## ★两连击（2026-10-26）：先看这一击是否落在第一击留下的连击窗口里 —— 是则本次是第二击，
	## 并绕过普通冷却（窗口本身就是"后摇期间"这一段）。
	var combo_stage: int = _take_host_melee_combo(peer_id, wd, now)
	var attack_key := "%d:%s" % [peer_id, wd.item_id]
	var cooldown_msec := _get_attack_cooldown_msec(wd, int(_last_attack_stage.get(attack_key, 1)))
	if combo_stage != 2 and now - int(_last_attack_msec.get(attack_key, -cooldown_msec)) < cooldown_msec:
		return
	_last_attack_msec[attack_key] = now
	_last_attack_stage[attack_key] = combo_stage

	if wd.is_ranged:
		if wd.bullet_list.is_empty():
			return
		## ★弹夹容量 0 = 无弹夹武器（空气炮，2026-11-17）：不查弹、不扣弹、不自动换弹。
		## 旧实现 `magazine_capacity <= 0 → return` 会让这类武器在联机里永远打不出来。
		var uses_magazine: bool = wd.magazine_capacity > 0
		var current := state.get_magazine_ammo(wd.item_id)
		if uses_magazine and current <= 0:
			# ★自动换弹（2026-09-30 用户需求）：弹夹空但**还有备弹**（无限备弹武器恒成立）
			# → 不再空放一枪，直接接装填，省掉手动按装填键。与单机
			# PlayerPistolAttackState._try_auto_reload 同一规则（两端手感必须一致）。
			var has_reserve: bool = wd.has_infinite_ammo() or state.count_ammo_item(wd.ammo_item_id) > 0
			if has_reserve and _try_host_reload(peer_id):
				print("[NetworkWorld] HOST_AUTO_RELOAD peer=%d weapon=%s (mag empty, reserve available)" % [peer_id, wd.item_id])
				return
			# 真打光了：空弹「咔嚓」（2026-09-24 音效审计）：单机在攻击状态 enter 时会播
			# empty_fire_sound，联机此前静默返回 —— 客户端按开火键毫无反馈。
			# 与 attack_presentation 同款：Host 本地直接播，Client 走同一 RPC 广播。
			if wd.empty_fire_sound:
				## 空弹「咔嚓」按开火者节点定位（2026-10-20 距离衰减）：Host 处理的是远端
				## peer 时该声音应随距离变小；开火者若是 Host 本人则 play_player_sfx 内部
				## 判定为本机玩家 → 非定位（恒满音量）。
				Global.play_player_sfx(wd.empty_fire_sound, node)
				_send_to_ready_clients(&"empty_fire_presentation", [peer_id, wd.item_id])
			return
		## ★锁定打击（便携式地对空导弹，2026-11-02）：范围内一个可锁目标都没有
		## → 不开火、不扣弹，只播空弹「咔嚓」并广播（与单机同一口径）。
		if _weapon_all_lock_on(wd) and not _host_has_lock_on_target(node, wd):
			print("[NetworkWorld] HOST_LOCK_ON_NO_TARGET peer=%d weapon=%s" % [peer_id, wd.item_id])
			if wd.empty_fire_sound:
				Global.play_player_sfx(wd.empty_fire_sound, node)
				_send_to_ready_clients(&"empty_fire_presentation", [peer_id, wd.item_id])
			return
		if wd.fire_at_sequence_idx < 0 or wd.fire_at_sequence_idx >= wd.attack_char_sequence.size():
			return
		# 先广播起手，弹药由现有快照在权威开火后收敛。
		_send_to_ready_clients(&"attack_presentation", [peer_id, wd.item_id, -1, 1])
		node.play_network_attack_presentation(wd, 1, _fire_host_ranged.bind(peer_id, node, state, wd))
		return

	var is_headshot := wd.critical_rate > 0.0 and randf() * 100.0 < wd.critical_rate
	node.play_network_attack_presentation(wd, combo_stage)
	# -1 表示近战无弹夹变化；客户端只播放 Host 确认的表现。
	_send_to_ready_clients(&"attack_presentation", [peer_id, wd.item_id, -1, combo_stage])
	_schedule_host_melee_hit(node, wd, is_headshot, combo_stage)
	if combo_stage == 1:
		_arm_host_melee_combo(peer_id, wd, now)
	print("[NetworkWorld] HOST_MELEE peer=%d weapon=%s stage=%d" % [peer_id, wd.item_id, combo_stage])


## Host 权威三连斩（`WeaponData.melee_combo_stages`，数据驱动，不限于咲夜）。
## 段推进（1→2→3 回绕 / chain_window）/ 伤害倍率 / 矩形判定 / 角色动作与斩击图集都在
## `player_sakuya_service.try_weapon_combo` 里；Host 侧调用后由 `_sakuya.update()` 每帧结算
## `_pending_hits`（敌人受击与受击广播走既有 `enemy_hurt_presentation` 链路）。
## 本函数只做前置校验 + 把「第几段 / 是否炎」广播给 Client 重播同一套表现。
func _host_try_weapon_combo(peer_id: int, node: CharacterBody2D, _state: PlayerState, wd: WeaponData) -> void:
	if _host_finale_actions_blocked() or not is_instance_valid(node) or wd == null:
		return
	if node.current_hp <= 0.0 or node.get("_is_dying") == true:
		return
	if node.has_method("is_carrying_oil_barrel") and node.is_carrying_oil_barrel():
		return
	if not node.has_method("sakuya_try_red_slash"):
		return
	if not bool(node.call("sakuya_try_red_slash", wd)):
		return
	var cast: Dictionary = node.call("sakuya_get_last_combo_cast")
	var stage_index: int = int(cast.get("stage", 0))
	var fire: bool = bool(cast.get("fire", false))
	_send_to_ready_clients(&"weapon_combo_presentation", [peer_id, wd.item_id, stage_index, fire])
	print("[NetworkWorld] HOST_WEAPON_COMBO peer=%d weapon=%s stage=%d fire=%s" % [
		peer_id, wd.item_id, stage_index + 1, fire])


## 联机三连斩表现（Host → Client）：纯表现 —— 按 Host 确认的段号 / 炎标志重播动作序列与
## 斩击图集（不结算伤害、不扣 exceed 层数、不改状态；远端队友与本机预测实体一视同仁）。
@rpc("authority", "call_remote", "reliable")
func weapon_combo_presentation(peer_id: int, weapon_id: String, stage_index: int, fire: bool) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	if not is_instance_valid(node) or not node.has_method("play_network_weapon_combo_presentation"):
		return
	var wd := _get_network_weapon_data_by_id(weapon_id)
	if wd == null:
		return
	node.call("play_network_weapon_combo_presentation", wd, stage_index, fire)
	print("[NetworkWorld] CLIENT_WEAPON_COMBO peer=%d weapon=%s stage=%d fire=%s" % [
		peer_id, weapon_id, stage_index + 1, fire])


## 由权威角色在开火动画帧调用。取消动作时表现协程不会调用这里。
func _fire_host_ranged(peer_id: int, node: CharacterBody2D, state: PlayerState, wd: WeaponData) -> bool:
	if not is_inside_tree() or not net.is_host or _host_finale_actions_blocked():
		return false
	var entry: Dictionary = _players.get(peer_id, {})
	if _player_node(entry) != node or entry.get("state") != state or state.get_active_weapon() != wd \
			or node.current_hp <= 0.0 or node._is_dying or node.is_carrying_oil_barrel() or node.network_swallow_locked:
		return false
	var fired := false
	## 双持交替开火（咲夜双持冲锋枪等）：本次发射所有弹丸共用同一相位；成功发射后才翻转。
	var alt_phase: int = 0
	if wd.has_alternate_shot(node.current_character):
		alt_phase = state.alternate_shot_phase
	for bullet_index: int in range(wd.bullet_list.size()):
		var bd: BulletData = wd.bullet_list[bullet_index]
		var spawned: bool
		if bd.lock_on_enabled:
			spawned = _spawn_host_lock_on(node, wd, bd, bullet_index)
		else:
			spawned = _spawn_host_bullet(peer_id, node, wd, bd, bullet_index, alt_phase)
		fired = fired or spawned
	if not fired:
		return false
	if wd.has_alternate_shot(node.current_character):
		state.advance_alternate_shot_phase()
	_send_to_ready_clients(&"ranged_shot_presentation", [peer_id, wd.item_id, node.facing])
	var ammo := -1
	if wd.magazine_capacity > 0:
		ammo = maxi(0, state.get_magazine_ammo(wd.item_id) - 1)
		state.set_magazine_ammo(wd.item_id, ammo)
	_sync_state_from_node(peer_id, node, bool(entry.get("moving", false)), bool(entry.get("walking", false)))
	if wd.gunshot_range > 0.0:
		_alert_host_enemies(node, wd.gunshot_range)
	print("[NetworkWorld] HOST_FIRE peer=%d ammo=%d bullets=%d" % [peer_id, ammo, wd.bullet_list.size()])
	return true


## ── 近战两连击（Host 权威）──
## 第一击结算后登记一个"连击窗口"：从**命中帧开始**（= 后摇起点）到整套第一击（含攻击后动画）播完。
## 窗口内再收到一次攻击请求 → 允许一次第二击；窗口只用一次，武器换了立即作废。
## 全程在 Host 侧判定，客户端只提交"我又按了一下"的意图（见 _capture_fire_input 的放宽门限）。
func _arm_host_melee_combo(peer_id: int, wd: WeaponData, now_msec: int) -> void:
	if wd == null or wd.is_ranged or not wd.has_melee_attack2():
		_host_melee_combo_window.erase(peer_id)
		return
	_host_melee_combo_window[peer_id] = {
		"weapon_id": wd.item_id,
		"open_msec": now_msec + _melee_combo_open_msec(wd),
		"close_msec": now_msec + _melee_combo_close_msec(wd),
	}


## 取出本次攻击应使用的段数（1 = 普通攻击，2 = 连击第二击）。命中窗口即消耗掉（一次性）。
func _take_host_melee_combo(peer_id: int, wd: WeaponData, now_msec: int) -> int:
	if wd == null or wd.is_ranged or not wd.has_melee_attack2():
		return 1
	var c: Dictionary = _host_melee_combo_window.get(peer_id, {})
	if c.is_empty():
		return 1
	if str(c.get("weapon_id", "")) != wd.item_id:
		_host_melee_combo_window.erase(peer_id)
		return 1
	if now_msec < int(c.get("open_msec", 0)):
		return 1
	if now_msec > int(c.get("close_msec", 0)):
		_host_melee_combo_window.erase(peer_id)
		return 1
	_host_melee_combo_window.erase(peer_id)
	return 2


## 连击窗口打开时刻（毫秒，从该次攻击开始计）= 命中帧开始。
func _melee_combo_open_msec(wd: WeaponData) -> int:
	return int(roundi(wd.get_melee_hit_time(false) * 1000.0))


## 连击窗口关闭时刻（毫秒，从该次攻击开始计）= 第一击整套（含攻击后动画）播完。
func _melee_combo_close_msec(wd: WeaponData) -> int:
	return int(roundi(wd.get_melee_attack_total_duration(false, true) * 1000.0))


## 近战命中窗：沿用配置的命中动画帧时长，挥空可在该帧内重查，命中后不再重复伤害。
func _schedule_host_melee_hit(node: CharacterBody2D, wd: WeaponData, is_headshot: bool,
		stage: int = 1) -> void:
	# 避免切图释放 NetworkWorld 后，旧协程再访问空的 SceneTree。
	if not is_inside_tree():
		return
	var tree := get_tree()
	if not tree:
		return
	var second: bool = stage == 2 and wd.has_melee_attack2()
	var sequence: Array[int] = wd.get_melee_attack2_char_sequence() if second else wd.get_melee_attack_char_sequence()
	var hit_idx: int = wd.get_melee_attack2_hit_idx() if second else wd.melee_hit_at_sequence_idx
	var delay := 0.0
	for index: int in range(mini(hit_idx, sequence.size())):
		delay += wd.get_melee_attack2_frame_duration(index) if second else wd.get_melee_attack_frame_duration(index)
	if delay > 0.0:
		await tree.create_timer(delay).timeout
	if not (is_inside_tree() and is_instance_valid(node) and node.is_inside_tree()):
		return
	## 与单机相同：命中窗口严格采用该段命中动画帧的时长。
	var hit_duration: float = wd.get_melee_attack2_frame_duration(hit_idx) if second else wd.get_melee_attack_frame_duration(hit_idx)
	var deadline_usec: int = Time.get_ticks_usec() + int(hit_duration * 1000000.0)
	var hits := _perform_host_melee_attack(node, wd, is_headshot, second)
	var extra := 0
	while hits == 0 and Time.get_ticks_usec() < deadline_usec:
		extra += 1
		await tree.physics_frame
		if not (is_inside_tree() and is_instance_valid(node) and node.is_inside_tree()) \
				or Time.get_ticks_usec() >= deadline_usec:
			break
		hits = _perform_host_melee_attack(node, wd, is_headshot, second)
	if hits == 0:
		print("[NetworkWorld] HOST_MELEE_WHIFF weapon=%s stage=%d extra_frames=%d" % [wd.item_id, stage, extra])
	else:
		## 命中音（2026-11-05）：联机近战不走 PlayerMeleeAttackState，旧实现只结算伤害 ——
		## 两端都没有「打中」那一声，近战打起来是哑的。这里补 Host 本地播放 + 广播。
		_play_host_melee_hit_sfx(node, wd, second)


## 近战判定框中心（与 `_perform_host_melee_attack` 的 query.transform 同一算法）。
func _melee_center(node: CharacterBody2D, wd: WeaponData, second: bool) -> Vector2:
	var forward: float = wd.get_melee_attack2_range_forward_offset() if second else wd.melee_range_forward_offset
	return node.global_position + node.get_facing_vector() * forward


## 近战命中音的统一播放（Host 与 Client 共用；资源按 weapon_id 本地解析，不过网）。
func _play_melee_hit_sfx(wd: WeaponData, position: Vector2) -> void:
	if wd == null:
		return
	var hit_sfx: AudioStream = ELEMENT_FX.resolve_hit(wd.hit_sound, wd.element)
	if hit_sfx == null:
		return
	var scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	if scene == null:
		return
	Global.play_sfx_managed(hit_sfx, scene, true,
		ELEMENT_FX.resolve_hit_pitch(wd.hit_sound, wd.element), position,
		ELEMENT_FX.resolve_hit_volume_db(wd.hit_sound, wd.element))


## Host：近战命中的「打中」音 —— 本地播一次 + 广播给 Client。
## 世界坐标定位（同 2026-10-20 口径）：远端队友的近战命中音随距离衰减，声源=判定框中心。
func _play_host_melee_hit_sfx(node: CharacterBody2D, wd: WeaponData, second: bool) -> void:
	if wd == null:
		return
	var center: Vector2 = _melee_center(node, wd, second)
	_play_melee_hit_sfx(wd, center)
	_send_to_ready_clients(&"melee_hit_sfx_presentation", [wd.item_id, center])


## Client：远端玩家近战命中的「打中」音（资源按 id 解析，与 Host 同一套增益/音调）。
@rpc("authority", "call_remote", "reliable")
func melee_hit_sfx_presentation(weapon_id: String, position: Vector2) -> void:
	if net.is_host or _scene_transitioning:
		return
	var wd := _get_network_weapon_data_by_id(weapon_id)
	if wd == null:
		return
	_play_melee_hit_sfx(wd, position)
	print("[NetworkWorld] CLIENT_MELEE_HIT_SFX weapon=%s" % weapon_id)


## 返回本次命中数（0 = 挥空）。调用方据此决定是否在小窗口内重查（见 _schedule_host_melee_hit）。
func _perform_host_melee_attack(node: CharacterBody2D, wd: WeaponData, is_headshot: bool,
		second: bool = false) -> int:
	if _host_finale_actions_blocked() or not is_instance_valid(node) or wd == null:
		return 0
	if node.has_method("is_carrying_oil_barrel") and node.is_carrying_oil_barrel():
		return 0
	var hit_count := 0
	var shape := RectangleShape2D.new()
	## 判定矩形随朝向旋转（2026-10-26）：左右挥击时宽高对调，与单机
	## `PlayerMeleeAttackState._hitbox_size()` 同一入口，两端实判必须一致。
	shape.size = wd.get_melee_range_size_for_facing(node.facing, second)
	var forward: float = wd.get_melee_attack2_range_forward_offset() if second else wd.melee_range_forward_offset
	var query := PhysicsShapeQueryParameters2D.new()
	query.shape = shape
	query.transform = Transform2D(0.0, node.global_position + node.get_facing_vector() * forward)
	query.collision_mask = HitResolver.ENEMY_HIT_MASK # 敌人 body (layer 4) + hurtbox (layer 5)
	query.exclude = [node.get_rid()]
	query.collide_with_bodies = true
	query.collide_with_areas = true
	# NetworkWorld 是普通 Node；物理 World2D 应从挥刀者这个 CanvasItem 取得。
	var results: Array[Dictionary] = node.get_world_2d().direct_space_state.intersect_shape(query, 64)
	var hit_enemy_ids: Dictionary = {}
	var entries: Array = _enemies.values()
	for result: Dictionary in results:
		var collider := result.get("collider") as Node
		if not is_instance_valid(collider):
			continue
		## collider 可能是敌人的子碰撞体（HurtArea）；由 HitResolver 统一解析归属（含祖先判定）。
		var enemy := HitResolver.find_owning_enemy(collider, entries, _resolve_enemy_entry) as Node2D
		if enemy == null:
			continue
		var enemy_id := enemy.get_instance_id()
		if hit_enemy_ids.has(enemy_id):
			continue
		hit_enemy_ids[enemy_id] = true
		var melee_damage: float = wd.get_effective_damage() * (wd.critical_damage if is_headshot else 1.0)
		if second:
			melee_damage *= wd.get_melee_attack2_damage_mult()
		melee_damage *= node.get_attack_damage_mult()
		var before := float(enemy.current_hp)
		enemy.take_damage(melee_damage, 0.0, node.get_facing_vector(), is_headshot, 0.0, wd.hitstun_duration, 0, wd.element)
		var attacker := Players.get_state_for_entity(node)
		if attacker and before > 0:
			ChapterStats.record_damage_dealt(attacker.seat_index, maxf(0, before - maxf(0, enemy.current_hp)))
			if enemy.current_hp <= 0:
				ChapterStats.record_kill(attacker.seat_index, is_headshot, enemy, true)
		print("[NetworkWorld] HOST_MELEE_HIT enemy=%s damage=%d headshot=%s stage=%d" % [enemy.name, int(melee_damage), is_headshot, 2 if second else 1])
		hit_count += 1
	## 可交互机关（火堆等，2026-11-25）：不在敌人层，上面的查询扫不到 ——
	## 用同一个判定矩形再查一次「世界 + 子弹阻挡」层，命中后交给机关自己判断武器 id。
	_notify_host_melee_props(node, wd, shape, query.transform)
	return hit_count


## 近战打机关：mask 33 = 世界(1) + 子弹阻挡(32)；只认 `interactive_prop` 组。
func _notify_host_melee_props(node: CharacterBody2D, wd: WeaponData,
		shape: RectangleShape2D, xform: Transform2D) -> void:
	var prop_query := PhysicsShapeQueryParameters2D.new()
	prop_query.shape = shape
	prop_query.transform = xform
	prop_query.collision_mask = 1 | 32
	prop_query.collide_with_bodies = true
	prop_query.collide_with_areas = false
	prop_query.exclude = [node.get_rid()]
	var hits: Array[Dictionary] = node.get_world_2d().direct_space_state.intersect_shape(prop_query, 32)
	for hit: Dictionary in hits:
		var collider: Node = hit.get("collider") as Node
		if not is_instance_valid(collider):
			continue
		var prop: Node = collider if collider.is_in_group("interactive_prop") else collider.get_parent()
		if prop != null and prop.is_in_group("interactive_prop") and prop.has_method("on_melee_hit"):
			prop.call("on_melee_hit", wd.item_id)


func _spawn_host_bullet(peer_id: int, shooter: CharacterBody2D, wd: WeaponData, bd: BulletData, bullet_index: int,
		alt_phase: int = 0) -> bool:
	var bullet_id := _next_bullet_id
	_next_bullet_id += 1
	## 每次开火各 roll 一次随机扰动（与单机同一入口；Client 镜像弹拿 Host 的最终值）。
	var variation: Dictionary = bd.roll_shot_variation()
	var direction := bd.get_fire_direction(shooter.get_facing_vector(), float(variation["angle_deg"]))
	## 枪口偏移与单机同规则（2026-09-16）：角色专属（WeaponData.bullet_spawn_offsets）
	## **配置了条目即生效**（显式 (0,0) 合法）；未配置回退 BulletData 的逐方向 offset_*。
	## 两端必须用同一套，否则联机弹道错位。
	var shooter_cd: CharacterData = shooter.get("current_character") as CharacterData
	var muzzle_extra: Vector2
	## 双持交替：第二发走另一把枪的枪口偏移（与单机 PlayerRangedAttackState 同规则）。
	if wd.has_shot_bullet_spawn_offset(shooter_cd, alt_phase):
		muzzle_extra = wd.get_shot_bullet_spawn_offset(shooter_cd, shooter.facing, alt_phase)
	else:
		muzzle_extra = bd.get_extra_offset(shooter.facing)
	var start_position := shooter.global_position + direction * bd.spawn_offset + muzzle_extra \
		+ direction.orthogonal() * float(variation["lateral"])
	var bullet := BULLET_SCENE.instantiate() as Node2D
	if not bullet:
		return false
	# 参数统一由 BulletData.build_setup_params 给出（与单机 PlayerPistolAttackState 同一入口）。
	# 2026-09-24 实测修复：旧实现手写字典漏了 explosion_* 一整族 —— Host 权威弹的
	# _explosion_radius 恒为 0，联机里弓弩/榴弹炮/RPG 全都既不炸也不结算范围伤害。
	var shoot_damage: float = bd.get_effective_damage(wd.attack_power)
	shoot_damage *= shooter.get_attack_damage_mult()
	var shoot_awaken: bool = bool(shooter.call("is_awaken_active")) if shooter.has_method("is_awaken_active") else false
	if shoot_awaken and shooter.has_method("get_awaken_damage_mult"):
		# 覚醒「集中射撃」伤害 ×1.5（C1 补缺：旧实现联机只带了 instant_kill 标志，
		# 漏了伤害倍率 → 联机覚醒射击威力显著低于单机）。
		shoot_damage *= float(shooter.call("get_awaken_damage_mult"))
	var setup_params: Dictionary = bd.build_setup_params(wd, shoot_damage, shoot_awaken or bd.instant_kill)
	setup_params["speed"] = float(setup_params["speed"]) * float(variation["speed_scale"])
	setup_params["max_range"] = float(setup_params["max_range"]) * float(variation["range_scale"])
	setup_params["network_entity_id"] = bullet_id
	setup_params["network_visual_only"] = false
	setup_params["direction"] = direction
	setup_params["shooter"] = shooter
	bullet.setup(setup_params)
	bullet.global_position = start_position
	MAP_SCENE_QUERY.get_map_root(get_tree()).add_child(bullet)
	_bullets[bullet_id] = bullet
	bullet.finished.connect(_on_host_bullet_finished)
	# 爆炸表现同步（2026-09-24）：Client 的镜像子弹不参与碰撞/扫掠，只在 finished 时被
	# despawn —— 它自己永远不知道真实爆心。Host 权威弹爆炸时把爆心坐标可靠广播出去。
	if bullet.has_signal("exploded"):
		bullet.connect("exploded", _on_host_bullet_exploded.bind(wd.item_id, bullet_index))
	# 命中特效同步（2026-09-25）：与爆炸表现同范式（见 bullet.hit_effect_applied 注释）。
	if bullet.has_signal("hit_effect_applied"):
		bullet.connect("hit_effect_applied", _on_host_bullet_hit_effect.bind(wd.item_id, bullet_index))
	# Client 只从 Host 确认的白名单 weapon_id + 弹丸索引还原视觉弹道，绝不接收伤害或子弹数据对象。
	## 速度/射程也要带过去：随机扰动后两端必须用同一组数值，否则镜像弹会飞得不一样长。
	_send_to_ready_clients(&"spawn_bullet", [bullet_id, peer_id, start_position, direction,
		wd.item_id, bullet_index, float(setup_params["speed"]), float(setup_params["max_range"])])
	return true


## Host 权威弹爆炸 → 广播爆心（Client 播同一套爆炸特效/音效）。
func _on_host_bullet_exploded(_network_entity_id: int, position: Vector2, weapon_id: String, bullet_index: int) -> void:
	if not net.is_host:
		return
	_send_to_ready_clients(&"bullet_explode_effect", [position, weapon_id, bullet_index])


# ═══════════════════════════════════════
# 锁定打击（便携式地对空导弹）—— Host 权威 + Client 纯表现
# ═══════════════════════════════════════

## 本武器的子弹是否**全部**为锁定打击。只有这种武器才在"无目标"时整枪拦下；
## 混合配置（锁定弹 + 普通弹）不拦 —— 普通弹照常发射（与单机 PlayerRangedAttackState 同口径）。
func _weapon_all_lock_on(wd: WeaponData) -> bool:
	if wd == null or wd.bullet_list.is_empty():
		return false
	for bd: BulletData in wd.bullet_list:
		if not bd.lock_on_enabled:
			return false
	return true


## Host 射前判定：是否至少有一个可锁目标（只判存在性，真正锁定在生成时重算）。
func _host_has_lock_on_target(shooter: CharacterBody2D, wd: WeaponData) -> bool:
	for bd: BulletData in wd.bullet_list:
		if not bd.lock_on_enabled:
			continue
		var targets: Array[Node2D] = LOCK_ON_STRIKE.collect_targets(
			get_tree(), shooter.global_position, shooter.get_facing_vector(),
			bd.get_lock_on_radius(wd), 1, bd.lock_on_cone_degrees)
		if not targets.is_empty():
			return true
	return false


## Host 生成权威锁定打击，并把**锁定点**广播给 Client。
## 伤害计算与 `_spawn_host_bullet` 同口径（含覚醒倍率）；Client 只播准星与爆炸表现，
## 不产生伤害、不做碰撞 —— 与联机子弹的"Host 权威"铁律一致。
func _spawn_host_lock_on(shooter: CharacterBody2D, wd: WeaponData, bd: BulletData, bullet_index: int) -> bool:
	var targets: Array[Node2D] = LOCK_ON_STRIKE.collect_targets(
		get_tree(), shooter.global_position, shooter.get_facing_vector(),
		bd.get_lock_on_radius(wd), bd.lock_on_max_targets, bd.lock_on_cone_degrees)
	if targets.is_empty():
		return false
	var damage: float = bd.get_effective_damage(wd.attack_power)
	damage *= shooter.get_attack_damage_mult()
	var awaken: bool = bool(shooter.call("is_awaken_active")) if shooter.has_method("is_awaken_active") else false
	if awaken and shooter.has_method("get_awaken_damage_mult"):
		damage *= float(shooter.call("get_awaken_damage_mult"))
	var strike: Node2D = LOCK_ON_STRIKE.new()
	strike.setup(bd, wd, shooter, damage, awaken or bd.instant_kill, targets)
	var scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	if scene == null:
		strike.queue_free()
		return false
	scene.add_child(strike)
	## 锁定点在 _ready 里快照完成 → **加进场景树之后**再取，保证两端爆炸点逐点一致。
	_send_to_ready_clients(&"lock_on_strike", [
		PackedVector2Array(strike.get_marker_positions()), wd.item_id, bullet_index])
	print("[NetworkWorld] HOST_LOCK_ON weapon=%s targets=%d" % [wd.item_id, targets.size()])
	return true


## Client 收到 Host 确认的锁定点 → 复刻准星 + 延时爆炸表现（纯表现，零伤害）。
@rpc("authority", "call_remote", "reliable")
func lock_on_strike(points: PackedVector2Array, weapon_id: String, bullet_index: int) -> void:
	if net.is_host:
		return
	# 资源只从白名单武器的弹丸表解析，远端包只带 id / 索引 / 坐标。
	var bd: BulletData = _get_network_bullet_data(weapon_id, bullet_index)
	if bd == null or not bd.lock_on_enabled or points.is_empty():
		return
	var scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	if scene == null:
		return
	var pts: Array[Vector2] = []
	for p: Vector2 in points:
		pts.append(p)
	var strike: Node2D = LOCK_ON_STRIKE.new()
	strike.setup_visual(bd, pts)
	scene.add_child(strike)
	print("[NetworkWorld] CLIENT_LOCK_ON weapon=%s points=%d" % [weapon_id, pts.size()])


## 调试用爆炸范围环（与 Host 侧 `bullet.gd::_explode()` 同一个入口 → 两端表现一致）。
const DEBUG_BLAST_RING := preload("res://script/debug_blast_ring.gd")
## 属性/默认命中音解析（与 bullet.gd 同源，保证 主机命中音 == 客户端远端命中音）。
const ELEMENT_FX := preload("res://script/element_fx.gd")


@rpc("authority", "call_remote", "reliable")
func bullet_explode_effect(position: Vector2, weapon_id: String, bullet_index: int) -> void:
	if net.is_host:
		return
	# 资源只从白名单武器的弹丸表解析 —— 远端包只携带 id 与索引。
	var bd: BulletData = _get_network_bullet_data(weapon_id, bullet_index)
	if not bd:
		return
	var scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	if not scene:
		return
	## ★调试可视化（2026-10-01）：Client 也从同一份 BulletData 取证半径 → 与 Host 画的一样大。
	SCREEN_SHAKE.explosion(self, position, float(bd.explosion_radius))
	DEBUG_BLAST_RING.show_ring(position, float(bd.explosion_radius), scene,
		float(bd.explosion_player_radius) if bd.explosion_hurts_players else 0.0)
	if bd.explode_effect_anim:
		VXAnimSprite.play_scene(bd.explode_effect_anim, position, scene)
	if bd.explode_sound:
		## 世界坐标定位（2026-10-20）：远端队友的爆炸声随距离衰减，声源=爆心。
		Global.play_sfx_managed(bd.explode_sound, scene, true, 1.0, position)
	print("[NetworkWorld] CLIENT_BULLET_EXPLODE weapon=%s index=%d pos=(%.0f, %.0f)" % [
		weapon_id, bullet_index, position.x, position.y])


## Host 权威弹命中 → 广播命中特效（Client 镜子不参与碰撞，永远不知道命中了谁）。
func _on_host_bullet_hit_effect(position: Vector2, follow_entity_id: int, weapon_id: String, bullet_index: int) -> void:
	if not net.is_host:
		return
	_send_to_ready_clients(&"bullet_hit_effect", [position, weapon_id, bullet_index, follow_entity_id])


@rpc("authority", "call_remote", "reliable")
func bullet_hit_effect(position: Vector2, weapon_id: String, bullet_index: int, follow_entity_id: int) -> void:
	if net.is_host:
		return
	var scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	if not scene:
		return
	## 资源只从白名单武器解析（远端包只带 id 与索引）——同 bullet_explode_effect 的铁律。
	var wd: WeaponData = _get_network_weapon_data_by_id(weapon_id)
	if wd == null:
		return
	## ★特效与音效必须**分开判空**（2026-11-04）：旧写法 `wd.hit_effect_anim == null` 直接
	## return，于是「没配命中特效的武器」连命中音也一起没了 —— 远端队友开枪打中敌人时静音。
	if wd.hit_effect_anim != null:
		var follow: Node2D = null
		var offset: Vector2 = wd.hit_effect_offset_override
		if follow_entity_id > 0:
			var target := _resolve_enemy_entry(_enemies.get(follow_entity_id, {}) as Dictionary)
			if is_instance_valid(target):
				follow = target
				## 偏移优先级同 Host 侧：武器覆盖为 0 时用目标自身 hurt_effect_offset（大体型敌人抬到躯干）。
				if offset == Vector2.ZERO and "hurt_effect_offset" in target:
					offset = target.hurt_effect_offset
		VXAnimSprite.play_scene(wd.hit_effect_anim, position, scene, 10.0, follow, offset)
	## 命中音：数据 → 属性专属 → 通用默认「殴る」1.5 调（2026-11-04 用户指定）。
	## 与 bullet.gd 用同一个解析入口，两端听感一致。
	var hit_sfx: AudioStream = ELEMENT_FX.resolve_hit(wd.hit_sound, wd.element)
	if hit_sfx:
		## 世界坐标定位（2026-10-20）：远端队友的命中音随距离衰减，声源=命中点。
		Global.play_sfx_managed(hit_sfx, scene, true,
			ELEMENT_FX.resolve_hit_pitch(wd.hit_sound, wd.element), position,
			ELEMENT_FX.resolve_hit_volume_db(wd.hit_sound, wd.element))
	print("[NetworkWorld] CLIENT_BULLET_HIT_EFFECT weapon=%s index=%d follow=%d pos=(%.0f, %.0f)" % [
		weapon_id, bullet_index, follow_entity_id, position.x, position.y])


func _on_host_bullet_finished(bullet_id: int) -> void:
	if not _bullets.has(bullet_id):
		return
	_bullets.erase(bullet_id)
	_send_to_ready_clients(&"despawn_bullet", [bullet_id])


func _alert_host_enemies(shooter: CharacterBody2D, range: float) -> void:
	for enemy: Node in get_tree().get_nodes_in_group("enemy"):
		if is_instance_valid(enemy) and enemy.global_position.distance_to(shooter.global_position) <= range and enemy.has_method("alert_by_gunshot"):
			enemy.alert_by_gunshot(shooter)


# ---------------------------------------------------------------- Explicit lifecycle and RPCs

func _get_finale_service() -> Variant:
	if _finale_service == null:
		_finale_service = FINALE_NETWORK_SERVICE.new(self)
	return _finale_service


func _send_finale_to_peer(peer_id: int, method: StringName, node_path: NodePath, token: int = 0) -> void:
	if method == &"finale_trigger_rejected":
		rpc_id(peer_id, method, node_path)
	else:
		rpc_id(peer_id, method, node_path, token)


func is_finale_presentation_active() -> bool:
	return _finale_service != null and _finale_service.is_active()


## 仅撤离事务冻结全体；普通对话的 Global.actions_locked 仍只阻塞本端采样。
func _host_finale_actions_blocked() -> bool:
	return _scene_transitioning or is_finale_presentation_active()


func _freeze_finale_players() -> void:
	for peer_id: int in _players.keys():
		_set_input(peer_id, Vector2.ZERO, false)
		var node := _player_node(_players[peer_id])
		if is_instance_valid(node):
			node.velocity = Vector2.ZERO
			## 已由Host接受撤离，演出期间不再因敌人/地面持续伤害死亡。
			## 普通对话没有此标记，联机队友和敌人照常行动。
			node.set_meta("finale_cinematic", true)
		if net.is_host:
			_clear_host_combat_state_for_dead_peer(peer_id)
	_revive_attempts.clear()


func request_finale_trigger(node_path: NodePath) -> void:
	if _scene_transitioning or not is_instance_valid(net) or not net.is_online_session():
		return
	if net.is_host:
		_get_finale_service().request(int(net.my_peer_id), node_path)
	elif _client_ready_to_send():
		finale_trigger_request.rpc_id(1, node_path)
	else:
		_get_finale_service().reject_local(node_path)


@rpc("any_peer", "call_remote", "reliable")
func finale_trigger_request(node_path: NodePath) -> void:
	if not net.is_host or _scene_transitioning:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender > 1:
		_get_finale_service().request(sender, node_path)


@rpc("authority", "call_remote", "reliable")
func finale_trigger_rejected(node_path: NodePath) -> void:
	if not net.is_host and not _scene_transitioning:
		_get_finale_service().reject_local(node_path)


@rpc("authority", "call_remote", "reliable")
func finale_presentation_start(node_path: NodePath, token: int) -> void:
	if not net.is_host and not _scene_transitioning:
		_get_finale_service().receive_start(node_path, token)


## FinaleTrigger 的本地 StoryPlayback 完成回调；Client 只能回报，不能自行开始 ED。
func finale_presentation_finished(node_path: NodePath, token: int) -> void:
	if _finale_service != null:
		_finale_service.finish_local(node_path, token)


@rpc("any_peer", "call_remote", "reliable")
func finale_presentation_finished_request(node_path: NodePath, token: int) -> void:
	if not net.is_host or _scene_transitioning or _finale_service == null:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender > 1 and _ready_client_peers.has(sender):
		_finale_service.report_finished(sender, node_path, token)


## 任一参与端演出配置失败时由Host可靠取消，避免永久锁在完成屏障。
func finale_presentation_failed(node_path: NodePath, token: int) -> void:
	if _finale_service == null or _scene_transitioning:
		return
	if net.is_host:
		_finale_service.report_failed(int(net.my_peer_id), node_path, token)
	elif _client_ready_to_send():
		finale_presentation_failed_request.rpc_id(1, node_path, token)


@rpc("any_peer", "call_remote", "reliable")
func finale_presentation_failed_request(node_path: NodePath, token: int) -> void:
	if not net.is_host or _scene_transitioning or _finale_service == null:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender > 1 and _ready_client_peers.has(sender):
		_finale_service.report_failed(sender, node_path, token)


@rpc("authority", "call_remote", "reliable")
func finale_presentation_cancel(node_path: NodePath, token: int) -> void:
	if net.is_host or _finale_service == null:
		return
	_finale_service.receive_cancel(node_path, token)


@rpc("authority", "call_remote", "reliable")
func finale_presentation_commit(node_path: NodePath, token: int) -> void:
	if not net.is_host and not _scene_transitioning and _finale_service != null:
		_finale_service.receive_commit(node_path, token)


@rpc("any_peer", "call_remote", "reliable")
func weapon_switch_request(slot: String) -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	_try_host_weapon_switch(sender, slot)


## Client → Host：请求把「防守战完成 → 终章 ED」推起来（2026-09-26）。
## 客户端**不能**自己起 ED（Host 权威；两端各起一份会时序分叉），此前客户端按键
## 完全是静默无反应（用户实测「多人下打完防守战就没然后了」）。
## Host 收到后照旧走 broadcast_campaign_ending → 所有端一起重放演出。
@rpc("any_peer", "call_remote", "reliable")
func holdout_ending_request(center: Vector2 = Vector2.INF, radius: float = -1.0) -> void:
	if _host_finale_actions_blocked() or not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	for machine: Node in get_tree().get_nodes_in_group("holdout_machine"):
		if machine.has_method("start_ending_from_peer"):
			machine.call("start_ending_from_peer", center, radius)
			return


## ── 无限尸潮（2026-11-21）──
## 阶段/剩余时间由 Host 广播（unreliable，0.5s 一次）；强度变化走 reliable。
signal infinite_horde_state_received(phase: int, remaining: float)
signal infinite_horde_intensity_received(count_mult: float, interval_mult: float)


func broadcast_infinite_horde_state(phase: int, remaining: float) -> void:
	if net.is_host:
		infinite_horde_state.rpc(phase, remaining)


@rpc("authority", "call_remote", "unreliable")
func infinite_horde_state(phase: int, remaining: float) -> void:
	infinite_horde_state_received.emit(phase, remaining)


func broadcast_infinite_horde_intensity(count_mult: float, interval_mult: float) -> void:
	if net.is_host:
		infinite_horde_intensity.rpc(count_mult, interval_mult)


@rpc("authority", "call_remote", "reliable")
func infinite_horde_intensity(count_mult: float, interval_mult: float) -> void:
	infinite_horde_intensity_received.emit(count_mult, interval_mult)


## ── 油桶容器（2026-11-21）──
## 交付请求 Host 权威校验（距离 + 是否真的持桶）；计数/装满状态广播给全体。
signal oil_container_state_received(node_path: NodePath, count: int, filled: bool)
## 可交互机关（火堆等）被熄灭（2026-11-25）：Host 权威，Client 只按路径本地隐藏。
signal interactive_prop_consumed_received(node_path: NodePath)

## Host 侧已熄灭机关的路径集合（跨 peer 保持一致；换图时清空）。
var _consumed_prop_paths: Dictionary = {}
var _oil_container_states: Dictionary = {}


## Host：机关熄灭后广播。由 interactive_prop.consume() 调用（Client 不会走到这里）。
func broadcast_interactive_prop_consumed(node_path: NodePath) -> void:
	if not net.is_host:
		return
	_consumed_prop_paths[str(node_path)] = true
	if _scene_transitioning:
		return
	_send_to_ready_clients(&"interactive_prop_state", [node_path])


@rpc("authority", "call_local", "reliable")
func interactive_prop_state(node_path: NodePath) -> void:
	if _scene_transitioning:
		return
	_consumed_prop_paths[str(node_path)] = true
	interactive_prop_consumed_received.emit(node_path)


## 中途加入的 Client 补发已熄灭机关列表（与防守战倒计时同一时机）。
func _send_consumed_props_to(peer_id: int) -> void:
	for key: String in _consumed_prop_paths.keys():
		rpc_id(peer_id, &"interactive_prop_state", NodePath(key))


func request_oil_container_deposit(node_path: NodePath) -> void:
	if _scene_transitioning or not is_instance_valid(net) or not net.is_online_session():
		return
	if net.is_host:
		_host_oil_container_deposit(int(net.my_peer_id), node_path)
	elif _client_ready_to_send():
		oil_container_deposit_request.rpc_id(1, node_path)


@rpc("any_peer", "call_remote", "reliable")
func oil_container_deposit_request(node_path: NodePath) -> void:
	if not net.is_host or _scene_transitioning:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender > 1:
		_host_oil_container_deposit(sender, node_path)


func _host_oil_container_deposit(peer_id: int, node_path: NodePath) -> void:
	if _host_finale_actions_blocked():
		return
	if not _players.has(peer_id):
		return
	var root: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	var container: Node = root.get_node_or_null(node_path) if root != null else null
	if container == null or not root.is_ancestor_of(container) or not container.is_in_group("oil_barrel_container") or not container.has_method("host_accept_barrel"):
		return
	if container.has_method("is_full") and bool(container.call("is_full")):
		return
	var entry: Dictionary = _players[peer_id]
	var player := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if state == null or not state.carried_oil_barrel or not is_instance_valid(player):
		return
	if player.global_position.distance_to((container as Node2D).global_position) > 120.0:
		return
	state.carried_oil_barrel = false
	if player.has_method("apply_oil_barrel_carry"):
		player.call("apply_oil_barrel_carry", false)
	container.call("host_accept_barrel")
	_broadcast_reliable_world_snapshot()


func broadcast_oil_container_state(node_path: NodePath, count: int, filled: bool) -> void:
	if net.is_host and not _scene_transitioning:
		var root: Node = MAP_LOCATOR.get_map_root(get_tree())
		var container: Node = root.get_node_or_null(node_path) if is_instance_valid(root) else null
		if not is_instance_valid(container) or not root.is_ancestor_of(container):
			return
		var relative_path: NodePath = root.get_path_to(container)
		_oil_container_states[str(relative_path)] = [count, filled]
		_send_to_ready_clients(&"oil_container_state", [relative_path, count, filled])


func _send_oil_container_states_to(peer_id: int) -> void:
	# 容器尚未交付过时也补发初始状态；兼容现有容器以绝对路径订阅信号。
	var root: Node = MAP_LOCATOR.get_map_root(get_tree())
	if not is_instance_valid(root):
		return
	for container: Node in get_tree().get_nodes_in_group("oil_barrel_container"):
		if not root.is_ancestor_of(container):
			continue
		var container_path: NodePath = root.get_path_to(container)
		var state: Array = _oil_container_states.get(str(container_path),
			[int(container.get("_filled_count")), bool(container.get("_is_full"))])
		oil_container_state.rpc_id(peer_id, container_path, int(state[0]), bool(state[1]))


@rpc("authority", "call_remote", "reliable")
func oil_container_state(node_path: NodePath, count: int, filled: bool) -> void:
	if net.is_host or _scene_transitioning:
		return
	_oil_container_states[str(node_path)] = [count, filled]
	var root: Node = MAP_LOCATOR.get_map_root(get_tree())
	var container: Node = root.get_node_or_null(node_path) if is_instance_valid(root) else null
	if is_instance_valid(container) and root.is_ancestor_of(container):
		# 线上只传源地图相对路径，现有容器信号订阅仍收到本端绝对路径。
		oil_container_state_received.emit(container.get_path(), count, filled)


## Client → Host：请求开启防守战（2026-10-12 用户需求：客户端也能开启防守战）。
## 启动 / 剧本事件 / 刷怪全是 Host 权威，Client 只发请求；Host 侧幂等闸防重复。
@rpc("any_peer", "call_remote", "reliable")
func holdout_start_request() -> void:
	if _host_finale_actions_blocked() or not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	for machine: Node in get_tree().get_nodes_in_group("holdout_machine"):
		if machine.has_method("start_from_peer"):
			machine.call("start_from_peer")
			return


## ── 终章 ED 结算页的「全员已准备」（2026-09-27）──
## 为什么走这里而不是 ChapterSummary 自己的 RPC：ED 结算页是**运行时创建**的场景实例
##（挂在 /root/CampaignEnding/ 下），节点路径两端不保证一致；而 RPC 是按**节点路径**寻址的 →
## 客户端按下确认时 Host 收不到，表现为"ED 里客户端都点不了准备"（用户实测）。
## 这里与已经跑通的 holdout_ending_request / campaign_ending_start 用同一个节点、同一种寻址方式。
##
## ⚠ 广播语义（2026-09-27 二审"客户端准备人数恒少 1"）：`rpc()` 是**广播给所有 peer**，
## 所以 `_ending_confirm_echo` 本来就能让各端看到彼此的确认；此前唯一漏掉的是
## **Host 自己**的确认 —— 它只在自己这边 emit，从未广播出去 → 客户端永远比真实少一人。
## 现在 Host 确认后走 `announce_ending_summary_peer_confirmed()` 补一次广播。
signal ending_summary_peer_confirmed(peer_id: int)   ## 某 peer 的确认（Host 收到 / 各端收到广播）
signal ending_summary_all_confirmed                   ## 全员确认 → 各端据此关闭结算页

@rpc("any_peer", "call_remote", "reliable")
func holdout_ending_confirm_request() -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1:
		return
	print("[NetworkWorld] ED_CONFIRM_RX peer=%d" % sender)
	ending_summary_peer_confirmed.emit(sender)
	_send_to_ready_clients(&"_ending_confirm_echo", [sender])


@rpc("authority", "call_remote", "reliable")
func _ending_confirm_echo(peer_id: int) -> void:
	ending_summary_peer_confirmed.emit(peer_id)


## Host：把某个 peer 的确认广播给所有端（含 Host 自己那一条）。
## `_ending_confirm_echo.rpc()` 是广播（不是只回给提出者）——这正是"各端能看到彼此"的机制，
## 但 Host 自己的确认此前没走这条广播，导致客户端上的 "n / N" 恒少 1（用户实测）。
func announce_ending_summary_peer_confirmed(peer_id: int) -> void:
	if net.is_host:
		print("[NetworkWorld] ED_CONFIRM_ANNOUNCE peer=%d" % peer_id)
		_send_to_ready_clients(&"_ending_confirm_echo", [peer_id])


@rpc("authority", "call_remote", "reliable")
func _ending_all_confirmed_notice() -> void:
	ending_summary_all_confirmed.emit()


## 本端确认：Host 直接回报自己；Client 发请求给 Host。
func request_ending_summary_confirm() -> void:
	if net.is_host:
		ending_summary_peer_confirmed.emit(int(net.get("my_peer_id")))
		return
	holdout_ending_confirm_request.rpc_id(1)


## Host：全员确认 → 广播（各端据此关闭结算页）。
func announce_ending_summary_all_confirmed() -> void:
	if net.is_host:
		_send_to_ready_clients(&"_ending_all_confirmed_notice")


@rpc("any_peer", "call_remote", "reliable")
func weapon_toggle_request() -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	_try_host_toggle_weapon(sender)


@rpc("any_peer", "call_remote", "reliable")
func facing_lock_request(toggle: bool, locked: bool) -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	_try_host_set_facing_lock(sender, toggle, locked)


@rpc("authority", "call_remote", "reliable")
func facing_lock_presentation(peer_id: int, locked: bool, locked_facing: int) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var node := _player_node(_players.get(peer_id, {}))
	if not is_instance_valid(node):
		return
	_facing_lock_requests.erase(peer_id)
	node.apply_facing_lock_state(locked, locked_facing)
	print("[NetworkWorld] CLIENT_FACING_LOCK peer=%d locked=%s facing=%d" % [peer_id, locked, locked_facing])


@rpc("any_peer", "call_remote", "reliable")
func fire_request(claimed_position: Variant = null) -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	_try_host_attack(sender, claimed_position)


@rpc("any_peer", "call_remote", "reliable")
func shove_request(claimed_position: Variant = null) -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	_try_host_mukiri(sender)
	_try_host_shove(sender, claimed_position)


@rpc("authority", "call_remote", "reliable")
func shove_presentation(peer_id: int, weapon_id: String) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var wd := _get_network_weapon_data_by_id(weapon_id)
	if is_instance_valid(node) and wd:
		node.play_network_shove_presentation(wd)


## Client：推击**推中敌人**的击中音（2026-11-04）。
## 起手的动作音（`shove_sound`）由 `shove_presentation` 的表现协程两端各播一次；
## 这一条只有 Host 判定「真的碰到了」才发，挥空不会有。
@rpc("authority", "call_remote", "reliable")
func shove_hit_sfx_presentation(weapon_id: String, position: Vector2) -> void:
	if net.is_host or _scene_transitioning:
		return
	var wd := _get_network_weapon_data_by_id(weapon_id)
	if wd == null or wd.shove_hit_sound == null:
		return
	var scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	if scene == null:
		return
	## 世界坐标定位：声源=推击判定框中心（与 Host 侧本地播放同一位置）。
	Global.play_sfx_managed(wd.shove_hit_sound, scene, true, 1.0, position)
	print("[NetworkWorld] CLIENT_SHOVE_HIT_SFX weapon=%s" % weapon_id)


@rpc("authority", "call_remote", "reliable")
func weapon_transition_presentation(peer_id: int, weapon_id: String, raising: bool) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	## 空手拳击（2026-11-17）：拳是派生虚拟武器，**不进白名单**（进白名单就会被
	## `_apply_client_weapon_snapshot` 当普通武器写进槽位）。这里按固定常量解析。
	var wd: WeaponData
	if PlayerState.is_fists_id(weapon_id):
		wd = PlayerState.get_fists_weapon()
	else:
		wd = _get_network_weapon_data_by_id(weapon_id)
	if is_instance_valid(node) and wd:
		_weapon_transition_state[peer_id] = "raising" if raising else "lowering"
		node.play_network_weapon_transition(wd, raising)
		_clear_host_weapon_transition_after(peer_id, _get_network_weapon_transition_duration(wd))


@rpc("any_peer", "call_remote", "reliable")
func reload_request() -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	_try_host_reload(sender)


@rpc("authority", "call_remote", "reliable")
func reload_presentation(peer_id: int, weapon_id: String, magazine_ammo: int, loaded_count: int) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	var wd := _get_network_weapon_data_by_id(weapon_id)
	if not state or not is_instance_valid(node) or not wd:
		return
	state.set_magazine_ammo(wd.item_id, magazine_ammo)
	node.play_network_reload_presentation(wd, loaded_count)


@rpc("any_peer", "call_remote", "reliable")
func awaken_request() -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	_try_host_awaken(sender)


## Host：覚醒（集中射撃）发动结算（C1）。武器/存活可查 node，TP 为 PlayerState
## 权威值；发动核心走 _activate_awaken_core（无 Input 读取）。成功后广播染色表现，
## 并记入 _awaken_active_peers 供中途加入的 Client 补发。
func _try_host_awaken(peer_id: int) -> void:
	if _host_finale_actions_blocked() or not net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if not is_instance_valid(node) or not state or node.current_hp <= 0.0:
		return
	var cd: CharacterData = node.get("current_character") as CharacterData
	if cd == null or (not node.is_weapon_mode_active() and not cd.can_awaken_unarmed()):
		return
	## 安雄魂（2026-11-09）与覚醒共用这颗键：安雄的 awaken_type 是 none，但可发动魂。
	var soul: bool = cd.yasuo_soul
	if cd.awaken_type == "none" and not soul:
		return
	if state.current_tp <= 0:
		return
	if not node._activate_awaken_core():
		return
	if soul:
		## 魂没有金色染色/持续消耗，不需要 awaken_presentation 广播。
		print("[NetworkWorld] HOST_YASUO_SOUL peer=%d tp=%d" % [peer_id, state.current_tp])
		return
	_awaken_active_peers[peer_id] = true
	_send_to_ready_clients(&"awaken_presentation", [peer_id, true])
	print("[NetworkWorld] HOST_AWAKEN peer=%d tp=%d" % [peer_id, state.current_tp])


## Host：玩家 buff 集合变化时广播（2026-11-09）。
## id/层数变化立即发；有倒计时的状态每 0.5 秒校准，保证连续点燃/续药不被误判到期。
## 倒计时不逐帧同步，Client 收到后用本地时钟往下扣
## （见 `Player._buffs_from_network`），否则每帧几十字节的 remain 抖动纯属浪费。
var _host_buff_signature: Dictionary = {}   ## peer_id → String
var _host_buff_sent_msec: Dictionary = {}   ## 持续点燃/续时即使 id 未变也要校准客户端倒计时


func _sync_host_buffs() -> void:
	if not net.is_host:
		return
	var targets: Array = _active_client_peer_ids()
	if targets.is_empty():
		return
	for peer_id: int in _players.keys():
		var entry: Dictionary = _players[peer_id]
		var node := _player_node(entry)
		if not is_instance_valid(node) or not node.has_method("get_buff_snapshot"):
			continue
		var snap: Array = node.call("get_buff_snapshot")
		var parts: PackedStringArray = PackedStringArray()
		for e: Variant in snap:
			if e is Array and (e as Array).size() >= 3:
				parts.append("%s:%d" % [String((e as Array)[0]), int((e as Array)[2])])
		var sig: String = ",".join(parts)
		var now: int = Time.get_ticks_msec()
		var refresh_timed: bool = false
		for e: Variant in snap:
			if e is Array and (e as Array).size() >= 2 and float(e[1]) > 0.0:
				refresh_timed = now - int(_host_buff_sent_msec.get(peer_id, 0)) >= 500
				break
		if String(_host_buff_signature.get(peer_id, "")) == sig and not refresh_timed:
			continue
		_host_buff_signature[peer_id] = sig
		_host_buff_sent_msec[peer_id] = now
		for target_id: int in targets:
			buff_presentation.rpc_id(target_id, peer_id, snap)


## Client：收到 Host 的 buff 快照 → 挂到对应玩家镜像上，HUD 直接读。
@rpc("authority", "call_remote", "reliable")
func buff_presentation(peer_id: int, buffs: Array) -> void:
	if net.is_host or _scene_transitioning:
		return
	var entry: Dictionary = _players.get(peer_id, {})
	var node := _player_node(entry)
	if is_instance_valid(node) and node.has_method("apply_network_buffs"):
		node.call("apply_network_buffs", buffs)


## Host：player._deactivate_awaken 的统一解除出口（TP 耗尽/死亡/放下武器）调用。
## 单机（无 NetworkWorld 节点）或 Client 端为 no-op。
func announce_player_awaken(node: Node2D, active: bool) -> void:
	if not net.is_host:
		return
	if active:
		return  # 激活广播只走 _try_host_awaken（含白名单记录）
	var peer_id := _peer_id_for_node(node)
	if peer_id <= 0 or not _awaken_active_peers.has(peer_id):
		return
	_awaken_active_peers.erase(peer_id)
	_send_to_ready_clients(&"awaken_presentation", [peer_id, false])
	print("[NetworkWorld] HOST_AWAKEN_OFF peer=%d" % peer_id)


func _peer_id_for_node(node: Node2D) -> int:
	for peer_id: int in _players.keys():
		if _players[peer_id].get("node") == node:
			return peer_id
	return 0


## Client：覚醒染色表现（发起者本人 + 其余远端玩家同款；后续 TP 各域独立推进）。
@rpc("authority", "call_remote", "reliable")
func awaken_presentation(peer_id: int, active: bool) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	if is_instance_valid(node) and node.has_method("apply_network_awaken_state"):
		node.call("apply_network_awaken_state", active)
	if _is_auto_network_feature_test():
		_auto_client_awaken_presentations += 1
	print("[NetworkWorld] CLIENT_AWAKEN peer=%d active=%s" % [peer_id, active])


# ── C2：SA / 见切 / 反击 请求-表现协议 ──

@rpc("any_peer", "call_remote", "reliable")
func sa_skill_request(trigger: String) -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	_try_host_sa_skill(sender, trigger)


## Host：SA 技能释放结算（C2）。存活在此校验，搓招（motion_ok=true，信任 Client
## 预校验）与 TP（PlayerState 权威值）在 _use_skill_core 内完成；效果结算
## （RECITAL 敌人组 / SEEKER 置位 / CROUCH 蹲下）天然权威，成功后经
## _execute_skill_effect 尾部的 announce 广播 sa_presentation。
func _try_host_sa_skill(peer_id: int, trigger: String) -> void:
	if _host_finale_actions_blocked() or not net.is_host or not _players.has(peer_id):
		return
	var node := _player_node(_players.get(peer_id, {}))
	if not is_instance_valid(node) or node.current_hp <= 0.0:
		return
	node._use_skill_core(trigger, true)


@rpc("any_peer", "call_remote", "reliable")
func mukiri_request() -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	_try_host_mukiri(sender)


## Host：见切窗口登记（C2）。_try_mukiri_input 只读 Time/Heat 状态零拆分直调；
## 窗口登记在 Host 权威实体上，命中无效化判定（_should_negate_hit，受击路径
## Host 权威）天然生效，见切成功动画经 announce 广播 mukiri_presentation。
func _try_host_mukiri(peer_id: int) -> void:
	if _host_finale_actions_blocked() or not net.is_host or not _players.has(peer_id):
		return
	var node := _player_node(_players.get(peer_id, {}))
	# Host 只放宽武器架势，仍拒绝死亡/演出等状态；公共入口保留 Heat/间隔校验。
	if not is_instance_valid(node) or node.current_hp <= 0.0:
		return
	node._try_mukiri_input()


@rpc("any_peer", "call_remote", "reliable")
func sa_crouch_hold(active: bool) -> void:
	if _host_finale_actions_blocked() or not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	var node := _player_node(_players.get(sender, {}))
	if is_instance_valid(node) and node.has_method("set_network_crouch_hold"):
		node.call("set_network_crouch_hold", active)


## Host：player 侧 SA/见切/反击/Heat 事件统一出口（C2）。结算发生在哪个实体
## 就广播哪个 peer（含 Host 本机玩家，Client 据此表现远端 Host 玩家）；
## 单机（无 NetworkWorld 节点）与 Client 端 no-op。
## 事件 → 表现分发："sa:<trigger>" / "crouch_end" / "mukiri" / "counter" / "heat"。
func announce_player_sa_event(node: Node2D, event: String) -> void:
	if not net.is_host:
		return
	var peer_id := _peer_id_for_node(node)
	if peer_id <= 0:
		return
	if event.begins_with("sa:"):
		var trigger := event.substr(3)
		_send_to_ready_clients(&"sa_presentation", [peer_id, trigger])
		print("[NetworkWorld] HOST_SA peer=%d trigger=%s" % [peer_id, trigger])
		return
	match event:
		"crouch_end":
			_send_to_ready_clients(&"crouch_end_presentation", [peer_id])
			print("[NetworkWorld] HOST_CROUCH_END peer=%d" % peer_id)
		"mukiri":
			_send_to_ready_clients(&"mukiri_presentation", [peer_id])
			print("[NetworkWorld] HOST_MUKIRI peer=%d" % peer_id)
		"counter":
			_send_to_ready_clients(&"counter_presentation", [peer_id])
			print("[NetworkWorld] HOST_COUNTER peer=%d" % peer_id)
		"heat":
			_send_to_ready_clients(&"heat_presentation", [peer_id])
			print("[NetworkWorld] HOST_HEAT peer=%d" % peer_id)


## Client：SA 技能表现（发起者本人 + 远端玩家同款）——音效/蹲下染色/感覚向上
## 计时由 player.apply_network_sa_skill 按本地同名技能解析，零资源传输。
@rpc("authority", "call_remote", "reliable")
func sa_presentation(peer_id: int, trigger: String) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var node := _player_node(_players.get(peer_id, {}))
	if is_instance_valid(node) and node.has_method("apply_network_sa_skill"):
		node.call("apply_network_sa_skill", trigger)
	## ★2026-10-04：**本机**玩家的本地显示域 TP 也要扣（Host 扣的是权威域）。
	## 否则 Client 点按技能时本地 TP 永不下降 → HUD 一直满格、看着"技能一直能用"
	## （只有按住不放才会被 `_update_network_sa_state` 扣）。仅对本人生效：
	## 远端玩家的镜像座位不是本机显示域，扣了没有意义。
	if peer_id == int(net.my_peer_id) and is_instance_valid(node) \
			and node.has_method("pay_local_sa_tp"):
		node.call("pay_local_sa_tp", trigger)
	if _is_auto_network_feature_test():
		_auto_client_sa_presentations += 1
	print("[NetworkWorld] CLIENT_SA peer=%d trigger=%s" % [peer_id, trigger])


## Client：蹲下结束对齐（Host 权威侧超时/TP 尽/死亡广播；幂等）。
@rpc("authority", "call_remote", "reliable")
func crouch_end_presentation(peer_id: int) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var node := _player_node(_players.get(peer_id, {}))
	if is_instance_valid(node) and node.has_method("apply_network_crouch_end"):
		node.call("apply_network_crouch_end")
	print("[NetworkWorld] CLIENT_CROUCH_END peer=%d" % peer_id)


## Client：见切成功动画（远端玩家播同款见切行走图序列）。
@rpc("authority", "call_remote", "reliable")
func mukiri_presentation(peer_id: int) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var node := _player_node(_players.get(peer_id, {}))
	if is_instance_valid(node) and node.has_method("_play_mukiri_anim"):
		node.call("_play_mukiri_anim")
	print("[NetworkWorld] CLIENT_MUKIRI peer=%d" % peer_id)


## Client：反击音效（反击伤害/击退结算在 Host，快照体现）。
@rpc("authority", "call_remote", "reliable")
func counter_presentation(peer_id: int) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var node := _player_node(_players.get(peer_id, {}))
	if is_instance_valid(node) and node.has_method("play_network_counter_presentation"):
		node.call("play_network_counter_presentation")
	print("[NetworkWorld] CLIENT_COUNTER peer=%d" % peer_id)


## Client：Heat 染色 + 本地计时置位（到期褪色由实体自身 _update_network_sa_state 推进）。
@rpc("authority", "call_remote", "reliable")
func heat_presentation(peer_id: int) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var node := _player_node(_players.get(peer_id, {}))
	if is_instance_valid(node) and node.has_method("apply_network_heat_state"):
		node.call("apply_network_heat_state")
	print("[NetworkWorld] CLIENT_HEAT peer=%d" % peer_id)


## Host：丸呑み吞入/吐出表现广播（C3）。EnemySwallowState._hide_victim /
## _restore_victim 经 player.apply_network_swallow_state 之外的统一出口调用；
## 单机（无 NetworkWorld 节点）与 Client 端 no-op。
## enemy 尚未收编（entity_id≤0）或受害者不属于任何 peer（不该发生）时丢弃本次
## 表现——吞入整段约 1.3s，被吞玩家短暂数帧可见可接受，不为此补发快照。
func announce_enemy_swallow(enemy: Node2D, victim: Node2D, active: bool) -> void:
	if not net.is_host:
		return
	var entity_id: int = 0
	if enemy != null and is_instance_valid(enemy):
		entity_id = int(enemy.get("network_entity_id"))
	var peer_id := _peer_id_for_node(victim)
	if entity_id <= 0 or peer_id <= 0:
		return
	_send_to_ready_clients(&"swallow_presentation", [entity_id, peer_id, active])
	print("[NetworkWorld] HOST_SWALLOW entity=%d peer=%d active=%s" % [entity_id, peer_id, active])


## Client：被吞玩家隐藏/恢复（与 Host 侧 _hide_victim/_restore_victim 同款：
## visible + 碰撞闸 + network_swallow_locked 锁；Client 本地预测移动与输入
## 提交由锁经 inputs_frozen / _predict_client_local_movement 冻结）。
@rpc("authority", "call_remote", "reliable")
func swallow_presentation(entity_id: int, peer_id: int, active: bool) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var node := _player_node(_players.get(peer_id, {}))
	if is_instance_valid(node) and node.has_method("apply_network_swallow_state"):
		node.call("apply_network_swallow_state", active)
	if _is_auto_network_feature_test():
		_auto_client_swallow_presentations += 1
	print("[NetworkWorld] CLIENT_SWALLOW entity=%d peer=%d active=%s" % [entity_id, peer_id, active])


## claimed_position：Client 自报的本机预测坐标（滞后补偿用，可为 null）。
## 默认值保证旧调用点（回归用例 / 旧包）仍兼容。
@rpc("any_peer", "call_remote", "reliable")
func revive_start_request(target_peer_id: int, claimed_position: Variant = null) -> void:
	if net.is_host and not _scene_transitioning and not _wipe_active:
		var sender := multiplayer.get_remote_sender_id()
		if sender > 1:
			_try_host_start_revive(sender, target_peer_id, claimed_position)


@rpc("any_peer", "call_remote", "reliable")
func revive_cancel_request() -> void:
	if net.is_host:
		var sender := multiplayer.get_remote_sender_id()
		if sender > 1:
			_cancel_host_revive(sender)


@rpc("authority", "call_remote", "reliable")
func revive_presentation(target_peer_id: int, hp: float) -> void:
	if net.is_host or not _players.has(target_peer_id):
		return
	var entry: Dictionary = _players[target_peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if state:
		state.current_hp = hp
	if is_instance_valid(node):
		node.apply_network_revive_state(hp)
	# ⚠ 2026-09-24：entry 是客户端「谁可以被救援」的唯一判据（_find_revive_target_for 读它），
	# 必须在这里立刻复位。否则客户端在下一个快照（最多 2s）之前仍以为该玩家是倒地 →
	# 长按功能键只会对着一个已经站起来的队友发起救援（Host 复核不过 → 拒绝），
	# 而真正倒地的队友又因为目标选择指向了错误的最近者而救不上 —— 用户实测「没办法救援」。
	entry["downed"] = false
	entry["dead"] = false
	entry["bleed_ratio"] = -1.0
	entry["revive_progress"] = 0.0
	_players[target_peer_id] = entry
	_update_network_revive_indicator(node, 0.0)


@rpc("any_peer", "call_remote", "reliable")
func throwable_hold_request(held: bool) -> void:
	if net.is_host:
		var sender := multiplayer.get_remote_sender_id()
		if sender > 1:
			_try_host_set_throwable_held(sender, held)


@rpc("any_peer", "call_remote", "reliable")
func throwable_aim_request(aiming: bool) -> void:
	if net.is_host:
		var sender := multiplayer.get_remote_sender_id()
		if sender > 1:
			_try_host_set_throwable_aiming(sender, aiming)


@rpc("any_peer", "call_remote", "reliable")
func throwable_range_request(delta: int) -> void:
	if net.is_host:
		var sender := multiplayer.get_remote_sender_id()
		if sender > 1:
			_try_host_adjust_throwable_range(sender, delta)


## 把落点距离直接设到最低（按住 Z 的"从最近处往外扫"，单机同款）。
@rpc("any_peer", "call_remote", "reliable")
func throwable_range_min_request() -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender > 1:
		_try_host_set_throwable_range_to_min(sender)


@rpc("any_peer", "call_remote", "reliable")
func throwable_throw_request() -> void:
	if net.is_host:
		var sender := multiplayer.get_remote_sender_id()
		if sender > 1:
			_try_host_throw_throwable(sender)


@rpc("authority", "call_remote", "reliable")
func throwable_state_presentation(peer_id: int, throwable_id: String, held: bool, aiming: bool, range_tiles: int) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	var td := _get_network_throwable_data_by_id(throwable_id)
	# Host 永远只会发白名单 ID；客户端遇到无效包时安全降级为放下，不能保留旧持物状态。
	var valid_held := held and td != null
	if state:
		# held 只描述表现；只要 Host 仍带着合法 throwable_id，背包中的投掷物就不能被错误清空。
		state.throwable = td
	_network_throwable_state[peer_id] = {"held": valid_held, "aiming": aiming and valid_held, "range": clampi(range_tiles, 0, td.throw_range_max if td else 0)}
	if is_instance_valid(node):
		node.apply_network_throwable_presentation(td, valid_held, aiming and valid_held, range_tiles)


@rpc("authority", "call_remote", "reliable")
func throwable_presentation(peer_id: int, throwable_id: String, start_position: Vector2, end_position: Vector2) -> void:
	if net.is_host or _scene_transitioning:
		return
	var td := _get_network_throwable_data_by_id(throwable_id)
	if not td:
		return
	# 表现 RPC 不依赖远端玩家节点已建立，避免投掷者生成与投掷包竞争时丢失手雷。
	ThrowableProjectile.spawn(td, start_position, end_position, self, false, false)
	print("[NetworkWorld] CLIENT_THROWABLE_PRESENTATION peer=%d item=%s" % [peer_id, throwable_id])


@rpc("authority", "call_remote", "reliable")
func player_hurt_presentation(peer_id: int, damage: float, position: Vector2) -> void:
	if net.is_host or _scene_transitioning:
		return
	var node := _player_node(_players.get(peer_id, {}))
	if is_instance_valid(node) and node.has_method("play_network_hurt_presentation"):
		node.play_network_hurt_presentation(damage, position)
		if _is_auto_network_feature_test():
			_auto_client_player_hurt_presentations += 1
			print("[NetworkWorld] CLIENT_PLAYER_HURT_PRESENTATION peer=%d damage=%.1f" % [peer_id, damage])


## Host：把消耗品使用表现转发给**使用者本人**的 Client（2026-11-04）。
## 资源仍按 id 由接收端本地解析（联机铁律：远端包只带 id）。
func _announce_item_use(peer_id: int, item: ItemData, kind: String) -> void:
	if item == null:
		return
	_send_to_ready_clients(&"item_use_presentation", [peer_id, item.item_id, kind])


## Client：消耗品使用表现（使用音效 + 全屏闪光）。
## 只在**使用者本人**的机器上播 —— 队友用喷雾不该闪自己的屏，也不该盖住自己的音效。
@rpc("authority", "call_remote", "reliable")
func item_use_presentation(peer_id: int, item_id: String, kind: String) -> void:
	if net.is_host or _scene_transitioning or peer_id != int(net.my_peer_id):
		return
	var node := _player_node(_players.get(peer_id, {}))
	if not is_instance_valid(node) or not node.has_method("play_network_item_use_feedback"):
		return
	var item: ItemData = _resolve_network_consumable(item_id, kind, node)
	if item == null:
		return
	node.call("play_network_item_use_feedback", item)
	print("[NetworkWorld] CLIENT_ITEM_USE peer=%d item=%s kind=%s" % [peer_id, item_id, kind])


## 消耗品 id → 本地 ItemData（资源不过网）。
## 优先取该玩家**镜像座位上仍持有的那一格**：Host 刚扣减、快照尚未到达时，
## 它是唯一还能拿到 `use_sound` 的来源；已被快照清空则回退白名单表。
func _resolve_network_consumable(item_id: String, kind: String, node: Node) -> ItemData:
	var state: PlayerState = Players.get_state_for_entity(node)
	if state != null:
		var held: ItemData = state.healing_item if kind == "healing" else state.support_item
		if held != null and held.item_id == item_id:
			return held
	var table: Dictionary = NETWORK_HEALINGS if kind == "healing" else NETWORK_SUPPORTS
	return table.get(item_id) as ItemData


@rpc("authority", "call_remote", "reliable")
func enemy_hurt_presentation(entity_id: int, damage: float, position: Vector2, is_headshot: bool,
		backstab: bool = false) -> void:
	if net.is_host or _scene_transitioning:
		return
	var node := _resolve_enemy_entry(_enemies.get(entity_id, {}) as Dictionary)
	if is_instance_valid(node) and node.has_method("play_network_hurt_presentation"):
		node.play_network_hurt_presentation(damage, position, is_headshot, backstab)
		if _is_auto_network_feature_test():
			_auto_client_enemy_hurt_presentations += 1
			print("[NetworkWorld] CLIENT_ENEMY_HURT_PRESENTATION entity=%d damage=%.1f headshot=%s backstab=%s" % [entity_id, damage, is_headshot, backstab])


## 正面抗性「無効」表现（Host → Client，2026-09-25）。
## 与 enemy_hurt_presentation 分开的原因：那条通道带 `damage > 0.0` 闸，
## 而正面抗性恰好是 0 伤害（Hunter β 正面 120° 完全回避）→ 客户端此前什么都看不到。
@rpc("authority", "call_remote", "reliable")
func enemy_block_presentation(entity_id: int, position: Vector2) -> void:
	if net.is_host or _scene_transitioning:
		return
	var node := _resolve_enemy_entry(_enemies.get(entity_id, {}) as Dictionary)
	if is_instance_valid(node) and node.has_method("play_network_block_presentation"):
		node.play_network_block_presentation(position)
		print("[NetworkWorld] CLIENT_ENEMY_BLOCK_PRESENTATION entity=%d" % entity_id)


## Host：EnemySpitState 出酸瞬间调用（A2 酸弹镜像）。单机/Client 调用为 no-op。
## 只传 entity_id + 出口坐标 + 方向；速度/特效/音效由 Client 从本地 enemy 节点字段解析
## （A1 的 apply_to_enemy 注入保证特感节点有值），资源不经网络传输（白名单铁律）。
func announce_enemy_acid_spit(enemy: Node2D, spawn_pos: Vector2, dir: Vector2) -> void:
	if not net.is_host:
		return
	var entity_id: int = enemy.network_entity_id
	if entity_id <= 0:
		# 尚未被收编（吐酸早于 register 周期的极端时序）→ 丢弃本次表现，下次吐酸照常广播。
		return
	_send_to_ready_clients(&"enemy_acid_spit_presentation", [entity_id, spawn_pos, dir])


## Client：生成非权威镜像酸弹并播放吐酸音（与 Host 出酸瞬间同帧语义）。
## 镜像弹撞墙/寿命/穿身只播特效音效即焚，伤害与相消全部 Host 判定。
@rpc("authority", "call_remote", "reliable")
func enemy_acid_spit_presentation(entity_id: int, spawn_pos: Vector2, dir: Vector2) -> void:
	if net.is_host or _scene_transitioning:
		return
	var enemy := _resolve_enemy_entry(_enemies.get(entity_id, {}) as Dictionary)
	if not is_instance_valid(enemy):
		return
	var parent: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	if parent == null:
		parent = enemy.get_parent()
	EnemyAcidSpit.spawn_mirror(parent, spawn_pos, dir,
		enemy.spit_projectile_speed, enemy.spit_impact_effect, enemy.spit_impact_tone, enemy.spit_projectile_range, enemy.spit_projectile_scene)
	# 吐酸音（Client 本地 enemy 字段解析，与 Host _fire_acid 的出酸瞬间播音同语义）。
	enemy._play_sound(enemy.spit_sound, enemy.spit_sound_pitch)
	if _is_auto_network_feature_test():
		_auto_client_enemy_acid_spits += 1
	print("[NetworkWorld] CLIENT_ENEMY_ACID_SPIT entity=%d pos=%s" % [entity_id, spawn_pos])


## Host：ネメシス 火箭开火广播（entity_id + 出口坐标 + 方向）。
## 速度/半径/特效由 Client 从本地 enemy 节点字段解析（apply_to_enemy 注入保证有值）。
func announce_enemy_rocket(enemy: Node2D, spawn_pos: Vector2, dir: Vector2) -> void:
	if not net.is_host:
		return
	var entity_id: int = enemy.network_entity_id
	if entity_id <= 0:
		return
	_send_to_ready_clients(&"enemy_rocket_presentation", [entity_id, spawn_pos, dir])


## Client：生成非权威镜像火箭（只做视觉与音效；爆炸伤害全部 Host 判定）。
@rpc("authority", "call_remote", "reliable")
func enemy_rocket_presentation(entity_id: int, spawn_pos: Vector2, dir: Vector2) -> void:
	if net.is_host or _scene_transitioning:
		return
	var enemy := _resolve_enemy_entry(_enemies.get(entity_id, {}) as Dictionary)
	if not is_instance_valid(enemy):
		return
	var parent: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	if parent == null:
		parent = enemy.get_parent()
	## ⚠ 不用 `EnemyRocket.spawn_mirror()`：本工程的 class_name 不在 headless 的全局类缓存里
	##（同 enemy_acid_spit 的注释），跨文件引用会 Parse Error → 这里直接按场景生成。
	var scene: PackedScene = load("res://object/enemy_rocket.tscn")
	var proj: Node2D = scene.instantiate()
	proj.global_position = spawn_pos
	proj.set("direction", dir)
	proj.set("speed", enemy.rocket_speed)
	proj.set("explosion_radius", enemy.rocket_explosion_radius)
	proj.set("visual_scale", enemy.rocket_visual_scale)
	proj.set("explosion_effect", enemy.rocket_explosion_effect)
	proj.set("_authoritative", false)
	if parent != null:
		parent.add_child(proj)
	else:
		proj.queue_free()
	if enemy.rocket_fire_sound:
		enemy._play_sound(enemy.rocket_fire_sound, 1.0)
	print("[NetworkWorld] CLIENT_ENEMY_ROCKET entity=%d pos=%s" % [entity_id, spawn_pos])


## Host：enemy._play_sound 反查命中缺口音效（attack/discover/rage_discover/
## witch_scream/frontal_block）后调用（A3 音效事件化）。单机/Client 调用为 no-op。
## 只传 entity_id + 音效 key + pitch；AudioStream 由 Client 从本地 enemy 节点
## 同名字段解析（A1/A5 注入 + tscn 默认值保证有值），资源不经网络传输。
func announce_enemy_sfx(enemy: Node2D, sfx_key: String, pitch: float, pool_index: int = -1) -> void:
	if not net.is_host:
		return
	var entity_id: int = enemy.network_entity_id
	if entity_id <= 0:
		return
	_send_to_ready_clients(&"enemy_sfx_presentation", [entity_id, sfx_key, pitch, pool_index])


## Client：按音效 key 走 enemy.play_network_sfx 本地播放（key→字段映射在 enemy 侧）。
## pool_index >= 0 = Host 从随机池抽中的下标，Client 播同一条。
@rpc("authority", "call_remote", "reliable")
func enemy_sfx_presentation(entity_id: int, sfx_key: String, pitch: float, pool_index: int = -1) -> void:
	if net.is_host or _scene_transitioning:
		return
	var enemy := _resolve_enemy_entry(_enemies.get(entity_id, {}) as Dictionary)
	if not is_instance_valid(enemy):
		return
	enemy.play_network_sfx(sfx_key, pitch, pool_index)
	if _is_auto_network_feature_test():
		_auto_client_enemy_sfx += 1
	print("[NetworkWorld] CLIENT_ENEMY_SFX entity=%d key=%s pitch=%.2f pool=%d"
		% [entity_id, sfx_key, pitch, pool_index])


## Host：舌头攻击表现广播（2026-10-29）。只传朝向 —— 帧序列/特效场景/锚点由
## Client 从本地 enemy 节点（特殊敌人数据注入）解析，资源不经网络。
func announce_enemy_tongue(enemy: Node2D, facing: int) -> void:
	if not net.is_host:
		return
	var entity_id: int = enemy.network_entity_id
	if entity_id <= 0:
		return
	_send_to_ready_clients(&"enemy_tongue_presentation", [entity_id, facing])


## Client：隐藏本体 + 播「舌头 + 本体新动作」特效，结束后恢复。
@rpc("authority", "call_remote", "reliable")
func enemy_tongue_presentation(entity_id: int, facing: int) -> void:
	if net.is_host or _scene_transitioning:
		return
	var enemy := _resolve_enemy_entry(_enemies.get(entity_id, {}) as Dictionary)
	if not is_instance_valid(enemy):
		return
	enemy.play_network_tongue_presentation(facing)
	print("[NetworkWorld] CLIENT_ENEMY_TONGUE entity=%d facing=%d" % [entity_id, facing])


## Host：动作表切换转发（A4，enemy.push_action_texture/restore_walk_texture 挂出）。
## 单机/未收编（闸在 enemy._announce_network_action）与 Client 端 no-op。
## 零资源传输：贴图由 Client 从本地节点字段解析（NETWORK_TEXTURE_FIELDS 反查同表）。
func announce_enemy_action(enemy: Node2D, tex_key: String, char_idx: int, active: bool) -> void:
	if not net.is_host:
		return
	var entity_id: int = enemy.network_entity_id
	if entity_id <= 0:
		return
	_send_to_ready_clients(&"enemy_action_presentation", [entity_id, tex_key, char_idx, active])


## Client：动作表切到/恢复（攻击/突进/丸呑み张嘴等独立动作表的视觉预警）。
@rpc("authority", "call_remote", "reliable")
func enemy_action_presentation(entity_id: int, tex_key: String, char_idx: int, active: bool) -> void:
	if net.is_host or _scene_transitioning:
		return
	var enemy := _resolve_enemy_entry(_enemies.get(entity_id, {}) as Dictionary)
	if not is_instance_valid(enemy):
		return
	enemy.apply_network_action_texture(tex_key, char_idx, active)
	if _is_auto_network_feature_test():
		_auto_client_enemy_action += 1
	print("[NetworkWorld] CLIENT_ENEMY_ACTION entity=%d key=%s idx=%d active=%s" % [entity_id, tex_key, char_idx, active])


## Host：Director 尸潮/Boss BGM 真正起停时调用（A6 导演 BGM）。单机/Client 调用
## 为 no-op。只传 music key（"horde"/"boss"）+ 起停标志；AudioStream 由 Client 从
## 本地 Director.current_config 解析（场景切换钩子对所有 peer 生效），资源不经网络传输。
## `track_index`：尸潮随机池的下标（2026-10-29）。抽签只在 Host 做一次，Client 按同一
## 下标在本地池里取同一首；-1 = 没启用随机 / 单曲，Client 照旧解析 horde_music。
func announce_director_music(music_key: String, active: bool, track_index: int = -1) -> void:
	if not net.is_host:
		return
	_send_to_ready_clients(&"director_music_presentation", [music_key, active, track_index])


## Client：驱动本机 Director 起停对应 BGM（音源/音量本地解析，boss_music_changed
## 信号一并维护 → Client 的 HoldoutMachine 挂起/恢复防守战 BGM 照常联动）。
@rpc("authority", "call_remote", "reliable")
func director_music_presentation(music_key: String, active: bool, track_index: int = -1) -> void:
	if net.is_host or _scene_transitioning:
		return
	var director: Node = get_node_or_null("/root/Director")
	if director == null or not director.has_method("apply_network_music"):
		return
	director.call("apply_network_music", music_key, active, track_index)
	if _is_auto_network_feature_test():
		_auto_client_director_music += 1
	print("[NetworkWorld] CLIENT_DIRECTOR_MUSIC key=%s active=%s track=%d" % [music_key, active, track_index])


## Host：每帧检查是否有敌人刚刚进入死亡，并用可靠 RPC 广播死亡表现。
## 死亡是状态变更（铁律 4：状态变更走 reliable），绝不能依赖不可靠快照：
## 紧凑快照会跳过尸体，Client 不广播的话只能等 2 秒一次的可靠世界重同步，
## 表现为丧尸死后仍原地踏步一段时间才切换尸体行走图。
## 死亡播报节流（2026-10-08 性能）：旧实现每物理帧遍历 `_enemies.keys()`（新数组分配）
## 并对每只调 `_resolve_enemy_entry`（instance_from_id）。敌人死亡是低频事件，
## 节流到 10Hz 后开销降 6 倍；`_announced_dead_enemy_ids` 保证不漏报，仅最多延迟 100ms。
## （紧凑快照跳过尸体，故本播报仍需及时 —— 100ms 在观感上不可察。）
const ENEMY_DEATH_SCAN_INTERVAL := 0.1
var _enemy_death_scan_accumulator: float = 0.0


func _announce_host_enemy_deaths(delta: float = -1.0) -> void:
	if not net.is_host or _enemies.is_empty():
		return
	## delta < 0（显式调用）→ 立即扫描，不节流。
	if delta >= 0.0:
		_enemy_death_scan_accumulator += delta
		if _enemy_death_scan_accumulator < ENEMY_DEATH_SCAN_INTERVAL:
			return
		_enemy_death_scan_accumulator = fmod(_enemy_death_scan_accumulator, ENEMY_DEATH_SCAN_INTERVAL)
	for key: Variant in _enemies.keys():
		var entity_id := int(key)
		if _announced_dead_enemy_ids.has(entity_id):
			continue
		var enemy := _resolve_enemy_entry(_enemies[entity_id] as Dictionary)
		if not is_instance_valid(enemy) or not enemy.is_network_dead():
			continue
		_announced_dead_enemy_ids[entity_id] = true
		_send_to_ready_clients(&"enemy_death_presentation", [entity_id, enemy.is_network_headshot_dead()])
		print("[NetworkWorld] HOST_ENEMY_DEATH entity=%d headshot=%s" % [entity_id, enemy.is_network_headshot_dead()])


@rpc("authority", "call_remote", "reliable")
func enemy_death_presentation(entity_id: int, is_headshot: bool) -> void:
	if net.is_host or _scene_transitioning:
		return
	var node := _resolve_enemy_entry(_enemies.get(entity_id, {}) as Dictionary)
	if is_instance_valid(node) and node.has_method("apply_network_death"):
		node.apply_network_death(is_headshot)
		if _is_auto_enemy_test_scene():
			_auto_client_enemy_death_presentations += 1
			print("[NetworkWorld] CLIENT_ENEMY_DEATH_PRESENTATION entity=%d headshot=%s" % [entity_id, is_headshot])


@rpc("any_peer", "call_remote", "unreliable_ordered")
func submit_input(direction: Vector2, walking: bool) -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	var entry: Dictionary = _players.get(sender, {})
	var node := _player_node(entry)
	## ★倒地（downed）与真死亡（dead）都令 `is_network_dead()` 为真，但**倒地玩家必须
	## 保留移动输入**（Host 以 DOWNED_CRAWL_SPEED 结算爬行）。旧实现不区分二者 →
	## 客户端倒地玩家的输入被这里清零 → 永远爬不动，与「主机可爬、客户端不可」不一致
	## （2026-10-13 用户实测）。只有**真死亡**（非倒地）才清零。
	if is_instance_valid(node) and node.is_network_dead() and not bool(entry.get("downed", false)):
		_set_input(sender, Vector2.ZERO, false)
		return
	_set_input(sender, direction, walking)
	_remote_input_age[sender] = 0.0


## 一次权威齐射只确认一次，散弹的多个弹丸不会重复播放枪声。
@rpc("authority", "call_remote", "reliable")
func ranged_shot_presentation(peer_id: int, weapon_id: String, shot_facing: int) -> void:
	if net.is_host or _scene_transitioning:
		return
	var node := _player_node(_players.get(peer_id, {}))
	var wd := _get_network_weapon_data_by_id(weapon_id)
	if is_instance_valid(node) and wd != null and wd.is_ranged:
		node.play_network_ranged_shot(wd, shot_facing)
		## 双持交替：Client 与 Host 同节奏翻转相位（每次开火 RPC 恰好一次）。
		var shot_state := _players.get(peer_id, {}).get("state") as PlayerState
		if shot_state != null and wd.has_alternate_shot(shot_state.character):
			shot_state.advance_alternate_shot_phase()


@rpc("authority", "call_remote", "reliable")
func attack_presentation(peer_id: int, weapon_id: String, magazine_ammo: int, stage: int = 1) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if not state or not is_instance_valid(node):
		return
	## ★空手拳击（2026-11-17）：必须**先拦**再走装备快照 —— 快照会用 weapon_id 覆盖
	## `equipment["primary"]`，把 "fists" 当成真武器写进槽位（拳本应从空槽派生）。
	## 激活槽由 Host 的公开快照同步，这里直接按固定常量播表现即可。
	if PlayerState.is_fists_id(weapon_id):
		var fists: WeaponData = PlayerState.get_fists_weapon()
		if fists:
			node.play_network_attack_presentation(fists, stage)
			if peer_id == int(net.my_peer_id):
				_auto_client_fire_confirmed = true
				_auto_client_attack_weapon_id = fists.item_id
		return
	var wd := _apply_client_weapon_snapshot(state, node, {
		"primary_weapon_id": weapon_id,
		"secondary_weapon_id": _weapon_id_for_slot(state, "secondary"),
		"active_weapon_slot": _find_network_weapon_slot(state, weapon_id),
		"weapon_raised": true,
	})
	if not wd:
		return
	if wd.is_ranged and magazine_ammo >= 0:
		state.set_magazine_ammo(wd.item_id, magazine_ammo)
	node.play_network_attack_presentation(wd, stage)
	if peer_id == int(net.my_peer_id):
		_auto_client_fire_confirmed = true
		_auto_client_attack_weapon_id = wd.item_id


## 空弹「咔嚓」表现（2026-09-24 音效审计）：Host 拒绝一次空弹开火时广播，
## 只有开火者本人播放（音效挂在开火者节点上，与单机 _play_attack_sound 同源）。
@rpc("authority", "call_remote", "reliable")
func empty_fire_presentation(peer_id: int, weapon_id: String) -> void:
	if net.is_host or not _players.has(peer_id):
		return
	if peer_id != int(net.my_peer_id):
		return
	var wd := _get_network_weapon_data_by_id(weapon_id)
	if not wd or not wd.empty_fire_sound:
		return
	var node := _player_node(_players[peer_id] as Dictionary)
	if not is_instance_valid(node):
		return
	## 该 RPC 只发给开火者本人 → 必然是本地玩家，play_player_sfx 内部判定为非定位。
	Global.play_player_sfx(wd.empty_fire_sound, node)


@rpc("authority", "call_remote", "reliable")
func spawn_bullet(bullet_id: int, shooter_peer_id: int, start_position: Vector2, direction: Vector2,
		weapon_id: String, bullet_index: int, host_speed: float = 0.0,
		host_range: float = 0.0) -> void:
	if net.is_host or bullet_id <= 0 or _bullets.has(bullet_id):
		return
	var bd: BulletData = _get_network_bullet_data(weapon_id, bullet_index)
	if not bd:
		return
	var bullet := BULLET_SCENE.instantiate() as Node2D
	if not bullet:
		return
	## Host 带了随机扰动后的最终值就用它（0 = 旧协议/未扰动，回退数据表）。
	var shot_speed: float = host_speed if host_speed > 0.0 else bd.speed
	var shot_range: float = host_range if host_range > 0.0 else bd.max_range
	bullet.call("setup", {
		"network_entity_id": bullet_id,
		"network_visual_only": true,
		"direction": direction,
		"speed": shot_speed,
		"max_range": shot_range,
		"damage": 0.0,
		"texture": bd.bullet_texture,
		"anim_frames": bd.bullet_anim_frames,
		"frame_duration": bd.bullet_frame_duration,
		## 喷雾流（2026-11-25）：Client 也要看到同一团粒子锥 —— 这些参数就在 BulletData 里，
		## 两端同一份资源，不需要额外 RPC 字段。
		"hit_tag": bd.hit_tag,
		"silent_hit": bd.silent_hit,
		"spray_stream": bd.spray_stream,
		"spray_duration": bd.spray_duration,
		"spray_tick_sec": bd.spray_tick_sec,
		"spray_cone_deg": bd.spray_cone_deg,
		"spray_particle_texture": bd.spray_particle_texture,
		"spray_particle_amount": bd.spray_particle_amount,
		"spray_particle_lifetime": bd.spray_particle_lifetime,
	})
	bullet.global_position = start_position
	MAP_SCENE_QUERY.get_map_root(get_tree()).add_child(bullet)
	_bullets[bullet_id] = bullet
	bullet.connect("finished", _on_client_bullet_finished)
	_auto_client_bullet_seen = true
	_auto_client_bullets_seen += 1
	print("[NetworkWorld] CLIENT_BULLET bullet=%d shooter=%d weapon=%s index=%d" % [bullet_id, shooter_peer_id, weapon_id, bullet_index])


@rpc("authority", "call_remote", "reliable")
func despawn_bullet(bullet_id: int) -> void:
	if net.is_host:
		return
	# ⚠ 先判 is_instance_valid 再 as（freed-cast 家族）：子弹可能在 finished 之外被释放。
	var bullet_value: Variant = _bullets.get(bullet_id)
	var bullet: Node = (bullet_value as Node) if is_instance_valid(bullet_value) else null
	_bullets.erase(bullet_id)
	if is_instance_valid(bullet):
		bullet.queue_free()


func _on_client_bullet_finished(bullet_id: int) -> void:
	_bullets.erase(bullet_id)


func _get_network_bullet_data(weapon_id: String, bullet_index: int) -> BulletData:
	var weapon := _get_network_weapon_data_by_id(weapon_id)
	if not weapon or not weapon.is_ranged or bullet_index < 0 or bullet_index >= weapon.bullet_list.size():
		return null
	return weapon.bullet_list[bullet_index] as BulletData


@rpc("authority", "call_remote", "reliable")
func spawn_player(peer_id: int, public_state: Dictionary) -> void:
	if net.is_host:
		return
	_ensure_client_player(peer_id, public_state, true)


@rpc("authority", "call_remote", "reliable")
func despawn_player(peer_id: int) -> void:
	if net.is_host:
		return
	_remove_player(peer_id)


## Director 在 Client 完成首次 world_snapshot 后才创建的感染者，必须走可靠 spawn 包。
## 高频紧凑敌人快照不包含场景路径，不能用于创建一个此前未知的实体。
@rpc("authority", "call_remote", "reliable")
func spawn_network_enemy(public_state: Dictionary) -> void:
	if net.is_host or _scene_transitioning:
		return
	var entity_id := int(public_state.get("entity_id", 0))
	if entity_id <= 0:
		return
	_ensure_client_enemy(entity_id, public_state, true)
	## 补落点（2026-09-25）：此前只打 id，客户端日志无法自证"怪刷在哪"，
	## 用户报「贴脸刷怪」时给的正是客户端日志，却看不到坐标。
	var spawn_pos: Vector2 = public_state.get("position", Vector2.ZERO)
	print("[NetworkWorld] CLIENT_ENEMY_SPAWN id=%d pos=(%d,%d)" % [
		entity_id, int(spawn_pos.x), int(spawn_pos.y)])


## Host：把一只敌人从全端（含 Client）移除 —— 供 Director 的「远处回收」使用。
## 直接 queue_free 的话 Client 会留下永久幽灵表现实体，所以必须走可靠 RPC 广播。
func despawn_enemy_networkwide(enemy: Node2D) -> void:
	if not net.is_host:
		return
	var entity_id := int(enemy.get("network_entity_id"))
	if entity_id <= 0:
		# 未登记的敌人：按节点实例 id 反查实体号
		for key: Variant in _enemies.keys():
			var n := _resolve_enemy_entry(_enemies[key] as Dictionary)
			if is_instance_valid(n) and n == enemy:
				entity_id = int(key)
				break
	_despawn_enemy_local(entity_id)
	if entity_id > 0:
		_send_to_ready_clients(&"despawn_network_enemy", [entity_id])
	if is_instance_valid(enemy):
		enemy.queue_free()


@rpc("authority", "call_remote", "reliable")
func despawn_network_enemy(entity_id: int) -> void:
	if net.is_host:
		return
	_despawn_enemy_local(entity_id)


func _despawn_enemy_local(entity_id: int) -> void:
	_client_enemy_behaviors.erase(entity_id)
	var entry: Dictionary = _enemies.get(entity_id, {})
	var node := _resolve_enemy_entry(entry)
	_enemies.erase(entity_id)
	if is_instance_valid(node):
		node.queue_free()


@rpc("any_peer", "call_remote", "reliable")
func auto_character_world_ack() -> void:
	if not net.is_host or not _is_auto_character_select_test():
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender > 1 and net.get_peer_ids().has(sender):
		_auto_character_world_acks[sender] = true


@rpc("authority", "call_remote", "reliable")
func world_snapshot(snapshot_epoch: int, player_states: Array, enemy_states: Array, pickup_states: Array) -> void:
	if net.is_host or snapshot_epoch <= _last_reliable_world_epoch:
		return
	_last_reliable_world_epoch = snapshot_epoch
	## 可靠包保证送达但不保证"比热包新"：若它在热包之后才到，动态字段已过期。
	## 低频数据（昵称/装备/库存/实体成员）仍照常应用，位置与血量交给更新的热包。
	var player_ok: bool = _accept_dynamic_epoch(snapshot_epoch, &"player")
	var enemy_ok: bool = _accept_dynamic_epoch(snapshot_epoch, &"enemy")
	var pickup_ok: bool = _accept_dynamic_epoch(snapshot_epoch, &"pickup")
	## 各流分别决定动态应用与列表收敛：旧玩家/敌人列表只能补低频数据，
	## 不能因另一条流更新而漏掉本流新状态，也不能用本流旧列表删新实体。
	_apply_client_snapshot(player_states, player_ok, player_ok)
	_apply_client_enemy_snapshot(enemy_states, enemy_ok, enemy_ok)
	if pickup_ok:
		# 掉落物列表按"不在包内即销毁"收敛；过期包同样不能拿旧列表删新建的掉落物。
		_apply_client_pickup_snapshot(pickup_states)
	# 回归观测（仅回归会话）：掉落物包明细，便于定位掉落物同步类问题。
	if _is_net_test_session():
		var kinds: Array[String] = []
		for packet_value: Variant in pickup_states:
			if packet_value is Dictionary:
				kinds.append("%s:%s" % [packet_value.get("pickup_kind", "?"), packet_value.get("item_id", packet_value.get("weapon_id", ""))])
		print("[NetworkWorld] CLIENT_PICKUPS_IN_SNAPSHOT n=%d [%s]" % [pickup_states.size(), ", ".join(kinds)])
	if not _quest_flags_synced:
		# 首个快照后补拉剧情机关 flag 全量（拾取点/爆破墙/门的状态对客户端可见性至关重要）
		_quest_flags_synced = true
		quest_flag_sync_request.rpc_id(1)
	_initial_world_received = _players.has(net.my_peer_id)
	print("[NetworkWorld] WORLD_SNAPSHOT players=%d enemies=%d local_ready=%s" % [player_states.size(), enemy_states.size(), _initial_world_received])


@rpc("any_peer", "call_remote", "reliable")
func quest_flag_sync_request() -> void:
	if not net.is_host:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender > 1:
		sync_quest_flags_rpc.rpc_id(sender, Global.quest_flags.duplicate())


@rpc("authority", "call_remote", "reliable")
func sync_quest_flags_rpc(flags: Dictionary) -> void:
	_quest_flags_synced = true
	var was_restoring: bool = Global.quest_flags_restoring
	Global.quest_flags_restoring = true
	for k: Variant in flags:
		Global.apply_quest_flag(str(k), bool(flags[k]))
	Global.quest_flags_restoring = was_restoring


## 玩家与敌人快照使用不同 ENet channel，避免可变大小的敌人分片淘汰玩家位置包。
## channel 2 仍受下层互联网 TCP 隧道的队头阻塞影响，但直连/UDP路径先隔离。
@rpc("authority", "call_remote", "unreliable_ordered", 2)
func player_snapshot(snapshot_epoch: int, chunk_index: int, enemy_states: Array) -> void:
	if net.is_host or snapshot_epoch < _last_enemy_hot_epoch:
		return
	if snapshot_epoch == _last_enemy_hot_epoch:
		# 同一轮的其他分片：只有重复序号才拒绝，不能因为版本相同就整片丢弃。
		if _enemy_hot_epoch_chunks.has(chunk_index):
			return
	else:
		_last_enemy_hot_epoch = snapshot_epoch
		_enemy_hot_epoch_chunks.clear()
	_enemy_hot_epoch_chunks[chunk_index] = true
	if not _accept_dynamic_epoch(snapshot_epoch, &"enemy"):
		return
	_apply_client_enemy_snapshot(enemy_states, false)


@rpc("authority", "call_remote", "unreliable_ordered", 1)
func player_position_snapshot(snapshot_epoch: int, player_states: Array) -> void:
	if net.is_host or snapshot_epoch <= _last_player_hot_epoch:
		return
	_last_player_hot_epoch = snapshot_epoch
	if not _accept_dynamic_epoch(snapshot_epoch, &"player"):
		return
	_apply_client_snapshot(player_states, false)


## 只比较本流动态状态：同版本允许可靠包与同轮分片，重复热包由各自入口拒绝。
## 默认 player 保留单参数直调入口；生产调用均显式指定实体流。
func _accept_dynamic_epoch(snapshot_epoch: int, stream: StringName = &"player") -> bool:
	if snapshot_epoch < int(_last_dynamic_epochs.get(stream, -1)):
		return false
	_last_dynamic_epochs[stream] = snapshot_epoch
	return true


## 警报可靠表现：资源/时长由本地图节点定义，远端仅接收地图相对键和已播放时长。
func broadcast_alarm_state(node_path: NodePath, age_seconds: float) -> void:
	if not net.is_host or _scene_transitioning:
		return
	_send_to_ready_clients(&"alarm_state", [node_path, age_seconds])


func _send_alarm_states_to(peer_id: int) -> void:
	var map: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	if map == null:
		return
	for emitter: Node in get_tree().get_nodes_in_group("alarm_emitter"):
		if map.is_ancestor_of(emitter) and bool(emitter.get("_triggered")):
			alarm_state.rpc_id(peer_id, map.get_path_to(emitter), float(emitter.call("get_playback_age")))


@rpc("authority", "call_remote", "reliable")
func alarm_state(node_path: NodePath, age_seconds: float) -> void:
	if net.is_host or _scene_transitioning or node_path.is_absolute() or ".." in str(node_path).split("/"):
		return
	var map: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	var emitter: Node = map.get_node_or_null(node_path) if map != null else null
	if emitter != null and map.is_ancestor_of(emitter) and emitter.is_in_group("alarm_emitter") and emitter.has_method("apply_alarm_state"):
		emitter.call("apply_alarm_state", age_seconds)


func _on_game_scene_ready_received(peer_id: int, ready_scene_path: String) -> void:
	# Keep a fast client's same-map ready buffered for the replacement world.
	if not net.is_host or _scene_transitioning:
		return
	## 场景身份比较（2026-09-25）：uid:// 与 res:// 必须视为同一张图（见 Net.scene_identity_matches）。
	## net 在本文件里允许是 harness 注入的 stub，故先探方法再退化为字符串比较。
	var same_scene: bool = net.scene_identity_matches(ready_scene_path, _scene_path) \
			if net.has_method("scene_identity_matches") \
			else ready_scene_path == _scene_path
	if not same_scene:
		return
	net.clear_pending_scene_ready(peer_id)
	_accept_ready_peer(peer_id)


func _consume_pending_scene_ready() -> void:
	if not net.is_host:
		return
	for peer_id: int in net.take_pending_scene_ready(_scene_path):
		_accept_ready_peer(peer_id)


## 把一个已上报 scene-ready 的 Client 纳入本场景的同步名单。
## send_snapshot=false 用于 Host 世界尚未初始化完成时（_host_initialize_world 的
## 缓冲 ready 路径）：只标记 + 补建实体，可靠快照由 _finish_host_world_initialization
## 统一补发，避免发出缺敌人/掉落物的世界快照。
func _accept_ready_peer(peer_id: int, send_snapshot: bool = true) -> void:
	if _scene_transitioning or peer_id <= 1 or not net.get_player_names().has(peer_id):
		return
	_ready_client_peers[peer_id] = true
	_add_host_peer(peer_id)
	# 首次世界快照是可靠的，保留字典格式及预置敌人的场景路径。
	if send_snapshot:
		_send_reliable_world_snapshot(peer_id)
	# 中途加入的 Client 补发当前防守战倒计时状态（若有），使其立即看到正确剩余时间，
	# 不会因"进入时刚好错过广播"而看不到 HUD。
	if not _holdout_state.is_empty():
		holdout_state_sync.rpc_id(peer_id,
			int(_holdout_state.get("phase", 0)),
			float(_holdout_state.get("remaining", 0.0)),
			float(_holdout_state.get("total", 0.0)),
			int(_holdout_state.get("token", 0)))
	# 中途加入的 Client 补发覚醒中的玩家染色（C1）。
	for awaken_peer: int in _awaken_active_peers.keys():
		awaken_presentation.rpc_id(peer_id, awaken_peer, true)
	# 中途加入的 Client 补发已熄灭的可交互机关（火堆等），否则它仍会被挡住。
	_send_consumed_props_to(peer_id)
	_send_oil_container_states_to(peer_id)
	_send_alarm_states_to(peer_id)
	if _finale_service != null:
		_finale_service.accept_ready_peer(peer_id)
	## 加载画面：本 peer 已就绪；若全场都就绪则广播收起。
	if _loading_complete_sent:
		loading_complete.rpc_id(peer_id)
	_check_loading_complete()


## Host：本场景所有 peer 是否都已完成 scene-ready（含 Host 自己世界初始化完成）。
func is_loading_complete() -> bool:
	if not net.is_host:
		return _initial_world_received
	if not _host_world_ready:
		return false
	var host_id: int = int(net.my_peer_id)
	if not _players.has(host_id):
		return false
	for peer_id: int in net.get_peer_ids():
		if peer_id == host_id:
			continue
		if not _ready_client_peers.has(peer_id):
			return false
	return true


## Host：全场就绪 → 广播一次 loading_complete，并收起本机加载画面。
## Client 收到 RPC 后才收起自己的画面 —— 这样"先加载完的玩家"也会等其他人。
func _check_loading_complete() -> void:
	if not net.is_host or _loading_complete_sent:
		return
	if not is_loading_complete():
		return
	_loading_complete_sent = true
	loading_complete.rpc()
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("hide_loading_screen"):
		g.call("hide_loading_screen")
	print("[NetworkWorld] LOADING_COMPLETE peers=%d" % net.get_peer_ids().size())


@rpc("authority", "call_remote", "reliable")
func loading_complete() -> void:
	if net.is_host:
		return
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("hide_loading_screen"):
		g.call("hide_loading_screen")
	print("[NetworkWorld] CLIENT_LOADING_COMPLETE")


func _send_reliable_world_snapshot(peer_id: int) -> void:
	if not net.is_host or _scene_transitioning or peer_id <= 1:
		return
	# 可靠全量也占用同一个版本号：构建即代表"当前最新状态"，
	# 因此它一定比此前发出的热包新，而之后的热包一定比它新。
	_snapshot_epoch += 1
	_send_world_snapshot_payload(peer_id, _snapshot_epoch,
		_build_snapshot(), _build_enemy_snapshot(false), _build_pickup_snapshot())


func _broadcast_reliable_world_snapshot() -> void:
	if not net.is_host or _scene_transitioning:
		return
	var targets: Array = _active_client_peer_ids()
	if targets.is_empty():
		return
	_snapshot_epoch += 1
	var player_states: Array = _build_snapshot()
	var enemy_states: Array = _build_enemy_snapshot(false)
	var pickup_states: Array = _build_pickup_snapshot()
	for peer_id: int in targets:
		_send_world_snapshot_payload(peer_id, _snapshot_epoch, player_states, enemy_states, pickup_states)


## 单目标初始化与多目标广播共用发送边界；广播传入同一轮已构建的数据，不按 peer 重建。
func _send_world_snapshot_payload(peer_id: int, snapshot_epoch: int,
		player_states: Array, enemy_states: Array, pickup_states: Array) -> void:
	world_snapshot.rpc_id(peer_id, snapshot_epoch, player_states, enemy_states, pickup_states)
	_auto_world_snapshot_sent_count += 1
	print("[NetworkWorld] WORLD_SNAPSHOT_SENT peer=%d enemies=%d" % [peer_id, _enemies.size()])


func _on_peer_left(peer_id: int) -> void:
	if not net.is_host:
		return
	_ready_client_peers.erase(peer_id)
	if _finale_service != null:
		_finale_service.peer_left(peer_id)
	_check_loading_complete()
	var had_player := _players.has(peer_id)
	if had_player:
		_remove_player(peer_id)
		print("[NetworkWorld] HOST_DESPAWN peer=%d" % peer_id)
	_reconcile_network_seats(net.get_peer_ids())
	_clear_host_safe_door_ready_for_peer(peer_id)
	# ENet 的断线回调期间，其他 Client 也可能正在离开。延后一帧再下发结构性变更，
	# 既保持可靠同步，又避免向已关闭的通道发送 RPC。
	call_deferred("_broadcast_peer_left_state", peer_id, had_player)
	# 仅无头双端回归收束：Client 完成输入验证并离开后，让 Host 自行干净退出。
	# 正式房间继续保留 Host，不会走此分支。
	if "--net-test=host" in OS.get_cmdline_user_args() and net.get_peer_ids().size() <= 1:
		call_deferred("_finish_auto_host_after_client_leave")


func _broadcast_peer_left_state(peer_id: int, had_player: bool) -> void:
	if not net.is_host or not net.has_network() or multiplayer.get_peers().is_empty():
		return
	if had_player:
		_send_to_ready_clients(&"despawn_player", [peer_id])
	# 断线是结构性状态变更，不能只依赖不可靠移动快照：
	# 向每一名仍在线的 Client 可靠下发完整世界快照，让实体列表、座位和安全门人数立即收敛。
	_broadcast_reliable_world_snapshot()


func _finish_auto_host_after_client_leave() -> void:
	if not net or not net.is_host or net.get_peer_ids().size() > 1:
		return
	print("[NetworkWorld] AUTO_HOST_COMPLETE client_left=true")
	net.leave()
	get_tree().quit()


func _broadcast_spawn_player(peer_id: int) -> void:
	if not _players.has(peer_id):
		return
	var packet := _public_state(peer_id)
	for target_id: int in net.get_peer_ids():
		if target_id > 1 and target_id != peer_id:
			spawn_player.rpc_id(target_id, peer_id, packet)


# ---------------------------------------------------------------- Client presentation

func _find_network_weapon_slot(state: PlayerState, weapon_id: String) -> String:
	if not state:
		return ""
	for slot: Variant in state.equipment.keys():
		var equipped := state.equipment.get(slot) as WeaponData
		if equipped and equipped.item_id == weapon_id:
			return str(slot)
	return ""


func _apply_client_weapon_snapshot(state: PlayerState, node: CharacterBody2D, public_state: Dictionary) -> WeaponData:
	## 装备和举枪状态一律由 Host 的公开快照收敛；客户端绝不自行补默认手枪/小刀。
	if not state or not is_instance_valid(node):
		return null
	var primary := _get_network_weapon_data_by_id(str(public_state.get("primary_weapon_id", "")))
	var secondary := _get_network_weapon_data_by_id(str(public_state.get("secondary_weapon_id", "")))
	state.equipment["primary"] = primary
	state.equipment["secondary"] = secondary
	var requested_slot := str(public_state.get("active_weapon_slot", "primary"))
	state.active_weapon_slot = requested_slot if requested_slot == "primary" or requested_slot == "secondary" else "primary"
	var packet_magazines: Variant = public_state.get("weapon_magazines", null)
	if packet_magazines is Dictionary:
		state.weapon_magazines = (packet_magazines as Dictionary).duplicate()
	var remote_weapon := state.get_active_weapon()
	if bool(public_state.get("carried_oil_barrel", state.carried_oil_barrel)):
		if not node.is_shove_mode_active():
			node.exit_weapon_mode()
		return remote_weapon
	var transition := str(public_state.get("weapon_transition", ""))
	if not transition.is_empty() and remote_weapon:
		# 正常 Client 会先收到可靠表现 RPC；这里只服务于晚加入/丢包后的可见收敛。
		if not _weapon_transition_state.has(node.network_entity_id) and not node.player_in_weapon_state:
			_weapon_transition_state[node.network_entity_id] = transition
			node.play_network_weapon_transition(remote_weapon, transition == "raising")
	elif bool(public_state.get("weapon_raised", false)) and remote_weapon:
		if not node.is_weapon_mode_active() or node.get_network_weapon_id() != remote_weapon.item_id:
			node.enter_weapon_mode(remote_weapon)
			node.set_weapon_ready_frame()
	else:
		node.exit_weapon_mode()
	return remote_weapon


## 应用玩家快照。
##
## `snap=true` 表示可靠完整快照：允许创建/删除实体并校准初始状态。
## `snap=false` 表示高频移动快照：只能更新已有实体的表现，不能因为丢包而
## 删除玩家。玩家快照同时兼容旧的 Dictionary 格式和新的紧凑 Array 格式。
func _apply_client_snapshot(states: Array, snap: bool, apply_dynamic: bool = true) -> void:
	# ★ 悬垂条目清扫必须放在最前（2026-09-23 审计）：本函数是 20Hz 热路径，
	# 若某条目的 node 已被释放而未 erase，下面的强转/访问会抛错并**静默中止整个
	# 函数** —— 而「不在快照即回收」的收敛写在函数末尾，于是收敛永远执行不到，
	# 故障被固化（客户端玩家同步永久失效）。先把失效条目清掉，收敛才有机会跑。
	for sweep_key: Variant in _players.keys():
		var sweep_value: Variant = _players[sweep_key]
		if sweep_value is Dictionary and not is_instance_valid((sweep_value as Dictionary).get("node")):
			_remove_player(int(sweep_key))
	var seen: Dictionary = {}
	var authoritative_peer_ids: Array[int] = []
	for value: Variant in states:
		var public_state := _normalize_player_snapshot(value)
		if public_state.is_empty():
			continue
		var peer_id := int(public_state.get("peer_id", 0))
		if peer_id <= 0:
			continue
		seen[peer_id] = true
		authoritative_peer_ids.append(peer_id)
		_ensure_client_player(peer_id, public_state, snap, apply_dynamic)
	# 不可靠移动快照可能丢包或乱序；只允许可靠的 world_snapshot 收敛实体列表。
	if snap:
		for key: Variant in _players.keys():
			var existing_id := int(key)
			if not seen.has(existing_id):
				_remove_player(existing_id)
		_reconcile_network_seats(authoritative_peer_ids)


func _normalize_player_snapshot(value: Variant) -> Dictionary:
	if value is Dictionary:
		return value as Dictionary
	if value is Array:
		var packet := value as Array
		if packet.size() < 21:
			return {}
		return {
			"peer_id": int(packet[0]),
			"name": packet[1] if packet[1] != null else "",
			"character_path": packet[2] if packet[2] != null else "",
			"hp": packet[3],
			"position": packet[4],
			"facing": int(packet[5]),
			"moving": bool(packet[6]),
			"walking": bool(packet[7]),
			"weapon_id": packet[8],
			"primary_weapon_id": packet[9],
			"secondary_weapon_id": packet[10],
			"active_weapon_slot": packet[11],
			"weapon_magazines": packet[12] if packet[12] is Dictionary else null,
			"weapon_raised": bool(packet[13]) if packet[13] != null else false,
			"weapon_transition": packet[14] if packet[14] != null else "",
			"throwable_id": packet[15] if packet[15] != null else null,
			"throwable_held": bool(packet[16]) if packet[16] != null else false,
			"throwable_aiming": bool(packet[17]) if packet[17] != null else false,
			"throw_range": int(packet[18]),
			"dead": bool(packet[19]),
			"magazine_ammo": int(packet[20]),
			# 倒地扩展字段（v2 起追加）。旧长度包按默认值降级：
			# 未倒地 / 无流血数据 / 无人施救，保证与旧 Host 的 21 字段包兼容。
			"downed": bool(packet[21]) if packet.size() > 21 else false,
			"bleed_ratio": float(packet[22]) if packet.size() > 22 else -1.0,
			"revive_progress": float(packet[23]) if packet.size() > 23 else 0.0,
			"facing_locked": bool(packet[24]) if packet.size() > 24 else false,
			"locked_facing": int(packet[25]) if packet.size() > 25 else -1,
			# D2 备弹同步（尾部追加，旧长度包降级为空 → 不动本地域）。
			"ammo_counts": (packet[26] as Dictionary).duplicate() if packet.size() > 26 and packet[26] is Dictionary else {},
			# 急救喷雾库存（尾部追加，2026-09-24）。旧长度包降级为「空 id + 0」，
			# 调用方据此判定为「本包未携带」而不是错误地清空客户端已同步的喷雾。
			"healing_id": str(packet[27]) if packet.size() > 27 else "",
			"healing_count": int(packet[28]) if packet.size() > 28 else -1,
			# 辅助品 / 背包序号（尾部追加）。旧长度包 → support_known=false（不动本地域）。
			"support_id": str(packet[29]) if packet.size() > 29 else "",
			"support_known": packet.size() > 29,
			"backpack_index": int(packet[30]) if packet.size() > 30 else -1,
			# 投掷物剩余数量（2026-11-02）：此前只同步 id，Client HUD 的「×N」与
			# 实际库存脱钩（用完仍显示旧数）。-1 = 旧包未携带，不动本地域。
			"throwable_count": int(packet[31]) if packet.size() > 31 else -1,
		}
	return {}


## ── 实体安全取值入口（2026-09-23 审计：freed-cast 家族的结构性收敛）──
## 对已释放对象做 `as` 会抛错并**静默中止整个调用函数**。本文件所有「取实体」一律走
## 下面两个入口，不再出现裸 `x.get("node") as T` / `_pickups[id] as Node2D`
## （原 73 处已机械收敛；新增代码请沿用）。
## - `_player_node(entry)`：_players 条目 → 玩家节点（已失效返回 null）
## - `_pickup_node(id)`   ：掉落物 id → 节点（顺手清掉悬垂条目，自愈）
func _player_node(entry: Dictionary) -> CharacterBody2D:
	var node_value: Variant = entry.get("node")
	if not is_instance_valid(node_value):
		return null
	return node_value as CharacterBody2D


func _pickup_node(pickup_id: int) -> Node2D:
	var pickup_value: Variant = _pickups.get(pickup_id)
	if is_instance_valid(pickup_value):
		return pickup_value as Node2D
	if _pickups.has(pickup_id):
		_pickups.erase(pickup_id)   # 悬垂条目当场清理，避免污染后续快照构建/应用
	return null


func _ensure_client_player(peer_id: int, public_state: Dictionary, snap: bool,
		apply_dynamic: bool = true) -> void:
	var entry: Dictionary = _players.get(peer_id, {})
	var node := _player_node(entry)
	var created := false
	if not is_instance_valid(node):
		created = true
		node = _instantiate_player(_packet_position(public_state), peer_id)
		var state := _find_or_create_player_state(
			peer_id,
			str(public_state.get("character_path", "")),
			float(public_state.get("hp", 1.0))
		)
		state.owner_peer_id = peer_id
		node.configure_network_entity(peer_id, peer_id)
		if peer_id == int(net.my_peer_id):
			node.network_local_player = true
			node.set_network_local_prediction(true)
		node.exit_weapon_mode()
		var seat_index: int = _ensure_player_state_seat(state)
		Players.register_entity(node, seat_index)
		_attach_player_nameplate(node, peer_id, seat_index)
		entry = {"node": node, "state": state, "input": Vector2.ZERO, "moving": false, "walking": false}
		_players[peer_id] = entry
		if peer_id == int(net.my_peer_id):
			_set_local_player(node, seat_index)
	var is_local_prediction: bool = peer_id == int(net.my_peer_id) and node.network_local_prediction

	var state := entry.get("state") as PlayerState
	var character := _load_character(str(public_state.get("character_path", "")))
	# 首个快照可能已举枪：必须先绑定角色，再读取角色专属武器行走图。
	# 仅初始化新实体，不重置已有实体的预测/插值与动画。
	if created:
		node.apply_network_spawn_state(character, float(public_state.get("hp", node.current_hp)), _packet_position(public_state), int(public_state.get("facing", 0)), true)
	if state:
		if character:
			state.character = character
			state.character_path = str(public_state.get("character_path", ""))
		if created:
			node.resume_seat_form(state)
		if apply_dynamic:
			state.current_hp = float(public_state.get("hp", state.current_hp))
			## buff 快照随公开状态下发（2026-11-09）：中途加入/重连时一次拿全。
			if public_state.has("buffs") and node.has_method("apply_network_buffs"):
				node.call("apply_network_buffs", public_state.get("buffs"))
			state.position = _packet_position(public_state)
			state.facing = int(public_state.get("facing", state.facing))
			var snapshot_locked: bool = bool(public_state.get("facing_locked", false))
			var snapshot_locked_facing: int = int(public_state.get("locked_facing", -1))
			# facing_lock 是 Host 权威属性：Host 处理远端 Client 上报的状态时，绝不能让 Client
			# 自报的 facing_locked 覆盖 Host 权威值（否则 Host 每帧把它刷回 false，再经快照广播成
			# 海量 locked=false，客户端本地 is_facing_locked() 永远对不上）。
			# 仅当"客户端接收 Host 快照"时才应用此字段。
			var is_host_applying_remote: bool = net.is_host and peer_id != int(net.my_peer_id)
			if is_host_applying_remote:
				pass  # Host 权威值由 _try_host_set_facing_lock / unlock_facing 维护，忽略 Client 自报
			else:
				# 快照也是权威收敛兜底；但不能让请求确认前的旧快照覆盖本地预测。
				var has_pending_lock_request: bool = peer_id == int(net.my_peer_id) and _facing_lock_requests.has(peer_id)
				if has_pending_lock_request:
					if bool(_facing_lock_requests[peer_id]) != snapshot_locked:
						# Host 尚未处理请求，保留预测状态，等待可靠确认包。
						pass
					else:
						_facing_lock_requests.erase(peer_id)
						node.apply_facing_lock_state(snapshot_locked, snapshot_locked_facing)
				else:
					node.apply_facing_lock_state(snapshot_locked, snapshot_locked_facing)
		# 快照中的 weapon_id 由 Host 的 active_weapon_slot 生成；只在实际变化时更新外观，
		# 避免每个 20Hz 包打断攻击动画或重置行走帧。
		var remote_weapon := _apply_client_weapon_snapshot(state, node, public_state)
		var raw_throwable_id: Variant = public_state.get("throwable_id", "")
		var throwable_field_present := raw_throwable_id is String
		var remote_throwable_id := str(raw_throwable_id) if throwable_field_present else ""
		var remote_throwable := _get_network_throwable_data_by_id(remote_throwable_id) if throwable_field_present and not remote_throwable_id.is_empty() else state.throwable
		var previous_throw_state: Dictionary = _network_throwable_state.get(peer_id, {}) as Dictionary
		var throwable_held := bool(public_state.get("throwable_held", previous_throw_state.get("held", false))) and remote_throwable != null
		var throwable_aiming := bool(public_state.get("throwable_aiming", previous_throw_state.get("aiming", false))) and throwable_held
		var throwable_range := clampi(int(public_state.get("throw_range", previous_throw_state.get("range", THROW_RANGE_DEFAULT))), 0, remote_throwable.throw_range_max if remote_throwable else 0)
		if throwable_field_present:
			state.throwable = remote_throwable
		_network_throwable_state[peer_id] = {"held": throwable_held, "aiming": throwable_aiming, "range": throwable_range}
		# 每帧状态回放：投掷物外观照常更新，但朝向锁由 facing_lock_presentation 权威通道管理，
		# 不要因 held=false 把固定朝向锁解掉（固定朝向锁与投掷物瞄准锁共用 _facing_locked）。
		node.apply_network_throwable_presentation(remote_throwable, throwable_held, throwable_aiming, throwable_range, false)
		if remote_weapon and remote_weapon.is_ranged:
			state.set_magazine_ammo(
				remote_weapon.item_id,
				int(public_state.get("magazine_ammo", state.get_magazine_ammo(remote_weapon.item_id)))
			)
		# D2 备弹同步：Host 权威弹药库存计数收敛到 Client 域 PlayerState。
		# set_ammo_item_count 幂等（count 相同跳过），40Hz 快照反复下发无副作用。
		var ammo_counts: Variant = public_state.get("ammo_counts", {})
		if ammo_counts is Dictionary:
			for ammo_id: String in (ammo_counts as Dictionary).keys():
				var count := int((ammo_counts as Dictionary)[ammo_id])
				var prototype := _find_ammo_resource_for_weapon(state, ammo_id)
				state.set_ammo_item_count(ammo_id, count, prototype)
		# 急救喷雾库存收敛（2026-09-24）。-1 = 旧长度包未携带本字段 → 不动本地域。
		# 幂等：Host 权威值直接覆盖客户端副本，40Hz 快照反复下发无副作用（与备弹同款）。
		var healing_count := int(public_state.get("healing_count", -1))
		if healing_count >= 0:
			if healing_count == 0:
				state.healing_item = null
				state.healing_item_count = 0
			else:
				# 资源只从白名单解析（联机铁律：远端包只携带 id，绝不 load 任意路径）。
				var healing_proto := NETWORK_HEALINGS.get(str(public_state.get("healing_id", ""))) as ItemData
				if healing_proto:
					state.healing_item = healing_proto
					state.healing_item_count = healing_count
		# 辅助品收敛（2026-11-02）：支持品单槽，id 空 = 已用完/没有。
		# ⚠ 只在包**确实携带**该字段时覆盖（旧 Host 的包不带 → 不动客户端本地域）。
		if bool(public_state.get("support_known", true)):
			var support_id := str(public_state.get("support_id", ""))
			if support_id.is_empty():
				state.support_item = null
			else:
				var support_proto := NETWORK_SUPPORTS.get(support_id) as ItemData
				if support_proto:
					state.support_item = support_proto
		# 背包序号（スネ夫）：只影响 HUD 显示，武器槽位由上面的 primary/secondary 同步。
		var backpack_index := int(public_state.get("backpack_index", -1))
		if backpack_index >= 0:
			state.backpack_index = clampi(backpack_index, 0, 1)
		# 关键道具（2026-11-28）：Host 权威背包列表 → Client 本地背包（只动 KEY_ITEM）。
		var key_items_value: Variant = public_state.get("key_items", null)
		if key_items_value is Array:
			_sync_key_items(state, key_items_value as Array)
		# 油桶搬运（2026-11-21）：Host 权威标志收敛到 Client 域；变化时同步收枪/解禁表现。
		var carrying_oil := bool(public_state.get("carried_oil_barrel", state.carried_oil_barrel))
		if state.carried_oil_barrel != carrying_oil:
			state.carried_oil_barrel = carrying_oil
			if is_instance_valid(node) and node.has_method("apply_oil_barrel_carry"):
				node.call("apply_oil_barrel_carry", carrying_oil)
		# 投掷物剩余数量：Host 权威值直接覆盖（与备弹/喷雾同款幂等收敛）。
		var throwable_count := int(public_state.get("throwable_count", -1))
		if throwable_count >= 0:
			state.throwable_count = throwable_count
	# 实体是否已在平滑渲染：可靠重同步对它必须软并流（见 apply_network_resync_state），
	# 否则每 2 秒一次的可靠包会把位置硬切、把行走动画打回起点 —— 客户端表现为
	# 全体实体周期性"一顿一顿"、踏步动画相位/频率反复跳变。
	# 迟到的旧包只能补实体成员与低频库存；位置/血量/倒地等动态字段必须由更新的包驱动，
	# 否则可靠重发的旧快照会把角色拉回旧位置（直接表现为回弹）。
	# 本包刚创建实体时没有"更新的本地状态"可保留，仍按本包初始化。
	var dynamic_ok: bool = apply_dynamic or created
	if dynamic_ok:
		# 实体是否已在平滑渲染：可靠重同步对它必须软并流（见 apply_network_resync_state），
		# 否则每 2 秒一次的可靠包会把位置硬切、把行走动画打回起点 —— 客户端表现为
		# 全体实体周期性"一顿一顿"、踏步动画相位/频率反复跳变。
		var established: bool = (not created) and node.has_network_position_tracking()
		var resync_position_applied: bool = false
		# 只有可靠的 spawn/world snapshot 才能重置初始状态。移动快照不能先写入
		# stopped 状态再写回 moving，否则每个 20Hz 快照都会把 _anim_step 清零，
		# 客户端角色会永远停在同一张行走帧上。
		if snap and (not is_local_prediction or not _initial_world_received):
			var spawn_position := _packet_position(public_state)
			if is_local_prediction and _initial_world_received:
				# 本地预测玩家只吃首次校准；此后的权威坐标经 apply_network_authority_target 纠偏。
				pass
			elif established:
				node.apply_network_resync_state(character, spawn_position, int(public_state.get("facing", 0)))
				resync_position_applied = true
			elif not created:
				node.apply_network_spawn_state(character, float(public_state.get("hp", node.current_hp)), spawn_position, int(public_state.get("facing", 0)), true)
				node.resume_seat_form(state)
		var is_dead := bool(public_state.get("dead", false))
		node.apply_network_health_state(float(public_state.get("hp", node.current_hp)), is_dead, not snap)
		# 倒地状态 reconcile：downed 只可能伴随 dead=true（躺地表现已由
		# apply_network_health_state 触发）。set_network_downed 负责碰撞/染色；
		# 同时把权威值写回 entry —— 本地救援预估（_find_revive_target_for）与
		# 本地玩家生命三态判定（_get_local_player_life_state）都依赖它。
		# revive_progress 驱动头顶救援进度环；不可靠快照偶尔丢包只会让环短暂停顿。
		var downed := is_dead and bool(public_state.get("downed", false))
		entry["downed"] = downed
		entry["dead"] = is_dead and not downed
		entry["bleed_ratio"] = float(public_state.get("bleed_ratio", -1.0))
		var revive_progress := float(public_state.get("revive_progress", 0.0))
		entry["revive_progress"] = revive_progress
		node.set_network_downed(downed)
		_update_network_revive_indicator(node, revive_progress)
		if is_local_prediction:
			# 本地预测玩家：快照只提供权威纠偏目标与朝向，位置由本地输入驱动。
			node.apply_network_authority_target(_packet_position(public_state), int(public_state.get("facing", 0)))
		else:
			# 可靠软校准已经入样；这里只补外观，不把同一包以零间隔再入样一次。
			# 血量/倒地/复活仍按上方流程结算，死亡坐标由 Player 始终强制对齐。
			node.apply_network_presentation(
				_packet_position(public_state),
				int(public_state.get("facing", 0)),
				false if is_dead else bool(public_state.get("moving", false)),
				false if is_dead else bool(public_state.get("walking", false)),
				snap and not established,
				not resync_position_applied
			)
		entry["moving"] = false if is_dead else bool(public_state.get("moving", false))
		entry["walking"] = false if is_dead else bool(public_state.get("walking", false))
	_players[peer_id] = entry
	if created:
		_refresh_client_enemy_targets()


# ---------------------------------------------------------------- Client enemy presentation

func _apply_client_enemy_snapshot(states: Array, snap: bool, apply_dynamic: bool = true) -> void:
	var seen: Dictionary = {}
	for value: Variant in states:
		var public_state := _normalize_enemy_snapshot(value)
		if public_state.is_empty():
			continue
		var entity_id := int(public_state.get("entity_id", 0))
		if entity_id <= 0:
			continue
		seen[entity_id] = true
		_ensure_client_enemy(entity_id, public_state, snap, apply_dynamic)
	# 只有可靠完整快照才收敛动态实体；预置尸体不会被 Host 自动移除。
	if snap:
		for key: Variant in _enemies.keys():
			var entity_id := int(key)
			if not seen.has(entity_id):
				_remove_client_enemy(entity_id)
				_client_enemy_behaviors.erase(entity_id)


## 可靠 world_snapshot 使用字典（含预置场景路径）；20Hz 快照使用紧凑数组，减少 ENet 包尺寸。
func _normalize_enemy_snapshot(value: Variant) -> Dictionary:
	if value is Dictionary:
		return value as Dictionary
	if value is Array:
		var packet := value as Array
		if packet.size() < 8:
			return {}
		return {
			"entity_id": int(packet[0]),
			"position": packet[1],
			"facing": int(packet[2]),
			"hp": float(packet[3]),
			"moving": bool(packet[4]),
			"visual_char_index": int(packet[5]),
			"dead": bool(packet[6]),
			"headshot": bool(packet[7]),
			# P0-B3：第 9 位=元素染色字节；旧长度包按 -1 处理（保持现状不清色）。
			"element_state": int(packet[8]) if packet.size() >= 9 else -1,
		}
	return {}


func _ensure_client_enemy(entity_id: int, public_state: Dictionary, snap: bool,
		apply_dynamic: bool = true) -> void:
	var entry: Dictionary = _enemies.get(entity_id, {})
	var node := _resolve_enemy_entry(entry)
	# 已存在的敌人属于"平滑渲染中"的实体：可靠重同步对它按软并流处理，
	# 避免每 2 秒一次的可靠包把位置硬切（客户端丧尸周期性卡顿的根源）。
	var established := is_instance_valid(node)
	if not established:
		var scene_path := str(public_state.get("scene_path", ""))
		# 紧凑不可靠包不带场景路径；在可靠 world_snapshot 建立实体前不创建未知敌人。
		if scene_path.is_empty() and not snap:
			return
		if not scene_path.is_empty() and MAP_SCENE_QUERY.get_map_root(get_tree()):
			node = MAP_SCENE_QUERY.get_map_root(get_tree()).get_node_or_null(NodePath(scene_path)) as CharacterBody2D
			# 该节点若已被别的 entity_id 认领，不得复用（同 pickup 侧的一一对应不变量）
			node = _reject_claimed_enemy(node, entity_id, _claimed_enemy_nodes())
		if not is_instance_valid(node):
			node = ENEMY_SCENE.instantiate() as CharacterBody2D
			if not is_instance_valid(node):
				return
			# ★ 唯一名（2026-09-23 审计）：镜像若沿用场景默认名（如 Zombie）直接挂进
			# 世界容器，会占用与地图预置敌人相同的 scene_path 命名空间 —— 另一个
			# entity_id 的包带着真正的地图路径过来时 get_node_or_null 会命中本镜像，
			# 于是两个 id 共用一个节点（位置/血量/动作互相覆盖）。pickup 侧实测过同款
			# 事故（手雷被喷雾覆盖），这里一并堵死。
			node.name = "NetEnemy%d" % entity_id
			# A1 特感复制 / A5 僵尸变体：可靠通道携带 id 时按白名单取同一份 tres，
			# 用与 Host 完全相同的注入代码（*.apply_to_enemy）重建表现。
			# 必须在 add_child 之前注入 —— enemy._ready() 的 _refresh_sprite 依赖 walk_texture。
			# 特感与变体互斥（同一只敌人只会走其中一条）。
			var special := _get_network_special_data(str(public_state.get("special_id", "")))
			if special:
				special.apply_to_enemy(node)
				## 2026-11-02：Client 镜像也保留 special_data（与 Host 同语义）。
				## 目前伤害结算不走 Client，但 `is_special_enemy()` / 调试面板 / 以后可能
				## 加的本地表现都要靠它；只在 apply_to_enemy 里注入外观是不够的。
				node.set("special_data", special)
			else:
				var variant := _get_network_variant_data(str(public_state.get("variant_id", "")))
				if variant:
					variant.apply_to_enemy(node)
					node.set("variant_data", variant)
			node.configure_network_entity(entity_id, true)
			node.global_position = _packet_position(public_state)
			_players_parent.add_child(node)
			if special:
				## 与 Host 同组：Client 侧的调试/统计（以及未来的本地表现）能看到"这是特感"。
				node.add_to_group("special_enemies")
		# 复用地图预置节点也保留白名单身份；外观已由该地图本身配置，不重复注入覆盖。
		var restored_variant := _get_network_variant_data(str(public_state.get("variant_id", "")))
		if restored_variant:
			node.set("variant_data", restored_variant)
		if is_instance_valid(_players_parent) and node.get_parent() != _players_parent:
			node.reparent(_players_parent, true)
		node.configure_network_entity(entity_id, true)
		entry = {"node_id": node.get_instance_id(), "scene_path": scene_path}
		_enemies[entity_id] = entry
	# ⚠ 2026-09-24 实测修复：这里原本是「尸体一律跳过整包」：
	#     if not snap and node.is_network_dead(): return
	# 它把**死亡位置、倒地标志、流血比、救援进度**也一并冻结了，造成两个用户可见的问题：
	#   ① 客户端自己的角色死亡后，尸体停在**本地预测位置**（与主机画面里的尸体不是同一处，
	#      要等 2s 一次的可靠重同步才被拉正）；
	#   ② 某玩家倒地后客户端 entry["downed"] 永远停在 true —— 队友把他救起来 / 他流血耗尽
	#      真死亡后，客户端仍以为他是倒地：长按功能键会对一个已站起/已死的人发起救援
	#      （Host 侧 _find_revive_target_for 复核不过 → 直接拒绝）＝「玩家之间没办法救援」。
	# 「不许把尸体拉回行走状态」这件事其实已由 player.apply_network_presentation 的
	# _is_dying 分支保证：它只对齐权威坐标并丢弃插值目标，绝不再调 update_appearance。
	# 敌人热包走 channel 2，可靠事件走默认通道，二者不能假定全局有序；
	# 死亡幂等由实体保证，以下独立行为版本保护强制目标/狂暴/发现状态。
	# 行为独立版本门控：过期世界快照仍可补建实体，但不能覆盖更新的可靠事件。
	if public_state.has("behavior_revision"):
		_apply_client_enemy_behavior(node, public_state)
	elif public_state.has("ai_state") and (apply_dynamic or not established):
		# 旧字典包默认不锁定；狂暴仍从既有 element_state bit3 读取。
		var legacy := public_state.duplicate()
		legacy["rage"] = bool(int(public_state.get("element_state", 0)) & 8)
		_apply_client_enemy_behavior(node, legacy)
	if _client_enemy_behaviors.has(entity_id):
		var cached_behavior: Dictionary = _client_enemy_behaviors[entity_id]
		if int(cached_behavior.get("behavior_revision", -1)) > int(node.get("_network_behavior_revision")):
			_apply_client_enemy_behavior(node, cached_behavior)
	# 新建的敌人没有更可信的本地状态，必须用本包初始化；已存在的才受版本门控。
	if apply_dynamic or not established:
		node.apply_network_presentation(
			_packet_position(public_state),
			int(public_state.get("facing", 0)),
			bool(public_state.get("moving", false)),
			float(public_state.get("hp", node.current_hp)),
			int(public_state.get("visual_char_index", -1)),
			bool(public_state.get("dead", false)),
			bool(public_state.get("headshot", false)),
			snap and not established,
			int(public_state.get("element_state", -1))  # P0-B3
		)


func _remove_client_enemy(entity_id: int) -> void:
	if not _enemies.has(entity_id):
		return
	var entry: Dictionary = _enemies[entity_id]
	var node := _resolve_enemy_entry(entry)
	_enemies.erase(entity_id)
	if is_instance_valid(node):
		node.queue_free()


func _remove_player(peer_id: int) -> void:
	_remote_input_age.erase(peer_id)
	_last_logged_remote_input.erase(peer_id)
	_revive_attempts.erase(peer_id)
	_network_throwable_state.erase(peer_id)
	_weapon_transition_state.erase(peer_id)
	for key: Variant in _revive_attempts.keys().duplicate():
		if int((_revive_attempts[key] as Dictionary).get("target", 0)) == peer_id:
			_revive_attempts.erase(key)
	# 客户端在场景切换/丢失包期间绝不能因非完整快照销毁自己的预置实体。
	if not net.is_host and peer_id == int(net.my_peer_id):
		return
	if not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	# Host 释放断线玩家前，先清除所有敌人的目标引用，防止 Chase 状态读取失效实例。
	if net.is_host and is_instance_valid(node):
		for enemy_node: Node in get_tree().get_nodes_in_group("enemy"):
			if enemy_node.has_method("clear_target_if_matches"):
				enemy_node.clear_target_if_matches(node)
	_players.erase(peer_id)
	if is_instance_valid(node):
		node.queue_free()


# ---------------------------------------------------------------- Host-authoritative pickups

func _register_initial_host_pickups() -> void:
	_pickups.clear()
	_next_pickup_id = 1
	var candidates: Array[Node2D] = []
	_collect_network_pickups(MAP_SCENE_QUERY.get_map_root(get_tree()), candidates)
	candidates.sort_custom(func(a: Node2D, b: Node2D) -> bool: return str(a.get_path()) < str(b.get_path()))
	for pickup: Node2D in candidates:
		_register_host_pickup(pickup)
	print("[NetworkWorld] HOST_PICKUPS_REGISTERED count=%d" % _pickups.size())
	# 回归观测：列出注册明细（仅回归会话），便于定位掉落物同步类问题。
	if _is_net_test_session():
		for key: Variant in _pickups.keys():
			var node_p := _pickup_node(int(key))
			if not is_instance_valid(node_p):
				continue
			var w := node_p.get("weapon_data") as WeaponData
			var it := node_p.get("item") as ItemData
			print("[NetworkWorld] HOST_PICKUP_ENTRY id=%d kind=%s item=%s" % [
				int(key),
				"weapon" if w else ("throwable" if it and it.item_type == ItemData.ItemType.THROWABLE else ("healing" if it else "?")),
				w.item_id if w else (it.item_id if it else ""),
			])


## 是否回归会话（`--net-test*` 任一参数）。⚠ 不能用 `"--net-test" in args`：
## 参数是 `--net-test=client` 这种带值形式，精确匹配恒为 false。
func _is_net_test_session() -> bool:
	for argument: String in OS.get_cmdline_user_args():
		if argument.begins_with("--net-test"):
			return true
	return false
	# 回归确定性（09-22）：random_pickup 在 Client 侧已禁用本地随机刷，「投掷物拾取」
	# 用例不能再依赖安全屋随机表的运气（Host 可能这一局没 roll 出投掷物）→
	# 回归模式下由 Host 确保场上存在投掷物掉落物（生产路径生成 + 正常注册广播）。
	if "--net-test-throwable-pickup" in OS.get_cmdline_user_args():
		_ensure_auto_host_throwable_source()


func _ensure_auto_host_throwable_source() -> void:
	for value: Variant in _pickups.values():
		if not is_instance_valid(value):
			continue
		var pickup := value as Node2D
		if not is_instance_valid(pickup):
			continue
		var throwable := pickup.get("item") as ThrowableData
		if throwable:
			return
	var player := _find_preplaced_player()
	var origin := player.global_position if is_instance_valid(player) else Vector2.ZERO
	## 落点沿用原安全屋手雷位置的经验值（出生点 +260/-20，已被历史用例证明在同一
	## 可行走走廊内，Client 单轴走位可达）。
	_spawn_host_dropped_throwable(NETWORK_GRENADE, origin + Vector2(260.0, -20.0))
	print("[NetworkWorld] AUTO_THROWABLE_SOURCE_SPAWNED（回归夹具：Host 补投掷物源）")


func _collect_network_pickups(root: Node, out: Array[Node2D]) -> void:
	if not is_instance_valid(root):
		return
	if root is Node2D and root.has_method("configure_network_pickup"):
		var weapon := root.get("weapon_data") as WeaponData
		var item := root.get("item") as ItemData
		# D2 实测修复：治疗品（喷雾 HEALING/药品 SUPPORT）一并纳入联机同步，
		# 否则 Client 端要么看不见动态刷的治疗品、要么本地私拿（Host 无感知）。
		if weapon or (item and (item.item_type == ItemData.ItemType.THROWABLE
				or item.item_type == ItemData.ItemType.HEALING
				or item.item_type == ItemData.ItemType.SUPPORT)):
			out.append(root as Node2D)
	for child: Node in root.get_children():
		_collect_network_pickups(child, out)


## Host：收编运行期动态生成的掉落物（Director/ItemManager 投放的喷雾/药品/弹药堆）。
## `_register_initial_host_pickups` 只在世界初始化跑一次，动态投放物不注册就永远
## 不进快照 —— Client 看不见、拿不了（09-22 实测「Client 看不到投掷物/喷雾」家族）。
## 用 ground_pickup 组遍历（廉价），节流到每 0.5s 一次，有新登记才广播快照。
const UNTRACKED_PICKUP_SCAN_INTERVAL := 0.5
var _untracked_pickup_scan_accumulator: float = 0.0


func _register_untracked_host_pickups(delta: float) -> void:
	if not net.is_host:
		return
	_untracked_pickup_scan_accumulator += delta
	if _untracked_pickup_scan_accumulator < UNTRACKED_PICKUP_SCAN_INTERVAL:
		return
	_untracked_pickup_scan_accumulator = fmod(_untracked_pickup_scan_accumulator, UNTRACKED_PICKUP_SCAN_INTERVAL)
	var tracked_nodes: Dictionary = {}
	## ⚠ **必须先判有效性，再 `as Node`**（2026-10-10 主机端实测报错根因）：
	## `_pickups` 里可能残留已被 `queue_free` 的节点，对**已释放对象**做 `as Node`
	## 会抛 "Trying to cast a freed object" 并**中止整个物理帧**，堆栈落在本函数。
	## 顺手把悬垂条目就地清除，避免每帧反复踩同一个雷。
	for key: Variant in _pickups.keys():
		var value: Variant = _pickups[key]
		if not is_instance_valid(value):
			_pickups.erase(key)
			continue
		tracked_nodes[(value as Node).get_instance_id()] = true
	var registered_any := false
	## 同款防护：组遍历返回的数组可能含本帧待释放节点，**先用 Variant 接**再判有效性，
	## 否则类型化循环变量（`for node: Node in ...`）自己就会在赋值时抛同样的 cast 错误。
	for node_value: Variant in get_tree().get_nodes_in_group("ground_pickup"):
		if not is_instance_valid(node_value):
			continue
		var pickup := node_value as Node2D
		if not is_instance_valid(pickup) or pickup.is_queued_for_deletion() or tracked_nodes.has(pickup.get_instance_id()):
			continue
		if not pickup.has_method("configure_network_pickup"):
			continue
		_register_host_pickup(pickup)
		registered_any = true
	if registered_any:
		_send_pickup_snapshot_to_ready_clients()


func _register_host_pickup(pickup: Node2D) -> int:
	if not is_instance_valid(pickup):
		return 0
	for existing_id: Variant in _pickups.keys():
		if _pickups[existing_id] == pickup:
			return int(existing_id)
	var pickup_id: int = _next_pickup_id
	_next_pickup_id += 1
	pickup.call("configure_network_pickup", pickup_id, false)
	_pickups[pickup_id] = pickup
	return pickup_id


func _prepare_client_preplaced_pickups() -> void:
	_client_preplaced_pickups_by_path.clear()
	var scene := MAP_SCENE_QUERY.get_map_root(get_tree())
	var candidates: Array[Node2D] = []
	_collect_network_pickups(scene, candidates)
	for pickup: Node2D in candidates:
		var scene_path := str(scene.get_path_to(pickup)) if scene else ""
		if not scene_path.is_empty():
			_client_preplaced_pickups_by_path[scene_path] = pickup
		pickup.call("configure_network_pickup", 0, true)
		# 等 Host 的可靠快照分配稳定 ID，防止客户端在首帧走到预置物品旁时本地拾取。
		pickup.visible = false


func _build_pickup_snapshot() -> Array:
	# 先清理已释放条目（2026-09-23，Host 侧此前漏修）：`_pickups[id] as Node2D` 对已
	# 释放对象会抛 "Trying to cast a freed object" 并**静默中止整个函数**（返回 null）
	# → 该帧掉落物同步整体失效（客户端看不见/拿不了/物件错乱）。悬垂条目很常见：
	# GroundItemCap 淘汰、拾取物被外部 queue_free 都不会通知 NetworkWorld。
	# 客户端 _apply_client_pickup_snapshot 早已有同款清理，二者属同一「freed-cast 家族」。
	for stale_key: Variant in _pickups.keys():
		var stale_value: Variant = _pickups[stale_key]
		if not is_instance_valid(stale_value):
			_pickups.erase(stale_key)
	var packets: Array = []
	for value: Variant in _pickups.keys():
		var pickup_id: int = int(value)
		# ⚠ 取值必须先判 is_instance_valid 再 as Node2D（对已释放对象做 as 会抛错）
		var pickup_value: Variant = _pickups[pickup_id]
		var pickup: Node2D = (pickup_value as Node2D) if is_instance_valid(pickup_value) else null
		if not is_instance_valid(pickup):
			continue
		var weapon := pickup.get("weapon_data") as WeaponData
		var item := pickup.get("item") as ItemData
		# kind：weapon / throwable / healing（HEALING+SUPPORT 治疗品家族）/ key_item
		var pickup_kind := "weapon" if weapon else \
				"throwable" if item and item.item_type == ItemData.ItemType.THROWABLE else \
				"healing" if item and (item.item_type == ItemData.ItemType.HEALING
					or item.item_type == ItemData.ItemType.SUPPORT) else \
				"key_item" if item and item.item_type == ItemData.ItemType.KEY_ITEM else \
				"oil" if (pickup.get("is_oil_barrel") == true) else ""
		if pickup_kind.is_empty():
			continue
		var is_oil: bool = pickup_kind == "oil"
		var scene := MAP_SCENE_QUERY.get_map_root(get_tree())
		## -1 = 未携带（Client 侧同样按这个约定回退初始备弹）
		var reserve_ammo := int(pickup.get("pickup_reserve_ammo")) if weapon else -1
		var magazine_ammo := int(pickup.get("pickup_magazine_ammo")) if weapon else -1
		var char_idx := int(pickup.get("pickup_char_idx")) if weapon else \
				(int(pickup.get("char_index")) if is_oil else item.pickup_char_idx)
		var direction := int(pickup.get("pickup_direction")) if weapon else \
				(int(pickup.get("direction")) if is_oil else item.pickup_direction)
		var packet := {
			"pickup_id": pickup_id,
			"pickup_kind": pickup_kind,
			"scene_path": str(scene.get_path_to(pickup)) if scene else "",
			"position": pickup.global_position,
			"weapon_id": weapon.item_id if weapon else "",
			"item_id": item.item_id if item else "",
			"reserve_ammo": reserve_ammo,
			"magazine_ammo": magazine_ammo,
			"char_idx": char_idx,
			"direction": direction,
			"require_function_key": bool(pickup.get("require_function_key")),
			## 无限武器架（2026-11-26）：Client 重建镜像时要保留「取用后不消失」标志。
			"infinite": pickup.get("infinite") == true,
		}
		packets.append(packet)
	packets.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["pickup_id"]) < int(b["pickup_id"]))
	return packets


func request_pickup(pickup_id: int, claimed_position: Variant = null) -> void:
	if net.is_host:
		_try_host_pickup(int(net.my_peer_id), pickup_id, claimed_position)
	elif _initial_world_received:
		pickup_request.rpc_id(1, pickup_id, claimed_position)


@rpc("any_peer", "call_remote", "reliable")
func pickup_request(pickup_id: int, claimed_position: Variant = null) -> void:
	if not net.is_host:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender > 1:
		_try_host_pickup(sender, pickup_id, claimed_position)


## ── 油桶放下（2026-11-21）──
## Client → Host：Host 清持桶标志、在请求位置落地一个真实油桶，并走掉落物快照同步。
func request_oil_barrel_drop(position: Vector2) -> void:
	if _scene_transitioning or not is_instance_valid(net) or not net.is_online_session():
		return
	if net.is_host:
		_host_drop_oil_barrel(int(net.my_peer_id), position)
	elif _client_ready_to_send():
		oil_barrel_drop_request.rpc_id(1, position)


@rpc("any_peer", "call_remote", "reliable")
func oil_barrel_drop_request(position: Vector2) -> void:
	if not net.is_host or _scene_transitioning:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender > 1:
		_host_drop_oil_barrel(sender, position)


func _host_drop_oil_barrel(peer_id: int, position: Vector2) -> void:
	if _host_finale_actions_blocked():
		return
	if not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var state := entry.get("state") as PlayerState
	if state == null or not state.carried_oil_barrel:
		return
	var owner_player := _player_node(entry)
	if not is_instance_valid(owner_player):
		return
	# 正常放下与死亡掉落复用同一保库存/外观/地图父节点入口。
	owner_player.call("_apply_drop_local", position)
	_broadcast_reliable_world_snapshot()


## Host / 单机放下后由 Player 调用：确保新油桶进入掉落物表并立刻同步。
func register_oil_barrel_node(node: Node2D) -> void:
	if not is_instance_valid(node):
		return
	if net.is_host:
		_register_host_pickup(node)
		_send_pickup_snapshot_to_ready_clients()


# ---------------------------------------------------------------- 地图弹药补给（Host 权威事务）

func request_ammo_supply(node_path: NodePath, claimed_position: Variant = null) -> void:
	if _scene_transitioning or not is_instance_valid(net) or not net.is_online_session():
		return
	if net.is_host:
		_try_host_ammo_supply(int(net.my_peer_id), node_path, claimed_position)
	elif _client_ready_to_send():
		ammo_supply_request.rpc_id(1, node_path, claimed_position)


@rpc("any_peer", "call_remote", "reliable")
func ammo_supply_request(node_path: NodePath, claimed_position: Variant = null) -> void:
	if not net.is_host or _scene_transitioning:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender > 1 and _ready_client_peers.has(sender):
		_try_host_ammo_supply(sender, node_path, claimed_position)


## 路径必须指向本场景内真正的补给节点；玩家必须存活且在交互范围内。
## 备弹目标由 Host 的随身 WeaponData 决定，Client 不能传入数量或弹种。
func _try_host_ammo_supply(peer_id: int, node_path: NodePath, claimed_position: Variant = null) -> int:
	if _host_finale_actions_blocked():
		return 0
	if not net.is_host or _scene_transitioning or _wipe_active or not _players.has(peer_id):
		return 0
	if node_path.is_empty() or node_path.is_absolute() or ".." in String(node_path).split("/"):
		return 0
	var scene := MAP_SCENE_QUERY.get_map_root(get_tree())
	var supply := scene.get_node_or_null(node_path) as Node2D if scene else null
	if not is_instance_valid(supply) or not (supply.get_script() == AMMO_SUPPLY_SCRIPT) \
			or supply.is_queued_for_deletion() or not supply.is_visible_in_tree():
		return 0
	var entry: Dictionary = _players[peer_id]
	var player := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if not is_instance_valid(player) or state == null or state.current_hp <= 0.0 \
			or player.is_network_dead() or player.get("network_swallow_locked") == true:
		return 0
	_apply_lag_compensated_position(peer_id, player, claimed_position)
	if player.global_position.distance_to(supply.global_position) > float(supply.get("interact_range")) + 8.0:
		return 0
	var added: int = int(supply.call("refill_state", state))
	if added <= 0:
		return 0
	# 和拾取相同的可靠库存收敛；广播入口遵守就绪与切图静默门控。
	_send_pickup_snapshot_to_ready_clients()
	supply.call("play_refill_feedback")
	_send_to_ready_clients(&"ammo_supply_feedback", [node_path])
	print("[NetworkWorld] HOST_AMMO_SUPPLY peer=%d added=%d path=%s" % [peer_id, added, node_path])
	return added


# ---------------------------------------------------------------- 互动开关（Host 权威事务，2026-10-31）

## Client 按下功能键 → 提交翻转请求；不本地改状态。
func request_switch_toggle(node_path: NodePath) -> void:
	if _scene_transitioning or not is_instance_valid(net) or not net.is_online_session():
		return
	if net.is_host:
		_try_host_switch_toggle(int(net.my_peer_id), node_path)
	elif _client_ready_to_send():
		switch_toggle_request.rpc_id(1, node_path)


@rpc("any_peer", "call_remote", "reliable")
func switch_toggle_request(node_path: NodePath) -> void:
	if not net.is_host or _scene_transitioning:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender > 1 and _ready_client_peers.has(sender):
		_try_host_switch_toggle(sender, node_path)


## Host：校验「节点真是开关 + 玩家存活 + 在交互范围内」后执行翻转。
## 翻转走开关自己的 `set_on()`（内部会广播给客户端 + 处理联动），不在这里重写表现。
func _try_host_switch_toggle(peer_id: int, node_path: NodePath) -> bool:
	if _host_finale_actions_blocked():
		return false
	if not net.is_host or _scene_transitioning or _wipe_active or not _players.has(peer_id):
		return false
	if node_path.is_empty() or node_path.is_absolute() or ".." in String(node_path).split("/"):
		return false
	var scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	var node: Node = scene.get_node_or_null(node_path) if scene else null
	if not is_instance_valid(node) or node.get_script() != INTERACTIVE_SWITCH_SCRIPT:
		return false
	if not node.is_visible_in_tree():
		return false
	var entry: Dictionary = _players[peer_id]
	var player := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if not is_instance_valid(player) or state == null or state.current_hp <= 0.0 \
			or player.is_network_dead() or player.get("network_swallow_locked") == true:
		return false
	var reach: float = float(node.get("interact_range")) + 8.0
	if player.global_position.distance_to((node as Node2D).global_position) > reach:
		return false
	var value: bool = not bool(node.call("is_on"))
	node.call("set_on", value, true)
	print("[NetworkWorld] HOST_SWITCH peer=%d %s → %s" % [peer_id, str(node_path), str(value)])
	return true


## Host 广播（由开关的 `set_on()` 调用）。
func broadcast_switch_state(node_path: NodePath, value: bool, animate: bool) -> void:
	if not net.is_host or _scene_transitioning:
		return
	_send_to_ready_clients(&"switch_state", [node_path, value, animate])


## Client：应用 Host 的开关状态（幂等，不回声）。
@rpc("authority", "call_remote", "reliable")
func switch_state(node_path: NodePath, value: bool, animate: bool) -> void:
	if net.is_host or _scene_transitioning:
		return
	var scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	var node: Node = scene.get_node_or_null(node_path) if scene else null
	if is_instance_valid(node) and node.get_script() == INTERACTIVE_SWITCH_SCRIPT \
			and node.has_method("apply_network_state"):
		node.call("apply_network_state", value, animate)


@rpc("authority", "call_remote", "reliable")
func ammo_supply_feedback(node_path: NodePath) -> void:
	if net.is_host or _scene_transitioning:
		return
	var scene := MAP_SCENE_QUERY.get_map_root(get_tree())
	var supply := scene.get_node_or_null(node_path) if scene else null
	if is_instance_valid(supply) and supply.get_script() == AMMO_SUPPLY_SCRIPT:
		supply.call("play_refill_feedback")


# ---------------------------------------------------------------- 急救喷雾使用（Host 权威事务）

## 联机喷雾是**每个玩家独立的槽位**（自己捡自己用，2026-09-13 定稿）。Client 本地
## 不预测消耗：真实扣减必须由 Host 在自己的权威座位上执行一次，再经快照回灌客户端
## 副本 —— 否则出现 2026-09-24 用户实测的「客户端用了喷雾，账却动在主机那边」。
func request_healing_use() -> void:
	if net.is_host:
		# Host 本地玩家：PlayerState 本身就是权威域，player.gd 已直接结算，不能再走一遍。
		return
	if _initial_world_received:
		healing_use_request.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func healing_use_request() -> void:
	if not net.is_host:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender > 1:
		_try_host_use_healing(sender)


## Host：对 sender 的权威座位执行一次「使用急救喷雾」事务（**只用该玩家自己那一格**，
## 规则统一在 Players.consume_spray_for）。成功即回灌玩家快照，让喷雾计数与 HP
## 在同一帧内收敛。失败（自己没喷雾）静默返回，Client 侧不会白扣、也不会扣到队友头上。
func _try_host_use_healing(peer_id: int) -> void:
	if _host_finale_actions_blocked():
		return
	if not net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if not is_instance_valid(node) or not state:
		return
	## ★满血拒绝（2026-09-30 用户实测：满血还能用且扣数量）：与 player.gd::use_healing_item
	## 是同一道闸门 —— 那边拦本机操作，这里拦远程 Client 提交上来的请求。
	## ★「恢复全员」道具例外（2026-10-28）：自己满血但队里有人没满时仍允许。
	var candidate: ItemData = state.healing_item
	var party_wide: bool = candidate != null and candidate.restore_all_party and _any_seat_hurt()
	if float(node.get("current_hp")) >= float(node.get("max_hp")) and not party_wide:
		return
	var used: ItemData = Players.consume_spray_for(state)
	if not used:
		print("[NetworkWorld] HOST_HEALING_USE_REJECTED peer=%d（自己座位无喷雾）" % peer_id)
		return
	if node.has_method("apply_item_effects"):
		node.call("apply_item_effects", used)
	## ★使用表现回传（2026-11-04）：Host 代远程玩家结算时，`_play_item_use_feedback`
	## 只对「本机操控的玩家」生效 → Client 端此前**完全没有音效/闪光**。
	## 必须在下面的快照之前发（接收端要靠镜像座位上仍在的那一格解析 use_sound）。
	_announce_item_use(peer_id, used, "healing")
	# 看护被动与章节统计与单机同规则（player.gd 的同一对入口）。
	if node.has_method("apply_nursing_passive"):
		node.call("apply_nursing_passive", used)
	var chapter_stats: Node = get_node_or_null("/root/ChapterStats")
	if chapter_stats and chapter_stats.has_method("record_healing_item"):
		chapter_stats.record_healing_item(state.seat_index)
		## 成就「不行。绝对不行。」（联机路径，与 player.gd 单机路径同规则）
		ACHIEVEMENTS.on_heal_item(state.seat_index)
	_sync_state_from_node(peer_id, node, bool(entry.get("moving", false)), bool(entry.get("walking", false)))
	_send_pickup_snapshot_to_ready_clients()
	print("[NetworkWorld] HOST_HEALING_USE peer=%d item=%s left=%d hp=%.0f" % [
		peer_id, used.item_id, state.healing_item_count, node.current_hp])


# ---------------------------------------------------------------- 辅助品使用（Host 权威事务）

## 联机辅助品（鎮痛剤 / アドレナリン）与治疗品同模式：Client 只提交意图，
## Host 在权威 PlayerState 上扣减并结算效果，再经玩家快照把「辅助品已空」回灌。
## 2026-11-02 补齐 —— 此前根本没有这条链路，Client 按 4 完全没反应。
func request_support_use() -> void:
	if net.is_host:
		return
	if _initial_world_received:
		support_use_request.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func support_use_request() -> void:
	if not net.is_host:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender > 1:
		_try_host_use_support(sender)


## Host：对 sender 的权威座位执行一次「使用辅助品」。辅助品只有单槽（无数量），
## 用完即空；效果（鎮痛剤免伤 / アドレナリン攻击翻倍）由 apply_item_effects 写在
## **权威实体**上，伤害结算也发生在 Host，因此 Client 不需要各自再跑一份计时。
func _try_host_use_support(peer_id: int) -> void:
	if _host_finale_actions_blocked():
		return
	if not net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if not is_instance_valid(node) or not state:
		return
	if state.support_item == null:
		print("[NetworkWorld] HOST_SUPPORT_USE_REJECTED peer=%d（自己座位无辅助品）" % peer_id)
		return
	var used: ItemData = state.use_support_item()
	if not used:
		return
	if node.has_method("apply_item_effects"):
		node.call("apply_item_effects", used)
	## 使用表现回传（2026-11-04，同 _try_host_use_healing）：Host 端闸门会掐掉
	## 非本机玩家的表现，Client 按 4 用鎮痛剤/アドレナリン 时听不到使用音效。
	_announce_item_use(peer_id, used, "support")
	_sync_state_from_node(peer_id, node, bool(entry.get("moving", false)), bool(entry.get("walking", false)))
	## 辅助品槽已空：立刻可靠回灌，Client HUD 不必等最多 2 秒的周期重同步。
	_broadcast_reliable_world_snapshot()
	print("[NetworkWorld] HOST_SUPPORT_USE peer=%d item=%s" % [peer_id, used.item_id])


## 是否存在没满血的座位（「恢复全员」道具的满血闸门要用）。
func _any_seat_hurt() -> bool:
	for s: PlayerState in Players.seats:
		if s != null and s.current_hp < s.get_max_hp():
			return true
	return false


## 联机滞后补偿（09-22 实测）：客户端本地预测位置领先 Host 权威模拟约 速度×RTT
## （LAN 通常 <16px）。攻击/推击/拾取请求携带客户端当前坐标作为提示，Host 在
## 权威判定前把权威实体对齐过去 —— 否则范围/距离判定按「落后的权威坐标」计算，
## 表现为客户端眼看贴在怪身上却挥空、或贴着掉落物却拾取失败。
## 限幅防作弊；对齐方向与客户端显示一致（客户端本地位置本就在该处，看不到跳变）。
const LAG_COMPENSATION_MAX_DISTANCE := 32.0


func _apply_lag_compensated_position(peer_id: int, node: CharacterBody2D, claimed: Variant) -> void:
	if not net.is_host or not (claimed is Vector2) or not is_instance_valid(node):
		return
	var claimed_pos := claimed as Vector2
	var offset := claimed_pos - node.global_position
	var offset_length := offset.length()
	if offset_length <= 1.0:
		return
	if offset_length > LAG_COMPENSATION_MAX_DISTANCE:
		offset = offset / offset_length * LAG_COMPENSATION_MAX_DISTANCE
	var before := node.global_position
	node.apply_world_correction(offset)
	var entry: Dictionary = _players.get(peer_id, {})
	var state := entry.get("state") as PlayerState
	if state:
		state.position = node.global_position
	if _is_net_test_session():
		var applied := node.global_position - before
		print("[NetworkWorld] LAG_COMPENSATION peer=%d applied=(%.1f, %.1f) len=%.1f" % [peer_id, applied.x, applied.y, applied.length()])


func _try_host_pickup(peer_id: int, pickup_id: int, claimed_position: Variant = null) -> void:
	if _host_finale_actions_blocked():
		return
	if not net.is_host or not _players.has(peer_id) or not _pickups.has(pickup_id):
		return
	var pickup_value: Variant = _pickups[pickup_id]
	var pickup: Node2D = (pickup_value as Node2D) if is_instance_valid(pickup_value) else null
	var entry: Dictionary = _players[peer_id]
	var player := _player_node(entry)
	var state := entry.get("state") as PlayerState
	# 滞后补偿：拾取距离按权威坐标校验，先对齐客户端自报位置（客户端贴住掉落物
	# 却因权威坐标落后而失败是实测高频问题）。
	_apply_lag_compensated_position(peer_id, player, claimed_position)
	var weapon := pickup.get("weapon_data") as WeaponData if is_instance_valid(pickup) else null
	var throwable := pickup.get("item") as ThrowableData if is_instance_valid(pickup) else null
	var healing := pickup.get("item") as ItemData if is_instance_valid(pickup) else null
	var is_healing_pickup: bool = healing != null and (healing.item_type == ItemData.ItemType.HEALING
		or healing.item_type == ItemData.ItemType.SUPPORT)
	## 油桶（2026-11-21）：不是 ItemData，靠脚本字段识别
	var oil_barrel: bool = (pickup.get("is_oil_barrel") == true) if is_instance_valid(pickup) else false
	## 关键道具（2026-11-28）：ItemData.ItemType.KEY_ITEM，走 Host 权威拾取事务。
	var is_key_item: bool = healing != null and healing.item_type == ItemData.ItemType.KEY_ITEM
	if not is_instance_valid(pickup) or not is_instance_valid(player) or not state \
			or (not weapon and not throwable and not is_healing_pickup and not oil_barrel
				and not is_key_item):
		return
	if player.global_position.distance_to(pickup.global_position) > 40.0:
		return
	## 拾取音效的定位点（2026-11-04）：拾取物随后会被 queue_free，先把坐标留好。
	var pickup_position: Vector2 = pickup.global_position
	## ★地图预摆补给点（2026-10-12）：Host 权威提交时标记该点已消耗（走 quest_flags 广播
	## → 两端持久化，防死亡重载/读档复活）。动态掉落（敌人掉落/玩家丢弃）无此 key，跳过。
	var map_key: String = str(pickup.get("map_source_key"))
	## 油桶拾取（2026-11-21）：Host 权威置持桶标志 → 移除地面物 → 广播表现与快照。
	if oil_barrel:
		if state.carried_oil_barrel:
			return
		state.carried_oil_barrel = true
		_weapon_transition_state.erase(peer_id)
		_combat_busy_until_msec.erase(peer_id)
		_host_melee_combo_window.erase(peer_id)
		_network_throwable_state[peer_id] = {"held": false, "aiming": false, "range": THROW_RANGE_DEFAULT}
		_apply_host_throwable_presentation(peer_id)
		if player.has_method("apply_oil_barrel_carry"):
			player.call("apply_oil_barrel_carry", true)
		_pickups.erase(pickup_id)
		if pickup.has_method("disable_network_pickup"):
			pickup.call("disable_network_pickup")
		pickup.queue_free()
		if not map_key.is_empty():
			Global.mark_map_pickup_consumed(map_key)
		var oil_sfx: AudioStream = pickup.get("pickup_sound") as AudioStream
		if oil_sfx != null:
			Global.play_sfx_managed(oil_sfx, MAP_SCENE_QUERY.get_map_root(get_tree()))
		_send_pickup_snapshot_to_ready_clients()
		_broadcast_reliable_world_snapshot()
		print("[NetworkWorld] HOST_PICKUP peer=%d pickup=%d oil_barrel" % [peer_id, pickup_id])
		return
	## 关键道具（2026-11-28）：Host 权威入包 + 设 pickup_flag + 移除节点 + 快照。
	if is_key_item:
		state.add_item(healing.duplicate())
		var key_flag: String = str(pickup.get("pickup_flag"))
		if not key_flag.is_empty():
			Global.request_quest_flag(key_flag, true)
		var key_sfx: AudioStream = pickup.get("pickup_sound") as AudioStream
		_pickups.erase(pickup_id)
		## 头顶飘字 / 屏幕提示在节点移除前调用（位置与 item 都还在）。
		if pickup.has_method("_show_feedback"):
			pickup.call("_show_feedback")
		if pickup.has_method("disable_network_pickup"):
			pickup.call("disable_network_pickup")
		pickup.queue_free()
		if key_sfx != null:
			Global.play_sfx_managed(key_sfx, MAP_SCENE_QUERY.get_map_root(get_tree()))
		_announce_pickup_sfx(pickup_id, pickup_position)
		_send_pickup_snapshot_to_ready_clients()
		## 背包（key_items）走可靠世界快照立即回灌，Client 不用等周期同步。
		_broadcast_reliable_world_snapshot()
		print("[NetworkWorld] HOST_PICKUP peer=%d pickup=%d key_item=%s" % [peer_id, pickup_id, healing.item_id])
		return
	if is_healing_pickup:
		# D2 实测修复：治疗品（喷雾/药品）Host 权威拾取事务。复用 healing_pickup
		# 的 _do_pickup（**自己座位**持有/上限判定都在其中；2026-09-24 用户定稿取消
		# 「满了转投队友」，自己满 = 留在地上），失败不回执 —— Client 走 500ms
		# 超时自愈重发。
		pickup.set("_player_ref", player)
		if not pickup.call("_do_pickup"):
			return
		_pickups.erase(pickup_id)
		# 先收编替换时落地的辅助品，再发可靠快照；Client无需等0.5秒扫描。
		_register_untracked_host_pickups(UNTRACKED_PICKUP_SCAN_INTERVAL)
		## 拾取音：Host 侧已由 `_do_pickup` 播过（healing_pickup 内部同一个入口），
		## 这里只补广播给 Client（2026-11-04）。
		_announce_pickup_sfx(pickup_id, pickup_position)
		# 拾取即用也有使用表现：Host的apply_item_effects不会替Client播闪光/音效。
		# 必须先于可靠库存快照，仅补给拾取者，不能再次结算道具效果。
		if healing.use_on_pickup:
			_announce_item_use(peer_id, healing, "healing" if NETWORK_HEALINGS.has(healing.item_id) else "support")
		_send_pickup_snapshot_to_ready_clients()
		## 消耗品库存不在高频热包里 → 立刻补一次可靠世界快照，Client HUD 的
		## 「治疗品 / 辅助品」提示不用等最多 2 秒的周期重同步。
		_broadcast_reliable_world_snapshot()
		print("[NetworkWorld] HOST_PICKUP peer=%d pickup=%d healing=%s" % [peer_id, pickup_id, healing.item_id])
		return
	if throwable:
		var old_throwable: ThrowableData = state.throwable
		if old_throwable == throwable and state.throwable_count > 0:
			# 同类投掷物 → 叠数累加，不掉落旧的
			state.throwable_count += 1
		else:
			if old_throwable:
				## 落点推远（2026-09-23）：与武器掉落同规则，避免旧投掷物刚脱手被自己捡回。
				## anchor=玩家坐标（2026-11-02）：贴墙替换不再把旧投掷物丢进墙里/墙另一侧。
				_spawn_host_dropped_throwable(old_throwable,
					PICKUP_SCRIPT.drop_landing_position(player), player.global_position)
			state.throwable = throwable
			state.throwable_count = 1
		_network_throwable_state[peer_id] = {"held": false, "aiming": false, "range": THROW_RANGE_DEFAULT}
		_apply_host_throwable_presentation(peer_id)
		_pickups.erase(pickup_id)
		pickup.call("disable_network_pickup") if pickup.has_method("disable_network_pickup") else pickup.hide()
		pickup.queue_free()
		if not map_key.is_empty():
			Global.mark_map_pickup_consumed(map_key)
		## 拾取音（2026-11-04）：武器/投掷物走 Host 权威事务时此前**两端都没有声音**
		## （单机的 pickup_sound 只在 weapon_pickup/healing_pickup 的 _do_pickup 里播）。
		_play_pickup_sfx(throwable, pickup_position)
		_announce_pickup_sfx(pickup_id, pickup_position)
		_send_pickup_snapshot_to_ready_clients()
		## 投掷物数量（×N）同理立刻回灌，避免 HUD 短暂显示旧数量。
		_broadcast_reliable_world_snapshot()
		print("[NetworkWorld] HOST_PICKUP peer=%d pickup=%d throwable=%s" % [peer_id, pickup_id, throwable.item_id])
		return
	if state.character and state.character.weapon_locked:
		## ★武器锁定（2026-11-17）：专属武器角色（哆啦A梦）拒绝一切武器拾取/替换。
		## Client 侧 `weapon_pickup._player_can_use()` 已经不出提示，这里是权威兜底
		## （防止伪造的 pickup_request）。
		return
	if state.character and not state.character.can_use_weapon(weapon):
		return
	## ★2026-11-03 用户实测「联机里替换武器还是按主/副武器默认槽走」：
	## 旧实现用 `weapon.get_slot_key()`（只看武器自身的主/副属性）→ 玩家举着第 1 格、
	## 地上是把"副武器类"的枪时，被替换的却是第 2 格。
	## 与单机 `weapon_pickup._do_pickup` 统一走 `PlayerState.resolve_weapon_slot()`：
	## 默认槽空就放默认槽；两槽都满时替换**当前举着的那一格**。
	## 2026-11-26：原作「無限固定武器」架 —— Host 拾取成功后保留该掉落物。
	var infinite_rack: bool = bool(pickup.get("infinite"))
	var slot: String = state.resolve_weapon_slot(weapon)
	var old: WeaponData = state.get_equipped_weapon(slot)
	## 无限架：已经装备同一把（按 item_id 判定）时只补满弹夹，不替换、不掉旧枪，
	## 否则玩家每按一次 D 就在脚下刷出一把同名枪。
	if infinite_rack and old != null and not weapon.item_id.is_empty() \
			and old.item_id == weapon.item_id:
		if weapon.is_ranged and weapon.magazine_capacity > 0:
			state.set_magazine_ammo(weapon.item_id, weapon.magazine_capacity)
		_play_pickup_sfx(weapon, pickup_position)
		_announce_pickup_sfx(pickup_id, pickup_position)
		_send_pickup_snapshot_to_ready_clients()
		print("[NetworkWorld] HOST_PICKUP peer=%d pickup=%d infinite_same=%s" % [peer_id, pickup_id, weapon.item_id])
		return
	if old:
		_spawn_host_dropped_weapon(old, player, state)
	## 与单机同一入口（收集解锁 mark_acquired、旧枪入 inventory 等副作用都在里面）。
	state.equip_weapon_in_slot(weapon, slot)
	if weapon.is_ranged:
		var mag: int = int(pickup.get("pickup_magazine_ammo"))
		state.set_magazine_ammo(weapon.item_id, clampi(weapon.magazine_capacity if mag < 0 else mag, 0, weapon.magazine_capacity))
		# 备弹：约定 **-1 = 未携带**（回退武器数据的 initial_reserve_ammo）、**0 = 确实没有备弹**。
		# ⚠ 2026-10-02 起判据从 `> 0` 改为 `>= 0`：旧判据把"0 备弹"当成"未设置" →
		# 把备弹打光的枪丢出去再捡回来，备弹会凭空回满（用户实测）。
		# 预摆/新生成的掉落物不带该字段时拿到的是 -1 → 仍然正确回退初始备弹。
		var pickup_reserve: int = int(pickup.get("pickup_reserve_ammo"))
		var reserve_to_give: int = pickup_reserve if pickup_reserve >= 0 else weapon.initial_reserve_ammo
		## 无限架：身上已有该弹药时不再叠加（同单机 weapon_pickup._do_pickup）。
		if infinite_rack and reserve_to_give > 0 and not weapon.ammo_item_id.is_empty() \
				and state.count_ammo_item(weapon.ammo_item_id) > 0:
			reserve_to_give = 0
		_add_host_reserve_ammo(state, weapon, reserve_to_give)
	## ★2026-10-03：统一走 `rebind_weapon_after_equip()`，与单机 weapon_pickup 同一入口。
	## 旧实现条件为 `active_weapon_slot == slot and is_weapon_mode_active()`，语义偏窄：
	## 玩家举着**副武器**时拾起一把**主武器**替换，主槽换了但实体仍持副武器快照 ——
	## 与单机同样会错位（用户实测「举着武器时换枪，行走图对不上」）。
	if state.active_weapon_slot == slot and player.is_weapon_mode_active():
		player.rebind_weapon_after_equip(weapon)
	if not infinite_rack:
		_pickups.erase(pickup_id)
		pickup.call("disable_network_pickup") if pickup.has_method("disable_network_pickup") else pickup.hide()
		pickup.queue_free()
		## ★地图预摆武器补给点：Host 权威提交时标记已消耗（同上，防重载复活）。
		if not map_key.is_empty():
			Global.mark_map_pickup_consumed(map_key)
	## 拾取音（2026-11-04）：同投掷物分支 —— 单机在 weapon_pickup._do_pickup 里播，
	## 联机走本权威事务，此前 Host 与 Client 都没有声音。
	_play_pickup_sfx(weapon, pickup_position)
	_announce_pickup_sfx(pickup_id, pickup_position)
	# 拾取是一个不可拆分的权威事务：装备/弹匣变化与地面掉落物变化必须在同一条可靠 RPC 中抵达 Client。
	_send_pickup_snapshot_to_ready_clients()
	print("[NetworkWorld] HOST_PICKUP peer=%d pickup=%d weapon=%s" % [peer_id, pickup_id, weapon.item_id])


## ── 拾取音效（2026-11-04 补齐）──
##
## 【为什么需要】联机拾取是 Host 权威事务：Client 只提交 `pickup_request`，本地不跑
## `weapon_pickup._do_pickup` / `healing_pickup._do_pickup`，那条路径里的
## `Global.play_pickup_sfx()` 自然不会执行；Host 侧的 `_try_host_pickup` 又是手写的
## 事务（只有治疗品借道 `_do_pickup` 才响）→ 结果：
##   · 武器 / 投掷物：Host 与 Client **两端都没有**拾取音；
##   · 治疗品：只有 Host 响，真正捡东西的 Client 听不到。
##
## 【资源不过网】Host 直接读拾取物上的 `weapon_data` / `item`；Client 收到 pickup_id 后
## 读**自己那份同 id 的拾取物**（掉落物快照先于本 RPC 建立），两端用同一份 .tres。
func _play_pickup_sfx(item: ItemData, position: Vector2) -> void:
	var stream: AudioStream = null
	var pitch: float = 1.0
	if item != null:
		stream = item.pickup_sound
		pitch = maxf(item.pickup_sound_pitch, 0.01)
	if stream == null and not Global.default_pickup_sfx_path.is_empty():
		stream = load(Global.default_pickup_sfx_path) as AudioStream
	if stream == null:
		return
	var scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	if scene == null:
		return
	## 世界坐标定位（同 2026-10-20 口径）：远端队友的拾取音随距离衰减，声源=掉落点。
	Global.play_sfx_managed(stream, scene, true, pitch, position)


## Host：把本次拾取音广播给所有 Client（必须在拾取物快照之前发 —— 接收端要靠
## `_pickups[pickup_id]` 解析音效资源）。
func _announce_pickup_sfx(pickup_id: int, position: Vector2) -> void:
	_send_to_ready_clients(&"pickup_sfx_presentation", [pickup_id, position])


## Client：拾取音（拾取者本人与队友都听得到，按掉落点做距离衰减）。
@rpc("authority", "call_remote", "reliable")
func pickup_sfx_presentation(pickup_id: int, position: Vector2) -> void:
	if net.is_host or _scene_transitioning:
		return
	## `_pickups` 里可能留着已释放对象 —— 先 is_instance_valid 再 as（同 _build_pickup_snapshot）。
	var pickup_value: Variant = _pickups.get(pickup_id)
	var pickup: Node2D = (pickup_value as Node2D) if is_instance_valid(pickup_value) else null
	var item: ItemData = null
	if is_instance_valid(pickup):
		item = pickup.get("weapon_data") as WeaponData
		if item == null:
			item = pickup.get("item") as ItemData
	_play_pickup_sfx(item, position)
	print("[NetworkWorld] CLIENT_PICKUP_SFX pickup=%d item=%s" % [
		pickup_id, item.item_id if item != null else "default"])


func _spawn_host_dropped_weapon(weapon: WeaponData, player: Node2D, state: PlayerState) -> void:
	var pickup := PICKUP_SCENE.instantiate() as Node2D
	if not is_instance_valid(pickup):
		return
	# 地面显示参数统一走 WeaponData（2026-09-13 约定，与 item_manager/Client 重建同款）：
	# 旧实现手动只设 texture/char_idx/direction，pickup_animated / step_frames /
	# step_duration 留默认 → 掉落物踏步动画与武器数据配置不一致（2026-09-22 实测）。
	PICKUP_SCRIPT.apply_weapon_ground_display(pickup, weapon)
	if weapon.is_ranged:
		pickup.set("pickup_magazine_ammo", state.get_magazine_ammo(weapon.item_id))
		state.weapon_magazines.erase(weapon.item_id)
		## ★无条件写入（含 0）：`pickup_reserve_ammo` 约定 **-1 = 未携带**、0 = 确实没有备弹。
		## 与单机 `weapon_pickup.drop_weapon_for_player` 同一规则（2026-10-02 用户实测"捡回回满"）。
		var reserve: int = state.count_ammo_item(weapon.ammo_item_id)
		pickup.set("pickup_reserve_ammo", reserve)
		if reserve > 0:
			state.consume_ammo_item(weapon.ammo_item_id, reserve)
	var parent := MAP_SCENE_QUERY.get_map_root(get_tree()).find_child("GroundLayer", true, false)
	(parent if parent else MAP_SCENE_QUERY.get_map_root(get_tree())).add_child(pickup)
	## 落点：先沿玩家朝向推远（2026-09-23 用户：丢下的离玩家远一些，且拾取范围 24→16，
	## 落点须在拾取范围外，否则刚脱手就被自己的自动拾取捡回），再做
	## ≥24px 的掉落物间距避让（2026-09-16 反馈②）。必须在 add_child（=入组）之后算，
	## 否则看不到刚掉下的那一件。
	## ★2026-11-02：anchor = 玩家坐标 —— 围绕玩家搜 + 视线判定，贴墙换枪不再跨墙落地。
	pickup.global_position = PICKUP_SCRIPT.find_free_drop_position(
		get_tree(), PICKUP_SCRIPT.drop_landing_position(player),
		PICKUP_SCRIPT.DROP_MIN_GAP, Callable(), player.global_position)
	_register_host_pickup(pickup)


func _spawn_host_dropped_throwable(throwable: ThrowableData, position: Vector2,
		anchor: Variant = null) -> void:
	if not throwable:
		return
	var pickup := HEALING_PICKUP_SCENE.instantiate() as Node2D
	if not is_instance_valid(pickup):
		return
	pickup.set("item", throwable)
	var parent := MAP_SCENE_QUERY.get_map_root(get_tree()).find_child("GroundLayer", true, false)
	(parent if parent else MAP_SCENE_QUERY.get_map_root(get_tree())).add_child(pickup)
	## ★2026-11-02：与武器掉落同规则 —— 必须过避墙/视线判定（旧实现直接落在
	## `drop_landing_position`，贴墙替换投掷物时旧投掷物会掉进墙里/墙另一侧）。
	pickup.global_position = PICKUP_SCRIPT.find_free_drop_position(
		get_tree(), position, PICKUP_SCRIPT.DROP_MIN_GAP, Callable(), anchor)
	_register_host_pickup(pickup)


# ---------------------------------------------------------------- 玩家主动丢弃全部武器（2026-09-16 用户需求）

## 本地发起「丢弃全部武器」（E 键）。单机不走这里（player.gd 本地直接丢）。
## Host → 直接结算；Client → 提交意图，等 Host 权威事务 + 掉落物快照。
func request_drop_all() -> void:
	if not net.is_online_session():
		return
	if net.is_host:
		_try_host_drop_all(int(net.my_peer_id))
	elif _client_ready_to_send():
		drop_all_request.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func drop_all_request() -> void:
	if not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _players.has(sender):
		return
	_try_host_drop_all(sender)


## Host 权威：把该玩家两个武器槽的武器全部丢到地上（弹夹/备弹一并转移），
## 清空槽位后广播「状态 + 掉落物」快照 —— 与拾取事务同款不可拆分提交。
func _try_host_drop_all(peer_id: int) -> void:
	if _host_finale_actions_blocked():
		return
	if not net.is_host or not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	var player := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if not is_instance_valid(player) or not state or player.current_hp <= 0.0:
		return
	if _is_host_combat_busy(peer_id) or _is_host_throwable_held(peer_id):
		return
	## ★武器锁定（2026-11-17）：专属武器角色（哆啦A梦）的武器不可丢出。
	## 必须在**Host 权威侧**拦：Client 只提交意图，真正的掉落实体由这里生成。
	if state.character != null and state.character.weapon_locked:
		print("[NetworkWorld] HOST_DROP_ALL 被武器锁定拒绝 peer=%d character=%s" % [
			peer_id, state.get_character_name()])
		return
	var dropped: int = 0
	for slot: String in ["primary", "secondary"]:
		var wd: WeaponData = state.get_equipped_weapon(slot)
		if wd == null:
			continue
		_spawn_host_dropped_weapon(wd, player, state)
		state.unequip_slot(slot)
		_combat_busy_until_msec[peer_id] = Time.get_ticks_msec() + 200
		dropped += 1
	if dropped == 0:
		return
	## 手里空了 → 收起武器模式（表现层交给客户端 PlayerPistolState 的 _wd==null → Idle 自愈）
	if player.is_weapon_mode_active() and player.has_method("exit_weapon_mode"):
		player.exit_weapon_mode()
	_send_pickup_snapshot_to_ready_clients()
	print("[NetworkWorld] HOST_DROP_ALL peer=%d dropped=%d" % [peer_id, dropped])


func _add_host_reserve_ammo(state: PlayerState, weapon: WeaponData, amount: int) -> void:
	if amount <= 0 or weapon.ammo_item_id.is_empty():
		return
	var resource: ItemData = _find_ammo_resource_for_weapon(state, weapon.ammo_item_id)
	if not resource:
		return
	for index: int in range(amount):
		state.add_item(resource.duplicate())


func _find_ammo_resource_for_weapon(state: PlayerState, ammo_item_id: String) -> ItemData:
	var path := "res://object/item_%s_ammo.tres" % ammo_item_id.trim_prefix("ammo_")
	if ResourceLoader.exists(path):
		var resource := load(path)
		if resource is ItemData:
			return resource as ItemData
	for item: Resource in state.inventory:
		if item is ItemData and (item as ItemData).item_id == ammo_item_id:
			return item as ItemData
	return null


## 拾取 / 补给事件后立即补发一次可靠状态。
## 与热包共用同一版本号：拾取包晚到时不能把角色拉回事件发生前的位置。
func _send_pickup_snapshot_to_ready_clients() -> void:
	if not net.is_host or _scene_transitioning:
		return
	_snapshot_epoch += 1
	_send_to_ready_clients(&"pickup_snapshot",
		[_snapshot_epoch, _build_snapshot(), _build_pickup_snapshot()])


@rpc("authority", "call_remote", "reliable")
func pickup_snapshot(snapshot_epoch: int, player_states: Array, pickup_states: Array) -> void:
	if net.is_host or _scene_transitioning:
		return
	# 与 Host 的 _try_host_pickup() 同包发送，先收敛装备/弹匣，再更新掉落物。
	# 库存/装备字段不受动态版本门控；位置与血量只接受不旧于当前实体的版本。
	var player_ok: bool = _accept_dynamic_epoch(snapshot_epoch, &"player")
	var pickup_ok: bool = _accept_dynamic_epoch(snapshot_epoch, &"pickup")
	_apply_client_snapshot(player_states, false, player_ok)
	if pickup_ok:
		_apply_client_pickup_snapshot(pickup_states)


## 已被认领的镜像节点（instance_id → pickup_id）。
## ★ 联机不变量：一个节点只能被一个 pickup_id 认领 —— 否则后写的 id 会覆盖前者
## 的内容（实测：手雷被喷雾覆盖、霰弹被手枪覆盖，客户端再也找不到投掷物源）。
func _claimed_pickup_nodes() -> Dictionary:
	var claimed: Dictionary = {}
	for key: Variant in _pickups.keys():
		var value: Variant = _pickups[key]
		if is_instance_valid(value):
			claimed[(value as Node).get_instance_id()] = int(key)
	return claimed


## 候选节点若已被**别的** id 认领则作废（返回 null，调用方转而新建自己的镜像）。
func _reject_claimed(candidate: Node2D, pickup_id: int, claimed: Dictionary) -> Node2D:
	if not is_instance_valid(candidate):
		return null
	var owner_id: int = int(claimed.get(candidate.get_instance_id(), 0))
	if owner_id != 0 and owner_id != pickup_id:
		return null
	return candidate


func _apply_client_pickup_snapshot(states: Array) -> void:
	# 先清理已释放条目（09-22 实测）：_pickups 里的 queue_free 节点若残留，
	# `_pickups.get(id) as Node2D` 会抛 "Trying to cast a freed object" 并**静默
	# 中止整个应用函数** —— Client 端所有掉落物同步随之失效（表现为看不见/
	# 拿不了/多出幽灵物件）。
	for stale_key: Variant in _pickups.keys():
		if not is_instance_valid(_pickups[stale_key]):
			_pickups.erase(stale_key)
	var claimed: Dictionary = _claimed_pickup_nodes()
	var seen: Dictionary = {}
	for packet_value: Variant in states:
		if not packet_value is Dictionary:
			continue
		var packet := packet_value as Dictionary
		var pickup_id: int = int(packet.get("pickup_id", 0))
		if pickup_id <= 0:
			continue
		var pickup_kind := str(packet.get("pickup_kind", "weapon"))
		var is_oil: bool = pickup_kind == "oil"
		# 先解析固定白名单，再认领/创建节点。未知资源不得留下模板默认武器幽灵。
		var weapon: WeaponData = null
		var ground_item: ItemData = null
		match pickup_kind:
			"weapon":
				weapon = _get_network_weapon_data_by_id(str(packet.get("weapon_id", "")))
			"throwable":
				ground_item = _get_network_throwable_data_by_id(str(packet.get("item_id", "")))
			"healing":
				# 线上旧协议把 HEALING/SUPPORT 都编码为 healing，必须联合查受信任表。
				ground_item = Whitelist.ground_item_by_id(str(packet.get("item_id", "")))
			"key_item":
				ground_item = Whitelist.key_item_by_id(str(packet.get("item_id", "")))
		if weapon == null and ground_item == null and not is_oil:
			continue
		seen[pickup_id] = true
		# ⚠ 取值必须先判 is_instance_valid 再 as Node2D（对已释放对象做 as 会抛错）。
		var pickup_value: Variant = _pickups.get(pickup_id)
		var pickup: Node2D = (pickup_value as Node2D) if is_instance_valid(pickup_value) else null
		var scene_path := str(packet.get("scene_path", ""))
		if not is_instance_valid(pickup):
			# 首选客户端启动时缓存的预置节点。直接按路径查找不足以保证清理时
			# 能识别旧节点，特别是在掉落物被重挂父节点或动态替换之后。
			var preplaced_value: Variant = _client_preplaced_pickups_by_path.get(scene_path)
			pickup = (preplaced_value as Node2D) if is_instance_valid(preplaced_value) else null
			pickup = _reject_claimed(pickup, pickup_id, claimed)
			if not is_instance_valid(pickup) and not scene_path.is_empty():
				pickup = MAP_SCENE_QUERY.get_map_root(get_tree()).get_node_or_null(NodePath(scene_path)) as Node2D
				pickup = _reject_claimed(pickup, pickup_id, claimed)
			if not is_instance_valid(pickup):
				# ★ 场景类型必须按「是不是武器」分派（2026-09-23 实测修复）：此前只判 "throwable"，
				# 于是 kind=="healing"（急救喷雾/药丸）也落到 WeaponPickup 上 ——
				# `set("item", …)` 被静默忽略（WeaponPickup 没有 item 属性）、weapon_data 为空 →
				# 用武器默认贴图与默认踏步帧 (012) 渲染（看着就是"武器掉落物"），且随后
				# `configure_network_pickup(id, true)` 把它标成武器 → **客户端拾取判定失败**。
				# healing_pickup.tscn 才是 ItemData 家族（含 THROWABLE + HEALING/SUPPORT）的通用载体。
				var mirror_scene: PackedScene = OIL_BARREL_SCENE if is_oil else \
						(KEY_ITEM_PICKUP_SCENE if pickup_kind == "key_item" else \
						(PICKUP_SCENE if pickup_kind == "weapon" else HEALING_PICKUP_SCENE))
				pickup = mirror_scene.instantiate() as Node2D
				# ★ 必须改成唯一名（2026-09-23 审计实测）：镜像若沿用场景根名（WeaponPickup /
				# HealingPickup）直接挂进 GroundLayer，就会**占用与地图节点相同的 scene_path
				# 命名空间** —— 随后另一个 pickup_id 的包带着真正的地图路径（如
				# "GroundLayer/WeaponPickup"）过来时，get_node_or_null 命中的是**先建的那个
				# 镜像**，于是两个 id 指向同一节点、后写者覆盖前者（实测：id9 的手雷被 id12
				# 的喷雾覆盖 → 客户端找不到投掷物源；id1 的霰弹被 id13 的手枪覆盖）。
				pickup.name = "NetPickup%d" % pickup_id
				# Runtime oil barrels have no exported texture; restore the map appearance before ready.
				if is_oil and pickup.has_method("apply_shared_appearance"):
					pickup.call("apply_shared_appearance")
				# 镜像节点生命周期归 NetworkWorld 所有：必须在 add_child **之前**置位 ——
				# weapon_pickup/healing_pickup._ready() 据此跳过 GroundItemCap.register()。
				# 否则客户端会按本地「地面物上限 8」淘汰镜像节点（queue_free 且不通知这里）
				# → _pickups[id] 悬垂 → 下个可靠快照按同一 id 重建 → 再淘汰 …… 形成
				# 2 秒周期的「消失↔重建」无限轮转。★Host 才是地面物集合的唯一真源。
				pickup.set("cap_exempt", true)
				var parent := MAP_SCENE_QUERY.get_map_root(get_tree()).find_child("GroundLayer", true, false)
				(parent if parent else MAP_SCENE_QUERY.get_map_root(get_tree())).add_child(pickup)
			_pickups[pickup_id] = pickup
		claimed[pickup.get_instance_id()] = pickup_id
		if is_oil:
			## 油桶：无 ItemData/WeaponData，只回填外观索引；贴图由地图节点的导出字段决定
			pickup.set("weapon_data", null)
			pickup.set("item", null)
			pickup.set("char_index", int(packet.get("char_idx", 0)))
			pickup.set("direction", int(packet.get("direction", 0)))
		elif ground_item != null:
			pickup.set("weapon_data", null)
			pickup.set("item", ground_item)
			## 关键道具镜像用自身的 walk_texture（不像 healing_pickup 从 item 读）：
			## 不补的话 Client 的镜像精灵是空的（2026-11-28）。
			if pickup_kind == "key_item":
				pickup.set("walk_texture", ground_item.pickup_texture)
				pickup.set("char_index", int(packet.get("char_idx", ground_item.pickup_char_idx)))
				pickup.set("direction", int(packet.get("direction", ground_item.pickup_direction)))
		else:
			pickup.set("item", null)
			# 地面显示参数统一走 WeaponData（与 Host 生成侧同款，2026-09-13 约定）：
			# 旧实现只设 texture/char_idx/direction，pickup_animated / step_frames /
			# step_duration 留默认 → Client 踏步动画与武器数据配置不一致。
			PICKUP_SCRIPT.apply_weapon_ground_display(pickup, weapon)
			## 两个字段约定一致：**-1 = 未携带**（拣取时回退武器数据的初始值），0 = 确实是 0。
			pickup.set("pickup_reserve_ammo", int(packet.get("reserve_ammo", -1)))
			pickup.set("pickup_magazine_ammo", int(packet.get("magazine_ammo", -1)))
		pickup.set("require_function_key", bool(packet.get("require_function_key", false)))
		## 无限武器架（2026-11-26）：保留「取用后不消失」表现；Client 只按快照保留节点。
		if bool(packet.get("infinite", false)):
			pickup.set("infinite", true)
		pickup.global_position = _packet_position(packet)
		pickup.call("_refresh_sprite")
		# 武器拾取由 WeaponPickup 的客户端交互逻辑处理；投掷物与治疗品必须允许本地
		# 节点向 Host 提交拾取请求。最终距离、物品和替换均仍由 _try_host_pickup() 权威校验。
		pickup.call("configure_network_pickup", pickup_id, pickup_kind == "weapon")
		pickup.visible = true
		pickup.call("reset_network_pickup_request")
	for old_id: Variant in _pickups.keys().duplicate():
		var id: int = int(old_id)
		if not seen.has(id):
			var stale_value: Variant = _pickups[id]
			var stale: Node = (stale_value as Node) if is_instance_valid(stale_value) else null
			_pickups.erase(id)
			if is_instance_valid(stale):
				for path_value: Variant in _client_preplaced_pickups_by_path.keys().duplicate():
					if _client_preplaced_pickups_by_path[path_value] == stale:
						_client_preplaced_pickups_by_path.erase(path_value)
				if stale.has_method("disable_network_pickup"):
					stale.call("disable_network_pickup")
				else:
					stale.hide()
				stale.queue_free()

# ---------------------------------------------------------------- Host-authoritative safe doors

func request_safe_door_ready(door_key: String) -> void:
	if door_key.is_empty():
		return
	if net.is_host:
		_try_host_safe_door_ready(int(net.my_peer_id), door_key)
	elif _initial_world_received:
		safe_door_ready_request.rpc_id(1, door_key)


@rpc("any_peer", "call_remote", "reliable")
func safe_door_ready_request(door_key: String) -> void:
	if not net.is_host or _scene_transitioning or not is_inside_tree() or multiplayer == null:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender > 1:
		_try_host_safe_door_ready(sender, door_key)


func _try_host_safe_door_ready(peer_id: int, door_key: String) -> void:
	if _host_finale_actions_blocked():
		return
	if not net.is_host or not _players.has(peer_id):
		return
	# 倒地/死亡玩家不能确认安全门（L4D2 规则：必须站立状态交互）；
	# 他们仍可爬到门边被计入到门人数，由站立的队友执行确认。
	var entry: Dictionary = _players[peer_id]
	var requester := _player_node(entry)
	if is_instance_valid(requester) and requester.is_network_dead():
		return
	var door := _find_safe_door(door_key)
	# 任何请求都必须来自实际站在门边的玩家，不能信任客户端提交的门路径。
	if not is_instance_valid(door) or not _is_host_player_at_safe_door(peer_id, door):
		return
	# 一次确认只针对一扇门；移除旧门状态，避免多个门的 UI 留下过期人数。
	for key: Variant in _safe_door_ready.keys().duplicate():
		var previous_key := str(key)
		if previous_key != door_key:
			_safe_door_ready.erase(key)
			_broadcast_safe_door_ready_status(previous_key, true)
	_safe_door_ready[door_key] = true
	_broadcast_safe_door_ready_status(door_key, true)
	# 规则：全员到同一扇门附近后，任意一名到门玩家按确认即可统一转场。
	if _are_all_players_at_safe_door(door):
		door.call("commit_host_network_entry")


func _find_safe_door(door_key: String) -> Node2D:
	if door_key.is_empty() or not MAP_SCENE_QUERY.get_map_root(get_tree()):
		return null
	var node := MAP_SCENE_QUERY.get_map_root(get_tree()).get_node_or_null(NodePath(door_key)) as Node2D
	if not is_instance_valid(node) or not node.has_method("commit_host_network_entry"):
		return null
	return node


func _is_host_player_at_safe_door(peer_id: int, door: Node2D) -> bool:
	if not _players.has(peer_id) or not is_instance_valid(door):
		return false
	var player := _player_node(_players.get(peer_id, {}))
	if not is_instance_valid(player):
		return false
	return player.global_position.distance_to(door.global_position) <= float(door.get("interact_range"))


## 到门检查（Host 权威转场条件）。
## 【口径（2026-10-11 用户定稿）】只要求**未倒地的玩家**都到门即可转场 ——
## 倒地玩家不再计入"必须到齐"的名单：他们无法确认门（确认必须由站立玩家执行），
## 且会在下一章开头满血归队，所以让他们阻塞过门只会造成软锁。
## 真死亡（流血耗尽）同样不计入（同一条"不能移动/不能确认"的理由）。
## 全员倒地时返回 false —— 无人能确认门，本就不该触发转场。
func _are_all_players_at_safe_door(door: Node2D) -> bool:
	var required: Array[int] = _get_safe_door_required_peer_ids()
	if required.is_empty():
		return false
	for peer_id: int in required:
		if not _is_host_player_at_safe_door(peer_id, door):
			return false
	return true


## 必须到门的玩家名单（未倒地、未真死亡的站立玩家）。
## 倒地/死亡玩家（`is_network_dead()` 对二者都为 true）不计入 —— 他们既不能确认门，
## 也不该阻塞团队过门；下一章开头由 spawn 满血复活兜底归队。
func _get_safe_door_required_peer_ids() -> Array[int]:
	var out: Array[int] = []
	for peer_id: int in net.get_peer_ids():
		var entry: Dictionary = _players.get(peer_id, {})
		var node := _player_node(entry)
		if not is_instance_valid(node) or node.is_network_dead():
			continue
		out.append(peer_id)
	return out


func _get_safe_door_arrival_count(door: Node2D) -> int:
	if not is_instance_valid(door):
		return 0
	var count := 0
	## 与"必须到门名单"同口径：只统计未倒地玩家中已到门的数量（分母见 total_count）。
	for peer_id: int in _get_safe_door_required_peer_ids():
		if _is_host_player_at_safe_door(peer_id, door):
			count += 1
	return count


func _clear_host_safe_door_ready_for_peer(_peer_id: int) -> void:
	# 断线会改变总人数；保留当前门的确认意图，仅刷新 Host 权威的人数显示。
	if net.is_host:
		_refresh_host_safe_door_readiness()


func _refresh_host_safe_door_readiness() -> void:
	if not net.is_host or _safe_door_ready.is_empty():
		return
	for key: Variant in _safe_door_ready.keys().duplicate():
		var door_key := str(key)
		var door := _find_safe_door(door_key)
		if not is_instance_valid(door):
			_safe_door_ready.erase(key)
			_broadcast_safe_door_ready_status(door_key, true)
			continue
		# 仅在到门人数或总人数变化时可靠广播，避免每帧网络噪声。
		_broadcast_safe_door_ready_status(door_key)


func _broadcast_safe_door_ready_status(door_key: String, force: bool = false) -> void:
	var door := _find_safe_door(door_key)
	var arrived_count := _get_safe_door_arrival_count(door)
	## 分母与 `_are_all_players_at_safe_door` 同口径：只算"未倒地/未死亡"的玩家，
	## 否则 UI 会显示 "2/4 已到门" 却早已满足转场条件（两人倒地时），玩家以为还差人。
	var total_count: int = _get_safe_door_required_peer_ids().size()
	var previous: Dictionary = _door_ready_status.get(door_key, {}) as Dictionary
	if not force and int(previous.get("ready_count", -1)) == arrived_count and int(previous.get("total_count", -1)) == total_count:
		return
	_apply_safe_door_ready_status(door_key, arrived_count, total_count)
	_send_to_ready_clients(&"safe_door_ready_status", [door_key, arrived_count, total_count])


func _apply_safe_door_ready_status(door_key: String, ready_count: int, total_count: int) -> void:
	_door_ready_status[door_key] = {"ready_count": ready_count, "total_count": total_count}
	var door := _find_safe_door(door_key)
	if is_instance_valid(door) and door.has_method("apply_network_ready_status"):
		door.call("apply_network_ready_status", ready_count, total_count, false)


@rpc("authority", "call_remote", "reliable")
func safe_door_ready_status(door_key: String, ready_count: int, total_count: int) -> void:
	if net.is_host:
		return
	_apply_safe_door_ready_status(door_key, ready_count, total_count)


# ---------------------------------------------------------------- Host-authoritative holdout countdown

## Host 机器每帧调用：保存权威快照 + 限速（≈2Hz）可靠广播到所有 Client。
## force=true（阶段切换/结束）时立即发送，保证客户端阶段切换及时、不过渡滞后。
## 单机模式下 NetworkWorld 不存在，机器不会调用本方法，本地 HUD 由机器直接驱动（行为不变）。
func broadcast_holdout_state(phase: int, remaining: float, total: float, token: int, force: bool = false) -> void:
	if not net or not net.is_host:
		return
	if phase <= 0:
		_holdout_state.clear()
	else:
		_holdout_state = {"phase": phase, "remaining": remaining, "total": total, "token": token}
	var now := Time.get_ticks_msec()
	if not force and now - _holdout_last_broadcast_msec < 500:
		return
	_holdout_last_broadcast_msec = now
	_send_to_ready_clients(&"holdout_state_sync", [phase, remaining, total, token])


@rpc("authority", "call_remote", "reliable")
func holdout_state_sync(phase: int, remaining: float, total: float, token: int) -> void:
	if net.is_host or not is_inside_tree() or _scene_transitioning:
		return
	# 场景切换静默期收到的包直接丢弃；其余交给机器自身按 token 校验（含结束哨兵），
	# 避免误杀"中途加入补发"等合法包，也避免在新场景弹出旧场景残留的幽灵 HUD。
	_apply_holdout_state(phase, remaining, total, token)


## 找到场景内所有防守战机器并驱动其本地 HUD。仅 Client 收到 RPC 时调用：
## Host 在 broadcast 里不再本地 _apply，避免与机器自身 _process 的驱动重复叠加。
func _apply_holdout_state(phase: int, remaining: float, total: float, token: int) -> void:
	var scene := MAP_SCENE_QUERY.get_map_root(get_tree()) if get_tree() else null
	if not scene:
		return
	for machine: Node in scene.find_children("*", "HoldoutMachine", true, false):
		if machine.has_method("apply_remote_holdout_state"):
			machine.apply_remote_holdout_state(phase, remaining, total, token)


## 防守战完成事件的可靠广播：让 Client 也执行节点显隐（传送点仅 Host 创建，避免重复生成）。
func broadcast_holdout_completed(token: int) -> void:
	if not net or not net.is_host:
		return
	_send_to_ready_clients(&"holdout_completed", [int(token)])


@rpc("authority", "call_remote", "reliable")
func holdout_completed(token: int) -> void:
	if net.is_host or not is_inside_tree() or _scene_transitioning:
		return
	var scene := MAP_SCENE_QUERY.get_map_root(get_tree()) if get_tree() else null
	if not scene:
		return
	for machine: Node in scene.find_children("*", "HoldoutMachine", true, false):
		if machine.has_method("apply_remote_completion"):
			machine.apply_remote_completion(token)


## 终章 ED 启动广播（2026-09-26 用户实测：多人模式下**客户端没触发 ED 流程**，
## 反而还能在地图附近走动、也没有章节结算）。
## 根因：ED 由 HoldoutMachine._start_ending 起，而那里对 Client 直接 return ——
## 客户端既没黑幕、也没结算页，世界不停帧，于是继续自由行动。
## 与 holdout_completed 同款：Host 广播 → 各端机器按本地演出重放（黑幕 → 结算页
## → ED BGM + 角色话语 → 滚动名单）。
func broadcast_campaign_ending(fade_seconds: float) -> void:
	if not net or not net.is_host:
		return
	_send_to_ready_clients(&"campaign_ending_start", [fade_seconds])


@rpc("authority", "call_remote", "reliable")
func campaign_ending_start(fade_seconds: float) -> void:
	if net.is_host or not is_inside_tree() or _scene_transitioning:
		return
	var scene := MAP_SCENE_QUERY.get_map_root(get_tree()) if get_tree() else null
	if not scene:
		return
	for machine: Node in scene.find_children("*", "HoldoutMachine", true, false):
		if machine.has_method("apply_remote_ending"):
			machine.apply_remote_ending(fade_seconds)


# ---------------------------------------------------------------- Automated smoke input
## 生产基类：这些 --net-test 谓词恒为 false；真实 cmdline 判断在 net_regression_harness.gd 子类里覆写。


func _is_auto_multi_disconnect_test() -> bool:
	return false


func _is_auto_slow_host_ready_test() -> bool:
	return false


func _is_auto_team_wipe_test() -> bool:
	return false


func _is_auto_network_feature_test() -> bool:
	return false


func _is_auto_character_select_test() -> bool:
	return false


func _is_auto_client_ready_input_test() -> bool:
	return false


func _is_auto_enemy_test_scene() -> bool:
	return false


func _is_auto_appearance_test() -> bool:
	return false


func _is_auto_safe_door_test_scene() -> bool:
	return false


# ---------------------------------------------------------------- State serialisation / scene helpers

# ---------------------------------------------------------------- Enemy state serialisation / scene helpers

func _register_initial_host_enemies() -> void:
	_enemies.clear()
	_next_enemy_id = 1
	var candidates: Array[CharacterBody2D] = []
	for value: Node in get_tree().get_nodes_in_group("enemy"):
		if value is CharacterBody2D:
			candidates.append(value as CharacterBody2D)
	var scene := MAP_SCENE_QUERY.get_map_root(get_tree())
	candidates.sort_custom(func(a: CharacterBody2D, b: CharacterBody2D) -> bool:
		var path_a := str(scene.get_path_to(a)) if scene else str(a.get_path())
		var path_b := str(scene.get_path_to(b)) if scene else str(b.get_path())
		return path_a < path_b
	)
	for enemy: CharacterBody2D in candidates:
		var entity_id := _next_enemy_id
		_next_enemy_id += 1
		var scene_path := str(scene.get_path_to(enemy)) if scene else ""
		enemy.configure_network_entity(entity_id, false)
		_enemies[entity_id] = {"node_id": enemy.get_instance_id(), "scene_path": scene_path}
		_connect_host_enemy_damage_signal(entity_id, enemy)
	print("[NetworkWorld] HOST_ENEMIES_REGISTERED count=%d" % _enemies.size())


## 收编扫描节流（2026-10-08 性能）：旧实现**每物理帧**重建 tracked 字典 + 全量遍历 enemy 组，
## 40 只敌人时是每帧一次 Dictionary 分配 + N 次 get_instance_id + 一次组遍历 —— 而"是否有新
## 敌人需要收编"是低频事件（Director 生成是秒级）。节流到 10Hz 后开销降 6 倍，
## 新敌人最多晚 100ms 同步给 Client（Director 生成本就不要求同帧送达；回归用例的轮询
## deadline 是 8000ms，远大于此）。
const UNTRACKED_ENEMY_SCAN_INTERVAL := 0.1
var _untracked_enemy_scan_accumulator: float = 0.0


func _register_untracked_host_enemies(delta: float = -1.0) -> void:
	## Director 可以在地图运行后动态生成感染者。新节点进入 enemy group 后在此被 Host 收编。
	if not net.is_host:
		return
	## delta < 0（显式调用/初始化路径）→ 立即扫描，不节流（保证首次收编不被推迟）。
	if delta >= 0.0:
		_untracked_enemy_scan_accumulator += delta
		if _untracked_enemy_scan_accumulator < UNTRACKED_ENEMY_SCAN_INTERVAL:
			return
		_untracked_enemy_scan_accumulator = fmod(_untracked_enemy_scan_accumulator, UNTRACKED_ENEMY_SCAN_INTERVAL)
	_prune_invalid_host_enemies()
	var tracked_nodes: Dictionary = {}
	for entry_value: Variant in _enemies.values():
		var tracked := _resolve_enemy_entry(entry_value as Dictionary)
		if tracked:
			tracked_nodes[tracked.get_instance_id()] = true
	var scene := MAP_SCENE_QUERY.get_map_root(get_tree())
	for value: Node in get_tree().get_nodes_in_group("enemy"):
		var enemy := value as CharacterBody2D
		if not is_instance_valid(enemy) or tracked_nodes.has(enemy.get_instance_id()):
			continue
		var entity_id := _next_enemy_id
		_next_enemy_id += 1
		var scene_path := str(scene.get_path_to(enemy)) if scene else ""
		enemy.configure_network_entity(entity_id, false)
		_enemies[entity_id] = {"node_id": enemy.get_instance_id(), "scene_path": scene_path}
		_connect_host_enemy_damage_signal(entity_id, enemy)
		var public_state := _public_enemy_state(entity_id)
		var ready_client_count := 0
		for peer_id: int in net.get_peer_ids():
			# 只向「已完成本场景 scene-ready」的 Client 发场景节点 RPC，避免对方尚在切图时
			# 收到指向不存在节点的包（客户端报 "Node not found: Map0136/NetworkWorld" +
			# "Requested node was not found"）。
			## ⚠ 判据必须是 `_ready_client_peers` 而**不是** `_players`（2026-10-10 修）：
			## 注释本意一直是"已就绪"，但旧实现查的是 `_players` —— 它在 `_host_initialize_world`
			## 里对**所有** peer 都填入（含尚未上报 ready 的客户端）→ 主机切图后立刻把
			## spawn_network_enemy 发给还在旧场景的客户端 → 对方按新路径找不到节点而报错刷屏。
			## 快照路径（_active_client_peer_ids）一直用的是 _ready_client_peers，唯有此处漏了。
			if peer_id > 1 and _ready_client_peers.has(peer_id):
				spawn_network_enemy.rpc_id(peer_id, public_state)
				ready_client_count += 1
		print("[NetworkWorld] HOST_ENEMY_REGISTERED id=%d path=%s clients=%d" % [entity_id, scene_path, ready_client_count])

func _prepare_client_preplaced_enemies() -> void:
	for value: Node in get_tree().get_nodes_in_group("enemy"):
		if value is CharacterBody2D:
			(value as CharacterBody2D).configure_network_entity(0, true)


func _build_enemy_snapshot(compact: bool = false) -> Array:
	if compact:
		_prune_invalid_host_enemies()
	var states: Array = []
	for key: Variant in _enemies.keys():
		var entity_id := int(key)
		var public_state := _public_enemy_state(entity_id)
		if public_state.is_empty():
			continue
		if compact and bool(public_state.get("dead", false)):
			continue
		if compact:
			# 高频 ENet 包：只发送客户端表现必需的数据；场景路径只在可靠 world_snapshot 中发送。
			states.append([
				entity_id,
				public_state["position"],
				public_state["facing"],
				public_state["hp"],
				public_state["moving"],
				public_state["visual_char_index"],
				public_state["dead"],
				public_state["headshot"],
				public_state["element_state"],  # P0-B3：元素染色 3bit（炎/氷/雷）
			])
		else:
			states.append(public_state)
	if compact:
		states.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) < int(b[0]))
	else:
		states.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["entity_id"]) < int(b["entity_id"]))
	return states


## 每包最多携带的敌人条数（2026-10-10 实测标定，**非估算**）：
## 紧凑条目（9 元素）单条序列化恒为 **84 B**；整包 var_to_bytes 实测：
##   15 条 = 1284 B（安全）、18 条 = 1536 B（**超过 ENet MTU 1392**，正是用户实测报错）。
## 取 12 条 = 1008 B，为浮点编码波动与 RPC 头留足余量。
## ⚠ 调大前必须重测 —— 跨过 MTU 会让 ENet 静默丢整包（客户端一批敌人集体卡住）。
const ENEMY_SNAPSHOT_CHUNK_SIZE := 12


## 把敌人紧凑快照切成可安全塞进单个 ENet 包的多个小包。
## 为什么要切：ENet MTU=1392，敌人一多整包就超限，引擎直接报错 + 丢包
## （用户 2026-10-10 实测 "Sending 1448 bytes ... above the MTU"）。
## 客户端 `_apply_client_enemy_snapshot(states, false)` 对每个小包独立 ensure/更新，
## 不依赖「一次收全」，因此分片是安全的；某片丢失只影响该片内的敌人（下一帧重发）。
func _chunk_enemy_snapshot(states: Array) -> Array:
	var chunks: Array = []
	if states.is_empty():
		return chunks
	var index := 0
	while index < states.size():
		var end: int = mini(index + ENEMY_SNAPSHOT_CHUNK_SIZE, states.size())
		chunks.append(states.slice(index, end))
		index = end
	return chunks


## 行为为低频可靠状态，不扩大 9 项高频条目。版本只在实际状态变化时递增。
func _host_enemy_behavior(entity_id: int, enemy: CharacterBody2D) -> Dictionary:
	var target_peer_id := 0
	var target: CharacterBody2D = enemy.get_forced_target()
	if enemy.has_forced_target() and is_instance_valid(target):
		for key: Variant in _players:
			if _player_node(_players[key] as Dictionary) == target:
				target_peer_id = int(key)
				break
	var signature: Array = [enemy.get_network_ai_state(), enemy.has_forced_target(), target_peer_id, enemy.is_rage()]
	var entry: Dictionary = _enemies[entity_id]
	if entry.get("behavior_signature", []) != signature:
		entry["behavior_signature"] = signature
		entry["behavior_revision"] = int(entry.get("behavior_revision", 0)) + 1
		_enemies[entity_id] = entry
	return {
		"behavior_revision": int(entry.get("behavior_revision", 1)),
		"ai_state": signature[0],
		"forced_target_locked": signature[1],
		"forced_target_peer_id": target_peer_id,
		"rage": signature[3],
	}


func _sync_host_enemy_behaviors() -> void:
	if not net.is_host:
		return
	for key: Variant in _enemies.keys():
		var entity_id := int(key)
		var enemy := _resolve_enemy_entry(_enemies[entity_id] as Dictionary)
		if not is_instance_valid(enemy):
			continue
		var behavior := _host_enemy_behavior(entity_id, enemy)
		var entry: Dictionary = _enemies[entity_id]
		var revision := int(behavior["behavior_revision"])
		if revision == int(entry.get("announced_behavior_revision", 0)):
			continue
		entry["announced_behavior_revision"] = revision
		_enemies[entity_id] = entry
		_send_to_ready_clients(&"enemy_behavior_presentation", [entity_id, behavior])


var _client_enemy_behaviors: Dictionary = {}


@rpc("authority", "call_remote", "reliable")
func enemy_behavior_presentation(entity_id: int, behavior: Dictionary) -> void:
	if net.is_host or _scene_transitioning or entity_id <= 0:
		return
	var previous: Dictionary = _client_enemy_behaviors.get(entity_id, {})
	if int(behavior.get("behavior_revision", -1)) < int(previous.get("behavior_revision", -1)):
		return
	_client_enemy_behaviors[entity_id] = behavior.duplicate()
	var enemy := _resolve_enemy_entry(_enemies.get(entity_id, {}) as Dictionary)
	if is_instance_valid(enemy):
		_apply_client_enemy_behavior(enemy, behavior)


func _apply_client_enemy_behavior(enemy: CharacterBody2D, behavior: Dictionary) -> void:
	var entity_id: int = enemy.network_entity_id
	var revision := int(behavior.get("behavior_revision", -1))
	var cached: Dictionary = _client_enemy_behaviors.get(entity_id, {})
	if revision >= 0 and revision >= int(cached.get("behavior_revision", -1)):
		# 也缓存世界快照的新版本，节点重建后旧生成包不能丢掉已知的可靠状态。
		_client_enemy_behaviors[entity_id] = behavior.duplicate()
	var peer_id := int(behavior.get("forced_target_peer_id", 0))
	var target := _player_node(_players.get(peer_id, {}) as Dictionary)
	enemy.apply_network_behavior(int(behavior.get("behavior_revision", -1)),
		str(behavior.get("ai_state", "")), bool(behavior.get("forced_target_locked", false)),
		peer_id, bool(behavior.get("rage", false)), target)


func _refresh_client_enemy_targets() -> void:
	if net.is_host:
		return
	for entry_value: Variant in _enemies.values():
		var enemy := _resolve_enemy_entry(entry_value as Dictionary)
		if not is_instance_valid(enemy) or not enemy.has_method("has_forced_target") or not enemy.has_forced_target():
			continue
		var peer_id: int = enemy.get_network_forced_target_peer_id()
		enemy.refresh_network_forced_target(_player_node(_players.get(peer_id, {}) as Dictionary))


func _public_enemy_state(entity_id: int) -> Dictionary:
	if not _enemies.has(entity_id):
		return {}
	var entry: Dictionary = _enemies[entity_id]
	var enemy := _resolve_enemy_entry(entry)
	if not enemy:
		return {}
	return {
		"entity_id": entity_id,
		"scene_path": str(entry.get("scene_path", "")),
		"position": enemy.global_position,
		"facing": enemy.get_network_facing(),
		"hp": enemy.current_hp,
		"moving": enemy.is_moving_for_network(),
		"ai_state": enemy.get_network_ai_state(),
		"visual_char_index": enemy.get_network_visual_char_index(),
		"dead": enemy.is_network_dead(),
		"headshot": enemy.is_network_headshot_dead(),
		"element_state": enemy.get_network_element_state(),  # P0-B3
		# A1 特感复制：非特感为空串；Client 只在可靠通道（spawn RPC / world_snapshot）
		# 建实体时消费本字段，紧凑快照不带（_normalize_enemy_snapshot 会剥掉）。
		"special_id": enemy.get_network_special_id(),
		# 普通/狂暴素材仍由本地白名单重建；狂暴走下方独立版本行为状态，
		# element_state bit3 继续保留旧协议编码，不扩展高频条目。
		"variant_id": enemy.get_network_variant_id(),
	}.merged(_host_enemy_behavior(entity_id, enemy))


func _prune_invalid_host_enemies() -> void:
	if not net.is_host:
		return
	for key: Variant in _enemies.keys():
		var entry: Dictionary = _enemies[key]
		if not _resolve_enemy_entry(entry):
			_enemies.erase(key)


func _resolve_enemy_entry(entry: Dictionary) -> CharacterBody2D:
	var enemy_id := int(entry.get("node_id", 0))
	if enemy_id <= 0:
		return null
	var enemy_value: Object = instance_from_id(enemy_id)
	if not is_instance_valid(enemy_value) or not enemy_value is CharacterBody2D:
		return null
	return enemy_value as CharacterBody2D


## 已被认领的敌人镜像（instance_id → entity_id）。★ 一个节点只能被一个 entity_id
## 认领；否则后写的一方会覆盖前者的位置/血量/动作（错乱家族）。
func _claimed_enemy_nodes() -> Dictionary:
	var claimed: Dictionary = {}
	for key: Variant in _enemies.keys():
		var entry_value: Variant = _enemies[key]
		var node := _resolve_enemy_entry(entry_value as Dictionary) if entry_value is Dictionary else null
		if is_instance_valid(node):
			claimed[node.get_instance_id()] = int(key)
	return claimed


## 候选敌人节点若已被**别的** entity_id 认领则作废（返回 null，调用方转而新建镜像）。
func _reject_claimed_enemy(candidate: CharacterBody2D, entity_id: int, claimed: Dictionary) -> CharacterBody2D:
	if not is_instance_valid(candidate):
		return null
	var owner_id: int = int(claimed.get(candidate.get_instance_id(), 0))
	if owner_id != 0 and owner_id != entity_id:
		return null
	return candidate


func _build_snapshot() -> Array:
	var states: Array = []
	for key: Variant in _players.keys():
		states.append(_public_state(int(key)))
	states.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["peer_id"]) < int(b["peer_id"]))
	return states


func _build_compact_player_snapshot() -> Array:
	var states: Array = []
	for key: Variant in _players.keys():
		var state := _public_state(int(key))
		var hot_row: Array = [
			state["peer_id"], state["name"], state["character_path"], state["hp"], state["position"],
			state["facing"], state["moving"], state["walking"], state["weapon_id"],
			state["primary_weapon_id"], state["secondary_weapon_id"], state["active_weapon_slot"],
			state["weapon_magazines"], state["weapon_raised"], state["weapon_transition"],
			state["throwable_id"], state["throwable_held"], state["throwable_aiming"],
			state["throw_range"], state["dead"], state["magazine_ammo"],
			state["downed"], state["bleed_ratio"], state["revive_progress"],
			state["facing_locked"], state["locked_facing"],
			state["ammo_counts"], state["healing_id"], state["healing_count"],
		]
		## ⚠ 辅助品 / 背包序号 / 投掷物数量**不要**塞进这个热包（2026-11-02 实测）：
		## 行内已有 ammo_counts / magazines 等大字段，裁剪后 308B；再加 3 项会到 348B，
		## 4 人同帧就是 1392B ≈ ENet MTU，必触发 "packet above MTU"。
		## 它们都是低频库存，走 `_build_snapshot()`（可靠重同步，2s 一次）即可。
		## 先保护高频位置包的实际Variant字节预算；低频字段由可靠快照恢复。
		if var_to_bytes(hot_row).size() > PLAYER_HOT_ROW_MAX_BYTES:
			## null 表示“本热包省略，等待可靠快照”，不能用空字典覆盖客户端库存。
			hot_row[1] = null
			hot_row[2] = null
			hot_row[12] = null
			hot_row[26] = null
		states.append(hot_row)
	states.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) < int(b[0]))
	return states


func _public_state(peer_id: int) -> Dictionary:
	var entry: Dictionary = _players[peer_id]
	var node := _player_node(entry)
	var state := entry.get("state") as PlayerState
	var weapon: WeaponData = state.get_active_weapon() if state else null
	return {
		"peer_id": peer_id,
		"name": net.get_player_name(peer_id),
		"character_path": state.character_path if state else "",
		"hp": state.current_hp if state else node.current_hp,
		"position": node.global_position,
		"facing": node.facing,
		"moving": bool(entry.get("moving", false)),
		"walking": bool(entry.get("walking", false)),
		"weapon_id": weapon.item_id if weapon else "",
		## 生效中的 buff/状态（2026-11-09）：随可靠公开状态一起下发，中途加入的 Client
		## 也能一次拿全；之后的变化由 `buff_presentation` 推送。
		"buffs": node.call("get_buff_snapshot") if is_instance_valid(node) and node.has_method("get_buff_snapshot") else [],
		"primary_weapon_id": _weapon_id_for_slot(state, "primary"),
		"secondary_weapon_id": _weapon_id_for_slot(state, "secondary"),
		"active_weapon_slot": state.active_weapon_slot if state else "primary",
		"weapon_magazines": state.weapon_magazines.duplicate() if state else {},
		"weapon_raised": node.is_weapon_mode_active() if is_instance_valid(node) else false,
		"weapon_transition": str(_weapon_transition_state.get(peer_id, "")),
		"throwable_id": state.throwable.item_id if state and state.throwable else "",
		"throwable_count": state.throwable_count if state else 0,
		"throwable_held": bool(_get_host_throwable_state(peer_id).get("held", false)),
		"throwable_aiming": bool(_get_host_throwable_state(peer_id).get("aiming", false)),
		"throw_range": int(_get_host_throwable_state(peer_id).get("range", THROW_RANGE_DEFAULT)),
		"dead": node.is_network_dead() if is_instance_valid(node) else true,
		"magazine_ammo": state.get_magazine_ammo(weapon.item_id) if state and weapon else 0,
		# 倒地扩展字段（追加在尾部，旧字段顺序保持不变）：
		# downed = 可救援的倒地状态；bleed_ratio = 流血池剩余比（未倒地为 -1）；
		# revive_progress = 被救援进度（0 表示当前无人施救）。
		"downed": bool(entry.get("downed", false)),
		"bleed_ratio": (float(entry.get("downed_hp", 0.0)) / DOWNED_BLEED_HP) if bool(entry.get("downed", false)) else -1.0,
		"revive_progress": _get_host_revive_progress_for(peer_id),
		"facing_locked": node.is_facing_locked() if is_instance_valid(node) else false,
		"locked_facing": node.get_locked_facing() if is_instance_valid(node) else -1,
		# D2 备弹同步（尾部追加）：两槽武器对应的弹药库存计数（ammo_item_id → count）。
		# 备弹此前从不同步 → Client HUD 备弹恒 0、与 Host 域脱钩。
		"ammo_counts": _ammo_counts_for(state),
		# 急救喷雾库存（2026-09-24 实测修复，尾部追加）：此前 healing_item /
		# healing_item_count 完全不在快照里 —— Host 权威域把客户端捡到的喷雾记在
		# 客户端座位上，客户端却永远看不到（HUD 恒 0），于是用户判断为「喷雾是共用的、
		# 捡到算在主机头上」。联机喷雾是每人独立槽位，必须随快照同步。
		"healing_id": state.healing_item.item_id if state and state.healing_item else "",
		"healing_count": state.healing_item_count if state else 0,
		# 辅助品（2026-11-02 审计补齐，尾部追加）：单槽无数量，id 空 = 没有。
		# 之前完全没同步 → Client HUD 看不到辅助品、按 4 也无从请求。
		"support_id": state.support_item.item_id if state and state.support_item else "",
		# 当前背包序号（スネ夫专用）：Client HUD 的「背包 x/2」需要它；
		# 武器本身已按当前背包同步，这里只补显示用的索引。
		"backpack_index": state.backpack_index if state else 0,
		## 油桶搬运（2026-11-21，尾部追加）：Client 的开火闸门与 HUD 提示依赖它。
		"carried_oil_barrel": state.carried_oil_barrel if state else false,
		## 关键道具背包（2026-11-28，尾部追加）：KEY_ITEM 的 item_id 列表。
		## 关键道具拾取走 Host 权威事务，Client 靠这个字段把背包补齐/去重。
		"key_items": _key_items_for(state),
	}


func _key_items_for(state: PlayerState) -> Array[String]:
	var out: Array[String] = []
	if state == null:
		return out
	for res: Resource in state.inventory:
		if res is ItemData and (res as ItemData).item_type == ItemData.ItemType.KEY_ITEM:
			out.append((res as ItemData).item_id)
	return out


## Client 侧把本地背包里的 KEY_ITEM 收敛到 Host 权威列表（只动 KEY_ITEM）。
func _sync_key_items(state: PlayerState, ids: Array) -> void:
	if state == null:
		return
	var wanted: Dictionary = {}
	for id_value: Variant in ids:
		wanted[str(id_value)] = true
	for i: int in range(state.inventory.size() - 1, -1, -1):
		var res: Resource = state.inventory[i]
		if res is ItemData and (res as ItemData).item_type == ItemData.ItemType.KEY_ITEM \
				and not wanted.has((res as ItemData).item_id):
			state.remove_item(i)
	for id_value: Variant in ids:
		var item_id: String = str(id_value)
		if item_id.is_empty():
			continue
		var proto: ItemData = Whitelist.key_item_by_id(item_id)
		if proto == null:
			continue
		var has: bool = false
		for res: Resource in state.inventory:
			if res is ItemData and (res as ItemData).item_id == item_id:
				has = true
				break
		if not has:
			state.add_item(proto.duplicate())


func _ammo_counts_for(state: PlayerState) -> Dictionary:
	var counts: Dictionary = {}
	if not state:
		return counts
	for slot: String in ["primary", "secondary"]:
		var wd: WeaponData = state.equipment.get(slot) as WeaponData
		if wd and not wd.ammo_item_id.is_empty():
			counts[wd.ammo_item_id] = state.count_ammo_item(wd.ammo_item_id)
	return counts


func _weapon_id_for_slot(state: PlayerState, slot: String) -> String:
	var wd: WeaponData = state.get_equipped_weapon(slot) if state else null
	return wd.item_id if wd else ""


## Net 每次 host/join 会清空 session cache；把角色选择/上一场景的本地座位接管回来，
## 避免联机开始或切图时重新创建默认的手枪+小刀状态。
func _claim_local_network_state() -> void:
	if not net or not net.has_method("get_session_player_state"):
		return
	var local_id := int(net.my_peer_id)
	if local_id <= 0 or net.get_session_player_state(local_id):
		return
	## 大厅已有权威选择时，不接管单人模式留下的活动座位；首次进图应按大厅角色创建。
	if net.has_method("get_player_character_path") and not str(net.get_player_character_path(local_id)).is_empty():
		return
	var state := Players.claim_active_seat_for_peer(local_id)
	if state and net.has_method("set_session_player_state"):
		net.set_session_player_state(local_id, state)


## 根据权威 peer 列表收敛座位，并重建实体到座位的映射。
func _reconcile_network_seats(peer_ids: Array[int]) -> void:
	var states_by_peer: Dictionary = {}
	for peer_id: int in peer_ids:
		var entry: Dictionary = _players.get(peer_id, {})
		var state := entry.get("state") as PlayerState
		if state:
			states_by_peer[peer_id] = state
	Players.clear_entity_bindings()
	Players.rebuild_network_seats(peer_ids, states_by_peer)
	for peer_id: int in peer_ids:
		if not _players.has(peer_id):
			continue
		var entry: Dictionary = _players[peer_id]
		var node := _player_node(entry)
		var seat_index := Players.find_seat_by_owner_peer_id(peer_id)
		if is_instance_valid(node) and seat_index >= 0:
			Players.register_entity(node, seat_index)
			_attach_player_nameplate(node as CharacterBody2D, peer_id, seat_index)
			if peer_id == int(net.my_peer_id):
				_set_local_player(node, seat_index)
	var owners: Array[int] = []
	for seat_index: int in range(Players.seat_count()):
		var state := Players.get_seat(seat_index)
		if state:
			owners.append(state.owner_peer_id)
	print("[NetworkWorld] NETWORK_SEATS expected=%d actual=%d owners=%s" % [peer_ids.size(), Players.seat_count(), str(owners)])


## 给联机玩家挂头顶名牌（座位编号 + 昵称 + 正式 HUD 血条）。
## Host 与 Client 走同一入口；幂等 —— 已挂载时只刷新文字（座位重排后编号会变）。
func _attach_player_nameplate(node: CharacterBody2D, peer_id: int, seat_index: int) -> void:
	if not is_instance_valid(node):
		return
	var plate := node.get_node_or_null("NetworkNameplate") as Node2D
	if not plate:
		plate = Node2D.new()
		plate.name = "NetworkNameplate"
		plate.set_script(NAMEPLATE_SCRIPT)
		node.add_child(plate)
	plate.call("set_nameplate_info", seat_index, net.get_player_name(peer_id))


func _find_or_create_player_state(peer_id: int, character_path: String, hp: float) -> PlayerState:
	## 角色表仅由大厅 Host 写入；进图时优先采用这份权威选择，避免回退为默认大雄。
	var resolved_character_path: String = character_path
	if resolved_character_path.is_empty() and net and net.has_method("get_player_character_path"):
		resolved_character_path = str(net.get_player_character_path(peer_id))
	var state: PlayerState = net.get_session_player_state(peer_id) if net and net.has_method("get_session_player_state") else null
	if not state:
		for index: int in range(Players.seat_count()):
			var candidate := Players.get_seat(index)
			if candidate and candidate.owner_peer_id == peer_id:
				state = candidate
				break
	if not state:
		state = _make_player_state(resolved_character_path, hp)
		state.owner_peer_id = peer_id
	if net and net.has_method("set_session_player_state"):
		net.set_session_player_state(peer_id, state)
	return state


func _ensure_player_state_seat(state: PlayerState) -> int:
	for index: int in range(Players.seat_count()):
		if Players.get_seat(index) == state:
			state.seat_index = index
			return index
	if state.owner_peer_id > 0:
		var owned_index := Players.find_seat_by_owner_peer_id(state.owner_peer_id)
		if owned_index >= 0:
			Players.replace_seat(owned_index, state)
			return owned_index
	return Players.add_seat(state)


func _make_player_state(character_path: String, hp: float) -> PlayerState:
	var path := character_path if not character_path.is_empty() else Players.DEFAULT_CHARACTER_PATH
	var character := _load_character(path)
	var state := PlayerState.new()
	state.init_from_character(character, path)
	state.current_hp = hp if hp > 0.0 else state.get_max_hp()
	return state


func _load_character(path: String) -> CharacterData:
	if path.is_empty() or not ResourceLoader.exists(path):
		return null
	var resource := load(path)
	if resource is CharacterData:
		return (resource as CharacterData).duplicate() as CharacterData
	return null


func _packet_position(packet: Dictionary) -> Vector2:
	var position_value: Variant = packet.get("position", Vector2.ZERO)
	if position_value is Vector2:
		return position_value as Vector2
	if position_value is Dictionary:
		var dict := position_value as Dictionary
		return Vector2(float(dict.get("x", 0.0)), float(dict.get("y", 0.0)))
	return Vector2.ZERO


## 返回是否**真的**应用了抵达点（NetworkWorld 据此决定要不要用作者槽位）。
func _apply_arrival_to_preplaced_player(player: CharacterBody2D) -> bool:
	if not is_instance_valid(player):
		return false
	var arrival_id: String = str(net.active_arrival_id)
	var arrival_position: Variant = ArrivalResolver.resolve(
		MAP_SCENE_QUERY.get_map_root(get_tree()), arrival_id, net.active_arrival_position
	)
	if not arrival_position is Vector2:
		return false
	## 抵达落点同样要避墙（2026-09-25）：关卡作者摆的 ArrivalPoint 只要压到图块碰撞，
	## 传送过去就是"卡在墙里"。修正由 SpawnSpotResolver 统一做（确定性 → 两端一致）。
	player.global_position = SPOT_RESOLVER.resolve(player, arrival_position as Vector2, true)
	print("[NetworkWorld] 已应用入口 ID=%s position=%s" % [arrival_id, player.global_position])
	return true


# ═══════════════════════════════════════
# 玩家出生槽位（PlayerSpawnSlot，2026-09-26）
# ═══════════════════════════════════════

## 收集本场景作者摆的槽位：槽位号 → 全局坐标（同号取树序第一个）。
func _collect_player_slots() -> Dictionary:
	var out: Dictionary = {}
	var tree: SceneTree = get_tree()
	var root: Node = MAP_SCENE_QUERY.get_map_root(tree) if tree != null else null
	if root == null:
		return out
	var found: Array[Node] = []
	_collect_slot_nodes(root, found)
	for node: Node in found:
		if not bool(node.get("enabled")):
			continue
		var slot: int = int(node.get("peer_slot"))
		if slot <= 0 or out.has(slot):
			continue
		out[slot] = (node as Node2D).global_position
	if not out.is_empty():
		print("[NetworkWorld] 玩家出生槽位 %d 个：%s" % [out.size(), str(out.keys())])
	return out


func _collect_slot_nodes(node: Node, out: Array[Node]) -> void:
	for child: Node in node.get_children():
		if _is_player_slot_node(child):
			out.append(child)
		_collect_slot_nodes(child, out)


func _is_player_slot_node(node: Node) -> bool:
	if not (node is Node2D):
		return false
	var script: Script = node.get_script()
	if script == null:
		return false
	return script == PLAYER_SPAWN_SLOT \
		or String(script.resource_path).ends_with("player_spawn_slot.gd")


## 槽位是否可用 = **只判「这个点能不能站人」**：不压图块碰撞、不落虚空。
##
## ★刻意不看其它玩家/敌人 body，也不做落点间距检查（2026-10-19 用户实测修复）：
##   · 玩家之间本来没有碰撞 —— `player.tscn` 的 `collision_layer = 4`（第 3 层），
##     而 `collision_mask = 11`（层 1/2/4）不含第 3 层 → 出生重叠不会互相推挤；
##   · 旧实现把「离已分配落点 < SPAWN_SEPARATION × 0.6 = 33.6px」判成不可用，
##     而作者在 街道 / R市 摆的 1↔4 号位只有 32px、1↔2 号位 32~40px →
##     2/4 号位整体被判非法 → 被 SpawnSpotResolver 挪到"最近空位"，
##     表现就是「PlayerSpawnSlot 不生效 / 出生时自动避让队友」；
##   · `is_free(..., ignore_bodies = true)` 只查图块碰撞与"是否踩在地图上"，
##     作者摆错位置（压墙/虚空）时仍会被修正，不会把人放进墙里。
func _slot_standable(node: Node2D, pos: Vector2) -> bool:
	if not is_instance_valid(node):
		return false
	return SPOT_RESOLVER.is_free(node, pos, 14.0, true, true)


## 作者槽位摆在不合法位置（压墙/虚空）时的兜底：只按图块找最近可站点，
## **仍然忽略实体占用**（与 `_slot_standable` 同口径，避免又绕回"避让队友"）。
func _resolve_slot_position(node: Node2D, slot_pos: Vector2) -> Vector2:
	var found: Variant = SPOT_RESOLVER.find_near(
		node, slot_pos, 14.0, Callable(), true, true)
	return (found as Vector2) if found is Vector2 else slot_pos


## 本机玩家站到自己的槽位上（Host 是 1 号，Client 按座位号）。
## 返回是否命中；槽位不合法时挪到最近可用点并告警，**绝不放进墙里/虚空**。
func _apply_own_spawn_slot(node: CharacterBody2D, slot: int) -> bool:
	if _arrival_applied or not is_instance_valid(node):
		return false
	var value: Variant = _player_spawn_slots.get(slot)
	if not (value is Vector2):
		return false
	var slot_pos: Vector2 = value as Vector2
	var target: Vector2 = slot_pos
	if not _slot_standable(node, slot_pos):
		var nudged: Vector2 = _resolve_slot_position(node, slot_pos)
		if _slot_standable(node, nudged):
			target = nudged
			push_warning("[NetworkWorld] 玩家槽位 %d 不可用（%s）→ 已改用 %s；建议在编辑器里修正该点位"
				% [slot, str(slot_pos.round()), str(target.round())])
		else:
			## 槽位与 144px 内都没有可站点（槽位摆在地图外的虚空）→ 保留玩家原有出生位置。
			## 绝不把本机玩家扔进虚空/墙里。
			target = node.global_position
			push_warning("[NetworkWorld] 玩家槽位 %d 不可用（%s）且附近无可站点 → 保留原有出生位置 %s"
				% [slot, str(slot_pos.round()), str(target.round())])
	node.global_position = target
	_spawn_assignments.append(target)
	print("[NetworkWorld] PLAYER_SLOT 第 %d 位（本机）→ %s" % [slot, str(target.round())])
	return true


func _find_players_parent() -> Node:
	var container: Node2D = MAP_LOCATOR.find_actor_container(MAP_LOCATOR.get_map_root(get_tree()))
	if container != null:
		return container
	var preplaced := _find_preplaced_player()
	return preplaced.get_parent() if is_instance_valid(preplaced) else null


func _find_preplaced_player() -> CharacterBody2D:
	return MAP_LOCATOR.find_preplaced_player(MAP_LOCATOR.get_map_root(get_tree()), false)


func _instantiate_player(position: Vector2, peer_id: int = 0) -> CharacterBody2D:
	var node := PLAYER_SCENE.instantiate() as CharacterBody2D
	# Player._ready() 会在 add_child() 时执行，必须预先关闭单机状态机和自动座位注册。
	if peer_id > 0:
		node.configure_network_entity(peer_id, peer_id)
		# 显式命名（2026-09-25）：地图里本来就有个叫 "Player" 的本地玩家，于是镜像入树时被
		# Godot 自动改名为 "@CharacterBody2D@<id>"（实测确认），日志里完全看不出是谁。
		# 与 NetPickup%d / NetEnemy%d 同一约定，便于按名字定位镜像实体。
		node.name = "NetPlayer%d" % peer_id
	node.global_position = position
	_players_parent.add_child(node)
	return node


## 多人补位落点：以锚点玩家为原点按固定间距排开，再交给 SpawnSpotResolver 避墙修正。
##
## ⚠ 2026-09-25 用户实测「3 人传送进学校内部三楼，第 3 个人卡在墙壁里」：
## 旧实现只有 `origin + 56 × index` 这条**纯几何偏移**，不看任何地图碰撞。锚点贴着墙时，
## 第 2/3 个偏移点必然落进墙内；而学校内部的墙是**图块碰撞**（不是实体节点），
## 玩家被砌进墙里后连推都推不出来。序号越大偏移越远 → 只有第 3 人 (index=2) 出事，
## 与用户"第 3 个人"的描述完全吻合。
func _spawn_position(index: int) -> Vector2:
	var anchor := _find_preplaced_player()
	if not is_instance_valid(anchor):
		return Vector2(SPAWN_SEPARATION * index, 0.0)
	var origin: Vector2 = anchor.global_position
	if index <= 0:
		return origin
	## ① 作者定点槽位优先（第 index 位玩家 → 槽位 index + 1）。
	##    "传送抵达"时不使用槽位：那是入口位置，不是关卡起点。
	##    ★槽位只判"能不能站"（图块/虚空），不判实体占用与间距 —— 见 _slot_standable。
	if not _arrival_applied:
		var slot_value: Variant = _player_spawn_slots.get(index + 1)
		if slot_value is Vector2:
			var slot_pos: Vector2 = slot_value as Vector2
			if _slot_standable(anchor, slot_pos):
				_spawn_assignments.append(slot_pos)
				print("[NetworkWorld] PLAYER_SLOT 第 %d 位 → %s" % [index + 1, str(slot_pos.round())])
				return slot_pos
			## 槽位摆在不合法位置（压墙/虚空）：挪到最近可用点，仍优先于环形搜索。
			var nudged: Vector2 = _resolve_slot_position(anchor, slot_pos)
			if _slot_standable(anchor, nudged):
				_spawn_assignments.append(nudged)
				push_warning("[NetworkWorld] 玩家槽位 %d 不可用（%s）→ 已改用 %s；建议在编辑器里修正该点位"
					% [index + 1, str(slot_pos.round()), str(nudged.round())])
				return nudged
			## 连 144px 内都没有可站点（槽位摆在地图外的虚空）→ 交给下面的环形搜索兜底。
			## ⚠ 绝不能把 `nudged`（= 原非法点）直接返回：那会把玩家放进虚空/墙里
			## （player_placement_check 的「非法槽位（虚空）不会把人放进去」就是这条）。
			push_warning("[NetworkWorld] 玩家槽位 %d 不可用（%s）且附近无可站点 → 回退到锚点环形搜索"
				% [index + 1, str(slot_pos.round())])
	## 锚点自己也算"已占用"，保证队形从锚点往外展开。
	if _spawn_assignments.is_empty():
		_spawn_assignments.append(origin)
	## 排除已分配落点：两者距离 < SPAWN_SEPARATION × 0.6 视为过近（引擎才知道要几帧才推开，
	## 这里直接不让它发生）。
	var min_gap: float = SPAWN_SEPARATION * 0.6
	var assigned: Array[Vector2] = _spawn_assignments
	var avoid_ok: Callable = func(p: Vector2) -> bool:
		for a: Vector2 in assigned:
			if p.distance_to(a) < min_gap:
				return false
		return true
	## 以锚点（关卡作者摆好的可站点）为圆心、由近及远找空位：
	## 期望半径 = 第 index 个 → `SPAWN_SEPARATION × index`（保持原来的间距语义），
	## 该环被占满/被墙水挡住就向外扩，最后回头试内环。
	var found: Variant = SPOT_RESOLVER.find_around_anchor(
		anchor, origin, SPAWN_SEPARATION, index, 5, 12, 14.0, true, avoid_ok)
	if found == null:
		## 放宽间距到 24px：小房间（如第二关结尾安全屋，大半格是水/墙）真的挤不下时，
		## 宁可贴紧一点，也不能把人放进墙里或房间外的黑区。
		var tight_gap: float = 24.0
		var tight_ok: Callable = func(q: Vector2) -> bool:
			for a: Vector2 in assigned:
				if q.distance_to(a) < tight_gap:
					return false
			return true
		found = SPOT_RESOLVER.find_around_anchor(
			anchor, origin, SPAWN_SEPARATION, index, 5, 12, 14.0, true, tight_ok)
	if found == null:
		## 最后手段：允许与队友重叠（引擎会在几帧内把两人推开）。
		## 这一层**仍然**要求"在有效图块上 + 不压墙"，绝不退回原点。
		found = SPOT_RESOLVER.find_around_anchor(
			anchor, origin, SPAWN_SEPARATION, index, 5, 12, 14.0, true)
	if found is Vector2:
		_spawn_assignments.append(found as Vector2)
		return found as Vector2
	## 极端情况（锚点周围连一格"有图块且不压墙"都没有）：保留旧几何偏移 + 避墙修正。
	return SPOT_RESOLVER.resolve(anchor, origin + Vector2(SPAWN_SEPARATION * index, 0.0), true)


func _set_local_player(node: Node2D, seat_index: int) -> void:
	Players.active_seat_index = seat_index
	Players.set_local_entity(node)
	if _camera_bound_local_node == node:
		return
	var camera: Camera2D = get_viewport().get_camera_2d()
	if camera and camera.has_method("set_follow_target"):
		camera.set_follow_target(node)
	_camera_bound_local_node = node


# ---------------------------------------------------------------- 剧情机关 flag 同步（Host 权威）

## 玩法节点统一入口：单机/Host 立即生效并广播；Client 转交 Host 复核。
## 返回 true = 本次调用已本地生效；false = 已提交请求，等 Host 回包。
func submit_quest_flag(flag_name: String, value: bool = true) -> bool:
	if flag_name.is_empty():
		return false
	if not net.is_online_session():
		Global.apply_quest_flag(flag_name, value)
		return true
	if net.is_host:
		_broadcast_quest_flag(flag_name, value)
		return true
	quest_flag_request.rpc_id(1, flag_name, value)
	return false


## Host：本地立即生效 + 只向**已就绪**客户端广播。
## ★为什么不用 `apply_quest_flag_rpc.rpc()`（2026-10-12 修「切场景主机端/客户端节点报错」）：
## 裸 `.rpc()` 广播给**所有已连接 peer**，含"本场景尚未加载完、还没上报 scene-ready"的
## 客户端 —— RPC 按节点路径寻址（`<场景根>/NetworkWorld`），对端树上没这个节点 →
## 引擎打印 `Node not found` 并弹报错界面。矿洞钥匙门开门时「先置 flag 再切图」两条 RPC
## 背靠背发出（teleport_point._do_teleport），最容易撞上这个竞态。
## 未就绪客户端不会漏 flag：它 ready 后走 `quest_flag_sync_request` 全量拉取（见 world_snapshot）。
func _broadcast_quest_flag(flag_name: String, value: bool) -> void:
	Global.apply_quest_flag(flag_name, value)
	_send_to_ready_clients(&"apply_quest_flag_rpc", [flag_name, value])


@rpc("any_peer", "call_remote", "reliable")
func quest_flag_request(flag_name: String, value: bool) -> void:
	## Client → Host 的 flag 请求。LAN 合作场景，与拾取请求同级信任，不再二次校验。
	if not net.is_host:
		return
	_broadcast_quest_flag(flag_name, value)


## Host → 客户端：应用一个剧情 flag。仅由 `_broadcast_quest_flag`（收口）调用。
## ⚠ 改回 `authority` + `call_remote`（不再 `call_local`）：Host 自身由 `_broadcast_quest_flag`
## 直接调用 `Global.apply_quest_flag` 生效，无需本 RPC 回环；`call_remote` 也避免 Host
## 把包也投给自己造成重复应用。
@rpc("authority", "call_remote", "reliable")
func apply_quest_flag_rpc(flag_name: String, value: bool) -> void:
	Global.apply_quest_flag(flag_name, value)


# ---------------------------------------------------------------- 关键道具拾取点（Host 权威事务）

## 关键道具拾取点统一入口：单机/Host 直接走节点上的 host_commit_pickup；
## Client 提交请求，由 Host 校验距离与状态后代为结算。
func request_quest_pickup(node_path: NodePath) -> void:
	if net.is_host:
		_try_host_quest_pickup(int(net.my_peer_id), node_path)
	else:
		quest_pickup_request.rpc_id(1, node_path)


@rpc("any_peer", "call_remote", "reliable")
func quest_pickup_request(node_path: NodePath) -> void:
	if not net.is_host:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender > 1:
		_try_host_quest_pickup(sender, node_path)


func _try_host_quest_pickup(peer_id: int, node_path: NodePath) -> void:
	if _host_finale_actions_blocked():
		return
	if not net.is_host or not _players.has(peer_id):
		return
	var scene := MAP_SCENE_QUERY.get_map_root(get_tree())
	var pickup := (scene.get_node_or_null(node_path) if scene else null) as Node2D
	if not is_instance_valid(pickup) or not pickup.has_method("host_commit_pickup"):
		return
	var entry: Dictionary = _players[peer_id]
	var player := _player_node(entry)
	var state := entry.get("state") as PlayerState
	if not is_instance_valid(player) or player.global_position.distance_to(pickup.global_position) > 96.0:
		print("[NetworkWorld] QUEST_PICKUP 拒绝: peer=%d 距离过远 path=%s" % [peer_id, node_path])
		return
	pickup.call("host_commit_pickup", state)


## ── 爆破墙放置炸药请求（Client → Host；距离/资格由墙内 host_commit_place 校验）──
func request_wall_place(node_path: NodePath) -> void:
	if net.is_host:
		_try_host_wall_place(int(net.my_peer_id), node_path)
	else:
		wall_place_request.rpc_id(1, node_path)


@rpc("any_peer", "call_remote", "reliable")
func wall_place_request(node_path: NodePath) -> void:
	if not net.is_host:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender > 1:
		_try_host_wall_place(sender, node_path)


func _try_host_wall_place(peer_id: int, node_path: NodePath) -> void:
	if _host_finale_actions_blocked():
		return
	if not net.is_host or not _players.has(peer_id):
		return
	var scene := MAP_SCENE_QUERY.get_map_root(get_tree())
	var wall := (scene.get_node_or_null(node_path) if scene else null) as Node2D
	if not is_instance_valid(wall) or not wall.has_method("host_commit_place"):
		return
	var entry: Dictionary = _players[peer_id]
	var player := _player_node(entry)
	if not is_instance_valid(player):
		return
	## 不在这里做距离校验：墙的层原点可能在地图角落，最近格距离由墙自己算
	wall.call("host_commit_place", player)

## 成就系统入口（**preload 常量而不是 class_name**：本项目 class_name 不进全局类缓存，
## 跨文件按名字引用会在 headless / 导出时报 Parse Error —— 见 MEMORY「class_name 不跨文件」）。
const ACHIEVEMENTS := preload("res://script/achievements.gd")
