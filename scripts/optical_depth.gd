extends RefCounted

# Raster pages are independent of Forward+'s private shadow atlas. Draw
# ranges borrow the scene compiler's immutable mesh and transform snapshots.
const Program = preload("res://shaders/fortress_depth.glsl")
const Scene = preload("res://scripts/ray_scene.gd")
var rd: RenderingDevice
var shader := RID()
var sampler := RID()
var blade_sampler := RID()
var blade := RID()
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
	var extents := {}
	var pending := {}
	var damage: Array[AABB] = []
	var additions: Array[AABB] = []
	var withdrawn: Array[AABB] = []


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
var issued := Vector3i.ZERO
var owners := {}
var lens_by_slot := {}
var neutral := RID()
var clear_pipeline := RID()
var absorb_pipeline := RID()
const LAYERS := ["front","back","submerged","absorb"]
var slots := PackedInt32Array()
var usable := false
var progress: Callable


func initialize(device: RenderingDevice, nearest: RID, filtered: RID) -> void:
	blade_sampler = filtered
	rd = device
	sampler = nearest
	shader = rd.shader_create_from_spirv(Program.get_spirv())
	if not shader.is_valid():
		return
	make_target("sun",Vector2i(512,512),RenderingDevice.DATA_FORMAT_R32_SFLOAT)
	make_target("lamps",Vector2i(1536,1792),RenderingDevice.DATA_FORMAT_R32_SFLOAT)
	make_target("moving_sun",Vector2i(256,256),RenderingDevice.DATA_FORMAT_R32_SFLOAT)
	make_target("moving_lamps",Vector2i(768,896),RenderingDevice.DATA_FORMAT_R32_SFLOAT)
	make_target("rolling",Vector2i(512,512),RenderingDevice.DATA_FORMAT_R32_SFLOAT)
	# The single pixel attachment is also the neutral set used while
	# there is no visible water or glazing. Its format matches real targets.
	make_target("clear_interface",Vector2i.ONE,RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT)
	if targets.has("clear_interface"):
		rd.texture_clear(targets.clear_interface.color,Color(0,0,0,0),0,1,0,1)
	neutral = rd.storage_buffer_create(64)
	usable = targets.size()==6 and absorb_pipeline.is_valid() and neutral.is_valid() and clear_pipeline.is_valid()


func make_target(key: String, extent: Vector2i, format: RenderingDevice.DataFormat) -> void:
	var desc := RDTextureFormat.new()
	desc.width = extent.x
	desc.height = extent.y
	desc.format = format
	desc.usage_bits = RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT | RenderingDevice.TEXTURE_USAGE_COLOR_ATTACHMENT_BIT | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	var color := rd.texture_create(desc,RDTextureView.new())
	desc.format = RenderingDevice.DATA_FORMAT_D32_SFLOAT
	desc.usage_bits = RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT | RenderingDevice.TEXTURE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT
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
	targets[key] = {"color":color,"depth":depth,"fb":fb,"format":format,"size":extent,"empty":false}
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
	if format==RenderingDevice.DATA_FORMAT_R32_SFLOAT:
		test.depth_compare_operator = RenderingDevice.COMPARE_OP_ALWAYS
		clear_pipeline = rd.render_pipeline_create(shader,rd.framebuffer_get_format(fb),RenderingDevice.INVALID_ID,
			RenderingDevice.RENDER_PRIMITIVE_TRIANGLES,raster,RDPipelineMultisampleState.new(),test,blend)
	else:
		test.enable_depth_test = false
		test.enable_depth_write = false
		var add := RDPipelineColorBlendStateAttachment.new()
		add.enable_blend = true
		add.src_color_blend_factor = RenderingDevice.BLEND_FACTOR_ONE
		add.dst_color_blend_factor = RenderingDevice.BLEND_FACTOR_ONE
		blend.attachments = [add]
		absorb_pipeline = rd.render_pipeline_create(shader,rd.framebuffer_get_format(fb),RenderingDevice.INVALID_ID,
			RenderingDevice.RENDER_PRIMITIVE_TRIANGLES,raster,RDPipelineMultisampleState.new(),test,blend)
	if progress.is_valid():
		var single := format==RenderingDevice.DATA_FORMAT_R32_SFLOAT
		progress.call_deferred("fortress_depth · "+("R32F" if single else "RGBA16F"),pipelines[format].is_valid())
		progress.call_deferred("fortress_depth · "+("清除" if single else "吸收"),(clear_pipeline if single else absorb_pipeline).is_valid())
	if not pipelines[format].is_valid():
		pipelines.erase(format)
		targets.erase(key)
		for rid: RID in [fb,depth,color]:
			rd.free_rid(rid)


