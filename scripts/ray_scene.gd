extends RefCounted

# Retain the positions and indices at their original upload site. A turn
# never downloads a Mesh or MultiMesh from the rendering device.
const MAX_TRIANGLES := 8192
const MAX_INSTANCES := 16384
const RESERVED := 12
const VOXEL := 1
const EMITTER := 2
const HARDWARE := 4
const LEAF := 8
const MOVING := 16
const PAINTED := 32
const BRUSH := 64
const BOUNDARY := 128
const FOLIAGE := 256
const WATER := 8192
const GLASS := 16384
const MAGMA := 32768
const TILE_RADIUS := 12
var cached := {}
var previous := {}
var consumers := {}
var assembling := {}
var anchor := Vector3i(-500,-500,-500)
var revision := 0
var model_revision := -1
var last_materials := -1
var observed := []
var last_pressure := false
var instances := []
var projections := []
var interfaces := []
var dynamic := []
var performers := []
var characters := {}
var skin := preload("res://scripts/ray_skin.gd").new()
var last_motion := {}
var omitted := []
var epoch := 0


static func retain(mesh: Mesh, arrays: Array, flags := 0) -> void:
	install_geometry(mesh,prepare_geometry(arrays,flags))


static func install_geometry(mesh: Mesh, source: Array) -> void:
	var pieces: Array = mesh.get_meta(&"ray_geometry",[])
	for item: Dictionary in source:
		item.key = "%d/%d" % [mesh.get_instance_id(),pieces.size()]
		pieces.append(item)
	mesh.set_meta(&"ray_geometry",pieces)


static func prepare_geometry(arrays: Array, flags: int) -> Array:
	var positions: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX]!=null else PackedInt32Array()
	if positions.is_empty():
		return []
	if indices.is_empty():
		indices.resize(positions.size())
		for i in positions.size():
			indices[i] = i
	var pieces := []
	for start in range(0,indices.size(),MAX_TRIANGLES*3):
		var count := mini(MAX_TRIANGLES*3,indices.size()-start)
		var subset := indices if count==indices.size() else indices.slice(start,start+count)
		var points := positions
		var lookup := PackedByteArray()
		if flags & VOXEL:
			lookup = (arrays[Mesh.ARRAY_CUSTOM0] as PackedFloat32Array).to_byte_array()
		elif flags & (FOLIAGE|PAINTED):
			var paints: PackedByteArray = arrays[Mesh.ARRAY_CUSTOM0]
			var coords: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
			var cuts: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2] if flags&PAINTED else PackedVector2Array()
			lookup.resize(positions.size()*8)
			for j in positions.size():
				var paint := paints.decode_u32(4*j)
				lookup.encode_u32(8*j,paint if flags&FOLIAGE else ((paint&0xfeffffff)|(int(cuts[j].x)<<24)))
				lookup.encode_half(8*j+4,coords[j].x)
				lookup.encode_half(8*j+6,coords[j].y)
		if count!=indices.size() or positions.size()>MAX_TRIANGLES*3:
			var by_vertex := {}
			var compact := PackedByteArray()
			var stride := 16 if flags&VOXEL else 8
			subset = subset.duplicate()
			points = PackedVector3Array()
			for j in subset.size():
				var index := subset[j]
				if not by_vertex.has(index):
					by_vertex[index] = points.size()
					points.append(positions[index])
					if not lookup.is_empty():
						var offset := index*stride
						compact.append_array(lookup.slice(offset,offset+stride))
				subset[j] = by_vertex[index]
			lookup = compact
		var piece := {"vertices":points,"indices":subset,"flags":flags}
		if not lookup.is_empty():
			piece.lookup = lookup
		pieces.append(piece)
	return pieces


static func batch(mm: MultiMesh, kind: String, rows: PackedFloat32Array) -> void:
	if not mm.mesh.has_meta(&"ray_geometry"):
		return
	mm.set_meta(&"ray_batch",{"kind":kind,"rows":rows,"poses":{}})


static func hinge(mm: MultiMesh, index: int, value: Transform3D) -> void:
	if not mm.has_meta(&"ray_batch"):
		return
	var data: Dictionary = mm.get_meta(&"ray_batch")
	data.poses[index] = value


func clear() -> void:
	cached.clear()
	consumers.clear()
	previous.clear()
	characters.clear()
	last_motion.clear()
	projections = []
	observed = []
	last_materials = -1
	skin.discard()
	interfaces = []
	omitted = []
	instances = []
	dynamic = []
	performers = []
	anchor = Vector3i(-500,-500,-500)
	revision += 1
	epoch += 1


