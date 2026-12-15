extends RefCounted

var child := {}
var task := -1
var response: Array = []
var material: ShaderMaterial
var stones = preload("res://scripts/stone_brush.gd").new()


func initialize(brushes) -> bool:
	var worker := "res://.local/bin/voxel.exe" if OS.get_name() == "Windows" else "res://.local/bin/voxel"
	var source := PackedByteArray()
	for key in ["soil", "rock", "ramp"]:
		var guid: String = brushes.meshes[key].resource_name
		var voxel: Dictionary = brushes.voxels[guid]
		if not voxel.density or voxel.size != Vector3i(8, 2 if key == "soil" else 8, 8):
			push_error("Unexpected native brush: " + key)
			return false
		source.append_array(voxel.cells)
	if not stones.initialize(brushes, source):
		return false
	child = OS.execute_with_pipe(ProjectSettings.globalize_path(worker), ["stack"], true)
	if child.is_empty():
		push_error("缺少体素生成器，请运行启动脚本重新编译")
		return false
	material = brushes.shader.duplicate()
	material.set_shader_parameter("continuous", true)
	# Reuse the tree's bark maps without drawing the full prop at each fork.
	var bark: ShaderMaterial = brushes.meshes.broadleaf.surface_get_material(0)
	for channel in ["albedo", "normal", "material"]:
		material.set_shader_parameter("bark_" + channel, bark.get_shader_parameter(channel + "_map"))
		brushes.shader.set_shader_parameter("bark_" + channel, bark.get_shader_parameter(channel + "_map"))
	return child.stdio.store_buffer(source)


func close() -> void:
	if task >= 0:
		WorkerThreadPool.wait_for_task_completion(task)
		task = -1
	if not child.is_empty():
		child.stdio.close()
		child.stderr.close()
		child.clear()


func read_exact(length: int) -> PackedByteArray:
	var result := PackedByteArray()
	while result.size() < length:
		var part: PackedByteArray = child.stdio.get_buffer(length - result.size())
		if part.is_empty():
			push_error("体素生成器未返回完整网格")
			child.stdio.close()
			return PackedByteArray()
		result.append_array(part)
	return result


func dispatch(tiles: PackedInt32Array, relief: PackedByteArray) -> void:
	task = WorkerThreadPool.add_task(generate.bind(tiles,relief))


func collect() -> bool:
	if task < 0 or not WorkerThreadPool.is_task_completed(task):
		return false
	WorkerThreadPool.wait_for_task_completion(task)
	task = -1
	return true


func generate(tiles: PackedInt32Array, relief: PackedByteArray) -> void:
	response = []
	var packet := tiles.to_byte_array()
	packet.resize(packet.size()+4)
	packet.encode_u32(packet.size()-4,relief.size()/1027)
	packet.append_array(relief)
	if child.is_empty() or tiles.size() != 972 or not child.stdio.store_buffer(packet):
		return
	var pages := []
	for quadrant in 4:
		var header := read_exact(8)
		if header.is_empty():
			return
		var vertices := header.decode_u32(0)
		var indices := header.decode_u32(4)
		if not vertices:
			continue
		var payload := read_exact(vertices * 40 + indices * 4)
		if payload.is_empty():
			return
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = payload.slice(0, vertices * 12).to_vector3_array()
		arrays[Mesh.ARRAY_NORMAL] = payload.slice(vertices * 12, vertices * 24).to_vector3_array()
		arrays[Mesh.ARRAY_CUSTOM0] = payload.slice(vertices * 24, vertices * 40).to_float32_array()
		arrays[Mesh.ARRAY_INDEX] = payload.slice(vertices * 40).to_int32_array()
		pages.append(arrays)
	response = pages


func upload(key: Vector3i) -> Node3D:
	if response.is_empty():
		return null
	var group := Node3D.new()
	group.position = Vector3(key.x * 16, key.z, key.y * 16)
	var format := Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	for arrays: Array in response:
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, format)
		mesh.surface_set_material(0, material)
		const Rays = preload("res://scripts/ray_scene.gd")
		Rays.retain(mesh,arrays,Rays.VOXEL)
		var node := MeshInstance3D.new()
		node.mesh = mesh
		group.add_child(node)
	response = []
	return group
