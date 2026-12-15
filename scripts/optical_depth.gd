extends RefCounted

# Raster pages are independent of Forward+'s private shadow atlas. Draw
# ranges borrow the scene compiler's immutable mesh and transform snapshots.
const Program = preload("res://shaders/fortress_depth.glsl")
const Scene = preload("res://scripts/ray_scene.gd")
var rd: RenderingDevice
var shader := RID()
var sampler := RID()
class Ranges:
	var poses := RID()
	var pose_size := 0
	var geometry := {}
	var draws := []
	var dirty := true
	var ids := []
	var chunks := {}
	var batches := []
	var values := PackedByteArray()
	var next_poses := RID()
	var next_size := 0
	var staged := {}
	var urgent := false
	var published_ids := {}
	var additions: Array[AABB] = []


var fixed := Ranges.new()
var moving := Ranges.new()
var panes := Ranges.new()
var targets := {}
var pipelines := {}
var publication := {}
var origin := Vector3.ZERO
var span := 4.
var lights := PackedFloat32Array()
var prior_sun := Vector3.ZERO
var prior_origin := Vector3.INF
var prior_span := 0.
var max_lights := 0
var owners := {}
var slots := PackedInt32Array()
var usable := false


func initialize(device: RenderingDevice, nearest: RID) -> void:
	rd = device
	sampler = nearest
	shader = rd.shader_create_from_spirv(Program.get_spirv())
	if not shader.is_valid():
		return
	make_target("sun",Vector2i(512,512),RenderingDevice.DATA_FORMAT_R32_SFLOAT)
	make_target("lamps",Vector2i(1536,1792),RenderingDevice.DATA_FORMAT_R32_SFLOAT)
	make_target("moving_sun",Vector2i(256,256),RenderingDevice.DATA_FORMAT_R32_SFLOAT)
	make_target("moving_lamps",Vector2i(768,896),RenderingDevice.DATA_FORMAT_R32_SFLOAT)
	usable = targets.size()==4


func make_target(key: String, extent: Vector2i, format: int) -> void:
	var desc := RDTextureFormat.new()
	desc.width = extent.x
	desc.height = extent.y
	desc.format = format
	desc.usage_bits = RenderingDevice.TEXTURE_USAGE_COLOR_ATTACHMENT_BIT | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	var color := rd.texture_create(desc,RDTextureView.new())
	desc.format = RenderingDevice.DATA_FORMAT_D32_SFLOAT
	desc.usage_bits = RenderingDevice.TEXTURE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT
	var depth := rd.texture_create(desc,RDTextureView.new())
	if not color.is_valid() or not depth.is_valid():
		if color.is_valid():
			rd.free_rid(color)
		if depth.is_valid():
			rd.free_rid(depth)
		return
	var attachments: Array[RID] = [color,depth]
	var fb := rd.framebuffer_create(attachments)
	if not fb.is_valid():
		rd.free_rid(depth)
		rd.free_rid(color)
		return
	targets[key] = {"color":color,"depth":depth,"fb":fb,"format":format}
	if pipelines.has(format):
		return
	var raster := RDPipelineRasterizationState.new()
	raster.cull_mode = RenderingDevice.POLYGON_CULL_DISABLED
	var test := RDPipelineDepthStencilState.new()
	test.enable_depth_test = true
	test.enable_depth_write = true
	test.depth_compare_operator = RenderingDevice.COMPARE_OP_LESS
	var blend := RDPipelineColorBlendState.new()
	blend.attachments = [RDPipelineColorBlendStateAttachment.new()]
	pipelines[format] = rd.render_pipeline_create(shader,rd.framebuffer_get_format(fb),RenderingDevice.INVALID_ID,
		RenderingDevice.RENDER_PRIMITIVE_TRIANGLES,raster,RDPipelineMultisampleState.new(),test,blend)
	if not pipelines[format].is_valid():
		pipelines.erase(format)
		targets.erase(key)
		for rid: RID in [fb,depth,color]:
			rd.free_rid(rid)


func resize_interfaces(extent: Vector2i, retired: Array[RID]) -> bool:
	for key in ["front","back"]:
		make_target("next_"+key,extent,RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT)
		if not targets.has("next_"+key):
			if targets.has("next_front"):
				var first: Dictionary = targets.next_front
				for rid: RID in [first.fb,first.depth,first.color]:
					rd.free_rid(rid)
				targets.erase("next_front")
			return false
	for key in ["front","back"]:
		if targets.has(key):
			var old: Dictionary = targets[key]
			retired.append_array([old.fb,old.depth,old.color])
		targets[key] = targets["next_"+key]
		targets.erase("next_"+key)
	return true


