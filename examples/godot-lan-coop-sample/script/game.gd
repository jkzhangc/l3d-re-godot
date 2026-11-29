extends Node2D

## 游戏世界层（对应主项目 `script/network_world.gd` 的精简骨架）。
##
## ── 一句话架构 ────────────────────────────────────────────────
## **世界只有一份，在房主机器上。客户端是"带预测的渲染器"。**
##
## ── 三层数据流 ────────────────────────────────────────────────
##   Layer 0  连接层（Net）：握手、名单、切图、RTT。不碰实体。
##   Layer 1  可靠事件（reliable）：生成 / 销毁 / 掉线 / 换图。绝不能丢。
##   Layer 2  高频状态（unreliable_ordered）：位置、血量。丢了下一包覆盖。
##   Layer 3  本地表现：插值、预测、动画。绝不反向修改权威数据。
##
## ── 为什么不用 MultiplayerSpawner / MultiplayerSynchronizer ────
## 自动复制能把"看得见的属性"同步过去，但它把**生命周期**和**协议**藏进了引擎：
##   · 属性路径写错时静默不同步，日志里看不出来
##   · 无法按实体类别做不同频率/不同通道
##   · 无法做"快照只构一次发给 N 个客户端"这类优化
##   · 出问题时只能猜"到底是没生成、没同步、还是被覆盖了"
## 显式 RPC 的代价是要自己写 6 个函数，收益是每一步都可断点、可打日志、可压测。

const PLAYER_ENTITY := preload("res://script/player_entity.gd")

## 玩家节点的三种模式（与 player_entity.gd 的 Mode 枚举一一对应）。
## 这里用本地常量而不是 `PLAYER_ENTITY.Mode.X`，是为了让 `node.mode` 的比较
## 不依赖跨脚本枚举解析 —— 在动态类型节点上做静态枚举访问很容易踩到空值。
const MODE_AUTHORITY := 0
const MODE_REMOTE := 1
const MODE_LOCAL := 2

## 快照频率。60Hz 是主项目当前取值：
## 局域网带宽充裕，位置更新越密，客户端插值缓冲越短、手感越跟手。
## 互联网场景可降到 20~30Hz，代价是插值延迟变长。
const PLAYER_SNAPSHOT_INTERVAL := 1.0 / 60.0
const ENEMY_SNAPSHOT_INTERVAL := 1.0 / 60.0
const INPUT_INTERVAL := 1.0 / 60.0
## 可靠重同步周期。不可靠通道丢包时靠它兜底收敛，
## 同时它也是"迟到加入的客户端补齐世界"的手段。
const RELIABLE_RESYNC_INTERVAL := 2.0
## 远端输入超时（秒）。客户端掉线但 ENet 还没触发断开时，
## 它的玩家会一直按最后一次输入往一个方向走 —— 必须在 Host 侧清零。
const REMOTE_INPUT_TIMEOUT := 0.20

const PLAYER_SPEED := 220.0
const PLAYER_MAX_HP := 100.0
const ENEMY_SPEED := 70.0
const ENEMY_MAX_HP := 60.0
const ENEMY_DAMAGE := 10.0
const BULLET_SPEED := 700.0
const BULLET_TTL := 1.4
const BULLET_DAMAGE := 34.0
const FIRE_COOLDOWN := 0.22
const ARENA := Rect2(-740.0, -400.0, 1480.0, 800.0)

## 单条玩家热包的字节预算（主项目同值）。
## 4 人同帧共享一份快照，超了就会顶到 ENet MTU（1392B）→ 引擎直接丢包。
const PLAYER_HOT_ROW_MAX_BYTES := 320
## 敌人快照每片最多几条。按条数切而不是按字节切是简化写法；
## 主项目按字节切，因为敌人字段数会随版本增加。
const ENEMY_CHUNK_ROWS := 14

var net: Variant = null

var _players: Dictionary = {}      # peer_id -> {node, pos, hp, dead, input, facing, moving}
var _enemies: Dictionary = {}      # entity_id -> {node, pos, hp, dead}
var _bullets: Dictionary = {}      # entity_id -> {node, pos, dir, ttl, owner}
var _ready_peers: Dictionary = {}  # peer_id -> true（已完成 scene-ready 的客户端）
var _next_enemy_id := 1
var _next_bullet_id := 1

var _player_snapshot_accum := 0.0
var _enemy_snapshot_accum := 0.0
var _reliable_accum := 0.0
var _input_accum := 0.0
var _enemy_spawn_accum := 0.0
var _shot_cd := 0.0

var _player_epoch := 0
var _last_player_epoch_applied := -1
var _enemy_epoch := 0
var _last_enemy_epoch_applied := -1
var _enemy_chunks_seen: Dictionary = {}

var _world_time := 0.0
var _ready_retry_accum := 0.0
var _ready_attempts := 0
var _initial_world_received := false

# ── 诊断数据（HUD 显示，也是排障时最有用的几个数）──
var diag_snapshot_bytes := 0
var diag_snapshot_rows := 0
var diag_correction_px := 0.0
var diag_input_age := 0.0

var _world_root: Node2D = null
var _players_root: Node2D = null
var _enemies_root: Node2D = null
var _bullets_root: Node2D = null
## 本机 peer id 的快照。`Net.my_peer_id` 在断线时会被重置为 1，
## 游戏内任何"我是谁"的判断都应该用这个缓存值，而不是实时读 Net。
var _local_peer_id := 1


