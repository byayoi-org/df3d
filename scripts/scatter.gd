extends RefCounted

const Program = preload("res://shaders/scatter.glsl")
const FINE := ["fescue","bentgrass","ryegrass","dock","daisies","pebbles"] + preload("res://scripts/vegetation.gd").ROCK_SITES + preload("res://scripts/vegetation.gd").SHRUBS + preload("res://scripts/vegetation.gd").DRY_SHRUBS + ["stone_corbel","stone_belt","stone_joint","stone_end"]
var rd: RenderingDevice
var shader := RID()
var pipeline := RID()
var entries := {}
var queue := {}
var lock := Mutex.new()
var pose := Transform3D.IDENTITY
var lens := Projection()
var damage: Array[AABB] = []
var projection := -1


# Source stays available to the main thread on a cut or turn. The render
# thread owns all writes to the indirect buckets until a complete exchange.
class Resources:
	var source := RID()
	var prior := RID()
	var counts := RID()
	var hierarchy := RID()
	var tables := [[],[]]
	var draws: Array[RID] = []
	var count := 0
	var bounds: AABB
	var ready_slot := -1
	var ready_serial := -1
	var inflight := false


class ScatterRange extends Node3D:
	var owner_pass
	var mesh: Mesh
	var data: PackedFloat32Array
	var box: AABB
	var draws: Array[RID] = []
	var instances: Array[RID] = []
	var source := RID()
	var active := 0
	var gpu := Resources.new()
	var conservative := true
	var fresh := true
	var revision := 0

	func _enter_tree() -> void:
		gpu.count = data.size()>>4
		var fixed: Array = mesh.get_meta(&"fixed_lods",[mesh])
		for i in 1+2*fixed.size():
			var mm := RenderingServer.multimesh_create()
			RenderingServer.multimesh_allocate_data(mm,gpu.count,RenderingServer.MULTIMESH_TRANSFORM_3D,false,true,i!=0)
			var prototype: Mesh = mesh if not i else fixed[(i-1)%fixed.size()]
			RenderingServer.multimesh_set_mesh(mm,prototype.get_rid())
			RenderingServer.multimesh_set_custom_aabb(mm,box)
			if i:
				draws.append(mm)
			else:
				source = mm
				RenderingServer.multimesh_set_buffer(mm,data)
			if i<=fixed.size():
				var instance := RenderingServer.instance_create2(mm,get_world_3d().scenario)
				RenderingServer.instance_geometry_set_cast_shadows_setting(instance,RenderingServer.SHADOW_CASTING_SETTING_OFF)
				instances.append(instance)
		gpu.draws = draws
		gpu.bounds = mesh.get_aabb()
		gpu.source = source
		show_draw()

	func enter_view() -> void:
		owner_pass.entries[get_instance_id()] = self

	func leave_view() -> void:
		owner_pass.entries.erase(get_instance_id())
		owner_pass.lock.lock()
		owner_pass.queue.erase(get_instance_id())
		owner_pass.lock.unlock()
		# The renderer can see the patch again before its next notification.
		# Keep the full source available and ignore any old in-flight result.
		fresh = true
		if not conservative:
			conservative = true
			show_draw()

	func show_draw() -> void:
		for i in instances.size():
			RenderingServer.instance_set_visible(instances[i],is_visible_in_tree() and (conservative==(i==0)))

	func _notification(what: int) -> void:
		if what==NOTIFICATION_VISIBILITY_CHANGED:
			fresh = true
			conservative = true
			show_draw()

	func _exit_tree() -> void:
		leave_view()
		for instance in instances:
			RenderingServer.free_rid(instance)
		instances.clear()
		RenderingServer.call_on_render_thread(owner_pass.release.bind(gpu,draws+[source]))


