extends CanvasLayer

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：触摸操作 ｜ 层：表现（CanvasLayer）
## 联机：不涉及（动作由既有 InputMap 承载，权威判定不变）
## 职责：手机端触摸操作层：把屏幕触摸转成既有 InputMap 动作（移动 / 攻击 / 装填 / 物品 / 系统）。
## 依赖：Global.is_mobile_platform()、Global.debug_enabled
##
## 【为什么是一个独立场景】用户要求"触摸按钮做成一个场景，每个按钮是独立节点，方便调整"：
## 全部按钮都在 `scene/ui/touch_controls.tscn` 里，位置 / 尺寸 / 贴图 / 映射动作
## 都能在编辑器里直接改，改完不必动任何脚本。
##
## 【挂载点改了（2026-09-29）】原先挂在每张地图的 `GameInit` 上 → 标题画面（= 主场景）与
## 角色选择 / 难度 / 章节选择这些**非地图场景**根本没有触摸层；而它们全是 RM2K3 光标式
##（Button 数 = 0，只认 `确定键`/`上`/`下`/`取消键`，且这些动作只绑键盘）
## → **手机上卡死在标题画面**。现在由 `Global._setup_touch_controls()` 全局创建一次，
## 本脚本按当前场景自动切「菜单模式 / 关卡模式」。

## 桌面端也显示（调布局用）。导出包（release）里 `debug_enabled` 恒 false，故不会误开。
@export var force_show_on_desktop: bool = false

## 关卡模式层级：在游戏 HUD 之上、黑幕(90)/结算页(100) 之下。
@export var control_layer: int = 80
## 菜单模式层级：**必须高于结算页**（章节总结 / 终章 ED 在 `layer = 100`）。
## ★2026-09-29 手机实测：章节总结页把触摸层整个盖住 → 手机上「按钮消失、确定键也按不了」，
## ED 流程卡死。菜单模式下抬到 110 让触摸层压在结算页之上。
@export var menu_layer: int = 110

## 判定「关卡场景」的标志节点名：每张地图都有 1 个 `GameInit`；其余（标题 / 菜单 /
## 联机大厅 / 结算页）都算菜单。
@export var gameplay_marker: String = "GameInit"

## 当前是否菜单模式（调试与用例读取）。
var _menu_mode: bool = false
var _last_scene: Node = null

## ── 触摸布局（手机端自由拖动按键 / 摇杆位置）2026-09-30 用户需求 ──
## ★基线用 **offset**（相对锚点）而不是 position：offset 在窗口尺寸变化时天然适配，
##   而 `position = anchor×父尺寸 + offset` 会随父尺寸漂移 → 换分辨率后自定义偏移就跑偏。
## `_layout_bases`：元素名 → 基线 offset（tscn 原始值，**只在首帧采一次**）。
var _layout_bases: Dictionary = {}
var _layout_ready: bool = false
var _layout_cache: Array[Control] = []
## 编辑模式：拖动 + 工具条；为 true 时所有元素强制显示、不派发动作、层级钉在 menu_layer。
var _layout_edit: bool = false
var _drag_name: String = ""
var _drag_touch: int = -2
var _drag_start_offset: Vector2 = Vector2.ZERO
var _drag_start_touch: Vector2 = Vector2.ZERO
## 本次触摸是否已越过 `DRAG_THRESHOLD` —— 没越过就在松手时当成"点一下"（切换隐藏）。
var _drag_moved: bool = false
## 工具条提示文案（编辑模式的默认说明）。被拒绝隐藏时临时替换成原因，1.6s 后自动复原。
const EDIT_TIP_DEFAULT: String = "拖动移动 · 点一下隐藏 / 显示"
var _edit_tip: Label = null
## 提示文案的恢复时刻（毫秒，`Time.get_ticks_msec()`）；0 = 当前是默认文案。
var _tip_restore_at_ms: int = 0
var _edit_bar: Control = null
var _edit_buttons: Array[Dictionary] = []
## 上一次见到的画布尺寸（用于检测转屏 / 分辨率变化后重算自定义偏移）。
var _last_canvas: Vector2 = Vector2.ZERO

## 布局编辑结束（保存 / 恢复默认后）—— 设置页据此刷新「默认 / 自定义」显示。
signal layout_edit_finished(saved: bool)


