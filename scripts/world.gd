extends SceneTree

const Lighting = preload("res://scripts/lighting.gd")
const LOCAL := "res://.local/"
const VIEWS := ["几何","材质","层号","权重","法线","粗糙度","位移","未绑定","距离","底色","天空","反弹","发光","投影","权重 1–3","权重 4–6","权重 7–9","权重 10–12","权重总和"]
var stream = preload("res://scripts/world_stream.gd").new()
var lighting = Lighting.new()
var scene=preload("res://scripts/world_scene.gd").new()
var camera := Camera3D.new()
var center := Vector3.ZERO
var distance := 1.0
var yaw := .5
var pitch := .75
var mode := 0
var bounds := AABB()
var args := OS.get_cmdline_user_args()
var ready := false
var output := ""
var settled := 0
var fixed := -1
var pass_number := 0
var folder := ""
var manifest_path := ""
var revision := ""
var source_selection := {}
var current_manifest := {}
var neighbours
var watch_time := 0
var pending := {}
var editing := "--edit" in OS.get_cmdline_user_args()
var watching := "--watch" in OS.get_cmdline_user_args() or editing
var edit_job := Thread.new()
var edit_pending := ""
var edit_failed := false


func _initialize() -> void:
	start.call_deferred()


func load_region() -> bool:
	var fallback:="render-v3" if FileAccess.file_exists(LOCAL+"render-v3/manifest.json") else "render"
	if FileAccess.file_exists(LOCAL+"render-v4/manifest.json"):
		var newest=JSON.parse_string(FileAccess.get_file_as_string(LOCAL+"render-v4/manifest.json"))
		var active_region=JSON.parse_string(FileAccess.get_file_as_string(LOCAL+"region.json"))
		if newest is Dictionary and active_region is Dictionary and ["world","level","origin","size","source"].all(func(k):return newest.selection[k]==active_region[k]):
			fallback="render-v4"
	var cache := Lighting.option("cache",fallback)
	folder=LOCAL+cache+"/"
	manifest_path=folder+"manifest.json"
	var manifest = JSON.parse_string(FileAccess.get_file_as_string(manifest_path))
	var info = JSON.parse_string(FileAccess.get_file_as_string(LOCAL+"library.json"))
	if not manifest is Dictionary or int(manifest.version) not in [2,3,4] or not info is Dictionary or info.worlds!=manifest.selection.source:
		return false
	if cache in ["render","render-v3","render-v4"]:
		var selection = JSON.parse_string(FileAccess.get_file_as_string(LOCAL+"region.json"))
		if not selection is Dictionary:
			return false
		for key in ["world","level","origin","size","source"]:
			if selection[key]!=manifest.selection[key]:
				return false
	source_selection=manifest.selection
	current_manifest=manifest
	revision=manifest.get("snapshot","")
	if revision!="":
		if revision.get_file()!=revision or not revision.begins_with("revision-"):
			return false
		folder+=revision+"/"
	var start_pos: Array=manifest.start
	var extent: Array=manifest.size
	bounds=AABB(Vector3(start_pos[0],start_pos[1],start_pos[2]),Vector3(extent[0],extent[1],extent[2]))
	var surface := ShaderMaterial.new()
	surface.shader=preload("res://shaders/world.gdshader")
	var reader = preload("res://scripts/world_materials.gd").new()
	if not reader.load_into(surface,manifest,info):
		return false
	root.add_child(camera)
	root.add_child(stream.root)
	camera.environment=Environment.new()
	lighting.configure(root,camera,DirectionalLight3D.new(),camera.environment,true)
	if manifest.has("probes") and not lighting.setup_grid(folder,manifest.probes,bounds.position):
		return false
	var browse:=DisplayServer.get_name()!="headless" and not "--capture" in args and not "--passes" in args
	var expand:bool="--neighbours" in args or (browse and manifest.has("entities") and not "--selection-only" in args)
	if expand:
		surface.set_shader_parameter("tile_edges",Vector4(bounds.position.x,bounds.position.z,bounds.end.x,bounds.end.z))
	lighting.bind(surface)
	if "--no-displacement" in args:
		surface.set_shader_parameter("visual_displacement",false)
	root.add_child(scene.root)
	if not scene.build(folder,manifest,info,lighting):
		return false
	stream.collision=manifest.selection.collision
	stream.start(folder,manifest.levels,surface)
	lighting.bind(stream.walls)
	stream.swapped.connect(lighting.region_changed)
	stream.filter("--buildings-only" not in args,"--terrain-only" not in args)
	if not lighting.volume(folder+"fog.rgba",manifest.fog,bounds,manifest.atmosphere):
		return false
	if expand:
		neighbours=preload("res://scripts/neighbours.gd").new()
		neighbours.start(root,cache,info,bounds,lighting,stream.collision)
	print("World ",manifest.selection.world," | ",bounds," | fog ",manifest.fog.get("histogram",{}))
	for item in manifest.levels:
		print("LOD ",item.level," | ",item.stats)
	return true


