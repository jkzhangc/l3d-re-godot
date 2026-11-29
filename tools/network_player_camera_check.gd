extends Node2D

## 仅诊断：真实远端 Player 的 idle 插值与物理目标镜头的时序 A/B。
## 由主代理串行运行本场景；不使用 --fixed-fps，不手调 Player/Host 帧回调。
## 不载入地图、不写截图/配置/存档/成就；输出坐标不是 GPU 像素锐度结论。
const PLAYER: PackedScene = preload("res://object/player.tscn")
const CHARACTER: CharacterData = preload("res://object/character_nobita.tres")
const CAMERA = preload("res://script/camera_follow.gd")
const HOST = preload("res://addons/phantom_camera/scripts/phantom_camera_host/phantom_camera_host.gd")
const INTERP = preload("res://script/network_snapshot_interp.gd")
const WARMUP_USEC: int = 2000000
const SAMPLE_USEC: int = 2000000
const DEADLINE_USEC: int = 45000000
# 低速使固定镜头的整个四秒轨迹留在 512x384 视口内；两实体始终同向同速。
const SPEED: float = 60.0
const REMOTE_OFFSET: Vector2 = Vector2(0.0, 24.0)
const STEP_EPSILON: float = 0.001


class LegacyMixedPlayer extends "res://script/player.gd":
	func _uses_physics_network_presentation() -> bool:
		return false

var _viewport: SubViewport
var _world: Node2D
var _target: CharacterBody2D
var _player: CharacterBody2D
var _camera: Camera2D
var _host: Node
var _driving: bool = false
var _physics_ticks: int = 0
var _deadline: int = 0
var _finishing: bool = false
var _failures: int = 0
var _checks: int = 0
var _old_max_fps: int = 0
var _old_vsync: int = 0
var _saved_modes: Dictionary = {}
var _results: Dictionary = {}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = 1000
	# 在 Host 的物理优先级 300 前推进目标并提交生产快照入口。
	process_physics_priority = -100
	_deadline = Time.get_ticks_usec() + DEADLINE_USEC
	_old_max_fps = Engine.max_fps
	_old_vsync = DisplayServer.window_get_vsync_mode()
	Engine.max_fps = 120
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	for singleton: Node in [Director, ChapterStats, TimedChallenge]:
		_saved_modes[singleton] = singleton.process_mode
		singleton.process_mode = Node.PROCESS_MODE_DISABLED
	call_deferred("_run")


func _process(_delta: float) -> void:
	if not _finishing and Time.get_ticks_usec() >= _deadline:
		_check(false, "总 deadline 45 秒超时")
		_finishing = true
		call_deferred("_finish")


func _physics_process(delta: float) -> void:
	if not _driving or _finishing:
		return
	_physics_ticks += 1
	_target.position.x += SPEED * delta
	_target.velocity = Vector2(SPEED, 0.0)
	_player.apply_network_presentation(_target.global_position + REMOTE_OFFSET, 2, true, true)


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
	print("NETWORK_PLAYER_CAMERA_CHECK %s %s" % ["PASS" if ok else "FAIL", label])


func _run() -> void:
	print("NETWORK_PLAYER_CAMERA_DIAG 环境 %s" % JSON.stringify({
		"renderer": RenderingServer.get_current_rendering_method(),
		"physics_interpolation": get_tree().physics_interpolation,
		"physics_hz": Engine.physics_ticks_per_second,
		"max_fps": Engine.max_fps,
		"vsync": DisplayServer.window_get_vsync_mode(),
		"speed_world_px_s": SPEED,
		"clock": "采集 Time.get_ticks_usec；生产插值器原样 Time.get_ticks_msec",
		"warmup_s": 2.0, "sample_s": 2.0,
	}))
	for case_name: String in ["fixed", "production_auto", "diagnostic_idle", "production_client"]:
		await _run_case(case_name)
		if _finishing:
			return
		_cleanup_fixture()
		# 让 deferred 注册/注销信号在下一例之前自然排空。
		await get_tree().process_frame
	_check(_results.size() == 4, "固定/AUTO/IDLE/Client 四例均完成采样")
	if _results.has("production_client") and _results.has("production_auto"):
		var client_std: float = float(_results["production_client"]["step_std"])
		var auto_std: float = float(_results["production_auto"]["step_std"])
		_check(client_std < auto_std * 0.75, "Client生产采样与AUTO镜头同拍，降低远端交替步幅")
		var local_std: float = float(_results["production_client"]["local_sprite_step"]["std"])
		_check(local_std < 0.1, "不把远端抖动转给本地玩家精灵")
	if _results.has("production_auto") and _results.has("diagnostic_idle"):
		print("NETWORK_PLAYER_CAMERA_DIAG A_B %s" % JSON.stringify({
			"AUTO": _results["production_auto"], "IDLE": _results["diagnostic_idle"],
			"boundary": "仅比较真实调度坐标；非零步幅、反向步幅和 A/B 差异均不判失败，不代表模糊已修复",
		}))
	_finishing = true
	_finish()


