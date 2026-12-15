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
	if excluded:
		return true
	for cell: Vector3i in missing:
		var center := Vector3(cell.x*4+2,cell.y+.5,cell.z*4+2)
		var delta := ((p-center).abs()-Vector3(2,.5,2)).max(Vector3.ZERO)
		if delta.length_squared()<=radius*radius:
			return true
	return false


func commit(rows: Array, pool: Dictionary, clipped: bool) -> void:
	excluded = clipped
	missing.clear()
	var current := {}
	for row in rows:
		if not pool.has(row[0].key):
			track(row[6],1)
		if row[3]&(Sources.MOVING|Sources.EMITTER):
			continue
		var id: int = row[5]
		if casters.has(id):
			current[id] = casters[id]
			casters.erase(id)
		else:
			var bounds: AABB = row[6]
			current[id] = bounds
			mark(bounds)
	for bounds: AABB in casters.values():
		mark(bounds)
	casters = current


func refresh(slot: int, center: Vector3) -> void:
	serial = serial%16777215+1
	stamps[slot] = serial
	centers[slot] = center


func prepare(data: PackedFloat32Array, reset: bool) -> void:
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
	var current := {}
	var count := int(data[3])
	for i in count:
		var at := (4+i*2)*4
		current[Vector3(data[at],data[at+1],data[at+2])] = i
	var free := []
	var used := {}
	for pos: Vector3 in owners.keys():
		if current.has(pos):
			used[owners[pos]] = true
		else:
			owners.erase(pos)
	for i in LAMPS:
		if not used.has(i):
			free.append(i)
	# A light can change its rank in Forward+ without changing its atlas slot.
	for pos: Vector3 in current:
		var i: int = current[pos]
		var fresh := not owners.has(pos)
		if fresh:
			owners[pos] = free.pop_back()
		var slot: int = owners[pos]
		var reach := data[19+i*8]
		var dirty := fresh or reset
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
	data[89*4+3] = float(not excluded)
