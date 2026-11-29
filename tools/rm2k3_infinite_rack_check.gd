extends Node

## 死亡岛第三关 Map0030「無限固定武器１~４」（原作事件 60~63）转换回归。
## 用法：godot --headless --path . res://tools/rm2k3_infinite_rack_check.tscn
##
## 覆盖：
##  1. 四个 ItemPickupPoint_RM2K3_E0060~63 由转换器生成且 infinite=true；
##  2. random_pickup 刷出的 weapon_pickup 也带 infinite=true（取用后不消失）；
##  3. 每架两档武器（原作变量 1401~1404 RND 1/2）都能映射到资源；
##  4. 普通一次性补给点 E0041 不会被误标 infinite。

const MAP := preload("res://scene/maps_auto/Map0030_auto.tscn")
const RACKS := {
	60: ["combat_knife", "frypan_01"],
	61: ["shotgun_01", "shotgun_02"],
	62: ["smg_01", "rifle_01"],
	63: ["launcher_02", "sniper_02"],
}

var _fail: int = 0


func _check(label: String, got, want) -> void:
	## 数组按内容比：`Array[String]` 与未类型化 Array 的 is_same() 为 false。
	if got is Array and want is Array:
		var a: Array = got
		var b: Array = want
		var same := a.size() == b.size()
		if same:
			for i: int in a.size():
				if str(a[i]) != str(b[i]):
					same = false
					break
		if same:
			print("  OK   %s = %s" % [label, str(got)])
			return
		_fail += 1
		print("  FAIL %s = %s（期望 %s）" % [label, str(got), str(want)])
		return
	if typeof(got) == typeof(want) and is_same(got, want):
		print("  OK   %s = %s" % [label, str(got)])
		return
	_fail += 1
	print("  FAIL %s = %s（期望 %s）" % [label, str(got), str(want)])


func _ready() -> void:
	var map := MAP.instantiate()
	add_child(map)
	## ⚠ random_pickup 在 _ready 里 spawn 后 **queue_free 自己**（帧末释放）：
	## 源节点（ItemPickupPoint_RM2K3_E00xx）只在入树当帧可查，必须先查源数据，
	## 再等两帧查刷出的 weapon_pickup。
	var decor := map.get_node_or_null("DecorLayer")
	_check("DecorLayer 存在", decor != null, true)
	if decor != null:
		for event_id: int in RACKS:
			var point := decor.get_node_or_null("ItemPickupPoint_RM2K3_E%04d" % event_id)
			_check("E%04d 存在" % event_id, point != null, true)
			if point == null:
				continue
			_check("E%04d infinite" % event_id, bool(point.get("infinite")), true)
			_check("E%04d 来源脚本" % event_id,
				str(point.get("pool").get_script().resource_path),
				"res://script/director/drop_pool_data.gd")
			var pool: Resource = point.get("pool")
			var ids: Array[String] = []
			for entry: Resource in pool.get("items"):
				ids.append(str(entry.get("item_id")))
			_check("E%04d 两档武器" % event_id, ids, RACKS[event_id])
		var normal := decor.get_node_or_null("ItemPickupPoint_RM2K3_E0041")
		_check("E0041 存在", normal != null, true)
		if normal != null:
			_check("E0041 不是无限架", bool(normal.get("infinite")), false)
	## 等两帧：random_pickup 用 call_deferred 加刷出的拾取物。
	await get_tree().process_frame
	await get_tree().process_frame
	if decor != null:
		var spawned := 0
		for child: Node in decor.get_children():
			if str(child.get_script().resource_path if child.get_script() else "") \
					== "res://script/weapon_pickup.gd" and bool(child.get("infinite")):
				spawned += 1
		_check("无限武器架刷出的 weapon_pickup 数量", spawned, 4)
	print("========== infinite rack: %s ==========" % ("PASS" if _fail == 0 else "%d FAIL" % _fail))
	get_tree().quit(0 if _fail == 0 else 1)
