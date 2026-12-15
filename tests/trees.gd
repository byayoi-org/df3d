extends SceneTree

const Terrain = preload("res://scripts/terrain.gd")
const Brushes = preload("res://scripts/brushes.gd")
const Crown = preload("res://scripts/tree_crown.gd")
var terrain := Terrain.new()
var brushes := Brushes.new()
var failures := 0


func check(ok: bool, message: String) -> void:
	if not ok:
		push_error(message)
		failures += 1


func plant(x: int, y: int, z: int, shape: String, material := "TREE", dead := false, species := "") -> void:
	var key := Vector3i(x >> 4, y >> 4, z)
	if not terrain.blocks.has(key):
		var cells := PackedInt32Array()
		cells.resize(256)
		terrain.blocks[key] = cells
	for i in brushes.tiles.size():
		var t: Array = brushes.tiles[i]
		if t[0] == shape and t[1] == material and t[2].contains("DEAD") == dead:
			var slot := terrain.trees.tokens.find(species)
			check(not species or slot >= 0, "Missing test species " + species)
			var tag := (slot + 16) << 22 if slot >= 0 else 0
			terrain.blocks[key][(x & 15) + (y & 15) * 16] = i | tag
			return
	check(false, "Missing " + material + " " + shape)


func geometry(key: Vector3i) -> PackedVector3Array:
	var job := terrain.snapshot(key)
	check(job.emitters.is_empty(), "Tree metadata created a light")
	for prop in ["pine", "broadleaf", "snag", "stump", "post"]:
		check(not job.batch.buffers.has(prop), "Unexpected prop " + prop)
	terrain.surface.generate(job.ground)
	var arrays: Array = terrain.surface.response
	if arrays.is_empty():
		check(false, "Missing tree mesh at " + str(key))
		return PackedVector3Array()
	var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var styles: PackedFloat32Array = arrays[Mesh.ARRAY_CUSTOM0]
	var bark := 0
	for i in points.size():
		points[i] += Vector3(key.x * 16, key.z, key.y * 16)
		if ((int(styles[i * 4]) >> 5) & 31) == Brushes.Mat.BARK:
			bark += 1
			check(points[i].is_finite() and normals[i].is_normalized(), "Invalid wood surface")
	check(bark > 0, "No bark in the density field")
	return points


func check_fork_detail(arrays: Array) -> void:
	var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var length_sum := 0.0
	for i in range(0, indices.size(), 3):
		var a := points[indices[i]]
		var b := points[indices[i + 1]]
		var c := points[indices[i + 2]]
		check((b - a).cross(c - a).length_squared() > 1e-16, "Collapsed fork triangle")
		length_sum += a.distance_to(b) + b.distance_to(c) + c.distance_to(a)
	check(length_sum < indices.size() * .08, "Fork surface lost its half-voxel detail")


func shared(a: PackedVector3Array, b: PackedVector3Array) -> int:
	var seen := {}
	for p in a:
		seen[p.snapped(Vector3.ONE * .00001)] = true
	var count := 0
	for p in b:
		if seen.has(p.snapped(Vector3.ONE * .00001)):
			count += 1
	return count


func check_merged_base() -> void:
	# Keep the world coordinates: they determine the offset of each joint.
	# A single pillar rises over the NE corner of this four-tile base.
	terrain.clear()
	terrain.update_visibility(132, 134)
	for x in [91, 92]:
		for y in [98, 99]:
			plant(x, y, 132, "WALL")
			plant(x, y, 133, "WALL" if x == 92 and y == 98 else "BRANCH")
	plant(92, 98, 134, "WALL")
	var key := Vector3i(5, 6, 132)
	var above := key + Vector3i(0, 0, 1)
	for canopy in [false, true]:
		if terrain.canopy != canopy:
			terrain.toggle_trees()
		var base := geometry(key)
		var upper := geometry(above)
		for x in [91, 92]:
			for y in [98, 99]:
				if not canopy and (x != 92 or y != 98):
					continue
				var limb := PackedVector3Array()
				for p in upper:
					if floori(p.x) == x and floori(p.z) == y:
						limb.append(p)
				check(shared(base, limb) >= 8, "Detached limb over merged base at " + str(Vector2i(x, y)))


