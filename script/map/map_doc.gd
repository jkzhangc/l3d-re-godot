extends RefCounted

## `.l3dmap` 文档解析与严格校验
## ── 架构定位 ──
## 系统：创作工坊 / 地图 ｜ 层：数据校验（RefCounted，无节点）
## 职责：有界读取 → 结构/字段/值域 → 图块引用 → 图层解码（raw / RLE）。
##       只产出规范化的纯数据，不创建节点、不加载作者资源。
## 依赖：script/mod/mod_json.gd（有界严格 JSON）、script/map/tile_catalog.gd、map_key.gd。
## 约束：
##   - 未知字段一律拒绝；长度/层数/格数先算再分配，防压缩与分配炸弹。
##   - `cell_palette` 下标是地图局部编码，不是持久身份；持久身份只认 tile_id/revision。
##   - 本版只支持 `format_version=1`、32px 格、alternative=0；其余显式报错不静默降级。
## 调用方：
##   const MAP_DOC = preload("res://script/map/map_doc.gd")
##   var loaded: Dictionary = MAP_DOC.load_file("user://mods/.../maps/a.l3dmap")

const MOD_JSON = preload("res://script/mod/mod_json.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")
const MAP_KEY = preload("res://script/map/map_key.gd")

const FORMAT := "l3dmap"
const FORMAT_VERSION := 1
const TILE_SIZE := 32
const MAX_DOC_BYTES := 16 * 1024 * 1024
const MAX_SIZE := 512
const MAX_LAYERS := 16
const MAX_PALETTE := 4096
const MAX_ENTITIES := 10000
const MAX_ARRIVALS := 256
const MAX_TOTAL_CELLS := 1048576
const MAX_ERRORS := 64

const ROLES := ["ground", "decor", "upper"]
const PARENTS := ["map", "actors"]
const ENCODINGS := ["raw", "rle"]
const ADDITION_KEYS := ["actor_block", "projectile_block", "light_occlusion"]

## 首批开放的可摆放实体：只映射已有玩法脚本，不提供通用 scene/props 注入。
const SUPPORTED_ENTITY_TYPES: Array[String] = ["spawn_zone", "teleport"]

## 实体属性白名单（type → props）。kind 决定读取方式，未列出的字段一律拒绝。
## 值域是**数据合法性**上限，不是玩法手感参数；运行时节点仍用各自脚本的默认值。
const ENTITY_SCHEMAS := {
	"spawn_zone": {
		"zone_size": {"kind": "vec2_int", "lo": 16, "hi": 1024, "default": [64, 64]},
		"zone_type": {"kind": "int", "lo": 0, "hi": 2, "default": 0},
		"enabled": {"kind": "bool", "default": true},
		"max_spawns": {"kind": "int", "lo": 0, "hi": 32, "default": 5},
		"ambient_budget": {"kind": "int", "lo": 0, "hi": 32, "default": 6},
		"ambient_spawn_interval_min": {"kind": "float", "lo": 1.0, "hi": 600.0, "default": 8.0},
		"ambient_spawn_interval_max": {"kind": "float", "lo": 1.0, "hi": 600.0, "default": 16.0},
		"facing": {"kind": "int", "lo": 0, "hi": 3, "default": 0},
		"random_facing": {"kind": "bool", "default": false},
	},
	"teleport": {
		"target_map_key": {"kind": "map_key", "required": true, "default": ""},
		"target_arrival_id": {"kind": "id_ref", "default": ""},
		"use_target_arrival_position": {"kind": "bool", "default": false},
		"target_position": {"kind": "vec2", "lo": -100000.0, "hi": 100000.0, "default": [0, 0]},
		"capture_checkpoint": {"kind": "bool", "default": true},
		"interaction_mode": {"kind": "int", "lo": 0, "hi": 1, "default": 0},
		"interact_label": {"kind": "text", "max": 24, "default": "前往"},
	},
}

const DOC_KEYS := [
	"format", "format_version", "id", "name", "size", "tile_size", "tile_catalog",
	"cell_palette", "layers", "actor_container", "collision_additions", "player_spawn",
	"arrival_points", "camera", "director", "entities", "env", "meta",
]
const LAYER_KEYS := ["lid", "role", "parent", "transform", "z_index", "y_sort", "encoding", "data"]
const TRANSFORM_KEYS := ["position", "rotation", "scale"]
const PALETTE_KEYS := ["tile_id", "revision", "flip_h", "flip_v", "transpose"]
const CATALOG_KEYS := ["catalog_id", "catalog_version", "catalog_hash"]
const CONTAINER_KEYS := ["cid", "parent", "name", "y_sort"]
const ARRIVAL_KEYS := ["arrival_id", "x", "y"]
const CAMERA_KEYS := ["zoom", "bounds_margin", "bound_layers"]
const ENTITY_KEYS := ["eid", "type", "x", "y", "parent", "props"]
const ENV_KEYS := ["bgm", "bgs"]
const META_KEYS := ["tags", "players"]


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


