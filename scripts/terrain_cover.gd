extends RefCounted

# A packet belongs to exactly one floor. Each of its up to 64 child ranges
# has a unique bit, independent of primitive order and of the camera.
const MAX_BYTES := 448*1024
const SETTLE := 350
var groups := {}
var dirty := {}
var serial := 0
var job: Build
var task := -1
var active: Vector4i
var nodes: Array[Draw] = []
var next := 0


class Draw extends MeshInstance3D:
	var members: Dictionary
	var visible_members := 0

	func update_bounds(mask: Vector4) -> void:
		if visible_members==members.size():
			custom_aabb = AABB()
			return
		# Portal clipping can leave just one corner of a merged floor visible.
		# Cull that corner against the frustum and occluders, not the whole floor.
		var bounds := AABB()
		var first := true
		for slot: int in members:
			if int(mask[slot>>4]) & (1<<(slot&15)):
				var box: AABB = members[slot]
				bounds = box if first else bounds.merge(box)
				first = false
		custom_aabb = bounds.grow(.001)


class Build:
	var inputs := {}
	var outputs := []
	var revision := 0

	# Neighbouring slots should share a draw even at a row break. Interleave
	# their X/Y bits so splitting at MAX_BYTES keeps the mesh bounds local.
	static func spatial_order(slot: int) -> int:
		var result := 0
		for bit in 3:
			result |= ((slot>>bit)&1)<<(2*bit)
			result |= ((slot>>(bit+3))&1)<<(2*bit+1)
		return result

	func combine() -> void:
		var keys := inputs.keys()
		keys.sort_custom(func(a: int,b: int): return spatial_order(a)<spatial_order(b))
		var vertices := PackedVector3Array()
		var normals := PackedVector3Array()
		var styles := PackedFloat32Array()
		var masks := PackedFloat32Array()
		var weather := PackedByteArray()
		var albedo := PackedByteArray()
		var slots := PackedVector2Array()
		var indices := PackedInt32Array()
		var ranges := {}
		var total := 0
		var footprint := Rect2i()
		for key in keys:
			var cell := Vector2i(key&7,key>>3)
			var chunks: Array = inputs[key]
			for chunk: Array in chunks:
				var arrays: Array = chunk[1]
				var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
				var size: int = chunk[0]+8*points.size()
				if arrays[Mesh.ARRAY_CUSTOM3]==null:
					size += points.size()*4
				# Avoid spanning empty space between disjoint towers in one draw.
				if total and (total+size>MAX_BYTES or not footprint.grow(1).has_point(cell)):
					outputs.append([total,vertices,normals,styles,masks,slots,indices,ranges,weather,albedo])
					vertices = PackedVector3Array()
					normals = PackedVector3Array()
					styles = PackedFloat32Array()
					masks = PackedFloat32Array()
					weather = PackedByteArray()
					albedo = PackedByteArray()
					slots = PackedVector2Array()
					indices = PackedInt32Array()
					ranges = {}
					total = 0
				var tile := Rect2i(cell,Vector2i.ONE)
				footprint = footprint.merge(tile) if total else tile
				var translation := Vector3(cell.x*8,0,cell.y*8)
				var start := vertices.size()
				var bounds: AABB = ranges.get(key,AABB(points[0]+translation,Vector3.ZERO))
				for point: Vector3 in points:
					var position := point+translation
					vertices.append(position)
					bounds = bounds.expand(position)
					slots.append(Vector2(key+1,0))
				normals.append_array(arrays[Mesh.ARRAY_NORMAL])
				styles.append_array(arrays[Mesh.ARRAY_CUSTOM0])
				masks.append_array(arrays[Mesh.ARRAY_CUSTOM1])
				weather.append_array(arrays[Mesh.ARRAY_CUSTOM2])
				if arrays[Mesh.ARRAY_CUSTOM3]==null:
					albedo.resize(albedo.size()+points.size()*4)
				else:
					albedo.append_array(arrays[Mesh.ARRAY_CUSTOM3])
				for i in arrays[Mesh.ARRAY_INDEX]:
					indices.append(start+i)
				ranges[key] = bounds
				total += size
		if total:
			outputs.append([total,vertices,normals,styles,masks,slots,indices,ranges,weather,albedo])


func register(detail: Node3D, page: Vector3i, tier: int) -> void:
	if tier>=0 or not detail.has_meta(&"streams"):
		return
	var shift := 2 if tier==-1 else 3
	var width := 1<<shift
	var owner := Vector4i(page.x>>shift,page.y>>shift,page.z,width)
	var slot := page.x%width+8*(page.y%width)
	var group: Dictionary = groups.get_or_add(owner,{"parts":{},"draws":[],"revision":0,"mask":Vector4.ZERO,"ground":Vector4.ZERO})
	group.parts[slot] = detail
	serial += 1
	group.revision = serial
	detail.set_meta(&"domain",Vector2i(slot,width))
	detail.visibility_changed.connect(change.bind(owner,slot,detail))
	dirty[owner] = Time.get_ticks_msec()+SETTLE


func change(owner: Vector4i, slot: int, detail: Node3D) -> void:
	if not groups.has(owner):
		return
	var group: Dictionary = groups[owner]
	if group.parts.get(slot)!=detail:
		return
	ground_changed(detail)
	set_bit(group,slot,detail.is_visible_in_tree() and detail.get_meta(&"merged",false))


static func group_at(origin: Vector3, width: int) -> Vector4i:
	var span := width*8
	return Vector4i(int(origin.x/span),int(origin.z/span),int(origin.y),width)


