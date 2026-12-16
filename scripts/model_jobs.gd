extends RefCounted

# Keep the producer alive through its callable. Only packed arrays cross
# the worker boundary. Partition triangles, including every LOD, using
# their original vertex addresses so that the cut cannot open a seam.
const SLICE := 640*1024
class Geometry:
	var owner: RefCounted
	var operation: Callable
	var result: Dictionary
	var task := -1
	var parts := []
	var cursor := 0
	var meshes := []

	func piece(level: int, streams: Array, arrays: Array, vertex_map: Dictionary, keys: Array) -> void:
		if streams[0].is_empty():
			return
		var data := []
		data.resize(Mesh.ARRAY_MAX)
		var count := vertex_map.size()
		var bytes := 0
		for slot in Mesh.ARRAY_INDEX:
			if arrays[slot]==null:
				continue
			var src = arrays[slot]
			var stride: int = src.size()/arrays[Mesh.ARRAY_VERTEX].size()
			var dst = src.slice(0,0)
			dst.resize(count*stride)
			for index: int in vertex_map:
				var offset: int = vertex_map[index]*stride
				for k in stride:
					dst[offset+k] = src[index*stride+k]
			data[slot] = dst
			bytes += dst.to_byte_array().size() if not dst is PackedByteArray else dst.size()
		data[Mesh.ARRAY_INDEX] = streams[0]
		var lods := {}
		for i in streams.size():
			bytes += streams[i].size()*4
			if i>0 and not streams[i].is_empty():
				lods[keys[i-1]] = streams[i]
		parts.append([level,data,lods,bytes])

	func partition(level: int, arrays: Array, lods: Dictionary) -> void:
		var sources := [arrays[Mesh.ARRAY_INDEX]]+lods.values()
		var size := 0
		var vertices: int = arrays[Mesh.ARRAY_VERTEX].size()
		for i in Mesh.ARRAY_INDEX:
			var data = arrays[i]
			if data!=null:
				size += data.size() if data is PackedByteArray else data.to_byte_array().size()
		var stride := floori(float(size)/vertices)
		for stream in sources:
			size += stream.size()*4
		if size<=SLICE:
			parts.append([level,arrays,lods,size])
			return
		# Each index stream follows the same construction order. Advance
		# every stream proportionally and count distinct vertices after
		# cross-boundary references, including survivors used only by LODs.
		var spans := ceili(float(size)/SLICE)
		var total: int = sources[0].size()/3
		var cuts := []
		for i in spans:
			cuts.append(Vector2i(floori(float(i*total)/spans),floori(float((i+1)*total)/spans)))
		while not cuts.is_empty():
			var span: Vector2i = cuts.pop_front()
			var lists := []
			var vertex_map := {}
			var cost := 0
			for stream: PackedInt32Array in sources:
				var triangles := floori(stream.size()/3.)
				var first := floori(float(span.x*triangles)/total)*3
				var last := floori(float(span.y*triangles)/total)*3
				var subset := stream.slice(first,last)
				cost += subset.size()*4
				for k in subset.size():
					var id := subset[k]
					if not vertex_map.has(id):
						vertex_map[id] = vertex_map.size()
						cost += stride
					subset[k] = vertex_map[id]
				lists.append(subset)
			if cost>SLICE and span.y-span.x>1:
				var split := (span.x+span.y)>>1
				cuts.push_front(Vector2i(split,span.y))
				cuts.push_front(Vector2i(span.x,split))
			else:
				piece(level,lists,arrays,vertex_map,lods.keys())

	func build() -> void:
		result = operation.call()
		if result.has("streams"):
			const Rays = preload("res://scripts/ray_scene.gd")
			result.geometry = []
			for i in result.streams.size():
				result.geometry.append(Rays.prepare_geometry(result.streams[i],result.get("flags",Rays.PAINTED)))
				partition(i,result.streams[i],{})
		elif result.has("arrays"):
			partition(0,result.arrays,result.lods)
		result.bytes = 0
		for part in parts:
			result.bytes += part[3]

	func upload(budget) -> bool:
		var part: Array = parts[cursor]
		if not budget.reserve(part[3],part[3],2,budget.loading):
			return false
		if meshes.size()<=part[0]:
			meshes.append(ArrayMesh.new())
		var format: int = result.get("format",Mesh.ARRAY_CUSTOM_RGBA8_UNORM<<Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT if result.has("streams") else 0)
		meshes[part[0]].add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,part[1],[],part[2],format)
		if result.has("streams"):
			var mesh: ArrayMesh = meshes[part[0]]
			var depth := mesh.shadow_mesh
			if not depth:
				depth = ArrayMesh.new()
			var stripped := []
			stripped.resize(Mesh.ARRAY_MAX)
			stripped[Mesh.ARRAY_VERTEX] = part[1][Mesh.ARRAY_VERTEX]
			stripped[Mesh.ARRAY_INDEX] = part[1][Mesh.ARRAY_INDEX]
			depth.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,stripped)
			mesh.shadow_mesh = depth
		parts[cursor] = null
		cursor += 1
		return true


var work := {}
var waiting := []
var running := {}
var finished := []
var workers := 1
var pending_bytes := 0
var obsolete := []


func enqueue(key: String, generate: Callable, receive: Callable) -> void:
	if work.has(key):
		return
	var job := Geometry.new()
	job.owner = generate.get_object()
	job.operation = generate
	work[key] = [job,receive]
	waiting.append(key)


func cancel_all() -> void:
	obsolete.append_array(running.values())
	running.clear()
	waiting.clear()
	finished.clear()
	pending_bytes = 0
	work.clear()


func publish(budget, deadline: int) -> void:
	for i in range(obsolete.size()-1,-1,-1):
		if WorkerThreadPool.is_task_completed(obsolete[i].task):
			WorkerThreadPool.wait_for_task_completion(obsolete[i].task)
			obsolete.remove_at(i)
	for key in running.keys():
		var job: Geometry = running[key]
		if WorkerThreadPool.is_task_completed(job.task):
			WorkerThreadPool.wait_for_task_completion(job.task)
			running.erase(key)
			finished.append(key)
			pending_bytes += job.result.bytes
	while running.size()+obsolete.size()<workers and not waiting.is_empty() and finished.size()<16 and pending_bytes<32*1024*1024:
		var key: String = waiting.pop_front()
		var job: Geometry = work[key][0]
		job.task = preload("res://scripts/scene_work.gd").add(job.build,false,"Fortress model")
		running[key] = job
	while not finished.is_empty() and Time.get_ticks_usec()<deadline:
		var key: String = finished.front()
		var job: Geometry = work[key][0]
		if job.cursor<job.parts.size():
			if not job.upload(budget):
				break
			continue
		job.result.meshes = job.meshes
		pending_bytes -= job.result.bytes
		var receive: Callable = work[key][1]
		finished.pop_front()
		work.erase(key)
		receive.call(job.result)


func close() -> void:
	for job: Geometry in running.values()+obsolete:
		WorkerThreadPool.wait_for_task_completion(job.task)
	obsolete.clear()
	running.clear()
	finished.clear()
	pending_bytes = 0
	waiting.clear()
	work.clear()
