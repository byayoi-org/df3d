extends RefCounted

# Each 32x32 parent owns four DF pages. Within each page the four disjoint
# child runs can be subtracted independently when a finer surface arrives.
const Compiler = preload("res://scripts/scene_compiler.gd")
var masks := {}
var published := {}
var changed := {}
var groups := {}
var next := {}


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
	for key in next:
		if not masks.has(key):
			changed[parent(key)] = false
	masks = next
	next = {}


func withdraw(key: Vector3i) -> void:
	if masks.has(key):
		changed[parent(key)] = true


func replace(key: Vector3i, q: int) -> void:
	if not masks.has(key):
		return
	masks[key] &= ~(1<<q)
	if not masks[key]:
		masks.erase(key)
	changed[parent(key)] = true


func publish(map, deadline: int) -> void:
	for p: Vector3i in changed.keys():
		var urgent: bool = changed[p] or groups.has(p)
		if not urgent and Time.get_ticks_usec()>=deadline:
			continue
		var keys := PackedInt32Array()
		for i in 4:
			var key := Vector3i(p.x*2+(i&1),p.y*2+(i>>1),p.z)
			if masks.has(key):
				keys.append_array(PackedInt32Array([key.x,key.y,key.z,masks[key]]))
		var rows := PackedFloat32Array()
		if not keys.is_empty():
			rows = Compiler.submit(&"overview",keys.to_byte_array()).to_float32_array()
		var node: MultiMeshInstance3D = groups.get(p)
		var bytes := rows.size()*4
		if bytes and not map.budget.reserve(bytes,bytes if not node else 0,0,true) and not urgent:
			continue
		for i in 4:
			var key := Vector3i(p.x*2+(i&1),p.y*2+(i>>1),p.z)
			if masks.has(key) and not rows.is_empty():
				published[key] = masks[key]
			else:
				published.erase(key)
		if rows.is_empty():
			if node:
				node.visible = false
				node.queue_free()
				groups.erase(p)
			changed.erase(p)
			continue
		if not node:
			node = MultiMeshInstance3D.new()
			node.multimesh = MultiMesh.new()
			node.multimesh.transform_format = MultiMesh.TRANSFORM_3D
			node.multimesh.use_custom_data = true
			node.multimesh.mesh = map.brushes.meshes.post
			node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			map.root.add_child(node)
			groups[p] = node
		var mm := node.multimesh
		var count := rows.size()/16
		if count>mm.instance_count:
			mm.instance_count = ceili(count/32.)*32
		rows.resize(mm.instance_count*16)
		mm.buffer = rows
		mm.visible_instance_count = count
		node.visible = p.z>=map.lower and p.z<=map.upper
		changed.erase(p)


func clear() -> void:
	for node in groups.values():
		node.visible = false
		node.queue_free()
	groups.clear()
	masks.clear()
	published.clear()
	changed.clear()
	next.clear()
