extends Node3D

const HUD = preload("res://scripts/hud.gd")
const Tour = preload("res://scripts/tour.gd")
const EYE_HEIGHT := .39
const Lighting = preload("res://scripts/lighting.gd")
const InteriorLight = preload("res://scripts/interior_light.gd")
const CAMERA_FOV := Lighting.FOV
# A span of one tile fills the view vertically at this distance.
const DISTANCE_PER_TILE := .5 / tan(deg_to_rad(CAMERA_FOV * .5))

var air = preload("res://scripts/air.gd").new()
var stream = preload("res://scripts/stream.gd").new()
var brushes = preload("res://scripts/brushes.gd").new()
var terrain = preload("res://scripts/terrain.gd").new()
var entities = preload("res://scripts/objects.gd").new()
var hud
var camera_pivot := Node3D.new()
var camera := Camera3D.new()
var tour: Tour
var lens_mix := 0.
var entering: Tour
var free_view := {}
var tour_notice_until := 0
var offline := "正在连接矮人要塞"
var startup_hint := ""
var builder := Thread.new()
var ready_assets := false
var acquiring := false
const Startup = preload("res://scripts/startup.gd")
var startup := Startup.new()
var pid := 0
var region := ""
var paused := false
var dims := Vector3i.ZERO
var game_center := Vector3.ZERO
var yaw := .49
var pitch := .88
var looking := false
var recapture := false
var ignore_motion := false
var focused := true
var look_start := Vector2.ZERO
var size := 37.0
var target_size := 37.0
var frame_offset := Vector3.ZERO
var level := 0
var low := 0
var mode := 0
var follow := false
var perspective := true
var need_home := true
var reload_map := true
var last_tick := 0
var block_updates := 0
var selected: Variant = null
var elapsed := 0.0
var last_map_build := -1000
var map_level := -1
var sun := DirectionalLight3D.new()
var env := Environment.new()
var background := CanvasLayer.new()
var marker := MeshInstance3D.new()
var lighting := Lighting.new()
var frame_budget := preload("res://scripts/frame_budget.gd").new()
var interior: InteriorLight
var probes = preload("res://scripts/probes.gd").new()
var immersion := true
var lamp_timer := 0.0
var ranked_sources := -1
var ranking_key := []
var ranking_settled := false
var lamp_limit:=int(Lighting.option("lamp-budget","-1"))
const LampTable = preload("res://scripts/lamp_table.gd")
var lamp_table := LampTable.new()
var pool := {}
var explicit_shares := {}
var explicit_targets := {}
var transitioning := false
var fire_sources := {}
var fire_meshes := {}
var fire_revision := 0
var heat := Vector4.ZERO
var contenders := {}
var shadow_contenders := {}
var served := {}
var lamp_paths := {}
var shadow_lamps := []
var shadow_targets := []
var shadow_weights := {}
var flame_time := 0.0
var disable_view_light := false
var inspect_room := "--view-light" in OS.get_cmdline_user_args()
var multiscale := true
var ambience := true
var tracked := {}
var track_destination: Variant
var track_frame := false
var selection_index := 0
var frozen := false
var render_notice := ""
var render_until := 0


func needs_build() -> bool:
	var library := "res://.local/bin/heap.dll" if OS.get_name() == "Windows" else "res://.local/bin/heap.so"
	var interface_header := "res://.local/bin/gdextension_interface.h"
	for path in [frame_budget.EXTENSION, library, stream.reader_path, interface_header]:
		if not FileAccess.file_exists(path):
			return true
	# F5 must rebuild the writers of scene packets before loading the extension.
	var extension_time := FileAccess.get_modified_time(library)
	var reader_time := FileAccess.get_modified_time(stream.reader_path)
	if FileAccess.get_modified_time("res://native/heap.cpp") > extension_time or FileAccess.get_modified_time(interface_header) > extension_time:
		return true
	if FileAccess.get_modified_time("res://native/reader.cpp") > reader_time:
		return true
	if FileAccess.get_modified_time("res://native/heap.gdextension.in") > FileAccess.get_modified_time(frame_budget.EXTENSION):
		return true
	var oldest_binary := mini(extension_time,reader_time)
	for file in DirAccess.get_files_at("res://native"):
		if file.get_extension() in ["hpp","inc"] and FileAccess.get_modified_time("res://native/"+file) > oldest_binary:
			return true
	var compiled := FileAccess.get_modified_time(brushes.MANIFEST)
	var sources := ["res://scripts/startup.gd","res://tools/fortress_programs.gd","res://tools/surface_bake.py","res://scripts/fixture_catalog.gd","res://tools/fortress_assets.py","res://tools/fortress_sculpt.py","res://tools/prototype_source.gd","res://scripts/objects.gd","res://scripts/batch.gd","res://.local/library.json","res://.local/assets.bin"]
	for file in DirAccess.get_files_at("res://scripts/buildings"):
		if file.ends_with(".gd"):
			sources.append("res://scripts/buildings/"+file)
	for file in DirAccess.get_files_at("res://shaders"):
		if file.get_extension() in ["glsl","glslinc","gdshader","gdshaderinc"]:
			sources.append("res://shaders/"+file)
	for input in sources:
		if compiled < FileAccess.get_modified_time(input):
			return true
	return false


static func build_local() -> int:
	var windows := OS.get_name() == "Windows"
	var script := ProjectSettings.globalize_path("res://run.cmd" if windows else "res://run.sh")
	var args := PackedStringArray([script, "-BuildOnly"])
	if windows:
		args[0] = script.replace("/", "\\")
		args.insert(0, "/c")
		args.insert(0, "/d")
	var output := []
	var result := OS.execute("cmd.exe" if windows else "bash", args, output, true)
	if result != OK:
		push_error("要塞资源构建失败\n" + "".join(output))
	return result


func _ready() -> void:
	Input.use_accumulated_input = false
	DisplayServer.window_set_min_size(Vector2i(830, 540))
	add_child(terrain.root)
	add_child(entities.root)
	add_child(air)
	startup.baseline()
	create_world()
	create_camera()
	var overlay := CanvasLayer.new()
	hud = HUD.new()
	hud.viewer = self
	add_child(overlay)
	overlay.add_child(hud)
	hud.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var manifest: Dictionary = brushes.read_manifest()
	var launcher := "run.cmd" if OS.get_name() == "Windows" else "./run.sh"
	var rebuild := "请在项目目录运行 %s -BuildOnly" % launcher
	# F5 bypasses the launcher. Build before the renderer can load and lock the DLL.
	if OS.has_feature("editor") and (manifest.is_empty() or needs_build()):
		offline = "正在构建要塞资源"
		startup_hint = "首次构建需要一些时间，完成后将自动连接"
		if not OS.has_environment("GODOT"):
			OS.set_environment("GODOT", OS.get_executable_path())
		var started := builder.start(build_local) == OK
		while builder.is_alive():
			await get_tree().process_frame
		if not started or builder.wait_to_finish() != OK:
			offline = "要塞资源构建失败"
			startup_hint = rebuild
			hud.queue_redraw()
			return
		manifest = brushes.read_manifest()
	hud.queue_redraw()
	startup_hint = rebuild
	if manifest.is_empty():
		offline = "要塞材质文件缺失或损坏"
		return
	frame_budget.configure(get_viewport(),Lighting.option("scale","").is_empty())
	startup.begin(self,manifest.pipelines)
	offline = "正在载入要塞目录与开口"
	brushes.assets.transfer.begin(get_tree(),frame_budget)
	if not await brushes.load_header(manifest) or not terrain.surface.configure(brushes):
		startup.failure = "地格目录、位移或开口数据载入失败"
		return
	# setup owns the decoder. Start reading immediately after its only call.
	for i in brushes.tiles.size():
		if brushes.tiles[i][1] in ["MAGMA","FIRE","CAMPFIRE"]:
			stream.luminous[i] = true
	stream.offline.connect(disconnect_game)
	acquiring = true
	offline = "正在连接矮人要塞"
	stream.poll(false)
	brushes.prepare_models(entities.fixtures,manifest)
	if not await brushes.assets.initialize(manifest,brushes.shader,entities.fixtures.material,brushes.resident.trim_material):
		startup.failure = "要塞材质尾链或纹理数组创建失败"
		return
	frame_budget.reserve_materials(brushes.assets.memory)
	while not brushes.prototypes.ready:
		if brushes.prototypes.failure:
			startup.failure = "原型读取失败  "+brushes.prototypes.failure
			return
		await get_tree().process_frame
	terrain.budget = frame_budget
	if lighting.optics:
		terrain.compaction = lighting.optics.scatter
	if not terrain.initialize(brushes):
		offline = "场景编译扩展加载失败"
		return
	frame_budget.update_memory(terrain)
	startup.instantiate(self)
	var shaders: Array = [brushes.shader,terrain.surface.material,terrain.unexplored.material]
	shaders.append(terrain.vegetation.material)
	shaders.append(terrain.water.water)
	shaders.append(brushes.glass)
	shaders.append(brushes.resident.trim_material)
	shaders.append(entities.animals.material)
	shaders.append(entities.fixtures.material)
	terrain.materials.bind([brushes.shader, brushes.glass, terrain.surface.material, entities.fixtures.material])
	for material in shaders:
		lighting.bind(material)
	probes.initialize(self,shaders)
	interior = InteriorLight.new()
	terrain.uploaded.connect(section_uploaded)
	terrain.coverage_changed.connect(entities.coverage_changed)
	terrain.object_surface_changed.connect(entities.terrain_changed.unbind(1))
	terrain.object_surface_changed.connect(geometry_changed)
	entities.brushes = brushes
	entities.terrain = terrain
	terrain.fittings = entities.obstacles
	brushes.bevels.update(camera,brushes.shader,frame_budget.reference_height,selected)
	stream.committed.connect(commit_batch)
	stream.message.connect(packet)
	ready_assets = true


