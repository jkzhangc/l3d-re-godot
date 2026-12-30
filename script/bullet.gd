extends Node2D

const SCREEN_SHAKE := preload("res://script/screen_shake.gd")

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：子弹 ｜ 层：玩法（Node2D）
## 联机：Host 权威伤害，Client 仅轨迹
## 职责：子弹运行时对象：分帧精灵渲染、飞行与碰撞、命中结算、暴击判定与章节统计。
## 依赖：BulletData、敌人伤害接口、ChapterStats、NetworkWorld（联机 ID 白名单）

## 子弹运行时对象：移动、碰撞和伤害由单机本地或联机 Host 权威执行。
## Client 的同名节点只负责轨迹表现，不能再次对敌人结算伤害；网络传输使用白名单 ID 和索引。
## 子弹实体 — 由远程武器射击生成

signal finished(network_entity_id: int)
## 爆炸发生（仅单机/Host 的权威子弹会触发）。NetworkWorld 用它把爆心坐标广播给 Client：
## 客户端镜像子弹关闭了碰撞与扫掠（network_visual_only），只能靠本事件在**爆心**位置
## 播爆炸表现 —— 否则爆炸特效只能落在镜像子弹的射程尽头，与真正命中点差出几十像素。
signal exploded(network_entity_id: int, position: Vector2)
## 命中特效播报（2026-09-25）：Client 的镜像子弹**不参与碰撞/扫掠**（设计如此，只做视觉弹道），
## 因此它永远不知道自己命中了谁 —— 带 `hit_effect_anim` 的武器在客户端**完全看不到命中特效**
##（用户实测「Tank 被击中的特效动画客户端不显示」，实际影响所有带命中特效的武器）。
## Host 权威弹命中时把 坐标 + 跟随目标 id 交给 NetworkWorld 广播，Client 播同一套特效。
signal hit_effect_applied(position: Vector2, follow_entity_id: int)
##
## 使用单张水平帧条图片渲染：
##   图片被均分为 bullet_anim_frames 列，每帧宽 = 图宽 / 帧数，高 = 图高
##   精灵旋转跟随飞行方向（图片默认朝向为 DOWN，rotation = angle - PI/2）

# ═══════════════════════════════════════
# 公开参数（由武器/生成者设置）
# ═══════════════════════════════════════
var direction: Vector2 = Vector2.RIGHT
var speed: float = 300.0
var max_range: float = 300.0
var damage: float = 0.0
var destroy_on_hit: bool = true
var penetration: int = 0
var critical_rate: float = 0.0             ## 暴击率 (0-100)
var _critical_damage: float = 2.0          ## 暴击伤害倍率（来自 WeaponData.critical_damage）
var _distance_falloff_enabled: bool = false
var _falloff_near_distance: float = 0.0
var _falloff_far_distance: float = 160.0
var _falloff_near_damage: float = 40.0
var _falloff_far_damage: float = 30.0
var _falloff_near_critical_rate: float = 100.0
var _falloff_far_critical_rate: float = 20.0
var element: int = 0                       ## 属性（WeaponData.Element），命中时传给敌人抗性结算

# 外观 — 动画帧条
var _bullet_texture: Texture2D = null
var _bullet_anim_frames: int = 1            ## 水平帧数
var _bullet_frame_duration: int = 1         ## 每帧持续物理帧数
var _anim_counter: int = 0                  ## 物理帧计数（达到 frame_duration 时切帧）
var _current_frame: int = 0                 ## 当前动画帧索引

# 击退（可由 BulletData 设置）
var _knockback_force: float = 0.0
var _knockback_stun: float = 0.0

# 硬直（可由 BulletData 设置）
var _hitstun_duration: float = 0.0

# 覚醒「集中射撃」附带：即死・怯み（命中时结算；tank_enemies 组 Boss 免疫即死 → 伤害×1.5+怯み）
var _instant_kill: bool = false

# 爆炸（グレネードランチャー等爆発物）：命中/到射程/撞墙时原地爆炸
var _explosion_radius: float = 0.0
var _explosion_hurts_players: bool = true
var _explosion_player_radius: float = 0.0   ## 对玩家的自爆半径（2026-09-15）。0=同 _explosion_radius
var _breaks_blast_wall: bool = false        ## 能否炸开可爆破墙（2026-09-16）：默认 false，只有炸药类配 true
var _explode_effect_anim: PackedScene = null
var _explode_sound: AudioStream = null
var _exploded: bool = false

# 伤害源 ID：自增序列（2026-09-15）。原先用 get_instance_id()——对象释放后 ID 会被
# 回收复用，快速连射时新子弹撞上旧 ID → 玩家 take_damage 的 1s 去重窗口把自爆伤害
# 静默吞掉（表现为「离爆炸很近却不受伤」）。自增序列全局唯一，去重只按真实重复命中生效。
static var _next_source_id: int = 1
var _source_id: int = 0

# 碰撞体（可由 BulletData 覆盖）
var _collision_size: Vector2 = Vector2(24, 28)
var _collision_offset: Vector2 = Vector2.ZERO

# ═══════════════════════════════════════
# 内部状态
# ═══════════════════════════════════════
var network_entity_id: int = 0
var network_visual_only: bool = false
var _finished: bool = false
var _distance_traveled: float = 0.0
var _hits: int = 0
var _hit_targets: Dictionary = {}   ## instance_id → true（永久标记，防止重复命中同一目标）
var _shooter: Node2D = null         ## 发射者引用（防止击中自己）
## 命中标签：命中后交给目标的 `on_hit_tag()`（灭火器喷溅等非伤害互动，2026-11-25）
var _hit_tag: String = ""
## 喷雾流（2026-11-25）：本颗子弹不飞行，原地喷出粒子锥并周期结算（灭火器）。
var _spray_stream: bool = false
var _spray_duration: float = 0.32
var _spray_tick_sec: float = 0.08
var _spray_cone_deg: float = 46.0
var _spray_particle_tex: Texture2D = null
var _spray_amount: int = 28
var _spray_life: float = 0.45
var _silent_hit: bool = false
var _spray_age: float = 0.0
var _spray_tick_acc: float = 0.0
var _spray_emitter: CPUParticles2D = null
var _spray_dir: Vector2 = Vector2.RIGHT
## 粒子缩放范围（贴图像素 × scale）与命中判定半径，见 BulletData 同名字段。
var _spray_scale_min: float = 0.35
var _spray_scale_max: float = 0.9
var _spray_hit_radius: float = 12.0
## 粒子实际能飞到的最远距离（按初速/寿命/阻尼反算）——判定用它，而不是标称 max_range，
## 否则会出现「打中了雾还没到的地方」（2026-11-26 用户反馈碰撞体与粒子不匹配）。
var _spray_reach: float = 0.0
## 开火瞬间「子弹位置 − 射手位置」的相对偏移（含枪口高度 + spawn_offset）。
## 喷雾流每帧用它重新定位，这样玩家移动时喷口跟着走，而不是把雾留在原地。
var _spray_follow_offset: Vector2 = Vector2.ZERO
## 无视背刺判定（WeaponData.ignore_backstab）：喷雾/火焰这类武器方向无意义。
var _ignore_backstab: bool = false
## 喷雾粒子是否已经开始（第一帧才建，见 _spawn_spray_particles 注释）。
var _spray_started: bool = false
var _source_is_player_origin: bool = false
var _spawn_offset: float = 0.0      ## 生成点前方偏移（扫掠起点回溯用，2026-09-16）
var _swept_once: bool = false       ## 首帧扫掠已执行（回溯到枪口）


