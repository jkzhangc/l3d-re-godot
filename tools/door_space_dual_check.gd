extends Node2D

## 仅由 runner 串行启动两端；不启动战役、不调用存档/成就/配置写入。
const SAFEHOUSE: String = "res://scene/maps/死亡岛-第三关-结束安全屋.tscn"
const COURTYARD: String = "res://scene/maps/死亡岛-第三关-监狱后院.tscn"
const DOOR_PATH: NodePath = ^"DecorLayer/ChoiceDoor_RM2K3_E0073"
const DIALOGUE = preload("res://scene/ui/safehouse_dialogue.tscn")
const ASSIST = preload("res://script/corner_assist.gd")
const RESTORE_FLAG: String = "test_door_space_dual_restore"
const STEP: float = 1.0 / 60.0


class TestWorld extends "res://script/network_world.gd":
	# 只截断生命周期调度；RPC、输入、预测、模拟及同步全部继承生产实现。
	func _ready() -> void:
		net = get_node("/root/Net")
		process_mode = Node.PROCESS_MODE_ALWAYS
		set_process(false)
		set_physics_process(false)
		_client_local_ready = true
		_initial_world_received = true

	func _exit_tree() -> void:
		pass


class DoorProbe extends "res://script/director/choice_door.gd":
	var sounds: Array[Dictionary] = []

	# 唯一替换点是音频出口；记录提交先后，不替换开门逻辑或 flag。
	func _play_sfx(stream: AudioStream) -> void:
		sounds.append({"stream": stream, "ticks": Time.get_ticks_msec(),
			"committed": Global.has_quest_flag(open_flag),
			"restoring": Global.quest_flags_restoring})


class MovementProbe extends CharacterBody2D:
	var network_local_prediction: bool = true
	var network_swallow_locked: bool = false
	var run_speed: float = 100.0
	var walk_speed: float = 50.0
	var moves: int = 0

	func is_network_dead() -> bool:
		return false

	func update_facing(_direction: Vector2) -> void:
		pass

	func update_appearance(_moving: bool, _walking: bool) -> void:
		pass

	func move_with_corner_assist() -> void:
		moves += 1
		ASSIST.move_with_assist(self, velocity, true, run_speed, 4.0, 1.0, true)


class EnemyProbe extends Node2D:
	var frames: int = 0

	func _process(_delta: float) -> void:
		frames += 1


var _host: bool = false
var _peer: int = 0
var _phase: String = "启动"
var _deadline: int = 0
var _checks: int = 0
var _host_restore_done: bool = false
var _client_restore_done: bool = false
var _finish_sent: bool = false
var _failed: bool = false
var _closing: bool = false
var _world: TestWorld
var _map: Node2D
var _local: MovementProbe
var _remote: MovementProbe
var _enemy: EnemyProbe
var _summary: Node
var _door: DoorProbe
var _restore_door: DoorProbe
var _door_body: Node
var _restore_body: Node
var _original_flags: Dictionary = {}
var _original_restoring: bool = false
var _persistent_before: Dictionary = {}
var _stats_before: Dictionary = {}
var _flag_counts: Dictionary = {}
var _restore_seen: bool = false
var _host_spaces_done: bool = false
var _client_spaces_done: bool = false
var _host_door_done: bool = false
var _client_door_done: bool = false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_deadline = Time.get_ticks_msec() + 70000
	call_deferred("_start")


func _process(_delta: float) -> void:
	# 使用单调墙钟，暂停或协程 SCRIPT ERROR 都不能取消保险丝。
	if not _failed and Time.get_ticks_msec() > _deadline:
		_fail("deadline phase=" + _phase)


