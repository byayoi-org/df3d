extends RefCounted

const FOV := 48.0
const WEATHER := {"clear":Vector3.ZERO,"overcast":Vector3(.12,0,.6),"rain":Vector3(1,0,.9),"snow":Vector3(.1,1,.55)}
var high := false
var static_gi := false
var indirect := true
var screenspace_reflections := true
var shadows := true
var climate := Vector3.ZERO
var time := 13.0
var sky := preload("res://scripts/atmosphere.gd").new()
var viewport: Viewport
var camera: Camera3D
var env: Environment
var sun: DirectionalLight3D
var last := Transform3D.IDENTITY
var reset := 0
var history_frames := 0
var frames := 0
var region_updates := 0
var reflection: ReflectionProbe
var wide_reflection: ReflectionProbe
var wide_delay := 0
var reflection_anchor := Vector3.INF
var reflection_room := false
var wide_enabled := "--far-reflections" in OS.get_cmdline_user_args()
var fortress := false
var reflection_dirty := false
var reflection_delay := 0
var grid_params := {}
var dynamic_field
var ray_budget := clampi(int(option("rays","64")),0,1024)
var nearby_lighting
var weather_map
var weather_target := Vector3.ZERO
var bound := {}
var inspection:SpotLight3D
var inspect_enabled:=not "--immersive" in OS.get_cmdline_user_args()
var snow_marks:Image
var puddles:=0.
var weather_time:=0.
var local_lights: Array[Vector3] = []
var medium_node: Node3D
var fog_view: SubViewport
var fog_light: ShaderMaterial
var automatic := false
var history:CompositorEffect
var rays
var distance := 0.0
var clouds:MeshInstance3D
var cloud_level:=0.
var air_extinction:=-1.
var airborne:=Vector2.ZERO
var precipitation:=Vector2(.00095,.0018)
var last_lamp_set:=PackedVector3Array()
var fog_anchor:=Vector3.INF
var fog_lights_hash:=0


static func option(key:String, default_value:String) -> String:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--"+key+"="):
			return arg.get_slice("=",1)
	return default_value


static func python_command() -> String:
	var python:=option("python",OS.get_environment("PYTHON") if OS.has_environment("PYTHON") else "python")
	if python=="python" and OS.get_name()=="Windows":
		var local:=OS.get_environment("USERPROFILE")+"/.cache/codex-runtimes/codex-primary-runtime/dependencies/python/python.exe"
		if FileAccess.file_exists(local):
			python=local
	return python


