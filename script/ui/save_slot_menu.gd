extends CanvasLayer
const Pointer := preload("res://script/ui/menu_pointer.gd")

## ── 架构定位 ──
## 系统：存档 ｜ 层：表现（CanvasLayer，**代码构建、无 tscn**；标题画面 / 存档点共用）
## 联机：不涉及（存档点本身在联机会话里被禁用）
## 职责：存档槽位一览（20 格，**竖排滚动列表**）—— 保存模式 / 读取模式；每格显示该档的
##       **战役名 / 地图关卡名 / 保存时间** + **整支队伍**（名字 + Lv + HP）与队长头像。
## 依赖：SaveManager（槽位读写）、Global（字体 / 音效 / 窗口皮肤）
##
## 【为什么是全代码构建】字段多、数量随 SLOT_COUNT 变，手写 tscn 得不偿失；
## 与「成就一览」同款做法（`add_child` 叠加、关闭即销毁）。
##
## ★2026-10-04 版式重做（用户实机反馈 + 原作视频参考）：
##   旧版是 4×5 小格子 + 12 号字，用户报「界面有点小」。现按原作 RM2K3 存档画面改为
##   **整行竖排列表**：每行 = 「档案 N」+ 角色名 + `Lv N  HP N` + 右侧大立绘；
##   行与行之间一条细白线；右侧上下箭头表示还能滚动；光标套一个白框（原作同款）。
##   字体统一 24 / 36（像素字体只允许 12 的整倍），窗口改用 `art/System/Window *` 皮肤
##   （与角色选择 / 安全屋台词窗口同一套）。
##
## ★2026-11-24 补存档识别信息（用户需求）：
##   原来一行只有「档案 N + 队伍」，20 个档案全是同样的头像和名字，玩家分不清谁是谁。
##   现在每行左侧加三行 24 号正文：**战役 / 地图 · 关卡 / 保存时间（年月日 时:分）**，
##   队伍列表右移到信息区之后。版式按比例分配宽度（`cell.size.x`），
##   窄屏也不会把队伍挤成一条缝。
##
## 方向键：上下移动 1 行；左右整页翻（= 当前可见行数）；边缘环绕；光标始终保持在可视区内。

signal chosen(slot_index: int)
signal closed

enum Mode { SAVE, LOAD }

const SAVE_MANAGER := preload("res://script/save_manager.gd")

# ── 窗口皮肤（与角色选择 / 台词窗口同款）──
const WINDOW_BG_PATH := "res://art/System/Window background color.png"
const WINDOW_FRAME_PATH := "res://art/System/Window frame.png"
const ARROW_UP_PATH := "res://art/System/arrow_up.png"
const ARROW_DOWN_PATH := "res://art/System/arrow_down.png"
## 选中框与单人「选择战役」同款：窗口光标框 + 两帧闪烁。
const CURSOR_FRAME_PATH := "res://art/System/Frames for command cursor 2 types (each 32 x 32).png"
const CURSOR_BLINK_INTERVAL: float = 0.3

# ── 字号（像素字体铁律：只能是 12 的整倍）──
const FONT_TITLE: int = 36
const FONT_ROW: int = 36
const FONT_META: int = 24         ## 战役 / 地图 / 时间三行正文
const FONT_HINT: int = 24

# ── 版式 ──
const MARGIN: float = 32.0        ## 屏幕四周边距
const PAD: float = 14.0           ## 窗口内边距
const HEADER_H: float = 84.0      ## 标题窗高度
const HEADER_GAP: float = 12.0    ## 标题窗与列表窗之间的缝
const ROW_H: float = 142.0        ## 单行高度（标题 36 + 三行 24 正文 / 队伍 2×36）
const ROW_GAP: float = 6.0        ## 行间距
const VISIBLE_ROWS: int = 5       ## 一屏可见行数（放不下会自动减少）
const ARROW_GUTTER: float = 44.0  ## 右侧滚动箭头占用的通道宽
const PORTRAIT: float = 116.0     ## 立绘边长
const ARROW_W: float = 40.0
const ARROW_H: float = 24.0
const MAX_MEMBER_SLOTS: int = 4   ## 单格最多列出 4 名队员（2 列 × 2 行）
## 左侧信息区宽度 = 行宽 × 该比例（夹在上下限内）；队伍列吃剩下的宽度。
const META_RATIO: float = 0.33
const META_MIN_W: float = 300.0
const META_MAX_W: float = 460.0
const META_LINE_H: float = 28.0   ## 24 号字行距（三行 48 / 76 / 104）
const META_GAP: float = 28.0      ## 信息区与队伍列之间的留白