func _start() -> void:
	var port: int = 0
	for arg: String in OS.get_cmdline_user_args():
		if arg == "--role=host":
			_host = true
		elif arg.begins_with("--port="):
			port = int(arg.trim_prefix("--port="))
	if not _check(port > 0 and port <= 65535, "runner 提供动态 UDP 端口"):
		return
	_original_flags = Global.quest_flags.duplicate(true)
	_original_restoring = Global.quest_flags_restoring
	_persistent_before = _persistent_snapshot()
	_stats_before = {"play": Global.play_stats.duplicate(true),
		"speedrun": Global.speedrun_records.duplicate(true),
		"timed": Global.timed_records.duplicate(true)}
	# finish_run 的真实统计写盘闸门保持关闭，禁止初始化任何新局。
	Global.set("_run_active", false)
	Global.set("_run_recorded", true)
	Global.quest_flags_restoring = false
	Director.set_process(false)
	Director.set_physics_process(false)
	ChapterStats.set_process(false)
	ChapterStats.set("_campaign_clock_running", false)
	TimedChallenge.set_process(false)
	TimedChallenge.set_physics_process(false)
	Global.quest_flag_changed.connect(_on_flag)
	Net.upnp_enabled = false
	Net.player_name = "DoorSpaceHost" if _host else "DoorSpaceClient"
	if _host:
		if not _check(Net.host_game(port) == OK, "创建真实 ENet Host"):
			return
		print("DOOR_SPACE_DUAL_HOST_READY")
	else:
		Net.handshake_completed.connect(_handshake, CONNECT_ONE_SHOT)
		if not _check(Net.join_game("127.0.0.1", port) == OK, "连接真实 ENet Client"):
			return
	_phase = "等待真实握手"


func _handshake() -> void:
	if _check(Net.is_online_session() and int(Net.my_peer_id) > 1,
			"Client 真实握手完成，不伪造 Net 身份"):
		client_ready.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func client_ready() -> void:
	if not _host or _peer != 0:
		return
	_peer = multiplayer.get_remote_sender_id()
	if not _check(_peer > 1 and Net.is_online_session(), "Host 收到 Client 握手后屏障"):
		return
	_make_fixture(_peer)
	_world._ready_client_peers[_peer] = true
	begin_spaces.rpc_id(_peer)
	await _test_spaces()
	_host_spaces_done = true
	_maybe_begin_door()


@rpc("authority", "call_remote", "reliable")
func begin_spaces() -> void:
	if _host or _peer != 0:
		return
	_peer = 1
	_make_fixture(1)
	await _test_spaces()
	spaces_done.rpc_id(1)


func _make_fixture(remote_id: int) -> void:
	_phase = "安全屋与物理空间"
	var packed: PackedScene = load(SAFEHOUSE) as PackedScene
	_map = packed.instantiate() as Node2D
	_map.name = "SafehouseFixture"
	# 必须早于入树；不能让 MapContext 生成 GameSession / GameInit。
	_map.set("session_enabled", false)
	_map.process_mode = Node.PROCESS_MODE_PAUSABLE
	_summary = _map.get_node("ChapterSummary")
	_summary.set("auto_show", false)
	_summary.set("summary_music", null)
	_map.get_node("SafehouseArrivalMusic").set("arrival_music", null)
	# 测试实例去掉存档交互入口，不改地图资源及其它生产文件。
	_map.get_node("UpperLayer/SavePoint").free()
	add_child(_map)
	_quiesce_map(_map)
	_world = TestWorld.new()
	_world.name = "NetworkWorld"
	_map.add_child(_world)
	_local = _new_body("LocalBody", Vector2(784.0, 432.0))
	_remote = _new_body("RemoteBody", Vector2(880.0, 432.0))
	var actors: Node = _map.get_node("DecorLayer")
	actors.add_child(_local)
	actors.add_child(_remote)
	Players.register_entity(_local, 0)
	Players.register_entity(_remote, 1)
	Players.set_local_entity(_local)
	_world._players[int(Net.my_peer_id)] = {"node": _local, "input": Vector2.RIGHT}
	_world._players[remote_id] = {"node": _remote, "input": Vector2.RIGHT}
	_enemy = EnemyProbe.new()
	_enemy.name = "EnemySchedulingProbe"
	_enemy.process_mode = Node.PROCESS_MODE_PAUSABLE
	_enemy.add_to_group("enemy")
	actors.add_child(_enemy)
	_door = _door_from_map("ContendedDoor")
	_restore_door = _door_from_map("RestoredDoor")
	_restore_door.open_flag = RESTORE_FLAG
	Global.quest_flags.erase(_door.open_flag)
	Global.quest_flags.erase(_door.require_flag)
	Global.quest_flags.erase(RESTORE_FLAG)
	actors.add_child(_door)
	actors.add_child(_restore_door)
	_door_body = _door.get_node_or_null("Body")
	_restore_body = _restore_door.get_node_or_null("Body")
	_check(_door.sound_only and not _door.ask_choice and _door.unlock_sound != null
		and _door.open_sound != null and _door.unlock_delay > 0.0,
		"采用真实后院 73 号门配置及开锁等待")
	_check(_door_body is StaticBody2D and _restore_body is StaticBody2D,
		"两扇测试门保留真实场景 Body")
	_check(not bool(_map.get("session_enabled")) and not _has_campaign_node(get_tree().root),
		"真实结束安全屋 session_enabled=false，未创建 GameInit/GameSession")


