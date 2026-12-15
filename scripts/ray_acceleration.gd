extends RefCounted

# Runs entirely on Godot's render thread. BLAS keys name immutable mesh
# sections, TLAS slots name poses in a single published scene.
const Sources = preload("res://scripts/ray_scene.gd")
const INPUT := RenderingDevice.BUFFER_CREATION_ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_BIT | RenderingDevice.BUFFER_CREATION_DEVICE_ADDRESS_BIT
const MAX_BYTES := 896*1024*1024
const MAX_UPLOAD := 1536*1024
const STRIDE := 32
const GRACE := 120
var rd: RenderingDevice
var tlas := RID()
var records := RID()
var pool := {}
var retiring := []
var membership := {}
var moving := {}
var actors := []
var revision := -1
var shadows := preload("res://scripts/shadow_pages.gd").new()
var has_mobile := false
var instances: Array[RDAccelerationStructureInstance] = []
var static_end := 0
var pending := {}
var additions := []
var queue := []
var estimate := 0
var frame := 0
var rebuild := false
var failed := false
var limited := false
var active := 0
var triangles := 0


func initialize(device: RenderingDevice) -> void:
	rd = device
	tlas = rd.tlas_create(Sources.MAX_INSTANCES,RenderingDevice.ACCELERATION_STRUCTURE_PREFER_FAST_BUILD_BIT)
	records = rd.storage_buffer_create(STRIDE*Sources.MAX_INSTANCES)
	failed = not tlas.is_valid() or not records.is_valid()


func release(entry: Dictionary) -> void:
	for rid: RID in [entry.blas,entry.vertices,entry.indices]:
		if rid.is_valid():
			rd.free_rid(rid)
	estimate -= entry.cost


func dispose() -> void:
	if tlas.is_valid():
		rd.free_rid(tlas)
		tlas = RID()
	if records.is_valid():
		rd.free_rid(records)
		records = RID()
	for entry in pool.values()+retiring:
		release(entry)
	pool.clear()
	active = 0


func commit(snapshot: Dictionary) -> void:
	# Keep stationary instance objects and their GPU records when only the
	# actors move. Unbuilt shapes join the same table once their BLAS exists.
	if revision!=snapshot.revision:
		revision = snapshot.revision
		shadows.commit(snapshot.fixed,pool,snapshot.truncated)
		has_mobile = false
		static_end = 0
		membership.clear()
		pending.clear()
		additions.clear()
		queue.clear()
		for row in snapshot.fixed:
			if row[3]&Sources.MOVING:
				has_mobile = true
			var mesh: Dictionary = row[0]
			if pool.has(mesh.key):
				additions.append(row)
			else:
				if not membership.has(mesh.key):
					queue.append(mesh)
				pending.get_or_add(mesh.key,[]).append(row)
			membership[mesh.key] = true
		queue.reverse()
	else:
		while not queue.is_empty() and queue.back().flags&Sources.MOVING:
			queue.pop_back()
	actors = snapshot.actors
	moving.clear()
	for row in actors:
		var mesh: Dictionary = row[0]
		moving[mesh.key] = true
		# A slot names a pose, never writable memory. Keep the prior RID
		# alive through TLAS replacement even when publications are skipped.
		if pool.has(mesh.key) and pool[mesh.key].pose!=mesh.pose:
			retiring.append(pool[mesh.key])
			pool.erase(mesh.key)
		if not pool.has(mesh.key):
			queue.append(mesh)
	limited = false
	rebuild = true


func build_blas(mesh: Dictionary, cost: int) -> bool:
	var vertices: PackedByteArray = mesh.vertices.to_byte_array()
	var indices: PackedByteArray = mesh.indices.to_byte_array()
	if mesh.has("lookup"):
		indices.append_array(mesh.lookup)
	elif mesh.has("colors"):
		indices.append_array(mesh.colors.to_byte_array())
	var vertex := rd.vertex_buffer_create(vertices.size(),vertices,INPUT)
	var index := rd.index_buffer_create(indices.size()/4,RenderingDevice.INDEX_BUFFER_FORMAT_UINT32,indices,false,INPUT)
	var blas := RID()
	if vertex.is_valid() and index.is_valid():
		var shape := RDAccelerationStructureGeometry.new()
		shape.vertex_buffer = vertex
		shape.vertex_format = RenderingDevice.DATA_FORMAT_R32G32B32_SFLOAT
		shape.vertex_stride = 12
		shape.vertex_count = mesh.vertices.size()
		shape.index_buffer = index
		shape.index_count = mesh.indices.size()
		shape.flags = RenderingDevice.ACCELERATION_STRUCTURE_GEOMETRY_OPAQUE_BIT
		var geometry: Array[RDAccelerationStructureGeometry] = [shape]
		blas = rd.blas_create(geometry,RenderingDevice.ACCELERATION_STRUCTURE_PREFER_FAST_BUILD_BIT if mesh.flags&Sources.MOVING else RenderingDevice.ACCELERATION_STRUCTURE_PREFER_FAST_TRACE_BIT)
	var entry := {"pose":mesh.get("pose",-1),"blas":blas,"vertices":vertex,"indices":index,"cost":cost,"last":frame}
	estimate += cost
	if not blas.is_valid() or rd.blas_build(blas)!=OK:
		release(entry)
		return false
	entry.vertex_address = rd.buffer_get_device_address(vertex)
	entry.index_address = rd.buffer_get_device_address(index)
	if not entry.vertex_address or not entry.index_address:
		release(entry)
		return false
	pool[mesh.key] = entry
	return true


