extends RefCounted

const Fixtures = preload("res://scripts/fixture_catalog.gd")

const Masonry = preload("res://scripts/buildings/masonry.gd")
const Rooms = preload("res://scripts/rooms.gd")
var rooms := Rooms.new()
var venues := preload("res://scripts/venues.gd").new()
var ray_revision := 0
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
const Surface = preload("res://scripts/voxel_surface.gd")
const Materials = preload("res://scripts/materials.gd")
const Family = Materials.Family
const STONEWORK := [Family.STONE,Family.GLASSY_ROCK,Family.MARBLE,Family.GRANITE,Family.BEDDED,Family.CLAY,Family.ORE]
const Brushes = preload("res://scripts/brushes.gd")
const M = Brushes.Mat
const CARDINAL = [Vector2i(0, 1), Vector2i(1, 0), Vector2i(0, -1), Vector2i(-1, 0)]
const SLAB_DEPTH := .24
const ASSEMBLE := 1 << 7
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
var wood_cells := {}
var occupied_cells := {}
# Pending maps each live page to its target refinement. Each page belongs
# to just one of the three queues, through the last split upload.
var pending := {}
var generating := {}
var preparing := {}
var completed := {}
var retiring := {}
var buffered_bytes := 0
var ranges := {}
var waiting_for_floor := {}
var landing: Variant
var counts := {}
var canopy := true
var revision := 0
var layout := 0
var lower := 0
var upper := 0
var changes := {}
enum Effect { REVEAL=1, OCCUPANCY=2, SURFACE=4, MATERIAL=8, INSTANCE=16, JOINT=32, LAMP=64, MEDIUM=128, WATER=256 }
var effects := {}
var ripples := {}
var light_sources := {} # DF block -> world position -> [colour, flame, host and mount]
var source_revision := 0
var water = preload("res://scripts/water.gd").new()
var unexplored = preload("res://scripts/unexplored.gd").new()
var engravings = preload("res://scripts/engravings.gd").new()
# The remainder of the 1536 MiB geometry pool serves props and actors.
const TERRAIN_BYTES := 1152*1024*1024
const REFINEMENT_BYTES := 384*1024*1024
const BUFFER_PAGES := 16
const BUFFER_BYTES := 32*1024*1024
var resident_limit := TERRAIN_BYTES
var detail_limit := REFINEMENT_BYTES
var detailed := {}
var ground = preload("res://scripts/ground_atlas.gd").new()
var cover = preload("res://scripts/terrain_cover.gd").new()
var view = preload("res://scripts/section_view.gd").new()
signal uploaded
signal coverage_changed(block: Vector3i)
signal object_surface_changed(block: Vector3i, withdraw: bool, bounds: AABB)
var surface := Surface.new()
var vegetation = preload("res://scripts/vegetation.gd").new()
var trees := Trees.new()
var building_tiles := {}
var fittings := {}
var landing_pages := {}
var ramp_profiles := {}
var stair_spans := {} # Bottom tile -> highest level using the same switchback


func initialize(library) -> bool:
	brushes = library
	unexplored.initialize(brushes,root)
	vegetation.initialize(brushes.meshes)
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
	for n in nodes.values():
		n.visible = false
		n.queue_free()
	nodes.clear()
	detailed.clear()
	ground.clear(surface.material)
	cover.clear()
	for key in pending.keys():
		cancel(key)
	ranges.clear()
	waiting_for_floor.clear()
	wood_cells.clear()
	occupied_cells.clear()
	view = preload("res://scripts/section_view.gd").new()
	venues = preload("res://scripts/venues.gd").new()
	revision += 1
	dirty.clear()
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
	changes.clear()
	effects.clear()
	ripples.clear()
	light_sources.clear()
	source_revision += 1
	counts.clear()


func known(at: Vector3i) -> bool:
	return observed.has(Vector3i(at.x >> 4, at.y >> 4, at.z)) and not unexplored.contains(at.x,at.y,at.z)


func published(page: Vector3i) -> bool:
	var key := Vector3i(page.x>>1,page.y>>1,page.z)
	# Bridges and flying units can occupy known air, which has no mesh.
	if not blocks.has(key):
		return observed.has(key)
	return not waiting_for_floor.has(key) and ranges.has(key) and ranges[key].has((page.x&1)+2*(page.y&1))


func affect(page: Vector3i, mask: int) -> void:
	effects[page] = int(effects.get(page,0))|mask


