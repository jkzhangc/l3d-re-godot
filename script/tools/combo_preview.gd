extends Control

## ── 连段斩击图集预览（物品编辑器工具）──
## 与「偏移预览（武器动作）」同款：按 角色 × 方向 × 攻击步号 显示
## 角色行走图动作帧（char_sequence[步号]） + 本段斩击图集帧（按步号→列号字典 fx_seq_cols / seq_cols 取列，按方向取行）。
## 步号**同时**决定角色动作帧与图集列，切换步号两者一起切（不是两个独立转盘）。
## 两者都以「角色身体中心（原点 + (0,-16)）」为基准，与游戏内
## `player_sakuya_service._play_combo_stage_visuals` 的定位公式一致。
## 拖动图集只改当前「角色 × 方向 × 步号」的偏移，发
## `offset_edited(character_id, direction, value)` 由 item_editor 写回
## MeleeComboStage.fx_step_offsets / fx_char_offsets。这里只负责画和拖，不直接改资源。

signal offset_edited(character_id: String, direction: int, value: Vector2)

const WALK := preload("res://script/vx_walk_sheet.gd")
## 角色 Sprite2D 在 player.tscn 里的 position = (0, -16)
const SPRITE_Y: float = -16.0
const FRAME_W: int = 48
const FRAME_H: int = 64

var weapon: WeaponData = null
var stage: Resource = null
var character: CharacterData = null
var character_id: String = ""
var stage_index: int = 0
## 搓招连段多图集模式下预览第几条图集条目（0 起；配合 item_editor 的「图集条目」下拉）。
var entry_index: int = 0
var direction: int = 0
## 攻击步号（= 图集帧下标，同时是 char_sequence 下标）
var step: int = 0
## 角色行走图帧（0/1/2，与偏移预览的「帧」同义）
var frame: int = 1
var use_fire: bool = false
## 当前步号 / 方向的偏移（已按解析链取值）
var offset: Vector2 = Vector2.ZERO
## 当前偏移来源（step / any / char / frame / legacy / none）
var source: String = "none"
var zoom: float = 3.0
var font: Font = null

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


func set_preview(p_weapon: WeaponData, p_character: CharacterData, p_stage: Resource,
		p_direction: int, p_step: int, p_frame: int, p_use_fire: bool,
		p_offset: Vector2, p_source: String = "none", p_stage_index: int = 0,
		p_entry_index: int = 0) -> void:
	weapon = p_weapon
	character = p_character
	character_id = p_character.get_character_key() if p_character != null else ""
	stage = p_stage
	stage_index = p_stage_index
	direction = clampi(p_direction, 0, 3)
	step = maxi(0, p_step)
	frame = clampi(p_frame, 0, 2)
	use_fire = p_use_fire
	offset = p_offset
	source = p_source
	entry_index = maxi(0, p_entry_index)
	## 不在每次刷新时清 _dragging：拖动过程中 item_editor 会回写并刷新，
	## 清了会导致拖一下就断。切换方向/步号/角色时由 item_editor 调 cancel_drag()。
	queue_redraw()


func cancel_drag() -> void:
	_dragging = false


# ═══════════════════════════════════════
# 绘制
# ═══════════════════════════════════════

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color("#1b1b1e"))
	_draw_grid()
	if stage == null or weapon == null:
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


## 角色 Sprite2D 的中心（= 角色原点 + SPRITE_Y，与偏移预览同一基准）。
## 斩击图集挂在玩家身体中心上，所以预览里图集中心 = 身体中心 + offset。
func _body_center() -> Vector2:
	return _origin + Vector2(0, SPRITE_Y) * zoom


func _draw_character() -> void:
	var tex: Texture2D = _walk_texture()
	if tex == null:
		return
	var src: Rect2 = _char_region(tex)
	var dst_size: Vector2 = Vector2(FRAME_W, FRAME_H) * zoom
	var center: Vector2 = _body_center()
	draw_texture_rect_region(tex, Rect2(center - dst_size * 0.5, dst_size), src, Color.WHITE)


