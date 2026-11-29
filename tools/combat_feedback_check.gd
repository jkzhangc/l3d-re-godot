extends Node2D

## 镜头/爆头反馈：真实资源、相机和 Host/Client 表现路径回归。
const SHAKE := preload("res://script/screen_shake.gd")
const CAMERA := preload("res://script/camera_follow.gd")
const ENEMY := preload("res://object/enemy.tscn")
const SPECIAL := preload("res://script/director/special_enemy_data.gd")
const WEAPON := preload("res://script/weapon_data.gd")

class BlastWallProbe extends "res://script/director/blast_wall.gd":
	func _ready() -> void:
		set_process(false)
	func _exit_tree() -> void:
		pass

class FakeClientNet extends RefCounted:
	var is_host: bool = false

class ClientExplosionWorld extends "res://script/network_world.gd":
	var probe_bullet: BulletData
	func _ready() -> void:
		set_physics_process(false)
	func _exit_tree() -> void:
		pass
	func _get_network_bullet_data(_weapon_id: String, _bullet_index: int) -> BulletData:
		return probe_bullet


var _checks: int = 0
var _fails: int = 0
var _camera: Camera2D
var _local: Node2D
var _noise: Array[Vector2] = []


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
	print("COMBAT_FEEDBACK_CHECK %s %s" % ["PASS" if ok else "FAIL", label])


func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	Global._run_active = false
	Global._run_recorded = true
	_check_compile()
	_check_data()
	_local = Node2D.new()
	_local.name = "LocalPlayerProbe"
	add_child(_local)
	Players.register_entity(_local)
	Players.set_local_entity(_local)
	_camera = CAMERA.new()
	_camera.limit_to_map = false
	add_child(_camera)
	_camera.make_current()
	for i: int in range(5):
		await get_tree().process_frame
	_camera._pcam.noise_emitted.connect(func(value: Transform2D) -> void: _noise.append(value.origin))
	_check_shake()
	_check_explosion_paths()
	await _check_death_paths()
	_camera.clear_screen_shake()
	for i: int in range(3):
		await get_tree().process_frame
	_check(_camera.offset.length() < 0.001, "shake restores camera offset without drift")
	Players.unregister_entity(_local)
	print("COMBAT_FEEDBACK_COMPLETE checks=%d failures=%d" % [_checks, _fails])
	get_tree().quit(0 if _fails == 0 else 1)


func _check_compile() -> void:
	for path: String in ["res://script/bullet.gd", "res://script/enemy_rocket.gd",
		"res://script/lock_on_strike.gd", "res://script/throwable_projectile.gd",
		"res://script/player.gd", "res://script/player/PlayerRangedAttackState.gd",
		"res://script/network_world.gd"]:
		var script: Script = load(path) as Script
		_check(script != null and script.can_instantiate(), "compile " + path)


func _check_data() -> void:
	var defaults := WEAPON.new()
	_check(is_zero_approx(defaults.screen_shake_amplitude), "new weapon defaults to no shake")
	var pistol: WeaponData = load("res://object/weapon_pistol.tres")
	var smg: WeaponData = load("res://object/weapon_smg.tres")
	var shotgun: WeaponData = load("res://object/weapon_shotgun.tres")
	var magnum: WeaponData = load("res://object/weapon_magnum.tres")
	var rocket: WeaponData = load("res://object/weapon_rocket_launcher.tres")
	_check(smg.screen_shake_amplitude > 0 and smg.screen_shake_amplitude < pistol.screen_shake_amplitude, "SMG smaller than pistol")
	_check(shotgun.screen_shake_amplitude > pistol.screen_shake_amplitude, "shotgun stronger than pistol")
	_check(shotgun.screen_shake_amplitude >= pistol.screen_shake_amplitude * 2.0, "shotgun has distinct heavy recoil tier")
	for file: String in DirAccess.get_files_at("res://object"):
		if file.begins_with("weapon_") and file.ends_with(".tres"):
			var configured: WeaponData = load("res://object/" + file)
			_check(configured != null and is_finite(configured.screen_shake_amplitude) and configured.screen_shake_amplitude >= 0.0, "valid weapon shake " + file)
	_check(rocket.screen_shake_amplitude > magnum.screen_shake_amplitude, "rocket stronger than magnum")
	var extinguisher: WeaponData = load("res://object/weapon_fire_extinguisher.tres")
	_check(is_zero_approx(extinguisher.screen_shake_amplitude), "extinguisher remains unshaken")
	var hunter: Resource = load("res://tres/specials/ハンター.tres")
	var dog: Resource = load("res://tres/specials/ティンダロス.tres")
	var tyrant: Resource = load("res://tres/specials/タイラントT002.tres")
	_check(is_equal_approx(hunter.frontal_damage_mult, 0.75), "hunter 0.45 -> 0.75")
	_check(is_equal_approx(dog.frontal_damage_mult, 0.1 * 0.75 / 0.45), "explicit special multiplier scales by same ratio")
	_check(is_equal_approx(1.0 - tyrant.frontal_normalize_ratio, 0.4 * 0.75 / 0.45), "normalize scales incoming damage, not resistance-to-immunity")
	for file: String in DirAccess.get_files_at("res://tres/specials"):
		if file.ends_with(".tres"):
			var data: Resource = load("res://tres/specials/" + file)
			_check(data.frontal_damage_mult >= 0.0 and data.frontal_damage_mult <= 1.0, "special valid " + file)
	var info := SPECIAL.new()
	_check(info.frontal_arc_degrees > 0, "frontal arc preserved")


