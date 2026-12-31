extends RefCounted

## ── 架构定位 ──
## 系统：玩家精灵渲染 ｜ 层：服务类（RefCounted，由 player 持有）
## 联机：表现层（远端实体也走本服务刷新行走/武器/落地帧），与权威解耦
## 职责：按当前模式（普通/武器/攻击/推击/投掷物）刷新 sprite 的贴图与 region_rect；
##       计算当前移动档的动画帧时长。
## 依赖：player 实体（读 @export 外观字段、模式状态、sprite 节点）
##
## 【为什么从 player.gd 抽出（2026-10-08）】精灵渲染 + 帧时长约 65 行、纯表现逻辑，
## 与状态机/权威战斗无关。`_refresh_sprite` / `_mode_anim_duration` 均为 player 内部自用
## （外部无调用点），抽出后 player.gd 保留同名转发门面。
##
## 【状态变量留在 player】`_moving` / `_is_walking` / `_anim_step` / `_facing` /
## `_weapon_mode` / `_weapon_data` / `_current_weapon_char_idx` / `_shove_mode` /
## `_shove_texture` / `_throwable_mode` / `_throwable_texture` / `_throwable_char_idx` /
## `_is_dying` **全部保留在 player.gd** —— 只搬「逻辑」不搬「状态」。本服务经 `_p.<字段>`
## 读写（GDScript 下划线仅约定）。`sprite` 是 @onready 节点引用，也留在 player。

## 帧常量（与原 player.gd 同名同值；VX Ace 标准角色格 = 4 方向 × 3 帧）。
const FRAME_W: int = 48   ## 576 / 12
const FRAME_H: int = 64   ## 512 / 8
const CHARS_PER_ROW: int = 4
## 行走图文件名特殊前缀（`$` = 单角色表）解析，见 script/vx_walk_sheet.gd
const WALK := preload("res://script/vx_walk_sheet.gd")
const DIRECTIONS: int = 4
const WALK_SEQUENCE: Array[int] = [1, 0, 1, 2]
const STAND_FRAME: int = 1
const DIR_ROWS: Array[int] = [0, 1, 2, 3]
## 空手拳击的虚拟武器 id（见 `object/player_fists.tres` / `PlayerState.FISTS_WEAPON`）。
## 这里用字面量而不是引用 PlayerState：渲染层不该依赖玩法数据类，避免循环引用。
const FISTS_ITEM_ID := "fists"

## ★2026-11-04「小夫捡 M202 变成大雄」的处理口径（用户定稿）：
## **角色没有该武器的专属行走图，就不允许他捡这把武器** —— 判定在
## `CharacterData.can_use_weapon()`（拾取 / 联机 Host 校验共用）。所以正常游戏流程里
## 这里不会走到「回退武器默认图」那一层；保留 `_warn_missing_body()` 只是为了让
## 旧存档 / 开发工具 / 未来新增武器这类漏网情况在日志里留痕，而不是悄悄变成别人。

var _p: Node = null
## 已提醒过的「角色/武器状态」组合（缺失专属图时只 warn 一次，避免每帧刷日志）。
static var _missing_body_warned: Dictionary = {}


func _init(player: Node) -> void:
	_p = player


## 当前移动档的动画帧时长（秒）：CharacterData 值 >0 = 手动固定；0 = 按全局基准
## （150px/s↔0.18s）与当前档速度自动换算——速度越快帧间隔越短（2026-09-15 统一公式）。
func mode_anim_duration(is_walking: bool) -> float:
	var manual: float = _p.walk_frame_duration if is_walking else _p.run_frame_duration
	if manual > 0.0:
		return manual
	var speed: float = _p.walk_speed if is_walking else _p.run_speed
	return clampf(Global.ANIM_BASE_FRAME_DURATION * Global.ANIM_BASE_SPEED / maxf(speed, 1.0), 0.05, 0.5)


## 按当前模式刷新精灵贴图与帧区，并同步「武器单体动作图」。
## 死亡后拒绝一切刷新，防止覆盖 _die() 设置的死亡帧。
func refresh_sprite() -> void:
	_refresh_character_sprite()
	_refresh_weapon_overlay()


