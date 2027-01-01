extends Control

## ── 架构定位 ──
## 系统：物品可视化编辑器 ｜ 层：工具（**独立运行场景**，按 F6 启动）
## 联机：不涉及
## 职责：扫描项目内 .tres（左侧列表，可按类型筛选），像 Godot 检查器一样分组编辑
##       物品 / 武器 / 投掷物字段；贴图字段直接显示缩略图，并可打开项目图像浏览器
##       （文件夹树 + 缩略图 + 大图缩放预览）选择图片。
## 依赖：asset_browser.gd（资源选择器）；无 autoload，可在编辑器外独立运行
##
## 【为什么是独立场景而不是 @tool】
## Godot 2D 编辑器视图不会把鼠标事件交给场景里的 Control，@tool 场景只能看不能点。
## 运行本场景（F6）即可获得完整交互；保存仍写回 res:// 下的 .tres，编辑器会自动检测变化。
##
## 【操作】
##   左键资源行 → 编辑   Ctrl+S → 保存   重新加载 → 丢弃未保存修改
##   贴图行「…」→ 打开图像浏览器（可筛选文件夹、搜索、滚轮/按钮缩放预览）
##   字典行「编辑…」→ 行式编辑器（对象 / 标量）；「预览」→ 偏移可视化（拖黄点/武器图）
##
## ★本文件是开发工具，使用系统 UI 字体（14/16/20），不受游戏内像素字体 12 倍数规则约束。

const BROWSER := preload("res://script/tools/asset_browser.gd")
const EDITOR_UI := preload("res://script/tools/editor_ui.gd")
const OFFSET_PREVIEW := preload("res://script/tools/offset_preview.gd")
const REGION_PREVIEW := preload("res://script/tools/region_preview.gd")
const COMBO_PREVIEW := preload("res://script/tools/combo_preview.gd")
const SHOWDOWN_PREVIEW := preload("res://script/tools/showdown_preview.gd")
const SHOWDOWN_FX_ENTRY := preload("res://script/showdown_fx_entry.gd")
const WEAPON_ATTACK_PREVIEW := preload("res://script/tools/weapon_attack_preview.gd")
const SHOWDOWN_CONFIG := preload("res://script/showdown_config.gd")
const WALK := preload("res://script/vx_walk_sheet.gd")

const MODE_TEXTURE: int = 0
const MODE_AUDIO: int = 1
const MODE_SCENE: int = 2
const MODE_RESOURCE: int = 3

const K_WR := "weapon_ranged"
const K_WM := "weapon_melee"
const K_HEAL := "healing"
const K_SUPPORT := "support"
const K_THROW := "throwable"
const K_AMMO := "ammo"
const K_ITEM := "item"
const K_PLAYER := "player"
const K_ENEMY_Z := "enemy_zombie"
const K_ENEMY_S := "enemy_special"
const K_OTHER := "other"

const KIND_ORDER: Array[String] = [
	K_WR, K_WM, K_HEAL, K_SUPPORT, K_THROW, K_AMMO, K_ITEM,
	K_PLAYER, K_ENEMY_Z, K_ENEMY_S, K_OTHER,
]
const KIND_LABELS := {
	K_WR: "武器（远程）",
	K_WM: "武器（近战）",
	K_HEAL: "治疗品",
	K_SUPPORT: "辅助品",
	K_THROW: "投掷物",
	K_AMMO: "弹药",
	K_ITEM: "其它物品",
	K_PLAYER: "玩家角色",
	K_ENEMY_Z: "敌人（丧尸）",
	K_ENEMY_S: "敌人（特感）",
	K_OTHER: "其它资源",
}
## 列表行右侧的类型短名（完整名在筛选弹窗里）
const KIND_SHORT := {
	K_WR: "远程", K_WM: "近战", K_HEAL: "治疗", K_SUPPORT: "辅助",
	K_THROW: "投掷", K_AMMO: "弹药", K_ITEM: "物品",
	K_PLAYER: "玩家", K_ENEMY_Z: "丧尸", K_ENEMY_S: "特感", K_OTHER: "其它",
}

const SKIP_DIRS: Array[String] = [
	".godot", "addons", "release", "android", "未使用素材", "未安装的插件",
	".workbuddy", "chm_extract", "tmpcheck_review", "outputs",
	"master-server", "net_proto", "doc", "engine-reference",
]

# ── Godot 编辑器风格配色 ──
const C_BG := Color("#1e1e1e")
const C_PANEL := Color("#252526")
const C_PANEL2 := Color("#2d2d30")
const C_BORDER := Color("#3f3f46")
const C_TEXT := Color("#d4d4d4")
const C_MUTED := Color("#9a9a9a")
const C_ACCENT := Color("#4a9eff")
const C_ACCENT_DIM := Color("#264f78")
const C_OK := Color("#89d185")
const C_WARN := Color("#e2b93d")
const C_ERR := Color("#f48771")

## 通用字典的值类型（用于「对象 / 标量」字典的可视化编辑）
const DV_JSON := "json"
const DV_INT := "int"
const DV_FLOAT := "float"
const DV_BOOL := "bool"
const DV_STRING := "string"
const DV_VECTOR2 := "vector2"
const DV_COLOR := "color"
const DV_TEXTURE := "texture"
const DV_RESOURCE := "resource"

var _font: SystemFont = null
var _entries: Array[Dictionary] = []
var _filter: Dictionary = {}
var _search: String = ""
var _selected_path: String = ""

var _res: Resource = null
var _entry: Dictionary = {}
var _dirty: bool = false

var _prop_info: Dictionary = {}
var _field_docs: Dictionary = {}
var _group_cache: Dictionary = {}
var _re_group: RegEx = null
var _re_var: RegEx = null

var _icon_cache: Dictionary = {}
var _thumb_cache: Dictionary = {}

# UI
var _path_label: Label = null
var _dirty_label: Label = null
var _save_btn: Button = null
var _left_count: Label = null
var _search_edit: LineEdit = null
var _list_scroll: ScrollContainer = null
var _list_box: VBoxContainer = null
var _row_bgs: Dictionary = {}
var _row_marks: Dictionary = {}
var _inspector_scroll: ScrollContainer = null
var _inspector_box: VBoxContainer = null
var _preview_title: Label = null
var _preview_clip: Control = null
var _preview_tex: TextureRect = null
var _preview_placeholder: Label = null
var _preview_info: Label = null
var _zoom_label: Label = null
var _zoom: float = 1.0
var _preview_texture: Texture2D = null
var _open_in_browser_btn: Button = null

var _browser: Control = null
var _filter_overlay: Control = null
var _json_overlay: Control = null
var _texture_dict_overlay: Control = null
var _generic_dict_overlay: Control = null
var _resource_overlay: Control = null
var _offset_overlay: Control = null
var _offset_preview_btn: Button = null
## 攻击动作预览 / 编辑浮层（近战第一击 / 第二击 / 远程射击序列：播放预览 + 序列与时长编辑 + 拖武器图偏移）。
var _attack_overlay: Control = null
var _attack_preview_btn: Button = null
var _region_overlay: Control = null
var _region_preview_btn: Button = null
## 远程武器「子弹组」编辑器（2026-11-27 用户需求）：整组管理 + 单颗子弹字段编辑。
var _bullet_overlay: Control = null
## 专属近战连段（WeaponData.melee_combo_stages）单段编辑器浮层。
var _combo_overlay: Control = null
## 连段动作图预览浮层（ComboPreview：角色动作 + 斩击图集，可拖 fx_offset）。
var _combo_preview_overlay: Control = null
## 搓招连段（WeaponData.showdown / SHOWDOWN_CONFIG）节奏 + 动作预览编辑浮层。
var _showdown_overlay: Control = null
## 搓招连段面板右侧滚动容器 + 重开时保留的滚动位置（排序/添加/删除后不跳回顶部）。
var _showdown_scroll: ScrollContainer = null
var _showdown_scroll_keep: int = -1
## 当前正在编辑的连段下标（供资源行的「预览」按钮定位）。
var _combo_edit_index: int = 0
## bullet_data.gd 的字段中文说明（## 注释），构建子弹面板时缓存一次。
var _bullet_field_docs: Dictionary = {}
var _toast: Label = null
var _toast_tween: Tween = null

# 当前贴图/资源行（选择后只刷新这一行，避免整页重建导致滚动跳顶）
var _asset_rows: Dictionary = {}


func _ready() -> void:
	## 场景里预置的「按 F6 运行」提示只在编辑器预览里出现
	var hint: Node = get_node_or_null("EditorHint")
	if hint != null:
		hint.visible = false
		hint.queue_free()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	custom_minimum_size = Vector2(1200, 720)
	_build_theme()
	_init_regex()
	_build_ui()
	_scan_resources()
	_rebuild_list()
	_show_empty_inspector()
	resized.connect(_layout)
	_layout()


# ═══════════════════════════════════════
# 主题 / 布局
# ═══════════════════════════════════════

func _build_theme() -> void:
	_font = SystemFont.new()
	_font.font_names = PackedStringArray([
		"Microsoft YaHei UI", "Microsoft YaHei", "Segoe UI", "Noto Sans CJK SC", "sans-serif",
	])
	_font.font_weight = 400
	var th := Theme.new()
	th.default_font = _font
	th.default_font_size = EDITOR_UI.fs(14)
	theme = th


func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.color = C_BG
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)

	# 顶栏
	var top := Panel.new()
	top.name = "TopBar"
	top.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 0))
	add_child(top)

	var title := _label("物品可视化编辑器", 20, C_TEXT)
	title.position = Vector2(16, 12)
	title.size = Vector2(240, 32)
	top.add_child(title)

	_path_label = _label("", 12, C_MUTED)
	_path_label.position = Vector2(258, 18)
	_path_label.size = Vector2(400, 22)
	_path_label.clip_text = true
	top.add_child(_path_label)

	_dirty_label = _label("", 12, C_MUTED)
	_dirty_label.position = Vector2(258, 38)
	_dirty_label.size = Vector2(400, 18)
	top.add_child(_dirty_label)

	var reload := _button("重新加载", false)
	reload.name = "ReloadBtn"
	reload.pressed.connect(_reload_current)
	top.add_child(reload)

	_save_btn = _button("保存  Ctrl+S", true)
	_save_btn.name = "SaveBtn"
	_save_btn.pressed.connect(_save_current)
	top.add_child(_save_btn)

	# 左栏
	var left := Panel.new()
	left.name = "LeftPanel"
	left.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 4))
	add_child(left)

	var list_title := _label("资源列表", 16, C_TEXT)
	list_title.position = Vector2(14, 12)
	list_title.size = Vector2(160, 24)
	left.add_child(list_title)

	_left_count = _label("", 12, C_MUTED)
	_left_count.position = Vector2(140, 16)
	_left_count.size = Vector2(158, 20)
	_left_count.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	left.add_child(_left_count)

	_search_edit = LineEdit.new()
	_search_edit.position = Vector2(14, 46)
	_search_edit.size = Vector2(220, 30)
	_search_edit.placeholder_text = "搜索名称 / id / 路径…"
	_search_edit.clear_button_enabled = true
	_search_edit.text_changed.connect(_on_search_changed)
	left.add_child(_search_edit)

	var filter_btn := _button("筛选…", false)
	filter_btn.position = Vector2(244, 46)
	filter_btn.size = Vector2(96, 30)
	filter_btn.pressed.connect(_open_filter)
	left.add_child(filter_btn)

	var rescan := _button("↻", false)
	rescan.position = Vector2(312, 12)
	rescan.size = Vector2(28, 26)
	rescan.tooltip_text = "重新扫描项目里的 .tres"
	rescan.pressed.connect(func():
		_scan_resources()
		_rebuild_list()
		_toast_show("已重新扫描：%d 个资源" % _entries.size(), C_OK))
	left.add_child(rescan)

	_list_scroll = ScrollContainer.new()
	_list_scroll.position = Vector2(8, 86)
	_list_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left.add_child(_list_scroll)

	_list_box = VBoxContainer.new()
	_list_box.add_theme_constant_override("separation", 1)
	_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_scroll.add_child(_list_box)

	# 中栏：检查器
	var insp := Panel.new()
	insp.name = "InspectorPanel"
	insp.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 4))
	add_child(insp)

	_inspector_scroll = ScrollContainer.new()
	_inspector_scroll.position = Vector2(8, 8)
	_inspector_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	insp.add_child(_inspector_scroll)

	_inspector_box = VBoxContainer.new()
	_inspector_box.add_theme_constant_override("separation", 4)
	_inspector_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_inspector_scroll.add_child(_inspector_box)

	# 右栏：预览
	var right := Panel.new()
	right.name = "PreviewPanel"
	right.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 4))
	add_child(right)

	_preview_title = _label("预览", 16, C_TEXT)
	_preview_title.position = Vector2(14, 12)
	_preview_title.size = Vector2(360, 24)
	_preview_title.clip_text = true
	right.add_child(_preview_title)

	_preview_clip = Control.new()
	_preview_clip.position = Vector2(14, 44)
	_preview_clip.size = Vector2(360, 300)
	_preview_clip.clip_contents = true
	_preview_clip.mouse_filter = Control.MOUSE_FILTER_STOP
	_preview_clip.gui_input.connect(_on_preview_gui_input)
	right.add_child(_preview_clip)

	var checker := TextureRect.new()
	checker.texture = _checker_texture()
	checker.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	checker.stretch_mode = TextureRect.STRETCH_TILE
	checker.size = _preview_clip.size
	checker.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_preview_clip.add_child(checker)

	_preview_tex = TextureRect.new()
	_preview_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_preview_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_preview_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_preview_clip.add_child(_preview_tex)

	_preview_placeholder = _label("选择资源后在这里预览图像", 13, C_MUTED)
	_preview_placeholder.position = Vector2(20, 130)
	_preview_placeholder.size = Vector2(320, 40)
	_preview_placeholder.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_preview_placeholder.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_preview_clip.add_child(_preview_placeholder)

	var zoom_out := _button("－", false)
	zoom_out.position = Vector2(14, 352)
	zoom_out.size = Vector2(34, 28)
	zoom_out.pressed.connect(func(): _zoom_by(0.8))
	right.add_child(zoom_out)

	_zoom_label = _label("100%", 12, C_MUTED)
	_zoom_label.position = Vector2(52, 356)
	_zoom_label.size = Vector2(56, 20)
	_zoom_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	right.add_child(_zoom_label)

	var zoom_in := _button("＋", false)
	zoom_in.position = Vector2(112, 352)
	zoom_in.size = Vector2(34, 28)
	zoom_in.pressed.connect(func(): _zoom_by(1.25))
	right.add_child(zoom_in)

	var fit := _button("适应", false)
	fit.position = Vector2(154, 352)
	fit.size = Vector2(52, 28)
	fit.pressed.connect(_fit_zoom)
	right.add_child(fit)

	_open_in_browser_btn = _button("在浏览器中打开", false)
	_open_in_browser_btn.position = Vector2(214, 352)
	_open_in_browser_btn.size = Vector2(150, 28)
	_open_in_browser_btn.pressed.connect(_open_current_texture_browser)
	right.add_child(_open_in_browser_btn)

	_offset_preview_btn = _button("偏移预览", false)
	_offset_preview_btn.position = Vector2(14, 384)
	_offset_preview_btn.size = Vector2(180, 28)
	_offset_preview_btn.tooltip_text = "可视化调整子弹 / 武器动作 / 特效偏移（仅武器）"
	_offset_preview_btn.pressed.connect(func(): _open_offset_preview())
	right.add_child(_offset_preview_btn)

	_region_preview_btn = _button("区域预览", false)
	_region_preview_btn.position = Vector2(202, 384)
	_region_preview_btn.size = Vector2(152, 28)
	_region_preview_btn.tooltip_text = "可视化调整攻击判定区域：近战矩形 / 推击矩形+溅射圈 / 子弹射程（仅武器）"
	_region_preview_btn.pressed.connect(func(): _open_region_preview())
	right.add_child(_region_preview_btn)

	_attack_preview_btn = _button("攻击动作预览 / 编辑", false)
	_attack_preview_btn.position = Vector2(14, 416)
	_attack_preview_btn.size = Vector2(180, 28)
	_attack_preview_btn.tooltip_text = "预览并编辑武器攻击动作序列：近战第一击 / 第二击 / 远程射击（序列、每帧时长、攻击行走图、拖动武器动作图偏移）"
	_attack_preview_btn.pressed.connect(func(): _open_attack_preview())
	right.add_child(_attack_preview_btn)

	_preview_info = _label("", 12, C_MUTED)
	_preview_info.position = Vector2(14, 452)
	_preview_info.size = Vector2(360, 180)
	_preview_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	right.add_child(_preview_info)

	# Toast
	_toast = _label("", 13, C_OK)
	_toast.position = Vector2(0, 0)
	_toast.size = Vector2(400, 28)
	_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_toast.visible = false
	add_child(_toast)


func _layout() -> void:
	var w: float = size.x
	var h: float = size.y
	if w < 100.0 or h < 100.0:
		w = get_viewport_rect().size.x
		h = get_viewport_rect().size.y

	var top: Control = get_node_or_null("TopBar")
	if top != null:
		top.position = Vector2(0, 0)
		top.size = Vector2(w, 56)
	var save: Control = get_node_or_null("TopBar/SaveBtn")
	if save != null:
		save.position = Vector2(w - 150, 12)
		save.size = Vector2(134, 32)
	var reload: Control = get_node_or_null("TopBar/ReloadBtn")
	if reload != null:
		reload.position = Vector2(w - 260, 12)
		reload.size = Vector2(100, 32)
	if _path_label != null:
		_path_label.size = Vector2(maxf(200.0, w - 520.0), 22)

	var left: Control = get_node_or_null("LeftPanel")
	if left != null:
		left.position = Vector2(14, 66)
		left.size = Vector2(356, h - 80)
	if _list_scroll != null:
		_list_scroll.size = Vector2(340, h - 80 - 92)

	var right: Control = get_node_or_null("PreviewPanel")
	var right_w: float = 390.0
	if right != null:
		right.position = Vector2(w - 14 - right_w, 66)
		right.size = Vector2(right_w, h - 80)

	var insp: Control = get_node_or_null("InspectorPanel")
	if insp != null:
		insp.position = Vector2(382, 66)
		insp.size = Vector2(maxf(300.0, w - 14 - right_w - 382 - 12), h - 80)
	if _inspector_scroll != null:
		_inspector_scroll.size = insp.size - Vector2(16, 16)

	if _toast != null:
		_toast.position = Vector2((w - 400) * 0.5, h - 46)


# ═══════════════════════════════════════
# 资源扫描（只读 .tres 头部，避免一次加载 78 把武器的全部特效/音效）
# ═══════════════════════════════════════

func _scan_resources() -> void:
	_entries.clear()
	_icon_cache.clear()
	_filter.clear()
	for k: String in KIND_ORDER:
		_filter[k] = true
	_scan_dir("res://")
	_entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ia: int = KIND_ORDER.find(str(a.get("kind", K_OTHER)))
		var ib: int = KIND_ORDER.find(str(b.get("kind", K_OTHER)))
		if ia != ib:
			return ia < ib
		return str(a.get("name", "")) < str(b.get("name", "")))


func _scan_dir(dir_path: String) -> void:
	var da := DirAccess.open(dir_path)
	if da == null:
		return
	da.list_dir_begin()
	var name: String = da.get_next()
	while name != "":
		if name.begins_with("."):
			name = da.get_next()
			continue
		var full := dir_path.path_join(name)
		if da.current_is_dir():
			if name not in SKIP_DIRS:
				_scan_dir(full)
		elif name.get_extension().to_lower() == "tres":
			_entries.append(_parse_tres_header(full))
		name = da.get_next()
	da.list_dir_end()


func _parse_tres_header(path: String) -> Dictionary:
	var e: Dictionary = {
		"path": path, "kind": K_OTHER, "name": path.get_file().get_basename(),
		"id": "", "cls": "", "icon": "", "item_type": -1,
	}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return e
	var text: String = f.get_as_text()
	f.close()
	var first: String = text.get_slice("\n", 0)
	var cls: String = _between(first, "script_class=\"", "\"")
	if cls.is_empty():
		## 不是脚本资源（TileSet / DropPoolData 的子资源等）：用 gd_resource 的 type 字段
		cls = _between(first, "type=\"", "\"")
	e["cls"] = cls

	var ext: Dictionary = {}
	var item_id: String = ""
	var item_name: String = ""
	var item_type: int = -1
	var is_ranged: bool = true
	var icon_id: String = ""
	var pickup_id: String = ""
	var character_name: String = ""
	var character_id: String = ""
	var resource_id: String = ""
	var fallback_tex: String = ""
	var weapon_state: String = ""
	var icon_index: int = -1
	var icon_cols: int = 4
	var icon_rows: int = 4
	for line: String in text.split("\n"):
		var t: String = line.strip_edges()
		if t.begins_with("[ext_resource"):
			var rid: String = _between_last(t, "id=\"", "\"")
			var rp: String = _between(t, "path=\"", "\"")
			if not rid.is_empty() and not rp.is_empty():
				ext[rid] = rp
		elif t.begins_with("item_id = "):
			item_id = _value_of(t)
		elif t.begins_with("item_name = "):
			item_name = _value_of(t)
		elif t.begins_with("item_type = "):
			item_type = int(_value_of(t))
		elif t.begins_with("is_ranged = "):
			is_ranged = t.ends_with("true")
		elif t.begins_with("weapon_state_name = "):
			weapon_state = _value_of(t)
		elif t.begins_with("icon = ExtResource("):
			icon_id = _between(t, "ExtResource(\"", "\"")
		elif t.begins_with("pickup_texture = ExtResource("):
			pickup_id = _between(t, "ExtResource(\"", "\"")
		elif t.begins_with("character_name = "):
			character_name = _value_of(t)
		elif t.begins_with("character_id = "):
			character_id = _value_of(t)
		elif t.begins_with("id = "):
			resource_id = _value_of(t)
		elif t.begins_with("portrait_index = "):
			icon_index = int(_value_of(t))
		elif t.begins_with("portrait_grid_cols = "):
			icon_cols = maxi(1, int(_value_of(t)))
		elif t.begins_with("portrait_grid_rows = "):
			icon_rows = maxi(1, int(_value_of(t)))
		elif t.begins_with("portrait = ExtResource(") or t.begins_with("select_portrait = ExtResource(") \
				or t.begins_with("normal_texture = ExtResource(") or t.begins_with("texture = ExtResource("):
			fallback_tex = _between(t, "ExtResource(\"", "\"")

	var kind: String = K_OTHER
	if cls == "CharacterData":
		kind = K_PLAYER
	elif cls == "ZombieVariant":
		kind = K_ENEMY_Z
	elif cls == "SpecialEnemyData":
		kind = K_ENEMY_S
	elif cls == "ThrowableData":
		kind = K_THROW
	elif cls == "WeaponData":
		kind = K_WR if is_ranged else K_WM
	elif cls == "ItemData":
		match item_type:
			5: kind = K_AMMO
			6: kind = K_HEAL
			7: kind = K_SUPPORT
			8: kind = K_THROW
			3: kind = K_WR if is_ranged else K_ITEM
			_: kind = K_ITEM
	e["kind"] = kind
	var display_name: String = item_name
	if display_name.is_empty():
		display_name = character_name
	if display_name.is_empty():
		display_name = resource_id
	e["name"] = display_name if not display_name.is_empty() else str(e["name"])
	e["id"] = item_id if not item_id.is_empty() else (character_id if not character_id.is_empty() else resource_id)
	e["item_type"] = item_type
	var icon: String = str(ext.get(icon_id, ""))
	if icon.is_empty():
		icon = str(ext.get(pickup_id, ""))
	if icon.is_empty() and not fallback_tex.is_empty():
		icon = str(ext.get(fallback_tex, ""))
	e["icon"] = icon
	e["icon_index"] = icon_index
	e["icon_cols"] = icon_cols
	e["icon_rows"] = icon_rows
	## 武器状态名：贴图字典（weapon_walk_textures / weapon_attack_walk_textures / shove_walk_textures）的键建议用
	e["state"] = weapon_state
	return e


func _between(s: String, a: String, b: String) -> String:
	var i: int = s.find(a)
	if i < 0:
		return ""
	i += a.length()
	var j: int = s.find(b, i)
	if j < 0:
		return ""
	return s.substr(i, j - i)


## 和 _between 相同，但从右侧找起点。ext_resource 行里的 `uid="..."` 包含 `id="` 子串，
## 必须取最后一个 id=" 才是真正的资源 id（否则会把 uid 当成 id，图标全丢）。
func _between_last(s: String, a: String, b: String) -> String:
	var i: int = s.rfind(a)
	if i < 0:
		return ""
	i += a.length()
	var j: int = s.find(b, i)
	if j < 0:
		return ""
	return s.substr(i, j - i)


func _value_of(line: String) -> String:
	var i: int = line.find("= ")
	if i < 0:
		return ""
	var v: String = line.substr(i + 2).strip_edges()
	if v.begins_with("&\"") and v.ends_with("\"") and v.length() >= 3:
		v = v.substr(2, v.length() - 3)
	elif v.begins_with("\"") and v.ends_with("\"") and v.length() >= 2:
		v = v.substr(1, v.length() - 2)
	return v


# ═══════════════════════════════════════
# 左侧列表 + 筛选
# ═══════════════════════════════════════

func _on_search_changed(text: String) -> void:
	_search = text.strip_edges().to_lower()
	_rebuild_list()


func _passes(entry: Dictionary) -> bool:
	if not bool(_filter.get(str(entry.get("kind", K_OTHER)), true)):
		return false
	if _search.is_empty():
		return true
	var hay: String = ("%s %s %s" % [
		entry.get("name", ""), entry.get("id", ""), entry.get("path", "")]).to_lower()
	return hay.contains(_search)


func _rebuild_list() -> void:
	for c: Node in _list_box.get_children():
		c.queue_free()
	_row_bgs.clear()
	_row_marks.clear()
	var shown: int = 0
	var counts: Dictionary = {}
	for e: Dictionary in _entries:
		var k: String = str(e.get("kind", K_OTHER))
		counts[k] = int(counts.get(k, 0)) + 1
		if not _passes(e):
			continue
		_list_box.add_child(_make_row(e))
		shown += 1
	_left_count.text = "%d / %d" % [shown, _entries.size()]
	if shown == 0:
		var empty := _label("没有匹配的资源。\n试试放宽筛选或清空搜索。", 13, C_MUTED)
		empty.custom_minimum_size = Vector2(0, 80)
		empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_list_box.add_child(empty)


func _make_row(entry: Dictionary) -> Control:
	var path: String = str(entry.get("path", ""))
	var row := Control.new()
	row.custom_minimum_size = Vector2(0, 50)
	row.mouse_filter = Control.MOUSE_FILTER_STOP
	row.gui_input.connect(_on_row_gui_input.bind(entry))

	var bg := ColorRect.new()
	bg.color = C_ACCENT_DIM if path == _selected_path else Color(0, 0, 0, 0)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(bg)
	_row_bgs[path] = bg

	var mark := ColorRect.new()
	mark.color = C_ACCENT
	mark.position = Vector2(0, 4)
	mark.size = Vector2(3, 42)
	mark.visible = path == _selected_path
	mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(mark)
	_row_marks[path] = mark

	var icon := TextureRect.new()
	icon.position = Vector2(10, 6)
	icon.size = Vector2(38, 38)
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var tex: Texture2D = _icon_for(entry)
	if tex != null:
		icon.texture = tex
	row.add_child(icon)

	var name_label := _label(str(entry.get("name", "")), 14, C_TEXT)
	name_label.position = Vector2(56, 5)
	name_label.size = Vector2(200, 22)
	name_label.clip_text = true
	name_label.tooltip_text = path
	row.add_child(name_label)

	var sub: String = str(entry.get("id", ""))
	if sub.is_empty():
		sub = str(entry.get("path", "")).replace("res://", "")
	var sub_label := _label(sub, 11, C_MUTED)
	sub_label.position = Vector2(56, 28)
	sub_label.size = Vector2(200, 18)
	sub_label.clip_text = true
	row.add_child(sub_label)

	var kind_label := _label(str(KIND_SHORT.get(str(entry.get("kind", K_OTHER)), "其它")), 10, C_MUTED)
	kind_label.position = Vector2(258, 6)
	kind_label.size = Vector2(62, 16)
	kind_label.tooltip_text = str(KIND_LABELS.get(str(entry.get("kind", K_OTHER)), "其它"))
	kind_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(kind_label)
	return row


func _on_row_gui_input(event: InputEvent, entry: Dictionary) -> void:
	if not (event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT):
		return
	_select_entry(entry)


func _select_entry(entry: Dictionary) -> void:
	if _dirty:
		## 有未保存修改时切走：自动保存；保存失败则留在当前资源，避免丢修改。
		_save_current(false)
		if _dirty:
			return
	var old_path: String = _selected_path
	_selected_path = str(entry.get("path", ""))
	_entry = entry
	_dirty = false
	for p: String in _row_bgs.keys():
		var bg: ColorRect = _row_bgs[p]
		if is_instance_valid(bg):
			bg.color = C_ACCENT_DIM if p == _selected_path else Color(0, 0, 0, 0)
	for p: String in _row_marks.keys():
		var m: ColorRect = _row_marks[p]
		if is_instance_valid(m):
			m.visible = p == _selected_path
	var kind: String = str(entry.get("kind", K_OTHER))
	if kind == K_OTHER:
		_res = null
		_update_header()
		_show_other_resource(entry)
	else:
		_res = load(_selected_path)
		_update_header()
		if _res == null:
			_show_error("加载失败：%s" % _selected_path)
			return
		_rebuild_inspector()
	_refresh_preview_from_entry()
	if old_path != _selected_path:
		_inspector_scroll.scroll_vertical = 0


func _update_header() -> void:
	if _offset_preview_btn != null:
		_offset_preview_btn.disabled = not (_res is WeaponData)
	if _region_preview_btn != null:
		_region_preview_btn.disabled = not (_res is WeaponData)
	if _attack_preview_btn != null:
		_attack_preview_btn.disabled = not (_res is WeaponData)
	if _selected_path.is_empty():
		_path_label.text = ""
		_dirty_label.text = ""
		return
	_path_label.text = _selected_path
	if _res == null:
		_dirty_label.text = "只读（不支持可视化编辑的资源类型）"
		_dirty_label.add_theme_color_override("font_color", C_MUTED)
		return
	if _dirty:
		_dirty_label.text = "● 未保存的修改"
		_dirty_label.add_theme_color_override("font_color", C_WARN)
	else:
		_dirty_label.text = "已保存"
		_dirty_label.add_theme_color_override("font_color", C_OK)


func _icon_for(entry: Dictionary) -> Texture2D:
	var icon_path: String = str(entry.get("icon", ""))
	if icon_path.is_empty() or not ResourceLoader.exists(icon_path):
		return null
	var idx: int = int(entry.get("icon_index", -1))
	var cols: int = maxi(1, int(entry.get("icon_cols", 1)))
	var rows: int = maxi(1, int(entry.get("icon_rows", 1)))
	var key: String = "%s|%d|%d|%d" % [icon_path, idx, cols, rows]
	if _icon_cache.has(key):
		return _icon_cache[key] as Texture2D
	var tex: Texture2D = load(icon_path) as Texture2D
	if tex != null and idx >= 0 and (cols > 1 or rows > 1):
		## 玩家头像/角色图集：按 portrait_index 裁一格，列表和预览都只显示本人头像。
		var cell_w: float = float(tex.get_width()) / float(cols)
		var cell_h: float = float(tex.get_height()) / float(rows)
		var col: int = idx % cols
		var row: int = (idx / cols) % rows
		var at := AtlasTexture.new()
		at.atlas = tex
		at.region = Rect2(col * cell_w, row * cell_h, cell_w, cell_h)
		tex = at
	_icon_cache[key] = tex
	return tex


# ═══════════════════════════════════════
# 检查器
# ═══════════════════════════════════════

func _show_empty_inspector() -> void:
	_clear(_inspector_box)
	var hint := _label("左侧选择一个 .tres 开始编辑。\n\n· 支持物品 / 武器 / 投掷物的全部导出字段\n· 贴图直接显示缩略图，点「…」打开项目图像浏览器\n· Ctrl+S 保存回原文件；切换资源会自动保存当前修改", 14, C_MUTED)
	hint.custom_minimum_size = Vector2(0, 200)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_inspector_box.add_child(hint)


func _show_error(text: String) -> void:
	_clear(_inspector_box)
	_inspector_box.add_child(_label(text, 14, C_ERR))


func _show_other_resource(entry: Dictionary) -> void:
	_clear(_inspector_box)
	var head := VBoxContainer.new()
	head.add_theme_constant_override("separation", 6)
	_inspector_box.add_child(head)
	head.add_child(_label(str(entry.get("name", "")), 18, C_TEXT))
	head.add_child(_label("类型：%s" % str(entry.get("cls", "Resource")), 12, C_MUTED))
	var path := _label(str(entry.get("path", "")), 12, C_MUTED)
	path.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
	head.add_child(path)
	head.add_child(_label("这个资源类型不在物品编辑器的可视化范围内（只读）。\n物品 / 武器 / 投掷物可以直接编辑。", 13, C_MUTED))
	_preview_title.text = "预览"
	_preview_tex.texture = null
	_preview_placeholder.visible = true
	_preview_placeholder.text = "只读资源"
	_preview_info.text = ""


func _rebuild_inspector() -> void:
	_clear(_inspector_box)
	_asset_rows.clear()
	if _res == null:
		_show_empty_inspector()
		return

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 12)
	_inspector_box.add_child(head)

	var icon_rect := TextureRect.new()
	icon_rect.custom_minimum_size = Vector2(56, 56)
	icon_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon_rect.texture = _icon_for(_entry)
	head.add_child(icon_rect)

	var head_text := VBoxContainer.new()
	head_text.add_theme_constant_override("separation", 2)
	head_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(head_text)
	head_text.add_child(_label(str(_entry.get("name", "")), 18, C_TEXT))
	var cls_name: String = str(_entry.get("cls", _res.get_class()))
	var id_text: String = str(_entry.get("id", ""))
	head_text.add_child(_label("%s%s" % [cls_name, ("  ·  " + id_text) if not id_text.is_empty() else ""], 12, C_MUTED))
	var path_label := _label(_selected_path, 11, C_MUTED)
	path_label.clip_text = true
	path_label.tooltip_text = _selected_path
	head_text.add_child(path_label)
	if _is_item_kind(str(_entry.get("kind", K_OTHER))):
		var sync_hint := _label("改名 / item_id / 图标后：重跑 tools/gen_item_catalog.py 同步收藏馆", 10, C_MUTED)
		sync_hint.tooltip_text = "收藏馆列表读的是生成文件 script/item_catalog_data.gd；不重跑会显示旧名称。"
		head_text.add_child(sync_hint)

	var sep := ColorRect.new()
	sep.color = C_BORDER
	sep.custom_minimum_size = Vector2(0, 1)
	_inspector_box.add_child(sep)

	_collect_prop_info()
	_collect_field_docs()
	var groups: Array[Dictionary] = _group_plan()
	var grouped: Dictionary = {}
	for g: Dictionary in groups:
		for f: String in g.get("fields", []):
			grouped[f] = true

	var used: Dictionary = {}
	for g: Dictionary in groups:
		var fields: Array = []
		for f: String in g.get("fields", []):
			if _prop_info.has(f) and not used.has(f):
				fields.append(f)
		if fields.is_empty():
			continue
		for f: String in fields:
			used[f] = true
		_add_group(str(g.get("name", "常规")), fields)

	## 源码里没解析到分组的导出字段：兜底放「其它」
	var leftovers: Array = []
	for name: String in _prop_info.keys():
		if not used.has(name):
			leftovers.append(name)
	if not leftovers.is_empty():
		_add_group("其它", leftovers)


func _collect_prop_info() -> void:
	_prop_info.clear()
	var props: Array = _res.get_property_list()
	for p: Dictionary in props:
		var usage: int = int(p.get("usage", 0))
		if not (usage & PROPERTY_USAGE_EDITOR):
			continue
		if not (usage & PROPERTY_USAGE_STORAGE):
			continue
		var name: String = str(p.get("name", ""))
		if name.is_empty() or name == "script" or name.begins_with("resource_"):
			continue
		_prop_info[name] = p


func _init_regex() -> void:
	_re_group = RegEx.new()
	_re_group.compile("^@export_group\\(\"([^\"]*)\"\\)")
	_re_var = RegEx.new()
	_re_var.compile("^@export(?:_[a-z_]+(?:\\([^)]*\\))?)?\\s+var\\s+([A-Za-z_]\\w*)")


## 解析一个 .gd 的 @export_group / @export var 顺序；结果缓存。
func _parse_script_groups(path: String) -> Dictionary:
	if _group_cache.has(path):
		return _group_cache[path]
	var groups: Array[String] = []
	var order: Array[String] = []
	var field_group: Dictionary = {}
	var field_doc: Dictionary = {}
	var current: String = "常规"
	groups.append(current)
	var pending_doc: Array[String] = []
	var f := FileAccess.open(path, FileAccess.READ)
	if f != null:
		var text: String = f.get_as_text()
		f.close()
		for raw: String in text.split("\n"):
			var t: String = raw.strip_edges()
			if t.is_empty():
				pending_doc.clear()
				continue
			if t.begins_with("##"):
				pending_doc.append(t.substr(2).strip_edges())
				continue
			if t.begins_with("#"):
				pending_doc.clear()
				continue
			var mg := _re_group.search(t)
			if mg != null:
				current = mg.get_string(1)
				if current.is_empty():
					current = "常规"
				if not groups.has(current):
					groups.append(current)
				pending_doc.clear()
				continue
			if t.begins_with("@export_subgroup") or t.begins_with("@export_category"):
				pending_doc.clear()
				continue
			var mv := _re_var.search(t)
			if mv != null:
				var field: String = mv.get_string(1)
				if not field_group.has(field):
					order.append(field)
					field_group[field] = current
				## 行尾 ## 注释通常最贴近字段；没有行尾时才用上一行/上一段的文档注释。
				var doc: String = ""
				var hash_pos: int = t.find("##")
				if hash_pos >= 0:
					doc = t.substr(hash_pos + 2).strip_edges()
				if doc.is_empty() and not pending_doc.is_empty():
					doc = "\n".join(pending_doc).strip_edges()
				field_doc[field] = doc
				pending_doc.clear()
	var out: Dictionary = {"groups": groups, "order": order, "field_group": field_group, "field_doc": field_doc}
	_group_cache[path] = out
	return out


