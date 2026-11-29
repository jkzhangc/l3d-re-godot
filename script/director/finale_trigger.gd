@tool
class_name FinaleTrigger extends Node2D

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：关卡流程 ｜ 层：玩法（Node2D，关卡作者标记）
## 联机：Host权威校验条件/距离 → 各端演出 → 全员完成屏障 → Host提交标准ED，不依赖防守机器。
## 职责：独立摆放的「触发最终 ED」节点：VX 行走图 + 靠近提示 + 确定键。
##       触发后交给场景里的 HoldoutMachine 走它那条 ED 路径
##       （`start_finale_ending()` → 黑屏 → 角色结局 → 总结 → 名单）。
## 依赖：HoldoutMachine.start_finale_ending、CampaignEnding（没有机器时的本机兜底）、
##       Global（字体 / 文字阴影 / 音效）、Players 查询

## 【为什么要独立节点】
## 机器自带「打完再交互进 ED」，但那要求玩家回到机器旁边。想做成
## 「走到列车门口 / 铁门边按确定键 → 结局」就需要一个能摆在任意位置的触发物 ——
## 就是本节点。它自己不管 ED 编排（那份逻辑只有一份，在 CampaignEnding 里）。

## 【怎么用】
##   ① 实例化 `object/finale_trigger.tscn` 摆到目标位置；
##   ② 拖入行走图、选角色格 / 朝向；
##   ③ `machine_path` 留空 = 自动用**场景里最近的** HoldoutMachine（推荐）；
##      场景没有机器时仍可单人/多人撤离：Host提交后各端接标准CampaignEnding。
##   ④ 需要挡路就保留「碰撞」组的 default（32×32 实体层 33，与医疗箱同款）。

const FRAME_W: int = 48
const FRAME_H: int = 64
const CHARS_PER_ROW: int = 4
const DIRECTIONS: int = 4
## 行走图文件名特殊前缀（`$` = 单角色表）解析，见 script/vx_walk_sheet.gd
const WALK := preload("res://script/vx_walk_sheet.gd")
## 提示文字统一渲染层（不被角色/图块遮挡、不吃夜图暗度），见 script/ui/hint_text_layer.gd
const HINT_LAYER := preload("res://script/ui/hint_text_layer.gd")

## 与医疗箱 / 存档点 / 传送点同款：图块层 + 第 6 层「子弹阻挡」。
const COLLISION_NODE: String = "Collision"
const COLLISION_SHAPE_NODE: String = "Shape"
const COLLISION_LAYER: int = 33

const CAMPAIGN_ENDING := preload("res://script/director/campaign_ending.gd")
## 撤离前的「存活玩家到齐」判定（与 HoldoutMachine 共用）
const EVAC_GATE := preload("res://script/director/evac_gate.gd")

@export_group("外观（VX 行走图）")
@export var walk_texture: Texture2D:
	set(v):
		walk_texture = v
		_refresh_sprite()
@export_range(0, 7, 1) var walk_char_index: int = 0:
	set(v):
		walk_char_index = v
		_refresh_sprite()
@export_range(0, 3, 1) var walk_direction: int = 0:
	set(v):
		walk_direction = v
		_refresh_sprite()
@export var sprite_offset: Vector2 = Vector2.ZERO

@export_group("踏步动画")
@export var step_frames: Array[int] = [1, 0, 1, 2]
@export var step_duration: float = 0.25
@export var animated: bool = true

## 朝向动画（与其他行走图物件同款）：循环的是朝向，与踏步**各自独立计时**。默认关。
@export_group("朝向动画")
@export var facing_frames: Array[int] = [0]
@export_range(0.02, 5.0, 0.01) var facing_duration: float = 0.25
@export var facing_animated: bool = false

@export_group("交互")
## 靠近时显示的提示文字（同传送点：只显示这行，不拼按键）。
@export var interact_label: String = "进入结局"
@export_range(8.0, 512.0, 1.0) var interact_range: float = 56.0
## 只能触发一次（ED 一旦开演就不会再回来）。
@export var one_shot: bool = true

