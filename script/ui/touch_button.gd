extends Button

## ── 架构定位 ──
## 系统：触摸操作 ｜ 层：表现（Control）
## 联机：不涉及 —— 只把触摸转成既有 InputMap 动作，动作本身的权威判定完全不变
## 职责：**一个触摸按钮 = 一个 InputMap 动作的按下/松开来源**。
## 依赖：`Global.dispatch_virtual_action()`（改动作状态 + 补发 InputEventAction，唯一入口）

## 该按钮映射到的 InputMap 动作名（在编辑器里逐个节点设置）。
## 可用值见 project.godot 的 [input] 段：确定键 / 装填键 / SA键 / 推击键 / 功能键 /
## 治疗品键 / 辅助品键 / 投掷物键 / 主武器键 / 副武器键 / 菜单键 / 取消键 /
## 丢弃武器键 / 切换角色键 / 举起放下武器键 / 行走键 …
@export var action: StringName = &"确定键"

## 松手时是否立即松开该动作。持枪/行走类需要"按住持续"，保持 true 即可；
## 单次触发的动作（如丢弃武器）也无需改 —— 松开本来就该结束。
@export var release_on_up: bool = true

## ── 可见性规则（2026-09-29）──
## 前端菜单（标题 / 角色选择 / 难度 / 章节选择 / 结算页）是 RM2K3 光标式，只认
## `确定键` / `上` / `下` / `取消键`。菜单里显示整套战斗按钮会盖住菜单 →
## 只让「确定 / 取消」留下。由 TouchControls 按当前场景自动调用 set_menu_mode()。
##
## 三种常用组合：
##   ① 两模式都要（攻击=确定、取消、摇杆）→ `show_in_menu = true`
##   ② **只在菜单里**（如「开始游戏」）      → `show_in_menu = true` + `hide_in_gameplay = true`
##   ③ 只在关卡里（装填 / 物品 / 切人…）    → 两个都用默认 false
@export var show_in_menu: bool = false
## 关卡模式下隐藏（配合 `show_in_menu` 得到「只在菜单里出现」的按钮）。
@export var hide_in_gameplay: bool = false
## 菜单模式下替换的文字（留空 = 不改）。例：攻击键（=确定键）在菜单里显示「确定」。
@export var menu_text: String = ""
## 菜单模式下**只在这些场景**显示（按场景脚本文件名匹配，**不含**扩展名）。
## 留空 = 所有菜单场景都显示。例：「开始游戏」只在角色选择界面有意义 →
## `["character_select_menu"]`（全项目只有它读 `开始游戏键`，其余菜单显示它纯属干扰）。
@export var menu_scene_filter: PackedStringArray = PackedStringArray()

## ── 是否允许在「按键布局」里隐藏本按钮（2026-11-29）──
## ★映射 `确定键` / `取消键` 的按钮必须保持 false：手机端标题画面与所有 RM2K3 光标式菜单
## **只认这两个动作 + 摇杆**，把它们隐藏掉 = 玩家无法进入设置、也无法把自己点回来
##（2026-11-29 玩家反馈「第二次进游戏确定键消失」实际就是被点成隐藏并落了盘）。
@export var hideable: bool = true

## ★多点触控（2026-09-29 手机实测「按住摇杆时其他按钮全失灵」）：
## Godot 的 `Input.emulate_mouse_from_touch` **只把第一个触点模拟成鼠标事件**，
## 而 `Button` 的按下完全依赖鼠标事件 → 第一根手指占着摇杆时，第二根手指按攻击键
## 什么都收不到。所以触摸按钮改为**自己处理 `InputEventScreenTouch`**，各按钮按触点
## index 独立跟踪，与摇杆互不干扰。（桌面端鼠标点击照常处理，调试不受影响。）
var _touch_index: int = -2   ## 本按钮当前负责的触点；-2 = 空闲
var _mouse_held: bool = false
var _held: bool = false
var _base_text: String = ""
var _global: Node = null
## 布局编辑模式（2026-09-30）：为 true 时不派发动作，拖动交给 TouchControls 统一处理。
var _layout_edit: bool = false
var _edit_outline: Panel = null
var _edit_outline_sb: StyleBoxFlat = null
## 「模式显隐」：由 set_menu_mode 按菜单/关卡算出的**逻辑**可见性。
var _mode_visible: bool = true
## 「玩家隐藏」：在「按键布局」里点一下隐藏（2026-09-30）。最终 visible = 两者相与。
var _custom_hidden: bool = false
## 编辑模式下本按钮当前是否处于"已隐藏"（红描边 + 半透明），与"可拖"的黄框区分。
var _edit_hidden: bool = false