var _hit_effect_anim: PackedScene = null  ## 命中时播放的特效场景
var _hit_effect_follow: bool = false  ## 命中特效是否跟随目标
var _hit_effect_offset_override: Vector2 = Vector2.ZERO  ## 命中特效偏移覆盖
var _hit_sound: AudioStream = null  ## 命中时播放的音效
# ═══════════════════════════════════════
# 节点引用
# ═══════════════════════════════════════
@onready var _sprite: Sprite2D = $Sprite2D
@onready var _area: Area2D = $Area2D


func _ready() -> void:
	if _area:
		if network_visual_only:
			# Client 只外推视觉子弹，绝不参与共享碰撞或伤害判定。
			_area.monitoring = false
			_area.monitorable = false
			_area.collision_layer = 0
			_area.collision_mask = 0
		else:
			_area.area_entered.connect(_on_area_entered)
			_area.body_entered.connect(_on_body_entered)
			if _source_is_player_origin and HitResolver.is_online_session():
				# 玩家来源子弹才打开玩家体/受击盒层；镜像子弹仍在上方关闭碰撞。
				_area.collision_mask |= HitResolver.PLAYER_HIT_MASK
			# 玩家弹组（2026-09-17）：敌方酸弹靠它识别并相消（layer_7「玩家弹」同用途）。
			_area.add_to_group("player_bullets")
	_refresh_sprite()
	_update_area_rotation()


func setup(params: Dictionary) -> void:
	## 从字典批量设置参数（由武器生成代码调用）
	direction = params.get("direction", Vector2.RIGHT)
	speed = params.get("speed", 300.0)
	max_range = params.get("max_range", 300.0)
	damage = params.get("damage", 0.0)
	destroy_on_hit = params.get("destroy_on_hit", true)
	penetration = params.get("penetration", 0)
	critical_rate = params.get("critical_rate", 0.0)
	_critical_damage = params.get("critical_damage", 2.0)
	_distance_falloff_enabled = bool(params.get("distance_falloff_enabled", false))
	_falloff_near_distance = float(params.get("falloff_near_distance", 0.0))
	_falloff_far_distance = float(params.get("falloff_far_distance", 160.0))
	_falloff_near_damage = float(params.get("falloff_near_damage", 40.0))
	_falloff_far_damage = float(params.get("falloff_far_damage", 30.0))
	_falloff_near_critical_rate = float(params.get("falloff_near_critical_rate", 100.0))
	_falloff_far_critical_rate = float(params.get("falloff_far_critical_rate", 20.0))
	element = int(params.get("element", 0))
	network_entity_id = int(params.get("network_entity_id", 0))
	network_visual_only = bool(params.get("network_visual_only", false))
	_bullet_texture = params.get("texture", null)
	_bullet_anim_frames = params.get("anim_frames", 1)
	_bullet_frame_duration = params.get("frame_duration", 1)
	# 碰撞体（>0 则覆盖默认值）
	var cs: Vector2 = params.get("collision_size", Vector2.ZERO)
	if cs != Vector2.ZERO:
		_collision_size = cs
	_collision_offset = params.get("collision_offset", Vector2.ZERO)
	_knockback_force = params.get("knockback_force", 0.0)
	_knockback_stun = params.get("knockback_stun", 0.0)
	_hitstun_duration = params.get("hitstun_duration", 0.0)
	_instant_kill = bool(params.get("instant_kill", false))
	_explosion_radius = float(params.get("explosion_radius", 0.0))
	_explosion_hurts_players = bool(params.get("explosion_hurts_players", true))
	_explosion_player_radius = float(params.get("explosion_player_radius", 0.0))
	_breaks_blast_wall = bool(params.get("breaks_blast_wall", false))
	_spawn_offset = float(params.get("spawn_offset", 0.0))
	_explode_effect_anim = params.get("explode_effect_anim", null)
	_explode_sound = params.get("explode_sound", null)
	_hit_effect_anim = params.get("hit_effect_anim", null)
	_hit_effect_follow = params.get("hit_effect_follow", false)
	_hit_effect_offset_override = params.get("hit_effect_offset_override", Vector2.ZERO)
	_hit_sound = params.get("hit_sound", null)
	_hit_tag = str(params.get("hit_tag", ""))
	_silent_hit = bool(params.get("silent_hit", false))
	_spray_stream = bool(params.get("spray_stream", false))
	_spray_duration = float(params.get("spray_duration", 0.32))
	_spray_tick_sec = float(params.get("spray_tick_sec", 0.08))
	_spray_cone_deg = float(params.get("spray_cone_deg", 46.0))
	_spray_particle_tex = params.get("spray_particle_texture", null)
	_spray_amount = int(params.get("spray_particle_amount", 28))
	_spray_life = float(params.get("spray_particle_lifetime", 0.45))
	_spray_scale_min = float(params.get("spray_particle_scale_min", 0.35))
	_spray_scale_max = float(params.get("spray_particle_scale_max", 0.9))
	_spray_hit_radius = float(params.get("spray_hit_radius", 12.0))
	_spray_dir = direction.normalized()
	_ignore_backstab = bool(params.get("ignore_backstab", false))
	_shooter = params.get("shooter", null)
	_source_is_player_origin = HitResolver.is_player(_shooter)
	_source_id = _next_source_id
	_next_source_id += 1
	_apply_collision_shape()
	_refresh_sprite()
	_update_area_rotation()
	if _spray_stream:
		_setup_spray_stream()


func _process(_delta: float) -> void:
	if Global.debug_visuals:
		queue_redraw()


