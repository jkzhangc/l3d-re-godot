extends Node

## 联机连接层（autoload: Net）—— 对应主项目 `script/network_manager.gd` 的精简骨架。
##
## ── 职责边界（这是整套架构最重要的约定）────────────────────────
## 本文件只维护「连接级事实」：
##   · ENet 连接 / 断开
##   · 协议版本握手（hello → hello_ack）
##   · 玩家名单
##   · 场景切换的发起与就绪确认
##   · 延迟测量
## 它**不碰任何游戏实体**。玩家、敌人、子弹的生命周期全在场景内的 `game.gd`。
##
## 为什么必须分开：场景会被销毁重建，连接不能。如果连接状态写在游戏场景里，
## 一换图就全丢；反之如果实体状态写在 autoload 里，换图后残留的旧引用会指到已释放节点
## （表现为"切图后客户端还在打上一张图的敌人"）。
##
## ── 握手为什么不能省 ────────────────────────────────────────────
## ENet 只保证"字节送到了"，不保证两端讲同一种语言。版本不一致时，
## 连接会**成功建立**，然后在第一个结构不同的 RPC 上出各种诡异错误
## （参数错位、字段缺失、静默丢弃）。这类问题极难排查，因为日志显示"连上了"。
## 所以：连上只是第一步，hello/hello_ack 通过后 `handshake_ok = true` 才允许进游戏。

signal peer_joined(peer_id: int)
signal peer_left(peer_id: int)
signal connection_established
signal connection_failed(reason: String)
signal server_disconnected
signal handshake_completed
signal player_list_changed
signal scene_ready_received(peer_id: int, scene_path: String)
signal lan_rooms_changed(rooms: Array)

const LAN_DISCOVERY := preload("res://script/lan_discovery.gd")

## 任何 RPC 或快照结构变化都必须提升这个版本号。
## 房主只接受完全匹配的版本 —— 宁可连不上并明确报错，也不要"能连但字段错位"。
const PROTOCOL_VERSION := "lan_coop_sample_v1"
const DEFAULT_PORT := 27015
const MAX_CLIENTS := 4
## ENet 通道数。显式申请 3 个：
##   0 = reliable（事件/生成/销毁）
##   1 = 玩家热状态（高频、可丢）
##   2 = 敌人热状态（高频、可丢、会分片）
## 分开的理由：unreliable_ordered 是按 channel 排序的，混在一个通道里时
## 大包（敌人分片）会把小包（玩家位置）挤在后面，产生额外延迟。
const ENET_CHANNEL_COUNT := 3
## 自控连接超时。ENet/系统默认的失败上报可能拖到 20~30 秒，
## 玩家会以为卡死。这里 5 秒主动断并给出可操作的提示。
const CONNECT_TIMEOUT := 5.0
const PING_INTERVAL := 1.0
const RTT_EMA_ALPHA := 0.25

var is_host := false
var my_peer_id := 1
var player_name := "玩家"
var handshake_ok := false
var active_port := DEFAULT_PORT

## 原始采样：给"纠偏死区"用（见 player_entity.gd）。
var rtt_ms: int = -1
## 平滑值：给 UI 显示用。单次采样在 Wi-Fi 下会 20↔120 来回跳。
var rtt_smooth_ms: int = -1
var _peer_rtt_ms: Dictionary = {}

var _player_names: Dictionary = {}
var _active_scene_path := ""
var _pending_scene_ready: Dictionary = {}
var _signals_connected := false
var _connect_timer := 0.0
var _ping_accum := 0.0
var _rtt_samples: Array[int] = []
## 局域网发现服务**挂在这里而不是大厅 UI 上**。
## 理由：房间应该在整个会话期间都可见 —— 包括房主已经进图之后。
## 如果发现服务跟着 lobby 场景走，一进游戏广播就停了，新玩家就再也搜不到这个房间。
var _lan = null
var _lan_room_name := ""


func _ready() -> void:
	## 联机层必须 ALWAYS：菜单暂停、加载暂停时仍然要收包。
	process_mode = Node.PROCESS_MODE_ALWAYS


