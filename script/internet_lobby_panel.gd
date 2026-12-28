extends Control
##
## 互联网大厅面板（策划方案 §5.2 / §5.3）
##
## 职责：纯表现层。消费 `Net`（联机）与 `LobbyClient`（房间目录）的信号，刷新界面；
## 不持有权威状态、不直接发 HTTP。
##
## 【三种视图，同面板内切换】
##   list    —— 在线房间列表（自动刷新 + 手动刷新 + 创建入口）
##   create  —— 创建互联网房间表单（含可达性自检三步）
##   load    —— 加载 / 冷启动阶梯（方案 §4.4 的四段文案）
##
## 【为什么代码构建】与 `network_lobby._setup_room_panel()` / `_add_back_button()` 同风格：
## 避免编辑器重存 .tscn 时丢属性；也让字号/字体统一覆盖能自动跟随（见 _apply_fonts）。
##
## 【UI 铁律】字体只走 Global.get_ui_font()/apply_ui_font()，禁止硬编码 .ttf；
## 字号只用 12 的整倍（正文 24 / 窗内标题 36）。

## 请求加入某房间（由大厅脚本接走，调用 Net.join_game）。
signal join_requested(address: String, port: int, room_name: String)
## 请求创建并注册一个互联网房间。
## `tunnel_address` / `tunnel_port`：外网能连到的穿透地址与端口（方案 §2.3 A1）。
signal create_requested(room_name: String, tunnel_address: String, tunnel_port: int)
## 注册成功：把房间投影与 hostToken 交给大厅脚本（它负责与 Net 会话绑定 + 心跳）。
signal room_registered_external(room: Dictionary, host_token: String)
## 请求关闭（返回直连页签）。
signal closed()
const UI := preload("res://script/ui/front_style.gd")
var capacity: SpinBox

const CLIENT_SCRIPT := "res://script/lobby_client.gd"

## 列表自动刷新间隔（方案 §5.3：8s）。
const REFRESH_INTERVAL := 8.0
## 触摸友好的行高下限（列表项可点高度 ≥ 触摸控件同级规格）。
const ROW_MIN_HEIGHT := 76.0

const COLOR_TITLE := Color("e8c44b")
const COLOR_HINT := Color(0.78, 0.84, 0.9)
const COLOR_ERROR := Color(1.0, 0.45, 0.4)
const COLOR_OK := Color(0.55, 0.92, 0.6)
const COLOR_WARN := Color(1.0, 0.85, 0.3)

# ── 子视图 ──
var _views: Dictionary = {}          ## "list"/"create"/"load" -> Control
var _current_view := ""

# ── list 视图控件 ──
var _room_list: VBoxContainer
var _list_status: Label
var _refresh_btn: Button
var _create_btn: Button
var _last_update_label: Label
## 大厅延迟（2026-11-24）：每次拉房间列表的往返耗时，由 LobbyClient.request_finished 回报。
## 地址不再由玩家在界面上改 —— 统一走 config.json / Global.master_server_url。
var _latency_label: Label
var _room_scroll: ScrollContainer
var _empty_box: CenterContainer
var _empty_label: Label

# ── create 视图控件 ──
var _room_name_edit: LineEdit
## 自动穿透（路线二）：勾选后房主无需手填穿透地址，游戏自动连中继拿公网端口。
var _auto_tunnel_check: CheckBox
var _tunnel_status_label: Label
## 手动穿透的地址 / 端口行容器（自动模式时隐藏）。
var _tunnel_addr_row: HBoxContainer
var _tunnel_port_row: HBoxContainer
## 穿透地址 / 穿透端口（方案 §2.3 A1，手动模式）：
## 房主跑起穿透客户端后，把"外网能连到的那个地址与端口"填进来 —— 大厅靠它找到房间。
var _tunnel_addr_edit: LineEdit
var _tunnel_port_edit: SpinBox
var _self_check_label: Label
var _create_status: Label
var _confirm_create_btn: Button

# ── load 视图控件 ──
var _load_label: Label
var _load_retry_btn: Button
var _load_fallback_btn: Button

