@tool
class_name ChoiceDoor extends Node2D

## ── 架构定位 ──
## 系统：关卡机关（选项门 / 封锁门）｜ 层：玩法（Node2D，@tool）
## 联机：flag 走 Global.request_quest_flag（Host 权威）；各端监听 quest_flag_changed
##       自行更新「已打开」表现（隐藏 / 关碰撞），不做额外 RPC。
## 职责：死亡岛第三关 68/73 号这类门：
##       ① 靠近按功能键 → 播一段对话（可先检查 require_flag，不满足走 locked 对话）；
##       ② 对话结束 → 可选弹「是 / 否」；
##       ③ 选是 / 无选项 → 设 open_flag、播开门音效、隐藏自身并关闭碰撞。
## 依赖：safehouse_dialogue（台词）、choice_dialog（选项）、StoryScriptData（台词表）、
##       Global（flag / 音效 / 字体）、Players、HintTextLayer、interact_priority。

const DIALOGUE_SCENE := preload("res://scene/ui/safehouse_dialogue.tscn")
const CHOICE_SCENE := preload("res://scene/ui/choice_dialog.tscn")
const STORY_DATA := preload("res://script/story/story_script_data.gd")
const HINT_LAYER := preload("res://script/ui/hint_text_layer.gd")
const INTERACT_PRIORITY := preload("res://script/interact_priority.gd")
const WALK := preload("res://script/vx_walk_sheet.gd")
const MAP_LOCATOR := preload("res://script/map/map_locator.gd")

signal opened

@export_group("外观")
@export var walk_texture: Texture2D = preload("res://art/Characters/[2K-VX]-オブジェクト4.png"):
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
@export var animated: bool = false
@export var facing_frames: Array[int] = [0]
@export_range(0.02, 5.0, 0.01) var facing_duration: float = 0.25
@export var facing_animated: bool = false

@export_group("条件")
## 空 = 无条件。否则要求该 quest flag 满足 require_flag_value 才走主对话。
@export var require_flag: String = ""
@export var require_flag_value: bool = true
## 条件不满足时的对话（留空 = 不弹窗，可只播放 locked_sound）。
@export var locked_story_key: String = ""
@export var locked_inline_pages: Array[Dictionary] = []
## 未解锁时的锁门声；空 = 不播放。
@export var locked_sound: AudioStream = null

@export_group("对话")
## 纯音效门：忽略对话与选项；未解锁只响锁门声，解锁后播放开锁/开门声并通行。
@export var sound_only: bool = false
## 主对话 key（StoryScriptData）。play 完再决定是否弹选项。
@export var story_key: String = ""
@export var inline_pages: Array[Dictionary] = []

@export_group("选项")
## 对话结束后是否弹「是 / 否」。关闭 = 对话结束直接开门（73 号封鎖扉）。
@export var ask_choice: bool = true
@export var question: String = "要打开门吗？"
@export var yes_text: String = "是"
@export var no_text: String = "否"

@export_group("打开结果")
## 打开后设置的 quest flag（空 = 只本地一次性打开，不持久化）。
@export var open_flag: String = ""
@export var open_sound: AudioStream = preload("res://sound/ドア開け2.ogg")
## 成功开门前的开锁声；与开门声之间按 unlock_delay 间隔。
@export var unlock_sound: AudioStream = null
@export_range(0.0, 3.0, 0.05) var unlock_delay: float = 0.7
## 打开后隐藏自身（原作 73 号事件「透明化」）。
@export var hide_on_open: bool = true
## 打开后关闭实体碰撞（原作 73 号事件「开启穿透」）。
@export var disable_collision_on_open: bool = true

@export_group("图块门")
## 门本身是 TileMap 图块时（如 68 号门）：打开后清空这些格子（格子坐标）。
## 图块碰撞随 erase_cell 一起消失，不依赖 TileSet 的物理层配置。
@export var tile_layer_path: NodePath
@export var clear_tile_cells: Array[Vector2i] = []

@export_group("警报")
## 打开后延迟播放的警报声（原作 68 号开门触发 72 号「警報」事件）。
@export var alarm_sound: AudioStream = null
@export_range(0.0, 5.0, 0.05) var alarm_delay: float = 0.8

