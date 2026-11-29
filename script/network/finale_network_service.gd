extends RefCounted

## 独立撤离事务：Host 保存参与名单，必须包含 Host 本地演出完成才能提交。
const MAP_LOCATOR := preload("res://script/map/map_locator.gd")
const TRIGGER_SCRIPT_PATH := "res://script/director/finale_trigger.gd"

var world: Variant = null
var token: int = 0
var path: NodePath = NodePath("")
var participants: Dictionary = {}
var committed: bool = false
var local_finished: bool = false
var _next_token: int = 0
var _last_seen_token: int = 0


func _init(owner_world: Node) -> void:
	world = owner_world


func is_active() -> bool:
	return token > 0


func resolve_trigger(node_path: NodePath) -> Node2D:
	if node_path.is_empty() or node_path.is_absolute() or node_path.get_subname_count() != 0:
		return null
	for index: int in range(node_path.get_name_count()):
		if node_path.get_name(index) == "..":
			return null
	var root: Node = MAP_LOCATOR.get_map_root(world.get_tree())
	var node: Node = root.get_node_or_null(node_path) if is_instance_valid(root) else null
	if not (node is Node2D) or not root.is_ancestor_of(node):
		return null
	var script: Script = node.get_script() as Script
	var fixed_script: bool = script != null and script.resource_path == TRIGGER_SCRIPT_PATH
	if not fixed_script and not node.is_in_group("finale_trigger"):
		return null
	for method: StringName in [&"can_evacuate", &"get_presentation_story_key", &"begin_synced_presentation", &"finish_synced_presentation", &"reset_network_request"]:
		if not node.has_method(method):
			return null
	return node as Node2D


func request(peer_id: int, node_path: NodePath) -> void:
	if not world.net.is_host or world._scene_transitioning:
		return
	var host_id: int = int(world.net.my_peer_id)
	var ready: bool = world._host_world_ready and (peer_id == host_id or (world._ready_client_peers.has(peer_id) and world.net.get_peer_ids().has(peer_id)))
	if is_active():
		# 已开始的相同事务只重发给既有参与者，不重播或重置完成标记。
		if ready and node_path == path and participants.has(peer_id):
			if peer_id != host_id:
				world._send_finale_to_peer(peer_id, &"finale_presentation_start", path, token)
				if committed:
					world._send_finale_to_peer(peer_id, &"finale_presentation_commit", path, token)
			return
		_reject(peer_id, node_path)
		return
	var trigger: Node2D = resolve_trigger(node_path)
	var entry: Dictionary = world._players.get(peer_id, {})
	var player: Node2D = world._player_node(entry)
	if not ready or world._wipe_active or not is_instance_valid(trigger) or not is_instance_valid(player):
		_reject(peer_id, node_path)
		return
	if bool(entry.get("downed", false)) or bool(entry.get("dead", false)) or float(player.get("current_hp")) <= 0.0:
		_reject(peer_id, node_path)
		return
	if player.has_method("is_network_dead") and bool(player.call("is_network_dead")):
		_reject(peer_id, node_path)
		return
	if not trigger.is_visible_in_tree() or player.global_position.distance_to(trigger.global_position) > float(trigger.get("interact_range")) + 8.0:
		_reject(peer_id, node_path)
		return
	if not bool(trigger.call("can_evacuate")):
		_reject(peer_id, node_path)
		return
	_next_token += 1
	token = _next_token
	path = node_path
	participants = {host_id: false}
	for client_id: int in world._active_client_peer_ids():
		participants[client_id] = false
	committed = false
	local_finished = false
	world._freeze_finale_players()
	world._send_to_ready_clients(&"finale_presentation_start", [path, token])
	print("[FinaleNetwork] START path=%s token=%d participants=%s" % [path, token, participants.keys()])
	trigger.call("begin_synced_presentation", token)


func receive_start(node_path: NodePath, presentation_token: int) -> void:
	if world._scene_transitioning or presentation_token <= 0 or presentation_token < _last_seen_token:
		return
	if presentation_token == _last_seen_token and token == 0:
		return
	if presentation_token == token:
		if path == node_path and local_finished:
			world._send_finale_to_peer(1, &"finale_presentation_finished_request", path, token)
		return
	var trigger: Node2D = resolve_trigger(node_path)
	if not is_instance_valid(trigger):
		return
	cancel()
	token = presentation_token
	_last_seen_token = maxi(_last_seen_token, presentation_token)
	path = node_path
	local_finished = false
	committed = false
	world._freeze_finale_players()
	trigger.call("begin_synced_presentation", token)


