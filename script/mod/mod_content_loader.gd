extends RefCounted

## 模组 L1 内容装载器（清单声明的地图 + 战役）
## ── 架构定位 ──
## 系统：模组加载 ｜ 层：内容预检/注册（RefCounted，无节点）
## 职责：把 entry 的 `content.maps` / `content.campaigns` 逐项读成受控数据，
##       校验通过后向冻结注册表登记（纯字典，不注册 Resource/Node）。
## 依赖：mod_manifest 输出、map_doc、map_key、mod_campaign。
## 约束：
##   - 只读 entry.dir 下清单声明的文件；绝不扫描目录、不加载作者 .tres/.tscn。
##   - 任一地图/战役失败即整模组失败，由 ModService 回滚该模组事务。
##   - 有界：地图/战役数量、声明字节总量、单文件读取上限均先算再读。
## 调用方：
##   const MOD_CONTENT_LOADER = preload("res://script/mod/mod_content_loader.gd")
##   var loader = MOD_CONTENT_LOADER.new()
##   svc.initialize({..., "content_loader": loader.load_mod})

const MAP_DOC = preload("res://script/map/map_doc.gd")
const MAP_KEY = preload("res://script/map/map_key.gd")
const MOD_CAMPAIGN = preload("res://script/mod/mod_campaign.gd")
const MOD_PATHS = preload("res://script/mod/mod_paths.gd")

const MAX_MAPS := 128
const MAX_CAMPAIGNS := 16
const MAX_CONTENT_BYTES := 64 * 1024 * 1024
const MAX_ERRORS := 32


## 供 ModService.initialize 注入：Callable(entry, registry) -> {ok, errors}
func load_mod(entry: Dictionary, registry: RefCounted) -> Dictionary:
	var mod_id: String = str(entry.get("id", ""))
	var dir: String = str(entry.get("dir", ""))
	var manifest_value: Variant = entry.get("manifest", {})
	if mod_id.is_empty() or dir.is_empty() or not (manifest_value is Dictionary):
		return _fail(["模组条目缺少 id/dir/manifest"])
	var manifest: Dictionary = manifest_value
	var content_value: Variant = manifest.get("content", {})
	if not (content_value is Dictionary):
		return _fail(["清单缺少 content"])
	var content: Dictionary = content_value
	var maps: Array = _list(content.get("maps", []))
	var campaigns: Array = _list(content.get("campaigns", []))
	if maps.size() > MAX_MAPS:
		return _fail(["content.maps 超过 %d 项" % MAX_MAPS])
	if campaigns.size() > MAX_CAMPAIGNS:
		return _fail(["content.campaigns 超过 %d 项" % MAX_CAMPAIGNS])

	var errors: Array = []
	var budget: int = _content_bytes(manifest, maps, campaigns, errors)
	if budget > MAX_CONTENT_BYTES:
		errors.append("声明内容总量 %d 字节超过上限 %d" % [budget, MAX_CONTENT_BYTES])
	if not errors.is_empty():
		return _fail(errors)

	var known_maps: Dictionary = {}
	var map_files: Dictionary = {}
	## 传送目标校验需要整包视角：先收集引用，全部地图注册完再核对，避免"目标在后面那张图"被误杀。
	var entity_refs: Array = []
	var map_arrivals: Dictionary = {}
	for rel_value: Variant in maps:
		var rel: String = str(rel_value)
		if not _safe_rel(rel, errors):
			continue
		var doc_result: Dictionary = _load_map(dir, rel, mod_id)
		if not bool(doc_result.get("ok", false)):
			for item: Variant in doc_result.get("errors", []):
				errors.append(str(item))
			continue
		var doc: Dictionary = doc_result["doc"]
		var local_id: String = str(doc_result["map_id"])
		if known_maps.has(local_id):
			errors.append("地图 id 重复：%s（%s 与 %s）" % [local_id, str(map_files[local_id]), rel])
			continue
		known_maps[local_id] = true
		map_files[local_id] = rel
		var summary: Dictionary = doc_result["summary"]
		var descriptor: Dictionary = {
			"file": rel,
			"name": str(doc.get("name", "")),
			"w": int(summary.get("w", 0)),
			"h": int(summary.get("h", 0)),
			"layers": int(summary.get("layers", 0)),
			"palette": int(summary.get("palette", 0)),
			"entities": int(summary.get("entities", 0)),
		}
		if not bool(registry.register("map", "%s:%s" % [mod_id, local_id], descriptor)):
			errors.append("地图注册被拒绝：%s" % local_id)
		var arrival_ids: Dictionary = {}
		for arrival_value: Variant in doc.get("arrival_points", []):
			arrival_ids[str((arrival_value as Dictionary).get("arrival_id", ""))] = true
		map_arrivals[local_id] = arrival_ids
		for entity_index: int in (doc.get("entities", []) as Array).size():
			var entity: Dictionary = (doc.get("entities", []) as Array)[entity_index]
			if str(entity.get("type", "")) != "teleport":
				continue
			var props: Dictionary = entity.get("props", {})
			entity_refs.append({
				"map": local_id,
				"index": entity_index,
				"eid": str(entity.get("eid", "")),
				"target": str(props.get("target_map_key", "")),
				"arrival_id": str(props.get("target_arrival_id", "")),
			})

	for ref_value: Variant in entity_refs:
		var ref: Dictionary = ref_value
		var parsed: Dictionary = MAP_KEY.parse(str(ref["target"]))
		if not bool(parsed.get("ok", false)) or str(parsed.get("kind", "")) != "mod":
			continue      ## 基础地图目标不要求随包提供；格式已由 map_doc 校验
		var local_target: String = str(parsed.get("map_id", ""))
		if not known_maps.has(local_target):
			errors.append("%s[%d] %s：传送目标地图未随包提供：%s" % [
				str(ref["map"]), int(ref["index"]), str(ref["eid"]), local_target,
			])
			continue
		var arrival_id: String = str(ref["arrival_id"])
		if arrival_id.is_empty():
			continue      ## 空 = 使用目标图默认 PlayerSpawn
		var arrivals: Dictionary = map_arrivals.get(local_target, {})
		if not arrivals.has(arrival_id):
			errors.append("%s[%d] %s：目标入口不存在：%s#%s" % [
				str(ref["map"]), int(ref["index"]), str(ref["eid"]), local_target, arrival_id,
			])

	if not errors.is_empty():
		return _fail(errors)

	var campaign_ids: Dictionary = {}
	for rel_value2: Variant in campaigns:
		var rel2: String = str(rel_value2)
		if not _safe_rel(rel2, errors):
			continue
		var loaded: Dictionary = MOD_CAMPAIGN.load_file(dir.path_join(rel2), {
			"mod_id": mod_id,
			"known_maps": known_maps,
			"file": rel2,
		})
		if not bool(loaded.get("ok", false)):
			errors.append("%s: %s" % [rel2, MOD_CAMPAIGN.join_errors(loaded.get("errors", []))])
			continue
		var campaign: Dictionary = loaded["campaign"]
		var campaign_id: String = str(campaign.get("id", ""))
		if campaign_ids.has(campaign_id):
			errors.append("战役 id 重复：%s（%s 与 %s）" % [campaign_id, str(campaign_ids[campaign_id]), rel2])
			continue
		campaign_ids[campaign_id] = rel2
		if not bool(registry.register("campaign", campaign_id, campaign)):
			errors.append("战役注册被拒绝：%s" % campaign_id)

	if not errors.is_empty():
		return _fail(errors)
	return {"ok": true, "errors": []}


