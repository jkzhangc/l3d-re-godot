@tool
class_name TileRegionHider extends Node2D

## ── 架构定位 ──
## 系统：关卡机关（图块遮罩 / 隐藏层）｜ 层：玩法（Node2D，@tool）
## 联机：纯本地视觉；不做网络同步（各端场景一致，表现自然一致）
## 职责：在「玩家进入指定世界矩形」或「任务 flag 满足」时，隐藏指定的 TileMapLayer
##       或它的指定格子范围（如死亡岛第三关后院「一个房间内遮罩」）。
## 依赖：Players（玩家位置）、Global（quest flag）
##
## 【为什么不是 Area2D】
## 项目里玩家物理层/掩码在不同场景有差异，Area2D 的 body_entered 曾静默失效
## （story_sequence 同类问题）。这里直接用「玩家坐标 ∈ trigger_rect」判定，稳定。

enum TriggerMode {
	PLAYER_INSIDE,   ## 玩家进入 trigger_rect 时隐藏
	FLAG,            ## quest flag 为 true 时隐藏
}

enum HideMode {
	LAYER,   ## 隐藏整个 TileMapLayer（visible = false；碰撞保留）
	REGION,  ## 擦掉 hide_region 里的格子（视觉 + 碰撞都消失；可恢复）
}

const C_TRIGGER := Color(0.3, 0.8, 1.0, 0.35)
const C_REGION := Color(1.0, 0.6, 0.2, 0.35)

@export_group("目标")
## 要隐藏的 TileMapLayer（NodePath，相对本节点）。
@export var target_layer_path: NodePath = NodePath("../一个房间内遮罩")
## LAYER = 整层 visible=false；REGION = 擦掉 hide_region 的格子。
@export var hide_mode: HideMode = HideMode.LAYER
## REGION 模式下要擦掉的格子范围（size=0 时用目标层整张已用区域）。
@export var hide_region: Rect2i = Rect2i(0, 0, 0, 0):
	set(v):
		hide_region = v
		queue_redraw()

@export_group("触发")
@export var trigger_mode: TriggerMode = TriggerMode.PLAYER_INSIDE
## 玩家进入这个世界矩形（像素）时隐藏。
@export var trigger_rect: Rect2 = Rect2(0, 0, 256, 256):
	set(v):
		trigger_rect = v
		queue_redraw()
## FLAG 模式使用的 quest flag 名。
@export var trigger_flag: String = ""
## 玩家离开 trigger_rect 时是否恢复显示（默认否：进过一次就永久显示内部）。
@export var restore_on_exit: bool = false
## 一开局就隐藏（例如存档恢复后的静态状态；flag 模式会再按 flag 校正）。
@export var hide_on_start: bool = false
## 整层隐藏/显示的淡入淡出时长（秒；0 = 瞬间切换）。
## ⚠ 只对 LAYER 模式生效：REGION 模式逐格擦除，无法按格做 alpha 过渡。
@export_range(0.0, 3.0, 0.05) var fade_duration: float = 0.35

@export_group("遮挡层级")
## 房顶/室内遮罩必须压过人物，不能跟普通装饰一样按 Y 排序。
## 关闭时保留目标层原有层级（用于普通图块显隐，而不是遮罩）。
@export var draw_above_characters: bool = true
## 世界 canvas 的绝对 Z 层级；人物当前为 1，默认 10，不会盖住独立 CanvasLayer 的 UI。
@export_range(-4096, 4096, 1) var cover_z_index: int = 10

var _target: TileMapLayer = null
var _hidden: bool = false
var _snapshot: Array[Dictionary] = []
var _tween: Tween = null


func _ready() -> void:
	_resolve_target()
	queue_redraw()
	if hide_on_start:
		_apply_hide()
	if Engine.is_editor_hint():
		set_process(false)
		return
	if trigger_mode == TriggerMode.FLAG and not trigger_flag.is_empty():
		var g: Node = get_node_or_null("/root/Global")
		if g != null:
			if g.has_signal("quest_flag_changed"):
				g.connect("quest_flag_changed", _on_quest_flag_changed)
			if g.has_method("has_quest_flag") and bool(g.call("has_quest_flag", trigger_flag)):
				_apply_hide()
			elif not hide_on_start and restore_on_exit:
				_apply_show()
	set_process(trigger_mode == TriggerMode.PLAYER_INSIDE)