func toggle_rendering(index: int) -> void:
	match index:
		0:
			terrain.craft = not terrain.craft
		1:
			ambience = not ambience
			terrain.ambience = ambience
			air.enabled = ambience and lighting.high and "--no-fog" not in OS.get_cmdline_user_args()
		2:
			action("immersion")
		3:
			multiscale = not multiscale
			brushes.bevels.enabled = multiscale
			brushes.bevels.last = Vector3.INF
			for material: ShaderMaterial in [brushes.shader,terrain.surface.material]:
				material.set_shader_parameter("multiscale",multiscale)
	if index<2:
		for key in terrain.nodes:
			terrain.invalidate(key)
	lighting.reflection_dirty = true
	lamp_timer = 0.0
	var state := [terrain.craft,ambience,not immersion,multiscale]
	var labels := ["砌筑工艺", "环境灯具与空气", "剖面采光", "近景细节"]
	render_notice = labels[index] + ("  ·  开" if state[index] else "  ·  关")
	render_until = Time.get_ticks_msec() + 2200
	hud.queue_redraw()


func create_world() -> void:
	background.layer = -5
	add_child(background)
	var rect := ColorRect.new()
	background.add_child(rect)
	rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var gradient := ShaderMaterial.new()
	gradient.shader = preload("res://shaders/backdrop.gdshader")
	rect.material = gradient
	var world := WorldEnvironment.new()
	world.environment = env
	add_child(world)
	add_child(sun)
	lighting.pipeline_status = startup.created
	lighting.configure(get_viewport(),camera,sun,env)
	air.exposure = env.tonemap_exposure
	air.enabled = lighting.high and "--no-fog" not in OS.get_cmdline_user_args()
	env.volumetric_fog_anisotropy = .45
	env.volumetric_fog_ambient_inject = 0.0
	env.volumetric_fog_sky_affect = 0.0
	var edge := ImmediateMesh.new()
	var edge_material := StandardMaterial3D.new()
	edge_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	edge_material.albedo_color = Color("#ffc661")
	edge.surface_begin(Mesh.PRIMITIVE_LINES, edge_material)
	for i in 4:
		var p := Vector3(-.5, 0, -.5).rotated(Vector3.UP, i * PI / 2.0)
		var q := p.rotated(Vector3.UP, PI / 2)
		for a in [p, q, p + Vector3.UP * 1.02, q + Vector3.UP * 1.02, p, p + Vector3.UP * 1.02]:
			edge.surface_add_vertex(a)
	edge.surface_end()
	marker.mesh = edge
	marker.visible = false
	marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(marker)


func create_camera() -> void:
	# The lens and the independent viewer share the same origin, including in orthographic mode.
	camera_pivot.name = "CameraEye"
	camera_pivot.top_level = true
	add_child(camera_pivot)
	camera.fov = CAMERA_FOV
	camera.current = true
	camera_pivot.add_child(camera)
	update_projection()
	update_camera()


func update_projection() -> void:
	lighting.invalidate()
	background.visible = not perspective
	env.background_mode = Environment.BG_SKY if perspective else Environment.BG_CANVAS
	camera.projection = Camera3D.PROJECTION_PERSPECTIVE if perspective else Camera3D.PROJECTION_ORTHOGONAL


func disconnect_game(reason: String) -> void:
	end_look()
	offline = reason
	if pid != 0:
		frozen = true
		paused = true
		hud.queue_redraw()


func clear_map() -> void:
	startup.new_session()
	release_tracking()
	frame_budget.loading = true
	cancel_landing()
	if tour:
		leave_tour(false)
	tour_notice_until = 0
	air.clear()
	if lighting.history:
		lighting.history.reject()
	if lighting.rays:
		lighting.rays.clear_scene(self)
	tracked.clear()
	terrain.clear()
	brushes.assets.clear_scene()
	lamp_table = LampTable.new()
	ranking_settled = false
	ranked_sources = -1
	ranking_key = []
	pool = {}
	explicit_shares.clear()
	explicit_targets.clear()
	transitioning = false
	fire_sources.clear()
	for group: Node3D in fire_meshes.values():
		group.visible = false
		group.queue_free()
	fire_meshes.clear()
	fire_revision += 1
	contenders.clear()
	shadow_contenders.clear()
	served.clear()
	lamp_paths.clear()
	shadow_lamps.clear()
	shadow_targets.clear()
	shadow_weights.clear()
	probes.clear()
	if interior:
		interior.visible = false
	lighting.invalidate()
	entities.clear()
	need_home = true
	reload_map = true
	marker.visible = false
	selected = null
	block_updates = 0


