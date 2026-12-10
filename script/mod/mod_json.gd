extends RefCounted

## 严格有界 JSON 解析器
## ── 架构定位 ──
## 系统：模组加载 ｜ 层：数据校验（RefCounted，无节点）
## 职责：在分配前限制字节/嵌套/键数/字符串长度，拒绝重复键、非法 UTF-8、
##       非有限数、前导零、尾随内容；供 mod.json 与 .l3dmap 预检使用。
## 依赖：无。
## 约束：解析成功只代表“是合法 JSON 且结构有界”，不代表 schema 通过。
## 调用方：
##   const MOD_JSON = preload("res://script/mod/mod_json.gd")
##   var parser = MOD_JSON.new()
##   var value: Variant = parser.parse_bytes(bytes)
##   if not parser.last_error().is_empty(): ...

const DEFAULT_MAX_BYTES := 1048576
const MAX_DEPTH := 32
const MAX_TOTAL_KEYS := 8192
const MAX_ARRAY_ITEMS := 262144
const MAX_STRING_CHARS := 65535

var _text: String = ""
var _pos: int = 0
var _len: int = 0
var _depth: int = 0
var _keys: int = 0
var _error: String = ""


func last_error() -> String:
	return _error


## 解析字符串文本。失败返回 null，原因见 last_error()。
func parse_text(text: String, max_bytes: int = DEFAULT_MAX_BYTES) -> Variant:
	_error = ""
	_text = text
	_pos = 0
	_len = text.length()
	_depth = 0
	_keys = 0
	if text.to_utf8_buffer().size() > max_bytes:
		return _fail_null("JSON 超过 %d 字节上限" % max_bytes)
	_skip_ws()
	var value: Variant = _parse_value()
	if not _error.is_empty():
		return null
	_skip_ws()
	if _pos != _len:
		return _fail_null("JSON 尾部存在多余内容（字符位置 %d）" % _pos)
	_text = ""
	return value


## 解析字节。先校验 UTF-8，再转文本解析。
func parse_bytes(bytes: PackedByteArray, max_bytes: int = DEFAULT_MAX_BYTES) -> Variant:
	_error = ""
	if bytes.size() > max_bytes:
		return _fail_null("JSON 超过 %d 字节上限" % max_bytes)
	if not is_valid_utf8(bytes):
		return _fail_null("JSON 不是合法 UTF-8")
	return parse_text(bytes.get_string_from_utf8(), max_bytes)


## UTF-8 合法性（拒绝超长编码、代理项、超出 U+10FFFF）。
static func is_valid_utf8(bytes: PackedByteArray) -> bool:
	var i: int = 0
	var n: int = bytes.size()
	while i < n:
		var b0: int = bytes[i]
		if b0 <= 0x7F:
			i += 1
			continue
		if b0 >= 0xC2 and b0 <= 0xDF:
			if i + 1 >= n:
				return false
			var b1: int = bytes[i + 1]
			if b1 < 0x80 or b1 > 0xBF:
				return false
			i += 2
			continue
		if b0 == 0xE0:
			if i + 2 >= n:
				return false
			var e0b1: int = bytes[i + 1]
			var e0b2: int = bytes[i + 2]
			if e0b1 < 0xA0 or e0b1 > 0xBF or e0b2 < 0x80 or e0b2 > 0xBF:
				return false
			i += 3
			continue
		if b0 >= 0xE1 and b0 <= 0xEC:
			if i + 2 >= n:
				return false
			var e1b1: int = bytes[i + 1]
			var e1b2: int = bytes[i + 2]
			if e1b1 < 0x80 or e1b1 > 0xBF or e1b2 < 0x80 or e1b2 > 0xBF:
				return false
			i += 3
			continue
		if b0 == 0xED:
			if i + 2 >= n:
				return false
			var edb1: int = bytes[i + 1]
			var edb2: int = bytes[i + 2]
			if edb1 < 0x80 or edb1 > 0x9F or edb2 < 0x80 or edb2 > 0xBF:
				return false
			i += 3
			continue
		if b0 >= 0xEE and b0 <= 0xEF:
			if i + 2 >= n:
				return false
			var eeb1: int = bytes[i + 1]
			var eeb2: int = bytes[i + 2]
			if eeb1 < 0x80 or eeb1 > 0xBF or eeb2 < 0x80 or eeb2 > 0xBF:
				return false
			i += 3
			continue
		if b0 == 0xF0:
			if i + 3 >= n:
				return false
			var f0b1: int = bytes[i + 1]
			var f0b2: int = bytes[i + 2]
			var f0b3: int = bytes[i + 3]
			if f0b1 < 0x90 or f0b1 > 0xBF or f0b2 < 0x80 or f0b2 > 0xBF or f0b3 < 0x80 or f0b3 > 0xBF:
				return false
			i += 4
			continue
		if b0 >= 0xF1 and b0 <= 0xF3:
			if i + 3 >= n:
				return false
			var f1b1: int = bytes[i + 1]
			var f1b2: int = bytes[i + 2]
			var f1b3: int = bytes[i + 3]
			if f1b1 < 0x80 or f1b1 > 0xBF or f1b2 < 0x80 or f1b2 > 0xBF or f1b3 < 0x80 or f1b3 > 0xBF:
				return false
			i += 4
			continue
		if b0 == 0xF4:
			if i + 3 >= n:
				return false
			var f4b1: int = bytes[i + 1]
			var f4b2: int = bytes[i + 2]
			var f4b3: int = bytes[i + 3]
			if f4b1 < 0x80 or f4b1 > 0x8F or f4b2 < 0x80 or f4b2 > 0xBF or f4b3 < 0x80 or f4b3 > 0xBF:
				return false
			i += 4
			continue
		return false
	return true


