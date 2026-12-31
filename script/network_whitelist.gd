extends RefCounted

## ── 架构定位 ──
## 系统：联机资源白名单 ｜ 层：网络（纯数据 + 纯查询，无状态、无副作用）
## 联机：Host/Client 两端共用；**唯一的资源合法性来源**
## 职责：集中定义联机可用的武器 / 投掷物 / 特感 / 僵尸变体 / 治疗品白名单，
##       并提供按 id 查表的静态方法。
## 依赖：无（只依赖项目内 .tres 资源；不引用 Net / Players / Global）
##
## 【为什么从 network_world.gd 抽出（2026-10-08）】原文件 5313 行里，本块约 175 行
## 是**唯一「纯数据 + 零副作用」**的部分：5 张常量表 + 25 个单资源常量 + 5 个按 id
## 查表方法。抽出后 network_world.gd 保留**同名常量转发别名 + 同名方法转发**，
## 因此 net_regression_harness.gd 子类对这些常量的直接引用零改动。
##
## 【铁律（原文件注释原样保留）】联机武器/投掷物/特感/变体**必须从本表的固定白名单
## 解析，绝不根据客户端输入动态 `load()` 资源**。客户端 RPC 只传 id，资源只从本表取。
##
## 【为什么是 RefCounted 而非静态类】Godot GDScript 无真正的静态字段；本表的所有
## 成员都是 `const`，`RefCounted` 只作命名空间用（配合 network_world.gd 的 preload 常量）。
## 实际全部查询走 `static func` / `const`，无需实例化。


# ═══════════════════════════════════════
# 治疗品白名单
# ═══════════════════════════════════════

## 治疗品白名单（D2 实测修复）：喷雾/药品此前不在联机同步范围——动态刷出的治疗品
## Client 看不见、预摆的 Client 本地私拿（Host 权威域无感知）→ 倒地时无喷雾可用。
## ⚠ 2026-10-24：`object/item_pills.tres` 已按用户要求删除（原作说明书里没有该物品），
## 这里仍在 preload 它 → `network_world.gd` 整份编译失败（preload 不存在的资源是硬错误）。
## 删除「药品」条目；治疗品同步覆盖现有喷雾与救急箱。
const NETWORK_SPRAY: ItemData = preload("res://object/item_first_aid_spray.tres")
const NETWORK_AID_BOX: ItemData = preload("res://object/item_aid_box.tres")
const NETWORK_HEALINGS: Dictionary = {
	"first_aid_spray": NETWORK_SPRAY,
	"aid_box_01": NETWORK_AID_BOX,
}

## 辅助品白名单（2026-11-02）：辅助品此前**完全不在联机同步范围** ——
## Host 拾取后只写自己的权威 PlayerState，Client 的 support_item 恒 null →
## HUD 不显示「辅助品」提示、按 4 也发不出请求。现在随玩家快照尾字段下发 id，
## Client 只从本表解析资源（联机铁律：远端包只带 id，绝不 load 任意路径）。
const NETWORK_PAINKILLER: ItemData = preload("res://object/item_painkiller.tres")
const NETWORK_ADRENALINE: ItemData = preload("res://object/item_adrenaline.tres")
const NETWORK_GREENHERBS: ItemData = preload("res://object/item_greenherbs.tres")
const NETWORK_MINERALWATER: ItemData = preload("res://object/item_mineralwater.tres")
const NETWORK_SUPPORTS: Dictionary = {
	"painkiller_01": NETWORK_PAINKILLER,
	"adrenaline_01": NETWORK_ADRENALINE,
	"greenherbs_01": NETWORK_GREENHERBS,
	"mineralwater_01": NETWORK_MINERALWATER,
}

## 关键道具白名单（2026-11-28）：剧情关键道具接进 NetworkWorld 拾取事务。
## 远端包只带 item_id，Client 从本表解析资源（联机铁律：不 load 任意路径）。
const NETWORK_DORAYAKI: ItemData = preload("res://object/item_dorayaki.tres")
const NETWORK_KEY_ITEMS: Dictionary = {
	"dorayaki": NETWORK_DORAYAKI,
}


## 按 item_id 取关键道具；不在白名单返回 null。
static func key_item_by_id(item_id: String) -> ItemData:
	return NETWORK_KEY_ITEMS.get(item_id) as ItemData


# ═══════════════════════════════════════
# 武器白名单
# ═══════════════════════════════════════

