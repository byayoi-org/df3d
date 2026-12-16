extends RefCounted

const COUNTERS := [RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_MESH,
	RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SURFACE,
	RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_DRAW,
	RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SPECIALIZATION,
	RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_CANVAS]
const RECORD := "user://fortress_features.json"
var initial := PackedInt64Array()
var layouts := []
var tasks := {}
var completed := 0
var configured_device := false
var instances := {}
var failure := ""
var device := ""
var ray := ""
var bundle: Node3D
var resident: Node3D
var frame := -1
var warmed := false
var batch := false
var presented := false
var reason := ""
var known := 0
var shown := 0
var summary := ""
var summary_until := 0


static func layouts_for_scene() -> Array:
	const Terrain = preload("res://scripts/voxel_surface.gd")
	const Prop = preload("res://scripts/prototypes.gd")
	const Figure = preload("res://scripts/character_mesh.gd")
	const Liquid = preload("res://scripts/water.gd")
	return [
		["wall","voxel","terrain",false,false,true,Terrain.FORMAT],
		["brush","voxel","wall",true,false,true,0],
		["masonry","voxel","stone_reveal",true,false,true,Prop.FORMAT],
		["door","building","door",true,false,true,Prop.FORMAT],
		["table","building","table",true,false,true,Prop.FORMAT],
		["resident","resident_trim","resident",false,true,true,Figure.FORMAT],
		["animal","animal","animal",false,true,true,0],
		["leaf","vegetation","leaves",true,false,true,0],
		["glass","window","glazing",true,false,false,0],
		["water","water","water",false,false,false,Liquid.FORMAT],
		["motes","motes","particles",true,false,false,0],
		["unknown","unexplored","shell",false,false,true,0],
		["selection","","marker",false,false,false,0],
		["hud","backdrop","canvas",false,false,false,0]]


func created(key: String, success: bool) -> void:
	if not tasks.get(key,false) and success:
		completed += 1
	tasks[key] = success


func baseline() -> void:
	for family in preload("res://scripts/optics.gd").FAMILIES:
		tasks["fortress_optics · "+family] = false
	for key in ["scatter","history","fortress_depth · R32F","fortress_depth · 清除","fortress_depth · RGBA16F","fortress_depth · 吸收"]:
		tasks[key] = false
	for counter in COUNTERS:
		initial.append(RenderingServer.get_rendering_info(counter))


func counters() -> String:
	var delta := []
	for i in COUNTERS.size():
		delta.append(maxi(0,RenderingServer.get_rendering_info(COUNTERS[i])-initial[i]))
	return "Mesh %d   Surface %d   Draw %d   Specialization %d   Canvas %d"%delta


func begin(viewer, program: Dictionary) -> void:
	layouts = program.layouts
	if not viewer.lighting.optics:
		failure = "未能初始化 Vulkan Forward+ 渲染设备"
		return
	RenderingServer.call_on_render_thread(collect.bind(viewer.lighting.optics,viewer.lighting.history,viewer.lighting.rays))


# Ordered after the effects' initialization callbacks on the same device.
func collect(optics, history, rays) -> void:
	var rd := RenderingServer.get_rendering_device()
	var depth = optics.depth_pages
	var states := {
		"scatter":optics.scatter.pipeline.is_valid(),"history":history.pipeline.is_valid() and not history.failed,
		"fortress_depth · R32F":depth.pipelines.has(RenderingDevice.DATA_FORMAT_R32_SFLOAT),
		"fortress_depth · 清除":depth.clear_pipeline.is_valid(),
		"fortress_depth · RGBA16F":depth.pipelines.has(RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT),
		"fortress_depth · 吸收":depth.absorb_pipeline.is_valid()}
	for i in optics.FAMILIES.size():
		states["fortress_optics · "+optics.FAMILIES[i]] = optics.pipelines.size()>i and optics.pipelines[i].is_valid()
	if not optics.operational and not states.values().has(false):
		states["fortress_optics · "+optics.FAMILIES[0]] = false
	if rays.ready:
		states["fortress_rays"] = rays.pipeline.is_valid() and rays.accel.tlas.is_valid()
	configured.call_deferred(states,rd.get_device_pipeline_cache_uuid(),rays.status)


func configured(states: Dictionary, uuid: String, status: String) -> void:
	configured_device = true
	completed = 0
	tasks = states
	ray = status
	for key in states:
		if states[key]:
			completed += 1
		elif failure.is_empty():
			failure = "%s 创建失败，着色器、附件格式或设备资源不可用"%key
	device = str([uuid,RenderingServer.get_video_adapter_name(),OS.get_video_adapter_driver_info(),
		RenderingServer.get_current_rendering_driver_name(),RenderingServer.get_current_rendering_method(),states.keys()]).sha256_text()
	if FileAccess.file_exists(RECORD):
		var record = JSON.parse_string(FileAccess.get_file_as_string(RECORD))
		if record is Dictionary and record.get("device")==device:
			var order: Dictionary = record.order
			layouts.sort_custom(func(a,b): return order.get(a.input,999)<order.get(b.input,999))


func instantiate(viewer) -> void:
	bundle = Node3D.new()
	viewer.camera.add_child(bundle)
	bundle.position = Vector3(0,-.28,-2.)
	bundle.scale = Vector3.ONE*.54
	resident = viewer.brushes.resident.make(true)
	bundle.add_child(resident)