func _ready() -> void:
	_base_text = text
	focus_mode = Control.FOCUS_NONE
	_global = get_node_or_null("/root/Global")
	## ⚠ 刻意**不接** `button_down`/`button_up`：那两个信号来自鼠标模拟，只有第一个
	## 触点会触发（见上）。改由 `_input()` 自己按触点 index 处理。
	## ⚠ `_input` 在 GUI 之前收到事件，所以 Button 自己那套鼠标处理不会把它吃掉。


## ★临时诊断（2026-09-30）：手机上「触摸位置与按钮对不上」还没定位，先打日志取真实数值。
## 只打前 DIAG_LIMIT 次，避免刷屏；定位完就删。
const DIAG_LIMIT: int = 40
static var _diag_count: int = 0


func _diag(msg: String) -> void:
	if _diag_count >= DIAG_LIMIT:
		return
	_diag_count += 1
	print("[触摸诊断 %d] %s" % [_diag_count, msg])


func _input(event: InputEvent) -> void:
	## ★布局编辑模式（2026-09-30）：不派发任何动作 —— 否则拖动按钮时会顺带开枪/扔雷。
	if _layout_edit or not is_visible_in_tree() or action == &"":
		return
	if event is InputEventScreenTouch:
		var t: InputEventScreenTouch = event
		if t.pressed:
			var r: Rect2 = get_global_rect()
			_diag("按下 act=%s idx=%d pos=%s | rect=%s hit=%s | vp_rect=%s final=%s" % [
				action, t.index, t.position, r, r.has_point(t.position),
				get_viewport().get_visible_rect(), get_viewport().get_final_transform()])
			if _touch_index == -2 and r.has_point(t.position):
				_touch_index = t.index
				_on_down()
		elif t.index == _touch_index:
			_on_up()
	elif event is InputEventScreenDrag:
		## 手指滑出按钮范围 → 松开。多点触控下 Button 的 `mouse_exited` 兜底不可靠，
		## 少了这一步会出现"动作一直按着"（角色一直走 / 一直开枪）。
		var d: InputEventScreenDrag = event
		if d.index == _touch_index and not get_global_rect().has_point(d.position):
			_on_up()
	elif event is InputEventMouseButton:
		## 鼠标事件 Godot 已经变换过了 → 直接用 `mb.position`（不要重复变换）。
		var mb: InputEventMouseButton = event
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		if mb.pressed:
			if not _mouse_held and get_global_rect().has_point(mb.position):
				_mouse_held = true
				_on_down()
		elif _mouse_held:
			_mouse_held = false
			_on_up()


## ★一律走 Global.dispatch_virtual_action()（2026-09-29 手机实测）：
## `Input.action_press()` **只改状态、不派发事件** → 只认 `_input` 的菜单收不到 → 按了没反应。
func _forward(act: StringName, pressed: bool) -> void:
	if _global != null and _global.has_method("dispatch_virtual_action"):
		_global.call("dispatch_virtual_action", act, pressed)
	else:
		push_warning("[TouchButton] 找不到 /root/Global，虚拟按键未派发（act=%s）" % act)


## 由 TouchControls 调用：按模式（+ 当前菜单场景）决定显隐，并可选替换文字。
## `scene_key` = 当前场景脚本的文件名（不含扩展名），供 `menu_scene_filter` 过滤。
func set_menu_mode(menu_mode: bool, scene_key: String = "") -> void:
	if menu_mode:
		_mode_visible = show_in_menu and (menu_scene_filter.is_empty() or menu_scene_filter.has(scene_key))
	else:
		_mode_visible = not hide_in_gameplay
	_apply_visibility()
	text = menu_text if (menu_mode and not menu_text.is_empty()) else _base_text


