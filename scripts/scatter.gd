extends RefCounted

const Program = preload("res://shaders/scatter.glsl")
const FINE := ["fescue","bentgrass","ryegrass","dock","daisies","pebbles"] + preload("res://scripts/vegetation.gd").ROCK_SITES
var rd: RenderingDevice
var shader := RID()
var pipeline := RID()
var entries := {}
var queue := {}
var lock := Mutex.new()


# A range is removed from the scenario immediately on exit. Server RIDs
# outlive the last dispatch referencing them, including indirect commands.
class ScatterRange extends Node3D:
	var owner_pass
	var mesh: Mesh
	var data: PackedFloat32Array
	var box: AABB
	var draws: Array[RID] = []
	var instance := RID()
	var active := 0
	var ready_slot := -1
	var candidate := RID()
	var prior := RID()
	var center := Vector3.ZERO

	func _enter_tree() -> void:
		for i in 2:
			var mm := RenderingServer.multimesh_create()
			RenderingServer.multimesh_allocate_data(mm,data.size()/16,RenderingServer.MULTIMESH_TRANSFORM_3D,false,true,true)
			RenderingServer.multimesh_set_mesh(mm,mesh.get_rid())
			RenderingServer.multimesh_set_custom_aabb(mm,box)
			RenderingServer.multimesh_set_buffer(mm,data)
			draws.append(mm)
		instance = RenderingServer.instance_create2(draws[0],get_world_3d().scenario)
		RenderingServer.instance_geometry_set_cast_shadows_setting(instance,RenderingServer.SHADOW_CASTING_SETTING_OFF)
		RenderingServer.instance_set_visible(instance,is_visible_in_tree())
		owner_pass.entries[get_instance_id()] = self

	func _notification(what: int) -> void:
		if what==NOTIFICATION_VISIBILITY_CHANGED and instance.is_valid():
			RenderingServer.instance_set_visible(instance,is_visible_in_tree())

	func _exit_tree() -> void:
		owner_pass.entries.erase(get_instance_id())
		owner_pass.lock.lock()
		owner_pass.queue.erase(get_instance_id())
		owner_pass.lock.unlock()
		RenderingServer.free_rid(instance)
		instance = RID()
		RenderingServer.call_on_render_thread(owner_pass.release.bind(draws,candidate,prior))


func attach(group: Node3D, source, key: String, bounds: AABB) -> void:
	var item := ScatterRange.new()
	item.owner_pass = self
	item.mesh = source.brushes.meshes[key]
	item.box = bounds
	item.center = bounds.get_center()
	item.data = source.buffers[key]
	source.buffers.erase(key)
	group.add_child(item)


func initialize(device: RenderingDevice) -> void:
	rd = device
	shader = rd.shader_create_from_spirv(Program.get_spirv())
	if shader.is_valid():
		pipeline = rd.compute_pipeline_create(shader)


func release(draws: Array[RID], source: RID, history: RID) -> void:
	for rid: RID in draws:
		RenderingServer.free_rid(rid)
	for rid: RID in [source,history]:
		if rid.is_valid():
			rd.free_rid(rid)


func close() -> void:
	for rid: RID in [pipeline,shader]:
		if rid.is_valid():
			rd.free_rid(rid)


# Only the main thread changes the active draw. A slow render frame
# leaves both the instance list and its matching command untouched.
func publish(eye: Vector3, budget) -> void:
	var next := {}
	lock.lock()
	for key in entries:
		var item: ScatterRange = entries[key]
		if item.ready_slot>=0:
			item.active = item.ready_slot
			item.ready_slot = -1
			RenderingServer.instance_set_base(item.instance,item.draws[item.active])
		if not item.is_visible_in_tree() or item.center.distance_squared_to(eye)>1024.:
			continue
		if not item.candidate.is_valid() and not budget.reserve(item.data.size()*4,item.data.size()*4,2):
			continue
		next[key] = item
	queue = next
	lock.unlock()


func compact(clip: Projection, pose: Transform3D, size: Vector2i, hierarchy: RID, reusable: bool) -> void:
	if not pipeline.is_valid() or not lock.try_lock():
		return
	var constants := PackedFloat32Array()
	for column: Vector4 in [clip.x,clip.y,clip.z,clip.w]:
		constants.append_array(PackedFloat32Array([column.x,column.y,column.z,column.w]))
	var eye := pose.origin
	constants.append_array(PackedFloat32Array([eye.x,eye.y,eye.z,float(reusable)]))
	var packets := []
	for item: ScatterRange in queue.values():
		if item.ready_slot>=0:
			continue
		var mm := item.draws[1-item.active]
		var output := RenderingServer.multimesh_get_buffer_rd_rid(mm)
		var commands := RenderingServer.multimesh_get_command_buffer_rd_rid(mm)
		if not output.is_valid() or not commands.is_valid():
			continue
		if not item.candidate.is_valid():
			var bytes := item.data.to_byte_array()
			item.candidate = rd.storage_buffer_create(bytes.size(),bytes)
			item.prior = rd.storage_buffer_create(item.data.size()/4)
			rd.buffer_clear(item.prior,0,item.data.size()/4)
		var bindings: Array[RDUniform] = []
		for rid: RID in [item.candidate,output,commands,hierarchy,item.prior]:
			var u := RDUniform.new()
			u.binding = bindings.size()
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE if u.binding==3 else RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
			u.add_id(rid)
			bindings.append(u)
		var table := UniformSetCacheRD.get_cache(shader,0,bindings)
		var bounds := item.mesh.get_aabb()
		var push := constants.to_byte_array()
		var radius := bounds.position.abs().max(bounds.end.abs()).length()
		push.append_array(PackedFloat32Array([minf(bounds.size.x,bounds.size.z),0.,0.,radius]).to_byte_array())
		push.append_array(PackedInt32Array([size.x,size.y,item.data.size()/16,item.mesh.get_surface_count()]).to_byte_array())
		packets.append([table,push])
		item.ready_slot = 1-item.active
	if not packets.is_empty():
		var list := rd.compute_list_begin()
		rd.compute_list_bind_compute_pipeline(list,pipeline)
		for packet in packets:
			rd.compute_list_bind_uniform_set(list,packet[0],0)
			rd.compute_list_set_push_constant(list,packet[1],112)
			rd.compute_list_dispatch(list,1,1,1)
		rd.compute_list_end()
	lock.unlock()
