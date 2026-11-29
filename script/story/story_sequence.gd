@tool
class_name StorySequence extends Node2D

## ── 架构定位 ──
## 系统：自定义剧情 ｜ 层：玩法（Node2D，地图上的可交互剧情点）
## 联机：Host 权威（剧情/开关只在本机推进；联机的场景与开关同步由 NetworkWorld 负责）
## 职责：地图上一个「带行走图 + 踏步/朝向动画」的剧情点。玩家触发后播放一段
##       按角色分支的对话（复用安全屋台词窗口），结束后播音效、设/清任务开关、
##       显形指定节点，并可切换自己的行走图（路灯式「开/关」两态）。
## 依赖：VXWalkSheet（取帧）、safehouse_dialogue.tscn（台词窗口）、StoryScriptData（台词表）、Global
## 被调用：地图场景（摆节点 + 配参数），以及将来的剧情演出
##
## 【为什么复用安全屋台词窗口】
## 用户要求「跟安全屋初始台词一样的表现形式」。`scene/ui/safehouse_dialogue.tscn`
## 的 `open_mixed_pages(entries)` 已经支持「多页 + 每页换说话人 + 可选头像」，
## entries 结构 = `[{speaker, lines, portrait}]`。再写一套窗口只会分叉。
##
## 【台词从哪来】
## ① `story_key` → `script/story/story_script_data.gd` 里按「固定 NPC 页 + 角色分支 + 收尾」拼；
## ② `inline_pages` 非空时直接用它（不查表），方便临时/一次性演出。
## 角色分支按 **日文原名**（`CharacterData.character_name`）匹配。

const WALK := preload("res://script/vx_walk_sheet.gd")
const DIALOGUE_SCENE := preload("res://scene/ui/safehouse_dialogue.tscn")
const STORY_DATA := preload("res://script/story/story_script_data.gd")
## 提示文字统一渲染层（不被角色/图块遮挡、不吃夜图暗度），见 script/ui/hint_text_layer.gd
const HINT_LAYER := preload("res://script/ui/hint_text_layer.gd")
## 交互优先级仲裁（2026-11-02：拾取优先于剧情对话等其余交互）。
const INTERACT_PRIORITY := preload("res://script/interact_priority.gd")

enum TriggerMode {
	CLICK,   ## 走到范围内按「确定键」
	TOUCH,   ## 玩家走进范围立即触发
}

## 对话开始/结束时如何处理踏步与朝向动画。
## KEEP = 不动（保持节点原配置）；PLAY = 强制播放；STOP = 停止并（朝向）固定到指定方向。
enum AnimMode {
	KEEP,
	PLAY,
	STOP,
}


# ═══════════════════════════════════════
# 剧情
# ═══════════════════════════════════════
@export_group("剧情")
## 台词表 key（见 story_script_data.gd）。留空则必须填 inline_pages。
@export var story_key: String = ""
## 满足 `alternate_flag` 时改用这个 key（例：看过初次见面后换成委托对话）。
@export var alternate_story_key: String = ""
@export var alternate_flag: String = ""
## 主 key 播完后**接着**播这个 key（合并为一次连续对话；空 = 不连播）。
## 例：Map0030 事件 65 的「初次见面」+「铜锣烧委托」在原作里是一次演出。
@export var follow_up_story_key: String = ""
## 内联页面：`[{speaker: "名字", lines: ["第一句","第二句"]}]`。非空时不查表。
@export var inline_pages: Array[Dictionary] = []
## 只播一次（用 quest flag 记，读过就不再触发）。
@export var once_only: bool = false
## 记录「已看过」用的 flag；留空时用 `story_seen:<story_key>`。
@export var seen_flag: String = ""
## 只有该 quest flag 满足 require_flag_value 时才允许交互（空 = 无条件）。
## 用途：同一位置叠两个剧情点，按「是否拿到铜锣烧」切换不同对话。
@export var require_flag: String = ""
@export var require_flag_value: bool = true

