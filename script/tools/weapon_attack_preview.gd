extends Control

## ── 武器攻击动作序列预览（近战第一击 / 第二击 / 远程射击）──
## 物品编辑器「攻击动作预览 / 编辑」浮层左画布：按武器配置的攻击序列与每帧时长自动循环播放，
## 画角色攻击行走图帧（char_sequence[步号]）与近战武器单体动作图（melee_weapon_sprite，可按步号拖动改偏移）。
## 只负责画/播放/拖动，序列与时长由 item_editor 的右侧字段写回 WeaponData。

## 拖动近战武器单体动作图 → 偏移（像素，相对角色身体中心）
signal weapon_offset_edited(mode: String, direction: int, step: int, value: Vector2)
## 播放到新的步号
signal step_changed(step: int, total: int)

const WALK := preload("res://script/vx_walk_sheet.gd")
const SPRITE_Y: float = -16.0
const FRAME_W: int = 48
const FRAME_H: int = 64

var weapon: WeaponData = null
var character: CharacterData = null
var character_id: String = ""
## "melee" = 近战第一击 / "melee2" = 近战第二击 / "ranged" = 远程射击
var mode: String = "melee"
var direction: int = 0
var step: int = 0
var frame: int = 1
var seq: Array[int] = []
## 每步时长（毫秒）
var durations_msec: Array[int] = []
var time_msec: float = 0.0
var playing: bool = true
var zoom: float = 3.0
var font: Font = null
## 当前步的武器偏移（相对角色身体中心）
var weapon_offset: Vector2 = Vector2.ZERO
## 是否正在拖动武器
var _dragging: bool = false
var _grab: Vector2 = Vector2.ZERO
var _origin: Vector2 = Vector2.ZERO


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	focus_mode = Control.FOCUS_NONE
	_origin = Vector2(size.x * 0.5, size.y * 0.62)
	resized.connect(func():
		_origin = Vector2(size.x * 0.5, size.y * 0.62)
		queue_redraw())
	set_process(true)


## 按当前武器与模式重新解析序列/时长（item_editor 改完字段或切换模式后调用）。
func reload_from_weapon() -> void:
	seq = []
	durations_msec = []
	if weapon == null:
		queue_redraw()
		return
	var second: bool = mode == "melee2"
	match mode:
		"ranged":
			seq = weapon.attack_char_sequence.duplicate()
			for i: int in seq.size():
				durations_msec.append(maxi(10, int(round(weapon.get_attack_frame_duration(i) * 1000.0))))
		"melee2":
			seq = weapon.get_melee_attack2_char_sequence().duplicate()
			for i: int in seq.size():
				durations_msec.append(maxi(10, int(round(weapon.get_melee_attack2_frame_duration(i) * 1000.0))))
		_:
			seq = weapon.get_melee_attack_char_sequence().duplicate()
			for i: int in seq.size():
				durations_msec.append(maxi(10, int(round(weapon.get_melee_attack_frame_duration(i) * 1000.0))))
	if seq.is_empty():
		seq = []
	step = clampi(step, 0, maxi(0, seq.size() - 1))
	time_msec = float(_step_start_msec(step))
	_refresh_weapon_offset()
	queue_redraw()


func set_data(p_weapon: WeaponData, p_character: CharacterData, p_mode: String, p_direction: int) -> void:
	weapon = p_weapon
	character = p_character
	character_id = p_character.get_character_key() if p_character != null else ""
	var mode_changed: bool = p_mode != mode
	mode = p_mode
	direction = clampi(p_direction, 0, 3)
	if mode_changed:
		step = 0
		time_msec = 0.0
	reload_from_weapon()


func set_direction(p_direction: int) -> void:
	direction = clampi(p_direction, 0, 3)
	_refresh_weapon_offset()
	queue_redraw()


func set_playing(on: bool) -> void:
	playing = on
	queue_redraw()


func restart() -> void:
	time_msec = 0.0
	step = 0
	_refresh_weapon_offset()
	step_changed.emit(step, maxi(0, seq.size() - 1))
	queue_redraw()


func scrub_to(t_msec: float) -> void:
	time_msec = clampf(t_msec, 0.0, float(maxi(0, _total_msec())))
	_apply_time_to_step()
	queue_redraw()