func layer_color(key: String) -> RID:
	return targets.get(key,targets.clear_interface).color


func release_interfaces(retired: Array[RID]) -> void:
	for key in LAYERS:
		if targets.has(key):
			var old: Dictionary = targets[key]
			retired.append_array([old.fb,old.depth,old.color])
			targets.erase(key)


func resize_interfaces(extent: Vector2i, retired: Array[RID]) -> bool:
	for key in LAYERS:
		make_target("next_"+key,extent,RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT)
		if not targets.has("next_"+key) or not absorb_pipeline.is_valid():
			for k in LAYERS:
				if targets.has("next_"+k):
					var tmp: Dictionary = targets["next_"+k]
					for rid: RID in [tmp.fb,tmp.depth,tmp.color]:
						rd.free_rid(rid)
					targets.erase("next_"+k)
			return false
	for key in LAYERS:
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
	projections = PackedVector4Array()
	projection_span = 0.
	owners.clear()
	lens_by_slot.clear()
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
	for rid: RID in pipelines.values()+[shader,clear_pipeline,absorb_pipeline,neutral]:
		if rid.is_valid():
			rd.free_rid(rid)


func stage(layer: Ranges, rows: Array) -> void:
	var ids := []
	for row: Array in rows:
		ids.append([row[5],row[0].key,row[2],row[1],row[0].get("pose",-1)])
	if layer.ids==ids:
		return
	layer.pending = {}
	layer.additions.clear()
	for row: Array in rows:
		var key := [row[5],row[0].key]
		var bounds: AABB = row[6] if row.size()>6 else AABB(row[1].origin-Vector3.ONE,Vector3.ONE*2.)
		layer.pending[key] = [bounds,row[1],row[0].get("pose",-1)]
		# Terrain, walls and doors are already covered by paired cell links.
		if row.size()>6 and not row[3]&(Scene.VOXEL|Scene.BOUNDARY|Scene.EMITTER|Scene.WATER|Scene.GLASS) and layer.published_ids.get(row[5])!=row[1]:
			layer.additions.append(row[6])
	# Old draws may be retained while new buffers are being filled, but a
	# deleted occurrence or moved joint loses its old draw immediately.
	var surviving := []
	for draw_range: Array in layer.draws:
		var run := -1
		var extent := AABB()
		for i in range(draw_range[2]+1):
			var keep: bool = i<draw_range[2] and layer.extents.get(draw_range[7][i])==layer.pending.get(draw_range[7][i])
			if keep:
				if run<0:
					run = i
					extent = draw_range[6][i]
				else:
					extent = extent.merge(draw_range[6][i])
				continue
			if i<draw_range[2]:
				layer.withdrawn.append(draw_range[6][i])
			if run>=0:
				surviving.append([draw_range[0],draw_range[1]+run,i-run,draw_range[3],draw_range[4],extent,draw_range[6].slice(run,i),draw_range[7].slice(run,i)])
				run = -1
	layer.draws = surviving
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
		var start := values.size()>>4
		var bounds := AABB()
		var boxes: Array[AABB] = []
		var owners_by_slot := []
		for row: Array in group:
			owners_by_slot.append([row[5],shape.key])
			var t: Transform3D = row[1]
			var c: Color = row[2]
			var b: AABB = row[6] if row.size()>6 else AABB(t.origin-Vector3.ONE,Vector3.ONE*2.)
			boxes.append(b)
			bounds = bounds.merge(b) if bounds.has_surface() else b
			values.append_array(PackedFloat32Array([t.basis.x.x,t.basis.y.x,t.basis.z.x,t.origin.x,
				t.basis.x.y,t.basis.y.y,t.basis.z.y,t.origin.y,t.basis.x.z,t.basis.y.z,t.basis.z.z,t.origin.z,c.r,c.g,c.b,float(shape.vertices.size()*3) if row[3]&Scene.FOLIAGE else 0.]))
		layer.batches.append([shape,start,group.size(),shape.indices.size(),mode,bounds,boxes,owners_by_slot])
	layer.values = values.to_byte_array()


