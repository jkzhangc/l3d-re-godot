@tool
extends Node2D

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：武器掉落物 ｜ 层：玩法（Node2D）
## 联机：Client 请求 / Host 校验提交
## 职责：地面武器掉落物：踏步动画、按住拾取进度环、单机直接替换与联机请求式拾取。
## 依赖：WeaponData、PlayerState、NetworkWorld

## 地面武器掉落物。
##
## 单机：本地节点完成拾取/替换并生成旧武器掉落；联机：Client 只提交请求，Host
## 验证距离、槽位和物品 ID 后修改权威 PlayerState，再广播结果。
## network_presentation_only=true 只表示该镜像不能发起拾取请求，不能误用于仍需交互的掉落物。
## 武器拾取物 — 放在地图上供玩家拾取
##
## VX Ace 精灵渲染（与玩家/子弹相同）：通过 char_idx 选择角色，
## 通过踏步帧序列实现原地踏步动画。


# ═══════════════════════════════════════
# 精灵帧常量
# ═══════════════════════════════════════
const FRAME_W: int = 48
const FRAME_H: int = 64
const CHARS_PER_ROW: int = 4
## 行走图文件名特殊前缀（`$` = 单角色表）解析，见 script/vx_walk_sheet.gd
const WALK := preload("res://script/vx_walk_sheet.gd")
const DIRECTIONS: int = 4
## 提示文字统一渲染层（不被角色/图块遮挡、不吃夜图暗度），见 script/ui/hint_text_layer.gd
const HINT_LAYER := preload("res://script/ui/hint_text_layer.gd")
enum FaceDir { DOWN = 0, LEFT = 1, RIGHT = 2, UP = 3 }

## 武器拾取物模板场景（用于掉落生成）
const PICKUP_SCENE := preload("res://object/weapon_pickup.tscn")

# ═══════════════════════════════════════
# 堆叠仲裁与掉落间距（2026-09-16 用户反馈）
# ═══════════════════════════════════════
## 用户反馈①：多把武器堆在一起会被"一起拾取"、玩家无法选择
##   → 只有**离玩家最近**的武器拾取物可以动手；且一次"靠近"只自动捡一件，
##     走开 AUTO_REARM_DISTANCE 或换场景后重新武装（靠站位选想要的武器）。
## 用户反馈②：替换/丢弃的武器掉在玩家脚下会和附近掉落物叠在一起
##   → 落点自动避让，与已有地面掉落物保持 DROP_MIN_GAP 以上。
const PICKUP_GROUP := &"ground_pickup"          ## 全部地面掉落物（武器/治疗/投掷物）→ 落点避让用
const WEAPON_PICKUP_GROUP := &"weapon_pickup"   ## 仅武器拾取物 → 最近者仲裁用
## 交互判定（点击一下 / 按住）的唯一入口，见 script/pickup_interaction.gd。
const PickupInteraction := preload("res://script/pickup_interaction.gd")
## 交互优先级仲裁（2026-11-02：拾取优先于存档/医疗箱/补给/开关等）。
const INTERACT_PRIORITY := preload("res://script/interact_priority.gd")
const DROP_MIN_GAP: float = 24.0                ## 掉落物之间的最小间距（像素，用户定稿约 24）
## 掉落物精灵的视觉占位采样点（相对脚点）。48×64 行走图、Sprite2D 偏移 (0,-8)：
## 脚点可站 ≠ 图不压墙 —— 贴着墙掉时图的左右仍可能盖在墙格上，看起来就是"掉进墙里"。
## 只取「脚点 + 左右腰」三点：上半身（-20 以上）在墙面上沿外露是正常观感，
## 也把它算成阻挡会让窄道/墙根一律无解（实测 60 次贴墙掉落有 16 次被迫退回脚下）。
const DROP_VISUAL_PROBES: Array[Vector2] = [
	Vector2(0, 0), Vector2(-10, -6), Vector2(10, -6),
]
## 落点避墙判据（2026-09-26）：与传送落点 / 多人补位 / 固定刷怪点**共用同一个解析器**
## —— 图块碰撞（任一物理层，含 physics_layer_0 角色层）+ 物理探测 + require_tile。
## 用 preload 常量而不是全局类名：新建脚本的 class_name 要等编辑器重扫才进
## global_script_class_cache，headless 跑用例时那份缓存是旧的（会直接 Parse Error）。
const SPOT_SCRIPT := preload("res://script/director/spawn_spot_resolver.gd")
## 落点探测半径（px）：掉落物贴图约半格，取玩家盒半宽同级即可。
const DROP_PROBE_RADIUS: float = 14.0
const AUTO_REARM_DISTANCE: float = 64.0         ## 自动拾取后走开多远才重新武装
## 拾取范围（像素）。**必须与 weapon_pickup.tscn / healing_pickup.tscn 的 Area2D
## CircleShape2D.radius 保持一致**（24 → 16，2026-09-23 用户：拾取范围调小一些）。
const PICKUP_RANGE: float = 16.0
## 联机路径的本地距离判定 = PICKUP_RANGE(16) + 玩家碰撞半宽(12)，与单机 Area2D
## 触发半径等价（单机走物理重叠，联机走中心距 —— 两者须同值，否则两端手感不一致）。
const PICKUP_REACH: float = 28.0
## 掉落落点沿玩家朝向推远的距离（像素）。2026-09-23 用户：丢下的武器要离玩家远一些
## —— 落点必须落在 PICKUP_REACH(28) 之外，否则刚脱手就会被自己的自动拾取捡回。
const DROP_PUSH_DISTANCE: float = 40.0

## 自动拾取闩锁（static 跨实例共享；换场景或走远自动解除）
static var _auto_pick_latch: bool = false
static var _auto_pick_pos: Vector2 = Vector2.ZERO
static var _auto_pick_scene: String = ""


## 自动拾取是否已重新武装：未捡过 / 已换场景 / 已走开足够远。
static func auto_pickup_armed(tree: SceneTree, player: Node2D) -> bool:
	if not _auto_pick_latch:
		return true
	var scene_path: String = ""
	if tree and MAP_SCENE_QUERY.get_map_root(tree):
		scene_path = MAP_SCENE_QUERY.get_map_root(tree).scene_file_path
	if scene_path != _auto_pick_scene:
		_auto_pick_latch = false
		return true
	if is_instance_valid(player) \
			and player.global_position.distance_to(_auto_pick_pos) > AUTO_REARM_DISTANCE:
		_auto_pick_latch = false
		return true
	return false


## 记一次自动拾取：在玩家当前位置锁上闩锁（走开才解除）。
static func mark_auto_picked(tree: SceneTree, player: Node2D) -> void:
	_auto_pick_latch = true
	_auto_pick_pos = player.global_position if is_instance_valid(player) else Vector2.ZERO
	_auto_pick_scene = MAP_SCENE_QUERY.get_map_root(tree).scene_file_path if tree and MAP_SCENE_QUERY.get_map_root(tree) else ""


## 掉落落点的朝向推远向量：优先取玩家的朝向单位向量，取不到则退回「朝下」。
## 单机与联机（Host 权威掉落）共用，保证两端落点规则一致。
static func drop_push_vector(player: Node2D) -> Vector2:
	var facing: Vector2 = Vector2(0, 1)
	if is_instance_valid(player) and player.has_method("get_facing_vector"):
		var raw: Variant = player.call("get_facing_vector")
		if raw is Vector2 and (raw as Vector2) != Vector2.ZERO:
			facing = raw as Vector2
	return facing * DROP_PUSH_DISTANCE