func _process(_delta: float) -> void:
	## ⚠ 编辑器里 @tool 脚本会跑 _process，而 autoload `Players` 是占位实例
	## （调用会报 "Attempt to call a method on a placeholder instance"）。
	if Engine.is_editor_hint():
		return
	var player: Node2D = Players.get_local_entity() as Node2D
	if not is_instance_valid(player):
		return
	var inside: bool = trigger_rect.has_point(player.global_position)
	if inside and not _hidden:
		_apply_hide()
	elif not inside and _hidden and restore_on_exit:
		_apply_show()


func _on_quest_flag_changed(flag_name: String, value: bool) -> void:
	if flag_name != trigger_flag:
		return
	if value:
		_apply_hide()
	elif restore_on_exit:
		_apply_show()


func _resolve_target() -> void:
	_target = get_node_or_null(target_layer_path) as TileMapLayer
	if _target == null:
		push_warning("[TileRegionHider] 找不到目标 TileMapLayer：%s（%s）" % [target_layer_path, name])
		return
	## 绝对 Z + 关闭 Y 排序：遮罩必须整层覆盖人物，而不是逐格与人物交错。
	if draw_above_characters:
		_target.z_as_relative = false
		_target.z_index = cover_z_index
		_target.y_sort_enabled = false


func _apply_hide() -> void:
	if _hidden:
		return
	if _target == null:
		_resolve_target()
	if _target == null:
		return
	if hide_mode == HideMode.LAYER:
		if Engine.is_editor_hint() or fade_duration <= 0.0:
			_target.visible = false
			_target.modulate.a = 1.0
		else:
			_kill_tween()
			_target.visible = true
			_target.modulate.a = 1.0
			_tween = create_tween()
			_tween.tween_property(_target, "modulate:a", 0.0, fade_duration)
			_tween.finished.connect(func():
				if _hidden and _target != null:
					_target.visible = false)
	else:
		_snapshot.clear()
		var region: Rect2i = hide_region
		if region.size.x <= 0 or region.size.y <= 0:
			region = _target.get_used_rect()
		for y: int in range(region.position.y, region.end.y):
			for x: int in range(region.position.x, region.end.x):
				var cell := Vector2i(x, y)
				var source: int = _target.get_cell_source_id(cell)
				if source < 0:
					continue
				_snapshot.append({
					"cell": cell,
					"source": source,
					"atlas": _target.get_cell_atlas_coords(cell),
					"alternative": _target.get_cell_alternative_tile(cell),
				})
				_target.erase_cell(cell)
	_hidden = true


func _apply_show() -> void:
	if not _hidden:
		return
	if _target == null:
		return
	if hide_mode == HideMode.LAYER:
		if Engine.is_editor_hint() or fade_duration <= 0.0:
			_target.visible = true
			_target.modulate.a = 1.0
		else:
			_kill_tween()
			_target.visible = true
			_target.modulate.a = 0.0
			_tween = create_tween()
			_tween.tween_property(_target, "modulate:a", 1.0, fade_duration)
	else:
		for entry: Dictionary in _snapshot:
			_target.set_cell(entry["cell"], int(entry["source"]),
				entry["atlas"], int(entry["alternative"]))
		_snapshot.clear()
	_hidden = false


func _kill_tween() -> void:
	if _tween != null and _tween.is_valid():
		_tween.kill()
	_tween = null


func _draw() -> void:
	## 编辑器里可视化触发矩形与隐藏区域（世界坐标）。
	if not Engine.is_editor_hint():
		return
	draw_rect(trigger_rect, C_TRIGGER, false, 2.0)
	if hide_mode == HideMode.LAYER:
		return
	var region: Rect2i = hide_region
	if region.size.x <= 0 or region.size.y <= 0:
		return
	draw_rect(Rect2(Vector2(region.position) * 32.0, Vector2(region.size) * 32.0), C_REGION, false, 2.0)