const NETWORK_PISTOL: WeaponData = preload("res://object/weapon_pistol.tres")
const NETWORK_KNIFE: WeaponData = preload("res://object/weapon_knife.tres")
const NETWORK_RIFLE: WeaponData = preload("res://object/weapon_rifle.tres")
const NETWORK_SMG: WeaponData = preload("res://object/weapon_smg.tres")
const NETWORK_SHOTGUN: WeaponData = preload("res://object/weapon_shotgun.tres")
const NETWORK_SNIPER: WeaponData = preload("res://object/weapon_sniper.tres")
const NETWORK_MAGNUM: WeaponData = preload("res://object/weapon_magnum.tres")
## 消火器（死亡岛专属，2026-11-25）：联机端也要能按 id 解析，否则客户端看不见。
const NETWORK_EXTINGUISHER: WeaponData = preload("res://object/weapon_fire_extinguisher.tres")
const NETWORK_LAUNCHER: WeaponData = preload("res://object/weapon_grenade_launcher.tres")
const NETWORK_ROCKET: WeaponData = preload("res://object/weapon_rocket_launcher.tres")
## 便携式地对空导弹（锁定打击）：Client 需要它来解析准星/爆炸表现与弹丸索引。
const NETWORK_ROCKET_03: WeaponData = preload("res://object/weapon_rocket_03.tres")
const NETWORK_BOWGUN: WeaponData = preload("res://object/weapon_bowgun.tres")
const NETWORK_LAUNCHER_ACID: WeaponData = preload("res://object/weapon_launcher_acid.tres")
const NETWORK_LAUNCHER_ICE: WeaponData = preload("res://object/weapon_launcher_ice.tres")
const NETWORK_LAUNCHER_THUNDER: WeaponData = preload("res://object/weapon_launcher_thunder.tres")
const NETWORK_CLEAVER: WeaponData = preload("res://object/weapon_reversal_cleaver.tres")
const NETWORK_FRYSPAN: WeaponData = preload("res://object/weapon_frypan.tres")
const NETWORK_BAT: WeaponData = preload("res://object/weapon_metal_bat.tres")
const NETWORK_AT_RIFLE: WeaponData = preload("res://object/weapon_at_rifle_01.tres")
const NETWORK_LAUNCHER_02: WeaponData = preload("res://object/weapon_launcher_02.tres")
const NETWORK_MAGNUM_02: WeaponData = preload("res://object/weapon_magnum_02.tres")
const NETWORK_MAGNUM_03: WeaponData = preload("res://object/weapon_magnum_03.tres")
const NETWORK_MG: WeaponData = preload("res://object/weapon_mg_01.tres")
const NETWORK_PISTOL_02: WeaponData = preload("res://object/weapon_pistol_02.tres")
const NETWORK_PISTOL_03: WeaponData = preload("res://object/weapon_pistol_03.tres")
const NETWORK_PISTOL_04: WeaponData = preload("res://object/weapon_pistol_04.tres")
const NETWORK_RIFLE_02: WeaponData = preload("res://object/weapon_rifle_02.tres")
const NETWORK_RIFLE_03: WeaponData = preload("res://object/weapon_rifle_03.tres")
const NETWORK_ROCKET_02: WeaponData = preload("res://object/weapon_rocket_02.tres")
const NETWORK_SHOTGUN_02: WeaponData = preload("res://object/weapon_shotgun_02.tres")
const NETWORK_SHOTGUN_03: WeaponData = preload("res://object/weapon_shotgun_03.tres")
const NETWORK_SMG_02: WeaponData = preload("res://object/weapon_smg_02.tres")
const NETWORK_SMG_03: WeaponData = preload("res://object/weapon_smg_03.tres")
const NETWORK_SNIPER_02: WeaponData = preload("res://object/weapon_sniper_02.tres")
const NETWORK_SNIPER_03: WeaponData = preload("res://object/weapon_sniper_03.tres")
const NETWORK_COMBAT_KNIFE: WeaponData = preload("res://object/weapon_combat_knife.tres")
const NETWORK_FIRE_AXE: WeaponData = preload("res://object/weapon_fire_axe.tres")
const NETWORK_KNUCKLES: WeaponData = preload("res://object/weapon_knuckles.tres")
const NETWORK_PIPE: WeaponData = preload("res://object/weapon_pipe.tres")
const NETWORK_SHOVEL: WeaponData = preload("res://object/weapon_shovel.tres")
const NETWORK_SLEDGEHAMMER: WeaponData = preload("res://object/weapon_sledgehammer.tres")
const NETWORK_UCHIGATANA: WeaponData = preload("res://object/weapon_uchigatana.tres")
## 哆啦A梦的专属武器（2026-11-17）：无弹夹 + 爆炸弹，Client 需要按 id 解析
## 攻击/爆炸表现与子弹参数。⚠ 空手拳击的「拳」**故意不在本表** ——
## 它不是可装备道具，而是「槽位为空」的派生结果，见 PlayerState.FISTS_WEAPON。
const NETWORK_AIR_CANNON: WeaponData = preload("res://object/weapon_air_cannon.tres")
## 咲夜的专属固定装备（2026-12-30）：Drop / 表现需要按 id 解析；同样不在任何掉落池。
const NETWORK_RED_QUEEN: WeaponData = preload("res://object/weapon_red_queen.tres")
## 咲夜「ウィルス活性化」形态切换后的两个专属武器（赤姫 / 閻魔刀）：不进掉落池，仅作 id 解析。
const NETWORK_RED_PRINCESS: WeaponData = preload("res://object/weapon_red_princess.tres")
const NETWORK_ENMA_BLADE: WeaponData = preload("res://object/weapon_enma_blade.tres")