## 掉落落点基准 = 玩家位置沿朝向推远 DROP_PUSH_DISTANCE。
## 单机（drop_weapon_for_player）与联机 Host 权威掉落（network_world._spawn_host_dropped_weapon）
## 共用同一入口，保证两端落点规则一致、且都在拾取范围外（刚丢下不会被自己自动捡回）。
static func drop_landing_position(player: Node2D) -> Vector2:
	if not is_instance_valid(player):
		return Vector2.ZERO
	return player.global_position + drop_push_vector(player)


## 找一个可用落点：**绝不压进有物理层的图块**，且尽量与已有地面掉落物保持 ≥min_gap。
## 先试基准点，再按环形由近及远扩散。`is_free` 可注入（默认走 SpawnSpotResolver），
## 便于 harness 用假判定做单测。
##
## ⚠ 2026-09-25 用户实测「换武器时掉落物有时会掉进墙壁里」→ 加了避墙。
## ⚠ 2026-09-26 用户复测「**还是**会掉进有物理层的图块里（墙壁、屋顶）」→ 根因是
##   旧实现的第 ② 轮把 **"不在墙里"这条也一并放宽了**（只要间距够，墙里照收）。
##   现在：「不压进有物理层的图块」是**硬不变量**，任何一轮都不放宽；
##   逐轮放宽的只有**掉落物之间的间距**，并按「近环 → 远环」三段搜索兜底。
## ⚠ 2026-11-02 用户复测「替换武器时**仍然**会到不可通行的图块上」→ 根因不在判据本身，
##   而在搜索圆心：`base` = 玩家沿朝向推远 40px，贴着墙换枪时它直接**跨过一格墙**落到墙
##   另一侧（可站，但要走远路/根本过不去，画面又压在墙上）。传入 `anchor`（= 玩家坐标）
##   后改为围绕玩家搜、并加**图块视线**判定：候选点与玩家之间不允许被墙隔断。
static func find_free_drop_position(tree: SceneTree, base: Vector2, min_gap: float = DROP_MIN_GAP,
		is_free: Callable = Callable(), anchor: Variant = null) -> Vector2:
	if tree == null:
		return base
	var free_check: Callable = is_free if is_free.is_valid() else _default_free_check(tree)
	var others: Array[Vector2] = []
	for n: Node in tree.get_nodes_in_group(PICKUP_GROUP):
		if n is Node2D and is_instance_valid(n) and not n.is_queued_for_deletion():
			others.append((n as Node2D).global_position)

	## ── 新路径（有玩家坐标）：围绕玩家、朝向优先、不跨墙 ──
	if anchor is Vector2:
		var origin: Vector2 = anchor
		var world: Node2D = _resolve_world_node(tree)
		var pref: Vector2 = base - origin
		pref = pref.normalized() if pref.length_squared() > 0.01 else Vector2.ZERO
		var dirs: Array[Vector2] = []
		for i: int in 16:
			dirs.append(Vector2(cos(TAU * float(i) / 16.0), sin(TAU * float(i) / 16.0)))
		## 朝向方向排最前：贴墙换枪时优先把枪放在"看得到的那一侧"。
		if pref != Vector2.ZERO:
			dirs.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.dot(pref) > b.dot(pref))
		var radii: Array[float] = [
			DROP_PUSH_DISTANCE, DROP_MIN_GAP * 2.0, DROP_MIN_GAP * 3.0,
			DROP_MIN_GAP * 4.0, DROP_MIN_GAP * 6.0, DROP_MIN_GAP * 8.0,
		]
		var ordered: Array[Vector2] = []
		for radius: float in radii:
			for d: Vector2 in dirs:
				ordered.append(origin + d * radius)
		## 三段（每段都要求 可用 + 不跨墙）：① 间距达标 → ② 间距只要求不重合 →
		## ③ 完全无视其它掉落物（物品密集的角落也别退回墙里）。
		var loose: Array[Vector2] = []
		var any: Array[Vector2] = []
		for cand: Vector2 in ordered:
			if not bool(free_check.call(cand)):
				continue
			if world != null and not SPOT_SCRIPT.tile_los_clear(world, origin, cand):
				continue
			any.append(cand)
			var gap_ok := true
			var distinct := true
			for o: Vector2 in others:
				var dist: float = cand.distance_to(o)
				if dist < min_gap - 0.01:
					gap_ok = false
				if dist < 1.99:
					distinct = false
			if gap_ok:
				return cand
			if distinct:
				loose.append(cand)
		if not loose.is_empty():
			return loose[0]
		if not any.is_empty():
			return any[0]
		## 四面都放不下（极窄通道）：退回**玩家脚下** —— 玩家站的地方一定可走、可捡回；
		## 退回 base 反而可能正是墙里/墙另一侧（旧实现的最后一跳）。
		push_warning("[WeaponPickup] 掉落落点四周无空位，改放玩家脚下 %s" % origin)
		return origin

	## ── 旧路径（无玩家坐标）：base 周围近环 → 远环，保持既有行为/单测口径 ──
	## 三个搜索段（**每段都要求 free_check 通过**）：
	##  ① 近环 + 间距 ≥ min_gap（正常路径，与旧实现第 ① 轮完全一致）
	##  ② 近环 + 只要求不与别的掉落物**完全重合**（≥2px）—— 掉落物密集的角落
	##  ③ 远环 + ≥2px —— 四面贴墙/窄道，宁可放远一点也不放进墙里
	var scan := func(radii: Array, gap: float) -> Variant:
		for radius: float in radii:
			for i: int in 8:
				var ang: float = TAU * float(i) / 8.0
				var cand: Vector2 = base + Vector2(cos(ang), sin(ang)) * radius
				if not bool(free_check.call(cand)):
					continue
				var ok: bool = true
				for o: Vector2 in others:
					if cand.distance_to(o) < gap:
						ok = false
						break
				if ok:
					return cand
		return null
	var near: Array[float] = [0.0, min_gap, min_gap * 1.5, min_gap * 2.0]
	var far: Array[float] = [min_gap * 3.0, min_gap * 4.0, min_gap * 6.0, min_gap * 8.0]
	var found: Variant = scan.call(near, min_gap - 0.01)
	if not (found is Vector2):
		found = scan.call(near, 1.99)
	if not (found is Vector2):
		found = scan.call(far, 1.99)
	if found is Vector2:
		return found as Vector2
	## 四周确实无处可放（极端狭窄 / 根本没有图块层）：退回基准点并告警 ——
	## 掉落物必须有位置，不能凭空消失；但这条路径现在是**最后**兜底，正常地图到不了。
	push_warning("[WeaponPickup] 掉落落点四周无空位，退回基准点 %s" % base)
	return base


