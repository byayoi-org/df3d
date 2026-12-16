extends RefCounted

const Fixtures = preload("res://scripts/fixture_catalog.gd")

const Fixture = preload("res://scripts/fixture_state.gd")

const Workstations = preload("res://scripts/buildings/workstations.gd")
const Stockpile = preload("res://scripts/stockpile.gd")
const Products = preload("res://scripts/products.gd")
const Inlay = preload("res://scripts/buildings/inlay.gd")
var products := Products.new()
var pages := {}
var domains := {}
var owner_index := {}
var contacts := {}
var contact_index := {}
var selection_boxes := {}
var resting := {}
var mounted_at := {}
var updated := {}
var queued := {}
var schedule: Array[Vector3i] = []
var reschedule := false
var schedule_center := Vector3.INF
var urgent := {}
var staged := {}
var structures := {}
var indexed := false
var geometry_revision := 0
var fixtures_changed := false
var pending_index := {}
var drives := {}
var contents := {}
var piles := {}
var page_statues := {}
var inlays := {}
var pending_inlays := {}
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
const GOODS := {
	"food":"loose_meal","cheese":"loose_cheese","egg":"loose_egg","meat":"loose_meat",
	"fish_raw":"loose_fish","fish":"loose_fillet","plate":"loose_plate",
	"book": "loose_book", "sheet": "loose_sheet", "jug": "loose_jug", "drink": "loose_jar",
	"vessel": "loose_jar", "liquid_misc": "loose_jar", "flask": "loose_flask", "bottle": "loose_bottle",
	"bucket": "loose_bucket", "bar": "loose_ingot", "blocks": "loose_block", "coin": "loose_coin",
	"thread": "loose_thread", "ring": "loose_ring", "earring": "loose_earring", "bracelet": "loose_bracelet",
	"gem":"loose_gem", "smallgem":"loose_gem", "rough":"loose_rough", "branch":"loose_branch",
	"backpack":"loose_backpack","powder_misc":"loose_powder","pants":"loose_pants",
	"skin_tanned":"loose_hide","gloves":"loose_gloves","floodgate":"floodgate",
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
var building_count := 0
var item_count := 0
var home := Vector3.ZERO
var low := 0
var high := 0


func clear() -> void:
	for page: Vector3i in staged.keys():
		cancel_page(page)
	if brushes:
		brushes.resident.jobs.cancel_all()
		brushes.bevels.pending.clear()
		brushes.resident.pending.clear()
	fixtures.awaiting.clear()
	for n in root.get_children():
		n.visible = false
		n.queue_free()
	actors.clear()
	object_rows = {}
	pending_index = {}
	assembled.clear()
	products = Products.new()
	pages = {}
	domains = {}
	owner_index = {}
	contacts.clear()
	contact_index.clear()
	selection_boxes.clear()
	resting.clear()
	mounted_at.clear()
	updated.clear()
	queued.clear()
	schedule.clear()
	urgent.clear()
	structures = {}
	contents.clear()
	piles.clear()
	page_statues.clear()
	for key in inlays:
		brushes.meshes.erase(key)
	inlays.clear()
	pending_inlays.clear()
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
	home = Vector3.ZERO
	building_count = 0
	item_count = 0


func owners(page: Vector3i) -> Array:
	var affected := [page]
	if owner_index.has(page):
		affected.append_array(owner_index[page].keys())
	return affected


func page_visible(page: Vector3i) -> bool:
	if page.z<low or page.z>high:
		return false
	if terrain.published(page) and terrain.rooms.portals.admits(page):
		return true
	for area in domains.get(page,{}):
		if terrain.published(area) and terrain.rooms.portals.admits(area):
			return true
	return false


func revise_domain(cell: Vector3i) -> void:
	for page in owners(cell):
		if stationary.has(page):
			stationary[page].visible = page_visible(page)


func coverage_changed(block: Vector3i) -> void:
	for q in 4:
		revise_domain(Vector3i(2*block.x+(q&1),2*block.y+(q>>1),block.z))


func revealed(at: Vector3i, span: Vector2) -> bool:
	for y in int(span.y):
		for x in int(span.x):
			if not terrain.known(at+Vector3i(x,y,0)):
				return false
	return true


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
			var placed := false
			for layer: Array in selection_boxes.get(page,[]):
				if layer[1].has(id):
					placed = true
					break
			if not placed:
				enqueue_page(page)
	var moving: bool = generation!=room_generation or pile_anchor.distance_squared_to(point)>=.25 or selected!=pile_selection
	if not moving and portal_revision==rooms.portals.revision:
		return
	if portal_revision!=rooms.portals.revision:
		if rooms.portals.all_changed:
			for page: Vector3i in stationary:
				stationary[page].visible = page_visible(page)
		else:
			for page: Vector3i in rooms.portals.changed:
				revise_domain(page)
		portal_revision = rooms.portals.revision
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
		stationary[page].visible = page_visible(page)
	for actor in actors.values():
		actor.node.visible = actor.target.y >= lo and actor.target.y <= hi


func receive_profiles(data: PackedByteArray) -> void:
	looks = Appearance.snapshot(data, looks, catalog)
	carried.clear()
	for id in looks:
		for garment in looks[id].get("worn",[]):
			carried[garment.id] = id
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
		a = {"gait":preload("res://scripts/gait.gd").new(),"node": figure, "dwarf": native_race, "race": token, "profession": profession, "look": look}
		actors[id] = a
	a.profession = profession
	a.target = pos
	a.node.visible = pos.y >= low and pos.y <= high
	a.row = data.slice(off, off + 16)


func move(dt: float, eye: Vector3, walking: bool, eye_height: float, viewer) -> void:
	var camera: Camera3D = viewer.camera
	var pixels := camera.get_viewport().get_visible_rect().size.y*camera.get_viewport().scaling_3d_scale
	var focal := pixels/(2.*tan(deg_to_rad(camera.fov)*.5))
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
		actor.casting = actor.target.y>=low and actor.target.y<=high and terrain.known(at) and terrain.published(terrain.rooms.page_key(at))
		node.visible = actor.casting and (
			not walking or (distance>.22 and (not terrain.rooms.enclosed or terrain.rooms.reached.has(at))))
		var locked: bool = viewer.tracked.get("unit",-1)==actor.row.decode_s32(0) or viewer.selected==at
		var near: bool = locked or distance<7.
		if actor.get("locked",false)!=locked:
			actor.locked = locked
			if node.get_child_count():
				for instance in node.get_child(0).get_children():
					if instance is GeometryInstance3D:
						instance.lod_bias = 128. if locked else 1.
		if actor.dwarf or actor.race in HUMANOIDS:
			var occupant: int = actor.row.decode_s32(0)
			var furniture: Array = resting.get(terrain.rooms.page_key(at),{}).get(occupant,[])
			if not furniture.is_empty() and (details.get(at,[-1])[0]!=furniture[0] or occupant not in products.uses.get(furniture[0],{}).get("users",[])):
				furniture = []
			if brushes.resident.supported_pose(actor,furniture):
				continue
		if not actor.casting or (not near and distance>12. and (not node.visible or not viewer.camera.is_position_in_frustum(node.position+Vector3.UP*.29))):
			continue
		if actor.race=="EQUIPMENT_WAGON":
			continue
		var travelled := Vector2(node.position.x-previous.x,node.position.z-previous.z).length() if delta.length_squared()<=9 else 0.
		var person: bool = actor.dwarf or actor.race in HUMANOIDS
		var density := focal/maxf(.1,distance) if camera.projection==Camera3D.PROJECTION_PERSPECTIVE else pixels/maxf(.01,camera.size)
		var rate := density*travelled/maxf(dt,.001)
		var interval := 0. if near or density>155. else clampf(2.5/maxf(1.,rate),.028,.125)
		actor.gait.advance(actor,terrain,travelled,dt,interval,person,brushes.resident if person else animals)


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
			brushes.prototypes.retire_model(key)
	statue_meshes = used


func page_for(data: PackedByteArray) -> Vector3i:
	return Vector3i(data.decode_s16(4)>>3,data.decode_s16(6)>>3,data.decode_s16(8))


func mark(page: Vector3i) -> void:
	terrain.affect(page,terrain.Effect.INSTANCE)
	updated[page] = true
	objects_dirty = true


func terrain_changed(block: Vector3i, withdraw: bool) -> void:
	for i in 4:
		var page := Vector3i(block.x*2+(i&1),block.y*2+(i>>1),block.z)
		var effect: int = terrain.effects.get(page,0)
		if not (effect&(terrain.Effect.OCCUPANCY|terrain.Effect.REVEAL|terrain.Effect.INSTANCE)):
			continue
		for owner in owners(page):
			if pages.has(owner):
				for key in pages[owner]:
					assembled.erase(key)
				if withdraw:
					urgent[owner] = true
				mark(owner)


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
		if id<0 and object_rows.has(id):
			urgent[page_for(object_rows[id])] = true
		assembled.erase(id)
		if object_rows.has(id):
			mark(page_for(object_rows[id]))


func receive_objects(change: Dictionary) -> void:
	if change.replace:
		assembled.clear()
	for id in change.removed:
		gates.erase(id)
	for id in change.altered:
		assembled.erase(id)
	for page in change.retired:
		urgent[page] = true
		mark(page)
	for page in change.touched:
		mark(page)
	object_rows = change.rows
	pages = change.pages
	structures = change.structures
	if not change.index.is_empty():
		pending_index = change.index
		indexed = false
	objects_dirty = true


func fixture_at(at: Vector3i) -> String:
	if not details.has(at) or details[at][1]<=0:
		return ""
	var kind: String = objects[at]
	if kind!="building_bridge" and kind not in Fixture.SLIDING:
		return kind
	var row: PackedByteArray = object_rows[details[at][0]]
	var cell := Vector2i(at.x-row.decode_s16(4),at.y-row.decode_s16(6))
	var size := Vector2i(row.decode_s16(10)-row.decode_s16(4)+1,row.decode_s16(12)-row.decode_s16(6)+1)
	return kind if Fixture.occupies(kind,details[at][2],cell,size) else ""


func gate_span(id: int, at: Vector3i) -> Vector2i:
	if not object_rows.has(id):
		return Vector2i.ONE
	var row: PackedByteArray = object_rows[id]
	return Vector2i(row.decode_s16(10)-at.x+1,row.decode_s16(12)-at.y+1).max(Vector2i.ONE)


func receive_gates(data: PackedByteArray) -> void:
	for off in range(0,data.size(),12):
		var id := data.decode_s32(off)
		var at := Vector3i(data.decode_s16(off+4),data.decode_s16(off+6),data.decode_s16(off+8))
		var state := data.decode_s16(off+10)
		var was: int = gates.get(id,-1)
		gates[id] = state
		var kind: String = structures.get(id,"")
		var leaves := kind in ["building_door","building_hatch"]
		var mask := 16 if leaves else (0x701 if kind=="building_bridge" else 1)
		var moved := was<0 or ((was^state)&mask)!=0
		var span := gate_span(id,at)
		for y in span.y:
			for x in span.x:
				var p := at+Vector3i(x,y,0)
				if not details.has(p) or details[p][0]!=id:
					continue
				details[p][2] = state
				if moved:
					terrain.rooms.fixture_changed(p,self)
					terrain.affect(Vector3i(p.x>>3,p.y>>3,p.z),terrain.Effect.JOINT|terrain.Effect.MEDIUM|terrain.Effect.LAMP)
		if not moved:
			continue
		if staged.has(Vector3i(at.x>>3,at.y>>3,at.z)):
			cancel_page(Vector3i(at.x>>3,at.y>>3,at.z))
		if leaves and joints.has(id):
			move_joint(joints[id],bool(state&16))
		else:
			assembled.erase(id)
			var gate_page := Vector3i(at.x>>3,at.y>>3,at.z)
			urgent[gate_page] = true
			mark(gate_page)
		geometry_revision += 1


# Positions are recorded as assembled. No transform or custom data ever
# needs to be downloaded from the renderer when a gate changes state.
func bind_joint(b, handles: Dictionary, page: Vector3i, kind: String, shut: bool) -> Dictionary:
	var leaf_key: String = b.variant_key if kind=="door" else kind
	var values: PackedFloat32Array = b.buffers[leaf_key]
	var n := values.size()
	var part := {"page":page,"kind":kind,"mesh":leaf_key,"buffers":handles,"index":(n>>4)-1,"trim":[],"shut":shut,
		"data":Color(values[n-4],values[n-3],values[n-2],values[n-1]),"origin":b.offset}
	if kind=="door":
		var frame: Transform3D = b.fitted
		frame.origin += b.offset
		var rot := Basis(Vector3.UP,-PI*.5)
		var door_anchors: Dictionary = brushes.prototypes.directory[leaf_key].anchors
		var pivot := Vector3(door_anchors.mount[0],door_anchors.mount[1],door_anchors.mount[2])/3.2
		var swing := Transform3D(rot,pivot-rot*pivot)
		part.swing = frame*swing*frame.affine_inverse()
		part.frame = frame
	else:
		var base := Transform3D(Basis.IDENTITY,b.offset)
		part.up = base*Stairs.hatch_pose(brushes,false,MAX_HEIGHT)
		part.down = base*Stairs.hatch_pose(brushes,true,MAX_HEIGHT)
		part.swing = part.up*part.down.affine_inverse()
	return part


func move_joint(part: Dictionary, closed: bool) -> void:
	if stationary.has(part.page):
		var host: Node3D = stationary[part.page]
		host.set_meta(&"joint_revision",int(host.get_meta(&"joint_revision",0))+1)
	var mesh: MultiMesh = part.buffers[part.mesh]
	part.shut = closed
	var pose: Transform3D = part.frame if part.kind=="door" else part.down
	if not closed:
		pose = part.swing*pose
	brushes.prototypes.articulate(mesh,part.index,pose)
	for mount in part.trim:
		var attached: MultiMesh = part.buffers[mount.key]
		var transform: Transform3D = mount.fixed if closed else part.swing*mount.fixed
		brushes.prototypes.articulate(attached,mount.slot,transform)
	if part.has("occluder"):
		part.occluder.visible = closed


func leaf_bounds(part: Dictionary) -> AABB:
	return brushes.prototypes.bounds(part.mesh)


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
			bounds.append(pose*leaf_bounds(part))
		else:
			var pose: Transform3D = part.down if part.shut else part.up
			bounds.append(pose*brushes.prototypes.bounds("hatch"))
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
			var leaf := leaf_bounds(part)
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
	for at in previous:
		objects.erase(at)
	if not pending_index.is_empty():
		domains = pending_index.domains
		owner_index = pending_index.references
		drives = pending_index.drives
		home = pending_index.home
		for at in pending_index.cells:
			var info: Array = pending_index.cells[at]
			var id: int = info[0]
			objects[at] = structures[id]
			details[at] = [id,info[1],gates.get(id,info[2])]
			var material: Dictionary = terrain.materials.entries.get(info[3],{})
			if material:
				building_materials[at] = material.label
			if objects[at] in Fixtures.GLASS:
				terrain.rooms.fixture_changed(at,self)
	terrain.venues.replace(objects,details,terrain)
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
		cancel_page(page)
		if not pages.has(page):
			queued.erase(page)
			withdraw_page(page)
			continue
		if urgent.has(page):
			# Remove stale render, collision, selection and projection ownership
			# now. The new instances are scheduled outside the batch callback.
			withdraw_page(page)
		queued[page] = true
		reschedule = true
	updated.clear()
	urgent.clear()
	update_indices()


func update_indices() -> void:
	var used := {}
	for keys in page_statues.values():
		used.merge(keys)
	for draft in staged.values():
		used.merge(draft.used)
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
		var primary: bool = page_distance(page)<16. or terrain.landing_pages.has(Vector3i(page.x>>1,page.y>>1,page.z))
		if not build_page(page,primary,deadline):
			schedule.append(page)
			break
		queued.erase(page)
		count += 1
		if Time.get_ticks_usec()>=deadline:
			break
	if count:
		update_indices()
	return count


func occupancy(page: Vector3i) -> void:
	obstacles_changed[page] = true
	var bytes := PackedInt32Array([page.x,page.y,page.z]).to_byte_array()
	var values := PackedVector3Array()
	for bounds: AABB in obstacles.get(page,[]):
		values.append(bounds.position)
		values.append(bounds.end)
	bytes.append_array(values.to_byte_array())
	preload("res://scripts/scene_compiler.gd").submit(&"occupy",bytes)


func place_contacts(owner: Vector3i, boxes: Array) -> void:
	var affected := {}
	for cell in contacts.get(owner,{}):
		contact_index[cell].erase(owner)
		affected[cell] = true
	contacts.erase(owner)
	for bounds: AABB in boxes:
		for y in range(floori(bounds.position.z)>>3,(floori(bounds.end.z)>>3)+1):
			for x in range(floori(bounds.position.x)>>3,(floori(bounds.end.x)>>3)+1):
				var cell := Vector3i(x,y,owner.z)
				affected[cell] = true
				contacts.get_or_add(owner,{})[cell] = true
				contact_index.get_or_add(cell,{}).get_or_add(owner,[]).append(bounds)
	for cell: Vector3i in affected:
		var pending := []
		for group in contact_index[cell].values():
			pending.append_array(group)
		if pending==obstacles.get(cell,[]):
			continue
		if pending.is_empty():
			obstacles.erase(cell)
			contact_index.erase(cell)
		else:
			obstacles[cell] = pending
		occupancy(cell)
		if cell!=owner and pages.has(cell):
			enqueue_page(cell)


func select_bounds(cell: Vector3i, origin: Vector3, ray: Vector3, result: Dictionary) -> void:
	for page in owners(cell):
		if not selection_boxes.has(page) or not stationary.has(page) or not stationary[page].visible:
			continue
		for layer: Array in selection_boxes[page]:
			if not layer[0].is_visible_in_tree():
				continue
			for host in layer[1]:
				if joints.has(host) or not object_rows.has(host):
					continue
				for box: AABB in layer[1][host]:
					var point = box.intersects_ray(origin,ray)
					if point==null:
						continue
					var gap := origin.distance_squared_to(point)
					if gap>=result.distance:
						continue
					var row: PackedByteArray = object_rows[host]
					var at := Vector3i(clampi(floori(point.x),row.decode_s16(4),row.decode_s16(10)),
						clampi(floori(point.z),row.decode_s16(6),row.decode_s16(12)),row.decode_s16(8))
					if not terrain.known(at):
						continue
					result.distance = gap
					result.host = host
					result.cell = at


func enqueue_page(page: Vector3i) -> void:
	cancel_page(page)
	queued[page] = true
	reschedule = true


func cancel_page(page: Vector3i) -> void:
	if staged.has(page):
		for batch: Batch in staged[page].batches:
			batch.abort_upload()
		staged.erase(page)


func clear_page(page: Vector3i) -> void:
	resting.erase(page)
	selection_boxes.erase(page)
	for id in page_joints.get(page,[]):
		if not joints.has(id) or joints[id].page!=page:
			continue
		if joints[id].has("occluder"):
			Batch.retire(joints[id].occluder)
		joints.erase(id)
	page_joints.erase(page)
	for at in contents.get(page,[]):
		if not details.has(at):
			objects.erase(at)
		mounted_at.erase(at)
		item_counts.erase(at)
		item_materials.erase(at)
		statues.erase(at)
		piles.erase(at)
	contents.erase(page)
	page_statues.erase(page)
	loose.erase(page)
	expanded.erase(page)


func withdraw_page(page: Vector3i) -> void:
	clear_page(page)
	place_contacts(page,[])
	geometry_revision += 1
	Batch.retire(stationary.get(page))
	stationary.erase(page)


func begin_page(page: Vector3i) -> Dictionary:
	var draft := {"items":{},"mounted_at":{},"item_counts":{},"item_materials":{},"statues":{},"piles":{},
		"handles":{},"joints":{}}
	draft.batches = [Batch.new(brushes),Batch.new(brushes),Batch.new(brushes)]
	draft.footprints = []
	draft.locations = {}
	draft.used = {}
	draft.mounts = {}
	draft.supports = {}
	draft.surfaces = {}
	draft.cursor = 0
	var keys: Array = pages[page].keys()
	keys.sort()
	var structures := []
	var mounted := []
	var primary := []
	var extra := []
	var groups := {}
	for key: int in keys:
		if key>=0:
			structures.append(key)
		elif products.mounted.has(key):
			mounted.append(key)
		elif key!=selected_item:
			var data: PackedByteArray = object_rows[key]
			var cell := Vector2i(data.decode_s16(4),data.decode_s16(6))
			var group := [cell,data.slice(21,21+data[20]).get_string_from_ascii(),data.decode_u16(data.size()-2)]
			if groups.has(group):
				extra.append(key)
			else:
				primary.append(key)
				groups[group] = true
	if selected_item<0 and pages[page].has(selected_item) and not products.mounted.has(selected_item):
		primary.push_front(selected_item)
	draft.order = structures+mounted+primary+extra
	draft.extents = {}
	draft.exclusions = []
	draft.floor_ready = false
	return draft


func assemble_page(page: Vector3i, draft: Dictionary, deadline: int) -> bool:
	var structure: Batch = draft.batches[0]
	var base: Batch = draft.batches[1]
	var outer: Batch = draft.batches[2]
	var footprints: Array = draft.footprints
	var locations: Dictionary = draft.locations
	var mounts: Dictionary = draft.mounts
	var supports: Dictionary = draft.supports
	var surfaces: Dictionary = draft.surfaces
	var used: Dictionary = draft.used
	var started: int = draft.cursor
	while draft.cursor<draft.order.size():
		if draft.cursor>started and (draft.cursor-started>=32 or Time.get_ticks_usec()>=deadline):
			return false
		var key: int = draft.order[draft.cursor]
		draft.cursor += 1
		var row: PackedByteArray = object_rows[key]
		var id := row.decode_s32(0)
		var at := Vector3i(row.decode_s16(4),row.decode_s16(6),page.z)
		var span := Vector2(row.decode_s16(10)-at.x+1,row.decode_s16(12)-at.y+1)
		var kind := row.slice(21,21+row[20]).get_string_from_ascii()
		if kind in ["building_civzone","building_stockpile"] or not revealed(at,span):
			continue
		var stage := row.decode_s16(16)
		var sub: int = gates.get(id,0 if kind=="building_bridge" else row.decode_s16(18)) if key>=0 else row.decode_s16(18)
		if key>=0 and stage>0 and ((kind in Fixture.SLIDING and not sub&1) or (kind=="building_bridge" and sub&1 and sub>>8==0)):
			continue
		var parts: Array = products.parts.get(key,[])
		var finish := resolve_parts(row,parts,kind)
		var raw: Dictionary = terrain.materials.entries.get(finish.host,{})
		locations[at] = true
		var reusable: bool = key>=0 and kind not in ["building_door","building_hatch","building_statue","building_gear_assembly",
			"building_axle_horizontal","building_axle_vertical","building_windmill","building_workshop","building_furnace"]
		if reusable and assembled.has(key):
			var host: Array = assembled[key]
			structure.append_host(host[0],key)
			structure.bearings.merge(host[0].bearings,true)
			if not host[1].is_empty():
				footprints.append_array(host[1])
			continue
		var b := structure if key>=0 or products.mounted.has(key) else base
		if reusable:
			b = Batch.new(brushes)
		b.host_key = key
		b.suite = terrain.venues.suite(at) if key>=0 else null
		var pos := Vector3(at.x+span.x*.5,at.z,at.y+span.y*.5)
		b.offset = pos
		b.factor = .59 if stage<=0 else 1.0
		b.use_material(raw)
		b.craftsmanship = finish.craft
		b.occupied = products.uses.has(key) and not products.uses[key].users.is_empty()
		b.motif = hash(parts)
		b.textile = finish.textile
		b.textile_craft = finish.textile_craft
		b.textile_dye = finish.dye
		b.obstacles = null
		if key<0 and products.mounted.has(key):
			var parent: int = products.mounted[key]
			var slot: int = mounts.get(parent,0)
			mounts[parent] = slot+1
			draft.mounted_at.get_or_add(at,[]).append(key)
			mount_item(b,kind.trim_prefix("item_"),parent,slot,at,supports)
			continue
		var count: int = draft.item_counts.get(at,0)
		var sculpture := ""
		if kind in ["building_statue","item_statue"]:
			var design := catalog.statue(key)
			if key>=0 or not draft.statues.has(at):
				draft.statues[at] = design
			sculpture = fixtures.mesh_key("statue",brushes.prototypes.directory,design)
			used[sculpture] = true
			if not brushes.prototypes.directory.has(sculpture):
				fixtures.request_statue(sculpture,design,page,self)
				if key<0:
					draft.piles.get_or_add(at,[]).append(key)
					draft.item_counts[at] = count+1
				continue
		if key<0:
			draft.piles.get_or_add(at,[]).append(key)
			draft.item_counts[at] = count+1
			if not details.has(at) and not count:
				draft.items[at] = kind
			if raw:
				var labels: Array = draft.item_materials.get_or_add(at,[])
				if raw.label not in labels:
					labels.append(raw.label)
			if raw and kind in ["item_boulder","item_rock"]:
				b.layers = raw.natural
			if not draft.floor_ready:
				draft.exclusions.append_array(footprints)
				var neighbors: Dictionary = contact_index.get(page,{})
				for owner in neighbors:
					if owner!=page:
						draft.exclusions.append_array(neighbors[owner])
				for fixture in supports.values():
					for placed in fixture.occupied:
						draft.exclusions.append(AABB(fixture.origin+placed[0].position,placed[0].size))
				draft.floor_ready = true
			if not surfaces.has(at):
				surfaces[at] = Stockpile.new()
				surfaces[at].bind(terrain,at,at,pos,[],draft.exclusions)
			item(base,outer,kind.trim_prefix("item_"),surfaces[at],id,sculpture,draft.extents)
			continue
		kind = kind.trim_prefix("building_")
		var fitted_boxes := []
		if stage>0 and kind not in ["hatch","bridge","grate_floor","bars_floor","tradedepot","windmill"]:
			b.obstacles = fitted_boxes if reusable else footprints
		if kind in ["gear_assembly","axle_vertical","windmill"]:
			var hub := Buildings.mill_hub(at,Vector2i(span)) if kind=="windmill" else at
			fixtures.vertical_fittings(b,hub,drives,[])
		if sculpture:
			b.put(sculpture,Vector3.ZERO,fixtures.model_scale(sculpture,brushes.prototypes.bounds(sculpture)),1,0,1,0,facing(at,0))
		else:
			building(b,kind,span,row.decode_s16(14),sub,at)
		var joint := {}
		if kind in ["door","hatch"]:
			joint = bind_joint(b,draft.handles,page,kind,bool(sub&16))
			draft.joints[id] = joint
		if not parts.is_empty():
			b.obstacles = null
			decorate(b,kind,at,parts,joint,span)
		if reusable:
			assembled[key] = [b,fitted_boxes]
			structure.append_host(b,key)
			structure.bearings.merge(b.bearings,true)
			if not fitted_boxes.is_empty():
				footprints.append_array(fitted_boxes)
	draft.locations = locations.keys()
	draft.footprints = footprints
	draft.used = used
	draft.batches = [structure,base,outer]
	var cost := Vector2i.ZERO
	if not structure.buffers.is_empty() or not base.buffers.is_empty() or not outer.buffers.is_empty():
		cost += structure.plan_upload(stationary.get(page),true)
		if not base.buffers.is_empty() or not outer.buffers.is_empty():
			cost += base.plan_upload(loose.get(page),false)
			if not outer.buffers.is_empty():
				cost += outer.plan_upload(expanded.get(page),false)
	draft.cost = cost
	draft.split = cost.x>256*1024
	return true


func build_page(page: Vector3i, primary: bool, deadline := 0) -> bool:
	if not staged.has(page):
		staged[page] = begin_page(page)
	var draft: Dictionary = staged[page]
	if not draft.has("cost") and not assemble_page(page,draft,deadline):
		return false
	if deadline>0 and Time.get_ticks_usec()>=deadline:
		return false
	if draft.split:
		if deadline==0:
			return false
		draft.cost = Vector2i.ZERO
		for batch: Batch in draft.batches:
			if not batch.stage_ranges(terrain.budget,0 if primary else 2,primary,deadline):
				return false
			draft.cost += batch.cost
	if not terrain.budget.reserve(draft.cost.x,draft.cost.y,0 if primary else 2,primary):
		return false
	staged.erase(page)
	var prior: Node3D = stationary.get(page)
	var old_base: Node3D = loose.get(page)
	var old_outer: Node3D = expanded.get(page)
	clear_page(page)
	contents[page] = draft.locations
	place_contacts(page,draft.footprints)
	objects.merge(draft.items,true)
	mounted_at.merge(draft.mounted_at,true)
	item_counts.merge(draft.item_counts,true)
	item_materials.merge(draft.item_materials,true)
	statues.merge(draft.statues,true)
	piles.merge(draft.piles,true)
	if not draft.used.is_empty():
		page_statues[page] = draft.used
	var structure: Batch = draft.batches[0]
	var base: Batch = draft.batches[1]
	var outer: Batch = draft.batches[2]
	geometry_revision += 1
	if not structure.target:
		Batch.retire(prior)
		stationary.erase(page)
		return true
	var handles: Dictionary = draft.handles
	joints.merge(draft.joints,true)
	page_joints[page] = draft.joints.keys()
	for host in structure.bearings:
		if structures.get(host) not in ["building_bed","building_chair"]:
			continue
		for user in products.uses.get(host,{}).get("users",[]):
			resting.get_or_add(page,{})[user] = [host,structure.bearings[host][1],structures[host]=="building_bed"]
	var node := structure.make(prior,handles)
	node.set_meta(&"joint_revision",int(node.get_meta(&"joint_revision",0))+1)
	var payload: Array = node.get_meta(&"ray_batches")
	add_gate_occluders(page,node)
	for id in page_joints.get(page,[]):
		var shut: bool = bool(gates[id]&16) if gates.has(id) else joints[id].shut
		if not shut or shut!=joints[id].shut:
			move_joint(joints[id],shut)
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
	node.visible = page_visible(page)
	stationary[page] = node
	selection_boxes[page] = [[node,structure.selection]]
	if loose.has(page):
		selection_boxes[page].append([loose[page],base.selection])
	if expanded.has(page):
		selection_boxes[page].append([expanded[page],outer.selection])
	return true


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


func mount_item(b, kind: String, parent: int, _slot: int, at: Vector3i, supports: Dictionary) -> void:
	var span := Vector2.ONE
	if object_rows.has(parent):
		var row: PackedByteArray = object_rows[parent]
		at = Vector3i(row.decode_s16(4),row.decode_s16(6),row.decode_s16(8))
		span = Vector2(row.decode_s16(10)-at.x+1,row.decode_s16(12)-at.y+1)
		if not revealed(at,span):
			return
		b.offset = Vector3((at.x+row.decode_s16(10)+1)*.5,at.z,(at.y+row.decode_s16(12)+1)*.5)
	var key := loose_model(kind,b.finish_id)
	if key.is_empty():
		return
	if not supports.has(parent):
		var bearing: Array = b.bearings.get(parent,[])
		if bearing.is_empty() and assembled.has(parent):
			bearing = assembled[parent][0].bearings.get(parent,[])
		if bearing.is_empty() or bearing[0].is_empty():
			return
		var surface := Stockpile.new()
		surface.ceiling = MAX_HEIGHT
		surface.bind(terrain,at,parent,b.offset,bearing)
		supports[parent] = surface
	var model: String = b.variant(key) if key in Batch.FAMILIES else key
	var space: Array = supports[parent].allocate(brushes.prototypes.bounds(model),key,b.host_key)
	if not space.is_empty():
		b.prop(key,space[0],space[1],space[2])


func publish_inlay(packet: Dictionary, key: String) -> void:
	var waiting: Dictionary = pending_inlays[key]
	pending_inlays.erase(key)
	if packet.meshes.is_empty():
		inlays[key] = false
		return
	var mesh: ArrayMesh = packet.meshes.front()
	for i in mesh.get_surface_count():
		mesh.surface_set_material(i,fixtures.material)
	mesh.resource_name = key
	const Rays = preload("res://scripts/ray_scene.gd")
	Rays.install_geometry(mesh,packet.geometry.front())
	brushes.meshes[key] = mesh
	inlays[key] = true
	for id in waiting:
		if not object_rows.has(id):
			continue
		assembled.erase(id)
		enqueue_page(page_for(object_rows[id]))


func decorate(b, kind: String, at: Vector3i, parts: Array, joint: Dictionary, span: Vector2) -> void:
	var panel := Transform3D.IDENTITY
	var extent := Vector2(.27,.27)
	if kind=="door":
		var bounds := leaf_bounds(joint)
		if not bounds.has_surface():
			return
		var center := bounds.get_center()
		center.z = bounds.end.z
		panel = b.fitted*Transform3D(Basis.IDENTITY,center)
		extent = Vector2(bounds.size.x*.78,bounds.size.y*.72)
	elif kind in ["table","bed","hatch"]:
		var bounds: AABB = brushes.prototypes.bounds(kind if kind=="hatch" else b.variant_key)
		var base: Transform3D = joint.down if kind=="hatch" else b.fitted
		if kind=="hatch":
			base.origin -= b.offset
		var top := bounds.end.y
		if kind=="table":
			var table_anchors: Dictionary = brushes.prototypes.directory[b.variant_key].anchors
			top = float(table_anchors.support)/3.2
		panel = base*Transform3D(Basis(Vector3.RIGHT,-PI*.5),Vector3(bounds.get_center().x,top,bounds.get_center().z))
		extent = Vector2(bounds.size.x*.66,bounds.size.z*.67)
	elif kind in ["cabinet","box","slab"]:
		var turn := Basis(Vector3.UP,facing(at,0)*PI*.5)
		panel = Transform3D(turn,turn*Vector3(0,.31,.20))
		extent = Vector2(.19,.18)
	elif kind=="workshop":
		var ledge := Workstations.ledge(span)
		panel = Transform3D(Basis(Vector3.RIGHT,-PI*.5),Vector3(0,Workstations.LEDGE,ledge.get_center().y))
		extent = ledge.size*.72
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
				if not inlays.has(key):
					if not pending_inlays.has(key):
						var cutter := Inlay.new()
						brushes.resident.jobs.enqueue(key,cutter.carve.bind(trim.type,design),publish_inlay.bind(key))
						pending_inlays[key] = {}
					pending_inlays[key][b.host_key] = true
				continue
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


func loose_model(kind: String, material: int) -> String:
	if GOODS.has(kind):
		return fixtures.mesh_key(GOODS[kind],brushes.prototypes.directory)
	match kind:
		"box":
			return "bag" if terrain.materials.entries.get(material,{}).get("family",-1) in [4,5] else "building_box"
		"hatch_cover": return "hatch"
		"bin": return "crate"
		"boulder": return "outcrop"
		"rock": return "pebbles"
		_: return kind if brushes.prototypes.directory.has(kind) else ""


func item(b: Batch, outer: Batch, kind: String, surface: Stockpile, id: int, sculpture: String, extents: Dictionary) -> void:
	var key := sculpture if kind=="statue" else loose_model(kind,b.finish_id)
	if key.is_empty():
		return
	var name: String = b.variant(key) if key in Batch.FAMILIES else key
	var slot := surface.allocate(brushes.prototypes.bounds(name),key,id)
	if slot.is_empty():
		return
	# Keep the actual members that extend each silhouette. A support stays
	# with its load when the interior members disappear in the distance.
	var group := [surface.origin,key,b.finish_id]
	var bounds: AABB = surface.occupied.back()[0]
	var prior: AABB = extents.get(group,bounds)
	var envelope := prior.merge(bounds)
	if extents.has(group) and envelope==prior and not surface.bears_load(key):
		outer.host_key = b.host_key
		outer.offset = b.offset
		outer.factor = b.factor
		outer.finish_id = b.finish_id
		outer.layers = b.layers
		outer.craftsmanship = b.craftsmanship
		outer.motif = b.motif
		outer.dye = b.dye
		outer.textile = b.textile
		outer.textile_craft = b.textile_craft
		outer.textile_dye = b.textile_dye
		outer.occupied = b.occupied
		b = outer
	extents[group] = envelope
	b.prop(key,slot[0],slot[1],slot[2],6 if key=="outcrop" and not b.finish_id else 0)


func prop(b,key:String,limit:Vector3,turn:=0,center:=Vector3.ZERO,state:=0) -> void:
	# The platform or wagon bed already uses part of the storey's clearance.
	limit.y = minf(limit.y, MAX_HEIGHT - center.y)
	var keep_width := key in ["door","table","chair"]
	if key in ["table","bed","chair"] and b.finish_id:
		var raw: Dictionary = terrain.materials.entries.get(b.finish_id,{})
		if raw.get("family",1)!=1:
			key += "_carved"
	b.prop(key,center,limit,turn,6 if key == "outcrop" and not b.finish_id else state,keep_width)


func workshop(b, sub: int, span: Vector2, furnace: bool) -> void:
	var height := .06
	b.put("floor",Vector3.ZERO,Vector3(span.x-.04,height,span.y-.04),M.PAVING,M.BRICK)
	var shelf := Workstations.ledge(span)
	var model := Workstations.model(sub,furnace)
	if model!="":
		var back := -.46*span.y
		var front := shelf.position.y-.04
		var limit := Vector3(span.x*.9,MAX_HEIGHT-height,front-back)
		prop(b,model,limit,0,Vector3(0,height,(back+front)*.5))
	var dims := Vector3(shelf.size.x,Workstations.LEDGE-height,shelf.size.y)
	b.put_basis("station_ledge",Vector3(0,height,shelf.get_center().y),Basis.from_scale(dims),0,0)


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


func building(b, kind: String, span: Vector2, mat: int, sub: int, at: Vector3i) -> void:
	match kind:
		"bridge":
			var size := Vector2i(span)
			for y in size.y:
				for x in size.x:
					var cell := Vector2i(x,y)
					if not Fixture.occupies("building_bridge",sub,cell,size):
						continue
					var pose := Fixture.deck_pose(cell,size,sub)
					b.put_basis("building_bridge",pose.origin-Vector3(span.x,0,span.y)*.5,pose.basis,int(mat==0),0)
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
		"workshop","furnace":
			workshop(b,sub,span,kind=="furnace")
		"tradedepot","wagon":
			fixtures.place(b,kind,span,mat)
		"road_paved","road_dirt":
			b.put("floor",Vector3.ZERO,Vector3(span.x,.05,span.y),M.PAVING if kind=="road_paved" else M.DIRT)
		_ when "building_"+kind in Fixtures.GLASS:
			var turn := int(Fixtures.across(terrain,at))
			var panel := Fixtures.panel("building_"+kind)
			b.put(Fixtures.PANELS[panel],Vector3.ZERO,Vector3(1,MAX_HEIGHT,Fixtures.FRAME_DEPTH),M.CASTLE,M.MASONRY,1,0,turn)
			b.obstacles = null
			b.dye = -1
			b.put("glazing",Vector3.UP*(MAX_HEIGHT*.5),Vector3(1,MAX_HEIGHT,1),0,0,1,int(panel==6),turn)
		"box","cabinet","bookcase","nest_box","slab","statue","archerytarget","weaponrack":
			fixtures.place(b,kind,span,mat,facing(at,2 if kind=="nest_box" else 0))
		_:
			fixtures.place(b,kind,span,mat)
