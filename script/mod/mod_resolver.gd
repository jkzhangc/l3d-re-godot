extends RefCounted

## 模组依赖解析与确定性加载顺序
## ── 架构定位 ──
## 系统：模组加载 ｜ 层：预检/排序（RefCounted，无节点）
## 职责：校验必需/可选依赖、版本与 game_version；检测依赖环与 load_after 环；
##       产出确定性拓扑顺序；把失败项及其必需依赖者标记为不可用。
## 依赖：mod_version。
## 约束：
##   - 只处理「每个 id 一个已选版本」的输入；同 id 多版本须由调用方先选定，重复即报错。
##   - 排序只按「用户顺序 → 规范化 id 字节序」，不按本地化名称、文件枚举或字典遍历顺序。
##   - optional 依赖未安装时不加边、不失败；已安装但版本不符时仍视为不可用。
##   - load_after 指向未安装项只记 warning，不静默改变他人顺序。
## 调用方：
##   const MOD_RESOLVER = preload("res://script/mod/mod_resolver.gd")
##   var r = MOD_RESOLVER.new()
##   var result = r.resolve(entries, {"user_order": ["a.b"], "base_game_version": "0.47.0"})

const MOD_VERSION = preload("res://script/mod/mod_version.gd")

const KIND_MISSING_DEPENDENCY := "missing_dependency"
const KIND_VERSION_MISMATCH := "version_mismatch"
const KIND_DEPENDENCY_DISABLED := "dependency_disabled"
const KIND_DEPENDENCY_CYCLE := "dependency_cycle"
const KIND_GAME_VERSION := "game_version"
const KIND_DUPLICATE_ID := "duplicate_id"

const MAX_CASCADE_ROUNDS := 32
const MAX_CYCLE_REPORT := 12


## entries: [{id, version, manifest?, sha256?, dir?}]；options: {user_order:[], base_game_version:""}
## 返回 {ok, order, enabled, disabled:[{id,kind,reason}], warnings, errors}
func resolve(entries: Array, options: Dictionary = {}) -> Dictionary:
	var errors: Array[String] = []
	var warnings: Array[String] = []
	var by_id: Dictionary = {}
	var ids: Array[String] = []

	for entry_value: Variant in entries:
		if not (entry_value is Dictionary):
			errors.append("条目必须是对象")
			continue
		var entry: Dictionary = entry_value
		var id: String = str(entry.get("id", ""))
		if id.is_empty():
			errors.append("条目缺少 id")
			continue
		if by_id.has(id):
			errors.append("同一个 id 传入多个版本：%s（须先选定版本）" % id)
			continue
		by_id[id] = entry
		ids.append(id)
	ids.sort()

	if not errors.is_empty():
		return _result(false, [], [], [], warnings, errors)

	var order_rank: Dictionary = _rank_map(options.get("user_order", []), ids)
	var disabled: Dictionary = {}

	# 先做静态检查：game_version 与清单内依赖字段形态
	var base_game: String = str(options.get("base_game_version", ""))
	for id: String in ids:
		var entry2: Dictionary = by_id[id]
		var manifest: Dictionary = entry2.get("manifest", {})
		var constraint: String = str(manifest.get("game_version", ""))
		if not base_game.is_empty() and not constraint.is_empty():
			var verdict: Dictionary = MOD_VERSION.satisfies(base_game, constraint)
			if not bool(verdict.get("ok", false)):
				disabled[id] = {
					"id": id,
					"kind": KIND_GAME_VERSION,
					"reason": "游戏版本不满足 %s：%s" % [constraint, str(verdict.get("reason", ""))],
				}

	var final_order: Array[String] = []
	var rounds: int = 0
	var converged: bool = false
	while rounds < MAX_CASCADE_ROUNDS:
		rounds += 1
		_propagate_dependency_failures(by_id, ids, disabled, warnings)
		var topo: Dictionary = _topological(by_id, ids, disabled, order_rank, warnings)
		var cycle_members: Array = topo.get("cycle_members", [])
		if cycle_members.is_empty():
			final_order = topo.get("order", [])
			converged = true
			break
		var path: Array = _find_cycle(cycle_members, topo.get("edges", {}))
		var shown: String = " → ".join(path)
		if path.is_empty():
			shown = ",".join(cycle_members.slice(0, MAX_CYCLE_REPORT))
		for member: Variant in cycle_members:
			var member_id: String = str(member)
			if disabled.has(member_id):
				continue
			disabled[member_id] = {
				"id": member_id,
				"kind": KIND_DEPENDENCY_CYCLE,
				"reason": "加载顺序成环：%s" % shown,
			}

	if not converged:
		errors.append("依赖解析在 %d 轮内未收敛" % MAX_CASCADE_ROUNDS)
		for id3: String in ids:
			if not disabled.has(id3):
				disabled[id3] = {"id": id3, "kind": KIND_DEPENDENCY_CYCLE, "reason": "解析未收敛，保守禁用"}

	var disabled_list: Array = []
	for id4: String in ids:
		if disabled.has(id4):
			disabled_list.append((disabled[id4] as Dictionary).duplicate(true))
	var enabled: Array[String] = []
	for id5: String in final_order:
		if not disabled.has(id5):
			enabled.append(id5)
	return _result(errors.is_empty(), final_order, enabled, disabled_list, warnings, errors)