## 联机武器必须从 Host 固定白名单解析，绝不根据客户端输入动态 load() 资源。
const NETWORK_WEAPONS: Dictionary = {
	"pistol_01": NETWORK_PISTOL,
	"knife_01": NETWORK_KNIFE,
	"rifle_01": NETWORK_RIFLE,
	"smg_01": NETWORK_SMG,
	"shotgun_01": NETWORK_SHOTGUN,
	"sniper_01": NETWORK_SNIPER,
	"magnum_01": NETWORK_MAGNUM,
	"extinguisher_01": NETWORK_EXTINGUISHER,
	"launcher_01": NETWORK_LAUNCHER,
	"rocket_01": NETWORK_ROCKET,
	"rocket_03": NETWORK_ROCKET_03,
	"bowgun_01": NETWORK_BOWGUN,
	"launcher_acid_01": NETWORK_LAUNCHER_ACID,
	"launcher_ice_01": NETWORK_LAUNCHER_ICE,
	"launcher_thunder_01": NETWORK_LAUNCHER_THUNDER,
	"frypan_01": NETWORK_FRYSPAN,
	"reversal_cleaver": NETWORK_CLEAVER,
	"bat_01": NETWORK_BAT,
	"at_rifle_01": NETWORK_AT_RIFLE,
	"launcher_02": NETWORK_LAUNCHER_02,
	"magnum_02": NETWORK_MAGNUM_02,
	"magnum_03": NETWORK_MAGNUM_03,
	"mg_01": NETWORK_MG,
	"pistol_02": NETWORK_PISTOL_02,
	"pistol_03": NETWORK_PISTOL_03,
	"pistol_04": NETWORK_PISTOL_04,
	"rifle_02": NETWORK_RIFLE_02,
	"rifle_03": NETWORK_RIFLE_03,
	"rocket_02": NETWORK_ROCKET_02,
	"shotgun_02": NETWORK_SHOTGUN_02,
	"shotgun_03": NETWORK_SHOTGUN_03,
	"smg_02": NETWORK_SMG_02,
	"smg_03": NETWORK_SMG_03,
	"sniper_02": NETWORK_SNIPER_02,
	"sniper_03": NETWORK_SNIPER_03,
	"combat_knife": NETWORK_COMBAT_KNIFE,
	"fire_axe": NETWORK_FIRE_AXE,
	"knuckles": NETWORK_KNUCKLES,
	"pipe": NETWORK_PIPE,
	"shovel": NETWORK_SHOVEL,
	"sledgehammer": NETWORK_SLEDGEHAMMER,
	"uchigatana": NETWORK_UCHIGATANA,
	"air_cannon": NETWORK_AIR_CANNON,
	"red_queen": NETWORK_RED_QUEEN,
	"red_princess": NETWORK_RED_PRINCESS,
	"enma_blade": NETWORK_ENMA_BLADE,
}


# ═══════════════════════════════════════
# 投掷物白名单
# ═══════════════════════════════════════

