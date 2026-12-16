extends RefCounted

const Rays = preload("res://scripts/ray_scene.gd")
const Cages = preload("res://scripts/cages.gd")
const CAGE := ["face_cage","hand_cage","figure_cloak","mantle_cage"]
const FORMAT := (Mesh.ARRAY_CUSTOM_RGBA8_UNORM<<Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)|(Mesh.ARRAY_CUSTOM_RG_HALF<<Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)|(Mesh.ARRAY_CUSTOM_RGBA8_UNORM<<Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT)
const MIB := 1048576
var directory := {}
var names := {}
var models := {}
var available := {}
var active := {}
var memory := 0
var path: String
var brushes: Dictionary
var material: Material
var rock: Material
var transfer
var readers := []
var pending := {}
var wanted := {}
var used := {}
var revision := 0
var updates := {}
var failure := ""
var ready := false


static func compiler(method: StringName, data: PackedByteArray) -> PackedByteArray:
	return ClassDB.class_call_static(&"FortressScene",method,data)


func identity(key: String) -> int:
	return int(directory[key].id) if directory.has(key) else hash(key)


func bounds(key: String) -> AABB:
	if not directory.has(key):
		return brushes[key].get_aabb()
	return directory[key].box


func define(key: String, record: Dictionary, base: int, mask: int) -> PackedByteArray:
	var id := int(record.id)
	names[id] = key
	available[key] = mask
	record.base = base
	var data := PackedInt64Array([id]).to_byte_array()
	var box: AABB = record.box
	data.append_array(PackedVector3Array([box.position,box.end]).to_byte_array())
	data.append_array(PackedInt32Array([record.materials[0],int(record.silhouette),record.optical.back(),record.ray.back(),record.levels.size(),base,mask]).to_byte_array())
	for lod: Dictionary in record.levels:
		data.append_array(PackedInt64Array([lod.offset]).to_byte_array())
		data.append_array(PackedFloat32Array([lod.error]).to_byte_array())
		data.append_array(PackedInt32Array([lod.length,lod.indices]).to_byte_array())
	var joints: Array = record.anchors.joints
	data.append_array(PackedInt32Array([joints.size()]).to_byte_array())
	for joint: Dictionary in joints:
		data.append_array(PackedFloat32Array(joint.axis+joint.origin+joint.sweep+[0.]).to_byte_array())
	return data


func register(file: FileAccess, rows: Dictionary, meshes: Dictionary, furniture: Material, stone: Material, uploads) -> void:
	path = file.get_path()
	brushes = meshes
	transfer = uploads
	material = furniture
	rock = stone
	directory = rows
	var data := PackedByteArray()
	var detail := 1
	for key: String in rows:
		var record: Dictionary = rows[key]
		var b: Array = record.bounds
		var lo := Vector3(b[0],b[1],b[2])/3.2
		record.box = AABB(lo,Vector3(b[3],b[4],b[5])/3.2-lo)
		file.seek(int(record.collision))
		record.contacts = file.get_buffer(24*int(record.shapes)).to_vector3_array()
		record.trim = 1 if key.begins_with("door") else (2 if key=="goblet" else 0)
		record.page = detail if record.has("detail") else 0
		detail += int(record.page!=0)
		var chain := []
		chain.resize(record.levels.size())
		models[key] = chain
		if key in CAGE:
			Cages.parts[key] = chain
		data.append_array(define(key,record,chain.size()-1,0))
	compiler(&"library",data)


