extends CompositorEffect

const Scene = preload("res://scripts/ray_scene.gd")
const Acceleration = preload("res://scripts/ray_acceleration.gd")
const Program = preload("res://shaders/fortress_rays.glsl")
const MAX_SAMPLES := 256*176
const Shadows = preload("res://scripts/shadow_pages.gd")
const MATRIX_WORD := Shadows.WORDS+32*4+48
const EDIT_WORD := MATRIX_WORD+48
const MASK_WORDS := 3*64*4
const TREE_WORD := EDIT_WORD+3*MASK_WORDS
const ROOM_WORD := TREE_WORD+128*4
const CONTACT_WORD := ROOM_WORD+8+64
const RASTER_WORD := CONTACT_WORD+64*4
const LIGHT_WORDS := RASTER_WORD+24
var emitter_index := {}
var capture_mask := 0
var outstanding := 0
var optics
var previous_clip := Projection()
var previous_exposure := 1.
const MAX_PROBES := 65536
const STRIDE := 208
const PROBE_RAYS := 48
var source := Scene.new()
var accel := Acceleration.new()
var mutex := Mutex.new()
var mailbox := {}
var scene_input := {}
var pending: Array[AABB] = []
var edits: Array[AABB] = []
var viewing := false
var use_reflections := "--no-reflections" not in OS.get_cmdline_user_args()
var water_map := Texture2DRD.new()
var room_visible := false
var water_enabled := false
var lamp_positions := {}
var prior_table
var cached_inputs := PackedFloat32Array()
var material_revision := -1
var paint_cache := PackedVector4Array()
var stamp := 1
var domain := Vector3i(-1,-1,-1)
var session := 0
var supported := false
var ready := false
var status := "正在初始化"
var last_readback := -10000
var measured := PackedInt32Array()
var statistics_id := -1
var active := 0
var partial := false
var limited := false

# All RenderingDevice state lives on the render thread.
var rd: RenderingDevice
var shader := RID()
var pipeline := RID()
var sampler := RID()
var linear_sampler := RID()
var light_data := RID()
var stats := RID()
var work := RID()
var dispatches := RID()
var shadows := RID()
var samples := RID()
var atlas := RID()
var environment := RID()
var frame := 0
var tick := 0
var previous := Transform3D.IDENTITY
var contact_cursor := 0
var previous_size := Vector2i.ZERO
var last_stamp := -1
var last_session := -1
var waiting := false
var failed := false
var rooms := {}
var refresh_blocks := {}
var near_cursor := 0
var coarse_cursor := 0
var staging := 0
var capture_key := Vector3.INF
var face := -1
var room_slot := -1
var anchor_key := []
var anchor_slots := {}
var anchor_owners := {}
var nearby_anchors := []


func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_PRE_OPAQUE
	access_resolved_depth = true
	needs_normal_roughness = true
	RenderingServer.call_on_render_thread(initialize)


func report(capable: bool, usable: bool, message: String) -> void:
	mutex.lock()
	supported = capable
	ready = usable
	status = message
	mutex.unlock()


func initialize() -> void:
	rd = RenderingServer.get_rendering_device()
	if not rd or not rd.has_feature(RenderingDevice.SUPPORTS_RAY_QUERY):
		report(false,false,"设备不支持硬件射线查询")
		return
	if not rd.has_feature(RenderingDevice.SUPPORTS_BUFFER_DEVICE_ADDRESS):
		report(true,false,"缺少几何缓冲区地址")
		return
	var code := Program.get_spirv()
	if not code or code.compile_error_compute!="":
		push_error(code.compile_error_compute if code else Program.base_error)
		report(true,false,"计算着色器不可用")
		return
	shader = rd.shader_create_from_spirv(code)
	if shader.is_valid():
		pipeline = rd.compute_pipeline_create(shader)
	if not pipeline.is_valid():
		report(true,false,"计算管线不可用")
		return
	var nearest := RDSamplerState.new()
	nearest.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	nearest.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	sampler = rd.sampler_create(nearest)
	var surface_sampler := RDSamplerState.new()
	surface_sampler.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	surface_sampler.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	surface_sampler.mip_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	surface_sampler.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
	surface_sampler.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
	linear_sampler = rd.sampler_create(surface_sampler)
	light_data = rd.storage_buffer_create(LIGHT_WORDS*4)
	stats = rd.storage_buffer_create(64)
	# Every primary may request visibility. Allocate before the secondary
	# budget is applied so scheduling order cannot discard a request.
	work = rd.storage_buffer_create(64+256*24+12288*(16+48)+MAX_SAMPLES*16+((MAX_SAMPLES>>6)+1)*12)
	dispatches = rd.storage_buffer_create(48,PackedByteArray(),RenderingDevice.STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT)
	shadows = rd.storage_buffer_create(Shadows.BYTES)
	samples = rd.storage_buffer_create(MAX_SAMPLES*128*2)
	atlas = rd.storage_buffer_create((MAX_PROBES+256)*STRIDE)
	var format := RDTextureFormat.new()
	format.width = 6*64
	format.height = 9*96+1
	format.format = RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT
	format.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
	environment = rd.texture_create(format,RDTextureView.new())
	accel.initialize(rd)
	for rid: RID in [light_data,stats,samples,atlas,environment,sampler,shadows,work,dispatches,accel.tlas,accel.records]:
		if not rid.is_valid():
			report(true,false,"显存分配失败")
			return
	rd.buffer_clear(atlas,0,MAX_PROBES*STRIDE)
	rd.buffer_clear(shadows,0,Shadows.TILES*16)
	rd.texture_clear(environment,Color(0,0,0,0),0,1,0,1)
	water_map.texture_rd_rid = environment
	report(true,true,"等待附近网格")