func frame_region() -> void:
	center=bounds.get_center()
	var at := Lighting.option("center","").split(",",false)
	if at.size()==3:
		center=Vector3(float(at[0]),float(at[1]),float(at[2]))
	distance=maxf(.05,float(Lighting.option("distance",str(bounds.size.length()*1.08))))
	yaw=float(Lighting.option("yaw",".5"))
	pitch=clampf(float(Lighting.option("pitch",".75")),-1.57,1.57)
	update_view()


func update_view() -> void:
	camera.position = center + Vector3.BACK.rotated(Vector3.RIGHT, -pitch).rotated(Vector3.UP, yaw)*distance
	camera.look_at(center)
	camera.far = maxf(540 if lighting.clouds else 100,distance+bounds.size.length()+center.distance_to(bounds.get_center()))
	if neighbours:
		camera.far=maxf(camera.far,bounds.size.length()*2.5)
	camera.near=clampf(distance*.001,.01,.25)
	var env:=camera.environment
	env.fog_enabled=mode==1 and "--no-fog" not in args
	env.volumetric_fog_enabled=lighting.high and env.fog_enabled
	env.glow_enabled=lighting.high and mode==1
	env.ssr_enabled=lighting.screenspace_reflections and mode==1 and not lighting.reset
	env.ssil_enabled=lighting.high and lighting.indirect and mode==1
	if is_instance_valid(lighting.medium_node):
		lighting.medium_node.visible=env.fog_enabled
	env.background_mode=Environment.BG_SKY if mode==1 else Environment.BG_COLOR
	env.background_color=Color("#1e2933")
	for mat in [stream.terrain,stream.walls]:
		mat.set_shader_parameter("display",mode)
	scene.display(mode,stream.show_terrain,stream.show_walls,"--no-scatter" not in args)
	root.title = "原始区域 · %s · M 切换 / H 复位 / 右键旋转 / 滚轮缩放 / WASD 平移" % VIEWS[mode]


func choose_lod() -> int:
	if fixed>=0:
		return fixed
	if stream.active<0:
		return stream.levels.size()-1
	var pixels := root.size.y*root.scaling_3d_scale/(2.0*tan(deg_to_rad(camera.fov)*.5))
	var z := maxf(.1,camera.position.distance_to(bounds.get_center())-bounds.size.length()*.38)
	var lod: int = stream.active
	while lod+1<stream.levels.size() and stream.levels[lod].spacing*pixels/z<.64:
		lod+=1
	while lod>0 and stream.levels[lod].spacing*pixels/z>1.65:
		lod-=1
	return lod


func rebuild_overlay(parameters:PackedStringArray) -> int:
	var output_lines:=[]
	var python:=Lighting.python_command()
	var status:=OS.execute(python,parameters,output_lines,true,false)
	if status==0 and "UNCHANGED" in "".join(output_lines):
		return -2
	if status!=0:
		push_error("Overlay update failed "+str(output_lines))
	return status