# ── 运行时 ──
var _client: Node = null
var _refresh_accum := 0.0
var _game_version := ""
var _last_rooms: Array = []
## 是否有未收尾的「下架房间」请求。供大厅在开局前等待 DELETE 送达 ——
## 不等待就切图，承载 HTTP 的 LobbyClient 会随大厅场景被释放，DELETE 可能发不出去，
## 房间残留到服务端 60s 超时才消失（用户实测：开局后列表里还看得到房间）。
var _delete_pending := false


func _ready() -> void:
	_build_ui()
	_setup_client()
	set_process(true)
	show_list()
	_apply_fonts()


# ─────────────────────────── 对外入口 ───────────────────────────

## 切到列表视图并立即刷新一次。
func show_list() -> void:
	_switch_view("list")
	_refresh_now()

## 切到创建视图（从列表点「创建房间」进入）。
func show_create() -> void:
	_switch_view("create")
	if _room_name_edit != null:
		var default_name: String = Global.last_room_name if not Global.last_room_name.is_empty() else "%s 的房间" % str(Net.player_name)
		_room_name_edit.text = default_name
	_update_self_check()

## 由大厅脚本在注册成功后回调，切回列表。
func on_room_registered() -> void:
	_set_status(_create_status, "已创建，正在进入房间…", COLOR_OK)

## 由大厅脚本在外层失败时回调（例如 Net.host_game 失败）。
func on_create_failed(reason: String) -> void:
	_set_status(_create_status, "创建失败：%s" % reason, COLOR_ERROR)

## 转发：注册房间（大厅脚本构造 payload —— 它才知道 Net 的真实端口）。
func register_room(payload: Dictionary) -> void:
	if _client == null:
		_set_status(_create_status, "内部错误：大厅客户端未就绪", COLOR_ERROR)
		return
	_client.register_room(payload)

## 转发：心跳保活（房主侧每 10s 一次）。
func heartbeat(room_id: String, host_token: String, current_players: int = -1, chapter: String = "", difficulty: int = -1) -> void:
	if _client == null:
		return
	_client.heartbeat(room_id, host_token, current_players, chapter, difficulty)

## 转发：主动关闭房间（房主正常退出时调用，方案 §4.6 退出顺序第①步）。
func delete_room(room_id: String, host_token: String) -> void:
	if _client == null:
		return
	_delete_pending = true
	_client.delete_room(room_id, host_token)

## 「下架房间」请求是否仍在飞行中。大厅在开局切图前应轮询它，确保 DELETE 送达，
## 否则 LobbyClient 会随大厅场景被释放，房间残留到服务端超时（用户实测 bug）。
func is_delete_pending() -> bool:
	return _delete_pending

## 当前是否配置好了大厅地址（未配置时创建/列表都应提示）。
func is_ready() -> bool:
	return _client != null and not _client.base_url.is_empty()

# ─────────────────────────── 客户端接线 ───────────────────────────

func _setup_client() -> void:
	var script: GDScript = load(CLIENT_SCRIPT) as GDScript
	if script == null:
		_set_status(_list_status, "内部错误：找不到 lobby_client.gd", COLOR_ERROR)
		return
	_client = script.new() as Node
	_client.name = "LobbyClient"
	add_child(_client)
	var url := Global.master_server_url
	if not _client.setup(url):
		_set_status(_list_status, "大厅地址不安全或无效：%s" % url, COLOR_ERROR)
		return
	## 明文 http 在移动端**是否被拦尚未实测确认**（Godot 走原生 socket，未必受
	## Java 层 cleartext 策略影响，见 lobby_client.gd 注释）——这里只提示、不阻断。
	if not _client.is_mobile_safe():
		_set_status(_list_status,
			"提示：当前是明文 HTTP，若手机端连不上，请把地址改成 https:// 域名。",
			COLOR_WARN)
	_client.rooms_received.connect(_on_rooms_received)
	_client.room_registered.connect(_on_room_registered)
	_client.request_failed.connect(_on_request_failed)
	_client.room_deleted.connect(_on_room_deleted)
	_client.lobby_unreachable.connect(_on_lobby_unreachable)
	_client.waking_up.connect(_on_waking_up)
	_client.rate_limited.connect(_on_rate_limited)
	_client.request_finished.connect(_on_request_finished)