@export_group("结局")
## 目标防守机器；留空 = 自动取场景里**最近**的 HoldoutMachine（它持有 ED 音效 / 淡出时长 /
## 联机广播通道）。找不到机器时走本机兜底，见 `_start_local_ending`。
@export var machine_path: NodePath
## 本机兜底时用的黑屏淡出时长（有机器时以机器上的 `ending_fade_seconds` 为准）。
@export_range(0.5, 6.0, 0.1) var ending_fade_seconds: float = 1.5
## 本机兜底时播放的音效（有机器时以机器上的 `ending_sound` 为准）。
@export var ending_sound: AudioStream

@export_group("自定义撤离条件")
## 指定容器全部装满后才可撤离；相对本节点或源地图根。空数组 = 不要求油桶。
@export var required_oil_containers: Array[NodePath] = []
## 所有任务标记均为true才可撤离；空数组 = 不要求标记。
@export var required_flags: Array[String] = []
## 可选自定义条件节点，须实现 can_evacuate() -> bool；找不到/接口不符时拒绝撤离。
@export var condition_node_path: NodePath
## 条件尚未满足时的提示；满足后直接复用 interact_label。
@export var unavailable_label: String = "暂时无法撤离"

@export_group("撤离前演出")
## 自定义剧情编辑器里的key。空 = 不演出，按原流程直接进入ED。
@export var presentation_story_key: String = ""
## 演出上下文节点（相对本触发器）；空 = 本触发器，剧情步骤里的self表示该节点。
@export var presentation_target_path: NodePath

@export_group("撤离条件（联机）")
## 联机时要求**所有存活玩家**都在 `gather_radius` 内才能起 ED（单机不检查）。
## 2026-11-21 用户确认：倒地/死亡玩家不阻塞，只要求存活的到齐。
@export var require_all_alive_near: bool = true
@export_range(8.0, 512.0, 1.0) var gather_radius: float = 96.0

@export_group("碰撞")
## 是否生成实体碰撞盒（默认开：列车门 / 铁门这类东西不该能穿过去）。
@export var collision_enabled: bool = true
@export var collision_size: Vector2 = Vector2(32, 32)
@export var collision_offset: Vector2 = Vector2.ZERO

var _sprite: Sprite2D = null
var _label: Label = null
var _step_index: int = 0
var _step_timer: float = 0.0
var _facing_index: int = 0
var _facing_timer: float = 0.0
var _can_trigger: bool = false
var _triggered: bool = false
var _request_pending: bool = false
var _request_msec: int = 0
var _presentation_token: int = 0
var _presentation_done: bool = false
var _ending_started: bool = false
var _presentation_lock: bool = false
var _presentation_enemy_freeze: bool = false
var _playback: Node
signal presentation_started(token: int)
signal presentation_completed(token: int)
## 撤离到齐状态（每帧刷新；单机恒 ready）
var _evac_near: int = 0
var _evac_total: int = 0
var _evac_ready: bool = true


func _ready() -> void:
	if step_frames.is_empty():
		step_frames = [1]
	_ensure_children()
	_ensure_collision()
	_refresh_sprite()
	_step_timer = step_duration
	_facing_timer = facing_duration
	if Engine.is_editor_hint():
		return
	add_to_group("finale_trigger")


func _process(delta: float) -> void:
	if animated and step_frames.size() > 1:
		_step_timer -= delta
		if _step_timer <= 0.0:
			_step_timer += maxf(step_duration, 0.02)
			_step_index = (_step_index + 1) % step_frames.size()
			_refresh_sprite()
	# 朝向动画（与踏步**各自独立计时**）
	if facing_animated and facing_frames.size() > 1:
		_facing_timer -= delta
		if _facing_timer <= 0.0:
			_facing_timer += maxf(facing_duration, 0.02)
			_facing_index = (_facing_index + 1) % facing_frames.size()
			_refresh_sprite()
	if Engine.is_editor_hint():
		return  ## 编辑器里只播动画，不碰 Players / 交互
	_check_player_proximity()
	_refresh_evac_state()
	_update_label()


