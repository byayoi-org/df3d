extends "res://scripts/buildings/mesh.gd"

const Fixtures = preload("res://scripts/fixture_catalog.gd")

# Same scale as the furniture. X runs along a wall and +Z points out of it.
const PARTS := ["plinth", "coping", "belt", "soffit", "return", "corbel",
	"corner", "pier", "reveal", "fillet", "end", "joint", "chip", "stud"]
# +Z rotated around +Y by successive quarter turns, in DF coordinates.
const NORMALS := [Vector3i.UP, Vector3i.RIGHT, Vector3i.DOWN, Vector3i.LEFT]
const EMPTY := ["", "EMPTY", "ENDLESS_PIT"]
const GRADE := ["FLOOR", "SHRUB", "PEBBLES", "SAPLING"]
const Ramps = preload("res://scripts/ramps.gd")
const M = preload("res://scripts/brushes.gd").Mat
const DRAIN := 1 << 11
enum Work { HEWN, POLISHED, ASHLAR, DRY, FIRED, TIMBER, JOINED, STRAPPED, FUNGAL }
const PROFILES := [
	[.61,.49,.44,.52], [.42,.68,.47,.72], [1.,1.,1.,1.],
	[1.05,.61,.54,1.25], [.78,.83,.86,.81], [1.18,1.27,1.62,1.38],
	[.92,1.14,1.21,1.25],[1.12,1.08,1.1,1.04],[1.31,.87,1.56,1.13]]
const DOORS := Fixtures.REVEALS
var quad_start := -4
var across_face := Vector4.ZERO


static func pieces() -> Array:
	var names := PARTS.duplicate()
	for craft in PROFILES.size():
		for variant in 4:
			names.append("field_%d_%d"%[craft,variant])
			names.append("lintel_%d_%d"%[craft,variant])
	return names


# The voxel shader projects stone in world space. Use positive U to
# measure each quad's short side in pixels, including the narrow chamfers.
func quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> void:
	quad_start = count
	across_face = Vector4(0,1,1,0) if a.distance_squared_to(b)<a.distance_squared_to(d) else Vector4(0,0,1,1)
	super.quad(a,b,c,d)


func vertex(p: Vector3) -> void:
	var i := count-quad_start
	tool.set_uv(Vector2(across_face[i] if i<4 else 0.,1.))
	tool.set_uv2(Vector2.ZERO)
	parts.append(part_code)
	tool.add_vertex(p*.01)
	count += 1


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
		"fillet":
			box(Vector3(0,.21,0),Vector3(100,.56,4.1),BODY,.12)
		"end":
			box(Vector3(0,4,.2),Vector3(6,8,5),BODY,.38)
			box(Vector3(0,8,.2),Vector3(8,2,6),BODY,.26)
		"joint":
			beam(Vector3(-16,0,1),Vector3(0,16,1),4,4,BODY,.45)
		"chip":
			oval(Vector3(0,1.8,0),Vector3(4.8,2.4,2.3),BODY,7,Basis(Y,.53))
		"stud":
			box(Vector3(0,50,1),Vector3(9,100,8),BODY,.38)
			for h in [7,93]:
				box(Vector3(0,h,1),Vector3(10,4,9),BODY,.27)
		_:
			var fields := key.trim_prefix("stone_").split("_")
			match fields[0]:
				"field": field(int(fields[1]),int(fields[2]))
				"lintel": lintel(int(fields[1]),int(fields[2]))
				_: return false
	return true


