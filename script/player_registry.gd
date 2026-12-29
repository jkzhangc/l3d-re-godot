extends Node

## ── 架构定位 ──
## 系统：玩家座位注册表 ｜ 层：单例（autoload: Players）
## 联机：联机按 peer 建座位，Host 写入
## 职责：维护「座位（PlayerState 数据）」与「实体（Player 节点）」两层映射，替代过去散落各处的 _find_player()。
## 依赖：PlayerState；被 State.get_player_state()、Director、NetworkWorld 查询

## 玩家座位与实体注册表（autoload 名：Players）
##
## 两层概念：
##   · 座位（seat）—— 数据层，一份 PlayerState。单人模式下每个队伍成员一个座位；
##                     联机模式下每个 peer 一个座位（座位表语义，见 owner_peer_id）。
##   · 实体（entity）—— 节点层，场景里的 Player 节点。
##                     单人模式全场只有 1 个实体，绑定在 active_seat_index 那个座位上；
##                     联机模式下每个座位各有 1 个实体。
##
## 存在意义：替代散落在 7 个文件里的 _find_player()（各自遍历 group 或递归场景树取
## 第一个 CharacterBody2D），并把「当前玩家状态」从 Global 的顶层单值里解放出来。
##
## 【生命周期约定】PlayerState 是跨场景/存档可保存的数据；实体 Node2D 只在当前地图有效。
## 玩家 _ready() 注册实体，退出树或换图时应解除绑定。调用者若缓存实体引用，必须先
## is_instance_valid()；需要跨图保留的内容应缓存 PlayerState 或经 NetworkManager 的会话状态读取。
## 联机动态玩家由 NetworkWorld 负责创建和绑定，不能按单机 active_seat 自动推断归属。

const DEFAULT_CHARACTER_PATH: String = "res://object/character_nobita.tres"

# ═══════════════════════════════════════
# 座位（数据层）
# ═══════════════════════════════════════
var seats: Array[PlayerState] = []
## 单人：当前操控的座位；联机：本地玩家的座位
var active_seat_index: int = 0
## 座位表是否由「角色选择菜单 / 磁盘存档 / checkpoint」正式填充过。
## 懒创建的默认座位不算。Global.try_load_or_init() 用它判断是否要初始化新游戏 ——
## 不能用 seat_count()==0，因为其他游戏流程调用 get_active_state() 时也可能触发懒创建。
var seats_authored: bool = false

# ═══════════════════════════════════════
# 急救喷雾队伍库存（2026-09-13 用户定稿）
# ═══════════════════════════════════════
## 单机：队伍共用池（上限 10）；联机：每人各自持有（上限 3，座位字段不变）。
const SPRAY_POOL_MAX: int = 10
const SPRAY_CAP_PER_SEAT_MULTI: int = 3
var team_spray_count: int = 0
var team_spray_item: ItemData = null


func is_online_session() -> bool:
	var net: Node = get_node_or_null("/root/Net")
	return net != null and net.has_method("is_online_session") and bool(net.is_online_session())


## 急救喷雾是否走单机共用池（联机走座位各自持有）。
func using_shared_spray_pool() -> bool:
	return not is_online_session()


## 队伍喷雾总容量：单机=共用池 10；联机=座位数×3。
func spray_capacity_total() -> int:
	return SPRAY_CAP_PER_SEAT_MULTI * seat_count() if is_online_session() else SPRAY_POOL_MAX


## 联机模式下每个座位的喷雾持有上限（单机共用池模式下座位不再各自持有，返回兼容值）。
func spray_per_seat_cap() -> int:
	return SPRAY_CAP_PER_SEAT_MULTI if is_online_session() else 1


## 队伍当前喷雾总数（HUD/日志用）。
func spray_total() -> int:
	if is_online_session():
		var total: int = 0
		for s: PlayerState in seats:
			if s:
				total += s.healing_item_count
		return total
	return team_spray_count


## 单机共用池：尝试放入一支喷雾。满了返回 false（调用方让物品留在地上）。
func try_add_team_spray(item: ItemData) -> bool:
	if is_online_session() or team_spray_count >= SPRAY_POOL_MAX:
		return false
	team_spray_count += 1
	team_spray_item = item
	return true