func _collect_field_docs() -> void:
	_field_docs.clear()
	var scr: Script = _res.get_script() as Script if _res != null else null
	while scr != null:
		var path: String = scr.resource_path
		if not path.is_empty():
			var g: Dictionary = _parse_script_groups(path)
			for field: String in (g.get("field_doc", {}) as Dictionary).keys():
				var doc: String = str((g.get("field_doc", {}) as Dictionary)[field]).strip_edges()
				if not doc.is_empty():
					_field_docs[field] = doc
		scr = scr.get_base_script()


func _is_item_kind(kind: String) -> bool:
	return kind in [K_WR, K_WM, K_HEAL, K_SUPPORT, K_THROW, K_AMMO, K_ITEM]


func _group_plan() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var index: Dictionary = {}
	var scr: Script = _res.get_script() as Script if _res != null else null
	var chain: Array[String] = []
	while scr != null:
		if not scr.resource_path.is_empty():
			chain.push_front(scr.resource_path)
		scr = scr.get_base_script()
	for path: String in chain:
		var g: Dictionary = _parse_script_groups(path)
		for name: String in g.get("groups", []):
			if not index.has(name):
				index[name] = out.size()
				out.append({"name": name, "fields": []})
		for field: String in g.get("order", []):
			var gname: String = str((g.get("field_group", {}) as Dictionary).get(field, "常规"))
			var gi: int = int(index.get(gname, -1))
			if gi < 0:
				gi = out.size()
				index[gname] = gi
				out.append({"name": gname, "fields": []})
			(out[gi]["fields"] as Array).append(field)
	return out


func _add_group(group_name: String, fields: Array) -> void:
	var head := Button.new()
	head.text = "▾  " + group_name
	head.alignment = HORIZONTAL_ALIGNMENT_LEFT
	head.focus_mode = Control.FOCUS_NONE
	head.custom_minimum_size = Vector2(0, 30)
	head.add_theme_font_override("font", _font)
	head.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
	head.add_theme_color_override("font_color", C_TEXT)
	var normal := _panel_sb(C_PANEL2, C_BORDER, 2)
	var hover := _panel_sb(Color("#343438"), C_BORDER, 2)
	var pressed := _panel_sb(Color("#202022"), C_BORDER, 2)
	head.add_theme_stylebox_override("normal", normal)
	head.add_theme_stylebox_override("hover", hover)
	head.add_theme_stylebox_override("pressed", pressed)
	_inspector_box.add_child(head)

	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 3)
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_inspector_box.add_child(body)

	head.pressed.connect(func():
		body.visible = not body.visible
		head.text = ("▸  " if not body.visible else "▾  ") + group_name)

	for field: String in fields:
		_add_property_row(body, field)


func _add_property_row(parent: VBoxContainer, prop: String) -> void:
	var info: Dictionary = _prop_info[prop]
	var row := VBoxContainer.new()
	row.add_theme_constant_override("separation", 1)
	parent.add_child(row)

	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 8)
	row.add_child(hbox)

	var name_label := _label(prop, 12, C_MUTED)
	name_label.custom_minimum_size = Vector2(156, 0)
	name_label.clip_text = true
	name_label.tooltip_text = "%s\n类型：%s" % [prop, _type_name(int(info.get("type", 0)))]
	if prop == "item_id":
		name_label.tooltip_text += "\n⚠ 改 item_id 不会自动更新掉落池 / 存档 / 收藏目录引用"
	hbox.add_child(name_label)

	var editor: Control = _build_editor(prop, info)
	editor.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hbox.add_child(editor)

	## 武器状态名容易被误认成状态机路由：把 get_state_node_name() 的实际值标在旁边。
	## 放在源码注释**上面**，保证不用滚到底就能看到。
	if prop == "weapon_state_name" and _res != null and _res.has_method("get_state_node_name"):
		var route_margin := MarginContainer.new()
		route_margin.add_theme_constant_override("margin_left", 8)
		route_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var route_label := _label(
			"状态机路由 → %s（get_state_node_name()，不是上面这个字段）"
			% str(_res.call("get_state_node_name")), 10, Color("#6f9f6f"))
		route_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		route_margin.add_child(route_label)
		row.add_child(route_margin)

	## 源码里的 ## 注释：放在属性名/编辑器下面，灰色小字，自动折行。
	var doc: String = str(_field_docs.get(prop, "")).strip_edges()
	if not doc.is_empty():
		var margin := MarginContainer.new()
		margin.add_theme_constant_override("margin_left", 8)
		margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var doc_label := _label(doc, 11, Color("#8f8f8f"))
		doc_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		doc_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		doc_label.custom_minimum_size = Vector2(0, 0)
		margin.add_child(doc_label)
		row.add_child(margin)

	var line := ColorRect.new()
	line.color = Color(1, 1, 1, 0.035)
	line.custom_minimum_size = Vector2(0, 1)
	parent.add_child(line)


func _build_editor(prop: String, info: Dictionary) -> Control:
	var type: int = int(info.get("type", 0))
	var hint: int = int(info.get("hint", 0))
	var hint_string: String = str(info.get("hint_string", ""))
	var value: Variant = _res.get(prop)

	if prop == "showdown" and _res is WeaponData:
		## 搓招连段：摘要 + 「编辑 / 节奏预览」浮层（字段 + 时间轴/动作图集预览）。
		return _build_showdown_row()

	if FRIENDLY_ENUMS.has(prop):
		return _build_friendly_enum(prop, FRIENDLY_ENUMS[prop], int(value))

	match type:
		TYPE_BOOL:
			var cb := CheckBox.new()
			cb.button_pressed = bool(value)
			cb.focus_mode = Control.FOCUS_NONE
			cb.toggled.connect(func(on: bool): _set_prop(prop, on))
			return cb
		TYPE_INT:
			if hint == PROPERTY_HINT_ENUM:
				return _build_enum(prop, hint_string, int(value))
			return _build_spin(prop, value, hint, hint_string, true)
		TYPE_FLOAT:
			return _build_spin(prop, value, hint, hint_string, false)
		TYPE_STRING:
			if hint == PROPERTY_HINT_ENUM:
				return _build_string_enum(prop, hint_string, str(value))
			if hint == PROPERTY_HINT_MULTILINE_TEXT:
				var te := TextEdit.new()
				te.text = str(value)
				te.custom_minimum_size = Vector2(0, 84)
				te.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
				te.add_theme_font_override("font", _font)
				te.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
				te.text_changed.connect(func(): _set_prop(prop, te.text))
				return te
			var le := LineEdit.new()
			le.text = str(value)
			le.add_theme_font_override("font", _font)
			le.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
			le.text_changed.connect(func(t: String): _set_prop(prop, t))
			return le
		TYPE_STRING_NAME:
			var sn := LineEdit.new()
			sn.text = str(value)
			sn.add_theme_font_override("font", _font)
			sn.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
			sn.text_changed.connect(func(t: String): _set_prop(prop, StringName(t)))
			return sn
		TYPE_COLOR:
			var cp := ColorPickerButton.new()
			cp.color = value if value is Color else Color.WHITE
			cp.custom_minimum_size = Vector2(90, 30)
			cp.edit_alpha = true
			cp.color_changed.connect(func(c: Color): _set_prop(prop, c))
			return cp
		TYPE_VECTOR2:
			return _build_vector2(prop, value)
		TYPE_OBJECT:
			return _build_object_editor(prop, info, value as Resource)
		TYPE_ARRAY:
			return _build_array_editor(prop, info, value as Array)
		TYPE_DICTIONARY:
			return _build_dict_editor(prop, value as Dictionary)
	return _label("暂不支持的类型 (%s)" % _type_name(type), 12, C_MUTED)


## 源码里没写 hint 的枚举（item_type 等），按类定义补一份可读下拉。
const FRIENDLY_ENUMS := {
	"item_type": [
		["消耗品", 0], ["材料", 1], ["关键道具", 2], ["武器", 3], ["防具", 4],
		["弹药", 5], ["治疗品", 6], ["辅助品", 7], ["投掷物", 8],
	],
	"fire_mode": [["TAP（点按）", 0], ["HOLD（按住连发）", 1]],
	"reload_mode": [["NORMAL（一次装满）", 0], ["SHOTGUN（逐发装填）", 1]],
}


func _build_string_enum(prop: String, hint_string: String, current: String) -> Control:
	var ob := OptionButton.new()
	ob.focus_mode = Control.FOCUS_NONE
	var parts: PackedStringArray = hint_string.split(",")
	var selected: int = 0
	for i: int in range(parts.size()):
		var v: String = parts[i]
		ob.add_item(v, i)
		ob.set_item_metadata(i, v)
		if v == current:
			selected = i
	if ob.item_count > 0:
		ob.select(selected)
	ob.item_selected.connect(func(idx: int): _set_prop(prop, str(ob.get_item_metadata(idx))))
	return ob


func _build_friendly_enum(prop: String, table: Array, current: int) -> Control:
	var ob := OptionButton.new()
	ob.focus_mode = Control.FOCUS_NONE
	var selected: int = 0
	for i: int in range(table.size()):
		var row: Array = table[i]
		ob.add_item(str(row[0]), i)
		ob.set_item_metadata(i, int(row[1]))
		if int(row[1]) == current:
			selected = i
	if ob.item_count > 0:
		ob.select(selected)
	ob.item_selected.connect(func(idx: int):
		var v: Variant = ob.get_item_metadata(idx)
		_set_prop(prop, int(v)))
	return ob


func _build_enum(prop: String, hint_string: String, current: int) -> Control:
	var ob := OptionButton.new()
	ob.focus_mode = Control.FOCUS_NONE
	var selected: int = 0
	var parts: PackedStringArray = hint_string.split(",")
	for i: int in range(parts.size()):
		var part: String = parts[i]
		var label: String = part
		var val: int = i
		var colon: int = part.rfind(":")
		if colon >= 0:
			label = part.substr(0, colon)
			val = int(part.substr(colon + 1))
		ob.add_item(label, i)
		ob.set_item_metadata(i, val)
		if val == current:
			selected = i
	if ob.item_count > 0:
		ob.select(selected)
	ob.item_selected.connect(func(idx: int):
		var v: Variant = ob.get_item_metadata(idx)
		_set_prop(prop, int(v)))
	return ob


func _build_spin(prop: String, value: Variant, hint: int, hint_string: String, is_int: bool) -> Control:
	var sb := SpinBox.new()
	sb.min_value = -1000000.0
	sb.max_value = 1000000.0
	sb.step = 1.0 if is_int else 0.01
	sb.allow_greater = true
	sb.allow_lesser = true
	sb.custom_minimum_size = Vector2(120, 28)
	if hint == PROPERTY_HINT_RANGE and not hint_string.is_empty():
		var p: PackedStringArray = hint_string.split(",")
		if p.size() >= 2:
			sb.min_value = float(p[0])
			sb.max_value = float(p[1])
		if p.size() >= 3:
			var s: float = float(p[2])
			if s > 0.0:
				sb.step = s if not is_int else maxf(1.0, s)
	if is_int:
		sb.value = float(int(value))
		sb.rounded = true
	else:
		sb.value = float(value)
	sb.value_changed.connect(func(v: float):
		_set_prop(prop, int(round(v)) if is_int else v))
	return sb


func _build_vector2(prop: String, value: Variant) -> Control:
	var v: Vector2 = value if value is Vector2 else Vector2.ZERO
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	var sx := SpinBox.new()
	sx.min_value = -100000.0
	sx.max_value = 100000.0
	sx.step = 1.0
	sx.value = v.x
	sx.custom_minimum_size = Vector2(86, 28)
	var sy := SpinBox.new()
	sy.min_value = -100000.0
	sy.max_value = 100000.0
	sy.step = 1.0
	sy.value = v.y
	sy.custom_minimum_size = Vector2(86, 28)
	sx.value_changed.connect(func(x: float): _set_prop(prop, Vector2(x, sy.value)))
	sy.value_changed.connect(func(y: float): _set_prop(prop, Vector2(sx.value, y)))
	box.add_child(sx)
	box.add_child(sy)
	return box


func _build_object_editor(prop: String, info: Dictionary, obj: Resource) -> Control:
	var hint_string: String = str(info.get("hint_string", ""))
	var mode: int = MODE_RESOURCE
	if hint_string == "Texture2D" or obj is Texture2D:
		mode = MODE_TEXTURE
	elif hint_string == "AudioStream" or obj is AudioStream:
		mode = MODE_AUDIO
	elif hint_string == "PackedScene" or obj is PackedScene:
		mode = MODE_SCENE
	return _build_asset_row(prop, obj, mode)


func _build_asset_row(prop: String, obj: Resource, mode: int) -> Control:
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 6)

	var thumb: TextureRect = null
	if mode == MODE_TEXTURE:
		thumb = TextureRect.new()
		thumb.custom_minimum_size = Vector2(44, 44)
		thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		thumb.texture = obj as Texture2D
		thumb.mouse_filter = Control.MOUSE_FILTER_STOP
		thumb.gui_input.connect(func(ev: InputEvent):
			if ev is InputEventMouseButton and ev.pressed and ev.button_index == MOUSE_BUTTON_LEFT:
				_preview_show(obj as Texture2D, _res_path_of(obj), prop)
				_open_browser(mode, _res_path_of(obj), func(path: String): _set_texture_prop(prop, path))
		)
		box.add_child(thumb)

	var full_path: String = _res_path_of(obj)
	var path_label := _label(full_path.get_file() if not full_path.is_empty() else "（未设置）", 11, C_MUTED)
	path_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	path_label.clip_text = true
	path_label.tooltip_text = full_path
	box.add_child(path_label)

	var pick := _button("…", false)
	pick.custom_minimum_size = Vector2(30, 28)
	pick.pressed.connect(func(): _open_browser_for_prop(prop, mode))
	box.add_child(pick)

	if mode == MODE_AUDIO:
		var play := _button("▶", false)
		play.custom_minimum_size = Vector2(30, 28)
		play.pressed.connect(func():
			if obj is AudioStream and obj != null:
				var player := AudioStreamPlayer.new()
				player.stream = obj as AudioStream
				add_child(player)
				player.finished.connect(player.queue_free)
				player.play())
		box.add_child(play)

	var clear := _button("✕", false)
	clear.custom_minimum_size = Vector2(30, 28)
	clear.pressed.connect(func(): _set_prop(prop, null))
	box.add_child(clear)

	_asset_rows[prop] = {"path": path_label, "thumb": thumb, "obj": obj}
	return box


func _build_array_editor(prop: String, info: Dictionary, arr: Array) -> Control:
	var hint_string: String = str(info.get("hint_string", ""))
	## 远程武器 bullet_list：原实现只显示「资源数组 · N 项」摘要，无法管理。
	if prop == "bullet_list":
		return _build_bullet_list_editor(arr)
	if prop == "melee_combo_stages":
		return _build_combo_list_editor(arr)
	if prop in ["melee_hit_at_sequence_indices", "melee_attack2_hit_at_sequence_indices"]:
		return _build_int_array_dialog_row(prop, arr)
	if hint_string.begins_with("4:") or hint_string.begins_with("21:"):
		## Array[String] / Array[StringName]：一行一项（用换行分隔，避免台词里的逗号被拆开）
		var te := TextEdit.new()
		var lines: Array[String] = []
		for v: Variant in arr:
			lines.append(str(v))
		te.text = "\n".join(lines)
		te.custom_minimum_size = Vector2(0, 74)
		te.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
		te.add_theme_font_override("font", _font)
		te.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
		var is_string_name: bool = hint_string.begins_with("21:")
		te.text_changed.connect(func():
			var lines_out: Array[String] = []
			for line: String in te.text.split("\n"):
				if not line.strip_edges().is_empty():
					lines_out.append(line.strip_edges())
			if is_string_name:
				var out_n: Array[StringName] = []
				for v: String in lines_out:
					out_n.append(StringName(v))
				_set_prop(prop, out_n)
			else:
				_set_prop(prop, lines_out))
		return te
	if hint_string.begins_with("2:") or hint_string.begins_with("3:"):
		## 数值数组（Array[int] / Array[float]）：摘要 + 「编辑…」行式弹窗
		## （同字典弹窗：添加 / 删除 / 排序 / 逐项改值，条目数不设上限）。
		var is_int: bool = hint_string.begins_with("2:")
		var num_box := HBoxContainer.new()
		num_box.add_theme_constant_override("separation", 8)
		var num_lbl := _label(_array_summary_text(arr, not is_int), 12, C_MUTED)
		num_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		num_lbl.clip_text = true
		num_lbl.tooltip_text = _array_full_text(arr, not is_int)
		num_box.add_child(num_lbl)
		var num_btn := _button("编辑…", false)
		num_btn.custom_minimum_size = Vector2(64, 28)
		num_btn.tooltip_text = "打开行式数组编辑（添加 / 删除 / 调顺序，条目数不设上限）"
		num_btn.pressed.connect(func():
			var cur_a: Array = _res.get(prop) if _res != null and _res.get(prop) is Array else []
			_open_array_dialog(prop, cur_a, not is_int))
		num_box.add_child(num_btn)
		return num_box

	var summary := _label("资源数组 · %d 项" % arr.size(), 12, C_MUTED)
	var paths: Array[String] = []
	for v: Variant in arr:
		if v is Resource and not (v as Resource).resource_path.is_empty():
			paths.append((v as Resource).resource_path)
	if not paths.is_empty():
		summary.tooltip_text = "\n".join(paths)
		summary.text += "（鼠标悬停查看路径）"
	return summary


## ── 专属近战连段（WeaponData.melee_combo_stages）────────────────────────────
## 2026-12-31 用户需求：武器三段斩的动作图集（fx_sheet/fx_fire_sheet）与角色动作序列
## （char_sequence/char_frame_msec）要能在物品编辑器里直接改。
## 每段：摘要 + 编辑（弹出字段面板，按 melee_combo_stage.gd 的 @export_group 分组并显示中文说明）
## + 上移/下移/复制/删除；底部可追加一段。内嵌 SubResource 直接写回同一对象，随武器 .tres 保存。
func _build_combo_list_editor(arr: Array) -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	if arr.is_empty():
		box.add_child(_label("（未配置专属连段：按确认键走通用近战单次攻击）", 11, C_MUTED))
	for i: int in arr.size():
		if not (arr[i] is MeleeComboStage):
			box.add_child(_label("#%d 非 MeleeComboStage：%s" % [i + 1, str(arr[i])], 11, C_ERR))
			continue
		var stage: MeleeComboStage = arr[i] as MeleeComboStage
		var idx: int = i
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 4)
		var sheet_name: String = "无图集"
		if stage.fx_sheet != null:
			sheet_name = stage.fx_sheet.resource_path.get_file() if not stage.fx_sheet.resource_path.is_empty() else "内嵌图集"
		var seq_txt: String = str(stage.char_sequence)
		var summary := _label("#%d  ×%.2f%s · 矩形 %d×%d 格 · 起手 %d / 总 %d ms · 动作 %s · 图集 %s" % [
			i + 1, stage.damage_mult,
			(" +%.0f%%" % stage.damage_bonus_percent) if stage.damage_bonus_enabled else "",
			stage.range_cells.x, stage.range_cells.y, stage.startup_msec, stage.total_msec,
			seq_txt, sheet_name], 11, C_TEXT)
		summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		summary.clip_text = true
		summary.tooltip_text = summary.text
		row.add_child(summary)
		var edit := _button("编辑", false)
		edit.custom_minimum_size = Vector2(52, 26)
		edit.pressed.connect(func(): _open_combo_stage_editor(stage, idx))
		row.add_child(edit)
		var up := _button("↑", false)
		up.custom_minimum_size = Vector2(28, 26)
		up.pressed.connect(func(): _move_combo_stage(idx, -1))
		row.add_child(up)
		var down := _button("↓", false)
		down.custom_minimum_size = Vector2(28, 26)
		down.pressed.connect(func(): _move_combo_stage(idx, 1))
		row.add_child(down)
		var dup := _button("复", false)
		dup.custom_minimum_size = Vector2(32, 26)
		dup.tooltip_text = "复制这一段（微调不同段的数值）"
		dup.pressed.connect(func(): _duplicate_combo_stage(idx))
		row.add_child(dup)
		var del := _button("删", false)
		del.custom_minimum_size = Vector2(32, 26)
		del.pressed.connect(func(): _delete_combo_stage(idx))
		row.add_child(del)
		box.add_child(row)
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 4)
	var add_new := _button("+ 新建一段", false)
	add_new.pressed.connect(func():
		var list: Array = _combo_list_copy()
		list.append(MeleeComboStage.new())
		_apply_combo_list(list))
	actions.add_child(add_new)
	box.add_child(actions)
	return box


func _combo_list_copy() -> Array:
	var out: Array = []
	if _res == null:
		return out
	var value: Variant = _res.get("melee_combo_stages")
	if value is Array:
		out = (value as Array).duplicate()
	return out


func _apply_combo_list(list: Array) -> void:
	if _res == null:
		return
	var typed: Array[MeleeComboStage] = []
	for value: Variant in list:
		if value is MeleeComboStage:
			typed.append(value as MeleeComboStage)
	_res.set("melee_combo_stages", typed)
	_dirty = true
	_update_header()
	_rebuild_inspector()


func _move_combo_stage(index: int, delta: int) -> void:
	var list: Array = _combo_list_copy()
	var target: int = index + delta
	if index < 0 or index >= list.size() or target < 0 or target >= list.size():
		return
	var tmp: Variant = list[target]
	list[target] = list[index]
	list[index] = tmp
	_apply_combo_list(list)


func _duplicate_combo_stage(index: int) -> void:
	var list: Array = _combo_list_copy()
	if index < 0 or index >= list.size():
		return
	var src: Variant = list[index]
	if src is MeleeComboStage:
		var copy: MeleeComboStage = (src as MeleeComboStage).duplicate(true) as MeleeComboStage
		list.insert(index + 1, copy)
		_apply_combo_list(list)


func _delete_combo_stage(index: int) -> void:
	var list: Array = _combo_list_copy()
	if index < 0 or index >= list.size():
		return
	list.remove_at(index)
	_apply_combo_list(list)


func _open_combo_stage_editor(stage: MeleeComboStage, index: int) -> void:
	if _combo_overlay != null:
		return
	_combo_edit_index = index
	var vp: Vector2 = get_viewport_rect().size
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)
	_combo_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	panel.size = Vector2(minf(980.0, vp.x - 60.0), minf(780.0, vp.y - 60.0))
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)

	var title := _label("连段 第 %d 段（MeleeComboStage）" % (index + 1), 15, C_TEXT)
	title.position = Vector2(18, 12)
	title.size = Vector2(panel.size.x - 290, 24)
	panel.add_child(title)

	## 动作图预览（2026-12-31 用户需求：像武器偏移预览那样可视化微调三连斩的图集与偏移）
	var pv_btn := _button("动作图预览 / 微调", false)
	pv_btn.position = Vector2(panel.size.x - 268, 10)
	pv_btn.size = Vector2(150, 30)
	pv_btn.tooltip_text = "预览本段的角色动作 + 斩击图集（按方向取行），拖动图集改 fx_offset"
	pv_btn.pressed.connect(func(): _open_combo_preview(stage, index))
	panel.add_child(pv_btn)

	var close := _button("关闭", true)
	close.position = Vector2(panel.size.x - 108, 10)
	close.size = Vector2(90, 30)
	close.pressed.connect(func():
		if _combo_preview_overlay != null:
			_combo_preview_overlay.queue_free()
			_combo_preview_overlay = null
		overlay.queue_free()
		_combo_overlay = null
		_rebuild_inspector())
	panel.add_child(close)

	var scroll := ScrollContainer.new()
	scroll.position = Vector2(14, 46)
	scroll.size = panel.size - Vector2(28, 60)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.custom_minimum_size = Vector2(scroll.size.x - 22, 0)
	vb.add_theme_constant_override("separation", 2)
	scroll.add_child(vb)
	_build_combo_fields(vb, stage)


func _combo_prop_info(stage: MeleeComboStage) -> Dictionary:
	var out: Dictionary = {}
	for p: Dictionary in stage.get_property_list():
		var usage: int = int(p.get("usage", 0))
		if usage & PROPERTY_USAGE_EDITOR == 0 or usage & PROPERTY_USAGE_STORAGE == 0:
			continue
		var prop: String = str(p.get("name", ""))
		if prop in ["script", "resource_local_to_scene", "resource_path", "resource_name"]:
			continue
		out[prop] = p
	return out


func _build_combo_fields(parent: VBoxContainer, stage: MeleeComboStage) -> void:
	var infos: Dictionary = _combo_prop_info(stage)
	var parsed: Dictionary = _parse_script_groups("res://script/melee_combo_stage.gd")
	var docs: Dictionary = parsed.get("field_doc", {})
	var index: Dictionary = {}
	var groups: Array[Dictionary] = []
	for gname: String in parsed.get("groups", []):
		if not index.has(gname):
			index[gname] = groups.size()
			groups.append({"name": gname, "fields": []})
	for field: String in parsed.get("order", []):
		var gname: String = str((parsed.get("field_group", {}) as Dictionary).get(field, "常规"))
		if not index.has(gname):
			index[gname] = groups.size()
			groups.append({"name": gname, "fields": []})
		(groups[int(index[gname])]["fields"] as Array).append(field)
	var seen: Dictionary = {}
	for group: Dictionary in groups:
		var usable: Array[String] = []
		for field: String in (group.get("fields", []) as Array):
			if infos.has(field) and not seen.has(field):
				usable.append(field)
		if usable.is_empty():
			continue
		parent.add_child(_label("▾  %s" % str(group.get("name", "字段")), 12, C_ACCENT))
		for field: String in usable:
			seen[field] = true
			_add_combo_field_row(parent, stage, field, infos[field], str(docs.get(field, "")))
	var rest: Array[String] = []
	for field: String in infos.keys():
		if not seen.has(field):
			rest.append(field)
	rest.sort()
	if not rest.is_empty():
		parent.add_child(_label("▾  其它", 12, C_ACCENT))
		for field: String in rest:
			_add_combo_field_row(parent, stage, field, infos[field], str(docs.get(field, "")))


func _add_combo_field_row(parent: VBoxContainer, stage: MeleeComboStage, prop: String, info: Dictionary, doc: String) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	parent.add_child(row)
	var name_label := _label(prop, 11, C_MUTED)
	name_label.custom_minimum_size = Vector2(176, 0)
	name_label.clip_text = true
	name_label.tooltip_text = "%s\n类型：%s" % [prop, _type_name(int(info.get("type", 0)))]
	row.add_child(name_label)
	var editor: Control = _combo_field_control(stage, prop, info)
	editor.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(editor)
	var doc_clean: String = doc.strip_edges()
	if not doc_clean.is_empty():
		var doc_margin := MarginContainer.new()
		doc_margin.add_theme_constant_override("margin_left", 184)
		doc_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var doc_label := _label(doc_clean, 10, Color("#8f8f8f"))
		doc_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		doc_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		doc_margin.add_child(doc_label)
		parent.add_child(doc_margin)


func _combo_field_control(stage: Resource, prop: String, info: Dictionary, on_change: Callable = Callable()) -> Control:
	var type: int = int(info.get("type", 0))
	var hint: int = int(info.get("hint", 0))
	var hint_string: String = str(info.get("hint_string", ""))
	var value: Variant = stage.get(prop)
	var apply := func(v: Variant):
		stage.set(prop, v)
		_dirty = true
		_update_header()
		if on_change.is_valid():
			on_change.call()

	if type == TYPE_BOOL:
		var cb := CheckBox.new()
		cb.button_pressed = bool(value)
		cb.text = "开 / 关"
		cb.add_theme_font_override("font", _font)
		cb.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		cb.toggled.connect(func(on: bool): apply.call(on))
		return cb

	if hint == PROPERTY_HINT_ENUM and type == TYPE_INT:
		var names: Array[String] = []
		for part: String in hint_string.split(","):
			names.append(part.get_slice(":", 0))
		var opt := OptionButton.new()
		opt.add_theme_font_override("font", _font)
		opt.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		for n: String in names:
			opt.add_item(n)
		opt.select(clampi(int(value), 0, maxi(0, names.size() - 1)))
		opt.item_selected.connect(func(i: int): apply.call(i))
		return opt

	if type == TYPE_INT or type == TYPE_FLOAT:
		var spin := SpinBox.new()
		spin.add_theme_font_override("font", _font)
		spin.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		var rng := Vector3(-100000.0, 100000.0, 1.0)
		if hint == PROPERTY_HINT_RANGE:
			rng = _parse_range(hint_string)
		else:
			rng.z = 1.0 if type == TYPE_INT else 0.01
		spin.min_value = rng.x
		spin.max_value = rng.y
		spin.step = rng.z
		spin.allow_greater = true
		spin.allow_lesser = true
		spin.set_value_no_signal(float(value))
		spin.value_changed.connect(func(v: float):
			apply.call(int(round(v)) if type == TYPE_INT else v))
		return spin

	if type == TYPE_STRING:
		var le := LineEdit.new()
		le.text = str(value)
		le.add_theme_font_override("font", _font)
		le.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		var last: String = le.text
		var commit := func():
			if le.text == last:
				return
			last = le.text
			apply.call(le.text)
		le.text_submitted.connect(func(_t: String): commit.call())
		le.focus_exited.connect(func(): commit.call())
		return le

	if type == TYPE_VECTOR2:
		var box := HBoxContainer.new()
		box.add_theme_constant_override("separation", 4)
		var x_spin := SpinBox.new()
		var y_spin := SpinBox.new()
		for spin2: SpinBox in [x_spin, y_spin]:
			spin2.min_value = -4096.0
			spin2.max_value = 4096.0
			spin2.step = 0.1
			spin2.allow_greater = true
			spin2.allow_lesser = true
			spin2.add_theme_font_override("font", _font)
			spin2.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
			spin2.custom_minimum_size = Vector2(130, 0)
			box.add_child(spin2)
		var vec: Vector2 = value if value is Vector2 else Vector2.ZERO
		x_spin.set_value_no_signal(vec.x)
		y_spin.set_value_no_signal(vec.y)
		var push := func():
			apply.call(Vector2(float(x_spin.value), float(y_spin.value)))
		x_spin.value_changed.connect(func(_v: float): push.call())
		y_spin.value_changed.connect(func(_v: float): push.call())
		return box

	if type == TYPE_VECTOR2I:
		var wrap := HBoxContainer.new()
		wrap.add_theme_constant_override("separation", 4)
		var ix := SpinBox.new()
		var iy := SpinBox.new()
		for spin3: SpinBox in [ix, iy]:
			spin3.min_value = 0.0
			spin3.max_value = 99.0
			spin3.step = 1.0
			spin3.allow_greater = true
			spin3.add_theme_font_override("font", _font)
			spin3.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
			spin3.custom_minimum_size = Vector2(130, 0)
		var v2i: Vector2i = value if value is Vector2i else Vector2i(3, 1)
		ix.set_value_no_signal(v2i.x)
		iy.set_value_no_signal(v2i.y)
		var lx := _label("宽（横格）", 10, C_MUTED)
		var ly := _label("深（前格）", 10, C_MUTED)
		var push_i := func():
			apply.call(Vector2i(int(round(ix.value)), int(round(iy.value))))
		ix.value_changed.connect(func(_v: float): push_i.call())
		iy.value_changed.connect(func(_v: float): push_i.call())
		wrap.add_child(ix); wrap.add_child(lx); wrap.add_child(iy); wrap.add_child(ly)
		return wrap

	if prop in ["fx_frame_offsets", "fx_step_offsets", "fx_char_offsets"]:
		## 偏移表（旧逐帧 Vector2 数组 / 新四方向表）：都只在「偏移预览（斩击图集）」里逐项微调。
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 6)
		var summary: String = ""
		var s_ffo: Array = stage.get("fx_frame_offsets") if stage.get("fx_frame_offsets") is Array else []
		var s_ff: Array = stage.get("char_sequence") if stage.get("char_sequence") is Array else []
		var s_so: Dictionary = stage.get("fx_step_offsets") if stage.get("fx_step_offsets") is Dictionary else {}
		var s_co: Dictionary = stage.get("fx_char_offsets") if stage.get("fx_char_offsets") is Dictionary else {}
		match prop:
			"fx_frame_offsets":
				summary = "旧逐帧偏移：已设 %d / %d 步（不分角色/方向，新配置请用下面两张表）" % [
					mini(s_ffo.size(), maxi(1, s_ff.size())), maxi(1, s_ff.size())]
			"fx_step_offsets":
				summary = "按步号四方向偏移：%d 项（键 `角色:步号`，四方向各一份）" % s_so.size()
			_:
				summary = "角色基线四方向偏移：%d 项（键 `角色`，所有步共用）" % s_co.size()
		var lbl := _label(summary, 11, C_MUTED)
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.clip_text = true
		var tip_lines: Array[String] = []
		var raw_val: Variant = stage.get(prop)
		if raw_val is Dictionary:
			for k: Variant in (raw_val as Dictionary).keys():
				tip_lines.append(str(k))
		elif raw_val is Array:
			for v: Variant in (raw_val as Array):
				tip_lines.append(str(v))
		lbl.tooltip_text = "\n".join(tip_lines)
		hb.add_child(lbl)
		var pv2 := _button("预览编辑", false)
		pv2.custom_minimum_size = Vector2(84, 26)
		var idx2: int = 0 if _is_showdown_stage(stage) else _combo_edit_index
		pv2.pressed.connect(func(): _open_combo_preview(stage, idx2))
		hb.add_child(pv2)
		return hb

	if prop == "fx_entries":
		var summary_cycle := _label("多图集轮换列表：在「搓招连段」面板里逐条编辑（图集 / 列映射字典 / 适用段 / 偏移）", 11, C_MUTED)
		return summary_cycle
	if prop == "walk_sheets":
		return _label("多张行走图：在「搓招连段」面板里逐张编辑，配合 char_frame_sheets 逐帧选用", 11, C_MUTED)
	if prop == "fx_seq_cols":
		## 图集列映射：与单体动作图 seq_cols 同款字典编辑（键=角色动作步号，值=图集列号）。
		var fsc_box := HBoxContainer.new()
		fsc_box.add_theme_constant_override("separation", 6)
		var fsc_dict: Dictionary = value if value is Dictionary else {}
		var fsc_lbl := _label("%d 项（空=按步号顺序取列）" % fsc_dict.size(), 11, C_MUTED)
		fsc_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		fsc_lbl.clip_text = true
		fsc_box.add_child(fsc_lbl)
		var fsc_btn := _button("编辑字典…", false)
		fsc_btn.custom_minimum_size = Vector2(86, 26)
		fsc_btn.tooltip_text = "角色动作步号 → 图集列号（空=按步号顺序；非空时缺键的步不显示）"
		var fsc_stage_ref: Resource = stage
		fsc_btn.pressed.connect(func():
			var ti: Dictionary = _dict_type_info("fx_seq_cols", fsc_dict)
			ti["label"] = "int（图集列号）"
			var fsc_ctx: Dictionary = _fx_dict_preview_ctx(fsc_stage_ref, "fx_seq_cols")
			_open_generic_dict_dialog("fx_seq_cols", fsc_dict, ti, fsc_stage_ref, Callable(), "角色动作步号 → 图集列号（fx_seq_cols）", fsc_ctx))
		fsc_box.add_child(fsc_btn)
		return fsc_box

	if type == TYPE_ARRAY:
		## 数值数组（Array[int] / Array[float]，如 char_sequence / hit_damage_mults）：
		## 单行输入塞不下长序列（24 步动作序列只能露出尾巴），改为「摘要 + 编辑…」
		## 打开行式数组弹窗（逐项改值 / 添加 / 删除 / 排序，条目数不设上限）。
		var is_float_arr: bool = hint_string.begins_with("3:")
		if not is_float_arr and value is Array and not (value as Array).is_empty():
			var first_v: Variant = (value as Array)[0]
			if first_v is float:
				is_float_arr = true
		if hint_string.begins_with("5:") \
				or (value is Array and not (value as Array).is_empty() and (value as Array)[0] is Vector2):
			var summary_v := _label("Vector2 数组：在「动作图预览 / 微调」里拖动编辑", 11, C_MUTED)
			return summary_v
		if hint_string.begins_with("4:") or hint_string.begins_with("21:"):
			## 字符串 / StringName 数组：多行文本（一行一项，避免台词里的逗号被拆开）。
			var te := TextEdit.new()
			var init_lines: Array[String] = []
			if value is Array:
				for item_s: Variant in (value as Array):
					init_lines.append(str(item_s))
			te.text = "\n".join(init_lines)
			te.custom_minimum_size = Vector2(0, 74)
			te.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
			te.add_theme_font_override("font", _font)
			te.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
			var is_sn: bool = hint_string.begins_with("21:")
			te.text_changed.connect(func():
				var out_s: Array = []
				for line: String in te.text.split("\n"):
					var tline: String = line.strip_edges()
					if tline.is_empty():
						continue
					out_s.append(StringName(tline) if is_sn else tline)
				apply.call(out_s))
			return te
		var arr_preview_ctx: Dictionary = _array_preview_ctx_for(stage, prop)
		var arr_hint: String = ""
		var arr_empty_note: String = "空"
		match prop:
			"char_sequence":
				arr_hint = "每项 = 角色动作帧 char_idx（对应行走图格子）；行序就是动作步号（命中帧 / 图集列映射都按这个步号）。行内预览随数值、方向、顺序实时更新。"
			"char_frame_sheets":
				arr_hint = "每项 = 该步用 walk_sheets 第几张（0 起，可重复，越界按最后一张）；行内预览 = 该步实际使用的行走图帧。"
			"hit_frames":
				arr_empty_note = "空 = 按段数自动均分"
				var hit_steps: int = int(stage.call("get_sequence_frame_count")) \
					if stage.has_method("get_sequence_frame_count") else _preview_char_sequence(stage).size()
				arr_hint = "命中帧数组：每项 = 动作序列步号（0 起，共 %d 步）；每项触发一段命中，按顺序取 hit_damage_mults 倍率。留空 = 自动均分；行内预览 = 该步角色动作帧。" % hit_steps
			"fx_sequence":
				arr_hint = "每项 = 图集轮换条目下标（0 起，可重复）；行内预览 = 该条目图集第一帧。"
		var arr_box := HBoxContainer.new()
		arr_box.add_theme_constant_override("separation", 6)
		var arr_lbl := _label("", 11, C_MUTED)
		arr_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		arr_lbl.clip_text = true
		arr_box.add_child(arr_lbl)
		var refresh_arr := func():
			var cur_arr: Array = stage.get(prop) if stage.get(prop) is Array else []
			arr_lbl.text = _array_summary_text(cur_arr, is_float_arr, arr_empty_note)
			arr_lbl.tooltip_text = _array_full_text(cur_arr, is_float_arr)
		refresh_arr.call()
		var arr_btn := _button("编辑…", false)
		arr_btn.custom_minimum_size = Vector2(64, 26)
		arr_btn.tooltip_text = "打开行式数组编辑（添加 / 删除 / 调顺序，条目数不设上限）"
		var on_arr_done := func():
			refresh_arr.call()
			if on_change.is_valid():
				on_change.call()
		arr_btn.pressed.connect(func():
			var cur_arr: Array = stage.get(prop) if stage.get(prop) is Array else []
			_open_array_dialog(prop, cur_arr, is_float_arr, stage, on_arr_done, prop, arr_hint, arr_preview_ctx))
		arr_box.add_child(arr_btn)
		return arr_box
	if type == TYPE_DICTIONARY:
		var summary_d := _label("字典字段：在「动作图预览 / 微调」里拖动编辑", 11, C_MUTED)
		return summary_d

	if type == TYPE_OBJECT and str(info.get("class_name", "")) == "Texture2D":
		return _combo_asset_row(stage, prop, value, MODE_TEXTURE, "贴图路径（留空 = 无）")
	if type == TYPE_OBJECT and str(info.get("class_name", "")) == "AudioStream":
		return _combo_asset_row(stage, prop, value, MODE_AUDIO, "音频路径（留空 = 无）")
	if type == TYPE_OBJECT:
		var res: Resource = value as Resource
		var txt: String = res.resource_path if res != null and not res.resource_path.is_empty() else str(value)
		return _label(txt, 11, C_MUTED)

	var summary := _label("%s" % str(value), 11, C_TEXT)
	summary.clip_text = true
	return summary