func check_base_boundary() -> void:
	terrain.clear()
	terrain.update_visibility(2, 2)
	# The far side of the middle tile depends on a neighbour outside the halo.
	for x in [15, 16, 17]:
		plant(x, 5, 2, "WALL")
	var left := Vector3i(0, 0, 2)
	var right := Vector3i(1, 0, 2)
	var seam := PackedVector3Array()
	for p in geometry(left):
		if absf(p.x - 16) < .05 and p.y > 2.15 and p.y < 2.85:
			seam.append(p)
	check(not seam.is_empty() and shared(seam, geometry(right)) == seam.size(), "Open three-tile trunk seam")
	for key in [left, right]:
		var section := terrain.distant_section(key)
		var posts: MultiMesh = section.get_node("Proxy").get_child(0).multimesh
		# The headless renderer exposes the uploaded transforms in the buffer.
		var box := posts.mesh.get_aabb()
		var edge := posts.buffer[3] + posts.buffer[0] * (box.end.x if key == left else box.position.x)
		check(is_equal_approx(edge, 16.0), "Split distant tree base")
		section.free()
	terrain.clear()
	plant(7, 5, 2, "RAMP")
	plant(8, 5, 2, "BRANCH")
	check(terrain.tree_form(7, 5, 2, "RAMP") == 0, "Unsupported slope invented a stump")
	check(terrain.tree_form(8, 5, 2, "BRANCH") == 0, "Branch attached to an absent stump")
	plant(7, 5, 1, "WALL")
	check(terrain.tree_form(7, 5, 2, "RAMP") & Terrain.DOWN != 0, "Lost trunk below cut")
	check(terrain.tree_form(8, 5, 2, "BRANCH") != 0, "Lost branch after support arrived")


func check_species() -> void:
	terrain.clear()
	terrain.canopy = true
	terrain.update_visibility(1, 3)
	var trees := terrain.trees
	trees.tokens = PackedStringArray(["APPLE", "PINE", "FUNGIWOOD", "SPORE_TREE", "GINKGO",
			"FEATHER", "WILLOW", "TOWER_CAP", "BLACK_CAP", "GOBLIN_CAP", "NETHER_CAP", "TUNNEL_TUBE"])
	var key := Vector3i(0, 0, 1)
	var crowns := ["orchard", "needles", "shelves", "spores", "fans", "plumes", "catkins"]
	for i in crowns.size():
		plant(i, 4, 0, "WALL", "TREE", false, trees.tokens[i])
		plant(i, 4, 1, "TWIG", "TREE", false, trees.tokens[i])
	plant(7, 4, 1, "TWIG", "TREE", true, "FUNGIWOOD")
	plant(8, 4, 1, "SAPLING", "PLANT", false, "TOWER_CAP")
	plant(9, 4, 1, "SAPLING", "PLANT", false, "PINE")
	plant(10, 4, 1, "SAPLING", "PLANT", false, "SPORE_TREE")
	plant(11, 4, 1, "SAPLING", "PLANT", false, "TUNNEL_TUBE")
	var job := terrain.snapshot(key)
	for mesh in crowns + ["bud_TOWER_CAP", "bud_SPORE_TREE", "bud_TUNNEL_TUBE", "young_needles"]:
		check(job.batch.buffers.get(mesh, []).size() == 16, "Incorrect crown or sapling " + mesh)
		var rigid: bool = mesh in ["shelves", "spores"] or mesh.begins_with("bud_")
		check(job.batch.buffers[mesh][15] == (1 if rigid else -1), "Crown lighting and wind flag " + mesh)
		var arrays: Array = brushes.meshes[mesh].surface_get_arrays(0)
		for normal: Vector3 in arrays[Mesh.ARRAY_NORMAL]:
			if not normal.is_normalized():
				check(false, "Invalid normal on " + mesh)
				break
	check(not terrain.snapshot(key, true).batch.buffers.has("shelves"), "Duplicate canopy on promotion")
	check(trees.species(15 << 22) == "" and trees.species(999 << 22) == "", "Geology or invalid ID was a species")
	terrain.toggle_trees()
	var hidden: Dictionary = terrain.snapshot(key).batch.buffers
	for mesh in crowns + ["shoot"]:
		check(not hidden.has(mesh), "Hidden " + mesh)
	terrain.toggle_trees()