class Reader:
	var path: String
	var jobs := []
	var packets := []
	var size := 0
	var task := -1
	var failure := ""

	func decode() -> void:
		var file := FileAccess.open(path,FileAccess.READ)
		if not file:
			failure = path
			return
		var start := -1
		var block := PackedByteArray()
		for j in jobs.size():
			var job: Array = jobs[j]
			var key: String = job[0]
			var lod: Dictionary = job[2]
			var offset := int(lod.offset)
			if start<0 or offset>=start+block.size():
				start = offset
				var end := offset+int(lod.length)
				for k in range(j+1,jobs.size()):
					var after: Dictionary = jobs[k][2]
					if int(after.offset)!=end:
						break
					end += int(after.length)
				file.seek(start)
				block = file.get_buffer(end-start)
				if block.size()!=end-start:
					failure = key
					return
			var n := int(lod.vertices)
			var a := offset-start
			var data := []
			data.resize(Mesh.ARRAY_MAX)
			data[Mesh.ARRAY_VERTEX] = block.slice(a,a+12*n).to_vector3_array()
			data[Mesh.ARRAY_NORMAL] = block.slice(a+12*n,a+24*n).to_vector3_array()
			data[Mesh.ARRAY_TANGENT] = block.slice(a+24*n,a+40*n).to_float32_array()
			data[Mesh.ARRAY_TEX_UV] = block.slice(a+40*n,a+48*n).to_vector2_array()
			var uv := block.slice(a+48*n,a+56*n).to_vector2_array()
			if job[3]>0:
				for i in n:
					uv[i].y = job[3]*4+job[4]
			data[Mesh.ARRAY_TEX_UV2] = uv
			data[Mesh.ARRAY_CUSTOM0] = block.slice(a+56*n,a+60*n)
			data[Mesh.ARRAY_CUSTOM1] = block.slice(a+60*n,a+64*n)
			data[Mesh.ARRAY_CUSTOM2] = block.slice(a+64*n,a+68*n)
			data[Mesh.ARRAY_INDEX] = block.slice(a+68*n,a+68*n+4*int(lod.indices)).to_int32_array()
			if key in CAGE:
				packets.append(data)
				continue
			var pieces := []
			var stone := key.begins_with("stone_") or key=="tree_root"
			for part: Dictionary in lod.ray_parts:
				var pos := int(part.offset)-start
				var idx := pos+12*int(part.vertices)
				var paint := idx+4*int(part.indices)
				var piece := {"key":"%s/%d/%d"%[key,job[1],pieces.size()],"flags":0 if stone else Rays.PAINTED,
					"vertices":block.slice(pos,idx).to_vector3_array(),"indices":block.slice(idx,paint).to_int32_array()}
				if not stone:
					piece.lookup = block.slice(paint,paint+8*int(part.vertices))
				pieces.append(piece)
			var builder := preload("res://scripts/model_jobs.gd").Geometry.new()
			builder.partition(0,data,{})
			packets.append({"parts":builder.parts,"pieces":pieces,"stone":stone,"cursor":0})


func request(queue: Array, key: String, index: int) -> void:
	if models[key][index]!=null or pending.has([key,index]):
		return
	var row: Dictionary = directory[key]
	queue.append([key,index,row.levels[index],row.page,row.trim])


func prefetch(queue: Array) -> void:
	while not queue.is_empty() and readers.size()<3:
		var reader := Reader.new()
		reader.path = path
		while not queue.is_empty() and reader.size<5*MIB:
			var job: Array = queue.pop_front()
			if pending.has([job[0],job[1]]):
				continue
			reader.size += int(job[2].length)
			reader.jobs.append(job)
		if reader.jobs.is_empty():
			continue
		if not transfer.budget.queue_read(reader.size*2):
			queue.append_array(reader.jobs)
			return
		for job: Array in reader.jobs:
			pending[[job[0],job[1]]] = true
		reader.jobs.sort_custom(func(a,b): return a[2].offset<b[2].offset)
		reader.task = preload("res://scripts/scene_work.gd").add(reader.decode,false,"Prototype geometry")
		readers.append(reader)


func read() -> bool:
	var queue := []
	for key: String in directory:
		var row: Dictionary = directory[key]
		if key in CAGE:
			for i in row.levels.size():
				request(queue,key,i)
		else:
			request(queue,key,row.base)
			if row.has("aperture") or key.get_slice("@",0) in ["door","hatch"]:
				if row.base>0:
					request(queue,key,0)
	queue.sort_custom(func(a,b): return a[2].offset<b[2].offset)
	while not queue.is_empty() or not readers.is_empty():
		prefetch(queue)
		publish(Time.get_ticks_usec()+3500,true)
		if not failure.is_empty():
			return false
		await transfer.tree.process_frame
		transfer.budget.begin()
	ready = true
	return true


static func depth_surface(mesh: ArrayMesh, arrays: Array) -> void:
	# Godot also uses this mesh for the depth prepass. Preserve the exact
	# surface order, indices and position bit patterns for every LOD.
	var stripped := []
	stripped.resize(Mesh.ARRAY_MAX)
	stripped[Mesh.ARRAY_VERTEX] = arrays[Mesh.ARRAY_VERTEX]
	stripped[Mesh.ARRAY_INDEX] = arrays[Mesh.ARRAY_INDEX]
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,stripped)