# ═══════════════════════════════════════
# 外观
# ═══════════════════════════════════════
@export_group("外观（行走图）")
@export var walk_texture: Texture2D:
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
@export var sprite_offset: Vector2 = Vector2.ZERO

@export_group("踏步动画")
@export var step_frames: Array[int] = [1, 0, 1, 2]
@export_range(0.02, 5.0, 0.01) var step_duration: float = 0.25
@export var animated: bool = true

@export_group("朝向动画")
## 非空时覆盖踏步动画（例：[0, 1, 2, 1] 做左右张望）。
@export var facing_frames: Array[int] = [0]
@export_range(0.02, 5.0, 0.01) var facing_duration: float = 0.25
@export var facing_animated: bool = false

# ═══════════════════════════════════════
# 对话前后换图（路灯式两态）
# ═══════════════════════════════════════
@export_group("对话前表现")
## 开启后：对话开始时切到这一组行走图（模仿路灯的「点亮前」）。
## ⚠ 只控制行走图；下面的动画设置不受本开关限制，始终生效（KEEP 时不改动）。
@export var change_appearance_before: bool = false
@export var before_texture: Texture2D = null
@export_range(0, 7, 1) var before_char_index: int = 0
@export_range(0, 3, 1) var before_direction: int = 0
## 对话开始时踏步动画的状态：保持 / 播放 / 停止。
@export var before_step_mode: AnimMode = AnimMode.KEEP
## 对话开始时朝向动画的状态：保持 / 播放 / 停止。停止时用 before_fixed_facing。
@export var before_facing_mode: AnimMode = AnimMode.KEEP
## 非空 = 对话开始时改用这组踏步帧序列（空 = 沿用节点 step_frames）。
@export var before_step_frames: Array[int] = []
## 非空 = 对话开始时改用这组朝向序列（空 = 沿用节点 facing_frames）。
@export var before_facing_frames: Array[int] = []
## 朝向动画停止时固定到该方向（0=下 1=左 2=右 3=上）。
@export_range(0, 3, 1) var before_fixed_facing: int = 0

@export_group("对话后表现")
## 开启后：对话结束时切到这一组行走图（模仿路灯的「点亮后」）。
@export var change_appearance_after: bool = false
@export var after_texture: Texture2D = null
@export_range(0, 7, 1) var after_char_index: int = 0
@export_range(0, 3, 1) var after_direction: int = 0
## 对话结束后踏步动画的状态：保持 / 播放 / 停止。
@export var after_step_mode: AnimMode = AnimMode.KEEP
## 对话结束后朝向动画的状态：保持 / 播放 / 停止。
## 原作 Map0030 事件 65 的写法是「对话结束后停止朝向动画，并固定到指定朝向」：
## after_facing_mode = STOP、after_fixed_facing = 想要的方向。
@export var after_facing_mode: AnimMode = AnimMode.KEEP
## 非空 = 对话结束后改用这组踏步帧序列（空 = 沿用节点 step_frames）。
@export var after_step_frames: Array[int] = []
## 非空 = 对话结束后改用这组朝向序列（空 = 沿用节点 facing_frames）。
@export var after_facing_frames: Array[int] = []
## 朝向动画停止时固定到该方向（0=下 1=左 2=右 3=上）。
@export_range(0, 3, 1) var after_fixed_facing: int = 0

# ═══════════════════════════════════════
# 交互
# ═══════════════════════════════════════
@export_group("交互")
@export var trigger_mode: TriggerMode = TriggerMode.CLICK
@export var interact_label: String = "交谈"
@export_range(8.0, 256.0, 1.0) var interact_range: float = 56.0
## 同一时刻只允许一个剧情点响应（避免重叠范围里两个一起触发）。
@export var exclusive: bool = true

