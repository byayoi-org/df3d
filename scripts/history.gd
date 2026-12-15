extends CompositorEffect

const CONTEXT:=&"df3d_history"
var rd:RenderingDevice
var shader:=RID()
var pipeline:=RID()
var sampler:=RID()
var previous:=Transform3D.IDENTITY
var tangent:=Vector2.ONE
var exposure:=1.0
var index:=0
var frames:=0
var clip:=Vector4(.01,100.,1.,.24)
var dirty:=AABB()
var discard_all:=true
var mutex:=Mutex.new()
var failed:=false
var read_sample:=false
var dump_path:=""
var sample:=PackedByteArray()
var sample_size:=Vector2i.ZERO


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
	var source:=RDShaderSource.new()
	source.source_compute=FileAccess.get_file_as_string("res://shaders/history.compute")
	var code:=rd.shader_compile_spirv_from_source(source)
	if code.compile_error_compute!="":
		failed=true
		push_error(code.compile_error_compute)
		return
	shader=rd.shader_create_from_spirv(code)
	pipeline=rd.compute_pipeline_create(shader)
	sampler=rd.sampler_create(RDSamplerState.new())


func update(camera:Camera3D,gain:float,weight:float) -> void:
	mutex.lock()
	clip=Vector4(camera.near,camera.far,gain,weight)
	mutex.unlock()


func measure(path:="") -> void:
	mutex.lock()
	sample.clear()
	dump_path=path
	read_sample=true
	mutex.unlock()


func reject(box:=AABB()) -> void:
	mutex.lock()
	if box.has_volume():
		dirty=dirty.merge(box) if dirty.has_volume() else box
	else:
		discard_all=true
	mutex.unlock()


func _notification(what:int) -> void:
	if what==NOTIFICATION_PREDELETE and rd:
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
			buffers.create_texture(CONTEXT,key,format,RenderingDevice.TEXTURE_USAGE_STORAGE_BIT|RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT,
				RenderingDevice.TEXTURE_SAMPLES_1,size,1,1,true,false)
	var scene:=data.get_render_scene_data()
	var eye:=scene.get_cam_transform()
	var projection:=scene.get_cam_projection()
	var tan_xy:=Vector2(1./projection.x.x,-1./projection.y.y)
	var relative:=previous.affine_inverse()*eye
	var rows:=relative.basis.transposed()
	mutex.lock()
	var params:=clip
	var reset:=discard_all or fresh
	var region:=dirty
	var measuring:=read_sample
	var path:=dump_path
	read_sample=false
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
		box.position.x,box.position.y,box.position.z,0.,
		box.end.x,box.end.y,box.end.z,0.]).to_byte_array()
	var textures:=[buffers.get_color_layer(0),buffers.get_depth_layer(0),buffers.get_texture(&"forward_clustered",&"normal_roughness"),
		buffers.get_texture(CONTEXT,"light"+str(index)),buffers.get_texture(CONTEXT,"light"+str(1-index)),
		buffers.get_texture(CONTEXT,"normal"+str(index)),buffers.get_texture(CONTEXT,"normal"+str(1-index))]
	textures.append(buffers.get_velocity_layer(0))
	textures.append(buffers.get_texture(CONTEXT,"material"+str(index)))
	textures.append(buffers.get_texture(CONTEXT,"material"+str(1-index)))
	var uniforms:Array[RDUniform]=[]
	for binding in textures.size():
		var u:=RDUniform.new()
		u.binding=binding
		if binding in [1,2,7]:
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
	if measuring:
		var pixels:=rd.texture_get_data(textures[6],0)
		if path!="":
			var file:=FileAccess.open(path,FileAccess.WRITE)
			if file:
				file.store_32(size.x)
				file.store_32(size.y)
				file.store_buffer(pixels)
				file.store_buffer(rd.texture_get_data(textures[4],0))
				file.close()
			else:
				push_error("Cannot write screen buffers")
		mutex.lock()
		sample_size=size
		sample=pixels
		mutex.unlock()
	index=1-index
	previous=eye
	tangent=tan_xy
	exposure=params.z
	frames+=1
