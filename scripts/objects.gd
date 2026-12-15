extends RefCounted

const Products = preload("res://scripts/products.gd")
const Inlay = preload("res://scripts/buildings/inlay.gd")
var products := Products.new()
var pages := {}
var updated := {}
var queued := {}
var schedule: Array[Vector3i] = []
var reschedule := false
var schedule_center := Vector3.INF
var urgent := {}
var structures := {}
var indexed := false
var geometry_revision := 0
var fixtures_changed := false
var anchors := {}
var scores := {}
var drives := {}
var contents := {}
var piles := {}
var emitter_pages := {}
var page_statues := {}
var inlays := {}
var assembled := {}
const Batch = preload("res://scripts/batch.gd")
const Buildings = preload("res://scripts/buildings.gd")
const MAX_HEIGHT := Buildings.MAX_HEIGHT
const TABLE_TOP := .30
const FOOT_INSET := .004
const Stairs = preload("res://scripts/stairs.gd")
const Appearance = preload("res://scripts/appearance.gd")
const ArtCatalog = preload("res://scripts/art_catalog.gd")
var catalog := ArtCatalog.new()
const HUMANOIDS := ["DWARF", "HUMAN", "ELF", "GOBLIN", "KOBOLD"]
const M = preload("res://scripts/brushes.gd").Mat
# Leave room for the .24-thick floor above: at most 4 rows of 2 or 2 layers of 4.
const MAX_VISIBLE_ITEMS_PER_TILE := 8
const GOODS := {
	"book": "loose_book", "sheet": "loose_book", "jug": "loose_jar", "drink": "loose_jar",
	"vessel": "loose_jar", "liquid_misc": "loose_jar", "flask": "loose_bottle", "bottle": "loose_bottle",
	"bucket": "loose_bucket", "bar": "loose_ingot", "blocks": "loose_ingot", "coin": "loose_coin",
	"thread": "loose_thread", "ring": "loose_ring", "earring": "loose_ring", "bracelet": "loose_ring",
	"coffin": "coffin", "cabinet": "cabinet", "slab": "slab", "cage": "cage"
}
var brushes
var root := Node3D.new()
var stationary := {}
var loose := {}
var expanded := {}
var pile_anchor := Vector3.INF
var room_generation := -1
var portal_revision := -1
var visible_pages := {}
var pile_selection: Variant
var selected_item := 0
var obstacles_changed := {}
var actors := {}
var object_rows := {}
var gates := {}
var joints := {}
var page_joints := {}
const DOOR_PIVOT := Vector3(-.5,0,0)
var objects_dirty := false
var animals := preload("res://scripts/animals.gd").new()
var fixtures := Buildings.new()
var looks := {}
var carried := {}
var terrain
var species := PackedStringArray()
var objects := {}
var details := {}
var obstacles := {} # display page -> fitted furniture bounds
var item_counts := {}
var building_materials := {}
var statues := {}
var statue_meshes := {}
var item_materials := {}
var emitters := []
var building_count := 0
var item_count := 0
var home := Vector3.ZERO
var low := 0
var high := 0


func clear() -> void:
	for n in root.get_children():
		n.visible = false
		n.queue_free()
	actors.clear()
	object_rows.clear()
	assembled.clear()
	products = Products.new()
	pages.clear()
	updated.clear()
	queued.clear()
	schedule.clear()
	urgent.clear()
	structures.clear()
	contents.clear()
	piles.clear()
	emitter_pages.clear()
	page_statues.clear()
	for key in inlays:
		brushes.meshes.erase(key)
	inlays.clear()
	indexed = false
	geometry_revision += 1
	gates.clear()
	joints.clear()
	page_joints.clear()
	objects_dirty = false
	looks.clear()
	carried.clear()
	catalog = ArtCatalog.new()
	species.clear()
	stationary.clear()
	loose.clear()
	expanded.clear()
	room_generation = -1
	portal_revision = -1
	visible_pages.clear()
	pile_anchor = Vector3.INF
	pile_selection = null
	selected_item = 0
	objects.clear()
	details.clear()
	obstacles.clear()
	obstacles_changed.clear()
	item_counts.clear()
	building_materials.clear()
	statues.clear()
	discard_unused_statues({})
	item_materials.clear()
	emitters.clear()
	home = Vector3.ZERO
	building_count = 0
	item_count = 0


# A pile keeps its leading shapes resident. The outer layer belongs to
# the same page and can be shown without unpacking all its source rows.
func focus_piles(point: Vector3, walking: bool, selected: Variant, tracked: Dictionary) -> void:
	var rooms = terrain.rooms
	var generation: int = rooms.generation if walking else -1
	var id: int = mini(0,tracked.get("host",0))
	if id!=selected_item:
		selected_item = id
		if id<0 and object_rows.has(id):
			var page := page_for(object_rows[id])
			queued[page] = true
			reschedule = true
	var moving: bool = generation!=room_generation or pile_anchor.distance_squared_to(point)>=.25 or selected!=pile_selection
	if not moving and portal_revision==rooms.portals.revision:
		return
	if portal_revision!=rooms.portals.revision:
		portal_revision = rooms.portals.revision
		for page: Vector3i in stationary:
			stationary[page].visible = page.z>=low and page.z<=high and rooms.portals.admits(page)
	var recent := visible_pages
	visible_pages = rooms.portals.visible if walking and rooms.enclosed else {}
	if not moving:
		for page in recent:
			if not visible_pages.has(page) and loose.has(page):
				show_pile(page)
		for page in visible_pages:
			if not recent.has(page) and loose.has(page):
				show_pile(page)
		return
	room_generation = generation
	pile_anchor = point
	pile_selection = selected
	for page: Vector3i in loose:
		show_pile(page)