# ═══════════════════════════════════════
# 结束表现
# ═══════════════════════════════════════
@export_group("结束表现")
## 对话结束后播放的音效（原作：门打开时放「ドア開け」）。
@export var finish_sound: AudioStream = null
## 结束后设置为 true 的任务开关（例：剧情已看、门已开）。
@export var set_flags_on_finish: Array[String] = []
## 结束后设置为 false 的任务开关（例：隐藏某个提示事件）。
@export var clear_flags_on_finish: Array[String] = []
## 结束后显形的节点（相对本节点解析；例：原本 visible=false 的传送点）。
@export var reveal_node_paths: Array[NodePath] = []
## 结束后隐藏的节点（相对本节点解析）。
@export var hide_node_paths: Array[NodePath] = []
## 结束后从本地玩家背包移除的 item_id（例：把铜锣烧交给哆啦A梦后消耗）。
@export var consume_items: Array[String] = []

signal story_finished

var _sprite: Sprite2D = null
var _step_index: int = 0
var _facing_index: int = 0
var _step_timer: float = 0.0
var _facing_timer: float = 0.0
var _playing: bool = false
var _player_nearby: bool = false
var _hint_label: Label = null
## 本次播放编译出的音效 cues（长度 = 页面数 + 1）与当前已播到的 cue。
var _cues: Array = []
var _page_count: int = 0
var _last_cue_index: int = -1
var _dlg: Node = null
var _playback: Node = null


func _ready() -> void:
	_ensure_children()
	_refresh_sprite()
	if Engine.is_editor_hint():
		return
	add_to_group(&"story_sequence")
	_ensure_hint_label()
	_ensure_interact_area()


## 踏步与朝向**各自独立计时**（2026-11-27 用户实测：朝向动画开着时踏步不动）。
## 旧实现把 `facing_frames` 当成踏步帧序列二选一，两个动画互斥且朝向还被当帧号 clamp。
func _process(delta: float) -> void:
	if Engine.is_editor_hint():
		return
	_tick_animation(delta)
	if _playing:
		_set_hint_visible(false)
		return
	var player: Node2D = Players.get_local_entity() as Node2D
	_player_nearby = _in_interact_range(player)
	var eligible: bool = _player_nearby and _can_interact(player)
	_set_hint_visible(eligible)
	if not eligible:
		return
	if trigger_mode == TriggerMode.TOUCH:
		_play()
		return
	## 与 ammo_supply / safe_door 同口径：功能键(D) + 让位给拾取/投掷 + 暂停时不响应。
	var tree: SceneTree = get_tree()
	if tree == null or tree.paused:
		return
	if Players.local_player_is_throwing():
		return
	if INTERACT_PRIORITY.pickup_blocks_function_key(tree, self):
		return
	if Input.is_action_just_pressed("功能键"):
		_play()


## 供存档点/其它交互判定「此刻按功能键会不会被剧情点占用」。
func can_use_function_key() -> bool:
	if Engine.is_editor_hint():
		return false
	var tree: SceneTree = get_tree()
	if tree == null or tree.paused:
		return false
	var player: Node2D = Players.get_local_entity() as Node2D
	return _in_interact_range(player) and _can_interact(player)


# ═══════════════════════════════════════
# 播放
# ═══════════════════════════════════════

## 手动触发（脚本 / 调试 / 联机 Host 广播都可以直接调）。
func play() -> void:
	_play()