func _ready() -> void:
	## ★暂停时也必须能操作（2026-09-29 用户实测「手机暂停画面里摇杆与按钮都动不了」）：
	## 触摸按钮改走 `_input()` 之后，整层一旦被 `paused` 停掉就收不到任何事件 ——
	## 而暂停菜单恰恰**只能靠虚拟按键**操作，等于功能死锁。触摸层整层设为 ALWAYS。
	process_mode = Node.PROCESS_MODE_ALWAYS
	layer = control_layer
	var g: Node = get_node_or_null("/root/Global")
	var mobile: bool = false
	if g != null and g.has_method("is_mobile_platform"):
		mobile = bool(g.call("is_mobile_platform"))
	var debug_on: bool = g != null and bool(g.get("debug_enabled"))
	visible = mobile or (force_show_on_desktop and debug_on)
	_apply_mode()
	print("[TouchControls] 移动平台=%s 调试=%s → 触摸层 visible=%s（%d 个按钮节点，菜单模式=%s）" % [
		mobile, debug_on, visible, _count_buttons(), _menu_mode])


## 场景切换时重新判定模式。每帧只做一次引用比较，开销可忽略。
##（Global 是 autoload，创建本层时主场景可能还没挂上 → 必须靠这里补一次判定。）
## 层级复查间隔（秒）。递归查找 CanvasLayer 不能每帧做，0.25s 对"菜单开关"这种
## 人眼可感知的事件足够快。
const LAYER_CHECK_INTERVAL: float = 0.25
var _layer_check_accum: float = 0.0

## 「拖动」判定阈值（px）：手指位移超过它算**拖动**（改位置），没超过算**点一下**
##（切换该元素的隐藏 / 显示）。两者共用一次按下，靠阈值区分，不用额外按钮。
const DRAG_THRESHOLD: float = 12.0


var _hidden_for_ui := false
var _selecting_team := false

func supports_layout_edit() -> bool:
	return visible or _hidden_for_ui


func _process(delta: float) -> void:
	if self == Global.touch_controls() and supports_layout_edit():
		var direct := Global.preferences.direct_touch and get_tree().has_group(&"direct_touch_ui") and not _layout_edit
		if direct != _hidden_for_ui:
			_hidden_for_ui = direct
			visible = not direct
	## 首帧采集布局基线（此时 tscn 的锚点布局已生效）。
	## ⚠ 必须赶在**任何偏移被应用之前**采 —— 否则基线会带上旧偏移，自定义值越拖越远。
	if not _layout_ready:
		_capture_layout_bases()
		apply_saved_layout()
		apply_saved_hidden()
	## 画布尺寸变了（转屏 / 分辨率变化 / 窗口拉伸）→ 自定义偏移要按**新尺寸**重算。
	## ⚠ 基线（offset）不用重采：offset 是相对锚点的，锚点会自己适配父尺寸。
	var now_canvas: Vector2 = _canvas_size()
	if now_canvas != _last_canvas:
		_last_canvas = now_canvas
		apply_saved_layout()
	var cs: Node = MAP_SCENE_QUERY.get_map_root(get_tree()) if get_tree() != null else null
	if cs != _last_scene:
		_apply_mode()
	if _layout_edit:
		## 编辑模式：层级钉在 menu_layer，保证工具条压在菜单窗口之上。
		if layer != menu_layer:
			layer = menu_layer
		_tick_edit_tip()
		return
	## ★关卡里暂停菜单 / 安全屋台词窗口的开关**不会**改变 `current_scene`，
	## 所以层级不能只在 `_apply_mode` 里算 —— 这里定期对一次（见 `_effective_layer`）。
	## ⚠ 该查找是**递归**的（菜单可能挂在地图场景内部），不能每帧做 → 降频到 0.25s。
	_layer_check_accum += delta
	if _layer_check_accum >= LAYER_CHECK_INTERVAL:
		_layer_check_accum = 0.0
		## ★自愈：叠加层可能走非正常途径消失（直接 free / 换场景强杀）而来不及 pop ——
		## 这里复查一次"模式是否仍然成立"，不指望调用方一定记得成对调用。
		if _compute_menu_mode() != _menu_mode:
			_apply_mode()
			return
		var want_layer: int = _effective_layer()
		if layer != want_layer:
			layer = want_layer
	## ★屏幕诊断已撤（2026-09-30 定位完成）：
	## 根因是「运行时改 `content_scale_size` 让输入坐标系与画布脱节」，已回退画布加宽解决。
	## `touch_button` / `touch_joystick` 里的 `print` 诊断保留（各限 40 条）——
	## 以后再遇到"位置对不上"可以直接看 stdout，不必再往屏幕上贴字。


