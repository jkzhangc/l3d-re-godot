extends SceneTree

## L1 包与清单校验验收（M1 门禁）
## 只创建/删除 user:// 下的临时包，不触碰工程资源、存档与配置。
## 运行：Godot --headless --path <项目> --script res://tools/mod_package_check.gd
##
## 覆盖：CRC-32/SHA-256 已知答案、合法包全链路、声明缺失/多余、大小/哈希不符、
##      路径穿越/绝对/反斜杠/重名/大小写重名/目录条目、DEFLATE/加密/数据描述符/
##      ZIP64、本地头与中央目录不一致、非法能力/ID/重复键/预览超限/条目上限。

const MOD_PACKAGE = preload("res://script/mod/mod_package.gd")
const MOD_JSON = preload("res://script/mod/mod_json.gd")
const MOD_MANIFEST = preload("res://script/mod/mod_manifest.gd")
const MAP_DOC = preload("res://script/map/map_doc.gd")
const PUBLISHER = preload("res://script/creator/mod_publisher.gd")

const SIGNATURE_PNG := [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

var _checks: int = 0
var _fails: int = 0
var _root: String = "user://mod_pkg_check"
var _zip_index: int = 0


func _init() -> void:
	_run.call_deferred()


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
	print("[%s] %s" % ["PASS" if ok else "FAIL", label])


func _run() -> void:
	await process_frame

	_check(MOD_PACKAGE.crc32_value("123456789".to_utf8_buffer()) == 0xCBF43926, "CRC-32 已知答案（123456789 → 0xCBF43926）")
	_check("".sha256_text() == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "SHA-256 已知答案（空串）")
	_check_parser()

	_rmrf(_root)
	var mk: Error = DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_root))
	if mk != OK:
		_check(false, "无法创建临时目录：%s" % error_string(mk))
		_finish()
		return

	var payloads: Dictionary = {
		"data/campaign.json": "{\"id\":\"nobita.assault_remake\"}".to_utf8_buffer(),
		"maps/a.l3dmap": "{\"format\":\"l3dmap\",\"format_version\":1}".to_utf8_buffer(),
	}
	var preview: PackedByteArray = _png(64, 40)
	var manifest_doc: Dictionary = _manifest_doc(payloads, preview)
	var manifest_bytes: PackedByteArray = JSON.stringify(manifest_doc, "  ", false).to_utf8_buffer()
	var valid_entries: Array = _entries(manifest_bytes, payloads, preview)

	# ── 合法包全链路 ──
	var out_dir: String = _root.path_join("extract_ok")
	var pkg: RefCounted = MOD_PACKAGE.new()
	var opened: bool = bool(pkg.call("open_package", _write_zip(valid_entries)))
	_check(opened, "合法包结构通过：%s" % _first_error(pkg))
	var loaded: bool = opened and bool(pkg.call("load_manifest"))
	_check(loaded, "合法包清单通过：%s" % _first_error(pkg))
	var wrote: bool = loaded and bool(pkg.call("materialize", out_dir))
	_check(wrote, "合法包落盘通过：%s" % _first_error(pkg))
	_check(FileAccess.file_exists(out_dir.path_join("maps/a.l3dmap")), "落盘文件存在")
	_check(FileAccess.get_file_as_string(out_dir.path_join("data/campaign.json")) == "{\"id\":\"nobita.assault_remake\"}", "落盘内容与源字节一致")
	var verified: Dictionary = pkg.call("verified_files") if wrote else {}
	_check(verified.size() == 3, "三个载荷文件均通过大小与哈希校验")
	_check(str(pkg.call("mod_id")) == "nobita.assault_remake", "清单 mod_id 解析正确")
	pkg.call("close_package")

	## 回归：Godot 自己编码的标准 PNG（分块长度/CRC 是大端）必须能通过。
	## 旧实现用 ZIP 的小端读取器读 PNG 长度，任何真实 PNG 都会被判「分块长度越界」。
	var std_image: Image = Image.create(64, 36, false, Image.FORMAT_RGBA8)
	std_image.fill(Color(0.2, 0.35, 0.5, 1.0))
	var std_preview: PackedByteArray = std_image.save_png_to_buffer()
	var std_doc: Dictionary = _manifest_doc(payloads, std_preview)
	var std_pkg: RefCounted = MOD_PACKAGE.new()
	var std_path: String = _write_zip(_entries(JSON.stringify(std_doc, "  ", false).to_utf8_buffer(), payloads, std_preview))
	var std_opened: bool = bool(std_pkg.call("open_package", std_path))
	var std_loaded: bool = std_opened and bool(std_pkg.call("load_manifest"))
	_check(std_loaded, "标准 PNG（大端分块长度）预览通过：%s" % _first_error(std_pkg))
	std_pkg.call("close_package")

	# ── 结构层拒绝 ──
	_expect_open_reject("路径穿越条目被拒绝", valid_entries + [{"name": "../evil.json", "data": "{}".to_utf8_buffer()}])
	_expect_open_reject("绝对路径条目被拒绝", valid_entries + [{"name": "/abs.json", "data": "{}".to_utf8_buffer()}])
	_expect_open_reject("反斜杠条目被拒绝", valid_entries + [{"name": "data\\evil.json", "data": "{}".to_utf8_buffer()}])
	_expect_open_reject("目录条目被拒绝", valid_entries + [{"name": "data/", "data": PackedByteArray()}])
	_expect_open_reject("同名条目重复被拒绝", valid_entries + [{"name": "data/campaign.json", "data": payloads["data/campaign.json"]}])
	_expect_open_reject("仅大小写不同的条目被拒绝", valid_entries + [{"name": "Maps/A.l3dmap", "data": payloads["maps/a.l3dmap"]}])
	_expect_open_reject("DEFLATE 条目被拒绝", _mutate(valid_entries, "maps/a.l3dmap", {"method": 8}))
	_expect_open_reject("加密条目标志被拒绝", _mutate(valid_entries, "maps/a.l3dmap", {"flags": 0x0001}))
	_expect_open_reject("数据描述符标志被拒绝", _mutate(valid_entries, "maps/a.l3dmap", {"flags": 0x0008}))
	_expect_open_reject("ZIP64 尺寸标记被拒绝", _mutate(valid_entries, "maps/a.l3dmap", {"size_override": 0xFFFFFFFF}))
	_expect_open_reject("本地头与中央目录文件名不一致被拒绝", _mutate(valid_entries, "maps/a.l3dmap", {"local_name": "maps/b.l3dmap"}))
	_expect_open_reject("本地头偏移越界被拒绝", _mutate(valid_entries, "maps/a.l3dmap", {"local_offset_override": 99999999}))
	_expect_open_reject("条目数超过上限被拒绝", valid_entries, {"max_entries": 3})

	var tail_path: String = _root.path_join("case_tail.zip")
	var tail_bytes: PackedByteArray = _build_zip(valid_entries)
	tail_bytes.append(0x00)
	var tail_file: FileAccess = FileAccess.open(tail_path, FileAccess.WRITE)
	tail_file.store_buffer(tail_bytes)
	tail_file.close()
	var tail_pkg: RefCounted = MOD_PACKAGE.new()
	_check(not bool(tail_pkg.call("open_package", tail_path)), "EOCD 之后存在多余字节被拒绝")
	tail_pkg.call("close_package")

	# ── 清单层拒绝 ──
	_expect_manifest_reject("缺少 mod.json 被拒绝", _without_entry(valid_entries, "mod.json"))
	_expect_manifest_reject("包内缺失清单声明的文件被拒绝", _without_entry(valid_entries, "data/campaign.json"))
	_expect_manifest_reject("包内存在未声明文件被拒绝", valid_entries + [{"name": "data/extra.json", "data": "{}".to_utf8_buffer()}])

	var deferred_doc: Dictionary = manifest_doc.duplicate(true)
	deferred_doc["required_capabilities"] = ["entity.infinite_horde.v1"]
	_expect_manifest_reject("后置能力声明被拒绝", _entries(JSON.stringify(deferred_doc, "  ", false).to_utf8_buffer(), payloads, preview))

	# ── 能力矩阵必须与文档层一致 ──
	# 曾经 `entity.safe_door.v1` / `entity.bgs.v1` 在 V1 名单里，但 MapDoc 没有对应实体类型，
	# 造成"清单能声明、地图里放不了"。这里锁住不变量，防止未来再脱节。
	_check_capability_matrix()

	var bad_id_doc: Dictionary = manifest_doc.duplicate(true)
	bad_id_doc["id"] = "Bad/ID"
	_expect_manifest_reject("非法模组 ID 被拒绝", _entries(JSON.stringify(bad_id_doc, "  ", false).to_utf8_buffer(), payloads, preview))

	var no_file_doc: Dictionary = manifest_doc.duplicate(true)
	var kept: Array = []
	for entry: Variant in no_file_doc["files"]:
		if str((entry as Dictionary)["path"]) != "data/campaign.json":
			kept.append(entry)
	no_file_doc["files"] = kept
	_expect_manifest_reject("content 引用未声明文件被拒绝", _entries(JSON.stringify(no_file_doc, "  ", false).to_utf8_buffer(), payloads, preview))

	var unknown_doc: Dictionary = manifest_doc.duplicate(true)
	unknown_doc["extra_key"] = true
	_expect_manifest_reject("清单未知字段被拒绝", _entries(JSON.stringify(unknown_doc, "  ", false).to_utf8_buffer(), payloads, preview))

	var duplicate_key_json: String = JSON.stringify(manifest_doc, "  ", false)
	duplicate_key_json = duplicate_key_json.replace("\"id\": \"nobita.assault_remake\",", "\"id\": \"nobita.assault_remake\",\n  \"id\": \"nobita.assault_remake\",")
	_expect_manifest_reject("清单重复键被拒绝", _entries(duplicate_key_json.to_utf8_buffer(), payloads, preview))

	var big_preview: PackedByteArray = _png(4096, 4096)
	var big_doc: Dictionary = _manifest_doc(payloads, big_preview)
	_expect_manifest_reject("预览图尺寸超限被拒绝", _entries(JSON.stringify(big_doc, "  ", false).to_utf8_buffer(), payloads, big_preview))

	var not_png: PackedByteArray = "not a png".to_utf8_buffer()
	var not_png_doc: Dictionary = _manifest_doc(payloads, not_png)
	_expect_manifest_reject("预览图非 PNG 被拒绝", _entries(JSON.stringify(not_png_doc, "  ", false).to_utf8_buffer(), payloads, not_png))

	var bad_crc_png: PackedByteArray = _png(64, 40)
	bad_crc_png[32] = bad_crc_png[32] ^ 0xFF
	var bad_crc_doc: Dictionary = _manifest_doc(payloads, bad_crc_png)
	_expect_manifest_reject("预览图分块 CRC 不符被拒绝", _entries(JSON.stringify(bad_crc_doc, "  ", false).to_utf8_buffer(), payloads, bad_crc_png))

	# ── 落盘阶段拒绝 ──
	var size_doc: Dictionary = manifest_doc.duplicate(true)
	for entry: Variant in size_doc["files"]:
		var file_entry: Dictionary = entry
		if str(file_entry["path"]) == "maps/a.l3dmap":
			file_entry["size"] = int(file_entry["size"]) + 1
	_expect_materialize_reject("清单大小与实际不符被拒绝", _entries(JSON.stringify(size_doc, "  ", false).to_utf8_buffer(), payloads, preview), _root.path_join("extract_size"))

	var tampered: PackedByteArray = (payloads["maps/a.l3dmap"] as PackedByteArray).duplicate()
	tampered[tampered.size() - 1] = 0x20
	var tampered_payloads: Dictionary = payloads.duplicate(true)
	tampered_payloads["maps/a.l3dmap"] = tampered
	_expect_materialize_reject("文件哈希与清单不符被拒绝", _entries(manifest_bytes, tampered_payloads, preview), _root.path_join("extract_hash"))

	_rmrf(_root)
	_finish()