func _draw_fx() -> void:
	var tex: Texture2D = _fx_texture()
	var anchor: Vector2 = _body_center() + offset * zoom
	if tex == null or stage == null:
		draw_circle(anchor, 5.0, Color(0.55, 0.55, 0.6, 0.8))
		_text(anchor + Vector2(10, -8), "无图集 (%d, %d)" % [roundi(offset.x), roundi(offset.y)],
			Color(0.72, 0.72, 0.75))
		return
	var cols: int = _fx_cols()
	var rows: int = _fx_rows()
	var cell: Vector2 = Vector2(float(tex.get_width()) / float(cols), float(tex.get_height()) / float(rows))
	var raw_col: int = _fx_col()
	if raw_col < 0:
		## 列映射里这一步没配 → 本步不显示图集（同单体动作图 seq_cols 语义）。
		draw_circle(anchor, 5.0, Color(0.45, 0.45, 0.5, 0.7))
		_text(anchor + Vector2(10, -8), "本步不显示图集（seq_cols 未配步号 %d）" % step,
			Color(0.72, 0.72, 0.75))
		return
	var col: int = clampi(raw_col, 0, cols - 1)
	var row: int = clampi(direction, 0, rows - 1)
	var src := Rect2(float(col) * cell.x, float(row) * cell.y, cell.x, cell.y)
	var rect: Rect2 = _fx_rect()
	draw_texture_rect_region(tex, rect, src, Color.WHITE)
	draw_rect(rect, Color(1.0, 0.85, 0.3, 0.55), false, 1.0)
	draw_line(_body_center(), anchor, Color(1.0, 0.85, 0.2, 0.3), 1.5)
	draw_circle(anchor, 4.0, Color(1.0, 0.88, 0.12, 0.95))
	_text(anchor + Vector2(10, -8), "图集 (%d, %d)" % [roundi(offset.x), roundi(offset.y)],
		Color(1.0, 0.9, 0.4))


func _draw_origin() -> void:
	draw_line(_origin - Vector2(9, 0), _origin + Vector2(9, 0), Color(1, 1, 1, 0.45), 1.0)
	draw_line(_origin - Vector2(0, 9), _origin + Vector2(0, 9), Color(1, 1, 1, 0.45), 1.0)
	_text(_origin + Vector2(12, 16), "角色原点", Color(0.7, 0.7, 0.7))


func _draw_info() -> void:
	var lines: Array[String] = []
	lines.append("模式：%s" % ("搓招连段（ショウダウン）斩击图集" if _is_showdown_stage() else "连段斩击图集"))
	lines.append("角色：%s（%s）   方向：%s" % [
		character.character_name if character != null else "（未设置）",
		character_id if not character_id.is_empty() else "?",
		_dir_label()])
	var seq: Array = stage.get("char_sequence")
	var steps: int = maxi(1, seq.size())
	var col_shown: String = str(_fx_col()) if _fx_col() >= 0 else "不显示（本步未配列映射）"
	lines.append("段：第%d段   步号：%d / %d   char_idx=%d   帧=%d   图集列=%s   图集：%s" % [
		stage_index + 1, clampi(step, 0, steps - 1) + 1, steps,
		_char_idx(), frame, col_shown, sheet_label()])
	lines.append("偏移 (%d, %d) · %s   缩放：%d%%" % [
		roundi(offset.x), roundi(offset.y), _source_label(), int(round(zoom * 100.0))])
	if not _is_showdown_stage() and stage.get("fx_fire_sheet") == null:
		lines.append("⚠ 本段没配炎图集 fx_fire_sheet（勾「炎图集素材」也只会沿用普通图）")
	for i: int in range(lines.size()):
		_text(Vector2(14, 22 + i * 18), lines[i], Color(0.78, 0.78, 0.78))
	_text(Vector2(14, size.y - 14), "拖动图集调整偏移（相对角色身体中心）", Color(0.62, 0.62, 0.62))


func _text(pos: Vector2, text: String, color: Color) -> void:
	draw_string(_font(), pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, color)


func _font() -> Font:
	return font if font != null else ThemeDB.fallback_font


