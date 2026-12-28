class_name ChapterSummary extends CanvasLayer

const MAP_SCENE_QUERY = preload("res://script/map/map_locator.gd")
const UI := preload("res://script/ui/front_style.gd")

## ── 架构定位 ──
## 系统：章节总结 ｜ 层：表现（CanvasLayer）
## 联机：联机需全员确认后关闭
## 职责：L4D2 风格章节总结：单人按确定即关，联机由 Host 汇总每位玩家的确认后统一推进。
## 依赖：ChapterStats、NetworkWorld

## L4D2 风格章节总结界面。
## 单人按确定键立即关闭；真正的网络多人模式下，每个玩家确认后才关闭。

signal summary_finished
signal seat_confirmed(seat_index: int)

@export var campaign_title: String = "突袭"
## 章名（2026-09-16 用户需求：可配置、不写死）。留空 = 从当前图 DirectorConfig.chapter_title
## 自动取；仍取不到才落到兜底默认。取值链：场景节点值 > DirectorConfig > 兜底。
@export var chapter_title: String = ""
@export var chapter_title_fallback: String = "第一章 · 街道"
@export var pause_game: bool = true
@export var auto_show: bool = true
@export var force_multiplayer_preview: bool = false
## 过场模式（2026-09-26）：终章 ED 这类"剧本演出里的结算页"用。
## 打开后不再走"全员准备"闸门 —— 本端按键即关闭本端页面，Host 关闭时广播让其余端一并关闭。
## 理由：过场页只负责展示战报，沿用安全屋的等待闸门会在网络身份/座位绑定/时序任一环节
## 出问题时**永久卡住两端流程**（用户实测：客户端按确定键不能准备、走不下去）。
@export var cutscene_mode: bool = false
@export_group("音频")
@export var summary_music: AudioStream
@export var summary_music_volume_db: float = 0.0

const GREEN := Color("9edf99")

var _confirmed: Dictionary = {}
var _required_seats: Array[int] = []
var _multiplayer_mode: bool = false
var _input_armed: bool = false
var _finishing: bool = false
## 切图到安全屋时，客户端的确认包可能比 Host 新场景的 PlayerState/seat 绑定早一帧抵达。
## 暂存 peer 身份并在暂停状态下重试，绝不把客户端的本地 seat 编号当作网络身份。
var _pending_peer_confirmations: Dictionary = {} # Host: peer_id -> expiry_msec
## Client 也可能先收到 Host 的确认广播、后创建对应 PlayerState。
var _pending_remote_confirmations: Dictionary = {} # Client: peer_id -> expiry_msec
## Host 广播确认后，短暂保留节点让可靠 RPC 在关闭总结页前完成 flush。
var _pending_local_confirmations: Dictionary = {} # seat_index -> true
## 章节结算由 Host 汇总 peer_id；Client 只呈现确认状态，完成信号由 Host 可靠下发。
var _confirmed_peer_ids: Dictionary = {}
var _network_completion_started: bool = false
## 终章 ED 结算页：按 **peer id** 记录已确认的人。
## ⚠ 不能用本页自己的 `_server_confirm` RPC 通道 —— ED 页是运行时创建的场景实例、
## 节点路径两端不保证一致（详见 network_world.gd 的 `holdout_ending_confirm_request` 注释）。
var _ed_confirmed_peers: Dictionary = {}
var _root_control: Control
var _players_box: HBoxContainer
var _clock: Label
var _quote: Label
var _speaker: Label
var _portrait: TextureRect
var _speaker_data: CharacterData
var _roster: Array = []
var _status_label: Label
var _prompt_label: Label
var _music_player: AudioStreamPlayer


func _exit_tree() -> void:
	_set_touch_menu(false)
	if is_instance_valid(_music_player):
		_music_player.stop()
		_music_player.stream = null
	_music_player = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_WHEN_PAUSED
	layer = 100
	if chapter_title.is_empty():
		var director: Node = get_node_or_null("/root/Director")
		## ⚠ current_config 可能指向上一张图已被释放的 DirectorConfig（换图瞬间新配置尚未应用）
		## —— 必须用 Variant 接收 + is_instance_valid 校验，typed 直接赋值会报
		## "Trying to assign invalid previously freed instance"（2026-09-17 进入安全屋报错）。
		var raw_cfg: Variant = director.get("current_config") if director else null
		if raw_cfg != null and is_instance_valid(raw_cfg) and not raw_cfg.chapter_title.is_empty():
			chapter_title = raw_cfg.chapter_title
		else:
			chapter_title = chapter_title_fallback
	## ★读档后不再重复弹章节总结（2026-10-27 用户需求）：读档会重新进入存档所在场景，
	## 结尾安全屋里预置的本节点原本会再弹一次「章节完成」—— 玩家并没有刚打完这一章。
	## 判据由 Global 在 load_from_slot 时记录（只对那一张目标图生效，消费即清）。
	if auto_show and _is_suppressed_by_load():
		auto_show = false
		print("[ChapterSummary] 读档进入，跳过自动弹出章节总结")
	_build_ui()
	if auto_show:
		show_summary()
	else:
		visible = false


