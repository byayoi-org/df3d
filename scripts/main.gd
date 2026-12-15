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
var lamp_limit:=int(Lighting.option("lamp-budget","-1"))
var pool := {}
var fire_sources := {}
var contenders := {}
var shadow_contenders := {}
var shadow_lamps := []
var shadow_targets := []
var shadow_weights := {}
var flame_time := 0.0
var disable_view_light := false
var inspect_room := "--view-light" in OS.get_cmdline_user_args()
var multiscale := true
var ambience := true
var tracked := {}
var selection_index := 0
var frozen := false
var render_notice := ""
var render_until := 0


func needs_build() -> bool:
	var library := "res://.local/bin/heap.dll" if OS.get_name() == "Windows" else "res://.local/bin/heap.so"
	for path in [frame_budget.EXTENSION, library, stream.reader_path]:
		if not FileAccess.file_exists(path):
			return true
	var compiled := mini(FileAccess.get_modified_time(brushes.MANIFEST), FileAccess.get_modified_time(brushes.assets.PATH))
	for input in ["res://tools/fortress_assets.py","res://.local/library.json","res://.local/assets.bin"]:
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
	if not brushes.load_local(entities.fixtures, manifest):
		offline = "无法加载要塞体素或材质贴图"
		startup_hint = "请查看 Godot 输出中的图形设备错误"
		return
	frame_budget.reserve_materials(brushes.assets.memory)
	terrain.budget = frame_budget
	if lighting.optics:
		terrain.compaction = lighting.optics.scatter
	if not terrain.initialize(brushes, entities.fixtures):
		offline = "场景编译扩展加载失败"
		return
	ready_assets = true
	offline = "正在连接矮人要塞"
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
	terrain.object_surface_changed.connect(entities.terrain_changed.unbind(1))
	terrain.object_surface_changed.connect(geometry_changed)
	entities.brushes = brushes
	entities.terrain = terrain
	terrain.fittings = entities.obstacles
	brushes.bevels.update(camera,brushes.shader)
	stream.committed.connect(commit_batch)
	stream.message.connect(packet)
	stream.offline.connect(disconnect_game)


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
	pool.clear()
	fire_sources.clear()
	contenders.clear()
	shadow_contenders.clear()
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


func packet(kind: int, mode: int, d: PackedByteArray) -> void:
	if tour and kind == 68 and d.size()>=6:
		var base := Vector3(d.decode_u16(0)*16,d.decode_u16(4),d.decode_u16(2)*16)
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
			entities.mark_hosts(entities.products.receive(d,mode))
		89: # Y - occupancy and mounted items
			entities.mark_hosts(entities.products.receive_uses(d))
		69: # E
			terrain.engravings.receive(d, dims, terrain)
		70:  # F - statue designs precede their object snapshot
			entities.catalog.receive_statues(d)
			entities.refresh_statues()
		87:  # W
			entities.receive_profiles(d)
		77:  # M
			terrain.materials.receive(d)
		90:  # Z
			var sources := {}
			for off in range(0,d.size(),6):
				sources[Vector3(d.decode_s16(off)+.5,d.decode_s16(off+4)+.3,d.decode_s16(off+2)+.5)] = probes.lamp_color
			if sources!=fire_sources:
				air.heat_changed = true
				fire_sources = sources
				lamp_timer = 0
		65:  # A
			air.receive(d,mode)
		68:  # D
			terrain.receive_page(d, mode)
			if d.size()>=45:
				air.prune(terrain,Vector3i(d.decode_u16(0),d.decode_u16(2),d.decode_u16(4)))
			block_updates += 1
			reload_map = true
		85:  # U
			entities.receive_units(d, mode == stream.PATCH)
		117:  # u
			for off in range(0, d.size(), 4):
				entities.remove_unit(d.decode_s32(off))
		66:  # B
			entities.receive_objects(d, mode == stream.PATCH)
		98:  # b
			entities.remove_objects(d)
		75:  # K
			entities.receive_gates(d)
			lamp_timer = 0.0
			for offset in range(0,d.size(),12):
				var pos := Vector3(d.decode_s16(offset+4),d.decode_s16(offset+8),d.decode_s16(offset+6))
				if tour and (pos-tour.position).abs().length_squared()<36.0:
					tour.dirty = true
				lighting.region_changed(AABB(pos-Vector3.ONE,Vector3.ONE*3))


func commit_batch() -> void:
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