func _quiesce_map(node: Node) -> void:
	# 保留地图及碰撞，只关闭无关玩法调度；待测对象在此后添加。
	node.set_process(false)
	node.set_physics_process(false)
	node.set_process_input(false)
	node.set_process_unhandled_input(false)
	for child: Node in node.get_children():
		_quiesce_map(child)


func _has_campaign_node(node: Node) -> bool:
	if node.name == &"GameInit" or node.name == &"GameSession":
		return true
	var script: Script = node.get_script() as Script
	if script != null and script.resource_path in ["res://script/game_init.gd", "res://script/flow/game_session.gd"]:
		return true
	for child: Node in node.get_children():
		if _has_campaign_node(child):
			return true
	return false


func _new_body(label: String, at: Vector2) -> MovementProbe:
	var body := MovementProbe.new()
	body.name = label
	body.position = at
	body.process_mode = Node.PROCESS_MODE_PAUSABLE
	body.collision_layer = 2
	body.collision_mask = 1
	var shape := CollisionShape2D.new()
	var rectangle := RectangleShape2D.new()
	rectangle.size = Vector2(12.0, 12.0)
	shape.shape = rectangle
	body.add_child(shape)
	return body


func _door_from_map(label: String) -> DoorProbe:
	var packed: PackedScene = load(COURTYARD) as PackedScene
	var source_map: Node = packed.instantiate()
	var source: Node2D = source_map.get_node(DOOR_PATH) as Node2D
	var door := DoorProbe.new()
	for property: Dictionary in source.get_property_list():
		var usage: int = int(property["usage"])
		if (usage & PROPERTY_USAGE_SCRIPT_VARIABLE) != 0 and (usage & PROPERTY_USAGE_STORAGE) != 0:
			door.set(StringName(property["name"]), source.get(StringName(property["name"])))
	door.name = label
	door.transform = source.transform
	for child: Node in source.get_children():
		_clear_owner(child)
		source.remove_child(child)
		door.add_child(child)
	source_map.free()
	door.set_meta("opened_count", 0)
	door.opened.connect(_count_opened.bind(door))
	return door


func _clear_owner(node: Node) -> void:
	node.owner = null
	for child: Node in node.get_children():
		_clear_owner(child)


func _count_opened(door: DoorProbe) -> void:
	door.set_meta("opened_count", int(door.get_meta("opened_count")) + 1)


func _on_flag(flag_name: String, value: bool) -> void:
	if value:
		_flag_counts[flag_name] = int(_flag_counts.get(flag_name, 0)) + 1
		if flag_name == RESTORE_FLAG:
			_restore_seen = Global.quest_flags_restoring