## 最终显隐 = 「模式显隐」∧「未被玩家隐藏」（2026-09-30 新增隐藏功能）。
## ★不可见时必须先松开：按钮隐藏后收不到 button_up → 动作会永远保持按下
##（角色一直走 / 一直开枪）。切场景那一帧正好会走到这里。
func _apply_visibility() -> void:
	visible = _mode_visible and not _custom_hidden
	if not visible:
		_on_up()


## 由 TouchControls 应用玩家的隐藏设置（隐藏 = 不显示、不吃触摸；动作映射本身不变）。
## ★`hideable = false` 的按钮忽略隐藏请求（含旧配置里残留的隐藏项）—— 见上方说明。
func set_custom_hidden(on: bool) -> void:
	var want: bool = on and hideable
	if _custom_hidden == want:
		return
	_custom_hidden = want
	_apply_visibility()


## 供 TouchControls 查询：本按钮能否被玩家隐藏。
func can_hide() -> bool:
	return hideable


## 编辑模式下标记「本按钮当前是隐藏的」：红描边 + 半透明，与"可拖"的黄框区分开。
func set_edit_hidden(hidden: bool) -> void:
	_edit_hidden = hidden
	modulate = Color(1, 1, 1, 0.4) if hidden else Color.WHITE
	if _edit_outline_sb != null:
		var c: Color = Color(1.0, 0.35, 0.3, 0.95) if hidden else Color(1.0, 0.9, 0.3, 0.95)
		_edit_outline_sb.border_color = c
		_edit_outline_sb.bg_color = Color(c.r, c.g, c.b, 0.10)


## ── 布局编辑模式（2026-09-30 用户需求：手机端可自由拖动按键位置）──
## 进入后按钮**不再派发动作**（否则拖动按钮 = 顺带开枪/扔雷），只保留"能被拖"这一件事；
## 加一圈黄描边给出「这个可以拖」的视觉暗示。
## ⚠ 进入时先 `_on_up()`：手指可能正按着某个键，不松开会让动作卡住。
func set_layout_edit(on: bool) -> void:
	if _layout_edit == on:
		return
	_layout_edit = on
	if on:
		_on_up()
	else:
		## 退出编辑：清掉「已隐藏」的半透明与红框，回到正常外观。
		_edit_hidden = false
		modulate = Color.WHITE
	_apply_edit_outline(on)


## 描边用**子节点**（Panel）：它是按钮的孩子 → 拖动时自动跟随，不必手动同步坐标。
func _apply_edit_outline(on: bool) -> void:
	if on:
		if _edit_outline == null or not is_instance_valid(_edit_outline):
			var p := Panel.new()
			p.name = "LayoutEditOutline"
			var sb := StyleBoxFlat.new()
			sb.bg_color = Color(1.0, 0.9, 0.3, 0.10)
			sb.border_color = Color(1.0, 0.9, 0.3, 0.95)
			sb.set_border_width_all(2)
			sb.set_corner_radius_all(6)
			p.add_theme_stylebox_override("panel", sb)
			p.mouse_filter = Control.MOUSE_FILTER_IGNORE
			p.set_anchors_preset(Control.PRESET_FULL_RECT)
			add_child(p)
			_edit_outline = p
			_edit_outline_sb = sb   ## 留着，供 set_edit_hidden() 改描边颜色（隐藏=红，可拖=黄）
		_edit_outline.visible = true
	elif _edit_outline != null and is_instance_valid(_edit_outline):
		_edit_outline.visible = false


func _on_down() -> void:
	if action == &"" or _held:
		return
	_held = true
	_forward(action, true)


func _on_up() -> void:
	_touch_index = -2
	_mouse_held = false
	if action == &"" or not _held:
		return
	_held = false
	if release_on_up:
		_forward(action, false)


## 节点被移除 / 换场景时兜底松开 —— 否则动作会一直保持按下状态。
func _exit_tree() -> void:
	if _held:
		_held = false
		if action != &"":
			_forward(action, false)


## 手机切后台/系统弹窗可能吞掉touch-up，清除持续输入与触点归属。
func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_APPLICATION_PAUSED \
			or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		_on_up()
	elif what == NOTIFICATION_VISIBILITY_CHANGED and is_inside_tree() and not is_visible_in_tree():
		_on_up()
