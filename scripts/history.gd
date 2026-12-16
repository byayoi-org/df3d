extends CompositorEffect

const Program = preload("res://shaders/history.glsl")
var rd: RenderingDevice
var shader := RID()
var pipeline := RID()
var sampler := RID()
var mutex := Mutex.new()
var failed := false
var optics
var histogram:=RID()
var waiting:=false
var metering:=false
var local:=false
var adaptation:=1.
var measured:=false
var counter:=0
var epoch:=0


func _init() -> void:
	effect_callback_type=EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	access_resolved_color=true
	access_resolved_depth=true
	needs_motion_vectors=true
	RenderingServer.call_on_render_thread(initialize)


func initialize() -> void:
	rd=RenderingServer.get_rendering_device()
	if not rd:
		return
	var code:=Program.get_spirv()
	if not code or code.compile_error_compute!="":
		failed=true
		push_error(code.compile_error_compute if code else Program.base_error)
		return
	shader=rd.shader_create_from_spirv(code)
	if shader.is_valid():
		pipeline=rd.compute_pipeline_create(shader)
	if not pipeline.is_valid():
		failed=true
		return
	sampler=rd.sampler_create(RDSamplerState.new())
	histogram=rd.storage_buffer_create(64*4)
	failed=not histogram.is_valid()


func target(fallback:float,inside:bool) -> float:
	mutex.lock()
	local=inside
	var result:=adaptation if measured else fallback
	mutex.unlock()
	return result


func receive_histogram(bytes:PackedByteArray,stamp:int) -> void:
	var bins:=bytes.to_int32_array()
	var total:=0
	for count in bins:
		total+=count
	var lower:=floori(total*.2)
	var upper:=floori(total*.8)
	var cumulative:=0
	var average:=0.
	var highlight:=0.
	for i in bins.size():
		var next:=cumulative+bins[i]
		var log_light:=(float(i)+.5)*(14./64.)-12.
		average+=log_light*maxi(0,mini(next,upper)-maxi(cumulative,lower))
		if cumulative*100<total*97 and next*100>=total*97:
			highlight=pow(2.,log_light)
		cumulative=next
	var middle:=pow(2.,average/maxi(1,upper-lower))
	mutex.lock()
	if stamp==epoch and total>64:
		adaptation=clampf(minf(.18/maxf(middle,.001),1.65/maxf(highlight,.001)),.56,2.15 if local else 1.55)
		measured=true
	waiting=false
	mutex.unlock()


func update(meter: bool) -> void:
	mutex.lock()
	metering = meter
	mutex.unlock()


func reject() -> void:
	mutex.lock()
	measured = false
	epoch += 1
	mutex.unlock()


func _notification(what:int) -> void:
	if what==NOTIFICATION_PREDELETE and rd:
		if histogram.is_valid():
			rd.free_rid(histogram)
		if shader.is_valid():
			rd.free_rid(shader)
		if sampler.is_valid():
			rd.free_rid(sampler)


func _render_callback(kind:int,data:RenderData) -> void:
	if kind!=effect_callback_type or not pipeline.is_valid() or failed:
		return
	var buffers:RenderSceneBuffersRD=data.get_render_scene_buffers()
	if not buffers or buffers.get_view_count()!=1:
		return
	var size:=buffers.get_internal_size()
	if optics:
		optics.motion(buffers)
	mutex.lock()
	counter += 1
	var meter: bool = metering and optics!=null and optics.metering_ready and not waiting and counter%6==1
	var stamp := epoch
	var bias := 2. if local else .5
	if meter:
		waiting = true
	mutex.unlock()
	if not meter:
		return
	# Use the same physical clipping distances as the illumination pass.
	var lens: PackedFloat32Array = optics.frame.params
	var constants := PackedFloat32Array([lens[20],lens[21],lens[23],bias]).to_byte_array()
	var textures := [optics.maps.physical,buffers.get_depth_layer(0),histogram]
	rd.buffer_clear(histogram,0,64*4)
	var uniforms: Array[RDUniform] = []
	for binding in textures.size():
		var u := RDUniform.new()
		u.binding = binding
		if binding==2:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		elif binding==1:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
			u.add_id(sampler)
		else:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		u.add_id(textures[binding])
		uniforms.append(u)
	var bindings := UniformSetCacheRD.get_cache(shader,0,uniforms)
	var list := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(list,pipeline)
	rd.compute_list_bind_uniform_set(list,bindings,0)
	rd.compute_list_set_push_constant(list,constants,constants.size())
	rd.compute_list_dispatch(list,(size.x+31)>>5,(size.y+31)>>5,1)
	rd.compute_list_end()
	if rd.buffer_get_data_async(histogram,receive_histogram.bind(stamp),0,64*4)!=OK:
		mutex.lock()
		waiting = false
		mutex.unlock()
