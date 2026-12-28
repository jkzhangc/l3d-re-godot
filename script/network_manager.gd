extends Node

## ── 架构定位 ──
## 系统：联机连接层 ｜ 层：单例（autoload: Net）
## 联机：Host 权威 v2.1
## 职责：ENet 连接、握手协议、玩家名单与角色表校验、场景 ready 与安全切图协议、
##       网络延迟测量与左下角延迟 HUD；不管理游戏实体。
## 依赖：ENetMultiplayerPeer、UPnP；NetworkWorld 为其场景内搭档

## 主项目联机连接层（Host 权威 v2.1）。
## 只负责 ENet、握手、玩家列表和场景 ready；游戏实体由 NetworkWorld 管理。
##
## 【阅读地图】
## 1. host_game()/join_game()/leave() 管理 ENet 连接的创建与销毁；
## 2. hello → hello_ack 完成协议版本、昵称、角色表同步，handshake_ok 前不允许进入游戏；
## 3. Host 是大厅结构状态的唯一写入者：角色选择请求会经过白名单校验后再广播完整表；
## 4. start_game()/scene_transition_commit()/scene_transition_ack() 用“旧场景静默 → 短暂排空 → 同步换图”
##    的顺序规避 RPC 仍指向已释放 NetworkWorld 节点的竞态；
## 5. _session_player_states 在换图期间保存 Host 权威 PlayerState。具体玩家、敌人和掉落物的
##    生命周期、输入和快照均在场景内的 NetworkWorld 中处理；
## 6. 文件末尾的「网络延迟显示」区块：应用RPC RTT + ENet连接统计 + 左下角常驻HUD。
## 7. 网络会话期间统一接管poll：每阶段先隧道入站再派发RPC，阶段末flush再隧道出站。
##
## 本脚本不模拟战斗，也不相信客户端给出的资源或角色数据；它只维护联机会话的连接级事实。

signal peer_joined(peer_id: int)
signal peer_left(peer_id: int)
signal connection_established
signal connection_failed
signal server_disconnected
signal handshake_completed
signal player_list_changed
## 大厅角色选择是 Host 权威的结构性状态；变更后广播完整表。
signal player_character_list_changed
signal player_character_selection_rejected(reason: String)
## 房间选项只由 Host 写入；Client 与大厅仅投影此状态。
signal room_settings_changed
signal game_scene_ready_received(peer_id: int, scene_path: String)
## 场景内 NetworkWorld 必须在真正换图前立即停止发送 RPC，避免旧节点路径的在途包命中已释放场景。
signal scene_transition_started(scene_path: String)
## UPnP 自动端口映射结果（Host 专用）。映射成功时广播外部地址，
## 大厅 UI 据此提示"把该地址告诉好友"；失败时给出改用内网穿透工具的提示。
## 模组配置不一致（握手阶段拒绝 / 晚加入复核失败）。details 为字段级差异，供大厅显示。
signal mod_mismatch(reason: String, details: Array)
signal upnp_port_mapped(port: int, external_ip: String)
signal upnp_mapping_failed(reason: String)

## v4（2026-11-01）：room_settings / hello_ack 增加 hazard_hurts_players 参数。
## v5（2026-11-02）：`sync_safehouse_dialogue` 增加第 3 页说话人 char_c。
## v6（2026-12-09）：hello/hello_ack 增加 `mod_info`（指纹/顺序/gameplay 标记/API 版本），
## 任一端不一致即拒绝进入；这是入口门禁之后的第二道协议级校验。
const PROTOCOL_VERSION := "l3d_main_v8_lobby"
const DEFAULT_PORT := 27015
const MAX_CLIENTS := 4
## ENet channel 0 保留 reliable；1=玩家热状态，2=敌人/世界热状态。
## 显式申请3个channel，否则自定义RPC channel可能退化为默认流。
const ENET_CHANNEL_COUNT := 3
## 给 LAN 上已发送的 scene-RPC 一小段排空时间；切图时双方仍保留旧 NetworkWorld，随后再同时释放。
const SCENE_TRANSITION_FLUSH_SECONDS := 0.25
## UPnP 端口映射在路由器上显示的描述名。
const UPNP_MAPPING_DESCRIPTION := "nobita-l4d-udp"
const DEFAULT_CHARACTER_PATH := CharacterCatalog.DEFAULT_CHARACTER_PATH
## 模组联机门禁：启用任意模组时**开房与加入同时拒绝**（不提供"以原版加入"）。
## 未引导/未启用模组 = 原版，恒放行；判定集中在 mod_bootstrap，这里只做入口硬拦。
const MOD_BOOTSTRAP = preload("res://script/mod/mod_bootstrap.gd")

var is_host := false
var my_peer_id := 1
var player_name := "玩家"
var handshake_ok := false
## 最近一次被模组门禁拒绝的原因（UI 直读；成功后清空）。空串 = 不是门禁拒绝。
var mod_gate_reason: String = ""
## 房间级运行时选项，不落盘；直接赋值也必须经过 Host 权限校验。
var friendly_fire_enabled: bool = false:
	get:
		return _friendly_fire_enabled
	set(value):
		set_host_friendly_fire_enabled(value)
var _friendly_fire_enabled: bool = false
## 房间设置：地上的**火海 / 酸液**是否伤害玩家（`FirePatch` 的持续伤害）。
## 2026-11-01 用户需求：联机默认**开**（单机的燃烧瓶本来就会烧到自己）；
## 与「友伤」分开 —— 友伤管玩家打玩家，这个只管"站在自己/队友的火里会不会掉血"。
var hazard_hurts_players_enabled: bool = true:
	get:
		return _hazard_hurts_players_enabled
	set(value):
		set_host_hazard_hurts_players_enabled(value)
var _hazard_hurts_players_enabled: bool = true
var active_scene_path := ""
## 当前场景转换的目的入口 ID；由 Host 随转换广播，供 NetworkWorld 放置玩家。
var active_arrival_id := ""
var active_arrival_position: Variant = null
## Host 当前监听的端口（host_game 写入，大厅 UI 展示真实端口而非默认值）。
var active_port := DEFAULT_PORT
## 是否在创建房间时尝试 UPnP 自动端口映射（内网穿透第一步）。大厅 UI 可关闭。
var upnp_enabled := true
var _upnp_mapped_port := 0
## UPnP discover/add_port_mapping 是阻塞调用，全部在工作线程执行；
## 结果经 call_deferred 回主线程后才发信号。leave() 触发的删映射同样异步。
var _upnp_threads: Array[Thread] = []

var _player_names: Dictionary = {}
## peer_id -> CharacterData 资源路径。只接受由本机角色目录生成的白名单项。
var _player_character_paths: Dictionary = {}
var _allowed_character_paths: Dictionary = {} # resource_path -> display name
var _pending_scene_ready: Dictionary = {}
## 安全屋台词：Host 选好的「第 1 页角色 / 第 2 页角色」暂存给 Client。
## 纯字符 id，不走资源传输；Client 收到后由 GameInit 打开台词窗口。
var _pending_safehouse_dialogue: Dictionary = {}
## 切图前由 Client 回传的静默确认。Host 等待此确认后才释放旧场景，
## 防止客户端旧 NetworkWorld 的在途 RPC 命中 Host 已重建的新场景路径。
var _pending_scene_transition_acks: Dictionary = {}
var _scene_transition_serial: int = 0
## 跨地图持续存在的权威玩家数据。只有 Host 写入；客户端仅缓存 Host 快照用于表现。
## 绝不能把这些数据放进 NetworkWorld，因为场景切换会释放 NetworkWorld。
var _session_player_states: Dictionary = {} # peer_id -> PlayerState
var _signals_connected := false