## 是否菜单模式（菜单里只留摇杆 + 确定 + 取消）。
func is_menu_mode() -> bool:
	return _menu_mode


# ── 菜单式叠加层登记（2026-10-04）──────────────────────────────
## 地图里打开的「菜单式叠加层」（存档点菜单 / 存档槽位菜单）需要的是**整套菜单按钮**
## （摇杆 + 确定 + 取消），而不是战斗按钮；触摸层还要**压在它们之上**。
##
## 【为什么不能靠现有判定】`_menu_mode` 是按「当前场景里有没有 `GameInit`」判定的 ——
## 地图场景里恒为 false。于是叠加层打开时：战斗按钮照旧铺满把菜单盖住，叠加层的遮罩
## （`MOUSE_FILTER_STOP`）又反向把摇杆的 `_gui_input` 吃掉 → 用户 2026-10-04 手机实测
## 「存档 / 选择难度 / 存档·读档界面盖住虚拟按键，摇杆也失效」。
##
## 【修法】由叠加层**自己登记**：打开时 `Global.touch_controls().push_menu_overlay(self)`，
## 关闭时 pop（`_exit_tree` 兜底）。登记期间触摸层按菜单模式走。
## ⚠ 配套约定：这类叠加层的 `layer` **必须低于 `menu_layer`(110)**，否则仍会被触摸层压在下面。
var _menu_overlays: Array[Node] = []


## 登记一个「菜单式叠加层」（打开时调）。幂等：同一个 owner 重复 push 不叠加。
func push_menu_overlay(owner: Node) -> void:
	if owner == null or _menu_overlays.has(owner):
		return
	_menu_overlays.append(owner)
	_apply_mode()


## 注销「菜单式叠加层」（关闭时调）。幂等。
func pop_menu_overlay(owner: Node) -> void:
	if not _menu_overlays.has(owner):
		return
	_menu_overlays.erase(owner)
	_apply_mode()


## 当前是否有存活的叠加层（顺带清掉已被释放的 —— 换场景强杀时可能来不及 pop）。
func has_menu_overlay() -> bool:
	for i: int in range(_menu_overlays.size() - 1, -1, -1):
		if not is_instance_valid(_menu_overlays[i]):
			_menu_overlays.remove_at(i)
	return not _menu_overlays.is_empty()


## 当前该用的层级。★2026-09-30 用户实测：**关卡里打开暂停菜单 / 安全屋开头台词时，
## 按键会被整个盖住** —— 因为那时 `current_scene` 仍是地图（有 GameInit），
## 触摸层判定为「关卡模式」留在 80，而菜单窗口是 100。
## 所以关卡模式也要动态看一眼：root 下有没有**可见且层级更高**的 CanvasLayer UI。
## （只遍历 root 的直接子节点，数量很少，每帧开销可忽略。）
func _effective_layer() -> int:
	if _menu_mode:
		return menu_layer
	var tree: SceneTree = get_tree()
	if tree == null or tree.root == null:
		return control_layer
	## ⚠ 必须**递归**找：暂停菜单 `menu.tscn` 的根虽是 CanvasLayer，但它可能是被挂到
	## 地图场景内部（不是 root 的直接子节点）—— 只扫一层会漏。所以调用方要降频。
	for node: Node in tree.root.find_children("*", "CanvasLayer", true, false):
		if node == self:
			continue
		var cl: CanvasLayer = node
		if cl.visible and cl.layer > control_layer:
			return menu_layer
	return control_layer