## 单机共用池：消耗一支，返回其 ItemData；空池返回 null。联机不使用此入口。
func consume_team_spray() -> ItemData:
	if is_online_session() or team_spray_count <= 0:
		return null
	## ★2026-10-03 防御：count>0 但 item 为 null 时**不能扣数量**。
	## 旧实现先 `count -= 1` 再返回 item，于是「有数量但资源丢失」时
	## 返回 null（调用方判定失败）+ 白扣一支 → 玩家看到「喷雾用不了且数字在掉」。
	## 根因在 `Global.restore_checkpoint()`（clear_seats 清了 item 却只恢复 count），
	## 已在 Global 侧修好；这里是幂等兜底，防止将来别的路径再造成同样症状。
	if team_spray_item == null:
		push_warning("[Players] 急救喷雾池 count=%d 但缺少 ItemData，本次不扣数量"
			% team_spray_count)
		return null
	team_spray_count -= 1
	return team_spray_item


## 消耗一支急救喷雾的**唯一规则入口**：
##   单机 = 队伍共用池；
##   联机 = **只用自己那一格**（2026-09-24 用户定稿：每人独立槽位，自己捡自己用）
##          —— 自己没有就消耗失败（返回 null），绝不扣队友的。
## 返回被消耗的 ItemData（无则 null）。
##
## 【为什么必须共用】2026-09-24 用户实测「联机里喷雾像是共用的」：单机玩家（player.gd
## use_healing_item / _try_auto_spray_revive）与 Host 权威侧（network_world 的
## healing_use_request 处理）各写一份消耗逻辑，两端规则一旦漂移就会出现「客户端扣了但
## 主机没扣」这类账目不一致。收敛到本函数后两端必然同一条规则。
func consume_spray_for(state: PlayerState) -> ItemData:
	if not is_online_session():
		return consume_team_spray()
	if not state:
		return null
	return state.use_healing_item()


## HUD「急救喷雾」数字的取值口径（2026-09-24 用户定稿）：
##   单机 = 队伍共用池总数（沿用 2026-09-13 定稿）；
##   联机 = **本地座位自己的持有数** —— 联机喷雾是每个玩家独立的槽位（自己捡自己用），
##          旧实现显示 spray_total()（全座位求和）会让客户端看到主机的数量、自己恒 0，
##          表现成「捡到的喷雾算在主机头上」。
func spray_display_count() -> int:
	if not is_online_session():
		return team_spray_count
	var state := get_active_state()
	return state.healing_item_count if state else 0

# ═══════════════════════════════════════
# 实体（节点层）
# ═══════════════════════════════════════
var _entities: Array[Node2D] = []          ## 所有已注册的玩家实体节点
var _local_entity: Node2D = null           ## 本客户端操控的实体（单人 = 唯一那个）
var _seat_of_entity: Dictionary = {}       ## 实体 instance_id → seat_index


func _ready() -> void:
	# 显式初始化容器（防 Godot 4 类级默认值跨实例共享，沿用项目既有约定）
	seats = []
	_entities = []
	_seat_of_entity = {}


# ═══════════════════════════════════════
# 座位查询
# ═══════════════════════════════════════

func seat_count() -> int:
	return seats.size()


func get_seat(i: int) -> PlayerState:
	if i < 0 or i >= seats.size():
		return null
	return seats[i]


## 取当前激活座位的状态。**保证非 null** —— 座位表为空时懒创建座位 0。
## 单角色回退模式（未走角色选择菜单直接进图）依赖这个兜底。
func get_active_state() -> PlayerState:
	if seats.is_empty():
		_create_default_seat()
	if active_seat_index < 0 or active_seat_index >= seats.size():
		active_seat_index = 0
	return seats[active_seat_index]


func living_seat_count() -> int:
	var n: int = 0
	for s: PlayerState in seats:
		if s and s.is_alive():
			n += 1
	return n


## 从 from 座位往后找下一个存活座位（不含 from 自己）。找不到返回 -1。
## 替代 character_switch_manager.gd 的 _find_next_living_member()。
func next_living_seat(from: int) -> int:
	var size: int = seats.size()
	if size <= 1:
		return -1
	for offset: int in range(1, size):
		var idx: int = (from + offset) % size
		var s: PlayerState = seats[idx]
		if s and s.is_alive():
			return idx
	return -1


