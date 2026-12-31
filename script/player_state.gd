class_name PlayerState extends RefCounted

## ── 架构定位 ──
## 系统：玩家状态 ｜ 层：数据（RefCounted）
## 联机：Host 权威；Client 仅持表现副本
## 职责：单个座位的完整玩法数据：HP/TP、双武器槽与弹夹/备弹、消耗品、投掷物、背包，以及序列化/快照接口。
## 依赖：ItemData/WeaponData；被 Players 持有，NetworkWorld 读写

## 单个玩家/队员的完整状态 —— 从 Global 单例迁出的 per-player 数据。
##
## 单人模式：每个队伍座位一份。角色切换 = 换绑 Player 节点指向的 PlayerState，
##           不再逐字段拷贝（旧实现见 global.gd 的 _apply/_save_team_member）。
## 联机模式：每个 peer 一份，按 Host 全量模拟模型只在 Host 侧写入；Client 拿到的是
## Host 序列化快照的表现副本，不能把本地修改直接视为有效库存或伤害结果。
##
## 【数据边界】本类只存“可保存的玩法数据”，不碰场景节点、碰撞和动画。消耗品的实际效果
## （回 HP/TP）由玩家节点/NetworkWorld 在权威确认后施加；use_healing_item() /
## use_support_item() 只负责扣数量并返回被消耗的物品。资源对象来自本地 .tres 设计数据，
## 网络上只传可信的 ID/路径白名单和基础值，不从 Client 接收任意 Resource。

## 角色未配置 initial_weapon 时的统一出生武器。
const DEFAULT_INITIAL_WEAPON := preload("res://object/weapon_pistol.tres")

## 「空槽位 = 空手拳击」的**虚拟武器**（2026-11-17 用户需求）。
## 它不是可拾取道具、永不进入 equipment / 存档 / 背包；只在当前槽位为空时由
## `get_active_weapon()` 派生返回，让举起/放下/攻击/推击全部复用现成的近战链路。
## ⚠ 文件名刻意是 `player_fists.tres`（非 weapon_*）：物品目录生成器按前缀扫描，
##   用 player_ 前缀可避免「拳」被塞进收藏馆/掉落表。
const FISTS_WEAPON := preload("res://object/player_fists.tres")
const FISTS_ITEM_ID := "fists"


## 取虚拟拳套（联机表现层按 id 解析时用；**不要**把它加进武器白名单，
## 否则远端包里的 "fists" 会被当普通武器写进槽位）。
static func get_fists_weapon() -> WeaponData:
	return FISTS_WEAPON


static func is_fists_id(item_id: String) -> bool:
	return item_id == FISTS_ITEM_ID

# ═══════════════════════════════════════
# 角色与生命
# ═══════════════════════════════════════
var character: CharacterData = null
## character 的来源 .tres 路径。必须单独记 —— 座位上的 CharacterData 是 duplicate()
## 出来的独立副本，而 Resource.duplicate() 会清空 resource_path，光靠 character
## 本身存不出路径来。
var character_path: String = ""
var current_hp: float = 200.0
var current_tp: int = 0

# ═══════════════════════════════════════
# 装备与弹药
# ═══════════════════════════════════════
## 装备槽只保存 ItemData/WeaponData 资源引用；序列化时应转换为稳定 item_id，再由本地目录解析。
## primary/secondary = **当前背包**的左起第 1/2 格；两个键名保留是为了不破坏既有存档、
## 联机快照与状态机路由（它们只认这两个键）。
var equipment: Dictionary = {"primary": null, "secondary": null}
## 第二个背包（仅スネ夫：CharacterData.backpack_count >= 2）。
## 切换背包 = 交换 equipment 与 equipment_alt；消耗品/投掷物不随背包切换（随身腰包）。
var equipment_alt: Dictionary = {"primary": null, "secondary": null}
## 0 = 背包 1；1 = 背包 2。
var backpack_index: int = 0
var active_weapon_slot: String = "primary"
var weapon_magazines: Dictionary = {}   ## item_id → 弹夹内余弹
## item_id → 当前耐久（仅 max_durability>0 的近战武器记录；原作"削り"削减用）
var weapon_durability: Dictionary = {}

# ═══════════════════════════════════════
# 消耗品与背包
# ═══════════════════════════════════════
var healing_item: ItemData = null
var healing_item_count: int = 0
var support_item: ItemData = null
var throwable: ThrowableData = null
## 投掷物槽叠数：普通投掷物恒为 1（扔一次清槽）；炸药类可叠（拾取点一次性给 15）。
## throwable 为空时无意义；序列化/copy/联机快照都随槽位走。
var throwable_count: int = 0
## 油桶搬运（2026-11-21）：持有时武器收起、不能开火；随存档/联机快照同步。
var carried_oil_barrel: bool = false
var inventory: Array = []