var projections := PackedVector4Array()
var projection_span := 0.


func receive(snapshot: Dictionary, frame: Dictionary) -> void:
	var lenses: PackedVector4Array = frame.lenses
	var radius := 4. if frame.inside else 8.
	var rebuilt := radius!=projection_span or lenses!=projections
	if is_same(publication,snapshot) and not rebuilt:
		return
	if not is_same(publication.get("interfaces"),snapshot.get("interfaces")):
		stage(panes,snapshot.get("interfaces",[]))
	var stable := []
	var joints := []
	if rebuilt or not is_same(publication.get("projected"),snapshot.get("projected")):
		projections = lenses
		projection_span = radius
		for row: Array in snapshot.get("projected",[]):
			if row[3]&Scene.EMITTER:
				continue
			var moving_part := bool(row[3]&Scene.MOVING)
			var texel := 2.*radius/512.
			if row.size()>=9 and not row[8].is_empty():
				var bounds: AABB = row[6]
				for j in lenses.size():
					var lens := lenses[j]
					var lamp := Vector3(lens.x,lens.y,lens.z)
					var gap := (lamp-lamp.clamp(bounds.position,bounds.end)).length()
					if gap<lens.w:
						texel = minf(texel,2.*gap/(256. if j<2 else 128.))
			var pieces := Scene.purpose(row,minf(.003 if row[3]&Scene.LEAF else .045,texel*.75*3.2*(2. if moving_part else 1.)))
			if moving_part:
				joints.append_array(pieces)
			else:
				stable.append_array(pieces)
		stage(fixed,stable)
		hinges = joints
	stage(moving,hinges+snapshot.get("performers",[]))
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
		if not budget.reserve(0,length-layer.next_size,1,urgent):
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
		if not budget.reserve(part.size(),0,1,urgent):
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
				var leaves := bool(shape.flags&Scene.FOLIAGE)
				var bytes: int = length_v+shape.indices.size()*4+(shape.lookup.size() if leaves else 0)
				if not budget.reserve(bytes,bytes,1,urgent):
					return false
				var vertex: PackedByteArray = shape.vertices.to_byte_array() if depth_vertices.is_empty() else depth_vertices
				if leaves:
					vertex.append_array(shape.lookup)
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
		draws.append([geometry[key],row[1],row[2],row[3],row[4],row[5],row[6],row[7]])
	for key in layer.geometry:
		if not geometry.has(key) or layer.geometry[key][0]!=geometry[key][0]:
			free_mesh(layer.geometry[key])
	layer.damage.clear()
	layer.withdrawn.clear()
	for key in layer.extents:
		if layer.extents[key]!=layer.pending.get(key):
			layer.damage.append(layer.extents[key][0])
	for key in layer.pending:
		if layer.pending[key]!=layer.extents.get(key):
			layer.damage.append(layer.pending[key][0])
	layer.extents = layer.pending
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
	return not (fixed.dirty or moving.dirty or (targets.has("front") and panes.dirty))


func bind(mesh: Array, poses: RID, previous: RID) -> RID:
	var inputs: Array[RDUniform] = []
	for rid: RID in [mesh[0],mesh[1],poses,previous,blade]:
		var u := RDUniform.new()
		u.binding = inputs.size()
		if u.binding>=3:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
			u.add_id(sampler if u.binding==3 else blade_sampler)
		else:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		u.add_id(rid)
		inputs.append(u)
	return UniformSetCacheRD.get_cache(shader,0,inputs)


func sun_basis(dir: Vector3) -> Basis:
	var u := dir.cross(Vector3.UP if absf(dir.y)<.95 else Vector3.RIGHT).normalized()
	return Basis(u,dir.cross(u),dir)


func solar_rect(box: AABB, side: int) -> Rect2i:
	var basis := sun_basis(prior_sun).transposed()
	var local: AABB = Transform3D(basis,Vector3.ZERO)*AABB(box.position-origin,box.size)
	if local.position.z>16. or local.end.z< -16.:
		return Rect2i()
	var scale := .5*side/span
	var start := Vector2i((Vector2(local.position.x,local.position.y)*scale).floor())+Vector2i.ONE*(side>>1)
	var end := Vector2i((Vector2(local.end.x,local.end.y)*scale).ceil())+Vector2i.ONE*(side>>1)
	return Rect2i(start,end-start).grow(3).intersection(Rect2i(0,0,side,side))