## 默认「落点可用」判定（2026-09-26 换源）：走 **SpawnSpotResolver.is_free**
## —— 与传送落点 / 多人补位 / 固定刷怪点**同一套**判据：
##   ① 图块碰撞：**任一物理层**有碰撞多边形即算墙（墙壁 / 屋顶 / 桌椅都在
##      physics_layer_0「角色层」= collision_layer 1 上）；
##   ② 物理探测 mask 1|4|8：抓铁门 / 防守战机器这类**节点式**碰撞体（图块查不到）；
##   ③ `require_tile`：必须落在**有效图块**上（房间外的黑区既无碰撞也无图块，
##      只查碰撞会被误判成"空位"）。
##
## 【为什么不再用 Director.is_drop_spot_free】它依赖 Director 的图块缓存 ——
## 缓存没建好（无玩家 / 场景刚加载）时**直接放行**；而且会把作者 NoSpawn（禁刷怪层）
## 也算成"不能放"，但 NoSpawn 的语义是"这里别刷怪"，与"掉落物能不能躺在这里"无关。
static func _default_free_check(tree: SceneTree) -> Callable:
	var world: Node2D = _resolve_world_node(tree)
	if world != null:
		return func(pos: Vector2) -> bool:
			## 硬不变量①：脚点不能在图块碰撞格 / 地图外。
			if not SPOT_SCRIPT.is_free(world, pos, DROP_PROBE_RADIUS, true):
				return false
			## 硬不变量②（2026-11-02）：精灵视觉占位也不能压墙 —— 48×64 的图比脚点宽得多，
			## 脚点贴墙外侧时上半身照样盖在墙格上，观感就是"掉进墙里"。
			for off: Vector2 in DROP_VISUAL_PROBES:
				if not SPOT_SCRIPT.is_free(world, pos + off, 3.0, true):
					return false
			return true
	return func(_pos: Vector2) -> bool: return true


## 取一个**已入树**的 Node2D 作为判据锚点（SpawnSpotResolver 需要它取 World2D 与扫描根）。
## 优先当前场景根（地图场景根就是 Node2D），其次本机玩家实体；都没有则返回 null
## （判据退化成"无限制"，与旧行为一致，不会更严）。
static func _resolve_world_node(tree: SceneTree) -> Node2D:
	if tree == null:
		return null
	var scene: Node = MAP_SCENE_QUERY.get_map_root(tree)
	if scene != null:
		var as_2d: Node2D = scene as Node2D
		if as_2d != null and is_instance_valid(as_2d) and as_2d.is_inside_tree():
			return as_2d
	if tree.root != null:
		var players: Node = tree.root.get_node_or_null("Players")
		if players != null and players.has_method("get_local_entity"):
			var entity: Node2D = players.call("get_local_entity") as Node2D
			if entity != null and is_instance_valid(entity) and entity.is_inside_tree():
				return entity
	return null


## 静态入口：把一把武器作为掉落物放到 player 附近（替换掉落 / 玩家主动丢弃共用）。
## 远程武器的弹夹与备弹一并转移到掉落物上（与替换掉落同规则）。
static func drop_weapon_for_player(player: Node2D, wd: WeaponData) -> Node2D:
	if wd == null or not is_instance_valid(player):
		return null
	var tree: SceneTree = player.get_tree()
	if tree == null:
		return null
	## 静态函数里不用 autoload 标识符（热重载/时序差异），走节点路径取 Players。
	var players: Node = player.get_node_or_null("/root/Players")
	var state: PlayerState = null
	if players and players.has_method("get_state_for_entity"):
		state = players.get_state_for_entity(player) as PlayerState
	var pickup: Node2D = PICKUP_SCENE.instantiate()
	apply_weapon_ground_display(pickup, wd)
	if state and wd.is_ranged and wd.magazine_capacity > 0:
		pickup.pickup_magazine_ammo = state.get_magazine_ammo(wd.item_id)
		state.weapon_magazines.erase(wd.item_id)
		## ★备弹**无条件写上去**（含 0）：本字段用「**-1 = 未携带**」的约定，0 是"确实没有备弹"。
		## 旧实现只在 `reserve > 0` 时才写，于是"把备弹打光 → 丢枪 → 捡回来"会回退到
		## `initial_reserve_ammo`（例如步枪 270 发）→ 表现为**子弹回满**（2026-10-02 用户实测）。
		var reserve: int = state.count_ammo_item(wd.ammo_item_id)
		pickup.pickup_reserve_ammo = reserve
		if reserve > 0:
			state.consume_ammo_item(wd.ammo_item_id, reserve)
	## 落点：沿玩家朝向推远 DROP_PUSH_DISTANCE（2026-09-23 用户：丢下的武器要离玩家
	## 远一些，避免刚脱手就被自己的自动拾取捡回），再做与已有掉落物的间距避让。
	## ★不避玩家（2026-10-27 用户定稿）：换枪后的旧武器允许落在玩家附近/脚下 ——
	## 「避玩家」只约束**敌人掉落 / 导演投放**（见 director/loot_dropper.gd 的 free_spot）。
	## 这里也不该改成"正好落在玩家坐标"：DROP_PUSH_DISTANCE 的存在是为了让
	## 「全部丢弃」后空槽不会立刻把刚丢下的武器自动捡回来。
	var base: Vector2 = drop_landing_position(player)
	var parent: Node = null
	if MAP_SCENE_QUERY.get_map_root(tree):
		parent = MAP_SCENE_QUERY.get_map_root(tree).find_child("GroundLayer", true, false)
	if parent == null:
		parent = MAP_SCENE_QUERY.get_map_root(tree) if MAP_SCENE_QUERY.get_map_root(tree) else player.get_parent()
	if parent:
		parent.add_child(pickup)
	## anchor = 玩家坐标：围绕玩家搜落点 + 视线判定，贴墙换枪不会再跨过一格墙落到另一侧。
	## ★入树后再写 `global_position`：候选点是世界坐标，容器（GroundLayer）若带偏移，
	## 先写 `position` 会整体错位 —— 判定"可站"的点与实际落点就不是同一个位置了。
	pickup.global_position = find_free_drop_position(
		tree, base, DROP_MIN_GAP, Callable(), player.global_position)
	print("[拾取] %s 掉落在地上 (%s) | 弹夹=%d 备弹=%d" % [
		wd.item_name, pickup.global_position, pickup.pickup_magazine_ammo, pickup.pickup_reserve_ammo])
	return pickup


## 统一入口：地面显示参数从 WeaponData 读取（2026-09-13 用户反馈：
## 掉落物要完全按武器数据里的来——texture/char/direction/踏步节奏一致走武器配置）。
## texture 优先 pickup_texture，未配回退武器行走图；char_idx/direction/踏步参数
## 一律取武器数据当前值（未配置即脚本默认 char0/dir0，不再用举枪序列顶替）。
## random_pickup / item_manager / _drop_weapon 三条掉落路径共用。
static func apply_weapon_ground_display(pickup: Node2D, wd: WeaponData) -> void:
	pickup.weapon_data = wd
	## ★2026-10-31：**运行时生成的掉落物一律从「满弹夹 / 未携带备弹」起步**。
	## 起因：地图里手摆的 weapon_pickup 节点被存成 `pickup_magazine_ammo = null`，
	## 加载时 null→int 会变成 **0** → 捡起来弹夹是空的（用户实测「有的手枪捡了没子弹」）。
	## 这里显式复位，保证掉落池/敌人掉落不受场景根节点上的脏值影响；
	## 需要带特定余弹的调用方（`drop_weapon_for_player`）会在本函数之后覆盖。
	pickup.pickup_magazine_ammo = -1
	pickup.pickup_reserve_ammo = -1
	pickup.pickup_texture = wd.pickup_texture if wd.pickup_texture else wd.weapon_walk_texture
	pickup.pickup_char_idx = wd.pickup_char_idx
	pickup.pickup_direction = wd.pickup_direction
	pickup.pickup_animated = wd.pickup_animated
	if wd.pickup_step_frames.size() > 0:
		pickup.pickup_step_frames = wd.pickup_step_frames
	if wd.pickup_step_duration > 0.0:
		pickup.pickup_step_duration = wd.pickup_step_duration


