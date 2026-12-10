extends VBoxContainer

## 图块调色板面板（全战役并集目录）
## ── 架构定位 ──
## 系统：创作工坊 / UI ｜ 层：面板（Control）
## 职责：按来源/分类/搜索筛选目录图块，分页渲染缩略图（32px 源区），输出选中 tile_id+revision。
## 依赖：tile_catalog.gd（只读目录）、Global（字体/主题，可缺省）。
## 约束：
##   - 不实例化全部 6900+ 图块：筛选后分页渲染（PAGE_SIZE），纹理按路径缓存、失败不重试。
##   - 选中即语义 tile_id + revision，不用 palette 下标；翻转/转置由地图文档记录，不在面板里改。
##   - 面板不写地图像素；只发信号，保存与文档构造由编辑器负责。
## 调用方：
##   const PALETTE_PANEL = preload("res://script/creator/tile_palette_panel.gd")
##   var panel: Control = PALETTE_PANEL.new()
##   panel.tile_selected.connect(func(tile_id, revision): ...)
##   panel.setup()
##   panel.set_search("屋顶")

const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")

signal tile_selected(tile_id: String, revision: int)

const PAGE_SIZE := 96
const THUMB_SIZE := 40

var _search_edit: LineEdit = null
var _category_option: OptionButton = null
var _solid_check: CheckBox = null
var _grid: GridContainer = null
var _status: Label = null
var _more_button: Button = null

var _all: Array = []
var _filtered: Array = []
var _categories: Array[String] = ["全部分类"]
var _buttons: Array = []
var _shown: int = 0
var _selected_tile_id: String = ""
var _selected_revision: int = 0


## 构建面板并加载目录；可重复调用（幂等）。
func setup() -> void:
	if _grid != null:
		return
	custom_minimum_size = Vector2(280, 360)
	add_theme_constant_override("separation", 6)

	_search_edit = LineEdit.new()
	_search_edit.placeholder_text = "搜索名称 / tile_id / 标签"
	_search_edit.clear_button_enabled = true
	_search_edit.text_changed.connect(_on_search_changed)
	add_child(_search_edit)

	var filters := HBoxContainer.new()
	filters.add_theme_constant_override("separation", 6)
	add_child(filters)
	_category_option = OptionButton.new()
	_category_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_category_option.item_selected.connect(_on_category_selected)
	filters.add_child(_category_option)
	_solid_check = CheckBox.new()
	_solid_check.text = "只挡人"
	_solid_check.toggled.connect(_on_solid_toggled)
	filters.add_child(_solid_check)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)
	_grid = GridContainer.new()
	_grid.columns = 6
	_grid.add_theme_constant_override("h_separation", 4)
	_grid.add_theme_constant_override("v_separation", 4)
	scroll.add_child(_grid)

	_more_button = Button.new()
	_more_button.text = "显示更多"
	_more_button.visible = false
	_more_button.pressed.connect(_on_more_pressed)
	add_child(_more_button)

	_status = Label.new()
	_status.text = "目录未加载"
	add_child(_status)

	load_catalog()


## 读目录并建立分类；已有目录缓存时直接复用。
func load_catalog() -> void:
	_all = TILE_CATALOG.all_tiles().duplicate()
	if _all.is_empty():
		TILE_CATALOG.load_catalog()
		_all = TILE_CATALOG.all_tiles().duplicate()
	_categories = ["全部分类"]
	var seen: Dictionary = {"全部分类": true}
	for entry: Variant in _all:
		var hint: String = str(((entry as Dictionary).get("display", {}) as Dictionary).get("category_hint", ""))
		if hint.is_empty() or seen.has(hint):
			continue
		seen[hint] = true
		_categories.append(hint)
	_categories.sort()
	if _category_option != null:
		_category_option.clear()
		for name: String in _categories:
			_category_option.add_item(name)
		_category_option.select(0)
	refresh()


func set_search(text: String) -> void:
	if _search_edit == null:
		return
	_search_edit.text = text
	refresh()


func set_category(name: String) -> void:
	var index: int = _categories.find(name)
	if index < 0 or _category_option == null:
		return
	_category_option.select(index)
	refresh()


func set_solid_only(enabled: bool) -> void:
	if _solid_check == null:
		return
	_solid_check.button_pressed = enabled
	refresh()


func selected_tile() -> Dictionary:
	if _selected_tile_id.is_empty():
		return {}
	return TILE_CATALOG.get_tile(_selected_tile_id).duplicate(true)


func visible_tiles() -> Array:
	return _filtered.duplicate()


func rendered_count() -> int:
	return _shown


## 应用到筛选条件（搜索 + 分类 + 只挡人）并重置分页。
func refresh() -> void:
	var text: String = _search_edit.text.strip_edges().to_lower() if _search_edit != null else ""
	var category: String = ""
	if _category_option != null and _category_option.selected > 0:
		category = _categories[_category_option.selected]
	var solid_only: bool = _solid_check != null and _solid_check.button_pressed
	_filtered = []
	for entry: Variant in _all:
		var tile: Dictionary = entry
		if solid_only and not bool((tile.get("flags", {}) as Dictionary).get("solid", false)):
			continue
		if not category.is_empty():
			var hint: String = str((tile.get("display", {}) as Dictionary).get("category_hint", ""))
			if hint != category:
				continue
		if not text.is_empty() and not _matches(tile, text):
			continue
		_filtered.append(tile)
	_clear_grid()
	_shown = 0
	_render_page()