func lamp_rect(box: AABB, j: int, face: int, tile: Rect2i) -> Rect2i:
	var center := Vector3(lights[8*j],lights[8*j+1],lights[8*j+2])
	var rad := lights[8*j+3]
	if not box.grow(rad).has_point(center):
		return Rect2i()
	var axis := face>>1
	var low := box.position-center
	var high := box.end-center
	var far_z := high[axis] if face%2==0 else -low[axis]
	if far_z<=.015:
		return Rect2i()
	var near_z := maxf(.015,low[axis] if face%2==0 else -high[axis])
	var u := 1 if axis==0 else 0
	var v := 1 if axis==2 else 2
	var a := Vector2(low[u],low[v])
	var b := Vector2(high[u],high[v])
	var half_side := float(tile.size.x)*.5
	var lo := Vector2i((((a/near_z).min(a/far_z)+Vector2.ONE)*half_side).floor())
	var hi := Vector2i((((b/near_z).max(b/far_z)+Vector2.ONE)*half_side).ceil())
	return Rect2i(tile.position+lo,hi-lo).grow(3).intersection(tile)


func redraw(key: String, matrix: PackedFloat32Array, blank: RID, layer: Ranges, jobs: Array) -> void:
	if jobs.is_empty():
		return
	var target: Dictionary = targets[key]
	var list := rd.draw_list_begin(target.fb)
	var push := matrix.to_byte_array()
	push.resize(112)
	var erase := bind([neutral,neutral],neutral,blank)
	for job: Array in jobs:
		var tile: Rect2i = job[0]
		var area: Rect2i = job[1]
		var j: int = job[2]
		var face: int = job[3]
		issued += Vector3i(1,area.get_area(),0)
		rd.draw_list_enable_scissor(list,area)
		rd.draw_list_bind_render_pipeline(list,clear_pipeline)
		rd.draw_list_bind_uniform_set(list,erase,0)
		push.encode_s32(96,4)
		rd.draw_list_set_push_constant(list,push,112)
		rd.draw_list_draw(list,false,1,3)
		rd.draw_list_bind_render_pipeline(list,pipelines[target.format])
		for axis in 3:
			push.encode_float(64+axis*4,origin[axis] if j<0 else lights[8*j+axis])
			push.encode_float(80+axis*4,prior_sun[axis])
		push.encode_float(76,span if j<0 else lights[8*j+3])
		push.encode_s32(96,int(j>=0))
		push.encode_s32(104,0 if j<0 else slots[j])
		push.encode_s32(108,(face<<2)|(2 if layer==moving else 0))
		for row: Array in layer.draws:
			var run := -1
			for i in range(row[2]+1):
				var visible: bool = i<row[2] and area.intersects(solar_rect(row[6][i],tile.size.x) if j<0 else lamp_rect(row[6][i],j,face,tile))
				if visible and run<0:
					run = i
				elif not visible and run>=0:
					push.encode_s32(100,row[1]+run)
					rd.draw_list_bind_uniform_set(list,bind(row[0],layer.poses,blank),0)
					rd.draw_list_set_push_constant(list,push,112)
					issued.z += (i-run)*row[3]/3
					rd.draw_list_draw(list,false,i-run,row[3])
					run = -1
	rd.draw_list_end()


func redraw_sun(key: String, layer: Ranges, reset_page: bool, shift: Vector2i, changed: bool, matrix: PackedFloat32Array, blank: RID) -> void:
	var page: Dictionary = targets[key]
	var full := Rect2i(Vector2i.ZERO,page.size)
	var overlap := full.intersection(Rect2i(-shift,full.size))
	var jobs := []
	if reset_page or not overlap.has_area():
		jobs.append([full,full,-1,0])
	else:
		if shift!=Vector2i.ZERO:
			var src := Vector3(overlap.position.x+shift.x,overlap.position.y+shift.y,0)
			var dst := Vector3(overlap.position.x,overlap.position.y,0)
			var extent := Vector3(overlap.size.x,overlap.size.y,1)
			for attachment in ["color","depth"]:
				var scratch: RID = targets.rolling[attachment]
				rd.texture_copy(page[attachment],scratch,src,Vector3.ZERO,extent,0,0,0,0)
				rd.texture_copy(scratch,page[attachment],Vector3.ZERO,dst,extent,0,0,0,0)
			if shift.x:
				jobs.append([full,Rect2i(overlap.end.x if shift.x>0 else 0,0,absi(shift.x),full.size.y),-1,0])
			if shift.y:
				jobs.append([full,Rect2i(overlap.position.x,overlap.end.y if shift.y>0 else 0,overlap.size.x,absi(shift.y)),-1,0])
		if changed:
			var area := Rect2i()
			for box in layer.damage:
				var rect := solar_rect(box,full.size.x)
				if rect.has_area():
					area = area.merge(rect) if area.has_area() else rect
			if area.has_area():
				jobs.append([full,area,-1,0])
	redraw(key,matrix,blank,layer,jobs)


