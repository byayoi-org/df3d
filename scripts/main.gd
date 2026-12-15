extends Node3D

const HUD = preload("res://scripts/hud.gd")
const Tour = preload("res://scripts/tour.gd")
const EYE_HEIGHT := .39
const Lighting = preload("res://scripts/lighting.gd")
const InteriorLight = preload("res://scripts/interior_light.gd")
const CAMERA_FOV := Lighting.FOV
# A span of one tile fills the view vertically at this distance.
const DISTANCE_PER_TILE := .5 / tan(deg_to_rad(CAMERA_FOV * .5))

var stream = preload("res://scripts/stream.gd").new()
var brushes = preload("res://scripts/brushes.gd").new()
var terrain = preload("res://scripts/terrain.gd").new()
var entities = preload("res://scripts/objects.gd").new()
var hud
var camera_pivot := Node3D.new()
var camera := Camera3D.new()
var tour: Tour
var free_view := {}
var tour_notice_until := 0
var offline := "正在连接矮人要塞"
var ready_assets := false
var pid := 0
var region := ""
var paused := false
var dims := Vector3i.ZERO
var game_center := Vector3.ZERO
var yaw := .49
var pitch := .88
var looking := false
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
var lights := Node3D.new()
var lighting := Lighting.new()
var interior: InteriorLight
var probes = preload("res://scripts/probes.gd").new()
var immersion := "--immersive" in OS.get_cmdline_user_args()
var lamp_timer := 0.0
var lamp_limit:=int(Lighting.option("lamp-budget","-1"))
var pool := {}
var disable_view_light := false
var inspect_room := "--view-light" in OS.get_cmdline_user_args()
var multiscale := true
var toon := false
var render_notice := ""
var render_until := 0


func _ready() -> void:
	DisplayServer.window_set_min_size(Vector2i(830, 540))
	add_child(terrain.root)
	add_child(entities.root)
	add_child(lights)
	create_world()
	create_camera()
	var overlay := CanvasLayer.new()
	hud = HUD.new()
	hud.viewer = self
	add_child(overlay)
	overlay.add_child(hud)
	hud.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ready_assets = brushes.load_local()
	if not ready_assets:
		offline = "本地资源缺失或过期，请运行 python tools/prepare.py"
		return
	if not terrain.initialize(brushes):
		ready_assets = false
		offline = "体素生成器启动失败，请重新运行启动脚本"
		return
	var shaders: Array = [brushes.shader,terrain.surface.material]+brushes.assets.props.values()
	shaders.append(terrain.vegetation.material)
	shaders.append(terrain.water.water)
	shaders.append(brushes.resident.trim_material)
	shaders.append(entities.animals.material)
	shaders.append(entities.fixtures.material)
	terrain.materials.bind([brushes.shader, terrain.surface.material, entities.fixtures.material] + brushes.assets.props.values())
	for material in shaders:
		lighting.bind(material)
	probes.initialize(self,shaders)
	interior = InteriorLight.new()
	interior.configure(lighting.high, lighting.shadows)
	add_child(interior)
	terrain.uploaded.connect(section_uploaded)
	entities.brushes = brushes
	entities.terrain = terrain
	var args := OS.get_cmdline_user_args()
	var classic := "--classic" in args
	set_rendering(not classic and "--legacy-materials" not in args,
		not classic and "--no-bevels" not in args, not classic and "--legacy-lighting" not in args,
		not classic and "--single-scale" not in args, classic or "--toon" in args)
	stream.message.connect(packet)
	stream.offline.connect(disconnect_game)


