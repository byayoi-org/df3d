extends RefCounted

# RenderingServer reports completed viewport work in milliseconds. Avoid
# reacting to frame pacing, main-thread uploads or a single slow frame.
const MIB := 1024*1024
const MIN_TERRAIN_UPLOAD := 128*1024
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
# Use the heap sample requested at startup on the first connected frame.
var seconds := SAMPLE
var mean := 0.0
var busy := 0.0
var spare := 0.0
var pressure := false
var target_scale := .75
var last_height := 0.0
var reference_height := 1080.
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
var lighting_reserve := 0
var build_triangles := 16384
var field_batch := 64
var refine_slots := 6
var smoke_step := 1.
var cloud_rate := 12.
var activity := Vector4.ZERO
var volume_price := 0.
var volume_times := {}
var volume_work := {}
var ray_work := Vector3.ZERO
var pixel_price := 0.
var prediction := 0.
var loading := true
var last_begin := -1
var queued_bytes := 0
var in_flight := 0
var transfer_peak := 0
var retirements := {}
var awaiting_release := 0
var ortho_map := false
var last_timed := -100
var measured := false
var detail_reads := 2
var detail_need := 0.
var fine_lights := 8
var estimates := {}

# Nonnegative least-mean-square prices. Each observation uses work
# recorded in its own timestamp interval, including empty submissions.
class StageCost:
	var unit := Vector4.ZERO
	var work := Vector4.ZERO
	var samples := 0

	func add(value: float, raw: Vector3, divisor: Vector3) -> void:
		var scaled := raw/divisor
		var terms := Vector4(1.,scaled.x,scaled.y,scaled.z)
		var change := (value-terms.dot(unit))/terms.length_squared()
		unit = (unit+terms*change*(1. if not samples else .22)).max(Vector4.ZERO)
		work = terms if not samples else work.lerp(terms,.19)
		samples += 1

	func predict(observed: float) -> float:
		if samples<4:
			return observed
		return clampf(unit.dot(work),observed*.65,observed*1.6)



func queue_read(bytes: int) -> bool:
	if queued_bytes+in_flight+awaiting_release+bytes>64*MIB:
		return false
	queued_bytes += bytes
	return true


func finish_read(bytes: int) -> void:
	queued_bytes = maxi(0,queued_bytes-bytes)


func submit_transfer(bytes: int) -> void:
	in_flight += bytes
	transfer_peak = maxi(transfer_peak,in_flight)


func complete_transfer(bytes: int) -> void:
	in_flight = maxi(0,in_flight-bytes)


func retire(bytes: int) -> void:
	# Retired allocations stay in the heap sample. Keep their size in
	# the transfer window without charging the same bytes as new growth.
	var due := frame+3
	retirements[due] = int(retirements.get(due,0))+bytes
	awaiting_release += bytes


func begin() -> void:
	if last_begin==Engine.get_process_frames():
		return
	last_begin = Engine.get_process_frames()
	start = Time.get_ticks_usec()
	frame += 1
	awaiting_release -= int(retirements.get(frame,0))
	retirements.erase(frame)
	lock.lock()
	upload = (2 if cpu_busy or pressure else 4)*MIB
	if loading:
		upload = (24 if in_flight<4*MIB else 12 if in_flight<16*MIB else 2)*MIB
	if in_flight+awaiting_release>32*MIB:
		upload = MIN_TERRAIN_UPLOAD
	for i in 3:
		protected_bytes[i] = mini(int(upload*SHARE[i]),requested[i])
	if lighting_reserve>protected_bytes[1]:
		protected_bytes[1] = mini(upload-MIN_TERRAIN_UPLOAD,lighting_reserve)
		protected_bytes[0] = mini(upload-protected_bytes[1],protected_bytes[0])
		protected_bytes[2] = mini(upload-protected_bytes[1]-protected_bytes[0],protected_bytes[2])
	lighting_reserve = 0
	protected_bytes[0] = maxi(protected_bytes[0],MIN_TERRAIN_UPLOAD)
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
	if values.has_all(["surface","direct","pages","volume"]):
		last_timed = frame
	for key in ["accel","pages"]:
		if values.has(key+"_work"):
			if not estimates.has(key):
				estimates[key] = StageCost.new()
			var divisor := Vector3(8192,4096,8) if key=="accel" else Vector3(12,1048576,131072)
			estimates[key].add(values[key],values[key+"_work"],divisor)
	for key in values:
		if key not in ["frame","request_id","volume_id","accel_work","pages_work"]:
			timings[key] = lerpf(timings.get(key,values[key]),values[key],.067)
	if values.has_all(["volume_id","volume"]) and int(values.volume_id)%8==0:
		volume_times[values.volume_id] = values.volume
		match_volume(values.volume_id)
		if volume_times.size()>48:
			volume_times.erase(volume_times.keys()[0])
	if values.has_all(["request_id","probe","secondary","gloss"]):
		delayed_times[values.request_id] = Vector3(values.probe,values.secondary,values.gloss)
		match_cost(values.request_id)
		if delayed_times.size()>48:
			delayed_times.erase(delayed_times.keys()[0])


