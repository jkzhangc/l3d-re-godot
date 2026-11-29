extends RefCounted

## 局域网房间自动发现（UDP 广播）。
##
## ── 为什么需要它 ──────────────────────────────────────────────
## ENet 直连本身只需要「IP + 端口」，所以局域网联机在技术上**不需要**发现协议。
## 但实际给玩家用的时候，房主得先查 ipconfig、再口头报一串 192.168.x.x，
## 十个玩家里有八个会在这一步卡住（打错、报错网卡、手机看不到 IP）。
## 房间发现把这一步变成"打开列表点一下"。
##
## ── 协议设计 ──────────────────────────────────────────────────
## 单向广播，不握手、不查询、不回执：
##
##   [房主] 每秒把一份 JSON 发到 255.255.255.255:27016 和各网段的 x.x.x.255
##            │
##            ▼
##   [客户端] 绑定 27016 收包 → 按来源 IP 去重 → 3 秒没更新就移除
##
## 为什么不做"客户端发查询、房主应答"：
##   · 那样房主也要 bind 27016，同一台机器双开（房主 + 客户端）会端口冲突；
##   · 广播本身就是一对多，房主无需知道谁在听，代码少一半；
##   · 丢一两个广播包无所谓 —— 下一秒还会再发一次。
##
## ── 已知限制 ──────────────────────────────────────────────────
## 1. 只在一个广播域内有效。跨网段/VLAN 不通（这不是 bug，是广播的定义）。
## 2. 部分企业 Wi-Fi / 访客网络开启 AP 隔离（client isolation），
##    客户端之间根本收不到对方广播 —— 此时只能手动填 IP，或改用中继。
## 3. 广播包很小（约 150 字节），每秒一次，带宽可忽略。
##
## 端口约定：游戏端口 27015，发现端口 27016（相邻但不冲突）。

signal rooms_changed(rooms: Array)

const LAN_UTIL := preload("res://script/lan_util.gd")

const DISCOVERY_PORT := 27016
const BROADCAST_INTERVAL := 1.0
## 房间超过这个时间没有新广播就认为已关闭。
## 取 3 秒 = 容忍连续丢 2 个广播包。
const ROOM_TTL := 3.0
## 魔术字：用于快速排除"不是本协议的 UDP 包"。
## 没有它的话，同端口上任何无关软件的数据都会被当 JSON 解析。
const MAGIC := "LANCOOP1"

var _udp: PacketPeerUDP = null
var _role := ""
var _broadcast_accum := 0.0
var _rooms: Dictionary = {}
var _last_emit_signature := ""
## 房间身份。**不能用 IP 当键**：一台多网卡机器（有线 + Wi-Fi + VPN + Docker）
## 会把同一份广播从多个网卡发出去，接收端看到的是多个不同源 IP 的同一房间。
var _room_id := ""

# 房主端要广播的房间信息（由 lobby/game 更新）。
var room_name := "未命名房间"
var game_port := 27015
var current_players := 1
var max_players := 4
var protocol_version := ""


## 房主端：开始定时广播。失败返回错误说明，成功返回空串。
func start_broadcast(room_display_name: String, port: int, players: int, capacity: int, protocol: String) -> String:
	stop()
	room_name = room_display_name
	game_port = port
	current_players = players
	max_players = capacity
	protocol_version = protocol
	_udp = PacketPeerUDP.new()
	## 房主**不占用 27016**：绑定 0 让系统分配一个临时端口用于发送。
	## 这样同一台机器上再开一个客户端进程去 bind(27016) 不会失败 —— 单机调试必需。
	var err := _udp.bind(0)
	if err != OK:
		_udp = null
		return "无法创建广播 socket（%s）" % error_string(err)
	# ⚠ Godot 4.6 的 `set_broadcast_enabled()` 返回 void（没有错误码），
	# 所以"是否允许广播"只能靠实际发包时的返回值判断。
	_udp.set_broadcast_enabled(true)
	_role = "host"
	# 每次开房生成一个新的房间身份。带上开房时刻 + 随机数，
	# 避免"上一次同样名字的房间"被判成同一个（客户端会看到旧 IP）。
	_room_id = "%d-%d" % [Time.get_ticks_msec(), randi() % 100000]
	_broadcast_accum = BROADCAST_INTERVAL  # 立刻发第一包，不等 1 秒
	print("[LAN] 房主广播已启动 name=%s port=%d targets=%s" % [room_name, game_port, LAN_UTIL.broadcast_targets()])
	return ""


## 客户端：开始监听。失败返回错误说明（最常见原因是端口被另一个客户端实例占用）。
func start_listening() -> String:
	stop()
	_udp = PacketPeerUDP.new()
	var err := _udp.bind(DISCOVERY_PORT)
	if err != OK:
		_udp = null
		return "无法监听发现端口 %d（%s）。若已开了一个客户端，请关掉它；或直接手动填 IP。" % [
			DISCOVERY_PORT, error_string(err)]
	_role = "client"
	print("[LAN] 客户端开始监听 port=%d" % DISCOVERY_PORT)
	return ""


func stop() -> void:
	if _udp != null:
		_udp.close()
	_udp = null
	_role = ""
	_broadcast_accum = 0.0
	_rooms.clear()
	_last_emit_signature = ""


func is_active() -> bool:
	return _udp != null


func get_rooms() -> Array:
	var list: Array = _rooms.values().duplicate()
	list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a.get("last_seen", 0.0)) > float(b.get("last_seen", 0.0)))
	return list


## 每帧调用。房主端按间隔广播，客户端端收包 + 清理过期。
func poll(delta: float) -> void:
	if _udp == null:
		return
	if _role == "host":
		_poll_host(delta)
	else:
		_poll_client()


