extends SceneTree

const Terrain = preload("res://scripts/terrain.gd")
const FLOOR := 1
const SHRUB := 2
const OPEN := 3
const PUDDLE := FLOOR | (1 << 16)
const DEEP := FLOOR | (7 << 16)
const MAGMA := 1 << 19
var terrain := Terrain.new()
var failures := 0


func _initialize() -> void:
	terrain.brushes = {"tiles": [["", ""], ["FLOOR", "STONE"], ["SHRUB", "PLANT"], ["EMPTY", "AIR"]]}
	run.call_deferred()


func check(ok: bool, message: String) -> void:
	if not ok:
		push_error(message)
		failures += 1


func put(x: int, y: int, z: int, code: int) -> void:
	var key := Vector3i(x >> 4, y >> 4, z)
	if not terrain.blocks.has(key):
		var cells := PackedInt32Array()
		cells.resize(256)
		terrain.blocks[key] = cells
	terrain.blocks[key][(y & 15) * 16 + (x & 15)] = code


func geometry(key: Vector3i) -> Array:
	var section := Node3D.new()
	terrain.water.add_to(section, key, terrain)
	var arrays: Array = section.get_child(0).mesh.surface_get_arrays(0)
	section.free()
	return arrays


func check_bank() -> void:
	# Three damp floors around a dry shrub next to the grate on Z126.
	put(115, 85, 126, PUDDLE)
	put(116, 85, 126, PUDDLE)
	put(116, 86, 126, PUDDLE)
	put(115, 86, 126, SHRUB)
	var arrays := geometry(Vector3i(7, 5, 126))
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var area := 0.0
	for i in range(0, indices.size(), 3):
		var a := vertices[indices[i]]
		var b := vertices[indices[i+1]]
		var c := vertices[indices[i+2]]
		var projected := (c-a).cross(b-a).y * .5
		check(projected > 0, "Vertical or folded puddle bank")
		check(maxf(maxf(a.z,b.z),c.z) <= 86 or minf(minf(a.x,b.x),c.x) >= 116,
				"Water crossed onto the dry shrub")
		area += projected
	check(is_equal_approx(area, 3.0), "Puddle has overlapping faces or holes")
	for i in vertices.size():
		var h := vertices[i].y - 126
		check(h < .08 and (h > .0 or arrays[Mesh.ARRAY_TEX_UV][i] == Vector2.ZERO),
				"Raised water block or moving bank foot")
		check(arrays[Mesh.ARRAY_TEX_UV2][i] == Vector2.ZERO, "Flow into dry ground")


func check_neighbours() -> void:
	terrain.blocks.clear()
	put(15, 15, 0, PUDDLE)
	put(16, 16, 0, DEEP)
	for key: Vector3i in [Vector3i.ZERO, Vector3i(1, 1, 0)]:
		var arrays := geometry(key)
		for p: Vector3 in arrays[Mesh.ARRAY_VERTEX]:
			if p.y > 0:
				check(p.y < .08 if key == Vector3i.ZERO else is_equal_approx(p.y, .91),
						"Diagonal water columns changed each other's level")
	put(16, 16, 0, PUDDLE)
	put(16, 15, 0, PUDDLE)
	var seam := []
	for key: Vector3i in [Vector3i.ZERO, Vector3i(1, 0, 0), Vector3i(1, 1, 0)]:
		var arrays := geometry(key)
		var found := false
		for i in arrays[Mesh.ARRAY_VERTEX].size():
			var p: Vector3 = arrays[Mesh.ARRAY_VERTEX][i]
			if p.y <= 0 or p.distance_to(Vector3(16, 0, 16)) > .5:
				continue
			var sample := [p, arrays[Mesh.ARRAY_NORMAL][i], arrays[Mesh.ARRAY_TEX_UV][i], arrays[Mesh.ARRAY_TEX_UV2][i]]
			if seam.is_empty():
				seam = sample
			check(seam == sample, "Mismatched bank across section corner")
			found = true
		check(found, "Missing common bank vertex")
	for code in [OPEN | (1 << 16), PUDDLE | MAGMA]:
		terrain.blocks.clear()
		put(2, 2, 0, code)
		for p: Vector3 in geometry(Vector3i.ZERO)[Mesh.ARRAY_VERTEX]:
			check(p.y < 0 or is_equal_approx(p.y, .13), "Sloped bank on magma or open air")


func center_color() -> Color:
	for i in 4:
		await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	return image.get_pixelv(image.get_size()/2)


func check_depth() -> void:
	# Force a second fluid to draw last. Its emission must only be visible
	# when it is closer to the camera than the first surface.
	terrain.blocks.clear()
	put(0, 0, 1, DEEP)
	put(0, 0, 0, DEEP | MAGMA)
	root.add_child(terrain.root)
	terrain.water.lava.render_priority = 1
	terrain.water.add_to(terrain.root, Vector3i(0, 0, 1), terrain)
	terrain.water.add_to(terrain.root, Vector3i.ZERO, terrain)
	var camera := Camera3D.new()
	root.add_child(camera)
	camera.position = Vector3(.5, 4, .5)
	camera.rotation.x = -PI/2
	var behind := await center_color()
	terrain.root.get_child(1).position.y = 2
	var front := await center_color()
	print("Magma behind water ", behind, " in front ", front)
	check(front.r - front.b > .35 and behind.r < front.r - .3, "Far liquid overwrote the near surface")


func run() -> void:
	check_bank()
	check_neighbours()
	if DisplayServer.get_name() != "headless":
		await check_depth()
	terrain.root.free()
	print("Water checks failed: ", failures)
	quit(int(failures > 0))