func queue_water(page: Vector3i) -> void:
	ripples[page] = true
	var key := Vector3i(page.x>>1,page.y>>1,page.z)
	if not completed.has(key):
		return
	var pending_page: Surface.Page = completed[key]
	var q := (page.x&1)+2*(page.y&1)
	if pending_page.staged.has(q) and pending_page.staged[q][0]:
		pending_page.rewet[q] = true
	elif not pending_page.shell.is_empty() and (pending_page.mask&((2<<q)-1))==(1<<q):
		pending_page.shell[4] = water.prepare(key,self,q)


func refresh_water(key: Vector3i, q: int, part: Node3D) -> bool:
	var liquids := water.prepare(key,self,q)
	var bytes := water.payload(liquids)
	if not budget.reserve(bytes,bytes,0):
		return false
	for child in part.get_children():
		if child.has_meta(&"liquid"):
			part.remove_child(child)
			child.queue_free()
	if part.has_meta(&"water_geometry"):
		part.remove_meta(&"water_geometry")
	water.install(part,liquids)
	part.set_meta(&"joint_revision",int(part.get_meta(&"joint_revision",0))+1)
	return true


func publish_water(deadline: int) -> void:
	while not ripples.is_empty() and Time.get_ticks_usec()<deadline:
		var page: Vector3i = ripples.keys().front()
		var key := Vector3i(page.x>>1,page.y>>1,page.z)
		var q := (page.x&1)+2*(page.y&1)
		var part: Node3D = ranges.get(key,{}).get(q)
		if part and blocks.has(key):
			if not refresh_water(key,q,part):
				return
			ray_revision += 1
		ripples.erase(page)


func receive_page(delta: Dictionary, mode: int) -> void:
	var key: Vector3i = delta.key
	var data: PackedByteArray = delta.header
	var xmin := data[6]
	var ymin := data[7]
	var xmax := data[8]
	var ymax := data[9]
	var topology := bool(data[10]&1)
	var visibility := bool(data[10]&2)
	var withdraw := bool(data[10]&4)
	var retract := data[10]>>4
	var mask := data[12]
	var hidden := data.slice(13,45)
	var combined := 0
	for q in 4:
		var effect := data.decode_u16(45+2*q)
		if effect:
			var page := Vector3i(key.x*2+(q&1),key.y*2+(q>>1),key.z)
			affect(page,effect)
			combined |= effect
	var cells: PackedInt32Array = delta.cells
	var ids: PackedByteArray = delta.ids
	var occupied := bool(data[11]&2)
	if light_sources.get(key,{})!=delta.lights:
		if delta.lights.is_empty():
			light_sources.erase(key)
		else:
			light_sources[key] = delta.lights
		source_revision += 1
	if delta.wood.is_empty():
		wood_cells.erase(key)
	else:
		wood_cells[key] = delta.wood
	var was_known := observed.has(key)
	if mode == 2:
		observed.erase(key)
	else:
		observed[key] = true
	if topology or visibility:
		rooms.invalidate(key)
		venues.invalidate(key)
	if combined&(Effect.OCCUPANCY|Effect.REVEAL|Effect.MATERIAL|Effect.SURFACE|Effect.WATER):
		var bounds := AABB(Vector3(key.x*16,key.z,key.y*16),Vector3(16,1,16))
		if xmin<=xmax and ymin<=ymax:
			bounds.position += Vector3(xmin,0,ymin)
			bounds.size = Vector3(xmax-xmin+1,1,ymax-ymin+1)
		object_surface_changed.emit(key,withdraw,bounds)
	if retract and nodes.has(key):
		for q in 4:
			if retract&(1<<q):
				withdraw_range(key,q)
		ray_revision += 1
		coverage_changed.emit(key)
	if visibility or not was_known:
		unexplored.set_mask(key, hidden, self)
	var was_present := blocks.has(key)
	changes[key] = true
	if was_present and combined&Effect.WATER:
		water.snapshot(key,blocks[key],cells)
	if was_present and occupied and mode==0 and (combined&~(Effect.WATER|Effect.MEDIUM))==0:
		blocks[key] = cells
		for y in range((key.y*16+ymin-1)>>3,((key.y*16+ymax+1)>>3)+1):
			for x in range((key.x*16+xmin-1)>>3,((key.x*16+xmax+1)>>3)+1):
				queue_water(Vector3i(x,y,key.z))
		return
	if topology or visibility:
		ramp_profiles.clear()
	if engravings.blocks.has(key):
		engravings.dirty = true
	# Retain a known empty page for vertical passages, without reserving a mesh.
	sky_pages.erase(key)
	if not occupied:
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
			if was_known:
				ray_revision += 1
				coverage_changed.emit(key)
		# A previously empty page needs all four quadrants on first publication.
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
				if blocks.has(adjacent) and (nodes.has(adjacent) or pending.has(adjacent)):
					var changed := Rect2i(xmin-2,ymin-2,xmax-xmin+5,ymax-ymin+5)
					var related := 0
					for q in 4:
						if changed.intersects(Rect2i(dx*16+8*(q&1),dy*16+8*(q>>1),8,8)):
							related |= 1<<q
					if related:
						# A neighbour changes the seam, not the ownership of
						# this range. Keep it drawn until the new mesh lands.
						invalidate(adjacent,related)


