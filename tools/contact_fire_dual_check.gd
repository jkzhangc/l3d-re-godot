extends Node2D

## 真实 ENet + 生产 NetworkWorld RPC；禁用无关 AI/移动、导演和持久化。
const FIX := preload("res://tools/contact_fire_fixture.gd")
var world: Node
var prop: Node2D
var host: bool = false
var client_id: int = 0
var checks: int = 0
var failures: int = 0
var age: float = -1.0
var step_age: float = 0.0
var consumed: bool = false
var sustain_checked: bool = false
var finished: bool = false
var bootstrap_checked: bool = false
var acid_seen: bool = false
var client_final: bool = false

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
	print("CONTACT_FIRE_DUAL_CHECK %s role=%s %s" % ["PASS" if ok else "FAIL", "host" if host else "client", label])

func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	Global._run_active = false
	Global._run_recorded = true
	Global.selected_difficulty = 2 if host else 0
	# In-memory high-HP fixture keeps the sustained-fire test alive beyond 4 seconds.
	var character_fixture: CharacterData = load("res://object/character_nobita.tres")
	character_fixture.max_hp = 10000
	var special_fixture: SpecialEnemyData = load("res://tres/specials/ブレインディモス.tres")
	special_fixture.max_hp = 10000
	Players.clear_seats()
	var port: int = 28349
	for arg: String in OS.get_cmdline_user_args():
		if arg == "--role=host":
			host = true
		if arg.begins_with("--port="):
			port = int(arg.trim_prefix("--port="))
	Global.selected_difficulty = 2 if host else 0
	world = FIX.World.new()
	world.name = "NetworkWorld"
	add_child(world)
	prop = FIX.prop(self)
	prop.contact_fire_enabled = true
	Net.upnp_enabled = false
	Net.player_name = "FireHost" if host else "FireClient"
	if host:
		check(Net.host_game(port) == OK, "ENet host starts")
		Net.hazard_hurts_players_enabled = true
		add_player(1)
		var enemy: CharacterBody2D = FIX.enemy(self, 100, false)
		var data: SpecialEnemyData = load("res://tres/specials/ブレインディモス.tres")
		enemy.special_data = data
		data.apply_to_enemy(enemy)
		enemy.resist_fire = false
		enemy.current_hp = 10000
		world._enemies[100] = {"node_id": enemy.get_instance_id(), "scene_path": ""}
		world._host_world_ready = true
		print("CONTACT_FIRE_DUAL_HOST_READY")
	else:
		Net.handshake_completed.connect(handshake)
		check(Net.join_game("127.0.0.1", port) == OK, "ENet client joins")

func add_player(peer_id: int) -> void:
	var player: CharacterBody2D = FIX.player(self, peer_id)
	var state: PlayerState = Players.get_state_for_entity(player)
	world._players[peer_id] = {"node": player, "state": state, "input": Vector2.ZERO, "moving": false, "walking": false}

func handshake() -> void:
	world._client_local_ready = true
	world._quest_flags_synced = true
	fixture_ready.rpc_id(1)

@rpc("any_peer", "call_remote", "reliable")
func fixture_ready() -> void:
	if not host:
		return
	client_id = multiplayer.get_remote_sender_id()
	add_player(client_id)
	world._ready_client_peers[client_id] = true
	# 房间关火伤时敌人仍可受伤，两个玩家不能扣血/点燃。
	Net.hazard_hurts_players_enabled = false
	prop._process(0.2)
	for peer_id: int in [1, client_id]:
		var p: Node = world._players[peer_id]["node"]
		check(p.current_hp == 10000 and p._burning_time == 0, "room hazard off protects peer %d" % peer_id)
	Net.hazard_hurts_players_enabled = true
	prop._process(0.3)
	for peer_id: int in [1, client_id]:
		var p: Node = world._players[peer_id]["node"]
		check(p._burning_time > 0 and p.get_buff_snapshot().size() == 1, "Host authoritative buff for peer %d" % peer_id)
	world._send_reliable_world_snapshot(client_id)
	world._sync_host_buffs()
	# 初始可靠快照给 Client 注入特感参数，随后验证真正 presentation RPC 的镜像射程。
	var enemy: CharacterBody2D = world._resolve_enemy_entry(world._enemies[100])
	world.announce_enemy_acid_spit(enemy, Vector2(2000, 2000), Vector2(0.6, 0.8))
	age = 0.0
	begin.rpc_id(client_id)

@rpc("authority", "call_remote", "reliable")
func begin() -> void:
	client_id = Net.get_my_peer_id()
	age = 0.0

