extends Control

## 大厅界面（纯代码构建 UI，零场景依赖）。
##
## 设计目标不是好看，而是把"局域网为什么连不上"变成**看得见的信息**：
##   · 本机有几个 IP，哪个最可能对（朋友填错网卡是最高频的故障）
##   · 有没有自动发现到房间（收不到广播 = 广播被拦，直接改手动 IP）
##   · 连接卡在哪一步（传输层通了没 / 握手过了没 / 超时原因）
##
## 换成你自己的项目时，整个文件可以直接丢掉重写，
## 只要保留"调 Net.host_game / join_game / start_game"这三处即可。

const LAN_DISCOVERY := preload("res://script/lan_discovery.gd")
const LAN_UTIL := preload("res://script/lan_util.gd")
const GAME_SCENE := "res://scene/game.tscn"

var _state := "idle"   # idle / hosting / joining / joined / error

var _status_label: Label = null
var _panel_host: PanelContainer = null
var _panel_join: PanelContainer = null
var _panel_room: PanelContainer = null

var _host_name_edit: LineEdit = null
var _host_port_edit: LineEdit = null
var _ip_label: Label = null
var _host_info_label: Label = null
var _player_list_label: Label = null

var _room_list: VBoxContainer = null
var _discovery_hint: Label = null
var _manual_ip_edit: LineEdit = null
var _manual_port_edit: LineEdit = null
var _join_hint: Label = null


func _ready() -> void:
	_build_ui()
	_connect_net_signals()
	_start_discovery_listener()
	_refresh_state()
	_maybe_start_autotest()


## ── 自动化联机冒烟测试（可选，不影响正常使用）────────────────────
## 用命令行参数模拟"房主点了创建 + 点了开始"和"客户端点了加入"，
## 让两个进程在没有人工点击的情况下跑完整条链路：
##   开房 → 客户端连入 → 握手 → 房主切图 → 客户端切图 → ready → 世界快照 → 输入同步
## 用法见 tests/run_smoke.ps1。
func _maybe_start_autotest() -> void:
	var role := _autotest_arg("autotest")
	if role.is_empty():
		return
	var port := _autotest_arg("autotest-port").to_int()
	if port <= 0:
		port = 27099
	if role == "host":
		Net.player_name = "HOST"
		var err: int = Net.host_game(port)
		if err != OK:
			printerr("[AUTO] host 开房失败：%s" % error_string(err))
			get_tree().quit(2)
			return
		_state = "hosting"
		_refresh_state()
		print("[AUTO] host listening %d" % port)
		await get_tree().create_timer(1.2).timeout
		if not is_inside_tree():
			return
		print("[AUTO] host start_game")
		Net.start_game.rpc(GAME_SCENE)
	elif role == "client":
		Net.player_name = "CLIENT"
		var err: int = Net.join_game("127.0.0.1", port)
		if err != OK:
			printerr("[AUTO] client 连接失败：%s" % error_string(err))
			get_tree().quit(2)
			return
		_state = "joining"
		_refresh_state()
		print("[AUTO] client connecting 127.0.0.1:%d" % port)
	elif role == "lan-host":
		# 只验证广播：开房但不开始游戏，也不切场景。
		Net.player_name = "LANHOST"
		var err: int = Net.host_game(port)
		if err != OK:
			printerr("[AUTO] lan-host 开房失败：%s" % error_string(err))
			get_tree().quit(2)
			return
		var broadcast_error: String = Net.start_lan_broadcast("LAN 测试房")
		if not broadcast_error.is_empty():
			printerr("[AUTO] lan-host 广播启动失败：%s" % broadcast_error)
			get_tree().quit(1)
			return
		print("[AUTO] lan-host broadcasting port=%d" % port)
		await get_tree().create_timer(6.0).timeout
		if not is_inside_tree():
			return
		print("[AUTO] lan-host DONE")
		get_tree().quit(0)
	elif role == "lan-client":
		# 只验证发现：不 join，等 5 秒看列表里有没有房间。
		await get_tree().create_timer(5.0).timeout
		if not is_inside_tree():
			return
		var rooms := Net.get_lan_rooms()
		var first: Dictionary = rooms[0] if not rooms.is_empty() else {}
		var ok := not rooms.is_empty() and str(first.get("name", "")) == "LAN 测试房"
		print("[AUTO] lan-client %s rooms=%d first=%s/%s:%d" % [
			"PASS" if ok else "FAIL", rooms.size(), str(first.get("name", "-")),
			str(first.get("ip", "-")), int(first.get("port", 0))])
		get_tree().quit(0 if ok else 1)


