extends SceneTree

# Isolate offscreen specular and volumetric shadowing without relying on world layout.
var lighting=preload("res://scripts/lighting.gd").new()
var camera:=Camera3D.new()
var env:=Environment.new()
var sun:=DirectionalLight3D.new()


func _initialize() -> void:
	run.call_deferred()


func box(center:Vector3,size:Vector3,color:Color) -> MeshInstance3D:
	var mesh:=BoxMesh.new()
	mesh.size=size
	var node:=MeshInstance3D.new()
	node.mesh=mesh
	var mat:=StandardMaterial3D.new()
	mat.albedo_color=color
	node.material_override=mat
	node.position=center
	root.add_child(node)
	return node


func sample() -> Color:
	for i in 18:
		await RenderingServer.frame_post_draw
	var image:=root.get_texture().get_image()
	var size:=image.get_size()
	var patch:=image.get_region(Rect2i(size.x*45/100,size.y*45/100,size.x/10,size.y/10))
	patch.resize(1,1,Image.INTERPOLATE_LANCZOS)
	return patch.get_pixel(0,0)


func sample_wind(materials:Array,phase:float) -> Image:
	for mat in materials:
		mat.set_shader_parameter("wind_time",phase)
	for i in 5:
		await RenderingServer.frame_post_draw
	var frame:=root.get_texture().get_image()
	frame.resize(384,216,Image.INTERPOLATE_BILINEAR)
	return frame


func pixels_from_value(length:int,value:int) -> PackedByteArray:
	var data:=PackedByteArray()
	data.resize(length)
	data.fill(value)
	return data


