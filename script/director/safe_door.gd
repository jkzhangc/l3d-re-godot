@tool
class_name SafeDoor extends Node2D

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：关卡流程 ｜ 层：玩法（Node2D）
## 联机：Host 统计全员 ready 后统一切图
## 职责：安全门：靠近按确定键进入目标安全屋；联机需所有已连接玩家都在门附近并确认后统一切图。
## 依赖：NetworkWorld、Global（pending arrival）、关卡场景路径

## 安全门交互：单机直接切图；联机提交 ready 后由 NetworkWorld 统计全员并统一切图。
## 安全门实体：使用 VX Ace 行走图显示，玩家靠近并按“确定键”后进入目标安全屋。
## 联机时由 NetworkWorld 验证所有已连接玩家都在同一扇门附近；任一到门玩家确认后统一切图。

const FRAME_W: int = 48
const FRAME_H: int = 64
const CHARS_PER_ROW: int = 4
const DIRECTIONS: int = 4
## 行走图文件名特殊前缀（`$` = 单角色表）解析，见 script/vx_walk_sheet.gd
const WALK := preload("res://script/vx_walk_sheet.gd")
## 提示文字统一渲染层（不被角色/图块遮挡、不吃夜图暗度），见 script/ui/hint_text_layer.gd
const HINT_LAYER := preload("res://script/ui/hint_text_layer.gd")

@export_file("*.tscn") var target_scene: String = ""
## walk_* 三个导出带 setter：Inspector 里改贴图/索引/朝向即时刷预览，无需重开场景
## （同 GradientLabel font_path_override 的 2026-09-14 修法；加载期 sprite 未建时刷新自动早退）。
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

@export_group("踏步动画")
@export var step_frames: Array[int] = [1]
@export_range(0.02, 5.0, 0.01) var step_duration: float = 0.25
@export var animated: bool = false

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

@export_group("交互")
@export var interact_label: String = "进入安全屋"
@export_range(8.0, 512.0, 1.0) var interact_range: float = 56.0

@export_group("音效")
## 触发传送时立刻播放（开门）。播放器挂在 Global 上，切场景不会截断。
@export var door_open_sound: AudioStream = preload("res://sound/ドア開け2.ogg")
## 到达目标场景后播放（关门）。经 Global 中转，等加载画面收起后响。
@export var door_close_sound: AudioStream = preload("res://sound/ドア閉め2.ogg")

@export_group("进入效果")
@export var heal_on_enter: bool = false
@export var reset_pacing: bool = true

var _player_ref: Node2D = null
var _can_interact: bool = false
## 提示 Label 的缓存（2026-10-28）：提示文字会被搬到 HintTextLayer，之后按名字查不到。
var _hint_label: Label = null
var _transitioning: bool = false
var _step_index: int = 0
var _step_timer: float = 0.0
var _facing_index: int = 0
var _facing_timer: float = 0.0
var _network_ready_count: int = 0
var _network_total_count: int = 0
var _local_network_ready: bool = false


func _ready() -> void:
	if Engine.is_editor_hint():
		_editor_preview()
		return
	if target_scene.is_empty():
		push_warning("[SafeDoor] target_scene 未设置")
	if step_frames.is_empty():
		step_frames = [1]
	_ensure_children()
	_step_timer = step_duration
	_facing_timer = facing_duration
	_refresh_sprite()
	_update_label()


## 编辑器预览（@tool）：只构建显示节点并刷出行走图，不碰任何游戏逻辑。
## 好处：摆门时能直接看到它长什么样、朝向/角色索引对不对。
## 子节点不设 owner → 不会被打进 .tscn；编辑器分支绝不访问 autoload（编辑器里不存在）。
func _editor_preview() -> void:
	if step_frames.is_empty():
		step_frames = [1]
	_step_index = 0
	_ensure_children()
	_refresh_sprite()


func _process(delta: float) -> void:
	if Engine.is_editor_hint():
		return
	# 静态门也必须持续检查距离；不能像旧 TeleportPoint 那样随动画一起 return。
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
	_check_player_proximity()