## 本次进入是否由「读档」触发、且目标就是本图（见 Global.load_from_slot /
## consume_chapter_summary_suppression）。无 Global 或场景路径未知时按「不抑制」处理。
func _is_suppressed_by_load() -> bool:
	var tree := get_tree()
	if tree == null or MAP_SCENE_QUERY.get_map_root(tree) == null:
		return false
	var scene_path: String = MAP_SCENE_QUERY.get_map_root(tree).scene_file_path
	if scene_path.is_empty():
		return false
	var g: Node = get_node_or_null("/root/Global")
	if g == null or not g.has_method("consume_chapter_summary_suppression"):
		return false
	return bool(g.call("consume_chapter_summary_suppression", scene_path))


func show_summary() -> void:
	visible = true
	_set_touch_menu(true)
	_confirmed.clear()
	_pending_peer_confirmations.clear()
	_pending_remote_confirmations.clear()
	_pending_local_confirmations.clear()
	_confirmed_peer_ids.clear()
	_ed_confirmed_peers.clear()
	_network_completion_started = false
	_finishing = false
	_input_armed = false
	_multiplayer_mode = force_multiplayer_preview or _has_real_multiplayer_session() or Net.is_online_session()
	_required_seats = _collect_required_seats()
	_sync_required_multiplayer_seats()
	_rebuild_player_rows()
	_refresh_status()
	## 客户端：拉 Host 的权威统计（否则四个数值全是 0）。Host 侧是空操作。
	_request_stats_from_host()
	## 过场页（ED）：接上 NetworkWorld 的确认通道（本页节点路径不稳定，不能用自身 RPC）。
	if cutscene_mode and _multiplayer_mode:
		_bind_cutscene_network()
	## Host 必须挂保险丝，防止有人不确认时两端永久卡住。
	if cutscene_mode and _multiplayer_mode and _is_server():
		_start_cutscene_watchdog()
	_play_summary_music()
	if pause_game:
		get_tree().paused = true
	# 避免安全门的同一次确定键被总结页接收。
	get_tree().create_timer(0.35, true).timeout.connect(func(): _input_armed = true)
	if _is_auto_safe_door_test():
		call_deferred("_run_auto_safe_door_summary_test")


func _unhandled_input(event: InputEvent) -> void:
	if not visible or not _input_armed or _finishing:
		return
	if event.is_action_pressed("确定键"):
		get_viewport().set_input_as_handled()
		_confirm_prompt()

func _confirm_prompt() -> void:
	if not visible or not _input_armed or _finishing:
		return
	if cutscene_mode:
		## ★2026-09-27 二审（用户报"ED 里客户端都点不了准备"）：
		## 过场页的确认**不能**走本页自己的 RPC 通道 —— ED 结算页是运行时创建的场景实例
		##（挂在 /root/CampaignEnding/ 下），节点路径两端不保证一致，而 RPC 按**节点路径**
		## 寻址 → 客户端的确认到不了 Host。改走 NetworkWorld 的专用通道
		##（与已跑通的 holdout_ending_request 同节点、同寻址方式），并且**本端先标记**，
		## 保证按下去立刻有"已准备"反馈，不会"点了没反应"。
		if _multiplayer_mode:
			_submit_cutscene_confirmation()
		else:
			_finish_summary()
	elif not _multiplayer_mode:
		_finish_summary()
	else:
		_submit_local_confirmation()


## ── 过场结算页（ED）的全员同步 ────────────────────────────────────────
## 通道：NetworkWorld 的 `request_ending_summary_confirm` →
## `ending_summary_peer_confirmed`（回声）/ `ending_summary_all_confirmed`（收口）。
## 为什么不用本页的 `_server_confirm`：见上面 _unhandled_input 的注释（节点路径不稳定）。
## 保险丝：Host 侧 25s 到点强制收口 —— 不能再让"防卡死"和"要同步"二选一。
const CUTSCENE_CONFIRM_TIMEOUT: float = 25.0


