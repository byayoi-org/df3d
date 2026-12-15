extends RefCounted

# Retain the positions and indices at their original upload site. A turn
# never downloads a Mesh or MultiMesh from the rendering device.
const MAX_TRIANGLES := 32768
const MAX_INSTANCES := 16384
const RESERVED := 12
const VOXEL := 1
const EMITTER := 2
const HARDWARE := 4
const LEAF := 8
const MOVING := 16
const PAINTED := 32
const TEXTURED := 64
const CUTOUT := 128
const FINISH := 256
const ACCESSORY := 512
const FITTINGS := 1024
const UNIFORM_FINISH := 2048
const STONE := 4096
const TILE_RADIUS := 12
const FRAME := Transform3D(Basis(Vector3(0,0,1),Vector3.UP,Vector3(-1,0,0)),Vector3(-.773,0,.773))
var cached := {}
var previous := {}
var anchor := Vector3i(-500,-500,-500)
var revision := 0
var last_materials := -1
var last_pressure := false
var instances := []
var dynamic := []
var characters := {}
var skin := preload("res://scripts/ray_skin.gd").new()
var last_pose := 0
var last_motion := {}
var truncated := false
var epoch := 0


static func retain(mesh: ArrayMesh, arrays: Array, flags := 0, maps := PackedByteArray()) -> void:
	var positions: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX]!=null else PackedInt32Array()
	if positions.is_empty():
		return
	if indices.is_empty():
		indices.resize(positions.size())
		for i in positions.size():
			indices[i] = i
	var pieces: Array = mesh.get_meta(&"ray_geometry",[])
	for start in range(0,indices.size(),MAX_TRIANGLES*3):
		var count := mini(MAX_TRIANGLES*3,indices.size()-start)
		var subset := indices if count==indices.size() else indices.slice(start,start+count)
		var points := positions
		var lookup := PackedByteArray()
		if flags & TEXTURED:
			# Two native mip planes followed by UVs in the geometry's local
			# index space. The UVs can be negative or span multiple repeats.
			lookup = maps.duplicate()
			lookup.append_array((arrays[Mesh.ARRAY_TEX_UV] as PackedVector2Array).to_byte_array())
		elif flags & VOXEL:
			lookup = (arrays[Mesh.ARRAY_CUSTOM0] as PackedFloat32Array).to_byte_array()
		elif flags & PAINTED:
			lookup = arrays[Mesh.ARRAY_CUSTOM0]
		if positions.size()>MAX_TRIANGLES*3:
			var by_vertex := {}
			var compact := PackedByteArray()
			var stride := 16 if flags&VOXEL else (8 if flags&TEXTURED else 4)
			subset = subset.duplicate()
			if not lookup.is_empty():
				compact = maps.duplicate()
			points = PackedVector3Array()
			for j in subset.size():
				var index := subset[j]
				if not by_vertex.has(index):
					by_vertex[index] = points.size()
					points.append(positions[index])
					if not lookup.is_empty():
						var offset := maps.size()+index*stride
						compact.append_array(lookup.slice(offset,offset+stride))
				subset[j] = by_vertex[index]
			lookup = compact
		var key := "%d/%d" % [mesh.get_instance_id(),pieces.size()]
		var piece := {"key":key,"vertices":points,"indices":subset,"flags":flags}
		if not lookup.is_empty():
			piece.lookup = lookup
		pieces.append(piece)
	mesh.set_meta(&"ray_geometry",pieces)


static func batch(mm: MultiMesh, kind: String, rows: PackedFloat32Array) -> void:
	if not mm.mesh.has_meta(&"ray_geometry") or kind=="glazing":
		return
	mm.set_meta(&"ray_batch",{"kind":kind,"rows":rows,"poses":{},"states":{}})


static func hinge(mm: MultiMesh, index: int, value: Variant) -> void:
	if not mm.has_meta(&"ray_batch"):
		return
	var data: Dictionary = mm.get_meta(&"ray_batch")
	if value is Transform3D:
		data.poses[index] = value
	else:
		data.states[index] = value


