extends RefCounted

const Compiler = preload("res://scripts/scene_compiler.gd")
const Rays = preload("res://scripts/ray_scene.gd")
var material: ShaderMaterial
var stones = preload("res://scripts/stone_brush.gd").new()
var serial := 0
var ready := false


func initialize(brushes) -> bool:
	var source := PackedByteArray()
	for key in ["soil","rock","ramp"]:
		var voxel: Dictionary = brushes.voxels[key]
		if not voxel.density or voxel.size != Vector3i(8,2 if key=="soil" else 8,8):
			return false
		source.append_array(voxel.cells)
	if not stones.initialize(brushes,source) or not Compiler.configure(brushes.tiles,source):
		return false
	material = brushes.shader.duplicate()
	material.set_shader_parameter("continuous",true)
	ready = true
	return true


func close() -> void:
	if ready:
		Compiler.submit(&"close")
	ready = false


func dispatch(key: Vector3i, low: int, high: int, mask: int, levels: int, organic: PackedInt32Array, relief: PackedByteArray) -> int:
	serial += 1
	var packet := PackedInt32Array([key.x,key.y,key.z,serial,low,high,mask,levels,organic.size()/2]).to_byte_array()
	packet.append_array(organic.to_byte_array())
	packet.append_array(relief)
	# A rejected request never enters the native queue and cannot be collected.
	if not Compiler.submit(&"generate",packet).is_empty():
		push_error("体素网格请求未入队 %s" % key)
		return 0
	return serial


func cancel(ticket: int) -> void:
	Compiler.submit(&"cancel",PackedInt32Array([ticket]).to_byte_array())


func collect() -> PackedByteArray:
	return Compiler.submit(&"collect")


func upload(payload: PackedByteArray, offset: int, group: Node3D) -> int:
	var count := payload.decode_u32(offset)
	var indices := payload.decode_u32(offset+4)
	offset += 8
	if not count:
		return offset
	var end := offset+count*48+indices*4
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = payload.slice(offset,offset+count*12).to_vector3_array()
	arrays[Mesh.ARRAY_NORMAL] = payload.slice(offset+count*12,offset+count*24).to_vector3_array()
	arrays[Mesh.ARRAY_CUSTOM0] = payload.slice(offset+count*24,offset+count*40).to_float32_array()
	arrays[Mesh.ARRAY_CUSTOM1] = payload.slice(offset+count*40,offset+count*48).to_float32_array()
	arrays[Mesh.ARRAY_INDEX] = payload.slice(offset+count*48,end).to_int32_array()
	var format := (Mesh.ARRAY_CUSTOM_RGBA_FLOAT<<Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | (Mesh.ARRAY_CUSTOM_RG_FLOAT<<Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays,[],{},format)
	mesh.surface_set_material(0,material)
	Rays.retain(mesh,arrays,Rays.VOXEL)
	var node := MeshInstance3D.new()
	node.mesh = mesh
	var surfaces: Array = group.get_meta(&"ray_surfaces",[])
	surfaces.append(mesh)
	group.set_meta(&"ray_surfaces",surfaces)
	group.add_child(node)
	return end