func _ready() -> void:
	net = get_node_or_null("/root/Net")
	_build_world_nodes()
	if net == null:
		push_error("[Game] 缺少 /root/Net（autoload 没配好？）")
		return
	_build_hud()
	_local_peer_id = int(net.my_peer_id)
	if net.is_host:
		net.peer_left.connect(_on_peer_left)
		net.scene_ready_received.connect(_on_scene_ready_received)
		_add_player(net.my_peer_id, _spawn_slot(0))
		# 房主自己先 ready；客户端的 ready 可能比本节点更早到达，要先消费一次。
		call_deferred("_consume_pending_scene_ready")
	else:
		call_deferred("_request_scene_ready")
	_maybe_run_autotest()


func _exit_tree() -> void:
	if net != null:
		if net.peer_left.is_connected(_on_peer_left):
			net.peer_left.disconnect(_on_peer_left)
		if net.scene_ready_received.is_connected(_on_scene_ready_received):
			net.scene_ready_received.disconnect(_on_scene_ready_received)


func _build_world_nodes() -> void:
	_world_root = Node2D.new()
	_world_root.name = "World"
	add_child(_world_root)
	var bg := Node2D.new()
	bg.name = "Background"
	bg.set_script(preload("res://script/arena_background.gd"))
	_world_root.add_child(bg)
	# 相机放在世界中心，固定视野：这样"谁在动"一眼就能看出来。
	var camera := Camera2D.new()
	camera.name = "Camera"
	camera.position = ARENA.get_center()
	camera.zoom = Vector2(1.1, 1.1)
	add_child(camera)
	_players_root = Node2D.new()
	_players_root.name = "Players"
	_world_root.add_child(_players_root)
	_enemies_root = Node2D.new()
	_enemies_root.name = "Enemies"
	_world_root.add_child(_enemies_root)
	_bullets_root = Node2D.new()
	_bullets_root.name = "Bullets"
	_world_root.add_child(_bullets_root)


func _build_hud() -> void:
	var hud := CanvasLayer.new()
	hud.name = "HUD"
	hud.set_script(preload("res://script/hud.gd"))
	add_child(hud)
	hud.set("game", self)


# ---------------------------------------------------------------- 主循环

func _physics_process(delta: float) -> void:
	if net == null or not net.is_online_session():
		return
	_world_time += delta

	if net.is_host:
		_host_tick(delta)
	else:
		_client_tick(delta)


func _host_tick(delta: float) -> void:
	# 1) 房主自己的输入也走同一个输入缓存 —— 不搞"房主特例"。
	var host_entry: Dictionary = _players.get(net.my_peer_id, {})
	if not host_entry.is_empty():
		_set_input(net.my_peer_id, _read_local_direction(), false)

	# 2) 唯一模拟端：所有玩家、敌人、子弹都在这里推进。
	_simulate_players(delta)
	_simulate_enemies(delta)
	_simulate_bullets(delta)

	# 3) 尸潮（证明"生成"也走 Host 权威 + 可靠事件）
	_enemy_spawn_accum += delta
	if _enemy_spawn_accum >= 2.0:
		_enemy_spawn_accum = 0.0
		_spawn_enemy(_random_enemy_position())

	# 4) 高频状态：60Hz，unreliable_ordered。
	_player_snapshot_accum += delta
	if _player_snapshot_accum >= PLAYER_SNAPSHOT_INTERVAL:
		_player_snapshot_accum = fmod(_player_snapshot_accum, PLAYER_SNAPSHOT_INTERVAL)
		_broadcast_player_snapshot()

	_enemy_snapshot_accum += delta
	if _enemy_snapshot_accum >= ENEMY_SNAPSHOT_INTERVAL:
		_enemy_snapshot_accum = fmod(_enemy_snapshot_accum, ENEMY_SNAPSHOT_INTERVAL)
		_broadcast_enemy_snapshot()

	# 5) 低频可靠重同步：2 秒一次，补齐丢包和迟到加入的世界。
	_reliable_accum += delta
	if _reliable_accum >= RELIABLE_RESYNC_INTERVAL:
		_reliable_accum = fmod(_reliable_accum, RELIABLE_RESYNC_INTERVAL)
		_broadcast_world_snapshot()


func _client_tick(delta: float) -> void:
	if not _initial_world_received:
		# 还没拿到世界快照：只做本地预测（不然加载期"按了不动"），不上报输入。
		_predict_local_player(delta)
		_ready_retry_accum += delta
		if _ready_retry_accum >= 0.5:
			_ready_retry_accum = 0.0
			_request_scene_ready()
		return

	_predict_local_player(delta)

	# 开火走 reliable 请求：漏一发的观感损失远大于多占的那点带宽。
	# 节流在客户端只是省流量，真正的射速由房主裁决（房主也限速）。
	_shot_cd = maxf(0.0, _shot_cd - delta)
	if Input.is_action_pressed("fire") and _shot_cd <= 0.0:
		_shot_cd = FIRE_COOLDOWN
		request_fire.rpc_id(1, _read_local_direction())

	# 输入按固定节拍上报。发的是"持续状态"而不是"按键事件"：
	# 丢包时下一包自动覆盖，所以可以用 unreliable_ordered。
	_input_accum += delta
	if _input_accum < INPUT_INTERVAL:
		return
	_input_accum = fmod(_input_accum, INPUT_INTERVAL)
	submit_input.rpc_id(1, _read_local_direction())


