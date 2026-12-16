extends RefCounted

const Compiler = preload("res://scripts/scene_compiler.gd")
const Rays = preload("res://scripts/ray_scene.gd")
var material: ShaderMaterial
var stones = preload("res://scripts/stone_brush.gd").new()
var serial := 0
var workers := 0


func configure(brushes) -> bool:
	var source := PackedByteArray()
	for key in ["soil","rock","ramp"]:
		var voxel: Dictionary = brushes.voxels[key]
		if not voxel.density or voxel.size != Vector3i(8,2 if key=="soil" else 8,8):
			return false
		source.append_array(voxel.cells)
	if not stones.initialize(brushes,source):
		return false
	source.append_array(brushes.assets.elevation)
	for image: Image in brushes.opening:
		source.append_array(image.get_data().slice(0,65536))
	workers = Compiler.configure(brushes.tiles,source)
	return workers>0


func initialize(brushes) -> bool:
	material = brushes.shader.duplicate()
	material.set_shader_parameter("continuous",true)
	brushes.assets.terrain_materials.append(material)
	return true


func close() -> void:
	if workers:
		Compiler.submit(&"close")
	workers = 0


func dispatch(key: Vector3i, low: int, high: int, mask: int, levels: int, organic: PackedInt32Array, relief: PackedByteArray) -> int:
	serial += 1
	var packet := PackedInt32Array([key.x,key.y,key.z,serial,low,high,mask,levels,organic.size()>>1]).to_byte_array()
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


# A job owns its output until the main thread joins it. No worker reads the
# live scene, brush resources or dictionaries that are being edited.
class Page:
	const Ground = preload("res://scripts/ground_atlas.gd")
	const Vegetation = preload("res://scripts/vegetation.gd")
	const SIDES := [Vector2i.DOWN,Vector2i.RIGHT,Vector2i.UP,Vector2i.LEFT]
	var key: Vector3i
	var mask: int
	var bytes: int
	var extra := 0
	var task := -1
	var prepared := false
	var entries: PackedInt32Array
	var errors := [0.,0.,0.,0.]
	var occluders := [null,null,null,null]
	var upload_bytes := [0,0,0,0]
	var layer_masks := [0,0,0,0]
	var chunks := [[],[],[],[]]
	var patches := [null,null,null,null]
	var cover := [{},{},{},{}]
	var shell := []
	var overlay: Node3D
	# Completed quadrants stay detached until the whole dirty mask is ready.
	var staged := {}
	var rewet := {}

	func _init(owner: Vector3i, packet: PackedByteArray) -> void:
		key = owner
		mask = packet.decode_u32(16)
		bytes = packet.size()

	func discard() -> void:
		if overlay:
			overlay.free()
		for change: Array in staged.values():
			if change[0]:
				change[0].free()
			change[1].free()
		staged.clear()

	func prepare(packet: PackedByteArray, cells: PackedInt32Array, tiles: Array, occupied: Dictionary, bounds: AABB, profiles: Dictionary) -> void:
		var offset := 20+256*4
		if mask<=0 or mask>15 or offset+4>bytes:
			return
		entries = packet.slice(20,offset).to_int32_array()
		var sites := packet.decode_u32(offset)
		offset += 4
		if sites>256 or offset+sites*4>bytes:
			return
		for j in sites:
			var i := packet[offset]
			var edges := packet[offset+1]
			var habitat := packet[offset+2]
			offset += 4
			if (edges>>4)>SIDES.size():
				return
			if occupied.has(i):
				continue
			var code := cells[i]
			var info: Array = tiles[code&65535]
			var kind: String = info[1]
			if info[0] in ["SAPLING","SHRUB"]:
				if info[2].contains("DEAD"):
					kind = "GRASS_DRY"
			elif info[0] not in ["FLOOR","RAMP"] or code&(1<<21):
				continue
			var at := Vector3i(key.x*16+(i&15),key.y*16+(i>>4),key.z)
			var q := ((i>>3)&1)+((i>>6)&2)
			var slope: Vector2i = SIDES[(edges>>4)-1] if edges>>4 else Vector2i.ZERO
			Vegetation.ground(cover[q],bounds,Vector3(at.x+.5,at.z,at.y+.5),absi(hash(at)),kind,slope,edges&15,habitat)
		for q in 4:
			if not mask&(1<<q):
				continue
			# Error, occluder vertex count, packed quads, then mesh count.
			if offset+12>bytes:
				return
			errors[q] = packet.decode_float(offset)
			var points := packet.decode_u32(offset+4)
			offset += 8
			var points_end := offset+points*12
			if points%4 or points_end+4>bytes:
				return
			occluders[q] = packet.slice(offset,points_end).to_vector3_array()
			var count := packet.decode_u32(points_end)
			offset = points_end+4
			patches[q] = Ground.bake(cover[q],profiles,Vector2(key.x*16+(q&1)*8,key.y*16+(q>>1)*8))
			if patches[q]!=null:
				extra += Ground.BYTES
			for rows: PackedFloat32Array in cover[q].values():
				extra += rows.size()*4
			for j in count:
				if offset+8>bytes:
					return
				var vertices := packet.decode_u32(offset)
				var indices := packet.decode_u32(offset+4)
				offset += 8
				var end := offset+vertices*52+indices*4
				if not vertices or not indices or indices%3 or end>bytes:
					return
				var arrays := []
				arrays.resize(Mesh.ARRAY_MAX)
				arrays[Mesh.ARRAY_VERTEX] = packet.slice(offset,offset+vertices*12).to_vector3_array()
				arrays[Mesh.ARRAY_NORMAL] = packet.slice(offset+vertices*12,offset+vertices*24).to_vector3_array()
				arrays[Mesh.ARRAY_CUSTOM0] = packet.slice(offset+vertices*24,offset+vertices*40).to_float32_array()
				arrays[Mesh.ARRAY_CUSTOM1] = packet.slice(offset+vertices*40,offset+vertices*48).to_float32_array()
				arrays[Mesh.ARRAY_CUSTOM2] = packet.slice(offset+vertices*48,offset+vertices*52)
				arrays[Mesh.ARRAY_INDEX] = packet.slice(offset+vertices*52,end).to_int32_array()
				var masks: PackedFloat32Array = arrays[Mesh.ARRAY_CUSTOM1]
				var bits := 0
				for value in masks:
					bits |= int(value)&8355839
				layer_masks[q] |= bits
				var payload := end-offset
				if patches[q]!=null:
					arrays[Mesh.ARRAY_CUSTOM3] = Ground.mean(patches[q],arrays[Mesh.ARRAY_VERTEX])
					payload += vertices*4
					extra += vertices*4
				chunks[q].append([payload,arrays])
				upload_bytes[q] += payload
				offset = end
		prepared = offset==bytes


const FORMAT := (Mesh.ARRAY_CUSTOM_RGBA8_UNORM<<Mesh.ARRAY_FORMAT_CUSTOM3_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA8_UNORM<<Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA_FLOAT<<Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | (Mesh.ARRAY_CUSTOM_RG_FLOAT<<Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)


func mesh_from(arrays: Array) -> ArrayMesh:
	var format := FORMAT
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays,[],{},format)
	mesh.surface_set_material(0,material)
	return mesh


func upload(arrays: Array, group: Node3D) -> void:
	var mesh := mesh_from(arrays)
	Rays.retain(mesh,arrays,Rays.VOXEL)
	var node := MeshInstance3D.new()
	node.mesh = mesh
	var surfaces: Array = group.get_meta(&"ray_surfaces",[])
	surfaces.append(mesh)
	group.set_meta(&"ray_surfaces",surfaces)
	group.add_child(node)
