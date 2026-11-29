extends Node2D

## 独立真实 ENet：生产 Net hello/ack、生产热/可靠 RPC、真实 Player 自动 _process。
## 仅隔离 NetworkWorld 自动战役生命周期；由本夹具驱动生产移动/构包/发送边界。
## 不覆盖时钟、sample_render_position 或 Player._process，不把 epoch 换算成时间。
## 镜头跟随 Client 本地预测实体；远端世界轨迹与 GPU 帧屏幕轨迹分开报告。
const CHARACTER: CharacterData = preload("res://object/character_nobita.tres")
const CAMERA: Script = preload("res://script/camera_follow.gd")
const CASE_SECONDS: float = 5.0
const WARMUP_SECONDS: float = 0.9


class LegacyShadow extends "res://script/network_snapshot_interp.gd":
	var observed_now: float = 0.0

	func _now() -> float:
		return observed_now

	func _note_gap(gap: float) -> void:
		# 影子仅作同到包、同采样阶段对照，绝不写入玩家/碰撞/镜头。
		if _expected_interval > 0.0 and gap < _expected_interval * 0.5:
			return
		if _interval_ema <= 0.0:
			_interval_ema = gap
			return
		if gap > _interval_ema * LATE_RATIO:
			_extra_delay = minf(_extra_delay + EXTRA_PER_LATE, maxf(_max_delay - _base_delay, 0.0))
		var clamped: float = minf(gap, _interval_ema * GAP_CLAMP_MULT)
		_interval_ema = maxf(_expected_interval, lerpf(_interval_ema, clamped, 0.25))


class CountInterp extends "res://script/network_snapshot_interp.gd":
	# 只计数，所有时间戳、缓冲、裁剪和采样均执行生产实现。
	var shadow: LegacyShadow
	var commits: int = 0
	var legacy_additive_delay: bool = "--motion-legacy-delay" in OS.get_cmdline_user_args()

	func _note_gap(gap: float) -> void:
		if not legacy_additive_delay:
			super._note_gap(gap)
			return
		# 仅A/B夹具保留修正前算法；生产无回退开关，不改变采样/时钟/位置。
		if _expected_interval > 0.0 and gap < _expected_interval * 0.5:
			return
		if _interval_ema <= 0.0:
			_interval_ema = gap
			return
		if gap > _interval_ema * LATE_RATIO:
			_extra_delay = minf(_extra_delay + EXTRA_PER_LATE, maxf(_max_delay - _base_delay, 0.0))
		var clamped: float = minf(gap, _interval_ema * GAP_CLAMP_MULT)
		_interval_ema = maxf(_expected_interval, lerpf(_interval_ema, clamped, 0.25))

	func _init(delay: float, maximum: float, extrapolate: bool, expected_interval: float) -> void:
		super(delay, maximum, extrapolate, expected_interval)
		if "--motion-shadow-delay" in OS.get_cmdline_user_args():
			shadow = LegacyShadow.new(delay, maximum, extrapolate, expected_interval)

	func push_sample(position: Vector2) -> void:
		commits += 1
		var empty_before: bool = _samples.is_empty()
		super.push_sample(position)
		if shadow != null and not empty_before:
			shadow.observed_now = float(_samples[-1]["t"])
			shadow.push_sample(position)

	func reset(position: Vector2) -> void:
		commits += 1
		super.reset(position)
		if shadow != null:
			shadow.observed_now = float(_samples[-1]["t"])
			shadow.reset(position)


class MotionPlayer extends "res://script/player.gd":
	var shadow_position: Vector2 = Vector2.ZERO
	var shadow_position_valid: bool = false

	func _sample_remote_network_position() -> void:
		var observed_now: float = float(Time.get_ticks_msec()) / 1000.0
		super._sample_remote_network_position()
		var counted: CountInterp = _remote_interp as CountInterp
		if counted != null and counted.shadow != null:
			counted.shadow.observed_now = observed_now
			var at: Variant = counted.shadow.sample_render_position()
			if at != null:
				shadow_position = at
				shadow_position_valid = true

	func _ready() -> void:
		super._ready()
		# 从真实Player构造结果继承参数，不能用过时的两参默认覆盖生产节拍保护。
		_remote_interp = CountInterp.new(_remote_interp.base_delay(), _remote_interp.max_delay(),
			_remote_interp._extrapolate, _remote_interp._expected_interval)