# ═══════════════════════════════════════
# 配置
# ═══════════════════════════════════════
## 以下四个导出带 setter：Inspector 里改贴图/索引/朝向即时刷编辑器预览，
## 无需重开场景（同 GradientLabel font_path_override 的 2026-09-14 修法）。
## 注意 weapon_data 只触发重绘、不自动套用地面显示参数 —— 自动套用会按
## 场景加载顺序覆盖手工调过的 pickup_texture（资源默认值陷阱）。
@export var weapon_data: WeaponData:           ## 要给予的武器资源
	set(v):
		weapon_data = v
		_refresh_sprite()
@export var pickup_texture: Texture2D:         ## 地上显示的精灵表
	set(v):
		pickup_texture = v
		_refresh_sprite()
@export var pickup_char_idx: int = 0:          ## 精灵表中的角色索引
	set(v):
		pickup_char_idx = v
		_refresh_sprite()
@export var pickup_direction: int = 0:         ## 朝向（0=下, 1=左, 2=右, 3=上）
	set(v):
		pickup_direction = v
		_refresh_sprite()

@export_group("拾取弹药")
## 拾取时给予的备弹数量（对应 weapon_data.ammo_item_id 的弹药物品）。
## 0 = 沿用武器数据里的 initial_reserve_ammo（掉落转移的旧备弹仍优先）。
## 掉落物携带的备弹（弹药道具数量）。
## ★**-1 = 未携带**（拾取时回退 `WeaponData.initial_reserve_ammo`）；**0 = 确实没有备弹**（不回退）。
## 与 `pickup_magazine_ammo` 同一套约定 —— 0 必须能表达"打光了"，否则丢枪再捡会凭空回满。
@export var pickup_reserve_ammo: int = -1
## 拾取时弹夹内的子弹数（-1=自动填满弹夹容量，0=空弹夹）
@export var pickup_magazine_ammo: int = -1

## 2026-09-13 用户需求：开启后即使槽位为空也必须按住功能键(D)才拾取（进度环提示），
## 关闭（默认）保持「空槽触碰自动拾取」。随机掉落物可透传本选项。
@export var require_function_key: bool = false

@export_group("无限取用")
## 2026-11-26 用户需求（死亡岛第三关 Map0030 事件 60~63）：原作「無限固定武器」架
## —— 取用后**不消失**、可反复拿（对应 RM2K3 里不执行「拾取后开关/消失」的固定武器架）。
## 单机：不 queue_free、不写 map_pickup_consumed。
## 联机：Host 拾取事务同样保留该 pickup（见 network_world._try_host_pickup）。
@export var infinite: bool = false

## 在线联机中由 NetworkWorld 分配；0 表示离线旧逻辑。
var network_pickup_id: int = 0
## ★来源补给点 key（2026-10-12）：由 random_pickup 预摆实例刷出时透传。
## 拾取成功时回标「本补给点已消耗」（走 quest_flags 持久化）→ 死亡重载/读档不复活。
## 空 = 非地图预摆补给（敌人掉落 / 玩家丢弃 / 动态投放）→ 不持久化。
var map_source_key: String = ""
## 地面放置物上限豁免：地图预摆的拾取物（含 random_pickup 预摆实例刷出的）不参与
## GroundItemCap(8) 计数与淘汰 —— 它们是关卡设计的一部分，不是掉落杂物。
## _ready 里按 owner 判定（编辑器摆进场景的实例 owner 非空）；动态刷出保持 false。
var cap_exempt: bool = false
var network_presentation_only: bool = false
var _network_pickup_request_pending: bool = false
var _network_request_msec: int = 0          ## 请求发出时刻（超时自愈用）
const NETWORK_REQUEST_RETRY_MS: int = 500


# ═══════════════════════════════════════
# 踏步动画
# ═══════════════════════════════════════
@export_group("Step Animation")
## 踏步帧序列（与玩家行走帧序列一致：frame1 → frame0 → frame1 → frame2）
@export var pickup_step_frames: Array[int] = [1, 0, 1, 2]
## 每帧持续时间（秒）
@export var pickup_step_duration: float = 0.25
## 是否启用踏步动画（关闭则始终显示序列第一帧）
@export var pickup_animated: bool = true


# ═══════════════════════════════════════
# 节点引用
# ═══════════════════════════════════════
@onready var _sprite: Sprite2D = $Sprite2D
@onready var _area: Area2D = $Area2D


# ═══════════════════════════════════════
# 内部状态
# ═══════════════════════════════════════
var _player_in_range: bool = false
var _player_ref: CharacterBody2D = null
var _hold_timer: float = 0.0
var _step_idx: int = 0           ## 当前踏步帧在 pickup_step_frames 中的索引
var _step_timer: float = 0.0     ## 踏步帧计时器
var _indicator_alpha: float = 0.0       ## 指示器当前透明度（用于淡入淡出）
var _indicator_node: Node2D = null      ## 指示器绘制子节点

const INDICATOR_SCRIPT := preload("res://script/hold_indicator.gd")
## 头顶键帽提示的字号（fusion 12px 基底的**1 倍**）。
## 2026-10-02 用户实测：拾取/替换的键帽（"功能"/"D"）用 24 时**字偏大、喧宾夺主**，
## 且键帽跟着撑到 34×28 显得像按钮牌 → 调回 12。**它与其它"靠近提示"（拾取/机器/门/键帽）
## 的 24 号口径不同，这是用户实机拍板的结果，别再批量放大这里。**
const HINT_FONT_SIZE: int = 12
@export_group("Hold Settings")
## 按住替换所需时长（秒）
@export var hold_time: float = 1.2

@export_group("Hold Indicator")
## 是否启用按住进度指示器（圆环填充动画）
@export var hold_indicator_enabled: bool = true
## 指示器圆环半径（像素）
@export var hold_indicator_radius: float = 18.0
## 圆环线宽（像素）
@export var hold_indicator_thickness: float = 3.0
## 指示器位置偏移（相对拾取物原点，Y轴向上为负）
@export var hold_indicator_offset: Vector2 = Vector2(0, -48)
## 进度填充颜色
@export var hold_indicator_color: Color = Color(1.0, 0.9, 0.2, 1.0)
## 背景圆环颜色
@export var hold_indicator_bg_color: Color = Color(0.0, 0.0, 0.0, 0.55)
## 淡入淡出速度（alpha/秒，值越大过渡越快）
@export var hold_indicator_fade_speed: float = 5.0