func _process(delta: float) -> void:
	if _client == null or _current_view != "list":
		return
	_refresh_accum += delta
	if _refresh_accum >= REFRESH_INTERVAL:
		_refresh_accum = 0.0
		if not _client.is_busy():
			_refresh_now()


func _refresh_now() -> void:
	if _client == null:
		return
	if _client.is_busy():
		return
	_refresh_accum = 0.0
	_client.fetch_rooms(Net.PROTOCOL_VERSION, _game_version)


# ─────────────────────────── 信号处理 ───────────────────────────

func _on_rooms_received(rooms: Array) -> void:
	_hide_load_view()
	_last_rooms = rooms
	_render_rooms(rooms)
	## 8 秒自动刷新一次，「刚刚」永远成立、看不出到底刷没刷；改显示时刻更实在。
	_last_update_label.text = "上次更新：%s" % Time.get_time_string_from_system().substr(0, 5)
	_set_status(_list_status, "", COLOR_HINT)


func _on_room_registered(room: Dictionary, host_token: String) -> void:
	## 真正把房间挂到 Net 会话上由**大厅脚本**做（它才知道 Net 的 host_game 端口）。
	_set_status(_create_status, "已创建，正在进入房间…", COLOR_OK)
	set_meta("pending_room_id", str(room.get("id", "")))
	set_meta("pending_host_token", host_token)
	room_registered_external.emit(room, host_token)


func _on_request_failed(operation: String, reason: String) -> void:
	if operation == "fetch_rooms":
		_set_status(_list_status, "刷新失败：%s" % _friendly(reason), COLOR_ERROR)
	elif operation == "register_room":
		_set_status(_create_status, "创建失败：%s" % _friendly(reason), COLOR_ERROR)
	elif operation == "delete_room":
		## 删除失败只记日志，不打断退出（方案 §4.6：允许失败）。
		print("[InternetPanel] 房间删除失败：%s" % reason)
		_delete_pending = false


## 房间删除成功（由 lobby_client 的 room_deleted 信号驱动）。
func _on_room_deleted() -> void:
	_delete_pending = false


func _on_lobby_unreachable(reason: String) -> void:
	if _current_view == "list":
		_show_load_view(reason)


func _on_waking_up(stage: int) -> void:
	if _current_view == "list":
		_show_load_view("")
	_update_load_stage(stage)


func _on_rate_limited(retry_after_sec: int) -> void:
	## 约定：静默退避、**不清列表**（方案 §3.6）。
	_set_status(_list_status, "请求过于频繁，%d 秒后自动重试" % retry_after_sec, COLOR_WARN)


func _friendly(reason: String) -> String:
	match reason:
		"not_configured":
			return "未配置大厅地址"
		"malformed_response":
			return "大厅返回数据异常"
		"not_found":
			return "房间已不存在"
		"bad_token":
			return "房间凭据无效"
		"invalid_payload":
			return "参数被大厅拒绝"
		"timeout":
			return "连接超时"
	if reason.begins_with("network_"):
		return "网络不通"
	if reason.begins_with("http_"):
		return "大厅错误（%s）" % reason.trim_prefix("http_")
	return reason


# ─────────────────────────── 列表渲染 ───────────────────────────

func _render_rooms(rooms: Array) -> void:
	for child: Node in _room_list.get_children():
		child.queue_free()
	if rooms.is_empty():
		## 空态居中占满列表卡片：避免"顶部一行小字 + 一大片空白"的挤压感。
		if _room_scroll != null:
			_room_scroll.visible = false
		if _empty_box != null:
			_empty_box.visible = true
		return
	if _room_scroll != null:
		_room_scroll.visible = true
	if _empty_box != null:
		_empty_box.visible = false
	for room_value: Variant in rooms:
		if typeof(room_value) != TYPE_DICTIONARY:
			continue   ## 脏数据不得让界面崩
		_room_list.add_child(_build_room_row(room_value as Dictionary))