func packet(kind: int, packet_mode: int, payload: Variant) -> void:
	var d: PackedByteArray = payload if payload is PackedByteArray else PackedByteArray()
	if tour and kind==68:
		var base := Vector3(payload.key.x*16,payload.key.z,payload.key.y*16)
		if AABB(base,Vector3(16,1,16)).grow(3).has_point(tour.position):
			tour.dirty = true
	match kind:
		83:  # S
			disconnect_game(d.get_string_from_utf8())
		72:  # H
			offline = ""
			frozen = false
			pid = d.decode_u32(0)
			last_tick = Time.get_ticks_msec()
			dims = Vector3i(d.decode_u32(4), d.decode_u32(8), d.decode_u32(12))
			var previous_center := game_center
			game_center = Vector3(d.decode_u32(16) + .5, d.decode_u32(24), d.decode_u32(20) + .5)
			paused = bool(d.decode_u32(28))
			region = d.slice(36).get_string_from_utf8()
			brushes.world_seed = hash([region,dims])
			if d.decode_u32(32):
				clear_map()
				center_on_level(game_center)
				print("实时连接 PID ", pid, "  ", region, "  DF地图 ", dims, "  视口 ", game_center)
			elif follow and tracked.is_empty() and game_center != previous_center:
				camera_pivot.position += game_center - previous_center
				if int(game_center.y)!=level:
					set_level(int(game_center.y))
		82:  # R
			entities.species = d.get_string_from_ascii().split("\n")
			entities.catalog.species = entities.species
		74:  # J
			entities.catalog.names(d)
			terrain.trees.tokens = entities.catalog.plants
		73:  # I
			if entities.catalog.receive(d):
				terrain.engravings.art_changed(d.decode_s32(0), d.decode_s16(4))
				entities.art_changed(d.decode_s32(0),d.decode_s16(4))
		80: # P - workpieces and improvements
			entities.mark_hosts(entities.products.receive(payload))
		89: # Y - occupancy and mounted items
			entities.mark_hosts(entities.products.receive_uses(payload))
		69: # E
			terrain.engravings.receive(d, dims, terrain)
		70:  # F - statue designs precede their object snapshot
			entities.catalog.receive_statues(d)
			entities.refresh_statues()
		87:  # W
			entities.receive_profiles(d)
		77:  # M
			terrain.materials.receive(payload)
		90:  # Z
			var sources := {}
			for off in range(0,d.size(),6):
				sources[Vector3(d.decode_s16(off)+.5,d.decode_s16(off+4)+.3,d.decode_s16(off+2)+.5)] = probes.lamp_color
			if sources!=fire_sources:
				air.heat_changed = true
				fire_sources = sources
				lamp_timer = 0
		65:  # A
			air.receive(d,packet_mode)
		68:  # D
			terrain.receive_page(payload,packet_mode)
			air.prune(terrain,payload.key)
			block_updates += 1
			reload_map = true
		85:  # U
			entities.receive_units(d, packet_mode == stream.PATCH)
		117:  # u
			for off in range(0, d.size(), 4):
				entities.remove_unit(d.decode_s32(off))
		66,98:  # B / b
			entities.receive_objects(payload)
		75:  # K
			entities.receive_gates(d)
			lamp_timer = 0.0
			for offset in range(0,d.size(),12):
				var tile := Vector3i(d.decode_s16(offset+4),d.decode_s16(offset+6),d.decode_s16(offset+8))
				var span: Vector2i = entities.gate_span(d.decode_s32(offset),tile)
				var changed := AABB(Vector3(tile.x,tile.z,tile.y),Vector3(span.x,1,span.y))
				if tour and changed.grow(6.).has_point(tour.position):
					tour.dirty = true
				lighting.region_changed(changed.grow(1.))
				if lighting.optics:
					lighting.optics.scatter.invalidate(changed)


func commit_batch() -> void:
	startup.batch = pid!=0 and not frozen
	if not terrain.unexplored.changed.is_empty():
		terrain.unexplored.commit(terrain)
		section_uploaded()
	if selected != null and not terrain.known(selected):
		selected = null
		tracked.clear()
		marker.visible = false
	if entities.objects_dirty:
		entities.rebuild_objects()
		if entities.fixtures_changed:
			terrain.update_building_tiles(entities.details, entities.objects)
			if tour:
				tour.dirty = true
		if need_home and not follow:
			go_home()
		lamp_timer = 0.0
		reload_map = true


func section_uploaded() -> void:
	lamp_timer=0.0
	lighting.region_changed()


func geometry_changed(key: Vector3i, _withdraw: bool, bounds: AABB) -> void:
	if lighting.optics:
		lighting.optics.scatter.invalidate(bounds)
	if lighting.rays and probes.overlaps(key) and key.z<probes.origin.y+probes.LEVELS:
		lighting.region_changed(bounds)


func lighting_level() -> int:
	# The cut is an upper bound. A free camera can be many storeys below it.
	return clampi(floori(camera_pivot.position.y), low, level)


func update_interior() -> void:
	var automatic: bool = probes.below_cut and not immersion and not disable_view_light
	if (automatic or inspect_room) and lighting.indirect and lamp_limit != 0:
		interior.track(camera_pivot.position, probes, terrain.upper, inspect_room)
	else:
		interior.visible = false


# Require a 20 percent advantage for a quarter second. A
# vacancy can be filled immediately. Waiting can break near ties, with a cap on its influence.
func select_lamps(ranks: Dictionary, current: Array, candidates: Dictionary, limit: int) -> Array:
	if limit<=0:
		candidates.clear()
		return []
	var priority := {}
	for p: Vector3 in ranks:
		priority[p] = ranks[p]/(1.2 if current.has(p) else 1.)
	var order := priority.keys()
	order.sort_custom(func(a,b): return a<b if priority[a]==priority[b] else priority[a]<priority[b])
	var preferred := []
	var cells := {}
	for p: Vector3 in order:
		var cell := Vector3i((p/4).floor())
		if cells.get(cell,0)>=8:
			continue
		preferred.append(p)
		cells[cell] = cells.get(cell,0)+1
		if preferred.size()==limit:
			break
	for p in candidates.keys():
		if not preferred.has(p) or current.has(p):
			candidates.erase(p)
	var chosen_lamps := []
	cells.clear()
	var waiting := []
	for p: Vector3 in preferred:
		if not current.has(p):
			var now := Time.get_ticks_msec()
			candidates.get_or_add(p,now)
			if now-int(candidates[p])<250:
				waiting.append(p)
				continue
		chosen_lamps.append(p)
		var cell := Vector3i((p/4).floor())
		cells[cell] = cells.get(cell,0)+1
	for p: Vector3 in current+waiting:
		if chosen_lamps.size()>=limit:
			break
		var cell := Vector3i((p/4).floor())
		if ranks.has(p) and not chosen_lamps.has(p) and cells.get(cell,0)<8:
			chosen_lamps.append(p)
			cells[cell] = cells.get(cell,0)+1
	chosen_lamps.sort_custom(func(a,b): return a<b if priority[a]==priority[b] else priority[a]<priority[b])
	return chosen_lamps


# Let a displaced lamp release its shadow before the slot is reused.
# Actual removals leave the light table immediately, including during a cut.
func select_shadows(active: Array, ranks: Dictionary) -> void:
	var eligible := {}
	for p: Vector3 in active:
		eligible[p] = ranks[p]
	shadow_targets = select_lamps(eligible,shadow_lamps,shadow_contenders,frame_budget.fine_lights)
	for p: Vector3 in shadow_lamps.duplicate():
		if not eligible.has(p) or (not shadow_targets.has(p) and shadow_weights[p]<=0.):
			shadow_lamps.erase(p)
			shadow_weights.erase(p)
	for p: Vector3 in shadow_targets:
		if shadow_lamps.size()>=frame_budget.fine_lights:
			break
		if not shadow_weights.has(p):
			shadow_lamps.append(p)
			shadow_weights[p] = 0. if pool.has(p) else 1.


# A fire reported independently of a hot tile has its own luminous
# volume. Group by block so a change cannot invalidate a distant fire.
func publish_flames(tiles: Dictionary) -> bool:
	var complete := true
	var groups := {}
	for p: Vector3 in fire_sources:
		var cell := Vector3i(floori(p.x),floori(p.z),floori(p.y))
		if not terrain.known(cell) or cell.z<low or cell.z>terrain.upper or tiles.has(cell):
			continue
		var key := Vector3i(cell.x>>4,cell.y>>4,cell.z)
		groups.get_or_add(key,[]).append(p)
	for key: Vector3i in fire_meshes.keys():
		if groups.has(key):
			continue
		var old: Node3D = fire_meshes[key]
		for p: Vector3 in old.get_meta(&"origins"):
			lighting.region_changed(AABB(p,Vector3.ZERO).grow(.24))
		old.visible = false
		old.queue_free()
		fire_meshes.erase(key)
		fire_revision += 1
	for key: Vector3i in groups:
		var points: Array = groups[key]
		var group: Node3D = fire_meshes.get(key)
		if group and group.get_meta(&"origins")==points:
			continue
		if group:
			for p: Vector3 in group.get_meta(&"origins"):
				if not points.has(p):
					lighting.region_changed(AABB(p,Vector3.ZERO).grow(.24))
			group.visible = false
		if not frame_budget.reserve(64*points.size(),0 if group else 64*points.size(),1,true):
			if group:
				fire_revision += 1
			complete = false
			continue
		var batch := preload("res://scripts/batch.gd").new(brushes)
		for p: Vector3 in points:
			batch.put_basis("wick_torch",p,Basis(Vector3.UP,float(hash(p)&255)*TAU/256.),0)
			lighting.region_changed(AABB(p,Vector3.ZERO).grow(.24))
		group = batch.make(group)
		group.visible = true
		if not group.is_inside_tree():
			add_child(group)
		group.set_meta(&"origins",points)
		fire_revision += 1
		group.set_meta(&"joint_revision",fire_revision)
		fire_meshes[key] = group
	return complete