func _drive_external() -> void:
	# 不调用 World._process，不替换任何移动入口；两端都从外部调用真实入口。
	_local.velocity = Vector2(90.0, 0.0)
	_world._players[int(Net.my_peer_id)]["input"] = Vector2.RIGHT
	_world._predict_client_local_movement()
	_local.velocity = Vector2(90.0, 0.0)
	_world._players[int(Net.my_peer_id)]["input"] = Vector2.RIGHT
	_world._players[_peer]["input"] = Vector2.RIGHT
	_world._remote_input_age[_peer] = 0.0
	_world._simulate_host_players(STEP)


func _guarded_frames(label: String, remote_should_run: bool) -> void:
	var before_position: Vector2 = _local.global_position
	var before_moves: int = _local.moves
	var remote_moves: int = _remote.moves
	var enemy_frames: int = _enemy.frames
	for index: int in range(6):
		_drive_external()
		_check(_local.velocity == Vector2.ZERO
			and _world._players[int(Net.my_peer_id)]["input"] == Vector2.ZERO,
			label + " 两个入口清理陈旧速度和输入 frame=%d" % index)
		for enabled: bool in [false, true]:
			_local.velocity = Vector2.RIGHT * 90.0
			_check(not ASSIST.move_with_assist(_local, _local.velocity,
				enabled, 100.0, 4.0, 1.0, true) and _local.global_position == before_position,
				label + " helper 在非零速度下提前返回")
		_local.velocity = Vector2.ZERO
		await get_tree().process_frame
	_check(_local.moves == before_moves and _local.global_position == before_position
		and not ASSIST.can_simulate_body(_local), label + " 无本地运动查询入口及位移")
	if remote_should_run:
		_check(_remote.moves > remote_moves and _remote.can_process()
			and _enemy.frames > enemy_frames and _enemy.can_process(),
			label + " 远端仍被模拟且敌人持续调度")
	else:
		_check(_remote.moves == remote_moves and _enemy.frames == enemy_frames,
			label + " 总结暂停时远端和敌人一并停帧")