# ═══════════════════════════════════════
# 场景位姿（角色切换 / 存档用）
# ═══════════════════════════════════════
var facing: int = 0
var position: Vector2 = Vector2.ZERO

# ═══════════════════════════════════════
# 每角色独立的运行时计时（从 player.gd 迁入）
# ═══════════════════════════════════════
var shove_fatigue_count: int = 0        ## 连续推击计数
var shove_cooldown_timer: float = 0.0   ## 推击冷却倒计时（>0=冷却中）
var shove_idle_timer: float = 0.0       ## 自上次推击以来的空闲时间
var tp_regen_timer: float = 0.0         ## TP 自动回复计时
## 咲夜专属运行时（2026-12-30）：イクシード蓄力层数（0~3）与伤害积攒 TP 的余量。
var sakuya_exceed_charges: int = 0
var sakuya_tp_damage_accum: float = 0.0
## 双持武器交替开火相位（0 = 第一把枪，1 = 第二把枪）。每次实际发射后翻转（1→0 循环）。
var alternate_shot_phase: int = 0
## 咲夜「ウィルス活性化」形态切换：true 时两个槽位临时派生为觉醒专属武器
## （secondary=赤姫、primary=閻魔刀，见 CharacterData.awaken_main_weapon / awaken_offhand_weapon）。
## 瞬时状态，不写入存档/联机快照；由 player_sakuya_service 按觉醒状态切换与还原。
var awaken_form_active: bool = false

# ═══════════════════════════════════════
# 座位归属（联机预留；单人下 owner_peer_id 恒为 0）
# ═══════════════════════════════════════
var seat_index: int = 0
var owner_peer_id: int = 0   ## 0 = 本地/无主


func _init() -> void:
	# 显式初始化容器 —— 沿用项目既有防御约定（防 Godot 4 类级默认值跨实例共享）
	equipment = {"primary": null, "secondary": null}
	equipment_alt = {"primary": null, "secondary": null}
	backpack_index = 0
	weapon_magazines = {}
	inventory = []


# ═══════════════════════════════════════
# 初始化
# ═══════════════════════════════════════

## 用一份 CharacterData 初始化本座位。
## 注意：cd 应当已经是 duplicate() 出来的独立副本，否则多个座位会共享同一实例。
## source_path 传 duplicate() 之前那份 .tres 的路径（副本自己的 resource_path 是空的）。
func init_from_character(cd: CharacterData, source_path: String = "") -> void:
	temporary_form = null
	form_seconds_left = 0.0
	character = cd
	if not source_path.is_empty():
		character_path = source_path
	elif cd:
		character_path = cd.resource_path
	if not cd:
		return
	current_hp = float(cd.get_effective_max_hp())
	current_tp = cd.get_effective_max_tp()
	## 第二背包（スネ夫）从背包 1 开始；重开/换角色时清空。
	equipment_alt = {"primary": null, "secondary": null}
	backpack_index = 0
	sakuya_exceed_charges = 0
	sakuya_tp_damage_accum = 0.0
	alternate_shot_phase = 0
	awaken_form_active = false
	## 固定副装备角色（咲夜：initial_weapon 为空 + innate_secondary = レッドクイーン）：
	## 不发放默认手枪，直接以 secondary 槽空置 → get_active_weapon() 派生固定装备出战。
	if cd.initial_weapon == null and cd.innate_secondary != null:
		active_weapon_slot = "secondary"
		return
	# 初始武器：角色资源可配 initial_weapon，未配置时统一给手枪 ——
	# 单机与联机共用本入口，保证每个角色出场都有一把可举起的武器（满弹匣）。
	# 入槽按 WeaponData.weapon_slot 走（现有手枪/小刀都是 secondary 副武器），
	# active 槽跟随初始武器，保证出场即可举枪射击。
	var weapon := cd.initial_weapon if cd.initial_weapon else DEFAULT_INITIAL_WEAPON
	if weapon:
		var slot := weapon.get_slot_key()
		equipment[slot] = weapon
		active_weapon_slot = slot
		## 容量 0 的远程武器（空气炮这类无弹夹武器）不写弹药表 —— 写了只会留下
		## 一条恒为 0 的记录，还会让「空仓姿态」判定误以为打空了。
		if weapon.is_ranged and weapon.magazine_capacity > 0:
			set_magazine_ammo(weapon.item_id, weapon.magazine_capacity)
			# 初始备弹（D2 实测反馈：开局武器备弹全是 0）：initial_reserve_ammo
			# 之前只在「从地面拾取该武器」时发放（weapon_pickup），开局直接装备的
			# 初始武器从未入包 → 换弹无弹可换、HUD 备弹恒 0（单机联机同病）。
			# 与 weapon_pickup 同款 derive 规则把弹药物品补进背包。
			if weapon.magazine_capacity > 0 and weapon.initial_reserve_ammo > 0 \
					and not weapon.ammo_item_id.is_empty():
				var ammo_resource := _load_ammo_item_resource(weapon.ammo_item_id)
				if ammo_resource:
					for _i: int in range(weapon.initial_reserve_ammo):
						inventory.append(ammo_resource)