func cancel(key: Vector3i) -> void:
	if not pending.erase(key):
		return
	view.note(key,0)
	if generating.has(key):
		surface.cancel(generating[key])
		generating.erase(key)
	elif preparing.has(key):
		var page: Surface.Page = preparing[key]
		retiring[page.task] = page
		preparing.erase(key)
	else:
		var page: Surface.Page = completed[key]
		page.discard()
		buffered_bytes -= page.bytes
		completed.erase(key)


func close() -> void:
	engravings.close()
	cover.close()
	for key in pending.keys():
		cancel(key)
	for task in retiring:
		WorkerThreadPool.wait_for_task_completion(task)
	retiring.clear()
	buffered_bytes = 0
	surface.close()


func invalidate(key: Vector3i, mask := 15) -> void:
	cancel(key)
	if view.wanted.has(key) or nodes.has(key):
		view.note(key,-1)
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
	# Workers retain the old per-page footprint until their task completes.
	occupied_cells.clear()
	for p: Vector3i in footprints:
		var block := Vector3i(p.x>>4,p.y>>4,p.z)
		occupied_cells.get_or_add(block,{})[(p.y&15)*16+(p.x&15)] = true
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
		var y := page.y+floori(j/3.)-1
		var key := Vector3i(x>>1,y>>1,page.z)
		var q := (x&1)+2*(y&1)
		var group: Node3D = ranges.get(key,{}).get(q)
		if not group or not view.dressing.has(key) or group.get_meta(&"craft").is_empty():
			continue
		if group.has_meta(&"pending_dressing"):
			group.remove_meta(&"pending_dressing")
		view.dress_queue[key] = view.dress_queue.get(key,0)|(1<<q)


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


func transition(part: Node3D, overlay: Node3D, levels: int) -> void:
	var old := part.get_node_or_null("Detail") as Node3D
	if old:
		cover.remove(part)
		part.remove_child(old)
		old.queue_free()
	part.add_child(overlay)
	part.set_meta(&"refinement",levels)
	ray_revision += 1
	part.set_meta(&"joint_revision",int(part.get_meta(&"joint_revision",0))+1)


func plan(camera: Camera3D, focus: Vector3, tour_radius: int) -> void:
	view.refresh(self,camera,focus,lower,upper,tour_radius)
	ground.update(self,camera,focus)


func set_pressure(high: bool, critical: bool) -> void:
	var limit := TERRAIN_BYTES
	var details := REFINEMENT_BYTES
	if high:
		limit = mini(resident_limit,(TERRAIN_BYTES*3)>>2)
		if budget.headroom==0:
			limit = mini(limit,maxi(48*1024*1024,view.resident_bytes-(64 if critical else 32)*1024*1024))
		details = 0 if critical else REFINEMENT_BYTES>>1
	if resident_limit==limit and detail_limit==details:
		return
	resident_limit = limit
	detail_limit = details
	layout += 1


func withdraw_range(key: Vector3i, q: int) -> void:
	if not ranges.has(key) or not ranges[key].has(q):
		return
	var node: Node3D = ranges[key][q]
	cover.remove(node)
	node.visible = false
	node.queue_free()
	ranges[key].erase(q)
	detailed.erase(key)


func replace_range(key: Vector3i, q: int, next: Node3D) -> void:
	if not nodes.has(key):
		var parent := Node3D.new()
		parent.visible = false
		root.add_child(parent)
		nodes[key] = parent
		ranges[key] = {}
	withdraw_range(key,q)
	next.visible = rooms.portals.terrain_range(key,q)
	nodes[key].add_child(next)
	ranges[key][q] = next
	dirty[key] = int(dirty.get(key,15))&~(1<<q)
	if not dirty[key]:
		dirty.erase(key)


# A short upper floor can finish before its much denser foundation. Keep
# the completed mesh, without blocking a worker or an upload slot. Air,
# a section cut and the observer's own floor all terminate the chain.
func needs_floor(key: Vector3i) -> bool:
	var below := key+Vector3i.FORWARD
	return key.z>view.focus_anchor.y and key.z>lower and view.wanted.has(below) and (
			not nodes.has(below) or waiting_for_floor.has(below))


