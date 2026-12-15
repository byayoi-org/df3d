extends RefCounted

const FORMATS := {
	131: Image.FORMAT_DXT1, 132: Image.FORMAT_DXT1, 139: Image.FORMAT_RGTC_R,
	141: Image.FORMAT_RGTC_RG, 143: Image.FORMAT_BPTC_RGBFU, 146: Image.FORMAT_BPTC_RGBA
}
var file: FileAccess
var info: Dictionary
var prop_textures := {}
var props := {}


static func round_directions(arrays: Array) -> void:
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var half_step := Vector2(0.5, 0.5) / 65535.0
	for index in normals.size():
		var encoded := normals[index].octahedron_encode() + half_step
		normals[index] = Vector3.octahedron_decode(encoded.clamp(Vector2.ZERO, Vector2.ONE))
	arrays[Mesh.ARRAY_NORMAL] = normals
	if arrays[Mesh.ARRAY_TANGENT] == null:
		return
	var tangents: PackedFloat32Array = arrays[Mesh.ARRAY_TANGENT]
	for offset in range(0, tangents.size(), 4):
		var direction := Vector3(tangents[offset], tangents[offset + 1], tangents[offset + 2])
		var bias := Vector2(0.5, tangents[offset + 3]) / 65535.0
		var encoded := direction.octahedron_encode() + bias
		direction = Vector3.octahedron_decode(encoded.clamp(Vector2.ZERO, Vector2.ONE))
		for axis in 3:
			tangents[offset + axis] = direction[axis]
	arrays[Mesh.ARRAY_TANGENT] = tangents


func read_image(ref: String) -> Image:
	var meta: Dictionary = info.textures[ref]
	file.seek(int(meta.offset))
	var raw := file.get_buffer(int(meta.size))
	if raw.size() != int(meta.size):
		return null
	return Image.create_from_data(int(meta.width),int(meta.height),true,FORMATS[int(meta.format)],raw)


# Group equal native mip chains. Never stretch a 1K layer to fit a 2K array.
func make_material(data: Dictionary) -> ShaderMaterial:
	var result := ShaderMaterial.new()
	result.shader = preload("res://shaders/static_prop.gdshader")
	result.resource_name = data.name
	for channel in data.channels:
		var ref: String = data.channels[channel]
		if not prop_textures.has(ref):
			var image := read_image(ref)
			if not image or image.is_empty():
				return null
			prop_textures[ref] = ImageTexture.create_from_image(image)
		result.set_shader_parameter(channel+"_map",prop_textures[ref])
	result.set_shader_parameter("cutout",(int(data.flags)&2)!=0)
	result.set_shader_parameter("two_sided",(int(data.flags)&4)!=0)
	result.set_shader_parameter("has_height",data.channels.has("height"))
	result.set_shader_parameter("layered",data.channels.has("albedo1"))
	result.set_shader_parameter("foliage",data.channels.has("translucency"))
	result.set_shader_parameter("has_tint",data.channels.has("tint"))
	# These are distinct accessory surfaces, e.g. the mattress on a wooden bed.
	result.set_shader_parameter("main_surface", data.name not in [
		"fur_carpet_01_alpha", "fur_carpet_01", "npc_props_mattress_01", "global_rope_01_a",
		"resources_dust_bag_01", "resources_circular_saw_blades_01", "global_logs_01_a", "global_logs_01_c"])
	result.set_shader_parameter("keep_fittings", data.name in [
		"door_castle_01_a", "simplewood_doors_windows_airborn", "simplewood_containers_airborn",
		"castleprops_furniture_01_a", "env_tall_trees_wood_01"])
	return result


func read_surface(s: Dictionary) -> Array:
	var n := int(s.vertices)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	file.seek(int(s.offset))
	arrays[Mesh.ARRAY_VERTEX] = file.get_buffer(12*n).to_vector3_array()
	arrays[Mesh.ARRAY_NORMAL] = file.get_buffer(12*n).to_vector3_array()
	arrays[Mesh.ARRAY_TANGENT] = file.get_buffer(16*n).to_float32_array()
	arrays[Mesh.ARRAY_TEX_UV] = file.get_buffer(8*n).to_vector2_array()
	var colors := PackedColorArray()
	colors.resize(n)
	var rgba := file.get_buffer(4*n)
	if rgba.size()!=4*n:
		return []
	for i in n:
		var p := 4*i
		colors[i] = Color8(rgba[p],rgba[p+1],rgba[p+2],rgba[p+3])
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = file.get_buffer(4*int(s.indices)).to_int32_array()
	if arrays[Mesh.ARRAY_INDEX].size()!=int(s.indices):
		return []
	return arrays