var mode: int = Mode.SAVE
## 打开时是否暂停游戏（存档点 = true；标题画面 = false，标题没有战斗可暂停）。
var pause_game: bool = false

var _slot_count: int = 20
var _cursor: int = 0
var _scroll_top: int = 0
var _visible: int = VISIBLE_ROWS
var _cells: Array[Control] = []      ## 每行的容器（与槽位一一对应，20 个）
var _rows_root: Control = null       ## 滚动容器（整体上下平移）
var _list_clip: Control = null       ## 裁剪框
var _cursor_frame: NinePatchRect = null
var _cursor_atlas: Array[AtlasTexture] = []
var _cursor_frame_idx: int = 0
var _hint: Label = null
var _arrow_up: TextureRect = null
var _arrow_down: TextureRect = null
var _overwrite_armed: int = -1       ## 保存模式下「已按过一次确定、等待二次确认」的槽位
var _portrait_cache: Dictionary = {}  ## character_path -> Texture2D


func setup(m: int, pause: bool = false) -> void:
	mode = m
	pause_game = pause


## 层级：**必须低于触摸层的 `menu_layer`(110)**（同 save_point_menu 的理由：
## 手机端触摸层要压在存档界面之上，玩家才有「摇杆 + 确定 + 取消」可按）。
## 同时要高于存档点菜单(105) —— 槽位菜单是从它里面打开的，得盖住它。
const LAYER: int = 108


func _ready() -> void:
	layer = LAYER
	process_mode = Node.PROCESS_MODE_ALWAYS
	_slot_count = SAVE_MANAGER.SLOT_COUNT
	if pause_game and get_tree() != null:
		get_tree().paused = true
	_push_touch_menu_mode()
	_build()
	_refresh_cursor()


func _exit_tree() -> void:
	## 保险：被直接释放（换场景）时也要解除暂停，否则整棵树永久冻结。
	if pause_game and get_tree() != null:
		get_tree().paused = false
	_pop_touch_menu_mode()


## ★手机端：登记「菜单式叠加层」→ 触摸层切菜单按钮模式并抬到本层之上。
## 从标题画面打开时本就是菜单模式，登记是幂等的（无害）。
func _push_touch_menu_mode() -> void:
	var tc: Node = _touch_layer()
	if tc != null and tc.has_method("push_menu_overlay"):
		tc.call("push_menu_overlay", self)


func _pop_touch_menu_mode() -> void:
	var tc: Node = _touch_layer()
	if tc != null and tc.has_method("pop_menu_overlay"):
		tc.call("pop_menu_overlay", self)


func _touch_layer() -> Node:
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("touch_controls"):
		return g.call("touch_controls")
	return null


# ═══════════════════════════════════════
# 构建
# ═══════════════════════════════════════

