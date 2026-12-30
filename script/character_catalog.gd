class_name CharacterCatalog
extends RefCounted

## ── 架构定位 ──
## 系统：角色目录 ｜ 层：数据（枚举器）
## 联机：与联机白名单共用同一份目录
## 职责：角色资源目录：显式 preload 的正式角色列表，供角色选择与联机校验共用，避免目录枚举在部分环境不可用。
## 依赖：preload 角色 .tres；被 character_select_menu 与 Net 使用

## 角色资源目录。
##
## 角色选择和联机白名单必须使用同一份目录：目录枚举在部分运行环境中可能
## 暂时不可用，而显式 preload 的正式角色既能稳定加载，也能被导出流程收集。

const DEFAULT_CHARACTER_PATH := "res://object/character_nobita.tres"
const BIGG_CHARACTER_PATH := "res://object/character_bigg.tres"

## 保持固定顺序：主角在前，随后是已正式接入的可选角色。
## 2026-11-09 新增安雄（`yasuo`，原作说明书 §6「グレネード安雄」）——
## 安全屋台词表里早有 `yasuo` 的全部条目，实装后自动生效，不需要改台词数据。
## 2026-11-17 新增哆啦A梦（`doraemon`，原创角色）：专属空气炮 + 武器锁定，
## 空槽位举拳（全局机制）。
const _CORE_CHARACTER_RESOURCES := [
	preload("res://object/character_nobita.tres"),
	preload("res://object/character_bigg.tres"),
	preload("res://object/character_suneo.tres"),
	preload("res://object/character_shizuka.tres"),
	preload("res://object/character_anyu.tres"),
	preload("res://object/character_doraemon.tres"),
	preload("res://object/character_doraemon_reversal.tres"),
	## 2026-12-30 新增咲夜（`sakuya`，原作说明书 §6「桜井咲夜」）：东方联动角色，
	## 专属固定武器レッドクイーン + デビルブリンガー / イクシード / ウィルス活性化等。
	preload("res://object/character_sakuya.tres"),
]


static func get_available_character_paths() -> Array[String]:
	var paths: Array[String] = []
	for resource: Resource in _CORE_CHARACTER_RESOURCES:
		if resource is CharacterData:
			if not _is_character_visible(resource as CharacterData):
				continue
			_add_path_once(paths, resource.resource_path)
		else:
			push_warning("[角色目录] 正式角色资源不是 CharacterData: %s" % resource.resource_path)

	## 兼容以后新增的 character_*.tres。即使目录枚举失败，上面的正式角色仍可用。
	var dir := DirAccess.open("res://object")
	if dir:
		var discovered_paths: Array[String] = []
		dir.list_dir_begin()
		var file_name := dir.get_next()
		while not file_name.is_empty():
			if file_name.begins_with("character_") and file_name.ends_with(".tres"):
				discovered_paths.append("res://object/" + file_name)
			file_name = dir.get_next()
		dir.list_dir_end()
		discovered_paths.sort()
		for path: String in discovered_paths:
			var discovered: Resource = load(path)
			if discovered is CharacterData and _is_character_visible(discovered as CharacterData):
				_add_path_once(paths, path)
	else:
		push_warning("[角色目录] 无法枚举 res://object；继续使用预置角色清单")
	return paths


static func load_available_characters() -> Array[CharacterData]:
	var characters: Array[CharacterData] = []
	for path: String in get_available_character_paths():
		var resource: Resource = load(path)
		if resource is CharacterData:
			characters.append(resource as CharacterData)
		else:
			push_warning("[角色目录] 跳过无效角色资源: %s" % path)
	return characters


static func _is_character_visible(character: CharacterData) -> bool:
	if not character.unlock_party_id.is_empty() and not Global.play_stats.get("expert_party", []).has(character.unlock_party_id):
		return false
	return not character.debug_only or (OS.is_debug_build() and Global.debug_enabled)


static func _add_path_once(paths: Array[String], path: String) -> void:
	if not path.is_empty() and path not in paths:
		paths.append(path)
