extends "res://scripts/world.gd"

# Only used in the audit. Change one term on an in-memory copy of the material.
func start() -> void:
	super.start()
	if not ready:
		return
	if "--gate-ambient" in args or "--copy-shader" in args:
		var source := "scene_ambient(light_data,indirect)"
		var shader: Shader = stream.terrain.shader.duplicate()
		if shader.code.count(source) != 1:
			push_error("Expected shared scene ambient term")
			quit(1)
			return
		if "--copy-shader" in args and "--gate-ambient" not in args:
			shader.code = shader.code.replace(source, "vec4(light_data.rgb+vec3(.8,.89,1.)*ambient_scale,float(indirect && grid_spacing>0.))")
		for mat: ShaderMaterial in [stream.terrain, stream.walls]:
			mat.shader = shader
	if "--auto-lod" in args:
		fixed = -1
		stream.regional = true


func capture() -> void:
	print("Audit stream ", JSON.stringify({"active":stream.active,"parents":stream.parent_count,
		"far":stream.far_count,"near":stream.near_count,"pages":stream.resident.size()}))
	await super.capture()
