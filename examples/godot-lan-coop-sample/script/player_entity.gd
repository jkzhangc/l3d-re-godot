extends Node2D

## 玩家表现节点。一个节点同时服务三种模式，靠 `mode` 区分：
##
##   MODE_AUTHORITY   房主上的实体：位置由模拟直接写，本文件不参与移动
##   MODE_REMOTE      客户端看别人：位置来自插值缓冲
##   MODE_LOCAL       客户端看自己：本地预测 + 权威纠偏
##
## 为什么本地玩家要预测：输入发给房主、房主模拟、快照回来，一个来回至少
## RTT + 快照间隔。局域网 RTT 约 1~3ms 时不明显，Wi-Fi 到 30ms 就会出现
## "按下去要等一拍才动"。预测让本地立刻动，再用权威坐标把它拉回正确位置。
##
## ⚠ 预测 != 回滚。这里不做输入重放（完整 rollback 需要保存输入历史 + 按序重演），
##    只做"本地先走 + 平滑纠偏"。局域网场景足够；竞技射击不够。

const INTERP := preload("res://script/snapshot_interp.gd")

enum Mode { AUTHORITY, REMOTE, LOCAL }

## 超过这个距离视为"完全不同步/传送/切图残留"，直接硬校准。
const CORRECTION_SNAP_DISTANCE := 96.0
## 绝对死区下限（px）。低于这个量肉眼不可见，纠它只会引入抖动。
const CORRECTION_DEAD_ZONE := 0.5
## 移动中的收敛速率（1/s）。越小越平滑、收敛越慢。
const CORRECTION_MOVE_RATE := 10.0
## 静止时的收敛速率（1/s）。动作都发生在静止瞬间，此时坐标需要尽快对齐。
const CORRECTION_IDLE_RATE := 60.0
## 期望滞后带宽里"速度"的衰减速率（px/s²）。停止后不让死区瞬间塌陷。
const CORRECTION_SPEED_DECAY := 300.0
## RTT 平滑：跟涨快（立即抬高）、回落慢（每秒最多降 5%）。
const RTT_SMOOTH_FALL := 0.05
const RTT_FALLBACK := 0.05

var peer_id: int = 0
var display_name := "玩家"
var mode := Mode.AUTHORITY
var local_prediction := true

var current_hp := 100.0
var max_hp := 100.0
var is_dead := false
## 0=下 1=左 2=右 3=上，仅用于画朝向标记。
var facing := 0

var _interp: RefCounted = null
var _target_position := Vector2.ZERO
var _has_target := false
var _recent_speed := 0.0
var _rtt_smooth := 0.0
## 本物理帧是否真的被本地输入驱动过（用于选择纠偏收敛速率）。
var _local_moved_this_frame := false


func _ready() -> void:
	_interp = INTERP.new(1.0 / 60.0)


## 由 game.gd 在创建节点后调用一次。
func setup(id: int, player_name: String, entity_mode: int) -> void:
	peer_id = id
	display_name = player_name
	mode = entity_mode
	queue_redraw()


## 统一入口：把权威状态灌进节点。
## `authority_position` 永远是房主算出来的位置，客户端不能自己编。
func apply_authority_state(authority_position: Vector2, hp: float, dead: bool, authority_facing: int = -1) -> void:
	current_hp = hp
	is_dead = dead
	if authority_facing >= 0 and (mode != Mode.LOCAL or not local_prediction):
		facing = authority_facing

	match mode:
		Mode.AUTHORITY:
			# 房主：模拟已经写好位置，这里不需要再动。
			pass
		Mode.LOCAL:
			if local_prediction:
				# 只登记目标，绝不直接写位置——否则本地预测每帧被拉回，表现为拖影。
				_target_position = authority_position
				_has_target = true
			else:
				global_position = authority_position
				if _interp != null:
					_interp.reset(authority_position)
		Mode.REMOTE:
			if _interp != null:
				_interp.push_sample(authority_position)
	queue_redraw()


## 本地预测时由 game.gd 调用：本地输入直接驱动移动（不走网络）。
func move_local_predicted(velocity: Vector2, delta: float) -> void:
	if mode != Mode.LOCAL or not local_prediction or is_dead:
		return
	global_position += velocity * delta
	_local_moved_this_frame = not velocity.is_zero_approx()


## 生成 / 传送 / 切图时硬对齐：清空历史，避免残留误差被当成"不同步"反复纠。
func hard_place(position: Vector2) -> void:
	global_position = position
	_target_position = position
	_has_target = false
	_recent_speed = 0.0
	if _interp != null:
		_interp.reset(position)


func _process(delta: float) -> void:
	match mode:
		Mode.LOCAL:
			_process_local_correction(delta)
		Mode.REMOTE:
			_process_remote_interp()
	queue_redraw()


