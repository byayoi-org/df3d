extends SceneTree

const Terrain = preload("res://scripts/terrain.gd")
const Stone = preload("res://scripts/stone_brush.gd")
const KEY := Vector3i(6, 7, 132)
const CELL := 13 + 7 * 16 # X109 Y119 Z132
const ENTRY := 324 + 14 + 8 * 18
var viewer = preload("res://scripts/main.gd").new()
var failures := 0


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)


func tile_id(shape: String, material := "STONE") -> int:
	for i in viewer.brushes.tiles.size():
		var info: Array = viewer.brushes.tiles[i]
		if info[0] == shape and info[1] == material:
			return i
	check(false, "Missing " + material + " " + shape)
	return 0


func single_tile(code: int) -> void:
	var cells := PackedInt32Array()
	cells.resize(256)
	cells[CELL] = code
	viewer.terrain.blocks[KEY] = cells
	viewer.terrain.changes[KEY] = true


func edge_counts(indices: PackedInt32Array) -> Dictionary:
	var edges := {}
	for i in range(0, indices.size(), 3):
		for j in 3:
			var u := indices[i + j]
			var v := indices[i + (j + 1) % 3]
			var edge := Vector2i(mini(u, v), maxi(u, v))
			edges[edge] = edges.get(edge, 0) + 1
	return edges


func check_mesh(arrays: Array, form: int) -> void:
	if arrays.is_empty():
		check(false, "Missing stone geometry")
		return
	var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var styles: PackedFloat32Array = arrays[Mesh.ARRAY_CUSTOM0]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var height := 0.0
	var edges := edge_counts(indices)
	for i in points.size():
		var p := points[i]
		check(p.is_finite() and normals[i].is_normalized(), "Invalid stone vertex")
		height = maxf(height, p.y)
		if p.y > .1:
			var style := int(styles[i * 4])
			check((style & 1023) == (Terrain.M.ROCK | (Terrain.M.CAVE << 5)), "Lost stone material")
			check((style >> 10 & 255) == 0x46 and (style & (1 << 18)) != 0, "Lost tint or stone detail")
	if form == Stone.BOULDER:
		check(height > .55 and height < .76, "Wrong boulder height")
	else:
		check(height > .1 and height < .33, "Wrong pebble height")
	for i in range(0, indices.size(), 3):
		var a := indices[i]
		var b := indices[i + 1]
		var c := indices[i + 2]
		var face := (points[c] - points[a]).cross(points[b] - points[a])
		check(face.dot(normals[a] + normals[b] + normals[c]) > 0, "Collapsed or inverted triangle")
	for count in edges.values():
		check(count == 2, "Open or non-manifold stone")
	# The slab and all the stones must form one closed shell.
	check(points.size() - edges.size() + indices.size() / 3 == 2, "Detached stone or internal faces")


func boundary(key: Vector3i) -> Dictionary:
	var terrain = viewer.terrain
	terrain.surface.generate(terrain.snapshot(key).ground)
	var arrays: Array = terrain.surface.response
	var edges := edge_counts(arrays[Mesh.ARRAY_INDEX])
	var result := {}
	for edge: Vector2i in edges:
		if edges[edge] == 1:
			for i in [edge.x, edge.y]:
				var p: Vector3 = arrays[Mesh.ARRAY_VERTEX][i]
				p.x += (key.x - KEY.x) * 16
				result[Vector3i((p * 10000).round())] = arrays[Mesh.ARRAY_NORMAL][i]
	return result


func check_seam() -> void:
	var cells := PackedInt32Array()
	cells.resize(256)
	cells[15 + 7 * 16] = tile_id("BOULDER")
	viewer.terrain.blocks[KEY] = cells
	cells = cells.duplicate()
	cells.fill(0)
	cells[7 * 16] = tile_id("PEBBLES", "MINERAL")
	viewer.terrain.blocks[KEY + Vector3i.RIGHT] = cells
	var left := boundary(KEY)
	var right := boundary(KEY + Vector3i.RIGHT)
	check(left.size() >= 16 and left.size() == right.size(), "Missing shared stone boundary")
	for p in left:
		check(right.has(p) and left[p].distance_to(right[p]) < .0001, "Stone seam position or normal mismatch")


func run() -> void:
	root.add_child(viewer)
	viewer.set_process(false)
	if not viewer.ready_assets:
		quit(1)
		return
	var terrain = viewer.terrain
	terrain.update_visibility(KEY.z, KEY.z)
	var probes = viewer.probes
	var center := Vector3(109.5, 132.35, 119.5)
	for shape in ["BOULDER", "PEBBLES"]:
		var form := Stone.BOULDER if shape == "BOULDER" else Stone.PEBBLES
		single_tile(tile_id(shape) | (4 << 22))
		var job: Dictionary = terrain.snapshot(KEY)
		var entry: int = job.ground[ENTRY]
		check((entry & 15) == form and job.emitters.is_empty(), "Incorrect scene form")
		check(job.batch.buffers.is_empty(), "Permanent prop on top of a stone")
		check(terrain.snapshot(KEY, true).ground == job.ground, "Overlay changed density")
		var section: Node3D = terrain.distant_section(KEY)
		check(section.get_child_count() == 1, "Stone survived outside the proxy")
		var instances := 0
		for node: MultiMeshInstance3D in section.get_node("Proxy").get_children():
			if node.multimesh.mesh == viewer.brushes.meshes.stone:
				instances += node.multimesh.instance_count
		check(instances == Stone.PARTS[form].size(), "Missing stone proxy")
		section.free()
		for turn in 4:
			job.ground[ENTRY] = (entry & ~0x30) | (turn << 4)
			terrain.surface.generate(job.ground)
			check_mesh(terrain.surface.response, form)
		probes.prepare(terrain, viewer.entities, center, KEY.z, true)
		var mask: int = probes.obstruction(Vector3i(center.floor()))
		check((mask & probes.SLAB) != 0 and (mask & probes.CLOSED) == 0, "Stone closed the entire cell")
		check((mask >> 5 & 3) == (entry >> 4 & 3), "Probe rotation disagrees with geometry")
		check(not probes.columns(mask).is_empty(), "Missing partial shadow caster")
		check(probes.clear_line(center - Vector3.RIGHT, center + Vector3.RIGHT) == (form == Stone.PEBBLES), "Incorrect stone shadow")
		var gap := Vector3.RIGHT * .48
		check(probes.clear_line(center - gap, center + gap) == (form == Stone.PEBBLES), "Light through stone within one tile")
		check(probes.clear_line(center + Vector3.UP * .5 - Vector3.RIGHT, center + Vector3.UP * .5 + Vector3.RIGHT), "Occlusion above stone")
	single_tile(tile_id("FLOOR"))
	var floor_section: Node3D = terrain.make_section(KEY)
	check(floor_section.get_child(0).mesh.get_aabb().end.y < .01, "Removed stone still present")
	floor_section.free()
	probes.prepare(terrain, viewer.entities, center, KEY.z, true)
	check(probes.obstruction(Vector3i(center.floor())) == probes.SLAB, "Stale stone occlusion")
	check_seam()
	print("Stone checks failed: ", failures)
	quit(int(failures != 0))
