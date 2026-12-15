extends RefCounted

# Each 32x32 parent owns four DF pages. Within each page the four disjoint
# child runs can be subtracted independently when a finer surface arrives.
const Compiler = preload("res://scripts/scene_compiler.gd")
const Batch = preload("res://scripts/batch.gd")
var masks := {}
var published := {}
var changed := {}
var groups := {}
var next := {}
var plants := {}


static func parent(key: Vector3i) -> Vector3i:
	return Vector3i(key.x>>1,key.y>>1,key.z)


func covers(key: Vector3i, q: int) -> bool:
	return bool(published.get(key,0)&(1<<q)) and not changed.has(parent(key))


func demand(key: Vector3i, parts: Dictionary) -> void:
	var mask := 15
	for q in parts:
		mask &= ~(1<<q)
	if mask:
		next[key] = mask


func finish() -> void:
	for key in masks:
		if masks[key]!=next.get(key,0):
			changed[parent(key)] = true
			if not next.has(key):
				plants.erase(key)
	for key in next:
		if not masks.has(key):
			changed.get_or_add(parent(key),false)
	masks = next
	next = {}


func withdraw(key: Vector3i) -> void:
	plants.erase(key)
	if masks.has(key):
		changed[parent(key)] = true


func replace(key: Vector3i, q: int) -> void:
	if not masks.has(key):
		return
	masks[key] &= ~(1<<q)
	if not masks[key]:
		masks.erase(key)
		plants.erase(key)
	changed[parent(key)] = true


func refresh_plants() -> void:
	for key in plants:
		changed[parent(key)] = true
	plants.clear()


# Keep the same species, twig attachments and bark when a quadrant changes
# ownership. Reuse untouched runs while adjacent terrain finishes uploading.
func append_plants(map, key: Vector3i, batch: Batch) -> void:
	if not map.sparse.has(key):
		return
	var runs: Dictionary = plants.get_or_add(key,{})
	var pending := {}
	for q in 4:
		if masks[key] & (1<<q) and not runs.has(q):
			pending[q] = Batch.new(map.brushes)
	if not pending.is_empty():
		var wood := {}
		for i: int in map.sparse[key]:
			var q := ((i>>3)&1)+((i>>6)&2)
			if not pending.has(q):
				continue
			var code: int = map.blocks[key][i]
			if map.brushes.tiles[code&65535][1] not in ["TREE","ROOT","MUSHROOM"]:
				continue
			var at := Vector3i(key.x*16+(i&15),key.y*16+(i>>4),key.z)
			var entry: int = map.tile(pending[q],at.x,at.y,at.z,code,true,false,wood)
			if entry:
				map.place_wood(pending[q],at,entry,wood)
		for q in pending:
			runs[q] = pending[q].buffers
	for q in runs:
		if masks[key] & (1<<q):
			for kind in runs[q]:
				batch.buffers.get_or_add(kind,PackedFloat32Array()).append_array(runs[q][kind])


func publish(map, deadline: int) -> void:
	for p: Vector3i in changed.keys():
		var urgent: bool = changed[p] or groups.has(p)
		if not urgent and Time.get_ticks_usec()>=deadline:
			continue
		var keys := PackedInt32Array()
		var batch := Batch.new(map.brushes)
		for i in 4:
			var key := Vector3i(p.x*2+(i&1),p.y*2+(i>>1),p.z)
			if masks.has(key):
				keys.append_array(PackedInt32Array([key.x,key.y,key.z,masks[key]]))
				append_plants(map,key,batch)
		if not keys.is_empty():
			var rows := Compiler.submit(&"overview",keys.to_byte_array()).to_float32_array()
			if not rows.is_empty():
				batch.buffers.get_or_add("post",PackedFloat32Array()).append_array(rows)
		var node: Node3D = groups.get(p)
		var bytes := 0
		for run: PackedFloat32Array in batch.buffers.values():
			bytes += run.size()*4
		if bytes and not map.budget.reserve(bytes,bytes if not node else 0,0,true) and not urgent:
			continue
		for i in 4:
			var key := Vector3i(p.x*2+(i&1),p.y*2+(i>>1),p.z)
			if masks.has(key) and bytes:
				published[key] = masks[key]
			else:
				published.erase(key)
		if not bytes:
			if node:
				node.visible = false
				node.queue_free()
				groups.erase(p)
			changed.erase(p)
			continue
		if not node:
			node = Node3D.new()
			map.root.add_child(node)
			groups[p] = node
		batch.make(node)
		node.visible = p.z>=map.lower and p.z<=map.upper
		changed.erase(p)


func clear() -> void:
	for node in groups.values():
		node.visible = false
		node.queue_free()
	groups.clear()
	plants.clear()
	masks.clear()
	published.clear()
	changed.clear()
	next.clear()
