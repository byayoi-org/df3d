extends RefCounted

# E is a complete snapshot. Coordinates use DF axes, as in terrain.blocks.
const Pattern = preload("res://scripts/engraving_pattern.gd")
const RECORD := 14
const WIDTH := 1024
var records := {}
var blocks := {}
var dirty := false
var materials := []
var cutter := Pattern.new()
var designs := {}
var slots := {}
var masks: Array[Image] = []
var atlas: ImageTexture
var lookup: ImageTexture


func clear() -> void:
	records.clear()
	blocks.clear()
	designs.clear()
	slots.clear()
	masks.clear()
	dirty = false
	atlas = null
	lookup = null
	bind(Vector3i.ZERO)


func bind(grid: Vector3i) -> void:
	for material: ShaderMaterial in materials:
		material.set_shader_parameter("engraving_grid", grid)
		material.set_shader_parameter("engraving_columns", ceili(sqrt(masks.size())))
		material.set_shader_parameter("engraving_lookup", lookup)
		material.set_shader_parameter("engraving_atlas", atlas)


func receive(data: PackedByteArray, dims: Vector3i) -> void:
	if data.size() % RECORD:
		return
	var next := {}
	var occupied := {}
	for off in range(0, data.size(), RECORD):
		var p := Vector3i(data.decode_u16(off), data.decode_u16(off+2), data.decode_u16(off+4))
		if p.x >= dims.x or p.y >= dims.y or p.z >= dims.z:
			return
		var ref := Vector2i(data.decode_s32(off+6), data.decode_s16(off+10))
		next[p] = {"ref":ref, "tile":data[off+12], "quality":mini(5, data[off+13])}
		occupied[Vector3i(p.x >> 4, p.y >> 4, p.z)] = true
	if next != records:
		records = next
		blocks = occupied
		dirty = true


func art_changed(chunk: int, sub: int) -> void:
	if sub >= 0:
		if designs.erase(Vector2i(chunk, sub)):
			dirty = true
	else:
		for ref: Vector2i in designs.keys():
			if ref.x == chunk and not designs[ref]:
				designs.erase(ref)
				dirty = true


func slot_for(row: Dictionary, catalog) -> int:
	if not designs.has(row.ref):
		designs[row.ref] = cutter.outline(catalog.images.get(row.ref, {}))
	var outline: String = designs[row.ref]
	# Different events and historical figures can have the very same outline.
	var key: Variant = outline if outline else row.tile
	if not slots.has(key):
		var mask := cutter.raster(outline, row.tile)
		if not mask:
			return 0
		masks.append(mask)
		slots[key] = masks.size()
	return slots[key]


func pack_atlas() -> void:
	var side := ceili(sqrt(masks.size()))
	var size := Pattern.SIZE
	while side * size > 8192:
		size /= 2
	var sheet := Image.create_empty(side * size, side * size, false, Image.FORMAT_R8)
	for i in masks.size():
		var mask := masks[i]
		if mask.get_width() != size:
			mask.resize(size, size, Image.INTERPOLATE_LANCZOS)
		sheet.blit_rect(mask, Rect2i(0, 0, size, size), Vector2i(i % side, i / side) * size)
	sheet.generate_mipmaps()
	atlas = ImageTexture.create_from_image(sheet)


# First one entry per 16x16 block, then a 256-entry page per engraved block.
# The two terrain LODs share this table, so even a late image needs no remesh.
func refresh(terrain, catalog, dims: Vector3i) -> void:
	if not dirty:
		return
	dirty = false
	if records.is_empty():
		clear()
		return
	var grid := Vector3i((dims.x + 15) >> 4, (dims.y + 15) >> 4, dims.z)
	var header := grid.x * grid.y * grid.z
	var rows := (header + 256 * blocks.size() + WIDTH - 1) / WIDTH
	var bytes := PackedByteArray()
	bytes.resize(rows * WIDTH * 4)
	var offset := header
	for block: Vector3i in blocks:
		var index := block.x + grid.x * (block.y + grid.y * block.z)
		bytes.encode_u32(index * 4, offset)
		blocks[block] = offset
		offset += 256
	var before := masks.size()
	for p: Vector3i in records:
		if terrain.tile_info(p.x, p.y, p.z)[0] != "FLOOR" or terrain.unexplored.contains(p.x, p.y, p.z):
			continue
		var page: int = blocks[Vector3i(p.x >> 4, p.y >> 4, p.z)]
		var index := page + (p.y & 15) * 16 + (p.x & 15)
		var row: Dictionary = records[p]
		var slot := slot_for(row, catalog)
		bytes.encode_u32(index * 4, slot | (row.quality << 24))
	if before != masks.size():
		pack_atlas()
	lookup = ImageTexture.create_from_image(Image.create_from_data(WIDTH, rows, false, Image.FORMAT_RGBA8, bytes))
	bind(grid if atlas else Vector3i.ZERO)