## 读取文件。先看实际字节再解析；不存在/超限/JSON 非法都返回 {ok:false, errors}。
static func load_file(path: String, max_bytes: int = MAX_DOC_BYTES) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"ok": false, "doc": {}, "errors": [error("doc_missing", "", "文件不存在：%s" % path)]}
	var f: FileAccess = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "doc": {}, "errors": [error("doc_unreadable", "", "无法读取：%s" % path)]}
	var size: int = int(f.get_length())
	if size > max_bytes:
		f.close()
		return {"ok": false, "doc": {}, "errors": [error("doc_too_large", "", "文档 %d 字节超过上限 %d" % [size, max_bytes])]}
	var bytes: PackedByteArray = f.get_buffer(size)
	f.close()
	return parse_bytes(bytes, max_bytes)


static func parse_bytes(bytes: PackedByteArray, max_bytes: int = MAX_DOC_BYTES) -> Dictionary:
	if bytes.size() > max_bytes:
		return {"ok": false, "doc": {}, "errors": [error("doc_too_large", "", "文档 %d 字节超过上限 %d" % [bytes.size(), max_bytes])]}
	var parser: RefCounted = MOD_JSON.new()
	var parsed: Variant = parser.call("parse_bytes", bytes, max_bytes)
	var parse_error: String = str(parser.call("last_error"))
	if not parse_error.is_empty() or parsed == null:
		return {"ok": false, "doc": {}, "errors": [error("doc_json_invalid", "", parse_error if not parse_error.is_empty() else "JSON 解析失败")]}
	if not (parsed is Dictionary):
		return {"ok": false, "doc": {}, "errors": [error("doc_not_object", "", "顶层必须是对象")]}
	return {"ok": true, "doc": parsed, "errors": []}


## 深度校验。opts:
##   require_catalog: bool = true    必须能加载并匹配内置目录
##   expected_mod_id: String = ""    模组键装载时校验文档 id 命名空间
##   expected_map_id: String = ""    模组键装载时校验本地 id
## 返回 {ok, errors, summary:{w,h,layers,palette,entities,cells}}
static func validate(doc: Variant, opts: Dictionary = {}) -> Dictionary:
	var errors: Array = []
	if not (doc is Dictionary):
		errors.append(error("doc_not_object", "", "顶层必须是对象"))
		return {"ok": false, "errors": errors, "summary": {}}
	var d: Dictionary = doc
	_check_keys(d, DOC_KEYS, "", errors)

	if str(d.get("format", "")) != FORMAT:
		errors.append(error("format_unknown", "format", "必须是 %s" % FORMAT))
	var format_version: int = _read_int(d, "format_version", "", -1, 1 << 30, errors, -1)
	if format_version != FORMAT_VERSION:
		errors.append(error("format_version_unsupported", "format_version",
			"本版只支持 %d，收到 %s" % [FORMAT_VERSION, str(d.get("format_version", ""))]))

	var doc_id: String = _read_string(d, "id", "", 160, errors)
	_check_doc_id(doc_id, str(opts.get("expected_mod_id", "")), str(opts.get("expected_map_id", "")), errors)
	_read_string(d, "name", "", 120, errors)

	var size: Dictionary = _read_dict(d, "size", "", errors)
	_check_keys(size, ["w", "h"], "size", errors)
	var w: int = _read_int(size, "w", "size", 1, MAX_SIZE, errors, 0)
	var h: int = _read_int(size, "h", "size", 1, MAX_SIZE, errors, 0)
	var tile_size: int = _read_int(d, "tile_size", "", 0, 4096, errors, 0)
	if tile_size != TILE_SIZE:
		errors.append(error("tile_size_unsupported", "tile_size",
			"本版只支持 %dpx，收到 %d" % [TILE_SIZE, tile_size]))

	_validate_catalog(d, bool(opts.get("require_catalog", true)), errors)
	var palette: Array = _validate_palette(d, errors)

	var layers: Array = _validate_layers(d, w, h, palette.size(), errors)
	var container: Dictionary = _validate_actor_container(d, errors)
	_validate_additions(d, w, h, errors)
	_validate_spawn(d, w, h, errors)
	_validate_arrivals(d, w, h, errors)
	_validate_camera(d, layers, errors)
	_validate_director(d, errors)
	var entities: Array = _validate_entities(d, w, h, container, str(opts.get("expected_mod_id", "")), errors)
	_validate_env(d, errors)
	_validate_meta(d, errors)
	## 总格数按「每层整图 + 每个附加层整图」估算，纯数据运算，不分配。
	var addition_count: int = 0
	if d.get("collision_additions", null) is Dictionary:
		addition_count = (d["collision_additions"] as Dictionary).size()
	var cells_budget: int = w * h * (layers.size() + addition_count)
	if cells_budget > MAX_TOTAL_CELLS:
		errors.append(error("cells_budget_exceeded", "", "总格数 %d 超过上限 %d" % [cells_budget, MAX_TOTAL_CELLS]))

	return {
		"ok": errors.is_empty(),
		"errors": _capped(errors),
		"summary": {
			"w": w,
			"h": h,
			"layers": layers.size(),
			"palette": palette.size(),
			"entities": entities.size(),
			"cells": cells_budget,
		},
	}


## 解码一个 raw/RLE 数据块。期望长度 exact_cells；值域 [-1, max_value]。
## 返回 {ok, cells: PackedInt32Array, errors}
static func decode_block(block: Dictionary, exact_cells: int, max_value: int) -> Dictionary:
	var encoding: String = str(block.get("encoding", ""))
	if not ENCODINGS.has(encoding):
		return {"ok": false, "cells": PackedInt32Array(), "errors": [error("encoding_unsupported", "encoding", "只支持 raw/rle")]}
	var raw: Variant = block.get("data", null)
	if encoding == "raw":
		return _decode_raw(raw, exact_cells, max_value)
	return _decode_rle(raw, exact_cells, max_value)