func _read_local_direction() -> Vector2:
	# 自动测试时不读键盘：客户端固定向右走，用来验证"输入上行 → 房主模拟"这条链路。
	if not _autotest.is_empty():
		return Vector2.RIGHT if _autotest == "client" else Vector2.ZERO
	return Input.get_vector("move_left", "move_right", "move_up", "move_down").limit_length(1.0)


# ---------------------------------------------------------------- 自动冒烟测试

var _autotest := ""


func _maybe_run_autotest() -> void:
	var role := _autotest_arg("autotest")
	if role.is_empty():
		return
	_autotest = role
	_run_autotest()


func _autotest_arg(key: String) -> String:
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--%s=" % key):
			return arg.trim_prefix("--%s=" % key)
	return ""


## 跑满 8 秒后检查关键不变量，用退出码表达结果（0=PASS，1=FAIL）。
## 检查项刻意选"能证明架构正确"的，而不是"代码不崩"：
##   Host 侧：客户端玩家真的被创建、位置真的变了（输入被接受并被权威模拟）
##   Client 侧：收到世界快照、看到两个人、自己的位置真的前进了（预测 + 权威都在动）
func _run_autotest() -> void:
	var is_host: bool = net != null and net.is_host
	# 房主先检查（7 秒，此时客户端已移动 5 秒、足够跑到边界），
	# 客户端后检查（9 秒）。顺序反过来的话，先退出的那一端会让对端触发
	# PEER_DISCONNECTED 并清掉玩家实体，检查就永远失败。
	await get_tree().create_timer(7.0 if is_host else 9.0).timeout
	if not is_inside_tree():
		return
	var players := _players.size()
	# 用启动时缓存的 id，不用会随断线重置的 Net.my_peer_id。
	var self_entry: Dictionary = _players.get(_local_peer_id, {})
	var self_x: float = float((self_entry.get("pos", Vector2.ZERO) as Vector2).x)
	var client_id := -1
	for key: Variant in _players.keys():
		if int(key) != _local_peer_id and int(key) != 1:
			client_id = int(key)
	if is_host:
		var client_x := -99999.0
		if client_id > 0:
			client_x = float((_players[client_id]["pos"] as Vector2).x)
		var ok := players >= 2 and client_x > -20.0 and not _enemies.is_empty()
		print("[AUTO] host %s players=%d client_id=%d client_x=%.1f enemies=%d" % [
			"PASS" if ok else "FAIL", players, client_id, client_x, _enemies.size()])
		get_tree().quit(0 if ok else 1)
	else:
		var ok := _initial_world_received and players >= 2 and self_x > -20.0
		print("[AUTO] client %s world=%s players=%d self_id=%d self_x=%.1f" % [
			"PASS" if ok else "FAIL", _initial_world_received, players, _local_peer_id, self_x])
		get_tree().quit(0 if ok else 1)


# ---------------------------------------------------------------- Host 模拟

func _simulate_players(delta: float) -> void:
	for key: Variant in _players.keys():
		var peer_id := int(key)
		var entry: Dictionary = _players[peer_id]
		var node = entry["node"]
		if not is_instance_valid(node):
			continue
		if bool(entry["dead"]):
			continue

		var direction: Vector2 = entry["input"]
		# 远端输入超时清零：否则客户端断线时，它的角色会一直朝最后方向走。
		if peer_id != int(net.my_peer_id):
			var age: float = float(entry.get("input_age", 0.0)) + delta
			entry["input_age"] = age
			if age > REMOTE_INPUT_TIMEOUT:
				direction = Vector2.ZERO
		entry["moving"] = not direction.is_zero_approx()

		var position: Vector2 = entry["pos"]
		position += direction * PLAYER_SPEED * delta
		# 边界钳制在 Host 做。客户端预测也做同样的钳制，
		# 但**判定权**只在 Host —— 否则两端会各自贴在墙的不同位置。
		position = position.clamp(ARENA.position, ARENA.end)
		entry["pos"] = position
		entry["facing"] = _facing_from_direction(direction, int(entry["facing"]))
		entry["fire_cd"] = maxf(0.0, float(entry["fire_cd"]) - delta)

		if bool(entry["firing"]) and float(entry["fire_cd"]) <= 0.0:
			entry["fire_cd"] = FIRE_COOLDOWN
			_spawn_bullet(peer_id, position, _aim_direction(position, direction))

		_players[peer_id] = entry
		_apply_player_node(peer_id, entry)


func _simulate_enemies(delta: float) -> void:
	for key: Variant in _enemies.keys().duplicate():
		var enemy_id := int(key)
		var entry: Dictionary = _enemies[enemy_id]
		var target_id := _nearest_alive_player(entry["pos"])
		if target_id < 0:
			continue
		var target: Dictionary = _players[target_id]
		var to_target: Vector2 = target["pos"] - entry["pos"]
		if to_target.length() > 26.0:
			entry["pos"] += to_target.normalized() * ENEMY_SPEED * delta
		else:
			entry["attack_cd"] = maxf(0.0, float(entry["attack_cd"]) - delta)
			if float(entry["attack_cd"]) <= 0.0:
				entry["attack_cd"] = 0.9
				_damage_player(target_id, ENEMY_DAMAGE)
		_enemies[enemy_id] = entry
		var node = entry["node"]
		if is_instance_valid(node):
			node.global_position = entry["pos"]