func _submit_cutscene_confirmation() -> void:
	var my_peer: int = _get_local_peer_id()
	if _ed_confirmed_peers.get(my_peer, false):
		return
	_ed_confirmed_peers[my_peer] = true
	## ★先按**网络身份**记账：seat 映射未就绪时 `confirm_seat()` 会早退（seat 不在
	## _required_seats 就 return），只靠它是记不上的 —— 会让自己和别人都少算一人。
	_confirmed_peer_ids[my_peer] = true
	print("[ChapterSummary] ED_CONFIRM_LOCAL peer=%d host=%s" % [my_peer, str(_is_server())])
	## 本端即时反馈：把自己的那一行标成已准备（纯本地，不依赖任何网络往返）。
	var seat: int = _find_seat_owned_by_peer(my_peer)
	if seat < 0:
		seat = Players.active_seat_index
	confirm_seat(seat)
	var world: Node = _find_network_world()
	if world == null:
		return
	if _is_server():
		## ★2026-09-27 实测修复（"客户端看到的准备人数恒少 1"）：
		## Host 自己的确认此前**从未广播给 Client** —— 只在自己这边记账，而 Client 只能
		## 通过回声知道别人的确认（`_ending_confirm_echo.rpc()` 是广播）。于是三个玩家的
		## 会话里：主机准备后客户端显示 0、第二人准备后显示 1…… 永远比真实少一人
		##（少的那一人就是主机）。这里补一次广播，让各端都看到主机的行。
		if world.has_method("announce_ending_summary_peer_confirmed"):
			world.call("announce_ending_summary_peer_confirmed", my_peer)
		_refresh_cutscene_completion()
	elif world.has_method("request_ending_summary_confirm"):
		world.call("request_ending_summary_confirm")


func _bind_cutscene_network() -> void:
	var world: Node = _find_network_world()
	if world == null:
		push_warning("[ChapterSummary] 过场结算页找不到 NetworkWorld，回退为仅 Host 收口")
		return
	if world.has_signal("ending_summary_peer_confirmed") \
			and not world.ending_summary_peer_confirmed.is_connected(_on_ed_peer_confirmed):
		world.connect("ending_summary_peer_confirmed", _on_ed_peer_confirmed)
	if world.has_signal("ending_summary_all_confirmed") \
			and not world.ending_summary_all_confirmed.is_connected(_on_ed_all_confirmed):
		world.connect("ending_summary_all_confirmed", _on_ed_all_confirmed)


func _find_network_world() -> Node:
	var tree := get_tree()
	if tree == null or MAP_SCENE_QUERY.get_map_root(tree) == null:
		return null
	return MAP_SCENE_QUERY.get_map_root(tree).get_node_or_null("NetworkWorld")


func _on_ed_peer_confirmed(peer_id: int) -> void:
	_ed_confirmed_peers[peer_id] = true
	## 先按网络身份记账再刷 UI：`confirm_seat()` 在 seat 映射尚未建立时会早退，
	## 那样这一位的行会一直显示"等待"、计数也少一人（自己/别人都受影响）。
	_confirmed_peer_ids[peer_id] = true
	print("[ChapterSummary] ED_CONFIRM_PEER peer=%d host=%s" % [peer_id, str(_is_server())])
	## Client 收到 Host 的广播 → 别人的行也一起同步。
	var seat: int = _find_seat_owned_by_peer(peer_id)
	if seat >= 0:
		confirm_seat(seat)
	else:
		_rebuild_player_rows()
		_refresh_status()
	if _is_server():
		_refresh_cutscene_completion()


## Host：全员到齐 → 广播收口 + 本端关闭。
func _refresh_cutscene_completion() -> void:
	if not _is_server():
		return
	for peer_id: int in _get_expected_session_peer_ids():
		if not _ed_confirmed_peers.get(peer_id, false):
			return
	print("[ChapterSummary] ED_ALL_CONFIRMED host=%s peers=%s" % [
		str(_is_server()), str(_get_expected_session_peer_ids())])
	var world: Node = _find_network_world()
	if world != null and world.has_method("announce_ending_summary_all_confirmed"):
		world.call("announce_ending_summary_all_confirmed")
	call_deferred("_finish_after_ed_all_confirmed")


func _on_ed_all_confirmed() -> void:
	if _is_server():
		return   ## Host 自己已在 _refresh_cutscene_completion 里收口
	print("[ChapterSummary] ED_ALL_CONFIRMED_RX（Client 收口）")
	call_deferred("_finish_after_ed_all_confirmed")


func _finish_after_ed_all_confirmed() -> void:
	if not is_instance_valid(self) or _finishing:
		return
	_finish_summary()


func _start_cutscene_watchdog() -> void:
	var tree := get_tree()
	if tree == null:
		return
	var timer: SceneTreeTimer = tree.create_timer(CUTSCENE_CONFIRM_TIMEOUT, true)
	timer.timeout.connect(func():
		if not is_instance_valid(self) or _finishing or not visible:
			return
		var missing: Array = []
		for peer_id: int in _get_expected_session_peer_ids():
			if not _ed_confirmed_peers.get(peer_id, false):
				missing.append(peer_id)
		if missing.is_empty():
			return
		push_warning("[ChapterSummary] 过场结算页等待确认超时，强制收口（未确认 peer=%s）" % str(missing))
		var world: Node = _find_network_world()
		if world != null and world.has_method("announce_ending_summary_all_confirmed"):
			world.call("announce_ending_summary_all_confirmed")
		call_deferred("_finish_after_ed_all_confirmed"))