# All heads meet both jambs at ±.42 and have a clear lower edge.
# The door leaf and its decoration have their own transform.
func lintel(craft: int, variant: int) -> void:
	var lip := 1.2+.42*variant
	if craft==Work.FUNGAL:
		for j in 3:
			rod(Vector3(-50,3.1+j*3.,-9+j*9.),Vector3(50,3.1+j*3.,-9+j*9.),4.6,BODY,16)
		for s in BOTH:
			rim(Vector3(37*s,6.,0),X,14,2.,4.,TRIM)
	elif craft in [Work.TIMBER,Work.JOINED,Work.STRAPPED]:
		box(Y*6.8,Vector3(100,10.4,28),BODY,.54)
		for s in BOTH:
			box(Vector3(42*s,1.7,0),Vector3(15,3.4,33),TRIM,.48)
			box(Vector3((27+variant*4)*s,6.5,0),Vector3(3,10.6,30),BODY,.26)
			rod(Vector3(42*s,6,-15),Vector3(42*s,6,15),1.1,TRIM,8)
			if craft!=Work.TIMBER:
				box(Vector3(s*33,6.,0),Vector3(4 if craft==Work.STRAPPED else 2,12,33),DARK)
	elif craft in [Work.ASHLAR,Work.FIRED]:
		var stone_count := (9 if craft==Work.FIRED else 5)+2*(variant&1)
		var width := 100./stone_count
		for i in stone_count:
			var x := width*(i+.5)-50.
			var shoulder := absf(x)*.039 if variant&2 else 0.
			var depth := 31.+(lip*2. if i==(stone_count>>1) else 0.)
			box(Vector3(x,6.-shoulder*.5,0),Vector3(width-.16,11.8-shoulder,depth),BODY,.43)
		box(Y*11.1,Vector3(100,1.8,33.+lip),TRIM,.27)
	elif craft==Work.DRY:
		box(Vector3(0,3,0),Vector3(100,6,33),BODY,.75)
		var joint := -16.+variant*11.
		for s in BOTH:
			var width: float = 50.-s*joint
			box(Vector3(joint+s*width*.5,9,0),Vector3(width-.29,6,32.+lip*s),BODY,.42)
	else:
		box(Y*6,Vector3(100,12,31),BODY,.54 if craft==Work.POLISHED else 1.42)
		for s in BOTH:
			if craft==Work.POLISHED:
				box(Vector3(0,10,15.5*s),Vector3(99,lip,2),TRIM,.24)
				box(Vector3(0,3,15.5*s),Vector3(93,1,1),BODY,.19)
			else:
				for i in 3+variant:
					var x := (i+1)*100./(4+variant)-50.
					box(Vector3(x,5+2*sin(x),15.4*s),Vector3(11,4,.9),BODY,.34,Basis(Z,sin(x)*.22))


# A fitted piece already has its own joints. Keep the tiled mortar and
# plank gaps on the solid brushes used outside the detail range.
static func piece_layers(top_layer: int, side: int) -> Vector2i:
	if side == M.MASONRY or side == M.BRICK:
		return Vector2i(M.DRESSED,M.DRESSED)
	if side == M.PLANK:
		return Vector2i(top_layer,top_layer)
	return Vector2i(top_layer,side)


static func head(map, batch, at: Vector3i) -> void:
	var roof := at+Vector3i.BACK
	if not map.known(roof) or not map.has_floor_slab(roof.x,roof.y,roof.z):
		return
	var tile: Array = map.tile_info(roof.x,roof.y,roof.z)
	if tile[1] in ["TREE","ROOT","MUSHROOM"]:
		return
	var turn := int(shape(map,at+Vector3i.UP)=="WALL" and shape(map,at+Vector3i.DOWN)=="WALL")
	var side := Vector3i.UP if turn else Vector3i.RIGHT
	var supported := shape(map,at+side)=="WALL" and shape(map,at-side)=="WALL"
	var craft := technique(map,roof)
	var phase := posmod(at.x*3+at.y+at.z*7,4)
	if not supported:
		phase &= 1
	var y: float = 1.-map.SLAB_DEPTH
	var material: Dictionary = map.material_at(roof.x,roof.y,roof.z)
	batch.use_material(material)
	var p := Vector3(at.x+.5,at.z+.68,at.y+.5)
	var pair: Vector2i = material.get("built" if tile[1]=="CONSTRUCTION" else "natural",Vector2i(map.M.ROCK,map.M.CAVE))
	pair = piece_layers(pair.x,pair.y)
	batch.put("stone_lintel_%d_%d"%[craft,phase],p,Vector3(1,(y-.68)/.12,1),pair.x,pair.y,1,map.SECTION_CAP if at.z==map.upper else 0,turn)
	batch.use_material({})