## @trace NET-LAT-P1：所有SceneMultiplayer派发仍在主线程；纯传输按物理/渲染两阶段排空。
const TRANSPORT_TAIL := preload("res://script/network_transport_tail.gd")
var _transport_tail: Node = null
var _tunnel_transport: Node = null
var _transport_pump_active: bool = false
var _transport_polling: bool = false
var _saved_multiplayer_poll: bool = true
var _transport_polls: int = 0
var _transport_last_poll_usec: int = 0
var _transport_max_poll_usec: int = 0
## @trace NET-LAT-P3：诊断显式启用的有界阶段记录；默认无逐帧数组分配。
const TRANSPORT_TRACE_MAX_ROWS: int = 20000
var _transport_trace_enabled: bool = false
var _transport_trace_rows: Array[PackedInt64Array] = []
var _transport_trace_dropped: int = 0
var _late_render_poll_enabled: bool = false

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = -10000
	process_physics_priority = -10000
	# 仅在测到阶段间隙后供A/B诊断；默认不增加业务RPC派发机会。
	_late_render_poll_enabled = "--net-phase-late-render-poll" in OS.get_cmdline_user_args()
	_transport_tail = TRANSPORT_TAIL.new()
	_transport_tail.name = "TransportTail"
	_transport_tail.setup(self)
	add_child(_transport_tail)
	call_deferred("_cache_tunnel_transport")
	# 【回归专用】--net-test-difficulty=N（D2 难度一致性用例）：autoload 启动期覆盖
	# 难度，早于 lobby 的 start_game（难度随开局 RPC 广播）。用法：Host 传目标值，
	# Client 传不同的本地预置值 —— 进图后 Client 断言被 B1 同步覆写为 Host 值，
	# 从而端到端证明难度通道生效（若只写 Client 不写 Host，断言恒假；两边同值则退化
	# 为平凡成立，因此两端必须异值）。正式游戏绝不会带此参数。
	for argument: String in OS.get_cmdline_user_args():
		if argument.begins_with("--net-test-difficulty="):
			Global.selected_difficulty = argument.trim_prefix("--net-test-difficulty=").to_int()
			print("[Net] AUTO_DIFFICULTY_OVERRIDE selected_difficulty=%d" % Global.selected_difficulty)
			break

func has_network() -> bool:
	return multiplayer.multiplayer_peer != null and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer)


## ── 安全取「本机 peer id」（2026-10-03 用户实测报错）──
## `multiplayer.get_unique_id()` 在**没有分配 peer** 时会抛引擎错误
## 「No multiplayer peer is assigned. Unable to get unique ID.」（scene_multiplayer.cpp:529）。
## 触发场景（本项目最可能的一条）：`hello_ack` 是 Client 收到 Host 的**可靠 RPC** ——
## 若玩家在这条包投递**之前**已 `leave()`（断线 / 退回标题 / 取消连接），
## `multiplayer.multiplayer_peer` 已被置 null，但队列里已入队的可靠包仍会执行一次
## → 每执行一次就报一行错（用户截图里连续 6 条）。
## 约定：凡取本机 id 一律走这里；无 peer / 离线时回退 1（Host 与离线的默认 id）。
func get_my_peer_id() -> int:
	if multiplayer == null or multiplayer.multiplayer_peer == null:
		return 1
	if multiplayer.multiplayer_peer is OfflineMultiplayerPeer:
		return 1
	return multiplayer.get_unique_id()

func is_online_session() -> bool:
	return has_network() and handshake_ok

## ── peer 工厂（2026-10-09 用户需求：为将来切换传输层预留）──
## 【为什么收敛到一处】ENet 的创建目前散在 host_game / join_game 两处。将来若要换
## `WebRTCMultiplayerPeer`（零配置穿透）或 `WebSocketMultiplayerPeer`（只走 TCP，穿透免费档
## 全支持），改动若仍散落两处 + 所有调用方，成本会翻倍。收敛到这里后**只改这一个函数**。
## 详细背景与选型对比见 `互联网联机模式策划方案.md` §2.1（A3/A4）与 §7.1。
##
## ⚠ 传输无关的约束（将来换 peer 时必须一并复核）：
##   · 本函数只负责"造出一个未连接的 peer 实例"，**不做 create_server/create_client**；
##     具体连接语义由调用方按各自角色发起（两种 peer 的建连 API 并不相同）。
##   · `MAX_CLIENTS`（人数上限）是 host_game 侧参数，不在此处固化。
func _create_peer() -> MultiplayerPeer:
	return ENetMultiplayerPeer.new()

## ── 模组联机门禁（2026-12-09）──
## 【为什么放在 leave() 之前】leave() 会拆掉当前连接；若先拆再报"不支持模组联机"，
## 玩家会在没有提示的情况下被踢出已有房间。门禁必须在任何副作用之前。
## 返回 ERR_UNAVAILABLE 表示被拒；原因写 `mod_gate_reason` 供大厅直接显示。
func _check_mod_gate(action: String) -> Error:
	var gate: Dictionary = MOD_BOOTSTRAP.net_gate(action)
	if bool(gate.get("ok", true)):
		mod_gate_reason = ""
		return OK
	mod_gate_reason = str(gate.get("reason", "启用模组时暂不支持联机"))
	print("[Net] MOD_GATE_BLOCKED action=%s reason=%s" % [action, mod_gate_reason])
	return ERR_UNAVAILABLE


## 创建 Host（服务器也是本地玩家）。成功后立即建立本机玩家名单和默认角色记录；
## 远端玩家仍须通过 hello 握手才会出现在会话表中。
func host_game(port: int = DEFAULT_PORT, capacity: int = MAX_CLIENTS) -> Error:
	var gate_err: Error = _check_mod_gate("host")
	if gate_err != OK:
		return gate_err
	leave()
	var peer := _create_peer() as ENetMultiplayerPeer
	room_capacity = clampi(capacity, 2, MAX_CLIENTS)
	var err := peer.create_server(port, room_capacity - 1, ENET_CHANNEL_COUNT)
	if err != OK:
		return err
	multiplayer.multiplayer_peer = peer
	is_host = true
	my_peer_id = get_my_peer_id()
	handshake_ok = true
	active_port = port
	_player_names = {my_peer_id: _sanitize_name(player_name)}
	_player_character_paths = {my_peer_id: _get_default_character_path()}
	_session_player_states.clear()
	_connect_multiplayer_signals()
	_start_transport_pump()
	player_list_changed.emit()
	print("[Net] HOST listening port=%d peer_id=%d protocol=%s" % [port, my_peer_id, PROTOCOL_VERSION])
	if upnp_enabled:
		_start_upnp_mapping(port)
	return OK

## 创建 Client 连接。这里只发起 ENet 连接，不代表已进入可游戏状态；
## _on_connected_to_server() 发送 hello，待 hello_ack 后 handshake_ok 才会变为 true。
func join_game(address: String, port: int = DEFAULT_PORT) -> Error:
	var gate_err: Error = _check_mod_gate("join")
	if gate_err != OK:
		return gate_err
	leave()
	var peer := _create_peer() as ENetMultiplayerPeer
	var err := peer.create_client(address.strip_edges(), port, ENET_CHANNEL_COUNT)
	if err != OK:
		return err
	multiplayer.multiplayer_peer = peer
	is_host = false
	my_peer_id = get_my_peer_id()
	handshake_ok = false
	_session_player_states.clear()
	_connect_multiplayer_signals()
	_start_transport_pump()
	print("[Net] CLIENT connecting %s:%d" % [address, port])
	return OK

