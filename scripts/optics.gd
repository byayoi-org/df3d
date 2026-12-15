extends CompositorEffect

# A camera owns its textures and projection history. All three callbacks
# use the same immutable inputs until the next depth prepass.
const Program = preload("res://shaders/fortress_optics.glsl")
const FORMAT := RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
const USAGE := RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
const SURFACE_MAPS := ["local_light","diffuse","glossy","clear_hdr","sun_filter","front","back","interface_gloss"]
const FOG_MAPS := ["fog0","fog1"]
const FRAME_WORDS := 239*4 # Through the twelve lamp shadow weights.
var rd: RenderingDevice
var shader := RID()
var pipeline := RID()
var nearest := RID()
var buffer := RID()
var mutex := Mutex.new()
var mailbox := {}
var frame := {}
var size := Vector2i.ZERO
var columns := Vector2i.ZERO
var cluster_size := Vector2i.ZERO
var slices := 0
var pitch := 0
var epoch := 0
var dirty := PackedFloat32Array()
var clouds := "--no-clouds" not in OS.get_cmdline_user_args()
var last_epoch := -1
var last := Projection()
var last_pose := Transform3D.IDENTITY
var slot := 0
var valid := false
var history_readable := false
var maps := {}
var atmosphere_key := Vector3.INF
var shared := {}
var retired: Array[RID] = []
var resized := false
var new_screen := false
var new_fog := false
var published := {}
var current_clip := Projection()
var current_inverse_clip := Projection()
var current_pose := Transform3D.IDENTITY
var resolved := false
var composited := false
var ray_complete := false
var metering_ready := false
var operational := false
var bound := false
var timings := {}
var last_timing := -1
var shadow_buffer := RID()
var empty_shadows := RID()
var scene_ranges := {}
var scatter := preload("res://scripts/scatter.gd").new()
var may_cull := false
var depth_pages := preload("res://scripts/optical_depth.gd").new()


class ResolvePass extends CompositorEffect:
	var owner_pass

	func _init(owner) -> void:
		owner_pass = owner
		effect_callback_type = EFFECT_CALLBACK_TYPE_PRE_OPAQUE
		access_resolved_depth = true
		needs_normal_roughness = true

	func _render_callback(kind: int, data: RenderData) -> void:
		if kind==effect_callback_type:
			owner_pass.resolve(data.get_render_scene_buffers())


class SkyPass extends CompositorEffect:
	var owner_pass

	func _init(owner) -> void:
		owner_pass = owner
		effect_callback_type = EFFECT_CALLBACK_TYPE_POST_SKY
		access_resolved_color = true
		access_resolved_depth = true

	func _render_callback(kind: int, data: RenderData) -> void:
		if kind==effect_callback_type:
			owner_pass.composite(data.get_render_scene_buffers())


func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_PRE_OPAQUE
	access_resolved_depth = true
	needs_normal_roughness = true
	for name in SURFACE_MAPS+FOG_MAPS:
		shared[name] = Texture2DRD.new()
	RenderingServer.call_on_render_thread(initialize)


func after_queries() -> CompositorEffect:
	return ResolvePass.new(self)


func after_sky() -> CompositorEffect:
	return SkyPass.new(self)


func initialize() -> void:
	rd = RenderingServer.get_rendering_device()
	var code := Program.get_spirv()
	if not rd or not code or code.compile_error_compute!="":
		push_error(code.compile_error_compute if code else Program.base_error)
		return
	shader = rd.shader_create_from_spirv(code)
	if not shader.is_valid():
		return
	pipeline = rd.compute_pipeline_create(shader)
	nearest = rd.sampler_create(RDSamplerState.new())
	scatter.initialize(rd)
	depth_pages.initialize(rd,nearest)
	buffer = rd.storage_buffer_create(4*FRAME_WORDS+4+4*depth_pages.CELLS)
	empty_shadows = rd.storage_buffer_create(16)
	operational = depth_pages.usable and pipeline.is_valid() and nearest.is_valid() and buffer.is_valid()


func close() -> void:
	operational = false
	for texture: Texture2DRD in shared.values():
		texture.texture_rd_rid = RID()
	scatter.close()
	depth_pages.close()
	for rid: RID in maps.values()+retired+[buffer,nearest,pipeline,shader,empty_shadows]:
		if rid.is_valid():
			rd.free_rid(rid)
	maps.clear()
	retired.clear()