# ═══════════════════════════════════════
# 刷怪倍率（按**真人**玩家数）
# ═══════════════════════════════════════
#
# 2026-09-25 用户需求：多人模式刷怪量随人数递增（防守战 / 导演尸潮 / 普通刷怪统一口径）。
#   1~2 人 = 1.0×，3 人 = 1.5×，4 人 = 2.0×（≥4 人沿用 2.0×）。
#
# ★ 人数 ≠ seat_count()：单机里一名玩家可以编 3 个角色（Q 切人），座位数是 3，
#   但真人只有 1 个 —— 用座位数当人数会让**单人游戏**误吃 1.5~2.0 倍刷怪。
#   因此这里只统计「已被 peer 认领的座位」（联机会话由 rebuild_network_seats 写入
#   owner_peer_id）；单机（无 peer 认领）恒为 1。

const SPAWN_SCALE_TABLE: Array[float] = [1.0, 1.0, 1.5, 2.0]   ## index = 真人玩家数 - 1


## 本局真人数（联机 = 认领了座位的 peer 数；单机 = 1）。
func spawn_player_count() -> int:
	var owned: int = 0
	for s: PlayerState in seats:
		if s != null and s.owner_peer_id > 0:
			owned += 1
	return maxi(owned, 1)


## 当前刷怪倍率 = 「按真人数的倍率」×「单人难度倍率」。
## ★单人难度（2026-10-01 用户拍板）：简单 0.5 / 普通 0.75 / 困难 1.0 / 最高 1.25，
## **只在单人生效** —— 多人局照旧只按人数（4 人 + 最高难度不要叠成 2.5×）。
## ── 尸潮刷怪倍率（**吃难度**）──
## 2026-10-29 晚 用户二次定稿：「数量还是跟难度改变，比例和之前一样；正常补怪各难度一样，
## 尸潮补怪不是」。所以：**尸潮相关**（入场规模 / 峰值维持数 / 每批补给）走这里 = 人数表 × 难度；
## **常态补怪**（游荡者 / 加压预算 / 喘息补位）走 `ambient_spawn_scale()`，不吃难度。
func spawn_scale() -> float:
	var n: int = spawn_player_count()
	var idx: int = mini(n, SPAWN_SCALE_TABLE.size()) - 1
	var base: float = SPAWN_SCALE_TABLE[maxi(idx, 0)]
	if n <= 1:
		base *= _difficulty_spawn_scale()
	return base


## 单人难度倍率。取不到 Global（harness / 无 autoload 的裸实例）时按 1.0 ——
## 用例里的裸注册表不该因为"当前选的难度"而抖。
func _difficulty_spawn_scale() -> float:
	var g: Node = get_node_or_null("/root/Global")
	if g == null or not g.has_method("difficulty_spawn_scale"):
		return 1.0
	return maxf(0.0, float(g.call("difficulty_spawn_scale")))


## ── 常态补怪倍率（**不吃难度**，只按人数）──
## 走路时遇到的零星丧尸 / 进图游荡者 / 加压预算批次 —— 各难度完全一致。
func ambient_spawn_scale() -> float:
	var n: int = spawn_player_count()
	var idx: int = mini(n, SPAWN_SCALE_TABLE.size()) - 1
	return SPAWN_SCALE_TABLE[maxi(idx, 0)]


func scale_ambient_count(base: int, minimum: int = 1) -> int:
	if base <= 0:
		return base
	return maxi(minimum, int(round(float(base) * ambient_spawn_scale())))


## ── 区域刷怪倍率（**吃难度，比例同血量**）──
## 2026-10-29 三次定稿：区域游荡者 / SpawnZone 保底这类"按区域铺人"的数量，
## 用和敌人血量同一条曲线（简单 0.75 / 普通 1.0 / 困难 1.25 / 最高 1.5）。
## 与"常态补怪"（ambient，各难度一致）分开，是为了让区域密度也参与难度差异。
func area_spawn_scale() -> float:
	var n: int = spawn_player_count()
	var idx: int = mini(n, SPAWN_SCALE_TABLE.size()) - 1
	var base: float = SPAWN_SCALE_TABLE[maxi(idx, 0)]
	if n <= 1:
		base *= _difficulty_area_scale()
	return base


func _difficulty_area_scale() -> float:
	var g: Node = get_node_or_null("/root/Global")
	if g == null or not g.has_method("difficulty_enemy_hp"):
		return 1.0
	return maxf(0.1, float(g.call("difficulty_enemy_hp")))


