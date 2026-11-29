extends CanvasLayer

## 游戏内诊断 HUD。
##
## 这些数字不是"调试残留"，而是**联机排障的第一现场**：
##   · RTT      高 → 网络问题
##   · 快照字节  接近 1200 → 快顶到 ENet MTU，该拆包了
##   · 纠偏距离  持续很大 → 预测和权威在打架（多半是两端速度/边界规则不一致）
##   · 输入年龄  Host 侧看远端输入是否还新鲜（>200ms 会被强制清零）

var game: Node = null
var _label: Label = null


func _ready() -> void:
	layer = 10
	var panel := PanelContainer.new()
	panel.position = Vector2(14, 12)
	panel.custom_minimum_size = Vector2(430, 0)
	add_child(panel)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 12)
	margin.add_theme_constant_override("margin_right", 12)
	margin.add_theme_constant_override("margin_top", 8)
	margin.add_theme_constant_override("margin_bottom", 8)
	panel.add_child(margin)
	_label = Label.new()
	_label.add_theme_font_size_override("font_size", 12)
	_label.add_theme_color_override("font_color", Color(0.86, 0.90, 0.94))
	margin.add_child(_label)

	var hint := Label.new()
	hint.text = "WASD 移动　鼠标左键 开火　Esc 返回大厅"
	hint.add_theme_font_size_override("font_size", 12)
	hint.add_theme_color_override("font_color", Color(0.55, 0.60, 0.68))
	hint.position = Vector2(14, 118)
	add_child(hint)


func _process(_delta: float) -> void:
	if game == null or not is_instance_valid(game):
		_label.text = "等待世界初始化…"
		return
	var lines: PackedStringArray = []
	var is_host: bool = bool(game.get("net").is_host) if game.get("net") != null else false
	lines.append("角色：%s" % ("房主（Host，唯一模拟端）" if is_host else "客户端（预测 + 插值）"))
	var rtt: int = int(game.get("net").rtt_smooth_ms) if game.get("net") != null else -1
	lines.append("RTT：%s" % ("—" if rtt < 0 else "%d ms" % rtt))
	lines.append("玩家热包：%d B / %d 行（敌人按条分片，避免超过 ENet MTU）" % [
		int(game.get("diag_snapshot_bytes")), int(game.get("diag_snapshot_rows"))])
	lines.append("玩家 %d　敌人 %d" % [
		int(game.get("_players").size()), int(game.get("_enemies").size())])
	if not is_host:
		lines.append("本地预测纠偏：%.1f px（死区 = 速度 × RTT，不要纠到 0）" % float(game.get("diag_correction_px")))
	_label.text = "\n".join(lines)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		if game != null and game.get("net") != null:
			game.get("net").leave()
		get_tree().change_scene_to_file("res://scene/lobby.tscn")