func redraw_lamps(key: String, layer: Ranges, changed: bool, renew: Dictionary, matrix: PackedFloat32Array, blank: RID) -> void:
	var jobs := []
	var base := 64 if layer==moving else 128
	for j in max_lights:
		var slot := slots[j]
		if not changed and not renew.has(slot):
			continue
		var width := base*2 if slot<2 else base
		for face in 6:
			var tile := Rect2i(face*width,(slot+mini(slot,2))*base,width,width)
			var dirty := Rect2i()
			if renew.has(slot):
				dirty = tile
			else:
				for box in layer.damage:
					var r := lamp_rect(box,j,face,tile)
					if r.has_area():
						dirty = dirty.merge(r) if dirty.has_area() else r
			if dirty.has_area():
				jobs.append([tile,dirty,j,face])
	redraw(key,matrix,blank,layer,jobs)


func screen_rect(box: AABB, matrix: Projection, size: Vector2i) -> Rect2i:
	var low := Vector2.ONE
	var high := Vector2.ZERO
	var clipped := false
	var seen := false
	for i in 8:
		var p := box.get_endpoint(i)
		var clip := matrix*Vector4(p.x,p.y,p.z,1.)
		if clip.w<=0. or clip.z>clip.w:
			clipped = true
			continue
		seen = true
		var uv := Vector2.ONE*.5+Vector2(clip.x,clip.y)*(.5/clip.w)
		low = low.min(uv)
		high = high.max(uv)
	if not seen:
		return Rect2i()
	var full := Rect2i(Vector2i.ZERO,size)
	if clipped:
		return full
	var start := Vector2i((low*Vector2(size)).floor())
	return Rect2i(start,Vector2i((high*Vector2(size)).ceil())-start).grow(2).intersection(full)


func interfaces(frame: Dictionary, matrix: PackedFloat32Array, pose: Transform3D, blank: RID) -> void:
	var projection := Projection()
	for i in 4:
		projection[i] = Vector4(matrix[4*i],matrix[4*i+1],matrix[4*i+2],matrix[4*i+3])
	var visible := []
	var overlaps := Rect2i()
	var third := Rect2i()
	var water := Rect2i()
	for row: Array in panes.draws:
		for i in row[2]:
			var bounds: AABB = row[6][i].grow(.02)
			bounds.position -= pose.origin
			var rect := screen_rect(bounds,projection,targets.front.size)
			if not rect.has_area():
				continue
			if row[4]==2:
				water = water.merge(rect) if water.has_area() else rect
			if overlaps.intersects(rect):
				var deeper := overlaps.intersection(rect)
				third = third.merge(deeper) if third.has_area() else deeper
			for other in visible:
				var shared: Rect2i = rect.intersection(other[2])
				if shared.has_area():
					overlaps = overlaps.merge(shared) if overlaps.has_area() else shared
			visible.append([row,i,rect])
	var axis := -pose.basis.z
	for key in LAYERS:
		var target: Dictionary = targets[key]
		var region: Rect2i = {"front":Rect2i(Vector2i.ZERO,target.size),"back":overlaps,"submerged":water,"absorb":third}[key]
		if visible.is_empty() or not region.has_area():
			if not target.empty:
				rd.texture_clear(target.color,Color(0,0,0,0),0,1,0,1)
				target.empty = true
			continue
		target.empty = false
		var previous: RID = targets.back.color if key=="absorb" else (targets.front.color if key=="back" else blank)
		var list := rd.draw_list_begin(target.fb,RenderingDevice.DRAW_CLEAR_ALL,PackedColorArray([Color(0,0,0,0)]),1.)
		issued += Vector3i(1,region.get_area(),0)
		rd.draw_list_enable_scissor(list,region)
		rd.draw_list_bind_render_pipeline(list,absorb_pipeline if key=="absorb" else pipelines[target.format])
		var push := matrix.to_byte_array()
		push.resize(112)
		push.encode_s32(108,3 if key=="absorb" else int(key=="back"))
		push.encode_float(92,float(frame.ortho))
		push.encode_float(76,frame.water_time.x)
		push.encode_float(104,frame.water_time.y)
		for i in 3:
			push.encode_float(64+i*4,pose.origin[i])
			push.encode_float(80+i*4,axis[i])
		for instance in visible:
			var row: Array = instance[0]
			if (key=="submerged" and row[4]!=2) or (key=="absorb" and row[4]!=3) or not region.intersects(instance[2]):
				continue
			rd.draw_list_bind_uniform_set(list,bind(row[0],panes.poses,previous),0)
			push.encode_s32(96,row[4])
			push.encode_s32(100,row[1]+instance[1])
			rd.draw_list_set_push_constant(list,push,112)
			issued.z += row[3]/3
			rd.draw_list_draw(list,false,1,row[3])
		rd.draw_list_end()