# Count consecutive wins against an incumbent with a 12% margin. A
# vacancy can be filled immediately. Elapsed waiting time never buys a slot.
func select_lamps(ranks: Dictionary, current: Array, candidates: Dictionary, limit: int) -> Array:
	if limit<=0:
		candidates.clear()
		return []
	var priority := {}
	for p: Vector3 in ranks:
		priority[p] = ranks[p]*(.88 if current.has(p) else 1.)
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
	var selected := []
	cells.clear()
	var waiting := []
	for p: Vector3 in preferred:
		if not current.has(p):
			candidates[p] = candidates.get(p,0)+1
			if candidates[p]<3:
				waiting.append(p)
				continue
		selected.append(p)
		var cell := Vector3i((p/4).floor())
		cells[cell] = cells.get(cell,0)+1
	for p: Vector3 in current+waiting:
		if selected.size()>=limit:
			break
		var cell := Vector3i((p/4).floor())
		if ranks.has(p) and not selected.has(p) and cells.get(cell,0)<8:
			selected.append(p)
			cells[cell] = cells.get(cell,0)+1
	selected.sort_custom(func(a,b): return a<b if priority[a]==priority[b] else priority[a]<priority[b])
	return selected


# Let a displaced lamp release its shadow before the slot is reused.
# Actual removals leave the light table immediately, including during a cut.
func select_shadows(active: Array, ranks: Dictionary) -> void:
	var eligible := {}
	for p: Vector3 in active:
		eligible[p] = ranks[p]
	shadow_targets = select_lamps(eligible,shadow_lamps,shadow_contenders,12)
	for p: Vector3 in shadow_lamps.duplicate():
		if not eligible.has(p) or (not shadow_targets.has(p) and shadow_weights[p]<=0.):
			shadow_lamps.erase(p)
			shadow_weights.erase(p)
	for p: Vector3 in shadow_targets:
		if shadow_lamps.size()>=12:
			break
		if not shadow_weights.has(p):
			shadow_lamps.append(p)
			shadow_weights[p] = 0. if pool.has(p) else 1.


func update_lamps() -> void:
	var eye := camera_pivot.position
	var light_level := lighting_level()
	var focus := detail_center()
	focus.y=light_level+.45
	probes.prepare(terrain,entities,focus,light_level,immersion)
	update_interior()
	var sources: Array = entities.emitters.duplicate()
	var colors := fire_sources.duplicate()
	var flames := fire_sources.duplicate()
	for p: Vector3 in sources:
		flames[p] = true
	for key:Vector3i in terrain.light_sources:
		if key.z<=terrain.upper and key.z>=low and key.z<probes.origin.y+probes.LEVELS and probes.overlaps(key):
			for p: Vector3 in terrain.light_sources[key]:
				var emitter: Array = terrain.light_sources[key][p]
				colors[p] = emitter[0]
				if emitter[1]:
					flames[p] = true
	sources.append_array(colors.keys())
	var chosen := []
	var ranks := {}
	var emitters := []
	var multiplicity := {}
	for p:Vector3 in sources:
		var center_d := p.distance_squared_to(focus)
		var eye_d := p.distance_squared_to(eye)
		if p.y<low or p.y>=terrain.upper+1 or minf(center_d,eye_d)>4096 or not probes.accepts_lamp(p):
			continue
		emitters.append(p)
		multiplicity[p]=multiplicity.get(p,0)+1
		if tour and not terrain.rooms.reached.is_empty() and not terrain.rooms.accessible(p):
			continue
		var score := .65*center_d+.35*eye_d+absf(p.y-focus.y)*24
		if not probes.clear_line(focus,p):
			if probes.below_cut and floori(p.y) != light_level:
				continue
			score+=64
		if not probes.clear_line(eye,p):
			score+=32
		var tint: Color = colors.get(p,probes.lamp_color)
		var energy: float = tint.srgb_to_linear().get_luminance()*multiplicity[p]
		var radius: float = probes.FIRE_RANGE if flames.has(p) else probes.GLOW_RANGE
		var projected := minf(1.,radius*radius/maxf(.25,eye_d))
		var coverage := .35+.65*sqrt(projected)
		ranks[p]=(score+1.)/(coverage*maxf(.12,energy))
	var direct_limit := (48 if frame_budget.pressure else 64) if lighting.optics else 0
	if lamp_limit>=0:
		direct_limit=mini(direct_limit,lamp_limit)
	var active := select_lamps(ranks,pool.keys(),contenders,direct_limit)
	select_shadows(active,ranks)
	# Both shadow renderers use the same prefix throughout a handoff.
	chosen.append_array(shadow_lamps)
	active.sort()
	for p: Vector3 in active:
		if shadow_lamps.has(p):
			continue
		chosen.append(p)
	# A change of ranking alone leaves the injection set unchanged.
	var generation:int=probes.generation
	probes.illuminate(emitters if lamp_limit!=0 else [],colors,chosen,flames)
	if generation!=probes.generation:
		lighting.region_changed()
	if probes.filtered:
		lighting.fort_environment(focus, probes)
	else:
		lighting.local_environment(focus,16)
	pool.clear()
	for p: Vector3 in chosen:
		var power: float = probes.lamp_power*multiplicity[p]
		var radius: float = probes.FIRE_RANGE if flames.has(p) else probes.GLOW_RANGE
		pool[p] = {"flame":flames.has(p),"light_color":colors.get(p,probes.lamp_color),"radius":radius,"power":power,"light_energy":power}


