extends Node

## 运行生产撤离服务与 NetworkWorld 闸门；仅替换网络发送边界，不启动真实房间。
## 交由父任务串行运行：godot --headless --path <项目> res://tools/finale_network_protocol_check.tscn

class NetStub extends RefCounted:
	var is_host: bool = true
	var my_peer_id: int = 1
	var peers: Array = [1, 2, 3]

	func get_peer_ids() -> Array:
		return peers

	func get_player_names() -> Dictionary:
		return {1: "主机", 2: "队友", 3: "中途加入"}

	func is_online_session() -> bool:
		return true


class PlayerStub extends CharacterBody2D:
	var current_hp: float = 100.0
	var facing: int = 0

	func is_network_dead() -> bool:
		return current_hp <= 0.0


class TriggerStub extends Node2D:
	var interact_range: float = 56.0
	var allowed: bool = true
	var starts: int = 0
	var finishes: int = 0
	var resets: int = 0
	var cancellations: int = 0

	func _ready() -> void:
		add_to_group("finale_trigger")

	func can_evacuate() -> bool:
		return allowed

	func get_presentation_story_key() -> String:
		return "test_finale"

	func begin_synced_presentation(_token: int) -> void:
		starts += 1

	func finish_synced_presentation(_token: int) -> void:
		finishes += 1

	func reset_network_request() -> void:
		resets += 1

	func cancel_synced_presentation(_token: int) -> void:
		cancellations += 1


class TestWorld extends "res://script/network_world.gd":
	var sent: Array = []
	var syncs: int = 0

	func _ready() -> void:
		set_physics_process(false)
		set_process(false)

	func _exit_tree() -> void:
		if _finale_service != null:
			_finale_service.cancel()

	func _send_to_ready_clients(method: StringName, args: Array = []) -> void:
		for peer_id: int in _active_client_peer_ids():
			sent.append([peer_id, method] + args)

	func _send_finale_to_peer(peer_id: int, method: StringName, node_path: NodePath, token: int = 0) -> void:
		sent.append([peer_id, method, node_path, token])

	func _clear_host_combat_state_for_dead_peer(_peer_id: int) -> void:
		pass

	func _sync_state_from_node(_peer_id: int, _node: CharacterBody2D, _moving: bool, _walking: bool) -> void:
		syncs += 1

	func _add_host_peer(_peer_id: int) -> void:
		pass

	func _send_reliable_world_snapshot(peer_id: int) -> void:
		sent.append([peer_id, &"world_snapshot"])

	func _send_oil_container_states_to(peer_id: int) -> void:
		sent.append([peer_id, &"oil_container_state"])

	func _check_loading_complete() -> void:
		pass


var _checks: int = 0
var _failures: int = 0
var _serial: int = 0


func _ready() -> void:
	call_deferred("_run")


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
	print("FINALE_NETWORK_CHECK %s %s" % ["PASS" if ok else "FAIL", label])


func _fixture() -> Dictionary:
	_serial += 1
	var world := TestWorld.new()
	world.name = "World%d" % _serial
	world.net = NetStub.new()
	world._host_world_ready = true
	add_child(world)
	var trigger := TriggerStub.new()
	trigger.name = "Trigger"
	world.add_child(trigger)
	for peer_id: int in [1, 2, 3]:
		var player := PlayerStub.new()
		world.add_child(player)
		world._players[peer_id] = {"node": player, "input": Vector2.RIGHT}
	world._ready_client_peers = {2: true}
	return {"world": world, "trigger": trigger, "path": get_path_to(trigger),
		"service": world._get_finale_service()}