func _simulate_bullets(delta: float) -> void:
	for key: Variant in _bullets.keys().duplicate():
		var bullet_id := int(key)
		var entry: Dictionary = _bullets[bullet_id]
		entry["ttl"] = float(entry["ttl"]) - delta
		entry["pos"] += entry["dir"] * BULLET_SPEED * delta

		var hit := -1
		for enemy_key: Variant in _enemies.keys():
			if entry["pos"].distance_to(_enemies[enemy_key]["pos"]) < 18.0:
				hit = int(enemy_key)
				break
		if hit >= 0:
			var enemy: Dictionary = _enemies[hit]
			enemy["hp"] = float(enemy["hp"]) - BULLET_DAMAGE
			if float(enemy["hp"]) <= 0.0:
				_despawn_enemy(hit)
			else:
				_enemies[hit] = enemy
			_despawn_bullet(bullet_id)
			continue
		if float(entry["ttl"]) <= 0.0 or not ARENA.grow(80.0).has_point(entry["pos"]):
			_despawn_bullet(bullet_id)
			continue

		_bullets[bullet_id] = entry
		var node = entry["node"]
		if is_instance_valid(node):
			node.global_position = entry["pos"]


func _damage_player(peer_id: int, damage: float) -> void:
	if not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	if bool(entry["dead"]):
		return
	entry["hp"] = maxf(0.0, float(entry["hp"]) - damage)
	if float(entry["hp"]) <= 0.0:
		entry["dead"] = true
		print("[Game] PLAYER_DEAD peer=%d" % peer_id)
	_players[peer_id] = entry
	_apply_player_node(peer_id, entry)


# ---------------------------------------------------------------- 实体生命周期（全部 reliable）

func _add_player(peer_id: int, spawn: Vector2) -> void:
	# ⚠ 这里只排除非法 id。房主的 peer_id 就是 1，不能连 1 一起排除，
	#   否则房主自己的角色在场景里根本不存在。
	if _players.has(peer_id) or peer_id <= 0:
		return
	var mode := MODE_AUTHORITY
	if not net.is_host:
		mode = MODE_LOCAL if peer_id == int(net.my_peer_id) else MODE_REMOTE
	elif peer_id != int(net.my_peer_id):
		mode = MODE_AUTHORITY
	var node := PLAYER_ENTITY.new()
	node.name = "P_%d" % peer_id
	_players_root.add_child(node)
	node.setup(peer_id, net.get_player_name(peer_id), mode)
	node.hard_place(spawn)
	_players[peer_id] = {
		"node": node,
		"pos": spawn,
		"hp": PLAYER_MAX_HP,
		"dead": false,
		"input": Vector2.ZERO,
		"facing": 0,
		"moving": false,
		"firing": false,
		"fire_cd": 0.0,
		"input_age": 0.0,
	}
	print("[Game] SPAWN_PLAYER peer=%d mode=%d pos=%s" % [peer_id, mode, spawn])


func _apply_player_node(peer_id: int, entry: Dictionary) -> void:
	var node = entry["node"]
	if not is_instance_valid(node):
		return
	if node.mode == MODE_AUTHORITY:
		node.global_position = entry["pos"]
	node.apply_authority_state(entry["pos"], float(entry["hp"]), bool(entry["dead"]), int(entry["facing"]))


func _spawn_enemy(position: Vector2) -> void:
	var enemy_id := _next_enemy_id
	_next_enemy_id += 1
	var node := _make_enemy_visual()
	node.name = "E_%d" % enemy_id
	node.global_position = position
	_enemies_root.add_child(node)
	_enemies[enemy_id] = {
		"node": node,
		"pos": position,
		"hp": ENEMY_MAX_HP,
		"dead": false,
		"attack_cd": 0.0,
	}
	# 生成是可靠事件：客户端收到后**只创建表现节点**，不跑 AI、不判定伤害。
	spawn_enemy.rpc(enemy_id, position, ENEMY_MAX_HP)
	print("[Game] SPAWN_ENEMY id=%d pos=%s" % [enemy_id, position])


func _despawn_enemy(enemy_id: int) -> void:
	var entry: Dictionary = _enemies.get(enemy_id, {})
	var node: Node = entry.get("node")
	if is_instance_valid(node):
		node.queue_free()
	_enemies.erase(enemy_id)
	despawn_enemy.rpc(enemy_id)
	print("[Game] DESPAWN_ENEMY id=%d" % enemy_id)


func _spawn_bullet(owner_id: int, position: Vector2, direction: Vector2) -> void:
	var bullet_id := _next_bullet_id
	_next_bullet_id += 1
	var node := _make_bullet_visual()
	node.name = "B_%d" % bullet_id
	node.global_position = position
	_bullets_root.add_child(node)
	_bullets[bullet_id] = {
		"node": node,
		"pos": position,
		"dir": direction.normalized(),
		"ttl": BULLET_TTL,
		"owner": owner_id,
	}
	# 子弹从不进入高频快照：数量可能很多一帧就顶爆 MTU。
	# 生命周期用 reliable spawn/despawn，客户端按速度做**纯视觉外推**。
	spawn_bullet.rpc(bullet_id, position, direction.normalized())


