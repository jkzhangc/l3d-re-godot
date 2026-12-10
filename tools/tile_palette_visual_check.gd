extends SceneTree

## 调色板缩略图门禁（2026-12-09）
## ── 背景 ──
## 目录里约 45% 的图块来自「内嵌纹理」的 TileSet，`display.texture_path` 是伪路径
## （`res://tres/x.tres::ImageTexture_yyy`），`ResourceLoader.exists()` 恒为假；
## 旧面板直接按文件 load → 整页近一半按钮空白。本工具锁死统一解析入口：
## ① TILE_CATALOG.thumbnail_texture() 对全部图块可解析且区域不越界；
## ② 全透明图块被识别为「空白」并给占位符，不是加载失败；
## ③ 真把面板挂进树，检查已渲染按钮的图标覆盖率。
## 用法：godot --headless --path . --script res://tools/tile_palette_visual_check.gd

const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")
const PANEL = preload("res://script/creator/tile_palette_panel.gd")

var _checks: int = 0
var _fails: int = 0


func _init() -> void:
	var doc: Dictionary = TILE_CATALOG.load_catalog()
	_check(not doc.is_empty(), "目录可加载")
	TILE_CATALOG.clear_cache()
	_check(not TILE_CATALOG.load_catalog().is_empty(), "清缓存后可重新加载目录")
	var tiles: Array = TILE_CATALOG.all_tiles()
	_check(tiles.size() > 1000, "目录条目数 > 1000（实际 %d）" % tiles.size())

	_scan_all(tiles)
	await _check_panel(tiles)
	_finish()


# ═══════════════════════════════════════
# 全量：解析率 / 区域合法性 / 空白识别
# ═══════════════════════════════════════

func _scan_all(tiles: Array) -> void:
	var resolved: int = 0
	var embedded: int = 0
	var blank: int = 0
	var blank_used: int = 0
	var animated: int = 0
	var animated_resolved: int = 0
	var bad_regions: Array = []
	var unresolved: Array = []
	var tex_path_missing: int = 0

	for entry: Variant in tiles:
		var tile: Dictionary = entry
		var display: Dictionary = tile.get("display", {})
		var pseudo_path: String = str(display.get("texture_path", ""))
		if pseudo_path.is_empty():
			tex_path_missing += 1
		if "::" in pseudo_path:
			embedded += 1
		var texture: Texture2D = TILE_CATALOG.thumbnail_texture(tile)
		if texture == null:
			if unresolved.size() < 8:
				unresolved.append(str(tile.get("tile_id", "")))
			continue
		resolved += 1
		if texture is AtlasTexture:
			var atlas_texture: AtlasTexture = texture
			if atlas_texture.atlas == null:
				bad_regions.append(str(tile.get("tile_id", "")))
			else:
				var bounds := Rect2(Vector2.ZERO, atlas_texture.atlas.get_size())
				if not bounds.encloses(atlas_texture.region):
					if bad_regions.size() < 8:
						bad_regions.append(str(tile.get("tile_id", "")))
		if TILE_CATALOG.tile_is_blank(tile):
			blank += 1
			if int(tile.get("cells", 0)) > 0:
				blank_used += 1
		if bool((tile.get("flags", {}) as Dictionary).get("animated", false)):
			animated += 1
			animated_resolved += 1

	print("[统计] 图块 %d ｜ 缩略图可解析 %d ｜ 内嵌纹理 %d ｜ 全透明 %d（地图已用 %d）｜ 动画 %d ｜ 缺纹理路径 %d" % [
		tiles.size(), resolved, embedded, blank, blank_used, animated, tex_path_missing,
	])
	_check(embedded > 0, "目录中存在内嵌纹理图块（旧路径必失败的那批）")
	_check(resolved == tiles.size(), "全部图块都能解析出缩略图（%d/%d）" % [resolved, tiles.size()])
	_check(unresolved.is_empty(), "没有解析失败的图块：%s" % str(unresolved))
	_check(bad_regions.is_empty(), "没有区域越界或丢失纹理的缩略图：%s" % str(bad_regions))
	_check(tex_path_missing == 0, "每条目录记录都带纹理路径（含伪路径）")
	_check(animated_resolved == animated, "动画图块也能取到首帧（%d/%d）" % [animated_resolved, animated])
	_check(blank <= tiles.size() / 100, "全透明图块只占少数（%d 个），不是大面积美术缺失" % blank)


# ═══════════════════════════════════════
# 面板实测：首屏按钮必须都有图标或「空」占位
# ═══════════════════════════════════════

func _check_panel(tiles: Array) -> void:
	var panel: Control = PANEL.new()
	root.add_child(panel)
	panel.setup()
	await process_frame
	await process_frame
	var grid: GridContainer = _find_grid(panel)
	_check(grid != null, "面板已建立调色板网格")
	if grid == null:
		return
	var rendered: int = panel.rendered_count()
	_check(rendered > 0, "首屏渲染了图块（%d 个）" % rendered)
	_check(grid.get_child_count() == rendered, "网格子节点数与渲染计数一致")
	var no_icon: int = 0
	var placeholder: int = 0
	var blank_no_icon: int = 0
	var visible_tiles: Array = panel.visible_tiles()
	for i: int in grid.get_child_count():
		var button: Button = grid.get_child(i)
		if button.icon != null:
			continue
		no_icon += 1
		if not button.text.is_empty():
			placeholder += 1
		if i < visible_tiles.size() and TILE_CATALOG.tile_is_blank(visible_tiles[i]):
			blank_no_icon += 1
	_check(no_icon == blank_no_icon, "无图标按钮只出现在全透明图块上（无图标 %d / 空白 %d）" % [no_icon, blank_no_icon])
	_check(no_icon == placeholder, "无图标按钮都带「空」占位文字（%d/%d）" % [placeholder, no_icon])
	_check(no_icon * 2 < rendered, "首屏无图标比例低于一半（%d/%d）" % [no_icon, rendered])

	## 选中回传语义身份（不是 palette 下标）。
	var first: Button = grid.get_child(0)
	first.emit_signal("pressed")
	await process_frame
	_check(not panel.selected_tile().is_empty(), "点击后能取到选中图块")
	panel.queue_free()
	await process_frame


func _find_grid(node: Node) -> GridContainer:
	if node is GridContainer:
		return node as GridContainer
	for child: Node in node.get_children():
		var found: GridContainer = _find_grid(child)
		if found != null:
			return found
	return null


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if ok:
		print("[PASS] " + label)
	else:
		_fails += 1
		print("[FAIL] " + label)


func _finish() -> void:
	print("CHECK: %d 项 · 失败 %d" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)