# ═══════════════════════════════════════
# 数据 / 命中
# ═══════════════════════════════════════

func _walk_texture() -> Texture2D:
	if stage != null:
		## 搓招连段多重行走图：按当前步号选 walk_sheets[char_frame_sheets[步号]]。
		if _is_showdown_stage():
			var sheets_v: Variant = stage.get("walk_sheets")
			if sheets_v is Array and not (sheets_v as Array).is_empty():
				var idxs_v: Variant = stage.get("char_frame_sheets")
				var si: int = 0
				if idxs_v is Array and step < (idxs_v as Array).size():
					si = clampi(int((idxs_v as Array)[step]), 0, (sheets_v as Array).size() - 1)
				var st_tex: Variant = (sheets_v as Array)[si]
				if st_tex is Texture2D:
					return st_tex as Texture2D
		var wt: Variant = stage.get("walk_texture")
		if wt is Texture2D:
			return wt as Texture2D
	if weapon == null:
		return null
	## 搓招连段（ShowdownConfig，挂在武器 showdown 上）：默认用角色专属双持动作图。
	if _is_showdown_stage():
		if character != null and character.sakuya_showdown_pose_texture != null:
			return character.sakuya_showdown_pose_texture
		return load("res://art/Characters/咲夜セット近接武器B.png") as Texture2D
	if character != null:
		var atk: Texture2D = weapon.get_attack_walk_texture(character)
		if atk != null:
			return atk
		var t: Texture2D = character.get_weapon_walk_texture(weapon.weapon_state_name)
		if t != null:
			return t
	return weapon.weapon_walk_texture


## 当前预览对象是否为「搓招连段」配置（ShowdownConfig：有 startup_msec 字段、没有武器连段专属字段）。
func _is_showdown_stage() -> bool:
	return stage != null and stage.get("startup_msec") != null


## 搓招连段多图集（fx_entries）时取第 entry_index 条有效条目作为预览对象（偏移也写到该条目上）。
func _cycle_entry() -> Resource:
	if not _is_showdown_stage():
		return null
	var arr: Variant = stage.get("fx_entries")
	if arr is Array:
		var list: Array = []
		for e: Variant in (arr as Array):
			if e is Resource:
				list.append(e)
		if list.is_empty():
			return null
		return list[clampi(entry_index, 0, list.size() - 1)] as Resource
	return null


func _fx_texture() -> Texture2D:
	if stage == null:
		return null
	var ce: Resource = _cycle_entry()
	if ce != null and ce.get("sheet") is Texture2D:
		return ce.get("sheet") as Texture2D
	if use_fire and stage.get("fx_fire_sheet") != null:
		return stage.get("fx_fire_sheet") as Texture2D
	if stage.get("fx_sheet") != null:
		return stage.get("fx_sheet") as Texture2D
	if _is_showdown_stage():
		if character != null and character.sakuya_showdown_fx_sheet != null:
			return character.sakuya_showdown_fx_sheet
		return load("res://art/WeaponAttack/赤姫ショウダウン(剣)/赤姫ショウダウン(剣)_attack1.png") as Texture2D
	return null


func _char_region(tex: Texture2D) -> Rect2:
	## 文件名带 `$` 前缀时按单角色表取帧（帧尺寸 = 图/3×4），见 vx_walk_sheet.gd
	var rect: Rect2 = WALK.region_rect(tex, _char_idx(), direction, frame)
	rect.position.x = clampf(rect.position.x, 0.0, maxf(0.0, float(tex.get_width()) - rect.size.x))
	rect.position.y = clampf(rect.position.y, 0.0, maxf(0.0, float(tex.get_height()) - rect.size.y))
	return rect


## 当前步号对应的角色动作 char_idx（char_sequence[步号]，越界取末尾）。
func _char_idx() -> int:
	if stage == null:
		return 0
	var seq: Array = stage.get("char_sequence")
	if seq.is_empty():
		return 0
	return int(seq[clampi(step, 0, seq.size() - 1)])