func dispose() -> void:
	failed = true
	report(false,false,"已关闭")
	if not rd:
		return
	water_map.texture_rd_rid = RID()
	accel.dispose()
	for rid: RID in [environment,shadows,atlas,samples,stats,work,dispatches,light_data,linear_sampler,sampler,pipeline,shader]:
		if rid.is_valid():
			rd.free_rid(rid)


func clear_scene(viewer) -> void:
	source.clear()
	optics.clear_scene(viewer.probes.materials+[viewer.air.particles])
	var interfaces := [viewer.terrain.water.water,viewer.brushes.glass]
	for material: ShaderMaterial in interfaces:
		material.set_shader_parameter("room_atlas",null)
		material.set_shader_parameter("use_room_atlas",false)
	water_enabled = false
	lamp_positions = {}
	prior_table = null
	cached_inputs = PackedFloat32Array()
	paint_cache = PackedVector4Array()
	emitter_index.clear()
	anchor_key.clear()
	anchor_owners.clear()
	anchor_slots.clear()
	nearby_anchors.clear()
	session += 1
	stamp += 1
	pending = []
	mutex.lock()
	edits = []
	mailbox = {}
	active = 0
	viewing = false
	room_visible = false
	measured = PackedInt32Array()
	mutex.unlock()
	RenderingServer.call_on_render_thread(retire_world)


func retire_world() -> void:
	scene_input = {}
	refresh_blocks.clear()
	if failed or not ready:
		return
	rooms.clear()
	rd.buffer_clear(shadows,0,Shadows.TILES*16)
	face = -1
	capture_key = Vector3.INF
	room_slot = -1
	previous_size = Vector2i.ZERO
	last_stamp = -1
	rd.texture_clear(environment,Color(0,0,0,0),0,1,0,1)
	accel.dispose()
	accel = Acceleration.new()
	accel.initialize(rd)
	if accel.failed:
		failed = true
		report(true,false,"无法分配场景加速结构")


func invalidate(box: AABB) -> void:
	if ready:
		pending.append(box)


func summary() -> String:
	mutex.lock()
	var text := "不可用 · "+status
	var fresh := measured.size()>=8 and Time.get_ticks_msec()-last_readback<1500
	var queries := 0
	if fresh:
		for i in 5:
			queries += measured[i]
	if ready:
		text = "构建中 · 等待场景光场"
		if viewing:
			var state := "资源受限" if limited else ("构建中" if active<=0 or queries<=0 else ("局部覆盖" if partial else "运行中"))
			text = "硬件查询 · %s · %d 实例"%[state,active]
			if fresh:
				text += "\n间接 %d  可见性 %d\n反射 %d  接触 %d\n命中 %d  贡献采样 %d" % [
					measured[0],measured[1],measured[2]+measured[4],measured[3],measured[5],measured[6]]
				text += "\n静态阴影补算 %d" % measured[7]
			else:
				text += "\n等待 GPU 返回本轮查询计数"
	mutex.unlock()
	return text


func write4(data: PackedFloat32Array, index: int, p: Vector3, w: float) -> void:
	data[index*4] = p.x
	data[index*4+1] = p.y
	data[index*4+2] = p.z
	data[index*4+3] = w


# Capture only stable, small scene facts. Geometry arrays are published
# once and never mutated while the render thread is using the snapshot.
func anchor_slot(identity: Array) -> int:
	if anchor_slots.has(identity):
		return anchor_slots[identity]
	var slot := hash(identity)&16383
	var first := slot
	while anchor_owners.has(slot):
		slot = (slot+1)&16383
		if slot==first:
			# Only recycle keys outside the active working set.
			while anchor_owners[slot] in nearby_anchors:
				slot = (slot+1)&16383
			anchor_slots.erase(anchor_owners[slot])
			break
	anchor_owners[slot] = identity
	anchor_slots[identity] = slot
	return slot


