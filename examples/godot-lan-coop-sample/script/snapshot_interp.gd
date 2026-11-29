extends RefCounted

## 远端实体位置插值缓冲 —— 对应主项目 `script/network_snapshot_interp.gd` 的精简版。
##
## ── 为什么不能"收到快照就直接 set_position" ──────────────────────
## 网络包到达间隔是不均匀的（20ms、33ms、55ms、18ms…），而渲染是均匀的 60Hz。
## 直接把每个到达的位置赋值给节点，速度就会随包抖动忽快忽慢 —— 观感是"一顿一顿"，
## 也就是常说的"网络抖动感"。
##
## ── 解法：固定延迟 + 样本间线性插值 ─────────────────────────────
## 渲染时刻永远落后最新样本 `RENDER_DELAY` 秒，然后在这两个样本之间插值：
##
##   t:   [样本A] ---- 渲染点 ---- [样本B] ---- [最新样本]
##                                 ↑
##                          永远落后约 2 个快照间隔
##
## 代价是固定多出约 37ms 延迟（60Hz 下 2.2 个间隔），换来速度完全平滑。
## 对合作 PvE 来说这笔交易非常划算；对竞技射击可能不能接受。
##
## ── 数据不足时绝不外推 ────────────────────────────────────────
## 丢包时缓冲会"干涸"，此时停在最新样本位置等待下一包。
## 外推会让实体在急停/转向时"冲出去再弹回来"，比轻微卡顿更难看。
## 主项目对远端敌人开了 17ms 的有限外推（因为敌人快照延迟压到了 15ms < 16.7ms，
## 缓冲每周期都会干涸一小段），但玩家侧没有——见主项目常量 MAX_EXTRAPOLATE_SECONDS。

## 样本 {t: float, pos: Vector2}，t 是**到达时刻**（秒），按追加顺序递增。
var _samples: Array = []
var _render_delay: float
## 渲染游标只允许前进。若因抖动临时加大延迟，游标倒退会造成"倒放"。
var _render_cursor: float = -INF

const MAX_SAMPLES := 24


## `snapshot_interval` 是快照发送间隔。延迟取 2.2 个间隔：
## 少一个间隔会在丢一个包时就干涸，多一个间隔则白加延迟。
func _init(snapshot_interval: float) -> void:
	_render_delay = maxf(snapshot_interval * 2.2, 0.0)


func render_delay() -> float:
	return _render_delay


## 权威校准：清空历史并直接落位（用于生成、传送、切图残留）。
func reset(position: Vector2) -> void:
	_samples.clear()
	var now := _now()
	_samples.append({"t": now, "pos": position})
	_render_cursor = now - _render_delay


func push_sample(position: Vector2) -> void:
	var now := _now()
	if _samples.is_empty():
		reset(position)
		return
	_samples.append({"t": now, "pos": position})
	while _samples.size() > MAX_SAMPLES:
		_samples.pop_front()


## 本帧应渲染的位置；缓冲为空返回 null，调用方保持原位。
func sample_position() -> Variant:
	if _samples.is_empty():
		return null
	var desired := _now() - _render_delay
	var render_time := maxf(desired, _render_cursor)
	_render_cursor = render_time

	var newest: Dictionary = _samples[_samples.size() - 1]
	if render_time >= float(newest["t"]):
		# 缓冲干涸（丢包或卡顿）：停在最新位置，不外推。
		return newest["pos"]

	var oldest: Dictionary = _samples[0]
	if render_time <= float(oldest["t"]):
		return oldest["pos"]

	for index: int in range(_samples.size() - 1):
		var a: Dictionary = _samples[index]
		var b: Dictionary = _samples[index + 1]
		if render_time < float(b["t"]):
			var span: float = maxf(float(b["t"]) - float(a["t"]), 0.0001)
			var weight: float = clampf((render_time - float(a["t"])) / span, 0.0, 1.0)
			return (a["pos"] as Vector2).lerp(b["pos"], weight)
	return newest["pos"]


func _now() -> float:
	return float(Time.get_ticks_msec()) / 1000.0
