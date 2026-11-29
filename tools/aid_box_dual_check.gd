extends Node2D

## 主代理串行运行 tools/run_aid_box_dual_check.py；此处不启动战役。
## 真实 Net host/join、request_pickup、Host 事务、world_snapshot、item_use_presentation 全部保留。
## 当前生产可靠世界 RPC 名为 world_snapshot（不是旧称 sync_world）。
## 只截断 World/Player 自动生命周期和收藏落盘；实体、座位和地面物由测试搭建。
## 矿泉水只断言 Host TP 结算与 Client 真实反馈；生产公开快照没有 TP 字段，不声称 TP 已回灌。
const AID: ItemData = preload("res://object/item_aid_box.tres")
const SPRAY: ItemData = preload("res://object/item_first_aid_spray.tres")
const ENERGY: ItemData = preload("res://object/item_mineralwater.tres")
const PICKUP: PackedScene = preload("res://object/healing_pickup.tscn")
const CASES: Array[String] = ["空槽发放", "全员满槽", "全员不兼容", "混合槽位", "能量反馈"]


class TestWorld extends "res://script/network_world.gd":
	# 不覆盖待测结算、快照构建/应用、任何生产 RPC 或发送函数。
	func _ready() -> void:
		net = get_node("/root/Net")
		set_process(false)
		set_physics_process(false)
		# 不引入无关剧情 flags；_initial_world_received 必须由真实首个快照置位。
		_quest_flags_synced = true

	func _exit_tree() -> void:
		pass


class QuietState extends "res://script/player_state.gd":
	var acquisitions: Array[String] = []

	# 唯一数据层替换点：收藏解锁会写真实 config，故只记录获取次数。
	func mark_acquired(item: Resource) -> void:
		acquisitions.append(str(item.get("item_id")))


class TestPlayer extends "res://script/player.gd":
	var feedback: Array[Dictionary] = []

	func _ready() -> void:
		_remote_interp = NETWORK_SNAPSHOT_INTERP.new(NETWORK_RENDER_DELAY, NETWORK_MAX_RENDER_DELAY)
		set_process(false)
		set_physics_process(false)

	# 仅做旁路观测，然后调用完整生产表现；不替换 World RPC 接收函数或闪光/声音。
	func play_network_item_use_feedback(item: ItemData) -> void:
		var state: PlayerState = Players.get_state_for_entity(self)
		var hp_before: float = current_hp
		var tp_before: int = state.current_tp
		super.play_network_item_use_feedback(item)
		var flash: ColorRect = Global.get("_item_flash_rect") as ColorRect
		feedback.append({"id": item.item_id, "local": Players.get_local_entity() == self,
			"hp_unchanged": is_equal_approx(hp_before, current_hp),
			"tp_unchanged": tp_before == state.current_tp,
			"flash": is_instance_valid(flash) and flash.visible,
			"flash_color": flash.color if is_instance_valid(flash) else Color.TRANSPARENT})


var _host: bool = false
var _client_id: int = 0
var _case: int = -1
var _checks: int = 0
var _failed: bool = false
var _closing: bool = false
var _deadline: int = 0
var _phase: String = "启动"
var _submitted: bool = false
var _case_done: bool = false
var _feedback_before: int = 0
var _sent_before: int = 0
var _epoch_before: int = 0
var _world: TestWorld
var _actors: Node2D
var _ground: Node2D
var _stats: Node
var _persistent_before: Dictionary = {}
var _stats_before: Dictionary = {}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_deadline = Time.get_ticks_msec() + 65000
	call_deferred("_start")


func _process(_delta: float) -> void:
	if not _failed and not _closing and Time.get_ticks_msec() >= _deadline:
		_fail("总 deadline 到期")


