extends RefCounted

## 包内相对路径规范化（清单与 ZIP 条目共用唯一规则）
## ── 架构定位 ──
## 系统：模组加载 ｜ 层：数据校验（RefCounted，纯函数）
## 职责：判定作者声明的相对路径能否安全落盘与跨平台解压。
## 依赖：无。
## 约束：只做路径合法性，不判断文件类型/角色；不做 URL 解码，不做大小写折叠。
## 调用方：const MOD_PATHS = preload("res://script/mod/mod_paths.gd")

const MAX_PATH_BYTES := 255
const MAX_SEGMENTS := 16
const RESERVED_NAMES := [
	"con", "prn", "aux", "nul",
	"com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9",
	"lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9",
]
const FORBIDDEN_CHARS := ["<", ">", "\"", "|", "?", "*", ":", "\\"]


## 返回 { "ok": bool, "path": String, "error": String }。
static func normalize(path: String) -> Dictionary:
	if path.is_empty():
		return _bad("路径为空")
	if path.to_utf8_buffer().size() > MAX_PATH_BYTES:
		return _bad("路径超过 %d 字节" % MAX_PATH_BYTES)
	if path.begins_with("/") or path.begins_with("\\"):
		return _bad("不允许绝对路径：%s" % path)
	for ch: String in FORBIDDEN_CHARS:
		if path.contains(ch):
			return _bad("路径含禁用字符 %s：%s" % [ch, path])
	for i: int in path.length():
		if path.unicode_at(i) < 0x20:
			return _bad("路径含控制字符：%s" % path)
	var segments: PackedStringArray = path.split("/", true)
	if segments.size() > MAX_SEGMENTS:
		return _bad("路径层级超过 %d：%s" % [MAX_SEGMENTS, path])
	for segment: String in segments:
		if segment.is_empty():
			return _bad("路径含空段：%s" % path)
		if segment == "." or segment == "..":
			return _bad("不允许相对路径段：%s" % path)
		if segment.ends_with(" ") or segment.ends_with("."):
			return _bad("路径段不能以空格或点结尾：%s" % path)
		if RESERVED_NAMES.has(segment.to_lower()):
			return _bad("Windows 保留文件名：%s" % path)
	return {"ok": true, "path": path, "error": ""}


## 两个路径是否仅大小写不同（Windows/macOS 会落成同一文件）。
static func case_key(path: String) -> String:
	return path.to_lower()


static func _bad(message: String) -> Dictionary:
	return {"ok": false, "path": "", "error": message}