func _play() -> void:
	if _playing:
		return
	if exclusive and _another_story_playing():
		return
	if _already_seen():
		return
	var steps: Array = _presentation_steps()
	if not steps.is_empty():
		_playing = true
		_apply_before_preset()
		var runner: Script = load("res://script/story/story_playback.gd") as Script
		_playback = runner.new()
		add_child(_playback)
		_playback.connect("finished", _on_presentation_finished, CONNECT_ONE_SHOT)
		_playback.call("play_steps", steps, self)
		return
	var pages: Array[Dictionary] = _collect_pages()
	if pages.is_empty():
		push_warning("[StorySequence] %s 没有可用台词（story_key=%s）" % [name, story_key])
		return
	if _already_seen():
		return

	_playing = true
	_page_count = pages.size()
	_last_cue_index = -1
	_apply_before_preset()

	var map_root: Node = _map_root()
	if map_root == null:
		_playing = false
		return
	var dlg: Node = DIALOGUE_SCENE.instantiate()
	map_root.add_child(dlg)
	_dlg = dlg
	## 安全屋台词窗口默认 `max_pages = 8`（防刷屏）；剧情连播（meet + quest）
	## 会超过这个上限被截尾。剧情页数由本节点自己负责 → 关掉截断。
	if dlg.get("max_pages") != null:
		dlg.set("max_pages", 0)
	dlg.connect("dialogue_closed", _on_dialogue_closed, CONNECT_ONE_SHOT)
	## 第 0 页的音效在打开前播（page_shown(0) 是 open 内部同步发出的，
	## 这时 connect 还没生效的话会漏掉 → 统一由 _on_dialogue_page 去重）。
	if dlg.has_signal("page_shown"):
		dlg.connect("page_shown", _on_dialogue_page)
	_play_cues(0)
	_last_cue_index = 0
	dlg.call("open_mixed_pages", pages)
	print("[StorySequence] %s 开始剧情：%s（%d 页，%d 条音效 cue）" % [
		name, story_key if not story_key.is_empty() else "inline", pages.size(), _cues.size()])


## 只有包含演出专用步骤时才切新执行器；原有整段对话页合并逻辑保持兼容。
func _presentation_steps() -> Array:
	var steps: Array = []
	if not inline_pages.is_empty():
		steps = inline_pages.duplicate(true)
	else:
		for key: String in [_resolve_key(), follow_up_story_key]:
			if not key.is_empty():
				steps.append_array(STORY_DATA.playback_steps_for(key, _local_character_name()))
	var has_page: bool = false
	for step: Variant in steps:
		if step is Dictionary:
			var type: String = str(step.get("type", "page"))
			has_page = has_page or type == "page"
			if type not in ["page", "sound"]:
				return steps
	return [] if has_page else steps


func _on_presentation_finished(success: bool) -> void:
	if is_instance_valid(_playback):
		_playback.queue_free()
	_playback = null
	if not success:
		_playing = false
		push_warning("[StorySequence] 演出步骤失败：" + story_key)
		return
	_page_count = 0
	_cues = []
	_on_dialogue_closed()


func _on_dialogue_page(index: int) -> void:
	## 打开对话框时 `_present` 会同步 emit page_shown(0)，但我们在 open 前已经播过 0；
	## 用 _last_cue_index 去重。翻页只会前进（不会回退）。
	if index <= _last_cue_index:
		return
	_last_cue_index = index
	_play_cues(index)


## 播放 cues[index] 里的所有音效步骤（「显示第 index 页之前」）。
func _play_cues(index: int) -> void:
	if index < 0 or index >= _cues.size():
		return
	var cue: Variant = _cues[index]
	if not (cue is Array):
		return
	for step: Variant in (cue as Array):
		if step is Dictionary:
			_play_sound_step(step)


func _play_sound_step(step: Dictionary) -> void:
	var path: String = str(step.get("path", ""))
	if path.is_empty() or not ResourceLoader.exists(path):
		push_warning("[StorySequence] 音效不存在：%s" % path)
		return
	var stream: AudioStream = load(path) as AudioStream
	if stream == null:
		return
	var parent: Node = _map_root()
	if parent == null:
		parent = self
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("play_sfx_managed"):
		g.call("play_sfx_managed", stream, parent, false,
			float(step.get("pitch", 1.0)), Vector2.INF, float(step.get("volume_db", 0.0)))


func _on_dialogue_closed() -> void:
	_playing = false
	## 全部页面播完后的尾部音效（cues[页数]）。
	_play_cues(_page_count)
	_mark_seen()
	_apply_after_preset()
	_play_finish_sound()
	_consume_items()
	_apply_flags()
	_hide_nodes()
	_reveal_nodes()
	## 每次触发都会新建一个对话框；不释放会在换图前越积越多。
	if is_instance_valid(_dlg):
		_dlg.queue_free()
	_dlg = null
	story_finished.emit()
	print("[StorySequence] %s 剧情结束" % name)


