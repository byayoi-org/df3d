extends SceneTree

var faults := 0
var max_normal := 0.0
var max_tangent := 0.0
var raw_normal := 0.0
var raw_tangent := 0.0
var total_vertices := 0
var triangles := 0
var surface_count := 0


func check(value:bool, message:String) -> void:
	if not value:
		push_error(message)
		faults+=1


func compare_mesh(key:String,mesh:ArrayMesh,model:Dictionary,reader) -> void:
	check(mesh.get_surface_count()==model.surfaces.size(),key+" surface count")
	for i in mesh.get_surface_count():
		var s:Dictionary=model.surfaces[i]
		var a:=mesh.surface_get_arrays(i)
		var original:Array=reader.read_surface(s)
		var baseline := ArrayMesh.new()
		baseline.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, original)
		var packed := baseline.surface_get_arrays(0)
		var packed_tangents: PackedFloat32Array = packed[Mesh.ARRAY_TANGENT]
		var name:String=reader.info.surfaces[s.material].name
		check(mesh.surface_get_material(i).resource_name==name,key+" material binding")
		for slot in [Mesh.ARRAY_VERTEX, Mesh.ARRAY_INDEX, Mesh.ARRAY_TEX_UV]:
			check(a[slot]==original[slot],key+" mismatch in attribute "+str(slot))
		total_vertices+=int(s.vertices)
		triangles+=int(s.indices)/3
		surface_count+=1
		for j in int(s.vertices):
			var n:Vector3=original[Mesh.ARRAY_NORMAL][j]
			raw_normal=maxf(raw_normal,n.normalized().distance_to(packed[Mesh.ARRAY_NORMAL][j]))
			max_normal=maxf(max_normal,n.normalized().distance_to(a[Mesh.ARRAY_NORMAL][j]))
			var t:PackedFloat32Array=original[Mesh.ARRAY_TANGENT]
			var t2:PackedFloat32Array=a[Mesh.ARRAY_TANGENT]
			var k:=j*4
			var src:=Vector3(t[k],t[k+1],t[k+2])
			var dest:=Vector3(t2[k],t2[k+1],t2[k+2])
			var uncorrected := Vector3(packed_tangents[k],packed_tangents[k+1],packed_tangents[k+2])
			raw_tangent=maxf(raw_tangent,src.normalized().distance_to(uncorrected))
			max_tangent=maxf(max_tangent,src.normalized().distance_to(dest))
			if t[k+3]!=t2[k+3] or original[Mesh.ARRAY_COLOR][j].to_rgba32()!=a[Mesh.ARRAY_COLOR][j].to_rgba32():
				check(false,key+" direction sign or color at "+str(j))
				break
	print(key," ",mesh.get_surface_count()," surfaces, ",model.name)


func _initialize():
	var data=JSON.parse_string(FileAccess.get_file_as_string("res://.local/library.json"))
	var path:="res://.local/assets.bin"
	if not data is Dictionary or FileAccess.get_sha256(path)!=data.sha256:
		push_error("Cache missing or corrupt")
		quit(1)
		return
	var reader:=preload("res://scripts/assets.gd").new()
	var shader:=ShaderMaterial.new()
	shader.shader=preload("res://shaders/voxel.gdshader")
	var meshes:={}
	if not reader.load_into(data,meshes,shader):
		quit(1)
		return
	reader.file=FileAccess.open(path,FileAccess.READ)
	for key in data.props:
		compare_mesh(key,meshes[key],data.props[key],reader)
	check(max_normal <= raw_normal and max_tangent <= raw_tangent,"Direction packing regressed vs. engine default")
	for ref in data.textures:
		var meta:Dictionary=data.textures[ref]
		var image:=reader.read_image(ref)
		check(image.get_mipmap_count()+1==int(meta.levels) and image.get_data_size()==int(meta.size),ref+" incomplete mip chain")
		var digest:=HashingContext.new()
		digest.start(HashingContext.HASH_SHA256)
		digest.update(image.get_data())
		check(digest.finish().hex_encode()==meta.sha256,ref+" native BC payload mismatch")
		if reader.prop_textures.has(ref):
			var tex:ImageTexture=reader.prop_textures[ref]
			check(tex.get_size()==Vector2(image.get_size()) and tex.get_format()==image.get_format(),ref+" texture storage")
	reader.file.close()
	print("LOD0: ",meshes.size()," meshes, ",surface_count," surfaces, ",total_vertices," vertices, ",triangles," triangles, ",data.textures.size()," textures")
	print("Normal/tangent max error ",max_normal," / ",max_tangent,". Failed checks: ",faults)
	quit(int(faults>0))
