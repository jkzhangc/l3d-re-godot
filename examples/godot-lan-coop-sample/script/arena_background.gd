extends Node2D

## 纯代码场地背景（零美术依赖）。
## 做出网格是为了让"位置同步"肉眼可判断：位移是否线性、有没有回弹，看格子最清楚。

const ARENA := Rect2(-740.0, -400.0, 1480.0, 800.0)
const GRID_STEP := 80.0


func _ready() -> void:
	queue_redraw()


func _draw() -> void:
	draw_rect(ARENA, Color(0.09, 0.10, 0.12, 1.0))
	var line_color := Color(0.18, 0.20, 0.24, 1.0)
	var x := ARENA.position.x
	while x <= ARENA.end.x:
		draw_line(Vector2(x, ARENA.position.y), Vector2(x, ARENA.end.y), line_color, 1.0)
		x += GRID_STEP
	var y := ARENA.position.y
	while y <= ARENA.end.y:
		draw_line(Vector2(ARENA.position.x, y), Vector2(ARENA.end.x, y), line_color, 1.0)
		y += GRID_STEP
	draw_rect(ARENA, Color(0.32, 0.36, 0.42, 1.0), false, 3.0)
