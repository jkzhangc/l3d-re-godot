class_name ItemToast extends CanvasLayer

## ── 架构定位 ──
## 系统：拾取提示 UI ｜ 层：UI（CanvasLayer，layer 94）
## 联机：纯本地表现；由 KeyItemPickup 在拾取成功时调用
## 职责：屏幕上方居中显示「获得 铜锣烧 ×1」这类关键道具提示，淡入 → 停留 → 淡出。
## 用法：
##   var toast := ITEM_TOAST.instantiate()
##   add_child(toast)
##   toast.show_item("获得关键道具：铜锣烧 ×1")

const C_TEXT := Color("#f4ecd8")
const C_ACCENT := Color("#ffd75e")

@onready var _root: Control = $Root
@onready var _label: Label = $Root/Panel/Label

var _tween: Tween = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_root.visible = false
	_label.add_theme_color_override("font_color", C_TEXT)
	_label.add_theme_font_size_override("font_size", 20)
	var g: Node = get_node_or_null("/root/Global")
	if g != null:
		if g.has_method("apply_hint_font"):
			g.call("apply_hint_font", _label, 20)
		if g.has_method("apply_text_shadow"):
			g.call("apply_text_shadow", _label)


func show_item(text: String, hold_seconds: float = 1.8) -> void:
	_label.text = text
	_root.visible = true
	_root.modulate.a = 0.0
	if _tween != null and _tween.is_valid():
		_tween.kill()
	_tween = create_tween()
	_tween.tween_property(_root, "modulate:a", 1.0, 0.15)
	_tween.tween_interval(maxf(0.1, hold_seconds))
	_tween.tween_property(_root, "modulate:a", 0.0, 0.35)
	_tween.finished.connect(func():
		if _root != null:
			_root.visible = false
		## 一次性提示：显示完自行释放，避免每次拾取都留一个隐藏 CanvasLayer。
		queue_free())
