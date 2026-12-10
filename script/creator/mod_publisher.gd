extends RefCounted

## 地图编辑器 → 可安装模组包（发布层）
## ── 架构定位 ──
## 系统：创作工坊 ｜ 层：发布（RefCounted，无节点）
## 职责：把编辑器地图编译成 L1 模组包：mod.json + maps/*.l3dmap + campaigns/*.json + preview.png，
##       写成 STORE 方式的 ZIP，再交给 `ModStore.install_package()` 走正式安装事务并写入 pending。
## 依赖：map_doc、map_key、mod_manifest、mod_store、mod_package（复用其 CRC-32 与校验规则）。
## 约束：
##   - 不自己解包/落盘到 installed：安装必须经过 ModStore，否则会绕开哈希核验与冲突检查。
##   - 包内只放编辑器真正产出的东西；不写作者脚本、不引用原战役资源、不写 `res://`。
##   - ZIP 只写 STORE（方法 0）、UTF-8 标志、无数据描述符、无目录条目 —— 与读取器的白名单一致。
##   - 版本目录不可变：同版本内容变了会安装失败，必须提升 version（不静默覆盖）。
## 调用方：
##   const MOD_PUBLISHER = preload("res://script/creator/mod_publisher.gd")
##   var result: Dictionary = MOD_PUBLISHER.new().publish({...})

const MAP_DOC = preload("res://script/map/map_doc.gd")
const MAP_KEY = preload("res://script/map/map_key.gd")
const MOD_MANIFEST = preload("res://script/mod/mod_manifest.gd")
const MOD_PACKAGE = preload("res://script/mod/mod_package.gd")
const MOD_STORE = preload("res://script/mod/mod_store.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")
const MAP_THUMBNAIL = preload("res://script/creator/map_thumbnail.gd")

const MANIFEST_SCHEMA_VERSION := 1
const MOD_API_VERSION := 1
const DEFAULT_OUTPUT_ROOT := "user://creator/published"
const DEFAULT_STORE_ROOT := "user://mods"
const PREVIEW_PATH := "preview.png"
const PREVIEW_MAX_W := 1200
const PREVIEW_MAX_H := 700
const PREVIEW_MAX_CELLS := 16384
const MAX_MAPS := 128
const MAX_ERRORS := 24

## 实体类型 → 能力名。清单必须声明用到的能力，否则内容装载通过但能力契约说谎。
## 这里只映射**文档层真的能构建**的类型；`MapDoc.SUPPORTED_ENTITY_TYPES` 新增一类时，
## 必须同时在这里补能力名——否则发布会报 `entity_capability`，而不是静默漏声明。
const ENTITY_CAPABILITIES := {
	"spawn_zone": "entity.spawn_zone.v1",
	"teleport": "entity.teleport.v1",
}


static func error(code: String, path: String, message: String) -> Dictionary:
	return {"code": code, "path": path, "message": message}


static func join_errors(errors: Array) -> String:
	var parts: Array[String] = []
	for item: Variant in errors:
		if item is Dictionary:
			parts.append("%s@%s: %s" % [
				str((item as Dictionary).get("code", "")),
				str((item as Dictionary).get("path", "")),
				str((item as Dictionary).get("message", "")),
			])
		else:
			parts.append(str(item))
	return "; ".join(parts)


## 只打包不安装。返回 {ok, zip_path, manifest, files, errors}
func build(input: Dictionary, opts: Dictionary = {}) -> Dictionary:
	var errors: Array = []
	var prepared: Dictionary = _prepare(input, errors)
	if not errors.is_empty():
		return _fail(errors, "")

	var manifest: Dictionary = prepared["manifest"]
	var payload: Array = prepared["payload"]
	var text: String = JSON.stringify(manifest, "\t") + "\n"

	var entries: Array = [{"path": "mod.json", "bytes": text.to_utf8_buffer()}]
	for item: Variant in payload:
		var file: Dictionary = item
		entries.append({"path": str(file["path"]), "bytes": file["bytes"]})

	var zip_bytes: PackedByteArray = zip_store(entries)
	if zip_bytes.is_empty():
		return _fail([error("zip_build", "", "生成 ZIP 失败")], "")

	var out_root: String = str(opts.get("output_root", DEFAULT_OUTPUT_ROOT))
	var mod_id: String = str(manifest["id"])
	var version: String = str(manifest["version"])
	var zip_path: String = out_root.path_join(mod_id).path_join("%s-%s.zip" % [mod_id, version])
	if DirAccess.make_dir_recursive_absolute(zip_path.get_base_dir()) != OK:
		return _fail([error("output_dir", "output_root", "无法创建输出目录：%s" % zip_path.get_base_dir())], "")
	var file: FileAccess = FileAccess.open(zip_path, FileAccess.WRITE)
	if file == null:
		return _fail([error("output_write", "zip_path", "无法写入 %s" % zip_path)], "")
	file.store_buffer(zip_bytes)
	file.close()

	return {
		"ok": true,
		"zip_path": zip_path,
		"manifest": manifest,
		"files": payload.map(func(item): return str((item as Dictionary)["path"])),
		"bytes": zip_bytes.size(),
		"errors": [],
	}