func _combo_asset_row(stage: Resource, prop: String, value: Variant, mode: int, placeholder: String) -> Control:
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 4)
	var te := LineEdit.new()
	var res: Resource = value as Resource
	te.text = res.resource_path if res != null and not res.resource_path.is_empty() else ""
	te.placeholder_text = placeholder
	te.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	te.add_theme_font_override("font", _font)
	te.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
	hb.add_child(te)
	var apply_asset := func():
		var path: String = te.text.strip_edges()
		if path.is_empty():
			stage.set(prop, null)
		elif ResourceLoader.exists(path):
			stage.set(prop, load(path))
		else:
			_toast_show("资源不存在：%s" % path, C_ERR)
			return
		_dirty = true
		_update_header()
	te.text_submitted.connect(func(_t: String): apply_asset.call())
	te.focus_exited.connect(func(): apply_asset.call())
	var pick := _button("…", false)
	pick.custom_minimum_size = Vector2(34, 26)
	pick.pressed.connect(func():
		_open_browser(mode, te.text, func(path: String):
			te.text = path
			apply_asset.call()))
	hb.add_child(pick)
	if prop in ["fx_sheet", "fx_fire_sheet", "walk_texture"]:
		var pv := _button("预览", false)
		pv.custom_minimum_size = Vector2(48, 26)
		pv.tooltip_text = "打开动作图预览（方向 / 帧 / 拖动 fx_offset）"
		var idx: int = 0 if _is_showdown_stage(stage) else _combo_edit_index
		var is_fire: bool = prop == "fx_fire_sheet"
		pv.pressed.connect(func(): _open_combo_preview(stage, idx, is_fire))
		hb.add_child(pv)
	return hb


## ── 连段斩击图集预览（MeleeComboStage 的斩击图集 / 角色动作）────────────────────
## 2026-12-31 重写（用户口径：与「偏移预览」一致）：布局 / 逻辑都照「偏移预览（武器动作）」——
##   角色 → 方向 → 攻击步号（同时决定角色动作 char_sequence[步号] 与图集列 fx_seq_cols[步号]，
##   切一步两者一起切）→ 炎图集素材 → 按步号分别设置 → 移除本步条目 → 帧 → 偏移 X/Y →
##   归零 → 保存到 .tres。
## 偏移按「角色 × 步号 × 方向」存进 MeleeComboStage.fx_step_offsets（键 `角色:步号`），
## 关掉「按步号分别设置」则写角色基线 fx_char_offsets[角色]；
## 都没配就回退旧 fx_frame_offsets[步号] / fx_offset（与运行时同一解析链）。
func _open_combo_preview(stage: Resource, index: int, p_use_fire: bool = false) -> void:
	if _combo_preview_overlay != null:
		return
	if not (_res is WeaponData) or stage == null:
		_toast_show("动作图预览只支持武器连段", C_WARN)
		return
	var wd: WeaponData = _res as WeaponData
	var players: Array[Dictionary] = _player_entries()
	if players.is_empty():
		_toast_show("没扫描到玩家角色资源", C_ERR)
		return
	var cid: String = "sakuya"
	var has_sakuya: bool = false
	for p: Dictionary in players:
		if str(p["id"]) == "sakuya":
			has_sakuya = true
	if not has_sakuya:
		cid = str(players[0]["id"])

	var state: Dictionary = {
		"char_id": cid,
		"direction": 0,
		"step": 0,
		"entry_index": 0,
		"fire": bool(p_use_fire) and stage.get("fx_fire_sheet") != null,
		## 默认按步号分开写（与偏移预览「按步号分别设置」默认开一致）。
		"scope": "step",
		"frame": 1,
	}

	var vp: Vector2 = get_viewport_rect().size
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)
	_combo_preview_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.62)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	panel.size = Vector2(1120, 840)
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)

	var title_text: String = ("动作图预览：%s · 搓招连段（ショウダウン）" % wd.item_name) \
		if _is_showdown_stage(stage) else ("偏移预览：%s · 第 %d 段（斩击图集）" % [wd.item_name, index + 1])
	var title := _label(title_text, 16, C_TEXT)
	title.position = Vector2(18, 14)
	title.size = Vector2(700, 26)
	panel.add_child(title)

	var sub := _label("拖动图集直接改偏移（相对角色身体中心）；Ctrl+S 保存到 .tres", 11, C_MUTED)
	sub.position = Vector2(18, 40)
	sub.size = Vector2(700, 18)
	panel.add_child(sub)

	## 模式按钮（与偏移预览的「武器动作」同位；这里只有一种模式：连段斩击图集）。
	var tab := _button("斩击图集", false)
	tab.toggle_mode = true
	tab.button_pressed = true
	tab.position = Vector2(18, 66)
	tab.size = Vector2(110, 30)
	panel.add_child(tab)

	var ui: Dictionary = {}
	var preview: Control = COMBO_PREVIEW.new()
	preview.position = Vector2(18, 108)
	preview.size = Vector2(660, 700)
	preview.set("font", _font)
	panel.add_child(preview)
	preview.connect("offset_edited", func(c: String, d: int, v: Vector2):
		state["char_id"] = c
		state["direction"] = d
		_combo_offset_commit(stage, state, v)
		_combo_preview_refresh(wd, stage, index, state, preview, ui))

	var vb := VBoxContainer.new()
	vb.position = Vector2(700, 108)
	vb.size = Vector2(400, 700)
	vb.add_theme_constant_override("separation", 10)
	panel.add_child(vb)

	var char_opt := _offset_option(
		players.map(func(p: Dictionary): return ["%s (%s)" % [p["name"], p["id"]], p["id"]]),
		_index_of_player(players, cid))
	char_opt.item_selected.connect(func(i: int):
		state["char_id"] = str(char_opt.get_item_metadata(i))
		_combo_preview_refresh(wd, stage, index, state, preview, ui, true))
	vb.add_child(_offset_preview_row("角色", char_opt))

	var dir_opt := _offset_option([["下", 0], ["左", 1], ["右", 2], ["上", 3]], 0)
	dir_opt.item_selected.connect(func(i: int):
		state["direction"] = i
		_combo_preview_refresh(wd, stage, index, state, preview, ui, true))
	vb.add_child(_offset_preview_row("方向", dir_opt))

	## 搓招连段多图集轮换：选要预览/调偏移的图集条目（各条目自己的偏移表/帧序列独立）。
	if _is_showdown_stage(stage) and _combo_cycle_entry_count(stage) > 0:
		var entry_opt := OptionButton.new()
		entry_opt.add_theme_font_override("font", _font)
		entry_opt.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		entry_opt.tooltip_text = "选择要预览/调偏移的轮换图集条目（每条的偏移按 角色×步号×方向 独立存）"
		for ei: int in _combo_cycle_entry_count(stage):
			var ce_i: Resource = _combo_cycle_entry_at(stage, ei)
			var tex_i: Texture2D = ce_i.get("sheet") as Texture2D if ce_i != null else null
			var nm_i: String = tex_i.resource_path.get_file() if tex_i != null and not tex_i.resource_path.is_empty() else "默认图集"
			entry_opt.add_item("条目%d：%s" % [ei + 1, nm_i])
			entry_opt.set_item_metadata(ei, ei)
		entry_opt.item_selected.connect(func(i: int):
			state["entry_index"] = i
			state["step"] = 0
			_combo_preview_refresh(wd, stage, index, state, preview, ui, true))
		vb.add_child(_offset_preview_row("图集条目", entry_opt))

	var step_opt := OptionButton.new()
	step_opt.add_theme_font_override("font", _font)
	step_opt.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
	step_opt.tooltip_text = "✓ = 这一步已有单独偏移条目（否则回退角色基线 / 旧偏移）\n步号同时决定角色动作帧与图集列"
	step_opt.item_selected.connect(func(i: int):
		state["step"] = i
		_combo_preview_refresh(wd, stage, index, state, preview, ui, true))
	ui["step_opt"] = step_opt
	vb.add_child(_offset_preview_row("攻击步号", step_opt))

	## 角色行走图（可选）：不设 → 沿用原来的解析链（角色 weapon_walk_textures[武器状态名] → 武器 weapon_walk_texture）。
	var wt_box := HBoxContainer.new()
	wt_box.add_theme_constant_override("separation", 6)
	var wt_pick := _button("选择…", false)
	wt_pick.custom_minimum_size = Vector2(62, 26)
	wt_pick.tooltip_text = "选择本段专用角色行走图（只影响本段动作帧）；留空 = 跟随角色/武器默认"
	wt_pick.pressed.connect(func():
		var cur_wt: Texture2D = stage.get("walk_texture") as Texture2D
		var cur: String = cur_wt.resource_path if cur_wt != null else ""
		_open_browser(MODE_TEXTURE, cur, func(path: String):
			if path.is_empty():
				return
			if not ResourceLoader.exists(path):
				_toast_show("资源不存在：%s" % path, C_ERR)
				return
			stage.set("walk_texture", load(path) as Texture2D)
			_dirty = true
			_update_header()
			_combo_preview_refresh(wd, stage, index, state, preview, ui, true)))
	wt_box.add_child(wt_pick)
	var wt_clear := _button("清空", false)
	wt_clear.custom_minimum_size = Vector2(46, 26)
	wt_clear.tooltip_text = "清空本段专用行走图 → 回退角色/武器默认行走图"
	wt_clear.pressed.connect(func():
		stage.set("walk_texture", null)
		_dirty = true
		_update_header()
		_combo_preview_refresh(wd, stage, index, state, preview, ui, true))
	wt_box.add_child(wt_clear)
	var wt_lbl := _label("", 10, C_MUTED)
	wt_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wt_lbl.clip_text = true
	wt_box.add_child(wt_lbl)
	vb.add_child(_offset_preview_row("角色行走图", wt_box))
	ui["walk_tex_label"] = wt_lbl
	ui["walk_tex_clear"] = wt_clear

	## 炎图集素材（与偏移预览的「第二击素材」同位）：勾上 = 预览/编辑 fx_fire_sheet。
	var fire_box := HBoxContainer.new()
	fire_box.add_theme_constant_override("separation", 8)
	var fire_label := _label("炎图集素材", 12, C_MUTED)
	fire_label.custom_minimum_size = Vector2(92, 0)
	fire_box.add_child(fire_label)
	var fire_check := CheckBox.new()
	fire_check.button_pressed = false
	fire_check.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	fire_check.toggled.connect(func(on: bool):
		state["fire"] = on
		_combo_preview_refresh(wd, stage, index, state, preview, ui, true))
	fire_box.add_child(fire_check)
	vb.add_child(fire_box)
	ui["fire_check"] = fire_check

	## 按步号分别设置：默认开；关掉 = 写角色基线（所有步共用）。
	var scope_box := HBoxContainer.new()
	scope_box.add_theme_constant_override("separation", 8)
	var scope_label := _label("按步号分别设置", 12, C_MUTED)
	scope_label.custom_minimum_size = Vector2(92, 0)
	scope_box.add_child(scope_label)
	var scope_check := CheckBox.new()
	scope_check.button_pressed = true
	scope_check.tooltip_text = "开：每一步各存一条四方向偏移（推荐，每一刀图集位置不同）\n关：只改角色基线 fx_char_offsets（所有步共用）"
	scope_check.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	scope_box.add_child(scope_check)
	vb.add_child(scope_box)
	ui["scope_check"] = scope_check
	scope_check.toggled.connect(func(on: bool):
		state["scope"] = "step" if on else "char"
		_combo_preview_refresh(wd, stage, index, state, preview, ui, true))

	var drop_step := _button("移除本步条目", false)
	drop_step.tooltip_text = "删掉「角色:步号」这一条，让该步回退到角色基线 / 旧偏移"
	drop_step.pressed.connect(func():
		if _combo_offset_drop_step(stage, state):
			_toast_show("已移除本步条目，回退到角色基线", C_OK)
		else:
			_toast_show("这一步还没有单独条目", C_MUTED)
		_combo_preview_refresh(wd, stage, index, state, preview, ui))
	vb.add_child(drop_step)
	ui["drop_step"] = drop_step

	var frame_spin := _offset_spin(1.0, 0.0, 2.0)
	frame_spin.value_changed.connect(func(v: float):
		state["frame"] = int(v)
		_combo_preview_refresh(wd, stage, index, state, preview, ui))
	vb.add_child(_offset_preview_row("帧", frame_spin))
	ui["frame"] = frame_spin

	var x_spin := _offset_spin(0.0, -512.0, 512.0)
	var y_spin := _offset_spin(0.0, -512.0, 512.0)
	x_spin.value_changed.connect(func(_v: float):
		_combo_offset_commit(stage, state, Vector2(x_spin.value, y_spin.value))
		_combo_preview_refresh(wd, stage, index, state, preview, ui))
	y_spin.value_changed.connect(func(_v: float):
		_combo_offset_commit(stage, state, Vector2(x_spin.value, y_spin.value))
		_combo_preview_refresh(wd, stage, index, state, preview, ui))
	vb.add_child(_offset_preview_row("偏移 X", x_spin))
	vb.add_child(_offset_preview_row("偏移 Y", y_spin))
	ui["x"] = x_spin
	ui["y"] = y_spin

	var zero := _button("归零", false)
	zero.pressed.connect(func():
		_combo_offset_commit(stage, state, Vector2.ZERO)
		_combo_preview_refresh(wd, stage, index, state, preview, ui))
	vb.add_child(zero)

	var save := _button("保存到 .tres", true)
	save.pressed.connect(func():
		_save_current(false)
		(ui["status"] as Label).text = "已保存到 %s" % _selected_path
		_toast_show("已保存：%s" % _selected_path.get_file(), C_OK))
	vb.add_child(save)

	var status := _label("", 11, C_MUTED)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.custom_minimum_size = Vector2(0, 84)
	vb.add_child(status)
	ui["status"] = status

	var hint := _label(
		"· 攻击步号 = 第几刀：一步同时决定角色动作（char_sequence[步号]）与图集列（fx_seq_cols / 条目 seq_cols 字典[步号]）。\n"
		+ "· 搓招连段轮换：先选「图集条目」；偏移写进该条目的 step_offsets / char_offsets（运行时逐帧/方向生效果）。\n"
		+ "· 偏移按 角色 × 步号 × 方向 存：键 `角色:步号`（如 sakuya:0），\n"
		+ "　`*:步号` 可让所有角色共用；关掉「按步号分别设置」写角色基线 fx_char_offsets。\n"
		+ "· 都没有时回退旧的 fx_frame_offsets[步号] → fx_offset；拖动即写入当前层。\n"
		+ "· cols / rows / 列映射字典 在单段面板改；角色行走图可在右侧「选择…」（留空 = 跟随默认）；Ctrl+S 保存。",
		11, C_MUTED)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.custom_minimum_size = Vector2(0, 118)
	vb.add_child(hint)

	var close := _button("关闭", false)
	close.position = Vector2(986, 796)
	close.size = Vector2(116, 32)
	close.pressed.connect(func():
		overlay.queue_free()
		_combo_preview_overlay = null
		if _is_showdown_stage(stage):
			## 搓招连段：关掉动作图预览 → 回到（重建刷新后的）搓招连段面板。
			if _showdown_overlay != null:
				_showdown_overlay.queue_free()
				_showdown_overlay = null
			_open_showdown_editor()
		else:
			_combo_preview_reopen_stage(stage, index))
	panel.add_child(close)

	_combo_preview_refresh(wd, stage, index, state, preview, ui, true)


## 预览/编辑对象是否为搓招连段配置（ShowdownConfig：有 startup_msec 字段）。
func _is_showdown_stage(stage: Resource) -> bool:
	return stage != null and stage.get("startup_msec") != null


## ShowdownConfig 轮换第一条有效条目（无轮换返回 null）。
func _combo_cycle_first_entry(stage: Resource) -> Resource:
	return _combo_cycle_entry_at(stage, 0)


## ShowdownConfig 轮换第 idx 条有效条目（越界按最后一条；无轮换返回 null）。
func _combo_cycle_entry_at(stage: Resource, idx: int) -> Resource:
	if stage == null:
		return null
	var arr: Variant = stage.get("fx_entries")
	if arr is Array:
		var list: Array = []
		for e: Variant in (arr as Array):
			if e is Resource:
				list.append(e)
		if list.is_empty():
			return null
		return list[clampi(idx, 0, list.size() - 1)] as Resource
	return null


## ShowdownConfig 轮换有效条目数（0 = 无轮换）。
func _combo_cycle_entry_count(stage: Resource) -> int:
	if stage == null:
		return 0
	var arr: Variant = stage.get("fx_entries")
	if arr is Array:
		var n: int = 0
		for e: Variant in (arr as Array):
			if e is Resource:
				n += 1
		return n
	return 0


## 连段总步数：角色动作序列长度（图集列由步号→列号字典决定，不再参与步数）。
func _combo_step_count(stage: Resource, entry_index: int = 0) -> int:
	if stage == null:
		return 1
	var sq: Array = stage.get("char_sequence") if stage.get("char_sequence") is Array else []
	return maxi(1, sq.size())


## 某一步的图集列号（-1 = 本步不显示）；搓招连段轮换读所选条目的 seq_cols，连段读 fx_seq_cols。
func _combo_fx_col_at(stage: Resource, entry_index: int, step: int) -> int:
	if stage == null:
		return 0
	if _is_showdown_stage(stage):
		var ce: Resource = _combo_cycle_entry_at(stage, entry_index)
		if ce != null:
			if ce.has_method("get_col_for_step"):
				return int(ce.call("get_col_for_step", step))
			return 0
		if stage.has_method("get_fx_col_for_step"):
			return int(stage.call("get_fx_col_for_step", step))
		return 0
	if stage.has_method("get_fx_col_for_step"):
		return int(stage.call("get_fx_col_for_step", step))
	return clampi(step, 0, maxi(0, int(stage.get("fx_cols")) - 1))


## 当前显示的偏移 + 来源层（与 MeleeComboStage.resolve_fx_offset 同一条链）。
## 搓招连段轮换（ShowdownConfig.fx_entries）走所选条目自己的偏移链：
## step_offsets[角色:步号] → *:步号 → char_offsets[角色] → frame_offsets[步号] → offset。
func _combo_offset_effective(stage: Resource, cid: String, direction: int, step: int, entry_index: int = 0) -> Dictionary:
	if stage == null:
		return {"value": Vector2.ZERO, "source": "none"}
	var cd: CharacterData = _character_by_id(cid)
	var key: String = cd.get_character_key() if cd != null else cid
	if _is_showdown_stage(stage):
		var ce: Resource = _combo_cycle_entry_at(stage, entry_index)
		if ce != null:
			return {
				"value": ce.call("get_fx_offset", key, direction, step),
				"source": str(ce.call("get_fx_offset_source", key, step)),
			}
	return {
		"value": stage.get_fx_offset(key, direction, step),
		"source": stage.get_fx_offset_source(key, step),
	}


## 写入当前层：按步号 → step_offsets["角色:步号"]；角色基线 → char_offsets["角色"]。
## 搓招连段轮换写所选条目的对应表（与运行时 entry.resolve_fx_offsets 同一链）。
func _combo_offset_commit(stage: Resource, state: Dictionary, value: Vector2) -> void:
	if stage == null:
		return
	var cid: String = str(state.get("char_id", ""))
	if cid.is_empty():
		return
	var direction: int = clampi(int(state.get("direction", 0)), 0, 3)
	var step: int = maxi(0, int(state.get("step", 0)))
	var by_step: bool = str(state.get("scope", "step")) == "step"
	var target: Resource = stage
	if _is_showdown_stage(stage):
		var ce: Resource = _combo_cycle_entry_at(stage, int(state.get("entry_index", 0)))
		if ce != null:
			target = ce
	var prop: String = ("step_offsets" if _is_showdown_stage(stage) and target != stage else "fx_step_offsets") if by_step \
		else ("char_offsets" if _is_showdown_stage(stage) and target != stage else "fx_char_offsets")
	var key: String = ("%s:%d" % [cid, step]) if by_step else cid
	var dict: Dictionary = target.get(prop) if target.get(prop) is Dictionary else {}
	var res: Resource = dict.get(key) as Resource
	if res == null or not (res is WeaponEffectOffsets):
		res = load("res://script/weapon_effect_offsets.gd").new()
		dict[key] = res
	_set_offset_field(res, direction, value)
	target.set(prop, dict)
	_dirty = true
	_update_header()


## 删掉「角色:步号」这一条，让该步回退到角色基线 / 旧偏移。
func _combo_offset_drop_step(stage: Resource, state: Dictionary) -> bool:
	if stage == null:
		return false
	var cid: String = str(state.get("char_id", ""))
	if cid.is_empty():
		return false
	var key: String = "%s:%d" % [cid, maxi(0, int(state.get("step", 0)))]
	var target: Resource = stage
	var prop: String = "fx_step_offsets"
	if _is_showdown_stage(stage):
		var ce: Resource = _combo_cycle_entry_at(stage, int(state.get("entry_index", 0)))
		if ce != null:
			target = ce
			prop = "step_offsets"
	var s_so: Dictionary = target.get(prop) if target.get(prop) is Dictionary else {}
	if not s_so.has(key):
		return false
	s_so.erase(key)
	target.set(prop, s_so)
	_dirty = true
	_update_header()
	return true


func _combo_preview_refresh(wd: WeaponData, stage: Resource, stage_index: int,
		state: Dictionary, preview: Control, ui: Dictionary, reset_drag: bool = false) -> void:
	if stage == null:
		return
	var sel_entry: Resource = _combo_cycle_entry_at(stage, int(state.get("entry_index", 0))) \
		if _is_showdown_stage(stage) else null
	if sel_entry != null:
		state["entry_index"] = clampi(int(state.get("entry_index", 0)), 0, maxi(0, _combo_cycle_entry_count(stage) - 1))
	var steps: int = _combo_step_count(stage, int(state.get("entry_index", 0)))
	state["step"] = clampi(int(state.get("step", 0)), 0, steps - 1)
	state["direction"] = clampi(int(state.get("direction", 0)), 0, 3)
	state["frame"] = clampi(int(state.get("frame", 1)), 0, 2)
	var s_ffs: Variant = stage.get("fx_fire_sheet")
	var s_wt: Texture2D = stage.get("walk_texture") as Texture2D
	var s_so: Dictionary = stage.get("fx_step_offsets") if stage.get("fx_step_offsets") is Dictionary else {}
	var s_seq: Array = stage.get("char_sequence") if stage.get("char_sequence") is Array else []
	if sel_entry != null:
		## 搓招连段轮换：按步/方向偏移读所选条目自己的表。
		if sel_entry.get("step_offsets") is Dictionary:
			s_so = sel_entry.get("step_offsets") as Dictionary
	var fire: bool = bool(state.get("fire", false)) and s_ffs != null
	state["fire"] = fire
	var cid: String = str(state.get("char_id", ""))
	var cd: CharacterData = _character_by_id(cid)
	var step: int = int(state["step"])
	var direction: int = int(state["direction"])
	var scope: String = str(state.get("scope", "step"))
	var eff: Dictionary = _combo_offset_effective(stage, cid, direction, step, int(state.get("entry_index", 0)))
	preview.call("set_preview", wd, cd, stage, direction, step, int(state["frame"]), fire,
		eff["value"] as Vector2, str(eff["source"]), stage_index, int(state.get("entry_index", 0)))
	if reset_drag:
		preview.call("cancel_drag")
	if ui.has("step_opt"):
		## 步号下拉按当前段重建（角色动作 + 图集列绑在一起），并标出已有单独条目的步（✓）。
		var sop: OptionButton = ui["step_opt"] as OptionButton
		var seq: Array = s_seq
		var entry_i: int = int(state.get("entry_index", 0))
		sop.clear()
		for i: int in steps:
			var ci: int = int(seq[clampi(i, 0, seq.size() - 1)]) if not seq.is_empty() else 0
			var col_i: int = _combo_fx_col_at(stage, entry_i, i)
			var col_txt: String = str(col_i) if col_i >= 0 else "不显示"
			var has_entry: bool = s_so.has("%s:%d" % [cid, i]) \
				or s_so.has("*:%d" % i)
			sop.add_item("第%d步  idx=%d  图集列%s%s" % [i + 1, ci, col_txt, "  ✓" if has_entry else ""], i)
		if sop.item_count > 0:
			sop.select(clampi(step, 0, sop.item_count - 1))
	if ui.has("walk_tex_label"):
		var wtl: Label = ui["walk_tex_label"] as Label
		var walk_sheets_n: int = 0
		if _is_showdown_stage(stage) and stage.get("walk_sheets") is Array:
			walk_sheets_n = (stage.get("walk_sheets") as Array).size()
		if walk_sheets_n > 0:
			var fs_arr: Variant = stage.get("char_frame_sheets")
			var si_now: int = 0
			if fs_arr is Array and step < (fs_arr as Array).size():
				si_now = clampi(int((fs_arr as Array)[step]), 0, walk_sheets_n - 1)
			var cur_sheet: Variant = (stage.get("walk_sheets") as Array)[si_now]
			var cur_nm: String = "（空）"
			if cur_sheet is Texture2D and not (cur_sheet as Texture2D).resource_path.is_empty():
				cur_nm = (cur_sheet as Texture2D).resource_path.get_file()
			wtl.text = "多张行走图：第 %d/%d 张 %s" % [si_now + 1, walk_sheets_n, cur_nm]
			wtl.tooltip_text = "由 ShowdownConfig.walk_sheets + char_frame_sheets 按步号决定；在搓招连段面板编辑"
		elif s_wt != null:
			wtl.text = s_wt.resource_path.get_file() if not s_wt.resource_path.is_empty() else "（内嵌纹理）"
			wtl.tooltip_text = s_wt.resource_path
		else:
			wtl.text = "未设置（跟随角色/武器默认）"
			wtl.tooltip_text = "留空回退：角色 weapon_walk_textures[武器状态名] → 武器 weapon_walk_texture"
	if ui.has("walk_tex_clear"):
		(ui["walk_tex_clear"] as Button).disabled = s_wt == null
	if ui.has("fire_check"):
		var fc: CheckBox = ui["fire_check"] as CheckBox
		fc.set_pressed_no_signal(fire)
		fc.disabled = s_ffs == null
		fc.tooltip_text = "开：预览/调整炎强化图集 fx_fire_sheet\n" \
			+ ("本段已配炎图集" if s_ffs != null else "本段没配 fx_fire_sheet → 先在单段面板里选")
	if ui.has("scope_check"):
		(ui["scope_check"] as CheckBox).set_pressed_no_signal(scope == "step")
	if ui.has("drop_step"):
		var drop: Button = ui["drop_step"] as Button
		drop.disabled = scope != "step" or not s_so.has("%s:%d" % [cid, step])
	if ui.has("frame"):
		(ui["frame"] as SpinBox).set_value_no_signal(float(state["frame"]))
	if ui.has("x"):
		(ui["x"] as SpinBox).set_value_no_signal((eff["value"] as Vector2).x)
	if ui.has("y"):
		(ui["y"] as SpinBox).set_value_no_signal((eff["value"] as Vector2).y)
	if ui.has("status"):
		var dir_label: String = ["下", "左", "右", "上"][direction]
		var source: String = "默认零"
		match str(eff["source"]):
			"step": source = "本步专用"
			"any": source = "所有角色·本步"
			"char": source = "角色基线（本步未单独设置）"
			"frame": source = "旧逐帧 fx_frame_offsets[%d]" % step
			"legacy": source = "旧统一 fx_offset"
		var write_note: String = "（拖动写入角色基线）" if scope == "char" else "（拖动写入本步）"
		if scope == "step" and str(eff["source"]) == "char":
			write_note = "（拖动后本步单独覆盖基线）"
		elif scope == "step" and str(eff["source"]) in ["frame", "legacy", "none"]:
			write_note = "（拖动后本步单独设一条）"
		var dirty_note: String = " · 未保存（Ctrl+S）" if _dirty else ""
		var seq2: Array = s_seq
		var ci2: int = int(seq2[clampi(step, 0, seq2.size() - 1)]) if not seq2.is_empty() else 0
		var col2_i: int = _combo_fx_col_at(stage, int(state.get("entry_index", 0)), step)
		var col2_txt: String = str(col2_i) if col2_i >= 0 else "不显示"
		var v: Vector2 = eff["value"] as Vector2
		(ui["status"] as Label).text = "斩击图集 · 第%d段 · %s · %s · %s%s\n步号 %d/%d（char_idx=%d · 图集列 %s）· 帧 %d · %s\n偏移 (%d, %d) · %s%s" % [
			stage_index + 1, cid, dir_label, "炎图集" if fire else "普通图集", dirty_note,
			step + 1, steps, ci2, col2_txt, int(state["frame"]),
			str(preview.call("sheet_label")),
			roundi(v.x), roundi(v.y), source, write_note]


func _combo_preview_reopen_stage(stage: Resource, index: int) -> void:
	## 关闭预览后重开单段面板：把拖动改过的偏移等最新值刷新到字段控件上。
	if _combo_overlay != null:
		_combo_overlay.queue_free()
		_combo_overlay = null
	_open_combo_stage_editor(stage, index)


## ── 子弹组（WeaponData.bullet_list）────────────────────────────────────────
## 2026-11-27 用户需求：物品编辑器要能管理远程武器的「子弹组」。
## 每颗子弹：摘要 + 编辑（弹出字段面板）+ 上移/下移/删除；底部可追加现有 .tres 或新建。
## ⚠ 内嵌子弹（SubResource）没有 resource_path，不能走 `_select_entry`：字段直接写回
## BulletData 对象本身，随武器 .tres 一起保存。
func _build_bullet_list_editor(arr: Array) -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	if arr.is_empty():
		box.add_child(_label("（空：远程武器没有子弹，射不出去）", 11, C_MUTED))
	for i: int in arr.size():
		if not (arr[i] is BulletData):
			box.add_child(_label("#%d 非 BulletData：%s" % [i + 1, str(arr[i])], 11, C_ERR))
			continue
		var bd: BulletData = arr[i] as BulletData
		var idx: int = i
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 4)
		var name_text: String = bd.resource_path.get_file() if not bd.resource_path.is_empty() else "内嵌子弹"
		var summary := _label("#%d  %s · 伤害 %.1f · 速度 %.0f · 射程 %.0f · 穿透 %d"
			% [i + 1, name_text, bd.damage, bd.speed, bd.max_range, bd.penetration], 11, C_TEXT)
		summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		summary.clip_text = true
		row.add_child(summary)
		var edit := _button("编辑", false)
		edit.custom_minimum_size = Vector2(52, 26)
		edit.pressed.connect(func(): _open_bullet_editor(bd, idx))
		row.add_child(edit)
		var up := _button("↑", false)
		up.custom_minimum_size = Vector2(28, 26)
		up.pressed.connect(func(): _move_bullet(idx, -1))
		row.add_child(up)
		var down := _button("↓", false)
		down.custom_minimum_size = Vector2(28, 26)
		down.pressed.connect(func(): _move_bullet(idx, 1))
		row.add_child(down)
		var del := _button("删", false)
		del.custom_minimum_size = Vector2(32, 26)
		del.pressed.connect(func(): _delete_bullet(idx))
		row.add_child(del)
		box.add_child(row)
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 4)
	var add_existing := _button("+ 选择现有子弹 .tres", false)
	add_existing.pressed.connect(func():
		_open_browser(MODE_RESOURCE, "", func(path: String):
			var res: Resource = load(path)
			if res is BulletData:
				var list: Array = _bullet_list_copy()
				list.append(res)
				_apply_bullet_list(list)
			else:
				_toast_show("不是 BulletData：%s" % path, C_ERR)))
	actions.add_child(add_existing)
	var add_new := _button("+ 新建内嵌子弹", false)
	add_new.pressed.connect(func():
		var list: Array = _bullet_list_copy()
		list.append(BulletData.new())
		_apply_bullet_list(list))
	actions.add_child(add_new)
	box.add_child(actions)
	return box


func _bullet_list_copy() -> Array:
	var out: Array = []
	if _res == null:
		return out
	var value: Variant = _res.get("bullet_list")
	if value is Array:
		out = (value as Array).duplicate()
	return out


func _apply_bullet_list(list: Array) -> void:
	if _res == null:
		return
	var typed: Array[BulletData] = []
	for value: Variant in list:
		if value is BulletData:
			typed.append(value as BulletData)
	_res.set("bullet_list", typed)
	_dirty = true
	_update_header()
	_rebuild_inspector()


func _move_bullet(index: int, delta: int) -> void:
	var list: Array = _bullet_list_copy()
	var target: int = index + delta
	if index < 0 or index >= list.size() or target < 0 or target >= list.size():
		return
	var tmp: Variant = list[target]
	list[target] = list[index]
	list[index] = tmp
	_apply_bullet_list(list)


func _delete_bullet(index: int) -> void:
	var list: Array = _bullet_list_copy()
	if index < 0 or index >= list.size():
		return
	list.remove_at(index)
	_apply_bullet_list(list)


func _open_bullet_editor(bd: BulletData, index: int) -> void:
	if _bullet_overlay != null:
		return
	var vp: Vector2 = get_viewport_rect().size
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)
	_bullet_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	panel.size = Vector2(minf(940.0, vp.x - 60.0), minf(740.0, vp.y - 60.0))
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)

	var source: String = bd.resource_path if not bd.resource_path.is_empty() else "内嵌子资源（随武器保存）"
	var title := _label("子弹 #%d：%s" % [index + 1, source], 15, C_TEXT)
	title.position = Vector2(18, 12)
	title.size = Vector2(panel.size.x - 150, 24)
	title.clip_text = true
	panel.add_child(title)

	var close := _button("关闭", true)
	close.position = Vector2(panel.size.x - 108, 10)
	close.size = Vector2(90, 30)
	close.pressed.connect(func():
		overlay.queue_free()
		_bullet_overlay = null
		_rebuild_inspector())
	panel.add_child(close)

	var scroll := ScrollContainer.new()
	scroll.position = Vector2(14, 46)
	scroll.size = panel.size - Vector2(28, 60)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.custom_minimum_size = Vector2(scroll.size.x - 22, 0)
	vb.add_theme_constant_override("separation", 2)
	scroll.add_child(vb)
	_build_bullet_fields(vb, bd)


## 按 bullet_data.gd 的 @export_group 顺序分组；解析失败就全部归「字段」。
func _bullet_field_groups() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var index: Dictionary = {}
	var g: Dictionary = _parse_script_groups("res://script/bullet_data.gd")
	for name: String in g.get("groups", []):
		if not index.has(name):
			index[name] = out.size()
			out.append({"name": name, "fields": []})
	for field: String in g.get("order", []):
		var gname: String = str((g.get("field_group", {}) as Dictionary).get(field, "字段"))
		var gi: int = int(index.get(gname, -1))
		if gi < 0:
			gi = out.size()
			index[gname] = gi
			out.append({"name": gname, "fields": []})
		(out[gi]["fields"] as Array).append(field)
	return out


func _bullet_prop_info(bd: BulletData) -> Dictionary:
	var out: Dictionary = {}
	for p: Dictionary in bd.get_property_list():
		var usage: int = int(p.get("usage", 0))
		if usage & PROPERTY_USAGE_EDITOR == 0 or usage & PROPERTY_USAGE_STORAGE == 0:
			continue
		var prop: String = str(p.get("name", ""))
		if prop in ["script", "resource_local_to_scene", "resource_path", "resource_name"]:
			continue
		out[prop] = p
	return out