class WorldProbe extends "res://script/network_world.gd":
	var observer: Node
	var actors: Node2D
	var hot_arrivals: Array[int] = []
	var hot_frames: Dictionary = {}
	var reliable_epochs: Array[int] = []
	var reliable_motion_checks: int = 0
	var reliable_nonzero_phase: int = 0
	var reliable_faults: Array[String] = []
	var _observed_reliable: int = -1

	func _ready() -> void:
		net = get_node("/root/Net")
		set_process(false)
		set_physics_process(false)
		_quest_flags_synced = true

	func _exit_tree() -> void:
		pass

	func _instantiate_player(at: Vector2, peer_id: int = 0) -> CharacterBody2D:
		# 工厂边界：仅用同生产脚本的观测派生类；不提前创建 Client 实体。
		var body := MotionPlayer.new()
		body.name = "NetPlayer%d" % peer_id
		body.configure_network_entity(peer_id, peer_id)
		body.current_character = CHARACTER
		body.position = at
		body.collision_layer = 4
		body.collision_mask = 11
		var sprite := Sprite2D.new()
		sprite.name = "Sprite2D"
		sprite.region_enabled = true
		sprite.position = Vector2(0.0, -16.0)
		body.add_child(sprite)
		var timer := Timer.new()
		timer.name = "AnimationTimer"
		body.add_child(timer)
		var shape := CollisionShape2D.new()
		shape.name = "CollisionShape2D"
		var rectangle := RectangleShape2D.new()
		rectangle.size = Vector2(24.0, 27.0)
		shape.shape = rectangle
		shape.position = Vector2(0.0, 3.5)
		body.add_child(shape)
		actors.add_child(body)
		return body

	func _apply_client_snapshot(states: Array, snap: bool, apply_dynamic: bool = true) -> void:
		# 生产 RPC 已经接收并作 epoch 仲裁，旁路只观察实际被接受的提交。
		var reliable: bool = _last_reliable_world_epoch != _observed_reliable
		if reliable:
			_observed_reliable = _last_reliable_world_epoch
			reliable_epochs.append(_observed_reliable)
		else:
			hot_arrivals.append(Time.get_ticks_usec())
			var frame: int = Engine.get_process_frames()
			hot_frames[frame] = int(hot_frames.get(frame, 0)) + 1
		super._apply_client_snapshot(states, snap, apply_dynamic)
		if not reliable and observer._running and observer._case >= 0:
			var arrival: Dictionary = observer._clock_sample()
			arrival.merge({"case": observer._case, "epoch": _last_player_hot_epoch})
			observer._arrival_rows.append(arrival)

	func _ensure_client_player(peer_id: int, state: Dictionary, snap: bool,
			apply_dynamic: bool = true) -> void:
		var body: MotionPlayer = _players.get(peer_id, {}).get("node") as MotionPlayer
		var inspect: bool = peer_id == 1 and snap and apply_dynamic and is_instance_valid(body) \
			and body.has_network_position_tracking() and not body.is_network_dead() \
			and not bool(state.get("dead", false)) and bool(body.get("_moving"))
		var commits_before: int = 0
		var step_before: int = 0
		var timer_before: float = 0.0
		var position_before: Vector2 = Vector2.ZERO
		if inspect:
			commits_before = body._remote_interp.commits
			step_before = body._anim_step
			timer_before = body.animation_timer.time_left
			position_before = body.global_position
		super._ensure_client_player(peer_id, state, snap, apply_dynamic)
		if inspect:
			reliable_motion_checks += 1
			if step_before != 0:
				reliable_nonzero_phase += 1
			if body._remote_interp.commits != commits_before + 1:
				reliable_faults.append("可靠运动包位置提交不是一次")
			if body._anim_step != step_before or not is_equal_approx(timer_before, body.animation_timer.time_left):
				reliable_faults.append("可靠运动包重置动画步号或 Timer 相位")
			if body.global_position != position_before:
				reliable_faults.append("可靠运动包同步调用中硬切世界位置")


var _host: bool = false
var _client_id: int = 0
var _world: WorldProbe
var _actors: Node2D
var _camera: Camera2D
var _stats: Node
var _persistent_before: Dictionary = {}
var _stats_before: Dictionary = {}
var _checks: int = 0
var _failed: bool = false
var _closing: bool = false
var _deadline: int = 0
var _case: int = -1
var _walking: bool = true
var _running: bool = false
var _elapsed: float = 0.0
var _reliable_elapsed: float = 0.0
var _host_ticks: int = 0
var _case_ack: bool = false
var _case_done: bool = false
var _fixture_ack: bool = false
var _life_ack: int = -1
var _sample_started: int = 0
var _samples: Array[Dictionary] = []
var _case_hot_before: int = 0
var _case_reliable_before: int = 0
var _case_resync_before: int = 0
var _trace: FileAccess
var _log_prefix: String = "network_player_motion_dual"
var _use_tunnel: bool = false
var _address: String = "127.0.0.1"
var _fps_limit: int = 120
var _host_source_rows: Array[Dictionary] = []
var _arrival_rows: Array[Dictionary] = []


