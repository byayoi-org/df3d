extends RefCounted

const Batch = preload("res://scripts/batch.gd")
const InteriorLight = preload("res://scripts/interior_light.gd")
const Stairs = preload("res://scripts/stairs.gd")
const Stone = preload("res://scripts/stone_brush.gd")
const Trees = preload("res://scripts/trees.gd")
const Materials = preload("res://scripts/materials.gd")
const M = preload("res://scripts/brushes.gd").Mat
const CARDINAL = [Vector2i(0, 1), Vector2i(1, 0), Vector2i(0, -1), Vector2i(-1, 0)]
const SLAB_DEPTH := .24
const HAS_FINISH := 1 << 15
const Bevels = preload("res://scripts/bevels.gd")
const SECTION_CAP := 1 << 9
const FLOOR_TOP := 1 << 8 # Brush style, above the variant and four edge bits.
# Only stairs that allow travel down pierce the floor of their own tile.
const OPEN_SHAPES := ["", "EMPTY", "RAMP_TOP", "ENDLESS_PIT", "STAIR_DOWN", "STAIR_UPDOWN"]
# Low byte of the native scene tile. The two ends survive a section cut.
const STEM := 7
const FORK := 8
const BRANCH := 9
const GROUND := 16
const DOWN := 32
const UP := 64
const PARENT := 8 # Byte 3, bits 0-1 hold the CARDINAL index when this bit is set.
# D packet material word, shared with Reader::TreeCell. Older streams
# have no layer flags and still use the neighbouring tiles to find bases.
const MATERIAL_ID := 0xfff
const TRUNK_BASE := 1 << 12
const TRUNK_UPPER := 1 << 13
const TRUNK_SHAPES := ["WALL", "RAMP", "TRUNK_BRANCH"]
const SURFACE_SHAPES := ["FLOOR", "SHRUB", "SAPLING", "BOULDER", "PEBBLES", "RAMP"]
# DF uses Z for height. The last step descends one level.
const CROWN_STEPS := [Vector3i.RIGHT, Vector3i.UP, Vector3i.LEFT, Vector3i.DOWN, Vector3i.FORWARD]
enum Link { SHOOT, BRACE, STALK }
var brushes
var blocks := {}
var materials := Materials.new()
var material_blocks := {}
var nodes := {}
var root := Node3D.new()
var dirty := {}
var counts := {}
var canopy := true
var revision := 0
var pending := {}
var lower := 0
var upper := 0
var changes := {}
var fires := {}
var water = preload("res://scripts/water.gd").new()
var unexplored = preload("res://scripts/unexplored.gd").new()
var engravings = preload("res://scripts/engravings.gd").new()
const MAX_SECTIONS := 384
const MAX_RESIDENT := 6144
const MAX_RETIRED := 128
const COVERAGE_BUDGET_USEC := 3500
var detailed := {}
var retired := {} # hidden overlays in least-recently-used order
var view = preload("res://scripts/section_view.gd").new()
signal uploaded
var surface = preload("res://scripts/voxel_surface.gd").new()
var vegetation = preload("res://scripts/vegetation.gd").new()
var trees := Trees.new()
var building_tiles := {}
var stair_spans := {} # Bottom tile -> highest level using the same switchback


func initialize(library) -> bool:
	brushes = library
	unexplored.initialize(brushes)
	vegetation.initialize(brushes.meshes)
	if not surface.initialize(brushes):
		return false
	engravings.materials = [brushes.shader, surface.material]
	trees.initialize(brushes, surface, vegetation.material)
	return true


func clear() -> void:
	engravings.clear()
	unexplored.clear()
	for n in nodes.values():
		n.queue_free()
	nodes.clear()
	detailed.clear()
	retired.clear()
	view = preload("res://scripts/section_view.gd").new()
	revision += 1
	dirty.clear()
	blocks.clear()
	water.snapshots.clear()
	trees.tokens = PackedStringArray()
	material_blocks.clear()
	materials.clear()
	building_tiles.clear()
	stair_spans.clear()
	pending.clear()
	changes.clear()
	fires.clear()
	counts.clear()


func receive(data: PackedByteArray, with_materials := false) -> void:
	var stride := 1542 if with_materials else 1030
	if data.size() % stride:
		return
	for off in range(0, data.size(), stride):
		var key := Vector3i(data.decode_u16(off), data.decode_u16(off + 2), data.decode_u16(off + 4))
		var cells := data.slice(off + 6, off + 1030).to_int32_array()
		var ids := data.slice(off + 1030, off + stride)
		var was_present := blocks.has(key)
		if was_present and blocks[key] == cells and material_blocks.get(key, PackedByteArray()) == ids:
			continue
		changes[key] = true
		if was_present:
			water.snapshot(key,blocks[key],cells)
		if engravings.blocks.has(key):
			engravings.dirty = true
		fires.erase(key)
		if cells.count(0) == 256:
			if not was_present:
				continue
			blocks.erase(key)
			material_blocks.erase(key)
			revision += 1
			counts[key.z] = counts.get(key.z, 1) - 1
			if nodes.has(key):
				nodes[key].queue_free()
				nodes.erase(key)
				detailed.erase(key)
				retired.erase(key)
			dirty.erase(key)
		else:
			blocks[key] = cells
			if with_materials:
				material_blocks[key] = ids
			else:
				material_blocks.erase(key)
			if not was_present:
				counts[key.z] = counts.get(key.z, 0) + 1
			invalidate(key)
		if not stair_spans.is_empty():
			invalidate_stairs(key)
		for dz in range(-1, 2):
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					var adjacent := key + Vector3i(dx, dy, dz)
					if blocks.has(adjacent) and (nodes.has(adjacent) or pending.get("key") == adjacent):
						invalidate(adjacent)