func _finish() -> void:
	print("[mod-package-check] %d 项检查，失败 %d 项" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)


## 能力矩阵 ↔ 文档层的一致性：V1 声明的 entity 能力必须有可构建的实体类型，
## 且发布器的 type→能力映射必须覆盖文档层所有支持类型。
func _check_capability_matrix() -> void:
	var manifest_script: Script = MOD_MANIFEST
	var constants: Dictionary = manifest_script.get_script_constant_map()
	var v1: Array = constants.get("V1_CAPABILITIES", [])
	var deferred: Array = constants.get("DEFERRED_CAPABILITIES", [])
	var schemas: Dictionary = MAP_DOC.ENTITY_SCHEMAS
	var publisher_caps: Dictionary = PUBLISHER.ENTITY_CAPABILITIES

	## 每个 V1 的 entity.*.v1 都要能在地图文档里放出来。
	for cap: Variant in v1:
		var name: String = str(cap)
		if not name.begins_with("entity."):
			continue
		var type: String = name.trim_prefix("entity.").trim_suffix(".v1")
		_check(schemas.has(type), "能力矩阵：V1 能力 %s 有对应实体类型" % name)
		_check(str(publisher_caps.get(type, "")) == name, "能力矩阵：发布器为 %s 映射能力名" % type)
	## 文档层支持的每个实体类型都要在 V1 里有能力名。
	for type_value: Variant in MAP_DOC.SUPPORTED_ENTITY_TYPES:
		var type2: String = str(type_value)
		var cap2: String = str(publisher_caps.get(type2, ""))
		_check(v1.has(cap2), "能力矩阵：实体类型 %s 的能力 %s 在 V1 名单内" % [type2, cap2])
	## 后置能力不能同时出现在 V1（两份名单互斥）。
	for cap3: Variant in deferred:
		_check(not v1.has(str(cap3)), "能力矩阵：后置能力 %s 不在 V1" % str(cap3))


