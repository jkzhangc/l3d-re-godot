class_name SpawnSpotResolver extends RefCounted

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：关卡流程 / 联机实体就位 ｜ 层：工具类（RefCounted）
## 联机：不涉及（Host 与 Client 各自本地调用；搜索确定性 → 两端结果一致）
## 职责：把「可能压在墙里」的落点修正到最近的可站立位置。
## 依赖：TileMapLayer（图块碰撞，同步读 TileData）、PhysicsDirectSpaceState2D（场景内碰撞体）
## 被调用：NetworkWorld._spawn_position（多人补位）、_apply_arrival_to_preplaced_player（传送抵达）

## 【为什么需要它】2026-09-25 用户实测：3 人联机传送进学校内部三楼，第 3 个人卡在墙里。
## 根因：多人补位落点 = `锚点 + 56px × 序号` 的**纯几何偏移**，完全不看地图碰撞 ——
## 锚点贴着墙时第 2/3 个偏移点必然落进墙内；而学校内部的墙是**图块碰撞**（不是实体节点），
## 玩家被砌进去后连推都推不出来。用户口径："有物理层的不要加"。
##
## 【两道检查必须都要】
##   ① 图块碰撞：直接读 TileData 的碰撞多边形。**同步、不依赖物理空间是否已 flush** ——
##      传送发生在场景刚加载完的那一帧，此时新图块的碰撞体可能还没进物理空间，
##      只靠 intersect_shape 会漏判（这正是"传送落点"与"运行时落点"的区别）。
##   ② 物理探测：捕捉**节点式**碰撞体（铁门 / 防守战机器 / 场景里摆的家具），
##      它们不是图块，①查不到。
## 两者都通过才算"能站人"。

## 探测半径（px）：玩家碰撞盒 24×27 → 半宽 12、半高 13.5，取 14 保证整盒不压墙。
const PROBE_RADIUS: float = 14.0
## 环形搜索：步长 × 环数，每环 ANGLE_STEPS 个角度（最多 6×12=72 次探测，成本可忽略）。
const RING_STEP: float = 24.0
const RING_COUNT: int = 6
const ANGLE_STEPS: int = 12
## 会挡住玩家的物理层：1（图块"角色层" physics_layer_0）+ 4（玩家 body）+ 8（敌人 body）。
## 与 player.tscn 的 collision_mask=15 同口径（bit2 当前无人使用）。
const BLOCKING_MASK: int = 1 | 4 | 8

## ── 「薄障碍」阈值（2026-10-19 用户实测）──
## 卡墙自救的判据是「玩家/敌人**中心所在格**有没有碰撞」，而不是"身体是否真的被卡住"。
## 街道图（街道B.tres）里有一批**围栏**图块：碰撞多边形只有 ~10×32 或 32×10
## （整格 32×32 的一部分）。玩家贴上去时中心会落进该格 → 被判"在墙里" →
## 连续命中 2 次后整人被瞬移出去。用户实测：「走进围栏，过一会就被瞬移，
## 但玩家并没有卡墙」。
## 规则：碰撞多边形**宽或高任一 < 32px**（不满一整格）时视为薄障碍，
## 不参与"脱离墙"判定（自救）；整格 32×32 的墙/家具照旧触发。
## ⚠ 只用于自救判据；刷怪/落点探测仍按"有碰撞就不能站"处理（宁可多挪一格）。
const THIN_COLLIDER_MIN_EXTENT: float = 32.0


## 该点是否可以站人。`world_node` 必须已入树（取它的 World2D）。
## `probe_radius` 供不同体积的使用者覆盖（玩家盒 24×27 → 14；敌人盒 20×28 → 14 同样够用）。
## `require_tile` = 还必须**落在有效图块上**（见 `_has_any_tile` 的成因说明）。
## `ignore_bodies` = 只看图块、忽略实体占用（卡墙自救用；见 find_near 的说明）。
static func is_free(world_node: Node2D, pos: Vector2, probe_radius: float = PROBE_RADIUS,
		require_tile: bool = false, ignore_bodies: bool = false) -> bool:
	return _acceptable(world_node, pos, probe_radius, Callable(), require_tile, ignore_bodies)


