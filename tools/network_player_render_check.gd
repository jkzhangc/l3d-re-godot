extends Node2D

## 独立渲染诊断：真实 Player + 网络表现入口 + 相机，无战役、存档或配置写入。
## 需真实渲染器（不用 --headless）；截图只写 .workbuddy/tmp。
const PLAYER: PackedScene = preload("res://object/player.tscn")
const CHARACTER: CharacterData = preload("res://object/character_nobita.tres")
const WALK = preload("res://script/vx_walk_sheet.gd")
const OTHER_CHARACTER: CharacterData = preload("res://object/character_shizuka.tres")


class NetStub extends RefCounted:
	var is_host: bool = false
	var my_peer_id: int = 2


class WorldProbe extends "res://script/network_world.gd":
	func _ready() -> void:
		set_process(false)
		set_physics_process(false)

	func _exit_tree() -> void:
		pass


class ClockInterp extends "res://script/network_snapshot_interp.gd":
	var now: float = 0.0

	func _now() -> float:
		return now


var _viewport: SubViewport
var _player: CharacterBody2D
var _camera: Camera2D
var _failures: int = 0
var _checks: int = 0
var _deadline: int = 0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_deadline = Time.get_ticks_msec() + 60000
	call_deferred("_run")


func _process(_delta: float) -> void:
	if Time.get_ticks_msec() > _deadline:
		push_error("NETWORK_PLAYER_RENDER_CHECK deadline")
		get_tree().quit(1)


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
	print("NETWORK_PLAYER_RENDER_CHECK %s %s" % ["PASS" if ok else "FAIL", label])


func _run() -> void:
	Director.set_process(false)
	Director.set_physics_process(false)
	ChapterStats.set_process(false)
	TimedChallenge.set_process(false)
	_viewport = SubViewport.new()
	_viewport.size = Vector2i(256, 192)
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_viewport.transparent_bg = false
	_viewport.world_2d = World2D.new()
	_viewport.canvas_item_default_texture_filter = get_viewport().canvas_item_default_texture_filter
	_viewport.snap_2d_transforms_to_pixel = bool(ProjectSettings.get_setting("rendering/2d/snap/snap_2d_transforms_to_pixel"))
	add_child(_viewport)
	var world := Node2D.new()
	_viewport.add_child(world)
	_camera = Camera2D.new()
	_camera.position = Vector2(128.0, 96.0)
	_camera.zoom = Vector2(2.0, 2.0)
	world.add_child(_camera)
	_player = PLAYER.instantiate() as CharacterBody2D
	_player.configure_network_entity(1, 1)
	_player.current_character = CHARACTER
	_player.position = Vector2(128.0, 112.0)
	world.add_child(_player)
	# 保留生产精灵、动画及快照写入入口，只关闭与该孤立地图无关的数值/卡墙自救调度。
	_player.set_process(false)
	_player.animation_timer.stop()
	var state := PlayerState.new()
	state.character = CHARACTER
	state.character_path = CHARACTER.resource_path
	state.current_hp = _player.max_hp
	state.owner_peer_id = 1
	Players.add_seat(state)
	Players.register_entity(_player, state.seat_index)
	_check(is_equal_approx(_player._remote_interp._expected_interval, _player.NETWORK_SNAPSHOT_INTERVAL),
		"真实Player构造使用60Hz节拍保护，未启用外推")
	_test_reliable_resync(state)
	_player.current_character = CHARACTER
	_player._apply_current_character_data(CHARACTER)
	_player.apply_network_health_state(_player.max_hp, false, false)
	_check(not _player.network_local_prediction and _player.network_controlled,
		"真实远端 Player，不冒充本地预测")
	_check(_viewport.canvas_item_default_texture_filter == Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST,
		"运行时 viewport 确实为最近邻过滤")
	print("NETWORK_PLAYER_RENDER_DIAG renderer=%s filter=%s texture=%s physics_interp=%s" % [
		RenderingServer.get_current_rendering_method(), _player.sprite.texture_filter,
		_player.sprite.texture.get_class(), get_tree().physics_interpolation])
	for walking: bool in [true, false]:
		for fractional: float in [0.0, 0.25, 0.5, 0.75]:
			_player.apply_network_presentation(Vector2(128.0 + fractional, 112.0), 0, true, walking, true)
			_player.animation_timer.stop()
			_player.set("_anim_step", 1)
			_player._refresh_sprite()
			_camera.position = Vector2(128.0 + fractional * 0.63, 96.0)
			_camera.force_update_scroll()
			await RenderingServer.frame_post_draw
			var image: Image = _viewport.get_texture().get_image()
			_check(image != null and not image.is_empty(), "实际 GPU 帧可读取 walk=%s frac=%s" % [walking, fractional])
			if image == null or image.is_empty():
				get_tree().quit(1)
				return
			var source: Image = _diffuse_image(_player.sprite.texture)
			var frame: Rect2 = _player.sprite.region_rect
			var expected: Dictionary = {}
			for y: int in range(int(frame.position.y), int(frame.end.y)):
				for x: int in range(int(frame.position.x), int(frame.end.x)):
					var color: Color = source.get_pixel(x, y)
					if color.a > 0.999:
						expected[_rgb_key(color)] = true
			# 不以平均颜色/锐度主观打分：只判断内部不透明像素是否被混出新颜色。
			var changed: int = 0
			var opaque: int = 0
			var background: Color = image.get_pixel(0, 0)
			for y: int in range(image.get_height()):
				for x: int in range(image.get_width()):
					var color: Color = image.get_pixel(x, y)
					if color.is_equal_approx(background):
						continue
					opaque += 1
					if not _near_palette(color, expected):
						changed += 1
			print("NETWORK_PLAYER_RENDER_DIAG walk=%s frac=%s pixels=%d non_palette=%d" % [walking, fractional, opaque, changed])
			if fractional == 0.5:
				image.save_png("res://.workbuddy/tmp/remote_player_%s.png" % ("walk" if walking else "run"))
			_check(opaque > 100 and changed == 0, "远端行走/跑步亚像素位置未产生双线性混色")
	await _test_continuous_motion()
	_viewport.queue_free()
	await get_tree().process_frame
	print("NETWORK_PLAYER_RENDER_CHECK COMPLETE checks=%d failures=%d" % [_checks, _failures])
	get_tree().quit(0 if _failures == 0 else 1)


