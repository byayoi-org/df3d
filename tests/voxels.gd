extends SceneTree

const Brushes = preload("res://scripts/brushes.gd")
const Batch = preload("res://scripts/batch.gd")
var faults := 0
var samples := 0
var triangles := 0
var densities := 0


func check(ok: bool, message: String) -> void:
	if not ok:
		push_error(message)
		faults += 1


func inspect_model(mesh: ArrayMesh, voxel: Dictionary, meta: Dictionary, file: FileAccess) -> void:
	var name := mesh.resource_name
	var cells: PackedByteArray = voxel.cells
	var size: Vector3i = voxel.size
	var digest := HashingContext.new()
	digest.start(HashingContext.HASH_SHA256)
	digest.update(cells)
	check(digest.finish().hex_encode() == meta.cells_sha256, name + " raw voxel bytes")
	check(cells.size() == size.x * size.y * size.z, name + " grid size")
	var arrays := mesh.surface_get_arrays(0)
	var positions: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var attributes: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var count := int(meta.vertices)
	file.seek(int(meta.offset) + cells.size())
	check(positions == file.get_buffer(12 * count).to_vector3_array(), name + " coordinates")
	var raw_normals := file.get_buffer(12 * count).to_vector3_array()
	for index in count:
		check(normals[index].distance_to(raw_normals[index]) < .0001, name + " normal packing")
	check(attributes == file.get_buffer(8 * count).to_vector2_array(), name + " material or height")
	check(indices == file.get_buffer(4 * int(meta.indices)).to_int32_array(), name + " triangles")
	var volume := 0.0
	var palette := {}
	for offset in range(0, indices.size(), 3):
		var first := indices[offset]
		var second := indices[offset + 1]
		var third := indices[offset + 2]
		var origin := positions[first]
		var outward := (positions[third] - origin).cross(positions[second] - origin)
		var normal := normals[first] + normals[second] + normals[third]
		check(outward.dot(normal) > 0, name + " winding or degenerate triangle")
		volume += outward.dot(origin) / 6.0
		var code := int(attributes[first].x)
		palette[code] = true
		check(attributes[second].x == code and attributes[third].x == code, name + " material boundary")
	var expected := 0
	for value in cells:
		expected += value if voxel.density else int(palette.has(value))
	if voxel.density:
		densities += 1
		check(volume > 0 and is_finite(volume), name + " invalid signed surface volume")
		check(indices.size() % 6 == 0, name + " incomplete crossing quad")
	else:
		check(roundi(volume) == expected, name + " occupancy changed")
	samples += cells.size()
	triangles += indices.size() / 3


func _initialize() -> void:
	var brushes := Brushes.new()
	if not brushes.load_local():
		push_error("Cannot load the local voxel library")
		quit(1)
		return
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://.local/library.json"))
	var file := FileAccess.open("res://.local/assets.bin", FileAccess.READ)
	check(brushes.voxels.size() == data.models.size(), "Model was omitted")
	for guid in data.models:
		inspect_model(brushes.meshes[guid], brushes.voxels[guid], data.models[guid], file)
	file.close()
	for key in data.brushes:
		check(brushes.meshes[key] == brushes.meshes[data.brushes[key]], key + " alias")
	var stairs: ArrayMesh = brushes.meshes.steps
	var attributes: PackedVector2Array = stairs.surface_get_arrays(0)[Mesh.ARRAY_TEX_UV]
	for attribute in attributes:
		check(attribute.x == 8, "Stair blueprint includes empty filler")
	var batch := Batch.new(brushes)
	batch.put("wall", Vector3.ZERO, Vector3(1, 1.23, 1), Brushes.Mat.CASTLE)
	var buffer: PackedFloat32Array = batch.buffers.wall
	var scale := Vector3(buffer[0], buffer[5], buffer[10])
	var wall: ArrayMesh = brushes.meshes.wall
	check(wall.get_aabb().size == Vector3(8, 8, 1), "Original wall aspect ratio")
	check((wall.get_aabb().size * scale).is_equal_approx(Vector3(1, 1.23, 1)), "DF wall footprint")
	print("Voxels: ", brushes.voxels.size(), " models, ", densities, " density grids, ", samples,
		" samples, ", triangles, " triangles",
		". Failed checks: ", faults)
	quit(int(faults != 0))