func edit_cell(cell:Vector3i,word:int,undo:=false) -> bool:
	if not editing or not pending.is_empty() or edit_job.is_started() or edit_pending!="":
		return false
	if not stream.collision or revision=="" or (undo and current_manifest.edits.is_empty()):
		return false
	var parameters:=PackedStringArray([ProjectSettings.globalize_path("res://tools/update_world.py"),
		manifest_path.get_base_dir().get_file(),revision])
	if undo:
		parameters.append("--undo")
	else:
		parameters.append_array(PackedStringArray(["--at",str(cell.x),str(cell.y),str(cell.z),
			"--word",str(word),"--radius",Lighting.option("radius","1")]))
	edit_failed=false
	if edit_job.start(rebuild_overlay.bind(parameters))!=OK:
		return false
	edit_pending=revision
	return true


func edit_ray(pixel:Vector2,fill:bool) -> void:
	var origin:=camera.project_ray_origin(pixel)
	var ray:=camera.project_ray_normal(pixel)
	var query:=PhysicsRayQueryParameters3D.create(origin,origin+ray*camera.far,1)
	var hit:=camera.get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return
	var spacing:=float(source_selection.spacing)
	var point:Vector3=hit.position+hit.normal*spacing*(.6 if fill else -.35)
	if not bounds.has_point(point):
		return
	var offset:Array=source_selection.origin
	var cell:=Vector3i(((point-bounds.position)/spacing).floor())+Vector3i(offset[0],offset[1],offset[2])
	edit_cell(cell,int(Lighting.option("word","65366")) if fill else 0)


func edit_bounds(next:Dictionary) -> AABB:
	var prior:Array=current_manifest.get("edits",[])
	var after:Array=next.get("edits",[])
	var same:=0
	while same<mini(prior.size(),after.size()) and prior[same]==after[same]:
		same+=1
	var dirty:=AABB()
	var spacing:float=next.selection.spacing
	var low:Array=next.selection.origin
	for e in prior.slice(same)+after.slice(same):
		var q:=Vector3(e.at[0]-low[0],e.at[1]-low[1],e.at[2]-low[2])
		var box:=AABB(bounds.position+q*spacing,Vector3.ONE*spacing)
		dirty=dirty.merge(box) if dirty.has_volume() else box
	return dirty.grow(2.*spacing) if dirty.has_volume() else bounds