func scale_area_count(base: int, minimum: int = 1) -> int:
	if base <= 0:
		return base
	return maxi(minimum, int(round(float(base) * area_spawn_scale())))


## 把基准刷怪数量按人数放大。
## base <= 0 原样返回 —— 本工程里 0/负数是"关闭 / 沿用全局"的哨兵值，放大它会改变语义。
## minimum = 放大后的下限（默认 1：倍率再大也不把"该刷 0 只"变成 1 只；
## 反之 base>0 时也不会因为倍率被截断成 0）。
func scale_spawn_count(base: int, minimum: int = 1) -> int:
	if base <= 0:
		return base
	return maxi(minimum, int(round(float(base) * spawn_scale())))


## 同屏**存活上限**的人数倍率（与"刷怪量倍率"分开）。
##
## ★2026-10-30 用户定稿：多人基础上限随人数递增，不再用"每人 +5"的温和曲线。
##   基准 = 地图 `max_active_common`（默认 50）：
##     1 人 = 50（再乘难度 active_cap）／2 人 2.0×=100／3 人 2.5×=125／4 人及以上 3.0×=150。
##   多人**不再叠加难度**（否则 4 人 × 专家会变成 3.0×1.3 = 3.9×，与人数的本意重复）。
##
## 【成本提示】实体数是物理/渲染成本的直接来源。2026-09-26 的推挤优化前，
## 80 只 headless 就到 36ms/帧并出现 250ms 级尖峰；优化后同一基准约 5.6ms/帧（噪声较大）。
## 120 只尚未实测 —— 满员多人若出现掉帧，优先回调本表，而不是刷怪量。
## 2026-11-02 基础上限 40→50 后，4 人上限到 150，更需要实测把关。
const ACTIVE_CAP_MP_SCALE_TABLE: Array[float] = [2.0, 2.5, 3.0]  ## index = 真人玩家数 - 2


func scaled_active_cap(base: int) -> int:
	if base <= 0:
		return base
	var n: int = spawn_player_count()
	var cap: int
	if n <= 1:
		## ★难度只参与单人（2026-10-29 用户要求「区域数量也按难度的比例」）：
		## 简单 0.8 / 普通 1.0 / 困难 1.15 / 专家 1.3。
		cap = int(round(float(base) * _difficulty_active_cap()))
	else:
		var idx: int = clampi(n - 2, 0, ACTIVE_CAP_MP_SCALE_TABLE.size() - 1)
		cap = int(round(float(base) * ACTIVE_CAP_MP_SCALE_TABLE[idx]))
	return maxi(cap, 1)


## 难度 → 同屏上限倍率。取不到 Global 时按 1.0（裸注册表用例不受难度影响）。
func _difficulty_active_cap() -> float:
	var g: Node = get_node_or_null("/root/Global")
	if g == null or not g.has_method("difficulty_active_cap"):
		return 1.0
	return maxf(0.1, float(g.call("difficulty_active_cap")))


# ═══════════════════════════════════════
# 座位维护
# ═══════════════════════════════════════

func clear_seats() -> void:
	seats.clear()
	active_seat_index = 0
	seats_authored = false
	team_spray_count = 0
	team_spray_item = null
	clear_entity_bindings()


## 场景切换时只清除已释放的玩家节点绑定；保留座位和跨图 PlayerState。
func clear_entity_bindings() -> void:
	_entities.clear()
	_seat_of_entity.clear()
	_local_entity = null


## 按网络 owner 查座位；同一 peer 在联机座位表中只能出现一次。
func find_seat_by_owner_peer_id(peer_id: int) -> int:
	if peer_id <= 0:
		return -1
	for index: int in range(seats.size()):
		var state: PlayerState = seats[index]
		if state and state.owner_peer_id == peer_id:
			return index
	return -1


## 追加一个座位，返回其索引。会同步写入 state.seat_index。
func add_seat(state: PlayerState) -> int:
	if not state:
		return -1
	var idx: int = seats.size()
	state.seat_index = idx
	seats.append(state)
	return idx


## 用新的权威 PlayerState 替换既有座位，保留该座位的实体绑定。
func replace_seat(index: int, state: PlayerState) -> bool:
	if index < 0 or index >= seats.size() or not state:
		return false
	seats[index] = state
	state.seat_index = index
	return true