func _despawn_bullet(bullet_id: int) -> void:
	var entry: Dictionary = _bullets.get(bullet_id, {})
	var node: Node = entry.get("node")
	if is_instance_valid(node):
		node.queue_free()
	_bullets.erase(bullet_id)
	despawn_bullet.rpc(bullet_id)


func _on_peer_left(peer_id: int) -> void:
	_ready_peers.erase(peer_id)
	var entry: Dictionary = _players.get(peer_id, {})
	var node: Node = entry.get("node")
	if is_instance_valid(node):
		node.queue_free()
	_players.erase(peer_id)
	despawn_player.rpc(peer_id)
	print("[Game] DESPAWN_PLAYER peer=%d" % peer_id)


# ---------------------------------------------------------------- 场景就绪（最容易被忽略的竞态）

## 客户端切图完成后向**常驻的 /root/Net** 上报，而不是直接发给 game 节点。
## 客户端可能比房主更早进入游戏场景（大图在房主侧要预构建导航），
## 此时 game 节点还不存在，任何发给它的可靠 RPC 都会被引擎丢弃。
func _request_scene_ready() -> void:
	if net == null or net.is_host or not net.has_network() or _initial_world_received:
		return
	_ready_attempts += 1
	net.report_scene_ready.rpc_id(1, scene_file_path)


func _on_scene_ready_received(peer_id: int, ready_path: String) -> void:
	if net == null or not net.is_host or ready_path != scene_file_path:
		return
	net.clear_pending_scene_ready(peer_id)
	_accept_ready_peer(peer_id)


func _consume_pending_scene_ready() -> void:
	if net == null or not net.is_host:
		return
	for peer_id: int in net.take_pending_scene_ready(scene_file_path):
		_accept_ready_peer(peer_id)


func _accept_ready_peer(peer_id: int) -> void:
	if peer_id <= 1 or _ready_peers.has(peer_id):
		return
	_ready_peers[peer_id] = true
	if not _players.has(peer_id):
		var spawn := _spawn_slot(_players.size())
		_add_player(peer_id, spawn)
		# 已经在场上的其它客户端也要看到这张新脸，否则第三人加入后，
		# 前两个客户端永远看不见他（他们不在这次的世界快照收件人里）。
		for other: int in _snapshot_targets():
			if other != peer_id:
				spawn_player.rpc_id(other, peer_id, spawn)
	# 首个世界快照必须是 reliable：它要能**重建当前仍存在的一切**，
	# 而不是依赖客户端"收到过历史上的 spawn 消息"。
	world_snapshot.rpc_id(peer_id, _build_world_snapshot())
	print("[Game] SCENE_READY_ACCEPTED peer=%d players=%d" % [peer_id, _players.size()])


# ---------------------------------------------------------------- 客户端 → 房主

@rpc("any_peer", "call_remote", "unreliable_ordered")
func submit_input(direction: Vector2) -> void:
	if net == null or not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _ready_peers.has(sender) or not _players.has(sender):
		return
	_set_input(sender, direction.limit_length(1.0), false)


## 开火用 reliable：漏一发子弹玩家会立刻察觉。
## 位置可以丢（下一包覆盖），事件不能丢。
@rpc("any_peer", "call_remote", "reliable")
func request_fire(aim: Vector2) -> void:
	if net == null or not net.is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _ready_peers.has(sender):
		return
	var entry: Dictionary = _players.get(sender, {})
	if entry.is_empty() or bool(entry["dead"]):
		return
	if float(entry["fire_cd"]) > 0.0:
		# 房主侧限速：客户端的输入不可信，射速必须由权威端裁决。
		return
	entry["fire_cd"] = FIRE_COOLDOWN
	_players[sender] = entry
	_spawn_bullet(sender, entry["pos"], _aim_direction(entry["pos"], aim))


func _set_input(peer_id: int, direction: Vector2, _walking: bool) -> void:
	if not _players.has(peer_id):
		return
	var entry: Dictionary = _players[peer_id]
	entry["input"] = direction
	entry["input_age"] = 0.0
	if not direction.is_zero_approx():
		entry["firing"] = Input.is_action_pressed("fire") if peer_id == int(net.my_peer_id) else bool(entry.get("firing", false))
	_players[peer_id] = entry


# ---------------------------------------------------------------- 房主 → 客户端

@rpc("authority", "call_remote", "reliable")
func spawn_player(peer_id: int, spawn: Vector2) -> void:
	if net != null and not net.is_host:
		_add_player(peer_id, spawn)


@rpc("authority", "call_remote", "reliable")
func despawn_player(peer_id: int) -> void:
	if net != null and net.is_host:
		return
	var entry: Dictionary = _players.get(peer_id, {})
	var node: Node = entry.get("node")
	if is_instance_valid(node):
		node.queue_free()
	_players.erase(peer_id)


@rpc("authority", "call_remote", "reliable")
func spawn_enemy(enemy_id: int, position: Vector2, hp: float) -> void:
	if net != null and net.is_host:
		return
	if _enemies.has(enemy_id):
		return
	var node := _make_enemy_visual()
	node.name = "E_%d" % enemy_id
	node.global_position = position
	_enemies_root.add_child(node)
	_enemies[enemy_id] = {"node": node, "pos": position, "hp": hp, "dead": false, "attack_cd": 0.0}