func watch(pixels:float) -> void:
	if edit_job.is_started() and not edit_job.is_alive():
		var status:int=edit_job.wait_to_finish()
		edit_failed=status!=0 and status!=-2
		if status!=0 or revision!=edit_pending:
			edit_pending=""
		watch_time=0
	if pending.is_empty():
		var now:=Time.get_ticks_msec()
		if now<watch_time:
			return
		watch_time=now+700
		var manifest=JSON.parse_string(FileAccess.get_file_as_string(manifest_path))
		if not manifest is Dictionary or manifest.get("snapshot","")=="" or manifest.snapshot==revision:
			return
		var next:String=manifest.snapshot
		if manifest.selection!=source_selection or next.get_file()!=next or not next.begins_with("revision-"):
			return
		var path:=manifest_path.get_base_dir()+"/"+next+"/"
		var info=JSON.parse_string(FileAccess.get_file_as_string(LOCAL+"library.json"))
		var compatible:bool=manifest.layers==current_manifest.layers and manifest.buildings==current_manifest.buildings
		var surface:ShaderMaterial=stream.terrain.duplicate(false) if compatible else ShaderMaterial.new()
		if not compatible:
			surface.shader=preload("res://shaders/world.gdshader")
			var reader=preload("res://scripts/world_materials.gd").new()
			if not reader.load_into(surface,manifest,info):
				push_error("Cannot load published materials")
				return
		var previous_grid=lighting.grid_params
		var old_field=lighting.dynamic_field
		var old_weather=lighting.weather_map
		var old_marks=lighting.snow_marks
		var previous_lights=lighting.local_lights
		lighting.local_lights=Array([],TYPE_VECTOR3,"",null)
		if not lighting.setup_grid(path,manifest.probes,bounds.position):
			lighting.grid_params=previous_grid
			lighting.dynamic_field=old_field
			lighting.weather_map=old_weather
			lighting.snow_marks=old_marks
			lighting.local_lights=previous_lights
			push_error("Cannot load published lighting")
			return
		if neighbours:
			surface.set_shader_parameter("tile_edges",Vector4(bounds.position.x,bounds.position.z,bounds.end.x,bounds.end.z))
		lighting.bind(surface)
		if "--no-displacement" in args:
			surface.set_shader_parameter("visual_displacement",false)
		var next_scene=preload("res://scripts/world_scene.gd").new()
		var built:bool=next_scene.build(path,manifest,info,lighting,scene)
		var new_grid=lighting.grid_params
		var next_field=lighting.dynamic_field
		var next_weather=lighting.weather_map
		var next_marks=lighting.snow_marks
		lighting.snow_marks=old_marks
		lighting.dynamic_field=old_field
		lighting.weather_map=old_weather
		var new_lights=lighting.local_lights
		lighting.grid_params=previous_grid
		lighting.local_lights=previous_lights
		if not built:
			next_scene.root.free()
			return
		var replacement=preload("res://scripts/world_stream.gd").new()
		replacement.start(path,manifest.levels,surface)
		replacement.collision=manifest.selection.collision
		replacement.regional=stream.regional
		replacement.inherit_from(stream)
		replacement.filter(stream.show_terrain,stream.show_walls)
		replacement.root.visible=false
		root.add_child(replacement.root)
		pending={"marks":next_marks,"field":next_field,"weather":next_weather,"grid":new_grid,"lights":new_lights,"pages":replacement,"scene":next_scene,"manifest":manifest,"path":path}
	var pages=pending.pages
	pages.request(maxi(0,stream.active),camera.position,pixels)
	pages.tick()
	if pages.failed:
		pages.close()
		pages.root.queue_free()
		pending.scene.root.free()
		pending.clear()
		return
	if pages.active!=pages.target or pages.task>=0 or pages.repartition:
		return
	var dirty:=edit_bounds(pending.manifest)
	if pending.field:
		pending.field.inherit_field(lighting.dynamic_field,dirty)
	if pending.marks and lighting.snow_marks and pending.marks.get_size()==lighting.snow_marks.get_size():
		pending.marks.copy_from(lighting.snow_marks)
		pending.grid.snow_marks.update(pending.marks)
	if pending.scene.liquid and pending.manifest.edits.size()>current_manifest.edits.size():
		pending.scene.liquid.inherit_flow(scene.liquid)
	stream.close()
	for node in [stream.root,scene.root]:
		node.visible=false
		node.queue_free()
	if stream.collision:
		for group in stream.resident.values():
			stream.physics(group,false)
	lighting.grid_params=pending.grid
	lighting.dynamic_field=pending.field
	lighting.weather_map=pending.weather
	lighting.snow_marks=pending.marks
	lighting.local_lights=pending.lights
	stream=pages
	lighting.bind(stream.terrain)
	lighting.bind(stream.walls)
	scene=pending.scene
	for mat in scene.materials:
		lighting.bind(mat)
	folder=pending.path
	revision=pending.manifest.snapshot
	edit_pending=""
	stream.swapped.connect(lighting.region_changed)
	stream.root.visible=true
	if stream.collision:
		for group in stream.resident.values():
			stream.physics(group,true)
	root.add_child(scene.root)
	var had_fog:=is_instance_valid(lighting.medium_node)
	if not lighting.volume(folder+"fog.rgba",pending.manifest.fog,bounds,pending.manifest.atmosphere):
		push_error("Bad published fog")
	lighting.region_changed(dirty.grow(8.))
	if (had_fog or pending.manifest.fog.has("size")) and current_manifest.fog!=pending.manifest.fog:
		lighting.invalidate()
	current_manifest=pending.manifest
	update_view()
	print("Published ",revision," reused ",pending.manifest.reused," pages, inherited ",stream.inherited," GPU pages and ",scene.reused_meshes," models")
	pending.clear()