## ── 本地预测纠偏（整套架构里最需要解释的一段）────────────────────
##
## 关键认知：**不要试图把误差纠到 0**。
##
## 客户端预测位置天生领先房主 `速度 × RTT`（输入上行 RTT/2 + 快照下行 RTT/2）。
## 如果每帧都把这个"落后"当成误差往回拽：
##   · 有效移速被吃掉一截 → 观感是"果冻"
##   · 停下瞬间残留滞后被快速纠回 → 观感是"回弹"
## 所以死区不是常数，而是 `近期速度 × 平滑 RTT` —— 这段滞后是**可预期**的，
## 落在带宽内就认为"预测领先是对的"，不纠。
## 只有**超出**带宽的部分才是真不同步（丢包/切图残留/房主改了速度），才纠。
func _process_local_correction(delta: float) -> void:
	var moving := _local_moved_this_frame
	_local_moved_this_frame = false
	if not local_prediction or not _has_target or is_dead:
		return
	var error := _target_position - global_position
	var error_length := error.length()

	var recent_speed := _update_recent_speed(delta, moving)
	var expected_lag := recent_speed * _rtt_seconds(delta)
	var dead_band: float = maxf(CORRECTION_DEAD_ZONE, expected_lag)

	if error_length > CORRECTION_SNAP_DISTANCE:
		# 大偏差：丢包、传送、切图残留。硬校准，别慢慢磨。
		global_position = _target_position
		_has_target = false
	elif error_length <= dead_band:
		# 落在期望滞后带宽内：这是网络延迟的正常表现，不动它。
		_has_target = false
	else:
		# 真偏差：帧率无关的指数收敛，而且只收"超出死区"的那部分。
		var rate := CORRECTION_MOVE_RATE if moving else CORRECTION_IDLE_RATE
		var excess := error_length - dead_band
		global_position += error.normalized() * excess * (1.0 - exp(-rate * delta))


func _process_remote_interp() -> void:
	if _interp == null:
		return
	var render_position: Variant = _interp.sample_position()
	if render_position != null:
		global_position = render_position


## 速度峰值只上不下（自然衰减）：起步瞬间立刻抬高死区，
## 避免"刚加速就被当偏差纠回"；停下后缓慢回落，避免"一停就弹"。
func _update_recent_speed(delta: float, moving: bool) -> float:
	var speed := 220.0 if moving else 0.0
	if speed > _recent_speed:
		_recent_speed = speed
	else:
		_recent_speed = maxf(0.0, _recent_speed - CORRECTION_SPEED_DECAY * delta)
	return _recent_speed


## 用平滑后的 RTT：跟涨快、回落慢。
## 单次采样在 Wi-Fi 下会在 20↔120ms 跳，死区跟着跳就会"忽纠忽不纠" → 拉扯感。
func _rtt_seconds(delta: float) -> float:
	var sample := RTT_FALLBACK
	var net := get_node_or_null("/root/Net")
	if net != null:
		var rtt: int = int(net.get("rtt_smooth_ms"))
		if rtt > 0:
			sample = float(rtt) / 1000.0
		else:
			rtt = int(net.get("rtt_ms"))
			if rtt > 0:
				sample = float(rtt) / 1000.0
	if _rtt_smooth <= 0.0:
		_rtt_smooth = sample
	elif sample >= _rtt_smooth:
		_rtt_smooth = sample
	else:
		var decayed := _rtt_smooth - RTT_SMOOTH_FALL * _rtt_smooth * delta
		_rtt_smooth = maxf(sample, decayed)
	return _rtt_smooth


## 只在绘制/纠偏里使用，不再对外暴露。


# ---------------------------------------------------------------- 绘制（纯代码，无美术依赖）

const BODY_RADIUS := 14.0
const COLOR_SELF := Color(0.30, 0.62, 0.98)
const COLOR_OTHER := Color(0.55, 0.60, 0.70)
const COLOR_DEAD := Color(0.32, 0.32, 0.34)
const COLOR_HP_BG := Color(0.10, 0.11, 0.13, 0.85)
const COLOR_HP_FG := Color(0.40, 0.85, 0.45)


func _draw() -> void:
	var body_color := COLOR_SELF if mode == Mode.LOCAL else COLOR_OTHER
	if is_dead:
		body_color = COLOR_DEAD
	draw_circle(Vector2.ZERO, BODY_RADIUS, body_color)
	# 朝向标记：一个短线段，避免整圈旋转带来的"转圈"错觉
	var dir := _facing_vector()
	draw_line(dir * (BODY_RADIUS - 3.0), dir * (BODY_RADIUS + 7.0), Color(1, 1, 1, 0.82), 3.0)
	# 血条
	var bar_width := 34.0
	var bar_top := -BODY_RADIUS - 14.0
	draw_rect(Rect2(-bar_width * 0.5, bar_top, bar_width, 4.0), COLOR_HP_BG)
	var ratio: float = clampf(current_hp / maxf(max_hp, 1.0), 0.0, 1.0)
	if ratio > 0.0:
		draw_rect(Rect2(-bar_width * 0.5, bar_top, bar_width * ratio, 4.0), COLOR_HP_FG)
	# 名字
	var font := ThemeDB.fallback_font
	var font_size := 12
	var text_width := font.get_string_size(display_name, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	draw_string(font, Vector2(-text_width * 0.5, bar_top - 4.0), display_name,
		HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color(0.92, 0.94, 0.96, 0.9))


func _facing_vector() -> Vector2:
	match facing:
		0: return Vector2.DOWN
		1: return Vector2.LEFT
		2: return Vector2.RIGHT
		3: return Vector2.UP
	return Vector2.DOWN
