extends RefCounted

const Masonry = preload("res://scripts/buildings/masonry.gd")
const Rooms = preload("res://scripts/rooms.gd")
var rooms := Rooms.new()
var observed := {}
var sky_pages := {}
var craft := true
var ambience := true
const Batch = preload("res://scripts/batch.gd")
const TerrainLights = preload("res://scripts/terrain_lights.gd")
const Stairs = preload("res://scripts/stairs.gd")
const Ramps = preload("res://scripts/ramps.gd")
const Stone = preload("res://scripts/stone_brush.gd")
const Trees = preload("res://scripts/trees.gd")
const Materials = preload("res://scripts/materials.gd")
const Family = Materials.Family
const STONEWORK := [Family.STONE,Family.GLASSY_ROCK,Family.MARBLE,Family.GRANITE,Family.BEDDED,Family.CLAY,Family.ORE]
const M = preload("res://scripts/brushes.gd").Mat
const CARDINAL = [Vector2i(0, 1), Vector2i(1, 0), Vector2i(0, -1), Vector2i(-1, 0)]
const SLAB_DEPTH := .24
const HAS_FINISH := 1 << 15
const Bevels = preload("res://scripts/bevels.gd")
const WALL_FACE := 1<<10
const SECTION_CAP := 1 << 9
const FLOOR_TOP := 1 << 8 # Brush style, above the variant and four edge bits.
# Only stairs that allow travel down pierce the floor of their own tile.
const OPEN_SHAPES := ["", "EMPTY", "RAMP_TOP", "ENDLESS_PIT", "STAIR_DOWN", "STAIR_UPDOWN"]
const BUILT_SLAB_SHAPES := ["WALL", "FLOOR", "STAIR_UP", "RAMP"]
# Low byte of the native scene tile. The two ends survive a section cut.
const STEM := 7
const FORK := 8
const BRANCH := 9
const BUILT_SLAB := 15 # Occupied by a separate brush, including in the voxel halo.
const GROUND := 16
const DOWN := 32
const UP := 64
const PARENT := 8 # Byte 3, bits 0-1 hold the CARDINAL index when this bit is set.
# D packet material word, shared with Reader::TreeCell.
const MATERIAL_ID := 0xfff
const TRUNK_BASE := 1 << 12
const TRUNK_UPPER := 1 << 13
const TRUNK_SHAPES := ["WALL", "RAMP", "TRUNK_BRANCH"]
const SURFACE_SHAPES := ["FLOOR", "SHRUB", "SAPLING", "BOULDER", "PEBBLES", "RAMP"]
# DF uses Z for height. The last step descends one level.
const CROWN_STEPS := [Vector3i.RIGHT, Vector3i.UP, Vector3i.LEFT, Vector3i.DOWN, Vector3i.FORWARD]
enum Link { SHOOT, BRACE, STALK }
var brushes
var compaction
var budget
var blocks := {}
var materials := Materials.new()
var material_blocks := {}
var nodes := {}
var root := Node3D.new()
var dirty := {}
var sparse := {}
var completed := {}
var detail_first := true
var urgent := {}
var ranges := {}
var landing: Variant
var counts := {}
var canopy := true
var revision := 0
var layout := 0
var pending := {}
var lower := 0
var upper := 0
var changes := {}
var light_sources := {} # DF block -> world position -> [colour, flame]
var water = preload("res://scripts/water.gd").new()
var unexplored = preload("res://scripts/unexplored.gd").new()
var engravings = preload("res://scripts/engravings.gd").new()
const MAX_SECTIONS := 384
const MAX_RESIDENT := 6144
const MAX_PENDING := 8
var resident_limit := MAX_RESIDENT
var detail_limit := MAX_SECTIONS
var hold_detail := false
var detailed := {}
var requested_level := {}
var blends := {}
var overview := preload("res://scripts/overview.gd").new()
var view = preload("res://scripts/section_view.gd").new()
signal uploaded
signal object_surface_changed(block: Vector3i, withdraw: bool, bounds: AABB)
var surface = preload("res://scripts/voxel_surface.gd").new()
var vegetation = preload("res://scripts/vegetation.gd").new()
var trees := Trees.new()
var building_tiles := {}
var fittings := {}
var landing_pages := {}
var ramp_profiles := {}
var stair_spans := {} # Bottom tile -> highest level using the same switchback


func initialize(library, fixtures) -> bool:
	brushes = library
	unexplored.initialize(brushes)
	vegetation.initialize(brushes.meshes)
	Masonry.initialize(brushes)
	TerrainLights.initialize(brushes.meshes, fixtures)
	if not surface.initialize(brushes):
		return false
	engravings.materials = [brushes.shader, surface.material]
	trees.initialize(brushes, surface, vegetation.material)
	return true