func field(craft: int, variant: int) -> void:
	# A recessed face closes the joints over the patterned core. Keep it
	# inside the thinnest course and share it between both mesh LODs.
	surface(DARK,X)
	quad(Vector3(-50,0,.15),Vector3(-50,100,.15),Vector3(50,100,.15),Vector3(50,0,.15))
	if craft in [Work.HEWN,Work.POLISHED]:
		if craft==Work.HEWN:
			for k in 6:
				var h := 10.+k*15.
				beam(Vector3(-34+variant,h,.24),Vector3(33,h+4.,.31),.52,.53,BODY,.08)
		return
	if level>=4:
		return
	if craft==Work.FUNGAL:
		for i in 8:
			var base := Vector3(i*12.5-43.75,0,.35)
			rod(base,base+Y*100.,2.3+sin(i+variant)*.63,BODY,12,1.8)
		for h in [9,64,92]:
			box(Y*h,Vector3(100,2,.92),TRIM)
		return
	if craft in [Work.JOINED,Work.STRAPPED]:
		for j in 4:
			box(Vector3(j*25-37.5,50,0),Vector3(24.65,98,1.75),BODY,.32)
		for side in BOTH:
			for j in 2:
				box(Vector3(0,50+side*(46-7*j),1.),Vector3(100,4,2),TRIM,.4)
			for j in 3:
				var p := Vector3((j-1)*32,50+side*19,1.5)
				box(p,Vector3(30,29,1.6),BODY,.42)
				if craft==Work.STRAPPED:
					box(p,Vector3(4,39,2.5),IRON)
					for k in BOTH:
						stud(p+Y*k*13+Z,1.1,BRASS)
				else:
					box(p,Vector3(17,17,2),TRIM,.46,Basis(Z,.785398))
		return
	if craft==Work.TIMBER:
		for i in 7:
			box(Vector3(0,(i+.5)*100/7.,.32),Vector3(100,14.15,1.8),BODY,.32)
		var sign_x := 1 if variant&1 else -1
		beam(Vector3(-44*sign_x,8,1.2),Vector3(44*sign_x,92,1.2),2.3,6.5,BODY)
		if variant&2:
			beam(Vector3(42*sign_x,8,1.2),Vector3(0,47,1.2),2.3,6.5,BODY)
		return
	var rows := 13 if craft==Work.FIRED else (11 if craft==Work.DRY else 9)
	var height := 100./rows
	var y := 0.
	for i in rows:
		var end_y := height*(i+1)
		if craft==Work.DRY and i<rows-1:
			end_y += 1.04*sin(i*2.7)
		var stone_count := 6 if craft==Work.FIRED else 4+((i+variant)&1)
		var x := -50.
		for j in stone_count:
			# Redistribute the remainder across every remaining stone.
			var width := (50.-x)/(stone_count-j)
			if j<stone_count-1:
				width = clampf(width+sin(variant*3.2+i*5.3+j*1.7)*2.6,
					maxf(14.1,50.-x-(stone_count-j-1)*32.8),minf(32.8,50.-x-(stone_count-j-1)*14.1))
			var joint := .36 if craft==Work.DRY else .19
			var lip := .98+(.42 if craft==Work.DRY else .15)*sin(3.1*x+i*2.41)
			box(Vector3(x+width*.5,(end_y+y)*.5,-.15),Vector3(width-joint,end_y-y-joint,lip*2),BODY,.29)
			x += width
		y = end_y


static func shape(map, at: Vector3i) -> String:
	return map.tile_info(at.x,at.y,at.z)[0]


static func technique(map, at: Vector3i) -> int:
	var tile: Array = map.tile_info(at.x,at.y,at.z)
	if tile[1]!="CONSTRUCTION":
		return Work.POLISHED if tile.size()>2 and tile[2]=="SMOOTH" else Work.HEWN
	var source: Dictionary = map.material_at(at.x,at.y,at.z)
	var material_family: int = source.get("family",map.Family.STONE)
	if material_family==map.Family.METAL:
		return Work.STRAPPED
	if material_family==map.Family.WOOD:
		var token: String = source.get("source","")
		for fungus in ["TOWER_CAP","FUNGIWOOD","BLACK_CAP","GOBLIN_CAP","SPORE_TREE","NETHER_CAP","TUNNEL_TUBE"]:
			if fungus in token:
				return Work.FUNGAL
		return Work.JOINED if map.venues.formal(at) else Work.TIMBER
	if material_family==map.Family.CLAY:
		return Work.FIRED
	if material_family==map.Family.BEDDED:
		return Work.DRY
	return Work.ASHLAR


# Coordinates on the outward-facing plane. Trim, crown and apron each
# subtract only the intervals intersecting their own vertical extent.
static func exclusions(map, at: Vector3i, i: int, origin: Vector3, tangent: Vector3, n: Vector3) -> Array[Rect2]:
	var out: Array[Rect2] = []
	var q: Vector3i = at+NORMALS[i]
	if map.engravings.on_wall(at,NORMALS[i]):
		out.append(Rect2(-.494,.076,.988,.63))
	if map.building_tiles.get(q,"") in DOORS:
		out.append(Rect2(-.5,-.24,1.,.925))
	var page := Vector3i(q.x>>3,q.y>>3,q.z)
	for bounds: AABB in map.fittings.get(page,[]):
		var delta := bounds.get_center()-origin
		var size := bounds.size*.5
		if absf(delta.dot(n))>size.dot(n.abs())+.068:
			continue
		var r := size.dot(tangent.abs())+.024
		var x := delta.dot(tangent)
		if absf(x)<.5+r:
			out.append(Rect2(x-r,delta.y-size.y-.018,r*2.,bounds.size.y+.036))
	return out