## 客户端拉取 Host 的权威统计 → 结算页数值不再全 0（2026-09-27）。
func _request_stats_from_host() -> void:
	if not _multiplayer_mode:
		return
	var stats_node: Node = get_node_or_null("/root/ChapterStats")
	if stats_node == null:
		return
	if stats_node.has_signal("remote_stats_applied") \
			and not stats_node.remote_stats_applied.is_connected(_on_remote_stats_applied):
		stats_node.connect("remote_stats_applied", _on_remote_stats_applied)
	if stats_node.has_method("request_sync_from_host"):
		stats_node.call("request_sync_from_host")


func _on_remote_stats_applied() -> void:
	if not is_instance_valid(self) or not visible:
		return
	_rebuild_player_rows()
	_refresh_status()


## 供未来联机层或自动化测试直接提交某个座位的确认。
func confirm_seat(seat_index: int) -> void:
	_sync_required_multiplayer_seats()
	if seat_index not in _required_seats or _confirmed.get(seat_index, false):
		return
	_confirmed[seat_index] = true
	seat_confirmed.emit(seat_index)
	_rebuild_player_rows()
	_refresh_status()
	if not _multiplayer_mode and _all_players_confirmed():
		_finish_summary()
	elif _multiplayer_mode and _is_server():
		_try_complete_network_summary()


func _submit_local_confirmation() -> void:
	if multiplayer.has_multiplayer_peer() and not _is_server():
		# 客户端不得上传本地 seat 编号：每台机器的 active_seat_index 不是网络身份。
		_server_confirm.rpc_id(1)
		return
	var local_peer_id := _get_local_peer_id()
	var seat_index := _find_seat_owned_by_peer(local_peer_id)
	if seat_index < 0:
		seat_index = Players.active_seat_index
	_server_confirm_local(seat_index)


func _server_confirm_local(seat_index: int) -> void:
	if seat_index < 0 or _confirmed.get(seat_index, false) or _pending_local_confirmations.has(seat_index):
		return
	var state: PlayerState = Players.get_seat(seat_index)
	var peer_id := state.owner_peer_id if state else 0
	if peer_id <= 0:
		return
	_confirmed_peer_ids[peer_id] = true
	if multiplayer.has_multiplayer_peer():
		# 先可靠广播并留出一个网络轮询窗口；最后一名 Host 确认若立即关闭/释放
		# 总结页，Client 可能永远收不到 Host 的最终确认。
		_broadcast_remote_confirmation(peer_id)
		_pending_local_confirmations[seat_index] = true
		call_deferred("_confirm_local_after_network_flush", seat_index, peer_id)
		return
	confirm_seat(seat_index)
	print("[ChapterSummary] CONFIRM_APPLIED peer=%d seat=%d" % [peer_id, seat_index])


func _confirm_local_after_network_flush(seat_index: int, peer_id: int) -> void:
	var tree := get_tree()
	if not tree:
		_pending_local_confirmations.erase(seat_index)
		return
	await tree.create_timer(0.06, true).timeout
	_pending_local_confirmations.erase(seat_index)
	if not is_instance_valid(self) or _finishing or not visible:
		return
	confirm_seat(seat_index)
	print("[ChapterSummary] CONFIRM_APPLIED peer=%d seat=%d" % [peer_id, seat_index])


func _try_complete_network_summary() -> void:
	if not _multiplayer_mode or not _is_server() or _network_completion_started:
		return
	var expected := _get_expected_session_peer_ids()
	if expected.is_empty():
		return
	for peer_id: int in expected:
		if not _confirmed_peer_ids.get(peer_id, false):
			return
	_network_completion_started = true
	call_deferred("_finish_network_summary_after_flush")


func _finish_network_summary_after_flush() -> void:
	var tree := get_tree()
	if not tree:
		return
	# 让各 Client 先收到自己的确认行，再收到 Host 的最终完成决定。
	await tree.create_timer(0.08, true).timeout
	if not is_instance_valid(self) or _finishing:
		return
	for target_peer_id: int in _get_expected_session_peer_ids():
		if target_peer_id > 1:
			_network_summary_complete.rpc_id(target_peer_id)
	await tree.create_timer(0.08, true).timeout
	if is_instance_valid(self) and not _finishing:
		_finish_summary()


@rpc("authority", "call_remote", "reliable")
func _network_summary_complete() -> void:
	# Host 是唯一完成裁决者；避免 Client 依据场景本地 seat 顺序提前或永久无法结束。
	if _multiplayer_mode and not _is_server():
		_finish_summary()


func _broadcast_remote_confirmation(confirmed_peer_id: int) -> void:
	# 显式逐 peer 发送，避免场景切换后最后一次准备广播漏到 Client。
	for target_peer_id: int in _get_expected_session_peer_ids():
		if target_peer_id > 1:
			_apply_remote_confirmation.rpc_id(target_peer_id, confirmed_peer_id)
	print("[ChapterSummary] CONFIRM_BROADCAST peer=%d targets=%s" % [confirmed_peer_id, str(_get_expected_session_peer_ids())])