func volume_counts(id: int, count: PackedInt32Array) -> void:
	volume_work[id] = Vector4(count[0],count[1],count[2],count[3])
	match_volume(id)
	if volume_work.size()>8:
		volume_work.erase(volume_work.keys()[0])


func match_volume(id: int) -> void:
	if not volume_work.has(id) or not volume_times.has(id):
		return
	var work: Vector4 = volume_work[id]
	var per_million: float = volume_times[id]*1e6/maxf(1.,work.x+work.y)
	volume_price = lerpf(volume_price,per_million,.15) if volume_price>0. else per_million
	activity = activity.lerp(work,.21) if activity.x>0. else work
	volume_times.erase(id)
	volume_work.erase(id)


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
	ray_work = ray_work.lerp(counts,.21) if ray_work.length_squared()>0 else counts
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


func prioritize_lighting(bytes: int) -> void:
	lock.lock()
	lighting_reserve = maxi(lighting_reserve,bytes)
	lock.unlock()


func publication_deadline(backlog: int) -> int:
	var now := Time.get_ticks_usec()
	var slice := 650 if cpu_busy else 1500
	slots = 12 if cpu_busy else 32
	# A new view can borrow spare CPU time. Leave room for lighting and
	# animation after publication, and taper off as frame times increase.
	if backlog>=8 and measured and not pressure and not cpu_busy and mean>0. and maxf(mean,prediction)<13. and submit_ms<3.:
		var room := 12000-(now-start)-int(submit_ms*1000.)
		var cpu_room := 16000-int(main_ms*1000.)
		slice = clampi(mini(room,cpu_room),slice,5000)
		if slice>1500:
			slots = maxi(slots,floori(slice/100.))
	return now+slice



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
		limit = mini(MEMORY_LIMIT,floori(budget*.8))
	elif physical>0:
		limit = mini(MEMORY_LIMIT,floori(physical*.6))
	if budget<=0 or usage==0:
		usage = engine
	var safety_margin := mini(768*MIB,floori(limit/10.))
	lock.lock()
	if not heap_available:
		reflected = committed
	growth = maxi(0,limit-usage-safety_margin)
	headroom = maxi(0,growth-(committed-reflected))
	lock.unlock()
	var high := headroom<64*MIB or (pressure and headroom<mini(512*MIB,floori(limit/6.)))
	var stop := usage+32*MIB>=limit or (critical and headroom<64*MIB)
	if high!=pressure or stop!=critical or (high and headroom==0):
		pressure = high
		critical = stop
		terrain.set_pressure(high,stop)


func notice() -> String:
	var action := "暂停细化" if critical else "收缩远景"
	return "显存 %d / %d MiB · %s" % [usage>>20,limit>>20,action]