func clear() -> void:
	landing = null
	landing_pages.clear()
	engravings.clear()
	unexplored.clear()
	overview.clear()
	for n in nodes.values():
		n.visible = false
		n.queue_free()
	nodes.clear()
	detailed.clear()
	blends.clear()
	requested_level.clear()
	for key in pending.keys():
		cancel(key)
	ranges.clear()
	completed.clear()
	detail_first = true
	sparse.clear()
	view = preload("res://scripts/section_view.gd").new()
	revision += 1
	dirty.clear()
	urgent.clear()
	blocks.clear()
	observed.clear()
	sky_pages.clear()
	rooms = Rooms.new()
	water.snapshots.clear()
	trees.tokens = PackedStringArray()
	material_blocks.clear()
	materials.clear()
	building_tiles.clear()
	ramp_profiles.clear()
	stair_spans.clear()
	pending.clear()
	changes.clear()
	light_sources.clear()
	counts.clear()


func known(at: Vector3i) -> bool:
	return observed.has(Vector3i(at.x >> 4, at.y >> 4, at.z)) and not unexplored.contains(at.x,at.y,at.z)


func receive_page(data: PackedByteArray, mode: int) -> void:
	var key := Vector3i(data.decode_u16(0),data.decode_u16(2),data.decode_u16(4))
	overview.withdraw(key)
	var xmin := data[6]
	var ymin := data[7]
	var xmax := data[8]
	var ymax := data[9]
	var topology := bool(data[10]&1)
	var visibility := bool(data[10]&2)
	var withdraw := bool(data[10]&4)
	var mask := data[12]
	var hidden := data.slice(13,45)
	var cells := PackedInt32Array()
	var ids := PackedByteArray()
	var occupied := bool(data[11]&2)
	if data[11]:
		cells = data.slice(45,1069).to_int32_array()
	else:
		cells.resize(256)
	if occupied:
		ids = data.slice(1069,1581)
		if data.size()>1581:
			sparse[key] = data.slice(1581)
		else:
			sparse.erase(key)
	else:
		sparse.erase(key)
	var was_known := observed.has(key)
	if mode == 2:
		observed.erase(key)
	else:
		observed[key] = true
	if topology or visibility:
		rooms.invalidate(key)
		var bounds := AABB(Vector3(key.x*16,key.z,key.y*16),Vector3(16,1,16))
		if xmin<=xmax and ymin<=ymax:
			bounds.position += Vector3(xmin,0,ymin)
			bounds.size = Vector3(xmax-xmin+1,1,ymax-ymin+1)
		object_surface_changed.emit(key,withdraw,bounds)
		if nodes.has(key):
			urgent[key] = true
	if (withdraw or topology) and nodes.has(key):
		for q in 4:
			if mask&(1<<q):
				withdraw_range(key,q)
	unexplored.set_mask(key, hidden, self)
	var was_present := blocks.has(key)
	changes[key] = true
	ramp_profiles.clear()
	if was_present:
		water.snapshot(key,blocks[key],cells)
	if engravings.blocks.has(key):
		engravings.dirty = true
	# Retain a known empty page for vertical passages, without reserving a mesh.
	sky_pages.erase(key)
	if not occupied:
		light_sources.erase(key)
		urgent.erase(key)
		if data[11]&1:
			sky_pages[key] = cells
		blocks.erase(key)
		material_blocks.erase(key)
		if was_present:
			layout += 1
			revision += 1
			counts[key.z] = counts.get(key.z, 1) - 1
		if nodes.has(key):
			evict(key)
		cancel(key)
		dirty.erase(key)
	else:
		blocks[key] = cells
		material_blocks[key] = ids
		if not was_present:
			layout += 1
			counts[key.z] = counts.get(key.z, 0) + 1
		# The first occupied patch may describe only one quadrant of a
		# previously empty page. All four need a base on first publication.
		invalidate(key,mask if was_present else 15)
	if not was_known and not occupied and mode == 2:
		return
	if (topology or visibility) and not stair_spans.is_empty():
		invalidate_stairs(key)
	for dz in range(-1, 2):
		for dy in range(-int(ymin < 3), 1 + int(ymax > 12)):
			for dx in range(-int(xmin < 3), 1 + int(xmax > 12)):
				if not dx and not dy and not dz:
					continue
				var adjacent := key + Vector3i(dx, dy, dz)
				if overview.plants.has(adjacent):
					overview.withdraw(adjacent)
				if blocks.has(adjacent) and (nodes.has(adjacent) or pending.has(adjacent)):
					var changed := Rect2i(xmin-2,ymin-2,xmax-xmin+5,ymax-ymin+5)
					var related := 0
					for q in 4:
						if changed.intersects(Rect2i(dx*16+8*(q&1),dy*16+8*(q>>1),8,8)):
							related |= 1<<q
							if withdraw or topology:
								withdraw_range(adjacent,q)
								urgent[adjacent] = true
					if related:
						invalidate(adjacent,related)


func cancel(key: Vector3i) -> void:
	requested_level.erase(key)
	if pending.has(key):
		surface.cancel(pending[key])
		pending.erase(key)
	if completed.has(key) and completed[key][3]:
		completed[key][3].free()
	completed.erase(key)