## 两端只在同一台机器由runner启动：共享系统墙钟，另记单调钟并拒绝时钟跳变。
## 不相减两进程ticks，不把epoch当时间；frame_post_draw不是显示器出光时刻。
func _clock_sample() -> Dictionary:
	var before: int = Time.get_ticks_usec()
	var wall: int = roundi(Time.get_unix_time_from_system() * 1000000.0)
	var after: int = Time.get_ticks_usec()
	return {"us": (before + after) >> 1, "wall_us": wall, "clock_span_us": after - before}


func _announce_endpoint(address: String, port: int) -> void:
	print("NETWORK_PLAYER_MOTION_DUAL_ENDPOINT " + JSON.stringify({"address": address, "port": port}))
	print("NETWORK_PLAYER_MOTION_DUAL_HOST_READY")


func _tunnel_ready(address: String, port: int) -> void:
	_announce_endpoint(address, port)


func _tunnel_failed(reason: String) -> void:
	_fail("自有临时云隧道失败：" + reason)



func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_deadline = Time.get_ticks_msec() + 65000
	call_deferred("_start")


func _process(_delta: float) -> void:
	if not _failed and not _closing and Time.get_ticks_msec() >= _deadline:
		_fail("总 deadline 到期")


func _physics_process(delta: float) -> void:
	if not _running or _failed:
		return
	if _host:
		_elapsed += delta
		_host_ticks += 1
		for peer: int in [1, _client_id]:
			_world._set_input(peer, Vector2.RIGHT, _walking)
			_world._remote_input_age[peer] = 0.0
		_world._simulate_host_players(delta)
		# 与生产 60Hz 热路径相同构包、相同 RPC/channel；epoch 只是排序版本。
		_world._snapshot_epoch += 1
		var snapshot: Array = _world._build_compact_player_snapshot()
		var source: Dictionary = _clock_sample()
		source.merge({"case": _case, "world_x": _body(1).global_position.x,
			"epoch": _world._snapshot_epoch})
		_host_source_rows.append(source)
		_world.player_position_snapshot.rpc_id(_client_id, _world._snapshot_epoch, snapshot)
		_reliable_elapsed += delta
		if _reliable_elapsed >= _world.RELIABLE_WORLD_RESYNC_INTERVAL:
			_reliable_elapsed = fmod(_reliable_elapsed, _world.RELIABLE_WORLD_RESYNC_INTERVAL)
			_world._broadcast_reliable_world_snapshot()
		Net.flush_transport()
	else:
		# 真实生产预测入口读取夹具按键，Player 自己的 idle 纠偏与远端采样保持自动运行。
		_world._predict_client_local_movement()