func _build_bullet_fields(parent: VBoxContainer, bd: BulletData) -> void:
	var infos: Dictionary = _bullet_prop_info(bd)
	_bullet_field_docs = _parse_script_groups("res://script/bullet_data.gd").get("field_doc", {})
	var seen: Dictionary = {}
	for group: Dictionary in _bullet_field_groups():
		var fields: Array = group.get("fields", [])
		var usable: Array[String] = []
		for field: String in fields:
			if infos.has(field) and not seen.has(field):
				usable.append(field)
		if usable.is_empty():
			continue
		parent.add_child(_label("▾  %s" % str(group.get("name", "字段")), 12, C_ACCENT))
		for field: String in usable:
			seen[field] = true
			_add_bullet_field_row(parent, bd, field, infos[field])
	var rest: Array[String] = []
	for field: String in infos.keys():
		if not seen.has(field):
			rest.append(field)
	rest.sort()
	if not rest.is_empty():
		parent.add_child(_label("▾  其它", 12, C_ACCENT))
		for field: String in rest:
			_add_bullet_field_row(parent, bd, field, infos[field])


func _add_bullet_field_row(parent: VBoxContainer, bd: BulletData, prop: String, info: Dictionary) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	parent.add_child(row)
	var name_label := _label(prop, 11, C_MUTED)
	name_label.custom_minimum_size = Vector2(176, 0)
	name_label.clip_text = true
	name_label.tooltip_text = "%s\n类型：%s" % [prop, _type_name(int(info.get("type", 0)))]
	row.add_child(name_label)
	var editor: Control = _bullet_field_control(bd, prop, info)
	editor.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(editor)
	## 字段说明（bullet_data.gd 的 ## 注释）：放在属性行下面，灰色小字自动折行。
	var doc: String = str(_bullet_field_docs.get(prop, "")).strip_edges()
	if not doc.is_empty():
		var doc_margin := MarginContainer.new()
		doc_margin.add_theme_constant_override("margin_left", 184)
		doc_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var doc_label := _label(doc, 10, Color("#8f8f8f"))
		doc_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		doc_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		doc_margin.add_child(doc_label)
		parent.add_child(doc_margin)


func _bullet_field_control(bd: BulletData, prop: String, info: Dictionary) -> Control:
	var type: int = int(info.get("type", 0))
	var hint: int = int(info.get("hint", 0))
	var hint_string: String = str(info.get("hint_string", ""))
	var value: Variant = bd.get(prop)
	var apply := func(v: Variant):
		bd.set(prop, v)
		_dirty = true
		_update_header()

	if hint == PROPERTY_HINT_ENUM and type == TYPE_INT:
		var names: Array[String] = []
		for part: String in hint_string.split(","):
			names.append(part.get_slice(":", 0))
		if names.is_empty():
			names.append("0")
		var opt := OptionButton.new()
		opt.add_theme_font_override("font", _font)
		opt.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		for n: String in names:
			opt.add_item(n)
		opt.select(clampi(int(value), 0, names.size() - 1))
		opt.item_selected.connect(func(i: int): apply.call(i))
		return opt

	if type == TYPE_BOOL:
		var cb := CheckBox.new()
		cb.button_pressed = bool(value)
		cb.text = "开 / 关"
		cb.add_theme_font_override("font", _font)
		cb.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		cb.toggled.connect(func(on: bool): apply.call(on))
		return cb

	if type == TYPE_INT or type == TYPE_FLOAT:
		var rng: Vector3 = _parse_range(hint_string)
		var spin := SpinBox.new()
		spin.add_theme_font_override("font", _font)
		spin.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		spin.min_value = rng.x
		spin.max_value = rng.y
		spin.step = 1.0 if type == TYPE_INT else maxf(rng.z, 0.001)
		spin.allow_greater = true
		spin.allow_lesser = true
		spin.set_value_no_signal(float(value))
		spin.value_changed.connect(func(v: float):
			apply.call(int(round(v)) if type == TYPE_INT else v))
		return spin

	if type == TYPE_STRING:
		var le := LineEdit.new()
		le.text = str(value)
		le.add_theme_font_override("font", _font)
		le.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		var last: String = le.text
		var commit := func():
			if le.text == last:
				return
			last = le.text
			apply.call(le.text)
		le.text_submitted.connect(func(_t: String): commit.call())
		le.focus_exited.connect(func(): commit.call())
		return le

	if type == TYPE_VECTOR2:
		var box := HBoxContainer.new()
		box.add_theme_constant_override("separation", 4)
		var x_spin := SpinBox.new()
		var y_spin := SpinBox.new()
		for spin: SpinBox in [x_spin, y_spin]:
			spin.min_value = -4096.0
			spin.max_value = 4096.0
			spin.step = 0.1
			spin.allow_greater = true
			spin.allow_lesser = true
			spin.add_theme_font_override("font", _font)
			spin.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
			spin.custom_minimum_size = Vector2(130, 0)
			box.add_child(spin)
		var vec: Vector2 = value if value is Vector2 else Vector2.ZERO
		x_spin.set_value_no_signal(vec.x)
		y_spin.set_value_no_signal(vec.y)
		var push := func():
			apply.call(Vector2(float(x_spin.value), float(y_spin.value)))
		x_spin.value_changed.connect(func(_v: float): push.call())
		y_spin.value_changed.connect(func(_v: float): push.call())
		return box

	if type == TYPE_OBJECT and str(info.get("class_name", "")) == "Texture2D":
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 4)
		var te := LineEdit.new()
		var tex: Texture2D = value as Texture2D
		te.text = tex.resource_path if tex != null else ""
		te.placeholder_text = "贴图路径（留空 = 无）"
		te.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		te.add_theme_font_override("font", _font)
		te.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		hb.add_child(te)
		var apply_tex := func():
			var path: String = te.text.strip_edges()
			if path.is_empty():
				apply.call(null)
			elif ResourceLoader.exists(path):
				apply.call(load(path))
			else:
				_toast_show("贴图不存在：%s" % path, C_ERR)
		te.text_submitted.connect(func(_t: String): apply_tex.call())
		te.focus_exited.connect(func(): apply_tex.call())
		var pick := _button("…", false)
		pick.custom_minimum_size = Vector2(34, 26)
		pick.pressed.connect(func():
			_open_browser(MODE_TEXTURE, te.text, func(path: String):
				te.text = path
				apply_tex.call()))
		hb.add_child(pick)
		return hb

	var summary := _label("%s（只读）" % str(value), 11, C_MUTED)
	summary.clip_text = true
	return summary


## `hint_string` 形如 "min,max,step" / "0,100,1,or_greater"；缺省给宽松范围。
func _parse_range(hint_string: String) -> Vector3:
	var mi: float = 0.0
	var ma: float = 1000.0
	var st: float = 1.0
	var parts: PackedStringArray = hint_string.split(",")
	if parts.size() >= 2:
		mi = float(parts[0])
		ma = float(parts[1])
	if parts.size() >= 3:
		st = float(parts[2])
	if absf(ma - mi) < 0.0001:
		ma = mi + 1.0
	return Vector3(mi, ma, maxf(st, 0.0001))


func _build_dict_editor(prop: String, dict: Dictionary) -> Control:
	## 角色 / 武器的「状态名 → 贴图」字典（weapon_walk_textures / weapon_attack_walk_textures /
	## shove_walk_textures）不能走 JSON：值是 Texture2D。给一套行式编辑器（键 + 缩略图 + 选图）。
	if _dict_is_texture_dict(prop, dict):
		return _build_texture_dict_editor(prop, dict)
	## 标量 / Resource（如四方向偏移 WeaponEffectOffsets）也走行式编辑，
	## 类型优先按现有值推断；空字典按字段名认。推断不出来才退回 JSON。
	var ti: Dictionary = _dict_type_info(prop, dict)
	if ti.get("kind", DV_JSON) != DV_JSON:
		return _build_generic_dict_editor(prop, dict, ti)
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	var summary := _label("%d 项" % dict.size(), 12, C_MUTED)
	summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(summary)
	var editable: bool = _dict_is_json_editable(dict)
	var btn := _button("编辑…", false)
	btn.custom_minimum_size = Vector2(64, 28)
	btn.disabled = not editable
	if not editable:
		btn.tooltip_text = "字典里的值类型不一致或无法用 JSON / 行式编辑器表示，请在 Godot 检查器编辑"
	btn.pressed.connect(func(): _open_json_dialog(prop, dict))
	box.add_child(btn)
	return box


## 值全是 Texture2D 的字典（或空字典但字段名是 *walk_textures）。
## 空字典无法从值判断类型，所以对这几个已知字段按名字认定，否则空字典仍走 JSON。
func _dict_is_texture_dict(prop: String, dict: Dictionary) -> bool:
	if dict.is_empty():
		return prop == "weapon_walk_textures" or prop == "shove_walk_textures" \
			or prop == "weapon_attack_walk_textures"
	for v: Variant in dict.values():
		if not (v is Texture2D):
			return false
	return true


## 推断一个字典的「键类型 + 值类型」。优先看现有值（全一致才认），
## 空字典按已知字段名认；实在认不出返回 DV_JSON（走旧 JSON 编辑器）。
## 返回：{kind, label, key_int, res_script, flexible}
func _dict_type_info(prop: String, dict: Dictionary) -> Dictionary:
	var info: Dictionary = {
		"kind": DV_JSON, "label": "混合 / JSON",
		"key_int": false, "res_script": null, "flexible": false,
	}
	if dict.is_empty():
		match prop:
			"melee_weapon_sprite_seq_cols", "melee_weapon_sprite_attack2_seq_cols", "seq_cols", "fx_seq_cols":
				return {
					"kind": DV_INT, "label": "int（帧列号）",
					"key_int": true, "res_script": null, "flexible": false,
				}
			"melee_weapon_sprite_offsets", "melee_weapon_sprite_step_offsets", "melee_weapon_sprite_attack2_step_offsets", "bullet_spawn_offsets", "attack_effect_offsets":
				return {
					"kind": DV_RESOURCE, "label": "WeaponEffectOffsets",
					"key_int": false,
					"res_script": load("res://script/weapon_effect_offsets.gd"),
					"flexible": false,
				}
			_:
				## 真正未知的空字典：允许在弹窗里自己选值类型（默认 String）
				return {
					"kind": DV_STRING, "label": "String（可改）",
					"key_int": false, "res_script": null, "flexible": true,
				}

	info["key_int"] = _dict_keys_are_int(dict)
	var kinds: Dictionary = {}
	for v: Variant in dict.values():
		kinds[_dict_value_kind(v)] = true
	if kinds.is_empty():
		return info
	var kind: String = ""
	if kinds.size() == 1:
		kind = str(kinds.keys()[0])
	elif kinds.size() == 2 and kinds.has("int") and kinds.has("float"):
		## int/float 混排：全是整数值（如 2.0）就按 int 处理，否则按 float。
		## 例：防火斧 melee_weapon_sprite_seq_cols = {0:0, 1:1, 2:2.0} 实际是列号表。
		var integral: bool = true
		for v: Variant in dict.values():
			if v is float and not is_equal_approx(v, round(v)):
				integral = false
				break
		kind = "int" if integral else "float"
	else:
		return info
	match kind:
		"int", "float", "bool", "string", "vector2", "color":
			info["kind"] = kind
			info["label"] = _dict_value_kind_label(kind, null)
		"resource":
			var script: Script = null
			var mixed: bool = false
			for v: Variant in dict.values():
				var s: Script = (v as Resource).get_script()
				if script == null:
					script = s
				elif s != script:
					mixed = true
					break
			if mixed:
				return info
			info["kind"] = DV_RESOURCE
			info["res_script"] = script
			info["label"] = _script_display_name(script)
		_:
			return info
	return info


func _dict_keys_are_int(dict: Dictionary) -> bool:
	for k: Variant in dict.keys():
		if not (k is int):
			return false
	return true


func _dict_value_kind(v: Variant) -> String:
	if v is bool:
		return "bool"
	if v is int:
		return "int"
	if v is float:
		return "float"
	if v is String or v is StringName:
		return "string"
	if v is Vector2:
		return "vector2"
	if v is Color:
		return "color"
	if v is Texture2D:
		return "texture"
	if v is Resource:
		return "resource"
	return "other"


func _dict_value_kind_label(kind: String, script: Script) -> String:
	match kind:
		DV_INT: return "int"
		DV_FLOAT: return "float"
		DV_BOOL: return "bool"
		DV_STRING: return "String"
		DV_VECTOR2: return "Vector2"
		DV_COLOR: return "Color"
		DV_TEXTURE: return "Texture2D"
		DV_RESOURCE: return _script_display_name(script)
	return "混合"


func _script_display_name(script: Script) -> String:
	if script == null:
		return "Resource"
	var n: String = script.get_global_name()
	if not n.is_empty():
		return n
	var p: String = script.resource_path
	return p.get_file().get_basename() if not p.is_empty() else "Resource"


func _build_generic_dict_editor(prop: String, dict: Dictionary, ti: Dictionary) -> Control:
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	var summary := _label("%d 项 · %s" % [dict.size(), str(ti.get("label", ""))], 12, C_MUTED)
	summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var keys: Array[String] = []
	for k: Variant in dict.keys():
		keys.append(str(k))
	if not keys.is_empty():
		summary.tooltip_text = "\n".join(keys)
	box.add_child(summary)
	if prop.ends_with("_offsets"):
		var pv := _button("预览", false)
		pv.custom_minimum_size = Vector2(52, 28)
		pv.tooltip_text = "可视化调整偏移（拖黄点 / 武器图）"
		pv.pressed.connect(func(): _open_offset_preview(prop))
		box.add_child(pv)
	var btn := _button("编辑…", false)
	btn.custom_minimum_size = Vector2(64, 28)
	btn.pressed.connect(func(): _open_generic_dict_dialog(prop, dict, ti))
	box.add_child(btn)
	return box


func _build_texture_dict_editor(prop: String, dict: Dictionary) -> Control:
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	var summary := _label("贴图列表 · %d 项" % dict.size(), 12, C_MUTED)
	summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var keys: Array[String] = []
	for k: Variant in dict.keys():
		keys.append(str(k))
	if not keys.is_empty():
		summary.tooltip_text = "\n".join(keys)
	box.add_child(summary)
	var btn := _button("编辑…", false)
	btn.custom_minimum_size = Vector2(64, 28)
	btn.pressed.connect(func(): _open_texture_dict_dialog(prop, dict))
	box.add_child(btn)
	return box


## 项目里出现过的所有 WeaponData.weapon_state_name（去重排序），用作键下拉建议。
func _weapon_state_names() -> Array[String]:
	var out: Array[String] = []
	for e: Dictionary in _entries:
		var s: String = str(e.get("state", "")).strip_edges()
		if not s.is_empty() and not out.has(s):
			out.append(s)
	out.sort()
	return out


func _next_weapon_state(used: Dictionary) -> String:
	for s: String in _weapon_state_names():
		if not used.has(s):
			return s
	return ""


func _dict_is_json_editable(dict: Dictionary) -> bool:
	for v: Variant in dict.values():
		if v is int or v is float or v is bool or v is String or v is Vector2:
			continue
		return false
	return true


func _set_prop(prop: String, value: Variant) -> void:
	if _res == null:
		return
	_res.set(prop, value)
	if not _dirty:
		_dirty = true
		_update_header()


func _set_texture_prop(prop: String, path: String) -> void:
	var tex: Texture2D = load(path) as Texture2D if ResourceLoader.exists(path) else null
	_set_prop(prop, tex)
	var row: Dictionary = _asset_rows.get(prop, {})
	if not row.is_empty():
		if row.get("thumb") != null and is_instance_valid(row["thumb"]):
			(row["thumb"] as TextureRect).texture = tex
		if row.get("path") != null and is_instance_valid(row["path"]):
			(row["path"] as Label).text = path
	_preview_show(tex, path, prop)


func _res_path_of(obj: Resource) -> String:
	if obj == null:
		return ""
	return obj.resource_path


# ═══════════════════════════════════════
# 资源浏览器
# ═══════════════════════════════════════

func _open_browser_for_prop(prop: String, mode: int) -> void:
	var current: String = ""
	var obj: Variant = _res.get(prop) if _res != null else null
	if obj is Resource:
		current = (obj as Resource).resource_path
	_open_browser(mode, current, func(path: String):
		match mode:
			MODE_TEXTURE: _set_texture_prop(prop, path)
			MODE_AUDIO: _set_prop(prop, load(path) as AudioStream)
			MODE_SCENE: _set_prop(prop, load(path) as PackedScene)
			_: _set_prop(prop, load(path))
		_refresh_asset_row(prop))


func _open_browser(mode: int, current: String, on_pick: Callable) -> void:
	if _browser != null:
		return
	var b: Control = BROWSER.new()
	_browser = b
	add_child(b)
	b.picked.connect(func(path: String):
		if is_instance_valid(b):
			b.queue_free()
		_browser = null
		on_pick.call(path))
	b.closed.connect(func():
		if is_instance_valid(b):
			b.queue_free()
		_browser = null)
	b.open(mode, current)


func _refresh_asset_row(prop: String) -> void:
	var row: Dictionary = _asset_rows.get(prop, {})
	if row.is_empty():
		return
	var obj: Variant = _res.get(prop)
	if row.get("thumb") != null and is_instance_valid(row["thumb"]):
		(row["thumb"] as TextureRect).texture = obj as Texture2D
	if row.get("path") != null and is_instance_valid(row["path"]):
		(row["path"] as Label).text = _res_path_of(obj as Resource)


func _open_current_texture_browser() -> void:
	if _res == null:
		return
	var current: String = ""
	for prop: String in _asset_rows.keys():
		var obj: Variant = _res.get(prop)
		if obj is Texture2D:
			current = (obj as Texture2D).resource_path
			_open_browser(MODE_TEXTURE, current, func(path: String): _set_texture_prop(prop, path))
			return
	_open_browser(MODE_TEXTURE, current, func(path: String): pass)


# ═══════════════════════════════════════
# 保存 / 重新加载
# ═══════════════════════════════════════

func _save_current(show_toast: bool = true) -> void:
	if _res == null or _selected_path.is_empty():
		return
	## 数值数组等字段在 focus_exited 才提交：保存前先让当前输入框失焦。
	var focus: Control = get_viewport().gui_get_focus_owner()
	if focus != null:
		focus.release_focus()
	## ★先抓原 uid（2026-11-02 实测：编辑器二进制「跑场景」这条路保存 .tres 会丢 uid 头，
	## 与 tools/add_bullet_physics_layer.gd 踩的是同一个坑）—— 地图 .tscn 按 uid 引用武器/物品
	## 资源，丢了会退化成路径回退 + invalid UID 噪音。保存后补回。
	var keep_uid: String = _read_resource_uid(_selected_path)
	var err: Error = ResourceSaver.save(_res, _selected_path)
	if err != OK:
		_toast_show("保存失败（%d）：%s" % [err, _selected_path], C_ERR)
		return
	_reapply_resource_uid(_selected_path, keep_uid)
	_dirty = false
	_update_header()
	## 列表可能改了名称 / id / 图标 → 重建但保住选中项
	_entry["name"] = str(_res.get("item_name")) if _res.get("item_name") != null else _entry.get("name", "")
	_entry["id"] = str(_res.get("item_id")) if _res.get("item_id") != null else _entry.get("id", "")
	_rebuild_list()
	if show_toast:
		_toast_show("已保存：%s" % _selected_path.get_file(), C_OK)


## 读 .tres 头部 `uid="uid://xxx"` 的完整文本（没有则返回空串）。
func _read_resource_uid(path: String) -> String:
	var f: FileAccess = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var head: String = f.get_line()
	f.close()
	var i: int = head.find("uid=\"")
	if i < 0:
		return ""
	var j: int = head.find("\"", i + 5)
	if j < 0:
		return ""
	return head.substr(i + 5, j - i - 5)


## 把 uid 补回 .tres 头部（幂等：头部已有 uid / uid 为空都不动）。
func _reapply_resource_uid(path: String, uid: String) -> void:
	if uid.is_empty():
		return
	var f: FileAccess = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return
	var text: String = f.get_as_text()
	f.close()
	var first_nl: int = text.find("\n")
	var head: String = text.substr(0, first_nl) if first_nl > 0 else text
	if head.contains("uid=") or not head.begins_with("[gd_resource"):
		return
	var fixed: String = head.replace("format=3", "format=3 uid=\"%s\"" % uid)
	var w: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if w == null:
		_toast_show("uid 回写失败：%s" % path, C_ERR)
		return
	w.store_string(fixed + text.substr(first_nl))
	w.close()


func _reload_current() -> void:
	if _selected_path.is_empty():
		return
	if str(_entry.get("kind", K_OTHER)) == K_OTHER:
		return
	var res: Resource = ResourceLoader.load(_selected_path, "", ResourceLoader.CACHE_MODE_REPLACE) as Resource
	if res == null:
		_toast_show("重新加载失败：%s" % _selected_path, C_ERR)
		return
	_res = res
	_dirty = false
	_update_header()
	_rebuild_inspector()
	_refresh_preview_from_entry()
	_toast_show("已从磁盘重新加载", C_OK)


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		var key := event as InputEventKey
		if key.ctrl_pressed and key.keycode == KEY_S:
			_save_current()
			get_viewport().set_input_as_handled()
			return
		if key.keycode == KEY_ESCAPE:
			## 资源浏览器自己处理 Esc；它开着时不要把背后的弹窗一起关掉。
			if _browser != null:
				return
			if _offset_overlay != null:
				_offset_overlay.queue_free()
				_offset_overlay = null
				get_viewport().set_input_as_handled()
			elif _region_overlay != null:
				_region_overlay.queue_free()
				_region_overlay = null
				get_viewport().set_input_as_handled()
			elif _resource_overlay != null:
				_resource_overlay.queue_free()
				_resource_overlay = null
				get_viewport().set_input_as_handled()
			elif _generic_dict_overlay != null:
				_generic_dict_overlay.queue_free()
				_generic_dict_overlay = null
				get_viewport().set_input_as_handled()
			elif _texture_dict_overlay != null:
				_texture_dict_overlay.queue_free()
				_texture_dict_overlay = null
				get_viewport().set_input_as_handled()
			elif _json_overlay != null:
				_json_overlay.queue_free()
				_json_overlay = null
				get_viewport().set_input_as_handled()
			elif _filter_overlay != null:
				_filter_overlay.queue_free()
				_filter_overlay = null
				get_viewport().set_input_as_handled()


# ═══════════════════════════════════════
# 预览
# ═══════════════════════════════════════

func _refresh_preview_from_entry() -> void:
	var tex: Texture2D = _icon_for(_entry)
	_preview_show(tex, str(_entry.get("icon", "")), "")
	var name_text: String = str(_entry.get("name", ""))
	_preview_title.text = name_text if not name_text.is_empty() else "预览"


func _preview_show(tex: Texture2D, path: String, prop: String) -> void:
	_preview_texture = tex
	_preview_tex.texture = tex
	_preview_placeholder.visible = tex == null
	if tex == null:
		_preview_info.text = ""
		_zoom_label.text = "100%"
		_preview_title.text = "预览"
		return
	_fit_zoom()
	var title: String = prop if not prop.is_empty() else path.get_file()
	_preview_title.text = title if not title.is_empty() else "预览"
	_preview_info.text = "%d × %d\n%s" % [tex.get_width(), tex.get_height(), path]


func _fit_zoom() -> void:
	if _preview_texture == null:
		return
	var s: Vector2 = _preview_texture.get_size()
	if s.x <= 0.0 or s.y <= 0.0:
		return
	var fit: float = minf((_preview_clip.size.x - 12.0) / s.x, (_preview_clip.size.y - 12.0) / s.y)
	_zoom = clampf(minf(fit, 1.0), 0.05, 8.0)
	_apply_zoom()


func _zoom_by(f: float) -> void:
	if _preview_texture == null:
		return
	_zoom = clampf(_zoom * f, 0.05, 8.0)
	_apply_zoom()


func _apply_zoom() -> void:
	if _preview_texture == null:
		return
	var s: Vector2 = _preview_texture.get_size() * _zoom
	_preview_tex.size = s
	_preview_tex.position = ((_preview_clip.size - s) * 0.5).floor()
	_zoom_label.text = "%d%%" % int(round(_zoom * 100.0))


func _on_preview_gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_zoom_by(1.15)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_zoom_by(0.87)


# ═══════════════════════════════════════
# 筛选弹窗
# ═══════════════════════════════════════

func _open_filter() -> void:
	if _filter_overlay != null:
		return
	var vp: Vector2 = get_viewport_rect().size
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)
	_filter_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.55)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	panel.size = Vector2(470, 590)
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)

	var title := _label("筛选资源", 18, C_TEXT)
	title.position = Vector2(18, 14)
	title.size = Vector2(300, 28)
	panel.add_child(title)

	var counts: Dictionary = {}
	for e: Dictionary in _entries:
		var k: String = str(e.get("kind", K_OTHER))
		counts[k] = int(counts.get(k, 0)) + 1

	var checks: Dictionary = {}
	var y: float = 56.0
	for k: String in KIND_ORDER:
		var cb := CheckBox.new()
		cb.text = str(KIND_LABELS.get(k, k))
		cb.button_pressed = bool(_filter.get(k, true))
		cb.position = Vector2(20, y)
		cb.size = Vector2(300, 28)
		cb.add_theme_font_override("font", _font)
		cb.add_theme_font_size_override("font_size", EDITOR_UI.fs(14))
		panel.add_child(cb)
		checks[k] = cb
		var cnt := _label("(%d)" % int(counts.get(k, 0)), 12, C_MUTED)
		cnt.position = Vector2(360, y + 5)
		cnt.size = Vector2(80, 20)
		cnt.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		panel.add_child(cnt)
		y += 38.0

	var all_btn := _button("全选", false)
	all_btn.position = Vector2(20, y + 8)
	all_btn.size = Vector2(80, 30)
	all_btn.pressed.connect(func():
		for k: String in checks.keys():
			(checks[k] as CheckBox).button_pressed = true)
	panel.add_child(all_btn)

	var none_btn := _button("全不选", false)
	none_btn.position = Vector2(108, y + 8)
	none_btn.size = Vector2(80, 30)
	none_btn.pressed.connect(func():
		for k: String in checks.keys():
			(checks[k] as CheckBox).button_pressed = false)
	panel.add_child(none_btn)

	var cancel := _button("取消", false)
	cancel.position = Vector2(190, y + 8)
	cancel.size = Vector2(80, 30)
	cancel.pressed.connect(func(): overlay.queue_free(); _filter_overlay = null)
	panel.add_child(cancel)

	var apply := _button("应用", true)
	apply.position = Vector2(300, y + 8)
	apply.size = Vector2(150, 30)
	apply.pressed.connect(func():
		for k: String in checks.keys():
			_filter[k] = (checks[k] as CheckBox).button_pressed
		overlay.queue_free()
		_filter_overlay = null
		_rebuild_list())
	panel.add_child(apply)


# ═══════════════════════════════════════
# 字典 JSON 弹窗
# ═══════════════════════════════════════

func _open_json_dialog(prop: String, dict: Dictionary) -> void:
	if _json_overlay != null:
		return
	var vp: Vector2 = get_viewport_rect().size
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)
	_json_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	panel.size = Vector2(760, 600)
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)

	var title := _label("编辑字典：%s" % prop, 16, C_TEXT)
	title.position = Vector2(18, 14)
	title.size = Vector2(600, 26)
	panel.add_child(title)

	var text := TextEdit.new()
	text.position = Vector2(18, 48)
	text.size = Vector2(724, 470)
	text.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	text.add_theme_font_override("font", _font)
	text.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
	text.text = JSON.stringify(_dict_to_json(dict), "\t", false)
	panel.add_child(text)

	var err_label := _label("", 12, C_ERR)
	err_label.position = Vector2(18, 526)
	err_label.size = Vector2(500, 20)
	panel.add_child(err_label)

	var cancel := _button("取消", false)
	cancel.position = Vector2(500, 550)
	cancel.size = Vector2(100, 32)
	cancel.pressed.connect(func(): overlay.queue_free(); _json_overlay = null)
	panel.add_child(cancel)

	var apply := _button("应用", true)
	apply.position = Vector2(620, 550)
	apply.size = Vector2(122, 32)
	apply.pressed.connect(func():
		var parsed: Variant = JSON.parse_string(text.text)
		if not (parsed is Dictionary):
			err_label.text = "JSON 解析失败：必须是一个对象 { ... }"
			return
		var out: Dictionary = _json_to_dict(parsed as Dictionary, dict)
		_set_prop(prop, out)
		overlay.queue_free()
		_json_overlay = null
		_rebuild_inspector())
	panel.add_child(apply)


func _dict_to_json(dict: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k: Variant in dict.keys():
		var v: Variant = dict[k]
		if v is Vector2:
			out[str(k)] = [(v as Vector2).x, (v as Vector2).y]
		else:
			out[str(k)] = v
	return out


func _json_to_dict(parsed: Dictionary, original: Dictionary) -> Dictionary:
	var int_keys: bool = false
	var vector_values: bool = false
	for k: Variant in original.keys():
		if k is int:
			int_keys = true
		if original[k] is Vector2:
			vector_values = true
	var out: Dictionary = {}
	for k: String in parsed.keys():
		var key: Variant = int(k) if int_keys and k.is_valid_int() else k
		var v: Variant = parsed[k]
		if vector_values and v is Array and (v as Array).size() == 2:
			out[key] = Vector2(float(v[0]), float(v[1]))
		elif original.get(key) is int and v is float:
			out[key] = int(v)
		else:
			out[key] = v
	return out


# ═══════════════════════════════════════
# 贴图字典弹窗（角色 / 武器：状态名 → 行走图）
# ═══════════════════════════════════════

func _open_texture_dict_dialog(prop: String, dict: Dictionary) -> void:
	if _texture_dict_overlay != null:
		return
	var vp: Vector2 = get_viewport_rect().size
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)
	_texture_dict_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	panel.size = Vector2(780, 660)
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)

	var title := _label("编辑贴图列表：%s" % prop, 16, C_TEXT)
	title.position = Vector2(18, 14)
	title.size = Vector2(600, 26)
	panel.add_child(title)

	var what: String = "攻击行走图" if prop == "weapon_attack_walk_textures" else "行走图"
	var fallback_line: String = "未配置的键回退到武器自带的 weapon_walk_texture。"
	if prop == "weapon_attack_walk_textures":
		fallback_line = "未配置的键回退 weapon_attack_walk_texture → 再回退举起图（默认＝举起图）。"
	var hint := _label(
		"键 = weapon_state_name；值 = 该武器状态下的%s。\n%s" % [what, fallback_line],
		11, C_MUTED)
	hint.position = Vector2(18, 40)
	hint.size = Vector2(744, 34)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(hint)

	var head_key := _label("武器状态（键）", 11, C_MUTED)
	head_key.position = Vector2(24, 78)
	head_key.size = Vector2(150, 16)
	panel.add_child(head_key)
	var head_tex := _label("贴图 / 路径", 11, C_MUTED)
	head_tex.position = Vector2(248, 78)
	head_tex.size = Vector2(300, 16)
	panel.add_child(head_tex)

	var scroll := ScrollContainer.new()
	scroll.position = Vector2(18, 100)
	scroll.size = Vector2(744, 456)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)

	var list := VBoxContainer.new()
	list.add_theme_constant_override("separation", 6)
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(list)

	var rows: Array[Dictionary] = []
	for k: Variant in dict.keys():
		_add_texture_dict_row(list, rows, str(k), dict[k] as Texture2D)

	var err := _label("", 12, C_ERR)
	err.position = Vector2(18, 566)
	err.size = Vector2(480, 18)
	panel.add_child(err)

	var add := _button("＋ 添加一项", false)
	add.position = Vector2(18, 594)
	add.size = Vector2(140, 32)
	add.pressed.connect(func():
		var used: Dictionary = {}
		for r: Dictionary in rows:
			used[(r["key"] as LineEdit).text.strip_edges()] = true
		_add_texture_dict_row(list, rows, _next_weapon_state(used), null)
		err.text = "")
	panel.add_child(add)

	var cancel := _button("取消", false)
	cancel.position = Vector2(536, 594)
	cancel.size = Vector2(100, 32)
	cancel.pressed.connect(func():
		overlay.queue_free()
		_texture_dict_overlay = null)
	panel.add_child(cancel)

	var apply := _button("确定", true)
	apply.position = Vector2(648, 594)
	apply.size = Vector2(114, 32)
	apply.pressed.connect(func():
		var out: Dictionary = {}
		for i: int in range(rows.size()):
			var r: Dictionary = rows[i]
			var key: String = (r["key"] as LineEdit).text.strip_edges()
			if key.is_empty():
				err.text = "第 %d 行的武器状态名为空（不要的项请点行尾 −）" % [i + 1]
				return
			if out.has(key):
				err.text = "武器状态名重复：%s" % key
				return
			var tex: Texture2D = r["tex"] as Texture2D
			if tex == null:
				err.text = "「%s」还没有选择贴图" % key
				return
			out[key] = tex
		_set_prop(prop, out)
		overlay.queue_free()
		_texture_dict_overlay = null
		_rebuild_inspector())
	panel.add_child(apply)


## 一行：键输入 + 已有状态名下拉 + 缩略图 + 路径 + 选图/清除/删除。
## `rows` 里存 {root,key,tex,thumb,path}，确定时按行顺序收集。
func _add_texture_dict_row(list: VBoxContainer, rows: Array[Dictionary],
		key_text: String, tex: Texture2D) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	row.custom_minimum_size = Vector2(0, 52)
	list.add_child(row)

	var key_edit := LineEdit.new()
	key_edit.text = key_text
	key_edit.custom_minimum_size = Vector2(150, 30)
	key_edit.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	key_edit.placeholder_text = "如 Pistol / Melee"
	key_edit.add_theme_font_override("font", _font)
	key_edit.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
	row.add_child(key_edit)

	var menu := MenuButton.new()
	menu.text = "▾"
	menu.tooltip_text = "从项目里出现过的 weapon_state_name 选择"
	menu.custom_minimum_size = Vector2(32, 30)
	menu.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	menu.add_theme_font_override("font", _font)
	menu.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
	menu.add_theme_color_override("font_color", C_TEXT)
	menu.add_theme_stylebox_override("normal", _panel_sb(Color("#333333"), Color("#454545"), 3))
	menu.add_theme_stylebox_override("hover", _panel_sb(Color("#3d3d3d"), Color("#505050"), 3))
	menu.add_theme_stylebox_override("pressed", _panel_sb(Color("#2a2a2a"), Color("#454545"), 3))
	var popup: PopupMenu = menu.get_popup()
	popup.add_theme_font_override("font", _font)
	for state: String in _weapon_state_names():
		popup.add_item(state)
	popup.id_pressed.connect(func(id: int):
		key_edit.text = popup.get_item_text(id))
	row.add_child(menu)

	var thumb := TextureRect.new()
	thumb.custom_minimum_size = Vector2(48, 48)
	thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	thumb.texture = tex
	row.add_child(thumb)

	var path_label := _label("（未选择）" if tex == null else tex.resource_path, 11, C_MUTED)
	path_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	path_label.clip_text = true
	path_label.mouse_filter = Control.MOUSE_FILTER_PASS
	path_label.tooltip_text = "" if tex == null else tex.resource_path
	row.add_child(path_label)

	var pick := _button("…", false)
	pick.custom_minimum_size = Vector2(30, 30)
	pick.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	pick.tooltip_text = "打开项目图像浏览器"
	row.add_child(pick)

	var clear := _button("✕", false)
	clear.custom_minimum_size = Vector2(30, 30)
	clear.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	clear.tooltip_text = "清除贴图（保留键）"
	row.add_child(clear)

	var del := _button("−", false)
	del.custom_minimum_size = Vector2(30, 30)
	del.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	del.tooltip_text = "删除这一项"
	row.add_child(del)

	var entry: Dictionary = {
		"root": row, "key": key_edit, "tex": tex,
		"thumb": thumb, "path": path_label,
	}
	rows.append(entry)

	pick.pressed.connect(func():
		var current: String = ""
		var t: Texture2D = entry["tex"] as Texture2D
		if t != null:
			current = t.resource_path
		_open_browser(MODE_TEXTURE, current, func(path: String):
			var nt: Texture2D = load(path) as Texture2D if ResourceLoader.exists(path) else null
			entry["tex"] = nt
			thumb.texture = nt
			path_label.text = path if nt != null else "（未选择）"
			path_label.tooltip_text = path_label.text))
	clear.pressed.connect(func():
		entry["tex"] = null
		thumb.texture = null
		path_label.text = "（未选择）"
		path_label.tooltip_text = "")
	del.pressed.connect(func():
		for i: int in range(rows.size() - 1, -1, -1):
			if rows[i].get("root") == row:
				rows.remove_at(i)
				break
		row.queue_free())


# ═══════════════════════════════════════
# 通用字典弹窗（标量 / Resource 值）
# ═══════════════════════════════════════

## ── 整型数组行式编辑（近战命中步号数组等）：摘要 + 「编辑…」按钮打开行式弹窗 ──
func _build_int_array_dialog_row(prop: String, arr: Array) -> Control:
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	var parts: Array[String] = []
	for v: Variant in arr:
		parts.append(str(int(v)))
	var lbl := _label("步号：[%s]（%d 项）" % [", ".join(parts) if not parts.is_empty() else "空", arr.size()], 12, C_MUTED)
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.clip_text = true
	box.add_child(lbl)
	var btn := _button("编辑…", false)
	btn.custom_minimum_size = Vector2(64, 28)
	btn.pressed.connect(func():
		var cur: Array[int] = []
		for v: Variant in arr:
			cur.append(int(v))
		_open_int_array_dialog(prop, cur))
	box.add_child(btn)
	return box


