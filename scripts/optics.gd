extends CompositorEffect

# A camera owns its textures and projection history. All three callbacks
# use the same immutable inputs until the next depth prepass.
const Program = preload("res://shaders/fortress_optics.glsl")
const FORMAT := RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
const USAGE := RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
const SURFACE_MAPS := ["local_light","diffuse","glossy","light_guide","edge_map","clear_hdr","sun_filter","front","back","submerged","absorb","interface_gloss","wet_light"]
const FOG_MAPS := ["fog0","fog1"]
const FRAME_WORDS := 240*4
var rd: RenderingDevice
var shader := RID()
const FAMILIES := ["深度与分类","灯光与遮挡","间接光与反射","介质","界面合成"]
const PROGRAM := [0,1,1,3,4,4,1,3,3,3,3,3,3,1,1,0,3,3,3,3,0,1,1,3,2,2,2,3,0,2]
var pipelines: Array[RID] = []
var active := -1
var descriptors := RID()
var lease_until := 0
var binding_dirty := false
var interface_size := Vector2i.ZERO
var nearest := RID()
var filtered := RID()
var old_layout := {}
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
var scratch := preload("res://scripts/work_images.gd").new()
var sun_key := PackedFloat32Array()
var sky_buffer := RID()
var sky_rows := PackedByteArray()
var sky_revision := 0
var sky_resident := -1
var lamp_key := PackedVector4Array()
var lamp_regions := -1
var emitters := []
var powers := PackedFloat32Array()
var air_frame := -1
var phase_index := 0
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
var volume_id := 0
var measurements := {}
var pending_read := false
var last_timing := -1
var shadow_buffer := RID()
var empty_shadows := RID()
var scene_ranges := {}
var scatter := preload("res://scripts/scatter.gd").new()
var may_cull := false
var reproject := false
var distances = preload("res://scripts/distance_field.gd").new()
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


var progress: Callable


func _init(created := Callable()) -> void:
	progress = created
	effect_callback_type = EFFECT_CALLBACK_TYPE_PRE_OPAQUE
	access_resolved_depth = true
	needs_normal_roughness = true
	for name in SURFACE_MAPS+FOG_MAPS+["sun_paths"]:
		shared[name] = Texture2DRD.new()
	RenderingServer.call_on_render_thread(initialize)


func after_queries() -> CompositorEffect:
	return ResolvePass.new(self)


func after_sky() -> CompositorEffect:
	return SkyPass.new(self)


func initialize() -> void:
	rd = RenderingServer.get_rendering_device()
	scratch.rd = rd
	var code := Program.get_spirv()
	if not rd or not code or code.compile_error_compute!="":
		push_error(code.compile_error_compute if code else Program.base_error)
		return
	shader = rd.shader_create_from_spirv(code)
	if not shader.is_valid():
		return
	for i in FAMILIES.size():
		var specialization := RDPipelineSpecializationConstant.new()
		specialization.constant_id = 0
		specialization.value = i
		pipelines.append(rd.compute_pipeline_create(shader,[specialization]))
		if progress.is_valid():
			progress.call_deferred("fortress_optics · "+FAMILIES[i],pipelines.back().is_valid())
	nearest = rd.sampler_create(RDSamplerState.new())
	var smooth := RDSamplerState.new()
	smooth.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	smooth.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	smooth.mip_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	smooth.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	smooth.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	filtered = rd.sampler_create(smooth)
	scatter.initialize(rd)
	if progress.is_valid():
		progress.call_deferred("scatter",scatter.pipeline.is_valid())
	distances.initialize(rd)
	depth_pages.progress = progress
	depth_pages.initialize(rd,nearest,filtered)
	buffer = rd.storage_buffer_create(4*FRAME_WORDS+4+4*depth_pages.CELLS)
	empty_shadows = rd.storage_buffer_create(16)
	sky_buffer = rd.storage_buffer_create(9088*16)
	rd.buffer_clear(sky_buffer,0,9088*16)
	operational = depth_pages.usable and not pipelines.has(RID()) and nearest.is_valid() and buffer.is_valid()


