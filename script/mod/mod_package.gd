extends RefCounted

## L1 ZIP 包有界读取与校验
## ── 架构定位 ──
## 系统：模组加载 ｜ 层：包校验（RefCounted，无节点）
## 职责：只接受 STORE（方法 0）条目；有界解析 EOCD/中央目录/本地头，
##       校验路径、区间、长度、CRC、SHA-256 与 PNG 头，再分块落盘。
## 依赖：mod_json（严格解析）、mod_manifest（清单）、mod_paths（路径）。
## 约束：
##   - 不调用 ZIPReader.read_file()（整项读入内存，无法在分配前限制炸弹）。
##   - 不挂载资源包，不解压 DEFLATE/ZIP64/加密/数据描述符/分卷/符号链接。
##   - 结构不明即拒绝，不“先试试看”；失败不写目标目录的半成品之外的东西。
## 调用方：
##   const MOD_PACKAGE = preload("res://script/mod/mod_package.gd")
##   var pkg = MOD_PACKAGE.new()
##   if not pkg.open_package(zip_path): ...
##   if not pkg.load_manifest(): ...
##   if not pkg.materialize("user://mods/staging/x"): ...

const MOD_JSON = preload("res://script/mod/mod_json.gd")
const MOD_MANIFEST = preload("res://script/mod/mod_manifest.gd")
const MOD_PATHS = preload("res://script/mod/mod_paths.gd")

const SIG_LOCAL := 0x04034b50
const SIG_CENTRAL := 0x02014b50
const SIG_EOCD := 0x06054b50
const SIG_EOCD64_LOCATOR := 0x07064b50
const FLAG_ENCRYPTED := 0x0001
const FLAG_DATA_DESCRIPTOR := 0x0008
const FLAG_UTF8 := 0x0800
const ALLOWED_FLAGS := FLAG_UTF8
const MAX_COMMENT := 65535
const MAX_CENTRAL_DIRECTORY_BYTES := 8388608
const CHUNK_BYTES := 65536
const MAX_ERRORS := 32

const DEFAULT_LIMITS := {
	"max_entries": 4096,
	"max_total_bytes": 536870912,
	"max_file_bytes": 67108864,
	"max_manifest_bytes": 262144,
	"max_preview_bytes": 2097152,
	"max_preview_width": 1280,
	"max_preview_height": 720,
}

static var _crc_table: PackedInt64Array = PackedInt64Array()

var _file: FileAccess = null
var _size: int = 0
var _cd_offset: int = 0
var _cd_size: int = 0
var _entry_count: int = 0
var _entries: Array = []
var _by_path: Dictionary = {}
var _by_path_case: Dictionary = {}
var _limits: Dictionary = {}
var _errors: Array[String] = []
var _manifest: Dictionary = {}
var _manifest_hash: String = ""
var _manifest_mod_id: String = ""
var _verified: Dictionary = {}


func errors() -> Array:
	return _errors.duplicate()


func last_error() -> String:
	return _errors[0] if not _errors.is_empty() else ""


func entries() -> Array:
	return _entries.duplicate(true)


func entry_paths() -> Array:
	var out: Array = []
	for entry: Dictionary in _entries:
		out.append(str(entry["path"]))
	return out


func manifest() -> Dictionary:
	return _manifest.duplicate(true)


func manifest_hash() -> String:
	return _manifest_hash


func mod_id() -> String:
	return _manifest_mod_id


## 已校验文件的 path → sha256（materialize 成功后可用）。
func verified_files() -> Dictionary:
	return _verified.duplicate()


func close_package() -> void:
	if _file != null:
		_file.close()
		_file = null


## 打开并做结构校验；不读取清单、不落盘。
func open_package(path: String, limits: Dictionary = {}) -> bool:
	_errors.clear()
	_entries.clear()
	_by_path.clear()
	_by_path_case.clear()
	_manifest = {}
	_manifest_hash = ""
	_manifest_mod_id = ""
	_verified.clear()
	_limits = DEFAULT_LIMITS.duplicate(true)
	for key: Variant in limits.keys():
		_limits[str(key)] = limits[key]
	close_package()

	_file = FileAccess.open(path, FileAccess.READ)
	if _file == null:
		return _fail("无法打开包：%s（%s）" % [path, error_string(FileAccess.get_open_error())])
	_size = _file.get_length()
	if _size < 22:
		close_package()
		return _fail("文件过小，不是有效 ZIP")
	if not _read_eocd():
		close_package()
		return false
	if not _read_central_directory():
		close_package()
		return false
	if not _read_local_headers():
		close_package()
		return false
	if not _check_entry_limits():
		close_package()
		return false
	_entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["path"]) < str(b["path"]))
	return true