func invalidate(key: Vector3i, mask := 15) -> void:
	cancel(key)
	revision += 1
	dirty[key] = dirty.get(key,0)|mask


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
			if nodes.has(part) or pending.has(part):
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
			changed[p] = true
		building_tiles.erase(p)
	changed.merge(building_tiles)
	building_tiles = current
	# Fixtures compete for mounts within two steps. Invalidate the exact
	# subpages reached by that footprint, including vertical supports.
	var affected := {}
	for p: Vector3i in changed:
		for z in range(p.z-1,p.z+2):
			var reach := 2 if z==p.z else 1
			for y in range((p.y-reach)>>3,((p.y+reach)>>3)+1):
				for x in range((p.x-reach)>>3,((p.x+reach)>>3)+1):
					var key := Vector3i(x>>1,y>>1,z)
					if blocks.has(key) and (nodes.has(key) or pending.has(key)):
						var q := (x&1)+2*(y&1)
						affected[key] = affected.get(key,0)|(1<<q)
	for key in affected:
		invalidate(key,affected[key])


func fitted_changed(page: Vector3i) -> void:
	# Rebuild only the dressings of nearby surfaces. Their supports and
	# density meshes remain valid when a cabinet changes position.
	for j in 9:
		var x := page.x+j%3-1
		var y := page.y+j/3-1
		var key := Vector3i(x>>1,y>>1,page.z)
		var q := (x&1)+2*(y&1)
		var group: Node3D = ranges.get(key,{}).get(q)
		if not group or not group.has_node("Detail") or group.get_meta(&"craft").is_empty():
			continue
		var overlay := group.get_node("Detail") as Node3D
		var scatter := overlay.get_node_or_null("Dressing")
		if scatter:
			overlay.remove_child(scatter)
			scatter.queue_free()
		overlay.set_meta(&"ray_batches",[])
		add_scatter(key,q,overlay)
		group.set_meta(&"joint_revision",int(group.get_meta(&"joint_revision",0))+1)


func get_cell(x: int, y: int, z: int) -> int:
	var key := Vector3i(x >> 4, y >> 4, z)
	if not blocks.has(key):
		return sky_pages[key][(y & 15) * 16 + (x & 15)] if sky_pages.has(key) else 0
	return blocks[key][(y & 15) * 16 + (x & 15)]


func material_word(x: int, y: int, z: int) -> int:
	var key := Vector3i(x >> 4, y >> 4, z)
	if not material_blocks.has(key):
		return 0
	var ids: PackedByteArray = material_blocks[key]
	return ids.decode_u16(2 * ((y & 15) * 16 + (x & 15)))


func material_at(x: int, y: int, z: int) -> Dictionary:
	return materials.entries.get(material_word(x, y, z) & MATERIAL_ID, {})


func fade(group: Node3D, weight: float) -> void:
	for child in group.get_children():
		if child is MeshInstance3D:
			child.set_instance_shader_parameter(&"lod_coverage",weight)


func finish_transition(group: Node3D) -> void:
	if not blends.has(group):
		return
	var old: Node3D = blends[group][0]
	old.visible = false
	old.queue_free()
	blends.erase(group)


func transition(part: Node3D, overlay: Node3D, levels: int) -> void:
	var old := part.get_node_or_null("Detail") as Node3D
	finish_transition(part)
	if old:
		old.name = "Previous_"+str(old.get_instance_id())
		var dressing := old.get_node_or_null("Dressing") as Node3D
		if dressing:
			old.remove_child(dressing)
			dressing.free()
		blends[part] = [old,overlay,0]
		fade(old,-.125)
		fade(overlay,.125)
	part.add_child(overlay)
	part.set_meta(&"refinement",levels)
	part.set_meta(&"joint_revision",int(part.get_meta(&"joint_revision",0))+1)
	part.get_node("Proxy").visible = false


func plan(camera: Camera3D, focus: Vector3) -> void:
	for part in blends.keys():
		if not is_instance_valid(part) or part.is_queued_for_deletion():
			blends.erase(part)
			continue
		var change: Array = blends[part]
		change[2] += 1
		var amount := float(change[2]+1)/8.
		fade(change[1],amount)
		if amount>=1.:
			finish_transition(part)
		else:
			fade(change[0],-amount)
	view.refresh(self,camera,focus,lower,upper)
	for key in urgent:
		if view.wanted.has(key) and dirty.has(key):
			view.coverage.append(key)
	urgent.clear()


func set_pressure(high: bool, critical: bool) -> void:
	hold_detail = critical
	resident_limit = MAX_RESIDENT*3/4 if high else MAX_RESIDENT
	detail_limit = MAX_SECTIONS*3/4 if high else MAX_SECTIONS
	if critical:
		resident_limit = MAX_RESIDENT/2
		detail_limit = MAX_SECTIONS/4
		for key in pending.keys():
			cancel(key)
	layout += 1


func withdraw_range(key: Vector3i, q: int) -> void:
	if not ranges.has(key) or not ranges[key].has(q):
		return
	var node: Node3D = ranges[key][q]
	# Lamps have the same lifetime as their published quadrant. A patch
	# can leave the other three quadrants untouched for many frames.
	if light_sources.has(key):
		var sources: Dictionary = light_sources[key]
		for p: Vector3 in node.get_meta(&"sources"):
			sources.erase(p)
		if sources.is_empty():
			light_sources.erase(key)
	finish_transition(node)
	node.visible = false
	node.queue_free()
	ranges[key].erase(q)
	if detailed.has(key):
		detailed[key] = -1