func update_lamps() -> void:
	var eye := camera_pivot.position
	var light_level := lighting_level()
	var focus := detail_center()
	focus.y=light_level+.45
	probes.prepare(terrain,entities,focus,light_level,immersion)
	update_interior()
	if probes.filtered:
		lighting.fort_environment(focus, probes)
	else:
		lighting.local_environment(focus,16)
	var inputs := [eye,focus,low,terrain.upper,terrain.source_revision,fire_sources,
			terrain.rooms.generation,tour!=null,frame_budget.pressure,frame_budget.fine_lights,lamp_limit,probes.lamp_power]
	if ranking_settled and not probes.refresh and inputs==ranking_key:
		return
	ranked_sources = terrain.source_revision
	ranking_key = inputs
	var sources: Array = []
	var lamp_ids := {}
	var cells := {}
	var colors := {}
	var flames := {}
	var hot_tiles := {}
	for p: Vector3 in fire_sources:
		var tile := Vector3i(floori(p.x),floori(p.z),floori(p.y))
		if not terrain.known(tile):
			continue
		var code: int = terrain.get_cell(tile.x,tile.y,tile.z)
		if (code>>16&15)>8 or stream.luminous.has(code&65535):
			hot_tiles[tile] = true
			continue
		colors[p] = fire_sources[p]
		flames[p] = true
		cells[Vector3i(p.floor())] = p
		lamp_ids[p] = Vector4i(floori(p.x),floori(p.z),floori(p.y),1)
	for key:Vector3i in terrain.light_sources:
		if key.z<=terrain.upper and key.z>=low and key.z<probes.origin.y+probes.LEVELS and probes.overlaps(key):
			for p: Vector3 in terrain.light_sources[key]:
				var emitter: Array = terrain.light_sources[key][p]
				var cell := Vector3i(p.floor())
				if cells.has(cell):
					colors.erase(cells[cell])
					flames.erase(cells[cell])
				colors[p] = emitter[0]
				lamp_ids[p] = emitter[2]
				if emitter[1]:
					flames[p] = true
	var all_flames := publish_flames(hot_tiles)
	sources.append_array(colors.keys())
	var chosen := []
	var ranks := {}
	var emitters := []
	var now := Time.get_ticks_msec()
	var changed := {}
	for p in served.keys():
		if not colors.has(p):
			served.erase(p)
			lamp_paths.erase(p)
	for p:Vector3 in sources:
		var center_d := p.distance_squared_to(focus)
		var eye_d := p.distance_squared_to(eye)
		if p.y<low or p.y>=terrain.upper+1 or minf(center_d,eye_d)>4096 or not probes.accepts_lamp(p):
			continue
		emitters.append(p)
		if not served.has(p):
			served[p] = now
		if tour and not terrain.rooms.reached.is_empty() and not terrain.rooms.accessible(p):
			continue
		var score := .65*center_d+.35*eye_d+absf(p.y-focus.y)*24
		var paths := int(probes.clear_line(focus,p))+2*int(probes.clear_line(eye,p))
		if lamp_paths.get(p,-1)!=paths:
			changed[p] = true
		lamp_paths[p] = paths
		if not (paths&1):
			if probes.below_cut and floori(p.y) != light_level:
				continue
			score+=64
		if not (paths&2):
			score+=32
		var tint: Color = colors.get(p,probes.lamp_color)
		var energy: float = tint.srgb_to_linear().get_luminance()
		var radius: float = probes.FIRE_RANGE if flames.has(p) else probes.GLOW_RANGE
		var projected := minf(1.,radius*radius/maxf(.25,eye_d))
		var coverage := .35+.65*sqrt(projected)
		var wait := minf(.18,.000036*(now-int(served[p])))
		var urgency := 1.+wait+(.16 if changed.has(p) else 0.)
		ranks[p]=(score+1.)/(coverage*maxf(.12,energy)*urgency)
	var direct_limit := (48 if frame_budget.pressure else 64) if lighting.optics else 0
	if lamp_limit>=0:
		direct_limit=mini(direct_limit,lamp_limit)
	var desired := select_lamps(ranks,pool.keys(),contenders,direct_limit)
	explicit_targets.clear()
	for p in desired:
		explicit_targets[p] = true
	# A retiring emitter keeps its slot until its first leg has moved to
	# the residual field. Lost sources and newly sealed paths leave now.
	var active := []
	for p in pool:
		if not ranks.has(p) or pool[p].id!=lamp_ids[p]:
			explicit_shares.erase(p)
			continue
		if not explicit_targets.has(p) and explicit_shares.get(p,0.)<=0.:
			explicit_shares.erase(p)
			continue
		active.append(p)
	for p in desired:
		if active.size()>=direct_limit:
			break
		if not active.has(p):
			active.append(p)
			explicit_shares[p] = 1. if pool.is_empty() else 0.
	if direct_limit==0:
		active.clear()
		explicit_shares.clear()
	transitioning = false
	for p in active:
		if explicit_shares[p]!=float(explicit_targets.has(p)):
			transitioning = true
	select_shadows(active,ranks)
	# Both shadow renderers use the same prefix throughout a handoff.
	chosen.append_array(shadow_lamps)
	for p in shadow_lamps:
		served[p] = now
	active.sort()
	for p: Vector3 in active:
		if shadow_lamps.has(p):
			continue
		chosen.append(p)
	# A change of ranking alone leaves the injection set unchanged.
	var generation:int=probes.generation
	probes.illuminate(emitters if lamp_limit!=0 else [],colors,chosen,flames,explicit_shares)
	if generation!=probes.generation:
		lighting.region_changed()
	var previous: Dictionary = lamp_table.sources
	for p in previous:
		if not chosen.has(p) or changed.has(p) or previous[p].light_color!=colors[p]:
			lighting.region_changed(AABB(p,Vector3.ZERO).grow(previous[p].radius))
	for p in chosen:
		if not previous.has(p):
			lighting.region_changed(AABB(p,Vector3.ZERO).grow(probes.FIRE_RANGE))
	ranking_settled = all_flames and contenders.is_empty() and shadow_contenders.is_empty() and not transitioning
	for p in shadow_lamps:
		if not shadow_targets.has(p):
			ranking_settled = false
			break
	var update := lamp_table.points!=chosen or lamp_table.anchors.size()!=shadow_lamps.size()
	if not update:
		for p: Vector3 in chosen:
			var old: Dictionary = pool[p]
			if old.id!=lamp_ids[p] or old.flame!=flames.has(p) or old.power!=probes.lamp_power or old.light_color!=colors[p] or old.radius!=(probes.FIRE_RANGE if flames.has(p) else probes.GLOW_RANGE):
				update = true
				break
	if update:
		pool = {}
		for p: Vector3 in chosen:
			var power: float = probes.lamp_power
			var radius: float = probes.FIRE_RANGE if flames.has(p) else probes.GLOW_RANGE
			pool[p] = {"id":lamp_ids[p],"space":Vector3i((p/4.).floor()),"core":radius/12.,"lumens":LampTable.FIRE_LUMENS,"flame":flames.has(p),"light_color":colors[p],"radius":radius,"power":power}
		lamp_table = LampTable.new(chosen,pool,shadow_lamps.size())