## 图块视线：`from` → `to` 沿线采样，任一采样点落在**图块碰撞格**里即视为被墙隔断。
## 用途：掉落落点不能"穿过一格墙"落到墙另一侧（视觉上像掉进墙里、实际又捡不到）。
## 只查图块（不查实体）——玩家/敌人身体不该阻止"看得到的地方"。
static func tile_los_clear(world_node: Node2D, from: Vector2, to: Vector2,
		sample_step: float = 8.0) -> bool:
	if world_node == null or not is_instance_valid(world_node):
		return true
	var dist: float = from.distance_to(to)
	if dist < 1.0:
		return true
	var steps: int = maxi(1, int(ceil(dist / maxf(sample_step, 2.0))))
	for i: int in range(1, steps + 1):
		var p: Vector2 = from.lerp(to, float(i) / float(steps))
		if _tile_blocked(world_node, p):
			return false
	return true


## 找 `base` 附近最近的可站位置；**一个都没有时返回 null** ——
## 调用方据此决定回退策略（玩家落点=保留原地，敌人刷怪=退回屏幕外刷法）。
## `extra_ok` 是附加判据（例如 `Director._is_walkable`：地图范围闸 + 作者禁刷层）。
##
## ★`ignore_bodies`（2026-10-02）：**只看图块、完全忽略实体占用**。
## 用途 = 卡墙自救：被挤成一堆时恰恰是"周围全是敌人/玩家身体"，而
## `_body_free` 只排除调用者自己的 rid → 同伴身体全被当成阻挡 → **无解、救不出来**。
## 自救的语义是"把我从墙里挪到能站的地方"，实体挤占由推挤自己解决，不该在此判定。
static func find_near(world_node: Node2D, base: Vector2, probe_radius: float = PROBE_RADIUS,
		extra_ok: Callable = Callable(), require_tile: bool = false,
		ignore_bodies: bool = false) -> Variant:
	if _acceptable(world_node, base, probe_radius, extra_ok, require_tile, ignore_bodies):
		return base
	for ring: int in range(1, RING_COUNT + 1):
		var radius: float = RING_STEP * float(ring)
		for i: int in range(ANGLE_STEPS):
			var ang: float = TAU * float(float(i)) / float(ANGLE_STEPS)
			var cand: Vector2 = base + Vector2(cos(ang), sin(ang)) * radius
			if _acceptable(world_node, cand, probe_radius, extra_ok, require_tile, ignore_bodies):
				return cand
	return null


## 以**锚点**为中心找第 N 个可站落点（多人补位专用）。
##
## 【为什么不是"锚点 + 固定偏移再修正"】旧做法先算 `锚点 + 56 × 序号`，再把这个点往外挪。
## 2026-09-26 实测（第二关结尾安全屋）：锚点贴着墙/水时，第 2、3 个固定偏移点直接落在
## 墙或水面上，而它**附近的环**也大多被墙水占满 → 找不到空位 → 退回原点 → 第 3 人卡墙。
## 改成以锚点（必然是关卡作者摆好的可站点）为圆心、由近及远找空位，天然避开这个问题。
##
## `preferred_ring` = 期望半径序号（= 第 index 个玩家 → min_sep × index）；
## 该环找不到就向外扩，最后再回头试内环。全部失败返回 null（调用方决定兜底）。
static func find_around_anchor(world_node: Node2D, anchor: Vector2, min_sep: float,
		preferred_ring: int = 1, max_ring: int = 5, angle_steps: int = 12,
		probe_radius: float = PROBE_RADIUS, require_tile: bool = true,
		extra_ok: Callable = Callable()) -> Variant:
	var start: int = maxi(preferred_ring, 1)
	var order: Array[int] = []
	for r: int in range(start, max_ring + 1):
		order.append(r)
	for r: int in range(1, start):
		order.append(r)
	for ring: int in order:
		var radius: float = min_sep * float(ring)
		for i: int in range(angle_steps):
			var ang: float = TAU * float(i) / float(angle_steps)
			var cand: Vector2 = anchor + Vector2(cos(ang), sin(ang)) * radius
			if _acceptable(world_node, cand, probe_radius, extra_ok, require_tile):
				return cand
	return null


## 该点是否被**图块碰撞**挡住（墙 / 桌椅等挂物理层的格子）。
## 【公开入口的用途（2026-10-02）】玩家"卡墙自救"的判据 —— 只看地图，**不看敌人 body**，
## 否则被敌人贴脸（body 重叠）会被误判成卡墙并瞬移出去。
## `require_full_cell`（2026-10-19）：只把**占满一整格**（宽、高都 ≥ 32px）的碰撞多边形
## 算作阻挡。卡墙自救必须传 true —— 围栏等薄碰撞（~10×32）不整格阻挡，
## 玩家贴上去并没有卡墙，不该被瞬移出去。刷怪/落点探测保持默认 false。
static func is_tile_blocked(world_node: Node2D, pos: Vector2,
		require_full_cell: bool = false) -> bool:
	return _tile_blocked(world_node, pos, require_full_cell)