## 读取并校验 mod.json，再核对“声明文件集合 == 包内文件集合”，最后校验预览图。
func load_manifest() -> bool:
	if _file == null:
		return _fail("包尚未打开")
	var raw: PackedByteArray = read_entry("mod.json", int(_limits["max_manifest_bytes"]))
	if raw.is_empty():
		if _errors.is_empty():
			_fail("缺少 mod.json")
		return false

	var parser: RefCounted = MOD_JSON.new()
	var doc: Variant = parser.call("parse_bytes", raw, int(_limits["max_manifest_bytes"]))
	var parse_error: String = str(parser.call("last_error"))
	if not parse_error.is_empty():
		return _fail("mod.json 解析失败：%s" % parse_error)
	if not (doc is Dictionary):
		return _fail("mod.json 顶层必须是对象")

	var validator: RefCounted = MOD_MANIFEST.new()
	if not bool(validator.call("validate", doc)):
		var messages: Array = validator.call("errors")
		for message: Variant in messages:
			_fail(str(message))
		return false
	_manifest = validator.call("manifest")
	_manifest_hash = str(validator.call("manifest_hash"))
	_manifest_mod_id = str(validator.call("mod_id"))

	var declared: Dictionary = {}
	var preview_path: String = ""
	for file_entry: Variant in _manifest.get("files", []):
		var f: Dictionary = file_entry
		declared[str(f["path"])] = f
		if str(f["role"]) == "ui_preview":
			preview_path = str(f["path"])

	var actual: Dictionary = {}
	for entry: Dictionary in _entries:
		var entry_path: String = str(entry["path"])
		if entry_path == "mod.json":
			continue
		actual[entry_path] = true
	for entry_path: Variant in actual.keys():
		if not declared.has(str(entry_path)):
			return _fail("包内存在未声明文件：%s" % str(entry_path))
	for declared_path: Variant in declared.keys():
		if not actual.has(str(declared_path)):
			return _fail("清单声明的文件缺失：%s" % str(declared_path))

	if preview_path.is_empty():
		return _fail("缺少预览图声明")
	var preview_bytes: PackedByteArray = read_entry(preview_path, int(_limits["max_preview_bytes"]))
	if preview_bytes.is_empty():
		return _fail("预览图读取失败：%s" % preview_path)
	if not _check_png(preview_bytes, preview_path):
		return false
	return true


## 读取单个条目（有界 + CRC 校验）。失败返回空数组。
func read_entry(path: String, max_bytes: int) -> PackedByteArray:
	if _file == null:
		_fail("包尚未打开")
		return PackedByteArray()
	var entry: Variant = _by_path.get(path)
	if entry == null:
		_fail("包内不存在条目：%s" % path)
		return PackedByteArray()
	var e: Dictionary = entry
	var size: int = int(e["uncomp_size"])
	if size > max_bytes:
		_fail("条目超过读取上限 %d：%s" % [max_bytes, path])
		return PackedByteArray()
	var data: PackedByteArray = _read_at(int(e["data_offset"]), size)
	if data.size() != size:
		_fail("条目读取不完整：%s" % path)
		return PackedByteArray()
	if crc32_value(data) != int(e["crc32"]):
		_fail("条目 CRC 不符：%s" % path)
		return PackedByteArray()
	return data