func configure(v:Viewport, c:Camera3D, light:DirectionalLight3D, environment:Environment, world:=false) -> void:
	viewport=v
	camera=c
	sun=light
	env=environment
	var args := OS.get_cmdline_user_args()
	var renderer := RenderingServer.get_current_rendering_method()
	high = renderer == "forward_plus"
	fortress = not world
	shadows = "--no-shadows" not in args
	indirect = "--direct" not in args
	static_gi = world and high and indirect and "--gi" in args
	automatic = high and "--auto-exposure" in args
	climate = WEATHER.get(option("weather","clear"),Vector3.ZERO)
	weather_target=climate
	airborne=Vector2(climate.x,climate.y)
	puddles=climate.x*climate.x
	time = clampf(float(option("hour","13")),0,24)
	camera.fov = FOV
	var target_height := 1080.0 if fortress else float(v.get_visible_rect().size.y)
	var scale := clampf(target_height/maxf(1.0,v.get_visible_rect().size.y),.5,1.0)
	viewport.scaling_3d_scale = clampf(float(option("scale",str(scale))),.5,1.0)
	if high:
		viewport.msaa_3d = Viewport.MSAA_DISABLED
		viewport.use_taa = true
		if RenderingServer.get_rendering_device():
			var effects: Array[CompositorEffect] = []
			if fortress:
				rays = preload("res://scripts/ray_lighting.gd").new()
				effects.append(rays)
			if "--no-history-filter" not in args:
				history=preload("res://scripts/history.gd").new()
				effects.append(history)
			camera.compositor=Compositor.new()
			camera.compositor.compositor_effects=effects
	if automatic:
		var exposure := CameraAttributesPractical.new()
		exposure.auto_exposure_enabled = true
		exposure.auto_exposure_speed = 1.4
		if fortress:
			# Keep dark rooms dark and reserve headroom for sunlit pale stone.
			exposure.auto_exposure_min_sensitivity = 28.0
			exposure.auto_exposure_max_sensitivity = 72.0
			exposure.auto_exposure_scale = .042
		camera.attributes = exposure
	env.sky = Sky.new()
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.background_mode = Environment.BG_SKY
	env.background_canvas_max_layer = -1
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("#cedcec")
	var daylight := clampf(sin((time-6.0)*PI/12.0),0,1)
	env.ambient_light_energy = (.12 + .48*daylight) if indirect else .02
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.tonemap_exposure = clampf(float(option("exposure",".93")),.05,6)
	env.tonemap_white = 5.0
	env.ssao_enabled = true
	env.ssao_radius = .55
	env.ssao_intensity = 1.25
	env.ssao_light_affect = .0
	screenspace_reflections=high and "--no-ssr" not in args
	env.ssr_enabled = screenspace_reflections
	env.ssil_enabled = high and indirect
	env.sdfgi_enabled = static_gi
	env.sdfgi_use_occlusion = true
	env.sdfgi_read_sky_light = true
	env.glow_enabled = high
	env.glow_intensity = .28
	env.glow_hdr_threshold = 1.35
	env.fog_enabled = "--no-fog" not in args
	env.fog_density = .0006 + climate.z*.001
	env.fog_height_density = .007
	env.fog_aerial_perspective = .22
	env.fog_sky_affect=.14
	env.volumetric_fog_sky_affect=.1
	env.volumetric_fog_enabled = high and env.fog_enabled
	env.volumetric_fog_density = .00045 + climate.x*.00095 + climate.y*.0018
	env.volumetric_fog_length = 256 if world else 64
	env.volumetric_fog_temporal_reprojection_amount = .72
	sun.rotation_degrees = Vector3(-60*daylight,-37+(time-13)*12,0)
	sky.prepare(sun.transform.basis.z,daylight,climate.z)
	env.sky.sky_material = sky
	sun.light_color = Color("#ffb975").lerp(Color("#fff1d8"),daylight)
	sun.light_energy = 1.34 * daylight * (1.0-.59*climate.z)
	sun.shadow_enabled = shadows
	sun.shadow_bias = .035
	# Keep the GL shadow filter off the sunlit face of the fortress walls.
	sun.shadow_normal_bias = 1.7 if not world and renderer == "gl_compatibility" else .38
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_blend_splits = true
	sun.directional_shadow_max_distance = 340
	if high:
		sun.shadow_contact_shadows_allow = shadows
		if fortress and shadows:
			viewport.positional_shadow_atlas_size = 4096
			viewport.positional_shadow_atlas_quad_0 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_4
			viewport.positional_shadow_atlas_quad_1 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_16
			viewport.positional_shadow_atlas_quad_2 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_64
			viewport.positional_shadow_atlas_quad_3 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_64
	if "--no-clouds" not in args:
		clouds=MeshInstance3D.new()
		var plane:=PlaneMesh.new()
		plane.size=Vector2(1024,1024)
		clouds.mesh=plane
		clouds.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		clouds.visible=climate.z>0.
		var cloud_material:=ShaderMaterial.new()
		cloud_material.shader=preload("res://shaders/clouds.gdshader")
		cloud_material.set_shader_parameter("cover",climate.z)
		cloud_material.set_shader_parameter("solar",sun.transform.basis.z)
		cloud_material.set_shader_parameter("daylight",daylight)
		clouds.material_override=cloud_material
		if sun.get_parent():
			sun.get_parent().add_child(clouds)
		else:
			v.add_child(clouds)
	if world:
		inspection=SpotLight3D.new()
		inspection.visible=false
		inspection.light_energy=0.
		inspection.spot_range=11.
		inspection.spot_angle=62.
		inspection.spot_attenuation=.42
		inspection.light_color=Color("#ffe3be")
		inspection.light_specular=.18
		inspection.light_volumetric_fog_energy=0.
		inspection.shadow_enabled=shadows
		inspection.shadow_bias=.02
		inspection.shadow_normal_bias=.38
		camera.add_child(inspection)
	if sun.get_parent() == null:
		v.add_child(sun)