func set_rendering(stone: bool, edges: bool, filtered: bool, scales: bool, cartoon: bool) -> void:
	if stone != terrain.materials.calibrated:
		terrain.materials.set_calibrated(stone)
		brushes.calibrated = stone
		for key in terrain.nodes:
			terrain.invalidate(key)
		if not terrain.pending.is_empty() and terrain.blocks.has(terrain.pending.key):
			terrain.invalidate(terrain.pending.key)
	brushes.bevels.enabled = edges
	brushes.bevels.last = Vector3.INF
	brushes.bevels.update(camera, brushes.shader)
	probes.filtered = filtered
	probes.dirty = true
	multiscale = scales
	for material: ShaderMaterial in [brushes.shader, terrain.surface.material]:
		material.set_shader_parameter("multiscale", scales)
	if cartoon != toon:
		toon = cartoon
		brushes.resident.set_toon(toon)
		lighting.bind(brushes.resident.trim_material)
	lighting.invalidate()
	lighting.reflection_dirty = true
	lamp_timer = 0.0


func toggle_rendering(index: int) -> void:
	var state := [terrain.materials.calibrated, brushes.bevels.enabled, probes.filtered, multiscale, not toon]
	state[index] = not state[index]
	set_rendering(state[0],state[1],state[2],state[3],not state[4])
	var labels := ["石材调色与亮度", "外露边倒角", "连通探针与室内反射", "多尺度表面", "人物场景受光"]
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
		clear_map()
		pid = 0
		dims = Vector3i.ZERO
		hud.queue_redraw()


func clear_map() -> void:
	if tour:
		leave_tour(false)
	tour_notice_until = 0
	terrain.clear()
	pool.clear()
	probes.clear()
	if interior:
		interior.visible = false
	lighting.invalidate()
	entities.clear()
	for light in lights.get_children():
		light.visible=false
		light.queue_free()
	need_home = true
	reload_map = true
	marker.visible = false
	selected = null
	block_updates = 0


func packet(kind: int, d: PackedByteArray) -> void:
	if tour and kind in [84, 68, 88, 79, 66]: # Terrain, unexplored cells or fixtures
		tour.dirty = true
	match kind:
		83:  # S
			disconnect_game(d.get_string_from_utf8())
		72:  # H
			offline = ""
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
			elif follow and game_center != previous_center:
				camera_pivot.position += game_center - previous_center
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
		69:  # E - visible floor engravings
			terrain.engravings.receive(d, dims)
		70:  # F - statue designs precede their object snapshot
			entities.catalog.receive_statues(d)
		87:  # W
			entities.receive_profiles(d,true)
		65:  # A
			entities.receive_looks(d)
		86:  # V
			entities.receive_profiles(d)
		77:  # M - additions precede the first reference to each material
			terrain.materials.receive(d)
		84, 68:  # T (legacy), D (tiles with material IDs)
			terrain.receive(d, kind == 68)
			block_updates += d.size() / (1542 if kind == 68 else 1030)
			reload_map = true
		88:  # X - unexplored cells, including blocks with no exposed terrain
			terrain.unexplored.receive(d, terrain)
			if selected != null and terrain.unexplored.contains(selected.x, selected.y, selected.z):
				selected = null
				marker.visible = false
			reload_map = true
			section_uploaded()
		85:  # U
			entities.receive_units(d)
		79, 66:  # O (legacy), B (objects with material IDs)
			entities.receive_objects(d, kind == 66)
			terrain.update_building_tiles(entities.details, entities.objects)
			if need_home and not follow:
				go_home()
			lamp_timer=0.0
			reload_map = true


func section_uploaded() -> void:
	lamp_timer=0.0
	lighting.region_changed()


func lighting_level() -> int:
	# The cut is an upper bound. A free camera can be many storeys below it.
	return clampi(floori(camera_pivot.position.y), low, level)


func update_interior() -> void:
	var automatic: bool = probes.below_cut and not immersion and not disable_view_light
	if (automatic or inspect_room) and lighting.indirect and lamp_limit != 0:
		interior.track(camera_pivot.position, probes, terrain.upper, inspect_room)
	else:
		interior.visible = false