func _ready() -> void:
	add_to_group(WEAPON_PICKUP_GROUP)
	add_to_group(PICKUP_GROUP)
	## 拾取优先级组（2026-11-02）：其它交互（存档点/医疗箱/补给/开关/遭遇）按键前会问
	## "有没有拾取物能用功能键"，有就全部让路。
	add_to_group(INTERACT_PRIORITY.PICKUP_GROUP)
	if Engine.is_editor_hint():
		# 编辑器预览（@tool）：只按 pickup_texture/pickup_char_idx/pickup_direction 刷出
		# 48x64 裁帧，让摆点时能看见掉落物长相。不注册掉落上限、不连 Area2D、不建指示器。
		_refresh_sprite()
		return
	## 自动判定：编辑器摆进场景的实例 owner 非空 → 豁免（运行时刷出 owner 为空）。
	## 用 or 是为了不覆盖 random_pickup 对预摆实例刷出物的预设豁免。
	cap_exempt = cap_exempt or owner != null
	if not cap_exempt:
		GroundItemCap.register(self)
	if _area:
		_area.body_entered.connect(_on_body_entered)
		_area.body_exited.connect(_on_body_exited)
	_refresh_sprite()

	# 创建按住进度指示器子节点（z_index 高于精灵，确保圆环绘制在精灵上方）
	if hold_indicator_enabled:
		_indicator_node = Node2D.new()
		_indicator_node.name = "HoldIndicator"
		_indicator_node.z_index = 10
		_indicator_node.set_script(INDICATOR_SCRIPT)
		_indicator_node._pickup = self
		add_child(_indicator_node)


func _process(delta: float) -> void:
	if Engine.is_editor_hint():
		# 编辑器也跑踏步动画（2026-09-13 用户反馈：编辑器里不显示踏步动画）
		_process_step_animation(delta)
		return
	## 持桶时拾取物不响应（D 留给放下；拾取判定见 can_use_function_key）
	if Players.local_player_is_carrying_oil_barrel():
		return
	# 指示器每帧无条件刷新（2026-09-13 残留修复）：进度环淡入淡出不再依赖各分支
	# 自觉调用 —— 旧实现个别提前 return 路径会冻结 alpha，圆环以低透明度残留。
	var holding: bool = false
	if _is_online_network_pickup():
		holding = _process_network_pickup(delta)
		_process_step_animation(delta)
	else:
		_process_step_animation(delta)
		holding = _process_local_pickup(delta)
	_update_hold_indicator(delta, holding)
	_update_keycap_hint()


## ── 功能键键帽图标（2026-09-17 用户需求；2026-09-30 平台化）──
## 玩家站在可使用（可拾取/可替换）的武器掉落物附近时，掉落物上方显示键帽，
## 提示按住功能键拾取/替换。角色不可用的武器（can_use false）不显示。
## ★文字按平台取（用户 2026-09-30）：PC =「D」，手机 =「功能」——
## 手机玩家没有键盘，看到「D」完全不知道按哪里。
var _keycap_hint: Label = null


func _ensure_keycap_hint() -> void:
	if _keycap_hint != null and is_instance_valid(_keycap_hint):
		return
	var cap_text: String = Global.key_hint(&"功能键")
	var lbl := Label.new()
	lbl.name = "KeycapHint"
	lbl.text = cap_text
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	## 键帽外观：深底 + 浅描边 + 圆角（fusion 12px 基底，键帽 16×14）
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.08, 0.08, 0.1, 0.85)
	sb.border_color = Color(0.95, 0.95, 0.9, 0.95)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(2)
	sb.content_margin_left = 4.0
	sb.content_margin_right = 4.0
	sb.content_margin_top = 1.0
	sb.content_margin_bottom = 1.0
	lbl.add_theme_stylebox_override("normal", sb)
	lbl.add_theme_color_override("font_color", Color(1, 1, 1))
	var g: Node = get_node_or_null("/root/Global")
	if g and g.has_method("apply_hint_font"):
		g.apply_hint_font(lbl, HINT_FONT_SIZE)
	add_child(lbl)
	# 掉落物精灵约 48×64、原点在脚部 → 键帽悬在头顶上方。
	## ★宽度随文字自适应并保持水平居中（「功能」比「D」宽，写死 22px 会截字）。
	var font: Font = g.get_ui_font() if g and g.has_method("get_ui_font") else null
	var text_w: float = font.get_string_size(cap_text, HORIZONTAL_ALIGNMENT_LEFT, -1, HINT_FONT_SIZE).x if font else 12.0
	var cap_w: float = maxf(22.0, text_w + 10.0)
	lbl.size = Vector2(cap_w, 18)
	lbl.position = Vector2(-cap_w * 0.5, -74)
	## 抬 z：键帽在 DecorLayer（画序上被 UpperLayer 图块覆盖）→ 提到单位层之上、
	## 黑幕(90)/ED(95)/章节总结(100) 之下（2026-09-17 用户反馈：被上层图块盖住）
	lbl.z_index = 10
	_keycap_hint = lbl
	## ★提示文字层（2026-10-28）：搬到提示层（layer=89）—— 彻底摆脱图块/角色遮挡，
	## 且不吃夜图 CanvasModulate 的暗度（旧 z_index=10 只能盖住图块，盖不住角色）。
	HINT_LAYER.attach(lbl, Vector2(-cap_w * 0.5, -74))


func _update_keycap_hint() -> void:
	if _player_in_range and _player_can_use():
		_ensure_keycap_hint()
		_keycap_hint.visible = true
	elif _keycap_hint != null and is_instance_valid(_keycap_hint):
		_keycap_hint.visible = false


func _process_local_pickup(delta: float) -> bool:
	## 单机拾取逻辑。返回本帧是否处于按住状态（供进度环刷新）。
	if not _player_in_range or not _player_ref:
		_hold_timer = 0.0
		return false
	if not weapon_data:
		return false
	var state: PlayerState = Players.get_state_for_entity(_player_ref)
	if not state:
		return false
	## ★2026-10-31 用户需求：枪械掉落**不再「接触即拾取」** —— 统一跟随设置里的
	## 「点击一下 / 按住」（`PickupInteraction`），与药品/投掷物同一口径。
	## 旧实现在「空槽 + require_function_key=false」时走 `_can_auto_take()` 自动拿走，
	## 玩家把拾取方式设成「点击一下」也照样被自动拾走（用户实测反馈的正是这条）。
	return _process_hold(delta)
## ── 自动拾取闸门（2026-10-31 起**不再用于拾取流程**）──
## 位置/本节点必须是离玩家最近的武器拾取物、本次靠近没捡过、角色能用。
## 保留原因：`mark_auto_picked()` 仍被 `player_death_service` 调用（记录"这堆刚掉的不该被瞬间捡回"），
## 且将来若加「自动拾取」开关，可以直接复用这两道闸门。
func _can_auto_take() -> bool:
	if not _is_nearest_weapon_pickup():
		return false
	if not _player_can_use():
		return false
	return auto_pickup_armed(get_tree(), _player_ref)


## 本角色是否可使用本拾取物武器（角色 allowed 列表 + 武器锁定）。玩家无效时放行（保持旧行为）。
func _player_can_use() -> bool:
	if not weapon_data:
		return true
	var pc: CharacterData = _player_ref.get("current_character") if is_instance_valid(_player_ref) else null
	if pc == null:
		return true
	## ★武器锁定（2026-11-17）：专属武器角色（哆啦A梦）不可拾取/替换任何地面武器 ——
	## 连「头顶 D 键帽」都不该出现，所以判据放在这里（提示与长按进度共用本函数）。
	if pc.weapon_locked:
		return false
	return pc.can_use_weapon(weapon_data)