func warm_probes(viewer, focus: Vector3, data: PackedFloat32Array, table) -> void:
	var probes = viewer.probes
	var key := [Vector3i(focus.floor()),probes.accent_serial,viewer.terrain.rooms.generation,table.anchors,table.shadow_ids]
	if anchor_key!=key:
		anchor_key = key
		var priority := []
		for item in probes.accent:
			var p: Vector3 = item[0]
			if not probes.accepts_lamp(p) or p.distance_squared_to(focus)>144.:
				continue
			priority.append([p.distance_squared_to(focus)+item[2]*10.,p,item[1],0])
		for p: Vector3 in viewer.terrain.rooms.exits:
			priority.append([p.distance_squared_to(focus)+2.,p,0,0])
		for p: Vector3 in table.anchors:
			priority.append([p.distance_squared_to(focus)*.65,p,4,table.sources[p].id])
		priority.sort_custom(func(a,b):return a[1]<b[1] if a[0]==b[0] else a[0]<b[0])
		nearby_anchors = []
		for row in priority:
			var identity := [row[1],row[2],row[3]]
			if not nearby_anchors.has(identity):
				nearby_anchors.append(identity)
			if nearby_anchors.size()>=32:
				break
	for i in nearby_anchors.size():
		var identity: Array = nearby_anchors[i]
		write4(data,52+i,identity[0],anchor_slot(identity)+1)
	write4(data,3,focus,nearby_anchors.size())


func lighting_inputs(viewer, table) -> PackedFloat32Array:
	var paint: PackedVector4Array = viewer.terrain.trees.palette
	if is_same(prior_table,table) and paint_cache==paint and material_revision==viewer.brushes.assets.revision:
		return cached_inputs.duplicate()
	var data := PackedFloat32Array()
	data.resize(LIGHT_WORDS)
	paint_cache = paint
	material_revision = viewer.brushes.assets.revision
	for i in paint.size():
		var pigment := paint[i]
		write4(data,(TREE_WORD>>2)+i,Vector3(pigment.x,pigment.y,pigment.z),pigment.w)
	var layers: PackedVector4Array = viewer.brushes.assets.surfaces
	for i in mini(32,layers.size()):
		var layer := layers[i]
		write4(data,(Shadows.WORDS>>2)+i,Vector3(layer.x,layer.y,layer.z),layer.w)
	# Only a changed physical emitter invalidates indirect illumination.
	# Reordering or moving a shadow slot leaves its history intact.
	var mean: PackedFloat32Array = table.physical
	for i in table.points.size():
		var p: Vector3 = table.points[i]
		if lamp_positions.get(p)!=table.sources[p]:
			invalidate(AABB(p,Vector3.ZERO).grow(table.sources[p].radius))
		var identity: Vector4i = table.ids[i]
		data[ROOM_WORD+8+i] = emitter_index.get_or_add(identity,emitter_index.size()+2)
		write4(data,(CONTACT_WORD>>2)+i,p,mean[i*8+3])
		if i<table.shadow_ids.size():
			for k in 8:
				data[16+i*8+k] = mean[i*8+k]
	for p: Vector3 in lamp_positions:
		if not table.sources.has(p):
			invalidate(AABB(p,Vector3.ZERO).grow(lamp_positions[p].radius))
	lamp_positions = table.sources
	prior_table = table
	cached_inputs = data
	return cached_inputs.duplicate()


