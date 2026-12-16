extends SceneTree

# Build the renderer input directory from the live scene's declarations.
# A failed shader import must never become the active resource directory.
const Viewer = preload("res://scripts/main.gd")
const Optics = preload("res://scripts/optics.gd")


func _initialize() -> void:
	var kernels := {}
	for name in DirAccess.get_files_at("res://shaders"):
		if not name.ends_with(".glsl"):
			continue
		var program := load("res://shaders/"+name) as RDShaderFile
		if not program or program.base_error:
			push_error(name+" "+(program.base_error if program else "导入失败"))
			quit(1)
			return
		var code := program.get_spirv()
		var stages := {}
		for stage in [RenderingDevice.SHADER_STAGE_COMPUTE,RenderingDevice.SHADER_STAGE_VERTEX,RenderingDevice.SHADER_STAGE_FRAGMENT]:
			var error := code.get_stage_compile_error(stage)
			if error:
				push_error(name+" "+error)
				quit(1)
				return
			var words := code.get_stage_bytecode(stage)
			if not words.is_empty():
				stages[str(stage)] = words.size()
		kernels[name.get_basename()] = stages
	var layouts := []
	for row in Viewer.Startup.layouts_for_scene():
		var mode := ""
		if row[1]:
			var shader := load("res://shaders/"+row[1]+".gdshader") as Shader
			mode = shader.code.get_slice("render_mode",1).get_slice(";",0).strip_edges()
		layouts.append({"key":row[0],"shader":row[1],"shape":row[2],"custom":row[3],"skin":row[4],
			"shadow":row[5],"format":row[6],"state":mode,"motion":row[2]!="canvas","normal_roughness":true,
			"msaa":ProjectSettings.get_setting("rendering/anti_aliasing/quality/msaa_3d"),
			"taa":ProjectSettings.get_setting("rendering/anti_aliasing/quality/use_taa")})
	var out := FileAccess.open(OS.get_cmdline_user_args()[0],FileAccess.WRITE)
	out.store_string(JSON.stringify({"kernels":kernels,"families":Optics.FAMILIES,"layouts":layouts}))
	out.close()
	quit()