func texture(extent: Vector2i, format := FORMAT) -> RID:
	var desc := RDTextureFormat.new()
	desc.width = extent.x
	desc.height = extent.y
	desc.format = format
	desc.usage_bits = USAGE
	return rd.texture_create(desc,RDTextureView.new())


func allocate(extent: Vector2i, reduced: bool) -> bool:
	var count := 48 if reduced else 64
	if extent==size and slices==count:
		return true
	var step := 16 if reduced else 12
	var grid := (extent+Vector2i.ONE*(step-1))/step
	var clusters := (extent+Vector2i.ONE*63)/64*Vector2i(1,16)
	var atlas := grid*Vector2i(8,count/8)+Vector2i(0,1)
	var next := {}
	if maps.is_empty():
		next = {"aerial":texture(Vector2i(128,32)), "clouds":texture(Vector2i(256,256)),
			"beam":texture(Vector2i(32,192)), "blank":texture(Vector2i.ONE),
			"bricks":texture(Vector2i(512,512),RenderingDevice.DATA_FORMAT_R16_SFLOAT)}
	if size!=extent:
		next.merge({"local_light":texture(extent*Vector2i(1,2)), "glossy":texture(extent), "diffuse":texture(extent),
			"interface_gloss":texture(extent),"clear_hdr":texture(extent),"sun_filter":texture(extent),
			"hierarchy":texture(Vector2i((extent.x+1)/2,extent.y+16),RenderingDevice.DATA_FORMAT_R32G32_SFLOAT),
			"clusters":texture(clusters,RenderingDevice.DATA_FORMAT_R32G32_UINT),
			"velocity":texture(extent,RenderingDevice.DATA_FORMAT_R16G16_SFLOAT)})
	var blocks := (grid+Vector2i.ONE*7)/8
	var extra := blocks.x*blocks.y*6 if not reduced else 1
	next.merge({"refine":texture(grid,RenderingDevice.DATA_FORMAT_R32G32_UINT),
		"fine":texture(Vector2i(512,((extra*4+511)/512)*count)),
		"fog0":texture(atlas),"fog1":texture(atlas)})
	if next.values().has(RID()) or (size!=extent and not depth_pages.resize_interfaces(extent,retired)):
		for rid: RID in next.values():
			if rid.is_valid():
				rd.free_rid(rid)
		return false
	for key in next:
		if maps.has(key):
			if shared.has(key) and shared[key].texture_rd_rid==maps[key]:
				retired.append(maps[key])
			else:
				rd.free_rid(maps[key])
		maps[key] = next[key]
	rd.texture_clear(maps.refine,Color(0,0,0,0),0,1,0,1)
	new_fog = true
	new_screen = new_screen or size!=extent
	resized = true
	size = extent
	columns = grid
	cluster_size = clusters
	slices = count
	pitch = step
	return true


# Texture2DRD replacement invalidates material uniform sets. Wait until
# Forward+ has finished both opaque and transparent draws before swapping.
func publish_maps() -> void:
	for key in shared:
		var rid: RID = maps[key] if maps.has(key) else depth_pages.targets[key].color
		if shared[key].texture_rd_rid!=rid:
			shared[key].texture_rd_rid = rid
	for rid: RID in retired:
		rd.free_rid(rid)
	retired.clear()
	resized = false


func invalidate() -> void:
	epoch += 1
	dirty.clear()


func clear_scene(materials: Array) -> void:
	invalidate()
	scene_ranges = {}
	mutex.lock()
	mailbox = {}
	valid = false
	mutex.unlock()
	if bound:
		for material: ShaderMaterial in materials:
			material.set_shader_parameter("fort_optics",false)
		bound = false
	RenderingServer.call_on_render_thread(retire_scene)


func retire_scene() -> void:
	frame = {}
	shadow_buffer = RID()
	depth_pages.reset()
	mutex.lock()
	valid = false
	mutex.unlock()


func invalidate_region(box: AABB) -> void:
	merge_region(dirty,box.grow(.4))