func _autotest_arg(key: String) -> String:
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--%s=" % key):
			return arg.trim_prefix("--%s=" % key)
	return ""


func _exit_tree() -> void:
	# 刻意**不停止**发现服务：它挂在 Net 上，属于整个会话。
	# 大厅销毁（进游戏）后广播要继续，房间才会一直出现在别人的列表里。
	pass


# ---------------------------------------------------------------- UI 构建

func _build_ui() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var bg := ColorRect.new()
	bg.color = Color(0.055, 0.062, 0.075, 1.0)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 36)
	margin.add_theme_constant_override("margin_right", 36)
	margin.add_theme_constant_override("margin_top", 28)
	margin.add_theme_constant_override("margin_bottom", 24)
	add_child(margin)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 14)
	margin.add_child(column)

	var title := _make_label("局域网联机最小范例（Godot 4 / ENet / Host 权威）", 22)
	title.add_theme_color_override("font_color", Color(0.90, 0.93, 0.97))
	column.add_child(title)

	var subtitle := _make_label(
		"房主开房 → 客户端在列表里点一下（或手动填 IP）→ 房主点开始。"
		+ " 协议版本：" + Net.PROTOCOL_VERSION, 13)
	subtitle.add_theme_color_override("font_color", Color(0.55, 0.60, 0.68))
	column.add_child(subtitle)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 18)
	row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_child(row)

	row.add_child(_build_host_panel())
	row.add_child(_build_join_panel())

	_panel_room = _build_room_panel()
	column.add_child(_panel_room)

	_status_label = _make_label("就绪", 13)
	_status_label.add_theme_color_override("font_color", Color(0.62, 0.72, 0.85))
	column.add_child(_status_label)


func _build_host_panel() -> PanelContainer:
	_panel_host = PanelContainer.new()
	_panel_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	_panel_host.add_child(box)

	box.add_child(_make_label("① 我是房主", 16))

	box.add_child(_make_label("房间名", 12))
	_host_name_edit = LineEdit.new()
	var username := OS.get_environment("USERNAME")
	var default_room_name := "合作房间"
	if not username.is_empty():
		default_room_name = "%s 的房间" % username
	_host_name_edit.text = default_room_name
	box.add_child(_host_name_edit)

	box.add_child(_make_label("端口（UDP，需在防火墙放行）", 12))
	_host_port_edit = LineEdit.new()
	_host_port_edit.text = str(Net.DEFAULT_PORT)
	box.add_child(_host_port_edit)

	var host_button := Button.new()
	host_button.text = "创建房间"
	host_button.pressed.connect(_on_host_pressed)
	box.add_child(host_button)

	_ip_label = _make_label("", 12)
	_ip_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_ip_label.add_theme_color_override("font_color", Color(0.70, 0.82, 0.95))
	box.add_child(_ip_label)
	_refresh_local_ip_text()

	_host_info_label = _make_label("", 12)
	_host_info_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_host_info_label.add_theme_color_override("font_color", Color(0.62, 0.70, 0.80))
	box.add_child(_host_info_label)

	_player_list_label = _make_label("", 12)
	_player_list_label.add_theme_color_override("font_color", Color(0.72, 0.85, 0.72))
	box.add_child(_player_list_label)

	var start_button := Button.new()
	start_button.text = "开始游戏（通知所有客户端切图）"
	start_button.pressed.connect(_on_start_pressed)
	box.add_child(start_button)
	return _panel_host


func _build_join_panel() -> PanelContainer:
	_panel_join = PanelContainer.new()
	_panel_join.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	_panel_join.add_child(box)

	box.add_child(_make_label("② 我要加入", 16))

	_discovery_hint = _make_label("正在监听局域网广播…", 12)
	_discovery_hint.add_theme_color_override("font_color", Color(0.62, 0.70, 0.80))
	box.add_child(_discovery_hint)

	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(0, 180)
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(scroll)

	_room_list = VBoxContainer.new()
	_room_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_room_list.add_theme_constant_override("separation", 6)
	scroll.add_child(_room_list)

	box.add_child(_make_divider())
	box.add_child(_make_label("自动发现不可用时，手动填房主 IP", 12))

	var manual_row := HBoxContainer.new()
	manual_row.add_theme_constant_override("separation", 6)
	_manual_ip_edit = LineEdit.new()
	_manual_ip_edit.placeholder_text = "192.168.1.10"
	_manual_ip_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	manual_row.add_child(_manual_ip_edit)
	_manual_port_edit = LineEdit.new()
	_manual_port_edit.text = str(Net.DEFAULT_PORT)
	_manual_port_edit.custom_minimum_size = Vector2(76, 0)
	manual_row.add_child(_manual_port_edit)
	box.add_child(manual_row)

	var join_button := Button.new()
	join_button.text = "加入房间"
	join_button.pressed.connect(_on_join_pressed)
	box.add_child(join_button)

	_join_hint = _make_label("", 12)
	_join_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_join_hint.add_theme_color_override("font_color", Color(0.95, 0.72, 0.45))
	box.add_child(_join_hint)
	return _panel_join


