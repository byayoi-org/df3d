extends "res://scripts/world.gd"

var frame:=0
var stage:=0
var series:=[]
var peak:=0
var elapsed:=[]
var previous:=0
var sweep:=0
var timeout:=Time.get_ticks_msec()+180000


func _process(_delta:float) -> bool:
	if not ready:
		return false
	if not neighbours:
		push_error("Run with --neighbours")
		quit(1)
		return false
	var now:=Time.get_ticks_usec()
	if frame>1:
		elapsed.append((now-previous)*.001)
	previous=now
	frame+=1
	if Time.get_ticks_msec()>timeout or not neighbours.failed.is_empty() or stream.failed:
		push_error("Boundary flight stalled "+str(neighbours.failed))
		quit(1)
		return false
	var t:=clampf(sweep/80.,0.,1.)
	var offset:=.5-.5*cos(t*PI)
	if stage==2:
		offset=1.-offset
	center=bounds.get_center()+Vector3(offset*bounds.size.x,22.,0.)
	distance=20.
	pitch=.48
	yaw=0.
	update_view()
	scene.refresh_lights(camera.position,lighting)
	stream.request(0,camera.position,0.)
	stream.tick()
	neighbours.tick(camera.position,center,mode,true,true,true)
	if neighbours.log_tiles and frame%10==0:
		print("Step ",stage," frame ",frame," at ",sweep)
	lighting.tick(320.)
	peak=maxi(peak,RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED))
	if stage!=0 and sweep<80:
		sweep+=1
		return false
	var stable:bool=stream.active==0 and neighbours.staging.is_empty() and not neighbours.job.is_started()
	for cell:Vector2i in neighbours.wanted:
		stable=stable and neighbours.tiles.has(cell) and neighbours.tiles[cell].lod==neighbours.wanted[cell]
	if not stable:
		return false
	if stage==1 and (not lighting.nearby_lighting or not lighting.nearby_lighting.dynamic_field):
		push_error("Missing high resolution field in adjacent tile")
		quit(1)
		return false
	var count:=0
	for tile in neighbours.tiles.values():
		count+=tile.stream.resident.size()
	series.append({"step":stage,"tiles":neighbours.tiles.size(),"pages":count,"base":stream.resident.size(),
		"video":RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED)})
	if neighbours.log_tiles:
		print("Ready ",stage," at frame ",frame)
	stage+=1
	sweep=0
	if stage>2:
		elapsed.sort()
		print(JSON.stringify({"series":series,"peak":peak,"p95_ms":elapsed[ceili(.95*elapsed.size())-1],
			"frames":frame,"rays":lighting.dynamic_field.rays,"uploads":neighbours.loaded}))
		quit(int(series[0].tiles!=series[2].tiles or series[0].pages!=series[2].pages or series[0].base!=series[2].base or series[1].tiles!=8))
	return false