func _start() -> void:
	var port: int = 0
	for arg: String in OS.get_cmdline_user_args():
		if arg == "--role=host":
			_host = true
		elif arg.begins_with("--port="):
			port = int(arg.trim_prefix("--port="))
	if not _check(port > 0 and port <= 65535, "runner 提供动态 UDP 端口"):
		return
	_persistent_before = _persistent_snapshot()
	_stats_before = {"play": Global.play_stats.duplicate(true),
		"speedrun": Global.speedrun_records.duplicate(true),
		"timed": Global.timed_records.duplicate(true)}
	Global.set("_run_active", false)
	Global.set("_run_recorded", true)
	Director.process_mode = Node.PROCESS_MODE_DISABLED
	TimedChallenge.process_mode = Node.PROCESS_MODE_DISABLED
	ChapterStats.set("_campaign_clock_running", false)
	ChapterStats.process_mode = Node.PROCESS_MODE_DISABLED
	# record_healing_item 后紧接成就写盘；摘下统计入口，不能仅关闭它的 process。
	_stats = get_node("/root/ChapterStats")
	get_tree().root.remove_child(_stats)
	Net.upnp_enabled = false
	Net.player_name = "AidBoxHost" if _host else "AidBoxClient"
	_phase = "真实 ENet 握手"
	if _host:
		if _check(Net.host_game(port) == OK, "创建真实 ENet Host"):
			print("AID_BOX_DUAL_HOST_READY")
	else:
		Net.handshake_completed.connect(_on_handshake, CONNECT_ONE_SHOT)
		_check(Net.join_game("127.0.0.1", port) == OK, "加入真实 ENet Host")


func _on_handshake() -> void:
	if _check(Net.handshake_ok and Net.is_online_session() and int(Net.my_peer_id) > 1,
			"Client 完成生产 hello/hello_ack，不伪造 Net"):
		client_ready.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func client_ready() -> void:
	if not _host or _client_id != 0:
		return
	_client_id = multiplayer.get_remote_sender_id()
	if not _check(_client_id > 1 and Net.get_peer_ids().has(_client_id)
			and Net.get_player_names().has(_client_id), "Host 已有真实握手玩家记录"):
		return
	_make_fixture()
	prepare_fixture.rpc_id(_client_id, _client_id)


@rpc("authority", "call_remote", "reliable")
func prepare_fixture(client_id: int) -> void:
	if _host or _client_id != 0:
		return
	_client_id = client_id
	if not _check(client_id == int(Net.my_peer_id), "双端按真实 peer_id 绑定座位"):
		return
	_make_fixture()
	fixture_ready.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func fixture_ready() -> void:
	if _host and multiplayer.get_remote_sender_id() == _client_id and _case == -1:
		_world._ready_client_peers[_client_id] = true
		call_deferred("_run_host")


func _make_fixture() -> void:
	Players.clear_seats()
	_actors = Node2D.new()
	_actors.name = "DecorLayer"
	add_child(_actors)
	_ground = Node2D.new()
	_ground.name = "GroundLayer"
	_ground.process_mode = Node.PROCESS_MODE_DISABLED
	add_child(_ground)
	_world = TestWorld.new()
	_world.name = "NetworkWorld"
	add_child(_world)
	for peer_id: int in [1, _client_id]:
		var state := QuietState.new()
		var character := CharacterData.new()
		character.max_hp = 500
		character.max_tp = 500
		character.nursing = true
		state.character = character
		state.character_path = ""
		state.owner_peer_id = peer_id
		state.current_hp = _expected_hp(peer_id)
		state.current_tp = 11 if peer_id == 1 else 7
		var seat_index: int = Players.add_seat(state)
		var body := TestPlayer.new()
		body.name = "Peer%d" % peer_id
		body.current_character = character
		body.max_hp = 500.0
		body.current_hp = state.current_hp
		body.position = Vector2(96.0, 96.0)
		body.configure_network_entity(peer_id, peer_id)
		body.network_local_player = peer_id == int(Net.my_peer_id)
		var sprite := Sprite2D.new()
		sprite.name = "Sprite2D"
		body.add_child(sprite)
		var timer := Timer.new()
		timer.name = "AnimationTimer"
		body.add_child(timer)
		_actors.add_child(body)
		Players.register_entity(body, seat_index)
		_world._players[peer_id] = {"node": body, "state": state,
			"input": Vector2.ZERO, "moving": false, "walking": false}
	Players.set_local_entity(_body(int(Net.my_peer_id)))
	_check(not _world._initial_world_received, "测试不预置初始世界已收到标记")