## 用「当前场景里有没有 GameInit」区分关卡与菜单，再把模式下发到每个按钮。
## `scene_key_override`：仅用例用 —— 直接指定「当前菜单场景的脚本名」，
## 以便在同一个测试场景里验证菜单场景白名单（见 BtnStart 的 menu_scene_filter）。
func _apply_mode(scene_key_override: String = "") -> void:
	var tree: SceneTree = get_tree()
	var cs: Node = MAP_SCENE_QUERY.get_map_root(tree) if tree != null else null
	_last_scene = cs
	_menu_mode = _compute_menu_mode()
	if _layout_edit:
		## 编辑模式忽略菜单/关卡过滤：所有元素都要显示出来才拖得到。
		_show_all_for_edit()
		layer = menu_layer
		return
	## 菜单里压在结算页(100)之上；关卡里平时留在黑幕(90)/结算页之下，
	## 但**只要有更高层的可见 UI（暂停菜单 / 安全屋台词）冒出来就抬上去**（见 _effective_layer）。
	layer = _effective_layer()
	var key := scene_key_override if not scene_key_override.is_empty() else _current_scene_key(cs)
	_selecting_team = key == "character_select_menu"
	_propagate(self, _menu_mode, key)
	if _layout_ready:
		apply_saved_layout()


## 当前该不该按「菜单模式」走 = 「当前场景不是关卡」**或**「有存活的菜单式叠加层」。
## 后者是关键：地图里打开的存档点菜单 / 存档槽位菜单本身就在关卡场景中，靠它才切得过去。
## ⚠ `get_node_or_null()` 只吃 NodePath：StringName / String 都得显式转（实测 StringName 直接报 Parse Error）。
func _compute_menu_mode() -> bool:
	var tree: SceneTree = get_tree()
	var cs: Node = MAP_SCENE_QUERY.get_map_root(tree) if tree != null else null
	var gameplay: bool = cs != null and cs.get_node_or_null(NodePath(gameplay_marker)) != null
	return (not gameplay) or has_menu_overlay()


## 当前菜单场景的脚本文件名（不含扩展名），如 `character_select_menu`。
## 场景没挂脚本 / 取不到路径时返回空串（= 不匹配任何白名单 → 只显示无过滤的按钮）。
func _current_scene_key(cs: Node) -> String:
	if cs == null or cs.get_script() == null:
		return ""
	var path: String = (cs.get_script() as Script).resource_path
	return path.get_file().get_basename()


func _propagate(node: Node, menu_mode: bool, scene_key: String) -> void:
	for child: Node in node.get_children():
		if child.has_method("set_menu_mode"):
			child.call("set_menu_mode", menu_mode, scene_key)
		_propagate(child, menu_mode, scene_key)


func _count_buttons() -> int:
	var n: int = 0
	for node: Node in find_children("*", "Button", true, false):
		if node.get_script() != null:
			n += 1
	return n


# ═══════════════════════════════════════
# 触摸布局（手机端自由拖动按键 / 摇杆位置，2026-09-30 用户需求）
# ═══════════════════════════════════════

## 可拖元素 = 触摸层里带 `set_layout_edit` 的节点（摇杆 + 每个 TouchButton）。
## 用「有没有这个方法」筛选 → 以后往 tscn 里加按钮，不用改这里就能拖。
## ⚠ 结果缓存：拖动时每个事件都会查，遍历全树太浪费（按钮增删才需 `_invalidate_layout_cache`）。
func _layout_elements() -> Array[Control]:
	if not _layout_cache.is_empty():
		return _layout_cache
	var out: Array[Control] = []
	for n: Node in find_children("*", "", true, false):
		if n is Control and n.has_method("set_layout_edit"):
			out.append(n)
	_layout_cache = out
	return out


func _invalidate_layout_cache() -> void:
	_layout_cache.clear()


func _canvas_size() -> Vector2:
	var vp: Viewport = get_viewport()
	return vp.get_visible_rect().size if vp != null else Global.BASE_VIEWPORT_SIZE


## 采集基线 offset（tscn 原始值）。**只在首帧调一次** —— 之后 offset 已被自定义值覆盖。
func _capture_layout_bases() -> void:
	_invalidate_layout_cache()
	_layout_bases.clear()
	for e: Control in _layout_elements():
		_layout_bases[String(e.name)] = Vector2(e.offset_left, e.offset_top)
	_layout_ready = true


