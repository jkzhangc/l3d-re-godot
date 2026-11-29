@tool
class_name KeyItemPickup extends Node2D

## ── 架构定位 ──
## 系统：关键道具拾取 ｜ 层：玩法（Node2D，@tool）
## 联机：接进 NetworkWorld 拾取事务（Host 权威）；Client 提交 pickup_request，
##       Host 入包 + 设 flag + 移除，快照回灌两端。
## 职责：给 ItemData.ItemType.KEY_ITEM 这类「不进治疗/投掷槽」的关键道具：
##       靠近按功能键 → 入包 + 设 quest flag + 音效 + 消失（重载后按 flag 不再出现）。
##       拾取时在玩家头顶飘「物品名 +1」，并在屏幕上方弹一条「获得 …」提示。
## 依赖：Players / PlayerState、Global、HintTextLayer、interact_priority、DamageNumber、ItemToast。

const HINT_LAYER := preload("res://script/ui/hint_text_layer.gd")
const INTERACT_PRIORITY := preload("res://script/interact_priority.gd")
const WALK := preload("res://script/vx_walk_sheet.gd")
const MAP_SCENE_QUERY := preload("res://script/map/map_locator.gd")
const DAMAGE_NUMBER := preload("res://script/damage_number.gd")
const ITEM_TOAST := preload("res://scene/ui/item_toast.tscn")

signal picked

@export_group("道具")
@export var item: ItemData = null
## 拾取后设置的 quest flag（空 = 不持久化，重载会复活）。
@export var pickup_flag: String = ""
## 已拾取后（flag=true）直接移除自己。
@export var remove_when_flag_set: bool = true
@export var pickup_sound: AudioStream = preload("res://sound/カチャ.ogg")

@export_group("外观")
@export var walk_texture: Texture2D = null:
	set(v):
		walk_texture = v
		_refresh_sprite()
@export_range(0, 7, 1) var char_index: int = 0:
	set(v):
		char_index = v
		_refresh_sprite()
@export_range(0, 3, 1) var direction: int = 0:
	set(v):
		direction = v
		_refresh_sprite()
@export var sprite_offset: Vector2 = Vector2(0, -16):
	set(v):
		sprite_offset = v
		_refresh_sprite()
@export var step_frames: Array[int] = [1, 0, 1, 2]
@export_range(0.02, 5.0, 0.01) var step_duration: float = 0.25
@export var animated: bool = true
@export var facing_frames: Array[int] = [0]
@export_range(0.02, 5.0, 0.01) var facing_duration: float = 0.25
@export var facing_animated: bool = false

@export_group("交互")
@export var interact_label: String = "拾取"
@export_range(8.0, 256.0, 1.0) var interact_range: float = 48.0

var _sprite: Sprite2D = null
var _hint_label: Label = null
var _step_index: int = 0
var _step_timer: float = 0.0
var _facing_index: int = 0
var _facing_timer: float = 0.0
var _taken: bool = false
## NetworkWorld 分配的拾取物 id（0 = 未注册/单机）。
var network_pickup_id: int = 0
var network_presentation_only: bool = false
var _network_request_pending: bool = false
var _network_request_msec: int = 0
const NETWORK_REQUEST_RETRY_MS: int = 500


func _ready() -> void:
	_sprite = get_node_or_null("Sprite2D") as Sprite2D
	_refresh_sprite()
	if Engine.is_editor_hint():
		return
	if not pickup_flag.is_empty():
		var g: Node = get_node_or_null("/root/Global")
		if g != null:
			if g.has_signal("quest_flag_changed"):
				g.connect("quest_flag_changed", _on_quest_flag_changed)
			if remove_when_flag_set and g.has_method("has_quest_flag") \
					and bool(g.call("has_quest_flag", pickup_flag)):
				queue_free()
				return
	_ensure_hint_label()
	set_process(true)


func _on_quest_flag_changed(flag_name: String, value: bool) -> void:
	if flag_name == pickup_flag and value and not _taken:
		## 另一端已经拾取：本地镜像先给一次反馈（背包由 key_items 快照补齐），再移除。
		_taken = true
		_show_feedback()
		queue_free()


func _process(delta: float) -> void:
	if Engine.is_editor_hint() or _taken:
		return
	if network_presentation_only:
		## Host 还没分配 id 的 Client 预置节点：先不响应，等快照。
		return
	_tick_animation(delta)
	if _network_request_pending \
			and Time.get_ticks_msec() - _network_request_msec >= NETWORK_REQUEST_RETRY_MS:
		_network_request_pending = false
	var player: Node2D = Players.get_local_entity() as Node2D
	var in_range: bool = _in_range(player)
	_set_hint_visible(in_range)
	if not in_range:
		return
	var tree: SceneTree = get_tree()
	if tree == null or tree.paused:
		return
	if Players.local_player_is_throwing():
		return
	if INTERACT_PRIORITY.pickup_blocks_function_key(tree, self):
		return
	if Input.is_action_just_pressed("功能键"):
		if _is_online_session() and network_pickup_id > 0:
			_request_network_pickup(player)
		else:
			_take(player)


func can_use_function_key() -> bool:
	if Engine.is_editor_hint() or _taken or network_presentation_only:
		return false
	return _in_range(Players.get_local_entity() as Node2D)


func _in_range(player: Node2D) -> bool:
	if not is_instance_valid(player) or not is_visible_in_tree():
		return false
	return player.global_position.distance_to(global_position) <= maxf(8.0, interact_range)