func _fx_cols() -> int:
	var ce: Resource = _cycle_entry()
	if ce != null:
		return maxi(1, int(ce.get("cols")))
	return maxi(1, int(stage.get("fx_cols")))


func _fx_rows() -> int:
	var ce: Resource = _cycle_entry()
	if ce != null:
		return maxi(1, int(ce.get("rows")))
	return maxi(1, int(stage.get("fx_rows")))


## 当前步号对应的图集列（按 fx_seq_cols / seq_cols 字典；空字典按步号顺序；缺键返回 -1 = 本步不显示）。
func _fx_col() -> int:
	if stage == null:
		return 0
	var ce: Resource = _cycle_entry()
	if ce != null:
		if ce.has_method("get_col_for_step"):
			return int(ce.call("get_col_for_step", step))
		var sc_v: Variant = ce.get("seq_cols")
		var c_max: int = maxi(0, int(ce.get("cols")) - 1)
		if sc_v is Dictionary and not (sc_v as Dictionary).is_empty():
			if not (sc_v as Dictionary).has(step):
				return -1
			return clampi(int((sc_v as Dictionary)[step]), 0, c_max)
		return clampi(step, 0, c_max)
	if stage.has_method("get_fx_col_for_step"):
		return int(stage.call("get_fx_col_for_step", step))
	var sc_v2: Variant = stage.get("fx_seq_cols")
	var c_max2: int = maxi(0, int(stage.get("fx_cols")) - 1)
	if sc_v2 is Dictionary and not (sc_v2 as Dictionary).is_empty():
		if not (sc_v2 as Dictionary).has(step):
			return -1
		return clampi(int((sc_v2 as Dictionary)[step]), 0, c_max2)
	return clampi(step, 0, c_max2)


func _fx_rect() -> Rect2:
	var tex: Texture2D = _fx_texture()
	var center: Vector2 = _body_center() + offset * zoom
	if tex == null or stage == null:
		return Rect2(center - Vector2(16, 16) * zoom * 0.5, Vector2(16, 16) * zoom)
	var cols: int = _fx_cols()
	var rows: int = _fx_rows()
	var cell: Vector2 = Vector2(float(tex.get_width()) / float(cols), float(tex.get_height()) / float(rows))
	var dst_size: Vector2 = cell * zoom
	return Rect2(center - dst_size * 0.5, dst_size)


func sheet_label() -> String:
	var tex: Texture2D = _fx_texture()
	if tex == null:
		return "（未配图集）"
	var nm: String = tex.resource_path.get_file() if not tex.resource_path.is_empty() else "内嵌图集"
	return nm


func _dir_label() -> String:
	return ["下", "左", "右", "上"][clampi(direction, 0, 3)]


func _source_label() -> String:
	match source:
		"step": return "本步专用"
		"any": return "所有角色·本步"
		"char": return "角色基线（本步未单独设置）"
		"frame": return "旧逐帧 fx_frame_offsets"
		"legacy": return "旧统一 fx_offset"
	return "默认零"


# ═══════════════════════════════════════
# 输入
# ═══════════════════════════════════════

func _hit(p: Vector2) -> bool:
	var r: Rect2 = _fx_rect()
	if r.size.x >= 24.0 or r.size.y >= 24.0:
		return r.grow(6.0).has_point(p)
	return p.distance_to(_body_center() + offset * zoom) <= 18.0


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
					_grab = mb.position - (_body_center() + offset * zoom)
					accept_event()
			else:
				_dragging = false
	elif event is InputEventMouseMotion and _dragging:
		_drag_to((event as InputEventMouseMotion).position - _grab)
		accept_event()


func _drag_to(screen: Vector2) -> void:
	## 图集 offset 相对角色身体中心（同偏移预览的武器动作模式）。
	var world: Vector2 = (screen - _body_center()) / zoom
	var value: Vector2 = Vector2(roundf(world.x), roundf(world.y))
	value.x = clampf(value.x, -512.0, 512.0)
	value.y = clampf(value.y, -512.0, 512.0)
	if value == offset:
		return
	offset = value
	queue_redraw()
	offset_edited.emit(character_id, direction, value)