## 该点是否落在**有效图块**上（地图外的虚空 / 未铺图块的区域 = false）。
## 与 `is_free(..., require_tile=true)` 用的是同一判据；无图块层的场景恒为 true。
static func has_tile(world_node: Node2D, pos: Vector2) -> bool:
	return _has_any_tile(world_node, pos)


## 修正落点：原落点是空的就原样返回；否则由近及远环形找最近的可站点（确定性，无随机）。
static func resolve(world_node: Node2D, base: Vector2, require_tile: bool = false) -> Vector2:
	var found: Variant = find_near(world_node, base, PROBE_RADIUS, Callable(), require_tile)
	if found is Vector2:
		var fixed: Vector2 = found as Vector2
		if fixed != base:
			print("[SpawnSpot] 落点避墙修正 %s → %s（原落点有物理层碰撞）" % [
				base.round(), fixed.round()])
		return fixed
	## 四周全不可用（极端狭窄处）：保留原落点，不要乱丢到更远的地方。
	push_warning("[SpawnSpot] 落点四周无空位，保留原落点 %s" % base)
	return base


# ═══════════════════════════════════════
# 内部判定
# ═══════════════════════════════════════

## 综合判据：无法判定时保守放行（与 `Director._is_walkable` 的无玩家兜底同口径）；
## 否则必须同时通过 ①图块碰撞 ②物理探测 ③调用方附加判据。
static func _acceptable(world_node: Node2D, pos: Vector2, probe_radius: float,
		extra_ok: Callable, require_tile: bool = false, ignore_bodies: bool = false) -> bool:
	if world_node == null or not is_instance_valid(world_node) or not world_node.is_inside_tree():
		return true
	if _tile_blocked(world_node, pos):
		return false
	if require_tile and not _has_any_tile(world_node, pos):
		return false
	if not ignore_bodies and not _body_free(world_node, pos, probe_radius):
		return false
	if extra_ok.is_valid() and not bool(extra_ok.call(pos)):
		return false
	return true

## 图块碰撞检查：任一 TileMapLayer 在该格有 physics layer 0 的碰撞多边形 → 挡住。
## physics layer 0 ↔ tileset 的 `physics_layer_0/collision_layer = 1`（角色层），
## 与 Director._is_walkable 同一判据；这里**不查** NoSpawn 层（作者标注的是"禁刷怪"，
## 不代表玩家不能站）。
static func _tile_blocked(world_node: Node2D, pos: Vector2,
		require_full_cell: bool = false) -> bool:
	var tree: SceneTree = world_node.get_tree()
	if tree == null:
		return false
	## 扫描根取「本节点所在的顶层场景节点」，而不是 SceneTree.current_scene ——
	## 传送可能发生在 current_scene 还没指向新场景的那一帧（换图刚完成时），
	## 那时按 current_scene 扫会扫到旧图上，图块检查静默失效。
	## 图层列表按顶层场景节点缓存，避免每次调用都递归整树（见 _cached_layers）。
	var layers: Array[TileMapLayer] = _cached_layers(world_node, tree)
	for tm: TileMapLayer in layers:
		if not is_instance_valid(tm) or tm.tile_set == null:
			continue
		## 无 physics layer 的纯视觉图块集：读碰撞会刷 "Index p_layer_id out of bounds"。
		if tm.tile_set.get_physics_layers_count() == 0:
			continue
		var coords: Vector2i = tm.local_to_map(tm.to_local(pos))
		var data: TileData = tm.get_cell_tile_data(coords)
		if data == null:
			continue
		## 用户口径「有物理层的不要加」→ 任一物理层有碰撞多边形就算不可站：
		##   · physics layer 0 = 图块的**角色层**（`physics_layer_0/collision_layer = 1`）——
		##     墙壁与桌椅等家具都挂在这一层，正是"卡住玩家"的直接原因；
		##   · 其余层（如子弹阻挡层 32）一并避开：宁可多挪一格，也不要落在"看着是墙里"的格子。
		## `require_full_cell` 时跳过"薄障碍"（围栏等，宽或高 < 32px）——见常量注释。
		for layer_id: int in range(tm.tile_set.get_physics_layers_count()):
			var poly_count: int = data.get_collision_polygons_count(layer_id)
			if poly_count <= 0:
				continue
			if require_full_cell and not _has_full_cell_polygon(data, layer_id, poly_count):
				continue
			return true
	return false


