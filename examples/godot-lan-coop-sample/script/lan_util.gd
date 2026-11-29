extends RefCounted

## 局域网辅助工具：本机地址枚举 + 网段判断。
##
## 为什么单独抽出来：局域网联机最常见的第一个问题不是"同步不对"，而是
## **房主不知道自己该报哪个 IP**。一台机器通常有 3~5 个 IPv4：
##   · 127.0.0.1               回环，只有本机能连
##   · 169.254.x.x             APIPA —— 没拿到 DHCP 时的自分配地址，连不通
##   · 192.168.x.x / 10.x.x.x  真正的局域网地址（大概率就是这个）
##   · 虚拟机 / Docker / VPN   也会出现在列表里，但对朋友没用
## 所以要按"像不像家庭局域网"排序，把最可能的排在最前面。

## 私有网段判定（RFC1918）。公网地址不是不能连，而是"局域网联机"场景下
## 几乎一定不是房主想报的那个。
static func is_private_ipv4(address: String) -> bool:
	if not _looks_like_ipv4(address):
		return false
	var parts := address.split(".")
	var first := int(parts[0])
	var second := int(parts[1])
	# 10.0.0.0/8
	if first == 10:
		return true
	# 172.16.0.0/12
	if first == 172 and second >= 16 and second <= 31:
		return true
	# 192.168.0.0/16
	if first == 192 and second == 168:
		return true
	return false


## 回环地址：本机自己连自己用，不能给朋友。
static func is_loopback_ipv4(address: String) -> bool:
	return address.begins_with("127.")


## APIPA 自动分配地址：没有 DHCP 时的兜底，通常代表"这个网卡其实没连通"。
static func is_apipa_ipv4(address: String) -> bool:
	return address.begins_with("169.254.")


## 本机所有可用的局域网 IPv4，按"最可能是主网卡"排序。
##
## 排序依据（经验值，不是协议规定）：
##   192.168.x.x 最常见（家用路由器默认段）> 10.x.x.x（公司/校园网）> 172.16-31.x.x
## 同一档内保持系统返回顺序，避免无意义的抖动。
static func get_lan_ipv4_list() -> Array[String]:
	var result: Array[String] = []
	for address: String in IP.get_local_addresses():
		if not _looks_like_ipv4(address):
			continue
		if is_loopback_ipv4(address) or is_apipa_ipv4(address):
			continue
		if not is_private_ipv4(address):
			continue
		if result.has(address):
			continue
		result.append(address)
	result.sort_custom(_compare_lan_priority)
	return result


## 首选的局域网地址；没有则返回空串（此时应提示手动查看 ipconfig）。
static func pick_primary_lan_ip() -> String:
	var list := get_lan_ipv4_list()
	return list[0] if not list.is_empty() else ""


## 推导 /24 广播地址（192.168.1.42 → 192.168.1.255）。
##
## ⚠ 严格来说广播地址要按子网掩码算，而 Godot 的 IP 接口**不提供掩码**
## （`IP.get_local_addresses()` 只有地址）。按 /24 推导是刻意的近似：
## 家用路由器 99% 是 /24，而且我们同时还会发 255.255.255.255 兜底，
## 所以这个近似失败也不会导致完全发现不到房间。
##
## 如果你的项目跑在 /16 或 /8 的企业网里，需要换用系统命令读掩码，
## 或者干脆只依赖 255.255.255.255（多数交换机允许受限广播）。
static func subnet_broadcast_of(address: String) -> String:
	if not _looks_like_ipv4(address):
		return ""
	var parts := address.split(".")
	if parts.size() != 4:
		return ""
	return "%s.%s.%s.255" % [parts[0], parts[1], parts[2]]


## 广播目标列表：受限广播 + 各网段的定向广播。
## 两者都发的原因：部分路由器/AP 隔离策略会丢弃其中一种。
static func broadcast_targets() -> Array[String]:
	var targets: Array[String] = ["255.255.255.255"]
	for address: String in get_lan_ipv4_list():
		var directed := subnet_broadcast_of(address)
		if not directed.is_empty() and not targets.has(directed):
			targets.append(directed)
	return targets


## 极简 IPv4 形态校验：四段、全数字、每段 0~255。
## 不做这个校验的话，IPv6 地址（含 `:`）会混进列表，`int()` 转换会静默变 0。
static func _looks_like_ipv4(address: String) -> bool:
	var parts := address.split(".")
	if parts.size() != 4:
		return false
	for part: String in parts:
		if part.is_empty() or not part.is_valid_int():
			return false
		var value := int(part)
		if value < 0 or value > 255:
			return false
	return true


static func _compare_lan_priority(a: String, b: String) -> bool:
	return lan_priority(a) < lan_priority(b)


static func lan_priority(address: String) -> int:
	var parts := address.split(".")
	if parts.size() != 4:
		return 99
	var first := int(parts[0])
	var second := int(parts[1])
	if first == 192 and second == 168:
		return 0
	if first == 10:
		return 1
	if first == 172 and second >= 16 and second <= 31:
		return 2
	return 3