func residency(key: String) -> void:
	var record: Dictionary = directory[key]
	var choices := []
	var mask := 0
	var chain: Array = models[key]
	for i in chain.size():
		var mesh: ArrayMesh = chain[i]
		if mesh:
			mask |= 1<<i
			choices.append([float(record.levels[i].error),mesh.get_meta(&"ray_geometry"),record.silhouette])
	available[key] = mask
	if brushes.has(key):
		brushes[key].set_meta(&"purpose_levels",choices)
	var data := PackedInt64Array([record.id]).to_byte_array()
	data.append_array(PackedInt32Array([mask]).to_byte_array())
	compiler(&"model_residency",data)
	revision += 1
	updates[key] = revision


func publish(deadline: int, boot: bool) -> void:
	for reader: Reader in readers.duplicate():
		if reader.task!=-1:
			if not WorkerThreadPool.is_task_completed(reader.task):
				continue
			WorkerThreadPool.wait_for_task_completion(reader.task)
			reader.task = -1
			if reader.failure:
				failure = reader.failure
				return
		while not reader.jobs.is_empty():
			var job: Array = reader.jobs.front()
			var key: String = job[0]
			var level: int = job[1]
			var row: Dictionary = directory[key]
			if key in CAGE:
				models[key][level] = reader.packets.front()
			elif boot or wanted.has([key,level]):
				var item: Dictionary = reader.packets.front()
				if not item.has("mesh"):
					item.mesh = ArrayMesh.new()
					item.depth = ArrayMesh.new()
				var mesh: ArrayMesh = item.mesh
				while item.cursor<item.parts.size():
					var part: Array = item.parts[item.cursor]
					var bytes: int = part[3]+part[1][Mesh.ARRAY_VERTEX].size()*12+part[1][Mesh.ARRAY_INDEX].size()*4
					if not transfer.budget.reserve(bytes,bytes,2,boot):
						return
					mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,part[1],[],{},FORMAT)
					mesh.surface_set_material(item.cursor,rock if item.stone else material)
					depth_surface(item.depth,part[1])
					memory += bytes
					item.size = int(item.get("size",0))+bytes
					item.cursor += 1
					if Time.get_ticks_usec()>=deadline:
						return
				mesh.resource_name = key
				mesh.set_meta(&"allocation",item.size)
				mesh.custom_aabb = row.box
				mesh.shadow_mesh = item.depth
				mesh.set_meta(&"error_m",float(job[2].error))
				mesh.set_meta(&"ray_geometry",item.pieces)
				models[key][level] = mesh
				if level==row.base:
					brushes[key] = mesh
				residency(key)
				used[[key,level]] = Time.get_ticks_msec()
			else:
				# An off-route request may already own several paired
				# depth and colour surfaces. Retire the unpublished portion.
				var abandoned := int(reader.packets.front().get("size",0))
				if abandoned:
					memory = maxi(0,memory-abandoned)
					transfer.budget.retire(abandoned)
			pending.erase([key,level])
			reader.jobs.pop_front()
			reader.packets.pop_front()
			if Time.get_ticks_usec()>=deadline:
				return
		transfer.budget.finish_read(reader.size*2)
		readers.erase(reader)


func close() -> void:
	for reader: Reader in readers:
		if reader.task!=-1:
			WorkerThreadPool.wait_for_task_completion(reader.task)
		transfer.budget.finish_read(reader.size*2)
	readers.clear()


func release(id: int) -> void:
	active.erase(id)
	compiler(&"attach",PackedInt64Array([id]).to_byte_array())


func attach(draw: MultiMeshInstance3D, key: String, rows: PackedFloat32Array) -> void:
	if not models.has(key) or models[key].size()<2:
		return
	if not draw.is_inside_tree():
		draw.tree_entered.connect(attach.bind(draw,key,rows),CONNECT_ONE_SHOT)
		return
	var id := draw.get_instance_id()
	var base: int = directory[key].base
	draw.multimesh.set_meta(&"prototype_batch",id)
	var buffers := []
	buffers.resize(models[key].size())
	if active.has(id):
		buffers = active[id].buffers
		for pool in buffers:
			if pool and pool!=draw.multimesh:
				pool.visible_instance_count = 0
	else:
		draw.tree_exiting.connect(release.bind(id),CONNECT_ONE_SHOT)
	buffers[base] = draw.multimesh
	var layout := PackedByteArray()
	layout.resize(rows.size()>>4)
	layout.fill(base)
	var slots := PackedInt32Array()
	for i in layout.size():
		slots.append(i)
	active[id] = {"draw":draw,"key":key,"source":rows,"buffers":buffers,"layout":layout,"slots":slots}
	var data := PackedInt64Array([id,identity(key)]).to_byte_array()
	data.append_array(rows.to_byte_array())
	compiler(&"attach",data)