func _unhandled_input(event: InputEvent) -> void:
	if Engine.is_editor_hint():
		return
	if _transitioning or not _can_interact:
		return
	if event.is_action_pressed("确定键"):
		get_viewport().set_input_as_handled()
		_enter_safe_room()


func _ensure_children() -> void:
	var sprite: Sprite2D = get_node_or_null("Sprite2D") as Sprite2D
	if not sprite:
		sprite = Sprite2D.new()
		sprite.name = "Sprite2D"
		sprite.centered = true
		add_child(sprite)

	var label: Label = _hint_label
	if label == null or not is_instance_valid(label):
		label = get_node_or_null("HintLabel") as Label
	if not label:
		label = Label.new()
		label.name = "HintLabel"
		## ⚠ 宽度与 position.x 成对满足居中关系（`position.x == -size.x / 2`），改尺寸要成对改。
		label.position = Vector2(-144, -70)
		label.size = Vector2(288, 24)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		add_child(label)
	_hint_label = label
	# @tool previews cannot invoke the non-tool Global autoload placeholder.
	if Engine.is_editor_hint():
		label.visible = false
		return
	## 字体 / 颜色 / 阴影**无条件套**（2026-09-26 用户实测「安全门提示文字没同步全局
	## 字体、也没有阴影」）：safe_door.tscn 里**预置了 HintLabel 节点**，而旧实现把这三行
	## 写在 `if not label` 里 → 预置节点永远拿不到样式（与机器 HintLabel 是同一个坑，
	## 见 MEMORY 的「『新建才套样式』是陷阱」铁律）。
	Global.apply_hint_font(label, 12)  ## 12 号（2026-10-03 用户：24 太大，与机器一起调回）
	label.add_theme_color_override("font_color", Color(1.0, 0.9, 0.32))
	Global.apply_text_shadow(label)  ## 阴影参数统一走 Global（原来是写死的 2,2 黑影）
	## ★提示文字层（2026-10-28）：搬到提示层（layer=89；不被角色/图块遮挡、不吃夜图暗度）。
	HINT_LAYER.attach(label)


func _refresh_sprite() -> void:
	var sprite: Sprite2D = get_node_or_null("Sprite2D") as Sprite2D
	if not sprite:
		return
	sprite.texture = walk_texture
	sprite.visible = walk_texture != null
	if not walk_texture:
		return

	sprite.region_enabled = true
	var frame_index: int = clampi(step_frames[_step_index], 0, 2)
	## 文件名带 `$` 前缀时按单角色表取帧（帧尺寸 = 图/3×4），见 vx_walk_sheet.gd
	sprite.region_rect = WALK.region_rect(walk_texture, walk_char_index,
		_current_facing(), frame_index)


## 当前应显示的朝向：朝向动画开着取序列里的值，否则用 walk_direction。
func _current_facing() -> int:
	if not facing_animated or facing_frames.is_empty():
		return clampi(walk_direction, 0, 3)
	return clampi(facing_frames[_facing_index % facing_frames.size()], 0, 3)


func _is_online_session() -> bool:
	var net: Node = get_node_or_null("/root/Net")
	return net and net.has_method("is_online_session") and bool(net.is_online_session())


func _check_player_proximity() -> void:
	# 联机提示只能基于本机操控的角色，不能因远端玩家靠近而在本机显示可交互。
	var candidate: Node2D = Players.get_local_entity() if _is_online_session() else Players.nearest_entity_to(global_position)
	_player_ref = candidate
	_can_interact = (
		candidate != null
		and is_instance_valid(candidate)
		and candidate.global_position.distance_to(global_position) <= interact_range
		and not _transitioning
	)
	_update_label()