func _parse_value() -> Variant:
	_skip_ws()
	if _pos >= _len:
		return _fail_null("JSON 意外结束")
	var ch: String = _text[_pos]
	match ch:
		"{":
			return _parse_object()
		"[":
			return _parse_array()
		"\"":
			return _parse_string()
		"t":
			return _parse_literal("true", true)
		"f":
			return _parse_literal("false", false)
		"n":
			return _parse_literal("null", null)
		_:
			if ch == "-" or _is_digit(ch):
				return _parse_number()
			return _fail_null("未知字符：%s（位置 %d）" % [ch, _pos])


func _parse_object() -> Variant:
	_pos += 1
	_depth += 1
	if _depth > MAX_DEPTH:
		return _fail_null("嵌套超过 %d 层" % MAX_DEPTH)
	var out: Dictionary = {}
	_skip_ws()
	if _peek() == "}":
		_pos += 1
		_depth -= 1
		return out
	while true:
		_skip_ws()
		if _peek() != "\"":
			return _fail_null("对象键必须是字符串（位置 %d）" % _pos)
		var key: Variant = _parse_string()
		if not _error.is_empty():
			return null
		if out.has(key):
			return _fail_null("重复的键：%s" % str(key))
		_keys += 1
		if _keys > MAX_TOTAL_KEYS:
			return _fail_null("键数量超过 %d" % MAX_TOTAL_KEYS)
		_skip_ws()
		if _peek() != ":":
			return _fail_null("键后缺少冒号（位置 %d）" % _pos)
		_pos += 1
		_skip_ws()
		var value: Variant = _parse_value()
		if not _error.is_empty():
			return null
		out[key] = value
		_skip_ws()
		var ch: String = _peek()
		if ch == ",":
			_pos += 1
			continue
		if ch == "}":
			_pos += 1
			_depth -= 1
			return out
		return _fail_null("对象缺少逗号或右花括号（位置 %d）" % _pos)
	# 编译器不证明 while true 必然返回，保留显式兜底。
	return null


func _parse_array() -> Variant:
	_pos += 1
	_depth += 1
	if _depth > MAX_DEPTH:
		return _fail_null("嵌套超过 %d 层" % MAX_DEPTH)
	var out: Array = []
	_skip_ws()
	if _peek() == "]":
		_pos += 1
		_depth -= 1
		return out
	while true:
		_skip_ws()
		var value: Variant = _parse_value()
		if not _error.is_empty():
			return null
		out.append(value)
		if out.size() > MAX_ARRAY_ITEMS:
			return _fail_null("数组元素超过 %d" % MAX_ARRAY_ITEMS)
		_skip_ws()
		var ch: String = _peek()
		if ch == ",":
			_pos += 1
			continue
		if ch == "]":
			_pos += 1
			_depth -= 1
			return out
		return _fail_null("数组缺少逗号或右方括号（位置 %d）" % _pos)
	return null