func close() -> void:
	operational = false
	for shared_map: Texture2DRD in shared.values():
		shared_map.texture_rd_rid = RID()
	scatter.close()
	distances.close()
	depth_pages.close()
	scratch.trim(true)
	for rid: RID in maps.values()+retired+pipelines+[buffer,nearest,filtered,shader,empty_shadows,sky_buffer]:
		if rid.is_valid():
			rd.free_rid(rid)
	maps.clear()
	retired.clear()


func texture(extent: Vector2i, format := FORMAT, transient := false) -> RID:
	var desc := RDTextureFormat.new()
	desc.width = extent.x
	desc.height = extent.y
	desc.format = format
	desc.usage_bits = USAGE
	if format==RenderingDevice.DATA_FORMAT_R32_UINT:
		desc.usage_bits |= RenderingDevice.TEXTURE_USAGE_STORAGE_ATOMIC_BIT
	if transient:
		var bpp := 16 if format==RenderingDevice.DATA_FORMAT_R32G32B32A32_UINT else (4 if format in [RenderingDevice.DATA_FORMAT_R32_UINT,RenderingDevice.DATA_FORMAT_R32_SFLOAT] else 8)
		return scratch.acquire(desc,extent.x*extent.y*bpp)
	return rd.texture_create(desc,RDTextureView.new())


# Include partial tiles at both screen edges in allocation and dispatch.
static func tile_grid(extent: Vector2i, tile_size: int) -> Vector2i:
	return Vector2i(ceili(float(extent.x)/tile_size),ceili(float(extent.y)/tile_size))


static func fog_extent(grid: Vector2i, layer_count: int) -> Vector2i:
	return grid*Vector2i(8,(layer_count>>3)+1)+Vector2i(0,1)


func allocate(extent: Vector2i, reduced: bool) -> bool:
	var count := 48 if reduced else 64
	scratch.trim(frame.budget.pressure)
	if extent==size and slices==count:
		return interface_targets(extent)
	# One replacement may be pending until POST_TRANSPARENT. If an earlier
	# frame was abandoned, retire its unpublished set before replacing it.
	if resized:
		if extent==size:
			return interface_targets(extent)
		if not frame.is_empty():
			history_readable = false
		old_layout.clear()
	var step := 16 if reduced else 12
	var grid := tile_grid(extent,step)
	var clusters := tile_grid(extent,64)*Vector2i(1,16)
	var atlas := fog_extent(grid,count)
	var next := {}
	if maps.is_empty():
		next = {"aerial":texture(Vector2i(128,32)), "clouds":texture(Vector2i(256,256)),
			"field_gloss":texture(Vector2i(128,96)),"beam":texture(Vector2i(32,192)), "blank":texture(Vector2i.ONE),
			"sun_paths":texture(Vector2i(64,448)),"sun_inputs":texture(Vector2i(64,448)),
			"cell_lamps":texture(Vector2i(64,192),RenderingDevice.DATA_FORMAT_R32G32B32A32_UINT),
			"lamp_remainder":texture(Vector2i(64,192)),
			"radial_paths":texture(Vector2i(96,1536)),"medium":texture(Vector2i(32,224)), "bricks":texture(Vector2i(512,512),RenderingDevice.DATA_FORMAT_R16_SFLOAT)}
	if size!=extent:
		var half_size := tile_grid(extent,2)
		var tiles := tile_grid(extent,16)
		var light_size := Vector2i(tiles.x*16,half_size.y+16*ceili(tiles.y*.25))
		next.merge({"local_light":texture(extent*Vector2i(1,2)), "glossy":texture(light_size), "diffuse":texture(light_size),
			"light_guide":texture(half_size),"edge_map":texture(tiles,RenderingDevice.DATA_FORMAT_R32G32_SFLOAT),
			"active_tiles":rd.storage_buffer_create(16*5+tiles.x*tiles.y*20,PackedByteArray(),RenderingDevice.STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT),
			"clear_hdr":texture(extent),"sun_filter":texture(extent),
			"hierarchy":texture(Vector2i(half_size.x,extent.y+16),RenderingDevice.DATA_FORMAT_R32G32_SFLOAT),
			"clusters":texture(clusters,RenderingDevice.DATA_FORMAT_R32G32_UINT,true),
			"refined_lamps":texture(tiles*Vector2i(1,16),RenderingDevice.DATA_FORMAT_R32G32B32A32_UINT,true),
			"main_lamps":texture(clusters,RenderingDevice.DATA_FORMAT_R32G32B32A32_UINT,true),
			"physical":texture(tile_grid(extent,4)),
			"dense":texture(half_size,FORMAT,true),
			"dense_z":texture(half_size,RenderingDevice.DATA_FORMAT_R32_SFLOAT,true),
			"dense_tiles":texture(tiles,RenderingDevice.DATA_FORMAT_R32_UINT,true),
			"signals":texture(extent,RenderingDevice.DATA_FORMAT_R32G32_UINT),
			"screen_blocks":texture(tiles,RenderingDevice.DATA_FORMAT_R32_UINT),
			"velocity":texture(extent,RenderingDevice.DATA_FORMAT_R16G16_SFLOAT)})
	var blocks := tile_grid(grid,8)
	var extra := blocks.x*blocks.y*(2 if reduced else 6)
	next.merge({"beam_columns":texture(grid,RenderingDevice.DATA_FORMAT_R32_UINT,true),"refine":texture(grid,RenderingDevice.DATA_FORMAT_R32G32_UINT),
		"fine":texture(Vector2i(512,((extra*4+511)>>9)*(count+1))),
		"jobs":rd.storage_buffer_create((8+extra)*4,PackedByteArray(),RenderingDevice.STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT),
		"fog0":texture(atlas),"fog1":texture(atlas)})
	if next.values().has(RID()) or not interface_targets(extent):
		for rid: RID in next.values():
			scratch.release(rid,false)
		scratch.trim(true)
		return false
	if valid and history_readable:
		old_layout["air"] = maps[FOG_MAPS[slot]]
		if extent!=size:
			old_layout["screen"] = maps.clear_hdr
			old_layout["motion"] = maps.velocity
	for key in next:
		if maps.has(key):
			if maps[key] in old_layout.values() or (shared.has(key) and shared[key].texture_rd_rid==maps[key]):
				retired.append(maps[key])
			else:
				scratch.release(maps[key],not frame.budget.pressure)
		maps[key] = next[key]
	rd.texture_clear(maps.blank,Color(0,0,0,0),0,1,0,1)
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