## 按清单逐项流式校验并落盘。write_files=false 时只校验不写。
func materialize(dest_dir: String, write_files: bool = true) -> bool:
	if _file == null:
		return _fail("包尚未打开")
	if _manifest.is_empty():
		return _fail("尚未加载有效清单")
	_verified.clear()
	if write_files and dest_dir.is_empty():
		return _fail("目标目录为空")
	var files: Array = _manifest.get("files", [])
	var order: Array = []
	for file_entry: Variant in files:
		order.append(file_entry)
	order.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["path"]) < str(b["path"]))

	for file_entry: Variant in order:
		var f: Dictionary = file_entry
		var path: String = str(f["path"])
		var entry: Variant = _by_path.get(path)
		if entry == null:
			return _fail("清单文件不存在于包内：%s" % path)
		var e: Dictionary = entry
		if int(e["uncomp_size"]) != int(f["size"]):
			return _fail("文件大小与清单不符：%s（实际 %d，声明 %d）" % [path, int(e["uncomp_size"]), int(f["size"])])
		var target: String = ""
		if write_files:
			target = dest_dir.path_join(path)
		var sha: String = _stream_copy(e, target, write_files)
		if sha.is_empty():
			return false
		if sha != str(f["sha256"]):
			return _fail("文件哈希与清单不符：%s" % path)
		_verified[path] = sha
	return true


## 把包内 mod.json 原样写到 target。
## 清单不在 `files` 声明内（它描述载荷而非自身），materialize 不会写它，
## 但安装目录必须保留一份原件供启动复核；CRC 与读取边界由 _stream_copy 校验。
func extract_manifest(target: String) -> bool:
	if _file == null:
		return _fail("包尚未打开")
	if _manifest.is_empty():
		return _fail("尚未加载有效清单")
	if target.is_empty():
		return _fail("目标路径为空")
	var entry: Variant = _by_path.get("mod.json")
	if entry == null:
		return _fail("包内缺少 mod.json 条目")
	if _stream_copy(entry, target, true).is_empty():
		return false
	return true


func _read_eocd() -> bool:
	var tail_len: int = mini(_size, 22 + MAX_COMMENT)
	var tail_start: int = _size - tail_len
	var tail: PackedByteArray = _read_at(tail_start, tail_len)
	if tail.size() != tail_len:
		return _fail("无法读取 ZIP 尾部")
	var index: int = -1
	for i: int in range(tail_len - 22, -1, -1):
		if _u32(tail, i) == SIG_EOCD:
			var comment_len: int = _u16(tail, i + 20)
			if i + 22 + comment_len == tail_len:
				index = i
				break
	if index < 0:
		return _fail("未找到有效 EOCD（可能是分卷、截断或尾部有多余数据）")
	var disk: int = _u16(tail, index + 4)
	var cd_disk: int = _u16(tail, index + 6)
	var count_disk: int = _u16(tail, index + 8)
	var count: int = _u16(tail, index + 10)
	var cd_size: int = _u32(tail, index + 12)
	var cd_offset: int = _u32(tail, index + 16)
	var eocd_abs: int = tail_start + index

	if disk != 0 or cd_disk != 0 or count_disk != count:
		return _fail("不支持分卷 ZIP")
	if count <= 0:
		return _fail("包内没有条目")
	if count == 0xFFFF or cd_size == 0xFFFFFFFF or cd_offset == 0xFFFFFFFF:
		return _fail("不支持 ZIP64")
	if eocd_abs >= 20:
		var locator: PackedByteArray = _read_at(eocd_abs - 20, 4)
		if locator.size() == 4 and _u32(locator, 0) == SIG_EOCD64_LOCATOR:
			return _fail("不支持 ZIP64")
	if cd_size <= 0:
		return _fail("中央目录为空")
	if cd_size > MAX_CENTRAL_DIRECTORY_BYTES:
		return _fail("中央目录超过 %d 字节" % MAX_CENTRAL_DIRECTORY_BYTES)
	if cd_offset <= 0 or cd_offset + cd_size != eocd_abs:
		return _fail("中央目录与 EOCD 不连续（结构不受支持）")
	_cd_offset = cd_offset
	_cd_size = cd_size
	_entry_count = count
	return true