func _test_reliable_resync(state: PlayerState) -> void:
	# 不替换 _ensure_client_player 或 Player 表现；只隔离自动开局与RPC发送边界。
	var world := WorldProbe.new()
	world.net = NetStub.new()
	add_child(world)
	world._initial_world_received = true
	world._players[1] = {"node": _player, "state": state, "input": Vector2.ZERO}
	var clock := ClockInterp.new(_player.NETWORK_RENDER_DELAY, _player.NETWORK_MAX_RENDER_DELAY)
	_player.set("_remote_interp", clock)
	clock.now = 1.0
	clock._interval_ema = 1.0 / 60.0
	_player.apply_network_presentation(Vector2(128.0, 112.0), 2, true, true, true)
	clock.now += 1.0 / 60.0
	_player.apply_network_presentation(Vector2(130.0, 112.0), 2, true, true)
	var packet: Dictionary = {"peer_id": 1, "character_path": CHARACTER.resource_path,
		"position": Vector2(132.0, 112.0), "facing": 2, "hp": _player.max_hp,
		"moving": true, "walking": true, "dead": false}
	var before: int = clock._samples.size()
	var position_before: Vector2 = _player.global_position
	_player.set("_anim_step", 2)
	clock.now += 1.0 / 60.0
	world._ensure_client_player(1, packet, true)
	_check(clock._samples.size() == before + 1, "真实可靠同步入口每包只追加一次位置")
	_check(is_equal_approx(clock._interval_ema, 1.0 / 60.0), "可靠同步不以零间隔污染EMA")
	_check(_player.global_position == position_before and int(_player.get("_anim_step")) == 2,
		"可靠软同步不硬切位置或重置踏步相位")
	before = clock._samples.size()
	packet["position"] = Vector2(134.0, 112.0)
	clock.now += 1.0 / 60.0
	world._ensure_client_player(1, packet, false)
	_check(clock._samples.size() == before + 1 and is_zero_approx(clock.render_delay() - clock.base_delay()),
		"后续正常60Hz热包不因重复样本误触发增缓冲")
	packet["character_path"] = OTHER_CHARACTER.resource_path
	packet["position"] = Vector2(136.0, 112.0)
	packet["moving"] = false
	clock.now += 1.0 / 60.0
	world._ensure_client_player(1, packet, true)
	_check(_player.current_character.character_id == OTHER_CHARACTER.character_id
		and _player.max_hp == OTHER_CHARACTER.get_effective_max_hp() and not bool(_player.get("_moving")),
		"可靠包仍更新角色参数与起停外观")
	var far_position: Vector2 = _player.global_position + Vector2(_player.NETWORK_RESYNC_SNAP_DISTANCE + 8.0, 0.0)
	packet["position"] = far_position
	clock.now += 1.0 / 60.0
	world._ensure_client_player(1, packet, true)
	_check(_player.global_position == far_position and clock._samples.size() == 1,
		"大偏差仍硬校准且不再追加同位置样本")
	packet["hp"] = 0.0
	packet["dead"] = true
	packet["downed"] = true
	packet["position"] = far_position + Vector2(2.0, 0.0)
	world._ensure_client_player(1, packet, true)
	_check(_player.is_network_dead() and _player.network_downed
		and world._players[1]["downed"] and not world._players[1]["dead"]
		and _player.global_position == packet["position"], "倒地权威状态与坐标仍对齐")
	packet["downed"] = false
	world._ensure_client_player(1, packet, true)
	_check(world._players[1]["dead"] and not _player.network_downed, "真死亡不误当倒地")
	packet["hp"] = OTHER_CHARACTER.max_hp
	packet["dead"] = false
	packet["moving"] = true
	packet["position"] = far_position + Vector2(4.0, 0.0)
	world._ensure_client_player(1, packet, true)
	_check(not _player.is_network_dead() and bool(_player.get("_moving")), "可靠复活后仍恢复移动外观")
	var latest: Vector2 = _player.get("_network_target_position")
	before = clock._samples.size()
	packet["hp"] = 1.0
	packet["position"] = Vector2.ZERO
	packet["healing_id"] = "first_aid_spray"
	packet["healing_count"] = 2
	world._ensure_client_player(1, packet, false, false)
	_check(clock._samples.size() == before and _player.get("_network_target_position") == latest
		and _player.current_hp > 1.0 and state.healing_item_count == 2,
		"旧可靠包只补库存，不倒灌位置或HP")
	_player.network_local_player = true
	_player.set_network_local_prediction(true)
	var predicted: Vector2 = _player.global_position
	packet["hp"] = _player.max_hp
	packet["position"] = predicted + Vector2(10.0, 0.0)
	world.net.my_peer_id = 1
	world._ensure_client_player(1, packet, true)
	_check(_player.global_position == predicted and _player.get("_network_target_position") == packet["position"],
		"本机预测仍只登记权威纠偏、不强写位置")
	_player.network_local_player = false
	_player.set_network_local_prediction(false)
	world.free()


