extends Node2D

## 实装视觉验收：实际地图/丧尸/原始爆头动画，另采样实际 Camera2D 输出。
const MAP := preload("res://scene/maps/突袭-第一关-街道.tscn")
const ENEMY := preload("res://object/enemy.tscn")
const SHAKE := preload("res://script/screen_shake.gd")
var _directory: String = ""

func _ready() -> void:
	await get_tree().process_frame
	Global._run_active = false
	Global._run_recorded = true
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--capture-dir="):
			_directory = arg.trim_prefix("--capture-dir=")
	if _directory.is_empty():
		get_tree().quit(1)
		return
	var map: Node = MAP.instantiate()
	add_child(map)
	for i: int in range(50):
		await get_tree().physics_frame
	Director.set_process(false)
	var player: Node2D = Players.get_local_entity()
	var camera: Camera2D = get_viewport().get_camera_2d()
	if not is_instance_valid(player) or not is_instance_valid(camera):
		push_error("COMBAT_VISUAL_FAILED missing gameplay player/camera")
		get_tree().quit(1)
		return
	player.set_physics_process(false)
	var sm: Node = player.get_node_or_null("StateMachine")
	if sm:
		sm.process_mode = Node.PROCESS_MODE_DISABLED
	var actor_parent: Node = player.get_parent()
	var enemy: Node2D = ENEMY.instantiate()
	actor_parent.add_child(enemy)
	enemy.global_position = player.global_position + Vector2(80, 0)
	enemy._die(true)
	await get_tree().create_timer(0.07).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(_directory.path_join("headshot_effect_ingame.png"))
	print("COMBAT_VISUAL_CAPTURE headshot_effect_ingame.png")
	await get_tree().create_timer(0.7).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(_directory.path_join("headshot_first_frame_ingame.png"))
	await get_tree().create_timer(0.85).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(_directory.path_join("headshot_second_frame_ingame.png"))
	# 从真实镜头读出，不能只验证噪声信号：避免 PhantomHost 接入失效。
	var pistol: WeaponData = load("res://object/weapon_pistol.tres")
	var shotgun: WeaponData = load("res://object/weapon_shotgun.tres")
	var pistol_peak: float = await _measure_shake(camera, player, pistol)
	var shotgun_peak: float = await _measure_shake(camera, player, shotgun)
	var near_peak: float = await _measure_shake(camera, player, null, 0.0)
	var far_peak: float = await _measure_shake(camera, player, null, 192.0)
	var restored: bool = camera.offset.length() < 0.001
	print("COMBAT_VISUAL_CAMERA pistol=%.4f shotgun=%.4f near_explosion=%.4f far_explosion=%.4f restored=%s" % [pistol_peak, shotgun_peak, near_peak, far_peak, restored])
	var ok: bool = pistol_peak > 0.01 and shotgun_peak > pistol_peak * 2.0 and near_peak > far_peak * 2.0 and far_peak > 0.01 and restored
	print("COMBAT_VISUAL_COMPLETE pass=%s" % ok)
	# 与其它地图 harness 一样不走结算，不写玩家持久化。
	get_tree().quit(0 if ok else 1)


func _measure_shake(camera: Camera2D, player: Node2D, weapon: WeaponData, distance: float = 0.0) -> float:
	# 固定测试噪声以可比；生产随机种子与战斗 RNG 不受此影响。
	camera.clear_screen_shake()
	camera._shake_noise.seed = 20947
	camera._shake_clock = 0.0
	if weapon != null:
		SHAKE.weapon_fired(player, weapon)
	else:
		SHAKE.explosion(player, player.global_position + Vector2(distance, 0.0), 96.0)
	var peak: float = 0.0
	var diagonal: bool = false
	for i: int in range(45):
		await get_tree().physics_frame
		peak = maxf(peak, camera.offset.length())
		diagonal = diagonal or (absf(camera.offset.x) > 0.001 and absf(camera.offset.y) > 0.001)
	return peak if diagonal else 0.0