func _physics_process(delta: float) -> void:
	if _finished:
		return
	if _spray_stream:
		_tick_spray_stream(delta)
		return
	var step: float = speed * delta
	## 扫掠判定（2026-09-16）：Area2D 只在物理帧边界采样重叠，而子弹每帧位移 16~20px，
	## 首个采样点 = spawn_offset(24) + 一帧位移 → 贴脸目标（受击盒中心 <30px）整帧被跳过。
	## 实测：马格南贴脸 12px 必漏判；手枪/霰弹只有 1px 余量（"有时候打不到"）。
	## 改为每帧从上一位置扫到新位置；首帧起点回溯到枪口（生成点 - 朝向×spawn_offset），
	## 把"子弹生成时已在敌人身后"的贴脸情形一并盖住。命中仍走同一条 _hit()（去重/穿透通用）。
	var sweep_from: Vector2 = position
	var muzzle_escape: bool = false
	if not _swept_once and _spawn_offset > 0.0:
		sweep_from = position - direction * _spawn_offset
		## 枪口脱困（2026-09-16 用户复现）：玩家贴着墙（墙在身侧/头顶）朝平行方向开枪时，
		## 枪口点本身落在墙格里 → 起点点查询撞到墙 → 子弹一出膛就被自己脚下的墙吃掉。
		## 首帧允许忽略"包住枪口的墙"，让它先飞出格再照常判定（下一格墙仍然会挡）。
		muzzle_escape = true
	_swept_once = true
	var sweep_to: Vector2 = position + direction * step
	## 先就位再扫掠：命中/爆炸（_explode 用 global_position 作爆心）落在本帧实际位置，
	## 与旧实现（Area2D 在移动后的位置结算重叠）保持一致。
	position = sweep_to
	_sweep(sweep_from, sweep_to, muzzle_escape)
	if _finished:
		return
	_distance_traveled += step

	# 动画帧更新
	if _bullet_anim_frames > 1:
		_anim_counter += 1
		if _anim_counter >= _bullet_frame_duration:
			_anim_counter = 0
			_current_frame = (_current_frame + 1) % _bullet_anim_frames
			_refresh_sprite()

	if _distance_traveled >= max_range:
		_finish()


## 线段扫掠：从 from 到 to 依次取最近碰撞体，交给 _hit 结算（可穿透）。
## 只认 HurtArea（受击盒）与可伤害体；图块墙按原规则挡下并触发爆炸。
## muzzle_escape = 首帧从枪口起扫，且允许忽略"把枪口包在里面的那堵墙"（贴墙开枪脱困）。
func _sweep(from: Vector2, to: Vector2, muzzle_escape: bool = false) -> void:
	if network_visual_only or _finished:
		return
	if not _area or _area.collision_mask == 0:
		return
	## 尊重"人为关掉碰撞"的约定（network_visual_only 之外，测试/harness 也会用
	## monitoring=false 屏蔽某颗子弹的自动命中）——扫掠不能绕过它。
	if not _area.monitoring:
		return
	if from.is_equal_approx(to):
		return
	var space: PhysicsDirectSpaceState2D = get_world_2d().direct_space_state
	if space == null:
		return
	var start: Vector2 = from
	var exclude: Array[RID] = []
	if _shooter is CollisionObject2D:
		exclude.append((_shooter as CollisionObject2D).get_rid())

	## ① 起点已在碰撞体内（贴脸：生成点/枪口落在敌人身上）——
	##    Godot 的 intersect_ray 不报"射线起点位于形状内部"的命中，
	##    必须先用点查询补这一格，否则贴脸依旧漏判（实测 12px 马格南）。
	var point_query := PhysicsPointQueryParameters2D.new()
	point_query.position = from
	point_query.collision_mask = _area.collision_mask
	point_query.collide_with_areas = true
	point_query.collide_with_bodies = true
	point_query.exclude = exclude
	for info: Dictionary in space.intersect_point(point_query, 16):
		if _finished:
			return
		var hit_col: Object = info.get("collider")
		exclude.append(info.get("rid") as RID)
		if hit_col is Node2D:
			## 枪口脱困：起点落在"不可伤害的墙"里 → 忽略这堵墙（继续扫掠），
			## 否则贴墙开枪时子弹一出膛就被脚下的墙吃掉（用户 2026-09-16 复现）。
			if muzzle_escape and not _is_damageable(hit_col):
				continue
			if not _handle_swept_collider(hit_col, maxf(0.0, _distance_traveled - (_spawn_offset if muzzle_escape else 0.0))):
				return
	if _finished:
		return

	## ② 沿线扫掠：最多取 8 个碰撞体（穿透上限远小于此值），避免异常情况下死循环
	for _i: int in 8:
		var query := PhysicsRayQueryParameters2D.create(start, to)
		query.collision_mask = _area.collision_mask
		query.collide_with_areas = true
		query.collide_with_bodies = true
		query.exclude = exclude
		var hit_info: Dictionary = space.intersect_ray(query)
		if hit_info.is_empty():
			return
		exclude.append(hit_info.get("rid") as RID)
		var collider: Object = hit_info.get("collider")
		# 用本次碰撞点，而非整帧终点，避免高速弹/穿透弹按错误路程衰减。
		var contact_distance: float = maxf(0.0, _distance_traveled + from.distance_to(hit_info["position"]) - (_spawn_offset if muzzle_escape else 0.0))
		if not _handle_swept_collider(collider, contact_distance):
			return
		if _finished:
			return
		start = (hit_info.get("position") as Vector2) + direction * 1.0


## 该碰撞体是否"可伤害"（自身或其父节点有 take_damage）——墙/静态障碍为 false。
func _is_damageable(collider: Object) -> bool:
	if not (collider is Node2D):
		return false
	var node: Node2D = collider as Node2D
	if node.has_method("take_damage"):
		return true
	var parent: Node = node.get_parent()
	return parent != null and parent.has_method("take_damage")


## 扫掠命中分派：返回 true 表示继续扫掠（穿透/无关触发区），false 表示停止。
func _handle_swept_collider(collider: Object, contact_distance: float = -1.0) -> bool:
	if collider is Area2D:
		## 与 _on_area_entered 同规则：只认 HurtArea，其余触发区（视野/事件/拾取）忽略
		if (collider as Area2D).name != "HurtArea":
			return true
	elif not _is_damageable(collider):
		_finish()   ## 图块墙/静态障碍：挡下子弹（爆炸物在此引爆）
		return false
	_hit(collider as Node2D, contact_distance)
	return not _finished


func _on_area_entered(area: Area2D) -> void:
	# 只认受击盒（HurtArea，layer5=16）。mask 含子弹阻挡层(32)后，路上会扫过各系统的
	# 触发区（敌人 VisionArea 半径 200 圈、BossEncounter 检测区等）——它们的父节点
	# 也可能是敌人，不过滤就是"隔空伤害"（用户 2026-09-13 回归：背后/远处的敌人被打）。
	if area.name != "HurtArea":
		return
	print("[子弹] area_entered: %s (parent=%s)" % [area.name, area.get_parent().name if area.get_parent() else "null"])
	_hit(area.get_parent() if area.get_parent() else area)


func _on_body_entered(body: Node2D) -> void:
	print("[子弹] body_entered: %s" % body.name)
	# 图块墙/静态障碍（无 take_damage 链）→ 子弹被墙挡下，穿透无效（2026-09-13 用户回归：
	# 玩家子弹穿图块墙。mask = 敌人|受击盒|子弹阻挡(32)：图块只有在 TileSet 里**标记过
	# 「子弹阻挡」层**才挡子弹（2026-09-16 用户定稿：标记的挡、没标记的穿）。
	if not body.has_method("take_damage") \
			and not (body.get_parent() and body.get_parent().has_method("take_damage")):
		_finish()
		return
	_hit(body)