func _test_validation() -> void:
	var f: Dictionary = _fixture()
	var world: TestWorld = f.world
	var trigger: TriggerStub = f.trigger
	var service: Variant = f.service
	var path: NodePath = f.path
	_check(service.resolve_trigger(path) == trigger, "源地图相对路径解析")
	_check(service.resolve_trigger(trigger.get_path()) == null, "拒绝绝对路径")
	_check(service.resolve_trigger(NodePath("../Trigger")) == null, "拒绝越界祖先路径")
	_check(service.resolve_trigger(NodePath(str(path) + ":position")) == null, "拒绝属性路径")
	service.request(3, path)
	_check(not service.is_active(), "未ready玩家不能触发")
	trigger.allowed = false
	service.request(2, path)
	_check(not service.is_active() and world.sent.back()[1] == &"finale_trigger_rejected", "条件不满足可靠拒绝")
	trigger.allowed = true
	world._players[2]["downed"] = true
	service.request(2, path)
	_check(not service.is_active(), "倒地玩家不能请求撤离")
	world._players[2]["downed"] = false
	var player: PlayerStub = world._players[2]["node"]
	player.current_hp = 0.0
	service.request(2, path)
	_check(not service.is_active(), "死亡玩家不能请求撤离")
	player.current_hp = 100.0
	player.position = Vector2(100, 0)
	service.request(2, path)
	_check(not service.is_active(), "按Host实体位置校验距离")
	player.position = Vector2.ZERO
	trigger.hide()
	service.request(2, path)
	_check(not service.is_active(), "隐藏触发器拒绝请求")
	trigger.show()
	service.request(1, NodePath("missing"))
	_check(not service.is_active(), "不存在节点不能开启事务")
	service.request(1, path)
	_check(service.is_active() and trigger.starts == 1, "Host本地请求正常启动")
	world.free()


func _test_host_barrier_and_join() -> void:
	var f: Dictionary = _fixture()
	var world: TestWorld = f.world
	var trigger: TriggerStub = f.trigger
	var service: Variant = f.service
	var path: NodePath = f.path
	service.request(2, path)
	var token: int = service.token
	_check(service.participants.size() == 2 and not service.participants.has(3), "仅Host和ready端参与首轮")
	service.report_finished(2, path, token)
	_check(trigger.finishes == 0, "客户端单边声称结束不能提交")
	service.report_finished(1, path, token)
	_check(trigger.finishes == 0, "不能伪造Host本地完成")
	world._accept_ready_peer(3)
	_check(service.participants.has(3) and not service.participants[3], "中途ready纳入屏障")
	var methods: Array = []
	for packet: Array in world.sent:
		if packet[0] == 3:
			methods.append(packet[1])
	_check(methods == [&"world_snapshot", &"oil_container_state", &"finale_presentation_start"], "中途ready先快照和容器状态再补演出")
	world.finale_presentation_finished(path, token)
	_check(trigger.finishes == 0, "Host已完成仍等待中途加入者")
	service.report_finished(3, path, token + 1)
	service.report_finished(3, NodePath("wrong"), token)
	_check(trigger.finishes == 0, "错误token和路径不解除屏障")
	service.peer_left(3)
	_check(trigger.finishes == 1 and service.committed, "等待端断线移除并重新提交检查")
	service.receive_commit(path, token)
	service.report_finished(2, path, token)
	service.request(2, path)
	_check(trigger.finishes == 1 and trigger.starts == 1, "重复完成提交和请求幂等")
	_check(world.is_finale_presentation_active(), "提交后ED期间保持动作冻结")
	world._on_scene_transition_started("res://next.tscn")
	_check(not service.is_active() and trigger.cancellations == 1, "切图清理并取消本地演出")
	service.finish_local(path, token)
	_check(trigger.finishes == 1, "取消后的迟到回调不能提交")
	world.free()


func _test_all_completed() -> void:
	var f: Dictionary = _fixture()
	var world: TestWorld = f.world
	var trigger: TriggerStub = f.trigger
	var service: Variant = f.service
	var path: NodePath = f.path
	world.request_finale_trigger(path)
	var old_token: int = service.token
	world.finale_presentation_finished(path, old_token)
	_check(trigger.finishes == 0, "Host先完成仍等待Client")
	service.report_finished(2, path, old_token)
	_check(trigger.finishes == 1, "全参与端完成后提交ED")
	service.cancel()
	world.request_finale_trigger(path)
	_check(service.token > old_token, "同图事务取消后token不复用")
	service.report_finished(2, path, old_token)
	_check(not service.participants[2], "旧事务完成消息不能确认新事务")
	world.free()


