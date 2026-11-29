extends Node

## 真实港口场景→实际FinaleTrigger→完整原作演出→标准CampaignEnding总结页。
## 成就写入隔离到工程测试文件，不读写玩家真档，不自动完成滚动名单。
const ACH := preload("res://script/achievements.gd")
var _checks: int = 0
var _failed: int = 0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	await get_tree().process_frame
	ACH.save_path = "res://.workbuddy/tmp/port_finale_test_achievements.json"
	ACH._loaded = true
	ACH._unlocked.clear()
	ACH._progress.clear()
	Director.set_process(false)
	var map: Node = load("res://scene/maps/死亡岛-第四关-港口.tscn").instantiate()
	map.get_node("InfiniteHordeMachine").set("auto_start", false)
	add_child(map)
	for i: int in 5:
		await get_tree().process_frame
	var player: Node2D = Players.get_local_entity()
	_check(is_instance_valid(player), "实际会话装配真实玩家")
	if not is_instance_valid(player):
		get_tree().quit(1)
		return
	var trigger: Node = map.get_node("DecorLayer/FinaleTrigger")
	var container: Node = map.get_node("UpperLayer/OilBarrelContainer")
	player.global_position = (trigger as Node2D).global_position + Vector2(0, 40)
	_check(not bool(trigger.call("can_evacuate")), "生产地图未满燃料不能撤离")
	for i: int in int(container.get("required_count")):
		container.call("host_accept_barrel")
	_check(bool(trigger.call("can_evacuate")), "真实5桶装满后允许撤离")
	var upper: TileMapLayer = map.get_node("UpperLayer")
	var before: int = upper.get_used_cells().size()
	trigger.call("trigger")
	_check(Global.actions_locked and not get_tree().paused, "开门演出开始不暂停画面")
	await get_tree().create_timer(18.5).timeout
	_check(bool(trigger.get("_ending_started")) and get_tree().paused, "开门播完后进入标准ED黑屏阶段")
	_check(upper.get_used_cells().size() < before, "生产地图升降门图块已清除")
	_check(int(trigger.get("walk_direction")) == 1, "开门朝向序列最终为左向")
	var ending: Node
	for node: Node in get_tree().root.get_children():
		if node.has_method("stop_ending_music"):
			ending = node
	_check(is_instance_valid(ending), "真实CampaignEnding存在（非测试替身）")
	var summary: Node = ending.find_child("ChapterSummary", true, false) if ending != null else null
	_check(is_instance_valid(summary), "标准ED已进入实际战役总结页")
	if is_instance_valid(ending):
		ending.call("stop_ending_music")
	get_tree().paused = false
	var session: Node = get_node_or_null("/root/GameSession")
	if session != null:
		session.call("close_session")
	else:
		map.queue_free()
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().create_timer(2.0).timeout
	print("PORT_FINALE_E2E_RESULT checks=%d failed=%d" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)


func _check(ok: bool, text: String) -> void:
	_checks += 1
	if ok:
		print("PASS " + text)
	else:
		_failed += 1
		push_error(text)
