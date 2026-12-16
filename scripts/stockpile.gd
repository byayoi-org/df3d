extends RefCounted

# Plane polygons are projected from the installed host, in tiles relative to its origin.
const FLAT := ["building_loose_sheet","building_loose_block","building_loose_book","building_loose_ingot","crate","building_box","building_coffin","building_slab","cloth","building_loose_coin"]
const SIZE := {
	"building_loose_meal":Vector3(.086,.036,.086),"building_loose_plate":Vector3(.099,.017,.099),
	"building_loose_egg":Vector3(.018,.016,.024),"building_loose_cheese":Vector3(.082,.037,.082),
	"building_loose_fish":Vector3(.134,.043,.067),"building_loose_fillet":Vector3(.096,.021,.048),
	"building_loose_meat":Vector3(.108,.037,.077),
	"goblet":Vector3(.067,.089,.067),"building_loose_earring":Vector3(.023,.014,.033),
	"building_loose_ring":Vector3(.019,.009,.019),"building_loose_bracelet":Vector3(.037,.021,.037),
	"building_loose_sheet":Vector3(.112,.01,.161),"building_loose_book":Vector3(.106,.048,.144),
	"seeds":Vector3(.094,.05,.092),"building_loose_coin":Vector3(.026,.013,.026),
	"building_loose_thread":Vector3(.055,.044,.044),"building_loose_gem":Vector3(.051,.041,.051),
	"building_loose_rough":Vector3(.07,.062,.068),"building_loose_gloves":Vector3(.101,.046,.099),
	"building_loose_bottle":Vector3(.083,.132,.083),"building_loose_jug":Vector3(.14,.17,.15),
	"building_loose_flask":Vector3(.078,.108,.063),"building_loose_jar":Vector3(.105,.142,.11),
	"building_loose_bucket":Vector3(.156,.18,.142),"building_loose_ingot":Vector3(.141,.071,.085),
	"building_loose_block":Vector3(.27,.18,.17),"building_loose_branch":Vector3(.18,.109,.55),
	"wood":Vector3(.346,.246,.835),"outcrop":Vector3(.387,.31,.41),"pebbles":Vector3(.18,.12,.18),
	"barrel":Vector3(.29,.36,.29),"crate":Vector3(.36,.297,.31),"building_box":Vector3(.32,.24,.29),
	"bag":Vector3(.244,.27,.23),"building_loose_backpack":Vector3(.19,.235,.19),
	"cloth":Vector3(.19,.106,.19),"building_loose_powder":Vector3(.129,.167,.129),
	"building_loose_pants":Vector3(.17,.09,.203),"building_loose_hide":Vector3(.224,.117,.199),
	"anvil":Vector3(.31,.149,.196)
}
var supports := []
var occupied := []
var restrictions: Array[AABB] = []
var ceiling := .747
var seed_key := 0
var origin := Vector3.ZERO
var map
var floor_only := false
var shelf := false
var denied := {}


func bind(terrain, at: Vector3i, host: Variant, center: Vector3, bearing := [], fittings := []) -> void:
	map = terrain
	origin = center
	seed_key = hash([map.brushes.world_seed,host])
	for y in range(-1,2):
		for x in range(-1,2):
			var cell := at+Vector3i(x,y,0)
			if map.venues.blocked.has(cell):
				restrictions.append(map.venues.blocked[cell])
	if bearing.is_empty():
		floor_only = true
		var info: Array = map.tile_info(at.x,at.y,at.z)
		if not map.known(at) or info[0] in ["WALL","EMPTY","RAMP","RAMP_TOP"] or info[0].begins_with("STAIR"):
			return
		var tile := AABB(origin-Vector3(.5,0,.5),Vector3(1.,ceiling,1.))
		for box: AABB in fittings:
			if box.intersects(tile):
				restrictions.append(box)
		add_plane(Rect2(-.467,-.467,.934,.934),0.,ceiling,2,16,0)
		return
	var pose: Transform3D = bearing[1]
	shelf = bearing[2]=="building_bookcase"
	for face: Dictionary in bearing[0]:
		var normal := pose.basis.inverse().transposed()*Vector3(face.plane[0],face.plane[1],face.plane[2])
		if normal.normalized().dot(Vector3.UP)<.995:
			continue
		var front := pose.basis*Vector3(face.front[0],face.front[1],face.front[2])
		var turn := posmod(roundi(atan2(front.x,front.z)*2./PI),4)
		var polygon := PackedVector2Array()
		var height := 0.
		for p: Array in face.polygon:
			var q := pose*(Vector3(p[0],face.plane[3],p[1])/3.2)
			height = q.y
			polygon.append(Vector2(q.x,q.z))
		for sweep: Dictionary in face.sweeps:
			var pivot := origin+pose*(Vector3(sweep.origin[0],sweep.origin[1],sweep.origin[2])/3.2)
			var r: float = sweep.sweep[2]*pose.basis.get_scale().abs().length()/3.2
			restrictions.append(AABB(pivot,Vector3.ZERO).grow(r))
		var bounds := Rect2(polygon[0],Vector2.ZERO)
		for corner in polygon:
			bounds = bounds.expand(corner)
		add_plane(bounds,height,minf(ceiling,height+face.clearance*pose.basis.y.length()/3.2),
			int(face.weight),int(face.slots),turn,polygon)