func _check_parser() -> void:
	var parser: RefCounted = MOD_JSON.new()
	var doc: Variant = parser.call("parse_text", "{\"a\":[1,true,null],\"b\":\"\\u4e2d\\u6587\"}")
	var parsed: Dictionary = doc if doc is Dictionary else {}
	var items: Array = parsed.get("a", [])
	_check(items.size() == 3 and typeof(items[0]) == TYPE_INT and int(items[0]) == 1 and typeof(items[1]) == TYPE_BOOL and items[2] == null, "解析器保留整数/布尔/null")
	_check(str(parsed.get("b", "")) == "中文", "解析器处理 \\u 转义")
	var emoji: Variant = parser.call("parse_text", "\"\\ud83d\\ude00\"")
	_check(str(emoji) == "😀", "解析器处理 UTF-16 代理对")
	_expect_json_reject("解析器拒绝孤立代理项", "\"\\ud83d\"")
	_expect_json_reject("解析器拒绝前导零", "01")
	_expect_json_reject("解析器拒绝尾随逗号", "{\"a\":1,}")
	_expect_json_reject("解析器拒绝尾随内容", "{\"a\":1} x")
	_expect_json_reject("解析器拒绝超深嵌套", "[".repeat(40) + "]".repeat(40))
	var invalid_utf8: PackedByteArray = PackedByteArray([0x7B, 0x22, 0x61, 0x22, 0x3A, 0xFF, 0x7D])
	_check(not MOD_JSON.is_valid_utf8(invalid_utf8), "UTF-8 校验拒绝非法字节")
	var bad_bytes: Variant = parser.call("parse_bytes", invalid_utf8)
	_check(bad_bytes == null and not str(parser.call("last_error")).is_empty(), "解析器拒绝非法 UTF-8 字节")