# Merge overlapping neighbourhoods first. At capacity expand the least
# expensive box instead of invalidating history for the entire viewport.
func merge_region(regions: PackedFloat32Array, box: AABB) -> void:
	var best := INF
	var offset := -1
	var merged := box
	for i in range(0,regions.size(),8):
		var p := Vector3(regions[i],regions[i+1],regions[i+2])
		var other := AABB(p,Vector3(regions[i+4],regions[i+5],regions[i+6])-p)
		var union := other.merge(box)
		var cost := union.get_volume()-other.get_volume()
		if cost<best:
			best = cost
			offset = i
			merged = union
	if regions.size()<256 and best>box.get_volume()*1.1:
		offset = regions.size()
		regions.resize(offset+8)
		merged = box
	for j in 3:
		regions[offset+j] = merged.position[j]
		regions[offset+4+j] = merged.end[j]


func merge_edits(dst: PackedFloat32Array, src: PackedFloat32Array) -> void:
	for i in range(0,src.size(),8):
		var p := Vector3(src[i],src[i+1],src[i+2])
		merge_region(dst,AABB(p,Vector3(src[i+4],src[i+5],src[i+6])-p))


func submit(viewer, dt: float) -> void:
	var probes = viewer.probes
	if not operational or not probes.texture or not probes.links or not probes.surfaces or not probes.residual:
		return
	var air = viewer.air
	var inside: bool = viewer.tour!=null and viewer.terrain.rooms.enclosed
	var count := mini(64,viewer.pool.size())
	var inputs := PackedFloat32Array()
	var sun: DirectionalLight3D = viewer.sun
	var color := sun.light_color.srgb_to_linear()
	var dir := sun.global_basis.z
	var origin := Vector3(probes.origin)
	var offset := Vector3(air.exchange.origin)
	var camera: Camera3D = viewer.camera
	var ortho := camera.projection==Camera3D.PROJECTION_ORTHOGONAL
	var extent := minf(camera.far, maxf(viewer.size*2.,30.) if ortho else (10. if inside else 30.))
	var climate: Vector3 = viewer.lighting.climate
	var phase: float = minf(1.,air.exchange.elapsed/air.exchange.STEP)
	inputs.append_array(PackedFloat32Array([origin.x,origin.y,origin.z,float(not inside),
		offset.x,offset.y,offset.z,float(air.visible),dir.x,dir.y,dir.z,sun.light_energy,
		color.r,color.g,color.b,air.sim,climate.x,climate.z,dt,phase,
		camera.near,camera.far,extent,float(ortho)]))
	var lamps := PackedFloat32Array()
	var shadow_weights := PackedFloat32Array()
	for p: Vector3 in viewer.pool:
		var source: Dictionary = viewer.pool[p]
		var tint: Color = source.light_color.srgb_to_linear()
		lamps.append_array(PackedFloat32Array([p.x,p.y,p.z,source.radius,tint.r,tint.g,tint.b,source.light_energy]))
		if viewer.shadow_weights.has(p):
			shadow_weights.append(viewer.shadow_weights[p])
	var focus: Vector3 = viewer.detail_center()
	focus.y = viewer.lighting_level()+.45
	var packet := {"settled":probes.remaining==0,"rays":viewer.lighting.rays.frame_input(),"sky":viewer.lighting.sky.get_shader_parameter("columns"),"section":not viewer.immersion and not viewer.tour and viewer.lighting.indirect,
		"inspection":viewer.interior.position,"inspect":viewer.interior.visible,"bricks":air.brick_count if air.visible and not viewer.frame_budget.reduced_fog else 0,"residual":probes.residual,"edits":dirty,"clouds":clouds,"ceiling":viewer.dims.z+36.,"ranges":scene_ranges,"focus":focus,"inside":inside,
		"shadows":viewer.lighting.shadows,"shadow_weights":shadow_weights,"budget":viewer.frame_budget,"textures":[probes.texture,probes.links,probes.surfaces,air.exchange.texture,air.scattering],
		"water_time":Vector2(viewer.terrain.water.wave_clock,viewer.terrain.water.clock),
		"reduced":viewer.frame_budget.reduced_fog,"epoch":epoch,"lamps":lamps,"params":inputs,"count":count,
		"extent":extent,"ortho":ortho,"ssr":viewer.lighting.screenspace_reflections and "--no-ssr" not in OS.get_cmdline_user_args()}
	mutex.lock()
	if not mailbox.is_empty() and not mailbox.edits.is_empty():
		merge_edits(packet.edits,mailbox.edits)
	dirty = PackedFloat32Array()
	mailbox = packet
	var times := timings
	var available := valid
	var layout := published
	mutex.unlock()
	viewer.frame_budget.consume_times(times)
	if available:
		for material: ShaderMaterial in [viewer.terrain.water.water,viewer.brushes.glass,air.particles]:
			material.set_shader_parameter("fort_prefix",shared[FOG_MAPS[layout.slot]])
		for material: ShaderMaterial in probes.materials+[air.particles]:
			if not bound:
				for key in SURFACE_MAPS:
					material.set_shader_parameter("fort_"+key,shared[key])
				material.set_shader_parameter("fort_optics",true)
		bound = true