## 无论连接处于“正在连线 / 已握手 / 已进图”哪一阶段，都将其还原为离线状态。
## 同时清理跨图 PlayerState，避免下一次会话继承上一次 Host 的权威运行时数据。
func leave() -> void:
	_stop_transport_pump()
	_disconnect_multiplayer_signals()
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer = null
	is_host = false
	my_peer_id = 1
	handshake_ok = false
	active_scene_path = ""
	active_arrival_id = ""
	active_arrival_position = null
	room_capacity = MAX_CLIENTS
	room_details.clear()
	ready_peers.clear()
	_chat_time.clear()
	_room_revision = 0
	lobby_locked = false
	_player_names.clear()
	_player_character_paths.clear()
	_pending_scene_ready.clear()
	_pending_scene_transition_acks.clear()
	_scene_transition_serial = 0
	_session_player_states.clear()
	_friendly_fire_enabled = false
	_hazard_hurts_players_enabled = true
	room_settings_changed.emit()
	## 延迟测量一并复位：新会话要重新量，不能沿用上一局残留的数值/界面。
	rtt_ms = -1
	rtt_smooth_ms = -1
	_rtt_samples.clear()
	_peer_rtt_ms.clear()
	_ping_accum = 0.0
	if _ping_layer != null and is_instance_valid(_ping_layer):
		_ping_layer.visible = false
	if _upnp_mapped_port > 0:
		_remove_upnp_mapping_async(_upnp_mapped_port)
		_upnp_mapped_port = 0
	player_list_changed.emit()

# ---------------------------------------------------------------- UPnP 端口映射（内网穿透）

## Host 开局后尝试 UPnP 自动端口映射：在 NAT 路由器上为本机打开 UDP 端口，
## 让公网玩家可以直连。discover()/add_port_mapping() 会阻塞数百毫秒到数秒，
## 必须放进工作线程；结果经 call_deferred 回主线程后才发信号、改状态。
## 路由器不支持 UPnP 或映射被拒绝时，大厅会提示改用 frp/樱花等内网穿透工具。
func _start_upnp_mapping(port: int) -> void:
	_reap_finished_upnp_threads()
	var thread := Thread.new()
	_upnp_threads.append(thread)
	thread.start(_upnp_mapping_worker.bind(port))

func _upnp_mapping_worker(port: int) -> void:
	var upnp := UPNP.new()
	var discover_result: int = upnp.discover()
	var gateway := upnp.get_gateway() if discover_result == OK else null
	if not is_instance_valid(gateway) or not gateway.is_valid_gateway():
		call_deferred("_finish_upnp_mapping", port, false, "未发现支持 UPnP 的路由器（可改用内网穿透工具）")
		return
	var add_result: int = gateway.add_port_mapping(port, port, UPNP_MAPPING_DESCRIPTION, "UDP", 0)
	if add_result != OK:
		call_deferred("_finish_upnp_mapping", port, false, "UPnP 端口映射被拒绝（%s）" % error_string(add_result))
		return
	var external_ip := upnp.query_external_address()
	call_deferred("_finish_upnp_mapping", port, true, external_ip)

func _finish_upnp_mapping(port: int, ok: bool, info: String) -> void:
	if ok:
		_upnp_mapped_port = port
		print("[Net] UPnP 映射成功 UDP %d 外部地址=%s" % [port, info if not info.is_empty() else "未知"])
		upnp_port_mapped.emit(port, info)
	else:
		## ⚠ 用 `print` 不用 `printerr`（2026-10-02）：UPnP 不可用是**很常见的正常情况**
		## （路由器没开 UPnP / 用了内网穿透），`printerr` 会被报错捕获当 ERROR →
		## 玩家一开房就弹「游戏报错了」界面（用户实测反馈）。失败信息走
		## `upnp_mapping_failed` 信号由界面提示，不需要占用"错误"这一级。
		print("[Net] UPnP 映射失败 UDP %d：%s" % [port, info])
		upnp_mapping_failed.emit(info)

## 房间解散/离开时异步删除已建立的映射，避免路由器残留永久转发规则。
func _remove_upnp_mapping_async(port: int) -> void:
	_reap_finished_upnp_threads()
	var thread := Thread.new()
	_upnp_threads.append(thread)
	thread.start(_upnp_remove_worker.bind(port))

func _upnp_remove_worker(port: int) -> void:
	var upnp := UPNP.new()
	if upnp.discover() != OK:
		return
	var gateway := upnp.get_gateway()
	if is_instance_valid(gateway) and gateway.is_valid_gateway():
		gateway.delete_port_mapping(port, "UDP")
		print("[Net] UPnP 已删除 UDP %d 映射" % port)

## 回收已结束的工作线程（Thread 必须被引用防止被 GC，结束后需 wait_to_finish）。
func _reap_finished_upnp_threads() -> void:
	for index: int in range(_upnp_threads.size() - 1, -1, -1):
		var thread: Thread = _upnp_threads[index]
		if thread.is_started() and not thread.is_alive():
			thread.wait_to_finish()
			_upnp_threads.remove_at(index)

func _exit_tree() -> void:
	_stop_transport_pump()
	for thread: Thread in _upnp_threads:
		# started 且已结束 → 直接回收；仍在运行 → 等待收尾（UPnP 调用自带超时）。
		if thread.is_started():
			thread.wait_to_finish()
	_upnp_threads.clear()

func get_player_name(peer_id: int) -> String:
	return str(_player_names.get(peer_id, "玩家%d" % peer_id))

func get_player_names() -> Dictionary:
	return _player_names.duplicate()

func get_player_character_path(peer_id: int) -> String:
	return str(_player_character_paths.get(peer_id, ""))


func get_player_character_paths() -> Dictionary:
	return _player_character_paths.duplicate()


func get_character_display_name(character_path: String) -> String:
	_ensure_character_whitelist()
	return str(_allowed_character_paths.get(character_path, "未选择"))


func get_available_character_paths() -> Array[String]:
	_ensure_character_whitelist()
	var paths: Array[String] = []
	for value: Variant in _allowed_character_paths.keys():
		paths.append(str(value))
	paths.sort()
	return paths


func are_all_players_character_selected() -> bool:
	if _player_names.is_empty():
		return false
	for value: Variant in _player_names.keys():
		if get_player_character_path(int(value)).is_empty():
			return false
	return true


## UI 只能调用这个入口：Client 发请求，Host 在本地执行同一套验证。
func request_local_character_selection(character_path: String) -> bool:
	if not handshake_ok:
		return false
	if is_host:
		return _apply_host_character_selection(my_peer_id, character_path, false)
	request_character_selection.rpc_id(1, character_path)
	return true


func get_peer_ids() -> Array[int]:
	var result: Array[int] = []
	for key: Variant in _player_names.keys():
		result.append(int(key))
	result.sort()
	return result

func get_session_player_state(peer_id: int) -> PlayerState:
	return _session_player_states.get(peer_id) as PlayerState


func set_session_player_state(peer_id: int, state: PlayerState) -> void:
	if peer_id <= 0 or not state:
		return
	_session_player_states[peer_id] = state


func remove_session_player_state(peer_id: int) -> void:
	_session_player_states.erase(peer_id)

# ---------------------------------------------------------------- 房间设置

## 离线预选由大厅保存；必须先 host_game 成功，再调用本入口应用到房间。
func set_host_friendly_fire_enabled(enabled: bool) -> bool:
	if not is_host or not is_online_session():
		return false
	_apply_room_settings(enabled, _hazard_hurts_players_enabled)
	if not multiplayer.get_peers().is_empty():
		room_settings.rpc(_friendly_fire_enabled, _hazard_hurts_players_enabled)
	return true


## 房间设置：火焰 / 酸液要不要伤玩家（同上，Host 权威，Client 只投影）。
func set_host_hazard_hurts_players_enabled(enabled: bool) -> bool:
	if not is_host or not is_online_session():
		return false
	_apply_room_settings(_friendly_fire_enabled, enabled)
	if not multiplayer.get_peers().is_empty():
		room_settings.rpc(_friendly_fire_enabled, _hazard_hurts_players_enabled)
	return true


func _apply_room_settings(friendly_fire: bool, hazard_hurts_players: bool = true) -> void:
	if _friendly_fire_enabled == friendly_fire \
			and _hazard_hurts_players_enabled == hazard_hurts_players:
		return
	_friendly_fire_enabled = friendly_fire
	_hazard_hurts_players_enabled = hazard_hurts_players
	room_settings_changed.emit()


