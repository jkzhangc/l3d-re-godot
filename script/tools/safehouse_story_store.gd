extends RefCounted

## 安全屋编辑器的数据边界：只写两份带标记的数据块，不实例化/保存地图，不接触 user://。
const DATA_PATH := "res://script/safehouse_dialogue_data.gd"
const BINDINGS_PATH := "res://script/safehouse_dialogue_bindings.gd"
const DATA_BEGIN := "# ==== SAFEHOUSE_DATA_BEGIN ===="
const DATA_END := "# ==== SAFEHOUSE_DATA_END ===="
const BINDINGS_BEGIN := "# ==== SAFEHOUSE_BINDINGS_BEGIN ===="
const BINDINGS_END := "# ==== SAFEHOUSE_BINDINGS_END ===="
const CHARACTERS: Array[String] = ["nobita", "shizuka", "suneo", "bigg", "dekisugi", "sakuya", "kenji", "yasuo", "sena", "sasha"]
const STAGES: Array[String] = ["a", "b", "c"]


static func validate_dialogues(value: Variant) -> String:
	if not value is Dictionary or value.is_empty():
		return "台词表必须是非空字典"
	for key: Variant in value:
		if not key is String or key.strip_edges().is_empty() or key != key.strip_edges():
			return "台词 key 必须是非空且无首尾空格的字符串"
		var entry: Variant = value[key]
		if not entry is Dictionary or entry.is_empty():
			return "%s：必须有批次数据" % key
		var presentation_error: String = validate_npc_presentation(entry.get("npc_presentation", {}), entry.get("npc", {}))
		if not presentation_error.is_empty():
			return "%s：%s" % [key, presentation_error]
		for field: Variant in entry:
			if field == "npc_presentation":
				continue
			if not field in ["a", "b", "c", "npc", "npc_name"]:
				return "%s：未知字段 %s" % [key, field]
			if field == "npc_name":
				if not entry[field] is String:
					return "%s：npc_name 必须是字符串" % key
				continue
			if not entry[field] is Dictionary:
				return "%s/%s：必须是字典" % [key, field]
			for branch: Variant in entry[field]:
				if field == "npc":
					if not branch in STAGES or not entry[field][branch] is Array:
						return "%s：NPC 批次必须是 a/b/c 页数组" % key
					for page: Variant in entry[field][branch]:
						if not _valid_lines(page):
							return "%s：NPC 每页必须是字符串数组" % key
				elif not branch in CHARACTERS or not _valid_lines(entry[field][branch]):
					return "%s/%s：角色 id 或台词数组无效：%s" % [key, field, branch]
		if entry.has("npc") and (not entry.has("npc_name") or str(entry["npc_name"]).strip_edges().is_empty()):
			return "%s：NPC 台词必须填写说话人" % key
	return ""


## NPC 演出仅允许头像与顺序 sound/wait，拒绝错页、非有限数值和任意资源路径。
static func validate_npc_presentation(value: Variant, npc: Variant) -> String:
	if not value is Dictionary or not npc is Dictionary:
		return "NPC 展示元数据与台词必须是字典"
	for stage: Variant in value:
		var pages: Variant = value[stage]
		if not stage in STAGES or not pages is Array or not npc.get(stage) is Array:
			return "NPC 展示批次必须对应已有的 a/b/c 页数组"
		if pages.size() != npc[stage].size():
			return "NPC 展示元数据页数必须与台词页数一致"
		for page: Variant in pages:
			if not page is Dictionary:
				return "NPC 每页展示元数据必须是字典"
			for field: Variant in page:
				if not field in ["portrait", "portrait_index", "portrait_grid_cols", "portrait_grid_rows", "before"]:
					return "未知 NPC 展示字段：%s" % field
			if page.has("portrait") and (not page["portrait"] is String or not _valid_resource_path(page["portrait"], "res://art/", ["png", "webp", "jpg"])):
				return "NPC 头像必须是 art 下的纹理资源路径"
			for field: String in ["portrait_index", "portrait_grid_cols", "portrait_grid_rows"]:
				if page.has(field) and (not _finite_number(page[field]) or float(page[field]) != floor(float(page[field]))):
					return "NPC 头像格号与行列必须是整数"
			var cols: int = int(page.get("portrait_grid_cols", 4))
			var rows: int = int(page.get("portrait_grid_rows", 4))
			var index: int = int(page.get("portrait_index", 0))
			if cols < 1 or cols > 32 or rows < 1 or rows > 32 or index < 0 or index >= cols * rows:
				return "NPC 头像格号越界或网格无效"
			var steps: Variant = page.get("before", [])
			if not steps is Array:
				return "NPC 页前演出必须是数组"
			for step: Variant in steps:
				if not step is Dictionary or not step.get("type") in ["sound", "wait"]:
					return "NPC 页前演出仅支持 sound/wait"
				if step["type"] == "wait":
					if step.size() != 2 or not _finite_number(step.get("seconds")) or float(step["seconds"]) < 0.0 or float(step["seconds"]) > 60.0:
						return "NPC 等待秒数必须是 0 到 60 的有限数值"
				else:
					for field: Variant in step:
						if not field in ["type", "path", "volume_db", "pitch", "pan"]:
							return "未知 NPC 音效字段：%s" % field
					if not step.get("path") is String or not _valid_resource_path(step["path"], "res://sound/", ["ogg", "wav", "mp3"]):
						return "NPC 音效必须是 sound 下的音频资源路径"
					for field: String in ["volume_db", "pitch", "pan"]:
						if step.has(field) and not _finite_number(step[field]):
							return "NPC 音效参数必须是有限数值"
					if float(step.get("pitch", 1.0)) < 0.1 or float(step.get("pitch", 1.0)) > 4.0 or float(step.get("volume_db", 0.0)) < -80.0 or float(step.get("volume_db", 0.0)) > 24.0:
						return "NPC 音量或音高超出有效范围"
					if float(step.get("pan", 0.5)) != 0.5:
						return "NPC 本地音效目前只支持原作居中声像 0.5"
	return ""


