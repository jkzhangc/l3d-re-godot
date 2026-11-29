@tool
extends Node2D

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")

## ── 架构定位 ──
## 系统：导演系统 ｜ 层：玩法（Node2D）
## 联机：仅单机/Host 刷出；拾取交互随具体拾取物节点（weapon_pickup/healing_pickup）
## 职责：随机掉落物：_ready 时从掉落池按权重抽一项，生成对应的地面拾取物后自毁。
## 依赖：DropPoolData、weapon_pickup.tscn、healing_pickup.tscn
##
## 【用法】把 object/random_pickup.tscn 摆进地图（或由 ItemManager 动态生成），
## Inspector 里设 pool（DropPoolData 资源）——生成时即随机决定里面是什么。

const WEAPON_PICKUP_SCENE := preload("res://object/weapon_pickup.tscn")
const WEAPON_PICKUP_SCRIPT := preload("res://script/weapon_pickup.gd")
const ITEM_PICKUP_SCENE := preload("res://object/healing_pickup.tscn")

const FRAME_W: int = 48
const FRAME_H: int = 64
const CHARS_PER_ROW: int = 4
## 行走图文件名特殊前缀（`$` = 单角色表）解析，见 script/vx_walk_sheet.gd
const WALK := preload("res://script/vx_walk_sheet.gd")
const DIRECTIONS: int = 4

@export var pool: DropPoolData:
	set(v):
		pool = v
		## Inspector 里换掉落池即时刷占位预览；仅编辑器（_editor_preview 建预览节点，
		## 运行时不需要也不能建）
		if Engine.is_editor_hint() and is_inside_tree():
			_editor_preview()  ## 掉落池（武器/物品混合，按权重随机）

## 2026-09-13 用户需求：开启后刷出的拾取物需要靠近按住功能键(D)才拾取
## （武器空槽也不再触碰自动拾取）；关闭（默认）保持触碰拾取。透传给刷出的拾取物。
@export var require_function_key: bool = false

@export_group("出现条件")
## 勾选后只在联机会话出现；单机不抽取、不刷物，也不改补给点持久化状态。
## 编辑器始终显示预览，方便摆放。
@export var multiplayer_only: bool = false

@export_group("无限取用")
## 2026-11-26 用户需求（死亡岛第三关事件 60~63）：原作「無限固定武器」架。
## 刷出的拾取物取用后不消失（见 weapon_pickup.infinite）；本节点每次进图重新随机
## 一档武器，不写持久化的 roll / consumed key。
@export var infinite: bool = false

## ★持久化 key（2026-10-12）：地图预摆（owner 非空）时 = 场景路径 + 本节点路径，
## 用于「已拾取不复活」+「重载后内容不变」。动态生成（owner 空）时为空 = 不持久化。
var _source_key: String = ""