func replace_range(key: Vector3i, q: int) -> void:
	var next := distant_section(key,q)
	if not nodes.has(key):
		var parent := Node3D.new()
		parent.visible = key.z>=lower and key.z<=upper
		root.add_child(parent)
		nodes[key] = parent
		ranges[key] = {}
	withdraw_range(key,q)
	next.visible = rooms.portals.terrain_range(key,q)
	nodes[key].add_child(next)
	ranges[key][q] = next
	overview.replace(key,q)
	dirty[key] = int(dirty.get(key,15))&~(1<<q)
	if not dirty[key]:
		dirty.erase(key)
	var emitters: Dictionary = next.get_meta(&"sources")
	if not emitters.is_empty():
		light_sources.get_or_add(key,{}).merge(emitters)


func publish_pages(deadline: int, capacity: int) -> int:
	if capacity<=0 or not surface.ready:
		return 0
	for target in landing_pages:
		if blocks.has(target) and (not nodes.has(target) or dirty.has(target)) and target not in view.coverage:
			view.coverage.append(target)
	# One base range can cost the entire time slice. Alternate on actual
	# terrain turns, independently of the outer object/terrain rotation.
	var first := detail_first and not pending.is_empty()
	if not pending.is_empty() and not view.coverage.is_empty():
		detail_first = not detail_first
	var submitted := 0
	if first:
		submitted = publish_detail(deadline,capacity)
	if submitted<capacity and (not submitted or Time.get_ticks_usec()<deadline):
		submitted += publish_coverage(deadline,mini(capacity-submitted,maxi(1,capacity*3/5)))
	if not first and submitted<capacity and (not submitted or Time.get_ticks_usec()<deadline):
		submitted += publish_detail(deadline,capacity-submitted)
	dispatch_detail(deadline)
	return submitted


func publish_coverage(deadline: int, capacity: int) -> int:
	var submitted := 0
	while submitted<capacity and not view.coverage.is_empty():
		var key: Vector3i = view.coverage.back()
		if not blocks.has(key) or (nodes.has(key) and not dirty.has(key)):
			view.coverage.pop_back()
			continue
		var mask: int = dirty.get(key,15)
		# Topology and visibility withdrawals already removed unsafe ranges.
		# Keep any other fine surface until its replacement is ready.
		if view.fine.has(key) and not hold_detail and ranges.has(key):
			for q in ranges[key]:
				if ranges[key][q].has_node("Detail"):
					mask &= ~(1<<q)
		if not mask:
			view.coverage.pop_back()
			continue
		for q in 4:
			if mask&(1<<q):
				var warm: bool = view.preheat.has(key) and not landing_pages.has(key)
				if not budget.reserve(16384,16384,int(warm),not warm):
					return submitted
				replace_range(key,q)
				uploaded.emit()
				submitted += 1
				break
		if not dirty.has(key):
			view.coverage.pop_back()
		if Time.get_ticks_usec()>=deadline:
			break
	return submitted


func dispatch_detail(deadline: int) -> void:
	# The worker reads committed map data, not the temporary draw nodes.
	# A missing base must never block generation of this or the next page.
	while not hold_detail and not view.detail.is_empty():
		var key: Vector3i = view.detail.pop_back()
		if pending.has(key) or not view.fine.has(key) or not blocks.has(key):
			continue
		# A jump to a new floor can leave every slot occupied by distant
		# work. Reclaim only work that hasn't started uploading.
		if pending.size()>=MAX_PENDING and view.nearby.has(key):
			for other in pending.keys():
				if not view.nearby.has(other) and not completed.has(other):
					cancel(other)
					break
		if pending.size()>=MAX_PENDING:
			view.detail.append(key)
			break
		var mask: int = dirty.get(key,0)
		var levels: int = view.fine[key]
		var parts: Dictionary = ranges.get(key,{})
		for q in 4:
			if not parts.has(q) or not parts[q].has_node("Detail") or parts[q].get_meta(&"refinement",-1)!=levels:
				mask |= 1<<q
		if mask:
			var organic := vegetation_cells(key)
			var ticket: int = surface.dispatch(key,lower,upper,mask,levels,organic,engravings.relief.get(key,PackedByteArray()))
			if ticket:
				requested_level[key] = levels
				pending[key] = ticket
		else:
			detailed[key] = levels
		if Time.get_ticks_usec()>=deadline:
			break