func _start() -> void:
	var port: int = 0
	for arg: String in OS.get_cmdline_user_args():
		if arg == "--role=host":
			_host = true
		elif arg.begins_with("--port="):
			port = int(arg.trim_prefix("--port="))
		elif arg.begins_with("--log-prefix="):
			_log_prefix = arg.trim_prefix("--log-prefix=")
		elif arg == "--motion-tunnel":
			_use_tunnel = true
		elif arg.begins_with("--motion-address="):
			_address = arg.trim_prefix("--motion-address=")
		elif arg.begins_with("--motion-fps="):
			_fps_limit = int(arg.trim_prefix("--motion-fps="))
	if not _check(port > 0 and port <= 65535, "runner 提供动态 UDP 端口"):
		return
	if not _check(_log_prefix.is_valid_filename(), "日志前缀不能越出 tmp"):
		return
	_persistent_before = _persistent_snapshot()
	_stats_before = {"play": Global.play_stats.duplicate(true),
		"speedrun": Global.speedrun_records.duplicate(true), "timed": Global.timed_records.duplicate(true)}
	Global.set("_run_active", false)
	Global.set("_run_recorded", true)
	Director.process_mode = Node.PROCESS_MODE_DISABLED
	TimedChallenge.process_mode = Node.PROCESS_MODE_DISABLED
	ChapterStats.set("_campaign_clock_running", false)
	ChapterStats.process_mode = Node.PROCESS_MODE_DISABLED
	_stats = get_node("/root/ChapterStats")
	get_tree().root.remove_child(_stats)
	Net.upnp_enabled = false
	Net.player_name = "MotionHost" if _host else "MotionClient"
	if not _check(Engine.physics_ticks_per_second == 60, "保持项目真实 60Hz 物理 tick"):
		return
	Engine.max_fps = _fps_limit
	if _host:
		if _check(Net.host_game(port) == OK, "创建真实生产 ENet Host"):
			if _use_tunnel:
				Tunnel.tunnel_ready.connect(_tunnel_ready, CONNECT_ONE_SHOT)
				Tunnel.tunnel_failed.connect(_tunnel_failed, CONNECT_ONE_SHOT)
				Tunnel.setup(Tunnel.extract_host_from_url(Global.master_server_url), 10001)
				Tunnel.start(port)
			else:
				_announce_endpoint("127.0.0.1", port)
	else:
		if not _check(DisplayServer.get_name() != "headless", "Client 必须用真实 GPU 渲染，禁止 headless 替代"):
			return
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
		_trace = FileAccess.open("res://.workbuddy/tmp/%s_trace.jsonl" % _log_prefix, FileAccess.WRITE)
		if not _check(_trace != null, "轨迹日志仅写既有 .workbuddy/tmp"):
			return
		Net.handshake_completed.connect(_on_handshake, CONNECT_ONE_SHOT)
		_check(Net.join_game(_address, port) == OK, "Client 加入真实 ENet Host")


func _on_handshake() -> void:
	if _check(Net.handshake_ok and Net.is_online_session() and int(Net.my_peer_id) > 1,
			"真实生产 hello/hello_ack 完成，不伪造 Net"):
		client_ready.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func client_ready() -> void:
	if not _host or _client_id != 0:
		return
	_client_id = multiplayer.get_remote_sender_id()
	if not _check(_client_id > 1 and Net.get_peer_ids().has(_client_id)
			and Net.get_player_names().has(_client_id), "Host 已记录真实握手 peer"):
		return
	_make_fixture()
	prepare_fixture.rpc_id(_client_id, _client_id)


@rpc("authority", "call_remote", "reliable")
func prepare_fixture(client_id: int) -> void:
	if _host or _client_id != 0:
		return
	_client_id = client_id
	if not _check(client_id == int(Net.my_peer_id), "座位使用真实 Client peer_id"):
		return
	_make_fixture()
	_check(_world._players.is_empty() and not _world._initial_world_received,
		"Client 没有预建玩家、预置收到快照标记")
	fixture_ready.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func fixture_ready() -> void:
	if _host and multiplayer.get_remote_sender_id() == _client_id and not _fixture_ack:
		_fixture_ack = true
		_world._ready_client_peers[_client_id] = true
		_world._broadcast_reliable_world_snapshot()
		baseline.rpc_id(_client_id, _world._snapshot_epoch)


func _make_fixture() -> void:
	Players.clear_seats()
	_actors = Node2D.new()
	_actors.name = "DecorLayer"
	add_child(_actors)
	_world = WorldProbe.new()
	_world.name = "NetworkWorld"
	_world.observer = self
	_world.actors = _actors
	add_child(_world)
	if _host:
		for peer: int in [1, _client_id]:
			var state := PlayerState.new()
			state.character = CHARACTER
			state.character_path = CHARACTER.resource_path
			state.owner_peer_id = peer
			state.current_hp = CHARACTER.get_effective_max_hp()
			var seat: int = Players.add_seat(state)
			var body: MotionPlayer = _world._instantiate_player(_spawn_position(peer), peer) as MotionPlayer
			body.network_local_player = peer == 1
			Players.register_entity(body, seat)
			body.apply_network_spawn_state(CHARACTER, state.current_hp, _spawn_position(peer), 2, true)
			_world._players[peer] = {"node": body, "state": state, "input": Vector2.ZERO,
				"moving": false, "walking": false}
		Players.set_local_entity(_body(1))
	else:
		_camera = CAMERA.new() as Camera2D
		_camera.name = "Camera"
		_camera.set("limit_to_map", false)
		add_child(_camera)
		_sample_gpu_frames()


func _spawn_position(peer: int) -> Vector2:
	return Vector2(160.0, 240.0 if peer == 1 else 336.0)