func invalidate(key: Vector3i) -> void:
	revision += 1
	dirty[key] = revision


# A change to an entrance can turn a whole shaft, beyond the normal one-level
# halo. Include the two ends where a new stair can extend an existing shaft.
func invalidate_stairs(key: Vector3i) -> void:
	var area := Rect2i(key.x * 16, key.y * 16, 16, 16).grow(1)
	for base: Vector3i in stair_spans.keys():
		var top: int = stair_spans[base]
		if key.z < base.z - 1 or key.z > top + 1:
			continue
		if not area.has_point(Vector2i(base.x, base.y)):
			continue
		stair_spans.erase(base)
		for z in range(base.z, top + 1):
			if absi(key.z - z) <= 1:
				continue # Already handled by the normal neighbour update.
			var part := Vector3i(base.x >> 4, base.y >> 4, z)
			if nodes.has(part) or pending.get("key") == part:
				invalidate(part)


# Buildings arrive separately from the terrain. Changes to loose items or
# the state of a door should not regenerate an entire section of grass.
func update_building_tiles(footprints: Dictionary, kinds := {}) -> void:
	var current := {}
	var changed := {}
	for p: Vector3i in footprints:
		current[p] = kinds.get(p, "")
		if current[p] == "building_door" and footprints[p][1] <= 0:
			current[p] = ""
		if building_tiles.get(p) != current[p]:
			changed[Vector3i(p.x >> 4, p.y >> 4, p.z)] = true
		building_tiles.erase(p)
	for p: Vector3i in building_tiles:
		changed[Vector3i(p.x >> 4, p.y >> 4, p.z)] = true
	building_tiles = current
	for key in changed:
		if blocks.has(key) and (nodes.has(key) or pending.get("key") == key):
			invalidate(key)


func get_cell(x: int, y: int, z: int) -> int:
	var key := Vector3i(x >> 4, y >> 4, z)
	if not blocks.has(key):
		return 0
	return blocks[key][(y & 15) * 16 + (x & 15)]


func material_word(x: int, y: int, z: int) -> int:
	var key := Vector3i(x >> 4, y >> 4, z)
	if not material_blocks.has(key):
		return 0
	var ids: PackedByteArray = material_blocks[key]
	return ids.decode_u16(2 * ((y & 15) * 16 + (x & 15)))


func material_at(x: int, y: int, z: int) -> Dictionary:
	return materials.entries.get(material_word(x, y, z) & MATERIAL_ID, {})


func rebuild_view(camera: Camera3D, focus: Vector3) -> void:
	rebuild(focus, lower, upper, INF, camera)


# Fixed captures can request a bounded patch without a live camera.
func rebuild(focus: Vector3, low: int, high: int, radius: float, camera: Camera3D = null) -> void:
	if not brushes or surface.child.is_empty():
		return
	view.refresh(self, camera, focus, low, high, radius)
	if surface.collect():
		if not pending.is_empty() and view.wanted.get(pending.key, false) and dirty.get(pending.key) == pending.version:
			var key: Vector3i = pending.key
			if pending.overlay:
				if not nodes.has(key) or dirty.has(key):
					publish(key, distant_section(key), false)
				var overlay := finish(pending)
				nodes[key].add_child(overlay)
				promote(key, overlay)
				uploaded.emit()
			else:
				publish(key, finish(pending), true)
		pending.clear()
		surface.response = []
	var deadline := Time.get_ticks_usec() + COVERAGE_BUDGET_USEC
	while surface.task < 0 and not view.detail.is_empty():
		var key: Vector3i = view.detail.pop_back()
		if detailed.has(key) and not dirty.has(key):
			continue
		if camera and retired.has(key) and not dirty.has(key):
			var cached: Node3D = retired[key]
			retired.erase(key)
			promote(key, cached)
			if Time.get_ticks_usec() >= deadline:
				break
			continue
		# A cold arrival needs coverage immediately. An edit, in contrast,
		# keeps its existing geometry until the new overlay is ready.
		if camera and not nodes.has(key):
			publish(key, distant_section(key), false)
		pending = snapshot(key, camera != null)
		surface.dispatch(pending.ground)
	# Fill the rest of the view while the high-resolution worker is busy.
	while not view.coverage.is_empty() and Time.get_ticks_usec() < deadline:
		var key: Vector3i = view.coverage.pop_back()
		if nodes.has(key) and not dirty.has(key):
			continue
		if pending.get("key") == key and view.wanted.get(key, false) and dirty.get(key) == pending.version:
			continue
		publish(key, distant_section(key), false)


func publish(key: Vector3i, section: Node3D, fine: bool) -> void:
	if nodes.has(key):
		nodes[key].visible = false
		nodes[key].queue_free()
		retired.erase(key)
	nodes[key] = section
	root.add_child(section)
	if fine:
		detailed[key] = section
	else:
		detailed.erase(key)
	dirty.erase(key)
	uploaded.emit()


# Keep the base and its instancing buffers for the whole residency of a
# section. Only the proxy and the high resolution overlay are exclusive.
func promote(key: Vector3i, overlay: Node3D) -> void:
	while detailed.size() >= MAX_SECTIONS:
		var victim: Vector3i = view.victims.pop_back()
		if detailed.has(victim): # A map edit may already have replaced it.
			demote(victim)
	nodes[key].get_node("Proxy").visible = false
	overlay.visible = true
	detailed[key] = overlay