func _unhandled_input(event: InputEvent) -> void:
	if Engine.is_editor_hint() or _triggered or Global.actions_locked or get_tree().paused:
		return
	## 隐藏时不能互动（2026-10-28 用户实测：被隐藏的触发器仍能按确定键起 ED）。
	if not is_visible_in_tree() or not _can_trigger:
		return
	if event.is_action_pressed("确定键"):
		## 与传送点 / 安全门一致：UI 先消费按键，不会隔着菜单误触发。
		get_viewport().set_input_as_handled()
		if not _evac_ready:
			return   ## 联机还有存活队友没到 → 提示已显示，按键不生效
		trigger()


# ═══════════════════════════════════════
# 触发
# ═══════════════════════════════════════

## 手动 / 交互同一入口。联机只提交节点键，Host重查条件、距离和存活状态。
func trigger() -> void:
	if _triggered or _ending_started or Global.actions_locked:
		return
	if _request_pending and Time.get_ticks_msec() - _request_msec < 1000:
		return
	if not can_evacuate():
		return
	if _is_online_session():
		var world: Node = _network_world()
		if world == null or not world.has_method("request_finale_trigger"):
			return
		_request_pending = true
		_request_msec = Time.get_ticks_msec()
		world.call("request_finale_trigger", _network_path())
		return
	begin_synced_presentation(1)


func reset_network_request() -> void:
	_request_pending = false


## Host权威与本地提示共用条件。指定坏路径必须拒绝，不能静默放行。
func can_evacuate() -> bool:
	_refresh_evac_state()
	return is_visible_in_tree() and _custom_conditions_met() and _evac_ready


func _custom_conditions_met() -> bool:
	for path: NodePath in required_oil_containers:
		var container: Node = _resolve_condition_node(path)
		if container == null or not container.is_in_group("oil_barrel_container") or not container.has_method("is_full") or not bool(container.call("is_full")):
			return false
	for flag: String in required_flags:
		if flag.is_empty() or not Global.has_quest_flag(flag):
			return false
	if not condition_node_path.is_empty():
		var node: Node = _resolve_condition_node(condition_node_path)
		if node == null or node == self or not node.has_method("can_evacuate") or not bool(node.call("can_evacuate")):
			return false
	return true


func _resolve_condition_node(path: NodePath) -> Node:
	if path.is_empty() or path.is_absolute():
		return null
	var root: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	var candidate: Node = get_node_or_null(path)
	if candidate == null and root != null:
		candidate = root.get_node_or_null(path)
	if root == null or candidate == null:
		return null
	return candidate if root == candidate or root.is_ancestor_of(candidate) else null


func get_presentation_story_key() -> String:
	return presentation_story_key


## 各端收到同一token后按本地数据执行；不接受客户端传资源或任意步骤。
func begin_synced_presentation(token: int) -> void:
	if token <= 0 or _ending_started or (_triggered and token <= _presentation_token):
		return
	_presentation_token = token
	_presentation_done = false
	_request_pending = false
	_triggered = true
	_hide_label()
	if not _presentation_lock:
		_presentation_lock = true
		Global.lock_movement()
		Global.lock_actions()
	if not _is_online_session():
		for player: Node2D in Players.all_entities():
			player.set_meta("finale_cinematic", true)
	## 撤离演出是全员事务：单/多人均冻结敌人，持有到取消或离开地图。
	if not _presentation_enemy_freeze:
		_presentation_enemy_freeze = true
		Global.freeze_enemies()
	presentation_started.emit(token)
	if presentation_story_key.is_empty():
		_on_presentation_finished(true)
		return
	var story_data: Script = load("res://script/story/story_script_data.gd") as Script
	if not bool(story_data.call("has_script", presentation_story_key)):
		_on_presentation_finished(false)
		return
	var context: Node = self if presentation_target_path.is_empty() else _resolve_condition_node(presentation_target_path)
	if context == null:
		_on_presentation_finished(false)
		return
	var playback_script: Script = load("res://script/story/story_playback.gd") as Script
	_playback = playback_script.new()
	add_child(_playback)
	_playback.connect("finished", _on_presentation_finished, CONNECT_ONE_SHOT)
	var state: PlayerState = Players.get_active_state()
	var cname: String = state.character.character_name if state != null and state.character != null else ""
	_playback.call("play_key", presentation_story_key, cname, context)