## ── 喷雾流 ──
## 子弹本身不移动：生成一个朝 `direction` 的 CPUParticles2D 锥，持续 spray_duration 秒；
## 期间每 spray_tick_sec 对锥内可伤害目标 / 可交互机关结算一次。
## Client 的镜像弹（network_visual_only）只播粒子，不结算。
func _setup_spray_stream() -> void:
	## 关掉子弹本体精灵：`bullet_texture` 是 6 帧横条，喷雾流不播帧动画（anim_frames=1），
	## 整条 288px 贴图会被当成一张图绘制 → 视觉上就是"朝向上排了一整列子弹"。
	var body_sprite := get_node_or_null("Sprite2D") as Sprite2D
	if body_sprite != null:
		body_sprite.visible = false
	if _area:
		_area.monitoring = false
		_area.collision_mask = 0
		_area.collision_layer = 0
		_area.monitorable = false
	z_index = maxi(z_index, 2)
	## 最远粒子的落点 ≈ 0.975·max_range；判定按 0.95 收口，留一点余量防边界抖动。
	_spray_reach = max_range * 0.95
	## ★粒子**不在这里**创建 —— 原因见 _spawn_spray_particles() 的注释：
	## setup() 在 `bullet.position = 枪口位置` 之前被调用，此刻节点还在世界原点。


## 创建喷雾粒子锥并点火。
##
## 【为什么必须延后到第一帧】
## `PlayerRangedAttackState` 的调用顺序是 `bullet.setup()`(行 230) → `bullet.position = 枪口位置`(行 239)。
## 也就是说 setup 时本节点还在**世界原点**。而 `local_coords = false` 的粒子用
## 「出生瞬间的世界坐标」定位 —— 在这里建粒子，整团雾会堆在世界原点，
## 玩家看到的就是「喷出去一瞬间就消失」（2026-11-26 用户实测）。
##
## `_spray_follow_offset` 同理：必须等 position 就位后再算，否则偏移是 `-shooter.position`，
## 每帧 `_update_spray_anchor()` 会把节点强行拉回原点。
func _spawn_spray_particles() -> void:
	## 此刻 global_position 已经是真实枪口位置，减出来的偏移才有意义。
	if is_instance_valid(_shooter) and (_shooter as Node2D) != null:
		_spray_follow_offset = global_position - (_shooter as Node2D).global_position
	var p := CPUParticles2D.new()
	p.name = "SprayParticles"
	## ★local_coords = false（2026-11-26）：粒子出生后用自己的世界坐标，
	## 父节点（本子弹）移动时只改变**新粒子**的出生点，不会把已经喷出去的雾拖着平移。
	## 配合 _update_spray_anchor()，玩家边走边喷时喷口跟着人、雾留在身后。
	p.local_coords = false
	p.amount = maxi(4, _spray_amount)
	p.lifetime = maxf(0.1, _spray_life)
	p.one_shot = false
	p.explosiveness = 0.0
	p.direction = _spray_dir
	p.spread = _spray_cone_deg * 0.5
	p.gravity = Vector2.ZERO
	## 初速 / 阻尼（2026-11-26 用户第二次调参：要更快，且「一开始很快、后面越来越慢」）。
	##
	## CPUParticles2D 只有线性 `damping`（匀减速），没有速度曲线，所以用
	## **高初速 + 强阻尼**去做 ease-out 的观感：匀减速到静止的位移 = v₀²/(2d)，
	## 令它正好等于 max_range → d = v₀²/(2R)。这样：
	##   · 前 20% 时间内走完约 48% 路程，前 40% 时间走完约 78%（实测），
	##     视觉上就是「冲出去 → 迅速被空气阻力刹住 → 原地散开」；
	##   · 速度降到 0 后停住（Godot 的 damping 不会让速度反向）；
	##   · 最远落点仍 ≈ max_range，判定射程继续和视觉对齐。
	## 初速从 0.85~1.15·v_ref 提到 1.9~2.5·v_ref（约 2.2 倍），阻尼相应提到约 9 倍。
	var v_ref: float = max_range / maxf(_spray_life, 0.1)
	p.initial_velocity_min = v_ref * 1.9
	p.initial_velocity_max = v_ref * 2.5
	## 用**最快那颗**反解阻尼：它正好在 R 处停下；慢粒子停在更近的位置，
	## 自然形成「近处浓、远处稀」的层次（不需要额外配置）。
	var v_stop: float = v_ref * 2.5
	var damp: float = v_stop * v_stop / (2.0 * maxf(max_range, 1.0))
	p.damping_min = damp
	p.damping_max = damp
	## 粒子尺寸（用户 2026-11-26：之前 1.1~2.4 太大，盖住整个角色）。
	p.scale_amount_min = maxf(0.05, _spray_scale_min)
	p.scale_amount_max = maxf(_spray_scale_min, _spray_scale_max)
	p.color = Color(1.0, 1.0, 1.0, 0.9)
	## 粒子从白到透明（与 HTML 预览的径向渐变+淡出同观感）。
	var ramp := Gradient.new()
	ramp.set_color(0, Color(1, 1, 1, 0.85))
	ramp.set_color(1, Color(1, 1, 1, 0.0))
	ramp.add_point(0.6, Color(1, 1, 1, 0.55))
	p.color_ramp = ramp
	if _spray_particle_tex != null:
		p.texture = _spray_particle_tex
	p.emitting = true
	add_child(p)
	_spray_emitter = p


func _tick_spray_stream(delta: float) -> void:
	_spray_age += delta
	## 第一帧才建粒子（见 _spawn_spray_particles 注释），顺便补一次开局结算。
	if not _spray_started:
		_spray_started = true
		_spawn_spray_particles()
		if not network_visual_only:
			_apply_spray_hits()
	## 喷口实时跟随射手（2026-11-26 用户反馈：移动时喷雾留在原地，看起来怪）。
	_update_spray_anchor()
	if _spray_age <= _spray_duration:
		if not network_visual_only:
			_spray_tick_acc += delta
			if _spray_tick_acc >= _spray_tick_sec:
				## 减去步长而不是归零：归零会把超出部分丢掉，tick 节奏随帧数漂移，
				## 实测 0.32s 只打出 4 次而不是预期的 5 次（2026-11-26）。
				_spray_tick_acc -= _spray_tick_sec
				_apply_spray_hits()
		return
	if _spray_emitter != null:
		_spray_emitter.emitting = false
	## 粒子寿命结束后收尾（表现侧多留一点，保证最后一颗也散完）。
	if _spray_age >= _spray_duration + _spray_life + 0.1:
		_finish()