# ═══════════════════════════════════════
# 查询
# ═══════════════════════════════════════

func is_alive() -> bool:
	return current_hp > 0.0


func get_max_hp() -> float:
	if character:
		return float(character.get_effective_max_hp())
	return 200.0


func get_max_tp() -> int:
	if character:
		return character.get_effective_max_tp()
	return 0


## ── TP 唯一写入口（2026-10-03 全面检查）──
## ★为什么必须收敛到一个入口：TP 原本有 5 处写入（技能消耗 / 覚醒每秒消耗 /
## しゃがみ按住消耗 / 物品回复 / 自动回复），其中 3 处直接 `state.current_tp = ...`
## 且**没有任何统一钳制** —— 任何一处越界（旧存档、上限下调、联机快照往返）
## 都会一路污染 HUD：用户实测的「人物默认 TP 显示 133」（上限只有 100）即属此类。
## 自本函数起，不变量为 `0 <= current_tp <= get_max_tp()`。
func set_tp(value: int) -> void:
	var mx: int = get_max_tp()
	current_tp = clampi(value, 0, mx) if mx > 0 else maxi(value, 0)


## TP 增减（正 = 回复，负 = 消耗）。
func change_tp(delta_tp: int) -> void:
	set_tp(current_tp + delta_tp)


func get_character_name() -> String:
	if character:
		return character.character_name
	return "?"


# ═══════════════════════════════════════
# 武器装备管理（迁自 global.gd:447-490）
# ═══════════════════════════════════════

## 当前举着的武器。**槽位为空 → 返回虚拟拳套**（空手拳击，2026-11-17）。
##
## 【为什么放在这里派生，而不是让各状态自己判空】
## 举起/放下、近战攻击判定、推击、联机攻击表现全部读这一个入口；任何一处改成
## 「空手也能……」都会分叉。派生返回「拳」后，空手与拿指虎走的是同一条链路，
## 动画、伤害、背刺、成就全部零改动。
##
## 【为什么 get_equipped_weapon 不跟着改】装备槽必须保持「空就是空」——
## HUD 空槽图标、拾取落点、存档序列化、联机快照都按真实装备判定。
var temporary_form: CharacterData
var form_seconds_left := 0.0
var _weapon_source: WeaponData
var _weapon_owner: CharacterData
var _enhanced_weapon: WeaponData


func get_combat_weapon(slot: String) -> WeaponData:
	var cd := temporary_form if temporary_form else character
	## 咲夜觉醒形态：两个槽位临时替换为「赤姫（右手主武器）/ 閻魔刀（左手副武器）」。
	if awaken_form_active and cd != null:
		if slot == "secondary" and cd.awaken_main_weapon != null:
			return cd.awaken_main_weapon
		if slot == "primary" and cd.awaken_offhand_weapon != null:
			return cd.awaken_offhand_weapon
	var equipped := get_equipped_weapon(slot)
	if not equipped and slot == "secondary" and cd:
		return cd.innate_secondary
	return equipped


func get_active_weapon() -> WeaponData:
	var wd := get_combat_weapon(active_weapon_slot)
	if wd == null:
		return FISTS_WEAPON
	var owner := temporary_form if temporary_form else character
	if owner and not owner.enhanced_weapon_id.is_empty() and wd.item_id == owner.enhanced_weapon_id:
		if _weapon_owner != owner or _weapon_source != wd:
			_weapon_source = wd
			_weapon_owner = owner
			_enhanced_weapon = wd.duplicate() as WeaponData
			_enhanced_weapon.attack_power = roundi(wd.attack_power * owner.weapon_power_scale)
			_enhanced_weapon.attack_frame_durations = wd.attack_frame_durations.duplicate()
			for i in _enhanced_weapon.attack_frame_durations.size():
				_enhanced_weapon.attack_frame_durations[i] *= owner.weapon_time_scale
		return _enhanced_weapon
	return wd