const NETWORK_GRENADE: ThrowableData = preload("res://object/item_grenade.tres")
const NETWORK_MOLOTOV: ThrowableData = preload("res://object/item_molotov.tres")
const NETWORK_FLASH: ThrowableData = preload("res://object/throwable_flash.tres")
const NETWORK_ACID_BOTTLE: ThrowableData = preload("res://object/item_acid_bottle.tres")
const NETWORK_BOLT_GRENADE: ThrowableData = preload("res://object/item_bolt_grenade.tres")
const NETWORK_DYNAMITE: ThrowableData = preload("res://object/throwable_dynamite.tres")
const NETWORK_NITROGEN: ThrowableData = preload("res://object/item_nitrogen.tres")
const NETWORK_THROWING_KNIFE: ThrowableData = preload("res://object/item_throwing_knife.tres")

## 投掷物同样必须由 Host 的固定白名单解析；客户端 RPC 绝不能指定资源或伤害。
const NETWORK_THROWABLES: Dictionary = {
	"grenade_01": NETWORK_GRENADE,
	"molotov_01": NETWORK_MOLOTOV,
	"flash_01": NETWORK_FLASH,
	"acid_bottle_01": NETWORK_ACID_BOTTLE,
	"bolt_grenade_01": NETWORK_BOLT_GRENADE,
	"dynamite_01": NETWORK_DYNAMITE,
	"nitrogen_01": NETWORK_NITROGEN,
	"throwing_knife_01": NETWORK_THROWING_KNIFE,
}


# ═══════════════════════════════════════
# 特感白名单
# ═══════════════════════════════════════

## 特感（SpecialEnemyData）白名单：键 = tres 的 id 字段（StringName 转字符串）。
## Host 在 spawn_special_enemy 注入 enemy.special_data 后，spawn 快照携带
## special_id 下发；Client 命中白名单才在本地重建表现节点（外观/帧表/受击盒）。
## 与武器/投掷物同铁律：Client RPC 永远只传 id，资源只从本表解析。
const NETWORK_SPECIAL_GREEN: SpecialEnemyData = preload("res://tres/specials/グリーンソルジャー.tres")
const NETWORK_SPECIAL_TYRANT: SpecialEnemyData = preload("res://tres/specials/タイラントT002.tres")
const NETWORK_SPECIAL_HUNTER: SpecialEnemyData = preload("res://tres/specials/ハンター.tres")
const NETWORK_SPECIAL_HUNTER_BETA: SpecialEnemyData = preload("res://tres/specials/ハンターβ.tres")
const NETWORK_SPECIAL_HUNTER_GAMMA: SpecialEnemyData = preload("res://tres/specials/ハンターγ.tres")
const NETWORK_SPECIAL_WITCH: SpecialEnemyData = preload("res://tres/specials/ブレアウィッチ.tres")
const NETWORK_SPECIALDEMOS: SpecialEnemyData = preload("res://tres/specials/ブレインディモス.tres")
## 2026-10-19 补齐原作缺失的 4 只（ネメシス/バイオゲラス/ブラックタイガー/ティンダロス）。
const NETWORK_SPECIAL_NEMESIS: SpecialEnemyData = preload("res://tres/specials/ネメシス.tres")
const NETWORK_SPECIAL_BIOGERAS: SpecialEnemyData = preload("res://tres/specials/バイオゲラス.tres")
const NETWORK_SPECIAL_BLACK_TIGER: SpecialEnemyData = preload("res://tres/specials/ブラックタイガー.tres")
const NETWORK_SPECIAL_TINDALOS: SpecialEnemyData = preload("res://tres/specials/ティンダロス.tres")
const NETWORK_SPECIALS: Dictionary = {
	"green_soldier": NETWORK_SPECIAL_GREEN,
	"tyrant_t002": NETWORK_SPECIAL_TYRANT,
	"hunter": NETWORK_SPECIAL_HUNTER,
	"hunter_beta": NETWORK_SPECIAL_HUNTER_BETA,
	"hunter_gamma": NETWORK_SPECIAL_HUNTER_GAMMA,
	"blare_witch": NETWORK_SPECIAL_WITCH,
	"brain_demos": NETWORK_SPECIALDEMOS,
	"nemesis": NETWORK_SPECIAL_NEMESIS,
	"biogeras": NETWORK_SPECIAL_BIOGERAS,
	"black_tiger": NETWORK_SPECIAL_BLACK_TIGER,
	"tindalos": NETWORK_SPECIAL_TINDALOS,
}


# ═══════════════════════════════════════
# 僵尸变体白名单
# ═══════════════════════════════════════

