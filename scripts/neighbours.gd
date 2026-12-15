extends RefCounted

const Stream=preload("res://scripts/world_stream.gd")
const Scene=preload("res://scripts/world_scene.gd")
const Lighting=preload("res://scripts/lighting.gd")
const LOCAL:="res://.local/"
var host:Node
var folder:String
var info:Dictionary
var bounds:AABB
var lighting
var root:=Node3D.new()
var material:ShaderMaterial
var tiles:={}
var wanted:={}
var failed:={}
var job:=Thread.new()
var request:={}
var staging:={}
var directory:=""
var loaded:=0
var timings:=[]
var collision:=false
var visibility_mode:=-1
var log_tiles:="--tile-timings" in OS.get_cmdline_user_args()


func start(parent:Node,cache:String,library:Dictionary,box:AABB,lights,physical:bool) -> void:
	host=parent
	host.add_child(root)
	folder=cache
	info=library
	bounds=box
	lighting=lights
	collision=physical


func run(cell:Vector2i,lod:int) -> String:
	var python:=Lighting.python_command()
	var out:=[]
	var parameters:=PackedStringArray([ProjectSettings.globalize_path("res://tools/neighbour.py"),folder,str(cell.x),str(cell.y),str(lod)])
	if OS.execute(python,parameters,out,true,false)!=0:
		push_warning("Tile "+str(cell)+" "+str(out))
		return ""
	var path:="".join(out).strip_edges().split("\n")[-1]
	if not path.begins_with(folder+"/tiles-") or ".." in path:
		return ""
	return LOCAL+path+"/"


# Prepare isolated nodes and resources off-tree. The main thread attaches
# the finished batch and exchanges geometry, casters and colliders together.
func prepare_tile(cell:Vector2i,lod:int,path:String,high:bool,shadows:bool,indirect:bool,climate:Vector3,daylight:float,sun_basis:Basis,energy:float) -> Dictionary:
	var started:=Time.get_ticks_usec()
	if log_tiles:
		print("Preparing ",cell," @ ",lod)
	if path.is_empty():
		path=run(cell,lod)
	if path.is_empty() or not FileAccess.file_exists(path+"tile.json"):
		return {}
	var data=JSON.parse_string(FileAccess.get_file_as_string(path+"tile.json"))
	if not data is Dictionary or data.selection.source!=info.worlds or int(data.lod)!=lod:
		return {}
	var base:=path.trim_suffix("/").get_base_dir()+"/"
	if not material:
		var table=JSON.parse_string(FileAccess.get_file_as_string(base+"materials.json"))
		var reader=preload("res://scripts/world_materials.gd").new()
		material=ShaderMaterial.new()
		material.shader=preload("res://shaders/world.gdshader")
		if not reader.load_into(material,table,info,128):
			material=null
			return {}
	var stream:=Stream.new()
	var scene:=Scene.new()
	var surface:ShaderMaterial=material.duplicate(false)
	if lod==0 and data.has("layers") and not data.levels.is_empty() and not "--compact-tiles" in OS.get_cmdline_user_args():
		var near_reader=preload("res://scripts/world_materials.gd").new()
		surface=ShaderMaterial.new()
		surface.shader=preload("res://shaders/world.gdshader")
		if not near_reader.load_into(surface,data,info,1024):
			stream.root.free()
			scene.root.free()
			return {}
	if data.has("start"):
		var lo:Vector2=Vector2(data.start[0],data.start[2])
		var end:Vector2=lo+Vector2(data.size[0],data.size[2])
		surface.set_shader_parameter("tile_edges",Vector4(lo.x,lo.y,end.x,end.y))
	if "--no-displacement" in OS.get_cmdline_user_args():
		surface.set_shader_parameter("visual_displacement",false)
	var local:=Lighting.new()
	local.high=high
	local.shadows=shadows
	local.indirect=indirect
	local.climate=climate
	local.puddles=climate.x*climate.x
	local.sun=DirectionalLight3D.new()
	local.sun.basis=sun_basis
	local.sun.light_energy=energy
	local.env=Environment.new()
	local.env.ambient_light_energy=daylight
	var valid:=true
	if data.has("probes"):
		valid=local.setup_grid(path,data.probes,Vector3(data.start[0],data.start[1],data.start[2]))
		if log_tiles:
			print("Prepared grid ",cell," @ ",lod)
		local.bind(surface)
		if valid:
			valid=scene.build(path,data,info,local)
	if log_tiles:
		print("Prepared scene ",cell," @ ",lod)
	local.sun.free()
	if not valid:
		stream.root.free()
		scene.root.free()
		return {}
	stream.start(path,data.levels,surface)
	stream.collision=collision
	stream.regional=false
	stream.root.visible=false
	scene.root.visible=false
	local.bound[stream.walls.get_instance_id()]=weakref(stream.walls)
	return {"stream":stream,"scene":scene,"lod":lod,"cell":cell,"empty":data.levels.is_empty(),
		"directory":base,"timings":data.get("timings_ms",[]),"bound":local.bound,
		"lighting":local,"path":path,"fog":data.get("fog",{}),"box":AABB(
			Vector3(data.start[0],data.start[1],data.start[2]),Vector3(data.size[0],data.size[1],data.size[2])) if data.has("start") else AABB(),
		"prepare_ms":(Time.get_ticks_usec()-started)*.001}


