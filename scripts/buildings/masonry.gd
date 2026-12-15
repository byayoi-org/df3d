extends "res://scripts/buildings/mesh.gd"

# Same scale as the furniture. X runs along a wall and +Z points out of it.
const PARTS := ["plinth", "coping", "belt", "soffit", "return", "corbel",
	"corner", "pier", "lintel", "ashlar_a", "ashlar_b", "reveal"]
# +Z rotated around +Y by successive quarter turns, in DF coordinates.
const NORMALS := [Vector3i.UP, Vector3i.RIGHT, Vector3i.DOWN, Vector3i.LEFT]
const EMPTY := ["", "EMPTY", "ENDLESS_PIT"]
const GRADE := ["FLOOR", "SHRUB", "PEBBLES", "SAPLING"]
const Ramps = preload("res://scripts/ramps.gd")
const DRAIN := 1 << 11


static func initialize(library) -> void:
	var library_model := load("res://scripts/buildings/masonry.gd") as GDScript
	for part in PARTS:
		var model = library_model.new()
		model.draw(part)
		library.meshes["stone_" + part] = model.finish("stone_" + part, library.shader)


# Successive horizontal sections form a closed, weathered moulding.
func sweep(profile: Array, half := 50.0) -> void:
	surface(BODY, X)
	var previous := PackedVector3Array()
	for section: Vector3 in profile:
		var depth := (section.z-section.y)*.5
		var ring := corners(Vector3(0, section.x, section.y+depth),
			Vector3(half, 0, depth), minf(depth*.45, .46), Basis.IDENTITY)
		if previous.is_empty():
			cap(ring,-Y,false)
		else:
			sides(previous,ring)
		previous = ring
	cap(previous,Y,true)


func draw(key: String) -> bool:
	match key.trim_prefix("stone_"):
		"plinth":
			sweep([Vector3(-1,-2,3.5), Vector3(2,-2,3.5), Vector3(3,-2,2.9),
				Vector3(10,-2,2.9), Vector3(11.4,-2,3.2), Vector3(13,-2,.4)])
		"coping":
			sweep([Vector3(-5,-3,1.1),Vector3(-4,-3,2.6),Vector3(-3.2,-3,2.6),
				Vector3(-2.9,-3,2.1),Vector3(-2.5,-3,2.7),Vector3(.45,-3,2.7),
				Vector3(1.1,-3,2.05),Vector3(1.8,-3,-2.75)])
		"belt":
			sweep([Vector3(-3,-1,.5), Vector3(-1,-1,2.4), Vector3(2,-1,2.4), Vector3(3,-1,.3)])
		"return":
			sweep([Vector3(-3.5,-7,1),Vector3(-2.7,-8,1.9),Vector3(-1.1,-8,1.9),
				Vector3(0,-8,2.5),Vector3(4,-8,2.5),Vector3(5,-8,.2)])
		"corbel":
			sweep([Vector3(-19,-2,1),Vector3(-16,-2,4),Vector3(-14,-2,4),
				Vector3(-12,-2,6),Vector3(-10,-2,9),Vector3(-8,-2,13),
				Vector3(-6,-2,14),Vector3(-5,-2,14)], 6.8)
			box(Vector3(0,-3.1,7.8),Vector3(17,4.8,19),BODY,.8)
			box(Vector3(0,-.25,8),Vector3(19,1.8,21),BODY,.45)
		"soffit":
			for i in 4:
				box(Vector3(0,-.2-.12*(i%2),i*25-37.5), Vector3(99.94,2.5,24.91),BODY,.47)
		"pier":
			for i in 5:
				box(Vector3(0,10+i*20,1),Vector3(10,19.89,5.4),BODY,.58)
			box(Vector3(0,95,1.5),Vector3(13,6,6),BODY,.48)
		"corner":
			for i in 6:
				var a := 22.0 if i%2 == 0 else 12.0
				var b := 34-a
				box(Vector3(2.8-a*.5,(i+.5)*100/6,2.8-b*.5),Vector3(a,16.54,b),BODY,.6)
		"reveal":
			for i in 5:
				box(Vector3(0,10+i*20,.25),Vector3(5.8,19.87,2.8),BODY,.32)
		"lintel":
			for i in 5:
				box(Vector3((i-2)*20,6,0),Vector3(19.93,12,33),BODY,.55)
			box(Vector3(0,6.4,0),Vector3(13,13.8,34),BODY,.65)
		"ashlar_a","ashlar_b":
			var phase := int(key.ends_with("_b"))
			for i in 6:
				var lo := -50.0
				var hi := 19.5 if (i+phase)%2 else 34.0
				while lo < 49.9:
					var end := minf(50,lo+hi)
					if end > 42:
						end = 50
					var proud := .76 + .11*sin(3.1*lo + i*2.41)
					box(Vector3((end+lo)*.5, (i+.5)*100/6, -.19),
						Vector3(end-lo-.13,16.5,proud*2), BODY,.33)
					lo = end
					hi = 32.5 + 2.8*sin(i*4.1+lo)
		_:
			return false
	return true


