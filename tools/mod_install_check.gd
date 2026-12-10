extends SceneTree

## M1 安装事务 / 依赖解析 / 冻结注册表 / 指纹 验收
## 只创建与删除 user:// 下的临时目录，不触碰工程资源、玩家存档或项目配置。
## 运行：Godot --headless --path <项目> --script res://tools/mod_install_check.gd
##
## 覆盖：不可变版本目录、幂等复用、同版本异内容拒绝、失败不留残留、
##      安装后核验/篡改检测、pending/active 指针、状态损坏降级、
##      依赖顺序与级联禁用、可选依赖、版本/game_version、依赖环与 load_after 环、
##      确定性排序、注册表事务与冻结、顺序敏感指纹、未引用版本回收。

const MOD_STORE = preload("res://script/mod/mod_store.gd")
const MOD_RESOLVER = preload("res://script/mod/mod_resolver.gd")
const MOD_REGISTRY = preload("res://script/mod/mod_registry.gd")
const MOD_FINGERPRINT = preload("res://script/mod/mod_fingerprint.gd")
const MOD_SERVICE = preload("res://script/mod/mod_service.gd")
const MOD_PACKAGE = preload("res://script/mod/mod_package.gd")
const CANONICAL_JSON = preload("res://script/util/canonical_json.gd")