@rpc("authority", "call_remote", "reliable")
func baseline(epoch: int) -> void:
	if _host:
		return
	_check(_world._initial_world_received and _world._last_reliable_world_epoch == epoch,
		"首包真实 world_snapshot 进入生产接收，完成首次 spawn")
	_check(_world._players.size() == 2 and Players.seat_count() == 2, "首包实际创建两名 Player 与真实座位")
	_check(is_equal_approx(_body(1)._remote_interp._expected_interval, _body(1).NETWORK_SNAPSHOT_INTERVAL)
		and not _body(1)._remote_interp._extrapolate, "真实RPC创建的远端使用60Hz节拍保护且不外推")
	for peer: int in [1, _client_id]:
		var body: MotionPlayer = _body(peer)
		_check(body.global_position.is_equal_approx(_spawn_position(peer)), "首次出生位置准确 peer=%d" % peer)
		_check(body.is_processing() and body.animation_timer.is_inside_tree(), "Player 自动 process 和真实动画 Timer 保留")
	_check(_body(1).network_controlled and not _body(1).network_local_prediction
		and _body(_client_id).network_local_prediction, "远端插值与本地预测分域")
	_world._client_local_ready = true
	baseline_ack.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func baseline_ack() -> void:
	if _host and multiplayer.get_remote_sender_id() == _client_id and _case == -1:
		call_deferred("_run_host")


func _run_host() -> void:
	for index: int in range(2):
		_case = index
		_walking = index == 0
		_case_ack = false
		_case_done = false
		offer_motion.rpc_id(_client_id, index, _walking)
		var ready: Callable = func() -> bool: return _case_ack
		if not await _wait_for(ready, "Client 运动测量就绪"):
			return
		_elapsed = 0.0
		_reliable_elapsed = 0.0
		_host_ticks = 0
		_running = true
		var completed: Callable = func() -> bool: return _elapsed >= CASE_SECONDS
		if not await _wait_for(completed, "Host 真实连续运动"):
			return
		_running = false
		_check(_host_ticks >= 300, "Host 按 60Hz 完成至少 5 秒物理模拟")
		_world._broadcast_reliable_world_snapshot()
		end_motion.rpc_id(_client_id, index, _world._snapshot_epoch, _host_ticks)
		var measured: Callable = func() -> bool: return _case_done
		if not await _wait_for(measured, "Client 验收 world/screen 分域轨迹"):
			return
		print("NETWORK_PLAYER_MOTION_DUAL_CASE_COMPLETE role=host case=%d" % index)
	await _run_lifecycle()


@rpc("authority", "call_remote", "reliable")
func offer_motion(index: int, walking: bool) -> void:
	if _host or index != _case + 1:
		_fail("Client 运动用例顺序错误")
		return
	_case = index
	_walking = walking
	_samples.clear()
	_sample_started = Time.get_ticks_usec()
	_case_hot_before = _world.hot_arrivals.size()
	_case_reliable_before = _world.reliable_epochs.size()
	_case_resync_before = _world.reliable_motion_checks
	Input.action_press("右")
	if walking:
		Input.action_press("行走键")
	else:
		Input.action_release("行走键")
	_running = true
	motion_ack.rpc_id(1, index)


@rpc("any_peer", "call_remote", "reliable")
func motion_ack(index: int) -> void:
	if _host and multiplayer.get_remote_sender_id() == _client_id and index == _case:
		_case_ack = true


func _sample_gpu_frames() -> void:
	while not _closing and not _failed:
		await RenderingServer.frame_post_draw
		if not _running or not is_instance_valid(_camera) or not _world._players.has(1):
			continue
		var clock: Dictionary = _clock_sample()
		var now: int = int(clock["us"])
		if float(now - _sample_started) / 1000000.0 < WARMUP_SECONDS:
			continue
		var remote: MotionPlayer = _body(1)
		var local: MotionPlayer = _body(_client_id)
		var screen: Vector2 = remote.get_global_transform_with_canvas().origin
		var row: Dictionary = {"case": _case, "us": now, "frame": Engine.get_process_frames(),
			"world_x": remote.global_position.x, "local_x": local.global_position.x,
			"camera_x": _camera.get_screen_center_position().x, "screen_x": screen.x,
			"screen_pixel_x": roundi(screen.x), "anim": remote._anim_step,
			"delay_ms": remote._remote_interp.render_delay() * 1000.0,
			"hot_epoch": _world._last_player_hot_epoch, "reliable_epoch": _world._last_reliable_world_epoch}
		row.merge(clock, true)
		if remote.shadow_position_valid:
			row["legacy_world_x"] = remote.shadow_position.x
			row["legacy_delay_ms"] = (remote._remote_interp as CountInterp).shadow.render_delay() * 1000.0
		_samples.append(row)
		_trace.store_line(JSON.stringify(row))