## 角色本体（行走图 / 武器行走图 / 投掷物 / 推击）的贴图与帧区。
func _refresh_character_sprite() -> void:
	var sprite: Sprite2D = _p.sprite
	if not sprite:
		return
	if _p._is_dying:   ## 死亡后拒绝一切刷新，防止覆盖 _die() 设置的死亡帧
		return

	# 咲夜技能短动画（挑発 / ショウダウン姿态）：优先于武器/推击/投掷外观，
	# 只换贴图与角色格，仍按当前朝向与踏步相位取帧。
	if _p._special_anim_texture != null:
		sprite.texture = _p._special_anim_texture
		var sp_frame: int = STAND_FRAME if not _p._moving else WALK_SEQUENCE[_p._anim_step]
		sprite.region_rect = WALK.region_rect(sprite.texture, _p._special_anim_char_idx, DIR_ROWS[_p._facing], sp_frame)
		return

	# 投掷物举起模式：使用投掷物行走图（跟随朝向+踏步）
	if _p._throwable_mode and _p._throwable_texture:
		sprite.texture = _p._throwable_texture
		var char_idx: int = _p._throwable_char_idx
		var frame: int = STAND_FRAME if not _p._moving else WALK_SEQUENCE[_p._anim_step]
		## 文件名带 `$` 前缀时按单角色表取帧（帧尺寸 = 图/3×4），见 vx_walk_sheet.gd
		sprite.region_rect = WALK.region_rect(sprite.texture, char_idx, DIR_ROWS[_p._facing], frame)
		return

	# 武器模式下使用武器纹理和角色索引
	if _p._weapon_mode and _p._weapon_data:
		# 推击模式：优先推击行走图（运行时设置 > 武器字段 > 角色字段 > 回退普通武器纹理）
		if _p._shove_mode and _p._shove_texture:
			sprite.texture = _p._shove_texture
		else:
			var tex: Texture2D = _current_weapon_body_texture(_p._weapon_data)
			if not tex:
				return
			sprite.texture = tex
		var char_idx: int = _p._current_weapon_char_idx
		var frame: int = STAND_FRAME if not _p._moving else WALK_SEQUENCE[_p._anim_step]
		## 文件名带 `$` 前缀时按单角色表取帧（帧尺寸 = 图/3×4），见 vx_walk_sheet.gd
		sprite.region_rect = WALK.region_rect(sprite.texture, char_idx, DIR_ROWS[_p._facing], frame)
		return

	# 普通模式
	if not _p.walk_texture or not _p.run_texture:
		return
	var use_run_tex: bool = _p._moving and not _p._is_walking
	sprite.texture = _p.run_texture if use_run_tex else _p.walk_texture

	var char_idx: int = _p.run_char_index if use_run_tex else _p.walk_char_index
	var frame: int = STAND_FRAME if not _p._moving else WALK_SEQUENCE[_p._anim_step]

	## 文件名带 `$` 前缀时按单角色表取帧（帧尺寸 = 图/3×4），见 vx_walk_sheet.gd
	sprite.region_rect = WALK.region_rect(sprite.texture, char_idx, DIR_ROWS[_p._facing], frame)


## ── 武器单体动作图（2026-10-23）──
## 「人物与武器分开显示」：角色仍走行走图，武器是独立精灵叠在上面。
## 取哪一帧由**攻击序列第几步**决定（`WeaponData.get_melee_weapon_sprite_col`）：
##   · 武器没配动作图 / 当前不在攻击动画里 / 死亡 / 推击 / 投掷物模式 → 隐藏；
##   · 列 = 前摇/挥动/后摇，行 = FaceDir（下左右上），与图集布局一一对应。
func _refresh_weapon_overlay() -> void:
	var ws: Sprite2D = _p.weapon_sprite
	var oh: Sprite2D = _p.offhand_sprite
	var wd: WeaponData = _p._weapon_data
	var second: bool = int(_p._melee_attack_stage) == 2
	if _p._is_dying or _p._throwable_mode or _p._shove_mode \
			or _p._special_anim_texture != null \
			or not _p._weapon_mode or wd == null:
		if ws != null:
			ws.visible = false
		if oh != null:
			oh.visible = false
		return
	_refresh_main_weapon_overlay(ws, wd, second)
	_refresh_offhand_overlay(oh, wd, second)


func _refresh_main_weapon_overlay(ws: Sprite2D, wd: WeaponData, second: bool) -> void:
	if ws == null:
		return
	if not wd.has_melee_weapon_sprite(second):
		ws.visible = false
		return
	var col: int = wd.get_melee_weapon_sprite_col(_p._current_weapon_seq_idx, second)
	if col < 0:
		ws.visible = false
		return
	## 只有「通用近战身体」（行走图文件名带 近战/近接）才默认叠；
	## 专用身体的攻击帧自带武器，叠上去会变两把（`melee_weapon_sprite_force` 可强制）。
	if not wd.melee_weapon_sprite_force and not wd.is_generic_melee_body(_current_weapon_body_texture(wd)):
		ws.visible = false
		return
	## 咲夜イクシード蓄力中：若有炎强化版动作图则换用（赤姫炎 / 赤姫左炎）。
	var charged: bool = _p.has_method("sakuya_exceed_charge_ready") and bool(_p.sakuya_exceed_charge_ready())
	var tex: Texture2D = wd.get_melee_weapon_sprite(second, charged)
	if tex == null:
		ws.visible = false
		return
	var cell_w: int = int(tex.get_width() / 3)
	var cell_h: int = int(tex.get_height() / 4)
	if cell_w <= 0 or cell_h <= 0:
		ws.visible = false
		return
	ws.texture = tex
	ws.region_rect = Rect2(col * cell_w, DIR_ROWS[_p._facing] * cell_h, cell_w, cell_h)
	## 偏移按「角色 × 步号 × 朝向」取：前摇/挥动/后摇的武器位置不一样，
	## 同一个偏移会让某一帧错位（2026-10-23 用户口径）。
	## 第二击先查自己的步号表，缺条目再回退第一击的表（2026-10-26）。
	ws.position = wd.get_melee_weapon_sprite_offset(
		_p.current_character, _p._facing, _p._current_weapon_seq_idx, second)
	## 朝上时人物背对镜头 → 武器画到身后；其余方向画在身前。
	ws.z_index = -1 if (wd.melee_weapon_sprite_behind_on_up and _p._facing == 3) else 1
	ws.visible = true