## 把元素整体平移到目标 offset（**保持 size**）。
## ⚠ 不能只改 `offset_left` —— 那只挪左边界，等于改**宽度**而不是位置。
func _set_element_offset(e: Control, off: Vector2) -> void:
	var sz: Vector2 = e.size
	e.offset_left = off.x
	e.offset_top = off.y
	e.offset_right = off.x + sz.x
	e.offset_bottom = off.y + sz.y


func _element_by_name(n: String) -> Control:
	if n.is_empty():
		return null
	for e: Control in _layout_elements():
		if String(e.name) == n:
			return e
	return null


## 按 `Global.touch_layout` 落位。没有自定义项的元素回到基线。
func apply_saved_layout() -> void:
	var g: Node = get_node_or_null("/root/Global")
	if g == null or not g.has_method("touch_layout_offset"):
		return
	if not _layout_ready:
		_capture_layout_bases()
	var cs: Vector2 = _canvas_size()
	for e: Control in _layout_elements():
		var n: String = String(e.name)
		var base: Vector2 = _layout_bases.get(n, Vector2(e.offset_left, e.offset_top))
		var ratio: Vector2 = g.call("touch_layout_offset", n)
		var prefs = g.preferences
		# 选角页底部是角色说明。默认控件让出文字区域，手调位置优先。
		if not _layout_edit and _menu_mode and ratio == Vector2.ZERO:
			match n:
				"BtnAttack": base = Vector2(-222, 419 if _selecting_team else 650)
				"BtnStart": base = Vector2(-220, 188)
				"BtnCancel": base = Vector2(cs.x - 174, 28)
				"Joystick":
					if _selecting_team:
						base.y = 292 - cs.y
		var factor: float = (prefs.stick_size if n == "Joystick" else prefs.button_size) / 100.0
		e.scale = Vector2.ONE * factor
		if not _layout_edit:
			e.modulate.a = prefs.opacity / 100.0
		# 左右锚点保持在对应屏幕边缘，偏移量仍按原比例保存。渲染与判定共用全局矩形。
		var anchor := Vector2(e.anchor_left, e.anchor_top) * cs
		var target := anchor + base + ratio * cs + (e.size - e.size * factor) * 0.5
		_set_element_offset(e, target.clamp(Vector2.ZERO, (cs - e.size * factor).max(Vector2.ZERO)) - anchor)


func is_layout_edit() -> bool:
	return _layout_edit


## 编辑模式下把全部元素显示出来（忽略菜单/关卡过滤），并切回按钮原始文字。
## ⚠ 被玩家隐藏的元素**也要显示**（否则隐藏过的按钮永远拖不回来）——
##   它只是换成"红色描边 + 半透明"来提示"现在不显示"。
## ⚠ 必需元素（`can_hide() == false`）永远不标红：它们不可能处于隐藏态。
func _show_all_for_edit() -> void:
	var g: Node = get_node_or_null("/root/Global")
	for e: Control in _layout_elements():
		if e.has_method("set_menu_mode"):
			e.call("set_menu_mode", false, "")
		e.visible = true
		if e.has_method("set_edit_hidden"):
			var hideable: bool = true
			if e.has_method("can_hide"):
				hideable = bool(e.call("can_hide"))
			var is_hidden: bool = false
			if hideable and g != null and g.has_method("touch_hidden_is"):
				is_hidden = bool(g.call("touch_hidden_is", String(e.name)))
			e.call("set_edit_hidden", is_hidden)


## 把 Global 的隐藏列表应用到各元素（非编辑模式下才会真正隐藏）。
## ★2026-11-29：这里也是**唯一**的「数据 → 画面」同步点 —— 首帧、进入编辑、退出编辑
##（保存 / 恢复默认）都走它。以前退出编辑不调，导致数据已清空、画面仍按旧状态隐藏，
## 玩家看到的就是「恢复默认后确定键消失」「保存后没变化、下次启动才消失」。
func apply_saved_hidden() -> void:
	var g: Node = get_node_or_null("/root/Global")
	if g == null or not g.has_method("touch_hidden_is"):
		return
	for e: Control in _layout_elements():
		if not e.has_method("set_custom_hidden"):
			continue
		var n: String = String(e.name)
		var is_hidden: bool = bool(g.call("touch_hidden_is", n))
		## 必需元素（确定 / 取消 / 摇杆）不允许隐藏：旧配置里若残留这些项，顺手在内存里清掉
		##（不落盘，下次 save_config 自然写干净），否则「默认 / 自定义」会一直显示自定义。
		if is_hidden and e.has_method("can_hide") and not bool(e.call("can_hide")):
			is_hidden = false
			if g.has_method("set_touch_hidden"):
				g.call("set_touch_hidden", n, false, false)
			print("[TouchControls] %s 是必需按钮，已忽略并清除旧的隐藏项" % n)
		e.call("set_custom_hidden", is_hidden)


