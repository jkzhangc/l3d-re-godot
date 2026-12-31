extends Control

## ── 搓招连段（ショウダウン）节奏 / 动作预览（物品编辑器工具）──
## 左侧画布：上方时间轴（蓄势段 + 各段命中时刻 + 当前播放头），下方按当前时间播放
## 咲夜双持姿态（咲夜セット近接武器B 近接武器B idx 6→7→3…）与 4×4 斩击图集（赤姫ショウダウン）。
## 时间全部来自 SHOWDOWN_CONFIG：startup_msec / hit_interval_msec / total_msec（与运行期
## player_sakuya_service._start_showdown / _play_showdown_visuals 同一套取值与兜底）。
## 只负责画与播放，不改资源；字段由 item_editor 的编辑面板写回 SHOWDOWN_CONFIG。

signal time_updated(t_msec: float)

const SHOWDOWN_CONFIG := preload("res://script/showdown_config.gd")
const WALK := preload("res://script/vx_walk_sheet.gd")
const SPRITE_Y: float = -16.0
const FRAME_W: int = 48
const FRAME_H: int = 64
## 与 player_sakuya_service._play_showdown_visuals 一致的表现序列
const POSE_SEQ: Array[int] = [6, 7, 7, 3, 3, 0]
const POSE_FRAME_MSEC: int = 140
const FX_FRAMES: Array[int] = [0, 0, 1, 1, 2, 2, 3, 3]
const FX_COLS: int = 4
const FX_ROWS: int = 4
const FX_FRAME_MSEC: int = 135

var config: SHOWDOWN_CONFIG = null
var character: CharacterData = null
var direction: int = 0
var time_msec: float = 0.0
var playing: bool = true
var zoom: float = 2.0
var font: Font = null

var _origin: Vector2 = Vector2.ZERO


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	focus_mode = Control.FOCUS_NONE
	_origin = Vector2(size.x * 0.5, size.y * 0.72)
	resized.connect(func():
		_origin = Vector2(size.x * 0.5, size.y * 0.72)
		queue_redraw())
	set_process(true)


func set_data(p_config: SHOWDOWN_CONFIG, p_character: CharacterData, p_direction: int) -> void:
	config = p_config
	character = p_character
	direction = clampi(p_direction, 0, 3)
	queue_redraw()


func set_direction(p_direction: int) -> void:
	direction = clampi(p_direction, 0, 3)
	queue_redraw()


func set_playing(on: bool) -> void:
	playing = on
	queue_redraw()


func scrub_to(t: float) -> void:
	var full: float = float(_full_msec())
	time_msec = clampf(t, 0.0, full)
	queue_redraw()


func restart() -> void:
	time_msec = 0.0
	queue_redraw()


func _process(delta: float) -> void:
	if not playing or config == null:
		return
	var full: float = maxf(1.0, float(_full_msec()))
	time_msec = fmod(time_msec + delta * 1000.0, full)
	time_updated.emit(time_msec)
	queue_redraw()


# ═══════════════════════════════════════
# 时间参数（与运行期同一口径）
# ═══════════════════════════════════════

func _startup() -> int:
	return maxi(0, config.startup_msec) if config != null else 800


func _interval() -> int:
	return maxi(1, config.hit_interval_msec) if config != null else 220


func _count() -> int:
	return config.get_hit_count() if config != null else 6


func _full_msec() -> int:
	if config == null:
		return 800 + 1450
	return maxi(1, config.get_full_duration_msec())


func _hit_time_ms(i: int) -> int:
	return _startup() + i * _interval()


# ═══════════════════════════════════════
# 绘制
# ═══════════════════════════════════════

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color("#1b1b1e"))
	if config == null:
		_text(Vector2(16, 28), "没有搓招连段配置", Color("#e2b93d"))
		return
	_draw_timeline(Rect2(16, 14, size.x - 32, 132))
	_draw_stage()
	_draw_info()


