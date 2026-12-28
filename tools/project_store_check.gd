extends SceneTree

const STORE = preload("res://script/creator/project_store.gd")

var failures := 0
var checks := 0

func _init() -> void:
	_run.call_deferred()


func _run() -> void:
	var root := "user://creator/project_store_check"
	DirAccess.make_dir_recursive_absolute(root)
	var path := root.path_join("sample.l3dmap")
	DirAccess.remove_absolute(path)
	DirAccess.remove_absolute("%s.bak" % path)
	_expect(STORE.save_json(path, {"version": 1, "value": "old"}, false).get("ok", false), "初次保存")
	_expect(STORE.save_json(path, {"version": 1, "value": "new"}, true).get("ok", false), "自动保存保留 bak")
	_expect(FileAccess.file_exists("%s.bak" % path), "bak 存在")
	_expect(STORE.recovery_path(path) == "%s.bak" % path, "识别较新的 bak")
	_expect(STORE.save_json(path, {"version": 1, "value": "final"}, false).get("ok", false), "正常保存")
	_expect(not FileAccess.file_exists("%s.bak" % path), "正常保存清理 bak")
	_expect(STORE.recovery_path(path).is_empty(), "无恢复文件")
	_expect(not STORE.save_json("res://forbidden.json", {}).get("ok", false), "拒绝 res:// 写入")
	print("PROJECT_STORE_RESULT checks=%d failures=%d" % [checks, failures])
	quit(1 if failures > 0 else 0)

func _expect(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		printerr("FAIL: %s" % label)