func demote(key: Vector3i) -> void:
	var overlay: Node3D = detailed[key]
	if overlay == nodes[key]: # Fixed captures have no separate proxy.
		publish(key, distant_section(key), false)
		return
	overlay.visible = false
	detailed.erase(key)
	nodes[key].get_node("Proxy").visible = true
	retired[key] = overlay
	if retired.size() > MAX_RETIRED:
		var oldest: Vector3i = retired.keys().front()
		retired[oldest].queue_free()
		retired.erase(oldest)


func evict(key: Vector3i) -> void:
	nodes[key].visible = false
	nodes[key].queue_free()
	nodes.erase(key)
	detailed.erase(key)
	retired.erase(key)
	fires.erase(key)
	dirty[key] = revision


# The same tile decoder places stairs, construction, foliage and props at
# both distances. Batch the natural ground, walls and wood together using
# the post's box instead of sampling the continuous density field. Keep
# constructed slabs in their own batch so they can still cast shadows.
func distant_section(key: Vector3i) -> Node3D:
	var batch = Batch.new(brushes)
	var proxy = Batch.new(brushes)
	var wood := {}
	var cells: PackedInt32Array = blocks[key]
	var emitters := []
	var wet := false
	for i in cells.size():
		var code := cells[i]
		if not code:
			continue
		var x := key.x * 16 + (i & 15)
		var y := key.y * 16 + (i >> 4)
		var p := Vector3(x + .5, key.z, y + .5)
		var entry := tile(batch, x, y, key.z, code, true, false, wood)
		if code & (7 << 16):
			wet = true
		if is_fire(entry, code):
			emitters.append(p + Vector3.UP * maxf(.3, (code >> 16 & 7) * .13 + .04))
		var form := entry & 15
		if not form:
			continue
		var mat := (entry >> 8) & 31
		var side := (entry >> 16) & 31
		proxy.finish_id = finish_from_entry(entry)
		var tint := 0 if proxy.finish_id else (entry >> 24) & 15
		if form == Stone.BOULDER or form == Stone.PEBBLES:
			Stone.proxy(proxy, p, entry, mat, side, tint)
		elif form >= Trees.CAP_WALL:
			var slot := (entry >> 8) & 127
			if form == Trees.CAP_WALL and not (entry & (255 << 24)):
				proxy.put("far_cap", p + Vector3.UP * .48, Vector3(1, 1.04, 1), M.BARK, -1, 1, slot)
			elif form == Trees.CAP_FLOOR:
				if entry & DOWN and not (entry & (255 << 24)) and key.z > lower:
					continue
				proxy.put("post", p + Vector3.DOWN * SLAB_DEPTH, Vector3(1, SLAB_DEPTH, 1), M.BARK, -1, 1, slot)
			elif form == Trees.CAP_RAMP:
				var walls := (entry >> 28) & 15
				var turn := 0
				while turn < 3 and not (walls & (1 << turn)):
					turn += 1
				proxy.put("ramp", p, Vector3.ONE, M.BARK, -1, 1, slot, turn)
			else:
				proxy.put("post", p, Vector3.ONE, M.BARK, -1, 1, slot)
			continue
		elif form >= STEM:
			var slot := (entry >> 8) & 127
			var width := (.43 if form == STEM else (.26 if form == FORK else .1)) * ((entry >> 16) & 127) * .01
			if entry & GROUND:
				# Extend each half of a shared trunk all the way to its neighbours.
				var sides := base_edges(x, y, key.z)
				var extent := Vector3(width, 1, width)
				var center := p
				for side_index in 4:
					if sides & (1 << side_index):
						var d: Vector2i = CARDINAL[side_index]
						var extra := Vector3(d.x, 0, d.y) * ((1.0 - width) * .5)
						extent += extra.abs()
						center += extra * .5
				if sides:
					proxy.put("post", center, extent, M.BARK, -1, 1, slot)
				else:
					proxy.put("far_stem", p + Vector3.UP * .5, extent, M.BARK, -1, 1, slot)
			else:
				distant_limb(proxy, Vector3i(x, y, key.z), entry, width, slot, wood)
				continue
			mat = M.GRASS
			side = M.DIRT
			tint = 0
		elif form == 2:
			proxy.put("post", p + Vector3.DOWN * SLAB_DEPTH, Vector3(1, 1 + SLAB_DEPTH, 1), mat, side, 1, tint)
			continue
		elif form >= 3:
			proxy.put("ramp", p, Vector3.ONE, mat, side, 1, tint, form - 3)
		proxy.put("post", p + Vector3.DOWN * SLAB_DEPTH, Vector3(1, SLAB_DEPTH, 1), mat, side, 1, tint | FLOOR_TOP)
	for mesh in ["far_leaves", "far_leaf_stems"]:
		if batch.buffers.has(mesh):
			proxy.buffers[mesh] = batch.buffers[mesh]
			batch.buffers.erase(mesh)
	var section: Node3D = batch.make()
	var simplified: Node3D = proxy.make()
	simplified.name = "Proxy"
	section.add_child(simplified)
	# Keep direct shadows on the detailed neighbourhood and built structures.
	# Avoid resubmitting distant terrain and foliage for every shadow cascade.
	for instance: MultiMeshInstance3D in simplified.get_children():
		if instance.multimesh.mesh in [brushes.meshes.far_leaves, brushes.meshes.far_leaf_stems,
				brushes.meshes.post, brushes.meshes.far_stem, brushes.meshes.far_cap]:
			instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if wet:
		water.add_to(section, key, self)
	if not emitters.is_empty():
		fires[key] = emitters
	InteriorLight.assign_storey(section, key.z)
	return section