func bindings(buffers: RenderSceneBuffersRD, stage: int) -> RID:
	var resources := [buffers.get_depth_layer(0),buffers.get_texture(&"forward_clustered",&"normal_roughness")]
	for source: Texture2D in frame.textures:
		resources.append(RenderingServer.texture_get_rd_texture(source.get_rid()))
	resources.append_array([buffers.get_color_layer(0) if stage==4 else maps.blank,maps.clear_hdr,
		maps[FOG_MAPS[frame.slot]],maps[FOG_MAPS[1-frame.slot]],maps.local_light,maps.glossy,maps.diffuse,
		maps.hierarchy,maps.clusters,maps.velocity,buffers.get_velocity_layer(0) if stage==5 else resources[0],buffer,shadow_buffer if shadow_buffer.is_valid() else empty_shadows,maps.sun_filter,maps.beam,maps.refine,maps.fine,
		depth_pages.targets.sun.color,depth_pages.targets.lamps.color,depth_pages.targets.front.color,
		depth_pages.targets.back.color,maps.interface_gloss,maps.clouds,RenderingServer.texture_get_rd_texture(frame.residual.get_rid()),maps.bricks,depth_pages.targets.moving_sun.color,depth_pages.targets.moving_lamps.color,RenderingServer.texture_get_rd_texture(frame.sky.get_rid()),maps.aerial])
	var uniforms: Array[RDUniform] = []
	for i in resources.size():
		if not resources[i].is_valid():
			return RID()
		var u := RDUniform.new()
		u.binding = i
		if i<7 or i==17 or i in [30,32,33,34] or (i>=24 and i<=27):
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
			u.add_id(nearest)
		else:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER if i in [18,19] else RenderingDevice.UNIFORM_TYPE_IMAGE
		u.add_id(resources[i])
		uniforms.append(u)
	return UniformSetCacheRD.get_cache(shader,0,uniforms)


func begin(table: RID) -> int:
	var list := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(list,pipeline)
	rd.compute_list_bind_uniform_set(list,table,0)
	return list


func dispatch(list: int, extent: Vector2i, stage: int, level := 0, row := 0, prior := 0) -> void:
	var push := PackedInt32Array([stage,level,row,prior]).to_byte_array()
	rd.compute_list_set_push_constant(list,push,push.size())
	rd.compute_list_dispatch(list,(extent.x+7)/8,(extent.y+7)/8,1)


func write_matrix(values: PackedFloat32Array, projection: Projection) -> void:
	for v: Vector4 in [projection.x,projection.y,projection.z,projection.w]:
		values.append_array(PackedFloat32Array([v.x,v.y,v.z,v.w]))


func read_times() -> void:
	var completed := rd.get_captured_timestamps_frame()
	if completed==last_timing:
		return
	last_timing = completed
	var starts := {}
	var samples := {"frame":completed}
	for i in rd.get_captured_timestamps_count():
		var name := rd.get_captured_timestamp_name(i)
		if not name.begins_with("fort/"):
			continue
		var key := name.get_slice("/",1)
		var time := rd.get_captured_timestamp_gpu_time(i)
		if name.ends_with("/start"):
			if key=="rays":
				samples.request_id = int(name.get_slice("/",2))
			starts[key] = time
		elif starts.has(key) and time>starts[key]:
			samples[key] = float(time-starts[key])*.000001
	mutex.lock()
	timings = samples
	mutex.unlock()