func append_instance(row: Array, data: PackedByteArray, start: int) -> void:
	var shape: Dictionary = row[0]
	var entry: Dictionary = pool[shape.key]
	entry.last = frame
	var instance := RDAccelerationStructureInstance.new()
	instance.id = instances.size()
	instance.blas = entry.blas
	instance.transform = row[1]
	instance.mask = 4 if row[3]&Sources.EMITTER else (2 if row[3]&Sources.MOVING else 1)
	# Ray queries have no hit shaders. Godot requires a nonempty packed
	# range with count one and SBT offset zero for a single geometry.
	instance.hit_sbt_range = 1<<32
	var offset := (instance.id-start)*STRIDE
	data.encode_u64(offset,entry.vertex_address)
	data.encode_u64(offset+8,entry.index_address)
	var base: Color = row[2]
	data.encode_u32(offset+16,base.to_abgr32())
	data.encode_u32(offset+20,row[3])
	data.encode_u32(offset+24,row[5]&0xffffffff)
	data.encode_u32(offset+28,shape.indices.size() if shape.has("colors") or shape.has("lookup") else 0)
	instances.append(instance)


func publish() -> void:
	var start := static_end
	instances.resize(start)
	var data := PackedByteArray()
	data.resize((additions.size()+actors.size())*STRIDE)
	for row in additions:
		append_instance(row,data,start)
	additions.clear()
	static_end = instances.size()
	for row in actors:
		if pool.has(row[0].key):
			append_instance(row,data,start)
	active = 0
	if not instances.is_empty():
		var bytes := (instances.size()-start)*STRIDE
		if bytes and rd.buffer_update(records,start*STRIDE,bytes,data)!=OK:
			failed = true
			return
		if rd.tlas_build(tlas,instances)!=OK:
			failed = true
			return
		active = instances.size()
	rebuild = false


func advance(pressure: bool, busy: bool, budget) -> void:
	var limit := 16384 if busy or pressure or budget.ray_scale<1. or budget.idle_time<2. else 32768
	frame += 1
	triangles = 0
	var bytes := 0
	var groups := 0
	var available := MAX_BYTES/2 if pressure else MAX_BYTES
	limited = false
	while not queue.is_empty() and groups<(1 if busy else 12):
		var shape: Dictionary = queue.back()
		var input_bytes: int = shape.vertices.size()*12+shape.indices.size()*4
		if shape.has("lookup"):
			input_bytes += shape.lookup.size()
		elif shape.has("colors"):
			input_bytes += shape.colors.size()*4
		var count: int = shape.indices.size()/3
		# Include build scratch, device allocation alignment and the BVH.
		var cost := 65536+input_bytes+count*160
		if triangles+count>limit or bytes+input_bytes>MAX_UPLOAD:
			break
		if estimate+cost>available or not budget.reserve(input_bytes,cost,2):
			limited = true
			break
		queue.pop_back()
		if not build_blas(shape,cost):
			failed = true
			return
		if pending.has(shape.key):
			for row in pending[shape.key]:
				shadows.track(row[6],-1)
			additions.append_array(pending[shape.key])
			pending.erase(shape.key)
		triangles += count
		bytes += input_bytes
		groups += 1
		rebuild = true
	if rebuild:
		# Godot takes the complete instance array even when only a short
		# suffix of the material records needs writing.
		var count := static_end+additions.size()+actors.size()
		var upload := count*64+(additions.size()+actors.size())*STRIDE
		if not budget.reserve(upload,0,0,true):
			active = 0
			return
		publish()
		if not failed:
			for entry in retiring:
				release(entry)
			retiring.clear()
	# The replacement TLAS has dropped all old references before the
	# corresponding input buffers retire on the engine's frame timeline.
	if (pressure or limited or frame%30==0) and pool.size()>moving.size()+membership.size()-queue.size():
		for key in pool.keys():
			var entry: Dictionary = pool[key]
			if not membership.has(key) and not moving.has(key) and (pressure or limited or frame-entry.last>GRACE):
				pool.erase(key)
				release(entry)