@rpc("authority", "call_remote", "reliable")
func room_settings(friendly_fire: bool, hazard_hurts_players: bool) -> void:
	## 已离房的在途包不得恢复上一房间选项；本地直调也不能绕过 Host 权威。
	if not has_network() or is_host or multiplayer.get_remote_sender_id() != 1:
		return
	_apply_room_settings(friendly_fire, hazard_hurts_players)


# ---------------------------------------------------------------- handshake

## 本机握手载荷：未引导/原版 = 空指纹 + 空顺序。
func _mod_handshake_info() -> Dictionary:
	return MOD_BOOTSTRAP.handshake_payload()


## 握手比对并广播差异。返回 true = 不一致（调用方必须断开/离房）。
## 【为什么两端都比】只靠 Host 拒绝，客户端会停在"已连接但永远不握手"的黑屏；
## 只靠 Client 拒绝，Host 会留下一个幽灵玩家位。两端各判一次，失败原因都进 `mod_gate_reason`。
func _reject_mod_mismatch(peer_id: int, mod_info: Dictionary) -> bool:
	var result: Dictionary = MOD_BOOTSTRAP.compare_handshake(null, mod_info)
	if bool(result.get("ok", false)):
		return false
	var reason: String = str(result.get("reason", "模组配置不一致"))
	var details: Array = result.get("mismatches", [])
	mod_gate_reason = reason
	printerr("[Net] MOD_MISMATCH peer=%d reason=%s" % [peer_id, reason])
	mod_mismatch.emit(reason, details)
	return true


## Client → Host 的首个握手包。Host 从 RPC sender 取得 peer_id，而非相信客户端自报身份；
## 版本、昵称或模组配置不合规时不把该连接写入玩家列表。
@rpc("any_peer", "call_remote", "reliable")
func hello(version: String, name: String, mod_info: Dictionary = {}) -> void:
	if not is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1:
		return
	if version != PROTOCOL_VERSION:
		printerr("[Net] reject peer=%d protocol=%s expected=%s" % [sender, version, PROTOCOL_VERSION])
		multiplayer.disconnect_peer(sender)
		return
	if _reject_mod_mismatch(sender, mod_info):
		multiplayer.disconnect_peer(sender)
		return
	if _player_names.has(sender):
		return
	if not _lobby_open() or _player_names.size() >= room_capacity:
		multiplayer.disconnect_peer(sender)
		return
	_player_names[sender] = _sanitize_name(name)
	print("[Net] HANDSHAKE_OK peer=%d name=%s" % [sender, _player_names[sender]])
	hello_ack.rpc_id(sender, PROTOCOL_VERSION, _player_names.duplicate(), _player_character_paths.duplicate(), _friendly_fire_enabled, _hazard_hurts_players_enabled, _mod_handshake_info())
	player_list.rpc(_player_names.duplicate())
	player_character_list.rpc(_player_character_paths.duplicate())
	player_list_changed.emit()
	_publish_lobby()
	_relay_line("", get_player_name(sender) + " 加入了房间")
	handshake_completed.emit()

## Host → Client 的握手确认。完整名单和角色路径表是大厅 UI 的只读投影；
## Client 不得直接修改它们，任何选择都必须回到 request_character_selection() 请求。
@rpc("authority", "call_remote", "reliable")
func hello_ack(version: String, names: Dictionary, character_paths: Dictionary,
		friendly_fire: bool, hazard_hurts_players: bool = true,
		mod_info: Dictionary = {}) -> void:
	if not has_network() or is_host or multiplayer.get_remote_sender_id() != 1:
		return
	if version != PROTOCOL_VERSION:
		printerr("[Net] bad handshake ack protocol=%s" % version)
		leave()
		return
	if _reject_mod_mismatch(1, mod_info):
		leave()
		return
	handshake_ok = true
	_player_names = names.duplicate()
	_player_character_paths = character_paths.duplicate()
	my_peer_id = get_my_peer_id()
	_apply_room_settings(friendly_fire, hazard_hurts_players)
	print("[Net] HANDSHAKE_OK client peer=%d players=%d" % [my_peer_id, _player_names.size()])
	player_list_changed.emit()
	player_character_list_changed.emit()
	handshake_completed.emit()

@rpc("authority", "call_remote", "reliable")
func player_list(names: Dictionary) -> void:
	_player_names = names.duplicate()
	player_list_changed.emit()


## Client → Host 的角色选择意图。character_path 只是“候选键”，Host 会以本地目录产生的
## _allowed_character_paths 白名单复核，随后通过 player_character_list 广播最终事实。
@rpc("any_peer", "call_remote", "reliable")
func request_character_selection(character_path: String) -> void:
	if not is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _player_names.has(sender):
		return
	_apply_host_character_selection(sender, character_path, true)


@rpc("authority", "call_remote", "reliable")
func player_character_list(character_paths: Dictionary) -> void:
	_player_character_paths = character_paths.duplicate()
	player_character_list_changed.emit()


@rpc("authority", "call_remote", "reliable")
func character_selection_rejected(reason: String) -> void:
	player_character_selection_rejected.emit(reason)


func _apply_host_character_selection(peer_id: int, character_path: String, notify_requester: bool) -> bool:
	if not is_host or not _lobby_open() or not _player_names.has(peer_id):
		return false
	_ensure_character_whitelist()
	if not _allowed_character_paths.has(character_path):
		_reject_character_selection(peer_id, "角色无效或当前不可用", notify_requester)
		return false
	## 允许多个 peer 选择同一个白名单角色；仍由 Host 写入并广播完整角色表。
	ready_peers.erase(peer_id)
	_player_character_paths[peer_id] = character_path
	print("[Net] CHARACTER_SELECTED peer=%d character=%s" % [peer_id, character_path])
	player_character_list_changed.emit()
	if has_network() and not multiplayer.get_peers().is_empty():
		player_character_list.rpc(_player_character_paths.duplicate())
	_publish_lobby()
	_relay_line("", get_player_name(peer_id) + " 选择了 " + get_character_display_name(character_path))
	return true


func _reject_character_selection(peer_id: int, reason: String, notify_requester: bool) -> void:
	print("[Net] CHARACTER_SELECT_REJECT peer=%d reason=%s" % [peer_id, reason])
	if notify_requester and peer_id > 1 and has_network():
		character_selection_rejected.rpc_id(peer_id, reason)
	elif peer_id == my_peer_id:
		player_character_selection_rejected.emit(reason)


func invalidate_character_whitelist() -> void:
	_allowed_character_paths.clear()


func _ensure_character_whitelist() -> void:
	if not _allowed_character_paths.is_empty():
		return
	## 必须与单人角色选择共用目录：Host 白名单是客户端选择请求的唯一权威来源。
	for character: CharacterData in CharacterCatalog.load_available_characters():
		_allowed_character_paths[character.resource_path] = character.character_name
	if _allowed_character_paths.is_empty():
		push_error("[Net] 角色白名单为空；请检查 CharacterCatalog 的正式角色资源")


func _get_default_character_path() -> String:
	_ensure_character_whitelist()
	if _allowed_character_paths.has(DEFAULT_CHARACTER_PATH):
		return DEFAULT_CHARACTER_PATH
	var paths := get_available_character_paths()
	return paths[0] if not paths.is_empty() else ""

# ---------------------------------------------------------------- scene lifecycle

## ── 安全屋台词（2026-10-30 用户定稿）──
## 多人时台词由 **Host 决定**：Host 为第 1/2/3 页**各抽一次**说话人（允许重复），
## 把三个角色 id 经本 RPC 广播；Client 只按 id 查本地同款 CharacterData 资源。
## 只传 id、不传资源，符合联机白名单铁律。
@rpc("authority", "call_remote", "reliable")
func sync_safehouse_dialogue(key: String, char_a: String, char_b: String, char_c: String) -> void:
	if is_host:
		return
	_pending_safehouse_dialogue = {"key": key, "a": char_a, "b": char_b, "c": char_c}
	print("[Net] SAFEHOUSE_DIALOGUE_SYNC %s a=%s b=%s c=%s" % [key, char_a, char_b, char_c])