## 进入布局编辑模式（设置页调用）。幂等。
func enter_layout_edit() -> bool:
	if _layout_edit:
		return true
	if not _layout_ready:
		_capture_layout_bases()
	## 先把玩家的隐藏设置同步到各元素（编辑态仍显示，只是换成红框 + 半透明）。
	apply_saved_hidden()
	_layout_edit = true
	apply_saved_layout()
	if _hidden_for_ui:
		visible = true
		_hidden_for_ui = false
	_show_all_for_edit()
	_set_elements_layout_edit(true)
	_build_edit_bar()
	layer = menu_layer
	print("[TouchControls] 进入触摸布局编辑模式（%d 个可拖元素）" % _layout_elements().size())
	return true


## 退出编辑模式。`saved` 只用于告知设置页；真正落盘在工具条按钮里做。
func exit_layout_edit(saved: bool) -> void:
	if not _layout_edit:
		return
	_end_drag()
	_layout_edit = false
	_set_elements_layout_edit(false)
	if _edit_bar != null and is_instance_valid(_edit_bar):
		_edit_bar.queue_free()
	_edit_bar = null
	_edit_tip = null
	_tip_restore_at_ms = 0
	_edit_buttons.clear()
	## ★先把隐藏列表重新对齐到各元素，再按模式下发显隐（2026-11-29 修）：
	## 编辑期的「点一下」只改 `Global.touch_hidden`，元素自己的 `_custom_hidden` 要在这里同步。
	## 少了这一步：保存后按钮不变、下次启动才突然消失；恢复默认后数据已清空、按钮却仍然隐藏。
	apply_saved_hidden()
	_apply_mode()
	apply_saved_layout()
	layout_edit_finished.emit(saved)
	print("[TouchControls] 退出触摸布局编辑模式（saved=%s）" % saved)


func _set_elements_layout_edit(on: bool) -> void:
	for e: Control in _layout_elements():
		if e.has_method("set_layout_edit"):
			e.call("set_layout_edit", on)


# ── 工具条（动态创建，不写进 tscn）──

func _build_edit_bar() -> void:
	if _edit_bar != null and is_instance_valid(_edit_bar):
		return
	var bar := Control.new()
	bar.name = "LayoutEditBar"
	bar.set_anchors_preset(Control.PRESET_FULL_RECT)
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar.z_index = 100
	add_child(bar)
	_edit_bar = bar

	## 战斗布局左上预留给工具条，编辑时避免与默认按键重叠。
	var heading := Label.new()
	heading.text = "触控布局"
	heading.position = Vector2(40, 72)
	heading.mouse_filter = Control.MOUSE_FILTER_IGNORE
	Global.apply_ui_font(heading, 48)
	bar.add_child(heading)
	var tip := Label.new()
	tip.text = EDIT_TIP_DEFAULT
	tip.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	Global.apply_ui_font(tip, 24)
	tip.add_theme_color_override("font_color", Color(1, 1, 1))
	tip.add_theme_color_override("font_shadow_color", Color(0, 0, 0))
	tip.add_theme_constant_override("shadow_offset_x", 2)
	tip.add_theme_constant_override("shadow_offset_y", 2)
	tip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tip.size = Vector2(600.0, 32.0)
	tip.position = Vector2(40.0, 230.0)
	bar.add_child(tip)
	_edit_tip = tip

	_edit_buttons.clear()
	var bw: float = 260.0
	_make_edit_button("恢复默认", Vector2(40.0, 280.0), Vector2(bw, 72.0), "reset")
	_make_edit_button("保存", Vector2(320.0, 280.0), Vector2(bw, 72.0), "save")