func publish_detail(deadline: int, capacity: int) -> int:
	var submitted := 0
	while not pending.is_empty() and submitted<capacity and (not submitted or Time.get_ticks_usec()<deadline):
		if completed.size()<pending.size():
			var packet: PackedByteArray = surface.collect()
			if packet.size()>=20:
				var owner := Vector3i(packet.decode_s32(4),packet.decode_s32(8),packet.decode_s32(12))
				if pending.get(owner)==packet.decode_s32(0):
					if not packet.decode_u32(16):
						cancel(owner)
					else:
						completed[owner] = [packet,20,packet.decode_u32(16),null,0]
		if completed.is_empty():
			break
		var key: Vector3i = completed.keys()[0]
		for candidate: Vector3i in completed:
			if view.nearby.get(candidate,INF)<view.nearby.get(key,INF):
				key = candidate
		var job: Array = completed[key]
		if hold_detail or not view.fine.has(key) or not blocks.has(key):
			cancel(key)
			continue
		for q in 4:
			if job[2]&(1<<q):
				var packet: PackedByteArray = job[0]
				if not job[3]:
					job[3] = Node3D.new()
					job[3].name = "Detail"
					job[3].position = Vector3(key.x*16,key.z,key.y*16)
					job[4] = packet.decode_u32(job[1])
					job[1] += 4
				var overlay: Node3D = job[3]
				if job[4]:
					var bytes := packet.decode_u32(job[1])*48+packet.decode_u32(job[1]+4)*4
					var category := 0 if view.nearby.has(key) else (1 if view.preheat.has(key) else 2)
					if not budget.reserve(bytes,bytes,category):
						return submitted
					job[1] = surface.upload(job[0],job[1],overlay)
					job[4] -= 1
					if job[4]:
						submitted += 1
						break
				if dirty.get(key,0)&(1<<q) or not ranges.get(key,{}).has(q):
					if not budget.reserve(16384,16384,0,not view.preheat.has(key)):
						return submitted
					replace_range(key,q)
				job[3] = null
				add_scatter(key,q,overlay)
				var part: Node3D = ranges[key][q]
				transition(part,overlay,requested_level[key])
				detailed[key] = -1 # Mixed refinement until the last quadrant lands.
				job[2] &= ~(1<<q)
				submitted += 1
				uploaded.emit()
				break
		if not job[2]:
			detailed[key] = requested_level[key]
			requested_level.erase(key)
			if detailed[key]!=view.fine[key]:
				view.detail.append(key)
			completed.erase(key)
			pending.erase(key)
	return submitted


func demote(key: Vector3i) -> void:
	for part: Node3D in ranges[key].values():
		finish_transition(part)
		var overlay := part.get_node_or_null("Detail")
		if overlay:
			part.get_node("Proxy").visible = true
			part.remove_child(overlay)
			overlay.queue_free()
	detailed.erase(key)


func evict(key: Vector3i) -> void:
	cancel(key)
	nodes[key].visible = false
	nodes[key].queue_free()
	nodes.erase(key)
	ranges.erase(key)
	detailed.erase(key)
	light_sources.erase(key)
	dirty[key] = 15


func distant_section(key: Vector3i, quadrant: int) -> Node3D:
	var batch := Batch.new(brushes)
	var proxy := Batch.new(brushes)
	var wood := {}
	var cells: PackedInt32Array = blocks[key]
	var lamps := TerrainLights.new()
	var wet := false
	var sites: Array[Vector3i] = []
	for local in 64:
		var i := (quadrant&1)*8+(quadrant>>1)*128+(local&7)+(local>>3)*16
		var code := cells[i]
		if not (code & 0xfffff):
			continue
		var x := key.x * 16 + (i & 15)
		var y := key.y * 16 + (i >> 4)
		var p := Vector3(x + .5, key.z, y + .5)
		var entry := tile(batch, x, y, key.z, code, true, false, wood)
		if code & (7 << 16):
			wet = true
		collect_light(lamps, batch, Vector3i(x, y, key.z), entry, code)
		var form := entry & 15
		if not form:
			continue
		if form in [1,2] and not (entry&48):
			var at := Vector3i(x,y,key.z)
			if absi(hash(at))%4==0 and brushes.tiles[code&65535][1] in ["STONE","MINERAL","FEATURE","SOIL","LAVA_STONE"]:
				sites.append(at)
		var mat := (entry >> 8) & 31
		var side := (entry >> 16) & 31
		proxy.finish_id = finish_from_entry(entry)
		var tint := 0 if proxy.finish_id else (entry >> 24) & 15
		if form == Stone.BOULDER or form == Stone.PEBBLES:
			Stone.proxy(proxy, p, entry, mat, side, tint)
		elif form >= STEM:
			place_wood(proxy,Vector3i(x,y,key.z),entry,wood)
			continue
		elif form == 2:
			# The upper slab owns the surface and its exposed rim. Extending
			# the wall through it puts two different materials at the same depth.
			var covered := key.z < upper and has_floor_slab(x, y, key.z + 1)
			var height := 1.0 if covered else 1.0 + SLAB_DEPTH
			proxy.put("post", p + Vector3.DOWN * SLAB_DEPTH, Vector3(1, height, 1), mat, side, 1, tint | WALL_FACE)
			continue
		elif form >= 3:
			var ramp := Ramps.mesh_key(brushes, Ramps.EDGE[form - 3], SLAB_DEPTH)
			proxy.put(ramp, p, Vector3.ONE, mat, side, 1, tint)
			continue
		proxy.put("post", p + Vector3.DOWN * SLAB_DEPTH, Vector3(1, SLAB_DEPTH, 1), mat, side, 1, tint | FLOOR_TOP)
	var section := Node3D.new()
	var simplified := Node3D.new()
	section.set_meta(&"craft",batch.craft_jobs)
	section.set_meta(&"sites",sites)
	batch.make(section)
	proxy.make(simplified)
	section.set_meta(&"ray_proxy",simplified.get_meta(&"ray_batches"))
	Rooms.occluder(self,key,section,quadrant)
	lamps.add_stains(section)
	simplified.name = "Proxy"
	section.add_child(simplified)
	if wet:
		water.add_to(section,key,self,quadrant)
	section.set_meta(&"sources",lamps.sources)
	return section