## 行式编辑 Array[int]（与通用字典弹窗同款：每项一行 + 添加 / 删除 / 确定）。
func _open_int_array_dialog(prop: String, arr: Array[int]) -> void:
	if _generic_dict_overlay != null:
		return
	var is_second: bool = prop == "melee_attack2_hit_at_sequence_indices"
	var title_txt: String = "第二击命中步号数组" if is_second else "近战命中步号数组"
	var vp: Vector2 = get_viewport_rect().size
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)
	_generic_dict_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	panel.size = Vector2(640, 560)
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)

	var title := _label("编辑数组：%s（%s）" % [title_txt, prop], 16, C_TEXT)
	title.position = Vector2(18, 14)
	title.size = Vector2(600, 26)
	panel.add_child(title)

	var hint_txt: String = ("第二击在列出的每个序列步号创建近战判定；留空 = 回退第一击的命中步号数组。" if is_second
		else "在列出的每个序列步号创建近战判定（可配多个命中帧，步号从 0 起）。")
	var hint := _label(hint_txt, 11, C_MUTED)
	hint.position = Vector2(18, 44)
	hint.size = Vector2(604, 36)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(hint)

	var scroll := ScrollContainer.new()
	scroll.position = Vector2(18, 88)
	scroll.size = Vector2(604, 350)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)
	var list := VBoxContainer.new()
	list.add_theme_constant_override("separation", 6)
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(list)

	var rows: Array[Dictionary] = []
	var add_row := func(val: int):
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		var idx_lbl := _label("第 %d 项" % (rows.size() + 1), 12, C_MUTED)
		idx_lbl.custom_minimum_size = Vector2(70, 0)
		row.add_child(idx_lbl)
		var spin := SpinBox.new()
		spin.min_value = 0.0
		spin.max_value = 99.0
		spin.step = 1.0
		spin.allow_greater = true
		spin.add_theme_font_override("font", _font)
		spin.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		spin.custom_minimum_size = Vector2(120, 0)
		spin.set_value_no_signal(float(val))
		row.add_child(spin)
		var del := _button("删除", false)
		del.custom_minimum_size = Vector2(56, 26)
		var entry: Dictionary = {"row": row, "spin": spin}
		del.pressed.connect(func():
			rows.erase(entry)
			row.queue_free())
		row.add_child(del)
		list.add_child(row)
		rows.append(entry)
	for v: int in arr:
		add_row.call(v)

	var err := _label("", 12, C_ERR)
	err.position = Vector2(18, 446)
	err.size = Vector2(520, 18)
	panel.add_child(err)

	var add := _button("＋ 添加一项", false)
	add.position = Vector2(18, 478)
	add.size = Vector2(140, 32)
	add.pressed.connect(func():
		var next_v: int = rows.size()
		add_row.call(next_v)
		err.text = "")
	panel.add_child(add)

	var cancel := _button("取消", false)
	cancel.position = Vector2(396, 478)
	cancel.size = Vector2(100, 32)
	cancel.pressed.connect(func():
		overlay.queue_free()
		_generic_dict_overlay = null)
	panel.add_child(cancel)

	var apply := _button("确定", true)
	apply.position = Vector2(508, 478)
	apply.size = Vector2(114, 32)
	apply.pressed.connect(func():
		var out: Array[int] = []
		for r: Dictionary in rows:
			var v2: int = int(round((r["spin"] as SpinBox).value))
			if not out.has(v2):
				out.append(v2)
		_set_prop(prop, out)
		overlay.queue_free()
		_generic_dict_overlay = null
		_rebuild_inspector())
	panel.add_child(apply)


# ═══════════════════════════════════════
# 通用数值数组弹窗（Array[int] / Array[float]）
# ═══════════════════════════════════════

## 数组摘要（单行展示用；空数组带备注）。条目多时只显示前几项，完整值放 tooltip。
func _array_summary_text(arr: Array, is_float: bool, empty_note: String = "空") -> String:
	if arr.is_empty():
		return "0 项（%s）" % empty_note
	return "%d 项：%s" % [arr.size(), _array_brief(arr, is_float)]


func _array_brief(arr: Array, is_float: bool, max_items: int = 6) -> String:
	var parts: Array[String] = []
	for i: int in mini(arr.size(), max_items):
		parts.append(_array_fmt_val(arr[i], is_float))
	if arr.size() > max_items:
		parts.append("…")
	return ", ".join(parts)


func _array_fmt_val(v: Variant, is_float: bool) -> String:
	return str(float(v)) if is_float else str(int(v))


## 完整数组（每项一行 `下标: 值`），用于摘要 tooltip。
func _array_full_text(arr: Array, is_float: bool) -> String:
	var lines: Array[String] = []
	for i: int in arr.size():
		lines.append("%d: %s" % [i, _array_fmt_val(arr[i], is_float)])
	return "\n".join(lines)


# ── 数组/字典弹窗的帧预览图（角色动作帧与斩击图集帧）──────────────────────────
## 帧预览上下文（由调用方创建）：
##   {"kind":"char_seq", "stage":Resource, "fallback_tex":Texture2D}   行号=步号，值=char_idx
##   {"kind":"hit_frames", "stage":Resource, "fallback_tex":Texture2D} 值=步号（显示该步角色动作帧）
##   {"kind":"char_sheets", "stage":Resource, "fallback_tex":Texture2D} 行号=步号，值=walk_sheets 下标
##   {"kind":"fx_entry_index", "cfg":ShowdownConfig, "fallback_tex":Texture2D} 值=图集条目下标
##   {"kind":"fx_dict", "sheet":Texture2D, "cols":int, "rows":int}     字典弹窗：列映射预览

func _sakuya_showdown_pose_tex() -> Texture2D:
	var cd: CharacterData = _character_by_id("sakuya")
	if cd != null and cd.sakuya_showdown_pose_texture != null:
		return cd.sakuya_showdown_pose_texture
	var p: String = "res://art/Characters/咲夜セット近接武器B.png"
	return load(p) as Texture2D if ResourceLoader.exists(p) else null


func _sakuya_showdown_fx_tex() -> Texture2D:
	var cd: CharacterData = _character_by_id("sakuya")
	if cd != null and cd.sakuya_showdown_fx_sheet != null:
		return cd.sakuya_showdown_fx_sheet
	var p: String = "res://art/WeaponAttack/赤姫ショウダウン(剣)/赤姫ショウダウン(剣)_attack1.png"
	return load(p) as Texture2D if ResourceLoader.exists(p) else null


## 非搓招连段（专属连段 MeleeComboStage 等）的默认行走图：当前武器攻击动作图 → 角色默认。
func _default_combo_walk_tex() -> Texture2D:
	var cd: CharacterData = _character_by_id("sakuya")
	if _res is WeaponData and cd != null:
		var wd: WeaponData = _res as WeaponData
		var atk: Texture2D = wd.get_attack_walk_texture(cd)
		if atk != null:
			return atk
		var t: Texture2D = cd.get_weapon_walk_texture(wd.weapon_state_name)
		if t != null:
			return t
	if cd != null and cd.sakuya_showdown_pose_texture != null:
		return cd.sakuya_showdown_pose_texture
	return null


## 是不是搓招连段（ShowdownConfig：有 startup_msec 字段）。
func _is_showdown_resource(res: Resource) -> bool:
	return res != null and res.get("startup_msec") != null


func _preview_char_sequence(stage: Resource) -> Array:
	if stage == null:
		return []
	if stage.has_method("get_effective_char_sequence"):
		return stage.call("get_effective_char_sequence") as Array
	var v: Variant = stage.get("char_sequence")
	return v if v is Array else []


## 第 step 步实际使用的行走图贴图（walk_sheets / char_frame_sheets / walk_texture / fallback）。
func _preview_walk_texture_for_step(stage: Resource, fallback: Texture2D, step: int) -> Texture2D:
	if stage == null:
		return fallback
	if stage.has_method("get_walk_frame_textures"):
		var seq: Array = _preview_char_sequence(stage)
		var texs: Array = stage.call("get_walk_frame_textures", fallback, maxi(1, seq.size())) as Array
		if step >= 0 and step < texs.size() and texs[step] is Texture2D:
			return texs[step] as Texture2D
		return fallback
	var wt: Variant = stage.get("walk_texture")
	if wt is Texture2D:
		return wt as Texture2D
	var sheets_v: Variant = stage.get("walk_sheets")
	var fsheets_v: Variant = stage.get("char_frame_sheets")
	if sheets_v is Array and not (sheets_v as Array).is_empty():
		var si: int = 0
		if fsheets_v is Array and step >= 0 and step < (fsheets_v as Array).size():
			si = clampi(int((fsheets_v as Array)[step]), 0, (sheets_v as Array).size() - 1)
		if (sheets_v as Array)[si] is Texture2D:
			return (sheets_v as Array)[si] as Texture2D
	return fallback


## 行走图角色格帧 → AtlasTexture（frame=1 为站立帧，与预览一致）。
func _walk_frame_atlas(tex: Texture2D, char_idx: int, direction: int) -> Texture2D:
	if tex == null:
		return null
	var rect: Rect2 = WALK.region_rect(tex, char_idx, clampi(direction, 0, 3), 1)
	rect.position.x = clampf(rect.position.x, 0.0, maxf(0.0, float(tex.get_width()) - rect.size.x))
	rect.position.y = clampf(rect.position.y, 0.0, maxf(0.0, float(tex.get_height()) - rect.size.y))
	var at := AtlasTexture.new()
	at.atlas = tex
	at.region = rect
	return at


## 图集单帧（col,row）→ AtlasTexture。
func _fx_frame_atlas(sheet: Texture2D, cols: int, rows: int, col: int, direction: int) -> Texture2D:
	if sheet == null:
		return null
	var c: int = maxi(1, cols)
	var r: int = maxi(1, rows)
	var cw: float = float(sheet.get_width()) / float(c)
	var chh: float = float(sheet.get_height()) / float(r)
	var at := AtlasTexture.new()
	at.atlas = sheet
	at.region = Rect2(float(clampi(col, 0, c - 1)) * cw, float(clampi(direction, 0, r - 1)) * chh, cw, chh)
	return at


## 帧预览缩略图容器：深色底 + 细边框 + 最近邻 TextureRect（透明底的图集帧也看得清）。
## 返回 [holder: PanelContainer, rect: TextureRect]。
func _make_preview_thumb_box(box_size: Vector2, tip: String = "") -> Array:
	var holder := PanelContainer.new()
	holder.custom_minimum_size = box_size
	holder.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	holder.add_theme_stylebox_override("panel", _panel_sb(Color("#1b1b1e"), Color("#4a4a52"), 3))
	holder.mouse_filter = Control.MOUSE_FILTER_PASS
	holder.tooltip_text = tip
	var rect := TextureRect.new()
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	rect.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(rect)
	return [holder, rect]


## 按数组字段名生成帧预览上下文（无预览的数组返回 {}）。
func _array_preview_ctx_for(stage: Resource, prop: String) -> Dictionary:
	if stage == null:
		return {}
	var is_sd: bool = _is_showdown_resource(stage)
	var fallback_walk: Texture2D = _sakuya_showdown_pose_tex() if is_sd else _default_combo_walk_tex()
	match prop:
		"char_sequence":
			return {"kind": "char_seq", "stage": stage, "fallback_tex": fallback_walk}
		"char_frame_sheets":
			return {"kind": "char_sheets", "stage": stage, "fallback_tex": fallback_walk}
		"hit_frames":
			return {"kind": "hit_frames", "stage": stage, "fallback_tex": fallback_walk}
		"fx_sequence":
			if stage.get("fx_entries") is Array:
				return {"kind": "fx_entry_index", "cfg": stage, "fallback_tex": _sakuya_showdown_fx_tex()}
	return {}


## 数组弹窗某一行（第 row_index 项，值 value）的预览贴图；无预览返回 null。
func _array_preview_texture(ctx: Dictionary, row_index: int, value: int, direction: int) -> Texture2D:
	if ctx.is_empty():
		return null
	var kind: String = str(ctx.get("kind", ""))
	match kind:
		"char_seq":
			var stage: Resource = ctx.get("stage") as Resource
			var seq: Array = _preview_char_sequence(stage)
			var step: int = clampi(row_index, 0, maxi(0, seq.size() - 1)) if not seq.is_empty() else 0
			var tex: Texture2D = _preview_walk_texture_for_step(stage, ctx.get("fallback_tex") as Texture2D, step)
			return _walk_frame_atlas(tex, value, direction)
		"hit_frames":
			var stage2: Resource = ctx.get("stage") as Resource
			var seq2: Array = _preview_char_sequence(stage2)
			if seq2.is_empty():
				return null
			var step2: int = clampi(value, 0, seq2.size() - 1)
			var tex2: Texture2D = _preview_walk_texture_for_step(stage2, ctx.get("fallback_tex") as Texture2D, step2)
			return _walk_frame_atlas(tex2, int(seq2[step2]), direction)
		"char_sheets":
			var stage3: Resource = ctx.get("stage") as Resource
			var seq3: Array = _preview_char_sequence(stage3)
			var char_idx: int = int(seq3[clampi(row_index, 0, seq3.size() - 1)]) if not seq3.is_empty() else 0
			var tex3: Texture2D = null
			var sheets_v: Variant = stage3.get("walk_sheets") if stage3 != null else null
			if sheets_v is Array and not (sheets_v as Array).is_empty():
				var si: int = clampi(value, 0, (sheets_v as Array).size() - 1)
				if (sheets_v as Array)[si] is Texture2D:
					tex3 = (sheets_v as Array)[si] as Texture2D
			if tex3 == null and stage3 != null and stage3.get("walk_texture") is Texture2D:
				tex3 = stage3.get("walk_texture") as Texture2D
			if tex3 == null:
				tex3 = ctx.get("fallback_tex") as Texture2D
			return _walk_frame_atlas(tex3, char_idx, direction)
		"fx_entry_index":
			var cfg: Resource = ctx.get("cfg") as Resource
			if cfg == null or not cfg.has_method("get_fx_entries"):
				return null
			var entries: Array = cfg.call("get_fx_entries") as Array
			if entries.is_empty():
				return null
			var entry: Resource = entries[clampi(value, 0, entries.size() - 1)] as Resource
			if entry == null:
				return null
			var sheet: Texture2D = entry.get("sheet") as Texture2D
			if sheet == null:
				sheet = cfg.get("fx_sheet") as Texture2D
			if sheet == null:
				sheet = ctx.get("fallback_tex") as Texture2D
			var cols: int = maxi(1, int(entry.get("cols")))
			var rows: int = maxi(1, int(entry.get("rows")))
			return _fx_frame_atlas(sheet, cols, rows, 0, direction)
		"fx_dict":
			return _fx_frame_atlas(ctx.get("sheet") as Texture2D, int(ctx.get("cols", 4)),
				int(ctx.get("rows", 4)), value, direction)
	return null


func _refresh_array_thumbs(rows: Array[Dictionary], ctx: Dictionary, dir: int) -> void:
	if ctx.is_empty():
		return
	for i: int in rows.size():
		var entry: Dictionary = rows[i]
		var thumb: TextureRect = entry.get("thumb") as TextureRect
		if thumb == null:
			continue
		var ed: Control = entry.get("editor") as Control
		var val: int = int(round((ed as SpinBox).value)) if ed is SpinBox else 0
		thumb.texture = _array_preview_texture(ctx, i, val, dir)


## 行式编辑任意数值数组（char_sequence / char_frame_sheets / hit_damage_mults /
## fx_sequence 等）：每项一行，可改值 / ↑↓ 调顺序 / ✕ 删除 / ＋ 追加，条目数不设上限。
## target 非空 → 写 target.set(prop, out) 并调 on_applied（不重建整页）；
## target 为空 → 走 _set_prop 并重建检查器（同通用字典弹窗）。
func _open_array_dialog(prop: String, arr: Array, is_float: bool, target: Resource = null,
		on_applied: Callable = Callable(), title_override: String = "", hint_override: String = "",
		preview_ctx: Dictionary = {}) -> void:
	if _generic_dict_overlay != null:
		return
	var has_preview: bool = not preview_ctx.is_empty()
	var preview_dir: Array[int] = [0]
	var type_txt: String = "Array[float]" if is_float else "Array[int]"
	var vp: Vector2 = get_viewport_rect().size
	var panel_size: Vector2 = Vector2(720, minf(620.0, vp.y - 40.0))
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	## 必须压在连段/预览等其它浮层之上（它们会每帧 queue_redraw，别被预览画穿）。
	overlay.z_index = 50
	add_child(overlay)
	_generic_dict_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.size = panel_size
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	## 实底遮罩：只靠 Panel 主题样式时，底下的实时预览仍可能透出来。
	var bg_fill := ColorRect.new()
	bg_fill.color = C_PANEL
	bg_fill.position = Vector2.ZERO
	bg_fill.size = panel_size
	bg_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(bg_fill)

	var title := _label("编辑数组：%s" % (title_override if not title_override.is_empty() else prop), 16, C_TEXT)
	title.position = Vector2(18, 14)
	title.size = Vector2(panel_size.x - 36, 26)
	title.clip_text = true
	panel.add_child(title)

	var type_lbl := _label("", 11, C_MUTED)
	type_lbl.position = Vector2(18, 44)
	type_lbl.size = Vector2(panel_size.x - (220.0 if has_preview else 36.0), 18)
	panel.add_child(type_lbl)
	var dir_opt: OptionButton = null
	if has_preview:
		## 预览方向（角色动作帧 / 图集帧都按方向取行）。
		var dir_lbl := _label("预览方向", 11, C_MUTED)
		dir_lbl.position = Vector2(panel_size.x - 190, 46)
		dir_lbl.size = Vector2(64, 16)
		panel.add_child(dir_lbl)
		dir_opt = _offset_option([["下", 0], ["左", 1], ["右", 2], ["上", 3]], 0)
		dir_opt.position = Vector2(panel_size.x - 122, 40)
		dir_opt.size = Vector2(104, 28)
		dir_opt.tooltip_text = "预览图取哪一方向（角色 4 方向 / 图集方向行）"
		panel.add_child(dir_opt)

	var hint_txt: String = hint_override if not hint_override.is_empty() else \
		("每项一行：直接改数值 / 「上 / 下」调整顺序 / 「删」删除；「＋ 添加一项」在末尾追加（默认沿用最后一项）。\n"
		+ "条目数不设上限（长动作序列也能整条编辑），点「确定」后整条写回。")
	var hint := _label(hint_txt, 11, C_MUTED)
	hint.position = Vector2(18, 68)
	hint.size = Vector2(panel_size.x - 36, 36)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(hint)

	var scroll := ScrollContainer.new()
	scroll.position = Vector2(18, 112)
	scroll.size = Vector2(panel_size.x - 36, panel_size.y - 112 - 92)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)

	var list := VBoxContainer.new()
	list.add_theme_constant_override("separation", 6)
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(list)

	var rows: Array[Dictionary] = []
	var refresh_meta := func():
		for i: int in rows.size():
			(rows[i]["idx"] as Label).text = "第 %d 项" % (i + 1)
		type_lbl.text = "类型：%s · 共 %d 项" % [type_txt, rows.size()]
		_refresh_array_thumbs(rows, preview_ctx, preview_dir[0])
	if dir_opt != null:
		dir_opt.item_selected.connect(func(i: int):
			preview_dir[0] = i
			_refresh_array_thumbs(rows, preview_ctx, preview_dir[0]))

	var add_row := func(val: Variant):
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		var idx_lbl := _label("", 12, C_MUTED)
		idx_lbl.custom_minimum_size = Vector2(70, 0)
		idx_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(idx_lbl)
		var thumb: TextureRect = null
		if has_preview and not is_float:
			var tb: Array = _make_preview_thumb_box(Vector2(56, 64),
				"当前项的帧预览（随数值/方向/顺序实时更新）")
			row.add_child(tb[0])
			thumb = tb[1]
		var editor: Control = null
		if is_float:
			## 浮点用 LineEdit（SpinBox 会按 step 舍入，倍率/时长需要保留原精度）。
			var le := LineEdit.new()
			le.text = _array_fmt_val(val, true)
			le.placeholder_text = "小数（如 0.14）"
			le.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			le.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			le.add_theme_font_override("font", _font)
			le.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
			editor = le
		else:
			var spin := SpinBox.new()
			spin.min_value = -99999.0
			spin.max_value = 99999.0
			spin.step = 1.0
			spin.allow_greater = true
			spin.allow_lesser = true
			spin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			spin.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			spin.add_theme_font_override("font", _font)
			spin.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
			spin.set_value_no_signal(float(int(val)))
			editor = spin
		row.add_child(editor)
		var up := _button("上", false)
		up.custom_minimum_size = Vector2(32, 26)
		up.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		up.tooltip_text = "上移一项"
		row.add_child(up)
		var down := _button("下", false)
		down.custom_minimum_size = Vector2(32, 26)
		down.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		down.tooltip_text = "下移一项"
		row.add_child(down)
		var del := _button("删", false)
		del.custom_minimum_size = Vector2(32, 26)
		del.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		del.tooltip_text = "删除这一项"
		row.add_child(del)
		var entry: Dictionary = {"row": row, "editor": editor, "idx": idx_lbl, "thumb": thumb}
		rows.append(entry)
		list.add_child(row)
		if has_preview and not is_float:
			## 数值改了 → 即时刷新本行预览（如 char_sequence 换 char_idx）。
			(editor as SpinBox).value_changed.connect(func(_v: float):
				if thumb != null:
					var ri: int = rows.find(entry)
					if ri >= 0:
						thumb.texture = _array_preview_texture(preview_ctx, ri,
							int(round((editor as SpinBox).value)), preview_dir[0]))
		up.pressed.connect(func():
			var i: int = rows.find(entry)
			if i > 0:
				rows.remove_at(i)
				rows.insert(i - 1, entry)
				list.move_child(row, i - 1)
				refresh_meta.call())
		down.pressed.connect(func():
			var i: int = rows.find(entry)
			if i >= 0 and i < rows.size() - 1:
				rows.remove_at(i)
				rows.insert(i + 1, entry)
				list.move_child(row, i + 1)
				refresh_meta.call())
		del.pressed.connect(func():
			rows.erase(entry)
			row.queue_free()
			refresh_meta.call())

	for v: Variant in arr:
		add_row.call(v)
	refresh_meta.call()

	var err := _label("", 12, C_ERR)
	err.position = Vector2(18, panel_size.y - 100)
	err.size = Vector2(panel_size.x - 300, 18)
	panel.add_child(err)

	var add := _button("＋ 添加一项", false)
	add.position = Vector2(18, panel_size.y - 70)
	add.size = Vector2(140, 32)
	add.tooltip_text = "在末尾追加一项（默认沿用最后一项的值）"
	add.pressed.connect(func():
		var dv: Variant = 0.0 if is_float else 0
		if not rows.is_empty():
			var last_ed: Control = rows[rows.size() - 1]["editor"] as Control
			if is_float:
				var txt: String = (last_ed as LineEdit).text.strip_edges()
				dv = float(txt) if txt.is_valid_float() else 0.0
			else:
				dv = int(round((last_ed as SpinBox).value))
		add_row.call(dv)
		refresh_meta.call()
		err.text = "")
	panel.add_child(add)

	var cancel := _button("取消", false)
	cancel.position = Vector2(panel_size.x - 244, panel_size.y - 70)
	cancel.size = Vector2(100, 32)
	cancel.pressed.connect(func():
		overlay.queue_free()
		_generic_dict_overlay = null)
	panel.add_child(cancel)

	var apply := _button("确定", true)
	apply.position = Vector2(panel_size.x - 132, panel_size.y - 70)
	apply.size = Vector2(114, 32)
	apply.pressed.connect(func():
		var out_i: Array[int] = []
		var out_f: Array[float] = []
		for i: int in rows.size():
			var ed: Control = rows[i]["editor"] as Control
			if is_float:
				var txt2: String = (ed as LineEdit).text.strip_edges()
				if not txt2.is_valid_float():
					err.text = "第 %d 项不是数字：%s" % [i + 1, txt2 if not txt2.is_empty() else "（空）"]
					return
				out_f.append(float(txt2))
			else:
				out_i.append(int(round((ed as SpinBox).value)))
		var out_val: Variant = out_f if is_float else out_i
		if target != null:
			target.set(prop, out_val)
			_dirty = true
			_update_header()
			if on_applied.is_valid():
				on_applied.call()
		else:
			_set_prop(prop, out_val)
		overlay.queue_free()
		_generic_dict_overlay = null
		if target == null:
			_rebuild_inspector())
	panel.add_child(apply)


## 图集列映射字典（fx_seq_cols / seq_cols）的预览上下文：
## 键 = 角色动作步号，值 = 图集列号；行内预览显示该图集列在当前方向行上的帧。
func _fx_dict_preview_ctx(target: Resource, prop: String, fallback_sheet: Texture2D = null) -> Dictionary:
	if target == null or not (prop == "fx_seq_cols" or prop == "seq_cols"):
		return {}
	var sheet: Texture2D = null
	var cols: int = 4
	var rows: int = 4
	if target.has_method("get_col_for_step"):
		## ShowdownFxEntry：sheet / cols / rows / seq_cols
		sheet = target.get("sheet") as Texture2D
		cols = maxi(1, int(target.get("cols")))
		rows = maxi(1, int(target.get("rows")))
	else:
		sheet = target.get("fx_sheet") as Texture2D
		cols = maxi(1, int(target.get("fx_cols")))
		rows = maxi(1, int(target.get("fx_rows")))
	if sheet == null:
		sheet = fallback_sheet
	if sheet == null and _is_showdown_resource(target):
		sheet = _sakuya_showdown_fx_tex()
	if sheet == null:
		return {}
	return {"kind": "fx_dict", "sheet": sheet, "cols": cols, "rows": rows}


## 字典弹窗行内图集预览：取当前值（列号）+ 当前预览方向（行号）拼 AtlasTexture。
func _update_fx_dict_thumb(entry: Dictionary, info: Dictionary) -> void:
	var th: TextureRect = entry.get("thumb") as TextureRect
	if th == null:
		return
	var fx_ctx: Variant = info.get("fx_preview")
	if not (fx_ctx is Dictionary) or (fx_ctx as Dictionary).is_empty():
		return
	var col: int = 0
	var val_ctl: Variant = entry.get("value")
	if val_ctl is SpinBox:
		col = int(round((val_ctl as SpinBox).value))
	var dir_ref: Variant = info.get("fx_dir")
	var dir: int = int((dir_ref as Array)[0]) if dir_ref is Array and not (dir_ref as Array).is_empty() else 0
	th.texture = _fx_frame_atlas((fx_ctx as Dictionary).get("sheet") as Texture2D,
		int((fx_ctx as Dictionary).get("cols", 4)), int((fx_ctx as Dictionary).get("rows", 4)), col, dir)


func _refresh_fx_dict_thumbs(rows: Array[Dictionary], info: Dictionary) -> void:
	for r: Dictionary in rows:
		_update_fx_dict_thumb(r, info)


## 行式编辑任意「键 → 标量 / Resource」字典：
##   · 键类型 / 值类型由 _dict_type_info 推断（空字典可从下拉选）；
##   · 标量（int/float/bool/String/Vector2/Color）直接内联编辑；
##   · Resource（如 WeaponEffectOffsets）点「编辑…」打开对象字段弹窗。
## preview_ctx 非空（或 prop 为 fx_seq_cols/seq_cols 自动推断）时，每行带图集帧预览 + 方向切换。
func _open_generic_dict_dialog(prop: String, dict: Dictionary, ti: Dictionary,
		target: Resource = null, on_applied: Callable = Callable(), title_override: String = "",
		preview_ctx: Dictionary = {}) -> void:
	if _generic_dict_overlay != null:
		return
	var info: Dictionary = ti.duplicate(true)
	if preview_ctx.is_empty():
		preview_ctx = _fx_dict_preview_ctx(target if target != null else _res, prop)
	var has_fx_preview: bool = not preview_ctx.is_empty()
	if has_fx_preview:
		info["fx_preview"] = preview_ctx
		info["fx_dir"] = [0]
	## 「按步号」偏移表的键是 `角色:步号` 复合串：行里给两个下拉，别让用户手打。
	## 这样和「预览」里的按步号设置是同一套口径，值也能在同一个弹窗里逐条改。
	## 第二击的步号表（2026-10-26）同样处理 —— 步号范围取第二击自己的序列长度。
	if _is_step_offset_prop(prop):
		info["step_key"] = true
		info["step_count"] = _weapon_step_count(prop)
		info["char_ids"] = _player_ids_for_step_key()
	var vp: Vector2 = get_viewport_rect().size
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	## 压在所有已打开浮层之上（含搓招连段面板里的实时预览）。
	overlay.z_index = 50
	add_child(overlay)
	_generic_dict_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.size = Vector2(880, 700)
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	## 实底遮罩：只靠 Panel 主题样式时，底下的实时预览仍可能透出来。
	var bg_fill := ColorRect.new()
	bg_fill.color = C_PANEL
	bg_fill.position = Vector2.ZERO
	bg_fill.size = Vector2(880, 700)
	bg_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(bg_fill)

	var title := _label("编辑字典：%s" % (title_override if not title_override.is_empty() else prop), 16, C_TEXT)
	title.position = Vector2(18, 14)
	title.size = Vector2(600, 26)
	panel.add_child(title)

	var key_label := _label(
		"键：角色 + 步号" if bool(info.get("step_key", false))
		else "键类型：%s" % ("int" if bool(info.get("key_int", false)) else "String"),
		11, C_MUTED)
	key_label.position = Vector2(18, 44)
	key_label.size = Vector2(150, 18)
	panel.add_child(key_label)

	var val_label := _label("值类型：%s" % str(info.get("label", "")), 11, C_MUTED)
	val_label.position = Vector2(180, 44)
	val_label.size = Vector2(300, 18)
	panel.add_child(val_label)

	var type_btn: OptionButton = null
	if bool(info.get("flexible", false)):
		type_btn = OptionButton.new()
		type_btn.position = Vector2(480, 40)
		type_btn.size = Vector2(170, 26)
		type_btn.add_theme_font_override("font", _font)
		type_btn.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		var type_rows: Array = [
			[DV_STRING, "String"], [DV_INT, "int"], [DV_FLOAT, "float"],
			[DV_BOOL, "bool"], [DV_VECTOR2, "Vector2"], [DV_COLOR, "Color"],
			[DV_TEXTURE, "Texture2D"],
		]
		for i: int in range(type_rows.size()):
			type_btn.add_item(str(type_rows[i][1]), i)
			type_btn.set_item_metadata(i, str(type_rows[i][0]))
			if str(type_rows[i][0]) == str(info.get("kind", DV_STRING)):
				type_btn.select(i)
		type_btn.item_selected.connect(func(idx: int):
			info["kind"] = str(type_btn.get_item_metadata(idx))
			info["label"] = _dict_value_kind_label(str(info["kind"]), null)
			val_label.text = "值类型：%s" % str(info["label"]))
		panel.add_child(type_btn)

	var dir_opt: OptionButton = null
	if has_fx_preview:
		## 图集帧预览方向（行 = 方向：下/左/右/上）。
		var pdir_lbl := _label("预览方向", 11, C_MUTED)
		pdir_lbl.position = Vector2(660, 46)
		pdir_lbl.size = Vector2(60, 16)
		panel.add_child(pdir_lbl)
		dir_opt = _offset_option([["下", 0], ["左", 1], ["右", 2], ["上", 3]], 0)
		dir_opt.position = Vector2(726, 40)
		dir_opt.size = Vector2(118, 28)
		dir_opt.tooltip_text = "行内图集预览取哪一方向行（下/左/右/上）"
		panel.add_child(dir_opt)

	var hint := _label(
		("键 = 角色 + 步号（`角色:步号`）；`*` = 所有角色共用这一步。\n"
			+ "值点「编辑…」改四方向偏移；没配的步号会回退角色基线 `melee_weapon_sprite_offsets`。")
		if bool(info.get("step_key", false)) else
		("键 / 值类型按现有条目自动推断；新增行会沿用这个类型。\n"
			+ "Resource 值点「编辑…」改对象字段（如四方向偏移），改的是副本，确定后才写回。"),
		11, C_MUTED)
	hint.position = Vector2(18, 72)
	hint.size = Vector2(844, 34)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(hint)

	var head_key := _label("角色 / 步号" if bool(info.get("step_key", false)) else "键", 11, C_MUTED)
	head_key.position = Vector2(24, 116)
	head_key.size = Vector2(150, 16)
	panel.add_child(head_key)
	var head_val := _label("值", 11, C_MUTED)
	head_val.position = Vector2(196, 116)
	head_val.size = Vector2(300, 16)
	panel.add_child(head_val)

	var scroll := ScrollContainer.new()
	scroll.position = Vector2(18, 138)
	scroll.size = Vector2(844, 456)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)

	var list := VBoxContainer.new()
	list.add_theme_constant_override("separation", 6)
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(list)

	var rows: Array[Dictionary] = []
	if dir_opt != null:
		dir_opt.item_selected.connect(func(i: int):
			(info["fx_dir"] as Array)[0] = i
			_refresh_fx_dict_thumbs(rows, info))
	for k: Variant in dict.keys():
		_add_generic_dict_row(list, rows, prop, k, dict[k], info)

	var err := _label("", 12, C_ERR)
	err.position = Vector2(18, 606)
	err.size = Vector2(520, 18)
	panel.add_child(err)

	var add := _button("＋ 添加一项", false)
	add.position = Vector2(18, 634)
	add.size = Vector2(140, 32)
	add.pressed.connect(func():
		if type_btn != null:
			type_btn.disabled = true
			type_btn.tooltip_text = "已有条目后值类型固定"
		var next_key: Variant = _next_generic_key(prop, rows, bool(info.get("key_int", false)))
		var next_val: Variant = _default_dict_value(str(info.get("kind", DV_STRING)),
			info.get("res_script") as Script)
		_add_generic_dict_row(list, rows, prop, next_key, next_val, info)
		err.text = "")
	panel.add_child(add)

	var cancel := _button("取消", false)
	cancel.position = Vector2(636, 634)
	cancel.size = Vector2(100, 32)
	cancel.pressed.connect(func():
		overlay.queue_free()
		_generic_dict_overlay = null)
	panel.add_child(cancel)

	var apply := _button("确定", true)
	apply.position = Vector2(748, 634)
	apply.size = Vector2(114, 32)
	apply.pressed.connect(func():
		var out: Dictionary = {}
		for i: int in range(rows.size()):
			var r: Dictionary = rows[i]
			var key: Variant = _generic_row_key(r)
			if key is String and (key as String).strip_edges().is_empty():
				err.text = "第 %d 行的键为空" % [i + 1]
				return
			if out.has(key):
				err.text = "键重复：%s" % str(key)
				return
			var v: Variant = _generic_row_value(r)
			var kind: String = str(r.get("kind", DV_STRING))
			if (kind == DV_RESOURCE or kind == DV_TEXTURE) and v == null:
				err.text = "「%s」还没有配置值" % str(key)
				return
			out[key] = v
		if target != null:
			target.set(prop, out)
			_dirty = true
			_update_header()
			if on_applied.is_valid():
				on_applied.call()
		else:
			_set_prop(prop, out)
		overlay.queue_free()
		_generic_dict_overlay = null
		if target == null:
			_rebuild_inspector())
	panel.add_child(apply)


func _next_generic_key(prop: String, rows: Array[Dictionary], key_int: bool) -> Variant:
	var used: Dictionary = {}
	for r: Dictionary in rows:
		used[_generic_row_key(r)] = true
	if _is_step_offset_prop(prop):
		## 先按角色顺序找第一个空位（nobita:0、nobita:1…），最后才给 `*`。
		for cid: String in _player_ids_for_step_key():
			for i: int in range(_weapon_step_count(prop)):
				var k: String = "%s:%d" % [cid, i]
				if not used.has(k):
					return k
		for i: int in range(_weapon_step_count(prop)):
			var w: String = "*:%d" % i
			if not used.has(w):
				return w
		return ""
	if key_int:
		var mx: int = -1
		for k: Variant in used.keys():
			mx = maxi(mx, int(k))
		return mx + 1
	for s: String in _dict_key_suggestions(prop):
		if not used.has(s):
			return s
	return ""


## 当前武器有几个攻击步（步号表的下拉范围）。非武器资源回退 3。
## `prop` 传第二击的步号表时用第二击序列算（两段步数常常不同）。
func _weapon_step_count(prop: String = "") -> int:
	if _res is WeaponData:
		var wd := _res as WeaponData
		if prop == "melee_weapon_sprite_attack2_step_offsets":
			return maxi(wd.get_melee_attack2_char_sequence().size(), 1)
		return maxi(wd.get_melee_attack_char_sequence().size(), 1)
	return 3


## 是否是「按步号」的偏移表（第一击 / 第二击两套，结构相同）。
func _is_step_offset_prop(prop: String) -> bool:
	return prop == "melee_weapon_sprite_step_offsets" \
		or prop == "melee_weapon_sprite_attack2_step_offsets"


## 步号表可选的「角色」：项目里所有玩家角色 id（`*` 在 UI 里单独加）。
func _player_ids_for_step_key() -> Array[String]:
	var out: Array[String] = []
	for e: Dictionary in _entries:
		if str(e.get("kind", "")) != K_PLAYER:
			continue
		var cid: String = str(e.get("id", "")).strip_edges()
		if not cid.is_empty() and not out.has(cid):
			out.append(cid)
	out.sort()
	## のび太 放最前（预览默认角色）：新加步号条目时第一顺位就是 nobita:N。
	if out.has("nobita"):
		out.erase("nobita")
		out.insert(0, "nobita")
	return out


func _dict_key_suggestions(prop: String) -> Array[String]:
	var out: Array[String] = []
	## 动作图「按步号」偏移表：键是 `角色:步号` 复合串，先给 `*:步号` 再给每个角色。
	if _is_step_offset_prop(prop):
		var steps: int = _weapon_step_count(prop)
		for i: int in range(steps):
			out.append("*:%d" % i)
		for e: Dictionary in _entries:
			if str(e.get("kind", "")) != K_PLAYER:
				continue
			var pid: String = str(e.get("id", "")).strip_edges()
			if pid.is_empty():
				continue
			for i: int in range(steps):
				out.append("%s:%d" % [pid, i])
		return out
	## 偏移表按角色 id 配（bullet_spawn_offsets / attack_effect_offsets /
	## melee_weapon_sprite_offsets）；键建议直接列项目里的玩家角色 id。
	if prop.ends_with("_offsets"):
		for e: Dictionary in _entries:
			if str(e.get("kind", "")) != K_PLAYER:
				continue
			var cid: String = str(e.get("id", "")).strip_edges()
			if not cid.is_empty() and not out.has(cid):
				out.append(cid)
		out.sort()
	return out