func show_column(key: Vector3i) -> void:
	while true:
		waiting_for_floor.erase(key)
		nodes[key].visible = key.z>=lower and key.z<=upper
		ray_revision += 1
		coverage_changed.emit(key)
		key.z += 1
		if not waiting_for_floor.has(key):
			break


func reject_page(key: Vector3i, bytes: int) -> void:
	# A different level may already be wanted by the time a worker finishes.
	view.note(key,-2 if pending[key]==view.wanted.get(key) else 0)
	pending.erase(key)
	Surface.Compiler.reject_packet("体素地形",key,bytes)


# Scheduling runs even on frames where entities consume the upload quota.
# Never wait for a live task here. Cancelled tasks keep their private input
# until joined, and count against the staging limit in the meantime.
func pump(deadline: int) -> void:
	publish_water(deadline)
	for task in retiring.keys():
		if WorkerThreadPool.is_task_completed(task):
			WorkerThreadPool.wait_for_task_completion(task)
			buffered_bytes -= retiring[task].bytes
			retiring.erase(task)
	for key in preparing.keys():
		var page: Surface.Page = preparing[key]
		if WorkerThreadPool.is_task_completed(page.task):
			WorkerThreadPool.wait_for_task_completion(page.task)
			preparing.erase(key)
			if not page.prepared:
				# Keep the published ranges and release this ticket's reservation.
				buffered_bytes -= page.bytes
				reject_page(key,page.bytes)
				continue
			buffered_bytes += page.extra
			page.bytes += page.extra
			completed[key] = page
			view.note(key,2,page.bytes)
	while not generating.is_empty():
		var packet := surface.collect()
		if packet.size()<4:
			break
		# Only live workers have tickets. A short result can still identify its owner.
		var owner: Variant = generating.find_key(packet.decode_s32(0))
		if owner==null:
			continue
		var key: Vector3i = owner
		generating.erase(key)
		if packet.size()<20 or not packet.decode_u32(16) or (
				key!=Vector3i(packet.decode_s32(4),packet.decode_s32(8),packet.decode_s32(12))):
			reject_page(key,packet.size())
			continue
		var page := Surface.Page.new(key,packet)
		buffered_bytes += page.bytes
		page.task = preload("res://scripts/scene_work.gd").add(page.prepare.bind(packet,blocks[key],brushes.tiles,
				occupied_cells.get(key,{}),vegetation.pebble_bounds,vegetation.footprints),false,"Terrain buffers")
		preparing[key] = page
		if Time.get_ticks_usec()>=deadline:
			break
	dispatch_pages(deadline)


func dispatch_pages(deadline: int) -> void:
	var capacity := maxi(1,surface.workers-preparing.size()-retiring.size()-brushes.resident.jobs.running.size()-int(cover.task>=0))
	var staged := preparing.size()+completed.size()+retiring.size()+generating.size()
	var shift := int(budget.pressure)
	var limit := BUFFER_PAGES>>shift
	var byte_limit := BUFFER_BYTES>>shift
	var space := maxi(0,capacity-generating.size())
	for key: Vector3i in view.schedule(space+1):
		if pending.has(key) or not view.wanted.has(key) or not blocks.has(key):
			continue
		if staged+brushes.resident.jobs.finished.size()>=limit or buffered_bytes+brushes.resident.jobs.pending_bytes>=byte_limit or generating.size()>=capacity:
			if view.nearby.get(key,INF)>=16.:
				break
			var victim := key
			for other: Vector3i in pending:
				if not preparing.has(other) and view.priority(other)>view.priority(victim):
					victim = other
			if victim==key:
				break
			cancel(victim)
			staged -= 1
			if generating.size()>=capacity:
				break
		var mask: int = dirty.get(key,0)
		var levels: int = view.wanted[key]
		var parts: Dictionary = ranges.get(key,{})
		for q in 4:
			if not parts.has(q) or parts[q].get_meta(&"refinement",-3)!=levels:
				mask |= 1<<q
		if mask:
			# Off-cut landing pages are prepared for the uncut tour while
			# their parent stays hidden in the current section view.
			var outside := key.z<lower or key.z>upper
			var low := key.z-1 if outside else lower
			var high := key.z+1 if outside else upper
			var organic := vegetation_cells(key,low,high)
			var ticket := surface.dispatch(key,low,high,mask,levels,organic,engravings.relief.get(key,PackedByteArray()))
			if ticket:
				pending[key] = levels
				generating[key] = ticket
				view.note(key,1,65536)
				staged += 1
		else:
			detailed[key] = levels
			view.note(key,levels+5,page_bytes(key))
		if Time.get_ticks_usec()>=deadline:
			break