func _build() -> void:
	var vp: Vector2 = get_viewport().get_visible_rect().size

	var dim := ColorRect.new()
	dim.color = Color(0.0, 0.0, 0.0, 0.72)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(dim)

	var panel_w: float = vp.x - MARGIN * 2.0
	var list_top: float = MARGIN + HEADER_H + HEADER_GAP

	## 一屏能放几行（视口更小时自动减少；至少 1 行）
	var hint_y: float = vp.y - 52.0
	var avail: float = hint_y - 16.0 - list_top - PAD * 2.0
	_visible = clampi(int((avail + ROW_GAP) / (ROW_H + ROW_GAP)), 1, 6)
	var list_h: float = _visible * ROW_H + (_visible - 1) * ROW_GAP + PAD * 2.0

	# ── 标题窗（「要储存在哪里」/「要读取哪一个存档」）──
	_build_window(Vector2(MARGIN, MARGIN), Vector2(panel_w, HEADER_H))
	var title := _make_label(_title_text(), FONT_TITLE)
	title.position = Vector2(MARGIN + PAD + 12.0, MARGIN + 20.0)
	title.size = Vector2(panel_w - (PAD + 12.0) * 2.0, 48)
	title.modulate = Color(0.96, 0.96, 0.92)
	add_child(title)
	Pointer.action(self, _close).position = Vector2(vp.x - MARGIN - 152, MARGIN + 20)

	# ── 列表窗 ──
	_build_window(Vector2(MARGIN, list_top), Vector2(panel_w, list_h))

	var inner_w: float = panel_w - PAD * 2.0
	var row_w: float = inner_w - ARROW_GUTTER

	_list_clip = Control.new()
	_list_clip.position = Vector2(MARGIN + PAD, list_top + PAD)
	_list_clip.size = Vector2(inner_w, list_h - PAD * 2.0)
	_list_clip.clip_contents = true
	_list_clip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_list_clip)

	_rows_root = Control.new()
	_rows_root.size = _list_clip.size
	_rows_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_list_clip.add_child(_rows_root)

	for i: int in range(_slot_count):
		var cell := Control.new()
		cell.size = Vector2(row_w, ROW_H)
		cell.position = Vector2(0.0, i * (ROW_H + ROW_GAP))
		cell.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_rows_root.add_child(cell)
		_build_cell(cell, i)
		_cells.append(cell)
		Pointer.hit(cell, _click_slot.bind(i), _hover_slot.bind(i))

	## 光标框：与单人「选择战役」同款（窗口光标框，套住整行），随列表一起滚动。
	_cursor_frame = NinePatchRect.new()
	_cursor_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_cursor_frame.patch_margin_left = 16
	_cursor_frame.patch_margin_top = 16
	_cursor_frame.patch_margin_right = 16
	_cursor_frame.patch_margin_bottom = 16
	_cursor_frame.axis_stretch_horizontal = 1
	_cursor_frame.axis_stretch_vertical = 1
	_create_cursor_frames()
	_cursor_frame.texture = Global.window_skin.cursor(_cursor_frame, _cursor_atlas[0]) \
		if not _cursor_atlas.is_empty() else null
	_rows_root.add_child(_cursor_frame)
	_start_cursor_blink()

	# ── 右侧滚动箭头（原作：列表右上 ▲ / 右下 ▼）──
	_arrow_up = _make_arrow(ARROW_UP_PATH)
	_arrow_up.position = Vector2(MARGIN + panel_w - PAD - ARROW_W, list_top + PAD + 2.0)
	add_child(_arrow_up)
	_arrow_down = _make_arrow(ARROW_DOWN_PATH)
	_arrow_down.position = Vector2(
		MARGIN + panel_w - PAD - ARROW_W, list_top + list_h - PAD - ARROW_H - 2.0)
	add_child(_arrow_down)
	Pointer.hit(_arrow_up, _scroll_rows.bind(-1))
	Pointer.hit(_arrow_down, _scroll_rows.bind(1))

	# ── 底部提示行 ──
	_hint = _make_label(_hint_text(), FONT_HINT)
	_hint.position = Vector2(MARGIN + PAD, hint_y)
	_hint.size = Vector2(panel_w - PAD * 2.0, 32)
	_hint.modulate = Color(0.86, 0.85, 0.78)
	add_child(_hint)

	## 箭头初始态：列表在顶部时「上」是暗的（原作里它表示"还能往上滚"）
	_refresh_arrows()


## 一块 RM 风格窗口：Window background 打底 + Window frame 九宫描边。
## ★必须是**独立的**「加底色 + 套边框」两步，且**不写在"新建节点"分支里** ——
##   这是项目第四次踩「给已有节点套样式写进新建分支→静默失效」的坑后立的铁律。
func _build_window(pos: Vector2, size: Vector2) -> Control:
	var win := Control.new()
	win.position = pos
	win.size = size
	win.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(win)

	var bg := TextureRect.new()
	bg.texture = load(WINDOW_BG_PATH) as Texture2D
	bg.size = size
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	win.add_child(bg)

	var frame := NinePatchRect.new()
	frame.texture = load(WINDOW_FRAME_PATH) as Texture2D
	frame.patch_margin_left = 20
	frame.patch_margin_top = 20
	frame.patch_margin_right = 20
	frame.patch_margin_bottom = 20
	frame.size = size
	frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	win.add_child(frame)
	return win


