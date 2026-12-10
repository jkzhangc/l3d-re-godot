class_name SaveManager extends RefCounted

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")
const MOD_SAVE_POLICY := preload("res://script/mod/mod_save_policy.gd")
const SAVE_GATE := preload("res://script/save_gate.gd")
const CAMPAIGN_CATALOG := preload("res://script/campaign_catalog.gd")

## ── 架构定位 ──
## 系统：存档系统 ｜ 层：数据（RefCounted）
## 联机：仅单机 / Host 侧使用（存档点节点在联机会话里自移除，见 save_point.gd）
## 职责：多槽位 JSON 存档读写（20 槽），格式 v3（seats + mod_state + campaign_id），兼容 v2/v1。
## 依赖：PlayerState、ItemCodec、ModSavePolicy、SaveGate、CampaignCatalog；
##       被 Global / 存档点菜单 / 标题画面调用

## 存档管理器 — 保存 / 加载游戏数据到 JSON 文件
##
## ★2026-10-03 重写：从「单档」升级为「20 个槽位」。
##   ① 落盘目录 `res://saves/` → **`user://saves/`** —— `res://` 在导出包（尤其安卓 APK）里
##      是**只读**的，写 `res://saves/` 会静默失败（此前 save_game 是死代码才没暴露）。
##   ② 每槽一个文件：`user://saves/slot_%02d.json`（slot_00 ~ slot_19）。
##
## ★2026-12-09 模组存档隔离：槽位路径改由 `ModSavePolicy` 决定 ——
##   原版 `user://saves/`、模组 `user://saves/modded/`；同一槽号互不覆盖。
##   存档 v3 新增 `mod_state`（指纹 + 模组清单 + 单调 gameplay_modded）与 `campaign_id`；
##   读档前一律先过 `SaveGate.check()`，门禁失败不改任何运行时状态。
##
## 存档格式 v2：per-player 状态全部收在 seats 数组里（每项 = PlayerState.to_dict()），
## 顶层只放真正全局的东西（gold / 场景 / 战役 / 难度）。
##
## v1（无 save_version 字段）是旧格式：顶层单值 + 一个残缺的 team 数组。
## 旧格式仍可读入（见 _load_legacy），但只写 v3。

const SAVE_VERSION: int = 3
## 存档槽位数量（用户 2026-10-03 定稿：16 → 能多就 20）。
const SLOT_COUNT: int = MOD_SAVE_POLICY.SLOT_COUNT
## 成就系统入口（「人生只有一次」= 全程不存档通关，判定钩子就在本文件）。
const ACHIEVEMENTS := preload("res://script/achievements.gd")

## 最近一次 save/load 的失败原因（供 UI 显示；成功时清空）。
static var _last_error: Dictionary = {}


# ═══════════════════════════════════════
# 路径 / 查询
# ═══════════════════════════════════════

static func slot_path(idx: int) -> String:
	return MOD_SAVE_POLICY.slot_path(idx)


## 备份路径：每次覆盖写主档前，把**上一份可解析的良好存档**留在这里。
## 主档损坏/截断时 `_read_raw` 回退到它，避免"JSON 一坏 = 进度永久清零"（旧实现静默返回 {}）。
static func bak_path(idx: int) -> String:
	return MOD_SAVE_POLICY.bak_path(idx)


static func has_slot(idx: int) -> bool:
	if idx < 0 or idx >= SLOT_COUNT:
		return false
	return FileAccess.file_exists(slot_path(idx)) or FileAccess.file_exists(bak_path(idx))


## 是否**至少有一个**存档槽有内容（标题画面「继续游戏」的可用性判据）。
static func has_any_save() -> bool:
	return latest_slot() >= 0