## 打包 + 正式安装 + 写入 pending（下次启动生效）。返回 {ok, ..., install, pending, errors}
func publish(input: Dictionary, opts: Dictionary = {}) -> Dictionary:
	var built: Dictionary = build(input, opts)
	if not bool(built.get("ok", false)):
		return built

	var store: RefCounted = MOD_STORE.new(str(opts.get("store_root", DEFAULT_STORE_ROOT)))
	var installed: Dictionary = store.call("install_package", str(built["zip_path"]))
	if not bool(installed.get("ok", false)):
		var install_errors: Array = [error("install_failed", "", str(installed.get("errors", [])))]
		return _fail(install_errors, str(built["zip_path"]))

	var pending: Dictionary = _enable(store, installed, bool(opts.get("enable", true)))
	built["install"] = installed
	built["pending"] = pending
	if not bool(pending.get("ok", false)):
		built["ok"] = false
		built["errors"] = [error("enable_failed", "", str(pending.get("errors", [])))]
	return built


## 包内条目清单（不含 mod.json），供 UI 展示"这次会发布什么"。
func describe(input: Dictionary) -> Dictionary:
	var errors: Array = []
	var prepared: Dictionary = _prepare(input, errors)
	if not errors.is_empty():
		return {"ok": false, "errors": errors, "summary": {}}
	var manifest: Dictionary = prepared["manifest"]
	var files: Array = []
	for item: Variant in prepared["payload"]:
		var file: Dictionary = item
		files.append({"path": str(file["path"]), "size": (file["bytes"] as PackedByteArray).size()})
	return {
		"ok": true,
		"errors": [],
		"summary": {
			"id": str(manifest["id"]),
			"version": str(manifest["version"]),
			"capabilities": manifest["required_capabilities"],
			"files": files,
		},
	}


# ── 组装 ─────────────────────────────────────────────