func _ready() -> void:
	if Engine.is_editor_hint():
		_editor_preview()
		return
	if multiplayer_only and not _is_online_session():
		hide()
		set_process(false)
		queue_free()
		return
	# 联机 Client 不得本地随机刷掉落物（09-22 实测）：两端各自 roll 的结果不同 →
	# Client 会多出 Host 不认的物件（「莫名多出一个急救喷雾且拿不了」）、同时
	# 缺少 Host 那侧的物件（位置错乱/不同步）。联机掉落物一律由 Host 生成并经
	# NetworkWorld 快照下发。
	if _is_network_client_session():
		hide()
		set_process(false)
		return

	## ★地图预摆补给点：算持久化 key；已消费则不刷出（防重载复活，2026-10-12）。
	## 动态生成（owner 空，如 Director/ItemManager 随机投放）不持久化，保持旧行为。
	## 无限武器架：不参与 consumed / roll 持久化（原作每次进图由「全マップ共通処理」
	## 重新 RND 变量 1401~1404，重载后可以换一档）。
	if owner != null and not infinite:
		var source_map: Node = _placed_source_map()
		if source_map != null:
			_source_key = Global.map_pickup_key(
				source_map.scene_file_path, str(source_map.get_path_to(self)))
		if not _source_key.is_empty() and Global.is_map_pickup_consumed(_source_key):
			print("[随机掉落物] 已消耗，跳过刷出：%s" % _source_key)
			queue_free()
			return

	var picked: Resource = pool.roll() if infinite and pool != null else _roll_deterministic()
	if picked == null:
		if pool != null and not pool.items.is_empty():
			# 池里有空条目（原作野外补给点有概率不刷新）：本点安静地不出物，不记为已消耗，
			# 换图/重载后按同一持久键重新抽。
			print("[随机掉落物] 本点抽到空结果，不刷新：%s" % name)
		else:
			print("[随机掉落物] 掉落池为空或全 0 权重，未生成拾取物")
		queue_free()
		return

	var parent: Node = get_parent()
	var pos := global_position
	var spawned: Node2D = null

	if picked is WeaponData:
		var wd: WeaponData = picked as WeaponData
		var wp: Node2D = WEAPON_PICKUP_SCENE.instantiate()
		# 地面显示参数统一走 WeaponData（2026-09-13：完全按武器数据来）
		WEAPON_PICKUP_SCRIPT.apply_weapon_ground_display(wp, wd)
		wp.set("require_function_key", require_function_key)
		## 无限武器架：拾取物本身也不消失（仅武器支持；物品补给没有此语义）。
		if infinite:
			wp.set("infinite", true)
		spawned = wp
	elif picked is ItemData:
		var ip: Node2D = ITEM_PICKUP_SCENE.instantiate()
		ip.item = picked as ItemData
		ip.set("require_function_key", require_function_key)
		spawned = ip
	else:
		push_warning("[随机掉落物] 掉落池条目类型不支持: %s" % picked.get_class())
		queue_free()
		return

	# 本节点常在父节点构建子节点期间被实例化（如 Director 的生成流程），
	# 直接 add_child 会报 "Parent node is busy setting up children" → 推迟到帧末；
	# global_position 也延迟到入树后再设置（未入树时该属性语义不完整）。
	# 预摆在地图里的 random_pickup（owner 非空）刷出的拾取物继承「预摆」身份，
	# 豁免 GroundItemCap(8)——初始安全屋的补给囤积不属于掉落杂物。
	var is_placed: bool = owner != null
	spawned.set("cap_exempt", is_placed)
	## ★把持久化 key 传给刷出的拾取物：拾取成功时由它回标「本补给点已消耗」。
	if not _source_key.is_empty():
		spawned.set("map_source_key", _source_key)
	parent.add_child.call_deferred(spawned)
	spawned.set_deferred("global_position", pos)
	print("[随机掉落物] 刷出 %s（%s）@ (%d, %d)" % [
		picked.get("item_name") if picked.get("item_name") else picked.resource_name,
		"武器" if picked is WeaponData else "物品",
		int(pos.x), int(pos.y)])
	queue_free()


## 子节点先于地图根ready；新图入树时active_map可能仍为空或指向旧图。
## 先认领包含自己的活动图，尚未挂会话则沿父链寻找真正的地图场景根。
## 不以random_pickup实例自身scene_file_path为地图身份，也不把GameSession路径写进存档。
func _placed_source_map() -> Node:
	var active: Node = MAP_SCENE_QUERY.get_map_root(get_tree())
	if is_instance_valid(active) and active.is_ancestor_of(self) and not active.scene_file_path.is_empty():
		return active
	var candidate: Node = get_parent()
	var outer_scene: Node = null
	while candidate != null and candidate != get_tree().root:
		if candidate.has_method("get_actor_container") and candidate.has_method("get_map_scene_path"):
			return candidate
		if not candidate.scene_file_path.is_empty():
			outer_scene = candidate
		candidate = candidate.get_parent()
	return outer_scene