func needs_interfaces(viewer, camera: Camera3D) -> bool:
	var point := camera.global_position
	var at := Vector3i(floori(point.x),floori(point.z),floori(point.y))
	var liquids: Dictionary = viewer.air.liquids.get(Vector3i(at.x>>4,at.y>>4,at.z),{})
	if point.y-at.z<float(liquids.get(at,0.)):
		return true
	var planes := camera.get_frustum()
	for row in scene_ranges.get("interfaces",[]):
		var bounds: AABB = row[6]
		var hit := true
		for plane in planes:
			if plane.is_point_over(bounds.get_support(-plane.normal)):
				hit = false
				break
		if hit:
			return true
	return false


func interface_targets(extent: Vector2i) -> bool:
	var now := Time.get_ticks_msec()
	if frame.interfaces:
		lease_until = now+600
	if not frame.interfaces and (now>=lease_until or extent!=interface_size or frame.budget.pressure):
		if interface_size!=Vector2i.ZERO:
			depth_pages.release_interfaces(retired)
			for key in ["interface_gloss","wet_light"]:
				retired.append(maps[key])
				maps.erase(key)
			interface_size = Vector2i.ZERO
			binding_dirty = true
		return true
	if extent==interface_size:
		return true
	var next := {"interface_gloss":texture(extent),"wet_light":texture(extent)}
	if next.values().has(RID()) or not depth_pages.resize_interfaces(extent,retired):
		for rid: RID in next.values():
			if rid.is_valid():
				rd.free_rid(rid)
		return false
	for key in next:
		if maps.has(key):
			retired.append(maps[key])
		maps[key] = next[key]
	interface_size = extent
	binding_dirty = true
	return true


func layer(key: String) -> RID:
	if key in depth_pages.LAYERS:
		return depth_pages.layer_color(key) if frame.interfaces else depth_pages.targets.clear_interface.color
	return maps.get(key,maps.blank)