func snapshot(key: Vector3i, overlay := false) -> Dictionary:
	var batch = Batch.new(brushes)
	var wood := {}
	var ground := PackedInt32Array()
	ground.resize(3 * 324)
	var emitters := []
	for dz in range(-1, 2):
		var z := key.z + dz
		# Only displayed boundary sections need new caps. Lighting uses uncut blocks.
		if z < lower or z > upper:
			continue
		for row in 18:
			for col in 18:
				var x := key.x * 16 + col - 1
				var y := key.y * 16 + row - 1
				var code := get_cell(x, y, z)
				if not code:
					continue
				var inside := dz == 0 and row > 0 and row < 17 and col > 0 and col < 17
				var entry := tile(batch if inside else null, x, y, z, code, false, overlay, wood)
				# A halo tile cannot see its far neighbour inside the native stack.
				# Grounded stems have no parent, so their direction bits are free.
				if (entry & 31) == (STEM | GROUND) and (row == 0 or row == 17 or col == 0 or col == 17):
					entry |= base_edges(x, y, z) << 24
				ground[(dz + 1) * 324 + row * 18 + col] = entry
				if inside and is_fire(entry, code):
					emitters.append(Vector3(x + .5, z + maxf(.3, (code >> 16 & 7) * .13 + .04), y + .5))
	return {"ground":ground, "batch":batch, "key":key, "version":dirty.get(key), "emitters":emitters, "overlay":overlay}


func finish(job: Dictionary) -> Node3D:
	var section: Node3D = job.batch.make()
	var node: MeshInstance3D = surface.upload(job.key)
	if node:
		section.add_child(node)
	if not job.overlay:
		water.add_to(section, job.key, self)
		if not job.emitters.is_empty():
			fires[job.key] = job.emitters
	InteriorLight.assign_storey(section, job.key.z)
	return section


# Deterministic path for fixed-camera captures.
func make_section(key: Vector3i) -> Node3D:
	assert(surface.task < 0)
	var job := snapshot(key)
	surface.generate(job.ground)
	return finish(job)


func update_visibility(low: int, high: int) -> void:
	unexplored.update_visibility(low, high, unexplored.immersive)
	for key: Vector3i in nodes:
		nodes[key].visible = key.z >= low and key.z <= high
		if key.z in [lower, upper, low, high] and (lower != low or upper != high):
			invalidate(key)
	if not pending.is_empty() and blocks.has(pending.key) and (lower != low or upper != high):
		invalidate(pending.key)
	lower = low
	upper = high


func toggle_trees() -> void:
	canopy = not canopy
	if not pending.is_empty() and blocks.has(pending.key):
		invalidate(pending.key)
	for key in nodes:
		invalidate(key)


func climb(x: int, y: int, z: int) -> int:
	var best := 0
	var score := -1
	for i in 4:
		var dir: Vector2i = CARDINAL[i]
		var t := get_cell(x + dir.x, y + dir.y, z) & 65535
		if t >= brushes.tiles.size():
			continue
		var adj: String = brushes.tiles[t][0]
		var value := 2 if adj == "WALL" else 0
		if get_cell(x + dir.x, y + dir.y, z + 1):
			value += 1
		if value > score:
			score = value
			best = i
	return best


# Occlusion for floor edges from neighbouring walls, in DF map coordinates.
func edges(x: int, y: int, z: int) -> int:
	var mask := 0
	for i in 4:
		var d: Vector2i = CARDINAL[i]
		var idx := get_cell(x + d.x, y + d.y, z) & 65535
		if idx < brushes.tiles.size() and brushes.tiles[idx][0] == "WALL":
			mask |= 1 << i
	return mask


func tile_info(x: int, y: int, z: int) -> Array:
	var id := get_cell(x, y, z) & 65535
	return brushes.tiles[id] if id and id < brushes.tiles.size() else ["", ""]


# Always query the map, not the residency list, across a chunk boundary.
# Side faces below grade touch a neighbour's slab. A slab above a wall
# takes ownership of its visible lip and continues its outside corners.
func exposed_edges(x: int, y: int, z: int, wall: bool) -> int:
	var mask := 0
	for i in 4:
		var d: Vector2i = CARDINAL[i]
		var other := tile_info(x+d.x, y+d.y, z)
		if wall:
			if other[0] in ["WALL","FORTIFICATION"]:
				continue
			if z < upper and tile_info(x+d.x,y+d.y,z+1)[0] in ["WALL","FLOOR","STAIR_UP"]:
				continue
		else:
			if other[0] not in OPEN_SHAPES:
				continue
			if other[0] in ["STAIR_DOWN","STAIR_UPDOWN"]:
				var plan := Stairs.layout(self,Vector3i(x+d.x,y+d.y,z),other[0])
				var exit_dir: Vector3i = Stairs.ENTRIES[plan.turn]
				if not plan.folded:
					exit_dir = -exit_dir
				if exit_dir == Vector3i(-d.x,-d.y,0):
					continue
			if z > lower and tile_info(x+d.x, y+d.y, z-1)[0] == "WALL":
				continue
		mask |= 1 << i
	return mask