@rpc("authority", "call_remote", "reliable")
func despawn_enemy(enemy_id: int) -> void:
	if net != null and net.is_host:
		return
	var entry: Dictionary = _enemies.get(enemy_id, {})
	var node: Node = entry.get("node")
	if is_instance_valid(node):
		node.queue_free()
	_enemies.erase(enemy_id)


@rpc("authority", "call_remote", "reliable")
func spawn_bullet(bullet_id: int, position: Vector2, direction: Vector2) -> void:
	if net != null and net.is_host:
		return
	if _bullets.has(bullet_id):
		return
	var node := _make_bullet_visual()
	node.name = "B_%d" % bullet_id
	node.global_position = position
	_bullets_root.add_child(node)
	# 客户端子弹只是视觉：没有碰撞体、没有伤害判定，按速度自己直线飞。
	_bullets[bullet_id] = {"node": node, "pos": position, "dir": direction, "ttl": BULLET_TTL, "owner": 0}


@rpc("authority", "call_remote", "reliable")
func despawn_bullet(bullet_id: int) -> void:
	if net != null and net.is_host:
		return
	var entry: Dictionary = _bullets.get(bullet_id, {})
	var node: Node = entry.get("node")
	if is_instance_valid(node):
		node.queue_free()
	_bullets.erase(bullet_id)


## 玩家高频热包。channel 1：与敌人分片隔离，避免大包把小包挤在后面。
@rpc("authority", "call_remote", "unreliable_ordered", 1)
func player_snapshot(epoch: int, rows: Array) -> void:
	if net == null or net.is_host:
		return
	# epoch 单调递增：旧包（乱序到达）必须丢弃，
	# 否则玩家会"往回跳一帧"。
	if epoch <= _last_player_epoch_applied:
		return
	_last_player_epoch_applied = epoch
	_apply_player_snapshot(rows)


## 敌人高频快照。channel 2 + 分片序号。
@rpc("authority", "call_remote", "unreliable_ordered", 2)
func enemy_snapshot(epoch: int, chunk_index: int, rows: Array) -> void:
	if net == null or net.is_host:
		return
	if epoch < _last_enemy_epoch_applied:
		return
	if epoch > _last_enemy_epoch_applied:
		_last_enemy_epoch_applied = epoch
		_enemy_chunks_seen.clear()
	elif _enemy_chunks_seen.has(chunk_index):
		return
	_enemy_chunks_seen[chunk_index] = true
	_apply_enemy_snapshot(rows)


## 可靠世界快照：新客户端加入时重建全部实体 + 定期兜底。
@rpc("authority", "call_remote", "reliable")
func world_snapshot(snapshot: Dictionary) -> void:
	if net == null or net.is_host:
		return
	_apply_world_snapshot(snapshot)
	if _players.has(int(net.my_peer_id)):
		_initial_world_received = true
	print("[Game] WORLD_SNAPSHOT applied players=%d enemies=%d bullets=%d attempts=%d" % [
		int(snapshot.get("players", []).size()), int(snapshot.get("enemies", []).size()),
		int(snapshot.get("bullets", []).size()), _ready_attempts])


# ---------------------------------------------------------------- 快照构建

## ★ 关键优化：只构建一次，再发给所有客户端。
## 旧写法把构建放进 `for peer_id in clients` 循环里，N 个客户端就构建 N 次 ——
## 4 人局每秒数百次完全重复的字典分配 + 排序，手机做房主时这是最重的一笔浪费。
## 构建结果只读，同一份 Array 交给多次 rpc_id 是安全的。
func _broadcast_player_snapshot() -> void:
	var targets: Array[int] = _snapshot_targets()
	if targets.is_empty():
		return
	_player_epoch += 1
	var rows := _build_player_hot_rows()
	diag_snapshot_rows = rows.size()
	for peer_id: int in targets:
		player_snapshot.rpc_id(peer_id, _player_epoch, rows)


func _broadcast_enemy_snapshot() -> void:
	var targets: Array[int] = _snapshot_targets()
	if targets.is_empty():
		return
	_enemy_epoch += 1
	var rows := _build_enemy_rows()
	# 按片发送：敌人一多整包会超过 ENet MTU(1392B)，引擎会直接丢包并刷警告。
	var chunks := _chunk_rows(rows, ENEMY_CHUNK_ROWS)
	for chunk_index: int in range(chunks.size()):
		for peer_id: int in targets:
			enemy_snapshot.rpc_id(peer_id, _enemy_epoch, chunk_index, chunks[chunk_index])


func _broadcast_world_snapshot() -> void:
	var snapshot := _build_world_snapshot()
	for peer_id: int in _snapshot_targets():
		world_snapshot.rpc_id(peer_id, snapshot)


func _snapshot_targets() -> Array[int]:
	var result: Array[int] = []
	for key: Variant in _ready_peers.keys():
		if net.get_peer_ids().has(int(key)):
			result.append(int(key))
	return result