func _test_client_idempotence() -> void:
	var f: Dictionary = _fixture()
	var world: TestWorld = f.world
	var trigger: TriggerStub = f.trigger
	var path: NodePath = f.path
	world.net.is_host = false
	world.net.my_peer_id = 2
	world.finale_presentation_start(path, 10)
	world.finale_presentation_start(path, 10)
	_check(trigger.starts == 1, "Client重复start不重播")
	world.finale_presentation_finished(path, 10)
	_check(trigger.finishes == 0 and world.sent.back()[1] == &"finale_presentation_finished_request", "Client演出完仅上报")
	world.finale_presentation_start(path, 10)
	_check(trigger.starts == 1, "Client完成后重发start仅重报完成")
	world.finale_presentation_commit(path, 9)
	_check(trigger.finishes == 0, "Client拒绝旧commit")
	world.finale_presentation_commit(path, 10)
	world.finale_presentation_commit(path, 10)
	_check(trigger.finishes == 1, "Client只在Host commit后finish一次")
	world.free()


func _test_cancel_protocol() -> void:
	var f: Dictionary = _fixture()
	var world: TestWorld = f.world
	var trigger: TriggerStub = f.trigger
	var path: NodePath = f.path
	var service: Variant = f.service
	world.request_finale_trigger(path)
	var old_token: int = service.token
	service.report_failed(3, path, old_token)
	_check(service.is_active(), "未参与者不能取消撤离")
	service.report_failed(2, path, old_token + 1)
	_check(service.is_active(), "错误token不能取消")
	service.report_failed(2, path, old_token)
	_check(not service.is_active() and trigger.cancellations == 1, "参与端演出失败可靠取消并恢复")
	world.request_finale_trigger(path)
	_check(service.token > old_token and trigger.starts == 2, "取消后可重新请求撤离")
	world.free()
	f = _fixture()
	world = f.world
	trigger = f.trigger
	path = f.path
	world.net.is_host = false
	world.net.my_peer_id = 2
	service = f.service
	service.receive_start(path, 5)
	service.receive_cancel(path, 5)
	service.receive_start(path, 5)
	_check(not service.is_active() and trigger.starts == 1, "取消后的迟到start不能重播旧事务")
	service.receive_start(path, 6)
	_check(service.is_active() and trigger.starts == 2, "新token正常重试")
	world.free()


func _test_actual_action_gate() -> void:
	var f: Dictionary = _fixture()
	var world: TestWorld = f.world
	var path: NodePath = f.path
	_check(not world._host_finale_actions_blocked(), "普通对话前无全队冻结")
	var was_locked: bool = Global.actions_locked
	Global.actions_locked = true
	_check(not world._host_finale_actions_blocked(), "普通对话锁不冻结远端队友")
	Global.actions_locked = was_locked
	world.request_finale_trigger(path)
	_check(world._is_host_combat_busy(2), "撤离统一战斗忙闸阻塞远端")
	world._set_input(2, Vector2.RIGHT, true)
	_check(world._players[2]["input"] == Vector2.ZERO and not world._players[2]["walking"], "演出期间输入统一归零")
	var player: PlayerStub = world._players[2]["node"]
	var before: Vector2 = player.position
	world._simulate_host_players(1.0)
	_check(player.position == before and player.velocity == Vector2.ZERO, "Host模拟全部玩家原地冻结")
	# 以下入口必须在访问装备/技能前短路；测试实体故意没有这些业务方法。
	world._try_host_attack(2)
	world._try_host_shove(2)
	_check(not world._try_host_reload(2), "远端装填请求被拒绝")
	world._try_host_awaken(2)
	world._try_host_sa_skill(2, "SA键")
	world._try_host_mukiri(2)
	world._try_host_use_healing(2)
	world._try_host_use_support(2)
	_check(world._perform_host_melee_attack(player, null, false) == 0, "旧近战延迟命中也被拦截")
	world._perform_host_shove(player, null, Vector2.RIGHT)
	_check(true, "主动战斗入口在演出中安全短路")
	world.free()


func _run() -> void:
	_test_validation()
	_test_host_barrier_and_join()
	_test_all_completed()
	_test_client_idempotence()
	_test_cancel_protocol()
	_test_actual_action_gate()
	_check(_checks + 1 == 48, "全部48条协议检查执行到结尾")
	print("FINALE_NETWORK_CHECK_RESULT checks=%d failures=%d" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)