func _result(ok: bool, order: Array, enabled: Array, disabled: Array, warnings: Array[String], errors: Array[String]) -> Dictionary:
	return {
		"ok": ok,
		"order": order,
		"enabled": enabled,
		"disabled": disabled,
		"warnings": warnings,
		"errors": errors,
	}


## 用户顺序索引；未列出的排在后面，再按 id 字节序。
func _rank_map(user_order: Variant, ids: Array[String]) -> Dictionary:
	var rank: Dictionary = {}
	if user_order is Array:
		var index: int = 0
		for item: Variant in user_order:
			var id: String = str(item)
			if not rank.has(id):
				rank[id] = index
				index += 1
	for id2: String in ids:
		if not rank.has(id2):
			rank[id2] = 1000000
	return rank


## 必需依赖缺失/版本不符/被禁用时，级联禁用并反复传播到稳定。
func _propagate_dependency_failures(by_id: Dictionary, ids: Array[String], disabled: Dictionary, warnings: Array[String]) -> void:
	var changed: bool = true
	var guard: int = 0
	while changed and guard < MAX_CASCADE_ROUNDS:
		changed = false
		guard += 1
		for id: String in ids:
			if disabled.has(id):
				continue
			var entry: Dictionary = by_id[id]
			var manifest: Dictionary = entry.get("manifest", {})
			var deps: Array = manifest.get("dependencies", [])
			for dep_value: Variant in deps:
				var dep: Dictionary = dep_value
				var dep_id: String = str(dep.get("id", ""))
				var optional: bool = bool(dep.get("optional", false))
				if not by_id.has(dep_id):
					if optional:
						continue
					disabled[id] = {
						"id": id,
						"kind": KIND_MISSING_DEPENDENCY,
						"reason": "缺少必需依赖：%s" % dep_id,
					}
					changed = true
					break
				if disabled.has(dep_id):
					var upstream: Dictionary = disabled[dep_id]
					disabled[id] = {
						"id": id,
						"kind": KIND_DEPENDENCY_DISABLED,
						"reason": "依赖 %s 不可用（%s）" % [dep_id, str(upstream.get("reason", ""))],
					}
					changed = true
					break
				var target: Dictionary = by_id[dep_id]
				var verdict: Dictionary = MOD_VERSION.satisfies(str(target.get("version", "")), str(dep.get("version", "")))
				if not bool(verdict.get("ok", false)):
					disabled[id] = {
						"id": id,
						"kind": KIND_VERSION_MISMATCH,
						"reason": "依赖 %s 版本不符：%s" % [dep_id, str(verdict.get("reason", ""))],
					}
					changed = true
					break