func show_pile(page: Vector3i) -> void:
	var rooms = terrain.rooms
	var here: bool = room_generation<0 or not rooms.enclosed or visible_pages.has(page)
	loose[page].visible = here
	if not here or not expanded.has(page):
		return
	var center := Vector3(page.x*8+4,page.z+.5,page.y*8+4)
	var offset := ((center-pile_anchor).abs()-Vector3(4,.5,4)).max(Vector3.ZERO)
	var limit := 4.6875 if expanded[page].visible else 3.75
	expanded[page].visible = offset.length_squared()<=limit*limit or (
		pile_selection!=null and rooms.page_key(pile_selection)==page)


func visibility(lo: int, hi: int) -> void:
	low = lo
	high = hi
	for page: Vector3i in stationary:
		stationary[page].visible = page.z >= lo and page.z <= hi and terrain.rooms.portals.admits(page)
	for actor in actors.values():
		actor.node.visible = actor.target.y >= lo and actor.target.y <= hi


func receive_profiles(data: PackedByteArray) -> void:
	looks = Appearance.snapshot(data, looks, catalog)
	carried.clear()
	for id in looks:
		for item in looks[id].get("worn",[]):
			carried[item.id] = id
	for id in actors.keys():
		var actor: Dictionary = actors[id]
		if actor.look != looks.get(id, {}):
			update_unit(actor.row, 0)


func remove_unit(id: int) -> void:
	if actors.has(id):
		actors[id].node.queue_free()
		actors.erase(id)


func receive_units(data: PackedByteArray, patch: bool) -> void:
	if data.size() % 16:
		return
	var keep := {}
	for off in range(0, data.size(), 16):
		if not patch:
			keep[data.decode_s32(off)] = true
		update_unit(data, off)
	if not patch:
		for id in actors.keys():
			if not keep.has(id):
				remove_unit(id)


func update_unit(data: PackedByteArray, off: int) -> void:
	var id := data.decode_s32(off)
	var pos := Vector3(
		data.decode_u16(off + 4) + .5, data.decode_u16(off + 8), data.decode_u16(off + 6) + .5
	)
	# This flag counts the fortress race in the HUD. Species selects the model.
	var native_race := data.decode_u16(off + 10) == 1
	var profession := data.decode_s16(off + 12)
	var race := data.decode_u16(off + 14)
	var token := species[race] if race < species.size() else ""
	var look: Dictionary = looks.get(id, {})
	var a: Dictionary = actors.get(id, {})
	var animal := not native_race and token not in HUMANOIDS
	if a.is_empty() or a.race != token or a.dwarf != native_race or (animal and a.profession != profession) or a.look != look:
		var figure := make_figure(native_race, id, token, profession, look)
		if a.is_empty():
			figure.position = pos
		else:
			figure.transform = a.node.transform
			a.node.visible = false
			a.node.queue_free()
		root.add_child(figure)
		a = {"node": figure, "dwarf": native_race, "race": token, "profession": profession, "look": look}
		actors[id] = a
	a.profession = profession
	a.target = pos
	a.node.visible = pos.y >= low and pos.y <= high
	a.row = data.slice(off, off + 16)


func move(dt: float, eye: Vector3, walking: bool, eye_height: float) -> void:
	for actor in actors.values():
		var node: Node3D = actor.node
		var previous := node.position
		var delta: Vector3 = actor.target - node.position
		if delta.length_squared() > .00001:
			if delta.length_squared() > 9:
				node.position = actor.target
			else:
				node.position = node.position.lerp(actor.target, 1.0 - exp(-18.0 * dt))
			if absf(delta.x) + absf(delta.z) > .06:
				node.rotation.y = atan2(delta.x, delta.z)
		# Residents pass through the visitor. Hide just the figure enclosing
		# the lens until it moves clear. visibility() restores the section cut.
		var distance := (node.position+Vector3.UP*eye_height).distance_to(eye)
		var at := Vector3i(floori(actor.target.x),floori(actor.target.z),roundi(actor.target.y))
		node.visible = actor.target.y>=low and actor.target.y<=high and terrain.known(at) and (
			not walking or (distance>.22 and (not terrain.rooms.enclosed or terrain.rooms.reached.has(at))))
		if node.visible and (actor.dwarf or actor.race in HUMANOIDS):
			var travelled := Vector2(node.position.x-previous.x,node.position.z-previous.z).length()
			brushes.resident.stride(actor,travelled if delta.length_squared()<=9 else 0.0,dt,distance)


func make_figure(native_race: bool, id: int, token: String, profession := -1, look := {}) -> Node3D:
	var dwarf := token == "DWARF" or (token.is_empty() and native_race)
	if native_race or token in HUMANOIDS:
		return brushes.resident.make(dwarf or token in ["GOBLIN", "KOBOLD"], look)
	if token == "EQUIPMENT_WAGON":
		var wagon := Batch.new(brushes)
		building(wagon, "wagon", Vector2(2.5, 2.0), 1, 0, Vector3i.ZERO)
		return wagon.make()
	return animals.make(token, id, profession)


func discard_unused_statues(used: Dictionary) -> void:
	for key in statue_meshes:
		if not used.has(key):
			brushes.meshes.erase(key)
	statue_meshes = used


func page_for(data: PackedByteArray) -> Vector3i:
	return Vector3i(data.decode_s16(4)>>3,data.decode_s16(6)>>3,data.decode_s16(8))


func mark(page: Vector3i) -> void:
	updated[page] = true
	objects_dirty = true


func terrain_changed(block: Vector3i, withdraw: bool) -> void:
	for i in 4:
		var page := Vector3i(block.x*2+(i&1),block.y*2+(i>>1),block.z)
		if pages.has(page):
			for key in pages[page]:
				assembled.erase(key)
			if withdraw:
				urgent[page] = true
			mark(page)


func art_changed(chunk: int, sub: int) -> void:
	for ref: Vector2i in products.images:
		if ref.x==chunk and (sub<0 or sub==ref.y):
			mark_hosts(products.images[ref].keys())
	refresh_statues()