func actors(objects, focus: Vector3, pressure: bool) -> bool:
	var done := skin.take()
	if not done.is_empty() and done.epoch==epoch and not done.pieces.is_empty():
		done.slot = (int(characters.get(done.id,{}).get("slot",-1))+1)%3
		for j in done.pieces.size():
			done.pieces[j].flags = MOVING
			done.pieces[j].key = "actor/%d/%d/%d" % [done.id,done.slot,j]
		characters[done.id] = done
	var now := Time.get_ticks_msec()
	var candidates := []
	for actor in objects.actors.values():
		var node: Node3D = actor.node
		if not actor.get("casting",false) or not node.get_child_count() or not node.get_child(0) is Skeleton3D:
			continue
		var distance := node.global_position.distance_squared_to(focus)
		if not node.get_child(0).visible:
			continue
		if actor.get("locked",false):
			distance = 0.
		if distance<=float(TILE_RADIUS*TILE_RADIUS):
			candidates.append([distance,actor])
	candidates.sort_custom(func(a,b): return a[0]<b[0])
	var current := {}
	var groups := []
	var cast := []
	var next: Array = []
	var priority := -1
	for i in mini(candidates.size(),32 if pressure else 96):
		var actor: Dictionary = candidates[i][1]
		var skeleton: Skeleton3D = actor.node.get_child(0)
		var id := skeleton.get_instance_id()
		var near: bool = candidates[i][0]<9. and i<4
		var weight := roundi(actor.get("stride_weight",0.)*4.)
		var phase := roundi(actor.get("stride_phase",0.)*3.) if weight else 0
		var pose := hash([near,weight,phase if near else int(phase/3.),actor.get("stance",Vector2.ZERO),actor.gait.contacts,skeleton.get_child_count(),actor.get("appearance_revision",0)])
		var shape: Dictionary = characters.get(id,{})
		var transform := skeleton.global_transform
		var traced: bool = candidates[i][0]<(9. if pressure else 49.) and groups.size()+shape.get("pieces",[]).size()<=(4 if pressure else RESERVED)
		current[id] = [transform,shape.get("pose",-1),traced]
		if not shape.is_empty():
			for j in shape.pieces.size():
				var piece: Dictionary = shape.pieces[j]
				var row := [piece,transform,Color.WHITE,MOVING,transform.origin,["actor",id,j],transform*piece.bounds]
				cast.append(row)
				if traced:
					groups.append(row)
		if shape.get("pose",-1)!=pose:
			var age: int = now-shape.get("time",0)+(210 if near else 0)
			if age>priority:
				priority = age
				next = [skeleton,near,pose]
	if not done.is_empty():
		done.time = now
	for id in characters.keys():
		if not current.has(id):
			characters.erase(id)
	if skin.task<0 and not next.is_empty():
		skin.capture(next[0],next[1],next[2],epoch)
	if current==last_motion:
		return false
	last_motion = current
	dynamic = groups
	performers = cast
	return true


func snapshot() -> Dictionary:
	return {"revision":revision,"fixed":instances,"projected":projections,"interfaces":interfaces,"actors":dynamic,"performers":performers,"omitted":omitted}