func _load_map(dir: String, rel: String, mod_id: String) -> Dictionary:
	var path: String = dir.path_join(rel)
	var loaded: Dictionary = MAP_DOC.load_file(path)
	if not bool(loaded.get("ok", false)):
		return {"ok": false, "errors": ["%s: %s" % [rel, MAP_DOC.join_errors(loaded.get("errors", []))]],
			"doc": {}, "map_id": "", "summary": {}}
	var doc: Dictionary = loaded["doc"]
	var validated: Dictionary = MAP_DOC.validate(doc, {
		"require_catalog": true,
		"expected_mod_id": mod_id,
	})
	if not bool(validated.get("ok", false)):
		return {"ok": false, "errors": ["%s: %s" % [rel, MAP_DOC.join_errors(validated.get("errors", []))]],
			"doc": {}, "map_id": "", "summary": {}}
	var doc_id: String = str(doc.get("id", ""))
	var parts: PackedStringArray = doc_id.split(":", true, 1)
	if parts.size() != 2 or not MAP_KEY.is_valid_local_id(parts[1]):
		return {"ok": false, "errors": ["%s: 文档 id 无法取本地地图 id" % rel],
			"doc": {}, "map_id": "", "summary": {}}
	return {
		"ok": true,
		"errors": [],
		"doc": doc,
		"map_id": parts[1],
		"summary": validated.get("summary", {}),
	}


## 按清单 files 的声明尺寸累计内容预算；缺失/角色不符直接报错。
func _content_bytes(manifest: Dictionary, maps: Array, campaigns: Array, errors: Array) -> int:
	var sizes: Dictionary = {}
	var files_value: Variant = manifest.get("files", [])
	if files_value is Array:
		for file_value: Variant in files_value:
			if not (file_value is Dictionary):
				continue
			var f: Dictionary = file_value
			sizes[str(f.get("path", ""))] = {
				"size": int(f.get("size", -1)),
				"role": str(f.get("role", "")),
			}
	var total: int = 0
	for list_value: Variant in [maps, campaigns]:
		for rel_value: Variant in (list_value as Array):
			var rel: String = str(rel_value)
			if not sizes.has(rel):
				errors.append("内容文件未在 files 声明：%s" % rel)
				continue
			var info: Dictionary = sizes[rel]
			if str(info.get("role", "")) != "runtime":
				errors.append("内容文件 role 不是 runtime：%s" % rel)
				continue
			var size: int = int(info.get("size", -1))
			if size < 0:
				errors.append("内容文件缺少合法 size：%s" % rel)
				continue
			total += size
	return total


func _safe_rel(rel: String, errors: Array) -> bool:
	var norm: Dictionary = MOD_PATHS.normalize(rel)
	if not bool(norm.get("ok", false)):
		errors.append("内容路径非法：%s（%s）" % [rel, str(norm.get("error", ""))])
		return false
	return true


func _list(value: Variant) -> Array:
	return value if value is Array else []


func _fail(errors: Array) -> Dictionary:
	var cut: Array = errors.slice(0, MAX_ERRORS)
	if errors.size() > MAX_ERRORS:
		cut.append("另有 %d 条错误未列出" % (errors.size() - MAX_ERRORS))
	return {"ok": false, "errors": cut}