## 该物理层里是否存在「占满一整格」的碰撞多边形（宽、高都 ≥ 32px）。
## 一张图块可能有多个多边形（L 形墙常被拆成两块）：**任一**块占满整格就算实墙；
## 全部都是薄条（围栏/栏杆/桌沿）则整格不算"卡死"。
static func _has_full_cell_polygon(data: TileData, layer_id: int, poly_count: int) -> bool:
	for i: int in range(poly_count):
		var points: PackedVector2Array = data.get_collision_polygon_points(layer_id, i)
		if points.size() < 3:
			continue
		var min_x: float = points[0].x
		var max_x: float = points[0].x
		var min_y: float = points[0].y
		var max_y: float = points[0].y
		for p: Vector2 in points:
			min_x = minf(min_x, p.x)
			max_x = maxf(max_x, p.x)
			min_y = minf(min_y, p.y)
			max_y = maxf(max_y, p.y)
		## 留 0.05px 容差：Tiled/转换器导出的整格多边形偶尔是 31.99…。
		if (max_x - min_x) >= THIN_COLLIDER_MIN_EXTENT - 0.05 \
				and (max_y - min_y) >= THIN_COLLIDER_MIN_EXTENT - 0.05:
			return true
	return false


## 收集场景内全部 TileMapLayer（含 NoSpawn 层 —— 判据只看碰撞，不看禁刷标注）。
## 该点是否落在**有效图块**上（任一层在该格有图块）。
##
## 【为什么需要它（2026-09-26 实测）】旧判据只查"有没有碰撞"——而地图**外面**的虚空
## （房间黑区/未铺图块的区域）既没有碰撞也没有地板 → 被判成"空位"，
## 于是多人补位会把玩家放到房间外的黑区里（那里走不回房间，表现为"卡在墙里"）。
## 只查碰撞永远查不出"这里根本没有地图"。没有图块层时（harness / 纯节点场景）返回 true。
static func _has_any_tile(world_node: Node2D, pos: Vector2) -> bool:
	var tree: SceneTree = world_node.get_tree()
	if tree == null:
		return true
	var layers: Array[TileMapLayer] = _cached_layers(world_node, tree)
	if layers.is_empty():
		return true
	for tm: TileMapLayer in layers:
		if not is_instance_valid(tm) or tm.tile_set == null:
			continue
		if tm.get_cell_source_id(tm.local_to_map(tm.to_local(pos))) != -1:
			return true
	return false


static func _collect_tilemaps(node: Node, out: Array[TileMapLayer]) -> void:
	if node is TileMapLayer:
		out.append(node as TileMapLayer)
	for child: Node in node.get_children():
		_collect_tilemaps(child, out)


## ── 图层列表缓存（2026-10-08 性能修复）──
## 【为什么需要它】`_tile_blocked` / `_has_any_tile` 是**每只敌人每帧、每个探测点**都要调用的
## 判据：卡墙自救（`enemy.gd::_rescue_if_stuck`）在找不到可站点时会做 6 环 × 12 角度 = 72 次
## 候选探测，每次探测都走一遍 `_tile_blocked` + `_has_any_tile`；而每个都递归整棵场景树重新
## 收集 TileMapLayer。实测（无头、锁 60fps）：20 只敌人被挤入墙时帧率掉到 41fps，禁用该自救
## 即恢复满帧 —— 递归整树是纯冗余开销。
##
## 【为什么只缓存"图层节点列表"而不缓存判定结果】
## 判定结果依赖 pos（每帧每点都不同），缓存无意义；图层**节点列表**则在同一张图内恒定
## （`blast_wall` 只 erase_cell 改格子内容，不增删 TileMapLayer 节点）。
##
## 【失效策略】缓存「顶层场景节点的 instance_id + 图层数组」，命中时再校验图层仍有效。
## 换图时 scan_root 变成新节点 → instance_id 不同 → 自动重扫；同一张图内直接命中缓存。
## ⚠ 不直接持有 Node 引用（避免"退出时 ObjectDB 泄漏"告警）；改用 instance_id 比对后
## 再逐个 `is_instance_valid` 校验缓存图层 —— 即便 instance_id 被复用（旧树已释放、新树
## 恰好同 id），旧图层也已失效 → 校验不过 → 安全重扫，不会命中陈旧图层。
const _NO_ROOT_ID: int = 0
static var _layer_cache_root_id: int = _NO_ROOT_ID
static var _layer_cache_layers: Array[TileMapLayer] = []

