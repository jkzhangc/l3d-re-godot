extends RefCounted

## 地图缩略图渲染（发布预览图 + 战役关卡列表共用）
## ── 架构定位 ──
## 系统：创作工坊 ｜ 层：渲染适配（RefCounted，无节点）
## 职责：把一张 `.l3dmap` 文档的 ground/decor 层拼成 `Image`（或直接编码 PNG）。
## 依赖：map_doc（decode_block 解码）、tile_catalog（解析缩略图画区域）。
## 约束：
##   - **必须走 `MapDoc.decode_block`**：层 `data` 可能是 raw 数组，也可能是 RLE Base64 串。
##     直接 `var data: Array = layer.get("data", [])` 会在 RLE 图上抛类型错误。
##   - 抽样渲染：大图按 step 跳格，保证耗时与目标图尺寸无关（不是全像素级还原）。
##   - 只读：不改文档、不加载作者资源；图块一律经目录 ID 解析。
## 调用方：
##   const MAP_THUMBNAIL = preload("res://script/creator/map_thumbnail.gd")
##   var image: Image = MAP_THUMBNAIL.render(doc, {max_w: 240, max_h: 160})
##   var png: PackedByteArray = MAP_THUMBNAIL.render_png(doc)

const MAP_DOC = preload("res://script/map/map_doc.gd")
const TILE_CATALOG = preload("res://script/map/tile_catalog.gd")

## 默认档位（发布用大图）。
const DEFAULT_MAX_W := 1200
const DEFAULT_MAX_H := 700
const DEFAULT_MAX_CELLS := 16384

const BG_COLOR := Color(0.09, 0.10, 0.12, 1.0)
const EMPTY_COLOR := Color(0.13, 0.14, 0.17, 1.0)


## 渲染成 Image。`opts`：max_w / max_h / max_cells。
## 失败（非对象 / 尺寸非法）返回空 Image，调用方用 `is_empty()` 判断。
static func render(doc_value: Variant, opts: Dictionary = {}) -> Image:
	if not (doc_value is Dictionary):
		return Image.new()
	var doc: Dictionary = doc_value
	var size: Dictionary = doc.get("size", {})
	var w: int = int(size.get("w", 0))
	var h: int = int(size.get("h", 0))
	if w <= 0 or h <= 0:
		return Image.new()

	var max_w: int = int(opts.get("max_w", DEFAULT_MAX_W))
	var max_h: int = int(opts.get("max_h", DEFAULT_MAX_H))
	var max_cells: int = int(opts.get("max_cells", DEFAULT_MAX_CELLS))

	var step: int = 1
	while (w / step) * (h / step) > max_cells:
		step += 1
	var out_w: int = maxi(1, ceili(float(w) / float(step))) * MAP_DOC.TILE_SIZE
	var out_h: int = maxi(1, ceili(float(h) / float(step))) * MAP_DOC.TILE_SIZE
	var image: Image = Image.create(out_w, out_h, false, Image.FORMAT_RGBA8)
	image.fill(BG_COLOR)

	var palette: Array = doc.get("cell_palette", [])
	var atlas_cache: Dictionary = {}
	var drawn: int = 0
	for layer_value: Variant in doc.get("layers", []):
		var layer: Dictionary = layer_value
		var role: String = str(layer.get("role", ""))
		if role != "ground" and role != "decor":
			continue
		## 统一解码：raw 与 RLE 都支持（RLE 的 data 是字符串，不能按下标读）。
		var decoded: Dictionary = MAP_DOC.decode_block(layer, w * h, palette.size())
		if not bool(decoded.get("ok", false)):
			continue
		var cells: PackedInt32Array = decoded["cells"]
		for y: int in range(0, h, step):
			for x: int in range(0, w, step):
				var index: int = y * w + x
				if index < 0 or index >= cells.size():
					continue
				var palette_index: int = cells[index]
				if palette_index < 0 or palette_index >= palette.size():
					continue
				if _paint(image, palette[palette_index], atlas_cache,
						Vector2i((x / step) * MAP_DOC.TILE_SIZE, (y / step) * MAP_DOC.TILE_SIZE)):
					drawn += 1

	if out_w > max_w or out_h > max_h:
		var scale: float = minf(float(max_w) / float(out_w), float(max_h) / float(out_h))
		image.resize(maxi(1, int(out_w * scale)), maxi(1, int(out_h * scale)), Image.INTERPOLATE_NEAREST)
	if drawn == 0:
		image.fill(EMPTY_COLOR)
	return image


## 渲染并编码 PNG（发布包用）。失败返回空字节数组。
static func render_png(doc_value: Variant, opts: Dictionary = {}) -> PackedByteArray:
	var image: Image = render(doc_value, opts)
	if image.is_empty():
		return PackedByteArray()
	return image.save_png_to_buffer()


## 把一格图块画到 image 的 dest 位置。返回是否真的画了像素。
static func _paint(image: Image, palette_entry: Variant, atlas_cache: Dictionary, dest: Vector2i) -> bool:
	if not (palette_entry is Dictionary):
		return false
	var tile: Dictionary = TILE_CATALOG.get_tile(str((palette_entry as Dictionary).get("tile_id", "")))
	if tile.is_empty():
		return false
	var thumb: Texture2D = TILE_CATALOG.thumbnail_texture(tile)
	if not (thumb is AtlasTexture):
		return false
	var atlas_texture: AtlasTexture = thumb
	if atlas_texture.atlas == null:
		return false
	var key: String = str(atlas_texture.atlas.get_instance_id())
	if not atlas_cache.has(key):
		var atlas_image: Image = atlas_texture.atlas.get_image()
		if atlas_image != null and atlas_image.get_format() != Image.FORMAT_RGBA8:
			atlas_image.convert(Image.FORMAT_RGBA8)
		atlas_cache[key] = atlas_image
	var source: Image = atlas_cache[key]
	if source == null:
		return false
	var region := Rect2i(Vector2i(atlas_texture.region.position), Vector2i(atlas_texture.region.size))
	var clipped: Rect2i = region.intersection(Rect2i(Vector2i.ZERO, source.get_size()))
	if clipped.size.x <= 0 or clipped.size.y <= 0:
		return false
	image.blit_rect(source, clipped, dest)
	return true