## 工具条按钮用 `mouse_filter = IGNORE` + 自己在 `_input` 里判矩形 —— 
## 普通 Button 只吃「第一个触点模拟出来的鼠标事件」，玩家另一根手指还按着按钮时就点不动。
func _make_edit_button(text: String, pos: Vector2, sz: Vector2, action_key: String) -> void:
	var b := Button.new()
	b.name = "EditBtn_" + action_key
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.position = pos
	b.size = sz
	b.add_theme_font_size_override("font_size", 24)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.10, 0.10, 0.14, 0.92)
	sb.border_color = Color(1.0, 0.9, 0.3, 0.95)
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(8)
	b.add_theme_stylebox_override("normal", sb)
	b.add_theme_stylebox_override("hover", sb)
	b.add_theme_stylebox_override("pressed", sb)
	b.add_theme_color_override("font_color", Color(1, 0.95, 0.75))
	_edit_bar.add_child(b)
	_edit_buttons.append({"key": action_key, "ctrl": b})


func _hit_edit_button(pos: Vector2) -> String:
	for d: Dictionary in _edit_buttons:
		var c: Control = d.get("ctrl")
		if c != null and is_instance_valid(c) and c.get_global_rect().has_point(pos):
			return String(d.get("key"))
	return ""


# ── 输入（仅在编辑模式生效；平时完全不动事件流）──

func _input(event: InputEvent) -> void:
	if not _layout_edit:
		return
	if event is InputEventScreenTouch:
		var t: InputEventScreenTouch = event
		if t.pressed:
			var hit: String = _hit_edit_button(t.position)
			if not hit.is_empty():
				_on_edit_button(hit)
				return
			if _drag_touch == -2:
				_begin_drag(t.index, t.position)
		elif t.index == _drag_touch:
			_end_drag()
	elif event is InputEventScreenDrag:
		var d: InputEventScreenDrag = event
		if d.index == _drag_touch:
			_update_drag(d.position)
	elif event is InputEventMouseButton:
		## 桌面端调试：鼠标也能拖（导出包没有鼠标，无副作用）。用 index = -1 标记。
		var mb: InputEventMouseButton = event
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		if mb.pressed:
			var hit2: String = _hit_edit_button(mb.position)
			if not hit2.is_empty():
				_on_edit_button(hit2)
				return
			if _drag_touch == -2:
				_begin_drag(-1, mb.position)
		elif _drag_touch == -1:
			_end_drag()
	elif event is InputEventMouseMotion and _drag_touch == -1:
		_update_drag((event as InputEventMouseMotion).position)


func _begin_drag(touch_index: int, pos: Vector2) -> void:
	var e: Control = _hit_layout_element(pos)
	if e == null:
		return
	_drag_touch = touch_index
	_drag_name = String(e.name)
	_drag_start_offset = Vector2(e.offset_left, e.offset_top)
	_drag_start_touch = pos
	_drag_moved = false


## 命中可拖元素：**倒序**遍历（后加的节点画在上面，应当优先被拖到）。
func _hit_layout_element(pos: Vector2) -> Control:
	var arr: Array[Control] = _layout_elements()
	for i: int in range(arr.size() - 1, -1, -1):
		var e: Control = arr[i]
		if e.visible and e.get_global_rect().has_point(pos):
			return e
	return null


func _update_drag(pos: Vector2) -> void:
	var e: Control = _element_by_name(_drag_name)
	if e == null:
		return
	var d: Vector2 = pos - _drag_start_touch
	## 越过阈值才真的开始移动 —— 否则"想点一下隐藏"会顺手把按钮挪偏几像素。
	if not _drag_moved and d.length() >= DRAG_THRESHOLD:
		_drag_moved = true
	if _drag_moved:
		_set_element_offset(e, _drag_start_offset + d)