func _default_dict_value(kind: String, res_script: Script) -> Variant:
	match kind:
		DV_INT: return 0
		DV_FLOAT: return 0.0
		DV_BOOL: return false
		DV_STRING: return ""
		DV_VECTOR2: return Vector2.ZERO
		DV_COLOR: return Color.WHITE
		DV_TEXTURE: return null
		DV_RESOURCE:
			if res_script != null:
				return res_script.new()
			return null
	return null


func _add_generic_dict_row(list: VBoxContainer, rows: Array[Dictionary],
		prop: String, key_val: Variant, val: Variant, info: Dictionary) -> void:
	var kind: String = str(info.get("kind", DV_STRING))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	row.custom_minimum_size = Vector2(0, 50)
	list.add_child(row)

	var key_ctrl: Control = null
	## 步号表的第二个下拉（步号）；其它字典保持 null。
	var step_ctrl: OptionButton = null
	if bool(info.get("step_key", false)):
		## 角色 + 步号两个下拉 → 组合成 `角色:步号`。
		## 手打复合键太容易拼错（nobita:1 / nobita1 / 1:nobita），而且看不出有几步。
		var parts: PackedStringArray = str(key_val).split(":")
		var cur_char: String = parts[0] if parts.size() > 0 else "*"
		var cur_step: int = int(parts[1]) if parts.size() > 1 and parts[1].is_valid_int() else 0
		var chars: Array[String] = ["*"]
		for cid: String in (info.get("char_ids", []) as Array):
			if not chars.has(cid):
				chars.append(cid)
		var char_opt := OptionButton.new()
		char_opt.custom_minimum_size = Vector2(132, 30)
		char_opt.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		char_opt.add_theme_font_override("font", _font)
		char_opt.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		for i: int in range(chars.size()):
			char_opt.add_item("*（所有角色）" if chars[i] == "*" else chars[i], i)
			char_opt.set_item_metadata(i, chars[i])
			if chars[i] == cur_char:
				char_opt.select(i)
		var step_opt := OptionButton.new()
		step_opt.custom_minimum_size = Vector2(96, 30)
		step_opt.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		step_opt.add_theme_font_override("font", _font)
		step_opt.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		var step_count: int = maxi(1, int(info.get("step_count", 3)))
		for i: int in range(step_count):
			step_opt.add_item("第%d步" % (i + 1), i)
			step_opt.set_item_metadata(i, i)
		step_opt.select(clampi(cur_step, 0, step_count - 1))
		key_ctrl = char_opt
		step_ctrl = step_opt
		row.add_child(char_opt)
		row.add_child(step_opt)
	elif bool(info.get("key_int", false)):
		var ks := SpinBox.new()
		ks.min_value = -999999
		ks.max_value = 999999
		ks.step = 1
		ks.value = int(key_val)
		ks.custom_minimum_size = Vector2(120, 30)
		ks.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		ks.add_theme_font_override("font", _font)
		ks.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
		key_ctrl = ks
	else:
		var ke := LineEdit.new()
		ke.text = str(key_val)
		ke.placeholder_text = "键（如 nobita）"
		ke.custom_minimum_size = Vector2(150, 30)
		ke.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		ke.add_theme_font_override("font", _font)
		ke.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
		key_ctrl = ke
		var suggestions := _dict_key_suggestions(prop)
		if not suggestions.is_empty():
			var menu := MenuButton.new()
			menu.text = "▾"
			menu.tooltip_text = "从项目里的角色 id 选择"
			menu.custom_minimum_size = Vector2(30, 30)
			menu.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			menu.add_theme_font_override("font", _font)
			menu.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
			menu.add_theme_color_override("font_color", C_TEXT)
			menu.add_theme_stylebox_override("normal", _panel_sb(Color("#333333"), Color("#454545"), 3))
			menu.add_theme_stylebox_override("hover", _panel_sb(Color("#3d3d3d"), Color("#505050"), 3))
			menu.add_theme_stylebox_override("pressed", _panel_sb(Color("#2a2a2a"), Color("#454545"), 3))
			var popup: PopupMenu = menu.get_popup()
			popup.add_theme_font_override("font", _font)
			for s: String in suggestions:
				popup.add_item(s)
			popup.id_pressed.connect(func(id: int):
				ke.text = popup.get_item_text(id))
			## 键固定 150，剩余宽度全部给值（偏移摘要/编辑器），否则键框会吃掉一半。
			key_ctrl.size_flags_horizontal = Control.SIZE_FILL
			row.add_child(key_ctrl)
			row.add_child(menu)
		else:
			key_ctrl.size_flags_horizontal = Control.SIZE_FILL
			row.add_child(key_ctrl)
	if key_ctrl.get_parent() == null:
		key_ctrl.size_flags_horizontal = Control.SIZE_FILL
		row.add_child(key_ctrl)

	var entry: Dictionary = {"root": row, "key": key_ctrl, "kind": kind}
	if step_ctrl != null:
		entry["key_step"] = step_ctrl
	row.add_child(_make_dict_value_control(kind, val, info, entry))
	if info.has("fx_preview"):
		## 图集帧预览（列 = 当前值，行 = 预览方向）；值一改就刷新。
		var tb: Array = _make_preview_thumb_box(Vector2(60, 60), "当前图集列在该方向行的帧预览")
		row.add_child(tb[0])
		entry["thumb"] = tb[1]
		var val_ctl: Variant = entry.get("value")
		if val_ctl is SpinBox:
			(val_ctl as SpinBox).value_changed.connect(func(_v: float): _update_fx_dict_thumb(entry, info))
		_update_fx_dict_thumb(entry, info)
	rows.append(entry)

	var del := _button("−", false)
	del.custom_minimum_size = Vector2(30, 30)
	del.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	del.tooltip_text = "删除这一项"
	del.pressed.connect(func():
		for i: int in range(rows.size() - 1, -1, -1):
			if rows[i].get("root") == row:
				rows.remove_at(i)
				break
		row.queue_free())
	row.add_child(del)


func _generic_row_key(row: Dictionary) -> Variant:
	var c: Control = row.get("key") as Control
	if c is OptionButton and row.get("key_step") != null:
		var step_opt: OptionButton = row.get("key_step") as OptionButton
		return "%s:%d" % [str((c as OptionButton).get_item_metadata((c as OptionButton).selected)),
			step_opt.selected]
	if c is SpinBox:
		return int((c as SpinBox).value)
	if c is LineEdit:
		return (c as LineEdit).text.strip_edges()
	return ""


func _generic_row_value(row: Dictionary) -> Variant:
	match str(row.get("kind", DV_STRING)):
		DV_INT:
			return int((row["value"] as SpinBox).value)
		DV_FLOAT:
			return float((row["value"] as SpinBox).value)
		DV_BOOL:
			return bool((row["value"] as CheckBox).button_pressed)
		DV_STRING:
			return (row["value"] as LineEdit).text
		DV_VECTOR2:
			return Vector2(float((row["vx"] as SpinBox).value),
				float((row["vy"] as SpinBox).value))
		DV_COLOR:
			return (row["value"] as ColorPickerButton).color
		DV_TEXTURE:
			return row.get("tex")
		DV_RESOURCE:
			return row.get("res")
	return null


func _make_dict_value_control(kind: String, val: Variant, info: Dictionary,
		row: Dictionary) -> Control:
	match kind:
		DV_INT:
			var si := SpinBox.new()
			si.min_value = -999999
			si.max_value = 999999
			si.step = 1
			si.value = int(val) if val != null else 0
			si.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			si.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			si.add_theme_font_override("font", _font)
			si.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
			row["value"] = si
			return si
		DV_FLOAT:
			var sf := SpinBox.new()
			sf.min_value = -999999.0
			sf.max_value = 999999.0
			sf.step = 0.1
			sf.value = float(val) if val != null else 0.0
			sf.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			sf.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			sf.add_theme_font_override("font", _font)
			sf.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
			row["value"] = sf
			return sf
		DV_BOOL:
			var cb := CheckBox.new()
			cb.button_pressed = bool(val) if val != null else false
			cb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			row["value"] = cb
			return cb
		DV_STRING:
			var le := LineEdit.new()
			le.text = str(val) if val != null else ""
			le.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			le.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			le.add_theme_font_override("font", _font)
			le.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
			row["value"] = le
			return le
		DV_VECTOR2:
			var box := HBoxContainer.new()
			box.add_theme_constant_override("separation", 4)
			box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			var v: Vector2 = val if val is Vector2 else Vector2.ZERO
			var sx := SpinBox.new()
			sx.min_value = -99999.0
			sx.max_value = 99999.0
			sx.step = 0.1
			sx.value = v.x
			sx.custom_minimum_size = Vector2(100, 30)
			sx.add_theme_font_override("font", _font)
			sx.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
			var sy := SpinBox.new()
			sy.min_value = -99999.0
			sy.max_value = 99999.0
			sy.step = 0.1
			sy.value = v.y
			sy.custom_minimum_size = Vector2(100, 30)
			sy.add_theme_font_override("font", _font)
			sy.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
			var lx := _label("x", 11, C_MUTED)
			var ly := _label("y", 11, C_MUTED)
			box.add_child(lx)
			box.add_child(sx)
			box.add_child(ly)
			box.add_child(sy)
			row["vx"] = sx
			row["vy"] = sy
			row["value"] = box
			return box
		DV_COLOR:
			var cp := ColorPickerButton.new()
			cp.color = val if val is Color else Color.WHITE
			cp.custom_minimum_size = Vector2(140, 30)
			cp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			row["value"] = cp
			return cp
		DV_TEXTURE:
			var box := HBoxContainer.new()
			box.add_theme_constant_override("separation", 6)
			box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			var tex: Texture2D = val as Texture2D
			var thumb := TextureRect.new()
			thumb.custom_minimum_size = Vector2(42, 42)
			thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			thumb.texture = tex
			var path_label := _label("（未选择）" if tex == null else tex.resource_path, 11, C_MUTED)
			path_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			path_label.clip_text = true
			path_label.mouse_filter = Control.MOUSE_FILTER_PASS
			path_label.tooltip_text = "" if tex == null else tex.resource_path
			var pick := _button("…", false)
			pick.custom_minimum_size = Vector2(30, 30)
			var clear := _button("✕", false)
			clear.custom_minimum_size = Vector2(30, 30)
			box.add_child(thumb)
			box.add_child(path_label)
			box.add_child(pick)
			box.add_child(clear)
			row["tex"] = tex
			row["thumb"] = thumb
			row["path"] = path_label
			row["value"] = box
			pick.pressed.connect(func():
				var current: String = ""
				var t: Texture2D = row.get("tex") as Texture2D
				if t != null:
					current = t.resource_path
				_open_browser(MODE_TEXTURE, current, func(path: String):
					var nt: Texture2D = load(path) as Texture2D if ResourceLoader.exists(path) else null
					row["tex"] = nt
					thumb.texture = nt
					path_label.text = path if nt != null else "（未选择）"
					path_label.tooltip_text = path_label.text))
			clear.pressed.connect(func():
				row["tex"] = null
				thumb.texture = null
				path_label.text = "（未选择）"
				path_label.tooltip_text = "")
			return box
		DV_RESOURCE:
			var box := HBoxContainer.new()
			box.add_theme_constant_override("separation", 6)
			box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			var res: Resource = val as Resource
			var summary := _label(_resource_summary(res), 11, C_MUTED)
			summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			summary.clip_text = true
			summary.mouse_filter = Control.MOUSE_FILTER_PASS
			var edit := _button("编辑…", false)
			edit.custom_minimum_size = Vector2(64, 30)
			edit.disabled = res == null
			box.add_child(summary)
			box.add_child(edit)
			row["res"] = res
			row["res_label"] = summary
			row["value"] = box
			edit.pressed.connect(func():
				var cur: Resource = row.get("res") as Resource
				if cur == null:
					return
				_open_resource_dialog(_script_display_name(cur.get_script()), cur,
					func(new_res: Resource):
						row["res"] = new_res
						summary.text = _resource_summary(new_res)))
			return box
	return _label("（不支持的类型）", 11, C_ERR)


func _resource_summary(res: Resource) -> String:
	if res == null:
		return "（未设置）"
	## WeaponEffectOffsets 的四方向：紧凑显示，方便一眼看出哪一项偏了。
	if res.get("down") is Vector2 and res.get("left") is Vector2 \
			and res.get("right") is Vector2 and res.get("up") is Vector2:
		return "下%s 左%s 右%s 上%s" % [
			_fmt_vec(res.get("down")), _fmt_vec(res.get("left")),
			_fmt_vec(res.get("right")), _fmt_vec(res.get("up"))]
	var parts: Array[String] = []
	for p: Dictionary in res.get_property_list():
		if not (int(p.get("usage", 0)) & PROPERTY_USAGE_EDITOR):
			continue
		var n: String = str(p.get("name", ""))
		if n.is_empty() or n == "script" or n.begins_with("resource_"):
			continue
		var v: Variant = res.get(n)
		if v is int or v is float or v is bool or v is String:
			parts.append("%s=%s" % [n, str(v)])
		if parts.size() >= 3:
			break
	return " ".join(parts) if not parts.is_empty() else "（对象）"


func _fmt_vec(v: Vector2) -> String:
	return "(%.0f,%.0f)" % [v.x, v.y]


# ═══════════════════════════════════════
# 子对象弹窗（Resource 的简单字段）
# ═══════════════════════════════════════

## 编辑 Resource 值（如 WeaponEffectOffsets）的简单字段。
## 写的是 duplicate 出来的副本，点确定才通过 on_ok 回写；取消/关窗不改原对象。
func _open_resource_dialog(display_name: String, res: Resource, on_ok: Callable) -> void:
	if _resource_overlay != null or res == null:
		return
	var work: Resource = res.duplicate(true)
	var fields: Array[Dictionary] = []
	for p: Dictionary in work.get_property_list():
		var usage: int = int(p.get("usage", 0))
		if not (usage & PROPERTY_USAGE_EDITOR) or not (usage & PROPERTY_USAGE_STORAGE):
			continue
		var n: String = str(p.get("name", ""))
		if n.is_empty() or n == "script" or n.begins_with("resource_"):
			continue
		var t: int = int(p.get("type", 0))
		if t in [TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING, TYPE_STRING_NAME,
				TYPE_VECTOR2, TYPE_COLOR, TYPE_OBJECT]:
			fields.append(p)

	var vp: Vector2 = get_viewport_rect().size
	var panel_h: float = clampf(170.0 + float(fields.size()) * 66.0, 280.0, 780.0)
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)
	_resource_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.55)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	panel.size = Vector2(640, panel_h)
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)

	var title := _label("编辑对象：%s" % display_name, 15, C_TEXT)
	title.position = Vector2(18, 14)
	title.size = Vector2(500, 24)
	panel.add_child(title)

	var sub := _label("改的是副本；点「确定」才写回字典。", 11, C_MUTED)
	sub.position = Vector2(18, 40)
	sub.size = Vector2(500, 18)
	panel.add_child(sub)

	var scroll := ScrollContainer.new()
	scroll.position = Vector2(18, 66)
	scroll.size = Vector2(604, panel_h - 132.0)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)

	var list := VBoxContainer.new()
	list.add_theme_constant_override("separation", 4)
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(list)

	var docs: Dictionary = {}
	var scr: Script = work.get_script()
	if scr != null and not scr.resource_path.is_empty():
		docs = _parse_script_groups(scr.resource_path).get("field_doc", {})

	var shown: int = 0
	for p: Dictionary in fields:
		var n: String = str(p.get("name", ""))
		var editor: Control = _make_resource_field_editor(work, n, p)
		if editor == null:
			continue
		shown += 1
		var row := VBoxContainer.new()
		row.add_theme_constant_override("separation", 1)
		list.add_child(row)
		var hbox := HBoxContainer.new()
		hbox.add_theme_constant_override("separation", 8)
		row.add_child(hbox)
		var name_label := _label(n, 12, C_MUTED)
		name_label.custom_minimum_size = Vector2(140, 0)
		name_label.clip_text = true
		name_label.tooltip_text = n
		hbox.add_child(name_label)
		editor.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hbox.add_child(editor)
		var doc: String = str(docs.get(n, "")).strip_edges()
		if not doc.is_empty():
			var doc_label := _label(doc, 11, Color("#8f8f8f"))
			doc_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			doc_label.custom_minimum_size = Vector2(0, 0)
			row.add_child(doc_label)
		var line := ColorRect.new()
		line.color = Color(1, 1, 1, 0.035)
		line.custom_minimum_size = Vector2(0, 1)
		list.add_child(line)

	if shown == 0:
		var empty := _label("这个对象没有可用简单字段编辑（可能包含数组/嵌套资源）。", 12, C_MUTED)
		empty.custom_minimum_size = Vector2(0, 60)
		empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		list.add_child(empty)

	var cancel := _button("取消", false)
	cancel.position = Vector2(396, panel_h - 48.0)
	cancel.size = Vector2(100, 32)
	cancel.pressed.connect(func():
		overlay.queue_free()
		_resource_overlay = null)
	panel.add_child(cancel)

	var ok := _button("确定", true)
	ok.position = Vector2(508, panel_h - 48.0)
	ok.size = Vector2(114, 32)
	ok.pressed.connect(func():
		overlay.queue_free()
		_resource_overlay = null
		on_ok.call(work))
	panel.add_child(ok)


func _make_resource_field_editor(res: Resource, prop: String, info: Dictionary) -> Control:
	var type: int = int(info.get("type", 0))
	var value: Variant = res.get(prop)
	match type:
		TYPE_BOOL:
			var cb := CheckBox.new()
			cb.button_pressed = bool(value)
			cb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			cb.toggled.connect(func(on: bool): res.set(prop, on))
			return cb
		TYPE_INT:
			var si := SpinBox.new()
			si.min_value = -999999
			si.max_value = 999999
			si.step = 1
			si.value = int(value)
			si.add_theme_font_override("font", _font)
			si.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
			si.value_changed.connect(func(v: float): res.set(prop, int(v)))
			return si
		TYPE_FLOAT:
			var sf := SpinBox.new()
			sf.min_value = -999999.0
			sf.max_value = 999999.0
			sf.step = 0.1
			sf.value = float(value)
			sf.add_theme_font_override("font", _font)
			sf.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
			sf.value_changed.connect(func(v: float): res.set(prop, float(v)))
			return sf
		TYPE_STRING:
			var le := LineEdit.new()
			le.text = str(value)
			le.add_theme_font_override("font", _font)
			le.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
			le.text_changed.connect(func(t: String): res.set(prop, t))
			return le
		TYPE_STRING_NAME:
			var sn := LineEdit.new()
			sn.text = str(value)
			sn.add_theme_font_override("font", _font)
			sn.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
			sn.text_changed.connect(func(t: String): res.set(prop, StringName(t)))
			return sn
		TYPE_VECTOR2:
			var box := HBoxContainer.new()
			box.add_theme_constant_override("separation", 4)
			var v: Vector2 = value if value is Vector2 else Vector2.ZERO
			var sx := SpinBox.new()
			sx.min_value = -99999.0
			sx.max_value = 99999.0
			sx.step = 0.1
			sx.value = v.x
			sx.custom_minimum_size = Vector2(120, 30)
			sx.add_theme_font_override("font", _font)
			sx.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
			var sy := SpinBox.new()
			sy.min_value = -99999.0
			sy.max_value = 99999.0
			sy.step = 0.1
			sy.value = v.y
			sy.custom_minimum_size = Vector2(120, 30)
			sy.add_theme_font_override("font", _font)
			sy.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
			box.add_child(_label("x", 11, C_MUTED))
			box.add_child(sx)
			box.add_child(_label("y", 11, C_MUTED))
			box.add_child(sy)
			var apply_vec := func(_v: float):
				res.set(prop, Vector2(float(sx.value), float(sy.value)))
			sx.value_changed.connect(apply_vec)
			sy.value_changed.connect(apply_vec)
			return box
		TYPE_COLOR:
			var cp := ColorPickerButton.new()
			cp.color = value if value is Color else Color.WHITE
			cp.custom_minimum_size = Vector2(160, 30)
			cp.color_changed.connect(func(c: Color): res.set(prop, c))
			return cp
		TYPE_OBJECT:
			## 只处理 Texture2D；其它对象（嵌套 Resource / 场景）跳过，避免做成半个通用检查器。
			if not (value is Texture2D) and not (info.get("hint_string", "") == "Texture2D"):
				return null
			var box := HBoxContainer.new()
			box.add_theme_constant_override("separation", 6)
			var tex: Texture2D = value as Texture2D
			var thumb := TextureRect.new()
			thumb.custom_minimum_size = Vector2(42, 42)
			thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			thumb.texture = tex
			var path_label := _label("（未选择）" if tex == null else tex.resource_path, 11, C_MUTED)
			path_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			path_label.clip_text = true
			path_label.mouse_filter = Control.MOUSE_FILTER_PASS
			var pick := _button("…", false)
			pick.custom_minimum_size = Vector2(30, 30)
			var clear := _button("✕", false)
			clear.custom_minimum_size = Vector2(30, 30)
			box.add_child(thumb)
			box.add_child(path_label)
			box.add_child(pick)
			box.add_child(clear)
			pick.pressed.connect(func():
				var current: String = ""
				if res.get(prop) is Texture2D:
					current = (res.get(prop) as Texture2D).resource_path
				_open_browser(MODE_TEXTURE, current, func(path: String):
					var nt: Texture2D = load(path) as Texture2D if ResourceLoader.exists(path) else null
					res.set(prop, nt)
					thumb.texture = nt
					path_label.text = path if nt != null else "（未选择）"))
			clear.pressed.connect(func():
				res.set(prop, null)
				thumb.texture = null
				path_label.text = "（未选择）")
			return box
	return null


# ═══════════════════════════════════════
# 偏移可视化预览（子弹 / 武器动作 / 特效）
# ═══════════════════════════════════════

func _offset_prop(mode: String) -> String:
	match mode:
		"weapon": return "melee_weapon_sprite_offsets"
		"effect": return "attack_effect_offsets"
	return "bullet_spawn_offsets"


## 「按步号」偏移表：第一击 / 第二击各一张（2026-10-26）。
## ⚠ 第二击的空表会回退第一击的表（取值在 WeaponData 里做），但**写入**必须落到第二击自己的表，
## 否则调第二击的偏移会把第一击改掉。
func _offset_step_prop(second: bool) -> String:
	return "melee_weapon_sprite_attack2_step_offsets" if second else "melee_weapon_sprite_step_offsets"


func _offset_mode_label(mode: String) -> String:
	match mode:
		"weapon": return "武器动作"
		"effect": return "攻击特效"
	return "子弹"


func _offset_modes(wd: WeaponData) -> Array[String]:
	var out: Array[String] = []
	if not wd.bullet_list.is_empty():
		out.append("bullet")
	if wd.has_melee_weapon_sprite(false) or wd.melee_weapon_sprite_attack2 != null:
		out.append("weapon")
	if wd.attack_effect_anim_down != null or wd.attack_effect_anim_left != null \
			or wd.attack_effect_anim_right != null or wd.attack_effect_anim_up != null:
		out.append("effect")
	return out


func _player_entries() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e: Dictionary in _entries:
		if str(e.get("kind", "")) != K_PLAYER:
			continue
		var cid: String = str(e.get("id", "")).strip_edges()
		if cid.is_empty():
			continue
		var path: String = str(e.get("path", ""))
		var cname: String = str(e.get("name", cid))
		var cd: CharacterData = load(path) as CharacterData
		if cd != null and not cd.character_name.is_empty():
			cname = cd.character_name
		out.append({"id": cid, "name": cname, "path": path})
	return out


func _character_by_id(cid: String) -> CharacterData:
	for e: Dictionary in _entries:
		if str(e.get("kind", "")) == K_PLAYER and str(e.get("id", "")) == cid:
			var cd: CharacterData = load(str(e.get("path", ""))) as CharacterData
			if cd != null:
				return cd
	var fallback: CharacterData = load("res://object/character_nobita.tres") as CharacterData
	return fallback


func _offset_field(res: Resource, direction: int) -> Vector2:
	if res == null:
		return Vector2.ZERO
	match direction:
		0: return res.get("down") as Vector2 if res.get("down") is Vector2 else Vector2.ZERO
		1: return res.get("left") as Vector2 if res.get("left") is Vector2 else Vector2.ZERO
		2: return res.get("right") as Vector2 if res.get("right") is Vector2 else Vector2.ZERO
		3: return res.get("up") as Vector2 if res.get("up") is Vector2 else Vector2.ZERO
	return Vector2.ZERO


func _set_offset_field(res: Resource, direction: int, value: Vector2) -> void:
	match direction:
		0: res.set("down", value)
		1: res.set("left", value)
		2: res.set("right", value)
		3: res.set("up", value)


## 当前显示的偏移值 + 它来自哪一层。
## 武器动作模式按 `scope` 决定看哪一层：
##   scope = "step"（默认）→ 本步专用 → 所有角色本步 → 角色基线 → 零；
##   scope = "char"        → 只看角色基线（旧行为，所有步共用）。
## `second = true` 时「本步专用」查的是第二击的步号表（缺条目再回退第一击的表）。
## 这样「显示的值」永远等于「拖动会写进去的那一层」，不会出现拖了却没反应。
func _offset_effective(wd: WeaponData, mode: String, cid: String, direction: int,
		bullet_index: int, step: int = -1, scope: String = "step", second: bool = false) -> Dictionary:
	if mode == "weapon":
		if scope == "char":
			var base: Resource = wd.melee_weapon_sprite_offsets.get(cid) as Resource
			return {
				"value": _offset_field(base, direction),
				"using_default": base == null,
				"source": "char" if base != null else "none",
				"res": base,
			}
		var source: String = wd.get_melee_weapon_sprite_offset_source(cid, step, second)
		var value: Vector2 = wd.get_melee_weapon_sprite_offset_by_key(cid, direction, step, second)
		return {"value": value, "using_default": source == "none", "source": source, "res": null}
	var dict: Dictionary = wd.get(_offset_prop(mode))
	var res: Resource = dict.get(cid) as Resource
	if res != null:
		return {"value": _offset_field(res, direction), "using_default": false,
			"source": "char", "res": res}
	var fallback: Vector2 = Vector2.ZERO
	match mode:
		"bullet":
			if bullet_index >= 0 and bullet_index < wd.bullet_list.size():
				fallback = (wd.bullet_list[bullet_index] as BulletData).get_extra_offset(direction)
		"effect":
			fallback = wd.attack_effect_offset_override
	return {"value": fallback, "using_default": true, "source": "none", "res": null}


func _offset_commit(wd: WeaponData, state: Dictionary, value: Vector2) -> void:
	var mode: String = str(state.get("mode", "bullet"))
	var cid: String = str(state.get("char_id", ""))
	var direction: int = int(state.get("direction", 0))
	if cid.is_empty():
		return
	var prop: String = _offset_prop(mode)
	var key: String = cid
	## 武器动作：默认写「角色:步号」这一层；关掉「按步号」才写回角色基线。
	if mode == "weapon" and str(state.get("scope", "step")) == "step":
		prop = _offset_step_prop(bool(state.get("second", false)))
		key = "%s:%d" % [cid, maxi(0, int(state.get("step", 0)))]
	var dict: Dictionary = wd.get(prop)
	var res: Resource = dict.get(key) as Resource
	if res == null:
		res = load("res://script/weapon_effect_offsets.gd").new()
		dict[key] = res
	_set_offset_field(res, direction, value)
	wd.set(prop, dict)
	_set_prop(prop, dict)


## 删掉「本步专用」条目，让这一步回退到角色基线（没有条目就不动）。
func _offset_drop_step(wd: WeaponData, state: Dictionary) -> bool:
	if str(state.get("mode", "")) != "weapon":
		return false
	var cid: String = str(state.get("char_id", ""))
	if cid.is_empty():
		return false
	var key: String = "%s:%d" % [cid, maxi(0, int(state.get("step", 0)))]
	var step_prop: String = _offset_step_prop(bool(state.get("second", false)))
	var dict: Dictionary = wd.get(step_prop)
	if not dict.has(key):
		return false
	dict.erase(key)
	wd.set(step_prop, dict)
	_set_prop(step_prop, dict)
	return true


func _offset_preview_row(text: String, ctrl: Control) -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 8)
	var l := _label(text, 12, C_MUTED)
	l.custom_minimum_size = Vector2(92, 0)
	h.add_child(l)
	ctrl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(ctrl)
	return h


func _offset_spin(value: float, min_v: float, max_v: float) -> SpinBox:
	var sp := SpinBox.new()
	sp.min_value = min_v
	sp.max_value = max_v
	sp.step = 1
	sp.value = value
	sp.add_theme_font_override("font", _font)
	sp.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
	return sp


func _offset_option(items: Array, selected: int) -> OptionButton:
	var opt := OptionButton.new()
	opt.add_theme_font_override("font", _font)
	opt.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
	for i: int in range(items.size()):
		opt.add_item(str(items[i][0]), i)
		opt.set_item_metadata(i, items[i][1])
	if opt.item_count > 0:
		opt.select(clampi(selected, 0, opt.item_count - 1))
	return opt


func _offset_preview_refresh(wd: WeaponData, state: Dictionary, preview: Control,
		ui: Dictionary, reset_drag: bool = false) -> void:
	var mode: String = str(state.get("mode", "bullet"))
	var cid: String = str(state.get("char_id", ""))
	var direction: int = clampi(int(state.get("direction", 0)), 0, 3)
	## 第二击只在「武器动作」模式且武器确实开了第二击时生效（2026-10-26）
	var second: bool = mode == "weapon" and bool(state.get("second", false)) and wd.has_melee_attack2()
	if mode == "weapon" and wd.has_melee_attack2():
		state["second"] = second
	elif mode == "weapon":
		state["second"] = false
	var seq: Array[int] = wd.get_melee_attack2_char_sequence() if second else wd.get_melee_attack_char_sequence()
	var step_cap: int = maxi(seq.size() - 1, 0)
	state["step"] = clampi(int(state.get("step", 0)), 0, step_cap)
	var step: int = int(state["step"])
	var bullet_index: int = maxi(0, int(state.get("bullet_index", 0)))
	if mode == "weapon":
		if not seq.is_empty():
			state["char_idx"] = seq[clampi(step, 0, seq.size() - 1)]
	var char_idx: int = maxi(0, int(state.get("char_idx", wd.get_ready_char_index())))
	var frame: int = clampi(int(state.get("frame", 1)), 0, 2)
	var cd: CharacterData = _character_by_id(cid)
	var scope: String = str(state.get("scope", "step"))
	var eff: Dictionary = _offset_effective(wd, mode, cid, direction, bullet_index, step, scope, second)
	preview.call("set_preview", wd, cd, mode, direction, step, char_idx, frame,
		bullet_index, eff["value"], eff["using_default"], second)
	if reset_drag:
		preview.call("cancel_drag")

	if ui.has("bullet_row"):
		(ui["bullet_row"] as Control).visible = mode == "bullet"
	if ui.has("step_row"):
		(ui["step_row"] as Control).visible = mode == "weapon"
	if ui.has("scope_row"):
		(ui["scope_row"] as Control).visible = mode == "weapon"
	if ui.has("second_row"):
		(ui["second_row"] as Control).visible = mode == "weapon"
	if ui.has("second_check"):
		var sc: CheckBox = ui["second_check"] as CheckBox
		sc.set_pressed_no_signal(second)
		sc.disabled = not wd.has_melee_attack2()
		sc.tooltip_text = "开：预览/编辑第二击（两连击）的动作图与偏移\n" \
			+ ("武器已开启第二击（melee_attack2_enabled）" if wd.has_melee_attack2()
				else "当前武器没开第二击 → 先在「近战第二击（两连击）」组里勾上 melee_attack2_enabled")
	if ui.has("drop_step"):
		var drop: Button = ui["drop_step"] as Button
		var step_dict_drop: Dictionary = wd.get(_offset_step_prop(second))
		drop.visible = mode == "weapon"
		drop.disabled = mode != "weapon" or scope != "step" \
			or not step_dict_drop.has("%s:%d" % [cid, step])
	if ui.has("step_opt") and mode == "weapon":
		## 步号下拉按当前段数重建（第二击序列长度常与第一击不同），并标出已有单独条目的步（✓）。
		var sop: OptionButton = ui["step_opt"] as OptionButton
		var step_dict: Dictionary = wd.get(_offset_step_prop(second))
		sop.clear()
		for i: int in range(seq.size()):
			var col: int = wd.get_melee_weapon_sprite_col(i, second)
			var col_label: String = "前摇" if col == 0 else ("挥动" if col == 1 else ("后摇" if col == 2 else "不显示"))
			var has_entry: bool = step_dict.has("%s:%d" % [cid, i]) or step_dict.has("*:%d" % i)
			sop.add_item("第%d步  idx=%d  %s%s" % [i + 1, seq[i], col_label, "  ✓" if has_entry else ""], i)
		## `select()` 不会触发 item_selected，安全。
		if sop.item_count > 0:
			sop.select(clampi(step, 0, sop.item_count - 1))
	if ui.has("char_row"):
		(ui["char_row"] as Control).visible = mode != "weapon"
	if ui.has("frame_row"):
		## 武器动作也能切 0/1/2 帧查看（默认 1 = 游戏里攻击使用的站立帧）
		(ui["frame_row"] as Control).visible = true
	if ui.has("x"):
		(ui["x"] as SpinBox).set_value_no_signal(float(eff["value"].x))
	if ui.has("y"):
		(ui["y"] as SpinBox).set_value_no_signal(float(eff["value"].y))
	for m: String in (ui.get("mode_buttons", {}) as Dictionary).keys():
		(ui["mode_buttons"][m] as Button).button_pressed = (m == mode)
	if ui.has("status"):
		var dir_label: String = ["下", "左", "右", "上"][direction]
		var bullet_name := ""
		if mode == "bullet" and bullet_index < wd.bullet_list.size():
			var bd: BulletData = wd.bullet_list[bullet_index]
			bullet_name = bd.resource_path.get_file() if not bd.resource_path.is_empty() else "子弹%d" % (bullet_index + 1)
		var source: String = "默认兜底"
		var write_note: String = "（拖动后自动创建条目）"
		if bool(eff["using_default"]):
			source = "默认兜底"
		elif mode == "weapon":
			match str(eff["source"]):
				"step": source = "本步专用"
				"any": source = "所有角色·本步"
				"char": source = "角色基线（本步未单独设置）"
				_: source = "未配置"
		else:
			source = "武器级条目"
		if mode == "weapon":
			write_note = "（写入角色基线）" if scope == "char" else "（拖动写入本步）"
			if str(eff["source"]) == "char" and scope == "step":
				write_note = "（拖动后本步单独覆盖基线）"
		var extra: String = (" · " + bullet_name) if not bullet_name.is_empty() else ""
		var step_note := ""
		if mode == "weapon":
			step_note = "%s · 第%d步" % ["第二击" if second else "第一击", step + 1]
		var dirty_note: String = " · 未保存（Ctrl+S）" if _dirty else ""
		(ui["status"] as Label).text = "%s%s%s · %s · %s%s\n偏移 (%d, %d) · %s%s" % [
			_offset_mode_label(mode), extra, step_note, cid, dir_label, dirty_note,
			roundi(eff["value"].x), roundi(eff["value"].y), source, write_note]


