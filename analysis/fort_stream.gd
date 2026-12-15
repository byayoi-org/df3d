extends SceneTree

# Feed the production packet handler a byte-for-byte recording. No test tiles,
# artificial lamps, object overrides or changes to the running game.
var viewer=preload("res://scripts/main.gd").new()
var report:={}
var failed:=false
const LOCAL:="res://.local/audit/"


func _initialize() -> void:
	run.call_deferred()


func check(condition:bool,message:String) -> void:
	if not condition:
		push_error(message)
		failed=true


func load_snapshot() -> bool:
	var meta=JSON.parse_string(FileAccess.get_file_as_string(LOCAL+"df-live.json"))
	if not meta is Dictionary or meta.path.get_file()!=meta.path:
		return false
	var path:String=LOCAL+meta.path
	if FileAccess.get_sha256(path)!=meta.sha256:
		return false
	var file:=FileAccess.open(path,FileAccess.READ)
	var packets:={}
	while file.get_position()<file.get_length():
		var size:=file.get_32()
		if size<1 or file.get_position()+size>file.get_length():
			return false
		var kind:=file.get_8()
		var tag:=String.chr(kind)
		packets[tag]=packets.get(tag,0)+1
		viewer.packet(kind,file.get_buffer(size-1))
	if viewer.pid!=int(meta.pid) or viewer.block_updates<1 or viewer.entities.building_count<1:
		return false
	for key in meta.packets:
		if int(meta.packets[key])!=packets.get(key):
			return false
	report={"snapshot":meta,"blocks":viewer.terrain.blocks.size(),"buildings":viewer.entities.building_count,
		"items":viewer.entities.item_count,"lights_from_buildings":viewer.entities.emitters.size(),
		"renderer":RenderingServer.get_current_rendering_method(),"views":[]}
	return true


func focus(point:Vector3,span:float) -> void:
	viewer.pitch=.77
	viewer.yaw=.12
	viewer.frame_point(point,span)
	viewer.set_level(floori(point.y))
	viewer.update_camera()


func probes_at(point:Vector3,span:float) -> Dictionary:
	focus(point,span)
	var probes=viewer.probes
	var immediate:int=viewer.pool.size()
	viewer.update_lamps()
	while probes.remaining:
		probes.step()
	var direct:=[]
	var seeded:=[]
	var shadow:=0
	var ceiling:=0
	var exposed:=0
	var sources:=0
	for pos:Vector3 in viewer.entities.emitters:
		if pos.y>=viewer.level and pos.y<viewer.level+1 and probes.accepts_lamp(pos):
			sources+=1
	for pos:Vector3 in viewer.pool:
		var lamp:OmniLight3D=viewer.pool[pos]
		if lamp.visible:
			direct.append([pos.x,pos.z,pos.y])
			shadow+=int(lamp.shadow_enabled)
	for i in probes.CELLS:
		if probes.sources[i*4]==144:
			var tile:Vector3i=probes.origin+Vector3i(i%64,i/4096,(i/64)%64)
			seeded.append([tile.x,tile.z,tile.y])
			for delta in [1,-1,64,-64]:
				var j:int=probes.neighbour(i,delta)
				if j<0 or probes.field[4*j]<=probes.sources[4*j] or probes.sources[4*j]==144:
					continue
				if probes.sources[4*j+3]==255:
					exposed+=1
				else:
					ceiling+=1
			var match_lamp:=false
			for p:Vector3 in viewer.pool:
				if Vector3i(p.floor())==tile and viewer.pool[p].visible:
					match_lamp=true
			check(match_lamp,"Indirect light from hidden source")
	var limit:=8 if viewer.lighting.high else 4
	check(immediate<=limit and direct.size()<=limit and direct.size()==seeded.size() and shadow==direct.size(),"Budget mismatch")
	var open_samples:=[]
	var peak:=0
	var peak_position:=[]
	for i in range(probes.AREA,probes.AREA*2):
		if probes.sources[4*i+3]!=255 or probes.sources[4*i]==144:
			continue
		var level_value:int=probes.field[4*i]
		if level_value<=30:
			continue
		var q:Vector3i=probes.origin+Vector3i(i%64,1,(i/64)%64)
		var raw:int=viewer.terrain.get_cell(q.x,q.z,q.y)
		if not raw:
			continue
		open_samples.append(q)
		if level_value>peak:
			peak=level_value
			peak_position=[q.x,q.z,q.y]
	return {"open_lit_tiles":open_samples.size(),"peak_open_red":peak,"peak_open_at":peak_position,
		"layer":viewer.level,"eligible_buildings":sources,"immediate":immediate,
		"direct":direct,"shadow":shadow,"seeds":seeded,"bright_open_neighbours":exposed,
		"bright_sheltered_neighbours":ceiling,"roof_boxes":probes.roof.multimesh.instance_count}