func _process(delta:float) -> bool:
	if not ready:
		return false
	var offset := Vector3(float(Input.is_key_pressed(KEY_D)) - float(Input.is_key_pressed(KEY_A)),
		float(Input.is_key_pressed(KEY_SPACE)) - float(Input.is_key_pressed(KEY_CTRL)),
		float(Input.is_key_pressed(KEY_S)) - float(Input.is_key_pressed(KEY_W)))
	if offset!=Vector3.ZERO:
		center+=offset.rotated(Vector3.UP,yaw)*distance*delta
		update_view()
		lighting.imprint(camera.position-Vector3.UP*1.6)
	if neighbours:
		neighbours.tick(camera.position,center,mode,stream.show_terrain,stream.show_walls,"--no-scatter" not in args)
	scene.refresh_lights(camera.position,lighting)
	lighting.tick(distance+bounds.size.length())
	var pixels := root.size.y*root.scaling_3d_scale/(2.0*tan(deg_to_rad(camera.fov)*.5))
	if watching:
		watch(pixels)
	stream.request(choose_lod(),camera.position,pixels)
	stream.tick()
	if stream.active>=0 and distance<200 and mode==1:
		lighting.local_environment(center,clampf(distance*2,12,96))
	if neighbours and ("--capture" in args or DisplayServer.get_name()=="headless"):
		var complete:bool=neighbours.staging.is_empty() and not neighbours.job.is_started()
		for cell in neighbours.wanted:
			complete=complete and neighbours.tiles.has(cell) and neighbours.tiles[cell].lod==neighbours.wanted[cell]
		if not neighbours.failed.is_empty():
			quit(1)
		elif not complete:
			settled=0
			return false
	if stream.failed:
		quit(1)
	elif stream.target==stream.active and stream.task<0 and stream.queue.is_empty() and stream.blending.is_empty():
		settled+=1
		if DisplayServer.get_name()=="headless" and not watching:
			if settled==2:
				print("Validated pages ",stream.resident.size())
				quit()
		elif output!="" and settled==8 and "--buffers" in args and lighting.history:
			DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(LOCAL+"preview"))
			lighting.history.measure(LOCAL+"preview/"+output+".gbuf")
		elif output!="" and settled==10:
			capture()
	else:
		settled=0
	return false


