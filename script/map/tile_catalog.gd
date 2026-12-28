extends RefCounted

## 全战役语义图块目录（只读访问层）
## ── 架构定位 ──
## 系统：创作工坊 / 地图 ｜ 层：数据访问（RefCounted，无节点）
## 联机：不涉及；目录哈希参与会话指纹比较（见方案 §3.11）
## 职责：加载 object/creator/campaign_tile_catalog.json，提供 tile_id / 别名 / 视觉组查询
##       与到 (TileSet, source_id, atlas_coords, alternative) 的精确解析。
## 依赖：由构建工具 tools/build_campaign_tile_catalog.gd 生成，禁止手改目录。
## 约束：cell_palette 下标不是身份；缺失 tile_id/revision 只能报错，不能静默替换成 0 号图块。
## 调用方：const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")

const DEFAULT_PATH := "res://object/creator/original_campaign_tile_catalog.json"
const CANONICAL_JSON = preload("res://script/util/canonical_json.gd")
const EXPECTED_CATALOG_ID := "base.campaign_tiles"
const EXPECTED_CATALOG_IDS := ["base.campaign_tiles", "base.original_campaign_tiles"]
const SCHEMA_VERSION := 1

static var _doc: Dictionary = {}
static var _loaded_path: String = ""
static var _by_id: Dictionary = {}
static var _alias_to_id: Dictionary = {}
static var _by_visual: Dictionary = {}
static var _error: String = ""
## 缩略图解析缓存：TileSet 按路径、Image 按纹理实例（上限见 MAX_THUMB_IMAGES）。
const MAX_THUMB_IMAGES := 32
static var _thumb_tilesets: Dictionary = {}
static var _thumb_images: Dictionary = {}
static var _blank_cache: Dictionary = {}


## 加载并建立索引；失败返回空字典并把原因留在 last_error()。
static func load_catalog(path: String = DEFAULT_PATH) -> Dictionary:
	if _loaded_path == path and not _by_id.is_empty():
		return _doc
	_doc = {}
	_by_id = {}
	_alias_to_id = {}
	_by_visual = {}
	_error = ""
	_loaded_path = path
	if not FileAccess.file_exists(path):
		_error = "目录不存在：" + path
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not (parsed is Dictionary):
		_error = "目录不是合法 JSON 对象：" + path
		return {}
	var doc: Dictionary = parsed
	if int(doc.get("schema_version", 0)) != SCHEMA_VERSION:
		_error = "目录 schema_version 不匹配：%s" % str(doc.get("schema_version", ""))
		return {}
	if str(doc.get("catalog_id", "")) not in EXPECTED_CATALOG_IDS:
		_error = "目录 catalog_id 不匹配：%s" % str(doc.get("catalog_id", ""))
		return {}
	for entry: Variant in doc.get("tiles", []):
		var tile: Dictionary = entry
		var tile_id: String = str(tile.get("tile_id", ""))
		if tile_id.is_empty() or _by_id.has(tile_id):
			continue
		_by_id[tile_id] = tile
		_by_visual[str(tile.get("visual_id", ""))] = int(_by_visual.get(str(tile.get("visual_id", "")), 0)) + 1
		for alias: Variant in tile.get("aliases", []):
			_alias_to_id[str(alias)] = tile_id
	_doc = doc
	return doc


static func last_error() -> String:
	return _error


static func catalog_hash() -> String:
	return str(_doc.get("catalog_hash", ""))


static func catalog_version() -> String:
	return str(_doc.get("catalog_version", ""))


static func is_loaded() -> bool:
	return not _by_id.is_empty()


static func all_tiles() -> Array:
	return _doc.get("tiles", [])


static func tile_count() -> int:
	return _by_id.size()


## 解析别名到当前 tile_id；未知返回空串。
static func canonical_id(tile_id: String) -> String:
	if _by_id.has(tile_id):
		return tile_id
	return str(_alias_to_id.get(tile_id, ""))


static func get_tile(tile_id: String) -> Dictionary:
	var resolved: String = canonical_id(tile_id)
	if resolved.is_empty():
		return {}
	return _by_id[resolved]


