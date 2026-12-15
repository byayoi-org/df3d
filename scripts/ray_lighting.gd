extends CompositorEffect

const Scene = preload("res://scripts/ray_scene.gd")
const Acceleration = preload("res://scripts/ray_acceleration.gd")
const Program = preload("res://shaders/fortress_rays.glsl")
const MAX_SAMPLES := 256*176
const Shadows = preload("res://scripts/shadow_pages.gd")
const MATRIX_WORD := Shadows.WORDS+32*4+48
const LIGHT_WORDS := MATRIX_WORD+48+32*8
var optics
var previous_clip := Projection()
const MAX_PROBES := 65536
const STRIDE := 208
var source := Scene.new()
var accel := Acceleration.new()
var mutex := Mutex.new()
var mailbox := {}
var submitted: Variant
var pending: Array[AABB] = []
var edits: Array[AABB] = []
var viewing := false
var use_reflections := "--no-reflections" not in OS.get_cmdline_user_args()
var water_map := Texture2DRD.new()
var room_visible := false
var water_enabled := false
var hardware_gloss := false
var lamp_positions := {}
var stamp := 1
var domain := Vector3i(-1,-1,-1)
var session := 0
var supported := false
var ready := false
var status := "正在初始化"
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
var previous_tan := Vector2.ONE
var previous_size := Vector2i.ZERO
var previous_grid := Vector2i.ZERO
var last_stamp := -1
var last_session := -1
var waiting := false
var failed := false
var rooms := {}
var staging := 0
var capture_key := Vector3.INF
var face := -1
var room_slot := -1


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
	work = rd.storage_buffer_create(64+12288*16+8192*48+MAX_SAMPLES*16)
	dispatches = rd.storage_buffer_create(32,PackedByteArray(),RenderingDevice.STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT)
	shadows = rd.storage_buffer_create(Shadows.BYTES)
	samples = rd.storage_buffer_create(MAX_SAMPLES*64*2)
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
	for material: ShaderMaterial in viewer.probes.materials:
		if material not in interfaces:
			material.set_shader_parameter("hardware_gloss",false)
	water_enabled = false
	hardware_gloss = false
	lamp_positions.clear()
	session += 1
	stamp += 1
	pending = []
	mutex.lock()
	edits = []
	mailbox = {}
	submitted = source.snapshot()
	active = 0
	viewing = false
	room_visible = false
	measured = PackedInt32Array()
	mutex.unlock()
	RenderingServer.call_on_render_thread(retire_world)


func retire_world() -> void:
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
	if accel.pool.is_empty() and accel.queue.is_empty():
		return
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
	var text := status
	if ready and not viewing:
		text = "硬件查询 · 等待场景光场"
	elif ready and active>0:
		text = "硬件查询 · %d 实例%s" % [active," · 显存受限" if limited else (" · 构建中" if partial else "")]
		if measured.size()>=8:
			text += "\n间接 %d  可见性 %d\n反射 %d  接触 %d\n命中 %d  贡献采样 %d" % [
				measured[0],measured[1],measured[2]+measured[4],measured[3],measured[5],measured[6]]
			text += "\n静态阴影补算 %d" % measured[7]
		else:
			text += "\n等待 GPU 返回查询计数"
	mutex.unlock()
	return text


func write4(data: PackedFloat32Array, index: int, p: Vector3, w: float) -> void:
	data[index*4] = p.x
	data[index*4+1] = p.y
	data[index*4+2] = p.z
	data[index*4+3] = w


