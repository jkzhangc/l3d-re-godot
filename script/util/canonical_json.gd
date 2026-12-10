extends RefCounted

## 规范 JSON 编码（跨模块唯一实现）
## ── 架构定位 ──
## 系统：通用 ｜ 层：纯函数工具（RefCounted，无状态）
## 职责：把 Variant 编成键有序、无多余空白、数值归一的文本，用于哈希比对。
## 依赖：无。
## 约束：目录哈希、清单哈希、模组指纹必须共用本实现；各自 JSON.stringify 会因
##       键序与 Godot 的 int/float 往返差异得到不同哈希。
## 调用方：const CANONICAL_JSON = preload("res://script/util/canonical_json.gd")

## 编码任意 Variant。字典按键名字典序，数组保序。
static func encode(value: Variant) -> String:
	match typeof(value):
		TYPE_NIL:
			return "null"
		TYPE_BOOL:
			return "true" if bool(value) else "false"
		TYPE_INT:
			return str(int(value))
		TYPE_FLOAT:
			var f: float = float(value)
			if is_equal_approx(f, roundf(f)) and absf(f) < 1e15:
				return str(int(roundf(f)))
			return String.num(f, 6)
		TYPE_STRING, TYPE_STRING_NAME:
			return JSON.stringify(str(value))
		TYPE_ARRAY, TYPE_PACKED_VECTOR2_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_STRING_ARRAY:
			var parts: Array[String] = []
			for item: Variant in value:
				parts.append(encode(item))
			return "[" + ",".join(parts) + "]"
		TYPE_DICTIONARY:
			var keys: Array = (value as Dictionary).keys()
			keys.sort_custom(func(a: Variant, b: Variant) -> bool: return str(a) < str(b))
			var parts2: Array[String] = []
			for k: Variant in keys:
				parts2.append("%s:%s" % [str(k), encode((value as Dictionary)[k])])
			return "{" + ",".join(parts2) + "}"
		TYPE_VECTOR2:
			var v2: Vector2 = value
			return "v2(%.4f,%.4f)" % [snappedf(v2.x, 0.0001), snappedf(v2.y, 0.0001)]
		TYPE_VECTOR2I:
			var v2i: Vector2i = value
			return "v2i(%d,%d)" % [v2i.x, v2i.y]
		_:
			return str(value)


## 规范编码后的 SHA-256（小写十六进制，64 字符）。
static func hash_of(value: Variant) -> String:
	return encode(value).sha256_text()


## 去掉指定键后再哈希，用于“哈希字段不能参与自身计算”的文档。
static func hash_without(doc: Dictionary, key: String) -> String:
	var copy: Dictionary = doc.duplicate(true)
	copy.erase(key)
	return hash_of(copy)