func _test_spaces() -> void:
	await get_tree().physics_frame
	await get_tree().process_frame
	_check(ASSIST.can_simulate_body(_local) and ASSIST.can_simulate_body(_remote),
		"正常双方都在真实地图物理空间")
	Input.action_press("右")
	_drive_external()
	Input.action_release("右")
	_check(_local.moves >= 2 and _remote.moves > 0,
		"正向对照：真实预测和 Host 模拟都到达 corner_assist")
	var old_process: int = _local.process_mode
	var old_disable: int = _local.disable_mode
	var dialogue: Node = DIALOGUE.instantiate()
	dialogue.name = "LocalSafehouseDialogue"
	dialogue.set("cooldown_seconds", 0.0)
	_map.add_child(dialogue)
	dialogue.call("open", ["真实安全屋双端物理空间验证"], "测试")
	_check(bool(dialogue.call("is_open")) and bool(dialogue.get_node("Root/Window").visible)
		and Global.movement_locked and Global.actions_locked and not get_tree().paused,
		"真实 dialogue 显示页面，只锁本地且不暂停树")
	_check(_local.process_mode == Node.PROCESS_MODE_DISABLED
		and _local.disable_mode == CollisionObject2D.DISABLE_MODE_KEEP_ACTIVE
		and PhysicsServer2D.body_get_space(_local.get_rid()).is_valid(),
		"本地禁 process 但 KEEP_ACTIVE 保留 space")
	_check(_remote.process_mode == Node.PROCESS_MODE_PAUSABLE
		and _remote.disable_mode == CollisionObject2D.DISABLE_MODE_REMOVE
		and int(Global.get("_enemy_freeze_count")) == 0
		and not bool(dialogue.get("_enemies_frozen")), "真实在线会话不冻结远端与敌人")
	await _guarded_frames("真实对话锁", true)
	Global.lock_actions()
	_check(int(Global.get("_action_lock_count")) == 2, "对话动作锁再嵌套一层")
	dialogue.call("close")
	_check(not bool(dialogue.call("is_open")) and not Global.movement_locked
		and Global.actions_locked and int(Global.get("_action_lock_count")) == 1
		and _local.process_mode == Node.PROCESS_MODE_DISABLED,
		"关闭对话只释放自身层，外部动作锁继续有效")
	await _guarded_frames("嵌套锁残留一层", true)
	Global.unlock_actions()
	_check(not Global.actions_locked and int(Global.get("_action_lock_count")) == 0
		and _local.process_mode == old_process and _local.disable_mode == old_disable
		and not _local.has_meta("_action_prev_disable_mode"), "最终释放恢复原 process/disable_mode")
	dialogue.queue_free()
	await get_tree().physics_frame
	await get_tree().process_frame
	var before: int = _local.moves
	_drive_external()
	_check(_local.moves == before + 2, "对话解锁后两个真实移动入口恢复")
	# 使用安全屋自带总结页；不触发战役结束/统计提交，仅展示与关闭真实 UI。
	_summary.call("show_summary")
	_check(get_tree().paused and bool(_summary.get("visible")), "真实总结页设置 SceneTree.paused")
	await get_tree().process_frame
	# SceneTree.paused 只停止模拟；不等同于 PROCESS_MODE_DISABLED 的 REMOVE。
	# 此处验证实际暂停门控，独立无 space 情况由单进程专项覆盖。
	_check(not _local.can_process() and not _remote.can_process(),
		"总结暂停使双方停止处理，不假定暂停一定移除物理 space")
	await _guarded_frames("真实总结暂停", false)
	_summary.call("_finish_summary")
	await get_tree().physics_frame
	await get_tree().process_frame
	_check(not get_tree().paused and ASSIST.can_simulate_body(_local)
		and ASSIST.can_simulate_body(_remote), "真实总结关闭后双端 body 回到 space")
	before = _local.moves
	_drive_external()
	_check(_local.moves == before + 2, "总结恢复后两个真实移动入口可用")
	_check_isolation()
	print("DOOR_SPACE_DUAL_SPACES_COMPLETE role=%s" % _role())


@rpc("any_peer", "call_remote", "reliable")
func spaces_done() -> void:
	if _host and multiplayer.get_remote_sender_id() == _peer:
		_client_spaces_done = true
		_maybe_begin_door()


func _maybe_begin_door() -> void:
	if _failed or not _host_spaces_done or not _client_spaces_done or _phase == "并发开门":
		return
	_phase = "并发开门"
	# 同一可靠 channel 先发起 Client 开门，后广播 Host flag。
	# Client 的 _open_door 因而确实在收到权威 flag 之前发出自己的请求。
	begin_door.rpc_id(_peer)
	_door._open_door()
	await _exercise_door()
	_host_door_done = true
	_maybe_restore()


@rpc("authority", "call_remote", "reliable")
func begin_door() -> void:
	if _host:
		return
	_phase = "并发开门"
	_check(not Global.has_quest_flag(_door.open_flag), "Client 与 Host 竞争前尚未收到 flag")
	_door._open_door()
	_check(not Global.has_quest_flag(_door.open_flag) and _door._playing and not _door._opening,
		"Client 真正提交同一 flag 请求，等待 Host 权威回包")
	await _exercise_door()
	door_done.rpc_id(1)