func _render_callback(kind: int, data: RenderData) -> void:
	if not operational or kind!=effect_callback_type:
		return
	read_times()
	metering_ready = false
	resolved = false
	composited = false
	ray_complete = false
	mutex.lock()
	frame = mailbox.duplicate()
	if not mailbox.is_empty():
		frame.slot = 1-slot
		mailbox.edits = PackedFloat32Array()
	mutex.unlock()
	var buffers: RenderSceneBuffersRD = data.get_render_scene_buffers()
	if frame.is_empty() or not buffers or buffers.get_view_count()!=1 or not buffers.has_texture(&"forward_clustered",&"normal_roughness"):
		abort_frame()
		return
	if not allocate(buffers.get_internal_size(),frame.reduced):
		abort_frame()
		return
	var scene := data.get_render_scene_data()
	var pose := scene.get_cam_transform()
	var lens := scene.get_cam_projection()
	# RenderSceneDataRD already includes the viewport Y flip, reversed Z
	# and TAA jitter used by the normal/depth prepass.
	var clip := lens*Projection(pose.affine_inverse())
	var inverse_clip := Projection(pose)*lens.inverse()
	var reusable: bool = valid and history_readable and not new_screen and frame.slot!=slot and frame.epoch==last_epoch and last_pose.origin.distance_squared_to(pose.origin)<.64 and last_pose.basis.z.dot(pose.basis.z)>.94
	may_cull = reusable
	history_readable = false
	shadow_buffer = RID()
	# Bind every output before clearing the screen signals. The ray
	# shadow buffer is optional and joins this transaction at resolve.
	var table := bindings(buffers,0)
	frame.surface_set = table
	frame.composite_set = bindings(buffers,4)
	frame.motion_set = bindings(buffers,5)
	if not table.is_valid() or not frame.composite_set.is_valid() or not frame.motion_set.is_valid():
		abort_frame()
		return
	var values := PackedFloat32Array()
	write_matrix(values,inverse_clip)
	write_matrix(values,last)
	values.append_array(PackedFloat32Array([pose.origin.x,pose.origin.y,pose.origin.z,float(reusable and not new_fog and published.air.w==float(frame.ortho))]))
	values.append_array(frame.params)
	values.append_array(PackedFloat32Array([slices,pitch,float(reusable),frame.count]))
	values.append_array(frame.lamps)
	values.resize(160*4)
	write_matrix(values,clip)
	rd.capture_timestamp("fort/pages/start")
	var depth_ok := depth_pages.draw(frame,values.slice(160*4,164*4),pose,maps.blank)
	rd.capture_timestamp("fort/pages/end")
	if not depth_ok:
		abort_frame()
		return
	var page: Vector3 = depth_pages.origin
	values.append_array(PackedFloat32Array([0.,float(frame.ssr),0.,0.,
		page.x,page.y,page.z,depth_pages.span,depth_pages.max_lights,float(frame.shadows),float(frame.ssr),float(frame.clouds),
		frame.edits.size()/8,frame.ceiling,frame.bricks,float(frame.section)]))
	values.append_array(frame.edits)
	values.resize(232*4)
	var inspection: Vector3 = frame.inspection
	values.append_array(PackedFloat32Array([inspection.x,inspection.y,inspection.z,float(frame.inspect)]))
	for index in depth_pages.slots:
		values.append(float(index))
	values.resize(236*4)
	values.append_array(frame.shadow_weights)
	values.resize(FRAME_WORDS)
	var bytes := values.to_byte_array()
	bytes.append_array(depth_pages.pending_bounds(Vector3(frame.params[0],frame.params[1],frame.params[2])))
	if rd.buffer_update(buffer,0,bytes.size(),bytes)!=OK:
		abort_frame()
		return
	rd.capture_timestamp("fort/surface/start")
	var list := begin(table)
	var row := 0
	var prior := 0
	for level in range(1,8):
		var step := 1<<level
		var extent := (size+Vector2i.ONE*(step-1))/step
		dispatch(list,extent,0,level,row,prior)
		prior = row
		row += extent.y
		rd.compute_list_add_barrier(list)
	var air_state := Vector3(frame.params[9],frame.params[16],frame.params[17])
	if air_state!=atmosphere_key:
		atmosphere_key = air_state
		dispatch(list,Vector2i(128,32),10)
	if frame.bricks:
		dispatch(list,Vector2i(frame.bricks*8,8),9)
	dispatch(list,Vector2i(256,256),8)
	rd.compute_list_add_barrier(list)
	dispatch(list,cluster_size,1)
	rd.compute_list_add_barrier(list)
	dispatch(list,size,6)
	rd.compute_list_end()
	rd.capture_timestamp("fort/surface/end")
	current_clip = clip
	current_inverse_clip = inverse_clip
	current_pose = pose