# Texture2DRD replacement invalidates material uniform sets. Wait until
# Forward+ has finished both opaque and transparent draws before swapping.
func publish_maps() -> void:
	for key in shared:
		var rid := layer(key)
		if shared[key].texture_rd_rid!=rid:
			shared[key].texture_rd_rid = rid
	for rid: RID in retired:
		rd.free_rid(rid)
	retired.clear()
	old_layout.clear()
	resized = false
	binding_dirty = false


func invalidate() -> void:
	epoch += 1
	dirty.clear()


func clear_scene(materials: Array) -> void:
	invalidate()
	scene_ranges = {}
	sky_rows = PackedByteArray()
	sky_revision += 1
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
	sun_key.clear()
	lamp_key.clear()
	emitters = []
	powers = PackedFloat32Array()
	lamp_regions = -1
	depth_pages.reset()
	if rd and distances.table.is_valid():
		distances.reset()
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
	# A roof narrows the local shadow map, but openings can still lead to outdoor air.
	var outdoor_air: bool = not inside or viewer.terrain.rooms.outdoors
	var table = viewer.lamp_table
	var inputs := PackedFloat32Array()
	var sun: DirectionalLight3D = viewer.sun
	var color := sun.light_color.srgb_to_linear()
	var dir := sun.global_basis.z
	var origin := Vector3(probes.origin)
	var offset := Vector3(air.exchange.origin)
	var camera: Camera3D = viewer.camera
	var ortho := camera.projection==Camera3D.PROJECTION_ORTHOGONAL
	var extent := minf(camera.far, maxf(viewer.size*2.,30.) if ortho else (30. if outdoor_air else 10.))
	var climate: Vector3 = viewer.lighting.climate
	var phase: float = minf(1.,air.exchange.elapsed/air.exchange.STEP)
	inputs.append_array(PackedFloat32Array([origin.x,origin.y,origin.z,float(outdoor_air),
		offset.x,offset.y,offset.z,float(air.visible),dir.x,dir.y,dir.z,sun.light_energy,
		color.r,color.g,color.b,air.sim,climate.x,climate.z,dt,phase,
		camera.near,camera.far,extent,float(ortho)]))
	var focus: Vector3 = viewer.detail_center()
	focus.y = viewer.lighting_level()+.45
	var packet := {"redistributing":viewer.transitioning,"generation":probes.generation,"exposure":viewer.env.tonemap_exposure,"blade":viewer.terrain.vegetation.material.get_shader_parameter("blade_mask"),"aperture":viewer.brushes.aperture,"settled":probes.remaining==0,"rays":viewer.lighting.rays.frame_input(),"sky":viewer.lighting.sky.get_shader_parameter("columns"),"palette":viewer.terrain.materials.texture,"reflect":viewer.perspective and viewer.lighting.indirect and viewer.lighting.rays.use_reflections,"section":not viewer.immersion and not viewer.tour and viewer.lighting.indirect,
		"inspection":viewer.interior.position,"inspect":viewer.interior.visible,"interfaces":needs_interfaces(viewer,camera),"bricks":air.brick_count if air.visible else 0,"residual":probes.residual,"edits":dirty,"clouds":clouds,"ceiling":viewer.dims.z+36.,"ranges":scene_ranges,"focus":focus,"inside":inside,
		"shadows":viewer.lighting.shadows,"shadow_weights":table.weights,"lenses":table.lenses,"shadow_ids":table.shadow_ids,"budget":viewer.frame_budget,"textures":[probes.texture,probes.links,probes.surfaces,air.exchange.texture,air.scattering],
		"water_time":Vector2(viewer.terrain.water.wave_clock,viewer.terrain.water.clock),
		"reduced":viewer.frame_budget.reduced_fog,"slots":viewer.frame_budget.refine_slots,"smoke_step":viewer.frame_budget.smoke_step,"cloud_rate":viewer.frame_budget.cloud_rate,"epoch":epoch,"lamp_ids":table.ids,"lamps":table.radiance,"physical":table.physical,"params":inputs,"count":table.ids.size(),
		"extent":extent,"ortho":ortho,"ssr":viewer.lighting.screenspace_reflections and "--no-ssr" not in OS.get_cmdline_user_args()}
	if sun.light_energy>0. and dir.y>0.:
		var request := PackedInt32Array([probes.origin.x,probes.origin.z,probes.origin.y]).to_byte_array()
		request.append_array(PackedFloat32Array([dir.x,dir.z,dir.y]).to_byte_array())
		request.append_array(PackedInt32Array([2048 if viewer.frame_budget.cpu_busy else 8192]).to_byte_array())
		var rows := preload("res://scripts/scene_compiler.gd").submit(&"columns",request)
		if not rows.is_empty():
			sky_rows = rows
			sky_revision += 1
	packet.sky_rows = sky_rows
	packet.sky_revision = sky_revision
	var changes := distances.request(focus,viewer.frame_budget)
	mutex.lock()
	packet.distance_changes = mailbox.get("distance_changes",[])
	if not changes.is_empty():
		packet.distance_changes.append(changes)
	if not mailbox.is_empty() and not mailbox.edits.is_empty():
		merge_edits(packet.edits,mailbox.edits)
	dirty = PackedFloat32Array()
	mailbox = packet
	var times := timings
	var metrics := measurements
	measurements = {}
	var available := valid
	var layout := published
	mutex.unlock()
	viewer.frame_budget.consume_times(times)
	for id in metrics:
		viewer.frame_budget.volume_counts(id,metrics[id])
	if available:
		air.particles.set_shader_parameter("sun_paths",shared.sun_paths)
		air.particles.set_shader_parameter("sun_origin",origin)
		for material: ShaderMaterial in [viewer.terrain.water.water,viewer.brushes.glass,air.particles]:
			material.set_shader_parameter("fort_prefix",shared[FOG_MAPS[1-layout.slot]])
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
	resources.append_array([buffers.get_color_layer(0) if stage in [4,5] else maps.blank,maps.clear_hdr,
		maps[FOG_MAPS[frame.slot]],maps[FOG_MAPS[1-frame.slot]],maps.local_light,maps.glossy,maps.diffuse,
		maps.hierarchy,maps.clusters,maps.velocity,buffers.get_velocity_layer(0) if stage==5 else resources[0],buffer,shadow_buffer if shadow_buffer.is_valid() else empty_shadows,maps.sun_filter,maps.beam,maps.refine,maps.fine,
		depth_pages.targets.sun.color,depth_pages.targets.lamps.color,layer("front"),
		layer("back"),layer("interface_gloss"),maps.clouds,RenderingServer.texture_get_rd_texture(frame.residual.get_rid()),maps.bricks,depth_pages.targets.moving_sun.color,depth_pages.targets.moving_lamps.color,RenderingServer.texture_get_rd_texture(frame.sky.get_rid()),maps.aerial,distances.table,distances.storage,RenderingServer.texture_get_rd_texture(frame.aperture.get_rid()),
		maps.sun_paths,maps.radial_paths,maps.sun_inputs,maps.main_lamps,maps.signals,maps.screen_blocks,maps.jobs,maps.medium,maps.dense,maps.dense_tiles,maps.dense_z,maps.physical,layer("submerged"),
		old_layout.get("screen",maps.clear_hdr),old_layout.get("motion",maps.velocity),
		old_layout.get("air",maps[FOG_MAPS[1-frame.slot]]),maps.cell_lamps,maps.lamp_remainder,maps.refined_lamps,maps.beam_columns,sky_buffer,RenderingServer.texture_get_rd_texture(frame.palette.get_rid()),maps.field_gloss,RID(),layer("wet_light"),maps.active_tiles,maps.light_guide,maps.edge_map])
	var uniforms: Array[RDUniform] = []
	for i in resources.size():
		if i==62:
			continue
		if not resources[i].is_valid():
			return RID()
		var u := RDUniform.new()
		u.binding = i
		if i<7 or i==17 or i in [30,32,33,34,38,51,60] or (i>=24 and i<=27):
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
			u.add_id(filtered if i==38 else nearest)
		else:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER if i in [18,19,36,37,45,59,64] else RenderingDevice.UNIFORM_TYPE_IMAGE
		u.add_id(resources[i])
		uniforms.append(u)
	return UniformSetCacheRD.get_cache(shader,0,uniforms)


