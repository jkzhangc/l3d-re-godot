extends RefCounted

## 创作工坊项目落盘工具。
## 正常保存采用临时文件替换，自动保存保留同名 .bak 供崩溃恢复。

static func _is_user_path(path: String) -> bool:
	return path.begins_with("user://") and not path.is_empty()


static func save_json(path: String, data: Dictionary, keep_backup: bool = false) -> Dictionary:
	if not _is_user_path(path):
		return {"ok": false, "path": path, "errors": ["只允许写入 user://"]}
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var encoded: String = JSON.stringify(data, "\t")
	var temp_path := "%s.tmp" % path
	var file := FileAccess.open(temp_path, FileAccess.WRITE)
	if file == null:
		return {"ok": false, "path": path, "errors": ["无法写入临时文件：%s" % temp_path]}
	file.store_string(encoded)
	file.close()
	if FileAccess.file_exists(path):
		var previous := FileAccess.get_file_as_bytes(path)
		if keep_backup:
			var backup := FileAccess.open("%s.bak" % path, FileAccess.WRITE)
			if backup != null:
				backup.store_buffer(previous)
				backup.close()
		else:
			DirAccess.remove_absolute("%s.bak" % path)
	var rename_err := DirAccess.rename_absolute(temp_path, path)
	if rename_err != OK:
		DirAccess.remove_absolute(temp_path)
		return {"ok": false, "path": path, "errors": ["替换项目文件失败：%s" % error_string(rename_err)]}
	return {"ok": true, "path": path, "backup": "%s.bak" % path if keep_backup else ""}


static func recovery_path(path: String) -> String:
	var backup := "%s.bak" % path
	if not FileAccess.file_exists(backup):
		return ""
	## 自动保存只在正式文件存在时生成 bak，正常保存会主动清理 bak。
	## 不比较秒级 mtime，避免 Windows/FAT 时间戳粒度导致连续保存误判。
	return backup


static func clear_recovery(path: String) -> void:
	DirAccess.remove_absolute("%s.bak" % path)
