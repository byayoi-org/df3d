extends "res://scripts/world.gd"

var cpu := []
var gpu := []
var frame_times := []
var vram := 0
var previous := 0
var frame := 0
var stage := 0
var initial := 0
var stages := []
var consecutive := 0


func start() -> void:
	await super.start()
	mode=1
	RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(),true)
	stages=[[0,0,0,240],[0,-24,-24,44],[0,24,-24,44],[0,24,24,44],[0,-24,24,44],
			[1,0,0,410],[2,0,0,850],[1,0,0,410],[0,0,0,240]]


func metrics(values:Array) -> Array:
	if not values:
		return []
	values.sort()
	return [snappedf(values[values.size()/2],.001),snappedf(values[ceili(values.size()*.95)-1],.001)]


func _process(_delta:float) -> bool:
	if not ready:
		return false
	var now := Time.get_ticks_usec()
	var rid := root.get_viewport_rid()
	if frame>12:
		cpu.append(RenderingServer.viewport_get_measured_render_time_cpu(rid))
		gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(rid))
		frame_times.append((now-previous)*.001)
	previous=now
	vram=maxi(vram,RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED))
	var goal:Array=stages[stage]
	center=bounds.get_center()+Vector3(goal[1],0,goal[2])
	distance=goal[3]
	yaw=.5+.035*sin(frame*.04)
	update_view()
	lighting.tick(distance+bounds.size.length())
	stream.request(goal[0],camera.position,root.size.y/(2.0*tan(deg_to_rad(camera.fov)*.5)))
	stream.tick()
	frame+=1
	if frame>1600 or stream.failed:
		push_error("Streaming failed or stalled")
		quit(1)
		return false
	if stream.target!=stream.active or stream.task>=0 or not stream.queue.is_empty() or not stream.blending.is_empty():
		consecutive=0
		return false
	consecutive+=1
	if consecutive<12:
		return false
	consecutive=0
	print("Stage ",stage," lod=",stream.active," resident=",stream.resident.size()," near=",stream.near_count)
	if stage==0:
		initial=stream.resident.size()
	stage+=1
	if stage==stages.size():
		var result={"frames":frame,"size":str(root.size),"renderer":RenderingServer.get_current_rendering_method(),
			"cpu_ms":metrics(cpu),"gpu_ms":metrics(gpu),"frame_ms":metrics(frame_times),
			"upload_ms":metrics(stream.uploads),"request_ms":metrics(stream.latencies),
			"history_disabled":lighting.history_frames,"region_changes":lighting.region_updates,
			"fallback_frames":stream.fallback_frames,"transition_pages":stream.transitions,"peak_video_bytes":vram,"peak_pages":stream.peak,"return_pages":stream.resident.size(),
			"swaps":stream.swaps,"detail_replacements":stream.replacements}
		print(JSON.stringify(result))
		quit(int(initial!=stream.resident.size() or stream.replacements==0 or stream.swaps<5))
	return false