func _on_presentation_finished(success: bool) -> void:
	if not success:
		push_warning("[FinaleTrigger] 撤离演出配置失败：" + presentation_story_key)
		if _is_online_session():
			var world: Node = _network_world()
			if world != null:
				world.call("finale_presentation_failed", _network_path(), _presentation_token)
		else:
			cancel_synced_presentation(_presentation_token)
		return
	_presentation_done = true
	presentation_completed.emit(_presentation_token)
	if _is_online_session():
		var world: Node = _network_world()
		if world != null:
			world.call("finale_presentation_finished", _network_path(), _presentation_token)
	else:
		finish_synced_presentation(_presentation_token)


## 只有Host广播commit后才进入原有ED；本端播完不提前跳过其他玩家。
func finish_synced_presentation(token: int) -> void:
	if _ending_started or token != _presentation_token:
		return
	_ending_started = true
	## 中途加入者可能在start后立即收到已提交的commit；终止尚未播完的本地步骤，
	## 释放动作锁但保留色调节点直至切图，不能让计时器在ED背后继续改世界。
	if is_instance_valid(_playback):
		if _playback.is_connected("finished", _on_presentation_finished):
			_playback.disconnect("finished", _on_presentation_finished)
		_playback.call("cancel")
	var machine: Node = _resolve_machine()
	if _is_online_session():
		if machine != null and machine.has_method("apply_remote_ending"):
			machine.call("apply_remote_ending", ending_fade_seconds)
		else:
			_start_local_ending(true)
	elif machine != null and machine.has_method("start_finale_ending"):
		machine.call("start_finale_ending", global_position, gather_radius)
	else:
		_start_local_ending()
	_release_presentation_lock()


func _release_presentation_lock() -> void:
	if _presentation_lock:
		_presentation_lock = false
		Global.unlock_actions()
		Global.unlock_movement()


func _exit_tree() -> void:
	_release_presentation_lock()
	_release_enemy_freeze()


func _release_enemy_freeze() -> void:
	if _presentation_enemy_freeze:
		_presentation_enemy_freeze = false
		Global.unfreeze_enemies()


func cancel_synced_presentation(token: int) -> void:
	if token != _presentation_token or _ending_started:
		return
	if is_instance_valid(_playback):
		if _playback.is_connected("finished", _on_presentation_finished):
			_playback.disconnect("finished", _on_presentation_finished)
		_playback.call("cancel")
		_playback.queue_free()
	_playback = null
	_release_presentation_lock()
	_release_enemy_freeze()
	if not _is_online_session():
		for player: Node2D in Players.all_entities():
			player.remove_meta("finale_cinematic")
	_triggered = false
	_request_pending = false
	_presentation_token = 0
	_presentation_done = false


func _network_world() -> Node:
	var root: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	return root.find_child("NetworkWorld", true, false) if root != null else null


func _network_path() -> NodePath:
	var root: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	return root.get_path_to(self) if root != null else NodePath()


## 剧情 direction 步骤入口（实际渲染由既有VX帧解析负责）。
func set_story_direction(value: int) -> void:
	walk_direction = clampi(value, 0, 3)
	facing_animated = false
	_refresh_sprite()