func _create_fixture(case_name: String) -> void:
	Players.clear_seats()
	_viewport = SubViewport.new()
	_viewport.size = Vector2i(512, 384)
	_viewport.world_2d = World2D.new()
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_viewport.canvas_item_default_texture_filter = get_viewport().canvas_item_default_texture_filter
	_viewport.snap_2d_transforms_to_pixel = bool(ProjectSettings.get_setting("rendering/2d/snap/snap_2d_transforms_to_pixel", false))
	_viewport.snap_2d_vertices_to_pixel = bool(ProjectSettings.get_setting("rendering/2d/snap/snap_2d_vertices_to_pixel", false))
	add_child(_viewport)
	_world = Node2D.new()
	_viewport.add_child(_world)
	_target = PLAYER.instantiate() as CharacterBody2D
	_target.name = "LocalPhysicsTarget"
	_target.configure_network_entity(2, 2)
	_target.current_character = CHARACTER
	_target.network_local_player = true
	_target.set_network_local_prediction(case_name == "production_client")
	_target.set("_stuck_timer", -1000.0)
	var local_state := PlayerState.new()
	local_state.character = CHARACTER
	local_state.character_path = CHARACTER.resource_path
	local_state.owner_peer_id = 2
	Players.add_seat(local_state)
	Players.register_entity(_target, local_state.seat_index)
	Players.set_local_entity(_target)
	_world.add_child(_target)
	# 目标位置只由本诊断的物理 driver 推进；不注入或手调镜头/远端回调。
	_target.set_process(false)
	_player = PLAYER.instantiate() as CharacterBody2D
	if case_name == "production_auto":
		# 对照只恢复旧版逐渲染帧位置采样；快照、插值和相机仍是生产实现。
		_player.set_script(LegacyMixedPlayer)
	_player.name = "RemotePlayer"
	_player.configure_network_entity(1, 1)
	_player.current_character = CHARACTER
	_player.position = REMOTE_OFFSET
	_player.set("_stuck_timer", -1000.0)
	# 座位先于 Player 入树，避免子节点 ready 或首次 _process 懒建正式座位。
	var remote_state := PlayerState.new()
	remote_state.character = CHARACTER
	remote_state.character_path = CHARACTER.resource_path
	remote_state.current_hp = float(CHARACTER.get_effective_max_hp())
	remote_state.current_tp = CHARACTER.get_effective_max_tp()
	remote_state.owner_peer_id = 1
	Players.add_seat(remote_state)
	Players.register_entity(_player, remote_state.seat_index)
	_world.add_child(_player)
	_player.apply_network_presentation(REMOTE_OFFSET, 2, true, true, true)
	_camera = CAMERA.new() as Camera2D
	_camera.name = "DiagnosticCamera"
	_camera.set("limit_to_map", false)
	_camera.set("follow_enabled", case_name != "fixed")
	if case_name == "fixed":
		_camera.position = Vector2(SPEED * 2.0, 0.0)
	_world.add_child(_camera)
	_camera.make_current()
	if case_name != "fixed":
		_camera.set_follow_target(_target)
	_physics_ticks = 0


