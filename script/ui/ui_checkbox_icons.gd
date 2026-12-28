extends RefCounted
## ── 架构定位 ──
## UI：复选框图标（CheckBox）｜ 纯本机表现，与联机无关
## 职责：生成一套适配深色面板的像素勾选框图标，替换 Godot 默认的深色图标
##       （默认未勾选是深色方块、勾是深色对勾，黑底上几乎看不见）。
## 接入：由 font_service.ensure_root_ui_theme() 装进根 Theme（覆盖全项目），
##       creator_ui.install() 装进工坊自建 Theme（自建 Theme 会挡住根主题的图标）。
## 配色沿用标题/大厅色板：未选灰边、已选金边 + 亮色对勾，禁用态降低不透明度。

const ICON_SIZE := 24
const BOX_INSET := 2
const BORDER := 2
const BG := Color("101715")
const EDGE := Color("abb5ad")
const EDGE_DISABLED := Color("abb5ad80")
const EDGE_CHECKED := Color("ecbf75")
const EDGE_CHECKED_DISABLED := Color("ecbf7599")
const CHECK := Color("fffaf2")
const CHECK_DISABLED := Color("fffaf2a6")

static var _cache: Dictionary = {}


## 把复选框图标与图标颜色装进指定 Theme（幂等，可重复调用）。
static func install(theme: Theme) -> void:
	if theme == null:
		return
	_ensure()
	for key: String in ["unchecked", "checked", "unchecked_disabled", "checked_disabled"]:
		theme.set_icon(key, "CheckBox", _cache[key])
	## 禁用态的不透明度已画进图标里，这里统一为纯白，避免默认的 0.4 二次压暗。
	for key: String in ["icon_normal_color", "icon_hover_color", "icon_pressed_color",
			"icon_focus_color", "icon_disabled_color"]:
		theme.set_color(key, "CheckBox", Color.WHITE)
	theme.set_constant("h_separation", "CheckBox", 8)


## 直接覆盖到单个 CheckBox 上。根 Theme 只沿 Control 父链继承，若界面上层是
## Node2D / CanvasLayer / 普通 Node（游戏内弹窗、独立预览窗口等），链条会断回
## Godot 默认深色图标 —— 所以入树时再逐控件兜一层，保证任何位置都看得清。
static func apply(control: Control) -> void:
	if control == null:
		return
	_ensure()
	for key: String in ["unchecked", "checked", "unchecked_disabled", "checked_disabled"]:
		control.add_theme_icon_override(key, _cache[key])
	for key: String in ["icon_normal_color", "icon_hover_color", "icon_pressed_color",
			"icon_focus_color", "icon_disabled_color"]:
		control.add_theme_color_override(key, Color.WHITE)
	control.add_theme_constant_override("h_separation", 8)


static func _ensure() -> void:
	if not _cache.is_empty():
		return
	_cache["unchecked"] = _make_box(false, false)
	_cache["checked"] = _make_box(true, false)
	_cache["unchecked_disabled"] = _make_box(false, true)
	_cache["checked_disabled"] = _make_box(true, true)


static func _make_box(checked: bool, disabled: bool) -> ImageTexture:
	var img := Image.create(ICON_SIZE, ICON_SIZE, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.0, 0.0, 0.0, 0.0))
	var lo := BOX_INSET
	var hi := ICON_SIZE - BOX_INSET - 1
	var edge: Color = EDGE
	if checked:
		edge = EDGE_CHECKED
	if disabled:
		edge = EDGE_CHECKED_DISABLED if checked else EDGE_DISABLED
	var fill: Color = BG if not disabled else Color(BG, 0.55)
	for y in range(lo, hi + 1):
		for x in range(lo, hi + 1):
			var on_border: bool = x < lo + BORDER or x > hi - BORDER \
				or y < lo + BORDER or y > hi - BORDER
			img.set_pixel(x, y, edge if on_border else fill)
	if checked:
		_stamp_check(img, CHECK if not disabled else CHECK_DISABLED)
	return ImageTexture.create_from_image(img)


## 3px 粗的对勾：折线 (6.5,12.5) → (10.5,16.5) → (18.5,8.5)。
static func _stamp_check(img: Image, color: Color) -> void:
	var a := Vector2(6.5, 12.5)
	var b := Vector2(10.5, 16.5)
	var c := Vector2(18.5, 8.5)
	for y in range(BOX_INSET + BORDER, ICON_SIZE - BOX_INSET - BORDER):
		for x in range(BOX_INSET + BORDER, ICON_SIZE - BOX_INSET - BORDER):
			var p := Vector2(x + 0.5, y + 0.5)
			if _near_segment(p, a, b, 1.55) or _near_segment(p, b, c, 1.55):
				img.set_pixel(x, y, color)


static func _near_segment(p: Vector2, a: Vector2, b: Vector2, radius: float) -> bool:
	var ab := b - a
	var t: float = clampf((p - a).dot(ab) / maxf(ab.length_squared(), 0.0001), 0.0, 1.0)
	return p.distance_to(a + ab * t) <= radius