# Called on this same device after the query commands have been encoded.
# The cache is borrowed only by this frame, controlled by per-face stamps.
func receive_visibility(pages: RID, keys: PackedFloat32Array, focus: Vector3) -> void:
	shadow_buffer = pages
	rd.buffer_update(buffer,144*16,16*16,keys.to_byte_array())
	var options := PackedFloat32Array([1.,focus.x,focus.y,focus.z]).to_byte_array()
	rd.buffer_update(buffer,164*16,16,options)


func resolve(buffers: RenderSceneBuffersRD) -> void:
	if not operational or frame.is_empty() or not buffers:
		return
	var table: RID = bindings(buffers,2) if shadow_buffer.is_valid() else frame.surface_set
	if not table.is_valid():
		# Raster shadows and the shared lamp table remain usable.
		table = frame.surface_set
		rd.buffer_update(buffer,164*16,16,PackedFloat32Array([0.,float(frame.ssr),0.,0.]).to_byte_array())
		ray_complete = false
	rd.capture_timestamp("fort/direct/start")
	var list := begin(table)
	dispatch(list,size,2)
	rd.compute_list_end()
	rd.capture_timestamp("fort/direct/end")
	rd.capture_timestamp("fort/volume/start")
	list = begin(table)
	dispatch(list,columns,3)
	if new_fog:
		rd.compute_list_add_barrier(list)
		dispatch(list,columns*Vector2i(8,slices/8)+Vector2i(0,1),12)
	if not frame.reduced:
		rd.compute_list_add_barrier(list)
		dispatch(list,(columns+Vector2i.ONE*7)/8,11)
		rd.compute_list_add_barrier(list)
		dispatch(list,columns*2,7)
	rd.compute_list_end()
	rd.capture_timestamp("fort/volume/end")
	resolved = true


func composite(buffers: RenderSceneBuffersRD) -> void:
	if not operational or not resolved or frame.is_empty() or not buffers:
		return
	var list := begin(frame.composite_set)
	dispatch(list,size,4)
	rd.compute_list_end()
	composited = true


func abort_frame() -> void:
	mutex.lock()
	if not mailbox.is_empty() and not frame.is_empty() and mailbox.epoch==frame.epoch:
		merge_edits(mailbox.edits,frame.edits)
	mutex.unlock()
	frame = {}
	may_cull = false
	history_readable = false
	metering_ready = false


func motion(buffers: RenderSceneBuffersRD) -> void:
	if not operational or frame.is_empty() or not composited or buffers.get_internal_size()!=size:
		abort_frame()
		return
	var list := begin(frame.motion_set)
	dispatch(list,size,5)
	rd.compute_list_end()
	scatter.compact(current_clip,current_pose,size,maps.hierarchy,may_cull)
	mutex.lock()
	if not mailbox.is_empty() and mailbox.epoch==frame.epoch:
		if resized:
			publish_maps()
		last = current_clip
		last_pose = current_pose
		last_epoch = frame.epoch
		slot = frame.slot
		published = {"air":Vector4(frame.extent,slices,pitch,float(frame.ortho)),
			"near":frame.params[20],"size":size,"slot":slot,"projection":last}
		metering_ready = valid and not new_screen and not new_fog and frame.settled and depth_pages.complete() and (frame.rays.is_empty() or ray_complete)
		history_readable = true
		new_screen = false
		new_fog = false
		valid = true
	mutex.unlock()