func _prepare(input: Dictionary, errors: Array) -> Dictionary:
	var mod_id: String = str(input.get("mod_id", "")).strip_edges()
	var version: String = str(input.get("version", "")).strip_edges()
	if not MAP_KEY.is_valid_mod_id(mod_id):
		errors.append(error("mod_id_invalid", "mod_id", "模组 ID 只允许小写字母/数字/点/下划线，例如 author.demo"))
	if version.is_empty():
		version = "1.0.0"

	var maps_value: Variant = input.get("maps", [])
	if not (maps_value is Array) or (maps_value as Array).is_empty():
		errors.append(error("maps_empty", "maps", "至少需要一张地图"))
		return {}
	var maps: Array = maps_value
	if maps.size() > MAX_MAPS:
		errors.append(error("maps_too_many", "maps", "地图数量超过 %d" % MAX_MAPS))
		return {}

	var payload: Array = []
	var map_keys: Array = []
	var content_maps: Array = []
	var capabilities: Dictionary = {"map.v1": true, "campaign.v1": true}
	var has_arrivals := false
	var used_entities: Dictionary = {}

	for i: int in maps.size():
		var item: Variant = maps[i]
		if not (item is Dictionary):
			errors.append(error("map_entry", "maps[%d]" % i, "必须是 {local_id, doc} 对象"))
			continue
		var entry: Dictionary = item
		var local_id: String = str(entry.get("local_id", "")).strip_edges()
		var doc_value: Variant = entry.get("doc", null)
		if not (doc_value is Dictionary):
			errors.append(error("map_doc", "maps[%d].doc" % i, "缺少地图文档"))
			continue
		var doc: Dictionary = doc_value
		var doc_id: String = str(doc.get("id", ""))
		## 文档 id 是 `<mod_id>:<local_id>`；MapKey（`mod://`）只用于关卡引用，两者别混用。
		var id_parts: PackedStringArray = doc_id.split(":", true, 1)
		if id_parts.size() != 2 or not MAP_KEY.is_valid_mod_id(id_parts[0]) \
				or not MAP_KEY.is_valid_local_id(id_parts[1]):
			errors.append(error("map_doc_id", "maps[%d].doc.id" % i, "地图文档 id 不是 <mod_id>:<local_id>：%s" % doc_id))
			continue
		if id_parts[0] != mod_id:
			errors.append(error("map_doc_mod", "maps[%d].doc.id" % i, "地图命名空间与模组不一致：%s" % doc_id))
			continue
		local_id = id_parts[1] if local_id.is_empty() else local_id
		if local_id != id_parts[1]:
			errors.append(error("map_local_mismatch", "maps[%d].local_id" % i,
				"local_id=%s 与文档 ID=%s 不一致" % [local_id, doc_id]))
			continue
		if map_keys.has(local_id):
			errors.append(error("map_duplicate", "maps[%d].local_id" % i, "地图 ID 重复：%s" % local_id))
			continue

		var validated: Dictionary = MAP_DOC.validate(doc, {"require_catalog": true})
		if not bool(validated.get("ok", false)):
			for item_error: Variant in validated.get("errors", []):
				errors.append(error("map_invalid", "maps[%d]" % i, join_errors([item_error])))
			continue

		map_keys.append(local_id)
		var rel: String = "maps/%s.l3dmap" % local_id
		content_maps.append(rel)
		payload.append({"path": rel, "bytes": (JSON.stringify(doc, "\t") + "\n").to_utf8_buffer()})

		if not (doc.get("arrival_points", []) as Array).is_empty():
			has_arrivals = true
		for entity_value: Variant in doc.get("entities", []):
			var entity: Dictionary = entity_value
			used_entities[str(entity.get("type", ""))] = true

	if not errors.is_empty():
		return {}

	if has_arrivals:
		capabilities["arrival_points.v1"] = true
	for entity_type: Variant in used_entities.keys():
		var cap: String = str(ENTITY_CAPABILITIES.get(str(entity_type), ""))
		if cap.is_empty():
			errors.append(error("entity_capability", "maps", "实体类型未开放能力映射：%s" % str(entity_type)))
			continue
		capabilities[cap] = true
	if not errors.is_empty():
		return {}

	## 战役：默认一张地图一个关卡；local_id 缺省用 "campaign"。
	var campaign_value: Variant = input.get("campaign", {})
	var campaign_input: Dictionary = campaign_value if campaign_value is Dictionary else {}
	var campaign_local: String = str(campaign_input.get("local_id", "")).strip_edges()
	if campaign_local.is_empty():
		campaign_local = "campaign"
	if not MAP_KEY.is_valid_local_id(campaign_local):
		errors.append(error("campaign_id_invalid", "campaign.local_id", "战役 ID 不合法：%s" % campaign_local))
		return {}
	var levels: Array = []
	for local_id_value: Variant in input.get("levels", map_keys):
		var text: String = str(local_id_value)
		levels.append(text if text.contains("://") else MAP_KEY.make_mod(mod_id, text))
	if levels.is_empty():
		for local_id_value2: Variant in map_keys:
			levels.append(MAP_KEY.make_mod(mod_id, str(local_id_value2)))

	var campaign_doc: Dictionary = {
		"schema_version": 1,
		"id": "%s:%s" % [mod_id, campaign_local],
		"name": str(campaign_input.get("name", input.get("mod_name", "我的战役"))),
		"description": str(campaign_input.get("description", "")),
		"index": int(campaign_input.get("index", 0)),
		"levels": levels,
	}
	var campaign_rel: String = "campaigns/%s.json" % campaign_local
	payload.append({"path": campaign_rel, "bytes": (JSON.stringify(campaign_doc, "\t") + "\n").to_utf8_buffer()})

	var preview_bytes: PackedByteArray = _preview_png(maps)
	if preview_bytes.is_empty():
		errors.append(error("preview_failed", "preview.png", "无法生成预览图"))
		return {}
	payload.append({"path": PREVIEW_PATH, "bytes": preview_bytes})

	## 清单最后生成：文件哈希直接取自已编码的字节，避免"先算后改"的漂移。
	var files: Array = []
	for item2: Variant in payload:
		var file: Dictionary = item2
		var bytes: PackedByteArray = file["bytes"]
		files.append({
			"path": str(file["path"]),
			"size": bytes.size(),
			"sha256": sha256_hex(bytes),
			"role": "ui_preview" if str(file["path"]) == PREVIEW_PATH else "runtime",
		})
	files.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["path"]) < str(b["path"]))

	var cap_list: Array = capabilities.keys()
	cap_list.sort()
	## 清单要求 author 非空：留空时给占位作者，而不是让发布在最后一步失败。
	var author: String = str(input.get("author", "")).strip_edges()
	if author.is_empty():
		author = "匿名作者"
	var manifest: Dictionary = {
		"schema_version": MANIFEST_SCHEMA_VERSION,
		"mod_api_version": MOD_API_VERSION,
		"id": mod_id,
		"version": version,
		"author": author,
		"type": "campaign",
		"game_version": str(input.get("game_version", _game_version())),
		"name": str(input.get("mod_name", mod_id)),
		"description": _description(input, mod_id),
		"required_capabilities": cap_list,
		"tags": ["editor"],
		"content": {"campaigns": [campaign_rel], "maps": content_maps},
		"files": files,
		"multiplayer": {"compatible": false},
		"save_safe": false,
		"cosmetic_only": false,
	}

	var validator: RefCounted = MOD_MANIFEST.new()
	if not bool(validator.call("validate", manifest)):
		for message: Variant in validator.call("errors"):
			errors.append(error("manifest_invalid", "", str(message)))
		return {}

	return {
		"manifest": validator.call("manifest"),
		"payload": payload,
		"map_keys": map_keys,
	}