func ground_changed(detail: Node3D) -> void:
	if not detail or not detail.has_meta(&"domain"):
		return
	var domain: Vector2i = detail.get_meta(&"domain")
	var key := group_at(detail.position,domain.y)
	if not groups.has(key) or groups[key].parts.get(domain.x)!=detail:
		return
	var group: Dictionary = groups[key]
	var lane := domain.x>>4
	var bit := 1<<(domain.x&15)
	var before: Vector4 = group.ground
	var ground_mask := before
	var enabled := detail.get_parent().has_node("Dressing")
	ground_mask[lane] = float(int(before[lane])|bit if enabled else int(before[lane])&~bit)
	if ground_mask==before:
		return
	group.ground = ground_mask
	for node: Draw in group.draws:
		if node.members.has(domain.x):
			node.set_instance_shader_parameter(&"ground_children",ground_mask)


func set_bit(group: Dictionary, slot: int, enabled: bool) -> void:
	var mask: Vector4 = group.mask
	var lane := slot>>4
	var bit := 1<<(slot&15)
	var value := int(mask[lane])
	mask[lane] = float(value|bit if enabled else value&~bit)
	if mask==group.mask:
		return
	group.mask = mask
	for node: Draw in group.draws:
		if not node.members.has(slot):
			continue
		node.visible_members += 1 if enabled else -1
		node.visible = node.visible_members>0
		if node.visible:
			node.update_bounds(mask)
			node.set_instance_shader_parameter(&"child_ranges",mask)


func remove(part: Node3D) -> void:
	var detail := part.get_node_or_null("Detail") as Node3D
	if not detail or not detail.has_meta(&"domain"):
		return
	var domain: Vector2i = detail.get_meta(&"domain")
	var owner := group_at(detail.position,domain.y)
	var group: Dictionary = groups[owner]
	set_bit(group,domain.x,false)
	group.parts.erase(domain.x)
	serial += 1
	group.revision = serial
	if group.parts.is_empty():
		free_draws(group.draws)
		groups.erase(owner)
		dirty.erase(owner)
	else:
		dirty[owner] = Time.get_ticks_msec()+SETTLE


func free_draws(draws: Array) -> void:
	for node: MeshInstance3D in draws:
		node.visible = false
		node.queue_free()
	draws.clear()


func clear() -> void:
	for group: Dictionary in groups.values():
		free_draws(group.draws)
	groups.clear()
	dirty.clear()
	free_draws(nodes)
	if job:
		job.revision = -1


func close() -> void:
	clear()
	if task!=-1:
		WorkerThreadPool.wait_for_task_completion(task)
		task = -1
	job = null


func pump(terrain, deadline: int) -> void:
	if task!=-1:
		if not WorkerThreadPool.is_task_completed(task):
			return
		WorkerThreadPool.wait_for_task_completion(task)
		task = -1
	if job:
		if not groups.has(active) or groups[active].revision!=job.revision or terrain.budget.critical:
			free_draws(nodes)
			job = null
			return
		while next<job.outputs.size():
			if Time.get_ticks_usec()>=deadline:
				return
			var row: Array = job.outputs[next]
			if not terrain.budget.reserve(row[0],row[0],0):
				return
			var arrays := []
			arrays.resize(Mesh.ARRAY_MAX)
			arrays[Mesh.ARRAY_VERTEX] = row[1]
			arrays[Mesh.ARRAY_NORMAL] = row[2]
			arrays[Mesh.ARRAY_CUSTOM0] = row[3]
			arrays[Mesh.ARRAY_CUSTOM1] = row[4]
			arrays[Mesh.ARRAY_CUSTOM2] = row[8]
			arrays[Mesh.ARRAY_CUSTOM3] = row[9]
			arrays[Mesh.ARRAY_TEX_UV2] = row[5]
			arrays[Mesh.ARRAY_INDEX] = row[6]
			var node := Draw.new()
			node.mesh = terrain.surface.mesh_from(arrays)
			node.members = row[7]
			node.set_instance_shader_parameter(&"ground_mode",2)
			node.position = Vector3(active.x*active.w*8,active.z,active.y*active.w*8)
			node.visible = false
			terrain.root.add_child(node)
			nodes.append(node)
			next += 1
		var group: Dictionary = groups[active]
		free_draws(group.draws)
		group.draws = nodes
		nodes = []
		group.mask = Vector4.ZERO
		group.ground = Vector4.ZERO
		for slot in group.parts:
			var detail: Node3D = group.parts[slot]
			if not detail.get_meta(&"merged",false):
				for child: MeshInstance3D in detail.get_children():
					child.visible = false
					child.queue_free()
				if detail.has_meta(&"ray_surfaces"):
					detail.remove_meta(&"ray_surfaces")
				detail.set_meta(&"merged",true)
				terrain.ground.release(detail)
			change(active,slot,detail)
		job = null
	if terrain.budget.pressure or Time.get_ticks_usec()>=deadline:
		return
	var now := Time.get_ticks_msec()
	for owner: Vector4i in dirty:
		if now<dirty[owner]:
			continue
		var group: Dictionary = groups[owner]
		dirty.erase(owner)
		active = owner
		job = Build.new()
		job.revision = group.revision
		for slot in group.parts:
			job.inputs[slot] = group.parts[slot].get_meta(&"streams")
		next = 0
		task = preload("res://scripts/scene_work.gd").add(job.combine,false,"Floor mesh")
		break
