extends RefCounted

# RenderingServer reports completed viewport work in milliseconds. Avoid
# reacting to frame pacing, main-thread uploads or a single slow frame.
const MIB := 1024*1024
const MEMORY_LIMIT := 7680*MIB
const EXTENSION := "res://.local/bin/heap.gdextension"
var lock := Mutex.new()
var reading := false
var amounts := Vector3i.ZERO
var serial := 0
var sample_id := 0
var physical := 0
var budget := 0
var usage := 0
var limit := MEMORY_LIMIT
var headroom := 0
var critical := false
var heap_available := false
const SAMPLE := .25
var surface: RID
var auto_scale := true
var seconds := 0.0
var mean := 0.0
var busy := 0.0
var spare := 0.0
var pressure := false
var target_scale := 1.0
var last_height := 0.0
var reduced_fog := false
var ray_scale := 1.
var main_ms := 0.
var submit_ms := 0.
var timings := {}
var completed := -1
var start := 0
var cpu_busy := false
var upload := 4*MIB
var committed := 0
var reflected := 0
var reserved_at_sample := 0
var delayed_times := {}
var delayed_counts := {}
var last_stats := -1
var unit_cost := Vector3.ZERO
var slots := 32
var growth := 0
var frame := 0
var spent := PackedInt32Array([0,0,0])
const SHARE := [.60,.25,.15]
var requested := PackedInt32Array([0,0,0])
var protected_bytes := PackedInt32Array([0,0,0])
var idle_time := 0.
var scene_reserve := 0


func begin() -> void:
	start = Time.get_ticks_usec()
	frame += 1
	lock.lock()
	upload = (2 if cpu_busy or pressure else 4)*MIB
	if scene_reserve:
		upload = maxi(upload,scene_reserve+MIB)
		scene_reserve = 0
	for i in 3:
		protected_bytes[i] = mini(int(upload*SHARE[i]),requested[i])
	protected_bytes[0] = maxi(protected_bytes[0],MIB/8)
	requested.fill(0)
	spent.fill(0)
	lock.unlock()


func finish() -> void:
	var elapsed := (Time.get_ticks_usec()-start)*.001
	main_ms = lerpf(main_ms,elapsed,.08)


func consume_times(values: Dictionary) -> void:
	if values.is_empty() or values.frame==completed:
		return
	completed = values.frame
	for key in values:
		if key not in ["frame","request_id"]:
			timings[key] = lerpf(timings.get(key,values[key]),values[key],.067)
	if values.has_all(["request_id","probe","secondary","gloss"]):
		delayed_times[values.request_id] = Vector3(values.probe,values.secondary,values.gloss)
		match_cost(values.request_id)
		if delayed_times.size()>48:
			delayed_times.erase(delayed_times.keys()[0])


func ray_counts(id: int, count: PackedInt32Array) -> void:
	if id==last_stats:
		return
	last_stats = id
	delayed_counts[id] = Vector3(count[0],count[1],count[2]+count[3])
	match_cost(id)
	if delayed_counts.size()>8:
		delayed_counts.erase(delayed_counts.keys()[0])


# Timestamp completion and asynchronous counters can arrive in either
# order. Match by dispatch and never charge an unrelated camera sample.
func match_cost(id: int) -> void:
	if not delayed_times.has(id) or not delayed_counts.has(id):
		return
	var ms: Vector3 = delayed_times[id]
	var counts: Vector3 = delayed_counts[id]
	for i in 3:
		if counts[i]>=256.:
			var per_k := ms[i]*1000./counts[i]
			unit_cost[i] = lerpf(unit_cost[i],per_k,.23) if unit_cost[i]>0 else per_k
	delayed_times.erase(id)
	delayed_counts.erase(id)


func ray_weights() -> Vector3:
	var result := Vector3.ONE*ray_scale
	if ray_scale>=1.:
		return result
	var baseline := maxf(.001,(unit_cost.x+unit_cost.y+unit_cost.z)/3.)
	for i in 3:
		if unit_cost[i]>0.:
			result[i] = clampf(ray_scale*sqrt(baseline/unit_cost[i]),maxf(.2,ray_scale*.65),minf(1.,ray_scale*1.25))
	return result


# Charges cover all queues, including outstanding growth invisible to the
# most recent device sample. An idle class lends its allowance to others.
func reserve(bytes: int, increase: int, category: int, essential := false) -> bool:
	lock.lock()
	var available := maxi(0,growth-(committed-reflected))
	var available_upload := upload
	requested[category] = maxi(requested[category],spent[category]+bytes)
	if not essential:
		for i in 3:
			if category!=i:
				available_upload -= maxi(0,protected_bytes[i]-spent[i])
	var fits := bytes<=available_upload and (essential or increase<=available)
	if fits:
		upload -= bytes
		spent[category] += bytes
		committed += increase
	lock.unlock()
	return fits


func prioritize_scene(bytes: int) -> void:
	lock.lock()
	scene_reserve = maxi(scene_reserve,bytes)
	lock.unlock()


func publication_deadline() -> int:
	return Time.get_ticks_usec()+(650 if cpu_busy else 1500)



func configure(viewport: Viewport, automatic: bool) -> void:
	auto_scale = automatic
	surface = viewport.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(surface,true)
	if RenderingServer.get_current_rendering_driver_name()=="vulkan" and FileAccess.file_exists(EXTENSION):
		if not GDExtensionManager.is_extension_loaded(EXTENSION):
			GDExtensionManager.load_extension(EXTENSION)
		heap_available = ClassDB.class_exists(&"FortressHeap")
		if heap_available:
			reading = true
			RenderingServer.call_on_render_thread(sample_heap)
	