@rpc("any_peer", "call_remote", "reliable")
func _server_confirm() -> void:
	if multiplayer.has_multiplayer_peer() and not _is_server():
		return
	var sender_id: int = multiplayer.get_remote_sender_id()
	if sender_id <= 1:
		return
	var seat_index := _find_seat_owned_by_peer(sender_id)
	if seat_index < 0:
		# 可靠 RPC 可以在新场景 NetworkWorld 完成 PlayerState 绑定前抵达。
		# 按真正的网络 peer 暂存，而不是错误地采用客户端本地 seat 编号。
		_pending_peer_confirmations[sender_id] = Time.get_ticks_msec() + 2000
		print("[ChapterSummary] CONFIRM_DEFER peer=%d" % sender_id)
		return
	_server_confirm_local(seat_index)


func _process(_delta: float) -> void:
	if not visible or _finishing:
		return
	_sync_required_multiplayer_seats()
	if _roster != [Players.seat_count(), _required_seats, Players.active_seat_index, _get_expected_session_peer_ids()]:
		_rebuild_player_rows()
		_refresh_status()
	var now := Time.get_ticks_msec()
	if _is_server():
		for value: Variant in _pending_peer_confirmations.keys():
			var peer_id := int(value)
			var seat_index := _find_seat_owned_by_peer(peer_id)
			if seat_index >= 0:
				_pending_peer_confirmations.erase(peer_id)
				print("[ChapterSummary] CONFIRM_RESOLVED peer=%d seat=%d" % [peer_id, seat_index])
				_server_confirm_local(seat_index)
				continue
			if now >= int(_pending_peer_confirmations[peer_id]):
				_pending_peer_confirmations.erase(peer_id)
				push_warning("[ChapterSummary] CONFIRM_TIMEOUT peer=%d，等待玩家状态同步超时" % peer_id)
	else:
		for value: Variant in _pending_remote_confirmations.keys():
			var peer_id := int(value)
			var seat_index := _find_seat_owned_by_peer(peer_id)
			if seat_index >= 0:
				_pending_remote_confirmations.erase(peer_id)
				print("[ChapterSummary] REMOTE_CONFIRM_RESOLVED peer=%d seat=%d" % [peer_id, seat_index])
				confirm_seat(seat_index)
				continue
			if now >= int(_pending_remote_confirmations[peer_id]):
				_pending_remote_confirmations.erase(peer_id)
				push_warning("[ChapterSummary] REMOTE_CONFIRM_TIMEOUT peer=%d，等待玩家状态同步超时" % peer_id)


## 无头回归专用：验证 Client 的准备 RPC 在安全屋新场景 PlayerState 绑定后确实被 Host 接收，
## 并且 Host 的确认广播能回写到 Client。正式运行不会进入该分支。
func _is_auto_safe_door_test() -> bool:
	return "--net-test-safe-door" in OS.get_cmdline_user_args() and _multiplayer_mode


func _run_auto_safe_door_summary_test() -> void:
	var tree := get_tree()
	if not tree:
		return
	if _is_server():
		# 留出 Client 先提交确认的窗口，专门覆盖此前“Client 无法准备”的失败时序。
		await tree.create_timer(1.20, true).timeout
		if visible and not _finishing:
			print("[ChapterSummary] AUTO_HOST_CONFIRM_REQUESTED peer=%d" % _get_local_peer_id())
			_submit_local_confirmation()
	else:
		await tree.create_timer(0.65, true).timeout
		if visible and not _finishing:
			print("[ChapterSummary] AUTO_CLIENT_CONFIRM_REQUESTED peer=%d" % _get_local_peer_id())
			_submit_local_confirmation()


func _get_local_peer_id() -> int:
	var net: Node = get_node_or_null("/root/Net")
	if net and net.has_method("is_online_session") and bool(net.is_online_session()):
		return Net.get_my_peer_id()
	return 1


func _find_seat_owned_by_peer(peer_id: int) -> int:
	if peer_id <= 0:
		return -1
	for seat_index: int in range(Players.seat_count()):
		var state: PlayerState = Players.get_seat(seat_index)
		if state and state.owner_peer_id == peer_id:
			return seat_index
	return -1


@rpc("authority", "call_remote", "reliable")
func _apply_remote_confirmation(peer_id: int) -> void:
	print("[ChapterSummary] REMOTE_CONFIRM_RX peer=%d" % peer_id)
	# 先按网络身份记录，避免广播比新场景 PlayerState/seat 绑定早到时界面仍显示未准备。
	_confirmed_peer_ids[peer_id] = true
	var seat_index := _find_seat_owned_by_peer(peer_id)
	if seat_index >= 0:
		confirm_seat(seat_index)
		return
	# 可靠广播早于本机的新场景 PlayerState 绑定时，保留网络身份并在 _process 重试。
	_pending_remote_confirmations[peer_id] = Time.get_ticks_msec() + 2000
	_rebuild_player_rows()
	_refresh_status()
	print("[ChapterSummary] REMOTE_CONFIRM_DEFER peer=%d" % peer_id)