# Two diagonally touching solid cells share a line rather than a face.
# Cutting both vertical corners there would open a slit to the sky.
func upright_corners(x: int, y: int, z: int, exposed: int, wall: bool) -> int:
	var corners := Bevels.corners(exposed)
	for i in 4:
		if not (corners & (16 << i)):
			continue
		var d: Vector2i = CARDINAL[i] + CARDINAL[(i+1)%4]
		var diagonal := tile_info(x+d.x,y+d.y,z)
		if diagonal[0] == "WALL" or (not wall and diagonal[0] not in OPEN_SHAPES):
			corners &= ~(16 << i)
	return corners


func wall_height(x: int, y: int, z: int) -> float:
	# A visible wall or slab above starts at z + 1 - SLAB_DEPTH. Meet it
	# exactly so the two brushes never draw the same strip of masonry.
	if z < upper:
		var above := tile_info(x, y, z + 1)
		if above[1] == "CONSTRUCTION" and above[0] in ["WALL", "FLOOR", "STAIR_UP"]:
			return 1.0
	return .99 + SLAB_DEPTH


func is_trunk(info: Array) -> bool:
	return info[1] in ["TREE", "ROOT"] and info[0] in TRUNK_SHAPES


func parent_direction(index: int) -> int:
	return (PARENT | index) << 24


# A neighbouring crown can occupy the cell directly above another tree.
# Don't turn a different species into a trunk extension or a parent branch.
func tree_neighbor(x: int, y: int, z: int, owner: int) -> Array:
	var code := get_cell(x, y, z)
	var id := code & 65535
	if not id or id >= brushes.tiles.size():
		return ["", ""]
	var info: Array = brushes.tiles[id]
	if info[1] in ["TREE", "ROOT", "MUSHROOM"]:
		var a := Trees.species_index(owner)
		var b := Trees.species_index(code)
		if a >= 0 and b >= 0 and a != b:
			return ["", ""]
	return info


func base_edges(x: int, y: int, z: int) -> int:
	var mask := 0
	var owner := get_cell(x, y, z)
	var dead: bool = tile_info(x, y, z)[2].contains("DEAD")
	for i in 4:
		var d: Vector2i = CARDINAL[i]
		var other := tree_neighbor(x + d.x, y + d.y, z, owner)
		if not is_trunk(other) or other[2].contains("DEAD") != dead:
			continue
		if tree_form(x + d.x, y + d.y, z, other[0]) & GROUND:
			mask |= 1 << i
	return mask


# Choose one path to the nearest supporting column. Linking every adjacent
# pair would turn a fork spanning several tiles into a closed wooden frame.
func trunk_parent(x: int, y: int, z: int) -> int:
	var owner := get_cell(x, y, z)
	var start := Vector2i(x, y)
	var path := {start: 0}
	var queue := [start]
	var fallback := 0
	var cursor := 0
	while cursor < queue.size():
		var p: Vector2i = queue[cursor]
		cursor += 1
		for i in 4:
			var q: Vector2i = p + CARDINAL[i]
			if path.has(q):
				continue
			var other := tree_neighbor(q.x, q.y, z, owner)
			if not is_trunk(other):
				continue
			var direction: int = path[p] if p != start else parent_direction(i)
			var below := tree_neighbor(q.x, q.y, z - 1, owner)
			if is_trunk(below):
				return direction
			if below[1] == "TREE" and not fallback:
				fallback = direction
			path[q] = direction
			queue.append(q)
	return 0 if tree_neighbor(x, y, z - 1, owner)[1] == "TREE" else fallback