func _build_cell(cell: Control, idx: int) -> void:
	var info: Dictionary = SAVE_MANAGER.slot_info(idx)

	var head := _make_label("档案 %d" % (idx + 1), FONT_ROW)
	head.position = Vector2(16, 2)
	head.size = Vector2(320, 46)
	head.modulate = Color(0.95, 0.92, 0.80)
	cell.add_child(head)
	## 读档模式下，门禁不通过的档案（缺模组 / 版本不符）明确标出来，别让玩家白按。
	if mode == Mode.LOAD and not bool(info.get("loadable", true)):
		head.text = "档案 %d ★" % (idx + 1)
		head.modulate = Color(1.0, 0.62, 0.50)
	## 记录「档案 N」标签位置，供光标框对齐（原作把白框套在这一行上）
	cell.set_meta("head_pos", head.position)
	cell.set_meta("head_w", _text_width(head.text, FONT_ROW))

	## 行分隔线（原作列表里每行之间一条细白线）
	var sep := ColorRect.new()
	sep.color = Color(0.78, 0.78, 0.72, 0.35)
	sep.position = Vector2(0.0, cell.size.y - 1.0)
	sep.size = Vector2(cell.size.x, 1)
	sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cell.add_child(sep)

	## ── 三段等分：左侧信息区 / 队伍列 / 右侧立绘 ──
	## 宽度全部按行宽比例算（不写死像素）—— 窄屏时队伍列不会被挤成一条缝。
	var meta_w: float = clampf(cell.size.x * META_RATIO, META_MIN_W, META_MAX_W)
	var portrait_left: float = cell.size.x - PORTRAIT - 12.0
	var party_x: float = 16.0 + meta_w + META_GAP
	var party_w: float = maxf(portrait_left - party_x - 12.0, 240.0)
	var col_w: float = party_w * 0.5

	if info.is_empty():
		var empty := _make_label("— 空 —", FONT_ROW)
		empty.position = Vector2(16, 52)
		empty.size = Vector2(meta_w, 46)
		empty.modulate = Color(0.55, 0.55, 0.50)
		cell.add_child(empty)
		if mode == Mode.SAVE:
			var tip := _make_label("可保存到这一格", FONT_META)
			tip.position = Vector2(16, 100)
			tip.size = Vector2(meta_w, 30)
			tip.modulate = Color(0.52, 0.52, 0.46)
			cell.add_child(tip)
		return

	## ── 识别信息（用户 2026-11-24 需求）：战役 / 地图关卡 / 现实时间 ──
	var campaign: String = str(info.get("campaign_name", ""))
	var map_label: String = str(info.get("map_label", ""))
	var stamp: String = str(info.get("timestamp_display", ""))
	_add_meta_line(cell, "战役：%s" % (campaign if not campaign.is_empty() else "—"),
		0, meta_w, Color(0.98, 0.86, 0.55))
	_add_meta_line(cell, "地图：%s" % (map_label if not map_label.is_empty() else "—"),
		1, meta_w, Color(0.78, 0.86, 0.98))
	_add_meta_line(cell, "时间：%s" % (stamp if not stamp.is_empty() else "—"),
		2, meta_w, Color(0.74, 0.74, 0.68))

	## 队伍全体：每名成员一格「名字 Lv? HP?」—— 2 列 × 2 行 = 一屏看全最多 4 人
	## （★用户 2026-10-03 要求"槽位要显示整支队伍"，2026-10-04 版式重做时保持：
	##   原作每格只画队长，这里按用户要求列整队。）
	## 排版：每行 2 人（列宽 = 队伍区可用宽 / 2）；超过 MAX_MEMBER_SLOTS 人时最后一格写「…等 N 人」。
	var members: Array = info.get("members", [])
	for k: int in range(mini(members.size(), MAX_MEMBER_SLOTS)):
		var m: Dictionary = members[k]
		## 单人信息行去掉双空格：36 号字下双空格要多吃 36px，窄列会被裁掉血量的末位。
		var line := _make_label("%s Lv%d HP%d" % [
			str(m.get("name", "?")), int(m.get("level", 1)), int(m.get("hp", 0))
		], FONT_ROW)
		line.position = Vector2(party_x + (k % 2) * col_w, 52.0 + (k / 2) * 46.0)
		line.size = Vector2(col_w - 12.0, 46)
		line.clip_text = true
		line.modulate = Color(0.68, 0.78, 0.96)
		cell.add_child(line)
	if members.size() > MAX_MEMBER_SLOTS:
		var more := _make_label("…等 %d 人" % members.size(), FONT_META)
		more.position = Vector2(party_x + col_w, 100.0)
		more.size = Vector2(col_w - 12.0, 30)
		more.modulate = Color(0.72, 0.76, 0.86)
		cell.add_child(more)

	## 队长立绘（右侧）
	var tex: Texture2D = _portrait_for(str(info.get("leader_path", "")))
	if tex != null:
		var pic := TextureRect.new()
		pic.texture = tex
		pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		pic.size = Vector2(PORTRAIT, PORTRAIT)
		pic.position = Vector2(portrait_left, (cell.size.y - PORTRAIT) * 0.5)
		pic.mouse_filter = Control.MOUSE_FILTER_IGNORE
		cell.add_child(pic)


