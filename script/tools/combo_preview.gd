extends Control

## ── 连段动作图预览（物品编辑器工具）──
## 左画布：角色行走图（按 char_sequence 当前帧 × 方向）+ 本段斩击图集（fx_sheet / fx_fire_sheet，
## 按方向取行、按 fx_frames 取列），两者都以「角色身体中心（原点 + (0,-16)）」为基准，
## 与游戏内 `player_sakuya_service._spawn_sheet_fx` 的定位公式一致（玩家坐标 + (0,-16) + fx_offset）。
## 偏移按「图集帧」逐帧独立（stage.fx_frame_offsets，与 fx_frames 同下标；没配的帧回退 fx_offset）。
## 拖动图集只改当前帧的偏移，发 `offset_edited(frame_index, value)` 由 item_editor 写回
## MeleeComboStage.fx_frame_offsets。这里只负责画和拖，不直接改资源。

signal offset_edited(frame_index: int, value: Vector2)

const WALK := preload("res://script/vx_walk_sheet.gd")
const SPRITE_Y: float = -16.0
const FRAME_W: int = 48
const FRAME_H: int = 64

var weapon: WeaponData = null
var stage: MeleeComboStage = null
var character: CharacterData = null
var direction: int = 0
var frame_index: int = 0
var char_index: int = 0
var use_fire: bool = false
## 统一兜底偏移（stage.fx_offset）：某帧在 frame_offsets 里没有条目时用它。
var offset: Vector2 = Vector2.ZERO
## 逐帧偏移（与 fx_frames 同下标，stage.fx_frame_offsets 的引用/拷贝）。
var frame_offsets: Array = []
var zoom: float = 3.0
var playing: bool = false
var font: Font = null

var _dragging: bool = false
var _grab: Vector2 = Vector2.ZERO
var _origin: Vector2 = Vector2.ZERO
var _play_t: float = 0.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	focus_mode = Control.FOCUS_NONE
	set_process(false)
	_origin = Vector2(size.x * 0.5, size.y * 0.62)
	resized.connect(func():
		_origin = Vector2(size.x * 0.5, size.y * 0.62)
		queue_redraw())


func set_preview(p_weapon: WeaponData, p_stage: MeleeComboStage, p_character: CharacterData,
		p_direction: int, p_frame_index: int, p_char_index: int, p_use_fire: bool,
		p_offset: Vector2, p_frame_offsets: Array = []) -> void:
	weapon = p_weapon
	stage = p_stage
	character = p_character
	direction = clampi(p_direction, 0, 3)
	frame_index = maxi(0, p_frame_index)
	char_index = maxi(0, p_char_index)
	use_fire = p_use_fire
	offset = p_offset
	frame_offsets = p_frame_offsets
	queue_redraw()


func cancel_drag() -> void:
	_dragging = false


func set_playing(on: bool) -> void:
	playing = on
	_play_t = 0.0
	set_process(on)
	queue_redraw()


func _process(delta: float) -> void:
	if not playing:
		return
	_play_t += delta * 1000.0
	queue_redraw()


# ═══════════════════════════════════════
# 绘制
# ═══════════════════════════════════════

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color("#1b1b1e"))
	_draw_grid()
	if stage == null:
		_text(Vector2(16, 28), "没有可预览的连段", Color("#e2b93d"))
		return
	_draw_character()
	_draw_fx()
	_draw_origin()
	_draw_info()


func _draw_grid() -> void:
	var step_px: float = 16.0 * zoom
	var col := Color(1, 1, 1, 0.035)
	var x: float = fposmod(_origin.x, step_px)
	while x < size.x:
		draw_line(Vector2(x, 0), Vector2(x, size.y), col, 1.0)
		x += step_px
	var y: float = fposmod(_origin.y, step_px)
	while y < size.y:
		draw_line(Vector2(0, y), Vector2(size.x, y), col, 1.0)
		y += step_px


func _body_center() -> Vector2:
	return _origin + Vector2(0, SPRITE_Y) * zoom


func _fx_texture() -> Texture2D:
	if stage == null:
		return null
	if use_fire and stage.fx_fire_sheet != null:
		return stage.fx_fire_sheet
	return stage.fx_sheet


func _fx_frames() -> Array:
	if stage == null or stage.fx_frames.is_empty():
		return []
	return stage.fx_frames