func refresh_statues() -> void:
	for page in page_statues:
		mark(page)


func mark_hosts(keys: Array) -> void:
	for id in keys:
		if id>=0 and object_rows.has(id):
			geometry_revision += 1
		assembled.erase(id)
		if object_rows.has(id):
			mark(page_for(object_rows[id]))


func detach(id: int) -> void:
	if not object_rows.has(id):
		return
	var page := page_for(object_rows[id])
	pages[page].erase(id)
	if pages[page].is_empty():
		pages.erase(page)
	object_rows.erase(id)
	assembled.erase(id)
	urgent[page] = true
	if id>=0:
		structures.erase(id)
		indexed = false
	mark(page)


func receive_objects(data: PackedByteArray, patch: bool) -> void:
	if not patch:
		for page in pages:
			mark(page)
		pages.clear()
		structures.clear()
		object_rows.clear()
		assembled.clear()
		indexed = false
	var off := 0
	while off+23 <= data.size():
		var length := 23+data[off+20]
		if off+length > data.size():
			return
		var row := data.slice(off,off+length)
		var id := row.decode_s32(0)
		var kind := row.slice(21,length-2).get_string_from_ascii()
		var key := ~id if kind.begins_with("item_") else id
		if object_rows.get(key)==row:
			off += length
			continue
		detach(key)
		var page := page_for(row)
		object_rows[key] = row
		pages.get_or_add(page,{})[key] = true
		if key>=0:
			structures[key] = kind
			indexed = false
		mark(page)
		off += length
	objects_dirty = true


func remove_objects(data: PackedByteArray) -> void:
	for off in range(0,data.size(),15):
		var id := data.decode_s32(off+1)
		if not data[off]:
			gates.erase(id)
		detach(~id if data[off] else id)


func receive_gates(data: PackedByteArray) -> void:
	for off in range(0,data.size(),12):
		var id := data.decode_s32(off)
		var at := Vector3i(data.decode_s16(off+4),data.decode_s16(off+6),data.decode_s16(off+8))
		var state := data.decode_s16(off+10)
		gates[id] = state
		if details.has(at) and details[at][0]==id:
			details[at][2] = state
		if joints.has(id):
			move_joint(joints[id],bool(state&16))
		else:
			var gate_page := Vector3i(at.x>>3,at.y>>3,at.z)
			urgent[gate_page] = true
			mark(gate_page)
		terrain.rooms.fixture_changed(at,self)
		geometry_revision += 1


# Positions are recorded as assembled. No transform or custom data ever
# needs to be downloaded from the renderer when a gate changes state.
func bind_joint(b, handles: Dictionary, page: Vector3i, id: int, kind: String, shut: bool) -> Dictionary:
	var values: PackedFloat32Array = b.buffers[kind]
	var n := values.size()
	var part := {"page":page,"kind":kind,"buffers":handles,"index":n/16-1,"trim":[],"shut":shut,
		"data":Color(values[n-4],values[n-3],values[n-2],values[n-1]),"origin":b.offset}
	if kind=="door":
		var frame: Transform3D = b.fitted
		frame.origin += b.offset
		var rot := Basis(Vector3.UP,-PI*.5)
		var swing := Transform3D(rot,DOOR_PIVOT-rot*DOOR_PIVOT)
		part.swing = frame*swing*frame.affine_inverse()
		part.frame = frame
	else:
		var base := Transform3D(Basis.IDENTITY,b.offset)
		part.up = base*Stairs.hatch_pose(brushes,false,MAX_HEIGHT)
		part.down = base*Stairs.hatch_pose(brushes,true,MAX_HEIGHT)
		part.swing = part.up*part.down.affine_inverse()
	joints[id] = part
	page_joints.get_or_add(page,[]).append(id)
	return part


func move_joint(part: Dictionary, closed: bool) -> void:
	const Rays = preload("res://scripts/ray_scene.gd")
	if stationary.has(part.page):
		var host: Node3D = stationary[part.page]
		host.set_meta(&"joint_revision",int(host.get_meta(&"joint_revision",0))+1)
	var mesh: MultiMesh = part.buffers[part.kind]
	part.shut = closed
	var pose: Transform3D = part.frame if part.kind=="door" else part.down
	if not closed:
		pose = part.swing*pose
	mesh.set_instance_transform(part.index,pose)
	Rays.hinge(mesh,part.index,pose)
	for mount in part.trim:
		var attached: MultiMesh = part.buffers[mount.key]
		var transform: Transform3D = mount.fixed if closed else part.swing*mount.fixed
		attached.set_instance_transform(mount.slot,transform)
		Rays.hinge(attached,mount.slot,transform)
	if part.has("occluder"):
		part.occluder.visible = closed


func leaf_bounds() -> AABB:
	return brushes.meshes.door.get_aabb()


func gate_hit(at: Vector3i, origin: Vector3, ray: Vector3) -> float:
	var id: int = details[at][0]
	var kind: String = objects[at]
	var p := Vector3(at.x+.5,at.z,at.y+.5)
	var bounds := []
	if kind=="building_door":
		var turn := int(wall_at(at.x,at.y-1,at.z) and wall_at(at.x,at.y+1,at.z))
		var frame := Transform3D(Basis(Vector3.UP,turn*PI*.5),p)
		for x in [-.53,.36]:
			bounds.append(frame*AABB(Vector3(x,0,-.14),Vector3(.17,MAX_HEIGHT,.28)))
		if terrain.has_floor_slab(at.x,at.y,at.z):
			bounds.append(AABB(p-Vector3(.5,.24,.5),Vector3(1,.24,1)))
		if terrain.has_floor_slab(at.x,at.y,at.z+1) and at.z<terrain.upper:
			bounds.append(frame*AABB(Vector3(-.5,.68,-.16),Vector3(1,.08,.32)))
	if joints.has(id):
		var part: Dictionary = joints[id]
		if kind=="building_door":
			var pose: Transform3D = part.frame if part.shut else part.swing*part.frame
			bounds.append(pose*leaf_bounds())
		else:
			var pose: Transform3D = part.down if part.shut else part.up
			bounds.append(pose*brushes.meshes.hatch.get_aabb())
	elif details[at][2]&16:
		bounds.append(AABB(p-Vector3(.5,.04,.5),Vector3(1,.08 if kind=="building_hatch" else .72,1)))
	var nearest := INF
	for box: AABB in bounds:
		var point = box.intersects_ray(origin,ray)
		if point!=null:
			nearest = minf(nearest,origin.distance_squared_to(point))
	return nearest