## 左侧信息区的第 n 行（24 号正文，单行裁切）。
func _add_meta_line(cell: Control, text: String, n: int, width: float, color: Color) -> void:
	var l := _make_label(text, FONT_META)
	l.position = Vector2(16.0, 48.0 + n * META_LINE_H)
	l.size = Vector2(width, META_LINE_H + 4.0)
	l.clip_text = true
	l.modulate = color
	cell.add_child(l)


func _make_arrow(path: String) -> TextureRect:
	var tr := TextureRect.new()
	var tex: Texture2D = load(path) as Texture2D
	tr.texture = tex
	tr.size = Vector2(ARROW_W, ARROW_H)
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_SCALE
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return tr


func _portrait_for(path: String) -> Texture2D:
	if path.is_empty():
		return null
	if _portrait_cache.has(path):
		return _portrait_cache[path]
	var tex: Texture2D = null
	if ResourceLoader.exists(path):
		var res: Resource = load(path)
		if res is CharacterData:
			tex = (res as CharacterData).portrait_texture()
	_portrait_cache[path] = tex
	return tex


func _title_text() -> String:
	return "要储存在哪里" if mode == Mode.SAVE else "要读取哪一个存档"


# ═══════════════════════════════════════
# 交互
# ═══════════════════════════════════════

func _hover_slot(index: int) -> void:
	if index != _cursor:
		_cursor = index
		_arm_overwrite(-1)
		_refresh_cursor()

func _click_slot(index: int) -> void:
	_hover_slot(index)
	_confirm()

func _scroll_rows(step: int) -> void:
	_scroll_top = clampi(_scroll_top + step, 0, maxi(0, _slot_count - _visible))
	_cursor = clampi(_cursor, _scroll_top, _scroll_top + _visible - 1)
	_arm_overwrite(-1)
	_ensure_visible()
	_refresh_cursor()

func _input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		get_viewport().set_input_as_handled()
		_scroll_rows(-1 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1)
		return
	if event.is_action_pressed("取消键") or Pointer.back(event):
		get_viewport().set_input_as_handled()
		_close()
		return
	if event.is_action_pressed("确定键"):
		get_viewport().set_input_as_handled()
		_confirm()
		return

	var moved: bool = false
	if event.is_action_pressed("上"):
		_cursor = _wrap(_cursor, -1)
		moved = true
	elif event.is_action_pressed("下"):
		_cursor = _wrap(_cursor, 1)
		moved = true
	elif event.is_action_pressed("左"):
		_cursor = _wrap(_cursor, -_visible)
		moved = true
	elif event.is_action_pressed("右"):
		_cursor = _wrap(_cursor, _visible)
		moved = true
	if moved:
		Global.play_ui_sfx("cursor")
		## 移动光标即取消「覆盖确认」待定态
		if _overwrite_armed != _cursor:
			_arm_overwrite(-1)
		_ensure_visible()
		_refresh_cursor()


func _wrap(idx: int, delta: int) -> int:
	return ((idx + delta) % _slot_count + _slot_count) % _slot_count


func _confirm() -> void:
	if mode == Mode.LOAD and not SAVE_MANAGER.has_slot(_cursor):
		## 空槽不可读取 —— 只提示，不触发读档失败
		Global.play_ui_sfx("cancel")
		if _hint != null:
			_hint.text = "档案 %d 是空槽，无法读取" % (_cursor + 1)
		return
	if mode == Mode.LOAD:
		var info: Dictionary = SAVE_MANAGER.slot_info(_cursor)
		if not bool(info.get("loadable", true)):
			## 门禁拒绝（缺模组 / 指纹不符 / 地图不在）—— 在进游戏之前说清楚。
			Global.play_ui_sfx("cancel")
			if _hint != null:
				var reason: String = str(info.get("blocked_message", ""))
				_hint.text = "档案 %d 无法读取：%s" % [_cursor + 1,
					reason if not reason.is_empty() else "模组状态不一致"]
			return
	if mode == Mode.SAVE and SAVE_MANAGER.has_slot(_cursor) and _overwrite_armed != _cursor:
		## 已有内容 → 要求二次确认（防手滑覆盖）
		_arm_overwrite(_cursor)
		Global.play_ui_sfx("cursor")
		return
	Global.play_ui_sfx("confirm")
	chosen.emit(_cursor)
	_close()


