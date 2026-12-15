extends SceneTree

# Exercise the object packet and instance buffers without the local asset cache.
const Objects = preload("res://scripts/objects.gd")
const TILE := Vector3i(100, 73, 130)
var entities := Objects.new()
var faults := 0


func check(ok: bool, message: String) -> void:
	if not ok:
		push_error(message)
		faults += 1


func pile(at: Vector3i, kinds: Array, count: int) -> PackedByteArray:
	var packet := PackedByteArray()
	for i in count:
		var name_bytes := ("item_" + str(kinds[i % kinds.size()])).to_ascii_buffer()
		var start := packet.size()
		packet.resize(start + 21)
		packet.encode_s32(start, i)
		packet.encode_s16(start + 4, at.x)
		packet.encode_s16(start + 6, at.y)
		packet.encode_s16(start + 8, at.z)
		packet.encode_s16(start + 10, at.x)
		packet.encode_s16(start + 12, at.y)
		packet[start + 20] = name_bytes.size()
		packet.append_array(name_bytes)
	return packet


func check_level(z: int, expected: int) -> void:
	var visible := 0
	for node in entities.stationary[z].get_children():
		var mm: MultiMesh = node.multimesh
		var bounds := mm.mesh.get_aabb()
		var buffer := mm.buffer
		visible += mm.instance_count
		for offset in range(0, buffer.size(), 16):
			# Item rotations are about Y, so only the Y scale and translation affect height.
			var base := buffer[offset + 7] - z
			var scale_y := buffer[offset + 5]
			check(base + scale_y * bounds.position.y >= -.0001, "Item below its floor")
			check(base + scale_y * bounds.end.y <= .7601, "Item intersects the floor above")
	check(visible == expected, "Unexpected instance count on level %d: %d" % [z, visible])


func _initialize() -> void:
	# The fallback voxel brush is anchored at its base, imported props at their own origin.
	var block := ArrayMesh.new()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(-.5, 0, -.5), Vector3(.5, 1, .5)])
	block.add_surface_from_arrays(Mesh.PRIMITIVE_POINTS, arrays)
	var prop := BoxMesh.new()
	prop.size = Vector3(1, 2, 1)
	entities.brushes = {"sizes": {"stone": Vector3(6, 7, 6)}, "meshes": {
		"block": block, "stone": prop, "wood": prop, "barrel": prop, "pebbles": prop
	}}
	var above := TILE + Vector3i(0, 0, 1)
	entities.receive_objects(pile(TILE, ["boulder"], 138) + pile(above, ["wood"], 2))
	check(entities.item_count == 140, "Display limit changed the ground item total")
	check(entities.item_counts.get(TILE) == 138, "Lost the real pile size")
	check(entities.item_counts.get(above) == 2, "Adjacent floors shared a pile")
	check_level(TILE.z, 8)
	var stones: MultiMesh = entities.stationary[TILE.z].get_child(0).multimesh
	check(is_equal_approx(stones.buffer[5] * stones.mesh.get_aabb().size.y, .33), "Double-scaled stone")
	check_level(above.z, 2)
	for kinds in [["wood"], ["barrel"], ["thread"], ["rough", "wood", "barrel", "thread"]]:
		entities.receive_objects(pile(TILE, kinds, 50))
		check_level(TILE.z, 8)
		check(not entities.item_counts.has(above), "Stale pile after packet replacement")
	entities.receive_objects(pile(TILE, ["boulder"], 1))
	check_level(TILE.z, 1)
	check(entities.item_counts.get(TILE) == 1, "Stale count after removal")
	entities.clear()
	check(entities.item_counts.is_empty(), "Pile count survived map reset")
	entities.root.free()
	print("Item stack checks failed: ", faults)
	quit(int(faults > 0))