func prepare(viewer, row: Dictionary) -> bool:
	var mesh: Mesh
	var node: GeometryInstance3D
	match row.shape:
		"canvas": return viewer.hud.is_inside_tree()
		"marker": mesh = viewer.marker.mesh
		"shell": mesh = viewer.terrain.unexplored.face
		"particles": mesh = viewer.air.motes.multimesh.mesh
		"leaves": mesh = viewer.brushes.meshes.hazel
		"animal":
			bundle.add_child(viewer.entities.animals.make("CAT",0,-1))
			return true
		"resident":
			var rig := resident.get_child(0)
			return rig.visible and rig.get_child_count()>0 and rig.get_child(0).mesh!=null
		"terrain":
			# Use the production brush's actual wall positions and the
			# continuous surface vertex declarations, including ground data.
			var src: Array = viewer.brushes.meshes.wall.surface_get_arrays(0)
			var n: int = src[Mesh.ARRAY_VERTEX].size()
			var fields := PackedFloat32Array()
			fields.resize(n*4)
			var mask := PackedFloat32Array()
			mask.resize(n*2)
			mask.fill(1.)
			var paint := PackedByteArray()
			paint.resize(n*4)
			src[Mesh.ARRAY_CUSTOM0] = fields
			src[Mesh.ARRAY_CUSTOM1] = mask
			src[Mesh.ARRAY_CUSTOM2] = paint
			src[Mesh.ARRAY_CUSTOM3] = paint
			mesh = viewer.terrain.surface.mesh_from(src)
		"water":
			var surface := preload("res://scripts/water.gd").Surface.new(Vector3i.ZERO,false)
			for corner in preload("res://scripts/water.gd").CORNERS:
				surface.points.append(Vector3(corner.x,0,corner.y))
				surface.normals.append(Vector3.UP)
				surface.uv.append(Vector2(.13,1))
				surface.flow.append(Vector2.ZERO)
				surface.previous.append(Vector2(0,-1))
			surface.indices = PackedInt32Array([0,1,2,0,2,3])
			mesh = surface.mesh()
			mesh.surface_set_material(0,viewer.terrain.water.water)
		_: mesh = viewer.brushes.meshes.get(row.shape)
	if not mesh:
		failure = "缺少预热原型  "+row.shape
		return false
	if row.custom or row.shape=="shell":
		var pool := MultiMesh.new()
		pool.transform_format = MultiMesh.TRANSFORM_3D
		pool.use_custom_data = row.custom
		pool.mesh = mesh
		pool.instance_count = 1
		pool.set_instance_transform(0,Transform3D.IDENTITY)
		if row.custom:
			pool.set_instance_custom_data(0,Color(0,0,1,0))
		var draw := MultiMeshInstance3D.new()
		draw.multimesh = pool
		node = draw
	else:
		var draw := MeshInstance3D.new()
		draw.mesh = mesh
		node = draw
	if not row.shadow:
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	bundle.add_child(node)
	node.position.x = ((instances.size()%5)-2)*.55
	return true


func warm(viewer) -> void:
	if not failure.is_empty() or not configured_device:
		return
	var deadline := Time.get_ticks_usec()+1600
	viewer.brushes.resident.jobs.publish(viewer.frame_budget,deadline)
	for row: Dictionary in layouts:
		if instances.has(row.key):
			continue
		if prepare(viewer,row):
			instances[row.key] = row.input
		if Time.get_ticks_usec()>=deadline:
			break
	if instances.size()!=layouts.size():
		return
	if frame<0:
		frame = Engine.get_process_frames()
		return
	if frame==Engine.get_process_frames():
		return
	var order := {}
	for entry in instances.values():
		order[entry] = order.size()
	var file := FileAccess.open(RECORD,FileAccess.WRITE)
	if file:
		file.store_string(JSON.stringify({"device":device,"order":order}))
	bundle.visible = false
	bundle.queue_free()
	warmed = true


func new_session() -> void:
	batch = false
	presented = false
	known = 0
	shown = 0
	reason = "等待首个完整批次"


func present(viewer) -> void:
	if presented or not warmed or not batch or not viewer.camera.is_current():
		return
	var map = viewer.terrain
	var center: Vector3 = viewer.detail_center()
	var focus := Vector3i(floori(center.x/8.),floori(center.z/8.),viewer.level)
	shown = 0
	known = 0
	var hosts := {}
	var floor_ready := false
	for y in range(focus.y-1,focus.y+2):
		for x in range(focus.x-1,focus.x+2):
			var page := Vector3i(x,y,focus.z)
			var block := Vector3i(x>>1,y>>1,focus.z)
			if not map.observed.has(block):
				continue
			known += 1
			if not map.published(page):
				continue
			shown += 1
			if map.blocks.has(block):
				floor_ready = true
			elif not floor_ready:
				# The camera may be above a bridge, shaft or a known air layer.
				for z in range(focus.z-1,map.lower-1,-1):
					var below := Vector3i(x>>1,y>>1,z)
					if not map.observed.has(below):
						break
					if map.blocks.has(below):
						floor_ready = map.published(Vector3i(x,y,z))
						break
					if z==map.lower:
						floor_ready = true
				if map.lower==focus.z:
					floor_ready = true
			for owner in viewer.entities.owners(page):
				if viewer.entities.queued.has(owner) and viewer.entities.page_visible(owner):
					hosts[owner] = true
	if not known or not floor_ready:
		reason = "等待目标楼层已知地表"
	elif shown<known or not map.unexplored.changed.is_empty():
		reason = "正在提交地表和未揭示封口"
	elif not hosts.is_empty():
		reason = "等待可见建筑  %d 页"%hosts.size()
	elif not viewer.lighting.optics.bound:
		reason = "正在准备首帧光照与阴影"
	else:
		presented = true
		viewer.frame_budget.loading = false
		summary = "管线 %d/%d  ·  Forward+ %d  ·  %s"%[completed,tasks.size(),instances.size(),viewer.lighting.rays.summary().get_slice("\n",0)]
		summary_until = Time.get_ticks_msec()+4500
		viewer.hud.queue_redraw()