## 最近一次保存的槽位号；无档返回 -1（按文件 mtime 取最新）。
static func latest_slot() -> int:
	var best_idx: int = -1
	var best_time: int = -1
	for i: int in range(SLOT_COUNT):
		## 取「主档 / 备份」里较新的 mtime —— 主档损坏只剩备份时也要能被「继续游戏」找到。
		var t: int = -1
		if FileAccess.file_exists(slot_path(i)):
			t = FileAccess.get_modified_time(slot_path(i))
		if FileAccess.file_exists(bak_path(i)):
			t = maxi(t, FileAccess.get_modified_time(bak_path(i)))
		if t < 0:
			continue
		if t >= best_time:
			best_time = t
			best_idx = i
	return best_idx


static func delete_slot(idx: int) -> bool:
	if not has_slot(idx):
		return false
	var ok: bool = true
	if FileAccess.file_exists(slot_path(idx)):
		ok = DirAccess.remove_absolute(slot_path(idx)) == OK and ok
	if FileAccess.file_exists(bak_path(idx)):
		ok = DirAccess.remove_absolute(bak_path(idx)) == OK and ok
	return ok


# ═══════════════════════════════════════
# 保存
# ═══════════════════════════════════════

## 保存当前游戏状态到指定槽位。
## spawn_position（可选）：存档点的全局坐标 —— 旧档 / 兜底落点。
## player_position（可选）：**玩家当时的真实站位**（2026-10-05）—— 读档优先落回这里，
##   避免落回存档点中心被 32×32 实体碰撞卡住。
static func save_to_slot(idx: int, spawn_position: Variant = null, player_position: Variant = null) -> bool:
	_last_error = {}
	idx = clampi(idx, 0, SLOT_COUNT - 1)
	if not MOD_SAVE_POLICY.ensure_dir():
		_last_error = {"code": "save_dir_unavailable", "message": "无法创建存档目录：%s" % MOD_SAVE_POLICY.save_dir()}
		push_error("[存档] %s" % str(_last_error["message"]))
		return false

	var tree: SceneTree = Global.get_tree()
	var map: Node = MAP_SCENE_QUERY.get_map_root(tree) if tree != null else null
	## 业务身份用 MapKey：基础图仍是源场景路径，运行时构建图是 `mod://…`。
	var scene_path: String = MAP_SCENE_QUERY.get_map_key(tree) if map != null else ""

	var seat_dicts: Array = []
	for s: PlayerState in Players.seats:
		seat_dicts.append(s.to_dict())

	var data: Dictionary = {
		"save_version": SAVE_VERSION,
		"slot_index": idx,
		"gold": Global.gold,
		"scene_path": scene_path,
		"seats": seat_dicts,
		"active_seat_index": Players.active_seat_index,
		# 单机喷雾共用池（2026-09-13）；联机时恒 0（各座位自己存）
		"team_spray_count": Players.team_spray_count if Players.using_shared_spray_pool() else 0,
		# ★喷雾池 count 与 item 必须成对存取（同 checkpoint 的教训）：
		#   只存 count → 读档后 count>0 但 item=null → 喷雾用不了且每按一次白扣一支。
		"team_spray_item": _encode_item(Players.team_spray_item) if Players.using_shared_spray_pool() else {},
		"selected_campaign": Global.selected_campaign.resource_path if Global.selected_campaign else "",
		## ★稳定战役身份（2026-12-09）：模组战役没有资源路径，读档改按 campaign_id 解析。
		"campaign_id": _current_campaign_id(),
		## ★存档槽位识别用（2026-11-24）：战役名与关卡短名在**保存当时**落盘。
		## 为什么不只在读列表时从路径反推：地图文件日后改名 / 战役资源被换掉时，
		## 旧档仍能显示玩家当时看到的那一行字（槽位列表的判据是"我当时存的哪一档"）。
		"campaign_name": str(Global.selected_campaign.campaign_name) if Global.selected_campaign else "",
		"map_label": _map_label_for_save(scene_path, map),
		## ★模组状态（2026-12-09）：完整指纹 + 清单；gameplay_modded 为单调标记。
		"mod_state": MOD_SAVE_POLICY.mod_state(),
		"selected_difficulty": Global.selected_difficulty,
		# ★开局附加参数（2026-10-31）：尸潮狂暴 / 强制不加压 / 关闭尸潮 —— 属于本局设置，
		#   必须跟着存档走；读旧档（无此键）回落默认值。
		"horde_modifiers": Global.horde_modifiers_snapshot(),
		"quest_flags": Global.quest_flags.duplicate(),
		# ★地图补给点「本次 roll 结果」（2026-10-12）：保证重载后同一补给点内容不变
		# （防「这次冲锋枪、下次霰弹枪」）。已消耗状态本身走 quest_flags，不在此。
		"map_pickup_rolls": Global.map_pickup_rolls.duplicate(),
		# ★已看过的安全屋台词 key（2026-10-05）：读档后已看过的不再重放。
		"seen_safehouse_dialogues": Global.seen_safehouse_dialogues.duplicate(),
		# ★本局尸潮曲目（2026-10-29）：一局固定一首，必须跟着存档走 ——
		#   否则读档后同一局会换成另一首，玩家听感上像"随机坏了"。
		"horde_music_track": Global.horde_music_track,
		# 槽位列表预览用的轻量数据（避免开菜单时逐槽加载 CharacterData 卡顿）
		"preview": _build_preview(),
		"timestamp": Time.get_datetime_string_from_system(),
	}
	if spawn_position is Vector2:
		data["spawn_position"] = {"x": spawn_position.x, "y": spawn_position.y}
	## ★玩家真实站位（2026-10-05）：读档优先用它，避免落回存档点中心被卡住。
	if player_position is Vector2:
		data["player_position"] = {"x": player_position.x, "y": player_position.y}

	## ── 先备份上一份良好存档（2026-10-08 健壮性）──
	## 仅当现有主档能被解析为 Dictionary 时才转为 .bak —— 避免把一份已损坏的主档
	## 覆盖掉本可用的旧备份。备份失败不阻断保存（尽力而为）。
	_backup_existing_slot(idx)

	var text: String = JSON.stringify(data, "\t")
	var f: FileAccess = FileAccess.open(slot_path(idx), FileAccess.WRITE)
	if f == null:
		push_error("[存档] 无法写入槽位 %d: %s (err=%d)"
			% [idx, slot_path(idx), FileAccess.get_open_error()])
		return false
	f.store_string(text)
	f.close()
	## ── 写入后读回校验（2026-10-08 健壮性）──
	## 磁盘满 / 写入中途异常可能产生截断文件；当场发现即可提示，而不是等玩家下次读档才发现。
	## 校验失败时立即用内存里的 data 重建一次（并保留 .bak 作为最终兜底）。
	var verify: Variant = JSON.parse_string(_read_file_text(slot_path(idx)))
	if not (verify is Dictionary):
		push_error("[存档] 槽位 %d 写入后校验失败（文件可能截断），已保留备份：%s"
			% [idx, bak_path(idx)])
		return false
	print("[存档] 已保存槽位 %d: %s | 座位=%d" % [idx, slot_path(idx), seat_dicts.size()])
	## 成就「人生只有一次」：本次战役只要保存过一次，通关时就不给。
	ACHIEVEMENTS.on_save_used()
	return true