func add_gate_occluders(page: Vector3i, node: Node3D) -> void:
	for id in page_joints.get(page,[]):
		var part: Dictionary = joints[id]
		var screen := OccluderInstance3D.new()
		var panel := QuadOccluder3D.new()
		if part.kind=="door":
			var leaf := leaf_bounds()
			if not leaf.has_surface():
				screen.free()
				continue
			panel.size = Vector2(leaf.size.x*.86,leaf.size.y*.78)
			screen.transform = part.frame*Transform3D(Basis.IDENTITY,leaf.get_center())
		else:
			panel.size = Vector2.ONE*.68
			screen.transform = Transform3D(Basis(Vector3.RIGHT,-PI*.5),part.origin)
		screen.occluder = panel
		screen.visible = part.shut
		part.occluder = screen
		node.add_child(screen)


func index_structures() -> void:
	var previous := details
	details = {}
	building_materials.clear()
	anchors.clear()
	scores.clear()
	drives.clear()
	for at in previous:
		objects.erase(at)
	for id in structures:
		var data: PackedByteArray = object_rows[id]
		var kind: String = structures[id]
		if kind in ["building_civzone","building_stockpile"]:
			continue
		var at := Vector3i(data.decode_s16(4),data.decode_s16(6),data.decode_s16(8))
		var span := Vector2i(data.decode_s16(10)-at.x+1,data.decode_s16(12)-at.y+1)
		var stage := data.decode_s16(16)
		var sub: int = gates.get(id,data.decode_s16(18))
		var material: Dictionary = terrain.materials.entries.get(data.decode_u16(data.size()-2),{})
		fixtures.index_drive(drives,kind,at,span)
		var weight := 3 if kind in ["building_workshop","building_table"] else 1
		var pos := Vector3(at.x+span.x*.5,at.z,at.y+span.y*.5)
		anchors[at.z] = anchors.get(at.z,Vector3.ZERO)+pos*weight
		scores[at.z] = scores.get(at.z,0)+weight
		for y in span.y:
			for x in span.x:
				var p := at+Vector3i(x,y,0)
				objects[p] = kind
				details[p] = [id,stage,sub]
				if material:
					building_materials[p] = material.label
	var changed := {}
	for p in previous:
		if previous[p]!=details.get(p):
			changed[p] = true
	for p in details:
		if details[p]!=previous.get(p):
			changed[p] = true
	for p: Vector3i in changed:
		terrain.rooms.fixture_changed(p,self)
		for d: Vector3i in [Vector3i.ZERO,Vector3i.RIGHT,Vector3i.LEFT,Vector3i.UP,Vector3i.DOWN,Vector3i.BACK,Vector3i.FORWARD]:
			var q := p+d
			var page := Vector3i(q.x>>3,q.y>>3,q.z)
			if details.has(q):
				assembled.erase(details[q][0])
			if pages.has(page):
				mark(page)
	home = Vector3.ZERO
	var best := 0
	for z in scores:
		if scores[z]>best:
			home = anchors[z]/scores[z]
			best = scores[z]
	indexed = true
	geometry_revision += 1


func rebuild_objects() -> void:
	fixtures_changed = not indexed
	if not indexed:
		index_structures()
	objects_dirty = false
	building_count = structures.size()
	item_count = maxi(0,object_rows.size()-building_count-products.mounted.size())
	for page: Vector3i in updated:
		if not pages.has(page) or urgent.has(page):
			queued.erase(page)
			build_page(page)
		else:
			if not queued.has(page):
				queued[page] = true
				reschedule = true
	updated.clear()
	urgent.clear()
	update_indices()


func update_indices() -> void:
	emitters.clear()
	for values in emitter_pages.values():
		emitters.append_array(values)
	var used := {}
	for keys in page_statues.values():
		used.merge(keys)
	discard_unused_statues(used)


func page_distance(page: Vector3i) -> float:
	var center := Vector3(page.x*8+4,page.z+.5,page.y*8+4)
	return ((center-schedule_center).abs()-Vector3(4,.5,4)).max(Vector3.ZERO).length_squared()


func publish_pages(focus: Vector3, deadline: int, capacity: int) -> int:
	if capacity<=0 or queued.is_empty():
		return 0
	if reschedule or schedule_center.distance_squared_to(focus)>16:
		schedule_center = focus
		schedule.assign(queued.keys())
		var distances := {}
		for page in schedule:
			distances[page] = page_distance(page)
		schedule.sort_custom(func(a,b):return distances[a]>distances[b])
		reschedule = false
	var count := 0
	while not schedule.is_empty() and count<capacity:
		var page: Vector3i = schedule.pop_back()
		if not queued.has(page):
			continue
		var amount := clampi(pages.get(page,{}).size()*768,1024,256*1024)
		var primary: bool = page_distance(page)<16. or terrain.landing_pages.has(Vector3i(page.x>>1,page.y>>1,page.z))
		if not terrain.budget.reserve(amount,amount if not stationary.has(page) else 0,0 if primary else 1,primary):
			schedule.append(page)
			break
		queued.erase(page)
		build_page(page)
		count += 1
		if Time.get_ticks_usec()>=deadline:
			break
	if count:
		update_indices()
	return count