func _draw_timeline(area: Rect2) -> void:
	var full: float = float(_full_msec())
	var startup: int = _startup()
	var interval: int = _interval()
	var count: int = _count()
	_text(area.position + Vector2(0, -2), "时间轴（总长 %d ms = 前摇 %d + 收招 %d）" % [int(full), startup, full - startup],
		Color(0.85, 0.85, 0.85))
	var bar := Rect2(area.position + Vector2(0, 26), Vector2(area.size.x, 46))
	draw_rect(bar, Color("#26262b"))
	## 前摇段（蓄势）：半透明橙；之后收招段：暗红
	var x_startup: float = bar.position.x + bar.size.x * clampf(float(startup) / full, 0.0, 1.0)
	draw_rect(Rect2(bar.position, Vector2(x_startup - bar.position.x, bar.size.y)), Color(0.85, 0.55, 0.2, 0.32))
	draw_rect(Rect2(Vector2(x_startup, bar.position.y), Vector2(bar.end.x - x_startup, bar.size.y)),
		Color(0.8, 0.25, 0.25, 0.20))
	draw_line(Vector2(x_startup, bar.position.y), Vector2(x_startup, bar.end.y), Color(1.0, 0.62, 0.2, 0.95), 2.0)
	_text(Vector2(bar.position.x + 4, bar.position.y - 4), "蓄势/前摇 %d ms（可被受击打断）" % startup, Color(0.95, 0.7, 0.35))
	for i: int in count:
		var t: float = float(_hit_time_ms(i))
		var x: float = bar.position.x + bar.size.x * clampf(t / full, 0.0, 1.0)
		var col: Color = Color(1.0, 0.35, 0.35, 0.95) if i == count - 1 else Color(1.0, 0.82, 0.35, 0.9)
		draw_line(Vector2(x, bar.position.y - 2), Vector2(x, bar.end.y + 2), col, 2.0)
		draw_circle(Vector2(x, bar.position.y + bar.size.y * 0.5), 5.0 if i == count - 1 else 4.0, col)
		## 标签交错两行，段数多时也不会横向叠成一团
		var ly: float = bar.end.y + (15 if i % 2 == 0 else 29)
		_text(Vector2(x - 8, ly), "%d×%s" % [i + 1, _fmt_mult(config.get_damage_mult(i))],
			col if i == count - 1 else Color(0.85, 0.82, 0.7))
	## 当前时间播放头
	var cur_x: float = bar.position.x + bar.size.x * clampf(time_msec / full, 0.0, 1.0)
	draw_line(Vector2(cur_x, bar.position.y - 6), Vector2(cur_x, bar.end.y + 6), Color.WHITE, 2.0)
	draw_rect(Rect2(bar.position, Vector2(cur_x - bar.position.x, bar.size.y)), Color(1, 1, 1, 0.10))
	_text(Vector2(bar.position.x, bar.end.y + 46), "t = %d ms" % roundi(time_msec), Color.WHITE)
	## 命中闪光提示：播放头刚跨过某段命中时刻
	var flash: int = -1
	for i: int in count:
		var dt: float = time_msec - float(_hit_time_ms(i))
		if dt >= 0.0 and dt <= 110.0:
			flash = i
	if flash >= 0:
		var txt: String = "命中 第 %d 段  ×%.2f" % [flash + 1, config.get_damage_mult(flash)]
		_text(Vector2(bar.position.x + 110, bar.end.y + 46), txt, Color(1.0, 0.55, 0.4))


func _fmt_mult(m: float) -> String:
	if absf(m - roundf(m)) < 0.005:
		return "%d" % roundi(m)
	return "%.1f" % m


func _body_center() -> Vector2:
	return _origin + Vector2(0, SPRITE_Y) * zoom


func _draw_stage() -> void:
	## 轻微网格（与连段预览同款）
	var step_px: float = 16.0 * zoom
	var col := Color(1, 1, 1, 0.035)
	var x: float = fposmod(_origin.x, step_px)
	while x < size.x:
		draw_line(Vector2(x, 160), Vector2(x, size.y - 26), col, 1.0)
		x += step_px
	var y: float = 160.0
	while y < size.y - 26:
		draw_line(Vector2(0, y), Vector2(size.x, y), col, 1.0)
		y += step_px
	_draw_character()
	_draw_fx()
	draw_line(_origin - Vector2(9, 0), _origin + Vector2(9, 0), Color(1, 1, 1, 0.45), 1.0)
	draw_line(_origin - Vector2(0, 9), _origin + Vector2(0, 9), Color(1, 1, 1, 0.45), 1.0)
	_text(_origin + Vector2(12, 16), "角色原点", Color(0.7, 0.7, 0.7))


func _pose_sequence() -> Array[int]:
	if config != null and not config.char_sequence.is_empty():
		return config.char_sequence
	return POSE_SEQ


func _pose_frame_msec() -> int:
	return maxi(1, config.char_frame_msec) if config != null else POSE_FRAME_MSEC