# ── 启用（pending） ──────────────────────────────────

## 安装成功后写入 pending：只改「下次启动生效」的那份配置，绝不动当前 active。
func _enable(store: RefCounted, installed: Dictionary, enable: bool) -> Dictionary:
	if not enable:
		return {"ok": true, "applied": false, "errors": []}
	var id: String = str(installed.get("id", ""))
	var version: String = str(installed.get("version", ""))
	var sha: String = str(installed.get("sha256", ""))
	var loaded: Dictionary = store.call("load_state")
	if bool(loaded.get("corrupted", false)):
		return {"ok": false, "applied": false, "errors": loaded.get("errors", [])}
	var state: Dictionary = loaded["state"]
	var pending: Dictionary = state.get("pending", {})
	var mods: Array = []
	for mod_value: Variant in pending.get("mods", []):
		var mod: Dictionary = mod_value
		if str(mod.get("id", "")) != id:
			mods.append(mod)
	mods.append({"id": id, "version": version, "sha256": sha})
	var order: Array = []
	for id_value: Variant in pending.get("order", []):
		if str(id_value) != id:
			order.append(str(id_value))
	order.append(id)
	var result: Dictionary = store.call("set_pending", order, mods)
	return {
		"ok": bool(result.get("ok", false)),
		"applied": bool(result.get("ok", false)),
		"order": result.get("order", []),
		"errors": result.get("errors", []),
	}


# ── 预览图 ───────────────────────────────────────────

## 用地图自身的地面/装饰层拼一张 PNG。
## 实现已抽到 `MAP_THUMBNAIL`，战役关卡列表与发布预览共用同一份渲染（含 RLE 解码）。
func _preview_png(maps: Array) -> PackedByteArray:
	if maps.is_empty():
		return PackedByteArray()
	return MAP_THUMBNAIL.render_png((maps[0] as Dictionary).get("doc", {}), {
		"max_w": PREVIEW_MAX_W,
		"max_h": PREVIEW_MAX_H,
		"max_cells": PREVIEW_MAX_CELLS,
	})


# ── ZIP（STORE） ─────────────────────────────────────