func page_bytes(key: Vector3i) -> int:
	var total := 0
	for part: Node3D in ranges.get(key,{}).values():
		total += int(part.get_meta(&"surface_bytes",0))+int(part.get_meta(&"structure_bytes",0))
		total += int(part.get_meta(&"liquid_bytes",0))+int(part.get_meta(&"dressing_bytes",0))
	return total


func publish_pages(deadline: int, capacity: int) -> int:
	var submitted := 0
	if not view.dress_queue.is_empty() and Engine.get_process_frames()%2==0:
		submitted = publish_dressing(deadline,mini(capacity,2))
	var changed := false
	var offset := 0
	while offset<view.ready.size() and submitted<capacity and (not submitted or Time.get_ticks_usec()<deadline):
		var key: Vector3i = view.ready[offset]
		if not completed.has(key):
			offset += 1
			continue
		var page: Surface.Page = completed[key]
		if not page.rewet.is_empty():
			var wet: int = page.rewet.keys().front()
			if refresh_water(key,wet,page.staged[wet][0]):
				page.rewet.erase(wet)
			else:
				offset += 1
			continue
		var q := 0
		while not page.mask&(1<<q):
			q += 1
		var replace: bool = dirty.get(key,0)&(1<<q) or not ranges.get(key,{}).has(q)
		var essential: bool = replace and view.nearby.get(key,INF)<16.
		var category := 0
		if not page.overlay:
			page.overlay = Node3D.new()
			page.overlay.name = "Detail"
			page.overlay.position = Vector3(key.x*16+(q&1)*8,key.z,key.y*16+(q>>1)*8)
			page.overlay.set_meta(&"error_m",page.errors[q])
		var chunks: Array = page.chunks[q]
		if not chunks.is_empty():
			var bytes: int = chunks.front()[0]
			if not budget.reserve(bytes,bytes,category,essential):
				offset += 1
				continue
			var chunk: Array = chunks.pop_front()
			if pending[key]<0:
				var streams: Array = page.overlay.get_meta(&"streams",[])
				streams.append(chunk)
				page.overlay.set_meta(&"streams",streams)
			page.overlay.set_meta(&"layer_mask",page.layer_masks[q])
			surface.upload(chunk[1],page.overlay)
			if not chunks.is_empty():
				submitted += 1
				continue
		# Optional dressing belongs to a later publication. Support, seals
		# and the unadorned floor must remain publishable under pressure.
		var part: Node3D
		if replace:
			if page.shell.is_empty():
				page.shell = prepare_section(key,q,page.entries)
			var cost: int = page.shell[5]+water.payload(page.shell[4])
			if not budget.reserve(cost,cost,category,essential):
				offset += 1
				continue
			part = make_section(page.shell,page.occluders[q])
			page.shell.clear()
			part.set_meta(&"cover",page.cover[q])
		page.staged[q] = [part,page.overlay]
		page.overlay = null
		page.mask &= ~(1<<q)
		submitted += 1
		if not page.mask:
			# No frame can see one new quadrant against three absent ones.
			var first := not nodes.has(key)
			for index: int in page.staged:
				var replacement: Node3D = page.staged[index][0]
				var group: Node3D = replacement if replacement else ranges[key][index]
				group.set_meta(&"surface_bytes",page.upload_bytes[index])
				group.set_meta(&"layer_mask",page.layer_masks[index])
				transition(group,page.staged[index][1],pending[key])
				if replacement:
					replace_range(key,index,replacement)
					if view.dressing.has(key)!=replacement.has_node("Dressing"):
						view.dress_queue[key] = view.dress_queue.get(key,0)|(1<<index)
				ground.retain(page.staged[index][1],page.patches[index])
				cover.register(page.staged[index][1],Vector3i(2*key.x+(index&1),2*key.y+(index>>1),key.z),pending[key])
			changed = true
			if first and needs_floor(key):
				waiting_for_floor[key] = true
			elif first:
				show_column(key)
			else:
				ray_revision += 1
				coverage_changed.emit(key)
			detailed[key] = pending[key]
			view.note(key,pending[key]+5,page_bytes(key))
			offset += 1
			buffered_bytes -= page.bytes
			completed.erase(key)
			pending.erase(key)
	if changed:
		uploaded.emit()
	cover.pump(self,deadline)
	if submitted<capacity and Time.get_ticks_usec()<deadline:
		submitted += publish_dressing(deadline,capacity-submitted)
	return submitted