## 目标机器：`machine_path` 优先（相对本节点 → 相对场景根）；留空则取场景里**最近**的一台。
## 运行时解析（不缓存）：机器的 `_ready` 才加入 `holdout_machine` 组，节点顺序不保证。
func _resolve_machine() -> Node:
	var tree: SceneTree = get_tree()
	if tree == null:
		return null
	if not machine_path.is_empty():
		var direct: Node = get_node_or_null(machine_path)
		if direct != null:
			return direct
		if MAP_SCENE_QUERY.get_map_root(tree) != null:
			return MAP_SCENE_QUERY.get_map_root(tree).get_node_or_null(machine_path)
		return null
	var best: Node = null
	var best_dist: float = INF
	for node: Node in tree.get_nodes_in_group("holdout_machine"):
		if not (node is Node2D) or not is_instance_valid(node):
			continue
		var dist: float = global_position.distance_squared_to((node as Node2D).global_position)
		if dist < best_dist:
			best_dist = dist
			best = node
	return best


## 场景里没有防守机器时的**本机兜底**：直接起一段本地 ED。
## 联机仅在收到Host提交后调用（host_authorized=true），禁止任意本地提前进ED。
func _start_local_ending(host_authorized: bool = false) -> void:
	var tree: SceneTree = get_tree()
	if tree == null:
		return
	if _is_online_session() and not host_authorized:
		print("[FinaleTrigger] 未经Host提交，不允许本机直接起ED")
		_triggered = false
		return
	## 单一所有者不变量（与 HoldoutMachine._begin_ending 同款）：先收掉残留的 ED 所有者。
	for node: Node in tree.root.get_children():
		if node.has_method("stop_ending_music"):
			node.call("stop_ending_music")
	if ending_sound != null:
		Global.play_sfx_managed(ending_sound, MAP_SCENE_QUERY.get_map_root(tree))
	var ending: Node = CAMPAIGN_ENDING.new()
	ending.set("fade_seconds", ending_fade_seconds)
	tree.root.add_child(ending)
	ending.call("start")
	print("[FinaleTrigger] 进入标准CampaignEnding（Host提交=%s）" % host_authorized)


# ═══════════════════════════════════════
# 子节点
# ═══════════════════════════════════════

func _ensure_children() -> void:
	var s: Sprite2D = get_node_or_null("Sprite2D") as Sprite2D
	if s == null:
		s = Sprite2D.new()
		s.name = "Sprite2D"
		s.centered = true
		add_child(s)
	_sprite = s

	var label: Label = _label
	if label == null or not is_instance_valid(label):
		label = get_node_or_null("HintLabel") as Label
	if label == null:
		label = Label.new()
		label.name = "HintLabel"
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		label.position = Vector2(-90, -56)
		label.size = Vector2(180, 24)
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		label.hide()
		add_child(label)
	_label = label
	## 字体 / 阴影**无条件套**（预置节点同样要吃到全局样式，项目踩过坑）。
	var g: Node = get_node_or_null("/root/Global")
	if g:
		if g.has_method("apply_hint_font"):
			g.apply_hint_font(_label, 12)
		if g.has_method("apply_text_shadow"):
			g.apply_text_shadow(_label)
	## ★提示文字层（2026-10-28）：搬到提示层（layer=89；不被角色/图块遮挡、不吃夜图暗度）。
	HINT_LAYER.attach(_label)


