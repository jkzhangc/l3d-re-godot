extends Resource

## ── 架构定位 ──
## 系统：武器数据 ｜ 层：数据（Resource）
## 职责：搓招连段（ショウダウン）斩击图集轮换条目：一张图集 + 帧序列 + 时机，可配多条轮流使用。
## 依赖：被 ShowdownConfig.fx_entries 引用；运行期 player_sakuya_service._play_showdown_visuals
##       与预览 script/tools/showdown_preview.gd 读取；物品编辑器「搓招连段」面板列表编辑。
## 说明：原作 6 段依次轮换多套图集（剣 / 炎剣 / Ｎソード 等）；hit_indices 留空 = 按段自动轮流。

@export_group("图集")
## 斩击图集（列 = 帧，行 = 方向：下/左/右/上）；留空 = 用 ShowdownConfig 的默认/单张图集。
@export var sheet: Texture2D = null
## 图集列数。
@export_range(1, 16, 1) var cols: int = 4
## 图集行数（行 = 方向）。
@export_range(1, 8, 1) var rows: int = 4
## 播放的列序列（列号从 0 开始）。
@export var frames: Array[int] = [0, 0, 1, 1, 2, 2, 3, 3]
## 每帧时长（毫秒）。
@export_range(20, 1000, 5) var frame_msec: int = 135
## 是否循环播放（true = 循环到 duration_msec 或连段结束；false = 按 frames 播完即消失）。
@export var loop: bool = false

@export_group("时机")
## 适用段（0 起，逗号分隔，如 `0, 2`）：指定后仅这些段出现本条目；
## 留空 = 自动轮流（第 0 段用第 1 条、第 1 段用第 2 条……按条目数取模）。
@export var hit_indices: Array[int] = []
## 相对本段命中时刻的延迟（毫秒，0 = 命中瞬间出现）。
@export_range(0, 5000, 10) var delay_msec: int = 0
## 持续时长（毫秒）：0 = 自动（不循环时 = frames.size() × frame_msec；循环时直到连段结束）；
## >0 = 到点消失（可用来让旧图集被下一段替换）。
@export_range(0, 8000, 10) var duration_msec: int = 0

@export_group("偏移")
## 图集中心偏移（像素，相对玩家身体中心）。
@export var offset: Vector2 = Vector2.ZERO


## 有效帧序列（空则用默认 [0,0,1,1,2,2,3,3]）。
func get_frames() -> Array[int]:
	if frames.is_empty():
		return [0, 0, 1, 1, 2, 2, 3, 3]
	return frames


## 不循环时的自然播完时长（毫秒）。
func get_natural_duration_msec() -> int:
	return get_frames().size() * maxi(1, frame_msec)


## 实际存活时长（毫秒）：0 = 直到连段结束/被清掉。
func get_ttl_msec() -> int:
	if duration_msec > 0:
		return duration_msec
	if loop:
		return 0
	return get_natural_duration_msec()


## 是否适用第 hit_index 段。自动轮流由 ShowdownConfig.get_fx_entries_for_hit 统一算。
func matches_hit(hit_index: int) -> bool:
	return hit_indices.has(hit_index)