func _run_host() -> void:
	for index: int in range(CASES.size()):
		_case = index
		_phase = CASES[index]
		_submitted = false
		_case_done = false
		_configure_case()
		# 基线和地面物同样用生产可靠世界快照抵达 Client。
		_world._broadcast_reliable_world_snapshot()
		_sent_before = _world._auto_world_snapshot_sent_count
		_epoch_before = _world._snapshot_epoch
		offer_case.rpc_id(_client_id, index, _epoch_before)
		var got_request: Callable = func() -> bool: return _submitted
		if not await _wait_for(got_request, "Host 接收同帧双请求后的可靠屏障"):
			return
		_check_inventory()
		_check_pickup_result()
		_check(_world._auto_world_snapshot_sent_count == _sent_before + (1 if _success() else 0),
			"同帧重复请求最多触发一次可靠世界广播；拒绝不广播")
		_check(_world._snapshot_epoch == _epoch_before + (2 if _success() else 0),
			"成功只发一轮 pickup_snapshot 加 world_snapshot")
		var acquired: QuietState = _state(_client_id) as QuietState
		var expected_acquisitions: Array[String] = []
		if _success():
			expected_acquisitions.append(ENERGY.item_id if index == 4 else AID.item_id)
		_check(acquired.acquisitions == expected_acquisitions, "成功仅记一次获取；拒绝不记账")
		_check(_body(1).feedback.is_empty() and _body(_client_id).feedback.is_empty()
			and Global.get("_item_flash_rect") == null, "Host 不替 Client 闪屏，不伪造反馈到达")
		if index == 4:
			_check(_state(_client_id).current_tp == mini(7 + ENERGY.tp_restore, 500)
				and _state(1).current_tp == 11, "能量只在真实 Host 拾取者座位结算一次")
		settled.rpc_id(_client_id, index, _world._snapshot_epoch)
		var got_completion: Callable = func() -> bool: return _case_done
		if not await _wait_for(got_completion, "Client 检查反馈与可靠库存纠偏"):
			return
		_check_isolation()
	if not _failed:
		finish.rpc_id(_client_id)


func _configure_case() -> void:
	for node: Node in _ground.get_children():
		node.free()
	_world._pickups.clear()
	for peer_id: int in [1, _client_id]:
		var state: QuietState = _state(peer_id) as QuietState
		state.acquisitions.clear()
		state.healing_item = null
		state.healing_item_count = 0
		if _case == 1:
			state.healing_item = SPRAY
			state.healing_item_count = Players.spray_per_seat_cap()
		elif _case == 2 or (_case == 3 and peer_id == 1):
			state.healing_item = AID
			state.healing_item_count = 1
		elif _case == 3:
			state.healing_item = SPRAY
			state.healing_item_count = Players.spray_per_seat_cap() - 1
	var pickup: Node2D = PICKUP.instantiate() as Node2D
	pickup.name = "CasePickup%d" % _case
	pickup.set("cap_exempt", true)
	pickup.set("hold_indicator_enabled", false)
	pickup.set("item", ENERGY if _case == 4 else AID)
	pickup.position = Vector2(96.0, 96.0)
	_ground.add_child(pickup)
	pickup.call("configure_network_pickup", _pickup_id())
	_world._pickups[_pickup_id()] = pickup


@rpc("authority", "call_remote", "reliable")
func offer_case(index: int, epoch: int) -> void:
	if _host or index != _case + 1:
		_fail("Client 用例顺序错误")
		return
	_case = index
	_phase = CASES[index]
	_check(_world._initial_world_received and _world._last_reliable_world_epoch == epoch,
		"Client 已经收到真实可靠基线 world_snapshot")
	_check(_world._pickups.has(_pickup_id()), "真实快照创建 Client 地面物镜像")
	_feedback_before = _body(_client_id).feedback.size()
	var frame: int = Engine.get_process_frames()
	_world.request_pickup(_pickup_id(), _body(_client_id).global_position)
	_world.request_pickup(_pickup_id(), _body(_client_id).global_position)
	# 此后无本地结算、无手填结果；Host 屏障排在两个生产请求之后，同一可靠 channel 0。
	_check(_body(_client_id).feedback.size() == _feedback_before,
		"Client 提交请求时没有本地偷播使用表现")
	submitted.rpc_id(1, index, frame, Engine.get_process_frames())


@rpc("any_peer", "call_remote", "reliable")
func submitted(index: int, first_frame: int, last_frame: int) -> void:
	if not _host or multiplayer.get_remote_sender_id() != _client_id or index != _case:
		return
	_check(first_frame == last_frame, "Client 同一 process frame 连续提交两次真实拾取请求")
	_submitted = true