## 实体碰撞（与医疗箱 / 存档点 / HintMarker 同款）。幂等：预置节点只改参数不重建。
func _ensure_collision() -> void:
	var body: StaticBody2D = get_node_or_null(COLLISION_NODE) as StaticBody2D
	if body == null:
		body = StaticBody2D.new()
		body.name = COLLISION_NODE
		add_child(body)
	var active: bool = collision_enabled and is_visible_in_tree()
	body.collision_layer = COLLISION_LAYER if active else 0
	body.collision_mask = 0

	var shape_node: CollisionShape2D = body.get_node_or_null(COLLISION_SHAPE_NODE) as CollisionShape2D
	if shape_node == null:
		shape_node = CollisionShape2D.new()
		shape_node.name = COLLISION_SHAPE_NODE
		body.add_child(shape_node)
	var rect: RectangleShape2D = shape_node.shape as RectangleShape2D
	if rect == null:
		rect = RectangleShape2D.new()
		shape_node.shape = rect
	rect.size = Vector2(maxf(collision_size.x, 1.0), maxf(collision_size.y, 1.0))
	shape_node.position = collision_offset


# ═══════════════════════════════════════
# 精灵 / 提示
# ═══════════════════════════════════════

func _refresh_sprite() -> void:
	var s: Sprite2D = get_node_or_null("Sprite2D") as Sprite2D
	if s == null:
		return
	s.texture = walk_texture
	s.position = sprite_offset
	s.visible = walk_texture != null
	if walk_texture == null:
		s.region_enabled = false
		return
	s.region_enabled = true
	var frame: int = clampi(step_frames[_step_index], 0, 2) if _step_index < step_frames.size() else 0
	## 文件名带 `$` 前缀时按单角色表取帧（帧尺寸 = 图/3×4），见 vx_walk_sheet.gd
	s.region_rect = WALK.region_rect(walk_texture, walk_char_index, _current_facing(), frame)


## 当前应显示的朝向：朝向动画开着取序列里的值，否则用 walk_direction。
func _current_facing() -> int:
	if not facing_animated or facing_frames.is_empty():
		return clampi(walk_direction, 0, 3)
	return clampi(facing_frames[_facing_index % facing_frames.size()], 0, 3)


func _check_player_proximity() -> void:
	## ★隐藏（含父链隐藏）时一律不可触发（2026-10-28 用户实测「隐藏的 FinaleTrigger 还能互动」）。
	## 旧实现只算距离，`visible=false` 的节点照样 `_can_trigger=true`，按确定键就起 ED。
	if not is_visible_in_tree():
		_can_trigger = false
		return
	var player: Node2D = _local_player()
	if player == null or not is_instance_valid(player):
		_can_trigger = false
		return
	_can_trigger = global_position.distance_to(player.global_position) <= interact_range


## 联机只看**本机操控的实体**（与医疗箱 / HintMarker 同口径）。
func _local_player() -> Node2D:
	var net: Node = get_node_or_null("/root/Net")
	if net != null and net.has_method("is_online_session") and bool(net.is_online_session()):
		return Players.get_local_entity()
	return Players.nearest_entity_to(global_position)


## 联机撤离条件：只统计**存活**玩家；单机 / 关掉开关 → 恒 ready。
func _refresh_evac_state() -> void:
	if not _is_online_session() or not require_all_alive_near:
		_evac_near = 1
		_evac_total = 1
		_evac_ready = true
		return
	var c: Dictionary = EVAC_GATE.counts(global_position, gather_radius)
	_evac_near = int(c["near"])
	_evac_total = int(c["total"])
	_evac_ready = _evac_total > 0 and _evac_near >= _evac_total


func _update_label() -> void:
	if _label == null:
		return
	var show: bool = _can_trigger and not _triggered and is_visible_in_tree() and not Global.actions_locked
	_label.visible = show
	if not show:
		return
	if not _custom_conditions_met():
		_label.text = unavailable_label
	elif _evac_ready:
		_label.text = interact_label
	else:
		_label.text = "%s（等待队友 %d/%d）" % [interact_label, _evac_near, _evac_total]


func _hide_label() -> void:
	if _label != null:
		_label.hide()


func _is_online_session() -> bool:
	var net: Node = get_node_or_null("/root/Net")
	return net != null and net.has_method("is_online_session") and bool(net.is_online_session())