func animate_scene(dt: float) -> void:
	if not paused:
		flame_time += dt
	for p: Vector3 in shadow_lamps:
		var target := 1. if shadow_targets.has(p) else 0.
		shadow_weights[p] = move_toward(shadow_weights[p],target,dt*7.)
		if shadow_weights[p]<=0.:
			lamp_timer = 0.
	terrain.vegetation.material.set_shader_parameter("wind_time",flame_time)
	entities.fixtures.material.set_shader_parameter("flame_time",flame_time)
	for p: Vector3 in pool:
		var lamp: Dictionary = pool[p]
		var phase := p.x*3.1+p.z*5.7
		var power: float = lamp.power
		if lamp.flame:
			power *= 1.0+.012*sin(flame_time*3.2+phase)+.006*sin(flame_time*5.7-phase)
		lamp.light_energy = power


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
	entering = visitor
	terrain.landing = Vector3i(floori(visitor.spawn.x/16.),floori(visitor.spawn.z/16.),floori(visitor.spawn.y))
	var p := Vector3i(visitor.spawn.floor())
	for z in range(p.y-1,p.y+2):
		for x in range((p.x-3)>>4,((p.x+3)>>4)+1):
			for y in range((p.z-3)>>4,((p.z+3)>>4)+1):
				terrain.landing_pages[Vector3i(x,y,z)] = true
	terrain.view.next_update = 0
	prepare_landing()


func cancel_landing() -> void:
	if entering:
		entering.free()
		entering = null
	terrain.landing = null
	terrain.landing_pages.clear()


func prepare_landing() -> void:
	if not entering or not focused or frozen:
		return
	var p := entering.spawn
	var at := Vector3i(floori(p.x),floori(p.z),floori(p.y))
	if not entering.can_land(at):
		cancel_landing()
		tour_notice_until = Time.get_ticks_msec()+3500
		return
	for key in terrain.landing_pages:
		if terrain.blocks.has(key) and (not terrain.nodes.has(key) or terrain.dirty.has(key)):
			return
	# A base can already have collision while the walking surface and its
	# dressing are still in flight. Wait only for the visible landing area.
	var wait_detail: bool = not frame_budget.pressure and at.z>=terrain.lower and at.z<=terrain.upper
	for y in range((at.y-3)>>3,((at.y+3)>>3)+1):
		for x in range((at.x-3)>>3,((at.x+3)>>3)+1):
			if entities.queued.has(Vector3i(x,y,at.z)):
				return
			var key := Vector3i(x>>1,y>>1,at.z)
			if wait_detail and terrain.blocks.has(key):
				var part: Node3D = terrain.ranges[key].get((x&1)+2*(y&1))
				if not part or not part.has_node("Detail"):
					return
	var visitor := entering
	entering = null
	terrain.landing = null
	terrain.landing_pages.clear()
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
	if not focused:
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


func select_host() -> void:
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
	for id in entities.piles.get(selected,[]):
		options.append({"host":id})
	if options.is_empty():
		return
	tracked = options[selection_index % options.size()]
	var id: int = tracked.unit if tracked.has("unit") else tracked.host
	render_notice = ("居民" if tracked.has("unit") else ("建筑" if id>=0 else "物品"))+" #%d" % (id if id>=0 else ~id)
	render_until = Time.get_ticks_msec()+1800