static func _decode_raw(raw: Variant, exact_cells: int, max_value: int) -> Dictionary:
	if not (raw is Array):
		return {"ok": false, "cells": PackedInt32Array(), "errors": [error("data_not_array", "data", "raw 必须是整数数组")]}
	var arr: Array = raw
	if arr.size() != exact_cells:
		return {"ok": false, "cells": PackedInt32Array(), "errors": [error("data_length_mismatch", "data",
			"长度 %d ≠ %d" % [arr.size(), exact_cells])]}
	var out := PackedInt32Array()
	out.resize(exact_cells)
	for i: int in exact_cells:
		var value: Variant = arr[i]
		if not (value is int):
			return {"ok": false, "cells": PackedInt32Array(), "errors": [error("data_not_int", "data[%d]" % i, "必须是整数")]}
		var v: int = value
		if v < -1 or v > max_value:
			return {"ok": false, "cells": PackedInt32Array(), "errors": [error("data_out_of_range", "data[%d]" % i,
				"值 %d 超出 [-1, %d]" % [v, max_value])]}
		out[i] = v
	return {"ok": true, "cells": out, "errors": []}


static func _decode_rle(raw: Variant, exact_cells: int, max_value: int) -> Dictionary:
	if not (raw is String) or (raw as String).is_empty():
		return {"ok": false, "cells": PackedInt32Array(), "errors": [error("data_not_string", "data", "RLE 必须是 Base64 字符串")]}
	var bytes: PackedByteArray = Marshalls.base64_to_raw(raw as String)
	if bytes.is_empty() or bytes.size() % 8 != 0:
		return {"ok": false, "cells": PackedInt32Array(), "errors": [error("rle_bad_base64", "data",
			"Base64 解码为空或字节数不是 8 的倍数（%d）" % bytes.size())]}
	var out := PackedInt32Array()
	var total: int = 0
	var offset: int = 0
	while offset < bytes.size():
		var run: int = bytes.decode_s32(offset)
		var value: int = bytes.decode_s32(offset + 4)
		offset += 8
		if run <= 0:
			return {"ok": false, "cells": PackedInt32Array(), "errors": [error("rle_bad_run", "data", "run 必须为正数（%d）" % run)]}
		if value < -1 or value > max_value:
			return {"ok": false, "cells": PackedInt32Array(), "errors": [error("rle_bad_value", "data",
				"值 %d 超出 [-1, %d]" % [value, max_value])]}
		total += run
		if total > exact_cells:
			return {"ok": false, "cells": PackedInt32Array(), "errors": [error("rle_overflow", "data",
				"展开长度 %d 超过 %d" % [total, exact_cells])]}
		out.resize(total)
		for i: int in range(total - run, total):
			out[i] = value
	if total != exact_cells:
		return {"ok": false, "cells": PackedInt32Array(), "errors": [error("rle_short", "data",
			"展开长度 %d ≠ %d" % [total, exact_cells])]}
	return {"ok": true, "cells": out, "errors": []}


## 格坐标 → 像素（格中心）。全工程统一：出生、实体、图块、入口都用这一条。
static func cell_to_px(x: int, y: int, tile_size: int = TILE_SIZE) -> Vector2:
	return Vector2(float(x) * tile_size + tile_size * 0.5, float(y) * tile_size + tile_size * 0.5)


# ── 校验内部 ─────────────────────────────────────────────


static func _check_doc_id(doc_id: String, expected_mod_id: String, expected_map_id: String, errors: Array) -> void:
	if doc_id.is_empty():
		errors.append(error("id_missing", "id", "缺少文档 id"))
		return
	if not doc_id.contains(":"):
		errors.append(error("id_format", "id", "必须是 <mod_id>:<local_id>"))
		return
	var parts: PackedStringArray = doc_id.split(":", true, 1)
	if parts.size() != 2 or not MAP_KEY.is_valid_mod_id(parts[0]) or not MAP_KEY.is_valid_local_id(parts[1]):
		errors.append(error("id_format", "id", "命名空间或本地 ID 不合法：%s" % doc_id))
		return
	if not expected_mod_id.is_empty() and parts[0] != expected_mod_id:
		errors.append(error("id_mod_mismatch", "id", "文档命名空间 %s ≠ 请求模组 %s" % [parts[0], expected_mod_id]))
	if not expected_map_id.is_empty() and parts[1] != expected_map_id:
		errors.append(error("id_map_mismatch", "id", "文档本地 ID %s ≠ 请求 %s" % [parts[1], expected_map_id]))