## 写 STORE 方式的 ZIP。条目顺序固定（mod.json 在首位，其余按路径排序），便于比对与复现。
static func zip_store(entries: Array) -> PackedByteArray:
	if entries.is_empty():
		return PackedByteArray()
	var ordered: Array = []
	var manifest_entry: Variant = null
	for item: Variant in entries:
		var entry: Dictionary = item
		if str(entry["path"]) == "mod.json":
			manifest_entry = entry
		else:
			ordered.append(entry)
	ordered.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["path"]) < str(b["path"]))
	if manifest_entry != null:
		ordered.push_front(manifest_entry)

	var local: PackedByteArray = PackedByteArray()
	var central: PackedByteArray = PackedByteArray()
	var offsets: Array = []
	for item2: Variant in ordered:
		var entry2: Dictionary = item2
		var path: String = str(entry2["path"])
		var data: PackedByteArray = entry2["bytes"]
		var name_bytes: PackedByteArray = path.to_utf8_buffer()
		var crc: int = MOD_PACKAGE.crc32_value(data)
		offsets.append(local.size())
		local.append_array(_u32(0x04034b50))
		local.append_array(_u16(20))
		local.append_array(_u16(0x0800))
		local.append_array(_u16(0))
		local.append_array(_u16(0))
		local.append_array(_u16(0))
		local.append_array(_u32(crc))
		local.append_array(_u32(data.size()))
		local.append_array(_u32(data.size()))
		local.append_array(_u16(name_bytes.size()))
		local.append_array(_u16(0))
		local.append_array(name_bytes)
		local.append_array(data)

	var cd_offset: int = local.size()
	for i: int in ordered.size():
		var entry3: Dictionary = ordered[i]
		var path3: String = str(entry3["path"])
		var data3: PackedByteArray = entry3["bytes"]
		var name_bytes3: PackedByteArray = path3.to_utf8_buffer()
		central.append_array(_u32(0x02014b50))
		central.append_array(_u16(20))
		central.append_array(_u16(20))
		central.append_array(_u16(0x0800))
		central.append_array(_u16(0))
		central.append_array(_u16(0))
		central.append_array(_u16(0))
		central.append_array(_u32(MOD_PACKAGE.crc32_value(data3)))
		central.append_array(_u32(data3.size()))
		central.append_array(_u32(data3.size()))
		central.append_array(_u16(name_bytes3.size()))
		central.append_array(_u16(0))
		central.append_array(_u16(0))
		central.append_array(_u16(0))
		central.append_array(_u16(0))
		central.append_array(_u32(0))
		central.append_array(_u32(int(offsets[i])))
		central.append_array(name_bytes3)

	var out: PackedByteArray = local.duplicate()
	out.append_array(central)
	out.append_array(_u32(0x06054b50))
	out.append_array(_u16(0))
	out.append_array(_u16(0))
	out.append_array(_u16(ordered.size()))
	out.append_array(_u16(ordered.size()))
	out.append_array(_u32(central.size()))
	out.append_array(_u32(cd_offset))
	out.append_array(_u16(0))
	return out


static func _u16(value: int) -> PackedByteArray:
	var buffer: PackedByteArray = PackedByteArray()
	buffer.resize(2)
	buffer.encode_u16(0, value & 0xFFFF)
	return buffer


static func _u32(value: int) -> PackedByteArray:
	var buffer: PackedByteArray = PackedByteArray()
	buffer.resize(4)
	buffer.encode_u32(0, value & 0xFFFFFFFF)
	return buffer


# ── 杂项 ─────────────────────────────────────────────

static func sha256_hex(bytes: PackedByteArray) -> String:
	var ctx: HashingContext = HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


static func _game_version() -> String:
	var version: String = str(ProjectSettings.get_setting("application/config/version", "0.0.0"))
	return version if not version.is_empty() else "0.0.0"


## 清单要求 description 非空；留空时给一句可读的默认说明，而不是让发布失败。
static func _description(input: Dictionary, mod_id: String) -> String:
	var text: String = str(input.get("description", "")).strip_edges()
	if not text.is_empty():
		return text
	return "《%s》由地图编辑器发布。" % str(input.get("mod_name", mod_id))


func _fail(errors: Array, zip_path: String) -> Dictionary:
	var capped: Array = errors
	if capped.size() > MAX_ERRORS:
		capped = capped.slice(0, MAX_ERRORS)
	return {"ok": false, "zip_path": zip_path, "manifest": {}, "files": [], "errors": capped}