func animate_scene(dt: float) -> void:
	if not paused:
		flame_time += dt
	for p: Vector3 in shadow_lamps:
		var target := 1. if shadow_targets.has(p) else 0.
		shadow_weights[p] = move_toward(shadow_weights[p],target,dt*7.)
		if shadow_weights[p]<=0.:
			lamp_timer = 0.
	if transitioning:
		lamp_table.changing = true
		transitioning = false
		for p: Vector3 in explicit_shares:
			var target := float(explicit_targets.has(p))
			explicit_shares[p] = move_toward(explicit_shares[p],target,dt*7.)
			if explicit_shares[p]!=target:
				transitioning = true
			elif target==0.:
				lamp_timer = 0.
		probes.redistribute(explicit_shares)
	terrain.vegetation.material.set_shader_parameter("wind_time",flame_time)
	var color: Color = probes.lamp_color.srgb_to_linear()
	heat = Vector4(color.r,color.g,color.b,probes.lamp_power)
	for surface: ShaderMaterial in [brushes.shader,terrain.surface.material,terrain.water.lava,entities.fixtures.material]:
		surface.set_shader_parameter("fort_heat",heat)
		surface.set_shader_parameter("flame_time",flame_time)
	lamp_table.animate(flame_time,explicit_shares,shadow_weights,transitioning)


func go_home() -> void:
	follow = false
	need_home = false
	mode = 0
	yaw = .42
	pitch = .91
	var span := 42.0
	var point: Vector3 = game_center if entities.home == Vector3.ZERO else entities.home
	set_level(roundi(point.y))
	# Keep the occupied level in view and leave room for the right-hand controls.
	var area := Rect2()
	for key: Vector3i in terrain.blocks:
		if key.z != level:
			continue
		var cells: PackedInt32Array = terrain.blocks[key]
		for i in 256:
			if not (cells[i]&0xfffff):
				continue
			var q := Vector2(key.x * 16 + (i & 15) + .5, key.y * 16 + (i >> 4) + .5).rotated(yaw)
			if area.position == Vector2.ZERO:
				area.position = q
			area = area.expand(q)
	var aspect := get_viewport().get_visible_rect().size.aspect()
	var fit := maxf((area.size.y + 4.0) * sin(pitch) * 1.19, (area.size.x + 4.0) / (aspect * .76))
	if fit >= 8 and fit < 90:
		span = maxf(18.0, fit)
		var mid := (area.get_center() + Vector2(span * .12, span * .035)).rotated(-yaw)
		point.x = mid.x
		point.z = mid.y
	frame_point(Vector3(point.x, level + EYE_HEIGHT, point.z), overview_span(span))


func overview_span(span: float) -> float:
	# Leave space for the near edge of the tilted map in perspective.
	return span * (1.0 + .5 * cos(pitch) / DISTANCE_PER_TILE) if perspective else span


func view_back() -> Vector3:
	return Vector3(0, sin(pitch), cos(pitch)).rotated(Vector3.UP, yaw)


# The optical centre follows the look direction. The streaming anchor only
# changes on a translation, a zoom, or an explicit framing command.
func view_center() -> Vector3:
	return camera_pivot.position - view_back() * (size * DISTANCE_PER_TILE)


func detail_center() -> Vector3:
	if camera_pivot.position.y <= level:
		return camera_pivot.position
	return camera_pivot.position + frame_offset


func frame_point(point: Vector3, span: float) -> void:
	size = span
	target_size = span
	frame_offset = -view_back() * (span * DISTANCE_PER_TILE)
	camera_pivot.position = point - frame_offset


func center_on_level(point: Vector3) -> void:
	set_level(roundi(point.y))
	frame_point(Vector3(point.x, level + EYE_HEIGHT, point.z), size)


func set_level(n: int) -> void:
	if not follow:
		tracked.clear()
	var prior := Vector3i(level,low,terrain.upper)
	lamp_timer=0.0
	level = clampi(n, 0, maxi(0, dims.z - 1))
	low = level if mode == 1 else 0
	# Walking needs the entire building, including its roof. The HUD and
	# local light probes still follow the storey the visitor is on.
	var high := dims.z - 1 if tour else level
	if prior!=Vector3i(level,low,high):
		lighting.invalidate()
	terrain.rooms.dirty = true
	terrain.update_visibility(low, high)
	entities.visibility(low, high)
	if ready_assets:
		update_lamps()
	selected = null
	marker.visible = false
	reload_map = true


func enter_tour() -> void:
	var point := camera_pivot.position
	if selected != null:
		point = Vector3(selected.x + .5, selected.z, selected.y + .5)
	elif point.y > level + 2 and pitch > .15:
		point = view_center()
		point.y = level
	else:
		point.y = minf(level, point.y)
	var visitor := Tour.new(terrain, entities, dims)
	visitor.spawn = visitor.find_spawn(point)
	if not visitor.spawn.is_finite():
		visitor.free()
		tour_notice_until = Time.get_ticks_msec() + 3500
		hud.queue_redraw()
		return
	tour_notice_until = 0
	release_tracking()
	entering = visitor
	terrain.landing = Vector3i(floori(visitor.spawn.x/16.),floori(visitor.spawn.z/16.),floori(visitor.spawn.y))
	var p := Vector3i(visitor.spawn.floor())
	# Prewarm the first omnidirectional shell, including the floors above
	# the cut. The current camera stays active while the visitor is waiting.
	for z in range(maxi(0,p.y-8),mini(dims.z,p.y+9)):
		for x in range(maxi(0,p.x-8)>>4,(mini(dims.x-1,p.x+8)>>4)+1):
			for y in range(maxi(0,p.z-8)>>4,(mini(dims.y-1,p.z+8)>>4)+1):
				var key := Vector3i(x,y,z)
				if terrain.view.distance_squared(key,visitor.spawn,visitor.spawn)<64.:
					terrain.landing_pages[key] = true
	terrain.view.next_update = 0
	prepare_landing()


func cancel_landing() -> void:
	if entering:
		entering.free()
		entering = null
	terrain.landing = null
	terrain.landing_pages.clear()
	terrain.view.next_update = 0


func prepare_landing() -> void:
	if not entering or not focused or frozen:
		return
	var p := entering.spawn
	var at := Vector3i(floori(p.x),floori(p.z),floori(p.y))
	for step: Vector3i in [Vector3i.ZERO,Vector3i.RIGHT,Vector3i.LEFT,Vector3i.UP,Vector3i.DOWN]:
		var n := at+step
		if n.x>=0 and n.y>=0 and n.x<dims.x and n.y<dims.y and not terrain.observed.has(Vector3i(n.x>>4,n.y>>4,n.z)):
			return
	if not entering.can_land(at):
		cancel_landing()
		tour_notice_until = Time.get_ticks_msec()+3500
		return
	# Every published quadrant includes its walking surface, even under
	# memory pressure. Keep the previous view until the landing is covered.
	for key in terrain.landing_pages:
		if terrain.blocks.has(key) and terrain.ranges.get(key,{}).size()<4:
			return
	for y in range((at.y-3)>>3,((at.y+3)>>3)+1):
		for x in range((at.x-3)>>3,((at.x+3)>>3)+1):
			if entities.queued.has(Vector3i(x,y,at.z)):
				return
	var visitor := entering
	entering = null
	terrain.landing = null
	terrain.landing_pages.clear()
	terrain.view.next_update = 0
	free_view = {
		"selected":selected,"tracked":tracked.duplicate(),"position": camera_pivot.position, "yaw": yaw, "pitch": pitch,
		"size": size, "target_size": target_size, "offset": frame_offset,
		"mode": mode, "level": level, "follow": follow, "perspective": perspective,
		"immersion": immersion, "inspect_room": inspect_room, "disable_view_light": disable_view_light
	}
	tracked.clear()
	if perspective:
		visitor.arrival_path(camera_pivot.position,EYE_HEIGHT)
	tour = visitor
	if probes.filtered:
		immersion = true
		disable_view_light = false
	add_child(tour)
	map_level = -1
	need_home = false
	follow = false
	mode = 0
	perspective = true
	size = 1.5
	target_size = size
	frame_offset = Vector3.ZERO
	pitch = clampf(pitch, -.12, .12)
	if tour.arrival.is_empty():
		camera_pivot.position = tour.position + Vector3.UP * EYE_HEIGHT
		lighting.invalidate()
	update_projection()
	update_camera()
	set_level(floori(tour.position.y))
	begin_look(get_viewport().get_mouse_position())
	hud.queue_redraw()