## 开始联机时优先接管当前本地/无主座位，保留角色、装备、弹药与 HP。
func claim_active_seat_for_peer(peer_id: int) -> PlayerState:
	if peer_id <= 0:
		return null
	var owned_index := find_seat_by_owner_peer_id(peer_id)
	if owned_index >= 0:
		active_seat_index = owned_index
		return seats[owned_index]
	var active_state := get_active_state()
	if active_state and active_state.owner_peer_id == 0:
		active_state.owner_peer_id = peer_id
		active_state.seat_index = active_seat_index
		return active_state
	return null


## 用当前会话 peer 重建稳定、连续的联机座位表，并移除默认/断线/重复座位。
## 调用方若已经创建场景实体，应在调用后重新注册实体到新的 seat_index。
func rebuild_network_seats(peer_ids: Array[int], states_by_peer: Dictionary = {}) -> void:
	var sorted_peer_ids: Array[int] = []
	for peer_id: int in peer_ids:
		if peer_id > 0 and peer_id not in sorted_peer_ids:
			sorted_peer_ids.append(peer_id)
	sorted_peer_ids.sort()
	var old_active_state: PlayerState = get_seat(active_seat_index)
	var rebuilt: Array[PlayerState] = []
	for peer_id: int in sorted_peer_ids:
		var state := states_by_peer.get(peer_id) as PlayerState
		if not state:
			var old_index := find_seat_by_owner_peer_id(peer_id)
			if old_index >= 0:
				state = seats[old_index]
		if not state:
			continue
		state.owner_peer_id = peer_id
		state.seat_index = rebuilt.size()
		rebuilt.append(state)
	seats = rebuilt
	active_seat_index = rebuilt.find(old_active_state)
	if active_seat_index < 0:
		active_seat_index = 0


## 切换激活座位。单人模式下本地实体随之换绑到新座位。
func set_active_seat(i: int) -> void:
	if i < 0 or i >= seats.size():
		return
	active_seat_index = i
	# 单人模式：全场只有一个实体节点，它现在代表新座位
	if _local_entity and is_instance_valid(_local_entity):
		_seat_of_entity[_local_entity.get_instance_id()] = i


func _create_default_seat() -> void:
	var cd: CharacterData = null
	if ResourceLoader.exists(DEFAULT_CHARACTER_PATH):
		var res: Resource = load(DEFAULT_CHARACTER_PATH)
		if res is CharacterData:
			# duplicate() 保证座位独占实例，不污染资源缓存里的 .tres 母本
			cd = (res as CharacterData).duplicate() as CharacterData
	var st: PlayerState = PlayerState.new()
	st.init_from_character(cd, DEFAULT_CHARACTER_PATH)
	add_seat(st)
	active_seat_index = 0
	print("[Players] 座位表为空，已懒创建默认座位 0: %s" % st.describe())


# ═══════════════════════════════════════
# 实体注册
# ═══════════════════════════════════════

## 由 player.gd 的 _ready() 调用。seat_index 传 -1 表示绑定到当前激活座位。
func register_entity(node: Node2D, seat_index: int = -1) -> void:
	if not node or not is_instance_valid(node):
		return
	if seat_index < 0:
		seat_index = active_seat_index
	if not _entities.has(node):
		_entities.append(node)
	_seat_of_entity[node.get_instance_id()] = seat_index
	if not _local_entity or not is_instance_valid(_local_entity):
		_local_entity = node
	print("[Players] 实体注册: %s → 座位 %d" % [node.name, seat_index])


## 明确指定当前客户端的本地实体（联机由 NetworkWorld 在快照落地后调用）。
func set_local_entity(node: Node2D) -> void:
	_local_entity = node if node and is_instance_valid(node) else null


func unregister_entity(node: Node2D) -> void:
	if not node:
		return
	_entities.erase(node)
	_seat_of_entity.erase(node.get_instance_id())
	if _local_entity == node:
		_local_entity = null


# ═══════════════════════════════════════
# 实体查询
# ═══════════════════════════════════════