func evict(key: Vector3i) -> void:
	cancel(key)
	for part: Node3D in ranges[key].values():
		cover.remove(part)
	nodes[key].visible = false
	nodes[key].queue_free()
	nodes.erase(key)
	ranges.erase(key)
	waiting_for_floor.erase(key)
	detailed.erase(key)
	view.dress_queue.erase(key)
	dirty[key] = 15
	view.note(key,-1)
	ray_revision += 1
	coverage_changed.emit(key)


func prepare_section(key: Vector3i, quadrant: int, entries: PackedInt32Array) -> Array:
	var batch := Batch.new(brushes)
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
		var at := Vector3i(x,y,key.z)
		var entry := entries[i]
		if entry&ASSEMBLE or building_tiles.get(at) in Fixtures.WALL_OPENINGS:
			entry = tile(batch,x,y,key.z,code,wood)
		if code & (7 << 16):
			wet = true
		collect_light(lamps,at,entry,code)
		var form := entry & 15
		if form in [1,2] and not (entry&48):
			if absi(hash(at))%4==0 and brushes.tiles[code&65535][1] in ["STONE","MINERAL","FEATURE","SOIL","LAVA_STONE"]:
				sites.append(at)
	lamps.assemble(batch)
	var liquids := water.prepare(key,self,quadrant) if wet else []
	var cost := 0
	for rows: PackedFloat32Array in batch.buffers.values():
		cost += rows.size()*4
	return [batch,lamps,sites,wet,liquids,cost]


func make_section(shell: Array, occluders: PackedVector3Array) -> Node3D:
	var batch: Batch = shell[0]
	var lamps: TerrainLights = shell[1]
	var section := Node3D.new()
	section.set_meta(&"structure_bytes",shell[5])
	section.set_meta(&"ornaments",lamps.installed)
	section.set_meta(&"craft",batch.craft_jobs)
	section.set_meta(&"sites",shell[2])
	batch.make(section)
	Surface.Compiler.set_occluder(section,occluders)
	if shell[3]:
		water.install(section,shell[4])
	return section


func collect_light(lamps: TerrainLights, at: Vector3i, entry: int, code: int) -> void:
	if not is_fire(entry,code) and ambience and (entry&15)<=1:
		lamps.place(self,at)


# Density, material decoding and the 18×18×3 halo belong to the native
# worker. Only sparse authored tree joints need the species catalog.
func vegetation_cells(key: Vector3i, low: int, high: int) -> PackedInt32Array:
	var result := PackedInt32Array()
	var wood := {}
	for dz in range(-1,2):
		if key.z+dz<low or key.z+dz>high:
			continue
		for dy in range(-1,2):
			for dx in range(-1,2):
				var block := key+Vector3i(dx,dy,dz)
				if not wood_cells.has(block):
					continue
				for i in wood_cells[block]:
					var col: int = dx*16+(i&15)+1
					var row: int = dy*16+(i>>4)+1
					if col<0 or col>17 or row<0 or row>17:
						continue
					var code: int = blocks[block][i]
					var x := key.x*16+col-1
					var y := key.y*16+row-1
					var entry := tile(null,x,y,block.z,code,wood)
					if (entry&31)==(STEM|GROUND):
						entry |= base_edges(x,y,block.z)<<24
					result.append((dz+1)*324+row*18+col)
					result.append(entry)
	return result


func dressing_bytes(buffers: Dictionary) -> Vector2i:
	var size := Vector2i.ZERO
	for key in buffers:
		var bytes: int = buffers[key].size()*4
		size.x += bytes
		size.y += bytes
		if compaction and key in compaction.FINE and bytes>=48*64:
			var fixed: Array = brushes.meshes[key].get_meta(&"fixed_lods",[brushes.meshes[key]])
			if not fixed.is_empty():
				var n := bytes>>6
				size.y += (2*fixed.size()+1)*bytes+4*n+16*(n+((n+127)>>7)+1)
	return size


