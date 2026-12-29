class_name CharacterSwitchManager extends Node

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：角色切换 ｜ 层：玩法（Node）
## 联机：单机为主
## 职责：Q / Ctrl+1~4 切换队伍成员、维护队友站立替身、切换镜头与死亡后自动切人。
## 依赖：Players、PlayerState、camera_follow

## 角色切换管理器 — 处理 Q/Ctrl+1-4 切换、队友静态精灵、死亡切换
##
## 添加到关卡场景根节点（由 GameInit 自动创建），管理:
##   1. Q/数字键切换
##   2. 队友静态精灵的创建/更新/销毁（可选，默认关闭）
##   3. 切换时的镜头/状态迁移
##   4. 死亡后自动切换

## ★2026-10-30 用户定稿：切换角色**没有冷却**，但必须区分「按住」与「按一下」——
## 只有轻按（按下后在 TAP_MAX_SEC 内松开）才切人；按住不放不触发。
const TAP_MAX_SEC: float = 0.25

@export var teammate_scene: PackedScene = preload("res://object/teammate_standin.tscn")
## 是否在地图上显示未操控队友的站立精灵（L4D2 风格）
@export var show_teammate_standins: bool = false

var _player: CharacterBody2D = null
var _camera: Camera2D = null
var _teammate_nodes: Array[Node2D] = []  ## 队友静态精灵节点列表，索引对应 team 索引
var _team_size: int = 0

## 轻按登记：按下时只记目标，松开时再判断按住时长。
var _pending_target: int = -1
var _pending_action: StringName = &""
var _pending_since_msec: int = 0

# ═══════════════════════════════════════
# 精灵帧常量（与 player.gd 一致）
# ═══════════════════════════════════════
const FRAME_W: int = 48
const FRAME_H: int = 64
const CHARS_PER_ROW: int = 4
## 行走图文件名特殊前缀（`$` = 单角色表）解析，见 script/vx_walk_sheet.gd
const WALK := preload("res://script/vx_walk_sheet.gd")
const DIRECTIONS: int = 4
const STAND_FRAME: int = 1
const DIR_ROWS: Array[int] = [0, 1, 2, 3]


func _ready() -> void:
	add_to_group("character_switch_manager")
	_team_size = Players.seat_count()
	if _team_size <= 1:
		set_process(false)
		set_process_input(false)
		return
	## 联机 **不启用**（2026-09-26）：每个 peer 只拥有一个座位，"换人"在这里没有意义，
	## 反而会把人换绑到别人的座位上（`Players.set_active_seat` 会改写
	## `_seat_of_entity`），造成 HUD 读数 / 可用物资与真实持有错位、并在联机下冒出
	## 其它座位的替身精灵。联机沿用「死亡后自动切人」那条独立链路即可。
	if _is_online_session():
		set_process(false)
		set_process_input(false)
		print("[SwitchMgr] 联机会话 → 手动切人停用（每人一座位）")
		return
	_player = Players.get_local_entity() as CharacterBody2D
	_camera = _find_camera()
	if show_teammate_standins:
		_create_teammate_sprites()
	set_process(true)
	set_process_input(true)
	print("[SwitchMgr] 就绪 team=%d player=%s camera=%s standins=%s" % [_team_size, str(_player), str(_camera), str(show_teammate_standins)])


func _find_camera() -> Camera2D:
	var active: Camera2D = get_viewport().get_camera_2d()
	if active != null:
		return active
	if not get_tree() or not MAP_SCENE_QUERY.get_map_root(get_tree()):
		return null
	var cameras: Array[Node] = []
	_find_cameras_recursive(MAP_SCENE_QUERY.get_map_root(get_tree()), cameras)
	if cameras.size() > 0:
		return cameras[0] as Camera2D
	return null


func _find_cameras_recursive(node: Node, out_arr: Array) -> void:
	if node is Camera2D:
		out_arr.append(node)
	for child: Node in node.get_children():
		_find_cameras_recursive(child, out_arr)


# ═══════════════════════════════════════
# 队友静态精灵
# ═══════════════════════════════════════

func _create_teammate_sprites() -> void:
	if not show_teammate_standins:
		return
	var tree := get_tree()
	if not tree or not MAP_SCENE_QUERY.get_map_root(tree):
		return
	var decor: Node = MAP_SCENE_QUERY.get_map_root(tree).find_child("DecorLayer", true, false)
	for i: int in range(_team_size):
		if i == Players.active_seat_index:
			_teammate_nodes.append(null)
			continue
		var standin: Node2D = _create_standin_node(i, decor if decor else MAP_SCENE_QUERY.get_map_root(tree))
		_teammate_nodes.append(standin)