static func _validate_catalog(d: Dictionary, require_catalog: bool, errors: Array) -> void:
	var catalog: Variant = d.get("tile_catalog", null)
	if not (catalog is Dictionary):
		errors.append(error("tile_catalog_missing", "tile_catalog", "必须声明目录三字段"))
		return
	var c: Dictionary = catalog
	_check_keys(c, CATALOG_KEYS, "tile_catalog", errors)
	var catalog_id: String = str(c.get("catalog_id", ""))
	var catalog_version: String = str(c.get("catalog_version", ""))
	var catalog_hash: String = str(c.get("catalog_hash", ""))
	if catalog_id.is_empty() or catalog_version.is_empty() or catalog_hash.length() != 64:
		errors.append(error("tile_catalog_incomplete", "tile_catalog", "catalog_id/version/hash 必须完整"))
		return
	if not require_catalog:
		return
	if TILE_CATALOG.load_catalog().is_empty():
		errors.append(error("tile_catalog_unavailable", "tile_catalog", TILE_CATALOG.last_error()))
		return
	if catalog_id != str(TILE_CATALOG.load_catalog().get("catalog_id", "")):
		errors.append(error("tile_catalog_mismatch", "tile_catalog", "catalog_id 不一致"))
	if catalog_version != TILE_CATALOG.catalog_version():
		errors.append(error("tile_catalog_mismatch", "tile_catalog",
			"catalog_version 不一致（当前 %s）" % TILE_CATALOG.catalog_version()))
	if catalog_hash != TILE_CATALOG.catalog_hash():
		errors.append(error("tile_catalog_mismatch", "tile_catalog", "catalog_hash 不一致"))


static func _validate_palette(d: Dictionary, errors: Array) -> Array:
	var palette_value: Variant = d.get("cell_palette", null)
	if not (palette_value is Array):
		errors.append(error("palette_missing", "cell_palette", "必须是数组"))
		return []
	var palette: Array = palette_value
	if palette.is_empty() or palette.size() > MAX_PALETTE:
		errors.append(error("palette_size", "cell_palette", "条目数必须在 1..%d" % MAX_PALETTE))
		return palette
	var catalog_ok: bool = TILE_CATALOG.is_loaded()
	for i: int in palette.size():
		var item: Variant = palette[i]
		var path: String = "cell_palette[%d]" % i
		if not (item is Dictionary):
			errors.append(error("palette_item_type", path, "必须是对象"))
			continue
		var entry: Dictionary = item
		_check_keys(entry, PALETTE_KEYS, path, errors)
		var tile_id: String = _read_string(entry, "tile_id", path, 128, errors)
		var revision: int = _read_int(entry, "revision", path, 1, 1 << 30, errors, 0)
		for flag: String in ["flip_h", "flip_v", "transpose"]:
			_read_bool(entry, flag, path, errors, false)
		if not catalog_ok or tile_id.is_empty():
			continue
		var tile: Dictionary = TILE_CATALOG.get_tile(tile_id)
		if tile.is_empty():
			errors.append(error("palette_unknown_tile", path, "目录中没有 tile_id：%s" % tile_id))
			continue
		if revision != int(tile.get("revision", -1)):
			errors.append(error("palette_revision_mismatch", path,
				"%s 目录 revision=%d，文档=%d" % [tile_id, int(tile.get("revision", -1)), revision]))
			continue
		var primary: Dictionary = tile.get("primary", {})
		if int(primary.get("alternative", 0)) != 0:
			errors.append(error("palette_alternative_unsupported", path, "本版不支持 alternative 图块"))
	return palette


static func _validate_layers(d: Dictionary, w: int, h: int, palette_size: int, errors: Array) -> Array:
	var layers_value: Variant = d.get("layers", null)
	if not (layers_value is Array):
		errors.append(error("layers_missing", "layers", "必须是数组"))
		return []
	var layers: Array = layers_value
	if layers.is_empty() or layers.size() > MAX_LAYERS:
		errors.append(error("layers_count", "layers", "层数必须在 1..%d" % MAX_LAYERS))
		return layers
	var seen: Dictionary = {}
	var exact: int = w * h
	for i: int in layers.size():
		var item: Variant = layers[i]
		var path: String = "layers[%d]" % i
		if not (item is Dictionary):
			errors.append(error("layer_type", path, "必须是对象"))
			continue
		var layer: Dictionary = item
		_check_keys(layer, LAYER_KEYS, path, errors)
		var lid: String = _read_string(layer, "lid", path, 32, errors)
		if not _is_identifier(lid):
			errors.append(error("layer_lid_invalid", path + ".lid", "只允许小写字母/数字/下划线，≤32"))
		elif seen.has(lid):
			errors.append(error("layer_lid_duplicate", path + ".lid", "重复的 lid：%s" % lid))
		else:
			seen[lid] = i
		var role: String = _read_string(layer, "role", path, 16, errors)
		if not ROLES.has(role):
			errors.append(error("layer_role", path + ".role", "只支持 %s" % str(ROLES)))
		var parent: String = _read_string(layer, "parent", path, 16, errors)
		if not PARENTS.has(parent):
			errors.append(error("layer_parent", path + ".parent", "只支持 %s" % str(PARENTS)))
		_validate_transform(layer, path, errors)
		_read_int_optional(layer, "z_index", path, -16, 16, errors, 0)
		_read_bool(layer, "y_sort", path, errors, false)
		var encoding: String = _read_string(layer, "encoding", path, 8, errors)
		if not ENCODINGS.has(encoding):
			errors.append(error("encoding_unsupported", path + ".encoding", "只支持 raw/rle"))
			continue
		var block: Dictionary = {"encoding": encoding, "data": layer.get("data", null)}
		var result: Dictionary = decode_block(block, exact, palette_size - 1)
		if not bool(result.get("ok", false)):
			for err_value: Variant in result.get("errors", []):
				var err: Dictionary = err_value
				errors.append(error(str(err["code"]), path + ".data", str(err["message"])))
			continue
	return layers