# Ground cover and stonework have their own upload lifetime. A turn, or a
# new rock subdivision, never recreates their instance buffers.
func publish_dressing(deadline: int, capacity: int) -> int:
	var count := 0
	while not view.dress_queue.is_empty() and count<capacity and Time.get_ticks_usec()<deadline:
		var best := INF
		var key := Vector3i.ZERO
		for candidate: Vector3i in view.dress_queue:
			var rank: float = view.priority(candidate) if view.dressing.has(candidate) else -3.
			if rank<best:
				key = candidate
				best = rank
		var mask: int = view.dress_queue[key]
		var q := 0
		while not mask&(1<<q):
			q += 1
		var part: Node3D = ranges.get(key,{}).get(q)
		if part:
			var adding: bool = view.dressing.has(key)
			var batch: Batch
			var size := Vector2i.ZERO
			if adding:
				if not part.has_meta(&"pending_dressing"):
					part.set_meta(&"pending_dressing",prepare_scatter(part))
				batch = part.get_meta(&"pending_dressing")
				size = dressing_bytes(batch.buffers)
				if not budget.reserve(size.x,size.y,2):
					break
			if part.has_meta(&"pending_dressing"):
				part.remove_meta(&"pending_dressing")
			var old := part.get_node_or_null("Dressing")
			if old:
				part.remove_child(old)
				old.queue_free()
			if adding:
				add_scatter(key,q,part,batch)
			ground.refresh(part)
			cover.ground_changed(part.get_node_or_null("Detail"))
			part.set_meta(&"dressing_bytes",size.y)
			if detailed.has(key) and not pending.has(key):
				view.note(key,detailed[key]+5,page_bytes(key))
			ray_revision += 1
			part.set_meta(&"joint_revision",int(part.get_meta(&"joint_revision",0))+1)
		mask &= ~(1<<q)
		if mask:
			view.dress_queue[key] = mask
		else:
			view.dress_queue.erase(key)
		count += 1
	return count


func prepare_scatter(part: Node3D) -> Batch:
	var batch := Batch.new(brushes)
	var records: Array = part.get_meta(&"craft")
	for slot in records:
		batch.finish_id = slot[5]
		Masonry.place(self,batch,slot[0],slot[1],slot[2],slot[3],slot[4])
	batch.finish_id = 0
	var sites: Array = part.get_meta(&"sites")
	sites.sort_custom(func(a,b): return a<b if hash(a)==hash(b) else hash(a)<hash(b))
	var count: int = part.get_meta(&"ornaments",0)
	for site: Vector3i in sites:
		if count>=24:
			break
		count += vegetation.rock_site(self,batch,site,24-count)
	batch.buffers.merge(part.get_meta(&"cover"))
	return batch


func add_scatter(key: Vector3i, quadrant: int, part: Node3D, batch: Batch) -> void:
	if not batch.buffers.is_empty():
		var scatter := Node3D.new()
		if compaction:
			var origin := Vector3(key.x*16+(quadrant&1)*8,key.z,key.y*16+(quadrant>>1)*8)
			var box := AABB(origin,Vector3(8,1,8)).grow(.62)
			for kind in compaction.FINE:
				if batch.buffers.has(kind):
					compaction.attach(scatter,batch,kind,box)
		batch.make(scatter)
		scatter.name = "Dressing"
		part.add_child(scatter)


func update_visibility(low: int, high: int) -> void:
	unexplored.update_visibility(low, high, unexplored.immersive)
	for key: Vector3i in nodes:
		nodes[key].visible = key.z >= low and key.z <= high and not waiting_for_floor.has(key)
		if (low!=lower and key.z in [lower,low]) or (high!=upper and key.z in [upper,high]):
			invalidate(key)
	# Pending meshes must use the new cut too.
	for key: Vector3i in pending.keys():
		if (low!=lower and key.z in [lower,low]) or (high!=upper and key.z in [upper,high]):
			cancel(key)
	lower = low
	upper = high


func toggle_trees() -> void:
	canopy = not canopy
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
				var stair_layout := Stairs.layout(self,Vector3i(x+d.x,y+d.y,z),other[0])
				var exit_dir: Vector3i = Stairs.ENTRIES[stair_layout.turn]
				if not stair_layout.folded:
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


func tree_owner(x: int, y: int, z: int) -> int:
	var page := Vector3i(x>>4,y>>4,z)
	var plant: int = wood_cells.get(page,{}).get((y&15)*16+(x&15),0)
	return (plant<<32)|(get_cell(x,y,z)&0xffffffff)


# A neighbouring crown can occupy the cell directly above another tree.
# Don't turn a different species into a trunk extension or a parent branch.
func tree_neighbor(x: int, y: int, z: int, owner: int) -> Array:
	var code := get_cell(x, y, z)
	var id := code & 65535
	if not id or id >= brushes.tiles.size():
		return ["", ""]
	var info: Array = brushes.tiles[id]
	if info[1] in ["TREE", "ROOT", "MUSHROOM"]:
		var plant := tree_owner(x,y,z)>>32
		if plant and owner>>32 and plant!=owner>>32:
			return ["",""]
		var a := Trees.species_index(owner)
		var b := Trees.species_index(code)
		if a >= 0 and b >= 0 and a != b:
			return ["", ""]
	return info


