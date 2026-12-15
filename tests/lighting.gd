extends SceneTree

const Viewer=preload("res://scripts/main.gd")
var viewer := Viewer.new()
var ground := PackedInt32Array()
var ceiling := PackedInt32Array()
var wall := 0
var floor_tile := 0
var section:Node3D
var door:Node3D
var failures := 0
var data := {}
var capture := false


func _initialize() -> void:
	run.call_deferred()


func check(ok:bool,label:String) -> void:
	if not ok:
		push_error(label)
		failures+=1


func tile(shape:String) -> int:
	for i in viewer.brushes.tiles.size():
		var info:Array=viewer.brushes.tiles[i]
		if info[0]==shape and info[1]=="STONE" and info[2] in ["","NORMAL"]:
			return i
	return 0


func room_luma(label: String) -> float:
	for i in 10:
		await RenderingServer.frame_post_draw
	var img := root.get_texture().get_image()
	var size := img.get_size()
	var patch := img.get_region(Rect2i(size.x*4/10,size.y*6/10,size.x/5,size.y/5))
	patch.resize(1,1,Image.INTERPOLATE_LANCZOS)
	var tag := "unshadowed" if not viewer.lighting.shadows else ("indirect" if viewer.lighting.indirect else "direct")
	img.save_png("res://.local/preview/room-"+tag+"-"+label+".png")
	return patch.get_pixel(0,0).get_luminance()


func measure(label:String,opening:bool,leaf:bool) -> void:
	var p := Vector3i(8,6,0)
	viewer.entities.details.clear()
	viewer.entities.objects.clear()
	if is_instance_valid(door):
		door.queue_free()
	if leaf:
		viewer.entities.details[p]=[1,1,0 if opening else 16]
		viewer.entities.objects[p]="building_door"
		var batch=preload("res://scripts/batch.gd").new(viewer.brushes)
		batch.offset=Vector3(8.5,0,6.5)
		viewer.entities.building(batch,"door",Vector2.ONE,0,0 if opening else 16,p)
		door=batch.make()
		viewer.add_child(door)
	ground[6*16+8]=floor_tile if leaf or opening else wall
	viewer.terrain.blocks[Vector3i.ZERO]=ground
	viewer.terrain.changes[Vector3i.ZERO]=true
	if is_instance_valid(section):
		section.queue_free()
	section=viewer.terrain.make_section(Vector3i.ZERO)
	viewer.terrain.root.add_child(section)
	viewer.update_lamps()
	var probes=viewer.probes
	var idx:int=probes.local_index(Vector3i(8,0,7))
	var series := []
	while probes.remaining:
		probes.step()
		series.append(probes.field[4*idx])
	var lit:bool=probes.clear_line(Vector3(8.5,.3,7.5),Vector3(8.5,.3,5.5))
	check(lit==opening,label+" blocked ray")
	var luma:=0.0
	if capture:
		luma=await room_luma(label)
	data[label]={"probe":series.back(),"steps":series.size(),"luma":luma}
	print(label," ",data[label])


func bounce_color(color:Vector3) -> Vector3:
	var probes=viewer.probes
	for mat in viewer.brushes.assets.diffuse:
		probes.tint[mat]=color
	probes.dirty=true
	viewer.update_lamps()
	while probes.remaining:
		probes.step()
	var idx:int=probes.local_index(Vector3i(7,0,7))*4
	return Vector3(probes.field[idx],probes.field[idx+1],probes.field[idx+2])