static func segments(cuts: Array[Rect2], low: float, high: float, a := -.5, b := .5) -> Array[Vector2]:
	var spans: Array[Vector2] = [Vector2(a,b)]
	for rect in cuts:
		if rect.position.y>=high or rect.end.y<=low:
			continue
		for j in range(spans.size()-1,-1,-1):
			var s := spans[j]
			if rect.end.x<=s.x or rect.position.x>=s.y:
				continue
			spans.remove_at(j)
			if rect.position.x>s.x+.026:
				spans.append(Vector2(s.x,rect.position.x))
			if rect.end.x<s.y-.026:
				spans.append(Vector2(rect.end.x,s.y))
	return spans


static func band(batch, key: String, cuts: Array[Rect2], origin: Vector3, i: int, mat: int, side: int,
		h: float, low: float, high: float, depth: float, a := -.5, b := .5, height := 1.) -> void:
	var tangent := X.rotated(Y,i*PI*.5)
	for s in segments(cuts,h+low*height,h+high*height,a,b):
		var p := origin+tangent*((s.x+s.y)*.5)+Y*h
		batch.put("stone_"+key,p,Vector3(s.y-s.x,height,depth),mat,side,1,0,i)


static func stepped_foot(map,batch,q: Vector3i,origin: Vector3,i: int,top: float,mat: int,side: int,cuts: Array[Rect2],depth: float) -> void:
	var profile: int = map.ramp_profile(q.x,q.y,q.z)&15 if Ramps.built(map.tile_info(q.x,q.y,q.z)) else Ramps.EDGE[map.climb(q.x,q.y,q.z)]
	var center := Vector3(q.x,q.z,q.y)
	var tangent := X.rotated(Y,i*PI*.5)
	for step in 8:
		var x := step*.125-.5
		var grade := Ramps.height(profile,origin+tangent*(x+.0625)-center)
		if grade+.065<top:
			band(batch,"plinth",cuts,origin,i,mat,side,grade-.054,-.01,.13,depth,x,x+.125,minf(1.,(top-grade+.054)/.13))


