extends Node2D

## 撤离条件与通用剧情步骤行为回归。ED以探针覆盖，不写玩家存档/config/成就。
const DATA := preload("res://script/story/story_script_data.gd")
const PLAYBACK := preload("res://script/story/story_playback.gd")
const CONTAINER := preload("res://script/director/oil_barrel_container.gd")
class TriggerProbe extends "res://script/director/finale_trigger.gd":
	var endings: int = 0
	func _start_local_ending(_host_authorized: bool = false) -> void:
		endings += 1

class ConditionProbe extends Node:
	var allowed: bool = false
	func can_evacuate() -> bool:
		return allowed

var _checks: int = 0
var _failed: int = 0


func _ready() -> void:
	await get_tree().process_frame
	Director.set_process(false)
	await _conditions()
	await _playback_steps()
	await _production_map()
	_check(_checks + 1 == 33, "全部33条断言执行到末尾")
	print("FINALE_CONDITIONS_RESULT checks=%d failed=%d" % [_checks, _failed])
	get_tree().quit(0 if _failed == 0 else 1)


func _check(ok: bool, text: String) -> void:
	_checks += 1
	if ok:
		print("PASS " + text)
	else:
		_failed += 1
		push_error(text)


func _conditions() -> void:
	var oil: Node = CONTAINER.new()
	oil.name = "Fuel"
	oil.set("required_count", 2)
	add_child(oil)
	var trigger := TriggerProbe.new()
	trigger.name = "Exit"
	trigger.required_oil_containers = [NodePath("../Fuel")]
	trigger.unavailable_label = "需要加满燃料"
	trigger.interact_label = "打开撤离门"
	add_child(trigger)
	await get_tree().process_frame
	_check(not trigger.can_evacuate(), "油桶未满拒绝撤离")
	trigger.set("_can_trigger", true)
	trigger.call("_update_label")
	var label: Label = trigger.get("_label") as Label
	_check(label.text == "需要加满燃料", "不可撤离自定义提示")
	trigger.trigger()
	_check(trigger.endings == 0 and not bool(trigger.get("_triggered")), "失败触发不锁死重试")
	oil.call("host_accept_barrel")
	_check(not trigger.can_evacuate(), "油桶只装一半仍不允许")
	oil.call("host_accept_barrel")
	_check(bool(oil.call("is_full")) and int(oil.call("get_filled_count")) == 2, "容器公开查询接口一致")
	_check(trigger.can_evacuate(), "装满允许撤离")
	trigger.set("_can_trigger", true)
	trigger.call("_update_label")
	_check(label.text == "打开撤离门", "可撤离复用interact_label")
	trigger.required_flags = ["test_finale_ready"]
	_check(not trigger.can_evacuate(), "指定flag未满足拒绝")
	Global.quest_flags["test_finale_ready"] = true
	_check(trigger.can_evacuate(), "容器和flag同时满足允许")
	var gate := ConditionProbe.new()
	gate.name = "Gate"
	add_child(gate)
	trigger.condition_node_path = NodePath("../Gate")
	_check(not trigger.can_evacuate(), "自定义条件节点拒绝生效")
	gate.allowed = true
	_check(trigger.can_evacuate(), "自定义条件节点允许生效")
	trigger.condition_node_path = NodePath("../Missing")
	_check(not trigger.can_evacuate(), "坏条件路径不静默放行")
	trigger.condition_node_path = NodePath()
	trigger.required_oil_containers = [NodePath("/root/Global")]
	_check(not trigger.can_evacuate(), "条件路径禁止越界访问autoload")
	trigger.required_oil_containers = [NodePath("../Fuel")]
	trigger.trigger()
	_check(trigger.endings == 1, "无演出直接接原ED入口")
	trigger.trigger()
	trigger.finish_synced_presentation(1)
	_check(trigger.endings == 1, "重复触发或commit只起一次ED")
	trigger.queue_free()
	oil.queue_free()
	gate.queue_free()
	await get_tree().process_frame