@rpc("authority", "call_remote", "reliable")
func end_motion(index: int, epoch: int, ticks: int) -> void:
	if _host or index != _case:
		return
	_running = false
	Input.action_release("右")
	Input.action_release("行走键")
	_check(_world._last_reliable_world_epoch == epoch, "结束屏障前真实可靠 world_snapshot 已抵达")
	_check(ticks >= 300 and _samples.size() >= 80, "真实物理运动及 GPU 帧样本充足，不要求理想帧分布")
	if _samples.size() < 2:
		_fail("有效连续轨迹不足")
		return
	var first: Dictionary = _samples.front()
	var last: Dictionary = _samples.back()
	var seconds: float = float(int(last["us"]) - int(first["us"])) / 1000000.0
	var speed: float = _body(1).walk_speed if _walking else _body(1).run_speed
	var reverse: float = 0.0
	var largest: float = 0.0
	var plateaus: int = 0
	var screen_step: float = 0.0
	var screen_reversals: int = 0
	var animation_changes: int = 0
	var frame_gaps: Array[float] = []
	for sample_index: int in range(1, _samples.size()):
		var a: Dictionary = _samples[sample_index - 1]
		var b: Dictionary = _samples[sample_index]
		var dx: float = float(b["world_x"]) - float(a["world_x"])
		reverse = minf(reverse, dx)
		largest = maxf(largest, dx)
		if absf(dx) < 0.001:
			plateaus += 1
		var sx: float = float(b["screen_x"]) - float(a["screen_x"])
		screen_step = maxf(screen_step, absf(sx))
		if sx < -0.01:
			screen_reversals += 1
		if int(a["anim"]) != int(b["anim"]):
			animation_changes += 1
		frame_gaps.append(float(int(b["us"]) - int(a["us"])) / 1000.0)
	_check(seconds >= 2.0, "Client 有效连续运动采样不少于 2 秒")
	_check(float(last["world_x"]) - float(first["world_x"]) >= speed * seconds * 0.55,
		"真实远端世界轨迹持续前进，不把停住的假平滑当通过")
	_check(reverse >= -0.25, "远端世界轨迹没有大的反向跳跃；屏幕反向不混作世界回弹")
	_check(animation_changes >= 4 and not _body(1).animation_timer.is_stopped(), "真实 Timer 自然推进行走/跑步动画")
	_check(_world.reliable_motion_checks - _case_resync_before >= 2, "连续运动穿过至少两次周期可靠包")
	_check(_world.reliable_faults.is_empty(), "每个实际可靠运动包只提交一次位置，动画与同步位置不重置")
	_check(_world.hot_arrivals.size() - _case_hot_before >= 60, "真实热包接收至少 60 次，不把 epoch 当时间")
	_check(_world.reliable_epochs.size() - _case_reliable_before >= 3, "周期包加结束包均经过真实可靠接收")
	var host: Node = _camera.get("_pcam_host") as Node
	_check(host != null and int(host.get("interpolation_mode")) == CAMERA.PhantomCameraHostScript.InterpolationMode.AUTO,
		"生产镜头保持 AUTO，不将抖动转移给本地预测角色")
	_check(_camera.call("uses_physics_follow") == true
		and _body(1)._uses_physics_network_presentation()
		and not _body(_client_id)._uses_physics_network_presentation(),
		"远端采样与镜头同拍，本地预测不被远端采样覆盖")
	_check(float(last["camera_x"]) - float(first["camera_x"]) > speed * seconds * 0.5,
		"真实生产镜头随本地预测同向同速移动，不是静止镜头")
	_check(is_equal_approx(_body(1)._remote_interp.base_delay(), 0.022)
		and is_equal_approx(_body(1)._remote_interp.max_delay(), 0.055), "保留生产 22/55ms 插值边界")
	var image: Image = get_viewport().get_texture().get_image()
	_check(image != null and not image.is_empty(), "真实 GPU 输出帧可读取")
	print("NETWORK_PLAYER_MOTION_DUAL_WORLD %s" % JSON.stringify({"case": _case, "seconds": seconds,
		"samples": _samples.size(), "dx": float(last["world_x"]) - float(first["world_x"]),
		"max_forward_px": largest, "min_step_px": reverse, "plateaus": plateaus,
		"animation_changes": animation_changes, "frame_gap_ms": _distribution(frame_gaps)}))
	print("NETWORK_PLAYER_MOTION_DUAL_SCREEN %s" % JSON.stringify({"case": _case,
		"first_x": first["screen_x"], "last_x": last["screen_x"], "max_abs_step_px": screen_step,
		"negative_steps": screen_reversals, "camera_dx": float(last["camera_x"]) - float(first["camera_x"]),
		"boundary": "屏幕为实际 GPU 帧 canvas 轨迹；量化/批到会抖动，不承诺逐帧零反向或严格120fps"}))
	_print_arrivals()
	_trace.flush()
	_check_isolation()
	print("NETWORK_PLAYER_MOTION_DUAL_CASE_COMPLETE role=client case=%d" % _case)
	motion_complete.rpc_id(1, index)