static func _finite_number(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value))


static func _valid_resource_path(path: String, prefix: String, extensions: Array) -> bool:
	return path.begins_with(prefix) and path == path.simplify_path() and not path.contains("\\") and path.get_extension().to_lower() in extensions and ResourceLoader.exists(path)


static func _valid_lines(value: Variant) -> bool:
	if not value is Array:
		return false
	for line: Variant in value:
		if not line is String:
			return false
	return true


static func validate_bindings(value: Variant, dialogues: Dictionary, check_files: bool = true) -> String:
	if not value is Dictionary:
		return "地图绑定必须是字典"
	for path: Variant in value:
		if not path is String or not path.begins_with("res://scene/") or not path.ends_with(".tscn"):
			return "地图路径必须是 res://scene/ 下的 .tscn"
		if path.contains("\\") or path != path.simplify_path() or path != path.strip_edges():
			return "地图路径必须使用规范路径，不能包含回退或反斜线：%s" % path
		if check_files and not ResourceLoader.exists(path, "PackedScene"):
			return "地图不存在：%s" % path
		var key: Variant = value[path]
		if not key is String or (not key.is_empty() and not dialogues.has(key)):
			return "地图绑定引用了不存在的台词：%s" % path
	return ""


static func read_text(path: String) -> String:
	return FileAccess.get_file_as_string(path)


static func read_constant(path: String, constant_name: String) -> Dictionary:
	var source: Script = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE) as Script
	if source == null:
		return {}
	var value: Variant = source.get_script_constant_map().get(constant_name)
	return value.duplicate(true) if value is Dictionary else {}


## 先对完整数据和数据块唯一性校验，成功才返回候选文本；不会执行用户输入。
static func build_source(source: String, begin: String, end: String, name_value: String, value: Dictionary) -> String:
	var start: int = source.find(begin)
	var stop: int = source.find(end)
	if start < 0 or stop <= start or source.count(begin) != 1 or source.count(end) != 1:
		return ""
	var candidate: String = source.substr(0, start + begin.length()) + "\nconst " + name_value + ": Dictionary = " + JSON.stringify(value, "\t", false) + "\n" + source.substr(stop)
	var script := GDScript.new()
	script.source_code = candidate
	if script.reload() != OK:
		return ""
	var parsed: Variant = script.get_script_constant_map().get(name_value)
	# JSON编辑框把整数解析成float，GDScript字面量可能重新变回int；按规范JSON比较，
	# 不因数值类型转换误拒绝保存，字符串/页序/全部字段仍逐项覆盖。
	if not parsed is Dictionary or JSON.stringify(parsed, "", true) != JSON.stringify(value, "", true):
		return ""
	return candidate


## 乐观并发校验 + 同目录临时文件 + 原子替换。失败不覆盖外部作者新改动。
static func save_table(path: String, expected: String, value: Dictionary, dialogues: Dictionary) -> String:
	if path != DATA_PATH and path != BINDINGS_PATH:
		return "拒绝写入非安全屋数据文件"
	var error: String = validate_dialogues(value) if path == DATA_PATH else validate_bindings(value, dialogues)
	if not error.is_empty():
		return error
	if path == DATA_PATH:
		var existing: Dictionary = read_constant(BINDINGS_PATH, "MAP_BINDINGS")
		error = validate_bindings(existing, value)
		if not error.is_empty():
			return error
	if expected.is_empty() or read_text(path) != expected:
		return "磁盘文件已被外部修改，请重新加载后再编辑（未覆盖）"
	var is_data: bool = path == DATA_PATH
	var candidate: String = build_source(expected, DATA_BEGIN if is_data else BINDINGS_BEGIN,
		DATA_END if is_data else BINDINGS_END, "DIALOGUES" if is_data else "MAP_BINDINGS", value)
	if candidate.is_empty():
		return "数据标记缺失、重复或生成脚本校验失败，拒绝写入"
	var temporary: String = path + ".safehouse-tmp"
	if FileAccess.file_exists(temporary):
		return "临时文件已存在，拒绝覆盖：%s" % temporary
	var file: FileAccess = FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		return "无法写入临时数据文件"
	file.store_string(candidate)
	file.flush()
	var write_error: Error = file.get_error()
	file.close()
	if write_error != OK or read_text(temporary) != candidate or read_text(path) != expected:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(temporary))
		return "写入校验失败或原文件已变更；原文件保留"
	var result: Error = DirAccess.rename_absolute(ProjectSettings.globalize_path(temporary), ProjectSettings.globalize_path(path))
	if result != OK:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(temporary))
		return "替换失败，原文件保留（错误 %d）" % result
	return ""