func check_crown_detail() -> void:
	var shoot := Crown.new("shoot")
	shoot.sprig(Vector3.ZERO, Vector3.UP, Color.WHITE, .044, .018)
	for indices: PackedInt32Array in [shoot.near, shoot.middle, shoot.far]:
		# Every directed edge of a sealed shoot has a reverse edge.
		var edges := {}
		for i in range(0, indices.size(), 3):
			for k in 3:
				var edge := Vector2i(indices[i+k], indices[i+(k+1)%3])
				edges[edge] = true
		for edge: Vector2i in edges:
			if not edges.has(Vector2i(edge.y, edge.x)):
				check(false, "Open end on branch")
				break
	for key in ["fans", "roundleaf", "orchard", "citrus"]:
		var crown := Crown.new(key)
		crown.grow(key)
		check(crown.near.size() > crown.middle.size() and crown.middle.size() > crown.far.size()
				and not crown.far.is_empty(), "Missing crown detail levels for " + key)
		for indices: PackedInt32Array in [crown.near, crown.middle, crown.far]:
			for i in range(0, indices.size(), 3):
				var a := crown.points[indices[i]]
				var b := crown.points[indices[i+1]]
				var c := crown.points[indices[i+2]]
				var area := (b-a).cross(c-a).length_squared()
				if not is_finite(area) or area <= 1e-18:
					check(false, "Collapsed leaf or twig on " + key)
					break
	# At the lowest detail the petiole disappears. The blade must then
	# start at the bud itself and retain the split between both lobes.
	var fan := Crown.new("fans")
	fan.fan(Vector3.ZERO, Vector3.RIGHT, .1, Color.WHITE)
	var blade_base := Vector3.ZERO
	for i in fan.near:
		if fan.colors[4*i+3] == roundi(Crown.FAN*255) and fan.uv[i].is_zero_approx():
			blade_base = fan.points[i]
			break
	check(not blade_base.is_zero_approx(), "Missing ginkgo petiole")
	var rim := {}
	for i in fan.far:
		if fan.uv[i].y == 0:
			check(fan.points[i].is_zero_approx(), "Distant leaf detached from bud")
		else:
			rim[fan.uv[i].x] = fan.points[i].distance_to(blade_base)
	check(rim.size() >= 5 and rim[0.0] < minf(rim[-.5], rim[.5]), "Lost ginkgo notch")


func check_stem() -> void:
	terrain.clear()
	terrain.update_visibility(1, 3)
	var trees := terrain.trees
	trees.tokens = PackedStringArray(["PINE", "FUNGIWOOD", "TUNNEL_TUBE", "GINKGO"])
	var key := Vector3i(0, 0, 1)
	# Same tile and position, different species. Both the density field and
	# the pigment must change, without creating a material ID or a light.
	var recorded := {}
	for species in ["PINE", "FUNGIWOOD", "TUNNEL_TUBE"]:
		plant(12, 9, 1, "WALL", "TREE", false, species)
		var code := terrain.get_cell(12, 9, 1)
		var entry := terrain.tile(null, 12, 9, 1, code)
		var slot := (entry >> 8) & 127
		check(slot == trees.slots[species] and not terrain.finish_from_entry(entry), "Stem palette " + species)
		var points := geometry(key)
		var styles: PackedFloat32Array = terrain.surface.response[Mesh.ARRAY_CUSTOM0]
		var painted := false
		for i in range(0, styles.size(), 4):
			var value := int(styles[i])
			if (value & 31) == Brushes.Mat.BARK:
				check((value >> 10) == slot, "Wrong native pigment")
				painted = true
				break
		check(painted and not recorded.has(hash(points)), "Identical stem density " + species)
		recorded[hash(points)] = true
	plant(13, 9, 1, "WALL", "TREE", false, "GINKGO")
	check(terrain.base_edges(12,9,1) == 0, "Merged unrelated trees")
	var section := terrain.distant_section(key)
	var proxies := {}
	for instance in section.get_node("Proxy").get_children():
		if instance.multimesh.mesh == brushes.meshes.far_stem:
			var buf: PackedFloat32Array = instance.multimesh.buffer
			for i in range(15,buf.size(),16):
				proxies[int(buf[i])] = true
	check(proxies.has(trees.slots.TUNNEL_TUBE) and proxies.has(trees.slots.GINKGO), "Proxy lost species")
	section.free()


