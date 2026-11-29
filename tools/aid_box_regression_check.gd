extends Node

## 交由主代理串行运行：godot --headless --path <项目> res://tools/aid_box_regression_check.tscn
## 只替换启动、网络发送、表现和收藏落盘边界，恢复和拾取均调用真实生产函数。
## 不加载玩家场景/地图，不启动战役，不调用存档或配置写入。

class NetStub extends Node:
	var online: bool = false
	var is_host: bool = true
	var my_peer_id: int = 1

	func is_online_session() -> bool:
		return online


var _checks: int = 0
var _failures: int = 0
var _player_script: GDScript
var _state_script: GDScript
var _world_script: GDScript
var _pickup_scene: PackedScene
var _aid: Resource
var _spray: Resource
var _net: NetStub
var _fixture: Node


func _ready() -> void:
	call_deferred("_run")


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
	print("AID_BOX_CHECK %s %s" % ["PASS" if ok else "FAIL", label])


func _compile(source: String) -> GDScript:
	var script := GDScript.new()
	script.source_code = source
	var result: Error = script.reload()
	_check(result == OK, "测试边界脚本编译")
	return script if result == OK else null


func _load_dependencies() -> bool:
	_player_script = _compile('extends "res://script/player.gd"\n'
		+ 'var feedback_calls: int = 0\n'
		+ 'func _ready() -> void:\n\tprocess_mode = Node.PROCESS_MODE_DISABLED\n'
		+ 'func _play_item_use_feedback(_item: ItemData) -> void:\n\tfeedback_calls += 1\n')
	_state_script = _compile('extends "res://script/player_state.gd"\n'
		+ 'var acquired_calls: int = 0\n'
		+ 'func mark_acquired(_item: Resource) -> void:\n\tacquired_calls += 1\n')
	_world_script = _compile('extends "res://script/network_world.gd"\n'
		+ 'var sent: Array = []\n'
		+ 'var pickup_snapshots: int = 0\n'
		+ 'var world_snapshots: int = 0\n'
		+ 'func _ready() -> void:\n\tprocess_mode = Node.PROCESS_MODE_DISABLED\n'
		+ 'func _exit_tree() -> void:\n\tpass\n'
		+ 'func _send_to_ready_clients(method: StringName, args: Array = []) -> void:\n\tsent.append([method, args])\n'
		+ 'func _send_pickup_snapshot_to_ready_clients() -> void:\n\tpickup_snapshots += 1\n'
		+ 'func _broadcast_reliable_world_snapshot() -> void:\n\tworld_snapshots += 1\n')
	_pickup_scene = load("res://object/healing_pickup.tscn") as PackedScene
	_aid = load("res://object/item_aid_box.tres")
	_spray = load("res://object/item_first_aid_spray.tres")
	return _player_script != null and _state_script != null and _world_script != null \
		and _pickup_scene != null and _aid != null and _spray != null


func _new_fixture(online: bool, hp_values: Array) -> void:
	if is_instance_valid(_fixture):
		_fixture.free()
	Players.clear_seats()
	_net.online = online
	_fixture = Node.new()
	_fixture.process_mode = Node.PROCESS_MODE_DISABLED
	add_child(_fixture)
	var character_script: Script = load("res://script/character_data.gd") as Script
	for hp: float in hp_values:
		var state: Variant = _state_script.new()
		var character: Variant = character_script.new()
		character.max_hp = 500
		character.max_tp = 100
		character.nursing = true
		state.character = character
		state.current_hp = hp
		state.current_tp = 0
		Players.add_seat(state)


func _new_player(seat_index: int) -> CharacterBody2D:
	var player: CharacterBody2D = _player_script.new() as CharacterBody2D
	var sprite := Sprite2D.new()
	sprite.name = "Sprite2D"
	player.add_child(sprite)
	var timer := Timer.new()
	timer.name = "AnimationTimer"
	player.add_child(timer)
	var state: Variant = Players.get_seat(seat_index)
	player.set("current_character", state.character)
	player.set("max_hp", state.get_max_hp())
	player.set("current_hp", state.current_hp)
	_fixture.add_child(player)
	Players.register_entity(player, seat_index)
	return player


