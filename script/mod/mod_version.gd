extends RefCounted

## 模组版本解析与依赖约束
## ── 架构定位 ──
## 系统：模组加载 ｜ 层：纯函数工具（RefCounted，无状态）
## 职责：解析 MAJOR.MINOR.PATCH、比较大小、判断依赖约束是否满足。
## 依赖：无。
## 约束：
##   - 不接受预发布/构建元数据后缀，也不做范围并集优化；解析失败即不满足。
##   - 约束 token 上限 8，避免恶意的超长表达式；空约束视为不满足（清单已要求必填）。
##   - 裸版本 `1.2.3` 语义是「最低版本」而非精确匹配，与依赖提示「需要 ≥x.y.z」一致。
## 调用方：
##   const MOD_VERSION = preload("res://script/mod/mod_version.gd")
##   MOD_VERSION.satisfies("1.4.2", ">=1.0.0 <2.0.0")  # -> {ok:true, reason:""}

const MAX_TEXT := 64
const MAX_CONSTRAINT_TOKENS := 8

static var _re: RegEx = null


static func _version_re() -> RegEx:
	if _re == null:
		_re = RegEx.new()
		_re.compile("^[0-9]{1,4}\\.[0-9]{1,4}\\.[0-9]{1,4}$")
	return _re


## 解析版本号。成功返回 {ok, parts:[int,int,int], text}。
static func parse(text: String) -> Dictionary:
	var t: String = text.strip_edges()
	if t.is_empty():
		return {"ok": false, "reason": "版本为空"}
	if t.length() > MAX_TEXT:
		return {"ok": false, "reason": "版本过长"}
	if _version_re().search(t) == null:
		return {"ok": false, "reason": "版本必须为 MAJOR.MINOR.PATCH：%s" % t}
	var parts: Array[int] = []
	for piece: String in t.split("."):
		parts.append(int(piece))
	return {"ok": true, "parts": parts, "text": t}


## 比较两个已解析版本；a<b 返回 -1，相等 0，a>b 返回 1。
static func compare_parts(a: Array, b: Array) -> int:
	for i: int in 3:
		var left: int = int(a[i])
		var right: int = int(b[i])
		if left < right:
			return -1
		if left > right:
			return 1
	return 0


static func compare(a: String, b: String) -> int:
	var pa: Dictionary = parse(a)
	var pb: Dictionary = parse(b)
	if not bool(pa.get("ok", false)) or not bool(pb.get("ok", false)):
		return 0
	return compare_parts(pa["parts"], pb["parts"])


## 判断 version 是否满足 constraint。
## 成功返回 {ok:true}；不满足或语法错误返回 {ok:false, reason:"..."}。
static func satisfies(version: String, constraint: String) -> Dictionary:
	var parsed: Dictionary = parse(version)
	if not bool(parsed.get("ok", false)):
		return {"ok": false, "reason": "当前版本无法解析：%s" % str(parsed.get("reason", ""))}
	if constraint.strip_edges().is_empty():
		return {"ok": false, "reason": "依赖未声明版本约束"}
	var tokens: Array[String] = []
	for piece: String in constraint.replace(",", " ").split(" ", false):
		var token: String = piece.strip_edges()
		if not token.is_empty():
			tokens.append(token)
	if tokens.is_empty():
		return {"ok": false, "reason": "依赖未声明版本约束"}
	if tokens.size() > MAX_CONSTRAINT_TOKENS:
		return {"ok": false, "reason": "版本约束项过多"}

	for token: String in tokens:
		var verdict: Dictionary = _check_token(parsed["parts"], token)
		if not bool(verdict.get("ok", false)):
			return {
				"ok": false,
				"reason": "需要 %s，当前 %s（%s）" % [constraint, version, str(verdict.get("reason", ""))],
			}
	return {"ok": true, "reason": ""}


static func _check_token(current: Array, token: String) -> Dictionary:
	var op: String = ""
	var rest: String = token
	for candidate: String in [">=", "<=", "==", ">", "<", "=", "^", "~"]:
		if token.begins_with(candidate):
			op = candidate
			rest = token.substr(candidate.length())
			break
	var target: Dictionary = parse(rest)
	if not bool(target.get("ok", false)):
		return {"ok": false, "reason": "约束写法非法：%s" % token}
	var want: Array = target["parts"]
	var cmp: int = compare_parts(current, want)
	match op:
		">=":
			return {"ok": cmp >= 0}
		"<=":
			return {"ok": cmp <= 0}
		">":
			return {"ok": cmp > 0}
		"<":
			return {"ok": cmp < 0}
		"=", "==":
			return {"ok": cmp == 0}
		"^":
			var upper_caret: Array = [int(want[0]) + 1, 0, 0]
			return {"ok": cmp >= 0 and compare_parts(current, upper_caret) < 0}
		"~":
			var upper_tilde: Array = [int(want[0]), int(want[1]) + 1, 0]
			return {"ok": cmp >= 0 and compare_parts(current, upper_tilde) < 0}
		_:
			# 裸版本视为最低版本
			return {"ok": cmp >= 0}


## 排序用：解析失败排到最后，保证顺序确定。
static func sort_key(text: String) -> String:
	var parsed: Dictionary = parse(text)
	if not bool(parsed.get("ok", false)):
		return "9999.9999.9999"
	var parts: Array = parsed["parts"]
	return "%04d.%04d.%04d" % [int(parts[0]), int(parts[1]), int(parts[2])]