func _arm_overwrite(idx: int) -> void:
	_overwrite_armed = idx
	if _hint != null:
		_hint.text = _hint_text()


func _hint_text() -> String:
	if mode == Mode.SAVE and _overwrite_armed >= 0:
		return "★ 档案 %d 已有内容 —— 再按一次确定覆盖（取消返回）" % (_overwrite_armed + 1)
	var action: String = "保存（空槽新建 / 已有需二次确认）" if mode == Mode.SAVE else "读取"
	return "方向键或滚轮选择 · 点击或确定%s · 右键或取消返回" % action


# ═══════════════════════════════════════
# 光标 / 滚动
# ═══════════════════════════════════════

func _ensure_visible() -> void:
	if _cursor < _scroll_top:
		_scroll_top = _cursor
	elif _cursor >= _scroll_top + _visible:
		_scroll_top = _cursor - _visible + 1
	_scroll_top = clampi(_scroll_top, 0, maxi(0, _slot_count - _visible))
	if _rows_root != null:
		_rows_root.position.y = -_scroll_top * (ROW_H + ROW_GAP)
	_refresh_arrows()


func _refresh_arrows() -> void:
	var more_up: bool = _scroll_top > 0
	var more_down: bool = _scroll_top + _visible < _slot_count
	if _arrow_up != null:
		_arrow_up.modulate = Color(1, 1, 1, 0.95 if more_up else 0.20)
	if _arrow_down != null:
		_arrow_down.modulate = Color(1, 1, 1, 0.95 if more_down else 0.20)


func _create_cursor_frames() -> void:
	var src: Texture2D = load(CURSOR_FRAME_PATH) as Texture2D
	if src == null:
		return
	for i: int in range(2):
		var at := AtlasTexture.new()
		at.atlas = src
		at.region = Rect2(i * 64, 0, 64, 64)
		at.filter_clip = true
		_cursor_atlas.append(at)


func _start_cursor_blink() -> void:
	var timer := Timer.new()
	timer.name = "CursorBlinkTimer"
	timer.wait_time = CURSOR_BLINK_INTERVAL
	timer.timeout.connect(_on_cursor_blink)
	add_child(timer)
	timer.start()


func _on_cursor_blink() -> void:
	if _cursor_atlas.is_empty() or _cursor_frame == null:
		return
	_cursor_frame_idx = 1 - _cursor_frame_idx
	_cursor_frame.texture = Global.window_skin.cursor(_cursor_frame, _cursor_atlas[_cursor_frame_idx])


func _refresh_cursor() -> void:
	if _cursor_frame == null or _cursor >= _cells.size():
		return
	var c: Control = _cells[_cursor]
	## 整行外框（上下各留 3px 呼吸），与单人「选择战役」光标同款，随列表滚动。
	_cursor_frame.position = c.position + Vector2(0.0, -3.0)
	_cursor_frame.size = c.size + Vector2(0.0, 6.0)
	_rows_root.move_child(_cursor_frame, _rows_root.get_child_count() - 1)


func _close() -> void:
	if pause_game and get_tree() != null:
		get_tree().paused = false
	closed.emit()
	queue_free()


# ═══════════════════════════════════════
# 工具
# ═══════════════════════════════════════

func _make_label(text: String, size: int) -> Label:
	var l := Label.new()
	l.text = text
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	## 字体唯一入口（禁硬编码 .ttf / 字号必须是 12 的整倍）
	var g: Node = get_node_or_null("/root/Global")
	if g != null and g.has_method("apply_ui_font"):
		g.call("apply_ui_font", l, size)
		if g.has_method("apply_text_shadow"):
			g.call("apply_text_shadow", l)
	else:
		l.add_theme_font_size_override("font_size", size)
	return l


## 实测文本宽度（字号固定 → 与 Global 的界面字体一致）。
## ★铁律：居中/留宽一律按**实测文本宽**，禁用 `Control.size.x` 反推。
func _text_width(text: String, size: int) -> float:
	var g: Node = get_node_or_null("/root/Global")
	var font: Font = null
	if g != null and g.has_method("get_ui_font"):
		font = g.call("get_ui_font") as Font
	if font == null:
		return float(text.length()) * float(size) * 0.5
	return font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