func begin(table: RID) -> int:
	var list := rd.compute_list_begin()
	active = -1
	descriptors = table
	return list


func select_stage(list: int, stage: int) -> void:
	if active!=PROGRAM[stage]:
		active = PROGRAM[stage]
		rd.compute_list_bind_compute_pipeline(list,pipelines[active])
		rd.compute_list_bind_uniform_set(list,descriptors,0)


func indirect(list: int, stage: int, queue: int) -> void:
	select_stage(list,stage)
	rd.compute_list_set_push_constant(list,PackedInt32Array([stage,queue,0,0]).to_byte_array(),16)
	rd.compute_list_dispatch_indirect(list,maps.active_tiles,queue*16)


func dispatch(list: int, extent: Vector2i, stage: int, level := 0, row := 0, prior := 0) -> void:
	select_stage(list,stage)
	var push := PackedInt32Array([stage,level,row,prior]).to_byte_array()
	rd.compute_list_set_push_constant(list,push,push.size())
	rd.compute_list_dispatch(list,(extent.x+7)>>3,(extent.y+7)>>3,1)


func write_matrix(values: PackedFloat32Array, projection: Projection) -> void:
	for v: Vector4 in [projection.x,projection.y,projection.z,projection.w]:
		values.append_array(PackedFloat32Array([v.x,v.y,v.z,v.w]))