func run() -> void:
	if DisplayServer.get_name()=="headless":
		push_error("Run optics with an active renderer")
		quit(1)
		return
	root.add_child(camera)
	camera.environment=env
	lighting.configure(root,camera,sun,env,true)
	env.fog_enabled=false
	env.volumetric_fog_enabled=false
	env.ssr_enabled=false
	env.glow_enabled=false
	env.ssil_enabled=false
	sun.light_energy=0
	camera.position=Vector3(0,0,3)
	var mirror:=box(Vector3.ZERO,Vector3(4,4,.05),Color.WHITE)
	mirror.material_override.metallic=1.0
	mirror.material_override.roughness=.1
	var panel:=box(Vector3(0,0,5),Vector3(8,8,.1),Color.RED)
	panel.material_override.emission_enabled=true
	panel.material_override.emission=Color.RED
	panel.material_override.emission_energy_multiplier=3
	var a:Color=await sample()
	lighting.local_environment(Vector3(0,0,.65),14)
	var b:Color=await sample()
	print("Offscreen reflection ",a," -> ",b)
	var failed:=b.r-b.g<=a.r-a.g+.1
	lighting.reflection.visible=false
	panel.visible=false
	mirror.material_override.metallic=0
	mirror.material_override.albedo_color=Color.BLACK
	lighting.high=RenderingServer.get_current_rendering_method()=="forward_plus"
	env.fog_enabled=true
	env.fog_density=0
	env.volumetric_fog_enabled=lighting.high
	env.volumetric_fog_density=0
	env.volumetric_fog_length=12
	env.volumetric_fog_temporal_reprojection_enabled=false
	sun.light_energy=3
	sun.rotation_degrees=Vector3(-65,0,0)
	sun.directional_shadow_max_distance=20
	var path:="res://.local/optics-test.rgba"
	var pixels:=PackedByteArray()
	pixels.resize(16*16*16*4)
	pixels.fill(180)
	var file:=FileAccess.open(path,FileAccess.WRITE)
	file.store_buffer(pixels)
	file.close()
	var bounds:=AABB(Vector3(-2,-2,-.5),Vector3(4,4,4))
	lighting.grid_params.fine_step=.25
	lighting.grid_params.grid_origin=bounds.position
	pixels.fill(0)
	var slices:Array[Image]=[]
	for i in 16:
		slices.append(Image.create_from_data(16,16,false,Image.FORMAT_RGBA8,pixels.slice(0,1024)))
	var volume:=ImageTexture3D.new()
	volume.create(Image.FORMAT_RGBA8,16,16,16,false,slices)
	lighting.grid_params.visibility_field=volume
	if not lighting.volume(path,{"size":[16,16,16],"noise":0},bounds,{}):
		quit(1)
		return
	var lit:Color=await sample()
	var roof:=box(Vector3(0,1.0,1.5),Vector3(8,.25,8),Color.BLACK)
	roof.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	for image in slices:
		image.fill_rect(Rect2i(0,12,16,2),Color.RED)
	volume.update(slices)
	var shaded:Color=await sample()
	print("Fog in sun and shadow ",lit," -> ",shaded)
	failed=failed or lit.get_luminance()<shaded.get_luminance()+.02
	# Exercise the independent distance volume and atlas on both backends.
	roof.visible=false
	for image in slices:
		image.fill(Color(0,0,0,0))
	volume.update(slices)
	var dir:="res://.local/optics-"+str(OS.get_process_id())+"/"
	DirAccess.make_dir_recursive_absolute(dir)
	var field:=dir+"fog.rgba"
	var distances:=dir+"fog-distance.r8"
	var fog:={"size":[16,16,16],"noise":0.,"distance_field":true,"extinction_scale":.09}
	file=FileAccess.open(field,FileAccess.WRITE)
	file.store_buffer(pixels_from_value(16*16*16*4,180))
	file.close()
	var results:=[]
	for mask in [0,255,0]:
		file=FileAccess.open(distances,FileAccess.WRITE)
		file.store_buffer(pixels_from_value(16*16*16,mask))
		file.close()
		if not lighting.volume(field,fog,bounds,{}):
			quit(1)
			return
		results.append(await sample())
	print("Fog distance volume ",results)
	failed=failed or results[0].get_luminance()<results[1].get_luminance()+.02 or absf(results[2].get_luminance()-results[0].get_luminance())>.025
	for item in [field,distances,dir]:
		DirAccess.remove_absolute(item)
	lighting.medium_node.visible=false
	env.volumetric_fog_enabled=false
	env.fog_enabled=false
	root.use_taa=false
	var mat:=ShaderMaterial.new()
	mat.shader=preload("res://shaders/fixture.gdshader")
	mat.set_shader_parameter("display",9)
	mat.set_shader_parameter("finish",Color(.72,.54,.36))
	mat.set_shader_parameter("weather_origin",Vector3(-2,-2,.5))
	var height:=Image.create_empty(8,8,false,Image.FORMAT_RF)
	height.fill(Color(-3,0,0))
	var shelter:=ImageTexture.create_from_image(height)
	mat.set_shader_parameter("rain_height",shelter)
	mat.set_shader_parameter("snow_marks",ImageTexture.create_from_image(Image.create_empty(8,8,false,Image.FORMAT_L8)))
	mirror.material_override=mat
	var dry:Color=await sample()
	mat.set_shader_parameter("climate",Vector3(1,0,.9))
	var wet:Color=await sample()
	height.fill(Color(3,0,0))
	shelter.update(height)
	var covered:Color=await sample()
	mat.set_shader_parameter("climate",Vector3(.1,1,.55))
	var indoors:Color=await sample()
	print("Same finish dry, wet, under roof in rain and snow ",[dry,wet,covered,indoors])
	failed=failed or dry.r-wet.r<.02 or absf(covered.r-dry.r)>.02 or absf(indoors.b-dry.b)>.02
	mirror.visible=false
	var library=preload("res://scripts/brushes.gd").new()
	if not library.load_local():
		quit(1)
		return
	var batch=preload("res://scripts/batch.gd").new(library)
	batch.put("broadleaf",Vector3(0,-5,-11),Vector3.ONE,0)
	root.add_child(batch.make())
	var first:Image=await sample_wind(library.assets.props.values(),0.0)
	var second:Image=await sample_wind(library.assets.props.values(),1.8)
	var moved:=0
	for x in first.get_width():
		for y in first.get_height():
			var diff:=first.get_pixel(x,y)-second.get_pixel(x,y)
			moved+=int(maxf(maxf(absf(diff.r),absf(diff.g)),absf(diff.b))>.04)
	print("Wind changed pixels at 384x216 ",moved)
	quit(int(failed or moved<100))