func _exercise_door() -> void:
	if not await _wait_for(func() -> bool: return _door._opening, "开锁开始"):
		return
	_check(Global.has_quest_flag(_door.open_flag) and _door.sounds.size() == 1
		and _door.sounds[0]["stream"] == _door.unlock_sound
		and bool(_door.sounds[0]["committed"]), "权威 flag 先提交，开锁音仅一次")
	for index: int in range(3):
		_door._start_flow()
		_door._open_door()
		# 门入口本身被门控，再额外重送真实在线 flag 请求覆盖迟到 RPC。
		Global.request_quest_flag(_door.open_flag, true)
		_check(_door._opening and not _door._opened and _door.sounds.size() == 1
			and int(_door.get_meta("opened_count")) == 0,
			"await 期间重入及重复网络请求不提前开门 frame=%d" % index)
		await get_tree().process_frame
	_check(is_instance_valid(_door_body) and not _door_body.is_queued_for_deletion(),
		"开锁等待期间 Body 保留")
	if not await _wait_for(func() -> bool: return _door._opened, "开门完成"):
		return
	await get_tree().process_frame
	_check(_door.sounds.size() == 2 and _door.sounds[1]["stream"] == _door.open_sound,
		"开锁、开门音各一次")
	if _door.sounds.size() == 2:
		_check(int(_door.sounds[1]["ticks"]) - int(_door.sounds[0]["ticks"])
			>= int(_door.unlock_delay * 1000.0) - 35, "保留真实开锁等待间隔")
	_check(_door._opened and not _door._opening and not _door._playing
		and int(_door.get_meta("opened_count")) == 1
		and int(_flag_counts.get(_door.open_flag, 0)) == 1, "opened 与实际 flag 变化均仅一次")
	_check(not is_instance_valid(_door_body) and _door.get_node_or_null("Body") == null
		and not _door.visible and not _door.is_processing(), "打开后 Body 消失、门隐藏且停帧")
	for index: int in range(3):
		_door._open_door()
		Global.request_quest_flag(_door.open_flag, true)
	print("DOOR_SPACE_DUAL_DOOR_COMPLETE role=%s" % _role())


@rpc("any_peer", "call_remote", "reliable")
func door_done() -> void:
	if _host and multiplayer.get_remote_sender_id() == _peer:
		_client_door_done = true
		_maybe_restore()


func _maybe_restore() -> void:
	if not _host_door_done or not _client_door_done or _phase == "全量恢复":
		return
	_phase = "全量恢复"
	prepare_restore.rpc_id(_peer)
	var flags: Dictionary = Global.quest_flags.duplicate(true)
	flags[RESTORE_FLAG] = true
	Global.quest_flags_restoring = true
	_world.sync_quest_flags_rpc(flags)
	_world.sync_quest_flags_rpc.rpc_id(_peer, flags)
	restored.rpc_id(_peer)
	await _check_restored()
	_host_restore_done = true
	_maybe_finish()


@rpc("authority", "call_remote", "reliable")
func prepare_restore() -> void:
	_phase = "全量恢复"
	_check(not Global.quest_flags_restoring and not _restore_door._opened,
		"全量恢复前另一扇门尚未开启，Client 以 restoring=false 进入真实 RPC")


@rpc("authority", "call_remote", "reliable")
func restored() -> void:
	await _check_restored()
	restore_ack.rpc_id(1)


func _check_restored() -> void:
	_check(Global.quest_flags_restoring == _host and _restore_seen,
		"sync_quest_flags_rpc 包围信号并还原外层 restoring（Host=true，Client=false）")
	Global.quest_flags_restoring = false
	await get_tree().process_frame
	_check(_restore_door._opened and not _restore_door._opening
		and _restore_door.sounds.is_empty() and int(_restore_door.get_meta("opened_count")) == 0
		and not is_instance_valid(_restore_body) and _restore_door.get_node_or_null("Body") == null
		and not _restore_door.is_processing(), "全量 sync 静默恢复另一扇真实门，无音效/无 opened/无 Body")
	_check(_door.sounds.size() == 2 and int(_door.get_meta("opened_count")) == 1
		and int(_flag_counts.get(_door.open_flag, 0)) == 1,
		"全量补发与迟到增量没有重复已打开门的事件")
	_check_isolation()
	print("DOOR_SPACE_DUAL_RESTORE_COMPLETE role=%s" % _role())