func _print_arrivals() -> void:
	var gaps: Array[float] = []
	for index: int in range(_case_hot_before + 1, _world.hot_arrivals.size()):
		gaps.append(float(_world.hot_arrivals[index] - _world.hot_arrivals[index - 1]) / 1000.0)
	var batched_frames: int = 0
	var maximum_batch: int = 0
	for value: Variant in _world.hot_frames.values():
		var count: int = int(value)
		maximum_batch = maxi(maximum_batch, count)
		if count > 1:
			batched_frames += 1
	print("NETWORK_PLAYER_MOTION_DUAL_ARRIVAL %s" % JSON.stringify({"case": _case,
		"accepted_hot": _world.hot_arrivals.size() - _case_hot_before,
		"gap_ms": _distribution(gaps), "batched_frames_cumulative": batched_frames,
		"max_batch_cumulative": maximum_batch, "clock": "Time.get_ticks_usec 实际到达；非 epoch 时间轴"}))


func _distribution(values: Array[float]) -> Dictionary:
	if values.is_empty():
		return {"count": 0}
	values.sort()
	return {"count": values.size(), "min": values.front(),
		"p50": values[int(float(values.size() - 1) * 0.5)],
		"p95": values[int(float(values.size() - 1) * 0.95)], "max": values.back()}


@rpc("any_peer", "call_remote", "reliable")
func motion_complete(index: int) -> void:
	if _host and multiplayer.get_remote_sender_id() == _client_id and index == _case:
		_case_done = true


func _run_lifecycle() -> void:
	# 只验证快照导致的死亡/复活位置与碰撞恢复，不扩大为伤害、救援或战役业务测试。
	for stage: int in range(2):
		_life_ack = -1
		var body: MotionPlayer = _body(1)
		var entry: Dictionary = _world._players[1]
		body.apply_network_health_state(0.0 if stage == 0 else body.max_hp, stage == 0, false)
		body.global_position = Vector2(1800.0 + stage * 12.0, 240.0)
		entry["state"].current_hp = body.current_hp
		entry["dead"] = stage == 0
		entry["downed"] = false
		entry["moving"] = false
		entry["walking"] = false
		_world._players[1] = entry
		_world._broadcast_reliable_world_snapshot()
		lifecycle.rpc_id(_client_id, stage, _world._snapshot_epoch, body.global_position)
		var applied: Callable = func() -> bool: return _life_ack == stage
		if not await _wait_for(applied, "Client 快照生死/碰撞验收"):
			return
	_check_isolation()
	finish.rpc_id(_client_id)


@rpc("authority", "call_remote", "reliable")
func lifecycle(stage: int, epoch: int, expected: Vector2) -> void:
	if _host:
		return
	_check(_world._last_reliable_world_epoch == epoch, "生死阶段通过真实 world_snapshot 到达")
	await get_tree().process_frame
	await get_tree().process_frame
	var body: MotionPlayer = _body(1)
	var shape: CollisionShape2D = body.get_node("CollisionShape2D") as CollisionShape2D
	_check(body.is_network_dead() == (stage == 0), "可靠快照生死状态准确 stage=%d" % stage)
	_check(body.global_position.distance_to(expected) <= 0.01, "死亡/复活权威位置未继承陈旧插值 stage=%d" % stage)
	_check(shape.disabled == (stage == 0) and body.hurt_area.monitorable == (stage == 1)
		and body.hurt_area.monitoring == (stage == 1), "deferred 身体碰撞与受击区恢复准确 stage=%d" % stage)
	_check(stage == 0 or not body.animation_timer.is_stopped(), "复活动画 Timer 恢复")
	print("NETWORK_PLAYER_MOTION_DUAL_LIFECYCLE stage=%d" % stage)
	lifecycle_ack.rpc_id(1, stage)


