extends "res://scripts/room_cell.gd"

const Compiler = preload("res://scripts/scene_compiler.gd")
var exits := []
var reached := {}
var passable := {}
var near_cells := []
var center := Vector3i(-100,-100,-100)
var dirty := true
var outdoors := false
var enclosed := false
var ventilated := {}
var generation := 0
var portals = preload("res://scripts/portals.gd").new()
var fixtures := {}


func invalidate(_block: Vector3i) -> void:
	dirty = true
	portals.last.clear()


func fixture_changed(p: Vector3i, entities) -> void:
	var flags := 0
	var fixture: Array = entities.details.get(p,[])
	if not fixture.is_empty() and fixture[1]>0:
		match entities.objects[p]:
			"building_door","building_floodgate":
				flags = LEAF
				if fixture[2]&16 or entities.objects[p]=="building_floodgate":
					flags |= SHUT
			"building_hatch": flags = 128 if fixture[2]&16 else 0
			"building_window_glass","building_window_gemstone": flags = GLASS
			"building_bars_vertical","building_grate_wall": flags = GRILLE
	fixtures[p] = flags
	dirty = true
	portals.last.clear()


func page_key(p: Vector3i) -> Vector3i:
	return Vector3i(p.x>>3,p.y>>3,p.z)


func refresh(_map, _entities, focus: Vector3) -> void:
	var eye := Vector3i(floori(focus.x),floori(focus.z),floori(focus.y))
	if not dirty and center==eye:
		return
	if not fixtures.is_empty():
		var rows := PackedInt32Array()
		for p: Vector3i in fixtures:
			rows.append_array(PackedInt32Array([p.x,p.y,p.z,fixtures[p]]))
		Compiler.submit(&"fixtures",rows.to_byte_array())
		fixtures.clear()
	dirty = false
	center = eye
	generation += 1
	exits.clear()
	near_cells.clear()
	reached.clear()
	ventilated.clear()
	passable.clear()
	portals.last.clear()
	var result := Compiler.submit(&"connect_regions",PackedInt32Array([eye.x,eye.y,eye.z]).to_byte_array()).to_int32_array()
	enclosed = bool(result[0]&1)
	outdoors = bool(result[0]&2)
	var end := 2+result[1]*3
	for i in range(2,end,3):
		exits.append(Vector3(result[i]+.5,result[i+2]+.4,result[i+1]+.5))
	exits.sort_custom(func(a: Vector3,b: Vector3): return a.distance_squared_to(focus)<b.distance_squared_to(focus))
	for i in range(end,result.size(),4):
		var flags := result[i+3]
		for y in (flags>>24)&255:
			for x in (flags>>16)&255:
				var p := Vector3i(result[i]+x,result[i+1]+y,result[i+2])
				var diff := p-eye
				if diff.x< -16 or diff.y< -16 or diff.x>=16 or diff.y>=16 or absi(diff.z)>3:
					continue
				reached[p] = true
				if flags&512:
					passable[p] = true
				if flags&256:
					ventilated[p] = flags&127
					if diff.length_squared()<=16 and not flags&GRILLE:
						near_cells.append(p)


func accessible(p: Vector3) -> bool:
	return reached.has(Vector3i(floori(p.x),floori(p.z),floori(p.y)))


# Keep predicted requests on known routes. A straight-line lookahead must
# stop at an obstruction even when there is a long route around it.
func predict(origin: Vector3, motion: Vector3) -> Vector3:
	var last := origin
	var steps := ceili(motion.length()*4.0)
	for i in range(1,steps+1):
		var p := origin+motion*(float(i)/steps)
		if not passable.has(Vector3i(floori(p.x),floori(p.z),floori(p.y))):
			break
		last = p
	return last


# Place occluders strictly inside solid stone. A missing page, door, window,
# curved trunk or ramp never contributes a rectangular occluder.
static func occluder(map, key: Vector3i, section: Node3D, quadrant: int) -> void:
	var vertices := PackedVector3Array()
	var indices := PackedInt32Array()
	var cells: PackedInt32Array = map.blocks[key]
	for local in 64:
		var i := (quadrant&1)*8+(quadrant>>1)*128+(local&7)+(local>>3)*16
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
