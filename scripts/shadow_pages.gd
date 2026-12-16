extends RefCounted

# The compositor keeps a depth map for each *stationary* emitter. An 8x8
# tile costs 64 queries only after a receiver has requested it. Moving
# blockers use the other TLAS mask and never invalidate a static tile.
const Sources = preload("res://scripts/ray_scene.gd")
const LAMPS := 12
const CASCADES := 4
const FACES := LAMPS*6+CASCADES
const TILES := FACES*16*16
const BYTES := TILES*(16+64*4)
const OFFSET := 93
const WORDS := (OFFSET+LAMPS+CASCADES)*4
var owners := {}
var lens := {}
var stamps := PackedInt32Array()
var centers := PackedVector3Array()
var prior_sun := Vector3.ZERO
var serial := 0
var casters := {}
var changed_cells := {}
var missing := {}
var excluded := false
var ready := false


func _init() -> void:
	stamps.resize(LAMPS+CASCADES)
	centers.resize(LAMPS+CASCADES)


func mark(bounds: AABB) -> void:
	var cell := Vector3i((bounds.get_center()/4.).floor())
	changed_cells[cell] = bounds.merge(changed_cells[cell]) if changed_cells.has(cell) else bounds


func track(bounds: AABB, delta: int) -> void:
	var lo := Vector3i(bounds.position.floor())
	var hi := Vector3i(bounds.end.floor())
	for y in range(lo.y,hi.y+1):
		for z in range(lo.z>>2,(hi.z>>2)+1):
			for x in range(lo.x>>2,(hi.x>>2)+1):
				var key := Vector3i(x,y,z)
				var count: int = missing.get(key,0)+delta
				if count>0:
					missing[key] = count
				elif missing.erase(key):
					mark(AABB(Vector3(4*x,y,4*z),Vector3(4,1,4)))


func intersects_missing(p: Vector3, radius: float) -> bool:
	for cell: Vector3i in missing:
		var center := Vector3(cell.x*4+2,cell.y+.5,cell.z*4+2)
		var delta := ((p-center).abs()-Vector3(2,.5,2)).max(Vector3.ZERO)
		if delta.length_squared()<=radius*radius:
			return true
	return false


func commit(rows: Array, pool: Dictionary, clipped: Array) -> void:
	excluded = not clipped.is_empty()
	missing.clear()
	for bounds: AABB in clipped:
		track(bounds,1)
	var current := {}
	for row in rows:
		if not pool.has(row[0].key):
			track(row[6],1)
		if row[3]&(Sources.MOVING|Sources.EMITTER):
			continue
		var id: Variant = row[5]
		var bounds: AABB = row[6]
		current[id] = bounds
		if casters.get(id)!=bounds:
			if casters.has(id):
				mark(casters[id])
			mark(bounds)
		casters.erase(id)
	for bounds: AABB in casters.values():
		mark(bounds)
	casters = current


func refresh(slot: int, center: Vector3) -> void:
	serial = serial%16777215+1
	stamps[slot] = serial
	centers[slot] = center


func prepare(data: PackedFloat32Array, reset: bool, identities: Array) -> void:
	ready = false
	var origin := Vector3i(int(data[0])>>2,int(data[1]),int(data[2])>>2)
	# One 16-bit horizontal coverage row per 4x4 run and storey.
	for key: Vector3i in missing:
		var q := key-origin
		if q.x>=0 and q.x<16 and q.y>=0 and q.y<3 and q.z>=0 and q.z<16:
			var word := WORDS+128+q.y*16+q.z
			data[word] = int(data[word])|(1<<q.x)
	var power := data[7]
	var sun := Vector3(data[4],data[5],data[6])
	var focus := Vector3(data[12],data[13],data[14])
	var free := []
	for id in owners.keys():
		if not identities.has(id):
			lens.erase(id)
			owners.erase(id)
	for i in LAMPS:
		if i not in owners.values():
			free.append(i)
	for i in identities.size():
		var id: Vector4i = identities[i]
		var at := (4+i*2)*4
		var pos := Vector3(data[at],data[at+1],data[at+2])
		var reach := data[at+3]
		if not owners.has(id):
			owners[id] = free.pop_back()
		var slot: int = owners[id]
		var dirty: bool = reset or lens.get(id)!=Vector4(pos.x,pos.y,pos.z,reach)
		lens[id] = Vector4(pos.x,pos.y,pos.z,reach)
		if not dirty:
			for bounds: AABB in changed_cells.values():
				var d := pos-pos.clamp(bounds.position,bounds.end)
				if d.length_squared()<=reach*reach:
					dirty = true
					break
		if dirty:
			refresh(slot,pos)
		data[4*(OFFSET+i)] = slot
		data[4*(OFFSET+slot)+1] = i
		if not intersects_missing(pos,reach):
			data[4*(OFFSET+slot)+3] = stamps[slot]
			ready = true
	for i in CASCADES:
		var slot := LAMPS+i
		var span := float(8<<i)
		var center := focus.snapped(Vector3.ONE*(span/4.))
		var radius := sqrt(span*span*.5+144.)
		var dirty := reset or prior_sun!=sun or centers[slot]!=center
		for bounds: AABB in changed_cells.values():
			if center.distance_squared_to(center.clamp(bounds.position,bounds.end))<=radius*radius:
				dirty = true
				break
		if dirty:
			refresh(slot,center)
		var base := 4*(OFFSET+slot)
		data[base] = center.x
		data[base+1] = center.y
		data[base+2] = center.z
		if power>0. and not intersects_missing(center,radius):
			data[base+3] = stamps[slot]
			ready = true
	prior_sun = sun
	changed_cells.clear()