func build_page(page: Vector3i) -> void:
	# Item and material updates also rebuild this batch. Only a change to
	# fitted bounds invalidates the surrounding masonry and room lighting.
	var prior_bounds: Array = obstacles.get(page,[])
	for id in page_joints.get(page,[]):
		if joints[id].has("occluder"):
			Batch.retire(joints[id].occluder)
		joints.erase(id)
	page_joints.erase(page)
	var handles := {}
	for at in contents.get(page,[]):
		if not details.has(at):
			objects.erase(at)
		item_counts.erase(at)
		item_materials.erase(at)
		statues.erase(at)
		piles.erase(at)
	contents.erase(page)
	obstacles.erase(page)
	emitter_pages.erase(page)
	page_statues.erase(page)
	var prior: Node3D = stationary.get(page)
	var old_base: Node3D = loose.get(page)
	var old_outer: Node3D = expanded.get(page)
	loose.erase(page)
	expanded.erase(page)
	if not pages.has(page):
		if not prior_bounds.is_empty():
			obstacles_changed[page] = true
		Batch.retire(prior)
		stationary.erase(page)
		return
	var structure := Batch.new(brushes)
	var base := Batch.new(brushes)
	var outer := Batch.new(brushes)
	var locations := {}
	var used := {}
	var mounts := {}
	var keys: Array = pages[page].keys()
	keys.sort()
	var groups := {}
	var display := {}
	for key in keys:
		if key>=0 or products.mounted.has(key):
			continue
		var data: PackedByteArray = object_rows[key]
		var cell := Vector2i(data.decode_s16(4),data.decode_s16(6))
		var group := Vector2i(hash(data.slice(21,21+data[20])),data.decode_u16(data.size()-2))
		var types: Dictionary = groups.get_or_add(cell,{})
		types.get_or_add(group,[]).append(key)
	for types: Dictionary in groups.values():
		var representatives := []
		var extra := []
		for members: Array in types.values():
			representatives.append(members[0])
			extra.append_array(members.slice(1,MAX_VISIBLE_ITEMS_PER_TILE))
		representatives.append_array(extra)
		if selected_item in representatives:
			representatives.erase(selected_item)
			representatives.push_front(selected_item)
		elif selected_item<0 and pages[page].has(selected_item):
			for members: Array in types.values():
				if selected_item in members:
					representatives.push_front(selected_item)
					break
		for i in mini(MAX_VISIBLE_ITEMS_PER_TILE,representatives.size()):
			display[representatives[i]] = i
	for key in keys:
		var row: PackedByteArray = object_rows[key]
		var id := row.decode_s32(0)
		var at := Vector3i(row.decode_s16(4),row.decode_s16(6),page.z)
		var span := Vector2(row.decode_s16(10)-at.x+1,row.decode_s16(12)-at.y+1)
		var kind := row.slice(21,21+row[20]).get_string_from_ascii()
		if kind in ["building_civzone","building_stockpile"] or not terrain.known(at):
			continue
		var stage := row.decode_s16(16)
		var sub: int = gates.get(id,row.decode_s16(18)) if key>=0 else row.decode_s16(18)
		var parts: Array = products.parts.get(key,[])
		var finish := resolve_parts(row,parts,kind)
		var raw: Dictionary = terrain.materials.entries.get(finish.host,{})
		var slot_index: int = display.get(key,MAX_VISIBLE_ITEMS_PER_TILE)
		locations[at] = true
		var reusable: bool = key>=0 and kind not in ["building_door","building_hatch","building_statue","building_gear_assembly",
			"building_axle_horizontal","building_axle_vertical","building_windmill","building_workshop","building_furnace"]
		if reusable and assembled.has(key):
			var host: Array = assembled[key]
			structure.append_host(host[0],key)
			if not host[1].is_empty():
				obstacles.get_or_add(page,[]).append_array(host[1])
			continue
		var b := structure if key>=0 or products.mounted.has(key) else (base if slot_index<2 else outer)
		if reusable:
			b = Batch.new(brushes)
		else:
			b.host_key = key
		var pos := Vector3(at.x+span.x*.5,at.z,at.y+span.y*.5)
		b.offset = pos
		b.factor = .59 if stage<=0 else 1.0
		b.use_material(raw)
		b.craftsmanship = finish.craft
		b.textile = finish.textile
		b.textile_craft = finish.textile_craft
		b.textile_dye = finish.dye
		b.obstacles = null
		if key<0 and products.mounted.has(key):
			var parent: int = products.mounted[key]
			var slot: int = mounts.get(parent,0)
			mounts[parent] = slot+1
			mount_item(b,kind.trim_prefix("item_"),parent,slot,at)
			continue
		var count: int = item_counts.get(at,0)
		var sculpture := ""
		if kind=="building_statue" or (kind=="item_statue" and slot_index<MAX_VISIBLE_ITEMS_PER_TILE):
			var design := catalog.statue(key)
			if key>=0 or not statues.has(at):
				statues[at] = design
			sculpture = fixtures.mesh_key("statue",brushes.meshes,design)
			used[sculpture] = true
		if key<0:
			piles.get_or_add(at,[]).append(key)
			item_counts[at] = count+1
			if not details.has(at) and not count:
				objects[at] = kind
			if raw:
				var labels: Array = item_materials.get_or_add(at,[])
				if raw.label not in labels:
					labels.append(raw.label)
			if raw and kind in ["item_boulder","item_rock"]:
				b.layers = raw.natural
			item(b,kind.trim_prefix("item_"),slot_index,id,sculpture)
			continue
		kind = kind.trim_prefix("building_")
		var fitted_boxes := []
		if stage>0 and kind not in ["hatch","bridge","grate_floor","bars_floor","tradedepot","windmill"]:
			b.obstacles = fitted_boxes if reusable else obstacles.get_or_add(page,[])
		if stage>0 and (kind=="furnace" or (kind=="workshop" and sub in [5,6,19])):
			emitter_pages.get_or_add(page,[]).append(pos+Vector3(0,.45,-.30 if kind=="workshop" else 0))
		if kind in ["gear_assembly","axle_vertical","windmill"]:
			var hub := fixtures.mill_hub(at,Vector2i(span)) if kind=="windmill" else at
			fixtures.vertical_fittings(b,hub,drives,[])
		if sculpture:
			b.put(sculpture,Vector3.ZERO,fixtures.model_scale(brushes.meshes[sculpture]),1,0,1,0,facing(at,0))
		else:
			building(b,kind,span,row.decode_s16(14),sub,at,drives)
		var joint := {}
		if kind in ["door","hatch"]:
			joint = bind_joint(b,handles,page,id,kind,bool(sub&16))
		if not parts.is_empty():
			b.obstacles = null
			decorate(b,kind,at,parts,joint)
		if reusable:
			assembled[key] = [b,fitted_boxes]
			structure.append_host(b,key)
			if not fitted_boxes.is_empty():
				obstacles.get_or_add(page,[]).append_array(fitted_boxes)
	contents[page] = locations.keys()
	if prior_bounds!=obstacles.get(page,[]):
		obstacles_changed[page] = true
	if not used.is_empty():
		page_statues[page] = used
	if structure.buffers.is_empty() and base.buffers.is_empty() and outer.buffers.is_empty():
		Batch.retire(prior)
		stationary.erase(page)
		return
	var node := structure.make(prior,handles)
	node.set_meta(&"joint_revision",int(node.get_meta(&"joint_revision",0))+1)
	var payload: Array = node.get_meta(&"ray_batches")
	add_gate_occluders(page,node)
	for id in page_joints.get(page,[]):
		if not joints[id].shut:
			move_joint(joints[id],false)
	if not base.buffers.is_empty() or not outer.buffers.is_empty():
		loose[page] = base.make(old_base)
		payload.append_array(loose[page].get_meta(&"ray_batches"))
		if not old_base:
			node.add_child(loose[page])
		if not outer.buffers.is_empty():
			expanded[page] = outer.make(old_outer)
			payload.append_array(expanded[page].get_meta(&"ray_batches"))
			if not old_outer:
				expanded[page].visible = false
				loose[page].add_child(expanded[page])
		else:
			Batch.retire(old_outer)
		show_pile(page)
	else:
		Batch.retire(old_base)
	if not prior:
		root.add_child(node)
	node.visible = page.z>=low and page.z<=high and terrain.rooms.portals.admits(page)
	stationary[page] = node