## 当前显示的图集帧下标（fx_frames 的下标；自动播放时随时间推进）。
func _cur_fx_step() -> int:
	var frames: Array = _fx_frames()
	if frames.is_empty():
		return 0
	var i: int = frame_index
	if playing:
		i = int(_play_t / float(maxi(1, stage.fx_frame_msec)))
	return clampi(i, 0, frames.size() - 1)


func _cur_fx_col() -> int:
	var frames: Array = _fx_frames()
	if frames.is_empty():
		return 0
	return int(frames[_cur_fx_step()])


## 当前帧的偏移：该帧有独立条目就用它，否则回退统一 fx_offset。
func _cur_offset() -> Vector2:
	var step: int = _cur_fx_step()
	if step >= 0 and step < frame_offsets.size() and frame_offsets[step] is Vector2:
		return frame_offsets[step] as Vector2
	return offset


func _cur_char_idx() -> int:
	if stage == null:
		return char_index
	var seq: Array = stage.char_sequence
	if seq.is_empty():
		return char_index
	var i: int = char_index
	if playing:
		i = int(_play_t / float(maxi(1, stage.char_frame_msec)))
	return int(seq[clampi(i, 0, seq.size() - 1)])


func _walk_texture() -> Texture2D:
	if stage != null and stage.walk_texture != null:
		return stage.walk_texture
	if weapon == null:
		return null
	if character != null:
		var atk: Texture2D = weapon.get_attack_walk_texture(character)
		if atk != null:
			return atk
		var t: Texture2D = character.get_weapon_walk_texture(weapon.weapon_state_name)
		if t != null:
			return t
	return weapon.weapon_walk_texture


func _draw_character() -> void:
	var tex: Texture2D = _walk_texture()
	if tex == null:
		return
	var src: Rect2 = WALK.region_rect(tex, _cur_char_idx(), direction, 1)
	src.position.x = clampf(src.position.x, 0.0, maxf(0.0, float(tex.get_width()) - src.size.x))
	src.position.y = clampf(src.position.y, 0.0, maxf(0.0, float(tex.get_height()) - src.size.y))
	var dst_size: Vector2 = Vector2(FRAME_W, FRAME_H) * zoom
	var center: Vector2 = _body_center()
	draw_texture_rect_region(tex, Rect2(center - dst_size * 0.5, dst_size), src, Color.WHITE)


func _fx_rect() -> Rect2:
	var tex: Texture2D = _fx_texture()
	var center: Vector2 = _body_center() + _cur_offset() * zoom
	if tex == null or stage == null:
		return Rect2(center - Vector2(16, 16) * zoom * 0.5, Vector2(16, 16) * zoom)
	var cols: int = maxi(1, stage.fx_cols)
	var rows: int = maxi(1, stage.fx_rows)
	var cell: Vector2 = Vector2(float(tex.get_width()) / float(cols), float(tex.get_height()) / float(rows))
	var dst_size: Vector2 = cell * zoom
	return Rect2(center - dst_size * 0.5, dst_size)


func _draw_fx() -> void:
	var tex: Texture2D = _fx_texture()
	var cur_off: Vector2 = _cur_offset()
	if tex == null or stage == null:
		var c: Vector2 = _body_center() + cur_off * zoom
		draw_circle(c, 5.0, Color(0.55, 0.55, 0.6, 0.8))
		_text(c + Vector2(10, -8), "无图集 (本帧偏移 %d, %d)" % [roundi(cur_off.x), roundi(cur_off.y)],
			Color(0.72, 0.72, 0.75))
		return
	var cols: int = maxi(1, stage.fx_cols)
	var rows: int = maxi(1, stage.fx_rows)
	var cell: Vector2 = Vector2(float(tex.get_width()) / float(cols), float(tex.get_height()) / float(rows))
	var col: int = clampi(_cur_fx_col(), 0, cols - 1)
	var row: int = clampi(direction, 0, rows - 1)
	var src := Rect2(float(col) * cell.x, float(row) * cell.y, cell.x, cell.y)
	var rect: Rect2 = _fx_rect()
	draw_texture_rect_region(tex, rect, src, Color.WHITE)
	draw_rect(rect, Color(1.0, 0.85, 0.3, 0.55), false, 1.0)
	var c2: Vector2 = _body_center() + cur_off * zoom
	draw_line(_body_center(), c2, Color(1.0, 0.85, 0.2, 0.3), 1.5)
	draw_circle(c2, 3.5, Color(1.0, 0.88, 0.12, 0.9))
	_text(Vector2(rect.position.x, rect.position.y - 6.0),
		"图集帧%d 偏移 (%d, %d)" % [_cur_fx_step() + 1, roundi(cur_off.x), roundi(cur_off.y)],
		Color(1.0, 0.9, 0.4))