## 稳定战役身份：优先资源自带的 campaign_id；旧资源按目录映射反查。
## 模组战役实例由 `mod_campaign.to_campaign_data()` 写入 campaign_id，resource_path 为空。
static func _current_campaign_id() -> String:
	var cd: CampaignData = Global.selected_campaign
	if cd == null:
		return ""
	if not cd.campaign_id.is_empty():
		return cd.campaign_id
	return CAMPAIGN_CATALOG.campaign_id_for_resource_path(cd.resource_path)


## 槽位列表的"地图"一行：基础图沿用关卡命名约定，运行时构建图取文档显示名。
static func _map_label_for_save(scene_path: String, map: Node) -> String:
	if scene_path.begins_with("mod://"):
		var label: String = ""
		if is_instance_valid(map) and map.has_meta("map_label"):
			label = str(map.get_meta("map_label"))
		if label.is_empty():
			label = scene_path.get_file()
		return label
	return CampaignData.level_label_for_scene(scene_path)


## 最近一次保存/读档的失败原因。
static func last_error() -> Dictionary:
	return _last_error.duplicate(true)


## 把现有主档转存为 .bak（仅在它可解析为 Dictionary 时）。
static func _backup_existing_slot(idx: int) -> void:
	var main_path: String = slot_path(idx)
	if not FileAccess.file_exists(main_path):
		return
	var text: String = _read_file_text(main_path)
	if not (JSON.parse_string(text) is Dictionary):
		return  ## 主档已损坏：不覆盖现有备份（旧备份大概率仍可用）
	var bf: FileAccess = FileAccess.open(bak_path(idx), FileAccess.WRITE)
	if bf == null:
		push_warning("[存档] 槽位 %d 备份写入失败（继续保存主档）: %s" % [idx, FileAccess.get_open_error()])
		return
	bf.store_string(text)
	bf.close()