func submit(viewer) -> void:
	mutex.lock()
	var enabled_now := ready
	var valid_room := ready and room_visible
	var result_id := statistics_id
	var counts := measured
	mutex.unlock()
	if result_id>=0 and counts.size()>=8:
		viewer.frame_budget.ray_counts(result_id,counts)
	var probes = viewer.probes
	var reflect: bool = viewer.perspective and viewer.lighting.indirect and use_reflections
	var water: ShaderMaterial = viewer.terrain.water.water
	var glass: ShaderMaterial = viewer.brushes.glass
	if water_enabled!=(valid_room and reflect):
		water_enabled = valid_room and reflect
		for material: ShaderMaterial in [water,glass]:
			material.set_shader_parameter("room_atlas",water_map if water_enabled else null)
			material.set_shader_parameter("use_room_atlas",water_enabled)
	if not probes.texture or not probes.links or not probes.surfaces:
		mutex.lock()
		if viewing:
			stamp += 1
			viewing = false
			room_visible = false
			measured = PackedInt32Array()
		mailbox = {}
		mutex.unlock()
		return
	var focus: Vector3 = viewer.detail_center()
	focus.y = viewer.lighting_level()+.45
	var section := Vector3i(viewer.terrain.lower,viewer.terrain.upper,int(viewer.immersion))
	if domain!=section:
		domain = section
	var next := source.collect(viewer,focus)
	var motion := source.actors(viewer.entities,focus,viewer.frame_budget.pressure)
	if next or motion or optics.scene_ranges.is_empty():
		optics.scene_ranges = source.snapshot()
	if not enabled_now:
		pending.clear()
		return
	var table = viewer.lamp_table
	var data := lighting_inputs(viewer,table)
	write4(data,0,Vector3(probes.origin),table.shadow_ids.size())
	var sun: DirectionalLight3D = viewer.sun
	var color := sun.light_color.srgb_to_linear()
	write4(data,1,sun.global_basis.z,sun.light_energy if sun.visible else 0.0)
	write4(data,2,Vector3(color.r,color.g,color.b),viewer.flame_time)
	write4(data,(LIGHT_WORDS>>2)-1,Vector3(viewer.heat.x,viewer.heat.y,viewer.heat.z),viewer.heat.w)
	warm_probes(viewer,focus,data,table)
	var room: Vector3 = viewer.lighting.reflection_anchor
	if not room.is_finite() or not probes.accepts_lamp(room):
		room = Vector3(focus.floor())+Vector3(.5,.45,.5)
	write4(data,84,room,1. if viewer.lighting.reflection_room else 0.)
	var extent: PackedVector3Array = probes.capture_faces(room)
	write4(data,(ROOM_WORD>>2),extent[0]-room,0.)
	write4(data,(ROOM_WORD>>2)+1,extent[1]-room,0.)
	write4(data,89,Vector3(maxf(15.,float(viewer.size)*1.7),float("--no-ssr" not in OS.get_cmdline_user_args()),0.),0.)
	write4(data,92,Vector3(viewer.air.exchange.origin),1. if viewer.air.visible else 0.)
	var packet := {"lamp_ids":table.shadow_ids,"light":data,"pigment":viewer.brushes.shader.get_shader_parameter("pigment_map"),"finish":viewer.brushes.shader.get_shader_parameter("finish_map"),"palette":viewer.terrain.materials.texture,"room":room,"stamp":stamp,"session":session,"textures":[probes.texture,probes.links,probes.surfaces],
		"tail_pigment":viewer.brushes.shader.get_shader_parameter("tail_pigment_map"),
		"tail_finish":viewer.brushes.shader.get_shader_parameter("tail_finish_map"),
		"large_pigment":viewer.brushes.shader.get_shader_parameter("large_pigment_map"),
		"large_finish":viewer.brushes.shader.get_shader_parameter("large_finish_map"),
		"metal_mask":viewer.brushes.shader.get_shader_parameter("metal_mask"),
		"ice_glow":viewer.brushes.shader.get_shader_parameter("ice_glow"),
		"mineral_glow":viewer.brushes.shader.get_shader_parameter("mineral_glow"),"air":viewer.air.exchange.texture,
		"pressure":viewer.frame_budget.pressure,"busy":viewer.frame_budget.mean>16.6,
		"budget_id":viewer.frame_budget.sample_id,"headroom":viewer.frame_budget.headroom,
		"near":viewer.camera.near,"far":viewer.camera.far,"indirect":viewer.lighting.indirect,
		"shadows":viewer.lighting.shadows,"reflect":reflect,"ortho":not viewer.perspective,
		"smooth":viewer.terrain.get_cell(floori(focus.x),floori(focus.z),floori(focus.y))&(7<<16),
		"weights":viewer.frame_budget.ray_weights(),"budget":viewer.frame_budget}
	mutex.lock()
	viewing = true
	if not pending.is_empty():
		edits.append_array(pending)
		pending = []
	mailbox = packet
	mutex.unlock()


func frame_input() -> Dictionary:
	# The optics submission and both shadow renderers consume the same
	# immutable light table, transforms and palette throughout the frame.
	mutex.lock()
	var packet := mailbox if ready else {}
	mutex.unlock()
	return packet


func mark_regions(data: PackedFloat32Array, regions: Array[AABB], origin: Vector3i, margin: float, layer: int) -> void:
	var rows := {}
	for bounds in regions:
		var box := bounds.grow(margin)
		var lo := (Vector3i(box.position.floor())-origin).max(Vector3i.ZERO)
		var hi := (Vector3i(box.end.floor())-origin).min(Vector3i(63,2,63))
		if lo.x>hi.x or lo.y>hi.y or lo.z>hi.z:
			continue
		for y in range(lo.y,hi.y+1):
			for z in range(lo.z,hi.z+1):
				for chunk in range(lo.x>>4,(hi.x>>4)+1):
					var word := EDIT_WORD+(y*64+z)*4+chunk
					var a := maxi(0,lo.x-chunk*16)
					var b := mini(15,hi.x-chunk*16)
					rows[word] = int(rows.get(word,0)) | ((2<<b)-(1<<a))
	# Store each mask in separate numeric words to avoid NaN payloads.
	for word: int in rows:
		data[word+layer*MASK_WORDS] = rows[word]