func bind(material:ShaderMaterial) -> void:
	bound[material.get_instance_id()]=weakref(material)
	material.set_shader_parameter("climate",climate)
	material.set_shader_parameter("puddles",puddles)
	material.set_shader_parameter("indirect",indirect and not static_gi)
	material.set_shader_parameter("sun_dir",sun.transform.basis.z)
	material.set_shader_parameter("sun_power",sun.light_energy)
	material.set_shader_parameter("ambient_scale",env.ambient_light_energy)
	for key in grid_params:
		material.set_shader_parameter(key,grid_params[key])


func setup_grid(folder:String, data:Dictionary, start:Vector3) -> bool:
	grid_params={"grid_origin":start,"grid_spacing":data.stride}
	dynamic_field=null
	weather_map=null
	snow_marks=null
	if data.get("surface",false):
		grid_params.surface_field=load_volume(folder+"surface.rgba",data.fine)
		grid_params.has_surface=true
		grid_params.world_reflections=not "--no-reflections" in OS.get_cmdline_user_args()
	if data.get("surface",false) or data.has("shelter"):
		var layout:Dictionary=data.fine if data.has("fine") else data.shelter
		var heights:=FileAccess.get_file_as_bytes(folder+("shelter.f32" if FileAccess.file_exists(folder+"shelter.f32") else "height.f32"))
		var width:=int(layout.size[0])
		var depth:=int(layout.size[2])
		if heights.size()!=width*depth*4:
			return false
		weather_map=Image.create_from_data(width,depth,false,Image.FORMAT_RF,heights)
		grid_params.rain_height=ImageTexture.create_from_image(weather_map)
		snow_marks=Image.create_empty(width*2,depth*2,false,Image.FORMAT_L8)
		grid_params.snow_marks=ImageTexture.create_from_image(snow_marks)
		grid_params.weather_origin=Vector3(start.x,start.z,layout.stride)
	if data.get("surface",false):
		if indirect and not static_gi and ray_budget>=4 and "--static-probes" not in OS.get_cmdline_user_args():
			dynamic_field=preload("res://scripts/local_radiance.gd").new()
			if not dynamic_field.load_data(folder,data.fine,start):
				return false
			grid_params.dynamic_cache=dynamic_field.atlas
			grid_params.dynamic_gi=true
	if data.has("fine"):
		grid_params.fine_step=data.fine.stride
		grid_params.packed_visibility=data.get("packed_visibility",false)
		grid_params.visibility_field=load_volume(folder+"visibility.rgba",data.fine)
		grid_params.world_light=load_volume(folder+"bounce.rgba16",data,true)
		grid_params.world_emission=load_volume(folder+"glow.rgba16",data,true)
		grid_params.world_direction=load_volume(folder+"direction.rgba16",data,true)
		if data.has("near"):
			grid_params.near_step=data.near.stride
			grid_params.near_light=load_volume(folder+"near-bounce.rgba16",data.near,true)
			grid_params.near_emission=load_volume(folder+"near-glow.rgba16",data.near,true)
			grid_params.near_direction=load_volume(folder+"near-direction.rgba16",data.near,true)
	else:
		grid_params.world_light=load_volume(folder+"probes.rgba",data)
	return not grid_params.values().has(null)