func check_free_camera() -> void:
	# Keep the cut five floors above a roofed room, just as in free flight.
	var probes = viewer.probes
	var fill := viewer.interior
	var eye := viewer.camera_pivot.position
	var local := Vector3(8.5,.4,7.5)
	var upstairs := Vector3(9.5,1.4,9.5)
	viewer.entities.emitters = [local, upstairs]
	viewer.immersion = false
	viewer.dims.z = 6
	viewer.set_level(5)
	check(probes.origin.y == -1 and viewer.level == 5, "Probe grid stayed at the cut")
	check(viewer.pool.has(local) and not viewer.pool.has(upstairs), "Lamp selection across ceiling")
	check(probes.sources[probes.local_index(Vector3i(8,0,7))*4] == 144, "Missing local bounce seed")
	check(fill.visible == viewer.lighting.indirect, "Covered floor fill")
	check(fill.shadow_enabled == viewer.lighting.shadows, "Viewer shadow setting")
	if fill.visible:
		var mask := fill.light_cull_mask
		check(mask == fill.shadow_caster_mask and mask == viewer.InteriorLight.storey_mask(0), "Wrong fill layer")
		for part in section.find_children("*","GeometryInstance3D",true,false):
			check((part.layers & mask) != 0, "Floor not receiving fill")
		var unit := PackedByteArray()
		unit.resize(16)
		unit.encode_u16(10,1)
		for z in [0,1,0]:
			unit.encode_u16(8,z)
			viewer.entities.receive_units(unit)
			var actor: Node3D = viewer.entities.actors[0].node
			var parts := actor.find_children("*","GeometryInstance3D",true,false)
			check(not parts.is_empty() and ((parts[0].layers & mask) != 0) == (z == 0), "Actor changed storey")
	viewer.camera_pivot.position = eye + Vector3.UP
	viewer.update_lamps()
	check(probes.origin.y == 0 and not fill.visible, "Open sky kept room light")
	viewer.camera_pivot.position = eye
	viewer.entities.emitters = []
	if capture and viewer.lighting.indirect and viewer.lighting.shadows:
		# The upper floor is normally streamed in. Build it here for the frame check.
		var slab: Node3D = viewer.terrain.make_section(Vector3i(0,0,1))
		viewer.terrain.root.add_child(slab)
		viewer.update_lamps()
		while probes.remaining:
			probes.step()
		var normal := await room_luma("covered")
		viewer.immersion = true
		viewer.update_lamps()
		var dim := await room_luma("immersive")
		print("Covered room ", normal, " / immersive ", dim)
		check(normal > dim + .02, "Covered room lost viewer fill")
		slab.queue_free()
	viewer.immersion = true
	viewer.update_lamps()
	check(not fill.visible and probes.roof.multimesh.instance_count == 0, "Visible roof duplicated in immersion")
	viewer.immersion = false
	viewer.set_level(0)
	check(not fill.visible and not probes.below_cut, "Cutaway kept room lighting")
	viewer.entities.emitters = [local, upstairs]
	viewer.mode = 1
	viewer.set_level(5)
	check(probes.origin.y == 4 and not fill.visible and viewer.pool.is_empty(), "Single floor followed a hidden room")


func run() -> void:
	root.add_child(viewer)
	viewer.set_process(false)
	viewer.hud.visible=false
	viewer.dims=Vector3i(16,16,3)
	viewer.immersion=true
	viewer.set_level(0)
	viewer.pitch=.16
	viewer.yaw=0
	viewer.frame_point(Vector3(8.5,.35,7.65),1.8)
	viewer.update_camera()
	capture=DisplayServer.get_name()!="headless"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://.local/preview"))
	wall=tile("WALL")
	floor_tile=tile("FLOOR")
	check(wall>0 and floor_tile>0,"tile dictionary")
	ground.resize(256)
	ground.fill(floor_tile)
	ceiling.resize(256)
	for z in range(6,12):
		for x in range(6,11):
			ceiling[z*16+x]=floor_tile
			if x in [6,10] or z in [6,11]:
				ground[z*16+x]=wall
	viewer.terrain.blocks[Vector3i(0,0,1)]=ceiling
	viewer.entities.emitters=[Vector3(8.5,.46,5.45)]
	await measure("closed",false,true)
	await measure("open",true,true)
	await measure("sealed",false,false)
	await measure("dug",true,false)
	await measure("resealed",false,false)
	check(data.open.probe>data.closed.probe,"door did not transmit bounce")
	check(data.dug.probe>data.sealed.probe and data.sealed.probe==data.resealed.probe,"wall did not invalidate")
	if capture and viewer.lighting.shadows:
		check(data.dug.luma>data.resealed.luma,"frame did not brighten")
	ground[6*16+8]=floor_tile
	viewer.terrain.blocks[Vector3i.ZERO]=ground
	var red:=bounce_color(Vector3.RIGHT)
	var white:=bounce_color(Vector3.ONE)
	var metal:=bounce_color(Vector3.ZERO)
	check(white.y>red.y and red.x>metal.x,"material-dependent response")
	viewer.entities.emitters=[]
	var dark:=bounce_color(Vector3.ZERO)
	check(dark.x<metal.x and viewer.probes.last_invalidation<viewer.probes.CELLS,"lamp off and local invalidation")
	print("Wall samples ",red," / ",white," / ",metal," / ",dark," invalidated ",viewer.probes.last_invalidation)
	await check_free_camera()
	print("Room checks failed: ",failures)
	quit(int(failures>0))