func _expect_json_reject(label: String, text: String) -> void:
	var parser: RefCounted = MOD_JSON.new()
	parser.call("parse_text", text)
	_check(not str(parser.call("last_error")).is_empty(), label)


func _expect_open_reject(label: String, entries: Array, limits: Dictionary = {}) -> void:
	var path: String = _write_zip(entries)
	var pkg: RefCounted = MOD_PACKAGE.new()
	var ok: bool = bool(pkg.call("open_package", path, limits))
	_check(not ok, label)
	if ok:
		print("      未被拒绝（结构检查漏项）")
	else:
		print("      拒绝原因：%s" % _first_error(pkg))
	pkg.call("close_package")


func _expect_manifest_reject(label: String, entries: Array, limits: Dictionary = {}) -> void:
	var path: String = _write_zip(entries)
	var pkg: RefCounted = MOD_PACKAGE.new()
	if not bool(pkg.call("open_package", path, limits)):
		_check(false, "%s（结构层先失败：%s）" % [label, _first_error(pkg)])
		pkg.call("close_package")
		return
	var ok: bool = bool(pkg.call("load_manifest"))
	_check(not ok, label)
	if ok:
		print("      未被拒绝（清单检查漏项）")
	else:
		print("      拒绝原因：%s" % _first_error(pkg))
	pkg.call("close_package")


