extends RefCounted

# Keep selection and probe bounds separate from the visible boundary.
const M = preload("res://scripts/brushes.gd").Mat
const Compiler = preload("res://scripts/scene_compiler.gd")
const REGION_BLOCKS := 4
const FACE_BYTES := 12*4 # One transform and one four-corner occluder each use 12 floats.
var material := ShaderMaterial.new()
var changed := {}
var dirty_layers := {}
var revision := 0
var layers := {} # DF level -> block XY -> sixteen little-endian row masks
var bounds := {} # DF level -> merged world-space boxes
var nodes := {} # DF level -> 64 x 64 region -> exposed faces
var root: Node3D
var face := QuadMesh.new()
var lower := 0
var upper := 0
var immersive := false


func initialize(brushes, parent: Node3D) -> void:
	root = parent
	material.shader = preload("res://shaders/unexplored.gdshader")
	var rock: Vector4 = brushes.assets.surfaces[M.ROCK]
	var cave: Vector4 = brushes.assets.surfaces[M.CAVE]
	# Unknown faces always use the permanent tail.
	for channel in brushes.assets.NAMES:
		material.set_shader_parameter(channel, brushes.shader.get_shader_parameter("tail_"+channel))
	material.set_shader_parameter("rock_layers",Vector4(M.ROCK,M.CAVE,rock.y,cave.y))
	face.size = Vector2.ONE
	face.material = material
	preload("res://scripts/ray_scene.gd").retain(face,face.surface_get_arrays(0))


func clear() -> void:
	for z in nodes:
		retire_layer(z)
	nodes.clear()
	layers.clear()
	changed.clear()
	dirty_layers.clear()
	bounds.clear()


func retire_layer(z: int) -> void:
	for node in nodes[z].values():
		node.visible = false
		node.queue_free()


func contains(x: int, y: int, z: int) -> bool:
	if not layers.has(z):
		return false
	var key := Vector2i(x >> 4, y >> 4)
	var layer: Dictionary = layers[z]
	return layer.has(key) and (layer[key].decode_u16((y & 15) * 2) & (1 << (x & 15))) != 0


static func region_at(block: Vector2i) -> Vector2i:
	return Vector2i(Vector2(block)/REGION_BLOCKS)


func update_visibility(low: int, high: int, immersion: bool) -> void:
	var old_low := lower
	var old_high := upper
	lower = low
	upper = high
	immersive = immersion
	for z in nodes:
		if (low!=old_low and z in [low,old_low]) or (high!=old_high and z in [high,old_high]):
			# A cut can expose a region which had no exterior faces.
			var regions := {}
			for key: Vector2i in layers[z]:
				regions[region_at(key)] = true
			for region: Vector2i in regions:
				update_faces(z,region)
		else:
			for node in nodes[z].values():
				show_region(z,node)


func show_region(z: int, node: MultiMeshInstance3D) -> void:
	node.visible = z >= lower and (z <= upper or immersive)
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY if z > upper else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	# A shadow-only roof must never occlude the cutaway camera.
	var occluder := node.get_node_or_null(^"Occluder") as OccluderInstance3D
	if occluder:
		occluder.visible = z <= upper


func set_mask(block: Vector3i, rows: PackedByteArray, terrain) -> void:
	var key := Vector2i(block.x, block.y)
	var z := block.z
	if rows.count(0) == 32:
		if not layers.has(z) or not layers[z].erase(key):
			return
	else:
		var layer: Dictionary = layers.get_or_add(z, {})
		if layer.get(key) == rows:
			return
		layer[key] = rows
	dirty_layers[z] = true
	# An edit can only change faces here and on the six abutting blocks.
	var region := region_at(key)
	for dz in [-1,0,1]:
		changed[Vector3i(region.x,region.y,z+dz)] = true
	for d: Vector2i in [Vector2i.RIGHT,Vector2i.LEFT,Vector2i.DOWN,Vector2i.UP]:
		var neighbour := region_at(key+d)
		if neighbour!=region:
			changed[Vector3i(neighbour.x,neighbour.y,z)] = true
	terrain.changes[block] = true
	if terrain.engravings.blocks.has(block):
		terrain.engravings.dirty = true