# Use the merged static edit mask to prioritise nearby half-cell probes.
# Only enqueue whole blocks inside the current toroidal window. The normal
# traversal still visits all slots, even with continuous construction.
func schedule_probes(data: PackedFloat32Array, origin: Vector3i, reset: bool, edited: bool) -> void:
	if reset:
		refresh_blocks.clear()
		near_cursor = 0
		coarse_cursor = 0
		return
	var center := Vector3i(floori(data[12]),floori(data[13]),floori(data[14]))
	var low := center-Vector3i(8,0,8)
	var high := center+Vector3i(4,0,4)
	if edited:
		for z in range((low.z+3)&~3,high.z+1,4):
			for x in range((low.x+3)&~3,high.x+1,4):
				var block := Vector3i(x,center.y,z)
				var q := block-origin
				if q.x<0 or q.x>60 or q.z<0 or q.z>60 or q.y<0 or q.y>2:
					continue
				var start := EDIT_WORD+(q.y*64+q.z)*4+(q.x>>4)
				var mask := 15<<(q.x&15)
				for row in 4:
					var at := start+row*4
					if (int(data[at])|int(data[at+2*MASK_WORDS]))&mask:
						var pending_block: Vector2i = refresh_blocks.get(block,Vector2i(tick,0))
						refresh_blocks[block] = Vector2i(pending_block.x,0)
						break
	if frame%3!=0:
		return
	var best := INF
	var next := Vector3i.ZERO
	for block: Vector3i in refresh_blocks.keys():
		if block!=block.clamp(low,high):
			refresh_blocks.erase(block)
			continue
		var entry: Vector2i = refresh_blocks[block]
		var score := (block+Vector3i(2,0,2)-center).length_squared()+4*(entry.x-tick)
		if score<best:
			best = score
			next = block
	if best<INF:
		data[89*4+3] = 1+refresh_blocks[next].y
		write4(data,90,Vector3(next),data[90*4+3])


func affected_faces(point: Vector3, box: AABB) -> int:
	var delta := box.get_center()-point
	var half := box.size*.5+Vector3.ONE*.08
	var distance := (delta.abs()-half).max(Vector3.ZERO)
	if distance.length_squared()>144.:
		return 0
	var mask := 0
	for i in 3:
		var edge := maxf(distance[(i+1)%3],distance[(i+2)%3])
		if half[i]+delta[i]>=edge:
			mask |= 1<<(2*i)
		if half[i]-delta[i]>=edge:
			mask |= 2<<(2*i)
	return mask


func choose_room(center: Vector3, reset: bool, regions: Array[AABB]) -> void:
	if reset:
		rooms.clear()
		capture_key = Vector3.INF
		staging = 0
		face = -1
	for region in regions:
		for key: Vector3 in rooms:
			rooms[key].dirty |= affected_faces(key,region)
		if capture_key.is_finite() and face>=0:
			var new_mask := affected_faces(capture_key,region)
			outstanding |= new_mask
			capture_mask |= new_mask
	var prior: Dictionary = rooms.get(center,{})
	room_slot = prior.get("slot",-1)
	if not prior.is_empty():
		prior.used = tick
	if center!=capture_key:
		capture_key = center
		face = -1
		outstanding = 0
		capture_mask = 0
	if not outstanding:
		outstanding = prior.get("dirty",63)
		if not outstanding and tick-prior.baked>=120:
			outstanding = 63
		capture_mask = outstanding
	face = -1
	for i in 6:
		if outstanding&(1<<i):
			face = i
			break


func finish_face() -> void:
	if face<0:
		return
	outstanding &= ~(1<<face)
	if outstanding:
		return
	face = -1
	capture_mask = 0
	var next := 0
	if rooms.has(capture_key):
		next = rooms[capture_key].slot
	elif rooms.size()>=8:
		var oldest := Vector3.ZERO
		var time := tick+1
		for pos in rooms:
			if rooms[pos].used<time:
				time = rooms[pos].used
				oldest = pos
		next = rooms[oldest].slot
		rooms.erase(oldest)
	else:
		var used := {staging:true}
		for entry in rooms.values():
			used[entry.slot] = true
		while used.has(next):
			next += 1
	rooms[capture_key] = {"slot":staging,"baked":tick,"used":tick,"dirty":0}
	staging = next


func read_stats(bytes: PackedByteArray, serial: int, generation: int, request: int) -> void:
	mutex.lock()
	if not mailbox.is_empty() and mailbox.session==serial and mailbox.stamp==generation:
		measured = bytes.to_int32_array()
		last_readback = Time.get_ticks_msec()
		statistics_id = request
	waiting = false
	mutex.unlock()


