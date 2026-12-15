extends SceneTree

const Viewer = preload("res://scripts/main.gd")
const OUTPUT := "res://.local/preview/"
var viewer := Viewer.new()


func _initialize() -> void:
	run.call_deferred()


func tile_id(shape: String, material: String) -> int:
	for index in viewer.brushes.tiles.size():
		var info: Array = viewer.brushes.tiles[index]
		if info[0] == shape and info[1] == material and info[2] in ["", "NORMAL"]:
			return index
	push_error("Missing tile: " + shape + " " + material)
	return 0


func meadow() -> void:
	var grass := tile_id("FLOOR", "GRASS_LIGHT")
	var tree := tile_id("WALL", "TREE")
	var shrub := tile_id("SHRUB", "PLANT")
	for row in range(-5, 26):
		for col in range(-18, 19):
			var sample := absi(hash(Vector2i(col, row)))
			var code := grass
			if row >= 3 and sample % 13 == 0:
				code = tree
			elif row >= 1 and sample % 8 == 0:
				code = shrub
			var key := Vector3i(col >> 4, row >> 4, 0)
			if not viewer.terrain.blocks.has(key):
				var cells := PackedInt32Array()
				cells.resize(256)
				viewer.terrain.blocks[key] = cells
			viewer.terrain.blocks[key][(row & 15) * 16 + (col & 15)] = code
	for key: Vector3i in viewer.terrain.blocks:
		viewer.terrain.root.add_child(viewer.terrain.make_section(key))
	var actor := viewer.entities.make_figure(true, 4633, "DWARF")
	viewer.add_child(actor)
	actor.position = Vector3(.5, 0, .5)
	viewer.pid = 1
	viewer.yaw = PI
	viewer.pitch = -.04
	viewer.frame_point(Vector3(.5, .79, .5), 2.08)


func nearest_surface() -> Vector3:
	var closest := Vector3.INF
	var distance := INF
	for key: Vector3i in viewer.terrain.blocks:
		if key.z > viewer.game_center.y:
			continue
		var cells: PackedInt32Array = viewer.terrain.blocks[key]
		for index in cells.size():
			var id := cells[index] & 65535
			if not id or id >= viewer.brushes.tiles.size():
				continue
			var info: Array = viewer.brushes.tiles[id]
			if info[0] not in ["RAMP", "FLOOR"] or info[1] in ["TREE", "CONSTRUCTION"]:
				continue
			var point := Vector3(key.x * 16 + (index & 15) + .5, key.z, key.y * 16 + (index >> 4) + .5)
			var metric := point.distance_squared_to(viewer.game_center)
			if metric < distance:
				closest = point
				distance = metric
	return closest


func live(terrain_only: bool) -> bool:
	var timeout := Time.get_ticks_msec() + 15000
	while true:
		viewer.stream.poll()
		if terrain_only:
			if viewer.block_updates and not viewer.entities.actors.is_empty() and not viewer.need_home:
				break
		elif not viewer.entities.actors.is_empty() and not viewer.entities.objects.is_empty() and viewer.terrain.get_cell(103, 82, 140):
			break
		if Time.get_ticks_msec() > timeout:
			push_error("The reference fortress is not available: " + viewer.offline)
			return false
		await process_frame
	viewer.stream.close()
	if terrain_only:
		var point := nearest_surface()
		if not point.is_finite():
			push_error("No natural surface in the received blocks")
			return false
		viewer.set_level(int(viewer.game_center.y))
		viewer.frame_point(point, 12.0)
		print("Terrain center: ", point, " blocks: ", viewer.block_updates)
	else:
		viewer.set_level(140)
		viewer.yaw = .27
		viewer.pitch = .19
		viewer.frame_point(Vector3(103.5, 140 + viewer.EYE_HEIGHT, 82.5), 2.0)
		print("Live tile: ", viewer.entities.objects.get(Vector3i(103, 82, 140)), " actor: ", viewer.entities.actors.get(4633, {}).get("target"))
	viewer.update_camera()
	while true:
		viewer.terrain.rebuild_view(viewer.camera, viewer.detail_center())
		if viewer.terrain.view.coverage.is_empty() and viewer.terrain.view.detail.is_empty() and viewer.terrain.surface.task < 0:
			break
		await process_frame
	return true


func run() -> void:
	root.add_child(viewer)
	viewer.set_process(false)
	viewer.hud.visible = false
	if not viewer.ready_assets or DisplayServer.get_name() == "headless":
		push_error("A graphical renderer and local assets are required")
		quit(1)
		return
	var from_game := "--live" in OS.get_cmdline_user_args()
	var terrain_only := "--terrain" in OS.get_cmdline_user_args()
	if from_game:
		if not await live(terrain_only):
			quit(1)
			return
	else:
		meadow()
	if terrain_only:
		viewer.entities.root.visible = false
	viewer.update_camera()
	for frame in 4:
		await RenderingServer.frame_post_draw
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUTPUT))
	var path := OUTPUT + ("farm-live.png" if from_game else "meadow-test.png")
	if terrain_only and from_game:
		path = OUTPUT + "live-terrain.png"
	var capture := root.get_texture().get_image()
	print("Preview: ", path, " ", capture.get_size())
	quit(int(capture.save_png(path) != OK))