# Capture only stable, small scene facts. Geometry arrays are published
# once and never mutated while the render thread is using the snapshot.
func submit(viewer) -> void:
	mutex.lock()
	var enabled_now := ready
	var valid_room := ready and room_visible
	var traced := ready and active>0 and not partial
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
	if hardware_gloss!=(traced and reflect):
		hardware_gloss = traced and reflect
		for material: ShaderMaterial in probes.materials:
			if material!=water and material!=glass:
				material.set_shader_parameter("hardware_gloss",hardware_gloss)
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
		stamp += 1
		domain = section
	var next := source.collect(viewer,focus)
	var motion := source.actors(viewer.entities,focus,viewer.frame_budget.pressure)
	var changes: Variant = null
	if next or motion or optics.scene_ranges.is_empty():
		changes = source.snapshot()
		optics.scene_ranges = changes
	if not enabled_now:
		pending.clear()
		return
	var data := PackedFloat32Array()
	data.resize(LIGHT_WORDS)
	var light_count := mini(Shadows.LAMPS,viewer.pool.size())
	write4(data,0,Vector3(probes.origin),light_count)
	var sun: DirectionalLight3D = viewer.sun
	var color := sun.light_color.srgb_to_linear()
	write4(data,1,sun.global_basis.z,sun.light_energy if sun.visible else 0.0)
	write4(data,2,Vector3(color.r,color.g,color.b),viewer.flame_time)
	var anchors: Array = viewer.terrain.rooms.exits.duplicate()
	var lights := {}
	var index := 0
	for p: Vector3 in viewer.pool:
		if index==light_count:
			break
		var lamp: Dictionary = viewer.pool[p]
		lights[p] = lamp.light_color
		if lamp_positions.get(p)!=lamp.light_color:
			invalidate(AABB(p-Vector3.ONE*.5,Vector3.ONE))
		color = lamp.light_color.srgb_to_linear()
		write4(data,4+2*index,p,lamp.radius)
		write4(data,5+2*index,Vector3(color.r,color.g,color.b),lamp.light_energy)
		anchors.append(p)
		index += 1
	for p: Vector3 in lamp_positions:
		if not lights.has(p):
			invalidate(AABB(p-Vector3.ONE*.5,Vector3.ONE))
	lamp_positions = lights
	var used := {}
	for p: Vector3 in anchors:
		var slot := hash(Vector3i((p*4).floor()))&16383
		if not used.has(slot):
			write4(data,52+used.size(),p,slot+1)
			used[slot] = true
		if used.size()==32:
			break
	write4(data,3,focus,used.size())
	var room: Vector3 = viewer.lighting.reflection_anchor
	if not room.is_finite() or not probes.accepts_lamp(room):
		room = Vector3(focus.floor())+Vector3(.5,.45,.5)
	write4(data,84,room,1. if viewer.lighting.reflection_room else 0.)
	write4(data,89,Vector3(maxf(15.,float(viewer.size)*1.7),float("--no-ssr" not in OS.get_cmdline_user_args()),0.),0.)
	write4(data,92,Vector3(viewer.air.exchange.origin),1. if viewer.air.visible else 0.)
	var layers: PackedVector4Array = viewer.brushes.assets.reflectance
	for i in mini(32,layers.size()):
		var layer := layers[i]
		write4(data,Shadows.WORDS/4+i,Vector3(layer.x,layer.y,layer.z),layer.w)
	var packet := {"light":data,"pigment":viewer.brushes.shader.get_shader_parameter("pigment_tail"),"finish":viewer.brushes.shader.get_shader_parameter("finish_tail"),"palette":viewer.terrain.materials.texture,"room":room,"stamp":stamp,"session":session,"textures":[probes.texture,probes.links,probes.surfaces],
		"air":viewer.air.exchange.texture,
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
	if changes!=null:
		submitted = changes
	mailbox = packet
	mutex.unlock()


func choose_room(center: Vector3, changed: bool, regions: Array[AABB]) -> void:
	if changed:
		rooms.clear()
		capture_key = Vector3.INF
		staging = 0
		face = -1
	for region: AABB in regions:
		for key: Vector3 in rooms.keys():
			if region.has_point(key):
				rooms.erase(key)
		if region.has_point(capture_key):
			face = -1
	var prior: Dictionary = rooms.get(center,{})
	room_slot = prior.get("slot",-1)
	if not prior.is_empty():
		prior.used = tick
	if center!=capture_key:
		capture_key = center
		face = -1
	if face<0 and (prior.is_empty() or tick-prior.baked>=120):
		face = 0


func finish_face() -> void:
	if face<0:
		return
	face += 1
	if face<6:
		return
	face = -1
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
	rooms[capture_key] = {"slot":staging,"baked":tick,"used":tick}
	staging = next


func read_stats(bytes: PackedByteArray, serial: int, generation: int, request: int) -> void:
	mutex.lock()
	if not mailbox.is_empty() and mailbox.session==serial and mailbox.stamp==generation:
		measured = bytes.to_int32_array()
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
		RenderingServer.texture_get_rd_texture(packet.pigment.get_rid(),true),RenderingServer.texture_get_rd_texture(packet.finish.get_rid()),
		work,dispatches,optics.maps.clouds,optics.depth_pages.targets.front.color,optics.maps.interface_gloss,
		RenderingServer.texture_get_rd_texture(optics.frame.textures[4].get_rid()),optics.maps.bricks])
	var uniforms: Array[RDUniform] = []
	for index in resources.size():
		var descriptor := RDUniform.new()
		descriptor.binding = index
		if index==0:
			descriptor.uniform_type = RenderingDevice.UNIFORM_TYPE_ACCELERATION_STRUCTURE
		elif index in [2,12,17,20,21,28]:
			descriptor.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		elif (index>=3 and index<=7) or index==13 or index in [14,16,18,19,22,23,26,27,29,30]:
			descriptor.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
			descriptor.add_id(linear_sampler if index in [22,23] else sampler)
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
	mutex.lock()
	var packet := mailbox
	var regions := edits
	if not packet.is_empty():
		edits = []
	var changes: Variant = submitted
	submitted = null
	mutex.unlock()
	if changes!=null:
		accel.commit(changes)
	if packet.is_empty():
		return
	tick += 1
	rd.capture_timestamp("fort/accel/start")
	accel.advance(packet.pressure,packet.busy,packet.budget)
	rd.capture_timestamp("fort/accel/end")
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
	if accel.active==0:
		last_stamp = -1
		return
	var scene := render.get_render_scene_data()
	var eye := scene.get_cam_transform()
	var proj := scene.get_cam_projection()
	var tangent := Vector2(1./proj.x.x,-1./proj.y.y)
	var size := buffers.get_internal_size()
	var changed: bool = packet.stamp!=last_stamp or packet.session!=last_session
	var reuse := not changed and previous_size==size and previous.basis.z.dot(eye.basis.z)>.92 and previous.origin.distance_to(eye.origin)<1.
	var lights: PackedFloat32Array = packet.light.duplicate()
	write4(lights,85,previous.origin,0.)
	write4(lights,86,previous.basis.x,previous_tan.x)
	write4(lights,87,previous.basis.y,previous_tan.y)
	write4(lights,88,previous.basis.z,0.)
	if not changed:
		for bounds: AABB in accel.shadows.changed_cells.values():
			regions.append(bounds)
	if regions.size()>32:
		rd.buffer_clear(atlas,0,MAX_PROBES*STRIDE)
		changed = true
		reuse = false
		regions.clear()
	lights[90*4+3] = regions.size()
	lights[91*4] = optics.frame.ceiling
	lights[91*4+1] = optics.frame.params[17] if optics.frame.clouds else 0.
	lights[91*4+2] = optics.frame.params[19]
	lights[91*4+3] = optics.frame.bricks
	for i in regions.size():
		var box := regions[i].grow(2.)
		write4(lights,MATRIX_WORD/4+12+i*2,box.position,1.)
		write4(lights,MATRIX_WORD/4+13+i*2,box.end,1.)
	var matrices := PackedFloat32Array()
	optics.write_matrix(matrices,optics.last.inverse())
	optics.write_matrix(matrices,optics.last)
	optics.write_matrix(matrices,previous_clip)
	for i in matrices.size():
		lights[MATRIX_WORD+i] = matrices[i]
	lights[88*4+3] = float(packet.ortho)
	lights[89*4+2] = float(accel.has_mobile or not accel.actors.is_empty())
	accel.shadows.prepare(lights,changed)
	var bytes := lights.to_byte_array()
	rd.buffer_update(light_data,0,bytes.size(),bytes)
	rd.buffer_clear(stats,0,64)
	rd.buffer_clear(work,0,64)
	var table := bindings(buffers,packet)
	if not table.is_valid():
		failed = true
		report(true,false,"光追场景数据未绑定")
		return
	choose_room(packet.room,changed,regions)
	var short_frame: bool = packet.busy or packet.pressure
	var capture: bool = packet.reflect and face>=0 and (not short_frame or tick%3==0)
	if capture and accel.shadows.intersects_missing(packet.room,8.):
		capture = false
	var grid := Vector2i(224,160) if short_frame else Vector2i(256,176)
	var constants := PackedFloat32Array([eye.origin.x,eye.origin.y,eye.origin.z,frame,
		eye.basis.x.x,eye.basis.x.y,eye.basis.x.z,0.,eye.basis.y.x,eye.basis.y.y,eye.basis.y.z,0.,
		eye.basis.z.x,eye.basis.z.y,eye.basis.z.z,0.,tangent.x,tangent.y,packet.near,packet.far]).to_byte_array()
	var limits := [12288,8192,20480,12288]
	if packet.smooth:
		limits = [8192,6144,32768,6144]
	if packet.ortho:
		limits = [4096,2048,0,0]
	var weights: Vector3 = packet.weights
	var quota := PackedInt32Array([grid.x,grid.y,0,packet.stamp,staging,face if capture else -1,room_slot,int(reuse and grid==previous_grid),
		int(limits[0]*weights.x) if packet.indirect else 0,
		int(limits[1]*weights.y) if packet.indirect and packet.shadows else 0,
		int(limits[2]*weights.z) if packet.reflect else 0,int(limits[3]*weights.z) if packet.shadows else 0])
	constants.append_array(quota.to_byte_array())
	rd.capture_timestamp("fort/rays/%d/start"%tick)
	var list := -1
	var group := ""
	var phases := {-3:"paths",0:"probe",2:"secondary",3:"cache",6:"gloss",7:"resolve"}
	var last_stage := 8 if capture and face==5 else 7
	for stage in range(-3,last_stage+1):
		if stage==-2 and (not packet.shadows or not accel.shadows.ready):
			continue
		if stage==-1 and (regions.is_empty() or changed):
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
			0,3: rd.compute_list_dispatch(list,2,2,1)
			1,5: rd.compute_list_dispatch(list,1,1,1)
			2,6: rd.compute_list_dispatch_indirect(list,dispatches,0 if stage==2 else 16)
			4: rd.compute_list_dispatch(list,grid.x/8,grid.y/8,1)
			7: rd.compute_list_dispatch(list,(size.x+7)/8,(size.y+7)/8,1)
			8: rd.compute_list_dispatch(list,4,4,6)
		if stage<last_stage and not phases.has(stage+1):
			rd.compute_list_add_barrier(list)
	rd.compute_list_end()
	rd.capture_timestamp("fort/"+group+"/end")
	rd.capture_timestamp("fort/rays/end")
	var keys := lights.slice(Shadows.OFFSET*4,Shadows.WORDS)
	if not packet.shadows:
		keys.fill(0.)
	optics.receive_visibility(shadows,keys,Vector3(lights[12],lights[13],lights[14]))
	previous_clip = optics.last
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
	previous_size = size
	previous_grid = grid
	previous_tan = tangent
