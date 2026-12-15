extends RefCounted

# Visibility has its own stream. An undiscovered block may have no terrain
# record at all, and must never occupy a detailed terrain slot.
const CAVE = preload("res://scripts/brushes.gd").Mat.CAVE
const RECORD := 6 + 16 * 2
var layers := {} # DF level -> block XY -> sixteen little-endian row masks
var bounds := {} # DF level -> merged world-space boxes
var nodes := {}
var cube := BoxMesh.new()
var lower := 0
var upper := 0
var immersive := false


func initialize(brushes) -> void:
	var material := ShaderMaterial.new()
	material.shader = preload("res://shaders/unexplored.gdshader")
	var slots: Vector4 = brushes.shader.get_shader_parameter("surface")[CAVE]
	for channel in ["albedo", "normal"]:
		var slot := int(slots.x if channel == "albedo" else slots.y)
		var array: String = channel + ("2048" if slot < 128 else "1024")
		material.set_shader_parameter(channel + "_map", brushes.shader.get_shader_parameter(array))
		material.set_shader_parameter(channel + "_layer", slot % 128)
	cube.material = material


func clear() -> void:
	for node in nodes.values():
		node.visible = false
		node.queue_free()
	nodes.clear()
	layers.clear()
	bounds.clear()


func contains(x: int, y: int, z: int) -> bool:
	if not layers.has(z):
		return false
	var key := Vector2i(x >> 4, y >> 4)
	var layer: Dictionary = layers[z]
	return layer.has(key) and (layer[key].decode_u16((y & 15) * 2) & (1 << (x & 15))) != 0


func update_visibility(low: int, high: int, immersion: bool) -> void:
	lower = low
	upper = high
	immersive = immersion
	for z in nodes:
		show_layer(z)


func show_layer(z: int) -> void:
	var node: MultiMeshInstance3D = nodes[z]
	node.visible = z >= lower and (z <= upper or immersive)
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY if z > upper else GeometryInstance3D.SHADOW_CASTING_SETTING_ON


func receive(data: PackedByteArray, terrain) -> void:
	if data.size() % RECORD:
		return
	var changed := {}
	for off in range(0, data.size(), RECORD):
		var key := Vector2i(data.decode_u16(off), data.decode_u16(off + 2))
		var z := data.decode_u16(off + 4)
		var rows := data.slice(off + 6, off + RECORD)
		var layer: Dictionary = layers.get_or_add(z, {})
		if rows.count(0) == 32:
			layer.erase(key)
		else:
			layer[key] = rows
		changed[z] = true
		var block := Vector3i(key.x, key.y, z)
		terrain.changes[block] = true
		if terrain.engravings.blocks.has(block):
			terrain.engravings.dirty = true
	for z in changed:
		rebuild(z, terrain)


# Merge adjacent bits into rectangles. The common 16x16 solid block costs
# one instance. Never bridge a revealed hole, even one tile across.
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
			nodes[z].visible = false
			nodes[z].queue_free()
			nodes.erase(z)
		return
	var boxes: Array[AABB] = []
	for key: Vector2i in layer:
		rectangles(layer[key], Vector3(key.x * 16, z - terrain.SLAB_DEPTH, key.y * 16), boxes)
	bounds[z] = boxes
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = cube
	mm.instance_count = boxes.size()
	for i in boxes.size():
		var box := boxes[i]
		mm.set_instance_transform(i, Transform3D(Basis.from_scale(box.size), box.get_center()))
	if not nodes.has(z):
		var node := MultiMeshInstance3D.new()
		nodes[z] = node
		terrain.root.add_child(node)
	nodes[z].multimesh = mm
	show_layer(z)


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
