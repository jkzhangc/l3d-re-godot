extends SceneTree

## ── 架构定位 ──
## 系统：网络插值回归 ｜ 层：tools（独立确定性时钟，无公网/存档/配置写入）
## 验证玩家已知60Hz节拍不被批量到包压坏；真实迟到保护/到达时间/不外推保持。
const STEP := 1.0 / 60.0
const FLOOR := 0.022
const CAP := 0.055

class ClockInterp extends "res://script/network_snapshot_interp.gd":
	var now: float = 10.0
	func _now() -> float:
		return now

var _checks: int = 0
var _failures: int = 0

func _initialize() -> void:
	call_deferred("_run")

func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
	print("NETWORK_SNAPSHOT_TIMING_CHECK %s %s" % ["PASS" if ok else "FAIL", label])

func _player_buffer() -> ClockInterp:
	return ClockInterp.new(FLOOR, CAP, false, STEP)

func _test_cadence() -> void:
	var player_script = load("res://script/player.gd")
	var world_script = load("res://script/network_world.gd")
	_check(is_equal_approx(player_script.NETWORK_SNAPSHOT_INTERVAL, world_script.PLAYER_SNAPSHOT_INTERVAL),
		"Player估计节拍与Host实际热包节拍同源语义")
	var c := _player_buffer()
	c.reset(Vector2.ZERO)
	var peak: float = c.render_delay()
	for tick: int in range(180):
		c.now += STEP
		c.push_sample(Vector2(tick + 1, 0))
		peak = maxf(peak, c.render_delay())
		c.sample_render_position()
	_check(is_equal_approx(peak, FLOOR), "正常60Hz首包也不误加10ms缓冲")
	_check(is_equal_approx(c._interval_ema, STEP), "稳定流节拍估计维持16.7ms")
	_check(c._samples.size() == c.MAX_SAMPLES, "样本保留数量仍有界")
	print("NETWORK_SNAPSHOT_TIMING_METRIC regular_peak_ms=%.3f" % (peak * 1000.0))

func _test_batch() -> void:
	for burst: int in [3, 6]:
		var c := _player_buffer()
		c.reset(Vector2.ZERO)
		var peak: float = c.render_delay()
		for tick: int in range(180):
			c.now += STEP
			for item: int in range(burst):
				c.push_sample(Vector2(tick * burst + item, 0))
			peak = maxf(peak, c.render_delay())
			c.sample_render_position()
		_check(is_equal_approx(peak, FLOOR), "同poll交付%d包不误顶55ms缓冲" % burst)
		_check(is_equal_approx(c._interval_ema, STEP), "同批%d包不压坏EMA" % burst)
		_check(c._samples.size() == c.MAX_SAMPLES, "同批%d包仍有界且保留位置入样" % burst)
		_check(c._samples[-1]["t"] == c.now and c._samples[-1]["pos"] == Vector2(180 * burst - 1, 0),
			"同批%d包仍保留最后真实到达时刻/权威坐标" % burst)
		print("NETWORK_SNAPSHOT_TIMING_METRIC burst=%d peak_ms=%.3f ema_ms=%.3f" % [burst, peak*1000.0, c._interval_ema*1000.0])
	var c := _player_buffer()
	c.reset(Vector2.ZERO)
	c.now += STEP
	c.push_sample(Vector2.ONE)
	for n: int in range(5):
		c.now += 0.0004
		c.push_sample(Vector2(n + 2, 0))
	_check(c._samples.size() == 7, "亚毫秒位置样本全部保留，不丢包/不改时间戳")
	_check(is_equal_approx(c._interval_ema, STEP), "亚毫秒交付间隔不训练节拍")
	c.now += STEP - 0.002
	c.push_sample(Vector2(8, 0))
	_check(is_equal_approx(c.render_delay(), FLOOR), "批量交付后恢复正常节拍不误报迟到")

func _test_stall_batch() -> void:
	var peaks: Array[float] = []
	for known_cadence: bool in [false, true]:
		var c := ClockInterp.new(FLOOR, CAP, false, STEP if known_cadence else 0.0)
		c.reset(Vector2.ZERO)
		for tick: int in range(120):
			c.now += STEP
			c.push_sample(Vector2(tick, 0))
			c.sample_render_position()
		# 100ms主线程停顿后，一次交付积压的6个60Hz快照；随后恢复稳定单包。
		c.now += STEP * 6.0
		for tick: int in range(6):
			c.push_sample(Vector2(120 + tick, 0))
		var peak: float = c.render_delay()
		for tick: int in range(180):
			c.now += STEP
			c.push_sample(Vector2(126 + tick, 0))
			peak = maxf(peak, c.render_delay())
			c.sample_render_position()
		peaks.append(peak)
		_check(is_equal_approx(c.render_delay(), FLOOR), "积压恢复后回收缓冲 known=%s" % known_cadence)
	_check(is_equal_approx(peaks[0], CAP), "旧策略在一次100ms积压后被恢复期正常包误顶55ms")
	_check(is_equal_approx(peaks[1], FLOOR + 0.010), "新策略保留一次真实迟到的10ms保护，不对恢复期重复加码")
	print("NETWORK_SNAPSHOT_TIMING_METRIC stall_batch_old_peak_ms=%.3f new_peak_ms=%.3f" % [peaks[0]*1000.0, peaks[1]*1000.0])