func draw(frame: Dictionary, matrix: PackedFloat32Array, pose: Transform3D, blank: RID) -> bool:
	if not usable:
		return false
	issued = Vector3i.ZERO
	blade = RenderingServer.texture_get_rd_texture(frame.blade.get_rid())
	if not blade.is_valid():
		return false
	receive(frame.ranges,frame)
	var motion := upload(moving,frame.budget)
	if frame.interfaces:
		upload(panes,frame.budget)
	var changed := upload(fixed,frame.budget)
	if not fixed.withdrawn.is_empty():
		fixed.damage = fixed.withdrawn
		fixed.withdrawn = []
		changed = true
	if not moving.withdrawn.is_empty():
		moving.damage = moving.withdrawn
		moving.withdrawn = []
		motion = true
	panes.withdrawn.clear()
	for layer in [moving,panes,fixed]:
		if layer==panes and not frame.interfaces:
			continue
		for row: Array in layer.draws:
			if not bind(row[0],layer.poses,blank).is_valid() or (layer==panes and (not bind(row[0],layer.poses,targets.front.color).is_valid() or not bind(row[0],layer.poses,targets.back.color).is_valid())):
				prior_origin = Vector3.INF
				lens_by_slot.clear()
				return false
	span = 4. if frame.inside else 8.
	var dir := Vector3(frame.params[8],frame.params[9],frame.params[10]).normalized()
	var texel := 2.*span/512.
	var restart := prior_origin==Vector3.INF or prior_span!=span or prior_sun.distance_to(dir)*16.>.5*texel
	if restart:
		prior_sun = dir
	var basis := sun_basis(prior_sun)
	var focus: Vector3 = basis.transposed()*frame.focus
	var prior := basis.transposed()*prior_origin if not restart else focus
	if absf(focus.z-prior.z)>3.:
		restart = true
	var point := Vector3(snappedf(focus.x,2.*texel),snappedf(focus.y,2.*texel),focus.z if restart else prior.z)
	origin = basis*point
	var delta := Vector2i((Vector2(point.x-prior.x,point.y-prior.y)/texel).round())
	redraw_sun("sun",fixed,restart,delta,changed,matrix,blank)
	redraw_sun("moving_sun",moving,restart,Vector2i(Vector2(delta)*.5),motion,matrix,blank)
	prior_origin = origin
	prior_span = span
	max_lights = frame.shadow_ids.size() if frame.shadows else 0
	var renew := {}
	var active: Array = frame.shadow_ids if frame.shadows else []
	for id in owners.keys():
		if id not in active:
			lens_by_slot.erase(owners[id])
			owners.erase(id)
	slots.clear()
	lights = frame.lamps
	for j in max_lights:
		var id = active[j]
		if not owners.has(id):
			for index in 12:
				if index not in owners.values():
					owners[id] = index
					break
		var slot: int = owners[id]
		slots.append(slot)
		var lens: Vector4 = frame.lenses[j]
		if lens_by_slot.get(slot)!=lens:
			renew[slot] = true
			lens_by_slot[slot] = lens
	redraw_lamps("lamps",fixed,changed,renew,matrix,blank)
	redraw_lamps("moving_lamps",moving,motion,renew,matrix,blank)
	if frame.interfaces:
		interfaces(frame,matrix,pose,blank)
	return true