func _process(delta: float) -> void:
	if age < 0 or finished:
		return
	age += delta
	if host:
		world._sync_host_buffs()
		step_age += delta
		if step_age >= 0.1:
			step_age = 0
			if age < 5.8:
				prop._process(0.1)
			elif not consumed:
				prop.consume("enet_test")
				consumed = true
			for entry: Dictionary in world._players.values():
				entry["node"]._update_burn_status(0.1)
			var enemy: Node = world._resolve_enemy_entry(world._enemies[100])
			enemy._update_element_status(0.1)
			# 热包不带 buff，用来验证独立 buff 刷新（不能靠周期全量掩盖续燃遗漏）。
			world._snapshot_epoch += 1
			world.player_position_snapshot.rpc_id(client_id, world._snapshot_epoch, world._build_compact_player_snapshot())
			world.player_snapshot.rpc_id(client_id, world._snapshot_epoch, 0, world._build_enemy_snapshot(true))
		if age > 10.8 and not client_final:
			client_final = true
			for entry: Dictionary in world._players.values():
				check(entry["node"]._burning_time <= 0, "Host DoT expires after extinguish")
			world._send_reliable_world_snapshot(client_id)
			var hp_by_peer: Dictionary = {}
			for peer_id: int in world._players.keys():
				hp_by_peer[peer_id] = world._players[peer_id]["node"].current_hp
			var enemy: Node = world._resolve_enemy_entry(world._enemies[100])
			verify_final.rpc_id(client_id, hp_by_peer, enemy.current_hp)
	else:
		# Client 自动 tick 本应无权扣血；手动调用 1s 验证也不能越权。
		if not bootstrap_checked and world._players.size() == 2 and world._enemies.has(100):
			bootstrap_checked = true
			for peer_id: int in [1, client_id]:
				var p: Node = world._players[peer_id]["node"]
				check(p.has_node("BurnEffect") and p.get_active_buffs().size() == 1, "initial reliable snapshot includes flames and buff peer %d" % peer_id)
				p.set_process(false)
				p.set_physics_process(false)
				var before: float = p.current_hp
				p._update_burn_status(1.0)
				check(p.current_hp == before, "Client DoT cannot subtract HP peer %d" % peer_id)
			var enemy: Node = world._resolve_enemy_entry(world._enemies[100])
			enemy.set_process(false)
			enemy.set_physics_process(false)
			check(enemy.has_node("BurnEffect"), "enemy flames through authoritative element snapshot")
			var before: float = world._players[1]["node"].current_hp
			prop._process(1.0)
			check(world._players[1]["node"].current_hp == before, "client prop cannot damage")
			prop.consume("client_cheat")
			check(not prop.consumed, "client cannot extinguish independently")
		if not acid_seen:
			for child: Node in get_children():
				if child is EnemyAcidSpit:
					acid_seen = true
					check(not child._authoritative and child.max_distance == 256, "real spit RPC creates non-damaging 256px mirror")
		if age > 5.2 and not sustain_checked:
			sustain_checked = true
			for peer_id: int in [1, client_id]:
				var p: Node = world._players[peer_id]["node"]
				var buffs: Array = p.get_active_buffs()
				check(not buffs.is_empty() and buffs[0]["remain"] > 2.0, "continued ignition refreshes countdown beyond 4s peer %d" % peer_id)
				check(p.has_node("BurnEffect") and p.current_hp < 9900, "flames and HP stay synced peer %d" % peer_id)
			var enemy: Node = world._resolve_enemy_entry(world._enemies[100])
			check(enemy.has_node("BurnEffect") and enemy.current_hp < 9900, "enemy sustained flames and HP synced")

@rpc("authority", "call_remote", "reliable")
func verify_final(hp_by_peer: Dictionary, enemy_hp: float) -> void:
	await get_tree().process_frame
	check(bootstrap_checked and sustain_checked and acid_seen, "all live phases exercised")
	check(prop.consumed and not prop.get_node("Sprite2D").visible, "extinguish synchronized")
	for peer_id: int in [1, client_id]:
		var p: Node = world._players[peer_id]["node"]
		p._update_burn_status(0.1)
		await get_tree().process_frame
		check(is_equal_approx(p.current_hp, float(hp_by_peer[peer_id])), "Client HP equals authoritative Host HP peer %d" % peer_id)
		check(p.get_active_buffs().is_empty() and not p.has_node("BurnEffect"), "expired buff and flames cleared peer %d" % peer_id)
		check(is_equal_approx(Players.get_state_for_entity(p).current_hp, p.current_hp), "Client seat and entity HP agree peer %d" % peer_id)
	var enemy: Node = world._resolve_enemy_entry(world._enemies[100])
	check(is_equal_approx(enemy.current_hp, enemy_hp) and not enemy.has_node("BurnEffect"), "enemy HP and extinguished flames agree with Host")
	# 缓存重放覆盖晚绑定的已熄灭节点，无需下一次 consume 事件。
	var late: Node2D = FIX.prop(self)
	late.name = "LateContactFire"
	world._consumed_prop_paths[str(get_path_to(late))] = true
	late._net_world = null
	late._try_bind_network_world()
	check(late.consumed, "late binding consumes cached extinguish")
	late.queue_free()
	finish_ack.rpc_id(1, failures)
	finished = true
	await get_tree().create_timer(0.5).timeout
	await cleanup()

@rpc("any_peer", "call_remote", "reliable")
func finish_ack(client_failures: int) -> void:
	if not host or multiplayer.get_remote_sender_id() != client_id:
		return
	check(client_failures == 0, "Client verified actual RPC state")
	finished = true
	await get_tree().create_timer(0.7).timeout
	await cleanup()

func cleanup() -> void:
	for entry: Dictionary in world._players.values():
		if is_instance_valid(entry["node"]):
			entry["node"].queue_free()
	for entry: Dictionary in world._enemies.values():
		var enemy: Node = world._resolve_enemy_entry(entry)
		if is_instance_valid(enemy):
			enemy.queue_free()
	world.queue_free()
	prop.queue_free()
	await get_tree().process_frame
	Players.clear_seats()
	Net.leave()
	await get_tree().create_timer(0.6).timeout
	print("CONTACT_FIRE_DUAL_COMPLETE role=%s checks=%d failures=%d" % ["host" if host else "client", checks, failures])
	get_tree().quit(0 if failures == 0 else 1)