func get_equipped_weapon(slot: String) -> WeaponData:
	return equipment.get(slot) as WeaponData


## 当前角色是否有第二个背包（スネ夫被动「バックパック」）。
func has_second_backpack() -> bool:
	return character != null and character.backpack_count >= 2


## 切换背包（仅第二背包角色）。返回是否真的切换。
## 交换 equipment / equipment_alt 的**引用**即可 —— 所有既有读取点只认 equipment，
## 不需要改状态机、HUD、联机快照的字段名。
## 切到空背包时 active_weapon_slot 自动落到另一个有武器的格子；两个都空则保持。
func switch_backpack() -> bool:
	if not has_second_backpack():
		return false
	var tmp: Dictionary = equipment
	equipment = equipment_alt
	equipment_alt = tmp
	backpack_index = 1 - backpack_index
	if equipment.get(active_weapon_slot) == null:
		var other: String = "secondary" if active_weapon_slot == "primary" else "primary"
		if equipment.get(other) != null:
			active_weapon_slot = other
	print("[PlayerState] 切换到背包 %d（左1=%s / 左2=%s）" % [
		backpack_index + 1,
		(equipment.get("primary") as WeaponData).item_name if equipment.get("primary") else "空",
		(equipment.get("secondary") as WeaponData).item_name if equipment.get("secondary") else "空"])
	return true


## 该槽位是否是角色「固定装备」占用的槽（咲夜：secondary = 固定レッドクイーン）。
## 固定装备不写进 `equipment`，由 `get_combat_weapon()` 派生；因此拾取/装备时必须
## 把它当成「已占且不可替换」的槽，否则拾起副武器会写进 secondary 槽把レッドクイーン顶掉。
func is_innate_locked_slot(slot: String) -> bool:
	if slot != "secondary":
		return false
	var cd := temporary_form if temporary_form else character
	return cd != null and cd.innate_secondary != null


## 拾取武器时决定放进哪个格子：优先武器数据原本的槽位；被占则找另一个空格；
## 两格都满则替换当前举着的格子。固定装备槽（咲夜 secondary）视为已占且不可替换。
func resolve_weapon_slot(wd: WeaponData) -> String:
	if wd == null:
		return active_weapon_slot
	var preferred: String = wd.get_slot_key()
	if is_innate_locked_slot(preferred):
		preferred = "primary" if preferred == "secondary" else "secondary"
	if equipment.get(preferred) == null and not is_innate_locked_slot(preferred):
		return preferred
	var other: String = "secondary" if preferred == "primary" else "primary"
	if equipment.get(other) == null and not is_innate_locked_slot(other):
		return other
	if not is_innate_locked_slot(active_weapon_slot) and equipment.has(active_weapon_slot):
		return active_weapon_slot
	return preferred if not is_innate_locked_slot(preferred) else other


func equip_weapon_in_slot(wd: WeaponData, slot: String) -> void:
	if not slot in equipment:
		return
	## 固定装备槽不可写入/替换（咲夜：レッドクイーン永远在 secondary 槽派生）。
	if is_innate_locked_slot(slot):
		push_warning("[PlayerState] %s 的 %s 槽是固定装备，拒绝替换为 %s" % [
			get_character_name(), slot, wd.item_name if wd else "<空>"])
		return
	var old: WeaponData = equipment[slot] as WeaponData
	if old:
		inventory.append(old)
		print("[PlayerState] 卸下 %s 槽: %s" % [slot, old.item_name])
	equipment[slot] = wd
	mark_acquired(wd)
	print("[PlayerState] 装备到 %s 槽: %s" % [slot, wd.item_name])


func unequip_slot(slot: String) -> WeaponData:
	var old: WeaponData = equipment.get(slot) as WeaponData
	if old:
		equipment[slot] = null
		## 咲夜：固定副装备还在时，丢/卸掉当前主武器后回到レッドクイーン，而不是空手拳套。
		if slot == active_weapon_slot and is_innate_locked_slot("secondary"):
			active_weapon_slot = "secondary"
	return old


func switch_to_slot(slot: String) -> bool:
	## 觉醒形态下也允许在 primary（第一格·閻魔刀マキシマム）/ secondary（第二格·レッドクイーンW）
	## 之间切换（2026-12-31 用户定稿：数字键只切格，不解除形态；解除只走「放下武器」）。
	if slot == active_weapon_slot:
		return false
	if not equipment.has(slot):
		return false
	## 固定副装备（咲夜：レッドクイーン）不占 equipment，但可以切回该槽举起。
	var wd: WeaponData = get_combat_weapon(slot)
	if not wd:
		return false
	active_weapon_slot = slot
	print("[PlayerState] 切换到 %s 槽: %s" % [slot, wd.item_name])
	return true