## 把喷雾发射点钉在射手身上。
##
## 【只跟位置、不跟朝向】方向在开火那一刻由 `_spray_dir` 锁定 ——
## 如果跟着转身，已经喷出去的雾会拐弯，比"留在原地"更怪。
##
## 【为什么要偏移】子弹生成点是「枪口高度 + 前向 spawn_offset」，
## 直接吸到 `shooter.global_position`（脚下原点）会让雾从脚底冒出来。
## 所以在开火瞬间记下相对偏移，之后每帧用 `射手位置 + 偏移` 还原。
func _update_spray_anchor() -> void:
	if not is_instance_valid(_shooter):
		return
	var shooter_node: Node2D = _shooter as Node2D
	if shooter_node == null:
		return
	global_position = shooter_node.global_position + _spray_follow_offset


## 锥内结算：敌人按 take_damage，可交互机关按 on_hit_tag。
func _apply_spray_hits() -> void:
	if not is_inside_tree() or network_visual_only:
		return
	var tree := get_tree()
	for e: Node in HitResolver.damage_targets(tree):
		if not (e is Node2D) or not (e as Node2D).has_method("take_damage"):
			continue
		var node := e as Node2D
		if not _in_spray_cone(node.global_position):
			continue
		## ⚠ Node 的方法是 is_in_group()（没有 in_group）——写成 in_group 会让每次 tick 抛
		## "Nonexistent function"，整段锥内结算中断（训练木偶实测）。
		if node == _shooter:
			continue
		node.take_damage(damage, 0.0, _spray_dir, false, 0.0, 0.0, _source_id, element)
	for prop: Node in tree.get_nodes_in_group("interactive_prop"):
		if not (prop is Node2D):
			continue
		var pnode := prop as Node2D
		if not _in_spray_cone(pnode.global_position):
			continue
		if not _hit_tag.is_empty() and pnode.has_method("on_hit_tag"):
			pnode.call("on_hit_tag", _hit_tag, element)


## 喷雾锥内判定（2026-11-26 重写）。
##
## 【旧实现的问题】只比较「目标中心点到锥轴的角度」。粒子有体积（17~43px），
## 雾已经糊在敌人身上、敌人中心点却还在锥外 → 表现为「碰撞体比粒子小、打不到」。
## 另外距离上限用的是标称 max_range，而粒子受阻尼实际只飞一半 → 「打到没雾的地方」。
##
## 【现在的判据】
##   ① 距离 ≤ _spray_reach（按粒子初速/寿命/阻尼反算的真实落点）；
##   ② 在锥轴前方（点积 > 0，排除背后）；
##   ③ 到锥轴的垂直距离 ≤ _spray_hit_radius（贴脸必中），或中心点落在半锥角内。
func _in_spray_cone(point: Vector2) -> bool:
	var to: Vector2 = point - global_position
	var dist: float = to.length()
	if dist < 0.001 or dist > _spray_reach:
		return false
	if to.dot(_spray_dir) <= 0.0:
		return false
	if absf(to.cross(_spray_dir)) <= _spray_hit_radius:
		return true
	return absf(_spray_dir.angle_to(to)) <= deg_to_rad(_spray_cone_deg * 0.5)