## 同点堆叠仲裁：只有离玩家最近的武器拾取物能动手（距离相同按实例 id 定序，保证唯一）。
func _is_nearest_weapon_pickup() -> bool:
	var player: Node2D = _player_ref
	if not is_instance_valid(player):
		return true   ## 拿不到玩家 → 不做仲裁，保持旧行为
	var my_d: float = global_position.distance_squared_to(player.global_position)
	for other: Node in get_tree().get_nodes_in_group(WEAPON_PICKUP_GROUP):
		if other == self or not is_instance_valid(other):
			continue
		if other.get("_player_in_range") != true:
			continue
		var other_node: Node2D = other as Node2D
		if other_node == null:
			continue
		var d: float = other_node.global_position.distance_squared_to(player.global_position)
		if d < my_d - 0.01:
			return false
		if absf(d - my_d) <= 0.01 and other.get_instance_id() < get_instance_id():
			return false
	return true


func _process_hold(delta: float) -> bool:
	## 按住功能键(D)的替换/拾取进度。返回是否按住中。
	## 2026-11-01：投掷物举起 / 瞄准期间，「功能键 D」是「投掷减格键」→ 拾取让位，
	## 否则按一下 D 会一边调投掷距离一边把地上的武器/道具捡走。
	if Players.local_player_is_throwing():
		_hold_timer = 0.0
		return false
	if not _can_hold_pickup():
		_hold_timer = 0.0
		return false
	## 堆叠仲裁：长按进度也只给最近的一个（否则两把武器会同时读满进度、一起替换）。
	if not _is_nearest_weapon_pickup():
		_hold_timer = 0.0
		return false
	# 角色限制（2026-09-16 用户）：不能拿的武器按 D 无反应——不出进度环、不计进度
	if not _player_can_use():
		_hold_timer = 0.0
		return false
	# 救人优先（用户 2026-09-11）：附近有倒地队友时，功能键归救援用，不进入换武器长按
	if _downed_player_near():
		_hold_timer = 0.0
		return false
	## 点击模式（默认，2026-10-26）：按一下立刻换/捡，不累积进度、不出进度环。
	if not PickupInteraction.is_hold_mode():
		_hold_timer = 0.0
		if PickupInteraction.tapped_once("功能键"):
			## 本次按键归拾取：同帧让医疗箱/补给/开关/存档全部让路（见 interact_priority.gd）。
			INTERACT_PRIORITY.mark_pickup_key_used()
			_do_pickup()
		return false

	if Input.is_action_pressed("功能键"):
		_hold_timer += delta
		if _hold_timer >= hold_time:
			_do_pickup()
			return false
		return true
	_hold_timer = 0.0
	return false



func _process_step_animation(delta: float) -> void:
	if pickup_animated and pickup_step_frames.size() > 0:
		_step_timer += delta
		if _step_timer >= pickup_step_duration:
			_step_timer -= pickup_step_duration
			_step_idx = (_step_idx + 1) % pickup_step_frames.size()
			_refresh_sprite()


func _is_online_network_pickup() -> bool:
	var net: Node = get_node_or_null("/root/Net")
	return net and net.has_method("is_online_session") and bool(net.is_online_session())


func _process_network_pickup(delta: float) -> bool:
	## 联机交互入口：本地只显示提示和发送意图，成功与否由 Host 的拾取事务决定。
	# 尚未收到 Host 的可靠 pickup_snapshot 前只能展示，不能执行本地拾取。
	if network_pickup_id <= 0:
		_hold_timer = 0.0
		return false
	var local_player := Players.get_local_entity() as CharacterBody2D
	var in_range := is_instance_valid(local_player) and local_player.global_position.distance_to(global_position) <= PICKUP_REACH
	_player_ref = local_player if in_range else null
	_player_in_range = in_range
	if not in_range or not weapon_data:
		_hold_timer = 0.0
		return false
	## ★2026-10-31：空槽同样跟随「点击一下 / 按住」，不再自动发请求。
	## ⚠ 联机下绝不能走单机 `_process_hold → _do_pickup()`：那会把武器塞进 Client
	## 本地域 PlayerState 并本地 queue_free —— Host 完全不知情，下一拍快照把
	## Host 域装备写回，表现为「拾到又消失 / 扔下后永远捡不上」（2026-09-22 实测）。
	## 这里用网络版按住：满进度只提交请求，事务在 Host。
	return _process_network_hold(delta)
func _downed_player_near() -> bool:
	if not _player_ref:
		return false
	for p: Node2D in get_tree().get_nodes_in_group("player"):
		if not is_instance_valid(p) or p == _player_ref:
			continue
		if p.get("network_downed") != true:
			continue
		if p.global_position.distance_to(_player_ref.global_position) <= 72.0:
			return true
	return false


func _request_network_pickup() -> void:
	if _network_pickup_request_pending:
		# 超时自愈（D2 实测）：Host 静默拒绝（距离不足/状态不符等无回执路径）时
		# 旧实现 pending 永久卡死 → 此后同物再也不发请求，表现为「不能再获取」。
		# 500ms 无回执即复位允许重发；Host 成功时该 pickup 会随快照消失，无副作用。
		if Time.get_ticks_msec() - _network_request_msec < NETWORK_REQUEST_RETRY_MS:
			return
		_network_pickup_request_pending = false
	_network_pickup_request_pending = true
	_network_request_msec = Time.get_ticks_msec()
	_hold_timer = 0.0
	var scene := MAP_SCENE_QUERY.get_map_root(get_tree())
	var world := scene.find_child("NetworkWorld", true, false) if scene else null
	if world and world.has_method("request_pickup"):
		# 带本机位置上报（滞后补偿）：Host 的拾取距离校验在权威坐标上做，
		# 客户端预测位置领先时会把「贴住掉落物」判成距离不足（实测高频失败）。
		var claim: Variant = _player_ref.global_position if is_instance_valid(_player_ref) else null
		world.request_pickup(network_pickup_id, claim)
	else:
		_network_pickup_request_pending = false


## 网络版按住流程：交互条件与单机 _process_hold 一致（仲裁/角色限制/救人优先），
## 但满进度只提交拾取请求，绝不本地入包。
func _process_network_hold(delta: float) -> bool:
	## 2026-11-01：投掷物举起 / 瞄准期间，「功能键 D」是「投掷减格键」→ 拾取让位，
	## 否则按一下 D 会一边调投掷距离一边把地上的武器/道具捡走。
	if Players.local_player_is_throwing():
		_hold_timer = 0.0
		return false
	if not _can_hold_pickup():
		_hold_timer = 0.0
		return false
	if not _is_nearest_weapon_pickup():
		_hold_timer = 0.0
		return false
	if not _player_can_use():
		_hold_timer = 0.0
		return false
	if _downed_player_near():
		_hold_timer = 0.0
		return false
	## 点击模式（默认，2026-10-26）：按一下就提交请求，不累积进度。
	if not PickupInteraction.is_hold_mode():
		_hold_timer = 0.0
		if PickupInteraction.tapped_once("功能键"):
			## 本次按键归拾取：同帧让医疗箱/补给/开关/存档全部让路（见 interact_priority.gd）。
			INTERACT_PRIORITY.mark_pickup_key_used()
			_request_network_pickup()
		return false
	if Input.is_action_pressed("功能键"):
		_hold_timer += delta
		if _hold_timer >= hold_time:
			_request_network_pickup()
			return false
		return true
	_hold_timer = 0.0
	return false


