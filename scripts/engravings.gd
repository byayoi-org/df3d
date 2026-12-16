extends RefCounted

# E is a complete snapshot. Coordinates use DF axes, as in terrain.blocks.
const Pattern = preload("res://scripts/engraving_pattern.gd")
const Pages = preload("res://scripts/surface_pages.gd")
const RECORD := 22
const WIDTH := 512
var records := {}
var faces := {}
var blocks := {}
var dirty := false
var materials := []
var cutter := Pattern.new()
var designs := {}
var slots := {}
var masks: Array[Image] = []
var atlas: Pages
var lookup: Pages
var pending_art: Pages
var pending_index: Pages
var pending_grid: Vector3i
var published_slots := 0
var relief := {}
var cuts := {}
var nearby := {}
var occupied_slots := {}
var art_sources := {}
var retired: Array = []
var last_eye := Vector3.INF
var last_view := Vector3.ZERO
var target := PackedInt32Array()
var priority := {}
var last_scan := 0


class Detail extends Pages:
	var slot := -1
	var lane := -1
	var until := 0
	var exposed := false

	func build(outline: String, tile: int) -> void:
		var image := Pattern.new().raster(outline,tile,7*INTERIOR)
		if image:
			split(image)


class Sheet extends Pages:
	func pack(input: Array[Image]) -> void:
		# Maintain native coverage up to the device's array limit. For
		# larger collections share one layer across more small carvings.
		columns = 2
		while input.size()>2048*columns*columns:
			columns *= 2
		var size := floori(float(SIDE)/columns)
		for first in range(0,input.size(),columns*columns):
			var sheet := Image.create_empty(SIDE,SIDE,false,Image.FORMAT_R8)
			for i in mini(input.size()-first,columns*columns):
				var mask := input[first+i]
				if mask.get_width()!=size:
					mask = mask.duplicate() as Image
					mask.resize(size,size,Image.INTERPOLATE_LANCZOS)
				sheet.blit_rect(mask,Rect2i(0,0,size,size),Vector2i(i%columns,floori(float(i)/columns))*size)
			sheet.generate_mipmaps()
			source.append(sheet.get_data())


func dispose(pages: Pages) -> void:
	if pages:
		pages.release()
		if pages.task!=-1:
			retired.append(pages)


func publish(budget) -> void:
	if not pending_index:
		return
	if pending_art and not pending_art.complete:
		pending_art.pump(budget)
		return
	if not pending_index.complete:
		pending_index.pump(budget)
		return
	var old_lookup := lookup
	var old_atlas := atlas
	lookup = pending_index
	pending_index = null
	if pending_art:
		atlas = pending_art
		pending_art = null
		published_slots = masks.size()
	bind(pending_grid)
	dispose(old_lookup)
	if old_atlas!=atlas:
		dispose(old_atlas)


func evict(index: int) -> void:
	var pages: Detail = occupied_slots[index]
	occupied_slots.erase(index)
	for material: ShaderMaterial in materials:
		material.set_shader_parameter("carving_"+str(pages.lane),null)
		material.set_shader_parameter("carving_id_"+str(pages.lane),-1)
	pages.release()
	if pages.task!=-1:
		retired.append(pages)


func drain(wait: bool) -> void:
	for i in range(retired.size()-1,-1,-1):
		var id: int = retired[i].task
		if wait or WorkerThreadPool.is_task_completed(id):
			WorkerThreadPool.wait_for_task_completion(id)
			retired[i].finish_read()
			retired.remove_at(i)


func close() -> void:
	clear()
	drain(true)