func _hit(target: Node2D, contact_distance: float = -1.0) -> void:
	## 击中目标的默认处理 — 子类或外部可覆写
	if not is_instance_valid(target) or network_visual_only or _finished \
			or not HitResolver.is_damage_authority():
		return

	# 解析真正的可伤害目标（如果传入的是受击碰撞体 Area2D，取其父节点）
	var damageable: Node2D = target
	if not target.has_method("take_damage") and target.get_parent() and target.get_parent().has_method("take_damage"):
		damageable = target.get_parent()

	if not damageable.has_method("take_damage"):
		return

	## ★可交互机关（火堆等，2026-11-26 用户反馈）：
	## 它实现 `take_damage` 只是为了让子弹/近战能"命中"它，本质上不该吃普通伤害 ——
	## 但走常规分支会连带血量结算、**喷血特效**和**通用打击音**，手枪打火堆就在流血。
	## 这里只把它自己的 tag / 元素判定转过去，然后让子弹停下
	## （机关在「子弹阻挡」层 32，本来就该挡弹）。
	var prop: Node = null
	if damageable.is_in_group("interactive_prop"):
		prop = damageable
	elif damageable.get_parent() != null and damageable.get_parent().is_in_group("interactive_prop"):
		prop = damageable.get_parent()
	if prop != null:
		if not _hit_tag.is_empty() and prop.has_method("on_hit_tag"):
			prop.call("on_hit_tag", _hit_tag, element)
		if prop.has_method("take_damage"):
			## 伤害恒为 0：机关只看 element（3=氷 才熄灭），不看数值。
			prop.call("take_damage", 0.0, 0.0, direction, false, 0.0, 0.0, _source_id, element)
		_finish()
		return

	# 关闭友伤的队友必须透明：早于去重、穿透计数和爆炸触发。单机保留旧排除。
	if damageable == _shooter:
		return
	if HitResolver.is_friendly_player_hit(_shooter, damageable, _source_is_player_origin):
		if not HitResolver.is_online_session() or not HitResolver.friendly_fire_enabled():
			return

	# 去重：永久标记已命中目标，绝不对同一目标重复判定
	var tid: int = damageable.get_instance_id()
	if tid in _hit_targets:
		print("[子弹] *** 去重拦截！tid=%d name=%s ***" % [tid, damageable.name])
		return
	_hit_targets[tid] = true
	print("[子弹] 去重记录: tid=%d name=%s (累计=%d)" % [tid, damageable.name, _hit_targets.size()])

	# 跳过已死亡的目标（尸体不挡子弹、不消耗穿透）
	if damageable.get("_is_dead") == true or damageable.get("_is_dying") == true:
		return

	# 爆発物（Gランチャー等）：不对直击目标单独结算 —— 伤害/击退由 _finish()
	# 里的爆炸对半径内统一给，避免直击+爆炸双倍计伤。
	if _explosion_radius > 0.0:
		_finish()
		return

	_hits += 1

	# 掷骰判定暴击（爆头）；暴击时伤害按倍率放大（数值与黄色数字一致）
	var travel: float = _distance_traveled if contact_distance < 0.0 else contact_distance
	var is_headshot: bool = _roll_critical(travel)
	var base_damage: float = get_damage_at_distance(travel)
	var final_damage: float = base_damage * _critical_damage if is_headshot else base_damage

	# 覚醒「集中射撃」的即死・怯み：
	# 普通敌人 → 伤害拉满即死（走正常死亡路径，尸体/死亡表照常）；
	# tank_enemies 组 Boss → 免疫即死（原作：即死系对 Boss 无效）→ 伤害 ×1.5 + 怯み。
	var hitstun: float = _hitstun_duration
	if _instant_kill:
		## `get()` 对「没有该字段的自定义可伤害体」返回 null，`bool(null)` 会当场报
		## `Invalid call. Nonexistent 'bool' constructor`（训练木偶就踩过）→ 用 `== true` 判。
		var instant_immune: bool = damageable.get("instant_kill_immune") == true
		if damageable.is_in_group("tank_enemies") or instant_immune:
			final_damage *= 1.5
			hitstun = maxf(hitstun, 0.8)
		else:
			final_damage = maxf(final_damage, 99999.0)
			hitstun = maxf(hitstun, 0.1)

	## 背刺是否在本击生效（供击杀归属：即死击杀成就 / 必杀次数成就）
	var backstab_applied: bool = false
	if not _instant_kill \
			and not _ignore_backstab \
			and HitResolver.is_player(_shooter) \
			and damageable.is_in_group("enemy") \
			and damageable.has_method("is_backstab_hit") \
			and bool(damageable.call("is_backstab_hit", direction)):
		final_damage = float(damageable.call("apply_backstab", final_damage))
		hitstun = maxf(hitstun, 0.1)
		backstab_applied = true
		## 成就「必杀专家」：计的是**发动**次数（不是击杀数），在这里记最准。
		var bs_state: PlayerState = Players.get_state_for_entity(_shooter)
		ACHIEVEMENTS.on_backstab(bs_state.seat_index if bs_state else ACHIEVEMENTS.TEAM_SEAT)

	# 尝试对目标造成伤害
	# 传递击退参数 + 硬直时长 + 源头ID（供目标侧去重）
	print("[子弹] >>> 造成伤害！tid=%d name=%s damage=%d <<<" % [tid, damageable.name, int(final_damage)])
	var hp_before: float = float(damageable.get("current_hp")) if damageable.get("current_hp") != null else 0.0
	if damageable.is_in_group("player"):
		# causes_heat 必须沿用原语义（爆炸家族附加 Heat）；友伤关闭/开启的差异
		# 已在 Player.take_damage 内统一处理，不能在这里替敌人子弹关掉 Heat。
		damageable.take_damage(final_damage, _knockback_force, direction, is_headshot, _knockback_stun, hitstun, _source_id, element, _explosion_radius > 0.0, _shooter, _source_is_player_origin)
	else:
		damageable.take_damage(final_damage, _knockback_force, direction, is_headshot, _knockback_stun, hitstun, _source_id, element, _explosion_radius > 0.0)
	var hp_after: float = float(damageable.get("current_hp")) if damageable.get("current_hp") != null else hp_before
	_record_chapter_damage(hp_before, hp_after, is_headshot, backstab_applied, damageable)

	## 命中标签（2026-11-25）：灭火器喷溅 / 其他"非伤害互动"子弹在正常伤害之后
	## 额外通知目标。目标没实现 on_hit_tag 就跳过 —— 对普通敌人零影响。
	if not _hit_tag.is_empty() and damageable.has_method("on_hit_tag"):
		damageable.call("on_hit_tag", _hit_tag, element)

	# 播放命中特效
	if _hit_effect_anim:
		var bf: Node2D = damageable if _hit_effect_follow else null
		## 偏移优先级：武器覆盖 > 目标自身 hurt_effect_offset（大体型敌人抬到躯干，2026-09-15）
		var fx_offset := _hit_effect_offset_override
		if fx_offset == Vector2.ZERO and "hurt_effect_offset" in damageable:
			fx_offset = damageable.hurt_effect_offset
		VXAnimSprite.play_scene(_hit_effect_anim, damageable.global_position, MAP_SCENE_QUERY.get_map_root(get_tree()), 10.0, bf, fx_offset)
		## 联机表现转发（见 hit_effect_applied 声明处注释）。单机也会 emit，
		## NetworkWorld 侧有 is_host 闸；单机没连监听者，无副作用。
		var follow_id: int = 0
		if _hit_effect_follow and "network_entity_id" in damageable:
			follow_id = int(damageable.network_entity_id)
		hit_effect_applied.emit(damageable.global_position, follow_id)
	# 播放命中音效（世界坐标定位：声源=命中点，2026-10-20）
	## 数据没配 → 按属性取默认击中音（2026-11-01 用户要求「每个属性不同击中音」）
	## → 都没配 → 通用默认打击音「殴る」1.5 调（2026-11-04 用户指定）。
	## silent_hit（2026-11-25）：灭火器这类工具命中时不播任何击中音 ——
	## 注意 resolve_hit 在"没配"时会回退属性音/通用打击音，光把 hit_sound 留空是不够的。
	var hit_sfx: AudioStream = null if _silent_hit else ELEMENT_FX.resolve_hit(_hit_sound, element)
	if hit_sfx:
		Global.play_sfx_managed(hit_sfx, MAP_SCENE_QUERY.get_map_root(get_tree()), true,
			ELEMENT_FX.resolve_hit_pitch(_hit_sound, element), damageable.global_position,
			ELEMENT_FX.resolve_hit_volume_db(_hit_sound, element))

	print("[子弹] 击中: %s | 伤害=%d | 爆头=%s | 穿透剩余=%d" % [damageable.name, int(final_damage), str(is_headshot), penetration - _hits + 1])

	if destroy_on_hit and _hits > penetration:
		_finish()


func _finish() -> void:
	if _finished:
		return
	_finished = true
	# 爆発物：命中 / 撞墙 / 飞到射程尽头都在当前位置爆炸（原作 Gランチャー语义）
	if _explosion_radius > 0.0 and not _exploded:
		_explode()
	finished.emit(network_entity_id)
	queue_free()


## 被敌方酸弹相消（2026-09-17 ブレインディモス）：直接销毁、不触发爆炸/finished 之外的副作用。
## 原作 enemy.html ブレインディモス条：「正面から撃ち合いをすると酸で銃弾を相殺してしまう」。
func cancel_by_enemy_acid() -> void:
	if _finished:
		return
	_finished = true
	queue_free()


## 定点引爆（スティンガー锁定打击用，2026-11-02）：
## 不飞行、不做扫掠/碰撞，直接在 `center` 结算**一次本发子弹的爆炸**（含即死、
## 爆风外圈、自爆玩家、blast_wall、爆炸特效/音效、章节统计），随后销毁。
##
## 【为什么复用本节点而不是另写一套】爆炸语义全集中在 `_explode()`：即死对 Boss 的
## 降级、外圈推击、属性抗性、可爆破墙……任何一处另写都会和普通弹道逐渐分叉
## （2026-09-24「联机弓弩不爆炸」就是同类分叉的教训）。锁定打击只需要一个"不会动的爆点"。
func detonate_at(center: Vector2) -> void:
	if _finished:
		return
	global_position = center
	_finished = true
	if _explosion_radius > 0.0 and not _exploded:
		_explode()
	finished.emit(network_entity_id)
	queue_free()

## 调试用爆炸范围环（TAB 打开 `Global.debug_visuals` 后才真的生成节点）。
## 静态入口内部自带开关判断 —— 关闭时零开销，调用点不需要再写一遍 if。
const DEBUG_BLAST_RING := preload("res://script/debug_blast_ring.gd")
const ELEMENT_FX := preload("res://script/element_fx.gd")
const HitResolver := preload("res://script/hit_resolver.gd")