func _run_case(case_name: String) -> void:
	_create_fixture(case_name)
	# Host._ready 内含 await process_frame；这里不提前改变未激活 Host 的模式。
	for frame: int in range(4):
		await get_tree().process_frame
		if _finishing:
			return
	_host = _camera.get("_pcam_host") as Node
	_check(_player.scene_file_path == "res://object/player.tscn"
		and _player.network_controlled and not _player.network_local_player
		and not _player.network_local_prediction and _player.is_processing(),
		"%s：真实远端 Player 自动 process，无本地预测" % case_name)
	_check(_player.get("_remote_interp").get_script() == INTERP,
		"%s：生产插值器与原始时钟，无理想时间注入" % case_name)
	_check(Players.seat_count() == 2 and Players.get_state_for_entity(_player) == Players.get_seat(1)
		and Players.get_local_entity() == _target, "%s：显式座位与本地物理目标绑定" % case_name)
	if case_name == "fixed":
		_check(_host == null and not _camera.follow_enabled, "fixed：相机入树前关闭跟随，未创建 Host")
	else:
		var active_ok: bool = is_instance_valid(_host) and _host.get_active_pcam() == _camera.get("_pcam")
		_check(active_ok, "%s：真实 Host 已激活本 fixture PhantomCamera" % case_name)
		if not active_ok:
			return
		if case_name == "diagnostic_idle":
			_host.set("interpolation_mode", HOST.InterpolationMode.IDLE)
		var physics_case: bool = case_name != "diagnostic_idle"
		var expected_mode: int = HOST.InterpolationMode.AUTO if physics_case else HOST.InterpolationMode.IDLE
		_check(_host.is_physics_based() == physics_case
			and _host.get("interpolation_mode") == expected_mode
			and _host.get_active_pcam().follow_target == _target,
			"%s：Host 目标与 physics_based 分支正确" % case_name)
	_check(_viewport.get_camera_2d() == _camera, "%s：SubViewport 活动相机正确" % case_name)
	_driving = true
	var warmup_start: int = Time.get_ticks_usec()
	while Time.get_ticks_usec() - warmup_start < WARMUP_USEC:
		await RenderingServer.frame_post_draw
		if _finishing:
			return
	var samples: Array[Dictionary] = []
	var sample_start: int = Time.get_ticks_usec()
	while samples.is_empty() or int(samples[-1]["us"]) - sample_start < SAMPLE_USEC:
		await RenderingServer.frame_post_draw
		if _finishing:
			return
		var now: int = Time.get_ticks_usec()
		if samples.is_empty():
			sample_start = now
		# frame_post_draw 在真实 Player idle 与 Host 300 优先级调度之后采集。
		# 不强制更新 Camera2D scroll，否则会掩盖生产相机的调度行为。
		var canvas: Transform2D = _camera.get_canvas_transform()
		var screen: Vector2 = canvas * _player.global_position
		var local_screen: Vector2 = canvas * _target.global_position
		var gap: Vector2 = _player.global_position - _target.global_position
		var delay: float = _player.get("_remote_interp").render_delay()
		if not (screen.is_finite() and gap.is_finite() and canvas.origin.is_finite()
			and canvas.x.is_finite() and canvas.y.is_finite()
			and _camera.global_position.is_finite() and is_finite(delay)):
			_check(false, "%s：采集包含 NaN/Inf" % case_name)
			_driving = false
			return
		samples.append({"us": now, "physics": Engine.get_physics_frames(), "ticks": _physics_ticks,
			"screen": screen.x, "screen_y": screen.y, "local_screen": local_screen.x,
		"local_sprite_screen": (canvas * _target.sprite.global_position).x, "world": _player.global_position.x,
			"camera": _camera.global_position.x, "gap": gap.x,
			"canvas_x": canvas.origin.x, "delay_ms": delay * 1000.0})
	_driving = false
	_report(case_name, samples)


