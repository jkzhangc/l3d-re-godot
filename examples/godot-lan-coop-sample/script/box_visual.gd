extends Node2D

## 通用方块占位美术（敌人 / 子弹共用）。
## 用最少的代码把"实体存在"这件事画出来，让注意力留在网络逻辑上。

var size := Vector2(12, 12)
var fill_color := Color(0.8, 0.8, 0.8)


func _ready() -> void:
	queue_redraw()


func _draw() -> void:
	var rect := Rect2(-size * 0.5, size)
	draw_rect(rect, fill_color)
	draw_rect(rect, fill_color.darkened(0.45), false, 1.5)
