extends RefCounted

const FORMATS := {
	131: Image.FORMAT_DXT1, 132: Image.FORMAT_DXT1, 139: Image.FORMAT_RGTC_R,
	141: Image.FORMAT_RGTC_RG, 143: Image.FORMAT_BPTC_RGBFU, 146: Image.FORMAT_BPTC_RGBA
}
const PREFIX := {146:"albedo", 141:"normal", 139:"scalar", 132:"emissive"}
const BASE := {2048:0, 1024:128, 512:256, 256:384, 16:512}
var file: FileAccess
var info: Dictionary
var prop_textures := {}
var mips := preload("res://scripts/resident_mips.gd").new()
var ray_maps := {}
var props := {}
var diffuse := {}
var reflectance := PackedVector4Array()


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
func displacement(shader: ShaderMaterial) -> bool:
	if not info.has("world_materials"):
		return false
	var table: Array = info.world_materials.displacement
	file.seek(int(table[0]))
	var raw := file.get_buffer(int(table[1]))
	var digest := HashingContext.new()
	digest.start(HashingContext.HASH_SHA256)
	digest.update(raw)
	if raw.size() != int(table[1]) or digest.finish().hex_encode() != table[2]:
		return false
	var slots := PackedVector4Array()
	var factors := PackedVector2Array()
	for entry in info.materials:
		for binding in entry.displacement:
			var offset := int(binding[0])
			if not offset:
				slots.append(Vector4.ZERO)
				factors.append(Vector2.ZERO)
				continue
			if offset < 1024 or offset + 20 > raw.size():
				return false
			var width := raw.decode_u32(offset + 12)
			var height := raw.decode_u32(offset + 16)
			if not width or not height or offset + 20 + width * height > raw.size():
				return false
			slots.append(Vector4(offset + 20, width, height, raw.decode_float(offset)))
			factors.append(Vector2(raw.decode_float(offset + 4), raw.decode_float(offset + 8)))
	var rows := ceili(raw.size() / 256.0)
	raw.resize(rows * 256)
	var image := Image.create_from_data(256, rows, false, Image.FORMAT_R8, raw)
	shader.set_shader_parameter("displacement_bytes", ImageTexture.create_from_image(image))
	shader.set_shader_parameter("displacement_slots", slots)
	shader.set_shader_parameter("displacement_factors", factors)
	return true


func diffuse_mip(ref:String) -> Color:
	var tex:Dictionary=info.textures[ref]
	var block:=16 if int(tex.format)==146 else 8
	file.seek(int(tex.offset)+int(tex.size)-block)
	var image:=Image.create_from_data(4,4,false,FORMATS[int(tex.format)],file.get_buffer(block))
	if image.decompress()!=OK:
		return Color(.4,.4,.4)
	return image.get_pixel(0,0)


func terrain(shader: ShaderMaterial) -> bool:
	var groups := {}
	var locations := {}
	var surface := PackedVector4Array()
	var extra := PackedVector4Array()
	for material in info.materials:
		var color:=diffuse_mip(material.channels.albedo).srgb_to_linear()
		var metal:=diffuse_mip(material.channels.metallic).r if material.channels.has("metallic") else 0.0
		diffuse[surface.size()]=Vector3(color.r,color.g,color.b)*(1.0-metal)
		var roughness := diffuse_mip(material.channels.roughness).r
		var finish := roundi(metal*255.)*256+roundi(roughness*255.)
		reflectance.append(Vector4(color.r,color.g,color.b,finish))
		var slots := {}
		for channel in material.channels:
			var ref: String = material.channels[channel]
			if not locations.has(ref):
				var tex: Dictionary = info.textures[ref]
				var width := int(tex.width)
				var key: String = PREFIX[int(tex.format)] + str(width)
				if not groups.has(key):
					groups[key] = []
				locations[ref] = BASE[width] + groups[key].size()
				groups[key].append(ref)
			slots[channel] = locations[ref]
		surface.append(Vector4(slots.albedo, slots.normal, slots.roughness, slots.ao))
		extra.append(Vector4(slots.height,slots.get("metallic",-1),slots.get("reflectance",-1),slots.get("emissive",-1)))
	for key in groups:
		var images: Array[Image] = []
		for ref in groups[key]:
			var image := read_image(ref)
			if not image or image.is_empty():
				return false
			images.append(image)
		var texture := Texture2DArray.new()
		if texture.create_from_images(images) != OK:
			return false
		mips.register(texture,groups[key],info.textures,FORMATS)
		shader.set_shader_parameter(key, texture)
	shader.set_shader_parameter("surface",surface)
	shader.set_shader_parameter("extra",extra)
	return true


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
			mips.register(prop_textures[ref],[ref],info.textures,FORMATS)
		result.set_shader_parameter(channel+"_map",prop_textures[ref])
	result.set_shader_parameter("cutout",(int(data.flags)&2)!=0)
	result.set_shader_parameter("two_sided",(int(data.flags)&4)!=0)
	result.set_shader_parameter("is_leaf",data.name=="door_castle_01_a")
	result.set_shader_parameter("has_height",data.channels.has("height"))
	result.set_shader_parameter("layered",data.channels.has("albedo1"))
	result.set_shader_parameter("foliage",data.channels.has("translucency"))
	result.set_shader_parameter("has_tint",data.channels.has("tint"))
	result.set_shader_parameter("skinned",data.get("skinned", false))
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
	if s.has("skin"):
		file.seek(int(s.skin))
		var bones := file.get_buffer(16*n).to_int32_array()
		var weights := file.get_buffer(4*n)
		if bones.size() != 4*n or weights.size() != 4*n:
			return []
		var normalized := PackedFloat32Array()
		normalized.resize(4*n)
		for index in weights.size():
			if bones[index] < 0 or bones[index] >= info.rig.parents.size():
				return []
			normalized[index] = weights[index] / 255.0
		arrays[Mesh.ARRAY_BONES] = bones
		arrays[Mesh.ARRAY_WEIGHTS] = normalized
	return arrays