func check_stalk() -> void:
	terrain.clear()
	terrain.update_visibility(1, 3)
	terrain.trees.tokens = PackedStringArray(["FUNGIWOOD", "SPORE_TREE"])
	plant(14, 7, 1, "WALL", "TREE", false, "FUNGIWOOD")
	plant(15, 7, 0, "TWIG", "TREE", true, "FUNGIWOOD")
	plant(15, 7, 1, "BRANCH", "TREE", false, "FUNGIWOOD")
	plant(16, 7, 1, "TWIG", "TREE", false, "FUNGIWOOD")
	plant(16, 7, 2, "TWIG", "TREE", false, "FUNGIWOOD")
	plant(17, 7, 1, "WALL", "TREE", false, "SPORE_TREE")
	var limb := terrain.tile(null, 15, 7, 1, terrain.get_cell(15, 7, 1))
	check(((limb >> 24) & 15) == (Terrain.PARENT | 3), "Stalk rests on a dead twig")
	var code := terrain.get_cell(16, 7, 1)
	var entry := terrain.tile(null, 16, 7, 1, code)
	check((entry & Terrain.UP) and ((entry >> 24) & 15) == (Terrain.PARENT | 3),
			"Fungal spray attached to a closer tree of another species")
	var joint := geometry(Vector3i(1, 0, 1))
	check(shared(joint, geometry(Vector3i(0, 0, 1))) > 2, "Broken lateral stalk")
	check(shared(joint, geometry(Vector3i(1, 0, 2))) > 2, "Broken vertical stalk")
	terrain.toggle_trees()
	check(not terrain.tile(null, 16, 7, 1, code), "Visible stalk with canopy off")
	terrain.toggle_trees()


func origin(buffer: PackedFloat32Array, offset := 0) -> Vector3:
	return Vector3(buffer[offset + 3], buffer[offset + 7], buffer[offset + 11])


func tip(buffer: PackedFloat32Array, offset := 0) -> Vector3:
	return origin(buffer, offset) + Vector3(buffer[offset + 1], buffer[offset + 5], buffer[offset + 9])


func check_crown_links() -> void:
	terrain.clear()
	terrain.update_visibility(1, 2)
	terrain.trees.tokens = PackedStringArray(["HIGHWOOD", "PINE"])
	var left := Vector3i(0, 0, 1)
	var right := Vector3i(1, 0, 1)
	var upper := Vector3i(1, 0, 2)
	plant(16, 7, 1, "BRANCH", "TREE", false, "HIGHWOOD")
	plant(17, 7, 1, "TWIG", "TREE", false, "HIGHWOOD")
	plant(17, 7, 2, "TWIG", "TREE", false, "HIGHWOOD")
	plant(18, 7, 1, "WALL", "TREE", false, "PINE")
	check(terrain.snapshot(right).batch.buffers.is_empty(), "Unattached canopy or cross-species link")
	plant(14, 7, 1, "WALL", "TREE", false, "HIGHWOOD")
	plant(15, 7, 1, "BRANCH", "TREE", false, "HIGHWOOD")
	var a: Dictionary = terrain.snapshot(left).batch.buffers
	var b: Dictionary = terrain.snapshot(right).batch.buffers
	var c: Dictionary = terrain.snapshot(upper).batch.buffers
	check(b.get("shoot", []).size() == 32 and c.get("shoot", []).size() == 16, "Missing crown links")
	if not b.has("shoot") or not c.has("shoot"):
		return
	var anchor := origin(a.leaves)
	check(origin(b.shoot).is_equal_approx(anchor), "Branch missed its parent across a section edge")
	check(tip(b.shoot).is_equal_approx(origin(b.leaves)), "Leaf cluster missed the branch tip")
	check(tip(b.shoot).is_equal_approx(origin(b.shoot, 16)), "Gap between successive shoots")
	check(tip(b.shoot, 16).is_equal_approx(origin(c.shoot)), "Detached upper twig")
	check(tip(c.shoot).is_equal_approx(origin(c.leaves)), "Upper leaves missed twig tip")
	check(b.leaf_stems.slice(0, 12) == b.leaves.slice(0, 12), "Leaf cards and stems rotate separately")
	# Check the actual voxel surface on both sides of the anchor, independently
	# of the GDScript joint calculation.
	var points := geometry(left)
	var indices: PackedInt32Array = terrain.surface.response[Mesh.ARRAY_INDEX]
	for dy in [-.2, .2]:
		var hit := false
		for i in range(0, indices.size(), 3):
			if Geometry3D.segment_intersects_triangle(anchor, anchor + Vector3.UP * dy,
					points[indices[i]], points[indices[i+1]], points[indices[i+2]]) != null:
				hit = true
				break
		check(hit, "Crown anchor outside solid limb")
	var base := terrain.distant_section(right)
	var far := {}
	for node in base.get_node("Proxy").get_children():
		far[node.multimesh.mesh] = node.multimesh.buffer
	check(far[brushes.meshes.far_leaves].slice(0, 12) == b.leaves.slice(0, 12) and
			far[brushes.meshes.far_leaf_stems].slice(0, 12) == b.leaves.slice(0, 12), "Distant crown shifted")
	base.free()
	var overlay: Dictionary = terrain.snapshot(right, true).batch.buffers
	check(not overlay.has("shoot") and overlay.leaf_stems == b.leaf_stems, "Duplicate or missing overlay wood")
	terrain.update_visibility(2, 2)
	check(is_equal_approx(origin(terrain.snapshot(upper).batch.buffers.shoot).y, 2.0), "Twig crossed cut")
	terrain.toggle_trees()
	check(terrain.snapshot(upper).batch.buffers.is_empty(), "Hidden crown retained shoots")
	terrain.toggle_trees()