## 确定性 roll（2026-10-12）：同一补给点若已记录过结果（map_pickup_rolls），复用之 ——
## 否则每次场景重载都会**重新随机**（这次冲锋枪、下次霰弹枪），玩家观感是「内容在变」。
## 新 roll 的结果按 item_id 记进 Global，随存档持久化。
func _roll_deterministic() -> Resource:
	if pool == null:
		return null
	if not _source_key.is_empty():
		var saved_id: String = Global.get_map_pickup_roll(_source_key)
		if not saved_id.is_empty():
			var saved: Resource = _find_pool_item_by_id(saved_id)
			if saved != null:
				return saved
	var picked: Resource = pool.roll()
	if picked != null and not _source_key.is_empty():
		var picked_id: String = str(picked.get("item_id"))
		if not picked_id.is_empty():
			Global.set_map_pickup_roll(_source_key, picked_id)
	return picked


## 在掉落池里按 item_id 找回条目（重载后复现同一补给内容）。
func _find_pool_item_by_id(item_id: String) -> Resource:
	if pool == null or item_id.is_empty():
		return null
	for entry: Resource in pool.items:
		if entry != null and str(entry.get("item_id")) == item_id:
			return entry
	return null


func _is_online_session() -> bool:
	var net: Node = get_node_or_null("/root/Net")
	return net != null and net.has_method("is_online_session") and bool(net.is_online_session())


## 联机 Client 判定（与 director.gd / dev_enemy_spawner.gd 同款：用节点路径而非
## Autoload 标识符，兼容脚本热重载时序）。
func _is_network_client_session() -> bool:
	var net: Node = get_node_or_null("/root/Net")
	return net != null \
		and net.has_method("is_online_session") \
		and net.is_online_session() \
		and not bool(net.get("is_host"))


## 编辑器预览（@tool）：显示掉落池**第一项**的图当作占位参考。
## ⚠ 实际刷出项按权重随机，预览不代表必出；只用来在摆点时确认"这里有个掉落物"。
## PreviewSprite 不设 owner → 不会被打进 .tscn。
func _editor_preview() -> void:
	var sprite: Sprite2D = get_node_or_null("PreviewSprite") as Sprite2D
	if not sprite:
		sprite = Sprite2D.new()
		sprite.name = "PreviewSprite"
		add_child(sprite)
	sprite.position = Vector2.ZERO
	sprite.region_enabled = false
	sprite.texture = null
	if pool == null or pool.items.is_empty():
		return

	var first: Resource = pool.items[0]
	if first is WeaponData:
		var wd := first as WeaponData
		if wd.pickup_texture:
			sprite.texture = wd.pickup_texture
			sprite.region_enabled = true
			sprite.region_rect = _walk_frame_rect(wd.pickup_texture, wd.pickup_char_idx, wd.pickup_direction)
		elif wd.weapon_walk_texture:
			var seq: Array[int] = wd.get_raise_char_sequence()
			var char_idx: int = seq[0] if seq.size() > 0 else 0
			sprite.texture = wd.weapon_walk_texture
			sprite.region_enabled = true
			sprite.region_rect = _walk_frame_rect(wd.weapon_walk_texture, char_idx, 0)
	elif first is ItemData:
		var it := first as ItemData
		if it.pickup_texture:
			sprite.texture = it.pickup_texture
			sprite.region_enabled = true
			sprite.region_rect = _walk_frame_rect(it.pickup_texture, it.pickup_char_idx, it.pickup_direction)
		elif it.icon:
			sprite.texture = it.icon
			sprite.region_enabled = false


## VX Ace 行走图裁帧（与 weapon_pickup/healing_pickup 同一寻址规则）。
## `texture` 参与判据：文件名带 `$` 前缀 = 单角色表（帧尺寸 = 图/3×4），见 vx_walk_sheet.gd。
func _walk_frame_rect(texture: Texture2D, char_idx: int, direction: int) -> Rect2:
	return WALK.region_rect(texture, char_idx, direction, 1)