static func _validate_actor_container(d: Dictionary, errors: Array) -> Dictionary:
	var value: Variant = d.get("actor_container", null)
	if not (value is Dictionary):
		errors.append(error("actor_container_missing", "actor_container", "必须声明角色容器"))
		return {}
	var container: Dictionary = value
	_check_keys(container, CONTAINER_KEYS, "actor_container", errors)
	var cid: String = _read_string(container, "cid", "actor_container", 32, errors)
	if not _is_identifier(cid):
		errors.append(error("container_cid_invalid", "actor_container.cid", "只允许小写字母/数字/下划线"))
	if str(container.get("parent", "")) != "map":
		errors.append(error("container_parent", "actor_container.parent", "本版只接受 map"))
	var name: String = _read_string(container, "name", "actor_container", 32, errors)
	if not _is_node_name(name):
		errors.append(error("container_name_invalid", "actor_container.name", "只允许字母/数字/下划线，≤32"))
	_read_bool(container, "y_sort", "actor_container", errors, true)
	return container


static func _validate_additions(d: Dictionary, w: int, h: int, errors: Array) -> void:
	var value: Variant = d.get("collision_additions", null)
	if value == null:
		return
	if not (value is Dictionary):
		errors.append(error("additions_type", "collision_additions", "必须是对象"))
		return
	var additions: Dictionary = value
	for key: Variant in additions.keys():
		if not ADDITION_KEYS.has(str(key)):
			errors.append(error("additions_unknown", "collision_additions.%s" % str(key), "未知附加层"))
			continue
		var block_value: Variant = additions[key]
		var path: String = "collision_additions.%s" % str(key)
		if not (block_value is Dictionary):
			errors.append(error("additions_block_type", path, "必须是对象"))
			continue
		var block: Dictionary = block_value
		_check_keys(block, ["encoding", "data"], path, errors)
		var encoding: String = str(block.get("encoding", ""))
		if not ENCODINGS.has(encoding):
			errors.append(error("encoding_unsupported", path + ".encoding", "只支持 raw/rle"))
			continue
		var result: Dictionary = decode_block({"encoding": encoding, "data": block.get("data", null)}, w * h, 1)
		if not bool(result.get("ok", false)):
			for err_value: Variant in result.get("errors", []):
				var err: Dictionary = err_value
				errors.append(error(str(err["code"]), path + ".data", str(err["message"])))
			continue


static func _validate_spawn(d: Dictionary, w: int, h: int, errors: Array) -> void:
	var value: Variant = d.get("player_spawn", null)
	if not (value is Dictionary):
		errors.append(error("spawn_missing", "player_spawn", "必须声明出生格"))
		return
	var spawn: Dictionary = value
	_check_keys(spawn, ["x", "y"], "player_spawn", errors)
	var x: int = _read_int(spawn, "x", "player_spawn", 0, w - 1, errors, -1)
	var y: int = _read_int(spawn, "y", "player_spawn", 0, h - 1, errors, -1)
	if x < 0 or y < 0:
		errors.append(error("spawn_out_of_bounds", "player_spawn", "出生格超出地图范围"))


static func _validate_arrivals(d: Dictionary, w: int, h: int, errors: Array) -> void:
	var value: Variant = d.get("arrival_points", null)
	if value == null:
		return
	if not (value is Array):
		errors.append(error("arrivals_type", "arrival_points", "必须是数组"))
		return
	var arrivals: Array = value
	if arrivals.size() > MAX_ARRIVALS:
		errors.append(error("arrivals_count", "arrival_points", "超过 %d 个" % MAX_ARRIVALS))
		return
	var seen: Dictionary = {}
	for i: int in arrivals.size():
		var item: Variant = arrivals[i]
		var path: String = "arrival_points[%d]" % i
		if not (item is Dictionary):
			errors.append(error("arrival_type", path, "必须是对象"))
			continue
		var arrival: Dictionary = item
		_check_keys(arrival, ARRIVAL_KEYS, path, errors)
		var arrival_id: String = _read_string(arrival, "arrival_id", path, 40, errors)
		if not _is_identifier(arrival_id):
			errors.append(error("arrival_id_invalid", path + ".arrival_id", "只允许小写字母/数字/下划线"))
		elif seen.has(arrival_id):
			errors.append(error("arrival_id_duplicate", path + ".arrival_id", "重复的 arrival_id：%s" % arrival_id))
		else:
			seen[arrival_id] = i
		_read_int(arrival, "x", path, 0, w - 1, errors, -1)
		_read_int(arrival, "y", path, 0, h - 1, errors, -1)