func base_edges(x: int, y: int, z: int) -> int:
	var mask := 0
	var owner := tree_owner(x, y, z)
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
	var owner := tree_owner(x, y, z)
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
	var owner := tree_owner(x, y, z)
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
	var owner := tree_owner(at.x,at.y,at.z)
	var area := 0.
	if form:
		for d: Vector3i in CROWN_STEPS+[Vector3i.BACK]:
			if d.z<0:
				continue
			var next := tree_neighbor(at.x+d.x,at.y+d.y,at.z+d.z,owner)
			if next[1]!="TREE":
				continue
			if is_trunk(next) and d.z==1:
				area += 1.
			elif next[0] in ["BRANCH","TWIG"]:
				area += .24 if next[0]=="BRANCH" else .085
	var entry := Trees.pack(form,style,absi(hash([at,owner>>32])),area) if form else 0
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


static func is_fire(entry: int, code: int) -> bool:
	return ((entry & 15) < STEM and not (entry & HAS_FINISH) and ((entry >> 24) & 15) == 2) or ((code >> 16) & 15) > 8


func tile(batch, x: int, y: int, z: int, code: int, wood := {}) -> int:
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
		var tree_entry := wood_entry(at, wood, code)
		if not batch or dead or material != "TREE":
			return tree_entry
		var owner := tree_owner(x,y,z)
		var style := trees.profile(code,dead)
		if tree_entry&GROUND and not style.fungus:
			Trees.root_plate(batch,p,style,owner>>32,base_edges(x,y,z))
		var brace := (tree_entry & (255 | (PARENT << 24))) == (FORK | UP)
		if not canopy and not brace:
			return tree_entry
		var joint := tree_joint(at, tree_entry)
		if not tree_entry and (not style.crown or style.fungus or shape not in ["BRANCH", "TWIG"]):
			return 0
		if brace or not tree_entry:
			var target := crown_parent(at, owner, wood, Link.BRACE if brace else Link.SHOOT)
			if target == at:
				return tree_entry
			var parent := tree_joint(target, wood[target])
			if parent.y < lower:
				parent = parent.lerp(joint, (lower - parent.y) / (joint.y - parent.y))
			var girth := 2.6 if brace else (.68 if shape == "TWIG" else 1.0)
			Trees.shoot(batch, parent, joint, girth, style, seed_n)
		if canopy:
			trees.crown(batch,joint,shape,style,seed_n,owner>>32)
		return tree_entry
	if material == "MUSHROOM":
		return trees.cap_tile(self,x,y,z,shape,tree_owner(x,y,z),dead) if canopy else 0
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
			side = pair.y as Brushes.Mat
		elif material in ["SOIL", "PLANT"] and pair.x in [M.ROCK, M.CAVE]:
			# Cavern mud over a rock layer is still soil at the walking surface.
			mat = M.DIRT
			side = pair.y as Brushes.Mat
		elif special != "SMOOTH" or artificial:
			mat = pair.x as Brushes.Mat
			side = pair.y as Brushes.Mat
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
	if shape in ["SAPLING","SHRUB"] and not building_tiles.has(Vector3i(x,y,z)):
		if not (shape == "SAPLING" and trees.sapling(batch, p, code, seed_n, dead)):
			vegetation.woody(batch, p, seed_n, shape == "SAPLING", dead)
	if building_tiles.get(Vector3i(x,y,z)) in Fixtures.WALL_OPENINGS:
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
			if craft and (raw.get("family",Family.STONE) in STONEWORK or raw.get("family") in [Family.WOOD,Family.METAL]):
				batch.craft_jobs.append([Vector3i(x,y,z),true,mat,side,bounds.y-SLAB_DEPTH,finish])
			var mask := 0 if covered else (exposed_edges(x, y, z, true) & ~contacts)
			mask |= upright_corners(x, y, z, 15 ^ (wall_edges(x, y, z) | contacts), true)
			batch.put("wall", p + Vector3.DOWN * SLAB_DEPTH, bounds, mat, side,
				shade * (1.0 if materials.calibrated else 1.14), tint | WALL_FACE | (SECTION_CAP if cut else 0), 0, mask)
	elif shape == "FORTIFICATION":
		batch.put("stone_embrasure", p, Vector3(1, 1, .72), mat if finish else M.CASTLE, side if finish else M.MASONRY, shade)
	elif shape == "RAMP":
		if artificial:
			var ramp := Ramps.mesh_key(brushes, ramp_profile(x, y, z), SLAB_DEPTH)
			batch.put(ramp, p, Vector3.ONE, mat, side, shade, tint)
	elif shape not in OPEN_SHAPES:
		if artificial:
			if craft and shape == "FLOOR" and (raw.get("family",Family.STONE) in STONEWORK or raw.get("family") in [Family.WOOD,Family.METAL]):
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
