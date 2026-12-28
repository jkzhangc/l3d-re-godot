extends Node

## 独立回环回归，不改用户配置、不加载地图、不访问互联网服务。
## 入口：godot --headless --path <项目目录> res://tools/net_room_settings_check.tscn
## 真实 ENet/握手/设置/切图协议；仅替换最终场景加载与大厅联网发现、装饰初始化。
const LOBBY_SCENE := preload("res://scene/network_lobby.tscn")
const TIMEOUT_MSEC := 5000


class TestNet extends "res://script/network_manager.gd":
	var visited_scenes: Array[String] = []

	func _ready() -> void:
		set_process(false)
		upnp_enabled = false

	func _create_peer() -> MultiplayerPeer:
		var peer := ENetMultiplayerPeer.new()
		peer.set_bind_ip("127.0.0.1")
		return peer

	func _change_scene_safely(scene_path: String) -> void:
		visited_scenes.append(scene_path)


class TestLobby extends "res://script/network_lobby.gd":
	func _setup_connection_tabs() -> void:
		pass

	func _can_save_name_preference() -> bool:
		return false


var _apis: Array[SceneMultiplayer] = []
var _nets: Array[TestNet] = []
var _lobbies: Array[TestLobby] = []
var _checks := 0
var _failures := 0
var _old_poll := true
var _old_max_fps := 0
var _started_msec := 0
var _finished := false


func _ready() -> void:
	_old_poll = get_tree().multiplayer_poll
	_old_max_fps = Engine.max_fps
	get_tree().multiplayer_poll = false
	Engine.max_fps = 120
	_started_msec = Time.get_ticks_msec()
	call_deferred("_run")


func _process(_delta: float) -> void:
	if not _finished and Time.get_ticks_msec() - _started_msec > 30000:
		_check(false, "回归总超时")
		_finish()


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
	print("NET_ROOM_SETTINGS_CHECK %s %s" % ["PASS" if ok else "FAIL", label])


func _frame() -> void:
	await get_tree().process_frame
	if _finished:
		return
	for api: SceneMultiplayer in _apis:
		var err: Error = api.poll()
		if err != OK:
			_check(false, "回环 poll 失败：%s" % error_string(err))
			_finish()
			return


func _wait_until(condition: Callable, label: String) -> bool:
	var deadline := Time.get_ticks_msec() + TIMEOUT_MSEC
	while not condition.call() and Time.get_ticks_msec() < deadline and not _finished:
		await _frame()
	var ok: bool = not _finished and bool(condition.call())
	_check(ok, label)
	return ok


func _make_net(label: String) -> TestNet:
	var branch := Node.new()
	branch.name = label
	add_child(branch)
	var api := SceneMultiplayer.new()
	get_tree().set_multiplayer(api, branch.get_path())
	_apis.append(api)
	var instance := TestNet.new()
	instance.name = "Net"
	branch.add_child(instance)
	_nets.append(instance)
	return instance


func _make_lobby(connection: TestNet) -> TestLobby:
	var lobby := LOBBY_SCENE.instantiate() as Control
	lobby.set_script(TestLobby)
	var test_lobby := lobby as TestLobby
	test_lobby.net = connection
	add_child(test_lobby)
	_lobbies.append(test_lobby)
	return test_lobby