## 组装页面：内联优先，否则查表并按本机角色拼「固定 + 分支 + 收尾」。
## ★返回类型必须是 `Array[Dictionary]`：`safehouse_dialogue.open_mixed_pages` 的形参
## 是类型化数组，传未类型化 Array 会在 `call()` 里直接报「array element type」错误
## （2026-11-27 实测：对话框不显示、日志报 Invalid type）。
func _collect_pages() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	_cues = []
	if not inline_pages.is_empty():
		for page: Dictionary in inline_pages:
			out.append(_normalize_page(page))
		## 内联页面没有音效步骤：补空 cue，保持「cues 长度 = 页数+1」的索引约定。
		for _i: int in out.size() + 1:
			_cues.append([])
		return out
	var key: String = _resolve_key()
	var keys: Array[String] = []
	if not key.is_empty():
		keys.append(key)
	## 连播：主 key 的页面之后接 follow_up（Map0030：初次见面 → 铜锣烧委托，
	## 原作是一次连续演出，不是按开关二选一）。
	if not follow_up_story_key.is_empty() and not keys.has(follow_up_story_key):
		keys.append(follow_up_story_key)
	if keys.is_empty():
		return out
	var compiled: Dictionary = STORY_DATA.compile_many(keys, _local_character_name())
	var raw_cues: Variant = compiled.get("cues", [])
	if raw_cues is Array:
		for cue: Variant in (raw_cues as Array):
			_cues.append(cue)
	for page: Variant in compiled.get("pages", []):
		if page is Dictionary:
			out.append(_normalize_page(page))
	return out


## 页面 portrait 支持 Texture2D、整图路径和「路径 + portrait_index/网格行列」。
## 经 StoryScriptData 统一解析并复用 CharacterData.portrait_texture()，窗口只接收成品纹理。
func _normalize_page(page: Dictionary) -> Dictionary:
	var out: Dictionary = page.duplicate()
	out["portrait"] = STORY_DATA.resolve_portrait(out)
	return out


## 主 key 与备选 key 的切换（例：开关 500 为 ON 时换成委托对话）。
func _resolve_key() -> String:
	if not alternate_story_key.is_empty() and not alternate_flag.is_empty():
		var g: Node = get_node_or_null("/root/Global")
		if g != null and g.has_method("has_quest_flag") and bool(g.call("has_quest_flag", alternate_flag)):
			return alternate_story_key
	return story_key


## 本机玩家角色的**日文原名**（与 story_script_data 的 by_character 键一致）。
## 联机取 Net 的角色路径（早于座位表可用），单机取激活座位。
func _local_character_name() -> String:
	if not is_inside_tree() or Engine.is_editor_hint():
		return ""
	var net: Node = get_node_or_null("/root/Net")
	if net != null and net.has_method("is_online_session") and bool(net.call("is_online_session")) \
			and net.has_method("get_player_character_path") and net.has_method("get_my_peer_id"):
		var path: String = str(net.call("get_player_character_path", int(net.call("get_my_peer_id"))))
		if not path.is_empty() and ResourceLoader.exists(path):
			var res: Resource = load(path)
			if res is CharacterData:
				return (res as CharacterData).character_name
	var players: Node = get_node_or_null("/root/Players")
	if players != null and players.has_method("get_active_state"):
		var st: PlayerState = players.call("get_active_state") as PlayerState
		if st != null and st.character != null:
			return st.character.character_name
	return ""


func _already_seen() -> bool:
	if not once_only:
		return false
	var flag: String = _seen_flag_name()
	if flag.is_empty():
		return false
	var g: Node = get_node_or_null("/root/Global")
	return g != null and g.has_method("has_quest_flag") and bool(g.call("has_quest_flag", flag))


func _mark_seen() -> void:
	if not once_only:
		return
	var flag: String = _seen_flag_name()
	if flag.is_empty():
		return
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("request_quest_flag"):
		g.call("request_quest_flag", flag, true)


func _seen_flag_name() -> String:
	if not seen_flag.is_empty():
		return seen_flag
	if not story_key.is_empty():
		return "story_seen:%s" % story_key
	return ""


