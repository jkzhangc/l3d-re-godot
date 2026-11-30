extends Control

## 联机画外队友方位：只读取已同步的实体，不发送额外网络消息或接管输入。
## 与 CombatHud 同生命周期；世界位置按真实 canvas 变换到本控件，兼容相机/缩放/震动。
const FONT_SIZE: int = 12
const EDGE_INSET: float = 24.0
## 底部保留延迟/状态文字区，避免下方箭头压住已有HUD。
const BOTTOM_INSET: float = 56.0
const TAG_SIZE := Vector2(32, 20)
const COLORS: Array[Color] = [Color("65baff"), Color("8fdf96"), Color("ffd963"), Color("f58bda")]
var _markers: Array[Dictionary] = []


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


func _process(_delta: float) -> void:
	refresh_markers()


func refresh_markers() -> void:
	_markers.clear()
	if not is_visible_in_tree() or not Players.is_online_session() or size.x <= 0 or size.y <= 0:
		queue_redraw()
		return
	var local: Node2D = Players.get_local_entity()
	if not is_instance_valid(local) or not local.is_inside_tree():
		queue_redraw()
		return
	var viewport_to_hud: Transform2D = get_global_transform_with_canvas().affine_inverse()
	var bounds := Rect2(Vector2.ZERO, size)
	var my_peer: int = Net.get_my_peer_id()
	for seat: int in range(Players.seat_count()):
		var state: PlayerState = Players.get_seat(seat)
		if state == null or (state.owner_peer_id > 0 and state.owner_peer_id == my_peer):
			continue
		var actor: Node2D = Players.get_entity_for_seat(seat)
		if not is_instance_valid(actor) or actor == local or not actor.is_inside_tree() or not actor.is_visible_in_tree():
			continue
		# 注册表可能短暂保留上一地图实体；不同世界/viewport不应显示假箭头。
		if actor.get_viewport() != local.get_viewport() or actor.get_world_2d() != local.get_world_2d():
			continue
		var screen_pos: Vector2 = viewport_to_hud * actor.get_global_transform_with_canvas().origin
		if bounds.has_point(screen_pos):
			continue
		var marker: Dictionary = make_marker(screen_pos, bounds, seat)
		if not marker.is_empty():
			_markers.append(marker)
	_separate_markers(bounds)
	queue_redraw()


## 纯几何入口，便于回归不同宽高比、斜向、屏幕边界与同边多人重叠。
static func make_marker(target: Vector2, bounds: Rect2, seat: int) -> Dictionary:
	if bounds.has_point(target) or bounds.size.x <= EDGE_INSET * 2 or bounds.size.y <= BOTTOM_INSET * 2:
		return {}
	var center: Vector2 = bounds.get_center()
	var delta: Vector2 = target - center
	var half: Vector2 = bounds.size * 0.5 - Vector2.ONE * EDGE_INSET
	var tx: float = half.x / absf(delta.x) if absf(delta.x) > 0.001 else INF
	var vertical_limit: float = half.y if delta.y < 0 else bounds.size.y * 0.5 - BOTTOM_INSET
	var ty: float = vertical_limit / absf(delta.y) if absf(delta.y) > 0.001 else INF
	var tip: Vector2 = center + delta * minf(tx, ty)
	var edge: int = (0 if delta.x < 0 else 1) if tx < ty else (2 if delta.y < 0 else 3)
	var marker: Dictionary = {"seat": seat, "text": "%dP" % (seat + 1), "target": target,
		"tip": tip.round(), "direction": delta.normalized(), "edge": edge, "color": COLORS[seat % COLORS.size()]}
	_update_tag(marker, bounds)
	return marker


static func _update_tag(marker: Dictionary, bounds: Rect2) -> void:
	var tip: Vector2 = marker["tip"]
	var direction: Vector2 = (marker["target"] as Vector2) - tip
	marker["direction"] = direction.normalized()
	var origin: Vector2 = tip - direction.normalized() * 39.0 - TAG_SIZE * 0.5
	origin.x = clampf(origin.x, bounds.position.x + 4, bounds.end.x - TAG_SIZE.x - 4)
	origin.y = clampf(origin.y, bounds.position.y + 4, bounds.end.y - TAG_SIZE.y - 4)
	marker["tag"] = Rect2(origin.round(), TAG_SIZE)


func _separate_markers(bounds: Rect2) -> void:
	var occupied: Array[Rect2] = []
	for marker: Dictionary in _markers:
		var initial: Vector2 = marker["tip"]
		var edge: int = marker["edge"]
		# 同一方向最多三位队友；沿所在屏幕边缘错开，不让编号重叠。
		for attempt: int in range(17):
			var offset: float = ceilf(float(attempt) * 0.5) * 40.0 * (1.0 if attempt % 2 == 1 else -1.0)
			var tip: Vector2 = initial
			if edge < 2:
				tip.y = clampf(initial.y + offset, bounds.position.y + EDGE_INSET, bounds.end.y - BOTTOM_INSET)
			else:
				tip.x = clampf(initial.x + offset, bounds.position.x + EDGE_INSET, bounds.end.x - EDGE_INSET)
			marker["tip"] = tip.round()
			_update_tag(marker, bounds)
			var tag: Rect2 = marker["tag"]
			var area: Rect2 = tag.merge(Rect2(tip - Vector2(13, 13), Vector2(26, 26))).grow(4)
			var overlaps: bool = false
			for prior: Rect2 in occupied:
				if area.intersects(prior):
					overlaps = true
					break
			if not overlaps or attempt == 16:
				occupied.append(area)
				break


func _draw() -> void:
	if _markers.is_empty():
		return
	var font: Font = Global.get_ui_font()
	for marker: Dictionary in _markers:
		var tip: Vector2 = marker["tip"]
		var direction: Vector2 = marker["direction"]
		var color: Color = marker["color"]
		var points := PackedVector2Array()
		for p: Vector2 in [Vector2.ZERO, Vector2(-12, -9), Vector2(-10, -3), Vector2(-22, -3), Vector2(-22, 3), Vector2(-10, 3), Vector2(-12, 9)]:
			points.append((tip + p.rotated(direction.angle())).round())
		draw_colored_polygon(points, color)
		points.append(points[0])
		draw_polyline(points, Color("10151f"), 3.0, false)
		var tag: Rect2 = marker["tag"]
		draw_rect(tag, Color(0.04, 0.06, 0.10, 0.92))
		draw_rect(tag, color, false, 1.0)
		if font != null:
			var text: String = marker["text"]
			var width: float = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE).x
			var baseline := Vector2(tag.get_center().x - width * 0.5,
				tag.get_center().y + (font.get_ascent(FONT_SIZE) - font.get_descent(FONT_SIZE)) * 0.5).round()
			draw_string(font, baseline, text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE, color)