func tree_form(x: int, y: int, z: int, shape: String, fungal_crown := false) -> int:
	# Read the real neighbours even in single-level mode. A cut through a
	# trunk needs a wood cap, never a new patch of ground or a second tree.
	var owner := get_cell(x, y, z)
	var above := tree_neighbor(x, y, z + 1, owner)
	var below := tree_neighbor(x, y, z - 1, owner)
	if shape in ["BRANCH", "TWIG"]:
		# Keep a load-bearing branch even when the leaf canopy is hidden.
		var supports := is_trunk(above) and not trunk_parent(x, y, z + 1)
		# Route fleshy stalks through live, supported cells only. A dead
		# twig or an isolated leaf below cannot provide a vertical joint.
		if fungal_crown and canopy and not supports:
			var at := Vector3i(x, y, z)
			var parent := crown_parent(at, owner, {}, Link.STALK)
			if parent == at:
				return 0
			var arm := BRANCH
			if above[0] in ["TWIG", "BRANCH"] and not above[2].contains("DEAD"):
				if crown_parent(at + Vector3i.BACK, owner, {}, Link.STALK) == at:
					arm |= UP
			if parent.z < z:
				return arm | DOWN
			return arm | parent_direction(CARDINAL.find(Vector2i(parent.x - x, parent.y - y)))
		if is_trunk(below) and tree_form(x, y, z - 1, below[0]):
			if supports:
				return FORK | DOWN | UP
			for d: Vector2i in CARDINAL:
				if is_trunk(tree_neighbor(x + d.x, y + d.y, z, owner)) and not tree_neighbor(x + d.x, y + d.y, z - 1, owner)[0]:
					return FORK | DOWN
			return BRANCH | DOWN if shape == "BRANCH" and canopy else 0
		if not supports and (shape == "TWIG" or not canopy):
			return 0
		var limb := FORK | UP if supports else BRANCH
		for i in 4:
			var d: Vector2i = CARDINAL[i]
			var other := tree_neighbor(x + d.x, y + d.y, z, owner)
			if is_trunk(other) and tree_form(x + d.x, y + d.y, z, other[0]):
				return limb | parent_direction(i)
		return limb if supports else 0
	if shape not in TRUNK_SHAPES:
		return 0
	var layer := material_word(x, y, z)
	if layer & TRUNK_BASE:
		return STEM | DOWN | UP | GROUND
	var ends := UP if above[1] in ["TREE", "ROOT", "MUSHROOM"] else 0
	if not is_trunk(below) or below[1] == "ROOT":
		# Floors directly under an overhang can also occur under a real
		# tree base (e.g. above a dug room). Check the surface on this level.
		var lateral := false
		var surface_here := false
		var elbow := 0
		var wall := 0
		var slope := 0
		for i in 4:
			var d: Vector2i = CARDINAL[i]
			var other := tree_neighbor(x + d.x, y + d.y, z, owner)
			lateral = lateral or is_trunk(other)
			if other[1] in ["TREE", "ROOT"]:
				if other[0] == "WALL":
					wall = parent_direction(i)
				elif other[0] == "RAMP":
					slope = parent_direction(i)
				# A trunk can step sideways over open air via a branch
				# immediately above the previous layer's column.
				if not below[0] and is_trunk(tree_neighbor(x + d.x, y + d.y, z - 1, owner)):
					elbow = parent_direction(i)
			elif other[0] in SURFACE_SHAPES:
				surface_here = true
		if below[1] == "ROOT" and not (layer & TRUNK_UPPER):
			return STEM | DOWN | UP | GROUND
		if lateral:
			var parent := trunk_parent(x, y, z)
			if parent:
				return FORK | ends | parent
		if elbow and not surface_here:
			return FORK | ends | elbow
		if below[1] != "TREE":
			if layer & TRUNK_UPPER:
				# The supporting column may be outside revealed space. Keep
				# the bend attached to its slope and cut the column at the floor.
				if shape == "WALL" and slope:
					return FORK | ends | slope
				return (STEM if shape == "WALL" else FORK) | ends | DOWN
			# Old recordings can assign an overhang to a neighbouring leaf.
			# Leave an isolated piece out instead of growing soil above a floor.
			if not surface_here and not lateral and below[0] in SURFACE_SHAPES \
					and not is_trunk(above) and brushes.tiles[owner & 65535][1] == "TREE":
				return 0
			if not surface_here and shape != "WALL":
				# A lone slope at the edge of revealed space has no visible
				# joint. Don't invent a downward stump in an empty cell.
				if not lateral and not ends and not below[0]:
					return 0
				return FORK | ends | (wall if wall else DOWN)
			return STEM | DOWN | UP | GROUND
	if shape == "WALL" and below[0] == "WALL":
		return STEM | DOWN | ends
	return FORK | DOWN | ends


# A number of neighbouring sprays can visit the same fork during one
# section build. Discard the cache with the build so edits need no flush.
func wood_entry(at: Vector3i, wood: Dictionary, code := 0) -> int:
	if wood.has(at):
		return wood[at]
	if not code:
		code = get_cell(at.x, at.y, at.z)
	var id := code & 65535
	if not id or id >= brushes.tiles.size():
		return 0
	var info: Array = brushes.tiles[id]
	if info[1] not in ["TREE", "ROOT"]:
		return 0
	var dead: bool = info[2].contains("DEAD")
	var style := trees.profile(code, dead)
	var form := tree_form(at.x, at.y, at.z, info[0], style.fungus and not dead)
	var entry := Trees.pack(form, style, absi(hash(at))) if form else 0
	wood[at] = entry
	return entry


# Match Wood::joint in native/voxel.cpp, including leaning forks. A twig
# without voxel wood gets its own stable joint, shared by all its children.
func tree_joint(at: Vector3i, entry: int) -> Vector3:
	var p := Vector3(at.x + .5, at.z, at.y + .5)
	if not entry:
		var seed_n := absi(hash(at))
		var jitter := Vector3((seed_n >> 4) & 255, (seed_n >> 12) & 255, (seed_n >> 20) & 255)
		return p + Vector3.UP * .5 + (jitter / 255.0 - Vector3.ONE * .5) * Vector3(.39, .25, .39)
	if entry & GROUND:
		var sides := base_edges(at.x, at.y, at.z)
		if sides:
			return p + Vector3(.25 * ((sides >> 1 & 1) - (sides >> 3 & 1)), .375,
					.25 * ((sides & 1) - (sides >> 2 & 1)))
	var seed4 := (entry >> 28) & 15
	var kind := entry & 15
	var lateral := (entry >> 24) & PARENT
	var fungus := bool(entry & (128 << 16))
	var offset := Vector3((seed4 & 3) - 1.5, (seed4 * 7 % 5) - 2, (seed4 >> 2) - 1.5)
	if fungus and kind == BRANCH:
		return p + (offset * Vector3(.32, .46, .32) + Vector3.UP * 4.0) / 8.0
	var spread := (.43 if fungus else .68) if kind == STEM else .88
	offset *= Vector3(spread, .33, spread)
	offset.y += 4.55 if kind == BRANCH else (5.65 if lateral else 2.3)
	if lateral:
		var dir: Vector2i = CARDINAL[(entry >> 24) & 3]
		offset += Vector3(dir.x, 0, dir.y) * (.35 if kind == BRANCH else 1.18)
	return p + offset / 8.0