func collect_light(lamps: TerrainLights, batch, at: Vector3i, entry: int, code: int) -> void:
	if is_fire(entry, code):
		var p := Vector3(at.x + .5, at.z + maxf(.3, (code >> 16 & 7) * .13 + .04), at.y + .5)
		lamps.sources[p] = [TerrainLights.FIRE,true]
	elif ambience and (entry & 15) <= 1:
		# A natural floor has form 1, construction is batched separately as 0.
		lamps.place(self, batch, at)


# Density, material decoding and the 18×18×3 halo belong to the native
# worker. Only sparse authored tree joints need the species catalog.
func vegetation_cells(key: Vector3i) -> PackedInt32Array:
	var result := PackedInt32Array()
	var wood := {}
	for dz in range(-1,2):
		if key.z+dz<lower or key.z+dz>upper:
			continue
		for dy in range(-1,2):
			for dx in range(-1,2):
				var block := key+Vector3i(dx,dy,dz)
				if not sparse.has(block):
					continue
				for i in sparse[block]:
					var col: int = dx*16+(i&15)+1
					var row: int = dy*16+(i>>4)+1
					if col<0 or col>17 or row<0 or row>17:
						continue
					var code: int = blocks[block][i]
					if tile_info(block.x*16+(i&15),block.y*16+(i>>4),block.z)[1] not in ["TREE","ROOT","MUSHROOM"]:
						continue
					var x := key.x*16+col-1
					var y := key.y*16+row-1
					var entry := tile(null,x,y,block.z,code,false,true,wood)
					if (entry&31)==(STEM|GROUND) and (row==0 or row==17 or col==0 or col==17):
						entry |= base_edges(x,y,block.z)<<24
					result.append((dz+1)*324+row*18+col)
					result.append(entry)
	return result


func add_scatter(key: Vector3i, quadrant: int, overlay: Node3D) -> void:
	var batch := Batch.new(brushes)
	var wood := {}
	var records: Array = ranges[key][quadrant].get_meta(&"craft")
	for slot in records:
		batch.finish_id = slot[5]
		Masonry.place(self,batch,slot[0],slot[1],slot[2],slot[3],slot[4])
	batch.finish_id = 0
	for site: Vector3i in ranges[key][quadrant].get_meta(&"sites"):
		vegetation.rock_site(self,batch,site)
	for i in sparse.get(key,[]):
		if ((i>>3)&1)+((i>>6)&2)!=quadrant:
			continue
		tile(batch,key.x*16+(i&15),key.y*16+(i>>4),key.z,blocks[key][i],false,true,wood)
	if not batch.buffers.is_empty():
		var scatter := Node3D.new()
		if compaction:
			var origin := Vector3(key.x*16+(quadrant&1)*8,key.z,key.y*16+(quadrant>>1)*8)
			var box := AABB(origin,Vector3(8,1,8)).grow(.62)
			for kind in compaction.FINE:
				if batch.buffers.has(kind):
					compaction.attach(scatter,batch,kind,box)
		batch.make(scatter)
		overlay.set_meta(&"ray_batches",scatter.get_meta(&"ray_batches"))
		scatter.name = "Dressing"
		scatter.position = -overlay.position
		overlay.add_child(scatter)


func update_visibility(low: int, high: int) -> void:
	unexplored.update_visibility(low, high, unexplored.immersive)
	for key: Vector3i in overview.plants.keys():
		if (low!=lower and key.z in [lower,low]) or (high!=upper and key.z in [upper,high]):
			overview.withdraw(key)
	for p in overview.groups:
		overview.groups[p].visible = p.z>=low and p.z<=high
	for key: Vector3i in nodes:
		nodes[key].visible = key.z >= low and key.z <= high
		if (low!=lower and key.z in [lower,low]) or (high!=upper and key.z in [upper,high]):
			invalidate(key)
	# Jobs can precede the first base range. Their halo must use the new cut too.
	for key: Vector3i in pending.keys():
		if (low!=lower and key.z in [lower,low]) or (high!=upper and key.z in [upper,high]):
			cancel(key)
	lower = low
	upper = high


func toggle_trees() -> void:
	canopy = not canopy
	overview.refresh_plants()
	for key in pending.keys():
		cancel(key)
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
		if get_cell(x + dir.x, y + dir.y, z + 1)&65535:
			value += 1
		if value > score:
			score = value
			best = i
	return best


func ramp_profile(x: int, y: int, z: int) -> int:
	var at := Vector3i(x, y, z)
	if not ramp_profiles.has(at):
		ramp_profiles[at] = Ramps.profile(self, x, y, z)
	return ramp_profiles[at]


# Keep both the supporting wall and the landing flush with the ramp.
# A diagonal tip touches the ends of two bevels at the same vertex.
func ramp_contacts(x: int, y: int, z: int, exposed := 15) -> int:
	var mask := 0
	for i in 4:
		var side: Vector2i = CARDINAL[i]
		if exposed & (1 << i) and Ramps.built(tile_info(x + side.x, y + side.y, z)):
			if ramp_profile(x + side.x, y + side.y, z) & Ramps.EDGE[i ^ 2]:
				mask |= 1 << i
		var next := (i + 1) % 4
		var pair := (1 << i) | (1 << next)
		if not (exposed & pair):
			continue
		var d: Vector2i = side + CARDINAL[next]
		if Ramps.built(tile_info(x + d.x, y + d.y, z)) and ramp_profile(x + d.x, y + d.y, z) & (1 << (next ^ 2)):
			mask |= pair
	return mask