func audit_doors() -> void:
	var probes=viewer.probes
	var doors:=[]
	for p:Vector3i in viewer.entities.objects:
		if viewer.entities.objects[p]!="building_door" or p.z!=viewer.level:
			continue
		var at:=Vector3i(p.x,p.z,p.y)
		var idx:int=probes.local_index(at)
		if idx<0 or viewer.entities.details[p][1]<=0:
			continue
		var closed:bool=(viewer.entities.details[p][2]&16)!=0
		var center:=Vector3(at)+Vector3(.5,.45,.5)
		var valid:=false
		for dir:Vector3 in [Vector3.RIGHT,Vector3.BACK]:
			var a:=center-dir
			var b:=center+dir
			if not probes.accepts_lamp(a) or not probes.accepts_lamp(b):
				continue
			var passable:bool=probes.clear_line(a,b) and probes.clear_line(b,a)
			check(passable!=closed,"Door ray mismatch at "+str(p))
			valid=true
			break
		if valid:
			doors.append({"id":viewer.entities.details[p][0],"at":[p.x,p.y,p.z],"closed":closed})
	var open_doors:=doors.filter(func(d):return not d.closed)
	report.doors={"tested":doors.size(),"open":open_doors,"closed":doors.size()-open_doors.size()}
	var checked:=0
	for i in range(probes.AREA,probes.AREA*2):
		if probes.occupancy[i]&probes.CLOSED or probes.occupancy[i+probes.AREA]&probes.CLOSED:
			continue
		if not probes.occupancy[i+probes.AREA]&probes.SLAB:
			continue
		var base:=Vector3(probes.origin)+Vector3((i%64)+.5,1.45,((i/64)%64)+.5)
		check(not probes.clear_line(base,base+Vector3.UP) and not probes.clear_line(base+Vector3.UP,base),"Thin floor leak")
		checked+=1
	report.upper_floors=checked


func wind_frame(phase:float) -> Image:
	viewer.terrain.vegetation.material.set_shader_parameter("wind_time",phase)
	for mat in viewer.brushes.assets.props.values():
		mat.set_shader_parameter("wind_time",phase)
	for i in 15:
		await RenderingServer.frame_post_draw
	var image:=root.get_texture().get_image()
	image.resize(768,432,Image.INTERPOLATE_BILINEAR)
	return image


func pixel_change(a:Image,b:Image) -> int:
	var changed:=0
	for y in a.get_height():
		for x in a.get_width():
			var delta:=a.get_pixel(x,y)-b.get_pixel(x,y)
			changed+=int(maxf(absf(delta.r),maxf(absf(delta.g),absf(delta.b)))>.04)
	return changed