func _playback_steps() -> void:
	var target := TriggerProbe.new()
	target.name = "Door"
	add_child(target)
	var layer := TileMapLayer.new()
	layer.name = "Tiles"
	var atlas := TileSetAtlasSource.new()
	var image := Image.create(64, 32, false, Image.FORMAT_RGBA8)
	image.fill(Color.WHITE)
	atlas.texture = ImageTexture.create_from_image(image)
	atlas.texture_region_size = Vector2i(32, 32)
	atlas.create_tile(Vector2i.ZERO)
	atlas.create_tile(Vector2i(1, 0))
	var tiles := TileSet.new()
	tiles.tile_size = Vector2i(32, 32)
	tiles.add_source(atlas, 0)
	layer.tile_set = tiles
	layer.set_cell(Vector2i.ZERO, 0, Vector2i.ZERO)
	layer.set_cell(Vector2i(1, 0), 0, Vector2i(1, 0))
	add_child(layer)
	var playback: Node = PLAYBACK.new()
	add_child(playback)
	var steps: Array = [
		{"type": "direction", "target": "self", "direction": 2},
		{"type": "visibility", "target": "Door", "visible": false},
		{"type": "tile_replace", "target": "Tiles", "source_id": 0, "atlas_cells": [[0, 0]]},
		{"type": "screen_tint", "color": [1.0, 1.0, 1.0, 0.2], "seconds": 0.02, "wait": true},
		{"type": "wait", "seconds": 0.02}]
	playback.call("play_steps", steps, target)
	_check(Global.actions_locked and not get_tree().paused, "演出锁操作但不暂停树")
	var result: bool = await playback.finished
	_check(result, "无对白演出能够执行并完成")
	_check(target.walk_direction == 2 and not target.visible, "朝向与显隐步骤实际生效")
	_check(layer.get_cell_source_id(Vector2i.ZERO) == -1 and layer.get_cell_source_id(Vector2i(1, 0)) == 0, "只替换指定图集块，不破坏其他图块")
	_check(not Global.actions_locked and int(Global.get("_enemy_freeze_count")) == 0, "演出完成释放动作与单人敌人锁")
	var tint: CanvasLayer = playback.get("_tint_layer") as CanvasLayer
	_check(tint.layer < 95 and is_equal_approx((tint.get_node("Tint") as ColorRect).color.a, 0.2), "色调只覆盖世界，不盖住对话")
	playback.queue_free()
	var cancel: Node = PLAYBACK.new()
	add_child(cancel)
	cancel.call("play_steps", [{"type": "wait", "seconds": 60.0}], target)
	cancel.call("cancel")
	_check(not Global.actions_locked, "取消长演出不残留锁")
	cancel.queue_free()
	var page_cancel: Node = PLAYBACK.new()
	add_child(page_cancel)
	page_cancel.call("play_steps", [{"type": "page", "speaker": "测试", "lines": ["取消页面"]}], target)
	await get_tree().process_frame
	await get_tree().process_frame
	_check(page_cancel.get("_dialogue") != null and Global.actions_locked, "实际对话演出持有操作锁")
	page_cancel.call("cancel")
	_check(not Global.actions_locked and int(Global.get("_enemy_freeze_count")) == 0, "取消页面演出释放全部嵌套锁")
	page_cancel.queue_free()
	layer.queue_free()
	target.queue_free()
	await get_tree().process_frame


func _production_map() -> void:
	var map: Node = load("res://scene/maps/死亡岛-第四关-港口.tscn").instantiate()
	map.set("session_enabled", false)
	map.get_node("InfiniteHordeMachine").set("auto_start", false)
	var trigger: Node = map.get_node("DecorLayer/FinaleTrigger")
	_check(trigger.get("presentation_story_key") == "map0033_port_escape", "港口绑定原作EV0069演出key")
	_check((trigger.get("required_oil_containers") as Array).size() == 1, "港口配置指定油桶容器条件")
	_check(trigger.get_node_or_null((trigger.get("required_oil_containers") as Array)[0]) == map.get_node("UpperLayer/OilBarrelContainer"), "港口条件指向实际容器")
	_check(int(map.get_node("UpperLayer/OilBarrelContainer").get("required_count")) == 5, "保留作者原有5桶要求")
	map.free()
	var steps: Array = DATA.playback_steps_for("map0033_port_escape", "のび太")
	# 演出是作者可编辑数据，检查结构而不是写死步骤数/等待时长。
	var types: Array[String] = []
	for step: Dictionary in steps:
		types.append(str(step.get("type", "")))
	_check(types.has("music_stop") and types.has("sound") and types.has("tile_replace") and types.has("direction"), "港口自定义演出完整展开核心步骤")
	_check(DATA.pages_for("map0033_port_escape", "のび太").is_empty(), "港口演出不硬加对白")
	var duration: float = 0.0
	for step: Dictionary in steps:
		if str(step["type"]) in ["wait", "screen_tint"]:
			duration += float(step.get("seconds", 0))
	_check(is_finite(duration) and duration >= 0.0, "港口可编辑演出总时长是有效非负数值")
	var sequence: Node = load("res://object/story_sequence.tscn").instantiate()
	sequence.set("story_key", "map0033_port_escape")
	_check(sequence.call("_presentation_steps") == steps, "通用自定义剧情节点复用同一演出步骤")
	sequence.free()