func wall_edges(x: int, y: int, z: int) -> int:
	var mask := 0
	for i in 4:
		var d: Vector2i = CARDINAL[i]
		var idx := get_cell(x + d.x, y + d.y, z) & 65535
		if not idx or idx >= brushes.tiles.size():
			continue
		if brushes.tiles[idx][0] == "WALL":
			mask |= 1 << i
	return mask


func tile_info(x: int, y: int, z: int) -> Array:
	var id := get_cell(x, y, z) & 65535
	return brushes.tiles[id] if id and id < brushes.tiles.size() else ["", ""]


func has_floor_slab(x: int, y: int, z: int) -> bool:
	var info := tile_info(x, y, z)
	if info[1] in ["TREE", "ROOT"]:
		return is_trunk(info) and (tree_form(x, y, z, info[0]) & GROUND) != 0
	if info[1] == "MUSHROOM":
		return canopy and info[0] == "FLOOR"
	return info[0] not in OPEN_SHAPES and info[0] != "FORTIFICATION"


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
			if z < upper and tile_info(x+d.x,y+d.y,z+1)[0] in ["WALL","FLOOR","STAIR_UP","RAMP"]:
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
			if z > lower:
				var below := tile_info(x+d.x, y+d.y, z-1)
				if below[0] == "WALL":
					continue
		mask |= 1 << i
	if mask and not wall and z > lower:
		mask &= ~ramp_contacts(x, y, z - 1, mask)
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
		elif wall:
			# The upright bevel spans the full brush. At a step only one
			# side has a slab, so cutting below grade exposes its end seam.
			var a: Vector2i = CARDINAL[i]
			var b: Vector2i = CARDINAL[(i+1)%4]
			if has_floor_slab(x+a.x,y+a.y,z) != has_floor_slab(x+b.x,y+b.y,z):
				corners &= ~(16 << i)
	return corners