func _build_room_panel() -> PanelContainer:
	var panel := PanelContainer.new()
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	panel.add_child(box)
	box.add_child(_make_label("调试要点（出现问题时先看这几条）", 13))
	var hint := _make_label(
		"· 两台机器必须在同一网段（前 3 段相同，如 192.168.1.x）\n"
		+ "· Windows 首次开房会弹防火墙授权，必须允许「专用网络」\n"
		+ "· 手机热点 / 访客 Wi-Fi 常开 AP 隔离，客户端之间收不到广播也连不上\n"
		+ "· 端口被占用时 create_server 直接失败，换端口即可\n"
		+ "· 版本号不一致会被直接断开，这是有意的（避免字段错位）", 12)
	hint.add_theme_color_override("font_color", Color(0.58, 0.64, 0.72))
	box.add_child(hint)
	return panel


func _make_label(text: String, font_size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", Color(0.82, 0.86, 0.90))
	return label


func _make_divider() -> Control:
	var divider := ColorRect.new()
	divider.color = Color(0.20, 0.22, 0.26, 1.0)
	divider.custom_minimum_size = Vector2(0, 1)
	return divider


# ---------------------------------------------------------------- 网络信号

func _connect_net_signals() -> void:
	Net.connection_failed.connect(_on_connection_failed)
	Net.connection_established.connect(_on_connection_established)
	Net.server_disconnected.connect(_on_server_disconnected)
	Net.handshake_completed.connect(_on_handshake_completed)
	Net.player_list_changed.connect(_on_player_list_changed)
	Net.lan_rooms_changed.connect(_on_rooms_changed)


func _on_connection_failed(reason: String) -> void:
	_state = "idle"
	_join_hint.text = reason
	_refresh_state()
	_start_discovery_listener()


func _on_connection_established() -> void:
	_join_hint.text = "传输层已连接，正在握手…（这一步失败最常见的原因是版本不一致）"


func _on_server_disconnected() -> void:
	_state = "idle"
	_join_hint.text = "与房主的连接已断开。"
	_refresh_state()
	_start_discovery_listener()


func _on_handshake_completed() -> void:
	if Net.is_host:
		_refresh_state()
		return
	_state = "joined"
	_join_hint.text = "已加入，等待房主开始游戏…"
	_refresh_state()


func _on_player_list_changed() -> void:
	_refresh_player_list()


# ---------------------------------------------------------------- 自动发现

func _start_discovery_listener() -> void:
	if _state == "hosting" or _state == "joined":
		return
	var error: String = Net.start_lan_listen()
	if error.is_empty():
		_discovery_hint.text = "正在监听局域网广播（UDP %d）…" % LAN_DISCOVERY.DISCOVERY_PORT
		_discovery_hint.add_theme_color_override("font_color", Color(0.62, 0.70, 0.80))
		# 列表可能已经有内容（Net 在大厅之外也一直在收），立刻补一次。
		_on_rooms_changed(Net.get_lan_rooms())
	else:
		_discovery_hint.text = error
		_discovery_hint.add_theme_color_override("font_color", Color(0.95, 0.65, 0.40))


func _on_rooms_changed(rooms: Array) -> void:
	for child: Node in _room_list.get_children():
		_room_list.remove_child(child)
		child.queue_free()
	if rooms.is_empty():
		var empty := _make_label("（还没发现房间。若房主已开房，请让他在防火墙里放行，或手动填 IP）", 12)
		empty.add_theme_color_override("font_color", Color(0.50, 0.55, 0.62))
		_room_list.add_child(empty)
		return
	for room: Dictionary in rooms:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		var text := "%s    %s:%d    %d/%d 人" % [
			str(room.get("name", "房间")), str(room.get("ip", "?")),
			int(room.get("port", 0)), int(room.get("players", 0)), int(room.get("max", 4))]
		var label := _make_label(text, 13)
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(label)
		var button := Button.new()
		button.text = "加入"
		button.pressed.connect(_on_room_join_pressed.bind(str(room.get("ip", "")), int(room.get("port", 0))))
		row.add_child(button)
		_room_list.add_child(row)


# 发现服务的 poll 在 Net._process 里跑（会话级），大厅不需要每帧驱动它。


# ---------------------------------------------------------------- 按钮

func _on_host_pressed() -> void:
	var port := _host_port_edit.text.strip_edges().to_int()
	if port <= 1024 or port > 65535:
		_status_label.text = "端口需在 1025~65535 之间（1024 以下需要管理员权限）。"
		return
	Net.player_name = _host_name_edit.text.strip_edges()
	if Net.player_name.is_empty():
		Net.player_name = "房主"
	var err: int = Net.host_game(port)
	if err != OK:
		_status_label.text = "开房失败：%s（端口 %d 可能被占用，换一个试试）" % [error_string(err), port]
		return
	_state = "hosting"
	# 房主不监听 27016（只发不收），所以同一台机器还能再开一个客户端进程做调试。
	var broadcast_error: String = Net.start_lan_broadcast(_host_name_edit.text.strip_edges())
	_host_info_label.text = "" if broadcast_error.is_empty() else ("自动发现不可用：" + broadcast_error + "（不影响手动 IP 直连）")
	_status_label.text = "房间已创建，监听 UDP %d。等待客户端加入…" % port
	_refresh_state()


func _on_start_pressed() -> void:
	if not Net.is_host or not Net.handshake_ok:
		return
	_status_label.text = "正在通知所有客户端切换场景…"
	Net.start_game.rpc(GAME_SCENE)


func _on_join_pressed() -> void:
	var ip := _manual_ip_edit.text.strip_edges()
	var port := _manual_port_edit.text.strip_edges().to_int()
	if ip.is_empty():
		_join_hint.text = "请填写房主 IP（房主界面左侧会显示本机局域网地址）。"
		return
	if port <= 0:
		port = Net.DEFAULT_PORT
	_begin_join(ip, port)


func _on_room_join_pressed(ip: String, port: int) -> void:
	_begin_join(ip, port)


func _begin_join(ip: String, port: int) -> void:
	_state = "joining"
	_join_hint.text = "正在连接 %s:%d…（最多等 5 秒）" % [ip, port]
	# Net.join_game 内部会先 leave()，监听已经在 leave() 里停掉了。
	Net.player_name = "玩家"
	var err: int = Net.join_game(ip, port)
	if err != OK:
		_state = "idle"
		_join_hint.text = "发起连接失败：%s" % error_string(err)
		_refresh_state()
		return
	_refresh_state()


# ---------------------------------------------------------------- 状态刷新

func _refresh_state() -> void:
	# 分状态显示面板：
	#   idle     两个面板都显示（可以开房也可以加入）
	#   hosting  只显示房主面板（里面有 IP、人数、开始按钮）
	#   joining / joined  只显示加入面板（里面有连接进展和错误原因）
	_panel_host.visible = _state == "idle" or _state == "hosting"
	_panel_join.visible = _state == "idle" or _state == "joining" or _state == "joined"
	_panel_room.visible = _state != "hosting"
	if _state == "hosting":
		_refresh_player_list()


func _refresh_local_ip_text() -> void:
	var addresses := LAN_UTIL.get_lan_ipv4_list()
	if addresses.is_empty():
		_ip_label.text = "未检测到局域网 IP。请检查是否连上了 Wi-Fi / 网线（ipconfig / ifconfig 查看）。"
		return
	var lines: PackedStringArray = []
	lines.append("本机局域网地址（把这个报给朋友，首选第一行）：")
	for index: int in range(addresses.size()):
		lines.append("  %d) %s%s" % [index + 1, addresses[index], "  ← 首选" if index == 0 else ""])
	_ip_label.text = "\n".join(lines)


func _refresh_player_list() -> void:
	if not Net.is_host:
		return
	var names := Net.get_player_names()
	var lines: PackedStringArray = []
	lines.append("已加入 %d/%d 人：" % [names.size(), Net.MAX_CLIENTS])
	for peer_id: int in Net.get_peer_ids():
		var tag := "（你）" if peer_id == Net.my_peer_id else ""
		lines.append("  %dP  %s%s" % [peer_id, Net.get_player_name(peer_id), tag])
	_player_list_label.text = "\n".join(lines)