func commit(terrain) -> void:
	if not changed.is_empty():
		revision += 1
	for z in dirty_layers:
		rebuild(z, terrain)
	dirty_layers.clear()
	for area: Vector3i in changed:
		if nodes.has(area.z):
			update_faces(area.z,Vector2i(area.x,area.y))
	changed.clear()


# Merge the selection bounds without bridging a revealed hole.
func rectangles(rows: PackedByteArray, base: Vector3, boxes: Array[AABB]) -> void:
	if rows.count(255) == 32:
		boxes.append(AABB(base, Vector3(16, 1, 16)))
		return
	var remaining := rows.duplicate()
	for y in 16:
		var bits := remaining.decode_u16(2 * y)
		while bits:
			var x := 0
			while not (bits & (1 << x)):
				x += 1
			var end := x + 1
			while bits & (1 << end):
				end += 1
			var span := (1 << end) - (1 << x)
			var bottom := y + 1
			while bottom < 16:
				var next := remaining.decode_u16(2 * bottom)
				if (next & span) != span:
					break
				remaining.encode_u16(2 * bottom, next & ~span)
				bottom += 1
			boxes.append(AABB(base + Vector3(x, 0, y), Vector3(end - x, 1, bottom - y)))
			bits &= ~span


func rebuild(z: int, terrain) -> void:
	var layer: Dictionary = layers[z]
	if layer.is_empty():
		layers.erase(z)
		bounds.erase(z)
		if nodes.has(z):
			retire_layer(z)
			nodes.erase(z)
		return
	var boxes: Array[AABB] = []
	for key: Vector2i in layer:
		rectangles(layer[key], Vector3(key.x * 16, z - terrain.SLAB_DEPTH, key.y * 16), boxes)
	bounds[z] = boxes
	if not nodes.has(z):
		nodes[z] = {}


func update_faces(z: int, region: Vector2i) -> void:
	var base := region*REGION_BLOCKS
	var request := PackedInt32Array([z,lower,upper,base.x,base.y,REGION_BLOCKS])
	var packet := Compiler.submit(&"boundary",request.to_byte_array())
	var node: MultiMeshInstance3D = nodes[z].get(region)
	if packet.is_empty():
		if node:
			node.visible = false
			node.queue_free()
			nodes[z].erase(region)
		return
	var count := packet.decode_u32(0) if packet.size()>=4 else 0
	var end := 4+count*FACE_BYTES
	if not count or packet.size()!=end+count*FACE_BYTES:
		Compiler.reject_packet("未揭示边界",Vector3i(region.x,region.y,z),packet.size())
		if node:
			show_region(z,node)
		return
	var poses := packet.slice(4,end).to_float32_array()
	# A neighbour may have changed without moving any exposed edge here.
	# Preserve the draw, ray geometry and occlusion structure in that case.
	if node and node.multimesh.get_meta(&"boundary_faces")==poses and node.has_node(^"Occluder"):
		show_region(z,node)
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = face
	mm.instance_count = count
	mm.buffer = poses
	mm.set_meta(&"boundary_faces",poses)
	if not node:
		node = MultiMeshInstance3D.new()
		nodes[z][region] = node
	node.multimesh = mm
	Compiler.set_occluder(node,packet.slice(end).to_vector3_array())
	show_region(z,node)
	if not node.get_parent():
		root.add_child(node)


func occludes(eye: Vector3, point: Vector3) -> bool:
	var bottom := minf(eye.y, point.y)
	var top := maxf(eye.y, point.y)
	for z: int in bounds:
		if z < lower or z > upper or z + 1 < bottom or z - 1 > top:
			continue
		for box: AABB in bounds[z]:
			if box.intersects_segment(eye, point) != null:
				return true
	return false