## 大厅延迟刷新（每次 fetch_rooms 完成都会来一发；其它请求忽略，免得数字乱跳）。
func _on_request_finished(operation: String, latency_ms: int, ok: bool) -> void:
	if operation != "fetch_rooms" or _latency_label == null:
		return
	if not ok or latency_ms <= 0:
		_latency_label.text = "大厅延迟：超时"
		_latency_label.add_theme_color_override("font_color", COLOR_WARN)
		return
	var color: Color = COLOR_OK if latency_ms < 150 \
		else (COLOR_WARN if latency_ms < 400 else COLOR_ERROR)
	_latency_label.text = "大厅延迟：%d ms" % latency_ms
	_latency_label.add_theme_color_override("font_color", color)


func _build_room_row(room: Dictionary) -> Control:
	var row := PanelContainer.new()
	row.custom_minimum_size = Vector2(0, ROW_MIN_HEIGHT)

	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 12)
	row.add_child(box)

	var cur := int(room.get("currentPlayers", 0))
	var max_p := int(room.get("maxPlayers", 4))
	var diff := clampi(int(room.get("difficulty", 0)), 0, 3)
	var detail := VBoxContainer.new()
	detail.size_flags_horizontal = SIZE_EXPAND_FILL
	box.add_child(detail)
	var title := UI.label(detail, str(room.get("name", "?")), 36)
	title.clip_text = true
	title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	var subtitle := UI.label(detail, ["简单", "中等", "困难", "专家"][diff] + "    " + str(room.get("chapterLabel", "")), 24, UI.DIM)
	subtitle.clip_text = true
	var full := cur >= max_p
	UI.label(box, "%d / %d" % [cur, max_p], 24, UI.DIM if full else UI.GOLD)
	var join_btn := Button.new()
	join_btn.text = "已满" if full else "加入"
	join_btn.disabled = full
	join_btn.custom_minimum_size = Vector2(112, 52)
	join_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	UI.apply_title_button(join_btn, 24, false, HORIZONTAL_ALIGNMENT_CENTER, 8.0)
	var style := UI.box(Color("141c1e"), 18)
	style.content_margin_top = 10
	style.content_margin_bottom = 10
	row.add_theme_stylebox_override("panel", style)
	var captured := room
	join_btn.pressed.connect(func() -> void: _on_join_row(captured))
	box.add_child(join_btn)
	return row


func _on_join_row(room: Dictionary) -> void:
	var address: String = str(room.get("address", ""))
	var port: int = int(room.get("port", 27015))
	if address.is_empty() or port <= 0:
		_set_status(_list_status, "该房间信息不完整，无法加入", COLOR_ERROR)
		return
	if _client != null:
		_client.report_unreachable(str(room.get("id", "")))
	join_requested.emit(address, port, str(room.get("name", "")))


# ─────────────────────────── 创建视图 ───────────────────────────

func _update_self_check() -> void:
	## 三步自检（方案 §4.5）：这里只做**展示**，真实门槛由 lobby 侧在创建前填。
	##   ① 本机端口监听 —— 由 Net.host_game() 结果决定，此处先给中性文案
	##   ② 路由器端口映射 / UPnP —— 由 Net.upnp_port_mapped / upnp_mapping_failed 决定
	##   ③ 穿透隧道连通 —— 自动模式由隧道客户端状态决定；手动模式靠玩家自行确认
	if _self_check_label == null:
		return
	## 2026-11-24：原来是「── 连通性 ──」+ 三行 36 号说明，把「创建房间」挤到屏幕外。
	## 现在压成一行 24 号：三个检测点仍在，但不再占掉半屏。
	var upnp_ok: bool = int(Net.get("_upnp_mapped_port")) > 0
	var upnp_text: String = "✔ 已映射" if upnp_ok else "创建时尝试"
	var tunnel_text: String = "自动连接" if is_auto_tunnel() else "需客户端在线"
	_self_check_label.text = "连通性：端口创建时检测 · 路由器映射 %s · 隧道 %s" % [upnp_text, tunnel_text]