func _check_shake() -> void:
	var near: float = SHAKE.explosion_amplitude(0.0, 96.0)
	var middle: float = SHAKE.explosion_amplitude(128.0, 96.0)
	var far: float = SHAKE.explosion_amplitude(320.0, 96.0)
	_check(near > middle and middle > far and far > 0.0, "continuous explosion distance attenuation")
	_check(is_zero_approx(SHAKE.explosion_amplitude(384.0, 96.0)), "outside explosion shake radius is zero")
	_check(is_zero_approx(SHAKE.explosion_amplitude(0.0, 0.0)), "zero-radius effect does not shake")
	var weapon := WEAPON.new()
	SHAKE.weapon_fired(_local, weapon)
	_check(_camera._shake_impulses.is_empty(), "zero parameter never enqueues a shake")
	weapon.screen_shake_amplitude = 1.0
	var remote := Node2D.new()
	add_child(remote)
	SHAKE.weapon_fired(remote, weapon)
	_check(_camera._shake_impulses.is_empty(), "remote teammate shooting does not shake local camera")
	SHAKE.weapon_fired(_local, weapon)
	_check(_camera._shake_impulses.size() == 1, "local confirmed shot shakes once")
	_camera.clear_screen_shake()
	weapon.is_ranged = false
	SHAKE.weapon_fired(_local, weapon)
	_check(_camera._shake_impulses.is_empty(), "melee is not gun recoil")
	SHAKE.explosion(self, _local.global_position, 96.0)
	_check(_camera._shake_impulses.size() == 1, "explosion uses registered local player")
	var close_amplitude: float = _camera._shake_impulses[0].x
	_camera.clear_screen_shake()
	SHAKE.explosion(self, _local.global_position + Vector2(128, 0), 96.0)
	_check(_camera._shake_impulses[0].x < close_amplitude, "distant explosion has smaller actual queued amplitude")
	_camera.clear_screen_shake()
	_camera._shake_noise.seed = 12345
	_camera.add_screen_shake(8.0, 1.0)
	for i: int in range(120):
		_camera._update_screen_shake(1.0 / 120.0)
	var diagonal: bool = false
	var xs: Dictionary = {}
	var ys: Dictionary = {}
	for sample: Vector2 in _noise:
		diagonal = diagonal or (absf(sample.x) > 0.01 and absf(sample.y) > 0.01)
		xs[signf(sample.x)] = true
		ys[signf(sample.y)] = true
	_check(diagonal and xs.has(-1.0) and xs.has(1.0) and ys.has(-1.0) and ys.has(1.0), "continuous random diagonal and all-quadrant movement")
	_camera._update_screen_shake(0.1)
	_check(_camera._shake_impulses.is_empty(), "shake expires by elapsed time")
	for i: int in range(50):
		_camera.add_screen_shake(5.0, 0.2)
	_check(_camera._shake_impulses.size() <= 32, "rapid fire overlap is bounded")
	_camera.clear_screen_shake()
	remote.queue_free()


