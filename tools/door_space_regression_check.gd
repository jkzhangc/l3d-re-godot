extends Node2D

## 仅测试工具；主代理串行执行，本文件不会保存配置或存档。
## 入口：godot --headless --path <项目> res://tools/door_space_regression_check.tscn

const COURTYARD: String = "res://scene/maps/死亡岛-第三关-监狱后院.tscn"
const SEALED_PATH: NodePath = ^"DecorLayer/ChoiceDoor_RM2K3_E0073"
const WAREHOUSE_PATH: NodePath = ^"DecorLayer/ChoiceDoor_RM2K3_E0068"
const ASSIST = preload("res://script/corner_assist.gd")

class DoorProbe extends "res://script/director/choice_door.gd":
	var sounds: Array[Dictionary] = []

	# 只替换音频出口，其余开门、flag、计时与碰撞均走真实实现。
	func _play_sfx(stream: AudioStream) -> void:
		sounds.append({"stream": stream, "ticks": Time.get_ticks_msec(),
			"committed": Global.has_quest_flag(open_flag)})


class NetProbe extends RefCounted:
	var is_host: bool = false
	var my_peer_id: int = 2


class TestWorld extends "res://script/network_world.gd":
	var synced: int = 0

	func _ready() -> void:
		set_process(false)
		set_physics_process(false)
		_client_local_ready = true

	func _exit_tree() -> void:
		pass

	func _read_local_direction() -> Vector2:
		return Vector2.RIGHT

	func _local_player_is_throw_aiming() -> bool:
		return false

	func _is_host_throwable_aiming(_peer_id: int) -> bool:
		return false

	# 仅截断后续数据表现，不替换两个待测移动入口或其保护条件。
	func _sync_state_from_node(_peer_id: int, _node: CharacterBody2D,
			_moving: bool, _walking: bool) -> void:
		synced += 1


class MovementProbe extends CharacterBody2D:
	var network_local_prediction: bool = true
	var network_swallow_locked: bool = false
	var run_speed: float = 100.0
	var walk_speed: float = 50.0
	var moves: int = 0
	var appearances: int = 0

	func is_network_dead() -> bool:
		return false

	func update_facing(_direction: Vector2) -> void:
		pass

	func update_appearance(_moving: bool, _walking: bool) -> void:
		appearances += 1

	func move_with_corner_assist() -> void:
		moves += 1
		ASSIST.move_with_assist(self, velocity, true, run_speed, 4.0, 1.0, true)


var _checks: int = 0
var _failures: int = 0
var _age: float = 0.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	call_deferred("_run")


func _process(delta: float) -> void:
	_age += delta
	if _age > 35.0:
		push_error("DOOR_SPACE_CHECK 超时，可能有脚本错误中断协程")
		get_tree().quit(1)


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
	print("DOOR_SPACE_CHECK %s %s" % ["PASS" if ok else "FAIL", label])


func _door_from_map(path: NodePath = SEALED_PATH) -> DoorProbe:
	var packed: PackedScene = load(COURTYARD) as PackedScene
	var source_map: Node = packed.instantiate()
	var source: Node2D = source_map.get_node(path) as Node2D
	var door := DoorProbe.new()
	for property: Dictionary in source.get_property_list():
		var usage: int = int(property["usage"])
		if (usage & PROPERTY_USAGE_SCRIPT_VARIABLE) != 0 and (usage & PROPERTY_USAGE_STORAGE) != 0:
			door.set(StringName(property["name"]), source.get(StringName(property["name"])))
	door.name = source.name
	door.transform = source.transform
	for child: Node in source.get_children():
		_clear_owner(child)
		source.remove_child(child)
		door.add_child(child)
	source_map.free()
	door.set_meta("opened_count", 0)
	door.opened.connect(_count_opened.bind(door))
	return door


func _clear_owner(node: Node) -> void:
	node.owner = null
	for child: Node in node.get_children():
		_clear_owner(child)


func _count_opened(door: DoorProbe) -> void:
	door.set_meta("opened_count", int(door.get_meta("opened_count")) + 1)


