extends "res://scripts/room_cell.gd"

# DF coordinates. A page is small enough that a single edit can relabel it
# without traversing the entire cavern. Door leaves are edges, never walls.
var pages := {}
var exits := []
var reached := {}
var reached_pages := {}
var near_cells := []
var center := Vector3i(-100,-100,-100)
var dirty := true
var outdoors := false
var enclosed := false
var ventilated := {}
var generation := 0
var portals = preload("res://scripts/portals.gd").new()


func invalidate(block: Vector3i) -> void:
	for i in 4:
		pages.erase(Vector3i(block.x*2+(i&1),block.y*2+(i>>1),block.z))
	if absi(block.x-(center.x>>4))<=2 and absi(block.y-(center.y>>4))<=2 and absi(block.z-center.z)<=4:
		dirty = true


func page_key(p: Vector3i) -> Vector3i:
	return Vector3i(p.x>>3,p.y>>3,p.z)


func classify(map, entities, p: Vector3i) -> int:
	if not map.known(p):
		return 0
	var tile: Array = map.tile_info(p.x,p.y,p.z)
	if tile[0] == "WALL":
		return 0
	var flags := AIR
	if tile[0] in map.OPEN_SHAPES:
		flags |= SHAFT
	if tile[0] == "FORTIFICATION":
		flags |= GRILLE
	if map.get_cell(p.x,p.y,p.z) & (1<<20):
		flags |= SKY
	var fixture: Array = entities.details.get(p,[])
	if not fixture.is_empty() and fixture[1]>0:
		match entities.objects[p]:
			"building_door","building_floodgate":
				flags |= LEAF
				if fixture[2] & 16 or entities.objects[p] == "building_floodgate":
					flags |= SHUT
			"building_hatch":
				if fixture[2] & 16:
					flags &= ~SHAFT
			"building_window_glass","building_window_gemstone":
				flags |= GLASS
			"building_bars_vertical","building_grate_wall":
				flags |= GRILLE
	return flags


func flags_at(map, entities, p: Vector3i) -> int:
	var key := page_key(p)
	if not pages.has(key):
		var data := PackedByteArray()
		data.resize(64)
		for i in 64:
			data[i] = classify(map,entities,Vector3i(key.x*8+(i&7),key.y*8+(i>>3),key.z))
		pages[key] = data
	return pages[key][(p.x&7)+8*(p.y&7)]


func refresh(map, entities, focus: Vector3) -> void:
	var eye := Vector3i(floori(focus.x),floori(focus.z),floori(focus.y))
	if not dirty and center == eye:
		return
	if pages.size()>384:
		pages.clear()
	dirty = false
	center = eye
	generation += 1
	exits.clear()
	near_cells.clear()
	reached.clear()
	reached_pages.clear()
	ventilated.clear()
	enclosed = false
	outdoors = false
	var classified := {}
	var start := flags_at(map,entities,eye)
	if not start:
		portals.build(self,classified)
		return
	var queue: Array[Vector3i] = [eye]
	var bounded := true
	reached[eye] = 0
	var cursor := 0
	var ports := {}
	while cursor<queue.size() and cursor<1200:
		var at := queue[cursor]
		var flags := flags_at(map,entities,at)
		classified[at] = flags
		cursor += 1
		var depth: int = reached[at]
		reached_pages[page_key(at)] = true
		outdoors = outdoors or bool(flags&SKY)
		if depth >= 13:
			bounded = false
			continue
		if flags & SHUT:
			continue
		for d: Vector3i in STEPS:
			var q := at+d
			if reached.has(q):
				continue
			if d.z<0 and not flags&SHAFT:
				continue
			var other := flags_at(map,entities,q)
			if not other or (d.z>0 and not other&SHAFT):
				continue
			if absi(q.z-eye.z)>3 or q.z<map.lower or q.z>map.upper:
				bounded = false
				continue
			if (other & LEAF or d.z != 0) and exits.size()<12:
				var portal := page_key(q)
				if not ports.has(portal):
					ports[portal] = true
					exits.append(Vector3(q.x+.5,q.z+.4,q.y+.5))
			if other & SHUT:
				continue
			reached[q] = depth+1
			queue.append(q)
	enclosed = bounded and cursor == queue.size() and not outdoors and not (start & SHUT)
	portals.build(self,classified)
	# A window admits light, but a separate flood excludes it from air exchange.
	queue = [eye]
	ventilated[eye] = start
	cursor = 0
	while cursor < queue.size():
		var at := queue[cursor]
		cursor += 1
		var flags := flags_at(map,entities,at)
		if flags & (SHUT|GLASS):
			continue
		if at.distance_squared_to(eye)<=16 and not flags&GRILLE:
			near_cells.append(at)
		for d: Vector3i in STEPS:
			var q := at+d
			if ventilated.has(q) or not reached.has(q):
				continue
			if d.z<0 and not flags&SHAFT:
				continue
			var other := flags_at(map,entities,q)
			if other & (GLASS|SHUT) or (d.z>0 and not other&SHAFT):
				continue
			ventilated[q] = other
			queue.append(q)


func accessible(p: Vector3) -> bool:
	return reached.has(Vector3i(floori(p.x),floori(p.z),floori(p.y)))


# Keep predicted requests on known routes. A straight-line lookahead must
# stop at an obstruction even when there is a long route around it.
func predict(origin: Vector3, motion: Vector3) -> Vector3:
	var last := origin
	var steps := ceili(motion.length()*4.0)
	for i in range(1,steps+1):
		var p := origin+motion*(float(i)/steps)
		if not accessible(p):
			break
		last = p
	return last


# Place occluders strictly inside solid stone. A missing page, door, window,
# curved trunk or ramp never contributes a rectangular occluder.
static func occluder(map, key: Vector3i, section: Node3D) -> void:
	var vertices := PackedVector3Array()
	var indices := PackedInt32Array()
	var cells: PackedInt32Array = map.blocks[key]
	for i in 256:
		var id := cells[i]&65535
		if not id or id>=map.brushes.tiles.size():
			continue
		var tile: Array = map.brushes.tiles[id]
		if tile[0] not in ["WALL","FLOOR"] or tile[1] != "CONSTRUCTION":
			continue
		var c := Vector3(key.x*16+(i&15)+.5,key.z,key.y*16+(i>>4)+.5)
		var planes := [[c-Vector3.UP*.119,Vector3.RIGHT*.47,Vector3.BACK*.47]]
		if tile[0]=="WALL":
			for u: Vector3 in [Vector3.RIGHT,Vector3.BACK]:
				planes.append([c+Vector3.UP*.29,u*.48,Vector3.UP*.44])
		for plane in planes:
			var origin: Vector3 = plane[0]
			var u: Vector3 = plane[1]
			var v: Vector3 = plane[2]
			var n := vertices.size()
			vertices.append_array(PackedVector3Array([origin-u-v,origin-u+v,origin+u+v,origin+u-v]))
			indices.append_array(PackedInt32Array([n,n+1,n+2,n,n+2,n+3]))
	if vertices.is_empty():
		return
	var resource := ArrayOccluder3D.new()
	resource.set_arrays(vertices,indices)
	var node := OccluderInstance3D.new()
	node.occluder = resource
	section.add_child(node)