func _has_real_multiplayer_session() -> bool:
	return multiplayer.has_multiplayer_peer() and multiplayer.get_peers().size() > 0


## ── 安全取「本机是否服务器」（2026-10-11 实测修复）──
## `MultiplayerAPI.is_server()` / `get_unique_id()` 在**没有分配 peer** 时会向引擎打印
## 「No multiplayer peer is assigned. Unable to get unique ID.」（scene_multiplayer.cpp @ get_unique_id）。
## 触发场景：客户端与主机断线（`SERVER_DISCONNECTED` → `Net.leave()` 把 peer 置空）后，
## 本页仍在**安全屋里保持可见**，而 `_process`（PROCESS_MODE_WHEN_PAUSED）每帧执行裸
## `multiplayer.is_server()` → **每帧一条**引擎错误。用户实测日志刷了 29579 行
##（≈8 分钟 × 60fps），报错界面反复弹出。
## 约定：凡本文件取服务器身份一律走这里；无 peer 时按离线语义回退 true
##（Godot 的 OfflineMultiplayerPeer 默认即服务器语义，且单机总结页本就走 Host 分支）。
func _is_server() -> bool:
	if not multiplayer.has_multiplayer_peer():
		return true
	return multiplayer.is_server()


func _collect_required_seats() -> Array[int]:
	var result: Array[int] = []
	if _multiplayer_mode:
		# 仅等待当前网络会话中的玩家；PlayerRegistry 的本地默认座位
		# （owner_peer_id == 0）不是联机参与者，绝不能阻塞章节总结。
		for seat_index: int in range(Players.seat_count()):
			if _is_required_network_seat(seat_index):
				result.append(seat_index)
	else:
		result.append(Players.active_seat_index)
	if result.is_empty() and not _multiplayer_mode:
		result.append(0)
	return result


func _sync_required_multiplayer_seats() -> void:
	if not _multiplayer_mode:
		return
	# 每帧从会话 peer 重建，不保留切图前遗留的默认/断线座位。
	var required: Array[int] = []
	for seat_index: int in range(Players.seat_count()):
		if _is_required_network_seat(seat_index):
			required.append(seat_index)
	required.sort()
	_required_seats = required


func _is_required_network_seat(seat_index: int) -> bool:
	var state: PlayerState = Players.get_seat(seat_index)
	return state != null and state.owner_peer_id in _get_expected_session_peer_ids()


func _get_expected_session_peer_ids() -> Array[int]:
	var net: Node = get_node_or_null("/root/Net")
	if net and net.has_method("get_peer_ids"):
		return net.get_peer_ids()
	return []


func _all_players_confirmed() -> bool:
	_sync_required_multiplayer_seats()
	# 新安全屋 Summary 可能早于 NetworkWorld 完成 PlayerState/seat 重建。
	# 即便 Host 已确认，也必须等每个已握手的连接玩家都绑定到一个 seat，
	# 否则会在 Client 准备包抵达前错误地关闭界面。
	if _multiplayer_mode:
		for peer_id: int in _get_expected_session_peer_ids():
			if _find_seat_owned_by_peer(peer_id) < 0:
				return false
	for seat_index: int in _required_seats:
		if not _confirmed.get(seat_index, false):
			return false
	return true


func _finish_summary() -> void:
	if _finishing:
		return
	_finishing = true
	## 过场模式：Host 关闭时通知其余端一起关闭（没按键的客户端不该卡在这一页）。
	## ★2026-09-28 修复（用户实测：客户端控制台刷 `Node not found: "@CanvasLayer@6334/ChapterSummary"`
	##   与 `Failed to get path from RPC` / `Requested node was not found`）：
	## ED 结算页是**运行时创建**的场景实例，节点路径两端不保证一致，而 RPC 按**节点路径**寻址
	## → 从本节点 `.rpc()` 广播必然在客户端寻址失败。这与 09-27 二审「客户端点不了准备」同一根因，
	## 那一次只改了确认通道，漏掉了这里的收口广播。
	## 改走 NetworkWorld 的稳定通道（与 `_ending_confirm_echo` 同节点、同寻址方式）；
	## `_refresh_cutscene_completion` 已经广播过一次，这里是幂等补发
	##（覆盖 Host 从 watchdog 超时或其它路径关闭的情形）。全部路径都在同一场景内触发，
	## 所以 `_find_network_world()` 此时一定可用。
	if cutscene_mode and multiplayer.has_multiplayer_peer() and _is_server():
		var world: Node = _find_network_world()
		if world != null and world.has_method("announce_ending_summary_all_confirmed"):
			world.call("announce_ending_summary_all_confirmed")
		else:
			push_warning("[ChapterSummary] ED 收口找不到 NetworkWorld，跳过补广播")
	visible = false
	_set_touch_menu(false)
	if _music_player:
		_music_player.stop()
	if pause_game:
		get_tree().paused = false
	summary_finished.emit()
	if _is_auto_safe_door_test():
		var role := "host" if _is_server() else "client"
		print("[ChapterSummary] AUTO_SUMMARY_COMPLETE role=%s" % role)
		var tree := get_tree()
		if _is_server():
			# Host 必须给可靠确认包足够的 flush 时间，随后才结束无头回归。
			tree.create_timer(1.0, true).timeout.connect(func():
				var net: Node = tree.root.get_node_or_null("Net")
				if net and net.has_method("leave"):
					net.leave()
				_finish_auto_test_shutdown(tree)
			)
		else:
			# Client 在收到 Host 最后一份确认并关闭自身总结页后主动退出。
			tree.create_timer(0.12, true).timeout.connect(func():
				var net: Node = tree.root.get_node_or_null("Net")
				if net and net.has_method("leave"):
					net.leave()
				_finish_auto_test_shutdown(tree)
			)
		# 自动回归必须保留节点，避免 queue_free 断开上面的退出计时器。
		return
	queue_free()


