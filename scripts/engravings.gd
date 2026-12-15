extends RefCounted

# E is a complete snapshot. Coordinates use DF axes, as in terrain.blocks.
const Pattern = preload("res://scripts/engraving_pattern.gd")
const RECORD := 22
const WIDTH := 1024
var records := {}
var faces := {}
var blocks := {}
var dirty := false
var materials := []
var cutter := Pattern.new()
var designs := {}
var slots := {}
var masks: Array[Image] = []
var atlas: ImageTexture
var lookup: ImageTexture
var relief := {}
var cuts := {}


func on_wall(at: Vector3i, outward: Vector3i) -> bool:
	var side := (1 if outward.x<0 else 2) if outward.x else (3 if outward.y<0 else 4)
	return faces.has(Vector4i(at.x,at.y,at.z,side))


func clear() -> void:
	records.clear()
	faces.clear()
	blocks.clear()
	designs.clear()
	slots.clear()
	masks.clear()
	relief.clear()
	cuts.clear()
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


func receive(data: PackedByteArray, dims: Vector3i, terrain) -> void:
	if data.size() % RECORD:
		return
	var next := {}
	var occupied := {}
	var by_face := {}
	for off in range(0, data.size(), RECORD):
		var flags := data.decode_u32(off + 14)
		if flags & 32:
			continue
		var p := Vector3i(data.decode_u16(off), data.decode_u16(off+2), data.decode_u16(off+4))
		if p.x >= dims.x or p.y >= dims.y or p.z >= dims.z:
			return
		var ref := Vector2i(data.decode_s32(off+6), data.decode_s16(off+10))
		var row := {"ref":ref,"tile":data[off+12],"quality":mini(5,data[off+13]),
			"flags":flags,"author":data.decode_s32(off+18)}
		next[p] = row
		for side in 5:
			if flags & (1<<side):
				by_face[Vector4i(p.x,p.y,p.z,side)] = row
		occupied[Vector3i(p.x >> 4, p.y >> 4, p.z)] = true
	if next != records or by_face != faces:
		var edits := {}
		for p in records:
			if next.get(p)!=records[p]:
				edits[p] = true
		for p in next:
			if not records.has(p):
				edits[p] = true
		var affected := {}
		for p: Vector3i in edits:
			# An engraved wall can also remove a neighbouring light mount.
			for y in range((p.y-3)>>4,((p.y+3)>>4)+1):
				for x in range((p.x-3)>>4,((p.x+3)>>4)+1):
					affected[Vector3i(x,y,p.z)] = true
		for key in affected:
			if terrain.blocks.has(key):
				terrain.invalidate(key)
		records = next
		faces = by_face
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


# Both distances share the atlas. A coarse copy of each height field goes
# to the voxel worker so the near surface also casts a carved silhouette.
func add_cut(pages: Dictionary, key: Vector3i, cell: int, side: int, slot: int, quality: int) -> void:
	if not cuts.has(slot):
		var mask := masks[slot-1].duplicate() as Image
		mask.resize(32,32,Image.INTERPOLATE_LANCZOS)
		cuts[slot] = mask.get_data()
	var packet: PackedByteArray = pages.get(key,PackedByteArray())
	packet.append(cell)
	packet.append(side)
	packet.append(quality)
	packet.append_array(cuts[slot])
	pages[key] = packet


func refresh(terrain, catalog, dims: Vector3i) -> void:
	if not dirty:
		return
	dirty = false
	if records.is_empty():
		clear()
		return
	var grid := Vector3i((dims.x + 15) >> 4, (dims.y + 15) >> 4, dims.z)
	var header := grid.x * grid.y * grid.z
	var rows := (header + 1280 * blocks.size() + WIDTH - 1) / WIDTH
	var bytes := PackedByteArray()
	bytes.resize(rows * WIDTH * 4)
	var offset := header
	for block: Vector3i in blocks:
		var index := block.x + grid.x * (block.y + grid.y * block.z)
		bytes.encode_u32(index * 4, offset)
		blocks[block] = offset
		offset += 1280
	var before := masks.size()
	var next := {}
	for face: Vector4i in faces:
		var p := Vector3i(face.x,face.y,face.z)
		var expected := "FLOOR" if face.w==0 else "WALL"
		if terrain.tile_info(p.x, p.y, p.z)[0] != expected or not terrain.known(p):
			continue
		var block := Vector3i(p.x >> 4, p.y >> 4, p.z)
		var page: int = blocks[block]
		var index := page + 256*face.w + (p.y & 15) * 16 + (p.x & 15)
		var row: Dictionary = faces[face]
		var slot := slot_for(row, catalog)
		bytes.encode_u32(index * 4, slot | (row.quality << 24))
		if slot and terrain.tile_info(p.x,p.y,p.z)[1]!="CONSTRUCTION":
			add_cut(next,block,(p.y&15)*16+(p.x&15),face.w,slot,row.quality)
	for key in relief:
		if not next.has(key) and terrain.blocks.has(key):
			terrain.invalidate(key)
	for key in next:
		if relief.get(key)!=next[key]:
			terrain.invalidate(key)
	relief = next
	if before != masks.size():
		pack_atlas()
	lookup = ImageTexture.create_from_image(Image.create_from_data(WIDTH, rows, false, Image.FORMAT_RGBA8, bytes))
	bind(grid if atlas else Vector3i.ZERO)