func _report(case_name: String, samples: Array[Dictionary]) -> void:
	_check(samples.size() >= 30, "%s：至少 30 个真实绘制帧样本" % case_name)
	if samples.size() < 2:
		return
	var elapsed: float = float(int(samples[-1]["us"]) - int(samples[0]["us"])) / 1000000.0
	var physics_advance: int = int(samples[-1]["physics"]) - int(samples[0]["physics"])
	var driver_advance: int = int(samples[-1]["ticks"]) - int(samples[0]["ticks"])
	_check(elapsed >= 2.0 and physics_advance >= 30 and physics_advance == driver_advance,
		"%s：采样至少 2 秒，SceneTree 物理帧与 driver 同步推进" % case_name)
	var screen_steps: Array[float] = []
	var local_steps: Array[float] = []
	var local_sprite_steps: Array[float] = []
	var world_steps: Array[float] = []
	var camera_steps: Array[float] = []
	var canvas_steps: Array[float] = []
	var frame_ms: Array[float] = []
	var physics_steps: Array[float] = []
	var screen_positions: Array[float] = []
	var gaps: Array[float] = []
	var delays: Array[float] = []
	var same_physics: Array[float] = []
	var next_physics: Array[float] = []
	var multiple_physics: Array[float] = []
	var residuals: Array[float] = []
	var reverse_count: int = 0
	var plateau_count: int = 0
	# 线性去趋势峰峰值用于固定镜头；跟随镜头同时保留原始屏幕峰峰值。
	var mean_time: float = 0.0
	var mean_screen: float = 0.0
	for row: Dictionary in samples:
		mean_time += float(int(row["us"]) - int(samples[0]["us"])) / 1000000.0
		mean_screen += float(row["screen"])
	mean_time /= float(samples.size())
	mean_screen /= float(samples.size())
	var covariance: float = 0.0
	var time_variance: float = 0.0
	for row: Dictionary in samples:
		var centered_time: float = float(int(row["us"]) - int(samples[0]["us"])) / 1000000.0 - mean_time
		covariance += centered_time * (float(row["screen"]) - mean_screen)
		time_variance += centered_time * centered_time
	var slope: float = covariance / maxf(time_variance, 0.000001)
	for index: int in range(samples.size()):
		var row: Dictionary = samples[index]
		screen_positions.append(float(row["screen"]))
		gaps.append(float(row["gap"]))
		delays.append(float(row["delay_ms"]))
		var seconds: float = float(int(row["us"]) - int(samples[0]["us"])) / 1000000.0
		residuals.append(float(row["screen"]) - mean_screen - slope * (seconds - mean_time))
		if index == 0:
			continue
		var previous: Dictionary = samples[index - 1]
		var step: float = float(row["screen"]) - float(previous["screen"])
		var advance: int = int(row["physics"]) - int(previous["physics"])
		screen_steps.append(step)
		local_steps.append(float(row["local_screen"]) - float(previous["local_screen"]))
		local_sprite_steps.append(float(row["local_sprite_screen"]) - float(previous["local_sprite_screen"]))
		world_steps.append(float(row["world"]) - float(previous["world"]))
		camera_steps.append(float(row["camera"]) - float(previous["camera"]))
		canvas_steps.append(float(row["canvas_x"]) - float(previous["canvas_x"]))
		frame_ms.append(float(int(row["us"]) - int(previous["us"])) / 1000.0)
		physics_steps.append(float(advance))
		if advance == 0:
			same_physics.append(step)
		elif advance == 1:
			next_physics.append(step)
		else:
			multiple_physics.append(step)
		if step < -STEP_EPSILON:
			reverse_count += 1
		if absf(step) <= STEP_EPSILON:
			plateau_count += 1
	var position_stats: Dictionary = _stats(screen_positions)
	var residual_stats: Dictionary = _stats(residuals)
	var summary: Dictionary = {
		"frames": samples.size(), "elapsed_s": elapsed,
		"actual_render_fps": float(samples.size() - 1) / maxf(elapsed, 0.000001),
		"physics_frames_advanced": physics_advance, "driver_ticks_advanced": driver_advance,
		"actual_physics_hz": float(physics_advance) / maxf(elapsed, 0.000001),
		"physics_based": _host.is_physics_based() if is_instance_valid(_host) else false,
		"camera_process_callback": _camera.process_callback,
		"host_process_priority": _host.process_priority if is_instance_valid(_host) else -1,
		"host_physics_priority": _host.process_physics_priority if is_instance_valid(_host) else -1,
		"screen_x": position_stats, "screen_span_px": float(position_stats["max"]) - float(position_stats["min"]),
		"detrended_screen": residual_stats,
		"detrended_jitter_p2p_px": float(residual_stats["max"]) - float(residual_stats["min"]),
		"screen_drift_px_s": slope, "reverse_steps": reverse_count, "plateau_steps": plateau_count,
		"step_std": _stats(screen_steps).get("std", 0.0),
		"local_body_step": _stats(local_steps), "local_sprite_step": _stats(local_sprite_steps),
		"step_same_physics": _stats(same_physics).get("mean", 0.0),
		"step_next_physics": _stats(next_physics).get("mean", 0.0),
	}
	_results[case_name] = summary
	print("NETWORK_PLAYER_CAMERA_DIAG %s SUMMARY %s" % [case_name, JSON.stringify(summary)])
	print("NETWORK_PLAYER_CAMERA_DIAG %s DISTRIBUTION %s" % [case_name, JSON.stringify({
		"screen_step_px": _stats(screen_steps, true), "remote_world_step_px": _stats(world_steps),
		"camera_world_step_px": _stats(camera_steps), "canvas_origin_step_px": _stats(canvas_steps),
		"render_interval_ms": _stats(frame_ms),
		"physics_advance_per_render": _stats(physics_steps, true),
		"screen_step_same_physics": _stats(same_physics, true),
		"screen_step_next_physics": _stats(next_physics, true),
		"screen_step_multiple_physics": _stats(multiple_physics, true),
		"remote_minus_local_world_px": _stats(gaps), "production_delay_ms": _stats(delays),
	})])


