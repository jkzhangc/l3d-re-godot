extends RefCounted

## 原生 Control 用 ui_*；摇杆发项目动作。只在原生菜单接入，不能全局双发，
## 否则 RM 风格菜单会双步。键盘/手柄保留引擎原始事件，只桥接虚拟 Action。
const ACTIONS := {"上": "ui_up", "下": "ui_down", "左": "ui_left", "右": "ui_right", "确定键": "ui_accept"}

static func forward(event: InputEvent, scope: Control) -> bool:
	if not event is InputEventAction or scope == null or not scope.is_visible_in_tree():
		return false
	var action := event as InputEventAction
	if not ACTIONS.has(String(action.action)):
		return false
	var viewport := scope.get_viewport()
	var focus := viewport.gui_get_focus_owner()
	if focus == null or not scope.is_ancestor_of(focus) or not focus.is_visible_in_tree():
		focus = _first_focusable(scope)
		if focus == null:
			return false
		focus.grab_focus()
	var translated := InputEventAction.new()
	translated.action = ACTIONS[String(action.action)]
	translated.pressed = action.pressed
	translated.strength = action.strength
	viewport.push_input(translated, true)
	# 原生自动寻焦可能越过非 Window 模态遮罩；绝不让摇杆选到弹窗后面的按钮。
	if is_instance_valid(scope) and is_instance_valid(focus):
		var next_focus := viewport.gui_get_focus_owner()
		if next_focus != null and not scope.is_ancestor_of(next_focus) and next_focus != scope:
			focus.grab_focus()
	viewport.set_input_as_handled()
	return true

static func _first_focusable(root: Control) -> Control:
	if not root.is_visible_in_tree():
		return null
	if root.focus_mode == Control.FOCUS_ALL and not (root is BaseButton and (root as BaseButton).disabled):
		return root
	for child: Node in root.get_children():
		if child is Control:
			var result := _first_focusable(child as Control)
			if result != null:
				return result
	return null