func _expect_materialize_reject(label: String, entries: Array, dest: String) -> void:
	var path: String = _write_zip(entries)
	var pkg: RefCounted = MOD_PACKAGE.new()
	if not bool(pkg.call("open_package", path)):
		_check(false, "%s（结构层先失败：%s）" % [label, _first_error(pkg)])
		pkg.call("close_package")
		return
	if not bool(pkg.call("load_manifest")):
		_check(false, "%s（清单层先失败：%s）" % [label, _first_error(pkg)])
		pkg.call("close_package")
		return
	var ok: bool = bool(pkg.call("materialize", dest))
	_check(not ok, label)
	if ok:
		print("      未被拒绝（落盘检查漏项）")
	else:
		print("      拒绝原因：%s" % _first_error(pkg))
	pkg.call("close_package")


func _first_error(pkg: RefCounted) -> String:
	var errs: Array = pkg.call("errors")
	if errs.is_empty():
		return "（无错误）"
	return str(errs[0])


func _manifest_doc(payloads: Dictionary, preview: PackedByteArray) -> Dictionary:
	var files: Array = []
	var maps: Array = []
	var campaigns: Array = []
	var paths: Array = payloads.keys()
	paths.sort()
	for path_value: Variant in paths:
		var path: String = str(path_value)
		var bytes: PackedByteArray = payloads[path_value]
		files.append({"path": path, "size": bytes.size(), "sha256": _sha256(bytes), "role": "runtime"})
		if path.begins_with("maps/"):
			maps.append(path)
		else:
			campaigns.append(path)
	files.append({"path": "preview.png", "size": preview.size(), "sha256": _sha256(preview), "role": "ui_preview"})
	return {
		"schema_version": 1,
		"mod_api_version": 1,
		"required_capabilities": ["map.v1", "campaign.v1", "entity.teleport.v1", "arrival_points.v1"],
		"id": "nobita.assault_remake",
		"name": {"zh_Hans": "突袭：重制版"},
		"version": "1.0.0",
		"author": "nobita",
		"description": "自动化校验用测试包",
		"type": "campaign",
		"game_version": ">=0.47.0 <1.0.0",
		"tags": ["test"],
		"dependencies": [],
		"load_after": [],
		"content": {"campaigns": campaigns, "maps": maps},
		"files": files,
	}


func _entries(manifest_bytes: PackedByteArray, payloads: Dictionary, preview: PackedByteArray) -> Array:
	var out: Array = [{"name": "mod.json", "data": manifest_bytes}]
	var paths: Array = payloads.keys()
	paths.sort()
	for path_value: Variant in paths:
		out.append({"name": str(path_value), "data": payloads[path_value]})
	out.append({"name": "preview.png", "data": preview})
	return out


func _without_entry(entries: Array, name: String) -> Array:
	var out: Array = []
	for entry: Variant in entries:
		if str((entry as Dictionary)["name"]) != name:
			out.append(entry)
	return out


func _mutate(entries: Array, name: String, patch: Dictionary) -> Array:
	var out: Array = []
	for entry: Variant in entries:
		var copy: Dictionary = (entry as Dictionary).duplicate(true)
		if str(copy["name"]) == name:
			for key: Variant in patch.keys():
				copy[str(key)] = patch[key]
		out.append(copy)
	return out


func _sha256(bytes: PackedByteArray) -> String:
	var ctx: HashingContext = HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


func _png(width: int, height: int) -> PackedByteArray:
	var out: PackedByteArray = PackedByteArray()
	for byte: int in SIGNATURE_PNG:
		out.append(byte)
	var ihdr: PackedByteArray = PackedByteArray()
	ihdr.append_array(_u32be(width))
	ihdr.append_array(_u32be(height))
	ihdr.append_array(PackedByteArray([8, 6, 0, 0, 0]))
	out.append_array(_chunk("IHDR", ihdr))
	out.append_array(_chunk("IEND", PackedByteArray()))
	return out