func _check_explosion_paths() -> void:
	_camera.clear_screen_shake()
	var bullet: Node2D = load("res://object/bullet.tscn").instantiate()
	bullet._explosion_radius = 96.0
	bullet._explosion_hurts_players = false
	add_child(bullet)
	bullet.global_position = _local.global_position
	bullet._explode()
	_check(_camera._shake_impulses.size() == 1, "authoritative bullet explosion actually enqueues once")
	bullet._explode()
	_check(_camera._shake_impulses.size() == 1, "repeat bullet detonation cannot duplicate shake")
	bullet.queue_free()
	_camera.clear_screen_shake()
	var rocket: Node2D = load("res://object/enemy_rocket.tscn").instantiate()
	rocket._authoritative = false
	add_child(rocket)
	rocket.global_position = _local.global_position
	rocket._explode()
	_check(_camera._shake_impulses.size() == 1, "enemy rocket mirror explosion shakes")
	_camera.clear_screen_shake()
	var throwable: Node2D = load("res://script/throwable_projectile.gd").new()
	throwable._td = ThrowableData.new()
	throwable._td.explosion_radius = 3
	throwable._authoritative = false
	add_child(throwable)
	throwable.global_position = _local.global_position
	throwable._land()
	_check(_camera._shake_impulses.size() == 1, "client grenade landing shakes without damage authority")
	throwable._land()
	_check(_camera._shake_impulses.size() == 1, "duplicate grenade landing cannot duplicate shake")
	_camera.clear_screen_shake()
	var strike: Node2D = load("res://script/lock_on_strike.gd").new()
	strike._bd = BulletData.new()
	strike._bd.explosion_radius = 96.0
	strike._bd.lock_on_marker_texture = GradientTexture2D.new()
	add_child(strike)
	strike._play_explosion_fx(_local.global_position)
	_check(_camera._shake_impulses.size() == 1, "client lock-on explosion shakes")
	strike.queue_free()
	_camera.clear_screen_shake()
	var world := ClientExplosionWorld.new()
	world.net = FakeClientNet.new()
	world.probe_bullet = BulletData.new()
	world.probe_bullet.explosion_radius = 96.0
	add_child(world)
	world.bullet_explode_effect(_local.global_position, "probe", 0)
	_check(_camera._shake_impulses.size() == 1, "client reliable bullet explosion presentation shakes")
	world.queue_free()
	_camera.clear_screen_shake()
	var wall := BlastWallProbe.new()
	var tiles := TileSet.new()
	tiles.tile_size = Vector2i(32, 32)
	var atlas := TileSetAtlasSource.new()
	var texture := GradientTexture2D.new()
	texture.width = 32
	texture.height = 32
	atlas.texture = texture
	atlas.texture_region_size = Vector2i(32, 32)
	atlas.create_tile(Vector2i.ZERO)
	tiles.add_source(atlas, 0)
	wall.tile_set = tiles
	wall.set_cell(Vector2i.ZERO, 0, Vector2i.ZERO)
	add_child(wall)
	wall._apply_destroyed_visual(Vector2.INF, true)
	_check(_camera._shake_impulses.size() == 1, "live placed dynamite / client wall destruction shakes")
	wall._apply_destroyed_visual(Vector2.INF, true)
	_check(_camera._shake_impulses.size() == 1, "duplicate wall flag does not repeat shake")
	_camera.clear_screen_shake()
	wall.set_cell(Vector2i.ZERO, 0, Vector2i.ZERO)
	wall._apply_destroyed_visual(Vector2.INF, false)
	_check(_camera._shake_impulses.is_empty(), "loading already-destroyed wall does not shake")
	wall.queue_free()


func _spawn_enemy(at: Vector2, mirror: bool) -> Node2D:
	var enemy: Node2D = ENEMY.instantiate()
	if mirror:
		enemy.configure_network_entity(100 + _checks, true)
	add_child(enemy)
	enemy.global_position = at
	return enemy


func _check_death_paths() -> void:
	var host := _spawn_enemy(Vector2(100, 100), false)
	var client := _spawn_enemy(Vector2(200, 100), true)
	var snapshot := _spawn_enemy(Vector2(300, 100), true)
	host.headshot_effect_offset = Vector2(13, 21)
	_check(host.get_headshot_pause_duration() >= 1.5, "headshot first frame at least 1.5 seconds")
	host.headshot_pause_frames = 1
	_check(host.get_headshot_pause_duration() >= 1.5, "legacy short settings cannot break 1.5s minimum")
	host._die(true)
	client.apply_network_death(true)
	_check(not client.has_meta("_corpse_tween"), "client corpse lifetime starts after headshot hold like host")
	snapshot.apply_network_presentation(snapshot.position, 0, false, 0.0, -1, true, true)
	var effects: Array[Node] = []
	for child: Node in get_children():
		if child.scene_file_path == host.headshot_effect.resource_path:
			effects.append(child)
	_check(effects.size() == 3, "SP, client RPC and live snapshot each spawn requested headshot animation")
	var shifted: bool = false
	for fx: Node2D in effects:
		shifted = shifted or fx.global_position.is_equal_approx(host.global_position + host.headshot_effect_offset)
	_check(shifted, "headshot supports per-enemy additive offset")
	client.apply_network_death(true)
	client._play_headshot_effect_once()
	_check(get_child_count() > 0 and _count_headshot_fx() == 3, "duplicate reliable death does not repeat FX")
	_check(host.headshot_sound_volume_db > 0.0, "headshot audio gain above old 0dB")
	for enemy: Node2D in [host, client, snapshot]:
		_check(enemy._current_char_index == enemy.headshot_char_index_1, "first headshot frame " + str(enemy.position.x))
	await get_tree().create_timer(1.1).timeout
	# 热快照不能越过首帧截止时间。
	client.apply_network_presentation(client.position, 0, false, 0.0, client.headshot_char_index_2, true, true)
	for enemy: Node2D in [host, client, snapshot]:
		_check(enemy._current_char_index == enemy.headshot_char_index_1, "first frame held after 1.1 seconds " + str(enemy.position.x))
	await get_tree().create_timer(0.55).timeout
	for enemy: Node2D in [host, client, snapshot]:
		_check(enemy._current_char_index == enemy.headshot_char_index_2, "second frame after minimum hold " + str(enemy.position.x))
		_check(enemy.has_meta("_corpse_tween"), "corpse lifetime begins after headshot animation " + str(enemy.position.x))
		enemy.queue_free()
	await get_tree().process_frame


func _count_headshot_fx() -> int:
	var count: int = 0
	for child: Node in get_children():
		if child.scene_file_path == "res://anim/_rvdata_生化计划无名/anim_首とび.tscn":
			count += 1
	return count