## 僵尸变体白名单（A5）：键 = tres 的 id 字段。Host 在 spawn_enemy 按 zombie_pool
## 选种后登记 enemy.variant_data，spawn 快照携带 variant_id；Client 命中白名单
## 才在本地重建差异化行走图。狂暴换皮不走本表 —— 随快照 element_state bit3 实时同步。
const NETWORK_VARIANT_MALE: ZombieVariant = preload("res://tres/zombies/男性ゾンビ.tres")
const NETWORK_VARIANT_FEMALE: ZombieVariant = preload("res://tres/zombies/女性ゾンビ.tres")
const NETWORK_VARIANT_STUDENT: ZombieVariant = preload("res://tres/zombies/学生ゾンビ.tres")
const NETWORK_VARIANT_CHUNEN: ZombieVariant = preload("res://tres/zombies/中年ゾンビ.tres")
const NETWORK_VARIANT_SHIKAN: ZombieVariant = preload("res://tres/zombies/士官ゾンビ.tres")
const NETWORK_VARIANT_JOSHI: ZombieVariant = preload("res://tres/zombies/女子学生ゾンビ.tres")
const NETWORK_VARIANT_JIKKENTAI: ZombieVariant = preload("res://tres/zombies/実験体ゾンビ.tres")
const NETWORK_VARIANT_KENKYUIN: ZombieVariant = preload("res://tres/zombies/研究員ゾンビ.tres")
const NETWORK_VARIANT_SHOKUIN: ZombieVariant = preload("res://tres/zombies/職員ゾンビ.tres")
const NETWORK_VARIANT_KUNRENSEI: ZombieVariant = preload("res://tres/zombies/訓練生ゾンビ.tres")
const NETWORK_VARIANT_STUDENT_2: ZombieVariant = preload("res://tres/zombies/学生ゾンビ2.tres")
const NETWORK_VARIANT_JOSHI_2: ZombieVariant = preload("res://tres/zombies/女子学生ゾンビ2.tres")
const NETWORK_VARIANT_KUNRENSEI_2: ZombieVariant = preload("res://tres/zombies/訓練生ゾンビ2.tres")
const NETWORK_VARIANT_KUNRENSEI_3: ZombieVariant = preload("res://tres/zombies/訓練生ゾンビ3.tres")
const NETWORK_VARIANT_KUNRENSEI_4: ZombieVariant = preload("res://tres/zombies/訓練生ゾンビ4.tres")
const NETWORK_VARIANT_KUNRENSEI_5: ZombieVariant = preload("res://tres/zombies/訓練生ゾンビ5.tres")
const NETWORK_VARIANT_KUNRENSEI_FEMALE: ZombieVariant = preload("res://tres/zombies/訓練生女ゾンビ.tres")
const NETWORK_VARIANT_KUNRENSEI_FEMALE_2: ZombieVariant = preload("res://tres/zombies/訓練生女ゾンビ2.tres")
const NETWORK_VARIANT_KUNREN_HEISHI: ZombieVariant = preload("res://tres/zombies/訓練兵士ゾンビ.tres")
const NETWORK_VARIANT_KUNREN_HEISHI_2: ZombieVariant = preload("res://tres/zombies/訓練兵士ゾンビ2.tres")
const NETWORK_VARIANT_KUNREN_HEISHI_3: ZombieVariant = preload("res://tres/zombies/訓練兵士ゾンビ3.tres")
const NETWORK_VARIANT_BUKEI: ZombieVariant = preload("res://tres/zombies/武警ゾンビ.tres")
const NETWORK_VARIANT_TOKKEI: ZombieVariant = preload("res://tres/zombies/特警ゾンビ.tres")
const NETWORK_VARIANT_TOKKEI_YELLOW: ZombieVariant = preload("res://tres/zombies/特警黄发ゾンビ.tres")
const NETWORK_VARIANT_TOKKEI_BLACK: ZombieVariant = preload("res://tres/zombies/特警黑发ゾンビ.tres")
const NETWORK_VARIANT_HEISHI: ZombieVariant = preload("res://tres/zombies/士兵ゾンビ.tres")
const NETWORK_VARIANT_MAID: ZombieVariant = preload("res://tres/zombies/女仆ゾンビ.tres")
const NETWORK_VARIANT_CHUSEI_1: ZombieVariant = preload("res://tres/zombies/中世纪男ゾンビ1.tres")
const NETWORK_VARIANT_CHUSEI_2: ZombieVariant = preload("res://tres/zombies/中世纪男ゾンビ2.tres")
const NETWORK_VARIANT_KUNREN_JIKKENTAI: ZombieVariant = preload("res://tres/zombies/训练生実験体ゾンビ.tres")
const NETWORK_VARIANT_OSSAN: ZombieVariant = preload("res://tres/zombies/おっさんゾンビ.tres")
const NETWORK_VARIANT_KYOKA: ZombieVariant = preload("res://tres/zombies/強化ゾンビ.tres")
const NETWORK_VARIANT_RUNNER: ZombieVariant = preload("res://enemys/疾走体.tres")
const NETWORK_VARIANT_TANK: ZombieVariant = preload("res://enemys/重装体.tres")
const NETWORK_VARIANTS: Dictionary = {
	"male": NETWORK_VARIANT_MALE,
	"female": NETWORK_VARIANT_FEMALE,
	"student": NETWORK_VARIANT_STUDENT,
	"chunen": NETWORK_VARIANT_CHUNEN,
	"shikan": NETWORK_VARIANT_SHIKAN,
	"joshi_gakusei": NETWORK_VARIANT_JOSHI,
	"jikkentai": NETWORK_VARIANT_JIKKENTAI,
	"kenkyuin": NETWORK_VARIANT_KENKYUIN,
	"shokuin": NETWORK_VARIANT_SHOKUIN,
	"kunrensei": NETWORK_VARIANT_KUNRENSEI,
	"student_2": NETWORK_VARIANT_STUDENT_2,
	"joshi_gakusei_2": NETWORK_VARIANT_JOSHI_2,
	"kunrensei_2": NETWORK_VARIANT_KUNRENSEI_2,
	"kunrensei_3": NETWORK_VARIANT_KUNRENSEI_3,
	"kunrensei_4": NETWORK_VARIANT_KUNRENSEI_4,
	"kunrensei_5": NETWORK_VARIANT_KUNRENSEI_5,
	"kunrensei_female": NETWORK_VARIANT_KUNRENSEI_FEMALE,
	"kunrensei_female_2": NETWORK_VARIANT_KUNRENSEI_FEMALE_2,
	"kunren_heishi": NETWORK_VARIANT_KUNREN_HEISHI,
	"kunren_heishi_2": NETWORK_VARIANT_KUNREN_HEISHI_2,
	"kunren_heishi_3": NETWORK_VARIANT_KUNREN_HEISHI_3,
	"bukei": NETWORK_VARIANT_BUKEI,
	"tokkei": NETWORK_VARIANT_TOKKEI,
	"tokkei_yellow": NETWORK_VARIANT_TOKKEI_YELLOW,
	"tokkei_black": NETWORK_VARIANT_TOKKEI_BLACK,
	"heishi": NETWORK_VARIANT_HEISHI,
	"maid": NETWORK_VARIANT_MAID,
	"chusei_1": NETWORK_VARIANT_CHUSEI_1,
	"chusei_2": NETWORK_VARIANT_CHUSEI_2,
	"kunren_jikkentai": NETWORK_VARIANT_KUNREN_JIKKENTAI,
	"ossan": NETWORK_VARIANT_OSSAN,
	"kyoka": NETWORK_VARIANT_KYOKA,
	"runner": NETWORK_VARIANT_RUNNER,
	"tank": NETWORK_VARIANT_TANK,
}