## 安全取本机 peer id。
## ⚠ `multiplayer.get_unique_id()` 在 peer 已释放时会抛引擎错误
##    「No multiplayer peer is assigned」。典型场景：玩家在 hello_ack 到达前点了返回，
##    队列里的可靠包仍会执行一次。所有取 id 的地方都走这里。
func get_my_peer_id() -> int:
	if multiplayer == null or multiplayer.multiplayer_peer == null:
		return 1
	if multiplayer.multiplayer_peer is OfflineMultiplayerPeer:
		return 1
	return multiplayer.get_unique_id()


func has_network() -> bool:
	return multiplayer.multiplayer_peer != null and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer)


func is_online_session() -> bool:
	return has_network() and handshake_ok


# ---------------------------------------------------------------- 连接

func host_game(port: int = DEFAULT_PORT) -> Error:
	leave()
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_server(port, MAX_CLIENTS, ENET_CHANNEL_COUNT)
	if err != OK:
		return err
	multiplayer.multiplayer_peer = peer
	is_host = true
	my_peer_id = get_my_peer_id()
	handshake_ok = true
	active_port = port
	_player_names = {my_peer_id: _sanitize_name(player_name)}
	_connect_multiplayer_signals()
	print("[Net] HOST listening port=%d peer=%d protocol=%s" % [port, my_peer_id, PROTOCOL_VERSION])
	return OK


func join_game(address: String, port: int = DEFAULT_PORT) -> Error:
	leave()
	var trimmed := address.strip_edges()
	if trimmed.is_empty():
		return ERR_INVALID_PARAMETER
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_client(trimmed, port, ENET_CHANNEL_COUNT)
	if err != OK:
		return err
	multiplayer.multiplayer_peer = peer
	is_host = false
	my_peer_id = get_my_peer_id()
	handshake_ok = false
	_connect_timer = 0.0
	_connect_multiplayer_signals()
	print("[Net] CLIENT connecting %s:%d" % [trimmed, port])
	return OK


func leave() -> void:
	_disconnect_multiplayer_signals()
	stop_lan()
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer = null
	is_host = false
	my_peer_id = 1
	handshake_ok = false
	active_port = DEFAULT_PORT
	_player_names.clear()
	_pending_scene_ready.clear()
	_active_scene_path = ""
	rtt_ms = -1
	rtt_smooth_ms = -1
	_rtt_samples.clear()
	_peer_rtt_ms.clear()
	_ping_accum = 0.0
	_connect_timer = 0.0
	player_list_changed.emit()


# ---------------------------------------------------------------- 握手

@rpc("any_peer", "call_remote", "reliable")
func hello(version: String, name: String) -> void:
	if not is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1:
		return
	if version != PROTOCOL_VERSION:
		printerr("[Net] 拒绝 peer=%d 协议=%s 期望=%s" % [sender, version, PROTOCOL_VERSION])
		# 版本不一致时**必须断开**，不能只是不记录 —— 否则对方会一直等 hello_ack。
		multiplayer.disconnect_peer(sender)
		return
	_player_names[sender] = _sanitize_name(name)
	print("[Net] HANDSHAKE_OK peer=%d name=%s" % [sender, _player_names[sender]])
	hello_ack.rpc_id(sender, PROTOCOL_VERSION, _player_names.duplicate())
	player_list.rpc(_player_names.duplicate())
	## 中途加入：房主已经在游戏里时，新客户端**收不到**开局时那条 start_game
	## （RPC 只发给当时已连接的 peer）。这里补发当前场景，晚到的人才能直接进图；
	## 否则他会一直卡在大厅，而房主那边永远等不到他的 scene-ready。
	if not _active_scene_path.is_empty():
		print("[Net] LATE_JOIN peer=%d 补发 start_game %s" % [sender, _active_scene_path])
		start_game.rpc_id(sender, _active_scene_path)
	player_list_changed.emit()
	handshake_completed.emit()


@rpc("authority", "call_remote", "reliable")
func hello_ack(version: String, names: Dictionary) -> void:
	if not has_network() or is_host or multiplayer.get_remote_sender_id() != 1:
		return
	if version != PROTOCOL_VERSION:
		printerr("[Net] hello_ack 协议不匹配：%s" % version)
		return
	handshake_ok = true
	_player_names = names.duplicate()
	my_peer_id = get_my_peer_id()
	print("[Net] HANDSHAKE_OK client peer=%d players=%d" % [my_peer_id, _player_names.size()])
	player_list_changed.emit()
	handshake_completed.emit()