func _repeat_open(door: DoorProbe) -> void:
	for index: int in range(3):
		door._start_flow()
		door._open_door()
		Global.quest_flag_changed.emit(door.open_flag, true)


func _test_door() -> void:
	var door: DoorProbe = _door_from_map()
	_check(door.sound_only and not door.ask_choice and not door.require_flag.is_empty()
		and door.locked_sound != null and door.unlock_sound != null and door.open_sound != null,
		"读取真实73号门条件及三类音效配置")
	Global.quest_flags.erase(door.open_flag)
	Global.quest_flags.erase(door.require_flag)
	var fixture := Node2D.new()
	fixture.position = Vector2(111.0, -37.0)
	add_child(fixture)
	fixture.add_child(door)
	var original_position: Vector2 = door.global_position
	var original_body: Node = door.get_node_or_null("Body")
	_check(original_body is StaticBody2D, "真实门场景包含阻挡Body")
	door._start_flow()
	_check(door.sounds.size() == 1 and door.sounds[0]["stream"] == door.locked_sound,
		"sound_only无钥匙只播放锁门声")
	_check(not door._opened and not door._opening and not door._playing
		and not Global.has_quest_flag(door.open_flag) and door._dlg == null,
		"锁门不提交flag、不弹对话且释放交互占用")
	_check(is_instance_valid(original_body) and not original_body.is_queued_for_deletion(),
		"无钥匙保留门碰撞")
	door.sounds.clear()
	Global.apply_quest_flag(door.require_flag, door.require_flag_value)
	# 先让大图同步加载的长帧结束，避免新建计时器扣入创建之前的整帧耗时。
	await get_tree().process_frame
	await get_tree().process_frame
	door._start_flow()
	_check(Global.has_quest_flag(door.open_flag) and door._opening and not door._opened,
		"先提交真实flag，再进入异步开锁等待")
	_check(door.sounds.size() == 1 and door.sounds[0]["stream"] == door.unlock_sound
		and bool(door.sounds[0]["committed"]), "开锁音只播放一次且flag已提交")
	_repeat_open(door)
	_check(door.sounds.size() == 1 and int(door.get_meta("opened_count")) == 0,
		"await期间重复交互、开门和flag不会重入或提前opened")
	await get_tree().create_timer(door.unlock_delay + 0.08).timeout
	_check(door.sounds.size() == 2 and door.sounds[1]["stream"] == door.open_sound,
		"开锁结束后仅播放一次开门音")
	if door.sounds.size() >= 2:
		_check(int(door.sounds[1]["ticks"]) - int(door.sounds[0]["ticks"])
			>= int(door.unlock_delay * 1000.0) - 35, "开锁音先于开门音且保持地图配置间隔")
	_check(door._opened and not door._opening and not door._playing
		and int(door.get_meta("opened_count")) == 1, "opened仅发一次且异步状态收敛")
	_repeat_open(door)
	await get_tree().process_frame
	_check(door.sounds.size() == 2 and int(door.get_meta("opened_count")) == 1,
		"开完后重复入口和重复flag仍然幂等")
	_check(not is_instance_valid(original_body) and door.get_node_or_null("Body") == null,
		"开门后真实Body已移除")
	_check(door.global_position == original_position and not door.visible and not door.is_processing(),
		"开门不改世界坐标，隐藏并关闭process")
	fixture.free()

	var reloaded: DoorProbe = _door_from_map()
	add_child(reloaded)
	await get_tree().process_frame
	_check(reloaded._opened and reloaded.sounds.is_empty()
		and int(reloaded.get_meta("opened_count")) == 0 and not reloaded.is_processing()
		and reloaded.get_node_or_null("Body") == null,
		"重载真实门配置静默恢复，不发opened且ready不会重启process")
	reloaded.free()