func _read_central_directory() -> bool:
	var cd: PackedByteArray = _read_at(_cd_offset, _cd_size)
	if cd.size() != _cd_size:
		return _fail("无法读取中央目录")
	var pos: int = 0
	for index: int in _entry_count:
		if pos + 46 > cd.size():
			return _fail("中央目录条目 %d 越界" % index)
		if _u32(cd, pos) != SIG_CENTRAL:
			return _fail("中央目录条目 %d 签名错误" % index)
		var flags: int = _u16(cd, pos + 8)
		var method: int = _u16(cd, pos + 10)
		var crc: int = _u32(cd, pos + 16)
		var comp_size: int = _u32(cd, pos + 20)
		var uncomp_size: int = _u32(cd, pos + 24)
		var name_len: int = _u16(cd, pos + 28)
		var extra_len: int = _u16(cd, pos + 30)
		var comment_len: int = _u16(cd, pos + 32)
		var disk_start: int = _u16(cd, pos + 34)
		var external_attrs: int = _u32(cd, pos + 38)
		var local_offset: int = _u32(cd, pos + 42)
		var total_len: int = 46 + name_len + extra_len + comment_len
		if pos + total_len > cd.size():
			return _fail("中央目录条目 %d 长度越界" % index)
		if name_len <= 0:
			return _fail("中央目录条目 %d 文件名为空" % index)
		var name_bytes: PackedByteArray = cd.slice(pos + 46, pos + 46 + name_len)
		pos += total_len

		if disk_start != 0:
			return _fail("不支持分卷条目（disk_start=%d）" % disk_start)
		if flags & FLAG_ENCRYPTED != 0:
			return _fail("不支持加密条目：%s" % _name_or_hex(name_bytes))
		if flags & FLAG_DATA_DESCRIPTOR != 0:
			return _fail("不支持数据描述符条目：%s" % _name_or_hex(name_bytes))
		if flags & ~ALLOWED_FLAGS != 0:
			return _fail("条目含未支持标志 0x%04X：%s" % [flags, _name_or_hex(name_bytes)])
		if method != 0:
			return _fail("仅支持 STORE（方法 0），实际方法 %d：%s" % [method, _name_or_hex(name_bytes)])
		if comp_size != uncomp_size:
			return _fail("STORE 条目压缩/解压长度不一致：%s" % _name_or_hex(name_bytes))
		if comp_size == 0xFFFFFFFF or uncomp_size == 0xFFFFFFFF:
			return _fail("不支持 ZIP64 条目：%s" % _name_or_hex(name_bytes))
		if not MOD_JSON.is_valid_utf8(name_bytes):
			return _fail("条目名不是合法 UTF-8")
		var name: String = name_bytes.get_string_from_utf8()
		if name.ends_with("/"):
			return _fail("不接受目录条目：%s" % name)
		if (external_attrs & 0x10) != 0:
			return _fail("不接受目录条目：%s" % name)
		if ((external_attrs >> 16) & 0xF000) == 0xA000:
			return _fail("不接受符号链接条目：%s" % name)
		var norm: Dictionary = MOD_PATHS.normalize(name)
		if not bool(norm.get("ok", false)):
			return _fail(str(norm.get("error", "条目路径非法")))
		if _by_path.has(name):
			return _fail("条目路径重复：%s" % name)
		var case_key: String = MOD_PATHS.case_key(name)
		if _by_path_case.has(case_key):
			return _fail("条目路径仅大小写不同：%s" % name)
		_by_path_case[case_key] = name

		var entry: Dictionary = {
			"path": name,
			"name_bytes": name_bytes,
			"flags": flags,
			"method": method,
			"crc32": crc,
			"comp_size": comp_size,
			"uncomp_size": uncomp_size,
			"local_offset": local_offset,
			"data_offset": -1,
		}
		_entries.append(entry)
		_by_path[name] = entry
	if pos != cd.size():
		return _fail("中央目录长度与声明不符")
	return true