@rpc("authority", "call_remote", "reliable")
func player_list(names: Dictionary) -> void:
	_player_names = names.duplicate()
	player_list_changed.emit()


# ---------------------------------------------------------------- 场景切换

## Host 发起开局。`call_local` 让房主自己也执行同一个函数，
## 保证两端走完全相同的切图路径 —— 而不是"房主自己切 + 另外通知别人"。
@rpc("authority", "call_local", "reliable")
func start_game(scene_path: String) -> void:
	if not is_online_session():
		return
	_active_scene_path = scene_path
	print("[Net] START_GAME %s" % scene_path)
	call_deferred("_change_scene_safely", scene_path)


func _change_scene_safely(scene_path: String) -> void:
	var err := get_tree().change_scene_to_file(scene_path)
	if err != OK:
		printerr("[Net] 切换场景失败 path=%s err=%s" % [scene_path, error_string(err)])


## Client 的新场景准备完毕 → 上报给常驻的 /root/Net（不是场景内节点！）。
##
## 为什么发给 autoload：可靠 RPC 只保证"一定送到"，不保证"目标节点此刻存在"。
## 换图期间 Host 的 game 节点可能还没创建，直接发给它会被丢弃。
## 发给常驻 autoload 后，Host 可以暂存这条 ready，等自己的 game 就绪后再消费。
@rpc("any_peer", "call_remote", "reliable")
func report_scene_ready(scene_path: String) -> void:
	if not is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1 or not _player_names.has(sender):
		return
	if scene_path != _active_scene_path:
		printerr("[Net] 忽略 scene-ready peer=%d path=%s 期望=%s" % [sender, scene_path, _active_scene_path])
		return
	_pending_scene_ready[sender] = scene_path
	print("[Net] SCENE_READY peer=%d" % sender)
	scene_ready_received.emit(sender, scene_path)


func take_pending_scene_ready(scene_path: String) -> Array[int]:
	var result: Array[int] = []
	for value: Variant in _pending_scene_ready.keys():
		if str(_pending_scene_ready[value]) == scene_path:
			result.append(int(value))
			_pending_scene_ready.erase(value)
	return result


func clear_pending_scene_ready(peer_id: int) -> void:
	_pending_scene_ready.erase(peer_id)


# ---------------------------------------------------------------- 信号与生命周期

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
	print("[Net] TRANSPORT_CONNECTED（TCP/UDP 层通了，还没握手）")
	_connect_timer = 0.0
	hello.rpc_id(1, PROTOCOL_VERSION, _sanitize_name(player_name))
	connection_established.emit()


func _on_connection_failed() -> void:
	var reason := "连接失败：对方没有响应。请检查 IP、端口，以及房主防火墙是否放行 UDP %d" % active_port
	leave()
	connection_failed.emit(reason)


func _on_server_disconnected() -> void:
	leave()
	server_disconnected.emit()


func _on_peer_connected(peer_id: int) -> void:
	if not is_host:
		return
	print("[Net] PEER_CONNECTED peer=%d（等待 hello）" % peer_id)
	peer_joined.emit(peer_id)


func _on_peer_disconnected(peer_id: int) -> void:
	if not is_host:
		return
	_player_names.erase(peer_id)
	_pending_scene_ready.erase(peer_id)
	_peer_rtt_ms.erase(peer_id)
	print("[Net] PEER_DISCONNECTED peer=%d" % peer_id)
	player_list_changed.emit()
	# ENet 触发断线时，其它连接也可能正在关闭队列里；延后一帧再广播，
	# 否则可能对已失效的 peer 调用 rpc 而报错。
	call_deferred("_broadcast_player_list_after_peer_left")
	peer_left.emit(peer_id)


func _broadcast_player_list_after_peer_left() -> void:
	if not is_host or not has_network() or multiplayer.get_peers().is_empty():
		return
	player_list.rpc(_player_names.duplicate())


# ---------------------------------------------------------------- 每帧