static func _validate_camera(d: Dictionary, layers: Array, errors: Array) -> void:
	var value: Variant = d.get("camera", null)
	if value == null:
		return
	if not (value is Dictionary):
		errors.append(error("camera_type", "camera", "必须是对象"))
		return
	var camera: Dictionary = value
	_check_keys(camera, CAMERA_KEYS, "camera", errors)
	var zoom: Variant = camera.get("zoom", null)
	if zoom != null:
		_validate_number_pair(zoom, "camera.zoom", 0.01, 64.0, errors)
	_read_number(camera, "bounds_margin", "camera", 0.0, 4096.0, errors, 0.0)
	var bound_value: Variant = camera.get("bound_layers", null)
	if bound_value != null:
		if not (bound_value is Array):
			errors.append(error("camera_bound_layers_type", "camera.bound_layers", "必须是数组"))
			return
		var known: Dictionary = {}
		for i: int in layers.size():
			if layers[i] is Dictionary:
				known[str((layers[i] as Dictionary).get("lid", ""))] = true
		for lid_value: Variant in bound_value:
			if not (lid_value is String) or not known.has(str(lid_value)):
				errors.append(error("camera_bound_layer_unknown", "camera.bound_layers", "未知图层：%s" % str(lid_value)))


static func _validate_director(d: Dictionary, errors: Array) -> void:
	var value: Variant = d.get("director", null)
	if value == null:
		return
	if not (value is Dictionary):
		errors.append(error("director_type", "director", "必须是对象或 null"))
		return
	var director: Dictionary = value
	_check_keys(director, ["config"], "director", errors)
	if director.get("config", null) != null:
		errors.append(error("director_config_unsupported", "director.config", "本版不接受作者导演配置"))


static func _validate_entities(d: Dictionary, w: int, h: int, _container: Dictionary,
		expected_mod_id: String, errors: Array) -> Array:
	var value: Variant = d.get("entities", null)
	if value == null:
		return []
	if not (value is Array):
		errors.append(error("entities_type", "entities", "必须是数组"))
		return []
	var entities: Array = value
	if entities.size() > MAX_ENTITIES:
		errors.append(error("entities_count", "entities", "超过 %d 个" % MAX_ENTITIES))
		return entities
	var seen: Dictionary = {}
	var out: Array = []
	for i: int in entities.size():
		var item: Variant = entities[i]
		var path: String = "entities[%d]" % i
		if not (item is Dictionary):
			errors.append(error("entity_type", path, "必须是对象"))
			continue
		var entity: Dictionary = item
		_check_keys(entity, ENTITY_KEYS, path, errors)
		var eid: String = _read_string(entity, "eid", path, 48, errors)
		if not _is_identifier(eid):
			errors.append(error("entity_eid_invalid", path + ".eid", "只允许小写字母/数字/下划线，≤48"))
		elif seen.has(eid):
			errors.append(error("entity_eid_duplicate", path + ".eid", "重复的 eid：%s" % eid))
		else:
			seen[eid] = i
		var type: String = _read_string(entity, "type", path, 32, errors)
		if not SUPPORTED_ENTITY_TYPES.has(type):
			errors.append(error("entity_unsupported", path + ".type", "本版未开放实体类型：%s" % type))
			continue
		var x: int = _read_int(entity, "x", path, 0, maxi(w - 1, 0), errors, -1)
		var y: int = _read_int(entity, "y", path, 0, maxi(h - 1, 0), errors, -1)
		var parent: String = _read_string(entity, "parent", path, 16, errors)
		if not parent.is_empty() and not PARENTS.has(parent):
			errors.append(error("entity_parent_invalid", path + ".parent",
				"parent 只能是 %s" % ", ".join(PARENTS)))
		var props_value: Variant = entity.get("props", null)
		if props_value != null and not (props_value is Dictionary):
			errors.append(error("entity_props_type", path + ".props", "props 必须是对象"))
			continue
		var props: Dictionary = props_value if props_value is Dictionary else {}
		var normalized: Dictionary = _validate_entity_props(type, props, path + ".props", expected_mod_id, errors)
		out.append({
			"eid": eid, "type": type, "x": x, "y": y, "parent": parent, "props": normalized,
		})
	return out


