extends RefCounted
## ── 架构定位 ──
## 工具：独立开发工具（物品 / 动画 / 剧情编辑器与资源浏览器）共用的界面缩放与字体。
## 联机：不涉及。
## 职责：统一按 1280×720 设计稿排版，再等比放大到项目 1728×972 画布，保证在
##       默认窗口下控件与字号不缩水；文字统一用系统 UI 字体，避免和像素字体混用失真。
## 用法：编辑器 `_ready` 里 `theme = EDITOR_UI.make_theme()` 后 `EDITOR_UI.fit(self)`；
##       视口尺寸变化时再次 `fit()`（容器布局会自动跟着根节点尺寸更新）。

const DESIGN_SIZE := Vector2(1280, 720)
## 字体整体放大倍数：设计稿 12~13px 的小字再经 ×1.35 放大到 1728×972 后仍偏小，
## 统一乘 1.3 后正文约 21~23 逻辑像素，与游戏内 24px 像素字体观感接近。
const FONT_SCALE := 1.3

const SYSTEM_FONT_NAMES: Array[String] = [
	"Microsoft YaHei UI", "Microsoft YaHei", "Segoe UI", "Noto Sans CJK SC", "sans-serif",
]

static var _system_font: SystemFont = null


static func system_font() -> SystemFont:
	if _system_font == null:
		_system_font = SystemFont.new()
		_system_font.font_names = PackedStringArray(SYSTEM_FONT_NAMES)
		_system_font.font_weight = 400
	return _system_font


## 把设计稿字号换算为放大后的字号（四舍五入到整数像素，避免字体渲染发虚）。
static func fs(base_size: int) -> int:
	return int(round(float(base_size) * FONT_SCALE))


static func make_theme(default_size: int = 16) -> Theme:
	var th := Theme.new()
	th.default_font = system_font()
	th.default_font_size = fs(default_size)
	return th


## 把根节点固定成 1280×720 设计尺寸，并等比缩放、居中到当前视口。
## 子节点全部用设计坐标（`size` 即 1280×720）；鼠标事件由引擎按变换换算。
static func fit(root: Control) -> void:
	if root == null:
		return
	var vp: Vector2 = root.get_viewport_rect().size
	if vp.x <= 0.0 or vp.y <= 0.0:
		return
	var s: float = minf(vp.x / DESIGN_SIZE.x, vp.y / DESIGN_SIZE.y)
	root.anchor_left = 0.0
	root.anchor_top = 0.0
	root.anchor_right = 0.0
	root.anchor_bottom = 0.0
	root.custom_minimum_size = Vector2.ZERO
	root.size = DESIGN_SIZE
	root.scale = Vector2(s, s)
	root.position = ((vp - DESIGN_SIZE * s) * 0.5).floor()