## 松手：位移没超过阈值 → 视为"点一下"，切换该元素的隐藏 / 显示；
## 超过了 → 把当前位置换算成**画布比例**存进 Global。
## ⚠ `persist=false` —— 编辑过程只改内存，点「保存」才落盘（中途退出 / 崩溃不留半成品）。
func _end_drag() -> void:
	if not _drag_name.is_empty():
		if not _drag_moved:
			_toggle_element_hidden(_drag_name)
		else:
			var e: Control = _element_by_name(_drag_name)
			var base: Vector2 = _layout_bases.get(_drag_name, _drag_start_offset)
			var cs: Vector2 = _canvas_size()
			if e != null and cs.x > 1.0 and cs.y > 1.0:
				var off: Vector2 = Vector2(e.offset_left, e.offset_top) - (e.size - e.size * e.scale) * 0.5
				var ratio := Vector2((off.x - base.x) / cs.x, (off.y - base.y) / cs.y)
				var g: Node = get_node_or_null("/root/Global")
				if g != null and g.has_method("set_touch_layout_offset"):
					g.call("set_touch_layout_offset", _drag_name, ratio, false)
					apply_saved_layout()
	_drag_name = ""
	_drag_touch = -2
	_drag_moved = false


## 点一下 = 隐藏 / 显示该元素（2026-09-30 用户需求）。
## 编辑态里元素始终可见，只是换成"红色描边 + 半透明"表示它现在是隐藏的。
## ★必需元素（确定 / 取消 / 摇杆）拒绝隐藏（2026-11-29）：手机上它们是被锁在门外的唯一钥匙 ——
## 隐藏「确定」后连设置都进不去，也就没法再点回来。给一句原因提示，不做静默忽略。
func _toggle_element_hidden(elem_name: String) -> void:
	var g: Node = get_node_or_null("/root/Global")
	if g == null or not g.has_method("set_touch_hidden"):
		return
	var e: Control = _element_by_name(elem_name)
	if e != null and e.has_method("can_hide") and not bool(e.call("can_hide")):
		_flash_edit_tip("「%s」是必需按钮，不能隐藏" % _element_label(e, elem_name))
		print("[TouchControls] %s 是必需按钮，拒绝隐藏" % elem_name)
		return
	var now_hidden: bool = not bool(g.call("touch_hidden_is", elem_name))
	g.call("set_touch_hidden", elem_name, now_hidden, false)
	if e != null and e.has_method("set_edit_hidden"):
		e.call("set_edit_hidden", now_hidden)
	print("[TouchControls] %s → %s" % [elem_name, "隐藏" if now_hidden else "显示"])


## 元素在提示文案里的显示名：按钮用它当前文字，摇杆用固定词。
func _element_label(e: Control, fallback: String) -> String:
	if e is Button and not (e as Button).text.is_empty():
		return (e as Button).text
	if fallback == "Joystick":
		return "摇杆"
	return fallback


## 临时把工具条提示换成 `msg`，1.6s 后由 `_tick_edit_tip()` 复原。
func _flash_edit_tip(msg: String) -> void:
	if _edit_tip == null or not is_instance_valid(_edit_tip):
		return
	_edit_tip.text = msg
	_tip_restore_at_ms = Time.get_ticks_msec() + 1600


func _tick_edit_tip() -> void:
	if _tip_restore_at_ms <= 0 or Time.get_ticks_msec() < _tip_restore_at_ms:
		return
	_tip_restore_at_ms = 0
	if _edit_tip != null and is_instance_valid(_edit_tip):
		_edit_tip.text = EDIT_TIP_DEFAULT


func _on_edit_button(key: String) -> void:
	var g: Node = get_node_or_null("/root/Global")
	match key:
		"reset":
			if g != null and g.has_method("reset_touch_layout"):
				g.call("reset_touch_layout")   ## 内部会 save_config
			apply_saved_layout()               ## 立即回到默认位置
			print("[TouchControls] 触摸布局已恢复默认")
			exit_layout_edit(false)
		"save":
			if g != null and g.has_method("save_config"):
				g.call("save_config")
			var n: int = 0
			var h: int = 0
			if g != null:
				var t: Variant = g.get("touch_layout")
				n = t.size() if t is Dictionary else 0
				var hid: Variant = g.get("touch_hidden")
				h = hid.size() if hid is Array else 0
			print("[TouchControls] 触摸布局已保存（%d 项偏移 / %d 项隐藏）" % [n, h])
			exit_layout_edit(true)
		_:
			push_warning("[TouchControls] 未知的布局工具条按钮: %s" % key)