func _test_restore(world: TestWorld) -> void:
	for nested: bool in [false, true]:
		var door: DoorProbe = _door_from_map()
		Global.quest_flags.erase(door.open_flag)
		add_child(door)
		var original_position: Vector2 = door.global_position
		Global.quest_flags_restoring = nested
		var flags: Dictionary = {door.open_flag: true}
		world.sync_quest_flags_rpc(flags)
		_check(Global.quest_flags_restoring == nested, "全量sync恢复原restoring状态 nested=%s" % nested)
		Global.quest_flags_restoring = false
		await get_tree().process_frame
		_check(door._opened and door.sounds.is_empty() and int(door.get_meta("opened_count")) == 0
			and door.get_node_or_null("Body") == null and not door.is_processing()
			and door.global_position == original_position, "真实sync_quest_flags_rpc静默恢复门结果")
		door.free()
	var pending: DoorProbe = _door_from_map()
	Global.quest_flags.erase(pending.open_flag)
	add_child(pending)
	Global.apply_quest_flag(pending.open_flag, true)
	_check(pending._opening and pending.sounds.size() == 1, "增量flag直接驱动真实开锁序列")
	world.sync_quest_flags_rpc({pending.open_flag: true})
	# 全量相同值不会发增量信号；显式恢复信号覆盖读档期间的迟到回调。
	Global.quest_flags_restoring = true
	Global.quest_flag_changed.emit(pending.open_flag, true)
	Global.quest_flags_restoring = false
	await get_tree().create_timer(pending.unlock_delay + 0.08).timeout
	_check(pending._opened and pending.sounds.size() == 1
		and int(pending.get_meta("opened_count")) == 0, "await中恢复结果可取消迟到开门音与opened")
	pending.free()


func _new_body() -> MovementProbe:
	var body := MovementProbe.new()
	body.process_mode = Node.PROCESS_MODE_PAUSABLE
	var shape := CollisionShape2D.new()
	var rectangle := RectangleShape2D.new()
	rectangle.size = Vector2(12.0, 12.0)
	shape.shape = rectangle
	body.add_child(shape)
	return body


func _exercise_invalid(world: TestWorld, body: MovementProbe, label: String) -> void:
	var original_position: Vector2 = body.position
	var moves: int = body.moves
	body.velocity = Vector2(80.0, 0.0)
	_check(not ASSIST.can_simulate_body(body), label + " helper拒绝不可模拟body")
	for enabled: bool in [false, true]:
		_check(not ASSIST.move_with_assist(body, body.velocity, enabled, 100.0, 4.0, 1.0, true),
			label + " 真实移动入口拒绝 enabled=%s" % enabled)
	world._players[2] = {"node": body, "input": Vector2.RIGHT, "walking": true}
	world.net.is_host = false
	world._predict_client_local_movement()
	_check(body.moves == moves and body.velocity == Vector2.ZERO
		and world._players[2]["input"] == Vector2.ZERO, label + " Client真实预测在模拟前停止")
	body.velocity = Vector2(80.0, 0.0)
	world._players[2]["input"] = Vector2.RIGHT
	world.net.is_host = true
	world._simulate_host_players(1.0 / 60.0)
	_check(body.moves == moves and body.velocity == Vector2.ZERO
		and world._players[2]["input"] == Vector2.ZERO and body.position == original_position,
		label + " Host真实模拟清输入但不运动查询")
	print("DOOR_SPACE_STATE %s inside=%s process=%s space=%s" % [label,
		body.is_inside_tree(), body.is_inside_tree() and body.can_process(), PhysicsServer2D.body_get_space(body.get_rid()).is_valid()])