func _on_confirm_create() -> void:
	var room_name := ""
	if _room_name_edit != null:
		room_name = _room_name_edit.text.strip_edges()
	if room_name.is_empty():
		_set_status(_create_status, "请先填写房间名称", COLOR_ERROR)
		return
	Global.last_room_name = room_name
	_create_status.text = ""

	## 自动穿透（路线二）：地址留空，大厅脚本启动隧道客户端获取公网地址。
	if is_auto_tunnel():
		_set_status(_create_status, "请选择战役和角色", COLOR_HINT)
		create_requested.emit(room_name, "", 0)
		return

	## 手动模式：穿透地址必填 —— 大厅必须知道外网往哪连，否则死房（方案 §4.5）。
	var tunnel_addr := ""
	if _tunnel_addr_edit != null:
		tunnel_addr = _tunnel_addr_edit.text.strip_edges()
	if tunnel_addr.is_empty():
		_set_status(_create_status,
			"请填写「穿透地址」，或勾选上方「自动穿透」让游戏自动配置",
			COLOR_ERROR)
		return
	var tunnel_port := 27015
	if _tunnel_port_edit != null:
		tunnel_port = int(_tunnel_port_edit.value)
	create_requested.emit(room_name, tunnel_addr, tunnel_port)


## UPnP 成功拿到外部地址时，由大厅脚本调它预填（省去房主手填）。
func prefill_tunnel_address(address: String, port: int) -> void:
	if _tunnel_addr_edit != null and _tunnel_addr_edit.text.strip_edges().is_empty():
		_tunnel_addr_edit.text = address
	if _tunnel_port_edit != null and port > 0:
		_tunnel_port_edit.value = float(port)


## 自动穿透模式是否开启（由大厅脚本在创建房间时查询）。
func is_auto_tunnel() -> bool:
	return _auto_tunnel_check != null and _auto_tunnel_check.button_pressed


## 由大厅脚本更新隧道连接状态（自动模式下展示给房主看）。
func set_tunnel_status(text: String, color: Color) -> void:
	if _tunnel_status_label != null:
		_tunnel_status_label.text = text
		_tunnel_status_label.add_theme_color_override("font_color", color)


## 自动 / 手动穿透切换：显示或隐藏手动地址行。
func _on_auto_tunnel_toggled() -> void:
	var auto := is_auto_tunnel()
	if _tunnel_addr_row != null:
		_tunnel_addr_row.visible = not auto
	if _tunnel_port_row != null:
		_tunnel_port_row.visible = not auto
	if _tunnel_status_label != null:
		_tunnel_status_label.visible = auto
		if auto:
			_tunnel_status_label.text = "点击创建后将自动连接隧道服务…"
	## 更新自检文案
	_update_self_check()


# ─────────────────────────── 加载 / 冷启动阶梯 ───────────────────────────

func _show_load_view(reason: String) -> void:
	if _current_view == "load":
		return
	_switch_view("load")
	if reason.is_empty():
		_load_label.text = "正在连接服务器大厅…"
	else:
		_load_label.text = "无法连接大厅服务"
	_load_retry_btn.visible = not reason.is_empty()
	_load_fallback_btn.visible = not reason.is_empty()
	_update_load_stage(0)


## 方案 §4.4 的四段文案（stage 0..3）。
func _update_load_stage(stage: int) -> void:
	if _load_label == null:
		return
	var texts: Array[String] = [
		"正在连接服务器大厅…",
		"正在唤醒大厅服务（免费服务首次访问较慢，请稍候）…",
		"仍在唤醒中，最长可能需要 1 分钟…",
		"网络似乎不通畅，请检查网络后重试",
	]
	if stage >= 0 and stage < texts.size():
		_load_label.text = texts[stage]
		## 前三档只提示"仍在唤醒"，第 4 档起才给可操作按钮（方案 §4.4 阶梯）。
		var actionable: bool = stage >= 3
		_load_retry_btn.visible = actionable
		_load_fallback_btn.visible = actionable


