extends "res://analysis/se_compare.gd"

# Synthetic, deterministic room for controls not present in the replay.
const DOOR := Vector3i(8,4,0)
const LIGHT := Vector3(8.5,.46,3.7)
var leaf: Node3D
var actor: Node3D
var failures := 0
var results := {}


func find_tile(shape: String) -> int:
	for i in viewer.brushes.tiles.size():
		var info: Array = viewer.brushes.tiles[i]
		if info[0] == shape and info[1] == "CONSTRUCTION":
			return i
	return 0


func room(roof: bool, stairs := false, folded := false) -> void:
	var floor_id := find_tile("FLOOR")
	var wall := find_tile("WALL")
	for z in 2:
		var key := Vector3i(0,0,z)
		var packet := PackedByteArray()
		packet.resize(1542)
		packet.encode_u16(4,z)
		for y in range(1,15):
			for x in range(1,15):
				if z and (not roof or x<4 or x>12 or y<4 or y>12):
					continue
				var id := floor_id
				if z == 0:
					if x >= 4 and x <= 12 and y >= 4 and y <= 12 and (x in [4,12] or y in [4,12]):
						id = wall
					if x == 8 and y == 4:
						id = floor_id
					if x == 10 and y == 7:
						id = wall
				if stairs and x == 6 and y == 8:
					id = find_tile("STAIR_UP" if z == 0 else "STAIR_DOWN")
				if folded and ((x in [5,7] and y==8) or (x==6 and y==9)):
					id = wall
				var idx := x + 16*y
				packet.encode_u32(6+4*idx,id)
				packet.encode_u16(1030+2*idx,1)
		viewer.packet(68,packet)
	for key in viewer.terrain.blocks:
		viewer.terrain.publish(key,viewer.terrain.make_section(key),true)


func door(closed: bool) -> void:
	if is_instance_valid(leaf):
		leaf.free()
	viewer.entities.details[DOOR] = [1,1,16 if closed else 0]
	viewer.entities.objects[DOOR] = "building_door"
	var b = viewer.terrain.Batch.new(viewer.brushes)
	b.offset = Vector3(8.5,0,4.5)
	viewer.entities.building(b,"door",Vector2.ONE,0,16 if closed else 0,DOOR)
	leaf = b.make()
	viewer.InteriorLight.assign_storey(leaf,0)
	viewer.add_child(leaf)


func garment(kind: String, part: String, fabric: String, color: int) -> Dictionary:
	return {"id":1,"type":kind,"part":part,"material":fabric,"base":color,"layer":1,
		"upper":1,"lower":1,"dye":-1,"quality":3,"wear":0,"cover":-1,"bands":-1,
		"cloth_quality":3,"thread_quality":1,"dye_quality":1,"mat_type":0}


func capture(tag: String, eye: Vector3, target: Vector3) -> void:
	var ray := (target-eye).normalized()
	aim(eye,atan2(-ray.x,-ray.z),-asin(ray.y))
	settle()
	await shot(tag)
	var img := root.get_texture().get_image()
	var luminance := 0.0
	var count := 0
	for y in range(180,620,4):
		for x in range(300,980,4):
			luminance += img.get_pixel(x,y).get_luminance()
			count += 1
	var p = viewer.probes
	var i: int = p.local_index(Vector3i(8,0,6))
	results[tag] = {"y":luminance*255.0/count, "probe":p.field[4*i],"sky":p.field[4*i+3],
		"anchor":str(viewer.lighting.reflection_anchor),"level":viewer.lighting_level()}
	print(tag, " ", results[tag])


func verify(ok: bool, message: String) -> void:
	if not ok:
		push_error(message)
		failures += 1


func make_actor() -> void:
	var look := {"hair_color":0x572812,"hair":Vector2i(1,175),"skin":0xd99766,"iris":0x508291,
		"worn":[garment("ITEM_ARMOR_MAIL_SHIRT","UB","IRON",0xb2b9c0),
		garment("ITEM_PANTS_PANTS","LB","THREAD",0x324863),
		garment("ITEM_GLOVES_GLOVES","LH","LEATHER",0x8b5033)]}
	actor = viewer.brushes.resident.make(true,look)
	viewer.add_child(actor)