func attach(group: Node3D, source, key: String, bounds: AABB) -> void:
	if source.buffers[key].size()<16*48 or (not source.brushes.meshes[key].has_meta(&"fixed_lods") and not key.begins_with("stone_") and key!="pebbles"):
		return
	# One notifier per patch, independent of the indirect instance counts.
	# Even an entirely empty output can wake up when a wall is removed.
	var view := group.get_node_or_null("ScatterVisibility") as VisibleOnScreenNotifier3D
	if not view:
		view = VisibleOnScreenNotifier3D.new()
		view.name = "ScatterVisibility"
		view.aabb = bounds
		group.add_child(view)
	var item := ScatterRange.new()
	item.owner_pass = self
	item.mesh = source.brushes.meshes[key]
	item.box = bounds
	item.data = source.buffers[key]
	source.buffers.erase(key)
	view.screen_entered.connect(item.enter_view)
	view.screen_exited.connect(item.leave_view)
	if key not in ["fescue","bentgrass","ryegrass","daisies","dock","pebbles"]:
		var caster := MultiMeshInstance3D.new()
		var proxy := MultiMesh.new()
		proxy.transform_format = MultiMesh.TRANSFORM_3D
		proxy.use_custom_data = true
		proxy.mesh = item.mesh
		proxy.instance_count = item.data.size()>>4
		proxy.buffer = item.data
		if proxy.mesh.has_meta(&"ray_geometry"):
			preload("res://scripts/ray_scene.gd").batch(proxy,key,item.data)
			var casters: Array = group.get_meta(&"scatter_casters",[])
			casters.append(proxy)
			group.set_meta(&"scatter_casters",casters)
		caster.multimesh = proxy
		caster.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		item.add_child(caster)
	group.add_child(item)


func initialize(device: RenderingDevice) -> void:
	rd = device
	shader = rd.shader_create_from_spirv(Program.get_spirv())
	if shader.is_valid():
		pipeline = rd.compute_pipeline_create(shader)


func release(item, draws: Array) -> void:
	for rid: RID in draws:
		RenderingServer.free_rid(rid)
	if is_instance_valid(item):
		for rid: RID in [item.prior,item.counts]:
			if rid.is_valid():
				rd.free_rid(rid)


func close() -> void:
	for rid: RID in [pipeline,shader]:
		if rid.is_valid():
			rd.free_rid(rid)


func invalidate(changed: AABB) -> void:
	damage.append(changed.grow(.12))


func publish(budget, camera: Camera3D) -> void:
	var current := camera.get_camera_transform()
	var next_lens := camera.get_camera_projection()
	var reset := lens!=next_lens or camera.projection!=projection or current.basis.z.dot(pose.basis.z)<.96 or current.origin.distance_squared_to(pose.origin)>.64
	pose = current
	projection = camera.projection
	lens = next_lens
	var edits := damage
	damage = []
	if entries.is_empty():
		return
	var next := {}
	var height: float = budget.reference_height
	var scale := absf(camera.get_camera_projection().y.y)*height*.5
	if camera.projection==Camera3D.PROJECTION_ORTHOGONAL:
		scale = -scale
	for key in entries:
		var item: ScatterRange = entries[key]
		var changed := reset
		if not changed:
			var swept := item.box.expand(current.origin)
			for region: AABB in edits:
				if swept.intersects(region):
					changed = true
					break
		if changed:
			item.revision += 1
		lock.lock()
		var slot := item.gpu.ready_slot if item.gpu.ready_serial==item.revision else -1
		item.gpu.ready_slot = -1
		var waiting := item.gpu.inflight or queue.has(key)
		lock.unlock()
		if not item.is_visible_in_tree():
			continue
		if changed:
			item.fresh = true
		if slot>=0 and not item.fresh:
			item.active = slot
			var count := item.instances.size()-1
			for j in count:
				RenderingServer.instance_set_base(item.instances[j+1],item.draws[slot*count+j])
			if item.conservative:
				item.conservative = false
				item.show_draw()
		elif changed and not item.conservative:
			item.conservative = true
			item.show_draw()
		if not waiting:
			next[key] = [item.gpu,1-item.active,item.revision,not changed and not item.fresh,height,scale]
			item.fresh = false
	lock.lock()
	queue.merge(next)
	lock.unlock()