func _new_pickup(player: CharacterBody2D) -> Node2D:
	var pickup: Node2D = _pickup_scene.instantiate() as Node2D
	pickup.set("cap_exempt", true)
	pickup.set("hold_indicator_enabled", false)
	pickup.set("item", _aid)
	_fixture.add_child(pickup)
	pickup.set("_player_ref", player)
	pickup.set("_player_in_range", true)
	pickup.set("_spawn_msec", Time.get_ticks_msec() - 1000)
	pickup.call("configure_network_pickup", 101)
	return pickup


func _test_single_party() -> void:
	_new_fixture(false, [500.0, 120.0, 490.0, 0.0])
	var player: CharacterBody2D = _new_player(0)
	var teammate: CharacterBody2D = _new_player(1)
	var pickup: Node2D = _new_pickup(player)
	var state: Variant = Players.get_seat(0)
	_check(bool(pickup.call("_can_use_immediately", state)), "单机自己满血、队友掉血仍可用")
	_check(bool(pickup.call("can_use_function_key")), "单机队友需要治疗时占用功能键")
	_check(bool(pickup.call("_do_pickup")), "单机实际拾取事务成功")
	_check(is_equal_approx(float(player.get("current_hp")), 500.0), "拾取者满血不溢出")
	_check(is_equal_approx(float(teammate.get("current_hp")), 220.0), "在场队员只回复100、不叠加看护")
	_check(is_equal_approx(Players.get_seat(1).current_hp, 220.0), "在场队员账本同步")
	_check(Players.get_entity_for_seat(2) == null and is_equal_approx(Players.get_seat(2).current_hp, 500.0), "无实体备用队员恢复且钳制上限")
	_check(is_zero_approx(Players.get_seat(3).current_hp), "救急箱不复活死亡备用队员")
	_check(state.healing_item == null and state.healing_item_count == 0 and Players.team_spray_count == 0, "单机救急箱不占治疗槽或共用池")
	_check(pickup.is_queued_for_deletion() and int(player.get("feedback_calls")) == 1 and state.acquired_calls == 1, "成功仅消费一次并记一次获取/使用反馈")
	_check(not bool(pickup.call("_do_pickup")), "同帧重复拾取被拒绝")
	_check(is_equal_approx(float(teammate.get("current_hp")), 220.0) and state.acquired_calls == 1 and int(player.get("feedback_calls")) == 1, "重复请求不重复治疗、记账或反馈")


func _test_single_full_and_reserve_only() -> void:
	_new_fixture(false, [500.0, 500.0, 0.0])
	var player: CharacterBody2D = _new_player(0)
	var pickup: Node2D = _new_pickup(player)
	var state: Variant = Players.get_seat(0)
	_check(not bool(pickup.call("_can_use_immediately", state)), "存活队伍全满时死亡座位不算受伤")
	_check(not bool(pickup.call("can_use_function_key")), "全队满血不抢功能键")
	_check(not bool(pickup.call("_do_pickup")) and not pickup.is_queued_for_deletion(), "单机全满不消耗地面救急箱")
	Players.get_seat(1).current_hp = 250.0
	_check(bool(pickup.call("_can_use_immediately", state)), "仅无实体备用受伤也允许领取")
	_check(bool(pickup.call("_do_pickup")) and is_equal_approx(Players.get_seat(1).current_hp, 350.0), "实际拾取恢复无实体备用恰好100")