@rpc("authority", "call_remote", "reliable")
func settled(index: int, epoch: int) -> void:
	if _host or index != _case:
		return
	_check(_world._last_reliable_world_epoch == epoch,
		"Host 结算后的可靠 world_snapshot 确实进入生产接收函数")
	_check_inventory()
	_check_pickup_result()
	var feedback: Array[Dictionary] = _body(_client_id).feedback
	_check(feedback.size() == _feedback_before + (1 if _success() else 0),
		"成功 Client 真实收到一次使用反馈；满槽/不兼容零反馈")
	_check(_body(1).feedback.is_empty(), "非拾取者镜像不接收本机使用反馈")
	if _success() and feedback.size() > _feedback_before:
		var seen: Dictionary = feedback.back()
		var item: ItemData = ENERGY if index == 4 else AID
		var color: Color = seen["flash_color"]
		_check(str(seen["id"]) == item.item_id and bool(seen["local"])
			and bool(seen["flash"]) and bool(seen["hp_unchanged"]) and bool(seen["tp_unchanged"])
			and is_equal_approx(color.r, item.use_flash_color.r)
			and is_equal_approx(color.g, item.use_flash_color.g),
			"生产 item_use_presentation → Player 反馈实际生成闪光，绝不重结算")
		print("AID_BOX_DUAL_FEEDBACK_RECEIVED case=%d item=%s" % [index, item.item_id])
	if index == 4:
		_check(_state(_client_id).current_tp == 7,
			"明确边界：当前生产快照未含 TP，Client 反馈不得本地补算 TP")
		_finish_case()
		return
	# 把 Client 库存故意还原成陈旧空值，只请求 world_snapshot，排除 pickup_snapshot 的贡献。
	for peer_id: int in [1, _client_id]:
		_state(peer_id).healing_item = null
		_state(peer_id).healing_item_count = 0
	repair_request.rpc_id(1, index)


@rpc("any_peer", "call_remote", "reliable")
func repair_request(index: int) -> void:
	if not _host or multiplayer.get_remote_sender_id() != _client_id or index != _case:
		return
	_world._broadcast_reliable_world_snapshot()
	repaired.rpc_id(_client_id, index, _world._snapshot_epoch)


@rpc("authority", "call_remote", "reliable")
func repaired(index: int, epoch: int) -> void:
	if _host or index != _case:
		return
	_check(_world._last_reliable_world_epoch == epoch, "单独可靠 world_snapshot 到达纠偏屏障")
	_check_inventory()
	_check_pickup_result()
	_check(_body(_client_id).feedback.size() == _feedback_before + (1 if _success() else 0),
		"仅可靠快照修复库存，不重播使用反馈")
	print("AID_BOX_DUAL_WORLD_REPAIRED case=%d" % index)
	_finish_case()


func _finish_case() -> void:
	_check_isolation()
	print("AID_BOX_DUAL_CASE_COMPLETE role=client case=%d" % _case)
	case_complete.rpc_id(1, _case)


@rpc("any_peer", "call_remote", "reliable")
func case_complete(index: int) -> void:
	if _host and multiplayer.get_remote_sender_id() == _client_id and index == _case:
		_case_done = true
		print("AID_BOX_DUAL_CASE_COMPLETE role=host case=%d" % _case)


func _check_inventory() -> void:
	for peer_id: int in [1, _client_id]:
		var state: PlayerState = _state(peer_id)
		var expected: ItemData = null
		var count: int = 0
		if _case == 0:
			expected = SPRAY
			count = 1
		elif _case == 1:
			expected = SPRAY
			count = Players.spray_per_seat_cap()
		elif _case == 2 or (_case == 3 and peer_id == 1):
			expected = AID
			count = 1
		elif _case == 3:
			expected = SPRAY
			count = Players.spray_per_seat_cap()
		_check(state.healing_item == expected and state.healing_item_count == count,
			"%s peer=%d 治疗槽资源和数量准确" % [CASES[_case], peer_id])
		_check(is_equal_approx(state.current_hp, _expected_hp(peer_id))
			and is_equal_approx(_body(peer_id).current_hp, _expected_hp(peer_id)),
			"受伤实体和座位都未被直接回血（含看护被动）peer=%d" % peer_id)


func _check_pickup_result() -> void:
	_check(_world._pickups.has(_pickup_id()) != _success(),
		"成功消耗地面物；全满/不兼容保留地面物")
	if not _success():
		var pickup: Node = _world._pickups.get(_pickup_id()) as Node
		_check(is_instance_valid(pickup) and not pickup.is_queued_for_deletion(),
			"拒绝后节点真实存活，未偷偷 queue_free")


func _success() -> bool:
	return _case in [0, 3, 4]


func _pickup_id() -> int:
	return 101 + _case


func _expected_hp(peer_id: int) -> float:
	return 120.0 if peer_id == 1 else 230.0


func _state(peer_id: int) -> PlayerState:
	return _world._players[peer_id]["state"] as PlayerState