## 精确解析到可绘制来源；缺目录/缺条目/缺 revision 都返回空字典，由调用方报错。
static func resolve(tile_id: String, revision: int = -1) -> Dictionary:
	var tile: Dictionary = get_tile(tile_id)
	if tile.is_empty():
		return {}
	if revision >= 0 and int(tile.get("revision", -1)) != revision:
		return {}
	var primary: Dictionary = tile.get("primary", {})
	if primary.is_empty():
		return {}
	var atlas: Array = primary.get("atlas", [])
	if atlas.size() != 2:
		return {}
	return {
		"tile_id": str(tile.get("tile_id", "")),
		"revision": int(tile.get("revision", 0)),
		"tileset": str(primary.get("tileset", "")),
		"source_id": int(primary.get("source_id", -1)),
		"atlas": Vector2i(int(atlas[0]), int(atlas[1])),
		"alternative": int(primary.get("alternative", 0)),
		"texture_path": str(primary.get("texture_path", "")),
	}


## 批量校验引用（存档/cell_palette/发布前）。返回 [{tile_id, revision, reason}]，空数组即全部有效。
static func validate_refs(refs: Array) -> Array[Dictionary]:
	var missing: Array[Dictionary] = []
	for entry: Variant in refs:
		var ref: Dictionary = entry
		var tile_id: String = str(ref.get("tile_id", ""))
		var revision: int = int(ref.get("revision", -1))
		if tile_id.is_empty():
			missing.append({"tile_id": "", "revision": revision, "reason": "缺少 tile_id"})
			continue
		if canonical_id(tile_id).is_empty():
			missing.append({"tile_id": tile_id, "revision": revision, "reason": "目录中没有该 tile_id"})
			continue
		var tile: Dictionary = get_tile(tile_id)
		if revision >= 0 and int(tile.get("revision", -1)) != revision:
			missing.append({
				"tile_id": tile_id,
				"revision": revision,
				"reason": "revision 不匹配（目录为 %d）" % int(tile.get("revision", -1)),
			})
	return missing


## 视觉组：调色板“同外观只显示一张卡片、标明 N 种行为”的依据。
static func visual_tile_ids(visual_id: String) -> Array[String]:
	var out: Array[String] = []
	for tile: Dictionary in _by_id.values():
		if str(tile.get("visual_id", "")) == visual_id:
			out.append(str(tile.get("tile_id", "")))
	out.sort()
	return out


## 按来源地图 / 使用角色 / 标记筛选，供调色板与检索使用。空条件表示不过滤。
static func filter_tiles(map_scene: String = "", suggested_layer: String = "", require_flags: Array = []) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for tile: Dictionary in _by_id.values():
		if not map_scene.is_empty() and map_scene not in (tile.get("maps", []) as Array):
			continue
		if not suggested_layer.is_empty() and suggested_layer not in (tile.get("suggested_layers", []) as Array):
			continue
		var flags: Dictionary = tile.get("flags", {})
		var ok: bool = true
		for flag: Variant in require_flags:
			if not bool(flags.get(str(flag), false)):
				ok = false
				break
		if ok:
			out.append(tile)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["tile_id"]) < str(b["tile_id"]))
	return out


## 缩略图解析（唯一出口）。**不要**用 display.texture_path 直接 load：
## 内嵌纹理图块的该字段是伪路径 `res://tres/x.tres::ImageTexture_yyy`，
## `ResourceLoader.exists()` 对它是假，`load()` 也取不到（除非该 TileSet 已被加载进缓存），
## 表现为调色板里约 45% 的按钮没有图标。正确做法是回主 TileSet 源取纹理与像素区域：
## 顺带正确处理边距/间隔/非 32px 区域/动画首帧/备选图块。
static func thumbnail_texture(tile: Dictionary) -> Texture2D:
	var primary: Dictionary = tile.get("primary", {})
	var atlas: Array = primary.get("atlas", [])
	if atlas.size() != 2:
		return null
	var coords := Vector2i(int(atlas[0]), int(atlas[1]))
	var source: TileSetAtlasSource = _atlas_source(
		str(primary.get("tileset", "")), int(primary.get("source_id", -1))
	)
	if source != null and source.texture != null and source.has_tile(coords):
		var rect: Rect2i = source.get_tile_texture_region(coords, 0)
		if rect.size.x > 0 and rect.size.y > 0:
			var region := AtlasTexture.new()
			region.atlas = source.texture
			region.region = Rect2(rect)
			return region
	return _fallback_file_texture(tile, coords)