const SIGNATURE_PNG := [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
const BASE_GAME_VERSION := "0.47.0"

var _checks: int = 0
var _fails: int = 0
var _root: String = ""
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
	_root = "user://mod_install_test_%d" % Time.get_ticks_usec()
	_rmrf(_root)
	DirAccess.make_dir_recursive_absolute(_global(_root))

	_test_install()
	_test_state()
	_test_resolver()
	_test_registry()
	_test_fingerprint()
	_test_service()
	_test_gc()
	_finish()


# ── 安装事务 ──────────────────────────────────────────────────────────────

func _test_install() -> void:
	var store: RefCounted = MOD_STORE.new(_root)

	var missing: Dictionary = store.install_package(_root.path_join("nope.zip"))
	_check(not bool(missing["ok"]), "包不存在时安装失败")

	var zip_a: String = _write_zip("a", "test.dep_a", "1.0.0", "alpha")
	var first: Dictionary = store.install_package(zip_a)
	_check(bool(first["ok"]), "合法包安装成功")
	var dir: String = str(first["dir"])
	_check(dir.begins_with(_root.path_join("installed/test.dep_a")), "安装目录位于 installed/<id>/")
	_check(dir.get_file() == "1.0.0-%s" % str(first["sha256"]), "目录名为 <version>-<sha256>")
	_check(FileAccess.file_exists(dir.path_join("mod.json")), "安装目录含 mod.json")
	_check(FileAccess.file_exists(dir.path_join("maps/test.l3dmap")), "安装目录含地图载荷")
	_check(FileAccess.file_exists(dir.path_join("preview.png")), "安装目录含预览图")

	var again: Dictionary = store.install_package(zip_a)
	_check(bool(again["ok"]) and bool(again["reused"]), "同包重复安装幂等复用")

	var zip_a2: String = _write_zip("a2", "test.dep_a", "1.0.0", "alpha-changed")
	var conflict: Dictionary = store.install_package(zip_a2)
	_check(not bool(conflict["ok"]), "同版本不同内容被拒绝，不覆盖不可变目录")
	var conflict_reason: String = str((conflict["errors"] as Array)[0]) if not (conflict["errors"] as Array).is_empty() else ""
	_check(conflict_reason.contains("哈希不同"), "拒绝原因说明版本哈希冲突")

	var scanned: Array = store.scan_installed()
	_check(scanned.size() == 1 and bool((scanned[0] as Dictionary)["ok"]), "扫描结果只含一个已核验版本")

	var verified: Dictionary = store.verify_installed(dir)
	_check(bool(verified["ok"]), "未改动目录重新核验通过")

	var payload_path: String = dir.path_join("maps/test.l3dmap")
	var original: String = FileAccess.get_file_as_string(payload_path)
	_write_text(payload_path, original + "\n# tampered")
	_check(not bool(store.verify_installed(dir)["ok"]), "文件被篡改后核验失败")
	_write_text(payload_path, original)
	_check(bool(store.verify_installed(dir)["ok"]), "恢复内容后核验重新通过")

	_write_text(dir.path_join("extra.txt"), "x")
	_check(not bool(store.verify_installed(dir)["ok"]), "未声明文件导致核验失败")
	DirAccess.remove_absolute(_global(dir.path_join("extra.txt")))

	var bad: String = _write_zip("bad", "test.bad_size", "1.0.0", "bad", {"size_mismatch": true})
	var bad_result: Dictionary = store.install_package(bad)
	_check(not bool(bad_result["ok"]), "声明大小不符的包安装失败")
	_check(not DirAccess.dir_exists_absolute(_global(_root.path_join("installed/test.bad_size"))), "失败不产生安装目录")
	_check(_list_dirs(_root.path_join("staging")).is_empty(), "失败不留暂存残留")


# ── 状态指针 ──────────────────────────────────────────────────────────────

func _test_state() -> void:
	var store: RefCounted = MOD_STORE.new(_root)
	var loaded: Dictionary = store.load_state()
	_check(not bool(loaded["corrupted"]), "无状态文件时视为空状态且未损坏")
	_check((loaded["state"]["active"] as Dictionary)["mods"].is_empty(), "初始 active 为空")

	var scanned: Array = store.scan_installed()
	var entry: Dictionary = scanned[0]
	var mod: Dictionary = {"id": entry["id"], "version": entry["version"], "sha256": entry["sha256"]}
	var bad_pending: Dictionary = store.set_pending([], [{"id": "test.ghost", "version": "1.0.0", "sha256": "0".repeat(64)}])
	_check(not bool(bad_pending["ok"]), "引用未安装版本时拒绝写入 pending")

	var pending: Dictionary = store.set_pending(["test.dep_a"], [mod])
	_check(bool(pending["ok"]), "已安装版本写入 pending 成功")
	_check(pending["order"] == ["test.dep_a"], "pending 顺序按用户偏好规范化")

	var reread: Dictionary = store.load_state()
	_check(not bool(reread["corrupted"]), "写入后状态可重新读取")
	_check((reread["state"]["pending"] as Dictionary)["order"] == ["test.dep_a"], "pending 顺序持久化")
	_check((reread["state"]["active"] as Dictionary)["mods"].is_empty(), "写入 pending 不改 active")

	var resolved: Dictionary = store.resolve_pending_entries()
	_check(bool(resolved["ok"]) and (resolved["entries"] as Array).size() == 1, "pending 可解析到具体安装条目")

	_check(store.promote_pending_to_active(), "重启成功后可将 pending 提升为 active")
	var promoted: Dictionary = store.load_state()
	_check((promoted["state"]["active"] as Dictionary)["order"] == ["test.dep_a"], "active 已记录该模组")

	var newer: String = _write_zip("a11", "test.dep_a", "1.1.0", "alpha-110")
	var newer_result: Dictionary = store.install_package(newer)
	_check(bool(newer_result["ok"]), "不同版本可作为新不可变目录安装")
	var after_install: Dictionary = store.load_state()
	_check((after_install["state"]["active"] as Dictionary)["mods"].size() == 1, "安装新版本不改当前 active")

	# 损坏状态：不能静默当“无模组”。
	var state_file: String = store.state_path()
	var good_text: String = FileAccess.get_file_as_string(state_file)
	_write_text(state_file, "{ this is not json")
	var broken: Dictionary = store.load_state()
	_check(bool(broken["corrupted"]), "状态文件损坏时标记 corrupted")
	_check((broken["state"]["active"] as Dictionary)["mods"].is_empty(), "损坏时不返回伪造的 active")
	var blocked: Dictionary = store.set_pending([], [mod])
	_check(not bool(blocked["ok"]), "状态损坏时拒绝覆盖写入")
	_write_text(state_file, good_text)


# ── 依赖解析 ──────────────────────────────────────────────────────────────

func _test_resolver() -> void:
	var resolver: RefCounted = MOD_RESOLVER.new()
	var opts: Dictionary = {"base_game_version": BASE_GAME_VERSION}

	var entries: Array = [
		_entry("test.dep_a", "1.0.0", [{"id": "test.dep_b", "version": ">=1.0.0"}], []),
		_entry("test.dep_b", "1.0.0", [], []),
	]
	var order: Dictionary = resolver.resolve(entries, opts)
	_check(bool(order["ok"]), "依赖解析成功")
	_check(order["order"] == ["test.dep_b", "test.dep_a"], "必需依赖排在依赖者之前")
	_check((order["disabled"] as Array).is_empty(), "满足条件时无禁用项")

	var reversed_entries: Array = [entries[1], entries[0]]
	var order2: Dictionary = resolver.resolve(reversed_entries, opts)
	_check(order2["order"] == order["order"], "输入顺序不影响最终有效顺序")

	var missing_dep: Dictionary = resolver.resolve([_entry("test.orphan", "1.0.0", [{"id": "test.absent", "version": ">=1.0.0"}], [])], opts)
	_check((missing_dep["disabled"] as Array).size() == 1, "缺少必需依赖时模组不可用")
	_check(str((missing_dep["disabled"][0] as Dictionary)["kind"]) == "missing_dependency", "缺失依赖分类正确")

	var optional_dep: Dictionary = resolver.resolve([_entry("test.optional", "1.0.0", [{"id": "test.absent", "version": ">=1.0.0", "optional": true}], [])], opts)
	_check((optional_dep["disabled"] as Array).is_empty(), "可选依赖未安装时不影响加载")

	var version_bad: Dictionary = resolver.resolve([
		_entry("test.dep_a", "1.0.0", [{"id": "test.dep_b", "version": ">=2.0.0"}], []),
		_entry("test.dep_b", "1.0.0", [], []),
	], opts)
	_check((version_bad["disabled"] as Array).size() == 1, "依赖版本不符时模组不可用")
	_check(str((version_bad["disabled"][0] as Dictionary)["kind"]) == "version_mismatch", "版本不符分类正确")

	var game_bad: Dictionary = resolver.resolve([_entry("test.new_game", "1.0.0", [], [], ">=9.0.0")], opts)
	_check((game_bad["disabled"] as Array).size() == 1, "game_version 不满足时不可用")
	_check(str((game_bad["disabled"][0] as Dictionary)["kind"]) == "game_version", "game_version 分类正确")

	var cascade: Dictionary = resolver.resolve([
		_entry("test.dep_a", "1.0.0", [{"id": "test.dep_b", "version": ">=1.0.0"}], []),
		_entry("test.dep_b", "1.0.0", [{"id": "test.absent", "version": ">=1.0.0"}], []),
	], opts)
	_check((cascade["disabled"] as Array).size() == 2, "上游不可用时必需依赖者级联禁用")
	var cascade_reasons: Array = []
	for item: Variant in cascade["disabled"]:
		cascade_reasons.append(str((item as Dictionary)["kind"]))
	_check(cascade_reasons.has("dependency_disabled"), "级联禁用原因可区分")

	var cycle: Dictionary = resolver.resolve([
		_entry("test.cycle_a", "1.0.0", [{"id": "test.cycle_b", "version": ">=1.0.0"}], []),
		_entry("test.cycle_b", "1.0.0", [{"id": "test.cycle_a", "version": ">=1.0.0"}], []),
	], opts)
	_check((cycle["disabled"] as Array).size() == 2, "依赖环内全部不可用")
	var cycle_reason: String = str((cycle["disabled"][0] as Dictionary)["reason"])
	_check(cycle_reason.contains("环"), "依赖环原因包含环路径说明")

	var after_cycle: Dictionary = resolver.resolve([
		_entry("test.after_a", "1.0.0", [], ["test.after_b"]),
		_entry("test.after_b", "1.0.0", [], ["test.after_a"]),
	], opts)
	_check((after_cycle["disabled"] as Array).size() == 2, "load_after 成环被拒绝")

	var user_order: Dictionary = resolver.resolve([
		_entry("test.zeta", "1.0.0", [], []),
		_entry("test.alpha", "1.0.0", [], []),
	], {"base_game_version": BASE_GAME_VERSION, "user_order": ["test.zeta", "test.alpha"]})
	_check(user_order["order"] == ["test.zeta", "test.alpha"], "同级按用户顺序排列")

	var default_order: Dictionary = resolver.resolve([
		_entry("test.zeta", "1.0.0", [], []),
		_entry("test.alpha", "1.0.0", [], []),
	], opts)
	_check(default_order["order"] == ["test.alpha", "test.zeta"], "无用户偏好时按 id 字节序")

	var duplicate: Dictionary = resolver.resolve([
		_entry("test.dep_a", "1.0.0", [], []),
		_entry("test.dep_a", "1.1.0", [], []),
	], opts)
	_check(not bool(duplicate["ok"]), "同一 id 多版本未选定时报错")

	var after_missing: Dictionary = resolver.resolve([_entry("test.after_x", "1.0.0", [], ["test.absent"])], opts)
	_check(bool(after_missing["ok"]) and (after_missing["warnings"] as Array).size() == 1, "load_after 指向未安装项只记警告")


func _entry(id: String, version: String, deps: Array, load_after: Array, game_version: String = ">=0.47.0 <1.0.0") -> Dictionary:
	return {
		"id": id,
		"version": version,
		"manifest": {
			"id": id,
			"version": version,
			"game_version": game_version,
			"dependencies": deps,
			"load_after": load_after,
		},
	}


# ── 冻结注册表 ────────────────────────────────────────────────────────────

func _test_registry() -> void:
	var reg: RefCounted = MOD_REGISTRY.new()
	_check(not bool(reg.register("campaign", "test.mod:main", {})), "事务外注册被拒绝")

	_check(bool(reg.begin_mod("test.mod")), "可开启模组事务")
	_check(not bool(reg.register("campaign", "other.mod:main", {})), "命名空间不符的内容 ID 被拒绝")
	_check(bool(reg.register("campaign", "test.mod:main", {"name": "主线"})), "命名空间内注册成功")
	_check(not bool(reg.register("campaign", "test.mod:main", {"name": "重复"})), "同一 ID 重复注册被拒绝")
	_check(bool(reg.register("map", "test.mod:map_a", {"size": [8, 8]})), "不同类型可注册同本地名")
	reg.abort_mod("测试回滚")
	_check(not bool(reg.has("campaign", "test.mod:main")), "abort 撤销本事务条目")
	_check(str((reg.mod_status() as Dictionary).get("test.mod", "")).begins_with("failed"), "abort 记录该模组失败状态")

	_check(bool(reg.begin_mod("test.mod")), "可重新开启事务")
	_check(bool(reg.register("campaign", "test.mod:main", {"name": "主线"})), "回滚后可重新注册")
	_check(bool(reg.register("map", "test.mod:map_a", {"size": [8, 8]})), "回滚后可重新注册另一类型")
	_check(bool(reg.commit_mod()), "事务提交成功")
	_check(bool(reg.begin_mod("test.second")), "第二个模组事务可开启")
	_check(not bool(reg.register("campaign", "test.mod:main", {"name": "抢占"})), "跨模组同 ID 冲突被拒绝")
	reg.abort_mod()

	_check(not reg.is_frozen(), "提交后仍未冻结")
	_check(bool(reg.freeze()), "注册表可冻结")
	_check(reg.is_frozen(), "冻结后 is_frozen 为真")
	_check(not bool(reg.register("campaign", "test.mod:late", {})), "冻结后注册被拒绝")
	_check(not bool(reg.begin_mod("test.late")), "冻结后不能开启事务")
	_check(str(reg.state_name()) == "READY", "冻结后状态为 READY")

	var hash_one: String = str(reg.registry_hash())
	var hash_two: String = str(reg.registry_hash())
	_check(hash_one.length() == 64 and hash_one == hash_two, "注册表哈希稳定且为 64 位")

	var reg2: RefCounted = MOD_REGISTRY.new()
	reg2.begin_mod("test.mod")
	reg2.register("map", "test.mod:map_a", {"size": [8, 8]})
	reg2.register("campaign", "test.mod:main", {"name": "主线"})
	reg2.commit_mod()
	reg2.freeze()
	_check(str(reg2.registry_hash()) == hash_one, "注册顺序不影响注册表哈希")

	var dirty: RefCounted = MOD_REGISTRY.new()
	dirty.begin_mod("test.dirty")
	dirty.register("campaign", "test.dirty:main", {})
	_check(not bool(dirty.freeze()), "存在未提交事务时不能冻结")
	dirty.enter_safe_mode("预检失败")
	_check(str(dirty.state_name()) == "SAFE_MODE", "可显式进入 SAFE_MODE")
	_check(dirty.total_entries() == 0, "SAFE_MODE 清空模组内容")


# ── 指纹 ──────────────────────────────────────────────────────────────────

func _test_fingerprint() -> void:
	var overrides: String = MOD_FINGERPRINT.empty_overrides_hash()
	var base: Dictionary = {
		"base_content_version": "0.47.0",
		"mod_api_version": "1",
		"manifest_schema_version": "1",
		"map_schema_version": "1",
		"save_schema_version": "3",
		"tile_catalog": {
			"catalog_id": "base:campaign_union",
			"catalog_version": "1",
			"catalog_hash": "a".repeat(64),
		},
		"local_overrides_hash": overrides,
		"effective_registry_hash": "b".repeat(64),
		"effective_mods_in_final_load_order": [
			{"id": "test.dep_b", "version": "1.0.0", "runtime_files_hash": "c".repeat(64)},
			{"id": "test.dep_a", "version": "1.0.0", "runtime_files_hash": "d".repeat(64)},
		],
	}
	var one: Dictionary = MOD_FINGERPRINT.compute(base)
	_check(bool(one["ok"]) and str(one["fingerprint"]).length() == 64, "完整字段可计算 64 位指纹")
	_check(str(one["short"]).length() == 8, "短指纹只用于展示（8 位）")

	var reordered: Dictionary = base.duplicate(true)
	var mods: Array = (reordered["effective_mods_in_final_load_order"] as Array).duplicate(true)
	mods.reverse()
	reordered["effective_mods_in_final_load_order"] = mods
	var two: Dictionary = MOD_FINGERPRINT.compute(reordered)
	_check(str(two["fingerprint"]) != str(one["fingerprint"]), "模组顺序不同产生不同指纹")

	var changed: Dictionary = base.duplicate(true)
	changed["effective_mods_in_final_load_order"] = [
		{"id": "test.dep_b", "version": "1.0.0", "runtime_files_hash": "c".repeat(64)},
		{"id": "test.dep_a", "version": "1.0.0", "runtime_files_hash": "e".repeat(64)},
	]
	var three: Dictionary = MOD_FINGERPRINT.compute(changed)
	_check(str(three["fingerprint"]) != str(one["fingerprint"]), "运行时文件哈希不同产生不同指纹")

	var missing: Dictionary = base.duplicate(true)
	missing.erase("tile_catalog")
	_check(not bool(MOD_FINGERPRINT.compute(missing)["ok"]), "缺字段时拒绝计算指纹")

	var bad_hash: Dictionary = base.duplicate(true)
	bad_hash["local_overrides_hash"] = "not-a-hash"
	_check(not bool(MOD_FINGERPRINT.compute(bad_hash)["ok"]), "非 64 位十六进制哈希被拒绝")

	var files_a: String = MOD_FINGERPRINT.runtime_files_hash({"maps/a.l3dmap": "1".repeat(64), "mod.json": "2".repeat(64)})
	var files_b: String = MOD_FINGERPRINT.runtime_files_hash({"mod.json": "2".repeat(64), "maps/a.l3dmap": "1".repeat(64)})
	_check(files_a == files_b, "运行时文件哈希只对路径排序、对键序不敏感")

	var stable: Dictionary = MOD_FINGERPRINT.compute(base)
	_check(str(stable["fingerprint"]) == str(one["fingerprint"]), "相同输入跨调用得到同一指纹")


# ── 启动冻结门面 ──────────────────────────────────────────────────────────

func _test_service() -> void:
	var svc_root: String = _root.path_join("svc")
	var store: RefCounted = MOD_STORE.new(svc_root)
	var zip_b: String = _write_zip("svc_b", "test.svc_b", "1.0.0", "b")
	var zip_a: String = _write_zip("svc_a", "test.svc_a", "1.0.0", "a", {
		"dependencies": [{"id": "test.svc_b", "version": ">=1.0.0"}],
	})
	var zip_c: String = _write_zip("svc_c", "test.svc_c", "1.0.0", "c", {
		"dependencies": [{"id": "test.svc_missing", "version": ">=1.0.0"}],
	})
	var installed: Array = []
	for zip_path: String in [zip_a, zip_b, zip_c]:
		var result: Dictionary = store.install_package(zip_path)
		_check(bool(result["ok"]), "服务夹具安装成功：%s" % zip_path.get_file())
		if bool(result["ok"]):
			installed.append({"id": result["id"], "version": result["version"], "sha256": result["sha256"]})
	_check(store.set_pending([], installed)["ok"], "服务夹具写入 pending")
	_check(store.promote_pending_to_active(), "服务夹具提升 active")

	var loader: Callable = func(entry: Dictionary, registry: RefCounted) -> Dictionary:
		var mod_id: String = str(entry["id"])
		if not bool(registry.register("campaign", mod_id + ":main", {"name": mod_id})):
			return {"ok": false, "errors": ["注册被拒绝"]}
		return {"ok": true, "errors": []}

	var ctx: Dictionary = _service_context(loader)
	var svc: RefCounted = MOD_SERVICE.new(svc_root)
	var ready: Dictionary = svc.initialize(ctx)
	_check(str(ready["state"]) == "READY", "预检通过后进入 READY")
	_check(ready["order"].size() == 2, "仅启用可解析模组（缺依赖者被禁用）")
	_check(ready["order"].has("test.svc_b") and ready["order"].has("test.svc_a"), "依赖双方均启用")
	_check(ready["order"].find("test.svc_b") < ready["order"].find("test.svc_a"), "冻结顺序把依赖排在前面")
	_check(str(ready["fingerprint"]).length() == 64, "READY 时给出完整指纹")
	_check(str(ready["short_fingerprint"]).length() == 8, "快照含展示用短指纹")
	_check(bool(ready["gameplay_modded"]), "启用模组即标记 gameplay_modded")
	_check(not bool(ready["multiplayer_allowed"]), "启用模组时禁止联机")
	_check(str(svc.multiplayer_gate_reason()).contains("尚未支持"), "联机门禁给出明确原因")
	var disabled_ids: Array = []
	for item: Variant in ready["disabled"]:
		disabled_ids.append(str((item as Dictionary)["id"]))
	_check(disabled_ids.has("test.svc_c"), "缺依赖模组被列入禁用清单")

	var again: Dictionary = svc.initialize(ctx)
	_check(again == ready, "重复初始化返回同一冻结快照")

	var svc2: RefCounted = MOD_SERVICE.new(svc_root)
	var ready2: Dictionary = svc2.initialize(ctx)
	_check(str(ready2["fingerprint"]) == str(ready["fingerprint"]), "相同安装与顺序得到同一指纹")

	var strict_loader: Callable = func(entry: Dictionary, registry: RefCounted) -> Dictionary:
		if str(entry["id"]) == "test.svc_a":
			return {"ok": false, "errors": ["故意失败的载荷"]}
		return loader.call(entry, registry)
	var svc3: RefCounted = MOD_SERVICE.new(svc_root)
	var partial: Dictionary = svc3.initialize(_service_context(strict_loader))
	_check(str(partial["state"]) == "READY", "单个模组内容失败不拖垮整次启动")
	_check(partial["order"] == ["test.svc_b"], "内容失败模组被移出有效顺序")
	var partial_kinds: Array = []
	for item2: Variant in partial["disabled"]:
		partial_kinds.append(str((item2 as Dictionary)["kind"]))
	_check(partial_kinds.has("content_load_failed"), "内容失败原因可区分")
	_check(str(partial["fingerprint"]) != str(ready["fingerprint"]), "有效集合变化会改变指纹")

	var bare_root: String = _root.path_join("bare")
	var svc4: RefCounted = MOD_SERVICE.new(bare_root)
	var bare: Dictionary = svc4.initialize(_service_context(loader))
	_check(str(bare["state"]) == "READY", "无已启用模组时进入 READY")
	_check(not bool(bare["gameplay_modded"]), "无模组时不计 gameplay_modded")
	_check(bool(bare["multiplayer_allowed"]), "无模组时联机门禁放行")

	var broken_root: String = _root.path_join("broken")
	DirAccess.make_dir_recursive_absolute(_global(broken_root))
	_write_text(broken_root.path_join("mods_state.json"), "not json at all")
	var svc5: RefCounted = MOD_SERVICE.new(broken_root)
	var safe: Dictionary = svc5.initialize(_service_context(loader))
	_check(str(safe["state"]) == "SAFE_MODE", "状态文件损坏时降级 SAFE_MODE")
	_check(not bool(safe["gameplay_modded"]), "SAFE_MODE 不污染原版记录")
	_check(bool(safe["multiplayer_allowed"]), "SAFE_MODE 允许原版联机")

	var svc6: RefCounted = MOD_SERVICE.new(bare_root)
	var failed: Dictionary = svc6.initialize({})
	_check(str(failed["state"]) == "FAILED", "程序侧上下文缺失进入 FAILED")


func _service_context(loader: Callable) -> Dictionary:
	return {
		"base_game_version": BASE_GAME_VERSION,
		"base_content_version": "0.47.0",
		"map_schema_version": "1",
		"save_schema_version": "3",
		"tile_catalog": {
			"catalog_id": "base:campaign_union",
			"catalog_version": "1",
			"catalog_hash": "a".repeat(64),
		},
		"content_loader": loader,
	}


# ── 回收 ──────────────────────────────────────────────────────────────────

func _test_gc() -> void:
	var store: RefCounted = MOD_STORE.new(_root)
	var dry: Dictionary = store.collect_garbage(true)
	_check(bool(dry["ok"]), "回收预演可执行")
	_check(not (dry["removed"] as Array).is_empty(), "预演报告未引用版本")
	_check(not _dir_for_version(store, "test.dep_a", "1.1.0").is_empty(), "预演不删除目录")

	var real: Dictionary = store.collect_garbage(false)
	_check(bool(real["ok"]), "实际回收成功")
	_check(_dir_for_version(store, "test.dep_a", "1.1.0").is_empty(), "未引用版本被删除")
	var remaining: Array = store.scan_installed()
	var kept_versions: Array = []
	for item: Variant in remaining:
		kept_versions.append(str((item as Dictionary)["version"]))
	_check(kept_versions.has("1.0.0"), "active 引用的版本被保留")
	_check(not kept_versions.has("1.1.0"), "未引用版本不再出现在扫描结果")


# ── 测试夹具 ──────────────────────────────────────────────────────────────

func _dir_for_version(store: RefCounted, mod_id: String, version: String) -> String:
	for item_value: Variant in store.scan_installed():
		var item: Dictionary = item_value
		if str(item["id"]) == mod_id and str(item["version"]) == version:
			return str(item["dir"])
	return ""


func _write_zip(key: String, mod_id: String, version: String, payload_text: String, options: Dictionary = {}) -> String:
	var payloads: Dictionary = {
		"maps/test.l3dmap": JSON.stringify({"format": "l3dmap", "note": payload_text}),
		"data/campaign.json": JSON.stringify({"id": "main", "label": payload_text}),
	}
	var preview: PackedByteArray = _png(64, 36)
	var files: Array = []
	var maps: Array = []
	var campaigns: Array = []
	var size_boost: int = 8 if bool(options.get("size_mismatch", false)) else 0
	var paths: Array = payloads.keys()
	paths.sort()
	for path_value: Variant in paths:
		var path: String = str(path_value)
		var bytes: PackedByteArray = (payloads[path_value] as String).to_utf8_buffer()
		files.append({"path": path, "size": bytes.size() + size_boost, "sha256": _sha256(bytes), "role": "runtime"})
		if path.begins_with("maps/"):
			maps.append(path)
		else:
			campaigns.append(path)
	files.append({"path": "preview.png", "size": preview.size(), "sha256": _sha256(preview), "role": "ui_preview"})

	var manifest: Dictionary = {
		"schema_version": 1,
		"mod_api_version": 1,
		"required_capabilities": ["map.v1", "campaign.v1"],
		"id": mod_id,
		"name": {"zh_Hans": "安装测试包 %s" % key},
		"version": version,
		"author": "fixture",
		"description": "自动化安装/依赖门禁夹具",
		"type": "campaign",
		"game_version": str(options.get("game_version", ">=0.47.0 <1.0.0")),
		"tags": ["test"],
		"dependencies": options.get("dependencies", []),
		"load_after": options.get("load_after", []),
		"content": {"campaigns": campaigns, "maps": maps},
		"files": files,
	}
	var entries: Array = [{"name": "mod.json", "data": JSON.stringify(manifest, "", false).to_utf8_buffer()}]
	for path_value2: Variant in paths:
		entries.append({"name": str(path_value2), "data": (payloads[path_value2] as String).to_utf8_buffer()})
	entries.append({"name": "preview.png", "data": preview})
	return _write_zip_file(entries)


func _write_zip_file(entries: Array) -> String:
	_zip_index += 1
	var path: String = _root.path_join("case_%02d.zip" % _zip_index)
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		_check(false, "无法写入测试包：%s" % path)
		return path
	file.store_buffer(_build_zip(entries))
	file.close()
	return path


func _build_zip(entries: Array) -> PackedByteArray:
	var out: PackedByteArray = PackedByteArray()
	var central: Array = []
	for entry_value: Variant in entries:
		var entry: Dictionary = entry_value
		var name: String = str(entry["name"])
		var data: PackedByteArray = entry["data"]
		var crc: int = MOD_PACKAGE.crc32_value(data)
		var size: int = int(entry.get("size_override", data.size()))
		var name_bytes: PackedByteArray = name.to_utf8_buffer()
		var offset: int = out.size()

		out.append_array(_u32b(0x04034b50))
		out.append_array(_u16b(20))
		out.append_array(_u16b(0x0800))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u32b(crc))
		out.append_array(_u32b(size))
		out.append_array(_u32b(size))
		out.append_array(_u16b(name_bytes.size()))
		out.append_array(_u16b(0))
		out.append_array(name_bytes)
		out.append_array(data)

		central.append({"name": name_bytes, "crc": crc, "size": size, "offset": offset})

	var cd_start: int = out.size()
	for item: Dictionary in central:
		var name_bytes2: PackedByteArray = item["name"]
		out.append_array(_u32b(0x02014b50))
		out.append_array(_u16b(20))
		out.append_array(_u16b(20))
		out.append_array(_u16b(0x0800))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u32b(int(item["crc"])))
		out.append_array(_u32b(int(item["size"])))
		out.append_array(_u32b(int(item["size"])))
		out.append_array(_u16b(name_bytes2.size()))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u16b(0))
		out.append_array(_u32b(0))
		out.append_array(_u32b(int(item["offset"])))
		out.append_array(name_bytes2)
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