func _fx_frames() -> Array[int]:
	if config != null and not config.fx_frames.is_empty():
		return config.fx_frames
	return FX_FRAMES


func _fx_cols() -> int:
	return maxi(1, config.fx_cols) if config != null else FX_COLS


func _fx_rows() -> int:
	return maxi(1, config.fx_rows) if config != null else FX_ROWS


func _fx_frame_msec() -> int:
	return maxi(1, config.fx_frame_msec) if config != null else FX_FRAME_MSEC


func _char_key() -> String:
	return character.get_character_key() if character != null else ""


func _draw_character() -> void:
	var seq: Array[int] = _pose_sequence()
	var pose_i: int = int(time_msec / float(_pose_frame_msec()))
	if config == null or config.char_loop:
		pose_i = pose_i % seq.size()
	else:
		pose_i = mini(pose_i, seq.size() - 1)
	## 多重行走图（walk_sheets + char_frame_sheets）：按当前帧取对应那张。
	var tex: Texture2D = _pose_texture()
	var frame_texs: Array = []
	if config != null:
		frame_texs = config.get_walk_frame_textures(tex, seq.size())
	if pose_i < frame_texs.size() and frame_texs[pose_i] is Texture2D:
		tex = frame_texs[pose_i] as Texture2D
	if tex == null:
		return
	var char_idx: int = seq[pose_i]
	var rect: Rect2 = WALK.region_rect(tex, char_idx, direction, 1)
	rect.position.x = clampf(rect.position.x, 0.0, maxf(0.0, float(tex.get_width()) - rect.size.x))
	rect.position.y = clampf(rect.position.y, 0.0, maxf(0.0, float(tex.get_height()) - rect.size.y))
	var dst_size: Vector2 = Vector2(FRAME_W, FRAME_H) * zoom
	var center: Vector2 = _body_center()
	draw_texture_rect_region(tex, Rect2(center - dst_size * 0.5, dst_size), rect, Color.WHITE)
	var sheet_note: String = ""
	if config != null and not config.walk_sheets.is_empty():
		var si: int = 0
		if pose_i < config.char_frame_sheets.size():
			si = clampi(config.char_frame_sheets[pose_i], 0, config.walk_sheets.size() - 1)
		sheet_note = " · 行走图 %d/%d" % [si + 1, config.walk_sheets.size()]
	_text(Vector2(14, 182), "角色动作 idx=%d（第%d/%d步 · 每帧 %d ms%s）" % [
		char_idx, pose_i + 1, seq.size(), _pose_frame_msec(), sheet_note], Color(0.72, 0.72, 0.75))


func _draw_fx() -> void:
	if config != null and config.has_fx_cycle():
		_draw_fx_cycle()
		return
	var tex: Texture2D = _fx_texture()
	if tex == null:
		return
	var frames: Array[int] = _fx_frames()
	var fx_i: int = int(time_msec / float(_fx_frame_msec()))
	if config == null or config.fx_loop:
		fx_i = fx_i % frames.size()
	else:
		fx_i = mini(fx_i, frames.size() - 1)
	var fcols: int = _fx_cols()
	var frows: int = _fx_rows()
	var col: int = clampi(frames[fx_i], 0, fcols - 1)
	var row: int = clampi(direction, 0, frows - 1)
	var cell: Vector2 = Vector2(float(tex.get_width()) / float(fcols), float(tex.get_height()) / float(frows))
	var src := Rect2(float(col) * cell.x, float(row) * cell.y, cell.x, cell.y)
	var dst_size: Vector2 = cell * zoom
	var off: Vector2 = config.get_fx_offset(_char_key(), direction, fx_i) if config != null else Vector2.ZERO
	var center: Vector2 = _body_center() + off * zoom
	var dst := Rect2(center - dst_size * 0.5, dst_size)
	draw_texture_rect_region(tex, dst, src, Color.WHITE)
	draw_rect(dst, Color(1.0, 0.85, 0.3, 0.35), false, 1.0)
	_text(Vector2(size.x - 250, 182), "斬击图集 %d×%d 列%d 偏移(%d,%d) 每帧 %d ms" % [
		fcols, frows, col, roundi(off.x), roundi(off.y), _fx_frame_msec()], Color(1.0, 0.9, 0.45))