func clear() -> void:
	cached.clear()
	previous.clear()
	characters.clear()
	last_motion.clear()
	instances = []
	dynamic = []
	anchor = Vector3i(-500,-500,-500)
	revision += 1
	epoch += 1


func actors(objects, focus: Vector3, pressure: bool) -> bool:
	var done := skin.take()
	if not done.is_empty() and done.epoch==epoch and not done.indices.is_empty():
		done.flags = MOVING
		characters[done.id] = done
	var now := Time.get_ticks_msec()
	if now-last_pose<80 and done.is_empty():
		return false
	last_pose = now
	var candidates := []
	for actor in objects.actors.values():
		var node: Node3D = actor.node
		if not node.visible or not node.get_child_count() or not node.get_child(0) is Skeleton3D:
			continue
		var distance := node.global_position.distance_squared_to(focus)
		if distance<=(9. if pressure else 49.):
			candidates.append([distance,actor])
	candidates.sort_custom(func(a,b): return a[0]<b[0])
	var current := {}
	var groups := []
	var next: Array = []
	var priority := -1
	for i in mini(candidates.size(),4 if pressure else RESERVED):
		var actor: Dictionary = candidates[i][1]
		var skeleton: Skeleton3D = actor.node.get_child(0)
		var id := skeleton.get_instance_id()
		var near: bool = candidates[i][0]<9. and i<4
		var weight := roundi(actor.get("stride_weight",0.)*4.)
		var phase := roundi(actor.get("stride_phase",0.)*3.) if weight else 0
		var pose := hash([near,weight if near else 0,phase if near else 0])
		var shape: Dictionary = characters.get(id,{})
		var transform := skeleton.global_transform
		current[id] = [transform,shape.get("pose",-1)]
		if not shape.is_empty():
			groups.append([shape,transform,Color.WHITE,MOVING,transform.origin,hash([id,shape.pose])])
		if shape.get("pose",-1)!=pose:
			var age: int = now-shape.get("time",0)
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
	return true


func snapshot() -> Dictionary:
	return {"revision":revision,"fixed":instances,"actors":dynamic,"truncated":truncated}


func add_batch(group: Array, mm: MultiMesh, terrain) -> void:
	var batch_data: Dictionary = mm.get_meta(&"ray_batch")
	var rows: PackedFloat32Array = batch_data.rows
	var name: String = batch_data.kind
	var emitter := name.begins_with("wick_") or name in ["auto_lamp_mushroom","auto_lamp_carpet"]
	var frame := name=="door"
	var shapes: Array = mm.mesh.get_meta(&"ray_geometry")
	var bounds := mm.mesh.get_aabb()
	var center := bounds.get_center()
	for k in mm.instance_count:
		var i := k*16
		var pose := Transform3D(Vector3(rows[i],rows[i+4],rows[i+8]),Vector3(rows[i+1],rows[i+5],rows[i+9]),
			Vector3(rows[i+2],rows[i+6],rows[i+10]),Vector3(rows[i+3],rows[i+7],rows[i+11]))
		pose = batch_data.poses.get(k,pose)
		var mat := int(rows[i+12])
		var finish := (mat>>5) | ((int(rows[i+13])>>5)<<6)
		var raw: Dictionary = terrain.materials.entries.get(finish,{})
		var color: Color
		if not raw.is_empty():
			color = raw.color.srgb_to_linear()
		else:
			var tint: Vector3 = terrain.brushes.assets.diffuse.get(mat&31,Vector3(.28,.2,.13))
			color = Color(tint.x,tint.y,tint.z)
		var state := int(rows[i+15])
		if state<0:
			var rgb := (-state-1)>>1
			color = Color(float(rgb>>14)/127,float((rgb>>7)&127)/127,float(rgb&127)/127).srgb_to_linear()
			state = (-state-1)&1
		var opened: bool = frame and batch_data.states.get(k,state!=0)
		var metal: bool = raw.get("family",-1)==terrain.Materials.Family.METAL
		var paint := 0
		if not raw.is_empty() or rows[i+15]<0.:
			paint |= FINISH
			if int(rows[i+13])&31:
				paint |= UNIFORM_FINISH
		if mat&31:
			paint |= STONE
		for shape in shapes:
			var transform: Transform3D = pose*FRAME if opened and shape.flags&LEAF else pose
			var flags: int = shape.flags | paint | (EMITTER if emitter else 0) | (HARDWARE if metal else 0)
			if flags&LEAF or name=="hatch" or name.begins_with("inlay_"):
				flags |= MOVING
			var shade := color
			shade.a = clampf(rows[i+14]*.5,0.,1.)
			var id := hash([mm.get_instance_id(),k,shape.key])
			group.append([shape,transform,shade,flags,transform*center,id,transform*bounds])