func check_raised_fork() -> void:
	# A trunk can resume above a twig two cells out from the main stem.
	terrain.clear()
	terrain.update_visibility(1, 3)
	plant(14, 6, 1, "WALL")
	plant(14, 6, 2, "WALL")
	plant(15, 6, 2, "TWIG")
	plant(16, 6, 2, "TWIG")
	plant(16, 6, 3, "WALL")
	var key := Vector3i(1, 0, 2)
	var full: Dictionary = terrain.snapshot(key).batch.buffers
	terrain.toggle_trees()
	var bare: Dictionary = terrain.snapshot(key).batch.buffers
	check(bare.get("shoot", []).size() == 16 and bare.shoot == full.shoot, "Floating load-bearing fork")
	if bare.has("shoot"):
		check(floori(origin(bare.shoot).x) == 14, "Hidden fork rests on a leaf")
		check(tip(bare.shoot).is_equal_approx(origin(full.leaves)), "Brace missed the raised fork")
	# A different tree under the overhang must not hide its supporting elbow.
	terrain.trees.tokens = PackedStringArray(["PEAR", "PINE"])
	plant(7, 4, 1, "WALL", "TREE", false, "PEAR")
	plant(8, 4, 1, "WALL", "TREE", false, "PINE")
	plant(7, 4, 2, "BRANCH", "TREE", false, "PEAR")
	plant(8, 4, 2, "WALL", "TREE", false, "PEAR")
	check(terrain.tree_form(7, 4, 2, "BRANCH") == (Terrain.FORK | Terrain.DOWN), "Lost elbow above another tree")
	terrain.toggle_trees()


func check_trunk_layers() -> void:
	# An upper fork extends over a floor. The column under its slope may
	# still be hidden or waiting for the next terrain packet.
	terrain.clear()
	terrain.update_visibility(1, 2)
	terrain.trees.tokens = PackedStringArray(["FEATHER", "APPLE"])
	plant(0, 0, 1, "FLOOR", "STONE")
	plant(0, 0, 2, "WALL", "TREE", false, "APPLE")
	plant(1, 0, 2, "RAMP", "TREE", false, "FEATHER")
	plant(0, 1, 2, "BRANCH", "TREE", false, "APPLE")
	# Legacy packets could assign the adjacent leaf's species to this fork.
	check(not terrain.tree_form(0, 0, 2, "WALL"), "Unsupported legacy trunk grew a base")
	check(not terrain.tree_form(0, 1, 2, "BRANCH"), "Branch attached to missing legacy trunk")
	plant(0, 0, 2, "WALL", "TREE", false, "FEATHER")
	var key := Vector3i(0, 0, 2)
	var packet := PackedByteArray()
	packet.resize(6)
	packet.encode_u16(4, key.z)
	packet.append_array(terrain.blocks[key].to_byte_array())
	packet.resize(1542)
	packet.encode_u16(1030, 0x2000)
	packet.encode_u16(1032, 0x2000)
	terrain.receive(packet, true)
	check(terrain.material_at(0, 0, 2).is_empty(), "Trunk layer became a material")
	for visible in [true, false]:
		terrain.canopy = visible
		if not visible:
			plant(1, 0, 1, "WALL", "TREE", false, "FEATHER")
			terrain.update_visibility(2, 2)
		check(terrain.tree_form(0, 0, 2, "WALL") == (Terrain.FORK | terrain.parent_direction(1)),
				"Upper fork was not attached to its slope")
		check(terrain.tree_form(1, 0, 2, "RAMP") == (Terrain.FORK | Terrain.DOWN),
				"Slope looped back to its own fork")
		var section := terrain.distant_section(key)
		for node in section.get_node("Proxy").get_children():
			check(node.multimesh.mesh != brushes.meshes.post, "Distant fork grew a floor")
		section.free()
		var points := geometry(key)
		for p in points:
			check(p.y >= 1.95, "Upper fork grew a soil slab")
	terrain.canopy = true
	# The same footprint can be a true base over a dug room. A metadata-only
	# change must restore the ground even next to a supported column.
	var revision := terrain.revision
	packet.encode_u16(1030, 0x1000)
	terrain.receive(packet, true)
	check(terrain.revision > revision and terrain.tree_form(0, 0, 2, "WALL") & Terrain.GROUND,
			"Base layer update did not restore the ground")