func _test_online_inventory() -> void:
	_new_fixture(true, [500.0, 500.0, 500.0])
	var player: CharacterBody2D = _new_player(0)
	var pickup: Node2D = _new_pickup(player)
	_check(bool(pickup.call("_can_use_immediately", Players.get_seat(0))), "多人全员满血但空槽仍可领取")
	_check(bool(pickup.call("_do_pickup")), "多人满血实际拾取成功")
	for state: Variant in Players.seats:
		_check(state.healing_item == _spray and state.healing_item_count == 1 and is_equal_approx(state.current_hp, 500.0), "多人座位%d各加1喷雾、不直接回血" % state.seat_index)
	_check(not bool(pickup.call("_do_pickup")) and Players.get_seat(0).healing_item_count == 1, "多人同帧重复请求不会重复发喷雾")
	for state: Variant in Players.seats:
		state.healing_item_count = Players.spray_per_seat_cap()
	pickup = _new_pickup(player)
	_check(not bool(pickup.call("_can_use_immediately", Players.get_seat(0))), "多人满库存不可用")
	_check(not bool(pickup.call("_do_pickup")) and not pickup.is_queued_for_deletion(), "多人满库存不消耗救急箱")
	var foreign: Resource = _aid.duplicate()
	foreign.set("item_id", "aid_box_test_foreign_healing")
	for state: Variant in Players.seats:
		state.healing_item = foreign
		state.healing_item_count = 1
	_check(not bool(pickup.call("_can_use_immediately", Players.get_seat(0))), "异类治疗槽全部占用时不能领取")
	_check(not bool(pickup.call("_do_pickup")) and not pickup.is_queued_for_deletion(), "异类槽位不兼容时不吞地面道具")
	var available: Variant = Players.get_seat(1)
	available.healing_item = null
	available.healing_item_count = 0
	var hurt: Variant = Players.get_seat(2)
	hurt.current_hp = 200.0
	var teammate: CharacterBody2D = _new_player(2)
	_check(bool(pickup.call("_do_pickup")), "有一个兼容空槽即可结算")
	_check(available.healing_item == _spray and available.healing_item_count == 1, "兼容空槽只获一支喷雾")
	_check(Players.get_seat(0).healing_item == foreign and Players.get_seat(0).healing_item_count == 1, "已有异类治疗品不被覆盖或吞掉")
	_check(is_equal_approx(hurt.current_hp, 200.0) and is_equal_approx(float(teammate.get("current_hp")), 200.0), "多人看护角色捡箱也不直接给队友回血")


func _test_host_entry() -> void:
	_new_fixture(true, [500.0, 500.0])
	var player: CharacterBody2D = _new_player(1)
	var pickup: Node2D = _new_pickup(player)
	var world: Variant = _world_script.new()
	world.net = _net
	_fixture.add_child(world)
	world._players[2] = {"node": player, "state": Players.get_seat(1)}
	world._pickups[101] = pickup
	world.call("_try_host_pickup", 2, 101)
	_check(not world._pickups.has(101) and pickup.is_queued_for_deletion(), "Host入口成功移除拾取物权威记录")
	_check(world.pickup_snapshots == 1 and world.world_snapshots == 1, "Host成功后立即发送拾取快照和可靠世界快照")
	_check(Players.get_seat(0).healing_item_count == 1 and Players.get_seat(1).healing_item_count == 1, "Host入口复用真实每座位喷雾结算")
	world.call("_try_host_pickup", 2, 101)
	_check(world.pickup_snapshots == 1 and Players.get_seat(1).healing_item_count == 1, "Host重复请求不会二次结算或广播")
	for state: Variant in Players.seats:
		state.healing_item_count = Players.spray_per_seat_cap()
	pickup = _new_pickup(player)
	world._pickups[102] = pickup
	world.call("_try_host_pickup", 2, 102)
	_check(world._pickups.has(102) and not pickup.is_queued_for_deletion() and world.world_snapshots == 1, "Host满库存保留道具、不广播成功快照")
	var use_feedback: bool = false
	for packet: Array in world.sent:
		if packet[0] == &"item_use_presentation" and packet[1] == [2, str(_aid.get("item_id")), "healing"]:
			use_feedback = true
	_check(use_feedback, "Host拾取即用可靠广播拾取者使用反馈")


func _run() -> void:
	await get_tree().process_frame
	if not _load_dependencies():
		_check(false, "依赖加载失败，停止专项检查")
		get_tree().quit(1)
		return
	_check(bool(_aid.get("use_on_pickup")) and bool(_aid.get("restore_all_party")) and int(_aid.get("hp_restore")) == 100, "生产救急箱资源配置")
	var root: Window = get_tree().root
	var original_net: Node = root.get_node("Net")
	var original_stats: Node = root.get_node_or_null("ChapterStats")
	# 暂时摘下统计单例，隔离成就持久化；实际治疗、收纳、拾取和Host入口不替换。
	root.remove_child(original_net)
	if original_stats != null:
		root.remove_child(original_stats)
	_net = NetStub.new()
	_net.name = "Net"
	root.add_child(_net)
	_test_single_party()
	_test_single_full_and_reserve_only()
	_test_online_inventory()
	_test_host_entry()
	_fixture.free()
	Players.clear_seats()
	_net.free()
	root.add_child(original_net)
	if original_stats != null:
		root.add_child(original_stats)
	print("AID_BOX_CHECK 总计=%d 失败=%d" % [_checks, _failures])
	get_tree().quit(0 if _failures == 0 else 1)