func configure_network_pickup(pickup_id: int, presentation_only: bool = false) -> void:
	network_pickup_id = pickup_id
	network_presentation_only = presentation_only
	_network_pickup_request_pending = false


func reset_network_pickup_request() -> void:
	_network_pickup_request_pending = false


## 与 healing_pickup 同款：Client 侧镜像被 NetworkWorld 判定为「Host 已不存在」时的
## 停用入口。修复前 weapon_pickup **缺此方法** → _apply_client_pickup_snapshot 的
## 清理分支只能退回 hide()，网络态（network_pickup_id / 请求闩锁 / 交互引用）
## 未被清掉；若该节点因复用路径未立即销毁，残留的 network_pickup_id 仍会向 Host
## 提交对已消失 id 的拾取请求。
func disable_network_pickup() -> void:
	visible = false
	network_pickup_id = 0
	network_presentation_only = false
	_network_pickup_request_pending = false
	_player_in_range = false
	_player_ref = null
	_hold_timer = 0.0
	if _area:
		_area.set_deferred("monitoring", false)
		_area.set_deferred("monitorable", false)

func _can_hold_pickup() -> bool:
	## 玩家在范围内即可拾取（不再限制武器举起/攻击状态）
	return _player_ref != null


## ── 交互输入仲裁（2026-10-27 用户需求）──
## 语义：此刻按「功能键」，本节点会不会真的做事。存档点据此让路（见
## script/interact_priority.gd：存档优先级最低）。判据与 `_process_hold` 的守卫同口径：
## 玩家在范围内 + 角色能用 + 同点堆叠仲裁胜出 + 不在倒地队友救援之下。
func can_use_function_key() -> bool:
	if Engine.is_editor_hint():
		return false
	## 持桶时 D 只用于放下油桶（2026-11-21）
	if Players.local_player_is_carrying_oil_barrel():
		return false
	if _is_online_network_pickup() and (network_pickup_id <= 0 or network_presentation_only):
		return false
	if not _player_in_range or not is_instance_valid(_player_ref) or weapon_data == null:
		return false
	if not _player_can_use():
		return false
	if not _is_nearest_weapon_pickup():
		return false
	if _downed_player_near():
		return false
	return true


func _update_hold_indicator(delta: float, is_holding: bool) -> void:
	## 更新按住进度指示器的淡入/淡出透明度，并触发重绘。
	## 2026-09-13 残留修复：只要 alpha 有变化或仍大于 0 就重绘；归零那帧的重绘
	## 会以 alpha<=0.001 早退 → 清空画布内容。旧实现重绘条件过窄，
	## 圆环可能停在最后一帧的低透明度画面上不再消失。
	if not hold_indicator_enabled or not _indicator_node:
		return
	var target: float = 1.0 if is_holding else 0.0
	var prev: float = _indicator_alpha
	_indicator_alpha = move_toward(_indicator_alpha, target, hold_indicator_fade_speed * delta)
	if prev != _indicator_alpha or _indicator_alpha > 0.0 or _hold_timer > 0.0:
		_indicator_node.queue_redraw()


func _indicator_draw(node: Node2D) -> void:
	## 由 hold_indicator.gd 子节点的 _draw() 回调
	## 绘制背景圆环 + 进度填充弧线
	if _indicator_alpha <= 0.001:
		return

	var progress: float = clampf(_hold_timer / hold_time, 0.0, 1.0)
	var center: Vector2 = hold_indicator_offset
	var radius: float = hold_indicator_radius
	var thickness: float = hold_indicator_thickness
	var pts: int = 64

	# 背景圆环（完整一圈）
	var bg: Color = hold_indicator_bg_color
	bg.a *= _indicator_alpha
	node.draw_arc(center, radius, 0, TAU, pts, bg, thickness, true)

	# 进度弧线（顺时针从顶部 12 点钟方向开始填充）
	if progress > 0.0:
		var fg: Color = hold_indicator_color
		fg.a *= _indicator_alpha
		var start_angle: float = -PI / 2.0
		var end_angle: float = start_angle + progress * TAU
		node.draw_arc(center, radius, start_angle, end_angle, pts, fg, thickness, true)


func _do_pickup() -> void:
## 单机或 Host 已授权后的实际换装事务：处理空槽/替换、弹药补充和旧物掉落。
	if not weapon_data:
		return

	var state: PlayerState = Players.get_state_for_entity(_player_ref)
	if not state:
		return

	# 检查当前角色是否可以使用此武器
	var player_character: CharacterData = state.character
	if player_character and player_character.weapon_locked:
		print("[拾取] 角色 %s 武器已锁定，无法拾取 %s" % [player_character.character_name, weapon_data.item_name])
		_hold_timer = 0.0
		return
	if player_character and not player_character.can_use_weapon(weapon_data):
		print("[拾取] 角色 %s 无法使用 %s，拾取拒绝" % [player_character.character_name, weapon_data.item_name])
		_hold_timer = 0.0
		return

	var slot: String = state.resolve_weapon_slot(weapon_data)
	var old: WeaponData = state.get_equipped_weapon(slot)

	## 无限武器架：已经装备同一把时不再替换（否则每按一次 D 就在脚下丢一把同名枪 → 刷物品）。
	## 按 item_id 判定（同 `network_world._try_host_pickup`），避免 duplicate() 实例不同引用漏判。
	## 只把弹夹补满，让玩家能“取弹”；备弹不重复叠加（见下方 reserve 分支）。
	if infinite and old != null and not weapon_data.item_id.is_empty() \
			and old.item_id == weapon_data.item_id:
		if weapon_data.is_ranged and weapon_data.magazine_capacity > 0:
			state.set_magazine_ammo(weapon_data.item_id, weapon_data.magazine_capacity)
		Global.play_pickup_sfx(weapon_data.pickup_sound, weapon_data.pickup_sound_pitch)
		_hold_timer = 0.0
		return

	if old:
		_drop_weapon(old, slot)
		print("[拾取] 替换 %s 槽: %s → %s" % [slot, old.item_name, weapon_data.item_name])
	else:
		print("[拾取] 装备到 %s 槽: %s" % [slot, weapon_data.item_name])

	state.equip_weapon_in_slot(weapon_data, slot)
	## ★2026-10-03 用户实测「举着武器时换枪，枪换完了行走图对不上」：
	## `equip_weapon_in_slot()` 只改数据，实体上的 `_weapon_data` /
	## `_current_weapon_char_idx` 仍是**举起瞬间的旧武器快照**，而状态机下次攻击走
	## `get_active_weapon()` 取到的是新武器 → 贴图与帧索引错位。
	## 必须换装后立刻把表现重绑到新武器（联机 Host 侧同款修复见 network_world）。
	_rebind_player_weapon_presentation(state, slot)

	# —— 弹药处理 ——
	# 弹夹子弹
	if weapon_data.is_ranged and weapon_data.magazine_capacity > 0:
		if pickup_magazine_ammo >= 0:
			# 使用指定的弹夹子弹数
			state.set_magazine_ammo(weapon_data.item_id, clampi(pickup_magazine_ammo, 0, weapon_data.magazine_capacity))
		else:
			# -1 = 自动填满弹夹
			state.set_magazine_ammo(weapon_data.item_id, weapon_data.magazine_capacity)

	# 备弹（库存弹药物品）：掉落转移的旧备弹优先，否则用武器数据的初始备弹
	## ★`>= 0` 而非 `> 0`：0 = 确实没有备弹（打光了），只有 -1（未携带）才回退初始备弹。
	## 旧判据把"0 备弹"当成"未设置" → 打光备弹的枪丢出去再捡回来，备弹会回满。
	var reserve: int = pickup_reserve_ammo if pickup_reserve_ammo >= 0 else weapon_data.initial_reserve_ammo
	## 无限武器架：备弹只在玩家身上一份都没有时给首次，之后不叠加 —— 否则站架子前
	## 反复取用能把 initial_reserve_ammo 刷成无限（Hotfix 2026-11-26）。
	if infinite and reserve > 0 and not weapon_data.ammo_item_id.is_empty() \
			and state.count_ammo_item(weapon_data.ammo_item_id) > 0:
		reserve = 0
	if reserve > 0 and not weapon_data.ammo_item_id.is_empty():
		var ammo_res: ItemData = _find_ammo_resource(state, weapon_data.ammo_item_id)
		if ammo_res:
			for _i: int in range(reserve):
				state.add_item(ammo_res.duplicate())
			print("[拾取] 给予备弹: %s ×%d" % [weapon_data.ammo_item_id, reserve])
		else:
			push_warning("[拾取] 找不到弹药资源: %s" % weapon_data.ammo_item_id)

	# 不自动进入武器举起状态，玩家按 Shift 自行举起
	## 拾取音效：武器数据（ItemData.pickup_sound）可配，留空用全局默认（2026-09-15）
	Global.play_pickup_sfx(weapon_data.pickup_sound, weapon_data.pickup_sound_pitch)
	## ★地图预摆补给：拾取成功即标记该补给点已消耗（随存档持久化，防重载复活）。
	## 走 Global 入口而非直接写 quest_flags —— 联机下 Client 会转交 Host 复核。
	## 无限武器架（2026-11-26）：不消失、不记 consumed；归零长按计时，避免按住时
	## 满进度后**每帧**重入本函数。
	if infinite:
		_hold_timer = 0.0
		_network_pickup_request_pending = false
		return
	if not map_source_key.is_empty():
		Global.mark_map_pickup_consumed(map_source_key)
	queue_free()


