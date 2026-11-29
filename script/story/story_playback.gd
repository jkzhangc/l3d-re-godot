extends Node

## 通用剧情演出执行器：对话、音效、等待、停音乐、屏幕色调、朝向、显隐、图块替换。
## 不改SceneTree.paused。普通剧情单人冻结敌人，联机不冻结；Host决定撤离事务。
## 所有节点路径均限制于当前源地图，资源只由本地剧情数据解析，不执行任意脚本。
const DATA := preload("res://script/story/story_script_data.gd")
const MAP_QUERY := preload("res://script/map/map_locator.gd")
const DIALOGUE := preload("res://scene/ui/safehouse_dialogue.tscn")
signal finished(success: bool)
signal step_started(index: int, type: String)
var _context: Node
var _steps: Array = []
var _active: bool = false
var _locked: bool = false
var _freeze: bool = false
var _dialogue: Node
var _tint_layer: CanvasLayer
var _tweens: Array[Tween] = []
var _timer: Timer


func play_key(key: String, character_name: String, context: Node) -> void:
	play_steps(DATA.playback_steps_for(key, character_name), context)


func play_steps(steps: Array, context: Node) -> void:
	if _active:
		return
	_context = context
	_steps = steps.duplicate(true)
	_active = true
	Global.lock_movement()
	Global.lock_actions()
	_locked = true
	if not Players.is_online_session():
		Global.freeze_enemies()
		_freeze = true
	call_deferred("_run")


func _run() -> void:
	var success: bool = true
	for i: int in _steps.size():
		if not _active or not is_inside_tree():
			return
		if not (_steps[i] is Dictionary):
			continue
		var step: Dictionary = _steps[i]
		var type: String = str(step.get("type", "page"))
		step_started.emit(i, type)
		if not await _execute(step, type):
			success = false
			break
		if not _active:
			return
	if not _active:
		return
	_active = false
	_release_locks()
	finished.emit(success)


func _execute(step: Dictionary, type: String) -> bool:
	match type:
		"page":
			var page: Dictionary = DATA._page_of(step)
			if page.is_empty():
				return true
			page["portrait"] = DATA.resolve_portrait(page)
			_dialogue = DIALOGUE.instantiate()
			_dialogue.set("max_pages", 0)
			_dialogue.set("cooldown_seconds", 0.0)
			add_child(_dialogue)
			var pages: Array[Dictionary] = [page]
			var current_dialogue: Node = _dialogue
			current_dialogue.call("open_mixed_pages", pages)
			await current_dialogue.dialogue_closed
			if is_instance_valid(current_dialogue):
				current_dialogue.queue_free()
			if _dialogue == current_dialogue:
				_dialogue = null
		"sound":
			var path: String = str(step.get("path", ""))
			if not path.is_empty() and ResourceLoader.exists(path):
				var sound: AudioStream = load(path) as AudioStream
				if sound != null:
					# 演出末步会立即释放runner，尾音需挂地图，避免开门声只响一瞬。
					var sound_host: Node = _map_root()
					Global.play_sfx_managed(sound, sound_host if sound_host != null else self, false, clampf(float(step.get("pitch", 1.0)), 0.1, 4.0), Vector2.INF, float(step.get("volume_db", 0.0)))
		"wait":
			await _wait(float(step.get("seconds", 0.0)))
		"music_stop":
			Director.stop_all_music(true)
			_stop_music(_map_root())
		"screen_tint":
			var values: Array = step.get("color", [1.0, 1.0, 1.0, 0.2])
			if values.size() != 4:
				return false
			var rect: ColorRect = _ensure_tint()
			var color := Color(float(values[0]), float(values[1]), float(values[2]), float(values[3]))
			var seconds: float = maxf(0.0, float(step.get("seconds", 0.0)))
			if seconds <= 0:
				rect.color = color
			else:
				var tween := create_tween()
				_tweens.append(tween)
				tween.tween_property(rect, "color", color, seconds).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
				if bool(step.get("wait", true)):
					await tween.finished
		"direction":
			var node: Node = _resolve(str(step.get("target", "self")))
			if node == null:
				return false
			var value: int = clampi(int(step.get("direction", 0)), 0, 3)
			if node.has_method("set_story_direction"):
				node.call("set_story_direction", value)
			elif _has_property(node, "walk_direction"):
				node.set("walk_direction", value)
			elif _has_property(node, "direction"):
				node.set("direction", value)
			else:
				return false
			if node.has_method("_refresh_sprite"):
				node.call("_refresh_sprite")
		"visibility":
			var node: Node = _resolve(str(step.get("target", "self")))
			if not (node is CanvasItem):
				return false
			(node as CanvasItem).visible = bool(step.get("visible", true))
		"tile_replace":
			var layer: TileMapLayer = _resolve(str(step.get("target", "UpperLayer"))) as TileMapLayer
			if layer == null:
				return false
			var source_id: int = int(step.get("source_id", 0))
			var atlas_list: Array = step.get("atlas_cells", [])
			var match_cells: Array[Vector2i] = []
			for pair: Variant in atlas_list:
				if pair is Array and pair.size() == 2:
					match_cells.append(Vector2i(int(pair[0]), int(pair[1])))
			for cell: Vector2i in layer.get_used_cells():
				if layer.get_cell_source_id(cell) == source_id and match_cells.has(layer.get_cell_atlas_coords(cell)):
					layer.erase_cell(cell)
		"animation":
			var target: Node2D = _resolve(str(step.get("target", "self"))) as Node2D
			var path: String = str(step.get("path", ""))
			if target == null or not ResourceLoader.exists(path):
				return false
			var scene: PackedScene = load(path) as PackedScene
			if scene == null:
				return false
			var effect: Node = scene.instantiate()
			add_child(effect)
			if effect is Node2D:
				(effect as Node2D).global_position = target.global_position
			await _wait(float(step.get("seconds", 0.0)))
		_:
			push_warning("[StoryPlayback] 未知剧情步骤：" + type)
			return false
	return true