## Kahn 拓扑；就绪集合按 (用户顺序, id) 取最小，保证跨进程一致。
## 返回 {order, cycle_members, edges}
func _topological(by_id: Dictionary, ids: Array[String], disabled: Dictionary, rank: Dictionary, warnings: Array[String]) -> Dictionary:
	var indegree: Dictionary = {}
	var children: Dictionary = {}
	var edges: Dictionary = {}
	for id: String in ids:
		if disabled.has(id):
			continue
		indegree[id] = 0

	for id2: String in ids:
		if disabled.has(id2):
			continue
		var entry: Dictionary = by_id[id2]
		var manifest: Dictionary = entry.get("manifest", {})
		var parents: Array[String] = []
		for dep_value: Variant in manifest.get("dependencies", []):
			var dep: Dictionary = dep_value
			var dep_id: String = str(dep.get("id", ""))
			if not indegree.has(dep_id):
				continue
			parents.append(dep_id)
		for after_value: Variant in manifest.get("load_after", []):
			var after_id: String = str(after_value)
			if not by_id.has(after_id):
				warnings.append("%s 的 load_after 指向未安装的 %s，已忽略该边" % [id2, after_id])
				continue
			if not indegree.has(after_id):
				continue
			parents.append(after_id)
		var seen_parent: Dictionary = {}
		for parent: String in parents:
			if seen_parent.has(parent):
				continue
			seen_parent[parent] = true
			indegree[id2] = int(indegree[id2]) + 1
			if not children.has(parent):
				children[parent] = []
			(children[parent] as Array).append(id2)
			edges["%s>%s" % [parent, id2]] = true

	var ready: Array[String] = []
	for id3: String in indegree.keys():
		if int(indegree[id3]) == 0:
			ready.append(str(id3))

	var order: Array[String] = []
	while not ready.is_empty():
		ready.sort_custom(func(a: String, b: String) -> bool:
			var ra: int = int(rank.get(a, 1000000))
			var rb: int = int(rank.get(b, 1000000))
			if ra == rb:
				return a < b
			return ra < rb
		)
		var current: String = ready.pop_front()
		order.append(current)
		for child_value: Variant in children.get(current, []):
			var child: String = str(child_value)
			indegree[child] = int(indegree[child]) - 1
			if int(indegree[child]) == 0:
				ready.append(child)

	var cycle_members: Array[String] = []
	for id4: String in indegree.keys():
		if not order.has(str(id4)):
			cycle_members.append(str(id4))
	cycle_members.sort()
	return {"order": order, "cycle_members": cycle_members, "edges": edges}


## 在剩余子图中沿边 DFS 找一条可读的回路；找不到就返回空。
func _find_cycle(nodes: Array, edges: Dictionary) -> Array:
	var node_set: Dictionary = {}
	for node: Variant in nodes:
		node_set[str(node)] = true
	for candidate: Variant in nodes:
		var found: Array = _find_cycle_from(str(candidate), node_set, edges)
		if not found.is_empty():
			return found
	return []


func _find_cycle_from(start: String, node_set: Dictionary, edges: Dictionary) -> Array:
	var stack: Array[String] = [start]
	var on_path: Dictionary = {start: true}
	var path: Array[String] = [start]

	while not stack.is_empty():
		var current: String = stack[stack.size() - 1]
		var next_node: String = ""
		for key: Variant in edges.keys():
			var parts: PackedStringArray = str(key).split(">")
			if parts.size() != 2:
				continue
			if parts[0] != current:
				continue
			if not node_set.has(parts[1]):
				continue
			if on_path.has(parts[1]):
				if parts[1] == start:
					path.append(parts[1])
					return path
				continue
			next_node = parts[1]
			break
		if next_node.is_empty():
			stack.pop_back()
			path.pop_back()
			if not path.is_empty():
				on_path.erase(current)
			continue
		stack.append(next_node)
		path.append(next_node)
		on_path[next_node] = true
		if path.size() > MAX_CYCLE_REPORT:
			break
	return []