# Both handles belong to this viewport's RenderingDevice. Never guess a
# GPU by vendor, name, adapter order or system-wide free VRAM.
func sample_heap() -> void:
	lock.lock()
	var at_start := committed
	lock.unlock()
	var rd := RenderingServer.get_rendering_device()
	var result := Vector3i.ZERO
	if rd:
		var instance := rd.get_driver_resource(RenderingDevice.DRIVER_RESOURCE_VULKAN_INSTANCE,RID(),0)
		var device := rd.get_driver_resource(RenderingDevice.DRIVER_RESOURCE_VULKAN_PHYSICAL_DEVICE,RID(),0)
		if instance and device:
			result = ClassDB.class_call_static(&"FortressHeap",&"sample",instance,device)
	lock.lock()
	amounts = result
	reserved_at_sample = at_start
	serial += 1
	reading = false
	lock.unlock()


# Charge the entire immutable allocation until the next device sample
# includes it. This also covers the six layers shared by furniture.
func reserve_materials(bytes: int) -> void:
	lock.lock()
	committed += bytes
	lock.unlock()


func update_memory(terrain) -> void:
	var engine := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED)
	if heap_available:
		lock.lock()
		physical = amounts.x*MIB
		budget = amounts.y*MIB
		usage = amounts.z*MIB
		sample_id = serial
		reflected = reserved_at_sample
		var request := not reading
		reading = true
		lock.unlock()
		if request:
			RenderingServer.call_on_render_thread(sample_heap)
	else:
		sample_id += 1
	# heapUsage already includes live allocations and pending retirement.
	# Only reserve future growth against it, never subtract the pools twice.
	if budget>0:
		limit = mini(MEMORY_LIMIT,budget*4/5)
	elif physical>0:
		limit = mini(MEMORY_LIMIT,physical*3/5)
	if budget<=0 or usage==0:
		usage = engine
	var reserve := mini(768*MIB,limit/10)
	lock.lock()
	if not heap_available:
		reflected = committed
	growth = maxi(0,limit-usage-reserve)
	headroom = maxi(0,growth-(committed-reflected))
	lock.unlock()
	var high := headroom<64*MIB or (pressure and headroom<mini(512*MIB,limit/6))
	var stop := usage+32*MIB>=limit or (critical and headroom<64*MIB)
	if high!=pressure or stop!=critical:
		pressure = high
		critical = stop
		terrain.set_pressure(high,stop)


func notice() -> String:
	var action := "暂停细化" if critical else "收缩远景"
	return "显存 %d / %d MiB · %s" % [usage/MIB,limit/MIB,action]


func tick(viewport: Viewport, terrain, dt: float) -> void:
	if not surface.is_valid():
		return
	var gpu := RenderingServer.viewport_get_measured_render_time_gpu(surface)
	if gpu>0:
		mean = gpu if mean<=0 else lerpf(mean,gpu,1.0-exp(-dt*4.0))
	submit_ms = lerpf(submit_ms,RenderingServer.viewport_get_measured_render_time_cpu(surface),1.-exp(-dt*4.))
	seconds += dt
	if seconds<SAMPLE:
		return
	seconds = 0.0
	update_memory(terrain)
	if auto_scale:
		var height := viewport.get_visible_rect().size.y
		if height != last_height:
			last_height = height
			# Start near 1080 lines. Track the actual scale so a large
			# viewport can recover detail when GPU time becomes available.
			target_scale = clampf(1080./maxf(1.,height),.6,1.)
			spare = 0.
			busy = 0.
	cpu_busy = main_ms>6. or submit_ms>3.5
	slots = 12 if cpu_busy else 32
	var ray_cost: float = timings.get("rays",0.)
	var build_cost: float = timings.get("accel",0.)
	var volume: float = timings.get("volume",0.)
	var fixed := ray_cost+build_cost+volume+float(timings.get("pages",0.))
	var stressed := mean>16.6
	idle_time = idle_time+SAMPLE if mean>0. and mean<13. and build_cost<.6 and not pressure and not cpu_busy else 0.
	var pixels := maxf(0.,mean-fixed)
	var pixel_pressure := stressed and fixed<14.9 and pixels>10.
	busy = busy+SAMPLE if pixel_pressure else 0.
	spare = spare+SAMPLE if mean>0 and mean<13. and not pressure and not cpu_busy else 0.
	if stressed and (ray_cost>2.90 or build_cost>.8) and ray_scale>.25:
		ray_scale = maxf(.25,ray_scale*.8)
	elif stressed and volume>1.8 and not reduced_fog:
		reduced_fog = true
	elif busy>=.5 and auto_scale:
		var estimate := sqrt(maxf(.01,14.9-fixed)/maxf(.01,pixels))
		target_scale = maxf(.6,target_scale*clampf(estimate,.95,.99))
		busy = 0.
	elif spare>=2.:
		if auto_scale and target_scale<1.:
			target_scale = minf(1.,target_scale*1.05)
		elif reduced_fog:
			reduced_fog = false
		else:
			ray_scale = minf(1.,ray_scale+.1)
		spare = 0.
	if auto_scale and absf(viewport.scaling_3d_scale-target_scale)>.005:
		viewport.scaling_3d_scale = target_scale