func leave_tour(restore := true) -> void:
	end_look(restore)
	tour.free()
	tour = null
	map_level = -1
	camera_pivot.position = free_view.position
	yaw = free_view.yaw
	pitch = free_view.pitch
	size = free_view.size
	target_size = free_view.target_size
	frame_offset = free_view.offset
	mode = free_view.mode
	follow = free_view.follow
	perspective = free_view.perspective
	immersion = free_view.immersion
	inspect_room = free_view.inspect_room
	disable_view_light = free_view.disable_view_light
	if not restore:
		lens_mix = 0.
		camera.fov = CAMERA_FOV
	update_projection()
	if restore:
		set_level(free_view.level)
		if free_view.selected != null and terrain.known(free_view.selected):
			selected = free_view.selected
			tracked = free_view.tracked
			update_marker()
		update_camera()
		hud.queue_redraw()
	free_view.clear()


func _physics_process(dt: float) -> void:
	if not tour or not focused or frozen:
		return
	if not tour.arrival.is_empty():
		camera_pivot.position = tour.approach_eye(camera_pivot.position,dt,EYE_HEIGHT)
		if tour.arrival.is_empty() and camera_pivot.position.distance_squared_to(tour.position+Vector3.UP*EYE_HEIGHT)>.25:
			lighting.invalidate()
		return
	var direction := horizontal_input().rotated(Vector3.UP, yaw) if looking else Vector3.ZERO
	tour.walk(dt, direction, Input.is_key_pressed(KEY_SHIFT))
	if tour.position.y < -1:
		leave_tour()
		return
	camera_pivot.position = tour.position + Vector3.UP * EYE_HEIGHT
	var floor_z := clampi(floori(tour.position.y + .35), 0, dims.z - 1)
	if floor_z != level:
		level = floor_z
		lamp_timer = 0.0
		reload_map = true
		selected = null
		marker.visible = false


func action(key: String) -> void:
	if pid == 0:
		return
	if key == "tour":
		if tour:
			leave_tour()
		elif entering:
			cancel_landing()
		else:
			enter_tour()
		return
	if entering:
		cancel_landing()
	if tour and key not in ["trees", "immersion", "view_light"]:
		return
	need_home = false
	match key:
		"home":
			go_home()
		"follow":
			follow = not follow
			if follow and tracked.is_empty():
				center_on_level(game_center)
			elif follow:
				update_tracking(true)
		"higher", "lower":
			follow = false
			set_level(level + (1 if key == "higher" else -1))
		"view_light":
			disable_view_light = inspect_room or interior.visible
			inspect_room = not disable_view_light
			update_interior()
			lighting.reflection_dirty = true
		"immersion":
			inspect_room = false
			disable_view_light = false
			immersion=not immersion
			update_lamps()
			lamp_timer=0.0
		"single":
			mode = 1 - mode
			set_level(level)
		"map":
			follow = false
			mode = 0
			var top: int = dims.z - 1 if terrain.counts.is_empty() else terrain.counts.keys().max()
			set_level(top)
			yaw = .15
			pitch = 1.06
			var span := maxf(dims.y, dims.x * .75) * 1.17
			frame_point(Vector3(dims.x * .5, level + EYE_HEIGHT, dims.y * .5), overview_span(span))
		"trees":
			terrain.toggle_trees()
			if tour:
				tour.dirty = true
		"rotate":
			target_size = size
			yaw += PI / 2.0
		"projection":
			perspective = not perspective
			update_projection()
		"closer":
			zoom(.8)
		"farther":
			zoom(1.25)
	hud.queue_redraw()


func zoom(factor: float) -> void:
	var next_size := target_size * factor
	if next_size > 0 and is_finite(next_size):
		target_size = next_size
		if looking or Input.is_key_pressed(KEY_Q) or Input.is_key_pressed(KEY_E):
			apply_zoom(target_size)


func apply_zoom(span: float) -> void:
	# Translate only by the change in framing distance, along the current line of sight.
	camera_pivot.position += view_back() * ((span - size) * DISTANCE_PER_TILE)
	frame_offset = -view_back() * (span * DISTANCE_PER_TILE)
	size = span


func place_pivot(point: Vector3) -> void:
	follow = false
	need_home = false
	camera_pivot.position = point


func move_pivot(offset: Vector3) -> void:
	place_pivot(camera_pivot.position + offset.rotated(Vector3.UP, yaw))


func horizontal_input() -> Vector3:
	return Vector3(
		float(Input.is_key_pressed(KEY_D)) - float(Input.is_key_pressed(KEY_A)),
		0,
		float(Input.is_key_pressed(KEY_S)) - float(Input.is_key_pressed(KEY_W))
	)


func move_with_keys(dt: float) -> void:
	var direction := horizontal_input()
	direction.y = float(Input.is_key_pressed(KEY_SPACE)) - float(Input.is_key_pressed(KEY_CTRL))
	if direction != Vector3.ZERO:
		var speed := size * (1.5 if Input.is_key_pressed(KEY_SHIFT) else .62)
		move_pivot(direction * speed * dt)


func pan_with_mouse(delta: Vector2) -> void:
	# Near the horizon, moving along the floor has no visible vertical component.
	var screen_down := Vector3(0, -cos(pitch), sin(pitch))
	var floor_weight := smoothstep(deg_to_rad(10), deg_to_rad(30), absf(pitch))
	var down := screen_down.lerp(Vector3.BACK * signf(pitch), floor_weight)
	down /= down.dot(screen_down)
	var units_per_pixel := size / get_viewport().get_visible_rect().size.y
	move_pivot(-(Vector3.RIGHT * delta.x + down * delta.y) * units_per_pixel)


func begin_look(start: Vector2) -> void:
	if not looking:
		look_start = start
		looking = true
		ignore_motion = true
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func end_look(restore_cursor := true) -> void:
	if not looking:
		return
	looking = false
	if tour:
		tour.jump_requested = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if restore_cursor:
		get_viewport().warp_mouse(look_start)


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		focused = false
		recapture = looking and tour != null
		if tour:
			tour.velocity = Vector3.ZERO
		end_look(false)
	elif what == NOTIFICATION_WM_WINDOW_FOCUS_IN:
		focused = true
		if recapture and tour and not get_tree().paused:
			begin_look(get_viewport().get_mouse_position())
		recapture = false


func _unhandled_input(event: InputEvent) -> void:
	if not focused or not startup.presented:
		return
	if event is InputEventMouseMotion and looking and ignore_motion:
		ignore_motion = false
		return
	if event is InputEventKey and event.pressed and not event.echo:
		var keys := {
			KEY_V: "tour",
			KEY_H: "home",
			KEY_F: "follow",
			KEY_PAGEUP: "higher",
			KEY_PAGEDOWN: "lower",
			KEY_P: "projection",
			KEY_TAB: "map",
			KEY_C: "single",
			KEY_I: "immersion",
			KEY_L: "view_light",
			KEY_T: "trees",
			KEY_R: "rotate",
			KEY_EQUAL: "closer",
			KEY_MINUS: "farther"
		}
		if ready_assets and event.keycode >= KEY_F2 and event.keycode <= KEY_F5:
			toggle_rendering(event.keycode-KEY_F2)
		if event.keycode == KEY_N and selected != null:
			selection_index += 1
			select_host()
		if event.keycode == KEY_F1:
			hud.visible = not hud.visible
		if event.keycode == KEY_ESCAPE:
			if entering:
				cancel_landing()
				return
			if tour:
				leave_tour()
				return
			end_look()
			tracked.clear()
			selected = null
			marker.visible = false
		if event.keycode == KEY_F11:
			var window := get_window()
			window.mode = (
				Window.MODE_WINDOWED if window.mode == Window.MODE_FULLSCREEN else Window.MODE_FULLSCREEN
			)
		if keys.has(event.keycode):
			action(keys[event.keycode])
		if tour and looking and event.keycode == KEY_SPACE:
			tour.jump_requested = true
	if pid == 0:
		return
	if tour:
		if event is InputEventMouseMotion and looking:
			var motion: Vector2 = event.screen_relative
			yaw -= motion.x * .002
			pitch = clampf(pitch + motion.y * .002, -PI * .495, PI * .495)
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			if looking:
				select_at(get_viewport().get_visible_rect().get_center())
			else:
				begin_look(event.position)
		return
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_RIGHT:
			if event.pressed:
				# Stop residual zoom before turning toward a different direction.
				target_size = size
				begin_look(event.position)
			else:
				end_look()
			return
		if not event.pressed:
			return
		if event.button_index == MOUSE_BUTTON_LEFT:
			if not hud.visible or not hud.clicked(event.position):
				select_at(event.position)
				if event.double_click and selected != null:
					follow = false
					need_home = false
					frame_point(Vector3(selected.x + .5, selected.z + EYE_HEIGHT, selected.y + .5), 1.85)
					marker.visible = false
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP or event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			var up: bool = event.button_index == MOUSE_BUTTON_WHEEL_UP
			if event.shift_pressed:
				action("higher" if up else "lower")
			else:
				zoom(.865 if up else 1.156)
	if event is InputEventMouseMotion:
		if looking and event.button_mask & MOUSE_BUTTON_MASK_RIGHT:
			need_home = false
			yaw -= event.relative.x * .006
			pitch = clampf(pitch + event.relative.y * .006, -PI / 2, PI / 2)
		if event.button_mask & MOUSE_BUTTON_MASK_MIDDLE:
			pan_with_mouse(event.relative)