## 玩家热包：**紧凑数组**，不是字典。
## 字典每行要带 9 个键名（约 60~90 字节纯开销），4 人 × 60Hz 就是纯浪费。
## 数组靠**位置约定**取值 —— 代价是两端必须严格同版本（所以有协议版本握手）。
func _build_player_hot_rows() -> Array:
	var rows: Array = []
	for key: Variant in _players.keys():
		var entry: Dictionary = _players[key]
		var row: Array = [
			int(key),                                       # 0 id
			net.get_player_name(int(key)),                  # 1 名字（低频，可裁）
			float(entry["hp"]),                             # 2
			entry["pos"],                                   # 3 Vector2
			int(entry["facing"]),                           # 4
			bool(entry["dead"]),                            # 5
			bool(entry["moving"]),                          # 6
			0,                                              # 7 预留（主项目这里是武器 id 等）
		]
		# MTU 预算保护：单行超预算就丢掉低频字段，让客户端保留旧值。
		# 绝不能塞 None 以外的占位值 —— 那会用垃圾覆盖客户端的正确状态。
		if var_to_bytes(row).size() > PLAYER_HOT_ROW_MAX_BYTES:
			row[1] = null
		rows.append(row)
	# 稳定排序：两端顺序一致，diff 调试时更容易比对。
	rows.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) < int(b[0]))
	diag_snapshot_bytes = var_to_bytes(rows).size()
	return rows


func _build_enemy_rows() -> Array:
	var rows: Array = []
	for key: Variant in _enemies.keys():
		var entry: Dictionary = _enemies[key]
		rows.append([int(key), entry["pos"], float(entry["hp"]), bool(entry["dead"])])
	rows.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) < int(b[0]))
	return rows


func _chunk_rows(rows: Array, per_chunk: int) -> Array:
	var chunks: Array = []
	var index := 0
	while index < rows.size():
		chunks.append(rows.slice(index, mini(index + per_chunk, rows.size())))
		index += per_chunk
	return chunks


func _build_world_snapshot() -> Dictionary:
	var players: Array = []
	for key: Variant in _players.keys():
		var entry: Dictionary = _players[key]
		players.append({
			"id": int(key),
			"pos": entry["pos"],
			"hp": float(entry["hp"]),
			"dead": bool(entry["dead"]),
		})
	var enemies: Array = []
	for key: Variant in _enemies.keys():
		var entry: Dictionary = _enemies[key]
		enemies.append({"id": int(key), "pos": entry["pos"], "hp": float(entry["hp"])})
	var bullets: Array = []
	for key: Variant in _bullets.keys():
		var entry: Dictionary = _bullets[key]
		bullets.append({"id": int(key), "pos": entry["pos"], "dir": entry["dir"]})
	return {"players": players, "enemies": enemies, "bullets": bullets}


# ---------------------------------------------------------------- 快照应用

func _apply_player_snapshot(rows: Array) -> void:
	for value: Variant in rows:
		var row: Array = value
		if row.size() < 7:
			continue
		var peer_id := int(row[0])
		if not _players.has(peer_id):
			# 收到未知玩家的热包：**不创建**。先查合法 ID 再建镜像，
			# 否则一个历史包就能在客户端造出幽灵玩家。
			continue
		var entry: Dictionary = _players[peer_id]
		entry["pos"] = row[3]
		entry["hp"] = float(row[2])
		entry["facing"] = int(row[4])
		entry["dead"] = bool(row[5])
		entry["moving"] = bool(row[6])
		_players[peer_id] = entry

		var node = entry["node"]
		if not is_instance_valid(node):
			continue
		if node.mode == MODE_LOCAL:
			# 本地预测：只登记权威目标，位置由本地输入驱动。
			node.apply_authority_state(row[3], float(row[2]), bool(row[5]), int(row[4]))
			var error: float = (row[3] as Vector2).distance_to(node.global_position)
			diag_correction_px = error
		else:
			node.apply_authority_state(row[3], float(row[2]), bool(row[5]), int(row[4]))


func _apply_enemy_snapshot(rows: Array) -> void:
	for value: Variant in rows:
		var row: Array = value
		if row.size() < 4:
			continue
		var enemy_id := int(row[0])
		if not _enemies.has(enemy_id):
			continue
		var entry: Dictionary = _enemies[enemy_id]
		entry["pos"] = row[1]
		entry["hp"] = float(row[2])
		entry["dead"] = bool(row[3])
		_enemies[enemy_id] = entry
		var node = entry["node"]
		if is_instance_valid(node):
			node.global_position = entry["pos"]
			node.modulate = Color(1, 1, 1, 1) if not bool(entry["dead"]) else Color(0.4, 0.4, 0.4, 1)