# Match the voxel centreline even when only one side of a section
# boundary has been promoted. Vertical neighbours share a half-way joint.
func distant_limb(proxy, at: Vector3i, entry: int, width: float, slot: int, wood: Dictionary) -> void:
	var joint := tree_joint(at, entry)
	var parent := (entry >> 24) & 15
	if parent & PARENT:
		var d: Vector2i = CARDINAL[parent & 3]
		var q := at + Vector3i(d.x, d.y, 0)
		var other := wood_entry(q, wood)
		if other:
			Trees.segment(proxy, tree_joint(q, other), joint, width, slot)
	for dz in [-1, 1]:
		if not (entry & (DOWN if dz < 0 else UP)):
			continue
		var edge := joint
		if at.z + dz >= lower and at.z + dz <= upper:
			var q := at + Vector3i(0, 0, dz)
			var other := wood_entry(q, wood)
			if other:
				edge = joint.lerp(tree_joint(q, other), .5)
		edge.y = at.z + (1 if dz > 0 else 0)
		if dz < 0:
			Trees.segment(proxy, edge, joint, width, slot)
		else:
			Trees.segment(proxy, joint, edge, width, slot)


# Take one step along a shortest route to solid wood. A load-bearing fork
# needs to reach the trunk itself even when intervening twigs are hidden.
func crown_parent(start: Vector3i, owner: int, wood: Dictionary, link: Link) -> Vector3i:
	var queue := [start]
	var first := {start: start}
	var cursor := 0
	var steps := 4 if link == Link.BRACE else CROWN_STEPS.size()
	var turn := 4 if link == Link.STALK else absi(hash(start)) % steps
	while cursor < queue.size():
		var p: Vector3i = queue[cursor]
		cursor += 1
		for i in steps:
			var q: Vector3i = p + CROWN_STEPS[(i + turn) % steps]
			if first.has(q):
				continue
			var other := tree_neighbor(q.x, q.y, q.z, owner)
			if other[1] != "TREE" or other[2].contains("DEAD"):
				continue
			if (link == Link.SHOOT or is_trunk(other)) and wood_entry(q, wood):
				return q if link == Link.BRACE or p == start else first[p]
			if other[0] in ["BRANCH", "TWIG"]:
				first[q] = q if p == start else first[p]
				queue.append(q)
	return start


static func finish_from_entry(entry: int) -> int:
	if not (entry & HAS_FINISH):
		return 0
	return ((entry >> 24) & 255) | (((entry >> 13) & 3) << 8) | (((entry >> 21) & 3) << 10)


static func is_fire(entry: int, code: int) -> bool:
	return ((entry & 15) < STEM and not (entry & HAS_FINISH) and ((entry >> 24) & 15) == 2) or ((code >> 16) & 15) > 8