func _parse_string() -> Variant:
	_pos += 1
	var out: String = ""
	var seg_start: int = _pos
	while _pos < _len:
		var ch: String = _text[_pos]
		if ch == "\"":
			out += _text.substr(seg_start, _pos - seg_start)
			_pos += 1
			if out.length() > MAX_STRING_CHARS:
				return _fail_null("字符串超过 %d 字符" % MAX_STRING_CHARS)
			return out
		if ch == "\\":
			out += _text.substr(seg_start, _pos - seg_start)
			_pos += 1
			if _pos >= _len:
				return _fail_null("转义未完成")
			var esc: String = _text[_pos]
			_pos += 1
			match esc:
				"\"":
					out += "\""
				"\\":
					out += "\\"
				"/":
					out += "/"
				"b":
					out += char(8)
				"f":
					out += char(12)
				"n":
					out += "\n"
				"r":
					out += "\r"
				"t":
					out += "\t"
				"u":
					var code: int = _read_hex4()
					if code < 0:
						return null
					if code >= 0xD800 and code <= 0xDBFF:
						if _pos + 1 >= _len or _text[_pos] != "\\" or _text[_pos + 1] != "u":
							return _fail_null("高位代理项缺少配对")
						_pos += 2
						var low: int = _read_hex4()
						if low < 0xDC00 or low > 0xDFFF:
							return _fail_null("代理项配对非法")
						code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
					elif code >= 0xDC00 and code <= 0xDFFF:
						return _fail_null("孤立的低位代理项")
					out += char(code)
				_:
					return _fail_null("未知转义：\\%s" % esc)
			if out.length() > MAX_STRING_CHARS:
				return _fail_null("字符串超过 %d 字符" % MAX_STRING_CHARS)
			seg_start = _pos
			continue
		if ch.unicode_at(0) < 0x20:
			return _fail_null("字符串含未转义控制字符（位置 %d）" % _pos)
		_pos += 1
	return _fail_null("字符串未闭合")


func _read_hex4() -> int:
	if _pos + 4 > _len:
		_fail_null("\\u 转义不完整")
		return -1
	var value: int = 0
	for i: int in 4:
		var ch: String = _text[_pos + i]
		var digit: int = -1
		if ch >= "0" and ch <= "9":
			digit = ch.unicode_at(0) - 48
		elif ch >= "a" and ch <= "f":
			digit = ch.unicode_at(0) - 87
		elif ch >= "A" and ch <= "F":
			digit = ch.unicode_at(0) - 55
		if digit < 0:
			_fail_null("\\u 转义含非十六进制字符")
			return -1
		value = (value << 4) | digit
	_pos += 4
	return value


func _parse_number() -> Variant:
	var start: int = _pos
	if _peek() == "-":
		_pos += 1
	if _pos >= _len:
		return _fail_null("数字不完整")
	var ch: String = _text[_pos]
	if ch == "0":
		_pos += 1
		if _pos < _len and _is_digit(_text[_pos]):
			return _fail_null("数字不允许前导零（位置 %d）" % start)
	elif _is_digit(ch):
		while _pos < _len and _is_digit(_text[_pos]):
			_pos += 1
	else:
		return _fail_null("数字格式错误（位置 %d）" % start)
	var is_int: bool = true
	if _pos < _len and _text[_pos] == ".":
		is_int = false
		_pos += 1
		if _pos >= _len or not _is_digit(_text[_pos]):
			return _fail_null("小数缺少尾数")
		while _pos < _len and _is_digit(_text[_pos]):
			_pos += 1
	if _pos < _len and (_text[_pos] == "e" or _text[_pos] == "E"):
		is_int = false
		_pos += 1
		if _pos < _len and (_text[_pos] == "+" or _text[_pos] == "-"):
			_pos += 1
		if _pos >= _len or not _is_digit(_text[_pos]):
			return _fail_null("指数缺少数字")
		while _pos < _len and _is_digit(_text[_pos]):
			_pos += 1
	var raw: String = _text.substr(start, _pos - start)
	if is_int:
		if raw.length() > 19:
			return _fail_null("整数超出 64 位范围：%s" % raw)
		return int(raw)
	var f: float = float(raw)
	if is_nan(f) or is_inf(f):
		return _fail_null("数字不是有限值：%s" % raw)
	return f


func _parse_literal(token: String, value: Variant) -> Variant:
	if _text.substr(_pos, token.length()) != token:
		return _fail_null("非法字面量（位置 %d）" % _pos)
	_pos += token.length()
	return value


func _skip_ws() -> void:
	while _pos < _len:
		var ch: String = _text[_pos]
		if ch == " " or ch == "\t" or ch == "\n" or ch == "\r":
			_pos += 1
			continue
		return


func _peek() -> String:
	if _pos < 0 or _pos >= _len:
		return ""
	return _text[_pos]


func _is_digit(ch: String) -> bool:
	return ch >= "0" and ch <= "9"


func _fail_null(message: String) -> Variant:
	if _error.is_empty():
		_error = message
	return null