## 仅自动安全门回归：先执行真实离局清理，再让音频线程回收播放实例。
## 协程归SceneTree持有，避免总结节点随Session释放后挂起。
static func _finish_auto_test_shutdown(tree: SceneTree) -> void:
	var director: Node = tree.root.get_node_or_null("Director")
	if director != null:
		director.call("_reset_live_combat_state")
		director.call("stop_all_music")
		director.set_process(false)
	var session: Node = tree.root.get_node_or_null("GameSession")
	if session != null:
		session.call("close_session")
		tree.current_scene = null
	await tree.process_frame
	await tree.create_timer(0.15, true).timeout
	tree.quit()


const BOARDS := [
	["common_kills", "一般防卫", "普通感染者击杀", Color("ecbd72")],
	["melee_kills", "格斗专家", "近战击杀", Color("ef9078")],
	["special_kills", "特殊杀手", "特殊感染者击杀", Color("8dd7cd")],
]

func _build_ui() -> void:
	_root_control = Control.new()
	_root_control.name = "SummaryRoot"
	add_child(_root_control)
	_root_control.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var veil := ColorRect.new()
	veil.color = Color("080e12be")
	_root_control.add_child(veil)
	veil.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var content := VBoxContainer.new()
	_root_control.add_child(content)
	content.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	content.offset_left = 48
	content.offset_right = -48
	content.offset_top = 46
	content.offset_bottom = -46
	content.add_theme_constant_override("separation", 16)
	var top := HBoxContainer.new()
	content.add_child(top)
	var title := UI.label(top, "章节完成" if cutscene_mode else "暂时安全了", 48)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_clock = UI.label(top, "", 36, UI.GOLD)
	var detail := UI.label(content, campaign_title + "   /   " + chapter_title, 24, UI.DIM)
	detail.clip_text = true
	_players_box = HBoxContainer.new()
	_players_box.name = "Rankings"
	_players_box.add_theme_constant_override("separation", 18)
	_players_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(_players_box)
	var footer := _card(content)
	var line := HBoxContainer.new()
	footer.add_child(line)
	line.add_theme_constant_override("separation", 22)
	_portrait = _face(line, 96)
	var dialogue := VBoxContainer.new()
	dialogue.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	dialogue.alignment = BoxContainer.ALIGNMENT_CENTER
	line.add_child(dialogue)
	_speaker = UI.label(dialogue, "", 24, UI.GOLD)
	_quote = UI.label(dialogue, "", 24)
	_quote.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_quote.max_lines_visible = 3
	var actions := VBoxContainer.new()
	line.add_child(actions)
	actions.alignment = BoxContainer.ALIGNMENT_CENTER
	_status_label = UI.label(actions, "", 24, UI.DIM)
	_prompt_label = UI.label(actions, "", 24, UI.GOLD)
	_prompt_label.custom_minimum_size.y = 56
	preload("res://script/ui/menu_pointer.gd").hit(_prompt_label, _confirm_prompt)


func _card(parent: Control) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var style := UI.box(Color("101716f5"))
	style.set_content_margin_all(20)
	panel.add_theme_stylebox_override("panel", style)
	parent.add_child(panel)
	return panel


func _face(parent: Control, pixels: int) -> TextureRect:
	var face := TextureRect.new()
	face.custom_minimum_size = Vector2(pixels, pixels)
	face.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	face.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	parent.add_child(face)
	return face