## Client：取走本图 Host 选好的台词角色（没有则返回空字典）。
## 必须先于显示调用；取走即清空，避免同一场景重复打开时复用旧选择。
func take_pending_safehouse_dialogue(key: String) -> Dictionary:
	if str(_pending_safehouse_dialogue.get("key", "")) != key:
		return {}
	var out: Dictionary = _pending_safehouse_dialogue
	_pending_safehouse_dialogue = {}
	return out


## Host 发起开局的第一阶段：通知两端旧场景中的 NetworkWorld 立即停止业务 RPC。
## 真正的 change_scene 被延后到双方 scene_transition_ack 均到达之后。
@rpc("authority", "call_local", "reliable")
func start_game(scene_path: String, arrival_id: String = "", arrival_position: Variant = null,
		difficulty: int = -1, friendly_fire: Variant = null, hazard_hurts_players: Variant = null) -> void:
	if not is_online_session() or (not is_host and multiplayer.get_remote_sender_id() != 1):
		return
	## 加载画面：Host/Client 在旧场景里立刻亮起，直到新场景 NetworkWorld 确认全场 ready。
	Global.show_loading_screen()
	## ★2026-11-03 用户实测「进入游戏后多人模式 BGM 还会继续播放」：
	## 大厅 BGM 是 autoload 播放器（跨场景不中断），单人路径在 difficulty_select 里停了，
	## **联机开局没有对应收尾** —— 于是 Advertise Rhythmic Passage 一路播进游戏。
	## 放在 start_game（含 host/client、含内部切图）里停：内部切图时本就没在播，幂等无副作用。
	Global.stop_lobby_music()
	## 未携带设置的内部切图沿用已可靠同步的会话值，不能退回默认关闭。
	## 2026-11-01：新增 hazard_hurts_players（火焰/酸液伤玩家）；两个都按"带了才覆盖"处理，
	## 只带友伤时不能把火海开关顺手冲回默认值。
	if friendly_fire is bool or hazard_hurts_players is bool:
		_apply_room_settings(
			friendly_fire if friendly_fire is bool else _friendly_fire_enabled,
			hazard_hurts_players if hazard_hurts_players is bool else _hazard_hurts_players_enabled)
	## 存**规范形式**（uid:// → res://），与 current_scene.scene_file_path 同口径，
	## 避免"安全门发 uid、客户端报路径"这类混用（2026-09-25 安全屋不同步的根因）。
	active_scene_path = canonical_scene_path(scene_path)
	active_arrival_id = arrival_id.strip_edges()
	active_arrival_position = arrival_position if arrival_position is Vector2 else null
	# P0-B1 难度同步：Host 把 selected_difficulty 随开局 RPC 广播，Client 写入本地 Global，
	# 两端难度倍率（hp/damage/intensity）才能一致。-1 = 不覆盖（lobby 等未选难度的调用）。
	if difficulty >= 0:
		if Global.selected_difficulty != difficulty:
			print("[Net] DIFFICULTY_SYNC %d -> %d" % [Global.selected_difficulty, difficulty])
		Global.selected_difficulty = difficulty
	_scene_transition_serial += 1
	var transition_serial := _scene_transition_serial
	_pending_scene_transition_acks.clear()
	_pending_safehouse_dialogue.clear()
	## 第一阶段：双方保留旧场景，但立即令旧 NetworkWorld 静默。
	## Client 只能确认静默，不能自行提前切图；否则 Host 先后顺序不同仍会让旧 RPC 打到已释放的节点路径。
	scene_transition_started.emit(scene_path)
	print("[Net] START_GAME %s arrival=%s serial=%d (flush=%.2fs)" % [scene_path, active_arrival_id, transition_serial, SCENE_TRANSITION_FLUSH_SECONDS])
	if is_host:
		call_deferred("_host_commit_scene_transition", scene_path, active_arrival_id, active_arrival_position, transition_serial)
	else:
		scene_transition_ack.rpc_id(1, transition_serial, scene_path)


func _host_commit_scene_transition(scene_path: String, arrival_id: String, arrival_position: Variant, transition_serial: int) -> void:
	if not is_inside_tree():
		return
	var tree := get_tree()
	if not tree:
		return
	var deadline := Time.get_ticks_msec() + 900
	while is_inside_tree() and transition_serial == _scene_transition_serial and not _have_all_scene_transition_acks():
		if Time.get_ticks_msec() >= deadline:
			print("[Net] SCENE_TRANSITION_ACK_TIMEOUT serial=%d acked=%d expected=%d" % [transition_serial, _pending_scene_transition_acks.size(), multiplayer.get_peers().size()])
			break
		await tree.create_timer(0.02).timeout
	if not is_inside_tree() or transition_serial != _scene_transition_serial:
		return
	## 第二阶段：同一个可靠 RPC 让所有同意静默的 peer 一起开始短暂 flush 后再释放旧场景。
	print("[Net] SCENE_TRANSITION_COMMIT serial=%d" % transition_serial)
	scene_transition_commit.rpc(scene_path, arrival_id, arrival_position, transition_serial)


## Host 广播切图提交。serial 使迟到的旧轮次 ACK/commit 无法影响当前场景切换。
@rpc("authority", "call_local", "reliable")
func scene_transition_commit(scene_path: String, arrival_id: String, arrival_position: Variant, transition_serial: int) -> void:
	if transition_serial != _scene_transition_serial \
			or not scene_identity_matches(scene_path, active_scene_path) \
			or arrival_id != active_arrival_id:
		return
	active_arrival_position = arrival_position if arrival_position is Vector2 else null
	call_deferred("_change_scene_after_flush", scene_path, transition_serial)


func _change_scene_after_flush(scene_path: String, transition_serial: int) -> void:
	if not is_inside_tree():
		return
	var tree := get_tree()
	if not tree:
		return
	await tree.create_timer(SCENE_TRANSITION_FLUSH_SECONDS).timeout
	if not is_inside_tree() or transition_serial != _scene_transition_serial:
		return
	_change_scene_safely(scene_path)


@rpc("any_peer", "call_remote", "reliable")
func scene_transition_ack(transition_serial: int, scene_path: String) -> void:
	if not is_host or transition_serial != _scene_transition_serial \
			or not scene_identity_matches(scene_path, active_scene_path):
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _player_names.has(sender):
		return
	_pending_scene_transition_acks[sender] = true
	print("[Net] SCENE_TRANSITION_ACK peer=%d serial=%d" % [sender, transition_serial])


func _have_all_scene_transition_acks() -> bool:
	if not multiplayer.has_multiplayer_peer():
		return true
	for peer_id: int in multiplayer.get_peers():
		if not _pending_scene_transition_acks.get(peer_id, false):
			return false
	return true

func request_scene_change(scene_path: String, arrival_id: String = "", arrival_position: Variant = null) -> void:
	## 游戏内场景切换入口：联机时由 Host 广播，客户端只向 Host 请求。
	if scene_path.is_empty() or not ResourceLoader.exists(scene_path):
		printerr("[Net] CHANGE_SCENE_INVALID path=%s" % scene_path)
		return
	if not is_online_session():
		Global.show_loading_screen()
		Global.set_pending_arrival(scene_path, arrival_id, arrival_position)
		call_deferred("_change_scene_safely", scene_path)
		return
	if is_host:
		start_game.rpc(scene_path, arrival_id, arrival_position, Global.selected_difficulty, friendly_fire_enabled, hazard_hurts_players_enabled)
	else:
		request_scene_change_rpc.rpc_id(1, scene_path, arrival_id, arrival_position)

