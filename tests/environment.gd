extends SceneTree

var failures:=0


func check(value:bool,description:String) -> void:
	if not value:
		failures+=1
		push_error(description)


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var patch=preload("res://scripts/liquid_patch.gd").new()
	var columns:=[]
	for x in 6:
		var bed:=3 if x<3 else 0
		columns.append([x,0,[[bed,6]],[[3,1.],[4,.5]] if x<3 else []])
	patch.configure({"columns":columns,"pitch":.5,"origin":[0,0,0]},ShaderMaterial.new())
	for i in 120:
		patch.step()
	var total:=0.
	for cell in patch.wet:
		total+=patch.wet[cell]
		check(patch.wet[cell]<=1. and patch.wet[cell]>0. and patch.allowed.has(cell),"Liquid escaped")
	check(absf(total-patch.initial)<.000001 and patch.wet.has(Vector3i(4,0,0)),"Water conservation or drop")
	patch.rebuild()
	var continued=preload("res://scripts/liquid_patch.gd").new()
	continued.configure({"columns":columns,"pitch":.5,"origin":[0,0,0]},ShaderMaterial.new())
	check(continued.inherit_flow(patch) and continued.wet==patch.wet,"Liquid reset during subsequent edit")
	continued.free()
	patch.free()
	var df=preload("res://scripts/water.gd").new()
	var before:=PackedInt32Array()
	before.resize(256)
	before[5]=1|(1<<16)
	var after:=before.duplicate()
	after[5]=1|(7<<16)
	df.snapshot(Vector3i.ZERO,before,after)
	df.tick(.08)
	check(df.snapshots[Vector3i(5,0,0)][0]==before[5],"DF prior depth")
	df.tick(.2)
	check(df.snapshots.is_empty(),"DF transition did not stop")
	var light=preload("res://scripts/lighting.gd").new()
	var camera:=Camera3D.new()
	root.add_child(camera)
	light.configure(root,camera,DirectionalLight3D.new(),Environment.new(),true)
	var clear_air:float=light.env.volumetric_fog_density
	light.set_weather("rain")
	light.advance_weather(20.)
	check(light.env.volumetric_fog_density>clear_air,"Missing airborne precipitation")
	var wet:float=light.puddles
	light.set_weather("clear")
	light.advance_weather(1.)
	check(light.climate.x>.5 and light.puddles>0. and light.puddles<wet,"Drying history")
	light.set_weather("snow")
	light.advance_weather(20.)
	light.weather_map=Image.create_empty(8,8,false,Image.FORMAT_RF)
	light.snow_marks=Image.create_empty(16,16,false,Image.FORMAT_L8)
	light.grid_params={"grid_origin":Vector3.ZERO,"fine_step":.5,"snow_marks":ImageTexture.create_from_image(light.snow_marks)}
	light.imprint(Vector3(1.,0.,1.))
	check(light.snow_marks.get_pixel(4,4).r>.9,"Snow compression")
	light.set_weather("clear")
	light.advance_weather(1.)
	check(light.climate.y>0. and light.climate.y<1.,"Snow melt")
	light.advance_weather(60.)
	check(is_equal_approx(light.env.volumetric_fog_density,clear_air),"Airborne moisture did not clear")
	check(light.snow_marks.get_pixel(4,4).r==0.,"Snow left after thaw")
	var live=preload("res://scripts/local_radiance.gd").new()
	live.dims=Vector3i(8,8,8)
	live.spacing=1.
	live.surface.resize(8*8*8*4)
	live.visibility.resize(live.surface.size())
	for y in 8:
		for z in 8:
			live.surface[live.index_of(Vector3i(4,y,z))+3]=255
	var start:=Vector3(1.1,2.2,2.5)
	var dir:=Vector3(1.,.1,.02).normalized()
	var hit:Vector2=live.trace(start,dir,6.)
	check(hit.x>=0 and absf(hit.y-(4.-start.x)/dir.x)<.001,"Oblique wall hit distance")
	live.surface[live.index_of(Vector3i(4,2,2))+3]=0
	check(live.trace(start,dir,6.).x<0,"Window closed by nearby wall")
	live.surface[live.index_of(Vector3i(4,2,2))+3]=1<<6
	check(live.trace(start,dir,6.).x>=0,"Thin frame missed")
	print(JSON.stringify({"water":total,"drying":wet,"oblique":hit.y,"failures":failures}))
	quit(int(failures>0))