## 超时后大厅脚本也会调它；收到 rooms_received 时自动隐藏。
func _hide_load_view() -> void:
	if _current_view == "load":
		_switch_view("list")


# ─────────────────────────── UI 构建 ───────────────────────────

func _build_ui() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_views["list"] = _build_list_view()
	_views["create"] = _build_create_view()
	_views["load"] = _build_load_view()
	for key: String in _views.keys():
		var v: Control = _views[key]
		v.visible = false
		add_child(v)


func _build_list_view() -> Control:
	var root := VBoxContainer.new()
	root.name = "ListView"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.offset_left = 12.0
	root.offset_top = 12.0
	root.offset_right = -12.0
	root.offset_bottom = -12.0
	root.add_theme_constant_override("separation", 10)

	var title := Label.new()
	title.text = "在线房间"
	title.add_theme_color_override("font_color", COLOR_TITLE)
	root.add_child(title)

	## 状态行：大厅延迟 + 上次刷新时刻（2026-11-24）。
	## 地址输入已移除（玩家不会去改服务器地址），省下的高度让列表卡片更宽松。
	var status_row := HBoxContainer.new()
	status_row.add_theme_constant_override("separation", 16)
	root.add_child(status_row)
	_latency_label = Label.new()
	_latency_label.name = "LatencyLabel"
	_latency_label.text = "大厅延迟：—"
	_latency_label.tooltip_text = "到大厅服务器的往返时间（每次刷新房间列表时测量）"
	_latency_label.add_theme_color_override("font_color", COLOR_HINT)
	status_row.add_child(_latency_label)
	_last_update_label = Label.new()
	_last_update_label.name = "LastUpdateLabel"
	_last_update_label.text = "上次更新：—"
	_last_update_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_last_update_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_last_update_label.add_theme_color_override("font_color", COLOR_HINT)
	status_row.add_child(_last_update_label)

	## 列表卡片：深底 + 1px 亮边（与房间页的卡片同款）。
	## 有房间 → 内部滚动列表；没房间 → 居中空态，不再是一行字顶在大片空白上。
	var card := PanelContainer.new()
	card.name = "RoomListCard"
	card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_style_list_card(card)
	root.add_child(card)

	_room_scroll = ScrollContainer.new()
	_room_scroll.name = "RoomScroll"
	_room_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	card.add_child(_room_scroll)

	_room_list = VBoxContainer.new()
	_room_list.name = "RoomList"
	_room_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_room_list.add_theme_constant_override("separation", 8)
	_room_scroll.add_child(_room_list)

	_empty_box = CenterContainer.new()
	_empty_box.name = "EmptyBox"
	_empty_box.visible = false
	card.add_child(_empty_box)
	_empty_label = Label.new()
	_empty_label.text = "现在没有房间。\n点下面「创建房间」，或稍后刷新。"
	_empty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_label.add_theme_color_override("font_color", COLOR_HINT)
	_empty_box.add_child(_empty_label)

	_list_status = Label.new()
	_list_status.name = "ListStatus"
	_list_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root.add_child(_list_status)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 10)
	root.add_child(btn_row)

	_refresh_btn = Button.new()
	_refresh_btn.text = "刷新"
	_refresh_btn.custom_minimum_size = Vector2(0, 52)
	_refresh_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_refresh_btn.pressed.connect(_on_refresh_pressed)
	btn_row.add_child(_refresh_btn)

	_create_btn = Button.new()
	_create_btn.text = "创建房间"
	_create_btn.custom_minimum_size = Vector2(0, 52)
	_create_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_create_btn.pressed.connect(show_create)
	btn_row.add_child(_create_btn)
	return root


## 列表卡片皮肤（与联机房间页的卡片同款：半透明深底 + 1px 亮边）。
func _style_list_card(panel: PanelContainer) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.03, 0.04, 0.06, 0.52)
	sb.border_color = Color(1, 1, 1, 0.15)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 14.0
	sb.content_margin_right = 14.0
	sb.content_margin_top = 12.0
	sb.content_margin_bottom = 12.0
	panel.add_theme_stylebox_override("panel", sb)