func check_caps() -> void:
	terrain.clear()
	terrain.update_visibility(1, 3)
	var trees := terrain.trees
	trees.tokens = PackedStringArray(["TOWER_CAP", "BLACK_CAP", "NETHER_CAP", "GOBLIN_CAP"])
	var key := Vector3i(0, 0, 2)
	for i in trees.tokens.size():
		var species := trees.tokens[i]
		plant(i+1, 3, 1, "WALL", "TREE", false, species)
		plant(i+1, 3, 2, "WALL", "MUSHROOM", false, species)
		plant(i+1, 3, 3, "FLOOR", "MUSHROOM", false, species)
		var entry := terrain.tile(null, i+1, 3, 2, terrain.get_cell(i+1, 3, 2))
		check(((entry >> 8) & 127) == trees.profiles[trees.slots[species]].cap, "Wrong cap pigment")
		check((entry & 15) == trees.CAP_WALL and not (entry >> 24), "Caps of unrelated trees merged")
	var lower := geometry(key - Vector3i(0,0,1))
	var middle := geometry(key)
	check(shared(lower, middle) > 10, "Detached cap")
	for p in middle:
		if p.y > 2.3 and p.y < 2.66:
			check(Vector2(p.x-floorf(p.x)-.5, p.z-3.5).length() < .54, "Square cap")
	plant(15, 7, 2, "WALL", "MUSHROOM", false, "BLACK_CAP")
	plant(16, 7, 2, "RAMP", "MUSHROOM", false, "BLACK_CAP")
	var left := geometry(key)
	check(shared(left, geometry(Vector3i(1,0,2))) > 8, "Open seam on cap rim")
	terrain.update_visibility(3, 3)
	var top := geometry(Vector3i(0,0,3))
	check(not top.is_empty(), "Single-level cap floor vanished")
	terrain.toggle_trees()
	check(terrain.tile(null, 1, 3, 2, terrain.get_cell(1,3,2)) == 0, "Cap still visible")
	check(terrain.tile(null, 1, 3, 1, terrain.get_cell(1,3,1)) != 0, "Hidden stipe")
	terrain.clear()
	check(trees.tokens.is_empty(), "Stale species after disconnect")


func check_trunk_lighting() -> void:
	var probes = preload("res://scripts/probes.gd").new()
	check(probes.detail_blocked(probes.TRUNK, Vector3(.5, .5, .5)), "Light through trunk")
	check(not probes.detail_blocked(probes.TRUNK, Vector3(.1, .5, .1)), "Trunk blocks entire cell")
	var parent := Node3D.new()
	probes.initialize(parent, [])
	probes.prepare(terrain, {"details": {}, "objects": {}}, Vector3(15.5,1.4,5.5), 1, true)
	var root_cell := Vector3i(15,1,5)
	var i: int = probes.local_index(root_cell)
	check(probes.base[4*i+3] > probes.base[4*(i+probes.AREA)+3], "Expected shade at the fork")
	check(probes.connected(i,4), "Bark cannot blend into the fork above it")
	check(not probes.connected(i,5), "Light through the ground below a tree")
	check(not probes.connected(i,0), "Probe interpolation across the trunk")
	var center := Vector3(root_cell) + Vector3(.5,.5,.5)
	check(not probes.clear_line(center-Vector3.RIGHT, center+Vector3.RIGHT), "Unblocked ray across a trunk")
	check(probes.clear_line(center + Vector3(.4,0,0), center + Vector3(.4,1,0)), "Blocked ray alongside bark")
	parent.free()