func _rebuild_player_rows() -> void:
	for child in _players_box.get_children():
		_players_box.remove_child(child)
		child.queue_free()
	var peers := _get_expected_session_peer_ids()
	_roster = [Players.seat_count(), _required_seats.duplicate(), Players.active_seat_index, peers]
	_clock.text = "章节用时   " + _format_time(ChapterStats.get_elapsed_seconds())
	var rows: Array[Dictionary] = []
	var local := _get_local_peer_id()
	var speaker: CharacterData
	for i in Players.seat_count():
		var state := Players.get_seat(i)
		if not state or not state.character:
			continue
		var peer := state.owner_peer_id if _multiplayer_mode else 0
		if peer > 0 and not peers.is_empty() and peer not in peers:
			continue
		var mine := peer == local if _multiplayer_mode else i == Players.active_seat_index
		if mine:
			speaker = state.character
		var caption := Net.get_player_name(peer) if peer > 0 else state.get_character_name()
		if _multiplayer_mode and peer <= 0:
			caption += " (AI)"
		rows.append({"caption": caption, "mine": mine, "seat": i,
			"face": state.character.portrait_texture(), "stats": ChapterStats.ranking_stats(peer, i),
			"ready": peer > 0 and _is_peer_confirmed(peer, i)})
	if speaker != _speaker_data or _quote.text.is_empty():
		_speaker_data = speaker
		_portrait.texture = speaker.portrait_texture() if speaker else null
		_speaker.text = speaker.character_name if speaker else "小队"
		_quote.text = "「%s」" % speaker.safehouse_lines.pick_random() if speaker and not speaker.safehouse_lines.is_empty() else "「先喘口气，等大家都准备好了再走。」"
	for board in BOARDS:
		_board(board, rows.duplicate())


func _board(board: Array, rows: Array[Dictionary]) -> void:
	var key: String = board[0]
	var accent: Color = board[3]
	var panel := _card(_players_box)
	panel.name = key
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 10)
	panel.add_child(column)
	UI.label(column, board[1], 36, accent)
	UI.label(column, board[2], 24, UI.DIM)
	var rule := ColorRect.new()
	rule.color = accent
	rule.custom_minimum_size.y = 3
	column.add_child(rule)
	if rows.is_empty():
		UI.label(column, "等待队员资料…", 24)
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var x := int(a.stats.get(key, 0))
		var y := int(b.stats.get(key, 0))
		return a.seat < b.seat if x == y else x > y)
	var previous := -1
	var rank := 0
	for i in rows.size():
		var entry := rows[i]
		var score := int(entry.stats.get(key, 0))
		if score != previous:
			rank = i + 1
			previous = score
		var strip := ColorRect.new()
		strip.color = Color("42534ee0") if entry.mine else Color("090e11b0")
		strip.custom_minimum_size.y = 80
		column.add_child(strip)
		var row := HBoxContainer.new()
		strip.add_child(row)
		row.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		row.offset_left = 10
		row.offset_right = -10
		row.add_theme_constant_override("separation", 10)
		var tint := accent if rank == 1 and score > 0 else UI.PAPER
		UI.label(row, str(rank), 24, tint)
		_face(row, 60).texture = entry.face
		var caption := UI.label(row, entry.caption, 24, tint)
		caption.clip_text = true
		caption.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		caption.tooltip_text = entry.caption
		caption.mouse_filter = Control.MOUSE_FILTER_PASS
		caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		if entry.ready:
			UI.label(row, "已备", 24, GREEN)
		UI.label(row, str(score), 36, tint)


func _is_peer_confirmed(peer_id: int, seat_index: int = -1) -> bool:
	if _confirmed_peer_ids.get(peer_id, false):
		return true
	return seat_index >= 0 and bool(_confirmed.get(seat_index, false))


func _refresh_status() -> void:
	if not _status_label or not _prompt_label:
		return
	if _multiplayer_mode:
		var peer_ids := _get_expected_session_peer_ids()
		var ready_count: int = 0
		if not peer_ids.is_empty():
			for peer_id: int in peer_ids:
				if _is_peer_confirmed(peer_id, _find_seat_owned_by_peer(peer_id)):
					ready_count += 1
		else:
			# 多人预览兼容：真实联机始终以上面的会话 peer 数为准。
			for seat_index: int in _required_seats:
				if _confirmed.get(seat_index, false):
					ready_count += 1
		_status_label.text = "等待所有玩家    %d / %d" % [ready_count, peer_ids.size() if not peer_ids.is_empty() else _required_seats.size()]
		_prompt_label.text = "点击或按确定键准备"
	else:
		_status_label.text = "幸存者已抵达安全屋"
		_prompt_label.text = "点击或按确定键继续"


func _play_summary_music() -> void:
	if not summary_music:
		return
	if not _music_player:
		_music_player = AudioStreamPlayer.new()
		_music_player.name = "SummaryMusic"
		_music_player.bus = &"Music"
		add_child(_music_player)
	_music_player.stop()
	_music_player.stream = summary_music
	_music_player.volume_db = summary_music_volume_db
	_music_player.play()


func _format_time(seconds: float) -> String:
	var total: int = maxi(0, roundi(seconds))
	return "%02d:%02d" % [total / 60, total % 60]


## 地图内的对话/结算也必须切菜单模式；只抬层不切模式会残留战斗键。
func _set_touch_menu(active: bool) -> void:
	var tc: Node = Global.touch_controls()
	if tc == null:
		return
	if active:
		tc.push_menu_overlay(self)
	else:
		tc.pop_menu_overlay(self)