# Quantize the capture point in world space. Crossing a closed partition,
# roof or storey supersedes the ordinary movement threshold.
func fort_environment(focus: Vector3, probes) -> void:
	if not indirect or "--no-reflections" in OS.get_cmdline_user_args() or DisplayServer.get_name()=="headless":
		return
	var cell := Vector3i(focus.floor())
	var i: int = probes.local_index(cell)
	if i < 0 or probes.blocked(cell):
		return
	var covered: bool = probes.base[i*4+3] == 0 and (probes.below_cut or probes.immersive)
	var anchor := Vector3(cell) + Vector3(.5,.46,.5)
	var move: bool = not reflection or reflection_room != covered or anchor.y != reflection_anchor.y
	if not move and anchor != reflection_anchor:
		move = anchor.distance_squared_to(reflection_anchor) >= (4.0 if covered else 16.0) or not probes.clear_line(reflection_anchor,anchor)
	if move and not probes.accepts_lamp(anchor):
		anchor = focus
	if move:
		reflection_anchor = anchor
		reflection_room = covered
		reflection_dirty = true
		reflection_delay = frames
	if not reflection:
		reflection = make_reflection()
	if reflection_dirty and frames >= reflection_delay:
		reflection_dirty = false
		reflection_delay = frames + (12 if covered else 24)
		reflection.size = Vector3(10,2.4,10) if covered else Vector3.ONE * 16.0
		reflection.max_distance = 9.0 if covered else 18.0
		reflection.interior = covered
		reflection.intensity = .85 if covered else .7
		refresh_capture(reflection, reflection_anchor)
	if wide_enabled:
		if not wide_reflection:
			wide_reflection = make_reflection()
			wide_reflection.size = Vector3.ONE*56.0
			wide_reflection.max_distance = 60.0
			wide_reflection.intensity = .48
			wide_reflection.blend_distance = 6.0
		wide_reflection.visible = not covered
		if not covered and frames >= wide_delay and (wide_reflection.position.distance_to(anchor) >= 8.0 or frames >= wide_delay+120 or wide_delay == 0):
			wide_delay = frames+60
			refresh_capture(wide_reflection,anchor)


func make_reflection() -> ReflectionProbe:
	var probe := ReflectionProbe.new()
	probe.ambient_mode = ReflectionProbe.AMBIENT_DISABLED
	probe.box_projection = true
	probe.enable_shadows = shadows
	viewport.add_child(probe)
	return probe


func refresh_capture(probe: ReflectionProbe, anchor: Vector3) -> void:
	probe.position = anchor + Vector3.UP*(.001 if probe.position == anchor else 0.0)


func local_environment(center:Vector3,span:float) -> void:
	if fortress and reflection_anchor.is_finite():
		reflection_anchor = Vector3.INF
		reflection.interior = false
		reflection.size = Vector3.ONE * span
		reflection.max_distance = span
		reflection.intensity = .7
		if wide_reflection:
			wide_reflection.visible = false
	if not indirect or "--no-reflections" in OS.get_cmdline_user_args() or DisplayServer.get_name()=="headless":
		return
	if not reflection:
		reflection=ReflectionProbe.new()
		# A box of environment ambient would replace the local probe field at its edges.
		if fortress or not grid_params.is_empty():
			reflection.ambient_mode = ReflectionProbe.AMBIENT_DISABLED
		reflection.size=Vector3.ONE*span
		reflection.box_projection=true
		reflection.enable_shadows=shadows
		reflection.intensity=.7
		reflection.max_distance=span
		reflection.position=center
		viewport.add_child(reflection)
	elif reflection.position.distance_to(center)>span*.24:
		reflection.position=center
		reflection_dirty=true
	if reflection_dirty and frames>=reflection_delay:
		reflection_dirty=false
		reflection_delay=frames+24
		# UPDATE_ONCE refreshes on a transform change, even after a stationary edit.
		reflection.position=center+Vector3.UP*(.001 if reflection.position.y==center.y else 0.0)


func region_changed(box:=AABB()) -> void:
	if rays and box.has_volume():
		rays.invalidate(box)
	if history and box.has_volume():
		history.reject(box.grow(.5))
	# Geometry writes fresh depth and motion vectors. Keep unrelated screen history alive.
	region_updates+=1
	reflection_dirty=true


func invalidate() -> void:
	if not high:
		return
	if history:
		history.reject()
	reset = 2
	viewport.use_taa = false
	env.volumetric_fog_temporal_reprojection_enabled = false
	env.ssr_enabled = false