## 咲夜「ウィルス活性化」二刀流：左手閻魔刀独立叠层（与主武器共用攻击步号/第二击阶段）。
func _refresh_offhand_overlay(oh: Sprite2D, _main_wd: WeaponData, second: bool) -> void:
	if oh == null:
		return
	var off_wd: WeaponData = _p.get_offhand_weapon() if _p.has_method("get_offhand_weapon") else null
	if off_wd == null or not off_wd.has_melee_weapon_sprite(second):
		oh.visible = false
		return
	var col: int = off_wd.get_melee_weapon_sprite_col(_p._current_weapon_seq_idx, second)
	if col < 0:
		oh.visible = false
		return
	var tex: Texture2D = off_wd.get_melee_weapon_sprite(second, false)
	if tex == null:
		oh.visible = false
		return
	var cell_w: int = int(tex.get_width() / 3)
	var cell_h: int = int(tex.get_height() / 4)
	if cell_w <= 0 or cell_h <= 0:
		oh.visible = false
		return
	oh.texture = tex
	oh.region_rect = Rect2(col * cell_w, DIR_ROWS[_p._facing] * cell_h, cell_w, cell_h)
	oh.position = off_wd.get_melee_weapon_sprite_offset(
		_p.current_character, _p._facing, _p._current_weapon_seq_idx, second)
	oh.z_index = -1 if (_p._facing == 3) else 0
	oh.visible = true


## 角色当前拿这把武器时的行走图（角色专属 > 武器默认；都没有 → null）。
## 抽出成函数是为了让「角色本体贴图」和「要不要叠武器动作图」用**同一个**取值口径，
## 否则一边查 CharacterData、一边查 WeaponData，判断「是否通用近战身体」会走岔。
## ⚠ 正常情况下不会走到「武器默认」这一层 —— 没有专属图的武器会被
## `CharacterData.can_use_weapon()` 挡在拾取之前（2026-11-04 用户定稿）。
func _weapon_body_texture(wd: WeaponData) -> Texture2D:
	if wd == null:
		return null
	var cd: CharacterData = _p.current_character
	# 新建联机实体尚未接到角色 spawn 数据：等待绑定，不借用大雄默认图。
	if cd == null:
		return null
	if cd:
		## 空手拳击（2026-11-17）：拳不是可拾取武器，各角色自带的「素手」表
		## 统一走 CharacterData.fist_walk_texture（char_idx 与指虎同口径）。
		if wd.item_id == FISTS_ITEM_ID:
			var fist_tex: Texture2D = cd.get_fist_walk_texture()
			if fist_tex:
				return fist_tex
		var tex: Texture2D = cd.get_weapon_walk_texture(wd.weapon_state_name)
		if tex:
			return tex
	if not wd.weapon_state_name.is_empty():
		_warn_missing_body(cd, wd)
	return wd.weapon_walk_texture


## 角色没有该武器状态的专属图、只能回退武器默认图时，**每个（角色, 状态）只提醒一次**。
## 这类缺失在画面上的表现是「换个角色捡同一把枪，人变成了大雄」—— 不报错很难发现。
## 正常流程已被 `CharacterData.can_use_weapon()` 拦住（捡不起来），这里只兜旧存档/开发工具。
func _warn_missing_body(cd: CharacterData, wd: WeaponData) -> void:
	var key: String = "%s/%s" % [cd.get_character_key() if cd else "<无角色>", wd.weapon_state_name]
	if _missing_body_warned.has(key):
		return
	_missing_body_warned[key] = true
	push_warning("[精灵] %s 没有 %s（%s）的武器行走图，已回退武器默认图（通常是のび太）—— 会显示成别人；该武器本应禁止此人拾取。" % [
		cd.character_name if cd else "<无角色>", wd.weapon_state_name, wd.item_id])


## ── 武器攻击行走图（2026-10-26）──
## 攻击期间该用哪张图：角色专属攻击图 > 武器攻击图 > **回退举起武器行走图**。
## 最后那层回退是"零改动"的关键：没配攻击图的武器/角色，取值与旧版完全一致。
func _weapon_attack_body_texture(wd: WeaponData) -> Texture2D:
	if wd == null:
		return null
	var tex: Texture2D = wd.get_attack_walk_texture(_p.current_character)
	if tex:
		return tex
	return _weapon_body_texture(wd)


## 角色本体**当前实际显示**的武器行走图：攻击姿态用攻击图，其余用举起图。
## 所有"要不要叠武器动作图"之类的判断都走这里，避免判定口径与显示口径走岔。
func _current_weapon_body_texture(wd: WeaponData) -> Texture2D:
	if _p._weapon_attack_pose:
		return _weapon_attack_body_texture(wd)
	return _weapon_body_texture(wd)
