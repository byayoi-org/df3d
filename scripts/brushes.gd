extends RefCounted

const Assets = preload("res://scripts/assets.gd")

# Each material number is the layer in tools/prepare.py MATERIALS.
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
	HARDWOOD
}
var bevels = preload("res://scripts/bevels.gd").new()
var meshes := {}
var voxels := {}
var sizes := {}
var tiles: Array
var shader := ShaderMaterial.new()
var glass := ShaderMaterial.new()
var assets := Assets.new()
var resident = preload("res://scripts/resident.gd").new()


func load_local() -> bool:
	var path := "res://.local/library.json"
	if not FileAccess.file_exists(path):
		return false
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not data is Dictionary or not data.has_all(["bytes", "models", "brushes", "tiles", "rig"]):
		push_error("请运行 python tools/prepare.py 重建体素缓存")
		return false
	shader.shader = preload("res://shaders/voxel.gdshader")
	var file := FileAccess.open("res://.local/assets.bin", FileAccess.READ)
	if not file or file.get_length() != int(data.bytes) or not load_voxels(data, file):
		return false
	file.close()
	# Place the glazing at the mid-plane of the existing voxel frame.
	# Its opaque parts clip the pane in the scene depth buffer.
	glass.shader = preload("res://shaders/window.gdshader")
	var pane := QuadMesh.new()
	pane.size = Vector2(.992,.992)
	pane.material = glass
	meshes["glazing"] = pane
	tiles = data.tiles
	return assets.load_into(data, meshes, shader) and resident.initialize(data.rig, meshes)


func load_voxels(data: Dictionary, file: FileAccess) -> bool:
	if data.get("models", {}).is_empty() or data.get("brushes", {}).is_empty():
		return false
	for guid in data.models:
		var model: Dictionary = data.models[guid]
		var size := Vector3i(model.size[0], model.size[1], model.size[2])
		var count := size.x * size.y * size.z
		var vertices := int(model.vertices)
		var indices := int(model.indices)
		var offset := int(model.offset)
		var length := count + 32 * vertices + 4 * indices
		if size[size.min_axis_index()] <= 0 or vertices <= 0 or indices <= 0 or indices % 3 != 0:
			return false
		if offset < 0 or offset + length > file.get_length():
			return false
		file.seek(offset)
		var raw := file.get_buffer(length)
		var digest := HashingContext.new()
		digest.start(HashingContext.HASH_SHA256)
		digest.update(raw)
		if raw.size() != length or digest.finish().hex_encode() != model.sha256:
			push_error("体素数据损坏：" + guid)
			return false
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		var normal_start := count + 12 * vertices
		var uv_start := count + 24 * vertices
		var index_start := count + 32 * vertices
		arrays[Mesh.ARRAY_VERTEX] = raw.slice(count, normal_start).to_vector3_array()
		arrays[Mesh.ARRAY_NORMAL] = raw.slice(normal_start, uv_start).to_vector3_array()
		arrays[Mesh.ARRAY_TEX_UV] = raw.slice(uv_start, index_start).to_vector2_array()
		arrays[Mesh.ARRAY_INDEX] = raw.slice(index_start).to_int32_array()
		Assets.round_directions(arrays)
		var mesh := ArrayMesh.new()
		mesh.resource_name = guid
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		if mesh.get_surface_count() != 1:
			return false
		mesh.surface_set_material(0, shader)
		preload("res://scripts/ray_scene.gd").retain(mesh,arrays)
		voxels[guid] = {"cells": raw.slice(0, count), "size": size, "density": model.density,
			"blueprints": model.blueprints}
		meshes[guid] = mesh
		sizes[guid] = Vector3(size)
	for key in data.brushes:
		var guid: String = data.brushes[key]
		if not voxels.has(guid):
			return false
		meshes[key] = meshes[guid]
		sizes[key] = sizes[guid]
	return true