func update_air() -> void:
	var wet_air:=precipitation.dot(airborne)
	if air_extinction>=0.:
		env.fog_density=air_extinction+wet_air
		env.volumetric_fog_density=env.fog_density
	else:
		env.fog_density=.0006+climate.z*.001
		env.volumetric_fog_density=.00045+wet_air


func set_weather(preset:String) -> void:
	if WEATHER.has(preset):
		weather_target=WEATHER[preset]


func sheltered_at(point:Vector3) -> bool:
	if not weather_map:
		return false
	var delta:Vector3=(point-grid_params.grid_origin)/float(grid_params.weather_origin.z)
	var x:=floori(delta.x)
	var z:=floori(delta.z)
	return x>=0 and z>=0 and x<weather_map.get_width() and z<weather_map.get_height() and weather_map.get_pixel(x,z).r>point.y+.25


func imprint(point:Vector3,radius:=.21) -> void:
	if nearby_lighting:
		nearby_lighting.imprint(point,radius)
		return
	if not snow_marks or climate.y<=.01:
		return
	var pitch:float=grid_params.weather_origin.z if grid_params.has("weather_origin") else grid_params.fine_step
	var q:Vector3=(point-grid_params.grid_origin)/pitch
	if q.x<0 or q.z<0 or q.x>=weather_map.get_width() or q.z>=weather_map.get_height():
		return
	if absf(weather_map.get_pixel(int(q.x),int(q.z)).r-point.y)>.65:
		return
	var scale:=2./pitch
	var r:=ceili(radius*scale)
	var p:=Vector2i(int(2*q.x),int(2*q.z))
	var rect:=Rect2i(Vector2i.ZERO,snow_marks.get_size())
	for y in range(-r,r+1):
		for x in range(-r,r+1):
			var at:=p+Vector2i(x,y)
			if rect.has_point(at):
				var press:=clampf(1.-Vector2(x,y).length()/(radius*scale+.5),0.,1.)
				snow_marks.set_pixelv(at,Color(maxf(press,snow_marks.get_pixelv(at).r),0,0))
	grid_params.snow_marks.update(snow_marks)


func advance_weather(dt:float) -> void:
	var prev:=climate
	var last_air:=airborne
	airborne=airborne.move_toward(Vector2(weather_target.x,weather_target.y),dt*.5)
	var pool:=puddles
	var frozen:=weather_target.y>.5
	climate.z=move_toward(climate.z,weather_target.z,dt*.22)
	climate.y=move_toward(climate.y,weather_target.y,dt*(.08 if frozen else .026+.09*weather_target.x))
	var melt:=maxf(0.,prev.y-climate.y)
	climate.x=clampf(move_toward(climate.x,weather_target.x,dt*(.25 if weather_target.x>.5 else .042))+melt*.65,0,1)
	puddles=move_toward(puddles,climate.x*climate.x,dt*(.07 if climate.x>.75 else .018))
	if prev==climate and pool==puddles and last_air==airborne:
		return
	update_air()
	if snow_marks and prev.y>0. and climate.y==0.:
		snow_marks.fill(Color.BLACK)
		grid_params.snow_marks.update(snow_marks)
	if clouds:
		clouds.visible=climate.z>.001 and env.background_mode==Environment.BG_SKY
		clouds.material_override.set_shader_parameter("cover",climate.z)
	var daylight:=clampf(sin((time-6.)*PI/12.),0,1)
	sun.light_energy=1.34*daylight*(1.-.59*climate.z)
	sky.prepare(sun.transform.basis.z,daylight,climate.z)
	for id in bound.keys():
		var mat=bound[id].get_ref()
		if not mat:
			bound.erase(id)
			continue
		mat.set_shader_parameter("climate",climate)
		mat.set_shader_parameter("sun_power",sun.light_energy)
		mat.set_shader_parameter("puddles",puddles)