# The input and both output buffers live for the entire patch. Only a
# replacement depth hierarchy requires rebinding them on the render thread.
func bindings(item: Resources, slot: int, hierarchy: RID) -> Array:
	if item.hierarchy!=hierarchy:
		item.hierarchy = hierarchy
		item.tables = [[],[]]
	if not item.tables[slot].is_empty():
		return item.tables[slot]
	var candidate := RenderingServer.multimesh_get_buffer_rd_rid(item.source)
	if not candidate.is_valid():
		return []
	if not item.prior.is_valid():
		item.prior = rd.storage_buffer_create(item.count*4)
		rd.buffer_clear(item.prior,0,item.count*4)
		item.counts = rd.storage_buffer_create((((item.count+127)>>7)+item.count+1)*16)
	var bins := item.draws.size()>>1
	var tables := []
	for j in bins:
		var mm := item.draws[slot*bins+j]
		var output := RenderingServer.multimesh_get_buffer_rd_rid(mm)
		var commands := RenderingServer.multimesh_get_command_buffer_rd_rid(mm)
		if not output.is_valid() or not commands.is_valid():
			return []
		var uniforms: Array[RDUniform] = []
		for rid: RID in [candidate,output,commands,hierarchy,item.prior,item.counts]:
			var u := RDUniform.new()
			u.binding = uniforms.size()
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE if u.binding==3 else RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
			u.add_id(rid)
			uniforms.append(u)
		var table := UniformSetCacheRD.get_cache(shader,0,uniforms)
		if not table.is_valid():
			return []
		tables.append(table)
	item.tables[slot] = tables
	return tables


func compact(clip: Projection, current: Transform3D, size: Vector2i, hierarchy: RID, reusable: bool) -> void:
	if not pipeline.is_valid():
		return
	lock.lock()
	var batch := queue
	for row: Array in batch.values():
		row[0].inflight = true
	queue = {}
	lock.unlock()
	if batch.is_empty():
		return
	var constants := PackedFloat32Array()
	for column: Vector4 in [clip.x,clip.y,clip.z,clip.w]:
		constants.append_array(PackedFloat32Array([column.x,column.y,column.z,column.w]))
	var eye := current.origin
	var packets := []
	for row: Array in batch.values():
		var item: Resources = row[0]
		if not is_instance_valid(item):
			continue
		var count := item.count
		var groups := (count+127)>>7
		var tables := bindings(item,row[1],hierarchy)
		if tables.is_empty():
			lock.lock()
			item.inflight = false
			lock.unlock()
			continue
		var bounds := item.bounds
		var radius := bounds.position.abs().max(bounds.end.abs()).length()
		var push := constants.to_byte_array()
		push.append_array(PackedFloat32Array([eye.x,eye.y,eye.z,float(reusable and row[3]),
			minf(bounds.size.x,bounds.size.z),row[4],row[5],radius]).to_byte_array())
		push.append_array(PackedInt32Array([size.x,size.y,count,1,0,0,tables.size(),Time.get_ticks_msec()&0xfffff]).to_byte_array())
		packets.append([tables,push,groups,row])
	if packets.is_empty():
		return
	var list := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(list,pipeline)
	for stage in 3:
		if stage:
			rd.compute_list_add_barrier(list)
		for packet in packets:
			var push: PackedByteArray = packet[1]
			push.encode_u32(112,stage)
			for j in (packet[0].size() if stage==2 else 1):
				push.encode_u32(116,j)
				rd.compute_list_bind_uniform_set(list,packet[0][j],0)
				rd.compute_list_set_push_constant(list,push,128)
				rd.compute_list_dispatch(list,1 if stage==1 else packet[2],1,1)
	rd.compute_list_end()
	lock.lock()
	for packet in packets:
		var row: Array = packet[3]
		if is_instance_valid(row[0]):
			row[0].inflight = false
			row[0].ready_slot = row[1]
			row[0].ready_serial = row[2]
	lock.unlock()