func _test_spaces(world: TestWorld) -> void:
	var body: MovementProbe = _new_body()
	_exercise_invalid(world, body, "离树")
	add_child(body)
	await get_tree().physics_frame
	await get_tree().process_frame
	_check(ASSIST.can_simulate_body(body), "正常body在物理space内，防止所有状态误拦截")
	world._players[2] = {"node": body, "input": Vector2.RIGHT}
	world.net.is_host = false
	world._predict_client_local_movement()
	world.net.is_host = true
	world._simulate_host_players(1.0 / 60.0)
	_check(body.moves == 2 and world.synced == 1, "正常Client/Host入口都确实到达真实移动")

	body.process_mode = Node.PROCESS_MODE_DISABLED
	await get_tree().process_frame
	_exercise_invalid(world, body, "disabled_REMOVE")
	body.disable_mode = CollisionObject2D.DISABLE_MODE_KEEP_ACTIVE
	await get_tree().process_frame
	_check(PhysicsServer2D.body_get_space(body.get_rid()).is_valid(), "KEEP_ACTIVE禁process仍保留space")
	_exercise_invalid(world, body, "disabled_KEEP_ACTIVE")
	body.process_mode = Node.PROCESS_MODE_PAUSABLE
	body.disable_mode = CollisionObject2D.DISABLE_MODE_REMOVE
	get_tree().paused = true
	await get_tree().process_frame
	_exercise_invalid(world, body, "总结暂停")
	get_tree().paused = false
	await get_tree().physics_frame
	await get_tree().process_frame
	_check(ASSIST.can_simulate_body(body), "总结恢复后body重新可模拟")
	var original_space: RID = PhysicsServer2D.body_get_space(body.get_rid())
	PhysicsServer2D.body_set_space(body.get_rid(), RID())
	_check(body.is_inside_tree() and body.can_process(), "no-space独立于离树和process禁用")
	_exercise_invalid(world, body, "no-space")
	PhysicsServer2D.body_set_space(body.get_rid(), original_space)
	world._players.clear()
	body.free()
	_check(not ASSIST.can_simulate_body(null), "空body安全拒绝")


func _test_action_locks(world: TestWorld) -> void:
	var previous_local: Node2D = Players.get_local_entity()
	var local: MovementProbe = _new_body()
	var remote: MovementProbe = _new_body()
	add_child(local)
	add_child(remote)
	remote.position = Vector2(100.0, 0.0)
	Players.register_entity(local, 0)
	Players.register_entity(remote, 1)
	Players.set_local_entity(local)
	await get_tree().physics_frame
	await get_tree().process_frame
	var previous_process: int = local.process_mode
	var previous_disable: int = local.disable_mode
	Global.lock_actions()
	Global.lock_actions()
	_check(Global.actions_locked and int(Global.get("_action_lock_count")) == 2
		and local.process_mode == Node.PROCESS_MODE_DISABLED
		and local.disable_mode == CollisionObject2D.DISABLE_MODE_KEEP_ACTIVE,
		"嵌套动作锁只禁本机process并保留物理空间")
	_check(remote.process_mode == Node.PROCESS_MODE_PAUSABLE
		and remote.disable_mode == CollisionObject2D.DISABLE_MODE_REMOVE and remote.can_process(),
		"远端玩家不被本地对话锁住")
	_check(PhysicsServer2D.body_get_space(local.get_rid()).is_valid(), "锁定期间本地body仍在space")
	_exercise_invalid(world, local, "Global嵌套动作锁")
	Global.unlock_actions()
	_check(Global.actions_locked and local.process_mode == Node.PROCESS_MODE_DISABLED,
		"释放一层锁不提前恢复")
	Global.unlock_actions()
	_check(not Global.actions_locked and local.process_mode == previous_process
		and local.disable_mode == previous_disable and not local.has_meta("_action_prev_disable_mode"),
		"最终解锁恢复原process和disable_mode并清理临时meta")
	_check(ASSIST.can_simulate_body(local) and ASSIST.can_simulate_body(remote), "解锁后双方物理空间正常")
	Global.unlock_actions()
	_check(int(Global.get("_action_lock_count")) == 0 and not Global.actions_locked, "额外解锁不使计数变负")
	world._players.clear()
	Players.unregister_entity(local)
	Players.unregister_entity(remote)
	Players.set_local_entity(previous_local)
	local.free()
	remote.free()


func _run() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	_check(not Global.actions_locked and not Net.is_online_session(), "测试从离线未锁定状态开始")
	var original_flags: Dictionary = Global.quest_flags.duplicate(true)
	var original_restoring: bool = Global.quest_flags_restoring
	Global.quest_flags_restoring = false
	var world := TestWorld.new()
	world.net = NetProbe.new()
	add_child(world)
	await _test_door()
	await _test_restore(world)
	await _test_spaces(world)
	await _test_action_locks(world)
	world.free()
	Global.quest_flags = original_flags
	Global.quest_flags_restoring = original_restoring
	print("DOOR_SPACE_CHECK checks=%d failures=%d" % [_checks, _failures])
	get_tree().quit(0 if _failures == 0 else 1)