func _build_create_view() -> Control:
	## ★2026-11-24 用户实测：正文放大后这张表单比可视区高，要往下滑才看得到「创建房间」。
	## 现在把**按钮固定在视图底部**（不随表单滚动），中间的说明也压成一行 24 号 ——
	## 自动穿透模式下整页不用滚动就能看到主按钮；手动穿透模式多两行，只有表单区滚动。
	var root := VBoxContainer.new()
	root.name = "CreateView"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.offset_left = 12.0
	root.offset_top = 12.0
	root.offset_right = -12.0
	root.offset_bottom = -12.0
	root.add_theme_constant_override("separation", 10)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root.add_child(scroll)

	var form := VBoxContainer.new()
	form.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	form.add_theme_constant_override("separation", 10)
	scroll.add_child(form)

	var title := Label.new()
	title.text = "创建互联网房间"
	title.add_theme_color_override("font_color", COLOR_TITLE)
	form.add_child(title)

	var name_row := HBoxContainer.new()
	name_row.add_theme_constant_override("separation", 10)
	form.add_child(name_row)
	var name_tag := Label.new()
	name_tag.text = "房间名称"
	name_row.add_child(name_tag)
	_room_name_edit = LineEdit.new()
	_room_name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_room_name_edit.max_length = 32
	name_row.add_child(_room_name_edit)

	## 自动穿透（路线二）：勾选后游戏内置隧道客户端自动连中继，房主无需手动配置穿透。
	var seats := Label.new()
	seats.text = "人数上限"
	name_row.add_child(seats)
	capacity = SpinBox.new()
	capacity.min_value = 2
	capacity.max_value = Net.MAX_CLIENTS
	capacity.value = Net.MAX_CLIENTS
	capacity.custom_minimum_size.x = 124
	name_row.add_child(capacity)
	_auto_tunnel_check = CheckBox.new()
	_auto_tunnel_check.text = "自动穿透（推荐）"
	_auto_tunnel_check.button_pressed = true
	_auto_tunnel_check.pressed.connect(_on_auto_tunnel_toggled)
	form.add_child(_auto_tunnel_check)

	## 隧道状态：自动模式下展示连接进度（由大厅脚本调 set_tunnel_status 更新）。
	_tunnel_status_label = Label.new()
	_tunnel_status_label.name = "TunnelStatus"
	_tunnel_status_label.add_theme_color_override("font_color", COLOR_HINT)
	form.add_child(_tunnel_status_label)

	## 手动穿透地址 / 端口（方案 §2.3 A1，自动模式时隐藏）。
	_tunnel_addr_row = HBoxContainer.new()
	_tunnel_addr_row.add_theme_constant_override("separation", 10)
	form.add_child(_tunnel_addr_row)
	var tunnel_tag := Label.new()
	tunnel_tag.text = "穿透地址"
	_tunnel_addr_row.add_child(tunnel_tag)
	_tunnel_addr_edit = LineEdit.new()
	_tunnel_addr_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tunnel_addr_edit.max_length = 253
	_tunnel_addr_edit.placeholder_text = "如 8.138.99.96 或 xxx.playit.gg"
	_tunnel_addr_row.add_child(_tunnel_addr_edit)

	_tunnel_port_row = HBoxContainer.new()
	_tunnel_port_row.add_theme_constant_override("separation", 10)
	form.add_child(_tunnel_port_row)
	var tunnel_port_tag := Label.new()
	tunnel_port_tag.text = "穿透端口"
	_tunnel_port_row.add_child(tunnel_port_tag)
	_tunnel_port_edit = SpinBox.new()
	_tunnel_port_edit.min_value = 1.0
	_tunnel_port_edit.max_value = 65535.0
	_tunnel_port_edit.value = 27015.0
	_tunnel_port_row.add_child(_tunnel_port_edit)
	var tunnel_port_hint := Label.new()
	tunnel_port_hint.text = "穿透客户端分配的公网端口"
	tunnel_port_hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tunnel_port_hint.add_theme_color_override("font_color", COLOR_HINT)
	_tunnel_port_row.add_child(tunnel_port_hint)

	## 初始状态：自动模式 → 隐藏手动行。
	_on_auto_tunnel_toggled()

	_self_check_label = Label.new()
	_self_check_label.name = "SelfCheck"
	_self_check_label.text = "连通性：点击创建后自动检测"
	_self_check_label.add_theme_color_override("font_color", COLOR_HINT)
	form.add_child(_self_check_label)

	_create_status = Label.new()
	_create_status.name = "CreateStatus"
	_create_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	form.add_child(_create_status)

	var hint := Label.new()
	hint.name = "CreateHint"
	hint.text = "房间会注册到大厅，好友在列表里一键加入。"
	hint.add_theme_color_override("font_color", COLOR_HINT)
	form.add_child(hint)

	## 按钮固定在底部：无论表单多长，「创建房间」都不用滚动就能点到。
	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 10)
	root.add_child(btn_row)
	var cancel := Button.new()
	cancel.text = "返回列表"
	cancel.custom_minimum_size = Vector2(0, 52)
	cancel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cancel.pressed.connect(show_list)
	btn_row.add_child(cancel)
	_confirm_create_btn = Button.new()
	_confirm_create_btn.text = "创建房间"
	_confirm_create_btn.custom_minimum_size = Vector2(0, 52)
	_confirm_create_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_confirm_create_btn.pressed.connect(_on_confirm_create)
	btn_row.add_child(_confirm_create_btn)
	return root