func get_total_msec() -> int:
	return _total_msec()


func cancel_drag() -> void:
	_dragging = false


func _total_msec() -> int:
	var total: int = 0
	for d: int in durations_msec:
		total += d
	return maxi(1, total)


func _step_start_msec(idx: int) -> int:
	var acc: int = 0
	for i: int in range(mini(idx, durations_msec.size())):
		acc += durations_msec[i]
	return acc


func _step_duration(idx: int) -> int:
	if idx >= 0 and idx < durations_msec.size():
		return durations_msec[idx]
	return 100


## 按当前 time_msec 反推步号（用于拖动时间轴/播放）。
func _apply_time_to_step() -> void:
	if seq.is_empty():
		step = 0
		return
	var acc: float = 0.0
	for i: int in seq.size():
		var d: float = float(_step_duration(i))
		if time_msec < acc + d or i == seq.size() - 1:
			_set_step(i)
			return
		acc += d


func _set_time_for_step(idx: int, local_msec: float = 0.0) -> void:
	time_msec = float(_step_start_msec(idx)) + clampf(local_msec, 0.0, float(_step_duration(idx) - 1))


func _process(delta: float) -> void:
	if not playing or weapon == null or seq.is_empty():
		return
	var total: int = _total_msec()
	time_msec = fmod(time_msec + delta * 1000.0, float(total))
	if time_msec < 0.0:
		time_msec += float(total)
	_apply_time_to_step()
	queue_redraw()


func _set_step(idx: int) -> void:
	if idx == step:
		return
	step = clampi(idx, 0, maxi(0, seq.size() - 1))
	_refresh_weapon_offset()
	step_changed.emit(step, maxi(0, seq.size() - 1))


func _refresh_weapon_offset() -> void:
	if weapon == null or mode == "ranged" or character == null:
		weapon_offset = Vector2.ZERO
		return
	weapon_offset = weapon.get_melee_weapon_sprite_offset(character, direction, step, mode == "melee2")


# ═══════════════════════════════════════
# 绘制
# ═══════════════════════════════════════

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color("#1b1b1e"))
	_draw_grid()
	if weapon == null:
		_text(Vector2(16, 28), "没有可预览的武器", Color("#e2b93d"))
		return
	_draw_character()
	if mode != "ranged":
		_draw_weapon()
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


func _current_char_idx() -> int:
	if seq.is_empty():
		return 0
	return seq[clampi(step, 0, seq.size() - 1)]


func _draw_character() -> void:
	var tex: Texture2D = _char_texture()
	if tex == null:
		_text(_body_center() - Vector2(90, 0), "（无攻击/武器行走图）", Color(0.75, 0.75, 0.75))
		return
	var rect: Rect2 = WALK.region_rect(tex, _current_char_idx(), direction, frame)
	rect.position.x = clampf(rect.position.x, 0.0, maxf(0.0, float(tex.get_width()) - rect.size.x))
	rect.position.y = clampf(rect.position.y, 0.0, maxf(0.0, float(tex.get_height()) - rect.size.y))
	var dst_size: Vector2 = Vector2(FRAME_W, FRAME_H) * zoom
	var center: Vector2 = _body_center()
	draw_texture_rect_region(tex, Rect2(center - dst_size * 0.5, dst_size), rect, Color.WHITE)


func _draw_weapon() -> void:
	if weapon == null or mode == "ranged":
		return
	var second: bool = mode == "melee2"
	var tex: Texture2D = weapon.get_melee_weapon_sprite(second)
	if tex == null:
		return
	var col: int = weapon.get_melee_weapon_sprite_col(step, second)
	if col < 0:
		return
	var cell: Vector2 = Vector2(float(tex.get_width()) / 3.0, float(tex.get_height()) / 4.0)
	var src := Rect2(float(clampi(col, 0, 2)) * cell.x, float(clampi(direction, 0, 3)) * cell.y, cell.x, cell.y)
	var dst_size: Vector2 = cell * zoom
	var center: Vector2 = _body_center() + weapon_offset * zoom
	var rect := Rect2(center - dst_size * 0.5, dst_size)
	draw_texture_rect_region(tex, rect, src, Color.WHITE)
	draw_rect(rect.grow(3.0), Color(1.0, 0.85, 0.3, 0.45), false, 1.0)
	draw_circle(center, 4.0, Color(1.0, 0.85, 0.2, 0.9))