func finish_local(node_path: NodePath, presentation_token: int) -> void:
	if world._scene_transitioning or not is_active() or node_path != path or presentation_token != token or committed:
		return
	local_finished = true
	if world.net.is_host:
		report_finished(int(world.net.my_peer_id), node_path, presentation_token)
	else:
		world._send_finale_to_peer(1, &"finale_presentation_finished_request", path, token)


func report_finished(peer_id: int, node_path: NodePath, presentation_token: int) -> void:
	if not world.net.is_host or world._scene_transitioning or committed or not is_active():
		return
	if node_path != path or presentation_token != token or not participants.has(peer_id):
		return
	# 远端只能确认自己，Host 的本地完成不能由远端 RPC 代报。
	if peer_id == int(world.net.my_peer_id) and not local_finished:
		return
	participants[peer_id] = true
	_try_commit()


func accept_ready_peer(peer_id: int) -> void:
	if not is_active() or world._scene_transitioning:
		return
	if not participants.has(peer_id):
		participants[peer_id] = false
	world._freeze_finale_players()
	world._send_finale_to_peer(peer_id, &"finale_presentation_start", path, token)
	if committed:
		world._send_finale_to_peer(peer_id, &"finale_presentation_commit", path, token)


func peer_left(peer_id: int) -> void:
	participants.erase(peer_id)
	_try_commit()


func _try_commit() -> void:
	if not world.net.is_host or world._scene_transitioning or not is_active() or committed or not local_finished:
		return
	for finished: Variant in participants.values():
		if not bool(finished):
			return
	world._send_to_ready_clients(&"finale_presentation_commit", [path, token])
	receive_commit(path, token)


func receive_commit(node_path: NodePath, presentation_token: int) -> void:
	if world._scene_transitioning or not is_active() or presentation_token != token or node_path != path or committed:
		return
	var trigger: Node2D = resolve_trigger(path)
	if not is_instance_valid(trigger):
		return
	committed = true
	print("[FinaleNetwork] COMMIT path=%s token=%d" % [path, token])
	# 保留事务冻结至退出当前地图，不能在 ED 期间重新放行战斗。
	trigger.call("finish_synced_presentation", token)


func report_failed(peer_id: int, node_path: NodePath, presentation_token: int) -> void:
	if not world.net.is_host or committed or not is_active() or node_path != path or presentation_token != token or not participants.has(peer_id):
		return
	world._send_to_ready_clients(&"finale_presentation_cancel", [path, token])
	cancel()


func receive_cancel(node_path: NodePath, presentation_token: int) -> void:
	if not committed and is_active() and node_path == path and presentation_token == token:
		cancel()


func reject_local(node_path: NodePath) -> void:
	var trigger: Node2D = resolve_trigger(node_path)
	if is_instance_valid(trigger) and (not is_active() or path != node_path):
		trigger.call("reset_network_request")


func _reject(peer_id: int, node_path: NodePath) -> void:
	if peer_id == int(world.net.my_peer_id):
		reject_local(node_path)
	elif world._ready_client_peers.has(peer_id) and world.net.get_peer_ids().has(peer_id):
		world._send_finale_to_peer(peer_id, &"finale_trigger_rejected", node_path)


func cancel() -> void:
	var old_token: int = token
	var old_path: NodePath = path
	token = 0
	path = NodePath("")
	participants.clear()
	committed = false
	local_finished = false
	# 先失效事务，再取消本地协程；取消回调不得重入并提交旧 token。
	if is_instance_valid(world):
		for entry: Dictionary in world._players.values():
			var player: Node = world._player_node(entry)
			if is_instance_valid(player):
				player.remove_meta("finale_cinematic")
	if old_token > 0 and is_instance_valid(world) and world.is_inside_tree():
		var trigger: Node2D = resolve_trigger(old_path)
		if is_instance_valid(trigger):
			if trigger.has_method("cancel_synced_presentation"):
				trigger.call("cancel_synced_presentation", old_token)
			trigger.call("reset_network_request")