func reset() -> void:
	for layer in [moving,panes,fixed]:
		for mesh in layer.geometry.values()+layer.staged.values():
			rd.free_rid(mesh[0])
			rd.free_rid(mesh[1])
		if layer.poses.is_valid():
			rd.free_rid(layer.poses)
		if layer.next_poses.is_valid():
			rd.free_rid(layer.next_poses)
	owners.clear()
	slots.clear()
	fixed = Ranges.new()
	moving = Ranges.new()
	panes = Ranges.new()
	publication = {}
	hinges = []
	lights = PackedFloat32Array()
	max_lights = 0
	prior_origin = Vector3.INF


func close() -> void:
	reset()
	for target in targets.values():
		for rid: RID in [target.fb,target.depth,target.color]:
			if rid.is_valid():
				rd.free_rid(rid)
	targets.clear()
	for rid: RID in pipelines.values()+[shader]:
		if rid.is_valid():
			rd.free_rid(rid)


func stage(layer: Ranges, rows: Array) -> void:
	var ids := []
	for row: Array in rows:
		ids.append([row[5],row[0].key,row[2],row[1],row[0].get("pose",-1)])
	if layer.ids==ids:
		return
	layer.additions.clear()
	for row: Array in rows:
		# Terrain, walls and doors are already covered by paired cell links.
		if row.size()>6 and not row[3]&(Scene.VOXEL|Scene.BOUNDARY|Scene.EMITTER|Scene.WATER|Scene.GLASS) and layer.published_ids.get(row[5])!=row[1]:
			layer.additions.append(row[6])
	layer.urgent = layer!=fixed or not layer.additions.is_empty() or ids.size()>layer.ids.size()
	layer.ids = ids
	layer.dirty = true
	layer.batches.clear()
	var grouped := {}
	for row: Array in rows:
		grouped.get_or_add(row[0].key,[]).append(row)
	# A new snapshot may supersede a partial upload. Only discard
	# unpublished geometry here. Draws still own their original buffers.
	for key in layer.staged.keys():
		if not grouped.has(key) or layer.staged[key][2]!=grouped[key][0][0].get("pose",-1):
			free_mesh(layer.staged[key])
			layer.staged.erase(key)
	var values := PackedFloat32Array()
	for key in grouped:
		var group: Array = grouped[key]
		var shape: Dictionary = group[0][0]
		var mode := 2 if group[0][3]&Scene.WATER else (3 if group[0][3]&Scene.GLASS else 0)
		var start := values.size()/16
		var bounds := AABB()
		for row: Array in group:
			var t: Transform3D = row[1]
			var c: Color = row[2]
			var b: AABB = row[6] if row.size()>6 else AABB(t.origin-Vector3.ONE,Vector3.ONE*2.)
			bounds = bounds.merge(b) if bounds.has_surface() else b
			values.append_array(PackedFloat32Array([t.basis.x.x,t.basis.y.x,t.basis.z.x,t.origin.x,
				t.basis.x.y,t.basis.y.y,t.basis.z.y,t.origin.y,t.basis.x.z,t.basis.y.z,t.basis.z.z,t.origin.z,c.r,c.g,c.b,1.]))
		layer.batches.append([shape,start,group.size(),shape.indices.size(),mode,bounds])
	layer.values = values.to_byte_array()


func receive(snapshot: Dictionary) -> void:
	if is_same(publication,snapshot):
		return
	if not is_same(publication.get("interfaces"),snapshot.get("interfaces")):
		stage(panes,snapshot.get("interfaces",[]))
	var stable := []
	var joints := []
	if not is_same(publication.get("fixed"),snapshot.get("fixed")):
		for row: Array in snapshot.get("fixed",[]):
			if row[3]&Scene.EMITTER:
				continue
			if row[3]&Scene.MOVING:
				joints.append(row)
			else:
				stable.append(row)
		stage(fixed,stable)
		hinges = joints
	stage(moving,hinges+snapshot.get("actors",[]))
	publication = snapshot


var hinges := []


func free_mesh(mesh: Array) -> void:
	rd.free_rid(mesh[0])
	rd.free_rid(mesh[1])