func _draw_origin() -> void:
	draw_line(_origin - Vector2(9, 0), _origin + Vector2(9, 0), Color(1, 1, 1, 0.45), 1.0)
	draw_line(_origin - Vector2(0, 9), _origin + Vector2(0, 9), Color(1, 1, 1, 0.45), 1.0)
	_text(_origin + Vector2(12, 16), "角色原点（脚底）", Color(0.7, 0.7, 0.7))


func _draw_info() -> void:
	var lines: Array[String] = []
	var st: String = weapon.item_name if weapon != null else "（未知武器）"
	lines.append("武器：%s   方向：%s" % [st, ["下", "左", "右", "上"][clampi(direction, 0, 3)]])
	var tex: Texture2D = _fx_texture()
	var sheet_name: String = "（未配图集）"
	if tex != null:
		sheet_name = tex.resource_path.get_file() if not tex.resource_path.is_empty() else "内嵌图集"
	lines.append("图集：%s   %d列×%d行   %s" % [sheet_name, maxi(1, stage.fx_cols), maxi(1, stage.fx_rows),
		"炎图" if use_fire else "普通"])
	var frames: Array = _fx_frames()
	var col: int = _cur_fx_col()
	var seq: Array = stage.char_sequence
	lines.append("图集帧：%d/%d（列 %d）   角色动作：idx=%d（%d/%d）" % [
		clampi(frame_index, 0, maxi(0, frames.size() - 1)) + 1, maxi(1, frames.size()), col,
		_cur_char_idx(), clampi(char_index, 0, maxi(0, seq.size() - 1)) + 1, maxi(1, seq.size())])
	var cur_off: Vector2 = _cur_offset()
	var own: bool = _cur_fx_step() < frame_offsets.size() and frame_offsets[_cur_fx_step()] is Vector2
	lines.append("本帧偏移：(%d, %d) %s   缩放：%d%%（滚轮缩放）" % [roundi(cur_off.x), roundi(cur_off.y),
		"独立" if own else "沿用 fx_offset", int(round(zoom * 100.0))])
	lines.append("动作 %dms / 图集帧 %dms / 起手 %dms" % [stage.total_msec, stage.fx_frame_msec,
		stage.startup_msec])
	for i: int in range(lines.size()):
		_text(Vector2(14, 22 + i * 18), lines[i], Color(0.78, 0.78, 0.78))
	_text(Vector2(14, size.y - 14), "拖动图集调整当前帧的独立偏移（相对角色身体中心）", Color(0.62, 0.62, 0.62))


func _text(pos: Vector2, text: String, color: Color) -> void:
	draw_string(_font(), pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, color)


func _font() -> Font:
	return font if font != null else ThemeDB.fallback_font


# ═══════════════════════════════════════
# 输入
# ═══════════════════════════════════════

func _hit(p: Vector2) -> bool:
	var r: Rect2 = _fx_rect()
	if r.size.x >= 24.0 or r.size.y >= 24.0:
		return r.grow(6.0).has_point(p)
	return p.distance_to(_body_center() + _cur_offset() * zoom) <= 18.0


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			zoom = clampf(zoom * 1.15, 1.0, 6.0)
			queue_redraw()
			accept_event()
			return
		if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			zoom = clampf(zoom / 1.15, 1.0, 6.0)
			queue_redraw()
			accept_event()
			return
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				if _hit(mb.position):
					_dragging = true
					_grab = mb.position - (_body_center() + _cur_offset() * zoom)
					accept_event()
			else:
				_dragging = false
	elif event is InputEventMouseMotion and _dragging:
		_drag_to((event as InputEventMouseMotion).position - _grab)
		accept_event()


func _drag_to(screen: Vector2) -> void:
	var world: Vector2 = (screen - _body_center()) / zoom
	var value := Vector2(roundf(world.x), roundf(world.y))
	value.x = clampf(value.x, -512.0, 512.0)
	value.y = clampf(value.y, -512.0, 512.0)
	if value == _cur_offset():
		return
	offset_edited.emit(_cur_fx_step(), value)
