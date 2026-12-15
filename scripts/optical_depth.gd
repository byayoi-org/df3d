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


var fixed := Ranges.new()
var moving := Ranges.new()
var panes := Ranges.new()
var targets := {}
var pipelines := {}
var publication := {}
var size := Vector2i.ZERO
var origin := Vector3.ZERO
var span := 4.
var lights := PackedFloat32Array()
var prior_sun := Vector3.ZERO
var prior_origin := Vector3.INF
var prior_span := 0.
var max_lights := 0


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
	var attachments: Array[RID] = [color,depth]
	var fb := rd.framebuffer_create(attachments)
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


func release(key: String) -> void:
	if targets.has(key):
		for rid: RID in [targets[key].fb,targets[key].depth,targets[key].color]:
			if rid.is_valid():
				rd.free_rid(rid)
		targets.erase(key)


func reset() -> void:
	for layer in [moving,panes,fixed]:
		for mesh in layer.geometry.values():
			rd.free_rid(mesh[0])
			rd.free_rid(mesh[1])
		if layer.poses.is_valid():
			rd.free_rid(layer.poses)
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
	for key in targets.keys():
		release(key)
	for rid: RID in pipelines.values()+[shader]:
		if rid.is_valid():
			rd.free_rid(rid)


func stage(layer: Ranges, rows: Array) -> void:
	var ids := []
	for row: Array in rows:
		ids.append([row[5],row[0].key,row[2]])
	if layer.ids==ids:
		return
	layer.ids = ids
	layer.dirty = true
	layer.batches.clear()
	var grouped := {}
	for row: Array in rows:
		grouped.get_or_add(row[0].key,[]).append(row)
	for key in layer.geometry.keys():
		if not grouped.has(key) or layer.geometry[key][2]!=grouped[key][0][0].get("pose",-1):
			rd.free_rid(layer.geometry[key][0])
			rd.free_rid(layer.geometry[key][1])
			layer.geometry.erase(key)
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


# Each buffer contains only one lifetime class. Retire invalid draw ranges
# immediately and progressively submit complete ranges under upload pressure.
func upload(layer: Ranges, budget) -> bool:
	if not layer.dirty:
		return false
	var urgent := layer!=fixed
	var length := layer.values.size()
	var changed := not layer.draws.is_empty()
	layer.draws.clear()
	if length>layer.pose_size:
		if not budget.reserve(0,length-layer.pose_size,0,urgent):
			return changed
		if layer.poses.is_valid():
			rd.free_rid(layer.poses)
		layer.pose_size = length
		layer.poses = rd.storage_buffer_create(length)
		layer.chunks.clear()
	layer.dirty = false
	var end := 0
	for off in range(0,length,65536):
		var part := layer.values.slice(off,mini(length,off+65536))
		if layer.chunks.get(off)!=part:
			if not budget.reserve(part.size(),0,0 if urgent else 2,urgent):
				layer.dirty = true
				break
			rd.buffer_update(layer.poses,off,part.size(),part)
			layer.chunks[off] = part
		end += part.size()
	for row: Array in layer.batches:
		if (row[1]+row[2])*64>end:
			break
		var shape: Dictionary = row[0]
		var key: String = shape.key
		if not layer.geometry.has(key):
			var bytes: int = shape.vertices.size()*12+shape.indices.size()*4
			if not budget.reserve(bytes,bytes,0 if urgent else 2,urgent):
				layer.dirty = true
				continue
			var vertex: PackedByteArray = shape.vertices.to_byte_array()
			var index: PackedByteArray = shape.indices.to_byte_array()
			layer.geometry[key] = [rd.storage_buffer_create(vertex.size(),vertex),rd.storage_buffer_create(index.size(),index),shape.get("pose",-1)]
		layer.draws.append([layer.geometry[key],row[1],row[2],row[3],row[4],row[5]])
	return changed or not layer.draws.is_empty()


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


func render(key: String, matrix: PackedFloat32Array, eye: Vector3, axis: Vector3, ortho: bool, blank: RID) -> void:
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
	push.encode_float(76,span)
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
				push.encode_s32(104,j)
			rd.draw_list_set_push_constant(list,push,112)
			rd.draw_list_draw(list,false,row[2]*(6 if light else 1),row[3])
	rd.draw_list_end()


func draw(frame: Dictionary, extent: Vector2i, matrix: PackedFloat32Array, pose: Transform3D, blank: RID) -> void:
	if not shader.is_valid():
		return
	if size!=extent:
		size = extent
		for key in ["front","back"]:
			release(key)
			make_target(key,size,RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT)
	receive(frame.ranges)
	var motion := upload(moving,frame.budget)
	upload(panes,frame.budget)
	var changed := upload(fixed,frame.budget)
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
	var relight := count!=max_lights
	if not relight:
		for j in count:
			for i in 4:
				relight = relight or lights[8*j+i]!=frame.lamps[8*j+i]
	lights = frame.lamps
	max_lights = count
	if motion or relight:
		render("moving_lamps",matrix,pose.origin,-pose.basis.z,frame.ortho,blank)
	if changed or relight:
		render("lamps",matrix,pose.origin,-pose.basis.z,frame.ortho,blank)
	for key in ["front","back"]:
		render(key,matrix,pose.origin,-pose.basis.z,frame.ortho,blank)