func _create_standin_node(index: int, parent: Node) -> Node2D:
	var standin: Node2D = teammate_scene.instantiate()
	standin.name = "TeammateStandin_%d" % index
	standin.z_index = 1
	var st: PlayerState = Players.get_seat(index)
	# 位置同步到当前玩家位置（避免 Vector2.ZERO 导致出现在地图原点）
	var pos: Vector2 = st.position if st else Vector2.ZERO
	if pos == Vector2.ZERO and _player:
		pos = _player.global_position
		if st:
			st.position = pos
	standin.position = pos
	_apply_standin_appearance(standin, st)
	parent.add_child(standin)
	return standin


func _get_default_spawn_pos() -> Vector2:
	if _player:
		return _player.global_position
	var tree := get_tree()
	if tree and MAP_SCENE_QUERY.get_map_root(tree):
		var spawn: Node = MAP_SCENE_QUERY.get_map_root(tree).find_child("PlayerSpawn", true, false)
		if spawn and spawn is Node2D:
			return (spawn as Node2D).position
	return Vector2(160, 160)


func _apply_standin_appearance(standin: Node2D, st: PlayerState) -> void:
	if not st:
		return
	var cd: CharacterData = st.character
	if not cd or not cd.walk_texture:
		return
	var sprite: Sprite2D = standin.get_node_or_null("Sprite2D")
	if not sprite:
		return
	## ★2026-11-03 用户实测「角色死亡后看起来还活着」：死亡队员留下的站立精灵
	## 此前一律用 `walk_texture` 的站立帧 —— HP=0 的队友站着像没事人，玩家分不清谁死了。
	## 现在死亡席位改用 `death_texture` + 死亡帧（未配死亡图的角色回退行走图）。
	var dead: bool = st.current_hp <= 0.0
	var tex: Texture2D = cd.death_texture if dead and cd.death_texture else cd.walk_texture
	sprite.texture = NormalMaps.canvas(tex)
	sprite.region_enabled = true
	var facing: int = st.facing
	var char_idx: int = cd.death_char_index if dead else cd.walk_char_index
	## 文件名带 `$` 前缀时按单角色表取帧（帧尺寸 = 图/3×4），见 vx_walk_sheet.gd
	sprite.region_rect = WALK.region_rect(tex, char_idx, DIR_ROWS[facing], STAND_FRAME)
	## 尸体压暗一档，和活着的队友一眼区分（死亡席位才加）。
	sprite.modulate = Color(1.0, 0.72, 0.72, 0.9) if dead else Color.WHITE


func _remove_teammate_standin(index: int) -> void:
	if not show_teammate_standins:
		return
	if index < 0 or index >= _teammate_nodes.size():
		return
	var standin: Node2D = _teammate_nodes[index]
	if standin and is_instance_valid(standin):
		standin.queue_free()
	_teammate_nodes[index] = null


func _update_standin_from_player(old_index: int) -> void:
	if not show_teammate_standins:
		return
	if old_index < 0 or old_index >= _teammate_nodes.size():
		return
	var standin: Node2D = _teammate_nodes[old_index]
	if not standin or not is_instance_valid(standin):
		_create_standin_for_index(old_index)
		return
	if _player:
		standin.position = _player.global_position
	_apply_standin_appearance(standin, Players.get_seat(old_index))


func _create_standin_for_index(index: int) -> void:
	if not show_teammate_standins:
		return
	if index < 0 or index >= _team_size:
		return
	if index == Players.active_seat_index:
		return
	while _teammate_nodes.size() <= index:
		_teammate_nodes.append(null)
	if _teammate_nodes[index] and is_instance_valid(_teammate_nodes[index]):
		return
	var tree := get_tree()
	if not tree or not MAP_SCENE_QUERY.get_map_root(tree):
		return
	var decor: Node = MAP_SCENE_QUERY.get_map_root(tree).find_child("DecorLayer", true, false)
	var parent: Node = decor if decor else MAP_SCENE_QUERY.get_map_root(tree)
	var standin: Node2D = _create_standin_node(index, parent)
	_teammate_nodes[index] = standin


# ═══════════════════════════════════════
# 输入处理
# ═══════════════════════════════════════

