extends "res://scripts/room_cell.gd"

const Fixtures = preload("res://scripts/fixture_catalog.gd")

const Compiler = preload("res://scripts/scene_compiler.gd")
var exits := []
var reached := {}
var passable := {}
var route := PackedVector3Array()
var stairs := {}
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
		var kind: String = entities.fixture_at(p)
		match kind:
			"building_bridge": flags = (LEAF|SHUT) if fixture[2]&1 else 128
			"building_door","building_floodgate":
				flags = LEAF
				if fixture[2]&16 or entities.objects[p]=="building_floodgate":
					flags |= SHUT
			"building_hatch": flags = 128 if fixture[2]&16 else 0
			_ when kind in Fixtures.GLASS: flags = GLASS | (Fixtures.GEM_BIT if Fixtures.panel(kind)==6 else 0)
			"building_bars_vertical","building_grate_wall","building_grate_floor","building_bars_floor":
				flags = GRILLE | (preload("res://scripts/brushes.gd").PANELS.find(entities.objects[p])<<8)
	if flags&(GLASS|GRILLE):
		var panel: String = Fixtures.PANELS[Fixtures.panel(entities.objects[p])]
		flags |= roundi(255.*entities.terrain.brushes.open_area[panel])<<17
		if not panel.ends_with("_floor") and Fixtures.across(entities.terrain,p):
			flags |= 1<<16
		if flags&GLASS and entities.object_rows.has(fixture[0]):
			var color := Fixtures.pigment(entities,fixture[0])
			flags |= ((color.r8>>5)|((color.g8>>5)<<3)|((color.b8>>6)<<6))<<8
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
	stairs.clear()
	portals.last.clear()
	var request := PackedInt32Array([eye.x,eye.y,eye.z,0]).to_byte_array()
	request.encode_float(12,_map.brushes.open_area.stone_embrasure)
	var result := Compiler.submit(&"connect_regions",request).to_int32_array()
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
					if flags&SHAFT:
						var shape: String = _map.tile_info(p.x,p.y,p.z)[0]
						if shape in ["RAMP_TOP","STAIR_DOWN","STAIR_UPDOWN"]:
							stairs[p] = true
				if flags&256:
					ventilated[p] = flags&127
					if diff.length_squared()<=16 and not flags&GRILLE:
						near_cells.append(p)


func accessible(p: Vector3) -> bool:
	return reached.has(Vector3i(floori(p.x),floori(p.z),floori(p.y)))


# Explore directed links inside the known walkable component. The path
# itself, including corners and elevation changes, owns the page leases.
func predict(origin: Vector3, motion: Vector3) -> Vector3:
	route.clear()
	var seed_cell := Vector3i(floori(origin.x),floori(origin.z),floori(origin.y))
	if not passable.has(seed_cell):
		return origin
	var limit := clampi(ceili(motion.length()),2,32)
	var queue := [seed_cell]
	var previous := {seed_cell:seed_cell}
	var depth := {seed_cell:0}
	var best := seed_cell
	var score := 0.
	var cursor := 0
	var doors := {}
	for exit_point: Vector3 in exits:
		doors[Vector3i(floori(exit_point.x),floori(exit_point.z),floori(exit_point.y))] = true
	while cursor<queue.size() and cursor<384:
		var cell: Vector3i = queue[cursor]
		cursor += 1
		if depth[cell]>=limit:
			continue
		for step: Vector3i in STEPS:
			var q := cell+step
			if not passable.has(q) or previous.has(q):
				continue
			if step.z!=0 and not stairs.has(q if step.z>0 else cell):
				continue
			var cost: int = depth[cell]+1
			previous[q] = cell
			depth[q] = cost
			queue.append(q)
			var delta := Vector3(q.x-seed_cell.x,q.z-seed_cell.z,q.y-seed_cell.y)
			var gain := motion.length()-motion.distance_to(delta)-.12*(cost-delta.length())
			if doors.has(q):
				gain += .48
			if step.z and absf(motion.y)>.03:
				gain += .92*signf(motion.y*step.z)
			if gain>score:
				score = gain
				best = q
	while best!=seed_cell:
		route.append(Vector3(best.x+.5,best.z+.4,best.y+.5))
		best = previous[best]
	route.reverse()
	return route[-1] if not route.is_empty() else origin