func update_lamps() -> void:
	var eye := camera_pivot.position
	var light_level := lighting_level()
	var focus := detail_center()
	focus.y=light_level+.45
	probes.prepare(terrain,entities,focus,light_level,immersion)
	update_interior()
	var sources: Array = entities.emitters.duplicate()
	for key:Vector3i in terrain.fires:
		if key.z<=terrain.upper and key.z>=low:
			sources.append_array(terrain.fires[key])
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
		var score := .65*center_d+.35*eye_d+absf(p.y-focus.y)*24
		if not probes.clear_line(focus,p):
			if probes.below_cut and floori(p.y) != light_level:
				continue
			score+=64
		if not probes.clear_line(eye,p):
			score+=32
		ranks[p]=score*(.8 if pool.has(p) else 1.0)
	var budget := 8 if lighting.high else 4
	var direct_limit := budget if immersion or probes.below_cut else 24
	if lamp_limit>=0:
		direct_limit=mini(direct_limit,lamp_limit)
	var order := ranks.keys()
	order.sort_custom(func(a,b):return ranks[a]<ranks[b])
	for p:Vector3 in order:
		if direct_limit==0:
			break
		chosen.append(p)
		if chosen.size()>=direct_limit:
			break
	var generation:int=probes.generation
	probes.illuminate(emitters if lamp_limit!=0 else [])
	if generation!=probes.generation:
		lighting.region_changed()
	if probes.filtered:
		lighting.fort_environment(focus, probes)
	else:
		lighting.local_environment(focus,16)
	for p in pool.keys():
		if p not in chosen:
			pool[p].visible=false
			pool[p].queue_free()
			pool.erase(p)
	for p:Vector3 in chosen:
		if not pool.has(p):
			var lamp := OmniLight3D.new()
			lamp.omni_attenuation=1.15
			lamp.shadow_bias=.025
			lamp.shadow_normal_bias=.14
			lamp.position=p
			lights.add_child(lamp)
			pool[p]=lamp
		var lamp:OmniLight3D=pool[p]
		lamp.light_color = probes.lamp_color
		lamp.omni_range = probes.lamp_range
		lamp.light_energy = probes.lamp_power*multiplicity[p]
		lamp.shadow_enabled=lighting.shadows and budget>0
		lamp.visible=true
		budget-=1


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
			if not cells[i]:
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
	lighting.invalidate()
	lamp_timer=0.0
	level = clampi(n, 0, maxi(0, dims.z - 1))
	low = level if mode == 1 else 0
	# Walking needs the entire building, including its roof. The HUD and
	# local light probes still follow the storey the visitor is on.
	var high := dims.z - 1 if tour else level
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
	free_view = {
		"position": camera_pivot.position, "yaw": yaw, "pitch": pitch,
		"size": size, "target_size": target_size, "offset": frame_offset,
		"mode": mode, "level": level, "follow": follow, "perspective": perspective,
		"immersion": immersion, "inspect_room": inspect_room, "disable_view_light": disable_view_light
	}
	tour = visitor
	if probes.filtered:
		if not immersion:
			probes.set_fill(1.0)
		immersion = true
		disable_view_light = false
	add_child(tour)
	map_level = -1
	need_home = false
	follow = false
	mode = 0
	perspective = true
	camera.fov = Tour.FOV
	size = 1.5
	target_size = size
	frame_offset = Vector3.ZERO
	pitch = clampf(pitch, -.12, .12)
	camera_pivot.position = tour.position + Vector3.UP * EYE_HEIGHT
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
	probes.set_fill(0.0)
	camera.fov = CAMERA_FOV
	update_projection()
	if restore:
		set_level(free_view.level)
		update_camera()
		hud.queue_redraw()
	free_view.clear()


func _physics_process(dt: float) -> void:
	if not tour:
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
		else:
			enter_tour()
		return
	if tour and key not in ["trees", "immersion", "view_light"]:
		return
	need_home = false
	match key:
		"home":
			go_home()
		"follow":
			follow = not follow
			if follow:
				center_on_level(game_center)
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
			probes.set_fill(0.0)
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
		end_look(false)