# Incremental writes only touch unpublished buffers. A budget miss leaves
# the previous transform buffer, geometry, and draw list usable together.
func upload(layer: Ranges, budget) -> bool:
	if not layer.dirty:
		return false
	var urgent := layer.urgent
	var length := layer.values.size()
	if length>layer.next_size:
		if not budget.reserve(0,length-layer.next_size,0,urgent):
			return false
		var next := rd.storage_buffer_create(length)
		if not next.is_valid():
			return false
		if layer.next_poses.is_valid():
			rd.free_rid(layer.next_poses)
		layer.next_poses = next
		layer.next_size = length
		layer.chunks.clear()
	for off in range(0,length,65536):
		var part := layer.values.slice(off,mini(length,off+65536))
		if layer.chunks.get(off)==part:
			continue
		if not budget.reserve(part.size(),0,0 if urgent else 2,urgent):
			return false
		if rd.buffer_update(layer.next_poses,off,part.size(),part)!=OK:
			return false
		layer.chunks[off] = part
	var geometry := {}
	var draws := []
	for row: Array in layer.batches:
		var shape: Dictionary = row[0]
		var key: String = shape.key
		var pose: int = shape.get("pose",-1)
		if layer.geometry.has(key) and layer.geometry[key][2]==pose:
			geometry[key] = layer.geometry[key]
		else:
			if not layer.staged.has(key):
				var depth_vertices: PackedByteArray = shape.get("depth_vertices",PackedByteArray())
				var length_v: int = shape.vertices.size()*12 if depth_vertices.is_empty() else depth_vertices.size()
				var bytes: int = length_v+shape.indices.size()*4
				if not budget.reserve(bytes,bytes,0 if urgent else 2,urgent):
					return false
				var vertex: PackedByteArray = shape.vertices.to_byte_array() if depth_vertices.is_empty() else depth_vertices
				var index: PackedByteArray = shape.indices.to_byte_array()
				var v := rd.storage_buffer_create(vertex.size(),vertex)
				var i := rd.storage_buffer_create(index.size(),index)
				if not v.is_valid() or not i.is_valid():
					if v.is_valid():
						rd.free_rid(v)
					if i.is_valid():
						rd.free_rid(i)
					return false
				layer.staged[key] = [v,i,pose]
			geometry[key] = layer.staged[key]
		draws.append([geometry[key],row[1],row[2],row[3],row[4],row[5]])
	for key in layer.geometry:
		if not geometry.has(key) or layer.geometry[key][0]!=geometry[key][0]:
			free_mesh(layer.geometry[key])
	layer.geometry = geometry
	layer.staged.clear()
	layer.draws = draws
	layer.published_ids.clear()
	for id in layer.ids:
		layer.published_ids[id[0]] = id[3]
	layer.additions.clear()
	var prior := layer.poses
	layer.poses = layer.next_poses
	layer.next_poses = prior
	var capacity := layer.pose_size
	layer.pose_size = layer.next_size
	layer.next_size = capacity
	layer.chunks.clear()
	layer.dirty = false
	return true


# During an interrupted upload, conservatively intersect newly added
# objects along the existing light traversal. Each cell needs one packed
# pair of local corners. The old depth map still covers unchanged casters.
const CELLS := 64*64*3


func pending_bounds(origin_cell: Vector3) -> PackedByteArray:
	var data := PackedByteArray()
	data.resize(4)
	if fixed.additions.is_empty() and moving.additions.is_empty():
		return data
	var cells := {}
	for bounds: AABB in fixed.additions+moving.additions:
		var box := AABB(bounds.position-origin_cell,bounds.size)
		var lo := Vector3i(box.position.floor()).max(Vector3i.ZERO)
		var hi := Vector3i(box.end.floor()).min(Vector3i(63,2,63))
		for y in range(lo.y,hi.y+1):
			for z in range(lo.z,hi.z+1):
				for x in range(lo.x,hi.x+1):
					var cell := Vector3(x,y,z)
					var local := AABB(box.position-cell,box.size).intersection(AABB(Vector3.ZERO,Vector3.ONE))
					if not local.has_volume():
						continue
					var i := x+64*z+4096*y
					cells[i] = local.merge(cells[i]) if cells.has(i) else local
	if cells.is_empty():
		return data
	data.resize(4+4*CELLS)
	data.encode_u32(0,1)
	for i: int in cells:
		var box: AABB = cells[i]
		var corners := 0
		for axis in 3:
			corners |= clampi(floori(box.position[axis]*31.),0,31)<<(axis*5)
			corners |= clampi(ceili(box.end[axis]*31.),0,31)<<(axis*5+15)
		data.encode_u32(4+4*i,corners)
	return data


func complete() -> bool:
	return not (fixed.dirty or moving.dirty or panes.dirty)


func bind(mesh: Array, poses: RID, previous: RID) -> RID:
	var inputs: Array[RDUniform] = []
	for rid: RID in [mesh[0],mesh[1],poses,previous]:
		var u := RDUniform.new()
		u.binding = inputs.size()
		if u.binding==3:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
			u.add_id(sampler)
		else:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		u.add_id(rid)
		inputs.append(u)
	return UniformSetCacheRD.get_cache(shader,0,inputs)