static func shape(map, at: Vector3i) -> String:
	return map.tile_info(at.x,at.y,at.z)[0]


static func stepped_foot(map,batch,q: Vector3i,origin: Vector3,i: int,top: float,mat: int,side: int) -> void:
	var profile: int = map.ramp_profile(q.x,q.y,q.z)&15 if Ramps.built(map.tile_info(q.x,q.y,q.z)) else Ramps.EDGE[map.climb(q.x,q.y,q.z)]
	var center := Vector3(q.x,q.z,q.y)
	var tangent := Vector3.RIGHT.rotated(Y,i*PI*.5)
	for step in 8:
		var p := origin+tangent*((step+.5)/8.0-.5)
		var grade := Ramps.height(profile,p-center)
		if grade+.065>=top:
			continue
		batch.put("stone_plinth",p+Y*(grade-.054),Vector3(.125,minf(1,(top-grade+.054)/.13),1),mat,side,1,0,i)


static func place(map, batch, at: Vector3i, wall: bool, mat: int, side: int, top: float) -> void:
	var p := Vector3(at.x+.5, at.z, at.y+.5)
	var above := at + Vector3i.BACK
	var below := at + Vector3i.FORWARD
	var crown: bool = wall and map.known(above) and shape(map,above) in EMPTY and not map.building_tiles.has(above)
	var soffit: bool = at.z > map.lower and map.known(below) and not map.building_tiles.has(below) and (
		shape(map,below) in EMPTY or shape(map,below) in GRADE)
	var bottom: Vector3 = p - Y*map.SLAB_DEPTH
	var edges := 0
	var front := 0
	var lengthwise := 0
	for i in 4:
		var d: Vector3i = NORMALS[i]
		var q := at + d
		var n := Vector3(d.x,0,d.y)
		var origin := p+n*.5
		if soffit and shape(map,below+d) == "WALL" and map.tile_info(below.x+d.x,below.y+d.y,below.z)[1] == "CONSTRUCTION":
			batch.put("stone_corbel", bottom+n*.5, Vector3.ONE, mat, side, 1, 0, (i+2)%4)
		if not map.known(q) or map.building_tiles.has(q) or map.engravings.on_wall(at,d):
			continue
		var floor_shape := shape(map,q)
		if floor_shape not in EMPTY and floor_shape not in GRADE and floor_shape!="RAMP":
			continue
		if floor_shape in EMPTY:
			edges |= 1 << i
			if soffit:
				batch.put("stone_return",bottom+n*.5,Vector3.ONE,mat,side,1,0,i)
		if not wall:
			continue
		var grounded := floor_shape in GRADE
		var start := 0.0 if grounded or floor_shape=="RAMP" else -float(map.SLAB_DEPTH)
		var scale := Vector3(1,top-start,1)
		var foot := origin+Y*start
		var along := at.x if i%2 == 0 else at.y
		var across := at.y if i%2 == 0 else at.x
		front |= 1 << i
		var phase := (along+at.z+across) & 1
		batch.put("stone_ashlar_a" if phase == 0 else "stone_ashlar_b",foot,scale,mat,side,1,DRAIN if crown else 0,i)
		if grounded:
			batch.put("stone_plinth",origin,Vector3.ONE,mat,side,1,0,i)
		elif floor_shape=="RAMP":
			stepped_foot(map,batch,q,origin,i,top,mat,side)
		if crown:
			batch.put("stone_coping",origin+Y*top,Vector3.ONE,mat,side,1,0,i)
		elif shape(map,above) == "FLOOR" and at.z < map.upper and map.known(q+Vector3i.BACK) and shape(map,q+Vector3i.BACK) in EMPTY:
			batch.put("stone_belt",origin+Y*top,Vector3.ONE,mat,side,1,0,i)
		if floor_shape=="RAMP":
			continue
		var tangent: Vector3i = NORMALS[(i+1)%4]
		if shape(map,at+tangent) == "WALL" and shape(map,at-tangent) == "WALL":
			if posmod(along+across,3) == 0:
				batch.put("stone_pier",foot,scale,mat,side,1,0,i)
		elif grounded and map.known(at+2*d) and shape(map,at+2*d) == "WALL" and map.known(q+tangent) and shape(map,q+tangent) != "WALL":
			for sign_x in BOTH:
				batch.put("stone_reveal",foot+Vector3(tangent.x,0,tangent.y)*(.46*sign_x),scale,mat,side,1,0,i)
	if soffit:
		lengthwise = int((edges & 10) != 0 and (edges & 5) == 0)
		batch.put("stone_soffit",bottom,Vector3.ONE,mat,side,1,0,lengthwise)
	for i in 4:
		if not (front & (1<<i) and front & (1<<((i+1)%4))):
			continue
		var corner: Vector3i = NORMALS[i] + NORMALS[(i+1)%4]
		if map.known(at+corner) and shape(map,at+corner) != "WALL" and not map.building_tiles.has(at+corner):
			batch.put("stone_corner",p+Vector3(corner.x,0,corner.y)*.5,Vector3(1,top,1),mat,side,1,0,i)