@rpc("any_peer", "call_remote", "reliable")
func request_scene_change_rpc(scene_path: String, arrival_id: String = "", arrival_position: Variant = null) -> void:
	if not is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _player_names.has(sender):
		return
	if scene_path.is_empty() or not ResourceLoader.exists(scene_path):
		printerr("[Net] CHANGE_SCENE_INVALID peer=%d path=%s" % [sender, scene_path])
		return
	print("[Net] SCENE_CHANGE_REQUEST peer=%d path=%s arrival=%s" % [sender, scene_path, arrival_id])
	start_game.rpc(scene_path, arrival_id, arrival_position, Global.selected_difficulty, friendly_fire_enabled, hazard_hurts_players_enabled)

func _change_scene_safely(scene_path: String) -> void:
	var session_script: Script = load("res://script/flow/game_session.gd") as Script
	var err: Error = session_script.request_map(get_tree(), scene_path)
	if err != OK:
		printerr("[Net] CHANGE_SCENE_FAILED path=%s error=%s" % [scene_path, error_string(err)])
		Global.hide_loading_screen()

## ── 场景身份比较（2026-09-25）──────────────────────────────────────────────
## 同一张场景在两端可能以两种形式出现：**.tscn 里 Godot 4.4+ 默认把场景引用存成 `uid://…`**
## （安全门这类作者摆的节点就是这么存的），而 `current_scene.scene_file_path` **永远是
## `res://…` 路径**。直接比字符串会把"同一张图"判成不同图。
##
## 实测（用户 2026-09-25 日志，第二关结尾安全屋）：
##   [Net] SCENE_TRANSITION_QUIET current=res://…/突袭-第二关-学校内部.tscn target=uid://brbcwrrdswh2l
##   [Net] ignore scene-ready peer=1619477033 path=res://…/突袭-第二关-结尾安全屋.tscn expected=uid://brbcwrrdswh2l
## → Host 直接丢掉客户端的就绪上报 → 客户端永远等不到初始世界快照
##   （表现：客户端看到主机"卡在原地踏步"、掉落物/敌人不同步）。
##
## 规范化方向统一取 **res:// 路径**（能解析出路径时）；解析不出来就原样返回 —— 不引入新的失败模式。
func canonical_scene_path(path_or_uid: String) -> String:
	if path_or_uid.is_empty() or not path_or_uid.begins_with("uid://"):
		return path_or_uid
	var uid: int = ResourceUID.text_to_id(path_or_uid)
	if uid == ResourceUID.INVALID_ID:
		return path_or_uid
	var resolved := ResourceUID.get_id_path(uid)
	return resolved if not resolved.is_empty() else path_or_uid


## 两张"场景标识"是否指同一张图（uid:// 与 res:// 视为等价）。
func scene_identity_matches(a: String, b: String) -> bool:
	if a == b:
		return true
	if a.is_empty() or b.is_empty():
		return false
	return canonical_scene_path(a) == canonical_scene_path(b)


## Client/Host 的新场景 NetworkWorld 准备好后上报。Host 以该记录决定何时发送初始世界快照，
## 防止 RPC 先于接收端节点创建而丢失。
@rpc("any_peer", "call_remote", "reliable")
func report_game_scene_ready(scene_path: String) -> void:
	if not is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _player_names.has(sender):
		return
	if not scene_identity_matches(scene_path, active_scene_path):
		printerr("[Net] ignore scene-ready peer=%d path=%s expected=%s" % [sender, scene_path, active_scene_path])
		return
	_pending_scene_ready[sender] = scene_path
	game_scene_ready_received.emit(sender, scene_path)

func take_pending_scene_ready(scene_path: String) -> Array[int]:
	var result: Array[int] = []
	for value: Variant in _pending_scene_ready.keys():
		var peer_id := int(value)
		if scene_identity_matches(str(_pending_scene_ready[value]), scene_path):
			result.append(peer_id)
			_pending_scene_ready.erase(value)
	return result

func clear_pending_scene_ready(peer_id: int) -> void:
	_pending_scene_ready.erase(peer_id)

# ---------------------------------------------------------------- signals

func _connect_multiplayer_signals() -> void:
	if _signals_connected:
		return
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	_signals_connected = true

func _disconnect_multiplayer_signals() -> void:
	if not _signals_connected:
		return
	if multiplayer.connected_to_server.is_connected(_on_connected_to_server):
		multiplayer.connected_to_server.disconnect(_on_connected_to_server)
	if multiplayer.connection_failed.is_connected(_on_connection_failed):
		multiplayer.connection_failed.disconnect(_on_connection_failed)
	if multiplayer.server_disconnected.is_connected(_on_server_disconnected):
		multiplayer.server_disconnected.disconnect(_on_server_disconnected)
	if multiplayer.peer_connected.is_connected(_on_peer_connected):
		multiplayer.peer_connected.disconnect(_on_peer_connected)
	if multiplayer.peer_disconnected.is_connected(_on_peer_disconnected):
		multiplayer.peer_disconnected.disconnect(_on_peer_disconnected)
	_signals_connected = false

func _on_connected_to_server() -> void:
	print("[Net] TRANSPORT_CONNECTED")
	hello.rpc_id(1, PROTOCOL_VERSION, _sanitize_name(player_name), _mod_handshake_info())
	connection_established.emit()

func _on_connection_failed() -> void:
	printerr("[Net] CONNECTION_FAILED")
	leave()
	connection_failed.emit()

func _on_server_disconnected() -> void:
	printerr("[Net] SERVER_DISCONNECTED")
	leave()
	server_disconnected.emit()

func _on_peer_connected(peer_id: int) -> void:
	if is_host:
		print("[Net] PEER_CONNECTED peer=%d" % peer_id)
		peer_joined.emit(peer_id)

func _on_peer_disconnected(peer_id: int) -> void:
	if not is_host:
		return
	var former_name := str(_player_names.get(peer_id, ""))
	ready_peers.erase(peer_id)
	_chat_time.erase(peer_id)
	_player_names.erase(peer_id)
	if not former_name.is_empty():
		_relay_line.call_deferred("", former_name + " 离开了房间")
	_player_character_paths.erase(peer_id)
	_pending_scene_ready.erase(peer_id)
	_pending_scene_transition_acks.erase(peer_id)
	remove_session_player_state(peer_id)
	print("[Net] PEER_DISCONNECTED peer=%d" % peer_id)
	player_list_changed.emit()
	player_character_list_changed.emit()
	# ENet 刚触发断线时，其余连接也可能正处于关闭事件队列中；延后一帧，只对仍可用的连接广播。
	call_deferred("_broadcast_player_list_after_peer_left")
	peer_left.emit(peer_id)


func _broadcast_player_list_after_peer_left() -> void:
	_publish_lobby()
	if not is_host or not has_network() or multiplayer.get_peers().is_empty():
		return
	player_list.rpc(_player_names.duplicate())
	player_character_list.rpc(_player_character_paths.duplicate())


## 大厅状态只由房主写入。版本号使换图前发出的准备请求不能确认新战役。
signal lobby_changed
signal lobby_line(sender: String, message: String)
var room_capacity := MAX_CLIENTS
var room_details := {}
var ready_peers := {}
var lobby_locked := false
var _room_revision := 0
var _chat_time := {}

func configure_lobby(room: String, scene: String, label: String) -> void:
	if not is_host or not _lobby_open():
		return
	var data := {"name":room.strip_edges().left(32), "scene":scene, "chapter":label,
		"difficulty":Global.selected_difficulty, "modifiers":Global.horde_modifiers_snapshot(),
		"friendly":friendly_fire_enabled, "hazard":hazard_hurts_players_enabled}
	if room_details == data:
		return
	room_details = data
	_room_revision += 1
	ready_peers.clear()
	_publish_lobby()
	_relay_line("", "房间设置已更新  ·  " + label + "，请确认准备")

func _lobby_open() -> bool:
	return is_online_session() and active_scene_path.is_empty() and not lobby_locked

func _publish_lobby() -> void:
	if not is_host or not _lobby_open():
		return
	if not multiplayer.get_peers().is_empty():
		lobby_snapshot.rpc(room_details, room_capacity, ready_peers, _room_revision)
	lobby_changed.emit()