func _run() -> void:
	var host := _make_net("Host")
	var host_ui := _make_lobby(host)
	await _frame()
	_check(host.PROTOCOL_VERSION == "l3d_main_v8_lobby", "准备和聊天协议版本")
	_check(not host.friendly_fire_enabled and host.hazard_hurts_players_enabled, "默认友伤关、环境伤害开")
	_check(not host.set_host_friendly_fire_enabled(true) and not host.set_host_hazard_hurts_players_enabled(false), "离线无权修改房间")
	host_ui.host_port_edit.min_value = 0
	host_ui.host_port_edit.value = 0
	host_ui.upnp_check.button_pressed = false
	host_ui._on_create_pressed()
	_check(host_ui._picker.kind == "room", "直连建房填写房名和人数")
	host_ui._picker._name.text = "回环测试"
	host_ui._picker._capacity.value = 3
	host_ui._picker._confirm_room()
	_check(host_ui._picker.kind == "campaign" and not host.has_network(), "建房选择战役前不监听")
	host_ui._picker._chapters.get_child(1).pressed.emit()
	_check(host_ui._picker.kind == "character" and not host.has_network(), "战役确认后进入选角")
	host_ui._picker._content.get_child(2).get_child(0).get_child(0).pressed.emit()
	await _frame()
	_check(host_ui._picker == null and host_ui.room_panel.visible and host.handshake_ok, "角色确认后才进入详情")
	_check(host.room_capacity == 3 and host.room_details.name == "回环测试", "人数与房名")
	host_ui.friendly_fire_check.button_pressed = true
	_check(host.friendly_fire_enabled and not host_ui.friendly_fire_check.disabled, "房主启用友伤")
	var err: Error
	var server: ENetMultiplayerPeer = host.multiplayer.multiplayer_peer as ENetMultiplayerPeer
	var port: int = server.get_host().get_local_port()
	var client := _make_net("Client")
	var client_ui := _make_lobby(client)
	err = client.join_game("127.0.0.1", port)
	_check(err == OK, "Client 发起真实回环加入")
	if err != OK or not await _wait_until(func() -> bool: return client.handshake_ok, "hello_ack 同步已开启房间"):
		_finish()
		return
	_check(client_ui._picker.kind == "character" and not client_ui.room_panel.visible, "加入后直达选角")
	client_ui._picker._content.get_child(2).get_child(0).get_child(1).pressed.emit()
	await _wait_until(func() -> bool: return client_ui._picker == null and client_ui.room_panel.visible, "Host 确认后进入详情")
	_check(client.room_details == host.room_details and client.room_capacity == 3, "房间快照")
	_check(not host.all_guests_ready() and host_ui.start_btn.disabled, "选角不等于准备")
	host_ui._on_start_pressed()
	_check(not host_ui._starting and host.active_scene_path.is_empty(), "房主未获全员准备不能提前开局")
	client_ui._chat_edit.text = "在线 [color=red] 测试"
	client_ui._send_chat()
	await _wait_until(func() -> bool: return host_ui._chat.get_parsed_text().contains("[color=red]"), "聊天按纯文字广播")
	client_ui._on_start_pressed()
	await _wait_until(func() -> bool: return host.all_guests_ready() and not host_ui.start_btn.disabled, "显式准备后可开始")
	host_ui._open_picker("campaign")
	host_ui._picker._chapters.get_child(2).pressed.emit()
	await _wait_until(func() -> bool: return client.room_details == host.room_details and not host.all_guests_ready(), "重选关卡清除准备并同步")
	_check(client_ui.room_info_label.text.contains(host.room_details.chapter), "客户端显示房主关卡")
	client_ui._open_picker("campaign")
	_check(client_ui._picker == null, "玩家不能打开选图页")
	client_ui._open_picker("character")
	client_ui._picker._content.get_child(2).get_child(0).get_child(0).pressed.emit()
	await _wait_until(func() -> bool: return client_ui._picker == null and host.get_player_character_path(1) == host.get_player_character_path(client.get_my_peer_id()), "重选自己角色并允许同角")
	_check(client.friendly_fire_enabled and client_ui.friendly_fire_check.button_pressed,
		"Client 握手后显示 Host 当前值")
	_check(client.hazard_hurts_players_enabled and client_ui.hazard_check.button_pressed,
		"Client 握手后同步「火焰/酸液伤玩家」= 开")
	_check(client_ui.friendly_fire_check.disabled and not client_ui._change_campaign.visible,
		"Client 不可改房间设置和战役")
	_check(not client.set_host_friendly_fire_enabled(false), "Client 调用 Host setter 被拒绝")
	client.friendly_fire_enabled = false
	client.room_settings(false, false)
	client_ui._on_friendly_fire_toggled(false)
	_check(client.friendly_fire_enabled and host.friendly_fire_enabled, "Client 直接赋值、本地伪同步及 UI 回调均不能改设置")
	host_ui.friendly_fire_check.button_pressed = false
	if not await _wait_until(func() -> bool: return not client.friendly_fire_enabled, "房主关闭后可靠广播到 Client"):
		_finish()
		return
	host_ui.friendly_fire_check.button_pressed = true
	if not await _wait_until(func() -> bool: return client.friendly_fire_enabled, "房主开启后可靠广播到 Client"):
		_finish()
		return
	## 第二项房间设置独立广播：关掉火海伤害，友伤不能被顺手改回去。
	host_ui.hazard_check.button_pressed = false
	if not await _wait_until(func() -> bool: return not client.hazard_hurts_players_enabled,
			"房主关闭「火焰/酸液伤玩家」后可靠广播到 Client"):
		_finish()
		return
	_check(client.friendly_fire_enabled and host.friendly_fire_enabled,
		"改火海开关不影响友伤（两项独立）")
	_check(not host_ui.hazard_check.disabled and host_ui.hazard_check.button_pressed == false,
		"房主侧火海开关已关闭且仍可操作")
	var late := _make_net("LateClient")
	var late_ui := _make_lobby(late)
	err = late.join_game("127.0.0.1", port)
	_check(err == OK, "晚加入 Client 发起连接")
	if err != OK or not await _wait_until(func() -> bool: return late.handshake_ok, "晚加入握手完成"):
		_finish()
		return
	_check(late.friendly_fire_enabled and late_ui.friendly_fire_check.button_pressed and late_ui.friendly_fire_check.disabled,
		"晚加入收到当前开关并只读显示")
	_check(not late.hazard_hurts_players_enabled and not late_ui.hazard_check.button_pressed,
		"晚加入收到「火焰/酸液伤玩家」= 关")
	_check(not host.all_guests_ready() and host.get_player_names().size() == host.room_capacity, "达到人数上限仍需等待晚加入玩家")
	late_ui._picker._content.get_child(2).get_child(0).get_child(1).pressed.emit()
	await _wait_until(func() -> bool: return late_ui._picker == null, "第三人选角完成")
	client_ui._on_start_pressed()
	late_ui._on_start_pressed()
	await _wait_until(func() -> bool: return host.all_guests_ready(), "三人全部就绪")
	var first_scene := host_ui._current_start_scene()
	var second_scene := "res://scene/network_lobby.tscn"
	host_ui._on_start_pressed()
	_check(host.lobby_locked and host_ui._starting, "开局锁定房间")
	if not await _wait_until(func() -> bool: return host.visited_scenes.size() == 1 and client.visited_scenes.size() == 1 and late.visited_scenes.size() == 1,
		"真实 start_game/ACK/commit/flush 完成，不加载地图"):
		_finish()
		return
	_check(host.friendly_fire_enabled and client.friendly_fire_enabled and late.friendly_fire_enabled,
		"开局后三端保持同一开启值")
	_check(not host.hazard_hurts_players_enabled and not client.hazard_hurts_players_enabled
		and not late.hazard_hurts_players_enabled, "开局后三端「火焰/酸液伤玩家」也保持一致")
	host.request_scene_change(second_scene)
	if not await _wait_until(func() -> bool: return host.visited_scenes.size() == 2 and client.visited_scenes.size() == 2 and late.visited_scenes.size() == 2,
		"经 request_scene_change 完成第二轮切图"):
		_finish()
		return
	_check(host.friendly_fire_enabled and client.friendly_fire_enabled and late.friendly_fire_enabled,
		"跨图不丢失友伤设置")
	# 未显式携带选项的旧内部调用必须沿用会话状态，不能被默认 false 覆盖。
	host.start_game.rpc(first_scene, "", null, Global.selected_difficulty)
	if not await _wait_until(func() -> bool: return host.visited_scenes.size() == 3 and client.visited_scenes.size() == 3 and late.visited_scenes.size() == 3,
		"省略可选设置参数的切图仍可完成"):
		_finish()
		return
	_check(host.friendly_fire_enabled and client.friendly_fire_enabled and late.friendly_fire_enabled,
		"省略设置参数时保留已同步房间值")
	for connection: TestNet in _nets:
		connection.leave()
	for index: int in range(_nets.size()):
		_check(not _nets[index].friendly_fire_enabled and _nets[index].room_details.is_empty()
			and _nets[index].ready_peers.is_empty(), "端 %d 离房清除房间" % index)
		_check(_nets[index].hazard_hurts_players_enabled, "端 %d 离房恢复火海默认开启" % index)
	client.room_settings(true, false)
	client.hello_ack(host.PROTOCOL_VERSION, {}, {}, true, false)
	client.start_game(first_scene, "", null, -1, true, false)
	_check(not client.friendly_fire_enabled and not client.handshake_ok and client.active_scene_path.is_empty(),
		"离房后在途/本地回调不能恢复旧房间设置")
	_check(client.hazard_hurts_players_enabled, "离房后在途包也不能把火海伤害改回关闭")
	err = host_ui._host_game_with_room_settings(0)
	_check(err == OK and not host.friendly_fire_enabled, "重新建房默认关闭，不继承上一房间")
	_finish()


func _finish() -> void:
	if _finished:
		return
	_finished = true
	for connection: TestNet in _nets:
		connection.leave()
	get_tree().multiplayer_poll = _old_poll
	Engine.max_fps = _old_max_fps
	print("NET_ROOM_SETTINGS_CHECK total=%d passed=%d failed=%d" % [_checks, _checks - _failures, _failures])
	get_tree().quit(1 if _failures > 0 or _checks != 56 else 0)