# ═══════════════════════════════════════
# 结束表现
# ═══════════════════════════════════════

func _play_finish_sound() -> void:
	if finish_sound == null:
		return
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("play_sfx_managed"):
		## parent 兜底 self：探针/独立测试里 current_scene 可能为空，
		## play_sfx_managed 会 add_child 到 parent，传 null 直接崩。
		var parent: Node = _map_root()
		if parent == null:
			parent = self
		g.call("play_sfx_managed", finish_sound, parent)


func _apply_flags() -> void:
	var g: Node = get_node_or_null("/root/Global")
	if g == null or not g.has_method("request_quest_flag"):
		return
	for flag: String in set_flags_on_finish:
		if not flag.is_empty():
			g.call("request_quest_flag", flag, true)
	for flag: String in clear_flags_on_finish:
		if not flag.is_empty():
			g.call("request_quest_flag", flag, false)


func _reveal_nodes() -> void:
	for p: NodePath in reveal_node_paths:
		var n: Node = get_node_or_null(p)
		if n is CanvasItem:
			(n as CanvasItem).visible = true
			## 传送点这类还要能交互：本身不是 CanvasItem 就只跳过隐藏
		elif n != null:
			n.set("visible", true)


func _hide_nodes() -> void:
	for p: NodePath in hide_node_paths:
		var n: Node = get_node_or_null(p)
		if n is CanvasItem:
			(n as CanvasItem).visible = false
		elif n != null:
			n.set("visible", false)


## 结束后从本地玩家背包移除指定 item_id（每个 id 只移除 1 个）。
func _consume_items() -> void:
	if consume_items.is_empty():
		return
	var players: Node = get_node_or_null("/root/Players")
	if players == null or not players.has_method("get_active_state"):
		return
	var state: PlayerState = players.call("get_active_state") as PlayerState
	if state == null:
		return
	for item_id: String in consume_items:
		if item_id.is_empty():
			continue
		for i: int in range(state.inventory.size() - 1, -1, -1):
			var entry: Variant = state.inventory[i]
			if entry is ItemData and str((entry as ItemData).item_id) == item_id:
				state.remove_item(i)
				break


func _apply_before_preset() -> void:
	if change_appearance_before:
		if before_texture != null:
			walk_texture = before_texture
		char_index = before_char_index
		direction = before_direction
	_apply_anim_preset(true)
	_refresh_sprite()


func _apply_after_preset() -> void:
	if change_appearance_after:
		if after_texture != null:
			walk_texture = after_texture
		char_index = after_char_index
		direction = after_direction
	_apply_anim_preset(false)
	_refresh_sprite()


## 应用对话前/后的动画设置。**独立于行走图开关**：即使不换图，也可以
## 「停止朝向动画 + 固定朝向」（原作事件 65 的做法）。
func _apply_anim_preset(is_before: bool) -> void:
	var step_mode: AnimMode = before_step_mode if is_before else after_step_mode
	var facing_mode: AnimMode = before_facing_mode if is_before else after_facing_mode
	var step_override: Array[int] = before_step_frames if is_before else after_step_frames
	var facing_override: Array[int] = before_facing_frames if is_before else after_facing_frames
	var fixed: int = before_fixed_facing if is_before else after_fixed_facing
	if step_mode != AnimMode.KEEP:
		animated = step_mode == AnimMode.PLAY
	if facing_mode != AnimMode.KEEP:
		facing_animated = facing_mode == AnimMode.PLAY
	if not step_override.is_empty():
		var typed_steps: Array[int] = []
		for f: int in step_override:
			typed_steps.append(f)
		step_frames = typed_steps
	if not facing_override.is_empty():
		var typed_facing: Array[int] = []
		for f: int in facing_override:
			typed_facing.append(f)
		facing_frames = typed_facing
	if facing_mode == AnimMode.STOP:
		direction = clampi(fixed, 0, 3)
	## 换过序列/状态后从第 0 帧开始，避免索引落在旧序列的位置。
	_step_index = 0
	_step_timer = 0.0
	_facing_index = 0
	_facing_timer = 0.0