## 本机玩家是否**正举着投掷物**（READY / AIM 都算）。
## 2026-11-01 用户需求：投掷瞄准时「投掷减格键」是 D，而 D 同时是「功能键」——
## 交互物（弹药箱 / 防守机器 / 开关 / 医疗箱 / 存档点 / 补给点）统一用它把功能键让位，
## 否则按一次 D 会同时"调距离 + 触发交互"。
func local_player_is_throwing() -> bool:
	var p: Node2D = get_local_entity()
	return is_instance_valid(p) and p.get("in_throwable_state") == true


## 本机玩家是否正搬着油桶（2026-11-21）：拾取物据此主动让路，
## 功能键(D)在持桶时只用于「放下」。
func local_player_is_carrying_oil_barrel() -> bool:
	var p: Node2D = get_local_entity()
	if p == null or not is_instance_valid(p):
		return false
	var st: PlayerState = get_state_for_entity(p)
	return st != null and st.carried_oil_barrel


## 本客户端操控的玩家实体。替代全部 _find_player()。
## 未注册时回退到 group("player") 扫描（兼容 _ready() 时序竞争）。
func get_local_entity() -> Node2D:
	if _local_entity and is_instance_valid(_local_entity):
		return _local_entity
	_local_entity = null
	var found: Node2D = _scan_group_for_player()
	if found:
		register_entity(found)
	return found


func get_entity_for_seat(i: int) -> Node2D:
	_prune_invalid()
	for node: Node2D in _entities:
		if _seat_of_entity.get(node.get_instance_id(), -1) == i:
			return node
	return null


## 取得场景实体对应的座位状态。不要把「本地/激活座位」当作调用方实体的状态：
## 单人角色切换时实体会跟随 active_seat 重新绑定；未来联机时每个实体各自映射一个座位。
func get_state_for_entity(node: Node2D) -> PlayerState:
	if not node or not is_instance_valid(node):
		return null
	_prune_invalid()
	var seat_index: int = _seat_of_entity.get(node.get_instance_id(), -1)
	if seat_index < 0:
		# 兼容 _ready() / group 扫描的时序：首次查询时注册到当前激活座位。
		register_entity(node)
		seat_index = _seat_of_entity.get(node.get_instance_id(), active_seat_index)
	if seats.is_empty():
		_create_default_seat()
	return get_seat(seat_index)


## 全部在场玩家实体。exclude_dying=true 时跳过正在死亡的（对应旧 _find_player 里
## 的 `_is_dying` 跳过逻辑，见 director.gd）。
func all_entities(exclude_dying: bool = true) -> Array[Node2D]:
	_prune_invalid()
	# 兜底：一个都没注册时扫一次 group（兼容 _ready() 时序竞争）
	if _entities.is_empty():
		var found: Node2D = _scan_group_for_player()
		if found:
			register_entity(found)
	var out: Array[Node2D] = []
	for node: Node2D in _entities:
		if exclude_dying and node.get("_is_dying") == true:
			continue
		out.append(node)
	return out


## 距 pos 最近的玩家实体。多目标索敌 / 传送点 / Director 生成距离用。
func nearest_entity_to(pos: Vector2, exclude_dying: bool = true) -> Node2D:
	var best: Node2D = null
	var best_dist: float = INF
	for node: Node2D in all_entities(exclude_dying):
		var d: float = pos.distance_squared_to(node.global_position)
		if d < best_dist:
			best_dist = d
			best = node
	return best


# ═══════════════════════════════════════
# 内部
# ═══════════════════════════════════════

func _prune_invalid() -> void:
	var i: int = _entities.size() - 1
	while i >= 0:
		if not is_instance_valid(_entities[i]):
			_entities.remove_at(i)
		i -= 1


## 与旧 _find_player() 相同的鸭子类型判定：CharacterBody2D + has_method("get_weapon_data")
func _scan_group_for_player() -> Node2D:
	var tree: SceneTree = get_tree()
	if not tree:
		return null
	for n: Node in tree.get_nodes_in_group("player"):
		if n is CharacterBody2D and is_instance_valid(n):
			return n as Node2D
	return null


# ═══════════════════════════════════════
# 调试
# ═══════════════════════════════════════

func describe() -> String:
	var lines: Array[String] = []
	lines.append("[Players] 座位=%d 激活=%d 实体=%d" % [seats.size(), active_seat_index, _entities.size()])
	for i: int in range(seats.size()):
		var mark: String = "→" if i == active_seat_index else " "
		lines.append("  %s %s" % [mark, seats[i].describe()])
	return "\n".join(lines)