## 单机 / Host 本地直接拾取（联机统一走 NetworkWorld 的 Host 事务）。
func _take(player: Node2D) -> void:
	if _taken or item == null:
		return
	var state: PlayerState = Players.get_state_for_entity(player)
	if state == null:
		return
	_taken = true
	state.add_item(item.duplicate())
	if not pickup_flag.is_empty():
		var g: Node = get_node_or_null("/root/Global")
		if g != null and g.has_method("request_quest_flag"):
			g.call("request_quest_flag", pickup_flag, true)
	_play_pickup_sound()
	_show_feedback()
	picked.emit()
	print("[KeyItemPickup] 拾取 %s（%s）" % [item.item_name, item.item_id])
	queue_free()


# ── NetworkWorld 拾取事务接口 ──
func configure_network_pickup(pickup_id: int, presentation_only: bool = false) -> void:
	network_pickup_id = pickup_id
	network_presentation_only = presentation_only
	_network_request_pending = false


func reset_network_pickup_request() -> void:
	_network_request_pending = false


func disable_network_pickup() -> void:
	visible = false
	_taken = true
	set_process(false)
	if _hint_label != null and is_instance_valid(_hint_label):
		_hint_label.visible = false


func _request_network_pickup(player: Node2D) -> void:
	if _network_request_pending:
		return
	_network_request_pending = true
	_network_request_msec = Time.get_ticks_msec()
	var scene: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	var world: Node = scene.find_child("NetworkWorld", true, false) if scene != null else null
	if world == null or not world.has_method("request_pickup"):
		_network_request_pending = false
		return
	world.call("request_pickup", network_pickup_id,
		player.global_position if is_instance_valid(player) else null)


# ── 拾取表现：头顶飘字 + 屏幕上方提示 ──
func _show_feedback() -> void:
	if item == null:
		return
	var root: Node = _map_root()
	if root == null:
		return
	## 头顶飘字（复用伤害数字的共享层；text_override 显示文本，dmg=0）。
	DAMAGE_NUMBER.spawn(global_position + Vector2(0, -30), 0.0, root,
		0, Color(1.0, 0.9, 0.4), "%s +1" % item.item_name)
	## 屏幕上方提示（关键道具名称）。
	var toast: Node = ITEM_TOAST.instantiate()
	root.add_child(toast)
	toast.call("show_item", "获得关键道具：%s ×1" % item.item_name)


func _play_pickup_sound() -> void:
	if pickup_sound == null:
		return
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("play_sfx_managed"):
		g.call("play_sfx_managed", pickup_sound, _map_root() if _map_root() != null else self)


func _is_online_session() -> bool:
	var net: Node = get_node_or_null("/root/Net")
	return net != null and net.has_method("is_online_session") and bool(net.call("is_online_session"))


func _map_root() -> Node:
	var tree: SceneTree = get_tree()
	return tree.current_scene if tree != null else null


# ── 外观 / 提示 ──
func _refresh_sprite() -> void:
	if _sprite == null:
		return
	_sprite.texture = walk_texture
	_sprite.position = sprite_offset
	_sprite.visible = walk_texture != null
	if walk_texture == null:
		return
	_sprite.region_enabled = true
	var frame: int = 0
	if animated and not step_frames.is_empty():
		frame = clampi(step_frames[_step_index % step_frames.size()], 0, 2)
	var facing: int = clampi(direction, 0, 3)
	if facing_animated and not facing_frames.is_empty():
		facing = clampi(facing_frames[_facing_index % facing_frames.size()], 0, 3)
	_sprite.region_rect = WALK.region_rect(walk_texture, char_index, facing, frame)


func _tick_animation(delta: float) -> void:
	if animated and step_frames.size() > 1:
		_step_timer += delta
		if _step_timer >= maxf(step_duration, 0.02):
			_step_timer = fmod(_step_timer, maxf(step_duration, 0.02))
			_step_index = (_step_index + 1) % step_frames.size()
			_refresh_sprite()
	if facing_animated and facing_frames.size() > 1:
		_facing_timer += delta
		if _facing_timer >= maxf(facing_duration, 0.02):
			_facing_timer = fmod(_facing_timer, maxf(facing_duration, 0.02))
			_facing_index = (_facing_index + 1) % facing_frames.size()
			_refresh_sprite()


func _ensure_hint_label() -> void:
	var label: Label = get_node_or_null("HintLabel") as Label
	if label == null:
		label = Label.new()
		label.name = "HintLabel"
		add_child(label)
	_hint_label = label
	label.position = Vector2(-180, -78)
	label.size = Vector2(360, 24)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.visible = false
	var g: Node = get_node_or_null("/root/Global")
	if g != null:
		if g.has_method("apply_hint_font"):
			g.call("apply_hint_font", label, 12)
		if g.has_method("apply_text_shadow"):
			g.call("apply_text_shadow", label)
	label.add_theme_color_override("font_color", Color(1.0, 0.9, 0.5))
	HINT_LAYER.attach(label)


func _set_hint_visible(on: bool) -> void:
	if _hint_label == null or not is_instance_valid(_hint_label):
		return
	if on:
		var g: Node = get_node_or_null("/root/Global")
		var key_hint: String = "D"
		if g != null and g.has_method("key_hint"):
			key_hint = str(g.call("key_hint", &"功能键"))
		_hint_label.text = "%s  [%s]" % [interact_label, key_hint]
	_hint_label.visible = on