func get_active_weapon_state_name() -> String:
	var wd: WeaponData = get_active_weapon()
	if wd and not wd.weapon_state_name.is_empty():
		return wd.weapon_state_name
	return ""


## 双持交替开火：一次实际发射后调用，在 0/1 两把枪之间翻转（1→0 循环）。
func advance_alternate_shot_phase() -> void:
	alternate_shot_phase = 1 - (alternate_shot_phase & 1)


## 复位交替相位（换枪/换角色/装填完成时从第一把枪重新开始）。
func reset_alternate_shot_phase() -> void:
	alternate_shot_phase = 0


# ═══════════════════════════════════════
# 消耗品管理（迁自 global.gd:497-558）
# ═══════════════════════════════════════

## 使用治疗品。返回被消耗的物品（供调用方施加 hp_restore/tp_restore），无则返回 null。
func use_healing_item() -> ItemData:
	if not healing_item or healing_item_count <= 0:
		return null
	var used: ItemData = healing_item
	healing_item_count -= 1
	print("[PlayerState] 使用治疗品: %s 剩余 %d" % [used.item_name, healing_item_count])
	if healing_item_count <= 0:
		healing_item = null
		healing_item_count = 0
	return used


## 治疗品所持上限（原作：基本每人 1 个；スプレー+1 技能 +1）。
func healing_capacity() -> int:
	var cap: int = 1
	if character and character.spray_plus_one:
		cap += 1
	return cap


## 使用辅助品。返回被消耗的物品，无则返回 null。
func use_support_item() -> ItemData:
	if not support_item:
		return null
	var used: ItemData = support_item
	print("[PlayerState] 使用辅助品: %s" % used.item_name)
	support_item = null
	return used


func pickup_consumable(item: ItemData, healing_cap: int = -1) -> bool:
	if not item:
		return false
	match item.item_type:
		ItemData.ItemType.HEALING:
			# 联机：每人上限 3（2026-09-13 用户定稿，cap 由调用方传 Players.spray_per_seat_cap()）；
			# 单机走 Players 共用池，不进本分支的计数。
			var cap: int = healing_cap if healing_cap > 0 else healing_capacity()
			if healing_item_count >= cap:
				print("[PlayerState] 治疗品已达所持上限 %d（%s）" % [cap, "スプレー+1 已计入" if character and character.spray_plus_one else "联机上限"])
				return false
			if healing_item and healing_item.item_id != item.item_id:
				print("[PlayerState] 替换治疗品: %s → %s" % [healing_item.item_name, item.item_name])
				healing_item_count = 0
			healing_item = item
			healing_item_count += 1
			mark_acquired(item)
			print("[PlayerState] 拾取治疗品: %s ×%d" % [item.item_name, healing_item_count])
		ItemData.ItemType.SUPPORT:
			if support_item:
				print("[PlayerState] 替换辅助品: %s → %s" % [support_item.item_name, item.item_name])
			support_item = item
			mark_acquired(item)
			print("[PlayerState] 装备辅助品: %s" % item.item_name)
		ItemData.ItemType.THROWABLE:
			if throwable:
				print("[PlayerState] 替换投掷物: %s → %s" % [throwable.item_name, item.item_name])
			throwable = item as ThrowableData
			throwable_count = 1
			mark_acquired(item)
			print("[PlayerState] 装备投掷物: %s" % item.item_name)
	return true


## 叠加发放投掷物：同类（同一资源）→ 数量累加；异类/空槽 → 替换并设数量。
## 供关键道具拾取点（炸药×15）与联机 Host 授予使用。返回实际入包数量。
func grant_throwable(td: ThrowableData, count: int = 1) -> int:
	if not td or count <= 0:
		return 0
	if throwable == td:
		throwable_count += count
	else:
		if throwable:
			print("[PlayerState] 替换投掷物: %s → %s" % [throwable.item_name, td.item_name])
		throwable = td
		throwable_count = count
	mark_acquired(td)
	print("[PlayerState] 投掷物入包: %s ×%d" % [td.item_name, count])
	return throwable_count


## 消耗一次投掷：数量减一，归零才清槽。返回清槽后是否已空。
func consume_throwable() -> bool:
	if not throwable:
		return true
	throwable_count -= 1
	if throwable_count <= 0:
		throwable = null
		throwable_count = 0
		return true
	return false


