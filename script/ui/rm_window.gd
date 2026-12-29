extends RefCounted

const BG_PATH := "res://art/System/Window background color.png"
const FRAME_PATH := "res://art/System/Window frame.png"
const SHEET := preload("res://art/System/RMVA Window.png")
const GROUP := &"rm_skin_windows"
const STATE := &"_rm_window_state"
## 节点带此 meta 时不套 RM 窗口皮肤（例如 HUD 左上角倒计时只要数字，不要背板窗口）。
const NO_SKIN := &"rm_no_skin"

## Panel 与旧式 WindowBg 共用同一绘制路径。仅 B 使用重复采样。
class WindowBox extends StyleBox:
	var base: Texture2D
	var pattern: Texture2D
	var frame: StyleBoxTexture

	func _draw(canvas: RID, rect: Rect2) -> void:
		var inner := rect.grow(-2)
		if inner.has_area():
			base.draw_rect(canvas, inner, false, Color(0.55, 0.55, 0.55, 0.78))
			pattern.draw_rect(canvas, inner, true, Color(1, 1, 1, 0.78))
		if frame:
			frame.draw(canvas, rect)

var enabled := true
var _background := WindowBox.new()
var _frame := StyleBoxTexture.new()
var _cursor := AtlasTexture.new()

func _init() -> void:
	var sheet := SHEET.get_image()
	# 从图集独立取出 B，确保平铺周期为 64，避免采到其他分区。
	_background.base = ImageTexture.create_from_image(sheet.get_region(Rect2i(0, 0, 64, 64)))
	_background.pattern = ImageTexture.create_from_image(sheet.get_region(Rect2i(0, 64, 64, 64)))
	var border := sheet.get_region(Rect2i(64, 0, 64, 64))
	border.fill_rect(Rect2i(16, 16, 32, 32), Color.TRANSPARENT)
	_frame.texture = ImageTexture.create_from_image(border)
	_frame.draw_center = false
	for side in 4:
		_frame.set_texture_margin(side, 16)
	_cursor.atlas = SHEET
	_cursor.region = Rect2(64, 64, 32, 32)
	_cursor.filter_clip = true

func _remember(node: Control, original: Resource) -> void:
	var state := {"original": original}
	if node is NinePatchRect:
		state.margins = [node.patch_margin_left, node.patch_margin_top, node.patch_margin_right, node.patch_margin_bottom]
		state.center = node.draw_center
	node.set_meta(STATE, state)
	node.add_to_group(GROUP)

func cursor(node: NinePatchRect, original: Texture2D) -> Texture2D:
	if not node.has_meta(STATE):
		_remember(node, original)
	node.get_meta(STATE).original = original
	_update(node)
	return node.texture

func inspect(id: int) -> void:
	var node := instance_from_id(id) as Control
	if not is_instance_valid(node) or not node.is_inside_tree():
		return
	if bool(node.get_meta(NO_SKIN, false)):
		return
	if not node.has_meta(STATE):
		if node is PanelContainer or node is Panel:
			var original := node.get_theme_stylebox("panel")
			_remember(node, original if node.has_theme_stylebox_override("panel") else null)
			var box := WindowBox.new()
			box.base = _background.base
			box.pattern = _background.pattern
			box.frame = _frame
			for side in 4:
				box.set_content_margin(side, original.get_content_margin(side))
			node.get_meta(STATE).box = box
		elif node is TextureRect and node.texture != null and node.texture.resource_path == BG_PATH:
			_remember(node, node.texture)
			node.draw.connect(_draw_background.bind(node))
		elif node is NinePatchRect and node.texture != null and node.texture.resource_path == FRAME_PATH:
			_remember(node, node.texture)
		else:
			return
	_update(node)

func _draw_background(node: TextureRect) -> void:
	if enabled:
		_background.draw(node.get_canvas_item(), Rect2(Vector2.ZERO, node.size))

func _update(node: Control) -> void:
	var state: Dictionary = node.get_meta(STATE)
	if node is PanelContainer or node is Panel:
		if enabled or state.original != null:
			node.add_theme_stylebox_override("panel", state.box if enabled else state.original)
		else:
			node.remove_theme_stylebox_override("panel")
	elif node is TextureRect:
		node.texture = null if enabled else state.original
		node.queue_redraw()
	elif node is NinePatchRect:
		var is_frame: bool = state.original.resource_path == FRAME_PATH
		var margin := 16 if is_frame else 2
		node.texture = (_frame.texture if is_frame else _cursor) if enabled else state.original
		node.draw_center = not is_frame if enabled else state.center
		for side in 4:
			node.set_patch_margin(side, margin if enabled else state.margins[side])

func refresh(tree: SceneTree, active: bool) -> void:
	enabled = active
	for node in tree.get_nodes_in_group(GROUP):
		_update(node)

func apply(panel: Control) -> void:
	if panel is Panel or panel is PanelContainer:
		inspect(panel.get_instance_id())
	elif panel != null and not panel.has_node("RmWindowBg"):
		var bg := TextureRect.new()
		bg.name = "RmWindowBg"
		bg.texture = load(BG_PATH)
		var frame := NinePatchRect.new()
		frame.name = "RmWindowFrame"
		frame.texture = load(FRAME_PATH)
		for side in 4:
			frame.set_patch_margin(side, 20)
		for layer in [bg, frame]:
			layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
			panel.add_child(layer)
			layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