func tick(span:float) -> void:
	if not camera:
		return
	var now:=Time.get_ticks_msec()*.001
	advance_weather(clampf(now-weather_time,0.,.2))
	weather_time=now
	if is_instance_valid(fog_view):
		update_froxels()
	var eye := camera.global_transform
	if inspection:
		var sheltered:=false
		if inspect_enabled and indirect and env.background_mode==Environment.BG_SKY:
			sheltered=nearby_lighting.sheltered_at(eye.origin) if nearby_lighting else sheltered_at(eye.origin)
		inspection.light_energy=move_toward(inspection.light_energy,.56 if sheltered else 0.,.08)
		inspection.visible=inspection.light_energy>.001 and inspect_enabled
	var field=nearby_lighting.dynamic_field if nearby_lighting else dynamic_field
	if field and env.background_mode==Environment.BG_SKY:
		var sources:Array=nearby_lighting.local_lights if nearby_lighting else local_lights
		field.refresh(eye.origin,sun.transform.basis.z,sun.light_energy,env.ambient_light_energy,
			env.tonemap_exposure,climate,sources,ray_budget/4)
	if clouds:
		var height:=eye.origin.y+36. if fortress else cloud_level
		clouds.position=Vector3(eye.origin.x,height,eye.origin.z)
		clouds.visible=climate.z>.001 and env.background_mode==Environment.BG_SKY and env.fog_enabled
	var turn := eye.basis.z.dot(last.basis.z)
	if eye.origin.distance_to(last.origin)>maxf(3,span*.4):
		invalidate()
	elif reset>0:
		reset -= 1
		if not reset:
			viewport.use_taa = true
			env.ssr_enabled = screenspace_reflections
			env.volumetric_fog_temporal_reprojection_enabled = true
	if history:
		if turn<.93:
			history.reject()
		var weight:=.24 if env.background_mode==Environment.BG_SKY and camera.projection==Camera3D.PROJECTION_PERSPECTIVE and not automatic else 0.
		history.update(camera,env.tonemap_exposure,weight*smoothstep(.93,.999,turn),fortress and not automatic and camera.projection==Camera3D.PROJECTION_PERSPECTIVE)
	frames+=1
	history_frames+=int(high and not viewport.use_taa)
	last=eye
	# Quantized distances with hysteresis avoid rescaling every cascade every frame.
	if distance<span or distance>span*1.5:
		distance = maxf(12,ceilf(span*.15)*8)
	# Smooth split changes while keeping the entire requested range covered.
	var current:=sun.directional_shadow_max_distance
	sun.directional_shadow_max_distance=maxf(span,move_toward(current,distance,maxf(1.,current*.03)))


func select_fog_lights() -> void:
	var key:=hash(local_lights)
	var eye:=camera.global_position
	if key==fog_lights_hash and eye.distance_squared_to(fog_anchor)<1.:
		return
	fog_anchor=eye
	fog_lights_hash=key
	var candidates:=local_lights.duplicate()
	candidates.sort_custom(func(a,b): return eye.distance_squared_to(a)<eye.distance_squared_to(b))
	var data:=PackedVector3Array(candidates)
	var count:=mini(16,data.size())
	data.resize(16)
	fog_light.set_shader_parameter("lamp_count",count)
	if data!=last_lamp_set:
		fog_light.set_shader_parameter("lamps",data)
		last_lamp_set=data


func update_froxels() -> void:
	select_fog_lights()
	fog_view.render_target_update_mode=SubViewport.UPDATE_ALWAYS if medium_node.visible else SubViewport.UPDATE_DISABLED
	var projection:=camera.get_camera_projection()
	var tangent:=Vector2(1./projection.x.x,1./projection.y.y)
	for shader in [fog_light,medium_node.material_override]:
		shader.set_shader_parameter("tangent",tangent)
		shader.set_shader_parameter("view_basis",camera.global_basis)
	fog_light.set_shader_parameter("eye",camera.global_position)
	fog_light.set_shader_parameter("sun_dir",sun.transform.basis.z)
	fog_light.set_shader_parameter("sun_power",sun.light_energy)