func _stats(values: Array[float], histogram: bool = false) -> Dictionary:
	if values.is_empty():
		return {"count": 0}
	var ordered: Array[float] = values.duplicate()
	ordered.sort()
	var mean: float = 0.0
	for value: float in ordered:
		mean += value
	mean /= float(ordered.size())
	var variance: float = 0.0
	for value: float in ordered:
		variance += (value - mean) * (value - mean)
	var result: Dictionary = {"count": ordered.size(), "min": ordered[0], "max": ordered[-1],
		"mean": mean, "std": sqrt(variance / float(ordered.size())),
		"p05": ordered[int(float(ordered.size() - 1) * 0.05)],
		"p50": ordered[int(float(ordered.size() - 1) * 0.50)],
		"p95": ordered[int(float(ordered.size() - 1) * 0.95)]}
	if histogram:
		var buckets: Dictionary = {}
		for value: float in ordered:
			var key: String = "%.2f" % (float(roundi(value * 4.0)) / 4.0)
			buckets[key] = int(buckets.get(key, 0)) + 1
		result["histogram_bin_0_25"] = buckets
	return result


func _cleanup_fixture() -> void:
	_driving = false
	if is_instance_valid(_camera):
		_camera.set_follow_target(null)
		_camera.get_parent().remove_child(_camera)
		_camera.free()
	_camera = null
	_host = null
	if is_instance_valid(_player):
		_player.get_parent().remove_child(_player)
		_player.free()
	_player = null
	if is_instance_valid(_target):
		Players.unregister_entity(_target)
		_target.get_parent().remove_child(_target)
		_target.free()
	_target = null
	if is_instance_valid(_viewport):
		remove_child(_viewport)
		_viewport.free()
	_viewport = null
	_world = null
	Players.clear_seats()


func _stop_audio(node: Node) -> void:
	if node is AudioStreamPlayer or node is AudioStreamPlayer2D or node is AudioStreamPlayer3D:
		node.stop()
	for child: Node in node.get_children():
		_stop_audio(child)


func _finish() -> void:
	_cleanup_fixture()
	_stop_audio(get_tree().root)
	Engine.max_fps = _old_max_fps
	DisplayServer.window_set_vsync_mode(_old_vsync)
	for singleton: Node in _saved_modes:
		if is_instance_valid(singleton):
			singleton.process_mode = int(_saved_modes[singleton])
	_saved_modes.clear()
	print("NETWORK_PLAYER_CAMERA_CHECK COMPLETE checks=%d failures=%d cases=%d" % [_checks, _failures, _results.size()])
	get_tree().quit(0 if _failures == 0 else 1)