func add_batch(group: Array, mm: MultiMesh, terrain) -> void:
	var details: Array = mm.get_meta(&"detail_batches",[])
	if not details.is_empty():
		for detail: MultiMesh in details:
			add_batch(group,detail,terrain)
		return
	var batch_data: Dictionary = mm.get_meta(&"ray_batch")
	var rows: PackedFloat32Array = batch_data.rows
	var name: String = batch_data.kind
	assembling[name] = true
	var emitter := name.begins_with("wick_")
	var brush: bool = mm.mesh.surface_get_material(0)==terrain.brushes.shader
	var identities: PackedInt64Array = mm.get_meta(&"host_slots",PackedInt64Array())
	var shapes: Array = mm.mesh.get_meta(&"ray_geometry")
	var levels: Array = mm.mesh.get_meta(&"purpose_levels",[])
	if not levels.is_empty():
		shapes = [shapes[0]]
	var bounds := mm.mesh.get_aabb()
	var center := bounds.get_center()
	for k in rows.size()>>4:
		var i := k*16
		var pose := Transform3D(Vector3(rows[i],rows[i+4],rows[i+8]),Vector3(rows[i+1],rows[i+5],rows[i+9]),
			Vector3(rows[i+2],rows[i+6],rows[i+10]),Vector3(rows[i+3],rows[i+7],rows[i+11]))
		pose = batch_data.poses.get(k,pose)
		var mat := int(rows[i+12])
		var finish := ((mat>>5)&63) | (((int(rows[i+13])>>5)&63)<<6)
		var raw: Dictionary = terrain.materials.entries.get(finish,{})
		var color: Color
		if not raw.is_empty():
			color = raw.color.srgb_to_linear()
		else:
			var tint: Vector3 = terrain.brushes.assets.diffuse.get(mat&31,Vector3(.28,.2,.13))
			color = Color(tint.x,tint.y,tint.z)
		var metal: bool = raw.get("family",-1)==terrain.Materials.Family.METAL
		var custom := rows.slice(i+12,i+16)
		for shape in shapes:
			var transform: Transform3D = pose
			var flags: int = shape.flags | (EMITTER if emitter else 0) | (HARDWARE if metal else 0)
			if brush:
				flags |= BRUSH
			if name=="glazing":
				flags |= GLASS
				if raw.is_empty():
					color = Color(.79,.88,.92)
			if name.get_slice("@",0)=="door":
				flags |= LEAF
			if flags&LEAF or name in ["hatch","building_bridge"] or name in preload("res://scripts/fixture_state.gd").SLIDING or name.begins_with("inlay_"):
				flags |= MOVING
			var shade := color
			shade.a = clampf(fmod(rows[i+14],4.)*.5,0.,1.)
			var identity := [name,identities[k]] if k<identities.size() else [mm.get_instance_id(),k]
			var id: Array = identity if not levels.is_empty() else identity+[shape.key]
			group.append([shape,transform,shade,flags,transform*center,id,transform*bounds,custom,levels])


func include_node(current: Dictionary, node: Node3D, map, node_revision: int) -> void:
	var id := node.get_instance_id()
	current[id] = node_revision
	if previous.get(id)==node_revision:
		return
	assembling = {}
	var group := []
	for water: Dictionary in node.get_meta(&"water_geometry",[]):
		group.append([water,water.transform,Color.WHITE,water.flags if water.flags else WATER,water.bounds.get_center(),water.key,water.bounds])
	for mm: MultiMesh in node.get_meta(&"ray_batches",[]):
		add_batch(group,mm,map)
	var dressing := node.get_node_or_null("Dressing")
	if dressing:
		for mm: MultiMesh in dressing.get_meta(&"scatter_casters",[]):
			add_batch(group,mm,map)
		for mm: MultiMesh in dressing.get_meta(&"ray_batches",[]):
			add_batch(group,mm,map)
	var detail := node.get_node_or_null("Detail")
	if detail:
		for mesh: Mesh in detail.get_meta(&"ray_surfaces",[]):
			var pose: Transform3D = detail.transform
			var bounds := pose*mesh.get_aabb()
			for shape in mesh.get_meta(&"ray_geometry"):
				group.append([shape,pose,Color(.25,.22,.19),shape.flags,bounds.get_center(),["surface",shape.key],bounds])
	cached[id] = group
	consumers[id] = assembling


# Trace the same exposed mask faces used by the raster pass.
func add_boundaries(map, mask: MultiMesh, center: Vector3, radius: int, tiers: Array) -> void:
	var shape: Dictionary = mask.mesh.get_meta(&"ray_geometry")[0]
	var poses: PackedFloat32Array = mask.get_meta(&"boundary_faces")
	var custom := PackedFloat32Array([map.M.ROCK,map.M.CAVE,1.,0.])
	var bounds := mask.mesh.get_aabb()
	for i in range(0,poses.size(),12):
		var p := Vector3(poses[i+3],poses[i+7],poses[i+11])
		var pose := Transform3D(Vector3(poses[i],poses[i+4],poses[i+8]),
				Vector3(poses[i+1],poses[i+5],poses[i+9]),Vector3(poses[i+2],poses[i+6],poses[i+10]),p)
		var box := pose*bounds
		var distance := center.distance_squared_to(center.clamp(box.position,box.end))
		if distance>radius*radius:
			continue
		var id := [BOUNDARY,pose]
		tiers[0 if distance<64. else 2].append([shape,pose,Color.WHITE,BRUSH|BOUNDARY,p,id,box,custom])