func _input(event: InputEvent) -> void:
	if _team_size <= 1 or _is_key_echo(event):
		return

	var target_index: int = -1
	var action: StringName = &""

	if event.is_action_pressed("切换角色键"):
		target_index = _find_next_living_member()
		action = &"切换角色键"
	else:
		## 「选择队员1/2/3键」的动作本身就绑在**裸数字 1/2/3** 上，与
		## 主武器键(1) / 副武器键(2) / 治疗品键(3) **完全撞车**（2026-09-26 用户实测
		## 「急救喷雾按3用不了」）。操作说明.txt 第 44 行写的口径是 **Ctrl+1/2/3**，
		## 因此这里必须显式要求 Ctrl —— 否则按 1/2/3 会同时切人 + 举武器/用喷雾，
		## 在联机下更会把人换绑到**别人的座位**，后续 HUD 读数与真实持有完全对不上。
		if not _ctrl_held(event):
			return
		for i: int in range(_team_size):
			var act := StringName("选择队员%d键" % (i + 1))
			if event.is_action_pressed(act):
				target_index = i
				action = act
				break
	if target_index < 0 or target_index >= _team_size or action == &"":
		return

	## ★只登记，不立刻切：等松开时再判断是「轻按」还是「按住」。
	_pending_target = target_index
	_pending_action = action
	_pending_since_msec = Time.get_ticks_msec()


## 轻按判定：按下后在 TAP_MAX_SEC 内松开才切人；按住超过阈值则取消本次。
## 没有冷却 —— 连续轻按可以连续切人（每次仍要完整按一下）。
func _process(_delta: float) -> void:
	if _pending_target < 0:
		return
	var held_ms: int = Time.get_ticks_msec() - _pending_since_msec
	if Input.is_action_pressed(_pending_action):
		if held_ms > int(TAP_MAX_SEC * 1000.0):
			_pending_target = -1
			_pending_action = &""
		return
	var target: int = _pending_target
	_pending_target = -1
	_pending_action = &""
	if held_ms <= int(TAP_MAX_SEC * 1000.0):
		_try_switch(target)


## 切人前的统一闸门：目标存活、Heat 中不可、**SA 技能使用中不可**。
## SA（静香蹲下 / 大雄感覚向上）的计时与无敌挂在当前玩家实体上，
## 换座位后旧实体被冻结，SA 无法正常结束 —— 必须在切换入口直接拦住。
func _try_switch(target_index: int) -> void:
	if target_index < 0 or target_index >= _team_size:
		return
	if target_index == Players.active_seat_index:
		return
	var target_state: PlayerState = Players.get_seat(target_index)
	if not target_state or not target_state.is_alive():
		return
	var player: Node = Players.get_local_entity()
	# Heat 中切人不可（原作 system.html ◆ヒート：「キャラチェンジ不可」）。
	# 只挡手动切换 —— 死亡自动切换（switch_after_death）不走这里，Heat 角色死亡照常切人。
	if player and "is_heat_active" in player and player.is_heat_active():
		print("[状态] Heat 中切人不可！")
		return
	# 燃烧中切人不可（2026-12-29 用户）：燃烧计时挂在玩家实体上，切人会让新角色继承 buff；
	# 同样只挡手动切换，燃烧致死时由 _die() 先清掉燃烧再自动切人。
	if player and "is_burning" in player and player.is_burning():
		print("[状态] 燃烧中，不能切换角色！")
		return
	if not _is_online_session() and player and player.current_character and player.current_character.lock_solo_switch:
		return
	if player and player.has_method("is_sa_active") and bool(player.call("is_sa_active")):
		print("[状态] SA 技能使用中，不能切换角色！")
		return
	_do_switch(target_index)


func _is_key_echo(event: InputEvent) -> bool:
	var key := event as InputEventKey
	return key != null and key.echo


## 输入事件是否按住 Ctrl（「选择队员」动作的限定修饰键，见 _input 注释）。
func _ctrl_held(event: InputEvent) -> bool:
	var key := event as InputEventKey
	if key != null:
		return key.ctrl_pressed
	var mouse := event as InputEventMouseButton
	if mouse != null:
		return mouse.ctrl_pressed
	return false


func _is_online_session() -> bool:
	var net: Node = get_node_or_null("/root/Net")
	return net != null and net.has_method("is_online_session") and bool(net.is_online_session())


func _find_next_living_member() -> int:
	return Players.next_living_seat(Players.active_seat_index)


# ═══════════════════════════════════════
# 切换逻辑
# ═══════════════════════════════════════