# ═══════════════════════════════════════
# 弹药管理（迁自 global.gd:565-599）
# ═══════════════════════════════════════

func get_magazine_ammo(weapon_id: String) -> int:
	return weapon_magazines.get(weapon_id, 0)


func set_magazine_ammo(weapon_id: String, count: int) -> void:
	weapon_magazines[weapon_id] = clampi(count, 0, 999)


## 读取武器当前耐久（无记录 = 满耐久）。
func get_weapon_durability(weapon_id: String, max_durability: float) -> float:
	return float(weapon_durability.get(weapon_id, max_durability))


func set_weapon_durability(weapon_id: String, value: float) -> void:
	weapon_durability[weapon_id] = value


func count_ammo_item(ammo_item_id: String) -> int:
	var total: int = 0
	for item: Resource in inventory:
		var it: ItemData = item as ItemData
		if it and it.item_type == ItemData.ItemType.AMMO and it.item_id == ammo_item_id:
			total += 1
	return total


func consume_ammo_item(ammo_item_id: String, count: int) -> int:
	var consumed: int = 0
	var indices_to_remove: Array[int] = []
	for i: int in range(inventory.size()):
		if consumed >= count:
			break
		var it: ItemData = inventory[i] as ItemData
		if it and it.item_type == ItemData.ItemType.AMMO and it.item_id == ammo_item_id:
			indices_to_remove.append(i)
			consumed += 1
	if consumed < count:
		print("[PlayerState] 弹药不足: 需要 %d, 仅有 %d" % [count, consumed])
		return 0
	indices_to_remove.reverse()
	for idx: int in indices_to_remove:
		inventory.remove_at(idx)
	print("[PlayerState] 消耗弹药: %s ×%d" % [ammo_item_id, consumed])
	return consumed


## 联机（D2 备弹同步）：把某弹药 id 的库存条目数设置为 count（Host 权威快照下发）。
## 幂等：count 相同直接跳过，避免 40Hz 快照反复增删条目。
## prototype 由调用方提供（network_world 按 ammo_item_id derive-load 同一 tres）。
func set_ammo_item_count(ammo_item_id: String, count: int, prototype: ItemData) -> void:
	var current := count_ammo_item(ammo_item_id)
	if current == count:
		return
	if prototype == null:
		return
	# 先清掉现有条目（不打印 consume 日志——这不是消耗，是权威收敛）
	var indices_to_remove: Array[int] = []
	for i: int in range(inventory.size()):
		var it: ItemData = inventory[i] as ItemData
		if it and it.item_type == ItemData.ItemType.AMMO and it.item_id == ammo_item_id:
			indices_to_remove.append(i)
	indices_to_remove.reverse()
	for idx: int in indices_to_remove:
		inventory.remove_at(idx)
	for _i: int in range(maxi(0, count)):
		inventory.append(prototype)


## 弹药 ItemData 资源 derive（与 weapon_pickup / network_world 同规则）：
## item_<id>_ammo.tres 优先，回退 item_<id>.tres。
func _load_ammo_item_resource(ammo_item_id: String) -> ItemData:
	var derived := "res://object/item_%s_ammo.tres" % ammo_item_id.trim_prefix("ammo_")
	if ResourceLoader.exists(derived):
		var resource := load(derived)
		if resource is ItemData:
			return resource as ItemData
	var direct := "res://object/item_%s.tres" % ammo_item_id
	if ResourceLoader.exists(direct):
		var resource := load(direct)
		if resource is ItemData:
			return resource as ItemData
	return null


# ═══════════════════════════════════════
# 背包（迁自 global.gd:431-440）
# ═══════════════════════════════════════

## 收藏馆记账（2026-10-23 用户口径：**拿到就解锁**，与有没有存档/是否保存无关）。
## ⚠ 武器/治疗品/辅助品/投掷物各自进专用槽位，**不经过 add_item** ——
## 旧实现只在 add_item 里记账，所以捡枪、捡喷雾都不会解锁（用户实测复现）。
## 唯一真源仍是 `Global.mark_collected()`：它只记 item_id、跨存档存 config.json。
func mark_acquired(item: Resource) -> void:
	if item == null:
		return
	var item_id: String = str(item.get("item_id"))
	if item_id.is_empty():
		return
	Global.mark_collected(item_id)


func add_item(item: Resource) -> void:
	if not item:
		return
	inventory.append(item)
	## 收藏馆：拿到过就记一笔（跨存档全局，落在 config.json 的 collection_ids）
	mark_acquired(item)
	print("[PlayerState] 获得物品: %s" % str(item.get("item_name")))