func _apply_world_snapshot(snapshot: Dictionary) -> void:
	# 消息里"不在列表中的实体"要回收 —— 这是客户端收敛的唯一保证。
	var live_players: Dictionary = {}
	for value: Variant in snapshot.get("players", []):
		var data: Dictionary = value
		var peer_id := int(data.get("id", 0))
		if peer_id <= 0:
			continue
		live_players[peer_id] = true
		if not _players.has(peer_id):
			_add_player(peer_id, data.get("pos", Vector2.ZERO))
		var entry: Dictionary = _players[peer_id]
		entry["pos"] = data.get("pos", entry["pos"])
		entry["hp"] = float(data.get("hp", PLAYER_MAX_HP))
		entry["dead"] = bool(data.get("dead", false))
		_players[peer_id] = entry
		var node = entry["node"]
		if is_instance_valid(node):
			# 可靠快照不做硬切：并入插值/纠偏流，只有偏差过大才硬校准。
			if node.mode == MODE_REMOTE:
				node.apply_authority_state(entry["pos"], float(entry["hp"]), bool(entry["dead"]))
			elif node.mode == MODE_LOCAL:
				node.apply_authority_state(entry["pos"], float(entry["hp"]), bool(entry["dead"]))
			else:
				node.global_position = entry["pos"]
	for key: Variant in _players.keys().duplicate():
		if not live_players.has(int(key)):
			var entry: Dictionary = _players[key]
			var node: Node = entry.get("node")
			if is_instance_valid(node):
				node.queue_free()
			_players.erase(key)

	var live_enemies: Dictionary = {}
	for value: Variant in snapshot.get("enemies", []):
		var data: Dictionary = value
		var enemy_id := int(data.get("id", 0))
		if enemy_id <= 0:
			continue
		live_enemies[enemy_id] = true
		if not _enemies.has(enemy_id):
			spawn_enemy(enemy_id, data.get("pos", Vector2.ZERO), float(data.get("hp", ENEMY_MAX_HP)))
		_enemies[enemy_id]["pos"] = data.get("pos", Vector2.ZERO)
		_enemies[enemy_id]["hp"] = float(data.get("hp", ENEMY_MAX_HP))
		var node: Node2D = _enemies[enemy_id]["node"]
		if is_instance_valid(node):
			node.global_position = data.get("pos", Vector2.ZERO)
	for key: Variant in _enemies.keys().duplicate():
		if not live_enemies.has(int(key)):
			var entry: Dictionary = _enemies[key]
			var node: Node = entry.get("node")
			if is_instance_valid(node):
				node.queue_free()
			_enemies.erase(key)

	for value: Variant in snapshot.get("bullets", []):
		var data: Dictionary = value
		var bullet_id := int(data.get("id", 0))
		if bullet_id <= 0 or _bullets.has(bullet_id):
			continue
		spawn_bullet(bullet_id, data.get("pos", Vector2.ZERO), data.get("dir", Vector2.RIGHT))


# ---------------------------------------------------------------- 本地预测

func _predict_local_player(delta: float) -> void:
	var peer_id := int(net.my_peer_id)
	var entry: Dictionary = _players.get(peer_id, {})
	if entry.is_empty():
		return
	var node = entry["node"]
	if not is_instance_valid(node) or node.mode != MODE_LOCAL:
		return
	if bool(entry["dead"]):
		return
	var direction := _read_local_direction()
	if not direction.is_zero_approx():
		node.facing = _facing_from_direction(direction, int(node.facing))
	# 本地预测也做同样的边界钳制：不做的话预测位置会跑出场地再被纠回来，
	# 表现为"贴墙时持续抖动"。
	node.move_local_predicted(direction * PLAYER_SPEED, delta)
	node.global_position = node.global_position.clamp(ARENA.position, ARENA.end)
	entry["pos"] = node.global_position
	_players[peer_id] = entry


# ---------------------------------------------------------------- 工具

func _facing_from_direction(direction: Vector2, fallback: int) -> int:
	if direction.is_zero_approx():
		return fallback
	if absf(direction.x) >= absf(direction.y):
		return 2 if direction.x > 0.0 else 1
	return 0 if direction.y > 0.0 else 3


func _spawn_slot(index: int) -> Vector2:
	return Vector2(-160.0 + 90.0 * float(index), 40.0 * float(index - 1))


func _random_enemy_position() -> Vector2:
	return Vector2(randf_range(ARENA.position.x + 80.0, ARENA.end.x - 80.0),
		randf_range(ARENA.position.y + 80.0, ARENA.end.y - 80.0))


func _nearest_alive_player(position: Vector2) -> int:
	var best := -1
	var best_distance := INF
	for key: Variant in _players.keys():
		var entry: Dictionary = _players[key]
		if bool(entry["dead"]):
			continue
		var distance: float = position.distance_squared_to(entry["pos"])
		if distance < best_distance:
			best_distance = distance
			best = int(key)
	return best


func _aim_direction(position: Vector2, fallback: Vector2) -> Vector2:
	var target := _nearest_enemy(position)
	if target >= 0:
		return (_enemies[target]["pos"] - position).normalized()
	return fallback.normalized() if not fallback.is_zero_approx() else Vector2.RIGHT


func _nearest_enemy(position: Vector2) -> int:
	var best := -1
	var best_distance := INF
	for key: Variant in _enemies.keys():
		var distance: float = position.distance_squared_to(_enemies[key]["pos"])
		if distance < best_distance:
			best_distance = distance
			best = int(key)
	return best


# ---------------------------------------------------------------- 纯代码占位美术

func _make_enemy_visual() -> Node2D:
	var node := Node2D.new()
	node.set_script(preload("res://script/box_visual.gd"))
	node.set("size", Vector2(26, 26))
	node.set("fill_color", Color(0.78, 0.32, 0.32))
	return node


func _make_bullet_visual() -> Node2D:
	var node := Node2D.new()
	node.set_script(preload("res://script/box_visual.gd"))
	node.set("size", Vector2(6, 6))
	node.set("fill_color", Color(0.98, 0.85, 0.35))
	return node