func _do_switch(target_index: int) -> void:
	if not _player:
		_player = Players.get_local_entity() as CharacterBody2D
	if not _player:
		return

	var old_index: int = Players.active_seat_index

	# 1. 把玩家节点上的位姿写回当前座位
	_save_current_player_state()

	# 2. 更新当前队员的站立精灵 / 位置
	_update_standin_from_player(old_index)

	# 3. 换绑到目标座位（不再逐字段拷贝 —— 座位本身就是那份状态）
	Players.set_active_seat(target_index)

	# 4. 销毁目标队员的站立精灵（他变成了 Player）
	_remove_teammate_standin(target_index)

	# 5. 为刚才操控的队员创建站立精灵
	_create_standin_for_index(old_index)

	# 6. 重置状态机为 Idle（防止切换时卡在攻击/武器状态）
	_reset_player_state_machine()

	# 7. 刷新玩家外观和状态
	_player.refresh_after_switch()

	# 8. 保持当前玩家位置（切换角色直接替换，不传送）
	# 同时更新目标座位的位置为当前位置（保证数据一致）
	var target_state: PlayerState = Players.get_seat(target_index)
	if target_state:
		target_state.position = _player.global_position

	# 9. 镜头不瞬切：切换角色不改玩家位置（设计上不传送），相机继续阻尼跟随即可。
	#    旧实现调 teleport_to_player()，玩家移动时会把阻尼滞后的相机瞬拉到玩家位置，
	#    造成可见跳变（小地图下还会与 limit 居中钳制冲突）。仅当未来切换改为传送玩家时才需恢复瞬切。
	print("[SwitchMgr] 切换 %d→%d pos=%s" % [old_index, target_index, str(_player.global_position)])


func _save_current_player_state() -> void:
	if not _player:
		return
	var st: PlayerState = Players.get_active_state()
	st.facing = _player.facing
	st.position = _player.global_position


func _reset_player_state_machine() -> void:
	if not _player:
		return
	var sm: Node = _player.get_node_or_null("StateMachine")
	if not sm:
		return
	if sm.current_state:
		sm.current_state.exit()
	# 尝试切换到 Idle 状态
	var idle: State = null
	if sm.get("states") is Dictionary:
		idle = sm.states.get("Idle")
	else:
		idle = sm.get_node_or_null("Idle")
	if idle:
		sm.current_state = idle
		idle.enter()


# ═══════════════════════════════════════
# 死亡切换
# ═══════════════════════════════════════

## 死亡后自动切换到下一存活队员。返回 true 表示切换成功。
func switch_after_death() -> bool:
	var next_idx: int = _find_next_living_member()
	if next_idx < 0:
		return false

	var old_index: int = Players.active_seat_index

	# 保存死亡队员位置
	_save_current_player_state()
	# 更新站立精灵（当前队员已死到此位置）
	_update_standin_from_player(old_index)

	Players.set_active_seat(next_idx)

	_remove_teammate_standin(next_idx)
	_create_standin_for_index(old_index)

	if not _player:
		_player = Players.get_local_entity() as CharacterBody2D
	if not _player:
		return false

	# 恢复玩家（清死亡状态）
	_player._is_dying = false
	_player._death_phase = 0
	_player._switch_on_death_attempted = false

	# 恢复状态机
	_reset_player_state_machine()
	var sm: Node = _player.get_node_or_null("StateMachine")
	if sm:
		sm.set_process(true)
		sm.set_physics_process(true)

	# 恢复碰撞
	var cs: CollisionShape2D = _player.get_node_or_null("CollisionShape2D")
	if cs:
		cs.set_deferred("disabled", false)
	if _player.hurt_area:
		_player.hurt_area.set_deferred("monitoring", true)
		_player.hurt_area.set_deferred("monitorable", true)

	# 恢复动画 timer
	if _player.animation_timer:
		_player.animation_timer.start()

	# 刷新外观 & 镜头
	_player.refresh_after_switch()
	# 保持当前玩家位置（死亡切换不传送）
	var next_state: PlayerState = Players.get_seat(next_idx)
	if next_state:
		next_state.position = _player.global_position
	_player._moving = false
	_player.velocity = Vector2.ZERO
	_player.queue_redraw()

	## ★死亡反馈（2026-11-03 用户：「看不出谁死了，像没死一样」）——
	## 在倒下的位置弹一条「XX 倒下了！」，配合尸体精灵，让换人这件事有明确交代。
	var dead_state: PlayerState = Players.get_seat(old_index)
	var dead_name: String = "队员"
	if dead_state and dead_state.character:
		dead_name = dead_state.character.character_name
	var scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree()) if get_tree() else null
	if scene:
		var banner: DamageNumber = DamageNumber.spawn(
			_player.global_position + Vector2(0, -8), 0.0, scene, 3,
			Color(1.0, 0.45, 0.4), "%s 倒下了！" % dead_name)
		if banner:
			banner.duration = 1.6
			banner.rise_distance = 26.0
			banner.font_size = 24

	# 镜头不瞬切（同 _do_switch）：死亡切换保持玩家位置不变，相机继续阻尼跟随。
	print("[SwitchMgr] 死亡切换 %d→%d" % [old_index, next_idx])
	return true
