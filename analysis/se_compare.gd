extends SceneTree

# Offline diagnostic for the local engraving-live recording. Never polls the game.
const CLIP := "res://.local/engraving-live.bin"
const OUT := "res://.local/finish-check/"
var viewer = preload("res://scripts/main.gd").new()
var perf := "--perf" in OS.get_cmdline_user_args()
var renderer := RenderingServer.get_current_rendering_method()


func _initialize() -> void:
	run.call_deferred()


func aim(eye: Vector3, yaw: float, pitch: float) -> void:
	viewer.camera_pivot.position = eye
	viewer.yaw = yaw
	viewer.pitch = pitch
	viewer.update_camera()
	viewer.update_lamps()
	while viewer.probes.remaining:
		viewer.probes.step()
	print("camera=", eye, " shadow distance=", viewer.lighting.distance,
		" lamps=", viewer.pool.size(), " inspection=", viewer.interior.visible,
		" below=", viewer.probes.below_cut)


func shot(tag: String) -> void:
	viewer.lighting.invalidate()
	for i in 32:
		viewer.update_camera()
		await RenderingServer.frame_post_draw
	var path := OUT + renderer + "-" + tag + ".png"
	var frame := root.get_texture().get_image()
	var result := frame.save_png(path)
	if result != OK:
		push_error(error_string(result))
		quit(1)
		return
	print(path, " ", frame.get_size())


func settle() -> void:
	viewer.update_lamps()
	while viewer.probes.remaining:
		viewer.probes.step()
	viewer.lighting.reflection_delay = 0
	viewer.lighting.reflection_dirty = true
	viewer.update_lamps()


func compare() -> void:
	var t = viewer.terrain
	await shot("steps")
	await shot("steps-repeat")
	if viewer.lighting.high:
		viewer.env.ssao_enabled = false
		await shot("steps-noao")
		viewer.env.ssao_enabled = true
	# Palette and body mask, retaining the original gain buffers.
	t.materials.set_calibrated(true)
	settle()
	await shot("steps-palette")
	t.materials.set_calibrated(false)
	viewer.set_rendering(true,false,false,false,true)
	for key in t.nodes.keys():
		t.publish(key,t.make_section(key),true)
	settle()
	await shot("steps-gain")
	viewer.set_rendering(true,true,false,false,true)
	settle()
	await shot("steps-edges")
	viewer.set_rendering(true,true,true,true,false)
	settle()
	await shot("steps-finish")
	print("bevel variants=", viewer.brushes.bevels.meshes.size())
	var target := Vector3(90.5,141.61,117.49)
	var side := Vector3(.80,.21,-.56).normalized()
	var original: Vector3 = viewer.sun.rotation_degrees
	viewer.sun.rotation_degrees = Vector3(-14,53,0)
	for d in [1,4,12]:
		aim(target+side*d,atan2(side.x,side.z),asin(side.y))
		await shot("grazing-"+str(d))
	viewer.sun.rotation_degrees = original
	aim(Vector3(87.4,141.44,83.25),-2.24,.052)
	await shot("field")
	aim(Vector3(100.5,139.39,85.5),-2.38,.12)
	await shot("hall")
	viewer.interior.visible = false
	await shot("hall-nospot")
	viewer.immersion = true
	settle()
	await shot("hall-immersive")
	viewer.inspect_room = true
	settle()
	await shot("hall-view-light")
	viewer.inspect_room = false
	# Only this offline scene owns the three synthetic fixtures. Use one
	# colour, range and power for direct emission and diffuse injection.
	viewer.probes.lamp_range = 4.6
	viewer.probes.lamp_power = .78
	viewer.probes.lamp_color = Color("#ffe1bd")
	for at in [Vector3(102.3,139.55,86.9), Vector3(107.4,139.55,90.6), Vector3(112.5,139.55,87.6)]:
		viewer.entities.emitters.append(at)
	viewer.set_rendering(true,true,true,true,true)
	settle()
	print("hall fixtures=",viewer.pool.size())
	for lamp in viewer.pool.values():
		lamp.omni_attenuation = .82
		lamp.light_size = .12 if viewer.lighting.high else 0.0
	for material in viewer.probes.materials:
		material.set_shader_parameter("smooth_samples",false)
	await shot("hall-nearest")
	for material in viewer.probes.materials:
		material.set_shader_parameter("smooth_samples",true)
	await shot("hall-smooth")
	viewer.set_rendering(true,true,true,true,false)
	settle()
	await shot("hall-shaded")
	await shot("hall-repeat")