func remove(tile:Dictionary) -> void:
	var local=tile.lighting
	if lighting.nearby_lighting==local:
		lighting.nearby_lighting=null
	for node in [local.fog_view,local.medium_node]:
		if is_instance_valid(node):
			node.queue_free()
	for id in tile.bound:
		lighting.bound.erase(id)
	tile.stream.close()
	for group in tile.stream.resident.values():
		tile.stream.physics(group,false)
	for node in [tile.scene.root,tile.stream.root]:
		node.visible=false
		node.queue_free()


func activate(tile:Dictionary) -> void:
	var local=tile.lighting
	local.sun=lighting.sun
	local.camera=lighting.camera
	local.viewport=lighting.viewport
	local.climate=lighting.climate
	for ref in tile.bound.values():
		var mat=ref.get_ref()
		if mat:
			mat.set_shader_parameter("climate",lighting.climate)
			mat.set_shader_parameter("puddles",lighting.puddles)
			mat.set_shader_parameter("sun_power",lighting.sun.light_energy)
	if tile.fog.has("size"):
		if not local.volume(tile.path+"fog.rgba",tile.fog,tile.box,{}):
			failed[tile.cell]=true
		lighting.bound.merge(local.bound,true)


func display(tile:Dictionary,mode:int,terrain:bool,walls:bool,deco:bool) -> void:
	tile.stream.filter(terrain,walls)
	for mat in [tile.stream.terrain,tile.stream.walls]:
		mat.set_shader_parameter("display",mode)
	tile.scene.display(mode,terrain,walls,deco)