## 退化路径：只有真实文件路径可用时按 32px 网格猜区域（测试目录 / 无 TileSet 的旧目录）。
static func _fallback_file_texture(tile: Dictionary, coords: Vector2i) -> Texture2D:
	var path: String = str((tile.get("display", {}) as Dictionary).get("texture_path", ""))
	if path.is_empty() or not ResourceLoader.exists(path):
		return null
	var sheet: Texture2D = load(path) as Texture2D
	if sheet == null:
		return null
	var rect := Rect2i(coords.x * 32, coords.y * 32, 32, 32)
	if not Rect2i(Vector2i.ZERO, sheet.get_size()).encloses(rect):
		return null
	var region := AtlasTexture.new()
	region.atlas = sheet
	region.region = Rect2(rect)
	return region


## 该图块区域是否全透明（只能给占位符，画上去也看不见）。结果按 tile_id 缓存；
## Image 缓存最多留 32 张纹理，避免一次浏览上千图块把显存/内存吃满。
static func tile_is_blank(tile: Dictionary) -> bool:
	var tile_id: String = str(tile.get("tile_id", ""))
	if _blank_cache.has(tile_id):
		return bool(_blank_cache[tile_id])
	var blank: bool = false
	var primary: Dictionary = tile.get("primary", {})
	var atlas: Array = primary.get("atlas", [])
	var source: TileSetAtlasSource = _atlas_source(
		str(primary.get("tileset", "")), int(primary.get("source_id", -1))
	)
	if source != null and source.texture != null and atlas.size() == 2:
		var coords := Vector2i(int(atlas[0]), int(atlas[1]))
		if source.has_tile(coords):
			var image: Image = _image_of(source.texture)
			var rect: Rect2i = source.get_tile_texture_region(coords, 0)
			if image != null:
				var clipped: Rect2i = rect.intersection(Rect2i(Vector2i.ZERO, image.get_size()))
				if clipped.size.x <= 0 or clipped.size.y <= 0:
					blank = true
				else:
					blank = image.get_region(clipped).is_invisible()
	_blank_cache[tile_id] = blank
	return blank


static func _atlas_source(ts_path: String, source_id: int) -> TileSetAtlasSource:
	if ts_path.is_empty() or source_id < 0:
		return null
	var ts: TileSet = null
	if _thumb_tilesets.has(ts_path):
		ts = _thumb_tilesets[ts_path]
	else:
		if ResourceLoader.exists(ts_path):
			ts = load(ts_path) as TileSet
		_thumb_tilesets[ts_path] = ts
	if ts == null or not ts.has_source(source_id):
		return null
	## ⚠ 不能直接 `as TileSetAtlasSource`：TileSet 还可以有 scenes collection 源，
	## 强转会失败并把 null 传下去；某些图块的 `primary.source_id` 正指向这类源。
	## 先取通用 Resource，再判类型，非图集源一律当"没有可画区域"处理。
	return ts.get_source(source_id) as TileSetAtlasSource


static func _image_of(texture: Texture2D) -> Image:
	var key: int = texture.get_instance_id()
	if _thumb_images.has(key):
		return _thumb_images[key]
	var image: Image = texture.get_image()
	if _thumb_images.size() >= MAX_THUMB_IMAGES:
		_thumb_images.clear()
		_blank_cache.clear()
	_thumb_images[key] = image
	return image


## 目录哈希：与清单哈希、模组指纹共用 script/util/canonical_json.gd，避免各自 stringify 漂移。
static func compute_hash(doc: Dictionary) -> String:
	return CANONICAL_JSON.hash_without(doc, "catalog_hash")


## 仅测试/诊断使用：清空静态缓存。
static func clear_cache() -> void:
	_doc = {}
	_by_id = {}
	_alias_to_id = {}
	_by_visual = {}
	_loaded_path = ""
	_error = ""
	_thumb_tilesets = {}
	_thumb_images = {}
	_blank_cache = {}