func benchmark(eye: Vector3, dir: Vector3) -> void:
	var rid := root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(rid,true)
	var size := Vector2i(root.get_texture().get_size())
	if size != Vector2i(3840,2160):
		push_error("Expected 3840 x 2160, got " + str(size))
		quit(1)
		return
	var report := {"renderer":renderer,"device":RenderingServer.get_video_adapter_name(),
		"size":[size.x,size.y],"blocks":viewer.terrain.nodes.size(),"frames":[]}
	var previous := Time.get_ticks_usec()
	for i in range(-64,240):
		var phase := i*TAU/120.0
		viewer.camera_pivot.position = eye+Vector3(.95*sin(phase),.24*cos(phase),.68*sin(phase*.5))
		viewer.yaw = atan2(-dir.x,-dir.z)+.39*sin(phase+.8)
		viewer.pitch = -asin(dir.y)+.18*cos(phase)
		viewer.update_camera()
		if i%12 == 0:
			viewer.update_lamps()
		else:
			viewer.update_interior()
		viewer.probes.step()
		viewer.entities.move(1./60.)
		await RenderingServer.frame_post_draw
		var now := Time.get_ticks_usec()
		if i >= 0:
			report.frames.append([float(now-previous)/1000.0,
				RenderingServer.viewport_get_measured_render_time_cpu(rid),
				RenderingServer.viewport_get_measured_render_time_gpu(rid),
				RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
				RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)])
		previous = now
	var profile := "classic" if "--classic" in OS.get_cmdline_user_args() else "current"
	var file := FileAccess.open(OUT+renderer+"-"+profile+".json",FileAccess.WRITE)
	file.store_string(JSON.stringify(report))
	file.close()
	print("benchmark ",profile," ",size," sample ",report.frames[100])


func run() -> void:
	if not FileAccess.file_exists(CLIP) or DisplayServer.get_name() == "headless":
		push_error("离线渲染需要 .local/engraving-live.bin 与可用的 GPU")
		quit(1)
		return
	if FileAccess.get_sha256(CLIP) != "272fcd60dfa508340c54c4dae3161ff2d9c0136bfcc2eef6676e7f4f7ece322e":
		push_error("录制与固定机位及试验笔刷不匹配")
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT))
	root.mode = Window.MODE_WINDOWED
	root.size = Vector2i(3840,2160) if perf else Vector2i(1280,720)
	root.content_scale_size = root.size
	root.add_child(viewer)
	viewer.set_process(false)
	viewer.set_process_unhandled_input(false)
	viewer.hud.visible = false
	if not viewer.ready_assets:
		push_error(viewer.offline)
		quit(1)
		return
	if not perf:
		viewer.set_rendering(false,false,false,false,true)
	var f := FileAccess.open(CLIP, FileAccess.READ)
	while f.get_position() < f.get_length():
		var length := f.get_32()
		var kind := f.get_8()
		viewer.packet(kind, f.get_buffer(length - 1))
	f.close()
	var terrain = viewer.terrain
	terrain.engravings.refresh(terrain, viewer.entities.catalog, viewer.dims)
	terrain.vegetation.material.set_shader_parameter("wind_time", 0.0)
	viewer.mode = 0
	viewer.camera.fov = viewer.Tour.FOV
	viewer.size = 1.5
	viewer.set_level(viewer.dims.z - 1)
	for k in terrain.blocks:
		if k.x >= 3 and k.x <= 8 and k.y >= 3 and k.y <= 9 and k.z >= 137:
			terrain.publish(k, terrain.make_section(k), true)
	for i in 60:
		viewer.entities.move(1.0 / 60)
	print("materials=", terrain.materials.entries.size(), " blocks=", terrain.nodes.size())
	var clay: Dictionary = terrain.material_at(90, 117, 141)
	if clay.get("source") != "CLAYSTONE":
		push_error("本例需要含黏土岩楼梯的录制")
		quit(1)
		return
	print("stair=", clay, " hall=",terrain.material_at(100, 85, 139))
	var eye := Vector3(91.94, 142.78, 115.9)
	var dir := (Vector3(90.5, 141.61, 117.49) - eye).normalized()
	aim(eye, atan2(-dir.x, -dir.z), -asin(dir.y))
	# Allow the first reflection and shadow atlas to settle before the A/A pair.
	for i in 112:
		viewer.update_camera()
		await RenderingServer.frame_post_draw
	if perf:
		await benchmark(eye,dir)
	else:
		await compare()
	viewer.free()
	quit()