func tick(viewport: Viewport, terrain, dt: float) -> void:
	if not surface.is_valid():
		return
	var actual_height := viewport.get_visible_rect().size.y*viewport.scaling_3d_scale
	reference_height = lerpf(reference_height,actual_height,1.-exp(-dt*.5))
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
			target_scale = .75
			spare = 0.
			busy = 0.
	cpu_busy = main_ms>6. or submit_ms>3.5
	measured = gpu>0. and frame-last_timed<30
	if not measured:
		spare = 0.
		idle_time = 0.
		busy = 0.
		ray_scale = minf(.55,ray_scale)
		build_triangles = 8192
		field_batch = mini(field_batch,32)
		fine_lights = mini(fine_lights,8)
		refine_slots = mini(refine_slots,4)
		detail_reads = mini(detail_reads,2)
		return
	var ray_cost: float = timings.get("rays",0.)
	var build_cost: float = timings.get("accel",0.)
	var volume: float = timings.get("volume",0.)
	var projection: float = timings.get("pages",0.)
	var pages: float = projection+timings.get("distance",0.)
	var build_estimate: float = estimates.accel.predict(build_cost) if estimates.has("accel") else build_cost
	var page_estimate: float = (estimates.pages.predict(projection) if estimates.has("pages") else projection)+timings.get("distance",0.)
	# The ray envelope already contains resolve, classification and all
	# tracing stages. Only substitute the measured variable portion.
	var variable := float(timings.get("probe",0.))+float(timings.get("secondary",0.))+float(timings.get("gloss",0.))
	var rays := ray_work.dot(unit_cost)*.001
	var ray_estimate := maxf(0.,ray_cost-variable)+rays if rays>0. else ray_cost
	var air_estimate := volume_price*(activity.x+activity.y)*.000001 if volume_price>0. else volume
	var pixel_count := viewport.get_visible_rect().size.x*actual_height*viewport.scaling_3d_scale
	var basic := minf(2.35,maxf(.0,mean-ray_cost-volume-build_cost-pages))
	var pixel_ms := maxf(.0,mean-ray_cost-volume-build_cost-pages-basic)
	if gpu>0. and pixel_count>0. and not timings.is_empty():
		var price := pixel_ms*1e6/pixel_count
		pixel_price = lerpf(pixel_price,price,.22) if pixel_price>0. else price
	var fixed := basic+ray_estimate+build_estimate+air_estimate+page_estimate
	var pixels := pixel_price*pixel_count*.000001
	prediction = fixed+pixels
	var stressed := maxf(mean,prediction)>(13.7 if ortho_map else 14.45)
	var idle := gpu>0. and not timings.is_empty() and mean>0. and maxf(mean,prediction)<13. and not pressure and not cpu_busy
	idle_time = idle_time+SAMPLE if idle and build_cost<.6 else 0.
	spare = spare+SAMPLE if idle else 0.
	var pixel_allowance := (13.7 if ortho_map else 14.45)-fixed
	var build_limit := .30 if ortho_map else .55
	var ray_limit := .80 if ortho_map else 1.90
	var air_limit := 1. if ortho_map else 1.55
	var page_limit := .80 if ortho_map else 1.05
	var pixel_pressure := stressed and pixel_price>0. and pixel_allowance>0. and pixels>pixel_allowance and build_estimate<=build_limit+.1 and ray_estimate<=ray_limit+.1 and air_estimate<=air_limit+.1 and page_estimate<=page_limit+.1
	busy = busy+SAMPLE if pixel_pressure else 0.
	if pressure or queued_bytes+in_flight>48*MIB:
		detail_reads = 1
	if stressed and page_estimate>page_limit and float(timings.get("distance",0.))>.35 and field_batch>8:
		field_batch = maxi(8,field_batch>>1)
	elif stressed and page_estimate>page_limit and fine_lights>3:
		fine_lights -= 1
	elif (maxf(build_cost,build_estimate)>build_limit or pressure) and build_triangles>8192:
		build_triangles = maxi(8192,build_triangles>>1)
	elif stressed and maxf(ray_estimate,ray_cost)>ray_limit and ray_scale>.25:
		ray_scale = maxf(.25,ray_scale*clampf(ray_limit/maxf(ray_estimate,ray_cost),.72,.91))
	elif stressed and maxf(volume,air_estimate)>air_limit and not reduced_fog:
		if activity.y>activity.x*.12 and smoke_step<2.:
			smoke_step += .25
		elif refine_slots>clampi(ceili(12.*activity.z/maxf(1.,activity.w)),1,3):
			refine_slots -= 1
		elif cloud_rate>6.:
			cloud_rate = 6.
		else:
			reduced_fog = true
	elif busy>=.5 and auto_scale:
		var estimate := target_scale*sqrt(pixel_allowance/maxf(.01,pixels))
		target_scale = clampf(floorf(estimate*20.)*.05,maxf(.6,target_scale-.05),target_scale)
		busy = 0.
	elif spare>=2.:
		if reduced_fog:
			reduced_fog = false
		elif refine_slots<6 and activity.z>.08*activity.w:
			refine_slots += 1
		elif detail_reads<3 and detail_need>0. and queued_bytes+in_flight<16*MIB:
			detail_reads += 1
		elif fine_lights<12 and page_estimate<page_limit*.75:
			fine_lights += 1
		elif auto_scale and target_scale<.999 and headroom>int(pixel_count*240.*pow((target_scale+.05)/target_scale,2.)):
			target_scale = minf(1.,target_scale+.05)
		elif smoke_step>1.:
			smoke_step -= .25
		elif refine_slots<6:
			refine_slots += 1
		elif cloud_rate<12.:
			cloud_rate = 12.
		elif ray_scale<1.:
			ray_scale = minf(1.,ray_scale+.1)
		elif field_batch<64:
			field_batch += 8
		elif build_cost<.5:
			build_triangles = mini(32768,build_triangles*2)
		spare = 0.
	if auto_scale and absf(viewport.scaling_3d_scale-target_scale)>.005:
		viewport.scaling_3d_scale = target_scale