func articulate(mesh: MultiMesh, index: int, pose: Transform3D) -> void:
	Rays.hinge(mesh,index,pose)
	var id: int = mesh.get_meta(&"prototype_batch",0)
	if not active.has(id):
		mesh.set_instance_transform(index,pose)
		return
	var batch: Dictionary = active[id]
	batch.buffers[batch.layout[index]].set_instance_transform(batch.slots[index],pose)
	var b := pose.basis
	var p := pose.origin
	var rows := PackedFloat32Array([b.x.x,b.y.x,b.z.x,p.x,b.x.y,b.y.y,b.z.y,p.y,b.x.z,b.y.z,b.z.z,p.z])
	for k in 12:
		batch.source[index*16+k] = rows[k]
	var data := PackedInt64Array([id]).to_byte_array()
	data.append_array(PackedInt32Array([index]).to_byte_array())
	data.append_array(rows.to_byte_array())
	compiler(&"articulate",data)


func repaint(draw: MultiMeshInstance3D, rows: PackedFloat32Array, mask: PackedByteArray) -> void:
	var batch: Dictionary = active.get(draw.get_instance_id(),{})
	if not batch.is_empty():
		batch.source = rows
	for i in mask.size():
		if not mask[i]:
			continue
		var pool: MultiMesh = draw.multimesh if batch.is_empty() else batch.buffers[batch.layout[i]]
		var k := i*16+12
		pool.set_instance_custom_data(i if batch.is_empty() else batch.slots[i],Color(rows[k],rows[k+1],rows[k+2],rows[k+3]))


static func write_slot(mm: MultiMesh, slot: int, rows: PackedFloat32Array, i: int) -> void:
	i *= 16
	mm.set_instance_transform(slot,Transform3D(Vector3(rows[i],rows[i+4],rows[i+8]),Vector3(rows[i+1],rows[i+5],rows[i+9]),
		Vector3(rows[i+2],rows[i+6],rows[i+10]),Vector3(rows[i+3],rows[i+7],rows[i+11])))
	mm.set_instance_custom_data(slot,Color(rows[i+12],rows[i+13],rows[i+14],rows[i+15]))


func move(batch: Dictionary, data: PackedByteArray, pos: int) -> void:
	var index := data.decode_u32(pos)
	var old := data.decode_u16(pos+4)
	var level := data.decode_u16(pos+6)
	var hole := data.decode_u32(pos+8)
	var tail := data.decode_u32(pos+12)
	var count := data.decode_u32(pos+16)
	var slot := data.decode_u32(pos+20)
	var source: MultiMesh = batch.buffers[old]
	if hole<count:
		write_slot(source,hole,batch.source,tail)
		batch.slots[tail] = hole
	source.visible_instance_count = count
	var pool: MultiMesh = batch.buffers[level]
	if pool==null:
		pool = MultiMesh.new()
		pool.transform_format = MultiMesh.TRANSFORM_3D
		pool.use_custom_data = true
		pool.instance_count = batch.layout.size()
		var node := MultiMeshInstance3D.new()
		node.multimesh = pool
		node.cast_shadow = batch.draw.cast_shadow
		node.extra_cull_margin = batch.draw.extra_cull_margin
		batch.draw.add_child(node)
		batch.buffers[level] = pool
	elif pool.instance_count<batch.layout.size():
		pool.instance_count = batch.layout.size()
	pool.mesh = models[batch.key][level]
	write_slot(pool,slot,batch.source,index)
	pool.visible_instance_count = slot+1
	batch.slots[index] = slot
	batch.layout[index] = level