# ---------------------------------------------------------------- 房主端

func _poll_host(delta: float) -> void:
	_broadcast_accum += delta
	if _broadcast_accum < BROADCAST_INTERVAL:
		return
	_broadcast_accum = fmod(_broadcast_accum, BROADCAST_INTERVAL)
	var payload := {
		"magic": MAGIC,
		"id": _room_id,
		"protocol": protocol_version,
		"name": room_name,
		"port": game_port,
		"players": current_players,
		"max": max_players,
	}
	var bytes := JSON.stringify(payload).to_utf8_buffer()
	for target: String in LAN_UTIL.broadcast_targets():
		_udp.set_dest_address(target, DISCOVERY_PORT)
		var err := _udp.put_packet(bytes)
		if err != OK:
			# 某个广播地址发不出去（网卡不支持定向广播等）不影响其它地址。
			print("[LAN] 广播失败 target=%s err=%s" % [target, error_string(err)])


# ---------------------------------------------------------------- 客户端

func _poll_client() -> void:
	var now := _now()
	var changed := false
	while _udp.get_available_packet_count() > 0:
		var bytes := _udp.get_packet()
		var sender_ip := _udp.get_packet_ip()
		var sender_port := _udp.get_packet_port()
		var room := _parse_packet(bytes, sender_ip, sender_port)
		if room.is_empty():
			continue
		# 按**房间身份**去重，不按源 IP。
		# 多网卡机器会把同一份广播从每个网卡各发一次，接收端看到的是
		# 多个不同源 IP 的同一个房间；按 IP 去重会让列表里出现重复项。
		var key := str(room["id"])
		room["last_seen"] = now
		if _rooms.has(key):
			var existing: Dictionary = _rooms[key]
			# 同一个房间从多个网卡到达时，保留"更像局域网"的那个地址：
			# 192.168.x > 10.x > 172.16-31.x > 其它（数字越小越优先）。
			# VPN / 虚拟网卡的地址不会挤掉真实地址。
			if LAN_UTIL.lan_priority(sender_ip) >= LAN_UTIL.lan_priority(str(existing.get("ip", ""))):
				room["ip"] = existing.get("ip", sender_ip)
			else:
				room["ip"] = sender_ip
			if _room_changed(existing, room):
				changed = true
				if str(existing.get("ip", "")) != str(room["ip"]):
					# 多网卡时首次到达的地址未必是最好的，这里能看到优选过程。
					print("[LAN] 房间地址优选 %s → %s" % [str(existing.get("ip", "")), str(room["ip"])])
		else:
			room["ip"] = sender_ip
			print("[LAN] 发现房间 name=%s ip=%s port=%d" % [room["name"], sender_ip, int(room["port"])])
			changed = true
		_rooms[key] = room

	# 清理超时房间
	for key: Variant in _rooms.keys():
		if now - float(_rooms[key].get("last_seen", 0.0)) > ROOM_TTL:
			print("[LAN] 房间超时移除 id=%s" % str(key))
			_rooms.erase(key)
			changed = true

	if changed or _signature_changed():
		rooms_changed.emit(get_rooms())


func _room_changed(old: Dictionary, new_room: Dictionary) -> bool:
	return int(old.get("port", 0)) != int(new_room.get("port", 0)) \
		or str(old.get("name", "")) != str(new_room.get("name", "")) \
		or int(old.get("players", 0)) != int(new_room.get("players", 0)) \
		or int(old.get("max", 0)) != int(new_room.get("max", 0)) \
		or str(old.get("ip", "")) != str(new_room.get("ip", ""))


## 解析并校验一份广播包。任何不合规都返回空字典（静默丢弃）。
##
## 校验顺序是有意的：先看魔术字（最便宜，能挡掉绝大多数无关 UDP），
## 再看协议版本（版本不同的房间**能连上但必然错位**，必须在列表阶段就过滤掉）。
func _parse_packet(bytes: PackedByteArray, sender_ip: String, sender_port: int) -> Dictionary:
	if bytes.is_empty() or bytes.size() > 1024:
		return {}
	var text := bytes.get_string_from_utf8()
	if not text.begins_with("{"):
		return {}
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return {}
	var data: Dictionary = parsed
	if str(data.get("magic", "")) != MAGIC:
		return {}
	if str(data.get("protocol", "")) != protocol_version:
		return {}
	var port := int(data.get("port", 0))
	if port <= 0 or port > 65535:
		return {}
	if str(data.get("id", "")).is_empty():
		return {}
	# 自己发出去的广播会回环到本机（Windows 上常见）；房主自己不该出现在列表里。
	# 但这里无法区分"本机另一进程"，交给上层按 is_host 过滤。
	return {
		"id": str(data.get("id", "")),
		"name": str(data.get("name", "未命名房间")).left(24),
		"port": port,
		"players": clampi(int(data.get("players", 1)), 0, 64),
		"max": clampi(int(data.get("max", 4)), 1, 64),
		"source_port": sender_port,
	}


## 只在内容真的变了的时候发信号，避免每帧刷新 UI。
func _signature_changed() -> bool:
	var parts: Array[String] = []
	for room: Dictionary in get_rooms():
		parts.append("%s|%s|%s|%s|%s" % [room.get("id", ""), room.get("ip", ""), room.get("port", 0),
			room.get("players", 0), room.get("name", "")])
	var signature := ",".join(parts)
	if signature == _last_emit_signature:
		return false
	_last_emit_signature = signature
	return true


func _now() -> float:
	return float(Time.get_ticks_msec()) / 1000.0