func _unhandled_input(event: InputEvent) -> void:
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
		if ready_assets and event.keycode >= KEY_F2 and event.keycode <= KEY_F6:
			toggle_rendering(event.keycode-KEY_F2)
		if event.keycode == KEY_F1:
			hud.visible = not hud.visible
		if event.keycode == KEY_ESCAPE:
			if tour:
				leave_tour()
				return
			end_look()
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


func select_at(pos: Vector2) -> void:
	var origin := camera.project_ray_origin(pos)
	var ray := camera.project_ray_normal(pos)
	var nearest := camera.far * camera.far
	selected = null
	# Select the nearest volume even when the ray runs parallel to the floor.
	for block: Vector3i in terrain.blocks:
		if block.z < low or block.z > (terrain.upper if tour else level):
			continue
		var base := Vector3(block.x * 16, block.z - .24, block.y * 16)
		if AABB(base, Vector3(16, 1.24, 16)).intersects_ray(origin, ray) == null:
			continue
		var cells: PackedInt32Array = terrain.blocks[block]
		for i in 256:
			var key := Vector3i(block.x * 16 + (i & 15), block.y * 16 + (i >> 4), block.z)
			var occupied: bool = entities.objects.has(key)
			var id := cells[i] & 65535
			if (not cells[i] and not occupied) or id >= brushes.tiles.size():
				continue
			var tall: bool = occupied or brushes.tiles[id][0] in ["WALL", "RAMP", "FORTIFICATION"]
			var bounds := AABB(Vector3(key.x, key.z - .24, key.y), Vector3(1, 1.24 if tall else .24, 1))
			var hit = bounds.intersects_ray(origin, ray)
			if hit != null and origin.distance_squared_to(hit) < nearest:
				nearest = origin.distance_squared_to(hit)
				selected = key
	if selected != null and terrain.unexplored.occludes(origin, origin + ray * sqrt(nearest)):
		selected = null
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
	stream.poll()
	terrain.engravings.refresh(terrain, entities.catalog, dims)
	if pid == 0:
		hud.queue_redraw()
		return
	if Time.get_ticks_msec() - last_tick > 10000:
		disconnect_game("采集超时，等待游戏进程")
		stream.close()
		return
	if not tour:
		move_with_keys(dt)
		var turn := float(Input.is_key_pressed(KEY_E)) - float(Input.is_key_pressed(KEY_Q))
		if turn:
			target_size = size
			yaw += dt * 1.5 * turn
		if size != target_size:
			var span := lerpf(size, target_size, 1.0 - exp(-13 * dt))
			apply_zoom(target_size if is_equal_approx(span, target_size) else span)
	update_camera()
	terrain.water.tick(dt)
	terrain.rebuild_view(camera, detail_center())
	if probes.roof and probes.roof.is_inside_tree():
		if probes.transition_fill > 0.0:
			probes.set_fill(move_toward(probes.transition_fill,0.0,dt*2.2))
		lamp_timer-=dt
		if lamp_timer<=0 or not terrain.changes.is_empty() or probes.origin.y + 1 != lighting_level():
			update_lamps()
			lamp_timer=.22
		elif probes.below_cut or inspect_room:
			update_interior()
		if probes.remaining == 1:
			lighting.reflection_dirty = true
		probes.step()
	entities.move(dt, tour.position if tour else Vector3.INF)
	elapsed += dt
	if elapsed > .08:
		if reload_map and (map_level != level or Time.get_ticks_msec() - last_map_build >= 650):
			hud.update_map()
			last_map_build = Time.get_ticks_msec()
			map_level = level
			reload_map = false
		hud.queue_redraw()
		elapsed = 0


func _exit_tree() -> void:
	end_look(false)
	stream.close()
	terrain.surface.close()