var next_trim := 0
func update(viewer) -> void:
	var budget = viewer.frame_budget
	var camera: Camera3D = viewer.camera
	var h: float = budget.reference_height
	var ortho := camera.projection==Camera3D.PROJECTION_ORTHOGONAL
	var scale := h/camera.size if ortho else h/(2.*tan(deg_to_rad(camera.fov)*.5))
	var pose := camera.get_camera_transform()
	var p := pose.origin
	var d := -pose.basis.z
	var q := Vector3(-1000.,-1000.,-1000.)
	if viewer.selected!=null:
		q = Vector3(viewer.selected.x+.5,viewer.selected.z+.5,viewer.selected.y+.5)
	var now := Time.get_ticks_msec()
	var data := PackedFloat32Array([p.x,p.y,p.z,d.x,d.y,d.z,scale,camera.near,float(ortho),q.x,q.y,q.z]).to_byte_array()
	var quota := 18 if budget.cpu_busy else 72
	if not budget.reserve(quota*128,0,0):
		quota = 0
	data.append_array(PackedInt32Array([now,quota]).to_byte_array())
	for plane in camera.get_frustum():
		data.append_array(PackedFloat32Array([plane.normal.x,plane.normal.y,plane.normal.z,plane.d]).to_byte_array())
	var focus: Vector3 = viewer.detail_center()
	data.append_array(PackedFloat32Array([focus.x,viewer.lighting_level()+.45,focus.z,8. if budget.pressure else Rays.TILE_RADIUS]).to_byte_array())
	var swaps := compiler(&"choose",data)
	wanted.clear()
	var queue := []
	for pos in range(0,swaps.size()-31,32):
		var id := swaps.decode_u64(pos)
		if not id:
			var key: String = names[swaps.decode_u64(pos+8)]
			var level := swaps.decode_u32(pos+16)
			var ticket := [key,level]
			if models[key][level]!=null:
				used[ticket] = now
				continue
			wanted[ticket] = swaps.decode_float(pos+20)/maxf(1.,sqrt(directory[key].levels[level].length))
			request(queue,key,level)
		elif active.has(id):
			move(active[id],swaps,pos+8)
	if not budget.pressure and budget.upload>256*1024:
		queue.sort_custom(func(a,b): return wanted[[a[0],a[1]]]>wanted[[b[0],b[1]]])
		prefetch(queue)
	publish(Time.get_ticks_usec()+(150 if budget.cpu_busy else 450),false)
	if now>=next_trim:
		next_trim = now+450
		for batch: Dictionary in active.values():
			for pool: MultiMesh in batch.buffers:
				if not pool or not pool.mesh:
					continue
				if pool.visible_instance_count==0 and pool!=batch.draw.multimesh:
					pool.mesh = null
				elif pool.visible_instance_count!=0:
					used[[batch.key,models[batch.key].find(pool.mesh)]] = now
		for ticket: Array in used.keys():
			var key: String = ticket[0]
			var level: int = ticket[1]
			if not directory.has(key) or level<0 or level==directory[key].base or (not level and (directory[key].has("aperture") or key.get_slice("@",0) in ["door","hatch"])) or now-used[ticket]<(350 if budget.pressure else 5000):
				continue
			var old_mesh: ArrayMesh = models[key][level]
			if not old_mesh or not old_mesh.has_meta(&"allocation"):
				continue
			budget.retire(int(old_mesh.get_meta(&"allocation")))
			memory = maxi(0,memory-int(old_mesh.get_meta(&"allocation")))
			models[key][level] = null
			used.erase(ticket)
			residency(key)


func sculpture(key: String, packet: Dictionary, meshes: Dictionary, shader: Material) -> void:
	var levels := []
	var rows := []
	for arrays: Array in packet.streams:
		var i := levels.size()
		var mesh: ArrayMesh = packet.meshes[i]
		mesh.resource_name = key
		for j in mesh.get_surface_count():
			mesh.surface_set_material(j,shader)
		Rays.install_geometry(mesh,packet.geometry[i])
		var error: float = packet.errors[i]
		mesh.set_meta(&"error_m",error)
		rows.append({"offset":0,"length":0,"error":error,"indices":arrays[Mesh.ARRAY_INDEX].size()})
		levels.append(mesh)
	directory[key] = {"levels":rows,"id":(1<<50)+hash(key),"box":levels[0].get_aabb(),"materials":[0],
		"silhouette":true,"optical":[levels.size()-1],"ray":[0],"anchors":{"joints":[]}}
	compiler(&"library",define(key,directory[key],0,(1<<levels.size())-1))
	models[key] = levels
	meshes[key] = levels[0]
	residency(key)


func retire_model(key: String) -> void:
	if not models.has(key):
		return
	var id := identity(key)
	compiler(&"library",PackedInt64Array([id]).to_byte_array())
	names.erase(id)
	updates.erase(key)
	for i in models[key].size():
		used.erase([key,i])
	directory.erase(key)
	models.erase(key)
	available.erase(key)