func _open_offset_preview(focus_prop: String = "") -> void:
	if _offset_overlay != null:
		return
	if not (_res is WeaponData):
		_toast_show("偏移预览只支持武器资源", C_WARN)
		return
	var wd: WeaponData = _res
	var modes: Array[String] = _offset_modes(wd)
	if modes.is_empty():
		_toast_show("这把武器没有可预览的偏移（无子弹/武器动作/特效）", C_WARN)
		return
	var players: Array[Dictionary] = _player_entries()
	if players.is_empty():
		_toast_show("没扫描到玩家角色资源", C_ERR)
		return

	var focus_mode: String = ""
	var focus_second: bool = false
	match focus_prop:
		"bullet_spawn_offsets": focus_mode = "bullet"
		"melee_weapon_sprite_offsets": focus_mode = "weapon"
		"melee_weapon_sprite_step_offsets": focus_mode = "weapon"
		"melee_weapon_sprite_attack2_step_offsets":
			focus_mode = "weapon"
			focus_second = true
		"attack_effect_offsets": focus_mode = "effect"
	var mode: String = focus_mode if modes.has(focus_mode) else modes[0]
	var cid: String = "nobita"
	var has_nobita: bool = false
	for p: Dictionary in players:
		if str(p["id"]) == "nobita":
			has_nobita = true
	if not has_nobita:
		cid = str(players[0]["id"])

	var state: Dictionary = {
		"mode": mode,
		"char_id": cid,
		"direction": 0,
		"step": 0,
		"bullet_index": 0,
		"char_idx": wd.get_ready_char_index(),
		"frame": 1,
		## 武器动作默认按步号分开写；关掉才是「所有步共用角色基线」的旧行为。
		"scope": "step",
		## 第二击（两连击）：从第二击的偏移表点「预览」时直接落到第二击。
		"second": focus_second,
	}

	var vp: Vector2 = get_viewport_rect().size
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)
	_offset_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.62)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	panel.size = Vector2(1120, 840)
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)

	var title := _label("偏移预览：%s" % wd.item_name, 16, C_TEXT)
	title.position = Vector2(18, 14)
	title.size = Vector2(600, 26)
	panel.add_child(title)

	var sub := _label("拖动黄点 / 武器图直接改偏移；Ctrl+S 保存到 .tres", 11, C_MUTED)
	sub.position = Vector2(18, 40)
	sub.size = Vector2(600, 18)
	panel.add_child(sub)

	## 先声明，模式按钮的闭包在上面创建时会捕获它（GDScript 需要先入作用域）。
	var preview: Control = null
	var ui: Dictionary = {"mode_buttons": {}}
	var mode_buttons: Dictionary = {}
	var group := ButtonGroup.new()
	for i: int in range(modes.size()):
		var m: String = modes[i]
		var b := _button(_offset_mode_label(m), false)
		b.toggle_mode = true
		b.button_group = group
		b.button_pressed = (m == mode)
		b.position = Vector2(18 + i * 118, 66)
		b.size = Vector2(110, 30)
		b.pressed.connect(func():
			state["mode"] = m
			state["frame"] = 1
			if m != "weapon":
				state["char_idx"] = wd.get_ready_char_index()
			_offset_preview_refresh(wd, state, preview, ui, true))
		panel.add_child(b)
		mode_buttons[m] = b
	ui["mode_buttons"] = mode_buttons

	preview = OFFSET_PREVIEW.new()
	preview.position = Vector2(18, 108)
	preview.size = Vector2(660, 700)
	preview.set("font", _font)
	panel.add_child(preview)
	preview.connect("offset_edited", func(m: String, c: String, d: int, v: Vector2):
		state["mode"] = m
		state["char_id"] = c
		state["direction"] = d
		_offset_commit(wd, state, v)
		_offset_preview_refresh(wd, state, preview, ui))

	var vb := VBoxContainer.new()
	vb.position = Vector2(700, 108)
	vb.size = Vector2(400, 700)
	vb.add_theme_constant_override("separation", 10)
	panel.add_child(vb)

	var char_opt := _offset_option(
		players.map(func(p: Dictionary): return ["%s (%s)" % [p["name"], p["id"]], p["id"]]),
		_index_of_player(players, cid))
	char_opt.item_selected.connect(func(i: int):
		state["char_id"] = str(char_opt.get_item_metadata(i))
		if str(state["mode"]) != "weapon":
			state["char_idx"] = wd.get_ready_char_index()
			state["frame"] = 1
		_offset_preview_refresh(wd, state, preview, ui, true))
	vb.add_child(_offset_preview_row("角色", char_opt))

	var dir_opt := _offset_option(
		[["下", 0], ["左", 1], ["右", 2], ["上", 3]], int(state["direction"]))
	dir_opt.item_selected.connect(func(i: int):
		state["direction"] = i
		_offset_preview_refresh(wd, state, preview, ui, true))
	vb.add_child(_offset_preview_row("方向", dir_opt))

	var bullets: Array = []
	for i: int in range(wd.bullet_list.size()):
		var bd: BulletData = wd.bullet_list[i]
		var nm: String = bd.resource_path.get_file() if not bd.resource_path.is_empty() else "子弹%d" % (i + 1)
		bullets.append([nm, i])
	var bullet_opt := _offset_option(bullets, int(state["bullet_index"]))
	bullet_opt.item_selected.connect(func(i: int):
		state["bullet_index"] = i
		_offset_preview_refresh(wd, state, preview, ui, true))
	var bullet_row := _offset_preview_row("子弹", bullet_opt)
	vb.add_child(bullet_row)
	ui["bullet_row"] = bullet_row

	## 攻击段：第一击 / 第二击（两连击）。条目在 _offset_preview_refresh 里按当前段的序列重建，
	## 所以这里只建一个空下拉 + 连接信号。
	var step_opt := OptionButton.new()
	step_opt.add_theme_font_override("font", _font)
	step_opt.add_theme_font_size_override("font_size", EDITOR_UI.fs(12))
	step_opt.tooltip_text = "✓ = 这一步已有单独偏移条目（否则回退角色基线）"
	step_opt.item_selected.connect(func(i: int):
		state["step"] = i
		_offset_preview_refresh(wd, state, preview, ui, true))
	ui["step_opt"] = step_opt
	var step_row := _offset_preview_row("攻击步号", step_opt)
	vb.add_child(step_row)
	ui["step_row"] = step_row

	## 第二击开关（2026-10-26）：只在武器动作模式显示；武器没开两连击时置灰并说明去哪开。
	var second_box := HBoxContainer.new()
	second_box.add_theme_constant_override("separation", 8)
	var second_label := _label("第二击素材", 12, C_MUTED)
	second_label.custom_minimum_size = Vector2(92, 0)
	second_box.add_child(second_label)
	var second_check := CheckBox.new()
	second_check.button_pressed = false
	second_check.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	second_check.toggled.connect(func(on: bool):
		state["second"] = on
		state["step"] = 0
		_offset_preview_refresh(wd, state, preview, ui, true))
	second_box.add_child(second_check)
	vb.add_child(second_box)
	ui["second_row"] = second_box
	ui["second_check"] = second_check

	## 「按步号分别设置」：默认开。关掉 = 写回角色基线（所有步共用，旧行为）。
	var scope_box := HBoxContainer.new()
	scope_box.add_theme_constant_override("separation", 8)
	var scope_label := _label("按步号分别设置", 12, C_MUTED)
	scope_label.custom_minimum_size = Vector2(92, 0)
	scope_box.add_child(scope_label)
	var scope_check := CheckBox.new()
	scope_check.button_pressed = true
	scope_check.tooltip_text = "开：每一步各存一条偏移（推荐，前摇/挥动/后摇位置不同）\n" \
		+ "关：只改角色基线 melee_weapon_sprite_offsets（所有步共用）"
	scope_check.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	scope_box.add_child(scope_check)
	vb.add_child(scope_box)
	ui["scope_row"] = scope_box
	scope_check.toggled.connect(func(on: bool):
		state["scope"] = "step" if on else "char"
		_offset_preview_refresh(wd, state, preview, ui, true))

	var drop_step := _button("移除本步条目", false)
	drop_step.tooltip_text = "删掉「角色:步号」这一条，让该步回退到角色基线"
	drop_step.pressed.connect(func():
		if _offset_drop_step(wd, state):
			_toast_show("已移除本步条目，回退到角色基线", C_OK)
		else:
			_toast_show("这一步还没有单独条目", C_MUTED)
		_offset_preview_refresh(wd, state, preview, ui))
	vb.add_child(drop_step)
	ui["drop_step"] = drop_step

	var char_spin := _offset_spin(float(state["char_idx"]), 0, 63)
	char_spin.value_changed.connect(func(v: float):
		state["char_idx"] = int(v)
		_offset_preview_refresh(wd, state, preview, ui))
	var char_row := _offset_preview_row("角色索引", char_spin)
	vb.add_child(char_row)
	ui["char_row"] = char_row

	var frame_spin := _offset_spin(float(state["frame"]), 0, 2)
	frame_spin.value_changed.connect(func(v: float):
		state["frame"] = int(v)
		_offset_preview_refresh(wd, state, preview, ui))
	var frame_row := _offset_preview_row("帧", frame_spin)
	vb.add_child(frame_row)
	ui["frame_row"] = frame_row

	var x_spin := _offset_spin(0.0, -512.0, 512.0)
	var y_spin := _offset_spin(0.0, -512.0, 512.0)
	x_spin.value_changed.connect(func(_v: float):
		_offset_commit(wd, state, Vector2(x_spin.value, y_spin.value))
		_offset_preview_refresh(wd, state, preview, ui))
	y_spin.value_changed.connect(func(_v: float):
		_offset_commit(wd, state, Vector2(x_spin.value, y_spin.value))
		_offset_preview_refresh(wd, state, preview, ui))
	vb.add_child(_offset_preview_row("偏移 X", x_spin))
	vb.add_child(_offset_preview_row("偏移 Y", y_spin))
	ui["x"] = x_spin
	ui["y"] = y_spin

	var zero := _button("归零", false)
	zero.pressed.connect(func():
		_offset_commit(wd, state, Vector2.ZERO)
		_offset_preview_refresh(wd, state, preview, ui))
	vb.add_child(zero)

	var save := _button("保存到 .tres", true)
	save.pressed.connect(func():
		_save_current(false)
		(ui["status"] as Label).text = "已保存到 %s" % _selected_path
		_toast_show("已保存：%s" % _selected_path.get_file(), C_OK))
	vb.add_child(save)

	var status := _label("", 11, C_MUTED)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.custom_minimum_size = Vector2(0, 64)
	vb.add_child(status)
	ui["status"] = status

	var hint := _label(
		"武器动作：每一步各有一条偏移 → 键 `角色:步号`（如 nobita:1），\n"
		+ "　`*:步号` 可让所有角色共用；都没有才回退角色基线。\n"
		+ "　「第二击素材」勾上 = 预览/编辑第二击（melee_weapon_sprite_attack2 + 它自己的步号表）。\n"
		+ "子弹：黄点 = 角色原点 + 方向 × BulletData.spawn_offset + 武器级偏移。\n"
		+ "特效：橙十字 = 可配置偏移；不含 .tscn 内置 position_offset。\n"
		+ "拖动即写入当前层；Ctrl+S 保存到 .tres。",
		11, C_MUTED)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.custom_minimum_size = Vector2(0, 118)
	vb.add_child(hint)

	var close := _button("关闭", false)
	close.position = Vector2(986, 796)
	close.size = Vector2(116, 32)
	close.pressed.connect(func():
		overlay.queue_free()
		_offset_overlay = null)
	panel.add_child(close)

	_offset_preview_refresh(wd, state, preview, ui, true)


# ═══════════════════════════════════════
# 攻击区域预览（近战矩形 / 推击矩形+溅射圈 / 子弹射程）
# ═══════════════════════════════════════
##
## 与「偏移预览」的分工：
##   · 偏移预览 = 点 / 武器图位置（bullet_spawn_offsets、melee_weapon_sprite_offsets…）
##   · 区域预览 = 判定范围本身（melee_range_size、shove_range_size、bullet_range…）
## 区域预览里的矩形**画成轴对齐**，因为运行时就是 `RectangleShape2D` + 零旋转。

func _region_mode_label(mode: String) -> String:
	match mode:
		"shove": return "推击区域"
		"bullet": return "子弹射程"
	return "近战区域"


## 这把武器需要预览哪些区域（按实际会用到判定框的状态给）。
func _region_modes(wd: WeaponData) -> Array[String]:
	var out: Array[String] = []
	if not wd.is_ranged:
		out.append("melee")
	## 射程 / 速度在 BulletData 上（weapon.bullet_list），没有子弹就没有射程可看
	if not wd.bullet_list.is_empty():
		out.append("bullet")
	## 推击任何武器都能用（空手也能推），所以始终可预览
	out.append("shove")
	return out


## 模式 → 字段名。没有的键表示该模式不涉及该项。
## 注意：bullet 模式**不在** WeaponData 上写任何字段（射程/速度属于 BulletData），
## 所以这里只返回空表，面板上对应行全部隐藏。
func _region_props(mode: String) -> Dictionary:
	match mode:
		"shove":
			return {
				"size": "shove_range_size",
				"forward": "shove_range_forward_offset",
				"splash": "shove_splash_radius",
			}
		"bullet":
			return {}
	return {"size": "melee_range_size", "forward": "melee_range_forward_offset"}


func _open_region_preview(focus_mode: String = "") -> void:
	if _region_overlay != null:
		return
	if not (_res is WeaponData):
		_toast_show("区域预览只支持武器资源", C_WARN)
		return
	var wd: WeaponData = _res
	var modes: Array[String] = _region_modes(wd)
	if modes.is_empty():
		_toast_show("这把武器没有可预览的攻击区域", C_WARN)
		return
	var players: Array[Dictionary] = _player_entries()
	var cid: String = "nobita"
	var has_nobita: bool = false
	for p: Dictionary in players:
		if str(p["id"]) == "nobita":
			has_nobita = true
	if not players.is_empty() and not has_nobita:
		cid = str(players[0]["id"])

	var mode: String = focus_mode if modes.has(focus_mode) else modes[0]
	var state: Dictionary = {"mode": mode, "char_id": cid, "direction": 0, "frame": 1,
		"bullet_index": 0}

	var vp: Vector2 = get_viewport_rect().size
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)
	_region_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.62)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	panel.size = Vector2(1120, 840)
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)

	var title := _label("区域预览：%s" % wd.item_name, 16, C_TEXT)
	title.position = Vector2(18, 14)
	title.size = Vector2(700, 26)
	panel.add_child(title)

	var sub := _label("矩形 = 运行时真实判定范围（轴对齐）；拖动矩形改「前伸偏移」，数值在右侧或检查器改",
		11, C_MUTED)
	sub.position = Vector2(18, 40)
	sub.size = Vector2(760, 18)
	panel.add_child(sub)

	var preview: Control = null
	var ui: Dictionary = {"mode_buttons": {}}
	var mode_buttons: Dictionary = {}
	var group := ButtonGroup.new()
	for i: int in range(modes.size()):
		var m: String = modes[i]
		var b := _button(_region_mode_label(m), false)
		b.toggle_mode = true
		b.button_group = group
		b.button_pressed = (m == mode)
		b.position = Vector2(18 + i * 128, 66)
		b.size = Vector2(120, 30)
		b.pressed.connect(func():
			state["mode"] = m
			_region_preview_refresh(wd, state, preview, ui, true))
		panel.add_child(b)
		mode_buttons[m] = b
	ui["mode_buttons"] = mode_buttons

	preview = REGION_PREVIEW.new()
	preview.position = Vector2(18, 108)
	preview.size = Vector2(660, 700)
	preview.set("font", _font)
	panel.add_child(preview)
	preview.connect("forward_edited", func(m: String, v: float):
		state["mode"] = m
		_region_set_forward(m, v)
		_region_preview_refresh(wd, state, preview, ui))

	var vb := VBoxContainer.new()
	vb.position = Vector2(700, 108)
	vb.size = Vector2(400, 700)
	vb.add_theme_constant_override("separation", 10)
	panel.add_child(vb)

	var char_opt := _offset_option(
		players.map(func(p: Dictionary): return ["%s (%s)" % [p["name"], p["id"]], p["id"]]),
		_index_of_player(players, cid))
	char_opt.item_selected.connect(func(i: int):
		state["char_id"] = str(char_opt.get_item_metadata(i))
		_region_preview_refresh(wd, state, preview, ui, true))
	vb.add_child(_offset_preview_row("角色", char_opt))

	var dir_opt := _offset_option([["下", 0], ["左", 1], ["右", 2], ["上", 3]], 0)
	dir_opt.item_selected.connect(func(i: int):
		state["direction"] = i
		_region_preview_refresh(wd, state, preview, ui, true))
	vb.add_child(_offset_preview_row("方向", dir_opt))

	## 判定宽（x，横向） / 高（y，纵深）—— 名称写清楚，避免和"前伸"混淆
	var w_spin := _offset_spin(0.0, 0.0, 512.0)
	var h_spin := _offset_spin(0.0, 0.0, 512.0)
	w_spin.value_changed.connect(func(v: float):
		_region_set_size(str(state["mode"]), v, h_spin.value)
		_region_preview_refresh(wd, state, preview, ui))
	h_spin.value_changed.connect(func(v: float):
		_region_set_size(str(state["mode"]), w_spin.value, v)
		_region_preview_refresh(wd, state, preview, ui))
	var w_row := _offset_preview_row("判定宽 x", w_spin)
	var h_row := _offset_preview_row("纵深高 y", h_spin)
	vb.add_child(w_row)
	vb.add_child(h_row)
	ui["w_row"] = w_row
	ui["h_row"] = h_row
	ui["w"] = w_spin
	ui["h"] = h_spin

	var f_spin := _offset_spin(0.0, 0.0, 512.0)
	f_spin.value_changed.connect(func(v: float):
		_region_set_forward(str(state["mode"]), v)
		_region_preview_refresh(wd, state, preview, ui))
	var f_row := _offset_preview_row("前伸偏移", f_spin)
	vb.add_child(f_row)
	ui["f_row"] = f_row
	ui["f"] = f_spin

	var s_spin := _offset_spin(0.0, 0.0, 512.0)
	s_spin.value_changed.connect(func(v: float):
		_set_prop("shove_splash_radius", v)
		_region_preview_refresh(wd, state, preview, ui))
	var s_row := _offset_preview_row("溅射半径", s_spin)
	vb.add_child(s_row)
	ui["s_row"] = s_row
	ui["s"] = s_spin

	var bullets: Array = []
	for i: int in range(wd.bullet_list.size()):
		var bd: BulletData = wd.bullet_list[i]
		var nm: String = bd.resource_path.get_file() if not bd.resource_path.is_empty() else "子弹%d" % (i + 1)
		bullets.append(["%s（%dpx）" % [nm, roundi(bd.max_range)], i])
	var bullet_opt := _offset_option(bullets, 0)
	bullet_opt.item_selected.connect(func(i: int):
		state["bullet_index"] = i
		_region_preview_refresh(wd, state, preview, ui))
	var bullet_row := _offset_preview_row("子弹", bullet_opt)
	vb.add_child(bullet_row)
	ui["bullet_row"] = bullet_row

	var save := _button("保存到 .tres", true)
	save.pressed.connect(func():
		_save_current(false)
		(ui["status"] as Label).text = "已保存到 %s" % _selected_path
		_toast_show("已保存：%s" % _selected_path.get_file(), C_OK))
	vb.add_child(save)

	var status := _label("", 11, C_MUTED)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.custom_minimum_size = Vector2(0, 80)
	vb.add_child(status)
	ui["status"] = status

	var hint := _label(
		"近战 / 推击：矩形中心 = 角色原点 + 朝向 × 前伸偏移，\n"
		+ "　尺寸是轴对齐宽×高（不随朝向旋转，与运行时代码一致）。\n"
		+ "推击：外圈 = 溅射半径（只卷击退，不造成伤害）。\n"
		+ "子弹：虚线长度 = BulletData.max_range；起点 = spawn_offset。\n"
		+ "　射程/速度在子弹资源里改（本窗口只读，避免误改共用子弹）。\n"
		+ "拖动矩形写回前伸偏移；修改后 Ctrl+S 保存。",
		11, C_MUTED)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.custom_minimum_size = Vector2(0, 140)
	vb.add_child(hint)

	var close := _button("关闭", false)
	close.position = Vector2(986, 796)
	close.size = Vector2(116, 32)
	close.pressed.connect(func():
		overlay.queue_free()
		_region_overlay = null)
	panel.add_child(close)

	_region_preview_refresh(wd, state, preview, ui, true)


func _region_set_size(mode: String, w: float, h: float) -> void:
	var prop: String = str(_region_props(mode).get("size", ""))
	if prop.is_empty():
		return
	_set_prop(prop, Vector2(roundf(w), roundf(h)))


func _region_set_forward(mode: String, value: float) -> void:
	var prop: String = str(_region_props(mode).get("forward", ""))
	if prop.is_empty():
		return
	_set_prop(prop, roundf(value))


func _region_preview_refresh(wd: WeaponData, state: Dictionary, preview: Control,
		ui: Dictionary, reset_drag: bool = false) -> void:
	var mode: String = str(state.get("mode", "melee"))
	var direction: int = clampi(int(state.get("direction", 0)), 0, 3)
	var frame: int = clampi(int(state.get("frame", 1)), 0, 2)
	var bullet_index: int = maxi(0, int(state.get("bullet_index", 0)))
	var cid: String = str(state.get("char_id", ""))
	var cd: CharacterData = _character_by_id(cid)
	preview.call("set_preview", wd, cd, mode, direction, frame, bullet_index)
	if reset_drag:
		preview.call("cancel_drag")

	var props: Dictionary = _region_props(mode)
	var has_size: bool = props.has("size")
	var has_forward: bool = props.has("forward")
	## 每行是否可见（按模式）
	for key: String in ["w_row", "h_row"]:
		if ui.has(key):
			(ui[key] as Control).visible = has_size
	if ui.has("f_row"):
		(ui["f_row"] as Control).visible = has_forward
	if ui.has("s_row"):
		(ui["s_row"] as Control).visible = mode == "shove"
	if ui.has("bullet_row"):
		(ui["bullet_row"] as Control).visible = mode == "bullet"

	## 数值回填（no_signal，避免刷新又触发写入）
	if has_size and ui.has("w") and ui.has("h"):
		var sz: Vector2 = wd.get(str(props["size"])) as Vector2
		(ui["w"] as SpinBox).set_value_no_signal(sz.x)
		(ui["h"] as SpinBox).set_value_no_signal(sz.y)
	if has_forward and ui.has("f"):
		(ui["f"] as SpinBox).set_value_no_signal(float(wd.get(str(props["forward"]))))
	if mode == "shove" and ui.has("s"):
		(ui["s"] as SpinBox).set_value_no_signal(wd.shove_splash_radius)

	for m: String in (ui.get("mode_buttons", {}) as Dictionary).keys():
		(ui["mode_buttons"][m] as Button).button_pressed = (m == mode)

	if ui.has("status"):
		var lines: Array[String] = []
		lines.append("方向：%s" % ["下", "左", "右", "上"][direction])
		if has_size:
			var sz2: Vector2 = wd.get(str(props["size"])) as Vector2
			var fwd: float = float(wd.get(str(props["forward"])))
			lines.append("判定 %d×%d · 前伸 %d" % [roundi(sz2.x), roundi(sz2.y), roundi(fwd)])
			## 最实用的读数：以角色原点为 0，最远打到前方多少、最近从身后多少开始
			lines.append("覆盖范围：前方 %d px ～ 身后 %d px（相对原点）" % [
				roundi(fwd + sz2.y * 0.5), roundi(maxf(0.0, sz2.y * 0.5 - fwd))])
			if mode == "shove":
				lines.append("溅射半径 %d px（击退衰减：中心 100%% → 边缘 50%%）"
					% roundi(wd.shove_splash_radius))
		elif mode == "bullet":
			var bd: BulletData = null
			if not wd.bullet_list.is_empty():
				bd = wd.bullet_list[clampi(bullet_index, 0, wd.bullet_list.size() - 1)]
			if bd == null:
				lines.append("⚠ 没有子弹资源：运行时不会发射")
			else:
				var bname: String = bd.resource_path.get_file() if not bd.resource_path.is_empty() else "（内嵌）"
				lines.append("射程 %d px · 速度 %d px/s · 起点偏移 %d px" % [
					roundi(bd.max_range), roundi(bd.speed), roundi(bd.spawn_offset)])
				lines.append("子弹资源：%s" % bname)
				lines.append("改射程/速度：打开该子弹 .tres（本窗口只读）")
		if _dirty:
			lines.append("● 未保存（Ctrl+S）")
		(ui["status"] as Label).text = "\n".join(lines)


func _index_of_player(players: Array[Dictionary], cid: String) -> int:
	for i: int in range(players.size()):
		if str(players[i]["id"]) == cid:
			return i
	return 0


# ═══════════════════════════════════════
# 工具
# ═══════════════════════════════════════

func _toast_show(text: String, color: Color) -> void:
	_toast.text = text
	_toast.add_theme_color_override("font_color", color)
	_toast.visible = true
	_toast.modulate.a = 1.0
	if _toast_tween != null and _toast_tween.is_valid():
		_toast_tween.kill()
	_toast_tween = create_tween()
	_toast_tween.tween_interval(1.6)
	_toast_tween.tween_property(_toast, "modulate:a", 0.0, 0.4)
	_toast_tween.tween_callback(func(): _toast.visible = false)


func _clear(parent: Node) -> void:
	for c: Node in parent.get_children():
		parent.remove_child(c)
		c.queue_free()


func _type_name(t: int) -> String:
	match t:
		TYPE_BOOL: return "bool"
		TYPE_INT: return "int"
		TYPE_FLOAT: return "float"
		TYPE_STRING: return "String"
		TYPE_VECTOR2: return "Vector2"
		TYPE_COLOR: return "Color"
		TYPE_OBJECT: return "Resource"
		TYPE_ARRAY: return "Array"
		TYPE_DICTIONARY: return "Dictionary"
	return str(t)


func _checker_texture() -> Texture2D:
	var img := Image.create(32, 32, false, Image.FORMAT_RGBA8)
	img.fill(Color("#2a2a2c"))
	for y: int in range(0, 32, 8):
		for x: int in range(0, 32, 8):
			if ((x / 8) + (y / 8)) % 2 == 0:
				img.fill_rect(Rect2i(x, y, 8, 8), Color("#343437"))
	return ImageTexture.create_from_image(img)


func _panel_sb(bg: Color, border: Color, radius: int) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(radius)
	return sb


func _label(text: String, size: int, color: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", _font)
	l.add_theme_font_size_override("font_size", EDITOR_UI.fs(size))
	l.add_theme_color_override("font_color", color)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


func _button(text: String, primary: bool) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_override("font", _font)
	b.add_theme_font_size_override("font_size", EDITOR_UI.fs(13))
	if primary:
		b.add_theme_stylebox_override("normal", _panel_sb(Color("#0e639c"), Color("#1177bb"), 3))
		b.add_theme_stylebox_override("hover", _panel_sb(Color("#1177bb"), Color("#1a8ad4"), 3))
		b.add_theme_stylebox_override("pressed", _panel_sb(Color("#0a4d78"), Color("#1177bb"), 3))
		b.add_theme_stylebox_override("disabled", _panel_sb(Color("#2a2a2c"), Color("#3a3a3a"), 3))
		b.add_theme_color_override("font_color", Color("#ffffff"))
		b.add_theme_color_override("font_disabled_color", Color("#777777"))
	else:
		b.add_theme_stylebox_override("normal", _panel_sb(Color("#333333"), Color("#454545"), 3))
		b.add_theme_stylebox_override("hover", _panel_sb(Color("#3d3d3d"), Color("#505050"), 3))
		b.add_theme_stylebox_override("pressed", _panel_sb(Color("#2a2a2a"), Color("#454545"), 3))
	return b


# ── 搓招连段（WeaponData.showdown / SHOWDOWN_CONFIG）──────────────────────────
## 2026-12-31 用户需求：搓招连段（ショウダウン）节奏要能在物品编辑器里微调，并带预览编辑界面。
## 字段全部来自 SHOWDOWN_CONFIG（前摇 / 后摇 / 单帧时长 / 命中帧 / 半径 / 逐段倍率 / 击退硬直）；
## 整段时长自动计算 = 前摇 + 动作序列步数×单帧时长 + 后摇；前摇不播动作/图集，后摇保持最后一帧。
## 浮层左侧是节奏时间轴 + 双持姿态/斩击图集动画预览（SHOWDOWN_PREVIEW），右侧是字段编辑。
func _showdown_summary_text(cfg: SHOWDOWN_CONFIG) -> String:
	if cfg == null:
		return "（未配置：本武器不能搓招）"
	return "前摇 %d ms · 序列 %d 步×%d ms · 后摇 %d ms（整段 %d ms）· 命中 %d 段 · 半径 %d px" % [
		cfg.startup_msec, cfg.get_sequence_frame_count(), cfg.get_frame_msec(), cfg.recovery_msec,
		cfg.get_full_duration_msec(), cfg.get_hit_count(), roundi(cfg.radius)]


func _build_showdown_row() -> Control:
	var wd: WeaponData = _res as WeaponData
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	var cfg: SHOWDOWN_CONFIG = wd.showdown if wd != null else null
	var summary := _label(_showdown_summary_text(cfg), 11, C_MUTED if cfg == null else C_TEXT)
	summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	summary.clip_text = true
	summary.tooltip_text = "搓招输入：武器连段第 2 段结束前按推击键 → 第 2 段结束时发动本连段"
	box.add_child(summary)
	var edit := _button("编辑 / 节奏预览", false)
	edit.custom_minimum_size = Vector2(128, 26)
	edit.pressed.connect(func(): _open_showdown_editor())
	box.add_child(edit)
	if cfg == null:
		var mk := _button("+ 配置", false)
		mk.custom_minimum_size = Vector2(62, 26)
		mk.tooltip_text = "给本武器加上搓招连段配置（默认值 = 咲夜原版换算）"
		mk.pressed.connect(func():
			wd.showdown = SHOWDOWN_CONFIG.new()
			_dirty = true
			_update_header()
			_rebuild_inspector())
		box.add_child(mk)
	else:
		var clr := _button("清空", false)
		clr.custom_minimum_size = Vector2(46, 26)
		clr.tooltip_text = "清空配置 → 本武器不能搓招"
		clr.pressed.connect(func():
			wd.showdown = null
			_dirty = true
			_update_header()
			_rebuild_inspector())
		box.add_child(clr)
	return box


func _open_showdown_editor() -> void:
	if _showdown_overlay != null or not (_res is WeaponData):
		return
	var wd: WeaponData = _res as WeaponData
	if wd.showdown == null:
		wd.showdown = SHOWDOWN_CONFIG.new()
		_dirty = true
		_update_header()
	var cfg: SHOWDOWN_CONFIG = wd.showdown
	var players: Array[Dictionary] = _player_entries()
	var cid: String = "sakuya"
	if not players.is_empty():
		var has_sakuya: bool = false
		for p: Dictionary in players:
			if str(p["id"]) == "sakuya":
				has_sakuya = true
		if not has_sakuya:
			cid = str(players[0]["id"])
	var char_cd: CharacterData = _character_by_id(cid)
	var state: Dictionary = {"char_id": cid, "direction": 0}

	var vp: Vector2 = get_viewport_rect().size
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)
	_showdown_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.62)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	panel.size = Vector2(1080, minf(820.0, vp.y - 40.0))
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)

	var title := _label("搓招连段（ショウダウン）：%s" % wd.item_name, 16, C_TEXT)
	title.position = Vector2(18, 12)
	title.size = Vector2(700, 24)
	panel.add_child(title)
	var sub := _label("输入：连段第 2 段结束前按推击键 → 第 2 段结束时发动。改右侧数值立即预览；Ctrl+S 保存到 .tres", 11, C_MUTED)
	sub.position = Vector2(18, 36)
	sub.size = Vector2(760, 18)
	panel.add_child(sub)

	var close := _button("关闭", true)
	close.position = Vector2(panel.size.x - 108, 10)
	close.size = Vector2(90, 30)
	close.pressed.connect(func():
		overlay.queue_free()
		_showdown_overlay = null
		_showdown_scroll = null
		_showdown_scroll_keep = -1
		_rebuild_inspector())
	panel.add_child(close)

	## 动作图预览 / 微调：与连段单段同一套浮层（角色动作帧 + 斩击图集 + 按步号拖动偏移）。
	var anim_btn := _button("动作图预览 / 微调", false)
	anim_btn.position = Vector2(panel.size.x - 302, 10)
	anim_btn.size = Vector2(184, 30)
	anim_btn.tooltip_text = "打开动作图预览：角色动作序列帧 + 斩击图集（按方向取行），可拖动修改逐帧偏移"
	anim_btn.pressed.connect(func(): _open_combo_preview(wd.showdown, 0, false))
	panel.add_child(anim_btn)

	## ── 左：节奏/动作预览 ──
	var preview: Control = SHOWDOWN_PREVIEW.new()
	preview.position = Vector2(18, 62)
	preview.size = Vector2(560, 520)
	preview.set("font", _font)
	panel.add_child(preview)
	preview.call("set_data", cfg, char_cd, 0)

	var ui: Dictionary = {}
	## 时间轴拖动条（拖动 = 暂停并跳到该时刻；播放时自动跟随）
	var full_now: int = maxi(1, cfg.get_full_duration_msec())
	var slider := HSlider.new()
	slider.min_value = 0.0
	slider.max_value = float(full_now)
	slider.step = 1.0
	slider.value = 0.0
	slider.position = Vector2(18, 596)
	slider.size = Vector2(560, 22)
	slider.value_changed.connect(func(v: float):
		if preview.get("playing"):
			preview.call("set_playing", false)
			(ui["play_btn"] as Button).text = "▶ 播放"
		preview.call("scrub_to", v)
		(ui["time_label"] as Label).text = "t = %d / %d ms" % [roundi(v), roundi(slider.max_value)])
	panel.add_child(slider)
	ui["slider"] = slider
	preview.connect("time_updated", func(t: float):
		slider.set_value_no_signal(t)
		(ui["time_label"] as Label).text = "t = %d / %d ms" % [roundi(t), roundi(slider.max_value)])

	var play_btn := _button("⏸ 暂停", false)
	play_btn.position = Vector2(18, 624)
	play_btn.size = Vector2(92, 30)
	play_btn.pressed.connect(func():
		var now_playing: bool = not bool(preview.get("playing"))
		preview.call("set_playing", now_playing)
		play_btn.text = "⏸ 暂停" if now_playing else "▶ 播放")
	panel.add_child(play_btn)
	ui["play_btn"] = play_btn

	var restart_btn := _button("⟲ 重播", false)
	restart_btn.position = Vector2(118, 624)
	restart_btn.size = Vector2(92, 30)
	restart_btn.pressed.connect(func():
		preview.call("restart")
		preview.call("set_playing", true)
		play_btn.text = "⏸ 暂停")
	panel.add_child(restart_btn)

	var dir_opt := _offset_option([["下", 0], ["左", 1], ["右", 2], ["上", 3]], 0)
	dir_opt.position = Vector2(230, 624)
	dir_opt.size = Vector2(90, 30)
	dir_opt.item_selected.connect(func(i: int):
		state["direction"] = i
		preview.call("set_direction", i))
	panel.add_child(dir_opt)
	var dir_lbl := _label("方向", 11, C_MUTED)
	dir_lbl.position = Vector2(218, 604)
	panel.add_child(dir_lbl)

	var time_label := _label("", 11, C_MUTED)
	time_label.position = Vector2(334, 632)
	time_label.size = Vector2(248, 18)
	panel.add_child(time_label)
	ui["time_label"] = time_label

	var warn_label := _label("", 11, Color("#e2b93d"))
	warn_label.position = Vector2(18, 664)
	warn_label.size = Vector2(560, 40)
	warn_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(warn_label)
	ui["warn_label"] = warn_label

	## ── 右：字段编辑（按 showdown_config.gd 的 @export_group 分组 + 中文说明）──
	var scroll := ScrollContainer.new()
	scroll.position = Vector2(600, 62)
	scroll.size = Vector2(panel.size.x - 618, panel.size.y - 232)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)
	_showdown_scroll = scroll
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.custom_minimum_size = Vector2(scroll.size.x - 22, 0)
	vb.add_theme_constant_override("separation", 4)
	scroll.add_child(vb)
	ui["fields_vb"] = vb

	var refresh_preview := func():
		var full: int = maxi(1, cfg.get_full_duration_msec())
		slider.max_value = float(full)
		preview.call("set_data", cfg, char_cd, int(state.get("direction", 0)))
		warn_label.text = ""
		## 数组长度不一致 / 命中帧越界：运行期按钳制与末项兜底，这里给个提醒。
		var warns: Array[String] = []
		if not cfg.hit_frames.is_empty() and cfg.hit_frames.size() != cfg.hit_damage_mults.size():
			warns.append("⚠ 命中帧 %d 项与倍率 %d 项不一致：段数按命中帧条数，倍率按顺序取（越界取末项）" % [
				cfg.hit_frames.size(), cfg.hit_damage_mults.size()])
		for hv: Variant in cfg.hit_frames:
			if int(hv) < 0 or int(hv) >= cfg.get_sequence_frame_count():
				warns.append("⚠ 命中帧 %d 超出动作序列步号范围（0~%d），运行期会钳到边界" % [
					int(hv), cfg.get_sequence_frame_count() - 1])
				break
		warn_label.text = "；".join(warns)
		var timing_lbl: Label = ui.get("timing_label")
		if timing_lbl != null:
			var hits_txt: Array[String] = []
			for hi: int in cfg.get_hit_count():
				hits_txt.append("第%d段→步%d(%dms)" % [hi + 1, cfg.get_hit_frame(hi) + 1, cfg.get_hit_time_msec(hi)])
			timing_lbl.text = "整段 %d ms = 前摇 %d + 序列 %d 步×%d ms + 后摇 %d\n命中：%s（%s；总时长自动计算，无需手填）" % [
				cfg.get_full_duration_msec(), cfg.startup_msec, cfg.get_sequence_frame_count(), cfg.get_frame_msec(),
				cfg.recovery_msec, "、".join(hits_txt),
				"命中帧数组" if not cfg.hit_frames.is_empty() else "命中帧留空=自动均分"]

	var infos: Dictionary = {}
	for pp: Dictionary in cfg.get_property_list():
		var usage: int = int(pp.get("usage", 0))
		if usage & PROPERTY_USAGE_EDITOR == 0 or usage & PROPERTY_USAGE_STORAGE == 0:
			continue
		var pname: String = str(pp.get("name", ""))
		if pname in ["script", "resource_local_to_scene", "resource_path", "resource_name"]:
			continue
		infos[pname] = pp
	var parsed: Dictionary = _parse_script_groups("res://script/showdown_config.gd")
	var docs: Dictionary = parsed.get("field_doc", {})
	var groups: Array[Dictionary] = []
	var gidx: Dictionary = {}
	for gname: String in parsed.get("groups", []):
		if not gidx.has(gname):
			gidx[gname] = groups.size()
			groups.append({"name": gname, "fields": []})
	for field: String in parsed.get("order", []):
		var gname2: String = str((parsed.get("field_group", {}) as Dictionary).get(field, "常规"))
		if not gidx.has(gname2):
			gidx[gname2] = groups.size()
			groups.append({"name": gname2, "fields": []})
		(groups[int(gidx[gname2])]["fields"] as Array).append(field)
	var timing_lbl2 := _label("", 11, Color("#9fb58f"))
	timing_lbl2.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	timing_lbl2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_child(timing_lbl2)
	ui["timing_label"] = timing_lbl2

	var seen_fields: Dictionary = {}
	for group: Dictionary in groups:
		var usable: Array[String] = []
		for field: String in (group.get("fields", []) as Array):
			if infos.has(field) and not seen_fields.has(field):
				usable.append(field)
		if usable.is_empty():
			continue
		vb.add_child(_label("▾  %s" % str(group.get("name", "字段")), 12, C_ACCENT))
		for field: String in usable:
			seen_fields[field] = true
			if field == "fx_entries":
				## 多图集轮换列表：专用卡片编辑（图集/帧/时机/偏移/添加/删除/排序）。
				vb.add_child(_build_showdown_fx_cycle_editor(cfg, refresh_preview))
				continue
			if field == "walk_sheets":
				## 多重行走图列表：逐张添加/清空/删除，配合 char_frame_sheets 逐帧选用。
				vb.add_child(_build_showdown_walk_sheets_editor(cfg, refresh_preview))
				continue
			var row := HBoxContainer.new()
			row.add_theme_constant_override("separation", 8)
			vb.add_child(row)
			var name_lbl := _label(field, 11, C_MUTED)
			name_lbl.custom_minimum_size = Vector2(176, 0)
			name_lbl.clip_text = true
			name_lbl.tooltip_text = "%s