func _body(peer_id: int) -> TestPlayer:
	return _world._players[peer_id]["node"] as TestPlayer


func _persistent_snapshot() -> Dictionary:
	var out: Dictionary = {}
	for path: String in [Global.CONFIG_FILE, Global.CONFIG_FILE_USER, "user://achievements.json"]:
		out[path] = FileAccess.get_sha256(path) if FileAccess.file_exists(path) else "不存在"
	_hash_directory("user://saves", out)
	return out


func _hash_directory(path: String, out: Dictionary) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for filename: String in DirAccess.get_files_at(path):
		var child: String = path.path_join(filename)
		out[child] = FileAccess.get_sha256(child)
	for dirname: String in DirAccess.get_directories_at(path):
		_hash_directory(path.path_join(dirname), out)


func _has_campaign(node: Node) -> bool:
	var script: Script = node.get_script() as Script
	if node.name in [&"GameInit", &"GameSession"] or (script != null and script.resource_path in [
			"res://script/game_init.gd", "res://script/flow/game_session.gd"]):
		return true
	for child: Node in node.get_children():
		if _has_campaign(child):
			return true
	return false


func _check_isolation() -> void:
	_check(not _has_campaign(get_tree().root) and not bool(Global.get("_run_active"))
		and bool(Global.get("_run_recorded")) and not _stats.is_inside_tree()
		and not bool(_stats.get("_campaign_clock_running")), "未启动战役，统计/成就提交入口已隔离")
	_check(Global.play_stats == _stats_before["play"]
		and Global.speedrun_records == _stats_before["speedrun"]
		and Global.timed_records == _stats_before["timed"], "全局统计和榜单保持不变")
	_check(_persistent_snapshot() == _persistent_before, "config、递归存档、成就哈希不变")


@rpc("authority", "call_remote", "reliable")
func finish() -> void:
	if _host or _closing:
		return
	_check_isolation()
	print("AID_BOX_DUAL_CLIENT_COMPLETE checks=%d" % _checks)
	finish_ack.rpc_id(1)
	Net.flush_transport()
	await get_tree().create_timer(0.15, true).timeout
	await _clean_quit()


@rpc("any_peer", "call_remote", "reliable")
func finish_ack() -> void:
	if not _host or multiplayer.get_remote_sender_id() != _client_id or _closing:
		return
	await get_tree().create_timer(0.5, true).timeout
	_check_isolation()
	print("AID_BOX_DUAL_HOST_COMPLETE checks=%d" % _checks)
	await _clean_quit()


func _clean_quit() -> void:
	_closing = true
	# 短测会在音频混音线程仍持有最后一次使用音时退出；等真实播放器完成，
	# 不用 --verbose 的额外耗时掩盖退出竞争，也不替换待测声音出口。
	var audio_done: Callable = func() -> bool: return not _has_playing_audio(get_tree().root)
	if not await _wait_for(audio_done, "使用音播放完成后退出"):
		return
	_world._players.clear()
	_world._pickups.clear()
	_world.queue_free()
	_ground.queue_free()
	_actors.queue_free()
	await get_tree().process_frame
	Players.clear_seats()
	_check_isolation()
	get_tree().root.add_child(_stats)
	Net.leave()
	await get_tree().create_timer(0.2, true).timeout
	get_tree().quit(1 if _failed else 0)


func _has_playing_audio(node: Node) -> bool:
	if (node is AudioStreamPlayer or node is AudioStreamPlayer2D) and bool(node.get("playing")):
		return true
	for child: Node in node.get_children():
		if _has_playing_audio(child):
			return true
	return false


func _wait_for(predicate: Callable, label: String) -> bool:
	var deadline: int = Time.get_ticks_msec() + 8000
	while not bool(predicate.call()):
		if _failed or Time.get_ticks_msec() >= deadline:
			_fail("等待超时：" + label)
			return false
		await get_tree().process_frame
	return true


func _check(ok: bool, label: String) -> bool:
	_checks += 1
	print("AID_BOX_DUAL_CHECK %s role=%s case=%d %s" % [
		"PASS" if ok else "FAIL", "host" if _host else "client", _case, label])
	if not ok:
		_fail(label)
	return ok


func _fail(reason: String) -> void:
	if _failed:
		return
	_failed = true
	push_error("AID_BOX_DUAL_FAILED role=%s phase=%s %s" % [
		"host" if _host else "client", _phase, reason])
	if is_instance_valid(_stats) and not _stats.is_inside_tree():
		get_tree().root.add_child(_stats)
	get_tree().quit(1)