func draw(name:String,point:Vector3,span:float) -> void:
	focus(point,span)
	var idle:=0
	var terrain=viewer.terrain
	for t in 700:
		terrain.rebuild(viewer.view_center(),viewer.low,viewer.level,span*.8)
		if terrain.pending.is_empty() and terrain.surface.task<0:
			idle+=1
		else:
			idle=0
		if idle>=3:
			break
		await process_frame
	check(idle>=3,"Geometry never finished")
	report.views.append(probes_at(point,span))
	if DisplayServer.get_name()=="headless":
		return
	for i in 24:
		viewer.update_camera()
		await RenderingServer.frame_post_draw
	var renderer:=RenderingServer.get_current_rendering_method()
	var path:="res://.local/preview/fort-"+renderer+"-"+name+".png"
	check(root.get_texture().get_image().save_png(path)==OK,"Cannot write fort image")
	if name=="doors":
		viewer.immersion=false
		viewer.update_lamps()
		while viewer.probes.remaining:
			viewer.probes.step()
		for i in 18:
			await RenderingServer.frame_post_draw
		check(root.get_texture().get_image().save_png(path.replace("-doors","-section"))==OK,"Cannot write section image")
		viewer.immersion=true
	elif name=="surface":
		var a:Image=await wind_frame(0.)
		var b:Image=await wind_frame(0.)
		var c:Image=await wind_frame(1.8)
		report.wind={"size":[768,432],"repeat":pixel_change(a,b),"moved":pixel_change(b,c)}
		viewer.terrain.vegetation.material.set_shader_parameter("wind_time",-1.)
		for mat in viewer.brushes.assets.props.values():
			mat.set_shader_parameter("wind_time",-1.)
	elif name=="water":
		var amount:=0
		var trees:=0
		for x in range(63,83):
			for z in range(29,49):
				var code:int=terrain.get_cell(x,z,116)
				amount+=int((code>>16&7)>0 and not code&(1<<19))
				trees+=int(viewer.brushes.tiles[code&65535][1]=="TREE")
		report.water={"wet":amount,"tree_cells":trees,"box":[63,29,116,20,20]}


func probe_state(budget:int) -> PackedByteArray:
	viewer.lamp_limit=budget
	viewer.update_lamps()
	while viewer.probes.remaining:
		viewer.probes.step()
	return viewer.probes.field.duplicate()


func single_light() -> void:
	# Only the renderer budget changes. Choose one of the captured building sources.
	var lights:=[]
	for p:Vector3 in viewer.entities.emitters:
		if floori(p.y)==132:
			lights.append(p)
	lights.sort_custom(func(a,b):return a.z<b.z)
	if lights.is_empty():
		return
	focus(lights[0],7.)
	var baseline:=probe_state(0)
	var on:=probe_state(1)
	check(viewer.pool.size()==1,"Expected a single visible building light")
	if viewer.pool.size()!=1:
		return
	var lamp:Vector3=viewer.pool.keys()[0]
	check(lamp in viewer.entities.emitters,"Lamp missing from recorded buildings")
	var off:=probe_state(0)
	var affected:int=viewer.probes.last_invalidation
	var count:=0
	var best:={}
	var maximum:=0
	var nearest:=INF
	for i in range(4096,8192):
		if on[4*i+3]!=255 or on[4*i]<=baseline[4*i]:
			continue
		var q:Vector3i=viewer.probes.origin+Vector3i(i%64,1,(i/64)%64)
		if not viewer.terrain.get_cell(q.x,q.z,q.y):
			continue
		count+=1
		var dist:=Vector3(q).distance_to(lamp.floor())
		if dist<nearest or (dist==nearest and on[4*i]>maximum):
			nearest=dist
			maximum=on[4*i]
			best={"tile":[q.x,q.z,q.y],"tile_distance":dist,"red":[baseline[4*i],on[4*i],off[4*i]],
				"sky":[baseline[4*i+3],on[4*i+3],off[4*i+3]]}
	check(baseline==off and count>0 and affected<viewer.probes.CELLS,"Single-source update on real surface")
	report.single={"source":[lamp.x,lamp.z,lamp.y],"open_tiles":count,"nearest":best,
		"invalidated":affected,"restored":baseline==off}
	viewer.lamp_limit=-1


func run() -> void:
	root.add_child(viewer)
	viewer.set_process(false)
	viewer.hud.visible=false
	viewer.immersion=true
	viewer.mode=1
	if not viewer.ready_assets or not load_snapshot():
		push_error("Run analysis/capture_fort.py against the live collector first")
		quit(1)
		return
	viewer.mode=1
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://.local/preview"))
	await draw("foundry",Vector3(109,124.42,102),29.)
	await draw("doors",Vector3(113,123.42,115),21.)
	audit_doors()
	await draw("surface",Vector3(95,132.4,105),29.)
	await draw("water",Vector3(73,116.4,39),20.)
	single_light()
	print(JSON.stringify(report))
	quit(int(failed))