func remove_item(idx: int) -> void:
	if idx >= 0 and idx < inventory.size():
		var item: Resource = inventory[idx]
		inventory.remove_at(idx)
		print("[PlayerState] 移除物品: %s" % str(item.get("item_name")))


# ═══════════════════════════════════════
# 克隆（内存 checkpoint 用）
# ═══════════════════════════════════════

## 深拷贝本座位状态。语义对齐旧实现的 team.duplicate(true)：
## 容器（equipment/weapon_magazines/inventory）复制一份，
## 资源引用（character / 各 ItemData）按引用保留 —— 不复制资源实例。
func clone() -> PlayerState:
## 深拷贝本座位状态，用于角色切换、存档快照和联机会话缓存；不复制场景节点。
	var c: PlayerState = PlayerState.new()
	c.character = character
	c.temporary_form = temporary_form
	c.form_seconds_left = form_seconds_left
	c.character_path = character_path
	c.current_hp = current_hp
	c.current_tp = current_tp
	c.equipment = equipment.duplicate()
	c.equipment_alt = equipment_alt.duplicate()
	c.backpack_index = backpack_index
	c.active_weapon_slot = active_weapon_slot
	c.weapon_magazines = weapon_magazines.duplicate()
	c.weapon_durability = weapon_durability.duplicate()
	c.healing_item = healing_item
	c.healing_item_count = healing_item_count
	c.support_item = support_item
	c.throwable = throwable
	c.throwable_count = throwable_count
	c.carried_oil_barrel = carried_oil_barrel
	c.inventory = inventory.duplicate()
	c.facing = facing
	c.position = position
	c.shove_fatigue_count = shove_fatigue_count
	c.shove_cooldown_timer = shove_cooldown_timer
	c.shove_idle_timer = shove_idle_timer
	c.tp_regen_timer = tp_regen_timer
	c.sakuya_exceed_charges = sakuya_exceed_charges
	c.sakuya_tp_damage_accum = sakuya_tp_damage_accum
	c.alternate_shot_phase = alternate_shot_phase
	c.awaken_form_active = awaken_form_active
	c.seat_index = seat_index
	c.owner_peer_id = owner_peer_id
	return c


# ═══════════════════════════════════════
# 磁盘存档序列化
# ═══════════════════════════════════════

## 序列化为可 JSON 化的 Dictionary。物品编解码走 ItemCodec
## （它优先按 resource_path 还原，找不到路径才手动重建 —— 背包里的弹药是
## duplicate() 出来的、没有 resource_path，必须走后者）。
func to_dict() -> Dictionary:
## 将状态转换为纯 Dictionary，供 JSON 存档或可靠网络快照使用；资源会编码为稳定 ID。
	var inv: Array = []
	for item: Resource in inventory:
		var it: ItemData = item as ItemData
		if it:
			inv.append(ItemCodec.to_dict(it))
	var primary: ItemData = equipment.get("primary") as ItemData
	var secondary: ItemData = equipment.get("secondary") as ItemData
	var alt_primary: ItemData = equipment_alt.get("primary") as ItemData
	var alt_secondary: ItemData = equipment_alt.get("secondary") as ItemData
	return {
		"character_path": character_path,
		"current_hp": current_hp,
		"current_tp": current_tp,
		"equipment": {
			"primary": ItemCodec.to_dict(primary) if primary else {},
			"secondary": ItemCodec.to_dict(secondary) if secondary else {},
		},
		## 第二背包（2026-10-29）：旧存档没有这两项 → 默认空包 / 背包 1。
		"equipment_alt": {
			"primary": ItemCodec.to_dict(alt_primary) if alt_primary else {},
			"secondary": ItemCodec.to_dict(alt_secondary) if alt_secondary else {},
		},
		"backpack_index": backpack_index,
		"active_weapon_slot": active_weapon_slot,
		"weapon_magazines": weapon_magazines.duplicate(),
		"weapon_durability": weapon_durability.duplicate(),
		"healing_item": ItemCodec.to_dict(healing_item) if healing_item else {},
		"healing_item_count": healing_item_count,
		"support_item": ItemCodec.to_dict(support_item) if support_item else {},
		"throwable": ItemCodec.to_dict(throwable) if throwable else {},
		"throwable_count": throwable_count,
		"carried_oil_barrel": carried_oil_barrel,
		"inventory": inv,
		"facing": facing,
		"position_x": position.x,
		"position_y": position.y,
		"shove_fatigue_count": shove_fatigue_count,
		"sakuya_exceed_charges": sakuya_exceed_charges,
		"sakuya_tp_damage_accum": sakuya_tp_damage_accum,
		"alternate_shot_phase": alternate_shot_phase,
		"seat_index": seat_index,
		"owner_peer_id": owner_peer_id,
	}