# Only spatial changes or an actual change of membership rebuild the list.
# The camera basis and the rasterizer's visibility flags are never keys.
func collect(viewer, focus: Vector3) -> bool:
	var map = viewer.terrain
	var objects = viewer.entities
	var cell := Vector3i(floori(focus.x/2)*2,floori(focus.z/2)*2,floori(focus.y))
	var current := {}
	var masks := []
	var pressure: bool = viewer.frame_budget.pressure
	var radius := 8 if pressure else TILE_RADIUS
	var generation := [viewer.fire_revision,map.brushes.prototypes.revision,map.ray_revision,map.unexplored.revision,objects.geometry_revision,map.brushes.bevels.stamp,map.lower,map.upper,map.materials.revision]
	if cell==anchor and pressure==last_pressure and generation==observed:
		return false
	observed = generation
	if model_revision!=map.brushes.prototypes.revision:
		var updates: Dictionary = map.brushes.prototypes.updates
		for id in consumers:
			for key in consumers[id]:
				if updates.get(key,-1)>model_revision:
					previous[id] = -1
					break
		model_revision = map.brushes.prototypes.revision
	if last_materials!=map.materials.revision:
		consumers.clear()
		previous.clear()
		cached.clear()
		anchor = Vector3i(-500,-500,-500)
		last_materials = map.materials.revision
	for z in range(maxi(cell.z-2,map.lower),mini(cell.z+3,map.upper+1)):
		var regions: Dictionary = map.unexplored.nodes.get(z,{})
		for y in range((cell.y-radius)>>4,((cell.y+1+radius)>>4)+1):
			for x in range((cell.x-radius)>>4,((cell.x+1+radius)>>4)+1):
				var key := Vector3i(x,y,z)
				var flames: Node3D = viewer.fire_meshes.get(key)
				if flames and flames.visible:
					include_node(current,flames,map,flames.get_meta(&"joint_revision"))
				var mask: MultiMeshInstance3D = regions.get(map.unexplored.region_at(Vector2i(x,y)))
				if mask and not current.has(mask.get_instance_id()):
					current[mask.get_instance_id()] = mask.multimesh.get_instance_id()
					masks.append(mask.multimesh)
				if map.ranges.has(key) and not map.waiting_for_floor.has(key):
					for part: Node3D in map.ranges[key].values():
						var child := part.get_node_or_null("Dressing")
						var stamp := int(part.get_meta(&"joint_revision",0))
						if child:
							stamp += int(child.get_meta(&"joint_revision",0))
						include_node(current,part,map,stamp)
				for i in 4:
					var page := Vector3i(x*2+(i&1),y*2+(i>>1),z)
					if not map.published(page):
						continue
					for owner in objects.owners(page):
						if not objects.stationary.has(owner):
							continue
						var host: Node3D = objects.stationary[owner]
						if not current.has(host.get_instance_id()):
							include_node(current,host,map,host.get_meta(&"joint_revision",0))
	if previous==current and anchor==cell and last_pressure==pressure:
		return false
	for id in previous:
		if not current.has(id):
			cached.erase(id)
			consumers.erase(id)
	previous = current
	anchor = cell
	revision += 1
	last_pressure = pressure
	var center := Vector3(cell.x+1,cell.z+.5,cell.y+1)
	interfaces = []
	var tiers := [[],[],[],[]]
	for mask in masks:
		add_boundaries(map,mask,center,radius,tiers)
	for group in cached.values():
		for part in group:
			if part[3]&(WATER|GLASS):
				interfaces.append(part)
				continue
			var box: AABB = part[6]
			var distance := center.distance_squared_to(center.clamp(box.position,box.end))
			if part[3]&VOXEL:
				if distance<=(radius+6.0)*(radius+6.0):
					tiers[0 if distance<64 else 2].append(part)
			elif distance<=radius*radius:
				tiers[0 if part[3]&LEAF else (1 if distance<20 else (2 if distance<56 else 3))].append(part)
	instances = []
	projections = []
	omitted = []
	for tier in tiers:
		for row: Array in tier:
			projections.append(row)
			var distance: float = (row[6] as AABB).get_center().distance_to(center)
			var tolerance := minf(.025,maxf(.001,.0036*distance)*3.2)
			if row[3]&LEAF:
				tolerance = minf(.003,tolerance)
			for piece in purpose(row,tolerance):
				if instances.size()<MAX_INSTANCES-RESERVED:
					instances.append(piece)
				else:
					omitted.append(row[6])
	return true


static func purpose(row: Array, tolerance: float) -> Array:
	if row.size()<9 or row[8].is_empty():
		return [row]
	var transform: Transform3D = row[1]
	var axis := transform.basis.get_scale().abs()
	var scale := axis[axis.max_axis_index()]
	if row[8][0][2]:
		tolerance = minf(.003,tolerance)
	var choice: Array = row[8][0][1]
	for item: Array in row[8]:
		if item[0]*scale>tolerance:
			break
		choice = item[1]
	var output := []
	for shape in choice:
		var entry := row.slice(0,8)
		entry[0] = shape
		entry[5] = [row[5],shape.key]
		output.append(entry)
	return output