func _build_load_view() -> Control:
	var root := VBoxContainer.new()
	root.name = "LoadView"
	root.alignment = BoxContainer.ALIGNMENT_CENTER
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.offset_left = 12.0
	root.offset_top = 12.0
	root.offset_right = -12.0
	root.offset_bottom = -12.0
	root.add_theme_constant_override("separation", 12)

	_load_label = Label.new()
	_load_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_load_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root.add_child(_load_label)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 8)
	root.add_child(btn_row)
	_load_retry_btn = Button.new()
	_load_retry_btn.text = "重试"
	_load_retry_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_load_retry_btn.visible = false
	_load_retry_btn.pressed.connect(_on_refresh_pressed)
	btn_row.add_child(_load_retry_btn)
	_load_fallback_btn = Button.new()
	_load_fallback_btn.text = "改用直连 IP"
	_load_fallback_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_load_fallback_btn.visible = false
	_load_fallback_btn.pressed.connect(func() -> void: closed.emit())
	btn_row.add_child(_load_fallback_btn)
	return root


func _on_refresh_pressed() -> void:
	_switch_view("list")
	_refresh_now()


func _switch_view(name: String) -> void:
	_current_view = name
	for key: String in _views.keys():
		var v: Control = _views[key]
		v.visible = (key == name)


func _set_status(label: Label, text: String, color: Color) -> void:
	if label == null:
		return
	label.text = text
	label.add_theme_color_override("font_color", color)


func _empty_style(label: Label) -> void:
	Global.apply_ui_font(label, 36)
	Global.apply_text_shadow(label)


## 字号与字体统一（页内标题 48 / 正文 36 / 辅助 24，均为 12 的整倍）。
func _apply_fonts() -> void:
	for node: Node in find_children("*", "Control", true, false):
		if node is Label:
			var l := node as Label
			var is_title: bool = l.name == "Title" or l.text in ["在线房间", "创建互联网房间"]
			var is_small: bool = l.name in ["LatencyLabel", "LastUpdateLabel", "ListStatus",
				"SelfCheck", "TunnelStatus", "CreateStatus", "CreateHint"]
			Global.apply_ui_font(l, 48 if is_title else (24 if is_small else 36))
			if not is_title:
				Global.apply_text_shadow(l)
		elif node is BaseButton:
			(node as BaseButton).add_theme_font_size_override("font_size", 36)
		elif node is LineEdit:
			(node as LineEdit).add_theme_font_size_override("font_size", 36)