# ═══════════════════════════════════════
# 按 id 查表（唯一合法性入口）
# ═══════════════════════════════════════

## 按 weapon_id 取武器资源；不在白名单返回 null。
static func weapon_by_id(weapon_id: String) -> WeaponData:
	return NETWORK_WEAPONS.get(weapon_id) as WeaponData


## 按 item_id 取投掷物资源；不在白名单返回 null。
static func throwable_by_id(item_id: String) -> ThrowableData:
	return NETWORK_THROWABLES.get(item_id) as ThrowableData


## 地面 healing 类镜像依次查治疗品、辅助品；不在白名单返回 null。
static func ground_item_by_id(item_id: String) -> ItemData:
	var healing: ItemData = NETWORK_HEALINGS.get(item_id) as ItemData
	if healing != null:
		return healing
	return NETWORK_SUPPORTS.get(item_id) as ItemData


## 按 special_id 取特感资源；空 id / 不在白名单返回 null。
static func special_by_id(special_id: String) -> SpecialEnemyData:
	if special_id.is_empty():
		return null
	return NETWORK_SPECIALS.get(special_id) as SpecialEnemyData


## 按 variant_id 取僵尸变体资源；空 id / 不在白名单返回 null。
static func variant_by_id(variant_id: String) -> ZombieVariant:
	if variant_id.is_empty():
		return null
	return NETWORK_VARIANTS.get(variant_id) as ZombieVariant
