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
var factor := 1.0
var last_height := 0.0
var reduced_fog := false
var fog_busy := 0.0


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
	if RenderingServer.get_current_rendering_method()=="forward_plus":
		RenderingServer.environment_set_volumetric_fog_volume_size(128,64)


# Both handles belong to this viewport's RenderingDevice. Never guess a
# GPU by vendor, name, adapter order or system-wide free VRAM.
func sample_heap() -> void:
	var rd := RenderingServer.get_rendering_device()
	var result := Vector3i.ZERO
	if rd:
		var instance := rd.get_driver_resource(RenderingDevice.DRIVER_RESOURCE_VULKAN_INSTANCE,RID(),0)
		var device := rd.get_driver_resource(RenderingDevice.DRIVER_RESOURCE_VULKAN_PHYSICAL_DEVICE,RID(),0)
		if instance and device:
			result = ClassDB.class_call_static(&"FortressHeap",&"sample",instance,device)
	lock.lock()
	amounts = result
	serial += 1
	reading = false
	lock.unlock()


func update_memory(terrain) -> void:
	var engine := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED)
	if heap_available:
		lock.lock()
		physical = amounts.x*MIB
		budget = amounts.y*MIB
		usage = amounts.z*MIB
		sample_id = serial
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
	headroom = maxi(0,limit-usage-reserve)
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
		mean = gpu if mean<=0 else lerpf(mean,gpu,1.0-exp(-dt*8.0))
	seconds += dt
	if seconds<SAMPLE:
		return
	seconds = 0.0
	update_memory(terrain)
	busy = busy+SAMPLE if mean>16.6 or pressure else 0.0
	spare = spare+SAMPLE if mean>0 and mean<12.5 and not pressure else 0.0
	# Changing the froxel extent also replaces its history. Wait for
	# sustained load and leave the near range intact during the change.
	fog_busy = fog_busy+SAMPLE if mean>16.6 or pressure else 0.
	if RenderingServer.get_current_rendering_method()=="forward_plus":
		if not reduced_fog and (pressure or fog_busy>=1.):
			reduced_fog = true
			RenderingServer.environment_set_volumetric_fog_volume_size(96,48)
		elif reduced_fog and spare>=1.:
			reduced_fog = false
			RenderingServer.environment_set_volumetric_fog_volume_size(128,64)
	if not auto_scale:
		return
	var height := viewport.get_visible_rect().size.y
	if busy>=.5:
		factor = maxf(.6,factor*.9)
		busy = 0
	elif spare>=1.0:
		factor = minf(1.14,factor+.04)
		spare = 0
	elif last_height==height:
		return
	last_height = height
	var nominal := clampf(1080.0/maxf(1,height),.6,.85)
	if height<=1080.:
		nominal = 1.
	var scale := clampf(nominal*factor,.6,.85 if height>1080. else 1.)
	if absf(viewport.scaling_3d_scale-scale)>.005:
		viewport.scaling_3d_scale = scale