static func _cached_layers(world_node: Node2D, tree: SceneTree) -> Array[TileMapLayer]:
	var scan_root: Node = _topmost_scene_node(world_node, tree)
	if scan_root != null:
		var root_id: int = scan_root.get_instance_id()
		if root_id == _layer_cache_root_id and _cache_layers_still_valid():
			return _layer_cache_layers
		var layers: Array[TileMapLayer] = []
		_collect_tilemaps(scan_root, layers)
		_layer_cache_root_id = root_id
		_layer_cache_layers = layers
		return layers
	## scan_root 为 null（极端时序）：不缓存，直接现算。
	var fallback: Array[TileMapLayer] = []
	_collect_tilemaps(world_node, fallback)
	return fallback


static func _cache_layers_still_valid() -> bool:
	for tm: TileMapLayer in _layer_cache_layers:
		if not is_instance_valid(tm):
			return false
	return true


## 本节点所在的顶层场景节点（SceneTree.root 的下一层）。
static func _topmost_scene_node(world_node: Node2D, tree: SceneTree) -> Node:
	var current: Node = MAP_SCENE_QUERY.get_map_root(tree)
	if is_instance_valid(current) and (current == world_node or current.is_ancestor_of(world_node)):
		return current
	var top: Node = world_node
	while top.get_parent() != null and top.get_parent() != tree.root:
		top = top.get_parent()
	return top


## 物理探测：以 probe_radius 圆在 pos 取形，命中 BLOCKING_MASK 上任何碰撞体 → 不空。
## 排除世界节点自身（传送时"玩家已在原点附近"不该把自己算成障碍）。
static func _body_free(world_node: Node2D, pos: Vector2, probe_radius: float) -> bool:
	var shape := CircleShape2D.new()
	shape.radius = probe_radius
	var query := PhysicsShapeQueryParameters2D.new()
	query.shape = shape
	query.transform = Transform2D(0.0, pos)
	query.collision_mask = BLOCKING_MASK
	query.collide_with_bodies = true
	query.collide_with_areas = false
	if world_node is CollisionObject2D:
		var rid := (world_node as CollisionObject2D).get_rid()
		if rid.is_valid():
			query.exclude = [rid]
	return world_node.get_world_2d().direct_space_state.intersect_shape(query, 1).is_empty()


## 按角色真实脚底形状检查静态障碍；不把围住玩家的敌人/队友算作卡墙。
## inset 仅用于确认深度陷入；落点检查用完整形状。include_tiles=false 保留薄围栏旧判据。
static func is_static_geometry_free(body: CharacterBody2D, pos: Vector2,
		inset: float = 0.0, include_tiles: bool = true) -> bool:
	if not is_instance_valid(body) or not body.is_inside_tree():
		return true
	var space: PhysicsDirectSpaceState2D = body.get_world_2d().direct_space_state
	for child: Node in body.get_children():
		var shape_node := child as CollisionShape2D
		if shape_node == null or shape_node.disabled or shape_node.shape == null:
			continue
		var shape: Shape2D = shape_node.shape
		if inset > 0.0 and shape is RectangleShape2D:
			var rect := RectangleShape2D.new()
			rect.size = Vector2(maxf(1.0, shape.size.x - inset * 2.0),
				maxf(1.0, shape.size.y - inset * 2.0))
			shape = rect
		var query := PhysicsShapeQueryParameters2D.new()
		query.shape = shape
		query.transform = shape_node.global_transform
		query.transform.origin += pos - body.global_position
		# 4/8/16 是玩家、敌人和受击盒层；这里只检查实体静态障碍。
		query.collision_mask = body.collision_mask & ~(4 | 8 | 16)
		query.exclude = [body.get_rid()]
		query.collide_with_bodies = true
		query.collide_with_areas = false
		for hit: Dictionary in space.intersect_shape(query, 16):
			var collider: Object = hit.get("collider")
			if collider is StaticBody2D or (include_tiles and collider is TileMapLayer):
				return false
	return true