类型：%s" % [field, _type_name(int(infos[field].get("type", 0)))]
			row.add_child(name_lbl)
			var ctrl := _combo_field_control(cfg, field, infos[field], refresh_preview)
			ctrl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			row.add_child(ctrl)
			var doc_clean: String = str(docs.get(field, "")).strip_edges()
			if not doc_clean.is_empty():
				var doc_margin := MarginContainer.new()
				doc_margin.add_theme_constant_override("margin_left", 184)
				doc_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				var doc_lbl := _label(doc_clean, 10, Color("#8f8f8f"))
				doc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
				doc_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				doc_margin.add_child(doc_lbl)
				vb.add_child(doc_margin)

	var btn_row := HBoxContainer.new()
	btn_row.position = Vector2(600, panel.size.y - 158)
	btn_row.size = Vector2(panel.size.x - 618, 32)
	btn_row.add_theme_constant_override("separation", 8)
	panel.add_child(btn_row)
	var reset_btn := _button("恢复默认值", false)
	reset_btn.tooltip_text = "恢复为 SHOWDOWN_CONFIG 默认值（前摇 800 / 间隔 220 / 6 段 / 收招 1450）"
	reset_btn.pressed.connect(func():
		var def: SHOWDOWN_CONFIG = SHOWDOWN_CONFIG.new()
		for field2: String in infos.keys():
			cfg.set(field2, def.get(field2))
		_dirty = true
		_update_header()
		_reopen_showdown_editor())
	btn_row.add_child(reset_btn)
	var save_btn := _button("保存到 .tres", true)
	save_btn.pressed.connect(func():
		_save_current(false)
		(ui["status"] as Label).text = "已保存到 %s" % _selected_path
		_toast_show("已保存：%s" % _selected_path.get_file(), C_OK))
	btn_row.add_child(save_btn)

	var status := _label("", 11, C_MUTED)
	status.position = Vector2(600, panel.size.y - 118)
	status.size = Vector2(panel.size.x - 618, 56)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(status)
	ui["status"] = status

	var hint := _label(
		"· 前摇期间不播放动作序列与图集序列（可被受击取消）；动作序列按默认单帧时长播一遍，后摇保持最后一帧。\n"
		+ "· 命中帧数组：每项 = 动作序列步号（0 起），每项触发一段命中；留空 = 按段数均分。点「编辑…」行式编辑（带帧预览）。\n"
		+ "· 整段时长自动计算 = 前摇 + 动作序列步数 × 单帧时长 + 后摇；到整段结束才解除锁定与无敌。\n"
		+ "· 改完点「保存到 .tres」或 Ctrl+S；游戏内立刻生效（无需重开编辑器）。",
		10, C_MUTED)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.custom_minimum_size = Vector2(0, 96)
	vb.add_child(hint)

	refresh_preview.call()
	## 重开（排序/添加/删除/换图）后恢复原来的滚动位置，避免每次跳回顶部。
	var keep_scroll: int = _showdown_scroll_keep
	_showdown_scroll_keep = -1
	if keep_scroll > 0:
		_restore_showdown_scroll(scroll, keep_scroll)


func _restore_showdown_scroll(scroll: ScrollContainer, value: int) -> void:
	## 等两帧让容器布局/滚动条上限算好再定位。
	await get_tree().process_frame
	await get_tree().process_frame
	if is_instance_valid(scroll) and scroll == _showdown_scroll:
		scroll.scroll_vertical = value


# ── 武器攻击动作序列预览 / 编辑（近战第一击 / 第二击 / 远程射击）────────────────
## 用户需求：其他近战武器与远程武器的攻击序列也要能预览和编辑（同连段预览那种可视化微调）。
## 左侧按 weapon.get_attack_walk_texture / melee_attack*_sequence / attack_frame_durations 循环播放，
## 近战可拖武器单体动作图（写 melee_weapon_sprite_*_step_offsets，同「偏移预览」）；
## 右侧可直接改序列（Array[int]）、每帧时长（Array[float]，秒）、攻击行走图（weapon_attack_walk_texture）。
func _attack_mode_label(mode: String) -> String:
	match mode:
		"ranged": return "远程射击"
		"melee2": return "近战第二击"
	return "近战第一击"


func _attack_fields_for_mode(mode: String) -> Dictionary:
	match mode:
		"ranged":
			return {"seq": "attack_char_sequence", "dur": "attack_frame_durations", "label": "远程射击"}
		"melee2":
			return {"seq": "melee_attack2_char_sequence", "dur": "melee_attack2_frame_durations", "label": "近战第二击"}
	return {"seq": "melee_attack_char_sequence", "dur": "melee_attack_frame_durations", "label": "近战第一击"}


func _attack_effective_seq(wd: WeaponData, mode: String) -> Array[int]:
	match mode:
		"ranged":
			return wd.attack_char_sequence.duplicate()
		"melee2":
			return wd.get_melee_attack2_char_sequence().duplicate()
	return wd.get_melee_attack_char_sequence().duplicate()


func _attack_effective_durations(wd: WeaponData, mode: String) -> Array[float]:
	var out: Array[float] = []
	var n: int = _attack_effective_seq(wd, mode).size()
	for i: int in n:
		match mode:
			"ranged":
				out.append(wd.get_attack_frame_duration(i))
			"melee2":
				out.append(wd.get_melee_attack2_frame_duration(i))
			_:
				out.append(wd.get_melee_attack_frame_duration(i))
	return out


func _open_attack_preview() -> void:
	if _attack_overlay != null:
		return
	if not (_res is WeaponData):
		_toast_show("攻击动作预览只支持武器资源", C_WARN)
		return
	var wd: WeaponData = _res as WeaponData
	var players: Array[Dictionary] = _player_entries()
	if players.is_empty():
		_toast_show("没扫描到玩家角色资源", C_ERR)
		return
	var modes: Array[String] = []
	if wd.is_ranged:
		modes.append("ranged")
	else:
		modes.append("melee")
		if wd.has_melee_attack2():
			modes.append("melee2")
	var cid: String = "nobita"
	var has_nobita: bool = false
	for p: Dictionary in players:
		if str(p["id"]) == "nobita":
			has_nobita = true
	if not has_nobita:
		cid = str(players[0]["id"])
	var state: Dictionary = {
		"mode": modes[0],
		"char_id": cid,
		"direction": 0,
		"step": 0,
		"frame": 1,
	}

	var vp: Vector2 = get_viewport_rect().size
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)
	_attack_overlay = overlay

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.62)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.add_child(dim)

	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", _panel_sb(C_PANEL, C_BORDER, 6))
	panel.size = Vector2(1120, 840)
	panel.position = ((vp - panel.size) * 0.5).floor()
	overlay.add_child(panel)

	var title := _label("攻击动作预览 / 编辑：%s" % wd.item_name, 16, C_TEXT)
	title.position = Vector2(18, 14)
	title.size = Vector2(640, 26)
	panel.add_child(title)
	var sub := _label("自动循环播放当前攻击序列；右侧改序列/每帧时长/行走图立即预览；近战可拖武器动作图改偏移；Ctrl+S 保存", 11, C_MUTED)
	sub.position = Vector2(18, 40)
	sub.size = Vector2(760, 18)
	panel.add_child(sub)

	var preview: Control = null
	var ui: Dictionary = {}
	var tabs: Dictionary = {}
	if modes.size() > 1:
		var group := ButtonGroup.new()
		for i: int in range(modes.size()):
			var m: String = modes[i]
			var b := _button(_attack_mode_label(m), false)
			b.toggle_mode = true
			b.button_group = group
			b.button_pressed = (m == modes[0])
			b.position = Vector2(18 + i * 128, 66)
			b.size = Vector2(120, 30)
			panel.add_child(b)
			tabs[m] = b
	ui["tabs"] = tabs

	preview = WEAPON_ATTACK_PREVIEW.new()
	preview.position = Vector2(18, 104)
	preview.size = Vector2(660, 596)
	preview.set("font", _font)
	panel.add_child(preview)

	## 时间轴 / 播放控制
	var slider := HSlider.new()
	slider.min_value = 0.0
	slider.max_value = 1000.0
	slider.step = 1.0
	slider.position = Vector2(18, 708)
	slider.size = Vector2(660, 22)
	slider.value_changed.connect(func(v: float):
		if bool(preview.get("playing")):
			preview.call("set_playing", false)
			(ui["play_btn"] as Button).text = "▶ 播放"
		preview.call("scrub_to", v)
		(ui["time_label"] as Label).text = "步号 %d / %d · t = %d / %d ms" % [
			int(preview.get("step")) + 1, maxi(1, (preview.get("seq") as Array).size()),
			roundi(float(preview.get("time_msec"))), int(preview.call("get_total_msec"))])
	panel.add_child(slider)
	ui["slider"] = slider

	var play_btn := _button("⏸ 暂停", false)
	play_btn.position = Vector2(18, 736)
	play_btn.size = Vector2(92, 30)
	play_btn.pressed.connect(func():
		var on: bool = not bool(preview.get("playing"))
		preview.call("set_playing", on)
		play_btn.text = "⏸ 暂停" if on else "▶ 播放")
	panel.add_child(play_btn)
	ui["play_btn"] = play_btn

	var restart_btn := _button("⟲ 重播", false)
	restart_btn.position = Vector2(118, 736)
	restart_btn.size = Vector2(92, 30)
	restart_btn.pressed.connect(func():
		preview.call("restart")
		preview.call("set_playing", true)
		play_btn.text = "⏸ 暂停")
	panel.add_child(restart_btn)

	var dir_opt := _offset_option([["下", 0], ["左", 1], ["右", 2], ["上", 3]], 0)
	dir_opt.position = Vector2(224, 736)
	dir_opt.size = Vector2(84, 30)
	dir_opt.item_selected.connect(func(i: int):
		state["direction"] = i
		preview.call("set_direction", i))
	panel.add_child(dir_opt)
	var dir_lbl := _label("方向", 11, C_MUTED)
	dir_lbl.position = Vector2(224, 718)
	panel.add_child(dir_lbl)

	var time_label := _label("", 11, C_MUTED)
	time_label.position = Vector2(320, 744)
	time_label.size = Vector2(360, 18)
	panel.add_child(time_label)
	ui["time_label"] = time_label

	preview.connect("step_changed", func(st: int, total: int):
		state["step"] = st
		(ui["time_label"] as Label).text = "步号 %d / %d · t = %d / %d ms" % [
			st + 1, total + 1, roundi(float(preview.get("time_msec"))), int(preview.call("get_total_msec"))])
	## 拖武器动作图 → 写偏移（与「偏移预览」同一套 melee_weapon_sprite_step_offsets）
	preview.connect("weapon_offset_edited", func(m: String, d: int, st: int, v: Vector2):
		var offset_state: Dictionary = {
			"mode": "weapon", "char_id": str(state.get("char_id", "")), "direction": d,
			"step": st, "scope": "step", "second": m == "melee2",
		}
		_offset_commit(wd, offset_state, v)
		(ui["status"] as Label).text = "武器偏移已写入：%s 第%d步 方向%s (%d, %d) · 未保存（Ctrl+S）" % [
			str(state.get("char_id", "")), st + 1, ["下", "左", "右", "上"][clampi(d, 0, 3)],
			roundi(v.x), roundi(v.y)])

	var close := _button("关闭", true)
	close.position = Vector2(986, 796)
	close.size = Vector2(116, 32)
	close.pressed.connect(func():
		overlay.queue_free()
		_attack_overlay = null
		_rebuild_inspector())
	panel.add_child(close)

	## ── 右：序列 / 时长 / 行走图 编辑 ──
	var scroll := ScrollContainer.new()
	scroll.position = Vector2(700, 104)
	scroll.size = Vector2(400, 680)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.custom_minimum_size = Vector2(scroll.size.x - 22, 0)
	vb.add_theme_constant_override("separation", 8)
	scroll.add_child(vb)

	var mode_info := _label("", 12, Color("#9fb58f"))
	mode_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	mode_info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_child(mode_info)
	ui["mode_info"] = mode_info

	## 攻击序列 / 每帧时长：单行输入塞不下长序列 → 摘要 + 「编辑…」行式弹窗（同字典）。
	var seq_sum := _label("", 11, C_MUTED)
	seq_sum.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	seq_sum.clip_text = true
	seq_sum.mouse_filter = Control.MOUSE_FILTER_PASS
	var seq_btn := _button("编辑…", false)
	seq_btn.custom_minimum_size = Vector2(64, 26)
	seq_btn.tooltip_text = "打开行式数组编辑（添加 / 删除 / 调顺序，条目数不设上限）"
	var seq_box := HBoxContainer.new()
	seq_box.add_theme_constant_override("separation", 6)
	seq_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	seq_box.add_child(seq_sum)
	seq_box.add_child(seq_btn)
	vb.add_child(_offset_preview_row("攻击序列", seq_box))
	ui["seq_summary"] = seq_sum
	seq_btn.pressed.connect(func(): _open_attack_array_dialog(wd, state, preview, ui, "seq"))

	var dur_sum := _label("", 11, C_MUTED)
	dur_sum.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	dur_sum.clip_text = true
	dur_sum.mouse_filter = Control.MOUSE_FILTER_PASS
	var dur_btn := _button("编辑…", false)
	dur_btn.custom_minimum_size = Vector2(64, 26)
	dur_btn.tooltip_text = "打开行式数组编辑（添加 / 删除 / 调顺序，条目数不设上限）"
	var dur_box := HBoxContainer.new()
	dur_box.add_theme_constant_override("separation", 6)
	dur_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	dur_box.add_child(dur_sum)
	dur_box.add_child(dur_btn)
	vb.add_child(_offset_preview_row("每帧时长(秒)", dur_box))
	ui["dur_summary"] = dur_sum
	dur_btn.pressed.connect(func(): _open_attack_array_dialog(wd, state, preview, ui, "dur"))

	var wt_row := HBoxContainer.new()
	wt_row.add_theme_constant_override("separation", 4)
	var wt_label := _label("", 11, C_MUTED)
	wt_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wt_label.clip_text = true
	wt_row.add_child(wt_label)
	var wt_pick := _button("选择…", false)
	wt_pick.custom_minimum_size = Vector2(62, 26)
	wt_pick.tooltip_text = "选择武器攻击行走图 weapon_attack_walk_texture（留空 = 攻击时沿用举起武器行走图）"
	wt_pick.pressed.connect(func():
		_open_browser(MODE_TEXTURE, wd.weapon_attack_walk_texture.resource_path if wd.weapon_attack_walk_texture != null else "", func(path: String):
			if path.is_empty():
				return
			if not ResourceLoader.exists(path):
				_toast_show("资源不存在：%s" % path, C_ERR)
				return
			wd.weapon_attack_walk_texture = load(path) as Texture2D
			_dirty = true
			_update_header()
			preview.call("reload_from_weapon")
			_refresh_attack_preview_fields(wd, state, preview, ui)))
	wt_row.add_child(wt_pick)
	var wt_clear := _button("清空", false)
	wt_clear.custom_minimum_size = Vector2(46, 26)
	wt_clear.tooltip_text = "清空 weapon_attack_walk_texture → 攻击时沿用举起武器行走图"
	wt_clear.pressed.connect(func():
		wd.weapon_attack_walk_texture = null
		_dirty = true
		_update_header()
		preview.call("reload_from_weapon")
		_refresh_attack_preview_fields(wd, state, preview, ui))
	wt_row.add_child(wt_clear)
	vb.add_child(_offset_preview_row("攻击行走图", wt_row))
	ui["wt_label"] = wt_label
	ui["wt_clear"] = wt_clear

	var reset_note := _label(
		"· 留空的序列/时长会回退：近战第一击 → attack_*；近战第二击 → 第一击；时长再回退 0.1 秒/帧。\n"
		+ "· 点「编辑…」打开行式数组弹窗（添加 / 删除 / 调顺序 / 逐项改值，条目数不设上限），确定后写入当前武器显式字段。\n"
		+ "· 角色侧若在 CharacterData 配了同名攻击行走图，优先于 weapon_attack_walk_texture。\n"
		+ "· 近战可拖左侧武器动作图改偏移（写 melee_weapon_sprite_step_offsets / 第二击表）。",
		11, C_MUTED)
	reset_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	reset_note.custom_minimum_size = Vector2(0, 110)
	vb.add_child(reset_note)

	var save_btn := _button("保存到 .tres", true)
	save_btn.pressed.connect(func():
		_save_current(false)
		(ui["status"] as Label).text = "已保存到 %s" % _selected_path
		_toast_show("已保存：%s" % _selected_path.get_file(), C_OK))
	vb.add_child(save_btn)

	var status := _label("", 11, C_MUTED)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.custom_minimum_size = Vector2(0, 56)
	vb.add_child(status)
	ui["status"] = status

	## 序列 / 时长改由上面的「编辑…」行式弹窗写回（弹窗确定后刷新预览与摘要）。

	for m: String in modes:
		if not tabs.has(m):
			continue
		(tabs[m] as Button).pressed.connect(func():
			state["mode"] = m
			state["step"] = 0
			preview.call("set_data", wd, _character_by_id(str(state.get("char_id", cid))), m, int(state.get("direction", 0)))
			preview.call("restart")
			_refresh_attack_preview_fields(wd, state, preview, ui))

	preview.call("set_data", wd, _character_by_id(cid), modes[0], 0)
	_refresh_attack_preview_fields(wd, state, preview, ui)


## 刷新攻击动作预览浮层的字段文本/状态（不改武器数据）。
func _refresh_attack_preview_fields(wd: WeaponData, state: Dictionary, preview: Control, ui: Dictionary) -> void:
	var mode: String = str(state.get("mode", "melee"))
	var fields: Dictionary = _attack_fields_for_mode(mode)
	var cid: String = str(state.get("char_id", ""))
	var cd: CharacterData = _character_by_id(cid)
	var seq: Array[int] = _attack_effective_seq(wd, mode)
	var durs: Array[float] = _attack_effective_durations(wd, mode)
	if ui.has("seq_summary"):
		var seq_sl: Label = ui["seq_summary"] as Label
		seq_sl.text = _array_summary_text(seq, false, "空 = 回退默认")
		seq_sl.tooltip_text = _array_full_text(seq, false)
	if ui.has("dur_summary"):
		var dur_sl: Label = ui["dur_summary"] as Label
		dur_sl.text = _array_summary_text(durs, true, "空 = 回退默认")
		dur_sl.tooltip_text = _array_full_text(durs, true)
	if ui.has("mode_info"):
		var seq_explicit: bool = not (wd.get(str(fields["seq"])) as Array).is_empty()
		var dur_explicit: bool = not (wd.get(str(fields["dur"])) as Array).is_empty()
		var total_ms: int = 0
		for d: float in durs:
			total_ms += int(round(d * 1000.0))
		(ui["mode_info"] as Label).text = "%s · %s（%s）\n序列 %d 步 · 共 %d ms\n序列来源：%s  时长来源：%s" % [
			str(fields["label"]), cd.character_name if cd != null else cid, cid,
			seq.size(), total_ms,
			"显式字段 %s" % str(fields["seq"]) if seq_explicit else "回退默认（编辑后写入显式字段）",
			"显式字段 %s" % str(fields["dur"]) if dur_explicit else "回退默认 0.1s/帧"]
	if ui.has("wt_label"):
		var lbl: Label = ui["wt_label"] as Label
		var eff: Texture2D = wd.get_attack_walk_texture(cd)
		var w: Texture2D = wd.weapon_attack_walk_texture
		if eff != null:
			var nm: String = eff.resource_path.get_file() if not eff.resource_path.is_empty() else "（内嵌纹理）"
			var src_note: String = "weapon_attack_walk_texture" if (w != null and eff == w) else "角色侧/武器默认（优先）"
			lbl.text = "%s  [%s]" % [nm, src_note]
			lbl.tooltip_text = eff.resource_path
		else:
			lbl.text = "未设置（攻击时沿用举起武器行走图）"
			lbl.tooltip_text = ""
	if ui.has("wt_clear"):
		(ui["wt_clear"] as Button).disabled = wd.weapon_attack_walk_texture == null
	if ui.has("slider"):
		var total_now: int = maxi(1, int(preview.call("get_total_msec")))
		(ui["slider"] as HSlider).max_value = float(total_now)
		(ui["slider"] as HSlider).set_value_no_signal(float(int(preview.get("time_msec"))))
	if ui.has("time_label"):
		(ui["time_label"] as Label).text = "步号 %d / %d · t = %d / %d ms" % [
			int(preview.get("step")) + 1, maxi(1, seq.size()),
			roundi(float(preview.get("time_msec"))), int(preview.call("get_total_msec"))]


## 攻击序列 / 每帧时长的行式数组弹窗（确定后写回当前模式的显式字段并刷新预览）。
func _open_attack_array_dialog(wd: WeaponData, state: Dictionary, preview: Control,
		ui: Dictionary, kind: String) -> void:
	var mode_now: String = str(state.get("mode", "melee"))
	var fields_now: Dictionary = _attack_fields_for_mode(mode_now)
	var is_dur: bool = kind == "dur"
	var prop_now: String = str(fields_now["dur"] if is_dur else fields_now["seq"])
	var cur_now: Array = _attack_effective_durations(wd, mode_now) if is_dur \
		else _attack_effective_seq(wd, mode_now)
	var on_done := func():
		preview.call("reload_from_weapon")
		_refresh_attack_preview_fields(wd, state, preview, ui)
		if ui.has("status"):
			(ui["status"] as Label).text = ("已写入 %s（%d 帧）· 未保存（Ctrl+S）" if is_dur
				else "已写入 %s（%d 步）· 未保存（Ctrl+S）") % [prop_now, (wd.get(prop_now) as Array).size()]
	_open_array_dialog(prop_now, cur_now, is_dur, wd, on_done, prop_now,
		"每帧时长（秒，正数；每项 = 一步；缺失时回退 0.1 秒/帧）" if is_dur
		else "攻击序列（角色动作 char_idx，0 起；每项 = 一帧/一步）")


# ── 搓招连段：多图集轮换列表编辑（ShowdownConfig.fx_entries）────────────────────
## 用户需求：原作 6 段轮换多套斩击图集（不是只有一张），编辑器要能自由加条目、调时机。
## 列映射等字典改完：重建搓招连段面板（保留滚动位置）。
func _refresh_showdown_cycle_ui() -> void:
	_reopen_showdown_editor()


func _reopen_showdown_editor() -> void:
	_showdown_scroll_keep = 0
	if _showdown_scroll != null and is_instance_valid(_showdown_scroll):
		_showdown_scroll_keep = _showdown_scroll.scroll_vertical
	if _showdown_overlay != null:
		_showdown_overlay.queue_free()
		_showdown_overlay = null
	_showdown_scroll = null
	_open_showdown_editor()


func _showdown_make_spin(minv: float, maxv: float, stepv: float, value: float, on_change: Callable) -> SpinBox:
	var sp := SpinBox.new()
	sp.min_value = minv
	sp.max_value = maxv
	sp.step = stepv
	sp.allow_greater = true
	sp.allow_lesser = true
	sp.add_theme_font_override("font", _font)
	sp.add_theme_font_size_override("font_size", EDITOR_UI.fs(11))
	sp.custom_minimum_size = Vector2(72, 0)
	sp.set_value_no_signal(value)
	sp.value_changed.connect(func(v: float): on_change.call(v))
	return sp


func _showdown_make_line(text: String, placeholder: String, width: float, on_commit: Callable) -> LineEdit:
	var le := LineEdit.new()
	le.text = text
	le.placeholder_text = placeholder
	le.custom_minimum_size = Vector2(width, 0)
	le.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	le.add_theme_font_override("font", _font)
	le.add_theme_font_size_override("font_size", EDITOR_UI.fs(11))
	var last: String = text
	var commit := func():
		if le.text == last:
			return
		last = le.text
		on_commit.call(le.text)
	le.text_submitted.connect(func(_t: String): commit.call())
	le.focus_exited.connect(func(): commit.call())
	return le


func _build_showdown_fx_cycle_editor(cfg: SHOWDOWN_CONFIG, on_change: Callable) -> Control:
	var root := VBoxContainer.new()
	root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_theme_constant_override("separation", 6)
	var hint := _label(
		"按段轮换多套斩击图集（如原作 剣 / 炎剣 / Ｎソード 三套轮流）。\n"
		+ "· 上面 fx_sequence 逐段指定用第几条（0 起，可重复、可跳着用，如 0,0,1,2,1）；留空 = hit_indices / 自动轮流。\n"
		+ "· 条目 hit_indices 仅在 fx_sequence 为空时生效：留空 = 自动轮流；填 0, 2 = 只在第 1、3 段出现。\n"
		+ "· 图集列只按「列映射字典（角色动作步号 → 图集列号）」走：空 = 按步号顺序取列；非空 = 缺键的步不显示。\n"
		+ "· 列表为空 = 回退到上面的单张 fx_sheet 表现。",
		10, C_MUTED)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_child(hint)

	var entries: Array = cfg.fx_entries
	var mark_changed := func():
		cfg.emit_changed()
		_dirty = true
		_update_header()
		on_change.call()

	for idx: int in range(entries.size()):
		var e: Variant = entries[idx]
		if not (e is Resource):
			continue
		var entry: Resource = e as Resource
		var card := VBoxContainer.new()
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		card.add_theme_constant_override("separation", 4)
		card.add_child(_label("── 图集 %d ──" % (idx + 1), 11, C_ACCENT))

		## 行 1：图集选择 / 清空 / 排序 / 删除
		var row1 := HBoxContainer.new()
		row1.add_theme_constant_override("separation", 4)
		var sh_lbl := _label("", 11, C_TEXT)
		sh_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sh_lbl.clip_text = true
		var refresh_sheet_label := func():
			var tex: Texture2D = entry.get("sheet") as Texture2D
			if tex != null:
				sh_lbl.text = tex.resource_path.get_file() if not tex.resource_path.is_empty() else "（内嵌纹理）"
				sh_lbl.tooltip_text = tex.resource_path
			else:
				sh_lbl.text = "（未选图集：用默认单张）"
				sh_lbl.tooltip_text = ""
		refresh_sheet_label.call()
		row1.add_child(sh_lbl)
		var pick := _button("选择…", false)
		pick.custom_minimum_size = Vector2(62, 24)
		pick.tooltip_text = "选择本条的斩击图集（列 = 帧，行 = 方向）"
		var entry_ref: Resource = entry
		pick.pressed.connect(func():
			var cur: Texture2D = entry_ref.get("sheet") as Texture2D
			_open_browser(MODE_TEXTURE, cur.resource_path if cur != null else "", func(path: String):
				if path.is_empty():
					return
				if not ResourceLoader.exists(path):
					_toast_show("资源不存在：%s" % path, C_ERR)
					return
				entry_ref.set("sheet", load(path) as Texture2D)
				refresh_sheet_label.call()
				mark_changed.call()))
		row1.add_child(pick)
		var clr := _button("清空", false)
		clr.custom_minimum_size = Vector2(46, 24)
		clr.pressed.connect(func():
			entry_ref.set("sheet", null)
			refresh_sheet_label.call()
			mark_changed.call())
		row1.add_child(clr)
		var up := _button("↑", false)
		up.custom_minimum_size = Vector2(28, 24)
		up.disabled = idx <= 0
		up.pressed.connect(func():
			var arr: Array = cfg.fx_entries
			var tmp: Variant = arr[idx - 1]
			arr[idx - 1] = arr[idx]
			arr[idx] = tmp
			cfg.set("fx_entries", arr)
			_dirty = true
			_reopen_showdown_editor())
		row1.add_child(up)
		var down := _button("↓", false)
		down.custom_minimum_size = Vector2(28, 24)
		down.disabled = idx >= entries.size() - 1
		down.pressed.connect(func():
			var arr: Array = cfg.fx_entries
			var tmp: Variant = arr[idx + 1]
			arr[idx + 1] = arr[idx]
			arr[idx] = tmp
			cfg.set("fx_entries", arr)
			_dirty = true
			_reopen_showdown_editor())
		row1.add_child(down)
		var del := _button("删除", false)
		del.custom_minimum_size = Vector2(46, 24)
		del.pressed.connect(func():
			var arr: Array = cfg.fx_entries
			arr.remove_at(idx)
			cfg.set("fx_entries", arr)
			_dirty = true
			_reopen_showdown_editor())
		row1.add_child(del)
		card.add_child(row1)

		## 行 2：图集列行 / 适用段
		var row2 := HBoxContainer.new()
		row2.add_theme_constant_override("separation", 4)
		row2.add_child(_label("列", 10, C_MUTED))
		row2.add_child(_showdown_make_spin(1, 16, 1, float(int(entry.get("cols"))), func(v: float):
			entry.set("cols", int(round(v)))
			mark_changed.call()))
		row2.add_child(_label("行", 10, C_MUTED))
		row2.add_child(_showdown_make_spin(1, 8, 1, float(int(entry.get("rows"))), func(v: float):
			entry.set("rows", int(round(v)))
			mark_changed.call()))
		row2.add_child(_label("适用段", 10, C_MUTED))
		var hits_arr: Array = entry.get("hit_indices") as Array if entry.get("hit_indices") is Array else []
		var hits_parts: Array[String] = []
		for hv: Variant in hits_arr:
			hits_parts.append(str(int(hv)))
		row2.add_child(_showdown_make_line(", ".join(hits_parts), "空=自动轮流（0=第1段）", 100.0, func(txt: String):
			var out2: Array[int] = []
			for piece: String in txt.split(","):
				var t: String = piece.strip_edges()
				if t.is_empty():
					continue
				if not t.is_valid_int():
					_toast_show("适用段格式不对：%s（逗号分隔整数）" % t, C_ERR)
					return
				out2.append(int(t))
			entry.set("hit_indices", out2)
			mark_changed.call()))
		card.add_child(row2)

		## 行 3：偏移 X / Y
		var row5 := HBoxContainer.new()
		row5.add_theme_constant_override("separation", 4)
		var off: Vector2 = entry.get("offset") if entry.get("offset") is Vector2 else Vector2.ZERO
		row5.add_child(_label("偏移X", 10, C_MUTED))
		row5.add_child(_showdown_make_spin(-512, 512, 1, off.x, func(v: float):
			var o: Vector2 = entry.get("offset") if entry.get("offset") is Vector2 else Vector2.ZERO
			entry.set("offset", Vector2(v, o.y))
			mark_changed.call()))
		row5.add_child(_label("偏移Y", 10, C_MUTED))
		row5.add_child(_showdown_make_spin(-512, 512, 1, off.y, func(v: float):
			var o: Vector2 = entry.get("offset") if entry.get("offset") is Vector2 else Vector2.ZERO
			entry.set("offset", Vector2(o.x, v))
			mark_changed.call()))
		card.add_child(row5)

		## 行 4：列映射（角色动作步号 → 图集列号；只按这个字典走）
		var row6 := HBoxContainer.new()
		row6.add_theme_constant_override("separation", 4)
		var sc_dict: Dictionary = entry.get("seq_cols") if entry.get("seq_cols") is Dictionary else {}
		var sc_lbl := _label("列映射（动作步→图集列）", 10, C_MUTED)
		sc_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sc_lbl.clip_text = true
		if sc_dict.is_empty():
			sc_lbl.text = "列映射：空（按步号顺序取列：第0步→第0列…）"
		else:
			sc_lbl.text = "列映射：%d 项（跟随角色动作步号，缺键不显示）" % sc_dict.size()
			sc_lbl.tooltip_text = str(sc_dict)
		row6.add_child(sc_lbl)
		var sc_btn := _button("编辑字典…", false)
		sc_btn.custom_minimum_size = Vector2(86, 24)
		sc_btn.tooltip_text = "键 = 角色动作步号（char_sequence 下标），值 = 图集列号；空=按步号顺序；非空时缺键的步不显示这张图集"
		var entry_sc_ref: Resource = entry
		var on_sc_applied := func():
			entry_sc_ref.emit_changed()
			_dirty = true
			_update_header()
			_refresh_showdown_cycle_ui()
		sc_btn.pressed.connect(func():
			var sc_now: Dictionary = {}
			if entry_sc_ref.get("seq_cols") is Dictionary:
				sc_now = entry_sc_ref.get("seq_cols") as Dictionary
			var ti: Dictionary = _dict_type_info("seq_cols", sc_now)
			ti["label"] = "int（图集列号）"
			var fb_sheet: Texture2D = cfg.fx_sheet if cfg.fx_sheet != null else _sakuya_showdown_fx_tex()
			var sc_ctx: Dictionary = _fx_dict_preview_ctx(entry_sc_ref, "seq_cols", fb_sheet)
			_open_generic_dict_dialog("seq_cols", sc_now, ti, entry_sc_ref, on_sc_applied, "角色动作步号 → 图集列号（本图集）", sc_ctx))
		row6.add_child(sc_btn)
		if not sc_dict.is_empty():
			var sc_clr := _button("清空", false)
			sc_clr.custom_minimum_size = Vector2(46, 24)
			sc_clr.tooltip_text = "清空列映射 → 回到按步号顺序取列"
			sc_clr.pressed.connect(func():
				entry_sc_ref.set("seq_cols", {})
				mark_changed.call()
				_reopen_showdown_editor())
			row6.add_child(sc_clr)
		card.add_child(row6)

		root.add_child(card)

	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 6)
	var add_btn := _button("＋ 添加图集条目", false)
	add_btn.tooltip_text = "再加一条轮换图集（默认列行 4×4、列映射空→按步号顺序取列）"
	add_btn.pressed.connect(func():
		var arr2: Array = cfg.fx_entries
		var ne := SHOWDOWN_FX_ENTRY.new()
		arr2.append(ne)
		cfg.set("fx_entries", arr2)
		_dirty = true
		_reopen_showdown_editor())
	actions.add_child(add_btn)
	if not cfg.fx_entries.is_empty():
		var clear_btn := _button("清空轮换", false)
		clear_btn.tooltip_text = "清空轮换列表 → 回退到单张 fx_sheet 表现"
		clear_btn.pressed.connect(func():
			var empty_entries: Array[SHOWDOWN_FX_ENTRY] = []
			cfg.fx_entries = empty_entries
			_dirty = true
			_reopen_showdown_editor())
		actions.add_child(clear_btn)
	root.add_child(actions)
	return root

## 搓招连段多重行走图列表编辑（ShowdownConfig.walk_sheets）。
func _build_showdown_walk_sheets_editor(cfg: SHOWDOWN_CONFIG, on_change: Callable) -> Control:
	var root := VBoxContainer.new()
	root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_theme_constant_override("separation", 4)
	var hint := _label(
		"多张行走图：在 char_frame_sheets 按 char_sequence 的帧下标逐帧选第几张（0 起，可重复，如 0,0,1,0,2）；留空=全用第 0 张；列表空=walk_texture/角色默认。",
		10, C_MUTED)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_child(hint)

	for idx: int in range(cfg.walk_sheets.size()):
		var tex: Texture2D = cfg.walk_sheets[idx]
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 4)
		var lbl := _label("%d：%s" % [idx, tex.resource_path.get_file() if tex != null and not tex.resource_path.is_empty() else ("（未设置）" if tex == null else "（内嵌纹理）")], 11, C_TEXT)
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.clip_text = true
		lbl.tooltip_text = tex.resource_path if tex != null else ""
		row.add_child(lbl)
		var at: int = idx
		var pick := _button("选择…", false)
		pick.custom_minimum_size = Vector2(62, 24)
		var on_walk_pick := func(path: String):
			if path.is_empty() or at >= cfg.walk_sheets.size():
				return
			if not ResourceLoader.exists(path):
				_toast_show("资源不存在：%s" % path, C_ERR)
				return
			cfg.walk_sheets[at] = load(path) as Texture2D
			_dirty = true
			_update_header()
			_reopen_showdown_editor()
		pick.pressed.connect(func():
			var cur: Texture2D = cfg.walk_sheets[at] if at < cfg.walk_sheets.size() else null
			_open_browser(MODE_TEXTURE, cur.resource_path if cur != null else "", on_walk_pick))
		row.add_child(pick)
		var clr := _button("清空", false)
		clr.custom_minimum_size = Vector2(46, 24)
		clr.pressed.connect(func():
			if at < cfg.walk_sheets.size():
				cfg.walk_sheets[at] = null
				_dirty = true
				_update_header()
				_reopen_showdown_editor())
		row.add_child(clr)
		var up := _button("↑", false)
		up.custom_minimum_size = Vector2(28, 24)
		up.disabled = idx <= 0
		up.pressed.connect(func():
			var tmp: Texture2D = cfg.walk_sheets[at - 1]
			cfg.walk_sheets[at - 1] = cfg.walk_sheets[at]
			cfg.walk_sheets[at] = tmp
			_dirty = true
			_reopen_showdown_editor())
		row.add_child(up)
		var down := _button("↓", false)
		down.custom_minimum_size = Vector2(28, 24)
		down.disabled = idx >= cfg.walk_sheets.size() - 1
		down.pressed.connect(func():
			var tmp: Texture2D = cfg.walk_sheets[at + 1]
			cfg.walk_sheets[at + 1] = cfg.walk_sheets[at]
			cfg.walk_sheets[at] = tmp
			_dirty = true
			_reopen_showdown_editor())
		row.add_child(down)
		var del := _button("删除", false)
		del.custom_minimum_size = Vector2(46, 24)
		del.pressed.connect(func():
			if at < cfg.walk_sheets.size():
				cfg.walk_sheets.remove_at(at)
				_dirty = true
				_reopen_showdown_editor())
		row.add_child(del)
		root.add_child(row)

	var add_row := HBoxContainer.new()
	add_row.add_theme_constant_override("separation", 6)
	var add_btn := _button("＋ 添加行走图", false)
	add_btn.tooltip_text = "再加一张角色行走图（在 char_frame_sheets 里用下标选用）"
	add_btn.pressed.connect(func():
		cfg.walk_sheets.append(null)
		_dirty = true
		_reopen_showdown_editor())
	add_row.add_child(add_btn)
	if not cfg.walk_sheets.is_empty():
		var clear_all := _button("清空全部", false)
		clear_all.pressed.connect(func():
			var empty_walk: Array[Texture2D] = []
			cfg.walk_sheets = empty_walk
			_dirty = true
			_reopen_showdown_editor())
		add_row.add_child(clear_all)
	root.add_child(add_row)
	return root
