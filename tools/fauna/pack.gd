extends SceneTree

# Run after build.py. Only the resulting native meshes are needed by the viewer.
const STAGE := "res://.local/fauna/"
const MODELS := "res://models/animals/"


func _initialize() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(MODELS))
	var requested := OS.get_cmdline_user_args()
	for name in DirAccess.get_files_at(STAGE):
		if requested.size() and not name.get_basename() in requested:
			continue
		if name.get_extension() != "mesh":
			continue
		var data := FileAccess.open(STAGE + name, FileAccess.READ)
		var n := data.get_32()
		var indices := data.get_32()
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = data.get_buffer(12*n).to_vector3_array()
		arrays[Mesh.ARRAY_NORMAL] = data.get_buffer(12*n).to_vector3_array()
		var colors := PackedColorArray()
		var rgba := data.get_buffer(4*n)
		for i in range(0, 4*n, 4):
			colors.append(Color8(rgba[i], rgba[i+1], rgba[i+2], rgba[i+3]))
		arrays[Mesh.ARRAY_COLOR] = colors
		arrays[Mesh.ARRAY_INDEX] = data.get_buffer(4*indices).to_int32_array()
		var rig: Dictionary = preload("res://tools/fauna/skeleton.gd").new().bind(name.get_basename(),arrays)
		var importer := ImporterMesh.new()
		importer.add_surface(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var rest: Array[Transform3D] = []
		for pivot in rig.origins:
			rest.append(Transform3D(Basis.IDENTITY,-pivot))
		importer.generate_lods(60,90,rest)
		var mesh := importer.get_mesh()
		mesh.resource_name = name.get_basename()
		mesh.set_meta(&"skeleton",rig)
		print(mesh.resource_name, "  ", n, " vertices   ", indices/3, " triangles   ", importer.get_surface_lod_count(0), " LODs")
		if ResourceSaver.save(mesh, MODELS + mesh.resource_name + ".res", ResourceSaver.FLAG_COMPRESS) != OK:
			quit(1)
			return
	quit()