func render(key: String, matrix: PackedFloat32Array, eye: Vector3, axis: Vector3, ortho: bool, blank: RID, water_time := Vector2.ZERO) -> void:
	var target: Dictionary = targets[key]
	var peel := int(key=="back")
	var light := key.ends_with("lamps")
	var transparent := key=="front" or key=="back"
	var previous: RID = targets.front.color if peel else blank
	var clears := PackedColorArray([Color(0,0,0,0) if transparent else Color.WHITE])
	var list := rd.draw_list_begin(target.fb,RenderingDevice.DRAW_CLEAR_ALL,clears,1.)
	rd.draw_list_bind_render_pipeline(list,pipelines[target.format])
	var push := matrix.to_byte_array()
	push.resize(112)
	push.encode_s32(108,2 if key.begins_with("moving_") else peel)
	push.encode_float(92,float(ortho))
	push.encode_float(76,water_time.x if transparent else span)
	if transparent:
		push.encode_float(104,water_time.y)
	var direction := axis if transparent else prior_sun
	for i in 3:
		push.encode_float(64+i*4,eye[i] if transparent else origin[i])
		push.encode_float(80+i*4,direction[i])
	var layer := panes if transparent else (moving if key.begins_with("moving_") else fixed)
	for row: Array in layer.draws:
		var set_id := bind(row[0],layer.poses,previous)
		rd.draw_list_bind_uniform_set(list,set_id,0)
		push.encode_s32(96,1 if light else row[4])
		push.encode_s32(100,row[1])
		for j in (max_lights if light else 1):
			if light:
				var center := Vector3(lights[8*j],lights[8*j+1],lights[8*j+2])
				var bounds: AABB = row[5]
				if not bounds.grow(lights[8*j+3]).has_point(center):
					continue
				for i in 4:
					push.encode_float(64+i*4,lights[8*j+i])
				push.encode_s32(104,slots[j])
			rd.draw_list_set_push_constant(list,push,112)
			rd.draw_list_draw(list,false,row[2]*(6 if light else 1),row[3])
	rd.draw_list_end()


func draw(frame: Dictionary, matrix: PackedFloat32Array, pose: Transform3D, blank: RID) -> bool:
	if not usable:
		return false
	receive(frame.ranges)
	var motion := upload(moving,frame.budget)
	upload(panes,frame.budget)
	var changed := upload(fixed,frame.budget)
	# No clear until every draw can bind its complete range, including
	# the first transparent surface needed by the second peel.
	for layer in [moving,panes,fixed]:
		for row: Array in layer.draws:
			if not bind(row[0],layer.poses,blank).is_valid() or (layer==panes and not bind(row[0],layer.poses,targets.front.color).is_valid()):
				prior_origin = Vector3.INF
				max_lights = -1
				return false
	span = 4. if frame.inside else 8.
	origin = (frame.focus as Vector3).snappedf(2.*span/512.)
	var dir := Vector3(frame.params[8],frame.params[9],frame.params[10])
	var solar := origin!=prior_origin or span!=prior_span or prior_sun.dot(dir)<.9999998
	if changed or solar:
		prior_sun = dir
		prior_span = span
		prior_origin = origin
		render("sun",matrix,pose.origin,-pose.basis.z,frame.ortho,blank)
	if motion or solar:
		render("moving_sun",matrix,pose.origin,-pose.basis.z,frame.ortho,blank)
	var count := mini(12,frame.count) if frame.shadows else 0
	var positions := []
	for j in count:
		positions.append(Vector3(frame.lamps[8*j],frame.lamps[8*j+1],frame.lamps[8*j+2]))
	var relight := count!=max_lights
	for p in owners.keys():
		if not positions.has(p):
			owners.erase(p)
			relight = true
	slots.clear()
	for j in count:
		var p: Vector3 = positions[j]
		if not owners.has(p):
			for slot in 12:
				if slot not in owners.values():
					owners[p] = slot
					relight = true
					break
		slots.append(owners[p])
		if j<max_lights and lights[8*j+3]!=frame.lamps[8*j+3]:
			relight = true
	lights = frame.lamps
	max_lights = count
	if motion or relight:
		render("moving_lamps",matrix,pose.origin,-pose.basis.z,frame.ortho,blank)
	if changed or relight:
		render("lamps",matrix,pose.origin,-pose.basis.z,frame.ortho,blank)
	for key in ["front","back"]:
		render(key,matrix,pose.origin,-pose.basis.z,frame.ortho,blank,frame.water_time)
	return true