func _test_jitter_and_recovery() -> void:
	var c := _player_buffer()
	c.reset(Vector2.ZERO)
	for tick: int in range(120):
		c.now += 0.012 if tick % 2 == 0 else (2.0 * STEP - 0.012)
		c.push_sample(Vector2(tick + 1, 0))
		c.sample_render_position()
	_check(is_equal_approx(c.render_delay(), FLOOR), "正常帧相位交替不产生额外缓冲")
	var previous: Vector2 = c.sample_render_position()
	c.now += 0.120
	c.push_sample(Vector2(130, 0))
	_check(c.render_delay() > FLOOR, "真实120ms迟到仍抬高缓冲保护")
	var current: Vector2 = c.sample_render_position()
	_check(current.x >= previous.x, "延迟增加时不倒放已显示轨迹")
	for tick: int in range(25):
		c.now += 0.150
		c.push_sample(Vector2(131 + tick, 0))
	_check(c.render_delay() <= CAP and c.render_delay() > FLOOR, "持续迟到仍封顶55ms")
	for tick: int in range(600):
		c.now += STEP
		c.push_sample(Vector2(160 + tick, 0))
		c.sample_render_position()
	_check(is_equal_approx(c.render_delay(), FLOOR), "恢复稳定流后自适应缓冲收回22ms")
	c._interval_ema = 0.100
	c.reset(Vector2(900, 0))
	_check(c._samples.size() == 1 and c._samples[0]["pos"] == Vector2(900, 0), "权威重置清历史并保留权威位置")
	_check(is_equal_approx(c._interval_ema, STEP) and is_equal_approx(c.render_delay(), FLOOR),
		"权威重置同时清旧节拍/额外延迟")

func _test_position_contract() -> void:
	var c := _player_buffer()
	_check(c.sample_render_position() == null, "空缓冲仍无位置")
	c.push_sample(Vector2(10, 0))
	_check(c.sample_render_position() == Vector2(10, 0), "首包仍直接落位")
	c.now += STEP
	c.push_sample(Vector2(20, 0))
	c.now = 10.0 + FLOOR + STEP * 0.5
	var middle: Vector2 = c.sample_render_position()
	_check(middle.is_equal_approx(Vector2(15, 0)), "仍按真实到达时刻线性插值")
	c.now += 1.0
	_check(c.sample_render_position() == Vector2(20, 0), "玩家断流仍停最新坐标，不外推")
	_check(not c._extrapolate, "玩家未启用外推")
	var legacy := ClockInterp.new(0.015, 0.040, true)
	legacy.reset(Vector2.ZERO)
	legacy.now += 0.020
	legacy.push_sample(Vector2(2, 0))
	legacy.now += 0.050
	_check(legacy._expected_interval == 0.0 and legacy._extrapolate, "旧三参敌人调用保持原自适应/外推策略")
	_check((legacy.sample_render_position() as Vector2).x > 2.0, "敌人有限外推仍工作")
	var zero := ClockInterp.new(0.0)
	zero.push_sample(Vector2.ONE)
	_check(zero.sample_render_position() == Vector2.ONE, "旧零延迟通用调用保持兼容")

func _test_repeated_moderate_jitter() -> void:
	var c := _player_buffer()
	c.reset(Vector2.ZERO)
	var peak: float = c.render_delay()
	var previous: float = -INF
	# 反复一次两帧33.3ms交付+同批补包；只漏一个节拍，不能累计成33ms额外等待。
	for tick: int in range(180):
		c.now += STEP * 2.0
		c.push_sample(Vector2(tick * 2 + 1, 0))
		c.push_sample(Vector2(tick * 2 + 2, 0))
		peak = maxf(peak, c.render_delay())
		var at: Vector2 = c.sample_render_position()
		if tick in [0, 90, 179]:
			_check(at.x >= previous, "持续温和抖动不倒放 %d" % tick)
		previous = at.x
	_check(peak <= FLOOR + STEP + 0.000001, "重复33ms迟到保护不超过一次真实漏拍")
	_check(peak > FLOOR, "温和抖动仍保留额外缓冲，不退化为固定22ms")
	_check(not c._extrapolate, "温和抖动不借外推掩盖停顿")
	var protected: float = c.render_delay()
	c._note_gap(STEP * 1.7)
	_check(c.render_delay() >= protected, "较小迟到不能立即撤销已有保护")
	for tick: int in range(8):
		c.now += 0.150
		c.push_sample(Vector2(400 + tick, 0))
	_check(is_equal_approx(c.render_delay(), CAP), "更严重持续迟到仍可达到原55ms上限")
	print("NETWORK_SNAPSHOT_TIMING_METRIC moderate_jitter_peak_ms=%.3f" % (peak * 1000.0))

func _run() -> void:
	_test_cadence()
	_test_batch()
	_test_stall_batch()
	_test_jitter_and_recovery()
	_test_position_contract()
	_test_repeated_moderate_jitter()
	print("NETWORK_SNAPSHOT_TIMING_COMPLETE checks=%d failures=%d" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)