@export_group("交互")
@export var interact_label: String = "调查"
@export_range(8.0, 512.0, 1.0) var interact_range: float = 56.0

var _sprite: Sprite2D = null
var _body: StaticBody2D = null
var _hint_label: Label = null
var _playing: bool = false
var _opened: bool = false
## 与对话占用分开：开锁等待期间，迟到回调也不能再启动一次开门。
var _opening: bool = false
var _step_index: int = 0
var _step_timer: float = 0.0
var _facing_index: int = 0
var _facing_timer: float = 0.0
var _dlg: Node = null


func _ready() -> void:
	_sprite = get_node_or_null("Sprite2D") as Sprite2D
	_body = get_node_or_null("Body") as StaticBody2D
	_refresh_sprite()
	if Engine.is_editor_hint():
		return
	_ensure_hint_label()
	if not open_flag.is_empty():
		var g: Node = get_node_or_null("/root/Global")
		if g != null and g.has_signal("quest_flag_changed"):
			g.connect("quest_flag_changed", _on_quest_flag_changed)
		if g != null and g.has_method("has_quest_flag") and bool(g.call("has_quest_flag", open_flag)):
			_apply_open_state()
	set_process(not _opened)


func _process(delta: float) -> void:
	if Engine.is_editor_hint() or _opened:
		return
	_tick_animation(delta)
	if _playing or _opening:
		_set_hint_visible(false)
		return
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
		_start_flow()


func can_use_function_key() -> bool:
	if Engine.is_editor_hint() or _opened or _opening or _playing or Global.actions_locked:
		return false
	var tree: SceneTree = get_tree()
	if tree == null or tree.paused:
		return false
	return _in_range(Players.get_local_entity() as Node2D)


func _in_range(player: Node2D) -> bool:
	if not is_instance_valid(player) or not is_visible_in_tree():
		return false
	return player.global_position.distance_to(global_position) <= maxf(8.0, interact_range)


func _start_flow() -> void:
	if _opened or _opening or _playing or Global.actions_locked:
		return
	_playing = true
	if sound_only:
		if _condition_met():
			_open_door()
		else:
			if locked_sound != null:
				_play_sfx(locked_sound)
			_playing = false
		return
	if not _condition_met():
		if locked_sound != null:
			_play_sfx(locked_sound)
		var pages: Array[Dictionary] = _pages_for(locked_story_key, locked_inline_pages)
		if pages.is_empty():
			_playing = false
			_toast_locked()
			return
		_open_dialogue(pages, _on_locked_dialogue_closed)
		return
	var pages: Array[Dictionary] = _pages_for(story_key, inline_pages)
	if pages.is_empty():
		## 没有对话：直接弹选项 / 开门。
		_playing = false
		_after_dialogue()
		return
	_open_dialogue(pages, _on_main_dialogue_closed)


func _after_dialogue() -> void:
	if not ask_choice:
		_open_door()
		return
	var dlg: Node = CHOICE_SCENE.instantiate()
	var root: Node = _map_root()
	if root == null:
		root = self
	root.add_child(dlg)
	_playing = true
	dlg.connect("chosen", func(yes: bool):
		_playing = false
		if is_instance_valid(dlg):
			dlg.queue_free()
		if yes:
			_open_door())
	dlg.call("open", question, yes_text, no_text)


func _open_dialogue(pages: Array[Dictionary], on_closed: Callable) -> void:
	var root: Node = _map_root()
	if root == null:
		_playing = false
		return
	var dlg: Node = DIALOGUE_SCENE.instantiate()
	root.add_child(dlg)
	_dlg = dlg
	if dlg.get("max_pages") != null:
		dlg.set("max_pages", 0)
	if dlg.get("cooldown_seconds") != null:
		dlg.set("cooldown_seconds", 0.0)
	dlg.connect("dialogue_closed", on_closed, CONNECT_ONE_SHOT)
	dlg.call("open_mixed_pages", pages)


func _on_locked_dialogue_closed() -> void:
	_cleanup_dialogue()
	_playing = false


func _on_main_dialogue_closed() -> void:
	_cleanup_dialogue()
	_playing = false
	_after_dialogue()


func _cleanup_dialogue() -> void:
	if is_instance_valid(_dlg):
		_dlg.queue_free()
	_dlg = null