func _draw_info() -> void:
	var lines: Array[String] = []
	lines.append("方向：%s   缩放：%d%%" % [["下", "左", "右", "上"][clampi(direction, 0, 3)], int(round(zoom * 100.0))])
	lines.append("半径 %d px · 末段击退 %d / 硬直 %.2fs · 每段硬直 %.2fs" % [
		roundi(config.radius), roundi(config.knockback), config.knockback_stun, config.stun])
	for i: int in range(lines.size()):
		_text(Vector2(14, size.y - 28 + i * 14), lines[i], Color(0.66, 0.66, 0.66))


func _pose_texture() -> Texture2D:
	if config != null and config.walk_texture != null:
		return config.walk_texture
	if character != null and character.sakuya_showdown_pose_texture != null:
		return character.sakuya_showdown_pose_texture
	return load("res://art/Characters/咲夜セット近接武器B.png") as Texture2D


func _fx_texture() -> Texture2D:
	if config != null and config.fx_sheet != null:
		return config.fx_sheet
	if character != null and character.sakuya_showdown_fx_sheet != null:
		return character.sakuya_showdown_fx_sheet
	return load("res://art/WeaponAttack/赤姫ショウダウン(剣)/赤姫ショウダウン(剣)_attack1.png") as Texture2D


func _text(pos: Vector2, text: String, color: Color) -> void:
	draw_string(_font(), pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, color)


func _font() -> Font:
	return font if font != null else ThemeDB.fallback_font


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			zoom = clampf(zoom * 1.15, 1.0, 6.0)
			queue_redraw()
			accept_event()
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			zoom = clampf(zoom / 1.15, 1.0, 6.0)
			queue_redraw()
			accept_event()

## 多图集轮换（ShowdownConfig.fx_entries）：按时间找当前段命中的条目并逐条绘制。
func _draw_fx_cycle() -> void:
	var t: int = roundi(time_msec)
	var count: int = _count()
	var info: Array[String] = []
	for i: int in count:
		var hit_t: int = _hit_time_ms(i)
		if t < hit_t:
			continue
		var entries: Array = config.get_fx_entries_for_hit(i)
		for ei: int in entries.size():
			var e: Resource = entries[ei] as Resource
			if e == null:
				continue
			var st_t: int = hit_t + maxi(0, int(e.get("delay_msec")))
			if t < st_t:
				continue
			var elapsed: int = t - st_t
			var ttl: int = int(e.call("get_ttl_msec"))
			if ttl > 0 and elapsed >= ttl:
				continue
			_draw_fx_entry(e, elapsed)
			var nm: String = "默认图集"
			var tex: Texture2D = e.get("sheet") as Texture2D
			if tex != null and not tex.resource_path.is_empty():
				nm = tex.resource_path.get_file()
			info.append("第%d段→%s" % [i + 1, nm])
	if info.is_empty():
		_text(Vector2(14, size.y - 48), "轮换图集：当前时刻无条目（等第 1 段命中）", Color(0.6, 0.6, 0.65))
		return
	_text(Vector2(14, size.y - 48), "轮换图集：%s" % " / ".join(info), Color(1.0, 0.9, 0.45))


## 画单条轮换条目（时间 elapsed = 相对该条目开始出现的毫秒）。
func _draw_fx_entry(e: Resource, elapsed: int) -> void:
	var tex: Texture2D = e.get("sheet") as Texture2D
	if tex == null:
		tex = _fx_texture()
	if tex == null:
		return
	var frames: Array = e.call("get_frames") as Array
	if frames.is_empty():
		return
	var ms: int = maxi(1, int(e.get("frame_msec")))
	var fi: int = int(elapsed / ms)
	if bool(e.get("loop")):
		fi = fi % frames.size()
	else:
		fi = mini(fi, frames.size() - 1)
	var fcols: int = maxi(1, int(e.get("cols")))
	var frows: int = maxi(1, int(e.get("rows")))
	var col: int = clampi(int(frames[fi]), 0, fcols - 1)
	var row: int = clampi(direction, 0, frows - 1)
	var cell: Vector2 = Vector2(float(tex.get_width()) / float(fcols), float(tex.get_height()) / float(frows))
	var src := Rect2(float(col) * cell.x, float(row) * cell.y, cell.x, cell.y)
	var dst_size: Vector2 = cell * zoom
	var off: Vector2 = e.get("offset") if e.get("offset") is Vector2 else Vector2.ZERO
	var center: Vector2 = _body_center() + off * zoom
	var dst := Rect2(center - dst_size * 0.5, dst_size)
	draw_texture_rect_region(tex, dst, src, Color.WHITE)
	draw_rect(dst, Color(1.0, 0.85, 0.3, 0.35), false, 1.0)