func select_host(preferred: Variant = null) -> void:
	tracked.clear()
	if selected == null:
		return
	var options := []
	for id in entities.actors:
		var p: Vector3 = entities.actors[id].target
		if selected == Vector3i(floori(p.x),floori(p.z),floori(p.y)):
			options.append({"unit":id})
	if entities.details.has(selected):
		var building: int = entities.details[selected][0]
		options.append({"host":building})
		for part in entities.products.parts.get(building,[]):
			options.append({"host":~part.item})
	for id in entities.mounted_at.get(selected,[]):
		options.append({"host":id})
	for id in entities.piles.get(selected,[]):
		options.append({"host":id})
	if options.is_empty():
		return
	if preferred!=null:
		var slot := options.find({"host":preferred})
		if slot>=0:
			selection_index = slot
	tracked = options[selection_index % options.size()]
	var id: int = tracked.unit if tracked.has("unit") else tracked.host
	render_notice = ("居民" if tracked.has("unit") else ("建筑" if id>=0 else "物品"))+" #%d" % (id if id>=0 else ~id)
	render_until = Time.get_ticks_msec()+1800


func release_tracking() -> void:
	if track_destination!=null and not entering:
		terrain.landing_pages.clear()
		terrain.landing = null
		terrain.view.next_update = 0
	track_destination = null
	track_frame = false


func track_ready(at: Vector3i) -> bool:
	if track_destination!=at:
		terrain.landing_pages.clear()
		track_destination = at
		terrain.landing = Vector3i(at.x>>4,at.y>>4,at.z)
		terrain.view.next_update = 0
		for z in range(maxi(0,at.z-1),mini(dims.z,at.z+2)):
			for x in range(maxi(0,at.x-3)>>4,(mini(dims.x-1,at.x+3)>>4)+1):
				for y in range(maxi(0,at.y-3)>>4,(mini(dims.y-1,at.y+3)>>4)+1):
					terrain.landing_pages[Vector3i(x,y,z)] = true
	if not terrain.known(at):
		return false
	for y in range(maxi(0,at.y-2)>>3,(mini(dims.y-1,at.y+2)>>3)+1):
		for x in range(maxi(0,at.x-2)>>3,(mini(dims.x-1,at.x+2)>>3)+1):
			var page := Vector3i(x,y,at.z)
			if not terrain.published(page):
				return false
			for owner in entities.owners(page):
				if entities.queued.has(owner):
					return false
	return true


func update_tracking(frame := false) -> void:
	if tracked.is_empty() or tour or entering:
		release_tracking()
		return
	var point := Vector3.INF
	if tracked.has("unit") and entities.actors.has(tracked.unit):
		point = entities.actors[tracked.unit].node.position
	elif tracked.has("host"):
		var id: int = tracked.host
		var owner_id: int = entities.products.installed_on.get(id,entities.products.mounted.get(id,id))
		if entities.object_rows.has(owner_id):
			var row: PackedByteArray = entities.object_rows[owner_id]
			point = Vector3(row.decode_s16(4)+.5,row.decode_s16(8),row.decode_s16(6)+.5)
		elif id<0 and entities.carried.has(~id):
			var unit: int = entities.carried[~id]
			if entities.actors.has(unit):
				point = entities.actors[unit].node.position
	if not point.is_finite():
		release_tracking()
		tracked.clear()
		follow = false
		selected = null
		update_marker()
		return
	var next := Vector3i(floori(point.x),floori(point.z),roundi(point.y))
	if follow and (track_destination!=null or not terrain.known(next) or next.z!=level or point.distance_squared_to(detail_center())>64.):
		track_frame = track_frame or frame
		if terrain.unexplored.contains(next.x,next.y,next.z):
			release_tracking()
		elif not track_ready(next):
			return
		frame = track_frame
	release_tracking()
	if not terrain.known(next):
		tracked.clear()
		selected = null
		follow = false
		update_marker()
		return
	if follow:
		if level != next.z:
			set_level(next.z)
		var aim := point+Vector3.UP*EYE_HEIGHT
		if frame:
			frame_point(aim,size)
		else:
			camera_pivot.position += aim-view_center()
	selected = next
	update_marker()


func select_at(pos: Vector2) -> void:
	follow = false
	selection_index = 0
	var origin := camera.project_ray_origin(pos)
	var ray := camera.project_ray_normal(pos)
	selected = null
	var result := {"distance":camera.far*camera.far,"host":null,"cell":null}
	var upper: int = terrain.upper if tour else level
	var volume := AABB(Vector3(0,low-.24,0),Vector3(dims.x,upper-low+1,dims.y))
	var enter: Variant = origin if volume.has_point(origin) else volume.intersects_ray(origin,ray)
	if enter!=null:
		# Shift Y by slab depth so the integer cell includes its own floor.
		var start := origin+Vector3.UP*.24
		var cursor := Vector3i((Vector3(enter)+Vector3.UP*.24+ray*.0002).floor())
		var step := Vector3i(ray.sign())
		var boundary := Vector3(INF,INF,INF)
		var stride := Vector3.ZERO
		for axis in 3:
			if step[axis]!=0:
				stride[axis] = absf(1./ray[axis])
				boundary[axis] = (float(cursor[axis])+float(step[axis]>0)-start[axis])/ray[axis]
		var visited := {}
		while cursor.x>=0 and cursor.x<dims.x and cursor.z>=0 and cursor.z<dims.y and cursor.y>=low and cursor.y<=upper:
			var key := Vector3i(cursor.x,cursor.z,cursor.y)
			var page := Vector3i(cursor.x>>3,cursor.z>>3,cursor.y)
			if terrain.known(key) and terrain.published(page) and terrain.rooms.portals.admits(page):
				if not visited.has(page):
					visited[page] = true
					entities.select_bounds(page,origin,ray,result)
				var hit_distance := INF
				if entities.objects.get(key,"") in ["building_door","building_hatch"]:
					hit_distance = entities.gate_hit(key,origin,ray)
				else:
					var tile: Array = terrain.tile_info(key.x,key.y,key.z)
					var tall: bool = tile[0] in ["WALL","RAMP","FORTIFICATION","TREE"]
					if tall or terrain.has_floor_slab(key.x,key.y,key.z):
						var box := AABB(Vector3(cursor)-Vector3.UP*.24,Vector3(1,1. if tall else .24,1))
						var hit = box.intersects_ray(origin,ray)
						if hit!=null:
							hit_distance = origin.distance_squared_to(hit)
				if hit_distance<result.distance:
					result.distance = hit_distance
					result.cell = key
					result.host = null
			var axis := boundary.min_axis_index()
			if boundary[axis]*boundary[axis]>result.distance:
				break
			cursor[axis] += step[axis]
			boundary[axis] += stride[axis]
	selected = result.cell
	if selected!=null and terrain.unexplored.occludes(origin,origin+ray*sqrt(result.distance)):
		selected = null
	select_host(result.host)
	update_marker()