func prepare_scene() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT))
	root.mode = Window.MODE_WINDOWED
	root.size = Vector2i(1280,720)
	root.content_scale_size = root.size
	root.add_child(viewer)
	viewer.set_process(false)
	viewer.set_process_unhandled_input(false)
	viewer.hud.visible = false
	if viewer.lighting.automatic or viewer.lighting.wide_enabled:
		renderer += "-optional"
	viewer.dims = Vector3i(16,16,3)
	viewer.pid = 1
	viewer.immersion = true
	viewer.camera.fov = viewer.Tour.FOV
	viewer.size = 1.5
	viewer.frame_offset = Vector3.ZERO
	viewer.set_level(2)
	viewer.terrain.materials.entries[1] = viewer.terrain.Materials.resolve(1,9,0xcccccc,"","LIMESTONE")
	viewer.terrain.materials.paint(viewer.terrain.materials.entries[1])
	viewer.terrain.materials.texture.update(viewer.terrain.materials.image)


func run() -> void:
	if DisplayServer.get_name() == "headless":
		quit(1)
		return
	prepare_scene()
	door(true)
	viewer.terrain.update_building_tiles(viewer.entities.details,viewer.entities.objects)
	room(true)
	viewer.entities.emitters = [LIGHT]
	var eye := Vector3(8.5,.4,7.8)
	var target := Vector3(8.5,.2,5.5)
	await capture("closed",eye,target)
	door(false)
	await capture("open",eye,target)
	door(true)
	await capture("resealed",eye,target)
	verify(results.open.y > results.closed.y + 3.0 and results.resealed.y <= results.closed.y+1.5,"Door leakage")
	verify(results.closed.y<2.0, "Direct light above door")
	verify(results.closed.probe == 0 and results.open.probe > 0 and results.resealed.probe == 0,"Probe closure")
	viewer.entities.emitters = []
	room(false)
	await capture("unroofed",eye,target)
	verify(results.unroofed.sky == 255 and results.unroofed.y > results.resealed.y + 4.0,"Skylight")
	make_actor()
	actor.position = Vector3(8.5,0,8.5)
	target = actor.position + Vector3.UP*.26
	await capture("resident-sun",target+Vector3(.10,.08,.64),target)
	await capture("resident-turn",target+Vector3(-.43,.08,.48),target)
	room(true,true)
	viewer.entities.emitters = [Vector3(9.34,.51,8.97)]
	await capture("resident-shade",target+Vector3(.10,.08,.64),target)
	var lamp: Vector3 = viewer.entities.emitters[0]
	for i in 4:
		var pillar := Vector3(10.5,.42,7.5)
		var position := pillar + Vector3(1.32,0,0).rotated(Vector3.UP,PI*.5*i)
		await capture("column-"+str(i),position,pillar)
		verify(viewer.pool.has(lamp) and viewer.pool[lamp].position==lamp,"Drifting emitter")
	await capture("stairs-upper",Vector3(6.5,1.51,8.91),Vector3(6.5,.6,8.4))
	await capture("stairs-lower",Vector3(6.5,.51,7.08),Vector3(6.5,.37,8.5))
	verify(results["stairs-upper"].level == 1 and results["stairs-lower"].level == 0,"Wrong storey")
	verify(results["stairs-lower"].anchor != results["stairs-upper"].anchor,"Capture did not follow level")
	room(true,true,true)
	var plan = viewer.terrain.Stairs.layout(viewer.terrain,Vector3i(6,8,0),"STAIR_UP")
	verify(plan.folded, "Missing switchback fixture")
	await capture("switchback-upper",Vector3(6.5,1.54,8.10),Vector3(6.5,.65,8.65))
	await capture("switchback-lower",Vector3(6.5,.44,7.37),Vector3(6.5,.32,8.5))
	var file := FileAccess.open(OUT+renderer+"-rooms.json",FileAccess.WRITE)
	file.store_string(JSON.stringify({"views":results,"failures":failures},"  "))
	file.close()
	print("Room controls failed: ",failures)
	viewer.free()
	quit(int(failures>0))