func bindings(buffers: RenderSceneBuffersRD, packet: Dictionary) -> RID:
	var resources := [accel.tlas,accel.records,optics.maps.glossy,buffers.get_depth_layer(0),
		buffers.get_texture(&"forward_clustered",&"normal_roughness")]
	for texture: ImageTexture in packet.textures:
		resources.append(RenderingServer.texture_get_rd_texture(texture.get_rid()))
	resources.append_array([light_data,stats,samples,atlas,environment])
	resources.append(RenderingServer.texture_get_rd_texture(packet.air.get_rid()))
	resources.append(optics.maps.velocity)
	resources.append(shadows)
	resources.append(RenderingServer.texture_get_rd_texture(packet.palette.get_rid()))
	resources.append_array([optics.maps.diffuse,optics.maps.clear_hdr,optics.maps.hierarchy,optics.maps.beam,optics.maps.local_light,
		RenderingServer.texture_get_rd_texture(packet.pigment.get_rid()),RenderingServer.texture_get_rd_texture(packet.finish.get_rid()),
		work,dispatches,optics.maps.clouds,optics.layer("front"),optics.layer("interface_gloss"),
		RenderingServer.texture_get_rd_texture(optics.frame.textures[4].get_rid()),optics.maps.bricks,
		RenderingServer.texture_get_rd_texture(packet.large_pigment.get_rid()),RenderingServer.texture_get_rd_texture(packet.large_finish.get_rid()),
		RenderingServer.texture_get_rd_texture(packet.metal_mask.get_rid()),RenderingServer.texture_get_rd_texture(packet.ice_glow.get_rid()),
		RenderingServer.texture_get_rd_texture(packet.mineral_glow.get_rid()),optics.distances.table,optics.distances.storage,RenderingServer.texture_get_rd_texture(optics.frame.aperture.get_rid()),optics.maps.signals,optics.maps.screen_blocks,
		optics.depth_pages.targets.sun.color,optics.depth_pages.targets.lamps.color,
		optics.depth_pages.targets.moving_sun.color,optics.depth_pages.targets.moving_lamps.color,optics.sky_buffer,
		RenderingServer.texture_get_rd_texture(optics.frame.residual.get_rid()),
		RenderingServer.texture_get_rd_texture(packet.tail_pigment.get_rid()),RenderingServer.texture_get_rd_texture(packet.tail_finish.get_rid()),
		RenderingServer.texture_get_rd_texture(optics.frame.blade.get_rid())])
	var uniforms: Array[RDUniform] = []
	for index in resources.size():
		if not resources[index].is_valid():
			return RID()
		var descriptor := RDUniform.new()
		descriptor.binding = index
		if index==0:
			descriptor.uniform_type = RenderingDevice.UNIFORM_TYPE_ACCELERATION_STRUCTURE
		elif index in [2,12,17,20,21,28,39,40]:
			descriptor.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		elif (index>=3 and index<=7) or index==13 or index in [14,16,18,19,22,23,26,27,29,30,31,32,33,34,35,38,41,42,43,44,46,47,48,49]:
			descriptor.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
			descriptor.add_id(optics.filtered if index in [38,49] else (linear_sampler if index in [22,23,31,32,33,34,35,47,48] else sampler))
		else:
			descriptor.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		descriptor.add_id(resources[index])
		uniforms.append(descriptor)
	return UniformSetCacheRD.get_cache(shader,0,uniforms)