# Resolve by use, independently of the order of installed components.
# A piece of bedding must never recolour a structural frame.
func resolve_parts(row: PackedByteArray, parts: Array, kind: String) -> Dictionary:
	var result := {"host":row.decode_u16(row.size()-2),"craft":0,"textile":0,"textile_craft":0,"dye":-1}
	var bedding := kind in ["building_bed","item_bed"]
	var textile_priority := -1
	var families: Dictionary = terrain.materials.entries
	for part in parts:
		var soft: bool = part.slot==3 or families.get(part.material,{}).get("family",-1) in [4,5]
		var craft := clampi(part.quality,0,7)+8*clampi(part.wear,0,3)
		var main: bool = part.slot==1 or (kind=="building_workshop" and part.slot==2)
		if main and not (bedding and soft):
			if part.material and part.slot==1:
				result.host = part.material
			result.craft = craft
		if not main and part.slot!=3:
			continue
		# Keep colour and wear attached to the selected piece. An installed
		# blanket wins over a cloth cover or a thread trim on the frame.
		var priority := 4 if part.slot==3 else (3 if soft else 0)
		var textile: int = part.material if soft else 0
		var textile_craft := craft
		var dye := -1
		for trim in part.trim:
			if trim.type==6 and trim.dye>=0:
				dye = trim.dye
			if trim.type not in [7,8] or families.get(trim.material,{}).get("family",-1) not in [4,5]:
				continue
			var rank := 2 if trim.type==8 else 1
			if rank>priority:
				priority = rank
				textile = trim.material
				textile_craft = clampi(trim.quality,0,7)+8*clampi(part.wear,0,3)
			if trim.dye>=0 and (priority==rank or trim.material==textile) and dye<0:
				dye = trim.dye
		if priority>textile_priority:
			textile_priority = priority
			result.textile = textile
			result.textile_craft = textile_craft
			result.dye = dye
	if bedding and families.get(result.host,{}).get("family",-1) in [4,5]:
		if not result.textile:
			result.textile = result.host
		result.host = 0
	return result


func mount_item(b, kind: String, parent: int, slot: int, at: Vector3i) -> void:
	var host: String = structures.get(parent,"")
	if object_rows.has(parent):
		var row: PackedByteArray = object_rows[parent]
		at = Vector3i(row.decode_s16(4),row.decode_s16(6),row.decode_s16(8))
		b.offset = Vector3((at.x+row.decode_s16(10)+1)*.5,at.z,(at.y+row.decode_s16(12)+1)*.5)
	var key: String = GOODS.get(kind,kind)
	if not brushes.meshes.has(key):
		if not GOODS.has(kind):
			return
		key = fixtures.mesh_key(key,brushes.meshes)
	if host=="building_bookcase" and slot<24:
		var turn := facing(at,0)
		var p := Vector3((slot%8-3.5)*.055,.10+(slot/8)*.161,.02)
		b.prop(key,p.rotated(Vector3.UP,turn*PI/2),Vector3(.052,.13,.14),turn)
	elif slot<4 and host in ["building_table","building_display_furniture","building_workshop","building_furnace"]:
		var height := TABLE_TOP if host=="building_table" else (.06 if host=="building_workshop" else .43)
		var p := Vector3((slot%2-.5)*.21,height,(slot/2-.5)*.16)
		if host=="building_workshop":
			p.z += .73
		elif host=="building_table":
			p = p.rotated(Vector3.UP,table_axis(at)*PI*.5)
		b.prop(key,p,Vector3(.19,.19,.15))