func _read_local_headers() -> bool:
	var ranges: Array = []
	for entry: Dictionary in _entries:
		var name: String = str(entry["path"])
		var local_offset: int = int(entry["local_offset"])
		if local_offset < 0 or local_offset + 30 > _cd_offset:
			return _fail("条目本地头偏移越界：%s" % name)
		var header: PackedByteArray = _read_at(local_offset, 30)
		if header.size() != 30:
			return _fail("无法读取本地头：%s" % name)
		if _u32(header, 0) != SIG_LOCAL:
			return _fail("本地头签名错误：%s" % name)
		var flags: int = _u16(header, 6)
		var method: int = _u16(header, 8)
		var crc: int = _u32(header, 14)
		var comp_size: int = _u32(header, 18)
		var uncomp_size: int = _u32(header, 22)
		var name_len: int = _u16(header, 26)
		var extra_len: int = _u16(header, 28)
		var central_name_bytes: PackedByteArray = entry["name_bytes"]
		if name_len != central_name_bytes.size():
			return _fail("本地头与中央目录文件名长度不一致：%s" % name)
		var local_name: PackedByteArray = _read_at(local_offset + 30, name_len)
		if local_name != entry["name_bytes"]:
			return _fail("本地头与中央目录文件名不一致：%s" % name)
		if flags != int(entry["flags"]) or method != int(entry["method"]):
			return _fail("本地头标志/方法与中央目录不一致：%s" % name)
		if crc != int(entry["crc32"]) or comp_size != int(entry["comp_size"]) or uncomp_size != int(entry["uncomp_size"]):
			return _fail("本地头长度/CRC 与中央目录不一致：%s" % name)
		var data_offset: int = local_offset + 30 + name_len + extra_len
		if data_offset + comp_size > _cd_offset:
			return _fail("条目数据区间越过中央目录：%s" % name)
		entry["data_offset"] = data_offset
		ranges.append({"start": data_offset, "end": data_offset + comp_size, "path": name})

	ranges.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["start"]) < int(b["start"]))
	var previous_end: int = 0
	for item: Dictionary in ranges:
		if int(item["start"]) < previous_end:
			return _fail("条目数据区间重叠：%s" % str(item["path"]))
		previous_end = int(item["end"])
	return true


func _check_entry_limits() -> bool:
	var max_entries: int = int(_limits["max_entries"])
	var max_file: int = int(_limits["max_file_bytes"])
	var max_total: int = int(_limits["max_total_bytes"])
	if _entries.size() > max_entries:
		return _fail("条目数 %d 超过上限 %d" % [_entries.size(), max_entries])
	var total: int = 0
	for entry: Dictionary in _entries:
		var size: int = int(entry["uncomp_size"])
		if size > max_file:
			return _fail("条目超过单文件上限 %d：%s" % [max_file, str(entry["path"])])
		total += size
	if total > max_total:
		return _fail("解压总量 %d 超过上限 %d" % [total, max_total])
	return true


func _stream_copy(entry: Dictionary, target: String, write_files: bool) -> String:
	var out: FileAccess = null
	if write_files:
		var dir: String = target.get_base_dir()
		if not dir.is_empty():
			var dir_error: Error = DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
			if dir_error != OK:
				_fail("无法创建目录 %s（%s）" % [dir, error_string(dir_error)])
				return ""
		out = FileAccess.open(target, FileAccess.WRITE)
		if out == null:
			_fail("无法写入 %s（%s）" % [target, error_string(FileAccess.get_open_error())])
			return ""
	_file.seek(int(entry["data_offset"]))
	var remain: int = int(entry["uncomp_size"])
	var crc: int = 0xFFFFFFFF
	var ctx: HashingContext = HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	while remain > 0:
		var want: int = mini(CHUNK_BYTES, remain)
		var chunk: PackedByteArray = _file.get_buffer(want)
		if chunk.size() != want:
			if out != null:
				out.close()
			_fail("读取条目不完整：%s" % str(entry["path"]))
			return ""
		crc = crc32_update(crc, chunk)
		ctx.update(chunk)
		if out != null:
			out.store_buffer(chunk)
		remain -= want
	if out != null:
		out.close()
	if (crc ^ 0xFFFFFFFF) != int(entry["crc32"]):
		_fail("条目 CRC 不符：%s" % str(entry["path"]))
		return ""
	return ctx.finish().hex_encode()