func receive_volume(bytes: PackedByteArray, id: int) -> void:
	mutex.lock()
	pending_read = false
	if bytes.size()==16:
		measurements[id] = bytes.to_int32_array()
	mutex.unlock()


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
			if key=="volume":
				samples.volume_id = int(name.get_slice("/",2))
			if key=="rays":
				samples.request_id = int(name.get_slice("/",2))
			starts[key] = time
		elif starts.has(key) and time>starts[key]:
			if key in ["accel","pages"]:
				samples[key+"_work"] = Vector3(int(name.get_slice("/",2)),int(name.get_slice("/",3)),int(name.get_slice("/",4)))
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
		mailbox.distance_changes = []
	mutex.unlock()
	var buffers: RenderSceneBuffersRD = data.get_render_scene_buffers()
	if frame.is_empty() or not buffers or buffers.get_view_count()!=1 or not buffers.has_texture(&"forward_clustered",&"normal_roughness"):
		abort_frame()
		return
	rd.capture_timestamp("fort/distance/start")
	var upstream_changed: bool = sky_resident!=frame.sky_revision
	if upstream_changed:
		# Withdraw invalid paths even when their replacements are deferred.
		if frame.sky_rows.is_empty():
			rd.buffer_clear(sky_buffer,0,9088*16)
			sky_resident = frame.sky_revision
		elif frame.budget.reserve(frame.sky_rows.size(),0,1,true) and rd.buffer_update(sky_buffer,0,frame.sky_rows.size(),frame.sky_rows)==OK:
			sky_resident = frame.sky_revision
		else:
			rd.buffer_clear(sky_buffer,0,9088*16)
			frame.budget.prioritize_lighting(frame.sky_rows.size())
	frame.field_changed = distances.publish(frame.distance_changes,frame.budget)
	rd.capture_timestamp("fort/distance/end")
	if frame.interfaces!=published.get("interfaces",false):
		binding_dirty = true
	if not allocate(buffers.get_internal_size(),frame.reduced):
		abort_frame()
		return
	var scene := data.get_render_scene_data()
	var pose := scene.get_cam_transform()
	var lens := scene.get_cam_projection()
	# RenderSceneDataRD already includes the viewport Y flip, reversed Z
	# and TAA jitter used by the normal/depth prepass.
	var axes := Transform3D(pose.basis,Vector3.ZERO)
	var clip := lens*Projection(axes.affine_inverse())
	var inverse_clip := Projection(axes)*lens.inverse()
	var motion_delta := Projection(Transform3D(Basis.IDENTITY,pose.origin-last_pose.origin))
	var reusable: bool = valid and history_readable and (not new_screen or old_layout.has("screen")) and frame.slot!=slot and frame.epoch==last_epoch and last_pose.origin.distance_squared_to(pose.origin)<.64 and last_pose.basis.z.dot(pose.basis.z)>.94
	reproject = reusable
	may_cull = reusable and not new_screen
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
	write_matrix(values,last*motion_delta)
	values.append_array(PackedFloat32Array([pose.origin.x,pose.origin.y,pose.origin.z,float(reusable and (not new_fog or old_layout.has("air")) and published.air.w==float(frame.ortho))]))
	values.append_array(frame.params)
	values.append_array(PackedFloat32Array([slices,pitch,float(reusable),frame.count]))
	values.append_array(frame.lamps)
	values.resize(160*4)
	write_matrix(values,clip)
	rd.capture_timestamp("fort/pages/start")
	var scene_matrix := PackedFloat32Array()
	write_matrix(scene_matrix,clip)
	var depth_ok := depth_pages.draw(frame,scene_matrix,pose,maps.blank)
	var issued := depth_pages.issued
	rd.capture_timestamp("fort/pages/%d/%d/%d/end"%[issued.x,issued.y,issued.z])
	if not depth_ok:
		abort_frame()
		return
	var page: Vector3 = depth_pages.origin
	values.append_array(PackedFloat32Array([0.,float(frame.ssr),float(frame.reflect),0.,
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
	values.resize(FRAME_WORDS-4)
	phase_index = (phase_index+1)%4
	values.append_array(PackedFloat32Array([frame.exposure,phase_index,frame.slots,frame.smoke_step]))
	var bytes := values.to_byte_array()
	bytes.append_array(depth_pages.pending_bounds(Vector3(frame.params[0],frame.params[1],frame.params[2])))
	if rd.buffer_update(buffer,0,bytes.size(),bytes)!=OK:
		abort_frame()
		return
	if frame.bricks:
		rd.texture_clear(maps.dense_tiles,Color(0,0,0,0),0,1,0,1)
	var counts := PackedInt32Array()
	for i in 5:
		counts.append_array(PackedInt32Array([0,1,1,0]))
	rd.buffer_update(maps.active_tiles,0,80,counts.to_byte_array())
	rd.capture_timestamp("fort/surface/start")
	var list := begin(table)
	if reusable and old_layout.has("screen"):
		dispatch(list,size,20)
		rd.compute_list_add_barrier(list)
	var row := 0
	var prior := 0
	for level in range(1,8):
		var step := 1<<level
		var extent := tile_grid(size,step)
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
		dispatch(list,Vector2i(frame.bricks,1),18)
	var update := floori(frame.params[15]*frame.cloud_rate)!=air_frame
	if update or new_screen or frame.epoch!=last_epoch:
		dispatch(list,Vector2i(256,256),8)
	rd.compute_list_add_barrier(list)
	var light_key: PackedFloat32Array = frame.params.slice(0,12)
	var restart: bool = sun_key!=light_key or frame.epoch!=last_epoch or frame.field_changed
	if frame.params[11]>0. and (restart or update or upstream_changed or not frame.edits.is_empty()):
		var axis := Vector3(frame.params[8],frame.params[9],frame.params[10]).abs().max_axis_index()
		var dims := Vector3i(64,7,64)
		for layer in dims[axis]:
			dispatch(list,Vector2i(dims[(axis+1)%3],dims[(axis+2)%3]),13,layer,int(restart),int(upstream_changed))
			rd.compute_list_add_barrier(list)
		sun_key = light_key
	if depth_pages.max_lights and (update or restart or frame.lenses!=lamp_key or not frame.edits.is_empty()):
		dispatch(list,Vector2i(96,depth_pages.max_lights*16),14)
		lamp_key = frame.lenses
	air_frame = floori(frame.params[15]*frame.cloud_rate)
	if frame.redistributing or lamp_regions!=frame.generation or emitters!=frame.lamp_ids or powers!=frame.physical or frame.epoch!=last_epoch or not frame.edits.is_empty() or (update and frame.bricks>0):
		dispatch(list,Vector2i(64,192),21)
		lamp_regions = -1 if frame.redistributing else frame.generation
		emitters = frame.lamp_ids
		powers = frame.physical
	dispatch(list,cluster_size,1)
	rd.compute_list_add_barrier(list)
	var tiles := tile_grid(size,16)
	if frame.count>4:
		dispatch(list,tiles*Vector2i(1,16),22)
		rd.compute_list_add_barrier(list)
	dispatch(list,tiles*8,15)
	rd.compute_list_add_barrier(list)
	for priority in [2,1]:
		dispatch(list,tiles,28,priority)
		rd.compute_list_add_barrier(list)
	indirect(list,6,0)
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
		shadow_buffer = RID()
		rd.buffer_update(buffer,164*16,16,PackedFloat32Array([0.,float(frame.ssr),0.,0.]).to_byte_array())
		ray_complete = false
	rd.capture_timestamp("fort/direct/start")
	var list := begin(table)
	if not shadow_buffer.is_valid() and frame.reflect:
		indirect(list,24,1)
		rd.compute_list_add_barrier(list)
		dispatch(list,Vector2i(128,96),25)
		rd.compute_list_add_barrier(list)
	dispatch(list,size,2)
	rd.compute_list_add_barrier(list)
	indirect(list,29,4)
	if frame.interfaces:
		rd.compute_list_add_barrier(list)
		indirect(list,26,3)
	rd.compute_list_end()
	# The last consumer of screen reflections is shade_interface. The
	# following compute list reuses the same half-resolution allocation
	# for dense media, up to and including the sky composition callback.
	rd.capture_timestamp("fort/direct/end")
	volume_id += 1
	rd.capture_timestamp("fort/volume/%d/start"%volume_id)
	rd.buffer_update(maps.jobs,0,32,PackedInt32Array([0,1,1,0,0,0,0,0]).to_byte_array())
	rd.texture_clear(maps.beam_columns,Color(0,0,0,0),0,1,0,1)
	list = begin(table)
	if frame.params[11]>0.:
		dispatch(list,Vector2i(64,192),23)
	dispatch(list,Vector2i(32,224),16)
	rd.compute_list_add_barrier(list)
	dispatch(list,columns,3)
	if new_fog:
		rd.compute_list_add_barrier(list)
		dispatch(list,fog_extent(columns,slices),12)
	rd.compute_list_add_barrier(list)
	dispatch(list,columns,17)
	rd.compute_list_add_barrier(list)
	dispatch(list,tile_grid(columns,8),11)
	for threshold in [96,48,20,1]:
		rd.compute_list_add_barrier(list)
		dispatch(list,columns,27,threshold)
	rd.compute_list_add_barrier(list)
	select_stage(list,7)
	rd.compute_list_set_push_constant(list,PackedInt32Array([7,0,0,0]).to_byte_array(),16)
	rd.compute_list_dispatch_indirect(list,maps.jobs,0)
	if frame.bricks:
		rd.compute_list_add_barrier(list)
		indirect(list,19,2)
	rd.compute_list_end()
	rd.capture_timestamp("fort/volume/end")
	if volume_id%8==0:
		mutex.lock()
		var request := not pending_read
		pending_read = true
		mutex.unlock()
		if request and rd.buffer_get_data_async(maps.jobs,receive_volume.bind(volume_id),16,16)!=OK:
			mutex.lock()
			pending_read = false
			mutex.unlock()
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
	reproject = false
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
	if resized or binding_dirty:
		publish_maps()
	mutex.lock()
	if not mailbox.is_empty() and mailbox.epoch==frame.epoch:
		last = current_clip
		last_pose = current_pose
		last_epoch = frame.epoch
		slot = frame.slot
		published = {"interfaces":frame.interfaces,"air":Vector4(frame.extent,slices,pitch,float(frame.ortho)),
			"near":frame.params[20],"size":size,"slot":slot,"projection":last}
		metering_ready = valid and not new_screen and not new_fog and frame.settled and depth_pages.complete() and (frame.rays.is_empty() or ray_complete)
		history_readable = true
		new_screen = false
		new_fog = false
		valid = true
	mutex.unlock()