@rpc("authority", "call_remote", "reliable")
func lobby_snapshot(data: Dictionary, capacity: int, ready: Dictionary, revision: int) -> void:
	if not _lobby_open() or is_host or multiplayer.get_remote_sender_id() != 1:
		return
	room_details = data.duplicate(true)
	room_capacity = capacity
	ready_peers = ready.duplicate()
	_room_revision = revision
	lobby_changed.emit()

func all_guests_ready() -> bool:
	if not are_all_players_character_selected():
		return false
	for id in _player_names:
		if id != 1 and not ready_peers.get(id, false):
			return false
	return true

func set_local_ready(value: bool) -> void:
	if _lobby_open() and not is_host and not get_player_character_path(get_my_peer_id()).is_empty():
		request_lobby_ready.rpc_id(1, value, _room_revision)

@rpc("any_peer", "call_remote", "reliable")
func request_lobby_ready(value: bool, revision: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if not is_host or not _lobby_open() or id <= 1 or revision != _room_revision:
		return
	if not _player_names.has(id) or get_player_character_path(id).is_empty() or ready_peers.get(id, false) == value:
		return
	ready_peers[id] = value
	_publish_lobby()
	_relay_line("", get_player_name(id) + (" 已准备" if value else " 取消了准备"))

func chat(text: String) -> void:
	if not _lobby_open():
		return
	if is_host:
		_accept_chat(1, text)
	else:
		request_chat.rpc_id(1, text.left(160))

@rpc("any_peer", "call_remote", "reliable")
func request_chat(text: String) -> void:
	if is_host:
		_accept_chat(multiplayer.get_remote_sender_id(), text)

func _accept_chat(id: int, text: String) -> void:
	if not _lobby_open() or not _player_names.has(id):
		return
	var body := text.left(160).replace("\n", " ").replace("\r", " ").strip_edges()
	var now := Time.get_ticks_msec()
	if body.is_empty() or now - int(_chat_time.get(id, -500)) < 350:
		return
	_chat_time[id] = now
	_relay_line(get_player_name(id), body)

func _relay_line(sender: String, body: String) -> void:
	if not is_host or not _lobby_open():
		return
	lobby_line.emit(sender, body)
	if not multiplayer.get_peers().is_empty():
		receive_chat.rpc(sender, body)

@rpc("authority", "call_remote", "reliable")
func receive_chat(sender: String, body: String) -> void:
	if _lobby_open() and not is_host and multiplayer.get_remote_sender_id() == 1:
		lobby_line.emit(sender, body)


func _sanitize_name(value: String) -> String:
	var result := value.replace("\n", " ").replace("\r", " ").strip_edges()
	if result.is_empty():
		return "玩家"
	return result.left(16)


# ═══════════════════════════════════════
# 网络延迟显示（左下角，2026-09-30 用户需求）
# ═══════════════════════════════════════
##
## 【测量口径】RPC往返包含应用调度与可靠队列；ENet连接RTT可另从
## ENetMultiplayerPeer.get_peer(id).get_statistic(PEER_ROUND_TRIP_TIME)读取。
## 两者都不是单独到云端的线路ping。保留现有HUD口径，诊断接口并列输出。
##
## 【协议】非主机每 `PING_INTERVAL` 秒发一次：
##     `net_ping(本机单调毫秒, 我上一次测到的 RTT)`
##   · 主机收到后**原样回传**该毫秒（`net_pong`），并把对方上报的 RTT 记进
##     `_peer_rtt_ms` —— 于是主机**不用自己发起**就知道每条连接的延迟，显示"最差的一条"。
##   · 发起方收到回传后用 `Time.get_ticks_msec() - 回传值` 得到**往返**延迟。
##   ⚠ 两端 `Time.get_ticks_msec()` 的零点不同，所以**绝不做跨机时间比较** ——
##     该值只被原样送回发起方、由发起方自己相减，天生免疫时钟不同步。
##
## 【显示口径】按游戏惯例显示**往返** RTT（= 常说的 ping），单位 ms：
##   Client → `延迟 42ms`（自己到主机）；Host → `最差 87ms`（各 Client 里最差的一条）。
##   还没测到 → `延迟 —`。
##
## 【为什么挂在 Net 上】联机 RTT 是**跨场景**的状态（大厅 → 各张地图），
## 而 NetworkWorld 每张图都会重建；且 RPC 需要两端同路径的节点，autoload 最合适。
## 左下角 HUD 同理：跟着 Net 常驻，切图不会闪断。
const PING_INTERVAL: float = 1.0
## 左下角文字位置：**锚在底边**（x 距左、y 距底为负），画布尺寸变化时自然贴底。
const PING_RECT := Rect2(12.0, -46.0, 280.0, 34.0)
## HUD 层级：在战斗 HUD(10) 之上、触摸层(80)/黑幕(90)/菜单(100) 之下。
const PING_LAYER: int = 20

var rtt_ms: int = -1                   ## 本机 ↔ 主机最近一次往返的**原始**采样（预测侧消费）
var _peer_rtt_ms: Dictionary = {}      ## 主机专用：client peer_id → 它上报的往返延迟
## HUD 展示用的平滑 RTT（2026-10-13 用户实测「延迟 20↔100 反复跳」）。
## `rtt_ms` 是每秒一次的**单次采样**（且走 reliable，丢包重传会让单发飙到 100ms+），
## 直接显示必然抖动。这里做 EMA（指数滑动平均）：小幅抖动被抹平，真实趋势仍跟得上。
## 预测侧（player.gd 死区）仍读原始 `rtt_ms`（带自身「跟涨快、回落慢」的保守平滑），不受影响。
var rtt_smooth_ms: int = -1
## EMA 权重：新样本占比（越小越平滑、越迟钝）。0.25 ≈ 4 拍时间常数。
const RTT_EMA_ALPHA: float = 0.25
var _ping_accum: float = 0.0
var _ping_layer: CanvasLayer = null
var _ping_label: Label = null
var _rtt_samples: Array[int] = []
const RTT_SAMPLE_LIMIT: int = 120


func get_network_diagnostics() -> Dictionary:
	var samples: Array[int] = _rtt_samples.duplicate()
	samples.sort()
	var connections: Dictionary = {}
	if has_network():
		var peer: ENetMultiplayerPeer = multiplayer.multiplayer_peer as ENetMultiplayerPeer
		if peer != null:
			# Client的SceneMultiplayer列表包含经Host中转的其它玩家，但ENet只直连Host。
			# 对那些逻辑peer调用get_peer会报错；仅查询实际拥有的传输连接。
			var transport_ids: PackedInt32Array = multiplayer.get_peers() if is_host else PackedInt32Array()
			if not is_host and peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED:
				transport_ids.append(1)
			for peer_id: int in transport_ids:
				var remote: ENetPacketPeer = peer.get_peer(peer_id)
				if remote != null:
					connections[peer_id] = {
						"rtt_msec": remote.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME),
						"rtt_variance": remote.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME_VARIANCE),
						"packet_loss": remote.get_statistic(ENetPacketPeer.PEER_PACKET_LOSS) / float(ENetPacketPeer.PACKET_LOSS_SCALE)}
	return {"rpc_rtt_msec": rtt_ms, "rpc_ema_msec": rtt_smooth_ms,
		"rpc_samples": samples.size(),
		"rpc_p50_msec": samples[samples.size() / 2] if not samples.is_empty() else -1,
		"rpc_p95_msec": samples[maxi(0, ceili(samples.size() * 0.95) - 1)] if not samples.is_empty() else -1,
		"enet_connections": connections, "pump_active": _transport_pump_active,
		"pump_polls": _transport_polls, "last_poll_usec": _transport_last_poll_usec,
		"max_poll_usec": _transport_max_poll_usec}


func _cache_tunnel_transport() -> void:
	_tunnel_transport = get_node_or_null("/root/Tunnel")