func _draw_origin() -> void:
	draw_line(_origin - Vector2(9, 0), _origin + Vector2(9, 0), Color(1, 1, 1, 0.45), 1.0)
	draw_line(_origin - Vector2(0, 9), _origin + Vector2(0, 9), Color(1, 1, 1, 0.45), 1.0)
	_text(_origin + Vector2(12, 16), "角色原点", Color(0.7, 0.7, 0.7))


func _draw_info() -> void:
	var lines: Array[String] = []
	var mode_label: String = "远程射击"
	if mode == "melee":
		mode_label = "近战第一击"
	elif mode == "melee2":
		mode_label = "近战第二击"
	lines.append("模式：%s  ·  角色：%s（%s）  方向：%s" % [
		mode_label, character.character_name if character != null else "（未设置）",
		character_id if not character_id.is_empty() else "?", ["下", "左", "右", "上"][clampi(direction, 0, 3)]])
	lines.append("步号 %d / %d  ·  char_idx=%d  ·  步时长 %d ms  ·  整段 %d ms  ·  帧=%d" % [
		step + 1, maxi(1, seq.size()), _current_char_idx(), _step_duration(step), _total_msec(), frame])
	if mode != "ranged":
		var second: bool = mode == "melee2"
		var col: int = weapon.get_melee_weapon_sprite_col(step, second)
		lines.append("武器动作图：%s  ·  列=%s  ·  偏移 (%d, %d)" % [
			(weapon.get_melee_weapon_sprite(second) != null),
			str(col) if col >= 0 else "不显示", roundi(weapon_offset.x), roundi(weapon_offset.y)])
		if second and weapon.melee_weapon_sprite_attack2 == null:
			lines.append("⚠ 没配第二击动作图 → 沿用第一击图")
		if weapon.get_melee_weapon_sprite(second) == null:
			lines.append("⚠ 没配武器单体动作图（只显示角色动作）")
	else:
		lines.append("远程攻击序列由 attack_char_sequence / attack_frame_durations 驱动")
	lines.append("缩放：%d%%（滚轮缩放）" % int(round(zoom * 100.0)))
	for i: int in range(lines.size()):
		_text(Vector2(14, 22 + i * 18), lines[i], Color(0.78, 0.78, 0.78))
	_text(Vector2(14, size.y - 14), "拖动武器动作图调整偏移（相对角色身体中心）", Color(0.62, 0.62, 0.62))


func _char_texture() -> Texture2D:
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


func _text(pos: Vector2, text: String, color: Color) -> void:
	draw_string(_font(), pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, color)


func _font() -> Font:
	return font if font != null else ThemeDB.fallback_font


# ═══════════════════════════════════════
# 输入
# ═══════════════════════════════════════

func _weapon_rect() -> Rect2:
	if weapon == null or mode == "ranged":
		return Rect2()
	var tex: Texture2D = weapon.get_melee_weapon_sprite(mode == "melee2")
	if tex == null:
		return Rect2()
	var cell: Vector2 = Vector2(float(tex.get_width()) / 3.0, float(tex.get_height()) / 4.0) * zoom
	return Rect2(_body_center() + weapon_offset * zoom - cell * 0.5, cell)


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
				if mode != "ranged" and _weapon_rect().grow(8.0).has_point(mb.position):
					_dragging = true
					_grab = mb.position - (_body_center() + weapon_offset * zoom)
					accept_event()
			else:
				_dragging = false
	elif event is InputEventMouseMotion and _dragging:
		var mm := event as InputEventMouseMotion
		var world: Vector2 = (mm.position - _grab - _body_center()) / zoom
		var value: Vector2 = Vector2(roundf(world.x), roundf(world.y))
		value.x = clampf(value.x, -512.0, 512.0)
		value.y = clampf(value.y, -512.0, 512.0)
		if value != weapon_offset:
			weapon_offset = value
			queue_redraw()
			weapon_offset_edited.emit(mode, direction, step, value)
		accept_event()