func _initialize() -> void:
	if not brushes.load_local() or not terrain.initialize(brushes):
		quit(1)
		return
	# A real base can have a dug-out level underneath. Its fork crosses
	# x=16 over a floor and continues through a trunk-branch tile.
	plant(15, 5, 0, "SHRUB", "PLANT")
	plant(14, 5, 1, "FLOOR", "GRASS_LIGHT")
	plant(15, 5, 1, "WALL")
	plant(16, 5, 1, "FLOOR", "GRASS_DARK")
	plant(15, 5, 2, "RAMP")
	plant(16, 5, 2, "WALL")
	plant(17, 5, 2, "TRUNK_BRANCH")
	plant(17, 5, 3, "WALL")
	plant(18, 5, 3, "BRANCH")
	plant(18, 6, 3, "TWIG")
	plant(18, 7, 3, "TWIG", "TREE", true)
	terrain.update_visibility(1, 3)
	check_trunk_lighting()
	var base := geometry(Vector3i(0, 0, 1))
	var left := geometry(Vector3i(0, 0, 2))
	var right := geometry(Vector3i(1, 0, 2))
	check_fork_detail(terrain.surface.response)
	var top := geometry(Vector3i(1, 0, 3))
	check(shared(base, left) >= 4, "Detached root")
	check(shared(left, right) >= 16, "Open block edge")
	check(shared(right, top) >= 12, "Detached upper trunk")
	check(terrain.tree_form(15, 5, 1, "WALL") & Terrain.GROUND != 0, "Missing ground")
	for p in right:
		check(p.y > 2.0, "Floating soil underneath a lateral fork")
	var crown := terrain.snapshot(Vector3i(1, 0, 3))
	check(crown.batch.buffers.leaves.size() == 32, "Leaf count includes dead twigs")
	var leaves: ArrayMesh = brushes.meshes.leaves
	check(leaves.get_surface_count() == 1, "Leaf sprays must share a draw surface")
	var source: ArrayMesh = brushes.meshes.sapling
	var leaf_material := leaves.surface_get_material(0)
	for i in source.get_surface_count():
		if source.surface_get_material(i) == leaf_material:
			check(leaves.surface_get_array_len(0) == 3 * source.surface_get_array_len(i), "Missing leaf sprays")
	terrain.toggle_trees()
	check(terrain.snapshot(Vector3i(1, 0, 3)).batch.buffers.is_empty(), "Canopy still drawn")
	check(geometry(Vector3i(1, 0, 2)) == right, "Hiding leaves changed structural wood")
	terrain.update_visibility(2, 2)
	var cut := geometry(Vector3i(1, 0, 2))
	var cap := false
	for p in cut:
		cap = cap or p.y > 2.97
	check(cap and cut != right, "Missing cut face")
	# A diagonal step still needs its elbow when the foliage is hidden.
	plant(7, 8, 1, "WALL")
	plant(7, 8, 2, "BRANCH")
	plant(8, 8, 2, "WALL")
	check(terrain.tree_form(7, 8, 2, "BRANCH") & Terrain.DOWN != 0, "Elbow disappeared")
	check(terrain.tree_form(8, 8, 2, "WALL") & Terrain.GROUND == 0, "Airborne root")
	# Four adjacent trunk cells must form one solid base, not a ring with
	# an open center. Put the common corner on a section boundary.
	terrain.clear()
	for x in [15, 16]:
		for y in [7, 8]:
			plant(x, y, 2, "WALL")
	left = geometry(Vector3i(0, 0, 2))
	right = geometry(Vector3i(1, 0, 2))
	check(shared(left, right) > 12, "Split multi-tile trunk")
	for p in left + right:
		if Vector2(p.x - 16, p.z - 8).length() < .4:
			check(p.y < 2.0 or p.y > 2.95, "Hollow center or internal face")
	check_merged_base()
	check_base_boundary()
	check_species()
	check_crown_detail()
	check_stem()
	check_stalk()
	check_crown_links()
	check_raised_fork()
	check_trunk_layers()
	check_caps()
	terrain.surface.close()
	terrain.root.free()
	print("Tree checks failed: ", failures)
	quit(int(failures != 0))