func _update_label() -> void:
	var label: Label = _hint_label
	if label == null or not is_instance_valid(label):
		return
	if _is_online_session() and _network_total_count > 0:
		label.text = "%s  [%s]  (%d/%d 已到门)" % [
			interact_label, Global.key_hint(&"确定键"), _network_ready_count, _network_total_count]
	else:
		label.text = "%s  [%s]" % [interact_label, Global.key_hint(&"确定键")]
	label.visible = _can_interact and not _transitioning


func get_network_door_key() -> String:
	var scene := MAP_SCENE_QUERY.get_map_root(get_tree())
	return str(scene.get_path_to(self)) if scene else ""


func apply_network_ready_status(ready_count: int, total_count: int, local_ready: bool) -> void:
	_network_ready_count = maxi(0, ready_count)
	_network_total_count = maxi(0, total_count)
	_local_network_ready = local_ready
	_update_label()


func begin_network_transition() -> void:
	_transitioning = true
	_can_interact = false
	_update_label()


func _enter_safe_room() -> void:
	if target_scene.is_empty() or not ResourceLoader.exists(target_scene):
		printerr("[SafeDoor] 无法进入安全屋，目标场景不存在: %s" % target_scene)
		return
	## 门音（2026-11-26）：点门即响开门音；关门音存到 Global，等新场景 ready 后播。
	## 放在联机分支之前 —— 联机 Client 不本地切图，但门是它点的，音效要照播。
	_play_door_transition_sfx()

	var net: Node = get_node_or_null("/root/Net")
	var online: bool = false
	if net and net.has_method("is_online_session"):
		online = bool(net.is_online_session())
	if online:
		var scene := MAP_SCENE_QUERY.get_map_root(get_tree())
		var world: Node = scene.find_child("NetworkWorld", true, false) if scene else null
		if world and world.has_method("request_safe_door_ready"):
			# 不在本地切图/冻结；只向 Host 请求验证全员是否已经到门。
			world.request_safe_door_ready(get_network_door_key())
			return
		push_warning("[SafeDoor] 联机世界未就绪，忽略安全门请求")
		return

	begin_network_transition()
	_apply_entry_effects()
	_finish_chapter()
	print("[SafeDoor] 进入安全屋: %s" % target_scene)
	Global.show_loading_screen()
	get_tree().change_scene_to_file.call_deferred(target_scene)


## 传送音效：开门现在响、关门交给新场景。
func _play_door_transition_sfx() -> void:
	## 直接用 autoload 引用（同文件其它地方也是 `Global.set_pending_arrival(...)`），
	## 不用 get_node_or_null("/root/Global") —— 节点尚未入树时绝对路径解析不出来，
	## 会静默不响（探针里 new 出来没 add_child 就复现过）。
	if door_open_sound != null:
		Global.play_door_sfx(door_open_sound)
	if door_close_sound != null:
		Global.set_pending_arrive_sound(door_close_sound)


func commit_host_network_entry() -> void:
	## 只由 Host 的 NetworkWorld 在验证所有玩家到位后调用。
	if _transitioning:
		return
	begin_network_transition()
	_apply_entry_effects()
	_finish_chapter()
	print("[SafeDoor] Host 统一进入安全屋: %s" % target_scene)
	var net: Node = get_node_or_null("/root/Net")
	if net and net.has_method("request_scene_change"):
		net.request_scene_change(target_scene)


func _finish_chapter() -> void:
	var chapter_stats: Node = get_node_or_null("/root/ChapterStats")
	if chapter_stats and chapter_stats.has_method("finish_chapter"):
		chapter_stats.finish_chapter()


func _apply_entry_effects() -> void:
	if heal_on_enter:
		for entity: Node2D in Players.all_entities(false):
			var state: PlayerState = Players.get_state_for_entity(entity)
			if not state:
				continue
			state.current_hp = state.get_max_hp()
			if entity.get("current_hp") != null:
				entity.set("current_hp", state.current_hp)

	if reset_pacing:
		var director: Node = get_node_or_null("/root/Director")
		if director:
			var controller: Node = director.get_node_or_null("PacingController")
			if controller and controller.has_method("force_cooldown"):
				controller.force_cooldown()