func decorate(b, kind: String, at: Vector3i, parts: Array, joint: Dictionary) -> void:
	var panel := Transform3D.IDENTITY
	var extent := Vector2(.27,.27)
	if kind=="door":
		var bounds := leaf_bounds()
		if not bounds.has_surface():
			return
		var center := bounds.get_center()
		center.z = bounds.end.z
		panel = b.fitted*Transform3D(Basis.IDENTITY,center)
		extent = Vector2(bounds.size.x*.78,bounds.size.y*.72)
	elif kind in ["table","bed","hatch"]:
		var bounds: AABB = brushes.meshes[kind].get_aabb()
		var base: Transform3D = joint.down if kind=="hatch" else b.fitted
		if kind=="hatch":
			base.origin -= b.offset
		panel = base*Transform3D(Basis(Vector3.RIGHT,-PI*.5),Vector3(bounds.get_center().x,bounds.end.y,bounds.get_center().z))
		extent = Vector2(bounds.size.x*.66,bounds.size.z*.67)
	elif kind in ["cabinet","box","slab"]:
		var turn := Basis(Vector3.UP,facing(at,0)*PI*.5)
		panel = Transform3D(turn,turn*Vector3(0,.31,.20))
		extent = Vector2(.19,.18)
	elif kind=="workshop":
		panel = Transform3D(Basis(Vector3.RIGHT,-PI*.5),Vector3(0,.06,.64))
	else:
		return
	for part in parts:
		if part.slot != (2 if kind=="workshop" else 1):
			continue
		var layer := 0
		for trim in part.trim:
			var design: Dictionary = catalog.images.get(trim.ref,{})
			if trim.type in [0,1,9] and design.is_empty():
				continue
			if trim.type>9 or trim.type==6 or (kind=="bed" and trim.type in [7,8]):
				continue
			var key := "inlay_%d_%d" % [trim.type,hash(design)]
			if not brushes.meshes.has(key):
				var mesh := Inlay.new().make_inlay(key,fixtures.material,trim.type,design)
				if not mesh:
					continue
				brushes.meshes[key] = mesh
				inlays[key] = true
			var size := extent*.22 if trim.type in [4,5] else extent
			var p := Vector3(0,0,.004+layer*.005)
			var raw: Dictionary = terrain.materials.entries.get(trim.material,{})
			b.use_material(raw)
			b.dye = trim.dye
			b.craftsmanship = clampi(trim.quality,0,7)+8*clampi(part.wear,0,3)
			var pose := Transform3D(panel.basis.scaled_local(Vector3(size.x,size.y,.22)),panel*p)
			if not joint.is_empty():
				pose.origin += b.offset
				var index: int = b.buffers[key].size()/16 if b.buffers.has(key) else 0
				joint.trim.append({"key":key,"slot":index,"fixed":pose})
				if not joint.shut:
					pose = joint.swing*pose
				pose.origin -= b.offset
			b.put_basis(key,pose.origin,pose.basis,1,0)
			layer += 1


func item(b, kind: String, count: int, id: int, sculpture := "") -> void:
	# All item types on a DF tile share the same display slots, including mixed piles.
	if count >= MAX_VISIBLE_ITEMS_PER_TILE:
		return
	var layer := floori(count / 2.0)
	var pos := Vector3((count%2-.5)*.46,layer*.19,0)
	match kind:
		"door","bed","chair","table","hatch_cover":
			b.prop("hatch" if kind=="hatch_cover" else kind,pos,Vector3(.42,.18,.42),id%4)
		"statue":
			if sculpture.is_empty():
				sculpture = fixtures.mesh_key("statue",b.brushes.meshes)
			b.put(sculpture, pos, Vector3.ONE*.25, 1, 0, 1, 0, id%4)
		"wood":
			b.prop("wood",pos,Vector3(.46,.19,.9))
		"boulder","rock","rough":
			var loc := Vector3((count%2-.5)*.46, floori(count/4.0)*.33, (floori(count/2.0)%2-.5)*.46)
			var key := "pebbles" if kind=="rough" else "stone"
			b.prop(key,loc,Vector3(.46,.33,.46),id%4,6 if key=="stone" and not b.finish_id else 0)
		"barrel","bin","box","bag","goblet","seeds","cloth","anvil":
			var key := "crate" if kind in ["bin","box"] else kind
			if kind=="box" and terrain.materials.entries.get(b.finish_id,{}).get("family",-1) in [4,5]:
				key = "bag"
			var small := kind in ["goblet","seeds"]
			var side := .21 if small else .41
			pos.z = (floori(count/2.0)%2-.5)*.43
			pos.y = floori(count/4.0)*.32
			b.prop(key,pos,Vector3(side,.22 if small else .42,side),id%4)
		"gem", "smallgem":
			b.prop("pebbles", pos, Vector3(.19,.15,.21), id % 4)
		"branch":
			b.prop("wood", pos, Vector3(.23,.12,.52), id % 4)
		"backpack", "powder_misc":
			b.prop("bag", pos, Vector3(.26,.19,.27), id % 4)
		"pants", "skin_tanned", "gloves":
			b.prop("cloth", pos, Vector3(.26,.17,.31), id % 4)
		_:
			if GOODS.has(kind):
				var key: String = fixtures.mesh_key(GOODS[kind], brushes.meshes)
				b.prop(key, pos, Vector3(.32,.18,.32), id % 4)