func _process(delta: float) -> void:
	# 局域网发现必须在任何 return 之前推进：会话超时/断线时也要能继续刷新列表或收尾。
	if _lan != null and _lan.is_active():
		_lan.poll(delta)
		if is_host:
			# 人数是实时值，朋友在列表里能看到房间是否已满。
			_lan.current_players = _player_names.size()

	# 自控连接超时：只覆盖"已发起连接但还没握手"这个窗口。
	if has_network() and not is_host and not handshake_ok:
		_connect_timer += delta
		if _connect_timer >= CONNECT_TIMEOUT:
			var reason := "连接超时（%.0f 秒未完成握手）。常见原因：IP 不对、房主没开房、防火墙拦了 UDP %d、双方不在同一网段。" % [
				CONNECT_TIMEOUT, active_port]
			leave()
			connection_failed.emit(reason)
			return
	_update_ping(delta)


func _update_ping(delta: float) -> void:
	if not is_online_session() or is_host:
		return
	_ping_accum += delta
	if _ping_accum < PING_INTERVAL:
		return
	_ping_accum = fmod(_ping_accum, PING_INTERVAL)
	# 把本机单调时钟原样发过去，Host 原样回传，由本机自己相减。
	# ⚠ 绝不比较两端的时间戳绝对值 —— 两台机器的单调时钟起点不同。
	net_ping.rpc_id(1, Time.get_ticks_msec(), rtt_ms)


@rpc("any_peer", "call_remote", "reliable")
func net_ping(sent_msec: int, sender_rtt_ms: int) -> void:
	if not is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender <= 1:
		return
	if sender_rtt_ms >= 0:
		_peer_rtt_ms[sender] = sender_rtt_ms
	net_pong.rpc_id(sender, sent_msec)


@rpc("authority", "call_remote", "reliable")
func net_pong(sent_msec: int) -> void:
	rtt_ms = maxi(0, int(Time.get_ticks_msec()) - sent_msec)
	_rtt_samples.append(rtt_ms)
	if _rtt_samples.size() > 120:
		_rtt_samples.pop_front()
	if rtt_smooth_ms < 0:
		rtt_smooth_ms = rtt_ms
	else:
		rtt_smooth_ms = int(roundf(rtt_smooth_ms + RTT_EMA_ALPHA * float(rtt_ms - rtt_smooth_ms)))


## 房主视角：所有客户端里最差的一条延迟。
func get_host_worst_rtt() -> int:
	var worst := -1
	var alive := get_peer_ids()
	for key: Variant in _peer_rtt_ms.keys():
		if not alive.has(int(key)):
			_peer_rtt_ms.erase(key)
			continue
		worst = maxi(worst, int(_peer_rtt_ms[key]))
	return worst


# ---------------------------------------------------------------- 局域网发现（会话级托管）

## 房主开房后调用。返回空串表示成功，否则是给玩家看的原因。
func start_lan_broadcast(room_name: String) -> String:
	stop_lan()
	_lan = LAN_DISCOVERY.new()
	_lan.protocol_version = PROTOCOL_VERSION
	_lan_room_name = room_name
	var message: String = _lan.start_broadcast(room_name, active_port, _player_names.size(), MAX_CLIENTS, PROTOCOL_VERSION)
	if not message.is_empty():
		_lan = null
		return message
	_lan.rooms_changed.connect(_on_lan_rooms_changed)
	return ""


## 客户端进入大厅时调用。
func start_lan_listen() -> String:
	stop_lan()
	_lan = LAN_DISCOVERY.new()
	_lan.protocol_version = PROTOCOL_VERSION
	_lan.rooms_changed.connect(_on_lan_rooms_changed)
	var message: String = _lan.start_listening()
	if not message.is_empty():
		_lan = null
		return message
	return ""


func stop_lan() -> void:
	if _lan != null:
		_lan.stop()
		_lan = null
	_lan_room_name = ""


func get_lan_rooms() -> Array:
	return _lan.get_rooms() if _lan != null else []


func is_lan_active() -> bool:
	return _lan != null and _lan.is_active()


func _on_lan_rooms_changed(rooms: Array) -> void:
	lan_rooms_changed.emit(rooms)


# ---------------------------------------------------------------- 查询

func get_player_name(peer_id: int) -> String:
	return str(_player_names.get(peer_id, "玩家%d" % peer_id))


func get_player_names() -> Dictionary:
	return _player_names.duplicate()


func get_peer_ids() -> Array[int]:
	var result: Array[int] = []
	for key: Variant in _player_names.keys():
		result.append(int(key))
	result.sort()
	return result


func _sanitize_name(value: String) -> String:
	var result := value.strip_edges()
	if result.is_empty():
		return "玩家"
	return result.left(16)
