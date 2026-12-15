extends SceneTree

const Terrain = preload("res://scripts/terrain.gd")
const Plants = preload("res://scripts/vegetation.gd")
const Batch = preload("res://scripts/batch.gd")
const TILES := [
	["", "", ""],
	["SHRUB", "PLANT", "NORMAL"], ["SAPLING", "PLANT", "NORMAL"],
	["SHRUB", "PLANT", "DEAD"], ["SAPLING", "PLANT", "DEAD"],
	["FLOOR", "GRASS_LIGHT", ""], ["FLOOR", "GRASS_DARK", ""],
	["FLOOR", "GRASS_DRY", ""], ["FLOOR", "GRASS_DEAD", ""],
	["FLOOR", "SOIL", ""], ["FLOOR", "DRIFTWOOD", ""],
]
var terrain := Terrain.new()
var faults := 0


func check(ok: bool, message: String) -> void:
	if not ok:
		push_error(message)
		faults += 1


func instances(code: int, x := 0, distant := false) -> Dictionary:
	var batch := Batch.new(terrain.brushes)
	var style := terrain.tile(batch, x, 0, 0, code, distant)
	check((style & 15) == 1 and style == terrain.tile(null, x, 0, 0, code), "Missing ground slab")
	return batch.buffers


func check_mesh(key: String, mesh: ArrayMesh) -> void:
	var a := mesh.surface_get_arrays(0)
	var points: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
	var paint: PackedByteArray = a[Mesh.ARRAY_CUSTOM0]
	var box := mesh.get_aabb()
	check(mesh.get_surface_count() == 1 and mesh.surface_get_material(0) == terrain.vegetation.material,
			key + " must share the instanced material")
	check(points.size() > 100 and paint.size() == points.size()*4, key + " missing plant geometry or colour")
	check(box.position.y < 0 and box.end.y > .05 and box.end.y < 1, key + " detached or too tall")
	for i in points.size():
		if not (points[i].is_finite() and normals[i].is_normalized() and a[Mesh.ARRAY_TEX_UV][i].is_finite()):
			check(false, key + " invalid vertex " + str(i))
			return


func check_plants() -> void:
	var kinds := [Plants.SHRUBS, Plants.SAPLINGS, Plants.DRY_SHRUBS, Plants.DRY_SAPLINGS]
	for i in kinds.size():
		var variants := {}
		for x in 48:
			var close := instances(i+1, x)
			var far := instances(i+1, x, true)
			check(far.size() == 1, "Expected one woody plant")
			for key in far:
				check(key in kinds[i] and close.get(key) == far[key], "Wrong life stage or LOD transform " + key)
				var instance: PackedFloat32Array = far[key]
				check(instance.size() == 16 and absf(instance[3] - x - .5) < .15, "Displaced plant")
				variants[key] = true
		check(variants.size() == kinds[i].size(), "Unreachable plant variant")
	for code in range(5, 9):
		var grass := instances(code)
		check(grass == instances(code) and grass != instances(code, 1), "Unstable or repeated patch")
		var total := 0
		for key in grass:
			check(key in Plants.GRASSES or (code < 7 and key in Plants.HERBS), "Invalid ground cover " + key)
			var data: PackedFloat32Array = grass[key]
			for j in range(0, data.size(), 16):
				check((data[j+12] > 0) == (code >= 7), "Grass drying state lost")
				check(Vector2(data[j+3]-.5,data[j+11]-.5).length() < .46, "Root outside tile")
				total += 1
		check(total >= 2 and total <= 8, "Unexpected grass density")
		check(instances(code | (3 << 16)).is_empty() and instances(code, 0, true).is_empty(), "Wet or distant grass")
	check(instances(9).is_empty() and instances(10).is_empty(), "Grass on soil or driftwood")


func check_occupancy() -> void:
	var cells := PackedInt32Array()
	cells.resize(256)
	cells[0] = 5
	var key := Vector3i.ZERO
	var above := Vector3i(0, 0, 1)
	terrain.blocks[key] = cells
	var original := terrain.snapshot(key)
	terrain.blocks[above] = cells
	check(terrain.snapshot(key).batch.buffers.is_empty(), "Grass underneath a slab")
	terrain.blocks.erase(above)
	terrain.pending = original
	terrain.update_building_tiles({key: [1, 1, 0]})
	var version := terrain.revision
	check(version > 0 and terrain.snapshot(key).batch.buffers.is_empty(), "Stale plants under building")
	terrain.update_building_tiles({key: [1, 1, 16]})
	check(terrain.revision == version, "Door state rebuilt ground cover")
	terrain.update_building_tiles({})
	check(terrain.revision > version and terrain.snapshot(key).batch.buffers == original.batch.buffers,
			"Removed building failed to restore cover")


func _initialize() -> void:
	terrain.brushes = {"tiles": TILES, "meshes": {}, "sizes": {}}
	terrain.vegetation.initialize(terrain.brushes.meshes)
	for key in terrain.brushes.meshes:
		check_mesh(key, terrain.brushes.meshes[key])
	check_plants()
	check_occupancy()
	terrain.root.free()
	print("Vegetation checks failed: ", faults)
	quit(int(faults > 0))