func prop(b,key:String,limit:Vector3,turn:=0,center:=Vector3.ZERO,state:=0) -> void:
	# The platform or wagon bed already uses part of the storey's clearance.
	limit.y = minf(limit.y, MAX_HEIGHT - center.y)
	var keep_width := key in ["door","table","chair"]
	if key in ["table","bed","chair"] and b.finish_id:
		var raw: Dictionary = terrain.materials.entries.get(b.finish_id,{})
		if raw.get("family",1)!=1:
			key += "_carved"
	b.prop(key,center,limit,turn,6 if key == "stone" and not b.finish_id else state,keep_width)


func workshop(b,sub:int,span:Vector2) -> void:
	b.put("floor",Vector3.ZERO,Vector3(span.x-.04,.06,span.y-.04),M.PAVING,M.BRICK)
	var station: String = {
		0:"saw", 5:"forge", 6:"forge", 12:"rack", 15:"distillery",
		16:"loom", 17:"mill", 19:"oven", 22:"mill"
	}.get(sub,"bench")
	if minf(span.x,span.y) < 2:
		prop(b,station,Vector3(span.x-.08,MAX_HEIGHT,span.y-.08),0,Vector3(0,.06,0))
		return
	prop(b,station,Vector3(span.x-.38,MAX_HEIGHT,span.y-.9),0,Vector3(0,.06,-.36))


func wall_at(x: int, y: int, z: int) -> bool:
	if not terrain:
		return false
	var id: int = terrain.get_cell(x, y, z) & 65535
	return id < brushes.tiles.size() and brushes.tiles[id][0] == "WALL"


func table_axis(at: Vector3i) -> int:
	var score := 0
	for d: Vector3i in [Vector3i.RIGHT,Vector3i.DOWN,Vector3i.LEFT,Vector3i.UP]:
		var neighbour: String = objects.get(at+d,"")
		var axis := 1 if d.x else -1
		if neighbour=="building_chair":
			score += axis
		elif neighbour=="building_table":
			score -= 2*axis
	return int(score>0)


func facing(at: Vector3i, preferred: int) -> int:
	# Door fronts should face into the room. The stream carries no furniture yaw.
	var best := preferred
	var score := -10
	for i in 4:
		var turn := (preferred+i)%4
		var d: Vector3i = [Vector3i(0,1,0), Vector3i(1,0,0), Vector3i(0,-1,0), Vector3i(-1,0,0)][turn]
		var front := at+d
		var back := at-d
		var value := int(wall_at(back.x,back.y,back.z))*2 - int(wall_at(front.x,front.y,front.z))*4
		value -= int(details.has(front))
		if value > score:
			score = value
			best = turn
	return best


func building(b, kind: String, span: Vector2, mat: int, sub: int, at: Vector3i, drives := {}) -> void:
	match kind:
		"gear_assembly","axle_horizontal":
			fixtures.place(b,kind,span,mat,0,at,drives)
		"bed":
			prop(b,"bed",Vector3(.97,MAX_HEIGHT,.97),facing(at,1))
		"door","floodgate","grate_wall","bars_vertical":
			var turn := int(wall_at(at.x, at.y - 1, at.z) and wall_at(at.x, at.y + 1, at.z))
			if kind=="door":
				# The fitted frame is narrower than the DF doorway. Return the jamb into the rock.
				for side in [-1,1]:
					var offset := Vector3(.445*side,0,0).rotated(Vector3.UP,turn*PI/2)
					b.put("post",offset,Vector3(.17,MAX_HEIGHT,.28),M.MASONRY,M.MASONRY,1,0,turn,0xc0 if side > 0 else 0x30)
				# The tour uses the current door state for the leaf collider.
				b.obstacles = null
				prop(b,"door",Vector3(.722,.68,.32),turn)
			else:
				fixtures.place(b,kind,span,mat,turn)
		"hatch":
			Stairs.hatch(b, (sub & 16) != 0, MAX_HEIGHT)
		"table":
			# Seat the feet through the slab relief without lowering the
			# surface used by mounted items and the fitted inlay transform.
			prop(b,"table",Vector3(.63,TABLE_TOP+FOOT_INSET,.47),table_axis(at),Vector3.DOWN*FOOT_INSET)
		"chair":
			var turn := facing(at,0)
			for i in 4:
				var dir := Vector3(0,0,1).rotated(Vector3.UP,i*PI/2).round()
				if objects.get(at+Vector3i(int(dir.x),int(dir.z),0))=="building_table":
					turn=i
					break
			prop(b,"chair",Vector3(.22,.42,.22),turn,Vector3.DOWN*FOOT_INSET)
		"well":
			prop(b,"well",Vector3(.97,MAX_HEIGHT,.97))
		"workshop":
			workshop(b,sub,span)
		"furnace":
			prop(b,"kiln",Vector3(span.x,MAX_HEIGHT,span.y))
		"tradedepot","wagon":
			fixtures.place(b,kind,span,mat)
		"road_paved","road_dirt":
			b.put("floor",Vector3.ZERO,Vector3(span.x,.05,span.y),M.PAVING if kind=="road_paved" else M.DIRT)
		"window_glass","window_gemstone":
			var turn := int(wall_at(at.x, at.y-1, at.z) and wall_at(at.x, at.y+1, at.z))
			b.put("window",Vector3.ZERO,Vector3(1,MAX_HEIGHT,.3),M.CASTLE,M.MASONRY,1,0,turn)
			b.obstacles = null
			b.dye = -1
			b.put("glazing",Vector3.UP*(MAX_HEIGHT*.5),Vector3(1,MAX_HEIGHT,1),0,0,1,int(kind=="window_gemstone"),turn)
		"box","cabinet","bookcase","nest_box","slab","statue","archerytarget","weaponrack":
			fixtures.place(b,kind,span,mat,facing(at,2 if kind=="nest_box" else 0))
		_:
			fixtures.place(b,kind,span,mat)
