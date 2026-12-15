extends CompositorEffect

const Program = preload("res://shaders/history.glsl")
const CONTEXT:=&"df3d_history"
var rd:RenderingDevice
var shader:=RID()
var pipeline:=RID()
var sampler:=RID()
var previous:=Transform3D.IDENTITY
var tangent:=Vector2.ONE
var exposure:=1.0
var index:=0
var clip:=Vector4(.01,100.,1.,.24)
var dirty:=AABB()
var discard_all:=true
var mutex:=Mutex.new()
var failed:=false
var histogram:=RID()
var waiting:=false
var metering:=false
var local:=false
var adaptation:=1.
var measured:=false
var counter:=0
var epoch:=0


func _init() -> void:
	effect_callback_type=EFFECT_CALLBACK_TYPE_PRE_TRANSPARENT
	access_resolved_color=true
	access_resolved_depth=true
	needs_normal_roughness=true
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
	var lower:=total/5
	var upper:=total*4/5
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
		adaptation=clampf(minf(.18/maxf(middle,.001),1.65/maxf(highlight,.001)),.56,1.55)
		measured=true
	waiting=false
	mutex.unlock()


func update(camera:Camera3D,gain:float,weight:float,meter:bool) -> void:
	mutex.lock()
	clip=Vector4(camera.near,camera.far,gain,weight)
	metering=meter
	mutex.unlock()


func reject(box:=AABB()) -> void:
	mutex.lock()
	if box.has_volume():
		dirty=dirty.merge(box) if dirty.has_volume() else box
	else:
		discard_all=true
		measured=false
		epoch+=1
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
	if not buffers.has_texture(&"forward_clustered",&"normal_roughness"):
		return
	var fresh:=not buffers.has_texture(CONTEXT,&"light0")
	if fresh:
		for key in [&"light0",&"light1",&"normal0",&"normal1",&"material0",&"material1"]:
			var format:=RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT if key.begins_with("light") else RenderingDevice.DATA_FORMAT_R32_UINT
			buffers.create_texture(CONTEXT,key,format,RenderingDevice.TEXTURE_USAGE_STORAGE_BIT,
				RenderingDevice.TEXTURE_SAMPLES_1,size,1,1,true,false)
	var scene:=data.get_render_scene_data()
	var eye:=scene.get_cam_transform()
	var projection:=scene.get_cam_projection()
	var tan_xy:=Vector2(1./projection.x.x,-1./projection.y.y)
	var relative:=previous.affine_inverse()*eye
	var rows:=relative.basis.transposed()
	mutex.lock()
	var params:=clip
	counter+=1
	var meter:=metering and not waiting and counter%6==1
	var stamp:=epoch
	var bias:=2. if local else .5
	if meter:
		waiting=true
	var reset:=discard_all or fresh
	var region:=dirty
	discard_all=false
	dirty=AABB()
	mutex.unlock()
	var box:=eye.affine_inverse()*region if region.has_volume() else AABB(Vector3.ONE,-Vector3.ONE)
	var constants:=PackedFloat32Array([
		rows.x.x,rows.x.y,rows.x.z,relative.origin.x,
		rows.y.x,rows.y.y,rows.y.z,relative.origin.y,
		rows.z.x,rows.z.y,rows.z.z,relative.origin.z,
		tan_xy.x,tan_xy.y,params.x,params.y,
		tangent.x,tangent.y,params.z/maxf(exposure,.001),0. if reset else params.w,
		box.position.x,box.position.y,box.position.z,float(meter),
		box.end.x,box.end.y,box.end.z,bias]).to_byte_array()
	var textures:=[buffers.get_color_layer(0),buffers.get_depth_layer(0),buffers.get_texture(&"forward_clustered",&"normal_roughness"),
		buffers.get_texture(CONTEXT,"light"+str(index)),buffers.get_texture(CONTEXT,"light"+str(1-index)),
		buffers.get_texture(CONTEXT,"normal"+str(index)),buffers.get_texture(CONTEXT,"normal"+str(1-index))]
	textures.append(buffers.get_velocity_layer(0))
	textures.append(buffers.get_texture(CONTEXT,"material"+str(index)))
	textures.append(buffers.get_texture(CONTEXT,"material"+str(1-index)))
	textures.append(histogram)
	if meter:
		rd.buffer_clear(histogram,0,64*4)
	var uniforms:Array[RDUniform]=[]
	for binding in textures.size():
		var u:=RDUniform.new()
		u.binding=binding
		if binding==10:
			u.uniform_type=RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		elif binding in [1,2,7]:
			u.uniform_type=RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
			u.add_id(sampler)
		else:
			u.uniform_type=RenderingDevice.UNIFORM_TYPE_IMAGE
		u.add_id(textures[binding])
		uniforms.append(u)
	var bindings:=UniformSetCacheRD.get_cache(shader,0,uniforms)
	var list:=rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(list,pipeline)
	rd.compute_list_bind_uniform_set(list,bindings,0)
	rd.compute_list_set_push_constant(list,constants,constants.size())
	rd.compute_list_dispatch(list,(size.x+7)/8,(size.y+7)/8,1)
	rd.compute_list_end()
	if meter and rd.buffer_get_data_async(histogram,receive_histogram.bind(stamp),0,64*4)!=OK:
		mutex.lock()
		waiting=false
		mutex.unlock()
	index=1-index
	previous=eye
	tangent=tan_xy
	exposure=params.z
