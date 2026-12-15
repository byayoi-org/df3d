extends RefCounted

const Joinery = preload("res://scripts/buildings/joinery.gd")
const MANIFEST := "res://.local/fortress.json"

# Local library order, then furniture finishes.
enum Mat {
	ROCK,
	DIRT,
	GRASS,
	DRY,
	LEAF,
	MOSS,
	ICE,
	SNOW,
	CLAY,
	CAVE,
	SAND,
	CASTLE,
	MASONRY,
	WOOD,
	PLANK,
	BARK,
	MARBLE,
	IRON,
	BRONZE,
	RED,
	PAVING,
	BRICK,
	HARDWOOD,
	DRESSED = 25
}
var bevels = preload("res://scripts/bevels.gd").new()
var meshes := {}
var voxels := {}
var sizes := {}
var tiles: Array
var shader := ShaderMaterial.new()
var glass := ShaderMaterial.new()
var assets := preload("res://scripts/resident_mips.gd").new()
var resident = preload("res://scripts/resident.gd").new()


func read_manifest() -> Dictionary:
	if not FileAccess.file_exists(MANIFEST) or not FileAccess.file_exists(assets.PATH):
		return {}
	var data = JSON.parse_string(FileAccess.get_file_as_string(MANIFEST))
	if not data is Dictionary or not data.has_all(["bytes", "recipes", "tiles", "fields", "brushes"]):
		return {}
	if not data.tiles is Array or data.tiles.is_empty() or not data.recipes is Array or data.recipes.size() != assets.LAYERS:
		return {}
	var file := FileAccess.open(assets.PATH, FileAccess.READ)
	if not file or file.get_length() != data.bytes:
		return {}
	return data


func load_local(fixtures, data: Dictionary) -> bool:
	shader.shader = preload("res://shaders/voxel.gdshader")
	if not load_brushes(data.brushes) or not assets.initialize(data,shader,fixtures.material):
		return false
	tiles = data.tiles
	for key in Joinery.GOODS+["bed_carved","chair_carved","table_carved"]:
		var model := Joinery.new()
		model.draw(key)
		meshes[key] = model.finish(key,fixtures.material)
	glass.shader = preload("res://shaders/window.gdshader")
	var pane := QuadMesh.new()
	pane.size = Vector2(.992,.992)
	pane.material = glass
	pane.set_meta(&"ray_geometry",[{"key":"glass","vertices":PackedVector3Array([Vector3(-.496,-.496,0),Vector3(.496,-.496,0),
		Vector3(.496,.496,0),Vector3(-.496,.496,0)]),"indices":PackedInt32Array([0,1,2,0,2,3]),"flags":0}])
	meshes["glazing"] = pane
	resident.initialize()
	return true


func load_brushes(records: Dictionary) -> bool:
	var file := FileAccess.open(assets.PATH,FileAccess.READ)
	if not file:
		return false
	for key in records:
		var record: Dictionary = records[key]
		var size := Vector3i(record.size[0],record.size[1],record.size[2])
		var count := size.x*size.y*size.z
		var vertices := int(record.vertices)
		var indices := int(record.indices)
		file.seek(int(record.offset))
		var cells := file.get_buffer(count)
		if cells.size()!=count:
			return false
		if record.density:
			voxels[key] = {"size":size,"density":true,"cells":cells}
		if not vertices:
			continue
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = file.get_buffer(12*vertices).to_vector3_array()
		arrays[Mesh.ARRAY_NORMAL] = file.get_buffer(12*vertices).to_vector3_array()
		arrays[Mesh.ARRAY_TEX_UV] = file.get_buffer(8*vertices).to_vector2_array()
		arrays[Mesh.ARRAY_INDEX] = file.get_buffer(4*indices).to_int32_array()
		if arrays[Mesh.ARRAY_INDEX].size()!=indices:
			return false
		preload("res://scripts/assets.gd").round_directions(arrays)
		var mesh := ArrayMesh.new()
		mesh.resource_name = key
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays)
		mesh.surface_set_material(0,shader)
		preload("res://scripts/ray_scene.gd").retain(mesh,arrays)
		meshes[key] = mesh
		sizes[key] = Vector3(size)
	return true