func capture() -> void:
	await RenderingServer.frame_post_draw
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(LOCAL+"preview"))
	var name := output
	if "--passes" in args:
		name += "-"+["geometry","materials","layers","weights","normals","roughness","displacement","missing","distance","albedo","terrain","buildings"][pass_number]
	var record:=FileAccess.open(LOCAL+"preview/"+name+".json",FileAccess.WRITE)
	record.store_string(JSON.stringify({"world":source_selection.world,"source":source_selection.source,"build":27234833 if source_selection.source=="4c77a2a2b682a48d28d4979504fd829efe1bb680243e2737abe649b408a6cbc5" else 0,
		"center":[center.x,center.y,center.z],"eye":[camera.position.x,camera.position.y,camera.position.z],
		"yaw":yaw,"pitch":pitch,"fov":camera.fov,"distance":distance,
		"scale":root.scaling_3d_scale,"weather":Lighting.option("weather","clear"),
		"hour":lighting.time,"exposure":camera.environment.tonemap_exposure,
		"width":root.size.x,"height":root.size.y,"automatic":lighting.automatic,
		"lod":stream.active,"pages":stream.resident.size(),"near":stream.near_count,"far":stream.far_count,
		"sun":[lighting.sun.transform.basis.z.x,lighting.sun.transform.basis.z.y,lighting.sun.transform.basis.z.z],
		"dynamic_rays":lighting.dynamic_field.rays if lighting.dynamic_field else 0,
		"inspection":lighting.inspection.visible,"underwater":is_instance_valid(scene.submerged) and scene.submerged.visible,
		"neighbours":neighbours.tiles.size() if neighbours else 0,"far_clip":camera.far,"near_clip":camera.near,"snapshot":revision,"view":mode,
		"fog":camera.environment.fog_enabled,"renderer":RenderingServer.get_current_rendering_method()}))
	record.close()
	var error := root.get_texture().get_image().save_png(LOCAL+"preview/"+name+".png")
	if error or "--passes" not in args or pass_number==11:
		quit(int(error!=OK))
		return
	pass_number+=1
	mode=pass_number if pass_number<10 else 1
	stream.filter(pass_number!=11,pass_number!=10)
	update_view()
	settled=0


func input(event:InputEvent) -> void:
	if event is InputEventMouseMotion and event.button_mask & MOUSE_BUTTON_MASK_RIGHT:
		yaw-=event.relative.x*.005
		pitch=clampf(pitch+event.relative.y*.005,-1.57,1.57)
	elif event is InputEventMouseButton and event.pressed:
		if editing and event.button_index==MOUSE_BUTTON_LEFT:
			edit_ray(event.position,event.shift_pressed)
		elif event.button_index==MOUSE_BUTTON_WHEEL_UP:
			distance=maxf(.05,distance*.8)
		elif event.button_index==MOUSE_BUTTON_WHEEL_DOWN:
			distance*=1.25
	elif event is InputEventKey and event.pressed and not event.echo:
		if editing and event.ctrl_pressed and event.keycode==KEY_Z:
			edit_cell(Vector3i.ZERO,0,true)
		elif event.keycode in [KEY_F5,KEY_F6,KEY_F7,KEY_F8]:
			lighting.set_weather(["clear","overcast","rain","snow"][event.keycode-KEY_F5])
		elif event.keycode==KEY_I:
			lighting.inspect_enabled=not lighting.inspect_enabled
		elif event.keycode==KEY_H:
			frame_region()
		elif event.keycode==KEY_M:
			mode=(mode+1)%VIEWS.size()
		elif event.keycode==KEY_ESCAPE:
			quit()
	else:
		return
	update_view()


func start() -> void:
	if not load_region():
		push_error("请先用 python tools/render_region.py 为当前选区生成绘制缓存")
		if not camera.is_inside_tree():
			camera.free()
		if not stream.root.is_inside_tree():
			stream.root.free()
		quit(1)
		return
	if editing and (revision=="" or not stream.collision):
		push_error("编辑需先用 --collision --publish 生成独立缓存")
		quit(1)
		return
	root.window_input.connect(input)
	mode = clampi(int(Lighting.option("view","1" if "--materials" in args else "0")),0,VIEWS.size()-1)
	fixed = int(Lighting.option("lod","-1"))
	if "--capture" in args or "--passes" in args:
		output=Lighting.option("name","world-materials" if mode else "world")
		if "--passes" in args:
			mode=0
	if (output!="" or DisplayServer.get_name()=="headless") and "--auto-lod" not in args:
		fixed=maxi(fixed,0)
	stream.regional=fixed<0
	frame_region()
	ready=true


func _finalize() -> void:
	if neighbours:
		neighbours.close()
	if edit_job.is_started():
		edit_job.wait_to_finish()
	if not pending.is_empty():
		pending.pages.close()
		pending.scene.root.free()
	stream.close()
	if is_instance_valid(scene.root) and not scene.root.is_inside_tree():
		scene.root.free()