## 按 type 的显式 schema 逐字段校验 props；未知字段整条拒绝（不做静默忽略）。
static func _validate_entity_props(entity_type: String, props: Dictionary, path: String,
		expected_mod_id: String, errors: Array) -> Dictionary:
	var schema: Dictionary = ENTITY_SCHEMAS.get(entity_type, {})
	for key: Variant in props.keys():
		if not schema.has(str(key)):
			errors.append(error("entity_prop_unknown", path + "." + str(key), "未开放属性：%s" % str(key)))
	var out: Dictionary = {}
	for key2: Variant in schema.keys():
		var name: String = str(key2)
		var spec: Dictionary = schema[name]
		var field_path: String = path + "." + name
		var value: Variant = props.get(name, null)
		if value == null:
			if bool(spec.get("required", false)):
				errors.append(error("entity_prop_missing", field_path, "缺少必填属性"))
			continue
		var kind: String = str(spec.get("kind", ""))
		match kind:
			"int":
				if not (value is int):
					errors.append(error("entity_prop_type", field_path, "必须是整数"))
					continue
				var iv: int = value
				if iv < int(spec.get("lo", 0)) or iv > int(spec.get("hi", 0)):
					errors.append(error("entity_prop_range", field_path,
						"%d 超出 [%d, %d]" % [iv, int(spec.get("lo", 0)), int(spec.get("hi", 0))]))
					continue
				out[name] = iv
			"float":
				if not (value is int or value is float):
					errors.append(error("entity_prop_type", field_path, "必须是数字"))
					continue
				var fv: float = float(value)
				if is_nan(fv) or is_inf(fv) or fv < float(spec.get("lo", 0.0)) or fv > float(spec.get("hi", 0.0)):
					errors.append(error("entity_prop_range", field_path,
						"%s 超出 [%s, %s]" % [str(fv), str(spec.get("lo", 0.0)), str(spec.get("hi", 0.0))]))
					continue
				out[name] = fv
			"bool":
				if not (value is bool):
					errors.append(error("entity_prop_type", field_path, "必须是布尔值"))
					continue
				out[name] = value
			"text":
				if not (value is String):
					errors.append(error("entity_prop_type", field_path, "必须是字符串"))
					continue
				var text_value: String = value
				if text_value.length() > int(spec.get("max", 24)):
					errors.append(error("entity_prop_length", field_path, "超过 %d 字符" % int(spec.get("max", 24))))
					continue
				out[name] = text_value
			"id_ref":
				if not (value is String):
					errors.append(error("entity_prop_type", field_path, "必须是字符串"))
					continue
				var id_text: String = value
				if id_text.is_empty():
					out[name] = ""
					continue
				if not _is_identifier(id_text) or id_text.length() > 32:
					errors.append(error("entity_prop_id", field_path, "入口 ID 只允许小写字母/数字/下划线，≤32"))
					continue
				out[name] = id_text
			"vec2", "vec2_int":
				var pair: Variant = _read_vec2_value(value, field_path, kind == "vec2_int", spec, errors)
				if pair == null:
					continue
				out[name] = pair
			"map_key":
				if not (value is String):
					errors.append(error("entity_prop_type", field_path, "必须是地图键字符串"))
					continue
				var key_text: String = value
				var parsed: Dictionary = MAP_KEY.parse(key_text)
				if not bool(parsed.get("ok", false)):
					errors.append(error("entity_prop_map_key", field_path,
						"不是合法地图键：%s" % str(parsed.get("reason", ""))))
					continue
				if str(parsed.get("kind", "")) == "mod":
					if not expected_mod_id.is_empty() and str(parsed.get("mod_id", "")) != expected_mod_id:
						errors.append(error("entity_prop_map_key", field_path,
							"目标地图属于其他模组：%s" % str(parsed.get("mod_id", ""))))
						continue
				elif not str(parsed.get("path", "")).begins_with("res://scene/maps/"):
					errors.append(error("entity_prop_map_key", field_path,
						"基础地图只能引用 res://scene/maps/ 下的 .tscn"))
					continue
				out[name] = key_text
	return out


## vec2 解包：[x, y]，int 版要求整数；返回 null 表示有错。
static func _read_vec2_value(value: Variant, path: String, integer_only: bool,
		spec: Dictionary, errors: Array) -> Variant:
	if not (value is Array) or (value as Array).size() != 2:
		errors.append(error("entity_prop_type", path, "必须是 [x, y]"))
		return null
	var pair: Array = value
	var out: Array = []
	for i: int in 2:
		var item: Variant = pair[i]
		if integer_only:
			if not (item is int):
				errors.append(error("entity_prop_type", path, "必须是整数对"))
				return null
			var iv: int = item
			if iv < int(spec.get("lo", 0)) or iv > int(spec.get("hi", 0)):
				errors.append(error("entity_prop_range", path, "%d 超出范围" % iv))
				return null
			out.append(iv)
		else:
			if not (item is int or item is float):
				errors.append(error("entity_prop_type", path, "必须是数字对"))
				return null
			var fv: float = float(item)
			if is_nan(fv) or is_inf(fv) or fv < float(spec.get("lo", 0.0)) or fv > float(spec.get("hi", 0.0)):
				errors.append(error("entity_prop_range", path, "%s 超出范围" % str(fv)))
				return null
			out.append(fv)
	return out


static func _validate_env(d: Dictionary, errors: Array) -> void:
	var value: Variant = d.get("env", null)
	if value == null:
		return
	if not (value is Dictionary):
		errors.append(error("env_type", "env", "必须是对象或 null"))
		return
	var env: Dictionary = value
	_check_keys(env, ENV_KEYS, "env", errors)
	for key: String in ENV_KEYS:
		if env.get(key, null) != null:
			errors.append(error("env_unsupported", "env.%s" % key, "本版不接受作者音频引用"))


static func _validate_meta(d: Dictionary, errors: Array) -> void:
	var value: Variant = d.get("meta", null)
	if value == null:
		return
	if not (value is Dictionary):
		errors.append(error("meta_type", "meta", "必须是对象"))
		return
	var meta: Dictionary = value
	_check_keys(meta, META_KEYS, "meta", errors)
	var tags: Variant = meta.get("tags", null)
	if tags != null:
		if not (tags is Array) or (tags as Array).size() > 8:
			errors.append(error("meta_tags", "meta.tags", "必须是 ≤8 项的数组"))
		else:
			for tag_value: Variant in tags:
				if not (tag_value is String) or (tag_value as String).length() > 32:
					errors.append(error("meta_tags", "meta.tags", "标签必须是不超过 32 字符的字符串"))
	var players: Variant = meta.get("players", null)
	if players != null and not (players is String):
		errors.append(error("meta_players", "meta.players", "必须是字符串，如 \"1-4\""))