func _start_transport_pump() -> void:
	if _transport_pump_active:
		return
	_saved_multiplayer_poll = get_tree().multiplayer_poll
	get_tree().multiplayer_poll = false
	_transport_pump_active = true
	_transport_polls = 0
	_transport_max_poll_usec = 0
	_cache_tunnel_transport()


func _stop_transport_pump() -> void:
	if not _transport_pump_active:
		return
	_transport_pump_active = false
	_transport_trace_enabled = false  # 下一次会话不得继承上局诊断采样开关。
	if is_inside_tree():
		get_tree().multiplayer_poll = _saved_multiplayer_poll


## phase 0=physics前部poll，1=render前部poll，2=flush，3=诊断render尾部poll。
func reset_transport_trace(enabled: bool = true) -> void:
	_transport_trace_enabled = enabled
	_transport_trace_rows.clear()
	_transport_trace_dropped = 0


func take_transport_trace() -> Dictionary:
	_transport_trace_enabled = false
	var rows: Array[PackedInt64Array] = _transport_trace_rows
	_transport_trace_rows = []
	return {"rows": rows, "dropped": _transport_trace_dropped, "clock": "local_monotonic_usec"}


func _record_transport_trace(phase: int, started: int) -> void:
	if not _transport_trace_enabled:
		return
	if _transport_trace_rows.size() >= TRANSPORT_TRACE_MAX_ROWS:
		_transport_trace_dropped += 1
		return
	_transport_trace_rows.append(PackedInt64Array([phase, started, Time.get_ticks_usec() - started]))


## 实验入口只在render业务尾部调用，不在权威模拟中途派发；默认关闭。
func poll_transport_render_tail() -> void:
	if _late_render_poll_enabled:
		_poll_transport(3)


func _poll_transport(phase: int = 0) -> void:
	if not _transport_pump_active or _transport_polling:
		return
	_transport_polling = true
	var started: int = Time.get_ticks_usec()
	if is_instance_valid(_tunnel_transport):
		_tunnel_transport.pump_incoming()
	if has_network():
		var err: Error = multiplayer.poll()
		if err != OK:
			push_warning("[Net] Multiplayer poll failed: %s" % error_string(err))
	_transport_last_poll_usec = Time.get_ticks_usec() - started
	_transport_max_poll_usec = maxi(_transport_max_poll_usec, _transport_last_poll_usec)
	_transport_polls += 1
	_record_transport_trace(phase, started)
	_transport_polling = false


## ENet flush不派发RPC；可在业务回调后调用，不产生嵌套权威模拟。
func flush_transport() -> void:
	if not _transport_pump_active:
		return
	var traced_start: int = Time.get_ticks_usec() if _transport_trace_enabled else 0
	if has_network():
		var peer: ENetMultiplayerPeer = multiplayer.multiplayer_peer as ENetMultiplayerPeer
		if peer != null and peer.host != null:
			peer.host.flush()
	if is_instance_valid(_tunnel_transport):
		_tunnel_transport.pump_outgoing()
	_record_transport_trace(2, traced_start)


func _physics_process(_delta: float) -> void:
	_poll_transport()


func _process(delta: float) -> void:
	_poll_transport(1)
	_update_ping(delta)


## 每帧：保证 HUD 存在/显隐正确（仅联机会话显示），并按间隔量一次延迟。
func _update_ping(delta: float) -> void:
	if not is_online_session():
		if _ping_layer != null and is_instance_valid(_ping_layer):
			_ping_layer.visible = false
		_ping_accum = 0.0
		return
	_ensure_ping_ui()
	if _ping_layer != null and is_instance_valid(_ping_layer):
		_ping_layer.visible = true
	if _ping_label != null and is_instance_valid(_ping_label):
		_ping_label.text = _ping_text()
	## 主机不主动发 ping（延迟由各 Client 上报，见文件头协议说明）。
	if is_host:
		return
	_ping_accum += delta
	if _ping_accum < PING_INTERVAL:
		return
	_ping_accum = fmod(_ping_accum, PING_INTERVAL)
	net_ping.rpc_id(1, Time.get_ticks_msec(), rtt_ms)


func _ping_text() -> String:
	if is_host:
		var worst: int = _host_worst_rtt()
		if worst < 0:
			return "延迟 —"
		return "最差 %dms" % worst
	if rtt_smooth_ms < 0:
		return "延迟 —"
	return "延迟 %dms" % rtt_smooth_ms


## 主机视角：所有**仍在连接中**的 Client 里最差的一条往返延迟；一条都没有 → -1。
## 顺手把已断开 peer 的记录清掉（不必依赖 peer_disconnected 的时序）。
func _host_worst_rtt() -> int:
	var alive: Array[int] = get_peer_ids()
	var worst: int = -1
	for key: Variant in _peer_rtt_ms.keys():
		var peer_id: int = int(key)
		if not alive.has(peer_id):
			_peer_rtt_ms.erase(key)
			continue
		worst = maxi(worst, int(_peer_rtt_ms[key]))
	return worst


## Client → Host：上报自己的往返延迟，并请求回传时间戳。
@rpc("any_peer", "call_remote", "reliable")
func net_ping(sent_msec: int, sender_rtt_ms: int) -> void:
	if not is_host:
		return
	var sender: int = multiplayer.get_remote_sender_id()
	if sender <= 1:
		return
	## 首次上报时 sender_rtt_ms 还是 -1（自己都还没测到）→ 不记录，避免显示成 0ms。
	if sender_rtt_ms >= 0:
		_peer_rtt_ms[sender] = sender_rtt_ms
	net_pong.rpc_id(sender, sent_msec)


## Host → Client：把时间戳原样回传，由发起方自己算往返。
## `rtt_ms` 保留原始采样（预测侧消费）；`rtt_smooth_ms` 是其 EMA（HUD 展示用）。
@rpc("authority", "call_remote", "reliable")
func net_pong(sent_msec: int) -> void:
	rtt_ms = maxi(0, int(Time.get_ticks_msec()) - sent_msec)
	_rtt_samples.append(rtt_ms)
	if _rtt_samples.size() > RTT_SAMPLE_LIMIT:
		_rtt_samples.pop_front()
	if rtt_smooth_ms < 0:
		rtt_smooth_ms = rtt_ms
	else:
		rtt_smooth_ms = int(roundf(
			rtt_smooth_ms + RTT_EMA_ALPHA * float(rtt_ms - rtt_smooth_ms)))


## 左下角 HUD 懒创建（一次）。挂在 Net 下 → 跨场景常驻，不随地图重建。
func _ensure_ping_ui() -> void:
	if _ping_layer != null and is_instance_valid(_ping_layer):
		return
	_ping_layer = CanvasLayer.new()
	_ping_layer.name = "NetworkPingHud"
	_ping_layer.layer = PING_LAYER
	add_child(_ping_layer)

	var root := Control.new()
	root.name = "Root"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE  ## 绝不吃触摸/鼠标
	_ping_layer.add_child(root)

	_ping_label = Label.new()
	_ping_label.name = "PingLabel"
	## 锚在左下角：offset 相对**底边**，窗口/画布换尺寸时自动贴底。
	_ping_label.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_ping_label.offset_left = PING_RECT.position.x
	_ping_label.offset_top = PING_RECT.position.y
	_ping_label.offset_right = PING_RECT.position.x + PING_RECT.size.x
	_ping_label.offset_bottom = PING_RECT.position.y + PING_RECT.size.y
	_ping_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_ping_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ping_label.add_theme_color_override("font_color", Color(0.88, 0.94, 1.0))
	## 字体一律走 Global 单一入口（跟随「设置 → 界面字体」，24px = 12 的整倍）。
	var g: Node = get_node_or_null("/root/Global")
	if g != null:
		if g.has_method("apply_ui_font"):
			g.call("apply_ui_font", _ping_label, 24)
		if g.has_method("apply_text_shadow"):
			g.call("apply_text_shadow", _ping_label)
	root.add_child(_ping_label)