func _check_png(bytes: PackedByteArray, label: String) -> bool:
	var signature: PackedByteArray = PackedByteArray([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
	if bytes.size() < 8 + 12 + 13 + 12:
		return _fail("预览图过小：%s" % label)
	for i: int in 8:
		if bytes[i] != signature[i]:
			return _fail("预览图不是 PNG：%s" % label)
	var pos: int = 8
	var first: bool = true
	var chunks: int = 0
	while pos + 12 <= bytes.size():
		chunks += 1
		if chunks > 4096:
			return _fail("预览图分块过多：%s" % label)
		var length: int = _u32_be(bytes, pos)
		if length < 0 or pos + 12 + length > bytes.size():
			return _fail("预览图分块长度越界：%s" % label)
		var type_bytes: PackedByteArray = bytes.slice(pos + 4, pos + 8)
		var chunk_type: String = type_bytes.get_string_from_ascii()
		var data: PackedByteArray = bytes.slice(pos + 8, pos + 8 + length)
		var stored_crc: int = _u32_be(bytes, pos + 8 + length)
		var computed_crc: int = crc32_value(bytes.slice(pos + 4, pos + 8 + length))
		if stored_crc != computed_crc:
			return _fail("预览图分块 CRC 不符：%s（%s）" % [label, chunk_type])
		if first:
			if chunk_type != "IHDR" or length != 13:
				return _fail("预览图首个分块必须是 IHDR：%s" % label)
			var width: int = _u32_be(data, 0)
			var height: int = _u32_be(data, 4)
			if width <= 0 or height <= 0:
				return _fail("预览图尺寸非法：%s" % label)
			if width > int(_limits["max_preview_width"]) or height > int(_limits["max_preview_height"]):
				return _fail("预览图尺寸 %dx%d 超过上限 %dx%d" % [width, height, int(_limits["max_preview_width"]), int(_limits["max_preview_height"])])
			first = false
		if chunk_type == "IEND":
			return true
		pos += 12 + length
	return _fail("预览图缺少 IEND：%s" % label)


func _read_at(offset: int, length: int) -> PackedByteArray:
	if _file == null:
		return PackedByteArray()
	if offset < 0 or length < 0 or offset + length > _size:
		return PackedByteArray()
	_file.seek(offset)
	var data: PackedByteArray = _file.get_buffer(length)
	return data


func _name_or_hex(name_bytes: PackedByteArray) -> String:
	if MOD_JSON.is_valid_utf8(name_bytes):
		return name_bytes.get_string_from_utf8()
	return "<非 UTF-8 名称 %d 字节>" % name_bytes.size()


func _fail(message: String) -> bool:
	if _errors.size() < MAX_ERRORS:
		_errors.append(message)
	return false


static func _u16(data: PackedByteArray, offset: int) -> int:
	if offset < 0 or offset + 2 > data.size():
		return -1
	return int(data[offset]) | (int(data[offset + 1]) << 8)


static func _u32(data: PackedByteArray, offset: int) -> int:
	if offset < 0 or offset + 4 > data.size():
		return -1
	return int(data[offset]) | (int(data[offset + 1]) << 8) | (int(data[offset + 2]) << 16) | (int(data[offset + 3]) << 24)


## 大端 32 位：PNG 规范里分块长度、宽高与 CRC 都是大端，ZIP 是小端。
## 两者不能共用一个读取器 —— 混用会让所有标准 PNG 被判「分块长度越界」。
static func _u32_be(data: PackedByteArray, offset: int) -> int:
	if offset < 0 or offset + 4 > data.size():
		return -1
	return (int(data[offset]) << 24) | (int(data[offset + 1]) << 16) | (int(data[offset + 2]) << 8) | int(data[offset + 3])


## CRC-32（IEEE 802.3），供包校验与预览图分块校验共用。
static func crc32_update(state: int, data: PackedByteArray) -> int:
	_ensure_crc_table()
	var value: int = state
	for byte: int in data:
		value = _crc_table[(value ^ byte) & 0xFF] ^ (value >> 8)
	return value


static func crc32_value(data: PackedByteArray) -> int:
	return crc32_update(0xFFFFFFFF, data) ^ 0xFFFFFFFF


static func _ensure_crc_table() -> void:
	if _crc_table.size() == 256:
		return
	_crc_table.resize(256)
	for i: int in 256:
		var value: int = i
		for bit: int in 8:
			if (value & 1) != 0:
				value = 0xEDB88320 ^ (value >> 1)
			else:
				value = value >> 1
		_crc_table[i] = value