func detail(camera: Camera3D, budget) -> void:
	drain(false)
	publish(budget)
	if nearby.is_empty() and occupied_slots.is_empty():
		return
	var now := Time.get_ticks_msec()
	var pose := camera.get_camera_transform()
	var eye := pose.origin
	var ortho := camera.projection==Camera3D.PROJECTION_ORTHOGONAL
	if now-last_scan>=120 or last_eye!=eye or last_view!=pose.basis.z:
		last_eye = eye
		last_view = pose.basis.z
		last_scan = now
		priority.clear()
		target.clear()
		if not budget.pressure and (not ortho or camera.size<4.):
			var center := Vector3i(floori(eye.x),floori(eye.z),floori(eye.y))
			var focal: float = budget.reference_height/(2.*tan(deg_to_rad(camera.fov)*.5))
			var radius := clampi(ceili(focal/320.),2,5)
			# Axonometric views have a remote eye. Their visible cells are
			# already indexed by the physical face, independent of eye height.
			var points: Array = nearby.keys() if ortho else []
			if not ortho:
				for z in range(center.z-radius,center.z+radius+1):
					for y in range(center.y-radius,center.y+radius+1):
						for x in range(center.x-radius,center.x+radius+1):
							var cell := Vector3i(x,y,z)
							if nearby.has(cell):
								points.append(cell)
			for p: Vector3i in points:
				var aim := Vector3(p.x+.5,p.z+.33,p.y+.5)
				var offset := aim-eye
				var depth := -pose.basis.z.dot(offset)
				if depth<-.7 or not camera.is_position_in_frustum(aim) and offset.length_squared()>1.6:
					continue
				var cost := offset.length_squared()-.4*depth
				var index: int = nearby[p]
				if occupied_slots.has(index):
					cost -= .25
				priority[index] = minf(priority.get(index,INF),cost)
			var ranked := priority.keys()
			ranked.sort_custom(func(a,b): return priority[a]<priority[b] if priority[a]!=priority[b] else a<b)
			for i in mini(2,ranked.size()):
				target.append(ranked[i])
	for index: int in occupied_slots.keys():
		var pages: Detail = occupied_slots[index]
		if budget.pressure or (not target.has(index) and now>pages.until):
			evict(index)
			continue
		if target.has(index):
			pages.until = now+350
		if pages.complete and not pages.exposed:
			for material: ShaderMaterial in materials:
				material.set_shader_parameter("carving_"+str(pages.lane),pages.texture)
				material.set_shader_parameter("carving_id_"+str(pages.lane),index-1)
			pages.exposed = true
		elif not pages.complete:
			pages.pump(budget)
			return
	for index in target:
		if occupied_slots.has(index) or occupied_slots.size()>=2 or budget.pressure or not retired.is_empty():
			continue
		var page := Detail.new()
		if not page.claim(budget,49*Pages.LAYER):
			continue
		page.slot = index
		page.lane = 0 if occupied_slots.is_empty() else 1-occupied_slots.values()[0].lane
		var art: Array = art_sources[index]
		page.task = preload("res://scripts/scene_work.gd").add(page.build.bind(art[0],art[1]),false,"Engraving surface")
		occupied_slots[index] = page
		break


func on_wall(at: Vector3i, outward: Vector3i) -> bool:
	var side := (1 if outward.x<0 else 2) if outward.x else (3 if outward.y<0 else 4)
	return faces.has(Vector4i(at.x,at.y,at.z,side))


func clear() -> void:
	for index in occupied_slots.keys():
		evict(index)
	nearby.clear()
	target.clear()
	art_sources.clear()
	records.clear()
	faces.clear()
	blocks.clear()
	designs.clear()
	slots.clear()
	masks.clear()
	relief.clear()
	cuts.clear()
	dirty = false
	for pages in [pending_art,pending_index,atlas,lookup]:
		dispose(pages)
	pending_art = null
	pending_index = null
	published_slots = 0
	atlas = null
	lookup = null
	bind(Vector3i.ZERO)


func bind(grid: Vector3i) -> void:
	for material: ShaderMaterial in materials:
		material.set_shader_parameter("engraving_grid", grid)
		material.set_shader_parameter("engraving_columns", atlas.columns if atlas else 0)
		material.set_shader_parameter("engraving_lookup", lookup.texture if lookup else null)
		material.set_shader_parameter("engraving_atlas", atlas.texture if atlas else null)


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
		for face: Vector4i in faces:
			if by_face.get(face)!=faces[face]:
				bind(Vector3i.ZERO)
				break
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
		art_sources[masks.size()] = [outline,row.tile]
	return slots[key]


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
	var rows := ceili(float(header + 1280 * blocks.size()) / WIDTH)
	var bytes := PackedByteArray()
	bytes.resize(rows * WIDTH * 4)
	var offset := header
	for block: Vector3i in blocks:
		var index := block.x + grid.x * (block.y + grid.y * block.z)
		bytes.encode_u32(index * 4, offset)
		blocks[block] = offset
		offset += 1280
	nearby.clear()
	last_eye = Vector3.INF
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
		if slot:
			nearby[p] = slot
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
	dispose(pending_index)
	dispose(pending_art)
	pending_index = null
	pending_art = null
	if masks.is_empty():
		bind(Vector3i.ZERO)
		return
	if published_slots!=masks.size():
		var sheet := Sheet.new()
		sheet.task = preload("res://scripts/scene_work.gd").add(sheet.pack.bind(masks.duplicate()),false,"Carving atlas")
		pending_art = sheet
	pending_grid = grid
	pending_index = Pages.new()
	pending_index.directory = true
	var length := WIDTH*WIDTH*4
	for i in range(0,bytes.size(),length):
		var chunk := bytes.slice(i,i+length)
		chunk.resize(length)
		pending_index.source.append(chunk)