func _matches(tile: Dictionary, text: String) -> bool:
	if str(tile.get("tile_id", "")).to_lower().contains(text):
		return true
	var display: Dictionary = tile.get("display", {})
	if str(display.get("name", "")).to_lower().contains(text):
		return true
	for tag: Variant in display.get("tags", []):
		if str(tag).to_lower().contains(text):
			return true
	for alias: Variant in tile.get("aliases", []):
		if str(alias).to_lower().contains(text):
			return true
	return false


func _render_page() -> void:
	if _grid == null:
		return
	var limit: int = mini(_filtered.size(), _shown + PAGE_SIZE)
	for index: int in range(_shown, limit):
		_grid.add_child(_make_tile_button(_filtered[index], index))
	_shown = limit
	if _more_button != null:
		_more_button.visible = _shown < _filtered.size()
	_update_status()


func _make_tile_button(tile: Dictionary, index: int) -> Button:
	var button := Button.new()
	button.custom_minimum_size = Vector2(THUMB_SIZE, THUMB_SIZE)
	button.toggle_mode = true
	button.button_pressed = str(tile.get("tile_id", "")) == _selected_tile_id
	button.tooltip_text = _tooltip(tile)
	button.focus_mode = Control.FOCUS_NONE
	var texture: Texture2D = _thumbnail(tile)
	if texture != null:
		button.icon = texture
		button.expand_icon = true
	## 全透明图块（碰撞/占位用）本来就没有像素：给个「空」字标记，免得看起来像加载失败。
	if TILE_CATALOG.tile_is_blank(tile):
		button.text = "空"
		button.add_theme_font_size_override("font_size", 12)
		button.add_theme_color_override("font_color", Color(0.7, 0.7, 0.75))
	button.pressed.connect(_on_tile_pressed.bind(index))
	button.set_meta("tile_index", index)
	_buttons.append(button)
	return button


func _tooltip(tile: Dictionary) -> String:
	var flags: Dictionary = tile.get("flags", {})
	var parts: Array[String] = []
	parts.append(str((tile.get("display", {}) as Dictionary).get("name", tile.get("tile_id", ""))))
	parts.append("id: %s · rev %d" % [str(tile.get("tile_id", "")), int(tile.get("revision", 0))])
	if bool(flags.get("solid", false)):
		parts.append("挡人")
	if bool(flags.get("bullet_block", false)):
		parts.append("挡弹")
	if bool(flags.get("occlude", false)):
		parts.append("遮光")
	if bool(flags.get("water", false)):
		parts.append("水面")
	if bool(flags.get("animated", false)):
		parts.append("动画")
	if TILE_CATALOG.tile_is_blank(tile):
		parts.append("空白（全透明，画上去不可见）")
	var maps: Array = tile.get("maps", [])
	if not maps.is_empty():
		parts.append("来源地图：%s" % ", ".join(maps.slice(0, 3)))
	return "\n".join(parts)


## 缩略图统一走目录层的解析入口：内嵌纹理图块的 display.texture_path 是伪路径
## （`res://tres/x.tres::ImageTexture_yyy`），ResourceLoader.exists() 恒为假，
## 直接 load 会让大约 45% 的按钮空白。区域也由 TileSet 源给出，不再假设 atlas*32。
func _thumbnail(tile: Dictionary) -> Texture2D:
	return TILE_CATALOG.thumbnail_texture(tile)


func _on_tile_pressed(index: int) -> void:
	if index < 0 or index >= _filtered.size():
		return
	var tile: Dictionary = _filtered[index]
	_selected_tile_id = str(tile.get("tile_id", ""))
	_selected_revision = int(tile.get("revision", 0))
	for button_value: Variant in _buttons:
		var button: Button = button_value
		if not is_instance_valid(button):
			continue
		var tile_index: int = int(button.get_meta("tile_index", -1))
		button.set_pressed_no_signal(tile_index == index)
	_update_status()
	tile_selected.emit(_selected_tile_id, _selected_revision)


func _on_search_changed(_text: String) -> void:
	refresh()


func _on_category_selected(_index: int) -> void:
	refresh()


func _on_solid_toggled(_pressed: bool) -> void:
	refresh()


func _on_more_pressed() -> void:
	_render_page()


func _update_status() -> void:
	if _status == null:
		return
	_status.text = "共 %d 项 · 已显示 %d%s" % [
		_filtered.size(), _shown,
		"" if _selected_tile_id.is_empty() else " · 选中 %s" % _selected_tile_id,
	]


func _clear_grid() -> void:
	_buttons.clear()
	if _grid == null:
		return
	for child: Node in _grid.get_children():
		_grid.remove_child(child)
		child.queue_free()