func volume(file:String, fog:Dictionary, bounds:AABB, atmosphere:Dictionary) -> bool:
	if is_instance_valid(fog_view):
		fog_view.queue_free()
		fog_view=null
		fog_light=null
	if is_instance_valid(medium_node):
		medium_node.visible=false
		medium_node.queue_free()
		medium_node=null
	cloud_level=bounds.end.y+42.
	env.fog_height = bounds.get_center().y
	if atmosphere.has("height"):
		var h:Dictionary=atmosphere.height
		var params:Array=atmosphere.height_params
		env.fog_height=params[1]
		env.fog_height_density=h.scale*h.extinction/maxf(1,params[0])
		env.fog_light_color=Color(h.color[0],h.color[1],h.color[2]).linear_to_srgb()
		precipitation=Vector2(atmosphere.precipitation[0],atmosphere.precipitation[1])
		air_extinction=h.extinction*h.scale
		update_air()
	if not fog.has("size") or "--no-fog" in OS.get_cmdline_user_args():
		return true
	var density:=load_volume(file,fog)
	if not density:
		return false
	var shader := ShaderMaterial.new()
	if high and not fog.get("distance_field",false):
		shader.shader = preload("res://shaders/medium.gdshader")
		var node := FogVolume.new()
		node.size = bounds.size
		node.position = bounds.get_center()
		node.material = shader
		medium_node=node
		viewport.add_child(node)
	else:
		shader.shader = preload("res://shaders/fog_gl.gdshader")
		shader.set_shader_parameter("low",bounds.position)
		shader.set_shader_parameter("extent",bounds.size)
		var mesh := BoxMesh.new()
		mesh.size = bounds.size
		var node := MeshInstance3D.new()
		node.mesh=mesh
		node.position=bounds.get_center()
		node.material_override=shader
		node.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		medium_node=node
		viewport.add_child(node)
		fog_view=SubViewport.new()
		fog_view.disable_3d=true
		fog_view.size=Vector2i(160*8,90*4)
		viewport.add_child(fog_view)
		fog_light=ShaderMaterial.new()
		fog_light.shader=preload("res://shaders/fog_lighting.gdshader")
		bind(fog_light)
		fog_light.set_shader_parameter("field",density)
		fog_light.set_shader_parameter("cast_shadows",shadows and "--no-volume-shadows" not in OS.get_cmdline_user_args())
		fog_light.set_shader_parameter("low",bounds.position)
		fog_light.set_shader_parameter("extent",bounds.size)
		last_lamp_set=PackedVector3Array()
		fog_anchor=Vector3.INF
		var plane:=ColorRect.new()
		plane.size=Vector2(fog_view.size)
		plane.material=fog_light
		fog_view.add_child(plane)
		shader.set_shader_parameter("lighting_atlas",fog_view.get_texture())
		if fog.get("distance_field",false):
			var distances:=load_volume(file.get_base_dir()+"/fog-distance.r8",fog,false,true)
			if not distances:
				return false
			for mat in [shader,fog_light]:
				mat.set_shader_parameter("fog_distance",distances)
				mat.set_shader_parameter("distance_enabled",true)
				mat.set_shader_parameter("extinction_scale",fog.extinction_scale)
			# Dense media are integrated after the opaque history pass.
			env.volumetric_fog_temporal_reprojection_enabled=false
		update_froxels()
	shader.set_shader_parameter("field",density)
	shader.set_shader_parameter("noise_amount",fog.noise)
	return true


func load_volume(file:String, info:Dictionary, hdr:=false, scalar:=false) -> ImageTexture3D:
	var size := Vector3i(info.size[0],info.size[1],info.size[2])
	var data := FileAccess.get_file_as_bytes(file)
	var format := Image.FORMAT_R8 if scalar else (Image.FORMAT_RGBAH if hdr else Image.FORMAT_RGBA8)
	var stride := size.x*size.y*(1 if scalar else (8 if hdr else 4))
	if data.size()!=size.z*stride:
		return null
	var slices: Array[Image] = []
	for z in size.z:
		slices.append(Image.create_from_data(size.x,size.y,false,format,data.slice(z*stride,(z+1)*stride)))
	var density := ImageTexture3D.new()
	if density.create(format,size.x,size.y,size.z,false,slices)!=OK:
		return null
	return density