static func _validate_transform(layer: Dictionary, path: String, errors: Array) -> void:
	var value: Variant = layer.get("transform", null)
	if value == null:
		return
	if not (value is Dictionary):
		errors.append(error("transform_type", path + ".transform", "必须是对象"))
		return
	var transform: Dictionary = value
	_check_keys(transform, TRANSFORM_KEYS, path + ".transform", errors)
	var position: Variant = transform.get("position", null)
	if position != null:
		_validate_number_pair(position, path + ".transform.position", -1048576.0, 1048576.0, errors)
	_read_number(transform, "rotation", path + ".transform", -6.283185307179586, 6.283185307179586, errors, 0.0)
	var scale: Variant = transform.get("scale", null)
	if scale != null:
		_validate_number_pair(scale, path + ".transform.scale", 0.01, 64.0, errors)


static func _validate_number_pair(value: Variant, path: String, lo: float, hi: float, errors: Array) -> void:
	if not (value is Array):
		errors.append(error("pair_type", path, "必须是 [x, y] 两元数组"))
		return
	var pair: Array = value
	if pair.size() != 2:
		errors.append(error("pair_type", path, "必须是 [x, y] 两元数组"))
		return
	for i: int in 2:
		var n: Variant = pair[i]
		if not (n is int or n is float):
			errors.append(error("number_type", path, "元素必须是数字"))
			return
		var f: float = float(n)
		if is_nan(f) or is_inf(f) or f < lo or f > hi:
			errors.append(error("number_range", path, "元素 %s 超出 [%s, %s]" % [str(f), str(lo), str(hi)]))
			return


# ── 读取辅助 ─────────────────────────────────────────────


static func _check_keys(obj: Dictionary, allowed: Array, path: String, errors: Array) -> void:
	for key: Variant in obj.keys():
		if not allowed.has(str(key)):
			errors.append(error("unknown_field", path, "未知字段：%s" % str(key)))


static func _read_dict(obj: Dictionary, key: String, path: String, errors: Array) -> Dictionary:
	var value: Variant = obj.get(key, null)
	if value is Dictionary:
		return value
	errors.append(error("field_type", path, "%s 必须是对象" % key))
	return {}


static func _read_int(obj: Dictionary, key: String, path: String, lo: int, hi: int, errors: Array, fallback: int) -> int:
	if not obj.has(key):
		errors.append(error("field_missing", path, "缺少 %s" % key))
		return fallback
	var value: Variant = obj[key]
	if not (value is int):
		errors.append(error("field_type", path, "%s 必须是整数" % key))
		return fallback
	var v: int = value
	if v < lo or v > hi:
		errors.append(error("field_range", path, "%s=%d 超出 [%d, %d]" % [key, v, lo, hi]))
		return fallback
	return v


## 可选整数：缺省即视为未设置，用 fallback；用于 z_index 这类有默认值的字段。
static func _read_int_optional(obj: Dictionary, key: String, path: String, lo: int, hi: int, errors: Array, fallback: int) -> int:
	if not obj.has(key):
		return fallback
	return _read_int(obj, key, path, lo, hi, errors, fallback)


static func _read_number(obj: Dictionary, key: String, path: String, lo: float, hi: float, errors: Array, fallback: float) -> float:
	if not obj.has(key):
		return fallback
	var value: Variant = obj[key]
	if not (value is int or value is float):
		errors.append(error("field_type", path, "%s 必须是数字" % key))
		return fallback
	var f: float = float(value)
	if is_nan(f) or is_inf(f) or f < lo or f > hi:
		errors.append(error("field_range", path, "%s=%s 超出 [%s, %s]" % [key, str(f), str(lo), str(hi)]))
		return fallback
	return f


static func _read_string(obj: Dictionary, key: String, path: String, max_chars: int, errors: Array) -> String:
	if not obj.has(key):
		errors.append(error("field_missing", path, "缺少 %s" % key))
		return ""
	var value: Variant = obj[key]
	if not (value is String):
		errors.append(error("field_type", path, "%s 必须是字符串" % key))
		return ""
	var text: String = value
	if text.is_empty() or text.length() > max_chars:
		errors.append(error("field_length", path, "%s 长度必须在 1..%d" % [key, max_chars]))
		return ""
	return text


static func _read_bool(obj: Dictionary, key: String, path: String, errors: Array, fallback: bool) -> bool:
	if not obj.has(key):
		return fallback
	var value: Variant = obj[key]
	if not (value is bool):
		errors.append(error("field_type", path, "%s 必须是布尔值" % key))
		return fallback
	return value


static func _is_identifier(text: String) -> bool:
	if text.is_empty() or text.length() > 48:
		return false
	for i: int in text.length():
		var ch: String = text[i]
		if not ((ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9") or ch == "_"):
			return false
	return true


static func _is_node_name(text: String) -> bool:
	if text.is_empty() or text.length() > 32:
		return false
	for i: int in text.length():
		var ch: String = text[i]
		if not ((ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9") or ch == "_"):
			return false
	return true


static func _capped(errors: Array) -> Array:
	if errors.size() <= MAX_ERRORS:
		return errors
	var cut: Array = errors.slice(0, MAX_ERRORS)
	cut.append(error("errors_truncated", "", "另有 %d 条错误未列出" % (errors.size() - MAX_ERRORS)))
	return cut