func _wait(seconds: float) -> void:
	if seconds <= 0:
		return
	_timer = Timer.new()
	_timer.one_shot = true
	_timer.wait_time = minf(seconds, 300.0)
	add_child(_timer)
	_timer.start()
	await _timer.timeout
	_timer.queue_free()
	_timer = null


func _ensure_tint() -> ColorRect:
	if _tint_layer == null:
		_tint_layer = CanvasLayer.new()
		_tint_layer.layer = 70
		add_child(_tint_layer)
		var rect := ColorRect.new()
		rect.name = "Tint"
		rect.color = Color(1, 1, 1, 0)
		rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
		rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_tint_layer.add_child(rect)
	return _tint_layer.get_node("Tint") as ColorRect


func _stop_music(node: Node) -> void:
	if node == null:
		return
	if (node is AudioStreamPlayer or node is AudioStreamPlayer2D) and str(node.get("bus")) == "Music":
		node.call("stop")
	for child: Node in node.get_children():
		_stop_music(child)


func _map_root() -> Node:
	if is_instance_valid(_context):
		var node: Node = _context
		while node != null:
			if node.has_method("get_map_scene_path"):
				return node
			node = node.get_parent()
	return MAP_QUERY.get_map_root(get_tree())


func _resolve(path: String) -> Node:
	var root: Node = _map_root()
	var node: Node
	if path == "self" or path.is_empty():
		node = _context
	elif path.begins_with("/"):
		return null
	elif root != null:
		node = root.get_node_or_null(NodePath(path))
	if not is_instance_valid(node) or root == null:
		return null
	return node if node == root or root.is_ancestor_of(node) else null


func _has_property(node: Node, property: String) -> bool:
	for info: Dictionary in node.get_property_list():
		if str(info.get("name", "")) == property:
			return true
	return false


func _release_locks() -> void:
	if _freeze:
		_freeze = false
		Global.unfreeze_enemies()
	if _locked:
		_locked = false
		Global.unlock_actions()
		Global.unlock_movement()


func cancel() -> void:
	_active = false
	if is_instance_valid(_timer):
		_timer.stop()
		_timer.timeout.emit()
	if is_instance_valid(_dialogue):
		var current_dialogue: Node = _dialogue
		_dialogue = null
		current_dialogue.call("close")
		if is_instance_valid(current_dialogue):
			current_dialogue.queue_free()
	for tween: Tween in _tweens:
		if tween.is_valid():
			tween.kill()
	_tweens.clear()
	_release_locks()


func _exit_tree() -> void:
	cancel()