func update_marker() -> void:
	marker.visible = selected != null
	if marker.visible:
		marker.position = Vector3(selected.x + .5, selected.z + .018, selected.y + .5)


# Approximate the minimap outline only. The renderer uses the actual camera frustum.
func view_depth() -> float:
	var span := 2.0 * Vector2(dims.x, dims.y).length()
	var slope := absf(sin(pitch))
	return span if span * slope <= size else size / slope


func update_camera() -> void:
	camera.size = size
	camera_pivot.rotation = Vector3(-pitch, yaw, 0)
	camera.near = clampf(size * .01, .005, .1)
	var distance := size * DISTANCE_PER_TILE
	camera.far = maxf(800, Vector3(dims).length()+2.) if tour else maxf(800, distance + maxi(dims.x, dims.y) * 1.8)
	lighting.tick(distance + size * 6.0)


func _process(dt: float) -> void:
	if not ready_assets:
		if acquiring:
			stream.poll(false)
		if hud:
			hud.queue_redraw()
		return
	frame_budget.begin()
	if not startup.warmed:
		startup.warm(self)
		if startup.warmed:
			preload("res://scripts/scene_work.gd").limit(8)
		hud.queue_redraw()
		if not startup.failure.is_empty():
			stream.poll(false)
			return
	stream.poll()
	terrain.engravings.refresh(terrain, entities.catalog, dims)
	if pid == 0:
		hud.queue_redraw()
		return
	if not frozen and Time.get_ticks_msec() - last_tick > 10000:
		disconnect_game("采集超时，等待游戏进程")
		stream.close()
		return
	if frozen:
		hud.queue_redraw()
		return
	if startup.presented and not tour and focused:
		move_with_keys(dt)
		var turn := float(Input.is_key_pressed(KEY_E)) - float(Input.is_key_pressed(KEY_Q))
		if turn:
			target_size = size
			yaw += dt * 1.5 * turn
		if size != target_size:
			var span := lerpf(size, target_size, 1.0 - exp(-13 * dt))
			apply_zoom(target_size if is_equal_approx(span, target_size) else span)
	update_tracking()
	lens_mix = move_toward(lens_mix,1. if tour else 0.,dt/.32)
	var aperture := lerpf(tan(deg_to_rad(CAMERA_FOV*.5)),tan(deg_to_rad(Tour.FOV*.5)),smoothstep(0.,1.,lens_mix))
	camera.fov = rad_to_deg(atan(aperture))*2.
	var pressure_before := frame_budget.pressure
	frame_budget.ortho_map = not perspective and size>60.
	frame_budget.tick(get_viewport(),terrain,dt)
	if pressure_before!=frame_budget.pressure:
		lamp_timer = 0.
	update_camera()
	terrain.water.tick(dt,paused)
	terrain.rooms.refresh(terrain,entities,detail_center())
	terrain.rooms.portals.update(camera,tour!=null and terrain.rooms.enclosed)
	air.advance(self,dt)
	var destination: Variant = track_destination if track_destination!=null else selected
	if entering:
		var p := entering.spawn
		destination = Vector3i(floori(p.x),floori(p.z),floori(p.y))
	stream.focus(detail_center(), ceili(size), destination, terrain.rooms,dims.z if tour else 0)
	if destination!=null:
		terrain.view.pin(Vector3i(destination.x>>4,destination.y>>4,destination.z))
	if stream.corridor.is_finite():
		var waypoint := detail_center()
		for point: Vector3 in terrain.rooms.route:
			terrain.view.preload_route(waypoint,point)
			waypoint = point
	entities.focus_piles(detail_center(),tour!=null,selected,tracked)
	var focus := detail_center()
	terrain.plan(camera,focus,stream.TOUR_RADIUS if tour else 0)
	stream.coverage(terrain)
	if entering:
		focus = entering.spawn
	elif track_destination!=null:
		focus = Vector3(track_destination.x+.5,track_destination.z+.4,track_destination.y+.5)
	var backlog: int = terrain.view.backlog+terrain.view.dress_queue.size()+terrain.pending.size()+entities.queued.size()
	var deadline := frame_budget.publication_deadline(backlog)
	brushes.resident.jobs.publish(frame_budget,mini(deadline,Time.get_ticks_usec()+380))
	brushes.bevels.update(camera,brushes.shader,frame_budget.reference_height,selected)
	brushes.bevels.publish(frame_budget,mini(deadline,Time.get_ticks_usec()+230))
	var now := Time.get_ticks_usec()
	terrain.pump(now+maxi(200,(deadline-now)>>2))
	var slots := frame_budget.slots
	var first_deadline := deadline
	if not terrain.completed.is_empty() and not entities.queued.is_empty():
		first_deadline = (Time.get_ticks_usec()+deadline)>>1
	var count := 0
	# Alternate the first slot. Even an expensive single edit cannot
	# permanently starve the other queue. Both share the same frame quota.
	if Engine.get_process_frames()&1 and not entities.queued.is_empty():
		count = entities.publish_pages(focus,first_deadline,slots)
		if Time.get_ticks_usec()<deadline:
			terrain.publish_pages(deadline,slots-count)
	else:
		var submitted: int = terrain.publish_pages(first_deadline,slots)
		if Time.get_ticks_usec()<deadline:
			count = entities.publish_pages(focus,deadline,slots-submitted)
	if entering:
		prepare_landing()
	for page: Vector3i in entities.obstacles_changed:
		terrain.fitted_changed(page)
		var center := Vector3(page.x*8+4,page.z+.5,page.y*8+4)
		if lighting.optics:
			lighting.optics.scatter.invalidate(AABB(center-Vector3(4,.5,4),Vector3(8,1,8)))
		if lighting.rays and (center-camera_pivot.position).length_squared()<400:
			lighting.region_changed(AABB(center-Vector3(4,.5,4),Vector3(8,1,8)))
		if tour and not tour.dirty:
			var gap := ((center-tour.position).abs()-Vector3(4,.5,4)).max(Vector3.ZERO)
			if gap.length_squared()<=27.0:
				tour.dirty = true
	entities.obstacles_changed.clear()
	if count:
		lamp_timer = 0.0
	if probes.roof and probes.roof.is_inside_tree():
		lamp_timer-=dt
		if lamp_timer<=0 or ranked_sources!=terrain.source_revision or not terrain.changes.is_empty() or probes.origin.y + 1 != lighting_level():
			update_lamps()
			lamp_timer=.22
		elif probes.below_cut or inspect_room:
			update_interior()
		if probes.remaining == 1:
			lighting.reflection_dirty = true
		probes.step()
	animate_scene(dt)
	entities.move(dt,camera_pivot.position,tour!=null,EYE_HEIGHT,self)
	brushes.prototypes.update(self)
	terrain.engravings.detail(camera,frame_budget)
	brushes.assets.trim_detail(self,frame_budget)
	if lighting.rays:
		lighting.rays.submit(self)
	if lighting.optics:
		lighting.optics.scatter.publish(frame_budget,camera)
		lighting.optics.submit(self,dt)
	elapsed += dt
	if elapsed > .08:
		if reload_map and (map_level != level or Time.get_ticks_msec() - last_map_build >= 650):
			hud.update_map()
			last_map_build = Time.get_ticks_msec()
			map_level = level
			reload_map = false
		hud.queue_redraw()
		elapsed = 0

	startup.present(self)
	terrain.effects.clear()
	frame_budget.finish()


func _exit_tree() -> void:
	if builder.is_started():
		builder.wait_to_finish()
	cancel_landing()
	if lighting.rays:
		camera.compositor = null
		lighting.rays.source.skin.close()
		RenderingServer.call_on_render_thread(lighting.rays.dispose)
		RenderingServer.call_on_render_thread(lighting.optics.close)
	end_look(false)
	stream.close()
	brushes.prototypes.close()
	brushes.assets.close()
	brushes.resident.jobs.close()
	terrain.close()
