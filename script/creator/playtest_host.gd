extends Node

## 试玩垫片场景
## ── 架构定位 ──
## 系统：创作工坊 ｜ 层：入口场景（由子进程独占）
## 职责：解析 `--l3d-playtest=<绝对路径>` → 读文档 → 交 `MAP_ROUTER.request_document`
##       装配；装配成功后本垫片被 GameSession 整个移出场景树，正式游戏接管。
## 依赖：playtest_launcher.gd、map_router.gd、map_doc.gd、map_key.gd。
## 约束：
##   - 只在子进程里跑；编辑器进程永远不加载本场景。
##   - 装配失败只显示错误面板并留在原地，不 try/catch 式重试、不猜测目录。
##   - 不写存档、不改造文档；文档内容原样交给装载器校验。
## 调用方：子进程主场景 `res://scene/creator/playtest.tscn`。

const LAUNCHER = preload("res://script/creator/playtest_launcher.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const MAP_KEY = preload("res://script/map/map_key.gd")
const MAP_ROUTER = preload("res://script/map/map_router.gd")

var status_label: Label = null
## 供冒烟/诊断读取：{ok, map_key, doc_path, errors}
var last_result: Dictionary = {}
## 整章模式：章节目录 + 顺序；单图模式为空。
var _chapter_dir: String = ""
var _chapter_order: Array = []


func _ready() -> void:
	_build_ui()
	## `_ready` 期间 SceneTree.root 正在建子节点，此时 add_child(GameSession) 会失败；
	## 延后一帧再装配（MapContext 的 `_attach_session` 也是同一处理）。
	_start.call_deferred()


func _start() -> void:
	## 先看是不是整章模式：两条参数二选一，缺了就报错而不是猜。
	var chapter: Dictionary = LAUNCHER.parse_chapter_args(OS.get_cmdline_user_args())
	if bool(chapter.get("ok", false)):
		_start_chapter(chapter)
		return
	var parsed: Dictionary = LAUNCHER.parse_args(OS.get_cmdline_user_args())
	if not bool(parsed.get("ok", false)):
		_fail("试玩启动参数不正确", _messages(parsed.get("errors", [])))
		return
	var doc_path: String = str(parsed["doc_path"])
	var loaded: Dictionary = MAP_DOC.load_file(doc_path)
	if not bool(loaded.get("ok", false)):
		_fail("试玩文档无法读取", _messages(loaded.get("errors", [])))
		return
	var map_key: String = LAUNCHER.map_key_for(loaded["doc"])
	if not MAP_KEY.is_valid(map_key):
		_fail("试玩文档 id 非法", ["文档 id 必须是 <mod_id>:<local_id>"])
		return
	status_label.text = "装载中… %s" % map_key
	var err: Error = MAP_ROUTER.request_document(get_tree(), doc_path, map_key)
	if err != OK:
		var info: Dictionary = MAP_ROUTER.last_error()
		_fail("地图装载失败", [str(info.get("message", error_string(err)))])
		return
	last_result = {"ok": true, "map_key": map_key, "doc_path": doc_path, "errors": []}


## 整章试玩：从首关开始装配。后续关卡由玩家走进传送点触发，
## 走 `TeleportPoint → Global.loading_change_scene → MapRouter.request`，
## 与正式游戏同一条切图路径 —— 不在这里自己造第二套切图逻辑。
func _start_chapter(chapter: Dictionary) -> void:
	_chapter_dir = str(chapter.get("chapter_dir", ""))
	var manifest: Dictionary = chapter.get("manifest", {})
	var order_value: Variant = manifest.get("order", [])
	_chapter_order = order_value if order_value is Array else []
	if _chapter_order.is_empty():
		_fail("章节清单没有关卡", ["order 为空"])
		return
	var first: String = str(_chapter_order[0])
	var doc_path: String = LAUNCHER.chapter_map_path(_chapter_dir, first)
	if doc_path.is_empty() or not FileAccess.file_exists(doc_path):
		_fail("首关地图文件缺失", [doc_path])
		return
	var loaded: Dictionary = MAP_DOC.load_file(doc_path)
	if not bool(loaded.get("ok", false)):
		_fail("首关文档无法读取", _messages(loaded.get("errors", [])))
		return
	var map_key: String = LAUNCHER.map_key_for(loaded["doc"])
	if not MAP_KEY.is_valid(map_key):
		_fail("首关文档 id 非法", ["文档 id 必须是 <mod_id>:<local_id>"])
		return
	status_label.text = "整章试玩（%d 关）：装载 %s" % [_chapter_order.size(), map_key]
	var err: Error = MAP_ROUTER.request_document(get_tree(), doc_path, map_key)
	if err != OK:
		var info: Dictionary = MAP_ROUTER.last_error()
		_fail("首关装载失败", [str(info.get("message", error_string(err)))])
		return
	last_result = {"ok": true, "map_key": map_key, "doc_path": doc_path,
		"chapter_dir": _chapter_dir, "chapter_order": _chapter_order, "errors": []}


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	layer.name = "PlaytestOverlay"
	layer.layer = 128
	add_child(layer)
	var panel := ColorRect.new()
	panel.color = Color(0.05, 0.06, 0.08, 1.0)
	panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.add_child(panel)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	panel.add_child(center)
	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(680, 0)
	box.add_theme_constant_override("separation", 12)
	center.add_child(box)
	var title := Label.new()
	title.text = "地图试玩"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(title)
	status_label = Label.new()
	status_label.text = "准备中…"
	status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(status_label)
	## 失败面板出现后要能被点掉，否则窗口只能强杀。
	var close_button := Button.new()
	close_button.text = "关闭"
	close_button.visible = false
	close_button.pressed.connect(func() -> void: get_tree().quit())
	box.add_child(close_button)
	close_button.name = "CloseButton"


func _fail(title_text: String, messages: Array) -> void:
	last_result = {"ok": false, "map_key": "", "doc_path": "", "errors": messages}
	if status_label != null:
		status_label.text = "%s\n\n%s" % [title_text, "\n".join(messages)]
	var close_button: Node = get_node_or_null("PlaytestOverlay/ColorRect/CenterContainer/VBoxContainer/CloseButton")
	if close_button is Button:
		(close_button as Button).visible = true
	push_error("[Playtest] %s：%s" % [title_text, " / ".join(messages)])


func _messages(items: Variant) -> Array:
	var out: Array = []
	if not (items is Array):
		return [str(items)]
	for item: Variant in items:
		if item is Dictionary:
			out.append(str((item as Dictionary).get("message", "")))
		else:
			out.append(str(item))
	return out