func _drop_weapon(wd: WeaponData, _slot: String) -> void:
	## 替换掉落：交给静态入口统一处理（含落点避让，2026-09-16 用户反馈②）。
	## 远程武器的弹夹子弹和备弹一并转移到拾取物上（逻辑在 drop_weapon_for_player 里）。
	drop_weapon_for_player(_player_ref, wd)


## 换装后把玩家实体的武器表现重绑到新武器（2026-10-03）。
## 判据与联机 Host 侧一致：**换掉的是当前举着的那个槽位且确实在举枪**才重绑，
## 否则只需清掉旧快照（下次举起自然会读到新武器）。
## ⚠ 用 `_player_ref` 而不是 `Players.get_local_entity()`：多角色时同一位只有一位操控者，
##   但 `_player_ref` 才是这次事务真正的持有者（联机 Host 权威路径也走这里）。
func _rebind_player_weapon_presentation(state: PlayerState, slot: String) -> void:
	var node: Node2D = _player_ref
	if not is_instance_valid(node) or not node.has_method("rebind_weapon_after_equip"):
		return
	if state.active_weapon_slot != slot or not bool(node.call("is_weapon_mode_active")):
		return
	node.call("rebind_weapon_after_equip", state.get_equipped_weapon(slot))


func _find_ground_layer() -> Node:
	## 在当前场景中查找 GroundLayer 节点
	var tree: SceneTree = get_tree()
	if not tree or not MAP_SCENE_QUERY.get_map_root(tree):
		return null
	return MAP_SCENE_QUERY.get_map_root(tree).find_child("GroundLayer", true, false)


func _find_ammo_resource(state: PlayerState, ammo_item_id: String) -> ItemData:
	## 根据 ammo_item_id 找到对应的 ItemData 资源。
	## 先在 object/ 目录搜索 .tres 文件，回退到遍历该玩家背包。

	# 方案1：按命名规则推导路径
	var derived := "res://object/item_%s_ammo.tres" % ammo_item_id.trim_prefix("ammo_")
	if ResourceLoader.exists(derived):
		var res: Resource = load(derived)
		if res is ItemData and res.item_id == ammo_item_id:
			return res as ItemData

	# 方案2：也尝试直接用 item_id 拼接
	var direct := "res://object/item_%s.tres" % ammo_item_id
	if direct != derived and ResourceLoader.exists(direct):
		var res: Resource = load(direct)
		if res is ItemData and res.item_id == ammo_item_id:
			return res as ItemData

	# 方案3：从该玩家背包中找已有的弹药实例
	for it: Resource in state.inventory:
		if it is ItemData and it.item_id == ammo_item_id:
			return it as ItemData

	return null


func _on_body_entered(body: Node2D) -> void:
	var player: CharacterBody2D = body as CharacterBody2D
	if player:
		_player_in_range = true
		_player_ref = player
		_hold_timer = 0.0


func _on_body_exited(body: Node2D) -> void:
	var player: CharacterBody2D = body as CharacterBody2D
	if player and player == _player_ref:
		_player_in_range = false
		_player_ref = null
		_hold_timer = 0.0


func _refresh_sprite() -> void:
	# @onready 在编辑器预览路径可能未赋值（如手动触发），兜底按节点名取
	var sprite: Sprite2D = _sprite if _sprite else get_node_or_null("Sprite2D") as Sprite2D
	if not sprite or not pickup_texture:
		return

	sprite.texture = pickup_texture
	sprite.region_enabled = true

	# 当前踏步帧（动画关闭时用第一帧，即站立帧）
	# ⚠ 下标必须夹紧（09-23 实测崩溃 Out of bounds get index '3'）：同一节点会被
	# 快照复用给不同武器（apply_weapon_ground_display 先设 weapon_data → setter 立刻
	# 回调本函数，而 pickup_step_frames 要等函数末尾才换掉），期间 _step_idx 仍指向
	# 旧序列的下标 —— 旧序列 [1,0,1,2] 已走到 3，新序列（如平底锅 [0]）长度 1 → 越界。
	var frame: int
	if pickup_animated and pickup_step_frames.size() > 0:
		_step_idx = clampi(_step_idx, 0, pickup_step_frames.size() - 1)
		frame = pickup_step_frames[_step_idx]
	else:
		frame = pickup_step_frames[0] if pickup_step_frames.size() > 0 else 1

	## 文件名带 `$` 前缀时按单角色表取帧（帧尺寸 = 图/3×4），见 vx_walk_sheet.gd
	sprite.region_rect = WALK.region_rect(sprite.texture, pickup_char_idx, pickup_direction, frame)