func add_plane(region: Rect2, y: float, top: float, load: int, slots: int, front: int, polygon := PackedVector2Array()) -> void:
	supports.append({"rect":region,"y":y,"top":top,"load":load,"slots":slots,"pitch_slots":slots,"front":front,"polygon":polygon})


func bears_load(key: String) -> bool:
	return key in FLAT


func allocate(aabb: AABB, key: String, id: int) -> Array:
	var limit: Vector3 = SIZE.get(key,Vector3(.415,.37,.417))
	if shelf:
		limit = limit.min(Vector3(.052,.13,.14))
	var scale := (limit/aabb.size).min_axis_index()
	var size := aabb.size*(limit[scale]/aabb.size[scale])
	var weight := 2 if size.x*size.z>.048 or key in ["anvil","outcrop"] else 1
	var footprint := [size,weight]
	if denied.has(footprint):
		return []
	var best := INF
	var winner := []
	for i in supports.size():
		var plane: Dictionary = supports[i]
		var region: Rect2 = plane.rect
		var height: float = plane.y
		if plane.slots==0 or height+size.y>plane.top or weight>plane.load:
			continue
		for d in (1 if shelf else 2):
			var turn: int = (plane.front+d)&3
			var span := (Vector2(size.z,size.x) if turn&1 else Vector2(size.x,size.z))+Vector2.ONE*.004
			var columns := mini(plane.pitch_slots,floori(region.size.x/span.x))
			var rows := mini(plane.pitch_slots,floori(region.size.y/span.y))
			if not columns or not rows:
				continue
			var pitch := region.size/Vector2(columns,rows)
			var count := mini(plane.pitch_slots,columns*rows)
			for slot in count+1:
				var center := region.get_center()
				if slot<count:
					var index := (slot*columns*rows)/count
					center = region.position+pitch*(Vector2(index%columns,index/columns)+Vector2.ONE*.5)
				elif shelf:
					continue
				var box := AABB(Vector3(center.x-span.x*.5,height,center.y-span.y*.5),Vector3(span.x,size.y,span.y))
				var clearance := true
				var world_box := AABB(origin+box.position,box.size)
				for sweep in restrictions:
					if sweep.intersects(world_box):
						clearance = false
						break
				if not clearance:
					continue
				var group := .0
				for prior in occupied:
					if prior[0].intersects(box):
						clearance = false
						break
					if prior[1]==key:
						group += .12*box.get_center().distance_to(prior[0].get_center())
						if prior[2]==turn and not shelf:
							group += .018
				if not clearance:
					continue
				var contact := 0.
				for corner in [Vector2(-1,-1),Vector2(1,-1),Vector2(-1,1),Vector2.ONE]:
					var point: Vector2 = center+corner*span*.499
					var at := Vector3i(floori(origin.x+point.x),floori(origin.z+point.y),floori(origin.y))
					if map.known(at) and (plane.polygon.is_empty() or Geometry2D.is_point_in_polygon(point,plane.polygon)):
						contact += .25
				if contact<1.:
					continue
				var bias := float(hash([seed_key,i,slot,key,id])&1023)/1024.
				var offset := center.distance_squared_to(region.get_center())
				var score := height*3.+offset*(.25 if floor_only else 1.)+.026*d+group+.008*bias
				if score<best:
					best = score
					winner = [Vector3(center.x,height,center.y),limit,turn,box,plane]
	if winner.is_empty():
		denied[footprint] = true
		return []
	var placement: AABB = winner[3]
	occupied.append([placement,key,winner[2]])
	if not floor_only or winner[4].y>0.:
		winner[4].slots -= 1
	if bears_load(key):
		denied.clear()
		var support := Rect2(placement.position.x,placement.position.z,placement.size.x,placement.size.z)
		add_plane(support,placement.end.y,winner[4].top,weight,1,winner[2])
	return winner.slice(0,3)