func wall_height(z: int, above: Array, meets_ramp: bool) -> float:
	# A visible wall or slab above starts at z + 1 - SLAB_DEPTH. Meet it
	# exactly so the two brushes never draw the same strip of masonry.
	if z < upper and above[1] == "CONSTRUCTION" and above[0] in BUILT_SLAB_SHAPES:
		return 1.0
	if meets_ramp and (z == upper or above[0] in OPEN_SHAPES):
		return 1.0 + SLAB_DEPTH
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
func place_wood(proxy, at: Vector3i, entry: int, wood: Dictionary) -> void:
	var form := entry & 15
	var slot := (entry >> 8) & 127
	var p := Vector3(at.x+.5,at.z,at.y+.5)
	proxy.finish_id = 0
	if form >= Trees.CAP_WALL:
		if form == Trees.CAP_WALL and not (entry & (255 << 24)):
			proxy.put("far_cap",p+Vector3.UP*.48,Vector3(1,1.04,1),M.BARK,-1,1,slot)
		elif form == Trees.CAP_FLOOR:
			if entry & DOWN and not (entry & (255 << 24)) and at.z > lower:
				return
			proxy.put("post",p+Vector3.DOWN*SLAB_DEPTH,Vector3(1,SLAB_DEPTH,1),M.BARK,-1,1,slot)
		elif form == Trees.CAP_RAMP:
			var walls := (entry >> 28) & 15
			var turn := 0
			while turn < 3 and not (walls & (1 << turn)):
				turn += 1
			proxy.put(Ramps.mesh_key(brushes,3,SLAB_DEPTH),p,Vector3.ONE,M.BARK,-1,1,slot,turn)
		else:
			proxy.put("post",p,Vector3.ONE,M.BARK,-1,1,slot)
		return
	var width := (.43 if form == STEM else (.26 if form == FORK else .1)) * ((entry >> 16) & 127) * .01
	if entry & GROUND:
		# Extend each half of a shared trunk all the way to its neighbours.
		var sides := base_edges(at.x,at.y,at.z)
		var extent := Vector3(width,1,width)
		var center := p
		for side_index in 4:
			if sides & (1 << side_index):
				var d: Vector2i = CARDINAL[side_index]
				var extra := Vector3(d.x,0,d.y)*((1.-width)*.5)
				extent += extra.abs()
				center += extra*.5
		if sides:
			proxy.put("post",center,extent,M.BARK,-1,1,slot)
		else:
			proxy.put("far_stem",p+Vector3.UP*.5,extent,M.BARK,-1,1,slot)
		proxy.put("post",p+Vector3.DOWN*SLAB_DEPTH,Vector3(1,SLAB_DEPTH,1),M.GRASS,M.DIRT,1,FLOOR_TOP)
		return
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
	if overlay and material == "CONSTRUCTION" and shape in BUILT_SLAB_SHAPES:
		return BUILT_SLAB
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
		if overlay:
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
			var orientation := (x*73856093 ^ y*19349663 ^ z*83492791)&3
			form = (Stone.BOULDER if shape == "BOULDER" else Stone.PEBBLES) | (orientation << 4)
		entry = form | (mat << 8) | (side << 16)
		# These are process and moisture flags, independent of the stone species.
		if shape in ["WALL","FLOOR","RAMP"]:
			var properties := material_word(x,y,z)
			if special == "SMOOTH":
				entry |= 32
			elif properties & TerrainLights.EXCAVATED:
				entry |= 16
			if code & (7 << 16) and not code & (1 << 19):
				entry |= 64
			if shape == "WALL":
				for d: Vector2i in CARDINAL:
					var adjacent := get_cell(x+d.x,y+d.y,z)
					if adjacent & (7<<16) and not adjacent & (1<<19):
						entry |= 64
					if special != "SMOOTH" and material_word(x+d.x,y+d.y,z) & TerrainLights.EXCAVATED:
						entry |= 16
		if finish:
			# native/voxel.cpp moves the high four bits around stone_detail.
			entry |= HAS_FINISH | (((finish >> 8) & 3) << 13) | (((finish >> 10) & 3) << 21) | ((finish & 255) << 24)
		else:
			entry |= (tint | (((code >> 22) & 15) << 4)) << 24
	if not batch:
		return entry
	var woody := shape in ["SAPLING", "SHRUB"]
	var grass := shape in ["FLOOR","RAMP"] and material.begins_with("GRASS_") and mat != M.MOSS
	if (woody or grass) and not building_tiles.has(Vector3i(x, y, z)):
		if woody and not overlay and not (shape == "SAPLING" and trees.sapling(batch, p, code, seed_n, dead)):
			vegetation.woody(batch, p, seed_n, shape == "SAPLING", dead)
		if not distant and not (code & (7 << 16)) and not (get_cell(x, y, z + 1) & 65535):
			var slope := Vector2i.ZERO
			if shape == "RAMP":
				slope = CARDINAL[climb(x,y,z)]
			vegetation.ground(batch,p,seed_n,"GRASS_DRY" if woody and dead else material,slope,wall_edges(x,y,z))
	if overlay:
		return entry
	if building_tiles.get(Vector3i(x,y,z)) == "building_door":
		Masonry.head(self,batch,Vector3i(x,y,z))
	batch.finish_id = finish
	if artificial and materials.calibrated:
		shade = 1.0
	var stairs := shape.begins_with("STAIR")
	if artificial and (stairs or shape == "FLOOR") and not (code & (1 << 20)):
		tint |= wall_edges(x, y, z) << 4
	if stairs:
		var flight := Stairs.new(mat, side, shade, tint)
		flight.draw(self, batch, p, Vector3i(x, y, z), shape, artificial)
	# Quarry cuts follow the continuous rock. Only constructed faces have
	# a flat attachment plane for separate masonry and timberwork.
	if shape == "WALL":
		if artificial:
			# The solid brush already fills both corners, including the jambs.
			var contacts := ramp_contacts(x, y, z)
			var above := tile_info(x, y, z + 1)
			var covered: bool = above[0] not in OPEN_SHAPES
			var bounds := Vector3(1, wall_height(z, above, contacts != 0), 1)
			var cut := covered and z == upper
			if craft and (raw.get("family",Family.STONE) in STONEWORK or raw.get("family")==Family.WOOD):
				batch.craft_jobs.append([Vector3i(x,y,z),true,mat,side,bounds.y-SLAB_DEPTH,finish])
			var mask := 0 if covered else (exposed_edges(x, y, z, true) & ~contacts)
			mask |= upright_corners(x, y, z, 15 ^ (wall_edges(x, y, z) | contacts), true)
			batch.put("wall", p + Vector3.DOWN * SLAB_DEPTH, bounds, mat, side,
				shade * (1.0 if materials.calibrated else 1.14), tint | WALL_FACE | (SECTION_CAP if cut else 0), 0, mask)
	elif shape == "FORTIFICATION":
		batch.put("window", p, Vector3(1, 1, .72), mat if finish else M.CASTLE, side if finish else M.MASONRY, shade)
	elif shape == "RAMP":
		if artificial:
			var ramp := Ramps.mesh_key(brushes, ramp_profile(x, y, z), SLAB_DEPTH)
			batch.put(ramp, p, Vector3.ONE, mat, side, shade, tint)
	elif shape not in OPEN_SHAPES:
		if artificial:
			if craft and shape == "FLOOR" and (raw.get("family",Family.STONE) in STONEWORK or raw.get("family")==Family.WOOD):
				batch.craft_jobs.append([Vector3i(x,y,z),false,mat,side,0.,finish])
			var mask := exposed_edges(x,y,z,false)
			batch.put("floor", p + Vector3.DOWN * SLAB_DEPTH, Vector3(1, SLAB_DEPTH, 1), mat, side,
				shade, tint | FLOOR_TOP, 0, mask | upright_corners(x,y,z,mask,false))
		if special == "TRACK":
			batch.finish_id = 0
			for s in [-.24, .24]:
				batch.put("beam", p + Vector3(s, 0, 0), Vector3(.07, .045, 1), M.IRON)
	batch.finish_id = 0
	return entry
