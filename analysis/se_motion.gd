extends "res://analysis/se_rooms.gd"

# A flat 16 x 16 test bed. The two halves go through the real instance and
# continuous density pipelines, with one shared limestone ID.
func test_bed() -> void:
	var slab := find_tile("FLOOR")
	var stone := 0
	for i in viewer.brushes.tiles.size():
		var tile: Array = viewer.brushes.tiles[i]
		if tile[0] == "FLOOR" and tile[1] == "STONE" and tile[2] == "NORMAL":
			stone = i
			break
	verify(slab > 0 and stone > 0,"Missing floor fixture")
	var packet := PackedByteArray()
	packet.resize(1542)
	for i in 256:
		packet.encode_u32(6+4*i,slab if (i%16)<8 else stone)
		packet.encode_u16(1030+2*i,1)
	viewer.packet(68,packet)
	viewer.terrain.publish(Vector3i.ZERO,viewer.terrain.make_section(Vector3i.ZERO),true)
	aim(Vector3(8,.45,8),0,PI/2)
	settle()


func pan(height: float) -> void:
	var pixel := height * tan(deg_to_rad(viewer.camera.fov*.5))/360.
	# Leave the light field and sun fixed over the sample bed. Each pixel
	# traversed on its plane at y=0 corresponds to exactly 'pixel' tiles.
	for i in range(-32,16):
		viewer.camera_pivot.position = Vector3(8+maxi(i,0)*pixel,height,8)
		viewer.update_camera()
		await RenderingServer.frame_post_draw
		if i>=0 and i%5==0:
			var tag := "-pan-%d-%d.png" % [int(height),i]
			verify(root.get_texture().get_image().save_png(OUT+renderer+tag) == OK, "Pan write failed")


func crossing() -> void:
	door(false)
	viewer.terrain.update_building_tiles(viewer.entities.details,viewer.entities.objects)
	room(true)
	make_actor()
	actor.rotation.y = PI
	viewer.entities.emitters = [Vector3(9.28,.51,6.44)]
	for i in range(-32,81):
		actor.position = Vector3(8.5,0,2.5+.05*maxi(0,i))
		var eye := actor.position+Vector3(-.10,.34,-.64)
		var ray := (actor.position+Vector3.UP*.26-eye).normalized()
		viewer.camera_pivot.position = eye
		viewer.yaw = atan2(-ray.x,-ray.z)
		viewer.pitch = -asin(ray.y)
		viewer.update_camera()
		if i%8==0:
			viewer.update_lamps()
		viewer.probes.step()
		await RenderingServer.frame_post_draw
		if i>=0 and i%20==0:
			var tag := "-crossing-%d.png" % i
			verify(root.get_texture().get_image().save_png(OUT+renderer+tag)==OK,"Crossing write failed")


func run() -> void:
	if DisplayServer.get_name() == "headless":
		quit(1)
		return
	prepare_scene()
	test_bed()
	for height in [2.,26.,64.]:
		await pan(height)
	await crossing()
	print("Motion controls failed: ",failures)
	viewer.free()
	quit(int(failures>0))
