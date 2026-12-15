extends "res://scripts/world.gd"

# Continuous dolly with a lateral sweep, then hold for pending requests to drain.
const LENGTH := 440
var frame := 0
var previous := 0
var intervals := []
var cpu:=[]
var gpu:=[]
var slowest:=[]


func timing(values:Array) -> Array:
	if values.is_empty():
		return []
	var samples:=values.duplicate()
	samples.sort()
	return [samples[samples.size()/2],samples[ceili(samples.size()*.95)-1],samples.back()]
var peak_video := 0
var initial := -1
var pause_frames := 0
var mixed := 0
var mixed_parents := 0
var parent_frames := 0
var visited := {}
var outbound := 0


func start() -> void:
	await super.start()
	RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(),true)
	fixed=-1
	mode=1
	stream.regional=true


func _process(_delta:float) -> bool:
	if not ready:
		return false
	var now:=Time.get_ticks_usec()
	if frame>0:
		intervals.append((now-previous)*.001)
		var rid:=root.get_viewport_rid()
		cpu.append(RenderingServer.viewport_get_measured_render_time_cpu(rid))
		gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(rid))
		slowest.append([intervals.back(),frame,stream.active,stream.uploads.size(),stream.resident.size()])
	previous=now
	var t:=minf(1.0,float(frame)/LENGTH)
	var k:=.5-.5*cos(TAU*t)
	distance=42.0*pow(128.0,k)
	center=bounds.get_center()+Vector3(35*sin(t*TAU),0,24*(1-cos(t*TAU)))
	yaw=.5+.25*sin(t*TAU)
	update_view()
	scene.refresh_lights(camera.position,lighting)
	lighting.tick(distance+bounds.size.length())
	var pixels:=root.size.y*root.scaling_3d_scale/(2.0*tan(deg_to_rad(camera.fov)*.5))
	stream.request(choose_lod(),camera.position,pixels)
	stream.tick()
	peak_video=maxi(peak_video,RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED))
	if stream.active>=0:
		visited[stream.active]=true
	if stream.far_count and stream.far_count<stream.levels[0].pages.size():
		mixed+=1
	if stream.parent_count:
		parent_frames+=1
		if stream.parent_count<stream.resident.size():
			mixed_parents+=1
	if stream.failed or lighting.frames>1600:
		push_error("Flight stalled")
		quit(1)
		return false
	var stable:bool=stream.target==stream.active and stream.active==0 and not stream.repartition and stream.queue.is_empty() and stream.task<0 and stream.blending.is_empty()
	if frame==0 or frame>=LENGTH:
		pause_frames=pause_frames+1 if stable else 0
		if pause_frames<10:
			return false
		if frame==0:
			initial=stream.resident.size()
			outbound=lighting.history_frames
		else:
			intervals.sort()
			slowest.sort_custom(func(a,b):return a[0]>b[0])
			var report={"cpu_ms":timing(cpu),"gpu_ms":timing(gpu),"upload_ms":timing(stream.uploads),"request_ms":timing(stream.latencies),"slowest":slowest.slice(0,5),"scale":root.scaling_3d_scale,"size":str(root.size),"filter_frames":lighting.history.frames if lighting.history else 0,"frames":intervals.size(),"frame_ms_p95":intervals[ceili(intervals.size()*.95)-1],
				"history_disabled":lighting.history_frames-outbound,"region_updates":lighting.region_updates,
				"peak_video_bytes":peak_video,"peak_pages":stream.peak,"initial":initial,"return":stream.resident.size(),
				"mixed_frames":mixed,"parent_frames":parent_frames,"mixed_parents":mixed_parents,"partitions":stream.partitions,"native":visited.keys(),"transitions":stream.transitions,"fallback_frames":stream.fallback_frames}
			print(JSON.stringify(report))
			quit(int(initial!=stream.resident.size() or mixed==0 or parent_frames==0 or visited.size()!=stream.levels.size()))
	frame+=1
	return false