# The sapling's cards meet its local Y axis. Rotate each spray and its
# tapered shoot together, with the lowest petioles at the shared joint.
static func leaf_cluster(meshes: Dictionary, mesh: ArrayMesh, index: int, vertices: PackedVector3Array,
		bark: ShaderMaterial, distant := false) -> void:
	var bounds := AABB(vertices[0], Vector3.ZERO)
	for v in vertices:
		bounds = bounds.expand(v)
	var root := Vector3.UP * bounds.position.y
	var shoot := CylinderMesh.new()
	shoot.radial_segments = 4 if distant else 6
	shoot.rings = 0
	shoot.bottom_radius = bounds.size.y * .031
	shoot.top_radius = bounds.size.y * .011
	# The last quarter of the spray is the leaf blade beyond the top bud.
	shoot.height = bounds.size.y * .81
	var stems := SurfaceTool.new()
	var sprays := SurfaceTool.new()
	for i in (1 if distant else 3):
		var yaw := Basis(Vector3.UP, i * TAU / 3.0)
		var tilt := Basis(Vector3.FORWARD, .82 if distant else 1.96 - .72 * i)
		var height := .92 if distant else .71 - .045 * i
		var basis := (yaw * tilt).scaled(Vector3.ONE * (height / bounds.size.y))
		sprays.append_from(mesh, index, Transform3D(basis, -(basis * root)))
		stems.append_from(shoot, 0, Transform3D(basis, basis.y * (shoot.height * .5 - shoot.bottom_radius)))
	var leaves := sprays.commit()
	leaves.surface_set_material(0, mesh.surface_get_material(index))
	var wood := stems.commit()
	wood.surface_set_material(0, bark)
	var prefix := "far_" if distant else ""
	meshes[prefix + "leaves"] = leaves
	meshes[prefix + "leaf_stems"] = wood


# Use the model's authored colour, coverage and MRA channels, including
# the native mip chain. No texture readback from the running renderer.
func ray_material(id: String) -> PackedByteArray:
	if ray_maps.has(id):
		return ray_maps[id]
	var channels: Dictionary = info.surfaces[id].channels
	var data := PackedByteArray()
	data.resize(16)
	for i in 2:
		var key: String = ["albedo","material"][i]
		if not channels.has(key):
			return PackedByteArray()
		var texture: Dictionary = info.textures[channels[key]]
		var width := int(texture.width)
		var height := int(texture.height)
		var block := 8 if int(texture.format) in [131,132,139] else 16
		var offset := int(texture.offset)
		while maxi(width,height)>=128:
			offset += ((width+3)/4)*((height+3)/4)*block
			width = maxi(1,width/2)
			height = maxi(1,height/2)
		file.seek(offset)
		var bytes := file.get_buffer(((width+3)/4)*((height+3)/4)*block)
		var plane := Image.create_from_data(width,height,false,FORMATS[int(texture.format)],bytes)
		if not plane:
			return PackedByteArray()
		if plane.is_compressed() and plane.decompress()!=OK:
			return PackedByteArray()
		plane.convert(Image.FORMAT_RGBA8)
		data.encode_u32(i*8,plane.get_width())
		data.encode_u32(i*8+4,plane.get_height())
		data.append_array(plane.get_data())
	ray_maps[id] = data
	return data


func load_into(data: Dictionary, meshes: Dictionary, shader: ShaderMaterial) -> bool:
	info = data
	file = FileAccess.open("res://.local/assets.bin",FileAccess.READ)
	if not file or file.get_length()!=int(data.bytes):
		return false
	if not terrain(shader) or not displacement(shader):
		return false
	for id in data.surfaces:
		var mat := make_material(data.surfaces[id])
		if not mat:
			return false
		props[id] = mat
	for key in data.props:
		var model: Dictionary = data.props[key]
		var mesh := ArrayMesh.new()
		mesh.resource_name = model.name
		for s in model.surfaces:
			var a := read_surface(s)
			if a.is_empty():
				return false
			round_directions(a)
			var index := mesh.get_surface_count()
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
			if mesh.get_surface_count()!=index+1:
				return false
			mesh.surface_set_material(index,props[s.material])
			var mat: ShaderMaterial = props[s.material]
			if not mat.get_shader_parameter("foliage") and not mat.get_shader_parameter("skinned"):
				const Rays = preload("res://scripts/ray_scene.gd")
				var flags := Rays.LEAF if mat.get_shader_parameter("is_leaf") else 0
				if not mat.get_shader_parameter("main_surface"):
					flags |= Rays.ACCESSORY
				if mat.get_shader_parameter("keep_fittings"):
					flags |= Rays.FITTINGS
				var maps := ray_material(s.material)
				if not maps.is_empty():
					flags |= Rays.TEXTURED
					if mat.get_shader_parameter("cutout"):
						flags |= Rays.CUTOUT
				if not maps.is_empty() or not mat.get_shader_parameter("cutout"):
					Rays.retain(mesh,a,flags,maps)
			# Keep the source sapling intact for standalone instances.
			if key == "sapling" and data.surfaces[s.material].channels.has("translucency"):
				leaf_cluster(meshes, mesh, index, a[Mesh.ARRAY_VERTEX], shader)
				leaf_cluster(meshes, mesh, index, a[Mesh.ARRAY_VERTEX], shader, true)
		meshes[key] = mesh
	file.close()
	ray_maps.clear()
	return meshes.has("leaves")