func _open_door() -> void:
	if _opened or _opening:
		return
	# 在线先由Host提交持久标记，再由各端的flag回调播放一次。
	# 不能让每个玩家各自先播开锁，再竞态提交同一扇门。
	if not open_flag.is_empty():
		if Global.has_quest_flag(open_flag):
			_apply_open_state()
			return
		_playing = true
		Global.request_quest_flag(open_flag, true)
		return
	_play_open_sequence()


func _play_open_sequence() -> void:
	if _opened or _opening:
		return
	_opening = true
	_playing = true
	_set_hint_visible(false)
	if unlock_sound != null:
		_play_sfx(unlock_sound)
		if unlock_delay > 0.0:
			await get_tree().create_timer(unlock_delay, false).timeout
		if _opened or not is_inside_tree():
			_opening = false
			_playing = false
			return
	_opened = true
	_opening = false
	_playing = false
	if open_sound != null:
		_play_sfx(open_sound)
	if alarm_sound != null:
		_play_alarm()
	_apply_open_state()
	opened.emit()


func _play_sfx(stream: AudioStream) -> void:
	var g: Node = get_node_or_null("/root/Global")
	if g == null or not g.has_method("play_sfx_managed"):
		return
	var root: Node = _map_root()
	g.call("play_sfx_managed", stream, root if root != null else self)


func _play_alarm() -> void:
	if alarm_delay <= 0.0:
		_play_sfx(alarm_sound)
		return
	var tree: SceneTree = get_tree()
	if tree == null:
		_play_sfx(alarm_sound)
		return
	var timer: SceneTreeTimer = tree.create_timer(alarm_delay)
	timer.timeout.connect(func():
		if is_instance_valid(self):
			_play_sfx(alarm_sound))


func _apply_open_state() -> void:
	_opened = true
	_opening = false
	_playing = false
	if hide_on_open:
		visible = false
	## 门是 TileMap 图块时清格子：视觉与碰撞一起消失（68 号门实测仍需这一步）。
	if not clear_tile_cells.is_empty():
		var layer: TileMapLayer = get_node_or_null(tile_layer_path) as TileMapLayer
		if layer != null:
			for cell: Vector2i in clear_tile_cells:
				layer.erase_cell(cell)
	if disable_collision_on_open and _body != null:
		## 直接移除 Body：`set_deferred(collision_layer, 0)` 在部分物理配置下仍挡一帧，
		## 玩家开门后立刻前走会被弹回（2026-11-27 实测）。门永久打开，删除最彻底。
		_body.queue_free()
		_body = null
	_set_hint_visible(false)
	set_process(false)


func _on_quest_flag_changed(flag_name: String, value: bool) -> void:
	if flag_name != open_flag or not value:
		return
	# 全量同步/读档是恢复结果，不是又一次开门事件。
	if Global.quest_flags_restoring:
		_apply_open_state()
	else:
		_play_open_sequence()


func _condition_met() -> bool:
	if require_flag.is_empty():
		return true
	var g: Node = get_node_or_null("/root/Global")
	if g == null or not g.has_method("has_quest_flag"):
		return false
	return bool(g.call("has_quest_flag", require_flag)) == require_flag_value


func _pages_for(key: String, inline: Array[Dictionary]) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not inline.is_empty():
		for page: Dictionary in inline:
			out.append(page)
		return out
	if key.is_empty() or not STORY_DATA.has_script(key):
		return out
	var char_name: String = ""
	var players: Node = get_node_or_null("/root/Players")
	if players != null and players.has_method("get_active_state"):
		var st: PlayerState = players.call("get_active_state") as PlayerState
		if st != null and st.character != null:
			char_name = st.character.character_name
	for page: Variant in STORY_DATA.pages_for(key, char_name):
		if page is Dictionary:
			var p: Dictionary = (page as Dictionary).duplicate()
			p["portrait"] = STORY_DATA.resolve_portrait(p)
			out.append(p)
	return out


func _toast_locked() -> void:
	## 条件不满足又没有 locked 对话：只记日志（不弹窗）。需要提示就配 locked_inline_pages。
	print("[ChoiceDoor] %s 条件不满足：require_flag=%s" % [name, require_flag])


func _map_root() -> Node:
	return MAP_LOCATOR.get_map_root(get_tree())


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