func _chunk(chunk_type: String, data: PackedByteArray) -> PackedByteArray:
	var out: PackedByteArray = PackedByteArray()
	out.append_array(_u32be(data.size()))
	var type_bytes: PackedByteArray = chunk_type.to_ascii_buffer()
	out.append_array(type_bytes)
	out.append_array(data)
	var crc_input: PackedByteArray = type_bytes.duplicate()
	crc_input.append_array(data)
	out.append_array(_u32be(MOD_PACKAGE.crc32_value(crc_input)))
	return out


func _build_zip(entries: Array) -> PackedByteArray:
	var out: PackedByteArray = PackedByteArray()
	var central: Array = []
	for entry_value: Variant in entries:
		var entry: Dictionary = entry_value
		var name: String = str(entry["name"])
		var local_name: String = str(entry.get("local_name", name))
		var data: PackedByteArray = entry["data"]
		var method: int = int(entry.get("method", 0))
		var flags: int = int(entry.get("flags", 0))
		var crc: int = int(entry.get("crc_override", MOD_PACKAGE.crc32_value(data)))
		var size: int = int(entry.get("size_override", data.size()))
		var name_bytes: PackedByteArray = name.to_utf8_buffer()
		var local_name_bytes: PackedByteArray = local_name.to_utf8_buffer()
		var offset: int = out.size()

		out.append_array(_u32b(0x04034b50))
		out.append_array(_u16b(20))
		out.append_array(_u16b(flags))
		out.append_array(_u16b(method))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u32b(crc))
		out.append_array(_u32b(size))
		out.append_array(_u32b(size))
		out.append_array(_u16b(local_name_bytes.size()))
		out.append_array(_u16b(0))
		out.append_array(local_name_bytes)
		out.append_array(data)

		central.append({
			"name": name_bytes,
			"flags": flags,
			"method": method,
			"crc": crc,
			"size": size,
			"offset": int(entry.get("local_offset_override", offset)),
			"external": int(entry.get("external_attrs", 0)),
		})

	var cd_start: int = out.size()
	for item: Dictionary in central:
		var name_bytes: PackedByteArray = item["name"]
		out.append_array(_u32b(0x02014b50))
		out.append_array(_u16b(20))
		out.append_array(_u16b(20))
		out.append_array(_u16b(int(item["flags"])))
		out.append_array(_u16b(int(item["method"])))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u32b(int(item["crc"])))
		out.append_array(_u32b(int(item["size"])))
		out.append_array(_u32b(int(item["size"])))
		out.append_array(_u16b(name_bytes.size()))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u32b(int(item["external"])))
		out.append_array(_u32b(int(item["offset"])))
		out.append_array(name_bytes)
	var cd_size: int = out.size() - cd_start

	out.append_array(_u32b(0x06054b50))
	out.append_array(_u16b(0))
	out.append_array(_u16b(0))
	out.append_array(_u16b(central.size()))
	out.append_array(_u16b(central.size()))
	out.append_array(_u32b(cd_size))
	out.append_array(_u32b(cd_start))
	out.append_array(_u16b(0))
	return out


func _write_zip(entries: Array) -> String:
	_zip_index += 1
	var path: String = _root.path_join("case_%02d.zip" % _zip_index)
	var bytes: PackedByteArray = _build_zip(entries)
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		_check(false, "无法写入测试包：%s" % path)
		return path
	file.store_buffer(bytes)
	file.close()
	return path


func _u16b(value: int) -> PackedByteArray:
	return PackedByteArray([value & 0xFF, (value >> 8) & 0xFF])


## PNG 用大端，ZIP 用小端：两套写入器分开，避免再次混用。
func _u32be(value: int) -> PackedByteArray:
	return PackedByteArray([(value >> 24) & 0xFF, (value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF])


func _u32b(value: int) -> PackedByteArray:
	return PackedByteArray([value & 0xFF, (value >> 8) & 0xFF, (value >> 16) & 0xFF, (value >> 24) & 0xFF])


func _rmrf(path: String) -> void:
	var dir: DirAccess = DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var name: String = dir.get_next()
	while name != "":
		if name != "." and name != "..":
			var full: String = path.path_join(name)
			if dir.current_is_dir():
				_rmrf(full)
			else:
				DirAccess.remove_absolute(ProjectSettings.globalize_path(full))
		name = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