static func _read_file_text(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f: FileAccess = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var text: String = f.get_as_text()
	f.close()
	return text


## 从当前座位构建「槽位预览」轻量数据（标题/徽章/槽位列表用）。
static func _build_preview() -> Dictionary:
	var members: Array = []
	for s: PlayerState in Players.seats:
		if s == null:
			continue
		var cd: CharacterData = s.character
		members.append({
			"name": cd.character_name if cd else "?",
			"level": cd.level if cd else 1,
			"hp": int(round(s.current_hp)),
			"max_hp": int(round(s.get_max_hp())),
			"character_path": s.character_path,
		})
	var leader: String = ""
	var leader_path: String = ""
	if not members.is_empty():
		leader = str(members[0].get("name", ""))
		leader_path = str(members[0].get("character_path", ""))
	return {
		"leader": leader,
		"leader_path": leader_path,
		"party_size": members.size(),
		"members": members,
	}


static func _encode_item(it: ItemData) -> Dictionary:
	if it == null:
		return {}
	var codec: GDScript = load("res://script/item_codec.gd")
	return codec.to_dict(it)


# ═══════════════════════════════════════
# 读取
# ═══════════════════════════════════════

## 只读槽位摘要（**不改动任何运行时状态**），供槽位列表显示。
## 返回 {} 表示空槽；键：leader / party_size / members / scene_name / map_label /
## campaign_name / timestamp / timestamp_display。
## ★2026-11-24：新增 campaign_name / map_label / timestamp_display —— 槽位列表靠它们
##   区分「这是哪个战役、哪张图、什么时候存的」（用户需求）。
static func slot_info(idx: int) -> Dictionary:
	if not has_slot(idx):
		return {}
	var data: Dictionary = _read_raw(idx)
	if data.is_empty():
		return {}
	var info: Dictionary = (data.get("preview", {}) as Dictionary).duplicate(true)
	info["slot_index"] = idx
	var scene_path: String = str(data.get("scene_path", ""))
	info["scene_name"] = scene_path.get_file().get_basename()
	info["campaign_name"] = _slot_campaign_name(data, scene_path)
	## 新档直接读落盘值；旧档没有该键 → 按场景文件名反推（同一套命名约定）。
	var map_label: String = str(data.get("map_label", ""))
	info["map_label"] = map_label if not map_label.is_empty() \
		else CampaignData.level_label_for_scene(scene_path)
	info["timestamp"] = str(data.get("timestamp", ""))
	info["timestamp_display"] = _format_timestamp(str(info["timestamp"]), idx)
	info["save_version"] = int(data.get("save_version", 1))
	## 模组标记与可读性（2026-12-09）：列表只读，不触发任何恢复动作。
	var state_value: Variant = data.get("mod_state", {})
	var state: Dictionary = state_value if state_value is Dictionary else {}
	info["modded"] = bool(state.get("gameplay_modded", false))
	var gate: Dictionary = SAVE_GATE.check(data)
	info["loadable"] = bool(gate.get("ok", false))
	info["blocked_code"] = str(gate.get("code", ""))
	info["blocked_message"] = str(gate.get("message", ""))
	return info


## 槽位所属战役名：新档存了就用存档里的；旧档按「战役资源 → 文件名前缀」反推。
static func _slot_campaign_name(data: Dictionary, scene_path: String) -> String:
	var saved: String = str(data.get("campaign_name", ""))
	if not saved.is_empty():
		return saved
	var campaign_path: String = str(data.get("selected_campaign", ""))
	if not campaign_path.is_empty() and ResourceLoader.exists(campaign_path):
		var res: Resource = load(campaign_path)
		if res is CampaignData:
			var nm: String = str((res as CampaignData).campaign_name)
			if not nm.is_empty():
				return nm
	return CampaignData.campaign_name_for_scene(scene_path)


## 存档时间 → 「2026-11-24 10:52」（秒级对玩家没有意义，去掉更整齐）。
## 旧档没有 timestamp 键 → 退回**文件修改时间**（同一份档最后一次写入的时刻），
## 至少能让玩家按时间先后区分；两者都拿不到就返回空串。
static func _format_timestamp(raw: String, idx: int) -> String:
	var t: String = raw.strip_edges().replace("T", " ")
	if not t.is_empty():
		return t.substr(0, 16) if t.length() >= 16 else t
	var epoch: int = FileAccess.get_modified_time(slot_path(idx))
	if epoch <= 0:
		epoch = FileAccess.get_modified_time(bak_path(idx))
	if epoch <= 0:
		return ""
	## `get_datetime_string_from_unix_time` 按 UTC 解释 → 补上本机时区偏移才是玩家看到的时间。
	var bias_min: int = int(Time.get_time_zone_from_system().get("bias", 0))
	var dt: Dictionary = Time.get_datetime_dict_from_unix_time(epoch + bias_min * 60)
	return "%04d-%02d-%02d %02d:%02d" % [
		int(dt.get("year", 0)), int(dt.get("month", 0)), int(dt.get("day", 0)),
		int(dt.get("hour", 0)), int(dt.get("minute", 0))]


## 加载槽位并**应用**到运行时（Players / Global）。
## 返回存档数据（含 scene_path / spawn_position）；无档返回 {}。
static func load_slot(idx: int) -> Dictionary:
	_last_error = {}
	if not has_slot(idx):
		_last_error = {"code": "slot_empty", "message": "槽位 %d 为空" % idx}
		print("[存档] 槽位 %d 为空" % idx)
		return {}
	var data: Dictionary = _read_raw(idx)
	if data.is_empty():
		_last_error = {"code": "save_corrupted", "message": "槽位 %d 无法解析（主档与备份均损坏）" % idx}
		return {}
	## ★门禁必须在任何 Players/Global 修改与资源加载之前（2026-12-09）。
	var gate: Dictionary = SAVE_GATE.check(data)
	if not bool(gate.get("ok", false)):
		_last_error = gate
		push_error("[存档] 槽位 %d 门禁拒绝：%s（%s）"
			% [idx, str(gate.get("code", "")), str(gate.get("message", ""))])
		return {}

	var version: int = int(data.get("save_version", 1))
	if version >= 2:
		_load_v2(data)
	else:
		_load_legacy(data)

	# 全局字段（两个版本共用）
	Global.gold = data.get("gold", 0)
	Global.quest_flags.clear()
	var saved_flags: Dictionary = data.get("quest_flags", {})
	if not saved_flags.is_empty():
		for k: Variant in saved_flags:
			Global.quest_flags[str(k)] = bool(saved_flags[k])
	# ★已看过的安全屋台词 key（2026-10-05）：旧档无该键 → 空集 → 台词正常重播一次。
	Global.seen_safehouse_dialogues.clear()
	var saved_seen: Dictionary = data.get("seen_safehouse_dialogues", {})
	if not saved_seen.is_empty():
		for k: Variant in saved_seen:
			Global.seen_safehouse_dialogues[str(k)] = bool(saved_seen[k])
	# ★地图补给点 roll 结果（2026-10-12）：旧档无该键 → 空 → 下次进图重新 roll 并记下。
	Global.map_pickup_rolls.clear()
	var saved_rolls: Dictionary = data.get("map_pickup_rolls", {})
	if not saved_rolls.is_empty():
		for k: Variant in saved_rolls:
			Global.map_pickup_rolls[str(k)] = str(saved_rolls[k])
	# ★本局尸潮曲目（2026-10-29）：新档带着走；**旧档没有这个键 → -1 → 当场补抽一首**，
	# 之后这张档再存就会带上，读档不再变。抽签入口在 Director（它持有随机池）。
	Global.horde_music_track = int(data.get("horde_music_track", -1))
	if Global.horde_music_track < 0:
		var director: Node = Global.get_node_or_null("/root/Director")
		if director != null and director.has_method("roll_new_run_horde_track"):
			director.call("roll_new_run_horde_track")
	## 战役身份（2026-12-09）：v3 用稳定 campaign_id 解析；v2 旧档仍按资源路径。
	## 模组战役没有 resource_path，只有 campaign_id，不能再走 `load(campaign_path)`。
	var campaign_id: String = str(data.get("campaign_id", ""))
	if not campaign_id.is_empty():
		var resolved: Variant = CAMPAIGN_CATALOG.resolve(campaign_id)
		if resolved is CampaignData:
			Global.selected_campaign = resolved as CampaignData
		else:
			push_warning("[存档] 战役 ID 未解析（门禁应已拦截）：%s" % campaign_id)
	else:
		var campaign_path: String = data.get("selected_campaign", "")
		if not campaign_path.is_empty() and ResourceLoader.exists(campaign_path):
			Global.selected_campaign = load(campaign_path) as CampaignData
	Global.selected_difficulty = data.get("selected_difficulty", 0)
	## 附加参数（2026-10-31）：旧档没有该键 → 全部回落默认值（不会被上一次游戏的设置污染）。
	Global.apply_horde_modifiers(data.get("horde_modifiers", {}))

	print("[存档] 已加载槽位 %d: %s (time=%s, v%d)" % [idx, slot_path(idx), data.get("timestamp", "?"), version])
	print("[存档] 恢复完成 | 座位=%d %s" % [Players.seat_count(), Players.get_active_state().describe()])
	## 成就「人生只有一次」：读档同样算"用过存档" —— 读一个中段档再通关不该白送成就。
	ACHIEVEMENTS.on_save_used()
	return data


## 读取并解析槽位存档。主档损坏/截断时自动回退到 `.bak`（2026-10-08 健壮性）。
## 返回 {} 仅当「主档与备份都不可用」。列表对话框里的"空槽"与"损坏"由此区分：
## slot_info/load_slot 拿到 {} 时会报"为空"；若曾写入过备份，这里就一定拿得到内容。
static func _read_raw(idx: int) -> Dictionary:
	## ① 主档
	var main_data: Variant = _try_parse_dict(slot_path(idx))
	if main_data is Dictionary:
		return main_data as Dictionary
	## ② 主档缺失或损坏 → 回退备份
	if FileAccess.file_exists(slot_path(idx)):
		push_warning("[存档] 槽位 %d 主档无法解析，尝试回退备份" % idx)
	var bak_data: Variant = _try_parse_dict(bak_path(idx))
	if bak_data is Dictionary:
		push_warning("[存档] 槽位 %d 已从备份恢复（.bak）" % idx)
		return bak_data as Dictionary
	if FileAccess.file_exists(slot_path(idx)) or FileAccess.file_exists(bak_path(idx)):
		push_error("[存档] 槽位 %d 主档与备份均无法解析，视为空档" % idx)
	return {}


## 解析文件为 Dictionary；不存在 / 打不开 / 非 JSON 对象 / schema 不合法 → null。
static func _try_parse_dict(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	var text: String = _read_file_text(path)
	if text.is_empty():
		return null
	var data: Variant = JSON.parse_string(text)
	if not (data is Dictionary):
		return null
	if not _is_plausible_save(data as Dictionary):
		return null
	return data


## 轻量 schema 校验（2026-10-08）：拒绝"能解析成 JSON 对象但不含任何存档特征的垃圾"，
## 例如被外部工具写坏的 `{}`、`{"foo":1}` —— 否则会被当作有效存档 apply 到运行时，
## 把座位表清空（比读不到更糟）。判据：至少要有 seats（v2）或 team/player_hp（v1）之一。
static func _is_plausible_save(data: Dictionary) -> bool:
	if data.has("seats") and data["seats"] is Array:
		return true
	if data.has("team") and data["team"] is Array:
		return true
	## v1 单角色存档：顶层直接放 player_hp / equipment
	if data.has("player_hp") or data.has("equipment"):
		return true
	return false


static func _load_v2(data: Dictionary) -> void:
	Players.clear_seats()
	for elem: Variant in data.get("seats", []):
		var sd: Dictionary = elem as Dictionary
		if not sd:
			continue
		var st: PlayerState = PlayerState.new()
		st.from_dict(sd)
		Players.add_seat(st)
	if Players.seat_count() > 0:
		Players.seats_authored = true
		Players.active_seat_index = clampi(
			data.get("active_seat_index", 0), 0, Players.seat_count() - 1
		)
	# 喷雾共用池（单机）：v2.1 起有专用字段；旧 v2 存档把各座位持有的喷雾并入池
	var saved_pool: int = int(data.get("team_spray_count", -1))
	if saved_pool >= 0:
		Players.team_spray_count = saved_pool
	elif not Players.is_online_session():
		var migrated: int = 0
		for s: PlayerState in Players.seats:
			if s and s.healing_item_count > 0:
				migrated += s.healing_item_count
			if s:
				s.healing_item = null
				s.healing_item_count = 0
		Players.team_spray_count = migrated
	# ★count 与 item 成对恢复（旧档没有该键 → 回退到默认喷雾资源）
	var spray: Variant = data.get("team_spray_item", {})
	var codec: GDScript = load("res://script/item_codec.gd")
	if spray is Dictionary and not (spray as Dictionary).is_empty():
		var it: ItemData = codec.from_dict(spray)
		if it:
			Players.team_spray_item = it
	elif Players.team_spray_count > 0 and Players.team_spray_item == null:
		var g: Node = Global.get_node_or_null("/root/Global") if Global else null
		if g and g.has_method("_default_spray_item"):
			Players.team_spray_item = g.call("_default_spray_item")


## 读取 v1 旧存档并归一化为座位表
static func _load_legacy(data: Dictionary) -> void:
	Players.clear_seats()

	var team_arr: Array = data.get("team", [])
	if team_arr.is_empty():
		# 旧的「单角色」存档：只有顶层单值
		var st: PlayerState = PlayerState.new()
		_apply_legacy_top_level(st, data)
		Players.add_seat(st)
	else:
		for elem: Variant in team_arr:
			var md: Dictionary = elem as Dictionary
			if not md:
				continue
			Players.add_seat(_seat_from_legacy_member(md))
		# 顶层的 inventory / 治疗品 / 辅助品 是 v1 的 team 数组没存的，
		# 叠加回激活座位（旧 loader 会用 team 里的空值把它们冲掉，这里救回来）
		var active: int = clampi(data.get("current_team_index", 0), 0, Players.seat_count() - 1)
		var st: PlayerState = Players.get_seat(active)
		if st:
			_apply_legacy_consumables(st, data)

	Players.seats_authored = true
	Players.active_seat_index = clampi(
		data.get("current_team_index", 0), 0, maxi(Players.seat_count() - 1, 0)
	)
	print("[存档] v1 旧存档已迁移为 %d 个座位" % Players.seat_count())


static func _seat_from_legacy_member(md: Dictionary) -> PlayerState:
	var st: PlayerState = PlayerState.new()
	var resource_path: String = md.get("resource_path", "")
	if not resource_path.is_empty() and ResourceLoader.exists(resource_path):
		var res: Resource = load(resource_path)
		if res is CharacterData:
			# duplicate()：v1 的 _deserialize_team 少了这一步，导致同角色的多个队员
			# 共享同一实例、并污染资源缓存里的 .tres 母本
			st.character = (res as CharacterData).duplicate() as CharacterData
			st.character_path = resource_path
	st.current_hp = md.get("current_hp", st.get_max_hp())
	## ★经唯一写入口 set_tp（钳到 [0, 上限]）：旧存档里的越界 TP 不再污染 HUD。
	st.set_tp(int(md.get("current_tp", st.get_max_tp())))
	st.facing = md.get("facing", 0)
	st.position = Vector2(md.get("position_x", 0.0), md.get("position_y", 0.0))
	var eq: Dictionary = md.get("equipment", {})
	for slot: String in ["primary", "secondary"]:
		var sd: Dictionary = eq.get(slot, {})
		if not sd.is_empty():
			st.equipment[slot] = ItemCodec.from_dict(sd)
	st.weapon_magazines = md.get("weapon_magazines", {}).duplicate()
	st.active_weapon_slot = md.get("active_weapon_slot", "primary")
	return st


static func _apply_legacy_top_level(st: PlayerState, data: Dictionary) -> void:
	var cd_path: String = "res://object/character_nobita.tres"
	if ResourceLoader.exists(cd_path):
		var res: Resource = load(cd_path)
		if res is CharacterData:
			st.character = (res as CharacterData).duplicate() as CharacterData
			st.character_path = cd_path
	st.current_hp = data.get("player_hp", st.get_max_hp())
	st.set_tp(st.get_max_tp())
	var eq: Dictionary = data.get("equipment", {})
	for slot: String in ["primary", "secondary"]:
		var sd: Dictionary = eq.get(slot, {})
		if not sd.is_empty():
			st.equipment[slot] = ItemCodec.from_dict(sd)
	st.active_weapon_slot = data.get("active_weapon_slot", "primary")
	st.weapon_magazines = data.get("weapon_magazines", {}).duplicate()
	_apply_legacy_consumables(st, data)


static func _apply_legacy_consumables(st: PlayerState, data: Dictionary) -> void:
	var hd: Dictionary = data.get("healing_item", {})
	if not hd.is_empty():
		st.healing_item = ItemCodec.from_dict(hd)
		if st.healing_item_count <= 0:
			st.healing_item_count = 1
	var sd: Dictionary = data.get("support_item", {})
	if not sd.is_empty():
		st.support_item = ItemCodec.from_dict(sd)
	for elem: Variant in data.get("inventory", []):
		var d: Dictionary = elem as Dictionary
		if not d:
			continue
		var it: ItemData = ItemCodec.from_dict(d)
		if it:
			st.inventory.append(it)


## 读档后的落点：优先「玩家真实站位」（2026-10-05），旧档回退「存档点坐标」；都没有返回 null。
static func spawn_position_of(data: Dictionary) -> Variant:
	for key: String in ["player_position", "spawn_position"]:
		var sp: Variant = data.get(key, null)
		if sp is Dictionary:
			var d: Dictionary = sp
			return Vector2(float(d.get("x", 0.0)), float(d.get("y", 0.0)))
	return null


## 获取指定槽位记录的场景路径（用于读档后切图）。空槽返回 ""。
static func get_slot_scene_path(idx: int) -> String:
	return str(_read_raw(idx).get("scene_path", ""))