## 从 to_dict() 的产物还原。character 会 duplicate() 一份，
## 保证每个座位独占实例、不污染资源缓存里的 .tres 母本。
func from_dict(d: Dictionary) -> void:
## 用纯数据恢复状态。网络端只能把 Host 已确认的快照用于显示，不能用 Client 上行数据覆写 Host。
	var cpath: String = d.get("character_path", "")
	temporary_form = null
	form_seconds_left = 0.0
	character = null
	character_path = cpath
	if not cpath.is_empty() and ResourceLoader.exists(cpath):
		var res: Resource = load(cpath)
		if res is CharacterData:
			character = (res as CharacterData).duplicate() as CharacterData

	current_hp = d.get("current_hp", get_max_hp())
	## ★经唯一写入口 set_tp：钳到 [0, 上限]（旧存档 / 联机快照里的越界值不再污染 HUD）
	set_tp(int(d.get("current_tp", get_max_tp())))

	var eq: Dictionary = d.get("equipment", {})
	equipment = {"primary": null, "secondary": null}
	for slot: String in ["primary", "secondary"]:
		var sd: Dictionary = eq.get(slot, {})
		if not sd.is_empty():
			equipment[slot] = ItemCodec.from_dict(sd)

	var eq_alt: Dictionary = d.get("equipment_alt", {})
	equipment_alt = {"primary": null, "secondary": null}
	for slot: String in ["primary", "secondary"]:
		var sd: Dictionary = eq_alt.get(slot, {})
		if not sd.is_empty():
			equipment_alt[slot] = ItemCodec.from_dict(sd)
	backpack_index = clampi(int(d.get("backpack_index", 0)), 0, 1)

	active_weapon_slot = d.get("active_weapon_slot", "primary")
	if active_weapon_slot not in equipment:
		active_weapon_slot = "primary"
	# JSON 往返会把整数读成 float，这里强制回 int ——
	# 否则弹夹值会变成 5.0 这种，随存档一路漂下去
	weapon_magazines = {}
	for k: Variant in d.get("weapon_magazines", {}):
		weapon_magazines[k] = int(d["weapon_magazines"][k])
	weapon_durability = {}
	for k: Variant in d.get("weapon_durability", {}):
		weapon_durability[k] = float(d["weapon_durability"][k])

	var hd: Dictionary = d.get("healing_item", {})
	healing_item = ItemCodec.from_dict_or_null(hd)
	healing_item_count = int(d.get("healing_item_count", 0))
	var sud: Dictionary = d.get("support_item", {})
	support_item = ItemCodec.from_dict_or_null(sud)
	var td: Dictionary = d.get("throwable", {})
	throwable = ItemCodec.from_dict_or_null(td) as ThrowableData
	# JSON 往返整数会变 float，强制回 int；旧存档无该字段时按「有槽位即 1 个」兜底
	throwable_count = int(d.get("throwable_count", 1 if throwable else 0))
	carried_oil_barrel = bool(d.get("carried_oil_barrel", false))

	inventory = []
	for elem: Variant in d.get("inventory", []):
		var ed: Dictionary = elem as Dictionary
		if ed:
			var it: ItemData = ItemCodec.from_dict(ed)
			if it:
				inventory.append(it)

	facing = int(d.get("facing", 0))
	position = Vector2(d.get("position_x", 0.0), d.get("position_y", 0.0))
	shove_fatigue_count = int(d.get("shove_fatigue_count", 0))
	sakuya_exceed_charges = int(d.get("sakuya_exceed_charges", 0))
	sakuya_tp_damage_accum = float(d.get("sakuya_tp_damage_accum", 0.0))
	alternate_shot_phase = int(d.get("alternate_shot_phase", 0)) & 1
	seat_index = int(d.get("seat_index", 0))
	owner_peer_id = int(d.get("owner_peer_id", 0))


# ═══════════════════════════════════════
# 调试
# ═══════════════════════════════════════

func describe() -> String:
	var primary: WeaponData = equipment.get("primary") as WeaponData
	var secondary: WeaponData = equipment.get("secondary") as WeaponData
	return "[座位%d %s HP=%.0f/%.0f TP=%d 主武器=%s 副武器=%s 弹夹=%s]" % [
		seat_index,
		get_character_name(),
		current_hp, get_max_hp(),
		current_tp,
		primary.item_name if primary else "无",
		secondary.item_name if secondary else "无",
		str(weapon_magazines),
	]