func _render_callback(kind: int, render: RenderData) -> void:
	if kind!=effect_callback_type or failed or not ready or optics.frame.is_empty():
		return
	var buffers: RenderSceneBuffersRD = render.get_render_scene_buffers()
	if not buffers or buffers.get_view_count()!=1 or not buffers.has_texture(&"forward_clustered",&"normal_roughness"):
		return
	var packet: Dictionary = optics.frame.rays
	if packet.is_empty():
		return
	mutex.lock()
	var regions := edits
	edits = []
	mutex.unlock()
	if not is_same(scene_input,optics.frame.ranges):
		scene_input = optics.frame.ranges
		accel.commit(scene_input)
	tick += 1
	rd.capture_timestamp("fort/accel/start")
	accel.advance(packet.pressure,packet.busy,packet.budget)
	rd.capture_timestamp("fort/accel/%d/%d/%d/end"%[accel.triangles,accel.submitted_instances,accel.built])
	if accel.failed:
		failed = true
		report(true,false,"场景加速结构不可用")
		return
	mutex.lock()
	active = accel.active
	if not active:
		room_visible = false
	partial = not accel.queue.is_empty() or accel.shadows.excluded
	limited = accel.limited
	var readback := not waiting and tick%15==1
	mutex.unlock()
	if accel.active==0 or accel.rebuild:
		optics.ray_complete = not partial and not accel.rebuild
		last_stamp = -1
		return
	var scene := render.get_render_scene_data()
	var eye := scene.get_cam_transform()
	var size := buffers.get_internal_size()
	var scene_changed: bool = packet.stamp!=last_stamp or packet.session!=last_session
	var reuse: bool = optics.reproject and previous_clip==optics.last and not scene_changed and previous_size!=Vector2i.ZERO and previous.basis.z.dot(eye.basis.z)>.92 and previous.origin.distance_to(eye.origin)<1.
	var lights: PackedFloat32Array = packet.light.duplicate()
	write4(lights,85,previous.origin,previous_exposure)
	write4(lights,86,previous.basis.x,optics.frame.exposure)
	write4(lights,87,previous.basis.y,0.)
	write4(lights,88,previous.basis.z,0.)
	# A recut mesh or a caster entering the ray radius changes the TLAS,
	# but the last irradiance measurement in an unchanged room is still valid.
	var refreshed: Array[AABB] = []
	refreshed.assign(accel.shadows.changed_cells.values())
	var moving_changes := accel.motion_edits
	accel.motion_edits = []
	# Rasterize the union of edits into 16-cell row masks. No region
	# count limit or atlas-wide reset. Moving occluders only affect contacts.
	var grid_origin := Vector3i(int(lights[0]),int(lights[1]),int(lights[2]))
	mark_regions(lights,regions,grid_origin,2.,0)
	mark_regions(lights,moving_changes,grid_origin,.65,1)
	mark_regions(lights,refreshed,grid_origin,2.,2)
	var update_probes := not regions.is_empty() or not refreshed.is_empty()
	lights[90*4+3] = float(update_probes or not moving_changes.is_empty())
	if packet.indirect:
		schedule_probes(lights,grid_origin,scene_changed,update_probes)
	lights[91*4] = optics.frame.ceiling
	lights[91*4+1] = optics.frame.params[17] if optics.frame.clouds else 0.
	lights[91*4+2] = optics.frame.params[19]
	lights[91*4+3] = optics.frame.bricks
	var matrices := PackedFloat32Array()
	optics.write_matrix(matrices,optics.current_inverse_clip)
	optics.write_matrix(matrices,optics.current_clip)
	optics.write_matrix(matrices,previous_clip*Projection(Transform3D(Basis.IDENTITY,eye.origin-previous.origin)))
	for i in matrices.size():
		lights[MATRIX_WORD+i] = matrices[i]
	lights[88*4+3] = float(packet.ortho)
	lights[89*4+2] = float(accel.has_mobile or not accel.actors.is_empty())
	# Mark only cells whose replacement TLAS has not reached the GPU.
	# They cannot contribute stale reflections or regenerate shadow pages.
	accel.defer_changes(regions+refreshed,moving_changes)
	accel.shadows.prepare(lights,scene_changed,packet.lamp_ids)
	choose_room(packet.room,scene_changed,regions)
	lights[ROOM_WORD+3] = rooms.get(packet.room,{}).get("dirty",63)
	lights[ROOM_WORD+7] = capture_mask
	var pages = optics.depth_pages
	write4(lights,(RASTER_WORD>>2),pages.origin,pages.span if packet.shadows and not pages.fixed.dirty else 0.)
	write4(lights,(RASTER_WORD>>2)+1,pages.prior_sun,float(pages.max_lights) if not pages.moving.dirty else -1.)
	for i in pages.slots.size():
		lights[RASTER_WORD+8+i] = pages.slots[i]
	var bytes := lights.to_byte_array()
	rd.buffer_update(light_data,0,bytes.size(),bytes)
	rd.buffer_clear(stats,0,64)
	rd.buffer_clear(work,0,64)
	var table := bindings(buffers,packet)
	if not table.is_valid():
		mutex.lock()
		edits.append_array(regions)
		mutex.unlock()
		accel.motion_edits.append_array(moving_changes)
		for bounds in refreshed:
			accel.shadows.mark(bounds)
		previous_size = Vector2i.ZERO
		return
	var short_frame: bool = packet.busy or packet.pressure
	var capture: bool = packet.reflect and not packet.ortho and face>=0 and (not short_frame or tick%3==0)
	if capture and accel.shadows.intersects_missing(packet.room,8.):
		capture = false
	var grid := Vector2i(256,176)
	var constants := PackedFloat32Array([eye.origin.x,eye.origin.y,eye.origin.z,frame,
		eye.basis.x.x,eye.basis.x.y,eye.basis.x.z,packet.near,eye.basis.y.x,eye.basis.y.y,eye.basis.y.z,packet.far,
		eye.basis.z.x,eye.basis.z.y,eye.basis.z.z,8. if packet.pressure else 12.]).to_byte_array()
	constants.append_array(PackedInt32Array([near_cursor,coarse_cursor,PROBE_RAYS,contact_cursor]).to_byte_array())
	var limits := [9216,4096,12288,8192]
	if packet.ortho:
		limits = [4096,2048,0,0]
	var weights: Vector3 = packet.weights.min(Vector3.ONE)*(.76 if short_frame else 1.)
	if capture:
		limits[2] -= 4096
	# Change the number of probe pairs visited, never the integration
	# pattern of a stationary probe when frame time crosses the budget.
	var pairs := floori(limits[0]*weights.x/(2.*PROBE_RAYS)) if packet.indirect else 0
	var quota := PackedInt32Array([grid.x,grid.y,0,packet.stamp,staging,face if capture else -1,room_slot,int(reuse),
		pairs*2*PROBE_RAYS,
		int(limits[1]*weights.y) if packet.indirect and packet.shadows else 0,
		int(limits[2]*weights.z) if packet.reflect else 0,int(limits[3]*weights.z) if packet.shadows else 0])
	constants.append_array(quota.to_byte_array())
	rd.capture_timestamp("fort/rays/%d/start"%tick)
	var list := -1
	var group := ""
	var phases := {-3:"paths",0:"probe",2:"secondary",3:"cache",6:"gloss",8:"resolve"}
	var last_stage := 9 if capture and outstanding==(1<<face) else 8
	var stages := range(-3,last_stage+1)
	stages.insert(4,10)
	for stage in stages:
		if stage==-2 and (not packet.shadows or not accel.shadows.ready):
			continue
		if stage==-1 and (not update_probes or scene_changed):
			continue
		if stage==7 and quota[10]==0:
			continue
		if phases.has(stage):
			if list>=0:
				rd.compute_list_end()
				rd.capture_timestamp("fort/"+group+"/end")
			group = phases[stage]
			rd.capture_timestamp("fort/"+group+"/start")
			list = rd.compute_list_begin()
			rd.compute_list_bind_compute_pipeline(list,pipeline)
			rd.compute_list_bind_uniform_set(list,table,0)
		constants.encode_s32(88,stage)
		rd.compute_list_set_push_constant(list,constants,constants.size())
		match stage:
			-3: rd.compute_list_dispatch(list,4,24,1)
			-2: rd.compute_list_dispatch(list,16 if short_frame or packet.ortho else 32,1,1)
			-1: rd.compute_list_dispatch(list,32,32,1)
			0: rd.compute_list_dispatch(list,1,1,1)
			3,10: rd.compute_list_dispatch_indirect(list,dispatches,32)
			1,5: rd.compute_list_dispatch(list,1,1,1)
			2,6: rd.compute_list_dispatch_indirect(list,dispatches,0 if stage==2 else 16)
			4,7: rd.compute_list_dispatch(list,grid.x>>3,grid.y>>3,1)
			8: rd.compute_list_dispatch(list,(size.x+7)>>3,(size.y+7)>>3,1)
			9: rd.compute_list_dispatch(list,4,4,6)
		if stage==10 or (stage<last_stage and not phases.has(stage+1)):
			rd.compute_list_add_barrier(list)
	rd.compute_list_end()
	rd.capture_timestamp("fort/"+group+"/end")
	rd.capture_timestamp("fort/rays/end")
	contact_cursor = (contact_cursor+quota[11])%0x40000000
	# One near job and one interleaved coarse/anchor job per pair. The
	# coarse schedule repeats after 9 groups of 128 (64 of 144 mid probes).
	coarse_cursor = (coarse_cursor+pairs)%(9*128)
	if lights[89*4+3]>0.:
		var block := Vector3i(int(lights[360]),int(lights[361]),int(lights[362]))
		var entry: Vector2i = refresh_blocks[block]
		entry.y += pairs
		if entry.y>=128:
			refresh_blocks.erase(block)
		else:
			refresh_blocks[block] = entry
	else:
		near_cursor = (near_cursor+pairs)%4096
	var keys := lights.slice(Shadows.OFFSET*4,Shadows.WORDS)
	if not packet.shadows:
		keys.fill(0.)
	optics.receive_visibility(shadows,keys,Vector3(lights[12],lights[13],lights[14]))
	previous_clip = optics.current_clip
	optics.ray_complete = not partial and not accel.rebuild
	mutex.lock()
	room_visible = packet.reflect and room_slot>=0
	mutex.unlock()
	if readback:
		mutex.lock()
		waiting = true
		mutex.unlock()
		if rd.buffer_get_data_async(stats,read_stats.bind(packet.session,packet.stamp,tick),0,32)!=OK:
			mutex.lock()
			waiting = false
			mutex.unlock()
	if capture:
		finish_face()
	frame = (frame+1)&65535
	last_stamp = packet.stamp
	last_session = packet.session
	previous = eye
	previous_exposure = optics.frame.exposure
	previous_size = size