@rpc("any_peer", "call_remote", "reliable")
func lifecycle_ack(stage: int) -> void:
	if _host and multiplayer.get_remote_sender_id() == _client_id:
		_life_ack = stage


func _body(peer: int) -> MotionPlayer:
	return _world._players[peer]["node"] as MotionPlayer


func _persistent_snapshot() -> Dictionary:
	var out: Dictionary = {"saves_directory_exists": DirAccess.dir_exists_absolute("user://saves")}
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
		and bool(Global.get("_run_recorded")) and not _stats.is_inside_tree(), "没有战役/存档生命周期，统计提交入口隔离")
	_check(Global.play_stats == _stats_before["play"] and Global.speedrun_records == _stats_before["speedrun"]
		and Global.timed_records == _stats_before["timed"], "全局统计与榜单没有变化")
	_check(_persistent_snapshot() == _persistent_before, "config、递归 saves、成就真实哈希不变")


@rpc("authority", "call_remote", "reliable")
func finish() -> void:
	if _host or _closing:
		return
	_check(_world.reliable_nonzero_phase > 0, "至少一次可靠包真正命中非零动画相位，避免空断言")
	_check_isolation()
	print("NETWORK_PLAYER_MOTION_DUAL_CLIENT_COMPLETE checks=%d" % _checks)
	finish_ack.rpc_id(1)
	Net.flush_transport()
	await get_tree().create_timer(0.2, true).timeout
	await _clean_quit()


@rpc("any_peer", "call_remote", "reliable")
func finish_ack() -> void:
	if not _host or multiplayer.get_remote_sender_id() != _client_id or _closing:
		return
	await get_tree().create_timer(0.5, true).timeout
	_check_isolation()
	print("NETWORK_PLAYER_MOTION_DUAL_HOST_COMPLETE checks=%d" % _checks)
	await _clean_quit()


func _clean_quit() -> void:
	_closing = true
	_running = false
	Input.action_release("右")
	Input.action_release("行走键")
	var silent: Callable = func() -> bool: return not _has_playing_audio(get_tree().root)
	if not await _wait_for(silent, "真实死亡音播放结束后退出"):
		return
	_world._players.clear()
	_world.queue_free()
	_actors.queue_free()
	if is_instance_valid(_camera):
		_camera.queue_free()
	await get_tree().process_frame
	Players.clear_seats()
	_check_isolation()
	if _trace != null:
		_trace.close()
	var suffix: String = "host_trace" if _host else "arrival_trace"
	var extra: FileAccess = FileAccess.open("res://.workbuddy/tmp/%s_%s.jsonl" % [_log_prefix, suffix], FileAccess.WRITE)
	if not _check(extra != null, "源轨迹/到包墙钟证据可写入临时目录"):
		return
	for row: Dictionary in (_host_source_rows if _host else _arrival_rows):
		extra.store_line(JSON.stringify(row))
	extra.close()
	get_tree().root.add_child(_stats)
	if _host and _use_tunnel:
		Tunnel.stop()
	Net.leave()
	await get_tree().create_timer(0.2, true).timeout
	print("NETWORK_PLAYER_MOTION_DUAL_CLEAN_EXIT role=%s checks=%d" % [
		"host" if _host else "client", _checks])
	get_tree().quit(1 if _failed else 0)


func _has_playing_audio(node: Node) -> bool:
	if (node is AudioStreamPlayer or node is AudioStreamPlayer2D) and bool(node.get("playing")):
		return true
	for child: Node in node.get_children():
		if _has_playing_audio(child):
			return true
	return false


func _wait_for(predicate: Callable, label: String) -> bool:
	var until: int = Time.get_ticks_msec() + 12000
	while not bool(predicate.call()):
		if _failed or Time.get_ticks_msec() >= until:
			_fail("等待超时：" + label)
			return false
		await get_tree().process_frame
	return not _failed


func _check(ok: bool, label: String) -> bool:
	_checks += 1
	print("NETWORK_PLAYER_MOTION_DUAL_CHECK %s role=%s case=%d %s" % [
		"PASS" if ok else "FAIL", "host" if _host else "client", _case, label])
	if not ok:
		_fail(label)
	return ok


func _fail(reason: String) -> void:
	if _failed:
		return
	_failed = true
	push_error("NETWORK_PLAYER_MOTION_DUAL_FAILED role=%s case=%d %s" % [
		"host" if _host else "client", _case, reason])
	if is_instance_valid(_stats) and not _stats.is_inside_tree():
		get_tree().root.add_child(_stats)
	get_tree().quit(1)
