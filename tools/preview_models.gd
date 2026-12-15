extends SceneTree

# godot --windowed --script tools/preview_models.gd -- animals fox horse
# godot --windowed --script tools/preview_models.gd -- buildings
const OUTPUT := "res://.local/preview/"
const SIZE := Vector2i(400, 300)
const Batch = preload("res://scripts/batch.gd")
const Buildings = preload("res://tests/buildings.gd")
var fixtures := preload("res://scripts/buildings.gd").new()
var animals := preload("res://scripts/animals.gd").new()
var camera := Camera3D.new()
var caption := Label.new()


func _initialize() -> void:
	run.call_deferred()


func stage() -> void:
	root.mode = Window.MODE_WINDOWED
	root.size = SIZE
	root.content_scale_size = SIZE
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color("#333e47")
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("#ddeaff")
	env.ambient_light_energy = .42
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	camera.environment = env
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	root.add_child(camera)
	var sun := DirectionalLight3D.new()
	root.add_child(sun)
	sun.position = Vector3(-3, 7, 4)
	sun.look_at(Vector3.ZERO)
	sun.light_color = Color("#fff2dc")
	sun.light_energy = .72 if RenderingServer.get_current_rendering_method() == "gl_compatibility" else 1.5
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 12
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.shadow_normal_bias = 1.5
	var floor_mesh := PlaneMesh.new()
	floor_mesh.size = Vector2(40, 40)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color("#394856")
	floor_mesh.material = mat
	var ground := MeshInstance3D.new()
	ground.mesh = floor_mesh
	ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(ground)
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	caption.position = Vector2(0, SIZE.y - 35)
	caption.size = Vector2(SIZE.x, 28)
	caption.add_theme_font_size_override("font_size", 18)
	root.add_child(caption)


func frame_model(bounds: AABB, animal: bool) -> void:
	var center := bounds.get_center()
	var direction := Vector3(.9, .32, .55) if animal else Vector3(.48, .65, 1)
	camera.position = center + direction.normalized() * 5.0
	camera.look_at(center)
	var projected := camera.transform.affine_inverse() * bounds
	camera.size = maxf(projected.size.y, projected.size.x * SIZE.y / SIZE.x) * 1.35
	camera.position -= camera.basis.y * camera.size * .045


func preview(key: String, animal: bool) -> Image:
	var node: Node3D
	if animal:
		var mesh := load("res://models/animals/" + key + ".res") as ArrayMesh
		if not mesh:
			return null
		var body := MeshInstance3D.new()
		body.mesh = mesh
		body.material_override = animals.material
		node = body
		frame_model(mesh.get_aabb(), true)
	else:
		var library := {"sizes": {}, "meshes": {}}
		var mesh_key := fixtures.mesh_key(key, library.meshes)
		if fixtures.missing.has(key):
			return null
		var batch := Batch.new(library)
		var stone := int(key in ["statue", "offering_place", "slab", "coffin"])
		batch.put(mesh_key, Vector3.ZERO, Vector3.ONE, stone)
		node = batch.make()
		frame_model(library.meshes[mesh_key].get_aabb(), false)
	root.add_child(node)
	caption.text = key
	for frame in 4:
		await RenderingServer.frame_post_draw
	var shot := root.get_texture().get_image()
	node.free()
	return shot


func run() -> void:
	stage()
	var args := OS.get_cmdline_user_args()
	if args.is_empty() or args[0] not in ["animals", "buildings"] or DisplayServer.get_name() == "headless":
		push_error("Use a graphical renderer and pass -- animals [names...] or -- buildings [names...]")
		quit(1)
		return
	var animal := args[0] == "animals"
	var available := PackedStringArray(Buildings.KINDS)
	if animal:
		available.clear()
		for file in DirAccess.get_files_at("res://models/animals"):
			if file.ends_with(".res"):
				available.append(file.get_basename())
	var names := args.slice(1) if args.size() > 1 else available
	if names.is_empty() or names.size() > available.size():
		push_error("Invalid model count")
		quit(1)
		return
	var columns := mini(4, names.size())
	var rows := ceili(float(names.size()) / columns)
	var sheet := Image.create_empty(columns * SIZE.x, rows * SIZE.y, false, Image.FORMAT_RGB8)
	sheet.fill(Color("#333e47"))
	for i in names.size():
		if names[i] not in available:
			push_error("Unknown model: " + names[i])
			quit(1)
			return
		var shot := await preview(names[i], animal)
		if not shot or shot.is_empty():
			push_error("Could not render " + names[i])
			quit(1)
			return
		shot.convert(Image.FORMAT_RGB8)
		if shot.get_size() != SIZE:
			shot.resize(SIZE.x, SIZE.y, Image.INTERPOLATE_LANCZOS)
		sheet.blit_rect(shot, Rect2i(Vector2i.ZERO, SIZE), Vector2i(i % columns, i / columns) * SIZE)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUTPUT))
	var path := OUTPUT + args[0] + "-" + RenderingServer.get_current_rendering_method() + ".png"
	print("Preview: ", path, " (", names.size(), " models)")
	quit(int(sheet.save_png(path) != OK))