@rpc("any_peer", "call_remote", "reliable")
func restore_ack() -> void:
	if _host and multiplayer.get_remote_sender_id() == _peer:
		_client_restore_done = true
		_maybe_finish()


func _maybe_finish() -> void:
	if _host_restore_done and _client_restore_done and not _finish_sent and not _failed:
		_finish_sent = true
		finish.rpc_id(_peer)


@rpc("authority", "call_remote", "reliable")
func finish() -> void:
	if _host or _closing:
		return
	print("DOOR_SPACE_DUAL_CLIENT_COMPLETE checks=%d" % _checks)
	finish_ack.rpc_id(1)
	Net.flush_transport()
	await get_tree().create_timer(0.15, true).timeout
	await _clean_quit()


@rpc("any_peer", "call_remote", "reliable")
func finish_ack() -> void:
	if not _host or multiplayer.get_remote_sender_id() != _peer or _closing:
		return
	await get_tree().create_timer(0.5, true).timeout
	print("DOOR_SPACE_DUAL_HOST_COMPLETE checks=%d" % _checks)
	await _clean_quit()


func _wait_for(predicate: Callable, label: String) -> bool:
	var deadline: int = Time.get_ticks_msec() + 10000
	while not bool(predicate.call()):
		if _failed or Time.get_ticks_msec() >= deadline:
			_fail("等待超时：" + label)
			return false
		await get_tree().process_frame
	return true


func _persistent_snapshot() -> Dictionary:
	var out: Dictionary = {}
	for path: String in [Global.CONFIG_FILE, Global.CONFIG_FILE_USER, "user://achievements.json"]:
		out[path] = FileAccess.get_sha256(path) if FileAccess.file_exists(path) else "不存在"
	if DirAccess.dir_exists_absolute("user://saves"):
		for filename: String in DirAccess.get_files_at("user://saves"):
			var path: String = "user://saves/" + filename
			out[path] = FileAccess.get_sha256(path)
	return out


func _check_isolation() -> void:
	_check(not bool(Global.get("_run_active")) and bool(Global.get("_run_recorded"))
		and not bool(ChapterStats.get("_campaign_clock_running"))
		and not _has_campaign_node(get_tree().root), "战役与统计提交写入闸门保持关闭")
	_check(Global.play_stats == _stats_before["play"]
		and Global.speedrun_records == _stats_before["speedrun"]
		and Global.timed_records == _stats_before["timed"], "内存总统计与榜单不变")
	_check(_persistent_snapshot() == _persistent_before, "真实 config、存档、成就内容哈希不变")


func _clean_quit() -> void:
	_closing = true
	_phase = "清理"
	get_tree().paused = false
	_world._players.clear()
	Players.unregister_entity(_local)
	Players.unregister_entity(_remote)
	Players.set_local_entity(null)
	_map.queue_free()
	await get_tree().process_frame
	Global.quest_flag_changed.disconnect(_on_flag)
	Global.quest_flags = _original_flags
	Global.quest_flags_restoring = _original_restoring
	_check_isolation()
	Net.leave()
	await get_tree().create_timer(0.2, true).timeout
	get_tree().quit(1 if _failed else 0)


func _role() -> String:
	return "host" if _host else "client"


func _check(ok: bool, label: String) -> bool:
	_checks += 1
	print("DOOR_SPACE_DUAL_CHECK %s role=%s %s" % ["PASS" if ok else "FAIL", _role(), label])
	if not ok:
		_fail(label)
	return ok


func _fail(reason: String) -> void:
	if _failed:
		return
	_failed = true
	get_tree().paused = false
	push_error("DOOR_SPACE_DUAL_FAILED role=%s phase=%s %s" % [_role(), _phase, reason])
	get_tree().quit(1)