func _explode() -> void:
	## 原地爆炸：半径内敌人统一结算（超プッシュ按子弹击退参数），
	## 可波及玩家（自爆，explosion_hurts_players），并引爆 blast_wall。
	## 仅单机/Host 的权威子弹会走到这里（Client 镜像子弹 monitoring 已关，不会命中）。
	if _exploded or network_visual_only or not HitResolver.is_damage_authority():
		return
	_exploded = true
	var center: Vector2 = global_position
	SCREEN_SHAKE.explosion(self, center, _explosion_radius)
	## ★调试可视化（2026-10-01 用户需求）：把这一炸的**实际范围**画出来并停留 2 秒。
	## 对敌半径 = `_explosion_radius`；对玩家自爆半径只在「会波及玩家」且与主环不同时才画。
	DEBUG_BLAST_RING.show_ring(center, _explosion_radius, MAP_SCENE_QUERY.get_map_root(get_tree()),
		_explosion_player_radius if _explosion_hurts_players else 0.0)
	if _explode_effect_anim:
		VXAnimSprite.play_scene(_explode_effect_anim, center, MAP_SCENE_QUERY.get_map_root(get_tree()))
	## 爆炸音：数据没配 → 按属性取默认爆炸音（炎/雷/氷/酸 各不相同）
	var boom_sfx: AudioStream = ELEMENT_FX.resolve_explosion(_explode_sound, element)
	if boom_sfx:
		## 世界坐标定位 + 距离衰减（2026-10-20）：播放器挂场景、声源钉在爆心 ——
		## 子弹随即 queue_free，不能把播放器作为自己的子节点（否则声音被一起释放）。
		Global.play_sfx_managed(boom_sfx, MAP_SCENE_QUERY.get_map_root(get_tree()), true, 1.0, center)
	# 联机：把爆心与弹丸标识交给 NetworkWorld 广播（Client 用它播同一套爆炸表现）。
	exploded.emit(network_entity_id, center)

	var applied_force: float = _knockback_force if _knockback_force > 0.0 else HitResolver.EXPLOSION_KNOCKBACK_FORCE
	## 目标组 = 真敌人 + 训练木偶（木偶不在 "enemy" 组，见 HitResolver.DAMAGE_TARGET_GROUPS）。
	for e: Node in HitResolver.damage_targets(get_tree()):
		if e is not Node2D or not is_instance_valid(e):
			continue
		var enemy := e as Node2D
		if enemy.global_position.distance_to(center) > _explosion_radius:
			continue
		if not enemy.has_method("take_damage"):
			continue
		if enemy.get("_is_dead") == true or enemy.get("_is_dying") == true:
			continue
		var dir: Vector2 = (enemy.global_position - center).normalized() if enemy.global_position != center else Vector2.UP
		# 即死効果在爆炸路径同样生效（2026-09-15 火箭筒）：普通敌人拉满即死；
		# tank_enemies 组 Boss 免疫即死 → 伤害 ×1.5 + 0.8s 怯み（与直击路径同一结算）。
		var blast_damage: float = damage
		## ★2026-10-30：爆炸震慑 = 击退 + 位移结束后 2s 硬直（见 HitResolver 常量）。
		var blast_hitstun: float = HitResolver.EXPLOSION_HITSTUN_SEC
		if _instant_kill:
			if enemy.is_in_group("tank_enemies") or enemy.get("instant_kill_immune") == true:
				blast_damage *= 1.5
			else:
				blast_damage = maxf(blast_damage, 99999.0)
		var hp_before: float = float(enemy.get("current_hp")) if enemy.get("current_hp") != null else 0.0
		enemy.take_damage(blast_damage, applied_force, dir, false,
			HitResolver.EXPLOSION_KNOCKBACK_STUN, blast_hitstun, _source_id, element, true)
		var hp_after: float = float(enemy.get("current_hp")) if enemy.get("current_hp") != null else hp_before
		_record_chapter_damage(hp_before, hp_after, false, false, enemy)

	## ★爆炸外圈（2026-10-31）：主半径之外再推一圈 —— 击退 + 1s 硬直 + 20% 主爆伤害
	## （2026-11-01 加伤害与**属性效果**）。传**基础 damage**（不含即死拉满）——
	## 外圈不该变成即死范围；element 跟随本发子弹，雷/氷/炎的 debuff 外圈同样吃。
	var ring: int = HitResolver.apply_explosion_outer_ring(
		get_tree(), center, _explosion_radius, _source_id, damage, element)
	if ring > 0:
		print("[爆炸] 冲击圈推开 %d 只敌人（击退 %.0f + 硬直 %.1fs + %.0f 伤害）" % [
			ring, HitResolver.OUTER_RING_KNOCKBACK, HitResolver.OUTER_RING_HITSTUN_SEC,
			damage * HitResolver.OUTER_RING_DAMAGE_RATIO])

	if _explosion_hurts_players:
		# 对玩家的自爆半径独立可调（2026-09-15）：0=同爆炸半径；>0 用小半径——
		# 爆风对敌人范围大，但自爆只惩罚贴脸开火，远处误伤观感由该值控制。
		var player_radius: float = _explosion_player_radius if _explosion_player_radius > 0.0 else _explosion_radius
		for p: Node in get_tree().get_nodes_in_group("player"):
			if p is not Node2D or not is_instance_valid(p):
				continue
			var pl := p as Node2D
			if pl.global_position.distance_to(center) > player_radius:
				continue
			if not pl.has_method("take_damage"):
				continue
			if pl.get("_is_dying") == true:
				continue
			var pdir: Vector2 = (pl.global_position - center).normalized() if pl.global_position != center else Vector2.UP
			# 自爆保留原伤害；队友友伤统一由 Player.take_damage 最终入口处理。
			## 末位 is_explosion=true：安雄「自爆无效体质」按这个标志 + 来源判定免疫
			## （Player.take_damage 里判 source_owner == self）。
			pl.take_damage(damage, applied_force, pdir, false, 0.3, 0.2, _source_id, element, false, _shooter, _source_is_player_origin, true)

	## 可爆破墙体（blast_wall）：与投掷物爆炸同一入口
	for w: Node in get_tree().get_nodes_in_group("blast_wall"):
		if w is Node2D and (w as Node2D).has_method("apply_explosion"):
			(w as Node2D).call("apply_explosion", center, _explosion_radius, _breaks_blast_wall)

	## 可交互机关（火堆等，2026-11-26）：爆炸也能触发 tag / 元素判定。
	## 与 throwable_projectile._explode 走同一个 `on_throwable_hit`，
	## 避免出现"手雷能灭、火箭弹不能灭"这种分叉。
	for prop: Node in get_tree().get_nodes_in_group("interactive_prop"):
		if not (prop is Node2D) or not is_instance_valid(prop):
			continue
		var pn := prop as Node2D
		if pn.global_position.distance_to(center) > _explosion_radius:
			continue
		if pn.has_method("on_throwable_hit"):
			pn.call("on_throwable_hit", "", element)