func gather(group: Array, node: Node3D, terrain) -> void:
	if node is MultiMeshInstance3D:
		var mm: MultiMesh = node.multimesh
		if mm and mm.has_meta(&"ray_batch"):
			add_batch(group,mm,terrain)
	elif node is MeshInstance3D:
		var mesh: Mesh = node.mesh
		if not mesh or not mesh.has_meta(&"ray_geometry"):
			return
		var pose := node.global_transform
		for shape in mesh.get_meta(&"ray_geometry"):
			group.append([shape,pose,Color(.25,.22,.19),shape.flags,pose*mesh.get_aabb().get_center(),hash(shape.key),pose*mesh.get_aabb()])
	else:
		for child in node.get_children():
			if child is Node3D and not child.has_meta(&"ray_skip"):
				gather(group,child,terrain)


func include_node(current: Dictionary, node: Node3D, map, revision: int) -> void:
	var id := node.get_instance_id()
	current[id] = revision
	if previous.get(id)==revision:
		return
	var group := []
	gather(group,node,map)
	cached[id] = group


# Only spatial changes or an actual change of membership rebuild the list.
# The camera basis and the rasterizer's visibility flags are never keys.
func collect(viewer, focus: Vector3) -> bool:
	var map = viewer.terrain
	var objects = viewer.entities
	var cell := Vector3i(floori(focus.x/2)*2,floori(focus.z/2)*2,floori(focus.y))
	var current := {}
	var pressure: bool = viewer.frame_budget.pressure
	var radius := 8 if pressure else TILE_RADIUS
	if last_materials!=map.materials.revision:
		previous.clear()
		cached.clear()
		anchor = Vector3i(-500,-500,-500)
		last_materials = map.materials.revision
	for z in range(maxi(cell.z-2,map.lower),mini(cell.z+3,map.upper+1)):
		for y in range((cell.y-radius)>>4,((cell.y+radius)>>4)+1):
			for x in range((cell.x-radius)>>4,((cell.x+radius)>>4)+1):
				var key := Vector3i(x,y,z)
				if map.nodes.has(key):
					var root: Node3D = map.nodes[key]
					include_node(current,root,map,0)
					if map.detailed.has(key):
						include_node(current,map.detailed[key],map,0)
					else:
						include_node(current,root.get_node("Proxy"),map,0)
				for i in 4:
					var page := Vector3i(x*2+(i&1),y*2+(i>>1),z)
					if objects.stationary.has(page):
						var state: int = objects.stationary[page].get_meta(&"joint_revision",0)
						include_node(current,objects.stationary[page],map,state)
	if previous==current and anchor==cell and last_pressure==pressure:
		return false
	for id in previous:
		if not current.has(id):
			cached.erase(id)
	previous = current
	anchor = cell
	revision += 1
	last_pressure = pressure
	var center := Vector3(cell.x+1,cell.z+.5,cell.y+1)
	var tiers := [[],[],[],[]]
	for group in cached.values():
		for part in group:
			var delta: Vector3 = part[4]-center
			var distance := delta.length_squared()
			if part[3]&VOXEL:
				if distance<=(radius+6.0)*(radius+6.0):
					tiers[0 if distance<64 else 2].append(part)
			elif distance<=radius*radius:
				tiers[0 if part[3]&LEAF else (1 if distance<20 else (2 if distance<56 else 3))].append(part)
	instances = []
	truncated = false
	for tier in tiers:
		if instances.size()+tier.size()>MAX_INSTANCES-RESERVED:
			truncated = true
			instances.append_array(tier.slice(0,MAX_INSTANCES-RESERVED-instances.size()))
			break
		instances.append_array(tier)
	return true