func _sha256(bytes: PackedByteArray) -> String:
	var ctx: HashingContext = HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


func _u16b(value: int) -> PackedByteArray:
	return PackedByteArray([value & 0xFF, (value >> 8) & 0xFF])


## PNG 用大端，ZIP 用小端：两套写入器分开，避免再次混用。
func _u32be(value: int) -> PackedByteArray:
	return PackedByteArray([(value >> 24) & 0xFF, (value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF])


func _u32b(value: int) -> PackedByteArray:
	return PackedByteArray([value & 0xFF, (value >> 8) & 0xFF, (value >> 16) & 0xFF, (value >> 24) & 0xFF])


func _write_text(path: String, text: String) -> void:
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(text)
	file.close()


func _global(path: String) -> String:
	return ProjectSettings.globalize_path(path)


func _list_dirs(path: String) -> Array[String]:
	var out: Array[String] = []
	var dir: DirAccess = DirAccess.open(_global(path))
	if dir == null:
		return out
	dir.list_dir_begin()
	var name: String = dir.get_next()
	while not name.is_empty():
		if dir.current_is_dir() and not name.begins_with("."):
			out.append(name)
		name = dir.get_next()
	dir.list_dir_end()
	return out


func _rmrf(path: String) -> void:
	var dir: DirAccess = DirAccess.open(_global(path))
	if dir == null:
		return
	dir.list_dir_begin()
	var name: String = dir.get_next()
	while not name.is_empty():
		var full: String = path.path_join(name)
		if dir.current_is_dir():
			_rmrf(full)
		else:
			DirAccess.remove_absolute(_global(full))
		name = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(_global(path))


func _finish() -> void:
	_rmrf(_root)
	print("")
	print("mod-install-check: %d checks, %d failed" % [_checks, _fails])
	if _fails == 0:
		print("ALL PASS")
	quit(0 if _fails == 0 else 1)