func tile(batch, x: int, y: int, z: int, code: int, distant := false, overlay := false, wood := {}) -> int:
	var id := code & 65535
	if id >= brushes.tiles.size():
		return 0
	var info: Array = brushes.tiles[id]
	var shape: String = info[0]
	var material: String = info[1]
	var special: String = info[2]
	var p := Vector3(x + 0.5, z, y + 0.5)
	var seed_n := absi(hash(Vector3i(x, y, z)))
	var variation := (seed_n % 101) / 100.0
	var shade := 1.0 + (variation - 0.5) * 0.18
	var mat := M.ROCK
	var side := M.CAVE
	var tint := 0
	var artificial := material == "CONSTRUCTION"
	var dead := special.contains("DEAD")
	if material in ["TREE", "ROOT"]:
		var at := Vector3i(x, y, z)
		var entry := wood_entry(at, wood, code)
		if not batch or dead or material != "TREE":
			return entry
		var brace := (entry & (255 | (PARENT << 24))) == (FORK | UP)
		if not canopy and not brace:
			return entry
		var style := trees.profile(code, dead)
		if overlay and (not canopy or style.crown != "leaves"):
			return entry
		var joint := tree_joint(at, entry)
		if not entry and (not style.crown or style.fungus or shape not in ["BRANCH", "TWIG"]):
			return 0
		if brace or not entry:
			var target := crown_parent(at, code, wood, Link.BRACE if brace else Link.SHOOT)
			if target == at:
				return entry
			if not overlay:
				var parent := tree_joint(target, wood[target])
				if parent.y < lower:
					parent = parent.lerp(joint, (lower - parent.y) / (joint.y - parent.y))
				var girth := 2.6 if brace else (.68 if shape == "TWIG" else 1.0)
				Trees.shoot(batch, parent, joint, girth, style, seed_n)
		if canopy:
			trees.crown(batch, joint, shape, style, seed_n, distant, overlay)
		return entry
	if material == "MUSHROOM":
		return trees.cap_tile(self, x, y, z, shape, code, dead) if canopy else 0
	match material:
		"SOIL", "POOL", "RIVER", "BROOK":
			mat = M.DIRT
			side = M.DIRT
		"PLANT":
			mat = M.DIRT if dead else M.GRASS
			side = M.DIRT
		"GRASS_LIGHT", "GRASS_DARK":
			mat = M.GRASS if material == "GRASS_LIGHT" else M.LEAF
			side = M.DIRT
		"GRASS_DRY", "GRASS_DEAD", "DRIFTWOOD":
			mat = M.DRY
			side = M.DIRT
		"CONSTRUCTION":
			mat = M.CASTLE
			side = M.MASONRY
		"FROZEN_LIQUID":
			mat = M.ICE
			side = mat
			shade *= 2.2
		"MINERAL", "FEATURE":
			mat = M.CAVE
			side = M.ROCK
			tint = 6
		"FIRE", "MAGMA", "CAMPFIRE":
			mat = M.RED
			tint = 2
		"LAVA_STONE", "ASHES", "HFS":
			mat = M.CAVE
			shade *= .68
		_:
			tint = 6
			shade *= .95 + ((code >> 22) & 15) * .025
	if special == "SMOOTH" and not artificial:
		mat = M.PAVING
		side = M.BRICK
	var raw := material_at(x, y, z)
	var finish: int = raw.get("id", 0)
	if finish:
		var pair: Vector2i = raw.built if artificial else raw.natural
		if material.begins_with("GRASS_") or (material == "PLANT" and not dead):
			# Grass remains a surface cover. Only the exposed cut gets the substrate.
			side = pair.y
		elif material in ["SOIL", "PLANT"] and pair.x in [M.ROCK, M.CAVE]:
			# Cavern mud over a rock layer is still soil at the walking surface.
			mat = M.DIRT
			side = pair.y
		elif special != "SMOOTH" or artificial:
			mat = pair.x
			side = pair.y
		tint = 0
		shade = 1.0 + (variation - .5) * .09
	if code & (1 << 21):
		mat = M.MOSS
	var entry := 0
	if not artificial and shape not in OPEN_SHAPES and shape != "FORTIFICATION":
		var form := 2 if shape == "WALL" else 1
		if shape == "RAMP":
			form = 3 + climb(x, y, z)
		elif shape in ["BOULDER", "PEBBLES"]:
			form = (Stone.BOULDER if shape == "BOULDER" else Stone.PEBBLES) | ((seed_n & 3) << 4)
		entry = form | (mat << 8) | (side << 16)
		if finish:
			# native/voxel.cpp moves the high four bits around stone_detail.
			entry |= HAS_FINISH | (((finish >> 8) & 3) << 13) | (((finish >> 10) & 3) << 21) | ((finish & 255) << 24)
		else:
			entry |= (tint | (((code >> 22) & 15) << 4)) << 24
	if not batch:
		return entry
	var woody := shape in ["SAPLING", "SHRUB"]
	var grass := shape == "FLOOR" and material.begins_with("GRASS_") and mat != M.MOSS
	if (woody or grass) and not building_tiles.has(Vector3i(x, y, z)):
		if woody and not overlay and not (shape == "SAPLING" and trees.sapling(batch, p, code, seed_n, dead)):
			vegetation.woody(batch, p, seed_n, shape == "SAPLING", dead)
		if not distant and not (code & (7 << 16)) and not get_cell(x, y, z + 1):
			vegetation.ground(batch, p, seed_n, "GRASS_DRY" if woody and dead else material)
	if overlay:
		return entry
	if z < upper and building_tiles.get(Vector3i(x,y,z)) == "building_door":
		# The fitted door is .68 high. Bridge the gap to the underside
		# of the displayed ceiling without expanding the walk collider.
		var above := tile_info(x,y,z+1)
		if above[0] not in OPEN_SHAPES and above[1] not in ["TREE","ROOT","MUSHROOM"]:
			var turn := int(tile_info(x,y-1,z)[0]=="WALL" and tile_info(x,y+1,z)[0]=="WALL")
			var trim := material_at(x,y,z+1)
			batch.use_material(trim)
			var height := 1.0 - SLAB_DEPTH if above[1]=="CONSTRUCTION" else .98
			batch.put("beam",p+Vector3.UP*.64,Vector3(1,height-.64,.32),M.CASTLE,M.MASONRY,1,0,turn)
			batch.use_material({})
	batch.finish_id = finish
	if artificial and materials.calibrated:
		shade = 1.0
	if shape.begins_with("STAIR"):
		batch.layers = Vector2i(mat, side) if finish else Vector2i(-1, -1)
		Stairs.flight(self, batch, p, Vector3i(x, y, z), shape, artificial)
		batch.layers = Vector2i(-1, -1)
	if shape == "WALL":
		if artificial:
			# The solid brush already fills both corners, including the jambs.
			var bounds := Vector3(1, wall_height(x, y, z), 1)
			var covered: bool = tile_info(x,y,z+1)[0] not in OPEN_SHAPES
			var cut := covered and z == upper
			var mask := 0 if covered else exposed_edges(x,y,z,true)
			mask |= upright_corners(x,y,z,15 ^ edges(x,y,z),true)
			batch.put("wall", p + Vector3.DOWN * SLAB_DEPTH, bounds, mat, side,
				shade * (1.0 if materials.calibrated else 1.14), tint | (SECTION_CAP if cut else 0), 0, mask)
	elif shape == "FORTIFICATION":
		batch.put("window", p, Vector3(1, 1, .72), mat if finish else M.CASTLE, side if finish else M.MASONRY, shade)
	elif shape == "RAMP":
		if artificial:
			batch.put("ramp", p, Vector3.ONE, mat, side, shade, tint, climb(x, y, z))
	elif shape not in OPEN_SHAPES:
		if artificial:
			if not (code & (1 << 20)):
				tint += edges(x, y, z) * 16
			var mask := exposed_edges(x,y,z,false)
			batch.put("floor", p + Vector3.DOWN * SLAB_DEPTH, Vector3(1, SLAB_DEPTH, 1), mat, side,
				shade, tint | FLOOR_TOP, 0, mask | upright_corners(x,y,z,mask,false))
		if special == "TRACK":
			batch.finish_id = 0
			for s in [-.24, .24]:
				batch.put("beam", p + Vector3(s, 0, 0), Vector3(.07, .045, 1), M.IRON)
	batch.finish_id = 0
	return entry