func _test_continuous_motion() -> void:
	# 注入时钟只用于可重复的到达时刻；仍执行生产缓冲、Player快照入口及_process。
	# 不运行战役/物理，避免无地面探针触发自救；屏幕轨迹与位置采样分开统计。
	for walking: bool in [true, false]:
		var clock := ClockInterp.new(_player.NETWORK_RENDER_DELAY, _player.NETWORK_MAX_RENDER_DELAY)
		_player.set("_remote_interp", clock)
		# 首包后的真实稳态间隔先建基准，避免把构造器10ms初值的收敛当轨迹缺陷。
		clock._interval_ema = 1.0 / 60.0
		clock.now = 10.0
		_player.apply_network_presentation(Vector2(64.0, 112.0), 2, true, walking, true)
		_player.animation_timer.stop()
		_camera.position = Vector2(128.0, 96.0)
		_camera.force_update_scroll()
		var speed: float = _player.walk_speed if walking else _player.run_speed
		var previous_x: float = _player.position.x
		var largest_step: float = 0.0
		var reversals: int = 0
		var plateaus: int = 0
		var tiles := Image.create(256 * 8, 192, false, Image.FORMAT_RGBA8)
		for tick: int in range(61):
			clock.now = 10.0 + float(tick) / 60.0
			_player.apply_network_presentation(Vector2(64.0 + speed * float(tick) / 60.0, 112.0), 2, true, walking)
			_player.animation_timer.stop()
			# 只屏蔽与轨迹无关的周期自救，不替换待测_process里的位置采样。
			_player.set("_stuck_timer", -100.0)
			_player._process(1.0 / 60.0)
			var step: float = _player.position.x - previous_x
			if tick > 3:
				largest_step = maxf(largest_step, step)
				if step < -0.001:
					reversals += 1
				if absf(step) < 0.001:
					plateaus += 1
			previous_x = _player.position.x
			_player.set("_anim_step", (tick / 10) % 4)
			_player._refresh_sprite()
			await RenderingServer.frame_post_draw
			if tick % 8 == 0:
				var frame_image: Image = _viewport.get_texture().get_image()
				frame_image.convert(Image.FORMAT_RGBA8)
				tiles.blit_rect(frame_image, Rect2i(0, 0, 256, 192), Vector2i((tick / 8) * 256, 0))
		_check(reversals == 0 and plateaus == 0 and largest_step <= speed / 60.0 * 1.01,
			"连续60Hz快照的生产显示轨迹无回弹/停跳 walk=%s" % walking)
		print("NETWORK_PLAYER_MOTION_DIAG walk=%s speed=%s largest_step=%s reversals=%d plateaus=%d delay=%s" % [walking, speed, largest_step, reversals, plateaus, clock.render_delay()])
		tiles.save_png("res://.workbuddy/tmp/remote_player_motion_%s.png" % ("walk" if walking else "run"))


func _diffuse_image(texture: Texture2D) -> Image:
	if texture is CanvasTexture:
		return (texture as CanvasTexture).diffuse_texture.get_image()
	return texture.get_image()


func _rgb_key(color: Color) -> Vector3i:
	return Vector3i(roundi(color.r * 255.0), roundi(color.g * 255.0), roundi(color.b * 255.0))


func _near_palette(color: Color, palette: Dictionary) -> bool:
	var key: Vector3i = _rgb_key(color)
	for original: Vector3i in palette:
		if absi(key.x - original.x) <= 1 and absi(key.y - original.y) <= 1 and absi(key.z - original.z) <= 1:
			return true
	return false