func tick(eye:Vector3,focus:Vector3,mode:int,terrain:bool,walls:bool,deco:bool) -> void:
	var pos:=eye if absf(eye.y-bounds.get_center().y)<bounds.size.y else focus
	var normalized:=(pos-bounds.position)/bounds.size
	var current:=Vector2i(floori(normalized.x),floori(normalized.z))
	lighting.nearby_lighting=null
	wanted.clear()
	var queue:=[]
	var key:=hash([mode,terrain,walls,deco])
	for x in range(current.x-1,current.x+2):
		for z in range(current.y-1,current.y+2):
			var cell:=Vector2i(x,z)
			if cell==Vector2i.ZERO:
				continue
			var center:=bounds.get_center()+Vector3(x,0,z)*bounds.size
			var dist:=Vector2(center.x-eye.x,center.z-eye.z).length()
			var target:=0 if cell==current else (1 if dist<bounds.size.x*1.35 else 2)
			wanted[cell]=target
			if failed.has(cell):
				continue
			if tiles.has(cell):
				var old=tiles[cell]
				if key!=visibility_mode:
					display(old,mode,terrain,walls,deco)
				var local=old.lighting
				if local.snow_marks and local.climate.y>0. and lighting.climate.y==0.:
					local.snow_marks.fill(Color.BLACK)
					local.grid_params.snow_marks.update(local.snow_marks)
				local.climate=lighting.climate
				if old.box.has_point(eye):
					lighting.nearby_lighting=local
				if is_instance_valid(local.fog_view):
					local.medium_node.visible=lighting.env.fog_enabled
					local.update_froxels()
				old.scene.refresh_lights(eye,lighting)
				if old.lod==target:
					continue
			var lod:=maxi(target,int(tiles[cell].lod)-1) if tiles.has(cell) else 2
			queue.append({"cell":cell,"lod":lod,"priority":dist+(2-lod)*bounds.size.x*3.})
	visibility_mode=key
	for cell in tiles.keys():
		if not wanted.has(cell):
			remove(tiles[cell])
			tiles.erase(cell)
	if not staging.is_empty():
		var stream=staging.stream
		var cell:Vector2i=staging.cell
		if not staging.empty:
			stream.request(0,eye,0.)
			stream.tick()
		if stream.failed or not wanted.has(cell):
			remove(staging)
			staging={}
		elif staging.empty or stream.active==0:
			display(staging,mode,terrain,walls,deco)
			if tiles.has(cell):
				remove(tiles[cell])
			if log_tiles:
				print("Tile ",cell," @ ",staging.lod," prepare_ms=",staging.prepare_ms," export_ms=",staging.timings," page_ms=",stream.uploads)
			tiles[cell]=staging
			activate(staging)
			if staging.box.has_point(eye):
				lighting.nearby_lighting=staging.lighting
			staging.scene.refresh_lights(eye,lighting)
			stream.root.visible=true
			staging.scene.root.visible=true
			if collision:
				for group in stream.resident.values():
					stream.physics(group,true)
			lighting.region_changed(AABB(bounds.position+Vector3(cell.x,0,cell.y)*bounds.size,bounds.size))
			staging={}
			loaded+=1
			if log_tiles:
				print("Attached ",cell," @ ",tiles[cell].lod)
		return
	if job.is_started():
		if job.is_alive():
			return
		var batch:Dictionary=job.wait_to_finish()
		if batch.is_empty():
			failed[request.cell]=true
			return
		directory=batch.directory
		if not wanted.has(request.cell):
			batch.stream.root.free()
			batch.scene.root.free()
			return
		timings.append([batch.prepare_ms,batch.timings])
		lighting.bound.merge(batch.bound,true)
		staging=batch
		root.add_child(staging.stream.root)
		root.add_child(staging.scene.root)
		return
	if queue.is_empty():
		return
	queue.sort_custom(func(a,b):return a.priority<b.priority)
	request=queue[0]
	var name:="%d_%d_%d/"%[request.cell.x,request.cell.y,request.lod]
	var path:=directory+name if directory!="" and FileAccess.file_exists(directory+name+"tile.json") else ""
	if job.start(prepare_tile.bind(request.cell,request.lod,path,lighting.high,lighting.shadows,lighting.indirect,
			lighting.climate,lighting.env.ambient_light_energy,lighting.sun.basis,lighting.sun.light_energy))!=OK:
		failed[request.cell]=true


func close() -> void:
	if job.is_started():
		var batch:Dictionary=job.wait_to_finish()
		if not batch.is_empty():
			batch.scene.root.free()
			batch.stream.root.free()
	if not staging.is_empty():
		staging.stream.close()
	for tile in tiles.values():
		tile.stream.close()