# ═══════════════════════════════════════
# 交互 / 外观
# ═══════════════════════════════════════

func _ensure_interact_area() -> void:
	## 交互判定已改为「距离 + 功能键」（与 ammo_supply 同口径）。Area2D 只保留为
	## 编辑器里的范围可视化，不再连接 body_entered —— 玩家物理层/掩码配置不一致时
	## 旧实现会静默失效，表现为「靠近没有任何提示、也触发不了」（2026-11-27 实测）。
	var area: Area2D = get_node_or_null("InteractArea") as Area2D
	if area == null:
		return
	area.monitoring = false
	var shape_node: CollisionShape2D = area.get_node_or_null("Shape") as CollisionShape2D
	if shape_node == null:
		return
	var circle: CircleShape2D = shape_node.shape as CircleShape2D
	if circle != null:
		## SubResource 默认被多个实例共享：复制后改半径，避免互相污染。
		var copy: CircleShape2D = circle.duplicate() as CircleShape2D
		copy.radius = maxf(8.0, interact_range)
		shape_node.shape = copy


## 踏步与朝向各自独立推进；任一开着都只刷新自己那部分。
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


func _in_interact_range(player: Node2D) -> bool:
	if not is_instance_valid(player) or not is_visible_in_tree():
		return false
	return player.global_position.distance_to(global_position) <= maxf(8.0, interact_range)


## 能否交谈：活着、没在做投掷/下车等占用状态、本段剧情还没播过（once_only）。
func _can_interact(player: Node2D) -> bool:
	if Global.actions_locked or not is_instance_valid(player):
		return false
	if player.get("_is_dying") == true or player.get("network_swallow_locked") == true:
		return false
	if _already_seen():
		return false
	if not _require_met():
		return false
	return _has_story_pages()


## 交互门槛：require_flag 为空 = 无条件；否则必须与 require_flag_value 一致。
func _require_met() -> bool:
	if require_flag.is_empty():
		return true
	var g: Node = get_node_or_null("/root/Global")
	if g == null or not g.has_method("has_quest_flag"):
		return false
	return bool(g.call("has_quest_flag", require_flag)) == require_flag_value


## 轻量判断有没有台词（不组装页面）：`_can_interact` 每帧都会调用，
## 不能每帧跑 `_collect_pages()` 里的字典复制与贴图 load。
func _has_story_pages() -> bool:
	if not inline_pages.is_empty():
		return true
	var key: String = _resolve_key()
	return not key.is_empty() and STORY_DATA.has_script(key)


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


func _another_story_playing() -> bool:
	for n: Node in get_tree().get_nodes_in_group("story_sequence"):
		if n != self and bool(n.get("_playing")):
			return true
	return false


func _map_root() -> Node:
	var tree: SceneTree = get_tree()
	if tree == null:
		return null
	var query: Script = load("res://script/map/map_locator.gd") as Script
	return query.call("get_map_root", tree) as Node


func _ensure_children() -> void:
	_sprite = get_node_or_null("Sprite2D") as Sprite2D
	if _sprite == null:
		_sprite = Sprite2D.new()
		_sprite.name = "Sprite2D"
		_sprite.centered = true
		add_child(_sprite)


func _refresh_sprite() -> void:
	if _sprite == null:
		return
	_sprite.texture = walk_texture
	_sprite.position = sprite_offset
	_sprite.visible = walk_texture != null
	if walk_texture == null:
		return
	_sprite.region_enabled = true
	## 踏步帧（0..2）与朝向（0..3）来自两条独立序列，可同时生效。
	var frame: int = 0
	if animated and not step_frames.is_empty():
		frame = clampi(step_frames[_step_index % step_frames.size()], 0, 2)
	var facing: int = clampi(direction, 0, 3)
	if facing_animated and not facing_frames.is_empty():
		facing = clampi(facing_frames[_facing_index % facing_frames.size()], 0, 3)
	_sprite.region_rect = WALK.region_rect(walk_texture, char_index, facing, frame)