func update_tracking(frame := false) -> void:
	if tracked.is_empty() or tour:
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
		tracked.clear()
		follow = false
		selected = null
		update_marker()
		return
	var next := Vector3i(floori(point.x),floori(point.z),roundi(point.y))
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
	var nearest := camera.far * camera.far
	selected = null
	# Select the nearest volume even when the ray runs parallel to the floor.
	for block: Vector3i in terrain.blocks:
		if block.z < low or block.z > (terrain.upper if tour else level):
			continue
		var base := Vector3(block.x * 16, block.z - .24, block.y * 16)
		if AABB(base, Vector3(16, 1.24, 16)).grow(.5).intersects_ray(origin, ray) == null:
			continue
		var cells: PackedInt32Array = terrain.blocks[block]
		for i in 256:
			var key := Vector3i(block.x * 16 + (i & 15), block.y * 16 + (i >> 4), block.z)
			var occupied: bool = entities.objects.has(key) and terrain.known(key)
			var id := cells[i] & 65535
			if (not (cells[i]&0xfffff) and not occupied) or id >= brushes.tiles.size():
				continue
			if occupied and entities.objects[key] in ["building_door","building_hatch"]:
				var distance: float = entities.gate_hit(key,origin,ray)
				if distance<nearest:
					nearest = distance
					selected = key
				continue
			var tall: bool = occupied or brushes.tiles[id][0] in ["WALL", "RAMP", "FORTIFICATION"]
			var bounds := AABB(Vector3(key.x, key.z - .24, key.y), Vector3(1, 1.24 if tall else .24, 1))
			var hit = bounds.intersects_ray(origin, ray)
			if hit != null and origin.distance_squared_to(hit) < nearest:
				nearest = origin.distance_squared_to(hit)
				selected = key
	if selected != null and terrain.unexplored.occludes(origin, origin + ray * sqrt(nearest)):
		selected = null
	select_host()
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
	camera.far = maxf(800, distance + maxi(dims.x, dims.y) * 1.8)
	if ready_assets:
		brushes.bevels.update(camera, brushes.shader)
	lighting.tick(distance + size * 6.0)


func _process(dt: float) -> void:
	if not ready_assets:
		return
	frame_budget.begin()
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
	if not tour and focused:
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
	frame_budget.tick(get_viewport(),terrain,dt)
	if pressure_before!=frame_budget.pressure:
		lamp_timer = 0.
	update_camera()
	terrain.water.tick(dt,paused)
	terrain.rooms.refresh(terrain,entities,detail_center())
	terrain.rooms.portals.update(camera,tour!=null,terrain.rooms.enclosed,terrain.upper)
	air.advance(self,dt)
	var destination: Variant = selected
	if entering:
		var p := entering.spawn
		destination = Vector3i(floori(p.x),floori(p.z),floori(p.y))
	stream.focus(detail_center(), ceili(size), destination, terrain.rooms)
	if destination!=null:
		terrain.view.pin(Vector3i(destination.x>>4,destination.y>>4,destination.z))
	if stream.corridor.is_finite():
		terrain.view.preload_route(detail_center(),stream.corridor)
	entities.focus_piles(detail_center(),tour!=null,selected,tracked)
	var focus := detail_center()
	terrain.plan(camera,focus)
	stream.coverage(terrain)
	if entering:
		focus = entering.spawn
	var deadline := frame_budget.publication_deadline()
	var slots := frame_budget.slots
	var count := 0
	# Alternate the first slot. Even an expensive single edit cannot
	# permanently starve the other queue. Both share the same frame quota.
	if Engine.get_process_frames()&1 and not entities.queued.is_empty():
		count = entities.publish_pages(focus,deadline,slots)
		if Time.get_ticks_usec()<deadline:
			terrain.publish_pages(deadline,slots-count)
	else:
		var submitted: int = terrain.publish_pages(deadline,slots)
		if Time.get_ticks_usec()<deadline:
			count = entities.publish_pages(focus,deadline,slots-submitted)
	terrain.overview.publish(terrain,deadline+300)
	if entering:
		prepare_landing()
	for page: Vector3i in entities.obstacles_changed:
		terrain.fitted_changed(page)
		var center := Vector3(page.x*8+4,page.z+.5,page.y*8+4)
		if lighting.rays and (center-camera_pivot.position).length_squared()<400:
			lighting.region_changed(AABB(center-Vector3(4,.5,4),Vector3(8,1,8)))
		if tour and not tour.dirty:
			var gap := ((center-tour.position).abs()-Vector3(4,.5,4)).max(Vector3.ZERO)
			if gap.length_squared()<=27.0:
				tour.dirty = true
	entities.obstacles_changed.clear()
	if count:
		lamp_timer = 0.0
		reload_map = true
	if probes.roof and probes.roof.is_inside_tree():
		lamp_timer-=dt
		if lamp_timer<=0 or not terrain.changes.is_empty() or probes.origin.y + 1 != lighting_level():
			update_lamps()
			lamp_timer=.22
		elif probes.below_cut or inspect_room:
			update_interior()
		if probes.remaining == 1:
			lighting.reflection_dirty = true
		probes.step()
	animate_scene(dt)
	entities.move(dt,camera_pivot.position,tour!=null,EYE_HEIGHT)
	if lighting.rays:
		lighting.rays.submit(self)
	if lighting.optics:
		lighting.optics.scatter.publish(camera.global_position,frame_budget)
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
	terrain.surface.close()