func _record_chapter_damage(hp_before: float, hp_after: float, is_headshot: bool,
		instant: bool = false, target: Node = null) -> void:
	if not is_instance_valid(_shooter):
		return
	var shooter_state: PlayerState = Players.get_state_for_entity(_shooter)
	if not shooter_state:
		return
	var chapter_stats: Node = get_node_or_null("/root/ChapterStats")
	if not chapter_stats:
		return
	var actual_damage: float = maxf(0.0, hp_before - hp_after)
	if chapter_stats.has_method("record_damage_dealt"):
		chapter_stats.record_damage_dealt(shooter_state.seat_index, actual_damage)
	## 咲夜：射击伤害同样积攒 TP（每 50 伤害 +1 TP；ウィルス活性化中不积攒）。
	if actual_damage > 0.0 and _shooter.has_method("sakuya_on_damage_dealt"):
		_shooter.sakuya_on_damage_dealt(actual_damage)
	if hp_before > 0.0 and hp_after <= 0.0 and chapter_stats.has_method("record_kill"):
		chapter_stats.record_kill(shooter_state.seat_index, is_headshot, target)
	## 成就：击杀计数 + 即死击杀（觉醒集中射撃 or 背刺都算即死级手段）
	ACHIEVEMENTS.on_kill(shooter_state.seat_index, _instant_kill or instant)


func _refresh_sprite() -> void:
	## 水平帧条渲染：图片均分为 bullet_anim_frames 列
	## 精灵朝向 = 飞行方向（图片默认朝 RIGHT，即 0°）
	if not _sprite or not _bullet_texture:
		return

	_sprite.texture = _bullet_texture
	_sprite.region_enabled = true

	var tex_w: float = _bullet_texture.get_width()
	var tex_h: float = _bullet_texture.get_height()
	var frame_w: float = tex_w / float(_bullet_anim_frames)

	_sprite.region_rect = Rect2(_current_frame * frame_w, 0, frame_w, tex_h)
	# 旋转精灵指向飞行方向（图片默认朝向为 DOWN，需 -PI/2 补偿）
	_sprite.rotation = direction.angle() - PI / 2.0


func _update_area_rotation() -> void:
	## 让 Area2D 碰撞体跟随子弹方向旋转（参考敌人攻击矩形旋转）
	## 优先用 _area 缓存引用，若未初始化则用 $ 路径（setup 在 add_child 前调用）
	var area: Area2D = _area if _area else $Area2D
	if area:
		area.rotation = direction.angle()


func _apply_collision_shape() -> void:
	## 应用碰撞体尺寸和偏移（由 setup() 在 _update_area_rotation 之前调用）
	## 注意：setup() 在 add_child() 之前调用，此时 @onready 未初始化，
	##       必须用 $ 路径而非 _area 缓存引用。
	var shape_node: CollisionShape2D = $Area2D/CollisionShape2D
	if not shape_node:
		return
	var shape: Shape2D = shape_node.shape
	if shape is RectangleShape2D:
		(shape as RectangleShape2D).size = _collision_size
		print("[子弹] 碰撞体尺寸已更新: %s | 偏移: %s" % [_collision_size, _collision_offset])
	else:
		print("[子弹] _apply_collision_shape: shape 不是 RectangleShape2D, 类型=%s" % shape.get_class())
	shape_node.position = Vector2.ZERO
	# 将 Area2D 节点移到精灵中心，避免 offset 随 Area2D 旋转偏移
	var _area_node: Area2D = $Area2D
	if _area_node:
		_area_node.position = _collision_offset


func _draw() -> void:
	## 调试可视化：绘制子弹碰撞体（跟随 Area2D 旋转 + 偏移）
	if not Global.debug_visuals:
		return
	## ★喷雾流（2026-11-26）：Area2D 已退出碰撞，再画那个 26x26 的小方框只会误导 ——
	## 雾在扩散、框却停在原点，看起来就是「碰撞体比粒子小」。这里改画真实判定范围：
	## 锥角两条边 + 有效射程封口 + 沿锥轴的「必中带」（spray_hit_radius）。
	if _spray_stream:
		_draw_spray_debug()
		return
	if not _area:
		return

	var shape_node: CollisionShape2D = $Area2D/CollisionShape2D
	var shape: Shape2D = shape_node.shape
	if shape is RectangleShape2D:
		var s: Vector2 = (shape as RectangleShape2D).size
		var offset: Vector2 = _area.position
		draw_set_transform(offset, _area.rotation)
		draw_rect(Rect2(-s / 2, s), Color.CYAN, false, 1.0)
		draw_set_transform(Vector2.ZERO, 0.0)


## 喷雾流的调试可视化：与 `_in_spray_cone()` 用同一组参数，所见即判定。
func _draw_spray_debug() -> void:
	var reach: float = _spray_reach if _spray_reach > 0.0 else max_range
	if reach <= 0.0:
		return
	var half: float = deg_to_rad(_spray_cone_deg * 0.5)
	var left: Vector2 = _spray_dir.rotated(-half) * reach
	var right: Vector2 = _spray_dir.rotated(half) * reach
	var cone_col := Color(1.0, 0.72, 0.2, 0.85)
	draw_line(Vector2.ZERO, left, cone_col, 1.0)
	draw_line(Vector2.ZERO, right, cone_col, 1.0)
	draw_line(left, right, cone_col, 1.0)
	if _spray_hit_radius > 0.0:
		var n: Vector2 = _spray_dir.orthogonal() * _spray_hit_radius
		var far: Vector2 = _spray_dir * reach
		var band_col := Color(0.35, 1.0, 0.6, 0.55)
		draw_line(n, far + n, band_col, 1.0)
		draw_line(-n, far - n, band_col, 1.0)


func _distance_falloff_weight(distance: float) -> float:
	var start: float = maxf(0.0, _falloff_near_distance)
	var finish: float = maxf(start + 0.001, _falloff_far_distance)
	return clampf((maxf(0.0, distance) - start) / (finish - start), 0.0, 1.0)


func get_damage_at_distance(distance: float) -> float:
	if not _distance_falloff_enabled:
		return damage
	return maxf(0.0, lerpf(_falloff_near_damage, _falloff_far_damage, _distance_falloff_weight(distance)))


func get_critical_rate_at_distance(distance: float) -> float:
	if not _distance_falloff_enabled:
		return clampf(critical_rate, 0.0, 100.0)
	return clampf(lerpf(_falloff_near_critical_rate, _falloff_far_critical_rate, _distance_falloff_weight(distance)), 0.0, 100.0)


func _roll_critical(contact_distance: float = -1.0) -> bool:
	var rate: float = get_critical_rate_at_distance(_distance_traveled if contact_distance < 0.0 else contact_distance)
	if rate <= 0.0:
		return false
	if rate >= 100.0:
		return true
	return randf() * 100.0 < rate

## 成就系统入口（**preload 常量而不是 class_name**：本项目 class_name 不进全局类缓存，
## 跨文件按名字引用会在 headless / 导出时报 Parse Error —— 见 MEMORY「class_name 不跨文件」）。
const ACHIEVEMENTS := preload("res://script/achievements.gd")