static func place(map, batch, at: Vector3i, wall: bool, mat: int, side: int, height: float) -> void:
	var layers := piece_layers(mat,side)
	mat = layers.x
	side = layers.y
	var craft := technique(map,at)
	var profile: Array = PROFILES[craft]
	var p := Vector3(at.x+.5,at.z,at.y+.5)
	var above := at+Vector3i.BACK
	var below := at+Vector3i.FORWARD
	var crown: bool = wall and map.known(above) and shape(map,above) in EMPTY and not map.building_tiles.has(above)
	var soffit: bool = at.z>map.lower and map.known(below) and not map.building_tiles.has(below) and (
		shape(map,below) in EMPTY or shape(map,below) in GRADE)
	var bottom: Vector3 = p-Y*map.SLAB_DEPTH
	var edges := 0
	var front := 0
	var corner_mask := 0
	var tops := Vector4.ONE*height
	for i in 4:
		var d: Vector3i = NORMALS[i]
		var q := at+d
		if not map.known(q):
			continue
		var n := Vector3(d.x,0,d.y)
		var origin := p+n*.5
		var t: Vector3i = NORMALS[(i+1)%4]
		var tangent := Vector3(t.x,0,t.y)
		var floor_shape := shape(map,q)
		if soffit and map.known(below+d) and shape(map,below+d)=="WALL":
			batch.put("stone_corbel",bottom+n*.5,Vector3(1,1,profile[3]),mat,side,1,0,(i+2)%4)
		if floor_shape not in EMPTY and floor_shape not in GRADE and floor_shape!="RAMP" and not floor_shape.begins_with("STAIR"):
			continue
		var cuts := exclusions(map,at,i,origin,tangent,n)
		if floor_shape in EMPTY:
			edges |= 1<<i
			if soffit:
				band(batch,"return",cuts,origin,i,mat,side,-map.SLAB_DEPTH,-.035,.05,profile[1])
		if not wall:
			if floor_shape=="FLOOR" and not map.engravings.faces.has(Vector4i(at.x,at.y,at.z,0)):
				var neighbour := technique(map,q)
				if neighbour!=craft and (at<q or neighbour<Work.ASHLAR):
					band(batch,"fillet",cuts,origin,i,mat,side,0.,0.,.005,profile[1])
			continue
		# Trim faces the walkable cell. Its ceiling may be lower than the
		# top of the solid wall, especially at the edge of a cut passage.
		var roof := q+Vector3i.BACK
		var covered: bool = roof.z<=map.upper and (map.has_floor_slab(roof.x,roof.y,roof.z) or map.unexplored.contains(roof.x,roof.y,roof.z))
		var top := minf(height,1.-map.SLAB_DEPTH) if covered else height
		tops[i] = top
		var grounded := floor_shape in GRADE
		var start := 0. if grounded or floor_shape=="RAMP" else -float(map.SLAB_DEPTH)
		var along := at.x if i%2==0 else at.y
		var cross_coord := at.y if i%2==0 else at.x
		var phase := posmod(along+cross_coord*3+at.z,4)
		front |= 1<<i
		if not segments(cuts,start,top,.42,.5).is_empty():
			corner_mask |= 1<<i
		var ys := PackedFloat32Array([start,top])
		for cut in cuts:
			ys.append(clampf(cut.position.y,start,top))
			ys.append(clampf(cut.end.y,start,top))
		ys.sort()
		for k in range(1,ys.size()):
			var h := ys[k]-ys[k-1]
			if h<.045:
				continue
			for span in segments(cuts,ys[k-1]+.0001,ys[k]-.0001):
				var pos := origin+Y*ys[k-1]+tangent*((span.x+span.y)*.5)
				var width := span.y-span.x
				if width<.16 or h<.25:
					batch.put("stone_belt",pos+Y*h*.5,Vector3(width,h/.06,.37),mat,side,1,0,i)
				else:
					batch.put("stone_field_%d_%d"%[craft,phase],pos,Vector3(width,h,1),mat,side,1,DRAIN if crown and not covered else 0,i)
		if grounded:
			band(batch,"plinth",cuts,origin,i,mat,side,0.,-.01,.13,profile[0])
		elif floor_shape=="RAMP":
			stepped_foot(map,batch,q,origin,i,top,mat,side,cuts,profile[0])
		if crown and not covered:
			band(batch,"coping",cuts,origin,i,mat,side,top,-.05,.018,profile[1])
		elif at.z<map.upper and map.known(above) and shape(map,above)=="FLOOR" and map.known(q+Vector3i.BACK) and shape(map,q+Vector3i.BACK) in EMPTY:
			band(batch,"belt",cuts,origin,i,mat,side,top,-.03,.03,profile[1])
		if floor_shape=="RAMP":
			continue
		var ends := 0
		for s in BOTH:
			var adjacent: Vector3i = at+t*s
			if not map.known(adjacent):
				continue
			if shape(map,adjacent)=="WALL" and technique(map,adjacent)==craft and map.known(adjacent+d) and shape(map,adjacent+d)!="WALL":
				continue
			ends += 1
			var opening: bool = map.building_tiles.get(adjacent,"") in DOORS or map.building_tiles.get(q,"") in DOORS
			var pos: Vector3 = origin+tangent*(.46*s)
			if not segments(cuts,start,top,.46*s-.035,.46*s+.035).is_empty():
				batch.put("stone_reveal" if opening else "stone_end",pos,Vector3(1,top if opening else 1.,profile[2]),mat,side,1,0,i)
		if ends==0 and posmod(along+cross_coord,map.venues.period(at,i))==0 and not segments(cuts,start,top,-.05,.05).is_empty():
			batch.put("stone_stud" if craft in [Work.TIMBER,Work.JOINED,Work.FUNGAL] else "stone_pier",origin+Y*start,Vector3(1,top-start,profile[2]),mat,side,1,0,i)
			if craft==Work.TIMBER and top>.45:
				batch.put("stone_joint",origin+Y*(top-.17),Vector3.ONE,mat,side,1,0,i)
	if soffit:
		batch.put("stone_soffit",bottom,Vector3.ONE,mat,side,1,0,int((edges&10)!=0 and (edges&5)==0))
	for i in 4:
		if corner_mask&(1<<i) and front&(1<<((i+1)%4)):
			var corner: Vector3i = NORMALS[i]+NORMALS[(i+1)%4]
			if map.known(at+corner) and shape(map,at+corner)!="WALL" and not map.building_tiles.has(at+corner):
				var key := "stone_stud" if craft in [Work.TIMBER,Work.JOINED,Work.FUNGAL] else "stone_corner"
				var corner_height := minf(tops[i],tops[(i+1)%4])
				batch.put(key,p+Vector3(corner.x,0,corner.y)*.5,Vector3(1,corner_height,1),mat,side,1,0,i)
